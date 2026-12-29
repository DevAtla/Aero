
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local AeroFlight = ReplicatedStorage:WaitForChild("AeroFlight")

local AeroModules = AeroFlight:WaitForChild("AeroModules")
local AeroAircrafts = AeroFlight:WaitForChild("Aircrafts")
local AeroRemotes = AeroFlight:WaitForChild("AeroRemotes")

local AeroServer = require(AeroModules:WaitForChild("AeroServer"))

local RequestAircraft = AeroRemotes:WaitForChild("RequestAircraft")

local ThrottleInput = AeroRemotes:FindFirstChild("ThrottleInput")

if not ThrottleInput then
	ThrottleInput = Instance.new("RemoteEvent")
	ThrottleInput.Name = "ThrottleInput"
	ThrottleInput.Parent = AeroRemotes
end

RequestAircraft.OnServerInvoke = function(Player: Player, AircraftName: string)
	if typeof(AircraftName) ~= "string"
		or not AeroAircrafts:FindFirstChild(AircraftName) then

		return false, "Invalid Aircraft Name: " .. tostring(AircraftName)
	end

	local Aircraft = AeroServer.CreateAircraft(Player, AircraftName)

	if not Aircraft then
		return false, "Aircraft creation failed"
	end

	if not AeroServer.AddTask(Player, Aircraft) then
		Aircraft:Destroy()
		return false, "Aircraft initialization failed"
	end

	return true, "RequestAircraft is Successful", Aircraft
end

ThrottleInput.OnServerEvent:Connect(function(Player, Action, IsDown)
	if typeof(Action) ~= "string" or typeof(IsDown) ~= "boolean" then
		return
	end

	AeroServer.SetThrottleInput(Player, Action, IsDown)
end)

Players.PlayerRemoving:Connect(function(Player)
	AeroServer.RemoveTask(Player)
end)
