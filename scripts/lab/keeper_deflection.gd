class_name KeeperDeflection
extends RefCounted
# Hybrid Physics + Tactical Goalkeeper Deflection & Glove Power-Through Model.
#
# Combines:
#   1. Physical contact firmness & impulse budget (delta-v capacity in m/s),
#      driven by number of hands (IK zone 1/2/3), palm-vs-fingertip gap,
#      arm extension leverage, and keeper hand strength (gk_skill).
#   2. Tactical intent selection (Catch, Safe Parry Wide, Tip Over Crossbar,
#      Tip Wide for Corner, Hard Rebound).
#   3. Real partial-impulse "Powered Through Glove" physics: if the shot's
#      momentum exceeds what the keeper's glove contact can redirect past the
#      frame, the ball still bends and slows off the fingertips, interacts with
#      crossbar/post woodwork, and can still cross the goal line!
#
# Operates in raw GPF coordinates (+X left, +Y into goal, +Z up).

const GOAL_LINE_Y := 0.55
const GOAL_HALF_W := 3.7
const GOAL_HEIGHT := 2.5
const GOAL_DEPTH := 2.55
const POST_RADIUS := 0.06
const BALL_RADIUS := 0.11
const GRAVITY := 9.81
const CONTACT_THRESHOLD_M := 0.065

enum Mode {
	AUTO = 0,
	FORCE_PARRY_WIDE = 1,
	FORCE_TIP_OVER = 2,
	FORCE_TIP_WIDE = 3,
	FORCE_REBOUND = 4,
}

enum Outcome {
	MISS = 0,
	CATCH = 1,
	PARRY_WIDE = 2,
	TIP_OVER = 3,
	TIP_WIDE = 4,
	REBOUND = 5,
	POWERED_THROUGH = 6,
}


static func evaluate(
	target_pos: Vector3,
	v_in: Vector3,
	touch_stats: Dictionary,
	active_gap_m: float,
	is_holdball: bool,
	force_contact: bool,
	gk_skill: float = 0.75,
	mode: int = Mode.AUTO,
	allow_power_through: bool = true
) -> Dictionary:
	var shot_speed := v_in.length()
	var made_contact := force_contact or (active_gap_m <= CONTACT_THRESHOLD_M)

	if not made_contact:
		var miss_sim := _simulate_flight(target_pos, v_in, 2.2)
		var miss_goal := bool(miss_sim["crosses_goal"])
		return {
			"outcome": Outcome.MISS,
			"outcome_name": "MISS (GOAL!)" if miss_goal else "MISS (OFF TARGET)",
			"short_tag": "GOAL!" if miss_goal else "WIDE",
			"made_contact": false,
			"ball_held": false,
			"v_out": v_in,
			"deflect_angle_deg": 0.0,
			"glove_firmness": 0.0,
			"impulse_budget": 0.0,
			"impulse_used": 0.0,
			"crosses_goal": miss_goal,
			"hit_woodwork": String(miss_sim["hit_woodwork"]),
			"flight_points": miss_sim["points"],
			"flight_dt": float(miss_sim["step_dt"]),
		}

	# --- 1. Physical contact firmness & impulse budget (delta-v in m/s) ---
	var ik_zone := int(touch_stats.get("ik_zone", 3))
	var primary_stretch := float(touch_stats.get("primary_stretch", 0.90))
	var used_top_hand := bool(touch_stats.get("used_top_hand", false))

	var hand_support := 0.56
	if ik_zone == 1:
		hand_support = 1.00
	elif ik_zone == 2:
		hand_support = 0.76

	# Palm center (gap <= 1.5 cm) gives 100% contact transfer; grazing fingertips drop sharply.
	var gap_eff := 0.0 if force_contact else active_gap_m
	var contact_q := 1.0 - clampf((gap_eff - 0.014) / maxf(0.01, CONTACT_THRESHOLD_M - 0.014), 0.0, 1.0) * 0.74

	# Braced elbow (stretch <= 0.88) holds firm; locked-out fingertip reach loses wrist/elbow torque.
	var leverage := 1.0 - clampf((primary_stretch - 0.88) / 0.24, 0.0, 1.0) * 0.34

	var skill_clamped := clampf(gk_skill, 0.15, 1.0)
	var skill_scale := 0.56 + 0.64 * skill_clamped
	var firmness := clampf(hand_support * contact_q * leverage * (0.72 + 0.36 * skill_clamped), 0.05, 1.0)

	# Max delta-v the glove contact can impart (m/s).
	# ~40.5 m/s for braced 2-hand Zone 1 @ skill 0.75; ~16.5 m/s for clean Zone 3 top-hand; ~7-11 m/s for grazing/weak tips.
	var impulse_budget := 39.0 * hand_support * contact_q * leverage * skill_scale

	# --- 2. Check clean catch (holdball clip or gentle Zone 1 two-hand shot) ---
	if mode == Mode.AUTO and is_holdball:
		var can_hold := (not allow_power_through) or (impulse_budget >= shot_speed * 0.95 and contact_q >= 0.70)
		if can_hold:
			return {
				"outcome": Outcome.CATCH,
				"outcome_name": "CLEAN CATCH",
				"short_tag": "CAUGHT",
				"made_contact": true,
				"ball_held": true,
				"v_out": Vector3.ZERO,
				"deflect_angle_deg": 180.0,
				"glove_firmness": firmness,
				"impulse_budget": impulse_budget,
				"impulse_used": shot_speed,
				"crosses_goal": false,
				"hit_woodwork": "",
				"flight_points": PackedVector3Array([target_pos]),
				"flight_dt": 0.01,
			}

	# --- 3. Build tactical candidate velocities ---
	var side_sign := 1.0 if target_pos.x >= 0.0 else -1.0
	if absf(target_pos.x) < 0.25:
		side_sign = 1.0 if v_in.x >= 0.0 else -1.0

	# Candidate A: Safe Parry Wide (out of goal & toward flank / corner flag, away from central rebounders)
	var v_parry_wide := Vector3(
		side_sign * clampf(5.5 + shot_speed * 0.14, 5.5, 10.5),
		-clampf(3.2 + shot_speed * 0.16, 3.2, 7.5),
		clampf(2.3 + shot_speed * 0.08, 2.2, 5.0)
	)
	var cost_parry := (v_parry_wide - v_in).length()

	# Candidate B: Tip Over Crossbar (for corner — keeps forward momentum, adds upward lift over bar)
	var dist_to_line := maxf(0.18, GOAL_LINE_Y - target_pos.y)
	var can_tip_past_line := v_in.y > 2.5 and target_pos.y < GOAL_LINE_Y - 0.08
	var vy_tip_over := maxf(6.5, v_in.y * 0.62)
	var t_gl_over := dist_to_line / vy_tip_over
	var vz_tip_over := clampf((GOAL_HEIGHT + 0.30 - target_pos.z + 0.5 * GRAVITY * t_gl_over * t_gl_over) / t_gl_over, 3.8, 18.0)
	var v_tip_over := Vector3(
		v_in.x * 0.72 + side_sign * 1.6,
		vy_tip_over,
		vz_tip_over
	)
	var cost_tip_over := (v_tip_over - v_in).length() if can_tip_past_line else 999.0

	# Candidate C: Tip Wide Past Post (for corner — keeps forward momentum, pushes laterally outside post)
	var vy_tip_wide := maxf(6.0, v_in.y * 0.54)
	var t_gl_wide := dist_to_line / vy_tip_wide
	var x_clear := side_sign * (GOAL_HALF_W + 0.38)
	var vx_tip_wide := clampf((x_clear - target_pos.x) / t_gl_wide, -18.5, 18.5)
	var v_tip_wide := Vector3(
		vx_tip_wide,
		vy_tip_wide,
		clampf(maxf(1.8, v_in.z * 0.45 + 1.5), 1.5, 6.2)
	)
	var cost_tip_wide := (v_tip_wide - v_in).length() if can_tip_past_line else 999.0

	# Candidate D: Hard Rebound (emergency stop back out into the penalty box)
	var v_rebound := Vector3(
		v_in.x * 0.22 + side_sign * 1.9,
		-clampf(2.2 + shot_speed * 0.09, 2.0, 5.2),
		clampf(2.4 + shot_speed * 0.07, 2.0, 4.8)
	)
	var cost_rebound := (v_rebound - v_in).length()

	# --- 4. Select tactical intent + apply physical impulse budget ---
	var chosen_outcome := Outcome.PARRY_WIDE
	var v_out := v_parry_wide
	var was_clamped := false

	if mode == Mode.FORCE_PARRY_WIDE:
		chosen_outcome = Outcome.PARRY_WIDE
		v_out = v_parry_wide
	elif mode == Mode.FORCE_TIP_OVER:
		chosen_outcome = Outcome.TIP_OVER
		v_out = v_tip_over
	elif mode == Mode.FORCE_TIP_WIDE:
		chosen_outcome = Outcome.TIP_WIDE
		v_out = v_tip_wide
	elif mode == Mode.FORCE_REBOUND:
		chosen_outcome = Outcome.REBOUND
		v_out = v_rebound
	else:
		# AUTO Hybrid: pick smartest physically achievable tactical save.
		var prefer_tip_over := (target_pos.z >= 1.60) or (used_top_hand and target_pos.z >= 1.55)
		var over_score := cost_tip_over - (4.8 if prefer_tip_over else 0.0)
		var wide_score := cost_tip_wide - (2.2 if (absf(target_pos.x) >= 1.95 and target_pos.z < 1.55) else 0.0)

		var best_tip_outcome := Outcome.TIP_OVER if over_score <= wide_score else Outcome.TIP_WIDE
		var best_tip_v := v_tip_over if best_tip_outcome == Outcome.TIP_OVER else v_tip_wide
		var best_tip_cost := cost_tip_over if best_tip_outcome == Outcome.TIP_OVER else cost_tip_wide

		if ik_zone <= 2 and not (target_pos.z >= 1.95 and ik_zone >= 2) and impulse_budget >= cost_parry * 0.96:
			chosen_outcome = Outcome.PARRY_WIDE
			v_out = v_parry_wide
		elif best_tip_cost <= impulse_budget * 1.04:
			chosen_outcome = best_tip_outcome
			v_out = best_tip_v
		elif cost_rebound <= impulse_budget * 1.04:
			chosen_outcome = Outcome.REBOUND
			v_out = v_rebound
		else:
			# Not enough impulse to cleanly execute any save!
			var attempt_v := best_tip_v if best_tip_cost <= cost_rebound else v_rebound
			var attempt_outcome := best_tip_outcome if best_tip_cost <= cost_rebound else Outcome.REBOUND
			if not allow_power_through:
				chosen_outcome = attempt_outcome
				v_out = attempt_v
			else:
				# Real glove power-through: apply exact partial impulse budget!
				var dv := (attempt_v - v_in).limit_length(impulse_budget)
				v_out = v_in + dv
				chosen_outcome = attempt_outcome
				was_clamped = true

	# --- 5. Simulate actual post-touch trajectory (woodwork + goal-line + grass bounce) ---
	var sim := _simulate_flight(target_pos, v_out, 2.2)
	var crosses_goal := bool(sim["crosses_goal"])
	var woodwork := String(sim["hit_woodwork"])

	if crosses_goal:
		chosen_outcome = Outcome.POWERED_THROUGH
	elif was_clamped and chosen_outcome != Outcome.POWERED_THROUGH:
		# Partial deflection barely did enough to keep it out (e.g. clipped bar/post and went over/wide!)
		if v_out.y < 0.0:
			chosen_outcome = Outcome.REBOUND

	var angle_deg := 0.0
	if shot_speed > 0.1 and v_out.length() > 0.1:
		angle_deg = rad_to_deg(v_in.normalized().angle_to(v_out.normalized()))

	var outcome_name := _format_outcome_name(chosen_outcome, woodwork)
	var short_tag := _format_short_tag(chosen_outcome, woodwork)

	return {
		"outcome": chosen_outcome,
		"outcome_name": outcome_name,
		"short_tag": short_tag,
		"made_contact": true,
		"ball_held": false,
		"v_out": v_out,
		"deflect_angle_deg": angle_deg,
		"glove_firmness": firmness,
		"impulse_budget": impulse_budget,
		"impulse_used": (v_out - v_in).length(),
		"crosses_goal": crosses_goal,
		"hit_woodwork": woodwork,
		"flight_points": sim["points"],
		"flight_dt": float(sim["step_dt"]),
	}


static func sample_flight(result: Dictionary, dt: float) -> Vector3:
	var pts: PackedVector3Array = result.get("flight_points", PackedVector3Array())
	if pts.is_empty():
		return Vector3.ZERO
	if pts.size() == 1 or dt <= 0.0:
		return pts[0]
	var step_dt := float(result.get("flight_dt", 0.01))
	var idx_f := dt / maxf(0.001, step_dt)
	var i0 := clampi(int(floor(idx_f)), 0, pts.size() - 1)
	var i1 := clampi(i0 + 1, 0, pts.size() - 1)
	var alpha := clampf(idx_f - float(i0), 0.0, 1.0)
	return pts[i0].lerp(pts[i1], alpha)


static func _simulate_flight(p0: Vector3, v0: Vector3, duration: float) -> Dictionary:
	var step_dt := 0.01
	var steps := int(ceil(duration / step_dt))
	var points := PackedVector3Array()
	points.resize(steps + 1)

	var p := p0
	var v := v0
	points[0] = p

	var crosses_goal := false
	var hit_woodwork := ""
	var woodwork_cooldown := 0

	for i in range(1, steps + 1):
		var prev_p := p
		v.z -= GRAVITY * step_dt
		# Mild aerodynamic drag
		v *= (1.0 - 0.14 * step_dt)
		p += v * step_dt

		if woodwork_cooldown > 0:
			woodwork_cooldown -= 1

		# --- Woodwork collision (crossbar & posts at Y = GOAL_LINE_Y) ---
		if woodwork_cooldown == 0:
			var wood_hit := _collide_woodwork(p, v)
			if not wood_hit.is_empty():
				p = wood_hit["pos"]
				v = wood_hit["vel"]
				if hit_woodwork.is_empty():
					hit_woodwork = String(wood_hit["part"])
				woodwork_cooldown = 4

		# --- Goal line crossing detection ---
		if not crosses_goal and prev_p.y < GOAL_LINE_Y and p.y >= GOAL_LINE_Y:
			var frac := (GOAL_LINE_Y - prev_p.y) / maxf(1e-5, p.y - prev_p.y)
			var cross_pt := prev_p.lerp(p, frac)
			if absf(cross_pt.x) < (GOAL_HALF_W - POST_RADIUS) and cross_pt.z < (GOAL_HEIGHT - POST_RADIUS):
				crosses_goal = true

		# --- Net containment when inside goal ---
		if crosses_goal:
			var max_y := GOAL_LINE_Y + GOAL_DEPTH - BALL_RADIUS
			if p.y > max_y:
				p.y = max_y
				v.y = -absf(v.y) * 0.12
				v.x *= 0.35
				v.z *= 0.35
			var max_x := GOAL_HALF_W - BALL_RADIUS
			if absf(p.x) > max_x:
				p.x = signf(p.x) * max_x
				v.x = -v.x * 0.15
				v.y *= 0.45
			var max_z := GOAL_HEIGHT - BALL_RADIUS
			if p.z > max_z and p.y > GOAL_LINE_Y:
				p.z = max_z
				v.z = -absf(v.z) * 0.15

		# --- Grass bounce & smooth rolling friction ---
		if p.z <= BALL_RADIUS:
			p.z = BALL_RADIUS
			if v.z < -0.6:
				v.z = -v.z * 0.50
				v.x *= 0.86
				v.y *= 0.86
			else:
				v.z = 0.0
				var roll_drag := maxf(0.0, 1.0 - 0.65 * step_dt)
				v.x *= roll_drag
				v.y *= roll_drag

		points[i] = p

	return {
		"points": points,
		"step_dt": step_dt,
		"crosses_goal": crosses_goal,
		"hit_woodwork": hit_woodwork,
	}


static func _collide_woodwork(p: Vector3, v: Vector3) -> Dictionary:
	var r_sum := BALL_RADIUS + POST_RADIUS

	# 1. Crossbar segment: (-GOAL_HALF_W..+GOAL_HALF_W, GOAL_LINE_Y, GOAL_HEIGHT)
	if absf(p.x) <= GOAL_HALF_W + r_sum:
		var bar_pt := Vector3(clampf(p.x, -GOAL_HALF_W, GOAL_HALF_W), GOAL_LINE_Y, GOAL_HEIGHT)
		var diff := p - bar_pt
		var d := diff.length()
		if d < r_sum and d > 1e-5:
			var n := diff / d
			var vn := v.dot(n)
			if vn < 0.0:
				var new_v := (v - (1.0 + 0.62) * vn * n) * 0.86
				return {"pos": bar_pt + n * (r_sum + 0.002), "vel": new_v, "part": "CROSSBAR"}

	# 2. Left & Right posts: (±GOAL_HALF_W, GOAL_LINE_Y, 0..GOAL_HEIGHT)
	for sx in [-1.0, 1.0]:
		var post_pt := Vector3(sx * GOAL_HALF_W, GOAL_LINE_Y, clampf(p.z, 0.0, GOAL_HEIGHT))
		var diff := p - post_pt
		var d := diff.length()
		if d < r_sum and d > 1e-5:
			var n := diff / d
			var vn := v.dot(n)
			if vn < 0.0:
				var new_v := (v - (1.0 + 0.62) * vn * n) * 0.86
				return {"pos": post_pt + n * (r_sum + 0.002), "vel": new_v, "part": "POST"}

	return {}


static func _format_outcome_name(outcome: int, woodwork: String) -> String:
	var wood_suffix := (" via " + woodwork) if not woodwork.is_empty() else ""
	match outcome:
		Outcome.CATCH:
			return "CLEAN CATCH"
		Outcome.PARRY_WIDE:
			return "SAFE PARRY WIDE" + wood_suffix
		Outcome.TIP_OVER:
			return "TIP OVER BAR (Corner)" + wood_suffix
		Outcome.TIP_WIDE:
			return "TIP WIDE (Corner)" + wood_suffix
		Outcome.REBOUND:
			return "HARD REBOUND (Box)" + wood_suffix
		Outcome.POWERED_THROUGH:
			return "POWERED THROUGH GLOVE (GOAL!)" + wood_suffix
		_:
			return "MISS"


static func _format_short_tag(outcome: int, woodwork: String) -> String:
	match outcome:
		Outcome.CATCH:
			return "CAUGHT"
		Outcome.PARRY_WIDE:
			return "SAFE PARRY"
		Outcome.TIP_OVER, Outcome.TIP_WIDE:
			return "CORNER" if woodwork.is_empty() else "CORNER (" + woodwork + ")"
		Outcome.REBOUND:
			return "REBOUND"
		Outcome.POWERED_THROUGH:
			return "GOAL! (PROBITO)" if woodwork.is_empty() else "GOAL! (" + woodwork + ")"
		_:
			return "MISS"
