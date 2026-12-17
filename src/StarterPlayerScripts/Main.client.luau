--!strict
-- Client bootstrap: wait for the server's remotes, then start the controllers.
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local remotes = ReplicatedStorage:WaitForChild("Remotes") :: Folder
local Controllers = script.Parent:WaitForChild("Controllers")

require(Controllers.MovementController).init(remotes)
require(Controllers.AnimationController).init(remotes)
require(Controllers.FxController).init(remotes)
require(Controllers.HudController).init(remotes)
