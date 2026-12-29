
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local UserInputService = game:GetService("UserInputService")
local RunService = game:GetService("RunService")

local AeroFlight = ReplicatedStorage:WaitForChild("AeroFlight")
local AeroRemotes = AeroFlight:WaitForChild("AeroRemotes")

local ThrottleInput = AeroRemotes:WaitForChild("ThrottleInput")

local Player = Players.LocalPlayer

local AeroClient = {}

local Aircraft = nil
local Connections = {}

local TextLabel = Player.PlayerGui
	:WaitForChild("ScreenGui")
	:WaitForChild("TextLabel")

local Actions = {
	[Enum.KeyCode.W] = "IncreaseThrottle",
	[Enum.KeyCode.S] = "DecreaseThrottle",
}

local function SendInput(Action, IsDown)
	ThrottleInput:FireServer(Action, IsDown)
end

local function DisconnectConnections()
	for _, Connection in ipairs(Connections) do
		Connection:Disconnect()
	end

	table.clear(Connections)
end

function AeroClient.AddTask(ServerAircraft)
	DisconnectConnections()

	Aircraft = ServerAircraft

	table.insert(Connections, UserInputService.InputBegan:Connect(function(Input, Processed)
		if Processed then
			return
		end

		local Action = Actions[Input.KeyCode]

		if Action then
			SendInput(Action, true)
		end
	end))

	table.insert(Connections, UserInputService.InputEnded:Connect(function(Input)
		local Action = Actions[Input.KeyCode]

		if Action then
			SendInput(Action, false)
		end
	end))

	table.insert(Connections, UserInputService.WindowFocusReleased:Connect(function()
		SendInput("IncreaseThrottle", false)
		SendInput("DecreaseThrottle", false)
	end))

	table.insert(Connections, RunService.RenderStepped:Connect(function()
		if not Aircraft or not Aircraft.Parent then
			return
		end

		local Root = Aircraft.PrimaryPart
		if not Root then
			return
		end

		local ThrottlePercent = "Server controlled"
		local Speed = math.round(Root.AssemblyLinearVelocity.Magnitude)

		TextLabel.Text =
			"Throttle: " .. ThrottlePercent ..
			" | Speed: " .. Speed
	end))
end

return AeroClient
