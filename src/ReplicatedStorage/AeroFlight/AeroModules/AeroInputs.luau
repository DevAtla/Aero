export type tInput = Enum.KeyCode | Enum.UserInputType

export type tConfigurations = {
	IncreaseThrottle: tInput,
	DecreaseThrottle: tInput,
}

export type tActionName = "IncreaseThrottle" | "DecreaseThrottle"

local UIS = game:GetService("UserInputService")

local AeroInputs = {}
local LocalConfigurations: tConfigurations = {}

function AeroInputs.SetConfigurations(Configurations: tConfigurations)
	LocalConfigurations = Configurations
end

function AeroInputs.IsActionDown(ActionName: tActionName)
	local k = LocalConfigurations[ActionName]
	if not k then return false end

	if k.EnumType == Enum.KeyCode then
		return UIS:IsKeyDown(k)
	elseif k.EnumType == Enum.UserInputType then
		return UIS:IsMouseButtonPressed(k)
	end

	return false
end

function AeroInputs.Began(ActionName: tActionName, skipGameProcess, Callback: () -> ())
	local Connection = UIS.InputBegan:Connect(function(Input, Processed)
		if not skipGameProcess and Processed then return end
		
		if Input.KeyCode == LocalConfigurations[ActionName]
			or Input.UserInputType == LocalConfigurations[ActionName] then
			Callback()
		end
	end)

	return Connection
end

function AeroInputs.Ended(ActionName: tActionName, skipGameProcess, Callback: () -> ())
	local Connection = UIS.InputEnded:Connect(function(Input, Processed)
		if not skipGameProcess and Processed then return end
		
		if Input.KeyCode == LocalConfigurations[ActionName]
			or Input.UserInputType == LocalConfigurations[ActionName] then
			Callback()
		end
	end)

	return Connection
end

return AeroInputs