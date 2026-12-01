-- AI Squad: the clock and each soldier's duty (forked from the Villagers mod's day). A soldier V (server) has a duty
-- (an order, the squad's standing order, or the routine: patrol by day, the camp at night with one on watch); the AI
-- can override that for a while (go somewhere, follow someone, stay, bandage, fall back). Fighting (sq_combat.lua)
-- takes the legs while there is a target and no order pins them. SqNav walks them; SqPlaces gives the spots.
-- (no #version line: included by main.lua)

SqLife = {}

-- ---------------------------------------------------------------- the clock
local clk = {own = false, hour = 8, day = 1, lastT = nil, dnTime = nil, dnAt = 0}

function SqLife.hasDayNight() return GetBool("daynight.present") and GetBool("daynight.active") end

function SqLife.tick(dt)
	if GetBool("daynight.present") then
		clk.own = false
		local t = GetFloat("daynight.time")
		if t ~= clk.dnTime then clk.dnTime, clk.dnAt = t, GetTime() end
		local h = t + GetFloat("daynight.rate") * math.min(1.5, GetTime() - clk.dnAt)
		clk.hour = h % 24
		clk.day = math.max(1, GetInt("daynight.day"))
	else
		-- no Day & Night: our own clock (its default pace: 9 min of daylight, 6 of night) - the sky won't change
		clk.own = true
		local rate = (clk.hour >= 5.25 and clk.hour < 18.75) and (13.5 / SQ_CFG.ownDaySec) or (10.5 / SQ_CFG.ownNightSec)
		clk.hour = clk.hour + rate * dt
		if clk.hour >= 24 then clk.hour = clk.hour - 24; clk.day = clk.day + 1 end
	end
end

function SqLife.hour() return clk.hour end
function SqLife.secPerHour()
	if not clk.own then
		local r = GetFloat("daynight.rate")
		if r > 0 then return 1 / r end
	end
	local day = clk.hour >= 5.25 and clk.hour < 18.75
	return day and (SQ_CFG.ownDaySec / 13.5) or (SQ_CFG.ownNightSec / 10.5)
end
function SqLife.setHour(h) clk.hour = h % 24 end           -- (our own clock only; tests and a host command)
function SqLife.day() return clk.day end
function SqLife.ownClock() return clk.own end
function SqLife.night()
	if not clk.own then return GetBool("daynight.night") end
	return clk.hour < 5.25 or clk.hour >= 18.75
end
-- the date: Day & Night's calendar (daynight.date, asked of it 2026-11-14) when it publishes one, else "day N"
function SqLife.dateText()
	-- (Day & Night's calendar, built 2026-11-14: daynight.date "Sunday, 1 March", daynight.season, per map, kept
	--  across sessions; changes at midnight)
	local d = GetBool("daynight.present") and GetString("daynight.date") or ""
	if d ~= "" then
		local season = GetString("daynight.season")
		return season ~= "" and (d .. ", " .. season) or d
	end
	return "day " .. clk.day
end

-- (the user, 2026-11-14: "timestamp every line using the day night mod if it's present") "[day 3, 14:20]"
function SqLife.stamp()
	local h = clk.hour
	return string.format("[%s, %02d:%02d]", SqLife.dateText(), math.floor(h), math.floor((h % 1) * 60))
end

function SqLife.clockText()
	local h = clk.hour
	local hh, mm = math.floor(h), math.floor((h % 1) * 60)
	local part = h < 5 and "night" or (h < 9 and "morning" or (h < 12 and "late morning" or (h < 14 and "midday" or
		(h < 18 and "afternoon" or (h < 21 and "evening" or "night")))))
	return string.format("%02d:%02d, %s, %s", hh, mm, part, SqLife.dateText())
end

-- is hour h inside [a, b) on a 24 h circle
local function within(h, a, b)
	if a <= b then return h >= a and h < b end
	return h >= a or h < b
end

-- ---------------------------------------------------------------- what a soldier is to do now: the duty
-- A soldier's own order (V.order: from someone senior, a commanding player, or their own choice to follow / hold),
-- else the squad's standing order (SQ.standing, the leader's), else the routine: patrol by day with a midday rest at
-- the camp, sleep at night but for the one whose turn it is on watch.
--   {kind = "follow", who = name, pos = function}   {kind = "hold", pos = Vec}   {kind = "guard", place = P}
--   {kind = "patrol"}   {kind = "rest"}
function SqLife.duty(V) return V.order or (SQ and SQ.standing) or nil end

function SqLife.workPlace(V)
	return SqPlaces.byId.patrol or SqPlaces.ofKind("square") or SqPlaces.home(V.p)
end

function SqLife.camp(V) return SqPlaces.home(V.p) or SqPlaces.ofKind("square") end

function SqLife.isNight(h) return not within(h, SQ_CFG.dutyFrom, SQ_CFG.dutyTo) end

-- whose turn on watch: the night split evenly among the soldiers on their feet, in order of the list
function SqLife.onWatch(V, h)
	local l = {}
	for _, O in ipairs(SQ and SQ.all or {}) do if O.alive and not O.downed then l[#l + 1] = O end end
	if #l <= 1 then return false end                         -- (alone: they sleep)
	local len = (SQ_CFG.dutyFrom - SQ_CFG.dutyTo) % 24
	local slot = math.floor(((h - SQ_CFG.dutyTo) % 24) / len * #l) + 1
	return l[math.min(#l, slot)] == V
end

-- the plan for hour h: {kind, place | pos | who, label}
function SqLife.want(V, h)
	local camp = SqLife.camp(V)
	if V.sleepNow then return {kind = "sleep", place = camp, label = "asleep at the camp"} end
	local d = SqLife.duty(V)
	if d then
		if d.kind == "follow" then return {kind = "follow", who = d.who, pos = d.pos, fwd = d.fwd,
			label = "following " .. (d.who or "someone") .. (SQ.formation and (" in a " .. SQ.formation) or "")} end
		if d.kind == "hold" then return {kind = "hold", pos = d.pos, label = "holding position, as ordered"} end
		if d.kind == "guard" and d.place then return {kind = "guard", place = d.place, label = "standing guard at " .. d.place.name} end
		if d.kind == "patrol" then
			local pl = SqLife.workPlace(V)
			return {kind = "patrol", place = pl, label = "patrolling " .. (pl and pl.name or "the area")}
		end
		if d.kind == "rest" then
			if SqLife.isNight(h) and not SqLife.onWatch(V, h) then return {kind = "sleep", place = camp, label = "asleep at the camp"} end
			if SqLife.isNight(h) then return {kind = "watch", place = camp, label = "on night watch at the camp"} end
			return {kind = "rest", place = camp, label = "resting at the camp"}
		end
	end
	if SqLife.isNight(h) then
		if SqLife.onWatch(V, h) then return {kind = "watch", place = camp, label = "on night watch at the camp"} end
		return {kind = "sleep", place = camp, label = "asleep at the camp"}
	end
	if within(h, SQ_CFG.restFrom, SQ_CFG.restTo) then return {kind = "rest", place = camp, label = "on the midday break at the camp"} end
	local pl = SqLife.workPlace(V)
	return {kind = "patrol", place = pl, label = "patrolling " .. (pl and pl.name or "the area")}
end

function SqLife.newDay(V) end

-- ---------------------------------------------------------------- the machine
-- V.mode: "go" (walking to V.spot) | "at" (at the spot: posture) | "engaged" (talking: stands, faces someone)
-- V.override = {kind = "goto"|"follow"|"stay"|"fire"|"flee"|"fetch", until = GetTime() + s, ...}

local function face(V, pos)
	local d = VecSub(pos, V.w.pos)
	d[2] = 0
	if VecLength(d) > 0.05 then V.faceTo = VecNormalize(d) end
end

local function goSpot(V, place, spot, speed)
	V.place, V.spot = place, spot
	V.posture = "stand"
	V.mode = "go"
	V.arriveFace = spot and spot.face
	local target = spot and spot.pos or (place and (place.inside or place.pos))
	if not target then V.mode = "at"; return end
	V.target = target
	SqNav.goTo(V.w, target, {speed = speed or SqLife.speedOf(V), arrive = 0.5})
end

local function settle(V)
	V.mode = "at"
	V.atSince = GetTime()
	V.nextShift = GetTime() + 25 + SqRand() * 60
	local s = V.spot
	if V.plan and V.plan.kind == "sleep" then
		local bed = SqPlaces.bed(V.p, V.id)
		if bed then
			local pos, head = SqPlaces.bedPose(bed, V.k % 2 == 0 and 1 or -1)
			V.lie = {pos = pos, head = head, floor = VecCopy(V.w.pos)}
		elseif (SqPlaces.indoorAt(V.w.pos, 0.6) and V.place and V.place.building and SqPlaces.buildingAt(V.w.pos) == V.place.building
				and SqPlaces.enclosedAt(V.w.pos))
			or (V.place and V.place.kind == "camp") then
			V.lie = {pos = VecCopy(V.w.pos), head = V.w.fwd, floor = VecCopy(V.w.pos)}   -- (no bed: the floor, or a bedroll)
		else
			-- (the user, 2026-11-15: "if villagers can't find a spare bed or a surface to lie down on, they just sit down
			-- to sleep") no bed and nowhere fit to lie (not inside their own home): they nod off sitting - on the chair
			-- of their spot if it has one, else on the ground where they are
			V.posture = "sit"
			if s and s.posture == "sit" then
				V.sitPos = VecCopy(s.pos)
				if s.body and IsHandleValid(s.body) then
					local lo, hi = GetBodyBounds(s.body)
					V.sitPos = Vec((lo[1] + hi[1]) / 2, lo[2] + 0.45, (lo[3] + hi[3]) / 2)
				end
			else
				V.sitPos = VecAdd(V.w.pos, Vec(0, 0.15, 0))
			end
			V.asleep = true
			return
		end
		V.posture = "lie"
		V.asleep = true
		return
	end
	if s and s.posture == "sit" then
		V.posture = "sit"
		V.sitPos = VecCopy(s.pos)
		if s.body and IsHandleValid(s.body) then
			local lo, hi = GetBodyBounds(s.body)
			V.sitPos = Vec((lo[1] + hi[1]) / 2, lo[2] + 0.45, (lo[3] + hi[3]) / 2)
		end
	elseif V.plan and V.plan.kind == "rest" then
		V.posture = "sit"                                   -- (off duty at the camp: sitting on the ground)
		V.sitPos = VecAdd(V.w.pos, Vec(0, 0.15, 0))
	else
		V.posture = "stand"
	end
	if V.place and V.place.inside and V.posture == "stand" then face(V, V.place.inside) end
end

local function wakeUp(V)
	if V.posture == "lie" then
		V.posture = "stand"
		if V.lie then SqNav.warp(V.w, V.lie.floor or V.w.pos) end
		V.lie = nil
	elseif V.posture == "sit" and V.asleep then
		V.posture = "stand"                                 -- (dozed off sitting: up again)
	end
	V.asleep = false
end

-- a villager's step (server.update rate is fine; SqNav.update moves the walker separately)
function SqLife.update(V, dt)
	if not V.alive then return end
	if V.carried then return end                           -- (held by another mod's creature: sq_api.lua places them)
	if V.ragUntil then                                     -- (thrown by a car: limp until ragUntil, then up again)
		if GetTime() < V.ragUntil then return end
		V.ragUntil = nil
		V.planKey = nil
		V.thinkDue = true
	end
	if V.downed then
		if V.hp >= SQ_CFG.downAbove then SqBrain.recover(V) else return end
	end
	local now = GetTime()
	local h = clk.hour
	-- a day changed: new dice
	if V.dayDone ~= clk.day then V.dayDone = clk.day; SqLife.newDay(V) end
	-- overrides from the LLM or the game end by themselves
	local o = V.override
	if V.asleep and V.hp < 100 then V.hp = math.min(100, V.hp + SQ_CFG.sleepHeal * dt) end   -- (a night's sleep mends a little)
	if o and o.untilT and now > o.untilT then
		if o.kind == "tend" then
			if o.villager then o.villager.tendedBy = nil end
			V.tending, V.tendAt = nil, nil
		end
		V.override = nil; o = nil; V.planKey = nil
		V.thinkDue = true                                   -- (what they chose to do is done: they decide again)
	end
	if V.sleepNow and not SqLife.isNight(h) then V.sleepNow = nil; V.planKey = nil end
	-- a fight: nobody stands there talking to a squadmate
	if V.fight and V.engaged and not V.engaged.player then V.engaged = nil end
	-- someone is talking with them: stand and face them (asleep: they wake when the brain says so)
	if V.engaged and now < V.engaged.untilT and not V.asleep then
		if V.mode ~= "engaged" then
			V.mode = "engaged"
			SqNav.stop(V.w)
			if V.posture == "lie" then wakeUp(V) end
		end
		local tp = V.engaged.pos and V.engaged.pos()
		if tp then face(V, tp) end
		return
	elseif V.mode == "engaged" then
		V.engaged = nil
		V.planKey = nil
	end
	if o then
		-- (their own choice of something to do gives way to a fight; a flight, the wounded, an order to stay don't)
		if V.fight and o.kind == "goto" and SqCombat.moveStep(V, dt) then V.override = nil; V.planKey = nil; return end
		return SqLife.overrideStep(V, o, dt)
	end
	if V.fight and SqCombat.moveStep(V, dt) then V.planKey = nil; return end
	if V.mode == "fight" then V.mode = "go"; V.planKey = nil end
	-- the duty; a new one (or its place changed) sends them off
	local plan = SqLife.want(V, h)
	if plan.kind == "follow" or plan.kind == "hold" then
		if V.asleep then wakeUp(V) end
		V.plan, V.planKey, V.place = plan, plan.kind, nil
		V.posture = "stand"
		SqPlaces.release(V.id)
		return SqLife.dutyStep(V, plan, dt)
	end
	local key = plan.kind .. ":" .. tostring(plan.place and plan.place.id)
	if key ~= V.planKey then
		V.planKey = key
		V.plan = plan
		if plan.kind ~= "sleep" and V.asleep then wakeUp(V) end
		SqPlaces.release(V.id)
		local want = nil
		local spot = plan.place and SqPlaces.claim(plan.place, V.id, want)
		goSpot(V, plan.place, spot)
		return
	end
	if V.mode == "go" then
		if V.w.state == "arrived" then settle(V)
		elseif V.w.state == "failed" then
			V.failN = (V.failN or 0) + 1
			if V.failN >= 2 and V.target and not SqLife.seen(V.w.pos) and not SqLife.seen(V.target) then
				-- (seen in game: some routes in a real map can't be found) nobody is looking: they get there unseen
				SqNav.warp(V.w, V.target)
				V.failN = 0
				settle(V)
			elseif V.failN > 3 then settle(V); V.failN = 0     -- (stays where it got to)
			else goSpot(V, V.place, V.spot) end
		end
		return
	end
	-- at the spot: now and then another spot at the same place (patrols always walk on)
	if V.mode == "at" and not V.asleep and V.place and now > (V.nextShift or 0) then
		if (V.plan and V.plan.kind == "patrol") or (V.plan and V.plan.kind ~= "rest" and SqRand() < 0.5) then
			SqPlaces.release(V.id)
			local spot = SqPlaces.claim(V.place, V.id, V.posture == "sit" and "sit" or nil)
			goSpot(V, V.place, spot)
		else
			V.nextShift = now + 30 + SqRand() * 60
		end
	end
end

-- can a player see this point (near enough and a clear line from their eyes)?
function SqLife.seen(p)
	for _, pl in ipairs(GetAllPlayers()) do
		local e = GetPlayerEyeTransform(pl).pos
		local d = VecLength(VecSub(p, e))
		if d < 12 then return true end
		if d < 70 then
			QueryCollisionMask(255 - 32 - 64)
			local to = VecSub(VecAdd(p, Vec(0, 1.2, 0)), e)
			local L = VecLength(to)
			local hit = QueryRaycast(e, VecScale(to, 1 / L), L - 0.3)
			if not hit then return true end
		end
	end
	return false
end

-- walking speed by health (the user: "they should look weak")
function SqLife.speedOf(V, run)
	local s = run and SQ_CFG.runSpeed or SQ_CFG.walkSpeed
	if V.hp < SQ_CFG.bleedBelow then s = math.min(s, SQ_CFG.walkSpeed) * 0.55 end
	return s
end

-- where the n-th follower stands: metres to the right of, and behind, the one they follow
SQ_FORMATIONS = {
	column = function(n) return 0, 2.0 * n end,
	line = function(n) return (n % 2 == 1 and 1 or -1) * 1.8 * math.ceil(n / 2), 0 end,
	wedge = function(n) local r = math.ceil(n / 2); return (n % 2 == 1 and 1 or -1) * 1.7 * r, 1.7 * r end,
	spread = function(n) local r = math.ceil(n / 2); return (n % 2 == 1 and 1 or -1) * 4.5 * r, 2.5 * r end,
}

-- following someone (a few metres off, each soldier at their own distance) or holding a spot, while the order stands
function SqLife.dutyStep(V, plan, dt)
	local tp = plan.pos
	if type(tp) == "function" then tp = tp() end
	if not tp then V.order = nil; V.planKey = nil; return end
	local d = VecLength(VecSub(tp, V.w.pos))
	if plan.kind == "hold" then
		if d > 1.5 and V.w.state ~= "walking" and V.w.state ~= "planning" then
			V.mode = "go"
			SqNav.goTo(V.w, tp, {speed = SqLife.speedOf(V, d > 10), arrive = 0.6})
		elseif d <= 1.5 then V.mode = "at" end
		return
	end
	-- a formation (the leader's order: SQ.formation): each follower of the same one has a place behind / beside them, by
	-- where they head; without one, a loose bunch a few metres off
	local F = SQ.formation and SQ_FORMATIONS[SQ.formation]
	local hd = plan.fwd and plan.fwd() or nil
	if F and hd and VecLength(hd) > 0.1 then
		local n = 0
		for _, O in ipairs(SQ.all) do
			if O.alive and not O.downed and O.order and O.order.kind == "follow" and O.order.who == plan.who and O.team == V.team then
				n = n + 1
				if O == V then break end
			end
		end
		local right, back = F(n)
		hd = VecNormalize(Vec(hd[1], 0, hd[3]))
		local slot = VecAdd(tp, VecAdd(VecScale(Vec(-hd[3], 0, hd[1]), right), VecScale(hd, -back)))
		local ds = VecLength(VecSub(slot, V.w.pos))
		if ds > 1.0 and (not V.followGoal or VecLength(VecSub(V.followGoal, slot)) > 0.8 or (V.w.state ~= "walking" and V.w.state ~= "planning")) then
			V.followGoal = VecCopy(slot)
			V.mode = "go"
			SqNav.goTo(V.w, slot, {speed = SqLife.speedOf(V, ds > 6), arrive = 0.5})
		elseif ds <= 1.0 then
			V.mode = "at"
			if V.w.state ~= "walking" then V.faceTo = hd end
		end
		return
	end
	local keep = SQ_CFG.followDist + (V.k % 3) * 0.7
	if d > keep + 1.2 and (not V.followGoal or VecLength(VecSub(V.followGoal, tp)) > 1.5 or (V.w.state ~= "walking" and V.w.state ~= "planning")) then
		V.followGoal = VecCopy(tp)
		V.mode = "go"
		SqNav.goTo(V.w, tp, {speed = SqLife.speedOf(V, d > 9), arrive = keep})
	elseif d <= keep and V.w.state == "walking" then
		SqNav.stop(V.w)
		V.mode = "at"
	end
	if V.w.state ~= "walking" then face(V, tp) end
end

-- ---------------------------------------------------------------- overrides
function SqLife.setOverride(V, o)
	if V.asleep then wakeUp(V) end
	-- (something to do now: no longer standing there talking; a fight, a chase or a flight leaves the talk)
	if o.kind ~= "stay" then V.engaged = nil; V.mode = "override" end
	if V.conv and (o.kind == "fight" or o.kind == "flee" or o.kind == "tend" or (o.kind == "follow" and o.chase)) and SqBrain then
		SqBrain.leaveConv(V)
	end
	SqPlaces.release(V.id)
	V.override = o
	o.started = GetTime()
	o.phase = nil
	V.planKey = nil
	V.mode = "override"
end

function SqLife.overrideStep(V, o, dt)
	local now = GetTime()
	if o.kind == "stay" then
		if o.phase == nil then SqNav.stop(V.w); o.phase = "stay"; V.posture = "stand" end
		return
	end
	if o.kind == "goto" then
		if o.phase == nil then
			o.phase = "walk"
			if o.place then
				o.spot = SqPlaces.claim(o.place, V.id, o.sit and "sit" or nil)
				o.pos = o.spot and o.spot.pos or (o.place.inside or o.place.pos)
			end
			V.posture = "stand"
			SqNav.goTo(V.w, o.pos, {speed = SqLife.speedOf(V, o.run), arrive = o.spot and 0.5 or 0.8})
		elseif (V.w.state == "arrived" or V.w.state == "failed") and o.phase == "walk" then
			o.phase = "there"
			o.untilT = math.min(o.untilT or now + 60, now + (o.stayFor or 60))
			if o.spot and o.spot.posture == "sit" and V.w.state == "arrived" then
				V.posture = "sit"
				V.mode = "at"
				V.sitPos = VecCopy(o.spot.pos)
				if o.spot.body and IsHandleValid(o.spot.body) then
					local lo, hi = GetBodyBounds(o.spot.body)
					V.sitPos = Vec((lo[1] + hi[1]) / 2, lo[2] + 0.45, (lo[3] + hi[3]) / 2)
				end
			end
		end
		return
	end
	if o.kind == "follow" then
		local tp = o.pos and o.pos()
		if not tp then V.override = nil; return end
		local d = VecLength(VecSub(tp, V.w.pos))
		if d > 3 and (not o.lastGoal or VecLength(VecSub(o.lastGoal, tp)) > 1.5 or V.w.state ~= "walking") then
			o.lastGoal = VecCopy(tp)
			SqNav.goTo(V.w, tp, {speed = SqLife.speedOf(V, o.chase or d > 8), arrive = o.chase and 1.4 or 2.2})
		elseif d <= 2.4 and V.w.state == "walking" then
			SqNav.stop(V.w)
		end
		face(V, tp)
		return
	end
	if o.kind == "flee" then
		if o.phase == nil or (V.w.state ~= "walking" and V.w.state ~= "planning") then
			local from = o.from or V.w.pos
			local away = VecSub(V.w.pos, from)
			away[2] = 0
			if VecLength(away) < 0.1 then away = Vec(SqRand() - 0.5, 0, SqRand() - 0.5) end
			away = VecNormalize(away)
			if VecLength(VecSub(V.w.pos, from)) > (o.dist or 18) then
				o.untilT = math.min(o.untilT or now + 5, now + 5)
				return
			end
			o.phase = "run"
			SqNav.goTo(V.w, VecAdd(V.w.pos, VecScale(away, 9)), {speed = SqLife.speedOf(V, true), arrive = 1.5})
		end
		return
	end
	if o.kind == "fetch" or o.kind == "fire" then return SqLife.fireStep(V, o, dt) end
	if o.kind == "tend" then return SqLife.tendStep(V, o, dt) end
	if o.kind == "fight" then return SqLife.fightStep(V, o, dt) end
end

-- ---------------------------------------------------------------- fighting: run at them, swing when in reach
local function endFight(V, o, why)
	V.override = nil
	V.planKey = nil
	V.thinkDue = true
	if why and SqBrain then SqBrain.happen(V, why, true) end
end

function SqLife.fightStep(V, o, dt)
	local now = GetTime()
	local T = o.villager
	if V.downed then return endFight(V, o) end
	if T and (not T.alive) then return endFight(V, o, T.name .. " is dead.") end
	if T and T.downed and not o.once then return endFight(V, o, T.name .. " has collapsed and can't fight any more.") end
	if o.player and (not IsPlayerValid(o.player) or GetPlayerHealth(o.player) <= 0) then return endFight(V, o, (o.who or "They") .. " is down.") end
	if o.thing and SqApi and not SqApi.thingById(o.thing.id) then return endFight(V, o, (o.who or "It") .. " is gone.") end
	if o.civ then
		local C = SqApi.civById(o.civ.id)
		if not C or not C.alive or C.downed then return endFight(V, o, (o.who or "They") .. " is down. Enough.") end
	end
	local tp = o.pos and o.pos()
	if not tp then return endFight(V, o) end
	local d = VecLength(VecSub(tp, V.w.pos))
	if d > SQ_CFG.fightLose then return endFight(V, o, (o.who or "They") .. " got away from you.") end
	if d > SQ_CFG.punchReach then
		if V.w.state ~= "walking" and V.w.state ~= "planning" or not o.goal or VecLength(VecSub(o.goal, tp)) > 1.0 then
			o.goal = VecCopy(tp)
			SqNav.goTo(V.w, tp, {speed = SqLife.speedOf(V, true), arrive = SQ_CFG.punchReach * 0.8})
		end
		return
	end
	if V.w.state == "walking" then SqNav.stop(V.w) end
	face(V, tp)
	if now >= (o.nextBlow or 0) then
		o.nextBlow = now + SQ_CFG.punchEvery * (0.8 + 0.4 * SqRand())
		SqBrain.blow(V, o)
		o.blows = (o.blows or 0) + 1
		if o.once then return endFight(V, o) end
	end
end

-- ---------------------------------------------------------------- bandaging (the user, 2026-11-14: "an action to heal
-- each other (bandaging animation, and it heals slowly)") over to the patient, kneel by them (the clients: crouched,
-- the right hand working at the patient's chest), SQ_CFG.healRate a second until they are well or the time is up
local function stopTend(V, o)
	if o.villager then o.villager.tendedBy = nil end
	V.tending, V.tendAt = nil, nil
	V.override = nil
	V.planKey = nil
	V.thinkDue = true
end

function SqLife.tendStep(V, o, dt)
	local now = GetTime()
	local P = o.villager
	if (P and not P.alive) or (o.player and (not IsPlayerValid(o.player) or GetPlayerHealth(o.player) <= 0)) then return stopTend(V, o) end
	local C = o.civ and SqApi.civById(o.civ.id)
	if o.civ and not (C and C.alive) then return stopTend(V, o) end
	local tp = o.pos and o.pos()
	if not tp then return stopTend(V, o) end
	local at = (P and P.posture == "lie" and P.lie) and P.lie.pos or tp
	local d = VecLength(VecSub(at, V.w.pos))
	if d > 1.4 then
		V.tending, V.tendAt = nil, nil
		if P and P.tendedBy == V.name then P.tendedBy = nil end
		if V.w.state ~= "walking" and V.w.state ~= "planning" or not o.goal or VecLength(VecSub(o.goal, at)) > 1.0 then
			o.goal = VecCopy(at)
			SqNav.goTo(V.w, at, {speed = SqLife.speedOf(V, true), arrive = 1.1, keepAway = 0.6})
		end
		if V.w.state == "failed" and now - (o.failT or 0) > 3 then
			o.failT = now
			o.fails = (o.fails or 0) + 1
			if o.fails > 3 then return stopTend(V, o) end
		end
		return
	end
	if V.w.state == "walking" then SqNav.stop(V.w) end
	face(V, at)
	if not V.tending then
		V.tending = {who = o.who, since = now}
		o.untilT = now + SQ_CFG.tendFor
		if P then
			P.tendedBy = V.name
			SqBrain.happen(P, V.name .. " kneels by you and bandages your wounds.", true,
				{text = V.name .. " bandaged my wounds", who = {V.name}, importance = 4, kind = "event", feel = 2})
		end
	end
	V.tendAt = VecAdd(at, Vec(0, ((P and P.posture == "lie") or (C and (C.downed or C.asleep))) and 0.25 or 1.1, 0))
	local rate = SQ_CFG.healRate * (V.p.medic and 2 or 1)             -- (the medic knows what they are doing)
	if C then
		-- (the Villagers mod heals its own: villagers.heal, twice a second)
		if now >= (o.healT or 0) then
			o.healT = now + 0.5
			SqApi.heal(C, rate * 0.5, V)
		end
		if C.hp >= 95 then return stopTend(V, o) end
	elseif P then
		P.hp = math.min(100, P.hp + rate * dt)
		if P.hp >= 95 then return stopTend(V, o) end
	elseif o.player then
		local h = GetPlayerHealth(o.player)
		SetPlayerHealth(math.min(1, h + rate * 0.01 * dt), o.player)
		if h >= 0.98 then return stopTend(V, o) end
	end
end

-- ---------------------------------------------------------------- fire
-- Villagers are wary of fire: within 3 m of flames they step back on their own. Putting a fire out: a villager
-- with an extinguisher walks up to it (1.3-2.2 m off), sprays (the clients draw the spray) and the server removes the
-- fires in front of the nozzle; without one they first fetch one from the nearest house, tavern or workshop.

function SqLife.nearestFire(pos, dist)
	local ok, hit, fp = pcall(QueryClosestFire, pos, dist)
	if ok and hit then return fp end
	return nil
end

local function extinguisherPlace(V)
	local best, bd = nil, math.huge
	for _, p in ipairs(SqPlaces.list) do
		if p.indoor and p.kind ~= "chapel" then
			local d = VecLength(VecSub(p.pos, V.w.pos))
			if d < bd then best, bd = p, d end
		end
	end
	return best, bd
end

function SqLife.putOutFire(V, firePos)
	if V.carrying ~= "extinguisher" and SqBrain and SqBrain.hasExtinguisher(V) then V.carrying = "extinguisher" end
	if V.carrying ~= "extinguisher" then
		local pl, d = extinguisherPlace(V)
		if not pl or d > 60 then return false, "no extinguisher anywhere near" end
		SqLife.setOverride(V, {kind = "fetch", place = pl, fire = VecCopy(firePos), untilT = GetTime() + 90})
		return true, "fetching the extinguisher from " .. pl.name
	end
	SqLife.setOverride(V, {kind = "fire", fire = VecCopy(firePos), untilT = GetTime() + 60})
	return true, "going to put it out"
end

function SqLife.fireStep(V, o, dt)
	local now = GetTime()
	if o.kind == "fetch" then
		if o.phase == nil then
			o.phase = "walk"
			SqNav.goTo(V.w, o.place.inside or o.place.pos, {speed = SQ_CFG.runSpeed, arrive = 1.0})
		elseif V.w.state == "arrived" or V.w.state == "failed" then
			V.carrying = "extinguisher"
			V.override = {kind = "fire", fire = o.fire, untilT = now + 60, started = now}
		end
		return
	end
	-- the fire may have moved on: the nearest flames to where it was
	if not o.checkT or now > o.checkT then
		o.checkT = now + 0.5
		local fp = SqLife.nearestFire(o.fire, 6)
		if not fp then
			V.spraying = false
			o.out = (o.out or 0) + 1
			if o.out >= 3 then
				V.override = nil
				V.planKey = nil
				V.fireOut = now
				return
			end
		else
			o.out = 0
			o.fire = fp
		end
	end
	local d = VecLength(VecSub(o.fire, V.w.pos))
	-- (the user, 2026-11-15, asked whether they put out fires from across the map: no - only within 2.4 m; and since
	--  then only with a clear line from the nozzle to the flames, not through a wall)
	local eye = VecAdd(V.w.pos, Vec(0, 1.2, 0))
	local blocked = d <= 2.4 and not SqPerceive.clearNear(eye, VecAdd(o.fire, Vec(0, 0.2, 0)), nil, 0.8)   -- (a hit on the burning thing itself counts)
	if blocked then o.blockedT = now + 5 end
	if d > 2.4 then blocked = blocked or now < (o.blockedT or 0) end     -- (held a while: no flipping at the edge)
	if d > 2.4 or blocked then
		V.spraying = false
		-- blocked (a wall between them, though near): closer, round by the door if need be
		local arrive = blocked and 0.9 or 1.9
		if o.phase ~= "approach" or o.arrive ~= arrive or not o.goal or VecLength(VecSub(o.goal, o.fire)) > 1
			or (V.w.state ~= "walking" and V.w.state ~= "planning" and now > (o.retryT or 0)) then
			o.phase, o.arrive, o.retryT = "approach", arrive, now + 2
			o.goal = VecCopy(o.fire)
			SqNav.goTo(V.w, o.fire, {speed = SQ_CFG.runSpeed, arrive = arrive, keepAway = blocked and 0.4 or 1.3})
		end
	else
		if V.w.state == "walking" then SqNav.stop(V.w) end
		o.phase = "spray"
		face(V, o.fire)
		V.spraying = true
		V.sprayAt = VecCopy(o.fire)
		-- the spray: fires in a box in front of them, 0.5 s at a time
		if not o.sprayT or now > o.sprayT then
			o.sprayT = now + 0.5
			local r = SQ_CFG.sprayRadius
			pcall(RemoveAabbFires, VecSub(o.fire, Vec(r, r, r)), VecAdd(o.fire, Vec(r, r, r)))
		end
	end
end

-- the reflex: too close to flames -> a few steps back (not while fighting the fire)
function SqLife.fireReflex(V)
	if not V.alive or V.asleep then return end
	local o = V.override
	if o and (o.kind == "fire" or o.kind == "fetch" or o.kind == "flee") then return end
	local fp = SqLife.nearestFire(V.w.pos, 3)
	if fp then
		SqLife.setOverride(V, {kind = "flee", from = fp, dist = 6, untilT = GetTime() + 8})
		return fp
	end
end

-- ---------------------------------------------------------------- for the state text
function SqLife.doingText(V)
	if not V.alive then return "dead" end
	if V.downed then return "lying collapsed on the ground" end
	if V.asleep then return "asleep at the camp" end
	local o = V.override
	if o then
		if o.kind == "fire" then return o.phase == "spray" and "spraying the fire with an extinguisher" or "running to the fire with an extinguisher" end
		if o.kind == "fetch" then return "running to fetch the fire extinguisher from " .. (o.place and o.place.name or "nearby") end
		if o.kind == "flee" then return o.fallBack and "falling back" or "running away" end
		if o.kind == "tend" then return V.tending and ("kneeling by " .. (o.who or "someone") .. ", bandaging their wounds") or ("hurrying to bandage " .. (o.who or "someone")) end
		if o.kind == "follow" then return (o.chase and "chasing " or "following ") .. (o.who or "someone") end
		if o.kind == "fight" then return "fighting " .. (o.who or "someone") end
		if o.kind == "stay" then return "waiting here, as you decided" end
		if o.kind == "goto" and o.activity then
			local where = o.place and o.place.name or "somewhere"
			return (o.phase == "there" and "" or "on the way to ") .. (o.label or "busy") .. (o.phase == "there" and (" (" .. where .. ")") or (", at " .. where))
		end
		if o.kind == "goto" then return (o.phase == "there" and "at " or "walking to ") .. (o.label or "somewhere") end
	end
	if V.fight then
		local g = SqCombat.weaponName(V) or "your weapon"
		return (V.fight.aim and ("firing " .. g .. " at ") or "going after ") .. (V.fight.T.name or "a target")
	end
	if V.mode == "engaged" then return "talking" end
	local plan = V.plan
	if not plan then return "standing about" end
	if V.mode == "go" then return "on the way: " .. plan.label end
	if V.posture == "sit" then return plan.label .. ", sitting" end
	return plan.label
end
