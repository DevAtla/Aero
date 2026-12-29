local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local AeroFlight = ReplicatedStorage:WaitForChild("AeroFlight")
local AeroModules = AeroFlight:WaitForChild("AeroModules")
local Aerodynamics = require(AeroModules:WaitForChild("Physics"):WaitForChild("Aerodynamics"))
local AircraftsFolder = AeroFlight:WaitForChild("Aircrafts")

local AeroServer = {}
local Tasks = {}
local PlayerAircrafts = {}

local THROTTLE_RATE = 0.25
local STUDS_TO_METERS = 0.28
local NEWTONS_TO_ROBLOX_FORCE = 1 / STUDS_TO_METERS
local NEWTON_METERS_TO_ROBLOX_TORQUE = 1 / (STUDS_TO_METERS * STUDS_TO_METERS)

local MAX_SPEED = 300
local ACCELERATION = 50
local BODY_DRAG_COEFFICIENT = ACCELERATION / (MAX_SPEED * MAX_SPEED)

-- Simplified elevator authority and pitch-rate damping.
-- These coefficients create an aerodynamic pitching moment without
-- requiring a separately modelled movable elevator part.
local PITCH_CONTROL_MOMENT_COEFFICIENT = 0.025
local PITCH_DAMPING_COEFFICIENT = 0.02

local DEBUG_PHYSICS = true

local function CreateForce(Part, Name)
	local Attachment = Instance.new("Attachment")
	Attachment.Name = Name .. "Attachment"
	Attachment.Parent = Part

	local Force = Instance.new("VectorForce")
	Force.Name = Name
	Force.Attachment0 = Attachment
	Force.RelativeTo = Enum.ActuatorRelativeTo.World
	Force.ApplyAtCenterOfMass = true
	Force.Force = Vector3.zero
	Force.Parent = Part

	return Force
end

local function CreatePitchTorque(Root)
	local Attachment = Instance.new("Attachment")
	Attachment.Name = "PitchTorqueAttachment"
	Attachment.Parent = Root

	local Torque = Instance.new("Torque")
	Torque.Name = "PitchControlTorque"
	Torque.Attachment0 = Attachment
	Torque.RelativeTo = Enum.ActuatorRelativeTo.Attachment0
	Torque.Torque = Vector3.zero
	Torque.Parent = Root

	return Torque
end

local function ConfigureLandingGear(Aircraft)
	local LandingGear = Aircraft:FindFirstChild("LandingGear")
	if not LandingGear then
		return
	end

	for _, GearName in ipairs({"FrontGear", "LeftGear", "RightGear"}) do
		local Gear = LandingGear:FindFirstChild(GearName)
		if Gear and Gear:IsA("BasePart") then
			local Properties = Gear.CurrentPhysicalProperties
			Gear.CustomPhysicalProperties = PhysicalProperties.new(
				Properties.Density, 0, 0, 100, 100
			)
			Gear.CanCollide = true
		end
	end
end

local function CalculateWing(Aircraft, Wing)
	if not Wing or not Wing:IsA("BasePart") then
		return nil, Vector3.zero
	end

	local Velocity = Wing:GetVelocityAtPosition(Wing.Position)
	if Velocity.Magnitude < 0.1 then
		return nil, Vector3.zero
	end

	local WingForward = -Wing.CFrame.LookVector
	local WingUp = Wing.CFrame.UpVector
	local WingRight = Wing.CFrame.RightVector
	local RelativeWind = -Velocity.Unit

	local Altitude = math.max(0, Aircraft:GetPivot().Position.Y * STUDS_TO_METERS)
	local Density = Aerodynamics.GetRHO(Altitude)
	local Airspeed = Aerodynamics.GetV(Velocity, Vector3.zero)
	local Area = Aerodynamics.GetS({Wing})

	local Results = Aerodynamics.Calculate(
		Density, Airspeed, Area,
		WingForward, RelativeWind, WingUp, WingRight
	)

	-- Lift is normal to the airflow and points toward the wing's upper
	-- surface. The signed lift coefficient determines its direction.
	local LiftDirection = WingUp - RelativeWind * WingUp:Dot(RelativeWind)
	if LiftDirection.Magnitude > 1e-4 then
		LiftDirection = LiftDirection.Unit
		if LiftDirection:Dot(Aircraft.PrimaryPart.CFrame.UpVector) < 0 then
			LiftDirection = -LiftDirection
		end
	else
		LiftDirection = Vector3.zero
	end

	return Results, LiftDirection
end

local function UpdatePitchControl(Task, Root, Wing1, Wing2, Wing1Results, Wing2Results)
	if not Wing1 or not Wing2 then
		Task.PitchTorque.Torque = Vector3.zero
		return 0, 0, 0
	end

	local DynamicPressure = 0
	local ResultCount = 0

	for _, Results in ipairs({Wing1Results, Wing2Results}) do
		if Results then
			DynamicPressure += Results.DynamicPressure
			ResultCount += 1
		end
	end

	if ResultCount == 0 then
		Task.PitchTorque.Torque = Vector3.zero
		return 0, 0, 0
	end

	DynamicPressure /= ResultCount

	local WingArea = Aerodynamics.GetS({Wing1, Wing2})
	local MeanChord = ((Wing1.Size.Z + Wing2.Size.Z) * 0.5) * STUDS_TO_METERS

	-- Roblox's angular velocity is expressed in radians per second.
	-- Positive local X torque raises the nose for this aircraft axis setup.
	local PitchRate = Root.AssemblyAngularVelocity:Dot(Root.CFrame.RightVector)

	local PitchMoment =
		DynamicPressure
		* WingArea
		* MeanChord
		* (
			PITCH_CONTROL_MOMENT_COEFFICIENT * Task.PitchInput
			- PITCH_DAMPING_COEFFICIENT * PitchRate
		)

	-- Convert N*m to Roblox force*stud units.
	local RobloxPitchMoment = PitchMoment * NEWTON_METERS_TO_ROBLOX_TORQUE
	Task.PitchTorque.Torque = Vector3.new(RobloxPitchMoment, 0, 0)

	return PitchMoment, PitchRate, DynamicPressure
end

local function UpdateAircraft(Task, DeltaTime)
	local Aircraft = Task.Aircraft
	if not Aircraft or not Aircraft.Parent then
		return false
	end

	local Root = Aircraft.PrimaryPart
	if not Root or not Root:IsA("BasePart") then
		return false
	end

	local Velocity = Root.AssemblyLinearVelocity
	local Speed = Velocity.Magnitude
	local Mass = Root.AssemblyMass

	Task.Throttle = math.clamp(
		Task.Throttle + Task.ThrottleInput * THROTTLE_RATE * DeltaTime,
		0, 1
	)

	Task.ThrustForce.Force =
		Root.CFrame.LookVector * Mass * ACCELERATION * Task.Throttle

	if Speed > 0.1 then
		Task.BodyDragForce.Force =
			-Velocity.Unit * Mass * BODY_DRAG_COEFFICIENT * Speed * Speed
	else
		Task.BodyDragForce.Force = Vector3.zero
	end

	local Wings = Aircraft:FindFirstChild("Wings")
	local Wing1 = Wings and Wings:FindFirstChild("Wing1")
	local Wing2 = Wings and Wings:FindFirstChild("Wing2")

	local Wing1Results, Wing1LiftDirection = CalculateWing(Aircraft, Wing1)
	local Wing2Results, Wing2LiftDirection = CalculateWing(Aircraft, Wing2)

	Task.Wing1Force.Force = Vector3.zero
	Task.Wing2Force.Force = Vector3.zero

	local TotalVerticalLift = 0
	local TotalLiftMagnitude = 0

	local function ApplyWingForce(ForceObject, Wing, Results, LiftDirection)
		if not Results or not Wing then
			return
		end

		local WingVelocity = Wing:GetVelocityAtPosition(Wing.Position)
		local Lift = LiftDirection * Results.Lift
		local Drag = Vector3.zero

		if WingVelocity.Magnitude > 0.1 then
			Drag = -WingVelocity.Unit * Results.Drag
		end

		-- Aerodynamic forces are calculated in SI units. Roblox forces
		-- use kg*stud/s^2, so divide Newtons by meters per stud.
		ForceObject.Force = (Lift + Drag) * NEWTONS_TO_ROBLOX_FORCE
		TotalVerticalLift += Lift.Y * NEWTONS_TO_ROBLOX_FORCE
		TotalLiftMagnitude += Results.Lift
	end

	ApplyWingForce(Task.Wing1Force, Wing1, Wing1Results, Wing1LiftDirection)
	ApplyWingForce(Task.Wing2Force, Wing2, Wing2Results, Wing2LiftDirection)

	local PitchMoment, PitchRate, DynamicPressure =
		UpdatePitchControl(Task, Root, Wing1, Wing2, Wing1Results, Wing2Results)

	if DEBUG_PHYSICS then
		local Weight = Mass * workspace.Gravity
		local LiftRatio = Weight > 0 and TotalVerticalLift / Weight or 0
		local AoA = Wing1Results and math.deg(Wing1Results.AoA) or 0
		local CL = Wing1Results and Wing1Results.LiftCoefficient or 0
		local Pitch = math.deg(math.asin(math.clamp(Root.CFrame.LookVector.Y, -1, 1)))

		print(string.format(
			"[Aero] Speed=%.1f Throttle=%.2f Lift=%.1fN VerticalLift=%.1f Weight=%.1f Ratio=%.3f AoA=%.2f CL=%.2f Pitch=%.2f Vy=%.1f PitchInput=%.0f PitchMoment=%.1fNm PitchRate=%.3f q=%.1f",
			Speed, Task.Throttle, TotalLiftMagnitude, TotalVerticalLift,
			Weight, LiftRatio, AoA, CL, Pitch, Velocity.Y,
			Task.PitchInput, PitchMoment, PitchRate, DynamicPressure
		))
	end

	return true
end

function AeroServer.RemoveTask(Player)
	local Task = Tasks[Player]
	if Task then
		if Task.Connection then
			Task.Connection:Disconnect()
		end
		Tasks[Player] = nil
	end
end

function AeroServer.CreateAircraft(Player, AircraftName)
	if typeof(AircraftName) ~= "string" then
		return nil
	end

	local Template = AircraftsFolder:FindFirstChild(AircraftName)
	if not Template or not Template:IsA("Model") then
		return nil
	end

	local Aircraft = Template:Clone()
	if not Aircraft.PrimaryPart then
		Aircraft:Destroy()
		return nil
	end

	local WorkspaceFolder = workspace:WaitForChild("AeroWorkspace"):WaitForChild("Aircrafts")
	local PreviousAircraft = PlayerAircrafts[Player]

	AeroServer.RemoveTask(Player)
	if PreviousAircraft and PreviousAircraft.Parent then
		PreviousAircraft:Destroy()
	end

	Aircraft.Parent = WorkspaceFolder
	local Root = Aircraft.PrimaryPart

	local CanSetOwnership = Root:CanSetNetworkOwnership()
	if CanSetOwnership then
		Root:SetNetworkOwner(nil)
	end

	PlayerAircrafts[Player] = Aircraft
	return Aircraft
end

function AeroServer.AddTask(Player, Aircraft)
	if not Player or not Aircraft or not Aircraft:IsA("Model")
		or not Aircraft.Parent or not Aircraft.PrimaryPart then
		return false
	end

	local Wings = Aircraft:FindFirstChild("Wings")
	local Wing1 = Wings and Wings:FindFirstChild("Wing1")
	local Wing2 = Wings and Wings:FindFirstChild("Wing2")

	if not Wing1 or not Wing1:IsA("BasePart")
		or not Wing2 or not Wing2:IsA("BasePart") then
		return false
	end

	AeroServer.RemoveTask(Player)
	ConfigureLandingGear(Aircraft)

	local Root = Aircraft.PrimaryPart
	local Task = {
		Aircraft = Aircraft,
		Throttle = 0,
		ThrottleInput = 0,
		IncreaseThrottleDown = false,
		DecreaseThrottleDown = false,
		PitchInput = 0,
		PitchUpDown = false,
		PitchDownDown = false,
		ThrustForce = CreateForce(Root, "ThrustForce"),
		BodyDragForce = CreateForce(Root, "BodyDragForce"),
		Wing1Force = CreateForce(Wing1, "Wing1AerodynamicForce"),
		Wing2Force = CreateForce(Wing2, "Wing2AerodynamicForce"),
		PitchTorque = CreatePitchTorque(Root),
	}

	Tasks[Player] = Task
	Task.Connection = RunService.PreSimulation:Connect(function(DeltaTime)
		if Tasks[Player] ~= Task then
			return
		end

		if not UpdateAircraft(Task, DeltaTime) then
			AeroServer.RemoveTask(Player)
		end
	end)

	return true
end

function AeroServer.SetThrottleInput(Player, Action, IsDown)
	local Task = Tasks[Player]
	if not Task or typeof(Action) ~= "string" or typeof(IsDown) ~= "boolean" then
		return
	end

	if Action == "IncreaseThrottle" then
		Task.IncreaseThrottleDown = IsDown
	elseif Action == "DecreaseThrottle" then
		Task.DecreaseThrottleDown = IsDown
	elseif Action == "PitchUp" then
		Task.PitchUpDown = IsDown
	elseif Action == "PitchDown" then
		Task.PitchDownDown = IsDown
	else
		return
	end

	Task.ThrottleInput =
		(Task.IncreaseThrottleDown and 1 or 0)
		- (Task.DecreaseThrottleDown and 1 or 0)

	Task.PitchInput =
		(Task.PitchUpDown and 1 or 0)
		- (Task.PitchDownDown and 1 or 0)
end

function AeroServer.GetTask(Player)
	return Tasks[Player]
end

function AeroServer.RemovePlayer(Player)
	AeroServer.RemoveTask(Player)

	local Aircraft = PlayerAircrafts[Player]
	PlayerAircrafts[Player] = nil

	if Aircraft and Aircraft.Parent then
		Aircraft:Destroy()
	end
end

Players.PlayerRemoving:Connect(AeroServer.RemovePlayer)

return AeroServer
