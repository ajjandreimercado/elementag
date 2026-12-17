--!strict
-- Server bootstrap: create remotes, then start every service.
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local StarterPlayer = game:GetService("StarterPlayer")

StarterPlayer.EnableMouseLockOption = false -- Shift is the dash key

local remotes = Instance.new("Folder")
remotes.Name = "Remotes"
for _, name in { "Ability", "PickElement", "Fx", "FlowState" } do
	local r = Instance.new("RemoteEvent")
	r.Name = name
	r.Parent = remotes
end
remotes.Parent = ReplicatedStorage -- parent last so clients see every remote at once

local Services = script.Parent:WaitForChild("Services")
require(Services.ArenaService).init()
require(Services.PlayerService).init(remotes)
require(Services.AbilityService).init(remotes)
local RoundService = require(Services.RoundService)
RoundService.init(remotes)
RoundService.start()
