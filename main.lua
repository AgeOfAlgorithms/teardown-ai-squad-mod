#version 2
-- AI Squad: a squad of AI soldiers on any map (squad/PROJECT.md). Thin: includes and callbacks. A sibling of the AI
-- Villagers mod, forked from its modules (walking, senses, memory, the agents) with a soldier's life on top.
-- Host: places (sq_places), walking (sq_nav), duty (sq_life), fighting (sq_combat), senses (sq_perceive -> sq_sense),
-- minds and the LLM (sq_brain), memories (sq_memory), other mods (sq_api). Every machine: the soldiers drawn as the
-- game's own characters with their weapons (sq_view).

#include "sq_config.lua"
#include "sq_people.lua"
#include "sq_places.lua"
#include "sq_nav.lua"
#include "sq_sense.lua"
#include "sq_memory.lua"
#include "sq_life.lua"
#include "sq_perceive.lua"
#include "sq_combat.lua"
#include "sq_brain.lua"
#include "sq_view.lua"
#include "sq_api.lua"
-- (test builds add their modules here)

SQ = {all = {}, started = false, seq = 0, pubT = 0}
SQ_LAYER = 32                         -- villagers' client models and anchors: players and our rays ignore it
SQ_HITLAYER = 64                      -- villagers' hitboxes: bullets hit them, players walk through, our rays ignore them
SQ_RAYMASK = 255 - 32 - 64            -- every ray of ours
SQ_CAST_VERSION = 2                   -- (raised when the cast's names change: saved memories are wiped)

-- ---------------------------------------------------------------- the villagers
local function spawnAnchor(V)
	if V.anchor and IsHandleValid(V.anchor) then Delete(V.anchor) end
	local ok, ents = pcall(Spawn, "<body dynamic='true' tags='sqanchor'><vox file='MOD/vox/anchor.vox' tags='invisible unbreakable sqanchor'/></body>",
		Transform(VecAdd(V.w.pos, Vec(0, 1.9, 0))))
	V.anchor = nil
	if not ok or type(ents) ~= "table" then return end
	for _, h in ipairs(ents) do
		if GetEntityType(h) == "body" then
			V.anchor = h
			for _, s in ipairs(GetBodyShapes(h) or {}) do SetShapeCollisionFilter(s, SQ_LAYER, 0) end
		end
	end
end

-- (the user, 2026-11-14: "they should have hit boxes and HP") an invisible static box per villager that bullets hit
-- (projectilehit names its shape), moved with them every step; players walk through it (their CollisionMask leaves
-- layer 64 out), our rays ignore it. Lying: laid flat. Dead: removed (the clients' ragdoll lies there).
local function spawnHitbox(V)
	if V.hit and IsHandleValid(V.hit) then Delete(V.hit) end
	local ok, ents = pcall(Spawn, "<body tags='sqhit'><voxbox size='5 18 4' material='plastic' tags='invisible unbreakable sqhit nohole'/></body>",
		Transform(V.w.pos), true)
	V.hit, V.hitShape = nil, nil
	if not ok or type(ents) ~= "table" then return end
	for _, h in ipairs(ents) do
		if GetEntityType(h) == "body" then V.hit = h end
		if GetEntityType(h) == "shape" then V.hitShape = h; SetShapeCollisionFilter(h, SQ_HITLAYER, 255) end
	end
	SQ.byShape = SQ.byShape or {}
	if V.hitShape then SQ.byShape[V.hitShape] = V end
end

local function placeHitbox(V)
	if not V.alive then
		if V.hit and IsHandleValid(V.hit) then Delete(V.hit) end
		V.hit = nil
		return
	end
	if not (V.hit and IsHandleValid(V.hit)) then spawnHitbox(V) end
	if not V.hit then return end
	local f = V.w.fwd
	local yaw = QuatLookAt(Vec(0, 0, 0), Vec(f[1], 0, f[3]))
	if V.posture == "lie" and V.lie then
		local h = V.lie.head
		-- (the box's long side is local y: turned to lie along the head direction)
		local rot = QuatRotateQuat(QuatLookAt(Vec(0, 0, 0), Vec(h[1], 0, h[3])), QuatEuler(-90, 0, 0))
		SetBodyTransform(V.hit, Transform(VecAdd(VecSub(V.lie.pos, VecScale(h, 0.9)), Vec(0, 0.05, 0)), rot))
	elseif V.posture == "sit" and V.sitPos then
		SetBodyTransform(V.hit, Transform(VecSub(V.sitPos, Vec(0, 0.5, 0)), yaw))
	else
		SetBodyTransform(V.hit, Transform(VecAdd(V.w.pos, Vec(0, 0.02, 0)), yaw))
	end
	-- (the voxbox's corner is the body's origin: centre it on the villager)
	if V.hitShape and IsHandleValid(V.hitShape) then SetShapeLocalTransform(V.hitShape, Transform(Vec(-0.25, 0, -0.2))) end
end

local function anchorOk(V)
	if not (V.anchor and IsHandleValid(V.anchor)) then return false end
	local shapes = GetBodyShapes(V.anchor) or {}
	return #shapes > 0 and IsHandleValid(shapes[1]) and (GetShapeVoxelCount(shapes[1]) or 0) > 0
end

local function startPos(V)
	local plan = SqLife.want(V, SqLife.hour())
	local pl = plan.place or SqPlaces.home(V.p)
	local spot = pl and SqPlaces.claim(pl, V.id)
	SqPlaces.release(V.id)
	local p = spot and spot.pos or (pl and (pl.inside or pl.pos)) or SqPlaces.center or SqPlaces.spawn
	-- spread them a little so nobody starts inside another
	return VecAdd(p, Vec((V.k % 3 - 1) * 0.6, 0.05, (math.floor(V.k / 3) % 3 - 1) * 0.6))
end

-- in this village? the host's pick in the options (savegame.mod.vill.<id> = "on" / "off"), else SQ_CFG.defaultVillagers
function SqPicked(id)
	if SQ_TEST and SQ_TEST.everyone then return true end
	local v = GetString("savegame.mod.sol." .. id)
	if v == "on" then return true elseif v == "off" then return false end
	return (SQ_CFG.defaultVillagers or {})[id] == true
end

-- the map's name: game.mod.title (seen in game: "Frustrum"), else the mod list's, else the level's folder tidied up
function SqMapName()
	local n = GetString("game.mod.title")
	local id = GetString("game.levelid")
	if n == "" and id ~= "" then n = GetString("mods.available." .. id .. ".name") end
	if n == "" then
		n = (id ~= "" and id or (GetString("game.levelpath"):match("mods/([^/]+)/") or "")):gsub("^builtin%-", ""):gsub("^local%-", ""):gsub("[_%-]+", " ")
		n = n:gsub("(%a)(%w*)", function(a, b) return a:upper() .. b end)
	end
	n = n:gsub("%s*%b()", ""):gsub("^%s+", ""):gsub("%s+$", "")
	return n ~= "" and n or "this place"
end

local function makeVillagers()
	SQ.all = {}
	if SqSetPlace and not SQ_PLACE_NAME then
		SqSetPlace(SqMapName())
		-- the map's own blurb (game.mod.description, e.g. "Tiny village of Frustrum along ..."): its first sentence
		local d = GetString("game.mod.description"):gsub("%s+", " ")
		d = d:match("^(.-[%.!?])%s") or d
		SQ_PLACE_ABOUT = #d > 0 and d:sub(1, 200) or nil
	end
	for k, p in ipairs(SQ_PEOPLE or {}) do
	if SqPicked(p.id) then                                    -- (the options' pick, else the default four)
		local V = {k = k, id = p.id, p = p, name = p.name, agent = "sq_" .. p.id, hp = 100, alive = true, notes = {},
			posture = "stand", mode = "at"}
		SqLife.newDay(V)
		V.dayDone = SqLife.day()
		V.w = SqNav.newWalker(Vec(0, 0, 0), {id = p.id, radius = 0.3, speed = SQ_CFG.walkSpeed})
		SqNav.warp(V.w, startPos(V))
		SqCombat.arm(V)
		spawnAnchor(V)
		SqBrain.goalsInit(V, SQ.levelKey or "map")
		SQ.all[#SQ.all + 1] = V
	end
	end
	SqBrain.init(SQ.all)
end

-- ---------------------------------------------------------------- harm: bullets through them, blasts near them
local function segDist(a0, a1, b0, b1)                -- closest distance between two segments (sampled; cheap enough)
	local best = math.huge
	for i = 0, 6 do
		local p = VecLerp(a0, a1, i / 6)
		local d = VecSub(b1, b0)
		local L2 = VecDot(d, d)
		local t = L2 > 0 and math.max(0, math.min(1, VecDot(VecSub(p, b0), d) / L2)) or 0
		local q = VecAdd(b0, VecScale(d, t))
		local dd = VecLength(VecSub(p, q))
		if dd < best then best = dd end
	end
	return best
end

local function shooterOf(point, dir)
	local best, bd = nil, 3
	for _, p in ipairs(GetAllPlayers()) do
		local e = GetPlayerEyeTransform(p).pos
		local to = VecSub(e, point)
		local along = -VecDot(to, dir)
		if along < 0 then
			local off = VecLength(VecAdd(to, VecScale(dir, along)))
			if off < bd then best, bd = p, off end
		end
	end
	return best
end

local MELEE = {sledge = 34, plank = 12, crowbar = 26, knife = 30, axe = 40, machete = 40, bat = 26, hammer = 26}

local function harm()
	-- (another mod's villagers.cause: a device's blast / shot - nobody to blame - and whether it hurt them itself)
	if SqApi and SqApi.causeTick then SqApi.causeTick() end
	local causeAt = SqApi and SqApi.causeAt or function() return false, false, nil end
	local n = GetEventCount("projectilehit")
	for i = 1, n do
		local shape, point, dir = GetEvent("projectilehit", i)
		if point and dir then
			local d = VecNormalize(dir)
			local from = VecSub(point, VecScale(d, 120))
			local V = SQ.byShape and shape and SQ.byShape[shape]
			local p = shooterOf(point, d)
			local by = p and GetPlayerName(p) or "Someone"
			local at = p and GetPlayerTransform(p).pos or from
			local device, handled, cpos = causeAt(point)
			if device then by, at = nil, cpos end
			if handled then
				-- (the mod that fired it hurt the villagers itself)
			elseif V and V.alive then
				local head = V.posture ~= "lie" and point[2] > (V.posture == "sit" and V.sitPos and V.sitPos[2] + 0.55 or V.w.pos[2] + 1.45)
				SqBrain.hurt(V, SQ_CFG.bulletDamage * (head and 2 or 1), by, at, point)
			else
				-- (a bullet that did not stop in a hitbox but went past a villager: the old line test)
				for _, O in ipairs(SQ.all) do
					if O.alive then
						local feet = O.posture == "lie" and O.lie and O.lie.pos or O.w.pos
						local top = O.posture == "lie" and VecAdd(feet, Vec(0, 0.4, 0)) or VecAdd(feet, Vec(0, 1.75, 0))
						if segDist(VecAdd(feet, Vec(0, 0.2, 0)), top, from, point) < 0.25 then
							SqBrain.hurt(O, SQ_CFG.bulletDamage, by, at, VecLerp(feet, top, 0.6))
						end
					end
				end
			end
		end
	end
	n = GetEventCount("explosion")
	for i = 1, n do
		local point, strength = GetEvent("explosion", i)
		local handled = false
		if point then handled = select(2, causeAt(point)) end
		if point and not handled then
			local r = 3 + 3 * (strength or 1)
			for _, V in ipairs(SQ.all) do
				if V.alive then
					local dd = VecLength(VecSub(VecAdd(V.w.pos, Vec(0, 1, 0)), point))
					if dd < r then SqBrain.hurt(V, 120 * (1 - dd / r), nil, point, VecAdd(V.w.pos, Vec(0, 1.1, 0))) end
				end
			end
		end
	end
	-- melee: a swing (usetool) with a striking tool, a villager in front within reach and in sight. The Inventory
	-- mod's melee weapons (its swing hits players only; on our hitboxes it only sounds - seen in game 2026-11-15, a
	-- sword) by their published inventory.weapons.<id>.power (share of full health) / .delay (wind-up) / .reach /
	-- .cooldown: the blow lands after the wind-up. Also its exact hits when it publishes them (inventory.melee.hit.*).
	local now = GetTime()
	SQ.swings = SQ.swings or {}
	for _, p in ipairs(GetAllPlayers()) do
		local tool = GetPlayerTool(p) or ""
		local wk = "inventory.weapons." .. tool .. "."
		local power = GetFloat(wk .. "power")
		local dmg, reach, delay, cool = MELEE[tool], 2.4, 0.05, 0.6
		if power > 0 then
			dmg = power * 100
			reach = math.max(1.6, GetFloat(wk .. "reach") + 0.4)
			delay = GetFloat(wk .. "delay")
			cool = math.max(0.3, GetFloat(wk .. "cooldown") + delay)
		end
		-- (the press, from InputDown's edge as Mochi's laser reads it on the server; InputPressed too)
		SQ.downs = SQ.downs or {}
		local down = InputDown("usetool", p)
		local pressed = (down and not SQ.downs[p]) or InputPressed("usetool", p)
		SQ.downs[p] = down
		if dmg and pressed and GetPlayerHealth(p) > 0 and now > (SQ.swings[p] and SQ.swings[p].nextT or 0) then
			local kb = GetFloat(wk .. "knockback")
			SQ.swings[p] = {t = now + delay, dmg = dmg, reach = reach, nextT = now + cool, pending = true, inv = power > 0,
				knock = kb > 0 and kb or (tool == "sledge" and 6 or nil)}
		end
		local sw = SQ.swings[p]
		if sw and sw.pending and now >= sw.t and not (sw.inv and GetBool("inventory.melee.hits")) then
			sw.pending = false
			local e = GetPlayerEyeTransform(p)
			local fwd = QuatRotateVec(e.rot, Vec(0, 0, -1))
			-- (the sight check starts in front of the face and ignores the player's own tool: from the eye the ray hit
			--  the sledge / sword itself, and no swing ever counted)
			local from = VecAdd(e.pos, VecScale(fwd, 0.35))
			local tb = GetToolBody and GetToolBody(p) or 0
			local best, bd = nil, sw.reach
			for _, V in ipairs(SQ.all) do
				if V.alive then
					local c = VecAdd(V.posture == "lie" and V.lie and V.lie.pos or V.w.pos, Vec(0, V.posture == "lie" and 0.3 or 1.1, 0))
					local to = VecSub(c, e.pos)
					local dd = VecLength(to)
					if dd < bd and VecDot(VecScale(to, 1 / math.max(dd, 0.01)), fwd) > 0.45
						and (dd < 1.0 or SqPerceive.clear(from, c, tb ~= 0 and tb or nil)) then best, bd = V, dd end
				end
			end
			SQ.swingN = (SQ.swingN or 0) + 1                                   -- (counts for the TEST overlay)
			if best then
				SQ.blowN = (SQ.blowN or 0) + 1
				SqBrain.knockNext = sw.knock
				SqBrain.hurt(best, sw.dmg, GetPlayerName(p), GetPlayerTransform(p).pos, VecAdd(best.w.pos, Vec(0, 1.2, 0)))
			end
		end
	end
	-- exact melee hits from the Inventory mod (built 2026-11-15, commit f6d8fd77): inventory.melee.hit.last + .<n % 16>.shape
	-- / .x .y .z / .attacker / .power / .knockback / .dir.* / .swing. One swing lands as several events (4-12 on one
	-- box in its test): the damage once per (swing, villager)
	local last = GetInt("inventory.melee.hit.last")
	SQ.meleeSeen = SQ.meleeSeen or last
	SQ.swingHit = SQ.swingHit or {}
	while SQ.meleeSeen < last do
		SQ.meleeSeen = SQ.meleeSeen + 1
		local k = "inventory.melee.hit." .. (SQ.meleeSeen % 16) .. "."
		local V = SQ.byShape and SQ.byShape[GetInt(k .. "shape")]
		local key = GetInt(k .. "swing") .. ":" .. tostring(V and V.id)
		if V and V.alive and not SQ.swingHit[key] then
			SQ.swingHit[key] = now
			local a = GetInt(k .. "attacker")
			local pt = Vec(GetFloat(k .. "x"), GetFloat(k .. "y"), GetFloat(k .. "z"))
			local dir = Vec(GetFloat(k .. "dir.x"), 0, GetFloat(k .. "dir.z"))
			local valid = a > 0 and IsPlayerValid(a)
			local from = valid and GetPlayerTransform(a).pos or (VecLength(dir) > 0.01 and VecSub(V.w.pos, dir) or nil)
			local kb = GetFloat(k .. "knockback")
			SqBrain.knockNext = kb > 0 and kb or nil
			SqBrain.hurt(V, math.max(5, GetFloat(k .. "power") * 100), valid and GetPlayerName(a) or "Someone", from, pt)
		end
	end
	for key, t in pairs(SQ.swingHit) do if now - t > 5 then SQ.swingHit[key] = nil end end
	-- (the user, 2026-11-15: "villagers should be knocked back (ragdoll) and damaged by cars crashing into them") a vehicle
	-- moving at carHitSpeed or more whose body's bounds hold a villager, heading their way: damage by speed and mass, the
	-- driver named; thrown along the car's way and limp (a ragdoll) for ragdollFor s
	local okv, vehs = pcall(FindVehicles, "", true)
	for _, veh in ipairs(okv and vehs or {}) do
		local body = GetVehicleBody(veh)
		if body and body ~= 0 and IsHandleValid(body) then
			local vel = GetBodyVelocity(body)
			local speed = VecLength(vel)
			if speed >= SQ_CFG.carHitSpeed then
				local lo, hi = GetBodyBounds(body)
				local mid = VecLerp(lo, hi, 0.5)
				for _, V in ipairs(SQ.all) do
					if V.alive and not V.carried and now > (V.carHitT or 0) then
						local feet = V.posture == "lie" and V.lie and V.lie.pos or V.w.pos
						local c = VecAdd(feet, Vec(0, V.posture == "lie" and 0.2 or 0.9, 0))
						local inside = c[1] > lo[1] - 0.3 and c[1] < hi[1] + 0.3 and c[3] > lo[3] - 0.3 and c[3] < hi[3] + 0.3
							and c[2] > lo[2] - 0.2 and c[2] < hi[2] + 0.4
						if inside and VecDot(vel, VecSub(c, mid)) > 0 then
							V.carHitT = now + 1.0
							local mass = GetBodyMass(body) or 1500
							local dmg = (speed - SQ_CFG.carHitSpeed + 1) * SQ_CFG.carDamage * math.max(0.5, math.min(2, mass / 1500))
							local by = "a vehicle"
							for _, p in ipairs(GetAllPlayers()) do if GetPlayerVehicle(p) == veh then by = GetPlayerName(p) end end
							SqBrain.hurt(V, dmg, by, mid, c)
							if V.alive then
								-- thrown along the car's way (and off it), limp for a while
								local flat = Vec(vel[1], 0, vel[3])
								local away = VecSub(c, mid); away[2] = 0
								if VecLength(away) > 0.01 then flat = VecAdd(flat, VecScale(VecNormalize(away), speed * 0.3)) end
								V.knock = {vel = VecScale(flat, 0.8), untilT = now + 0.6}
								V.ragUntil = now + SQ_CFG.ragdollFor
								V.ragN = (V.ragN or 0) + 1
								V.ragVel = VecAdd(VecScale(vel, 0.9), Vec(0, 2 + speed * 0.15, 0))
								if V.conv then SqBrain.endConv(V.conv) end
								SqNav.stop(V.w)
							end
						end
					end
				end
			end
		end
	end
	-- (the user, 2026-11-15: "flaming them should damage them") the blowtorch (the game's engine tool: no event of its
	-- own, and the hitboxes don't burn): a player firing it (use held, fuel left) at a villager within its flame's reach,
	-- in front of the nozzle and in sight, burns them - 2 health every 0.25 s
	if now > (SQ.torchT or 0) then
		SQ.torchT = now + 0.25
		for _, p in ipairs(GetAllPlayers()) do
			-- (the game's blowtorch while use is held with fuel left, or the McPuppet Tools Pack's own torch,
			--  "mctools_torch", which says mctools.torch.<p> while it burns)
			local tool = GetPlayerTool(p)
			local burning = GetBool("mctools.torch." .. p)
				or (tool == "blowtorch" and InputDown("usetool", p) and (GetToolAmmo("blowtorch", p) or 1) > 0)
			if burning and GetPlayerHealth(p) > 0 then
				local e = GetPlayerEyeTransform(p)
				local fwd = QuatRotateVec(e.rot, Vec(0, 0, -1))
				local best, bd = nil, SQ_CFG.torchReach
				for _, V in ipairs(SQ.all) do
					if V.alive then
						local base = V.posture == "lie" and V.lie and V.lie.pos or V.w.pos
						local c = VecAdd(base, Vec(0, V.posture == "lie" and 0.3 or 1.1, 0))
						local to = VecSub(c, e.pos)
						local d = VecLength(to)
						if d < bd and VecDot(VecScale(to, 1 / math.max(d, 0.01)), fwd) > 0.8
							and (d < 1.0 or SqPerceive.clear(VecAdd(e.pos, VecScale(fwd, 0.35)), c, GetToolBody and GetToolBody(p) or nil)) then
							best, bd = V, d
						end
					end
				end
				if best then
					SqBrain.hurt(best, SQ_CFG.torchDamage, GetPlayerName(p), e.pos, VecAdd(e.pos, VecScale(fwd, bd)))
				end
			end
		end
	end
	-- fire: standing in flames burns
	if GetTime() > (SQ.burnT or 0) then
		SQ.burnT = GetTime() + 0.5
		for _, V in ipairs(SQ.all) do
			if V.alive and SqLife.nearestFire(VecAdd(V.w.pos, Vec(0, 0.4, 0)), 0.9) then
				SqBrain.hurt(V, 4, "the fire", nil, VecAdd(V.w.pos, Vec(0, 0.6, 0)))
			end
		end
	end
	-- bleeding: a red stain under the badly hurt now and then (the world, so everyone sees it)
	if GetTime() > (SQ.bloodT or 0) then
		SQ.bloodT = GetTime() + 1.5
		for _, V in ipairs(SQ.all) do
			if V.alive and V.hp < SQ_CFG.bleedBelow then
				local at = V.posture == "lie" and V.lie and V.lie.pos or V.w.pos
				pcall(PaintRGBA, VecAdd(at, Vec((SqRand() - 0.5) * 0.4, 0.02, (SqRand() - 0.5) * 0.4)), 0.25, 0.35, 0.02, 0.02, 1, 0.6)
			end
		end
	end
end

-- ---------------------------------------------------------------- publishing (every machine draws them)
local function publish()
	local d = {}
	for i, V in ipairs(SQ.all) do
		local post = "stand"
		local sp = V.w.speedNow or 0
		if not V.alive then post = "dead"
		elseif V.ragUntil and GetTime() < V.ragUntil then post = "rag"
		elseif V.posture == "lie" then post = "lie"
		elseif V.posture == "sit" and V.mode == "at" then post = "sit"
		elseif V.spraying then post = "spray"
		elseif V.carried then post = "lie"
		elseif sp > 2.4 then post = "run"
		elseif sp > 0.25 then post = "walk" end
		local fx, fz = V.w.fwd[1], V.w.fwd[3]
		if V.faceTo and (post == "stand" or post == "spray" or post == "sit" or (V.fight and (post == "walk" or post == "run"))) then fx, fz = V.faceTo[1], V.faceTo[3] end
		local e = {k = i, id = V.id, char = V.p.character, x = V.w.pos[1], y = V.w.pos[2], z = V.w.pos[3], fx = fx, fz = fz,
			post = post, spd = sp, talk = (V.talkUntil or 0) > GetTime(), ext = V.carrying == "extinguisher",
			name = V.name, rank = V.p.short, hp = math.floor(V.hp + 0.5), hitN = V.hitN or 0, down = V.downed or nil,
			team = V.team, gun = (V.gunNow or V.gun or {}).id, shotN = V.shotN or 0, shotKind = V.shotKind, fight = V.fight and true or nil,
			stag = V.knock and true or nil, sleep = V.asleep or nil,
			blind = (SqApi and SqApi.blind and V.alive and SqApi.blind(V)) or nil}
		if post == "dead" then e.strip = V.stripped or nil; e.kit = (not V.stripped and #SqCombat.kit(V) > 0) or nil end
		if post == "rag" and V.ragVel then e.ragN, e.rvx, e.rvy, e.rvz = V.ragN, V.ragVel[1], V.ragVel[2], V.ragVel[3] end
		if V.lastHit then e.bx, e.by, e.bz = V.lastHit[1], V.lastHit[2], V.lastHit[3] end
		if V.aimAt and V.alive then e.gx, e.gy, e.gz = V.aimAt[1], V.aimAt[2], V.aimAt[3] end
		if V.shotTo then e.sx, e.sy, e.sz = V.shotTo[1], V.shotTo[2], V.shotTo[3] end
		if V.tending and V.tendAt then e.post = "kneel"; e.tx, e.ty, e.tz = V.tendAt[1], V.tendAt[2], V.tendAt[3] end
		if post == "lie" and V.lie then e.x, e.y, e.z, e.hx, e.hz = V.lie.pos[1], V.lie.pos[2], V.lie.pos[3], V.lie.head[1], V.lie.head[3] end
		if post == "sit" and V.sitPos then e.x, e.y, e.z = V.sitPos[1], V.sitPos[2], V.sitPos[3] end
		if post == "spray" and V.sprayAt then e.ax, e.ay, e.az = V.sprayAt[1], V.sprayAt[2], V.sprayAt[3] end
		if V.striking and GetTime() - V.striking < 0.35 then
			e.strike = true
			if V.strikeAt then e.kx, e.ky, e.kz = V.strikeAt[1], V.strikeAt[2], V.strikeAt[3] end
		end
		d[i] = e
	end
	SQ.seq = SQ.seq + 1
	shared.sq = {n = SQ.seq, t = GetTime(), d = d, frozen = SQ.frozen}
end

-- ---------------------------------------------------------------- server
-- the host's "Squad life" option (options.lua): how often soldiers decide and talk on their own
local PACE = {
	{think = 0, conv = 0},          -- Quiet: routine only, the AI answers when spoken to and in a fight
	{think = 2, conv = 0.5},        -- Calm
	{think = 4, conv = 1},          -- Lively (default)
	{think = 8, conv = 2},          -- Rowdy
}
local FIREPOWER = {0.6, 1, 1.6}

function server.init()
	local pace = GetInt("savegame.mod.pace")
	if pace < 1 or pace > 4 then pace = 3 end
	SQ_CFG.thinkPerMinute, SQ_CFG.convPerMinute = PACE[pace].think, PACE[pace].conv
	SQ_CFG.pace = pace
	local talk = GetInt("savegame.mod.talk")
	SQ_CFG.talkLength = (talk >= 1 and talk <= 4) and talk or 2
	local fp = GetInt("savegame.mod.firepower")
	SQ_CFG.firepower = FIREPOWER[(fp >= 1 and fp <= 3) and fp or 2]
	SQ_CFG.commandPlayers = GetString("savegame.mod.command") ~= "squad"
	if GetString("savegame.mod.barks") == "off" then SQ_CFG.barkEvery = 0 end
	SqSeed(GetInt("savegame.mod.sq.seed") + 1)
	SetInt("savegame.mod.sq.seed", GetInt("savegame.mod.sq.seed") + 1)
	SQ.t0 = GetTime()
	SqApi.init()
end

function server.tick(dt)
	if SQ_TEST and SQ_TEST.serverTick then SQ_TEST.serverTick(dt) end
	SqLife.tick(dt)
	if not SQ.started then
		local ps = GetAllPlayers()
		if #ps > 0 and GetTime() > 1.0 and not SQ.scanning then
			SQ.scanning = true
			SqPlaces.start(GetPlayerTransform(ps[1]).pos)
		end
		if SQ.scanning then
			SqPlaces.tick(dt)
			if SqPlaces.ready then
				SQ.started = true
				SqNav.init({center = SqPlaces.center, radius = SQ_CFG.placeRadius + 20})
				local lk = GetString("game.levelid")
				if lk == "" then lk = "map" end
				SQ.levelKey = lk
				if SqMemory and SqMemory.init then pcall(SqMemory.init, lk) end
				-- (the cast was renamed 2026-11-14 for voice to text: memories and aims saved under the old names go)
				if GetInt("savegame.mod.sq.cast") < SQ_CAST_VERSION then
					if SqMemory and SqMemory.wipe then pcall(SqMemory.wipe) end
					ClearKey("savegame.mod.sq." .. lk .. ".goals")
					SetInt("savegame.mod.sq.cast", SQ_CAST_VERSION)
				end
				makeVillagers()
			end
		end
		return
	end
	SqNav.tick(dt)
	SqPerceive.tick(dt)
	SqApi.tick(dt)
	SqCombat.tick(dt)
	harm()
	if GetTime() > (SQ.fireT or 0) then
		SQ.fireT = GetTime() + 0.5
		for _, V in ipairs(SQ.all) do
			local fp = SqLife.fireReflex(V)
			if fp then SqBrain.happen(V, "Flames right next to you! You jump back.", true) end
		end
	end
	-- no AI (Koetama not connected, or its budget ran out): everyone freezes where they are, nobody listens, the reason
	-- over their heads (sq_view); they carry on when it is back (the user, 2026-11-15)
	local prob = SqBrain.aiProblem()
	if prob ~= SQ.frozen then
		SQ.frozen = prob
		for _, V in ipairs(SQ.all) do
			if prob then SqNav.stop(V.w); V.fight = nil; V.aimAt = nil end
			if SqBrain.keys then pcall(SqBrain.keys, V) end
		end
	end
	if not SQ.frozen then SqBrain.tick(dt) end
	-- the players never bump into the villagers' models (layer 32)
	if GetTime() > (SQ.maskT or 0) then
		SQ.maskT = GetTime() + 0.25
		for _, p in ipairs(GetAllPlayers()) do SetPlayerParam("CollisionMask", SQ_RAYMASK, p) end
	end
	if GetTime() > SQ.pubT then
		SQ.pubT = GetTime() + 1 / 15
		publish()
	end
	if SqMemory and SqMemory.save and GetTime() > (SQ.saveT or 0) then
		SQ.saveT = GetTime() + 20
		for _, V in ipairs(SQ.all) do pcall(SqMemory.save, V.id) end
	end
end

function server.update(dt)
	if not SQ.started then return end
	for _, V in ipairs(SQ.all) do
		local k = V.knock
		if k and V.alive then
			if GetTime() > k.untilT or V.downed then
				V.knock = nil
				V.planKey = nil                                             -- (back on their feet: walk on)
				if V.override and V.override.phase then V.override.phase = nil end
			else
				local step = VecScale(k.vel, dt)
				local L = VecLength(step)
				QueryCollisionMask(SQ_RAYMASK)
				local hit = L > 0 and QueryRaycast(VecAdd(V.w.pos, Vec(0, 0.9, 0)), VecScale(step, 1 / L), L + 0.35)
				if not hit then
					local np = VecAdd(V.w.pos, step)
					QueryCollisionMask(SQ_RAYMASK)
					local g, gd = QueryRaycast(VecAdd(np, Vec(0, 0.6, 0)), Vec(0, -1, 0), 1.6)
					if g then np[2] = np[2] + 0.6 - gd end
					SqNav.warp(V.w, np, V.w.fwd)
				end
				k.vel = VecScale(k.vel, math.max(0, 1 - 6 * dt))
			end
		end
		if not SQ.frozen and V.alive then SqCombat.update(V, dt) end
		if not SQ.frozen then SqLife.update(V, dt) end
		if V.alive and not SQ.frozen and V.posture ~= "lie" and not (V.posture == "sit" and V.mode == "at") then
			SqNav.update(V.w, dt)
		end
		if V.faceTo and V.w.state ~= "walking" then V.w.fwd = V.faceTo end
	end
end

function server.postUpdate()
	if not SQ.started then return end
	for _, V in ipairs(SQ.all) do
		placeHitbox(V)
		if not anchorOk(V) then spawnAnchor(V) end
		if V.anchor then
			local base = V.posture == "lie" and V.lie and V.lie.pos or (V.posture == "sit" and V.sitPos) or V.w.pos
			local up = V.posture == "lie" and 0.6 or (V.posture == "sit" and 1.2 or 1.85)
			SetBodyTransform(V.anchor, Transform(VecAdd(base, Vec(0, up, 0))))
		end
	end
end

function server.destroy()
	SqBrain.destroy()
	SqApi.destroy()
	for _, V in ipairs(SQ.all) do
		if SqMemory and SqMemory.save then pcall(SqMemory.save, V.id, true) end
	end
end

-- ---------------------------------------------------------------- client
function client.init() SqView.init() end
-- the host respawns soldiers (the panel behind the pause menu's button, below): one by id, or all of them (no id) -
-- in front of the host (the user, 2026-12-01: "I want spawn to teleport the villager in front of the host, not
-- home"): a dead one brought back there, a living one put there. 2.5 m ahead of where the host looks (level), the
-- nearest ground they can stand on; several at once side by side, 1.2 m apart, further rows behind
local function hostSpots(p)
	local t = GetPlayerTransform(p)
	local f = TransformToParentVec(t, Vec(0, 0, -1))
	f = Vec(f[1], 0, f[3])
	f = VecLength(f) > 0.05 and VecNormalize(f) or Vec(0, 0, -1)
	local side = Vec(-f[3], 0, f[1])
	local n = 0
	return function()
		n = n + 1
		local col = (n - 1) % 4
		local k = math.floor((col + 1) / 2) * ((col % 2 == 1) and 1 or -1)
		local want = VecAdd(t.pos, VecAdd(VecScale(f, 2.5 + math.floor((n - 1) / 4) * 1.3), VecScale(side, k * 1.2)))
		for _, q in ipairs({want, VecAdd(t.pos, VecScale(f, 1.5)), t.pos}) do
			local ok, g = SqNav.walkable(q)
			if ok and g and math.abs(g[2] - t.pos[2]) < 2.5 then return g end
		end
		return VecCopy(t.pos)
	end
end

function server.sqRevive(p, id)
	if not IsPlayerValid(p) or not IsPlayerHost(p) or not SQ.started then return end
	local spot = hostSpots(p)
	local hp = GetPlayerTransform(p).pos
	for _, V in ipairs(SQ.all) do
		if id == nil or V.id == id then
			local at = spot()
			if not V.alive then pcall(SqBrain.revive, V, at) else pcall(SqBrain.recall, V, at) end
			-- (facing the host)
			local d = Vec(hp[1] - at[1], 0, hp[3] - at[3])
			if VecLength(d) > 0.2 then SqNav.warp(V.w, at, VecNormalize(d)) end
		end
	end
end

-- a player strips a dead soldier (sq_view.lua: the prompt by the body; x y z: where the body lies on their machine)
function server.sqStrip(p, id, x, y, z)
	if type(id) ~= "string" or not IsPlayerValid(p) or GetPlayerHealth(p) <= 0 then return end
	for _, V in ipairs(SQ.all) do
		if V.id == id and not V.alive and not V.stripped then
			local at = (type(x) == "number" and type(y) == "number" and type(z) == "number") and Vec(x, y, z) or VecCopy(V.w.pos)
			if VecLength(VecSub(at, V.w.pos)) > 8 then at = VecCopy(V.w.pos) end              -- (a ragdoll does not go far)
			if VecLength(VecSub(GetPlayerTransform(p).pos, at)) < 4 then SqCombat.strip(V, at) end
		end
	end
end

-- the host's respawn panel (the user, 2026-12-01: "Each member should be spawnable"): the pause menu's one button
-- opens a list of the soldiers on the map, each with its own button - "Bring back" for a dead one, "Bring here"
-- for a living one, both to in front of the host - and one for everybody. Only on the host's machine.
local panelOpen = false
local function reviveButton()
	local sq = shared.sq
	if not sq or not sq.d or #sq.d == 0 or not IsPlayerHost(GetLocalPlayer()) then panelOpen = false; return end
	local n = 0
	for _, e in ipairs(sq.d) do if e.post == "dead" then n = n + 1 end end
	if PauseMenuButton(n > 0 and ("AI Squad: respawn (" .. n .. " dead)") or "AI Squad: respawn") then
		panelOpen = true
		pcall(SetPaused, false)
	end
	if SQ_TEST and SQ_TEST.panel ~= nil then panelOpen = SQ_TEST.panel end      -- (TEST copies show it without a click)
	if panelOpen and (InputPressed("pause") or InputPressed("menu_cancel")) then panelOpen = false end
end

local function revivePanel()
	local sq = shared.sq
	if not panelOpen or not sq or not sq.d then return end
	local me = GetLocalPlayer()
	local rowH, w = 46, 620
	local h = 150 + #sq.d * rowH
	UiMakeInteractive()
	UiPush()
	UiTranslate(UiCenter(), UiMiddle())
	UiAlign("center middle")
	UiColor(0.05, 0.06, 0.07, 0.92)
	UiRect(w, h)
	UiTranslate(0, -h / 2 + 34)
	UiColor(1, 1, 1, 1)
	UiFont("bold.ttf", 30)
	UiText("AI Squad: respawn")
	UiTranslate(0, 44)
	for _, e in ipairs(sq.d) do
		local dead = e.post == "dead"
		UiPush()
		UiTranslate(-w / 2 + 28, 0)
		UiAlign("left middle")
		UiFont("bold.ttf", 22)
		UiColor(1, 1, 1, 1)
		UiText((e.rank and (e.rank .. " ") or "") .. (e.name or e.id))
		UiTranslate(210, 0)
		UiFont("regular.ttf", 20)
		if dead then UiColor(1, 0.45, 0.4, 1); UiText("dead")
		elseif e.down then UiColor(1, 0.75, 0.35, 1); UiText("down, " .. (e.hp or 0) .. "%")
		else UiColor(0.75, 0.95, 0.72, 1); UiText("alive, " .. (e.hp or 0) .. "%") end
		UiTranslate(w - 28 * 2 - 210, 0)
		UiAlign("right middle")
		UiFont("bold.ttf", 20)
		UiColor(1, 1, 1, 1)
		UiButtonImageBox("ui/common/box-outline-6.png", 6, 6, 1, 1, 1, 0.8)
		if UiTextButton(dead and "Bring back" or "Bring here", 170, 36) then ServerCall("server.sqRevive", me, e.id) end
		UiPop()
		UiTranslate(0, rowH)
	end
	UiTranslate(0, 14)
	UiFont("bold.ttf", 20)
	UiColor(1, 1, 1, 1)
	UiButtonImageBox("ui/common/box-outline-6.png", 6, 6, 1, 1, 1, 0.8)
	UiPush()
	UiTranslate(-100, 0)
	if UiTextButton("Everyone", 170, 36) then ServerCall("server.sqRevive", me) end
	UiTranslate(200, 0)
	if UiTextButton("Close", 170, 36) then panelOpen = false end
	UiPop()
	UiPop()
end

function client.tick(dt) SqView.tick(dt); SqView.stripTick(); reviveButton(); if SQ_TEST and SQ_TEST.clientTick then SQ_TEST.clientTick(dt) end end
function client.postUpdate(dt) SqView.postUpdate(dt) end
function client.render(dt) SqView.render(dt) end
function client.draw() SqView.draw(); revivePanel(); if SQ_TEST and SQ_TEST.clientDraw then SQ_TEST.clientDraw() end end
