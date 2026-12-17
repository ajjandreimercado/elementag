--!strict
-- Leaderstats, element choice, element aura, and the IT highlight.
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Config = require(ReplicatedStorage.Shared.Config)
local Effects = require(script.Parent.Effects)

local PlayerService = {}

local function refreshAura(p: Player)
	local root = Effects.root(p)
	local el = Config.Elements[p:GetAttribute("Element") :: string]
	if not root or not el then return end
	if not root:FindFirstChild("ElementAura") then
		local a = Instance.new("ParticleEmitter")
		a.Name = "ElementAura"
		a.Rate = 14
		a.Lifetime = NumberRange.new(0.5, 0.9)
		a.Speed = NumberRange.new(1, 3)
		a.SpreadAngle = Vector2.new(180, 180)
		a.LightEmission = 1
		a.Size = NumberSequence.new(0.6, 0)
		a.Transparency = NumberSequence.new(0.2, 1)
		a.Parent = root
		local l = Instance.new("PointLight")
		l.Name = "ElementLight"
		l.Range = 10
		l.Brightness = 1.5
		l.Parent = root
	end
	local aura = root:FindFirstChild("ElementAura") :: ParticleEmitter
	local light = root:FindFirstChild("ElementLight") :: PointLight
	aura.Color = ColorSequence.new(el.Color)
	light.Color = el.Color
end

local function refreshIt(p: Player)
	local char = p.Character
	if not char then return end
	local isIt = p:GetAttribute("IsIt") == true
	local highlight = char:FindFirstChild("ItHighlight")
	local billboard = char:FindFirstChild("ItTag")
	if isIt and not highlight then
		local h = Instance.new("Highlight")
		h.Name = "ItHighlight"
		h.FillColor = Color3.fromRGB(255, 40, 60)
		h.OutlineColor = Color3.new(1, 1, 1)
		h.FillTransparency = 0.45
		h.Parent = char
		local b = Instance.new("BillboardGui")
		b.Name = "ItTag"
		b.Size = UDim2.fromOffset(120, 50)
		b.StudsOffset = Vector3.new(0, 4, 0)
		b.AlwaysOnTop = true
		b.Adornee = char:FindFirstChild("Head") :: BasePart?
		local t = Instance.new("TextLabel")
		t.Size = UDim2.fromScale(1, 1)
		t.BackgroundTransparency = 1
		t.Text = "IT"
		t.TextScaled = true
		t.Font = Enum.Font.GothamBlack
		t.TextColor3 = Color3.fromRGB(255, 60, 80)
		t.TextStrokeTransparency = 0
		t.Parent = b
		b.Parent = char
	elseif not isIt then
		if highlight then highlight:Destroy() end
		if billboard then billboard:Destroy() end
	end
end

local function onPlayerAdded(p: Player)
	local stats = Instance.new("Folder")
	stats.Name = "leaderstats"
	for _, name in { "Score", "Tags" } do
		local v = Instance.new("IntValue")
		v.Name = name
		v.Parent = stats
	end
	stats.Parent = p

	p:SetAttribute("Element", Config.ElementOrder[math.random(#Config.ElementOrder)])
	p:GetAttributeChangedSignal("Element"):Connect(function() refreshAura(p) end)
	p:GetAttributeChangedSignal("IsIt"):Connect(function() refreshIt(p) end)
	local function onCharacter(char: Model)
		char:WaitForChild("HumanoidRootPart")
		refreshAura(p)
		refreshIt(p)
	end
	p.CharacterAdded:Connect(onCharacter)
	if p.Character then task.spawn(onCharacter, p.Character) end
end

function PlayerService.init(remotes: Folder)
	local pick = remotes:WaitForChild("PickElement") :: RemoteEvent
	pick.OnServerEvent:Connect(function(p, name)
		-- validate: a known element, and only outside a round
		if typeof(name) == "string" and Config.Elements[name] and not p:GetAttribute("InRound") then
			p:SetAttribute("Element", name)
		end
	end)
	-- Movement pose for the procedural animations: copy it onto the character so every client sees it.
	local flow = remotes:WaitForChild("FlowState") :: RemoteEvent
	flow.OnServerEvent:Connect(function(p, pose, side, seq)
		local char = p.Character
		if not char or typeof(pose) ~= "string" or not Config.Poses[pose] then return end
		if typeof(side) ~= "number" or typeof(seq) ~= "number" then return end
		char:SetAttribute("Flow", pose)
		char:SetAttribute("FlowSide", math.clamp(math.floor(side), -1, 2))
		char:SetAttribute("FlowSeq", math.floor(seq) % 1000)
	end)

	Players.PlayerAdded:Connect(onPlayerAdded)
	for _, p in Players:GetPlayers() do
		task.spawn(onPlayerAdded, p) -- Studio fast-start
	end
end

return PlayerService
