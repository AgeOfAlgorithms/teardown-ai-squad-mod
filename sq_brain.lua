-- AI Squad: the minds (forked from the Villagers mod's brain). One Proximity Comms agent per soldier
-- (proxchat/tools/API_public.md "Agents"), and one non-character agent, the scribe, that consolidates their memories
-- while they sleep. The AI decides what a soldier does and says: orders given and followed, who to protect, when to
-- use force on a person, where to go, what to joke about. Code does the reflexes of a trained soldier (sq_combat.lua)
-- and applies an order to those it is given to at once.
-- (no #version line: included by main.lua)

SqBrain = {
	reqs = {},              -- GetTime() of each request we caused or saw answered (the last minute)
	convs = {},             -- director conversations going on: {a, b, startT, lastT}
	pairT = {},             -- "a:b" -> when they last talked
	seenCall = 0,
	seenSaid = 0,
	scribe = {busy = nil, sentT = 0},
}

local VB = SqBrain
local SCRIBE = "sq_scribe"

local function reg(V) return "proxchat.agent." .. V.agent end

-- a name said as a whole word ("Tom", not "tomorrow"), any case (the user, 2026-11-14: common names for voice to text)
function SqBrain.saysName(text, name)
	if not text or not name or name == "" then return false end
	local t = " " .. text:lower():gsub("[^%w']", " ") .. " "
	return t:find(" " .. name:lower() .. "[' ]") ~= nil
end
local function put(k, v) if GetString(k) ~= v then SetString(k, v) end end

function SqBrain.api() return GetInt("proxchat.version") end
-- (2026-11-15, seen in play: Koetama's monthly token limit ran out, every request came back "budget", and all twelve
--  said their "lost my thought" line at once while nobody answered a name) After a budget error the village lives
--  without the AI for 10 minutes (no events, no thinking, nobody listening), then tries again.
function SqBrain.ready()
	return SqBrain.aiProblem() == nil
end

-- (the user, 2026-11-15: no fallbacks without the AI - villagers "freeze in place" and "should say on their head that
--  koetama is not detected" "or budget ran out") nil when the host's AI answers; else "budget", "nochat", "oldchat" or "absent"
function SqBrain.aiProblem()
	if SQ_TEST and SQ_TEST.lifeWithoutAI then return nil end   -- (TEST builds: test windows have no Koetama)
	if VB.budgetUntil and GetTime() < VB.budgetUntil then return "budget" end
	local s = GetString("proxchat.agents")
	if VB.api() >= 17 and (s == "ready" or s == "busy") then return nil end
	-- (the user, 2026-12-01: say when it is Proximity Comms that is missing - "Koetama not detected" was true but no
	--  help) "nochat": the mod is not running here (no version, or its proxchat.alive heartbeat is old); "oldchat": too old
	local age = GetTime() - GetFloat("proxchat.alive")
	if VB.api() == 0 or age < 0 or age > 3 then return "nochat" end
	if VB.api() < 17 then return "oldchat" end
	return "absent"
end

local function count(t, since)
	local n = 0
	for i = #t, 1, -1 do if t[i] >= since then n = n + 1 else break end end
	return n
end

local function noteReq()
	local now = GetTime()
	VB.reqs[#VB.reqs + 1] = now
	while #VB.reqs > 0 and VB.reqs[1] < now - 120 do table.remove(VB.reqs, 1) end
end

function SqBrain.perMinute() return count(VB.reqs, GetTime() - 60) end

local function ambientOk()
	return GetString("proxchat.agents") == "ready" and SqBrain.perMinute() < SQ_CFG.ambientPerMinute
end

-- ---------------------------------------------------------------- the persona
local RULES = [[
What you sense: each message starts with [the game: ...]: the time, where you are, what you are doing, and what you
can sense right now. SEEN things are in sight; HEARD things you only heard; SMELLED things you only smelled. React
only to what you sense or are told; never invent people, creatures or events. If you only heard it, you don't know
what happened: go and look, report it, or carry on. People only hear you if they are near you.
Never mention lists, coordinates or anything in [brackets] as such: talk like someone who sees and hears.
Act with your functions: saying it is not doing it. Follow the orders of those above you in the squad (the game tells
you who commands right now); if you command, give orders with order - short, to a name or to the squad - and keep track
of your people. Orders you are given are carried out at once: acknowledge in two or three words and get on with it.
In a fight your training does the shooting: you fire at hostile creatures you can see unless told to hold fire
(fire_mode). You decide the rest: where to be, who needs help, when to fall back, who to send. Never use your weapon on
a person unless they are hurting people and won't stop - warn them first (engage needs a real reason). The wounded
come first once the shooting stops: bandage them, soldier or civilian.
Creatures show up in what you sense with what the squad makes of them (hostile, watch, friendly).
Everyone you see has their name over their head: call them by it. You see what people hold and wear.
Someone talking to you faces you: your left is their right.
When the game says it is your own time and nothing is happening, do what a soldier does between fights: your duty,
rest, a joke with a squadmate (talk_to), a word with a civilian, cleaning your weapon. Alone, say nothing aloud: act.
When someone speaks to you, or to the squad, answer. Stay silent (reply with nothing) only when it clearly wasn't
meant for you.
How you talk: one short line per turn, then stop; answer what was just said. Don't introduce yourself or explain who
you are. Let your nature show in how you say things. Never repeat yourself or what the other just said. Leave a
conversation when it has run its course (say so and call end_conversation).]]

-- the lines that start a villager's turn in a conversation (tools/bench/conv reads them through the mock)
SqBrain.TALK = {
	open = "[You are next to %s%s.] Say something to %s now, the way you would: a remark, a joke, a grumble or a question - one short line. Something you might bring up: %s",
	answer = "Answer aloud in a line, the way people talk - or if you have nothing more to say, say goodbye and call end_conversation.",
	last = "That is enough talk for now: answer in a few words and say goodbye, then call end_conversation.",
	group = '[%s said to you and the others: "%s".%s] Add your own answer to %s if you have one - one short line, your own view, not repeating what was said - or keep quiet.',
}

local function tiesText(p)
	local out = {}
	for _, t in ipairs(p.ties or {}) do
		local o = SqBrain.personById(t.who)
		if o then out[#out + 1] = string.format("- %s (%s): %s", o.name, t.kind or "", t.note or "") end
	end
	return table.concat(out, "\n")
end

function SqBrain.personById(id)
	for _, p in ipairs(SQ_PEOPLE or {}) do if p.id == id then return p end end
	return nil
end

SqBrain.PERSONA_MAX = 8000

function SqBrain.persona(V)
	local p = V.p
	local parts, memIdx = {}, nil
	if SqPeoplePrompt then
		local ok, s = pcall(SqPeoplePrompt, p)
		parts[#parts + 1] = ok and s or (p.persona or ("You are " .. p.name .. "."))
	else
		parts[#parts + 1] = p.persona or ("You are " .. p.name .. ".")
		local ties = tiesText(p)
		if ties ~= "" then parts[#parts + 1] = "People you know:\n" .. ties end
	end
	local facts = {}
	local look = SQ_LOOKS and SQ_LOOKS[p.character]
	if look then facts[#facts + 1] = "How you look: " .. look .. (p.age and (", " .. p.age .. " years old") or "") .. "." end
	local camp = SqPlaces.home(p)
	if camp then facts[#facts + 1] = "The squad's camp is " .. camp.name .. "." end
	if SqBrain.hasExtinguisher(V) then facts[#facts + 1] = "You keep a fire extinguisher at hand." end
	-- (the host's option) who the players are to the squad
	if SQ_CFG.commandPlayers then
		facts[#facts + 1] = "The strangers who walk about armed here (the players; you see their names) are officers Headquarters attached to the squad: they outrank everyone in it, your squad leader included. Follow their orders as you would your leader's, unless an order would get civilians or squadmates killed for nothing - then say so."
	else
		facts[#facts + 1] = "The strangers who walk about here (the players; you see their names) are civilians under the squad's protection, not your superiors: be civil, help them, hear them out, but you take orders only from the squad."
	end
	if #facts > 0 then parts[#parts + 1] = table.concat(facts, " ") end
	if SqMemory and SqMemory.forPersona then
		local ok, m = pcall(SqMemory.forPersona, V.id)
		if ok and m and m ~= "" then parts[#parts + 1] = m; memIdx = #parts end
	end
	if SqMemory and SqMemory.PERSONA_HINT then parts[#parts + 1] = SqMemory.PERSONA_HINT end
	parts[#parts + 1] = RULES
	-- (Proximity Comms takes 8 KB of persona. The rules come last and were cut off - "How you talk" never reached the
	-- model, found 2026-11-16 - so the rules, facts and hint stay whole: the memories, then the people text, give way,
	-- each cut at a line.)
	local over = #table.concat(parts, "\n\n") - SqBrain.PERSONA_MAX
	local function cut(i)
		if over <= 0 or not i or not parts[i] then return end
		local keep = #parts[i] - over
		local t = keep > 0 and (parts[i]:sub(1, keep):match("^(.*)\n") or "") or ""
		over = over - (#parts[i] - #t)
		parts[i] = t
	end
	cut(memIdx)
	cut(1)
	local s = table.concat(parts, "\n\n")
	if #s > SqBrain.PERSONA_MAX then s = s:sub(1, SqBrain.PERSONA_MAX) end
	return s
end

function SqBrain.hasExtinguisher(V)
	return V.carrying == "extinguisher" or V.p.extinguisher or (SQ_CFG.extinguisherIds or {})[V.id] == true
end

-- ---------------------------------------------------------------- functions
local function placeNames()
	local l = {"camp", "patrol"}
	for _, pl in ipairs(SqPlaces.list) do
		if pl.kind ~= "camp" and pl.kind ~= "patrol" then l[#l + 1] = pl.name end
	end
	return l
end

local function jsonStr(s) return '"' .. tostring(s):gsub('\\', '\\\\'):gsub('"', '\\"'):gsub("\n", "\\n") .. '"' end
SqBrain.jsonStr = jsonStr

local function fn(name, desc, props, req)
	local ps = {}
	for _, pr in ipairs(props or {}) do
		local s = jsonStr(pr[1]) .. ': {"type": "' .. (pr[2] or "string") .. '", "description": ' .. jsonStr(pr[3])
		if pr[2] == "array" then s = s .. ', "items": {"type": "string"}' end
		if pr[4] then
			local e = {}
			for _, v in ipairs(pr[4]) do e[#e + 1] = jsonStr(v) end
			s = s .. ', "enum": [' .. table.concat(e, ", ") .. "]"
		end
		ps[#ps + 1] = s .. "}"
	end
	local r = {}
	for _, v in ipairs(req or {}) do r[#r + 1] = jsonStr(v) end
	return '{"name": ' .. jsonStr(name) .. ', "description": ' .. jsonStr(desc) ..
		', "parameters": {"type": "object", "properties": {' .. table.concat(ps, ", ") .. '}, "required": [' .. table.concat(r, ", ") .. ']}}'
end

SqBrain.ORDERS = {"follow_me", "hold_position", "move_to", "guard", "patrol", "rest", "regroup", "engage", "hold_fire",
	"return_fire_only", "fire_at_will", "fall_back", "bandage", "carry_on", "form_column", "form_line", "form_wedge", "spread_out"}

function SqBrain.functions()
	local l = {
		fn("go_to", "Go to a place, or to a person or creature you can see (for a while; then back to your duty).",
			{{"place", "string", "a place (" .. table.concat(placeNames(), ", ") .. ") or a name"}, {"hurry", "boolean", "run"}}, {"place"}),
		fn("follow", "Stay with someone and keep them covered - a squadmate, an officer, a civilian you escort - until told otherwise.",
			{{"person", "string", "their name"}}, {"person"}),
		fn("hold", "Hold this position: stay where you are (you still fire from here) until told otherwise.", {}),
		fn("resume", "Drop what you were told or chose to do and go back to the squad's routine (patrol by day, the camp at night).", {}),
		fn("voice", "How loud you speak from now on: whisper, speak, or yell. Call it first, then say your line.",
			{{"level", "string", "how loud", {"whisper", "speak", "yell"}}}, {"level"}),
		fn("fire_mode", "Your rules for firing at hostile creatures: hold_fire (never), return_fire_only (only at what has hurt someone), fire_at_will.",
			{{"mode", "string", "the rule", {"hold_fire", "return_fire_only", "fire_at_will"}}}, {"mode"}),
		fn("engage", "Go after a target and use force. A creature: you hunt it down with your weapon. A person: only one who is hurting people - fists to subdue them, the weapon only if nothing else stops them.",
			{{"target", "string", "its or their name"}, {"force", "string", "against a person", {"fists", "weapon"}}}, {"target"}),
		fn("fall_back", "Break off and pull back from the danger, toward the others.", {}),
		fn("bandage", "Go to someone who is hurt (soldier, civilian, officer) and bandage them: you kneel by them, it heals them slowly.",
			{{"person", "string", "their name"}}, {"person"}),
		fn("order", "Give an order to one soldier junior to you, or to the whole squad if you command. It is carried out at once. form_column / form_line / form_wedge / spread_out: they form up on you and keep that formation while they follow.",
			{{"to", "string", "a soldier's name, or 'squad'"},
			 {"what", "string", "the order", SqBrain.ORDERS},
			 {"target", "string", "for move_to / guard: a place or name; for engage: the creature; for bandage / follow: who"}}, {"to", "what"}),
		fn("assess", "Decide what the squad makes of a kind of creature: hostile (shoot on sight), watch (don't fire unless it attacks), friendly (leave it be).",
			{{"creature", "string", "its name as you see it"}, {"stance", "string", "the squad's stance", {"hostile", "watch", "friendly"}},
			 {"why", "string", "a few words"}}, {"creature", "stance"}),
		fn("talk_to", "Go and talk to a squadmate who is nearby (a joke, a worry, a report).",
			{{"person", "string", "their name"}, {"about", "string", "what you want to say to them"}}, {"person"}),
		fn("end_conversation", "You are done talking for now.", {}),
		fn("do_activity", "Spend the next while on something of your own choosing: 'clean my rifle', 'cook', 'write a letter', 'check the perimeter', 'sleep'.",
			{{"activity", "string", "what you do, in a few words"},
			 {"place", "string", "where", placeNames()},
			 {"hours", "number", "for how long, in hours of the day (0.5 to 4)"}}, {"activity", "place"}),
		fn("put_out_fire", "Put out the fire you see or smell with a fire extinguisher (you fetch one first if you have none).", {}),
	}
	-- (Koetama 0.5.15+ allows 32 functions an agent, told to mods as proxchat.agentfunctions; older ones 16 - and an agent
	--  over the limit is left out entirely.) With room: the memory's own.
	if SqBrain.maxFunctions() >= 17 and SqMemory and SqMemory.FUNCTION_REMEMBER and SqMemory.FUNCTION_FEEL_PEOPLE then
		l[#l + 1] = SqMemory.FUNCTION_REMEMBER
		l[#l + 1] = SqMemory.FUNCTION_FEEL_PEOPLE
	end
	return "[" .. table.concat(l, ",\n") .. "]"
end

-- how many functions an agent may have: Proximity Comms' proxchat.agentfunctions (from Koetama's hello), else 16
function SqBrain.maxFunctions()
	local n = GetInt("proxchat.agentfunctions")
	return n >= 16 and n or 16
end

-- ---------------------------------------------------------------- keys
local VOICES = {squeaky = true, chirpy = true, plain = true, low = true, deep = true}

function SqBrain.keys(V, full)
	local r = reg(V)
	if not V.alive and V.goneT and GetTime() > V.goneT then
		if GetString(r .. ".persona") ~= "" then ClearKey(r) end
		return
	end
	if full or GetString(r .. ".persona") == "" or V.personaDirty then
		V.personaText = SqBrain.persona(V)
		V.personaDirty = false
	end
	put(r .. ".persona", V.personaText)
	put(r .. ".name", V.name)
	put(r .. ".voice", VOICES[V.p.voice] and V.p.voice or "plain")
	put(r .. ".mode", SqBrain.voiceOf(V))
	put(r .. ".max_words", tostring(SqBrain.maxWords(V)))
	-- (API 23) at most 3 model requests a turn: a line, a call, one reaction; an older Koetama ignores it
	if GetBool("proxchat.agentfinal") then put(r .. ".max_rounds", tostring(SQ_CFG.maxRounds or 3)) end
	if VB.fnMax ~= SqBrain.maxFunctions() then VB.fnText, VB.fnMax = nil, SqBrain.maxFunctions() end   -- (Koetama said more)
	VB.fnText = VB.fnText or SqBrain.functions()
	put(r .. ".functions", VB.fnText)
	if V.anchor and IsHandleValid(V.anchor) then put(r .. ".at", "body:" .. V.anchor)
	else put(r .. ".at", string.format("%.2f,%.2f,%.2f", V.w.pos[1], V.w.pos[2] + 1.9, V.w.pos[3])) end
	-- who it listens to (no per-line score requests for twelve agents): engaged = named + its conversation partners;
	-- near = everything said near it, while a player faces it close by or it is in a director conversation
	-- (the user, 2026-11-14: "use the method that mochi uses to see if the convo is relevant to them") with a Koetama
	-- that scores (API 19): every line near an awake villager is scored on its CRITERIA and SqBrain.judgeTick decides
	-- (Mochi's MochiJudge, plus: of several villagers in earshot of one line only the best one or two answer).
	-- Without scores: engaged, near for the one a player faces or who butted in.
	local scored = GetBool("proxchat.agentscores") and VB.api() >= 19
	local hears = VB.api() >= 18 and "engaged" or "named"
	if not V.alive then hears = "none"
	elseif V.asleep then hears = "none"            -- (the user, 2026-11-15: "sleeping villagers should not talk")
	elseif scored then hears = "near"
	elseif V.attended then hears = "near"
	else hears = "named" end                       -- (one listener per player: attention(); villager talk runs by events)
	if SqBrain.aiProblem() then hears = "none" end              -- (no AI or out of budget: frozen, no requests)
	put(r .. ".hears", hears)
	put(r .. ".criteria", (scored and V.alive and not V.asleep) and SqBrain.criteria(V) or "")
	-- (villager talk is turn by turn, SqBrain.convTick. With a scoring Koetama they hear each other's lines one deep:
	--  those turns are scored and always skipped - the scores feed SqBrain.pickListener - and the lines stay in the
	--  listener's context. Without scores: no agent hearing at all, or they would answer on their own)
	if VB.api() >= 20 then
		local sc = GetBool("proxchat.agentscores") and V.alive and not V.asleep
		put(r .. ".hearagents", sc and "1" or "0")
	end
end

-- (the user, 2026-11-14: "their convos should be pretty brief and to the point, depending on their personality")
function SqBrain.chatty(V) return (SQ_CFG.chatty or {})[V.id] or 1.0 end
-- (the user, 2026-11-15: "too verbose... make their conversations more conversational": 9 words for Frank, 20 for
--  Henry; the model fills whatever cap it gets, so the cap itself is the strongest lever)
function SqBrain.maxWords(V) return math.floor(5 + 10 * SqBrain.chatty(V) + 0.5) end

-- ---------------------------------------------------------------- relevance: Mochi's scored judging (dog_brain.lua
-- CRITERIA / RUBRIC / MochiJudge), for a village
function SqBrain.criteria(V)
	if V.criteriaText then return V.criteriaText end
	local p = V.p
	local ties = {}
	for _, t in ipairs(p.ties or {}) do local o = SqBrain.personById(t.who); if o then ties[#ties + 1] = o.name end end
	local n = V.name
	V.criteriaText = "[" .. table.concat({
		'{"name": "topic", "description": ' .. jsonStr(n .. " is the topic: someone talks to " .. n .. " or about " .. n ..
			", asks " .. n .. " something, or goes on with a conversation they were having with " .. n) .. '}',
		'{"name": "concern", "description": ' .. jsonStr("it concerns " .. n .. " as a soldier: an order, a question or a report for the squad, " .. n .. "'s job (" .. (p.role or "") ..
			"), danger, someone hurt, or the squadmates closest to them (" .. table.concat(ties, ", ") .. ")") .. '}',
		'{"name": "interest", "description": ' .. jsonStr("it would grab " .. n .. "'s attention, given who they are: " ..
			"a joke, an insult, news of home, a question to everyone near, something they love or hate") .. '}',
		'{"name": "ended", "description": ' .. jsonStr("a conversation with " .. n .. " just ended: goodbyes, thanks that " ..
			"close it, 'that's all', 'go away', 'not now'") .. '}',
	}, ",\n") .. "]"
	return V.criteriaText
end

-- (the user, 2026-11-15: "they really try not to speak over each other, even when im addressing something to multiple
-- people ... some just skip their turns") a line for several people - "everyone", "you two", several names - is
-- answered by the best one first, then the others in turn (SqBrain.queueTick), each told what was said before them
local GROUP_WORDS = {"everyone", "everybody", "you all", "all of you", "you lot", "you guys", "guys", "folks", "anyone",
	"anybody", "any of you", "both of you", "you two", "you three", "you both", "each of you", "squad", "soldiers", "troops", "team", "bravo", "lads",
	"ladies", "gentlemen", "people of"}

function SqBrain.groupAddress(text)
	local low = " " .. (text or ""):lower() .. " "
	for _, w in ipairs(GROUP_WORDS) do if low:find("[^%a]" .. w .. "[^%a]") then return true end end
	local names = 0
	for _, V in ipairs(VB.all or {}) do if SqBrain.saysName(text, V.name) then names = names + 1 end end
	return names >= 2
end

-- the queue of further answers to one player's line: {speaker = name, text, current = V | nil, n = its replyn when
-- asked, list = {V, ...}, said = {"Frank: ..."}, dueT, t}
VB.queues = {}

function SqBrain.queueAnswers(speakerName, text, first, list)
	if #list == 0 then return end
	local q = {speaker = speakerName, text = text, current = first, list = list, said = {}, t = GetTime()}
	q.n = first and GetInt(reg(first) .. ".replyn") or nil
	if not first then q.dueT = GetTime() + 1.5 end
	VB.queues[#VB.queues + 1] = q
end

function SqBrain.queueTick()
	local now = GetTime()
	for i = #VB.queues, 1, -1 do
		local q = VB.queues[i]
		if q.current and not q.dueT then
			local n = GetInt(reg(q.current) .. ".replyn")
			if n ~= q.n then
				local reply = GetString(reg(q.current) .. ".reply")
				if reply ~= "" then q.said[#q.said + 1] = q.current.name .. ': "' .. reply .. '"' end
				q.dueT = now + (reply ~= "" and SqBrain.pause(reply) or 1.0)
			elseif now - q.t > 25 then
				q.dueT = now
			end
		elseif q.dueT and now >= q.dueT then
			q.dueT = nil
			local V = nil
			while #q.list > 0 and not V do
				local x = table.remove(q.list, 1)
				if x.alive and not x.asleep and not x.downed and not x.conv then V = x end
			end
			if not V then table.remove(VB.queues, i)
			else
				q.current, q.n, q.t = V, GetInt(reg(V) .. ".replyn"), now
				local before = #q.said > 0 and (" " .. table.concat(q.said, "; ") .. ".") or ""
				SqBrain.event(V, string.format(SqBrain.TALK.group, q.speaker, q.text, before, q.speaker))
			end
		end
	end
end

SQ_RUBRIC = {
	weights = {topic = 1.0, concern = 0.6, interest = 0.5},
	named = 0.5, looking = 0.3, talking = 0.3, talkFor = 30, close = 0.15, closeAt = 4,
	answerAt = 0.9,                 -- (Mochi's: "with all these checks included, mochi should answer at 0.9")
	chattyShift = 0.15,             -- answerAt - 0.15 x (talkativeness - 1): Ruben answers sooner, Brannoc later
	endedAt = 0.6,
	pace = 0.25, paceFor = 20,
	hold = 0.8,                     -- s: the scores of one line from every villager in earshot, gathered before deciding
	-- (the user, 2026-11-14: "a bunch of villagers respond to me at once, even those that are not even the closest to me
	-- or ones behind walls that I can't even see") among the villagers who heard one line: the closest to the speaker
	-- gains, the farther lose; out of the speaker's sight loses a lot; a villager named in the line keeps its place
	rank = {0.3, 0.0},              -- by distance to the speaker: 1st +0.3, 2nd 0, every later one rankLater
	rankLater = -0.3,
	seen = 0.2, unseen = -0.6,      -- a clear line from the speaker's eyes to the villager's head, or not
}

local function lookingAt(p, V)
	local e = GetPlayerEyeTransform(p)
	local to = VecSub(VecAdd(V.w.pos, Vec(0, 1.5, 0)), e.pos)
	local d = VecLength(to)
	return d > 0.1 and VecDot(VecScale(to, 1 / d), QuatRotateVec(e.rot, Vec(0, 0, -1))) > 0.94
end

local function headOf(V)
	if V.posture == "lie" and V.lie then return VecAdd(V.lie.pos, Vec(0, 0.4, 0)) end
	if V.posture == "sit" and V.sitPos then return VecAdd(V.sitPos, Vec(0, 0.8, 0)) end
	return VecAdd(V.w.pos, Vec(0, 1.6, 0))
end

-- the scores and what the game knows about each speaker: the margin over the answer line, the speaker it is for,
-- whether it was a goodbye, whether the villager was named
function SqBrain.judge(V, scores, from, text)
	local R = SQ_RUBRIC
	local base = 0
	for k, w in pairs(R.weights) do base = base + (tonumber(scores[k]) or 0) * w end
	local isNamed = SqBrain.saysName(text, V.name)
	local named = isNamed and R.named or 0
	local best, who = base + named, nil
	for _, p in ipairs(from) do
		if p < 3000 and IsPlayerValid(p) then
			local x = base + named
			if lookingAt(p, V) then x = x + R.looking end
			if V.talkedWith and V.talkedWith[p] and GetTime() - V.talkedWith[p] < R.talkFor then x = x + R.talking end
			if VecLength(VecSub(GetPlayerTransform(p).pos, V.w.pos)) <= R.closeAt then x = x + R.close end
			if who == nil or x > best then best, who = x, p end
		end
	end
	local recent = 0
	for _, s in ipairs(V.lineT or {}) do if GetTime() - s < R.paceFor then recent = recent + 1 end end
	best = best - math.max(0, recent - 1) * R.pace
	local at = R.answerAt - R.chattyShift * (SqBrain.chatty(V) - 1)
	local ended = (tonumber(scores.ended) or 0) >= R.endedAt
	return best - at, who, ended, isNamed
end

-- (each tick) new scores, gathered per speaker for SQ_RUBRIC.hold s (each villager's scored text differs - its own
-- earlier lines ride along - so the speaker and the time make the group), then decided together: distance rank and
-- sight added, one villager answers (two only when both were named)
function SqBrain.judgeTick()
	local now = GetTime()
	VB.judging = VB.judging or {}
	for _, V in ipairs(VB.all) do
		local r = reg(V)
		local n = GetInt(r .. ".scoren")
		if V.scoreN == nil then V.scoreN = n end
		if n ~= V.scoreN then
			V.scoreN = n
			local scores = {}
			for _, k in ipairs({"topic", "concern", "interest", "ended"}) do scores[k] = GetFloat(r .. ".scores." .. k) end
			local fromS, text = GetString(r .. ".scorefrom"), GetString(r .. ".scoretext")
			local from = {}
			for id in fromS:gmatch("%d+") do from[#from + 1] = tonumber(id) end
			local g = VB.judging[fromS]
			if not g then
				-- (the newest line of the scored text, without its "Name: ")
				local last = text:match("([^\n]*)$") or text
				g = {t = now, list = {}, text = text, line = last:gsub("^[^:]+:%s*", "")}
				VB.judging[fromS] = g
			end
			local margin, who, ended, named = SqBrain.judge(V, scores, from, text)
			g.list[#g.list + 1] = {V = V, n = n, margin = margin, who = who, ended = ended, named = named, from = from}
		end
	end
	for key, g in pairs(VB.judging) do
		local sp0 = g.list[1] and g.list[1].from[1]
		if now - g.t >= SQ_RUBRIC.hold and sp0 and sp0 >= 3000 then
			-- (the user, 2026-11-15: "the same criteria should apply for villager speaking to another villager(s)")
			-- a villager's line: nobody answers it here; the relevance goes to SqBrain.pickListener
			VB.judging[key] = nil
			for _, c in ipairs(g.list) do
				SetString(reg(c.V) .. ".decide", c.n .. " skip")
				c.V.heardScore = {from = sp0, margin = c.margin, named = c.named, ended = c.ended, t = now}
			end
		elseif now - g.t >= SQ_RUBRIC.hold then
			VB.judging[key] = nil
			local R = SQ_RUBRIC
			-- the speaker (a player): distance rank and sight for every villager who heard them
			local sp = nil
			for _, c in ipairs(g.list) do sp = sp or c.who or c.from[1] end
			if sp and sp < 3000 and IsPlayerValid(sp) then
				local eye = GetPlayerEyeTransform(sp).pos
				for _, c in ipairs(g.list) do c.dist = VecLength(VecSub(headOf(c.V), eye)) end
				table.sort(g.list, function(a, b) return a.dist < b.dist end)
				for i, c in ipairs(g.list) do
					c.rank, c.seen = i, SqPerceive.clear(eye, headOf(c.V))
					if not c.named then
						c.margin = c.margin + (R.rank[i] or R.rankLater) + (c.seen and R.seen or R.unseen)
					end
				end
			end
			table.sort(g.list, function(a, b) return a.margin > b.margin end)
			local first = nil
			local group = SqBrain.groupAddress(g.text)
			local queue = {}
			for _, c in ipairs(g.list) do
				local yes = false
				if not c.ended and (c.margin >= 0 or (group and c.named)) then
					if not first then yes, first = true, c end
				end
				-- a line for several: the others answer in turn (named ones always, the rest when it concerns them a bit)
				if not yes and group and not c.ended and (c.named or c.margin >= SQ_CFG.groupMargin) and #queue < SQ_CFG.groupMax - 1 then
					queue[#queue + 1] = c.V
				end
				SetString(reg(c.V) .. ".decide", c.n .. (yes and " answer" or " skip"))
				c.V.judged = {n = c.n, answer = yes, margin = c.margin, ended = c.ended, rank = c.rank, seen = c.seen}
				if c.ended then
					for _, q in ipairs(c.from) do if c.V.talkedWith then c.V.talkedWith[q] = nil end end
					if c.V.engaged and c.V.engaged.player then c.V.engaged = nil; c.V.thinkDue = true end
				elseif not yes and c.margin > -0.45 and c.who and c.seen ~= false and not c.V.engaged then
					local p = c.who
					c.V.engaged = {pos = function() return GetPlayerTransform(p).pos end, untilT = now + 2.5}   -- (a glance)
				end
			end
			if group and #queue > 0 then
				local name = sp and sp < 3000 and IsPlayerValid(sp) and GetPlayerName(sp) or "Someone"
				SqBrain.queueAnswers(name, g.line or g.text, first and first.V, queue)
			end
		end
	end
end

-- ---------------------------------------------------------------- the state (2 KB, captured when a line arrives)
function SqBrain.stateText(V, P)
	local lines = {}
	-- (SqSense's first line already says who, where, doing what and the time)
	local ok, s = false, nil
	if SqSense and SqSense.describe then ok, s = pcall(SqSense.describe, P, SQ_CFG.senseFormat) end
	if not (ok and s) then
		lines[#lines + 1] = "Time: " .. SqLife.clockText() .. ". You are " .. SqLife.doingText(V) .. "."
		s = "(you can't make out your surroundings)"
	end
	local extra = {}
	local ctx = SqBrain.commandText(V)
	if ctx ~= "" then extra[#extra + 1] = ctx:sub(1, 420) end
	if P.time.weather and P.time.weather ~= "" and P.time.weather ~= "clear" then extra[#extra + 1] = "Weather: " .. P.time.weather .. "." end
	if V.downed then extra[#extra + 1] = string.format("You lie collapsed, bleeding, too weak to stand (health %d%%).", math.floor(V.hp))
	elseif V.hp < SQ_CFG.bleedBelow then extra[#extra + 1] = string.format("You are badly hurt, bleeding and weak (health %d%%).", math.floor(V.hp))
	elseif V.hp < 99 then extra[#extra + 1] = string.format("You are hurt (health %d%%).", math.floor(V.hp)) end
	if V.tending then extra[#extra + 1] = "You are bandaging " .. (V.tending.who or "someone") .. "'s wounds." end
	if V.tendedBy then extra[#extra + 1] = V.tendedBy .. " is bandaging your wounds." end
	if #extra > 0 then lines[#lines + 1] = table.concat(extra, " ") end
	lines[#lines + 1] = s
	if #V.notes > 0 then
		local l = {}
		local now = GetTime()
		for _, n in ipairs(V.notes) do if now - n.t < 90 then l[#l + 1] = n.text end end
		if #l > 0 then lines[#lines + 1] = "Just happened: " .. table.concat(l, " ") end
	end
	local head = table.concat(lines, "\n")
	local mem = ""
	if SqMemory and SqMemory.forState then
		local present = {}
		for _, th in ipairs(P.things) do if th.sense == "seen" and th.name ~= "someone" then present[#present + 1] = th.name end end
		local ok, m = pcall(SqMemory.forState, V.id, {present = present, place = V.place and V.place.name, hour = SqLife.hour()})
		if ok and m then mem = m end
	end
	local room = 2000 - #head - 2
	if #mem > room then mem = mem:sub(1, math.max(0, room)) end
	if mem ~= "" then return head .. "\n" .. mem end
	return head
end

-- ---------------------------------------------------------------- events and notes
-- note: what it should know with the next line (in state for 90 s); urgent: a line of its own now, when someone
-- could hear the answer (else it only stays in state and memory)
function SqBrain.happen(V, text, urgent, mem)
	local now = GetTime()
	V.notes[#V.notes + 1] = {text = text, t = now}
	while #V.notes > 5 do table.remove(V.notes, 1) end
	if mem and SqMemory and SqMemory.add then pcall(SqMemory.add, V.id, mem) end
	if urgent and V.alive and not V.asleep and SqBrain.ready() and VB.playerNear(V, SQ_CFG.talkRange) and now > (V.eventT or 0) then
		V.eventT = now + 6
		SqBrain.event(V, text)
	end
end

function SqBrain.event(V, text)
	if V.asleep then return end                            -- (asleep: no request, no words; hurt() wakes them first)
	text = SqLife.stamp() .. " " .. text                   -- (every line from the game carries its time and date)
	local k = reg(V) .. ".event"
	local cur = GetString(k)
	SetString(k, cur ~= "" and (cur .. "\n" .. text) or text)
	noteReq()
end

function SqBrain.playerNear(V, d)
	for _, p in ipairs(GetAllPlayers()) do
		if VecLength(VecSub(GetPlayerTransform(p).pos, V.w.pos)) < d then return true end
	end
	return false
end
VB.playerNear = SqBrain.playerNear

-- ---------------------------------------------------------------- the calls
local function playerByName(name)
	if not name then return nil end
	local n = name:lower()
	for _, p in ipairs(GetAllPlayers()) do if GetPlayerName(p):lower() == n then return p end end
	for _, p in ipairs(GetAllPlayers()) do if GetPlayerName(p):lower():find(n, 1, true) then return p end end
	return nil
end

local function villagerByName(name)
	if not name then return nil end
	local n = name:lower()
	for _, V in ipairs(VB.all) do if V.name:lower() == n or V.id == n then return V end end
	for _, V in ipairs(VB.all) do if SqBrain.saysName(n, V.name) then return V end end
	return nil
end
SqBrain.villagerByName = villagerByName

-- someone by name: {pos = function, name, player, villager}
local function whom(name)
	local p = playerByName(name)
	if p then return {player = p, name = GetPlayerName(p), pos = function() return GetPlayerTransform(p).pos end} end
	local O = villagerByName(name)
	if O then return {villager = O, name = O.name, pos = function() return O.w.pos end} end
	-- a civilian (the Villagers mod's people, read from its registry keys)
	local c = SqApi and SqApi.civByName and SqApi.civByName(name)
	if c then
		local id = c.id
		return {civ = c, name = c.name, pos = function() local x = SqApi.civById(id); return x and x.pos or c.pos end}
	end
	-- another mod's creature / thing (sq_api.lua), the nearest of that name to whoever asks
	local t = SqApi and SqApi.thingByName(name, VB.askerPos)
	if t then
		local id = t.id
		return {thing = t, name = t.name, pos = function() local x = SqApi.thingById(id); if x then t = x end return t.pos end}
	end
	return nil
end

local function sensesWho(V, name)
	local P = V.lastP
	if not P then return false end
	local n = (name or ""):lower()
	for _, th in ipairs(P.things) do
		if (th.name:lower():find(n, 1, true) or n:find(th.name:lower():gsub(" %b()", ""), 1, true)) and th.sense == "seen" then return true end
	end
	return false
end

local CALLS = {}

local function resolvePlace(V, name)
	name = (name or ""):lower()
	if name == "camp" or name == "the camp" or name == "home" or name == "" then return SqLife.camp(V) end
	if name == "patrol" or name == "perimeter" or name == "work" then return SqLife.workPlace(V) end
	return SqPlaces.byName(name)
end

-- ---------------------------------------------------------------- goals (the user, 2026-11-14: "a short list of
-- objectives, both short term and long term, which would guide them ... depending on personalities, they can also
-- slack off"). Long-term: their mission and a duty of their job to begin with, the model may add (kept 4, saved per
-- map); today's: set each morning by the model (3 at most), ticked off with goal_done.
local DUTY = {smithy = "keep the forge working and the orders done", tavern = "keep the tavern full and the ale flowing",
	chapel = "keep the chapel and its rites", shop = "keep the shop stocked and the money coming in",
	patrol = "keep watch over the village", farm = "look after the flock and the fields", field = "tend the herbs and the sick",
	workshop = "mend what people bring you", home = "keep the household going"}

function SqBrain.goalsInit(V, levelKey)
	V.goals = {long = {}, today = {}, day = -1}
	local saved = GetString("savegame.mod.sq." .. levelKey .. ".goals." .. V.id)
	if saved ~= "" then
		for g in (saved .. "|"):gmatch("([^|]*)|") do if g ~= "" then V.goals.long[#V.goals.long + 1] = g end end
	else
		if V.p.mission then V.goals.long[1] = V.p.mission:sub(1, 180) end
	end
	V.goals.key = "savegame.mod.sq." .. levelKey .. ".goals." .. V.id
end

local function goalsSave(V)
	local g = V.goals
	if not g or not g.key then return end
	local l = {}
	for _, s in ipairs(g.long) do l[#l + 1] = s:gsub("|", "/") end
	SetString(g.key, table.concat(l, "|"))
end

function SqBrain.goalsText(V)
	local g = V.goals
	if not g then return "" end
	local t = {}
	if #g.long > 0 then t[#t + 1] = "Your aims: " .. table.concat(g.long, "; ") .. "." end
	if g.day == SqLife.day() and #g.today > 0 then
		local l = {}
		for _, x in ipairs(g.today) do l[#l + 1] = x.text .. (x.done and " (done)" or (x.dropped and " (given up)" or "")) end
		t[#t + 1] = "Today you mean to: " .. table.concat(l, "; ") .. "."
	end
	return table.concat(t, " ")
end

local function strList(v)
	local out = {}
	if type(v) == "table" then for _, s in ipairs(v) do if type(s) == "string" and s ~= "" then out[#out + 1] = s:sub(1, 120) end end
	elseif type(v) == "string" and v ~= "" then out[1] = v:sub(1, 120) end
	return out
end

function CALLS.set_goals(V, a, json)
	local t = (SqMemory and SqMemory.json and json and json ~= "") and SqMemory.json(json) or a
	if type(t) ~= "table" then t = a end
	local g = V.goals
	if not g then return "error: no goals" end
	local today = strList(t.today)
	if #today == 0 then return "error: name at least one thing for today" end
	g.today, g.day = {}, SqLife.day()
	for i = 1, math.min(3, #today) do g.today[i] = {text = today[i]} end
	for _, s in ipairs(strList(t.long_term)) do
		table.insert(g.long, 1, s)
		while #g.long > 4 do table.remove(g.long) end
		goalsSave(V)
	end
	return "ok: today you mean to " .. table.concat(today, "; ", 1, math.min(3, #today))
end

function CALLS.goal_done(V, a)
	local g = V.goals
	local q = tostring(a.goal or ""):lower()
	if not g or q == "" then return "error: which goal?" end
	local best, bs = nil, 0
	local function score(s)
		local n = 0
		for w in q:gmatch("%a%a%a+") do if s:lower():find(w, 1, true) then n = n + 1 end end
		return n
	end
	for _, x in ipairs(g.today) do local s = score(x.text); if s > bs then best, bs = x, s end end
	if best then
		if a.gave_up == true or a.gave_up == "true" then best.dropped = true else best.done = true end
		return "ok"
	end
	for i, s in ipairs(g.long) do
		if score(s) > 0 then
			table.remove(g.long, i)
			goalsSave(V)
			return "ok: that aim is behind you"
		end
	end
	return "error: you had no such goal"
end

local SIT_WORDS = {"drink", "eat", "rest", "sit", "pray", "read", "wait", "think", "meal", "supper", "breakfast", "lunch"}

-- (the user, 2026-11-14: "full autonomy and full lives of their own") the villager's own choice of what to do next
function CALLS.do_activity(V, a)
	local act = tostring(a.activity or ""):sub(1, 80)
	local low = act:lower()
	if low:find("sleep") or low:find("bed") or low:find("nap") then
		V.override = nil
		V.sleepNow = true
		V.planKey = nil
		return "ok: going to bed"
	end
	local pl = resolvePlace(V, a.place)
	if not pl then return "error: there is no such place here" end
	local hours = math.max(0.5, math.min(6, tonumber(a.hours) or 1.5))
	local dur = math.max(SQ_CFG.minActivitySec, math.min(SQ_CFG.maxActivitySec, hours * SqLife.secPerHour()))
	local sit = false
	for _, w in ipairs(SIT_WORDS) do if low:find(w, 1, true) then sit = true end end
	SqLife.setOverride(V, {kind = "goto", place = pl, label = act, sit = sit, stayFor = dur, untilT = GetTime() + dur + 150,
		activity = true})
	return "ok: " .. act .. " at " .. pl.name
end

function CALLS.go_to(V, a)
	local pl = resolvePlace(V, a.place)
	if not pl then return "error: there is no such place here" end
	SqLife.setOverride(V, {kind = "goto", pos = pl.inside or pl.pos, label = pl.name, run = a.hurry == true or a.hurry == "true",
		untilT = GetTime() + 150, stayFor = 60})
	return "ok: walking to " .. pl.name
end

function CALLS.follow(V, a)
	local w = whom(a.person)
	if not w then return "error: nobody by that name is here" end
	if not sensesWho(V, w.name) then return "error: you can't see " .. w.name end
	local chase = a.chase == true or a.chase == "true"
	SqLife.setOverride(V, {kind = "follow", pos = w.pos, who = w.name, chase = chase, untilT = GetTime() + (chase and 45 or 120)})
	if chase and w.villager then
		SqBrain.happen(w.villager, V.name .. " is running after you!", true)
	end
	return "ok: " .. (chase and "chasing " or "following ") .. w.name
end

function CALLS.stay(V) SqLife.setOverride(V, {kind = "stay", untilT = GetTime() + 90}); return "ok: staying here" end
function CALLS.resume(V) V.override = nil; V.planKey = nil; return "ok" end

-- (the user, 2026-11-15: "they should also be able to yell and whisper") Proximity Comms' agent .mode: their choice
-- for a while; on their own they yell in a fight, a flight, at a fire, when attacked (SqBrain.voiceOf)
function CALLS.voice(V, a)
	local l = a.level
	if l ~= "whisper" and l ~= "speak" and l ~= "yell" then return "error: whisper, speak or yell" end
	V.voiceMode, V.voiceUntil = l, GetTime() + SQ_CFG.voiceFor
	SqBrain.keys(V)
	return "ok: you " .. (l == "speak" and "speak normally" or (l .. " now"))
end

function SqBrain.voiceOf(V)
	local now = GetTime()
	if V.voiceMode and now < (V.voiceUntil or 0) then return V.voiceMode end
	local o = V.override
	if V.fight or now < (V.yellUntil or 0) then return "yell" end
	if o and (o.kind == "fight" or o.kind == "flee" or o.kind == "fire" or o.kind == "fetch" or (o.kind == "follow" and o.chase)) then return "yell" end
	if now < (V.alarmUntil or 0) then return "yell" end
	if V.carried and not V.downed then return "yell" end
	if V.downed then return "whisper" end
	return "speak"
end

function CALLS.look_at(V, a)
	local t = (a.target or ""):lower()
	local P = V.lastP
	for _, th in ipairs(P and P.things or {}) do
		if (t == "fire" and th.kind == "fire") or (t == "noise" and th.kind == "sound") or th.name:lower():find(t, 1, true) then
			local pos = th.pos
			V.engaged = {pos = function() return pos end, untilT = GetTime() + 6}
			return "ok"
		end
	end
	return "error: you don't sense that"
end

function CALLS.put_out_fire(V)
	local fp = SqLife.nearestFire(V.w.pos, SQ_CFG.smellRange)
	if not fp then return "error: there is no fire you can find" end
	local ok, what = SqLife.putOutFire(V, fp)
	return (ok and "ok: " or "error: ") .. what
end

function CALLS.flee(V, a)
	local f = (a.from or ""):lower()
	local from
	if f == "fire" then from = SqLife.nearestFire(V.w.pos, SQ_CFG.smellRange)
	elseif f == "noise" then local s = SqPerceive.sounds[#SqPerceive.sounds]; from = s and s.pos
	else local w = whom(a.from); from = w and w.pos() end
	from = from or V.lastThreat
	if not from then return "error: run from what?" end
	SqLife.setOverride(V, {kind = "flee", from = VecCopy(from), dist = 22, untilT = GetTime() + 15})
	return "ok: running away"
end

-- (the user, 2026-11-14: "an action to heal each other (bandaging animation, and it heals slowly)")
function CALLS.bandage(V, a)
	local w = whom(a.person)
	if not w then return "error: nobody by that name is here" end
	if w.villager == V then return "error: you can't bandage yourself properly" end
	if V.downed then return "error: you are too weak yourself" end
	if w.villager and not w.villager.alive then return "error: " .. w.name .. " is dead" end
	local hurt = w.villager and w.villager.hp < 95 or (w.player and GetPlayerHealth(w.player) < 0.95)
	if not hurt then return "error: " .. w.name .. " is not hurt" end
	if VecLength(VecSub(w.pos(), V.w.pos)) > 40 then return "error: " .. w.name .. " is too far away" end
	SqLife.setOverride(V, {kind = "tend", who = w.name, pos = w.pos, villager = w.villager, player = w.player,
		untilT = GetTime() + 90})
	return "ok: going to bandage " .. w.name
end

-- (the user, 2026-11-15: "the villagers should be able to fight back. Even two villagers should be able to fight each
-- other ... run away and chase, depending on their personality (let the LLM decide)") a blow or a fight: SqLife's
-- "fight" override runs after the target and swings (SqBrain.blow) until it falls, gets away or the time is up
function CALLS.attack(V, a)
	local w = whom(a.person)
	if not w then return "error: nobody by that name is here" end
	if w.villager == V then return "error: not yourself" end
	if V.downed then return "error: you are too weak to fight" end
	if w.villager and not w.villager.alive then return "error: " .. w.name .. " is dead" end
	if w.player and GetPlayerHealth(w.player) <= 0 then return "error: " .. w.name .. " is already down" end
	local d = VecLength(VecSub(w.pos(), V.w.pos))
	if d > 30 then return "error: " .. w.name .. " is too far away" end
	if not sensesWho(V, w.name) and d > 3 then return "error: you can't see " .. w.name end
	local once = a.how ~= "fight"
	SqLife.setOverride(V, {kind = "fight", who = w.name, pos = w.pos, villager = w.villager, player = w.player, thing = w.thing, once = once,
		untilT = GetTime() + (once and 12 or SQ_CFG.fightFor)})
	if w.villager and not once then
		SqBrain.happen(w.villager, V.name .. " is coming at you to fight!", true,
			{text = V.name .. " attacked me", who = {V.name}, importance = 5, kind = "event", feel = -3})
	end
	return "ok: " .. (once and "you go to hit " or "you go after ") .. w.name
end
CALLS.strike = CALLS.attack

-- one blow from V at the one it fights (in reach): damage by temper, a shove, the clients swing an arm
function SqBrain.blow(V, o)
	V.striking = GetTime()
	local tp = o.pos()
	V.strikeAt = VecAdd(tp, Vec(0, (o.villager and o.villager.posture == "lie") and 0.3 or 1.3, 0))
	local temper = (SQ_CFG.temper or {})[V.id] or 0.4
	if o.player then
		ApplyPlayerDamage(o.player, SQ_CFG.strikeDamage * (0.7 + temper), V.name)
		local push = VecNormalize(VecSub(tp, V.w.pos))
		SetPlayerVelocity(o.player, VecAdd(GetPlayerVelocity(o.player), VecAdd(VecScale(push, 3.5), Vec(0, 1.2, 0))))
	elseif o.villager then
		SqBrain.hurt(o.villager, SQ_CFG.punchDamage * (0.7 + temper), V.name, V.w.pos, V.strikeAt)
	elseif o.civ then
		local n = GetInt("villagers.hurt.last") + 1
		local b = "villagers.hurt." .. (n % 16) .. "."
		SetString(b .. "target", o.civ.id); SetString(b .. "shape", ""); SetFloat(b .. "amount", SQ_CFG.punchDamage * (0.7 + temper)); SetString(b .. "by", V.name)
		SetFloat(b .. "x", V.w.pos[1]); SetFloat(b .. "y", V.w.pos[2]); SetFloat(b .. "z", V.w.pos[3]); SetFloat(b .. "knock", 3)
		SetInt("villagers.hurt.last", n)
	elseif o.thing and SqApi then
		SqApi.strike(V, o.thing, SQ_CFG.punchDamage * (0.7 + temper))
	end
end

function CALLS.talk_to(V, a)
	local O = villagerByName(a.person)
	if not O or O == V or not O.alive then return "error: nobody by that name" end
	if O.asleep then return "error: " .. O.name .. " is asleep" end
	if VecLength(VecSub(O.w.pos, V.w.pos)) > 40 then return "error: " .. O.name .. " is too far away" end
	V.pendingTalk = {who = O, about = a.about, t = GetTime()}
	SqLife.setOverride(V, {kind = "follow", pos = function() return O.w.pos end, who = O.name, untilT = GetTime() + 40})
	return "ok: going over to " .. O.name
end

function CALLS.end_conversation(V)
	V.engaged = nil
	V.attended = false
	V.coolT = GetTime() + 20
	V.leftPlayer = V.lastTalkP
	if V.conv then SqBrain.leaveConv(V) end
	return "ok"
end


-- ---------------------------------------------------------------- the squad: command, orders, force
-- who commands right now: the first of the list (seniority) on their feet
function SqBrain.leader(team)
	for _, V in ipairs(VB.all or {}) do
		if V.team == team and V.alive and not V.downed and not V.carried then return V end
	end
	return nil
end

-- which way someone heads (for formations): a soldier's walk, a player's look
local function headingOf(w)
	if w.villager then local O = w.villager; return function() return O.w.fwd end end
	if w.player then local pl = w.player; return function() return IsPlayerValid(pl) and QuatRotateVec(GetPlayerTransform(pl).rot, Vec(0, 0, -1)) or nil end end
	return nil
end

local ROE_WORDS = {free = "fire at will", ["return"] = "return fire only", hold = "HOLD FIRE"}

local function statusWord(O)
	if not O.alive then return "DEAD" end
	if O.carried then return "TAKEN by " .. (O.carried.by or "something") end
	if O.downed then return "DOWN" end
	local s = SqLife.doingText(O)
	if O.hp < SQ_CFG.bleedBelow then s = s .. ", badly hurt" elseif O.hp < 80 then s = s .. ", hurt" end
	return s
end

-- the command picture for the state: who commands, your orders, your fire mode; for the one in command, the squad
function SqBrain.commandText(V)
	local L = SqBrain.leader(V.team)
	local t = {}
	if L == V then t[#t + 1] = "You command the squad."
	elseif L then t[#t + 1] = L.name .. " commands the squad."
	else t[#t + 1] = "Nobody is left on their feet to command." end
	local d = SqLife.duty(V)
	if V.order then t[#t + 1] = "Your orders" .. (V.order.by and (" from " .. V.order.by) or "") .. ": " .. (SqLife.want(V, SqLife.hour()).label or "?") .. "." end
	if V.roe ~= "free" then t[#t + 1] = "Your fire mode: " .. (ROE_WORDS[V.roe] or V.roe) .. "." end
	if V.gun and V.gun.rounds then t[#t + 1] = "Rockets left: " .. V.gun.rounds .. "." end
	if L == V then
		local l = {}
		for _, O in ipairs(VB.all) do if O ~= V and O.team == V.team then l[#l + 1] = O.name .. " (" .. statusWord(O) .. ")" end end
		if #l > 0 then t[#t + 1] = "Your people: " .. table.concat(l, "; ") .. "." end
	end
	return table.concat(t, " ")
end

function SqBrain.say(V, text) SetString(reg(V) .. ".say", text) end

-- command passes on when the one who had it falls (or is back): the new one is told, and so is everyone else
function SqBrain.commandTick()
	local L = SqBrain.leader()
	if L == VB.lastLeader then return end
	local old = VB.lastLeader
	VB.lastLeader = L
	if old == nil and not VB.hadLeader then VB.hadLeader = true; return end      -- (the start: no news)
	if not L then return end
	local why = old and (old.alive and (old.name .. " is down") or (old.name .. " is dead")) or "you are back on your feet"
	if old and old.alive and not old.downed and not old.carried then why = old.name .. " is back" end
	if VB.byId[L.id] and (not old or old.k < L.k) then
		SqBrain.happen(L, string.format("%s: you are the senior soldier standing. You command the squad now. Take charge: a short word to the squad, then orders.", why:sub(1, 1):upper() .. why:sub(2)), true,
			{text = "Took command of the squad (" .. why .. ")", importance = 5, kind = "event"})
		L.thinkDue = true
	end
	for _, O in ipairs(VB.all) do
		if O ~= L and O.alive then SqBrain.happen(O, L.name .. " commands the squad now (" .. why .. ").", false) end
	end
end

function CALLS.follow(V, a)
	local w = whom(a.person)
	if not w then return "error: nobody by that name is here" end
	if w.villager == V then return "error: not yourself" end
	if w.thing then return "error: use engage for a creature" end
	if VecLength(VecSub(w.pos(), V.w.pos)) > 60 then return "error: " .. w.name .. " is too far away" end
	V.order = {kind = "follow", who = w.name, pos = w.pos, fwd = headingOf(w)}
	V.override = nil; V.planKey = nil; V.sleepNow = nil
	return "ok: staying with " .. w.name
end

function CALLS.hold(V)
	V.order = {kind = "hold", pos = VecCopy(V.w.pos)}
	V.override = nil; V.planKey = nil
	return "ok: holding here"
end
CALLS.stay = CALLS.hold

function CALLS.resume(V)
	V.order = nil; V.override = nil; V.engage = nil; V.planKey = nil
	return "ok: back to the routine"
end

function CALLS.go_to(V, a)
	local name = a.place or a.person or ""
	local pl = resolvePlace(V, name)
	local run = a.hurry == true or a.hurry == "true"
	if pl then
		SqLife.setOverride(V, {kind = "goto", pos = pl.inside or pl.pos, label = pl.name, run = run, untilT = GetTime() + 150, stayFor = 60})
		return "ok: going to " .. pl.name
	end
	local w = whom(name)
	if not w then return "error: no such place or person here" end
	SqLife.setOverride(V, {kind = "goto", pos = VecCopy(w.pos()), label = "where " .. w.name .. " is", run = run, untilT = GetTime() + 120, stayFor = 30})
	return "ok: going over to " .. w.name
end

function CALLS.fire_mode(V, a)
	local m = ({hold_fire = "hold", return_fire_only = "return", fire_at_will = "free"})[a.mode or ""]
	if not m then return "error: hold_fire, return_fire_only or fire_at_will" end
	V.roe = m
	if m == "hold" then V.fight = nil; V.engage = nil end
	return "ok: " .. ROE_WORDS[m]
end

function CALLS.engage(V, a)
	local w = whom(a.target or a.person)
	if not w then return "error: nothing by that name is here" end
	if V.downed then return "error: you are too weak to fight" end
	if w.thing then
		if w.thing.kind == "soldier" then return "error: that is one of yours" end
		V.engage = {T = {kind = "thing", id = w.thing.id, name = w.name, k = w.thing.kind}, untilT = GetTime() + 120}
		if V.roe == "hold" then V.roe = "return" end
		V.order = (V.order and V.order.kind == "hold") and V.order or nil
		return "ok: going after " .. w.name
	end
	if w.villager then return "error: " .. w.name .. " is one of your own squad" end
	local off = SqCombat.offender(w.name)
	if not off then return "error: " .. w.name .. " has not hurt anyone that the squad knows of: no force against them. Talk to them." end
	if a.force == "weapon" then
		local T = w.player and {kind = "player", player = w.player, name = w.name} or {kind = "civ", id = w.civ.id, name = w.name}
		V.engage = {T = T, untilT = GetTime() + 30}
		return "ok: weapon on " .. w.name .. " (" .. off.what .. ")"
	end
	SqLife.setOverride(V, {kind = "fight", who = w.name, pos = w.pos, player = w.player, civ = w.civ, untilT = GetTime() + SQ_CFG.fightFor})
	return "ok: you go to subdue " .. w.name .. " with your fists (" .. off.what .. ")"
end
CALLS.attack = CALLS.engage

function CALLS.fall_back(V)
	local from = (V.fight and V.fight.lastPos) or V.lastThreat
	if not from then return "error: fall back from what?" end
	V.engage = nil
	SqLife.setOverride(V, {kind = "flee", from = VecCopy(from), dist = 25, untilT = GetTime() + 12, fallBack = true})
	return "ok: falling back"
end
CALLS.flee = CALLS.fall_back

function CALLS.bandage(V, a)
	local w = whom(a.person)
	if not w then return "error: nobody by that name is here" end
	if w.villager == V then return "error: you can't bandage yourself properly" end
	if w.thing then return "error: not that" end
	if V.downed then return "error: you are too weak yourself" end
	if w.villager and not w.villager.alive then return "error: " .. w.name .. " is dead" end
	if w.civ and not w.civ.alive then return "error: " .. w.name .. " is dead" end
	local hurt = (w.villager and w.villager.hp < 95) or (w.player and GetPlayerHealth(w.player) < 0.95) or (w.civ and w.civ.hp < 95)
	if not hurt then return "error: " .. w.name .. " is not hurt" end
	if VecLength(VecSub(w.pos(), V.w.pos)) > 60 then return "error: " .. w.name .. " is too far away" end
	SqLife.setOverride(V, {kind = "tend", who = w.name, pos = w.pos, villager = w.villager, player = w.player, civ = w.civ,
		untilT = GetTime() + 90})
	return "ok: going to bandage " .. w.name
end

-- an order lands: carried out at once by the one it is for (that is what orders are); they hear of it in their state
-- and, when it was for them alone, say a word. giver = {name, pos = function}
local ORDER_WORDS = {follow_me = "follow %s", hold_position = "hold your position", move_to = "move to %t and hold there",
	guard = "guard %t", patrol = "patrol the perimeter", rest = "stand down and rest at the camp", regroup = "regroup on %s",
	engage = "engage %t", hold_fire = "hold your fire", return_fire_only = "return fire only", fire_at_will = "fire at will",
	fall_back = "fall back", bandage = "bandage %t", carry_on = "carry on with the routine", form_column = "form a column behind %s",
	form_line = "form a line abreast of %s", form_wedge = "form a wedge on %s", spread_out = "spread out behind %s"}

function SqBrain.applyOrder(O, what, target, giver)
	local now = GetTime()
	VB.askerPos = O.w.pos
	local w = (target and target ~= "") and whom(target) or nil
	local pl = (target and target ~= "") and resolvePlace(O, target) or nil
	if target == nil or target == "" then pl = nil end
	VB.askerPos = nil
	local move = false
	local FORM = {form_column = "column", form_line = "line", form_wedge = "wedge", spread_out = "spread"}
	if FORM[what] then
		SQ.formation = FORM[what]
		O.order = {kind = "follow", who = giver.name, pos = giver.pos, fwd = giver.fwd, by = giver.name}
		move = true
	elseif what == "follow_me" or what == "regroup" then
		O.order = {kind = "follow", who = giver.name, pos = giver.pos, fwd = giver.fwd, by = giver.name}
		if what == "regroup" then O.engage = nil end
		move = true
	elseif what == "hold_position" then O.order = {kind = "hold", pos = VecCopy(O.w.pos), by = giver.name}; move = true
	elseif what == "move_to" or what == "guard" then
		if pl then O.order = {kind = "guard", place = pl, by = giver.name}
		elseif w then O.order = {kind = "hold", pos = VecCopy(w.pos()), by = giver.name}
		else return nil, "no such place or person: " .. tostring(target) end
		move = true
	elseif what == "patrol" then O.order = {kind = "patrol", by = giver.name}; move = true
	elseif what == "rest" then O.order = {kind = "rest", by = giver.name}; move = true
	elseif what == "engage" then
		if not (w and w.thing) or w.thing.kind == "soldier" then return nil, "no such creature in sight: " .. tostring(target) end
		O.engage = {T = {kind = "thing", id = w.thing.id, name = w.name, k = w.thing.kind}, untilT = now + 120}
		if O.roe == "hold" then O.roe = "return" end
	elseif what == "hold_fire" then O.roe = "hold"; O.engage = nil; O.fight = nil
	elseif what == "return_fire_only" then O.roe = "return"
	elseif what == "fire_at_will" then O.roe = "free"
	elseif what == "fall_back" then
		O.engage = nil
		SqLife.setOverride(O, {kind = "flee", from = VecCopy((O.fight and O.fight.lastPos) or O.lastThreat or giver.pos()), dist = 25, untilT = now + 12, fallBack = true})
	elseif what == "bandage" then
		local r = CALLS.bandage(O, {person = target})
		if r:sub(1, 2) ~= "ok" then return nil, r:gsub("^error: ", "") end
	elseif what == "carry_on" then O.order = nil; O.override = nil; O.engage = nil; move = true
	else return nil, "no such order" end
	if move then
		if O.asleep then SqBrain.wake(O, giver.name) end
		local o = O.override
		if o and (o.kind == "goto" or o.kind == "stay" or o.kind == "follow") then O.override = nil end
		O.sleepNow = nil
		O.planKey = nil
	end
	local words = (ORDER_WORDS[what] or what):gsub("%%s", giver.name == O.name and "them" or "me"):gsub("%%t", (w and w.name) or (pl and pl.name) or tostring(target or "it"))
	return words
end

function CALLS.order(V, a)
	local what = a.what or ""
	local to = (a.to or ""):lower()
	if V.downed then return "error: you are down" end
	local giver = {name = V.name, pos = function() return V.w.pos end, fwd = function() return V.w.fwd end}
	local list = {}
	if to == "squad" or to == "all" or to == "everyone" or to == "" then
		for _, O in ipairs(VB.all) do if O.k > V.k and O.team == V.team and O.alive and not O.downed and not O.carried then list[#list + 1] = O end end
		if #list == 0 then return "error: nobody junior to you is on their feet" end
	else
		local O = villagerByName(a.to)
		if not O then return "error: no soldier called " .. tostring(a.to) end
		if O == V then return "error: just do it yourself" end
		if O.k < V.k then return "error: " .. O.name .. " outranks you - ask, don't order" end
		if not O.alive or O.downed or O.carried then return "error: " .. O.name .. " can't act right now" end
		list[1] = O
	end
	local done, words, err = {}, nil, nil
	for _, O in ipairs(list) do
		local wd, e = SqBrain.applyOrder(O, what, a.target, giver)
		if wd then
			words = wd
			done[#done + 1] = O.name
			SqBrain.happen(O, string.format("%s orders %s: %s. It is done at once.%s", V.name, #list > 1 and "the squad" or "you", wd,
				#list == 1 and " Acknowledge in two or three words." or ""), #list == 1)
		else err = e end
	end
	if #done == 0 then return "error: " .. (err or "that can't be done") end
	-- the squad's routine when the one in command orders everyone to it
	if #list > 1 and SqBrain.leader(V.team) == V then
		if what == "patrol" or what == "rest" then SQ.standing = {kind = what}; SQ.formation = nil
		elseif what == "carry_on" then SQ.standing = nil; SQ.formation = nil end
	end
	-- a whole squad doesn't answer one by one: one of them does, in a word (no request)
	if #list > 1 and SqCombat then SqCombat.bark(list[1 + (VB.ackN or 0) % #list], ({"Copy.", "Roger.", "On it.", "Moving."})[1 + (VB.ackN or 0) % 4], true) end
	VB.ackN = (VB.ackN or 0) + 1
	return "ok: " .. table.concat(done, ", ") .. " - " .. words
end

function CALLS.assess(V, a)
	local k = SqApi.kindByName(a.creature)
	if not k then return "error: no creature by that name" end
	local st = a.stance
	if st ~= "hostile" and st ~= "watch" and st ~= "friendly" then return "error: hostile, watch or friendly" end
	local L = SqBrain.leader()
	if L and L ~= V and SqCombat.stance[k] and L.k < V.k then return "error: " .. L.name .. " already decided that; tell them what you think" end
	SqCombat.stance[k] = st
	local K = SqApi.kinds[k]
	for _, O in ipairs(VB.all) do
		if O ~= V and O.alive then SqBrain.happen(O, string.format("%s says: treat %s as %s%s.", V.name, K.name, st, (a.why or "") ~= "" and (" - " .. a.why) or ""), false) end
	end
	return "ok: the squad treats " .. K.name .. " as " .. st
end

-- (sq_combat.lua) the squad's first sight of a hostile after a quiet spell: the one in command hears of it at once
function SqBrain.contact(V, T, pos)
	local L = SqBrain.leader()
	local d = math.floor(VecLength(VecSub(pos, V.w.pos)))
	if L and L ~= V then
		SqBrain.happen(L, string.format("CONTACT: %s has %s in sight, %s, and %s. It is %s. Give the squad orders if it needs them - a few words - or fight.",
			V.name, T.name, SqBrain.whereWords(L, pos), V.roe == "hold" and "holds fire" or "is firing", (SqCombat.stanceOf(T.k) or "hostile")), true,
			{text = "Contact with " .. T.name, importance = 4, kind = "event"})
	end
	SqBrain.happen(V, string.format("CONTACT: you have %s in sight %d m away%s.", T.name, d, V.roe == "hold" and " (you hold fire)" or " and you open fire"), L == V,
		{text = "Contact with " .. T.name, importance = 4, kind = "event"})
end

function SqBrain.targetGone(V, T, hit)
	local now = GetTime()
	if now < (VB.goneT or 0) then return end
	VB.goneT = now + 15
	local text = string.format("%s is %s. No target in sight.", T.name:sub(1, 1):upper() .. T.name:sub(2), hit and "down or gone" or "gone")
	local L = SqBrain.leader()
	for _, O in ipairs(VB.all) do
		if O.alive then SqBrain.happen(O, text .. (O == L and " Check on your people and the civilians." or ""), O == L, O == V and {text = text, importance = 3, kind = "event"} or nil) end
	end
end

function SqBrain.friendlyFire(V, name)
	local now = GetTime()
	if now < (V.ffT or 0) then return end
	V.ffT = now + 10
	V.fight = nil
	V.scanT = now + 2
	SqBrain.happen(V, "Your shot hit " .. name .. "! You stop firing.", true, {text = "My shot hit " .. name, who = {name}, importance = 5, kind = "event"})
end

-- who or what did harm: a kind of creature is hostile from then on; a person may be met with force for a while
function SqBrain.blame(by, what)
	if not by or by == "" or by == "Someone" or by == "something" then return end
	if villagerByName(by) then return end                      -- (a squadmate's stray shot: theirs to answer for)
	local k = SqApi.kindByName(by)
	if k and k ~= "soldier" then SqCombat.prove(k); return end
	if playerByName(by) or (SqApi.civByName and SqApi.civByName(by)) then SqCombat.offend(by, what) end
end

-- the acts that end a turn of a soldier's own time (SqBrain.calls)
local FINAL_ACTS = {do_activity = true, go_to = true, hold = true, resume = true, talk_to = true, follow = true, fire_mode = true}

function SqBrain.calls()
	local last = GetInt("proxchat.agentcall.last")
	if VB.seenCall > last then VB.seenCall = last end
	while VB.seenCall < last do
		VB.seenCall = VB.seenCall + 1
		local k = "proxchat.agentcall." .. (VB.seenCall % 16) .. "."
		local agent, name = GetString(k .. "agent"), GetString(k .. "name")
		local args = {}
		local ok, keys = pcall(ListKeys, "proxchat.agentcall." .. (VB.seenCall % 16) .. ".arg")
		for _, a in ipairs(ok and keys or {}) do args[a] = GetString(k .. "arg." .. a) end
		if args.hurry == "true" then args.hurry = true end
		local result, finalOk = nil, false
		if agent == SCRIBE then
			result = SqBrain.scribeCall(name, GetString(k .. "args"))
		else
			local V = VB.byAgent[agent]
			if V then
				noteReq()
				local ownTime = V.thinkPending ~= nil       -- (a turn of its own time: SqBrain.calls marks the act final)
				V.thinkPending = nil
				V.lastCallFrom = GetString(k .. "from")
				finalOk = ownTime and V.lastCallFrom == "" and not V.conv
				if not V.alive then result = "error: you are dead"
				elseif name == "feel_about_creature" and SqApi then
					local kk = SqApi.kindByName(args.creature)
					result = kk and SqApi.setFeel(V, kk, args.feeling, tonumber(args.fear_multiplier), tonumber(args.fear_bonus), args.why)
						or "error: no creature by that name"
				elseif name == "feel_about" and SqApi and (args.feeling or "") ~= "" and SqApi.kindByName(args.person) then
					-- (a creature or thing of another mod: their own view of it, sq_api.lua)
					result = SqApi.setFeel(V, SqApi.kindByName(args.person), args.feeling, tonumber(args.fear_multiplier),
						tonumber(args.fear_bonus), args.why)
				elseif CALLS[name] then
					VB.askerPos = V.w.pos                  -- (whom: the nearest creature of a name to the caller)
					local okc, r = pcall(CALLS[name], V, args, GetString(k .. "args"))
					VB.askerPos = nil
					result = okc and r or ("error: " .. tostring(r))
				elseif SqMemory and SqMemory.onCall then
					local okc, r = pcall(SqMemory.onCall, V.id, name, GetString(k .. "args"))
					if okc and r == nil then r = "error: you can't do that" end
					result = okc and r or ("error: " .. tostring(r))
				else
					result = "error: you can't do that"
				end
			end
		end
		if result then
			SetString(k .. "result", result)
			-- (API 23, Proximity Comms' message 2026-11-16: Koetama 0.5.16 can end a turn after a function result - one model
			-- request instead of two or three.) Only the act of a villager's own time ("nobody asked you anything ... say
			-- nothing aloud"): no follow-up is needed there, and those turns are most of a village's requests. Errors keep
			-- the follow-up (the model tries again); set_goals too (do_activity comes after it); conversations always.
			if finalOk and FINAL_ACTS[name] and result:sub(1, 2) == "ok" and GetBool("proxchat.agentfinal") then
				SetBool(k .. "final", true)
			end
		end
	end
end

-- ---------------------------------------------------------------- replies
function SqBrain.replies(V)
	local r = reg(V)
	local n = GetInt(r .. ".replyn")
	if n ~= (V.replyn or 0) then
		local fresh = V.replyn ~= nil
		V.replyn = n
		if fresh then
			noteReq()
			V.thinkPending = nil
			local text = GetString(r .. ".reply")
			V.lastReply, V.lastReplyT = text, GetTime()
			if text ~= "" then
				V.lineT = V.lineT or {}
				V.lineT[#V.lineT + 1] = GetTime()
				while #V.lineT > 6 do table.remove(V.lineT, 1) end
			end
			V.talkUntil = GetTime() + math.min(6, 1 + #text / 14)
			-- who it answered: players (ids) and agents (speaker numbers 3000+)
			local p = nil
			for id in GetString(r .. ".replyfrom"):gmatch("%d+") do
				local x = tonumber(id)
				if x < 3000 and IsPlayerValid(x) then p = x end
			end
			if p then
				V.talkedWith = V.talkedWith or {}
				V.talkedWith[p] = GetTime()
				V.engaged = {pos = function() return GetPlayerTransform(p).pos end, untilT = GetTime() + 25, player = p}
				V.lastTalkP = p
				if V.asleep then
					SqBrain.wake(V, GetPlayerName(p))
				end
				if SqMemory and SqMemory.meet then pcall(SqMemory.meet, V.id, GetPlayerName(p), V.place and V.place.name, "player") end
			end
		end
	end
	if GetString(r .. ".live") ~= "" then V.talkUntil = math.max(V.talkUntil or 0, GetTime() + 0.4) end
	local err = GetString(r .. ".error")
	if err ~= "" then
		V.lastErr, V.lastWhy = err, GetString(r .. ".why")
		ClearKey(r .. ".error"); ClearKey(r .. ".why")
		-- out of budget: the whole village freezes (main.lua) with the reason over their heads, and tries again in 10 min;
		-- another error: nothing said (a canned line from twelve mouths at once was the bug)
		if err == "budget" then VB.budgetUntil = GetTime() + 600 end
	end
end

function SqBrain.wake(V, by)
	if not V.asleep then return end
	V.asleep = false
	V.posture = "stand"
	if V.lie then SqNav.warp(V.w, V.lie.floor or V.w.pos) end
	V.lie = nil
	SqLife.setOverride(V, {kind = "stay", untilT = GetTime() + 60})
	if SqMemory and SqMemory.add then
		pcall(SqMemory.add, V.id, {text = (by or "Someone") .. " woke me up in the night", who = {by}, importance = 3, kind = "event"})
	end
end

-- ---------------------------------------------------------------- without the LLM: a line of their own when named
local GENERIC = {
	named = {"Hm?", "What is it?", "I'm busy.", "Yes?", "Not now.", "What do you want?"},
	puzzled = {"Eh? I lost my thought.", "Hm. Never mind.", "Where was I..."},
	hurt = {"Ow! What are you doing?!", "Help! Help!", "Stop that!"},
	fire = {"Fire! FIRE!", "Something's burning!", "Fire! Get water!"},
	scared = {"Run! RUN!", "Lantern save us!", "Get away from it!", "What in the world is that?!"},
}

-- (no canned lines any more: without the AI the villagers freeze, the reason over their heads; kept for the tables)
function SqBrain.fallbackLine(V, kind)
	return nil
end

-- ---------------------------------------------------------------- overhearing (the user, 2026-11-14: "did you implement
-- an ability for villagers to tell whether they should respond to a speech?") A line said near villagers it did not
-- reach (not named, not facing the speaker, not talking with them) is judged here, in code, for each of them: their
-- trade, places, faith, likes and dislikes, the people they are tied to, a question to the whole room, how near, how
-- nosy. At most one gets it, as "you overheard ..." - and may still say nothing. No scoring requests.
local STOP = {about = 1, after = 1, again = 1, their = 1, there = 1, these = 1, those = 1, which = 1, ["while"] = 1, would = 1,
	could = 1, should = 1, where = 1, other = 1, people = 1, village = 1, someone = 1, something = 1, never = 1, always = 1,
	every = 1, being = 1, before = 1, because = 1, through = 1, still = 1, think = 1, things = 1, strangers = 1}

local function addWords(set, s, w)
	for word in tostring(s or ""):lower():gmatch("%a%a%a%a+") do
		if not STOP[word] then set[word] = math.max(set[word] or 0, w) end
	end
end

local function interests(V)
	if V.interests then return V.interests end
	local set = {}
	local p = V.p
	addWords(set, p.role, 1.2); addWords(set, p.rank, 1.0); addWords(set, "squad soldier orders contact creature wounded", 1.0)
	for _, s in ipairs(p.likes or {}) do addWords(set, s, 1.3) end
	for _, s in ipairs(p.dislikes or {}) do addWords(set, s, 1.5) end
	for _, t in ipairs(p.ties or {}) do
		local o = SqBrain.personById(t.who)
		if o then addWords(set, o.name, 1.5) end
	end
	addWords(set, p.mission, 0.8)
	local wp = SqLife.workPlace(V)
	if wp then addWords(set, wp.name, 1.0) end
	V.interests = set
	return set
end

local ROOM = {"anyone", "anybody", "everyone", "everybody", "you all", "who here", "somebody", "any of you", "hello", "hey"}

function SqBrain.overhear(text, who, pos, radius, speakerP, speakerAgent)
	local now = GetTime()
	if now < (VB.overT or 0) or not ambientOk() then return end
	local low = text:lower()
	local named = false
	for _, V in ipairs(VB.all) do if SqBrain.saysName(low, V.name) then named = true end end
	if named then return end                                          -- (said to someone by name: they got it)
	local room = 0
	for _, w in ipairs(ROOM) do if low:find(w, 1, true) then room = 1.2 end end
	if low:find("?", 1, true) and room > 0 then room = 1.6 end
	local best, bs = nil, 0
	for _, V in ipairs(VB.all) do
		local d = VecLength(VecSub(V.w.pos, pos))
		local reached = V.attended or (V.engaged and V.engaged.player and V.engaged.player == speakerP)
			or (speakerAgent and V.conv and SqBrain.convHas(V.conv, speakerAgent))
			or V.agent == speakerAgent
		if V.alive and not V.asleep and not reached and d < math.min(radius, 14) and now > (V.overT or 0) then
			local s = room
			local set = interests(V)
			for word in low:gmatch("%a%a%a%a+") do s = s + (set[word] or 0) end
			s = s + (d < 6 and 0.5 or 0) - (d > 10 and 0.5 or 0) + 0.6 * (SqBrain.chatty(V) - 1)
			-- (the user: not "ones behind walls that I can't even see") out of the speaker's sight: much less likely
			if not SqPerceive.clear(VecAdd(pos, Vec(0, 1.6, 0)), VecAdd(V.w.pos, Vec(0, 1.5, 0))) then s = s - 1.0 end
			if speakerAgent then s = s - 0.5 end                      -- (villagers' own talk: butting in is rarer)
			if s > bs then best, bs = V, s end
		end
	end
	if not best or bs < SQ_CFG.overhearMin then return end
	VB.overT = now + 8
	best.overT = now + 40
	best.butted = now
	local to = speakerAgent and "" or " near you"
	SqBrain.event(best, string.format('[You overheard %s say%s: "%s"] Butt in only if it really concerns you or you cannot help yourself; otherwise say nothing and carry on.',
		who, to, text:sub(1, 300)))
end

local function saidEvents()
	local last = GetInt("proxchat.said.last")
	if VB.seenSaid > last or VB.seenSaid == 0 then VB.seenSaid = last; return end
	while VB.seenSaid < last do
		VB.seenSaid = VB.seenSaid + 1
		local k = "proxchat.said." .. (VB.seenSaid % 16) .. "."
		local text = GetString(k .. "text"):lower()
		local pos = Vec(GetFloat(k .. "x"), GetFloat(k .. "y"), GetFloat(k .. "z"))
		local radius = GetFloat(k .. "radius")
		if radius <= 0 then radius = 25 end
		local agent = GetString(k .. "agent")
		if SqMemory and SqMemory.heard then
			local who = "Someone"
			if agent ~= "" then
				who = GetString("proxchat.agent." .. agent .. ".name")
				if who == "" then who = agent end
			else
				local p = GetInt(k .. "player")
				if p > 0 and IsPlayerValid(p) then who = GetPlayerName(p) end
			end
			local raw = GetString(k .. "text")
			for _, V in ipairs(VB.all) do
				if V.alive and not V.asleep and VecLength(VecSub(pos, V.w.pos)) < radius then
					pcall(SqMemory.heard, V.id, who, raw, V.place and V.place.name)
				end
			end
			-- (villagers' own lines: who answers or joins is SqBrain.pickListener's call, in the turns)
			if SqBrain.ready() and agent == "" and not GetBool("proxchat.agentscores") and SqBrain.groupAddress(raw) then
				-- (the faced villager hears it directly and answers; a named one hears its name and answers by itself;
				--  the rest in earshot and in sight are queued, nearest first)
				local first, list, cands = nil, {}, {}
				local sp = GetInt(k .. "player")
				local eye = (sp > 0 and IsPlayerValid(sp)) and GetPlayerEyeTransform(sp).pos or VecAdd(pos, Vec(0, 1.6, 0))
				for _, V in ipairs(VB.all) do
					local d = VecLength(VecSub(V.w.pos, pos))
					if V.alive and not V.asleep and not V.downed and not V.conv and d < math.min(radius, 15) then
						if V.attended then first = V
						elseif not SqBrain.saysName(raw, V.name) and SqPerceive.clear(eye, VecAdd(V.w.pos, Vec(0, 1.5, 0))) then
							cands[#cands + 1] = {V = V, d = d}
						end
					end
				end
				table.sort(cands, function(a, b) return a.d < b.d end)
				for _, cd in ipairs(cands) do if #list < SQ_CFG.groupMax - 1 then list[#list + 1] = cd.V end end
				SqBrain.queueAnswers(who, raw, first, list)
			end
			if SqBrain.ready() and agent == "" and not GetBool("proxchat.agentscores") then
				pcall(SqBrain.overhear, raw, who, pos, radius, agent == "" and GetInt(k .. "player") or nil, agent ~= "" and agent or nil)
			end
		end
		if agent == "" then
			for _, V in ipairs(VB.all) do
				if V.alive and SqBrain.saysName(text, V.name) and VecLength(VecSub(pos, V.w.pos)) < radius then
					if not SqBrain.ready() and GetTime() > (V.fallbackT or 0) then
						V.fallbackT = GetTime() + 5
						local f = SqBrain.fallbackLine(V, "named")
						if f then SetString(reg(V) .. ".say", f) end
					end
				end
			end
		end
	end
end

-- ---------------------------------------------------------------- attention: who a player is facing close by
-- who each player is talking to (the user, 2026-11-14: "detect who is the closest villager to the speaker ... distance
-- ranking and whether they're in my line of sight"): without a scoring Koetama this is the ONLY villager that hears a
-- player's everyday lines (the rest hear their name): the one the player faces within attendDist, else the one already
-- talking with them, else the closest one the player can see within 8 m
local function attention()
	for _, V in ipairs(VB.all) do V.attended = false end
	for _, p in ipairs(GetAllPlayers()) do
		local e = GetPlayerEyeTransform(p)
		local fwd = QuatRotateVec(e.rot, Vec(0, 0, -1))
		local faced, fc, talking, nearest, nd = nil, 0.9, nil, nil, 8
		for _, V in ipairs(VB.all) do
			if V.alive and not V.asleep then
				local head = VecAdd(V.w.pos, Vec(0, 1.5, 0))
				local to = VecSub(head, e.pos)
				local d = VecLength(to)
				if d < SQ_CFG.attendDist and d > 0.1 then
					local c = VecDot(VecScale(to, 1 / d), fwd)
					if c > fc and SqPerceive.clear(e.pos, head) then faced, fc = V, c end
				end
				if V.engaged and V.engaged.player == p and GetTime() < V.engaged.untilT and d < 12 then talking = V end
				if d < nd and SqPerceive.clear(e.pos, head) then nearest, nd = V, d end
			end
		end
		local who = faced or talking or nearest
		if who then who.attended = true end
	end
end

-- ---------------------------------------------------------------- the conversation director
local function pairKey(a, b) if a.id < b.id then return a.id .. ":" .. b.id end return b.id .. ":" .. a.id end

local function free(V)
	local o = V.override
	local settled = not o or (o.kind == "goto" and o.phase == "there")            -- (at what they chose to do)
	return V.alive and not V.asleep and not V.conv and settled and V.mode ~= "engaged" and not V.thinkPending
		and not V.fight and not V.downed and not V.carried and GetTime() > (V.coolT or 0)
end

local function topic(A, B)
	local opts = {}
	for _, t in ipairs(A.p.ties or {}) do
		if t.who == B.id then opts[#opts + 1] = "how things stand between you two (" .. (t.kind or "") .. ": " .. (t.note or "") .. ")" end
	end
	if A.p.mission then opts[#opts + 1] = "something to do with what you are after (" .. A.p.mission .. ") - a hint, not all of it" end
	if SqMemory and SqMemory.topicFor then
		local ok, s = pcall(SqMemory.topicFor, A.id, B.id)
		if ok and s then opts[#opts + 1] = s; opts[#opts + 1] = s end
	end
	if SQ_UNIT and SQ_UNIT.banter and #SQ_UNIT.banter > 0 then
		local b = SQ_UNIT.banter[SqRand(#SQ_UNIT.banter)]
		opts[#opts + 1] = b
		if (A.p.humor or 0.5) >= 0.6 then opts[#opts + 1] = "a joke at " .. B.name .. "'s expense, or about " .. b end
	end
	local P = A.lastP
	for _, th in ipairs(P and P.things or {}) do
			if th.kind == "civ" and th.sense == "seen" then opts[#opts + 1] = "the civilian " .. th.name:gsub(" %b()", "") .. " you can see" end
	end
	if #opts == 0 then return "whatever is on your mind" end
	return opts[SqRand(#opts)]
end

-- (the user, 2026-11-14: Mochi and Duchess "spoke too fast"; "make sure they can tell when to leave a conversation")
-- The brain runs villager conversations turn by turn (no agent-to-agent hearing): when one has spoken, the other is
-- asked after a reading pause (SqBrain.pause); every turn may be the last - a goodbye with end_conversation, an answer
-- without words, or the turn limit (by both talkers' talkativeness) ends it.
function SqBrain.pause(text)
	return math.max(SQ_CFG.convPauseMin, math.min(SQ_CFG.convPauseMax, 2.5 + #(text or "") * 0.055)) + SqRand() * 1.5
end

function SqBrain.convHas(c, agent)
	for _, M in ipairs(c.members) do if M.agent == agent then return true end end
	return false
end

local function speakerNum(V) return GetInt(reg(V) .. ".player") end

local function joinConv(c, V, S)
	if V.conv == c then return end
	c.members[#c.members + 1] = V
	V.conv = c
	c.maxTurns = c.maxTurns + 1
	c.maxSec = (c.maxSec or SQ_CFG.convMax) + 15
	V.engaged = {pos = function() return (c.lastSpeaker or S).w.pos end, untilT = c.startT + c.maxSec}
	for _, M in ipairs(c.members) do if M.engaged then M.engaged.untilT = c.startT + c.maxSec end end
	SqBrain.keys(V)
end

function SqBrain.startConv(A, B, about)
	local scale = (SQ_CFG.talkScale or {})[SQ_CFG.talkLength or 2] or 1
	local turns = math.floor((1.5 + 2.2 * (SqBrain.chatty(A) + SqBrain.chatty(B)) / 2 + SqRand() * 1.5) * scale)
	local c = {members = {A, B}, a = A, b = B, startT = GetTime(), lastT = GetTime(), turn = 1,
		maxTurns = math.max(2, turns), asked = A, addressed = B}
	c.maxSec = math.max(SQ_CFG.convMax, 30 + 15 * c.maxTurns)
	VB.convs[#VB.convs + 1] = c
	A.conv, B.conv = c, c
	VB.pairT[pairKey(A, B)] = GetTime()
	A.engaged = {pos = function() return (c.lastSpeaker ~= A and c.lastSpeaker or B).w.pos end, untilT = GetTime() + c.maxSec}
	B.engaged = {pos = function() return (c.lastSpeaker or A).w.pos end, untilT = GetTime() + c.maxSec}
	SqBrain.keys(A); SqBrain.keys(B)
	c.askedN = GetInt(reg(A) .. ".replyn")
	local where = A.place and (" at " .. A.place.name) or ""
	SqBrain.event(A, string.format(SqBrain.TALK.open, B.name, where, B.name, about or topic(A, B)))
end

-- who answers villager S's line (the same rules as for a player's line): the line's relevance to each villager in
-- earshot (the model's scores when Koetama scores, else words they care about), a name said, being in the talk,
-- the distance rank from S and a clear line from S's eyes. Members of the talk are favoured; another villager joins
-- only when named or really concerned.
function SqBrain.pickListener(S, text, c)
	local now = GetTime()
	local R = SQ_RUBRIC
	local sn = speakerNum(S)
	local eye = VecAdd(S.w.pos, Vec(0, 1.6, 0))
	local cands = {}
	for _, V in ipairs(VB.all) do
		local member = c and V.conv == c and not (c.passed and c.passed[V])
		local free = not V.conv and not V.downed and not (V.engaged and V.engaged.player) and not V.thinkPending
			and now > (V.coolT or 0)
		if V ~= S and V.alive and not V.asleep and (member or free) then
			local d = VecLength(VecSub(V.w.pos, S.w.pos))
			if d < SQ_CFG.convHear then
				local named = SqBrain.saysName(text, V.name)
				local rel
				local hs = V.heardScore
				if hs and hs.from == sn and now - hs.t < 8 then
					rel = hs.margin + R.answerAt                            -- (the model's relevance, the judge's sum)
					if hs.ended and member then rel = rel - 1.0 end
				else
					rel = 0
					local set = interests(V)
					for word in (text or ""):lower():gmatch("%a%a%a%a+") do rel = rel + (set[word] or 0) * 0.3 end
					if named then rel = rel + R.named + 0.5 end
				end
				cands[#cands + 1] = {V = V, d = d, member = member, named = named,
					score = rel + (member and SQ_CFG.convMemberBonus or 0) + (named and 0.6 or 0)}
			end
		end
	end
	table.sort(cands, function(a, b) return a.d < b.d end)
	local best = nil
	for i, k in ipairs(cands) do
		if not k.named then
			local seen = SqPerceive.clear(eye, VecAdd(k.V.w.pos, Vec(0, 1.5, 0)))
			k.score = k.score + (R.rank[i] or R.rankLater) + (seen and R.seen or R.unseen)
		end
		if k.member or k.named or k.score >= SQ_CFG.convJoinAt then
			if not best or k.score > best.score then best = k end
		end
	end
	return best and best.V or nil, best and not best.member
end

-- the conversations' turns (every tick)
function SqBrain.convTick()
	local now = GetTime()
	for i = #VB.convs, 1, -1 do
		local c = VB.convs[i]
		local S = c.asked
		local alive = 0
		for _, M in ipairs(c.members) do if M.alive and M.conv == c then alive = alive + 1 end end
		if alive < 2 or now - c.startT > (c.maxSec or SQ_CFG.convMax) then SqBrain.endConv(c)
		elseif c.dueT then
			-- the pause is over: whoever the line concerns most answers (a player talking to a member holds it)
			local busy = false
			for _, M in ipairs(c.members) do if M.engaged and M.engaged.player then busy = true end end
			if busy then c.dueT = now + 2
			elseif now >= c.dueT then
				c.dueT = nil
				local L, joins = SqBrain.pickListener(c.lastSpeaker or S, c.lastText, c)
				if not L then SqBrain.endConv(c)
				else
					if joins then joinConv(c, L, S) end
					c.turn = c.turn + 1
					c.asked = L
					c.askedN = GetInt(reg(L) .. ".replyn")
					c.lastT = now
					local last = c.turn >= c.maxTurns
					local others = #c.members > 2
					local intro = (joins and ('[%s says nearby: "%s"] It concerns you - you may join in. '):format(S.name, c.lastText or "..."))
						or (others and ('[%s says: "%s"] '):format(S.name, c.lastText or "..."))
						or ('[%s says to you: "%s"] '):format(S.name, c.lastText or "...")
					SqBrain.event(L, intro .. (last and SqBrain.TALK.last or SqBrain.TALK.answer))
				end
			end
		else
			-- waiting for the asked one's line
			local n = GetInt(reg(S) .. ".replyn")
			if n ~= c.askedN then
				c.askedN = n
				local text = GetString(reg(S) .. ".reply")
				if c.ended or c.turn >= c.maxTurns then SqBrain.endConv(c)
				elseif text == "" then
					-- (passed: in a group the turn goes on to someone else; between two it is over)
					c.passed = c.passed or {}
					c.passed[S] = true
					local left = 0
					for _, M in ipairs(c.members) do if M ~= c.lastSpeaker and not c.passed[M] then left = left + 1 end end
					if #c.members <= 2 or left == 0 then SqBrain.endConv(c) else c.dueT = now + 1.0 end
				else
					c.lastText, c.lastSpeaker = text, S
					c.passed = nil
					c.dueT = now + SqBrain.pause(text)
				end
			elseif now - c.lastT > 30 then
				SqBrain.endConv(c)                              -- (no answer: the moment has passed)
			end
		end
	end
end

-- one member leaves (end_conversation); two left: the talk is over
function SqBrain.leaveConv(V)
	local c = V.conv
	if not c then return end
	if #c.members <= 2 then c.ended = true; return SqBrain.endConv(c) end
	for i, M in ipairs(c.members) do if M == V then table.remove(c.members, i) break end end
	V.conv, V.engaged = nil, nil
	V.coolT = GetTime() + 30
	V.thinkDue = true
	SqBrain.keys(V)
	if c.asked == V then c.asked = c.lastSpeaker ~= V and c.lastSpeaker or c.members[1]; c.dueT = GetTime() + 1 end
end

function SqBrain.endConv(c)
	for i, x in ipairs(VB.convs) do if x == c then table.remove(VB.convs, i) break end end
	for _, V in ipairs(c.members) do
		if V.conv == c then
			V.conv = nil
			V.engaged = nil
			V.coolT = GetTime() + 30
			V.thinkDue = true
			SqBrain.keys(V)
		end
	end
	if SqMemory and SqMemory.meet and c.lastT > c.startT + 1 then
		local where = c.members[1].place and c.members[1].place.name
		for _, A in ipairs(c.members) do
			for _, B in ipairs(c.members) do
				if A ~= B then pcall(SqMemory.meet, A.id, B.name, where, "villager") end
			end
		end
	end
end

-- ---------------------------------------------------------------- their own time: the villager decides what next
local function thinkText(V)
	local h = SqLife.hour()
	local L = SqBrain.leader()
	local l = {"[Your own time - nothing is happening and nobody asked you anything.] You are " .. SqLife.doingText(V) .. "."}
	l[#l + 1] = SqBrain.commandText(V)
	local dil = (SQ_CFG.diligence or {})[V.id] or 0.6
	local routine = SqLife.want(V, h)
	if not V.order and routine and routine.label then
		if dil >= 0.75 then l[#l + 1] = "The routine at this hour: " .. routine.label .. "."
		elseif dil <= 0.55 then l[#l + 1] = "The routine at this hour: " .. routine.label .. " - though you would not mind a break if nobody is looking."
		else l[#l + 1] = "The routine at this hour: " .. routine.label .. "." end
	end
	if L == V then
		l[#l + 1] = "You command: look at where your people are and what they do. If the squad should do something else - guard a place, escort someone, rest, look for someone missing - give orders with order. If all is well, leave them be."
	end
	if V.p.mission and SqRand() < 0.3 then l[#l + 1] = "On your mind: " .. V.p.mission end
	if SqMemory and SqMemory.topicFor and SqRand() < 0.3 then
		local ok, s = pcall(SqMemory.topicFor, V.id)
		if ok and s then l[#l + 1] = "You keep thinking about: " .. s end
	end
	if (V.p.humor or 0.5) >= 0.6 and SqRand() < 0.4 then l[#l + 1] = "You are in the mood for a joke with whoever is near (talk_to)." end
	l[#l + 1] = "What do you do next? Act with a function (do_activity, go_to, talk_to a squadmate, follow, hold, or resume) - or do nothing if you are where you should be. Say nothing aloud unless you speak to someone near you."
	return table.concat(l, " ")
end

local function thinker()
	local now = GetTime()
	if SQ_CFG.thinkPerMinute <= 0 then return end                      -- (Quiet: lives by routine)
	if GetString("proxchat.agents") ~= "ready" or not ambientOk() then return end
	if now < (VB.nextThinkT or 0) then return end
	local pick, pickT = nil, math.huge
	for _, V in ipairs(VB.all) do
		if V.thinkPending and now - V.thinkPending > 40 then V.thinkPending = nil end
		local busy = not V.alive or V.asleep or V.conv or V.thinkPending or (V.engaged and V.engaged.player and now < V.engaged.untilT)
			or (V.override and (V.override.kind == "fire" or V.override.kind == "fetch" or V.override.kind == "flee" or V.override.kind == "tend"))
			or V.fight or V.carried or V.downed or (SqCombat and SqCombat.inContact())
		if not busy then
			V.nextThink = V.nextThink or (now + 4 + V.k * 6)
			local due = V.thinkDue and now or V.nextThink
			if due <= now and due < pickT then pick, pickT = V, due end
		end
	end
	if not pick then return end
	VB.nextThinkT = now + 60 / SQ_CFG.thinkPerMinute
	pick.thinkPending = now
	pick.thinkDue = false
	pick.nextThink = now + SQ_CFG.thinkEvery * (0.7 + 0.6 * SqRand())
	SqBrain.event(pick, thinkText(pick))
end

local function director()
	local now = GetTime()
	for i = #VB.convs, 1, -1 do
		local c = VB.convs[i]
		if not c.a.alive or not c.b.alive then SqBrain.endConv(c) end
	end
	-- a villager who asked to talk to someone (talk_to) and got there
	for _, V in ipairs(VB.all) do
		local t = V.pendingTalk
		if t and (now - t.t > 40 or not t.who.alive) then V.pendingTalk = nil
		elseif t and VecLength(VecSub(t.who.w.pos, V.w.pos)) < 3 and not t.who.conv and not t.who.asleep then
			V.pendingTalk = nil
			V.override = nil
			SqBrain.startConv(V, t.who, t.about)
		end
	end
	if SQ_CFG.convPerMinute <= 0 or now < (VB.nextConv or 0) or not ambientOk() or (SqCombat and SqCombat.inContact()) then return end
	VB.nextConv = now + 60 / SQ_CFG.convPerMinute
	-- pairs close together, with a player in earshot, not too soon again
	local cands = {}
	for i, A in ipairs(VB.all) do
		if free(A) then
			for j, B in ipairs(VB.all) do
				if j ~= i and free(B) then
					local d = VecLength(VecSub(A.w.pos, B.w.pos))
					local same = A.place and A.place == B.place and A.mode == "at" and B.mode == "at"
					if d < 3.5 or (same and d < 10) then
						if now - (VB.pairT[pairKey(A, B)] or -1e9) > SQ_CFG.pairCooldown then cands[#cands + 1] = {A, B} end
					end
				end
			end
		end
	end
	if #cands == 0 then return end
	local pick = cands[SqRand(#cands)]
	SqBrain.startConv(pick[1], pick[2])
end

-- off-screen social life, no LLM: villagers together with no player near pass on news (SqMemory.gossip)
local function gossip()
	local now = GetTime()
	if now < (VB.nextGossip or 0) then return end
	VB.nextGossip = now + 20
	if not (SqMemory and SqMemory.gossip) then return end
	for i, A in ipairs(VB.all) do
		for j, B in ipairs(VB.all) do
			if j > i and A.alive and B.alive and not A.asleep and not B.asleep and A.place and A.place == B.place
				and not ambientOk() then
				local k = "g" .. pairKey(A, B)
				if now - (VB.pairT[k] or -1e9) > 180 then
					VB.pairT[k] = now
					pcall(SqMemory.gossip, A.id, B.id, A.place.name)
				end
			end
		end
	end
end

-- ---------------------------------------------------------------- memory: the scribe at night, a fresh window by day
local function scribeKeys()
	if not (SqMemory and SqMemory.SCRIBE_PERSONA) then return end
	local r = "proxchat.agent." .. SCRIBE
	put(r .. ".persona", SqMemory.SCRIBE_PERSONA)
	put(r .. ".name", "Scribe")
	put(r .. ".character", "false")
	put(r .. ".hears", "none")
	put(r .. ".stream", "false")
	put(r .. ".max_words", "500")
	local sf = SqMemory.SCRIBE_FUNCTIONS
	if type(sf) == "table" then sf = "[" .. table.concat(sf, ",\n") .. "]" end
	put(r .. ".functions", sf or "[]")
end

function SqBrain.scribeCall(name, argsJson)
	local id = VB.scribe.busy
	VB.scribe.busy = nil
	if not id then return "error: no job" end
	if SqMemory and SqMemory.sleepResult then
		local ok, r = pcall(SqMemory.sleepResult, nil, argsJson)
		if ok then return r or "ok" end
		return "error: " .. tostring(r)
	end
	return "ok"
end

-- the night: villagers asleep for a while are planned once a night (SqMemory.nightPlan: at most JOBS_PER_NIGHT get a
-- scribe job, the LLM's output budget); the rest are done locally. One job at a time: .forget, then the job as an
-- event; no consolidate call within 30 s -> done locally.
local function nightKey() local h = SqLife.hour(); return SqLife.day() - (h < 12 and 1 or 0) end

local function scribeTick()
	if not SqMemory or not SqMemory.sleepJob then return end
	local now = GetTime()
	local sc = VB.scribe
	if sc.busy then
		if now - sc.sentT < 30 then return end
		pcall(SqMemory.sleepLocal, sc.busy)                      -- (no answer: the night without the LLM)
		sc.busy = nil
	end
	if now < (sc.planT or 0) then return end
	sc.planT = now + 5
	local nk = nightKey()
	local due = {}
	for _, V in ipairs(VB.all) do
		if V.alive and V.asleep and V.nightDone ~= nk and now - (V.asleepSince or now) > 20 then due[#due + 1] = V end
	end
	if #due > 0 then
		local ids = {}
		for _, V in ipairs(due) do ids[#ids + 1] = V.id; V.nightDone = nk end
		local llm = {}
		if SqBrain.ready() and SqMemory.nightPlan then
			sc.used = sc.used or {}
			local left = SqMemory.JOBS_PER_NIGHT - (sc.used[nk] or 0)
			if left > 0 then
				local ok, plan = pcall(SqMemory.nightPlan, ids, left)
				for _, id in ipairs(ok and plan or {}) do llm[id] = true end
			end
		end
		sc.queue = sc.queue or {}
		for _, id in ipairs(ids) do
			if llm[id] then sc.queue[#sc.queue + 1] = id; sc.used[nk] = (sc.used[nk] or 0) + 1
			else pcall(SqMemory.sleepLocal, id) end
		end
	end
	local id = sc.queue and table.remove(sc.queue, 1)
	if id then
		local ok, job = pcall(SqMemory.sleepJob, id)
		if ok and job and job ~= "" and SqBrain.ready() then
			sc.busy, sc.sentT = id, now
			SetBool("proxchat.agent." .. SCRIBE .. ".forget", true)
			SetString("proxchat.agent." .. SCRIBE .. ".event", job)
			noteReq()
		end
	end
end

-- ---------------------------------------------------------------- damage
-- what their gear lets through: the Inventory's own rule for players, taken = damage x the product of (1 - armour)
-- of the pieces worn (inventory.clothing.<id>.armor); fire goes through
function SqBrain.armour(V)
	local k = 1
	if not SqWear then return k end
	local resting = V.posture == "sit" or V.posture == "lie"
	for _, item in ipairs(SqWear(V.id, resting)) do
		k = k * (1 - math.max(0, math.min(0.9, GetFloat("inventory.clothing." .. item .. ".armor"))))
	end
	return k
end

function SqBrain.hurt(V, dmg, by, from, point)
	if not V.alive then return end
	if by ~= "the fire" then dmg = dmg * SqBrain.armour(V) end
	V.hp = V.hp - dmg
	V.hitN = (V.hitN or 0) + 1                                   -- (every machine spurts blood at lastHit)
	V.lastHit = point and VecCopy(point) or VecAdd(V.w.pos, Vec(0, 1.1, 0))
	-- (the user, 2026-11-15: "I don't think they get knock back either") a shove away from where the hit came from,
	-- by the damage (or the weapon's own knockback, SqBrain.knockNext), applied in main.lua's server.update
	local src = from or point
	if src and not V.downed and V.posture ~= "lie" then
		local away = VecSub(V.w.pos, src)
		away[2] = 0
		if VecLength(away) < 0.05 then away = VecScale(V.w.fwd, -1) end
		local speed = SqBrain.knockNext or math.max(1.0, math.min(7, dmg * 0.13))
		SqBrain.knockNext = nil
		V.knock = {vel = VecScale(VecNormalize(away), speed), untilT = GetTime() + 0.35}
		if V.posture == "sit" then V.posture = "stand"; V.mode = "go"; V.planKey = nil end
	end
	-- (the user, 2026-11-14: "when they're hurt (low health), blood should show and they should look weak") too weak to
	-- stand: they collapse where they are until someone bandages them back over downAbove
	if V.hp > 0 and V.hp < SQ_CFG.downBelow and not V.downed then SqBrain.collapse(V) end
	V.lastThreat = from and VecCopy(from) or V.lastThreat
	V.hurtT = GetTime()
	SqBrain.blame(by, "hurt " .. V.name)
	if V.asleep then SqBrain.wake(V, by) end
	if V.hp <= 0 then
		V.hp = 0
		V.alive = false
		V.diedT = GetTime()
		V.goneT = GetTime() + 25
		SqNav.stop(V.w)
		SqPlaces.release(V.id)
		V.fight, V.engage = nil, nil
		if SqCombat and SqCombat.drop then pcall(SqCombat.drop, V) end
		SqBrain.happen(V, string.format("%s has killed you. You are dying: say your last words.", by or "Something"), true)
		SqBrain.witness("death:" .. V.id, VecAdd(V.w.pos, Vec(0, 0.8, 0)), {skip = {[V] = true}, alarm = true,
			seen = "", heard = "You HEAR a dying scream nearby, {d} m away.", hearRange = 30})
		-- the others who saw it (together, as one incident: two speak, the rest go quiet and decide)
		local seers = {}
		for _, O in ipairs(VB.all) do
			if O ~= V and O.alive and not O.asleep and SqBrain.sees(O, VecAdd(V.w.pos, Vec(0, 0.8, 0))) then
				seers[#seers + 1] = {O = O, seen = true, d = VecLength(VecSub(O.w.pos, V.w.pos)),
					text = string.format("You just saw %s die%s, %s!", V.name, by and (", killed by " .. by) or "", SqBrain.whereWords(O, V.w.pos)),
					mem = {text = string.format("Saw %s die%s", V.name, by and (", killed by " .. by) or ""), who = {V.name, by}, importance = 5, kind = "event"}}
				if by and SqMemory and SqMemory.feel then pcall(SqMemory.feel, O.id, by, -4, "killed " .. V.name) end
				if SqCombat then SqCombat.bark(O, "Man down! " .. V.name .. " is down!") end
			end
		end
		SqBrain.incident(seers)
		return
	end
	local skip = {[V] = true}
	local att = by and SqBrain.villagerByName(by)
	if att then skip[att] = true end
	SqBrain.witness("hit:" .. V.id, VecAdd(V.w.pos, Vec(0, 1.1, 0)), {skip = skip, alarm = true,
		seen = string.format("You SEE %s hit %s%s, {d} m away!", by or "something", V.name, V.hp < SQ_CFG.bleedBelow and " - who is badly hurt" or ""),
		heard = "You HEAR someone cry out in pain nearby, {d} m away.",
		mem = {text = string.format("Saw %s hit %s", by or "something", V.name), who = {by, V.name}, importance = 3, kind = "event"}})
	local how = string.format("%s hurt you (health now %d%%).", by or "Something", math.floor(V.hp))
	if V.hp < SQ_CFG.bleedBelow then how = how .. " You are bleeding badly: you need the medic." end
	SqBrain.happen(V, how, true, {text = (by or "Something") .. " hurt me", who = {by}, importance = 5, kind = "event"})
	if by and SqMemory and SqMemory.feel then pcall(SqMemory.feel, V.id, by, -3, "hurt me") end
	if not SqBrain.ready() then
		local f = SqBrain.fallbackLine(V, "hurt")
		if f then SetString(reg(V) .. ".say", f) end
	end
	-- (the user, 2026-11-15: fight back, run or chase "depending on their personality (let the LLM decide)") with the
	-- AI the event above lets it choose (attack, flee, plead, shout); without it, temper does: the hot-headed hit back
	-- at whoever it was, the rest run
end

-- ---------------------------------------------------------------- witnesses (the user, 2026-11-15: "they should be able
-- to see important events like someone getting hit or someone dying, etc. if they are able to sense it")
-- An event at pos goes to every villager who can sense it: in sight (range, a clear line from its eyes) it hears
-- what happened; out of sight but within earshot only the sound of it. Each villager hears of the same thing (key)
-- at most once in SQ_CFG.witnessEvery s. opts: seen = text for those who see it, heard = text for those who only hear
-- it (nil: they don't), hearRange, mem = memory for those who saw it, skip = {villagers not to tell}, alarm = they yell
-- (the user, 2026-11-15: villagers "sense things that are happening outside walls that they should not be able to
-- sense ... They don't seem to have a good idea of where they are relative to the event") Where pos is from O, in
-- words: inside / outside / upstairs, in front / behind / left / right, how far.
function SqBrain.whereWords(O, pos)
	local d = VecSub(pos, O.w.pos)
	local flat = Vec(d[1], 0, d[3])
	local L = VecLength(flat)
	local bits = {}
	local bO = SqPlaces.buildingAt and SqPlaces.buildingAt(O.w.pos)
	local bP = SqPlaces.buildingAt and SqPlaces.buildingAt(pos)
	if bO and bO ~= bP then bits[#bits + 1] = bP and "in another building" or "outside"
	elseif bP and not bO then bits[#bits + 1] = "inside a building"
	elseif bO and bO == bP and math.abs(d[2]) > 2 then bits[#bits + 1] = d[2] > 0 and "upstairs" or "downstairs" end
	if L > 1.5 then
		local f = O.w.fwd
		local u = VecScale(flat, 1 / L)
		local ahead = u[1] * f[1] + u[3] * f[3]
		local side = u[1] * -f[3] + u[3] * f[1]
		bits[#bits + 1] = ahead > 0.7 and "in front of you" or (ahead < -0.7 and "behind you" or (side > 0 and "to your right" or "to your left"))
	end
	bits[#bits + 1] = L < 3 and "right next to you" or string.format("about %d m away", math.floor(L + 0.5))
	return table.concat(bits, ", ")
end

-- does O see pos: in range, within their view (unless right beside it), nothing in the way
function SqBrain.sees(O, pos)
	local eye = VecAdd(O.w.pos, Vec(0, 1.6, 0))
	local d = VecLength(VecSub(pos, eye))
	if d >= SQ_CFG.seeRange then return false end
	local fl = Vec(pos[1] - O.w.pos[1], 0, pos[3] - O.w.pos[3])
	local L = VecLength(fl)
	if L > 2.5 and (fl[1] * O.w.fwd[1] + fl[3] * O.w.fwd[3]) / L < -0.35 then return false end   -- (behind them)
	if SqApi and SqApi.blind and SqApi.blind(O) then return false end
	return SqPerceive.sight(eye, pos)
end

-- an event to everyone who senses it: SEEN (in view, nothing in the way) or HEARD (within opts.hearRange, only 40 % as
-- far through walls, and then muffled). Texts take {d} / {where}; a heard one is told they can't see it. Only those
-- who see it are alarmed (yelling): a cry through a wall is no reason to shout instructions.
-- (the user, 2026-11-15: "when someone screams, villagers should stop talking and listen and decide what to do rather
-- than yapping ... it's kinda dizzy when everyone talks at once") An incident reaches its witnesses together: every one
-- of them stops talking (their conversation ends); the two who saw it best (seen first, then nearest) are asked at once,
-- told to act first and keep words few; the rest take it in quietly (a note and a memory) and decide in their own time
-- (the thinker: silent unless they speak to someone near them).
function SqBrain.incident(list)
	table.sort(list, function(a, b)
		if (a.seen and 1 or 0) ~= (b.seen and 1 or 0) then return a.seen end
		return a.d < b.d
	end)
	for i, h in ipairs(list) do
		local O = h.O
		if O.conv then SqBrain.endConv(O.conv) end
		if i <= 2 then
			SqBrain.happen(O, h.text .. " Take it in and act first; if you say anything, a few words.", true, h.mem)
		else
			SqBrain.happen(O, h.text, false, h.mem)
			O.thinkDue = true
		end
	end
end

function SqBrain.witness(key, pos, opts)
	local now = GetTime()
	local list = {}
	for _, O in ipairs(VB.all or {}) do
		if O.alive and not O.asleep and not (opts.skip and opts.skip[O]) then
			O.witnessed = O.witnessed or {}
			if now - (O.witnessed[key] or -1e9) > SQ_CFG.witnessEvery then
				local eye = VecAdd(O.w.pos, Vec(0, 1.6, 0))
				local d = VecLength(VecSub(pos, eye))
				local seen = SqBrain.sees(O, pos)
				local open = seen or SqPerceive.clear(eye, pos)
				local range = (opts.hearRange or 20) * (open and 1 or 0.4)
				if seen or (opts.heard and d < range) then
					O.witnessed[key] = now
					local text = seen and opts.seen or opts.heard
					if text and text ~= "" then
						local where = SqBrain.whereWords(O, pos)
						if not seen and not open then where = "muffled, through the walls, " .. where end
						text = text:gsub("nearby, {d} m away", where):gsub("{d} m away", where):gsub("{where}", where):gsub("{d}", tostring(math.floor(d)))
						if not seen then text = text .. " You can't see what is happening." end
						list[#list + 1] = {O = O, text = text, mem = seen and opts.mem or nil, seen = seen, d = d}
						if opts.alarm and seen then O.alarmUntil = now + 12 end
					end
				end
			end
		end
	end
	SqBrain.incident(list)
end

-- the host brings a dead soldier back (the pause menu's button, main.lua server.sqRevive) - the user, 2026-12-01:
-- "dead npcs should be spawnable by the host (of course, the dead body should be removed when new life spawned). the
-- new npc should be injected with a memory that they thought they had died but was miraculously saved by a doctor
-- before returning to the map". The same person, whole and armed again, at the camp (the body on every machine is
-- that soldier's own character: it gets up there); they and the others remember.
-- where the host's respawn puts a soldier: their own spot at the camp -> the place, the camp
function SqBrain.spawnSpot(V)
	local at = VecCopy(V.w.pos)
	local camp = SqPlaces.home and SqPlaces.home()
	if camp and camp.pos then
		local ok, g = SqNav.walkable(VecAdd(camp.pos, Vec(((V.k or 1) % 3 - 1) * 1.2, 0, (math.floor((V.k or 1) / 3) - 1) * 1.2)))
		if not (ok and g) then ok, g = SqNav.walkable(camp.pos) end
		if ok and g then at = g end
	end
	return at, camp
end

-- a living soldier is just put back there (the user, 2026-12-01: "if a soldier is alive, spawning a soldier should
-- teleport him/her to the spawning spot"): where they are, nothing else - health, orders and memories stay; what they
-- were walking to, fighting or bandaging is dropped (it was where they came from)
function SqBrain.recall(V, at)
	if not V.alive then return false end
	at = at or SqBrain.spawnSpot(V)
	if V.conv then pcall(SqBrain.leaveConv, V) end
	V.fight, V.engage, V.aimAt, V.override, V.planKey, V.tending, V.tendAt, V.followGoal = nil, nil, nil, nil, nil, nil, nil, nil
	if V.lie then V.lie = nil; if not V.downed then V.posture = "stand"; V.asleep = false end end
	V.carried = nil
	SqNav.stop(V.w)
	SqNav.warp(V.w, at)
	return true
end

function SqBrain.revive(V, where)
	if V.alive then return false end
	local at, camp = SqBrain.spawnSpot(V)
	if where then at, camp = where, nil end                   -- (in front of the host: not "back at the camp")
	V.alive, V.hp, V.downed, V.bleed, V.asleep, V.lie, V.carried = true, 100, false, nil, false, nil, nil
	V.diedT, V.goneT, V.stripped, V.dropped = nil, nil, nil, nil
	V.fight, V.engage, V.aimAt, V.order, V.override, V.planKey, V.tending, V.tendAt, V.conv, V.engaged = nil, nil, nil, nil, nil, nil, nil, nil, nil, nil
	V.posture, V.mode = "stand", nil
	SqNav.stop(V.w)
	SqNav.warp(V.w, at)
	if SqCombat and SqCombat.arm then local n = V.shotN; SqCombat.arm(V); V.shotN = n or 0 end   -- (the clients count shots up)
	local place = (camp and camp.name) or "the squad"
	V.faceTo = nil
	local mem = "I thought I had died. A doctor saved me, by some miracle, and I am back with the squad"
	if SqMemory and SqMemory.add then pcall(SqMemory.add, V.id, {text = mem, who = {}, importance = 9, kind = "event"}) end
	V.personaDirty = true
	pcall(SqBrain.keys, V, true)
	SqBrain.happen(V, "You thought you had died - you remember going down, and then nothing. A doctor saved you, by some miracle, and you have just come back to "
		.. place .. ", patched up and on your feet. The squad believed you were dead.", true)
	for _, O in ipairs(VB.all) do
		if O ~= V and O.alive then
			if SqMemory and SqMemory.add then
				pcall(SqMemory.add, O.id, {text = V.name .. " is alive after all: a doctor saved them, and they are back with the squad", who = {V.name}, importance = 6, kind = "event"})
			end
			if VecLength(VecSub(O.w.pos, at)) < 25 and not O.asleep then
				SqBrain.happen(O, V.name .. ", who you believed dead, has just come back to " .. place .. " alive: a doctor saved them.", false)
			end
		end
	end
	return true
end

function SqBrain.collapse(V)
	V.downed = true
	SqBrain.witness("down:" .. V.id, VecAdd(V.w.pos, Vec(0, 0.6, 0)), {skip = {[V] = true},
		seen = "You SEE " .. V.name .. " collapse to the ground, {d} m away.",
		mem = {text = "Saw " .. V.name .. " collapse", who = {V.name}, importance = 3, kind = "event"}})
	V.override = nil
	V.conv = V.conv and (SqBrain.endConv(V.conv) or nil)
	SqNav.stop(V.w)
	SqPlaces.release(V.id)
	V.asleep = false
	V.posture = "lie"
	V.lie = {pos = VecCopy(V.w.pos), head = VecCopy(V.w.fwd), floor = VecCopy(V.w.pos)}
	V.fight, V.engage = nil, nil
	SqBrain.happen(V, "You collapse: you are too weak to stand. You need someone to bandage your wounds. Call for the medic.", true)
	for _, O in ipairs(VB.all) do
		if O ~= V and O.team == V.team and O.alive and not O.downed and (O.p.medic or (O.p.caring or 0) >= 0.9) and not O.tending then
			SqBrain.happen(O, V.name .. " is down, " .. SqBrain.whereWords(O, V.w.pos) .. ", and needs bandaging.", true)
			-- ("Man down!" carries: the medic goes at once unless they are in the fight themselves)
			if not O.fight and not O.carried and not O.asleep then CALLS.bandage(O, {person = V.name}) end
		end
	end
end

function SqBrain.recover(V)
	V.downed = false
	V.posture = "stand"
	if V.lie and V.lie.floor then SqNav.warp(V.w, V.lie.floor) end
	V.lie = nil
	V.planKey = nil
	V.thinkDue = true
end

-- (each tick) players hurt or killed, as their witnesses see or hear it
function SqBrain.playerEvents()
	local n = GetEventCount("playerhurt")
	for i = 1, n do
		local p, before, after, att = GetEvent("playerhurt", i)
		if p and IsPlayerValid(p) and before and after and before - after > 0.02 and after > 0 then
			local by = (att and att > 0 and IsPlayerValid(att) and att ~= p) and GetPlayerName(att) or nil
			if by then SqCombat.offend(by, "hurt " .. GetPlayerName(p)) end
			local pos = VecAdd(GetPlayerTransform(p).pos, Vec(0, 1.1, 0))
			SqBrain.witness("phit:" .. p, pos, {alarm = true,
				seen = string.format("You SEE %s get hurt%s, {d} m away.", GetPlayerName(p), by and (" by " .. by) or ""),
				heard = "You HEAR someone yell in pain nearby, {d} m away.",
				mem = {text = string.format("Saw %s get hurt%s", GetPlayerName(p), by and (" by " .. by) or ""), who = {GetPlayerName(p), by}, importance = 2, kind = "event"}})
		end
	end
	n = GetEventCount("playerdied")
	for i = 1, n do
		local p, att = GetEvent("playerdied", i)
		if p and IsPlayerValid(p) then
			local by = (att and att > 0 and IsPlayerValid(att) and att ~= p) and GetPlayerName(att) or nil
			local pos = VecAdd(GetPlayerTransform(p).pos, Vec(0, 0.8, 0))
			SqBrain.witness("pdie:" .. p, pos, {alarm = true,
				seen = string.format("You SEE %s fall dead%s, {d} m away!", GetPlayerName(p), by and (", killed by " .. by) or ""),
				heard = "You HEAR a scream nearby, then silence. {d} m away.",
				mem = {text = string.format("Saw %s die%s", GetPlayerName(p), by and (", killed by " .. by) or ""), who = {GetPlayerName(p), by}, importance = 5, kind = "event"}})
		end
	end
end

-- ---------------------------------------------------------------- senses -> events
local SOUND_MEM = {gunshot = "Heard gunshots", explosion = "Heard an explosion"}

-- another mod's creature / thing sensed (sq_api.lua). The shooting is a reflex (sq_combat.lua); here the soldier's
-- AI hears of it. The first time the squad meets a kind, whoever sees it is asked what the squad should make of it
-- (assess: hostile / watch / friendly), from the other mod's description and danger; until then the stance comes from
-- the danger (0.5 or more: hostile).
function SqBrain.creatureSeen(V, th, d)
	local now = GetTime()
	local t = th.thing
	local K = SqApi.kinds[t.kind] or {}
	local danger = K.danger or 0
	local st = SqCombat.stanceOf(t.kind)
	local k = "c:" .. t.id
	if th.sense == "seen" and st == "hostile" then V.lastThreat = VecCopy(th.pos) end
	if now - (V.sensed[k] or -1e9) < 90 then return end
	V.sensed[k] = now
	VB.assessAsked = VB.assessAsked or {}
	if th.sense == "seen" and not VB.assessAsked[t.kind] and not SqCombat.stance[t.kind] and not SQ_NOT_TARGETS[t.kind] then
		VB.assessAsked[t.kind] = now
		local text = string.format("You SEE %s for the first time, %d m away%s.%s It is known to be %s. For now the squad treats it as %s. " ..
			"Say what the squad should make of it (assess \"%s\": hostile, watch or friendly) and act.", t.name, math.floor(d),
			th.doing and (", " .. th.doing) or "", (K.note or "") ~= "" and (" " .. K.note .. ".") or "",
			danger >= 0.8 and "deadly" or (danger >= 0.5 and "dangerous" or (danger >= 0.2 and "somewhat dangerous" or "harmless")), st, t.name)
		SqBrain.happen(V, text, false, {text = "Saw " .. t.name .. " for the first time", importance = danger >= 0.5 and 4 or 3, kind = "event"})
		if SqBrain.ready() then SqBrain.event(V, text) end
		return
	end
	local text
	if th.sense == "seen" then
		text = string.format("You SEE %s, %d m away%s (%s).", t.name, math.floor(d), th.doing and (", " .. th.doing) or "", st)
	else
		text = string.format("You HEAR %s nearby, %d m away, but can't see it.", th.name, math.floor(d))
	end
	SqBrain.happen(V, text, st == "watch" and th.sense == "seen", {text = (th.sense == "seen" and "Saw " or "Heard ") .. t.name,
		importance = danger >= 0.5 and 4 or 2, kind = "event"})
end

local function senseEvents(V, P)
	local now = GetTime()
	V.sensed = V.sensed or {}
	for _, th in ipairs(P.things) do
		local d = VecLength(VecSub(th.pos, V.w.pos))
		if th.kind == "fire" then
			if now - (V.sensed.fire or -1e9) > 60 then
				V.sensed.fire = now
				local text = th.sense == "seen" and string.format("You SEE %s %d m away!", th.name, math.floor(d))
					or "You SMELL smoke: something is burning nearby, you can't see where."
				SqBrain.happen(V, text, true, {text = th.sense == "seen" and "Saw a fire" or "Smelled smoke", importance = 3, kind = "event"})
				if not SqBrain.ready() and th.sense == "seen" then
					local f = SqBrain.fallbackLine(V, "fire")
					if f then SetString(reg(V) .. ".say", f) end
					if V.p.extinguisher or V.p.brave then SqLife.putOutFire(V, th.pos) end
				end
			end
		elseif th.kind == "sound" and (th.loud or 0) > 0.5 then
			local key = th.name
			if now - (V.sensed[key] or -1e9) > 20 then
				V.sensed[key] = now
				SqBrain.happen(V, string.format("You HEARD %s, %d m away.", th.name, math.floor(d)), d < 40,
					{text = SOUND_MEM[th.name == "a gunshot" and "gunshot" or "explosion"] or "Heard a loud noise", importance = d < 25 and 3 or 2, kind = "event"})
				V.lastThreat = VecCopy(th.pos)
			end
		elseif th.kind == "villager" and th.sense == "seen" and th.hurt then
			-- (the user: "if they have low health, other villagers should be concerned for them and take care of them")
			local O = VB.byId and VB.byId[th.id]
			local k = "hurt:" .. tostring(th.id)
			if O and now - (V.sensed[k] or -1e9) > 60 then
				V.sensed[k] = now
				SqBrain.happen(V, string.format("You SEE %s %s, %s.", O.name,
					O.downed and "collapsed on the ground, bleeding badly" or "hurt and bleeding", SqBrain.whereWords(V, O.w.pos)), true,
					{text = "Saw " .. O.name .. " badly hurt", who = {O.name}, importance = 3, kind = "event"})
				-- without the AI (or a caring soul): they go and bandage them
				local care = V.p.medic and 1 or ((SQ_CFG.caring or {})[V.id] or 0.3)
				if care >= 0.9 and O.downed and not V.tending and not V.downed and not V.fight then
					CALLS.bandage(V, {person = O.name})
				end
			end
		elseif th.kind == "civ" and th.sense == "seen" and (th.hurt or th.carried or th.threat) then
			-- (protect the civilians) one hurt, taken, or with a creature close: the soldier who sees it is told
			local k = "civ:" .. tostring(th.id) .. (th.carried and "c" or (th.threat and "t" or "h"))
			if now - (V.sensed[k] or -1e9) > 45 then
				V.sensed[k] = now
				local nm = th.name:gsub(" %b()", "")
				local what = th.carried and ("being dragged off by " .. th.carried) or (th.threat and ("in danger: " .. th.threat .. " is right by them"))
					or (th.downed and "collapsed on the ground, bleeding badly" or "hurt and bleeding")
				SqBrain.happen(V, string.format("You SEE the civilian %s %s, %s.", nm, what, SqBrain.whereWords(V, th.pos)), true,
					{text = "Saw the civilian " .. nm .. " " .. what, who = {nm}, importance = 4, kind = "event"})
				-- the medic (and the caring) go to the collapsed unasked once nothing is shooting
				if th.downed and not th.carried and (V.p.medic or (V.p.caring or 0) >= 0.9) and not V.tending and not V.downed and not V.fight then
					CALLS.bandage(V, {person = nm})
				end
			end
		elseif th.kind == "creature" then
			SqBrain.creatureSeen(V, th, d)
		elseif th.kind == "player" and th.sense == "seen" then
			-- a stranger seen for the first time this day: a memory (not an event: no request)
			local k = "p:" .. th.name
			if not VB.knownPlayers then VB.knownPlayers = {} end
			if not VB.knownPlayers[th.name] and SqMemory and SqMemory.player then VB.knownPlayers[th.name] = true; pcall(SqMemory.player, th.name) end
			if V.sensed[k] ~= SqLife.day() then
				V.sensed[k] = SqLife.day()
				if SqMemory and SqMemory.add then
					pcall(SqMemory.add, V.id, {text = string.format("Saw %s%s%s", th.name, th.holding and (" carrying " .. th.holding) or "",
						V.place and (" near " .. V.place.name) or ""), who = {th.name}, importance = th.holding and 2 or 1, kind = "event"})
				end
			end
		end
	end
end

-- ---------------------------------------------------------------- the tick
function SqBrain.init(all)
	VB.all = all
	VB.byAgent = {}
	for _, V in ipairs(all) do VB.byAgent[V.agent] = V end
	VB.byId = {}
	for _, V in ipairs(all) do VB.byId[V.id] = V end
	if SqMemory and SqMemory.setProfile then
		for _, V in ipairs(all) do
			local blurb = string.format("%s, %s of the squad. %s", V.p.title or V.name, V.p.role or "soldier",
				(V.p.persona or ""):sub(1, 260))
			pcall(SqMemory.setProfile, V.id, V.name, blurb)
			for _, t in ipairs(V.p.ties or {}) do
				local o = SqBrain.personById(t.who)
				if o then
					local kd = (t.kind or ""):lower()
					local op = 0
					if kd:find("enem") or kd:find("grudge") or kd:find("hate") or kd:find("feud") then op = -2
					elseif kd:find("rival") or kd:find("friction") or kd:find("bicker") then op = 0
					elseif kd:find("famil") or kd:find("friend") or kd:find("love") or kd:find("roman") or kd:find("brother") or kd:find("sister")
						or kd:find("hero") or kd:find("respect") or kd:find("trust") or kd:find("protect") or kd:find("fond") or kd:find("ally") then op = 3 else op = 1 end
					pcall(SqMemory.setRel, V.id, o.name, op, t.note, t.kind)
				end
			end
			-- everyone else in the village: a neighbour they know (setRel keeps a tie set above)
			for _, O in ipairs(all) do
				if O ~= V then pcall(SqMemory.setRel, V.id, O.name, 1, "a squadmate, " .. (O.p.rank or "") .. ", " .. (O.p.role or "soldier"), "squadmate") end
			end
		end
	end
end

-- the medic's duty (and that of anyone as caring): a squadmate down is gone to at once - "man down" carries, they need
-- not see it - unless they are in the fight themselves; asleep, the call wakes them
local function medicTick()
	local now = GetTime()
	if now < (VB.medicT or 0) then return end
	VB.medicT = now + 2
	for _, O in ipairs(VB.all) do
		if O.alive and not O.downed and not O.carried and (O.p.medic or (O.p.caring or 0) >= 0.9) and not O.fight
			and not (O.override and O.override.kind == "tend") then
			for _, V in ipairs(VB.all) do
				if V ~= O and V.team == O.team and V.alive and V.downed and not V.carried and not V.tendedBy and VecLength(VecSub(V.w.pos, O.w.pos)) < 80 then
					if O.asleep then SqBrain.wake(O, "a cry for the medic") end
					CALLS.bandage(O, {person = V.name})
					break
				end
			end
			-- a collapsed civilian within earshot (30 m) whom nobody is bandaging yet: theirs too
			if not (O.override and O.override.kind == "tend") and not O.asleep then
				for _, c in ipairs(SqApi.civs or {}) do
					if c.alive and c.downed and not c.carried and VecLength(VecSub(c.pos, O.w.pos)) < 30 then
						local taken = false
						for _, X in ipairs(VB.all) do
							if X.override and X.override.kind == "tend" and X.override.civ and X.override.civ.id == c.id then taken = true end
						end
						if not taken then CALLS.bandage(O, {person = c.name}); break end
					end
				end
			end
		end
	end
end

function SqBrain.tick(dt)
	local now = GetTime()
	medicTick()
	local on = VB.api() >= 17
	SqBrain.calls()
	saidEvents()
	if now > (VB.attT or 0) then VB.attT = now + 0.25; attention() end
	pcall(SqBrain.playerEvents)
	SqBrain.commandTick()
	SqBrain.judgeTick()
	for _, V in ipairs(VB.all) do
		local e = V.engaged
		if e and e.player and IsPlayerValid(e.player) then
			local d = VecLength(VecSub(GetPlayerTransform(e.player).pos, V.w.pos))
			if d > SQ_CFG.leaveDist then
				V.awayT = V.awayT or now
				if now - V.awayT > 6 then V.engaged = nil; V.awayT = nil; V.thinkDue = true end
			else V.awayT = nil end
		end
	end
	for _, V in ipairs(VB.all) do
		if on then
			if now > (V.keysT or 0) then V.keysT = now + 0.5; SqBrain.keys(V) end
			SqBrain.replies(V)
		end
		-- perception and state: often where a player is near, seldom elsewhere
		local near = VB.playerNear(V, SQ_CFG.talkRange + 10)
		if V.alive and now > (V.stateT or 0) then
			V.stateT = now + (near and 1.0 or 8.0) + V.k * 0.03
			local P = SqPerceive.build(V, VB.all)
			V.lastP = P
			senseEvents(V, P)
			if on then put(reg(V) .. ".state", SqBrain.stateText(V, P)) end
		end
		-- asleep -> awake by the clock: a fresh conversation window, the persona with last night's memories
		if V.asleep and not V.asleepSince then V.asleepSince = now end
		if not V.asleep and V.asleepSince then
			V.asleepSince = nil
			if on and V.plan and V.plan.kind ~= "sleep" then
				SetBool(reg(V) .. ".forget", true)
				V.personaDirty = true
			end
		end
	end
	if SqMemory and SqMemory.tick then pcall(SqMemory.tick, dt) end
	-- a new day for the memory once, in the small hours (before the first villager wakes)
	if SqMemory and SqMemory.newDay and SqLife.hour() >= 3.5 and SqLife.hour() < 12 and VB.memDay ~= SqLife.day() then
		VB.memDay = SqLife.day()
		if VB.memStarted then pcall(SqMemory.newDay) end
		VB.memStarted = true
	end
	if on then
		scribeKeys()
		director()
		SqBrain.convTick()
		SqBrain.queueTick()
		thinker()
	end
	scribeTick()
	gossip()
end

function SqBrain.destroy()
	for _, V in ipairs(VB.all or {}) do ClearKey(reg(V)) end
	ClearKey("proxchat.agent." .. SCRIBE)
end
