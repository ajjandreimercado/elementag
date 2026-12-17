--!strict
-- Builds the neon arena in code: ramps to slide down, wall-run lanes, wall-jump gauntlets,
-- jump pads, boost strips and floating platforms. Also sets the night-neon lighting.
local Lighting = game:GetService("Lighting")

local ArenaService = {}

local FLOOR = Color3.fromRGB(32, 34, 48)
local STONE = Color3.fromRGB(52, 56, 76)
local GLOW = Color3.fromRGB(90, 200, 255)
local GLOW2 = Color3.fromRGB(255, 80, 200)
local PAD = Color3.fromRGB(80, 255, 140)
local BOOST = Color3.fromRGB(255, 220, 60)
local DIRS = { Vector3.xAxis, -Vector3.xAxis, Vector3.zAxis, -Vector3.zAxis }

local arena: Folder

local function make(class: string, size: Vector3, cf: CFrame, color: Color3, material: Enum.Material?): BasePart
	local p = Instance.new(class) :: BasePart
	p.Anchored = true
	p.Size = size
	p.CFrame = cf
	p.Color = color
	p.Material = material or Enum.Material.Slate
	p.TopSurface = Enum.SurfaceType.Smooth
	p.BottomSurface = Enum.SurfaceType.Smooth
	p.Parent = arena
	return p
end

local function neon(size: Vector3, cf: CFrame, color: Color3): BasePart
	local p = make("Part", size, cf, color, Enum.Material.Neon)
	p.CanCollide = false
	return p
end

local function jumpPad(pos: Vector3, power: number)
	local p = Instance.new("Part")
	p.Shape = Enum.PartType.Cylinder -- set before Size so the size sticks
	p.Anchored = true
	p.Size = Vector3.new(1, 10, 10)
	p.CFrame = CFrame.new(pos.X, pos.Y + 0.5, pos.Z) * CFrame.Angles(0, 0, math.rad(90))
	p.Color = PAD
	p.Material = Enum.Material.Neon
	p:SetAttribute("JumpPad", power)
	p.Parent = arena
end

local function buildLighting()
	Lighting.ClockTime = 0.3
	Lighting.Brightness = 2
	Lighting.Ambient = Color3.fromRGB(70, 60, 110)
	Lighting.OutdoorAmbient = Color3.fromRGB(90, 80, 140)
	local atmo = Instance.new("Atmosphere")
	atmo.Density = 0.32
	atmo.Color = Color3.fromRGB(120, 100, 200)
	atmo.Decay = Color3.fromRGB(60, 30, 110)
	atmo.Glare = 0.4
	atmo.Haze = 1.5
	atmo.Parent = Lighting
	local bloom = Instance.new("BloomEffect")
	bloom.Intensity = 1
	bloom.Size = 24
	bloom.Threshold = 0.9
	bloom.Parent = Lighting
	local cc = Instance.new("ColorCorrectionEffect")
	cc.Saturation = 0.15
	cc.Contrast = 0.1
	cc.Parent = Lighting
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

	-- floor + grid
	make("Part", Vector3.new(424, 4, 424), CFrame.new(0, -2, 0), FLOOR)
	local gridColor = GLOW:Lerp(FLOOR, 0.6)
	for i = -200, 200, 40 do
		neon(Vector3.new(0.4, 0.05, 420), CFrame.new(i, 0.03, 0), gridColor)
		neon(Vector3.new(420, 0.05, 0.4), CFrame.new(0, 0.03, i), gridColor)
	end

	-- perimeter walls: tall and wall-runnable
	for _, d in DIRS do
		local cf = CFrame.lookAt(d * 212 + Vector3.new(0, 30, 0), Vector3.new(0, 30, 0))
		make("Part", Vector3.new(424, 60, 4), cf, STONE, Enum.Material.Concrete)
		for _, y in { -22, 0, 22 } do
			neon(Vector3.new(424, 0.6, 0.4), cf * CFrame.new(0, y, -2.1), GLOW2)
		end
	end

	-- the Core: central plateau, spire and four slide ramps with boost strips at the foot
	make("Part", Vector3.new(60, 20, 60), CFrame.new(0, 10, 0), STONE)
	for _, d in DIRS do
		neon(Vector3.new(60, 0.6, 60) - Vector3.new(math.abs(d.X), 0, math.abs(d.Z)) * 59, CFrame.new(d * 30 + Vector3.new(0, 20, 0)), GLOW)
		local rampPos = d * 60 + Vector3.new(0, 10, 0)
		-- WedgePart's high edge is at local +Z, so looking outward puts the top against the Core
		make("WedgePart", Vector3.new(24, 20, 60), CFrame.lookAt(rampPos, rampPos + d), STONE)
		local stripPos = d * 100 + Vector3.new(0, 0.1, 0)
		local strip = neon(Vector3.new(14, 0.2, 20), CFrame.lookAt(stripPos, stripPos + d), BOOST)
		strip.CanCollide = true -- floor rays only see collidable parts
		strip:SetAttribute("Boost", 60)
	end
	make("Part", Vector3.new(8, 70, 8), CFrame.new(0, 55, 0), STONE, Enum.Material.Concrete)
	for y = 30, 85, 11 do
		neon(Vector3.new(8.4, 0.6, 8.4), CFrame.new(0, y, 0), GLOW2)
	end
	local crown = neon(Vector3.new(10, 10, 10), CFrame.new(0, 95, 0), GLOW)
	crown.Shape = Enum.PartType.Ball
	crown.Size = Vector3.new(10, 10, 10)

	local spawn = Instance.new("SpawnLocation")
	spawn.Anchored = true
	spawn.Size = Vector3.new(14, 1, 14)
	spawn.CFrame = CFrame.new(0, 20.5, 18)
	spawn.Color = GLOW
	spawn.Material = Enum.Material.Neon
	spawn.Duration = 0
	spawn.Parent = arena

	-- diagonal wall-run lanes
	for k = 0, 3 do
		local a = math.rad(45 + 90 * k)
		local c = Vector3.new(math.cos(a), 0, math.sin(a)) * 125
		local base = CFrame.lookAt(c, Vector3.zero)
		for _, side in { -1, 1 } do
			local w = base * CFrame.new(side * 9, 16, 0)
			make("Part", Vector3.new(2, 32, 80), w, STONE, Enum.Material.Concrete)
			neon(Vector3.new(2.2, 0.6, 80), w * CFrame.new(0, 16, 0), GLOW)
			neon(Vector3.new(2.2, 0.4, 80), w, GLOW:Lerp(FLOOR, 0.3))
		end
	end

	-- wall-jump gauntlets along ±X: staggered walls to ping-pong up
	for _, sx in { 1, -1 } do
		for i = 0, 4 do
			local x = sx * (118 + i * 18)
			local z = if i % 2 == 0 then 8 else -8
			make("Part", Vector3.new(16, 40, 2), CFrame.new(x, 20, z), STONE, Enum.Material.Concrete)
			neon(Vector3.new(16, 0.6, 2.2), CFrame.new(x, 40, z), GLOW2)
		end
	end

	-- sky trails along ±Z: rising stepping stones ending in a jump pad
	for _, d in { Vector3.zAxis, -Vector3.zAxis } do
		for i = 0, 6 do
			local pos = d * (110 + i * 14) + Vector3.new(if i % 2 == 0 then 10 else -10, 8 + i * 6, 0)
			make("Part", Vector3.new(12, 2, 12), CFrame.new(pos), STONE)
			neon(Vector3.new(12.2, 0.3, 12.2), CFrame.new(pos + Vector3.new(0, 1, 0)), GLOW)
			if i == 6 then jumpPad(pos + Vector3.new(0, 1, 0), 120) end
		end
	end

	-- ground jump pads
	for k = 0, 5 do
		local a = math.rad(30 + 60 * k)
		jumpPad(Vector3.new(math.cos(a), 0, math.sin(a)) * 95, 150)
	end

	-- parkour furniture: low barriers to speed-vault, chest-high ledges to mantle onto
	for k = 0, 3 do
		local a = math.rad(45 + 90 * k)
		local c = Vector3.new(math.cos(a), 0, math.sin(a)) * 72
		local cf = CFrame.lookAt(c, Vector3.zero) * CFrame.Angles(0, math.rad(90), 0)
		make("Part", Vector3.new(12, 3, 2), cf * CFrame.new(0, 1.5, 0), STONE, Enum.Material.Concrete)
		neon(Vector3.new(12.2, 0.3, 2.2), cf * CFrame.new(0, 3, 0), GLOW)
	end
	for k = 0, 7 do
		local a = math.rad(22.5 + 45 * k)
		local c = Vector3.new(math.cos(a), 0, math.sin(a)) * 160
		local cf = CFrame.lookAt(c, Vector3.zero)
		make("Part", Vector3.new(12, 6, 12), cf * CFrame.new(0, 3, 0), STONE)
		neon(Vector3.new(12.2, 0.3, 12.2), cf * CFrame.new(0, 6, 0), GLOW2)
		make("Part", Vector3.new(10, 3, 2), cf * CFrame.new(0, 1.5, 12), STONE, Enum.Material.Concrete) -- vault step in front
	end

	-- scattered floating platforms
	local rng = Random.new(42)
	for _ = 1, 16 do
		local a = rng:NextNumber(0, math.pi * 2)
		local r = rng:NextNumber(60, 185)
		local pos = Vector3.new(math.cos(a) * r, rng:NextNumber(12, 45), math.sin(a) * r)
		make("Part", Vector3.new(rng:NextInteger(8, 16), 2, rng:NextInteger(8, 16)), CFrame.new(pos) * CFrame.Angles(0, a, 0), STONE)
	end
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
