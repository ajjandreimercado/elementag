--!strict
-- HUD built in code: round timer, IT warning, element card with cooldown, speedometer,
-- tag feed, element picker (between rounds), frost overlay.
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local TweenService = game:GetService("TweenService")

local Config = require(ReplicatedStorage.Shared.Config)
local Movement = require(script.Parent.MovementController)

local player = Players.LocalPlayer
local HudController = {}

local RED = Color3.fromRGB(255, 60, 80)
local PANEL = Color3.fromRGB(16, 16, 28)

local function new(class: string, parent: Instance, props: { [string]: any }): any
	local o = Instance.new(class) :: any
	for k, v in props do o[k] = v end
	o.Parent = parent
	return o
end

local function label(parent: Instance, props: { [string]: any }): TextLabel
	local l = new("TextLabel", parent, {
		BackgroundTransparency = 1,
		Font = Enum.Font.GothamBlack,
		TextColor3 = Color3.new(1, 1, 1),
		TextStrokeTransparency = 0.6,
	})
	for k, v in props do (l :: any)[k] = v end
	return l
end

local function corner(o: Instance, r: number?)
	new("UICorner", o, { CornerRadius = UDim.new(0, r or 12) })
end

local function fmt(t: number): string
	return string.format("%d:%02d", t // 60, t % 60)
end

function HudController.init(remotes: Folder)
	local gui = new("ScreenGui", player:WaitForChild("PlayerGui"), {
		Name = "ElemenTagHUD",
		ResetOnSpawn = false,
		IgnoreGuiInset = true,
	})

	-- full-screen tints
	local frost = new("Frame", gui, {
		Size = UDim2.fromScale(1, 1), BackgroundColor3 = Color3.fromRGB(150, 220, 255),
		BackgroundTransparency = 1, BorderSizePixel = 0,
	})
	local itEdge = new("Frame", gui, { Size = UDim2.fromScale(1, 1), BackgroundTransparency = 1 })
	local itStroke = new("UIStroke", itEdge, { Color = RED, Thickness = 22, Transparency = 1 })

	-- top: phase + timer + message
	local timer = label(gui, {
		AnchorPoint = Vector2.new(0.5, 0), Position = UDim2.new(0.5, 0, 0, 14),
		Size = UDim2.fromOffset(460, 42), TextSize = 32, Text = "",
	})
	local message = label(gui, {
		AnchorPoint = Vector2.new(0.5, 0), Position = UDim2.new(0.5, 0, 0, 56),
		Size = UDim2.fromOffset(700, 24), TextSize = 18, Font = Enum.Font.GothamBold, Text = "",
	})

	-- chase tracker: IT gets an arrow to the nearest runner, runners get a warning when IT is close
	local tracker = label(gui, {
		AnchorPoint = Vector2.new(0.5, 0), Position = UDim2.new(0.5, 0, 0, 84),
		Size = UDim2.fromOffset(60, 60), TextSize = 44, Text = "▲", TextColor3 = RED, Visible = false,
	})
	local trackerText = label(gui, {
		AnchorPoint = Vector2.new(0.5, 0), Position = UDim2.new(0.5, 0, 0, 146),
		Size = UDim2.fromOffset(400, 22), TextSize = 18, Font = Enum.Font.GothamBold, Text = "", TextColor3 = RED,
	})

	-- center: big announcements
	local big = label(gui, {
		AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.fromScale(0.5, 0.32),
		Size = UDim2.fromOffset(900, 80), TextSize = 60, Text = "", TextTransparency = 1,
		TextStrokeTransparency = 1,
	})
	local function announce(text: string, color: Color3)
		big.Text = text
		big.TextColor3 = color
		big.TextTransparency, big.TextStrokeTransparency = 0, 0.3
		big.Size = UDim2.fromOffset(1100, 100)
		TweenService:Create(big, TweenInfo.new(0.25, Enum.EasingStyle.Back), { Size = UDim2.fromOffset(900, 80) }):Play()
		TweenService:Create(big, TweenInfo.new(0.6, Enum.EasingStyle.Quad, Enum.EasingDirection.In, 0, false, 1.6), {
			TextTransparency = 1, TextStrokeTransparency = 1,
		}):Play()
	end

	-- tag feed
	local feed = new("Frame", gui, {
		AnchorPoint = Vector2.new(1, 0), Position = UDim2.new(1, -16, 0, 16),
		Size = UDim2.fromOffset(320, 160), BackgroundTransparency = 1,
	})
	new("UIListLayout", feed, { VerticalAlignment = Enum.VerticalAlignment.Top, HorizontalAlignment = Enum.HorizontalAlignment.Right, Padding = UDim.new(0, 4) })
	local function pushFeed(text: string, color: Color3)
		local l = label(feed, {
			Size = UDim2.fromOffset(320, 26), TextSize = 18, Font = Enum.Font.GothamBold,
			Text = text, TextColor3 = color, TextXAlignment = Enum.TextXAlignment.Right,
		})
		TweenService:Create(l, TweenInfo.new(1, Enum.EasingStyle.Linear, Enum.EasingDirection.In, 0, false, 5), { TextTransparency = 1, TextStrokeTransparency = 1 }):Play()
		task.delay(6.1, function() l:Destroy() end)
	end

	-- bottom-left: element card
	local card = new("Frame", gui, {
		AnchorPoint = Vector2.new(0, 1), Position = UDim2.new(0, 16, 1, -16),
		Size = UDim2.fromOffset(320, 104), BackgroundColor3 = PANEL, BackgroundTransparency = 0.2,
	})
	corner(card)
	local cardStroke = new("UIStroke", card, { Thickness = 2 })
	local elName = label(card, { Position = UDim2.fromOffset(14, 8), Size = UDim2.fromOffset(292, 30), TextSize = 26, TextXAlignment = Enum.TextXAlignment.Left })
	local elAbility = label(card, { Position = UDim2.fromOffset(14, 38), Size = UDim2.fromOffset(292, 20), TextSize = 16, Font = Enum.Font.GothamBold, TextXAlignment = Enum.TextXAlignment.Left })
	local barBack = new("Frame", card, { Position = UDim2.fromOffset(14, 66), Size = UDim2.fromOffset(292, 12), BackgroundColor3 = Color3.fromRGB(40, 40, 60) })
	corner(barBack, 6)
	local bar = new("Frame", barBack, { Size = UDim2.fromScale(1, 1) })
	corner(bar, 6)
	local hint = label(card, {
		Position = UDim2.fromOffset(14, 82), Size = UDim2.fromOffset(292, 16), TextSize = 11,
		Font = Enum.Font.GothamMedium, TextXAlignment = Enum.TextXAlignment.Left, TextColor3 = Color3.fromRGB(180, 180, 210),
		Text = "Shift dash · C slide · Space wall-jump · E ability",
	})
	hint.TextStrokeTransparency = 1

	-- bottom-right: speedometer
	local speedNum = label(gui, {
		AnchorPoint = Vector2.new(1, 1), Position = UDim2.new(1, -20, 1, -40),
		Size = UDim2.fromOffset(200, 60), TextSize = 56, TextXAlignment = Enum.TextXAlignment.Right, Text = "0",
	})
	label(gui, {
		AnchorPoint = Vector2.new(1, 1), Position = UDim2.new(1, -20, 1, -18),
		Size = UDim2.fromOffset(200, 22), TextSize = 16, Font = Enum.Font.GothamBold,
		TextXAlignment = Enum.TextXAlignment.Right, Text = "FLOW SPEED",
	})

	-- element picker, shown between rounds
	local picker = new("Frame", gui, {
		AnchorPoint = Vector2.new(0.5, 1), Position = UDim2.new(0.5, 0, 1, -24),
		Size = UDim2.fromOffset(5 * 124, 84), BackgroundTransparency = 1,
	})
	new("UIListLayout", picker, { FillDirection = Enum.FillDirection.Horizontal, Padding = UDim.new(0, 8), HorizontalAlignment = Enum.HorizontalAlignment.Center })
	local buttons: { [string]: TextButton } = {}
	for i, name in Config.ElementOrder do
		local el = Config.Elements[name]
		local b = new("TextButton", picker, {
			Size = UDim2.fromOffset(116, 84), BackgroundColor3 = PANEL, BackgroundTransparency = 0.15,
			Font = Enum.Font.GothamBlack, TextSize = 16, TextColor3 = el.Color,
			Text = string.format("%s\n%s\n[%d]", el.Icon, name:upper(), i), AutoButtonColor = true,
		}) :: TextButton
		corner(b)
		new("UIStroke", b, { Color = el.Color, Thickness = 1, ApplyStrokeMode = Enum.ApplyStrokeMode.Border })
		b.Activated:Connect(function() Movement.pick(name) end)
		buttons[name] = b
	end

	-- events
	local fx = remotes:WaitForChild("Fx") :: RemoteEvent
	fx.OnClientEvent:Connect(function(kind: string, a: any, b: any, c: any)
		if kind == "Tag" then
			pushFeed(string.format("%s tagged %s!", a, b), c)
		elseif kind == "Announce" then
			announce(a, b)
		end
	end)
	player:GetAttributeChangedSignal("IsIt"):Connect(function()
		if player:GetAttribute("IsIt") then
			announce("YOU'RE IT! CHASE!", RED)
			Movement.shake(0.4)
		elseif player:GetAttribute("InRound") then
			announce("TAG PASSED! RUN!", Color3.fromRGB(120, 255, 160))
		end
	end)

	RunService.RenderStepped:Connect(function()
		local phase = ReplicatedStorage:GetAttribute("Phase") :: string? or "Waiting"
		local left = (ReplicatedStorage:GetAttribute("TimeLeft") :: number?) or 0
		local frenzy = ReplicatedStorage:GetAttribute("Frenzy") == true
		timer.Text = if phase == "Waiting" then "ELEMENTAG" else string.format("%s  %s", phase:upper(), fmt(left))
		timer.TextColor3 = if frenzy then Color3.fromRGB(255, 200, 60) else Color3.new(1, 1, 1)
		message.Text = (ReplicatedStorage:GetAttribute("Message") :: string?) or ""

		local now = workspace:GetServerTimeNow()
		local isIt = player:GetAttribute("IsIt") == true
		local pulse = (math.sin(os.clock() * 6) + 1) / 2
		itStroke.Transparency = if isIt then 0.35 + pulse * 0.4 else 1
		frost.BackgroundTransparency = if ((player:GetAttribute("SlowUntil") :: number?) or 0) > now then 0.8 else 1
		if isIt and ((player:GetAttribute("StunUntil") :: number?) or 0) > now then
			message.Text = "You're IT! Released in a moment..."
		end

		local name = player:GetAttribute("Element") :: string?
		local el = if name then Config.Elements[name] else nil
		if el and name then
			elName.Text = el.Icon .. "  " .. name:upper()
			elName.TextColor3 = el.Color
			elAbility.Text = el.Ability .. (if isIt then "  · OVERCHARGED" else "")
			cardStroke.Color = el.Color
			local remaining = Movement.AbilityReady - os.clock()
			bar.Size = UDim2.fromScale(math.clamp(1 - remaining / Movement.AbilityCooldown, 0, 1), 1)
			bar.BackgroundColor3 = if remaining <= 0 then el.Color else el.Color:Lerp(Color3.new(0.2, 0.2, 0.3), 0.6)
		end
		for n, b in buttons do
			b.BackgroundTransparency = if n == name then 0 else 0.4
		end
		picker.Visible = not player:GetAttribute("InRound")

		-- chase tracker
		local myRoot = player.Character and player.Character:FindFirstChild("HumanoidRootPart") :: BasePart?
		local nearest, nearestDist = nil :: BasePart?, math.huge
		if myRoot and player:GetAttribute("InRound") then
			for _, other in Players:GetPlayers() do
				local wanted = if isIt then not other:GetAttribute("IsIt") else other:GetAttribute("IsIt") == true
				local r = other.Character and other.Character:FindFirstChild("HumanoidRootPart") :: BasePart?
				if other ~= player and other:GetAttribute("InRound") and wanted and r then
					local d = (r.Position - myRoot.Position).Magnitude
					if d < nearestDist then nearest, nearestDist = r, d end
				end
			end
		end
		if nearest and myRoot and isIt then
			local dir = Vector3.new(nearest.Position.X - myRoot.Position.X, 0, nearest.Position.Z - myRoot.Position.Z)
			local look = workspace.CurrentCamera.CFrame.LookVector
			look = Vector3.new(look.X, 0, look.Z)
			local angle = math.atan2(look:Cross(dir).Y, look:Dot(dir))
			tracker.Visible = true
			tracker.Rotation = -math.deg(angle)
			trackerText.Text = string.format("NEAREST RUNNER  %d", math.floor(nearestDist))
			trackerText.TextTransparency = 0
		elseif nearest and nearestDist < 45 then
			tracker.Visible = false
			trackerText.Text = "⚠ IT IS CLOSE ⚠"
			trackerText.TextTransparency = pulse * 0.6
		else
			tracker.Visible = false
			trackerText.Text = ""
		end

		speedNum.Text = tostring(math.floor(Movement.Speed))
		speedNum.TextColor3 = Color3.new(1, 1, 1):Lerp(if el then el.Color else RED, math.clamp((Movement.Speed - 20) / 50, 0, 1))
	end)
end

return HudController
