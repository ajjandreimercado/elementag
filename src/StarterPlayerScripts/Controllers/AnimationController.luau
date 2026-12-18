--!strict
-- Procedural animation system, run on every client for every R15 character.
--
-- How it works
--   Roblox's default animations still play underneath. Each frame, after the Animator has written
--   each joint's Transform (PreSimulation), we blend our own pose over it per joint, then write the
--   result again just before rendering (PreRender) so nothing overwrites it in between.
--   Joints can be Motor6D (classic rigs) or AnimationConstraint (Roblox's newer joint system).
--   Every joint angle and blend weight is driven by a damped spring, not a lerp, so poses arrive with
--   anticipation, slight overshoot and follow-through instead of snapping.
--   Moves are keyframe clips (wind-up, contact, follow-through, settle) sampled each frame and fed
--   to the springs; limbs sample slightly late so they trail the body.
--   On top of the pose sit additive layers: lean with speed, banking into turns, torso inertia from
--   acceleration, breathing when idle, landing squash, hit stagger, slope alignment while sliding,
--   and the whole-body rotations for flips, cartwheels, rolls and the Wind corkscrew.
--   IKControl puts hands on walls and ledges, feet on uneven ground, heads on the nearest threat,
--   and IT's hand out toward the runner it is about to tag.
--
-- Poses come from MovementController for you and from character attributes (Flow / FlowSide /
-- FlowSeq, set by the server) for everyone else. Air, landing, roll, hit and flinch reactions are
-- worked out locally from each character's velocity, so they cost no network traffic.
--
-- Joint axes (R15, C0 unrotated): +X swings a limb forward / leans the body back,
-- +Z swings a limb toward the character's right / leans the body to its left.
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local TweenService = game:GetService("TweenService")
local Debris = game:GetService("Debris")

local Config = require(ReplicatedStorage.Shared.Config)
local Movement = require(script.Parent.MovementController)
local MV = Config.Movement

local player = Players.LocalPlayer
local AnimationController = {}

local JOINTS = {
	Root = "LowerTorso", Waist = "UpperTorso", Neck = "Head",
	LeftShoulder = "LeftUpperArm", RightShoulder = "RightUpperArm",
	LeftElbow = "LeftLowerArm", RightElbow = "RightLowerArm",
	LeftHip = "LeftUpperLeg", RightHip = "RightUpperLeg",
	LeftKnee = "LeftLowerLeg", RightKnee = "RightLowerLeg",
}
local GHOST_PARTS = {
	"UpperTorso", "LowerTorso", "LeftUpperArm", "LeftLowerArm", "RightUpperArm", "RightLowerArm",
	"LeftUpperLeg", "LeftLowerLeg", "RightUpperLeg", "RightLowerLeg",
}

type Angles = { [string]: Vector3 }
type Target = { j: Angles, weight: number, pos: Vector3, freq: number, damp: number }
type JointState = { motor: any, ang: Vector3, angV: Vector3, w: number, wV: number, base: CFrame, out: CFrame? }
type IKEntry = { ctl: IKControl, target: Attachment, w: number }

local rigs: { [Model]: any } = {}

-- helpers ----------------------------------------------------------------------------------
local function V(x: number, y: number?, z: number?): Vector3
	return Vector3.new(x, y or 0, z or 0)
end

local function rot(a: Vector3): CFrame
	return CFrame.Angles(math.rad(a.X), math.rad(a.Y), math.rad(a.Z))
end

local function flat(v: Vector3): Vector3
	return Vector3.new(v.X, 0, v.Z)
end

-- Damped spring step. damp < 1 overshoots a little (follow-through), damp = 1 settles without overshoot.
local function spring(x: any, v: any, target: any, freq: number, damp: number, dt: number): (any, any)
	local f = 2 * math.pi * freq
	local a = (target - x) * (f * f) - v * (2 * damp * f)
	v += a * dt
	return x + v * dt, v
end

-- Swap left/right joints and flip the sideways axes.
local function mirror(p: Angles): Angles
	local out = {}
	for name, a in p do
		local n = name
		if name:sub(1, 4) == "Left" then
			n = "Right" .. name:sub(5)
		elseif name:sub(1, 5) == "Right" then
			n = "Left" .. name:sub(6)
		end
		out[n] = Vector3.new(a.X, -a.Y, -a.Z)
	end
	return out
end

local function T(j: Angles, weight: number, pos: Vector3, freq: number, damp: number): Target
	return { j = j, weight = weight, pos = pos, freq = freq, damp = damp }
end

local function ease(p: number): number -- ease-out for spins: fast start, soft finish
	return 1 - (1 - math.clamp(p, 0, 1)) ^ 2.2
end

-- keyframe clips ------------------------------------------------------------------------------
-- A clip is a list of key poses at normalized times (0..1). Between keys the pose is eased
-- (smoothstep), then the springs below add overshoot and follow-through. Elbows, knees and the
-- neck sample the clip slightly late, so limbs trail the body (overlapping action).
-- Joints missing from a key are treated as neutral (zero) for that key.
type Key = { t: number, j: Angles, pos: Vector3 }
type Clip = { len: number, keys: { Key }, loop: boolean }

local function K(t: number, j: Angles, pos: Vector3?): Key
	return { t = t, j = j, pos = pos or Vector3.zero }
end

local function clip(len: number, keys: { Key }, loop: boolean?): Clip
	return { len = len, keys = keys, loop = loop == true }
end

local function smooth(a: number): number
	return a * a * (3 - 2 * a)
end

local function sampleAt(c: Clip, p: number): (Angles, Vector3)
	local keys = c.keys
	p = if c.loop then p % 1 else math.clamp(p, 0, 1)
	local a, b = keys[1], keys[#keys]
	for i = 1, #keys - 1 do
		if p <= keys[i + 1].t then
			a, b = keys[i], keys[i + 1]
			break
		end
	end
	local span = b.t - a.t
	local u = if span > 0 then smooth(math.clamp((p - a.t) / span, 0, 1)) else 0
	local out: Angles = {}
	for n, v in a.j do out[n] = v:Lerp(b.j[n] or Vector3.zero, u) end
	for n, v in b.j do
		if not a.j[n] then out[n] = Vector3.zero:Lerp(v, u) end
	end
	return out, a.pos:Lerp(b.pos, u)
end

local DISTAL = { LeftElbow = true, RightElbow = true, LeftKnee = true, RightKnee = true, Neck = true }
local function sample(c: Clip, p: number, lag: number?): (Angles, Vector3)
	local out, pos = sampleAt(c, p)
	if lag and lag > 0 then
		local late = sampleAt(c, p - lag)
		for n in DISTAL do
			if late[n] then out[n] = late[n] end
		end
	end
	return out, pos
end

-- Swap the legs (not a full mirror): for cycles where the body stays tilted one way, like a wall-run.
local function swapLegs(p: Angles): Angles
	local out = table.clone(p)
	out.LeftHip, out.RightHip = p.RightHip, p.LeftHip
	out.LeftKnee, out.RightKnee = p.RightKnee, p.LeftKnee
	return out
end

-- Sprint, layered over the default run at speed: high knee drive, hard arm pump, torso counter-twist.
-- Key 0 = right foot strike, 0.25 = passing with the left knee driving up; the second half mirrors it.
local SPRINT_STRIKE: Angles = {
	Root = V(-14), Waist = V(-4, -10, 0), Neck = V(4, 10, 0),
	RightHip = V(55), RightKnee = V(-20), LeftHip = V(-35), LeftKnee = V(-55),
	RightShoulder = V(-50, 0, 8), RightElbow = V(70), LeftShoulder = V(65, 0, -8), LeftElbow = V(95),
}
local SPRINT_PASS: Angles = {
	Root = V(-16), Waist = V(-4),
	RightHip = V(-10), RightKnee = V(-25), LeftHip = V(70), LeftKnee = V(-115),
	RightShoulder = V(10, 0, 8), RightElbow = V(85), LeftShoulder = V(10, 0, -8), LeftElbow = V(85),
}
local SPRINT = clip(1, {
	K(0, SPRINT_STRIKE, V(0, -0.15, 0)),
	K(0.25, SPRINT_PASS, V(0, 0.12, 0)),
	K(0.5, mirror(SPRINT_STRIKE), V(0, -0.15, 0)),
	K(0.75, mirror(SPRINT_PASS), V(0, 0.12, 0)),
	K(1, SPRINT_STRIKE, V(0, -0.15, 0)),
}, true)

-- Wall-run, written for a wall on the right: body tilted off the wall, legs stepping along it,
-- outer arm pumping, inner hand on the wall (IK) or held out toward it.
local WR_BASE: Angles = { Root = V(-14, -8, 32), Waist = V(-6, -8, -8), Neck = V(10, 10, -15) }
local function wr(extra: Angles): Angles
	local p = table.clone(WR_BASE)
	for n, a in extra do p[n] = a end
	return p
end
local WR_A = wr({
	RightHip = V(50, 0, 20), RightKnee = V(-35), LeftHip = V(-25, 0, 10), LeftKnee = V(-60),
	LeftShoulder = V(60, 0, -20), LeftElbow = V(90),
})
local WR_B = wr({
	RightHip = V(0, 0, 18), RightKnee = V(-30), LeftHip = V(75, 0, 12), LeftKnee = V(-120),
	LeftShoulder = V(0, 0, -35), LeftElbow = V(70),
})
local WALLRUN = clip(1, {
	K(0, WR_A), K(0.25, WR_B),
	K(0.5, swapLegs(wr({ RightHip = V(50, 0, 20), RightKnee = V(-35), LeftHip = V(-25, 0, 10), LeftKnee = V(-60),
		LeftShoulder = V(-45, 0, -30), LeftElbow = V(60) }))),
	K(0.75, swapLegs(wr({ RightHip = V(0, 0, 18), RightKnee = V(-30), LeftHip = V(75, 0, 12), LeftKnee = V(-120),
		LeftShoulder = V(10, 0, -35), LeftElbow = V(80) }))),
	K(1, WR_A),
}, true)

-- Wall climb: knee drives up and steps, the other leg pushes, head looks up the wall.
local CLIMB_A: Angles = {
	Root = V(-6), Neck = V(30),
	LeftHip = V(80), LeftKnee = V(-100), RightHip = V(20), RightKnee = V(-30),
	LeftShoulder = V(170, 0, -10), RightShoulder = V(120, 0, 10), RightElbow = V(60), LeftElbow = V(10),
}
local CLIMB = clip(1, { K(0, CLIMB_A), K(0.5, mirror(CLIMB_A)), K(1, CLIMB_A) }, true)

-- Speed vault: left hand plants, legs tuck and swing past the right side, then land into a stride.
local VAULT = clip(MV.VaultTime, {
	K(0, {
		Root = V(-25), LeftShoulder = V(60, 0, -10), LeftElbow = V(10), RightShoulder = V(-30, 0, 20),
		RightHip = V(30), RightKnee = V(-40), LeftHip = V(-20), LeftKnee = V(-30),
	}),
	K(0.35, {
		Root = V(-15, 40, 25), Waist = V(0, -25, 0), Neck = V(0, -30, 0),
		LeftShoulder = V(40, 0, -25), LeftElbow = V(5), RightShoulder = V(30, 0, 70), RightElbow = V(20),
		LeftHip = V(85, 0, 30), LeftKnee = V(-70), RightHip = V(80, 0, 35), RightKnee = V(-95),
	}, V(0, 0.4, 0)),
	K(0.7, {
		Root = V(-5, 20, 10), Waist = V(0, -10, 0), Neck = V(0, -15, 0),
		LeftShoulder = V(10, 0, -20), RightShoulder = V(20, 0, 50), RightElbow = V(20),
		LeftHip = V(50, 0, 15), LeftKnee = V(-20), RightHip = V(30, 0, 20), RightKnee = V(-15),
	}, V(0, 0.2, 0)),
	K(1, {
		Root = V(-12), RightHip = V(45), RightKnee = V(-25), LeftHip = V(-20), LeftKnee = V(-50),
		RightShoulder = V(-30, 0, 10), RightElbow = V(50), LeftShoulder = V(40, 0, -10), LeftElbow = V(60),
	}, V(0, -0.3, 0)),
})

-- Mantle: reach, pull up, press over the ledge with a knee on it, step through to standing.
local MANTLE = clip(MV.MantleTime, {
	K(0, {
		Root = V(-10), Neck = V(25), LeftShoulder = V(165, 0, -10), RightShoulder = V(165, 0, 10),
		LeftElbow = V(15), RightElbow = V(15), LeftHip = V(20), LeftKnee = V(-30), RightHip = V(-5), RightKnee = V(-20),
	}, V(0, -0.2, 0)),
	K(0.3, {
		Root = V(-25), Waist = V(-15), Neck = V(15), LeftShoulder = V(110, 0, -15), RightShoulder = V(110, 0, 15),
		LeftElbow = V(110), RightElbow = V(110), LeftHip = V(70), LeftKnee = V(-100), RightHip = V(30), RightKnee = V(-60),
	}),
	K(0.65, {
		Root = V(-45), Waist = V(-20), Neck = V(30), LeftShoulder = V(30, 0, -25), RightShoulder = V(30, 0, 25),
		LeftElbow = V(10), RightElbow = V(10), LeftHip = V(110), LeftKnee = V(-130), RightHip = V(10), RightKnee = V(-50),
	}),
	K(1, {
		Root = V(-15), Waist = V(-5), Neck = V(5), LeftShoulder = V(15, 0, -12), RightShoulder = V(15, 0, 12),
		LeftElbow = V(30), RightElbow = V(30), LeftHip = V(55), LeftKnee = V(-60), RightHip = V(-15), RightKnee = V(-30),
	}),
})

-- Baseball-style power slide: hips low and turned a little sideways, lead leg straight out,
-- trail leg folded under, back hand dragging on the floor, front arm up for balance.
local SLIDE: Angles = {
	Root = V(55, 18, -6), Waist = V(-28, -12, 4), Neck = V(-22, -8, 0),
	RightHip = V(38, 0, 6), RightKnee = V(-4), -- lead leg straight
	LeftHip = V(-5, 0, -18), LeftKnee = V(-110), -- trail leg folded under
	RightShoulder = V(-35, 0, 45), RightElbow = V(10), -- hand on the floor (IK takes over when available)
	LeftShoulder = V(80, 0, -30), LeftElbow = V(55),
}
-- slide entry: drop the hips and throw the arms forward, then settle into the slide
local SLIDE_IN = clip(0.22, {
	K(0, {
		Root = V(20, 10, -4), Waist = V(-20), LeftShoulder = V(60, 0, -30), RightShoulder = V(60, 0, 30),
		LeftElbow = V(30), RightElbow = V(30), LeftKnee = V(-70), RightKnee = V(-40), LeftHip = V(30), RightHip = V(40),
	}, V(0, -1, 0)),
	K(1, SLIDE, V(0, -2.2, 0)),
})

-- forward dash: explosive push-off with the knee driven up, then streamline
local DASH_FWD: Angles = {
	Root = V(-35), Waist = V(-10), Neck = V(25),
	LeftShoulder = V(-70, 0, -25), RightShoulder = V(-70, 0, 25), LeftElbow = V(10), RightElbow = V(10),
	LeftHip = V(35), LeftKnee = V(-60), RightHip = V(-40), RightKnee = V(-30),
}
local DASH_IN = clip(0.2, {
	K(0, {
		Root = V(-40), Waist = V(-12), Neck = V(25), LeftHip = V(-30), LeftKnee = V(-20),
		RightHip = V(70), RightKnee = V(-80), LeftShoulder = V(70, 0, -10), LeftElbow = V(80),
		RightShoulder = V(-60, 0, 15), RightElbow = V(30),
	}, V(0, -0.4, 0)),
	K(1, DASH_FWD),
})
local DODGE_RIGHT: Angles = {
	Root = V(-8, 0, -18), Waist = V(0, 0, 6), Neck = V(0, 0, 10),
	LeftHip = V(0, 0, -28), LeftKnee = V(-8), -- push-off leg extended
	RightHip = V(30, 0, 12), RightKnee = V(-55),
	LeftShoulder = V(10, 0, -55), RightShoulder = V(25, 0, 30), LeftElbow = V(25), RightElbow = V(30),
}
local DODGE_LEFT = mirror(DODGE_RIGHT)
local BACKSTEP: Angles = {
	Root = V(16), Waist = V(6), Neck = V(-10),
	LeftHip = V(-30), LeftKnee = V(-25), RightHip = V(45), RightKnee = V(-70),
	LeftShoulder = V(45, 0, -30), RightShoulder = V(45, 0, 30), LeftElbow = V(40), RightElbow = V(40),
}

-- parkour roll (the spin itself is the Root layer): dive with the arms, tuck tight, come up running
local ROLL_TUCK: Angles = {
	Waist = V(-35), Neck = V(-40), LeftHip = V(110, 0, -10), RightHip = V(110, 0, 10),
	LeftKnee = V(-135), RightKnee = V(-135), LeftShoulder = V(70, 0, -25), RightShoulder = V(70, 0, 25),
	LeftElbow = V(90), RightElbow = V(90),
}
local ROLL = clip(0.5, {
	K(0, {
		Waist = V(-25), Neck = V(-30), LeftShoulder = V(120, 0, -20), RightShoulder = V(120, 0, 20),
		LeftElbow = V(30), RightElbow = V(30), LeftHip = V(40), RightHip = V(40), LeftKnee = V(-60), RightKnee = V(-60),
	}),
	K(0.3, ROLL_TUCK), K(0.7, ROLL_TUCK),
	K(1, {
		Root = V(-15), Neck = V(10), RightHip = V(60), RightKnee = V(-70), LeftHip = V(-10), LeftKnee = V(-40),
		LeftShoulder = V(30, 0, -10), RightShoulder = V(-20, 0, 10), LeftElbow = V(60), RightElbow = V(60),
	}),
})

local STUNNED: Angles = {
	Waist = V(-20), Neck = V(-30), LeftShoulder = V(5, 0, -8), RightShoulder = V(5, 0, 8),
	LeftKnee = V(-15), RightKnee = V(-15),
}
local STRIKE: Angles = { RightShoulder = V(100, 0, -10), RightElbow = V(5), Waist = V(0, -25, 0), LeftShoulder = V(-35, 0, -15) }
local FLAIL: Angles = {
	LeftShoulder = V(70, 0, -75), RightShoulder = V(70, 0, 75), LeftElbow = V(50), RightElbow = V(50),
	LeftKnee = V(-30), RightKnee = V(-30),
}

-- Element forms --------------------------------------------------------------------------------
-- Martial-arts bending forms: grounded stances, footwork (the hips drop and shift), and the
-- element driven out of the hands and feet. Each form: wind-up, strike (key at STRIKE_AT, in step
-- with the server effect), follow-through, then settle. The server fires the effect
-- Config.Abilities.CastTime * 0.22 seconds after the cast, so the strike key sits there.
local CAST_LEN = Config.Abilities.CastTime * 1.8
local STRIKE_AT = math.min(0.3, Config.Abilities.CastTime * 0.22 / CAST_LEN + 0.05) -- + network delay
local READY: Angles = {
	LeftShoulder = V(30, 0, -15), RightShoulder = V(30, 0, 15), LeftElbow = V(80), RightElbow = V(80),
	LeftHip = V(20, 0, -10), RightHip = V(20, 0, 10), LeftKnee = V(-30), RightKnee = V(-30),
}

local FORMS: { [string]: Clip } = {
	-- Fire: chamber the fist, drive a fire punch, then ride the flames forward like a jet
	Fire = clip(0.75, {
		K(0, {
			Root = V(-10, 25, 0), Waist = V(0, 20, 0), RightShoulder = V(-40, 0, 25), RightElbow = V(110),
			LeftShoulder = V(80, 0, -15), LeftElbow = V(40), RightHip = V(-20), LeftHip = V(40), LeftKnee = V(-60),
		}, V(0, -0.5, 0)),
		K(0.15, {
			Root = V(-30, -15, 0), Waist = V(0, -25, 0), Neck = V(20, 15, 0),
			RightShoulder = V(95, 0, -5), RightElbow = V(0), LeftShoulder = V(-40, 0, -20), LeftElbow = V(80),
			LeftHip = V(50), LeftKnee = V(-30), RightHip = V(-35), RightKnee = V(-20),
		}, V(0, -0.3, 0)),
		K(0.4, {
			Root = V(-60), Waist = V(-5), Neck = V(45), LeftShoulder = V(150, 0, -10), RightShoulder = V(150, 0, 10),
			LeftElbow = V(10), RightElbow = V(10), LeftHip = V(-10, 0, -5), RightHip = V(-10, 0, 5),
			LeftKnee = V(-15), RightKnee = V(-15),
		}, V(0, 0.3, 0)),
		K(0.62, {
			Root = V(-55), Waist = V(-5), Neck = V(40), LeftShoulder = V(140, 0, -15), RightShoulder = V(140, 0, 15),
			LeftElbow = V(15), RightElbow = V(15), LeftHip = V(-5, 0, -8), RightHip = V(-15, 0, 8),
			LeftKnee = V(-25), RightKnee = V(-10),
		}, V(0, 0.2, 0)),
		K(1, {
			Root = V(-15), LeftHip = V(45), LeftKnee = V(-55), RightHip = V(-20), RightKnee = V(-35),
			RightShoulder = V(60), RightElbow = V(90), LeftShoulder = V(40, 0, -10), LeftElbow = V(100),
		}, V(0, -0.4, 0)),
	}),
	-- Frost: gather overhead in an arc, drop into a wide stance and press the palms to the ground,
	-- sweep the frost outward, flow back to ready
	Frost = clip(CAST_LEN, {
		K(0, {
			Root = V(8), Neck = V(20), LeftShoulder = V(170, 0, -35), RightShoulder = V(170, 0, 35),
			LeftElbow = V(20), RightElbow = V(20), LeftHip = V(15), RightHip = V(15), LeftKnee = V(-25), RightKnee = V(-25),
		}, V(0, 0.2, 0)),
		K(STRIKE_AT, {
			Root = V(-20), Waist = V(-15), Neck = V(-5), LeftShoulder = V(40, 0, -30), RightShoulder = V(40, 0, 30),
			LeftElbow = V(5), RightElbow = V(5), LeftHip = V(70, 0, -30), RightHip = V(70, 0, 30),
			LeftKnee = V(-95), RightKnee = V(-95),
		}, V(0, -1, 0)),
		K(0.4, {
			Root = V(-10), LeftShoulder = V(15, 0, -85), RightShoulder = V(15, 0, 85), LeftElbow = V(10), RightElbow = V(10),
			LeftHip = V(60, 0, -28), RightHip = V(60, 0, 28), LeftKnee = V(-85), RightKnee = V(-85),
		}, V(0, -0.9, 0)),
		K(0.65, {
			LeftShoulder = V(60, 0, -45), RightShoulder = V(60, 0, 45), LeftElbow = V(60), RightElbow = V(60),
			LeftHip = V(35, 0, -18), RightHip = V(35, 0, 18), LeftKnee = V(-55), RightKnee = V(-55),
		}, V(0, -0.5, 0)),
		K(1, READY),
	}),
	-- Wind: coil low and twisted, uncoil with a rising sweep and kick (the corkscrew spin is the Root
	-- layer), wrap the arms through the spin, then open into the glide
	Wind = clip(CAST_LEN, {
		K(0, {
			Root = V(-20, 40, 0), Waist = V(0, 30, 0), LeftHip = V(55, 0, -15), RightHip = V(55), LeftKnee = V(-90), RightKnee = V(-90),
			LeftShoulder = V(-20, 0, -50), RightShoulder = V(30, 0, 40), LeftElbow = V(40), RightElbow = V(40),
		}, V(0, -0.8, 0)),
		K(STRIKE_AT, {
			Root = V(5, -20, 0), Waist = V(0, -30, 0), Neck = V(25), LeftShoulder = V(160, 0, -40), RightShoulder = V(120, 0, 60),
			LeftElbow = V(10), RightElbow = V(10), RightHip = V(85), RightKnee = V(-20), LeftHip = V(-10), LeftKnee = V(-15),
		}, V(0, 0.3, 0)),
		K(0.45, {
			Neck = V(15), LeftShoulder = V(80, 0, -40), RightShoulder = V(80, 0, 40), LeftElbow = V(120), RightElbow = V(120),
			LeftHip = V(20, 0, 8), RightHip = V(20, 0, -8), LeftKnee = V(-30), RightKnee = V(-30),
		}),
		K(0.75, {
			Root = V(-20), Neck = V(20), LeftShoulder = V(0, 0, -85), RightShoulder = V(0, 0, 85), LeftElbow = V(5), RightElbow = V(5),
			LeftHip = V(-10, 0, -12), RightHip = V(-10, 0, 12), LeftKnee = V(-20), RightKnee = V(-20),
		}),
		K(1, {
			Root = V(-20), Neck = V(20), LeftShoulder = V(0, 0, -85), RightShoulder = V(0, 0, 85), LeftElbow = V(5), RightElbow = V(5),
			LeftHip = V(-10, 0, -12), RightHip = V(-10, 0, 12), LeftKnee = V(-20), RightKnee = V(-20),
		}),
	}),
	-- Earth: lift the knee high, stomp into a horse stance with both fists driven down, then raise
	-- the earth with the palms and finish with the fists overhead
	Earth = clip(CAST_LEN, {
		K(0, {
			Root = V(8), Neck = V(-10), RightHip = V(100), RightKnee = V(-110), LeftKnee = V(-15),
			LeftShoulder = V(60, 0, -20), RightShoulder = V(60, 0, 20), LeftElbow = V(120), RightElbow = V(120),
		}),
		K(STRIKE_AT, {
			Root = V(-15), Waist = V(-20), LeftHip = V(45, 0, -25), RightHip = V(45, 0, 25), LeftKnee = V(-70), RightKnee = V(-70),
			LeftShoulder = V(30, 0, -20), RightShoulder = V(30, 0, 20), LeftElbow = V(5), RightElbow = V(5),
		}, V(0, -1, 0)),
		K(0.4, {
			Root = V(10), Waist = V(10), Neck = V(25), LeftShoulder = V(110, 0, -25), RightShoulder = V(110, 0, 25),
			LeftElbow = V(45), RightElbow = V(45), LeftHip = V(35, 0, -20), RightHip = V(35, 0, 20),
			LeftKnee = V(-50), RightKnee = V(-50),
		}, V(0, -0.5, 0)),
		K(0.65, {
			Neck = V(30), LeftShoulder = V(165, 0, -15), RightShoulder = V(165, 0, 15), LeftElbow = V(25), RightElbow = V(25),
			LeftHip = V(15, 0, -15), RightHip = V(15, 0, 15), LeftKnee = V(-30), RightKnee = V(-30),
		}),
		K(1, READY),
	}),
	-- Storm: turn side-on and draw two fingers back with the lead arm aiming, thrust the lightning
	-- through, hold the line, pull back to guard
	Storm = clip(CAST_LEN, {
		K(0, {
			Root = V(0, 35, 0), Waist = V(0, 20, 0), RightShoulder = V(-30, 0, 55), RightElbow = V(90),
			LeftShoulder = V(90, 0, -10), LeftElbow = V(5), LeftHip = V(35), LeftKnee = V(-45), RightHip = V(-20), RightKnee = V(-30),
		}, V(0, -0.5, 0)),
		K(STRIKE_AT, {
			Root = V(-20, -30, 0), Waist = V(0, -20, 0), Neck = V(10, 20, 0), RightShoulder = V(95, 0, -5), RightElbow = V(0),
			LeftShoulder = V(-45, 0, -30), LeftElbow = V(40), LeftHip = V(50), LeftKnee = V(-40), RightHip = V(-35), RightKnee = V(-15),
		}, V(0, -0.4, 0)),
		K(0.45, {
			Root = V(-10, -25, 0), Waist = V(0, -15, 0), Neck = V(5, 15, 0), RightShoulder = V(85), RightElbow = V(15),
			LeftShoulder = V(-35, 0, -25), LeftElbow = V(50), LeftHip = V(40), LeftKnee = V(-35), RightHip = V(-25), RightKnee = V(-15),
		}, V(0, -0.3, 0)),
		K(0.7, {
			Root = V(-8), RightShoulder = V(40, 0, 15), RightElbow = V(100), LeftShoulder = V(50, 0, -15), LeftElbow = V(90),
			LeftHip = V(20), RightHip = V(20), LeftKnee = V(-30), RightKnee = V(-30),
		}),
		K(1, READY),
	}),
}

-- per-element particle look for the hands and feet during a form
local TEX_FIRE = "rbxasset://textures/particles/fire_main.dds"
local TEX_SMOKE = "rbxasset://textures/particles/smoke_main.dds"
local TEX_SPARK = "rbxasset://textures/particles/sparkles_main.dds"
local FORM_FX: { [string]: any } = {
	Fire = { tex = TEX_FIRE, c0 = Color3.fromRGB(255, 225, 130), c1 = Color3.fromRGB(255, 70, 20), size = { 0.5, 1.4 },
		speed = { 1, 3 }, life = { 0.25, 0.45 }, rate = 70, accel = V(0, 8, 0), light = 1, spread = 25,
		limbs = { "RightHand", "LeftHand", "RightFoot", "LeftFoot" } },
	Frost = { tex = TEX_SPARK, c0 = Color3.new(1, 1, 1), c1 = Color3.fromRGB(120, 210, 255), size = { 0.35, 0.12 },
		speed = { 1, 3 }, life = { 0.5, 0.8 }, rate = 45, accel = V(0, -5, 0), light = 0.6, spread = 180,
		limbs = { "RightHand", "LeftHand" } },
	Wind = { tex = TEX_SMOKE, c0 = Color3.fromRGB(235, 250, 245), c1 = Color3.fromRGB(170, 230, 215), size = { 0.6, 2 },
		speed = { 3, 6 }, life = { 0.3, 0.5 }, rate = 35, accel = Vector3.zero, light = 0.2, spread = 40,
		limbs = { "RightHand", "LeftHand", "RightFoot", "LeftFoot" } },
	Earth = { tex = TEX_SMOKE, c0 = Color3.fromRGB(170, 120, 75), c1 = Color3.fromRGB(110, 80, 55), size = { 0.5, 1.6 },
		speed = { 1, 3 }, life = { 0.4, 0.7 }, rate = 40, accel = V(0, -12, 0), light = 0, spread = 60,
		limbs = { "RightHand", "LeftHand", "RightFoot" } },
	Storm = { tex = TEX_SPARK, c0 = Color3.fromRGB(255, 255, 200), c1 = Color3.fromRGB(170, 120, 255), size = { 0.3, 0.1 },
		speed = { 8, 14 }, life = { 0.12, 0.22 }, rate = 90, accel = Vector3.zero, light = 1, spread = 180,
		limbs = { "RightHand", "LeftHand" } },
}

local function targetFor(rig: any, pose: string, side: number, now: number, flatSpeed: number, onGround: boolean): Target
	local cycle = (rig.phase / (2 * math.pi)) % 1
	local tp = now - rig.poseT
	if pose == "Slide" then
		local p, pos
		if tp < SLIDE_IN.len then
			p, pos = sample(SLIDE_IN, tp / SLIDE_IN.len)
		else
			p, pos = table.clone(SLIDE), V(0, -2.2, 0)
			p.LeftShoulder = SLIDE.LeftShoulder + V(0, 0, 6 * math.sin(now * 9)) -- balance arm trembles at speed
		end
		if rig.hasIK then p.RightShoulder, p.RightElbow = nil, nil end
		return T(p, 1, pos, 9, 0.65)
	elseif pose == "Dash" then
		if side == 0 then
			local p, pos = sample(DASH_IN, tp / DASH_IN.len, 0.1)
			return T(p, 1, pos, 12, 0.55)
		end
		local p = if side == 1 then DODGE_RIGHT elseif side == -1 then DODGE_LEFT else BACKSTEP
		return T(p, 1, V(0, -0.4, 0), 8, 0.55)
	elseif pose == "WallRun" then
		local p = sample(WALLRUN, cycle, 0.04)
		if rig.hasIK then
			p.RightShoulder, p.RightElbow = nil, nil
		else
			p.RightShoulder, p.RightElbow = V(25, 0, 85), V(25) -- hand on the wall without IK
		end
		local dir = if side < 0 then -1 else 1
		return T(if dir < 0 then mirror(p) else p, 1, V(0.7 * dir, -0.3, 0), 12, 0.7)
	elseif pose == "Climb" then
		local p = sample(CLIMB, cycle, 0.05)
		if rig.hasIK then
			p.LeftShoulder, p.RightShoulder, p.LeftElbow, p.RightElbow = nil, nil, nil, nil
		end
		return T(p, 1, Vector3.zero, 12, 0.75)
	elseif pose == "Vault" then
		local p, pos = sample(VAULT, tp / VAULT.len, 0.08)
		if rig.hasIK and tp / VAULT.len < 0.6 then p.LeftShoulder, p.LeftElbow = nil, nil end -- planted hand
		return T(p, 1, pos, 16, 0.65)
	elseif pose == "Mantle" then
		local p, pos = sample(MANTLE, tp / MANTLE.len, 0.06)
		return T(p, 1, pos, 16, 0.7)
	elseif pose == "Flip" then
		local tuck = math.sin(math.clamp(rig.flipP, 0, 1) * math.pi)
		if math.abs(side) == 1 then -- cartwheel: limbs spread wide
			return T({
				LeftShoulder = V(0, 0, -150 * tuck), RightShoulder = V(0, 0, 150 * tuck),
				LeftHip = V(0, 0, -40 * tuck), RightHip = V(0, 0, 40 * tuck), Neck = V(0, 0, -15 * tuck * side),
			}, 1, Vector3.zero, 14, 0.8)
		end
		return T({
			Waist = V(-20 * tuck), Neck = V(-25 * tuck),
			LeftHip = V(95 * tuck, 0, -10), RightHip = V(95 * tuck, 0, 10),
			LeftKnee = V(-125 * tuck), RightKnee = V(-125 * tuck),
			LeftShoulder = V(60 * tuck, 0, -20), RightShoulder = V(60 * tuck, 0, 20),
			LeftElbow = V(80 * tuck), RightElbow = V(80 * tuck),
		}, 1, Vector3.zero, 14, 0.8)
	elseif pose == "Roll" then
		local p = sample(ROLL, rig.flipP, 0.05)
		return T(p, 1, Vector3.zero, 16, 0.75)
	elseif pose == "Glide" then
		local flap = math.sin(now * 3) * 6
		return T({
			Root = V(-25), Neck = V(20),
			LeftShoulder = V(0, 0, -85 - flap), RightShoulder = V(0, 0, 85 + flap), LeftElbow = V(5), RightElbow = V(5),
			LeftHip = V(-15, 0, -12), RightHip = V(-15, 0, 12), LeftKnee = V(-20), RightKnee = V(-20),
		}, 1, Vector3.zero, 3, 0.5)
	elseif pose == "Cast" then
		local form = FORMS[rig.castEl] or FORMS.Storm
		local p, pos = sample(form, rig.castP, 0.04)
		local w = if rig.castP > 0.8 then math.clamp((1 - rig.castP) / 0.2, 0, 1) else 1
		return T(p, w, pos, 15, 0.6)
	elseif pose == "Stunned" then
		return T(STUNNED, 0.8, Vector3.zero, 3, 0.8)
	elseif pose == "Rise" then -- long-jump leap: lead leg reaching, back leg trailing, arm thrown up
		return T({
			Root = V(-8), Neck = V(10), LeftHip = V(60), LeftKnee = V(-50), RightHip = V(-25), RightKnee = V(-70),
			LeftShoulder = V(-20, 0, -25), RightShoulder = V(110, 0, 15), RightElbow = V(30), LeftElbow = V(20),
		}, 0.7, Vector3.zero, 6, 0.7)
	elseif pose == "Fall" then -- arms out for balance, legs cycling, more the faster you fall
		local s = math.sin(rig.phase)
		return T({
			LeftShoulder = V(25 + 8 * s, 0, -70), RightShoulder = V(25 - 8 * s, 0, 70), LeftElbow = V(25), RightElbow = V(25),
			LeftHip = V(20 + 15 * s), RightHip = V(20 - 15 * s), LeftKnee = V(-45), RightKnee = V(-35), Neck = V(-12),
		}, 0.75 * rig.fallAmt, Vector3.zero, 4, 0.6)
	elseif pose == "Run" and onGround and flatSpeed > 20 then
		local p, pos = sample(SPRINT, cycle, 0.03)
		return T(p, math.clamp((flatSpeed - 20) / 12, 0, 1) * 0.85, pos, 12, 0.7)
	end
	return T({}, 0, Vector3.zero, 6, 0.9)
end

-- effects ---------------------------------------------------------------------------------------
local function emitter(parent: Attachment, color: Color3, size: number, speed: number, life: number): ParticleEmitter
	local e = Instance.new("ParticleEmitter")
	e.Color = ColorSequence.new(color)
	e.Size = NumberSequence.new(size, size * 2.5)
	e.Transparency = NumberSequence.new(0.4, 1)
	e.Lifetime = NumberRange.new(life * 0.6, life)
	e.Speed = NumberRange.new(speed * 0.5, speed)
	e.SpreadAngle = Vector2.new(60, 60)
	e.EmissionDirection = Enum.NormalId.Top
	e.Drag = 3
	e.Rate = 0
	e.Parent = parent
	return e
end

local ghostFolder = Instance.new("Folder")
ghostFolder.Name = "Afterimages"

-- A fading neon copy of the body: the motion trail for dashes, blinks and vaults.
local function afterimage(char: Model, color: Color3)
	for _, name in GHOST_PARTS do
		local part = char:FindFirstChild(name)
		if not (part and part:IsA("BasePart")) or part.Transparency >= 1 then continue end
		local ok, ghost = pcall(function() return part:Clone() end)
		if not ok or not ghost then continue end
		local g = ghost :: BasePart
		g:ClearAllChildren()
		g.Anchored = true
		g.CanCollide = false
		g.CanQuery = false
		g.CanTouch = false
		g.CastShadow = false
		g.Material = Enum.Material.Neon
		g.Color = color
		g.Transparency = 0.55
		if g:IsA("MeshPart") then (g :: MeshPart).TextureID = "" end
		g.CFrame = part.CFrame
		g.Parent = ghostFolder
		TweenService:Create(g, TweenInfo.new(0.3, Enum.EasingStyle.Quad, Enum.EasingDirection.Out), { Transparency = 1 }):Play()
		Debris:AddItem(g, 0.32)
	end
end

-- Style the hand/foot effects for an element form. Limbs the form does not use stay off.
local function styleForm(rig: any, el: string)
	local f = FORM_FX[el]
	if not f then return end
	for n, fx in rig.limbFx do
		fx.on = table.find(f.limbs, n) ~= nil
		local e: ParticleEmitter = fx.emit
		e.Texture = f.tex
		e.Color = ColorSequence.new(f.c0, f.c1)
		e.Size = NumberSequence.new(f.size[1], f.size[2])
		e.Speed = NumberRange.new(f.speed[1], f.speed[2])
		e.Lifetime = NumberRange.new(f.life[1], f.life[2])
		e.Acceleration = f.accel
		e.LightEmission = f.light
		e.SpreadAngle = Vector2.new(f.spread, f.spread)
		e.Transparency = NumberSequence.new(0.1, 1)
		e.RotSpeed = NumberRange.new(-180, 180)
		local t: Trail = fx.trail
		t.Color = ColorSequence.new(f.c0, f.c1)
		t.LightEmission = f.light
	end
	rig.handLight.Color = f.c1
end

-- rig setup ----------------------------------------------------------------------------------------
local function makeIK(hum: Humanoid, kind: Enum.IKControlType, chainRoot: Instance, effector: Instance): IKEntry
	local target = Instance.new("Attachment")
	target.Name = "FlowIKTarget"
	target.Parent = workspace.Terrain
	local ik = Instance.new("IKControl")
	ik.Type = kind
	ik.ChainRoot = chainRoot
	ik.EndEffector = effector
	ik.Target = target
	ik.Weight = 0
	ik.SmoothTime = 0.06
	ik.Enabled = false
	ik.Parent = hum
	return { ctl = ik, target = target, w = 0 }
end

-- The joint that drives `partName`. Prefers an active AnimationConstraint (newer avatar joints),
-- matched by name or by the part it moves, then an enabled Motor6D.
local function findJoint(char: Model, name: string, partName: string): Instance?
	local motor: Instance? = nil
	for _, d in char:GetDescendants() do
		if d:IsA("AnimationConstraint") and d.Enabled then
			local a1 = d.Attachment1
			if d.Name == name or (a1 and a1.Parent and a1.Parent.Name == partName) then return d end
		elseif d:IsA("Motor6D") and d.Name == name and d.Enabled ~= false then
			motor = d
		end
	end
	return motor
end

local warned: { [Model]: boolean } = setmetatable({}, { __mode = "k" }) :: any
local function skip(char: Model, why: string): nil
	if not warned[char] then
		warned[char] = true
		warn(string.format("[ElemenTag] no custom animations for %s: %s", char.Name, why))
	end
	return nil
end

local function buildRig(char: Model): any
	local hum = char:FindFirstChildOfClass("Humanoid")
	local root = char:FindFirstChild("HumanoidRootPart") :: BasePart?
	if not hum or not root then return nil end -- still loading
	if hum.RigType ~= Enum.HumanoidRigType.R15 then
		return skip(char, "avatar is R6. Set Game Settings > Avatar > Avatar Type to R15")
	end
	for _, n in { "LeftHand", "RightHand", "LeftFoot", "RightFoot", "UpperTorso", "Head" } do
		if not char:FindFirstChild(n) then return nil end -- still loading
	end
	local joints: { [string]: JointState } = {}
	local kinds = {}
	for name, partName in JOINTS do
		local motor = findJoint(char, name, partName)
		if not motor then
			if char:FindFirstChild(partName) then return skip(char, "found no joint for " .. partName) end
			return nil
		end
		kinds[motor.ClassName] = true
		joints[name] = { motor = motor, ang = Vector3.zero, angV = Vector3.zero, w = 0, wV = 0, base = CFrame.identity, out = nil }
	end
	local kindList = {}
	for k in kinds do table.insert(kindList, k) end
	print(string.format("[ElemenTag] animating %s (%s joints)", char.Name, table.concat(kindList, "+")))

	-- IK: hands (walls, ledges, reaching for a tag), feet (uneven ground), head (look at the threat)
	local ik: { [string]: IKEntry } = {}
	local ok = pcall(function()
		local P = Enum.IKControlType.Position
		ik.LeftHand = makeIK(hum, P, char.LeftUpperArm, char.LeftHand)
		ik.RightHand = makeIK(hum, P, char.RightUpperArm, char.RightHand)
		ik.LeftFoot = makeIK(hum, P, char.LeftUpperLeg, char.LeftFoot)
		ik.RightFoot = makeIK(hum, P, char.RightUpperLeg, char.RightFoot)
		ik.Look = makeIK(hum, Enum.IKControlType.LookAt, char.UpperTorso, char.Head)
	end)
	if not ok then
		for _, e in ik do e.target:Destroy() end
		table.clear(ik)
	end

	local params = RaycastParams.new()
	params.FilterType = Enum.RaycastFilterType.Exclude
	params.FilterDescendantsInstances = { char, ghostFolder }
	params.RespectCanCollide = true

	local feet = Instance.new("Attachment")
	feet.Name = "FlowFeet"
	feet.Position = Vector3.new(0, -2.8, 0)
	feet.Parent = root
	local owner = Players:GetPlayerFromCharacter(char)

	-- element ribbons and particles on the hands and feet, styled per form when a cast starts
	local limbFx = {}
	for _, n in { "RightHand", "LeftHand", "RightFoot", "LeftFoot" } do
		local part = char:FindFirstChild(n) :: BasePart
		local a0, a1, mid = Instance.new("Attachment"), Instance.new("Attachment"), Instance.new("Attachment")
		a0.Position, a1.Position = Vector3.new(0, 0.3, 0), Vector3.new(0, -0.3, 0)
		a0.Parent, a1.Parent, mid.Parent = part, part, part
		local trail = Instance.new("Trail")
		trail.Attachment0, trail.Attachment1 = a0, a1
		trail.Lifetime = 0.22
		trail.FaceCamera = true
		trail.WidthScale = NumberSequence.new(1, 0)
		trail.Transparency = NumberSequence.new(0.15, 1)
		trail.Enabled = false
		trail.Parent = part
		local e = Instance.new("ParticleEmitter")
		e.Rate = 0
		e.Parent = mid
		limbFx[n] = { trail = trail, emit = e, on = false }
	end
	local handLight = Instance.new("PointLight")
	handLight.Range = 10
	handLight.Brightness = 0
	handLight.Shadows = false
	handLight.Parent = char:FindFirstChild("RightHand")

	return {
		char = char, owner = owner, root = root, hum = hum, joints = joints,
		ik = ik, hasIK = ok, params = params, limbFx = limbFx, handLight = handLight, struck = true,
		pos = Vector3.zero, posV = Vector3.zero,
		lastPose = "Run", lastSeq = -1, poseT = 0,
		flipT = -10, flipSide = 0, flipP = 1,
		castT = -10, castEl = "Storm", castP = 1,
		rollT = -10, landT = 0, landPower = 0,
		strikeT = -10, hitT = -10, hitDur = 0.5, hitAmp = 0,
		hitAng = Vector3.zero, hitAngV = Vector3.zero,
		inert = Vector3.zero, inertV = Vector3.zero,
		lastVel = root.AssemblyLinearVelocity, lastVelY = 0, wasGround = true,
		lastYaw = 0, lean = 0, bank = 0, drop = 0, dropV = 0,
		slope = Vector3.zero, phase = 0, fallAmt = 0,
		ghostT = 0,
		lastSlow = if owner then (owner:GetAttribute("SlowUntil") :: number?) or 0 else 0,
		dust = emitter(feet, Color3.fromRGB(190, 190, 210), 0.6, 4, 0.6),
		sparks = emitter(feet, Color3.new(1, 1, 1), 0.25, 12, 0.4),
	}
end

local function destroyRig(rig: any)
	for _, e in rig.ik do e.target:Destroy() end
end

-- IK helpers --------------------------------------------------------------------------------------
local function setIK(rig: any, name: string, pos: Vector3?, weight: number, dt: number)
	local e = rig.ik[name]
	if not e then return end
	local want = if pos then weight else 0
	e.w += (want - e.w) * math.min(1, dt * 12)
	if pos then e.target.WorldPosition = pos end
	e.ctl.Weight = e.w
	e.ctl.Enabled = e.w > 0.01
end

local function ray(rig: any, from: Vector3, dir: Vector3): RaycastResult?
	return workspace:Raycast(from, dir, rig.params)
end

-- Threat to look/reach at: IT watches the nearest runner, runners watch the nearest IT.
local function nearestThreat(rig: any, range: number): (BasePart?, number)
	local owner = rig.owner
	if not owner or not owner:GetAttribute("InRound") then return nil, math.huge end
	local isIt = owner:GetAttribute("IsIt") == true
	local best, bestD = nil, range
	for _, other in Players:GetPlayers() do
		if other == owner or not other:GetAttribute("InRound") then continue end
		if (other:GetAttribute("IsIt") == true) == isIt then continue end
		local torso = other.Character and other.Character:FindFirstChild("UpperTorso") :: BasePart?
		if torso then
			local d = (torso.Position - rig.root.Position).Magnitude
			if d < bestD then best, bestD = torso, d end
		end
	end
	return best, bestD
end

-- per-frame -----------------------------------------------------------------------------------------
local function update(rig: any, dt: number)
	local char, root = rig.char :: Model, rig.root :: BasePart
	local owner: Player? = rig.owner
	local now = os.clock()

	-- 1. what is this character doing?
	local pose: string, side: number, seq: number
	if owner == player then
		pose, side, seq = Movement.Pose, Movement.PoseSide, Movement.PoseSeq
	else
		pose = (char:GetAttribute("Flow") :: string?) or "Run"
		side = (char:GetAttribute("FlowSide") :: number?) or 0
		seq = (char:GetAttribute("FlowSeq") :: number?) or 0
	end
	-- The local player's seq bumps on input, a frame before Movement publishes the new pose (it runs on
	-- Heartbeat, we run on PreSimulation), so only use up a bump once it arrives with its pose.
	local trigger = pose == "Flip" or pose == "Cast" or (pose == "Dash" and side == 3)
	if seq ~= rig.lastSeq and trigger then
		if pose == "Flip" then
			rig.flipT, rig.flipSide = now, side
		elseif pose == "Cast" and (now - rig.castT) / (FORMS[rig.castEl] or FORMS.Storm).len >= 1 then
			-- (a bump during a running form is a flip hidden behind the cast window: don't restart the form)
			rig.castT = now
			rig.castEl = if owner then (owner:GetAttribute("Element") :: string?) or "Storm" else "Storm"
			rig.struck = false
			styleForm(rig, rig.castEl)
		elseif pose == "Dash" and side == 3 then -- Fire's ability is a flame-propelled dash
			rig.castT, rig.castEl, rig.struck = now, "Fire", false
			styleForm(rig, "Fire")
		end
		rig.lastSeq = seq
	end
	rig.flipP = (now - rig.flipT) / MV.FlipTime
	-- another move or a stun cancels a form's follow-through, so it can't snap back in afterwards
	local stunnedNow = owner ~= nil and ((owner:GetAttribute("StunUntil") :: number?) or 0) > workspace:GetServerTimeNow()
	local formPose = pose == "Run" or pose == "Glide" or pose == "Cast" or (pose == "Dash" and side == 3)
	if stunnedNow or not formPose then rig.castT = -10 end
	rig.castP = (now - rig.castT) / (FORMS[rig.castEl] or FORMS.Storm).len
	if pose == "Flip" and rig.flipP >= 1 then pose = "Run" end
	if pose == "Dash" and side == 3 then pose = "Cast" end
	-- the form plays out its follow-through after the gameplay cast window ends
	if rig.castP < 1 and (pose == "Run" or pose == "Glide" or pose == "Cast") then
		pose = "Cast"
	elseif pose == "Cast" then
		pose = "Run"
	end

	local el = if owner then Config.Elements[owner:GetAttribute("Element") :: string] else nil
	local color = if el then el.Color else Color3.new(1, 1, 1)
	local serverNow = workspace:GetServerTimeNow()
	local stunned = owner ~= nil and ((owner:GetAttribute("StunUntil") :: number?) or 0) > serverNow

	-- 2. physical state, measured from the body itself (works the same for every client)
	local vel = root.AssemblyLinearVelocity
	local flatSpeed = flat(vel).Magnitude
	local floor = ray(rig, root.Position, Vector3.new(0, -3.6, 0))
	local onGround = floor ~= nil
	rig.phase += dt * math.clamp(flatSpeed / 2.2, 6, 22)

	if onGround and not rig.wasGround then -- touchdown
		local fall = rig.lastVelY
		if fall < MV.RollLanding and flatSpeed > 22 and pose == "Run" then
			rig.rollT = now -- parkour roll keeps the momentum instead of crunching
			rig.dust:Emit(14)
		elseif fall < MV.HardLanding then
			rig.landT = 0.3
			rig.landPower = math.clamp(-fall / 110, 0.4, 1)
			rig.dust:Emit(math.floor(math.clamp(-fall / 4, 8, 30)))
		elseif fall < -20 then
			rig.landT = 0.18
			rig.landPower = 0.25
			rig.dust:Emit(4)
		end
	end
	rig.wasGround = onGround
	rig.lastVelY = vel.Y

	-- local-only poses: roll, air, stunned
	local rollP = (now - rig.rollT) / 0.5
	if rollP < 1 and pose == "Run" then
		pose = "Roll"
		rig.flipP = rollP
	elseif pose == "Run" and stunned then
		pose = "Stunned"
	elseif pose == "Run" and not onGround then
		if vel.Y > 12 then
			pose = "Rise"
		elseif vel.Y < -25 then
			pose = "Fall"
		end
	end
	rig.fallAmt = math.clamp((-vel.Y - 25) / 60, 0, 1)

	-- entry bursts, so effects land on the same frame as the motion
	if pose ~= rig.lastPose then
		rig.poseT = now
		if pose == "Slide" then
			rig.sparks:Emit(20)
			rig.dust:Emit(10)
		elseif pose == "WallRun" or pose == "Climb" then
			rig.sparks:Emit(12)
		elseif pose == "Vault" or pose == "Mantle" then
			rig.dust:Emit(8)
		end
		rig.lastPose = pose
	end

	-- 3. reactions: getting tagged / slowed
	if owner then
		local slowUntil = (owner:GetAttribute("SlowUntil") :: number?) or 0
		if slowUntil > rig.lastSlow + 0.05 then
			rig.hitT, rig.hitDur, rig.hitAmp = now, 0.3, 0.35 -- flinch
			rig.hitAngV += Vector3.new(220, 0, (math.random() - 0.5) * 200)
		end
		rig.lastSlow = slowUntil
	end

	-- 4. pose targets, plus overlays (tag strike, flail)
	local target = targetFor(rig, pose, side, now, flatSpeed, onGround)
	local jt: { [string]: { a: Vector3, w: number } } = {}
	for name, a in target.j do
		jt[name] = { a = a, w = target.weight }
	end
	local function overlay(p: Angles, w: number)
		for name, a in p do
			local cur = jt[name]
			if not cur or w > cur.w then jt[name] = { a = a, w = w } end
		end
	end
	local strikeP = (now - rig.strikeT) / 0.35
	if strikeP < 1 then overlay(STRIKE, if strikeP < 0.6 then 1 else (1 - strikeP) / 0.4) end
	local hitP = (now - rig.hitT) / rig.hitDur
	if hitP < 1 then overlay(FLAIL, rig.hitAmp * (1 - hitP)) end

	-- 5. springs (sub-stepped so low frame rates stay stable)
	local steps = math.clamp(math.ceil(dt * 120), 1, 6)
	local h = dt / steps
	for name, j in rig.joints do
		local want = jt[name]
		local wantW = if want then want.w else 0
		local wantA = if want then want.a else j.ang -- released joints hold their angle while fading out
		for _ = 1, steps do
			j.ang, j.angV = spring(j.ang, j.angV, wantA, target.freq, target.damp, h)
			j.w, j.wV = spring(j.w, j.wV, wantW, target.freq, 1, h)
		end
	end
	for _ = 1, steps do
		rig.pos, rig.posV = spring(rig.pos, rig.posV, target.pos, target.freq, 0.8, h)
		rig.hitAng, rig.hitAngV = spring(rig.hitAng, rig.hitAngV, Vector3.zero, 3, 0.45, h)
	end

	-- inertia: the torso lags behind acceleration, then swings back
	local acc = (vel - rig.lastVel) / math.max(dt, 1 / 240)
	rig.lastVel = vel
	local localAcc = root.CFrame:VectorToObjectSpace(acc)
	local inertTarget = Vector3.new(math.clamp(-localAcc.Z * 0.08, -12, 12), 0, math.clamp(localAcc.X * 0.08, -12, 12))
	for _ = 1, steps do
		rig.inert, rig.inertV = spring(rig.inert, rig.inertV, inertTarget, 2.5, 0.5, h)
	end

	-- lean with speed, bank into turns
	local look = root.CFrame.LookVector
	local yaw = math.atan2(-look.X, -look.Z)
	local dyaw = (yaw - rig.lastYaw + math.pi) % (2 * math.pi) - math.pi
	rig.lastYaw = yaw
	local running = pose == "Run" and onGround
	local leanTarget = if running then -math.clamp((flatSpeed - 16) / 60, 0, 1) * 18 else 0
	local bankTarget = if running and flatSpeed > 12 then math.clamp(dyaw / math.max(dt, 1 / 240) * 6, -22, 22) else 0
	rig.lean += (leanTarget - rig.lean) * math.min(1, dt * 8)
	rig.bank += (bankTarget - rig.bank) * math.min(1, dt * 6)

	-- slide follows the slope under it
	local slopeTarget = Vector3.zero
	if pose == "Slide" and floor then
		local n = root.CFrame:VectorToObjectSpace(floor.Normal)
		slopeTarget = Vector3.new(math.deg(math.atan2(n.Z, n.Y)), 0, math.deg(math.atan2(-n.X, n.Y)))
	end
	rig.slope = rig.slope:Lerp(slopeTarget, math.min(1, dt * 10))

	rig.landT = math.max(0, rig.landT - dt)
	local squash = (rig.landT / 0.3) * rig.landPower

	-- 6. IK
	local up = Vector3.yAxis
	local hand: { [string]: Vector3? } = {}
	local handW = 1
	local rv = root.CFrame.RightVector
	if pose == "WallRun" and side ~= 0 then
		local name = if side > 0 then "RightHand" else "LeftHand"
		local shoulder = char:FindFirstChild(if side > 0 then "RightUpperArm" else "LeftUpperArm") :: BasePart
		local hit = ray(rig, shoulder.Position, rv * side * 5)
		if hit then hand[name] = hit.Position + hit.Normal * 0.35 + look * 1.0 + up * 0.6 end
	elseif pose == "Slide" and floor then
		-- back hand drags on the floor behind the hip
		hand.RightHand = floor.Position + rv * 1.6 - look * 1.2 + up * 0.25
	elseif pose == "Climb" then
		for i, name in { "LeftHand", "RightHand" } do
			local shoulder = char:FindFirstChild(if i == 1 then "LeftUpperArm" else "RightUpperArm") :: BasePart
			local hit = ray(rig, shoulder.Position, look * 4)
			if hit then
				local reach = 1.8 + 0.7 * math.sin(rig.phase + (if i == 1 then 0 else math.pi))
				hand[name] = hit.Position + hit.Normal * 0.3 + up * reach
			end
		end
	elseif (pose == "Mantle" or pose == "Vault") and (now - rig.poseT) / (if pose == "Vault" then MV.VaultTime else MV.MantleTime) < 0.65 then
		-- hands on the ledge for the plant and pull; let go for the press-over and landing
		local hit = ray(rig, root.Position + look * (if pose == "Vault" then 1.4 else 2.2) + up * 6, Vector3.new(0, -10, 0))
		if hit then
			if pose == "Vault" then
				hand.LeftHand = hit.Position + up * 0.2
			else
				hand.LeftHand = hit.Position - rv * 0.9 + up * 0.2
				hand.RightHand = hit.Position + rv * 0.9 + up * 0.2
			end
		end
	elseif pose == "Run" and owner and owner:GetAttribute("IsIt") then
		local prey, d = nearestThreat(rig, 10) -- IT reaches out just before the tag
		if prey then
			hand.RightHand = prey.Position
			handW = math.clamp((10 - d) / 6, 0, 1) * 0.9
		end
	end
	setIK(rig, "LeftHand", hand.LeftHand, handW, dt)
	setIK(rig, "RightHand", hand.RightHand, handW, dt)

	-- feet planted on uneven ground while standing; pelvis drops to the lower foot
	local dropTarget = 0
	local planted = pose == "Run" and onGround and flatSpeed < 3 and not stunned
	for _, name in { "LeftFoot", "RightFoot" } do
		local foot = char:FindFirstChild(name) :: BasePart
		local pos: Vector3? = nil
		if planted then
			local bottom = foot.Position.Y - foot.Size.Y / 2 + rig.drop
			local hit = ray(rig, Vector3.new(foot.Position.X, bottom + 1.5, foot.Position.Z), Vector3.new(0, -3.5, 0))
			if hit and math.abs(hit.Position.Y - bottom) < 1.3 then
				pos = hit.Position + up * (foot.Size.Y / 2)
				dropTarget = math.max(dropTarget, bottom - hit.Position.Y)
			end
		end
		setIK(rig, name, pos, 1, dt)
	end
	for _ = 1, steps do
		rig.drop, rig.dropV = spring(rig.drop, rig.dropV, math.clamp(dropTarget, 0, 1.3), 6, 1, h)
	end

	local threat = if pose == "Run" or pose == "Rise" or pose == "Fall" then nearestThreat(rig, 50) else nil
	local head = threat and threat.Parent and (threat.Parent :: Model):FindFirstChild("Head") :: BasePart?
	setIK(rig, "Look", if head then head.Position else nil, 0.65, dt)

	-- 7. write the joints: animation -> blended pose -> additive layers
	local idle = if pose == "Run" and onGround then math.clamp(1 - flatSpeed / 6, 0, 1) else 0
	local breathe = math.sin(now * 1.7) * 1.4 * idle
	for name, j in rig.joints do
		local m = j.motor
		-- the animation's value this frame; if the Animator skipped this joint, Transform still holds
		-- our last output, so fall back to the last real animation value instead of stacking on it
		local cur = m.Transform :: CFrame
		if j.out and cur == j.out then cur = j.base else j.base = cur end
		local w = math.clamp(j.w, 0, 1)
		local poseCF = rot(j.ang)
		if name == "Root" then poseCF = CFrame.new(rig.pos) * poseCF end
		local t = if w > 0.001 then cur:Lerp(poseCF, w) else cur
		if name == "Root" then
			-- whole-body layers, applied in the hip frame
			local pre = CFrame.new(0, -rig.drop - 0.8 * squash, 0)
				* rot(rig.slope)
				* rot(Vector3.new(rig.lean - 12 * squash + rig.hitAng.X, 0, rig.bank + rig.hitAng.Z))
			if pose == "Flip" then
				local e = ease(rig.flipP)
				local spin = if rig.flipSide == 2 then V(360 * e)
					elseif math.abs(rig.flipSide) == 1 then V(0, 0, 360 * e * rig.flipSide)
					else V(-360 * e)
				pre *= CFrame.new(0, 1, 0) * rot(spin) * CFrame.new(0, -1, 0) -- spin around the belly
			elseif pose == "Roll" then
				pre *= CFrame.new(0, -1.2 * math.sin(rollP * math.pi), 0)
					* CFrame.new(0, 1, 0) * rot(V(-360 * ease(rollP))) * CFrame.new(0, -1, 0)
			elseif pose == "Cast" and rig.castEl == "Wind" and rig.castP > STRIKE_AT then
				pre *= rot(V(0, 720 * ease((rig.castP - STRIKE_AT) / 0.45), 0)) -- corkscrew launch
			end
			t = pre * t
		elseif name == "Waist" then
			t *= rot(rig.inert + rig.hitAng * 0.5 + V(breathe))
		elseif name == "Neck" then
			t *= rot(rig.inert * -0.6) -- head stays steadier than the torso
		elseif squash > 0 and (name == "LeftKnee" or name == "RightKnee") then
			t *= rot(V(-50 * squash))
		elseif squash > 0 and (name == "LeftHip" or name == "RightHip") then
			t *= rot(V(30 * squash))
		end
		m.Transform = t
		j.out = t
	end

	-- 8. particles and motion trails, tied to the same pose
	rig.dust.Rate = if running and flatSpeed > 26 then flatSpeed * 0.6 else 0
	rig.sparks.Color = ColorSequence.new(color)
	rig.sparks.Rate = if pose == "Slide" then 30 + flatSpeed elseif pose == "WallRun" then 45 else 0
	local trailing = pose == "Dash" or pose == "Vault"
		or (pose == "Cast" and rig.castEl == "Storm" and rig.castP < STRIKE_AT + 0.15)
		or (pose == "Cast" and rig.castEl == "Fire" and rig.castP < 0.6)

	-- element form effects: ribbons and particles from the working hands and feet, a burst and a
	-- flash on the strike frame
	local formOn = pose == "Cast" and rig.castP < 0.75
	local f = FORM_FX[rig.castEl]
	for _, fx in rig.limbFx do
		local on = formOn and fx.on
		fx.trail.Enabled = on
		fx.emit.Rate = if on and f then f.rate else 0
	end
	local strikeAt = if rig.castEl == "Fire" then 0.15 else STRIKE_AT
	if formOn and not rig.struck and rig.castP >= strikeAt then
		rig.struck = true
		for _, fx in rig.limbFx do
			if fx.on then fx.emit:Emit(25) end
		end
		rig.handLight.Brightness = 6
	end
	local glow = if formOn and f and f.light > 0.5 then 1.5 + math.random() * 1.2 else 0 -- flicker for fire and lightning
	rig.handLight.Brightness += (glow - rig.handLight.Brightness) * math.min(1, dt * 10)
	if trailing and now - rig.ghostT > 0.045 then
		rig.ghostT = now
		afterimage(char, color)
	end
end

function AnimationController.init(remotes: Folder)
	ghostFolder.Parent = workspace

	-- tag: the tagger strikes, the victim staggers away from the hit
	local fx = remotes:WaitForChild("Fx") :: RemoteEvent
	fx.OnClientEvent:Connect(function(kind: string, _a: any, _b: any, _c: any, taggerId: any, victimId: any)
		if kind ~= "Tag" then return end
		local tagger, victim = nil, nil
		for _, rig in rigs do
			if rig.owner and rig.owner.UserId == taggerId then tagger = rig end
			if rig.owner and rig.owner.UserId == victimId then victim = rig end
		end
		if tagger then tagger.strikeT = os.clock() end
		if victim then
			local push = if tagger then flat(victim.root.Position - tagger.root.Position) else -victim.root.CFrame.LookVector
			push = if push.Magnitude > 0.01 then push.Unit else -victim.root.CFrame.LookVector
			local localPush = victim.root.CFrame:VectorToObjectSpace(push)
			victim.hitT, victim.hitDur, victim.hitAmp = os.clock(), 0.6, 1
			victim.hitAngV += Vector3.new(localPush.Z, 0, -localPush.X) * 650 -- shoved backwards = bends back
		end
	end)

	-- PreSimulation runs after the Animator, so what we write here is what renders
	RunService.PreSimulation:Connect(function(dt)
		for _, p in Players:GetPlayers() do
			local char = p.Character
			if char and not rigs[char] then
				local rig = buildRig(char)
				if rig then rigs[char] = rig end
			end
		end
		for char, rig in rigs do
			if not char.Parent or not rig.root.Parent then
				destroyRig(rig)
				rigs[char] = nil
				warned[char] = nil
			else
				update(rig, dt)
			end
		end
	end)
	-- write the final pose once more right before rendering, in case anything touched it after us
	RunService.PreRender:Connect(function()
		for _, rig in rigs do
			for _, j in rig.joints do
				if j.out then j.motor.Transform = j.out end
			end
		end
	end)
end

return AnimationController
