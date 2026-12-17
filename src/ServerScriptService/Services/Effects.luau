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
