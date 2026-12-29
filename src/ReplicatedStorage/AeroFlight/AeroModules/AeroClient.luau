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
local TextLabel = nil

local Actions = {
	[Enum.KeyCode.W] = "IncreaseThrottle",
	[Enum.KeyCode.S] = "DecreaseThrottle",
	[Enum.KeyCode.Up] = "PitchUp",
	[Enum.KeyCode.Down] = "PitchDown",
	[Enum.KeyCode.Q] = "YawLeft",
	[Enum.KeyCode.E] = "YawRight",
}

local function SendInput(Action, IsDown)
	ThrottleInput:FireServer(Action, IsDown)
end

local function ReleaseAllInputs()
	for _, Action in pairs(Actions) do
		SendInput(Action, false)
	end
end

local function DisconnectConnections()
	for _, Connection in ipairs(Connections) do
		Connection:Disconnect()
	end
	table.clear(Connections)
end

local function FindStatusLabel()
	local PlayerGui = Player:FindFirstChildOfClass("PlayerGui")
	if not PlayerGui then
		return nil
	end

	local ScreenGui = PlayerGui:FindFirstChild("ScreenGui")
	local Label = ScreenGui and ScreenGui:FindFirstChild("TextLabel")
	return Label and Label:IsA("TextLabel") and Label or nil
end

function AeroClient.AddTask(ServerAircraft)
	DisconnectConnections()
	Aircraft = ServerAircraft
	TextLabel = FindStatusLabel()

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
		ReleaseAllInputs()
	end))

	table.insert(Connections, RunService.RenderStepped:Connect(function()
		if not Aircraft or not Aircraft.Parent then
			if TextLabel then
				TextLabel.Text = "Aircraft unavailable"
			end
			return
		end

		local Root = Aircraft.PrimaryPart
		if not Root then
			return
		end

		if not TextLabel or not TextLabel.Parent then
			TextLabel = FindStatusLabel()
		end

		if TextLabel then
			local Speed = math.round(Root.AssemblyLinearVelocity.Magnitude)
			TextLabel.Text = string.format(
				"Throttle: Server controlled | Speed: %d | Pitch: Up/Down",
				Speed
			)
		end
	end))
end

function AeroClient.Stop()
	ReleaseAllInputs()
	DisconnectConnections()
	Aircraft = nil
	TextLabel = nil
end

return AeroClient
