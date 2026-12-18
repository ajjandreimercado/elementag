--!strict
-- Builds the arena in code: the central Core with slide ramps, wall-run lanes, jump pads, vault
-- barriers, and a labeled training course with one station per movement mechanic and ability.
-- Plain grey test-environment look with neutral daylight while the game is in development.
local Lighting = game:GetService("Lighting")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Config = require(ReplicatedStorage.Shared.Config)

local ArenaService = {}

local FLOOR = Color3.fromRGB(110, 110, 115)
local STONE = Color3.fromRGB(160, 160, 165)
local PAD = Color3.fromRGB(90, 180, 110) -- flat colours so pads and strips are still easy to spot
local BOOST = Color3.fromRGB(220, 190, 70)
local RUNWALL = Color3.fromRGB(140, 160, 190) -- wall-run / climb / wall-jump surfaces
local LEDGE = Color3.fromRGB(190, 170, 130) -- vault and mantle obstacles
local ABILITY = Color3.fromRGB(150, 190, 150) -- ability gaps and targets
local DIRS = { Vector3.xAxis, -Vector3.xAxis, Vector3.zAxis, -Vector3.zAxis }

local arena: Folder

local function make(class: string, size: Vector3, cf: CFrame, color: Color3, material: Enum.Material?): BasePart
	local p = Instance.new(class) :: BasePart
	p.Anchored = true
	p.Size = size
	p.CFrame = cf
	p.Color = color
	p.Material = material or Enum.Material.SmoothPlastic
	p.TopSurface = Enum.SurfaceType.Smooth
	p.BottomSurface = Enum.SurfaceType.Smooth
	p.Parent = arena
	return p
end

local function jumpPad(pos: Vector3, power: number)
	local p = Instance.new("Part")
	p.Shape = Enum.PartType.Cylinder -- set before Size so the size sticks
	p.Anchored = true
	p.Size = Vector3.new(1, 10, 10)
	p.CFrame = CFrame.new(pos.X, pos.Y + 0.5, pos.Z) * CFrame.Angles(0, 0, math.rad(90))
	p.Color = PAD
	p.Material = Enum.Material.SmoothPlastic
	p:SetAttribute("JumpPad", power)
	p.Parent = arena
end

-- A flat board with a label, facing the arena centre, so each station says what to do there.
local function sign(text: string, pos: Vector3)
	local board = make("Part", Vector3.new(16, 5, 0.4), CFrame.lookAt(pos, Vector3.new(0, pos.Y, 0)), Color3.fromRGB(235, 235, 235))
	board.CanCollide = false
	board.CanQuery = false
	local gui = Instance.new("SurfaceGui")
	gui.Face = Enum.NormalId.Front
	gui.PixelsPerStud = 40
	gui.Parent = board
	local label = Instance.new("TextLabel")
	label.Size = UDim2.fromScale(1, 1)
	label.BackgroundTransparency = 1
	label.TextScaled = true
	label.Font = Enum.Font.GothamBold
	label.TextColor3 = Color3.fromRGB(40, 40, 45)
	label.Text = text
	label.Parent = gui
end

local function box(size: Vector3, center: Vector3, color: Color3): BasePart
	return make("Part", size, CFrame.new(center), color)
end

-- A box resting on the floor: give its footprint centre and height.
local function block(sx: number, h: number, sz: number, x: number, z: number, color: Color3): BasePart
	return box(Vector3.new(sx, h, sz), Vector3.new(x, h / 2, z), color)
end

local function buildLighting()
	Lighting.ClockTime = 14
	Lighting.Brightness = 2
	Lighting.Ambient = Color3.fromRGB(70, 70, 70)
	Lighting.OutdoorAmbient = Color3.fromRGB(128, 128, 128)
end

function ArenaService.init()
	-- clear the default template so our arena is the only world
	for _, child in workspace:GetChildren() do
		if child.Name == "Baseplate" or child:IsA("SpawnLocation") then child:Destroy() end
	end
	arena = Instance.new("Folder")
	arena.Name = "Arena"
	arena.Parent = workspace

	buildLighting()

	-- floor
	make("Part", Vector3.new(424, 4, 424), CFrame.new(0, -2, 0), FLOOR)

	-- perimeter walls: tall and wall-runnable
	for _, d in DIRS do
		local cf = CFrame.lookAt(d * 212 + Vector3.new(0, 30, 0), Vector3.new(0, 30, 0))
		make("Part", Vector3.new(424, 60, 4), cf, STONE)
	end

	-- the Core: central plateau, spire and four slide ramps with boost strips at the foot
	make("Part", Vector3.new(60, 20, 60), CFrame.new(0, 10, 0), STONE)
	for _, d in DIRS do
		local rampPos = d * 60 + Vector3.new(0, 10, 0)
		-- WedgePart's high edge is at local +Z, so looking outward puts the top against the Core
		make("WedgePart", Vector3.new(24, 20, 60), CFrame.lookAt(rampPos, rampPos + d), STONE)
		local stripPos = d * 100 + Vector3.new(0, 0.1, 0)
		local strip = make("Part", Vector3.new(14, 0.2, 20), CFrame.lookAt(stripPos, stripPos + d), BOOST)
		strip:SetAttribute("Boost", 60)
	end
	make("Part", Vector3.new(8, 70, 8), CFrame.new(0, 55, 0), STONE)

	local spawn = Instance.new("SpawnLocation")
	spawn.Anchored = true
	spawn.Size = Vector3.new(14, 1, 14)
	spawn.CFrame = CFrame.new(0, 20.5, 18)
	spawn.Color = Color3.fromRGB(200, 200, 205)
	spawn.Material = Enum.Material.SmoothPlastic
	spawn.Duration = 0
	spawn.Parent = arena

	-- diagonal wall-run lanes
	for k = 0, 3 do
		local a = math.rad(45 + 90 * k)
		local c = Vector3.new(math.cos(a), 0, math.sin(a)) * 125
		local base = CFrame.lookAt(c, Vector3.zero)
		for _, side in { -1, 1 } do
			local w = base * CFrame.new(side * 9, 16, 0)
			make("Part", Vector3.new(2, 32, 80), w, STONE)
		end
	end

	-- ground jump pads
	for k = 0, 5 do
		local a = math.rad(30 + 60 * k)
		jumpPad(Vector3.new(math.cos(a), 0, math.sin(a)) * 95, 150)
	end

	-- low barriers around the Core to speed-vault in a chase
	for k = 0, 3 do
		local a = math.rad(45 + 90 * k)
		local c = Vector3.new(math.cos(a), 0, math.sin(a)) * 72
		local cf = CFrame.lookAt(c, Vector3.zero) * CFrame.Angles(0, math.rad(90), 0)
		make("Part", Vector3.new(12, 3, 2), cf * CFrame.new(0, 1.5, 0), LEDGE)
	end

	-- TRAINING COURSE: one station per mechanic, sized to the thresholds in Config.Movement
	-- (vault <= 3.8 tall at speed > 20, mantle <= 7.5, wall-run needs a wall within WallReach while
	-- airborne, roll needs a fall faster than RollLanding at speed). Ability gaps sit on mantle-height
	-- (6.5) platforms: miss the jump and you land on the floor and walk back.

	-- North line (z = 160, run toward +X): mantle stairs -> slide chute -> boost -> vaults -> mantles -> roll drop
	for i, h in { 6, 12, 18 } do
		block(16, h, 8, -180, 128 + (i - 1) * 8 + 4, LEDGE)
	end
	block(16, 24, 16, -180, 160, STONE)
	sign("MANTLE UP the steps", Vector3.new(-180, 4, 118))
	local chute = Vector3.new(-137, 12, 160) -- WedgePart's high edge is at local +Z, so this slopes down toward +X
	make("WedgePart", Vector3.new(14, 24, 70), CFrame.lookAt(chute, chute + Vector3.xAxis), STONE)
	sign("HOLD C: SLIDE DOWNHILL to gain speed", Vector3.new(-137, 4, 145))
	local strip = make("Part", Vector3.new(14, 0.2, 20), CFrame.lookAt(Vector3.new(-92, 0.1, 160), Vector3.new(-91, 0.1, 160)), BOOST)
	strip:SetAttribute("Boost", 60)
	for _, x in { -62, -38, -14 } do
		block(2, 3, 14, x, 160, LEDGE)
	end
	sign("RUN AT THE BARRIERS: SPEED VAULT", Vector3.new(-38, 4, 145))
	block(12, 6.5, 16, 10, 160, LEDGE)
	block(12, 13, 16, 22, 160, LEDGE)
	block(30, 19.5, 16, 43, 160, STONE)
	sign("MANTLE x3, then RUN OFF FAST: ROLL", Vector3.new(30, 4, 145))

	-- South line (z = -160, run toward +X): wall-run gap -> wall climb -> wall-jump chimney -> air-dash gap
	block(16, 6.5, 10, -180, -161, ABILITY)
	box(Vector3.new(70, 30, 2), Vector3.new(-138, 15, -167.5), RUNWALL)
	block(16, 6.5, 10, -100, -161, ABILITY)
	sign("JUMP ALONG THE WALL: WALL-RUN the gap", Vector3.new(-140, 4, -145))
	block(20, 16, 12, -40, -160, RUNWALL)
	sign("RUN STRAIGHT AT IT: WALL CLIMB (Space = backflip off)", Vector3.new(-40, 4, -145))
	block(4, 36, 16, 20, -160, RUNWALL)
	block(4, 36, 16, 34, -160, RUNWALL)
	sign("JUMP BETWEEN THE WALLS: WALL-JUMP up", Vector3.new(27, 4, -145))
	block(16, 6.5, 16, 80, -160, ABILITY)
	block(16, 6.5, 16, 122, -160, ABILITY)
	sign("JUMP, then SHIFT in the air: AIR DASH", Vector3.new(101, 4, -145))

	-- East line (x = 160, run toward +Z): ability gaps and targets
	block(16, 6.5, 16, 160, -90, ABILITY)
	block(16, 6.5, 16, 160, -40, ABILITY)
	sign("STORM (5), E: BLINK across", Vector3.new(145, 4, -65))
	block(16, 6.5, 16, 160, -10, ABILITY)
	block(16, 6.5, 16, 160, 36, ABILITY)
	sign("FIRE (1), E: INFERNO RUSH across", Vector3.new(145, 4, 13))
	block(16, 30, 16, 160, 80, ABILITY)
	sign("EARTH (4), E: launch onto the top", Vector3.new(145, 4, 80))

	-- West line (x = -160): Wind glide, pad to sky platform
	local windSpot = Instance.new("Part")
	windSpot.Shape = Enum.PartType.Cylinder
	windSpot.Anchored = true
	windSpot.Size = Vector3.new(0.2, 10, 10)
	windSpot.CFrame = CFrame.new(-160, 0.1, -80) * CFrame.Angles(0, 0, math.rad(90))
	windSpot.Color = ABILITY
	windSpot.Material = Enum.Material.SmoothPlastic
	windSpot.Parent = arena
	box(Vector3.new(16, 2, 16), Vector3.new(-160, 20, -20), ABILITY)
	sign("WIND (3), E here, then GLIDE to the platform", Vector3.new(-145, 4, -80))
	jumpPad(Vector3.new(-160, 0, 40), 150)
	box(Vector3.new(16, 2, 16), Vector3.new(-160, 45, 58), ABILITY)
	sign("JUMP PAD: steer onto the sky platform", Vector3.new(-145, 4, 40))

	-- Frost: a floor ring showing the nova's reach
	local ring = Instance.new("Part")
	ring.Shape = Enum.PartType.Cylinder
	ring.Anchored = true
	ring.CanCollide = false
	ring.Size = Vector3.new(0.1, Config.Abilities.FrostRadius * 2, Config.Abilities.FrostRadius * 2)
	ring.CFrame = CFrame.new(160, 0.06, 160) * CFrame.Angles(0, 0, math.rad(90))
	ring.Color = Color3.fromRGB(170, 205, 225)
	ring.Material = Enum.Material.SmoothPlastic
	ring.Parent = arena
	sign("FROST (2), E: anyone inside the ring is slowed", Vector3.new(140, 4, 140))
end

-- A random open spot on the ground, for round starts.
function ArenaService.randomSpot(filter: RaycastParams): Vector3
	for _ = 1, 25 do
		local a = math.random() * math.pi * 2
		local r = 60 + math.random() * 130
		local hit = workspace:Raycast(Vector3.new(math.cos(a) * r, 150, math.sin(a) * r), Vector3.new(0, -200, 0), filter)
		if hit and hit.Position.Y < 1 then
			return hit.Position + Vector3.new(0, 4, 0)
		end
	end
	return Vector3.new(0, 24, 0)
end

return ArenaService
