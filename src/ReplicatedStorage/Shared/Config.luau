--!strict
-- All tunable numbers for ElemenTag, shared by server and client.
local Config = {}

Config.Round = {
	Intermission = 15,
	Countdown = 3, -- everyone frozen for 3-2-1-GO
	Length = 120,
	FrenzyAt = 30, -- last N seconds: cooldowns halved
	Results = 6,
	TagRange = 6,
	TagImmunity = 3, -- no instant tag-backs
	ItStun = 2, -- new It freezes briefly (also the runners' head start)
	SurviveScorePerSec = 1,
	TagScore = 25,
}

Config.Movement = {
	BaseSpeed = 18,
	RunMax = 32, -- running builds up to this
	RunAccel = 7,
	GroundDecay = 14, -- extra speed bleeds off this fast once grounded
	BhopWindow = 0.18, -- land and jump within this and you keep air speed
	MaxSpeed = 95,
	JumpPower = 55,
	SlideBoost = 12,
	SlideBoostCooldown = 1.2,
	SlideFriction = 9,
	SlopePull = 95, -- downhill slides gain speed
	SlideMin = 12,
	DashSpeed = 70,
	DashTime = 0.16,
	DashCooldown = 0.7,
	WallRunTime = 1.7,
	WallReach = 3.4,
	WallJumpOut = 34,
	WallJumpUp = 55,
	WallJumpLock = 0.2, -- seconds the wall-jump push can't be steered away
	SlowMult = 0.45,
	ItSpeedMult = 1.08, -- slight edge so chases end instead of stalling
	CoyoteTime = 0.12, -- can still jump this long after running off a ledge
	JumpBuffer = 0.15, -- a jump pressed this early before landing still fires
	FlipTime = 0.55,
	HardLanding = -55, -- fall speed that counts as a hard landing
	RollLanding = -70, -- falling faster than this while moving fast = parkour roll
	ClimbTime = 0.55, -- run up a wall you hit head-on
	ClimbSpeed = 32,
	ClimbKickOut = 30, -- jump off a climb: backflip away from the wall
	ClimbKickUp = 48,
	VaultMaxHeight = 3.8, -- obstacles up to this get a speed vault (keeps momentum)
	MantleMaxHeight = 7.5, -- up to this you pull yourself up
	VaultTime = 0.3,
	MantleTime = 0.45,
	KnockbackOut = 45, -- getting tagged shoves you away from the tagger
	KnockbackUp = 22,
}

-- Animation poses the client can report; the server only accepts these.
Config.Poses = {
	Run = true, Slide = true, Dash = true, WallRun = true, Glide = true, Flip = true,
	Climb = true, Vault = true, Mantle = true, Cast = true,
}

export type Element = {
	Color: Color3,
	Icon: string,
	Ability: string,
	Cooldown: number,
	Desc: string,
}

Config.ElementOrder = { "Fire", "Frost", "Wind", "Earth", "Storm" }

Config.Elements = {
	Fire = { Color = Color3.fromRGB(255, 96, 32), Icon = "🔥", Ability = "Inferno Rush", Cooldown = 6,
		Desc = "Rocket forward, leaving flames that slow anyone who touches them." },
	Frost = { Color = Color3.fromRGB(110, 220, 255), Icon = "❄", Ability = "Glacial Nova", Cooldown = 9,
		Desc = "Shatter the air: everyone near you is slowed." },
	Wind = { Color = Color3.fromRGB(150, 255, 170), Icon = "🌪", Ability = "Cyclone Leap", Cooldown = 7,
		Desc = "Launch skyward and glide on the updraft." },
	Earth = { Color = Color3.fromRGB(205, 145, 85), Icon = "⛰", Ability = "Tectonic Pillar", Cooldown = 8,
		Desc = "Erupt a stone pillar under you. It stays: wall-run on it or hide behind it." },
	Storm = { Color = Color3.fromRGB(190, 120, 255), Icon = "⚡", Ability = "Thunder Blink", Cooldown = 6,
		Desc = "Teleport forward in a crack of lightning, jolting anyone where you land." },
} :: { [string]: Element }

Config.ItCooldownMult = 0.5 -- the chaser is overcharged
Config.FrenzyCooldownMult = 0.5

Config.Abilities = {
	FireTrailTime = 0.9,
	FireTrailLife = 4,
	FireSlow = 1.2,
	FrostRadius = 24,
	FrostSlow = 2.2,
	WindLaunch = 95,
	WindGlideTime = 3,
	WindGlideLift = 0.8, -- fraction of gravity cancelled while falling
	EarthLaunch = 120,
	EarthPillarHeight = 26,
	EarthPillarLife = 9,
	StormRange = 42,
	StormJoltRadius = 10,
	StormJolt = 0.8,
	CastTime = 0.45, -- length of the cast animation (the effect itself is instant)
}

function Config.cooldown(name: string, isIt: boolean?, frenzy: boolean?): number
	local cd = Config.Elements[name].Cooldown
	if isIt then cd *= Config.ItCooldownMult end
	if frenzy then cd *= Config.FrenzyCooldownMult end
	return cd
end

return Config
