local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local AeroFlight = ReplicatedStorage:WaitForChild("AeroFlight")
local AeroModules = AeroFlight:WaitForChild("AeroModules")
local Aircrafts = AeroFlight:WaitForChild("Aircrafts")

local AeroRemotes = AeroFlight:FindFirstChild("AeroRemotes")
if not AeroRemotes then
	AeroRemotes = Instance.new("Folder")
	AeroRemotes.Name = "AeroRemotes"
	AeroRemotes.Parent = AeroFlight
end

local RequestAircraft = AeroRemotes:FindFirstChild("RequestAircraft")
if not RequestAircraft then
	RequestAircraft = Instance.new("RemoteFunction")
	RequestAircraft.Name = "RequestAircraft"
	RequestAircraft.Parent = AeroRemotes
end
assert(RequestAircraft:IsA("RemoteFunction"), "AeroRemotes.RequestAircraft must be a RemoteFunction")

local ThrottleInput = AeroRemotes:FindFirstChild("ThrottleInput")
if not ThrottleInput then
	ThrottleInput = Instance.new("RemoteEvent")
	ThrottleInput.Name = "ThrottleInput"
	ThrottleInput.Parent = AeroRemotes
end
assert(ThrottleInput:IsA("RemoteEvent"), "AeroRemotes.ThrottleInput must be a RemoteEvent")

local WorkspaceFolder = workspace:FindFirstChild("AeroWorkspace")
if not WorkspaceFolder then
	WorkspaceFolder = Instance.new("Folder")
	WorkspaceFolder.Name = "AeroWorkspace"
	WorkspaceFolder.Parent = workspace
end

local LiveAircrafts = WorkspaceFolder:FindFirstChild("Aircrafts")
if not LiveAircrafts then
	LiveAircrafts = Instance.new("Folder")
	LiveAircrafts.Name = "Aircrafts"
	LiveAircrafts.Parent = WorkspaceFolder
end

local AeroServer = require(AeroModules:WaitForChild("AeroServer"))

RequestAircraft.OnServerInvoke = function(Player, AircraftName)
	if typeof(AircraftName) ~= "string" then
		return false, "Aircraft name must be a string"
	end

	local Template = Aircrafts:FindFirstChild(AircraftName)
	if not Template or not Template:IsA("Model") then
		return false, "Unknown aircraft: " .. AircraftName
	end

	local Aircraft = AeroServer.CreateAircraft(Player, AircraftName)
	if not Aircraft then
		return false, "Aircraft creation failed: check that the model has a PrimaryPart"
	end

	if not AeroServer.AddTask(Player, Aircraft) then
		Aircraft:Destroy()
		return false, "Aircraft setup failed: check that both wings are BaseParts welded or constrained to the PrimaryPart assembly"
	end

	return true, "Aircraft spawned", Aircraft
end

ThrottleInput.OnServerEvent:Connect(function(Player, Action, IsDown)
	if typeof(Action) ~= "string" or typeof(IsDown) ~= "boolean" then
		return
	end

	AeroServer.SetThrottleInput(Player, Action, IsDown)
end)

Players.PlayerRemoving:Connect(AeroServer.RemovePlayer)
