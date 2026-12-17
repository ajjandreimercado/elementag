--!strict
-- Round loop and tagging. State lives in attributes so clients just read it:
--   ReplicatedStorage: Phase, TimeLeft, Message, Frenzy
--   Player: Element, InRound, IsIt, StunUntil, ImmuneUntil, SlowUntil (server time)
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

local Config = require(ReplicatedStorage.Shared.Config)
local Effects = require(script.Parent.Effects)
local ArenaService = require(script.Parent.ArenaService)

local R = Config.Round
local RoundService = {}

local fx: RemoteEvent
local roundScore: { [Player]: number } = {}

local function now(): number
	return workspace:GetServerTimeNow()
end

local function setPhase(phase: string, t: number, msg: string?)
	ReplicatedStorage:SetAttribute("Phase", phase)
	ReplicatedStorage:SetAttribute("TimeLeft", t)
	if msg then ReplicatedStorage:SetAttribute("Message", msg) end
end

local function announce(text: string, color: Color3)
	fx:FireAllClients("Announce", text, color)
end

local function addScore(p: Player, n: number)
	local stats = p:FindFirstChild("leaderstats")
	local score = stats and stats:FindFirstChild("Score") :: IntValue?
	if score then score.Value += n end
	roundScore[p] = (roundScore[p] or 0) + n
end

local function inRound(): { Player }
	local list = {}
	for _, p in Players:GetPlayers() do
		if p:GetAttribute("InRound") then table.insert(list, p) end
	end
	return list
end

local function makeIt(p: Player)
	p:SetAttribute("IsIt", true)
	p:SetAttribute("StunUntil", now() + R.ItStun)
end

local function tag(tagger: Player, victim: Player)
	tagger:SetAttribute("IsIt", false)
	tagger:SetAttribute("ImmuneUntil", now() + R.TagImmunity)
	makeIt(victim)
	addScore(tagger, R.TagScore)
	local stats = tagger:FindFirstChild("leaderstats")
	local tags = stats and stats:FindFirstChild("Tags") :: IntValue?
	if tags then tags.Value += 1 end
	local color = Config.Elements[tagger:GetAttribute("Element") :: string].Color
	local root = Effects.root(victim)
	if root then
		Effects.burst(root.Position, color, 14, 0.5)
		Effects.ring(root.Position, color, 40, 0.6)
	end
	fx:FireAllClients("Tag", tagger.DisplayName, victim.DisplayName, color)
end

-- Distance check is more reliable than Touched for fast, client-owned characters.
local function checkTags()
	if ReplicatedStorage:GetAttribute("Phase") ~= "Round" then return end
	local t = now()
	for _, it in Players:GetPlayers() do
		if not (it:GetAttribute("IsIt") and it:GetAttribute("InRound")) then continue end
		if ((it:GetAttribute("StunUntil") :: number?) or 0) > t then continue end
		local itRoot = Effects.root(it)
		if not itRoot then continue end
		for _, v in Players:GetPlayers() do
			if v == it or not v:GetAttribute("InRound") or v:GetAttribute("IsIt") then continue end
			if ((v:GetAttribute("ImmuneUntil") :: number?) or 0) > t then continue end
			local vRoot = Effects.root(v)
			if vRoot and (vRoot.Position - itRoot.Position).Magnitude < R.TagRange then
				tag(it, v)
				break
			end
		end
	end
end

local function runRound()
	local players = {}
	for _, p in Players:GetPlayers() do
		if Effects.root(p) then table.insert(players, p) end
	end
	if #players < 2 then return end

	table.clear(roundScore)
	local filter = Effects.characterFilter()
	for _, p in players do
		p:SetAttribute("InRound", true)
		p:SetAttribute("IsIt", false)
		p:SetAttribute("SlowUntil", 0)
		local char = p.Character :: Model
		char:PivotTo(CFrame.new(ArenaService.randomSpot(filter)))
	end
	-- one chaser per 5 players
	for i = #players, 2, -1 do
		local j = math.random(i)
		players[i], players[j] = players[j], players[i]
	end
	local its = {}
	for i = 1, math.max(1, #players // 5) do
		makeIt(players[i])
		table.insert(its, players[i].DisplayName)
	end

	-- 3-2-1-GO: everyone frozen, then the IT stays frozen ItStun longer as the runners' head start
	local go = now() + R.Countdown
	for _, p in players do
		p:SetAttribute("StunUntil", go + (if p:GetAttribute("IsIt") then R.ItStun else 0))
	end
	setPhase("Countdown", R.Countdown, table.concat(its, ", ") .. " is IT!")
	for i = R.Countdown, 1, -1 do
		fx:FireAllClients("Countdown", i)
		announce(tostring(i), Color3.new(1, 1, 1))
		task.wait(1)
	end
	fx:FireAllClients("Countdown", 0)
	announce("GO! THE CHASE BEGINS", Color3.fromRGB(255, 80, 100))

	ReplicatedStorage:SetAttribute("Frenzy", false)
	for t = R.Length, 1, -1 do
		setPhase("Round", t, "Don't be IT when the clock hits zero!")
		if t == R.FrenzyAt then
			ReplicatedStorage:SetAttribute("Frenzy", true)
			announce("ELEMENTAL FRENZY! Cooldowns halved", Color3.fromRGB(255, 200, 60))
		end
		local active = inRound()
		if #active < 2 then break end
		local hasIt = false
		for _, p in active do
			if p:GetAttribute("IsIt") then
				hasIt = true
			else
				addScore(p, R.SurviveScorePerSec)
			end
		end
		if not hasIt then makeIt(active[math.random(#active)]) end -- the It left the game
		task.wait(1)
	end
	ReplicatedStorage:SetAttribute("Frenzy", false)

	local caught, best, bestScore = {}, nil :: Player?, -1
	for _, p in inRound() do
		if p:GetAttribute("IsIt") then table.insert(caught, p.DisplayName) end
		if (roundScore[p] or 0) > bestScore then
			best, bestScore = p, roundScore[p] or 0
		end
	end
	for _, p in Players:GetPlayers() do
		p:SetAttribute("InRound", false)
		p:SetAttribute("IsIt", false)
	end
	local msg = "Round over!"
	if #caught > 0 then msg ..= " " .. table.concat(caught, ", ") .. " got caught holding the flame." end
	if best then msg ..= "  MVP: " .. best.DisplayName end
	for t = R.Results, 1, -1 do
		setPhase("Results", t, msg)
		task.wait(1)
	end
end

function RoundService.init(remotes: Folder)
	fx = remotes:WaitForChild("Fx") :: RemoteEvent
	setPhase("Waiting", 0, "")
	RunService.Heartbeat:Connect(checkTags)
	Players.PlayerRemoving:Connect(function(p)
		roundScore[p] = nil
	end)
end

function RoundService.start()
	task.spawn(function()
		while true do
			while #Players:GetPlayers() < 2 do
				setPhase("Waiting", 0, "Waiting for 2+ players. Practice your flow!")
				task.wait(1)
			end
			for t = R.Intermission, 1, -1 do
				setPhase("Intermission", t, "Pick your element: press 1-5")
				task.wait(1)
			end
			runRound()
		end
	end)
end

return RoundService
