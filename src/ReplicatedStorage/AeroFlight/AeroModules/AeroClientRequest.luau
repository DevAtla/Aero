local ReplicatedStorage = game:GetService("ReplicatedStorage")

local AeroFlight = ReplicatedStorage:WaitForChild("AeroFlight")
local AeroRemotes = AeroFlight:WaitForChild("AeroRemotes")
local AeroModules = AeroFlight:WaitForChild("AeroModules")
local AeroClient = require(AeroModules:WaitForChild("AeroClient"))

local ACR = {}

function ACR.SendRequestToServer(AircraftName: string)
	if typeof(AircraftName) ~= "string" or AircraftName == "" then
		warn("Aero: AircraftName must be a non-empty string")
		return false
	end

	local RequestAircraft = AeroRemotes:WaitForChild("RequestAircraft")
	local CallSucceeded, ServerSuccess, Message, Aircraft = pcall(function()
		return RequestAircraft:InvokeServer(AircraftName)
	end)

	if not CallSucceeded then
		warn("Aero: Aircraft request failed:", ServerSuccess)
		return false
	end

	if ServerSuccess ~= true or not Aircraft or not Aircraft:IsA("Model") then
		warn("Aero: Aircraft request rejected:", Message or "Unknown server error")
		return false
	end

	AeroClient.AddTask(Aircraft)
	return true
end

return ACR
