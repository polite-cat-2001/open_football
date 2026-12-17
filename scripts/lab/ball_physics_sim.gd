extends RefCounted
# Standalone dual-model ball physics & kick simulator for scenes/lab/physics_lab.tscn.
# Compares:
#   - Mode.CURRENT_GPF: faithful 100 Hz reproduction of GameplayFootball-of_port
#     (ball.cpp, humanoid_utils.cpp, humanoid.cpp, setpiecelogic.cpp, gamedefines.hpp).
#   - Mode.REALISTIC: proposed physics with saturating aerodynamic Magnus, air spin
#     decay, realistic grass rolling resistance, swept rigid-body woodwork bounce,
#     and pose/angle-respecting shot/header/pass launch speeds.
#
# Coordinate system (same as GPF C++):
#   X: along pitch (-55..+55 m), attacked goal line at +55 m
#   Y: across pitch (-36..+36 m), goal posts at +-3.7 m
#   Z: height up (0 = turf, ball center rests at 0.11 m, crossbar at 2.5 m)

enum Mode {
	CURRENT_GPF = 0,
	REALISTIC = 1,
}

const DT := 0.01
const MAX_STEPS := 450 # 4.5 seconds
const PITCH_HALF_W := 55.0
const PITCH_HALF_H := 36.0
const GOAL_HALF_W := 3.7
const GOAL_HEIGHT := 2.5
const GOAL_DEPTH := 2.55
const BALL_RADIUS := 0.11
const POST_RADIUS := 0.07
const GRASS_HEIGHT := 0.025
const GRAVITY := 9.81
const NET_BOUNCE := 0.10

# Air factor: rho * A / (2 * m) for FIFA size 5 ball (1.225 * pi * 0.11^2 / (2 * 0.43))
const AERO_FACTOR := 0.0542


static func default_realistic_params() -> Dictionary:
	return {
		"drag_high": 0.015,         # supercritical drag k_D (m^-1) above ~14 m/s
		"drag_low": 0.023,          # subcritical drag k_D (m^-1) below ~10 m/s
		"grass_quad_friction": 0.004,
		"grass_linear_friction": 1.05,
		"bounce": 0.60,
		"linear_bounce": 0.06,
		"magnus_cl_max": 0.30,      # aerodynamic lift saturation C_L max
		"magnus_s0": 0.25,          # spin ratio S = w*R/v half-saturation
		"spin_decay": 0.22,         # fractional angular velocity decay per second in air
		"shot_speed_scale": 1.0,    # global multiplier for quick tuning
		"curl_spin_rad_s": 58.0,    # realistic curled shot spin (~9.2 rev/s)
		"curl_aim_out_rad": 0.09,   # aim offset for finesse shots
		"dribble_adjust": true,     # rescale dribble touch power for lower grass friction
	}


static func get_presets() -> Array[Dictionary]:
	return [
		{
			"id": "diving_header",
			"name": "1. Diving Header (Cross + Tap)",
			"kind": "shot",
			"desc": "Tap shot (charge 0.20) on a 18 m/s flank cross at z=1.05m. Current GPF triggers groundShot=60 m/s (216 km/h) ignoring header maxPower=0.3!",
			"origin": Vector3(44.0, -2.5, 1.05),
			"aim_y": 2.4,
			"charge": 0.20,
			"turn_deg": 25.0,
			"anim_max_power": 0.30,
			"is_header": true,
			"incoming_ball_vel": Vector3(1.5, 18.0, -3.5),
			"player_vel": Vector3(6.5, 0.0, 0.0),
			"shot_type": "normal",
			"curl_input": 0.0,
			"shot_stat": 0.75,
		},
		{
			"id": "turn_180_shot",
			"name": "2. 180 deg Turning Shot",
			"kind": "shot",
			"desc": "Player moving away from goal turns 180 deg and shoots (charge 0.55). Current GPF keeps 70% angle floor + 45 m/s base + 20% bonus.",
			"origin": Vector3(36.0, 4.0, 0.11),
			"aim_y": -2.2,
			"charge": 0.55,
			"turn_deg": 180.0,
			"anim_max_power": 0.70,
			"is_header": false,
			"incoming_ball_vel": Vector3(-3.0, 0.0, 0.0),
			"player_vel": Vector3(-4.0, 0.0, 0.0),
			"shot_type": "normal",
			"curl_input": 0.0,
			"shot_stat": 0.75,
		},
		{
			"id": "low_tap_shot",
			"name": "3. Low Driven Tap Shot (20m)",
			"kind": "shot",
			"desc": "Quick tap shot (charge 0.22) from 20m. Current GPF forces 60 m/s (216 km/h) -- faster than a full-power shot!",
			"origin": Vector3(35.0, 2.0, 0.11),
			"aim_y": -2.6,
			"charge": 0.22,
			"turn_deg": 15.0,
			"anim_max_power": 1.0,
			"is_header": false,
			"incoming_ball_vel": Vector3(4.5, 0.0, 0.0),
			"player_vel": Vector3(5.0, 0.0, 0.0),
			"shot_type": "normal",
			"curl_input": 0.0,
			"shot_stat": 0.78,
		},
		{
			"id": "full_power_shot",
			"name": "4. Full Power Shot (25m)",
			"kind": "shot",
			"desc": "Charged strike (charge 0.78) from 25m into top corner. Push Charge to 0.85 for crossbar or 1.0 to sail over.",
			"origin": Vector3(30.0, -3.0, 0.11),
			"aim_y": 2.8,
			"charge": 0.78,
			"turn_deg": 20.0,
			"anim_max_power": 1.0,
			"is_header": false,
			"incoming_ball_vel": Vector3(6.0, 0.0, 0.0),
			"player_vel": Vector3(6.5, 0.0, 0.0),
			"shot_type": "normal",
			"curl_input": 0.0,
			"shot_stat": 0.85,
		},
		{
			"id": "curl_finesse",
			"name": "5. Finesse Curl Shot (22m)",
			"kind": "shot",
			"desc": "Curled shot (D+C) from left edge of box: launches ~3m OUTSIDE the far post and bends right into the far top corner (девятка), never back toward center.",
			"origin": Vector3(33.0, -10.0, 0.11),
			"aim_y": 3.35,
			"charge": 0.78,
			"turn_deg": 35.0,
			"anim_max_power": 1.0,
			"is_header": false,
			"incoming_ball_vel": Vector3(4.0, 1.5, 0.0),
			"player_vel": Vector3(4.5, 1.5, 0.0),
			"shot_type": "curl",
			"curl_input": 1.0,
			"shot_stat": 0.85,
		},
		{
			"id": "whipped_cross",
			"name": "6. Whipped Corner / Cross (34m)",
			"kind": "cross",
			"desc": "Set-piece whipped cross (curl 1.0). Current GPF uses 220 rad/s (5g boomerang!) + dead-drop bounce vs realistic curving cross.",
			"origin": Vector3(53.5, -34.0, 0.11),
			"target": Vector3(44.0, 3.0, 0.11),
			"charge": 0.65,
			"aim_height": 4.2,
			"turn_deg": 40.0,
			"anim_max_power": 1.0,
			"is_header": false,
			"incoming_ball_vel": Vector3.ZERO,
			"player_vel": Vector3.ZERO,
			"curl_input": 1.0,
			"shot_stat": 0.80,
		},
		{
			"id": "ground_pass",
			"name": "7. Ground Short Pass (22m)",
			"kind": "pass",
			"desc": "22m ground pass along the turf. Shows why GPF needed 30 m/s to overcome 0.04*v^2 grass 'mud' and how rolling Magnus causes micro-hops.",
			"origin": Vector3(22.0, -6.0, 0.11),
			"target": Vector3(44.0, -6.0, 0.11),
			"charge": 0.55,
			"turn_deg": 45.0,
			"anim_max_power": 1.0,
			"is_header": false,
			"incoming_ball_vel": Vector3.ZERO,
			"player_vel": Vector3(3.5, 0.0, 0.0),
			"curl_input": 0.0,
			"shot_stat": 0.80,
		},
		{
			"id": "post_graze",
			"name": "8. Post Grazing Bounce",
			"kind": "post",
			"desc": "Shot skimming the inside of the upper post (y=+3.56m). GPF kicks it sharply sideways (~48 deg) or tunnels at high speed; realistic reflects elastically.",
			"origin": Vector3(35.0, 1.8, 0.11),
			"aim_y": 3.59,
			"charge": 0.50,
			"turn_deg": 10.0,
			"anim_max_power": 1.0,
			"is_header": false,
			"incoming_ball_vel": Vector3(4.0, 0.0, 0.0),
			"player_vel": Vector3(4.5, 0.0, 0.0),
			"shot_type": "normal",
			"curl_input": 0.0,
			"shot_stat": 0.85,
		},
		{
			"id": "dribble_touch",
			"name": "9. Dribble Touch (Sprint 7.5 m/s)",
			"kind": "dribble",
			"desc": "Player sprints at 7.5 m/s and taps ball ahead. Shows how lower grass friction affects ball lead distance (and how rescaling dribble power keeps it tight).",
			"origin": Vector3(18.0, 0.0, 0.11),
			"charge": 0.35,
			"turn_deg": 0.0,
			"anim_max_power": 1.0,
			"is_header": false,
			"incoming_ball_vel": Vector3(7.5, 0.0, 0.0),
			"player_vel": Vector3(7.5, 0.0, 0.0),
			"curl_input": 0.0,
			"shot_stat": 0.80,
		},
		{
			"id": "olympic_corner",
			"name": "10. Olympic Corner (Direct Goal)",
			"kind": "olympic",
			"desc": "In-swinging corner from (54.8, -35.8) aimed ~9.5 deg inside the goal line. Realistic bends ~1.6m into the far corner; GPF boomerangs behind the goal line!",
			"origin": Vector3(54.8, -35.8, 0.11),
			"target": Vector3(48.8, 0.0, 0.11),
			"charge": 0.78,
			"aim_height": 4.2,
			"turn_deg": 0.0,
			"anim_max_power": 1.0,
			"is_header": false,
			"incoming_ball_vel": Vector3.ZERO,
			"player_vel": Vector3.ZERO,
			"curl_input": 1.0,
			"shot_stat": 0.88,
		},
	]


static func _normalized_clamp(val: float, min_v: float, max_v: float) -> float:
	if max_v <= min_v:
		return 0.0
	return clampf((val - min_v) / (max_v - min_v), 0.0, 1.0)


static func _gpf_curve(val: float, amount: float) -> float:
	# Approximate blunted::curve (S-curve blend).
	var s := 0.5 - 0.5 * cos(clampf(val, 0.0, 1.0) * PI)
	return lerpf(val, s, clampf(amount, 0.0, 1.0))


static func _rotate_2d(v: Vector3, angle: float) -> Vector3:
	var c := cos(angle)
	var s := sin(angle)
	return Vector3(v.x * c - v.y * s, v.x * s + v.y * c, v.z)


static func _signed_angle_2d(a: Vector3, b: Vector3) -> float:
	var a2 := Vector2(a.x, a.y)
	var b2 := Vector2(b.x, b.y)
	if a2.length_squared() < 1e-8 or b2.length_squared() < 1e-8:
		return 0.0
	return a2.angle_to(b2)


static func compute_launch(preset: Dictionary, mode: int, params: Dictionary, overrides: Dictionary = {}) -> Dictionary:
	var kind: String = str(preset.get("kind", "shot"))
	var origin: Vector3 = preset.get("origin", Vector3(35.0, 0.0, 0.11))
	var charge: float = float(overrides.get("charge", preset.get("charge", 0.5)))
	var turn_deg: float = float(overrides.get("turn_deg", preset.get("turn_deg", 15.0)))
	var anim_max_power: float = float(preset.get("anim_max_power", 1.0))
	var is_header: bool = bool(preset.get("is_header", false))
	var incoming_vel: Vector3 = preset.get("incoming_ball_vel", Vector3.ZERO)
	var player_vel: Vector3 = preset.get("player_vel", Vector3(5.0, 0.0, 0.0))
	var shot_stat: float = float(preset.get("shot_stat", 0.78))
	var shot_type: String = str(preset.get("shot_type", "normal"))
	var curl_input: float = float(overrides.get("curl_input", preset.get("curl_input", 0.0)))
	var shot_scale: float = float(params.get("shot_speed_scale", 1.0))

	if kind == "dribble":
		return _compute_dribble_launch(origin, player_vel, mode, params)
	if kind == "olympic":
		return _compute_olympic_corner_launch(preset, mode, params, charge, curl_input)
	if kind == "pass" or kind == "cross":
		return _compute_pass_launch(preset, mode, params, charge, turn_deg, curl_input, anim_max_power)

	# Shot or Post-graze
	var aim_y: float = float(preset.get("aim_y", 0.0))
	var to_goal := Vector3(PITCH_HALF_W - origin.x, aim_y - origin.y, 0.0)
	var desired_dir := to_goal.normalized()
	var body_dir := _rotate_2d(desired_dir, deg_to_rad(turn_deg))
	var touch_vel := player_vel.length()

	if mode == Mode.CURRENT_GPF:
		# Exact mirror of humanoid_utils.cpp::GetShotVector
		var ideal_angle := 0.2 * PI
		var ang1 := absf(_signed_angle_2d(body_dir, _rotate_2d(desired_dir, -ideal_angle)))
		var ang2 := absf(_signed_angle_2d(body_dir, _rotate_2d(desired_dir, ideal_angle)))
		var ang := minf(ang1, ang2)
		var dir_factor := _gpf_curve(1.0 - clampf(ang / PI, 0.0, 1.0), 0.8)
		var dir_power := pow(dir_factor, 0.8)
		var vel_power := pow(_normalized_clamp(touch_vel, 0.0, 8.0), 0.3)
		var power_factor := clampf((0.7 + dir_power * 0.3) * (0.7 + vel_power * 0.3), 0.0, 1.0)
		var adapted_desired := 45.0 * (0.7 + pow(clampf(charge, 0.01, 1.0), 0.5) * 0.3)
		var max_cap := (32.0 + shot_stat * 13.0) * (0.2 + anim_max_power * 0.8)
		var power := clampf(power_factor * adapted_desired, 0.0, max_cap)

		# Post-clamp scalar velocity bonus (direction-blind)
		var rel_vel := (player_vel - incoming_vel).length()
		var ball_bonus := _normalized_clamp(rel_vel, 0.0, 10.0)
		power *= (1.0 + ball_bonus * 0.2)

		var ground_shot := (charge < 0.35) and (shot_type != "chip") and (kind != "post")
		var aim_height := 0.25 if ground_shot else (0.8 + (GOAL_HEIGHT + 1.0 - 0.8) * clampf(charge, 0.0, 1.0))
		if kind == "post":
			aim_height = 1.45

		# The infamous groundShot override (60 m/s = 216 km/h)
		if ground_shot:
			power = maxf(power, 60.0)
		if shot_type == "curl":
			power *= 0.85

		var aim := Vector3(PITCH_HALF_W, aim_y, aim_height)
		var shot_vel := _calc_ballistic_shot(origin, aim, desired_dir, power, ground_shot, 12.0)

		# Backspin + bodyTouchAngle curve (bug: still rotates shot even when plannedCurl != 0)
		var omega := Vector3(-desired_dir.y * 20.0, -desired_dir.x * 20.0, 0.0)
		if kind != "post":
			var bta := _signed_angle_2d(body_dir, shot_vel) / PI
			if absf(bta) > 0.5:
				bta = (1.0 - absf(bta)) * signf(bta)
			bta *= 2.0
			var amount := bta * 0.25
			shot_vel = _rotate_2d(shot_vel, amount * (0.4 + 0.6 * _normalized_clamp(shot_vel.length(), 0.0, 70.0)))
			omega.z = amount * -420.0

		if absf(curl_input) > 0.001:
			shot_vel = _rotate_2d(shot_vel, curl_input * 0.10)
			omega.z = -curl_input * 90.0

		if ground_shot:
			shot_vel.z = 0.0

		# Ball::SetRotation bias 0.7 applied on zero-spin prior
		omega *= 0.7
		return {"pos": origin, "vel": shot_vel, "omega": omega}

	# --- REALISTIC MODE ---
	var turn_rad := deg_to_rad(absf(turn_deg))
	# Proper turning penalty: 0..35 deg = 1.0, 90 deg ~= 0.83, 180 deg ~= 0.58
	var turn_excess := maxf(0.0, turn_rad - 0.2 * PI) / (0.8 * PI)
	var dir_penalty := lerpf(1.0, 0.58, pow(clampf(turn_excess, 0.0, 1.0), 1.1))
	var vel_factor := lerpf(0.86, 1.0, _normalized_clamp(touch_vel, 0.0, 7.0))

	# Clean dynamic range: 19 m/s (soft tap) to 33.5 m/s (full strike), scaled by stat.
	# A foot low-driven tap (charge < 0.35, non-header) gets a crisp driven base (~28-30 m/s = 100-108 km/h)
	# BEFORE dir_penalty and pose_cap so headers and 180-deg turns still obey physical limits!
	var is_low_drive := (charge < 0.35) and (shot_type != "chip") and (kind != "post")
	var base_min := 19.0
	var base_max := 28.5 + shot_stat * 6.0 # 33.0..34.5 m/s for top strikers (~120 km/h)
	var raw_power := lerpf(base_min, base_max, pow(clampf(charge, 0.0, 1.0), 0.85)) * shot_scale
	if is_low_drive and not is_header:
		var driven_floor := (28.5 + shot_stat * 3.5) * shot_scale # ~30.5-31.5 m/s (~110 km/h) crisp low drive off the boot
		raw_power = maxf(raw_power, driven_floor)

	# Respect animation posture cap without groundShot override
	var pose_cap := base_max * lerpf(0.35, 1.0, clampf(anim_max_power, 0.0, 1.0))
	if is_header:
		# Real headers: ~15-17 m/s standing, ~17-20 m/s diving (60-72 km/h)
		var header_max := (17.5 + shot_stat * 3.0) * (1.0 if anim_max_power >= 0.28 else 0.86) * shot_scale
		raw_power = lerpf(header_max * 0.78, header_max, clampf(charge, 0.0, 1.0))
		pose_cap = header_max

	var power := minf(raw_power * dir_penalty * vel_factor, pose_cap)

	# Directed momentum transfer from incoming ball (only velocity opposing/redirecting cleanly, capped)
	var incoming_toward := -incoming_vel.dot(desired_dir)
	var transfer_coeff := 0.14 if is_header else 0.18
	if incoming_toward > 0.0:
		power += clampf(incoming_toward * transfer_coeff, 0.0, 2.5 if is_header else 4.0)

	if shot_type == "curl":
		power *= 0.88

	var aim_height: float
	if kind == "post":
		aim_height = 1.45
	elif is_header:
		# Headers aim down toward corners/bottom half on tap, rising with charge
		aim_height = lerpf(0.40, GOAL_HEIGHT + 0.5, clampf(charge, 0.0, 1.0))
	elif is_low_drive:
		aim_height = 0.25
	else:
		aim_height = lerpf(0.75, GOAL_HEIGHT + 0.8, clampf(charge, 0.0, 1.0))

	var aim := Vector3(PITCH_HALF_W, aim_y, aim_height)
	# Drag-compensated horizontal/vertical ballistic launch so aim height stays true at realistic speeds
	var horiz_dist := Vector2(aim.x - origin.x, aim.y - origin.y).length()
	var drag_k := float(params.get("drag_high", 0.015))
	var v_horiz := maxf(power, 6.0)
	var est_t := (exp(minf(drag_k * horiz_dist, 1.5)) - 1.0) / maxf(drag_k * v_horiz, 0.001)
	var vz: float
	if is_low_drive and origin.z <= 0.25 and shot_type != "curl":
		vz = 0.0 # flat driven low shot on the turf (curls purely along the grass if Curl Input != 0!)
	else:
		vz = (aim.z - origin.z) / maxf(est_t, 0.05) + 0.5 * GRAVITY * est_t
		vz = clampf(vz, -6.0 if is_header else -1.5, 11.5)

	var shot_vel := desired_dir * v_horiz + Vector3(0.0, 0.0, vz)
	# Preserve total launch speed cap so vertical lift does not inflate total speed artificially
	if shot_vel.length() > maxf(power * 1.06, 8.0) and kind != "post":
		shot_vel = shot_vel.normalized() * (power * 1.06)

	var omega := Vector3.ZERO
	if absf(curl_input) > 0.001:
		# Physics-matched aim-out: aim OUTSIDE the far post by the exact expected Magnus bend
		# (0.5 * a_M * t^2) so the ball starts visibly wide and whips right back into the far corner
		# instead of curling back toward the center of the goal!
		var spin_mag := float(params.get("curl_spin_rad_s", 58.0))
		var cl_max := float(params.get("magnus_cl_max", 0.30))
		var s0 := float(params.get("magnus_s0", 0.25))
		var spin_decay := float(params.get("spin_decay", 0.22))
		var v_avg := horiz_dist / maxf(est_t, 0.1)
		var w_avg := spin_mag * absf(curl_input) * exp(-0.5 * spin_decay * est_t)
		var sr := (w_avg * BALL_RADIUS) / maxf(v_avg, 1.0)
		var cl := cl_max * (sr / (sr + maxf(s0, 0.01)))
		var a_m := AERO_FACTOR * cl * v_avg * v_avg
		var bend_est := 0.5 * a_m * est_t * est_t
		var aim_out := clampf(atan2(bend_est, maxf(horiz_dist, 1.0)) * 1.05, 0.0, 0.30)
		shot_vel = _rotate_2d(shot_vel, signf(curl_input) * aim_out)
		# Slight extra lift for the longer curved path so curl shots still reach the top corner
		shot_vel.z *= 1.07
		omega.z = -curl_input * spin_mag
	elif not is_header and kind != "post":
		# Subtle natural backspin/topspin (~6-10 rad/s) instead of 20+105 rad/s
		omega = Vector3(-desired_dir.y * 6.0, -desired_dir.x * 6.0, 0.0)

	return {"pos": origin, "vel": shot_vel, "omega": omega}


static func _compute_pass_launch(preset: Dictionary, mode: int, params: Dictionary, charge: float, turn_deg: float, curl_input: float, anim_max_power: float) -> Dictionary:
	var kind: String = str(preset.get("kind", "pass"))
	var origin: Vector3 = preset.get("origin", Vector3(22.0, -6.0, 0.11))
	var target: Vector3 = preset.get("target", Vector3(44.0, -6.0, 0.11))
	var to_target := Vector3(target.x - origin.x, target.y - origin.y, 0.0)
	var dist := maxf(to_target.length(), 1.0)
	var dir2d := to_target.normalized()
	var body_dir := _rotate_2d(dir2d, deg_to_rad(turn_deg))
	var shot_scale: float = float(params.get("shot_speed_scale", 1.0))

	if mode == Mode.CURRENT_GPF:
		if kind == "cross":
			# Set-piece high pass (humanoid.cpp:583, 605-610, 2914)
			var touch_vec := dir2d * 36.0 * (charge + 0.3)
			var max_p := 42.0 * (anim_max_power * 0.7 + 0.3)
			if touch_vec.length() > max_p:
				touch_vec = touch_vec.normalized() * max_p
			var aim_h := float(preset.get("aim_height", 4.2))
			touch_vec.z += sqrt(2.0 * GRAVITY * aim_h)
			var zcurve := -curl_input * 220.0
			var xrot := touch_vec.normalized().y * (minf(touch_vec.length(), 15.0) * -1.3)
			var yrot := touch_vec.normalized().x * (minf(touch_vec.length(), 15.0) * -1.3)
			return {"pos": origin, "vel": touch_vec, "omega": Vector3(xrot, yrot, zcurve) * 0.9}
		else:
			# AI_GetAutoPass short pass (AIfunctions.cpp:1094-1107 + humanoid.cpp:583-622)
			var dir3 := (dir2d + Vector3(0.0, 0.0, 0.11)).normalized()
			var bp := pow(_normalized_clamp(dist, 0.0, 60.0), 1.4) * 1.8
			var touch_vec := dir3 * 36.0 * (bp + 0.3)
			var max_p := 30.0 * (anim_max_power * 0.7 + 0.3)
			if touch_vec.length() > max_p:
				touch_vec = touch_vec.normalized() * max_p
			var bta := _signed_angle_2d(body_dir, touch_vec) / PI
			if absf(bta) > 0.5:
				bta = (1.0 - absf(bta)) * signf(bta)
			bta *= 2.0
			var amount := bta * 0.25
			touch_vec = _rotate_2d(touch_vec, amount * (0.4 + 0.6 * _normalized_clamp(touch_vec.length(), 0.0, 70.0)))
			var zcurve := amount * -340.0
			var xrot := touch_vec.normalized().y * (minf(touch_vec.length(), 15.0) * 3.5)
			var yrot := touch_vec.normalized().x * (minf(touch_vec.length(), 15.0) * 3.5)
			return {"pos": origin, "vel": touch_vec, "omega": Vector3(xrot, yrot, zcurve) * 0.9}

	# --- REALISTIC MODE ---
	if kind == "cross":
		# Charge sweeps air landing distance from near edge of box (~19m) -> near post (~31m)
		# -> penalty spot/far post (~38-42m) -> far line of penalty box (~55m, y ~= +20m) ON THE FLY!
		var ch := clampf(charge, 0.0, 1.0)
		var v0 := lerpf(18.0, 35.5, ch) * shot_scale
		var elev := deg_to_rad(lerpf(24.0, 36.5, ch))
		var v_h := v0 * cos(elev)
		var vz := v0 * sin(elev)
		var touch_vec := dir2d * v_h + Vector3(0.0, 0.0, vz)
		var spin_mag := float(params.get("curl_spin_rad_s", 58.0)) * 1.1
		if absf(curl_input) > 0.001:
			touch_vec = _rotate_2d(touch_vec, curl_input * 0.14)
		var backspin := lerpf(8.0, 16.0, ch)
		return {"pos": origin, "vel": touch_vec, "omega": Vector3(-dir2d.y * backspin, -dir2d.x * backspin, -curl_input * spin_mag)}
	else:
		# Realistic ground pass calibrated to lower turf resistance (~15-18 m/s for 22m pass)
		var a_lin := float(params.get("grass_linear_friction", 1.05))
		var a_eff := a_lin + 0.015 * 220.0
		var v0 := clampf(sqrt(36.0 + 2.0 * a_eff * dist), 10.0, 22.0) * shot_scale
		var touch_vec := dir2d * v0
		var spin_z := -curl_input * float(params.get("curl_spin_rad_s", 58.0))
		return {"pos": origin, "vel": touch_vec, "omega": Vector3(-dir2d.y * v0 / BALL_RADIUS, dir2d.x * v0 / BALL_RADIUS, spin_z)}


static func _compute_olympic_corner_launch(preset: Dictionary, mode: int, params: Dictionary, charge: float, curl_input: float) -> Dictionary:
	var origin: Vector3 = preset.get("origin", Vector3(54.8, -35.8, 0.11))
	var shot_scale: float = float(params.get("shot_speed_scale", 1.0))
	var aim_in_rad := deg_to_rad(9.5)
	var dir2d := Vector3(-sin(aim_in_rad), cos(aim_in_rad), 0.0).normalized()

	if mode == Mode.CURRENT_GPF:
		# Exact GPF set-piece corner pass path (humanoid.cpp:583, 605-610)
		var touch_vec := dir2d * 36.0 * (charge + 0.3)
		if touch_vec.length() > 42.0:
			touch_vec = touch_vec.normalized() * 42.0
		var aim_h := float(preset.get("aim_height", 4.2))
		touch_vec.z += sqrt(2.0 * GRAVITY * aim_h)
		var zcurve := -curl_input * 220.0
		var xrot := touch_vec.normalized().y * (minf(touch_vec.length(), 15.0) * -1.3)
		var yrot := touch_vec.normalized().x * (minf(touch_vec.length(), 15.0) * -1.3)
		return {"pos": origin, "vel": touch_vec, "omega": Vector3(xrot, yrot, zcurve) * 0.9}

	# Realistic in-swinging Olympic corner: 21..29 m/s by charge, 27 deg elevation
	var v0 := lerpf(21.0, 29.0, clampf(charge, 0.0, 1.0)) * shot_scale
	var elev := deg_to_rad(27.0)
	var v_h := v0 * cos(elev)
	var vel := dir2d * v_h + Vector3(0.0, 0.0, v0 * sin(elev))
	var spin_mag := float(params.get("curl_spin_rad_s", 58.0))
	return {"pos": origin, "vel": vel, "omega": Vector3(0.0, 0.0, -curl_input * spin_mag)}


static func _compute_dribble_launch(origin: Vector3, player_vel: Vector3, mode: int, params: Dictionary) -> Dictionary:
	# Mirrors GetBallControlVector for a player sprinting at 7.5 m/s taking one touch (next touch in ~0.75 s).
	var v_p := player_vel.length()
	var dir := player_vel.normalized() if v_p > 0.1 else Vector3(1.0, 0.0, 0.0)
	if mode == Mode.CURRENT_GPF:
		# Original GPF pushes ball at ~12.5 m/s when sprinting at 7.5 m/s so it slows down on 0.04*v^2 grass
		var v_ball := v_p * 1.62
		return {"pos": origin, "vel": dir * v_ball + Vector3(0.0, 0.0, 0.35), "omega": Vector3(0.0, v_ball / BALL_RADIUS * 0.6, 0.0)}
	else:
		var adjust := bool(params.get("dribble_adjust", true))
		# Without adjustment, the old 1.62x touch overshoots ~2.9m ahead on realistic turf!
		# With adjustment (~1.38x), ball stays at ideal ~1.25m ahead of sprinting feet at t=0.75s.
		var factor := 1.38 if adjust else 1.62
		var v_ball := v_p * factor
		return {"pos": origin, "vel": dir * v_ball, "omega": Vector3(0.0, v_ball / BALL_RADIUS, 0.0)}


static func _calc_ballistic_shot(from: Vector3, aim: Vector3, fallback_dir: Vector3, horiz_speed: float, ground: bool, max_lift: float) -> Vector3:
	var aim_h := Vector3(aim.x - from.x, aim.y - from.y, 0.0)
	var dist := maxf(aim_h.length(), 1.0)
	var dir := aim_h.normalized() if aim_h.length() > 1e-4 else fallback_dir
	var speed := maxf(horiz_speed, 0.001)
	if ground:
		return dir * speed
	var flight_t := maxf(dist / speed, 0.001)
	var vz := (aim.z - from.z) / flight_t + 0.5 * GRAVITY * flight_t
	vz = clampf(vz, 0.0, max_lift)
	return dir * speed + Vector3(0.0, 0.0, vz)


static func simulate(preset: Dictionary, mode: int, params: Dictionary, overrides: Dictionary = {}) -> Dictionary:
	var launch := compute_launch(preset, mode, params, overrides)
	var pos: Vector3 = launch["pos"]
	var vel: Vector3 = launch["vel"]
	var omega: Vector3 = launch["omega"] # rad/s around world axes (x, y, z)

	var positions := PackedVector3Array()
	var velocities := PackedVector3Array()
	var speeds := PackedFloat32Array()
	positions.append(pos)
	velocities.append(vel)
	speeds.append(vel.length())

	var launch_speed := vel.length()
	var launch_omega_z := omega.z
	var peak_height := pos.z
	var max_lat_dev := 0.0
	var bounce_count := 0
	var micro_bounce_count := 0
	var hit_post := false
	var hit_net := false
	var crossed_goal_line := false
	var went_out_before_goal := false
	var goal_line_speed := 0.0
	var goal_line_time := 0.0
	var goal_line_pos := Vector3.ZERO
	var outcome := "IN PLAY"
	var first_bounce_speed_drop := 0.0
	var recorded_first_bounce := false

	var start_dir2d := Vector2(vel.x, vel.y).normalized()
	var start_pos2d := Vector2(pos.x, pos.y)

	for step in range(1, MAX_STEPS + 1):
		var prev_pos := pos
		var prev_vel := vel

		if mode == Mode.CURRENT_GPF:
			var step_res := _step_gpf(pos, vel, omega)
			pos = step_res["pos"]
			vel = step_res["vel"]
			omega = step_res["omega"]
			if step_res["bounced"]:
				bounce_count += 1
				if absf(prev_vel.z) < 1.2 and not hit_net and not crossed_goal_line:
					micro_bounce_count += 1
				if not recorded_first_bounce and absf(prev_vel.z) > 2.5:
					recorded_first_bounce = true
					var v_before := Vector2(prev_vel.x, prev_vel.y).length()
					var v_after := Vector2(vel.x, vel.y).length()
					first_bounce_speed_drop = (1.0 - v_after / maxf(v_before, 0.01)) * 100.0
			if step_res["woodwork"]:
				hit_post = true
			if step_res["net"]:
				hit_net = true
		else:
			var step_res := _step_realistic(pos, vel, omega, params)
			pos = step_res["pos"]
			vel = step_res["vel"]
			omega = step_res["omega"]
			if step_res["bounced"]:
				bounce_count += 1
				if absf(prev_vel.z) < 1.2 and not hit_net and not crossed_goal_line:
					micro_bounce_count += 1
				if not recorded_first_bounce and absf(prev_vel.z) > 2.5:
					recorded_first_bounce = true
					var v_before := Vector2(prev_vel.x, prev_vel.y).length()
					var v_after := Vector2(vel.x, vel.y).length()
					first_bounce_speed_drop = (1.0 - v_after / maxf(v_before, 0.01)) * 100.0
			if step_res["woodwork"]:
				hit_post = true
			if step_res["net"]:
				hit_net = true

		positions.append(pos)
		velocities.append(vel)
		speeds.append(vel.length())

		if pos.z > peak_height:
			peak_height = pos.z

		# Lateral deviation perpendicular to initial 2D launch heading (measured in flight / before goal line)
		if start_dir2d.length_squared() > 0.5 and not hit_post and not hit_net and not crossed_goal_line and bounce_count == 0:
			var rel2d := Vector2(pos.x, pos.y) - start_pos2d
			var lat := absf(start_dir2d.cross(rel2d))
			if lat > max_lat_dev:
				max_lat_dev = lat

		# Track if an Olympic corner bends behind the goal line before reaching the near post
		if str(preset.get("kind", "")) == "olympic" and pos.x > PITCH_HALF_W + BALL_RADIUS and pos.y < -GOAL_HALF_W:
			went_out_before_goal = true

		# Goal line crossing check (X = +55m)
		if not crossed_goal_line and prev_pos.x < PITCH_HALF_W and pos.x >= PITCH_HALF_W:
			var frac := (PITCH_HALF_W - prev_pos.x) / maxf(pos.x - prev_pos.x, 1e-5)
			goal_line_pos = prev_pos.lerp(pos, frac)
			goal_line_speed = lerpf(prev_vel.length(), vel.length(), frac)
			goal_line_time = (float(step - 1) + frac) * DT
			crossed_goal_line = true
			if went_out_before_goal:
				outcome = "OUT BEHIND LINE"
			elif absf(goal_line_pos.y) < GOAL_HALF_W - BALL_RADIUS and goal_line_pos.z < GOAL_HEIGHT - BALL_RADIUS:
				outcome = "OLYMPIC GOAL!" if str(preset.get("kind", "")) == "olympic" else "GOAL!"
			elif absf(goal_line_pos.y) < GOAL_HALF_W + 0.5 and goal_line_pos.z >= GOAL_HEIGHT - BALL_RADIUS:
				outcome = "OVER BAR (+%.2fm)" % (goal_line_pos.z - GOAL_HEIGHT)
			else:
				outcome = "WIDE (%.2fm)" % (absf(goal_line_pos.y) - GOAL_HALF_W)

		if hit_post and not crossed_goal_line:
			outcome = "HIT POST/BAR"

		# Stop early if resting
		if vel.length() < 0.05 and pos.z <= BALL_RADIUS + 0.002 and step > 30:
			break

	var total_dist := Vector2(pos.x - launch["pos"].x, pos.y - launch["pos"].y).length()
	if not crossed_goal_line and outcome == "IN PLAY":
		if preset.get("kind", "") == "dribble":
			var p_vel: Vector3 = preset.get("player_vel", Vector3(7.5, 0.0, 0.0))
			var t_idx := mini(75, positions.size() - 1) # t = 0.75 s
			var p_pos := Vector2(launch["pos"].x, launch["pos"].y) + Vector2(p_vel.x, p_vel.y) * 0.75
			var b_pos := Vector2(positions[t_idx].x, positions[t_idx].y)
			var lead := (b_pos - p_pos).length()
			outcome = "LEAD @0.75s: %.2fm" % lead
		elif preset.get("kind", "") == "pass" or preset.get("kind", "") == "cross":
			var tgt: Vector3 = preset.get("target", Vector3(44.0, -6.0, 0.11))
			var best_d := 999.0
			var best_v := 0.0
			var best_t := 0.0
			for i in range(positions.size()):
				var d := Vector2(positions[i].x - tgt.x, positions[i].y - tgt.y).length()
				if d < best_d:
					best_d = d
					best_v = speeds[i]
					best_t = float(i) * DT
			outcome = "PASS: %.1fm miss, %.1fm/s @%.2fs" % [best_d, best_v, best_t]
		else:
			outcome = "ROLL %.1fm" % total_dist

	return {
		"mode": mode,
		"positions": positions,
		"velocities": velocities,
		"speeds": speeds,
		"launch_speed": launch_speed,
		"launch_omega_z": launch_omega_z,
		"peak_height": peak_height,
		"max_lat_dev": max_lat_dev,
		"bounce_count": bounce_count,
		"micro_bounce_count": micro_bounce_count,
		"first_bounce_drop_pct": first_bounce_speed_drop,
		"hit_post": hit_post,
		"hit_net": hit_net,
		"crossed_goal_line": crossed_goal_line,
		"goal_line_speed": goal_line_speed,
		"goal_line_time": goal_line_time,
		"goal_line_pos": goal_line_pos,
		"total_dist": total_dist,
		"outcome": outcome,
	}


static func _step_gpf(pos: Vector3, vel: Vector3, omega: Vector3) -> Dictionary:
	# Exact reproduction of ball.cpp::CalculatePrediction (single 10 ms tick).
	var bounced := false
	var woodwork := false
	var hit_net := false
	var friction_factor := 0.0

	# 1. Gravity
	vel.z += -GRAVITY * DT

	# 2. Air resistance (drag = 0.015)
	var v_len := vel.length()
	if v_len > 1e-6:
		var v_dragged := maxf(0.0, v_len - 0.015 * v_len * v_len * DT)
		vel = vel * (v_dragged / v_len)

	# 3. Grass bias
	var ball_bottom := pos.z - BALL_RADIUS
	var grass_bias := pow(clampf(1.0 - ball_bottom / GRASS_HEIGHT, 0.0, 1.0), 0.7)

	# 4. Bounce
	if pos.z < BALL_RADIUS:
		if vel.z < 0.0:
			friction_factor = _normalized_clamp(-vel.z - 0.5, 0.0, 12.0)
			vel.z = maxf(-vel.z * 0.62 - 0.06, 0.0)
			bounced = true
		pos.z = BALL_RADIUS

	# 5. Ground friction (quadratic 0.04*v^2 + linear 1.6)
	if pos.z < BALL_RADIUS + GRASS_HEIGHT:
		var adapted_friction := 0.04 * grass_bias
		var xy := Vector2(vel.x, vel.y)
		var v_xy := xy.length()
		var new_v := v_xy - adapted_friction * v_xy * v_xy * DT
		new_v = maxf(new_v - 1.6 * grass_bias * DT, 0.0)
		if v_xy > 1e-6:
			xy = xy * (new_v / v_xy)
		else:
			xy = Vector2.ZERO
		vel.x = xy.x
		vel.y = xy.y

	# 6. Woodwork (point check, non-physical reflection from ball.cpp:242-317)
	var post_r := BALL_RADIUS + POST_RADIUS
	if pos.z < GOAL_HEIGHT + post_r:
		var p_abs := Vector2(absf(pos.x), absf(pos.y))
		if (p_abs - Vector2(PITCH_HALF_W, GOAL_HALF_W)).length() < post_r:
			var post_xy := Vector2(PITCH_HALF_W * signf(pos.x), GOAL_HALF_W * signf(pos.y))
			var n2 := (Vector2(pos.x, pos.y) - post_xy)
			n2 = n2.normalized() if n2.length() > 1e-6 else Vector2(-signf(pos.x), 0.0)
			pos.x = post_xy.x + n2.x * post_r
			pos.y = post_xy.y + n2.y * post_r
			var v2 := Vector2(vel.x, vel.y)
			var v2_len := v2.length()
			var refl := ((v2.normalized() if v2_len > 1e-6 else n2) + n2 * 1.1).normalized() * v2_len * 0.8
			vel.x = refl.x
			vel.y = refl.y
			woodwork = true

	var pos_xz := Vector2(absf(pos.x), pos.z)
	if (pos_xz - Vector2(PITCH_HALF_W, GOAL_HEIGHT)).length() < post_r and absf(pos.y) < GOAL_HALF_W + post_r:
		var bar_xz := Vector2(PITCH_HALF_W * signf(pos.x), GOAL_HEIGHT)
		var n_xz := (Vector2(pos.x, pos.z) - bar_xz)
		n_xz = n_xz.normalized() if n_xz.length() > 1e-6 else Vector2(0.0, 1.0)
		pos.x = bar_xz.x + n_xz.x * post_r
		pos.z = bar_xz.y + n_xz.y * post_r
		var v_xz := Vector2(vel.x, vel.z)
		var v_xz_len := v_xz.length()
		var refl_xz := ((v_xz.normalized() if v_xz_len > 1e-6 else n_xz) + n_xz * 1.1).normalized() * v_xz_len * 0.8
		vel.x = refl_xz.x
		vel.z = refl_xz.y
		woodwork = true

	# 7. Swept goal net planes
	var net_res := _apply_goal_net(pos, vel)
	pos = net_res["pos"]
	vel = net_res["vel"]
	hit_net = net_res["hit"]

	# 8. Ground rotation & rotation-induced friction (reproducing missing * DT bug & rotBias)
	if pos.z < BALL_RADIUS + GRASS_HEIGHT:
		# Note: in ball.cpp, rotX uses axis (-1,0,0) so omega.x = -vy/R, omega.y = +vx/R
		var ground_omega := Vector3(-vel.y / BALL_RADIUS, vel.x / BALL_RADIUS, 0.0)
		var diff := ground_omega - omega
		var diff_mag := diff.length()
		# Bug in ball.cpp:425: maxRotationChangePerSecond is NOT multiplied by DT!
		var max_change := PI * grass_bias + (4.0 * PI if friction_factor > 0.0 else 0.0)
		var new_omega := ground_omega if diff_mag <= max_change else omega + diff * (max_change / maxf(diff_mag, 1e-6))

		# Rotation-induced velocity blend using old omega (ball.cpp:444-464)
		var rot_mom_x := omega.y * BALL_RADIUS
		var rot_mom_y := -omega.x * BALL_RADIUS
		var rot_bias := clampf(0.01 * grass_bias + (0.5 * friction_factor if friction_factor > 0.0 else 0.0), 0.0, 1.0)
		vel.x = lerpf(vel.x, rot_mom_x, rot_bias)
		vel.y = lerpf(vel.y, rot_mom_y, rot_bias)
		omega = new_omega

	# 9. GPF Magnus (runs even on ground! linear in omega, sin^2.6 peak at 37 m/s, zero decay)
	var v_now := vel.length()
	if v_now > 1e-5:
		var swerve_x := _normalized_clamp(v_now, 0.0, 70.0)
		var swerve_amount := pow(maxf(0.0, sin(swerve_x * PI * 0.94)), 2.6)
		var adapted := vel.normalized() * swerve_amount * 30.0
		var rot_vec := omega * 0.01 # getAngles (rad/ms) * 10 = 0.01 * rad/s
		var swerve := adapted.cross(-rot_vec)
		vel += swerve * DT

	# 10. Integrate position
	pos += vel * DT

	return {"pos": pos, "vel": vel, "omega": omega, "bounced": bounced, "woodwork": woodwork, "net": hit_net}


static func _step_realistic(pos: Vector3, vel: Vector3, omega: Vector3, params: Dictionary) -> Dictionary:
	var bounced := false
	var woodwork := false
	var hit_net := false

	var drag_hi := float(params.get("drag_high", 0.015))
	var drag_lo := float(params.get("drag_low", 0.023))
	var grass_quad := float(params.get("grass_quad_friction", 0.004))
	var grass_lin := float(params.get("grass_linear_friction", 1.05))
	var bounce_e := float(params.get("bounce", 0.60))
	var lin_bounce := float(params.get("linear_bounce", 0.06))
	var cl_max := float(params.get("magnus_cl_max", 0.30))
	var s0 := float(params.get("magnus_s0", 0.25))
	var spin_decay := float(params.get("spin_decay", 0.22))

	# 1. Gravity
	vel.z += -GRAVITY * DT

	# 2. Realistic Reynolds-regime aerodynamic drag
	var v_len := vel.length()
	if v_len > 1e-6:
		var t_re := _normalized_clamp(v_len, 10.0, 15.0)
		var k_d := lerpf(drag_lo, drag_hi, t_re)
		var v_new := maxf(0.0, v_len - k_d * v_len * v_len * DT)
		vel = vel * (v_new / v_len)

	# 3. Realistic aerodynamic Magnus:
	# - Airborne: full 3D Magnus (sidespin curl + topspin/backspin dip/lift) + air spin decay.
	# - On grass: horizontal lateral Magnus from vertical-axis sidespin (omega.z) ONLY,
	#   so low curled shots/passes still bend smoothly across the turf without rolling topspin
	#   slamming the ball down into the ground and causing micro-hops!
	var airborne := pos.z > BALL_RADIUS + GRASS_HEIGHT
	v_len = vel.length()
	if airborne:
		var w_len := omega.length()
		if v_len > 0.5 and w_len > 0.1:
			var spin_ratio := (w_len * BALL_RADIUS) / v_len
			var cl := cl_max * (spin_ratio / (spin_ratio + maxf(s0, 0.01)))
			var cross_dir := omega.cross(vel)
			var cross_len := cross_dir.length()
			if cross_len > 1e-6:
				var a_magnus := AERO_FACTOR * cl * v_len * v_len
				vel += (cross_dir / cross_len) * a_magnus * DT
		# Viscous spin decay in air
		omega *= maxf(0.0, 1.0 - spin_decay * DT)
	elif v_len > 1.0 and absf(omega.z) > 0.5:
		var wz := omega.z
		var spin_ratio_z := (absf(wz) * BALL_RADIUS) / v_len
		var cl_z := cl_max * (spin_ratio_z / (spin_ratio_z + maxf(s0, 0.01))) * 0.85
		var cross_xy := Vector3(0.0, 0.0, wz).cross(Vector3(vel.x, vel.y, 0.0))
		var cross_xy_len := cross_xy.length()
		if cross_xy_len > 1e-6:
			var a_lat := AERO_FACTOR * cl_z * v_len * v_len
			vel += (cross_xy / cross_xy_len) * a_lat * DT

	# 4. Ground bounce (clean restitution + realistic tangential slip friction)
	var impact_vz := 0.0
	if pos.z < BALL_RADIUS:
		if vel.z < 0.0:
			impact_vz = -vel.z
			vel.z = maxf(impact_vz * bounce_e - lin_bounce, 0.0)
			if impact_vz > 0.25:
				bounced = true
		pos.z = BALL_RADIUS

	# 5. Ground rolling friction & spin coupling (fixed * DT! Skip when launching upward off boot!)
	if pos.z <= BALL_RADIUS + GRASS_HEIGHT and vel.z <= 0.5:
		var grass_bias := clampf(1.0 - (pos.z - BALL_RADIUS) / GRASS_HEIGHT, 0.0, 1.0)
		var xy := Vector2(vel.x, vel.y)
		var v_xy := xy.length()
		var new_v := v_xy - (grass_quad * v_xy * v_xy + grass_lin) * grass_bias * DT
		new_v = maxf(new_v, 0.0)
		if v_xy > 1e-6:
			xy = xy * (new_v / v_xy)
		else:
			xy = Vector2.ZERO
		vel.x = xy.x
		vel.y = xy.y

		# Smooth spin-to-roll convergence on X/Y axes; Z sidespin (pivoting over small turf patch) decays much slower (~1.2 /s)
		var target_omega_x := -vel.y / BALL_RADIUS
		var target_omega_y := vel.x / BALL_RADIUS
		var spin_blend := clampf((6.0 * grass_bias) * DT + (0.28 if impact_vz > 0.5 else 0.0), 0.0, 0.85)
		var z_spin_decay := clampf((1.2 * grass_bias) * DT + (0.12 if impact_vz > 0.5 else 0.0), 0.0, 0.5)
		if impact_vz > 0.5:
			# Gentle tangential spin transfer on bounce (real grass ~10-18% velocity shift, not 45%)
			var slip_x := omega.y * BALL_RADIUS - vel.x
			var slip_y := -omega.x * BALL_RADIUS - vel.y
			var grip := clampf(0.14 * _normalized_clamp(impact_vz, 0.5, 10.0), 0.0, 0.16)
			vel.x += slip_x * grip
			vel.y += slip_y * grip
		omega.x = lerpf(omega.x, target_omega_x, spin_blend)
		omega.y = lerpf(omega.y, target_omega_y, spin_blend)
		omega.z = lerpf(omega.z, 0.0, z_spin_decay)

	# 6. Swept rigid-body woodwork collision (no tunneling + true reflection!)
	var next_pos := pos + vel * DT
	var ww := _collide_woodwork_swept(pos, next_pos, vel)
	if ww["hit"]:
		pos = ww["pos"]
		vel = ww["vel"]
		omega *= 0.65
		woodwork = true
	else:
		pos = next_pos

	# 7. Swept goal net
	var net_res := _apply_goal_net(pos, vel)
	pos = net_res["pos"]
	vel = net_res["vel"]
	hit_net = net_res["hit"]

	return {"pos": pos, "vel": vel, "omega": omega, "bounced": bounced, "woodwork": woodwork, "net": hit_net}


static func _collide_woodwork_swept(p0: Vector3, p1: Vector3, vel: Vector3) -> Dictionary:
	var r := BALL_RADIUS + POST_RADIUS
	var e := 0.78 # realistic aluminum goalpost restitution

	# Two vertical posts at (+55, +-3.7)
	for s: float in [-1.0, 1.0]:
		var c2 := Vector2(PITCH_HALF_W, s * GOAL_HALF_W)
		var a2 := Vector2(p0.x, p0.y)
		var b2 := Vector2(p1.x, p1.y)
		var hit_t := _segment_circle_toi(a2, b2, c2, r)
		if hit_t >= 0.0:
			var hit_p := p0.lerp(p1, hit_t)
			if hit_p.z < GOAL_HEIGHT + r:
				var n2 := (Vector2(hit_p.x, hit_p.y) - c2).normalized()
				var v2 := Vector2(vel.x, vel.y)
				var vn := v2.dot(n2)
				if vn < 0.0:
					v2 = v2 - (1.0 + e) * vn * n2
					var out_vel := Vector3(v2.x, v2.y, vel.z)
					var out_pos := Vector3(c2.x + n2.x * (r + 0.002), c2.y + n2.y * (r + 0.002), hit_p.z) + out_vel * (DT * (1.0 - hit_t))
					return {"hit": true, "pos": out_pos, "vel": out_vel}

	# Crossbar at (x=+55, z=2.5, |y| <= 3.7 + r)
	var bar_c := Vector2(PITCH_HALF_W, GOAL_HEIGHT)
	var a_xz := Vector2(p0.x, p0.z)
	var b_xz := Vector2(p1.x, p1.z)
	var bar_t := _segment_circle_toi(a_xz, b_xz, bar_c, r)
	if bar_t >= 0.0:
		var hit_p := p0.lerp(p1, bar_t)
		if absf(hit_p.y) < GOAL_HALF_W + r:
			var n_xz := (Vector2(hit_p.x, hit_p.z) - bar_c).normalized()
			var v_xz := Vector2(vel.x, vel.z)
			var vn := v_xz.dot(n_xz)
			if vn < 0.0:
				v_xz = v_xz - (1.0 + e) * vn * n_xz
				var out_vel := Vector3(v_xz.x, vel.y, v_xz.y)
				var out_pos := Vector3(bar_c.x + n_xz.x * (r + 0.002), hit_p.y, bar_c.y + n_xz.y * (r + 0.002)) + out_vel * (DT * (1.0 - bar_t))
				return {"hit": true, "pos": out_pos, "vel": out_vel}

	return {"hit": false}


static func _segment_circle_toi(a: Vector2, b: Vector2, c: Vector2, r: float) -> float:
	var d := b - a
	var f := a - c
	var qa := d.dot(d)
	if qa < 1e-10:
		return 0.0 if f.length_squared() < r * r else -1.0
	var qb := 2.0 * f.dot(d)
	var qc := f.dot(f) - r * r
	var disc := qb * qb - 4.0 * qa * qc
	if disc < 0.0:
		return -1.0
	var sq := sqrt(disc)
	var t1 := (-qb - sq) / (2.0 * qa)
	if t1 >= 0.0 and t1 <= 1.0:
		return t1
	if qc < 0.0:
		return 0.0
	return -1.0


static func _apply_goal_net(pos: Vector3, vel: Vector3) -> Dictionary:
	var hit := false
	var r := BALL_RADIUS
	var back := PITCH_HALF_W + GOAL_DEPTH
	var net_zone_x := pos.x > PITCH_HALF_W - r and pos.x < back + r
	var frame_yz := absf(pos.y) < GOAL_HALF_W + r and pos.z < GOAL_HEIGHT + r

	if frame_yz:
		var x_end := pos.x + vel.x * DT
		if pos.x < back and x_end > back - r:
			pos.x = back - r
			vel.x = -vel.x * NET_BOUNCE
			vel.y *= 0.75
			hit = true
		elif pos.x >= back and x_end < back + r:
			pos.x = back + r
			vel.x = -vel.x * NET_BOUNCE
			hit = true

	if net_zone_x and pos.z < GOAL_HEIGHT + r:
		for s: float in [-1.0, 1.0]:
			var ys := pos.y * s
			var y_end := ys + vel.y * s * DT
			if ys < GOAL_HALF_W and y_end > GOAL_HALF_W - r:
				pos.y = s * (GOAL_HALF_W - r)
				vel.y = -vel.y * NET_BOUNCE
				hit = true
			elif ys >= GOAL_HALF_W and y_end < GOAL_HALF_W + r:
				pos.y = s * (GOAL_HALF_W + r)
				vel.y = -vel.y * NET_BOUNCE
				hit = true

	if net_zone_x and absf(pos.y) < GOAL_HALF_W + r:
		var z_end := pos.z + vel.z * DT
		if pos.z < GOAL_HEIGHT and z_end > GOAL_HEIGHT - r:
			pos.z = GOAL_HEIGHT - r
			vel.z = -vel.z * NET_BOUNCE
			hit = true
		elif pos.z >= GOAL_HEIGHT and z_end < GOAL_HEIGHT + r:
			pos.z = GOAL_HEIGHT + r
			vel.z = -vel.z * NET_BOUNCE
			hit = true

	return {"pos": pos, "vel": vel, "hit": hit}
