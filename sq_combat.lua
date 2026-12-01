-- AI Squad: fighting. Reflexes only - what a trained soldier does without thinking: see a hostile creature, call it,
-- aim, fire in bursts, keep the right distance, hold fire while a friend is in the line, reload, fall back when badly
-- hurt. What to fight, when to hold fire, where to go and who does what are the soldier's AI and its orders
-- (sq_brain.lua: engage, fire_mode, order, assess).
--
-- Shots are our own hit-scan, not the engine's Shoot (measured by the creature mods: their hit boxes let script
-- bullets through, and every engine bullet cuts a hole that multiplayer replays on every client). A ray from the
-- muzzle, with the shooter's error, stops at the first of: the world, a creature's hit point, a person. Damage goes
-- where each owner takes it:
--   creatures of the user's mods  their damage queues, aimed with their published hit points
--                                 (abyssipede.* / dreadweaver.* / silkmaw.*: "x y z amount;" and "id x y z r head;")
--   any other mod's creature      squad.shot.<n % 16>.* (API.md) and, so it does something today, villagers.strike.*
--   villagers                     villagers.hurt.* with the soldier's name
--   players                       ApplyPlayerDamage (the Inventory's armour applies by itself)
--   soldiers                      SqBrain.hurt
-- The rocket launcher is the engine's own rocket (Shoot "rocket"): its blast is an engine explosion that every mod
-- already reads.
-- (no #version line: included by main.lua)

SqCombat = {
	stance = {},            -- kind -> "hostile" | "watch" | "friendly": the squad's own judgement (the leader's assess call)
	proven = {},            -- kind -> time: it hurt or took someone
	offenders = {},         -- lower-case name -> {t, what}: a person who hurt someone (may be engaged for a while)
	known = {},             -- thing id -> {pos, t, by, name, kind}: where the squad last saw a hostile creature
	spheres = {},           -- thing id -> { {pos, r, head}, ... }: creatures' hit points
	contactT = -1e9,        -- when a soldier last had a target
	shotN = 0,
}

local SC = SqCombat

-- every = s between shots of a burst; burst = shots {min, max}; pause = s between bursts; spread = radians of error for
-- a perfect shot (x 1.7 - aim, more when moving or hurt); ideal = the distance band they try to keep; dmgThing =
-- health of a creature's (120-160) a hit takes; dmgPerson = of a person's 100
SQ_WEAPONS = {
	rifle = {name = "a rifle", tool = "rifle", mag = 20, reload = 2.4, every = 0.17, burst = {2, 4}, pause = {0.6, 1.2},
		spread = 0.014, range = 45, ideal = {9, 26}, dmgThing = 5, dmgPerson = 22, snd = "rifle", muzzle = Vec(-0.025, 0.175, -1.125),
		rh = Vec(0, 0.05, -0.1), lh = Vec(-0.05, 0.075, -0.35), scale = 0.5},
	gun = {name = "a pistol", tool = "gun", mag = 10, reload = 1.6, every = 0.34, burst = {1, 3}, pause = {0.5, 1.0},
		spread = 0.028, range = 26, ideal = {6, 14}, dmgThing = 3, dmgPerson = 15, snd = "gun", muzzle = Vec(-0.025, 0.15, -0.475),
		rh = Vec(-0.015, 0.045, -0.067), scale = 0.45},
	shotgun = {name = "a shotgun", tool = "shotgun", mag = 6, reload = 2.8, every = 0.95, burst = {1, 2}, pause = {0.3, 0.7},
		spread = 0.02, pellets = 6, pelletSpread = 0.055, range = 18, ideal = {4, 9}, dmgThing = 3.2, dmgPerson = 9, snd = "shotgun",
		muzzle = Vec(-0.025, 0.125, -1.125), rh = Vec(0, 0, -0.15), lh = Vec(-0.025, 0.025, -0.55), scale = 0.5},
	rocket = {name = "a rocket launcher", tool = "rocket", mag = 1, reload = 4.5, every = 1, burst = {1, 1}, pause = {2.5, 4},
		spread = 0.01, range = 45, ideal = {16, 34}, rocket = true, rounds = 6, sidearm = "gun", snd = "launcher",
		muzzle = Vec(-0.02, 0.14, -0.64), rh = Vec(0, -0.06, -0.18), lh = Vec(0, -0.04, -0.38), scale = 0.4,
		voxPos = Vec(-0.02, -0.14, -0.08), object = "rocket_launcher"},
}

-- the user's creature mods take damage through a queue, aimed with their hit points (thing ids: ab3, dw1, gc12)
SQ_DAMAGE_API = {
	{idp = "ab", reg = "abyssipede"},
	{idp = "dw", reg = "dreadweaver"},
	{idp = "gc", reg = "silkmaw"},
}
-- kinds that are things, not creatures (the Tactical Gear Pack's planted devices): never shot at by reflex
SQ_NOT_TARGETS = {tacexplosive = true, tacdevice = true, soldier = true}

local function now() return GetTime() end
local function rnd(a, b) return a + (b - a) * SqRand() end

-- ---------------------------------------------------------------- weapons
function SqCombat.arm(V)
	local id = V.p.weapon or "rifle"
	local w = SQ_WEAPONS[id] or SQ_WEAPONS.rifle
	V.gun = {id = SQ_WEAPONS[id] and id or "rifle", mag = w.mag, rounds = w.rounds, nextShot = 0, reloadUntil = 0, burst = 0}
	if w.sidearm then V.sidearm = {id = w.sidearm, mag = SQ_WEAPONS[w.sidearm].mag, nextShot = 0, reloadUntil = 0, burst = 0} end
	V.roe = V.roe or "free"
	V.shotN = 0
end

local function weaponOf(g) return SQ_WEAPONS[g.id] end

function SqCombat.weaponName(V)
	local g = V.gunNow or V.gun
	return g and weaponOf(g).name or nil
end

-- ---------------------------------------------------------------- who is where
-- everyone a bullet can hit and nobody should: {kind = "player"|"civ"|"soldier", pos (feet), name, low (lying), ref}
function SqCombat.people()
	if SC.peopleT == now() then return SC.peopleL end
	local l = {}
	for _, p in ipairs(GetAllPlayers()) do
		if GetPlayerHealth(p) > 0 then
			l[#l + 1] = {kind = "player", pos = GetPlayerTransform(p).pos, name = GetPlayerName(p), player = p}
		end
	end
	for _, c in ipairs(SqApi.civs or {}) do
		if c.alive then l[#l + 1] = {kind = "civ", pos = c.pos, name = c.name, civ = c, low = c.downed or c.asleep or c.carried} end
	end
	for _, O in ipairs(SQ.all or {}) do
		if O.alive then
			local lying = O.posture == "lie" and O.lie
			l[#l + 1] = {kind = "soldier", pos = lying and O.lie.pos or O.w.pos, name = O.name, V = O, low = lying and true or nil}
		end
	end
	SC.peopleT, SC.peopleL = now(), l
	return l
end

local function chestOf(e) return VecAdd(e.pos, Vec(0, e.low and 0.3 or 1.1, 0)) end

-- ---------------------------------------------------------------- creatures: stance, hit points
function SqCombat.stanceOf(k)
	if not k or SQ_NOT_TARGETS[k] then return "watch" end
	if SC.stance[k] then return SC.stance[k] end
	if SC.proven[k] then return "hostile" end
	local K = SqApi.kinds[k]
	if not K then return "watch" end
	if K.feel == "like" or K.feel == "love" or K.feel == "revere" then return "friendly" end
	if K.danger >= 0.5 then return "hostile" end
	if K.danger < 0.2 then return "friendly" end
	return "watch"
end

-- a kind hurt or took someone: hostile from now on, whatever the squad thought of it
function SqCombat.prove(k)
	if not k or SQ_NOT_TARGETS[k] then return end
	SC.proven[k] = now()
	if SC.stance[k] ~= "hostile" then SC.stance[k] = nil end
end

-- a person (player or villager, by name) hurt someone: the soldiers may use force on them for a while
function SqCombat.offend(name, what)
	if not name or name == "" then return end
	SC.offenders[name:lower()] = {t = now(), what = what}
end

function SqCombat.offender(name)
	local o = name and SC.offenders[name:lower()]
	if o and now() - o.t < SQ_CFG.offenderFor then return o end
	return nil
end

local function readSpheres()
	local out = {}
	for _, api in ipairs(SQ_DAMAGE_API) do
		local s = GetString(api.reg .. ".hitpoints")
		for entry in s:gmatch("([^;]+);") do
			local f = {}
			for x in entry:gmatch("%S+") do f[#f + 1] = x end
			local x, y, z, r = tonumber(f[2]), tonumber(f[3]), tonumber(f[4]), tonumber(f[5])
			if f[1] and x and y and z then
				local id = api.idp .. f[1]
				out[id] = out[id] or {}
				local l = out[id]
				l[#l + 1] = {pos = Vec(x, y, z), r = r or 0.5, head = f[6] == "1" or f[6] == "true" or f[6] == "head"}
			end
		end
	end
	SC.spheres = out
end

local function damageApi(id)
	for _, api in ipairs(SQ_DAMAGE_API) do
		if id:match("^" .. api.idp .. "%d+$") then return api end
	end
	return nil
end

-- where to aim at a creature and what a ray must come near: its published hit points, else its middle
local function spheresOf(t)
	local l = SC.spheres[t.id]
	if l and #l > 0 then return l end
	return {{pos = t.pos, r = SQ_CFG.hitThing}}
end

-- ---------------------------------------------------------------- the line of fire
local function clearWorld(a, b)
	local d = VecSub(b, a)
	local L = VecLength(d)
	if L < 0.3 then return true end
	QueryCollisionMask(SQ_RAYMASK)
	local hit, dist = QueryRaycast(a, VecScale(d, 1 / L), L)
	return (not hit) or (L - dist) < 0.6            -- (stopping on the thing itself, or just short of it, still counts)
end

-- is a friend near the segment a -> b (and nearer than b)? returns that friend's name
function SqCombat.friendInLine(V, a, b, T)
	local ab = VecSub(b, a)
	local L2 = VecDot(ab, ab)
	if L2 < 0.01 then return nil end
	for _, e in ipairs(SC.people()) do
		local isTarget = T and ((T.kind == "player" and e.player == T.player) or (T.kind == "civ" and e.civ and e.civ.id == T.id)
			or (T.kind == "soldier" and e.V == T.V))
		if e.V ~= V and not isTarget and not (e.V and e.V.team ~= V.team) then
			local c = chestOf(e)
			local t = VecDot(VecSub(c, a), ab) / L2
			if t > 0.03 and t < 1.0 then
				local q = VecAdd(a, VecScale(ab, t))
				local off = VecSub(c, q)
				-- (a standing body is taller than it is wide: less margin above and below)
				local h = math.sqrt(off[1] * off[1] + off[3] * off[3])
				if h < SQ_CFG.friendClear and math.abs(off[2]) < (e.low and 0.6 or 1.1) then return e.name end
			end
		end
	end
	return nil
end

function SqCombat.eye(V) return VecAdd(V.w.pos, Vec(0, 1.55, 0)) end

function SqCombat.muzzle(V, aim)
	local from = VecAdd(V.w.pos, Vec(0, 1.4, 0))
	local d = VecSub(aim, from)
	local L = VecLength(d)
	if L < 0.01 then return from, Vec(V.w.fwd[1], 0, V.w.fwd[3]) end
	d = VecScale(d, 1 / L)
	return VecAdd(from, VecScale(d, math.min(0.7, L * 0.5))), d
end

-- ---------------------------------------------------------------- targets
-- T = {kind = "thing", id, name, k} | {kind = "player", player, name} | {kind = "civ", id, name} | {kind = "soldier", V, name}
function SqCombat.targetThing(T)
	if T.kind ~= "thing" then return nil end
	return SqApi.thingById(T.id)
end

function SqCombat.targetAlive(T)
	if T.kind == "thing" then return SqApi.thingById(T.id) ~= nil end
	if T.kind == "player" then return IsPlayerValid(T.player) and GetPlayerHealth(T.player) > 0 end
	if T.kind == "civ" then local c = SqApi.civById(T.id); return c ~= nil and c.alive and not c.downed end
	if T.kind == "soldier" then return T.V.alive and not T.V.downed end
	return false
end

function SqCombat.targetPos(T)
	if T.kind == "thing" then local t = SqApi.thingById(T.id); return t and t.pos or nil end
	if T.kind == "player" then return IsPlayerValid(T.player) and VecAdd(GetPlayerTransform(T.player).pos, Vec(0, 1.1, 0)) or nil end
	if T.kind == "civ" then local c = SqApi.civById(T.id); return c and VecAdd(c.pos, Vec(0, 1.1, 0)) or nil end
	if T.kind == "soldier" then return VecAdd(T.V.w.pos, Vec(0, 1.1, 0)) end
	return nil
end

-- the point V aims at: for a creature the hit point it can best reach (the marksman goes for the head; never one
-- with a friend in the line), with sight of it; nil when there is none
function SqCombat.aimPoint(V, T)
	local eye = SC.eye(V)
	if T.kind ~= "thing" then
		local p = SC.targetPos(T)
		if p and clearWorld(eye, p) then return p, SC.friendInLine(V, eye, p, T) end
		return nil
	end
	local t = SqApi.thingById(T.id)
	if not t or t.hidden then return nil end
	local best, bs, blockedBy = nil, -1e9, nil
	for _, s in ipairs(spheresOf(t)) do
		local d = VecLength(VecSub(s.pos, eye))
		if d < SQ_CFG.engageRange and clearWorld(eye, s.pos) then
			local friend = SC.friendInLine(V, eye, s.pos, T)
			if friend then blockedBy = friend
			else
				local sc = -d + (s.head and (V.p.marksman and 12 or 3) or 0)
				if sc > bs then best, bs = s.pos, sc end
			end
		end
	end
	return best, (not best) and blockedBy or nil
end

-- is someone held by a creature next to this point? (the one to shoot first)
local function holdsSomeone(pos)
	for _, e in ipairs(SC.people()) do
		local held = (e.civ and e.civ.carried) or (e.V and e.V.carried)
		if held and VecLength(VecSub(e.pos, pos)) < 5 then return e.name end
	end
	return nil
end

local function canFight(V)
	return V.alive and not V.downed and not V.carried and not V.asleep and not V.tending and not (V.ragUntil and now() < V.ragUntil)
		and not (SqApi.blind and SqApi.blind(V))
end

-- V's look round for a target (every SQ_CFG.scanEvery s)
function SqCombat.scan(V)
	local t0 = now()
	if not canFight(V) then V.fight = nil; return end
	local eye = SC.eye(V)
	local best, bs, bestAim = nil, -1e9, nil
	-- a person the soldier's AI chose to use the weapon on (engage): kept while they are an offender and standing
	local E = V.engage
	if E and E.T and (E.T.kind ~= "thing") then
		if not SC.targetAlive(E.T) or (E.untilT and t0 > E.untilT) then V.engage = nil
		else
			local aim, blocked = SC.aimPoint(V, E.T)
			best, bs, bestAim = E.T, 1e6, aim
			V.blockedBy = blocked
		end
	end
	if not best and V.roe ~= "hold" then
		for _, th in ipairs(SqApi.things) do
			local st = SC.stanceOf(th.kind)
			local ordered = E and E.T and E.T.kind == "thing" and (E.T.id == th.id or E.T.k == th.kind)
			local ok = st == "hostile" and (V.roe == "free" or SC.proven[th.kind]) or ordered
			if ok and not th.hidden then
				local d = VecLength(VecSub(th.pos, eye))
				if d < SQ_CFG.engageRange then
					local T = {kind = "thing", id = th.id, name = th.name, k = th.kind}
					local aim, blocked = SC.aimPoint(V, T)
					if aim or blocked then
						local K = SqApi.kinds[th.kind] or {}
						local sc = (K.danger or 0) * 10 - d * 0.25 + (aim and 6 or 0)
						if holdsSomeone(th.pos) then sc = sc + 30 end
						if ordered then sc = sc + 50 end
						if V.fight and V.fight.T.kind == "thing" and V.fight.T.id == th.id then sc = sc + 4 end
						if sc > bs then best, bs, bestAim = T, sc, aim; V.blockedBy = blocked end
						-- the squad knows where it is now
						SC.known[th.id] = {pos = VecCopy(th.pos), t = t0, by = V.name, name = th.name, kind = th.kind}
					end
				end
			end
		end
	end
	-- (an exercise, or a second squad of another side: SQ.all may hold soldiers of two teams - V.team - who fight each other)
	if V.roe ~= "hold" then
		for _, O in ipairs(SQ.all or {}) do
			if O.team ~= V.team and O.alive and not O.downed then
				local d = VecLength(VecSub(O.w.pos, V.w.pos))
				if d < SQ_CFG.engageRange then
					local T = {kind = "soldier", V = O, name = O.name}
					local aim, blocked = SC.aimPoint(V, T)
					if aim or blocked then
						local sc = 8 - d * 0.25 + (aim and 6 or 0) + ((V.fight and V.fight.T.V == O) and 4 or 0)
						if sc > bs then best, bs, bestAim = T, sc, aim; V.blockedBy = blocked end
					end
				end
			end
		end
	end
	if best then
		local f = V.fight
		local same = f and f.T.kind == best.kind and (f.T.id == best.id) and (f.T.player == best.player) and (f.T.V == best.V)
		if not same then
			local quick = 1 - (V.p.aim or 0.5)
			f = {T = best, since = t0, readyT = t0 + SQ_CFG.reactMin + (SQ_CFG.reactMax - SQ_CFG.reactMin) * quick}
			V.fight = f
			SqCombat.onContact(V, best)
		end
		f.aim = bestAim
		if bestAim then f.seenT, f.lastPos = t0, VecCopy(bestAim) end
		f.lastPos = f.lastPos or SC.targetPos(best)
		SC.contactT = t0
		return
	end
	-- nothing in sight: keep after the one just lost for a while; else go for what the squad has in sight
	local f = V.fight
	if f then
		if not SC.targetAlive(f.T) then SqCombat.onGone(V, f); V.fight = nil
		elseif t0 - (f.seenT or f.since) > SQ_CFG.lostAfter then V.fight = nil; V.thinkDue = true
		else f.aim = nil end
		return
	end
	if V.roe == "free" and not SqCombat.holding(V) then
		local kn, kd = nil, 60
		for id, k in pairs(SC.known) do
			if t0 - k.t < 4 and SqApi.thingById(id) and SC.stanceOf(k.kind) == "hostile" then
				local d = VecLength(VecSub(k.pos, V.w.pos))
				if d < kd then kn, kd = id, d end
			end
		end
		if kn then
			local k = SC.known[kn]
			V.fight = {T = {kind = "thing", id = kn, name = k.name, k = k.kind}, since = t0, readyT = t0 + 0.6, lastPos = VecCopy(k.pos),
				seenT = t0 - SQ_CFG.lostAfter + 4, support = true}
		end
	end
end

-- does an order pin V where they stand (they fire from there, but don't go after anything)?
function SqCombat.holding(V)
	local o = V.override
	if o and (o.kind == "stay" or o.kind == "tend" or o.kind == "fire" or o.kind == "fetch") then return true end
	local d = SqLife.duty and SqLife.duty(V)
	return d and (d.kind == "hold") or false
end

-- ---------------------------------------------------------------- calls and the squad's picture
local DIRS = {"north", "north-east", "east", "south-east", "south", "south-west", "west", "north-west"}
function SqCombat.compass(from, to)
	local dx, dz = to[1] - from[1], to[3] - from[3]
	if dx * dx + dz * dz < 1 then return "right here" end
	local a = math.atan2(dx, -dz)                       -- (north = -z)
	return DIRS[math.floor((a / (math.pi / 4)) + 0.5) % 8 + 1]
end

-- a scripted call (no request): what soldiers shout without thinking. Sparse, and only where a player can hear it
function SqCombat.bark(V, text, force)
	local t0 = now()
	if (SQ_CFG.barkEvery or 0) <= 0 or not SqBrain.ready() then return end
	if not force and (t0 < (V.barkT or 0) or t0 < (SC.barkT or 0)) then return end
	if (V.talkUntil or 0) > t0 or V.conv then return end
	if not SqBrain.playerNear(V, 45) then return end
	V.barkT, SC.barkT = t0 + SQ_CFG.barkEvery, t0 + SQ_CFG.barkGap
	V.yellUntil = t0 + 4
	SqBrain.say(V, text)
end

function SqCombat.onContact(V, T)
	local t0 = now()
	local pos = SC.targetPos(T) or V.w.pos
	local quiet = t0 - (SC.lastContactT or -1e9) > 20
	SC.lastContactT = t0
	if T.kind == "thing" then
		local what = (T.name or "something"):gsub("^an? ", ""):gsub("^the ", "")
		if not V.fight.support then SqCombat.bark(V, "Contact! " .. what:sub(1, 1):upper() .. what:sub(2) .. ", " .. SC.compass(V.w.pos, pos) .. "!", quiet) end
		if quiet and SqBrain.contact then SqBrain.contact(V, T, pos) end
	end
	-- sleepers near the fight wake
	for _, O in ipairs(SQ.all or {}) do
		if O ~= V and O.alive and O.asleep and VecLength(VecSub(O.w.pos, V.w.pos)) < 60 then SqBrain.wake(O, "the alarm") end
	end
end

function SqCombat.onGone(V, f)
	local hitRecently = f.hitT and now() - f.hitT < 4
	V.thinkDue = true
	if SqBrain.targetGone then SqBrain.targetGone(V, f.T, hitRecently) end
end

-- ---------------------------------------------------------------- hits
local function hurtThing(V, th, point, amount, w, from)
	local api = damageApi(th.id)
	amount = amount * (SQ_CFG.firepower or 1)
	if api then
		SetString(api.reg .. ".damage", GetString(api.reg .. ".damage") .. string.format("%.2f %.2f %.2f %.1f;", point[1], point[2], point[3], amount))
	else
		-- (a creature of a mod we don't know: its owner can read squad.shot; villagers.strike is the ring creature mods
		--  already read for villagers' blows)
		local n = GetInt("villagers.strike.last") + 1
		local b = "villagers.strike." .. (n % 16) .. "."
		SetString(b .. "by", "sq_" .. V.id); SetString(b .. "name", V.name); SetString(b .. "thing", th.id); SetString(b .. "kind", th.kind)
		SetInt(b .. "body", th.body or 0); SetFloat(b .. "amount", amount)
		SetFloat(b .. "x", from[1]); SetFloat(b .. "y", from[2]); SetFloat(b .. "z", from[3])
		SetInt("villagers.strike.last", n)
	end
	local n = GetInt("squad.shot.last") + 1
	local b = "squad.shot." .. (n % 16) .. "."
	SetString(b .. "by", V.id); SetString(b .. "name", V.name); SetString(b .. "weapon", w.tool)
	SetString(b .. "thing", th.id); SetString(b .. "kind", th.kind); SetInt(b .. "body", th.body or 0)
	SetFloat(b .. "amount", amount); SetBool(b .. "handled", api ~= nil)
	SetFloat(b .. "x", point[1]); SetFloat(b .. "y", point[2]); SetFloat(b .. "z", point[3])
	SetFloat(b .. "fx", from[1]); SetFloat(b .. "fy", from[2]); SetFloat(b .. "fz", from[3])
	SetInt("squad.shot.last", n)
end

local function hurtCiv(V, c, amount, from)
	local n = GetInt("villagers.hurt.last") + 1
	local b = "villagers.hurt." .. (n % 16) .. "."
	SetString(b .. "target", c.id); SetString(b .. "shape", ""); SetFloat(b .. "amount", amount); SetString(b .. "by", V.name)
	SetFloat(b .. "x", from[1]); SetFloat(b .. "y", from[2]); SetFloat(b .. "z", from[3]); SetFloat(b .. "knock", 1.5)
	SetInt("villagers.hurt.last", n)
end

-- one ray: the first thing it meets. Returns the end point and what was hit ("world" | "thing" | "player" | "civ" |
-- "soldier" | nil for nothing in range)
function SqCombat.trace(V, from, dir, range)
	QueryCollisionMask(SQ_RAYMASK)
	local hit, dist = QueryRaycast(from, dir, range)
	local stop = hit and dist or range
	local bestT, what, ref = stop, hit and "world" or nil, nil
	-- creatures
	for _, th in ipairs(SqApi.things) do
		if not SQ_NOT_TARGETS[th.kind] then
			for _, s in ipairs(spheresOf(th)) do
				local oc = VecSub(s.pos, from)
				local t = VecDot(oc, dir)
				if t > 0 and t - s.r < bestT then
					local off2 = VecDot(oc, oc) - t * t
					if off2 < s.r * s.r then
						local tt = t - math.sqrt(s.r * s.r - off2)
						if tt > 0 and tt < bestT then bestT, what, ref = tt, "thing", th end
					end
				end
			end
		end
	end
	-- people
	for _, e in ipairs(SC.people()) do
		if e.V ~= V then
			local c = chestOf(e)
			local t = VecDot(VecSub(c, from), dir)
			if t > 0.4 and t < bestT then
				local q = VecAdd(from, VecScale(dir, t))
				local dx, dz = q[1] - c[1], q[3] - c[3]
				if dx * dx + dz * dz < SQ_CFG.hitPerson * SQ_CFG.hitPerson and math.abs(q[2] - c[2]) < (e.low and 0.3 or 0.8) then
					bestT, what, ref = t, e.kind, e
				end
			end
		end
	end
	return VecAdd(from, VecScale(dir, bestT)), what, ref
end

local function jitter(dir, sigma)
	-- a small random turn of dir (two uniform dice a side: roughly bell-shaped)
	local up = math.abs(dir[2]) > 0.9 and Vec(1, 0, 0) or Vec(0, 1, 0)
	local r = VecNormalize(VecCross(dir, up))
	local u = VecCross(r, dir)
	local a = (SqRand() + SqRand() - 1) * sigma * 1.7
	local b = (SqRand() + SqRand() - 1) * sigma * 1.7
	return VecNormalize(VecAdd(dir, VecAdd(VecScale(r, a), VecScale(u, b))))
end

-- V fires g (their weapon, or the sidearm) at the point aim
function SqCombat.fire(V, g, aim, T)
	local w = weaponOf(g)
	local t0 = now()
	local from, dir = SC.muzzle(V, aim)
	local sigma = w.spread * (1.7 - (V.p.aim or 0.5)) * (V.p.marksman and 0.45 or 1)
	if (V.w.speedNow or 0) > 0.5 then sigma = sigma * 1.8 end
	if V.hp < SQ_CFG.bleedBelow then sigma = sigma * 1.5 end
	g.mag = g.mag - 1
	V.shotN = (V.shotN or 0) + 1
	V.firedT = t0
	V.gunNow = g
	SC.shotN = SC.shotN + 1
	if w.rocket then
		g.rounds = (g.rounds or 1) - 1
		local d = jitter(dir, sigma)
		-- (nobody is to blame for it among the players: the Villagers mod guesses a shooter from who aims there)
		local n = GetInt("villagers.cause.last") + 1
		local b = "villagers.cause." .. (n % 16) .. "."
		SetFloat(b .. "x", aim[1]); SetFloat(b .. "y", aim[2]); SetFloat(b .. "z", aim[3]); SetFloat(b .. "r", 8)
		SetFloat(b .. "until", t0 + 4); SetBool(b .. "handled", false)
		SetInt("villagers.cause.last", n)
		pcall(Shoot, from, d, "rocket", 1, 80)
		V.shotTo = VecCopy(aim)
		V.shotKind = "rocket"
		return
	end
	local dmgT = w.dmgThing * (V.p.marksman and 2.4 or 1)
	local dmgP = w.dmgPerson * (V.p.marksman and 1.6 or 1) * (SQ_TEST and SQ_TEST.personDamage or 1)
	local last = nil
	for i = 1, (w.pellets or 1) do
		local d = jitter(dir, sigma + (w.pelletSpread or 0))
		local point, what, ref = SC.trace(V, from, d, w.range * 1.3)
		last = point
		if what == "thing" then
			hurtThing(V, ref, point, dmgT, w, from)
			if V.fight then V.fight.hitT = t0; V.fight.hits = (V.fight.hits or 0) + 1 end
		elseif what == "player" then
			ApplyPlayerDamage(ref.player, dmgP / 100, V.name)
			if not (T and T.kind == "player" and T.player == ref.player) then SqBrain.friendlyFire(V, ref.name) end
		elseif what == "civ" then
			hurtCiv(V, ref.civ, dmgP, from)
			if not (T and T.kind == "civ" and T.id == ref.civ.id) then SqBrain.friendlyFire(V, ref.name) end
		elseif what == "soldier" then
			SqBrain.hurt(ref.V, dmgP, V.name, from, point)
			if ref.V.team == V.team then SqBrain.friendlyFire(V, ref.name) end
		end
		V.shotHit = what
	end
	V.shotTo = last
	V.shotKind = w.pellets and "shot" or "bullet"
	-- the village hears the firing (the Villagers mod only hears players' guns by itself)
	if t0 > (SC.newsT or 0) and (GetBool("villagers.present") and GetString("villagers.list") ~= "") then
		SC.newsT = t0 + 15
		local n = GetInt("villagers.news.last") + 1
		local b = "villagers.news." .. (n % 16) .. "."
		SetString(b .. "text", "gunfire - the soldiers are shooting at something"); SetString(b .. "sense", "heard")
		SetFloat(b .. "x", from[1]); SetFloat(b .. "y", from[2]); SetFloat(b .. "z", from[3])
		SetFloat(b .. "range", 80); SetInt(b .. "importance", 3)
		SetInt("villagers.news.last", n)
	end
end

-- may the launcher be used on this? something big and dangerous, far enough, nobody of ours near where it lands
local function rocketOk(V, T, aim)
	if T.kind ~= "thing" then return false end
	local K = SqApi.kinds[T.k] or {}
	if (K.danger or 0) < SQ_CFG.rocketDanger then return false end
	if VecLength(VecSub(aim, V.w.pos)) < SQ_CFG.rocketMinDist then return false end
	for _, e in ipairs(SC.people()) do
		if VecLength(VecSub(e.pos, aim)) < SQ_CFG.rocketSafe then return false end
	end
	return true
end

-- ---------------------------------------------------------------- each step (server.update)
function SqCombat.update(V, dt)
	local t0 = now()
	if t0 >= (V.scanT or 0) then
		V.scanT = t0 + SQ_CFG.scanEvery * (0.85 + 0.3 * SqRand())
		SqCombat.scan(V)
	end
	local f = V.fight
	V.aimAt = nil
	if not f then V.gunNow = nil; return end
	local tp = f.aim or f.lastPos
	if tp then
		local d = VecSub(tp, V.w.pos); d[2] = 0
		if VecLength(d) > 0.05 then V.faceTo = VecNormalize(d) end
		if f.aim then V.aimAt = f.aim end
	end
	if not f.aim or t0 < f.readyT then return end
	-- which weapon: the launcher when it may be used, else the sidearm
	local g = V.gun
	local w = weaponOf(g)
	if w.rocket and ((g.rounds or 0) <= 0 or not rocketOk(V, f.T, f.aim)) and V.sidearm then g = V.sidearm; w = weaponOf(g) end
	if VecLength(VecSub(f.aim, V.w.pos)) > w.range then return end
	if t0 < g.reloadUntil then return end
	if g.mag <= 0 then
		if w.rocket and (g.rounds or 0) <= 0 then return end
		g.reloadUntil = t0 + w.reload
		g.mag = w.mag
		g.burst = 0
		V.reloadN = (V.reloadN or 0) + 1
		SqCombat.bark(V, w.rocket and "Loading a rocket!" or "Reloading!")
		return
	end
	if t0 < g.nextShot then return end
	if V.blockedBy then
		g.nextShot = t0 + 0.25
		if t0 > (V.blockBarkT or 0) then
			V.blockBarkT = t0 + 8
			SqCombat.bark(V, V.blockedBy .. ", get down! You're in my line of fire!")
		end
		return
	end
	if w.rocket then SqCombat.bark(V, "Clear behind! Rocket out!", true) end
	SqCombat.fire(V, g, f.aim, f.T)
	if g.burst <= 0 then g.burst = math.floor(rnd(w.burst[1], w.burst[2] + 0.99)) end
	g.burst = g.burst - 1
	g.nextShot = t0 + (g.burst > 0 and w.every * (0.9 + 0.2 * SqRand()) or rnd(w.pause[1], w.pause[2]))
	-- (the marksman: one aimed round at a time)
	if V.p.marksman and not w.pellets and g == V.gun then g.burst = 0; g.nextShot = t0 + rnd(1.1, 1.8) end
end

-- a new goal for the legs only when it really is one (seen in game, the skirmish: the breacher and the grenadier,
-- who have to close in, stood "planning" for a whole fight - a fresh goTo every 0.8 s started the path search again)
local function fightGo(V, goal, arrive)
	local w = V.w
	local busy = w.state == "walking" or w.state == "planning"
	if busy and V.fightGoal and VecLength(VecSub(goal, V.fightGoal)) < 2.5 then return end
	V.fightGoal = VecCopy(goal)
	SqNav.goTo(w, goal, {speed = SqLife.speedOf(V, true), arrive = arrive})
end

-- where V should be while fighting (SqLife calls it when no order pins them): keep the weapon's distance, go for a
-- line of sight, fall back when badly hurt with the thing close. Returns true while it steers the walker.
function SqCombat.moveStep(V, dt)
	local f = V.fight
	if not f or SqCombat.holding(V) then return false end
	local t0 = now()
	local tp = f.aim or f.lastPos
	if not tp then return false end
	local g = V.gunNow or V.gun
	local w = weaponOf(g)
	local flat = VecSub(tp, V.w.pos); flat[2] = 0
	local d = VecLength(flat)
	local dir = d > 0.05 and VecScale(flat, 1 / d) or VecCopy(V.w.fwd)
	-- badly hurt with it close: back to the others (their own nerve says how soon)
	if (f.T.kind == "thing" and d < SQ_CFG.fallBackNear or f.T.kind == "soldier") and V.hp < SQ_CFG.fallBackHp * (1.6 - (V.p.nerve or 0.6)) and t0 > (V.fellBackT or 0) then
		V.fellBackT = t0 + 20
		SqLife.setOverride(V, {kind = "flee", from = VecCopy(tp), dist = 20, untilT = t0 + 9, fallBack = true})
		SqCombat.bark(V, "I'm hit! Falling back!", true)
		SqBrain.happen(V, "You are badly hurt and under fire: you fall back toward the others.", false)
		return true
	end
	if t0 < (V.fightMoveT or 0) then return true end
	V.fightMoveT = t0 + 0.8
	local lo, hi = w.ideal[1], w.ideal[2]
	if d < lo * 0.8 and f.T.kind == "thing" then
		-- too close: back off, still facing it
		fightGo(V, VecAdd(V.w.pos, VecScale(dir, -(lo - d + 3))), 1.0)
		V.mode = "fight"
	elseif (not f.aim or d > hi) and (V.roe == "free" or V.engage) then
		-- no shot from here, or too far: closer (to the middle of the band), round whatever is in the way
		local goal = VecAdd(tp, VecScale(dir, -math.min(d, (lo + hi) / 2)))
		if not f.aim then goal = VecAdd(tp, VecScale(dir, -lo)) end
		fightGo(V, goal, 1.2)
		V.mode = "fight"
	elseif V.blockedBy then
		-- a friend in the line: a few steps to the side
		local side = Vec(-dir[3], 0, dir[1])
		if (V.k % 2) == 0 then side = VecScale(side, -1) end
		fightGo(V, VecAdd(V.w.pos, VecScale(side, 2.5)), 0.5)
		V.mode = "fight"
	else
		if V.w.state == "walking" or V.w.state == "planning" then SqNav.stop(V.w) end
		V.fightGoal = nil
		V.posture = "stand"
		V.mode = "fight"
	end
	return true
end

-- ---------------------------------------------------------------- once per tick
function SqCombat.tick(dt)
	local t0 = now()
	if t0 >= (SC.sphereT or 0) then
		SC.sphereT = t0 + 0.15
		readSpheres()
	end
	if t0 >= (SC.cleanT or 0) then
		SC.cleanT = t0 + 5
		for id, k in pairs(SC.known) do if t0 - k.t > 60 then SC.known[id] = nil end end
		for n, o in pairs(SC.offenders) do if t0 - o.t > SQ_CFG.offenderFor then SC.offenders[n] = nil end end
	end
end

function SqCombat.inContact() return now() - SC.contactT < 6 end

-- a fallen soldier's weapon lies where they fell, as an item of the Inventory mod when it runs and some pack declares
-- that weapon (the guns pack does: a body tagged invitem=<id> ammo=<rounds> is adopted and gets the tool's own model)
-- a soldier died: they fall in their clothes; the weapon leaves their hands at once (with the rounds left in it), and
-- a player who interacts with the body strips it - every piece of kit then lies round it (the user, 2026-12-01:
-- "the dead soldiers should just drop with their clothes on, and then when you interact with their dead body, it
-- should say strip and then it should strip them so then the player can pick up the" clothes). All of it as the
-- Inventory's world items (bodies tagged invitem=<id>; a piece of clothing as its own model from its pack's folder).
-- Nothing without the Inventory.
local function dropSpots(V, at)
	-- a fan on the far side from the nearest player (a body appearing inside a player throws them), 0.7 to 1.1 m out
	local c = at or V.w.pos
	local away, best = Vec(1, 0, 0), 4
	for _, p in ipairs(GetAllPlayers()) do
		local d = VecSub(c, GetPlayerTransform(p).pos)
		d[2] = 0
		local l = VecLength(d)
		if l < best then best = l; away = l > 0.05 and VecScale(d, 1 / l) or away end
	end
	local side = Vec(-away[3], 0, away[1])
	local n = 0
	return function()
		n = n + 1
		local k = math.floor(n / 2) * ((n % 2 == 0) and 1 or -1)
		return Transform(VecAdd(c, VecAdd(VecAdd(VecScale(away, 0.7 + 0.1 * math.abs(k)), VecScale(side, k * 0.35)), Vec(0, 0.5 + 0.08 * n, 0))))
	end
end

function SqCombat.drop(V)
	if not GetBool("inventory.present") or V.dropped then return end
	V.dropped = true
	-- (every weapon they carry - the grenadier's launcher and sidearm; the user: "soldiers drop any other equipments
	--  (guns, tools etc) right away when they die")
	local spot = dropSpots(V)
	for _, g in ipairs({V.gun, V.sidearm}) do
		local w = weaponOf(g)
		local tool = w.tool
		if HasKey("inventory.tools." .. tool) or #(ListKeys("inventory.tools." .. tool) or {}) > 0 then
			local left = math.max(0, w.rocket and (g.rounds or 0) or g.mag)
			pcall(Spawn, string.format("<body tags='invitem=%s ammo=%d' dynamic='true'><voxbox size='2 2 8' material='metal'/></body>", tool, left), spot())
		end
	end
end

-- what a body still wears (nothing once stripped, or without the Inventory and a clothing pack)
function SqCombat.kit(V)
	if V.stripped then return {} end
	return SqWear(V.id, false)
end

-- stripped by a player: at = where the body lies on that player's machine (a ragdoll is each machine's own)
function SqCombat.strip(V, at)
	if V.alive or V.stripped or not GetBool("inventory.present") then return false end
	local kit = SqCombat.kit(V)
	V.stripped = true
	local spot = dropSpots(V, at)
	for _, id in ipairs(kit) do
		local k = "inventory.clothing." .. id                 -- (.drop: the model lying in the world, .mod: whose folder)
		if GetString(k .. ".drop") == "" then k = "inventory.items." .. id end
		local file, mod = GetString(k .. ".drop"), GetString(k .. ".mod")
		local root = mod ~= "" and GetString("mods.available." .. mod .. ".path") or ""
		local xml
		if file ~= "" and string.sub(file, 1, 4) == "RAW:" then
			xml = string.format("<body tags='invitem=%s' dynamic='true'><vox file='%s'/></body>", id, file)
		elseif file ~= "" and root ~= "" then
			xml = string.format("<body tags='invitem=%s' dynamic='true'><vox file='RAW:%s/%s'/></body>", id, root, (string.gsub(file, "^MOD/", "")))
		else
			xml = string.format("<body tags='invitem=%s' dynamic='true'><voxbox size='3 2 3' material='plastic' color='0.3 0.36 0.2'/></body>", id)
		end
		pcall(Spawn, xml, spot())
	end
	return true
end
