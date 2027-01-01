class_name KeeperV2Motor
extends RefCounted
# Dedicated Goalkeeper FSM, Ballistic Flight Physics, Motion Warping, and Smooth Pose Blending.
# Separates physical root trajectory (shuffle, pushoff, 3D parabola, grass friction skid)
# from animation pose — eliminating ice-skating, takeoff teleports, and instant upright snaps.

enum State {
	SET_STANCE = 0,
	SHUFFLE = 1,
	REACT_WAIT = 2,
	PUSH_OFF = 3,
	AIRBORNE = 4,
	LANDING_SKID = 5,
	RECOVER = 6,
	HOLDING_BALL = 7,
	JOG = 8,
	APPROACH = 9,
	DISTRIBUTE = 10,
}

const STATE_NAMES := {
	State.SET_STANCE: "Стойка",
	State.SHUFFLE: "Приставной шаг",
	State.REACT_WAIT: "Реакция",
	State.PUSH_OFF: "Толчок",
	State.AIRBORNE: "Полёт (парабола)",
	State.LANDING_SKID: "Приземление (трение)",
	State.RECOVER: "Подъём",
	State.HOLDING_BALL: "Мяч в руках",
	State.JOG: "Бег / перестроение",
	State.APPROACH: "Подбег под прыжок",
	State.DISTRIBUTE: "Ввод мяча (бросок)",
}

const _Clips := preload("res://scripts/keeper_v2/keeper_v2_clips.gd")
const _Brain := preload("res://scripts/keeper_v2/keeper_v2_brain.gd")

const GRAVITY := 9.81
const GRASS_SKID_FRICTION := 11.5  # m/s^2 realistic diving grass deceleration (0.35..0.60 m skid)
const REST_PELVIS_Z := 0.96
const SHUFFLE_MAX_SPEED := 2.90    # m/s exact natural speed of gk_sidestep.anim (1:1 foot grip!)
const JOG_MAX_SPEED := 4.85        # m/s responsive directional jog / run repositioning
const DISTRIBUTE_SAFE_LINE_MARGIN := 0.95 # m in front of GOAL_LINE_Y so arm windup never crosses goal line
const DISTRIBUTE_MAX_YAW := 1.396         # ±80 deg: forbid throwing backward into own goal
const DISTRIBUTE_STEP_OUT_SPEED := 2.45   # m/s calm forward steps off goal line before throwing

var clips: _Clips

# World root state (raw GPF coordinates: +X left, -Y forward, +Z up)
var pos: Vector3 = Vector3(0.0, _Brain.GOAL_LINE_Y - 0.14, 0.0)
var vel: Vector3 = Vector3.ZERO
var yaw: float = 0.0
var state: int = State.SET_STANCE
var state_time: float = 0.0

# Active animation playback & cross-fade
var active_clip_id: String = "idle"
var active_frame: float = 0.0
var playback_rate: float = 1.0
var _prev_pose: Dictionary = {}
var _last_pose_local: Dictionary = {}
var _blend_t: float = 1.0
var _blend_dur: float = 0.14
var _last_pose_world: Dictionary = {}

# Active SavePlan & flight telemetry
var plan: Dictionary = {}
var time_since_plan: float = 0.0
var air_time: float = 0.0
var air_z_start: float = 0.84
var air_pelvis_z: float = 0.84
var _skid_z_offset: float = 0.0
var peak_horiz_speed: float = 0.0
var total_dive_dist: float = 0.0
var dive_start_pos: Vector3 = Vector3.ZERO
var _parabola_points: PackedVector3Array = PackedVector3Array()

var _hold_ball_after_recover: bool = false
var urgent_recover: bool = false
var _loco_mode_is_jog: bool = false
var _loco_clip_lock_t: float = 0.0
var _last_lat_sign: int = 1
var is_rushing_1v1: bool = false
var distribute_target: Vector3 = Vector3.ZERO
var distribute_released: bool = false
var distribute_just_released: bool = false
var _distribute_prev_root_xy: Vector2 = Vector2.ZERO
var _distribute_step_out: bool = false
var _distribute_clip_id: String = "throw_roll"

# Tunables exposed to lab UI
var grass_friction: float = GRASS_SKID_FRICTION
var motion_warp_enabled: bool = true
var time_warp_enabled: bool = true
var body_pitch_adapt_enabled: bool = true


func setup(clip_lib: _Clips) -> void:
	clips = clip_lib
	reset_at(Vector3(0.0, _Brain.GOAL_LINE_Y - 0.14, 0.0), 0.0)


func reset_at(start_pos: Vector3, start_yaw: float = 0.0) -> void:
	pos = Vector3(start_pos.x, start_pos.y, 0.0)
	vel = Vector3.ZERO
	yaw = start_yaw
	state = State.SET_STANCE
	state_time = 0.0
	plan = {}
	time_since_plan = 0.0
	air_time = 0.0
	_skid_z_offset = 0.0
	peak_horiz_speed = 0.0
	total_dive_dist = 0.0
	dive_start_pos = pos
	_parabola_points.clear()
	active_clip_id = "idle"
	active_frame = 0.0
	playback_rate = 1.0
	_blend_t = 1.0
	_hold_ball_after_recover = false
	urgent_recover = false
	_loco_mode_is_jog = false
	_loco_clip_lock_t = 0.0
	_last_lat_sign = 1
	is_rushing_1v1 = false
	distribute_released = false
	distribute_just_released = false
	_distribute_prev_root_xy = Vector2.ZERO
	_distribute_step_out = false
	_distribute_clip_id = "throw_roll"
	_prev_pose = clips.sample_pose_local("idle", 0.0)
	_last_pose_local = _Clips.clone_pose(_prev_pose)
	_last_pose_world = _build_world_pose(_prev_pose)


func can_commit_now() -> bool:
	return state in [State.SET_STANCE, State.SHUFFLE, State.JOG, State.HOLDING_BALL, State.REACT_WAIT, State.APPROACH]


func commit_plan(new_plan: Dictionary) -> void:
	_hold_ball_after_recover = false
	_distribute_step_out = false
	urgent_recover = false
	plan = new_plan
	time_since_plan = 0.0
	dive_start_pos = pos
	peak_horiz_speed = 0.0
	total_dive_dist = 0.0
	_parabola_points.clear()

	var arch := int(plan.get("archetype", _Brain.Archetype.NONE))
	if arch == _Brain.Archetype.NONE or arch == _Brain.Archetype.STAND_WATCH:
		state = State.SET_STANCE
		state_time = 0.0
		_transition_clip("idle", 0.0, 0.14)
		return

	var react_s := float(plan.get("reaction_s", 0.0))
	var app_dur := float(plan.get("approach_dur", 0.0))
	if react_s > 0.015:
		state = State.REACT_WAIT
		state_time = 0.0
	elif app_dur > 0.045:
		state = State.APPROACH
		state_time = 0.0
	else:
		_begin_action_from_plan()


func enter_holding_ball() -> void:
	if state == State.HOLDING_BALL:
		return
	# Never snap to standing idle_ball while mid-air or lying on turf!
	# Keep ball pinned in hands while finishing AIRBORNE -> LANDING_SKID -> RECOVER, then stand with ball.
	if state in [State.PUSH_OFF, State.AIRBORNE, State.LANDING_SKID, State.RECOVER]:
		_hold_ball_after_recover = true
		return
	state = State.HOLDING_BALL
	state_time = 0.0
	vel = Vector3.ZERO
	plan = {}
	_hold_ball_after_recover = false
	_transition_clip("idle_ball", 0.0, 0.18)


func is_action_active() -> bool:
	return state in [State.REACT_WAIT, State.APPROACH, State.PUSH_OFF, State.AIRBORNE, State.LANDING_SKID, State.RECOVER, State.DISTRIBUTE]


func is_distribute_windup() -> bool:
	return state == State.DISTRIBUTE and not _distribute_step_out


func start_distribute(target_pos: Vector3, use_overhand: bool = false) -> void:
	distribute_target = _sanitize_distribute_target(target_pos)
	distribute_released = false
	distribute_just_released = false
	_hold_ball_after_recover = false
	plan = {}
	vel = Vector3.ZERO
	state = State.DISTRIBUTE
	state_time = 0.0
	_distribute_clip_id = "throw_overhand" if (use_overhand and clips.entries.has("throw_overhand")) else "throw_roll"
	var safe_y := _Brain.GOAL_LINE_Y - DISTRIBUTE_SAFE_LINE_MARGIN
	if pos.y > safe_y:
		# Step forward off the goal line holding the ball in front of the chest before arm windup.
		_distribute_step_out = true
		_transition_clip("run_fwd", 0.0, 0.14)
	else:
		_begin_distribute_throw()


func _sanitize_distribute_target(target_pos: Vector3) -> Vector3:
	var dx := target_pos.x - pos.x
	var dy := target_pos.y - pos.y
	var dist := maxf(8.0, Vector2(dx, dy).length())
	if absf(dx) < 0.25 and dy >= -0.35:
		return Vector3(pos.x, pos.y - dist, 0.0)
	var raw_yaw := atan2(dx, -dy) if (dx * dx + dy * dy) > 0.04 else 0.0
	if dy > -0.35 or absf(raw_yaw) > DISTRIBUTE_MAX_YAW:
		var clamped_yaw := clampf(raw_yaw, -DISTRIBUTE_MAX_YAW, DISTRIBUTE_MAX_YAW)
		return Vector3(pos.x + sin(clamped_yaw) * dist, pos.y - cos(clamped_yaw) * dist, 0.0)
	return Vector3(target_pos.x, target_pos.y, 0.0)


func _begin_distribute_throw() -> void:
	_distribute_step_out = false
	distribute_target = _sanitize_distribute_target(distribute_target)
	var look := Vector2(distribute_target.x - pos.x, distribute_target.y - pos.y)
	if look.length_squared() > 0.04:
		yaw = clampf(atan2(look.x, -look.y), -DISTRIBUTE_MAX_YAW, DISTRIBUTE_MAX_YAW)
	var cid := _distribute_clip_id
	if not clips.entries.has(cid):
		cid = "idle_ball"
	var r0 := clips.sample_authored_root(cid, 0.0)
	_distribute_prev_root_xy = Vector2(r0.x, r0.y)
	_transition_clip(cid, 0.0, 0.16)


func get_parabola_points() -> PackedVector3Array:
	return _parabola_points


func get_time_to_impact() -> float:
	if plan.is_empty():
		return 99.0
	return float(plan.get("t_arrival", 0.0)) - time_since_plan


func step(dt: float, stance_target: Dictionary, ball_pos: Vector3, ball_vel: Vector3 = Vector3.ZERO, ball_spin_z: float = 0.0) -> Dictionary:
	state_time += dt
	if not plan.is_empty():
		time_since_plan += dt

	match state:
		State.SET_STANCE, State.SHUFFLE, State.JOG:
			if _hold_ball_after_recover:
				enter_holding_ball()
			else:
				_step_locomotion(dt, stance_target, false)
		State.REACT_WAIT:
			_step_locomotion(dt, stance_target, true)
			if state_time >= float(plan.get("reaction_s", 0.0)):
				var app_dur := float(plan.get("approach_dur", 0.0))
				if app_dur > 0.045:
					state = State.APPROACH
					state_time = 0.0
				else:
					_begin_action_from_plan()
		State.APPROACH:
			# Run/step toward the intercept point on foot until the exact cue when
			# (pushoff + flight to jump apex) equals remaining ball arrival time!
			# On cross claims & backpedaling under lobs (TIP_OVER/SET_CATCH_TOP), allow faster recovery run.
			var app_pos: Vector3 = plan.get("approach_target", stance_target.get("pos", pos))
			var is_pen_chip_app := bool(plan.get("is_penalty_chip", false))
			var app_yaw := float(stance_target.get("yaw", yaw))
			if is_pen_chip_app:
				var look_pc := Vector2(ball_pos.x - pos.x, ball_pos.y - pos.y)
				app_yaw = clampf(atan2(look_pc.x, -look_pc.y), -1.15, 1.15) if look_pc.length_squared() > 0.04 else 0.0
			elif bool(plan.get("is_penalty", false)):
				app_yaw = 0.0
			var app_arch := int(plan.get("archetype", _Brain.Archetype.NONE))
			var app_cap := 4.45 if is_pen_chip_app else (
				1.85 if bool(plan.get("is_penalty", false)) else (
					JOG_MAX_SPEED if app_arch == _Brain.Archetype.CROSS_CLAIM else (
						5.15 if app_arch == _Brain.Archetype.SET_CATCH_LOW else (
							3.05 if (app_arch == _Brain.Archetype.TIP_OVER or app_arch == _Brain.Archetype.SET_CATCH_TOP) else (
								1.30 if absf(ball_spin_z) > 20.0 else 1.85
							)
						)
					)
				)
			)
			_step_locomotion(dt, {"pos": app_pos, "yaw": app_yaw}, true, app_cap)
			var app_dur := float(plan.get("approach_dur", 0.0))
			if state_time >= app_dur:
				_replan_for_apex_takeoff(ball_pos, ball_vel, ball_spin_z)
				_begin_action_from_plan()
		State.PUSH_OFF:
			_step_pushoff(dt)
		State.AIRBORNE:
			_step_airborne(dt)
		State.LANDING_SKID:
			_step_landing_skid(dt)
		State.RECOVER:
			_step_recover(dt, ball_pos)
		State.HOLDING_BALL:
			vel = Vector3.ZERO
			active_frame += dt * 100.0
			# Square chest gently toward the pitch (away from own goal line) while holding the ball.
			yaw = lerp_angle(yaw, clampf(yaw, -0.45, 0.45), clampf(dt * 4.5, 0.0, 1.0))
		State.DISTRIBUTE:
			_step_distribute(dt)

	# Track telemetry
	var hspeed := Vector2(vel.x, vel.y).length()
	if hspeed > peak_horiz_speed:
		peak_horiz_speed = hspeed
	var d_from_start := Vector2(pos.x - dive_start_pos.x, pos.y - dive_start_pos.y).length()
	if d_from_start > total_dive_dist:
		total_dive_dist = d_from_start

	# Sample & cross-fade local pose
	var cur_local := clips.sample_pose_local(active_clip_id, active_frame)

	# During pre-distribute step-out off the goal line, drive legs with run_fwd while keeping
	# torso & both hands cradling the ball in idle_ball pose!
	if state == State.DISTRIBUTE and _distribute_step_out:
		var hold_ref := clips.sample_pose_local("idle_ball", state_time * 100.0)
		for ub in ["middle", "neck", "left_shoulder", "right_shoulder", "left_elbow", "right_elbow"]:
			if cur_local.has(ub) and hold_ref.has(ub):
				cur_local[ub]["rot"] = hold_ref[ub]["rot"]

	# Smooth coordinated upper-body blend during lateral strafe (keeps shoulders & elbows
	# aligned with spine tilt without sharp world-space counter-twist twitching)
	if (active_clip_id == "jog_strafe_l" or active_clip_id == "jog_strafe_r") and state in [State.SHUFFLE, State.JOG]:
		var lat_spd := Vector2(vel.x, vel.y).length()
		var idle_ref := clips.sample_pose_local("idle", active_frame * 0.65)
		var leg_amp := clampf(lat_spd / 1.65, 0.72, 1.0)
		if leg_amp < 0.99:
			cur_local = _Clips.blend_poses(idle_ref, cur_local, leg_amp)
		var upper_w := clampf(lat_spd / 3.80, 0.24, 0.42)
		var body_w := clampf(lat_spd / 2.60, 0.55, 0.78)
		var upper_weights := {
			"body": body_w,
			"middle": upper_w,
			"left_shoulder": upper_w,
			"right_shoulder": upper_w,
			"left_elbow": upper_w,
			"right_elbow": upper_w,
		}
		for ub in upper_weights:
			if cur_local.has(ub) and idle_ref.has(ub):
				var qa: Quaternion = idle_ref[ub]["rot"]
				var qb: Quaternion = cur_local[ub]["rot"]
				if qa.dot(qb) < 0.0:
					qb = -qb
				cur_local[ub]["rot"] = qa.slerp(qb, float(upper_weights[ub])).normalized()
		var zp: Vector3 = cur_local["player"]["pos"]
		var zi: Vector3 = idle_ref["player"]["pos"]
		cur_local["player"]["pos"] = Vector3(zp.x, zp.y, lerpf(zi.z, zp.z, 0.50))

	# During ballistic AIRBORNE flight, smoothly drive vertical pelvis Z by the real parabola!
	if state == State.AIRBORNE and motion_warp_enabled:
		var clip_z := REST_PELVIS_Z + (cur_local["player"]["pos"] as Vector3).z
		var w_par := clampf(air_time / 0.08, 0.0, 1.0)
		var blended_pelvis_z := lerpf(clip_z, air_pelvis_z, w_par)
		cur_local["player"]["pos"] = Vector3(0.0, 0.0, blended_pelvis_z - REST_PELVIS_Z)
		# Athletic diagonal upward torso arc for high top-corner dives (peaks near touch_frame, levels out before landing)
		if body_pitch_adapt_enabled:
			var rec := clips.get_entry(active_clip_id)
			var bias_deg := float(rec.get("body_pitch_bias", 0.0))
			if absf(bias_deg) > 0.5:
				var sign_d := float(int(rec.get("dive_sign", 0)))
				var takeoff_f := float(rec.get("takeoff", 14))
				var land_f := float(rec.get("landing", 100))
				var u := clampf((active_frame - takeoff_f) / maxf(10.0, land_f - takeoff_f), 0.0, 1.0)
				var env := sin(u * PI)
				var roll_rad := deg_to_rad(bias_deg * env * -sign_d)
				var bq: Quaternion = cur_local["body"]["rot"]
				cur_local["body"]["rot"] = (Quaternion(Vector3(0.0, 1.0, 0.0), roll_rad) * bq).normalized()
	elif absf(_skid_z_offset) > 0.002:
		_skid_z_offset = lerpf(_skid_z_offset, 0.0, clampf(dt * 14.0, 0.0, 1.0))
		var cur_p: Vector3 = cur_local["player"]["pos"]
		cur_local["player"]["pos"] = Vector3(cur_p.x, cur_p.y, cur_p.z + _skid_z_offset)

	if _blend_t < 1.0:
		_blend_t = minf(1.0, _blend_t + dt / maxf(0.01, _blend_dur))
		var smooth := _blend_t * _blend_t * (3.0 - 2.0 * _blend_t)
		cur_local = _Clips.blend_poses(_prev_pose, cur_local, smooth)

	_last_pose_local = _Clips.clone_pose(cur_local)
	_last_pose_world = _build_world_pose(cur_local)
	return _last_pose_world


func _replan_for_apex_takeoff(ball_pos: Vector3, ball_vel: Vector3, ball_spin_z: float = 0.0) -> void:
	# Re-solve exact ballistic launch from the keeper's NEW post-approach foot position so the jump
	# reaches its maximum amplitude (apex) at the exact millisecond the ball arrives!
	var arch := int(plan.get("archetype", _Brain.Archetype.NONE))
	if arch == _Brain.Archetype.CROSS_CLAIM:
		var ip: Vector3 = plan.get("intercept_pos", ball_pos)
		var t_rem := maxf(0.18, float(plan.get("t_arrival", 0.5)) - time_since_plan)
		var push_d := float(plan.get("pushoff_dur", 0.14))
		var air_t := maxf(0.20, t_rem - push_d)
		var d2 := Vector2(ip.x - pos.x, ip.y - pos.y)
		var v_h := clampf(d2.length() / maxf(0.20, air_t), 0.0, 4.2)
		var dn := d2.normalized() if d2.length_squared() > 0.002 else Vector2.ZERO
		var vz := clampf(float((plan.get("launch_vel", Vector3.ZERO) as Vector3).z), 2.35, 3.80)
		plan["launch_vel"] = Vector3(dn.x * v_h, dn.y * v_h, vz)
		plan["air_time_to_touch"] = air_t
		return

	if ball_vel.length_squared() < 1.0 or not plan.has("cfg"):
		return
	var cfg_now: Dictionary = (plan["cfg"] as Dictionary).duplicate()
	cfg_now["reaction_scale"] = 0.0
	cfg_now["skip_approach"] = true
	cfg_now["ball_spin_z"] = ball_spin_z
	if bool(plan.get("is_lob", false)):
		cfg_now["was_lob_plan"] = true
	if bool(plan.get("is_penalty_chip", false)):
		cfg_now["was_penalty_chip"] = true
	if bool(plan.get("penalty_guessed_right", false)):
		cfg_now["was_penalty_guessed_right"] = true
	var fresh := _Brain.plan_save(pos, yaw, ball_pos, ball_vel, cfg_now)
	if bool(fresh.get("valid", false)):
		var f_arch := int(fresh.get("archetype", _Brain.Archetype.NONE))
		if f_arch != _Brain.Archetype.NONE and f_arch != _Brain.Archetype.STAND_WATCH:
			plan = fresh
			time_since_plan = 0.0
			dive_start_pos = pos


func _begin_action_from_plan() -> void:
	var arch := int(plan.get("archetype", _Brain.Archetype.NONE))
	var cid := String(plan.get("clip_id", "idle"))
	var rec := clips.get_entry(cid)
	var push_f := float(rec.get("pushoff", 0))
	var takeoff_f := float(rec.get("takeoff", 0))
	var touch_f := float(rec.get("touch", 30))

	if arch == _Brain.Archetype.REFLEX_FOOT_BLOCK or (arch == _Brain.Archetype.PARRY_CLOSE and cid == "idle"):
		# Stay planted (with quick lateral step if off-center) while IK fires two-hand parry or standing kick-block!
		state = State.LANDING_SKID
		state_time = 0.0
		vel = (plan.get("launch_vel", Vector3.ZERO) as Vector3) * (0.85 if arch == _Brain.Archetype.PARRY_CLOSE else 0.65)
		vel.z = 0.0
		_transition_clip("idle", 0.0, 0.08)
		return

	# Compute playback speed for pushoff & flight so touch_frame hits at exact t_arrival!
	var push_dur := maxf(0.04, float(plan.get("pushoff_dur", 0.10)))
	var push_frames := maxf(1.0, takeoff_f - push_f)
	playback_rate = clampf((push_frames / 100.0) / push_dur, 0.85, 2.5) if time_warp_enabled else 1.0

	state = State.PUSH_OFF
	state_time = 0.0
	var is_power_dive := arch in [_Brain.Archetype.COLLAPSE_SAVE, _Brain.Archetype.POWER_DIVE_LOW, _Brain.Archetype.POWER_DIVE_MID, _Brain.Archetype.POWER_DIVE_HIGH]
	var snap_blend := 0.045 if (is_power_dive or bool(plan.get("is_penalty", false))) else 0.075
	_transition_clip(cid, push_f, snap_blend)

	# Precompute preview parabola points for lab visualization (matches asymmetric dive gravity 1:1!)
	_parabola_points.clear()
	if bool(plan.get("is_ballistic", false)):
		var lv: Vector3 = plan.get("launch_vel", Vector3.ZERO)
		var pz_sim := float(plan.get("pelvis_z0", 0.84))
		var vz_sim := lv.z
		var px_sim := pos.x
		var py_sim := pos.y
		var g_up := float(plan.get("dive_g_up", GRAVITY))
		var g_down := float(plan.get("dive_g_down", GRAVITY))
		for i in 38:
			_parabola_points.append(Vector3(px_sim, py_sim, maxf(0.16, pz_sim)))
			if pz_sim < 0.18 and i > 2:
				break
			var dt_p := 0.025
			vz_sim -= (g_up if vz_sim > 0.0 else g_down) * dt_p
			px_sim += lv.x * dt_p
			py_sim += lv.y * dt_p
			pz_sim += vz_sim * dt_p


func _step_locomotion(dt: float, stance_target: Dictionary, preserve_state: bool = false, speed_cap: float = 99.0) -> void:
	var target_pos: Vector3 = stance_target.get("pos", pos)
	var target_yaw: float = float(stance_target.get("yaw", 0.0))
	var rushing := bool(stance_target.get("rushing", false))
	is_rushing_1v1 = rushing and (not preserve_state)
	yaw = lerp_angle(yaw, target_yaw, clampf(dt * (12.0 if rushing else 9.0), 0.0, 1.0))
	_loco_clip_lock_t = maxf(0.0, _loco_clip_lock_t - dt)

	var diff := Vector3(target_pos.x - pos.x, target_pos.y - pos.y, 0.0)
	var dist := diff.length()
	var is_moving := (state == State.SHUFFLE or state == State.JOG)

	# Compute local direction early so forward/backward moves use a decisive position deadband
	# (real keepers don't slowly treadmill 1.5m/s to chase tiny 20cm depth changes; they wait until ~0.6m
	# and then make a crisp natural-speed reposition straight to the target!)
	var move_dir := (diff / dist) if dist > 1e-4 else Vector3.ZERO
	var cos_y := cos(-yaw)
	var sin_y := sin(-yaw)
	var local_lat := move_dir.x * cos_y - move_dir.y * sin_y
	var local_fwd := -move_dir.x * sin_y - move_dir.y * cos_y
	var abs_lat := absf(local_lat)
	var abs_fwd := absf(local_fwd)
	# Strict lateral cone (±23°) so pure-lateral tracking uses calm continuous jog_strafe_l/r!
	var is_pure_lateral := (not rushing) and (abs_lat > abs_fwd * 2.35)
	var start_thresh := 0.14 if rushing else (0.26 if is_pure_lateral else 0.52)
	var move_thresh := 0.08 if is_moving else start_thresh

	if dist > move_thresh:
		if abs_lat > 0.08:
			_last_lat_sign = 1 if local_lat >= 0.0 else -1

		# Use brisk continuous jog_strafe_l/r for lateral tracking (quick athletic footwork, compact arms),
		# and full 8-way directional JOG for forward/backward/diagonal repositioning & 1v1 rush-out.
		_loco_mode_is_jog = true

		# Pick directional clip FIRST so ground velocity stays anchored to the clip's natural stride speed!
		var est_spd := Vector2(vel.x, vel.y).length()
		var rush_max := float(stance_target.get("max_speed", JOG_MAX_SPEED)) if rushing else JOG_MAX_SPEED
		var desired_clip := _pick_locomotion_clip(local_lat, local_fwd, true, maxf(est_spd, rush_max if rushing else dist * 4.5))
		var desired_nat := float(clips.get_entry(desired_clip).get("natural_speed", 2.05))

		var max_spd := minf(speed_cap, rush_max if not is_pure_lateral else 4.10)
		var desired_speed := 0.0
		if rushing:
			desired_speed = max_spd
		elif is_pure_lateral:
			# Crisp athletic lateral footwork (1.85..4.10 m/s) — keeps pace with fast dribblers without slow-mo steps!
			desired_speed = clampf(dist * 4.4 + 1.35, minf(max_spd, 1.85), max_spd)
		else:
			var min_cruise := minf(max_spd, desired_nat * 0.96)
			desired_speed = clampf(dist * 5.6 + 1.15, min_cruise, max_spd)
		# Never overshoot target in a single tick
		desired_speed = minf(desired_speed, dist / maxf(dt, 0.01))
		var desired_v := move_dir * desired_speed
		vel = vel.lerp(desired_v, clampf(dt * (18.0 if rushing else 16.0), 0.0, 1.0))
		pos += vel * dt

		var cur_speed := Vector2(vel.x, vel.y).length()
		var desired_state := State.SHUFFLE if is_pure_lateral else State.JOG
		if not preserve_state:
			state = desired_state

		if active_clip_id != desired_clip:
			var cur_cat := String(clips.get_entry(active_clip_id).get("category", ""))
			var from_loco := (cur_cat == "sidestep" or cur_cat == "jog")
			var allow_switch := (not from_loco) or (_loco_clip_lock_t <= 0.0)
			if allow_switch:
				var start_f := 0.0
				if from_loco:
					# Phase-sync gait cycle so legs transition smoothly without double-stepping!
					var cur_len := float(maxi(1, int(clips.get_entry(active_clip_id).get("frame_count", 50)) - 1))
					var next_len := float(maxi(1, int(clips.get_entry(desired_clip).get("frame_count", 72)) - 1))
					start_f = fposmod(active_frame / cur_len, 1.0) * next_len
				_transition_clip(desired_clip, start_f, 0.16 if from_loco else 0.12)
				_loco_clip_lock_t = 0.14

		var nat_spd := float(clips.get_entry(active_clip_id).get("natural_speed", 2.2))
		# Keep stride playback rate locked to real ground speed, never dropping lateral footwork into slow-motion!
		var min_rate := 0.92 if (active_clip_id == "jog_strafe_l" or active_clip_id == "jog_strafe_r") else 0.50
		var speed_ratio := clampf(cur_speed / maxf(0.8, nat_spd), min_rate, 1.95)
		active_frame += dt * 100.0 * speed_ratio
	else:
		_loco_mode_is_jog = false
		# Plant feet crisply when entering SET_STANCE instead of sliding 20-30cm in idle pose!
		vel = vel.lerp(Vector3.ZERO, clampf(dt * 36.0, 0.0, 1.0))
		if vel.length_squared() < 0.04:
			vel = Vector3.ZERO
		pos += vel * dt
		if not preserve_state and state != State.SET_STANCE:
			state = State.SET_STANCE
			_transition_clip("idle", 0.0, 0.14)
		elif preserve_state and active_clip_id != "idle":
			_transition_clip("idle", 0.0, 0.14)
		active_frame += dt * 100.0


func _pick_locomotion_clip(local_lat: float, local_fwd: float, is_jog: bool, speed: float = 2.5) -> String:
	var side_l := (_last_lat_sign >= 0)
	if not is_jog:
		return "sidestep_l" if side_l else "sidestep_r"
	var abs_lat := absf(local_lat)
	var abs_fwd := absf(local_fwd)
	if local_fwd < 0.0:
		if abs_lat < abs_fwd * 0.48:
			return "jog_back"
		if abs_lat <= abs_fwd * 1.85:
			return "jog_back_diag_l" if side_l else "jog_back_diag_r"
		return "jog_strafe_l" if side_l else "jog_strafe_r"
	else:
		if abs_lat < abs_fwd * 0.48:
			return "sprint_fwd" if speed > 4.25 else "run_fwd"
		if abs_lat <= abs_fwd * 1.85:
			return "jog_fwd_diag_l" if side_l else "jog_fwd_diag_r"
		return "jog_strafe_l" if side_l else "jog_strafe_r"


func _step_pushoff(dt: float) -> void:
	var rec := clips.get_entry(active_clip_id)
	var takeoff_f := float(rec.get("takeoff", 10))
	var push_dur := maxf(0.03, float(plan.get("pushoff_dur", 0.10)))
	var lv: Vector3 = plan.get("launch_vel", Vector3.ZERO)

	# Athletic explosive power-step push-off (immediate front-loaded burst instead of sluggish linear ramp!)
	var ramp := clampf(state_time / push_dur, 0.0, 1.0)
	var ease_push := 0.22 + 0.78 * sqrt(ramp)
	if plan.has("dive_yaw"):
		yaw = lerp_angle(yaw, float(plan["dive_yaw"]), clampf(dt * 14.0, 0.0, 1.0))
	var arch_p := int(plan.get("archetype", _Brain.Archetype.NONE))
	var push_scale := 0.70 if arch_p >= _Brain.Archetype.POWER_DIVE_LOW else 0.36
	vel = Vector3(lv.x * push_scale * ease_push, lv.y * push_scale * ease_push, 0.0)
	pos += vel * dt
	active_frame += dt * 100.0 * playback_rate

	if state_time >= push_dur or active_frame >= takeoff_f:
		# Launch into AIRBORNE ballistic flight (or grounded catch follow-through)
		var is_ballistic := bool(plan.get("is_ballistic", false))
		var touch_f := float(rec.get("touch", 40))
		var rem_time := maxf(0.14, float(plan.get("t_arrival", 0.4)) - time_since_plan)
		var rem_frames := maxf(4.0, touch_f - active_frame)
		var fast_warp := (arch_p == _Brain.Archetype.POWER_DIVE_LOW or arch_p == _Brain.Archetype.COLLAPSE_SAVE or arch_p == _Brain.Archetype.RUSH_SMOTHER or not is_ballistic)
		var max_rate := 2.35 if fast_warp else 2.15
		var min_rate := 0.90 if is_ballistic else 0.45
		playback_rate = clampf((rem_frames / 100.0) / rem_time, min_rate, max_rate) if time_warp_enabled else 1.0

		if is_ballistic:
			state = State.AIRBORNE
			state_time = 0.0
			air_time = 0.0
			vel = lv
			air_z_start = float(plan.get("pelvis_z0", 0.84))
			air_pelvis_z = air_z_start
		else:
			state = State.LANDING_SKID
			state_time = 0.0
			vel = Vector3(lv.x * 0.35, lv.y * 0.35, 0.0)


func _step_airborne(dt: float) -> void:
	var rec := clips.get_entry(active_clip_id)
	var landing_f := float(rec.get("landing", 90))
	var touch_f := float(rec.get("touch", 50))
	var arch := int(plan.get("archetype", _Brain.Archetype.POWER_DIVE_MID))
	var g_up := float(plan.get("dive_g_up", GRAVITY))
	var g_down := float(plan.get("dive_g_down", GRAVITY))

	air_time += dt
	# Crisp athletic 3D dive parabola:
	# - On ascent and right up to ball contact, stay on a clean athletic arc so hands never drop early!
	# - Once descending past touch_f, pull decisively down with g_down to eliminate floaty moon-gravity hang!
	var g_eff := g_up
	if vel.z <= 0.0:
		g_eff = g_down if (active_frame >= touch_f - 4.0) else lerpf(g_up, g_down, 0.35)
	vel.z -= g_eff * dt
	if vel.z < 0.0 and arch == _Brain.Archetype.POWER_DIVE_HIGH:
		var post_apex_drag := maxf(0.0, 1.0 - 0.55 * dt)
		vel.x *= post_apex_drag
		vel.y *= post_apex_drag
	pos.x += vel.x * dt
	pos.y += vel.y * dt
	air_pelvis_z += vel.z * dt

	# Keep post-touch tuck & landing snappy (1.22x on dives / 1.28x on penalties) instead of drifting in slow-mo!
	if active_frame >= touch_f:
		var land_rate := 1.28 if bool(plan.get("is_penalty", false)) else 1.18
		playback_rate = lerpf(playback_rate, land_rate, clampf(dt * 8.0, 0.0, 1.0))
	var next_f := active_frame + dt * 100.0 * playback_rate
	active_frame = minf(next_f, landing_f)

	# Landing height: horizontal dives land on hip (~0.20 m), vertical jumps land on feet (~0.78 m)
	var land_pelvis_z := 0.78 if arch in [
		_Brain.Archetype.SET_CATCH_TOP,
		_Brain.Archetype.TIP_OVER,
		_Brain.Archetype.CROSS_CLAIM,
	] else 0.20

	var touched_turf := (air_pelvis_z <= land_pelvis_z and vel.z <= 0.0 and air_time > 0.12)
	if touched_turf or air_time > 1.15:
		# Compute exact residual Z offset so LANDING_SKID starts at the exact same pelvis height (zero pop!)
		var cur_clip_z := REST_PELVIS_Z + (clips.sample_pose_local(active_clip_id, active_frame)["player"]["pos"] as Vector3).z
		_skid_z_offset = air_pelvis_z - cur_clip_z
		air_pelvis_z = land_pelvis_z
		# Turf impact absorbs part of horizontal momentum proportionally to vertical landing speed
		# (steep high-dive drops lose ~30..35% on impact; low skimming dives keep ~80% for a natural slide)
		var impact_vz := absf(vel.z)
		var impact_keep := clampf(1.0 - impact_vz * 0.055, 0.62, 0.88)
		vel.x *= impact_keep
		vel.y *= impact_keep
		vel.z = 0.0
		state = State.LANDING_SKID
		state_time = 0.0
		playback_rate = 1.0


func _step_landing_skid(dt: float) -> void:
	var rec := clips.get_entry(active_clip_id)
	var getup_f := float(rec.get("getup", 140))
	var end_f := float(maxi(1, int(rec.get("frame_count", 60)) - 1))

	# Natural grass friction deceleration (NO constant-velocity sliding!)
	var hspeed := Vector2(vel.x, vel.y).length()
	if hspeed > 0.02:
		var next_s := maxf(0.0, hspeed - grass_friction * dt)
		var sc := next_s / hspeed
		vel.x *= sc
		vel.y *= sc
	else:
		vel = Vector3.ZERO
	pos.x += vel.x * dt
	pos.y += vel.y * dt
	var touch_f := float(rec.get("touch", 0))
	var is_grounded_catch := not bool(plan.get("is_ballistic", false))
	if is_grounded_catch and touch_f > 0.0 and active_frame < touch_f:
		active_frame = minf(end_f, active_frame + dt * 100.0 * playback_rate)
	else:
		playback_rate = lerpf(playback_rate, 1.0, clampf(dt * 8.0, 0.0, 1.0))
		active_frame = minf(end_f, active_frame + dt * 100.0 * playback_rate)

	var arch := int(plan.get("archetype", _Brain.Archetype.NONE))
	if arch == _Brain.Archetype.REFLEX_FOOT_BLOCK or (arch == _Brain.Archetype.PARRY_CLOSE and active_clip_id == "idle"):
		if state_time >= 0.42:
			plan = {}
			if _hold_ball_after_recover:
				_hold_ball_after_recover = false
				state = State.HOLDING_BALL
				state_time = 0.0
				vel = Vector3.ZERO
				_transition_clip("idle_ball", 0.0, 0.18)
			else:
				state = State.SET_STANCE
				state_time = 0.0
		return

	if active_frame >= getup_f or active_frame >= end_f - 0.5:
		state = State.RECOVER
		state_time = 0.0
		vel = Vector3.ZERO
		if bool(rec.get("needs_getup", false)):
			# Seamlessly chain into 000_stand_up_from_front.anim (never snap upright!)
			_transition_clip("getup_front", 0.0, 0.14)


func _step_recover(dt: float, ball_pos: Vector3) -> void:
	var rec := clips.get_entry(active_clip_id)
	var end_f := float(maxi(1, int(rec.get("frame_count", 60)) - 1))
	vel = vel.lerp(Vector3.ZERO, clampf(dt * 12.0, 0.0, 1.0))
	pos += vel * dt
	var rec_speed := 1.38 if urgent_recover else 1.0
	active_frame = minf(end_f, active_frame + dt * 100.0 * rec_speed)

	# Smoothly turn back toward the pitch (when holding ball) or live ball as keeper finishes rising
	if _hold_ball_after_recover:
		if active_frame > end_f * 0.55:
			yaw = lerp_angle(yaw, clampf(yaw, -0.45, 0.45), clampf(dt * 5.0, 0.0, 1.0))
	else:
		var look := Vector2(ball_pos.x - pos.x, ball_pos.y - pos.y)
		if look.length_squared() > 0.04 and active_frame > end_f * 0.65:
			yaw = lerp_angle(yaw, clampf(atan2(look.x, -look.y), -1.15, 1.15), clampf(dt * 4.5, 0.0, 1.0))

	if active_frame >= end_f - 0.5:
		plan = {}
		if _hold_ball_after_recover:
			_hold_ball_after_recover = false
			state = State.HOLDING_BALL
			state_time = 0.0
			vel = Vector3.ZERO
			_transition_clip("idle_ball", 0.0, 0.18)
		else:
			state = State.SET_STANCE
			state_time = 0.0
			_transition_clip("idle", 0.0, 0.18)


func _step_distribute(dt: float) -> void:
	distribute_just_released = false
	if _distribute_step_out:
		var safe_y := _Brain.GOAL_LINE_Y - DISTRIBUTE_SAFE_LINE_MARGIN
		var look_s := Vector2(distribute_target.x - pos.x, distribute_target.y - pos.y)
		var step_yaw := clampf(atan2(look_s.x, -look_s.y), -0.42, 0.42) if look_s.length_squared() > 0.04 else 0.0
		yaw = lerp_angle(yaw, step_yaw, clampf(dt * 10.0, 0.0, 1.0))
		var step_dir := Vector3(sin(yaw), -cos(yaw), 0.0)
		if step_dir.y > -0.75:
			step_dir = Vector3(step_dir.x * 0.4, -1.0, 0.0).normalized()
		vel = vel.lerp(step_dir * DISTRIBUTE_STEP_OUT_SPEED, clampf(dt * 14.0, 0.0, 1.0))
		pos.x += vel.x * dt
		pos.y += vel.y * dt
		var nat_spd := float(clips.get_entry(active_clip_id).get("natural_speed", 3.95))
		var spd_ratio := clampf(Vector2(vel.x, vel.y).length() / maxf(0.8, nat_spd), 0.55, 1.35)
		active_frame += dt * 100.0 * spd_ratio
		if pos.y <= safe_y:
			_begin_distribute_throw()
		return

	var rec := clips.get_entry(active_clip_id)
	var touch_f := float(rec.get("touch", 74))
	var end_f := float(maxi(1, int(rec.get("frame_count", 136)) - 1))

	var look := Vector2(distribute_target.x - pos.x, distribute_target.y - pos.y)
	if not distribute_released and look.length_squared() > 0.04:
		var target_yaw := clampf(atan2(look.x, -look.y), -DISTRIBUTE_MAX_YAW, DISTRIBUTE_MAX_YAW)
		yaw = lerp_angle(yaw, target_yaw, clampf(dt * 8.0, 0.0, 1.0))

	active_frame = minf(end_f, active_frame + dt * 100.0 * 1.10)
	# Apply clip's authentic forward step root displacement (rotated by keeper yaw) so feet grip turf!
	var cur_r := clips.sample_authored_root(active_clip_id, active_frame)
	var cur_xy := Vector2(cur_r.x, cur_r.y)
	var delta_local := cur_xy - _distribute_prev_root_xy
	_distribute_prev_root_xy = cur_xy
	var rot_q := Quaternion(Vector3(0.0, 0.0, 1.0), yaw)
	var delta_w := rot_q * Vector3(delta_local.x, delta_local.y, 0.0)
	pos.x += delta_w.x
	pos.y += delta_w.y
	vel = delta_w / maxf(dt, 0.01)

	if not distribute_released and active_frame >= touch_f:
		distribute_released = true
		distribute_just_released = true

	if active_frame >= end_f - 0.5:
		vel = Vector3.ZERO
		state = State.SET_STANCE
		state_time = 0.0
		_transition_clip("idle", 0.0, 0.18)


func _transition_clip(next_id: String, start_frame: float, blend_dur: float) -> void:
	if clips == null:
		return
	_prev_pose = _Clips.clone_pose(_last_pose_local) if not _last_pose_local.is_empty() else clips.sample_pose_local(active_clip_id, active_frame)
	active_clip_id = next_id
	active_frame = start_frame
	_blend_dur = maxf(0.02, blend_dur)
	_blend_t = 0.0


func _build_world_pose(local_pose: Dictionary) -> Dictionary:
	var out := _Clips.clone_pose(local_pose)
	var lp: Vector3 = local_pose["player"]["pos"]
	var rot_q := Quaternion(Vector3(0.0, 0.0, 1.0), yaw)
	var world_sway := rot_q * Vector3(lp.x, lp.y, 0.0)
	out["player"]["pos"] = Vector3(pos.x + world_sway.x, pos.y + world_sway.y, lp.z)
	out["player"]["rot"] = rot_q
	return out
