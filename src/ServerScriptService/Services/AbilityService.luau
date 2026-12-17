--!strict
-- Element abilities. The client moves its own character instantly (feels responsive);
-- the server checks the cooldown and owns everything that touches other players.
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local TweenService = game:GetService("TweenService")
local Debris = game:GetService("Debris")

local Config = require(ReplicatedStorage.Shared.Config)
local Effects = require(script.Parent.Effects)

local A = Config.Abilities
local AbilityService = {}

local lastUse: { [Player]: number } = {}

local function now(): number
	return workspace:GetServerTimeNow()
end

local function slow(p: Player, secs: number)
	p:SetAttribute("SlowUntil", math.max((p:GetAttribute("SlowUntil") :: number?) or 0, now() + secs))
end

local function groundY(pos: Vector3): number
	local hit = workspace:Raycast(pos, Vector3.new(0, -60, 0), Effects.characterFilter())
	return if hit then hit.Position.Y else pos.Y - 3
end

local function othersNear(caster: Player, pos: Vector3, radius: number): { Player }
	local list = {}
	for _, p in Players:GetPlayers() do
		local root = Effects.root(p)
		if p ~= caster and root and (root.Position - pos).Magnitude < radius then
			table.insert(list, p)
		end
	end
	return list
end

local Abilities: { [string]: (Player, BasePart, any) -> () } = {}

-- Moment the cast animation lands its strike (after the wind-up), so effects hit on that frame.
local STRIKE_DELAY = A.CastTime * 0.22

function Abilities.Fire(caster, root)
	local color = Config.Elements.Fire.Color
	local hot = Color3.fromRGB(255, 220, 80)
	-- ignition: a blast behind the caster as they launch
	local back = root.Position - root.CFrame.LookVector * 2
	Effects.impact(back, color, 0.7)
	Effects.particles(back, hot, 30, 30, 0.6, 0.7)

	local segs: { BasePart } = {}
	local start = os.clock()
	while os.clock() - start < A.FireTrailLife do
		if os.clock() - start < A.FireTrailTime and root.Parent then
			local p = root.Position
			local seg = Effects.ghost(Enum.PartType.Block, Vector3.new(6, 0.4, 6), CFrame.new(p.X, groundY(p) + 0.2, p.Z), color)
			local fire = Instance.new("Fire")
			fire.Heat = 9
			fire.Size = 5
			fire.Color = color
			fire.SecondaryColor = hot
			fire.Parent = seg
			local glow = Instance.new("PointLight")
			glow.Color = color
			glow.Range = 10
			glow.Brightness = 2
			glow.Parent = seg
			TweenService:Create(seg, TweenInfo.new(A.FireTrailLife), { Transparency = 1 }):Play()
			TweenService:Create(glow, TweenInfo.new(A.FireTrailLife), { Brightness = 0 }):Play()
			task.delay(A.FireTrailLife - 0.8, function() fire.Enabled = false end) -- flames die down before the floor fades
			Debris:AddItem(seg, A.FireTrailLife)
			table.insert(segs, seg)
		end
		for _, p in Players:GetPlayers() do
			local r = Effects.root(p)
			if p == caster or not r then continue end
			for _, seg in segs do
				if (r.Position - seg.Position).Magnitude < 5 then
					if ((p:GetAttribute("SlowUntil") :: number?) or 0) < now() then
						Effects.particles(r.Position, hot, 10, 18, 0.4, 0.4) -- singed
					end
					slow(p, A.FireSlow)
					break
				end
			end
		end
		task.wait(0.07)
	end
end

function Abilities.Frost(caster, root)
	local color = Config.Elements.Frost.Color
	task.wait(STRIKE_DELAY) -- the slam
	if not root.Parent then return end
	local pos = root.Position
	local gy = groundY(pos)
	local ground = Vector3.new(pos.X, gy, pos.Z)
	Effects.burst(pos, Color3.new(1, 1, 1), 4, 0.15)
	Effects.burst(pos, color, A.FrostRadius, 0.45, Enum.Material.Ice)
	Effects.ring(ground + Vector3.new(0, 0.3, 0), color, A.FrostRadius * 2, 0.5)
	Effects.particles(ground + Vector3.new(0, 1, 0), Color3.fromRGB(230, 250, 255), 60, 50, 0.45, 1.1, 2)
	Effects.flash(pos, color, 40, 0.6)

	-- frozen ground that lingers and melts
	local frost = Effects.ghost(Enum.PartType.Cylinder, Vector3.new(0.2, 2, 2), CFrame.new(ground + Vector3.new(0, 0.12, 0)) * CFrame.Angles(0, 0, math.rad(90)), color, Enum.Material.Ice)
	frost.Transparency = 0.25
	TweenService:Create(frost, TweenInfo.new(0.25, Enum.EasingStyle.Quart), { Size = Vector3.new(0.2, A.FrostRadius * 2, A.FrostRadius * 2) }):Play()
	TweenService:Create(frost, TweenInfo.new(1.6, Enum.EasingStyle.Quad, Enum.EasingDirection.In, 0, false, 1), { Transparency = 1 }):Play()
	Debris:AddItem(frost, 2.7)

	for _, p in othersNear(caster, pos, A.FrostRadius) do
		slow(p, A.FrostSlow)
		local r = Effects.root(p)
		if r then
			Effects.burst(r.Position, color, 4, 0.6, Enum.Material.Ice)
			Effects.particles(r.Position, Color3.fromRGB(230, 250, 255), 16, 14, 0.35, 0.8)
		end
	end
	-- ice shards erupt in a ring, staggered outward
	for i = 1, 12 do
		local a = i / 12 * math.pi * 2
		local at = ground + Vector3.new(math.cos(a), 0, math.sin(a)) * (7 + (i % 2) * 4)
		local shard = Effects.ghost(Enum.PartType.Block, Vector3.new(1.5, 0.5, 1.5),
			CFrame.new(at) * CFrame.Angles(math.rad(18), a, 0), color, Enum.Material.Ice)
		local h = 5 + (i % 3) * 2
		TweenService:Create(shard, TweenInfo.new(0.18, Enum.EasingStyle.Back, Enum.EasingDirection.Out, 0, false, (i % 2) * 0.05), { Size = Vector3.new(1.5, h, 1.5) }):Play()
		TweenService:Create(shard, TweenInfo.new(0.8, Enum.EasingStyle.Linear, Enum.EasingDirection.In, 0, false, 0.9), { Transparency = 1 }):Play()
		Debris:AddItem(shard, 1.8)
	end
end

function Abilities.Wind(_caster, root)
	local color = Config.Elements.Wind.Color
	local start = root.Position - Vector3.new(0, 2.5, 0)
	Effects.ring(start, color, 26, 0.45)
	Effects.particles(start, Color3.fromRGB(220, 255, 230), 30, 35, 0.7, 0.8)
	-- a spiralling column of rings that follows the caster up
	for i = 1, 8 do
		if not root.Parent then break end
		local p = root.Position - Vector3.new(0, 3, 0)
		local r = Effects.ghost(Enum.PartType.Cylinder, Vector3.new(0.25, 6, 6),
			CFrame.new(p) * CFrame.Angles(0, i * 0.8, math.rad(90)) * CFrame.Angles(math.rad(12), 0, 0), color)
		r.Transparency = 0.3
		TweenService:Create(r, TweenInfo.new(0.5, Enum.EasingStyle.Quad, Enum.EasingDirection.Out), {
			Size = Vector3.new(0.25, 14 + i, 14 + i),
			Transparency = 1,
		}):Play()
		Debris:AddItem(r, 0.55)
		task.wait(0.06)
	end
end

function Abilities.Earth(_caster, root)
	local color = Config.Elements.Earth.Color
	task.wait(STRIKE_DELAY) -- the stomp
	if not root.Parent then return end
	local p = root.Position
	local gy = groundY(p)
	local ground = Vector3.new(p.X, gy, p.Z)
	local h = A.EarthPillarHeight
	local pillar = Instance.new("Part")
	pillar.Anchored = true
	pillar.Size = Vector3.new(11, 1, 11)
	pillar.CFrame = CFrame.new(p.X, gy - 0.5, p.Z)
	pillar.Color = color
	pillar.Material = Enum.Material.Rock
	pillar.Parent = Effects.Folder -- CanQuery stays on: it's a real wall to run on
	-- molten seam near the top
	local seam = Effects.ghost(Enum.PartType.Block, Vector3.new(11.3, 0.5, 11.3), CFrame.new(p.X, gy, p.Z), Color3.fromRGB(255, 140, 50))
	TweenService:Create(pillar, TweenInfo.new(0.3, Enum.EasingStyle.Back), {
		Size = Vector3.new(11, h, 11),
		CFrame = CFrame.new(p.X, gy + h / 2, p.Z),
	}):Play()
	TweenService:Create(seam, TweenInfo.new(0.3, Enum.EasingStyle.Back), { CFrame = CFrame.new(p.X, gy + h - 2, p.Z) }):Play()
	Effects.impact(ground + Vector3.new(0, 0.5, 0), color, 1)
	Effects.debris(ground + Vector3.new(0, 1, 0), color, 10, 35)
	Effects.particles(ground + Vector3.new(0, 1, 0), Color3.fromRGB(150, 130, 110), 40, 30, 1.2, 1.2, 3) -- dust cloud
	task.delay(A.EarthPillarLife, function()
		TweenService:Create(pillar, TweenInfo.new(0.6), {
			Size = Vector3.new(11, 1, 11),
			CFrame = CFrame.new(p.X, gy - 0.5, p.Z),
		}):Play()
		TweenService:Create(seam, TweenInfo.new(0.6), { CFrame = CFrame.new(p.X, gy - 1, p.Z), Transparency = 1 }):Play()
		Effects.particles(ground + Vector3.new(0, 1, 0), Color3.fromRGB(150, 130, 110), 20, 15, 1, 1, 3)
		Debris:AddItem(pillar, 0.7)
		Debris:AddItem(seam, 0.7)
	end)
end

function Abilities.Storm(caster, root, payload)
	-- never trust the client: check types and that the blink is in range of where they are
	if typeof(payload) ~= "table" then return end
	local from, to = payload.from, payload.to
	if typeof(from) ~= "Vector3" or typeof(to) ~= "Vector3" then return end
	if (to - from).Magnitude > A.StormRange + 5 or (root.Position - from).Magnitude > 25 then return end
	local color = Config.Elements.Storm.Color
	Effects.bolt(from, to, color)
	Effects.bolt(from, to, Color3.new(1, 1, 1))
	Effects.burst(from, color, 6, 0.3)
	Effects.flash(from, color, 25, 0.3)
	Effects.particles(from, color, 18, 30, 0.35, 0.35)
	Effects.impact(to, color, 0.8)
	-- scorch mark where they land
	local scorch = Effects.ghost(Enum.PartType.Cylinder, Vector3.new(0.15, 9, 9),
		CFrame.new(to.X, groundY(to) + 0.1, to.Z) * CFrame.Angles(0, 0, math.rad(90)), Color3.fromRGB(40, 30, 60), Enum.Material.SmoothPlastic)
	scorch.Transparency = 0.3
	TweenService:Create(scorch, TweenInfo.new(1.5, Enum.EasingStyle.Quad, Enum.EasingDirection.In, 0, false, 0.5), { Transparency = 1 }):Play()
	Debris:AddItem(scorch, 2.1)
	for _, p in othersNear(caster, to, A.StormJoltRadius) do
		slow(p, A.StormJolt)
		local r = Effects.root(p)
		if r then Effects.bolt(to, r.Position, color) end -- arcs to whoever got jolted
	end
end

function AbilityService.init(remotes: Folder)
	local remote = remotes:WaitForChild("Ability") :: RemoteEvent
	remote.OnServerEvent:Connect(function(p, payload)
		local name = p:GetAttribute("Element") :: string?
		if not name or not Abilities[name] then return end
		if ((p:GetAttribute("StunUntil") :: number?) or 0) > now() then return end
		local cd = Config.cooldown(name, p:GetAttribute("IsIt") == true, ReplicatedStorage:GetAttribute("Frenzy") == true)
		local t = os.clock()
		if t - (lastUse[p] or -math.huge) < cd - 0.3 then return end -- 0.3s slack for latency
		local root = Effects.root(p)
		if not root then return end
		lastUse[p] = t
		task.spawn(Abilities[name], p, root, payload)
	end)
	Players.PlayerRemoving:Connect(function(p)
		lastUse[p] = nil
	end)
end

return AbilityService
