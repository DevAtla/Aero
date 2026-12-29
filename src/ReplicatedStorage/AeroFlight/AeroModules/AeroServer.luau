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
local ACCELERATION = 150
local MINIMUM_SPEED_MARGIN = 1.35

-- Pitch input requests a bounded target pitch rate. The controller converts
-- rate error to angular acceleration, then multiplies by pitch inertia.
-- Pitch inertia is in RMU*stud^2; angular acceleration is in rad/s^2.
local PITCH_REFERENCE_DYNAMIC_PRESSURE = 1000
local PITCH_CONTROL_RATE = math.rad(20)
local MAX_PITCH_RATE = math.rad(30)
local PITCH_RATE_RESPONSE = 18
local MAX_PITCH_ACCELERATION = math.rad(150)

-- Prevent rotation during the low-speed ground roll. Once enabled, ground
-- pitch input targets the AoA required to support the aircraft's weight.
local GROUND_PITCH_ENABLE_SPEED_FACTOR = 0.95
local GROUND_LIFT_MARGIN = 1.6
local GROUND_AOA_RESPONSE = 2
local GROUND_MINIMUM_AOA = math.rad(2)
local GROUND_MAXIMUM_AOA = math.rad(12)
local ZERO_LIFT_ANGLE = math.rad(-2)
local LIFT_CURVE_SLOPE = 2 * math.pi

-- Aerodynamic sideforce coefficients for the twin vertical fins.
local FIN_DIRECTIONAL_STABILITY = 2.4
local FIN_RUDDER_AUTHORITY = 0.85
local MAX_SIDESLIP_ANGLE = math.rad(35)

-- Additional body-axis damping; surface forces also create natural damping.
local ROLL_DAMPING_COEFFICIENT = 0.18
local PITCH_DAMPING_COEFFICIENT = 0.12
local YAW_DAMPING_COEFFICIENT = 0.16

local DEBUG_PHYSICS = true
local DEBUG_INTERVAL = 0.1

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

local function CreateYawTorque(Root)
	local Attachment = Instance.new("Attachment")
	Attachment.Name = "YawTorqueAttachment"
	Attachment.Parent = Root

	local Torque = Instance.new("Torque")
	Torque.Name = "YawControlTorque"
	Torque.Attachment0 = Attachment
	Torque.RelativeTo = Enum.ActuatorRelativeTo.World
	Torque.Torque = Vector3.zero
	Torque.Parent = Root

	return Torque
end

local function CalculateAxisInertia(Aircraft, Root, Axis)
	local RotationAxis = Axis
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

				-- Project each part's box inertia onto the requested rotation axis.
				local PartInertia = PartMass / 12 * (
					(Size.Y * Size.Y + Size.Z * Size.Z) * PartRight:Dot(RotationAxis) ^ 2
					+ (Size.X * Size.X + Size.Z * Size.Z) * PartUp:Dot(RotationAxis) ^ 2
					+ (Size.X * Size.X + Size.Y * Size.Y) * PartLook:Dot(RotationAxis) ^ 2
				)

				-- Parallel-axis contribution from the part center to assembly COM.
				local Offset = Part.Position - CenterOfMass
				local ParallelAxisInertia = PartMass * Offset:Cross(RotationAxis).Magnitude ^ 2

				Inertia += PartInertia + ParallelAxisInertia
			end
		end
	end

	return Inertia
end

local function ConfigureLandingGear(Aircraft, Root)
	local LandingGear = Aircraft:FindFirstChild("LandingGear")
	if not LandingGear then
		warn("Aero: Aircraft has no LandingGear folder; cannot create ground-contact points.")
		return false
	end

	-- The uploaded Fighter model uses rigid MeshParts for its visual landing
	-- gear, not wheels or suspension. Disable mesh collisions and replace them
	-- with small, predictable contact points at the gear's measured lower ends.
	for _, Child in ipairs(Aircraft:GetChildren()) do
		if Child:IsA("BasePart")
			and string.sub(Child.Name, 1, #"AeroGroundContact_") == "AeroGroundContact_" then
			Child:Destroy()
		end
	end

	for _, Descendant in ipairs(Aircraft:GetDescendants()) do
		if Descendant:IsA("BasePart") then
			Descendant.CanCollide = false
		end
	end

	local ConfiguredContacts = 0
	local GroundContacts = {}

	for _, GearName in ipairs({"FrontGear", "LeftGear", "RightGear"}) do
		local Gear = LandingGear:FindFirstChild(GearName)
		if not Gear then
			warn(string.format("Aero: Landing gear '%s' was not found.", GearName))
			continue
		end

		local GearParts = {}
		if Gear:IsA("BasePart") then
			table.insert(GearParts, Gear)
		end
		for _, Descendant in ipairs(Gear:GetDescendants()) do
			if Descendant:IsA("BasePart") then
				table.insert(GearParts, Descendant)
			end
		end

		if #GearParts == 0 then
			warn(string.format("Aero: Landing gear '%s' contains no BaseParts.", GearName))
			continue
		end

		-- Find the lowest BasePart in this gear assembly using its oriented
		-- bounding-box height, so the proxy follows the model's real placement.
		local LowestPart = nil
		local LowestY = math.huge
		for _, Part in ipairs(GearParts) do
			local HalfHeight =
				math.abs(Part.CFrame.RightVector.Y) * Part.Size.X * 0.5
				+ math.abs(Part.CFrame.UpVector.Y) * Part.Size.Y * 0.5
				+ math.abs(Part.CFrame.LookVector.Y) * Part.Size.Z * 0.5
			local BottomY = Part.Position.Y - HalfHeight
			if BottomY < LowestY then
				LowestY = BottomY
				LowestPart = Part
			end
		end

		local Radius = math.clamp(
			math.min(LowestPart.Size.X, LowestPart.Size.Z) * 0.5,
			0.25,
			0.4
		)

		local Contact = Instance.new("Part")
		Contact.Name = "AeroGroundContact_" .. GearName
		Contact.Shape = Enum.PartType.Ball
		Contact.Size = Vector3.one * (Radius * 2)
		Contact.CFrame = CFrame.new(
			LowestPart.Position.X,
			LowestY + Radius,
			LowestPart.Position.Z
		)
		Contact.Transparency = 1
		Contact.CastShadow = false
		Contact.Anchored = false
		Contact.Massless = true
		Contact.CanCollide = true
		Contact.CanTouch = false
		Contact.CanQuery = false
		Contact.CollisionGroup = LowestPart.CollisionGroup
		Contact.CustomPhysicalProperties = PhysicalProperties.new(
			0.01, 0.05, 0, 100, 100
		)
		Contact.Parent = Aircraft

		local Weld = Instance.new("WeldConstraint")
		Weld.Part0 = Root
		Weld.Part1 = Contact
		Weld.Parent = Contact

		table.insert(GroundContacts, Contact)
		ConfiguredContacts += 1
	end

	if ConfiguredContacts == 0 then
		warn("Aero: No landing-ground contact points could be created.")
		return false
	end

	print(string.format(
		"Aero: Configured %d landing-ground contact points; visual airframe collisions disabled.",
		ConfiguredContacts
	))
	return true, GroundContacts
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
		if LiftDirection:Dot(WingUp) < 0 then
			LiftDirection = -LiftDirection
		end
	else
		LiftDirection = Vector3.zero
	end

	return Results, LiftDirection
end

local function CalculateFinArea(Fin)
	if not Fin or not Fin:IsA("BasePart") then
		return 0
	end
	-- The fin's broad surface is its local Y-Z plane.
	return Fin.Size.Y * Fin.Size.Z * STUDS_TO_METERS ^ 2
end

local function UpdateVerticalFins(Task, AirDensity)
	local AircraftForward = -Task.Wing1.CFrame.LookVector
	local AircraftRight = Task.Wing1.CFrame.RightVector
	local WeightedBeta = 0
	local TotalArea = 0
	local WeightedPressure = 0

	for _, Fin in ipairs({Task.Fin1, Task.Fin2}) do
		if Fin and Fin.Parent then
			local FinVelocity = Fin:GetVelocityAtPosition(Fin.Position)
			local ForwardSpeed = FinVelocity:Dot(AircraftForward)
			local SideSpeed = FinVelocity:Dot(AircraftRight)
			local Airspeed = FinVelocity.Magnitude * STUDS_TO_METERS
			local DynamicPressure = 0.5 * AirDensity * Airspeed * Airspeed
			local Area = CalculateFinArea(Fin)
			local Beta = 0
			local SideForce = 0

			-- The fin model is defined for normal forward airflow. Do not let
			-- reverse airflow or near-zero forward speed invert the rudder and
			-- weathercock signs; the fins produce no modeled sideforce there.
			if ForwardSpeed > 1 then
				Beta = math.clamp(
					math.atan2(SideSpeed, ForwardSpeed),
					-MAX_SIDESLIP_ANGLE,
					MAX_SIDESLIP_ANGLE
				)
				local SideForceCoefficient = -FIN_DIRECTIONAL_STABILITY * Beta
					+ FIN_RUDDER_AUTHORITY * Task.YawInput
				SideForce = DynamicPressure * Area * SideForceCoefficient
			end
			local ForceObject = Task.FinForces[Fin]
			if ForceObject then
				-- Positive yaw input commands nose-left: rightward force at
				-- the aft fins creates that yaw moment through the lever arm.
				ForceObject.Force = AircraftRight * SideForce * NEWTONS_TO_ROBLOX_FORCE
			end

			WeightedBeta += Beta * Area
			WeightedPressure += DynamicPressure * Area
			TotalArea += Area
		end
	end

	return WeightedBeta / math.max(TotalArea, 1e-4),
		WeightedPressure / math.max(TotalArea, 1e-4)
end

local function ApplyRotationalDamping(Task, Root, DynamicPressure, Airspeed)
	if DynamicPressure <= 0 or Airspeed <= 1 then
		Task.YawTorque.Torque = Vector3.zero
		return
	end

	local Forward = -Task.Wing1.CFrame.LookVector
	local Right = -Task.Wing1.CFrame.RightVector
	local Up = Task.Wing1.CFrame.UpVector
	local AngularVelocity = Root.AssemblyAngularVelocity
	local RollRate = AngularVelocity:Dot(Forward)
	local PitchRate = AngularVelocity:Dot(Right)
	local YawAxis = -Up
	local YawRate = AngularVelocity:Dot(YawAxis)
	local Speed = math.max(Airspeed, 1)

	local RollMoment = DynamicPressure * Task.WingArea * Task.WingSpan ^ 2
		* ROLL_DAMPING_COEFFICIENT * RollRate / (2 * Speed)
	local PitchMoment = DynamicPressure * Task.WingArea * Task.MeanChord ^ 2
		* PITCH_DAMPING_COEFFICIENT * PitchRate / (2 * Speed)
	local YawMoment = DynamicPressure * Task.WingArea * Task.WingSpan ^ 2
		* YAW_DAMPING_COEFFICIENT * YawRate / (2 * Speed)

	local TorqueNewtons = -Forward * RollMoment - Right * PitchMoment - YawAxis * YawMoment
	Task.YawTorque.Torque = TorqueNewtons / ROBLOX_TORQUE_TO_NEWTON_METERS
end

local function IsAircraftGrounded(Task)
	for _, Contact in ipairs(Task.GroundContacts) do
		if Contact.Parent then
			local Radius = Contact.Size.Y * 0.5
			local GroundHit = workspace:Raycast(
				Contact.Position,
				Vector3.new(0, -(Radius + 0.15), 0),
				Task.GroundRaycastParams
			)
			if GroundHit then
				return true
			end
		end
	end

	return false
end

local function UpdatePitchControl(
	Task, Root, Wing1, Wing1Results, Wing2Results,
	Airspeed, StallSpeed, WeightNewtons, AerodynamicPitchMomentNewtons
)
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

	local Grounded = IsAircraftGrounded(Task)
	local AircraftForward = -Wing1.CFrame.LookVector
	local PitchAngle = math.asin(math.clamp(AircraftForward.Y, -1, 1))
	local EffectivePitchInput = Task.PitchInput
	local PitchInputAllowed = true

	-- Keep pitch locked during the low-speed ground roll. Once near stall
	-- speed, allow rotation to continue while the main gear still supports
	-- the aircraft; otherwise the grounded check can deadlock takeoff.
	if Grounded and EffectivePitchInput > 0
		and Airspeed < StallSpeed * GROUND_PITCH_ENABLE_SPEED_FACTOR then
		EffectivePitchInput = 0
		PitchInputAllowed = false
	end

	-- AssemblyAngularVelocity is in world-space radians per second.
	-- Project it onto the aircraft's local pitch axis.
	local PitchAxis = -Wing1.CFrame.RightVector
	local PitchRate = Root.AssemblyAngularVelocity:Dot(PitchAxis)

	-- With no airflow, the target rate becomes zero. The controller still
	-- damps existing rotation instead of allowing an uncontrolled spin.
	local PressureScale = math.sqrt(
		math.max(DynamicPressure, 0) / PITCH_REFERENCE_DYNAMIC_PRESSURE
	)
	local TargetPitchRate
	local GroundTargetAoA = nil

	-- Keep the takeoff AoA controller active through the initial climb while
	-- the pilot keeps holding pitch. Otherwise leaving the runway would
	-- instantly switch back to an unlimited pitch-rate command.
	if Grounded and EffectivePitchInput > 0 then
		Task.GroundRotationActive = true
	end
	if Task.PitchInput <= 0 then
		Task.GroundRotationActive = false
	end

	if Task.GroundRotationActive and Task.PitchInput > 0
		and EffectivePitchInput > 0 then
		-- Estimate the AoA needed for the configured lift margin using the
		-- main-wing reference area. This prevents unlimited nose-up rotation.
		local EffectiveArea = math.max(Task.WingArea, 1)
		local RequiredLiftCoefficient =
			(WeightNewtons * GROUND_LIFT_MARGIN)
			/ math.max(DynamicPressure * EffectiveArea, 1)

		GroundTargetAoA = math.clamp(
			RequiredLiftCoefficient / LIFT_CURVE_SLOPE + ZERO_LIFT_ANGLE,
			GROUND_MINIMUM_AOA,
			GROUND_MAXIMUM_AOA
		)

		local CurrentAoA = 0
		local AoACount = 0
		for _, Results in ipairs({Wing1Results, Wing2Results}) do
			if Results then
				CurrentAoA += Results.AoA
				AoACount += 1
			end
		end

		if AoACount > 0 then
			CurrentAoA /= AoACount
		end

		local AoAError = GroundTargetAoA - CurrentAoA
		TargetPitchRate = math.clamp(
			AoAError * GROUND_AOA_RESPONSE,
			-MAX_PITCH_RATE,
			MAX_PITCH_RATE
		)
	else
		TargetPitchRate = math.clamp(
			EffectivePitchInput * PITCH_CONTROL_RATE * PressureScale,
			-MAX_PITCH_RATE,
			MAX_PITCH_RATE
		)
	end

	local DesiredPitchAcceleration = math.clamp(
		(TargetPitchRate - PitchRate) * PITCH_RATE_RESPONSE,
		-MAX_PITCH_ACCELERATION,
		MAX_PITCH_ACCELERATION
	)

	-- Counter the measured aerodynamic pitching moment while applying the
	-- commanded angular acceleration. Without this feed-forward term, a zero
	-- pitch-rate target produces zero control torque even when the wings and
	-- stabilizers are actively pitching the aircraft nose-down or nose-up.
	-- Convert the aerodynamic moment from N*m to Roblox torque units.
	-- Leave aerodynamic pitching moments active. The controller adds the
	-- pilot-commanded acceleration instead of cancelling the airframe's
	-- natural response, which previously made it feel unnaturally rigid.
	local RobloxPitchMoment = Task.PitchInertia * DesiredPitchAcceleration
	-- Help the nose rotate around the main wheels during takeoff
	if Grounded and Task.GroundRotationActive then
		local MainGear = Vector3.zero
		local Count = 0
		for _, Contact in ipairs(Task.GroundContacts) do
			if Contact.Name ~= "AeroGroundContact_FrontGear" then
				MainGear += Contact.Position
				Count += 1
			end
		end

		if Count > 0 then
			MainGear /= Count
			local Forward = -Wing1.CFrame.LookVector
			local FlatForward = Vector3.new(Forward.X, 0, Forward.Z)
			if FlatForward.Magnitude > 1e-4 then
				FlatForward = FlatForward.Unit
				local Distance = (Root.AssemblyCenterOfMass - MainGear):Dot(FlatForward)
				RobloxPitchMoment += Root.AssemblyMass
					* EARTH_GRAVITY_STUDS * math.max(Distance, 0)
			end
		end
	end

	Task.PitchTorque.Torque = PitchAxis * RobloxPitchMoment

	local PitchMomentNewtons = RobloxPitchMoment * ROBLOX_TORQUE_TO_NEWTON_METERS
	return PitchMomentNewtons, PitchRate, DynamicPressure, TargetPitchRate,
		Grounded, PitchInputAllowed, PitchAngle, GroundTargetAoA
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
	local AirspeedMetersPerSecond = Speed * STUDS_TO_METERS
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

	local AircraftForward = -Wing1.CFrame.LookVector
	local AircraftRight = Wing1.CFrame.RightVector
	local AircraftUp = Wing1.CFrame.UpVector

	Task.ThrustForce.Force =
		AircraftForward * Mass * ACCELERATION * Task.Throttle

	if Speed > 0.1 then
		Task.BodyDragForce.Force =
			-Velocity.Unit * Mass * BodyDragCoefficient * Speed * Speed
	else
		Task.BodyDragForce.Force = Vector3.zero
	end

	local Wing1 = Task.Wing1
	local Wing2 = Task.Wing2

	-- Modest fuselage side resistance; the tail fins provide directional stability.
	local SideAxis = AircraftRight
	local SideSpeed = Velocity:Dot(SideAxis)
	local SideAcceleration = math.clamp(-SideSpeed * 0.35, -20, 20)
	Task.BodyDragForce.Force += SideAxis * Mass * SideAcceleration
	local Stabilizer1 = Task.Stabilizer1
	local Stabilizer2 = Task.Stabilizer2

	local Wing1Results, Wing1LiftDirection = CalculateWing(Aircraft, Wing1)
	local Wing2Results, Wing2LiftDirection = CalculateWing(Aircraft, Wing2)
	local Stabilizer1Results, Stabilizer1LiftDirection = CalculateWing(Aircraft, Stabilizer1)
	local Stabilizer2Results, Stabilizer2LiftDirection = CalculateWing(Aircraft, Stabilizer2)

	local AverageDynamicPressure = 0
	local DynamicPressureCount = 0
	for _, Results in ipairs({Wing1Results, Wing2Results, Stabilizer1Results, Stabilizer2Results}) do
		if Results then
			AverageDynamicPressure += Results.DynamicPressure
			DynamicPressureCount += 1
		end
	end
	if DynamicPressureCount > 0 then
		AverageDynamicPressure /= DynamicPressureCount
	end

	Task.Wing1Force.Force = Vector3.zero
	Task.Wing2Force.Force = Vector3.zero
	if Task.Stabilizer1Force then
		Task.Stabilizer1Force.Force = Vector3.zero
	end
	if Task.Stabilizer2Force then
		Task.Stabilizer2Force.Force = Vector3.zero
	end

	local TotalVerticalLiftNewtons = 0
	local TotalLiftMagnitudeNewtons = 0
	local StabilizerVerticalLiftNewtons = 0
	local AerodynamicPitchMomentNewtons = 0

	local function ApplySurfaceForce(ForceObject, Surface, Results, LiftDirection, IsStabilizer)
		if not ForceObject or not Results or not Surface then
			return
		end

		local SurfaceVelocity = Surface:GetVelocityAtPosition(Surface.Position)
		local Lift = LiftDirection * Results.Lift
		local Drag = Vector3.zero

		if SurfaceVelocity.Magnitude > 0.1 then
			Drag = -SurfaceVelocity.Unit * Results.Drag
		end

		local AerodynamicForceNewtons = Lift + Drag

		-- Apply lift at the real surface location. The aft stabilizers create
		-- the opposing pitching moment that the previous wing-only model lacked.
		ForceObject.Force = AerodynamicForceNewtons * NEWTONS_TO_ROBLOX_FORCE

		local OffsetMeters = (Surface.Position - Root.AssemblyCenterOfMass) * STUDS_TO_METERS
		local SurfaceMoment = OffsetMeters:Cross(AerodynamicForceNewtons)
		AerodynamicPitchMomentNewtons += SurfaceMoment:Dot(-Wing1.CFrame.RightVector)

		TotalVerticalLiftNewtons += Lift.Y
		TotalLiftMagnitudeNewtons += math.abs(Results.Lift)

		if IsStabilizer then
			StabilizerVerticalLiftNewtons += Lift.Y
		end
	end

	ApplySurfaceForce(Task.Wing1Force, Wing1, Wing1Results, Wing1LiftDirection, false)
	ApplySurfaceForce(Task.Wing2Force, Wing2, Wing2Results, Wing2LiftDirection, false)
	ApplySurfaceForce(Task.Stabilizer1Force, Stabilizer1, Stabilizer1Results, Stabilizer1LiftDirection, true)
	ApplySurfaceForce(Task.Stabilizer2Force, Stabilizer2, Stabilizer2Results, Stabilizer2LiftDirection, true)

	-- The vertical fins generate weathercock stability and rudder response.
	-- Since they sit above and behind the centre of mass, their actual
	-- sideforce naturally couples yaw and roll without an arbitrary torque.
	local SideslipAngle, FinDynamicPressure = UpdateVerticalFins(Task, AirDensity)
	local ReferenceDynamicPressure = AverageDynamicPressure
	if FinDynamicPressure > 0 then
		ReferenceDynamicPressure = (ReferenceDynamicPressure + FinDynamicPressure) * 0.5
	end
	ApplyRotationalDamping(Task, Root, ReferenceDynamicPressure, AirspeedMetersPerSecond)

	local PitchMoment, PitchRate, DynamicPressure, TargetPitchRate,
		Grounded, PitchInputAllowed, PitchAngle, GroundTargetAoA =
		UpdatePitchControl(
			Task, Root, Wing1, Wing1Results, Wing2Results,
			AirspeedMetersPerSecond, StallSpeedMetersPerSecond,
			WeightNewtons, AerodynamicPitchMomentNewtons
		)

	-- Yaw is now generated by aerodynamic force at the tail, not a direct
	-- angular-rate motor. The value is retained for telemetry only.
	local YawAxis = -AircraftUp
	local YawRate = Root.AssemblyAngularVelocity:Dot(YawAxis)
	local TargetYawRate = Task.YawInput * FIN_RUDDER_AUTHORITY
		* math.clamp(Speed / 15, 0, 1)

	Task.DebugAccumulator += DeltaTime
	if DEBUG_PHYSICS and Task.DebugAccumulator >= DEBUG_INTERVAL then
		Task.DebugAccumulator %= DEBUG_INTERVAL
		local VerticalLiftNewtons = TotalVerticalLiftNewtons
		local LiftRatio = WeightNewtons > 0
			and VerticalLiftNewtons / WeightNewtons
			or 0
		local AoA1 = Wing1Results and math.deg(Wing1Results.AoA) or 0
		local AoA2 = Wing2Results and math.deg(Wing2Results.AoA) or 0
		local CL1 = Wing1Results and Wing1Results.LiftCoefficient or 0
		local CL2 = Wing2Results and Wing2Results.LiftCoefficient or 0
		local Pitch = math.deg(PitchAngle)

		print(string.format(
			"[Aero] Speed=%.1fstud/s Airspeed=%.1fm/s Mass=%.1fkg WingArea=%.2fm^2 StallSpeed=%.1fm/s TargetSpeed=%.1fstud/s Throttle=%.2f Lift=%.1fN VerticalLift=%.1fN StabilizerLift=%.1fN Weight=%.1fN Ratio=%.3f AeroPitchMoment=%.1fNm AoA1=%.2fdeg CL1=%.2f AoA2=%.2fdeg CL2=%.2f Pitch=%.2fdeg GroundTargetAoA=%.2fdeg Vy=%.1fstud/s PitchInput=%.0f PitchMoment=%.1fNm PitchRate=%.2fdeg/s TargetPitchRate=%.2fdeg/s q=%.1fPa Grounded=%s PitchAllowed=%s YawInput=%.0f YawRate=%.2fdeg/s RudderCommand=%.2f Beta=%.2fdeg",
			Speed, AirspeedMetersPerSecond, MassKilograms, Task.WingArea,
			StallSpeedMetersPerSecond, TargetSpeedStudsPerSecond, Task.Throttle,
			TotalLiftMagnitudeNewtons, VerticalLiftNewtons, StabilizerVerticalLiftNewtons,
			WeightNewtons, LiftRatio, AerodynamicPitchMomentNewtons,
			AoA1, CL1, AoA2, CL2, Pitch,
			GroundTargetAoA and math.deg(GroundTargetAoA) or 0,
			Velocity.Y, Task.PitchInput, PitchMoment,
			math.deg(PitchRate), math.deg(TargetPitchRate), DynamicPressure,
			tostring(Grounded), tostring(PitchInputAllowed), Task.YawInput,
			math.deg(YawRate), TargetYawRate, math.deg(SideslipAngle)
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
	local Stabilizer1 = Aircraft:FindFirstChild("Stabilizer1")
	local Stabilizer2 = Aircraft:FindFirstChild("Stabilizer2")
	local Fin1 = Aircraft:FindFirstChild("Fin1")
	local Fin2 = Aircraft:FindFirstChild("Fin2")

	if Stabilizer1 and not Stabilizer1:IsA("BasePart") then
		Stabilizer1 = nil
	end
	if Stabilizer2 and not Stabilizer2:IsA("BasePart") then
		Stabilizer2 = nil
	end
	if Fin1 and not Fin1:IsA("BasePart") then Fin1 = nil end
	if Fin2 and not Fin2:IsA("BasePart") then Fin2 = nil end
	if not Fin1 or not Fin2 then
		warn("Aero: Fighter requires both vertical tail fins (Fin1 and Fin2).")
		return false
	end

	if Root.Anchored then
		warn("Aero: Aircraft PrimaryPart is anchored; physics cannot move the aircraft.")
		return false
	end

	if Wing1.AssemblyRootPart ~= Root.AssemblyRootPart
		or Wing2.AssemblyRootPart ~= Root.AssemblyRootPart then
		warn("Aero: Wing1 and Wing2 must be welded or constrained into the PrimaryPart assembly.")
		return false
	end

	for _, Stabilizer in pairs({Stabilizer1, Stabilizer2}) do
		if Stabilizer and Stabilizer.AssemblyRootPart ~= Root.AssemblyRootPart then
			warn("Aero: Horizontal stabilizers must be connected to the PrimaryPart assembly.")
			return false
		end
	end
	for _, Fin in ipairs({Fin1, Fin2}) do
		if Fin.AssemblyRootPart ~= Root.AssemblyRootPart then
			warn("Aero: Vertical tail fins must be connected to the PrimaryPart assembly.")
			return false
		end
	end

	AeroServer.RemoveTask(Player)
	local LandingGearConfigured, GroundContacts = ConfigureLandingGear(Aircraft, Root)
	if not LandingGearConfigured then
		return false
	end

	local WingArea = Aerodynamics.GetS({Wing1, Wing2})
	if WingArea <= 0 or WingArea == math.huge then
		warn("Aero: Wing reference area must be greater than zero.")
		return false
	end

	local GroundRaycastParams = RaycastParams.new()
	GroundRaycastParams.FilterType = Enum.RaycastFilterType.Exclude
	GroundRaycastParams.FilterDescendantsInstances = {Aircraft}
	GroundRaycastParams.IgnoreWater = true

	local WingSpan = (Wing1.Size.X + Wing2.Size.X) * STUDS_TO_METERS * 0.5
	local MeanChord = WingArea / math.max(WingSpan, 1e-3)
	local FinArea = CalculateFinArea(Fin1) + CalculateFinArea(Fin2)
	if FinArea <= 0 then
		warn("Aero: Vertical fin area must be greater than zero.")
		return false
	end

	local PitchInertia = CalculateAxisInertia(Aircraft, Root, Wing1.CFrame.RightVector)
	local YawInertia = CalculateAxisInertia(Aircraft, Root, Wing1.CFrame.UpVector)
	if PitchInertia <= 0 or PitchInertia == math.huge then
		warn("Aero: Could not calculate a valid pitch inertia for the aircraft assembly.")
		return false
	end
	if YawInertia <= 0 or YawInertia == math.huge then
		warn("Aero: Could not calculate a valid yaw inertia for the aircraft assembly.")
		return false
	end

	local Task = {
		Aircraft = Aircraft,
		Wing1 = Wing1,
		Wing2 = Wing2,
		Stabilizer1 = Stabilizer1,
		Stabilizer2 = Stabilizer2,
		Fin1 = Fin1,
		Fin2 = Fin2,
		FinArea = FinArea,
		WingSpan = WingSpan,
		MeanChord = MeanChord,
		Throttle = 0,
		ThrottleInput = 0,
		IncreaseThrottleDown = false,
		DecreaseThrottleDown = false,
		PitchInput = 0,
		YawInput = 0,
		YawLeftDown = false,
		YawRightDown = false,
		PitchUpDown = false,
		GroundRotationActive = false,
		PitchDownDown = false,
		PitchInertia = PitchInertia,
		YawInertia = YawInertia,
		WingArea = WingArea,
		DebugAccumulator = 0,
		GroundContacts = GroundContacts,
		GroundRaycastParams = GroundRaycastParams,
		GravityCompensationForce = CreateForce(Root, "GravityCompensationForce", true),
		ThrustForce = CreateForce(Root, "ThrustForce", true),
		BodyDragForce = CreateForce(Root, "BodyDragForce", true),
		-- Apply wing forces at each wing's attachment point so their
		-- physical distance from the centre of mass can create moments.
		Wing1Force = CreateForce(Wing1, "Wing1AerodynamicForce", false),
		Wing2Force = CreateForce(Wing2, "Wing2AerodynamicForce", false),
		Stabilizer1Force = Stabilizer1 and CreateForce(
			Stabilizer1, "Stabilizer1AerodynamicForce", false
		) or nil,
		Stabilizer2Force = Stabilizer2 and CreateForce(
			Stabilizer2, "Stabilizer2AerodynamicForce", false
		) or nil,
		FinForces = {
			[Fin1] = CreateForce(Fin1, "Fin1SideForce", false),
			[Fin2] = CreateForce(Fin2, "Fin2SideForce", false),
		},
		PitchTorque = CreatePitchTorque(Root),
		YawTorque = CreateYawTorque(Root),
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
	elseif Action == "YawLeft" then
		Task.YawLeftDown = IsDown
	elseif Action == "YawRight" then
		Task.YawRightDown = IsDown
	else
		return
	end

	Task.ThrottleInput =
		(Task.IncreaseThrottleDown and 1 or 0)
		- (Task.DecreaseThrottleDown and 1 or 0)

	Task.PitchInput =
		(Task.PitchUpDown and 1 or 0)
		- (Task.PitchDownDown and 1 or 0)

	-- Positive input requests nose-left; the controller applies torque around -Up.
	Task.YawInput =
		(Task.YawLeftDown and 1 or 0)
		- (Task.YawRightDown and 1 or 0)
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
	