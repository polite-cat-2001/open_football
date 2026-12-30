class_name KeeperV2Brain
extends RefCounted
# Unified Situation & Intercept Analyzer for Keeper v2 (Penalties + Open-Play Shots + Crosses).
# Operates in raw GPF coordinates (+X left, -Y forward toward pitch, +Z up; goal line at Y = GOAL_LINE_Y).
# Pure deterministic math (100 Hz) designed for direct 1:1 C++ porting into gpf_core.

const GOAL_LINE_Y := 0.55
const GOAL_HALF_W := 3.66
const GOAL_HEIGHT := 2.44
const BALL_RADIUS := 0.11
const GRAVITY := 9.81
const BALL_AIR_DRAG_LOW := 0.023   # Subcritical quadratic drag below 10 m/s (1/m), exact match to C++ ball.cpp
const BALL_AIR_DRAG_HIGH := 0.015  # Supercritical quadratic drag above 15 m/s (1/m), exact match to C++ ball.cpp
const BALL_GROUND_FRICTION := 2.05 # Linear grass rolling resistance (m/s^2) matching C++ ball.cpp
const BALL_TURF_QUAD_DRAG := 0.028 # Combined air (0.015) + grass (0.013) quadratic drag (1/m) matching C++ ball.cpp
const BALL_BOUNCE_RESTITUTION := 0.62
const BALL_AERO_FACTOR := 0.0542   # Exact FIFA size-5 rho*pi*R^2/(2*m) from gpf_core ball.cpp
const BALL_MAGNUS_CL_MAX := 0.30   # Exact Magnus lift saturation from ball.cpp
const BALL_MAGNUS_S0 := 0.25       # Spin-ratio half-saturation from ball.cpp
const BALL_AIR_SPIN_DECAY := 0.22  # Fractional spin decay in air (1/s) from ball.cpp

# Side-only penalty AI guesses (real keepers pick Left / Right / Center, never blind top-90!)
const PENALTY_GUESS_CENTER := 6
const PENALTY_GUESS_LEFT := 10
const PENALTY_GUESS_RIGHT := 11

enum Archetype {
	NONE = 0,
	STAND_WATCH = 1,
	SET_CATCH_LOW = 2,
	SET_CATCH_MID = 3,
	SET_CATCH_HEAD = 4,
	SET_CATCH_TOP = 5,
	REFLEX_FOOT_BLOCK = 6,
	COLLAPSE_SAVE = 7,
	POWER_DIVE_LOW = 8,
	POWER_DIVE_MID = 9,
	POWER_DIVE_HIGH = 10,
	TIP_OVER = 11,
	CROSS_CLAIM = 12,
	PARRY_CLOSE = 13,
	RUSH_SMOTHER = 14,
}

const ARCHETYPE_NAMES := {
	Archetype.NONE: "Ожидание",
	Archetype.STAND_WATCH: "Стойка (провожает взглядом)",
	Archetype.SET_CATCH_LOW: "Ловля низом (scoop)",
	Archetype.SET_CATCH_MID: "Ловля в корпус",
	Archetype.SET_CATCH_HEAD: "Ловля на уровне головы",
	Archetype.SET_CATCH_TOP: "Прыжок на месте (верх)",
	Archetype.REFLEX_FOOT_BLOCK: "Рефлекс-блок ногой",
	Archetype.COLLAPSE_SAVE: "Компактный завал",
	Archetype.POWER_DIVE_LOW: "Дальний прыжок (низ)",
	Archetype.POWER_DIVE_MID: "Дальний прыжок (средний)",
	Archetype.POWER_DIVE_HIGH: "Дальний прыжок (девятка)",
	Archetype.TIP_OVER: "Перевод через перекладину",
	Archetype.CROSS_CLAIM: "Выход на перехват навеса",
	Archetype.PARRY_CLOSE: "Отбивание перед собой",
	Archetype.RUSH_SMOTHER: "Накрытие 1 на 1 (выход)",
}


# Single source of truth for clean two-hand catch speed threshold (shared by Brain & Contact!).
# Rewards set-stance preparation time: shots from 16-25m (t_avail >= 0.40s) give the keeper time
# to square his body and cushion firm central strikes (~27-30 m/s), while point-blank rockets
# (t_avail <= 0.24s, e.g. 11m penalties) still force two-hand parries.
static func get_max_catch_speed(gk_skill: float, is_low_scoop: bool = false, t_avail: float = 0.45) -> float:
	var s := clampf(gk_skill, 0.15, 1.0)
	var prep_bonus := clampf((t_avail - 0.22) / 0.09, 0.0, 1.0) * (6.0 if is_low_scoop else 7.8)
	return (lerpf(16.0, 22.0, s) if is_low_scoop else lerpf(20.0, 26.5, s)) + prep_bonus


# Advances ball kinematics by dt (100 Hz step) with drag, gravity, 3D Magnus curl+topspin, and turf bounce.
static func step_ball(pos: Vector3, vel: Vector3, dt: float, spin_z: float = 0.0, topspin: float = 0.0) -> Dictionary:
	var p := pos
	var v := vel
	var sz := spin_z
	var ts := topspin
	if p.z > BALL_RADIUS + 0.005 or v.z > 0.05:
		var speed := v.length()
		if speed > 0.01:
			var re_blend := clampf((speed - 10.0) / 5.0, 0.0, 1.0)
			var k_d := lerpf(BALL_AIR_DRAG_LOW, BALL_AIR_DRAG_HIGH, re_blend)
			var next_spd := maxf(0.0, speed - k_d * speed * speed * dt)
			v *= next_spd / speed
		# Real 3D saturating Magnus (lateral sidespin + vertical topspin/backspin dip, matching C++ ball.cpp)
		var omega_perp := sqrt(sz * sz + ts * ts)
		if omega_perp > 0.1 and speed > 1.5:
			var spin_ratio := (omega_perp * BALL_RADIUS) / speed
			var cl := BALL_MAGNUS_CL_MAX * (spin_ratio / (spin_ratio + BALL_MAGNUS_S0))
			var a_mag := BALL_AERO_FACTOR * cl * speed * speed
			if absf(sz) > 0.05:
				var sign_s := 1.0 if sz >= 0.0 else -1.0
				var lat_dir := Vector3(-v.y * sign_s, v.x * sign_s, 0.0)
				if lat_dir.length_squared() > 1e-4:
					v += lat_dir.normalized() * (a_mag * (absf(sz) / omega_perp) * dt)
			if absf(ts) > 0.05:
				# Positive topspin pushes downward (-Z), negative backspin lifts upward (+Z)
				v.z -= (a_mag * (ts / omega_perp)) * dt
			var spin_decay := maxf(0.0, 1.0 - BALL_AIR_SPIN_DECAY * dt)
			sz *= spin_decay
			ts *= spin_decay
		v.z -= GRAVITY * dt
	else:
		p.z = BALL_RADIUS
		v.z = 0.0
		var hspeed := Vector2(v.x, v.y).length()
		# Real C++ ground Magnus curve from ball.cpp:290-304 (horizontal omega_z x v * 0.85, gradual turf z-spin decay)
		if absf(sz) > 0.5 and hspeed > 1.0:
			var spin_ratio_g := (absf(sz) * BALL_RADIUS) / hspeed
			var cl_g := BALL_MAGNUS_CL_MAX * (spin_ratio_g / (spin_ratio_g + BALL_MAGNUS_S0))
			var sign_sg := 1.0 if sz >= 0.0 else -1.0
			var lat_g := Vector3(-v.y * sign_sg, v.x * sign_sg, 0.0)
			if lat_g.length_squared() > 1e-4:
				v += lat_g.normalized() * (BALL_AERO_FACTOR * cl_g * hspeed * hspeed * 0.85 * dt)
		sz *= exp(-1.2 * dt)
		hspeed = Vector2(v.x, v.y).length()
		if hspeed > 0.01:
			var decel := (BALL_TURF_QUAD_DRAG * hspeed * hspeed + BALL_GROUND_FRICTION) * dt
			var next_h := maxf(0.0, hspeed - decel)
			var scale := next_h / hspeed
			v.x *= scale
			v.y *= scale
		else:
			v = Vector3.ZERO
	p += v * dt
	if p.z < BALL_RADIUS:
		p.z = BALL_RADIUS
		if v.z < -0.65:
			v.z = -v.z * BALL_BOUNCE_RESTITUTION
			v.x *= 0.88
			v.y *= 0.88
			sz *= 0.72
			ts *= 0.40
		else:
			v.z = 0.0
			ts = 0.0
	return {"pos": p, "vel": v, "spin_z": sz, "topspin": ts}


# Predicts ball trajectory at 100 Hz for up to max_time_s seconds (including Magnus curl & topspin dip).
static func predict_ball(ball_pos: Vector3, ball_vel: Vector3, max_time_s: float = 2.4, spin_z: float = 0.0, topspin: float = 0.0) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	var p := ball_pos
	var v := ball_vel
	var sz := spin_z
	var ts := topspin
	var dt := 0.01
	var steps := int(roundf(max_time_s / dt))
	out.append({"t": 0.0, "pos": p, "vel": v})
	for i in range(1, steps + 1):
		var st := step_ball(p, v, dt, sz, ts)
		p = st["pos"]
		v = st["vel"]
		sz = float(st["spin_z"])
		ts = float(st["topspin"])
		out.append({"t": float(i) * dt, "pos": p, "vel": v})
		if p.y > GOAL_LINE_Y + 3.0:
			break
	return out


# Computes optimal standing position on the goal-bisector arc for open play (or goal line for penalties).
static func compute_stance_target(ball_pos: Vector3, is_penalty: bool) -> Dictionary:
	if is_penalty:
		return {
			"pos": Vector3(0.0, GOAL_LINE_Y - 0.14, 0.0),
			"yaw": 0.0,
		}
	var goal_center := Vector3(0.0, GOAL_LINE_Y, 0.0)
	var to_ball := Vector2(ball_pos.x - goal_center.x, ball_pos.y - goal_center.y)
	var dist := to_ball.length()
	if dist < 0.2:
		return {"pos": Vector3(0.0, GOAL_LINE_Y - 1.0, 0.0), "yaw": 0.0}
	var dir := to_ball / dist
	# Realistic goalkeeper depth: ~1.0..1.85m on box/edge-of-box shots (12..18m), up to ~2.35m on 25-30m long shots
	# (standing 3.5m off the line unrealistically shrinks the shooting cone and makes edge-of-box curlers unscoreable!)
	var depth := clampf(0.95 + dist * 0.052, 0.95, 2.35)
	if dist < 10.0:
		depth = clampf(dist * 0.19, 0.85, 1.80)
	# Real goalkeepers shade slightly toward the near post on angled attacks (never get beaten near-post),
	# naturally leaving a tempting far-corner window for well-placed curlers!
	var near_post_bias := clampf(ball_pos.x * 0.048, -0.52, 0.52)
	var px := clampf(dir.x * depth + near_post_bias, -GOAL_HALF_W + 0.55, GOAL_HALF_W - 0.55)
	var py := clampf(GOAL_LINE_Y + dir.y * depth, GOAL_LINE_Y - 2.45, GOAL_LINE_Y - 0.45)
	# Facing angle in GPF space (0 = facing -Y pitch, R_z(yaw)*(0,-1,0) = (+sin(yaw), -cos(yaw), 0))
	var look := Vector2(ball_pos.x - px, ball_pos.y - py)
	var yaw := atan2(look.x, -look.y) if look.length_squared() > 0.01 else 0.0
	yaw = clampf(yaw, -1.15, 1.15)
	return {
		"pos": Vector3(px, py, 0.0),
		"yaw": yaw,
		"rushing": false,
	}


# Computes realistic goalkeeper positioning on a direct free kick with a defensive wall:
# the wall protects the near post, so the goalkeeper shifts into the OPEN (far) half of the goal
# (~1.35..1.65m off-centre opposite the wall) to guard the unguarded corner and see around the wall.
static func compute_free_kick_stance_target(ball_pos: Vector3, wall_center: Vector3, wall_count: int) -> Dictionary:
	if wall_count < 2:
		return compute_stance_target(ball_pos, false)
	var dy_w := wall_center.y - ball_pos.y
	var wall_cover_x := wall_center.x
	if absf(dy_w) > 0.5:
		var t_g := (GOAL_LINE_Y - ball_pos.y) / dy_w
		if t_g > 0.0:
			wall_cover_x = ball_pos.x + (wall_center.x - ball_pos.x) * t_g
	var wall_side := -1.0 if wall_cover_x < 0.0 else 1.0
	# Balanced free-kick stance (~0.55..0.72m into the open side): guards the open corner and lets
	# the keeper genuinely reach & save most lofted top-corner curlers over the wall, while a
	# full-power driven shot under the jumping wall into the near corner still beats him!
	var open_shift := clampf(0.55 + float(wall_count - 2) * 0.08, 0.55, 0.72)
	var px := -wall_side * open_shift
	var dist := Vector2(ball_pos.x, GOAL_LINE_Y - ball_pos.y).length()
	var depth := clampf(0.85 + dist * 0.014, 0.85, 1.25)
	var py := GOAL_LINE_Y - depth
	var look := Vector2(ball_pos.x - px, ball_pos.y - py)
	var yaw := clampf(atan2(look.x, -look.y) if look.length_squared() > 0.01 else 0.0, -1.15, 1.15)
	return {
		"pos": Vector3(px, py, 0.0),
		"yaw": yaw,
		"rushing": false,
	}


# Computes 1v1 stance / rush-out target for an attacking dribbler approaching goal.
# When the dribbler enters the 1v1 trigger zone (or force_rush is held), keeper sprints out to cut down the angle!
static func compute_1v1_stance_target(
	keeper_pos: Vector3,
	ball_pos: Vector3,
	attacker_vel: Vector3,
	allow_auto_rush: bool,
	force_rush: bool,
	gk_skill: float,
	rush_trigger_dist: float = 14.5,
	shooter_winding_up: bool = false
) -> Dictionary:
	var to_ball_from_goal := Vector2(ball_pos.x, ball_pos.y - GOAL_LINE_Y)
	var dist_to_goal := to_ball_from_goal.length()
	var d_kb := Vector2(ball_pos.x - keeper_pos.x, ball_pos.y - keeper_pos.y).length()
	# Real-world 1v1 split-step: when the striker visibly winds up a shot outside smother range (>2.6m),
	# the rushing keeper plants his feet into a set stance facing the shooter instead of blindly sprinting!
	if shooter_winding_up and not force_rush and d_kb > 2.6 and d_kb < 14.0:
		var look_w := Vector2(ball_pos.x - keeper_pos.x, ball_pos.y - keeper_pos.y)
		var yaw_w := atan2(look_w.x, -look_w.y) if look_w.length_squared() > 0.04 else 0.0
		return {
			"pos": Vector3(keeper_pos.x, keeper_pos.y, 0.0),
			"yaw": clampf(yaw_w, -2.0, 2.0),
			"rushing": false,
		}
	var approaching_goal := attacker_vel.y > 0.75 or dist_to_goal < (rush_trigger_dist - 1.5)
	var in_corridor := absf(ball_pos.x) < 12.5 and ball_pos.y < GOAL_LINE_Y - 0.8
	var should_rush := force_rush or (allow_auto_rush and dist_to_goal <= rush_trigger_dist and approaching_goal and in_corridor)
	if not should_rush:
		return compute_stance_target(ball_pos, false)

	# Intercept slightly in front of the dribbled ball toward goal to rapidly shrink the shooting cone
	var lead := Vector3(attacker_vel.x * 0.18, attacker_vel.y * 0.18, 0.0)
	var ball_lead := ball_pos + lead
	var goal_to_ball := Vector2(ball_lead.x, ball_lead.y - GOAL_LINE_Y)
	var g_len := goal_to_ball.length()
	var g_dir := (goal_to_ball / g_len) if g_len > 0.1 else Vector2(0.0, -1.0)
	var stop_short := minf(0.55, g_len * 0.35)
	var tx := clampf(ball_lead.x - g_dir.x * stop_short, -14.0, 14.0)
	var ty := clampf(ball_lead.y - g_dir.y * stop_short, GOAL_LINE_Y - 15.8, GOAL_LINE_Y - 0.55)
	var look := Vector2(ball_pos.x - keeper_pos.x, ball_pos.y - keeper_pos.y)
	var yaw := atan2(look.x, -look.y) if look.length_squared() > 0.04 else atan2(ball_pos.x - tx, -(ball_pos.y - ty))
	return {
		"pos": Vector3(tx, ty, 0.0),
		"yaw": clampf(yaw, -2.4, 2.4),
		"rushing": true,
		"max_speed": lerpf(4.85, 5.75, clampf(gk_skill, 0.15, 1.0)),
	}


# Plans a close-range 1v1 smother block dive at a dribbler's feet when the rushing keeper closes within ~1.9m!
static func plan_1v1_smother(
	keeper_pos: Vector3,
	keeper_yaw: float,
	ball_pos: Vector3,
	attacker_vel: Vector3,
	gk_skill: float
) -> Dictionary:
	var pred_ball := Vector3(
		ball_pos.x + attacker_vel.x * 0.16,
		ball_pos.y + attacker_vel.y * 0.16,
		BALL_RADIUS + 0.06
	)
	var d2 := Vector2(pred_ball.x - keeper_pos.x, pred_ball.y - keeper_pos.y)
	var dist := d2.length()
	var dir_2d := (d2 / dist) if dist > 0.05 else Vector2(sin(keeper_yaw), -cos(keeper_yaw))
	var left_dir := Vector2(cos(keeper_yaw), sin(keeper_yaw))
	var lat_proj := d2.dot(left_dir)
	var dive_sign := 1 if lat_proj >= 0.0 else -1
	var clip_id := "collapse_l" if dive_sign > 0 else "collapse_r"
	if dist > 1.35:
		clip_id = "dive_low_l" if dive_sign > 0 else "dive_low_r"
	var lunge_spd := clampf(dist / 0.28, 2.2, lerpf(3.4, 4.3, clampf(gk_skill, 0.15, 1.0)))
	# Angle body slightly broadside toward the dive side so arms & chest sweep across the dribbler's ball!
	var dive_yaw := atan2(dir_2d.x, -dir_2d.y) - float(dive_sign) * 0.42
	return {
		"valid": true,
		"archetype": Archetype.RUSH_SMOTHER,
		"archetype_name": String(ARCHETYPE_NAMES[Archetype.RUSH_SMOTHER]),
		"clip_id": clip_id,
		"dive_sign": dive_sign,
		"want_catch": (attacker_vel.length() < 4.8),
		"force_two_hands": true,
		"is_ballistic": true,
		"intercept_pos": pred_ball,
		"commit_target": pred_ball,
		"t_arrival": 0.26,
		"reaction_s": 0.0,
		"approach_dur": 0.0,
		"approach_target": keeper_pos,
		"t_to_peak": 0.22,
		"pushoff_dur": 0.05,
		"air_time_to_touch": 0.21,
		"launch_vel": Vector3(dir_2d.x * lunge_spd, dir_2d.y * lunge_spd, -0.35),
		"dive_yaw": dive_yaw,
		"pelvis_z0": 0.72,
		"target_pelvis_z": 0.28,
		"ball_speed": attacker_vel.length(),
		"reason": "Накрытие 1v1 в ногах (d=%.2fм)" % dist,
	}


# Plans a save (or StandWatch / CrossClaim) from live ball state & optional penalty dive intent.
# cfg keys:
#   gk_skill (0.2..1.0), is_penalty (bool), penalty_zone (-1 auto, 0..6 forced),
#   use_gpf_high_dive (bool), allow_foot_block (bool), reaction_scale (float)
static func plan_save(
	keeper_pos: Vector3,
	keeper_yaw: float,
	ball_pos: Vector3,
	ball_vel: Vector3,
	cfg: Dictionary
) -> Dictionary:
	var gk_skill := clampf(float(cfg.get("gk_skill", 0.78)), 0.15, 1.0)
	var is_penalty := bool(cfg.get("is_penalty", false))
	var penalty_zone := int(cfg.get("penalty_zone", -1))
	var use_gpf_high := bool(cfg.get("use_gpf_high_dive", false))
	var allow_foot_block := bool(cfg.get("allow_foot_block", true))
	var reaction_scale := clampf(float(cfg.get("reaction_scale", 1.0)), 0.0, 2.0)
	var raw_spin_z := float(cfg.get("ball_spin_z", 0.0))
	var raw_topspin := float(cfg.get("ball_topspin", 0.0))
	var is_free_kick := bool(cfg.get("is_free_kick", false))
	# Human keepers cannot read full Magnus bend right off the boot in open play (~15..42% initially),
	# but on a long direct free kick (~18-30m) they have a full second to read both the curl and
	# topspin dip so they actively dive toward dipping top-corner free kicks instead of watching!
	var in_flight_recheck := bool(cfg.get("in_flight_recheck", false))
	var spin_read_frac := lerpf(0.36, 0.58, gk_skill) if in_flight_recheck else (lerpf(0.34, 0.58, gk_skill) if bool(cfg.get("skip_approach", false)) else lerpf(0.15, 0.42, gk_skill))
	if is_free_kick and not is_penalty:
		spin_read_frac = lerpf(0.72, 0.90, gk_skill) if in_flight_recheck else lerpf(0.58, 0.80, gk_skill)
	var est_spin_z := raw_spin_z * spin_read_frac
	var est_topspin := raw_topspin * (lerpf(0.82, 0.96, gk_skill) if is_free_kick else lerpf(0.65, 0.88, gk_skill))

	var traj := predict_ball(ball_pos, ball_vel, 2.6, est_spin_z, est_topspin)
	if traj.size() < 2:
		return {"valid": false}

	# 1) Check for high arcing cross claim in open play (not on penalties)
	if not is_penalty:
		var claim := _evaluate_cross_claim(keeper_pos, traj, gk_skill)
		if bool(claim.get("valid", false)):
			return claim

	# 2) Find exact crossing of goal line AND optimal intercept point along the shot trajectory
	var cross_g := _find_plane_crossing(traj, GOAL_LINE_Y)
	if not bool(cross_g["valid"]):
		var fallback_k := _find_plane_crossing(traj, keeper_pos.y)
		if not bool(fallback_k["valid"]):
			return {"valid": false}
		cross_g = fallback_k

	var g_pos: Vector3 = cross_g["pos"]
	var v_at_g: Vector3 = cross_g["vel"]
	# Ball heading away from goal? Ignore.
	if v_at_g.y < 0.8:
		return {"valid": false}

	# Check whether ball is on target (within goal frame + small diving margin)
	var on_target := absf(g_pos.x) <= (GOAL_HALF_W + 0.55) and g_pos.z <= (GOAL_HEIGHT + 0.55)

	# Crisp, athletic human reaction:
	# - Mid/long range (14-25m): 135..220ms by skill (realistic reading of flight & curl bend)
	# - Close range (<13m) or telegraphed windup: real goalkeepers read the striker's planting foot & hip
	#   opening and set their stance BEFORE impact, cutting effective reaction down to ~50..95ms!
	var shot_dist := Vector2(ball_pos.x - keeper_pos.x, ball_pos.y - keeper_pos.y).length()
	var long_read_add := clampf((shot_dist - 16.0) * 0.004, 0.0, 0.04) if not is_penalty else 0.0
	var curl_read_add := clampf((absf(raw_spin_z) - 24.0) * 0.0008, 0.0, 0.03) if not is_penalty else 0.0
	var k_vel: Vector3 = cfg.get("keeper_vel", Vector3.ZERO)
	var rush_fwd_spd := maxf(0.0, -k_vel.y)
	var telegraphed := bool(cfg.get("shooter_telegraphed", false))
	var base_react := lerpf(0.22, 0.135, gk_skill)
	if not is_penalty and shot_dist < 13.5:
		var close_u := clampf((13.5 - shot_dist) / 8.5, 0.0, 1.0)
		var close_react := lerpf(0.105, 0.055, gk_skill)
		base_react = lerpf(base_react, close_react, close_u)
	if not is_penalty and telegraphed and shot_dist < 16.5:
		base_react *= 0.80
	var reaction_s := 0.0 if reaction_scale <= 0.001 else clampf((base_react + long_read_add + curl_read_add) * reaction_scale, 0.045, 0.28)
	if in_flight_recheck and reaction_scale > 0.001:
		reaction_s = clampf(lerpf(0.14, 0.09, gk_skill) * reaction_scale, 0.08, 0.16)
	if is_penalty and (penalty_zone >= 0 or penalty_zone == -3):
		reaction_s = 0.0 if reaction_scale <= 0.001 else clampf(lerpf(0.075, 0.025, gk_skill) * reaction_scale, 0.02, 0.10)

	# Free-kick wall sight-line occlusion: when a shot flies UNDER or right through the wall's
	# corridor, the goalkeeper cannot see the strike cleanly until the ball clears the jumping wall!
	var wall_half_w := float(cfg.get("wall_half_width", 0.0))
	if not is_penalty and not in_flight_recheck and wall_half_w > 0.1 and reaction_scale > 0.001:
		var wall_c: Vector3 = cfg.get("wall_center", Vector3.ZERO)
		if wall_c.y > ball_pos.y + 1.5 and wall_c.y < GOAL_LINE_Y - 1.5:
			var cross_w := _find_plane_crossing(traj, wall_c.y)
			if bool(cross_w.get("valid", false)):
				var pw: Vector3 = cross_w["pos"]
				var tw: float = float(cross_w["t"])
				if absf(pw.x - wall_c.x) <= wall_half_w + 0.50:
					if pw.z <= 0.55:
						# Under-wall driven shot: hidden behind the jumping wall until it zips under their boots!
						reaction_s += clampf(tw * 0.85, 0.16, 0.30) * reaction_scale

	# 2b) Dedicated lob / chip-shot handler (open play, high arcing shot aimed at goal):
	#     On a lob over the keeper's head, NEVER trigger horizontal full-stretch top-corner dives
	#     (diving_save_9 / dive_high)! Always backpedal & leap vertically upward with outstretched
	#     hand(s): catch_top_jump / catch_out_jump (catch) or tip_over / gk_miss.anim (tip over bar,
	#     desperate upward reach as the chip sails over his head, or fingertip graze into goal).
	if not is_penalty and on_target:
		var max_arc_z := ball_pos.z
		for pt in traj:
			var pp: Vector3 = pt["pos"]
			if pp.y > GOAL_LINE_Y + 0.10:
				break
			max_arc_z = maxf(max_arc_z, pp.z)
		var v0_horiz := Vector2(ball_vel.x, ball_vel.y).length()
		var was_lob := bool(cfg.get("was_lob_plan", false))
		var is_lob_shot := was_lob or (
			max_arc_z >= 2.42 and v0_horiz <= 20.5 and (v_at_g.z <= -1.2 or max_arc_z >= 2.68)
		)
		if is_lob_shot:
			return _plan_lob_save(keeper_pos, keeper_yaw, traj, cross_g, gk_skill, reaction_s, cfg)

	# Choose true geometric intercept point:
	# - On penalties: keeper plane Y = keeper_pos.y
	# - In open play: closest reachable point along the ball trajectory up to the goal line
	#   (so angled flank shots to the far post never collapse to a 0.2m jump-in-place!)
	var cross := cross_g
	if is_penalty:
		var cross_k := _find_plane_crossing(traj, keeper_pos.y)
		if bool(cross_k["valid"]):
			cross = cross_k
	else:
		var best_pt := _find_best_open_play_intercept(traj, keeper_pos, reaction_s, cross_g)
		if bool(best_pt["valid"]):
			cross = best_pt

	# Check early if this is a slow floating Panenka / Chip Penalty so a standing keeper
	# (stayed Center or guessed right) can run out diagonally to claim it in front of the goal line!
	var v0_horiz_pen := Vector2(ball_vel.x, ball_vel.y).length()
	var was_pen_chip := bool(cfg.get("was_penalty_chip", false))
	var is_penalty_chip := is_penalty and on_target and (was_pen_chip or (float(cross["t"]) >= 0.72 and v0_horiz_pen <= 17.5))

	var intercept_pos: Vector3 = cross["pos"]
	var t_arrival: float = float(cross["t"])
	var v_at_cross: Vector3 = cross["vel"]
	var speed_at_cross := v_at_cross.length()
	var k_plane_y := keeper_pos.y

	# Local keeper coordinates: +lat = keeper left (+cos(yaw), +sin(yaw)), +fwd = (+sin(yaw), -cos(yaw))
	var delta_world := intercept_pos - keeper_pos
	var delta_2d := Vector2(delta_world.x, delta_world.y)
	var left_dir_2d := Vector2(cos(keeper_yaw), sin(keeper_yaw))
	var signed_lat_proj := delta_2d.dot(left_dir_2d)
	# Use true 2D horizontal distance to intercept (signed by which side of keeper it passes)
	# so far-post shots behind a rotated keeper ALWAYS get full dive distance!
	var local_lat := (delta_2d.length() * (1.0 if signed_lat_proj >= 0.0 else -1.0)) if not is_penalty else signed_lat_proj
	var local_z := clampf(intercept_pos.z, BALL_RADIUS, 3.1)

	# --- Penalty zone override (human stick, AI guess, or forced-right guess -3) ---
	var commit_target := intercept_pos
	var commit_lat := local_lat
	var commit_z := local_z
	var penalty_guessed_right := false
	var penalty_exact_band := false

	if is_penalty and penalty_zone == -3:
		# Forced right guess (for testing corner reach when keeper guesses exact corner & height!)
		if not on_target:
			return _make_stand_watch_plan(intercept_pos, t_arrival, "Мимо створа — провожает взглядом")
		commit_target = intercept_pos
		commit_lat = local_lat
		commit_z = local_z
		penalty_guessed_right = true
		penalty_exact_band = true
		reaction_s = 0.0
	elif is_penalty and penalty_zone >= 0:
		# Penalty guess zones:
		#   0=LowL, 1=MidL, 2=HighL, 3=LowR, 4=MidR, 5=HighR, 6=Center (PENALTY_GUESS_CENTER)
		#   10=Left (legacy side-only), 11=Right (legacy side-only)
		# Real penalty goalkeepers commit RIGHT AT THE MOMENT OF THE KICK (reaction_s = 0.0 — zero pause!):
		#   - Wrong side -> instant explosive LOW dive to the guessed side (never empty opposite top-90!).
		#   - Right side + matching height (Low vs Low, High vs High) -> instant explosive dive -> SAVE!
		#   - Right side + guessed LOW vs shot HIGH -> instant explosive LOW dive underneath -> GOAL!
		#   - Right side + guessed HIGH vs shot LOW -> instant LOW dive to that side (no pause, never jumps
		#     over a ground shot!), but shorter off-balance low lunge with no IK magnet -> misses -> GOAL!
		if penalty_zone == PENALTY_GUESS_CENTER:
			# Stay Center:
			# - On fast normal corner penalties (|x| > 1.15m): no time to react -> stand & watch cleanly!
			# - On a slow floating Panenka/chip penalty (t >= 0.72s, v_h <= 17.5 m/s): the standing keeper
			#   has >1 second to read the slow lob, scramble along the goal line, and dive/catch it!
			var was_pen_chip_c := bool(cfg.get("was_penalty_chip", false))
			var slow_pen_chip := on_target and (was_pen_chip_c or (t_arrival >= 0.72 and Vector2(ball_vel.x, ball_vel.y).length() <= 17.5))
			if (absf(intercept_pos.x) > 1.15 and not slow_pen_chip) or not on_target:
				return _make_stand_watch_plan(intercept_pos, t_arrival, "Центр — мяч мимо, стоит спокойно")
			commit_target = intercept_pos
			commit_lat = local_lat
			commit_z = local_z
			penalty_guessed_right = true
			penalty_exact_band = (absf(intercept_pos.x) <= 1.15)
			if absf(intercept_pos.x) > 1.15 and not was_pen_chip_c:
				# Realistic human recognition beat (~180..250ms) before scrambling from Center after a corner Panenka!
				reaction_s = 0.0 if reaction_scale <= 0.001 else clampf(lerpf(0.26, 0.18, gk_skill) * reaction_scale, 0.15, 0.30)
			else:
				reaction_s = 0.0
		else:
			var is_side_only := (penalty_zone == PENALTY_GUESS_LEFT or penalty_zone == PENALTY_GUESS_RIGHT)
			var z_side := 1.0 if (penalty_zone == PENALTY_GUESS_LEFT or (not is_side_only and penalty_zone <= 2)) else -1.0
			var z_band := 0 if is_side_only else (penalty_zone % 3) # 0=Low, 1=Mid, 2=High
			# Evaluate side against GOAL CENTER (intercept_pos.x), NOT post-approach local_lat (which shrinks to 0
			# once the keeper shuffles onto a slow Panenka during APPROACH — otherwise replan flips same_side to FALSE!).
			var was_pen_right := bool(cfg.get("was_penalty_guessed_right", false))
			var same_side := was_pen_right or ((intercept_pos.x * z_side > 0.30) and on_target)
			var shot_is_high := (local_z >= 1.18)
			var height_matched := was_pen_right or is_side_only \
				or (z_band == 0 and not shot_is_high) \
				or (z_band == 2 and shot_is_high) \
				or (z_band == 1 and local_z >= 0.55 and local_z <= 1.65)
			# Committed penalty guess: launch RIGHT AT THE KICK (zero reaction pause!)
			reaction_s = 0.0
			if same_side and height_matched:
				# Exact read (side + height): instant explosive dive onto real crossing -> SAVE!
				commit_target = intercept_pos
				commit_lat = local_lat
				commit_z = local_z
				penalty_guessed_right = true
				penalty_exact_band = true
			elif same_side and z_band == 2 and not shot_is_high:
				# Guessed HIGH on right side, striker shot LOW: launches IMMEDIATELY into a low dive
				# on that side (no awkward waiting & no jumping into top-90!), but shorter reach -> GOAL!
				commit_lat = z_side * maxf(1.85, absf(local_lat))
				commit_z = clampf(local_z + 0.16, 0.34, 0.54)
				commit_target = Vector3(keeper_pos.x + commit_lat, k_plane_y, commit_z)
				penalty_guessed_right = false
				penalty_exact_band = false
			elif same_side:
				# Guessed LOW (or Mid out of band) on right side, striker shot HIGH: instant LOW dive underneath -> GOAL!
				var nom_lat_u := z_side * 3.15
				var nom_z_u := 0.34
				commit_target = Vector3(keeper_pos.x + nom_lat_u, k_plane_y, nom_z_u)
				commit_lat = nom_lat_u
				commit_z = nom_z_u
				penalty_guessed_right = false
				penalty_exact_band = false
			else:
				# Wrong side (or off-target): instant explosive LOW dive toward the post — never fly into empty top-90!
				var nom_lat := z_side * 3.15
				var nom_z := 0.32
				commit_target = Vector3(keeper_pos.x + nom_lat, k_plane_y, nom_z)
				commit_lat = nom_lat
				commit_z = nom_z
				penalty_guessed_right = false
				penalty_exact_band = false
	else:
		# Open play (or penalty auto-read): if clearly wide/over, don't dive into empty air!
		if not on_target:
			return _make_stand_watch_plan(intercept_pos, t_arrival, "Мимо створа — провожает взглядом")

	# On a slow floating Panenka/chip penalty when the keeper stayed on his feet (Center or guessed right),
	# actively run out diagonally off the goal line to intercept & claim the ball cleanly IN FRONT of the line
	# (just like coming out for a floated cross!) instead of waiting on the line and diving late!
	var pen_chip_runout := false
	if is_penalty_chip and (penalty_guessed_right or penalty_zone < 0) and not bool(cfg.get("skip_approach", false)):
		var claim_pt := _find_penalty_chip_runout_intercept(keeper_pos, traj, reaction_s, gk_skill)
		if bool(claim_pt.get("valid", false)):
			pen_chip_runout = true
			intercept_pos = claim_pt["pos"]
			t_arrival = float(claim_pt["t"])
			v_at_cross = claim_pt["vel"]
			speed_at_cross = v_at_cross.length()
			commit_target = intercept_pos
			var d_rc := Vector2(intercept_pos.x - keeper_pos.x, intercept_pos.y - keeper_pos.y)
			var lat_rc := d_rc.dot(left_dir_2d)
			commit_lat = lat_rc
			commit_z = clampf(intercept_pos.z, BALL_RADIUS, 3.1)

	var abs_lat := absf(commit_lat)
	var dive_sign := 1 if commit_lat >= 0.0 else -1
	var t_avail := maxf(0.16, t_arrival - reaction_s)

	# --- Classify Save Archetype continuously by (abs_lat, commit_z, t_avail, speed) ---
	var arch := Archetype.POWER_DIVE_MID
	var clip_id := "dive_mid_l" if dive_sign > 0 else "dive_mid_r"
	var want_catch := false
	var force_two_hands := false

	var max_catch_v := get_max_catch_speed(gk_skill, false, t_avail)
	var max_scoop_v := get_max_catch_speed(gk_skill, true, t_avail)

	# Slow rolling/crawling low corner shot: if the keeper has plenty of time to briskly run over
	# on foot and plant cleanly before the ball arrives (speed_at_cross <= 14.5 m/s), jog across
	# and gather it with catch_scoop instead of waiting around and making a theatrical dive!
	var run_scoop_spd := lerpf(4.0, 5.0, gk_skill)
	var t_run_to_scoop := maxf(0.0, abs_lat - 0.45) / run_scoop_spd
	var can_run_and_scoop := (not is_penalty) and (not bool(cfg.get("skip_approach", false))) \
		and commit_z <= 0.45 and speed_at_cross <= 14.8 and abs_lat <= 4.2 \
		and t_avail >= (t_run_to_scoop + 0.36)

	if allow_foot_block and commit_z <= 0.46 and abs_lat >= 0.18 and abs_lat <= 0.72 and t_avail <= 0.28 and speed_at_cross >= 18.0:
		# Fast point-blank low shot strictly within real leg-extension reach (<=0.72m): reflex foot-block!
		# Wider low shots (>0.72m) MUST collapse/dive with hands instead of standing frozen in idle!
		arch = Archetype.REFLEX_FOOT_BLOCK
		clip_id = "idle"
	elif abs_lat <= (0.68 if is_penalty_chip else 0.82) or pen_chip_runout or (abs_lat <= 1.15 and is_penalty_chip and penalty_zone == PENALTY_GUESS_CENTER and not bool(cfg.get("skip_approach", false))) or (not is_penalty_chip and abs_lat <= 1.08 and commit_z > 1.72):
		if commit_z > (2.35 if is_penalty_chip else 2.32) or (not is_penalty_chip and commit_z > 2.20 and speed_at_cross > 16.5):
			arch = Archetype.TIP_OVER
			clip_id = "tip_over"
		elif commit_z > (1.88 if is_penalty_chip else 1.72):
			# On a Panenka run-out / central chip, leap cleanly like a cross-claim ONLY when above standing reach (>1.88m)!
			arch = Archetype.SET_CATCH_TOP
			clip_id = "catch_out_jump" if (pen_chip_runout or (is_penalty_chip and keeper_pos.y < GOAL_LINE_Y - 0.50)) else "catch_top_jump"
			want_catch = (is_penalty_chip or (abs_lat <= 0.82 and speed_at_cross <= max_catch_v * 0.96))
		elif commit_z > (1.30 if is_penalty_chip else 1.25):
			# Head-height: calm standing two-hand catch for central Panenkas & catchable shots!
			if is_penalty_chip or (abs_lat <= 0.66 and speed_at_cross <= max_catch_v * 0.96 and t_avail >= 0.22):
				arch = Archetype.SET_CATCH_HEAD
				clip_id = "catch_head"
				want_catch = true
			else:
				arch = Archetype.PARRY_CLOSE
				if abs_lat <= 0.44:
					clip_id = "idle"
					force_two_hands = true
				else:
					clip_id = "parry_side_l" if dive_sign > 0 else "parry_side_r"
		elif commit_z > (0.62 if is_penalty_chip else 0.58):
			# Midriff/chest height: calm standing two-hand catch for central Panenkas & catchable shots!
			if is_penalty_chip or (abs_lat <= 0.66 and speed_at_cross <= max_catch_v * 0.96 and t_avail >= 0.22):
				arch = Archetype.SET_CATCH_MID
				clip_id = "catch_middle"
				want_catch = true
			elif abs_lat <= 0.72:
				arch = Archetype.PARRY_CLOSE
				clip_id = "idle"
				force_two_hands = true
			else:
				arch = Archetype.COLLAPSE_SAVE
				clip_id = "collapse_l" if dive_sign > 0 else "collapse_r"
		else:
			# Low ground shot: calm scoop catch for soft low Panenkas & rolling balls!
			if is_penalty_chip or (abs_lat <= (0.78 if speed_at_cross <= 14.8 else 0.60) and speed_at_cross <= max_scoop_v * 0.96 and t_avail >= 0.24):
				arch = Archetype.SET_CATCH_LOW
				clip_id = "catch_scoop"
				want_catch = true
			elif allow_foot_block and abs_lat <= 0.68 and commit_z <= 0.46 and (t_avail <= 0.34 or abs_lat >= 0.16):
				arch = Archetype.REFLEX_FOOT_BLOCK
				clip_id = "idle"
			else:
				arch = Archetype.COLLAPSE_SAVE
				clip_id = "collapse_l" if dive_sign > 0 else "collapse_r"
	elif can_run_and_scoop:
		arch = Archetype.SET_CATCH_LOW
		clip_id = "catch_scoop"
		want_catch = true
	elif abs_lat <= 1.68 and commit_z <= 1.38:
		# Close-to-mid collapse save: quick drop onto side meeting the ball with hands (never overshooting with chest!)
		arch = Archetype.COLLAPSE_SAVE
		clip_id = "collapse_l" if dive_sign > 0 else "collapse_r"
		want_catch = is_penalty_chip and speed_at_cross <= 16.5
	elif commit_z <= 0.65:
		arch = Archetype.POWER_DIVE_LOW
		clip_id = "dive_low_l" if dive_sign > 0 else "dive_low_r"
		want_catch = is_penalty_chip and penalty_guessed_right and speed_at_cross <= 16.5
	elif commit_z <= 1.52:
		arch = Archetype.POWER_DIVE_MID
		clip_id = "dive_mid_l" if dive_sign > 0 else "dive_mid_r"
		want_catch = is_penalty_chip and penalty_guessed_right and speed_at_cross <= 16.5
	else:
		arch = Archetype.POWER_DIVE_HIGH
		if use_gpf_high:
			clip_id = "dive_high_gpf_l" if dive_sign > 0 else "dive_high_gpf_r"
		else:
			clip_id = "dive_high_mixamo_l" if dive_sign > 0 else "dive_high_mixamo_r"
		want_catch = is_penalty_chip and penalty_guessed_right and speed_at_cross <= 15.5

	# --- Compute physical ballistic dive trajectory (coupled 3D leg-push impulse + total flight range cap) ---
	var penalty_same_side_high_miss := is_penalty and (penalty_zone == 2 or penalty_zone == 5) and (not penalty_guessed_right) and (local_lat * (1.0 if penalty_zone == 2 else -1.0) > 0.30) and on_target and (local_z < 1.18)
	var max_impulse := lerpf(4.35, 5.15, gk_skill) # Realistic human 3D push-off impulse sqrt(vx^2 + vz^2)
	if is_penalty and penalty_guessed_right:
		# Pre-loaded penalty split-step into the guessed corner grants explosive horizontal drive
		# (especially compensating for vertical lift on high dives while keeping peak_v realistic <=5.4 m/s!)
		if arch == Archetype.POWER_DIVE_HIGH:
			max_impulse += 0.72 if penalty_exact_band else 0.54
		else:
			max_impulse += 0.46 if penalty_exact_band else 0.28
	elif is_penalty and penalty_zone >= 0 and not penalty_same_side_high_miss:
		# Wrong-side / dive-under pre-loaded penalty commit still explodes crisply into the bottom corner!
		max_impulse += 0.26
	var arm_reach_lat := 1.05
	match arch:
		Archetype.POWER_DIVE_HIGH:
			arm_reach_lat = 0.86
		Archetype.POWER_DIVE_MID:
			arm_reach_lat = 1.00
		Archetype.POWER_DIVE_LOW:
			arm_reach_lat = 1.08
		Archetype.COLLAPSE_SAVE:
			arm_reach_lat = 0.94
		Archetype.REFLEX_FOOT_BLOCK:
			arm_reach_lat = 0.72
		Archetype.SET_CATCH_LOW, Archetype.SET_CATCH_MID, Archetype.SET_CATCH_HEAD, Archetype.SET_CATCH_TOP, Archetype.TIP_OVER:
			arm_reach_lat = 0.28
		Archetype.PARRY_CLOSE:
			arm_reach_lat = 0.22

	var desired_root_lat := maxf(0.0, abs_lat - arm_reach_lat) * float(dive_sign)
	if arch in [Archetype.POWER_DIVE_LOW, Archetype.POWER_DIVE_MID, Archetype.POWER_DIVE_HIGH]:
		# Aim outstretched palms — NOT the chest/stomach — onto the ball crossing!
		desired_root_lat = maxf(0.45, abs_lat - arm_reach_lat) * float(dive_sign)
	elif arch == Archetype.COLLAPSE_SAVE:
		desired_root_lat = clampf(maxf(0.22, abs_lat - arm_reach_lat * 0.92) * float(dive_sign), -0.92, 0.92)
	elif arch == Archetype.REFLEX_FOOT_BLOCK:
		desired_root_lat = clampf(desired_root_lat, -0.45, 0.45)

	# World horizontal vector for the dive root displacement:
	# - On penalties: strictly along keeper's lateral goal-line plane
	# - In open play: directly toward the real intercept point (so far-post dives fly diagonally toward the far corner!)
	var lat_world_dir := Vector3(cos(keeper_yaw), sin(keeper_yaw), 0.0).normalized()
	var dive_yaw := keeper_yaw
	if not is_penalty and delta_2d.length() > 0.25:
		var to_int := Vector3(delta_2d.x, delta_2d.y, 0.0).normalized()
		lat_world_dir = to_int * float(dive_sign)
		# Gently align dive facing so keeper extends sideways toward the far post instead of backwards
		var ideal_yaw := atan2(to_int.y, to_int.x) if dive_sign > 0 else atan2(-to_int.y, -to_int.x)
		var dyaw := wrapf(ideal_yaw - keeper_yaw, -PI, PI)
		dive_yaw = clampf(keeper_yaw + clampf(dyaw, -0.70, 0.70), -1.25, 1.25)
	var pushoff_dur := 0.050 if t_avail < 0.26 else (0.072 if t_avail < 0.36 else 0.100)
	if is_penalty and (penalty_guessed_right or penalty_zone >= 0):
		pushoff_dur = 0.036
	if arch == Archetype.REFLEX_FOOT_BLOCK:
		pushoff_dur = 0.03
	var air_time_to_touch := clampf(t_avail - pushoff_dur, 0.16, 0.56)

	# Vertical parabolic launch velocity vz FIRST, so higher dives naturally trade horizontal velocity!
	# Low dives drop the center of mass aggressively during push-off (collapse-and-drive, NOT jumping UP over a ground shot!).
	# Snappier asymmetric dive gravity (higher g_up / g_down on power dives) eliminates floaty moon-gravity hang time!
	var pelvis_z0 := 0.74 if (arch == Archetype.POWER_DIVE_LOW or arch == Archetype.COLLAPSE_SAVE) else 0.84
	var target_pelvis_z := 0.42
	var dive_g_up := GRAVITY
	var dive_g_down := 11.2
	match arch:
		Archetype.POWER_DIVE_LOW:
			target_pelvis_z = clampf(commit_z + 0.12, 0.28, 0.48)
			dive_g_up = GRAVITY
			dive_g_down = 12.2
		Archetype.COLLAPSE_SAVE:
			target_pelvis_z = clampf(commit_z + 0.08, 0.28, 0.52)
			dive_g_up = GRAVITY
			dive_g_down = 12.2
		Archetype.POWER_DIVE_MID:
			target_pelvis_z = clampf(commit_z - 0.32, 0.48, 0.90)
			dive_g_up = 10.4
			dive_g_down = 14.2
		Archetype.POWER_DIVE_HIGH:
			# Athletic top-corner apex (~1.34..1.42m) with crisp post-touch landing gravity (no floaty hang!)
			target_pelvis_z = clampf(commit_z - 0.58, 1.08, 1.42)
			dive_g_up = 10.2
			dive_g_down = 15.8
		Archetype.SET_CATCH_TOP, Archetype.TIP_OVER:
			target_pelvis_z = clampf(commit_z - 0.92, 1.00, 1.38)
			dive_g_up = GRAVITY
			dive_g_down = 11.2
		_:
			target_pelvis_z = pelvis_z0

	var launch_vz := 0.0
	var is_ballistic := arch in [
		Archetype.COLLAPSE_SAVE,
		Archetype.POWER_DIVE_LOW,
		Archetype.POWER_DIVE_MID,
		Archetype.POWER_DIVE_HIGH,
		Archetype.SET_CATCH_TOP,
		Archetype.TIP_OVER,
	]
	# Ideal flight duration until peak jump amplitude (apex for upward dives/jumps, full extension for low dives).
	var t_to_peak := 0.24
	if is_ballistic:
		if arch in [Archetype.POWER_DIVE_HIGH, Archetype.SET_CATCH_TOP, Archetype.TIP_OVER]:
			# Exact ballistic apex at target_pelvis_z: vz = sqrt(2*g_up*h), t_apex = vz / g_up!
			var h_up := maxf(0.22, target_pelvis_z - pelvis_z0)
			var vz_apex := sqrt(2.0 * dive_g_up * h_up)
			if arch == Archetype.POWER_DIVE_HIGH:
				launch_vz = clampf(vz_apex, 2.50, 3.60)
			else:
				launch_vz = clampf(vz_apex, 2.25, 3.65)
			t_to_peak = launch_vz / dive_g_up
		elif arch == Archetype.POWER_DIVE_MID:
			var h_mid := maxf(0.12, target_pelvis_z - pelvis_z0)
			launch_vz = clampf(sqrt(2.0 * dive_g_up * h_mid), 1.55, 2.35)
			t_to_peak = launch_vz / dive_g_up
		else:
			# POWER_DIVE_LOW / COLLAPSE_SAVE: full extension along grass takes ~0.22..0.25s
			t_to_peak = 0.25 if arch == Archetype.POWER_DIVE_LOW else 0.22
			var t_par := clampf(minf(air_time_to_touch, t_to_peak), 0.16, t_to_peak)
			launch_vz = (target_pelvis_z - pelvis_z0 + 0.5 * dive_g_down * t_par * t_par) / t_par
			# Allow negative vz (driving DOWN toward turf) so keeper never hops OVER a low corner shot!
			launch_vz = clampf(launch_vz, -0.85, 0.45)
	else:
		if arch == Archetype.SET_CATCH_LOW:
			t_to_peak = 0.42 if is_penalty_chip else 0.34
		elif arch == Archetype.SET_CATCH_HEAD:
			t_to_peak = 0.32 if is_penalty_chip else 0.22
		elif arch == Archetype.SET_CATCH_MID:
			t_to_peak = 0.26 if is_penalty_chip else 0.18
		else:
			t_to_peak = 0.18

	# Timing takeoff to peak amplitude:
	# If the ball arrives later than (reaction_s + pushoff_dur + t_to_peak), DO NOT jump early and fall
	# before the ball gets there! Use the surplus time (approach_dur) to run/step toward the intercept on foot,
	# then launch right on cue so peak jump amplitude coincides with ball arrival!
	# On a slow Panenka / Chip Penalty when the keeper GUESSED RIGHT (or stayed Center), ALSO time
	# takeoff to the late chip arrival (while wrong guesses still dive immediately at t=0!).
	var allow_approach := ((not is_penalty) or (is_penalty_chip and (penalty_guessed_right or penalty_zone < 0))) \
		and (not bool(cfg.get("skip_approach", false)))
	var approach_dur := 0.0
	if allow_approach:
		var surplus := (t_arrival - reaction_s) - (pushoff_dur + t_to_peak)
		if surplus > 0.045:
			approach_dur = surplus

	# Effective air time from liftoff to ball impact (clamped to t_to_peak when approach timed the jump!)
	var air_time_eff := t_to_peak if approach_dur > 0.01 else clampf(t_avail - pushoff_dur, 0.16, 0.52)

	# Couple horizontal launch speed to (1) leg push-off energy circle sqrt(vx^2+vz^2) <= max_impulse
	# AND (2) full parabola flight distance cap so high dives never fly 4.5m past the post!
	var max_horiz_from_impulse := sqrt(maxf(1.5, max_impulse * max_impulse - launch_vz * launch_vz))
	var max_lat_v := max_horiz_from_impulse
	if is_ballistic:
		var land_z := 0.78 if (arch == Archetype.SET_CATCH_TOP or arch == Archetype.TIP_OVER) else 0.22
		var t_up := maxf(0.0, launch_vz) / dive_g_up
		var z_peak := pelvis_z0 + 0.5 * maxf(0.0, launch_vz) * t_up
		var t_flight_raw := 0.25
		if launch_vz >= 0.0:
			var t_down := sqrt(maxf(0.02, 2.0 * maxf(0.0, z_peak - land_z) / dive_g_down))
			var down_factor := 0.78 if arch == Archetype.POWER_DIVE_HIGH else 1.0
			t_flight_raw = maxf(0.22, t_up + t_down * down_factor)
		else:
			var disc_neg := maxf(0.0, launch_vz * launch_vz + 2.0 * dive_g_down * maxf(0.0, pelvis_z0 - land_z))
			t_flight_raw = maxf(0.20, (launch_vz + sqrt(disc_neg)) / dive_g_down)
		var t_flight_eff := t_flight_raw
		var max_air_dist := 2.45
		match arch:
			Archetype.POWER_DIVE_HIGH:
				max_air_dist = lerpf(1.95, 2.38, gk_skill)
				if is_penalty and penalty_guessed_right:
					max_air_dist = lerpf(2.35, 2.86, gk_skill) * (1.0 if penalty_exact_band else 0.96)
			Archetype.POWER_DIVE_MID:
				max_air_dist = lerpf(1.75, 2.18, gk_skill)
				if is_penalty and penalty_guessed_right:
					max_air_dist = lerpf(2.22, 2.75, gk_skill) * (1.0 if penalty_exact_band else 0.94)
			Archetype.POWER_DIVE_LOW:
				if is_penalty and penalty_guessed_right:
					# Pre-loaded guessed-right low penalty dive reaches all the way into the bottom corner
					# (~3.30-3.45m with outstretched arm!), instead of open-play's curler-balanced low cap!
					max_air_dist = lerpf(2.05, 2.58, gk_skill) * (1.0 if penalty_exact_band else 0.93)
					max_lat_v = minf(max_lat_v, lerpf(4.65, 5.25, gk_skill) * (1.0 if penalty_exact_band else 0.93))
				elif penalty_same_side_high_miss:
					# Guessed HIGH on right side while striker shot LOW: launches IMMEDIATELY at the kick
					# into a low dive (zero awkward pause!), but shorter off-balance lunge so corner shots pass!
					max_air_dist = lerpf(0.76, 0.96, gk_skill)
					max_lat_v = minf(max_lat_v, lerpf(1.75, 2.15, gk_skill))
				elif is_penalty and penalty_zone >= 0:
					# Wrong-side / dive-under penalty dive still commits sharply & dynamically into the bottom corner!
					max_air_dist = lerpf(1.85, 2.30, gk_skill)
					max_lat_v = minf(max_lat_v, lerpf(4.30, 4.95, gk_skill))
				else:
					max_air_dist = lerpf(1.30, 1.66, gk_skill)
					max_lat_v = minf(max_lat_v, lerpf(3.00, 3.50, gk_skill))
			Archetype.COLLAPSE_SAVE:
				max_air_dist = 1.25
			Archetype.SET_CATCH_TOP, Archetype.TIP_OVER:
				max_air_dist = 0.86
		# Forward sprint momentum during a 1v1 rush-out trades off sideways dive explosion mildly
		if rush_fwd_spd > 1.8 and not is_penalty:
			var rush_scale := 1.0 - clampf((rush_fwd_spd - 1.8) * 0.06, 0.0, 0.16)
			max_air_dist *= rush_scale
			max_lat_v *= rush_scale
		max_lat_v = minf(max_lat_v, max_air_dist / t_flight_eff)

	# Account for root displacement already covered during explosive ease-out PUSH_OFF (~0.74 * push_scale * lv * pushoff_dur)
	# so outstretched hands arrive RIGHT on the ball instead of overshooting and letting the chest take the hit!
	var push_scale_est := 0.70 if arch >= Archetype.POWER_DIVE_LOW else 0.36
	var eff_travel_t := air_time_eff + (0.74 * push_scale_est * pushoff_dur if is_ballistic else 0.0)
	var req_lat_v := desired_root_lat / maxf(0.16, eff_travel_t)
	# On guessed-right corner penalties, commit with full athletic horizontal drive (never sluggish on wide corners!)
	if is_penalty and penalty_guessed_right and arch in [Archetype.POWER_DIVE_HIGH, Archetype.POWER_DIVE_MID, Archetype.POWER_DIVE_LOW] and abs_lat >= 2.15:
		var min_pen_v := lerpf(4.05, 4.55, clampf((abs_lat - 2.15) / 1.15, 0.0, 1.0))
		if absf(req_lat_v) < min_pen_v:
			req_lat_v = min_pen_v * float(dive_sign)
	var clamped_lat_v := clampf(req_lat_v, -max_lat_v, max_lat_v)
	var launch_vel_xy := lat_world_dir * clamped_lat_v

	# Approach target: step toward intercept_pos (clamped in front of goal line) while waiting for ideal jump cue
	var approach_target := Vector3(
		clampf(intercept_pos.x, -GOAL_HALF_W + 0.35, GOAL_HALF_W - 0.35),
		clampf(intercept_pos.y, GOAL_LINE_Y - 14.5, GOAL_LINE_Y - 0.14),
		0.0
	)
	if is_penalty and is_penalty_chip:
		if pen_chip_runout:
			# Run straight out diagonally to meet and claim the floating Panenka IN FRONT of the goal line!
			approach_target = Vector3(
				clampf(intercept_pos.x, -GOAL_HALF_W + 0.35, GOAL_HALF_W - 0.35),
				clampf(intercept_pos.y, GOAL_LINE_Y - 3.2, GOAL_LINE_Y - 0.25),
				0.0
			)
		else:
			# Far-post chip out of run-out reach: still drive briskly diagonally toward the ball before diving!
			approach_target = Vector3(
				clampf(intercept_pos.x * 0.72, -GOAL_HALF_W + 0.45, GOAL_HALF_W - 0.45),
				clampf(GOAL_LINE_Y - 0.65, GOAL_LINE_Y - 1.2, GOAL_LINE_Y - 0.20),
				0.0
			)

	return {
		"valid": true,
		"archetype": arch,
		"archetype_name": String(ARCHETYPE_NAMES.get(arch, "?")),
		"clip_id": clip_id,
		"dive_sign": dive_sign,
		"want_catch": want_catch,
		"force_two_hands": force_two_hands,
		"is_ballistic": is_ballistic,
		"intercept_pos": intercept_pos,
		"commit_target": commit_target,
		"t_arrival": t_arrival,
		"reaction_s": reaction_s,
		"approach_dur": approach_dur,
		"approach_target": approach_target,
		"t_to_peak": t_to_peak,
		"pushoff_dur": pushoff_dur,
		"air_time_to_touch": air_time_eff,
		"launch_vel": Vector3(launch_vel_xy.x, launch_vel_xy.y, launch_vz),
		"dive_yaw": dive_yaw,
		"pelvis_z0": pelvis_z0,
		"target_pelvis_z": target_pelvis_z,
		"dive_g_up": dive_g_up,
		"dive_g_down": dive_g_down,
		"is_penalty": is_penalty,
		"is_penalty_chip": is_penalty_chip,
		"penalty_zone": penalty_zone,
		"ball_speed": speed_at_cross,
		"penalty_guessed_right": penalty_guessed_right,
		"penalty_exact_band": penalty_exact_band,
		"cfg": cfg.duplicate(),
		"reason": "%s | lat=%+.2fм z=%.2fм t=%.2fс" % [String(ARCHETYPE_NAMES.get(arch, "?")), commit_lat, commit_z, t_arrival],
	}


static func _plan_lob_save(
	keeper_pos: Vector3,
	keeper_yaw: float,
	traj: Array[Dictionary],
	cross_g: Dictionary,
	gk_skill: float,
	reaction_s: float,
	cfg: Dictionary
) -> Dictionary:
	# Dedicated vertical-reach & backpedal lob solver:
	# Keeps the keeper upright and reaching UPWARD (catch_top_jump / catch_out_jump / tip_over=gk_miss.anim)
	# instead of throwing a horizontal full-stretch top-corner dive!
	var skip_app := bool(cfg.get("skip_approach", false))
	var back_spd := lerpf(2.45, 3.05, gk_skill)
	var side_spd := lerpf(3.35, 3.95, gk_skill)
	var max_reach_z := lerpf(2.58, 2.74, gk_skill)
	var push_dur := 0.09
	var nom_jump_t := 0.32

	var best_pt := {}
	var best_score := 9999.0
	var best_rem_d := 99.0
	var fallback_pt := cross_g
	var fallback_score := 9999.0

	for pt in traj:
		var t: float = float(pt["t"])
		var p: Vector3 = pt["pos"]
		var v: Vector3 = pt["vel"]
		if p.y > GOAL_LINE_Y + 0.04:
			break
		if t < reaction_s + 0.14:
			continue
		var d_vec := Vector2(p.x - keeper_pos.x, p.y - keeper_pos.y)
		var d_xy := d_vec.length()
		var going_back := (p.y > keeper_pos.y + 0.25)
		var move_spd := back_spd if going_back else side_spd
		var t_run := 0.0 if skip_app else maxf(0.0, (t - reaction_s) - (push_dur + nom_jump_t))
		var rem_d := maxf(0.0, d_xy - t_run * move_spd)

		# Track best desperate upward-reach point even if ball sails over his head ("за шиворот")
		var fb_sc := rem_d * 1.4 + absf(p.z - 2.45) * 1.6 + (0.6 if v.z > 0.5 else 0.0)
		if fb_sc < fallback_score and p.z <= 3.65:
			fallback_score = fb_sc
			fallback_pt = {"valid": true, "t": t, "pos": p, "vel": v}

		# Reachable vertical-leap intercept candidate (prefer descending phase near comfortable reach!)
		if p.z > max_reach_z or p.z < 0.25:
			continue
		if v.z > 2.2:
			continue # Still climbing steeply right off the striker's boot
		var z_pref := absf(p.z - 2.05) * 0.55 + maxf(0.0, p.z - 2.38) * 2.2
		var sc := rem_d * 1.6 + z_pref
		if sc < best_score:
			best_score = sc
			best_rem_d = rem_d
			best_pt = {"valid": true, "t": t, "pos": p, "vel": v}

	var chosen := best_pt if (not best_pt.is_empty() and best_rem_d <= 1.35) else fallback_pt
	var ip: Vector3 = chosen["pos"]
	var t_arr: float = float(chosen["t"])
	var v_arr: Vector3 = chosen["vel"]
	var speed_arr := v_arr.length()
	var d2 := Vector2(ip.x - keeper_pos.x, ip.y - keeper_pos.y)
	var d_xy_chosen := d2.length()
	var left_dir := Vector2(cos(keeper_yaw), sin(keeper_yaw))
	var lat_proj := d2.dot(left_dir)
	var dive_sign := 1 if lat_proj >= 0.0 else -1

	# Decide outcome intent:
	# - Comfortable catch under control -> SET_CATCH_TOP (catch_top_jump / catch_out_jump)
	# - Stretched / high / sailing over head -> TIP_OVER (gk_miss.anim: upward reach -> tip over bar / graze / miss!)
	var can_clean_catch := (not best_pt.is_empty()) and best_rem_d <= 0.68 and ip.z >= 1.15 and ip.z <= 2.34 and speed_arr <= 16.5 and ip.y <= GOAL_LINE_Y - 0.18
	var arch := Archetype.SET_CATCH_TOP if can_clean_catch else Archetype.TIP_OVER
	var want_catch := can_clean_catch
	var clip_id := "tip_over" if dive_sign >= 0 else "tip_over_r"
	if can_clean_catch:
		clip_id = "catch_out_jump" if (d_xy_chosen > 1.25 and not skip_app) else "catch_top_jump"

	var pelvis_z0 := 0.86
	var target_pelvis_z := clampf(ip.z - 0.96, 1.05, 1.46)
	var h_up := maxf(0.24, target_pelvis_z - pelvis_z0)
	var launch_vz := clampf(sqrt(2.0 * GRAVITY * h_up), 2.35, 3.65)
	var t_to_peak := launch_vz / GRAVITY
	var t_avail := maxf(0.16, t_arr - reaction_s)
	var approach_dur := 0.0
	if not skip_app:
		var surplus := t_avail - (push_dur + t_to_peak)
		if surplus > 0.045:
			approach_dur = surplus
	var air_t := t_to_peak if approach_dur > 0.01 else clampf(t_avail - push_dur, 0.18, 0.48)

	# Keep horizontal leap modest & vertical (never a 2.5m horizontal top-corner dive!)
	var max_air_step := 0.88 if can_clean_catch else 1.02
	var rem_for_air := maxf(0.0, d_xy_chosen - approach_dur * back_spd * 0.85)
	var v_horiz := clampf(rem_for_air / maxf(0.18, air_t), 0.0, minf(2.95, max_air_step / maxf(0.25, air_t * 1.75)))
	var dir_n := d2.normalized() if d_xy_chosen > 0.05 else Vector2(0.0, 1.0)
	var approach_target := Vector3(
		clampf(ip.x, -GOAL_HALF_W + 0.30, GOAL_HALF_W - 0.30),
		clampf(ip.y, GOAL_LINE_Y - 12.5, GOAL_LINE_Y - 0.18),
		0.0
	)
	var cfg_copy := cfg.duplicate()
	cfg_copy["was_lob_plan"] = true

	return {
		"valid": true,
		"is_lob": true,
		"archetype": arch,
		"archetype_name": String(ARCHETYPE_NAMES.get(arch, "?")),
		"clip_id": clip_id,
		"dive_sign": dive_sign,
		"want_catch": want_catch,
		"force_two_hands": want_catch,
		"is_ballistic": true,
		"intercept_pos": ip,
		"commit_target": ip,
		"t_arrival": t_arr,
		"reaction_s": reaction_s,
		"approach_dur": approach_dur,
		"approach_target": approach_target,
		"t_to_peak": t_to_peak,
		"pushoff_dur": push_dur,
		"air_time_to_touch": air_t,
		"launch_vel": Vector3(dir_n.x * v_horiz, dir_n.y * v_horiz, launch_vz),
		"dive_yaw": keeper_yaw,
		"pelvis_z0": pelvis_z0,
		"target_pelvis_z": target_pelvis_z,
		"ball_speed": speed_arr,
		"cfg": cfg_copy,
		"reason": "Парашютик: %s | z=%.2fм d=%.1fм" % [String(ARCHETYPE_NAMES.get(arch, "?")), ip.z, d_xy_chosen],
	}


static func _evaluate_cross_claim(keeper_pos: Vector3, traj: Array[Dictionary], gk_skill: float) -> Dictionary:
	# Detect high lofted cross entering the 6-yard / claim corridor at claimable height (1.85..2.65 m).
	# Reject fast driven shots AND lob/chip shots heading directly into the goal frame!
	var max_z := 0.0
	var v0_horiz := Vector2((traj[0]["vel"] as Vector3).x, (traj[0]["vel"] as Vector3).y).length()
	if v0_horiz > 18.5:
		return {"valid": false}
	var cg := _find_plane_crossing(traj, GOAL_LINE_Y)
	if bool(cg["valid"]):
		var gp: Vector3 = cg["pos"]
		# Lob/chip aimed on target into the goal -> handle as a shot (backpedal + tip_over / catch_top), NOT a cross!
		if absf(gp.x) <= GOAL_HALF_W + 0.35 and gp.z >= 0.20 and gp.z <= GOAL_HEIGHT + 0.45:
			return {"valid": false}
	for pt in traj:
		max_z = maxf(max_z, (pt["pos"] as Vector3).z)
	if max_z < 2.45:
		return {"valid": false}
	var claim_depth := lerpf(4.8, 8.2, gk_skill)
	var run_speed := lerpf(5.2, 6.8, gk_skill)
	for pt in traj:
		var t: float = float(pt["t"])
		if t < 0.42 or t > 1.75:
			continue
		var p: Vector3 = pt["pos"]
		var v: Vector3 = pt["vel"]
		if v.z > 1.5:
			continue # Still rising strongly; wait for apex/descent
		var depth_off_line := GOAL_LINE_Y - p.y
		if depth_off_line < 0.8 or depth_off_line > claim_depth:
			continue
		if absf(p.x) > 5.8:
			continue
		if p.z < 1.85 or p.z > 2.68:
			continue
		var horiz_dist := Vector2(p.x - keeper_pos.x, p.y - keeper_pos.y).length()
		if horiz_dist > run_speed * (t - 0.14):
			continue
		var dir2 := Vector2(p.x - keeper_pos.x, p.y - keeper_pos.y)
		var dir_n := dir2.normalized() if dir2.length_squared() > 0.01 else Vector2(0.0, -1.0)
		var push_dur := 0.14
		var pelvis_z0 := 0.88
		var target_pelvis_z := clampf(p.z - 0.88, 1.12, 1.56)
		var h_up := maxf(0.24, target_pelvis_z - pelvis_z0)
		var vz := clampf(sqrt(2.0 * GRAVITY * h_up), 2.35, 3.80)
		var t_to_peak := vz / GRAVITY
		var react_s := 0.12
		var approach_dur := maxf(0.0, (t - react_s) - (push_dur + t_to_peak))
		var air_t := t_to_peak if approach_dur > 0.01 else clampf(t - react_s - push_dur, 0.24, 0.55)
		var rem_dist_for_air := maxf(0.0, horiz_dist - approach_dur * 3.8)
		var v_horiz := clampf(rem_dist_for_air / maxf(0.22, air_t), 0.0, minf(run_speed, 3.6))
		var clip_id := "catch_out_jump" if horiz_dist > 1.2 else "catch_top_jump"
		return {
			"valid": true,
			"archetype": Archetype.CROSS_CLAIM,
			"archetype_name": String(ARCHETYPE_NAMES[Archetype.CROSS_CLAIM]),
			"clip_id": clip_id,
			"dive_sign": 0,
			"want_catch": true,
			"is_ballistic": true,
			"intercept_pos": p,
			"commit_target": p,
			"t_arrival": t,
			"reaction_s": react_s,
			"approach_dur": approach_dur,
			"approach_target": Vector3(p.x, p.y, 0.0),
			"t_to_peak": t_to_peak,
			"pushoff_dur": push_dur,
			"air_time_to_touch": air_t,
			"launch_vel": Vector3(dir_n.x * v_horiz, dir_n.y * v_horiz, vz),
			"pelvis_z0": pelvis_z0,
			"target_pelvis_z": target_pelvis_z,
			"ball_speed": v.length(),
			"reason": "Навес: выход %.1fм z=%.2fм t=%.2fс" % [horiz_dist, p.z, t],
		}
	return {"valid": false}


static func _find_penalty_chip_runout_intercept(
	keeper_pos: Vector3,
	traj: Array[Dictionary],
	reaction_s: float,
	gk_skill: float
) -> Dictionary:
	# Find the best point IN FRONT of the goal line where the keeper can briskly run out
	# diagonally (like a cross-claim!) and catch a slow floating Panenka cleanly with both hands!
	var run_spd := lerpf(3.45, 4.35, gk_skill)
	var best: Dictionary = {"valid": false}
	var best_score := -999.0
	for pt in traj:
		var p: Vector3 = pt["pos"]
		var t: float = float(pt["t"])
		var v: Vector3 = pt["vel"]
		if p.y > GOAL_LINE_Y - 0.18:
			break
		if p.y < GOAL_LINE_Y - 3.20:
			continue
		if p.z < 0.30 or p.z > 2.38:
			continue
		if absf(p.x) > GOAL_HALF_W + 0.15:
			continue
		var prep_t := 0.30 if p.z > 1.88 else (0.28 if p.z > 1.30 else 0.24)
		var avail_run_t := t - reaction_s - prep_t
		if avail_run_t < 0.05:
			continue
		var d2 := Vector2(p.x - keeper_pos.x, p.y - keeper_pos.y).length()
		var req_run_t := maxf(0.0, d2 - 0.22) / run_spd
		if req_run_t > avail_run_t:
			continue
		# Strongly prefer catching comfortably standing (0.75..1.85m) and cleanly 0.6..1.8m in front of goal line!
		var margin_s := avail_run_t - req_run_t
		var off_line := GOAL_LINE_Y - p.y
		var height_bonus := 1.4 if (p.z >= 0.65 and p.z <= 1.85) else (0.55 if p.z <= 2.25 else 0.15)
		var line_bonus := clampf(off_line / 1.4, 0.0, 1.0) * 0.90
		var score := height_bonus + line_bonus + minf(margin_s, 0.35) * 1.2 - maxf(0.0, off_line - 2.1) * 0.6
		if score > best_score:
			best_score = score
			best = {"valid": true, "pos": p, "vel": v, "t": t}
	return best


static func _find_best_open_play_intercept(
	traj: Array[Dictionary],
	keeper_pos: Vector3,
	reaction_s: float,
	cross_g: Dictionary
) -> Dictionary:
	# Pick the closest point to keeper_pos along the ball trajectory up to the goal line
	# where the keeper still has time to react & launch (t >= reaction_s + 0.14s).
	var min_t := reaction_s + 0.14
	var max_t := float(cross_g.get("t", 2.0))
	var best := {}
	var best_score := 9999.0
	for pt in traj:
		var t: float = float(pt["t"])
		if t > max_t + 0.01:
			break
		var p: Vector3 = pt["pos"]
		if p.y > GOAL_LINE_Y + 0.02:
			break
		# Goalkeepers dive laterally or back toward the goal line — never charging 1.5m forward
		# into a live shot to unrealistically cut off angled far-post curlers 3.5m off the line!
		if p.y < keeper_pos.y - 0.30:
			continue
		# Skip unreachable lofted arc points above ~2.55m — track the ball down toward the far corner!
		if p.z > 2.55:
			continue
		var d2 := Vector2(p.x - keeper_pos.x, p.y - keeper_pos.y).length()
		# Penalize points before min_t (too early to launch) AND points above comfortable palm reach (>2.22m)
		var time_pen := maxf(0.0, min_t - t) * 7.5
		var height_pen := maxf(0.0, p.z - 2.22) * 8.0
		var score := d2 + time_pen + height_pen
		if score < best_score:
			best_score = score
			best = {"valid": true, "t": t, "pos": p, "vel": pt["vel"]}
	if not best.is_empty():
		return best
	return cross_g


static func _find_plane_crossing(traj: Array[Dictionary], plane_y: float) -> Dictionary:
	for i in range(traj.size() - 1):
		var p0: Vector3 = traj[i]["pos"]
		var p1: Vector3 = traj[i + 1]["pos"]
		if (p0.y <= plane_y and p1.y >= plane_y) or (p0.y >= plane_y and p1.y <= plane_y):
			if absf(p1.y - p0.y) < 1e-5:
				continue
			var u := (plane_y - p0.y) / (p1.y - p0.y)
			var t0: float = float(traj[i]["t"])
			var t1: float = float(traj[i + 1]["t"])
			var v0: Vector3 = traj[i]["vel"]
			var v1: Vector3 = traj[i + 1]["vel"]
			return {
				"valid": true,
				"t": lerpf(t0, t1, u),
				"pos": p0.lerp(p1, u),
				"vel": v0.lerp(v1, u),
			}
	return {"valid": false}


static func _make_stand_watch_plan(intercept_pos: Vector3, t_arrival: float, reason: String) -> Dictionary:
	return {
		"valid": true,
		"archetype": Archetype.STAND_WATCH,
		"archetype_name": String(ARCHETYPE_NAMES[Archetype.STAND_WATCH]),
		"clip_id": "idle",
		"dive_sign": 0,
		"want_catch": false,
		"is_ballistic": false,
		"intercept_pos": intercept_pos,
		"commit_target": intercept_pos,
		"t_arrival": t_arrival,
		"reaction_s": 0.0,
		"pushoff_dur": 0.0,
		"air_time_to_touch": 0.0,
		"launch_vel": Vector3.ZERO,
		"pelvis_z0": 0.90,
		"target_pelvis_z": 0.90,
		"ball_speed": 0.0,
		"reason": reason,
	}
