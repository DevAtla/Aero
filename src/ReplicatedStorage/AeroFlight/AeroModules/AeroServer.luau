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

-- Roblox units: 1 stud = 0.28 m and 1 RMU = 21.952 kg.
-- Aerodynamics use SI units; physics actuators use RMU/stud-based units.
local STUDS_TO_METERS = 0.28
local KILOGRAMS_PER_RMU = 21.952
local NEWTONS_TO_ROBLOX_FORCE = 1 / (KILOGRAMS_PER_RMU * STUDS_TO_METERS)
local ROBLOX_TORQUE_TO_NEWTON_METERS = KILOGRAMS_PER_RMU * STUDS_TO_METERS ^ 2

local EARTH_GRAVITY = 9.81
local EARTH_GRAVITY_STUDS = EARTH_GRAVITY / STUDS_TO_METERS

local MAX_SPEED = 300
local ACCELERATION = 50
local MINIMUM_SPEED_MARGIN = 1.35

-- Pitch input requests a bounded target pitch rate. The controller converts
-- rate error to angular acceleration, then multiplies by pitch inertia.
-- Pitch inertia is in RMU*stud^2; angular acceleration is in rad/s^2.
local PITCH_REFERENCE_DYNAMIC_PRESSURE = 1000
local PITCH_CONTROL_RATE = math.rad(4)
local MAX_PITCH_RATE = math.rad(8)
local PITCH_RATE_RESPONSE = 8
local MAX_PITCH_ACCELERATION = math.rad(30)

local DEBUG_PHYSICS = true

local function CreateForce(Part, Name, ApplyAtCenterOfMass)
	local Attachment = Instance.new("Attachment")
	Attachment.Name = Name .. "Attachment"
	Attachment.Parent = Part

	local Force = Instance.new("VectorForce")
	Force.Name = Name
	Force.Attachment0 = Attachment
	Force.RelativeTo = Enum.ActuatorRelativeTo.World
	Force.ApplyAtCenterOfMass = ApplyAtCenterOfMass == true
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
	Torque.RelativeTo = Enum.ActuatorRelativeTo.World
	Torque.Torque = Vector3.zero
	Torque.Parent = Root

	return Torque
end

local function CalculatePitchInertia(Aircraft, Root)
	local PitchAxis = Root.CFrame.RightVector
	local CenterOfMass = Root.AssemblyCenterOfMass
	local Inertia = 0
	local AssemblyRoot = Root.AssemblyRootPart

	for _, Part in ipairs(Aircraft:GetDescendants()) do
		if Part:IsA("BasePart") and Part.AssemblyRootPart == AssemblyRoot then
			local PartMass = Part:GetMass()
			if PartMass > 0 and PartMass < math.huge then
				local Size = Part.Size
				local PartRight = Part.CFrame.RightVector
				local PartUp = Part.CFrame.UpVector
				local PartLook = Part.CFrame.LookVector

				-- Project each part's box inertia onto the aircraft pitch axis.
				local PartInertia = PartMass / 12 * (
					(Size.Y * Size.Y + Size.Z * Size.Z) * PartRight:Dot(PitchAxis) ^ 2
					+ (Size.X * Size.X + Size.Z * Size.Z) * PartUp:Dot(PitchAxis) ^ 2
					+ (Size.X * Size.X + Size.Y * Size.Y) * PartLook:Dot(PitchAxis) ^ 2
				)

				-- Parallel-axis contribution from the part center to assembly COM.
				local Offset = Part.Position - CenterOfMass
				local ParallelAxisInertia = PartMass * Offset:Cross(PitchAxis).Magnitude ^ 2

				Inertia += PartInertia + ParallelAxisInertia
			end
		end
	end

	return Inertia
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

local function UpdatePitchControl(Task, Root, Wing1Results, Wing2Results)
	local DynamicPressure = 0
	local ResultCount = 0

	for _, Results in ipairs({Wing1Results, Wing2Results}) do
		if Results then
			DynamicPressure += Results.DynamicPressure
			ResultCount += 1
		end
	end

	if ResultCount > 0 then
		DynamicPressure /= ResultCount
	end

	-- AssemblyAngularVelocity is in world-space radians per second.
	-- Project it onto the aircraft's local pitch axis.
	local PitchAxis = Root.CFrame.RightVector
	local PitchRate = Root.AssemblyAngularVelocity:Dot(PitchAxis)

	-- With no airflow, the target rate becomes zero. The controller still
	-- damps existing rotation instead of allowing an uncontrolled spin.
	local PressureScale = math.sqrt(
		math.max(DynamicPressure, 0) / PITCH_REFERENCE_DYNAMIC_PRESSURE
	)
	local TargetPitchRate = math.clamp(
		Task.PitchInput * PITCH_CONTROL_RATE * PressureScale,
		-MAX_PITCH_RATE,
		MAX_PITCH_RATE
	)

	local DesiredPitchAcceleration = math.clamp(
		(TargetPitchRate - PitchRate) * PITCH_RATE_RESPONSE,
		-MAX_PITCH_ACCELERATION,
		MAX_PITCH_ACCELERATION
	)

	-- RMU*stud^2 * rad/s^2 = Roblox torque units. Convert to N*m for logs.
	local RobloxPitchMoment = Task.PitchInertia * DesiredPitchAcceleration
	Task.PitchTorque.Torque = PitchAxis * RobloxPitchMoment

	local PitchMomentNewtons = RobloxPitchMoment * ROBLOX_TORQUE_TO_NEWTON_METERS
	return PitchMomentNewtons, PitchRate, DynamicPressure, TargetPitchRate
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
	local MassKilograms = Mass * KILOGRAMS_PER_RMU
	local WeightNewtons = MassKilograms * EARTH_GRAVITY
	local Altitude = math.max(0, Aircraft:GetPivot().Position.Y * STUDS_TO_METERS)
	local AirDensity = Aerodynamics.GetRHO(Altitude)
	local StallSpeedMetersPerSecond = Aerodynamics.GetStallSpeed(
		WeightNewtons, Task.WingArea, AirDensity
	)
	local TargetSpeedStudsPerSecond = math.max(
		MAX_SPEED,
		(StallSpeedMetersPerSecond / STUDS_TO_METERS) * MINIMUM_SPEED_MARGIN
	)
	local BodyDragCoefficient = ACCELERATION / (TargetSpeedStudsPerSecond * TargetSpeedStudsPerSecond)

	-- Roblox's world gravity is in studs/s^2. Compensate only this aircraft
	-- so its net gravity is 9.81 m/s^2 without changing the whole experience.
	Task.GravityCompensationForce.Force = Vector3.yAxis
		* Mass * (workspace.Gravity - EARTH_GRAVITY_STUDS)

	Task.Throttle = math.clamp(
		Task.Throttle + Task.ThrottleInput * THROTTLE_RATE * DeltaTime,
		0, 1
	)

	Task.ThrustForce.Force =
		Root.CFrame.LookVector * Mass * ACCELERATION * Task.Throttle

	if Speed > 0.1 then
		Task.BodyDragForce.Force =
			-Velocity.Unit * Mass * BodyDragCoefficient * Speed * Speed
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

	local TotalVerticalLiftNewtons = 0
	local TotalLiftMagnitudeNewtons = 0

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

		-- Forces are calculated in newtons. Convert them to RMU*stud/s^2
		-- before applying them; keep the wing-centre moment arm.
		ForceObject.Force = (Lift + Drag) * NEWTONS_TO_ROBLOX_FORCE
		TotalVerticalLiftNewtons += Lift.Y
		TotalLiftMagnitudeNewtons += math.abs(Results.Lift)
	end

	ApplyWingForce(Task.Wing1Force, Wing1, Wing1Results, Wing1LiftDirection)
	ApplyWingForce(Task.Wing2Force, Wing2, Wing2Results, Wing2LiftDirection)

	local PitchMoment, PitchRate, DynamicPressure, TargetPitchRate =
		UpdatePitchControl(Task, Root, Wing1Results, Wing2Results)

	if DEBUG_PHYSICS then
		local VerticalLiftNewtons = TotalVerticalLiftNewtons
		local LiftRatio = WeightNewtons > 0
			and VerticalLiftNewtons / WeightNewtons
			or 0
		local AirspeedMetersPerSecond = Speed * STUDS_TO_METERS
		local AoA1 = Wing1Results and math.deg(Wing1Results.AoA) or 0
		local AoA2 = Wing2Results and math.deg(Wing2Results.AoA) or 0
		local CL1 = Wing1Results and Wing1Results.LiftCoefficient or 0
		local CL2 = Wing2Results and Wing2Results.LiftCoefficient or 0
		local Pitch = math.deg(math.asin(math.clamp(Root.CFrame.LookVector.Y, -1, 1)))

		print(string.format(
			"[Aero] Speed=%.1fstud/s Airspeed=%.1fm/s Mass=%.1fkg WingArea=%.2fm^2 StallSpeed=%.1fm/s TargetSpeed=%.1fstud/s Throttle=%.2f Lift=%.1fN VerticalLift=%.1fN Weight=%.1fN Ratio=%.3f AoA1=%.2fdeg CL1=%.2f AoA2=%.2fdeg CL2=%.2f Pitch=%.2fdeg Vy=%.1fstud/s PitchInput=%.0f PitchMoment=%.1fNm PitchRate=%.2fdeg/s TargetPitchRate=%.2fdeg/s q=%.1fPa",
			Speed, AirspeedMetersPerSecond, MassKilograms, Task.WingArea,
			StallSpeedMetersPerSecond, TargetSpeedStudsPerSecond, Task.Throttle,
			TotalLiftMagnitudeNewtons, VerticalLiftNewtons, WeightNewtons, LiftRatio,
			AoA1, CL1, AoA2, CL2, Pitch, Velocity.Y, Task.PitchInput, PitchMoment,
			math.deg(PitchRate), math.deg(TargetPitchRate), DynamicPressure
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
	Aircraft.ModelStreamingMode = Enum.ModelStreamingMode.PersistentPerPlayer
	Aircraft:AddPersistentPlayer(Player)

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

	local Root = Aircraft.PrimaryPart
	if Root.Anchored then
		warn("Aero: Aircraft PrimaryPart is anchored; physics cannot move the aircraft.")
		return false
	end

	if Wing1.AssemblyRootPart ~= Root.AssemblyRootPart
		or Wing2.AssemblyRootPart ~= Root.AssemblyRootPart then
		warn("Aero: Wing1 and Wing2 must be welded or constrained into the PrimaryPart assembly.")
		return false
	end

	AeroServer.RemoveTask(Player)
	ConfigureLandingGear(Aircraft)

	local WingArea = Aerodynamics.GetS({Wing1, Wing2})
	if WingArea <= 0 or WingArea == math.huge then
		warn("Aero: Wing reference area must be greater than zero.")
		return false
	end

	local PitchInertia = CalculatePitchInertia(Aircraft, Root)
	if PitchInertia <= 0 or PitchInertia == math.huge then
		warn("Aero: Could not calculate a valid pitch inertia for the aircraft assembly.")
		return false
	end

	local Task = {
		Aircraft = Aircraft,
		Throttle = 0,
		ThrottleInput = 0,
		IncreaseThrottleDown = false,
		DecreaseThrottleDown = false,
		PitchInput = 0,
		PitchUpDown = false,
		PitchDownDown = false,
		PitchInertia = PitchInertia,
		WingArea = WingArea,
		GravityCompensationForce = CreateForce(Root, "GravityCompensationForce", true),
		ThrustForce = CreateForce(Root, "ThrustForce", true),
		BodyDragForce = CreateForce(Root, "BodyDragForce", true),
		Wing1Force = CreateForce(Wing1, "Wing1AerodynamicForce", true),
		Wing2Force = CreateForce(Wing2, "Wing2AerodynamicForce", true),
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
