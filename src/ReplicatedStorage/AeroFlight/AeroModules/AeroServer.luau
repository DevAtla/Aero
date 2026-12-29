
local RunService = game:GetService("RunService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local AeroFlight = ReplicatedStorage:WaitForChild("AeroFlight")
local AeroModules = AeroFlight:WaitForChild("AeroModules")
local AeroPhysics = AeroModules:WaitForChild("Physics")
local AircraftsFolder = AeroFlight:WaitForChild("Aircrafts")

local Aerodynamics = require(AeroPhysics:WaitForChild("Aerodynamics"))

local AeroServer = {}
local Tasks = {}

local THROTTLE_RATE = 0.25

local STUDS_TO_METERS = 0.28
local NEWTONS_PER_ROBLOX_FORCE = 6.14656

local MAX_SPEED = 300
local ACCELERATION = 50

local BODY_DRAG_COEFFICIENT = ACCELERATION / (MAX_SPEED ^ 2)

local function CreateForce(Part, Name, AtCenterOfMass)
	local Attachment = Instance.new("Attachment")
	Attachment.Name = Name .. "Attachment"
	Attachment.Parent = Part

	local Force = Instance.new("VectorForce")
	Force.Name = Name
	Force.Attachment0 = Attachment
	Force.RelativeTo = Enum.ActuatorRelativeTo.World
	Force.ApplyAtCenterOfMass = AtCenterOfMass
	Force.Force = Vector3.zero
	Force.Parent = Part

	return Force
end

local function ConfigureLandingGear(Aircraft)
	local LandingGear = Aircraft:FindFirstChild("LandingGear")
	if not LandingGear then
		return
	end

	for _, GearName in ipairs({
		"FrontGear",
		"LeftGear",
		"RightGear",
		}) do
		local Gear = LandingGear:FindFirstChild(GearName)

		if Gear and Gear:IsA("BasePart") then
			local Properties = Gear.CurrentPhysicalProperties

			Gear.CustomPhysicalProperties = PhysicalProperties.new(
				Properties.Density,
				0,
				0,
				100,
				100
			)

			Gear.CanCollide = true
		end
	end
end

local function CalculateWing(Aircraft, Wing)
	local Velocity = Wing:GetVelocityAtPosition(Wing.Position)

	if Velocity.Magnitude < 0.1 then
		return nil, Vector3.zero
	end

	local WingForward = -Wing.CFrame.LookVector
	local WingUp = Wing.CFrame.UpVector
	local WingRight = Wing.CFrame.RightVector

	local RelativeWind = -Velocity.Unit

	local Altitude =
		math.max(0, Aircraft.PrimaryPart.Position.Y * STUDS_TO_METERS)

	local Rho = Aerodynamics.GetRHO(Altitude)
	local V = Aerodynamics.GetV(Velocity, Vector3.zero)
	local S = Aerodynamics.GetS({ Wing })

	local Results = Aerodynamics.Calculate(
		Rho,
		V,
		S,
		WingForward,
		RelativeWind,
		WingUp,
		WingRight
	)

	local LiftDirection =
		WingUp - RelativeWind * WingUp:Dot(RelativeWind)

	if LiftDirection.Magnitude > 0.0001 then
		LiftDirection = LiftDirection.Unit
	else
		LiftDirection = Vector3.zero
	end

	return Results, LiftDirection
end

local function UpdateAircraft(Task, DeltaTime)
	local Aircraft = Task.Aircraft

	if not Aircraft or not Aircraft.Parent then
		return
	end

	local Root = Aircraft.PrimaryPart
	if not Root then
		return
	end

	local Velocity = Root.AssemblyLinearVelocity
	local Speed = Velocity.Magnitude
	local Mass = Root.AssemblyMass

	Task.Throttle = math.clamp(
		Task.Throttle + Task.ThrottleInput * THROTTLE_RATE * DeltaTime,
		0,
		1
	)

	Task.ThrustForce.Force =
		Root.CFrame.LookVector
		* Mass
		* ACCELERATION
		* Task.Throttle

	if Speed > 0.1 then
		local DragMagnitude =
			Mass * BODY_DRAG_COEFFICIENT * Speed ^ 2

		Task.BodyDragForce.Force =
			-Velocity.Unit * DragMagnitude
	else
		Task.BodyDragForce.Force = Vector3.zero
	end

	local Wings = Aircraft:FindFirstChild("Wings")
	if not Wings then
		return
	end

	local Wing1 = Wings:FindFirstChild("Wing1")
	local Wing2 = Wings:FindFirstChild("Wing2")

	if not Wing1 or not Wing2 then
		return
	end

	local Wing1Results, Wing1LiftDirection =
		CalculateWing(Aircraft, Wing1)

	local Wing2Results, Wing2LiftDirection =
		CalculateWing(Aircraft, Wing2)

	Task.Wing1Force.Force = Vector3.zero
	Task.Wing2Force.Force = Vector3.zero

	if Wing1Results then
		local WingVelocity =
			Wing1:GetVelocityAtPosition(Wing1.Position)

		local Lift =
			Wing1LiftDirection * Wing1Results.Lift

		local Drag = Vector3.zero

		if WingVelocity.Magnitude > 0.1 then
			Drag = -WingVelocity.Unit * Wing1Results.Drag
		end

		Task.Wing1Force.Force =
			(Lift + Drag) / NEWTONS_PER_ROBLOX_FORCE
	end

	if Wing2Results then
		local WingVelocity =
			Wing2:GetVelocityAtPosition(Wing2.Position)

		local Lift =
			Wing2LiftDirection * Wing2Results.Lift

		local Drag = Vector3.zero

		if WingVelocity.Magnitude > 0.1 then
			Drag = -WingVelocity.Unit * Wing2Results.Drag
		end

		Task.Wing2Force.Force =
			(Lift + Drag) / NEWTONS_PER_ROBLOX_FORCE
	end

	local TotalLift = 0

	if Wing1Results then
		TotalLift += Wing1Results.Lift
	end

	if Wing2Results then
		TotalLift += Wing2Results.Lift
	end

	local Weight = Mass * workspace.Gravity

	local AoA = Wing1Results
		and math.deg(Wing1Results.AoA)
		or 0

	local CL = Wing1Results
		and Wing1Results.LiftCoefficient
		or 0

	local Pitch = math.deg(math.asin(
		math.clamp(Root.CFrame.LookVector.Y, -1, 1)
		))

	print(
		"Lift:", TotalLift,
		"Weight:", Weight,
		"CL:", CL,
		"AoA:", AoA,
		"Pitch:", Pitch,
		"VerticalSpeed:", Velocity.Y
	)
end

function AeroServer.CreateAircraft(Player: Player, AircraftName: string)
	local AircraftObject = AircraftsFolder:FindFirstChild(AircraftName)

	if not AircraftObject then
		return nil
	end

	local Aircraft = AircraftObject:Clone()
	Aircraft.Parent = workspace:WaitForChild("AeroWorkspace")
		:WaitForChild("Aircrafts")

	local Root = Aircraft.PrimaryPart

	if not Root then
		Aircraft:Destroy()
		return nil
	end

	Root:SetNetworkOwner(nil)

	return Aircraft
end

function AeroServer.AddTask(Player: Player, Aircraft: Model)
	if not Aircraft or not Aircraft.PrimaryPart then
		return false
	end

	AeroServer.RemoveTask(Player)

	ConfigureLandingGear(Aircraft)

	local Root = Aircraft.PrimaryPart
	local Wings = Aircraft:WaitForChild("Wings")

	local Task = {
		Aircraft = Aircraft,

		Throttle = 0,
		ThrottleInput = 0,

		Pitch = 0,
		Roll = 0,

		ThrustForce = CreateForce(Root, "ThrustForce", true),
		BodyDragForce = CreateForce(Root, "BodyDragForce", true),

		Wing1Force = CreateForce(
			Wings:WaitForChild("Wing1"),
			"Wing1AerodynamicForce",
			false
		),

		Wing2Force = CreateForce(
			Wings:WaitForChild("Wing2"),
			"Wing2AerodynamicForce",
			false
		),
	}

	Tasks[Player] = Task

	Task.Connection = RunService.PreSimulation:Connect(function(DeltaTime)
		if Tasks[Player] ~= Task then
			return
		end

		UpdateAircraft(Task, DeltaTime)
	end)

	return true
end

function AeroServer.SetThrottleInput(Player: Player, Action: string, IsDown: boolean)
	local Task = Tasks[Player]
	if not Task then
		return
	end

	if Action == "IncreaseThrottle" then
		if IsDown then
			Task.ThrottleInput = 1
		elseif Task.ThrottleInput == 1 then
			Task.ThrottleInput = 0
		end

	elseif Action == "DecreaseThrottle" then
		if IsDown then
			Task.ThrottleInput = -1
		elseif Task.ThrottleInput == -1 then
			Task.ThrottleInput = 0
		end
	end
end

function AeroServer.RemoveTask(Player: Player)
	local Task = Tasks[Player]
	if not Task then
		return
	end

	if Task.Connection then
		Task.Connection:Disconnect()
	end

	Tasks[Player] = nil
end

function AeroServer.GetTask(Player: Player)
	return Tasks[Player]
end

return AeroServer
