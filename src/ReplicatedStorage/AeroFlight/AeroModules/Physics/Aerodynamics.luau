local Aerodynamics = {}

-- Configuration
local CD0 = 0.025
local K = 0.05

local MAX_LIFT_COEFFICIENT = 1.2

local STUDS_TO_METERS = 0.28

-- AIR DENSITY
function Aerodynamics.GetRHO(Altitude)
	Altitude = math.max(0, Altitude)

	local Temperature = math.max(
		288.15 - 0.0065 * Altitude,
		1
	)

	return 1.225 * (Temperature / 288.15) ^ 4.2561
end

-- WING AREA
function Aerodynamics.GetS(Wings)
	local TotalArea = 0

	for _, Wing in ipairs(Wings) do
		local Area = Wing.Size.X * Wing.Size.Z

		TotalArea += Area * STUDS_TO_METERS ^ 2
	end

	return TotalArea
end

-- AIRSPEED
function Aerodynamics.GetV(Velocity, WindVelocity)
	local RelativeVelocity = Velocity - WindVelocity

	return RelativeVelocity.Magnitude * STUDS_TO_METERS
end

-- ANGLE OF ATTACK
function Aerodynamics.GetAoA(
	WingForward,
	RelativeWind,
	WingUp,
	WingRight
)
	local Forward = WingForward.Unit
	local Wind = RelativeWind.Unit
	local Right = WingRight.Unit

	-- Convert airflow direction into aircraft travel direction.
	local FlightDirection = -Wind

	local SinAngle =
		Right:Dot(FlightDirection:Cross(Forward))

	local CosAngle =
		FlightDirection:Dot(Forward)

	return math.atan2(SinAngle, CosAngle)
end

-- DYNAMIC PRESSURE
function Aerodynamics.GetPressure(Rho, V)
	return 0.5 * Rho * V ^ 2
end

-- LIFT COEFFICIENT
function Aerodynamics.GetLiftCoefficient(AoA)
	local CL = 2 * math.pi * AoA

	-- Simplified lift limit.
	return math.clamp(
		CL,
		-MAX_LIFT_COEFFICIENT,
		MAX_LIFT_COEFFICIENT
	)
end

-- DRAG COEFFICIENT
function Aerodynamics.GetDragCoefficient(CL)
	return CD0 + K * CL ^ 2
end

-- LIFT FORCE
function Aerodynamics.GetLiftForce(Q, S, CL)
	return Q * S * CL
end

-- DRAG FORCE
function Aerodynamics.GetDragForce(Q, S, CD)
	return Q * S * CD
end

-- COMPLETE AERODYNAMIC CALCULATION
function Aerodynamics.Calculate(
	Rho,
	V,
	S,
	WingForward,
	RelativeWind,
	WingUp,
	WingRight
)
	if V <= 0 or S <= 0 then
		return {
			AoA = 0,
			DynamicPressure = 0,
			LiftCoefficient = 0,
			DragCoefficient = CD0,
			Lift = 0,
			Drag = 0,
		}
	end

	local AoA = Aerodynamics.GetAoA(
		WingForward,
		RelativeWind,
		WingUp,
		WingRight
	)

	local Q = Aerodynamics.GetPressure(Rho, V)

	local CL = Aerodynamics.GetLiftCoefficient(AoA)
	local CD = Aerodynamics.GetDragCoefficient(CL)

	local Lift = Aerodynamics.GetLiftForce(Q, S, CL)
	local Drag = Aerodynamics.GetDragForce(Q, S, CD)

	return {
		AoA = AoA,
		DynamicPressure = Q,
		LiftCoefficient = CL,
		DragCoefficient = CD,
		Lift = Lift,
		Drag = Drag,
	}
end

return Aerodynamics