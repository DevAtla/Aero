
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local AeroFlight = ReplicatedStorage:WaitForChild("AeroFlight")

local AeroRemotes = AeroFlight:WaitForChild("AeroRemotes")
local AeroModules = AeroFlight:WaitForChild("AeroModules")

local AeroClient = require(AeroModules:WaitForChild("AeroClient"))

local ACR = {}

function ACR.SendRequestToServer(AircraftName: string)
	local Success, Message, Aircraft =
		AeroRemotes:WaitForChild("RequestAircraft"):InvokeServer(AircraftName)

	if Success then
		print(Message)
		AeroClient.AddTask(Aircraft)
	else
		warn(Message)
	end
end

return ACR
