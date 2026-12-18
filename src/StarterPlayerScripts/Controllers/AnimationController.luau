--!strict
-- Procedural animation system, run on every client for every R15 character.
--
-- How it works
--   Roblox's default animations still play underneath. Each frame, after the Animator has written
--   each joint's Transform (PreSimulation), we blend our own pose over it per joint, then write the
--   result again just before rendering (PreRender) so nothing overwrites it in between.
--   Joints can be Motor6D (classic rigs) or AnimationConstraint (Roblox's newer joint system).
--   Every joint angle and blend weight is driven by a damped spring, not a lerp, so poses arrive with
--   anticipation, slight overshoot and follow-through instead of snapping.
--   On top of the pose sit additive layers: lean with speed, banking into turns, torso inertia from
--   acceleration, breathing when idle, landing squash, hit stagger, slope alignment while sliding,
--   and the whole-body rotations for flips, cartwheels, rolls and the Wind corkscrew.
--   IKControl puts hands on walls and ledges, feet on uneven ground, heads on the nearest threat,
--   and IT's hand out toward the runner it is about to tag.
--
-- Poses come from MovementController for you and from character attributes (Flow / FlowSide /
-- FlowSeq, set by the server) for everyone else. Air, landing, roll, hit and flinch reactions are
-- worked out locally from each character's velocity, so they cost no network traffic.
--
-- Joint axes (R15, C0 unrotated): +X swings a limb forward / leans the body back,
-- +Z swings a limb toward the character's right / leans the body to its left.
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local TweenService = game:GetService("TweenService")
local Debris = game:GetService("Debris")

local Config = require(ReplicatedStorage.Shared.Config)
local Movement = require(script.Parent.MovementController)
local MV = Config.Movement

local player = Players.LocalPlayer
local AnimationController = {}

local JOINTS = {
	Root = "LowerTorso", Waist = "UpperTorso", Neck = "Head",
	LeftShoulder = "LeftUpperArm", RightShoulder = "RightUpperArm",
	LeftElbow = "LeftLowerArm", RightElbow = "RightLowerArm",
	LeftHip = "LeftUpperLeg", RightHip = "RightUpperLeg",
	LeftKnee = "LeftLowerLeg", RightKnee = "RightLowerLeg",
}
local GHOST_PARTS = {
	"UpperTorso", "LowerTorso", "LeftUpperArm", "LeftLowerArm", "RightUpperArm", "RightLowerArm",
	"LeftUpperLeg", "LeftLowerLeg", "RightUpperLeg", "RightLowerLeg",
}

type Angles = { [string]: Vector3 }
type Target = { j: Angles, weight: number, pos: Vector3, freq: number, damp: number }
type JointState = { motor: any, ang: Vector3, angV: Vector3, w: number, wV: number, base: CFrame, out: CFrame? }
type IKEntry = { ctl: IKControl, target: Attachment, w: number }

local rigs: { [Model]: any } = {}

-- helpers ----------------------------------------------------------------------------------
local function V(x: number, y: number?, z: number?): Vector3
	return Vector3.new(x, y or 0, z or 0)
end

local function rot(a: Vector3): CFrame
	return CFrame.Angles(math.rad(a.X), math.rad(a.Y), math.rad(a.Z))
end

local function flat(v: Vector3): Vector3
	return Vector3.new(v.X, 0, v.Z)
end

-- Damped spring step. damp < 1 overshoots a little (follow-through), damp = 1 settles without overshoot.
local function spring(x: any, v: any, target: any, freq: number, damp: number, dt: number): (any, any)
	local f = 2 * math.pi * freq
	local a = (target - x) * (f * f) - v * (2 * damp * f)
	v += a * dt
	return x + v * dt, v
end

-- Swap left/right joints and flip the sideways axes.
local function mirror(p: Angles): Angles
	local out = {}
	for name, a in p do
		local n = name
		if name:sub(1, 4) == "Left" then
			n = "Right" .. name:sub(5)
		elseif name:sub(1, 5) == "Right" then
			n = "Left" .. name:sub(6)
		end
		out[n] = Vector3.new(a.X, -a.Y, -a.Z)
	end
	return out
end

local function T(j: Angles, weight: number, pos: Vector3, freq: number, damp: number): Target
	return { j = j, weight = weight, pos = pos, freq = freq, damp = damp }
end

local function ease(p: number): number -- ease-out for spins: fast start, soft finish
	return 1 - (1 - math.clamp(p, 0, 1)) ^ 2.2
end

-- static poses -------------------------------------------------------------------------------
-- Baseball-style power slide: hips low and turned a little sideways, lead leg straight out,
-- trail leg folded under, back hand dragging on the floor, front arm up for balance.
local SLIDE: Angles = {
	Root = V(55, 18, -6), Waist = V(-28, -12, 4), Neck = V(-22, -8, 0),
	RightHip = V(38, 0, 6), RightKnee = V(-4), -- lead leg straight
	LeftHip = V(-5, 0, -18), LeftKnee = V(-110), -- trail leg folded under
	RightShoulder = V(-35, 0, 45), RightElbow = V(10), -- hand on the floor (IK takes over when available)
	LeftShoulder = V(80, 0, -30), LeftElbow = V(55),
}
local DASH_FWD: Angles = {
	Root = V(-35), Waist = V(-10), Neck = V(25),
	LeftShoulder = V(-70, 0, -25), RightShoulder = V(-70, 0, 25), LeftElbow = V(10), RightElbow = V(10),
	LeftHip = V(35), LeftKnee = V(-60), RightHip = V(-40), RightKnee = V(-30),
}
local DODGE_RIGHT: Angles = {
	Root = V(-8, 0, -18), Waist = V(0, 0, 6), Neck = V(0, 0, 10),
	LeftHip = V(0, 0, -28), LeftKnee = V(-8), -- push-off leg extended
	RightHip = V(30, 0, 12), RightKnee = V(-55),
	LeftShoulder = V(10, 0, -55), RightShoulder = V(25, 0, 30), LeftElbow = V(25), RightElbow = V(30),
}
local DODGE_LEFT = mirror(DODGE_RIGHT)
local BACKSTEP: Angles = {
	Root = V(16), Waist = V(6), Neck = V(-10),
	LeftHip = V(-30), LeftKnee = V(-25), RightHip = V(45), RightKnee = V(-70),
	LeftShoulder = V(45, 0, -30), RightShoulder = V(45, 0, 30), LeftElbow = V(40), RightElbow = V(40),
}
local STUNNED: Angles = {
	Waist = V(-20), Neck = V(-30), LeftShoulder = V(5, 0, -8), RightShoulder = V(5, 0, 8),
	LeftKnee = V(-15), RightKnee = V(-15),
}
local STRIKE: Angles = { RightShoulder = V(100, 0, -10), RightElbow = V(5), Waist = V(0, -25, 0), LeftShoulder = V(-35, 0, -15) }
local FLAIL: Angles = {
	LeftShoulder = V(70, 0, -75), RightShoulder = V(70, 0, 75), LeftElbow = V(50), RightElbow = V(50),
	LeftKnee = V(-30), RightKnee = V(-30),
}

-- Element cast animations: anticipation (first ~22%), then the strike; springs give the recovery.
local function castPose(el: string, cp: number, hasIK: boolean): Angles
	local windup = cp < 0.22
	if el == "Frost" then -- arms overhead, then slam the ground
		return if windup then {
			Root = V(10), Neck = V(15), LeftShoulder = V(165, 0, -15), RightShoulder = V(165, 0, 15),
			LeftElbow = V(15), RightElbow = V(15), LeftHip = V(20), RightHip = V(20), LeftKnee = V(-30), RightKnee = V(-30),
		} else {
			Root = V(-28), Waist = V(-10), Neck = V(-10), LeftShoulder = V(55, 0, -35), RightShoulder = V(55, 0, 35),
			LeftElbow = V(10), RightElbow = V(10), LeftHip = V(55), RightHip = V(55), LeftKnee = V(-85), RightKnee = V(-85),
		}
	elseif el == "Wind" then -- crouch, then arms wrap in for the corkscrew
		return if windup then {
			Root = V(-12), LeftShoulder = V(-40, 0, -30), RightShoulder = V(-40, 0, 30),
			LeftHip = V(45), RightHip = V(45), LeftKnee = V(-80), RightKnee = V(-80),
		} else {
			Waist = V(5), Neck = V(20), LeftShoulder = V(70, 0, -35), RightShoulder = V(70, 0, 35),
			LeftElbow = V(125), RightElbow = V(125), LeftHip = V(8, 0, 8), RightHip = V(8, 0, -8), LeftKnee = V(-12), RightKnee = V(-12),
		}
	elseif el == "Earth" then -- knee up, stomp, rising uppercut
		return if windup then {
			Root = V(10), RightHip = V(85), RightKnee = V(-95), LeftKnee = V(-20),
			LeftShoulder = V(-30, 0, -25), RightShoulder = V(-35, 0, 25), RightElbow = V(90), LeftElbow = V(60),
		} else {
			Root = V(12), Neck = V(25), RightHip = V(-5), RightKnee = V(-10), LeftHip = V(20), LeftKnee = V(-35),
			RightShoulder = V(170, 0, 10), RightElbow = V(15), LeftShoulder = V(-40, 0, -25), LeftElbow = V(40),
		}
	end
	-- Storm: draw back, then thrust the arm through the bolt
	return if windup then {
		Waist = V(0, 35, 0), RightShoulder = V(-45, 0, 30), RightElbow = V(70), LeftShoulder = V(30, 0, -20),
	} else {
		Root = V(-15), Waist = V(0, -25, 0), RightShoulder = V(95), RightElbow = V(0), LeftShoulder = V(-35, 0, -25),
		LeftElbow = V(30), LeftHip = V(40), LeftKnee = V(-50), RightHip = V(-30), RightKnee = V(-20),
	}
end

local function targetFor(rig: any, pose: string, side: number): Target
	local s = math.sin(rig.phase)
	if pose == "Slide" then
		local p = table.clone(SLIDE)
		if rig.hasIK then p.RightShoulder, p.RightElbow = nil, nil end
		return T(p, 1, V(0, -2.2, 0), 6, 0.65)
	elseif pose == "Dash" then
		local p = if side == 1 then DODGE_RIGHT elseif side == -1 then DODGE_LEFT elseif side == 2 then BACKSTEP else DASH_FWD
		return T(p, 1, if side == 0 then Vector3.zero else V(0, -0.4, 0), 8, 0.55)
	elseif pose == "WallRun" then
		-- written for a wall on the right, mirrored for the left. Feet run along the wall while the
		-- body tilts away from it, hips shifted toward the wall, high-knee sprint, outer arm pumping.
		local c = math.cos(rig.phase)
		local p: Angles = {
			Root = V(-18, -10, 34), Waist = V(-6, 8 * s, -10), Neck = V(12, -10, -18),
			LeftHip = V(25 + 65 * s, 0, 10), LeftKnee = V(-25 - 85 * math.max(0, -s) - 20 * math.abs(c)),
			RightHip = V(25 - 65 * s, 0, 18), RightKnee = V(-25 - 85 * math.max(0, s) - 20 * math.abs(c)),
			LeftShoulder = V(-65 * s, 0, -18), LeftElbow = V(85),
		}
		if not rig.hasIK then
			p.RightShoulder, p.RightElbow = V(25, 0, 85), V(25) -- hand on the wall without IK
		end
		local dir = if side < 0 then -1 else 1
		return T(if dir < 0 then mirror(p) else p, 1, V(0.7 * dir, -0.3, 0), 10, 0.7)
	elseif pose == "Climb" then
		local p: Angles = {
			Root = V(-8), Neck = V(25),
			LeftHip = V(50 + 30 * s), LeftKnee = V(-70 - 30 * math.max(0, s)),
			RightHip = V(50 - 30 * s), RightKnee = V(-70 - 30 * math.max(0, -s)),
		}
		if not rig.hasIK then
			p.LeftShoulder, p.RightShoulder = V(150 + 20 * s, 0, -10), V(150 - 20 * s, 0, 10)
		end
		return T(p, 1, Vector3.zero, 10, 0.75)
	elseif pose == "Vault" then -- speed vault: one hand down, legs swing past the side
		local p: Angles = {
			Root = V(-10, 35, 12), Waist = V(0, -10, 0), Neck = V(0, -25, 0),
			LeftHip = V(65, 0, 25), RightHip = V(55, 0, 35), LeftKnee = V(-35), RightKnee = V(-25),
			RightShoulder = V(40, 0, 60), RightElbow = V(20),
		}
		if not rig.hasIK then p.LeftShoulder = V(30, 0, -20) end
		return T(p, 1, V(0, -0.3, 0), 9, 0.6)
	elseif pose == "Mantle" then -- both hands on the ledge, knee up onto it
		local p: Angles = {
			Root = V(-25), Waist = V(-10), Neck = V(15),
			LeftHip = V(75), LeftKnee = V(-105), RightHip = V(-5), RightKnee = V(-45),
		}
		if not rig.hasIK then
			p.LeftShoulder, p.RightShoulder, p.LeftElbow, p.RightElbow = V(70, 0, -15), V(70, 0, 15), V(50), V(50)
		end
		return T(p, 1, Vector3.zero, 8, 0.7)
	elseif pose == "Flip" or pose == "Roll" then
		local tuck = math.sin(math.clamp(rig.flipP, 0, 1) * math.pi)
		if pose == "Flip" and math.abs(side) == 1 then -- cartwheel: limbs spread wide
			return T({
				LeftShoulder = V(0, 0, -150 * tuck), RightShoulder = V(0, 0, 150 * tuck),
				LeftHip = V(0, 0, -40 * tuck), RightHip = V(0, 0, 40 * tuck), Neck = V(0, 0, -15 * tuck * side),
			}, 1, Vector3.zero, 14, 0.8)
		end
		return T({
			Waist = V(-20 * tuck), Neck = V(-25 * tuck),
			LeftHip = V(95 * tuck, 0, -10), RightHip = V(95 * tuck, 0, 10),
			LeftKnee = V(-125 * tuck), RightKnee = V(-125 * tuck),
			LeftShoulder = V(60 * tuck, 0, -20), RightShoulder = V(60 * tuck, 0, 20),
			LeftElbow = V(80 * tuck), RightElbow = V(80 * tuck),
		}, 1, Vector3.zero, 14, 0.8)
	elseif pose == "Glide" then
		local flap = math.sin(os.clock() * 3) * 6
		return T({
			Root = V(-25), Neck = V(20),
			LeftShoulder = V(0, 0, -85 - flap), RightShoulder = V(0, 0, 85 + flap), LeftElbow = V(5), RightElbow = V(5),
			LeftHip = V(-15, 0, -12), RightHip = V(-15, 0, 12), LeftKnee = V(-20), RightKnee = V(-20),
		}, 1, Vector3.zero, 3, 0.5)
	elseif pose == "Cast" then
		return T(castPose(rig.castEl, rig.castP, rig.hasIK), 1, Vector3.zero, 11, 0.55)
	elseif pose == "Stunned" then
		return T(STUNNED, 0.8, Vector3.zero, 3, 0.8)
	elseif pose == "Rise" then -- one knee driven up, arms counter-swinging
		return T({
			LeftHip = V(45), LeftKnee = V(-70), RightHip = V(-10), RightKnee = V(-25),
			LeftShoulder = V(40, 0, -20), RightShoulder = V(-20, 0, 20), Neck = V(8),
		}, 0.55, Vector3.zero, 5, 0.7)
	elseif pose == "Fall" then -- arms out for balance, legs cycling, more the faster you fall
		return T({
			LeftShoulder = V(25 + 8 * s, 0, -70), RightShoulder = V(25 - 8 * s, 0, 70), LeftElbow = V(25), RightElbow = V(25),
			LeftHip = V(20 + 15 * s), RightHip = V(20 - 15 * s), LeftKnee = V(-45), RightKnee = V(-35), Neck = V(-12),
		}, 0.75 * rig.fallAmt, Vector3.zero, 4, 0.6)
	end
	return T({}, 0, Vector3.zero, 6, 0.9)
end

-- effects ---------------------------------------------------------------------------------------
local function emitter(parent: Attachment, color: Color3, size: number, speed: number, life: number): ParticleEmitter
	local e = Instance.new("ParticleEmitter")
	e.Color = ColorSequence.new(color)
	e.Size = NumberSequence.new(size, size * 2.5)
	e.Transparency = NumberSequence.new(0.4, 1)
	e.Lifetime = NumberRange.new(life * 0.6, life)
	e.Speed = NumberRange.new(speed * 0.5, speed)
	e.SpreadAngle = Vector2.new(60, 60)
	e.EmissionDirection = Enum.NormalId.Top
	e.Drag = 3
	e.Rate = 0
	e.Parent = parent
	return e
end

local ghostFolder = Instance.new("Folder")
ghostFolder.Name = "Afterimages"

-- A fading neon copy of the body: the motion trail for dashes, blinks and vaults.
local function afterimage(char: Model, color: Color3)
	for _, name in GHOST_PARTS do
		local part = char:FindFirstChild(name)
		if not (part and part:IsA("BasePart")) or part.Transparency >= 1 then continue end
		local ok, ghost = pcall(function() return part:Clone() end)
		if not ok or not ghost then continue end
		local g = ghost :: BasePart
		g:ClearAllChildren()
		g.Anchored = true
		g.CanCollide = false
		g.CanQuery = false
		g.CanTouch = false
		g.CastShadow = false
		g.Material = Enum.Material.Neon
		g.Color = color
		g.Transparency = 0.55
		if g:IsA("MeshPart") then (g :: MeshPart).TextureID = "" end
		g.CFrame = part.CFrame
		g.Parent = ghostFolder
		TweenService:Create(g, TweenInfo.new(0.3, Enum.EasingStyle.Quad, Enum.EasingDirection.Out), { Transparency = 1 }):Play()
		Debris:AddItem(g, 0.32)
	end
end

-- rig setup ----------------------------------------------------------------------------------------
local function makeIK(hum: Humanoid, kind: Enum.IKControlType, chainRoot: Instance, effector: Instance): IKEntry
	local target = Instance.new("Attachment")
	target.Name = "FlowIKTarget"
	target.Parent = workspace.Terrain
	local ik = Instance.new("IKControl")
	ik.Type = kind
	ik.ChainRoot = chainRoot
	ik.EndEffector = effector
	ik.Target = target
	ik.Weight = 0
	ik.SmoothTime = 0.06
	ik.Enabled = false
	ik.Parent = hum
	return { ctl = ik, target = target, w = 0 }
end

-- The joint that drives `partName`. Prefers an active AnimationConstraint (newer avatar joints),
-- matched by name or by the part it moves, then an enabled Motor6D.
local function findJoint(char: Model, name: string, partName: string): Instance?
	local motor: Instance? = nil
	for _, d in char:GetDescendants() do
		if d:IsA("AnimationConstraint") and d.Enabled then
			local a1 = d.Attachment1
			if d.Name == name or (a1 and a1.Parent and a1.Parent.Name == partName) then return d end
		elseif d:IsA("Motor6D") and d.Name == name and d.Enabled ~= false then
			motor = d
		end
	end
	return motor
end

local warned: { [Model]: boolean } = setmetatable({}, { __mode = "k" }) :: any
local function skip(char: Model, why: string): nil
	if not warned[char] then
		warned[char] = true
		warn(string.format("[ElemenTag] no custom animations for %s: %s", char.Name, why))
	end
	return nil
end

local function buildRig(char: Model): any
	local hum = char:FindFirstChildOfClass("Humanoid")
	local root = char:FindFirstChild("HumanoidRootPart") :: BasePart?
	if not hum or not root then return nil end -- still loading
	if hum.RigType ~= Enum.HumanoidRigType.R15 then
		return skip(char, "avatar is R6. Set Game Settings > Avatar > Avatar Type to R15")
	end
	for _, n in { "LeftHand", "RightHand", "LeftFoot", "RightFoot", "UpperTorso", "Head" } do
		if not char:FindFirstChild(n) then return nil end -- still loading
	end
	local joints: { [string]: JointState } = {}
	local kinds = {}
	for name, partName in JOINTS do
		local motor = findJoint(char, name, partName)
		if not motor then
			if char:FindFirstChild(partName) then return skip(char, "found no joint for " .. partName) end
			return nil
		end
		kinds[motor.ClassName] = true
		joints[name] = { motor = motor, ang = Vector3.zero, angV = Vector3.zero, w = 0, wV = 0, base = CFrame.identity, out = nil }
	end
	local kindList = {}
	for k in kinds do table.insert(kindList, k) end
	print(string.format("[ElemenTag] animating %s (%s joints)", char.Name, table.concat(kindList, "+")))

	-- IK: hands (walls, ledges, reaching for a tag), feet (uneven ground), head (look at the threat)
	local ik: { [string]: IKEntry } = {}
	local ok = pcall(function()
		local P = Enum.IKControlType.Position
		ik.LeftHand = makeIK(hum, P, char.LeftUpperArm, char.LeftHand)
		ik.RightHand = makeIK(hum, P, char.RightUpperArm, char.RightHand)
		ik.LeftFoot = makeIK(hum, P, char.LeftUpperLeg, char.LeftFoot)
		ik.RightFoot = makeIK(hum, P, char.RightUpperLeg, char.RightFoot)
		ik.Look = makeIK(hum, Enum.IKControlType.LookAt, char.UpperTorso, char.Head)
	end)
	if not ok then
		for _, e in ik do e.target:Destroy() end
		table.clear(ik)
	end

	local params = RaycastParams.new()
	params.FilterType = Enum.RaycastFilterType.Exclude
	params.FilterDescendantsInstances = { char, ghostFolder }
	params.RespectCanCollide = true

	local feet = Instance.new("Attachment")
	feet.Name = "FlowFeet"
	feet.Position = Vector3.new(0, -2.8, 0)
	feet.Parent = root
	local owner = Players:GetPlayerFromCharacter(char)

	return {
		char = char, owner = owner, root = root, hum = hum, joints = joints,
		ik = ik, hasIK = ok, params = params,
		pos = Vector3.zero, posV = Vector3.zero,
		lastPose = "Run", lastSeq = -1,
		flipT = -10, flipSide = 0, flipP = 1,
		castT = -10, castEl = "Storm", castP = 1,
		rollT = -10, landT = 0, landPower = 0,
		strikeT = -10, hitT = -10, hitDur = 0.5, hitAmp = 0,
		hitAng = Vector3.zero, hitAngV = Vector3.zero,
		inert = Vector3.zero, inertV = Vector3.zero,
		lastVel = root.AssemblyLinearVelocity, lastVelY = 0, wasGround = true,
		lastYaw = 0, lean = 0, bank = 0, drop = 0, dropV = 0,
		slope = Vector3.zero, phase = 0, fallAmt = 0,
		ghostT = 0,
		lastSlow = if owner then (owner:GetAttribute("SlowUntil") :: number?) or 0 else 0,
		dust = emitter(feet, Color3.fromRGB(190, 190, 210), 0.6, 4, 0.6),
		sparks = emitter(feet, Color3.new(1, 1, 1), 0.25, 12, 0.4),
	}
end

local function destroyRig(rig: any)
	for _, e in rig.ik do e.target:Destroy() end
end

-- IK helpers --------------------------------------------------------------------------------------
local function setIK(rig: any, name: string, pos: Vector3?, weight: number, dt: number)
	local e = rig.ik[name]
	if not e then return end
	local want = if pos then weight else 0
	e.w += (want - e.w) * math.min(1, dt * 12)
	if pos then e.target.WorldPosition = pos end
	e.ctl.Weight = e.w
	e.ctl.Enabled = e.w > 0.01
end

local function ray(rig: any, from: Vector3, dir: Vector3): RaycastResult?
	return workspace:Raycast(from, dir, rig.params)
end

-- Threat to look/reach at: IT watches the nearest runner, runners watch the nearest IT.
local function nearestThreat(rig: any, range: number): (BasePart?, number)
	local owner = rig.owner
	if not owner or not owner:GetAttribute("InRound") then return nil, math.huge end
	local isIt = owner:GetAttribute("IsIt") == true
	local best, bestD = nil, range
	for _, other in Players:GetPlayers() do
		if other == owner or not other:GetAttribute("InRound") then continue end
		if (other:GetAttribute("IsIt") == true) == isIt then continue end
		local torso = other.Character and other.Character:FindFirstChild("UpperTorso") :: BasePart?
		if torso then
			local d = (torso.Position - rig.root.Position).Magnitude
			if d < bestD then best, bestD = torso, d end
		end
	end
	return best, bestD
end

-- per-frame -----------------------------------------------------------------------------------------
local function update(rig: any, dt: number)
	local char, root = rig.char :: Model, rig.root :: BasePart
	local owner: Player? = rig.owner
	local now = os.clock()

	-- 1. what is this character doing?
	local pose: string, side: number, seq: number
	if owner == player then
		pose, side, seq = Movement.Pose, Movement.PoseSide, Movement.PoseSeq
	else
		pose = (char:GetAttribute("Flow") :: string?) or "Run"
		side = (char:GetAttribute("FlowSide") :: number?) or 0
		seq = (char:GetAttribute("FlowSeq") :: number?) or 0
	end
	if seq ~= rig.lastSeq then
		if pose == "Flip" then
			rig.flipT, rig.flipSide = now, side
		elseif pose == "Cast" then
			rig.castT = now
			rig.castEl = if owner then (owner:GetAttribute("Element") :: string?) or "Storm" else "Storm"
		end
		rig.lastSeq = seq
	end
	rig.flipP = (now - rig.flipT) / MV.FlipTime
	rig.castP = (now - rig.castT) / Config.Abilities.CastTime
	if pose == "Flip" and rig.flipP >= 1 then pose = "Run" end
	if pose == "Cast" and rig.castP >= 1 then pose = "Run" end

	local el = if owner then Config.Elements[owner:GetAttribute("Element") :: string] else nil
	local color = if el then el.Color else Color3.new(1, 1, 1)
	local serverNow = workspace:GetServerTimeNow()
	local stunned = owner ~= nil and ((owner:GetAttribute("StunUntil") :: number?) or 0) > serverNow

	-- 2. physical state, measured from the body itself (works the same for every client)
	local vel = root.AssemblyLinearVelocity
	local flatSpeed = flat(vel).Magnitude
	local floor = ray(rig, root.Position, Vector3.new(0, -3.6, 0))
	local onGround = floor ~= nil
	rig.phase += dt * math.clamp(flatSpeed / 2.2, 6, 22)

	if onGround and not rig.wasGround then -- touchdown
		local fall = rig.lastVelY
		if fall < MV.RollLanding and flatSpeed > 22 and pose == "Run" then
			rig.rollT = now -- parkour roll keeps the momentum instead of crunching
			rig.dust:Emit(14)
		elseif fall < MV.HardLanding then
			rig.landT = 0.3
			rig.landPower = math.clamp(-fall / 110, 0.4, 1)
			rig.dust:Emit(math.floor(math.clamp(-fall / 4, 8, 30)))
		elseif fall < -20 then
			rig.landT = 0.18
			rig.landPower = 0.25
			rig.dust:Emit(4)
		end
	end
	rig.wasGround = onGround
	rig.lastVelY = vel.Y

	-- local-only poses: roll, air, stunned
	local rollP = (now - rig.rollT) / 0.5
	if rollP < 1 and pose == "Run" then
		pose = "Roll"
		rig.flipP = rollP
	elseif pose == "Run" and stunned then
		pose = "Stunned"
	elseif pose == "Run" and not onGround then
		if vel.Y > 12 then
			pose = "Rise"
		elseif vel.Y < -25 then
			pose = "Fall"
		end
	end
	rig.fallAmt = math.clamp((-vel.Y - 25) / 60, 0, 1)

	-- entry bursts, so effects land on the same frame as the motion
	if pose ~= rig.lastPose then
		if pose == "Slide" then
			rig.sparks:Emit(20)
			rig.dust:Emit(10)
		elseif pose == "WallRun" or pose == "Climb" then
			rig.sparks:Emit(12)
		elseif pose == "Vault" or pose == "Mantle" then
			rig.dust:Emit(8)
		end
		rig.lastPose = pose
	end

	-- 3. reactions: getting tagged / slowed
	if owner then
		local slowUntil = (owner:GetAttribute("SlowUntil") :: number?) or 0
		if slowUntil > rig.lastSlow + 0.05 then
			rig.hitT, rig.hitDur, rig.hitAmp = now, 0.3, 0.35 -- flinch
			rig.hitAngV += Vector3.new(220, 0, (math.random() - 0.5) * 200)
		end
		rig.lastSlow = slowUntil
	end

	-- 4. pose targets, plus overlays (tag strike, flail)
	local target = targetFor(rig, pose, side)
	local jt: { [string]: { a: Vector3, w: number } } = {}
	for name, a in target.j do
		jt[name] = { a = a, w = target.weight }
	end
	local function overlay(p: Angles, w: number)
		for name, a in p do
			local cur = jt[name]
			if not cur or w > cur.w then jt[name] = { a = a, w = w } end
		end
	end
	local strikeP = (now - rig.strikeT) / 0.35
	if strikeP < 1 then overlay(STRIKE, if strikeP < 0.6 then 1 else (1 - strikeP) / 0.4) end
	local hitP = (now - rig.hitT) / rig.hitDur
	if hitP < 1 then overlay(FLAIL, rig.hitAmp * (1 - hitP)) end

	-- 5. springs (sub-stepped so low frame rates stay stable)
	local steps = math.clamp(math.ceil(dt * 120), 1, 6)
	local h = dt / steps
	for name, j in rig.joints do
		local want = jt[name]
		local wantW = if want then want.w else 0
		local wantA = if want then want.a else j.ang -- released joints hold their angle while fading out
		for _ = 1, steps do
			j.ang, j.angV = spring(j.ang, j.angV, wantA, target.freq, target.damp, h)
			j.w, j.wV = spring(j.w, j.wV, wantW, target.freq, 1, h)
		end
	end
	for _ = 1, steps do
		rig.pos, rig.posV = spring(rig.pos, rig.posV, target.pos, target.freq, 0.8, h)
		rig.hitAng, rig.hitAngV = spring(rig.hitAng, rig.hitAngV, Vector3.zero, 3, 0.45, h)
	end

	-- inertia: the torso lags behind acceleration, then swings back
	local acc = (vel - rig.lastVel) / math.max(dt, 1 / 240)
	rig.lastVel = vel
	local localAcc = root.CFrame:VectorToObjectSpace(acc)
	local inertTarget = Vector3.new(math.clamp(-localAcc.Z * 0.08, -12, 12), 0, math.clamp(localAcc.X * 0.08, -12, 12))
	for _ = 1, steps do
		rig.inert, rig.inertV = spring(rig.inert, rig.inertV, inertTarget, 2.5, 0.5, h)
	end

	-- lean with speed, bank into turns
	local look = root.CFrame.LookVector
	local yaw = math.atan2(-look.X, -look.Z)
	local dyaw = (yaw - rig.lastYaw + math.pi) % (2 * math.pi) - math.pi
	rig.lastYaw = yaw
	local running = pose == "Run" and onGround
	local leanTarget = if running then -math.clamp((flatSpeed - 16) / 60, 0, 1) * 18 else 0
	local bankTarget = if running and flatSpeed > 12 then math.clamp(dyaw / math.max(dt, 1 / 240) * 6, -22, 22) else 0
	rig.lean += (leanTarget - rig.lean) * math.min(1, dt * 8)
	rig.bank += (bankTarget - rig.bank) * math.min(1, dt * 6)

	-- slide follows the slope under it
	local slopeTarget = Vector3.zero
	if pose == "Slide" and floor then
		local n = root.CFrame:VectorToObjectSpace(floor.Normal)
		slopeTarget = Vector3.new(math.deg(math.atan2(n.Z, n.Y)), 0, math.deg(math.atan2(-n.X, n.Y)))
	end
	rig.slope = rig.slope:Lerp(slopeTarget, math.min(1, dt * 10))

	rig.landT = math.max(0, rig.landT - dt)
	local squash = (rig.landT / 0.3) * rig.landPower

	-- 6. IK
	local up = Vector3.yAxis
	local hand: { [string]: Vector3? } = {}
	local handW = 1
	local rv = root.CFrame.RightVector
	if pose == "WallRun" and side ~= 0 then
		local name = if side > 0 then "RightHand" else "LeftHand"
		local shoulder = char:FindFirstChild(if side > 0 then "RightUpperArm" else "LeftUpperArm") :: BasePart
		local hit = ray(rig, shoulder.Position, rv * side * 5)
		if hit then hand[name] = hit.Position + hit.Normal * 0.35 + look * 1.0 + up * 0.6 end
	elseif pose == "Slide" and floor then
		-- back hand drags on the floor behind the hip
		hand.RightHand = floor.Position + rv * 1.6 - look * 1.2 + up * 0.25
	elseif pose == "Climb" then
		for i, name in { "LeftHand", "RightHand" } do
			local shoulder = char:FindFirstChild(if i == 1 then "LeftUpperArm" else "RightUpperArm") :: BasePart
			local hit = ray(rig, shoulder.Position, look * 4)
			if hit then
				local reach = 1.8 + 0.7 * math.sin(rig.phase + (if i == 1 then 0 else math.pi))
				hand[name] = hit.Position + hit.Normal * 0.3 + up * reach
			end
		end
	elseif pose == "Mantle" or pose == "Vault" then
		local hit = ray(rig, root.Position + look * (if pose == "Vault" then 1.4 else 2.2) + up * 6, Vector3.new(0, -10, 0))
		if hit then
			if pose == "Vault" then
				hand.LeftHand = hit.Position + up * 0.2
			else
				hand.LeftHand = hit.Position - rv * 0.9 + up * 0.2
				hand.RightHand = hit.Position + rv * 0.9 + up * 0.2
			end
		end
	elseif pose == "Run" and owner and owner:GetAttribute("IsIt") then
		local prey, d = nearestThreat(rig, 10) -- IT reaches out just before the tag
		if prey then
			hand.RightHand = prey.Position
			handW = math.clamp((10 - d) / 6, 0, 1) * 0.9
		end
	end
	setIK(rig, "LeftHand", hand.LeftHand, handW, dt)
	setIK(rig, "RightHand", hand.RightHand, handW, dt)

	-- feet planted on uneven ground while standing; pelvis drops to the lower foot
	local dropTarget = 0
	local planted = pose == "Run" and onGround and flatSpeed < 3 and not stunned
	for _, name in { "LeftFoot", "RightFoot" } do
		local foot = char:FindFirstChild(name) :: BasePart
		local pos: Vector3? = nil
		if planted then
			local bottom = foot.Position.Y - foot.Size.Y / 2 + rig.drop
			local hit = ray(rig, Vector3.new(foot.Position.X, bottom + 1.5, foot.Position.Z), Vector3.new(0, -3.5, 0))
			if hit and math.abs(hit.Position.Y - bottom) < 1.3 then
				pos = hit.Position + up * (foot.Size.Y / 2)
				dropTarget = math.max(dropTarget, bottom - hit.Position.Y)
			end
		end
		setIK(rig, name, pos, 1, dt)
	end
	for _ = 1, steps do
		rig.drop, rig.dropV = spring(rig.drop, rig.dropV, math.clamp(dropTarget, 0, 1.3), 6, 1, h)
	end

	local threat = if pose == "Run" or pose == "Rise" or pose == "Fall" then nearestThreat(rig, 50) else nil
	local head = threat and threat.Parent and (threat.Parent :: Model):FindFirstChild("Head") :: BasePart?
	setIK(rig, "Look", if head then head.Position else nil, 0.65, dt)

	-- 7. write the joints: animation -> blended pose -> additive layers
	local idle = if pose == "Run" and onGround then math.clamp(1 - flatSpeed / 6, 0, 1) else 0
	local breathe = math.sin(now * 1.7) * 1.4 * idle
	for name, j in rig.joints do
		local m = j.motor
		-- the animation's value this frame; if the Animator skipped this joint, Transform still holds
		-- our last output, so fall back to the last real animation value instead of stacking on it
		local cur = m.Transform :: CFrame
		if j.out and cur == j.out then cur = j.base else j.base = cur end
		local w = math.clamp(j.w, 0, 1)
		local poseCF = rot(j.ang)
		if name == "Root" then poseCF = CFrame.new(rig.pos) * poseCF end
		local t = if w > 0.001 then cur:Lerp(poseCF, w) else cur
		if name == "Root" then
			-- whole-body layers, applied in the hip frame
			local pre = CFrame.new(0, -rig.drop - 0.8 * squash, 0)
				* rot(rig.slope)
				* rot(Vector3.new(rig.lean - 12 * squash + rig.hitAng.X, 0, rig.bank + rig.hitAng.Z))
			if pose == "Flip" then
				local e = ease(rig.flipP)
				local spin = if rig.flipSide == 2 then V(360 * e)
					elseif math.abs(rig.flipSide) == 1 then V(0, 0, 360 * e * rig.flipSide)
					else V(-360 * e)
				pre *= CFrame.new(0, 1, 0) * rot(spin) * CFrame.new(0, -1, 0) -- spin around the belly
			elseif pose == "Roll" then
				pre *= CFrame.new(0, -1.2 * math.sin(rollP * math.pi), 0)
					* CFrame.new(0, 1, 0) * rot(V(-360 * ease(rollP))) * CFrame.new(0, -1, 0)
			elseif pose == "Cast" and rig.castEl == "Wind" and rig.castP > 0.22 then
				pre *= rot(V(0, 720 * ease((rig.castP - 0.22) / 0.78), 0)) -- corkscrew launch
			end
			t = pre * t
		elseif name == "Waist" then
			t *= rot(rig.inert + rig.hitAng * 0.5 + V(breathe))
		elseif name == "Neck" then
			t *= rot(rig.inert * -0.6) -- head stays steadier than the torso
		elseif squash > 0 and (name == "LeftKnee" or name == "RightKnee") then
			t *= rot(V(-50 * squash))
		elseif squash > 0 and (name == "LeftHip" or name == "RightHip") then
			t *= rot(V(30 * squash))
		end
		m.Transform = t
		j.out = t
	end

	-- 8. particles and motion trails, tied to the same pose
	rig.dust.Rate = if running and flatSpeed > 26 then flatSpeed * 0.6 else 0
	rig.sparks.Color = ColorSequence.new(color)
	rig.sparks.Rate = if pose == "Slide" then 30 + flatSpeed elseif pose == "WallRun" then 45 else 0
	local trailing = pose == "Dash" or pose == "Vault" or (pose == "Cast" and rig.castEl == "Storm" and rig.castP < 0.5)
	if trailing and now - rig.ghostT > 0.045 then
		rig.ghostT = now
		afterimage(char, color)
	end
end

function AnimationController.init(remotes: Folder)
	ghostFolder.Parent = workspace

	-- tag: the tagger strikes, the victim staggers away from the hit
	local fx = remotes:WaitForChild("Fx") :: RemoteEvent
	fx.OnClientEvent:Connect(function(kind: string, _a: any, _b: any, _c: any, taggerId: any, victimId: any)
		if kind ~= "Tag" then return end
		local tagger, victim = nil, nil
		for _, rig in rigs do
			if rig.owner and rig.owner.UserId == taggerId then tagger = rig end
			if rig.owner and rig.owner.UserId == victimId then victim = rig end
		end
		if tagger then tagger.strikeT = os.clock() end
		if victim then
			local push = if tagger then flat(victim.root.Position - tagger.root.Position) else -victim.root.CFrame.LookVector
			push = if push.Magnitude > 0.01 then push.Unit else -victim.root.CFrame.LookVector
			local localPush = victim.root.CFrame:VectorToObjectSpace(push)
			victim.hitT, victim.hitDur, victim.hitAmp = os.clock(), 0.6, 1
			victim.hitAngV += Vector3.new(localPush.Z, 0, -localPush.X) * 650 -- shoved backwards = bends back
		end
	end)

	-- PreSimulation runs after the Animator, so what we write here is what renders
	RunService.PreSimulation:Connect(function(dt)
		for _, p in Players:GetPlayers() do
			local char = p.Character
			if char and not rigs[char] then
				local rig = buildRig(char)
				if rig then rigs[char] = rig end
			end
		end
		for char, rig in rigs do
			if not char.Parent or not rig.root.Parent then
				destroyRig(rig)
				rigs[char] = nil
				warned[char] = nil
			else
				update(rig, dt)
			end
		end
	end)
	-- write the final pose once more right before rendering, in case anything touched it after us
	RunService.PreRender:Connect(function()
		for _, rig in rigs do
			for _, j in rig.joints do
				if j.out then j.motor.Transform = j.out end
			end
		end
	end)
end

return AnimationController
