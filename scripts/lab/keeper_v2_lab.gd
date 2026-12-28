extends Node3D
# Interactive 3D Goalkeeper v2 Sandbox (scenes/lab/keeper_v2_lab.tscn).
# Prototypes the ground-up Keeper v2 architecture across 4 scenario suites:
#   0: Пенальти (click anywhere in the goal to shoot, or zone presets / auto-series)
#   1: Удары с игры (bisector-arc sidestepping, close foot-block, collapse, long top-corner, lob)
#   2: Навесы (aerial cross-claim run-out & jump vs staying on line)
#   3: Арена 1v1 (FIFA-style playable striker dribbling vs rushing/smothering Keeper v2)
# Runs at deterministic 100 Hz (10 ms fixed step) ready for 1:1 C++ porting into gpf_core.

const _Hands := preload("res://scripts/match/gpf_hands.gd")
const _Clips := preload("res://scripts/keeper_v2/keeper_v2_clips.gd")
const _Brain := preload("res://scripts/keeper_v2/keeper_v2_brain.gd")
const _Motor := preload("res://scripts/keeper_v2/keeper_v2_motor.gd")
const _Ik := preload("res://scripts/keeper_v2/keeper_v2_ik.gd")
const _Contact := preload("res://scripts/keeper_v2/keeper_v2_contact.gd")
const RUNTIME_SCENE := preload("res://scenes/gpf_runtime.tscn")
const MATCH_FIXTURE := preload("res://tests/match_package_fixture.gd")
const BODY_SCENE := "res://assets/models/gpf_fullbody.glb"
const BALL_SCENE := "res://assets/models/gpf_ball.glb"
const BALL_TEXTURE := "res://assets/gpf/media/objects/balls/ball.jpg"
const GOALIE_KIT := "res://assets/models/players/goalie_kit.png"
const OUTFIELD_KIT := "res://assets/models/gpf_fullbody_gpf_kit.png"
const SKIN_TEX := "res://assets/models/players/skin01.png"
const SKIN_OUTFIELD_TEX := "res://assets/models/players/skin02.png"
const HAIR_TEX := "res://assets/models/players/hair/darkblonde.png"

const MATCH_GOAL_X := 55.0
const MATCH_TO_LAB_ROT := Quaternion(Vector3(0.0, 0.0, 1.0), PI * 0.5)
const LAB_TO_MATCH_ROT := Quaternion(Vector3(0.0, 0.0, 1.0), -PI * 0.5)

# Raw GPF -> Godot world basis (+X left -> -X, -Y forward -> -Z, +Z up -> +Y).
const RAW_TO_WORLD := Basis(
	Vector3(-1.0, 0.0, 0.0),
	Vector3(0.0, 0.0, 1.0),
	Vector3(0.0, 1.0, 0.0)
)

const GOAL_LINE_Y := _Brain.GOAL_LINE_Y
const GOAL_HALF_W := _Brain.GOAL_HALF_W
const GOAL_HEIGHT := _Brain.GOAL_HEIGHT
const GOAL_DEPTH := 2.4
const BALL_RADIUS := _Brain.BALL_RADIUS
const SIM_DT := 0.01

const ZONE_LABELS := {
	-3: "Всегда угадывает",
	-2: "По мячу (реакция)",
	-1: "Угадайка ИИ",
	0: "Низ-Л",
	1: "Сред-Л",
	2: "Верх-Л",
	3: "Низ-П",
	4: "Сред-П",
	5: "Верх-П",
	6: "Центр",
}

const ARENA_FK_SPOTS := [
	{"name": "20м центр",  "match_pos": Vector3(35.0,  0.0, 0.0)},
	{"name": "21м левее",  "match_pos": Vector3(34.0,  6.5, 0.0)},
	{"name": "21м правее", "match_pos": Vector3(34.0, -6.5, 0.0)},
	{"name": "25м центр",  "match_pos": Vector3(30.0,  2.0, 0.0)},
]

const ARENA_CORNER_SPOTS := [
	{"name": "Левый угол",  "match_pos": Vector3(54.8,  35.8, 0.0)},
	{"name": "Правый угол", "match_pos": Vector3(54.8, -35.8, 0.0)},
]

const CAM_PRESETS := [
	{"name": "Бьющий",     "pivot": Vector3(0.0, 1.25, 0.4),  "yaw": 0.0,   "pitch": 0.16, "dist": 13.8, "fov": 44.0},
	{"name": "Спереди",    "pivot": Vector3(0.0, 1.15, 0.2),  "yaw": 0.0,   "pitch": 0.12, "dist": 7.4,  "fov": 44.0},
	{"name": "Сбоку",      "pivot": Vector3(0.0, 1.10, 0.1),  "yaw": 1.52,  "pitch": 0.08, "dist": 8.4,  "fov": 44.0},
	{"name": "За воротами","pivot": Vector3(0.0, 1.25, -0.4), "yaw": 3.14,  "pitch": 0.20, "dist": 6.4,  "fov": 44.0},
	{"name": "Трансляция", "pivot": Vector3(0.0, 0.90, -9.5), "yaw": -1.57, "pitch": 0.48, "dist": 32.0, "fov": 36.0},
]

# Keeper v2 core modules
var clips := _Clips.new()
var motor := _Motor.new()
var ik := _Ik.new()
var initialized: bool = false

# Simulation state (raw GPF coordinates)
var sim_time_scale: float = 1.0
var paused: bool = false
var _accum: float = 0.0

var mode_tab: int = 3 # 0 = Penalties, 1 = Open Play, 2 = Crosses, 3 = Arena 1v1
enum OpenPlayStage {
	PLACE_BALL = 0,
	SHOT_ACTIVE = 1,
}
var open_play_stage: int = OpenPlayStage.PLACE_BALL
var _open_play_ball_origin: Vector3 = Vector3(5.5, -14.5, BALL_RADIUS)

# Arena 1v1 (REAL C++ GpfRuntimeNode footballer vs Keeper v2!)
var _arena_runtime: Node = null
var _arena_human_id: int = -1
var _arena_striker_id: int = -1
var _arena_defender_id: int = -1
var arena_defender_mode: bool = false
var _arena_input_slots: Dictionary = {}
var _arena_held_dirs := {0: false, 1: false, 2: false, 3: false}
var _arena_kb_actions: Dictionary = {} # fn (4..15) -> bool
var _arena_test_direct_cpp_input: bool = false
var _arena_last_snap: Dictionary = {}
var _prev_arena_snap: Dictionary = {}
var _arena_cpp_pose: Dictionary = {}
var _prev_arena_cpp_pose: Dictionary = {}
var _arena_opp_pose: Dictionary = {}
var _prev_arena_opp_pose: Dictionary = {}
var _prev_arena_att_pos: Vector3 = Vector3(0.0, -21.5, 0.0)
var arena_def_pos: Vector3 = Vector3(0.0, -21.0, 0.0)
var _prev_arena_def_pos: Vector3 = Vector3(0.0, -21.0, 0.0)
var arena_def_vel: Vector3 = Vector3.ZERO
var _arena_opp_anim: String = ""
var _arena_opp_func: int = 0
var _def_hold_timer: float = 0.0
var defender_hold_target: float = 2.5
var _def_last_touch_player_id: int = -1
var _def_round_outcome: String = ""
var _def_reset_delay: float = 1.5
var _def_spawn_preset: String = "center"
var _prev_ball_pos: Vector3 = Vector3(0.0, -10.45, BALL_RADIUS)
var _prev_ball_rot: Quaternion = Quaternion.IDENTITY
var _prev_keeper_pose: Dictionary = {}
var _arena_cam_look_w: Vector3 = Vector3.ZERO
var _arena_cam_look_ready: bool = false
var _arena_cpp_anim: String = ""
var _arena_cpp_func: int = 0
var _arena_last_touch_tick: int = -1
var _arena_shot_active: bool = false
var _arena_contact_cooldown: float = 0.0
var _arena_rush_grace_timer: float = 0.0
var _arena_charge_ratio: float = 0.0
var _arena_shooter_telegraphed: bool = false
var _arena_last_shot_speed: float = 0.0
var _arena_stick_raw := Vector2.ZERO
var _arena_stick_slot: int = -1
var _arena_event_sticks: Dictionary = {} # dev -> Vector2(sx, sy)
var _arena_last_dir_match := Vector2.ZERO
var _arena_last_screen_v := Vector2.ZERO
var _arena_chip_demo: Dictionary = {} # {active, mode, t, slowed, kicked, prev_cam}
var _arena_set_piece_kind: int = 0 # 0 = open play, 6 = Penalty (P), 3 = Free Kick (F), 4 = Corner (K)
var _arena_fk_spot_idx: int = 0
var _arena_fk_last_match_pos: Vector3 = Vector3(35.0, 0.0, 0.0)
var _arena_corner_spot_idx: int = 0
var _arena_sp_cam_hold: float = 0.0
var _arena_sp_curl: float = 0.0
var _arena_sp_low_shot: bool = false
var _arena_sp_committed: bool = false
var _arena_was_in_sp_aim: bool = false
var _arena_wall_ids: PackedInt32Array = PackedInt32Array()
var _arena_wall_center_lab: Vector3 = Vector3.ZERO
var _arena_wall_poses: Array[Dictionary] = []
var _prev_arena_wall_poses: Array[Dictionary] = []
var _arena_last_body_collision_ms: int = 0
var arena_pen_gk_mode: int = -1 # -1 = AI guess, -3 = Always guess right, -2 = Auto reaction
var arena_player_left_footed: bool = false
var _arena_reticle: MeshInstance3D = null
var _btn_arena_pen_mode: Button = null
var _btn_arena_foot: Button = null

var arena_att_pos: Vector3 = Vector3(0.0, -21.5, 0.0)
var arena_att_vel: Vector3 = Vector3.ZERO
var arena_att_yaw: float = PI
var arena_has_ball: bool = true
var arena_auto_rush: bool = true
var arena_rush_dist: float = 11.5
var arena_auto_reset: bool = true
var arena_reset_timer: float = 0.0
var arena_cam_mode: int = 0 # 0 = FIFA Arena behind player (3rd person), 1 = TV Broadcast (side-top), 2 = Fixed (1-4)
var arena_cam_follow: bool = true
var arena_cam_dist: float = 8.8
var arena_cam_yaw_offset: float = 0.0
var arena_cam_pitch: float = 0.24
var arena_broadcast_dist: float = 36.0
var _cam_preset_idx: int = 0
var _btn_cam_toggle: Button = null
var _btn_arena_cam_toggle: Button = null
var _btn_defender_toggle: Button = null
var _lbl_arena_help: Label = null
var _row_striker_starts: HBoxContainer = null
var _row_defender_starts: HBoxContainer = null
var arena_force_rush_override: bool = false
var _ball_roll_rot: Quaternion = Quaternion.IDENTITY
var ball_pos: Vector3 = Vector3(0.0, -10.45, BALL_RADIUS)
var ball_vel: Vector3 = Vector3.ZERO
var ball_spin_z: float = 0.0
var ball_topspin: float = 0.0
var ball_in_flight: bool = false
var ball_held: bool = false
var _held_goal_scored: bool = false
var shot_resolved: bool = false
var shot_outcome_text: String = "Готов (кликни в ворота для удара)"
var shot_counter: int = 0
var _last_shot_spec: Dictionary = {}
var _shot_history: Array[String] = []
var _auto_series: bool = false
var _auto_cooldown: float = 0.0
var _orbit_ball_demo: bool = false
var _orbit_angle: float = 0.0
var _pending_shot_delay: float = 0.0
var _pending_shot_data: Dictionary = {}

# Tunables
var gk_skill: float = 0.80
var shot_speed_mps: float = 25.5
var shot_curl_rad_s: float = 0.0    # Magnus spin around +Z (-38..+38 rad/s) for curled shots!
var shot_lob_mode: bool = false     # When true, LMB clicks fire a high arcing lob/chip shot!
var penalty_zone_mode: int = -2 # -2 = auto read, -1 = realistic AI guess, 0..6 = forced zone
var use_gpf_high_dive: bool = false
var allow_foot_block: bool = true
var show_debug_3d: bool = true
var reset_keeper_before_shot: bool = false
var _deferred_plan_pending: bool = false
var _keeper_touched_shot: bool = false
var _stand_watch_recheck_t: float = 0.0

# Last frame diagnostics
var _last_ik_out: Dictionary = {}
var _last_contact: Dictionary = {}
var _ball_preview_pts: PackedVector3Array = PackedVector3Array()

# Scene nodes
var _stage: Node3D
var _camera: Camera3D
var _body_root: Node3D
var _skeleton: Skeleton3D
var _bone_indices: Dictionary = {}
var _attacker_root: Node3D
var _attacker_skeleton: Skeleton3D
var _att_bone_indices: Dictionary = {}
var _attacker_ring: MeshInstance3D
var _defender_root: Node3D
var _defender_skeleton: Skeleton3D
var _def_bone_indices: Dictionary = {}
var _defender_ring: MeshInstance3D
var _wall_rigs: Array[Dictionary] = []
var _ball_node: Node3D
var _static_net_nodes: Array[MeshInstance3D] = []
var _dyn_goal_net: MeshInstance3D = null
var _dyn_net_uvs: PackedVector2Array = PackedVector2Array()
var _dyn_net_indices: PackedInt32Array = PackedInt32Array()
var _dyn_net_last_pts: PackedVector3Array = PackedVector3Array()
var _dyn_net_last_norms: PackedVector3Array = PackedVector3Array()
var _dyn_net_max_disp: float = 0.0
var _dyn_net_headline_sag: float = 0.0
var _dyn_net_using_box_sim: bool = false

# Lab Replay Point-Cache Recorder & Scrubber (100 Hz exact net + ball + actors)
const REPLAY_MAX_FRAMES := 800
var _replay_ring: Array[Dictionary] = []
var _replay_saved: Array[Dictionary] = []
var _replay_frames: Array[Dictionary] = []
var replay_mode: bool = false
var replay_playing: bool = false
var replay_speed: float = 0.25
var replay_time_idx: float = 0.0
var _replay_scrub_guard: bool = false
var _replay_live_backup: Dictionary = {}
var _btn_replay_toggle: Button = null
var _replay_panel: PanelContainer = null
var _replay_slider: HSlider = null
var _replay_lbl_time: Label = null
var _replay_btn_play: Button = null
var _ball_curve_mesh: ImmediateMesh
var _ball_curve_mat: StandardMaterial3D
var _parabola_mesh: ImmediateMesh
var _parabola_mat: StandardMaterial3D
var _dot_intercept: MeshInstance3D
var _dot_contact: MeshInstance3D
var _dot_l_palm: MeshInstance3D
var _dot_r_palm: MeshInstance3D
var _dot_l_boot: MeshInstance3D
var _dot_r_boot: MeshInstance3D
var _debug_root: Node3D

# Camera orbit state (Godot world space)
var _cam_pivot: Vector3 = Vector3(0.0, 1.25, 0.4)
var _cam_yaw: float = 0.0
var _cam_pitch: float = 0.16
var _cam_dist: float = 13.8
var _dragging_orbit: bool = false

# UI refs
var _ui_layer: CanvasLayer
var _tab_containers: Array[Control] = []
var _tab_buttons: Array[Button] = []
var _btn_pause: Button
var _lbl_banner: Label
var _lbl_telemetry: Label
var _lbl_history: Label
var _lbl_skill: Label
var _lbl_speed: Label
var _lbl_curl: Label
var _lbl_fric: Label
var _lbl_pen_zone: Label
var _lbl_open_stage: Label
var _lbl_arena_info: Label
var _lbl_rush_dist: Label
var _chk_auto: CheckBox
var _chk_orbit_demo: CheckBox
var _chk_arena_cam: CheckBox
var _charge_bar_bg: ColorRect
var _charge_bar_fill: ColorRect
var _charge_bar_lbl: Label


func _ready() -> void:
	var music := get_node_or_null("/root/UiMusic")
	if music != null and music.has_method("set_match_active"):
		music.set_match_active(true)

	if not clips.load_all():
		push_error("KeeperV2Lab: failed to load keeper animation clips")
		return
	motor.setup(clips)

	_build_environment()
	_build_pitch_and_goal()
	_build_keeper_rig()
	_build_attacker_rig()
	_build_defender_rig()
	_build_wall_rigs()
	_build_ball_and_debug()
	_build_ui()

	_apply_cam_preset(0)
	_select_mode_tab(3)
	initialized = true
	if DisplayServer.get_name() != "headless":
		DisplayServer.window_move_to_foreground()


func _exit_tree() -> void:
	if _arena_runtime != null and is_instance_valid(_arena_runtime):
		if _arena_runtime.has_method("set_solo_arena_mode"):
			_arena_runtime.set_solo_arena_mode(false, -1)
		if _arena_runtime.has_method("stop_match"):
			_arena_runtime.stop_match()


func _process(delta: float) -> void:
	if not initialized:
		return
	if replay_mode:
		if replay_playing and _replay_frames.size() > 1:
			replay_time_idx += clampf(delta, 0.0, 0.05) * 100.0 * replay_speed
			if replay_time_idx >= float(_replay_frames.size() - 1):
				replay_time_idx = float(_replay_frames.size() - 1)
				replay_playing = false
		_render_replay_frame(replay_time_idx)
		_update_replay_ui()
		_update_ui()
		return
	_handle_open_play_ball_arrows(delta)
	if not paused:
		_accum += minf(delta, 0.05) * sim_time_scale
		var steps := 0
		while _accum >= SIM_DT and steps < 12:
			step_sim(SIM_DT)
			_accum -= SIM_DT
			steps += 1
	var render_alpha := clampf(_accum / SIM_DT, 0.0, 1.0) if not paused else 1.0
	if mode_tab == 3 and arena_cam_mode != 2:
		_update_arena_camera(delta, false, render_alpha)
	_render_frame(render_alpha)
	_update_ui()


func _handle_open_play_ball_arrows(delta: float) -> void:
	if mode_tab != 1 or _camera == null:
		return
	var move_r := (1.0 if Input.is_key_pressed(KEY_RIGHT) else 0.0) - (1.0 if Input.is_key_pressed(KEY_LEFT) else 0.0)
	var move_f := (1.0 if Input.is_key_pressed(KEY_UP) else 0.0) - (1.0 if Input.is_key_pressed(KEY_DOWN) else 0.0)
	if absf(move_r) < 0.01 and absf(move_f) < 0.01:
		return
	# Pressing any arrow returns cleanly to Stage 1 (ball placement) without teleporting the keeper!
	if open_play_stage != OpenPlayStage.PLACE_BALL or ball_in_flight or ball_held:
		enter_open_play_place_stage(false)
	if _orbit_ball_demo:
		_orbit_ball_demo = false
		if _chk_orbit_demo != null:
			_chk_orbit_demo.button_pressed = false

	# Project screen-relative Right/Forward onto the grass plane in raw GPF coordinates
	var cam_b := _camera.global_transform.basis
	var fwd_w := Vector3(-cam_b.z.x, 0.0, -cam_b.z.z)
	if fwd_w.length_squared() < 1e-4:
		fwd_w = Vector3(0.0, 0.0, 1.0)
	else:
		fwd_w = fwd_w.normalized()
	var right_w := Vector3(cam_b.x.x, 0.0, cam_b.x.z)
	if right_w.length_squared() < 1e-4:
		right_w = Vector3(1.0, 0.0, 0.0)
	else:
		right_w = right_w.normalized()
	var inv_b := RAW_TO_WORLD.inverse()
	var fwd_g := inv_b * fwd_w
	var right_g := inv_b * right_w
	var dir_g := Vector3(right_g.x * move_r + fwd_g.x * move_f, right_g.y * move_r + fwd_g.y * move_f, 0.0)
	if dir_g.length_squared() > 1e-4:
		dir_g = dir_g.normalized()
	var move_spd := 17.5 if Input.is_key_pressed(KEY_SHIFT) else 10.0
	var next_p := _open_play_ball_origin + dir_g * (move_spd * delta)
	next_p.x = clampf(next_p.x, -26.0, 26.0)
	next_p.y = clampf(next_p.y, -34.0, -3.5)
	next_p.z = BALL_RADIUS
	_open_play_ball_origin = next_p
	ball_pos = next_p
	var d_goal := Vector2(ball_pos.x, ball_pos.y - GOAL_LINE_Y).length()
	shot_outcome_text = "Этап 1/2 — Выставление мяча (дист %.1fм, x=%+.1fм) | ←↑↓→ двигать, ЛКМ в ворота — удар" % [d_goal, ball_pos.x]


func enter_open_play_place_stage(reset_pos: bool = false) -> void:
	open_play_stage = OpenPlayStage.PLACE_BALL
	ball_in_flight = false
	ball_held = false
	shot_resolved = false
	_pending_shot_delay = 0.0
	_pending_shot_data.clear()
	_ball_preview_pts.clear()
	if motor.state == _Motor.State.HOLDING_BALL:
		motor.state = _Motor.State.SET_STANCE
		motor.state_time = 0.0
	if reset_pos:
		_open_play_ball_origin = Vector3(5.5, -14.5, BALL_RADIUS)
	ball_pos = _open_play_ball_origin
	ball_vel = Vector3.ZERO
	var d_goal := Vector2(ball_pos.x, ball_pos.y - GOAL_LINE_Y).length()
	shot_outcome_text = "Этап 1/2 — Выставление мяча (дист %.1fм, x=%+.1fм) | ←↑↓→ двигать, ЛКМ в ворота — удар" % [d_goal, ball_pos.x]


func step_sim(dt: float) -> void:
	# Snapshot pre-tick visual state for smooth sub-tick alpha interpolation (eliminates 100 Hz beat jitter!)
	_prev_ball_pos = ball_pos
	_prev_ball_rot = _ball_roll_rot
	if not _last_ik_out.is_empty() and _last_ik_out.has("pose"):
		_prev_keeper_pose = _last_ik_out["pose"]

	# Pending delayed shot (used in open-play flank presets so keeper shuffles first!)
	if _pending_shot_delay > 0.0:
		_pending_shot_delay -= dt
		if _pending_shot_delay <= 0.0 and not _pending_shot_data.is_empty():
			var sd := _pending_shot_data.duplicate()
			_pending_shot_data.clear()
			_launch_ball(sd["start"], sd["vel"], sd["label"], float(sd.get("spin_z", 0.0)))

	# Live open-play positioning demo (orbits & shifts depth so keeper exercises 8-way jog + sidestep!)
	if mode_tab == 1 and _orbit_ball_demo and not ball_in_flight and not ball_held and not motor.is_action_active():
		_orbit_angle += dt * 0.85
		var bx := sin(_orbit_angle) * 13.0
		var by := -13.5 - cos(_orbit_angle * 1.5) * 6.5
		ball_pos = Vector3(bx, by, BALL_RADIUS)

	# Auto-series loop in Penalty tab
	if mode_tab == 0 and _auto_series and not ball_in_flight and _pending_shot_delay <= 0.0:
		if not motor.is_action_active() or _auto_cooldown > 0.0:
			_auto_cooldown -= dt
			if _auto_cooldown <= 0.0 and not motor.is_action_active():
				fire_random_penalty()

	# Arena 1v1: step REAL C++ GameplayFootball player & ball in exact 100 Hz lockstep with Keeper v2!
	if mode_tab == 3:
		_step_arena_cpp_tick(dt)
		return

	# 1. Step ball kinematics & check goal / woodwork / out-of-bounds
	var prev_ball := ball_pos
	if not ball_held:
		_held_goal_scored = false
	if ball_held:
		if not _last_ik_out.is_empty():
			var fk_h: Dictionary = _last_ik_out["fk"]
			var lp: Vector3 = (fk_h["left_palm"] as Transform3D).origin
			var rp: Vector3 = (fk_h["right_palm"] as Transform3D).origin
			ball_pos = (lp + rp) * 0.5
			ball_pos.z = maxf(BALL_RADIUS, ball_pos.z)
		ball_vel = Vector3.ZERO
		# Realistic Law 10 check: whole ball (center >= GOAL_LINE_Y + BALL_RADIUS) carried across the goal line!
		if not _held_goal_scored and ball_pos.y >= GOAL_LINE_Y + BALL_RADIUS and absf(ball_pos.x) <= GOAL_HALF_W and ball_pos.z <= GOAL_HEIGHT:
			_held_goal_scored = true
			shot_resolved = true
			_record_outcome("ГОЛ (вратарь занёс мяч в ворота!)")
	elif ball_in_flight:
		var bs := _Brain.step_ball(ball_pos, ball_vel, dt, ball_spin_z)
		ball_pos = bs["pos"]
		ball_vel = bs["vel"]
		ball_spin_z = float(bs.get("spin_z", 0.0))
		_check_woodwork(prev_ball)

	# Visual ball spin/roll
	var b_step := ball_pos - prev_ball
	var b_hdist := Vector2(b_step.x, b_step.y).length()
	if b_hdist > 0.001:
		var roll_axis := Vector3(-b_step.y, b_step.x, 0.0).normalized()
		_ball_roll_rot = (Quaternion(roll_axis, b_hdist / BALL_RADIUS) * _ball_roll_rot).normalized()

	# 2. Step Keeper v2 Motor (FSM + 8-Way Locomotion + Apex-Timed Approach + Ballistic Parabola + Skid + Recovery)
	var is_pen := (mode_tab == 0)
	var stance_t := _Brain.compute_stance_target(ball_pos, is_pen)
	var raw_pose := motor.step(dt, stance_t, ball_pos, ball_vel, ball_spin_z)

	# If a new shot arrived while keeper was still getting up, re-plan the moment he reaches his feet!
	if _deferred_plan_pending:
		if not ball_in_flight or shot_resolved:
			_deferred_plan_pending = false
			motor.urgent_recover = false
		elif motor.can_commit_now():
			_deferred_plan_pending = false
			motor.urgent_recover = false
			_plan_for_live_ball()
	elif ball_in_flight and not shot_resolved and not ball_held:
		_maybe_recheck_curving_stand_watch(dt)

	# 3. Solve Full-Body IK (Head Look + 3-Zone Arms + Wrists + Mid-Air/Standing Foot IK)
	_last_ik_out = ik.solve(raw_pose, motor, ball_pos, ball_vel, ball_held)

	# 4. Exact Post-IK Swept Bone-Capsule Contact!
	if ball_in_flight and not shot_resolved and not ball_held and not _keeper_touched_shot:
		var contact := _Contact.check_and_resolve(
			prev_ball, ball_pos, ball_vel, _last_ik_out["fk"], _last_ik_out, gk_skill
		)
		if bool(contact.get("hit", false)):
			_last_contact = contact
			_keeper_touched_shot = true
			if bool(contact.get("caught", false)):
				ball_held = true
				ball_in_flight = false
				ball_vel = Vector3.ZERO
				shot_resolved = true
				motor.enter_holding_ball()
				_record_outcome("СЕЙВ: %s" % String(contact["part_name"]))
			else:
				ball_vel = contact["new_vel"]
				# Slightly separate ball outside capsule along new velocity so it won't re-hit next tick
				ball_pos += ball_vel.normalized() * 0.14
				# If shot powered through fingertips and is STILL heading into goal, let goal-line check decide!
				if bool(contact.get("powered_through", false)) and ball_vel.y > 2.0:
					shot_outcome_text = "КАСАНИЕ (%s)..." % String(contact["part_name"])
				else:
					shot_resolved = true
					_record_outcome("СЕЙВ: %s" % String(contact["part_name"]))

	# 5. Check Goal / Miss / End of flight + Two-Way Coupled BoxNetSim
	var net_touched_ext := false
	if _arena_runtime != null and is_instance_valid(_arena_runtime) and _dyn_net_using_box_sim and _arena_runtime.has_method("step_lab_net_external"):
		_arena_runtime.set_lab_net_capsules(_collect_lab_net_capsules())
		var ext_active := ball_in_flight and not ball_held
		var ext_res: Dictionary = _arena_runtime.step_lab_net_external(
			_lab_pos_to_net_local(prev_ball),
			_lab_vec_to_net_local(ball_vel),
			ext_active,
			dt
		)
		net_touched_ext = bool(ext_res.get("touched", false))
		if ext_active and net_touched_ext:
			ball_pos = _net_local_to_lab_pos(ext_res.get("pos", Vector3.ZERO))
			ball_pos.z = maxf(BALL_RADIUS, ball_pos.z)
			ball_vel = _net_local_to_lab_vec(ext_res.get("vel", Vector3.ZERO))
			ball_spin_z *= 0.90

	if ball_in_flight:
		if not shot_resolved and prev_ball.y < GOAL_LINE_Y and ball_pos.y >= GOAL_LINE_Y:
			if absf(ball_pos.x) <= GOAL_HALF_W and ball_pos.z <= GOAL_HEIGHT:
				shot_resolved = true
				var goal_lbl := "ГОЛ!"
				if _keeper_touched_shot:
					goal_lbl = "ГОЛ (от рук вратаря!)" if bool(_last_contact.get("lob_deflect_in", false)) else "ГОЛ (пробил перчатку!)"
				_record_outcome(goal_lbl)
			else:
				shot_resolved = true
				_record_outcome("СЕЙВ: перевёл на угловой!" if _keeper_touched_shot else "МИМО СТВОРА")
		# Fallback hard stop only if C++ BoxNetSim is unavailable.
		if not _dyn_net_using_box_sim and ball_pos.y > GOAL_LINE_Y + GOAL_DEPTH - BALL_RADIUS and absf(ball_pos.x) <= GOAL_HALF_W:
			ball_pos.y = GOAL_LINE_Y + GOAL_DEPTH - BALL_RADIUS
			ball_vel.y = -absf(ball_vel.y) * 0.18
			ball_vel.x *= 0.45
		if ball_pos.length() > 48.0 or (not net_touched_ext and ball_vel.length() < 0.25 and ball_pos.z <= BALL_RADIUS + 0.02):
			ball_in_flight = false
			if not shot_resolved:
				shot_resolved = true
				_record_outcome("МИМО / ОСТАНОВЛЕН")
			if _auto_series:
				_auto_cooldown = 1.0

	_record_replay_frame()


func _check_woodwork(prev_ball: Vector3) -> void:
	# Crossbar (Z = GOAL_HEIGHT) & Posts (X = +-GOAL_HALF_W) at Y = GOAL_LINE_Y
	if (prev_ball.y - GOAL_LINE_Y) * (ball_pos.y - GOAL_LINE_Y) > 0.0:
		return
	var post_r := 0.08 + BALL_RADIUS
	if ball_pos.z <= GOAL_HEIGHT + post_r:
		for sx in [-1.0, 1.0]:
			var px: float = float(sx) * GOAL_HALF_W
			if Vector2(ball_pos.x - px, ball_pos.y - GOAL_LINE_Y).length() <= post_r:
				ball_vel.y = -absf(ball_vel.y) * 0.65
				ball_vel.x += float(sx) * 3.2
				if not shot_resolved:
					_record_outcome("ШТАНГА!")
				return
	if absf(ball_pos.x) <= GOAL_HALF_W + post_r and absf(ball_pos.z - GOAL_HEIGHT) <= post_r:
		ball_vel.y = -absf(ball_vel.y) * 0.55
		ball_vel.z = absf(ball_vel.z) * 0.45 + 2.5
		if not shot_resolved:
			_record_outcome("ПЕРЕКЛАДИНА!")


func _record_outcome(txt: String) -> void:
	shot_outcome_text = txt
	var arch_s := String(motor.plan.get("archetype_name", "—"))
	var line := "#%d | %-18s | %-18s | v=%.1fм/с d=%.2fм" % [
		shot_counter, txt.left(18), arch_s.left(18), motor.peak_horiz_speed, motor.total_dive_dist
	]
	_shot_history.push_front(line)
	if _shot_history.size() > 6:
		_shot_history.resize(6)
	if _auto_series:
		_auto_cooldown = 1.2


# ---------------------------------------------------------------------------
# Public Shot / Scenario API (also used by headless tests!)
# ---------------------------------------------------------------------------

func fire_shot_to_target(
	origin: Vector3,
	target_on_goal: Vector3,
	speed: float,
	label: String = "Удар",
	pre_shuffle_delay: float = 0.0,
	spin_z: float = 0.0,
	lob_apex_z: float = 0.0
) -> void:
	_last_shot_spec = {
		"origin": origin, "target": target_on_goal, "speed": speed,
		"label": label, "delay": pre_shuffle_delay, "spin_z": spin_z, "lob_apex_z": lob_apex_z,
	}
	if mode_tab == 1:
		_open_play_ball_origin = Vector3(origin.x, origin.y, BALL_RADIUS)
		open_play_stage = OpenPlayStage.SHOT_ACTIVE
	ball_held = false
	ball_in_flight = false
	shot_resolved = false
	_last_contact = {}
	_ball_preview_pts.clear()
	ball_pos = origin
	ball_vel = Vector3.ZERO
	ball_spin_z = spin_z
	_pending_shot_data.clear()
	_pending_shot_delay = 0.0

	if reset_keeper_before_shot:
		if mode_tab == 0:
			motor.reset_at(Vector3(0.0, GOAL_LINE_Y - 0.14, 0.0), 0.0)
		elif pre_shuffle_delay <= 0.001:
			var st := _Brain.compute_stance_target(origin, false)
			motor.reset_at(st["pos"], float(st["yaw"]))
		else:
			motor.reset_at(Vector3(0.0, GOAL_LINE_Y - 1.2, 0.0), 0.0)
	elif pre_shuffle_delay > 0.001 and motor.can_commit_now():
		# Flank sidestep preset starts from center if keeper is currently standing ready
		motor.reset_at(Vector3(0.0, GOAL_LINE_Y - 1.2, 0.0), 0.0)

	if _arena_runtime != null and is_instance_valid(_arena_runtime) and _dyn_net_using_box_sim:
		_arena_runtime.reset_lab_net()
	if not _replay_ring.is_empty():
		_replay_saved = _replay_ring.duplicate()
		_replay_ring.clear()
	var v0 := _solve_lob_shot_velocity(origin, target_on_goal, lob_apex_z, spin_z) if lob_apex_z > 0.5 else _solve_ballistic_shot_velocity(origin, target_on_goal, speed, spin_z)
	if pre_shuffle_delay > 0.01:
		_pending_shot_delay = pre_shuffle_delay
		_pending_shot_data = {"start": origin, "vel": v0, "label": label, "spin_z": spin_z}
		shot_outcome_text = "%s — смещение вратаря..." % label
	else:
		_launch_ball(origin, v0, label, spin_z)


func fire_cross(origin: Vector3, landing_target: Vector3, apex_z: float, label: String = "Навес") -> void:
	_last_shot_spec = {"cross": true, "origin": origin, "target": landing_target, "apex_z": apex_z, "label": label}
	ball_held = false
	ball_in_flight = false
	shot_resolved = false
	_last_contact = {}
	ball_pos = origin
	if reset_keeper_before_shot or motor.can_commit_now():
		var st := _Brain.compute_stance_target(origin, false)
		if reset_keeper_before_shot:
			motor.reset_at(st["pos"], float(st["yaw"]))

	# Solve lofted arc reaching apex_z and arriving near landing_target
	var vz := sqrt(maxf(1.0, 2.0 * _Brain.GRAVITY * maxf(0.5, apex_z - origin.z)))
	var t_up := vz / _Brain.GRAVITY
	var t_down := sqrt(maxf(0.05, 2.0 * maxf(0.1, apex_z - landing_target.z) / _Brain.GRAVITY))
	var t_tot := maxf(0.65, t_up + t_down)
	# Compensate slightly for air drag (~1.16x)
	var vx := (landing_target.x - origin.x) / t_tot * 1.18
	var vy := (landing_target.y - origin.y) / t_tot * 1.18
	_launch_ball(origin, Vector3(vx, vy, vz * 1.07), label)


func fire_penalty_zone_target(target_x: float, target_z: float, label: String) -> void:
	_select_mode_tab(0)
	fire_shot_to_target(Vector3(0.0, -10.45, BALL_RADIUS), Vector3(target_x, GOAL_LINE_Y, target_z), shot_speed_mps, label)


func fire_random_penalty() -> void:
	var rx := randf_range(-3.25, 3.25)
	var rz := randf_range(0.20, 2.15)
	var sp := randf_range(21.0, 29.5)
	fire_shot_to_target(Vector3(0.0, -10.45, BALL_RADIUS), Vector3(rx, GOAL_LINE_Y, rz), sp, "Пенальти (авто)")


func _launch_ball(origin: Vector3, v0: Vector3, label: String, spin_z: float = 0.0) -> void:
	shot_counter += 1
	ball_pos = origin
	ball_vel = v0
	ball_spin_z = spin_z
	ball_in_flight = true
	shot_resolved = false
	_keeper_touched_shot = false
	shot_outcome_text = label

	# Preview trajectory for 3D curve (includes full Magnus bend!)
	var traj := _Brain.predict_ball(origin, v0, 2.5, spin_z)
	_ball_preview_pts.clear()
	for i in range(0, traj.size(), 2):
		_ball_preview_pts.append(traj[i]["pos"])

	# Only commit dive immediately if keeper is on his feet; if mid-dive / getting up, finish
	# getting up quickly (no mid-air teleport!) and react the moment his feet touch down!
	if motor.can_commit_now():
		_deferred_plan_pending = false
		_plan_for_live_ball()
	else:
		_deferred_plan_pending = true
		motor.urgent_recover = true


func _plan_for_live_ball(in_flight_recheck: bool = false) -> void:
	# Resolve penalty zone choice (-3 = always guess right, -2 = auto read, -1 = realistic AI guess, 0..6 = forced)
	var is_pen := (mode_tab == 0) or (mode_tab == 3 and _arena_set_piece_kind == 6)
	var p_zone := -1
	if is_pen:
		var mode_sel := penalty_zone_mode if mode_tab == 0 else arena_pen_gk_mode
		if mode_sel == -3:
			p_zone = -3 # forced right guess (for corner reach verification!)
		elif mode_sel == -2:
			p_zone = -1 # auto read real ball (late reaction)
		elif mode_sel == -1:
			# 5-way penalty AI guess: LowL (25%), HighL (18%), LowR (25%), HighR (18%), Center (14%).
			# Wrong side ALWAYS dives low; High-guess vs Low-shot on same side dives low but late/short!
			var r_ai := randf()
			if r_ai < 0.25:
				p_zone = 0 # LowL
			elif r_ai < 0.43:
				p_zone = 2 # HighL
			elif r_ai < 0.68:
				p_zone = 3 # LowR
			elif r_ai < 0.86:
				p_zone = 5 # HighR
			else:
				p_zone = _Brain.PENALTY_GUESS_CENTER # 6 = Stay Center!
		else:
			p_zone = mode_sel

	var cfg := {
		"gk_skill": gk_skill,
		"is_penalty": is_pen,
		"penalty_zone": p_zone,
		"use_gpf_high_dive": use_gpf_high_dive,
		"allow_foot_block": allow_foot_block,
		"reaction_scale": 1.0,
		"ball_spin_z": ball_spin_z,
		"ball_topspin": ball_topspin,
		"is_free_kick": (mode_tab == 3 and _arena_set_piece_kind == 3),
		"in_flight_recheck": in_flight_recheck,
		"keeper_vel": motor.vel,
		"shooter_telegraphed": (mode_tab == 3 and _arena_shooter_telegraphed),
	}
	if mode_tab == 3 and _arena_set_piece_kind == 3 and _arena_wall_ids.size() >= 2:
		cfg["wall_center"] = _arena_wall_center_lab
		cfg["wall_half_width"] = maxf(0.65, float(_arena_wall_ids.size() - 1) * 0.31 + 0.35)
	var plan := _Brain.plan_save(motor.pos, motor.yaw, ball_pos, ball_vel, cfg)
	if bool(plan.get("valid", false)):
		if in_flight_recheck and int(plan.get("archetype", _Brain.Archetype.NONE)) == _Brain.Archetype.STAND_WATCH:
			return
		motor.commit_plan(plan)
		if is_pen and mode_tab == 3 and (p_zone >= 0 or p_zone == -3):
			var guessed := bool(plan.get("penalty_guessed_right", false))
			var guess_lbl := ""
			match p_zone:
				0: guess_lbl = " (лево-низ)"
				1: guess_lbl = " (лево-средн)"
				2: guess_lbl = " (лево-верх)"
				3: guess_lbl = " (право-низ)"
				4: guess_lbl = " (право-средн)"
				5: guess_lbl = " (право-верх)"
				6: guess_lbl = " (остался по центру)"
				10: guess_lbl = " (лево)"
				11: guess_lbl = " (право)"
			shot_outcome_text = "Пенальти (v=%.1f м/с) — ГК %s%s" % [ball_vel.length(), ("УГАДАЛ!" if guessed else "НЕ УГАДАЛ"), guess_lbl]


func _maybe_recheck_curving_stand_watch(dt: float) -> void:
	# Never re-roll a penalty guess mid-flight! Only open-play curving shots recheck STAND_WATCH.
	if mode_tab == 0 or (mode_tab == 3 and _arena_set_piece_kind == 6):
		_stand_watch_recheck_t = 0.0
		return
	# If keeper dismissed a wide-aimed curled shot as STAND_WATCH off the boot, keep watching its flight:
	# the instant Magnus bends it back inside the threat corridor, commit to the save instead of freezing!
	var cur_arch := int(motor.plan.get("archetype", _Brain.Archetype.NONE))
	var needs_check := (cur_arch == _Brain.Archetype.STAND_WATCH or cur_arch == _Brain.Archetype.NONE)
	if not needs_check or not motor.can_commit_now():
		_stand_watch_recheck_t = 0.0
		return
	if ball_pos.y >= GOAL_LINE_Y - 0.55 or ball_vel.y <= 1.2:
		return
	_stand_watch_recheck_t += dt
	var recheck_interval := 0.06 if (mode_tab == 3 and _arena_set_piece_kind == 3) else 0.14
	if _stand_watch_recheck_t >= recheck_interval:
		_stand_watch_recheck_t = 0.0
		_plan_for_live_ball(true)


static func _solve_ballistic_shot_velocity(origin: Vector3, target: Vector3, speed: float, spin_z: float = 0.0) -> Vector3:
	# Iteratively compensate for drag, gravity, AND Magnus curl so the ball bends right into target!
	var diff := target - origin
	var dist := maxf(0.5, diff.length())
	var t_est := dist / maxf(8.0, speed) * 1.08
	var aim := target + Vector3(0.0, 0.0, 0.5 * _Brain.GRAVITY * t_est * t_est)
	var v := (aim - origin).normalized() * speed
	for _it in 4:
		var traj := _Brain.predict_ball(origin, v, t_est + 0.6, spin_z)
		var best_p := target
		var best_dy := 999.0
		for pt in traj:
			var p: Vector3 = pt["pos"]
			var dy := absf(p.y - target.y)
			if dy < best_dy:
				best_dy = dy
				best_p = p
		var err := target - best_p
		aim += Vector3(err.x * 0.92, 0.0, err.z * 0.95)
		v = (aim - origin).normalized() * speed
	return v


static func _solve_lob_shot_velocity(origin: Vector3, target: Vector3, apex_z: float, spin_z: float = 0.0) -> Vector3:
	# High-arcing chip / lob reaching apex_z and dipping cleanly under the bar at target!
	var vz := sqrt(maxf(2.0, 2.0 * _Brain.GRAVITY * maxf(1.2, apex_z - origin.z))) * 1.06
	var t_up := vz / _Brain.GRAVITY
	var t_down := sqrt(maxf(0.05, 2.0 * maxf(0.2, apex_z - target.z) / _Brain.GRAVITY))
	var t_tot := maxf(0.65, t_up + t_down)
	var vx := (target.x - origin.x) / t_tot * 1.09
	var vy := (target.y - origin.y) / t_tot * 1.09
	var v := Vector3(vx, vy, vz)
	for _it in 3:
		var traj := _Brain.predict_ball(origin, v, t_tot + 0.7, spin_z)
		var best_p := target
		var best_dy := 999.0
		for pt in traj:
			var p: Vector3 = pt["pos"]
			var dy := absf(p.y - target.y)
			if dy < best_dy:
				best_dy = dy
				best_p = p
		var err := target - best_p
		v.x += err.x / maxf(0.4, t_tot) * 0.90
		v.z += err.z / maxf(0.4, t_tot) * 0.95
	return v


# ---------------------------------------------------------------------------
# Input (Click in Goal to shoot, RMB Orbit, Wheel Zoom, Hotkeys)
# ---------------------------------------------------------------------------

func _unhandled_input(event: InputEvent) -> void:
	if not initialized:
		return
	if event is InputEventJoypadButton:
		var jb := event as InputEventJoypadButton
		if jb.pressed and jb.button_index == JOY_BUTTON_LEFT_STICK:
			toggle_camera_view()
			return
		if mode_tab == 3 and _arena_runtime != null:
			if jb.pressed and jb.button_index == JOY_BUTTON_BACK:
				if arena_defender_mode:
					reset_defender_duel(_def_spawn_preset)
				else:
					reset_arena_run(Vector3(0.0, -21.5, 0.0))
			return
	if event is InputEventJoypadMotion and mode_tab == 3 and _arena_runtime != null:
		var jm := event as InputEventJoypadMotion
		if jm.axis == JOY_AXIS_LEFT_X or jm.axis == JOY_AXIS_LEFT_Y:
			var cur: Vector2 = _arena_event_sticks.get(jm.device, Vector2.ZERO)
			if jm.axis == JOY_AXIS_LEFT_X:
				cur.x = jm.axis_value
			else:
				cur.y = jm.axis_value
			_arena_event_sticks[jm.device] = cur
		return
	if event is InputEventMouseButton:
		var mb := event as InputEventMouseButton
		if mb.button_index == MOUSE_BUTTON_RIGHT:
			_dragging_orbit = mb.pressed
			return
		if mb.pressed and mb.button_index == MOUSE_BUTTON_WHEEL_UP:
			if not replay_mode and mode_tab == 3 and arena_cam_mode == 0:
				arena_cam_dist = clampf(arena_cam_dist * 0.88, 4.5, 28.0)
			elif not replay_mode and mode_tab == 3 and arena_cam_mode == 1:
				arena_broadcast_dist = clampf(arena_broadcast_dist * 0.90, 20.0, 52.0)
			else:
				_cam_dist = clampf(_cam_dist * 0.86, 3.0, 65.0)
				_update_camera()
			return
		if mb.pressed and mb.button_index == MOUSE_BUTTON_WHEEL_DOWN:
			if not replay_mode and mode_tab == 3 and arena_cam_mode == 0:
				arena_cam_dist = clampf(arena_cam_dist * 1.14, 4.5, 28.0)
			elif not replay_mode and mode_tab == 3 and arena_cam_mode == 1:
				arena_broadcast_dist = clampf(arena_broadcast_dist * 1.11, 20.0, 52.0)
			else:
				_cam_dist = clampf(_cam_dist * 1.16, 3.0, 65.0)
				_update_camera()
			return
		if mb.pressed and mb.button_index == MOUSE_BUTTON_LEFT:
			if not replay_mode and mode_tab != 3:
				_try_click_shoot_in_goal(mb.position)
			return
	elif event is InputEventMouseMotion and _dragging_orbit:
		var mm := event as InputEventMouseMotion
		if not replay_mode and mode_tab == 3 and arena_cam_mode == 0:
			arena_cam_yaw_offset = clampf(arena_cam_yaw_offset - mm.relative.x * 0.006, -1.35, 1.35)
			arena_cam_pitch = clampf(arena_cam_pitch + mm.relative.y * 0.005, 0.06, 0.72)
		else:
			_cam_yaw -= mm.relative.x * 0.007
			_cam_pitch = clampf(_cam_pitch + mm.relative.y * 0.007, -0.15, 1.35)
			_update_camera()
		return
	elif event is InputEventKey:
		var k := event as InputEventKey
		var phys_early := k.physical_keycode if k.physical_keycode != 0 else k.keycode
		if replay_mode:
			if not k.pressed:
				return
			match phys_early:
				KEY_T, KEY_ESCAPE:
					exit_replay_mode()
					get_viewport().set_input_as_handled()
				KEY_SPACE:
					replay_playing = not replay_playing
					if replay_playing and replay_time_idx >= float(maxi(0, _replay_frames.size() - 1)):
						replay_time_idx = 0.0
					get_viewport().set_input_as_handled()
				KEY_LEFT:
					_step_replay_frames(-5 if k.shift_pressed else -1)
					get_viewport().set_input_as_handled()
				KEY_RIGHT:
					_step_replay_frames(5 if k.shift_pressed else 1)
					get_viewport().set_input_as_handled()
				KEY_1:
					_apply_cam_preset(0)
				KEY_2:
					_apply_cam_preset(1)
				KEY_3:
					_apply_cam_preset(2)
				KEY_4:
					_apply_cam_preset(3)
			return
		if k.echo:
			return
		# In Arena 1v1 mode, route ALL real gameplay keys (SettingsStore bindings + Shift sprint)
		# straight into the real C++ HumanController so dribbling, shot charge, Q+D chip & C+D curl
		# behave 100% identically to the main game!
		if mode_tab == 3 and _arena_runtime != null:
			var phys := k.physical_keycode if k.physical_keycode != 0 else k.keycode
			var handled_cpp := _route_arena_key_to_cpp(phys, k.pressed)
			if handled_cpp:
				get_viewport().set_input_as_handled()
				return
		if not k.pressed:
			return
		var phys_hot := k.physical_keycode if k.physical_keycode != 0 else k.keycode
		match phys_hot:
			KEY_T:
				toggle_replay_mode()
				get_viewport().set_input_as_handled()
			KEY_SPACE:
				_toggle_pause()
			KEY_F9:
				if not paused: _toggle_pause()
				step_sim(SIM_DT)
			KEY_R:
				if mode_tab == 3:
					if arena_defender_mode:
						reset_defender_duel(_def_spawn_preset)
					else:
						reset_arena_run(Vector3(0.0, -21.5, 0.0))
				else:
					_repeat_last_shot()
			KEY_G:
				toggle_defender_mode()
				get_viewport().set_input_as_handled()
			KEY_P:
				if mode_tab == 3:
					start_arena_penalty()
			KEY_F:
				if mode_tab == 3:
					start_arena_free_kick()
			KEY_K:
				if mode_tab == 3:
					start_arena_corner()
			KEY_L:
				if mode_tab == 3:
					toggle_arena_player_foot()
			KEY_C:
				if mode_tab != 3:
					_reset_for_mode()
			KEY_1:
				arena_cam_mode = 2
				arena_cam_follow = false
				if _chk_arena_cam != null: _chk_arena_cam.button_pressed = false
				_apply_cam_preset(0)
			KEY_2:
				arena_cam_mode = 2
				arena_cam_follow = false
				if _chk_arena_cam != null: _chk_arena_cam.button_pressed = false
				_apply_cam_preset(1)
			KEY_3:
				arena_cam_mode = 2
				arena_cam_follow = false
				if _chk_arena_cam != null: _chk_arena_cam.button_pressed = false
				_apply_cam_preset(2)
			KEY_4:
				arena_cam_mode = 2
				arena_cam_follow = false
				if _chk_arena_cam != null: _chk_arena_cam.button_pressed = false
				_apply_cam_preset(3)
			KEY_TAB:
				toggle_camera_view()
				get_viewport().set_input_as_handled()
			KEY_5:
				if mode_tab == 3:
					_set_arena_cam_mode(0)
				else:
					_apply_cam_preset(0)
			KEY_6:
				if mode_tab == 3:
					_set_arena_cam_mode(1)
				else:
					_apply_cam_preset(4)


func _try_click_shoot_in_goal(screen_pos: Vector2) -> void:
	if _camera == null:
		return
	var ray_o_w := _camera.project_ray_origin(screen_pos)
	var ray_d_w := _camera.project_ray_normal(screen_pos)
	var inv_b := RAW_TO_WORLD.inverse()
	var ray_o := inv_b * ray_o_w
	var ray_d := (inv_b * ray_d_w).normalized()
	if absf(ray_d.y) < 1e-4:
		return
	var t := (GOAL_LINE_Y - ray_o.y) / ray_d.y
	if t <= 0.0:
		return
	var hit := ray_o + ray_d * t
	if absf(hit.x) <= GOAL_HALF_W + 1.5 and hit.z >= -0.2 and hit.z <= GOAL_HEIGHT + 1.2:
		var tgt := Vector3(clampf(hit.x, -GOAL_HALF_W - 0.8, GOAL_HALF_W + 0.8), GOAL_LINE_Y, clampf(hit.z, BALL_RADIUS, GOAL_HEIGHT + 0.6))
		var origin := Vector3(0.0, -10.45, BALL_RADIUS) if mode_tab == 0 else Vector3(_open_play_ball_origin.x, minf(-3.5, _open_play_ball_origin.y), BALL_RADIUS)
		var lob_h := (4.1 if (mode_tab == 1 and shot_lob_mode) else 0.0)
		var tag := "Парашютик" if lob_h > 0.5 else ("Кручёный" if absf(shot_curl_rad_s) > 3.0 else "Удар")
		fire_shot_to_target(origin, tgt, shot_speed_mps, "%s (x=%+.1f z=%.1f)" % [tag, tgt.x, tgt.z], 0.0, shot_curl_rad_s, lob_h)


func _repeat_last_shot() -> void:
	if _last_shot_spec.is_empty():
		fire_random_penalty()
		return
	if bool(_last_shot_spec.get("cross", false)):
		fire_cross(_last_shot_spec["origin"], _last_shot_spec["target"], float(_last_shot_spec["apex_z"]), String(_last_shot_spec["label"]))
	else:
		fire_shot_to_target(
			_last_shot_spec["origin"], _last_shot_spec["target"],
			float(_last_shot_spec["speed"]), String(_last_shot_spec["label"]),
			float(_last_shot_spec.get("delay", 0.0)),
			float(_last_shot_spec.get("spin_z", 0.0)),
			float(_last_shot_spec.get("lob_apex_z", 0.0))
		)


func _toggle_pause() -> void:
	paused = not paused
	if _btn_pause != null:
		_btn_pause.text = "Пуск (Space)" if paused else "Пауза (Space)"


func _reset_for_mode() -> void:
	ball_in_flight = false
	ball_held = false
	shot_resolved = false
	_pending_shot_delay = 0.0
	_pending_shot_data.clear()
	_ball_preview_pts.clear()
	if _attacker_root != null:
		_attacker_root.visible = (mode_tab == 3)
	if _attacker_ring != null:
		_attacker_ring.visible = (mode_tab == 3)
	if _defender_root != null:
		_defender_root.visible = (mode_tab == 3 and arena_defender_mode)
	if _defender_ring != null:
		_defender_ring.visible = (mode_tab == 3 and arena_defender_mode)
	if mode_tab != 3:
		_hide_wall_rigs()
	if mode_tab == 0:
		ball_pos = Vector3(0.0, -10.45, BALL_RADIUS)
		motor.reset_at(Vector3(0.0, GOAL_LINE_Y - 0.14, 0.0), 0.0)
		shot_outcome_text = "Пенальти: кликни мышкой в любую точку ворот!"
	elif mode_tab == 1:
		enter_open_play_place_stage(true)
		var st := _Brain.compute_stance_target(ball_pos, false)
		motor.reset_at(st["pos"], float(st["yaw"]))
	elif mode_tab == 2:
		ball_pos = Vector3(13.5, -6.5, BALL_RADIUS)
		var st := _Brain.compute_stance_target(ball_pos, false)
		motor.reset_at(st["pos"], float(st["yaw"]))
		shot_outcome_text = "Навесы: выбери тип навеса слева"
	elif arena_defender_mode:
		reset_defender_duel(_def_spawn_preset)
	else:
		reset_arena_run(Vector3(0.0, -21.5, 0.0))


func _select_mode_tab(idx: int) -> void:
	var target_tab := clampi(idx, 0, 3)
	var changed := (target_tab != mode_tab) or (not initialized)
	mode_tab = target_tab
	if mode_tab != 3 and arena_defender_mode:
		arena_defender_mode = false
		if _arena_runtime != null and is_instance_valid(_arena_runtime) and _arena_striker_id >= 0:
			var applied := InputSetup.apply_to_runtime(_arena_runtime, [InputSetup.default_entry()])
			_arena_input_slots = applied.get("slots", {})
			_arena_human_id = _arena_striker_id
			_arena_runtime.set_solo_arena_mode(true, _arena_striker_id)
	for i in _tab_containers.size():
		_tab_containers[i].visible = (i == mode_tab)
	for i in _tab_buttons.size():
		_tab_buttons[i].disabled = (i == mode_tab)
	if _attacker_root != null:
		_attacker_root.visible = (mode_tab == 3)
	if _attacker_ring != null:
		_attacker_ring.visible = (mode_tab == 3)
	if _defender_root != null:
		_defender_root.visible = (mode_tab == 3 and arena_defender_mode)
	if _defender_ring != null:
		_defender_ring.visible = (mode_tab == 3 and arena_defender_mode)
	_update_defender_mode_ui()
	if mode_tab != 3:
		_hide_wall_rigs()
	if mode_tab != 0:
		_auto_series = false
		if _chk_auto != null: _chk_auto.button_pressed = false
	if mode_tab != 1:
		_orbit_ball_demo = false
		if _chk_orbit_demo != null: _chk_orbit_demo.button_pressed = false
	if changed:
		if mode_tab == 3:
			_ensure_arena_runtime()
			_set_arena_cam_mode(arena_cam_mode if arena_cam_mode <= 1 else 0)
		else:
			_release_arena_inputs()
			_apply_cam_preset(0)
		_reset_for_mode()


# ---------------------------------------------------------------------------
# Arena 1v1 (REAL C++ GameplayFootball Footballer vs Keeper v2!)
# ---------------------------------------------------------------------------

static func _match_pos_to_lab(mp: Vector3) -> Vector3:
	return Vector3(-mp.y, (mp.x - MATCH_GOAL_X) + GOAL_LINE_Y, mp.z)


static func _lab_pos_to_match(lp: Vector3) -> Vector3:
	return Vector3((lp.y - GOAL_LINE_Y) + MATCH_GOAL_X, -lp.x, lp.z)


static func _match_vec_to_lab(mv: Vector3) -> Vector3:
	return Vector3(-mv.y, mv.x, mv.z)


static func _lab_vec_to_match(lv: Vector3) -> Vector3:
	return Vector3(lv.y, -lv.x, lv.z)


func _ensure_arena_runtime() -> bool:
	if _arena_runtime != null and is_instance_valid(_arena_runtime) and _arena_human_id >= 0:
		return true
	var existing := get_tree().get_nodes_in_group("gpf_runtime")
	if not existing.is_empty():
		_arena_runtime = existing[0]
	else:
		_arena_runtime = RUNTIME_SCENE.instantiate()
		_arena_runtime.set("auto_start_match", false)
		_arena_runtime.add_to_group("gpf_runtime")
		add_child(_arena_runtime)
	if _arena_runtime == null:
		push_error("KeeperV2Lab: GpfRuntimeNode unavailable")
		return false

	_arena_runtime.set_manual_step(true)
	_arena_runtime.set_human_control(true)
	if not _arena_runtime.is_runtime_ready():
		_arena_runtime.start_runtime_now()
	if not _arena_runtime.is_runtime_ready():
		push_error("KeeperV2Lab: C++ runtime failed: " + str(_arena_runtime.get_last_error()))
		return false

	var pkg: Dictionary = MATCH_FIXTURE.build("")
	if pkg.is_empty():
		push_error("KeeperV2Lab: failed to build match package for Arena")
		return false
	_arena_runtime.set_match_package(pkg)

	# Register ONE Home controller (side = -1) so the single Arena footballer is NEVER split
	# across two HumanGamers; our unified Arena input bridge feeds BOTH Keyboard AND any connected
	# Gamepad (hot-plug safe, exact SettingsStore bindings, live 360-deg camera-relative direction!)
	# directly into this single controller!
	var applied := InputSetup.apply_to_runtime(_arena_runtime, [InputSetup.default_entry()])
	_arena_input_slots = applied.get("slots", {})
	SettingsStore.apply_to_runtime(_arena_runtime)

	if not _arena_runtime.restart_match():
		push_error("KeeperV2Lab: Arena restart_match failed: " + str(_arena_runtime.get_last_error()))
		return false

	var all_ids: Array = _arena_runtime.get_player_ids()
	_arena_striker_id = int(_arena_runtime.get_human_player_id())
	var valid_striker := false
	for entry in all_ids:
		if int(entry.get("id", -1)) == _arena_striker_id and int(entry.get("team", -1)) == 0 and String(entry.get("role", "")) != "goalkeeper":
			valid_striker = true
			break
	if not valid_striker:
		_arena_striker_id = -1
		for entry in all_ids:
			if int(entry.get("team", -1)) == 0 and String(entry.get("role", "")) != "goalkeeper":
				_arena_striker_id = int(entry.get("id", -1))
				break
	_arena_defender_id = -1
	for entry in all_ids:
		if int(entry.get("team", -1)) == 1 and String(entry.get("role", "")) != "goalkeeper":
			var r_str := String(entry.get("role", "")).to_lower()
			if _arena_defender_id < 0 or r_str.find("cb") >= 0 or r_str.find("def") >= 0:
				_arena_defender_id = int(entry.get("id", -1))
				if r_str.find("cb") >= 0 or r_str.find("def") >= 0:
					break
	_arena_human_id = _arena_defender_id if (arena_defender_mode and _arena_defender_id >= 0) else _arena_striker_id
	if _arena_striker_id < 0:
		push_error("KeeperV2Lab: no outfield player found in C++ match")
		return false

	if _arena_runtime.has_method("set_solo_arena_mode"):
		_arena_runtime.set_solo_arena_mode(true, _arena_human_id)
	else:
		_arena_runtime.set_solo_dribble_mode(true, _arena_human_id)
	if _arena_runtime.has_method("load_arena_extra_anim"):
		for extra_rel in [
			"res://assets/lab_anims/mixamo/chip_straight_walk.anim",
			"res://assets/lab_anims/mixamo/chip_straight_sprint.anim",
			"res://assets/lab_anims/mixamo/chip_straight_idle.anim",
			"res://assets/lab_anims/mixamo/chip_side_walk.anim",
			"res://assets/lab_anims/mixamo/chip_side_sprint.anim",
			"res://assets/lab_anims/mixamo/chip_side_idle.anim",
			"res://assets/lab_anims/mixamo/setpiece_penalty_kick.anim",
			"res://assets/lab_anims/mixamo/setpiece_power_kick.anim",
			"res://assets/lab_anims/mixamo/curl_walk_short.anim",
			"res://assets/lab_anims/mixamo/curl_walk_long.anim",
			"res://assets/lab_anims/mixamo/curl_sprint_short.anim",
			"res://assets/lab_anims/mixamo/curl_sprint_long.anim",
			"res://assets/lab_anims/mixamo/curl_idle.anim",
		]:
			if FileAccess.file_exists(extra_rel):
				_arena_runtime.load_arena_extra_anim(ProjectSettings.globalize_path(extra_rel))
	if _arena_runtime.has_method("debug_set_player_left_footed"):
		_arena_runtime.debug_set_player_left_footed(arena_player_left_footed)
	if _arena_runtime.has_method("set_lab_net_enabled"):
		_arena_runtime.set_lab_net_enabled(true)
	_build_dynamic_goal_net()
	return true


static func _lab_pos_to_net_local(lp: Vector3) -> Vector3:
	var sx_fit := GOAL_HALF_W / 3.70
	var sz_fit := GOAL_HEIGHT / 2.50
	return Vector3(-lp.x / sx_fit, lp.z / sz_fit, lp.y - GOAL_LINE_Y)


static func _lab_vec_to_net_local(lv: Vector3) -> Vector3:
	var sx_fit := GOAL_HALF_W / 3.70
	var sz_fit := GOAL_HEIGHT / 2.50
	return Vector3(-lv.x / sx_fit, lv.z / sz_fit, lv.y)


static func _net_local_to_lab_pos(np: Vector3) -> Vector3:
	var sx_fit := GOAL_HALF_W / 3.70
	var sz_fit := GOAL_HEIGHT / 2.50
	return Vector3(-np.x * sx_fit, GOAL_LINE_Y + np.z, np.y * sz_fit)


static func _net_local_to_lab_vec(nv: Vector3) -> Vector3:
	var sx_fit := GOAL_HALF_W / 3.70
	var sz_fit := GOAL_HEIGHT / 2.50
	return Vector3(-nv.x * sx_fit, nv.z, nv.y * sz_fit)


func _collect_lab_net_capsules() -> Array:
	var caps: Array = []
	# Goalkeeper torso + legs capsules when near/inside the goal box.
	if not _last_ik_out.is_empty() and _last_ik_out.has("fk"):
		var fk: Dictionary = _last_ik_out["fk"]
		var body_p: Vector3 = (fk["body"] as Transform3D).origin
		if body_p.y > GOAL_LINE_Y - 1.1:
			var head_p: Vector3 = (fk["head"] as Transform3D).origin if fk.has("head") else (body_p + Vector3(0.0, 0.0, 0.7))
			caps.append({
				"a": _lab_pos_to_net_local(body_p),
				"b": _lab_pos_to_net_local(head_p),
				"r": 0.24,
			})
			if fk.has("left_boot"):
				var lb_p: Vector3 = (fk["left_boot"] as Transform3D).origin
				caps.append({"a": _lab_pos_to_net_local(body_p), "b": _lab_pos_to_net_local(lb_p), "r": 0.16})
			if fk.has("right_boot"):
				var rb_p: Vector3 = (fk["right_boot"] as Transform3D).origin
				caps.append({"a": _lab_pos_to_net_local(body_p), "b": _lab_pos_to_net_local(rb_p), "r": 0.16})
	# Striker torso capsule in Arena 1v1 if running into the goal.
	if mode_tab == 3 and arena_att_pos.y > GOAL_LINE_Y - 0.8:
		caps.append({
			"a": _lab_pos_to_net_local(Vector3(arena_att_pos.x, arena_att_pos.y, 0.25)),
			"b": _lab_pos_to_net_local(Vector3(arena_att_pos.x, arena_att_pos.y, 1.65)),
			"r": 0.26,
		})
	return caps


func _build_dynamic_goal_net() -> void:
	if _dyn_goal_net != null or _arena_runtime == null:
		return
	var layout: Dictionary = {}
	_dyn_net_using_box_sim = false
	if _arena_runtime.has_method("get_lab_net_layout"):
		layout = _arena_runtime.get_lab_net_layout()
		if not layout.is_empty():
			_dyn_net_using_box_sim = true
	if layout.is_empty() and _arena_runtime.has_method("get_goal_net_layout"):
		layout = _arena_runtime.get_goal_net_layout()
	if layout.is_empty():
		return
	_dyn_net_uvs.clear()
	_dyn_net_indices.clear()
	var panels: Array[Vector2i] = [
		Vector2i(int(layout["width"]), int(layout["height"])),
		Vector2i(int(layout["width"]), int(layout["depth"])),
		Vector2i(int(layout["depth"]), int(layout["height"])),
		Vector2i(int(layout["depth"]), int(layout["height"])),
	]
	var base := 0
	for panel in panels:
		var cols := panel.x + 1
		for j in panel.y + 1:
			for i in cols:
				_dyn_net_uvs.append(Vector2(i, j))
		for j in panel.y:
			for i in panel.x:
				var a := base + j * cols + i
				_dyn_net_indices.append(a)
				_dyn_net_indices.append(a + 1)
				_dyn_net_indices.append(a + cols + 1)
				_dyn_net_indices.append(a)
				_dyn_net_indices.append(a + cols + 1)
				_dyn_net_indices.append(a + cols)
		base += cols * (panel.y + 1)

	var shader := load("res://shaders/goal_net.gdshader") as Shader
	var mat: Material = null
	if shader != null:
		var sm := ShaderMaterial.new()
		sm.shader = shader
		sm.set_shader_parameter("net_tint", Color(0.96, 0.98, 1.0))
		if _dyn_net_using_box_sim:
			sm.set_shader_parameter("use_vertex_normal", true)
			sm.set_shader_parameter("use_pristine_grid", true)
			# FIFA BS EN 748 stadium net: 116 mm cell (42x14x14 * 1.5 = 63x21x21 exact integer fit) & 4.4 mm twine (0.038)
			sm.set_shader_parameter("net_uv_scale", 1.5)
			sm.set_shader_parameter("net_thread", 0.038)
		mat = sm
	_dyn_goal_net = MeshInstance3D.new()
	_dyn_goal_net.name = "DynamicGoalNet"
	_dyn_goal_net.mesh = ArrayMesh.new()
	_dyn_goal_net.material_override = mat
	_dyn_goal_net.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	_stage.add_child(_dyn_goal_net)
	# Hide the placeholder translucent net panels now that the real C++ cloth net is active!
	for sn in _static_net_nodes:
		if sn != null:
			sn.visible = false
	_update_dynamic_goal_net()


func _fetch_lab_net_mesh_data() -> Dictionary:
	if _arena_runtime == null or not is_instance_valid(_arena_runtime):
		return {}
	if _dyn_net_using_box_sim and _arena_runtime.has_method("get_lab_net_mesh"):
		var raw: Dictionary = _arena_runtime.get_lab_net_mesh()
		var local_pts: PackedVector3Array = raw.get("positions", PackedVector3Array())
		var local_norms: PackedVector3Array = raw.get("normals", PackedVector3Array())
		if local_pts.size() != _dyn_net_uvs.size() or local_pts.is_empty():
			return {}
		var lab_pts := PackedVector3Array()
		var lab_norms := PackedVector3Array()
		lab_pts.resize(local_pts.size())
		lab_norms.resize(local_pts.size())
		var sx_fit := GOAL_HALF_W / 3.70
		var sz_fit := GOAL_HEIGHT / 2.50
		for i in local_pts.size():
			var p: Vector3 = local_pts[i]
			lab_pts[i] = Vector3(-p.x * sx_fit, GOAL_LINE_Y + p.z, p.y * sz_fit)
			if i < local_norms.size():
				var n: Vector3 = local_norms[i]
				lab_norms[i] = Vector3(-n.x, n.z, n.y).normalized()
			else:
				lab_norms[i] = Vector3(0.0, 1.0, 0.0)
		return {
			"pts": lab_pts,
			"norms": lab_norms,
			"max_disp": float(raw.get("max_disp", 0.0)),
			"headline_sag": float(raw.get("headline_sag", 0.0)),
		}
	# Legacy fallback
	var scene_pts: PackedVector3Array = _arena_runtime.get_goal_net_positions(1)
	if scene_pts.size() != _dyn_net_uvs.size() or scene_pts.is_empty():
		return {}
	var lab_pts_l := PackedVector3Array()
	lab_pts_l.resize(scene_pts.size())
	var sx_f := GOAL_HALF_W / 3.70
	var sz_f := GOAL_HEIGHT / 2.50
	for i in scene_pts.size():
		var s: Vector3 = scene_pts[i]
		var depth := -s.x - MATCH_GOAL_X
		lab_pts_l[i] = Vector3(-s.z * sx_f, GOAL_LINE_Y + depth, s.y * sz_f)
	return {"pts": lab_pts_l, "norms": PackedVector3Array(), "max_disp": 0.0, "headline_sag": 0.0}


func _upload_goal_net_mesh(lab_pts: PackedVector3Array, lab_norms: PackedVector3Array) -> void:
	if _dyn_goal_net == null or lab_pts.size() != _dyn_net_uvs.size() or lab_pts.is_empty():
		return
	if lab_pts == _dyn_net_last_pts:
		return
	_dyn_net_last_pts = lab_pts
	_dyn_net_last_norms = lab_norms
	var arrays := []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = lab_pts
	if lab_norms.size() == lab_pts.size():
		arrays[Mesh.ARRAY_NORMAL] = lab_norms
	arrays[Mesh.ARRAY_TEX_UV] = _dyn_net_uvs
	arrays[Mesh.ARRAY_INDEX] = _dyn_net_indices
	var am := _dyn_goal_net.mesh as ArrayMesh
	am.clear_surfaces()
	am.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)


func _update_dynamic_goal_net() -> void:
	if _dyn_goal_net == null or _arena_runtime == null or not is_instance_valid(_arena_runtime):
		return
	var data := _fetch_lab_net_mesh_data()
	if data.is_empty():
		return
	_dyn_net_max_disp = float(data.get("max_disp", 0.0))
	_dyn_net_headline_sag = float(data.get("headline_sag", 0.0))
	_upload_goal_net_mesh(data["pts"], data["norms"])


func _release_arena_inputs() -> void:
	for i in 4:
		_arena_held_dirs[i] = false
	_arena_kb_actions.clear()
	_arena_event_sticks.clear()
	_arena_stick_raw = Vector2.ZERO
	_arena_last_dir_match = Vector2.ZERO
	_arena_last_screen_v = Vector2.ZERO
	if _arena_runtime != null and is_instance_valid(_arena_runtime):
		if _arena_runtime.has_method("set_keyboard_direction_override"):
			_arena_runtime.set_keyboard_direction_override(false, Vector2.ZERO)
		for fn in 18:
			_arena_runtime.set_button(fn, false)


func _set_arena_cam_mode(mode: int) -> void:
	arena_cam_mode = clampi(mode, 0, 2)
	arena_cam_follow = (arena_cam_mode != 2)
	arena_cam_yaw_offset = 0.0
	_arena_cam_look_ready = false
	if _chk_arena_cam != null:
		_chk_arena_cam.button_pressed = (arena_cam_mode == 0)
	if arena_cam_mode != 2:
		_update_arena_camera(0.016, true)
	_update_cam_toggle_labels()
	_sync_arena_all_inputs()


func toggle_camera_view() -> void:
	if mode_tab == 3:
		_set_arena_cam_mode(1 if arena_cam_mode != 1 else 0)
	else:
		_apply_cam_preset(4 if _cam_preset_idx != 4 else 0)
		_update_cam_toggle_labels()


func _update_cam_toggle_labels() -> void:
	var is_broadcast := (arena_cam_mode == 1) if mode_tab == 3 else (_cam_preset_idx == 4)
	var label_txt := "Камера: Трансляция [Tab / L3]" if is_broadcast else "Камера: От 3-го лица [Tab / L3]"
	if _btn_cam_toggle != null:
		_btn_cam_toggle.text = label_txt
	if _btn_arena_cam_toggle != null:
		_btn_arena_cam_toggle.text = "Вид: Трансляция → 3-е лицо (Tab)" if is_broadcast else "Вид: 3-е лицо → Трансляция (Tab)"


func toggle_defender_mode() -> void:
	set_arena_defender_mode(not arena_defender_mode)


func set_arena_defender_mode(enabled: bool) -> void:
	if enabled:
		arena_defender_mode = true
		if mode_tab != 3:
			_select_mode_tab(3)
			return
		if not _ensure_arena_runtime():
			arena_defender_mode = false
			_update_defender_mode_ui()
			return
		if _arena_defender_id < 0 or _arena_striker_id < 0:
			push_error("KeeperV2Lab: missing defender/striker player IDs")
			arena_defender_mode = false
			_update_defender_mode_ui()
			return
		var away_entry := {"side": "away", "kind": "keyboard", "device": InputSetup.KEYBOARD_DEVICE, "name": InputSetup.KEYBOARD_NAME}
		var applied := InputSetup.apply_to_runtime(_arena_runtime, [away_entry])
		_arena_input_slots = applied.get("slots", {})
		_arena_human_id = _arena_defender_id
		if _arena_runtime.has_method("set_solo_arena_duel_mode"):
			_arena_runtime.set_solo_arena_duel_mode(true, _arena_defender_id, _arena_striker_id)
		_update_defender_mode_ui()
		reset_defender_duel(_def_spawn_preset)
	else:
		arena_defender_mode = false
		if _arena_runtime != null and is_instance_valid(_arena_runtime) and _arena_striker_id >= 0:
			var applied := InputSetup.apply_to_runtime(_arena_runtime, [InputSetup.default_entry()])
			_arena_input_slots = applied.get("slots", {})
			_arena_human_id = _arena_striker_id
			_arena_runtime.set_solo_arena_mode(true, _arena_striker_id)
		_update_defender_mode_ui()
		if mode_tab == 3:
			reset_arena_run(Vector3(0.0, -21.5, 0.0))


func _update_defender_mode_ui() -> void:
	var active_def := (mode_tab == 3 and arena_defender_mode)
	if _defender_root != null:
		_defender_root.visible = active_def
	if _defender_ring != null:
		_defender_ring.visible = active_def
	if _btn_defender_toggle != null:
		_btn_defender_toggle.text = "Режим: ЗАЩИТНИК ✓ [G]" if active_def else "Режим: Защитник [G]"
		_btn_defender_toggle.modulate = Color(0.55, 1.0, 0.72) if active_def else Color.WHITE
	if _row_striker_starts != null:
		_row_striker_starts.visible = not active_def
	if _row_defender_starts != null:
		_row_defender_starts.visible = active_def
	if _lbl_arena_help != null:
		if active_def:
			_lbl_arena_help.text = (
				"РЕЖИМ ЗАЩИТНИКА (1v1, синий — ты, красный — ИИ-нападающий):\n"
				+ "• ←↑↓→ или левый стик геймпада — бег и позиционирование\n"
				+ "• E / Shift (R1) — спринт | C (R2) — дриблинг / стойка\n"
				+ "• S (A/×) — отбор / прессинг (Interfere)\n"
				+ "• A (B/○) — ПОДКАТ (Sliding)\n"
				+ "• Удержи мяч %.1f с после отбора (или выбей / мяч ушёл / гол) → сброс\n" % defender_hold_target
				+ "• R / Back — сброс дуэли | G — назад в Атаку | Tab/L3 — Камера"
			)
		else:
			_lbl_arena_help.text = (
				"Реальный игрок и физика из основной игры (C++):\n"
				+ "• ←↑↓→ или левый стик геймпада — бег и дриблинг\n"
				+ "• E / Shift (R1) — спринт | C (L2) — плотный дриблинг\n"
				+ "• D (X/□) удерживать — УДАР со шкалой силы!\n"
				+ "• Q + D (L1 + удар) — ПАРАШЮТИК (чип)!\n"
				+ "• C + D (L2/R2 + удар) — КРУЧЁНЫЙ удар!\n"
				+ "• A (B/○) — навес | S (A/×) — пас | V — выход ГК | R — сброс\n"
				+ "• P — ПЕНАЛЬТИ | F — ШТРАФНОЙ (с места мяча + стенка) | K — УГЛОВОЙ | L — Нога | Tab/L3 — Камера"
			)


func reset_defender_duel(preset: String = "center") -> void:
	if not _ensure_arena_runtime():
		return
	if _arena_defender_id < 0 or _arena_striker_id < 0:
		return
	if bool(_arena_chip_demo.get("active", false)):
		_arena_chip_demo.clear()
		sim_time_scale = 1.0
		if arena_cam_mode == 3:
			arena_cam_mode = 0
	_def_spawn_preset = preset
	_arena_set_piece_kind = 0
	_arena_sp_cam_hold = 0.0
	_hide_wall_rigs()
	if _arena_runtime.has_method("set_solo_arena_hold_player"):
		_arena_runtime.set_solo_arena_hold_player(false)
	if _arena_reticle != null:
		_arena_reticle.visible = false
	_release_arena_inputs()

	var away_entry := {"side": "away", "kind": "keyboard", "device": InputSetup.KEYBOARD_DEVICE, "name": InputSetup.KEYBOARD_NAME}
	var applied := InputSetup.apply_to_runtime(_arena_runtime, [away_entry])
	_arena_input_slots = applied.get("slots", {})
	_arena_human_id = _arena_defender_id
	if _arena_runtime.has_method("set_solo_arena_duel_mode"):
		_arena_runtime.set_solo_arena_duel_mode(true, _arena_defender_id, _arena_striker_id)

	var att_lab := Vector3(0.0, -32.0, 0.0)
	var def_lab := Vector3(0.0, -21.0, 0.0)
	match preset:
		"close":
			att_lab = Vector3(0.0, -25.0, 0.0)
			def_lab = Vector3(0.0, -16.0, 0.0)
		"left_flank":
			att_lab = Vector3(-12.0, -28.0, 0.0)
			def_lab = Vector3(-7.0, -18.5, 0.0)
		"right_flank":
			att_lab = Vector3(12.0, -28.0, 0.0)
			def_lab = Vector3(7.0, -18.5, 0.0)

	var def_m := _lab_pos_to_match(def_lab)
	var att_m := _lab_pos_to_match(att_lab)
	_arena_runtime.debug_reset_arena_duel(def_m, att_m, Vector3(0.65, 0.0, BALL_RADIUS))
	_arena_runtime.step_fixed(1)

	var snap: Dictionary = _arena_runtime.get_snapshot()
	var info: Dictionary = _arena_runtime.get_dribble_debug_info()
	_arena_last_snap = snap
	_prev_arena_snap = snap
	_arena_cpp_pose = _arena_runtime.get_player_pose(_arena_defender_id)
	_prev_arena_cpp_pose = _arena_cpp_pose
	_arena_opp_pose = _arena_runtime.get_player_pose(_arena_striker_id)
	_prev_arena_opp_pose = _arena_opp_pose
	var lt: Dictionary = info.get("last_touch", {})
	_arena_last_touch_tick = int(lt.get("tick", -1))

	arena_def_pos = _match_pos_to_lab(info.get("player_pos", def_m))
	arena_def_pos.z = 0.0
	_prev_arena_def_pos = arena_def_pos
	arena_def_vel = Vector3.ZERO
	arena_att_pos = _match_pos_to_lab(info.get("opp_pos", att_m))
	arena_att_pos.z = 0.0
	_prev_arena_att_pos = arena_att_pos
	arena_att_vel = Vector3.ZERO

	_def_hold_timer = 0.0
	_def_last_touch_player_id = _arena_striker_id
	_def_round_outcome = ""
	_def_reset_delay = 1.5
	arena_has_ball = false
	_arena_shot_active = false
	_arena_contact_cooldown = 0.0
	_arena_rush_grace_timer = 0.0
	_arena_charge_ratio = 0.0
	_arena_shooter_telegraphed = false
	_arena_last_shot_speed = 0.0
	arena_reset_timer = 0.0
	ball_in_flight = false
	ball_held = false
	shot_resolved = false
	_keeper_touched_shot = false
	_last_contact = {}
	_ball_preview_pts.clear()

	ball_pos = _match_pos_to_lab(info.get("ball_pos_sim", att_m + Vector3(0.65, 0.0, BALL_RADIUS)))
	_prev_ball_pos = ball_pos
	_prev_ball_rot = _ball_roll_rot
	ball_vel = Vector3.ZERO
	ball_spin_z = 0.0
	ball_topspin = 0.0
	var st := _Brain.compute_stance_target(ball_pos, false)
	motor.reset_at(st["pos"], float(st["yaw"]))
	_prev_keeper_pose = {}
	_arena_cam_look_ready = false
	_update_defender_mode_ui()
	shot_outcome_text = "ЗАЩИТНИК 1v1: отбери и удержи мяч %.1f с | S (A/×) отбор | A (B/○) подкат | E/Shift спринт" % defender_hold_target
	if arena_cam_mode != 2:
		_update_arena_camera(0.016, true, 1.0)


func _route_arena_key_to_cpp(keycode: int, pressed: bool) -> bool:
	if _arena_runtime == null:
		return false
	var fns: Array = SettingsStore.functions_for_key(keycode)
	var touched := false
	for fn_v in fns:
		var fn := int(fn_v)
		if fn >= 0 and fn <= 3:
			_arena_held_dirs[fn] = pressed
			touched = true
		elif fn >= 4 and fn <= 15:
			_arena_kb_actions[fn] = pressed
			touched = true
	# Also allow Shift as extra sprint key alongside default E (same as dribble_lab.gd!)
	if keycode == KEY_SHIFT:
		_arena_kb_actions[14] = pressed
		touched = true
	if touched:
		_sync_arena_all_inputs()
	return touched


func _is_gamepad_code_pressed(dev: int, code: int) -> bool:
	if code >= 0:
		return Input.is_joy_button_pressed(dev, code)
	# Negative code encodes axis half (SettingsStore convention: -(2*axis+1)=neg, -(2*axis+2)=pos)
	var idx := (-code) - 1
	var axis := idx >> 1
	var positive := (idx & 1) == 1
	var val := Input.get_joy_axis(dev, axis)
	return (val > 0.35) if positive else (val < -0.35)


func _is_phys_fn_pressed(fn: int) -> bool:
	var code := SettingsStore.key_for_function(fn)
	if code == 0:
		return false
	return Input.is_physical_key_pressed(code) or Input.is_key_pressed(code)


func _sync_arena_all_inputs() -> void:
	if _arena_runtime == null or not is_instance_valid(_arena_runtime) or _arena_test_direct_cpp_input:
		return
	if bool(_arena_chip_demo.get("active", false)):
		return

	# 1. Read combined screen-space direction (move_r, move_f) from:
	#    - Live physical keyboard polling (works on Russian & English layouts, immune to GUI focus!)
	#    - _arena_held_dirs (for headless tests & event routing)
	#    - ALL connected Gamepads (left stick + D-pad + event fallback)
	var kb_up := bool(_arena_held_dirs[0]) or _is_phys_fn_pressed(0)
	var kb_right := bool(_arena_held_dirs[1]) or _is_phys_fn_pressed(1)
	var kb_down := bool(_arena_held_dirs[2]) or _is_phys_fn_pressed(2)
	var kb_left := bool(_arena_held_dirs[3]) or _is_phys_fn_pressed(3)
	var move_r := (1.0 if kb_right else 0.0) - (1.0 if kb_left else 0.0)
	var move_f := (1.0 if kb_up else 0.0) - (1.0 if kb_down else 0.0)
	var pads := Input.get_connected_joypads()
	var gp_buttons: Array = SettingsStore.gamepad_buttons()
	var gp_funcs: Array = SettingsStore.gamepad_functions()

	for dev_v in pads:
		var dev := int(dev_v)
		var sx := Input.get_joy_axis(dev, JOY_AXIS_LEFT_X)
		var sy := Input.get_joy_axis(dev, JOY_AXIS_LEFT_Y)
		var stick := Vector2(sx, -sy) # +X = screen right, +Y = screen up
		if stick.length() <= 0.16 and _arena_event_sticks.has(dev):
			var ev_s: Vector2 = _arena_event_sticks[dev]
			stick = Vector2(ev_s.x, -ev_s.y)
		if stick.length() > 0.16:
			move_r += stick.x
			move_f += stick.y
		if Input.is_joy_button_pressed(dev, JOY_BUTTON_DPAD_RIGHT): move_r += 1.0
		if Input.is_joy_button_pressed(dev, JOY_BUTTON_DPAD_LEFT):  move_r -= 1.0
		if Input.is_joy_button_pressed(dev, JOY_BUTTON_DPAD_UP):    move_f += 1.0
		if Input.is_joy_button_pressed(dev, JOY_BUTTON_DPAD_DOWN):  move_f -= 1.0

	var screen_v := Vector2(move_r, move_f)
	if screen_v.length() > 1.0:
		screen_v = screen_v.normalized()
	_arena_last_screen_v = screen_v

	# 2. Project screen-space direction onto LIVE camera horizontal basis -> exact 360-deg Match direction!
	#    During real C++ Penalty (6) or Free Kick (3), feed screen_v directly so Penalty reticle & Free Kick
	#    aim/curl match the on-screen axes 1:1!
	var sp_pres_type := int(_arena_last_snap.get("presentation_type", 0))
	var in_sp_aim := (_arena_set_piece_kind in [3, 4, 6]) and (sp_pres_type in [3, 4, 6])
	var dir_match := Vector2.ZERO
	if in_sp_aim:
		dir_match = screen_v
		_arena_was_in_sp_aim = true
		if sp_pres_type in [3, 4]:
			# HumanController::_UpdateSetPieceAim reads raw directional buttons (0=Up, 1=Right, 2=Down, 3=Left)
			# plus analog screen_v via set_keyboard_direction_override in soloArenaMode.
			_arena_runtime.set_button(1, screen_v.x > 0.16)
			_arena_runtime.set_button(3, screen_v.x < -0.16)
			_arena_runtime.set_button(0, screen_v.y > 0.16)
			_arena_runtime.set_button(2, screen_v.y < -0.16)
	else:
		if _arena_was_in_sp_aim:
			_arena_was_in_sp_aim = false
			for dir_fn in 4:
				_arena_runtime.set_button(dir_fn, false)
		if screen_v.length_squared() > 0.01:
			if _camera != null:
				var cam_b := _camera.global_transform.basis
				var fwd_w := Vector3(-cam_b.z.x, 0.0, -cam_b.z.z)
				fwd_w = fwd_w.normalized() if fwd_w.length_squared() > 1e-4 else Vector3(0.0, 0.0, 1.0)
				var right_w := Vector3(cam_b.x.x, 0.0, cam_b.x.z)
				right_w = right_w.normalized() if right_w.length_squared() > 1e-4 else Vector3(-1.0, 0.0, 0.0)
				var inv_b := RAW_TO_WORLD.inverse()
				var fwd_m := _lab_vec_to_match(inv_b * fwd_w)
				var right_m := _lab_vec_to_match(inv_b * right_w)
				var dm := Vector2(fwd_m.x * screen_v.y + right_m.x * screen_v.x, fwd_m.y * screen_v.y + right_m.y * screen_v.x)
				if dm.length_squared() > 1e-4:
					dir_match = dm.normalized()
			else:
				dir_match = Vector2(screen_v.y, -screen_v.x).normalized()
	_arena_last_dir_match = dir_match

	if _arena_runtime.has_method("set_keyboard_direction_override"):
		_arena_runtime.set_keyboard_direction_override(true, dir_match)
	else:
		_arena_runtime.set_move(dir_match.x, dir_match.y)

	# 3. Combine Keyboard (physical keys + event state) + Gamepad action buttons (fn 4..15)!
	# When the keeper holds the ball in Arena (ball_held), engage Super Cancel (fn 13) so C++ HumanController's
	# loose-ball magnet NEVER drags the footballer toward the keeper; if user pushes stick/arrows, also enable
	# Dribble (fn 15) when not sprinting so the user retains 100% free manual movement away from the keeper!
	var want_manual_move := (screen_v.length_squared() > 0.01)
	for fn in range(4, 16):
		var active := bool(_arena_kb_actions.get(fn, false)) or _is_phys_fn_pressed(fn)
		if not active and fn == 14 and Input.is_physical_key_pressed(KEY_SHIFT):
			active = true
		if not active and not pads.is_empty() and fn < gp_funcs.size():
			var btn_slot := int(gp_funcs[fn])
			if btn_slot >= 0 and btn_slot < gp_buttons.size():
				var code := int(gp_buttons[btn_slot])
				for dev_v in pads:
					if _is_gamepad_code_pressed(int(dev_v), code):
						active = true
						break
		if ball_held:
			if fn == 13:
				active = true
			elif fn == 15 and want_manual_move:
				active = true
			elif fn in [4, 5, 6, 7, 9, 10, 11]:
				active = false
		_arena_runtime.set_button(fn, active)


func _is_arena_force_rush_pressed() -> bool:
	if arena_force_rush_override or Input.is_physical_key_pressed(KEY_V) or Input.is_key_pressed(KEY_V):
		return true
	for dev_v in Input.get_connected_joypads():
		if Input.is_joy_button_pressed(int(dev_v), JOY_BUTTON_RIGHT_STICK):
			return true
	return false


func reset_arena_run(start_pos_lab: Vector3 = Vector3(0.0, -21.5, 0.0)) -> void:
	if not _ensure_arena_runtime():
		return
	if bool(_arena_chip_demo.get("active", false)):
		var restore_cam := int(_arena_chip_demo.get("prev_cam", 0))
		_arena_chip_demo.clear()
		sim_time_scale = 1.0
		if arena_cam_mode == 3:
			arena_cam_mode = restore_cam if restore_cam <= 1 else 0
	_arena_set_piece_kind = 0
	_arena_sp_cam_hold = 0.0
	if _arena_runtime.has_method("set_solo_arena_hold_player"):
		_arena_runtime.set_solo_arena_hold_player(false)
	if _arena_reticle != null:
		_arena_reticle.visible = false
	_release_arena_inputs()
	var m_pos := _lab_pos_to_match(Vector3(start_pos_lab.x, start_pos_lab.y, 0.0))
	# Place ball 0.65m in front of player toward the +X goal in Match space
	_arena_runtime.debug_reset_solo_dribble(m_pos, Vector3(0.65, 0.0, BALL_RADIUS))
	if _dyn_net_using_box_sim and _arena_runtime.has_method("reset_lab_net"):
		_arena_runtime.reset_lab_net()
	if not _replay_ring.is_empty():
		_replay_saved = _replay_ring.duplicate()
		_replay_ring.clear()
	_arena_runtime.step_fixed(1)

	var snap: Dictionary = _arena_runtime.get_snapshot()
	var info: Dictionary = _arena_runtime.get_dribble_debug_info()
	_arena_last_snap = snap
	_prev_arena_snap = snap
	_arena_cpp_pose = _arena_runtime.get_player_pose(_arena_human_id)
	_prev_arena_cpp_pose = _arena_cpp_pose
	_sync_arena_wall_poses(info, true)
	_arena_last_body_collision_ms = int(info.get("last_body_collision_ms", 0))
	var lt: Dictionary = info.get("last_touch", {})
	_arena_last_touch_tick = int(lt.get("tick", -1))

	arena_att_pos = _match_pos_to_lab(info.get("player_pos", m_pos))
	arena_att_pos.z = 0.0
	_prev_arena_att_pos = arena_att_pos
	arena_att_vel = Vector3.ZERO
	arena_has_ball = true
	_arena_shot_active = false
	_arena_contact_cooldown = 0.0
	_arena_rush_grace_timer = 0.0
	_arena_charge_ratio = 0.0
	_arena_shooter_telegraphed = false
	_arena_last_shot_speed = 0.0
	arena_reset_timer = 0.0
	ball_in_flight = false
	ball_held = false
	shot_resolved = false
	_keeper_touched_shot = false
	_last_contact = {}
	_ball_preview_pts.clear()

	ball_pos = _match_pos_to_lab(info.get("ball_pos_sim", m_pos + Vector3(0.65, 0.0, BALL_RADIUS)))
	_prev_ball_pos = ball_pos
	_prev_ball_rot = _ball_roll_rot
	ball_vel = Vector3.ZERO
	ball_spin_z = 0.0
	ball_topspin = 0.0
	var st := _Brain.compute_stance_target(ball_pos, false)
	motor.reset_at(st["pos"], float(st["yaw"]))
	_prev_keeper_pose = {}
	_arena_cam_look_ready = false
	shot_outcome_text = "Арена 1v1 (реальный C++ игрок): ←↑↓→ бег | E/Shift спринт | D удар (держи!) | Q+D парашютик | C+D кручёный"
	if arena_cam_mode != 2:
		_update_arena_camera(0.016, true, 1.0)


func start_arena_chip_demo(mode: String = "straight") -> void:
	if arena_defender_mode:
		set_arena_defender_mode(false)
	if mode_tab != 3:
		_select_mode_tab(3)
	if not _ensure_arena_runtime():
		return
	var prev_cam := arena_cam_mode if arena_cam_mode <= 1 else 0
	var start_pos := Vector3(0.0, -17.5, 0.0)
	if mode == "right_flank":
		start_pos = Vector3(9.5, -17.5, 0.0)
	elif mode == "left_flank":
		start_pos = Vector3(-9.5, -17.5, 0.0)
	reset_arena_run(start_pos)
	paused = false
	if _btn_pause != null:
		_btn_pause.text = "Пауза"
	sim_time_scale = 1.0
	arena_cam_mode = 3
	arena_cam_follow = true
	_arena_chip_demo = {
		"active": true,
		"mode": mode,
		"t": 0.0,
		"slowed": false,
		"kicked": false,
		"prev_cam": prev_cam,
	}
	var label_m := "Прямой (центр)"
	if mode == "right_flank":
		label_m = "Боковой (правый фланг -> правая нога)"
	elif mode == "left_flank":
		label_m = "Боковой (левый фланг -> левая нога)"
	shot_outcome_text = "ЧИП-ТЕСТ: %s — разбег..." % label_m
	_update_arena_camera(0.016, true, 1.0)


func _step_arena_chip_demo(dt: float) -> void:
	if not bool(_arena_chip_demo.get("active", false)) or _arena_runtime == null:
		return
	var t := float(_arena_chip_demo.get("t", 0.0)) + dt
	_arena_chip_demo["t"] = t
	var mode := String(_arena_chip_demo.get("mode", "straight"))

	# Stage 0 (0.00..0.38s): straight walk-dribble forward (+X match) so striker enters natural stride
	# Stage 1 (0.38..0.56s): charge Q+D with exact target direction (straight or inward from flank)
	# Stage 2 (>0.56s): release D (keep Q + aim) -> auto-drop to 0.25x slow-mo right as chip clip starts!
	var run_dir := Vector2(1.0, 0.0)
	var aim_dir := Vector2(1.0, 0.0)
	if mode == "right_flank":
		# Right flank (match.y = -9.5): aim inward-left (+Y match) toward goal!
		aim_dir = Vector2(0.76, 0.65).normalized()
	elif mode == "left_flank":
		# Left flank (match.y = +9.5): aim inward-right (-Y match) toward goal!
		aim_dir = Vector2(0.76, -0.65).normalized()

	var cmd_dir := run_dir if t < 0.36 else aim_dir
	var hold_chip := (t >= 0.36 and t < 1.35)
	var hold_shot := (t >= 0.38 and t < 0.54)

	if _arena_runtime.has_method("set_keyboard_direction_override"):
		_arena_runtime.set_keyboard_direction_override(true, cmd_dir)
	else:
		_arena_runtime.set_move(cmd_dir.x, cmd_dir.y)
	# Only drive fn 12 (Chip/Q) and fn 7 (Shot/D) — never loop 4..15 because defense functions share KEY_D/KEY_Q!
	_arena_runtime.set_button(12, hold_chip)
	_arena_runtime.set_button(7, hold_shot)

	if not bool(_arena_chip_demo.get("slowed", false)):
		if t >= 0.54 or _arena_cpp_anim.find("chip_") >= 0 or _arena_cpp_func == 8:
			_arena_chip_demo["slowed"] = true
			sim_time_scale = 0.25
			shot_outcome_text = "ЧИП-ТЕСТ (0.25x): %s | Space=пауза, +10мс=кадр, R=выход" % _arena_cpp_anim
	elif _arena_cpp_anim.find("chip_") >= 0 and not bool(_arena_chip_demo.get("kicked", false)):
		if _arena_shot_active:
			_arena_chip_demo["kicked"] = true
		shot_outcome_text = "ЧИП-ТЕСТ (0.25x): %s | Space=пауза, +10мс=кадр, R=выход" % _arena_cpp_anim


func _cycle_arena_pen_gk_mode() -> void:
	if arena_pen_gk_mode == -1:
		arena_pen_gk_mode = -3
	elif arena_pen_gk_mode == -3:
		arena_pen_gk_mode = -2
	else:
		arena_pen_gk_mode = -1
	if _btn_arena_pen_mode != null:
		_btn_arena_pen_mode.text = "ГК на P: " + String(ZONE_LABELS.get(arena_pen_gk_mode, "?"))


func toggle_arena_player_foot() -> void:
	set_arena_player_left_footed(not arena_player_left_footed)


func set_arena_player_left_footed(left_footed: bool) -> void:
	arena_player_left_footed = left_footed
	if _btn_arena_foot != null:
		_btn_arena_foot.text = "Нога: Левая (L)" if arena_player_left_footed else "Нога: Правая (L)"
	if _arena_runtime != null and is_instance_valid(_arena_runtime) and _arena_runtime.has_method("debug_set_player_left_footed"):
		_arena_runtime.debug_set_player_left_footed(arena_player_left_footed)
		# Re-spot active set piece immediately so the taker switches approach sides around the ball!
		if mode_tab == 3 and _arena_set_piece_kind == 6 and not _arena_shot_active:
			start_arena_penalty()
		elif mode_tab == 3 and _arena_set_piece_kind == 3 and not _arena_shot_active:
			start_arena_free_kick(-1, _arena_fk_last_match_pos)
		elif mode_tab == 3 and _arena_set_piece_kind == 4 and not _arena_shot_active:
			var replay_c := (_arena_corner_spot_idx - 1 + ARENA_CORNER_SPOTS.size()) % ARENA_CORNER_SPOTS.size()
			start_arena_corner(replay_c)


func start_arena_penalty() -> void:
	if arena_defender_mode:
		set_arena_defender_mode(false)
	if mode_tab != 3:
		_select_mode_tab(3)
	if not _ensure_arena_runtime():
		return
	if bool(_arena_chip_demo.get("active", false)):
		_arena_chip_demo.clear()
		sim_time_scale = 1.0
		if arena_cam_mode == 3:
			arena_cam_mode = 0
	_release_arena_inputs()
	if _arena_runtime.has_method("debug_set_player_left_footed"):
		_arena_runtime.debug_set_player_left_footed(arena_player_left_footed)
	_arena_set_piece_kind = 6
	_arena_sp_cam_hold = 1.6
	if _dyn_net_using_box_sim and _arena_runtime.has_method("reset_lab_net"):
		_arena_runtime.reset_lab_net()
	if not _replay_ring.is_empty():
		_replay_saved = _replay_ring.duplicate()
		_replay_ring.clear()
	_arena_runtime.debug_start_arena_set_piece(6, Vector3(44.0, 0.0, 0.0))
	# Advance 5 fixed ticks (50ms) so Referee prepare (10ms) + whistle (20ms) & SetPiecePresentation are live!
	_arena_runtime.step_fixed(5)
	var foot_lbl := "ЛЕВША" if arena_player_left_footed else "ПРАВША"
	_sync_arena_after_set_piece_start("ПЕНАЛЬТИ [%s] (P, L — нога): ←↑↓→ прицел | D удар / Q+D Паненка | R = Арена" % foot_lbl, true)


func start_arena_free_kick(spot_idx: int = -1, custom_match_pos: Variant = null) -> void:
	if arena_defender_mode:
		set_arena_defender_mode(false)
	if mode_tab != 3:
		_select_mode_tab(3)
	if not _ensure_arena_runtime():
		return
	if bool(_arena_chip_demo.get("active", false)):
		_arena_chip_demo.clear()
		sim_time_scale = 1.0
		if arena_cam_mode == 3:
			arena_cam_mode = 0
	_release_arena_inputs()
	if _arena_runtime.has_method("debug_set_player_left_footed"):
		_arena_runtime.debug_set_player_left_footed(arena_player_left_footed)
	var m_pos: Vector3
	if custom_match_pos is Vector3:
		m_pos = custom_match_pos as Vector3
	elif spot_idx >= 0:
		_arena_fk_spot_idx = spot_idx % ARENA_FK_SPOTS.size()
		m_pos = ARENA_FK_SPOTS[_arena_fk_spot_idx]["match_pos"]
		_arena_fk_spot_idx = (_arena_fk_spot_idx + 1) % ARENA_FK_SPOTS.size()
	elif _arena_set_piece_kind == 3 and (ball_pos.y >= GOAL_LINE_Y - 0.5 or ball_held):
		m_pos = _arena_fk_last_match_pos
	else:
		m_pos = _lab_pos_to_match(ball_pos)
	m_pos = Vector3(
		clampf(m_pos.x, -48.0, MATCH_GOAL_X - 1.5),
		clampf(m_pos.y, -32.0, 32.0),
		0.0
	)
	_arena_fk_last_match_pos = m_pos
	_arena_set_piece_kind = 3
	_arena_sp_cam_hold = 1.8
	_arena_runtime.debug_start_arena_set_piece(3, m_pos)
	_arena_runtime.step_fixed(5)
	var foot_lbl := "ЛЕВША" if arena_player_left_footed else "ПРАВША"
	var dist_g := Vector2(MATCH_GOAL_X - m_pos.x, m_pos.y).length()
	var wall_cnt := (_arena_runtime.get_dribble_debug_info().get("wall_player_ids", PackedInt32Array()) as PackedInt32Array).size()
	_sync_arena_after_set_piece_start(
		"ШТРАФНОЙ [%s] (%.1fм, стенка: %d, L — нога): ←→ прицел | D удар + ←→ после удара закрутка | ↓+D низом под стенкой | R = Арена" % [foot_lbl, dist_g, wall_cnt],
		false
	)


func start_arena_corner(spot_idx: int = -1) -> void:
	if arena_defender_mode:
		set_arena_defender_mode(false)
	if mode_tab != 3:
		_select_mode_tab(3)
	if not _ensure_arena_runtime():
		return
	if bool(_arena_chip_demo.get("active", false)):
		_arena_chip_demo.clear()
		sim_time_scale = 1.0
		if arena_cam_mode == 3:
			arena_cam_mode = 0
	_release_arena_inputs()
	if _arena_runtime.has_method("debug_set_player_left_footed"):
		_arena_runtime.debug_set_player_left_footed(arena_player_left_footed)
	if spot_idx >= 0:
		_arena_corner_spot_idx = spot_idx % ARENA_CORNER_SPOTS.size()
	var spot_rec: Dictionary = ARENA_CORNER_SPOTS[_arena_corner_spot_idx]
	_arena_corner_spot_idx = (_arena_corner_spot_idx + 1) % ARENA_CORNER_SPOTS.size()
	_arena_set_piece_kind = 4
	_arena_sp_cam_hold = 2.0
	_arena_runtime.debug_start_arena_set_piece(4, spot_rec["match_pos"])
	_arena_runtime.step_fixed(5)
	var foot_lbl := "ЛЕВША" if arena_player_left_footed else "ПРАВША"
	_sync_arena_after_set_piece_start(
		"УГЛОВОЙ [%s] (%s, K — угол, L — нога): ←→ прицел | A навес / S пас / D удар + ←→ подкрутка" % [foot_lbl, String(spot_rec["name"])],
		false
	)


func _sync_arena_after_set_piece_start(banner_txt: String, is_pen: bool) -> void:
	if _arena_runtime.has_method("set_solo_arena_hold_player"):
		_arena_runtime.set_solo_arena_hold_player(false)
	var snap: Dictionary = _arena_runtime.get_snapshot()
	var info: Dictionary = _arena_runtime.get_dribble_debug_info()
	_arena_last_snap = snap
	_prev_arena_snap = snap
	_arena_cpp_pose = _arena_runtime.get_player_pose(_arena_human_id)
	_prev_arena_cpp_pose = _arena_cpp_pose
	_sync_arena_wall_poses(info, true)
	_arena_last_body_collision_ms = int(info.get("last_body_collision_ms", 0))
	var lt: Dictionary = info.get("last_touch", {})
	_arena_last_touch_tick = int(lt.get("tick", -1))

	arena_att_pos = _match_pos_to_lab(info.get("player_pos", Vector3.ZERO))
	arena_att_pos.z = 0.0
	_prev_arena_att_pos = arena_att_pos
	arena_att_vel = Vector3.ZERO
	arena_has_ball = false
	_arena_shot_active = false
	_arena_contact_cooldown = 0.0
	_arena_rush_grace_timer = 0.0
	_arena_charge_ratio = 0.0
	_arena_shooter_telegraphed = false
	_arena_last_shot_speed = 0.0
	arena_reset_timer = 0.0
	ball_in_flight = false
	ball_held = false
	shot_resolved = false
	_keeper_touched_shot = false
	_last_contact = {}
	_ball_preview_pts.clear()

	ball_pos = _match_pos_to_lab(info.get("ball_pos_sim", Vector3(44.0, 0.0, BALL_RADIUS)))
	_prev_ball_pos = ball_pos
	_prev_ball_rot = _ball_roll_rot
	ball_vel = Vector3.ZERO
	ball_spin_z = 0.0
	ball_topspin = 0.0

	if is_pen:
		motor.reset_at(Vector3(0.0, GOAL_LINE_Y - 0.14, 0.0), 0.0)
	elif _arena_set_piece_kind == 3 and _arena_wall_ids.size() >= 2:
		var st_fk := _Brain.compute_free_kick_stance_target(ball_pos, _arena_wall_center_lab, _arena_wall_ids.size())
		motor.reset_at(st_fk["pos"], float(st_fk["yaw"]))
	else:
		var st := _Brain.compute_stance_target(ball_pos, false)
		motor.reset_at(st["pos"], float(st["yaw"]))
	_prev_keeper_pose = {}
	_arena_cam_look_ready = false
	shot_outcome_text = banner_txt
	_update_arena_camera(0.016, true, 1.0)


func _step_arena_cpp_tick(dt: float) -> void:
	if not _ensure_arena_runtime():
		return
	_arena_contact_cooldown = maxf(0.0, _arena_contact_cooldown - dt)
	_arena_rush_grace_timer = maxf(0.0, _arena_rush_grace_timer - dt)

	var in_chip_demo := bool(_arena_chip_demo.get("active", false))

	# Auto-reset ONLY on a scored GOAL or wide MISS (or Penalty/FreeKick save!) — NEVER on open-play saves!
	# In Defender mode, auto-reset after retaining the ball, ball going out, goal, or keeper catch.
	if arena_defender_mode:
		if arena_auto_reset and shot_resolved:
			arena_reset_timer += dt
			if arena_reset_timer >= _def_reset_delay:
				reset_defender_duel(_def_spawn_preset)
				return
	elif arena_auto_reset and shot_resolved and (not ball_held or _held_goal_scored or _arena_set_piece_kind != 0) and not in_chip_demo:
		arena_reset_timer += dt
		if arena_reset_timer >= 2.2:
			if _arena_set_piece_kind == 6:
				start_arena_penalty()
			elif _arena_set_piece_kind == 3:
				# Replay same free-kick spot on auto-reset
				start_arena_free_kick(-1, _arena_fk_last_match_pos)
			elif _arena_set_piece_kind == 4:
				var replay_c := (_arena_corner_spot_idx - 1 + ARENA_CORNER_SPOTS.size()) % ARENA_CORNER_SPOTS.size()
				start_arena_corner(replay_c)
			else:
				reset_arena_run(Vector3(0.0, -21.5, 0.0))
			return

	var prev_ball := ball_pos
	_prev_arena_snap = _arena_last_snap
	_prev_arena_cpp_pose = _arena_cpp_pose
	_prev_arena_opp_pose = _arena_opp_pose
	_prev_arena_att_pos = arena_att_pos
	_prev_arena_def_pos = arena_def_pos
	if in_chip_demo:
		_step_arena_chip_demo(dt)
	else:
		# Recompute exact 360-deg camera-relative Keyboard + Gamepad input EVERY tick as camera orbits!
		_sync_arena_all_inputs()
	# Step REAL C++ GameplayFootball engine by exactly 1 fixed tick (10 ms)!
	if _dyn_net_using_box_sim and _arena_runtime.has_method("set_lab_net_capsules"):
		_arena_runtime.set_lab_net_capsules(_collect_lab_net_capsules())
	_arena_runtime.step_fixed(1)

	var snap: Dictionary = _arena_runtime.get_snapshot()
	var info: Dictionary = _arena_runtime.get_dribble_debug_info()
	_arena_last_snap = snap
	_arena_cpp_pose = _arena_runtime.get_player_pose(_arena_human_id)
	if arena_defender_mode and _arena_striker_id >= 0:
		_arena_opp_pose = _arena_runtime.get_player_pose(_arena_striker_id)
	_sync_arena_wall_poses(info, false)
	_arena_charge_ratio = maxf(float(snap.get("charge_ratio", 0.0)), float(snap.get("set_piece_charge", 0.0)))
	_arena_sp_curl = float(info.get("set_piece_curl", 0.0))
	_arena_sp_low_shot = bool(info.get("set_piece_low_shot", false))
	_arena_sp_committed = bool(info.get("set_piece_committed", false))
	var sp_pres_now := int(snap.get("presentation_type", 0))
	if _arena_set_piece_kind != 0 and sp_pres_now == 0 and _arena_sp_cam_hold > 0.0:
		_arena_sp_cam_hold = maxf(0.0, _arena_sp_cam_hold - dt)
	_arena_cpp_anim = String(info.get("anim", ""))
	_arena_cpp_func = int(info.get("function", 0))
	_arena_opp_anim = String(info.get("opp_anim", ""))
	_arena_opp_func = int(info.get("opp_function", 0))
	var winding_up_now := (_arena_opp_func == 8) if arena_defender_mode else ((_arena_charge_ratio > 0.04) or (_arena_cpp_func == 8))
	if winding_up_now:
		_arena_shooter_telegraphed = true
	elif not _arena_shot_active and _arena_charge_ratio <= 0.01 and (not arena_defender_mode and _arena_cpp_func != 8 or arena_defender_mode and _arena_opp_func != 8):
		_arena_shooter_telegraphed = false

	if arena_defender_mode:
		arena_def_pos = _match_pos_to_lab(info.get("player_pos", Vector3.ZERO))
		arena_def_pos.z = 0.0
		arena_def_vel = _match_vec_to_lab(info.get("player_vel", Vector3.ZERO))
		arena_att_pos = _match_pos_to_lab(info.get("opp_pos", Vector3.ZERO))
		arena_att_pos.z = 0.0
		arena_att_vel = _match_vec_to_lab(info.get("opp_vel", Vector3.ZERO))
	else:
		arena_att_pos = _match_pos_to_lab(info.get("player_pos", Vector3.ZERO))
		arena_att_pos.z = 0.0
		arena_att_vel = _match_vec_to_lab(info.get("player_vel", Vector3.ZERO))

	# Safety invariant: never let ball_held desync from motor FSM into idle stance forever.
	if ball_held and not motor.is_action_active() and motor.state != _Motor.State.HOLDING_BALL:
		motor.enter_holding_ball()

	# After catching cleanly in open play, once keeper stands up in HOLDING_BALL for ~0.55s, throw/roll the ball right back!
	# (In Defender mode, on set pieces waiting for reset, or if keeper carried ball into own goal, do not distribute.)
	if not arena_defender_mode and _arena_set_piece_kind == 0 and not _held_goal_scored and ball_held and motor.state == _Motor.State.HOLDING_BALL and motor.state_time >= 0.55:
		var throw_tgt := arena_att_pos
		if Vector2(throw_tgt.x - motor.pos.x, throw_tgt.y - motor.pos.y).length() < 6.0 or throw_tgt.y > motor.pos.y - 2.5:
			throw_tgt = Vector3(clampf(arena_att_pos.x, -8.0, 8.0), minf(motor.pos.y - 11.5, -13.5), 0.0)
		var dist_t := Vector2(throw_tgt.x - motor.pos.x, throw_tgt.y - motor.pos.y).length()
		motor.start_distribute(throw_tgt, dist_t > 16.5)
		shot_outcome_text = "Вратарь бросает мяч игроку — игра продолжается!"

	if not ball_held:
		_held_goal_scored = false
	if ball_held:
		if not _last_ik_out.is_empty():
			var fk_h: Dictionary = _last_ik_out["fk"]
			if motor.is_distribute_windup():
				# Pin ball to right throwing hand during windup!
				ball_pos = (fk_h["right_palm"] as Transform3D).origin
			else:
				var lp: Vector3 = (fk_h["left_palm"] as Transform3D).origin
				var rp: Vector3 = (fk_h["right_palm"] as Transform3D).origin
				ball_pos = (lp + rp) * 0.5
			ball_pos.z = maxf(BALL_RADIUS, ball_pos.z)
		ball_vel = Vector3.ZERO
		ball_spin_z = 0.0
		# Realistic Law 10 check: whole ball (center >= GOAL_LINE_Y + BALL_RADIUS) carried across the goal line!
		if not _held_goal_scored and ball_pos.y >= GOAL_LINE_Y + BALL_RADIUS and absf(ball_pos.x) <= GOAL_HALF_W and ball_pos.z <= GOAL_HEIGHT:
			_held_goal_scored = true
			shot_resolved = true
			_arena_shot_active = false
			arena_reset_timer = 0.0
			if arena_defender_mode:
				_def_round_outcome = "GOAL"
				_def_reset_delay = 1.8
			_record_outcome("ГОЛ (вратарь занёс мяч в ворота!)")
		# Park C++ ball safely above the keeper while held so C++ trap/interfere never kicks it out of his gloves!
		_arena_runtime.debug_set_ball(_lab_pos_to_match(Vector3(ball_pos.x, ball_pos.y, 4.2)), Vector3.ZERO)
	else:
		ball_pos = _match_pos_to_lab(info.get("ball_pos_sim", Vector3.ZERO))
		ball_vel = _match_vec_to_lab(info.get("ball_vel", Vector3.ZERO))
		ball_spin_z = float(info.get("ball_spin_z", 0.0))
		ball_topspin = float(info.get("ball_topspin", 0.0))
		var b_rot_m: Quaternion = snap.get("ball_rot", Quaternion.IDENTITY)
		_ball_roll_rot = (MATCH_TO_LAB_ROT * b_rot_m).normalized()

	# Detect real C++ ball strike (Shot / Chip / Curl / HighPass / LongPass / Header / fast touch toward goal!)
	var lt: Dictionary = info.get("last_touch", {})
	var lt_tick := int(lt.get("tick", -1))
	if not ball_held and lt_tick != _arena_last_touch_tick and lt_tick > 0:
		_arena_last_touch_tick = lt_tick
		var lt_pid := int(lt.get("player_id", -1))
		if arena_defender_mode and lt_pid >= 0:
			_def_last_touch_player_id = lt_pid
		var lt_func := int(lt.get("function", 0))
		var bspd := ball_vel.length()
		var is_kick_func := lt_func in [4, 5, 6, 7, 8] # ShortPass, LongPass, HighPass, Header, Shot
		var corner_cross := (_arena_set_piece_kind == 4 and is_kick_func and bspd > 4.5)
		if (is_kick_func and ball_vel.y > 1.8 and bspd > 4.5) or (ball_vel.y > 9.0 and bspd > 10.0) or corner_cross:
			_arena_shot_active = true
			if _arena_set_piece_kind == 6 and _arena_runtime.has_method("set_solo_arena_hold_player"):
				# After striking a penalty, hold the taker watching the goal (no chasing a slow Panenka!)
				_arena_runtime.set_solo_arena_hold_player(true)
			arena_has_ball = false
			ball_in_flight = true
			if not arena_defender_mode:
				shot_resolved = false
			_keeper_touched_shot = false
			_stand_watch_recheck_t = 0.0
			if not shot_resolved:
				arena_reset_timer = 0.0
			shot_counter += 1
			_arena_last_shot_speed = bspd
			var traj := _Brain.predict_ball(ball_pos, ball_vel, 2.4, ball_spin_z, ball_topspin)
			_ball_preview_pts.clear()
			for i in range(0, traj.size(), 2):
				_ball_preview_pts.append(traj[i]["pos"])
			var kick_lbl := "Удар" if lt_func == 8 else ("Навес/Чип" if lt_func == 6 else "Удар")
			if not shot_resolved:
				shot_outcome_text = "%s ИИ! v=%.1f м/с" % [kick_lbl, bspd] if arena_defender_mode else ("%s C++! v=%.1f м/с | подкрутка %+.0f рад/с" % [kick_lbl, bspd, ball_spin_z])
			if motor.can_commit_now():
				_deferred_plan_pending = false
				_plan_for_live_ball()
			else:
				_deferred_plan_pending = true
				motor.urgent_recover = true
		else:
			# Dribble / control touch: player has live control again (including on rebounds & keeper throws!)
			arena_has_ball = true
			_arena_shot_active = false
			ball_in_flight = false
			if not arena_defender_mode:
				shot_resolved = false

	# Detect C++ free-kick wall block / deflection!
	var body_col_ms := int(info.get("last_body_collision_ms", 0))
	if body_col_ms != _arena_last_body_collision_ms:
		_arena_last_body_collision_ms = body_col_ms
		if _arena_set_piece_kind == 3 and _arena_shot_active and not shot_resolved and not ball_held:
			if ball_vel.y > 1.8 and ball_pos.y < GOAL_LINE_Y - 0.3:
				var defl_traj := _Brain.predict_ball(ball_pos, ball_vel, 2.4, ball_spin_z)
				_ball_preview_pts.clear()
				for i in range(0, defl_traj.size(), 2):
					_ball_preview_pts.append(defl_traj[i]["pos"])
				shot_outcome_text = "Рикошет от стенки! v=%.1f м/с" % ball_vel.length()
				if motor.can_commit_now():
					_deferred_plan_pending = false
					_plan_for_live_ball(false)
				else:
					_deferred_plan_pending = true
					motor.urgent_recover = true
			else:
				_arena_shot_active = false
				ball_in_flight = false
				shot_resolved = true
				arena_reset_timer = 0.0
				_ball_preview_pts.clear()
				_record_outcome("БЛОК СТЕНКОЙ!")

	# Check whether player currently controls/dribbles the ball (close & not a live shot)
	var d_att_ball := Vector2(arena_att_pos.x - ball_pos.x, arena_att_pos.y - ball_pos.y).length()
	# Safety catch: if a slow curled ball is rolling/flying toward goal away from the striker without active shot flag, track it!
	if not _arena_shot_active and not ball_held and not shot_resolved and _arena_contact_cooldown <= 0.0 and d_att_ball > 2.2 and ball_vel.y > 3.2 and ball_pos.y < GOAL_LINE_Y - 0.6:
		_arena_shot_active = true
		ball_in_flight = true
		_stand_watch_recheck_t = 0.0
		if motor.can_commit_now():
			_plan_for_live_ball(true)
	var in_sp_mode := (_arena_set_piece_kind != 0)
	var att_beat_defender := (not arena_defender_mode) or (arena_def_pos.y < arena_att_pos.y - 1.0)
	var is_dribbling := (not in_sp_mode) and (not _arena_shot_active) and (not ball_held) and (d_att_ball < 3.6) and (_arena_rush_grace_timer <= 0.0) and att_beat_defender
	arena_has_ball = is_dribbling

	# 2. Step Keeper v2 Motor: Goal-line stance on Penalty, bisector stance on Free Kick, 1v1 Rush-Out in open play!
	var stance_t: Dictionary
	if _arena_set_piece_kind == 6:
		stance_t = _Brain.compute_stance_target(ball_pos, true)
	elif _arena_set_piece_kind == 3 and _arena_wall_ids.size() >= 2:
		stance_t = _Brain.compute_free_kick_stance_target(ball_pos, _arena_wall_center_lab, _arena_wall_ids.size())
	elif _arena_set_piece_kind in [3, 4]:
		stance_t = _Brain.compute_stance_target(ball_pos, false)
	elif is_dribbling:
		var force_rush := _is_arena_force_rush_pressed()
		stance_t = _Brain.compute_1v1_stance_target(
			motor.pos, ball_pos, arena_att_vel, arena_auto_rush, force_rush, gk_skill, arena_rush_dist, winding_up_now
		)
		var d_kb := Vector2(motor.pos.x - ball_pos.x, motor.pos.y - ball_pos.y).length()
		if d_kb <= 2.15 and motor.can_commit_now() and not shot_resolved and _arena_contact_cooldown <= 0.0:
			var sm_plan := _Brain.plan_1v1_smother(motor.pos, motor.yaw, ball_pos, arena_att_vel, gk_skill)
			if bool(sm_plan.get("valid", false)):
				motor.commit_plan(sm_plan)
				shot_outcome_text = "Вратарь пошёл в ноги (1 на 1)!"
		elif int(motor.plan.get("archetype", 0)) == _Brain.Archetype.RUSH_SMOTHER:
			motor.plan["intercept_pos"] = ball_pos
	else:
		stance_t = _Brain.compute_stance_target(ball_pos, false)

	var raw_pose := motor.step(dt, stance_t, ball_pos, ball_vel, ball_spin_z)

	# Release the ball straight to our footballer at the exact throw/roll frame!
	if ball_held and motor.distribute_just_released:
		ball_held = false
		_arena_shot_active = false
		shot_resolved = false
		_keeper_touched_shot = false
		_arena_contact_cooldown = 0.65
		_arena_rush_grace_timer = 1.65
		_ball_preview_pts.clear()
		var to_att := Vector3(arena_att_pos.x - ball_pos.x, arena_att_pos.y - ball_pos.y, 0.0)
		var d_throw := to_att.length()
		var dir_t := (to_att / d_throw) if d_throw > 0.2 else Vector3(sin(motor.yaw), -cos(motor.yaw), 0.0)
		# Never throw backward toward own goal if striker ran behind the keeper during windup!
		if dir_t.y > -cos(_Motor.DISTRIBUTE_MAX_YAW):
			dir_t = Vector3(sin(motor.yaw), -cos(motor.yaw), 0.0).normalized()
			d_throw = maxf(d_throw, 12.0)
		var is_overhand := (motor.active_clip_id == "throw_overhand")
		var release_pos := ball_pos + dir_t * 0.30
		release_pos.z = clampf(release_pos.z, BALL_RADIUS, 1.95) if is_overhand else BALL_RADIUS + 0.05
		var throw_vel: Vector3
		if is_overhand:
			var spd_h := clampf(d_throw * 0.72 + 4.5, 10.5, 16.5)
			var t_flt := clampf(d_throw / maxf(8.0, spd_h), 0.55, 1.45)
			var vz := clampf((0.5 * _Brain.GRAVITY * t_flt * t_flt - release_pos.z + 0.25) / t_flt, 2.2, 6.2)
			throw_vel = Vector3(dir_t.x * spd_h, dir_t.y * spd_h, vz)
		else:
			var spd_r := clampf(sqrt(2.0 * _Brain.BALL_GROUND_FRICTION * maxf(4.0, d_throw + 1.5)) * 1.15, 7.5, 14.0)
			throw_vel = Vector3(dir_t.x * spd_r, dir_t.y * spd_r, 0.15)
		ball_pos = release_pos
		ball_vel = throw_vel
		_arena_runtime.debug_set_ball(_lab_pos_to_match(release_pos), _lab_vec_to_match(throw_vel))
		shot_outcome_text = "Мяч введён в игру — принимай и атакуй!"

	if _deferred_plan_pending:
		if not _arena_shot_active or shot_resolved:
			_deferred_plan_pending = false
			motor.urgent_recover = false
		elif motor.can_commit_now():
			_deferred_plan_pending = false
			motor.urgent_recover = false
			_plan_for_live_ball()
	elif _arena_shot_active and not shot_resolved and not ball_held:
		_maybe_recheck_curving_stand_watch(dt)

	# 3. Solve Full-Body IK
	_last_ik_out = ik.solve(raw_pose, motor, ball_pos, ball_vel, ball_held and not motor.is_distribute_windup())

	# 4. Exact Post-IK Swept Capsule Contact -> writes save / smother / hold straight back into REAL C++ Ball!
	if not ball_held and _arena_contact_cooldown <= 0.0 and motor.state != _Motor.State.DISTRIBUTE:
		var d_kb_now := Vector2(motor.pos.x - ball_pos.x, motor.pos.y - ball_pos.y).length()
		var check_now := _arena_shot_active or (motor.state in [_Motor.State.PUSH_OFF, _Motor.State.AIRBORNE, _Motor.State.LANDING_SKID]) or d_kb_now < 1.25
		if check_now:
			var v_in := ball_vel if _arena_shot_active else arena_att_vel
			var contact := _Contact.check_and_resolve(prev_ball, ball_pos, v_in, _last_ik_out["fk"], _last_ik_out, gk_skill)
			if bool(contact.get("hit", false)):
				_last_contact = contact
				_keeper_touched_shot = true
				_arena_contact_cooldown = 0.28
				if not _arena_shot_active:
					shot_counter += 1
				if bool(contact.get("caught", false)):
					# Caught cleanly: on Penalty/FreeKick or Defender duel resolve immediately; in open play keeper throws ball back!
					ball_held = true
					ball_in_flight = false
					_arena_shot_active = false
					shot_resolved = (_arena_set_piece_kind != 0) or arena_defender_mode
					arena_reset_timer = 0.0
					if arena_defender_mode:
						_def_round_outcome = "KEEPER_SAVE"
						_def_reset_delay = 1.6
					motor.enter_holding_ball()
					_arena_runtime.debug_set_ball(_lab_pos_to_match(ball_pos), Vector3.ZERO)
					var lbl_c := ("СЕЙВ ВРАТАРЯ! Атака отбита — сброс..." if arena_defender_mode else (("СЕЙВ: ПОЙМАЛ (%s)!" % String(contact["part_name"])) if _arena_set_piece_kind != 0 else ("СЕЙВ 1v1: ЗАБРАЛ (сейчас кинет мяч!)" if is_dribbling else ("СЕЙВ: %s (сейчас кинет мяч!)" % String(contact["part_name"])))))
					_record_outcome(lbl_c)
				else:
					# Parried / blocked / smothered: on Penalty/FreeKick resolve; in open play keep live rebound!
					var new_v: Vector3 = contact["new_vel"]
					var sep_p := ball_pos + new_v.normalized() * 0.22
					sep_p.z = maxf(BALL_RADIUS, sep_p.z)
					ball_pos = sep_p
					ball_vel = new_v
					_arena_runtime.debug_set_ball(_lab_pos_to_match(sep_p), _lab_vec_to_match(new_v))
					if bool(contact.get("powered_through", false)) and new_v.y > 2.0:
						shot_outcome_text = "КАСАНИЕ (%s)..." % String(contact["part_name"])
					else:
						_arena_shot_active = false
						shot_resolved = (_arena_set_piece_kind != 0)
						arena_reset_timer = 0.0
						_arena_rush_grace_timer = 0.55
						var lbl_d := ("СЕЙВ: %s!" % String(contact["part_name"])) if _arena_set_piece_kind != 0 else ("СЕЙВ 1v1: ВЫБИЛ — игра продолжается!" if is_dribbling else ("СЕЙВ: %s — добивай!" % String(contact["part_name"])))
						_record_outcome(lbl_d)

	# 5. Goal / Miss detection on the REAL C++ ball crossing Y = GOAL_LINE_Y (Match X = +55.0)!
	if not ball_held and not shot_resolved and prev_ball.y < GOAL_LINE_Y and ball_pos.y >= GOAL_LINE_Y:
		if absf(ball_pos.x) <= GOAL_HALF_W and ball_pos.z <= GOAL_HEIGHT:
			shot_resolved = true
			_arena_shot_active = false
			arena_reset_timer = 0.0
			if arena_defender_mode:
				_def_round_outcome = "GOAL"
				_def_reset_delay = 1.8
			var goal_lbl_a := "ГОЛ! Атакующий забил" if arena_defender_mode else "ГОЛ!"
			if _keeper_touched_shot:
				goal_lbl_a = "ГОЛ (от рук вратаря!)" if bool(_last_contact.get("lob_deflect_in", false)) else "ГОЛ (пробил перчатку!)"
			_record_outcome(goal_lbl_a)
		elif _arena_shot_active or arena_defender_mode:
			shot_resolved = true
			_arena_shot_active = false
			arena_reset_timer = 0.0
			if arena_defender_mode:
				_def_round_outcome = "BALL_OUT"
				_def_reset_delay = 1.4
				_record_outcome("МЯЧ УШЁЛ ЗА ЛИЦЕВУЮ — сброс...")
			else:
				_record_outcome("СЕЙВ: перевёл на угловой!" if _keeper_touched_shot else "МИМО СТВОРА")

	# 6. Defender Duel end conditions: ball out of pitch bounds OR defender retained ball for N seconds!
	if arena_defender_mode and not ball_held and not shot_resolved:
		if absf(ball_pos.x) > 36.0 or ball_pos.y >= GOAL_LINE_Y + 0.15 or ball_pos.y < GOAL_LINE_Y - 52.0:
			shot_resolved = true
			_arena_shot_active = false
			arena_reset_timer = 0.0
			_def_round_outcome = "BALL_OUT"
			_def_reset_delay = 1.4
			var out_lbl := "МЯЧ ВЫБИТ ЗА ЦЕНТР — сброс..." if ball_pos.y < GOAL_LINE_Y - 52.0 else "МЯЧ УШЁЛ ЗА ПОЛЕ — сброс..."
			_record_outcome(out_lbl)
		else:
			var human_has_pos := bool(info.get("has_possession", false))
			var human_best := bool(info.get("has_best_possession", false))
			var opp_has_pos := bool(info.get("opp_has_possession", false))
			var opp_best := bool(info.get("opp_has_best_possession", false))
			var d_def_ball := Vector2(arena_def_pos.x - ball_pos.x, arena_def_pos.y - ball_pos.y).length()
			var def_owns_ball := (_def_last_touch_player_id == _arena_defender_id) and (not opp_best) and (not _arena_shot_active) and (
				human_has_pos or human_best or (d_def_ball < 3.2 and d_def_ball < d_att_ball + 0.35)
			)
			if def_owns_ball:
				_def_hold_timer += dt
				shot_outcome_text = "МЯЧ ОТОБРАН! Удерживай: %.1f / %.1f с" % [minf(_def_hold_timer, defender_hold_target), defender_hold_target]
				if _def_hold_timer >= defender_hold_target:
					shot_resolved = true
					_arena_shot_active = false
					arena_reset_timer = 0.0
					_def_round_outcome = "HOLD_WIN"
					_def_reset_delay = 1.3
					_record_outcome("ОТБОР! Мяч удержан (%.1f с) — сброс..." % defender_hold_target)
			elif opp_has_pos or (_def_last_touch_player_id == _arena_striker_id and d_att_ball < 2.2):
				if _def_hold_timer > 0.0:
					_def_hold_timer = 0.0
					shot_outcome_text = "Атакующий вернул мяч! Отбери снова"

	_record_replay_frame()


func _update_arena_camera(delta: float, snap: bool = false, alpha: float = 1.0) -> void:
	if _camera == null:
		return
	if arena_cam_mode == 3:
		# Close boot-level inspection camera for Chip Animation Demo!
		_camera.fov = 38.0
		var render_att_c := arena_att_pos
		if not snap and _prev_arena_att_pos.distance_squared_to(arena_att_pos) < 2.25:
			render_att_c = _prev_arena_att_pos.lerp(arena_att_pos, alpha)
		var demo_mode := String(_arena_chip_demo.get("mode", "straight"))
		var cam_off := Vector3(3.15, 0.35, 0.72) # right side profile at boot height for straight chip
		var look_off := Vector3(0.0, 0.45, 0.36)
		if demo_mode == "right_flank":
			cam_off = Vector3(-2.35, 2.35, 0.92) # front-left 3/4 view showing right foot digging under ball!
			look_off = Vector3(-0.20, 0.40, 0.36)
		elif demo_mode == "left_flank":
			cam_off = Vector3(2.35, 2.35, 0.92)  # front-right 3/4 view showing left foot digging under ball!
			look_off = Vector3(0.20, 0.40, 0.36)
		var w_pos_c := RAW_TO_WORLD * (render_att_c + cam_off)
		var w_look_c := RAW_TO_WORLD * (render_att_c + look_off)
		if snap or not _arena_cam_look_ready:
			_camera.global_position = w_pos_c
			_arena_cam_look_w = w_look_c
			_arena_cam_look_ready = true
		else:
			var dt_cd := clampf(delta, 0.0, 0.05)
			_camera.global_position = _camera.global_position.lerp(w_pos_c, 1.0 - exp(-12.0 * dt_cd))
			_arena_cam_look_w = _arena_cam_look_w.lerp(w_look_c, 1.0 - exp(-14.0 * dt_cd))
		_camera.look_at(_arena_cam_look_w, Vector3.UP)
		return
	var use_cpp_sp_cam := (arena_cam_mode == 0) and (_arena_set_piece_kind in [3, 4, 6]) and (int(_arena_last_snap.get("presentation_type", 0)) in [3, 4, 6] or _arena_sp_cam_hold > 0.0)
	if use_cpp_sp_cam and not _arena_last_snap.is_empty():
		# Dedicated C++ behind-taker camera for Penalty / Free Kick / Corner when in 3rd-person mode
		var raw_pos_m: Vector3 = _arena_last_snap.get("camera_pos", Vector3.ZERO)
		var raw_rot_m: Quaternion = _arena_last_snap.get("camera_rot", Quaternion.IDENTITY)
		if not snap and not _prev_arena_snap.is_empty():
			var prev_pos_m: Vector3 = _prev_arena_snap.get("camera_pos", raw_pos_m)
			var prev_rot_m: Quaternion = _prev_arena_snap.get("camera_rot", raw_rot_m)
			if prev_pos_m.distance_squared_to(raw_pos_m) < 4.0:
				raw_pos_m = prev_pos_m.lerp(raw_pos_m, alpha)
				raw_rot_m = prev_rot_m.slerp(raw_rot_m, alpha)
		var lab_pos := _match_pos_to_lab(raw_pos_m)
		var lab_rot := (MATCH_TO_LAB_ROT * raw_rot_m).normalized()
		var w_pos := RAW_TO_WORLD * lab_pos
		var w_basis := RAW_TO_WORLD * Basis(lab_rot)
		_camera.global_transform = Transform3D(w_basis, w_pos)
		_camera.fov = clampf(float(_arena_last_snap.get("camera_fov", 45.0)), 18.0, 85.0)
		return
	if arena_cam_mode == 1:
		# TV Broadcast Camera (Tele-Broadcast side-top view: player attacks LEFT -> RIGHT toward goal)
		_camera.fov = 40.0
		var render_att_b := arena_att_pos
		if not snap and _prev_arena_att_pos.distance_squared_to(arena_att_pos) < 2.25:
			render_att_b = _prev_arena_att_pos.lerp(arena_att_pos, alpha)
		var render_ball_b := ball_pos
		if not snap and _prev_ball_pos.distance_squared_to(ball_pos) < 4.0:
			render_ball_b = _prev_ball_pos.lerp(ball_pos, alpha)
		var goal_pull := lerpf(0.28, 0.40, clampf(inverse_lerp(-32.0, -8.0, render_ball_b.y), 0.0, 1.0))
		var raw_focus := render_ball_b * 0.62 + render_att_b * 0.38
		if arena_defender_mode:
			var render_def_b := arena_def_pos
			if not snap and _prev_arena_def_pos.distance_squared_to(arena_def_pos) < 2.25:
				render_def_b = _prev_arena_def_pos.lerp(arena_def_pos, alpha)
			raw_focus = render_ball_b * 0.50 + render_def_b * 0.28 + render_att_b * 0.22
		raw_focus = raw_focus.lerp(Vector3(0.0, GOAL_LINE_Y - 2.5, 0.90), goal_pull)
		raw_focus.x = clampf(raw_focus.x, -16.0, 16.0)
		raw_focus.y = clampf(raw_focus.y, -46.0, -4.5)
		raw_focus.z = clampf(render_ball_b.z * 0.32 + 0.75, 0.75, 2.4)
		var b_dist := arena_broadcast_dist
		var cam_x := maxf(raw_focus.x + b_dist * 0.88, 24.0)
		var cam_z := b_dist * 0.48
		var cam_y := clampf(raw_focus.y - 2.4, -50.0, -6.5)
		var w_pos_b := RAW_TO_WORLD * Vector3(cam_x, cam_y, cam_z)
		var w_look_b := RAW_TO_WORLD * raw_focus
		if snap or not _arena_cam_look_ready:
			_camera.global_position = w_pos_b
			_arena_cam_look_w = w_look_b
			_arena_cam_look_ready = true
		else:
			var dt_b := clampf(delta, 0.0, 0.05)
			_camera.global_position = _camera.global_position.lerp(w_pos_b, 1.0 - exp(-6.5 * dt_b))
			_arena_cam_look_w = _arena_cam_look_w.lerp(w_look_b, 1.0 - exp(-10.5 * dt_b))
		_camera.look_at(_arena_cam_look_w, Vector3.UP)
		return
	_camera.fov = 44.0
	if arena_defender_mode:
		var render_def := arena_def_pos
		if not snap and _prev_arena_def_pos.distance_squared_to(arena_def_pos) < 2.25:
			render_def = _prev_arena_def_pos.lerp(arena_def_pos, alpha)
		var render_ball_d := ball_pos
		if not snap and _prev_ball_pos.distance_squared_to(ball_pos) < 4.0:
			render_ball_d = _prev_ball_pos.lerp(ball_pos, alpha)
		# Keep camera on the goal side behind our defender looking toward the oncoming attacker/ball
		# without ever whipping 180 degrees if the attacker cuts past us.
		var from_ball := Vector2(render_def.x - render_ball_d.x, render_def.y - render_ball_d.y)
		if from_ball.length_squared() < 0.25:
			from_ball = Vector2(0.0, 1.0)
		else:
			from_ball = from_ball.normalized()
		var back_d := Vector2(from_ball.x * 0.45, maxf(0.65, from_ball.y * 0.45 + 0.65)).normalized()
		back_d = back_d.rotated(arena_cam_yaw_offset)
		var cam_z_d := 1.55 + arena_cam_dist * sin(arena_cam_pitch)
		var cam_horiz_d := arena_cam_dist * cos(arena_cam_pitch)
		var raw_cam_d := Vector3(render_def.x + back_d.x * cam_horiz_d, render_def.y + back_d.y * cam_horiz_d, cam_z_d)
		var raw_look_d := render_def.lerp(render_ball_d, 0.42) + Vector3(0.0, 0.0, 0.90)
		var w_pos_d := RAW_TO_WORLD * raw_cam_d
		var w_look_d := RAW_TO_WORLD * raw_look_d
		if snap or not _arena_cam_look_ready:
			_camera.global_position = w_pos_d
			_arena_cam_look_w = w_look_d
			_arena_cam_look_ready = true
		else:
			var dt_dc := clampf(delta, 0.0, 0.05)
			_camera.global_position = _camera.global_position.lerp(w_pos_d, 1.0 - exp(-9.0 * dt_dc))
			_arena_cam_look_w = _arena_cam_look_w.lerp(w_look_d, 1.0 - exp(-13.0 * dt_dc))
		_camera.look_at(_arena_cam_look_w, Vector3.UP)
		return
	var render_att := arena_att_pos
	if not snap and _prev_arena_att_pos.distance_squared_to(arena_att_pos) < 2.25:
		render_att = _prev_arena_att_pos.lerp(arena_att_pos, alpha)
	var goal_raw := Vector3(0.0, GOAL_LINE_Y, 1.05)
	var from_goal := Vector2(render_att.x - goal_raw.x, render_att.y - goal_raw.y)
	if from_goal.length_squared() < 1.0:
		from_goal = Vector2(0.0, -1.0)
	else:
		from_goal = from_goal.normalized()
	var back_2d := from_goal.rotated(arena_cam_yaw_offset)
	var cam_z := 1.45 + arena_cam_dist * sin(arena_cam_pitch)
	var cam_horiz := arena_cam_dist * cos(arena_cam_pitch)
	var raw_cam_pos := Vector3(render_att.x + back_2d.x * cam_horiz, render_att.y + back_2d.y * cam_horiz, cam_z)
	var raw_look := render_att.lerp(goal_raw, 0.36) + Vector3(0.0, 0.0, 0.90)
	var w_pos := RAW_TO_WORLD * raw_cam_pos
	var w_look := RAW_TO_WORLD * raw_look
	if snap or not _arena_cam_look_ready:
		_camera.global_position = w_pos
		_arena_cam_look_w = w_look
		_arena_cam_look_ready = true
	else:
		var dt_c := clampf(delta, 0.0, 0.05)
		var k_pos := 1.0 - exp(-9.5 * dt_c)
		var k_look := 1.0 - exp(-14.0 * dt_c)
		_camera.global_position = _camera.global_position.lerp(w_pos, k_pos)
		_arena_cam_look_w = _arena_cam_look_w.lerp(w_look, k_look)
	_camera.look_at(_arena_cam_look_w, Vector3.UP)


# ---------------------------------------------------------------------------
# Rendering & 3D Debug Visualization
# ---------------------------------------------------------------------------

func _render_frame(alpha: float = 1.0) -> void:
	if _last_ik_out.is_empty():
		return
	var pose: Dictionary = _last_ik_out["pose"]
	if _skeleton != null:
		var use_gk_interp := not _prev_keeper_pose.is_empty() and alpha < 0.999
		if use_gk_interp and pose.has("player") and _prev_keeper_pose.has("player"):
			var p0: Vector3 = _prev_keeper_pose["player"]["pos"]
			var p1: Vector3 = pose["player"]["pos"]
			if p0.distance_squared_to(p1) > 2.25:
				use_gk_interp = false
		for bone_name in GpfAnimClip.BONE_NAMES:
			var idx: int = _bone_indices.get(bone_name, -1)
			if idx < 0 or not pose.has(bone_name):
				continue
			var entry: Dictionary = pose[bone_name]
			var b_pos: Vector3 = entry["pos"]
			var b_rot: Quaternion = entry["rot"]
			if use_gk_interp and _prev_keeper_pose.has(bone_name):
				var prev_e: Dictionary = _prev_keeper_pose[bone_name]
				b_pos = (prev_e["pos"] as Vector3).lerp(b_pos, alpha)
				b_rot = (prev_e["rot"] as Quaternion).slerp(b_rot, alpha)
			_skeleton.set_bone_pose_position(idx, b_pos)
			_skeleton.set_bone_pose_rotation(idx, b_rot)
		ik.apply_wrists_to_skeleton(_skeleton, _last_ik_out, ball_pos, ball_held)

	if _ball_node != null:
		var render_ball := ball_pos
		var render_brot := _ball_roll_rot
		if alpha < 0.999 and _prev_ball_pos.distance_squared_to(ball_pos) < 4.0:
			render_ball = _prev_ball_pos.lerp(ball_pos, alpha)
			render_brot = _prev_ball_rot.slerp(_ball_roll_rot, alpha)
		_ball_node.position = render_ball
		_ball_node.quaternion = render_brot
	_update_dynamic_goal_net()

	if mode_tab == 3:
		if arena_defender_mode:
			if _defender_skeleton != null and not _arena_cpp_pose.is_empty():
				_apply_cpp_pose_to_skeleton(_defender_skeleton, _def_bone_indices, _arena_cpp_pose, _prev_arena_cpp_pose, alpha)
			if _attacker_skeleton != null and not _arena_opp_pose.is_empty():
				_apply_cpp_pose_to_skeleton(_attacker_skeleton, _att_bone_indices, _arena_opp_pose, _prev_arena_opp_pose, alpha)
			if _defender_ring != null:
				var rdef := arena_def_pos
				if alpha < 0.999 and _prev_arena_def_pos.distance_squared_to(arena_def_pos) < 2.25:
					rdef = _prev_arena_def_pos.lerp(arena_def_pos, alpha)
				_defender_ring.position = Vector3(rdef.x, rdef.y, 0.018)
		elif _attacker_skeleton != null and not _arena_cpp_pose.is_empty():
			_apply_cpp_pose_to_skeleton(_attacker_skeleton, _att_bone_indices, _arena_cpp_pose, _prev_arena_cpp_pose, alpha)
	for wi in _wall_rigs.size():
		var wr: Dictionary = _wall_rigs[wi]
		var wroot := wr.get("root") as Node3D
		var wskel := wr.get("skeleton") as Skeleton3D
		var widx: Dictionary = wr.get("bone_indices", {})
		var show_w := (mode_tab == 3 and wi < _arena_wall_poses.size() and not _arena_wall_poses[wi].is_empty())
		if wroot != null:
			wroot.visible = show_w
		if show_w and wskel != null:
			var prev_wp: Dictionary = _prev_arena_wall_poses[wi] if wi < _prev_arena_wall_poses.size() else {}
			_apply_cpp_pose_to_skeleton(wskel, widx, _arena_wall_poses[wi], prev_wp, alpha)
	if _attacker_ring != null and mode_tab == 3:
		_attacker_ring.position = Vector3(arena_att_pos.x, arena_att_pos.y, 0.015)
	if _arena_reticle != null:
		var show_ret := false
		if mode_tab == 3 and _arena_set_piece_kind == 6 and not _arena_last_snap.is_empty():
			var sp_role := int(_arena_last_snap.get("set_piece_role", 0))
			var sp_type := int(_arena_last_snap.get("presentation_type", 0))
			var aim_m: Vector3 = _arena_last_snap.get("set_piece_aim_point", Vector3.ZERO)
			if sp_role == 1 and sp_type == 6 and aim_m.length() > 0.01:
				show_ret = true
				_arena_reticle.position = _match_pos_to_lab(aim_m)
		_arena_reticle.visible = show_ret

	if _debug_root != null:
		_debug_root.visible = show_debug_3d
	if show_debug_3d:
		var fk: Dictionary = _last_ik_out["fk"]
		_dot_l_palm.position = (fk["left_palm"] as Transform3D).origin
		_dot_r_palm.position = (fk["right_palm"] as Transform3D).origin
		_dot_l_boot.position = (fk["left_boot"] as Transform3D).origin
		_dot_r_boot.position = (fk["right_boot"] as Transform3D).origin

		var has_plan := not motor.plan.is_empty()
		_dot_intercept.visible = has_plan
		if has_plan:
			_dot_intercept.position = motor.plan.get("intercept_pos", Vector3.ZERO)
		var has_contact := bool(_last_contact.get("hit", false))
		_dot_contact.visible = has_contact
		if has_contact:
			_dot_contact.position = _last_contact.get("hit_pos", Vector3.ZERO)

		_ball_curve_mesh.clear_surfaces()
		if _ball_preview_pts.size() >= 2:
			_ball_curve_mesh.surface_begin(Mesh.PRIMITIVE_LINE_STRIP, _ball_curve_mat)
			for p in _ball_preview_pts:
				_ball_curve_mesh.surface_add_vertex(p)
			_ball_curve_mesh.surface_end()

		_parabola_mesh.clear_surfaces()
		var par_pts := motor.get_parabola_points()
		if par_pts.size() >= 2:
			_parabola_mesh.surface_begin(Mesh.PRIMITIVE_LINE_STRIP, _parabola_mat)
			for p in par_pts:
				_parabola_mesh.surface_add_vertex(p)
			_parabola_mesh.surface_end()


func _apply_cam_preset(idx: int) -> void:
	_cam_preset_idx = clampi(idx, 0, CAM_PRESETS.size() - 1)
	var p: Dictionary = CAM_PRESETS[_cam_preset_idx]
	_cam_pivot = p["pivot"]
	_cam_yaw = float(p["yaw"])
	_cam_pitch = float(p["pitch"])
	_cam_dist = float(p["dist"])
	if _camera != null:
		_camera.fov = float(p.get("fov", 44.0))
	_update_camera()
	_update_cam_toggle_labels()


func _update_camera() -> void:
	if _camera == null:
		return
	var offset := Vector3(
		sin(_cam_yaw) * cos(_cam_pitch),
		sin(_cam_pitch),
		-cos(_cam_yaw) * cos(_cam_pitch)
	) * _cam_dist
	_camera.global_position = _cam_pivot + offset
	_camera.look_at(_cam_pivot, Vector3.UP)


func _update_ui() -> void:
	if _lbl_banner != null:
		if replay_mode:
			var f_cur := clampi(int(round(replay_time_idx)), 0, maxi(0, _replay_frames.size() - 1))
			var t_cur := float(f_cur) * SIM_DT
			var t_tot := float(maxi(0, _replay_frames.size() - 1)) * SIM_DT
			_lbl_banner.text = "🎬 ПОВТОР (%s %.2fx) | %.2f / %.2f с | Пробел — пауза | ←→ — кадр | T / Esc — выход" % [
				("▶" if replay_playing else "⏸"), replay_speed, t_cur, t_tot
			]
		else:
			_lbl_banner.text = ("⏸ ПАУЗА (Space — продолжить) | " + shot_outcome_text) if paused else shot_outcome_text
	if _lbl_open_stage != null:
		if open_play_stage == OpenPlayStage.PLACE_BALL:
			var d_g := Vector2(_open_play_ball_origin.x, _open_play_ball_origin.y - GOAL_LINE_Y).length()
			_lbl_open_stage.text = "Этап 1/2: Выставление мяча (дист %.1fм, x=%+.1fм)\n←↑↓→ двигать (Shift быстрее) | ЛКМ по воротам — удар" % [d_g, _open_play_ball_origin.x]
			_lbl_open_stage.add_theme_color_override("font_color", Color(0.55, 0.98, 0.65))
		else:
			_lbl_open_stage.text = "Этап 2/2: Удар!\n←↑↓→ переставить мяч | ЛКМ по воротам — удар ещё раз"
			_lbl_open_stage.add_theme_color_override("font_color", Color(1.0, 0.86, 0.40))
	if _lbl_arena_info != null and mode_tab == 3:
		if arena_defender_mode:
			var d_att_def := Vector2(arena_att_pos.x - arena_def_pos.x, arena_att_pos.y - arena_def_pos.y).length()
			var d_def_ball_ui := Vector2(arena_def_pos.x - ball_pos.x, arena_def_pos.y - ball_pos.y).length()
			var hold_txt := ("Удержание: %.1f / %.1f с" % [minf(_def_hold_timer, defender_hold_target), defender_hold_target]) if _def_hold_timer > 0.01 else "Мяч у атаки"
			var def_anim_s := _arena_cpp_anim.get_file() if not _arena_cpp_anim.is_empty() else "—"
			var att_anim_s := _arena_opp_anim.get_file() if not _arena_opp_anim.is_empty() else "—"
			_lbl_arena_info.text = "ЗАЩИТНИК (1v1) | До атаки: %.1fм | До мяча: %.1fм | %s\nЗащ. аним: %s | Атака аним: %s" % [d_att_def, d_def_ball_ui, hold_txt, def_anim_s, att_anim_s]
			_lbl_arena_info.add_theme_color_override("font_color", Color(0.45, 0.95, 1.0) if _def_hold_timer > 0.01 else Color(0.95, 0.85, 0.45))
		else:
			var d_goal_a := Vector2(arena_att_pos.x, GOAL_LINE_Y - arena_att_pos.y).length()
			var d_gk_a := Vector2(arena_att_pos.x - motor.pos.x, arena_att_pos.y - motor.pos.y).length()
			var rush_txt := "ВЫХОДИТ НА ТЕБЯ!" if motor.is_rushing_1v1 else ("В воротах (%.1fм от линии)" % (GOAL_LINE_Y - motor.pos.y))
			var chg_txt := (" | Шкала: %.0f%%" % (_arena_charge_ratio * 100.0)) if _arena_charge_ratio > 0.01 else (" | Посл. удар: %.1f м/с" % _arena_last_shot_speed if _arena_last_shot_speed > 0.5 else "")
			var pad_cnt := Input.get_connected_joypads().size()
			var pad_txt := ("Геймпад: подключён" if pad_cnt > 0 else "Геймпад: не найден")
			var in_txt := ("Ввод: (%+.1f, %+.1f)" % [_arena_last_screen_v.x, _arena_last_screen_v.y]) if _arena_last_screen_v.length_squared() > 0.01 else "Ввод: 0"
			var fk_pres := int(_arena_last_snap.get("presentation_type", 0))
			if _arena_set_piece_kind == 3 and fk_pres == 3:
				var mode_lbl := "⬇ НИЗОМ ПОД СТЕНКОЙ" if _arena_sp_low_shot else "ВЕРХОМ / ОБВОД"
				var curl_pct := int(roundf(absf(_arena_sp_curl) * 100.0))
				var curl_lbl := ("Закрутка: %s %d%%" % ["↶ влево" if _arena_sp_curl < 0.0 else "↷ вправо", curl_pct]) if curl_pct >= 2 else "Закрутка: 0% (после удара ←→)"
				_lbl_arena_info.text = "ШТРАФНОЙ | %s | %s%s\nДо ворот: %.1fм | %s | %s" % [mode_lbl, curl_lbl, chg_txt, d_goal_a, pad_txt, in_txt]
				_lbl_arena_info.add_theme_color_override("font_color", Color(0.42, 0.92, 1.0) if _arena_sp_low_shot else Color(0.98, 0.88, 0.45))
			else:
				_lbl_arena_info.text = "C++ игрок | До ворот: %.1fм | До ГК: %.1fм%s\nВратарь: %s | %s | %s" % [d_goal_a, d_gk_a, chg_txt, rush_txt, pad_txt, in_txt]
				_lbl_arena_info.add_theme_color_override("font_color", Color(1.0, 0.45, 0.35) if motor.is_rushing_1v1 else Color(0.55, 0.98, 0.65))

	# Live C++ shot power charge bar anchored under the footballer's feet (just like main match!)
	# During a free-kick run-up (after releasing Shot), also shows live curl percentage so the player
	# gets immediate feedback while sweeping the stick left/right before contact!
	if _charge_bar_bg != null and _camera != null:
		var fk_live := (mode_tab == 3 and _arena_set_piece_kind == 3 and int(_arena_last_snap.get("presentation_type", 0)) == 3)
		var show_curl_bar := fk_live and _arena_sp_committed and absf(_arena_sp_curl) > 0.02
		var show_bar := (mode_tab == 3 and _arena_charge_ratio > 0.01) or show_curl_bar
		_charge_bar_bg.visible = show_bar
		if show_bar:
			var bar_anchor := arena_def_pos if arena_defender_mode else arena_att_pos
			var feet_w := RAW_TO_WORLD * Vector3(bar_anchor.x, bar_anchor.y, 0.05)
			if not _camera.is_position_behind(feet_w):
				var sp := _camera.unproject_position(feet_w)
				_charge_bar_bg.position = Vector2(sp.x - 46.0, sp.y + 14.0)
				if show_curl_bar and _arena_charge_ratio <= 0.01:
					var c_cl := clampf(absf(_arena_sp_curl), 0.0, 1.0)
					_charge_bar_fill.size.x = 88.0 * c_cl
					_charge_bar_fill.color = Color(0.28, 0.78, 1.0) if _arena_sp_curl < 0.0 else Color(0.98, 0.56, 0.22)
					_charge_bar_lbl.text = "%s %.0f%%" % ["↶" if _arena_sp_curl < 0.0 else "↷", c_cl * 100.0]
				else:
					var r_cl := clampf(_arena_charge_ratio, 0.0, 1.0)
					_charge_bar_fill.size.x = 88.0 * r_cl
					_charge_bar_fill.color = Color(0.22, 0.92, 0.36).lerp(Color(0.98, 0.78, 0.14), clampf(r_cl * 1.6, 0.0, 1.0)) if r_cl < 0.65 else Color(0.98, 0.78, 0.14).lerp(Color(0.98, 0.22, 0.18), (r_cl - 0.65) / 0.35)
					var prefix := "↓ " if (fk_live and _arena_sp_low_shot) else ""
					var suffix := (" %s%.0f%%" % ["↶" if _arena_sp_curl < 0.0 else "↷", absf(_arena_sp_curl) * 100.0]) if (fk_live and absf(_arena_sp_curl) > 0.04) else ""
					_charge_bar_lbl.text = "%s%.0f%%%s" % [prefix, r_cl * 100.0, suffix]
			else:
				_charge_bar_bg.visible = false
	if _lbl_telemetry != null:
		var st_name: String = "Выход 1 на 1 (спринт)" if motor.is_rushing_1v1 else String(_Motor.STATE_NAMES.get(motor.state, "?"))
		var arch_name: String = String(motor.plan.get("archetype_name", "—"))
		var hspeed := Vector2(motor.vel.x, motor.vel.y).length()
		var pelvis_z := 0.96
		if not _last_ik_out.is_empty():
			pelvis_z = ((_last_ik_out["fk"]["body"] as Transform3D).origin).z
		var arm_w := float(_last_ik_out.get("arm_weight", 0.0))
		var foot_str := "нет"
		if bool(_last_ik_out.get("foot_active", false)):
			foot_str = "%s (%.0f%%)" % [String(_last_ik_out.get("foot_side", "")), float(_last_ik_out.get("foot_weight", 0.0)) * 100.0]
		var contact_str := String(_last_contact.get("part_name", "—"))
		_lbl_telemetry.text = (
			"Keeper v2  |  Темп: %.2fx  |  FPS: %d\n"
			+ "FSM: %s  |  Архетип: %s\n"
			+ "Клип: %s  (кадр %.0f, x%.2f)\n"
			+ "Скорость ГК: %.1f м/с (пик %.1f)  |  Путь: %.2f м\n"
			+ "Высота таза: %.2f м  |  Контакт: %s\n"
			+ "IK: Руки %.0f%%  |  Нога: %s"
		) % [
			sim_time_scale, Engine.get_frames_per_second(),
			st_name, arch_name,
			motor.active_clip_id, motor.active_frame, motor.playback_rate,
			hspeed, motor.peak_horiz_speed, motor.total_dive_dist,
			pelvis_z, contact_str,
			arm_w * 100.0, foot_str,
		]
	if _lbl_history != null:
		_lbl_history.text = "Последние удары:\n" + ("\n".join(_shot_history) if not _shot_history.is_empty() else "  (кликни в ворота или выбери пресет)")


# ---------------------------------------------------------------------------
# 3D World Construction
# ---------------------------------------------------------------------------

func _build_environment() -> void:
	var env := Environment.new()
	env.background_mode = Environment.BG_SKY
	var sky := Sky.new()
	var sky_mat := ProceduralSkyMaterial.new()
	sky_mat.sky_top_color = Color(0.24, 0.45, 0.78)
	sky_mat.sky_horizon_color = Color(0.68, 0.78, 0.88)
	sky_mat.ground_horizon_color = Color(0.26, 0.36, 0.24)
	sky.sky_material = sky_mat
	env.sky = sky
	env.ambient_light_source = Environment.AMBIENT_SOURCE_SKY
	env.tonemap_mode = Environment.TONE_MAPPER_ACES
	var we := WorldEnvironment.new()
	we.environment = env
	add_child(we)

	var sun := DirectionalLight3D.new()
	sun.rotation_degrees = Vector3(-42.0, -32.0, 0.0)
	sun.light_energy = 1.35
	sun.shadow_enabled = true
	add_child(sun)

	var fill := DirectionalLight3D.new()
	fill.rotation_degrees = Vector3(-20.0, 145.0, 0.0)
	fill.light_energy = 0.42
	add_child(fill)

	_camera = Camera3D.new()
	_camera.fov = 44.0
	_camera.near = 0.08
	_camera.far = 260.0
	add_child(_camera)

	_stage = Node3D.new()
	_stage.name = "StageRawGPF"
	_stage.basis = RAW_TO_WORLD
	add_child(_stage)


func _build_pitch_and_goal() -> void:
	# Grass pitch (generous size so zooming out to 65m still shows full grass)
	var pitch := MeshInstance3D.new()
	var pm := BoxMesh.new()
	pm.size = Vector3(84.0, 74.0, 0.1)
	pitch.mesh = pm
	pitch.position = Vector3(0.0, -24.0, -0.05)
	var pmat := StandardMaterial3D.new()
	pmat.albedo_color = Color(0.18, 0.46, 0.20)
	pmat.roughness = 0.92
	pitch.material_override = pmat
	_stage.add_child(pitch)

	# White pitch markings (goal line, 6-yard box, 18-yard box, penalty spot)
	var lmat := StandardMaterial3D.new()
	lmat.albedo_color = Color(0.95, 0.96, 0.95)
	lmat.roughness = 0.8
	var add_line := func(a: Vector3, b: Vector3, w: float = 0.08) -> void:
		var mi := MeshInstance3D.new()
		var bm := BoxMesh.new()
		var length := (b - a).length()
		bm.size = Vector3(length, w, 0.01)
		mi.mesh = bm
		mi.position = (a + b) * 0.5 + Vector3(0.0, 0.0, 0.006)
		mi.rotation.z = atan2(b.y - a.y, b.x - a.x)
		mi.material_override = lmat
		_stage.add_child(mi)

	add_line.call(Vector3(-36.0, GOAL_LINE_Y, 0.0), Vector3(36.0, GOAL_LINE_Y, 0.0), 0.10)
	add_line.call(Vector3(-36.0, GOAL_LINE_Y, 0.0), Vector3(-36.0, GOAL_LINE_Y - 55.0, 0.0), 0.10)
	add_line.call(Vector3(36.0, GOAL_LINE_Y, 0.0), Vector3(36.0, GOAL_LINE_Y - 55.0, 0.0), 0.10)
	# 6-yard box
	add_line.call(Vector3(-9.16, GOAL_LINE_Y, 0.0), Vector3(-9.16, GOAL_LINE_Y - 5.5, 0.0))
	add_line.call(Vector3(9.16, GOAL_LINE_Y, 0.0), Vector3(9.16, GOAL_LINE_Y - 5.5, 0.0))
	add_line.call(Vector3(-9.16, GOAL_LINE_Y - 5.5, 0.0), Vector3(9.16, GOAL_LINE_Y - 5.5, 0.0))
	# 18-yard box
	add_line.call(Vector3(-20.16, GOAL_LINE_Y, 0.0), Vector3(-20.16, GOAL_LINE_Y - 16.5, 0.0))
	add_line.call(Vector3(20.16, GOAL_LINE_Y, 0.0), Vector3(20.16, GOAL_LINE_Y - 16.5, 0.0))
	add_line.call(Vector3(-20.16, GOAL_LINE_Y - 16.5, 0.0), Vector3(20.16, GOAL_LINE_Y - 16.5, 0.0))
	# Penalty spot (11m from goal line)
	var spot := MeshInstance3D.new()
	var sm := CylinderMesh.new()
	sm.top_radius = 0.14
	sm.bottom_radius = 0.14
	sm.height = 0.012
	spot.mesh = sm
	spot.rotation.x = PI * 0.5
	spot.position = Vector3(0.0, GOAL_LINE_Y - 11.0, 0.006)
	spot.material_override = lmat
	_stage.add_child(spot)

	# Goal frame (posts & crossbar)
	var gmat := StandardMaterial3D.new()
	gmat.albedo_color = Color(0.97, 0.97, 0.98)
	gmat.roughness = 0.25
	gmat.metallic = 0.1
	for sx in [-1.0, 1.0]:
		var post := MeshInstance3D.new()
		var cm := CylinderMesh.new()
		cm.top_radius = 0.06
		cm.bottom_radius = 0.06
		cm.height = GOAL_HEIGHT
		post.mesh = cm
		post.rotation.x = PI * 0.5
		post.position = Vector3(float(sx) * GOAL_HALF_W, GOAL_LINE_Y, GOAL_HEIGHT * 0.5)
		post.material_override = gmat
		_stage.add_child(post)

	var bar := MeshInstance3D.new()
	var bcm := CylinderMesh.new()
	bcm.top_radius = 0.06
	bcm.bottom_radius = 0.06
	bcm.height = GOAL_HALF_W * 2.0 + 0.12
	bar.mesh = bcm
	bar.rotation.z = PI * 0.5
	bar.position = Vector3(0.0, GOAL_LINE_Y, GOAL_HEIGHT)
	bar.material_override = gmat
	_stage.add_child(bar)

	# Semi-transparent goal net box (back + roof + sides)
	var nmat := StandardMaterial3D.new()
	nmat.albedo_color = Color(0.92, 0.95, 0.98, 0.22)
	nmat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	nmat.cull_mode = BaseMaterial3D.CULL_DISABLED
	var add_net := func(sz: Vector3, pos_v: Vector3) -> void:
		var mi := MeshInstance3D.new()
		var bm := BoxMesh.new()
		bm.size = sz
		mi.mesh = bm
		mi.position = pos_v
		mi.material_override = nmat
		_stage.add_child(mi)
		_static_net_nodes.append(mi)
	add_net.call(Vector3(GOAL_HALF_W * 2.0, 0.03, GOAL_HEIGHT), Vector3(0.0, GOAL_LINE_Y + GOAL_DEPTH, GOAL_HEIGHT * 0.5))
	add_net.call(Vector3(GOAL_HALF_W * 2.0, GOAL_DEPTH, 0.03), Vector3(0.0, GOAL_LINE_Y + GOAL_DEPTH * 0.5, GOAL_HEIGHT))
	add_net.call(Vector3(0.03, GOAL_DEPTH, GOAL_HEIGHT), Vector3(-GOAL_HALF_W, GOAL_LINE_Y + GOAL_DEPTH * 0.5, GOAL_HEIGHT * 0.5))
	add_net.call(Vector3(0.03, GOAL_DEPTH, GOAL_HEIGHT), Vector3(GOAL_HALF_W, GOAL_LINE_Y + GOAL_DEPTH * 0.5, GOAL_HEIGHT * 0.5))


func _build_keeper_rig() -> void:
	var packed := load(BODY_SCENE) as PackedScene
	if packed == null:
		push_error("KeeperV2Lab: could not load " + BODY_SCENE)
		return
	_body_root = packed.instantiate() as Node3D
	_body_root.name = "GoalkeeperV2"
	_stage.add_child(_body_root)

	var found := _body_root.find_children("*", "Skeleton3D", true, false)
	if not found.is_empty():
		_skeleton = found[0] as Skeleton3D
		for i in _skeleton.get_bone_count():
			_bone_indices[_skeleton.get_bone_name(i)] = i

	var kit_tex := load(GOALIE_KIT) as Texture2D
	var skin_tex := load(SKIN_TEX) as Texture2D
	var hair_tex := load(HAIR_TEX) as Texture2D
	var skin_mat: StandardMaterial3D = null
	for node in _body_root.find_children("*", "MeshInstance3D", true, false):
		var mi := node as MeshInstance3D
		if mi == null or mi.mesh == null:
			continue
		var nname := String(mi.name)
		if nname.begins_with("part_hair_"):
			mi.visible = (nname == "part_hair_short01")
			if not mi.visible:
				continue
		for surf in mi.mesh.get_surface_count():
			var src := mi.mesh.surface_get_material(surf)
			if src == null:
				continue
			var dup := src.duplicate() as StandardMaterial3D
			if dup == null:
				continue
			match src.resource_name:
				"gpf_kit":
					if kit_tex != null: dup.albedo_texture = kit_tex
					mi.set_surface_override_material(surf, dup)
				"gpf_skin", "gpf_arm", "gpf_knee":
					if skin_tex != null: dup.albedo_texture = skin_tex
					mi.set_surface_override_material(surf, dup)
					if src.resource_name == "gpf_skin" or skin_mat == null:
						skin_mat = dup
				"gpf_hair":
					if hair_tex != null: dup.albedo_texture = hair_tex
					dup.cull_mode = BaseMaterial3D.CULL_DISABLED
					mi.set_surface_override_material(surf, dup)
	if _skeleton != null:
		_Hands.attach_to_skeleton(_skeleton, true, skin_mat)


func _build_attacker_rig() -> void:
	var packed := load(BODY_SCENE) as PackedScene
	if packed == null:
		return
	_attacker_root = packed.instantiate() as Node3D
	_attacker_root.name = "ArenaAttacker"
	_stage.add_child(_attacker_root)

	var found := _attacker_root.find_children("*", "Skeleton3D", true, false)
	if not found.is_empty():
		_attacker_skeleton = found[0] as Skeleton3D
		for i in _attacker_skeleton.get_bone_count():
			_att_bone_indices[_attacker_skeleton.get_bone_name(i)] = i

	var kit_tex := load(OUTFIELD_KIT) as Texture2D
	var skin_tex := load(SKIN_OUTFIELD_TEX) as Texture2D
	var hair_tex := load(HAIR_TEX) as Texture2D
	var skin_mat: StandardMaterial3D = null
	for node in _attacker_root.find_children("*", "MeshInstance3D", true, false):
		var mi := node as MeshInstance3D
		if mi == null or mi.mesh == null:
			continue
		var nname := String(mi.name)
		if nname.begins_with("part_hair_"):
			mi.visible = (nname == "part_hair_short01")
			if not mi.visible:
				continue
		for surf in mi.mesh.get_surface_count():
			var src := mi.mesh.surface_get_material(surf)
			if src == null:
				continue
			var dup := src.duplicate() as StandardMaterial3D
			if dup == null:
				continue
			match src.resource_name:
				"gpf_kit":
					if kit_tex != null: dup.albedo_texture = kit_tex
					dup.albedo_color = Color(0.92, 0.22, 0.24)
					mi.set_surface_override_material(surf, dup)
				"gpf_skin", "gpf_arm", "gpf_knee":
					if skin_tex != null: dup.albedo_texture = skin_tex
					mi.set_surface_override_material(surf, dup)
					if src.resource_name == "gpf_skin" or skin_mat == null:
						skin_mat = dup
				"gpf_hair":
					if hair_tex != null: dup.albedo_texture = hair_tex
					dup.cull_mode = BaseMaterial3D.CULL_DISABLED
					mi.set_surface_override_material(surf, dup)
	if _attacker_skeleton != null:
		_Hands.attach_to_skeleton(_attacker_skeleton, false, skin_mat)


func _build_defender_rig() -> void:
	var packed := load(BODY_SCENE) as PackedScene
	if packed == null:
		return
	_defender_root = packed.instantiate() as Node3D
	_defender_root.name = "ArenaDefender"
	_defender_root.visible = false
	_stage.add_child(_defender_root)

	var found := _defender_root.find_children("*", "Skeleton3D", true, false)
	if not found.is_empty():
		_defender_skeleton = found[0] as Skeleton3D
		for i in _defender_skeleton.get_bone_count():
			_def_bone_indices[_defender_skeleton.get_bone_name(i)] = i

	var kit_tex := load(OUTFIELD_KIT) as Texture2D
	var skin_tex := load(SKIN_TEX) as Texture2D
	var hair_tex := load(HAIR_TEX) as Texture2D
	var skin_mat: StandardMaterial3D = null
	for node in _defender_root.find_children("*", "MeshInstance3D", true, false):
		var mi := node as MeshInstance3D
		if mi == null or mi.mesh == null:
			continue
		var nname := String(mi.name)
		if nname.begins_with("part_hair_"):
			mi.visible = (nname == "part_hair_short01")
			if not mi.visible:
				continue
		for surf in mi.mesh.get_surface_count():
			var src := mi.mesh.surface_get_material(surf)
			if src == null:
				continue
			var dup := src.duplicate() as StandardMaterial3D
			if dup == null:
				continue
			match src.resource_name:
				"gpf_kit":
					if kit_tex != null: dup.albedo_texture = kit_tex
					dup.albedo_color = Color(0.18, 0.48, 0.96)
					mi.set_surface_override_material(surf, dup)
				"gpf_skin", "gpf_arm", "gpf_knee":
					if skin_tex != null: dup.albedo_texture = skin_tex
					mi.set_surface_override_material(surf, dup)
					if src.resource_name == "gpf_skin" or skin_mat == null:
						skin_mat = dup
				"gpf_hair":
					if hair_tex != null: dup.albedo_texture = hair_tex
					dup.cull_mode = BaseMaterial3D.CULL_DISABLED
					mi.set_surface_override_material(surf, dup)
	if _defender_skeleton != null:
		_Hands.attach_to_skeleton(_defender_skeleton, false, skin_mat)

	# Ground selection ring under the human-controlled defender
	_defender_ring = MeshInstance3D.new()
	_defender_ring.name = "ArenaDefenderRing"
	var ring_m := TorusMesh.new()
	ring_m.inner_radius = 0.40
	ring_m.outer_radius = 0.48
	ring_m.rings = 24
	ring_m.ring_segments = 8
	_defender_ring.mesh = ring_m
	_defender_ring.rotation.x = PI * 0.5
	var ring_mat := StandardMaterial3D.new()
	ring_mat.albedo_color = Color(0.25, 0.88, 1.0, 0.85)
	ring_mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	ring_mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	_defender_ring.material_override = ring_mat
	_defender_ring.visible = false
	_stage.add_child(_defender_ring)


func _build_wall_rigs() -> void:
	var packed := load(BODY_SCENE) as PackedScene
	if packed == null:
		return
	var kit_tex := load(OUTFIELD_KIT) as Texture2D
	var skin_tex := load(SKIN_TEX) as Texture2D
	var hair_tex := load(HAIR_TEX) as Texture2D
	for wi in 4:
		var wroot := packed.instantiate() as Node3D
		wroot.name = "ArenaWallPlayer_%d" % wi
		wroot.visible = false
		_stage.add_child(wroot)

		var wskel: Skeleton3D = null
		var widx: Dictionary = {}
		var found := wroot.find_children("*", "Skeleton3D", true, false)
		if not found.is_empty():
			wskel = found[0] as Skeleton3D
			for bi in wskel.get_bone_count():
				widx[wskel.get_bone_name(bi)] = bi

		var skin_mat: StandardMaterial3D = null
		for node in wroot.find_children("*", "MeshInstance3D", true, false):
			var mi := node as MeshInstance3D
			if mi == null or mi.mesh == null:
				continue
			var nname := String(mi.name)
			if nname.begins_with("part_hair_"):
				mi.visible = (nname == "part_hair_short01")
				if not mi.visible:
					continue
			for surf in mi.mesh.get_surface_count():
				var src := mi.mesh.surface_get_material(surf)
				if src == null:
					continue
				var dup := src.duplicate() as StandardMaterial3D
				if dup == null:
					continue
				match src.resource_name:
					"gpf_kit":
						if kit_tex != null: dup.albedo_texture = kit_tex
						dup.albedo_color = Color(0.20, 0.44, 0.92)
						mi.set_surface_override_material(surf, dup)
					"gpf_skin", "gpf_arm", "gpf_knee":
						if skin_tex != null: dup.albedo_texture = skin_tex
						mi.set_surface_override_material(surf, dup)
						if src.resource_name == "gpf_skin" or skin_mat == null:
							skin_mat = dup
					"gpf_hair":
						if hair_tex != null: dup.albedo_texture = hair_tex
						dup.cull_mode = BaseMaterial3D.CULL_DISABLED
						mi.set_surface_override_material(surf, dup)
		if wskel != null:
			_Hands.attach_to_skeleton(wskel, false, skin_mat)
		_wall_rigs.append({"root": wroot, "skeleton": wskel, "bone_indices": widx})


func _hide_wall_rigs() -> void:
	for wr in _wall_rigs:
		var wroot := wr.get("root") as Node3D
		if wroot != null:
			wroot.visible = false


func _sync_arena_wall_poses(info: Dictionary, snap_prev: bool = false) -> void:
	var new_ids: PackedInt32Array = info.get("wall_player_ids", PackedInt32Array())
	if snap_prev or new_ids != _arena_wall_ids:
		_prev_arena_wall_poses.clear()
	else:
		_prev_arena_wall_poses = _arena_wall_poses.duplicate()
	_arena_wall_ids = new_ids
	if _arena_wall_ids.size() >= 2:
		_arena_wall_center_lab = _match_pos_to_lab(info.get("wall_center", Vector3.ZERO))
	else:
		_arena_wall_center_lab = Vector3.ZERO
	_arena_wall_poses.clear()
	if _arena_runtime != null and is_instance_valid(_arena_runtime):
		for pid in _arena_wall_ids:
			_arena_wall_poses.append(_arena_runtime.get_player_pose(int(pid)))
	if snap_prev:
		_prev_arena_wall_poses = _arena_wall_poses.duplicate()


func _apply_cpp_pose_to_skeleton(skel: Skeleton3D, bone_indices: Dictionary, cur_pose: Dictionary, prev_pose: Dictionary, alpha: float) -> void:
	var bones: Array = cur_pose.get("bones", [])
	var prev_bones: Array = prev_pose.get("bones", [])
	var use_interp := (prev_bones.size() == bones.size()) and alpha < 0.999
	if use_interp:
		for bi in bones.size():
			var b: Dictionary = bones[bi]
			if String(b.get("name", "")) == "player":
				var pb: Dictionary = prev_bones[bi]
				if String(pb.get("name", "")) == "player":
					var p0: Vector3 = pb.get("pos", Vector3.ZERO)
					var p1: Vector3 = b.get("pos", Vector3.ZERO)
					if p0.distance_squared_to(p1) >= 2.25:
						use_interp = false
				break
	for bi in bones.size():
		var bone: Dictionary = bones[bi]
		var bname: String = String(bone.get("name", ""))
		var idx: int = bone_indices.get(bname, -1)
		if idx < 0:
			continue
		var bpos: Vector3 = bone.get("pos", Vector3.ZERO)
		var brot: Quaternion = bone.get("rot", Quaternion.IDENTITY)
		if use_interp:
			var pbone: Dictionary = prev_bones[bi]
			if String(pbone.get("name", "")) == bname:
				bpos = (pbone.get("pos", bpos) as Vector3).lerp(bpos, alpha)
				brot = (pbone.get("rot", brot) as Quaternion).slerp(brot, alpha)
		if bname == "player":
			bpos = _match_pos_to_lab(bpos)
			brot = (MATCH_TO_LAB_ROT * brot).normalized()
		skel.set_bone_pose_position(idx, bpos)
		skel.set_bone_pose_rotation(idx, brot)


func _build_ball_and_debug() -> void:
	var ball_scene := load(BALL_SCENE) as PackedScene
	if ball_scene != null:
		_ball_node = ball_scene.instantiate() as Node3D
		var tex := load(BALL_TEXTURE) as Texture2D
		if tex != null:
			var bmat := StandardMaterial3D.new()
			bmat.albedo_texture = tex
			bmat.roughness = 0.35
			for node in _ball_node.find_children("*", "MeshInstance3D", true, false):
				(node as MeshInstance3D).material_override = bmat
		_stage.add_child(_ball_node)
	else:
		var sp_mi := MeshInstance3D.new()
		var sp := SphereMesh.new()
		sp.radius = BALL_RADIUS
		sp.height = BALL_RADIUS * 2.0
		sp_mi.mesh = sp
		_ball_node = sp_mi
		_stage.add_child(_ball_node)

	_debug_root = Node3D.new()
	_debug_root.name = "Debug3D"
	_stage.add_child(_debug_root)

	_ball_curve_mesh = ImmediateMesh.new()
	_ball_curve_mat = StandardMaterial3D.new()
	_ball_curve_mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	_ball_curve_mat.albedo_color = Color(1.0, 0.85, 0.15)
	var bci := MeshInstance3D.new()
	bci.mesh = _ball_curve_mesh
	_debug_root.add_child(bci)

	_parabola_mesh = ImmediateMesh.new()
	_parabola_mat = StandardMaterial3D.new()
	_parabola_mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	_parabola_mat.albedo_color = Color(0.15, 0.92, 1.0)
	var pi := MeshInstance3D.new()
	pi.mesh = _parabola_mesh
	_debug_root.add_child(pi)

	_dot_intercept = _make_dot(0.09, Color(1.0, 0.85, 0.15))
	_dot_contact = _make_dot(0.11, Color(1.0, 0.22, 0.22))
	_dot_l_palm = _make_dot(0.055, Color(0.2, 1.0, 0.35))
	_dot_r_palm = _make_dot(0.055, Color(0.2, 1.0, 0.35))
	_dot_l_boot = _make_dot(0.055, Color(0.35, 0.65, 1.0))
	_dot_r_boot = _make_dot(0.055, Color(0.35, 0.65, 1.0))

	# Real C++ Penalty aiming reticle (matches gpf_actors.gd yellow torus!)
	_arena_reticle = MeshInstance3D.new()
	_arena_reticle.name = "ArenaPenaltyReticle"
	var rm := TorusMesh.new()
	rm.inner_radius = 0.20
	rm.outer_radius = 0.30
	rm.rings = 24
	rm.ring_segments = 8
	_arena_reticle.mesh = rm
	var rmat := StandardMaterial3D.new()
	rmat.albedo_color = Color(1.0, 0.85, 0.15)
	rmat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	rmat.no_depth_test = true
	_arena_reticle.material_override = rmat
	_arena_reticle.visible = false
	_stage.add_child(_arena_reticle)


func _make_dot(radius: float, col: Color) -> MeshInstance3D:
	var mi := MeshInstance3D.new()
	var sp := SphereMesh.new()
	sp.radius = radius
	sp.height = radius * 2.0
	mi.mesh = sp
	var m := StandardMaterial3D.new()
	m.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	m.albedo_color = col
	m.no_depth_test = true
	mi.material_override = m
	_debug_root.add_child(mi)
	return mi


# ---------------------------------------------------------------------------
# Russian UI
# ---------------------------------------------------------------------------

func _panel_style() -> StyleBoxFlat:
	var s := StyleBoxFlat.new()
	s.bg_color = Color(0.06, 0.08, 0.12, 0.86)
	s.border_color = Color(0.26, 0.38, 0.50, 0.75)
	s.set_border_width_all(1)
	s.set_corner_radius_all(6)
	s.set_content_margin_all(9)
	return s


func _btn(txt: String, cb: Callable) -> Button:
	var b := Button.new()
	b.text = txt
	b.focus_mode = Control.FOCUS_NONE
	b.pressed.connect(cb)
	return b


func _chk(txt: String, init_val: bool, cb: Callable) -> CheckBox:
	var c := CheckBox.new()
	c.text = txt
	c.button_pressed = init_val
	c.focus_mode = Control.FOCUS_NONE
	c.toggled.connect(cb)
	return c


func _build_ui() -> void:
	_ui_layer = CanvasLayer.new()
	_ui_layer.layer = 5
	add_child(_ui_layer)

	# Top-center banner
	var top := PanelContainer.new()
	top.add_theme_stylebox_override("panel", _panel_style())
	top.anchor_left = 0.5
	top.anchor_right = 0.5
	top.offset_left = -250
	top.offset_right = 250
	top.offset_top = 10
	top.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_ui_layer.add_child(top)
	_lbl_banner = Label.new()
	_lbl_banner.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_lbl_banner.add_theme_font_size_override("font_size", 15)
	_lbl_banner.add_theme_color_override("font_color", Color(0.98, 0.90, 0.35))
	top.add_child(_lbl_banner)

	# Quick top-center bar: camera toggle + Defender mode toggle + Replay mode toggle
	var top_bar := HBoxContainer.new()
	top_bar.anchor_left = 0.5
	top_bar.anchor_right = 0.5
	top_bar.offset_left = -360
	top_bar.offset_right = 360
	top_bar.offset_top = 48
	top_bar.offset_bottom = 78
	top_bar.add_theme_constant_override("separation", 10)
	_ui_layer.add_child(top_bar)

	_btn_cam_toggle = _btn("Камера: От 3-го лица [Tab / L3]", toggle_camera_view)
	_btn_cam_toggle.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	top_bar.add_child(_btn_cam_toggle)

	_btn_defender_toggle = _btn("Режим: Защитник [G]", toggle_defender_mode)
	_btn_defender_toggle.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	top_bar.add_child(_btn_defender_toggle)

	_btn_replay_toggle = _btn("🎬 Повтор [T]", toggle_replay_mode)
	_btn_replay_toggle.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	top_bar.add_child(_btn_replay_toggle)

	# Floating open-play shot charge bar anchored under the real C++ player's feet
	_charge_bar_bg = ColorRect.new()
	_charge_bar_bg.size = Vector2(92.0, 14.0)
	_charge_bar_bg.color = Color(0.05, 0.07, 0.10, 0.85)
	_charge_bar_bg.visible = false
	_charge_bar_bg.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_ui_layer.add_child(_charge_bar_bg)
	_charge_bar_fill = ColorRect.new()
	_charge_bar_fill.position = Vector2(2.0, 2.0)
	_charge_bar_fill.size = Vector2(0.0, 10.0)
	_charge_bar_fill.color = Color(0.25, 0.92, 0.35)
	_charge_bar_fill.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_charge_bar_bg.add_child(_charge_bar_fill)
	_charge_bar_lbl = Label.new()
	_charge_bar_lbl.position = Vector2(0.0, -16.0)
	_charge_bar_lbl.size = Vector2(92.0, 16.0)
	_charge_bar_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_charge_bar_lbl.add_theme_font_size_override("font_size", 11)
	_charge_bar_lbl.add_theme_color_override("font_color", Color(1.0, 0.95, 0.65))
	_charge_bar_bg.add_child(_charge_bar_lbl)

	# Left scrollable control panel
	var left := PanelContainer.new()
	left.add_theme_stylebox_override("panel", _panel_style())
	left.anchor_bottom = 1.0
	left.offset_left = 12
	left.offset_top = 12
	left.offset_right = 384
	left.offset_bottom = -12
	_ui_layer.add_child(left)

	var scroll := ScrollContainer.new()
	scroll.focus_mode = Control.FOCUS_NONE
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	scroll.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	left.add_child(scroll)

	var v := VBoxContainer.new()
	v.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	v.add_theme_constant_override("separation", 4)
	scroll.add_child(v)

	var hdr := Label.new()
	hdr.text = "KEEPER V2 — ПЕСОЧНИЦА ВРАТАРЯ"
	hdr.add_theme_font_size_override("font_size", 14)
	hdr.add_theme_color_override("font_color", Color(0.45, 0.92, 1.0))
	v.add_child(hdr)

	var hint := Label.new()
	hint.text = "Арена (C++ игрок): ←↑↓→/Геймпад | E/Shift спринт | D удар (держи!) | Q+D чип | C+D кручёный | V выход ГК"
	hint.add_theme_font_size_override("font_size", 10)
	hint.add_theme_color_override("font_color", Color(0.75, 0.82, 0.88))
	hint.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	v.add_child(hint)

	# Scenario Tabs
	var row_tabs := HBoxContainer.new()
	var tab_names: Array[String] = ["Пенальти", "С игры", "Навесы", "Арена 1v1"]
	for i in 4:
		var tid: int = i
		var b := _btn(tab_names[tid], func() -> void: _select_mode_tab(tid))
		b.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		_tab_buttons.append(b)
		row_tabs.add_child(b)
	v.add_child(row_tabs)

	# Tab 0: Penalties
	var t0 := VBoxContainer.new()
	t0.add_theme_constant_override("separation", 3)
	var r_p1 := HBoxContainer.new()
	r_p1.add_child(_btn("Низ-Л", func() -> void: fire_penalty_zone_target(2.85, 0.25, "Пенальти Низ-Л")))
	r_p1.add_child(_btn("Сред-Л", func() -> void: fire_penalty_zone_target(2.65, 1.10, "Пенальти Сред-Л")))
	r_p1.add_child(_btn("Верх-Л", func() -> void: fire_penalty_zone_target(2.55, 2.02, "Пенальти Верх-Л")))
	t0.add_child(r_p1)

	var r_p2 := HBoxContainer.new()
	r_p2.add_child(_btn("Низ-П", func() -> void: fire_penalty_zone_target(-2.85, 0.25, "Пенальти Низ-П")))
	r_p2.add_child(_btn("Сред-П", func() -> void: fire_penalty_zone_target(-2.65, 1.10, "Пенальти Сред-П")))
	r_p2.add_child(_btn("Верх-П", func() -> void: fire_penalty_zone_target(-2.55, 2.02, "Пенальти Верх-П")))
	t0.add_child(r_p2)

	var r_p3 := HBoxContainer.new()
	r_p3.add_child(_btn("Центр-низ", func() -> void: fire_penalty_zone_target(0.15, 0.25, "Центр низом")))
	r_p3.add_child(_btn("Центр-верх", func() -> void: fire_penalty_zone_target(-0.10, 1.55, "Центр верхом")))
	r_p3.add_child(_btn("Случайный", fire_random_penalty))
	t0.add_child(r_p3)

	_chk_auto = _chk("Авто-серия пенальти", _auto_series, func(on: bool) -> void:
		_auto_series = on
		_auto_cooldown = 0.3
	)
	t0.add_child(_chk_auto)

	_lbl_pen_zone = Label.new()
	_lbl_pen_zone.text = "Решение ГК на пенальти: " + ZONE_LABELS[penalty_zone_mode]
	_lbl_pen_zone.add_theme_font_size_override("font_size", 11)
	t0.add_child(_lbl_pen_zone)

	var r_pz1 := HBoxContainer.new()
	for z_id in [-3, -2, -1, 6]:
		var zid: int = z_id
		r_pz1.add_child(_btn(ZONE_LABELS[zid], func() -> void:
			penalty_zone_mode = zid
			_lbl_pen_zone.text = "Решение ГК на пенальти: " + ZONE_LABELS[penalty_zone_mode]
		))
	t0.add_child(r_pz1)

	var r_pz2 := HBoxContainer.new()
	for z_id in [0, 1, 2, 3, 4, 5]:
		var zid: int = z_id
		r_pz2.add_child(_btn(ZONE_LABELS[zid], func() -> void:
			penalty_zone_mode = zid
			_lbl_pen_zone.text = "Решение ГК на пенальти: " + ZONE_LABELS[penalty_zone_mode]
		))
	t0.add_child(r_pz2)
	v.add_child(t0)
	_tab_containers.append(t0)

	# Tab 1: Open-Play Shots (2-stage interactive placement + shooting + presets)
	var t1 := VBoxContainer.new()
	t1.add_theme_constant_override("separation", 3)
	_lbl_open_stage = Label.new()
	_lbl_open_stage.add_theme_font_size_override("font_size", 11)
	_lbl_open_stage.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	t1.add_child(_lbl_open_stage)
	t1.add_child(_btn("Этап 1: Выставить мяч (←↑↓→)", func() -> void: enter_open_play_place_stage(false)))
	t1.add_child(HSeparator.new())
	t1.add_child(_btn("Дальний в девятку (20м)", func() -> void:
		fire_shot_to_target(Vector3(-2.5, -19.5, BALL_RADIUS), Vector3(2.95, GOAL_LINE_Y, 2.08), 29.0, "Дальний в девятку")
	))
	t1.add_child(_btn("В упор низом под ногу (7м — сейв ногой)", func() -> void:
		fire_shot_to_target(Vector3(0.4, -6.8, BALL_RADIUS), Vector3(0.88, GOAL_LINE_Y, 0.22), 23.0, "В упор под ногу")
	))
	t1.add_child(_btn("С фланга слева → ближний (с приставным шагом)", func() -> void:
		fire_shot_to_target(Vector3(9.5, -11.5, BALL_RADIUS), Vector3(2.55, GOAL_LINE_Y, 0.95), 25.0, "Фланг → ближний", 0.75)
	))
	t1.add_child(_btn("С фланга справа → дальний угол (с шагом)", func() -> void:
		fire_shot_to_target(Vector3(-9.5, -13.0, BALL_RADIUS), Vector3(2.85, GOAL_LINE_Y, 1.35), 27.0, "Фланг → дальний", 0.75)
	))
	t1.add_child(_btn("Компактный завал (11м, ближний низ)", func() -> void:
		fire_shot_to_target(Vector3(0.0, -10.5, BALL_RADIUS), Vector3(-1.25, GOAL_LINE_Y, 0.35), 24.0, "Компактный завал")
	))
	t1.add_child(_btn("Парашютик издалека (19м — отход спиной + ловля)", func() -> void:
		fire_shot_to_target(Vector3(0.0, -18.5, BALL_RADIUS), Vector3(0.35, GOAL_LINE_Y, 2.15), 16.0, "Парашютик (19м)", 0.0, 0.0, 4.4)
	))
	t1.add_child(_btn("Парашютик с 12м за шиворот (чип в угол)", func() -> void:
		fire_shot_to_target(Vector3(1.8, -11.5, BALL_RADIUS), Vector3(-2.55, GOAL_LINE_Y, 2.24), 15.0, "Чип за шиворот (12м)", 0.0, 0.0, 3.65)
	))
	t1.add_child(_btn("Кручёный в дальнюю девятку (20м, +52 рад/с)", func() -> void:
		fire_shot_to_target(Vector3(7.5, -18.5, BALL_RADIUS), Vector3(-3.15, GOAL_LINE_Y, 2.12), 29.0, "Кручёный → девятка", 0.0, 52.0, 0.0)
	))
	t1.add_child(_btn("Кручёный внешней стороной (19м, -48 рад/с)", func() -> void:
		fire_shot_to_target(Vector3(-6.5, -17.5, BALL_RADIUS), Vector3(3.10, GOAL_LINE_Y, 1.98), 29.5, "Кручёный шведкой", 0.0, -48.0, 0.0)
	))
	t1.add_child(_chk("ЛКМ бьёт парашютиком (чип под перекладину)", shot_lob_mode, func(on: bool) -> void: shot_lob_mode = on))
	_chk_orbit_demo = _chk("Двигать мяч (тест приставного шага)", _orbit_ball_demo, func(on: bool) -> void:
		_orbit_ball_demo = on
	)
	t1.add_child(_chk_orbit_demo)
	v.add_child(t1)
	_tab_containers.append(t1)

	# Tab 2: Crosses
	var t2 := VBoxContainer.new()
	t2.add_theme_constant_override("separation", 3)
	t2.add_child(_btn("Навес справа в центр вратарской (выход)", func() -> void:
		fire_cross(Vector3(-14.0, -7.5, BALL_RADIUS), Vector3(0.4, GOAL_LINE_Y - 3.8, 2.05), 4.2, "Навес (выход)")
	))
	t2.add_child(_btn("Навес слева на ближнюю (выход)", func() -> void:
		fire_cross(Vector3(13.0, -6.0, BALL_RADIUS), Vector3(1.8, GOAL_LINE_Y - 3.2, 2.10), 3.8, "Навес ближняя")
	))
	t2.add_child(_btn("Дальний высокий навес (остаётся на линии)", func() -> void:
		fire_cross(Vector3(-16.0, -11.0, BALL_RADIUS), Vector3(3.5, GOAL_LINE_Y - 10.5, 2.10), 5.6, "Дальний навес")
	))
	v.add_child(t2)
	_tab_containers.append(t2)

	# Tab 3: FIFA-style Arena 1v1 (REAL C++ GameplayFootball player + ball vs Keeper v2!)
	var t3 := VBoxContainer.new()
	t3.add_theme_constant_override("separation", 4)
	_lbl_arena_info = Label.new()
	_lbl_arena_info.add_theme_font_size_override("font_size", 12)
	t3.add_child(_lbl_arena_info)

	_lbl_arena_help = Label.new()
	_lbl_arena_help.add_theme_font_size_override("font_size", 11)
	_lbl_arena_help.add_theme_color_override("font_color", Color(0.84, 0.90, 0.96))
	_lbl_arena_help.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	t3.add_child(_lbl_arena_help)

	_row_striker_starts = HBoxContainer.new()
	_row_striker_starts.add_child(_btn("Центр 21м", func() -> void: reset_arena_run(Vector3(0.0, -21.5, 0.0))))
	_row_striker_starts.add_child(_btn("Выход 15м", func() -> void: reset_arena_run(Vector3(0.5, -15.0, 0.0))))
	_row_striker_starts.add_child(_btn("Фланг Л", func() -> void: reset_arena_run(Vector3(-11.0, -17.5, 0.0))))
	_row_striker_starts.add_child(_btn("Фланг П", func() -> void: reset_arena_run(Vector3(11.0, -17.5, 0.0))))
	t3.add_child(_row_striker_starts)

	_row_defender_starts = HBoxContainer.new()
	_row_defender_starts.add_child(_btn("Дуэль Центр", func() -> void: reset_defender_duel("center")))
	_row_defender_starts.add_child(_btn("Ближе 25м", func() -> void: reset_defender_duel("close")))
	_row_defender_starts.add_child(_btn("Фланг Л", func() -> void: reset_defender_duel("left_flank")))
	_row_defender_starts.add_child(_btn("Фланг П", func() -> void: reset_defender_duel("right_flank")))
	_row_defender_starts.visible = false
	t3.add_child(_row_defender_starts)
	_update_defender_mode_ui()

	var r_a_chip := HBoxContainer.new()
	r_a_chip.add_child(_btn("Чип-тест: Прямой", func() -> void: start_arena_chip_demo("straight")))
	r_a_chip.add_child(_btn("Чип: Прав.фланг", func() -> void: start_arena_chip_demo("right_flank")))
	r_a_chip.add_child(_btn("Чип: Лев.фланг", func() -> void: start_arena_chip_demo("left_flank")))
	t3.add_child(r_a_chip)

	var r_a_sp := HBoxContainer.new()
	r_a_sp.add_child(_btn("Пенальти (P)", start_arena_penalty))
	r_a_sp.add_child(_btn("Штрафной (F)", func() -> void: start_arena_free_kick()))
	r_a_sp.add_child(_btn("Угловой (K)", func() -> void: start_arena_corner()))
	t3.add_child(r_a_sp)

	var r_a_sp2 := HBoxContainer.new()
	_btn_arena_foot = _btn("Нога: Правая (L)", toggle_arena_player_foot)
	r_a_sp2.add_child(_btn_arena_foot)
	_btn_arena_pen_mode = _btn("ГК на P: " + String(ZONE_LABELS.get(arena_pen_gk_mode, "?")), _cycle_arena_pen_gk_mode)
	r_a_sp2.add_child(_btn_arena_pen_mode)
	t3.add_child(r_a_sp2)

	var r_a_cams := HBoxContainer.new()
	r_a_cams.add_child(_btn("5: От 3-го лица", func() -> void: _set_arena_cam_mode(0)))
	r_a_cams.add_child(_btn("6: Трансляция", func() -> void: _set_arena_cam_mode(1)))
	t3.add_child(r_a_cams)
	_btn_arena_cam_toggle = _btn("Вид: 3-е лицо → Трансляция (Tab)", toggle_camera_view)
	t3.add_child(_btn_arena_cam_toggle)

	t3.add_child(_chk("Авто-выход вратаря 1 на 1 при сближении", arena_auto_rush, func(on: bool) -> void: arena_auto_rush = on))
	_lbl_rush_dist = Label.new()
	_lbl_rush_dist.text = "Дистанция авто-выхода вратаря = %.1f м" % arena_rush_dist
	_lbl_rush_dist.add_theme_font_size_override("font_size", 11)
	t3.add_child(_lbl_rush_dist)
	var sld_rd := HSlider.new()
	sld_rd.min_value = 6.0; sld_rd.max_value = 22.0; sld_rd.step = 0.5; sld_rd.value = arena_rush_dist
	sld_rd.focus_mode = Control.FOCUS_NONE
	sld_rd.value_changed.connect(func(val: float) -> void:
		arena_rush_dist = val
		_lbl_rush_dist.text = "Дистанция авто-выхода вратаря = %.1f м" % val
	)
	t3.add_child(sld_rd)

	_chk_arena_cam = _chk("Камера Арены за спиной игрока (стрелки вперёд=ворота)", arena_cam_mode == 0, func(on: bool) -> void:
		_set_arena_cam_mode(0 if on else 1)
	)
	t3.add_child(_chk_arena_cam)
	t3.add_child(_chk("Авто-сброс после гола/промаха (сейвы продолжают игру!)", arena_auto_reset, func(on: bool) -> void: arena_auto_reset = on))
	v.add_child(t3)
	_tab_containers.append(t3)

	v.add_child(HSeparator.new())

	# Playback & Camera
	var row_pb := HBoxContainer.new()
	row_pb.add_child(_btn("Повтор (R)", _repeat_last_shot))
	row_pb.add_child(_btn("В центр (C)", _reset_for_mode))
	_btn_pause = _btn("Пауза", _toggle_pause)
	row_pb.add_child(_btn_pause)
	row_pb.add_child(_btn("+10мс", func() -> void:
		if not paused: _toggle_pause()
		step_sim(SIM_DT)
	))
	v.add_child(row_pb)

	var row_sp := HBoxContainer.new()
	var lb_t := Label.new()
	lb_t.text = "Темп:"
	row_sp.add_child(lb_t)
	for s in [1.0, 0.5, 0.25, 0.1]:
		var sv: float = s
		row_sp.add_child(_btn(str(sv) + "x", func() -> void: sim_time_scale = sv))
	v.add_child(row_sp)

	var row_cam := HBoxContainer.new()
	for i in 4:
		var ci: int = i
		row_cam.add_child(_btn("%d:%s" % [ci + 1, CAM_PRESETS[ci]["name"]], func() -> void:
			arena_cam_mode = 2
			arena_cam_follow = false
			if _chk_arena_cam != null: _chk_arena_cam.button_pressed = false
			_apply_cam_preset(ci)
		))
	row_cam.add_child(_btn("5:3-е лицо", func() -> void:
		if mode_tab == 3:
			_set_arena_cam_mode(0)
		else:
			_apply_cam_preset(0)
	))
	row_cam.add_child(_btn("6:Трансл.", func() -> void:
		if mode_tab == 3:
			_set_arena_cam_mode(1)
		else:
			_apply_cam_preset(4)
	))
	v.add_child(row_cam)

	v.add_child(HSeparator.new())

	# Physics & IK Sliders / Switches
	_lbl_skill = Label.new()
	_lbl_skill.text = "Навык вратаря = %.2f" % gk_skill
	_lbl_skill.add_theme_font_size_override("font_size", 11)
	v.add_child(_lbl_skill)
	var sld_sk := HSlider.new()
	sld_sk.min_value = 0.20; sld_sk.max_value = 1.0; sld_sk.step = 0.05; sld_sk.value = gk_skill
	sld_sk.focus_mode = Control.FOCUS_NONE
	sld_sk.value_changed.connect(func(val: float) -> void:
		gk_skill = val
		_lbl_skill.text = "Навык вратаря = %.2f" % gk_skill
	)
	v.add_child(sld_sk)

	_lbl_speed = Label.new()
	_lbl_speed.text = "Скорость удара = %.1f м/с" % shot_speed_mps
	_lbl_speed.add_theme_font_size_override("font_size", 11)
	v.add_child(_lbl_speed)
	var sld_sp := HSlider.new()
	sld_sp.min_value = 14.0; sld_sp.max_value = 34.0; sld_sp.step = 0.5; sld_sp.value = shot_speed_mps
	sld_sp.focus_mode = Control.FOCUS_NONE
	sld_sp.value_changed.connect(func(val: float) -> void:
		shot_speed_mps = val
		_lbl_speed.text = "Скорость удара = %.1f м/с" % shot_speed_mps
	)
	v.add_child(sld_sp)

	_lbl_curl = Label.new()
	_lbl_curl.text = "Подкрутка Магнуса = %+.0f рад/с (0 = прямой)" % shot_curl_rad_s
	_lbl_curl.add_theme_font_size_override("font_size", 11)
	v.add_child(_lbl_curl)
	var sld_curl := HSlider.new()
	sld_curl.min_value = -60.0; sld_curl.max_value = 60.0; sld_curl.step = 2.0; sld_curl.value = shot_curl_rad_s
	sld_curl.focus_mode = Control.FOCUS_NONE
	sld_curl.value_changed.connect(func(val: float) -> void:
		shot_curl_rad_s = val
		_lbl_curl.text = "Подкрутка Магнуса = %+.0f рад/с (0 = прямой)" % shot_curl_rad_s
	)
	v.add_child(sld_curl)

	_lbl_fric = Label.new()
	_lbl_fric.text = "Трение газона при падении = %.1f м/с²" % motor.grass_friction
	_lbl_fric.add_theme_font_size_override("font_size", 11)
	v.add_child(_lbl_fric)
	var sld_fr := HSlider.new()
	sld_fr.min_value = 4.0; sld_fr.max_value = 15.0; sld_fr.step = 0.5; sld_fr.value = motor.grass_friction
	sld_fr.focus_mode = Control.FOCUS_NONE
	sld_fr.value_changed.connect(func(val: float) -> void:
		motor.grass_friction = val
		_lbl_fric.text = "Трение газона при падении = %.1f м/с²" % val
	)
	v.add_child(sld_fr)

	v.add_child(_chk("Сбрасывать ГК в центр перед ударом", reset_keeper_before_shot, func(on: bool) -> void: reset_keeper_before_shot = on))
	v.add_child(_chk("Баллистика / Motion Warping (парабола)", motor.motion_warp_enabled, func(on: bool) -> void: motor.motion_warp_enabled = on))
	v.add_child(_chk("Тайм-варпинг под время подлёта мяча", motor.time_warp_enabled, func(on: bool) -> void: motor.time_warp_enabled = on))
	v.add_child(_chk("Наклон корпуса вверх для «девяток»", motor.body_pitch_adapt_enabled, func(on: bool) -> void: motor.body_pitch_adapt_enabled = on))
	v.add_child(_chk("Arm IK + кисти (3-зонный)", ik.enable_arm_ik, func(on: bool) -> void: ik.enable_arm_ik = on))
	v.add_child(_chk("Foot Save IK (в полёте и стоя)", ik.enable_foot_ik, func(on: bool) -> void: ik.enable_foot_ik = on))
	v.add_child(_chk("Взгляд головой за мячом", ik.enable_head_look, func(on: bool) -> void: ik.enable_head_look = on))
	v.add_child(_chk("Рефлекс-блок ногой в упор", allow_foot_block, func(on: bool) -> void: allow_foot_block = on))
	v.add_child(_chk("Верхние прыжки: GPF 090_high (A/B)", use_gpf_high_dive, func(on: bool) -> void: use_gpf_high_dive = on))
	v.add_child(_chk("Показать 3D параболу и точки IK", show_debug_3d, func(on: bool) -> void: show_debug_3d = on))

	# Right telemetry panel
	var right := PanelContainer.new()
	right.add_theme_stylebox_override("panel", _panel_style())
	right.anchor_left = 1.0
	right.anchor_right = 1.0
	right.offset_left = -430
	right.offset_right = -12
	right.offset_top = 12
	_ui_layer.add_child(right)

	var rv := VBoxContainer.new()
	rv.add_theme_constant_override("separation", 5)
	right.add_child(rv)

	_lbl_telemetry = Label.new()
	_lbl_telemetry.add_theme_font_size_override("font_size", 12)
	rv.add_child(_lbl_telemetry)

	rv.add_child(HSeparator.new())

	_lbl_history = Label.new()
	_lbl_history.add_theme_font_size_override("font_size", 11)
	_lbl_history.add_theme_color_override("font_color", Color(0.82, 0.92, 0.85))
	rv.add_child(_lbl_history)

	_build_replay_ui()


# ---------------------------------------------------------------------------
# Deterministic 100 Hz Point-Cache Replay Recorder & Scrubber (Lab)
# ---------------------------------------------------------------------------

func _build_replay_ui() -> void:
	_replay_panel = PanelContainer.new()
	_replay_panel.add_theme_stylebox_override("panel", _panel_style())
	_replay_panel.anchor_left = 0.5
	_replay_panel.anchor_right = 0.5
	_replay_panel.anchor_top = 1.0
	_replay_panel.anchor_bottom = 1.0
	_replay_panel.offset_left = -380
	_replay_panel.offset_right = 380
	_replay_panel.offset_top = -126
	_replay_panel.offset_bottom = -12
	_replay_panel.visible = false
	_ui_layer.add_child(_replay_panel)

	var rv := VBoxContainer.new()
	rv.add_theme_constant_override("separation", 5)
	_replay_panel.add_child(rv)

	_replay_lbl_time = Label.new()
	_replay_lbl_time.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_replay_lbl_time.add_theme_font_size_override("font_size", 13)
	_replay_lbl_time.add_theme_color_override("font_color", Color(0.98, 0.90, 0.35))
	rv.add_child(_replay_lbl_time)

	_replay_slider = HSlider.new()
	_replay_slider.min_value = 0.0
	_replay_slider.max_value = 1.0
	_replay_slider.step = 1.0
	_replay_slider.focus_mode = Control.FOCUS_NONE
	_replay_slider.value_changed.connect(func(val: float) -> void:
		if _replay_scrub_guard:
			return
		replay_playing = false
		replay_time_idx = clampf(val, 0.0, float(maxi(0, _replay_frames.size() - 1)))
		_render_replay_frame(replay_time_idx)
		_update_replay_ui()
	)
	rv.add_child(_replay_slider)

	var row_ctl := HBoxContainer.new()
	row_ctl.add_theme_constant_override("separation", 4)
	row_ctl.add_child(_btn("⏮ -10", func() -> void: _step_replay_frames(-10)))
	row_ctl.add_child(_btn("◀ -1", func() -> void: _step_replay_frames(-1)))
	_replay_btn_play = _btn("▶ Пуск [Space]", func() -> void:
		replay_playing = not replay_playing
		if replay_playing and replay_time_idx >= float(maxi(0, _replay_frames.size() - 1)):
			replay_time_idx = 0.0
		_update_replay_ui()
	)
	_replay_btn_play.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	row_ctl.add_child(_replay_btn_play)
	row_ctl.add_child(_btn("▶ +1", func() -> void: _step_replay_frames(1)))
	row_ctl.add_child(_btn("⏭ +10", func() -> void: _step_replay_frames(10)))
	for sp in [0.1, 0.25, 0.5, 1.0]:
		var sv: float = sp
		row_ctl.add_child(_btn(str(sv) + "x", func() -> void:
			replay_speed = sv
			_update_replay_ui()
		))
	row_ctl.add_child(_btn("Выход [T]", exit_replay_mode))
	rv.add_child(row_ctl)

	var hint_r := Label.new()
	hint_r.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	hint_r.text = "Камера свободна: ПКМ — вращать, Колесо — зум, 1–4 — ракурсы (3: Сбоку, 4: За воротами)"
	hint_r.add_theme_font_size_override("font_size", 11)
	hint_r.add_theme_color_override("font_color", Color(0.75, 0.85, 0.92))
	rv.add_child(hint_r)


func _record_replay_frame() -> void:
	if replay_mode or _last_ik_out.is_empty():
		return
	var net_data := _fetch_lab_net_mesh_data()
	var att_pose: Dictionary = {}
	var def_pose: Dictionary = {}
	if mode_tab == 3:
		if arena_defender_mode:
			def_pose = _arena_cpp_pose
			att_pose = _arena_opp_pose
		else:
			att_pose = _arena_cpp_pose
	var wall_copy: Array = []
	for wp in _arena_wall_poses:
		wall_copy.append(wp)
	var frame := {
		"ball_pos": ball_pos,
		"ball_rot": _ball_roll_rot,
		"ball_held": ball_held,
		"keeper_pose": _last_ik_out.get("pose", {}),
		"keeper_ik": _last_ik_out,
		"att_pose": att_pose,
		"def_pose": def_pose,
		"att_pos": arena_att_pos,
		"def_pos": arena_def_pos,
		"wall_poses": wall_copy,
		"net_pts": net_data.get("pts", PackedVector3Array()),
		"net_norms": net_data.get("norms", PackedVector3Array()),
		"net_max_disp": float(net_data.get("max_disp", 0.0)),
		"is_arena": (mode_tab == 3),
		"is_defender": arena_defender_mode,
	}
	_replay_ring.append(frame)
	if _replay_ring.size() > REPLAY_MAX_FRAMES:
		_replay_ring.pop_front()


func toggle_replay_mode() -> void:
	if replay_mode:
		exit_replay_mode()
	else:
		enter_replay_mode()


func enter_replay_mode() -> void:
	if replay_mode:
		return
	# Prefer live rolling buffer if it has frames (or a net impact); fallback to saved pre-reset clip!
	var source: Array[Dictionary] = _replay_ring
	var ring_has_impact := false
	for fr in _replay_ring:
		if float(fr.get("net_max_disp", 0.0)) >= 0.05:
			ring_has_impact = true
			break
	if (source.size() < 15 or not ring_has_impact) and _replay_saved.size() >= 15:
		var saved_has_impact := false
		for fr in _replay_saved:
			if float(fr.get("net_max_disp", 0.0)) >= 0.05:
				saved_has_impact = true
				break
		if saved_has_impact or source.size() < 15:
			source = _replay_saved
	if source.is_empty():
		shot_outcome_text = "Повтор: буфер пуст (сначала сделай удар!)"
		return

	_replay_frames = source.duplicate()
	_replay_live_backup = {
		"cam_pos": _camera.global_position if _camera != null else Vector3.ZERO,
		"cam_basis": _camera.global_transform.basis if _camera != null else Basis.IDENTITY,
		"cam_fov": _camera.fov if _camera != null else 44.0,
		"net_pts": _dyn_net_last_pts,
		"net_norms": _dyn_net_last_norms,
	}
	_release_arena_inputs()
	replay_mode = true
	replay_playing = true
	replay_speed = 0.25

	# Auto-locate first net impact and start 0.55 s earlier so the shot -> net bulge plays immediately!
	var start_idx := 0
	for i in _replay_frames.size():
		if float(_replay_frames[i].get("net_max_disp", 0.0)) >= 0.06:
			start_idx = maxi(0, i - 55)
			break
	replay_time_idx = float(start_idx)

	# Switch to clean free-orbit camera framed on the goal mouth so user can inspect the net immediately.
	if mode_tab == 3 and arena_cam_mode != 2:
		_cam_pivot = Vector3(0.0, 1.25, 0.55)
		_cam_yaw = 0.35
		_cam_pitch = 0.14
		_cam_dist = 8.8
		_update_camera()

	if _replay_panel != null:
		_replay_panel.visible = true
	if _btn_replay_toggle != null:
		_btn_replay_toggle.text = "Закрыть повтор [T]"
	if _replay_slider != null:
		_replay_scrub_guard = true
		_replay_slider.min_value = 0.0
		_replay_slider.max_value = float(maxi(1, _replay_frames.size() - 1))
		_replay_slider.value = replay_time_idx
		_replay_scrub_guard = false
	_render_replay_frame(replay_time_idx)
	_update_replay_ui()


func exit_replay_mode() -> void:
	if not replay_mode:
		return
	replay_mode = false
	replay_playing = false
	if _replay_panel != null:
		_replay_panel.visible = false
	if _btn_replay_toggle != null:
		_btn_replay_toggle.text = "🎬 Повтор [T]"
	if _camera != null and not _replay_live_backup.is_empty():
		_camera.global_transform = Transform3D(_replay_live_backup["cam_basis"], _replay_live_backup["cam_pos"])
		_camera.fov = float(_replay_live_backup["cam_fov"])
	if _replay_live_backup.has("net_pts"):
		var b_pts: PackedVector3Array = _replay_live_backup["net_pts"]
		var b_norms: PackedVector3Array = _replay_live_backup["net_norms"]
		if not b_pts.is_empty():
			_dyn_net_last_pts = PackedVector3Array()
			_upload_goal_net_mesh(b_pts, b_norms)
	_render_frame(1.0)


func _step_replay_frames(delta_frames: int) -> void:
	if not replay_mode or _replay_frames.is_empty():
		return
	replay_playing = false
	replay_time_idx = clampf(round(replay_time_idx) + float(delta_frames), 0.0, float(_replay_frames.size() - 1))
	_render_replay_frame(replay_time_idx)
	_update_replay_ui()


func _update_replay_ui() -> void:
	if not replay_mode or _replay_frames.is_empty():
		return
	var total := _replay_frames.size()
	var idx := clampi(int(round(replay_time_idx)), 0, total - 1)
	var disp_cm := float(_replay_frames[idx].get("net_max_disp", 0.0)) * 100.0
	if _replay_lbl_time != null:
		_replay_lbl_time.text = "Кадр %d / %d  (%.2f с / %.2f с)  |  Скорость: %.2fx  |  Смещение сетки: %.1f см" % [
			idx, total - 1, float(idx) * SIM_DT, float(total - 1) * SIM_DT, replay_speed, disp_cm
		]
	if _replay_slider != null:
		_replay_scrub_guard = true
		_replay_slider.value = float(idx)
		_replay_scrub_guard = false
	if _replay_btn_play != null:
		_replay_btn_play.text = "⏸ Пауза [Space]" if replay_playing else "▶ Пуск [Space]"


func _render_replay_frame(f_idx: float) -> void:
	if _replay_frames.is_empty():
		return
	var last_i := _replay_frames.size() - 1
	var clamped := clampf(f_idx, 0.0, float(last_i))
	var i0 := clampi(int(floor(clamped)), 0, last_i)
	var i1 := mini(i0 + 1, last_i)
	var alpha := clamped - float(i0)
	var fr0: Dictionary = _replay_frames[i0]
	var fr1: Dictionary = _replay_frames[i1]

	# 1. Exact (or smoothly interpolated) goal net vertices from point cache!
	var pts0: PackedVector3Array = fr0.get("net_pts", PackedVector3Array())
	var norms0: PackedVector3Array = fr0.get("net_norms", PackedVector3Array())
	if not pts0.is_empty():
		if alpha > 0.001 and i1 != i0:
			var pts1: PackedVector3Array = fr1.get("net_pts", PackedVector3Array())
			var norms1: PackedVector3Array = fr1.get("net_norms", PackedVector3Array())
			if pts1.size() == pts0.size():
				var interp_pts := PackedVector3Array()
				var interp_norms := PackedVector3Array()
				interp_pts.resize(pts0.size())
				var has_n := (norms0.size() == pts0.size() and norms1.size() == pts0.size())
				if has_n:
					interp_norms.resize(pts0.size())
				for k in pts0.size():
					interp_pts[k] = pts0[k].lerp(pts1[k], alpha)
					if has_n:
						interp_norms[k] = norms0[k].lerp(norms1[k], alpha).normalized()
				_upload_goal_net_mesh(interp_pts, interp_norms)
			else:
				_upload_goal_net_mesh(pts0, norms0)
		else:
			_upload_goal_net_mesh(pts0, norms0)

	# 2. Ball transform
	if _ball_node != null:
		var bp0: Vector3 = fr0.get("ball_pos", Vector3.ZERO)
		var bp1: Vector3 = fr1.get("ball_pos", bp0)
		var br0: Quaternion = fr0.get("ball_rot", Quaternion.IDENTITY)
		var br1: Quaternion = fr1.get("ball_rot", br0)
		var use_lerp := (alpha > 0.001 and bp0.distance_squared_to(bp1) < 4.0)
		_ball_node.position = bp0.lerp(bp1, alpha) if use_lerp else bp0
		_ball_node.quaternion = br0.slerp(br1, alpha) if use_lerp else br0

	# 3. Keeper skeleton
	if _skeleton != null:
		var kp0: Dictionary = fr0.get("keeper_pose", {})
		var kp1: Dictionary = fr1.get("keeper_pose", {})
		var use_k_lerp := (alpha > 0.001 and not kp0.is_empty() and not kp1.is_empty())
		for bone_name in GpfAnimClip.BONE_NAMES:
			var bidx: int = _bone_indices.get(bone_name, -1)
			if bidx < 0 or not kp0.has(bone_name):
				continue
			var e0: Dictionary = kp0[bone_name]
			var bp: Vector3 = e0["pos"]
			var br: Quaternion = e0["rot"]
			if use_k_lerp and kp1.has(bone_name):
				var e1: Dictionary = kp1[bone_name]
				bp = bp.lerp(e1["pos"], alpha)
				br = br.slerp(e1["rot"], alpha)
			_skeleton.set_bone_pose_position(bidx, bp)
			_skeleton.set_bone_pose_rotation(bidx, br)
		var kik: Dictionary = fr0.get("keeper_ik", {})
		if not kik.is_empty():
			ik.apply_wrists_to_skeleton(_skeleton, kik, _ball_node.position if _ball_node != null else Vector3.ZERO, bool(fr0.get("ball_held", false)))

	# 4. Arena attacker / defender / wall rigs
	var is_a := bool(fr0.get("is_arena", false))
	var is_d := bool(fr0.get("is_defender", false))
	if is_a:
		var ap0: Dictionary = fr0.get("att_pose", {})
		var ap1: Dictionary = fr1.get("att_pose", {})
		if _attacker_skeleton != null and not ap0.is_empty():
			_apply_cpp_pose_to_skeleton(_attacker_skeleton, _att_bone_indices, ap1 if not ap1.is_empty() else ap0, ap0, alpha)
		if is_d:
			var dp0: Dictionary = fr0.get("def_pose", {})
			var dp1: Dictionary = fr1.get("def_pose", {})
			if _defender_skeleton != null and not dp0.is_empty():
				_apply_cpp_pose_to_skeleton(_defender_skeleton, _def_bone_indices, dp1 if not dp1.is_empty() else dp0, dp0, alpha)
		var w0: Array = fr0.get("wall_poses", [])
		var w1: Array = fr1.get("wall_poses", [])
		for wi in _wall_rigs.size():
			var wr: Dictionary = _wall_rigs[wi]
			var wroot := wr.get("root") as Node3D
			var wskel := wr.get("skeleton") as Skeleton3D
			var widx: Dictionary = wr.get("bone_indices", {})
			var show_w := (wi < w0.size() and not (w0[wi] as Dictionary).is_empty())
			if wroot != null:
				wroot.visible = show_w
			if show_w and wskel != null:
				var next_w: Dictionary = w1[wi] if wi < w1.size() else w0[wi]
				_apply_cpp_pose_to_skeleton(wskel, widx, next_w, w0[wi], alpha)
		if _attacker_ring != null:
			var arp: Vector3 = fr0.get("att_pos", Vector3.ZERO)
			_attacker_ring.position = Vector3(arp.x, arp.y, 0.015)

	if _charge_bar_bg != null:
		_charge_bar_bg.visible = false
	if _arena_reticle != null:
		_arena_reticle.visible = false
