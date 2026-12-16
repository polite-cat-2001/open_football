class_name KeeperArmIk
extends RefCounted
# Analytical 2-bone arm IK + subtle torso follow + optional dive reach boost for
# GameplayFootball's 14-bone skeleton (raw GPF coordinates: +X left, -Y forward, +Z up).
#
# Preserves the clip's natural motion by:
#   - blending smoothly in a cosine bell curve around touch_frame,
#   - keeping the animation's natural elbow bend plane (pole vector),
#   - clamping shoulder deviation and enforcing anatomical hinge limits on elbows,
#   - computing surface contact so the glove meets the ball surface (radius 0.11 m).

const BALL_RADIUS := 0.11

# Palm center offset in local elbow space (matching build_gpf_rig.py forearm length 0.28 m;
# Officials::Put puts held objects 0.25 m down the forearm).
const LEFT_PALM_LOCAL := Vector3(-0.008, 0.0, -0.265)
const RIGHT_PALM_LOCAL := Vector3(0.008, 0.0, -0.265)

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


# Decides which arm(s) should reach for the ball based on clip metadata and pose at touch_frame.
static func detect_active_arms(clip: GpfAnimClip, mode: int) -> Array[String]:
	var arms: Array[String] = []
	if mode == ArmMode.LEFT:
		arms.append("left")
		return arms
	if mode == ArmMode.RIGHT:
		arms.append("right")
		return arms
	if mode == ArmMode.BOTH:
		arms.append("left")
		arms.append("right")
		return arms

	if clip == null or clip.touch_frame < 0:
		arms.append("right")
		return arms
	if clip.is_holdball():
		arms.append("left")
		arms.append("right")
		return arms

	var touch_pose := clip.sample_pose(float(clip.touch_frame))
	var fk := compute_fk(touch_pose)
	var d_left := ((fk["left_palm"] as Transform3D).origin - clip.touch_pos).length()
	var d_right := ((fk["right_palm"] as Transform3D).origin - clip.touch_pos).length()
	var min_d := minf(d_left, d_right)
	# If both hands are near the nominal touch point (within 18 cm of each other), use both.
	if absf(d_left - d_right) < 0.18 and min_d < 0.65:
		arms.append("left")
		arms.append("right")
		return arms
	arms.append("left" if d_left < d_right else "right")
	return arms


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
			# Ease slightly after catch so hands settle gently back toward the retain pose.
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
	var raw_pose := clip.sample_pose(frame_f)
	var raw_fk := compute_fk(raw_pose)
	var active_arms := detect_active_arms(clip, arm_mode)
	var w := temporal_weight(frame_f, clip.touch_frame, clip.is_holdball()) * clampf(ik_strength, 0.0, 1.0)

	var pose := _clone_pose(raw_pose)
	var stats := {
		"ik_weight": w if enabled else 0.0,
		"active_arms": "+".join(active_arms).to_upper(),
		"arms_list": active_arms,
		"left_palm_raw": (raw_fk["left_palm"] as Transform3D).origin,
		"right_palm_raw": (raw_fk["right_palm"] as Transform3D).origin,
		"left_elbow_raw": (raw_fk["left_elbow"] as Transform3D).origin,
		"right_elbow_raw": (raw_fk["right_elbow"] as Transform3D).origin,
		"left_shoulder_raw": (raw_fk["left_shoulder"] as Transform3D).origin,
		"right_shoulder_raw": (raw_fk["right_shoulder"] as Transform3D).origin,
		"gap_raw": _measure_gap(raw_fk, active_arms, target_ball_pos),
		"gap_ik": _measure_gap(raw_fk, active_arms, target_ball_pos),
		"torso_delta_deg": 0.0,
		"shoulder_delta_deg": 0.0,
		"elbow_delta_deg": 0.0,
		"body_boost_m": 0.0,
		"left_palm_ik": (raw_fk["left_palm"] as Transform3D).origin,
		"right_palm_ik": (raw_fk["right_palm"] as Transform3D).origin,
	}

	if not enabled or w <= 1e-4 or clip.touch_frame < 0:
		return {"pose": pose, "stats": stats}

	# Target shift relative to nominal clip touch point, tracked dynamically with the body
	# so pre-touch anticipation aims smoothly at where the ball will meet the hand.
	var nominal_touch := clip.touch_pos
	var delta_target := target_ball_pos - nominal_touch

	# Anchor the palm target so that at frame == touch_frame it equals the exact surface contact
	# on target_ball_pos, and on neighboring frames it moves with the clip's own hand trajectory.
	var touch_pose := clip.sample_pose(float(clip.touch_frame))
	var touch_fk := compute_fk(touch_pose)
	var arm_targets := _compute_arm_targets(raw_fk, touch_fk, active_arms, target_ball_pos, delta_target, clip.is_holdball())

	# Step 1: Optional subtle body reach boost when target lies beyond full arm reach.
	if body_reach_boost > 0.001:
		var excess := _compute_reach_excess(raw_fk, active_arms, arm_targets)
		if excess.length() > 0.01:
			var boost := excess.limit_length(body_reach_boost) * w
			var root_pos: Vector3 = pose["player"]["pos"]
			# Never push the keeper underground.
			if root_pos.z + boost.z < -0.05 and root_pos.z >= -0.05:
				boost.z = maxf(boost.z, -0.05 - root_pos.z)
			pose["player"]["pos"] = root_pos + boost
			stats["body_boost_m"] = boost.length()

	# Step 2: Subtle torso (`middle`) follow toward the desired reach center.
	if torso_follow > 0.001:
		var fk_pre := compute_fk(pose)
		var middle_tf: Transform3D = fk_pre["middle"]
		var body_tf: Transform3D = fk_pre["body"]
		var raw_center := Vector3.ZERO
		var desired_center := Vector3.ZERO
		for side in active_arms:
			raw_center += (fk_pre[side + "_palm"] as Transform3D).origin
			desired_center += arm_targets[side] as Vector3
		raw_center /= float(active_arms.size())
		desired_center /= float(active_arms.size())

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

	# Step 3: Analytical 2-bone IK per active arm (shoulder -> elbow -> palm).
	var max_sh_deg := 0.0
	var max_el_deg := 0.0
	for side in active_arms:
		var fk_now := compute_fk(pose)
		var arm_res := _solve_single_arm(pose, fk_now, side, arm_targets[side], w)
		max_sh_deg = maxf(max_sh_deg, float(arm_res["shoulder_delta_deg"]))
		max_el_deg = maxf(max_el_deg, float(arm_res["elbow_delta_deg"]))

	var final_fk := compute_fk(pose)
	stats["shoulder_delta_deg"] = max_sh_deg
	stats["elbow_delta_deg"] = max_el_deg
	stats["left_palm_ik"] = (final_fk["left_palm"] as Transform3D).origin
	stats["right_palm_ik"] = (final_fk["right_palm"] as Transform3D).origin
	stats["gap_ik"] = _measure_gap(final_fk, active_arms, target_ball_pos)
	return {"pose": pose, "stats": stats}


func _compute_arm_targets(
	raw_fk: Dictionary,
	touch_fk: Dictionary,
	active_arms: Array[String],
	target_ball_pos: Vector3,
	delta_target: Vector3,
	is_catch: bool
) -> Dictionary:
	var targets := {}
	if active_arms.size() == 2:
		# Two-handed catch / parry: place left & right palms on opposite sides of the ball surface.
		var l_sh: Vector3 = (raw_fk["left_shoulder"] as Transform3D).origin
		var r_sh: Vector3 = (raw_fk["right_shoulder"] as Transform3D).origin
		var sh_axis := (l_sh - r_sh)
		if sh_axis.length_squared() < 1e-4:
			sh_axis = Vector3(1.0, 0.0, 0.0)
		else:
			sh_axis = sh_axis.normalized()

		var l_touch: Vector3 = (touch_fk["left_palm"] as Transform3D).origin
		var r_touch: Vector3 = (touch_fk["right_palm"] as Transform3D).origin
		var l_cur: Vector3 = (raw_fk["left_palm"] as Transform3D).origin
		var r_cur: Vector3 = (raw_fk["right_palm"] as Transform3D).origin
		var spread := BALL_RADIUS * (0.95 if is_catch else 0.85)
		# Keep the relative animation progression (cur - touch) while landing squarely on the ball at touch_frame.
		targets["left"] = target_ball_pos + sh_axis * spread + (l_cur - l_touch)
		targets["right"] = target_ball_pos - sh_axis * spread + (r_cur - r_touch)
	else:
		var side := active_arms[0]
		var sh_pos: Vector3 = (raw_fk[side + "_shoulder"] as Transform3D).origin
		var palm_cur: Vector3 = (raw_fk[side + "_palm"] as Transform3D).origin
		var palm_touch: Vector3 = (touch_fk[side + "_palm"] as Transform3D).origin
		var to_sh := sh_pos - target_ball_pos
		var surface_dir := to_sh.normalized() if to_sh.length_squared() > 1e-4 else Vector3(0.0, 1.0, 0.0)
		# Touch the ball surface facing the keeper's shoulder so the glove doesn't clip inside the ball.
		var surface_at_touch := target_ball_pos + surface_dir * (BALL_RADIUS * 0.92)
		targets[side] = surface_at_touch + (palm_cur - palm_touch)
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
	# Respect anatomical min/max elbow angles via reachable distance clamp.
	var min_rad := deg_to_rad(clampf(min_elbow_deg, 1.0, 170.0))
	var max_rad := deg_to_rad(clampf(max_elbow_deg, min_elbow_deg + 1.0, 175.0))
	# Distance corresponding to interior bend `bend`: d^2 = l1^2 + l2^2 + 2*l1*l2*cos(bend)
	var d_max := sqrt(l1 * l1 + l2 * l2 + 2.0 * l1 * l2 * cos(min_rad))
	var d_min := sqrt(maxf(0.0025, l1 * l1 + l2 * l2 + 2.0 * l1 * l2 * cos(max_rad)))
	var d := clampf(raw_dist, d_min, d_max)

	# Cosine rule for shoulder offset angle (alpha) between dir_t and upper-arm direction.
	var cos_alpha := clampf((l1 * l1 + d * d - l2 * l2) / (2.0 * l1 * d), -1.0, 1.0)
	var alpha := acos(cos_alpha)

	# Determine bend plane (pole direction perpendicular to dir_t) from the clip's animated elbow.
	var anim_upper := (el_pos - sh_pos).normalized()
	var anim_fore := (palm_pos - el_pos).normalized()
	var elbow_out := anim_upper - anim_fore
	var pole := elbow_out - dir_t * elbow_out.dot(dir_t)
	if elbow_out.length_squared() < 0.02 or pole.length_squared() < 1e-4:
		# Arm was nearly straight or aligned with target: use natural backward-elbow pole (+Y in shoulder space).
		var natural_pole := sh_tf.basis * Vector3(0.0, 1.0, 0.0)
		pole = natural_pole - dir_t * natural_pole.dot(dir_t)
	if pole.length_squared() < 1e-4:
		pole = Vector3(0.0, 1.0, 0.0) - dir_t * dir_t.y
	if pole.length_squared() < 1e-4:
		pole = Vector3(1.0, 0.0, 0.0)
	pole = pole.normalized()

	var desired_upper_dir := (dir_t * cos(alpha) + pole * sin(alpha)).normalized()
	var desired_elbow_pos := sh_pos + desired_upper_dir * l1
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

	# Align shoulder twist slightly so the elbow's local hinge axis (-X) faces the IK bend plane.
	var bend_normal := desired_upper_dir.cross(desired_fore_dir)
	if bend_normal.length_squared() > 1e-4:
		bend_normal = bend_normal.normalized()
		# In GPF local elbow space, bending by -theta around +X moves forearm from -Z toward -Y,
		# so upper_dir (-Z) x fore_dir (-Y) = (-Z) x (-Y) = -X. Thus hinge +X should align with -bend_normal!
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
		var rest_fore_dir := palm_local.normalized() # ~ (0, 0, -1)
		var full_el_q := _shortest_arc(rest_fore_dir, target_dir_in_sh)

		# Extract anatomical hinge bend around local X (negative X bends forward; clamp backward hyperextension).
		var anim_el_q: Quaternion = pose[el_name]["rot"]
		var hinge_angle := atan2(-target_dir_in_sh.y, -target_dir_in_sh.z)
		# Clamp to anatomical forward bend [min_rad .. max_rad] (0..142 deg).
		var clamped_hinge := clampf(hinge_angle, min_rad, max_rad)
		var hinge_q := Quaternion(Vector3(1.0, 0.0, 0.0), -clamped_hinge)

		# Blend mostly anatomical hinge with a small fraction of full 3D swing if target is slightly off-plane.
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


static func _measure_gap(fk: Dictionary, active_arms: Array[String], target_ball_pos: Vector3) -> float:
	var best := 999.0
	for side in active_arms:
		var palm: Vector3 = (fk[side + "_palm"] as Transform3D).origin
		# Surface-to-surface gap (palm center to ball center minus ball radius).
		var gap := maxf(0.0, (palm - target_ball_pos).length() - BALL_RADIUS)
		best = minf(best, gap)
	return best


static func _shortest_arc(from_dir: Vector3, to_dir: Vector3) -> Quaternion:
	var dot := clampf(from_dir.dot(to_dir), -1.0, 1.0)
	if dot > 0.99999:
		return Quaternion.IDENTITY
	if dot < -0.99999:
		var ortho := Vector3(1.0, 0.0, 0.0) if absf(from_dir.x) < 0.8 else Vector3(0.0, 1.0, 0.0)
		return Quaternion(from_dir.cross(ortho).normalized(), PI)
	var axis := from_dir.cross(to_dir).normalized()
	return Quaternion(axis, acos(dot))


static func _clone_pose(src: Dictionary) -> Dictionary:
	var copy := {}
	for k in src.keys():
		copy[k] = {
			"pos": src[k]["pos"],
			"rot": src[k]["rot"],
		}
	return copy
