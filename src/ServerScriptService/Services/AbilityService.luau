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

function Abilities.Fire(caster, root)
	local color = Config.Elements.Fire.Color
	local segs: { BasePart } = {}
	local start = os.clock()
	while os.clock() - start < A.FireTrailLife do
		if os.clock() - start < A.FireTrailTime and root.Parent then
			local p = root.Position
			local seg = Effects.ghost(Enum.PartType.Block, Vector3.new(6, 0.4, 6), CFrame.new(p.X, groundY(p) + 0.2, p.Z), color)
			local fire = Instance.new("Fire")
			fire.Heat = 8
			fire.Size = 4
			fire.Color = color
			fire.SecondaryColor = Color3.fromRGB(255, 220, 80)
			fire.Parent = seg
			TweenService:Create(seg, TweenInfo.new(A.FireTrailLife), { Transparency = 1 }):Play()
			Debris:AddItem(seg, A.FireTrailLife)
			table.insert(segs, seg)
		end
		for _, p in Players:GetPlayers() do
			local r = Effects.root(p)
			if p == caster or not r then continue end
			for _, seg in segs do
				if (r.Position - seg.Position).Magnitude < 5 then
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
	local pos = root.Position
	Effects.burst(pos, color, A.FrostRadius, 0.45, Enum.Material.Ice)
	Effects.ring(pos - Vector3.new(0, 2.5, 0), color, A.FrostRadius * 2, 0.5)
	for _, p in othersNear(caster, pos, A.FrostRadius) do
		slow(p, A.FrostSlow)
		local r = Effects.root(p)
		if r then Effects.burst(r.Position, color, 4, 0.6, Enum.Material.Ice) end
	end
	-- ice shards erupt around the caster
	local gy = groundY(pos)
	for i = 1, 10 do
		local a = i / 10 * math.pi * 2
		local at = pos + Vector3.new(math.cos(a), 0, math.sin(a)) * 9
		local shard = Effects.ghost(Enum.PartType.Block, Vector3.new(1.5, 0.5, 1.5),
			CFrame.new(at.X, gy, at.Z) * CFrame.Angles(math.rad(15), a, 0), color, Enum.Material.Ice)
		TweenService:Create(shard, TweenInfo.new(0.2, Enum.EasingStyle.Back), { Size = Vector3.new(1.5, 7, 1.5) }):Play()
		TweenService:Create(shard, TweenInfo.new(1, Enum.EasingStyle.Linear, Enum.EasingDirection.In, 0, false, 0.6), { Transparency = 1 }):Play()
		Debris:AddItem(shard, 1.7)
	end
end

function Abilities.Wind(_caster, root)
	local color = Config.Elements.Wind.Color
	for i = 1, 3 do
		Effects.ring(root.Position - Vector3.new(0, 2.5, 0), color, 18 + i * 8, 0.5)
		task.wait(0.1)
	end
end

function Abilities.Earth(_caster, root)
	local color = Config.Elements.Earth.Color
	local p = root.Position
	local gy = groundY(p)
	local h = A.EarthPillarHeight
	local pillar = Instance.new("Part")
	pillar.Anchored = true
	pillar.Size = Vector3.new(11, 1, 11)
	pillar.CFrame = CFrame.new(p.X, gy - 0.5, p.Z)
	pillar.Color = color
	pillar.Material = Enum.Material.Rock
	pillar.Parent = Effects.Folder -- CanQuery stays on: it's a real wall to run on
	TweenService:Create(pillar, TweenInfo.new(0.3, Enum.EasingStyle.Back), {
		Size = Vector3.new(11, h, 11),
		CFrame = CFrame.new(p.X, gy + h / 2, p.Z),
	}):Play()
	Effects.burst(Vector3.new(p.X, gy, p.Z), color, 12, 0.4)
	Effects.ring(Vector3.new(p.X, gy + 0.3, p.Z), color, 30, 0.5)
	task.delay(A.EarthPillarLife, function()
		TweenService:Create(pillar, TweenInfo.new(0.6), {
			Size = Vector3.new(11, 1, 11),
			CFrame = CFrame.new(p.X, gy - 0.5, p.Z),
		}):Play()
		Debris:AddItem(pillar, 0.7)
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
	Effects.burst(to, color, A.StormJoltRadius, 0.35)
	for _, p in othersNear(caster, to, A.StormJoltRadius) do
		slow(p, A.StormJolt)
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
