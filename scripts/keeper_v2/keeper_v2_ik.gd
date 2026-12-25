class_name KeeperV2Ik
extends RefCounted
# Full-Body Situation-Aware Goalkeeper IK for Keeper v2:
#   1. Head Gaze Tracking (neck follows live ball)
#   2. 3-Zone Arm IK + Top-Hand Rule + Subtle Torso Follow (driven by unified SavePlan)
#   3. Mid-Air Trailing-Leg & Standing Reflex Foot Save IK
#   4. Articulated Glove Wrists (GpfHands)
#   5. Strict Ground Floor Clamp for palms, elbows, knees, and boots
# Returns exact post-IK pose + FK joint transforms so KeeperV2Contact collides against
# the exact skeleton rendered on screen!

const _Hands := preload("res://scripts/match/gpf_hands.gd")
const _Clips := preload("res://scripts/keeper_v2/keeper_v2_clips.gd")
const _Brain := preload("res://scripts/keeper_v2/keeper_v2_brain.gd")
const _Motor := preload("res://scripts/keeper_v2/keeper_v2_motor.gd")

var arm_ik: KeeperArmIk = KeeperArmIk.new()
var enable_head_look: bool = true
var enable_arm_ik: bool = true
var enable_foot_ik: bool = true


func solve(
	raw_world_pose: Dictionary,
	motor: _Motor,
	ball_pos: Vector3,
	ball_vel: Vector3,
	ball_held: bool
) -> Dictionary:
	var pose := _Clips.clone_pose(raw_world_pose)
	var fk := KeeperArmIk.compute_fk(pose)
	var plan := motor.plan
	var arch := int(plan.get("archetype", _Brain.Archetype.NONE))
	var t_to_impact := motor.get_time_to_impact()

	var arm_weight := 0.0
	var active_arms: Array[String] = []
	var arm_weights := {"left": 0.0, "right": 0.0}
	var ik_zone := 3
	var foot_active := false
	var foot_side := ""
	var foot_weight := 0.0

	# 1. Head Gaze Tracking (eyes follow live ball when upright or mid-flight!)
	if enable_head_look:
		_apply_head_look(pose, fk, ball_pos, motor.state)
		fk = KeeperArmIk.compute_fk(pose)

	# 2. Arm IK (during PUSH_OFF, AIRBORNE, or early LANDING_SKID near ball arrival)
	var is_saving := motor.state in [_Motor.State.PUSH_OFF, _Motor.State.AIRBORNE, _Motor.State.LANDING_SKID]
	var is_catch := bool(plan.get("want_catch", false))
	var wrong_pen_guess := bool(plan.get("is_penalty", false)) and int(plan.get("penalty_zone", -1)) >= 0 and not bool(plan.get("penalty_guessed_right", false))
	var plan_target: Vector3 = plan.get("commit_target", ball_pos) if wrong_pen_guess else plan.get("intercept_pos", ball_pos)
	var target_ball: Vector3 = ball_pos if arch == _Brain.Archetype.RUSH_SMOTHER else plan_target

	# Live mid-flight micro-correction: project the REAL incoming ball onto the keeper's intercept plane
	# when it is within 0.65m of the committed plan (same side — NEVER cheats on wrong penalty guesses!)
	# so palms always track real height & arrival timing instead of reaching for stale predictions!
	if is_saving and not ball_held and not wrong_pen_guess and arch != _Brain.Archetype.RUSH_SMOTHER and ball_vel.y > 1.5:
		var y_plane: float = plan_target.y
		var dt_live := (y_plane - ball_pos.y) / ball_vel.y
		if dt_live >= -0.04 and dt_live <= 0.32:
			var dt_c := clampf(dt_live, 0.0, 0.30)
			var live_pt := ball_pos + ball_vel * dt_c
			if ball_pos.z > _Brain.BALL_RADIUS + 0.02 or ball_vel.z > 0.05:
				live_pt.z -= 0.5 * _Brain.GRAVITY * dt_c * dt_c
			live_pt.z = maxf(_Brain.BALL_RADIUS, live_pt.z)
			if (live_pt - plan_target).length() <= 0.65:
				target_ball = live_pt
				if absf(dt_live) <= 0.22:
					t_to_impact = dt_live

	if ball_held:
		var res_hold := arm_ik.apply_live_grip_and_floor(pose, true)
		pose = res_hold["pose"]
		fk = res_hold["fk"]
		arm_weight = 1.0
		active_arms = ["left", "right"]
		arm_weights = {"left": 1.0, "right": 1.0}
		ik_zone = 1
	elif enable_arm_ik and is_saving and arch != _Brain.Archetype.REFLEX_FOOT_BLOCK and arch != _Brain.Archetype.STAND_WATCH:
		# Smooth temporal bell centered on t_to_impact == 0 (-0.22s lead-in .. +0.18s follow-through)
		var synth_frame := 50.0 - t_to_impact * 100.0
		# Gate by real live anatomical reach from shoulders/palms to the actual ball crossing
		var sh_l: Vector3 = (fk["left_shoulder"] as Transform3D).origin
		var sh_r: Vector3 = (fk["right_shoulder"] as Transform3D).origin
		var pl_l: Vector3 = (fk["left_palm"] as Transform3D).origin
		var pl_r: Vector3 = (fk["right_palm"] as Transform3D).origin
		var sh_d := minf((sh_l - target_ball).length(), (sh_r - target_ball).length())
		var pl_d := minf((pl_l - target_ball).length(), (pl_r - target_ball).length())
		var is_wide_ik := arch in [
			_Brain.Archetype.POWER_DIVE_HIGH,
			_Brain.Archetype.POWER_DIVE_LOW,
			_Brain.Archetype.PARRY_CLOSE,
			_Brain.Archetype.SET_CATCH_LOW,
			_Brain.Archetype.SET_CATCH_MID,
			_Brain.Archetype.SET_CATCH_TOP,
			_Brain.Archetype.TIP_OVER,
			_Brain.Archetype.RUSH_SMOTHER,
		]
		var sh_max := 1.48 if (arch == _Brain.Archetype.TIP_OVER or arch == _Brain.Archetype.POWER_DIVE_HIGH) else (1.32 if is_wide_ik else 0.98)
		var pl_max := 1.32 if (arch == _Brain.Archetype.TIP_OVER or arch == _Brain.Archetype.POWER_DIVE_HIGH) else (1.18 if is_wide_ik else 0.90)
		var g_sh := clampf((sh_max - sh_d) / 0.36, 0.0, 1.0)
		var g_pl := clampf((pl_max - pl_d) / 0.36, 0.0, 1.0)
		var reach_gate := maxf(g_sh * 0.95, g_pl)

		if reach_gate > 0.02:
			arm_ik.enabled = true
			var force_both := bool(plan.get("force_two_hands", false))
			arm_ik.arm_mode = KeeperArmIk.ArmMode.BOTH if force_both else KeeperArmIk.ArmMode.AUTO
			# For central two-hand parry, push both palms forward slightly in front of body to meet the ball cleanly!
			var ik_tgt := target_ball + Vector3(0.0, -0.18, 0.0) if force_both else target_ball
			var solved := arm_ik.solve_live_deflect(pose, synth_frame, 50, is_catch, ik_tgt, reach_gate, false)
			arm_ik.arm_mode = KeeperArmIk.ArmMode.AUTO
			pose = solved["pose"]
			fk = solved["fk"]
			arm_weight = float(solved["ik_weight"])
			active_arms = solved["arms_list"]
			arm_weights = solved["arm_weights"]
			ik_zone = int(solved["ik_zone"])
		else:
			var fl := arm_ik.apply_live_grip_and_floor(pose, false)
			pose = fl["pose"]
			fk = fl["fk"]

	# 3. Leg / Foot Save IK (standing ReflexFootBlock OR mid-air trailing-leg kick-save!)
	# Unlike Arm IK (which never cheats on wrong penalty guesses), trailing-leg Foot Save IK always
	# tracks the REAL ball crossing — strictly gated by anatomical boot reach (<=0.76m) inside
	# solve_live_foot_save(), so a keeper diving away can still catch a central low penalty with a trailing boot!
	if enable_foot_ik and is_saving and not ball_held:
		var foot_target: Vector3 = plan.get("intercept_pos", ball_pos)
		var foot_t_to_impact := t_to_impact
		if ball_vel.y > 1.5:
			var dt_f := (motor.pos.y - ball_pos.y) / ball_vel.y
			if dt_f >= -0.04 and dt_f <= 0.30:
				var dt_fc := clampf(dt_f, 0.0, 0.28)
				var live_f := ball_pos + ball_vel * dt_fc
				if ball_pos.z > _Brain.BALL_RADIUS + 0.02 or ball_vel.z > 0.05:
					live_f.z -= 0.5 * _Brain.GRAVITY * dt_fc * dt_fc
				live_f.z = maxf(_Brain.BALL_RADIUS, live_f.z)
				foot_target = live_f
				foot_t_to_impact = dt_f
		var try_foot := (arch == _Brain.Archetype.REFLEX_FOOT_BLOCK) or ((wrong_pen_guess or arm_weight < 0.28) and foot_target.z <= 1.25)
		if try_foot:
			var synth_frame := 50.0 - foot_t_to_impact * 100.0
			arm_ik.enabled = true
			var leg_res := arm_ik.solve_live_foot_save(pose, synth_frame, 50, foot_target)
			if bool(leg_res.get("active", false)):
				pose = leg_res["pose"]
				fk = KeeperArmIk.compute_fk(pose)
				foot_active = true
				foot_side = String(leg_res.get("side", ""))
				foot_weight = float(leg_res.get("weight", 0.0))

	# Enrich FK with boot tip points for exact capsule contact
	fk["left_boot"] = Transform3D((fk["left_ankle"] as Transform3D).basis, (fk["left_ankle"] as Transform3D) * Vector3(0.0, -0.06, -0.06))
	fk["right_boot"] = Transform3D((fk["right_ankle"] as Transform3D).basis, (fk["right_ankle"] as Transform3D) * Vector3(0.0, -0.06, -0.06))

	return {
		"pose": pose,
		"fk": fk,
		"arm_weight": arm_weight,
		"active_arms": active_arms,
		"arm_weights": arm_weights,
		"ik_zone": ik_zone,
		"is_catch": is_catch,
		"is_lob": bool(plan.get("is_lob", false)),
		"is_tip_over": (arch == _Brain.Archetype.TIP_OVER),
		"foot_active": foot_active,
		"foot_side": foot_side,
		"foot_weight": foot_weight,
		"ball_vel": ball_vel,
		"target_ball": target_ball,
	}


func apply_wrists_to_skeleton(skeleton: Skeleton3D, ik_out: Dictionary, ball_pos: Vector3, ball_held: bool) -> void:
	if skeleton == null:
		return
	var fk: Dictionary = ik_out["fk"]
	var left_el: Transform3D = fk["left_elbow"]
	var right_el: Transform3D = fk["right_elbow"]
	var pl: Vector3 = (fk["left_palm"] as Transform3D).origin
	var pr: Vector3 = (fk["right_palm"] as Transform3D).origin
	var arm_w := float(ik_out["arm_weight"])
	var is_catch := bool(ik_out["is_catch"])
	var active_arms: Array[String] = ik_out["active_arms"]
	var arm_weights: Dictionary = ik_out["arm_weights"]
	var target_ball: Vector3 = ik_out["target_ball"]
	var ball_vel: Vector3 = ik_out["ball_vel"]

	if ball_held or (is_catch and arm_w > 0.04):
		var bpos := ball_pos if ball_held else target_ball
		var w := 1.0 if ball_held else arm_w
		_Hands.aim_wrist_normal(skeleton, "left", left_el, bpos - pl, w, 0.0, 42.0)
		_Hands.aim_wrist_normal(skeleton, "right", right_el, bpos - pr, w, 0.0, 42.0)
		return

	if arm_w <= 0.04:
		_Hands.reset_wrists(skeleton)
		return

	var shot_face := (-ball_vel).normalized() if ball_vel.length_squared() > 1.0 else Vector3.ZERO
	for side_raw in ["left", "right"]:
		var side := String(side_raw)
		if active_arms.has(side):
			var sw := arm_w * float(arm_weights.get(side, 1.0))
			var el_tf: Transform3D = left_el if side == "left" else right_el
			var palm_p: Vector3 = pl if side == "left" else pr
			var to_b := (target_ball - palm_p).normalized()
			var face := (to_b * 0.65 + shot_face * 0.35).normalized() if shot_face.length_squared() > 0.5 else to_b
			_Hands.aim_wrist_normal(skeleton, side, el_tf, face, sw, 0.0, 42.0)
		else:
			_Hands.set_wrist_rotation(skeleton, side, Quaternion.IDENTITY)


func _apply_head_look(pose: Dictionary, fk: Dictionary, ball_pos: Vector3, motor_state: int) -> void:
	# Blend head tracking down during ground skid/recovery so neck doesn't twist while face-down on turf
	var w := 0.85
	if motor_state == _Motor.State.LANDING_SKID:
		w = 0.35
	elif motor_state == _Motor.State.RECOVER:
		w = 0.25
	var mid_tf: Transform3D = fk["middle"]
	var neck_tf: Transform3D = fk["neck"]
	var to_ball_world := ball_pos - neck_tf.origin
	if to_ball_world.length_squared() < 0.09:
		return
	var mid_rot := mid_tf.basis.get_rotation_quaternion().normalized()
	var dir_in_mid := (mid_rot.inverse() * to_ball_world.normalized()).normalized()
	# Local forward in GPF skeleton is -Y, left is +X, up is +Z.
	# R_z(yaw)*(0,-1,0) = (+sin(yaw), -cos(yaw), 0); R_x(pitch)*(0,-1,0) = (0, -cos(pitch), -sin(pitch)).
	var yaw_a := clampf(atan2(dir_in_mid.x, -dir_in_mid.y), deg_to_rad(-44.0), deg_to_rad(44.0))
	var horiz := maxf(0.05, sqrt(dir_in_mid.x * dir_in_mid.x + dir_in_mid.y * dir_in_mid.y))
	var pitch_a := clampf(-atan2(dir_in_mid.z, horiz), deg_to_rad(-30.0), deg_to_rad(24.0))
	var look_q := (Quaternion(Vector3(0.0, 0.0, 1.0), yaw_a) * Quaternion(Vector3(1.0, 0.0, 0.0), pitch_a)).normalized()
	var anim_q: Quaternion = pose["neck"]["rot"]
	if anim_q.dot(look_q) < 0.0:
		look_q = -look_q
	pose["neck"]["rot"] = anim_q.slerp(look_q, w).normalized()
