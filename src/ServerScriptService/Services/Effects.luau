--!strict
-- Small server helpers shared by the services: visual bursts, bolts, character raycast filter.
local Players = game:GetService("Players")
local TweenService = game:GetService("TweenService")
local Debris = game:GetService("Debris")

local Effects = {}

local folder = Instance.new("Folder")
folder.Name = "Effects"
folder.Parent = workspace
Effects.Folder = folder

-- A neon part that never blocks movement, raycasts or touches.
function Effects.ghost(shape: Enum.PartType, size: Vector3, cf: CFrame, color: Color3, material: Enum.Material?): Part
	local p = Instance.new("Part")
	p.Shape = shape
	p.Anchored = true
	p.CanCollide = false
	p.CanQuery = false
	p.CanTouch = false
	p.Size = size
	p.CFrame = cf
	p.Color = color
	p.Material = material or Enum.Material.Neon
	p.Parent = folder
	return p
end

function Effects.burst(pos: Vector3, color: Color3, radius: number, time: number?, material: Enum.Material?)
	local t = time or 0.4
	local s = Effects.ghost(Enum.PartType.Ball, Vector3.one, CFrame.new(pos), color, material)
	s.Transparency = 0.2
	TweenService:Create(s, TweenInfo.new(t, Enum.EasingStyle.Quart, Enum.EasingDirection.Out), {
		Size = Vector3.one * radius * 2,
		Transparency = 1,
	}):Play()
	Debris:AddItem(s, t + 0.1)
end

function Effects.ring(pos: Vector3, color: Color3, diameter: number, time: number)
	local r = Effects.ghost(Enum.PartType.Cylinder, Vector3.new(0.3, 2, 2), CFrame.new(pos) * CFrame.Angles(0, 0, math.rad(90)), color)
	r.Transparency = 0.2
	TweenService:Create(r, TweenInfo.new(time, Enum.EasingStyle.Quad, Enum.EasingDirection.Out), {
		Size = Vector3.new(0.3, diameter, diameter),
		Transparency = 1,
	}):Play()
	Debris:AddItem(r, time + 0.1)
end

-- Zig-zag lightning between two points.
function Effects.bolt(from: Vector3, to: Vector3, color: Color3)
	local points = { from }
	for i = 1, 5 do
		local p = from:Lerp(to, i / 6)
		table.insert(points, p + Vector3.new(math.random() - 0.5, math.random() - 0.5, math.random() - 0.5) * 5)
	end
	table.insert(points, to)
	for i = 1, #points - 1 do
		local a, b = points[i], points[i + 1]
		local len = (b - a).Magnitude
		local seg = Effects.ghost(Enum.PartType.Block, Vector3.new(0.5, 0.5, len), CFrame.lookAt(a, b) * CFrame.new(0, 0, -len / 2), color)
		TweenService:Create(seg, TweenInfo.new(0.35), { Transparency = 1 }):Play()
		Debris:AddItem(seg, 0.4)
	end
end

-- A short light flash: makes impacts light up the arena around them.
function Effects.flash(pos: Vector3, color: Color3, range: number, time: number)
	local holder = Effects.ghost(Enum.PartType.Block, Vector3.one, CFrame.new(pos), color)
	holder.Transparency = 1
	local light = Instance.new("PointLight")
	light.Color = color
	light.Range = range
	light.Brightness = 6
	light.Shadows = false
	light.Parent = holder
	TweenService:Create(light, TweenInfo.new(time, Enum.EasingStyle.Quad, Enum.EasingDirection.Out), { Brightness = 0 }):Play()
	Debris:AddItem(holder, time + 0.1)
end

-- One-shot particle burst at a point.
function Effects.particles(pos: Vector3, color: Color3, count: number, speed: number, size: number, life: number, drag: number?)
	local holder = Effects.ghost(Enum.PartType.Block, Vector3.one, CFrame.new(pos), color)
	holder.Transparency = 1
	local e = Instance.new("ParticleEmitter")
	e.Color = ColorSequence.new(color)
	e.LightEmission = 0.8
	e.Size = NumberSequence.new({ NumberSequenceKeypoint.new(0, size), NumberSequenceKeypoint.new(1, 0) })
	e.Transparency = NumberSequence.new(0.1, 1)
	e.Lifetime = NumberRange.new(life * 0.5, life)
	e.Speed = NumberRange.new(speed * 0.4, speed)
	e.SpreadAngle = Vector2.new(180, 180)
	e.Drag = drag or 4
	e.Rate = 0
	e.Parent = holder
	e:Emit(count)
	Debris:AddItem(holder, life + 0.2)
end

-- Rock chunks thrown out from a point (they fall through the floor and vanish).
function Effects.debris(pos: Vector3, color: Color3, count: number, power: number)
	for _ = 1, count do
		local s = math.random() * 1.2 + 0.6
		local rock = Instance.new("Part")
		rock.Size = Vector3.new(s, s * 0.8, s)
		rock.CFrame = CFrame.new(pos) * CFrame.Angles(math.random() * 6, math.random() * 6, math.random() * 6)
		rock.Color = color
		rock.Material = Enum.Material.Rock
		rock.CanCollide = false
		rock.CanQuery = false
		rock.CanTouch = false
		rock.Massless = true
		local a = math.random() * math.pi * 2
		rock.AssemblyLinearVelocity = Vector3.new(math.cos(a) * power, power * (0.8 + math.random()), math.sin(a) * power)
		rock.AssemblyAngularVelocity = Vector3.new(math.random() - 0.5, math.random() - 0.5, math.random() - 0.5) * 20
		rock.Parent = folder
		TweenService:Create(rock, TweenInfo.new(0.5, Enum.EasingStyle.Linear, Enum.EasingDirection.In, 0, false, 0.9), { Transparency = 1 }):Play()
		Debris:AddItem(rock, 1.5)
	end
end

-- The standard layered hit: core flash, shockwave ring, sparks and light, in one call.
function Effects.impact(pos: Vector3, color: Color3, scale: number)
	Effects.burst(pos, Color3.new(1, 1, 1), 2.5 * scale, 0.15)
	Effects.burst(pos, color, 7 * scale, 0.4)
	Effects.ring(pos, color, 34 * scale, 0.55)
	Effects.particles(pos, color, math.floor(24 * scale), 45 * scale, 0.5, 0.5)
	Effects.flash(pos, color, 22 * scale, 0.45)
end

function Effects.characterFilter(): RaycastParams
	local list = {}
	for _, p in Players:GetPlayers() do
		if p.Character then table.insert(list, p.Character) end
	end
	local params = RaycastParams.new()
	params.FilterType = Enum.RaycastFilterType.Exclude
	params.FilterDescendantsInstances = list
	return params
end

function Effects.root(player: Player): BasePart?
	local char = player.Character
	return if char then char:FindFirstChild("HumanoidRootPart") :: BasePart? else nil
end

return Effects
