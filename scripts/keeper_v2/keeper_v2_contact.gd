class_name KeeperV2Contact
extends RefCounted
# Unified Post-IK Swept 3D Capsule Contact & Realistic Ball Resolution for Keeper v2.
# Collides the swept ball segment [prev_ball, cur_ball] directly against the EXACT post-IK
# bone positions (gloves/forearms, torso/head, shins/boots) — zero invisible air spheres!

enum Part {
	NONE = 0,
	HAND = 1,
	FINGERTIP = 2,
	BODY = 3,
	FOOT = 4,
}

const PART_NAMES := {
	Part.NONE: "—",
	Part.HAND: "РУКА (ладонь)",
	Part.FINGERTIP: "КОНЧИКИ ПАЛЬЦЕВ",
	Part.BODY: "ТЕЛО / ГРУДЬ",
	Part.FOOT: "НОГА / БУТСА",
}

const BALL_RADIUS := 0.11
const _Brain := preload("res://scripts/keeper_v2/keeper_v2_brain.gd")


# Tests swept ball motion [prev_pos, cur_pos] against the post-IK skeleton FK transforms.
static func check_and_resolve(
	prev_pos: Vector3,
	cur_pos: Vector3,
	ball_vel: Vector3,
	fk: Dictionary,
	ik_out: Dictionary,
	gk_skill: float
) -> Dictionary:
	var l_sh: Vector3 = (fk["left_shoulder"] as Transform3D).origin
	var r_sh: Vector3 = (fk["right_shoulder"] as Transform3D).origin
	var l_el: Vector3 = (fk["left_elbow"] as Transform3D).origin
	var r_el: Vector3 = (fk["right_elbow"] as Transform3D).origin
	var l_pl: Vector3 = (fk["left_palm"] as Transform3D).origin
	var r_pl: Vector3 = (fk["right_palm"] as Transform3D).origin
	var body_p: Vector3 = (fk["body"] as Transform3D).origin
	var mid_p: Vector3 = (fk["middle"] as Transform3D).origin
	var neck_p: Vector3 = (fk["neck"] as Transform3D).origin
	var l_th: Vector3 = (fk["left_thigh"] as Transform3D).origin
	var r_th: Vector3 = (fk["right_thigh"] as Transform3D).origin
	var l_kn: Vector3 = (fk["left_knee"] as Transform3D).origin
	var r_kn: Vector3 = (fk["right_knee"] as Transform3D).origin
	var l_bt: Vector3 = (fk["left_boot"] as Transform3D).origin
	var r_bt: Vector3 = (fk["right_boot"] as Transform3D).origin

	# 1. Gloves / Forearms (true anatomical radii: 0.175m clean palm = 6.5cm glove + 11cm ball, 0.215m fingertip graze)
	# Plus a tight two-hand W-shield span ONLY when palms are brought together (<=0.38m) so shots cannot slip between hands!
	var d_l_hand := _seg_seg_dist(l_el, l_pl, prev_pos, cur_pos)
	var d_r_hand := _seg_seg_dist(r_el, r_pl, prev_pos, cur_pos)
	var d_hand := minf(d_l_hand, d_r_hand)
	var palms_together := (l_pl - r_pl).length() <= 0.38
	var d_hand_bridge := _seg_seg_dist(l_pl, r_pl, prev_pos, cur_pos) if palms_together else 999.0
	var two_hands := (d_l_hand <= 0.22 and d_r_hand <= 0.22) or (palms_together and d_hand_bridge <= 0.155)

	var hit_part := Part.NONE
	var hit_pt := cur_pos
	if d_hand <= 0.175 or (palms_together and d_hand_bridge <= 0.155):
		hit_part = Part.HAND
		hit_pt = (l_pl + r_pl) * 0.5 if d_hand_bridge < d_hand else (l_pl if d_l_hand <= d_r_hand else r_pl)
	elif d_hand <= 0.215:
		hit_part = Part.FINGERTIP
		hit_pt = l_pl if d_l_hand <= d_r_hand else r_pl

	# 2. Torso / Head / Shoulders & Upper Arms (closes the armpit / bicep gap!)
	if hit_part == Part.NONE:
		var torso_top := mid_p + (neck_p - mid_p) * 0.85
		var d_torso := _seg_seg_dist(body_p, torso_top, prev_pos, cur_pos)
		var d_head := _seg_point_dist(prev_pos, cur_pos, neck_p + Vector3(0.0, 0.0, 0.14))
		var d_l_uarm := _seg_seg_dist(l_sh, l_el, prev_pos, cur_pos)
		var d_r_uarm := _seg_seg_dist(r_sh, r_el, prev_pos, cur_pos)
		var d_uarm := minf(d_l_uarm, d_r_uarm)
		if d_torso <= 0.25 or d_head <= 0.195 or d_uarm <= 0.175:
			hit_part = Part.BODY
			hit_pt = mid_p

	# 3. Thighs / Shins / Boots (standing foot-block, thigh block & mid-air trailing-leg foot save!)
	if hit_part == Part.NONE:
		var d_l_shin := _seg_seg_dist(l_kn, l_bt, prev_pos, cur_pos)
		var d_r_shin := _seg_seg_dist(r_kn, r_bt, prev_pos, cur_pos)
		var d_l_thigh := _seg_seg_dist(l_th, l_kn, prev_pos, cur_pos)
		var d_r_thigh := _seg_seg_dist(r_th, r_kn, prev_pos, cur_pos)
		var d_shin := minf(d_l_shin, d_r_shin)
		var d_thigh := minf(d_l_thigh, d_r_thigh)
		if d_shin <= 0.205 or d_thigh <= 0.195:
			hit_part = Part.FOOT
			hit_pt = (l_bt if d_l_shin <= d_r_shin else r_bt) if d_shin <= d_thigh else (l_kn if d_l_thigh <= d_r_thigh else r_kn)

	if hit_part == Part.NONE:
		return {"hit": false, "part": Part.NONE, "part_name": "—"}

	# --- Resolve physical bounce / catch / tip / power-through ---
	var speed := ball_vel.length()
	var is_catch_plan := bool(ik_out.get("is_catch", false))
	var is_lob := bool(ik_out.get("is_lob", false))
	var is_tip_over := bool(ik_out.get("is_tip_over", false))
	var skill := clampf(gk_skill, 0.15, 1.0)
	# Standing/cross catch plans already verified prep-time catchability in Brain; honor them cleanly
	# so a committed catch animation never bounces off the chest/gloves. Full-stretch dives still parry rockets.
	var max_catch_speed := (_Brain.get_max_catch_speed(skill, false, 0.55) + 3.0) if is_catch_plan else lerpf(14.5, 20.5, skill)

	# Clean two-hand catch on catchable shots, crosses & lobs:
	var palm_mid := (l_pl + r_pl) * 0.5
	var d_mid := _seg_point_dist(prev_pos, cur_pos, palm_mid)
	var clean_catch_hit := (hit_part == Part.HAND and (two_hands or is_catch_plan)) \
		or (is_catch_plan and hit_part == Part.FINGERTIP and (two_hands or d_mid <= 0.34 or speed <= 19.0)) \
		or (is_catch_plan and hit_part == Part.BODY and speed <= max_catch_speed) \
		or (is_catch_plan and hit_part == Part.FOOT and d_mid <= 0.58 and speed <= max_catch_speed)
	if clean_catch_hit and speed <= max_catch_speed and not is_tip_over:
		return {
			"hit": true,
			"caught": true,
			"powered_through": false,
			"lob_deflect_in": false,
			"part": Part.HAND,
			"part_name": "ЛОВЛЯ (в корпус)" if hit_part == Part.BODY else "ЛОВЛЯ (2 руки)",
			"hit_pos": palm_mid if d_mid <= 0.35 else hit_pt,
			"new_vel": Vector3.ZERO,
		}

	# Dedicated lob / chip-shot deflection outcomes (NO power-through on soft chips!):
	#   1. Clean palm close to goal or high overhead -> tip UP & OVER the crossbar for a corner!
	#   2. Clean palm farther out in the box -> knock forward/wide back into play!
	#   3. Fingertip graze while backpedaling under a dipping lob -> awkward touch that still drops INTO goal!
	var side_sign := 1.0 if cur_pos.x >= 0.0 else -1.0
	if is_lob and (hit_part == Part.HAND or hit_part == Part.FINGERTIP):
		var near_goal := cur_pos.y > (_Brain.GOAL_LINE_Y - 3.8)
		var grazing_back := (hit_part == Part.FINGERTIP) and near_goal and cur_pos.z < 2.28 and ball_vel.y > 2.0
		if grazing_back:
			# Stretched fingertips brush the dipping chip backward — still drops into the net!
			var in_n_l := ball_vel.normalized() if speed > 0.1 else Vector3(0.0, 1.0, -0.3)
			var graze_v := Vector3(in_n_l.x * 0.65 + side_sign * 0.18, maxf(0.45, in_n_l.y * 0.80), minf(0.18, in_n_l.z * 0.55 + 0.18)).normalized() * clampf(speed * 0.68, 4.5, 9.5)
			return {
				"hit": true,
				"caught": false,
				"powered_through": true,
				"lob_deflect_in": true,
				"part": Part.FINGERTIP,
				"part_name": "ЧИРКНУЛ ПАЛЬЦАМИ",
				"hit_pos": hit_pt,
				"new_vel": graze_v,
			}
		elif hit_part == Part.HAND and cur_pos.z < 1.85 and ball_vel.z < 1.5:
			# Solid palm contact at chest/head height: swat safely forward/wide instead of punching backward under the bar!
			var swat_low := Vector3(side_sign * 0.55, -0.72, 0.42).normalized()
			return {
				"hit": true,
				"caught": false,
				"powered_through": false,
				"lob_deflect_in": false,
				"part": hit_part,
				"part_name": "ОТБИЛ В ПОЛЕ",
				"hit_pos": hit_pt,
				"new_vel": swat_low * clampf(speed * 0.58, 5.5, 11.0),
			}
		elif near_goal or cur_pos.z >= 2.05:
			# Physical ballistic tip over the crossbar (2.44m) capped by real palm/fingertip impulse:
			# clean overhead touches clear the bar for a corner, while awkward/low late touches can still
			# hit the crossbar or drop into the net organically!
			var dist_to_line := maxf(0.18, _Brain.GOAL_LINE_Y - cur_pos.y)
			var vy_out := clampf(maxf(ball_vel.y * 0.62, 4.5), 4.5, 8.0)
			var t_line := dist_to_line / vy_out
			var vz_needed := (_Brain.GOAL_HEIGHT + 0.30 - cur_pos.z + 0.5 * _Brain.GRAVITY * t_line * t_line) / t_line
			var max_tip_vz := lerpf(7.8, 10.6, skill) if hit_part == Part.HAND else lerpf(5.8, 8.2, skill)
			var vz_out := clampf(vz_needed, 5.2, max_tip_vz)
			var vx_out := ball_vel.x * 0.55 + side_sign * clampf(2.4 + speed * 0.08, 2.2, 4.2)
			var short_of_bar := vz_out < (vz_needed - 0.35)
			return {
				"hit": true,
				"caught": false,
				"powered_through": true, # Let real goal-line & crossbar physics decide corner vs goal!
				"lob_deflect_in": short_of_bar,
				"part": hit_part,
				"part_name": ("ЧИРКНУЛ ПОД ПЕРЕКЛАДИНУ" if short_of_bar else "ПЕРЕВОД НА УГЛОВОЙ"),
				"hit_pos": hit_pt,
				"new_vel": Vector3(vx_out, vy_out, vz_out),
			}
		else:
			# Mid-box upward swat safely away from goal
			var swat_dir := Vector3(side_sign * 0.55, -0.72, 0.42).normalized()
			return {
				"hit": true,
				"caught": false,
				"powered_through": false,
				"lob_deflect_in": false,
				"part": hit_part,
				"part_name": "ОТБИЛ В ПОЛЕ",
				"hit_pos": hit_pt,
				"new_vel": swat_dir * clampf(speed * 0.58, 5.5, 11.0),
			}

	# Deflection vector: push away from goal (-Y) and outward toward nearest touchline!
	var new_vel := Vector3.ZERO
	var powered_through := false
	match hit_part:
		Part.HAND:
			# Strong tactical parry wide & OUT from goal (-Y).
			# Fierce strikes arriving at > ~22..24 m/s against a single outstretched palm can power through
			# (deflecting off the glove into the net!); firm two-hand saves still parry cleanly away.
			var hand_budget := lerpf(19.5, 25.5, skill) * (1.28 if two_hands else 0.94)
			if not is_lob and speed > hand_budget and not two_hands and (absf(cur_pos.x) > 1.15 or cur_pos.z > 1.65):
				powered_through = true
				var in_n_h := ball_vel.normalized() if speed > 0.1 else Vector3(0.0, 1.0, 0.0)
				var nudge_h := Vector3(side_sign * 0.42, -0.14, 0.22 if cur_pos.z > 1.4 else 0.08).normalized()
				new_vel = (in_n_h * 0.72 + nudge_h * 0.42).normalized() * (speed * 0.72)
			else:
				var out_dir := Vector3(side_sign * 0.62, -0.78, 0.24 if cur_pos.z < 1.8 else 0.45).normalized()
				new_vel = out_dir * clampf(speed * 0.54, 7.5, 15.5)
		Part.FINGERTIP:
			# Realistic fingertip graze: strong shots (> ~18..20 m/s at arrival) into the corners or upper half
			# bend slightly off the keeper's fingertips and STILL fly into the net instead of magically bouncing out!
			var tip_budget := lerpf(14.5, 20.5, skill)
			var in_n := ball_vel.normalized() if speed > 0.1 else Vector3(0.0, 1.0, 0.0)
			if not is_lob and speed > tip_budget and (absf(cur_pos.x) > 1.35 or cur_pos.z > 1.50):
				powered_through = true
				var graze := Vector3(side_sign * 0.34, -0.06, 0.22 if cur_pos.z > 1.55 else 0.06).normalized()
				new_vel = (in_n * 0.85 + graze * 0.30).normalized() * (speed * 0.80)
			else:
				var bend := Vector3(side_sign * 0.68, -0.55, 0.36 if cur_pos.z > 1.55 else 0.14).normalized()
				new_vel = (in_n * 0.22 + bend * 0.88).normalized() * clampf(speed * 0.62, 6.5, 16.5)
		Part.BODY:
			# Chest/body rebound straight back into pitch
			var rebound_dir := Vector3(side_sign * 0.28, -0.92, 0.24).normalized()
			new_vel = rebound_dir * clampf(speed * 0.36, 4.5, 10.5)
		Part.FOOT:
			# Sharp kick-save off boot/shin
			var kick_dir := Vector3(side_sign * 0.52, -0.78, 0.34).normalized()
			new_vel = kick_dir * clampf(speed * 0.54, 7.0, 14.5)

	return {
		"hit": true,
		"caught": false,
		"powered_through": powered_through,
		"part": hit_part,
		"part_name": ("ПРОБИЛ ПЕРЧАТКУ" if powered_through else String(PART_NAMES.get(hit_part, "?"))),
		"hit_pos": hit_pt,
		"new_vel": new_vel,
	}


static func _seg_point_dist(a: Vector3, b: Vector3, pt: Vector3) -> float:
	var ab := b - a
	var lsq := ab.length_squared()
	var u := clampf((pt - a).dot(ab) / lsq, 0.0, 1.0) if lsq > 1e-8 else 0.0
	return (pt - (a + ab * u)).length()


static func _seg_seg_dist(p1: Vector3, q1: Vector3, p2: Vector3, q2: Vector3) -> float:
	# Exact analytical 3D segment-segment distance (Ericson, Real-Time Collision Detection)
	var d1 := q1 - p1
	var d2 := q2 - p2
	var r := p1 - p2
	var a := d1.dot(d1)
	var e := d2.dot(d2)
	var f := d2.dot(r)
	var s := 0.0
	var t := 0.0
	if a <= 1e-8 and e <= 1e-8:
		return r.length()
	if a <= 1e-8:
		t = clampf(f / e, 0.0, 1.0)
	else:
		var c := d1.dot(r)
		if e <= 1e-8:
			s = clampf(-c / a, 0.0, 1.0)
		else:
			var b := d1.dot(d2)
			var denom := a * e - b * b
			if denom > 1e-8:
				s = clampf((b * f - c * e) / denom, 0.0, 1.0)
			t = (b * s + f) / e
			if t < 0.0:
				t = 0.0
				s = clampf(-c / a, 0.0, 1.0)
			elif t > 1.0:
				t = 1.0
				s = clampf((b - c) / a, 0.0, 1.0)
	return ((p1 + d1 * s) - (p2 + d2 * t)).length()
