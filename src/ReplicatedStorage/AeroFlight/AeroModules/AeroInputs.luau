export type tInput = Enum.KeyCode | Enum.UserInputType

export type tConfigurations = {
	IncreaseThrottle: tInput?,
	DecreaseThrottle: tInput?,
}

export type tActionName = "IncreaseThrottle" | "DecreaseThrottle"

local UserInputService = game:GetService("UserInputService")
local AeroInputs = {}

local LocalConfigurations: tConfigurations = {}

function AeroInputs.SetConfigurations(Configurations: tConfigurations)
	assert(typeof(Configurations) == "table", "Configurations must be a table")
	LocalConfigurations = table.clone(Configurations)
end

function AeroInputs.IsActionDown(ActionName: tActionName): boolean
	local Input = LocalConfigurations[ActionName]
	if not Input then
		return false
	end

	if Input.EnumType == Enum.KeyCode then
		return UserInputService:IsKeyDown(Input)
	elseif Input.EnumType == Enum.UserInputType then
		return UserInputService:IsMouseButtonPressed(Input)
	end

	return false
end

local function MatchesInput(InputObject, ConfiguredInput)
	if not ConfiguredInput then
		return false
	end

	return InputObject.KeyCode == ConfiguredInput
		or InputObject.UserInputType == ConfiguredInput
end

function AeroInputs.Began(ActionName: tActionName, SkipGameProcess: boolean?, Callback: () -> ())
	assert(type(Callback) == "function", "Callback must be a function")

	return UserInputService.InputBegan:Connect(function(Input, Processed)
		if not SkipGameProcess and Processed then
			return
		end

		if MatchesInput(Input, LocalConfigurations[ActionName]) then
			Callback()
		end
	end)
end

function AeroInputs.Ended(ActionName: tActionName, SkipGameProcess: boolean?, Callback: () -> ())
	assert(type(Callback) == "function", "Callback must be a function")

	return UserInputService.InputEnded:Connect(function(Input, Processed)
		if not SkipGameProcess and Processed then
			return
		end

		if MatchesInput(Input, LocalConfigurations[ActionName]) then
			Callback()
		end
	end)
end

return AeroInputs
