class_name KeeperArmIk
extends RefCounted
# Analytical 2-bone arm IK + subtle torso follow + optional dive reach boost for
# GameplayFootball's 14-bone skeleton (raw GPF coordinates: +X left, -Y forward, +Z up).
#
# Organic 3-zone hand selection (Auto mode):
#   Zone 1 (Both shoulders within L_max + 10 cm): both hands meet the ball
#          (W-shield parry for deflect, side wrap for holdball catch).
#   Zone 2 (Secondary shoulder 10..36 cm past L_max): leading hand at 100%,
#          secondary hand follows smoothly with decaying support weight (0.75 -> 0).
#   Zone 3 (Extreme reach, secondary > L_max + 36 cm): full-stretch single-hand save
#          using the "top hand" rule for high dives and bottom hand for low saves.

const _Hands := preload("res://scripts/match/gpf_hands.gd")

const BALL_RADIUS := 0.11
const PALM_SURFACE_OFFSET := 0.024 # Glove latex half-thickness so palm rests ON ball surface, not inside
const MIN_CATCH_PALM_DIST := 0.264 # Minimum palm-center distance when gripping/holding a 22cm ball
const MIN_PALM_Z := 0.024          # Ground floor for gloves (resting cleanly ON grass, never below Z = 0)
const MIN_ELBOW_Z := 0.022         # Ground floor for elbows (resting cleanly ON grass, never below Z = 0)

# Palm center offset in local elbow space (aligned with GpfHands latex palm center).
const LEFT_PALM_LOCAL := _Hands.LEFT_PALM_OFFSET
const RIGHT_PALM_LOCAL := _Hands.RIGHT_PALM_OFFSET

# Anatomical max reach from shoulder joint to palm center (~0.33 + ~0.35 = ~0.68 m).
const UPPER_ARM_LEN := 0.33015
const FOREARM_PALM_LEN := 0.35022
const MAX_ARM_REACH := UPPER_ARM_LEN + FOREARM_PALM_LEN

enum ArmMode {
	AUTO = 0,
	LEFT = 1,
	RIGHT = 2,
	BOTH = 3,
}

# Tunable parameters (exposed as live sliders in keeper_lab).
var enabled: bool = true
var arm_mode: int = ArmMode.AUTO
var ik_strength: float = 1.0
var torso_follow: float = 0.35
var max_torso_deg: float = 24.0
var max_shoulder_deg: float = 55.0
var min_elbow_deg: float = 4.0
var max_elbow_deg: float = 142.0
var lead_frames: float = 12.0
var trail_frames: float = 10.0
var body_reach_boost: float = 0.12
var hold_after_catch: bool = true
var top_hand_rule: bool = true
var respect_clip_envelope: bool = true
var enforce_ground_floor: bool = true


# Computes each clip's realistic operational reach envelope around its nominal touch_pos.
# Prevents a clip (e.g. catch_head or catch_scoop) from twisting into another clip's height zone.
static func compute_clip_envelope(clip: GpfAnimClip) -> Dictionary:
	if clip == null or clip.touch_frame < 0:
		return {
			"dx_min": -0.35, "dx_max": 0.35,
			"dy_min": -0.25, "dy_max": 0.25,
			"dz_min": -0.30, "dz_max": 0.35,
			"z_min": BALL_RADIUS, "z_max": 2.40,
			"label": "Default",
		}

	var tz := clip.touch_pos.z
	var is_catch := clip.is_holdball()
	var env := {}
	if is_catch:
		if tz <= 0.35:
			# Grass scoop: strictly low rolling/skimming balls off the turf.
			env = {
				"dx_min": -0.32, "dx_max": 0.32,
				"dy_min": -0.24, "dy_max": 0.24,
				"dz_min": 0.00, "dz_max": 0.32,
				"z_min": BALL_RADIUS, "z_max": 0.45,
				"label": "Low Scoop",
			}
		elif tz <= 1.15:
			# Torso / stomach catch: knee-to-chest corridor.
			env = {
				"dx_min": -0.36, "dx_max": 0.36,
				"dy_min": -0.25, "dy_max": 0.25,
				"dz_min": -0.32, "dz_max": 0.36,
				"z_min": 0.42, "z_max": 1.24,
				"label": "Mid Catch",
			}
		elif tz <= 1.85:
			# Head-height catch: chest to just above head (no stomach, no crossbar).
			env = {
				"dx_min": -0.38, "dx_max": 0.38,
				"dy_min": -0.25, "dy_max": 0.25,
				"dz_min": -0.32, "dz_max": 0.30,
				"z_min": 1.18, "z_max": 1.86,
				"label": "Head Catch",
			}
		else:
			# High jump / cross claim under crossbar.
			env = {
				"dx_min": -0.42, "dx_max": 0.42,
				"dy_min": -0.30, "dy_max": 0.30,
				"dz_min": -0.38, "dz_max": 0.26,
				"z_min": 1.85, "z_max": 2.68,
				"label": "High Jump Catch",
			}
	else:
		if tz <= 0.65:
			# Low diving body block: turf to hip height.
			var dz_down := maxf(-0.26, BALL_RADIUS - tz)
			env = {
				"dx_min": -0.35, "dx_max": 0.35,
				"dy_min": -0.25, "dy_max": 0.25,
				"dz_min": dz_down, "dz_max": 0.42,
				"z_min": BALL_RADIUS, "z_max": 0.88,
				"label": "Low Block",
			}
		elif tz > 1.85:
			# High overhead leap / lob miss reach ("за шиворот").
			env = {
				"dx_min": -0.55, "dx_max": 0.55,
				"dy_min": -0.30, "dy_max": 0.30,
				"dz_min": -0.45, "dz_max": 0.35,
				"z_min": 1.85, "z_max": 3.45,
				"label": "High Reach / Lob",
			}
		else:
			# Mid/high diving save: wide upward reach for top-corner top-hand saves.
			env = {
				"dx_min": -0.40, "dx_max": 0.40,
				"dy_min": -0.28, "dy_max": 0.28,
				"dz_min": -0.38, "dz_max": 0.62,
				"z_min": 0.45, "z_max": 2.35,
				"label": "Diving Save",
			}
	return env


static func evaluate_envelope(clip: GpfAnimClip, target_ball_pos: Vector3) -> Dictionary:
	var env := compute_clip_envelope(clip)
	if clip == null or clip.touch_frame < 0:
		return {"clamped": target_ball_pos, "outside": false, "hint": "", "env": env}
	var base := clip.touch_pos
	var off := target_ball_pos - base
	var cx := clampf(off.x, float(env["dx_min"]), float(env["dx_max"]))
	var cy := clampf(off.y, float(env["dy_min"]), float(env["dy_max"]))
	var cz := clampf(off.z, float(env["dz_min"]), float(env["dz_max"]))
	var clamped := Vector3(base.x + cx, base.y + cy, clampf(base.z + cz, float(env["z_min"]), float(env["z_max"])))
	var outside := (clamped - target_ball_pos).length() > 0.015
	var hint := ""
	if outside:
		if target_ball_pos.z < float(env["z_min"]) - 0.01:
			hint = "Too low for %s -> switch clip (catch_middle/scoop/block)" % String(env["label"])
		elif target_ball_pos.z > float(env["z_max"]) + 0.01:
			hint = "Too high for %s -> switch clip (catch_top_jump/diving_save_9)" % String(env["label"])
		else:
			hint = "Outside %s lateral zone -> switch clip" % String(env["label"])
	return {"clamped": clamped, "outside": outside, "hint": hint, "env": env}


# Computes global transforms (in raw GPF space) for all 14 bones plus both palms.
static func compute_fk(pose: Dictionary) -> Dictionary:
	var globals := {}
	for bone_name in GpfAnimClip.BONE_NAMES:
		var entry: Dictionary = pose[bone_name]
		var local_tf := Transform3D(Basis(entry["rot"]), entry["pos"])
		var parent_name: String = GpfAnimClip.BONE_PARENTS[bone_name]
		if parent_name.is_empty():
			globals[bone_name] = local_tf
		else:
			globals[bone_name] = (globals[parent_name] as Transform3D) * local_tf
	globals["left_palm"] = (globals["left_elbow"] as Transform3D) * Transform3D(Basis.IDENTITY, LEFT_PALM_LOCAL)
	globals["right_palm"] = (globals["right_elbow"] as Transform3D) * Transform3D(Basis.IDENTITY, RIGHT_PALM_LOCAL)
	return globals


# Computes organic per-arm weights and label for the target ball position at touch_frame.
# Returns { "weights": {"left": float, "right": float}, "primary": String, "arms": Array[String], "label": String, "zone": int }
func resolve_arm_plan(clip: GpfAnimClip, target_ball_pos: Vector3) -> Dictionary:
	var weights := {"left": 0.0, "right": 0.0}
	var arms: Array[String] = []

	if arm_mode == ArmMode.LEFT:
		weights["left"] = 1.0
		arms.append("left")
		return {"weights": weights, "primary": "left", "arms": arms, "label": "LEFT (manual)", "zone": 3, "primary_stretch": _measure_arm_stretch(clip, "left", target_ball_pos), "used_top_hand": false}
	if arm_mode == ArmMode.RIGHT:
		weights["right"] = 1.0
		arms.append("right")
		return {"weights": weights, "primary": "right", "arms": arms, "label": "RIGHT (manual)", "zone": 3, "primary_stretch": _measure_arm_stretch(clip, "right", target_ball_pos), "used_top_hand": false}
	if arm_mode == ArmMode.BOTH:
		weights["left"] = 1.0
		weights["right"] = 1.0
		arms.append("left")
		arms.append("right")
		var lbl := "BOTH (catch)" if (clip != null and clip.is_holdball()) else "BOTH (manual parry)"
		var st_both := minf(_measure_arm_stretch(clip, "left", target_ball_pos), _measure_arm_stretch(clip, "right", target_ball_pos))
		return {"weights": weights, "primary": "left", "arms": arms, "label": lbl, "zone": 1, "primary_stretch": st_both, "used_top_hand": false}

	if clip == null or clip.touch_frame < 0:
		weights["right"] = 1.0
		arms.append("right")
		return {"weights": weights, "primary": "right", "arms": arms, "label": "RIGHT", "zone": 3, "primary_stretch": 0.85, "used_top_hand": false}

	if clip.is_holdball():
		weights["left"] = 1.0
		weights["right"] = 1.0
		arms.append("left")
		arms.append("right")
		var st_c := minf(_measure_arm_stretch(clip, "left", target_ball_pos), _measure_arm_stretch(clip, "right", target_ball_pos))
		return {"weights": weights, "primary": "right", "arms": arms, "label": "BOTH (CATCH)", "zone": 1, "primary_stretch": st_c, "used_top_hand": false}

	var touch_pose := clip.sample_pose(float(clip.touch_frame))
	var fk := compute_fk(touch_pose)
	var sh_l: Vector3 = (fk["left_shoulder"] as Transform3D).origin
	var sh_r: Vector3 = (fk["right_shoulder"] as Transform3D).origin
	var pl_l: Vector3 = (fk["left_palm"] as Transform3D).origin
	var pl_r: Vector3 = (fk["right_palm"] as Transform3D).origin

	# Surface reach distance required from each shoulder to the ball surface.
	var d_sh_l := maxf(0.0, (target_ball_pos - sh_l).length() - BALL_RADIUS)
	var d_sh_r := maxf(0.0, (target_ball_pos - sh_r).length() - BALL_RADIUS)
	var d_pl_l := (target_ball_pos - pl_l).length()
	var d_pl_r := (target_ball_pos - pl_r).length()

	# Pick primary (leading) arm: apply real-world "top hand" rule ONLY on genuinely high side-dives
	# (not on low ground blocks where mid_sh_z is ~0.25m and both hands should form a 2-hand wall!).
	var mid_sh_z := 0.5 * (sh_l.z + sh_r.z)
	var shoulder_tilt := absf(sh_l.z - sh_r.z)
	var is_high_dive := top_hand_rule and target_ball_pos.z >= 1.15 and shoulder_tilt > 0.12 and target_ball_pos.z > mid_sh_z + 0.14
	var primary := "left"
	var used_top_hand := false

	if is_high_dive:
		var top_side := "left" if sh_l.z > sh_r.z else "right"
		var top_d := d_sh_l if top_side == "left" else d_sh_r
		var bot_d := d_sh_r if top_side == "left" else d_sh_l
		# Prefer top hand unless the bottom hand is dramatically closer (> 32 cm).
		if top_d <= bot_d + 0.32:
			primary = top_side
			used_top_hand = true
		else:
			primary = "right" if top_side == "left" else "left"
	else:
		# Low / upright / compact-block save: pick the shoulder/palm naturally closer to target.
		var score_l := d_sh_l * 0.75 + d_pl_l * 0.25
		var score_r := d_sh_r * 0.75 + d_pl_r * 0.25
		primary = "left" if score_l <= score_r else "right"

	var secondary := "right" if primary == "left" else "left"
	var d_prim := d_sh_l if primary == "left" else d_sh_r
	var d_sec := d_sh_r if secondary == "right" else d_sh_l
	var upper_sh_z := maxf(sh_l.z, sh_r.z)

	# 3-Zone reach transition:
	# - On high top-corner stretches (used_top_hand, Z >= 1.45m), release the lower arm earlier into
	#   a dramatic pure one-handed top-hand save.
	# - On low/mid saves & compact blocks, keep a generous two-handed parry corridor so both gloves
	#   form a solid wall together instead of snapping directly from lower hand to upper hand.
	var high_corner_penalty := 0.0
	if used_top_hand:
		high_corner_penalty = clampf((target_ball_pos.z - upper_sh_z) * 0.45, 0.0, 0.22)
	var effective_d_sec := d_sec + high_corner_penalty

	var raw_palm_close := (pl_l - pl_r).length() <= 0.45
	var zone1_limit := (MAX_ARM_REACH - 0.04) if used_top_hand else (MAX_ARM_REACH + (0.10 if raw_palm_close else 0.05))
	var zone2_limit := (MAX_ARM_REACH + 0.14) if used_top_hand else (zone1_limit + 0.18)

	var sec_w := 0.0
	var zone := 3
	var label := ""

	# If even the leading arm is already at full stretch (>= 95% of MAX_ARM_REACH) on a high dive,
	# commit to a dramatic single-hand top-hand tip instead of forcing the lower arm up.
	var extreme_top_stretch := used_top_hand and d_prim >= MAX_ARM_REACH * 0.95

	if not extreme_top_stretch and effective_d_sec <= zone1_limit:
		# Zone 1: Both hands comfortably reach -> firm two-handed parry shield!
		sec_w = 1.0
		zone = 1
		label = "BOTH (2-HAND PARRY)"
	elif not extreme_top_stretch and effective_d_sec <= zone2_limit:
		# Zone 2: Leading hand 100%, secondary hand follows on backup with smooth decay.
		var u := (effective_d_sec - zone1_limit) / maxf(0.01, zone2_limit - zone1_limit)
		sec_w = (1.0 - u) * (1.0 - u) * 0.65
		zone = 2
		var tag := " TOP" if used_top_hand else ""
		label = "%s%s + %s %d%%" % [primary.to_upper(), tag, secondary, int(roundf(sec_w * 100.0))]
	else:
		# Zone 3: Full-stretch single-hand save!
		sec_w = 0.0
		zone = 3
		label = "%s (TOP HAND)" % primary.to_upper() if used_top_hand else "%s (1-HAND)" % primary.to_upper()

	weights[primary] = 1.0
	arms.append(primary)
	if sec_w > 0.04:
		weights[secondary] = sec_w
		arms.append(secondary)

	return {
		"weights": weights,
		"primary": primary,
		"arms": arms,
		"label": label,
		"zone": zone,
		"primary_stretch": d_prim / MAX_ARM_REACH,
		"used_top_hand": used_top_hand,
	}


func _measure_arm_stretch(clip: GpfAnimClip, side: String, target_ball_pos: Vector3) -> float:
	if clip == null or clip.touch_frame < 0:
		return 0.85
	var fk := compute_fk(clip.sample_pose(float(clip.touch_frame)))
	var sh: Vector3 = (fk[side + "_shoulder"] as Transform3D).origin
	return maxf(0.0, (target_ball_pos - sh).length() - BALL_RADIUS) / MAX_ARM_REACH


func temporal_weight(frame_f: float, touch_frame: int, is_holdball: bool) -> float:
	if touch_frame < 0:
		return 0.0
	var tf := float(touch_frame)
	if frame_f < tf:
		var dt := tf - frame_f
		if dt >= lead_frames or lead_frames <= 0.001:
			return 0.0
		var u := 1.0 - (dt / lead_frames)
		return 0.5 - 0.5 * cos(PI * u)
	else:
		var dt := frame_f - tf
		if is_holdball and hold_after_catch:
			if dt >= trail_frames * 2.0 or trail_frames <= 0.001:
				return 0.0
			var u := 1.0 - (dt / (trail_frames * 2.0))
			return 0.5 - 0.5 * cos(PI * u)
		if dt >= trail_frames or trail_frames <= 0.001:
			return 0.0
		var u := 1.0 - (dt / trail_frames)
		return 0.5 - 0.5 * cos(PI * u)


# Solves IK in-place on a cloned pose dictionary and returns { "pose": Dictionary, "stats": Dictionary }.
func solve(clip: GpfAnimClip, frame_f: float, target_ball_pos: Vector3) -> Dictionary:
	var safe_ball := Vector3(target_ball_pos.x, target_ball_pos.y, maxf(BALL_RADIUS, target_ball_pos.z))
	var env_eval := evaluate_envelope(clip, safe_ball)
	var solve_target: Vector3 = env_eval["clamped"] if (respect_clip_envelope and clip != null and clip.touch_frame >= 0) else safe_ball

	var raw_pose := clip.sample_pose(frame_f)
	var raw_fk := compute_fk(raw_pose)
	var plan := resolve_arm_plan(clip, solve_target)
	var active_arms: Array[String] = plan["arms"]
	var arm_weights: Dictionary = plan["weights"]
	var primary_arm: String = plan["primary"]
	var w := temporal_weight(frame_f, clip.touch_frame, clip.is_holdball()) * clampf(ik_strength, 0.0, 1.0)

	var pose := _clone_pose(raw_pose)
	var stats := {
		"ik_weight": w if enabled else 0.0,
		"active_arms": String(plan["label"]),
		"arms_list": active_arms,
		"primary_arm": primary_arm,
		"ik_zone": int(plan["zone"]),
		"primary_stretch": float(plan.get("primary_stretch", 0.85)),
		"used_top_hand": bool(plan.get("used_top_hand", false)),
		"outside_envelope": bool(env_eval["outside"]),
		"envelope_hint": String(env_eval["hint"]),
		"left_palm_raw": (raw_fk["left_palm"] as Transform3D).origin,
		"right_palm_raw": (raw_fk["right_palm"] as Transform3D).origin,
		"left_elbow_raw": (raw_fk["left_elbow"] as Transform3D).origin,
		"right_elbow_raw": (raw_fk["right_elbow"] as Transform3D).origin,
		"left_shoulder_raw": (raw_fk["left_shoulder"] as Transform3D).origin,
		"right_shoulder_raw": (raw_fk["right_shoulder"] as Transform3D).origin,
		"gap_raw": _measure_gap(raw_fk, active_arms, safe_ball),
		"gap_ik": _measure_gap(raw_fk, active_arms, safe_ball),
		"torso_delta_deg": 0.0,
		"shoulder_delta_deg": 0.0,
		"elbow_delta_deg": 0.0,
		"body_boost_m": 0.0,
		"left_palm_ik": (raw_fk["left_palm"] as Transform3D).origin,
		"right_palm_ik": (raw_fk["right_palm"] as Transform3D).origin,
	}

	var is_dist := clip != null and clip.is_distribution()
	if enabled and not is_dist and w > 1e-4 and clip.touch_frame >= 0:
		var touch_pose := clip.sample_pose(float(clip.touch_frame))
		var touch_fk := compute_fk(touch_pose)
		var arm_targets := _compute_arm_targets(raw_fk, touch_fk, active_arms, arm_weights, primary_arm, solve_target, clip.is_holdball())

		# Step 1: Optional subtle body reach boost driven by the primary reaching arm.
		# Never let downward boost push boots below the turf (especially on standing catches!).
		if body_reach_boost > 0.001:
			var primary_only: Array[String] = [primary_arm]
			var excess := _compute_reach_excess(raw_fk, primary_only, arm_targets)
			if excess.length() > 0.01:
				var boost := excess.limit_length(body_reach_boost) * w
				if boost.z < 0.0:
					var min_sole_z := _measure_min_sole_z(raw_fk)
					var body_z := (raw_fk["body"] as Transform3D).origin.z
					if min_sole_z <= 0.06 and body_z > 0.62:
						# Standing grounded pose: bend torso/arms down, never sink boots into grass.
						boost.z = 0.0
					else:
						boost.z = maxf(boost.z, -maxf(0.0, min_sole_z))
				var root_pos: Vector3 = pose["player"]["pos"]
				pose["player"]["pos"] = root_pos + boost
				stats["body_boost_m"] = boost.length()

		# Step 2: Subtle torso (`middle`) follow toward weighted reach center.
		if torso_follow > 0.001:
			var fk_pre := compute_fk(pose)
			var middle_tf: Transform3D = fk_pre["middle"]
			var body_tf: Transform3D = fk_pre["body"]
			var raw_center := Vector3.ZERO
			var desired_center := Vector3.ZERO
			var w_sum := 0.0
			for side in active_arms:
				var sw := float(arm_weights.get(side, 1.0))
				raw_center += (fk_pre[side + "_palm"] as Transform3D).origin * sw
				desired_center += (arm_targets[side] as Vector3) * sw
				w_sum += sw
			if w_sum > 1e-4:
				raw_center /= w_sum
				desired_center /= w_sum
				var v_from := raw_center - middle_tf.origin
				var v_to := desired_center - middle_tf.origin
				if v_from.length() > 0.15 and v_to.length() > 0.15:
					var world_delta := _shortest_arc(v_from.normalized(), v_to.normalized())
					var axis := world_delta.get_axis()
					var angle := world_delta.get_angle()
					var clamped_angle := minf(angle * torso_follow * w, deg_to_rad(max_torso_deg))
					if clamped_angle > 1e-4 and axis.length_squared() > 0.5:
						var world_rot := Quaternion(axis.normalized(), clamped_angle)
						var new_middle_world := (world_rot * middle_tf.basis.get_rotation_quaternion()).normalized()
						var body_rot := body_tf.basis.get_rotation_quaternion().normalized()
						pose["middle"]["rot"] = (body_rot.inverse() * new_middle_world).normalized()
						stats["torso_delta_deg"] = rad_to_deg(clamped_angle)

		# Step 3: Analytical 2-bone IK per active arm (scaled by its zone weight).
		var max_sh_deg := 0.0
		var max_el_deg := 0.0
		for side in active_arms:
			var side_w := w * float(arm_weights.get(side, 1.0))
			if side_w <= 1e-4:
				continue
			var fk_now := compute_fk(pose)
			var arm_res := _solve_single_arm(pose, fk_now, side, arm_targets[side], side_w)
			max_sh_deg = maxf(max_sh_deg, float(arm_res["shoulder_delta_deg"]))
			max_el_deg = maxf(max_el_deg, float(arm_res["elbow_delta_deg"]))
		stats["shoulder_delta_deg"] = max_sh_deg
		stats["elbow_delta_deg"] = max_el_deg

	# Step 4: Continuous grip clearance so gloves ALWAYS wrap outside the 22cm ball
	# (post-catch on catches, AND pre-release two-hand hold on distribution throws/rolls).
	if enabled and clip.is_holdball() and clip.touch_frame >= 0 and frame_f >= float(clip.touch_frame):
		_apply_post_catch_grip(pose, clip, frame_f)
	elif enabled and is_dist and clip.touch_frame >= 0:
		var hold_end := float(clip.drop_frame()) if clip.is_drop_kick() else float(clip.touch_frame)
		if frame_f < hold_end:
			var fk_dist := compute_fk(pose)
			var pd_dist := ((fk_dist["left_palm"] as Transform3D).origin - (fk_dist["right_palm"] as Transform3D).origin).length()
			var u_dist := clampf((0.36 - pd_dist) / 0.11, 0.0, 1.0)
			var dist_ramp := u_dist * u_dist * (3.0 - 2.0 * u_dist)
			if dist_ramp > 0.01:
				_apply_post_catch_grip(pose, clip, float(clip.touch_frame), dist_ramp)

	# Step 5: Strict ground floor clamp for BOTH palms & elbows on EVERY frame (never sink into turf!).
	if enforce_ground_floor:
		_enforce_arm_ground_floor(pose)

	var final_fk := compute_fk(pose)
	stats["left_palm_ik"] = (final_fk["left_palm"] as Transform3D).origin
	stats["right_palm_ik"] = (final_fk["right_palm"] as Transform3D).origin
	stats["left_elbow_tf"] = final_fk["left_elbow"]
	stats["right_elbow_tf"] = final_fk["right_elbow"]
	stats["gap_ik"] = _measure_gap(final_fk, active_arms, safe_ball)
	return {"pose": pose, "stats": stats}


# Live-match solver: operates directly on a runtime skeleton pose dictionary (no GpfAnimClip
# needed) so both original GPF clips and new Mixamo clips get identical 3-zone IK, grip clearance,
# and ground-floor clamping in live matches and goal replays.
func solve_live_deflect(
	raw_pose: Dictionary,
	frame_f: float,
	touch_frame: int,
	is_holdball: bool,
	target_ball_pos: Vector3,
	reach_gate: float = 1.0,
	has_ball: bool = false
) -> Dictionary:
	var pose := _clone_pose(raw_pose)
	var raw_fk := compute_fk(raw_pose)
	var safe_ball := Vector3(target_ball_pos.x, target_ball_pos.y, maxf(BALL_RADIUS, target_ball_pos.z))
	var plan := _resolve_live_arm_plan(raw_fk, safe_ball, is_holdball)
	var active_arms: Array[String] = plan["arms"]
	var arm_weights: Dictionary = plan["weights"]
	var primary_arm: String = plan["primary"]
	var w := temporal_weight(frame_f, touch_frame, is_holdball) * clampf(ik_strength, 0.0, 1.0) * clampf(reach_gate, 0.0, 1.0)

	if enabled and w > 1e-4 and touch_frame >= 0:
		var arm_targets := _compute_arm_targets(raw_fk, raw_fk, active_arms, arm_weights, primary_arm, safe_ball, is_holdball)

		if torso_follow > 0.001:
			var fk_pre := compute_fk(pose)
			var middle_tf: Transform3D = fk_pre["middle"]
			var body_tf: Transform3D = fk_pre["body"]
			var raw_center := Vector3.ZERO
			var desired_center := Vector3.ZERO
			var w_sum := 0.0
			for side in active_arms:
				var sw := float(arm_weights.get(side, 1.0))
				raw_center += (fk_pre[side + "_palm"] as Transform3D).origin * sw
				desired_center += (arm_targets[side] as Vector3) * sw
				w_sum += sw
			if w_sum > 1e-4:
				raw_center /= w_sum
				desired_center /= w_sum
				var v_from := raw_center - middle_tf.origin
				var v_to := desired_center - middle_tf.origin
				if v_from.length() > 0.15 and v_to.length() > 0.15:
					var world_delta := _shortest_arc(v_from.normalized(), v_to.normalized())
					var axis := world_delta.get_axis()
					var angle := world_delta.get_angle()
					var clamped_angle := minf(angle * torso_follow * w, deg_to_rad(max_torso_deg))
					if clamped_angle > 1e-4 and axis.length_squared() > 0.5:
						var world_rot := Quaternion(axis.normalized(), clamped_angle)
						var new_middle_world := (world_rot * middle_tf.basis.get_rotation_quaternion()).normalized()
						var body_rot := body_tf.basis.get_rotation_quaternion().normalized()
						pose["middle"]["rot"] = (body_rot.inverse() * new_middle_world).normalized()

		for side in active_arms:
			var side_w := w * float(arm_weights.get(side, 1.0))
			if side_w <= 1e-4:
				continue
			_solve_single_arm(pose, compute_fk(pose), side, arm_targets[side], side_w)

	if enabled and (has_ball or (is_holdball and touch_frame >= 0 and frame_f >= float(touch_frame))):
		_apply_live_grip_spread(pose, 1.0)

	if enforce_ground_floor:
		_enforce_arm_ground_floor(pose)

	var final_fk := compute_fk(pose)
	return {
		"pose": pose,
		"fk": final_fk,
		"ik_weight": w if enabled else 0.0,
		"arms_list": active_arms,
		"arm_weights": arm_weights,
		"primary_arm": primary_arm,
		"ik_zone": int(plan["zone"]),
	}


# Mid-air / reflex trailing-leg 2-bone Foot Save IK: extends the closer leg so the boot
# intercepts low/mid balls passing behind a diving keeper's torso (e.g., penalty leg-saves).
func solve_live_foot_save(
	raw_pose: Dictionary,
	frame_f: float,
	impact_frame: int,
	target_ball_pos: Vector3
) -> Dictionary:
	var pose := _clone_pose(raw_pose)
	var fk := compute_fk(pose)
	var out := {"pose": pose, "active": false, "side": "", "weight": 0.0}
	if not enabled or impact_frame < 0 or target_ball_pos.z > 1.28:
		return out

	var safe_ball := Vector3(target_ball_pos.x, target_ball_pos.y, maxf(BALL_RADIUS, target_ball_pos.z))

	# Temporal bell around impact_frame: 140ms lead-in, 50ms hold, 180ms smooth return.
	var tw := 0.0
	var dt := frame_f - float(impact_frame)
	if dt < -14.0 or dt > 22.0:
		return out
	if dt < 0.0:
		var u := clampf((dt + 14.0) / 14.0, 0.0, 1.0)
		tw = u * u * (3.0 - 2.0 * u)
	elif dt <= 5.0:
		tw = 1.0
	else:
		var u := clampf(1.0 - (dt - 5.0) / 17.0, 0.0, 1.0)
		tw = u * u * (3.0 - 2.0 * u)
	if tw <= 0.01:
		return out

	# Pick the leg whose boot/ankle is naturally closer to the ball within anatomical reach.
	var best_side := ""
	var best_dist := 999.0
	var best_gate := 0.0
	for side_raw in ["left", "right"]:
		var side := String(side_raw)
		var th_pos: Vector3 = (fk[side + "_thigh"] as Transform3D).origin
		var an_tf: Transform3D = fk[side + "_ankle"]
		var boot_pos: Vector3 = an_tf * Vector3(0.0, -0.06, -0.06)
		var hip_d := (safe_ball - th_pos).length()
		var boot_d := (safe_ball - boot_pos).length()
		if hip_d <= 1.18 and boot_d <= 0.92 and boot_d < best_dist:
			var g_boot := clampf((0.92 - boot_d) / 0.28, 0.0, 1.0)
			var g_hip := clampf((1.18 - hip_d) / 0.22, 0.0, 1.0)
			best_dist = boot_d
			best_side = side
			best_gate = g_boot * g_hip

	var w := tw * best_gate * clampf(ik_strength, 0.0, 1.0)
	if best_side.is_empty() or w <= 0.02:
		return out

	_solve_single_leg(pose, fk, best_side, safe_ball, w)
	out["pose"] = pose
	out["active"] = true
	out["side"] = best_side
	out["weight"] = w
	return out


func _solve_single_leg(pose: Dictionary, fk: Dictionary, side: String, target_ball: Vector3, weight: float) -> void:
	var th_name := side + "_thigh"
	var kn_name := side + "_knee"
	var an_name := side + "_ankle"
	var kn_local: Vector3 = GpfAnimClip.BONE_OFFSETS[kn_name]
	var an_local: Vector3 = GpfAnimClip.BONE_OFFSETS[an_name]

	var body_tf: Transform3D = fk["body"]
	var th_tf: Transform3D = fk[th_name]
	var kn_tf: Transform3D = fk[kn_name]
	var an_tf: Transform3D = fk[an_name]

	var th_pos := th_tf.origin
	var kn_pos := kn_tf.origin
	var an_pos := an_tf.origin

	# Aim ankle slightly short of ball center so the boot instep/sole contacts the ball surface cleanly.
	var to_ball := target_ball - th_pos
	var ball_dist := to_ball.length()
	if ball_dist < 0.12:
		return
	var target_ankle := target_ball - (to_ball / ball_dist) * (BALL_RADIUS + 0.055)
	target_ankle.z = maxf(0.08, target_ankle.z)

	var l1 := kn_local.length()
	var l2 := an_local.length()
	var to_target := target_ankle - th_pos
	var raw_dist := to_target.length()
	if raw_dist < 1e-4:
		return

	var dir_t := to_target / raw_dist
	var min_rad := deg_to_rad(4.0)
	var max_rad := deg_to_rad(130.0)
	var d_max := sqrt(l1 * l1 + l2 * l2 + 2.0 * l1 * l2 * cos(min_rad))
	var d_min := sqrt(maxf(0.01, l1 * l1 + l2 * l2 + 2.0 * l1 * l2 * cos(max_rad)))
	var d := clampf(raw_dist, d_min, d_max)

	var cos_alpha := clampf((l1 * l1 + d * d - l2 * l2) / (2.0 * l1 * d), -1.0, 1.0)
	var alpha := acos(cos_alpha)

	# Knee bends backward (+Y), so the kneecap pole sticks forward (-Y in local thigh space).
	var anim_upper := (kn_pos - th_pos).normalized()
	var anim_lower := (an_pos - kn_pos).normalized()
	var knee_out := anim_upper - anim_lower
	var pole := knee_out - dir_t * knee_out.dot(dir_t)
	if knee_out.length_squared() < 0.02 or pole.length_squared() < 1e-4:
		var nat_pole := th_tf.basis * Vector3(0.0, -1.0, 0.0)
		pole = nat_pole - dir_t * nat_pole.dot(dir_t)
	if pole.length_squared() < 1e-4:
		pole = Vector3(0.0, 0.0, 1.0) - dir_t * dir_t.z
	if pole.length_squared() < 1e-4:
		pole = Vector3(1.0, 0.0, 0.0)
	pole = pole.normalized()

	var desired_upper := (dir_t * cos(alpha) + pole * sin(alpha)).normalized()
	var desired_kn := th_pos + desired_upper * l1
	if enforce_ground_floor and desired_kn.z < 0.06:
		var up_pole := Vector3(0.0, 0.0, 1.0) - dir_t * dir_t.z
		if up_pole.length_squared() > 1e-4:
			pole = pole.lerp(up_pole.normalized(), 0.75).normalized()
			desired_upper = (dir_t * cos(alpha) + pole * sin(alpha)).normalized()
			desired_kn = th_pos + desired_upper * l1
	var desired_lower := (th_pos + dir_t * d - desired_kn).normalized()

	# Rotate thigh toward desired_upper (clamped to <= 68 deg so hips never break anatomically).
	var th_delta := _shortest_arc(anim_upper, desired_upper)
	var th_axis := th_delta.get_axis()
	var th_angle := minf(th_delta.get_angle(), deg_to_rad(68.0)) * weight
	var th_rot_world := th_tf.basis.get_rotation_quaternion().normalized()
	if th_angle > 1e-4 and th_axis.length_squared() > 0.5:
		th_rot_world = (Quaternion(th_axis.normalized(), th_angle) * th_rot_world).normalized()

	# Align thigh twist so knee's +X hinge axis matches the bend plane.
	var bend_normal := desired_upper.cross(desired_lower)
	if bend_normal.length_squared() > 1e-4:
		bend_normal = bend_normal.normalized()
		var cur_x := th_rot_world * Vector3(1.0, 0.0, 0.0)
		var proj_cur := cur_x - desired_upper * cur_x.dot(desired_upper)
		var proj_des := bend_normal - desired_upper * bend_normal.dot(desired_upper)
		if proj_cur.length_squared() > 1e-4 and proj_des.length_squared() > 1e-4:
			var tw_q := _shortest_arc(proj_cur.normalized(), proj_des.normalized())
			var tw_ang := clampf(tw_q.get_angle(), 0.0, deg_to_rad(40.0)) * weight
			if tw_ang > 1e-4 and tw_q.get_axis().length_squared() > 0.5:
				th_rot_world = (Quaternion(tw_q.get_axis().normalized(), tw_ang) * th_rot_world).normalized()

	var body_rot := body_tf.basis.get_rotation_quaternion().normalized()
	pose[th_name]["rot"] = (body_rot.inverse() * th_rot_world).normalized()

	# Solve knee hinge rotation (+X bends shin backward +Y).
	var new_th_tf := Transform3D(Basis(th_rot_world), th_pos)
	var new_kn_pos := new_th_tf * kn_local
	var to_target_kn := target_ankle - new_kn_pos
	if to_target_kn.length_squared() > 1e-5:
		var target_in_th := (th_rot_world.inverse() * to_target_kn.normalized()).normalized()
		var hinge := clampf(atan2(target_in_th.y, -target_in_th.z), min_rad, max_rad)
		var hinge_q := Quaternion(Vector3(1.0, 0.0, 0.0), hinge)
		var anim_kn_q: Quaternion = pose[kn_name]["rot"]
		if anim_kn_q.dot(hinge_q) < 0.0:
			hinge_q = -hinge_q
		pose[kn_name]["rot"] = anim_kn_q.slerp(hinge_q, weight).normalized()


func apply_live_grip_and_floor(raw_pose: Dictionary, apply_grip: bool = true, target_grip_dist: float = -1.0) -> Dictionary:
	var pose := _clone_pose(raw_pose)
	if enabled and apply_grip:
		var fk := compute_fk(pose)
		var pd := ((fk["left_palm"] as Transform3D).origin - (fk["right_palm"] as Transform3D).origin).length()
		if target_grip_dist > 0.0:
			# Exact two-hand ball wrap: both spreads palms that clip into the ball AND gently draws
			# overly-wide palms inward to snug latex contact (fades smoothly to 0 as hands separate for a throw).
			var u_two := clampf((target_grip_dist + 0.16 - pd) / 0.10, 0.0, 1.0)
			var w_two := u_two * u_two * (3.0 - 2.0 * u_two)
			if w_two > 0.01:
				_apply_live_grip_exact(pose, target_grip_dist, w_two)
		else:
			var u := clampf((0.36 - pd) / 0.11, 0.0, 1.0)
			var ramp := u * u * (3.0 - 2.0 * u)
			if ramp > 0.01:
				_apply_live_grip_spread(pose, ramp)
	if enforce_ground_floor:
		_enforce_arm_ground_floor(pose)
	return {"pose": pose, "fk": compute_fk(pose)}


func _resolve_live_arm_plan(fk: Dictionary, target_ball_pos: Vector3, is_holdball: bool) -> Dictionary:
	var weights := {"left": 0.0, "right": 0.0}
	var arms: Array[String] = []
	if arm_mode == ArmMode.LEFT:
		weights["left"] = 1.0
		arms.append("left")
		return {"weights": weights, "primary": "left", "arms": arms, "zone": 3}
	if arm_mode == ArmMode.RIGHT:
		weights["right"] = 1.0
		arms.append("right")
		return {"weights": weights, "primary": "right", "arms": arms, "zone": 3}
	if arm_mode == ArmMode.BOTH or is_holdball:
		weights["left"] = 1.0
		weights["right"] = 1.0
		arms.append("left")
		arms.append("right")
		return {"weights": weights, "primary": "right", "arms": arms, "zone": 1}

	var sh_l: Vector3 = (fk["left_shoulder"] as Transform3D).origin
	var sh_r: Vector3 = (fk["right_shoulder"] as Transform3D).origin
	var pl_l: Vector3 = (fk["left_palm"] as Transform3D).origin
	var pl_r: Vector3 = (fk["right_palm"] as Transform3D).origin
	var d_sh_l := maxf(0.0, (target_ball_pos - sh_l).length() - BALL_RADIUS)
	var d_sh_r := maxf(0.0, (target_ball_pos - sh_r).length() - BALL_RADIUS)
	var d_pl_l := (target_ball_pos - pl_l).length()
	var d_pl_r := (target_ball_pos - pl_r).length()

	var mid_sh_z := 0.5 * (sh_l.z + sh_r.z)
	var shoulder_tilt := absf(sh_l.z - sh_r.z)
	var is_high_dive := top_hand_rule and target_ball_pos.z >= 1.15 and shoulder_tilt > 0.12 and target_ball_pos.z > mid_sh_z + 0.14
	var primary := "left"
	var used_top_hand := false
	if is_high_dive:
		var top_side := "left" if sh_l.z > sh_r.z else "right"
		var top_d := d_sh_l if top_side == "left" else d_sh_r
		var bot_d := d_sh_r if top_side == "left" else d_sh_l
		if top_d <= bot_d + 0.32:
			primary = top_side
			used_top_hand = true
		else:
			primary = "right" if top_side == "left" else "left"
	else:
		var score_l := d_sh_l * 0.75 + d_pl_l * 0.25
		var score_r := d_sh_r * 0.75 + d_pl_r * 0.25
		primary = "left" if score_l <= score_r else "right"

	var secondary := "right" if primary == "left" else "left"
	var d_prim := d_sh_l if primary == "left" else d_sh_r
	var d_sec := d_sh_r if secondary == "right" else d_sh_l
	var upper_sh_z := maxf(sh_l.z, sh_r.z)
	var high_corner_penalty := clampf((target_ball_pos.z - upper_sh_z) * 0.45, 0.0, 0.22) if used_top_hand else 0.0
	var effective_d_sec := d_sec + high_corner_penalty
	var raw_palm_close := (pl_l - pl_r).length() <= 0.45
	var zone1_limit := (MAX_ARM_REACH - 0.04) if used_top_hand else (MAX_ARM_REACH + (0.10 if raw_palm_close else 0.05))
	var zone2_limit := (MAX_ARM_REACH + 0.14) if used_top_hand else (zone1_limit + 0.18)
	var extreme_top_stretch := used_top_hand and d_prim >= MAX_ARM_REACH * 0.95

	var sec_w := 0.0
	var zone := 3
	if not extreme_top_stretch and effective_d_sec <= zone1_limit:
		sec_w = 1.0
		zone = 1
	elif not extreme_top_stretch and effective_d_sec <= zone2_limit:
		var u := (effective_d_sec - zone1_limit) / maxf(0.01, zone2_limit - zone1_limit)
		sec_w = (1.0 - u) * (1.0 - u) * 0.65
		zone = 2
	weights[primary] = 1.0
	arms.append(primary)
	if sec_w > 0.04:
		weights[secondary] = sec_w
		arms.append(secondary)
	return {"weights": weights, "primary": primary, "arms": arms, "zone": zone}


func _apply_live_grip_exact(pose: Dictionary, target_dist: float, weight: float) -> void:
	if weight <= 1e-4:
		return
	var fk := compute_fk(pose)
	var p_l: Vector3 = (fk["left_palm"] as Transform3D).origin
	var p_r: Vector3 = (fk["right_palm"] as Transform3D).origin
	var cur_dist := (p_l - p_r).length()
	if absf(cur_dist - target_dist) < 0.004:
		return
	var sh_l: Vector3 = (fk["left_shoulder"] as Transform3D).origin
	var sh_r: Vector3 = (fk["right_shoulder"] as Transform3D).origin
	var sh_horiz := Vector3(sh_l.x - sh_r.x, sh_l.y - sh_r.y, 0.0)
	var sep_dir := sh_horiz.normalized() if sh_horiz.length_squared() > 1e-4 else Vector3(1.0, 0.0, 0.0)
	var mid := (p_l + p_r) * 0.5
	var half_span := target_dist * 0.5
	_solve_single_arm(pose, fk, "left", mid + sep_dir * half_span, weight)
	_solve_single_arm(pose, compute_fk(pose), "right", mid - sep_dir * half_span, weight)


func _apply_live_grip_spread(pose: Dictionary, ramp_weight: float) -> void:
	if ramp_weight <= 1e-4:
		return
	var fk := compute_fk(pose)
	var p_l: Vector3 = (fk["left_palm"] as Transform3D).origin
	var p_r: Vector3 = (fk["right_palm"] as Transform3D).origin
	var diff := p_l - p_r
	var cur_dist := diff.length()
	if cur_dist >= MIN_CATCH_PALM_DIST + 0.055:
		return
	var u_close := clampf((MIN_CATCH_PALM_DIST + 0.055 - cur_dist) / 0.055, 0.0, 1.0)
	var close_fade := u_close * u_close * (3.0 - 2.0 * u_close)
	var sh_l: Vector3 = (fk["left_shoulder"] as Transform3D).origin
	var sh_r: Vector3 = (fk["right_shoulder"] as Transform3D).origin
	var sh_horiz := Vector3(sh_l.x - sh_r.x, sh_l.y - sh_r.y, 0.0)
	var sep_dir := sh_horiz.normalized() if sh_horiz.length_squared() > 1e-4 else Vector3(1.0, 0.0, 0.0)
	var mid := (p_l + p_r) * 0.5
	var half_span := maxf(cur_dist * 0.5, MIN_CATCH_PALM_DIST * 0.5)
	var eff_w := ramp_weight * close_fade
	_solve_single_arm(pose, fk, "left", mid + sep_dir * half_span, eff_w)
	_solve_single_arm(pose, compute_fk(pose), "right", mid - sep_dir * half_span, eff_w)


func _compute_arm_targets(
	raw_fk: Dictionary,
	touch_fk: Dictionary,
	active_arms: Array[String],
	arm_weights: Dictionary,
	primary_arm: String,
	target_ball_pos: Vector3,
	is_catch: bool
) -> Dictionary:
	var targets := {}
	var l_sh: Vector3 = (raw_fk["left_shoulder"] as Transform3D).origin
	var r_sh: Vector3 = (raw_fk["right_shoulder"] as Transform3D).origin
	var sh_mid := (l_sh + r_sh) * 0.5
	var to_body := sh_mid - target_ball_pos
	var body_dir := to_body.normalized() if to_body.length_squared() > 1e-4 else Vector3(0.0, 1.0, 0.0)

	var both_full := active_arms.size() == 2 and float(arm_weights.get("left", 0.0)) >= 0.95 and float(arm_weights.get("right", 0.0)) >= 0.95

	if both_full:
		var sh_axis := (l_sh - r_sh)
		sh_axis = sh_axis.normalized() if sh_axis.length_squared() > 1e-4 else Vector3(1.0, 0.0, 0.0)
		var l_touch: Vector3 = (touch_fk["left_palm"] as Transform3D).origin
		var r_touch: Vector3 = (touch_fk["right_palm"] as Transform3D).origin
		var l_cur: Vector3 = (raw_fk["left_palm"] as Transform3D).origin
		var r_cur: Vector3 = (raw_fk["right_palm"] as Transform3D).origin

		if is_catch:
			# Side wrap cleanly outside the ball surface (radius + glove latex thickness).
			var spread := BALL_RADIUS + PALM_SURFACE_OFFSET
			targets["left"] = target_ball_pos + sh_axis * spread + (l_cur - l_touch)
			targets["right"] = target_ball_pos - sh_axis * spread + (r_cur - r_touch)
		else:
			# Two-handed parry shield: palms rest flush on the outer ball skin, never inside.
			var spread := BALL_RADIUS * 0.85
			var back_off := body_dir * (BALL_RADIUS + PALM_SURFACE_OFFSET)
			targets["left"] = target_ball_pos + back_off + sh_axis * spread + (l_cur - l_touch)
			targets["right"] = target_ball_pos + back_off - sh_axis * spread + (r_cur - r_touch)
	else:
		for side in active_arms:
			var sh_pos: Vector3 = (raw_fk[side + "_shoulder"] as Transform3D).origin
			var palm_cur: Vector3 = (raw_fk[side + "_palm"] as Transform3D).origin
			var palm_touch: Vector3 = (touch_fk[side + "_palm"] as Transform3D).origin
			var to_sh := sh_pos - target_ball_pos
			var surface_dir := to_sh.normalized() if to_sh.length_squared() > 1e-4 else Vector3(0.0, 1.0, 0.0)
			if side == primary_arm:
				var surface_at_touch := target_ball_pos + surface_dir * (BALL_RADIUS + PALM_SURFACE_OFFSET)
				targets[side] = surface_at_touch + (palm_cur - palm_touch)
			else:
				# Zone 2 support hand aims cleanly behind/beside the ball outer surface for backup.
				var support_pt := target_ball_pos + surface_dir * (BALL_RADIUS + PALM_SURFACE_OFFSET + 0.032)
				targets[side] = support_pt + (palm_cur - palm_touch)

	if enforce_ground_floor:
		for k in targets.keys():
			var pt: Vector3 = targets[k]
			pt.z = maxf(MIN_PALM_Z, pt.z)
			targets[k] = pt
	return targets


func _compute_reach_excess(fk: Dictionary, active_arms: Array[String], arm_targets: Dictionary) -> Vector3:
	var best_excess := Vector3.ZERO
	for side in active_arms:
		var sh_pos: Vector3 = (fk[side + "_shoulder"] as Transform3D).origin
		var el_off: Vector3 = GpfAnimClip.BONE_OFFSETS[side + "_elbow"]
		var palm_off: Vector3 = LEFT_PALM_LOCAL if side == "left" else RIGHT_PALM_LOCAL
		var max_reach := (el_off.length() + palm_off.length()) * 0.985
		var to_target := (arm_targets[side] as Vector3) - sh_pos
		var dist := to_target.length()
		if dist > max_reach and dist > 1e-4:
			var ex := to_target.normalized() * (dist - max_reach)
			if ex.length() > best_excess.length():
				best_excess = ex
	return best_excess


func _solve_single_arm(pose: Dictionary, fk: Dictionary, side: String, target_palm: Vector3, weight: float) -> Dictionary:
	var sh_name := side + "_shoulder"
	var el_name := side + "_elbow"
	var palm_local := LEFT_PALM_LOCAL if side == "left" else RIGHT_PALM_LOCAL
	var el_local: Vector3 = GpfAnimClip.BONE_OFFSETS[el_name]

	var middle_tf: Transform3D = fk["middle"]
	var sh_tf: Transform3D = fk[sh_name]
	var el_tf: Transform3D = fk[el_name]
	var palm_tf: Transform3D = fk[side + "_palm"]

	var sh_pos := sh_tf.origin
	var el_pos := el_tf.origin
	var palm_pos := palm_tf.origin

	var l1 := el_local.length()
	var l2 := palm_local.length()
	var to_target := target_palm - sh_pos
	var raw_dist := to_target.length()
	if raw_dist < 1e-4:
		return {"shoulder_delta_deg": 0.0, "elbow_delta_deg": 0.0}

	var dir_t := to_target / raw_dist
	var min_rad := deg_to_rad(clampf(min_elbow_deg, 1.0, 170.0))
	var max_rad := deg_to_rad(clampf(max_elbow_deg, min_elbow_deg + 1.0, 175.0))
	var d_max := sqrt(l1 * l1 + l2 * l2 + 2.0 * l1 * l2 * cos(min_rad))
	var d_min := sqrt(maxf(0.0025, l1 * l1 + l2 * l2 + 2.0 * l1 * l2 * cos(max_rad)))
	var d := clampf(raw_dist, d_min, d_max)

	var cos_alpha := clampf((l1 * l1 + d * d - l2 * l2) / (2.0 * l1 * d), -1.0, 1.0)
	var alpha := acos(cos_alpha)

	# Determine bend plane (pole direction perpendicular to dir_t) from the clip's animated elbow.
	var anim_upper := (el_pos - sh_pos).normalized()
	var anim_fore := (palm_pos - el_pos).normalized()
	var elbow_out := anim_upper - anim_fore
	var pole := elbow_out - dir_t * elbow_out.dot(dir_t)
	if elbow_out.length_squared() < 0.02 or pole.length_squared() < 1e-4:
		var natural_pole := sh_tf.basis * Vector3(0.0, 1.0, 0.0)
		pole = natural_pole - dir_t * natural_pole.dot(dir_t)
	if pole.length_squared() < 1e-4:
		pole = Vector3(0.0, 1.0, 0.0) - dir_t * dir_t.y
	if pole.length_squared() < 1e-4:
		pole = Vector3(1.0, 0.0, 0.0)
	pole = pole.normalized()

	var desired_upper_dir := (dir_t * cos(alpha) + pole * sin(alpha)).normalized()
	var desired_elbow_pos := sh_pos + desired_upper_dir * l1
	if enforce_ground_floor and desired_elbow_pos.z < MIN_ELBOW_Z:
		# Bias bend pole upward so the elbow never dips below the grass surface.
		var up_pole := Vector3(0.0, 0.0, 1.0) - dir_t * dir_t.z
		if up_pole.length_squared() > 1e-4:
			pole = pole.lerp(up_pole.normalized(), 0.75).normalized()
			desired_upper_dir = (dir_t * cos(alpha) + pole * sin(alpha)).normalized()
			desired_elbow_pos = sh_pos + desired_upper_dir * l1
	var desired_fore_dir := (sh_pos + dir_t * d - desired_elbow_pos).normalized()

	# Step 3a: Rotate shoulder from animated upper-arm direction to desired_upper_dir.
	var sh_world_delta := _shortest_arc(anim_upper, desired_upper_dir)
	var sh_axis := sh_world_delta.get_axis()
	var sh_angle := sh_world_delta.get_angle()
	var clamped_sh_angle := minf(sh_angle, deg_to_rad(max_shoulder_deg))
	var applied_sh_angle := clamped_sh_angle * weight
	var sh_rot_world := sh_tf.basis.get_rotation_quaternion().normalized()
	if applied_sh_angle > 1e-4 and sh_axis.length_squared() > 0.5:
		sh_rot_world = (Quaternion(sh_axis.normalized(), applied_sh_angle) * sh_rot_world).normalized()

	# Align shoulder twist so the elbow's local hinge axis (-X) faces the IK bend plane.
	var bend_normal := desired_upper_dir.cross(desired_fore_dir)
	if bend_normal.length_squared() > 1e-4:
		bend_normal = bend_normal.normalized()
		var desired_x := -bend_normal
		var cur_x := sh_rot_world * Vector3(1.0, 0.0, 0.0)
		var proj_cur := cur_x - desired_upper_dir * cur_x.dot(desired_upper_dir)
		var proj_des := desired_x - desired_upper_dir * desired_x.dot(desired_upper_dir)
		if proj_cur.length_squared() > 1e-4 and proj_des.length_squared() > 1e-4:
			var twist_q := _shortest_arc(proj_cur.normalized(), proj_des.normalized())
			var twist_angle := clampf(twist_q.get_angle(), 0.0, deg_to_rad(45.0)) * weight
			if twist_angle > 1e-4 and twist_q.get_axis().length_squared() > 0.5:
				sh_rot_world = (Quaternion(twist_q.get_axis().normalized(), twist_angle) * sh_rot_world).normalized()

	var middle_rot := middle_tf.basis.get_rotation_quaternion().normalized()
	pose[sh_name]["rot"] = (middle_rot.inverse() * sh_rot_world).normalized()

	# Step 3b: Solve elbow rotation using the updated shoulder transform.
	var new_sh_tf := Transform3D(Basis(sh_rot_world), sh_pos)
	var new_el_pos := new_sh_tf * el_local
	var to_target_from_el := target_palm - new_el_pos
	var applied_el_angle := 0.0
	if to_target_from_el.length_squared() > 1e-5:
		var target_dir_in_sh := (sh_rot_world.inverse() * to_target_from_el.normalized()).normalized()
		var rest_fore_dir := palm_local.normalized()
		var full_el_q := _shortest_arc(rest_fore_dir, target_dir_in_sh)

		var anim_el_q: Quaternion = pose[el_name]["rot"]
		var hinge_angle := atan2(-target_dir_in_sh.y, -target_dir_in_sh.z)
		var clamped_hinge := clampf(hinge_angle, min_rad, max_rad)
		var hinge_q := Quaternion(Vector3(1.0, 0.0, 0.0), -clamped_hinge)

		var desired_el_q := hinge_q
		if full_el_q.dot(hinge_q) < 0.0:
			full_el_q = -full_el_q
		desired_el_q = hinge_q.slerp(full_el_q, 0.20).normalized()

		if anim_el_q.dot(desired_el_q) < 0.0:
			desired_el_q = -desired_el_q
		applied_el_angle = anim_el_q.angle_to(desired_el_q) * weight
		pose[el_name]["rot"] = anim_el_q.slerp(desired_el_q, weight).normalized()

	return {
		"shoulder_delta_deg": rad_to_deg(applied_sh_angle),
		"elbow_delta_deg": rad_to_deg(applied_el_angle),
	}


func _apply_post_catch_grip(pose: Dictionary, clip: GpfAnimClip, frame_f: float, scale_w: float = 1.0) -> void:
	var fk := compute_fk(pose)
	var lp: Vector3 = (fk["left_palm"] as Transform3D).origin
	var rp: Vector3 = (fk["right_palm"] as Transform3D).origin
	var cur_dist := (lp - rp).length()
	if cur_dist >= MIN_CATCH_PALM_DIST:
		return
	# Smoothly fade grip correction to 0 as raw palms reach MIN_CATCH_PALM_DIST (zero discontinuity when hands separate!).
	var u_close := clampf((MIN_CATCH_PALM_DIST - cur_dist) / 0.055, 0.0, 1.0)
	var close_fade := u_close * u_close * (3.0 - 2.0 * u_close)
	var l_sh: Vector3 = (fk["left_shoulder"] as Transform3D).origin
	var r_sh: Vector3 = (fk["right_shoulder"] as Transform3D).origin
	# Separate gloves strictly along the horizontal shoulder line (left/right of the ball),
	# never amplifying a small vertical hand offset into an unnatural diagonal grip!
	var sh_horiz := Vector3(l_sh.x - r_sh.x, l_sh.y - r_sh.y, 0.0)
	var sep_axis := sh_horiz.normalized() if sh_horiz.length_squared() > 1e-4 else Vector3(1.0, 0.0, 0.0)
	var mid := (lp + rp) * 0.5
	mid.z = maxf(BALL_RADIUS, mid.z)
	var half_span := MIN_CATCH_PALM_DIST * 0.5
	var t_l := mid + sep_axis * half_span
	var t_r := mid - sep_axis * half_span
	if enforce_ground_floor:
		t_l.z = maxf(MIN_PALM_Z, t_l.z)
		t_r.z = maxf(MIN_PALM_Z, t_r.z)
	var ramp := clampf((frame_f - float(clip.touch_frame) + 4.0) / 6.0, 0.0, 1.0) * clampf(scale_w, 0.0, 1.0) * close_fade
	if ramp <= 0.005:
		return
	_solve_single_arm(pose, compute_fk(pose), "left", t_l, ramp)
	_solve_single_arm(pose, compute_fk(pose), "right", t_r, ramp)


static func _measure_min_sole_z(fk: Dictionary) -> float:
	var min_z := 99.0
	for ankle_raw in ["left_ankle", "right_ankle"]:
		var atf: Transform3D = fk[String(ankle_raw)]
		for pt in [Vector3(0.0, 0.085, -0.090), Vector3(0.0, -0.040, -0.090), Vector3(0.0, -0.155, -0.090)]:
			min_z = minf(min_z, (atf * pt).z)
	return min_z


func _enforce_arm_ground_floor(pose: Dictionary) -> void:
	# Pure minimal zero-twist upward lift so neither elbow nor glove dips below the turf.
	# Uses gentle shoulder swing when arm is extended horizontally, and gentle elbow flex when
	# hanging near-vertically (eliminating any horizontal-direction whip near the pendulum bottom!).
	for side_raw in ["left", "right"]:
		var side := String(side_raw)
		var sh_name := side + "_shoulder"
		var el_name := side + "_elbow"
		var fk := compute_fk(pose)
		var elbow: Vector3 = (fk[el_name] as Transform3D).origin
		if elbow.z < MIN_ELBOW_Z:
			_swing_shoulder_up_for_point(pose, fk, sh_name, elbow, MIN_ELBOW_Z)
			fk = compute_fk(pose)
		var palm: Vector3 = (fk[side + "_palm"] as Transform3D).origin
		if palm.z < MIN_PALM_Z:
			var sh_origin := (fk[sh_name] as Transform3D).origin
			var v := palm - sh_origin
			var h_len := Vector2(v.x, v.y).length()
			# Fade out shoulder swing when arm hangs near-vertically to avoid 180° horiz_dir whip.
			var swing_w := clampf((h_len - 0.07) / 0.12, 0.0, 1.0)
			if swing_w > 0.01:
				_swing_shoulder_up_for_point(pose, fk, sh_name, palm, MIN_PALM_Z, swing_w)
				fk = compute_fk(pose)
				palm = (fk[side + "_palm"] as Transform3D).origin
			if palm.z < MIN_PALM_Z:
				# Gently flex the elbow inward along its anatomical -X hinge to clear the turf.
				var deficit := MIN_PALM_Z - palm.z
				var extra_bend := clampf(acos(clampf(1.0 - deficit / 0.35, -1.0, 1.0)), 0.0, deg_to_rad(35.0))
				var cur_el: Quaternion = pose[el_name]["rot"]
				var bend_q := Quaternion(Vector3(1.0, 0.0, 0.0), -extra_bend)
				pose[el_name]["rot"] = (cur_el * bend_q).normalized()


func _swing_shoulder_up_for_point(pose: Dictionary, fk: Dictionary, sh_name: String, point_world: Vector3, min_z: float, weight: float = 1.0) -> void:
	if point_world.z >= min_z or weight <= 1e-4:
		return
	var sh_tf: Transform3D = fk[sh_name]
	var middle_tf: Transform3D = fk["middle"]
	var v := point_world - sh_tf.origin
	var r := v.length()
	if r < 0.08:
		return
	# Desired point keeps same horizontal direction & distance from shoulder, raised to min_z.
	var dz_target := clampf(min_z - sh_tf.origin.z, -r * 0.95, r * 0.95)
	var horiz_v := Vector3(v.x, v.y, 0.0)
	var h_len := horiz_v.length()
	if h_len < 0.06:
		return
	var new_h := sqrt(maxf(0.0, r * r - dz_target * dz_target))
	var horiz_dir := horiz_v / h_len
	var v_des := horiz_dir * new_h + Vector3(0.0, 0.0, dz_target)
	var swing_q := _shortest_arc(v.normalized(), v_des.normalized())
	var angle := clampf(swing_q.get_angle(), 0.0, deg_to_rad(38.0)) * clampf(weight, 0.0, 1.0)
	var axis := swing_q.get_axis()
	if angle <= 1e-4 or axis.length_squared() < 0.5:
		return
	var rot_world := Quaternion(axis.normalized(), angle)
	var new_sh_world := (rot_world * sh_tf.basis.get_rotation_quaternion()).normalized()
	var middle_rot := middle_tf.basis.get_rotation_quaternion().normalized()
	pose[sh_name]["rot"] = (middle_rot.inverse() * new_sh_world).normalized()


static func _measure_gap(fk: Dictionary, active_arms: Array[String], target_ball_pos: Vector3) -> float:
	var best := 999.0
	var contact_r := BALL_RADIUS + PALM_SURFACE_OFFSET
	for side in active_arms:
		var palm: Vector3 = (fk[side + "_palm"] as Transform3D).origin
		var gap := maxf(0.0, (palm - target_ball_pos).length() - contact_r)
		best = minf(best, gap)
	return best


static func _shortest_arc(from_dir: Vector3, to_dir: Vector3) -> Quaternion:
	var dot := clampf(from_dir.dot(to_dir), -1.0, 1.0)
	if dot > 0.99999:
		return Quaternion.IDENTITY
	if dot < -0.99999:
		var ortho := Vector3(1.0, 0.0, 0.0) if absf(from_dir.x) < 0.8 else Vector3(0.0, 1.0, 0.0)
		return Quaternion(from_dir.cross(ortho).normalized(), PI)
	var cross := from_dir.cross(to_dir)
	if cross.length_squared() < 1e-10:
		return Quaternion.IDENTITY
	return Quaternion(cross.normalized(), acos(dot))


static func _clone_pose(src: Dictionary) -> Dictionary:
	var copy := {}
	for k in src.keys():
		copy[k] = {
			"pos": src[k]["pos"],
			"rot": src[k]["rot"],
		}
	return copy
