local Aerodynamics = {}

local CD0 = 0.025
local INDUCED_DRAG_FACTOR = 0.05
local POST_STALL_DRAG_COEFFICIENT = 1.2
local MAX_LIFT_COEFFICIENT = 1.6
local LIFT_CURVE_SLOPE = 2 * math.pi
local ZERO_LIFT_ANGLE = math.rad(-2)
local STALL_ANGLE = math.rad(15)
local POST_STALL_DECAY_ANGLE = math.rad(20)
local STUDS_TO_METERS = 0.28

function Aerodynamics.GetRHO(Altitude)
	Altitude = math.max(0, Altitude)

	local Temperature = math.max(288.15 - 0.0065 * Altitude, 1)
	return 1.225 * (Temperature / 288.15) ^ 4.2561
end

function Aerodynamics.GetS(Wings)
	local TotalArea = 0

	for _, Wing in ipairs(Wings) do
		if Wing and Wing:IsA("BasePart") then
			-- Aircraft convention: span is local X and chord is local Z.
			TotalArea += Wing.Size.X * Wing.Size.Z * STUDS_TO_METERS ^ 2
		end
	end

	return TotalArea
end

function Aerodynamics.GetV(Velocity, WindVelocity)
	return (Velocity - WindVelocity).Magnitude * STUDS_TO_METERS
end

function Aerodynamics.GetAoA(WingForward, RelativeWind, WingUp, WingRight)
	if WingForward.Magnitude < 1e-6 or RelativeWind.Magnitude < 1e-6
		or WingUp.Magnitude < 1e-6 then
		return 0
	end

	-- RelativeWind points toward the aircraft. Reverse it to get the
	-- aircraft's direction of travel through the air.
	local FlightDirection = -RelativeWind.Unit
	local ForwardComponent = FlightDirection:Dot(WingForward.Unit)
	local UpComponent = FlightDirection:Dot(WingUp.Unit)

	-- Conventional AoA is positive when the wing chord points above
	-- the flight path. The sign here is therefore the negative of the
	-- flight direction's component along the wing's up axis.
	return math.atan2(-UpComponent, ForwardComponent)
end

function Aerodynamics.GetPressure(Rho, V)
	return 0.5 * Rho * V * V
end

function Aerodynamics.GetLiftCoefficient(AoA)
	-- A small negative zero-lift angle models a cambered wing.
	local EffectiveAoA = AoA - ZERO_LIFT_ANGLE
	local AbsoluteAoA = math.abs(EffectiveAoA)

	-- Linear lift response before stall.
	local LinearLift = LIFT_CURVE_SLOPE * AbsoluteAoA
	if AbsoluteAoA <= STALL_ANGLE then
		return math.sign(EffectiveAoA) * math.min(
			LinearLift,
			MAX_LIFT_COEFFICIENT
		)
	end

	-- After stall, lift decays smoothly instead of remaining pinned at
	-- the maximum coefficient at extreme angles of attack.
	local PostStallLift = MAX_LIFT_COEFFICIENT
		* math.exp(-(AbsoluteAoA - STALL_ANGLE) / POST_STALL_DECAY_ANGLE)

	-- A stalled wing still makes some lift, like a flat plate (peaks near 45 deg).
	local FlatPlateLift = 1.1 * math.sin(2 * AbsoluteAoA)

	return math.sign(EffectiveAoA) * math.max(PostStallLift, FlatPlateLift)
end

function Aerodynamics.GetDragCoefficient(CL, AoA)
	local EffectiveAoA = (AoA or 0) - ZERO_LIFT_ANGLE
	local AbsoluteEffectiveAoA = math.abs(EffectiveAoA)
	local StallBlend = math.clamp(
		(AbsoluteEffectiveAoA - STALL_ANGLE) / (math.pi / 2 - STALL_ANGLE),
		0,
		1
	)

	-- Separated-flow drag rises after stall and approaches a flat-plate
	-- value near 90 degrees. This empirical term prevents near-zero drag
	-- when a deeply stalled wing has almost no lift.
	local SeparatedFlowDrag =
		POST_STALL_DRAG_COEFFICIENT * math.sin(math.abs(AoA or 0)) ^ 2 * StallBlend

	return CD0 + INDUCED_DRAG_FACTOR * CL * CL + SeparatedFlowDrag
end

function Aerodynamics.GetLiftForce(Q, S, CL)
	return Q * S * CL
end

function Aerodynamics.GetDragForce(Q, S, CD)
	return Q * S * CD
end

function Aerodynamics.GetStallSpeed(Weight, Area, Rho)
	if Weight <= 0 or Area <= 0 or Rho <= 0 then
		return 0
	end

	-- Vstall = sqrt(2W / (rho * S * CLmax)); result is metres/second.
	return math.sqrt(2 * Weight / (Rho * Area * MAX_LIFT_COEFFICIENT))
end

function Aerodynamics.Calculate(Rho, V, S, WingForward, RelativeWind, WingUp, WingRight)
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

	local AoA = Aerodynamics.GetAoA(WingForward, RelativeWind, WingUp, WingRight)
	local Q = Aerodynamics.GetPressure(Rho, V)
	local CL = Aerodynamics.GetLiftCoefficient(AoA)
	local CD = Aerodynamics.GetDragCoefficient(CL, AoA)

	return {
		AoA = AoA,
		DynamicPressure = Q,
		LiftCoefficient = CL,
		DragCoefficient = CD,
		Lift = Aerodynamics.GetLiftForce(Q, S, CL),
		Drag = Aerodynamics.GetDragForce(Q, S, CD),
	}
end

return Aerodynamics
