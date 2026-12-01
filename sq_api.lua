-- AI Squad and other mods: host registry keys (the guide for mod makers: API.md, shipped with the mod).
-- The squad shares the Villagers mod's registry "bus" - the keys every creature mod of the user's already speaks:
--   in:  villagers.kind.<k>.*, bodies tagged vlkind=<k>, villagers.thing.<id>.*   creatures and things (what they are,
--                               where): the soldiers see them, the squad decides its stance (hostile / watch / friendly)
--        villagers.news.*, villagers.cause.*, villagers.flash.*, villagers.cover.*   news, blame, flash-bangs, smoke
--        villagers.hurt.<n % 16>.*   damage: entries whose target is one of ours (sq_<id>, a name, our hitbox shape)
--        villagers.carry.sq_<id>.*, villagers.slow.sq_<id>.*   a creature holds / slows a soldier
--        squad.tell.<id | all>   a private word to a soldier (quests, game modes)
--   out: villagers.guest.squad = "sq_jack,..." and villagers.v.sq_<id>.* (Villagers API 3, "guests": that mod adds our
--        people to villagers.list, so creatures hunt soldiers like villagers); with no Villagers mod running we write
--        villagers.present / villagers.list ourselves
--        villagers.kind.soldier + villagers.thing.sq_<id>: what the villagers see of us
--        squad.present / version / list / leader, squad.s.<id>.*   the squad itself
--        squad.shot.<n % 16>.*   a soldier's round hit a creature (sq_combat.lua)
--        villagers.heal.<n % 16>.*   a soldier bandages a villager
-- The civilians (the Villagers mod's people) are read from villagers.list / villagers.v.<id>.* into SqApi.civs.

SqApi = SqApi or {things = {}, kinds = {}}
local VA = SqApi
VA.VERSION = 1
VA.civs = VA.civs or {}
local PRE = "sq_"                  -- our people's ids on the shared bus

-- a feeling word -> how it reads to the villager (sense lists, events); anything else is shown as "you feel <word>"
VA.FEELS = {
	fear = "you fear it", hate = "you hate it", love = "you love it", like = "you like it", wary = "you are wary of it",
	curious = "you are curious about it", revere = "you revere it", disgust = "it disgusts you", pity = "you pity it",
	covet = "you want it", ignore = nil,
}
function VA.feelText(f)
	if not f or f == "" or f == "ignore" then return nil end
	return VA.FEELS[f] or ("you feel " .. f .. " about it")
end

local function num(k, d) return HasKey(k) and GetFloat(k) or d end
local function str(k) return HasKey(k) and GetString(k) or "" end

-- a kind's definition (read fresh every refresh: mods may change them any time)
local function readKind(k)
	local b = "villagers.kind." .. k .. "."
	local name = str(b .. "name")
	if name == "" then return nil end
	local K = {id = k, name = name, note = str(b .. "note"), feel = str(b .. "feel"), danger = num(b .. "danger", 0),
		flee = num(b .. "flee", 0), sound = str(b .. "sound"), hear = num(b .. "hear", 0), doing = str(b .. "doing")}
	return K
end

-- (the user, 2026-11-15: "They should get a general description of the enemy/creature from the other mod and decide for
-- themselves (using LLM) whether they like it or not. The other mod can set a baseline fear value, but the LLM should
-- decide multipliers and bonuses") The other mod gives a description (.name, .note), a baseline danger and at most a
-- general reputation (.feel). How EACH villager feels about it, and how much they fear it, they decide themselves with
-- their own model on first meeting it (feel_about: a feeling, a multiplier on the baseline danger, a bonus), and may
-- reassess any time. Until then, or without the AI: the reputation (else a word from the danger), fear = danger
-- scaled by temper.
local FEEL_WORDS = {fear = 1, hate = 1, love = 1, like = 1, wary = 1, curious = 1, revere = 1, disgust = 1, pity = 1,
	covet = 1, ignore = 1}
VA.FEEL_LIST = {"fear", "hate", "love", "like", "wary", "curious", "revere", "disgust", "pity", "covet", "ignore"}

local function baseFeel(K)
	if K.feel ~= "" then return K.feel end
	return K.danger >= 0.5 and "fear" or (K.danger >= 0.2 and "wary" or "curious")
end

-- villager V's own view of kind k (their feel_about call): {feel, mult, bonus, why} or nil
function VA.appraisal(V, k)
	return V.creatureFeel and V.creatureFeel[k] or nil
end

function VA.feel(V, k)
	if not k then return nil end
	local K = VA.kinds[k]
	if not K then return nil end
	local a = VA.appraisal(V, k)
	if a and FEEL_WORDS[a.feel] then return a.feel end
	return baseFeel(K)
end

-- how much villager V fears kind k, 0..1: the baseline danger x their multiplier + their bonus
function VA.fear(V, k)
	local K = VA.kinds[k]
	if not K then return 0 end
	local a = VA.appraisal(V, k)
	local mult, bonus
	if a then mult, bonus = a.mult, a.bonus
	else
		local temper = (SQ_CFG.temper or {})[V.id] or 0.4
		mult, bonus = temper >= 0.8 and 0.6 or 1, 0
	end
	local f = K.danger * math.max(0, math.min(3, mult)) + math.max(-1, math.min(1, bonus))
	if VA.feel(V, k) == "fear" then f = math.max(f, K.danger * 0.5) end
	return math.max(0, math.min(1, f))
end

function VA.why(V, k)
	local a = VA.appraisal(V, k)
	return a and a.why ~= "" and a.why or nil
end

-- how an item is generally regarded (a tool or an Inventory item / garment): villagers.item.<id>.feel - the villager's
-- own model makes of it what their nature does (no per-villager entries: the user, 2026-11-15)
function VA.itemFeel(V, id)
	if not id or id == "" then return nil end
	local b = "villagers.item." .. id .. ".feel"
	if HasKey(b) and GetString(b) ~= "" then return GetString(b) end
	return nil
end
function VA.itemNote(id) return str("villagers.item." .. id .. ".note") end

-- every creature / thing of every kind, refreshed twice a second: {id, kind, name, pos, body, doing, hidden, sound, hear}
local function refresh()
	VA.kinds = {}
	local ok, ks = pcall(ListKeys, "villagers.kind")
	for _, k in ipairs(ok and ks or {}) do VA.kinds[k] = readKind(k) end
	local list = {}
	local okb, bodies = pcall(FindBodies, "vlkind", true)
	for _, b in ipairs(okb and bodies or {}) do
		local k = GetTagValue and GetTagValue(b, "vlkind") or ""
		local K = VA.kinds[k]
		if K and IsHandleValid(b) then
			local pos = GetBodyTransform(b).pos
			if GetBodyBounds then
				local okk, lo, hi = pcall(GetBodyBounds, b)
				if okk and lo and hi then pos = VecLerp(lo, hi, 0.5) end
			end
			list[#list + 1] = {id = "b" .. b, kind = k, name = K.name, pos = pos, body = b, doing = K.doing,
				sound = K.sound, hear = K.hear}
		end
	end
	local okt, ts = pcall(ListKeys, "villagers.thing")
	for _, id in ipairs(okt and ts or {}) do
		local b = "villagers.thing." .. id .. "."
		local k = str(b .. "kind")
		local K = VA.kinds[k]
		if k == "soldier" then K = nil end                   -- (ourselves, as the villagers see us)
		if K and not (HasKey(b .. "gone") and GetBool(b .. "gone")) then
			local body = HasKey(b .. "body") and GetInt(b .. "body") or 0
			local pos
			if body ~= 0 and IsHandleValid(body) then pos = GetBodyTransform(body).pos
			elseif HasKey(b .. "x") then pos = Vec(GetFloat(b .. "x"), GetFloat(b .. "y"), GetFloat(b .. "z")) end
			if pos then
				local nm = str(b .. "name")
				list[#list + 1] = {id = id, kind = k, name = nm ~= "" and nm or K.name, pos = pos, body = body ~= 0 and body or nil,
					doing = str(b .. "doing") ~= "" and str(b .. "doing") or K.doing,
					hidden = HasKey(b .. "hidden") and GetBool(b .. "hidden"),
					sound = str(b .. "sound") ~= "" and str(b .. "sound") or K.sound,
					hear = HasKey(b .. "hear") and GetFloat(b .. "hear") or K.hear}
			end
		end
	end
	VA.things = list
	-- the civilians: everyone on villagers.list who isn't ours
	local civs = {}
	for id in GetString("villagers.list"):gmatch("[^,%s]+") do
		if id:sub(1, #PRE) ~= PRE then
			local b = "villagers.v." .. id .. "."
			if HasKey(b .. "x") then
				local c = {id = id, name = str(b .. "name"), pos = Vec(GetFloat(b .. "x"), GetFloat(b .. "y"), GetFloat(b .. "z")),
					hp = num(b .. "hp", 100), alive = GetBool(b .. "alive"), asleep = GetBool(b .. "asleep"), downed = GetBool(b .. "downed"),
					doing = str(b .. "doing"), carried = GetBool(b .. "carried")}
				if c.name == "" then c.name = id end
				if c.carried then
					c.carriedBy = str("villagers.carry." .. id .. ".by")
					if c.carriedBy ~= "" and SqCombat then SqCombat.prove(VA.kindByName(c.carriedBy)) end
				end
				civs[#civs + 1] = c
			end
		end
	end
	VA.civs = civs
end

function VA.civById(id)
	for _, c in ipairs(VA.civs) do if c.id == id then return c end end
	return nil
end

function VA.civByName(name)
	local n = (name or ""):lower():gsub(" %b()", "")
	if n == "" then return nil end
	for _, c in ipairs(VA.civs) do if c.name:lower() == n or c.id == n then return c end end
	return nil
end

-- out: a soldier bandages a villager (Villagers API: villagers.heal.<n % 16>.target / .amount / .by, then .last)
function VA.heal(c, amount, V)
	local n = GetInt("villagers.heal.last") + 1
	local b = "villagers.heal." .. (n % 16) .. "."
	SetString(b .. "target", c.id); SetFloat(b .. "amount", amount); SetString(b .. "by", V.name)
	SetInt("villagers.heal.last", n)
end

-- a creature / thing by the name a villager used (the nearest one to V when several share it)
function VA.thingByName(name, near)
	local n = (name or ""):lower():gsub("^the ", ""):gsub("^an? ", "")
	if n == "" then return nil end
	local best, bd = nil, 1e9
	for _, t in ipairs(VA.things) do
		local tn = t.name:lower()
		if tn:find(n, 1, true) or n:find((tn:gsub("^the ", ""):gsub("^an? ", "")), 1, true) or t.id:lower() == n then
			local d = near and VecLength(VecSub(t.pos, near)) or 0
			if d < bd then best, bd = t, d end
		end
	end
	return best
end

function VA.thingById(id)
	for _, t in ipairs(VA.things) do if t.id == id then return t end end
	return nil
end

-- out: a villager struck one of another mod's creatures (the owner applies the damage if it wants to)
function VA.strike(V, t, amount)
	local n = GetInt("villagers.strike.last") + 1
	local b = "villagers.strike." .. (n % 16) .. "."
	SetString(b .. "by", PRE .. V.id)
	SetString(b .. "name", V.name)
	SetString(b .. "thing", t.id)
	SetString(b .. "kind", t.kind)
	SetInt(b .. "body", t.body or 0)
	SetFloat(b .. "amount", amount)
	SetFloat(b .. "x", V.w.pos[1]); SetFloat(b .. "y", V.w.pos[2]); SetFloat(b .. "z", V.w.pos[3])
	SetInt("villagers.strike.last", n)
end

-- ---------------------------------------------------------------- each villager's own view (their own LLM)
-- (the user, 2026-11-15: "each villager decides what their fear, love, hate, etc are on their first time meeting a
-- creature using an LLM call, and that gets saved throughout the session - in fact, reassessment should be a tool call
-- that the villager can use") The first sighting asks the villager (sq_brain.creatureSeen); their feel_about call
-- with a feeling lands here, and so does any later one (a reassessment). Kept for the session in V.creatureFeel.
function VA.setFeel(V, k, feeling, mult, bonus, why)
	if not VA.kinds[k] then return "error: no such creature here" end
	if not FEEL_WORDS[feeling or ""] then return "error: feeling must be one of " .. table.concat(VA.FEEL_LIST, ", ") end
	V.creatureFeel = V.creatureFeel or {}
	local old = V.creatureFeel[k]
	V.creatureFeel[k] = {feel = feeling, mult = math.max(0, math.min(3, tonumber(mult) or 1)),
		bonus = math.max(-1, math.min(1, tonumber(bonus) or 0)), why = tostring(why or ""):sub(1, 100)}
	return string.format("ok: you %s %s (fear %.2f)", old and "now feel this way about" or "feel this way about", VA.kinds[k].name, VA.fear(V, k))
end

-- the kind a name means: a creature in sight by that name, or a kind's own name / id
function VA.kindByName(name)
	local t = VA.thingByName(name)
	if t then return t.kind end
	local n = (name or ""):lower():gsub("^the ", ""):gsub("^an? ", "")
	for k, K in pairs(VA.kinds) do
		local kn = K.name:lower():gsub("^the ", ""):gsub("^an? ", "")
		if k == n or kn == n or kn:find(n, 1, true) then return k end
	end
	return nil
end

-- ---------------------------------------------------------------- in: news, private words, damage
local function hearsNews(V, pos, range, sense)
	if sense == "told" and range <= 0 then return true end
	if not pos then return sense == "told" end
	local e = VecAdd(V.w.pos, Vec(0, 1.6, 0))
	local d = VecLength(VecSub(pos, e))
	if d > (range > 0 and range or 40) then return false end
	if sense == "seen" then return not VA.blind(V) and SqPerceive.sight(e, pos) end
	return true
end

local SENSE_WORD = {seen = "You SEE: ", heard = "You HEAR: ", smelled = "You SMELL: ", told = "You are told: "}

local function newsTick()
	local last = GetInt("villagers.news.last")
	VA.newsSeen = VA.newsSeen or last
	if VA.newsSeen > last then VA.newsSeen = last end
	while VA.newsSeen < last do
		VA.newsSeen = VA.newsSeen + 1
		local b = "villagers.news." .. (VA.newsSeen % 16) .. "."
		local text = str(b .. "text")
		local sense = str(b .. "sense")
		if not SENSE_WORD[sense] then sense = "heard" end
		local pos = HasKey(b .. "x") and Vec(GetFloat(b .. "x"), GetFloat(b .. "y"), GetFloat(b .. "z")) or nil
		local range = num(b .. "range", 0)
		local imp = math.max(1, math.min(5, math.floor(num(b .. "importance", 2))))
		if text ~= "" then
			for _, V in ipairs(SQ.all or {}) do
				if V.alive and not V.asleep and hearsNews(V, pos, range, sense) then
					local where = ""
					if pos and sense ~= "told" then where = string.format(" (%d m away)", math.floor(VecLength(VecSub(pos, V.w.pos)))) end
					SqBrain.happen(V, SENSE_WORD[sense] .. text .. where, imp >= 3,
						{text = text, importance = imp, kind = "event"})
					if pos and imp >= 4 and sense ~= "told" then V.lastThreat = VecCopy(pos) end
				end
			end
		end
	end
end

local function tellTick()
	for _, pre in ipairs({"squad.tell.", "villagers.tell." .. PRE}) do
		for _, V in ipairs(SQ.all or {}) do
			for _, id in ipairs({V.id}) do
				local key = pre .. id
				if HasKey(key) then
					local text = GetString(key)
					ClearKey(key)
					if text ~= "" and V.alive then
						SqBrain.happen(V, text, true, {text = text, importance = 3, kind = "event"})
						V.thinkDue = true
					end
				end
			end
		end
	end
	-- squad.tell.all: everyone, then cleared
	if HasKey("squad.tell.all") then
		local text = GetString("squad.tell.all")
		ClearKey("squad.tell.all")
		for _, V in ipairs(SQ.all or {}) do
			if text ~= "" and V.alive then
				SqBrain.happen(V, text, V == SqBrain.leader(), {text = text, importance = 3, kind = "event"})
				V.thinkDue = true
			end
		end
	end
end

local function hurtTick()
	local last = GetInt("villagers.hurt.last")
	VA.hurtSeen = VA.hurtSeen or last
	if VA.hurtSeen > last then VA.hurtSeen = last end
	while VA.hurtSeen < last do
		VA.hurtSeen = VA.hurtSeen + 1
		local b = "villagers.hurt." .. (VA.hurtSeen % 16) .. "."
		local V = nil
		local id = str(b .. "target")
		for _, O in ipairs(SQ.all or {}) do if PRE .. O.id == id or O.name == id then V = O end end
		if not V and HasKey(b .. "shape") and SQ.byShape then V = SQ.byShape[GetInt(b .. "shape")] end
		local amount = num(b .. "amount", 0)
		if V and V.alive and amount > 0 then
			local from = HasKey(b .. "x") and Vec(GetFloat(b .. "x"), GetFloat(b .. "y"), GetFloat(b .. "z")) or nil
			local by = str(b .. "by")
			if SqCombat then SqCombat.prove(VA.kindByName(by)) end
			SqBrain.knockNext = HasKey(b .. "knock") and GetFloat(b .. "knock") > 0 and GetFloat(b .. "knock") or nil
			SqBrain.hurt(V, amount, by ~= "" and by or "something", from, VecAdd(V.w.pos, Vec(0, 1.1, 0)))
		elseif not V and amount > 0 then
			-- (someone else's people: who or what did it is the squad's business too)
			local by = str(b .. "by")
			local who = VA.civById(id) or VA.civByName(id)
			if by ~= "" and SqBrain.blame then SqBrain.blame(by, "hurt " .. (who and who.name or "a civilian")) end
		end
	end
end

-- held by a creature: placed at the point each tick, lying limp (or struggling), can't act; let go when the key goes
local function carryTick()
	local now = GetTime()
	for _, V in ipairs(SQ.all or {}) do
		local b = "villagers.carry." .. PRE .. V.id .. "."
		if V.alive and HasKey(b .. "x") then
			local p = Vec(GetFloat(b .. "x"), GetFloat(b .. "y"), GetFloat(b .. "z"))
			local by = str(b .. "by")
			if by == "" then by = "something" end
			if not V.carried then
				V.carried = {by = by, t = now}
				V.fight, V.engage = nil, nil
				if SqCombat then SqCombat.prove(VA.kindByName(by)) end
				if V.conv then SqBrain.endConv(V.conv) end
				V.override, V.engaged, V.asleep, V.tending = nil, nil, false, nil
				SqNav.stop(V.w)
				SqPlaces.release(V.id)
				SqBrain.happen(V, by .. " has grabbed you and is dragging you away!", true,
					{text = by .. " grabbed me and dragged me off", importance = 5, kind = "event", feel = -3})
				SqBrain.witness("carry:" .. V.id, VecAdd(p, Vec(0, 0.4, 0)), {skip = {[V] = true}, alarm = true,
					seen = "You SEE " .. by .. " dragging " .. V.name .. " away, {d} m away!",
					heard = "You HEAR " .. V.name .. " screaming, {d} m away.",
					mem = {text = "Saw " .. by .. " drag " .. V.name .. " away", who = {V.name}, importance = 5, kind = "event"}})
			end
			local prev = V.carried.last or p
			local dir = VecSub(p, prev)
			dir[2] = 0
			if VecLength(dir) > 0.01 then V.carried.head = VecNormalize(VecScale(dir, -1)) end
			V.carried.last = VecCopy(p)
			V.posture = "lie"
			V.lie = {pos = VecCopy(p), head = V.carried.head or VecCopy(V.w.fwd), floor = VecCopy(p)}
			SqNav.warp(V.w, p)
		elseif V.carried then
			V.carried = nil
			if V.alive and not V.downed then
				V.posture = "stand"
				V.lie = nil
				V.planKey = nil
				V.freedT = now                     -- (told a second later: a creature that lets go to kill - Lily - first)
			end
		end
		if V.freedT and now - V.freedT > 1 then
			V.freedT = nil
			if V.alive and not V.downed and not V.carried then
				V.thinkDue = true
				SqBrain.happen(V, "You are free! You scramble to your feet.", true)
			end
		end
		-- slowed (webs): until the host time .until
		local sb = "villagers.slow." .. PRE .. V.id .. "."
		local f = HasKey(sb .. "factor") and now < GetFloat(sb .. "until") and math.max(0.05, math.min(1, GetFloat(sb .. "factor"))) or nil
		if f and not V.w.slow then
			SqBrain.happen(V, "You are stuck in something sticky: you can barely move!", true)
		end
		V.w.slow = f
	end
end

-- how much noise a villager makes, 0..1 (for creatures that hunt by sound)
local function noiseOf(V)
	if not V.alive then return 0 end
	if V.carried then return 0.9 end
	if V.asleep then return 0.02 end
	local n = 0.05
	if V.w.state == "walking" then n = (V.w.speedNow or 0) > 2.5 and 0.7 or 0.3 end
	if V.spraying or V.striking and GetTime() - V.striking < 1 then n = math.max(n, 0.8) end
	if V.firedT and GetTime() - V.firedT < 2 then n = 1 end
	if V.override and V.override.kind == "fight" then n = math.max(n, 0.8) end
	if V.lineT and #V.lineT > 0 and GetTime() - V.lineT[#V.lineT] < 4 then
		n = math.max(n, SqBrain.voiceOf(V) == "yell" and 1 or (SqBrain.voiceOf(V) == "whisper" and 0.15 or 0.6))
	end
	if V.downed then n = math.min(n, 0.2) end
	return n
end

-- ---------------------------------------------------------------- in: blame, flashes, smoke
-- (2026-11-21, asked by the Wardrobe session for the user's McPuppet Tactical Gear Pack; generic for any mod)
--   villagers.cause.<n % 16>.x/y/z/r/until/handled   a device's blast or shot (a trap, a mine, a charge): the engine's
--     explosion / projectile hits within r m before until name nobody - no shooter is guessed from who aims there.
--     (the user, 2026-11-21: villagers don't know who set a trap unless they see it, or work it out themselves from
--     who holds what.) handled = true: the mod hurt the villagers itself (villagers.hurt), so those engine hits don't
--     hurt them again
--   villagers.flash.<n % 16>.x/y/z/range/strength   a flash-bang: who sees it (eyes, walls, facing) is blinded
--     and stunned for up to VA.FLASH_SEC * strength s, everyone in range hears the bang
--   villagers.cover.<n % 16>.x/y/z/r/until/id   smoke: a sphere villagers can't see through (or past 1.5 m inside);
--     the same id again replaces the cloud (a drifting one)
VA.causes, VA.covers = VA.causes or {}, VA.covers or {}
VA.FLASH_SEC = 6

local function ringTick(name, fn)
	local last = GetInt("villagers." .. name .. ".last")
	local k = name .. "Seen"
	VA[k] = VA[k] or last
	if VA[k] > last then VA[k] = last end
	while VA[k] < last do
		VA[k] = VA[k] + 1
		fn("villagers." .. name .. "." .. (VA[k] % 16) .. ".")
	end
end

local function pointOf(b) return Vec(GetFloat(b .. "x"), GetFloat(b .. "y"), GetFloat(b .. "z")) end

function VA.causeTick()
	local now = GetTime()
	ringTick("cause", function(b)
		VA.causes[#VA.causes + 1] = {pos = pointOf(b), r = num(b .. "r", 3),
			untilT = math.min(now + 5, num(b .. "until", now + 0.5)), handled = GetBool(b .. "handled")}
	end)
	for i = #VA.causes, 1, -1 do if now > VA.causes[i].untilT then table.remove(VA.causes, i) end end
end

-- a device's blast / shot at this point (the newest cause that covers it): found, handled, the cause's point
function VA.causeAt(point)
	for i = #VA.causes, 1, -1 do
		local c = VA.causes[i]
		if VecLength(VecSub(point, c.pos)) <= c.r then return true, c.handled, c.pos end
	end
	return false, false, nil
end

-- does smoke block the line a -> b?
function VA.smokeBlocks(a, b)
	local ab = VecSub(b, a)
	local L = VecLength(ab)
	if L <= 1.5 then return false end                        -- (an arm's length: seen even in smoke)
	for _, c in ipairs(VA.covers) do
		local t = math.max(0, math.min(1, VecDot(VecSub(c.pos, a), ab) / (L * L)))
		if VecLength(VecSub(VecAdd(a, VecScale(ab, t)), c.pos)) < c.r then return true end
	end
	return false
end

local function coverTick(now)
	ringTick("cover", function(b)
		local c = {pos = pointOf(b), r = num(b .. "r", 4), untilT = num(b .. "until", now + 20), id = str(b .. "id")}
		for i = #VA.covers, 1, -1 do if c.id ~= "" and VA.covers[i].id == c.id then table.remove(VA.covers, i) end end
		VA.covers[#VA.covers + 1] = c
	end)
	for i = #VA.covers, 1, -1 do if now > VA.covers[i].untilT then table.remove(VA.covers, i) end end
end

local function flashTick(now)
	ringTick("flash", function(b)
		local p = pointOf(b)
		local range = num(b .. "range", 15)
		local strength = math.max(0, math.min(1, num(b .. "strength", 1)))
		local list = {}
		for _, V in ipairs(SQ.all or {}) do
			if V.alive and not V.carried then
				local eye = VecAdd(V.w.pos, Vec(0, 1.6, 0))
				local d = VecLength(VecSub(p, eye))
				if d < range then
					local open = SqPerceive.clear(eye, p)
					local fl = Vec(p[1] - V.w.pos[1], 0, p[3] - V.w.pos[3])
					local L = VecLength(fl)
					local c = L > 0.5 and (fl[1] * V.w.fwd[1] + fl[3] * V.w.fwd[3]) / L or 1
					-- (eyes on it: full; to the side: half; behind: the glare off the walls)
					local look = (not open or V.asleep or VA.smokeBlocks(eye, p)) and 0 or (c > 0.3 and 1 or (c > -0.35 and 0.5 or 0.15))
					local s = strength * (1 - 0.6 * d / range)
					local blind = look * s * VA.FLASH_SEC
					local where = SqBrain.whereWords(V, p)
					local text
					if blind >= 0.5 then
						V.blindUntil = math.max(V.blindUntil or 0, now + blind)
						if V.conv then SqBrain.endConv(V.conv) end
						SqNav.stop(V.w)
						SqLife.setOverride(V, {kind = "stay", untilT = now + blind + 0.5})
						text = "A blinding white flash and a deafening bang, " .. where .. "! You can't see a thing for a few seconds and your ears ring."
					else
						if V.asleep and d < range * 0.7 then SqLife.setOverride(V, {kind = "stay", untilT = now + 3}) end
						text = "A deafening bang, " .. (open and "" or "muffled, through the walls, ") .. where .. "! You didn't see what it was."
					end
					list[#list + 1] = {O = V, text = text, seen = blind >= 0.5, d = d,
						mem = {text = blind >= 0.5 and "A flash-bang blinded me" or "Heard a deafening bang", importance = 3, kind = "event"}}
				end
			end
		end
		SqBrain.incident(list)
	end)
end

function VA.blind(V) return V.blindUntil ~= nil and GetTime() < V.blindUntil end

-- ---------------------------------------------------------------- out: who and where the villagers are
local function publish()
	local now = GetTime()
	local ids = {}
	for _, V in ipairs(SQ.all or {}) do
		ids[#ids + 1] = PRE .. V.id
		local p = V.posture == "lie" and V.lie and V.lie.pos or V.w.pos
		-- the shared bus (the Villagers mod's fields, so every creature mod reads a soldier as it reads a villager)
		local b = "villagers.v." .. PRE .. V.id .. "."
		SetString(b .. "name", V.name)
		SetFloat(b .. "x", p[1]); SetFloat(b .. "y", p[2]); SetFloat(b .. "z", p[3])
		SetFloat(b .. "hp", V.alive and V.hp or 0)
		SetBool(b .. "alive", V.alive == true)
		SetBool(b .. "asleep", V.asleep == true)
		SetBool(b .. "downed", V.downed == true)
		SetString(b .. "doing", V.alive and (SqLife.doingText(V) or "") or "dead")
		SetInt(b .. "shape", V.hitShape or 0)
		SetFloat(b .. "noise", noiseOf(V))
		SetBool(b .. "carried", V.carried ~= nil)
		SetBool(b .. "blind", VA.blind(V))
		SetBool(b .. "soldier", true)
		-- what the villagers see of us: a soldier, by name (they each make up their own mind about soldiers)
		local t = "villagers.thing." .. PRE .. V.id .. "."
		if V.alive then
			SetString(t .. "kind", "soldier")
			if V.anchor and IsHandleValid(V.anchor) then SetInt(t .. "body", V.anchor) end
			SetFloat(t .. "x", p[1]); SetFloat(t .. "y", p[2] + 1.0); SetFloat(t .. "z", p[3])
			SetString(t .. "name", V.name .. " (a soldier)")
			SetString(t .. "doing", V.fight and "firing a weapon" or (V.downed and "lying wounded" or (V.asleep and "asleep" or "on duty, armed")))
			SetBool(t .. "gone", false)
		else
			SetBool(t .. "gone", true)
		end
		-- the squad's own keys
		local q = "squad.s." .. V.id .. "."
		SetString(q .. "name", V.name); SetString(q .. "rank", V.p.rank or ""); SetString(q .. "role", V.p.role or "")
		SetFloat(q .. "x", p[1]); SetFloat(q .. "y", p[2]); SetFloat(q .. "z", p[3])
		SetFloat(q .. "hp", V.alive and V.hp or 0); SetBool(q .. "alive", V.alive == true); SetBool(q .. "downed", V.downed == true)
		SetBool(q .. "fighting", V.fight ~= nil); SetString(q .. "target", V.fight and V.fight.T.name or "")
		SetString(q .. "firemode", V.roe or "free"); SetString(q .. "doing", V.alive and (SqLife.doingText(V) or "") or "dead")
		SetString(q .. "bus", PRE .. V.id)
	end
	SetBool("squad.present", true)
	SetInt("squad.version", VA.VERSION)
	local own = {}
	for _, V in ipairs(SQ.all or {}) do own[#own + 1] = V.id end
	SetString("squad.list", table.concat(own, ","))
	local L = SqBrain.leader and SqBrain.leader()
	SetString("squad.leader", L and L.id or "")
	for k in pairs(VA.kinds) do
		if SqCombat then SetString("squad.stance." .. k, SqCombat.stanceOf(k)) end
	end
	-- how the villagers know soldiers
	SetString("villagers.kind.soldier.name", "a soldier")
	SetString("villagers.kind.soldier.note", "one of the armed soldiers posted here to protect people from the creatures; they patrol, camp nearby and shoot at monsters")
	SetFloat("villagers.kind.soldier.danger", 0)
	SetString("villagers.kind.soldier.feel", "like")
	-- guests of the Villagers mod (its API 3): it puts our ids on villagers.list while its beat is fresh; without it
	-- (not installed, or an older one) the list is ours to write as long as nobody else's ids are on it
	local guests = table.concat(ids, ",")
	SetString("villagers.guest.squad", guests)
	local beat = now - GetFloat("villagers.beat")
	local hosted = HasKey("villagers.beat") and beat >= 0 and beat < 2
	if not hosted then
		local foreign = false
		for id in GetString("villagers.list"):gmatch("[^,%s]+") do if id:sub(1, #PRE) ~= PRE then foreign = true end end
		if not foreign then
			SetBool("villagers.present", true)
			SetString("villagers.list", guests)
			VA.hosting = true
		end
	else
		VA.hosting = false
	end
end

-- (the level starts) a list left over from an earlier level would look like a running Villagers mod: if it runs it
-- writes its list again within half a second
function SqApi.init()
	local stale = true
	local beat = GetTime() - GetFloat("villagers.beat")
	if HasKey("villagers.beat") and beat >= 0 and beat < 2 then stale = false end
	if stale then ClearKey("villagers.list"); ClearKey("villagers.present") end
	ClearKey("squad")
end

function SqApi.destroy()
	ClearKey("villagers.guest.squad")
	for _, V in ipairs(SQ.all or {}) do
		ClearKey("villagers.v." .. PRE .. V.id)
		ClearKey("villagers.thing." .. PRE .. V.id)
	end
	if VA.hosting then ClearKey("villagers.list"); ClearKey("villagers.present") end
	ClearKey("squad")
end

function SqApi.tick(dt)
	local now = GetTime()
	if now >= (VA.refreshT or 0) then
		VA.refreshT = now + 0.5
		refresh()
		publish()
	end
	newsTick()
	tellTick()
	hurtTick()
	carryTick()
	coverTick(now)
	flashTick(now)
end
