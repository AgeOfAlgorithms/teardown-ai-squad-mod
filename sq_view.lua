-- AI Squad: every machine draws the soldiers as the game's own player characters, each with their weapon (the game's
-- own tool models, held with both hands by IK; shots: the game's gun sounds, a muzzle flash, a tracer, an impact).
-- Forked from the Villagers mod's view: every machine draws the villagers as the game's own player characters (data/prefab/player/*.xml,
-- spawned per machine like the game's playerbody.lua; seen working in the probe, Frustrum 2026-11-14: 54-65
-- entities each with an animator, 39 clips, no walk clip), posed from shared.sq with the game's clips.
-- (no #version line: included by main.lua)

SqView = {list = {}, lastN = -1}

local VV = SqView
local LAYER = 32

local function spawnChar(char, pos)
	local path = "player/player_" .. (char or "sven_lagom") .. ".xml"
	local ok, ents = pcall(Spawn, path, Transform(pos))
	if not ok or type(ents) ~= "table" or #ents == 0 then
		ok, ents = pcall(Spawn, "player/player_sven_lagom.xml", Transform(pos))
		if not ok or type(ents) ~= "table" then return nil end
	end
	local c = {ents = ents, anim = 0, shapes = {}}
	for _, e in ipairs(ents) do
		local t = GetEntityType(e)
		if t == "animator" then c.anim = e
		elseif t == "shape" then
			c.shapes[#c.shapes + 1] = e
			SetShapeCollisionFilter(e, LAYER, 0)               -- (players, bullets and our rays pass through)
		end
	end
	return c
end

local function deleteChar(c)
	for _, e in ipairs(c.ents or {}) do if IsHandleValid(e) then Delete(e) end end
	if c.ext and IsHandleValid(c.ext) then Delete(c.ext) end
	if c.gun and IsHandleValid(c.gun) then Delete(c.gun) end
	if c.key then ClearKey("inventory.npc." .. c.key) end
end

-- ---------------------------------------------------------------- weapons
local SND_N = {gun = 8, rifle = 4, shotgun = 7, launcher = 6}
local sounds = {}
local function shotSound(name)
	if not sounds[name] then
		sounds[name] = {}
		for i = 0, (SND_N[name] or 1) - 1 do
			local ok, h = pcall(LoadSound, "tools/" .. name .. i .. ".ogg")
			if ok and h then sounds[name][#sounds[name] + 1] = h end
		end
	end
	local l = sounds[name]
	return #l > 0 and l[math.random(#l)] or nil
end

-- the weapon's body (a client copy of the game's tool model), spawned when the soldier's weapon changes
local function gunBody(c, id)
	if c.gunId == id and c.gun and IsHandleValid(c.gun) then return c.gun end
	if c.gun and IsHandleValid(c.gun) then Delete(c.gun) end
	c.gun, c.gunId = nil, id
	local w = SQ_WEAPONS and SQ_WEAPONS[id]
	if not w then return nil end
	local vp = w.voxPos or Vec(0, 0, 0)
	local xml = string.format("<body><vox file='tool/%s.vox' pos='%.3f %.3f %.3f' scale='%.2f'%s/></body>", w.tool, vp[1], vp[2], vp[3], w.scale or 0.5,
		w.object and (" object='" .. w.object .. "'") or "")
	local ok, ents = pcall(Spawn, xml, Transform(c.pos), true)
	if ok and type(ents) == "table" then
		for _, h in ipairs(ents) do
			if GetEntityType(h) == "body" then c.gun = h end
			if GetEntityType(h) == "shape" then SetShapeCollisionFilter(h, LAYER, 0) end
		end
	end
	return c.gun
end

-- where the weapon is this frame (tool space: forward is -z, the right hand's grip near the origin): shouldered and
-- pointing at the aim point in a fight, else carried low across the body. nil: no weapon in the hands (asleep, sitting,
-- down, dead, spraying a fire)
local function gunTransform(c, post)
	if post ~= "stand" and post ~= "walk" and post ~= "run" then return nil end
	if c.e.ext and c.e.post == "spray" then return nil end
	local fwd = VecNormalize(Vec(c.fx or 0, 0, c.fz or 1))
	local right = Vec(-fwd[3], 0, fwd[1])
	if c.e.gx then
		local at = VecAdd(c.pos, VecAdd(Vec(0, 1.36, 0), VecAdd(VecScale(right, 0.14), VecScale(fwd, 0.22))))
		local aim = Vec(c.e.gx, c.e.gy, c.e.gz)
		-- (a kick back after each shot)
		local kick = math.max(0, 1 - (GetTime() - (c.shotT or -1)) / 0.12)
		local dir = VecNormalize(VecSub(aim, at))
		at = VecAdd(at, VecScale(dir, -0.05 * kick))
		return Transform(at, QuatLookAt(at, VecAdd(at, VecAdd(dir, Vec(0, 0.03 * kick, 0))))), true
	end
	local at = VecAdd(c.pos, VecAdd(Vec(0, 1.08, 0), VecAdd(VecScale(right, 0.16), VecScale(fwd, 0.2))))
	local dir = VecNormalize(VecAdd(fwd, VecAdd(Vec(0, -0.55, 0), VecScale(right, -0.35))))
	return Transform(at, QuatLookAt(at, VecAdd(at, dir))), false
end

local function fireEffects(c, n)
	local w = SQ_WEAPONS and SQ_WEAPONS[c.e.gun or "rifle"]
	if not w or not c.gunT then return end
	local muzzle = TransformToParentPoint(c.gunT, w.muzzle)
	local h = shotSound(w.snd or "rifle")
	if h then pcall(PlaySound, h, muzzle, 0.9, false, 0.95 + math.random() * 0.1) end
	pcall(PointLight, muzzle, 1, 0.75, 0.4, 3)
	ParticleReset()
	ParticleType("plain")
	ParticleColor(1, 0.8, 0.4, 0.5, 0.4, 0.3)
	ParticleRadius(0.07, 0.01)
	ParticleAlpha(0.9, 0)
	ParticleGravity(0)
	ParticleEmissive(4, 0)
	local dir = TransformToParentVec(c.gunT, Vec(0, 0, -1))
	for i = 1, 4 do SpawnParticle(muzzle, VecScale(VecAdd(dir, Vec((math.random() - 0.5) * 0.5, (math.random() - 0.5) * 0.5, (math.random() - 0.5) * 0.5)), 4), 0.06) end
	ParticleReset()
	ParticleType("smoke")
	ParticleColor(0.7, 0.7, 0.7)
	ParticleRadius(0.04, 0.16)
	ParticleAlpha(0.35, 0)
	ParticleGravity(0.4)
	SpawnParticle(muzzle, VecScale(dir, 0.8), 0.7)
	c.shotT = GetTime()
	if c.e.sx and c.e.shotKind ~= "rocket" then
		local to = Vec(c.e.sx, c.e.sy, c.e.sz)
		c.tracer = {from = muzzle, to = to, t = GetTime()}
		-- the impact: a puff where it stopped
		ParticleReset()
		ParticleType("smoke")
		ParticleColor(0.6, 0.57, 0.5)
		ParticleRadius(0.05, 0.22)
		ParticleAlpha(0.6, 0)
		ParticleGravity(-1)
		for i = 1, 2 do SpawnParticle(to, Vec((math.random() - 0.5) * 1.5, math.random() * 1.2, (math.random() - 0.5) * 1.5), 0.5) end
	end
end

local function yawRot(fx, fz)
	local f = Vec(fx, 0, fz)
	if VecLength(f) < 0.01 then f = Vec(0, 0, -1) end
	-- a look rotation (its -z toward f), then the player model's 180 degree offset (as player_locomotion.lua)
	return QuatRotateQuat(QuatLookAt(Vec(0, 0, 0), f), QuatEuler(0, 180, 0))
end

function SqView.init() end

-- (the user, 2026-11-14: "when they're hurt (low health), blood should show")
function SqView.blood(pos, n, speed)
	ParticleReset()
	ParticleType("plain")
	ParticleColor(0.45, 0.02, 0.02, 0.25, 0.0, 0.0)
	ParticleRadius(0.03, 0.015)
	ParticleAlpha(1, 0.9)
	ParticleGravity(-10)
	ParticleDrag(0.05)
	ParticleCollide(1)
	ParticleSticky(1)
	for i = 1, n do
		local v = Vec((math.random() - 0.5) * speed, math.random() * speed * 0.6, (math.random() - 0.5) * speed)
		SpawnParticle(pos, v, 2.5 + math.random())
	end
end

-- seen from this machine's camera: a clear line to the point (our models and hitboxes don't count)
local function seenFromCamera(p)
	local cam = GetCameraTransform().pos
	local d = VecSub(p, cam)
	local L = VecLength(d)
	if L < 0.5 then return true end
	QueryCollisionMask(255 - 32 - 64)
	local hit = QueryRaycast(cam, VecScale(d, 1 / L), L - 0.35)
	return not hit
end

function SqView.tick(dt)
	local s = shared.sq
	if not s or not s.d then return end
	if s.n == VV.lastN then return end
	VV.lastN = s.n
	local seen = {}
	for _, e in ipairs(s.d) do
		seen[e.id] = true
		local c = VV.list[e.id]
		local target = Vec(e.x, e.y, e.z)
		if not c then
			c = spawnChar(e.char, target)
			if c then
				c.pos, c.fx, c.fz = VecCopy(target), e.fx, e.fz
				c.k = e.k
				VV.list[e.id] = c
			end
		end
		if c then
			c.target = target
			c.tfx, c.tfz = e.fx, e.fz
			c.post, c.spd, c.talk, c.e = e.post, e.spd or 0, e.talk, e
			c.name, c.hp = e.name, e.hp or 100
			if c.hitN == nil then c.hitN = e.hitN or 0 end
			if (e.hitN or 0) ~= c.hitN then
				c.hitN = e.hitN or 0
				if e.bx then SqView.blood(Vec(e.bx, e.by, e.bz), 18, 4) end
			end
			if c.shotN == nil then c.shotN = e.shotN or 0 end
			if (e.shotN or 0) ~= c.shotN then
				c.shotsDue = math.min(3, (c.shotsDue or 0) + math.max(1, (e.shotN or 0) - c.shotN))
				c.shotN = e.shotN or 0
			end
			c.key = "sq_" .. e.id
		end
	end
	for id, c in pairs(VV.list) do
		if not seen[id] then deleteChar(c); VV.list[id] = nil end
	end
end

-- the extinguisher in the right hand, and its spray
local function extinguisher(c, on, aim, dt)
	if on and not (c.ext and IsHandleValid(c.ext)) then
		local ok, ents = pcall(Spawn, "<body><vox file='tool/extinguisher.vox' scale='0.5'/></body>", Transform(c.pos), true)
		if ok and type(ents) == "table" then
			for _, h in ipairs(ents) do
				if GetEntityType(h) == "body" then c.ext = h end
				if GetEntityType(h) == "shape" then SetShapeCollisionFilter(h, LAYER, 0) end
			end
		end
	elseif not on and c.ext then
		if IsHandleValid(c.ext) then Delete(c.ext) end
		c.ext = nil
	end
	if not (c.ext and c.anim ~= 0) then return end
	local okb, hand = pcall(GetBoneWorldTransform, c.anim, "hand_r")
	if not okb or not hand then hand = Transform(VecAdd(c.pos, Vec(0, 1.0, 0)), Quat()) end
	local dir = aim and VecNormalize(VecSub(aim, hand.pos)) or QuatRotateVec(yawRot(c.fx, c.fz), Vec(0, 0, 1))
	SetBodyTransform(c.ext, Transform(hand.pos, QuatLookAt(hand.pos, VecAdd(hand.pos, dir))))
	if aim then
		-- a thick white cloud from the nozzle to the fire, and the game's own extinguisher hiss
		ParticleReset()
		ParticleType("smoke")
		ParticleColor(0.96, 0.96, 0.98)
		ParticleRadius(0.1, 0.7)
		ParticleAlpha(0.9, 0)
		ParticleGravity(-0.4)
		ParticleDrag(0.25)
		ParticleCollide(1)
		-- (by time, not by frame: about 300 a second at any frame rate)
		c.sprayAcc = (c.sprayAcc or 0) + 300 * math.min(dt or 0.016, 0.05)
		local n = math.floor(c.sprayAcc)
		c.sprayAcc = c.sprayAcc - n
		for i = 1, n do
			local v = VecScale(VecAdd(dir, Vec((math.random() - 0.5) * 0.3, (math.random() - 0.5) * 0.22, (math.random() - 0.5) * 0.3)), 8 + math.random() * 3)
			SpawnParticle(VecAdd(hand.pos, VecScale(dir, 0.3)), v, 1.1)
		end
		if VV.sprayLoop == nil then
			local okl, h = pcall(LoadLoop, "snd/tools/extinguisher-loop.ogg")
			VV.sprayLoop = okl and h or false
		end
		if VV.sprayLoop then pcall(PlayLoop, VV.sprayLoop, hand.pos, 0.7) end
	end
end

local function pose(c, dt)
	local a = c.anim
	if a == 0 or not c.target then return end
	local post = c.post or "stand"
	-- smooth toward the host's state (it publishes 15 times a second)
	local rate = 10
	if post == "lie" or post == "sit" or post == "dead" then rate = 30 end
	local k = math.min(1, dt * rate)
	c.pos = VecLerp(c.pos, c.target, k)
	local yk = math.min(1, dt * 8)
	c.fx = c.fx + (c.tfx - c.fx) * yk
	c.fz = c.fz + (c.tfz - c.fz) * yk
	if post == "dead" or post == "rag" then
		if c.gun then
			if IsHandleValid(c.gun) then Delete(c.gun) end
			c.gun, c.gunId, c.gunT = nil, nil, nil
		end
		if not c.ragdoll then
			c.ragdoll = true
			-- (limp: the body parts collide with the world - not with other villagers, hitboxes or players, whose mask
			--  leaves layer 32 out - else the ragdoll falls through the floor; mask 0 again when it stands up)
			for _, s in ipairs(c.shapes or {}) do if IsHandleValid(s) then SetShapeCollisionFilter(s, LAYER, 255 - LAYER - 64) end end
			pcall(MakeRagdoll, a)
		end
		-- (a car hit: the limp body flung with the car's speed, once per hit)
		if post == "rag" and c.e and c.e.ragN and c.ragN ~= c.e.ragN then
			c.ragN = c.e.ragN
			local v = Vec(c.e.rvx or 0, c.e.rvy or 0, c.e.rvz or 0)
			for _, h in ipairs(c.ents or {}) do
				if IsHandleValid(h) and GetEntityType(h) == "body" then pcall(SetBodyVelocity, h, v) end
			end
		end
		return
	elseif c.ragdoll then
		c.ragdoll = false
		pcall(UnRagdoll, a, 0.5)
		for _, s in ipairs(c.shapes or {}) do if IsHandleValid(s) then SetShapeCollisionFilter(s, LAYER, 0) end end
	end
	local rot = yawRot(c.fx, c.fz)
	local pos = VecCopy(c.pos)
	if post == "lie" then
		local h = Vec(c.e.hx or 0, 0, c.e.hz or 1)
		if VecLength(h) < 0.1 then h = Vec(0, 0, 1) end
		h = VecNormalize(h)
		-- on the back (the standing model turned -90 about x: head toward -z, face up), head toward the bed's head end;
		-- the root (feet) half a body short of the middle
		rot = QuatRotateQuat(QuatLookAt(Vec(0, 0, 0), h), QuatEuler(-90, 0, 0))
		pos = VecAdd(VecSub(pos, VecScale(h, 0.9)), Vec(0, 0.12, 0))
		SetAnimatorTransform(a, Transform(pos, rot))
		PlayAnimationLoop(a, "idle_1", 1)
	elseif post == "sit" then
		-- as the game seats a driver: the seat point minus the pelvis' bind offset (player_locomotion.lua)
		local at = Transform(pos, rot)
		local okp, pel = pcall(GetBoneBindPoseTransform, a, "pelvis")
		if okp and pel then at.pos = VecSub(pos, TransformToParentVec(at, pel.pos)) end
		SetAnimatorTransform(a, at)
		PlayAnimationFrame(a, "ik_pose_drive", 0, 1)
	elseif post == "kneel" then
		-- bandaging: crouched by the patient, the right hand working at their chest
		SetAnimatorTransform(a, Transform(pos, rot))
		PlayAnimationLoop(a, "crouch_idle", 1)
		PlayAnimationInstances(a)
		if c.e.tx then
			local t = GetTime()
			local tgt = Vec(c.e.tx + math.sin(t * 3.1) * 0.06, c.e.ty + math.sin(t * 4.7) * 0.05, c.e.tz + math.cos(t * 3.1) * 0.06)
			pcall(SetAnimatorTransformIK, a, "shoulder_r", "hand_r", Transform(tgt), 0.9, 0.5, false, true)
			pcall(SetAnimatorTransformIK, a, "shoulder_l", "hand_l", Transform(VecAdd(tgt, Vec(0.12, -0.05, 0.08))), 0.7, 0.5, false, true)
			if math.random() < dt * 0.8 then
				ParticleReset(); ParticleColor(0.95, 0.93, 0.88); ParticleRadius(0.02); ParticleGravity(-3)
				SpawnParticle(tgt, Vec(0, 0.3, 0), 0.6)
			end
		end
		return
	else
		-- (the user, 2026-11-21: "a simple one would be great") blinded by a flash-bang: hunched over, swaying and
		-- stumbling about on the spot, both hands at the eyes (IK after the clips, below)
		local blind = c.e.blind and post == "stand"
		if blind then
			local t = GetTime() + (c.k or 0) * 1.7
			local side = VecNormalize(Vec(-(c.fz or 1), 0, c.fx or 0))
			pos = VecAdd(pos, VecScale(side, math.sin(t * 1.3) * 0.09 + math.sin(t * 3.1) * 0.03))
			rot = QuatRotateQuat(rot, QuatEuler(math.sin(t * 2.2) * 4, math.sin(t * 1.7) * 22, math.sin(t * 1.3) * 6))
		end
		SetAnimatorTransform(a, Transform(pos, rot))
		PlayAnimationLoop(a, "idle_1", 1)
		-- shoved: a stagger (the landing clip, half weight)
		if c.e.stag then PlayAnimationLoop(a, "jump_land", 0.6) end
		if blind then
			BeginAnimationGroup(a, 0.45)
			PlayAnimationLoop(a, "crouch_idle", 1)
			EndAnimationGroup(a)
		end
		-- weak: bent over, half crouched (the user: "they should look weak")
		if (c.hp or 100) < 45 then
			BeginAnimationGroup(a, 0.5)
			PlayAnimationLoop(a, "crouch_idle", 1)
			EndAnimationGroup(a)
		end
		local spd = c.spd or 0
		if post == "walk" or post == "run" then
			-- no walk clip: the run clip, weighted down and slowed so the feet match the ground speed
			-- (the game: weight = speed / 7, clip speed 1.6 -> 7 m/s at weight 1)
			local w = post == "run" and math.max(0.5, math.min(1, spd / 7)) or math.max(0.3, math.min(0.6, spd / 3.2))
			local cs = 1.6 * spd / (7 * w)
			SetAnimationClipSpeed(a, "run_fwd", math.max(0.3, cs))
			BeginAnimationGroup(a, w)
			PlayAnimationLoop(a, "run_fwd", 1)
			EndAnimationGroup(a)
		end
		-- a punch: the right arm thrown at the target (IK), the body leaning in
		if c.e.strike and c.e.kx then
			pcall(SetAnimatorTransformIK, a, "shoulder_r", "hand_r", Transform(Vec(c.e.kx, c.e.ky, c.e.kz)), 1, 0, false, true)
		end
		-- (the user, 2026-11-15: "a simple animation for fire hydrant use to let players know which villager is putting out
		-- the fire") spraying: both hands forward on the extinguisher (the right on the nozzle, the left steadying the
		-- canister), sweeping slowly across the base of the fire; the cloud and the hiss come from extinguisher()
		c.sweepAim = nil
		if post == "spray" and c.e.ax then
			local aim = Vec(c.e.ax, c.e.ay, c.e.az)
			local chest = VecAdd(c.pos, Vec(0, 1.15, 0))
			local dir = VecSub(aim, chest)
			dir = VecNormalize(Vec(dir[1], math.max(-0.6, math.min(0.3, dir[2])), dir[3]))
			local side = VecNormalize(Vec(-dir[3], 0, dir[1]))
			local sw = math.sin(GetTime() * 2.3 + (c.k or 0)) * 0.22
			local hand = VecAdd(VecAdd(chest, VecScale(dir, 0.45)), VecAdd(VecScale(side, sw * 0.4), Vec(0, -0.08, 0)))
			c.sprayIK = {hand, VecAdd(VecSub(hand, VecScale(dir, 0.22)), VecAdd(VecScale(side, -0.14), Vec(0, -0.18, 0)))}
			c.sweepAim = VecAdd(aim, VecScale(side, sw * 3))
		else
			c.sprayIK = nil
		end
	end
	PlayAnimationInstances(a)
	if c.e.blind and post == "stand" then
		local okh, head = pcall(GetBoneWorldTransform, a, "head")
		if okh and head and head.pos then
			local fwd = VecNormalize(Vec(c.fx or 0, 0, c.fz or 1))
			local side = Vec(-fwd[3], 0, fwd[1])
			local eyes = VecAdd(head.pos, VecAdd(VecScale(fwd, 0.16), Vec(0, 0.06, 0)))
			pcall(SetAnimatorTransformIK, a, "shoulder_r", "hand_r", Transform(VecAdd(eyes, VecScale(side, -0.05))), 1, 0.5, false, true)
			pcall(SetAnimatorTransformIK, a, "shoulder_l", "hand_l", Transform(VecAdd(eyes, VecScale(side, 0.05))), 1, 0.5, false, true)
		end
	end
	-- (the arms after the clips, as bandaging does: before them the clip pose won and the extinguisher hung at the hip)
	if post == "spray" and c.sprayIK then
		pcall(SetAnimatorTransformIK, a, "shoulder_r", "hand_r", Transform(c.sprayIK[1]), 1, 0.4, false, true)
		pcall(SetAnimatorTransformIK, a, "shoulder_l", "hand_l", Transform(c.sprayIK[2]), 0.9, 0.4, false, true)
	end
	-- the weapon: placed from the body's own position and heading, then both hands onto its grips
	local gt, aiming = gunTransform(c, post)
	local w = SQ_WEAPONS and SQ_WEAPONS[c.e.gun or "rifle"]
	if gt and w then
		local g = gunBody(c, c.e.gun or "rifle")
		if g then
			SetBodyTransform(g, gt)
			c.gunT = gt
			pcall(SetAnimatorTransformIK, a, "shoulder_r", "hand_r", Transform(TransformToParentPoint(gt, w.rh)), 1, 0.4, false, true)
			if w.lh then pcall(SetAnimatorTransformIK, a, "shoulder_l", "hand_l", Transform(TransformToParentPoint(gt, w.lh)), 1, 0.4, false, true) end
		end
	elseif c.gun then
		if IsHandleValid(c.gun) then Delete(c.gun) end
		c.gun, c.gunId, c.gunT = nil, nil, nil
	end
	if (c.shotsDue or 0) > 0 and GetTime() - (c.shotT or -1) > 0.07 then
		c.shotsDue = c.shotsDue - 1
		if c.gunT then fireEffects(c) end
	end
	extinguisher(c, c.e.ext and (post == "spray" or post == "run" or post == "walk" or post == "stand"),
		post == "spray" and (c.sweepAim or (c.e.ax and Vec(c.e.ax, c.e.ay, c.e.az))) or nil, dt)
end

function SqView.postUpdate(dt)
	for _, c in pairs(VV.list) do
		pose(c, dt)
		-- bleeding: a drop now and then from the badly hurt (alive)
		if c.post ~= "dead" and (c.hp or 100) < 45 and c.pos and math.random() < dt * 2.5 then
			local at = c.post == "lie" and VecAdd(c.pos, Vec(0, 0.25, 0)) or VecAdd(c.pos, Vec(0, 1.0, 0))
			SqView.blood(at, 1, 0.4)
		end
	end
end

function SqView.wear(c)
	if c.post == "dead" and c.e.strip then return "none" end  -- (stripped by a player: the kit lies round them)
	local resting = c.post == "sit" or c.post == "lie"
	return table.concat(SqWear(c.e.id, resting), " ")
end

-- tracers: a bright line for a blink, from the muzzle to where the round stopped
function SqView.render(dt)
	local now = GetTime()
	for _, c in pairs(VV.list) do
		local t = c.tracer
		if t then
			local age = now - t.t
			if age > 0.07 then c.tracer = nil
			else
				local d = VecSub(t.to, t.from)
				local L = VecLength(d)
				if L > 2 then
					local dir = VecScale(d, 1 / L)
					local a0 = math.min(L - 1, 1 + age * 400)
					local a1 = math.min(L, a0 + 9)
					pcall(DrawLine, VecAdd(t.from, VecScale(dir, a0)), VecAdd(t.from, VecScale(dir, a1)), 1, 0.9, 0.6, 0.8)
				end
			end
		end
	end
	-- for the clothing packs' NPC dressing (the Inventory's wear engine): which animator is which soldier, here
	if now > (VV.npcT or 0) then
		VV.npcT = now + 0.5
		local keys = {}
		for id, c in pairs(VV.list) do
			if c.anim ~= 0 and c.key then
				keys[#keys + 1] = c.key
				local b = "inventory.npc." .. c.key .. "."
				if GetInt(b .. "anim") ~= c.anim then SetInt(b .. "anim", c.anim) end
				if GetString(b .. "char") ~= (c.e.char or "") then SetString(b .. "char", c.e.char or "") end
				local wear = SqView.wear and SqView.wear(c) or ""
				if GetString(b .. "wear") ~= wear then SetString(b .. "wear", wear) end
			end
		end
		table.sort(keys)
		local l = table.concat(keys, " ")
		if l ~= (VV.npcList or "") then
			-- (other NPC mods may be on the list too: ours are the sq_ ones)
			local rest = {}
			for k in GetString("inventory.npc.list"):gmatch("%S+") do if k:sub(1, 3) ~= "sq_" then rest[#rest + 1] = k end end
			for _, k in ipairs(keys) do rest[#rest + 1] = k end
			SetString("inventory.npc.list", table.concat(rest, " "))
			VV.npcList = l
		end
	end
end

-- (the user, 2026-11-14: "names on the top of their heads (only when they're in line of sight)"; "I shouldn't be able
-- to see the sleeping symbols through walls") a name and, when hurt, a health bar over each villager this machine's
-- camera can see; "z z" over sleepers likewise
-- the dead soldier in gear this machine's player can strip: within reach of the body (where its ragdoll lies here)
-- and looked at -> the soldier's view entry and that place
function SqView.stripTarget()
	local me = GetLocalPlayer()
	if not me or GetPlayerHealth(me) <= 0 or GetBool("inventory.screenopen") then return nil end
	local cam = GetCameraTransform()
	local fwd = TransformToParentVec(cam, Vec(0, 0, -1))
	local pp = GetPlayerTransform(me).pos
	local best, bd, bat = nil, 2.6, nil
	for _, c in pairs(VV.list) do
		if c.post == "dead" and c.e and c.e.kit and c.anim ~= 0 then
			local at = c.pos
			local okb, b = pcall(GetBoneBody, c.anim, "pelvis")
			if okb and b and b ~= 0 and IsHandleValid(b) then at = GetBodyTransform(b).pos end
			local d = VecLength(VecSub(at, pp))
			local to = VecSub(at, cam.pos)
			if d < bd and VecLength(to) > 0.01 and VecDot(VecNormalize(to), fwd) > 0.6 then best, bd, bat = c, d, at end
		end
	end
	return best, bat
end

function SqView.stripTick()
	local c, at = SqView.stripTarget()
	VV.strip = c and {c = c, at = at} or nil
	if c and InputPressed("interact") then ServerCall("server.sqStrip", GetLocalPlayer(), c.e.id, at[1], at[2], at[3]) end
end

function SqView.draw()
	if VV.strip and VV.strip.c.e then
		-- "Strip" by the body, as the game's own interact hints sit: a small label at it
		local x, y, d = UiWorldToPixel(VecAdd(VV.strip.at, Vec(0, 0.35, 0)))
		if d and d > 0 then
			UiPush()
			UiTranslate(x, y); UiAlign("center middle"); UiFont("bold.ttf", 24)
			local label = (LastInputDevice() == 2 and "" or "[E]  ") .. "Strip " .. ((VV.strip.c.e.rank and (VV.strip.c.e.rank .. " ") or "") .. (VV.strip.c.e.name or ""))
			local w = UiGetTextSize(label)
			UiColor(0, 0, 0, 0.55); UiRect(w + 28, 38)
			UiColor(1, 1, 1, 1); UiText(label)
			UiPop()
		end
	end
	-- (the user, 2026-11-15: "villager names should not draw over inventory UI") another mod's full-screen UI is open
	-- on this machine: the Inventory's screen (inventory.screenopen, set by that mod on its own machine)
	if GetBool("inventory.screenopen") then return end
	local cam = GetCameraTransform().pos
	local t = GetTime()
	for _, c in pairs(VV.list) do
		if c.pos and c.post ~= "dead" then
			local up = (c.post == "lie" and 0.75) or (c.post == "sit" and 1.35) or (c.post == "kneel" and 1.35) or 2.05
			local head = VecAdd(c.pos, Vec(0, up, 0))
			local dist = VecLength(VecSub(head, cam))
			if dist < SQ_CFG.nameRange and seenFromCamera(VecSub(head, Vec(0, 0.25, 0))) then
				local x, y, d = UiWorldToPixel(head)
				if d and d > 0 then
					local a = math.max(0.25, math.min(1, (SQ_CFG.nameRange - dist) / 8))
					UiPush()
					UiTranslate(x, y)
					UiAlign("center bottom")
					UiFont("bold.ttf", 22)
					UiColor(0, 0, 0, 0.6 * a)
					local tag = (c.e and c.e.rank and (c.e.rank .. " ") or "") .. (c.name or "?")
					UiTranslate(1, 1); UiText(tag); UiTranslate(-1, -1)
					if c.e and c.e.team == "red" then UiColor(1, 0.6, 0.55, a) else UiColor(0.82, 0.95, 0.78, a) end
					UiText(tag)
					local fz = shared.sq and shared.sq.frozen
					if fz then                                      -- (frozen without the AI: why, over every head)
						UiPush()
						UiTranslate(0, -24)
						UiFont("bold.ttf", 18)
						local msg = fz == "budget" and "Koetama's AI budget ran out" or fz == "nochat" and "Proximity Comms mod is not enabled"
							or fz == "oldchat" and "Proximity Comms mod needs an update" or "Koetama not detected"
						UiColor(0, 0, 0, 0.6 * a); UiTranslate(1, 1); UiText(msg); UiTranslate(-1, -1)
						UiColor(1, 0.55, 0.3, a); UiText(msg)
						UiPop()
					end
					if (c.hp or 100) < 100 then
						UiTranslate(0, 6)
						UiAlign("center top")
						UiColor(0, 0, 0, 0.6 * a)
						UiRect(64, 7)
						UiAlign("left top")
						UiTranslate(-31, 1)
						local f = math.max(0, (c.hp or 0) / 100)
						UiColor(1 - f, 0.15 + 0.7 * f, 0.15, a)
						UiRect(62 * f, 5)
					end
					UiPop()
					if (c.post == "lie" or (c.e and c.e.sleep)) and dist < 18 then
						local zp = VecAdd(c.pos, Vec(0, 0.95 + (t * 0.4 + (c.k or 0) * 0.3) % 0.6, 0))
						local zx, zy, zd = UiWorldToPixel(zp)
						if zd and zd > 0 then
							UiPush(); UiTranslate(zx + 30, zy); UiAlign("center middle"); UiFont("bold.ttf", 22)
							UiColor(1, 1, 1, 0.75); UiText(c.e and c.e.down and "..." or "z z"); UiPop()
						end
					end
				end
			end
		end
	end
end
