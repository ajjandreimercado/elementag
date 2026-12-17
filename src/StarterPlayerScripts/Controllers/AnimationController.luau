--!strict
-- Procedural animation layer, run on every client for every R15 character.
-- Roblox's default animations still play; after the Animator writes Motor6D.Transform each frame,
-- we blend our poses over it in PreSimulation:
--   Slide: leaning-back baseball slide   WallRun: tilted sprint with a hand on the wall
--   Dash: forward lunge, arms swept back  Flip: tucked front flip (wall-jumps, pads, Earth launch)
--   Glide: arms spread like wings        Stunned: slumped
-- plus additive layers: forward lean with speed, banking into turns, squash on hard landings.
-- Poses come from MovementController for you, and from character attributes for everyone else.
-- Joint axes (R15, C0 unrotated): +X swings a limb forward / leans the body back, +Z leans left.
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

local Config = require(ReplicatedStorage.Shared.Config)
local Movement = require(script.Parent.MovementController)

local player = Players.LocalPlayer
local AnimationController = {}

local JOINTS = {
	Root = "LowerTorso", Waist = "UpperTorso", Neck = "Head",
	LeftShoulder = "LeftUpperArm", RightShoulder = "RightUpperArm",
	LeftElbow = "LeftLowerArm", RightElbow = "RightLowerArm",
	LeftHip = "LeftUpperLeg", RightHip = "RightUpperLeg",
	LeftKnee = "LeftLowerLeg", RightKnee = "RightLowerLeg",
}

type Joint = { motor: Motor6D, cf: CFrame, w: number }
type Rig = {
	char: Model,
	owner: Player?,
	root: BasePart,
	joints: { [string]: Joint },
	lastSeq: number,
	flipT: number,
	landT: number,
	landPower: number,
	lastVelY: number,
	lastYaw: number,
	lean: number,
	bank: number,
	phase: number,
	dust: ParticleEmitter,
	sparks: ParticleEmitter,
}

local rigs: { [Model]: Rig } = {}

local function rot(x: number, y: number, z: number): CFrame
	return CFrame.Angles(math.rad(x), math.rad(y), math.rad(z))
end

local function emitter(parent: Attachment, color: Color3, size: number, speed: number): ParticleEmitter
	local e = Instance.new("ParticleEmitter")
	e.Color = ColorSequence.new(color)
	e.Size = NumberSequence.new(size, size * 2.5)
	e.Transparency = NumberSequence.new(0.4, 1)
	e.Lifetime = NumberRange.new(0.3, 0.6)
	e.Speed = NumberRange.new(speed * 0.5, speed)
	e.SpreadAngle = Vector2.new(50, 50)
	e.EmissionDirection = Enum.NormalId.Top
	e.Rate = 0
	e.Parent = parent
	return e
end

local function buildRig(char: Model): Rig?
	local hum = char:FindFirstChildOfClass("Humanoid")
	local root = char:FindFirstChild("HumanoidRootPart") :: BasePart?
	if not hum or not root or hum.RigType ~= Enum.HumanoidRigType.R15 then return nil end
	local joints = {}
	for name, partName in JOINTS do
		local part = char:FindFirstChild(partName)
		local motor = part and part:FindFirstChild(name)
		if not (motor and motor:IsA("Motor6D")) then return nil end
		joints[name] = { motor = motor, cf = CFrame.identity, w = 0 }
	end
	local feet = Instance.new("Attachment")
	feet.Name = "FlowFeet"
	feet.Position = Vector3.new(0, -2.8, 0)
	feet.Parent = root
	return {
		char = char,
		owner = Players:GetPlayerFromCharacter(char),
		root = root,
		joints = joints,
		lastSeq = -1,
		flipT = -10,
		landT = 0,
		landPower = 0,
		lastVelY = 0,
		lastYaw = 0,
		lean = 0,
		bank = 0,
		phase = 0,
		dust = emitter(feet, Color3.fromRGB(190, 190, 210), 0.6, 4),
		sparks = emitter(feet, Color3.new(1, 1, 1), 0.25, 12),
	}
end

-- Target pose: joint name -> CFrame. Joints not listed keep the default animation.
local function targetPose(pose: string, side: number, phase: number, flipP: number): ({ [string]: CFrame }, number)
	if pose == "Slide" then
		return {
			Root = CFrame.new(0, -2.1, 0) * rot(50, 0, 0),
			Waist = rot(-25, 0, 0),
			Neck = rot(-20, 0, 0),
			RightHip = rot(40, 0, 0), RightKnee = rot(-5, 0, 0), -- lead leg straight
			LeftHip = rot(15, 0, -10), LeftKnee = rot(-85, 0, 0), -- trail leg tucked
			RightShoulder = rot(-30, 0, 35), RightElbow = rot(20, 0, 0), -- hand skims the floor
			LeftShoulder = rot(70, 0, -20), LeftElbow = rot(40, 0, 0),
		}, 1
	elseif pose == "Dash" then
		return {
			Root = rot(-35, 0, 0),
			Waist = rot(-10, 0, 0),
			Neck = rot(25, 0, 0),
			LeftShoulder = rot(-70, 0, -25), RightShoulder = rot(-70, 0, 25),
			LeftElbow = rot(10, 0, 0), RightElbow = rot(10, 0, 0),
			LeftHip = rot(35, 0, 0), LeftKnee = rot(-60, 0, 0),
			RightHip = rot(-40, 0, 0), RightKnee = rot(-30, 0, 0),
		}, 1
	elseif pose == "WallRun" then
		local s = math.sin(phase)
		local p = {
			Root = rot(-15, 0, 25 * side), -- feet on the wall, body tilted away from it
			Waist = rot(0, 0, -8 * side),
			Neck = rot(10, 0, -12 * side),
			LeftHip = rot(15 + 55 * s, 0, 0), LeftKnee = rot(-30 - 60 * math.max(0, -s), 0, 0),
			RightHip = rot(15 - 55 * s, 0, 0), RightKnee = rot(-30 - 60 * math.max(0, s), 0, 0),
			LeftElbow = rot(60, 0, 0), RightElbow = rot(60, 0, 0),
		}
		if side > 0 then
			p.RightShoulder = rot(20, 0, 80) -- hand on the wall
			p.LeftShoulder = rot(-50 * s, 0, -10)
		else
			p.LeftShoulder = rot(20, 0, -80)
			p.RightShoulder = rot(50 * s, 0, 10)
		end
		return p, 1
	elseif pose == "Flip" then
		local tuck = math.sin(flipP * math.pi)
		return {
			Waist = rot(-20 * tuck, 0, 0),
			Neck = rot(-25 * tuck, 0, 0),
			LeftHip = rot(95 * tuck, 0, -10), RightHip = rot(95 * tuck, 0, 10),
			LeftKnee = rot(-125 * tuck, 0, 0), RightKnee = rot(-125 * tuck, 0, 0),
			LeftShoulder = rot(60 * tuck, 0, -20), RightShoulder = rot(60 * tuck, 0, 20),
			LeftElbow = rot(80 * tuck, 0, 0), RightElbow = rot(80 * tuck, 0, 0),
		}, 1
	elseif pose == "Glide" then
		local flap = math.sin(phase * 0.5) * 6
		return {
			Root = rot(-25, 0, 0),
			Neck = rot(20, 0, 0),
			LeftShoulder = rot(0, 0, -85 - flap), RightShoulder = rot(0, 0, 85 + flap),
			LeftElbow = rot(5, 0, 0), RightElbow = rot(5, 0, 0),
			LeftHip = rot(-15, 0, -12), RightHip = rot(-15, 0, 12),
			LeftKnee = rot(-20, 0, 0), RightKnee = rot(-20, 0, 0),
		}, 1
	elseif pose == "Stunned" then
		return {
			Waist = rot(-20, 0, 0),
			Neck = rot(-30, 0, 0),
			LeftShoulder = rot(5, 0, -8), RightShoulder = rot(5, 0, 8),
		}, 0.8
	end
	return {}, 0
end

local function update(rig: Rig, dt: number)
	local char, root = rig.char, rig.root
	local isLocal = rig.owner == player
	local pose: string, side: number, seq: number
	if isLocal then
		pose, side, seq = Movement.Pose, Movement.WallSide, Movement.PoseSeq
	else
		pose = (char:GetAttribute("Flow") :: string?) or "Run"
		side = (char:GetAttribute("FlowSide") :: number?) or 1
		seq = (char:GetAttribute("FlowSeq") :: number?) or 0
	end
	local now = os.clock()
	if pose == "Flip" and seq ~= rig.lastSeq then rig.flipT = now end
	rig.lastSeq = seq
	local flipP = math.clamp((now - rig.flipT) / Config.Movement.FlipTime, 0, 1)
	if pose == "Flip" and flipP >= 1 then pose = "Run" end

	local owner = rig.owner
	if owner and ((owner:GetAttribute("StunUntil") :: number?) or 0) > workspace:GetServerTimeNow() and pose == "Run" then
		pose = "Stunned"
	end

	local vel = root.AssemblyLinearVelocity
	local flatSpeed = Vector3.new(vel.X, 0, vel.Z).Magnitude
	rig.phase += dt * math.clamp(flatSpeed / 2.2, 6, 22)

	-- hard landing: falling fast last frame, stopped now
	if rig.lastVelY < Config.Movement.HardLanding and vel.Y > -5 then
		rig.landT = 0.28
		rig.landPower = math.clamp(-rig.lastVelY / 120, 0.4, 1)
	end
	rig.lastVelY = vel.Y
	rig.landT = math.max(0, rig.landT - dt)
	local squash = (rig.landT / 0.28) * rig.landPower

	-- lean with speed, bank into turns
	local look = root.CFrame.LookVector
	local yaw = math.atan2(-look.X, -look.Z)
	local dyaw = (yaw - rig.lastYaw + math.pi) % (2 * math.pi) - math.pi
	rig.lastYaw = yaw
	local running = pose == "Run"
	local leanTarget = if running then -math.clamp((flatSpeed - 16) / 60, 0, 1) * 18 else 0
	local bankTarget = if running and flatSpeed > 12 then math.clamp(dyaw / math.max(dt, 1 / 240) * 6, -22, 22) else 0
	local k = math.min(1, dt * 10)
	rig.lean += (leanTarget - rig.lean) * k
	rig.bank += (bankTarget - rig.bank) * math.min(1, dt * 6)

	local targets, weight = targetPose(pose, side, rig.phase, flipP)
	local blend = math.min(1, dt * 14)
	for name, j in rig.joints do
		local target = targets[name]
		j.w += ((if target then weight else 0) - j.w) * blend
		if target then j.cf = j.cf:Lerp(target, blend) end
		local m = j.motor
		local t = if j.w > 0.001 then m.Transform:Lerp(j.cf, j.w) else m.Transform
		if name == "Root" then
			t *= CFrame.new(0, -0.8 * squash, 0) * rot(rig.lean - 12 * squash, 0, rig.bank)
			if pose == "Flip" then
				local eased = 1 - (1 - flipP) ^ 2
				t *= CFrame.new(0, 1, 0) * rot(-360 * eased, 0, 0) * CFrame.new(0, -1, 0) -- spin around the belly
			end
		elseif squash > 0 and (name == "LeftKnee" or name == "RightKnee") then
			t *= rot(-50 * squash, 0, 0)
		elseif squash > 0 and (name == "LeftHip" or name == "RightHip") then
			t *= rot(30 * squash, 0, 0)
		end
		m.Transform = t
	end

	-- feet particles: dust when sprinting, element sparks when sliding or wall-running
	local color = Color3.new(1, 1, 1)
	local el = owner and Config.Elements[owner:GetAttribute("Element") :: string]
	if el then color = el.Color end
	local hum = char:FindFirstChildOfClass("Humanoid")
	local onGround = hum ~= nil and hum.FloorMaterial ~= Enum.Material.Air
	rig.dust.Rate = if running and onGround and flatSpeed > 26 then flatSpeed * 0.6 else 0
	rig.sparks.Color = ColorSequence.new(color)
	rig.sparks.Rate = if pose == "Slide" or pose == "WallRun" then 60 else 0
end

function AnimationController.init()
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
				rigs[char] = nil
			else
				update(rig, dt)
			end
		end
	end)
end

return AnimationController
