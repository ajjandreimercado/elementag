--!strict
-- Momentum movement: speed builds while running, slide (+downhill gain), slide-hop,
-- wall-run, wall-jump, air dash, bhop speed carry, jump pads, boost strips, element abilities.
-- Humanoid.WalkSpeed carries momentum in normal running and in the air; a LinearVelocity
-- takes over for slides, dashes and wall-runs.
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local UserInputService = game:GetService("UserInputService")
local RunService = game:GetService("RunService")
local TweenService = game:GetService("TweenService")
local Debris = game:GetService("Debris")

local Config = require(ReplicatedStorage.Shared.Config)
local M = Config.Movement
local A = Config.Abilities

local player = Players.LocalPlayer
local camera = workspace.CurrentCamera

local MovementController = {
	State = "Run",
	Speed = M.BaseSpeed,
	AbilityReady = 0,
	AbilityCooldown = 1,
	Pose = "Run", -- what AnimationController draws: Run | Slide | Dash | WallRun | Glide | Flip
	PoseSeq = 0, -- bumps on every flip so back-to-back flips replay
	WallSide = 1, -- 1 = wall on the right
	Event = Instance.new("BindableEvent"), -- fires (kind, info) for sounds and combos
}

local hum: Humanoid?
local root: BasePart?
local mover: LinearVelocity
local glide: VectorForce
local trail: Trail

local speed = M.BaseSpeed
local state = "Run" -- Run | Slide | Dash | WallRun
local stateTimer = 0
local slideSpeed, slideDir = 0, Vector3.zAxis
local dashDir, dashSpeed = Vector3.zAxis, M.DashSpeed
local wallNormal, wallDir = Vector3.xAxis, Vector3.zAxis
local lockVel, lockUntil = Vector3.zero, 0
local airDashes = 1
local dashReady, slideBoostReady, wallCooldown, padReady = 0, 0, 0, 0
local glideUntil = 0
local groundTime = 0
local slideHeld = false
local fovBoost, roll, shake = 0, 0, 0
local flipUntil = 0
local lastGroundAt, wasGrounded, airVelY = 0, true, 0
local jumpBufferUntil = 0
local sentPose, sentSeq, sentSide = "", -1, 0

local abilityRemote: RemoteEvent
local flowRemote: RemoteEvent
local pickRemote: RemoteEvent

local rayParams = RaycastParams.new()
rayParams.FilterType = Enum.RaycastFilterType.Exclude
rayParams.RespectCanCollide = true -- ignore decorative neon strips

local function flat(v: Vector3): Vector3
	return Vector3.new(v.X, 0, v.Z)
end

local function serverNow(): number
	return workspace:GetServerTimeNow()
end

local function stunned(): boolean
	return ((player:GetAttribute("StunUntil") :: number?) or 0) > serverNow()
end

local function slowed(): boolean
	return ((player:GetAttribute("SlowUntil") :: number?) or 0) > serverNow()
end

local function elementColor(): Color3
	local el = Config.Elements[player:GetAttribute("Element") :: string]
	return if el then el.Color else Color3.new(1, 1, 1)
end

local function grounded(): boolean
	return hum ~= nil and hum.FloorMaterial ~= Enum.Material.Air
end

local function emit(kind: string, info: any?)
	MovementController.Event:Fire(kind, info)
end

local function flip()
	flipUntil = os.clock() + M.FlipTime
	MovementController.PoseSeq += 1
end

local function setState(s: string)
	state = s
	MovementController.State = s
end

-- velocity drivers ---------------------------------------------------------------
local function driveHorizontal(v: Vector3) -- gravity still acts
	mover.VelocityConstraintMode = Enum.VelocityConstraintMode.Plane
	mover.PrimaryTangentAxis = Vector3.xAxis
	mover.SecondaryTangentAxis = Vector3.zAxis
	mover.PlaneVelocity = Vector2.new(v.X, v.Z)
	mover.Enabled = true
end

local function driveFull(v: Vector3)
	mover.VelocityConstraintMode = Enum.VelocityConstraintMode.Vector
	mover.VectorVelocity = v
	mover.Enabled = true
end

local function release()
	mover.Enabled = false
end

-- local-only juice ------------------------------------------------------------------
local function puff(pos: Vector3, color: Color3, size: number)
	local p = Instance.new("Part")
	p.Shape = Enum.PartType.Ball
	p.Anchored = true
	p.CanCollide = false
	p.CanQuery = false
	p.CanTouch = false
	p.Material = Enum.Material.Neon
	p.Color = color
	p.Size = Vector3.one
	p.Position = pos
	p.Transparency = 0.3
	p.Parent = workspace
	TweenService:Create(p, TweenInfo.new(0.3, Enum.EasingStyle.Quad, Enum.EasingDirection.Out), {
		Size = Vector3.one * size,
		Transparency = 1,
	}):Play()
	Debris:AddItem(p, 0.35)
end

-- moves --------------------------------------------------------------------------------
local function toRun()
	setState("Run")
	release()
end

local function startSlide()
	local r = root :: BasePart
	local v = flat(r.AssemblyLinearVelocity)
	if v.Magnitude < 10 then return end
	slideDir = v.Unit
	local boost = if os.clock() > slideBoostReady then M.SlideBoost else 0
	slideBoostReady = os.clock() + M.SlideBoostCooldown
	slideSpeed = math.min(math.max(v.Magnitude, speed) + boost, M.MaxSpeed)
	setState("Slide")
	flipUntil = 0
	puff(r.Position - Vector3.new(0, 2.5, 0), elementColor(), 6)
	emit("Slide")
end

local function endSlide()
	speed = math.max(M.BaseSpeed, slideSpeed) -- momentum carries out of the slide
	toRun()
end

local function dash(dir: Vector3, spd: number, time: number)
	if state == "Slide" then endSlide() end
	dashDir, dashSpeed, stateTimer = dir, spd, time
	setState("Dash")
	flipUntil = 0
	fovBoost = 14
	emit("Dash")
	puff((root :: BasePart).Position, elementColor(), 8)
end

local function lookDir(): Vector3
	local look = flat(camera.CFrame.LookVector)
	return if look.Magnitude > 0.01 then look.Unit else (root :: BasePart).CFrame.LookVector
end

local function tryDash()
	if not (hum and root) or state == "Dash" or state == "WallRun" or os.clock() < dashReady or stunned() then return end
	if not grounded() then
		if airDashes <= 0 then return end
		airDashes -= 1
	end
	dashReady = os.clock() + M.DashCooldown
	local dir = if hum.MoveDirection.Magnitude > 0.1 then hum.MoveDirection.Unit else lookDir()
	dash(dir, math.max(M.DashSpeed, speed + 25), M.DashTime)
end

local function onJump()
	if not (hum and root) or stunned() then return end
	local t = os.clock()
	if state == "Run" and not grounded() then
		if t - lastGroundAt < M.CoyoteTime and root.AssemblyLinearVelocity.Y < 5 then
			-- coyote time: ran off a ledge a moment ago, still allowed to jump
			root.AssemblyLinearVelocity = flat(root.AssemblyLinearVelocity) + Vector3.new(0, M.JumpPower, 0)
			lastGroundAt = 0
		else
			jumpBufferUntil = t + M.JumpBuffer
		end
		return
	end
	if state == "WallRun" then
		local out = wallNormal * M.WallJumpOut + wallDir * speed
		toRun()
		wallCooldown = os.clock() + 0.3
		root.AssemblyLinearVelocity = Vector3.new(out.X, M.WallJumpUp, out.Z)
		lockVel, lockUntil = flat(out), os.clock() + M.WallJumpLock
		speed = math.min(flat(out).Magnitude, M.MaxSpeed)
		airDashes = 1
		puff(root.Position - wallNormal * 1.5, elementColor(), 7)
		flip()
		emit("WallJump")
	elseif state == "Slide" then
		endSlide() -- slide-hop: keep the slide speed and launch
		speed = math.min(speed + 4, M.MaxSpeed)
		root.AssemblyLinearVelocity = slideDir * speed + Vector3.new(0, M.JumpPower + 4, 0)
		emit("SlideHop")
	end
end

local function useAbility()
	if not (hum and root) or stunned() then return end
	local name = player:GetAttribute("Element") :: string?
	if not name or not Config.Elements[name] or os.clock() < MovementController.AbilityReady then return end
	local cd = Config.cooldown(name, player:GetAttribute("IsIt") == true, ReplicatedStorage:GetAttribute("Frenzy") == true)
	MovementController.AbilityCooldown = cd
	MovementController.AbilityReady = os.clock() + cd

	local look = lookDir()
	local vel = root.AssemblyLinearVelocity
	local payload = nil
	if name == "Fire" then
		dash(look, math.max(speed + 35, 75), 0.45)
	elseif name == "Frost" then
		root.AssemblyLinearVelocity = vel + Vector3.new(0, 30, 0)
	elseif name == "Wind" then
		if state == "Slide" then endSlide() elseif state ~= "Run" then toRun() end
		root.AssemblyLinearVelocity = flat(vel) * 1.15 + Vector3.new(0, A.WindLaunch, 0)
		glideUntil = os.clock() + A.WindGlideTime
	elseif name == "Earth" then
		if state == "Slide" then endSlide() elseif state ~= "Run" then toRun() end
		root.AssemblyLinearVelocity = flat(vel) + Vector3.new(0, A.EarthLaunch, 0)
		flip()
	elseif name == "Storm" then
		local from = root.Position
		local hit = workspace:Raycast(from, look * A.StormRange, rayParams)
		local to = from + look * (if hit then math.max(hit.Distance - 3, 0) else A.StormRange)
		root.CFrame = CFrame.lookAt(to, to + look)
		speed = math.min(speed + 12, M.MaxSpeed)
		payload = { from = from, to = to }
	end
	fovBoost = 18
	shake = 0.15
	abilityRemote:FireServer(payload)
	emit("Ability", name)
end

local function findWall(): RaycastResult?
	local r = root :: BasePart
	local right = r.CFrame.RightVector
	for _, side in { right, -right } do
		local hit = workspace:Raycast(r.Position, side * M.WallReach, rayParams)
		if hit and math.abs(hit.Normal.Y) < 0.25 then return hit end
	end
	return nil
end

local function checkFloor(): RaycastResult?
	local r = root :: BasePart
	local hit = workspace:Raycast(r.Position, Vector3.new(0, -4.5, 0), rayParams)
	if not hit then return nil end
	local pad = hit.Instance:GetAttribute("JumpPad") :: number?
	if pad and os.clock() > padReady then
		padReady = os.clock() + 0.5
		if state == "Slide" then endSlide() elseif state ~= "Run" then toRun() end
		r.AssemblyLinearVelocity = flat(r.AssemblyLinearVelocity) + Vector3.new(0, pad, 0)
		airDashes = 1
		fovBoost = 16
		puff(hit.Position, hit.Instance.Color, 12)
		flip()
		emit("Pad")
	end
	local boost = hit.Instance:GetAttribute("Boost") :: number?
	if boost then
		speed = math.max(speed, boost)
		if state == "Slide" then slideSpeed = math.max(slideSpeed, boost) end
	end
	return hit
end

-- per-frame -------------------------------------------------------------------------------
local function step(dt: number)
	local h, r = hum, root
	if not (h and r and r.Parent and h.Health > 0) then return end
	local t = os.clock()
	local mult = if stunned() then 0 elseif slowed() then M.SlowMult else 1
	if player:GetAttribute("IsIt") then mult *= M.ItSpeedMult end
	local onGround = grounded()
	local vel = r.AssemblyLinearVelocity
	local fv = flat(vel)
	local moving = h.MoveDirection.Magnitude > 0.1

	if onGround then
		airDashes = 1
		groundTime += dt
		lastGroundAt = t
		if not wasGrounded then
			emit("Land", airVelY) -- airVelY: how fast we were falling
			if airVelY < M.HardLanding then shake = 0.2 end
		end
		if t < jumpBufferUntil and state == "Run" and mult > 0 then
			jumpBufferUntil = 0
			h.Jump = true
		end
	else
		groundTime = 0
		airVelY = vel.Y
	end
	wasGrounded = onGround
	local floorHit = checkFloor()
	h.JumpPower = if mult == 0 then 0 else M.JumpPower

	glide.Enabled = t < glideUntil and not onGround and vel.Y < 5
	if glide.Enabled then
		glide.Force = Vector3.new(0, r.AssemblyMass * workspace.Gravity * A.WindGlideLift, 0)
	end

	if state == "Run" then
		if t < lockUntil then driveHorizontal(lockVel) else release() end
		if onGround then
			if moving then
				if speed < M.RunMax then
					speed = math.min(speed + M.RunAccel * dt, M.RunMax)
				elseif groundTime > M.BhopWindow then
					speed = math.max(M.RunMax, speed - M.GroundDecay * dt)
				end
				if fv.Magnitude > 8 and h.MoveDirection:Dot(fv.Unit) < -0.5 then
					speed = math.max(M.BaseSpeed, speed - 60 * dt) -- hard reverse costs momentum
				end
			else
				speed = math.max(M.BaseSpeed, speed - 80 * dt)
			end
			if slideHeld and fv.Magnitude > 10 then startSlide() end -- land into a held slide
		elseif moving and t > wallCooldown and fv.Magnitude > 14 and vel.Y > -60 then
			local hit = findWall()
			if hit then
				wallNormal = flat(hit.Normal).Unit
				local along = wallNormal:Cross(Vector3.yAxis)
				wallDir = if along:Dot(fv) < 0 then -along else along
				stateTimer = M.WallRunTime
				airDashes = 1
				lockUntil = 0
				speed = math.max(speed, 28)
				setState("WallRun")
				flipUntil = 0
				emit("WallRun")
			end
		end
		h.WalkSpeed = speed * mult
	elseif state == "Slide" then
		local gain = if floorHit then flat(floorHit.Normal):Dot(slideDir) * M.SlopePull else 0
		slideSpeed = math.clamp(slideSpeed + (gain - M.SlideFriction) * dt, 0, M.MaxSpeed)
		if moving then slideDir = (slideDir + h.MoveDirection * dt * 2).Unit end
		driveHorizontal(slideDir * slideSpeed * mult)
		h.WalkSpeed = slideSpeed * mult
		if not slideHeld or slideSpeed < M.SlideMin or (not onGround and not floorHit) then
			endSlide() -- also when sliding off an edge: the speed goes with you into the air
		end
	elseif state == "Dash" then
		stateTimer -= dt
		driveFull(dashDir * dashSpeed * math.max(mult, 0.3))
		if stateTimer <= 0 then
			toRun()
			speed = math.min(math.max(speed, dashSpeed * 0.6), M.MaxSpeed)
			r.AssemblyLinearVelocity = dashDir * speed
		end
	elseif state == "WallRun" then
		stateTimer -= dt
		local hit = workspace:Raycast(r.Position, -wallNormal * (M.WallReach + 1), rayParams)
		if onGround or stateTimer <= 0 or not hit or not moving then
			toRun()
			wallCooldown = t + 0.35
		else
			wallNormal = flat(hit.Normal).Unit
			speed = math.min(speed + 3 * dt, M.MaxSpeed)
			local sink = -1 - (1 - stateTimer / M.WallRunTime) * 16 -- gravity creeps back in
			driveFull(wallDir * speed * mult + Vector3.new(0, sink, 0) - wallNormal * 3)
		end
	end

	MovementController.Speed = fv.Magnitude

	-- pose for AnimationController, sent to the server only when it changes
	local pose = state
	if state == "Run" then
		if t < flipUntil then
			pose = "Flip"
		elseif glide.Enabled then
			pose = "Glide"
		end
	end
	local side = if wallNormal:Dot(r.CFrame.RightVector) < 0 then 1 else -1
	MovementController.Pose, MovementController.WallSide = pose, side
	if pose ~= sentPose or MovementController.PoseSeq ~= sentSeq or (pose == "WallRun" and side ~= sentSide) then
		sentPose, sentSeq, sentSide = pose, MovementController.PoseSeq, side
		flowRemote:FireServer(pose, side, sentSeq)
	end
	trail.Enabled = fv.Magnitude > 30
	trail.Color = ColorSequence.new(elementColor())
end

local function cameraStep(dt: number)
	local h, r = hum, root
	if not (h and r and r.Parent) then return end
	local sp = flat(r.AssemblyLinearVelocity).Magnitude
	fovBoost = math.max(0, fovBoost - dt * 40)
	local targetFov = 70 + math.clamp((sp - 18) * 0.45, 0, 28) + fovBoost
	camera.FieldOfView += (targetFov - camera.FieldOfView) * math.min(1, dt * 8)

	local targetRoll = 0
	if state == "WallRun" then
		targetRoll = if wallNormal:Dot(camera.CFrame.RightVector) > 0 then -10 else 10
	elseif state == "Slide" then
		targetRoll = 3
	end
	roll += (targetRoll - roll) * math.min(1, dt * 10)
	local cf = camera.CFrame * CFrame.Angles(0, 0, math.rad(roll))
	if shake > 0 then
		shake -= dt
		cf *= CFrame.Angles((math.random() - 0.5) * 0.02, (math.random() - 0.5) * 0.02, 0)
	end
	camera.CFrame = cf
	h.CameraOffset = h.CameraOffset:Lerp(if state == "Slide" then Vector3.new(0, -1.6, 0) else Vector3.zero, math.min(1, dt * 12))
end

local function setupCharacter(char: Model)
	local h = char:WaitForChild("Humanoid") :: Humanoid
	local r = char:WaitForChild("HumanoidRootPart") :: BasePart
	h.UseJumpPower = true
	h.JumpPower = M.JumpPower
	rayParams.FilterDescendantsInstances = { char }

	local att = Instance.new("Attachment")
	att.Name = "FlowAttachment"
	att.Parent = r
	mover = Instance.new("LinearVelocity")
	mover.Attachment0 = att
	mover.RelativeTo = Enum.ActuatorRelativeTo.World
	mover.MaxForce = 1e6
	mover.Enabled = false
	mover.Parent = r
	glide = Instance.new("VectorForce")
	glide.Attachment0 = att
	glide.RelativeTo = Enum.ActuatorRelativeTo.World
	glide.ApplyAtCenterOfMass = true
	glide.Enabled = false
	glide.Parent = r
	local top = Instance.new("Attachment")
	top.Position = Vector3.new(0, 1, 0)
	top.Parent = r
	local bottom = Instance.new("Attachment")
	bottom.Position = Vector3.new(0, -1, 0)
	bottom.Parent = r
	trail = Instance.new("Trail")
	trail.Attachment0 = top
	trail.Attachment1 = bottom
	trail.Lifetime = 0.35
	trail.LightEmission = 1
	trail.Transparency = NumberSequence.new(0.3, 1)
	trail.WidthScale = NumberSequence.new(1, 0)
	trail.Enabled = false
	trail.Parent = r

	speed, airDashes, glideUntil, lockUntil, flipUntil = M.BaseSpeed, 1, 0, 0, 0
	setState("Run")
	hum, root = h, r
end

function MovementController.shake(secs: number)
	shake = secs
end

function MovementController.init(remotes: Folder)
	abilityRemote = remotes:WaitForChild("Ability") :: RemoteEvent
	flowRemote = remotes:WaitForChild("FlowState") :: RemoteEvent
	pickRemote = remotes:WaitForChild("PickElement") :: RemoteEvent

	player.CharacterAdded:Connect(function(char)
		hum, root = nil, nil
		setupCharacter(char)
	end)
	if player.Character then task.spawn(setupCharacter, player.Character) end

	local numberKeys = {
		[Enum.KeyCode.One] = 1, [Enum.KeyCode.Two] = 2, [Enum.KeyCode.Three] = 3,
		[Enum.KeyCode.Four] = 4, [Enum.KeyCode.Five] = 5,
	}
	UserInputService.InputBegan:Connect(function(input, processed)
		if UserInputService:GetFocusedTextBox() then return end
		local k = input.KeyCode
		-- jump keys are often marked processed by the default controls, so check them first
		if k == Enum.KeyCode.Space or k == Enum.KeyCode.ButtonA then
			onJump()
			return
		end
		if processed then return end
		if k == Enum.KeyCode.LeftShift or k == Enum.KeyCode.ButtonX then
			tryDash()
		elseif k == Enum.KeyCode.C or k == Enum.KeyCode.LeftControl or k == Enum.KeyCode.ButtonB then
			slideHeld = true
			if root and state == "Run" and grounded() then startSlide() end
		elseif k == Enum.KeyCode.E or k == Enum.KeyCode.Q or k == Enum.KeyCode.ButtonY then
			useAbility()
		elseif numberKeys[k] then
			MovementController.pick(Config.ElementOrder[numberKeys[k]])
		end
	end)
	UserInputService.InputEnded:Connect(function(input)
		local k = input.KeyCode
		if k == Enum.KeyCode.C or k == Enum.KeyCode.LeftControl or k == Enum.KeyCode.ButtonB then
			slideHeld = false
		end
	end)

	RunService.Heartbeat:Connect(step)
	RunService:BindToRenderStep("FlowCamera", Enum.RenderPriority.Camera.Value + 1, cameraStep)
end

function MovementController.pick(name: string)
	pickRemote:FireServer(name)
end

return MovementController
