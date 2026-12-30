class_name GpfKeeperIk
extends RefCounted
# Match presentation post-pass for goalkeepers: runs procedural 3-zone arm IK,
# two-hand grip clearance, ground-floor clamping, and articulated glove wrists
# (GpfHands) on top of live C++ poses — for BOTH original GPF animations and
# Mixamo clips, in live matches and goal replays alike.

const _Clip := preload("res://scripts/lab/gpf_anim_clip.gd")
const _Ik := preload("res://scripts/lab/keeper_arm_ik.gd")
const _Hands := preload("res://scripts/match/gpf_hands.gd")

const FUNC_SHORT_PASS := 4
const FUNC_HIGH_PASS := 6
const FUNC_DEFLECT := 9

# C++ KeeperV2Motor::MotorState & KeeperV2Brain::Archetype constants (mirroring keeper_v2_{motor,brain}.hpp)
const KV2_STATE_SET_STANCE := 0
const KV2_STATE_PUSH_OFF := 3
const KV2_STATE_AIRBORNE := 4
const KV2_STATE_LANDING_SKID := 5
const KV2_STATE_RECOVER := 6
const KV2_STATE_HOLDING_BALL := 7
const KV2_STATE_DISTRIBUTE := 10

const KV2_ARCH_NONE := 0
const KV2_ARCH_STAND_WATCH := 1
const KV2_ARCH_SET_CATCH_LOW := 2
const KV2_ARCH_SET_CATCH_MID := 3
const KV2_ARCH_SET_CATCH_HEAD := 4
const KV2_ARCH_SET_CATCH_TOP := 5
const KV2_ARCH_REFLEX_FOOT_BLOCK := 6
const KV2_ARCH_COLLAPSE_SAVE := 7
const KV2_ARCH_POWER_DIVE_LOW := 8
const KV2_ARCH_POWER_DIVE_MID := 9
const KV2_ARCH_POWER_DIVE_HIGH := 10
const KV2_ARCH_TIP_OVER := 11
const KV2_ARCH_CROSS_CLAIM := 12
const KV2_ARCH_PARRY_CLOSE := 13
const KV2_ARCH_RUSH_SMOTHER := 14
const KV2_GRAVITY := 9.81
const KV2_HOLD_PALM_DIST_WORLD := 0.244 # 0.22m ball + 2*0.012m snug latex palm contact (zero air gap)

var _ik: _Ik = _Ik.new()
# Per-keeper lightweight state for latched catch target & smooth post-release wrist decay (keyed by actor id).
var _state: Dictionary = {}
# Visual held-ball override computed from solved IK palms (eliminates the 1-frame C++ right_elbow teleport on catch).
var _held_ball_active: bool = false
var _held_ball_pos: Vector3 = Vector3.ZERO


func reset() -> void:
	_state.clear()
	_held_ball_active = false
	_held_ball_pos = Vector3.ZERO


func begin_frame() -> void:
	_held_ball_active = false


func has_held_ball() -> bool:
	return _held_ball_active


func get_held_ball_pos() -> Vector3:
	return _held_ball_pos


func apply(
	actor_id: int,
	player: Dictionary,
	skeleton: Skeleton3D,
	bone_indices: Dictionary,
	model_scale: float,
	ball_pos_override: Variant = null
) -> void:
	if skeleton == null or not player.has("gk_touch_frame"):
		return
	var bones: Array = player.get("bones", [])
	if bones.size() < 14:
		return

	var inv_scale := 1.0 / maxf(model_scale, 0.5)
	var pose := {}
	for bone in bones:
		var bname := String(bone.get("name", ""))
		if bname.is_empty():
			continue
		var pos: Vector3 = bone.get("pos", Vector3.ZERO)
		if bname == "player" and not is_equal_approx(model_scale, 1.0):
			pos *= inv_scale
		pose[bname] = {
			"pos": pos,
			"rot": bone.get("rot", Quaternion.IDENTITY),
		}
	for req_name in _Clip.BONE_NAMES:
		if not pose.has(req_name):
			return

	var func_type := int(player.get("function", 0))
	var live_ball_world: Vector3 = ball_pos_override if ball_pos_override is Vector3 else (player.get("gk_ball_pos", Vector3.ZERO) as Vector3)

	# Full 5-layer Keeper v2 IK path (head gaze, live micro-correction, 3-zone arm IK + top-hand rule,
	# trailing-leg / standing foot save IK, and GpfHands wrists + ground-floor clamp).
	var kv2_state := int(player.get("gk_state", KV2_STATE_SET_STANCE))
	var kv2_is_deflect_state := kv2_state in [KV2_STATE_PUSH_OFF, KV2_STATE_AIRBORNE, KV2_STATE_LANDING_SKID, KV2_STATE_HOLDING_BALL]
	var use_kv2 := bool(player.get("gk_v2_active", false)) and not (
		func_type == FUNC_DEFLECT and not kv2_is_deflect_state
	)
	if use_kv2:
		_apply_keeper_v2(actor_id, player, pose, skeleton, bone_indices, model_scale, inv_scale, live_ball_world)
		return

	var frame := int(player.get("frame", 0))
	var touch_frame := int(player.get("gk_touch_frame", -1))
	var retain_out := String(player.get("gk_retain_out", ""))
	var retain_in := String(player.get("gk_retain_in", ""))
	var drop_frame := int(player.get("gk_drop_frame", 0))
	var has_ball := bool(player.get("gk_has_ball", false))
	var ball_pos_skel: Vector3 = live_ball_world * inv_scale
	var ball_vel: Vector3 = player.get("gk_ball_vel", Vector3.ZERO)
	var touch_pos_skel: Vector3 = (player.get("gk_touch_pos", Vector3.ZERO) as Vector3) * inv_scale
	var anim_touch_pos_skel: Vector3 = (player.get("gk_anim_touch_pos", Vector3.ZERO) as Vector3) * inv_scale
	var anim_name := String(player.get("anim", ""))
	var pen_real_ik := bool(player.get("gk_penalty_real_ik", false))
	var foot_save_ik := bool(player.get("gk_foot_save_ik", false))
	var pen_cross_pos_skel: Vector3 = (player.get("gk_penalty_cross_pos", Vector3.ZERO) as Vector3) * inv_scale
	var pen_cross_frame := int(player.get("gk_penalty_cross_frame", -1))

	var st: Dictionary = _state.get(actor_id, {})
	if String(st.get("anim", "")) != anim_name or frame < int(st.get("last_frame", -1)):
		st = {
			"anim": anim_name,
			"last_frame": frame,
			"has_latched_touch": false,
			"latched_touch_pos": touch_pos_skel,
			"release_wrist_q": Quaternion.IDENTITY,
			"release_side": "",
		}
		_state[actor_id] = st
	else:
		st["last_frame"] = frame

	# --- Regime A: Save / Catch (e_FunctionType_Deflect) ---
	# Never run legacy Regime A on keeper_v2/ clips (e.g. post-goal DeadBall landing while gk_v2_active=false).
	if func_type == FUNC_DEFLECT and touch_frame >= 0 and not anim_name.contains("keeper_v2/"):
		var eff_touch_frame := touch_frame
		var eff_touch_pos: Vector3
		var reach_gate := 1.0

		if pen_real_ik and pen_cross_frame >= 0:
			# Real penalty IK: aim at the exact ball crossing on the keeper's X plane at its true arrival frame,
			# gated by live anatomical shoulder/palm reach (no stale diveClipTarget + positionOffset error!).
			eff_touch_frame = pen_cross_frame
			eff_touch_pos = pen_cross_pos_skel
			var raw_fk_p := _Ik.compute_fk(pose)
			var sh_l: Vector3 = (raw_fk_p["left_shoulder"] as Transform3D).origin
			var sh_r: Vector3 = (raw_fk_p["right_shoulder"] as Transform3D).origin
			var pl_l: Vector3 = (raw_fk_p["left_palm"] as Transform3D).origin
			var pl_r: Vector3 = (raw_fk_p["right_palm"] as Transform3D).origin
			var sh_d := minf((sh_l - eff_touch_pos).length(), (sh_r - eff_touch_pos).length())
			var palm_d := minf((pl_l - eff_touch_pos).length(), (pl_r - eff_touch_pos).length())
			var g_sh := clampf((0.92 - sh_d) / 0.24, 0.0, 1.0)
			var g_pl := clampf((0.85 - palm_d) / 0.28, 0.0, 1.0)
			reach_gate = maxf(g_sh * 0.9, g_pl)
		else:
			# Latch the exact ball intercept position up to touch_frame so post-touch pull-to-chest
			# decays smoothly from the real catch point instead of snapping to raw anim touchPos.
			if frame <= touch_frame:
				st["latched_touch_pos"] = touch_pos_skel
				st["has_latched_touch"] = true
			eff_touch_pos = st["latched_touch_pos"] if bool(st.get("has_latched_touch", false)) else touch_pos_skel

			# Smooth wrong-way dive guard: compare the clip's planned touchPos against the live ball
			# intercept point (valid from frame 0 so arms ramp smoothly throughout the entire approach!).
			if anim_touch_pos_skel.length_squared() > 0.01:
				var anim_err := (anim_touch_pos_skel - eff_touch_pos).length()
				reach_gate = clampf((1.25 - anim_err) / 0.35, 0.0, 1.0)
			else:
				var raw_fk := _Ik.compute_fk(pose)
				var raw_pl: Vector3 = (raw_fk["left_palm"] as Transform3D).origin
				var raw_pr: Vector3 = (raw_fk["right_palm"] as Transform3D).origin
				var raw_d := minf((raw_pl - eff_touch_pos).length(), (raw_pr - eff_touch_pos).length())
				reach_gate = clampf((0.88 - raw_d) / 0.30, 0.0, 1.0)

		var is_hold := not retain_out.is_empty()
		var solved := _ik.solve_live_deflect(
			pose, float(frame), eff_touch_frame, is_hold, eff_touch_pos, reach_gate, has_ball
		)
		_write_arm_bones(skeleton, bone_indices, solved["pose"])
		# Mid-air trailing-leg Foot Save IK: if arms aren't covering a low/trailing ball, extend the closer leg!
		if foot_save_ik and pen_cross_frame >= 0 and reach_gate < 0.30:
			var leg_res := _ik.solve_live_foot_save(pose, float(frame), pen_cross_frame, pen_cross_pos_skel)
			if bool(leg_res.get("active", false)):
				_write_leg_bones(skeleton, bone_indices, leg_res["pose"])
		var fk: Dictionary = solved["fk"]
		var ik_w := float(solved["ik_weight"])
		var active_arms: Array[String] = solved["arms_list"]
		var arm_weights: Dictionary = solved["arm_weights"]
		var visual_ball_skel := ball_pos_skel
		if has_ball:
			var pl_f: Vector3 = (fk["left_palm"] as Transform3D).origin
			var pr_f: Vector3 = (fk["right_palm"] as Transform3D).origin
			var held_skel := (pl_f + pr_f) * 0.5
			var held_world := held_skel * model_scale
			held_world.z = maxf(_Ik.BALL_RADIUS, held_world.z)
			_held_ball_active = true
			_held_ball_pos = held_world
			visual_ball_skel = held_world * inv_scale
		_apply_deflect_wrists(skeleton, fk, is_hold, has_ball, ik_w, active_arms, arm_weights,
			eff_touch_pos, visual_ball_skel, ball_vel)
		return

	# --- Regime B: Distribution or Ball Retained in Hands ---
	var is_dist := (not retain_in.is_empty()) and (func_type == FUNC_SHORT_PASS or func_type == FUNC_HIGH_PASS) and touch_frame >= 0
	if has_ball or is_dist:
		var release_frame := drop_frame if drop_frame > 0 else touch_frame
		var pre_release := has_ball or (is_dist and frame < release_frame)
		var solved := _ik.apply_live_grip_and_floor(pose, pre_release)
		_write_arm_bones(skeleton, bone_indices, solved["pose"])
		var fk: Dictionary = solved["fk"]
		var held_skel := _apply_hold_or_dist_wrists(skeleton, fk, st, retain_in, retain_out, is_dist,
			drop_frame > 0, frame, release_frame, func_type == FUNC_HIGH_PASS, ball_pos_skel, has_ball)
		if has_ball and (not is_dist or frame < release_frame):
			var held_world := held_skel * model_scale
			held_world.z = maxf(_Ik.BALL_RADIUS, held_world.z)
			_held_ball_active = true
			_held_ball_pos = held_world
		return

	# --- Regime C: Normal open-play movement (also allow standing penalty foot-save reflex if enabled) ---
	if foot_save_ik and pen_cross_frame >= 0:
		var stand_leg := _ik.solve_live_foot_save(pose, float(frame), pen_cross_frame, pen_cross_pos_skel)
		if bool(stand_leg.get("active", false)):
			pose = stand_leg["pose"]
	# Keep temporal bone + wrist smoothing running seamlessly across KeeperV2 -> Humanoid handoffs
	# (box-line sweeper rush, backpass delegation, goal celebration) so there is zero 1-frame snap!
	var prev_kv2: Dictionary = _state.get(actor_id, {})
	if bool(prev_kv2.get("kv2", false)) and prev_kv2.has("smooth_bones"):
		var now_u := Time.get_ticks_usec()
		var root_c: Vector3 = (pose["player"] as Dictionary).get("pos", Vector3.ZERO)
		var prev_r: Vector3 = prev_kv2.get("last_root", root_c)
		if (root_c - prev_r).length() > 2.2 * inv_scale:
			prev_kv2.erase("smooth_bones")
			_Hands.reset_wrists(skeleton)
		else:
			var dt_c := clampf(float(now_u - int(prev_kv2.get("last_us", now_u))) * 1e-6, 0.004, 0.05)
			prev_kv2["last_us"] = now_u
			prev_kv2["last_root"] = root_c
			_apply_smooth_bones(prev_kv2, skeleton, bone_indices, pose, dt_c, 15.0)
			_set_smooth_wrist(skeleton, "left", Quaternion.IDENTITY, prev_kv2, dt_c)
			_set_smooth_wrist(skeleton, "right", Quaternion.IDENTITY, prev_kv2, dt_c)
	else:
		if foot_save_ik and pen_cross_frame >= 0:
			_write_leg_bones(skeleton, bone_indices, pose)
		_Hands.reset_wrists(skeleton)


func _apply_keeper_v2(
	actor_id: int,
	player: Dictionary,
	pose: Dictionary,
	skeleton: Skeleton3D,
	bone_indices: Dictionary,
	model_scale: float,
	inv_scale: float,
	live_ball_world: Vector3
) -> void:
	var gk_state := int(player.get("gk_state", KV2_STATE_SET_STANCE))
	var arch := int(player.get("gk_archetype", KV2_ARCH_NONE))
	var t_to_impact := float(player.get("gk_t_to_impact", 0.0))
	var is_catch := bool(player.get("gk_want_catch", false))
	var force_two := bool(player.get("gk_force_two_hands", false))
	var wrong_pen_guess := bool(player.get("gk_wrong_penalty_guess", false))
	var ball_held := bool(player.get("gk_has_ball", false))
	var frame := int(player.get("frame", 0))
	var touch_frame := int(player.get("gk_touch_frame", -1))
	var drop_frame := int(player.get("gk_drop_frame", 0))
	var retain_in := String(player.get("gk_retain_in", ""))
	var retain_out := String(player.get("gk_retain_out", ""))
	var func_type := int(player.get("function", 0))
	var anim_name := String(player.get("anim", ""))
	var ball_pos_skel: Vector3 = live_ball_world * inv_scale
	var ball_vel_world: Vector3 = player.get("gk_ball_vel", Vector3.ZERO)
	var ball_vel_skel: Vector3 = ball_vel_world * inv_scale
	var intercept_skel: Vector3 = (player.get("gk_intercept_pos", live_ball_world) as Vector3) * inv_scale
	var commit_skel: Vector3 = (player.get("gk_commit_target", live_ball_world) as Vector3) * inv_scale

	var st: Dictionary = _state.get(actor_id, {})
	var now_us := Time.get_ticks_usec()
	var root_now: Vector3 = (pose["player"] as Dictionary).get("pos", Vector3.ZERO)
	var reset_smooth := not bool(st.get("kv2", false))
	if not reset_smooth:
		var prev_root: Vector3 = st.get("last_root", root_now)
		if (root_now - prev_root).length() > 2.2 * inv_scale:
			reset_smooth = true
	if reset_smooth:
		st = {
			"kv2": true,
			"gk_state": gk_state,
			"head_w": 0.85,
			"last_us": now_us,
			"last_root": root_now,
			"smooth_bones": {},
			"smooth_wrists": {"left": Quaternion.IDENTITY, "right": Quaternion.IDENTITY},
			"release_wrist_q": Quaternion.IDENTITY,
			"release_side": "right",
		}
		_state[actor_id] = st
	var dt := clampf(float(now_us - int(st.get("last_us", now_us))) * 1e-6, 0.004, 0.05)
	st["last_us"] = now_us
	st["last_root"] = root_now
	st["gk_state"] = gk_state

	var fk := _Ik.compute_fk(pose)

	# Fast zero-lag path: C++ KeeperV2Ik already baked exact head/torso/2-bone arm/leg/grip/floor IK
	# directly into the 14 bones BEFORE KeeperV2Contact and temporally synced them at 100 Hz with
	# the ball. Only apply articulated glove wrists (GpfHands) — ZERO extra IK re-solve, ZERO lag!
	if bool(player.get("gk_cpp_ik_baked", false)):
		var cache_b: Dictionary = st.get("smooth_bones", {})
		for bname in ["middle", "neck", "left_shoulder", "left_elbow", "right_shoulder", "right_elbow",
				"left_thigh", "left_knee", "right_thigh", "right_knee"]:
			if pose.has(bname):
				cache_b[bname] = ((pose[bname] as Dictionary)["rot"] as Quaternion).normalized()
		st["smooth_bones"] = cache_b

		if gk_state == KV2_STATE_DISTRIBUTE:
			var is_step_out_b := anim_name.contains("autogen") or anim_name.contains("idle_ball")
			if is_step_out_b:
				_apply_hold_or_dist_wrists(skeleton, fk, st, "right_elbow", "right_elbow",
					false, false, frame, 999, false, ball_pos_skel, ball_held, inv_scale, 0.0)
				# C++ HandleHoldingAndDistribution already pins ball->SetPosition() to exact post-IK
				# palms at the same 100 Hz TemporalSmoother timestamp as the skeleton — never override
				# snap["ball_pos"] with live-tick ball_held (which is 20 ms ahead of Put()!).
				return
			var is_drop_kick_b := (drop_frame > 0) or anim_name.contains("drop_kick")
			var eff_drop_b := drop_frame if drop_frame > 0 else (58 if is_drop_kick_b else 0)
			var eff_touch_b := touch_frame if touch_frame >= 0 else (103 if is_drop_kick_b else (90 if anim_name.contains("overhand") else 74))
			var release_frame_b := eff_drop_b if is_drop_kick_b else eff_touch_b
			var eff_retain_b := retain_in if not retain_in.is_empty() else ("left_elbow" if is_drop_kick_b else "right_elbow")
			var pre_release_b := ball_held and frame < release_frame_b
			_apply_hold_or_dist_wrists(skeleton, fk, st, eff_retain_b, retain_out,
				true, is_drop_kick_b, frame, release_frame_b, func_type == FUNC_HIGH_PASS, ball_pos_skel, pre_release_b, inv_scale, 0.0)
			return

		if ball_held:
			_apply_hold_or_dist_wrists(skeleton, fk, st, "right_elbow", "right_elbow",
				false, false, frame, 999, false, ball_pos_skel, true, inv_scale, 0.0)
			return

		var cpp_arm_w := float(player.get("gk_ik_arm_weight", 0.0))
		var cpp_l_w := float(player.get("gk_ik_left_weight", 0.0))
		var cpp_r_w := float(player.get("gk_ik_right_weight", 0.0))
		var cpp_arms: Array[String] = []
		var cpp_weights := {"left": 0.0, "right": 0.0}
		if cpp_arm_w > 0.02:
			if cpp_l_w > 0.02:
				cpp_arms.append("left")
				cpp_weights["left"] = clampf(cpp_l_w / maxf(0.02, cpp_arm_w), 0.0, 1.0)
			if cpp_r_w > 0.02:
				cpp_arms.append("right")
				cpp_weights["right"] = clampf(cpp_r_w / maxf(0.02, cpp_arm_w), 0.0, 1.0)
		var cpp_tgt_skel: Vector3 = (player.get("gk_ik_target_pos", live_ball_world) as Vector3) * inv_scale
		_apply_deflect_wrists(skeleton, fk, is_catch, false, cpp_arm_w,
			cpp_arms, cpp_weights, cpp_tgt_skel, ball_pos_skel, ball_vel_world, {}, 0.0)
		return

	# Thin-client fallback (remote SnapshotKeeperIk where C++ did not bake 14-bone IK):
	# Layer 1: Head Gaze Tracking (smooth weight ramp across states — zero 1-frame head snap on RECOVER->SET_STANCE)
	var head_target_w := 0.85
	if gk_state == KV2_STATE_LANDING_SKID:
		head_target_w = 0.35
	elif gk_state == KV2_STATE_RECOVER:
		head_target_w = 0.25
	var head_w := lerpf(float(st.get("head_w", head_target_w)), head_target_w, 1.0 - exp(-dt * 8.0))
	st["head_w"] = head_w
	_apply_head_look_kv2(pose, fk, skeleton, bone_indices, ball_pos_skel, head_w)
	fk = _Ik.compute_fk(pose)

	# Layer 2: Live mid-flight micro-correction (<= 0.85m, strictly disabled on wrong penalty guess)
	var is_saving := gk_state in [KV2_STATE_PUSH_OFF, KV2_STATE_AIRBORNE, KV2_STATE_LANDING_SKID]
	var plan_target: Vector3 = commit_skel if wrong_pen_guess else intercept_skel
	var target_ball: Vector3 = ball_pos_skel if arch == KV2_ARCH_RUSH_SMOTHER else plan_target
	var v_horiz := Vector2(ball_vel_skel.x, ball_vel_skel.y)
	var v_horiz_len := v_horiz.length()
	if is_saving and not ball_held and not wrong_pen_guess and arch != KV2_ARCH_RUSH_SMOTHER and v_horiz_len > 1.5 * inv_scale:
		var d_horiz := Vector2(plan_target.x - ball_pos_skel.x, plan_target.y - ball_pos_skel.y)
		var dt_live := d_horiz.dot(v_horiz) / maxf(1e-4, v_horiz.length_squared())
		if dt_live >= -0.05 and dt_live <= 0.34:
			var dt_c := clampf(dt_live, 0.0, 0.32)
			var live_pt := ball_pos_skel + ball_vel_skel * dt_c
			if ball_pos_skel.z > (_Ik.BALL_RADIUS + 0.02) * inv_scale or ball_vel_skel.z > 0.05 * inv_scale:
				live_pt.z -= 0.5 * KV2_GRAVITY * inv_scale * dt_c * dt_c
			live_pt.z = maxf(_Ik.BALL_RADIUS * inv_scale, live_pt.z)
			if (live_pt - plan_target).length() <= 0.85 * inv_scale:
				target_ball = live_pt
				if absf(dt_live) <= 0.26:
					t_to_impact = dt_live

	# Layer 3: Distribution (roll / overhand / drop-kick), Two-Hand Hold, or 3-Zone Save Arm IK
	var arm_weight := 0.0
	var active_arms: Array[String] = []
	var arm_weights := {"left": 0.0, "right": 0.0}
	var ideal_hold_dist := KV2_HOLD_PALM_DIST_WORLD * inv_scale

	if gk_state == KV2_STATE_DISTRIBUTE:
		var is_step_out := anim_name.contains("autogen") or anim_name.contains("idle_ball")
		if is_step_out:
			var res_step := _ik.apply_live_grip_and_floor(pose, ball_held, ideal_hold_dist if ball_held else -1.0)
			pose = res_step["pose"]
			fk = res_step["fk"]
			_apply_smooth_bones(st, skeleton, bone_indices, pose, dt, 15.0)
			var held_s := _apply_hold_or_dist_wrists(skeleton, fk, st, "right_elbow", "right_elbow",
				false, false, frame, 999, false, ball_pos_skel, ball_held, inv_scale, dt)
			if ball_held:
				var held_w := held_s * model_scale
				held_w.z = maxf(_Ik.BALL_RADIUS, held_w.z)
				_held_ball_active = true
				_held_ball_pos = held_w
			return
		var is_drop_kick := (drop_frame > 0) or anim_name.contains("drop_kick")
		var eff_drop := drop_frame if drop_frame > 0 else (58 if is_drop_kick else 0)
		var eff_touch := touch_frame if touch_frame >= 0 else (103 if is_drop_kick else (90 if anim_name.contains("overhand") else 74))
		var release_frame := eff_drop if is_drop_kick else eff_touch
		var eff_retain_in := retain_in if not retain_in.is_empty() else ("left_elbow" if is_drop_kick else "right_elbow")
		var pre_release := ball_held and frame < release_frame
		var res_dist := _ik.apply_live_grip_and_floor(pose, pre_release, ideal_hold_dist if pre_release else -1.0)
		pose = res_dist["pose"]
		fk = res_dist["fk"]
		_apply_smooth_bones(st, skeleton, bone_indices, pose, dt, 22.0)
		var held_d := _apply_hold_or_dist_wrists(skeleton, fk, st, eff_retain_in, retain_out,
			true, is_drop_kick, frame, release_frame, func_type == FUNC_HIGH_PASS, ball_pos_skel, pre_release, inv_scale, dt)
		if pre_release:
			var held_dw := held_d * model_scale
			held_dw.z = maxf(_Ik.BALL_RADIUS, held_dw.z)
			_held_ball_active = true
			_held_ball_pos = held_dw
		return

	if ball_held:
		var res_hold := _ik.apply_live_grip_and_floor(pose, true, ideal_hold_dist)
		pose = res_hold["pose"]
		fk = res_hold["fk"]
		_apply_smooth_bones(st, skeleton, bone_indices, pose, dt, 15.0)
		var held_h := _apply_hold_or_dist_wrists(skeleton, fk, st, "right_elbow", "right_elbow",
			false, false, frame, 999, false, ball_pos_skel, true, inv_scale, dt)
		var held_world := held_h * model_scale
		held_world.z = maxf(_Ik.BALL_RADIUS, held_world.z)
		_held_ball_active = true
		_held_ball_pos = held_world
		return

	if is_saving and arch != KV2_ARCH_REFLEX_FOOT_BLOCK and arch != KV2_ARCH_STAND_WATCH:
		var synth_frame := 50.0 - t_to_impact * 100.0
		var sh_l: Vector3 = (fk["left_shoulder"] as Transform3D).origin
		var sh_r: Vector3 = (fk["right_shoulder"] as Transform3D).origin
		var pl_l: Vector3 = (fk["left_palm"] as Transform3D).origin
		var pl_r: Vector3 = (fk["right_palm"] as Transform3D).origin
		var sh_d := minf((sh_l - target_ball).length(), (sh_r - target_ball).length())
		var pl_d := minf((pl_l - target_ball).length(), (pl_r - target_ball).length())
		var is_wide_ik := arch in [
			KV2_ARCH_POWER_DIVE_HIGH,
			KV2_ARCH_POWER_DIVE_MID,
			KV2_ARCH_POWER_DIVE_LOW,
			KV2_ARCH_COLLAPSE_SAVE,
			KV2_ARCH_PARRY_CLOSE,
			KV2_ARCH_SET_CATCH_LOW,
			KV2_ARCH_SET_CATCH_MID,
			KV2_ARCH_SET_CATCH_HEAD,
			KV2_ARCH_SET_CATCH_TOP,
			KV2_ARCH_TIP_OVER,
			KV2_ARCH_CROSS_CLAIM,
			KV2_ARCH_RUSH_SMOTHER,
		]
		var sh_max := 1.56 if (arch == KV2_ARCH_TIP_OVER or arch == KV2_ARCH_POWER_DIVE_HIGH) else (1.44 if is_wide_ik else 1.08)
		var pl_max := 1.42 if (arch == KV2_ARCH_TIP_OVER or arch == KV2_ARCH_POWER_DIVE_HIGH) else (1.30 if is_wide_ik else 0.98)
		var g_sh := clampf((sh_max - sh_d) / 0.40, 0.0, 1.0)
		var g_pl := clampf((pl_max - pl_d) / 0.40, 0.0, 1.0)
		var reach_gate := maxf(g_sh * 0.95, g_pl)
		if reach_gate > 0.02:
			_ik.enabled = true
			_ik.arm_mode = _Ik.ArmMode.BOTH if force_two else _Ik.ArmMode.AUTO
			var prev_lead := _ik.lead_frames
			var prev_trail := _ik.trail_frames
			# Match C++ KeeperV2Contact::ApplyAnatomicalIkReach temporal window (-0.18s .. +0.24s)
			# so visual gloves reach smoothly out to the ball in exact lockstep with contact physics!
			_ik.lead_frames = 24.0
			_ik.trail_frames = 16.0
			var ik_tgt := target_ball
			if force_two and v_horiz_len > 0.5 * inv_scale:
				var shot_back := Vector3(-v_horiz.x / v_horiz_len, -v_horiz.y / v_horiz_len, 0.0)
				ik_tgt = target_ball + shot_back * (0.16 * inv_scale)
			var solved := _ik.solve_live_deflect(pose, synth_frame, 50, is_catch, ik_tgt, reach_gate, false)
			_ik.lead_frames = prev_lead
			_ik.trail_frames = prev_trail
			_ik.arm_mode = _Ik.ArmMode.AUTO
			pose = solved["pose"]
			fk = solved["fk"]
			arm_weight = float(solved["ik_weight"])
			active_arms = solved["arms_list"]
			arm_weights = solved["arm_weights"]
		else:
			var fl := _ik.apply_live_grip_and_floor(pose, false)
			pose = fl["pose"]
			fk = fl["fk"]

	# Layer 4: Mid-Air Trailing-Leg & Standing Reflex Foot Save IK
	if is_saving and not ball_held:
		var foot_target: Vector3 = intercept_skel
		var foot_t := t_to_impact
		if v_horiz_len > 1.5 * inv_scale:
			var root_p: Vector3 = (pose["player"] as Dictionary).get("pos", Vector3.ZERO)
			var df_horiz := Vector2(root_p.x - ball_pos_skel.x, root_p.y - ball_pos_skel.y)
			var dt_f := df_horiz.dot(v_horiz) / maxf(1e-4, v_horiz.length_squared())
			if dt_f >= -0.04 and dt_f <= 0.30:
				var dt_fc := clampf(dt_f, 0.0, 0.28)
				var live_f := ball_pos_skel + ball_vel_skel * dt_fc
				if ball_pos_skel.z > (_Ik.BALL_RADIUS + 0.02) * inv_scale or ball_vel_skel.z > 0.05 * inv_scale:
					live_f.z -= 0.5 * KV2_GRAVITY * inv_scale * dt_fc * dt_fc
				live_f.z = maxf(_Ik.BALL_RADIUS * inv_scale, live_f.z)
				foot_target = live_f
				foot_t = dt_f
		var try_foot := (arch == KV2_ARCH_REFLEX_FOOT_BLOCK) or (
			(wrong_pen_guess or arm_weight < 0.28) and foot_target.z <= 1.25 * inv_scale
		)
		if try_foot:
			var synth_f := 50.0 - foot_t * 100.0
			_ik.enabled = true
			var leg_res := _ik.solve_live_foot_save(pose, synth_f, 50, foot_target)
			if bool(leg_res.get("active", false)):
				pose = leg_res["pose"]
				fk = _Ik.compute_fk(pose)

	# Direct zero-lag bones during active saves (matching lab KeeperV2Ik), smooth filter only on calm stance/recovery.
	if is_saving:
		_write_arm_bones(skeleton, bone_indices, pose)
		_write_leg_bones(skeleton, bone_indices, pose)
	else:
		_apply_smooth_bones(st, skeleton, bone_indices, pose, dt, 15.0)

	# Layer 5: Articulated Glove Wrists (GpfHands)
	var visual_ball_skel := _held_ball_pos * inv_scale if _held_ball_active else ball_pos_skel
	_apply_deflect_wrists(skeleton, fk, is_catch or ball_held, ball_held, arm_weight,
		active_arms, arm_weights, target_ball, visual_ball_skel, ball_vel_world, {} if is_saving else st, 0.0 if is_saving else dt)


func _apply_smooth_bones(
	st: Dictionary,
	skeleton: Skeleton3D,
	bone_indices: Dictionary,
	pose: Dictionary,
	dt: float,
	lambda: float
) -> void:
	var cache: Dictionary = st.get("smooth_bones", {})
	var alpha := 1.0 - exp(-dt * lambda)
	for bname in ["middle", "neck", "left_shoulder", "left_elbow", "right_shoulder", "right_elbow",
			"left_thigh", "left_knee", "right_thigh", "right_knee"]:
		var idx: int = bone_indices.get(bname, -1)
		if idx < 0 or not pose.has(bname):
			continue
		var tgt: Quaternion = ((pose[bname] as Dictionary)["rot"] as Quaternion).normalized()
		var out_q := tgt
		if cache.has(bname):
			var prev_q: Quaternion = cache[bname]
			if prev_q.dot(tgt) < 0.0:
				tgt = -tgt
			out_q = prev_q.slerp(tgt, alpha).normalized()
		cache[bname] = out_q
		skeleton.set_bone_pose_rotation(idx, out_q)
	st["smooth_bones"] = cache


func _apply_head_look_kv2(
	pose: Dictionary,
	fk: Dictionary,
	skeleton: Skeleton3D,
	bone_indices: Dictionary,
	ball_pos_skel: Vector3,
	w: float
) -> void:
	var mid_tf: Transform3D = fk["middle"]
	var neck_tf: Transform3D = fk["neck"]
	var to_ball := ball_pos_skel - neck_tf.origin
	if to_ball.length_squared() < 0.09:
		return
	var mid_rot := mid_tf.basis.get_rotation_quaternion().normalized()
	var dir_in_mid := (mid_rot.inverse() * to_ball.normalized()).normalized()
	var yaw_a := clampf(atan2(dir_in_mid.x, -dir_in_mid.y), deg_to_rad(-44.0), deg_to_rad(44.0))
	var horiz := maxf(0.05, sqrt(dir_in_mid.x * dir_in_mid.x + dir_in_mid.y * dir_in_mid.y))
	var pitch_a := clampf(-atan2(dir_in_mid.z, horiz), deg_to_rad(-30.0), deg_to_rad(24.0))
	var look_q := (Quaternion(Vector3(0.0, 0.0, 1.0), yaw_a) * Quaternion(Vector3(1.0, 0.0, 0.0), pitch_a)).normalized()
	var anim_q: Quaternion = (pose["neck"] as Dictionary)["rot"]
	if anim_q.dot(look_q) < 0.0:
		look_q = -look_q
	var final_q := anim_q.slerp(look_q, w).normalized()
	(pose["neck"] as Dictionary)["rot"] = final_q
	var neck_idx: int = bone_indices.get("neck", -1)
	if neck_idx >= 0:
		skeleton.set_bone_pose_rotation(neck_idx, final_q)


func _write_arm_bones(skeleton: Skeleton3D, bone_indices: Dictionary, pose: Dictionary) -> void:
	for bname in ["middle", "left_shoulder", "left_elbow", "right_shoulder", "right_elbow"]:
		var idx: int = bone_indices.get(bname, -1)
		if idx < 0 or not pose.has(bname):
			continue
		var entry: Dictionary = pose[bname]
		skeleton.set_bone_pose_rotation(idx, entry["rot"])


func _write_leg_bones(skeleton: Skeleton3D, bone_indices: Dictionary, pose: Dictionary) -> void:
	for bname in ["left_thigh", "left_knee", "right_thigh", "right_knee"]:
		var idx: int = bone_indices.get(bname, -1)
		if idx < 0 or not pose.has(bname):
			continue
		var entry: Dictionary = pose[bname]
		skeleton.set_bone_pose_rotation(idx, entry["rot"])


func _set_smooth_wrist(skeleton: Skeleton3D, side: String, target_q: Quaternion, st: Dictionary, dt: float) -> void:
	if st.is_empty() or dt <= 0.0:
		_Hands.set_wrist_rotation(skeleton, side, target_q)
		return
	var wmap: Dictionary = st.get("smooth_wrists", {})
	var tgt := target_q.normalized()
	var prev_q: Quaternion = wmap.get(side, tgt)
	if prev_q.dot(tgt) < 0.0:
		tgt = -tgt
	var out_q := prev_q.slerp(tgt, 1.0 - exp(-dt * 18.0)).normalized()
	wmap[side] = out_q
	st["smooth_wrists"] = wmap
	_Hands.set_wrist_rotation(skeleton, side, out_q)


func _apply_deflect_wrists(
	skeleton: Skeleton3D,
	fk: Dictionary,
	is_hold: bool,
	has_ball: bool,
	ik_w: float,
	active_arms: Array[String],
	arm_weights: Dictionary,
	touch_pos_skel: Vector3,
	ball_pos_skel: Vector3,
	ball_vel: Vector3,
	st: Dictionary = {},
	dt: float = 0.0
) -> void:
	var left_el: Transform3D = fk["left_elbow"]
	var right_el: Transform3D = fk["right_elbow"]
	var pl: Vector3 = (fk["left_palm"] as Transform3D).origin
	var pr: Vector3 = (fk["right_palm"] as Transform3D).origin

	if is_hold:
		var bpos := ball_pos_skel if has_ball else touch_pos_skel
		var w := 1.0 if has_ball else ik_w
		if w > 0.02:
			var ql := _Hands.aim_wrist_normal(skeleton, "left", left_el, bpos - pl, w, 0.0, 42.0)
			var qr := _Hands.aim_wrist_normal(skeleton, "right", right_el, bpos - pr, w, 0.0, 42.0)
			_set_smooth_wrist(skeleton, "left", ql, st, dt)
			_set_smooth_wrist(skeleton, "right", qr, st, dt)
		else:
			_set_smooth_wrist(skeleton, "left", Quaternion.IDENTITY, st, dt)
			_set_smooth_wrist(skeleton, "right", Quaternion.IDENTITY, st, dt)
		return

	var shot_face := (-ball_vel).normalized() if ball_vel.length_squared() > 1.0 else Vector3.ZERO
	for side_raw in ["left", "right"]:
		var side := String(side_raw)
		if active_arms.has(side) and ik_w > 0.02:
			var sw := ik_w * float(arm_weights.get(side, 1.0))
			var el_tf: Transform3D = left_el if side == "left" else right_el
			var palm_p: Vector3 = pl if side == "left" else pr
			var to_ball := (touch_pos_skel - palm_p).normalized()
			var face_dir := (to_ball * 0.65 + shot_face * 0.35).normalized() if shot_face.length_squared() > 0.5 else to_ball
			var qw := _Hands.aim_wrist_normal(skeleton, side, el_tf, face_dir, sw, 0.0, 42.0)
			_set_smooth_wrist(skeleton, side, qw, st, dt)
		else:
			_set_smooth_wrist(skeleton, side, Quaternion.IDENTITY, st, dt)


func _apply_hold_or_dist_wrists(
	skeleton: Skeleton3D,
	fk: Dictionary,
	st: Dictionary,
	retain_in: String,
	retain_out: String,
	is_dist: bool,
	is_drop_kick: bool,
	frame: int,
	release_frame: int,
	is_high_throw: bool,
	ball_pos_skel: Vector3,
	has_ball: bool,
	inv_scale: float = 1.0,
	dt: float = 0.0
) -> Vector3:
	var left_el: Transform3D = fk["left_elbow"]
	var right_el: Transform3D = fk["right_elbow"]
	var l_sh: Vector3 = (fk["left_shoulder"] as Transform3D).origin
	var r_sh: Vector3 = (fk["right_shoulder"] as Transform3D).origin
	var pl: Vector3 = (fk["left_palm"] as Transform3D).origin
	var pr: Vector3 = (fk["right_palm"] as Transform3D).origin
	var pdist := (pl - pr).length()
	var mid := (pl + pr) * 0.5

	var ret_side := "left" if (retain_in.begins_with("left") or retain_out.begins_with("left")) else "right"
	var oth_side := "right" if ret_side == "left" else "left"

	if is_dist and frame >= release_frame:
		var dt_rel := float(frame - release_frame)
		var decay := clampf(1.0 - dt_rel / 22.0, 0.0, 1.0)
		var decay_s := decay * decay * (3.0 - 2.0 * decay)
		var rel_q: Quaternion = st.get("release_wrist_q", Quaternion.IDENTITY)
		var rel_side := String(st.get("release_side", ret_side))
		if decay_s > 0.01 and not rel_side.is_empty():
			_Hands.set_wrist_rotation(skeleton, rel_side, Quaternion.IDENTITY.slerp(rel_q, decay_s))
			_Hands.set_wrist_rotation(skeleton, "right" if rel_side == "left" else "left", Quaternion.IDENTITY)
		else:
			_Hands.reset_wrists(skeleton)
		return ball_pos_skel

	var sh_vec := r_sh - l_sh
	var two_dir_l := sh_vec.normalized() if sh_vec.length_squared() > 1e-4 else Vector3(1.0, 0.0, 0.0)
	var two_dir_r := -two_dir_l
	var two_dir_ret := two_dir_l if ret_side == "left" else two_dir_r
	var two_dir_oth := two_dir_r if ret_side == "left" else two_dir_l

	var ret_el := left_el if ret_side == "left" else right_el
	var oth_el := right_el if ret_side == "left" else left_el
	var ret_p := pl if ret_side == "left" else pr

	# Wide smooth transition between two-hand hold and one-hand throw/drop-kick.
	var u_wr := clampf((0.76 - pdist) / 0.52, 0.0, 1.0)
	var wr_two_w := u_wr * u_wr * (3.0 - 2.0 * u_wr)

	var rest_palm_n := (ret_el.basis * Vector3(-1.0 if ret_side == "left" else 1.0, 0.0, 0.0)).normalized()
	var one_dir := two_dir_ret
	var max_tw_one := 24.0
	if is_drop_kick:
		one_dir = (rest_palm_n * 0.72 + Vector3(0.0, 0.0, 0.42)).normalized()
		max_tw_one = 22.0
	elif is_dist:
		var to_b := ball_pos_skel - ret_p
		one_dir = to_b.normalized() if to_b.length_squared() > 0.0025 else rest_palm_n
		max_tw_one = 68.0 if is_high_throw else 48.0

	var ret_dir := one_dir.lerp(two_dir_ret, wr_two_w)
	if ret_dir.length_squared() > 1e-4:
		ret_dir = ret_dir.normalized()
	var eff_tw := lerpf(max_tw_one, 26.0, wr_two_w)
	var ret_q := _Hands.aim_wrist_normal(skeleton, ret_side, ret_el, ret_dir, 1.0, 0.0, eff_tw)
	_set_smooth_wrist(skeleton, ret_side, ret_q, st, dt)
	st["release_side"] = ret_side
	st["release_wrist_q"] = ret_q

	if wr_two_w > 0.02:
		var oth_q := _Hands.aim_wrist_normal(skeleton, oth_side, oth_el, two_dir_oth, wr_two_w, 0.0, 28.0)
		_set_smooth_wrist(skeleton, oth_side, oth_q, st, dt)
	else:
		_set_smooth_wrist(skeleton, oth_side, Quaternion.IDENTITY, st, dt)

	if not has_ball:
		return ball_pos_skel
	# Smooth visual ball anchor: midpoint between both gloves when holding two-handed, blending
	# seamlessly onto the throwing palm latex surface as the hands separate for a roll/throw/drop-kick.
	var one_ball_pos := ret_p + ret_dir * (_Ik.BALL_RADIUS * inv_scale + 0.014)
	var u_ball := clampf((0.54 - pdist) / 0.24, 0.0, 1.0)
	var two_ball_w := u_ball * u_ball * (3.0 - 2.0 * u_ball)
	return one_ball_pos.lerp(mid, two_ball_w)
