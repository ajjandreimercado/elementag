--!strict
-- Feel layer: sounds for every move, a speed-wind loop, speed lines at the screen edge,
-- and a FLOW combo that counts chained moves.
-- Sounds use rbxasset:// files that ship with every Roblox client, so no uploads are needed.
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local TweenService = game:GetService("TweenService")
local SoundService = game:GetService("SoundService")

local Config = require(ReplicatedStorage.Shared.Config)
local Movement = require(script.Parent.MovementController)

local player = Players.LocalPlayer
local FxController = {}

local SFX = {
	swoosh = "rbxasset://sounds/swoosh.wav",
	jump = "rbxasset://sounds/action_jump.mp3",
	land = "rbxasset://sounds/action_jump_land.mp3",
	ping = "rbxasset://sounds/electronicpingshort.wav",
	wind = "rbxasset://sounds/action_falling.mp3",
}

local function play(id: string, volume: number, pitch: number)
	local s = Instance.new("Sound")
	s.SoundId = id
	s.Volume = volume
	s.PlaybackSpeed = pitch * (0.95 + math.random() * 0.1) -- small variation so repeats don't grate
	s.Parent = SoundService
	s.Ended:Once(function() s:Destroy() end)
	s:Play()
	task.delay(4, function() if s.Parent then s:Destroy() end end)
end

local MOVE_NAMES = {
	WallJump = "WALL JUMP",
	SlideHop = "SLIDE HOP",
	Dash = "DASH",
	Pad = "LAUNCH",
	WallRun = "WALL RUN",
	Ability = "ELEMENT",
	Vault = "VAULT",
	Mantle = "MANTLE",
	Climb = "WALL CLIMB",
}

function FxController.init(remotes: Folder)
	local gui = Instance.new("ScreenGui")
	gui.Name = "ElemenTagFx"
	gui.ResetOnSpawn = false
	gui.IgnoreGuiInset = true
	gui.DisplayOrder = -1 -- under the HUD
	gui.Parent = player:WaitForChild("PlayerGui")

	-- speed lines around the screen edge
	local lines: { { frame: Frame, angle: number, radius: number } } = {}
	for i = 1, 28 do
		local angle = (i / 28) * math.pi * 2 + math.random() * 0.2
		local f = Instance.new("Frame")
		f.AnchorPoint = Vector2.new(0.5, 0.5)
		f.Size = UDim2.fromOffset(3, math.random(120, 260))
		f.Rotation = math.deg(angle) + 90
		f.BorderSizePixel = 0
		f.BackgroundTransparency = 1
		f.Parent = gui
		table.insert(lines, { frame = f, angle = angle, radius = 0.46 + math.random() * 0.08 })
	end

	-- FLOW combo
	local combo, comboUntil = 0, 0
	local comboLabel = Instance.new("TextLabel")
	comboLabel.AnchorPoint = Vector2.new(0.5, 0.5)
	comboLabel.Position = UDim2.fromScale(0.5, 0.72)
	comboLabel.Size = UDim2.fromOffset(400, 50)
	comboLabel.BackgroundTransparency = 1
	comboLabel.Font = Enum.Font.GothamBlack
	comboLabel.TextSize = 34
	comboLabel.TextColor3 = Color3.new(1, 1, 1)
	comboLabel.TextTransparency = 1
	comboLabel.TextStrokeTransparency = 1
	comboLabel.Parent = gui
	local moveLabel = comboLabel:Clone()
	moveLabel.Position = UDim2.fromScale(0.5, 0.76)
	moveLabel.TextSize = 18
	moveLabel.Parent = gui

	local function elementColor(): Color3
		local el = Config.Elements[player:GetAttribute("Element") :: string]
		return if el then el.Color else Color3.new(1, 1, 1)
	end

	local function bumpCombo(kind: string)
		local name = MOVE_NAMES[kind]
		if not name then return end
		combo += 1
		comboUntil = os.clock() + 2.5
		if combo < 2 then return end
		comboLabel.Text = "FLOW x" .. combo
		comboLabel.TextColor3 = Color3.new(1, 1, 1):Lerp(elementColor(), math.clamp(combo / 8, 0, 1))
		comboLabel.TextTransparency, comboLabel.TextStrokeTransparency = 0, 0.4
		comboLabel.TextSize = 34 + math.min(combo, 10) * 2
		comboLabel.Size = UDim2.fromOffset(460, 60)
		TweenService:Create(comboLabel, TweenInfo.new(0.2, Enum.EasingStyle.Back), { Size = UDim2.fromOffset(400, 50) }):Play()
		moveLabel.Text = name
		moveLabel.TextTransparency, moveLabel.TextStrokeTransparency = 0, 0.5
		TweenService:Create(moveLabel, TweenInfo.new(0.5, Enum.EasingStyle.Quad, Enum.EasingDirection.In, 0, false, 0.6), {
			TextTransparency = 1, TextStrokeTransparency = 1,
		}):Play()
		if combo % 5 == 0 then play(SFX.ping, 0.5, 1 + combo / 20) end
	end

	Movement.Event.Event:Connect(function(kind: string, info: any)
		if kind == "Dash" then
			play(SFX.swoosh, 0.6, if info == 0 then 1.2 else 1.5)
		elseif kind == "Vault" or kind == "Mantle" then
			play(SFX.swoosh, 0.4, 0.8)
			play(SFX.land, 0.3, 1.3)
		elseif kind == "Climb" then
			play(SFX.land, 0.35, 1.5)
		elseif kind == "Slide" then
			play(SFX.swoosh, 0.5, 0.6)
		elseif kind == "SlideHop" then
			play(SFX.jump, 0.5, 1.15)
		elseif kind == "WallJump" then
			play(SFX.jump, 0.6, 1.3)
			play(SFX.swoosh, 0.4, 0.9)
		elseif kind == "WallRun" then
			play(SFX.swoosh, 0.3, 1.5)
		elseif kind == "Pad" then
			play(SFX.swoosh, 0.7, 0.7)
			play(SFX.ping, 0.3, 0.8)
		elseif kind == "Ability" then
			local pitch = ({ Fire = 0.8, Frost = 1.4, Wind = 1.1, Earth = 0.6, Storm = 1.7 } :: { [string]: number })[info] or 1
			play(SFX.ping, 0.6, pitch)
			play(SFX.swoosh, 0.5, pitch)
		elseif kind == "Land" then
			local fall = info :: number
			if fall < Config.Movement.HardLanding then play(SFX.land, 0.8, 0.8) end
		end
		bumpCombo(kind)
	end)

	local fx = remotes:WaitForChild("Fx") :: RemoteEvent
	fx.OnClientEvent:Connect(function(kind: string, a: any)
		if kind == "Tag" then
			play(SFX.ping, 0.7, 1.5)
		elseif kind == "Countdown" then
			play(SFX.ping, 0.8, if a == 0 then 1.6 else 0.9)
		end
	end)

	-- last 10 seconds: a tick every second
	ReplicatedStorage:GetAttributeChangedSignal("TimeLeft"):Connect(function()
		local t = (ReplicatedStorage:GetAttribute("TimeLeft") :: number?) or 0
		if ReplicatedStorage:GetAttribute("Phase") == "Round" and t <= 10 then
			play(SFX.ping, 0.4, 1.2 + (10 - t) * 0.05)
		end
	end)

	local wind = Instance.new("Sound")
	wind.SoundId = SFX.wind
	wind.Looped = true
	wind.Volume = 0
	wind.Parent = SoundService
	wind:Play()

	RunService.RenderStepped:Connect(function()
		local speed = Movement.Speed
		wind.Volume = math.clamp((speed - 25) / 60, 0, 0.6)
		wind.PlaybackSpeed = 0.8 + speed / 150

		local intensity = math.clamp((speed - 40) / 40, 0, 1)
		local color = Color3.new(1, 1, 1):Lerp(elementColor(), 0.4)
		local aspect = gui.AbsoluteSize.X / math.max(gui.AbsoluteSize.Y, 1)
		for _, l in lines do
			local r = l.radius + math.random() * 0.03
			l.frame.Position = UDim2.fromScale(0.5 + math.cos(l.angle) * r, 0.5 + math.sin(l.angle) * r * aspect * 0.6)
			l.frame.BackgroundColor3 = color
			l.frame.BackgroundTransparency = if intensity > 0 then 1 - intensity * (0.25 + math.random() * 0.5) else 1
		end

		if combo > 0 and os.clock() > comboUntil then
			combo = 0
			TweenService:Create(comboLabel, TweenInfo.new(0.4), { TextTransparency = 1, TextStrokeTransparency = 1 }):Play()
		end
	end)
end

return FxController
