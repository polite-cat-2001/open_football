extends Node3D
# C++ Keeper Arena & Slow-Mo Contact Inspector (scenes/lab/cpp_keeper_arena.tscn).
# Runs the REAL C++ GDExtension engine (GpfRuntimeNode + C++ KeeperV2Controller + C++ KeeperV2Ik)
# with the exact match renderer (GpfActors + GpfEnvironment + GpfGoalNets) so every single frame
# is 1:1 identical to the live 3D game.
#
# Modes (Tab):
#   0 = 1v1 Playable Arena (human striker vs real C++ KeeperV2 on +X goal, gamepad or keyboard)
#   1 = Shot Cannon Lab (repeatable 1..7 shot presets + R replay at the C++ KeeperV2)
#
# Debug / Inspection:
#   Space       = Pause / Resume
#   . / Right   = Step exactly +1 C++ tick (10 ms) while paused
#   [ / ]       = Slower / Faster time scale (0.05x, 0.10x, 0.25x, 0.50x, 1.00x)
#   A           = Toggle Auto Slow-Mo (drops to 0.15x right before ball contact!)
#   V           = Toggle 3D IK markers (left/right palms, ikTarget, interceptPos)
#   C           = Cycle camera preset (Behind Striker / GK Close-Up / Goal-Line Side / Behind Net / Broadcast)
#   RMB + Wheel = Free orbit / zoom around keeper or striker
#   R           = Reset 1v1 duel OR replay last cannon shot
#   1..7        = Fire shot preset immediately (switches to Shot Cannon mode)

const RUNTIME_SCENE := preload("res://scenes/gpf_runtime.tscn")
const MATCH_FIXTURE := preload("res://tests/match_package_fixture.gd")
const SIM_DT := 0.01
const TIME_SCALES := [0.05, 0.10, 0.25, 0.50, 1.00]

const GK_STATE_NAMES := {
	0: "SET_STANCE",
	1: "SHUFFLE",
	2: "REACT_WAIT",
	3: "PUSH_OFF",
	4: "AIRBORNE",
	5: "LANDING_SKID",
	6: "RECOVER",
	7: "HOLDING_BALL",
	8: "JOG",
	9: "APPROACH",
	10: "DISTRIBUTE",
}

const ARCH_NAMES := {
	0: "NONE",
	1: "STAND_WATCH",
	2: "SET_CATCH_LOW",
	3: "SET_CATCH_MID",
	4: "SET_CATCH_HEAD",
	5: "SET_CATCH_TOP",
	6: "REFLEX_FOOT",
	7: "COLLAPSE_SAVE",
	8: "POWER_DIVE_LOW",
	9: "POWER_DIVE_MID",
	10: "POWER_DIVE_HIGH",
	11: "TIP_OVER",
	12: "CROSS_CLAIM",
	13: "PARRY_CLOSE",
	14: "RUSH_SMOTHER",
}

const STANDING_CATCH_CLIPS := {
	"mixamo_catch_scoop.anim": 68,
	"mixamo_catch_middle.anim": 28,
	"mixamo_catch_head.anim": 36,
	"mixamo_catch_top_jump.anim": 72,
}

# Shot presets fired toward team 1's goal at +X = +55.0 (raw GPF coordinates: +X toward goal, +Y width, +Z up)
const SHOT_PRESETS := [
	{"key": "1", "name": "Грудь / живот (сильный)", "pos": Vector3(39.0,  0.0, 0.35), "vel": Vector3(21.0,  0.0, 3.6)},
	{"key": "2", "name": "Низом в центр (подбор)",  "pos": Vector3(39.0,  0.0, 0.14), "vel": Vector3(11.5,  0.0, 0.0)},
	{"key": "3", "name": "Нижний угол (прыжок)",    "pos": Vector3(38.0,  0.8, 0.16), "vel": Vector3(24.0,  3.2, 1.2)},
	{"key": "4", "name": "Верхний угол (девятка)",  "pos": Vector3(37.0, -1.2, 0.25), "vel": Vector3(24.5, -2.2, 6.1)},
	{"key": "5", "name": "Парашют (TIP_OVER)",      "pos": Vector3(39.0,  0.3, 0.20), "vel": Vector3(13.6,  0.15, 8.85)},
	{"key": "6", "name": "Высокий к ногам (нырок)", "pos": Vector3(30.0,  0.0, 0.25), "vel": Vector3(13.5,  0.0, 8.5)},
	{"key": "7", "name": "Мимо ворот (взгляд)",     "pos": Vector3(35.0, -2.0, 0.25), "vel": Vector3(22.0, -3.8, 3.2)},
	{"key": "8", "name": "Сильный мимо плеча",      "pos": Vector3(39.0,  0.55, 0.30), "vel": Vector3(22.5, 0.10, 3.2)},
	{"key": "9", "name": "Высокий быстрый",         "pos": Vector3(39.0,  0.55, 0.25), "vel": Vector3(22.0, 0.20, 6.2)},
	{"key": "0", "name": "Проброс мимо (1v1)",      "pos": Vector3(45.5,  0.55, 0.14), "vel": Vector3(10.5, 2.80, 0.0)},
]

const CAM_NAMES := [
	"За бьющим (Арена)",
	"Крупно на вратаря",
	"Сбоку от линии",
	"Из-за ворот",
	"Трансляция",
]

@onready var camera: Camera3D = $Camera3D
@onready var sun_light: DirectionalLight3D = $Sun
@onready var fill_light: DirectionalLight3D = $FillLight
@onready var environment_view: GpfEnvironment = $Environment
@onready var actors: GpfActors = $Actors
@onready var goal_nets: GpfGoalNets = $GoalNets

var runtime: Node = null
var _pkg: Dictionary = {}
var _striker_id: int = -1
var _gk_id: int = -1
var _input_slots: Dictionary = {}
var _ready_done: bool = false

# Simulation control
var mode_cannon: bool = false
var mode_distribute: bool = false
var distribute_demo_kind: String = "drop_kick" # "drop_kick" | "overhand" | "roll"
var _controller_side: int = -1 # -1 = Team 0 (striker), +1 = Team 1 (GK)
var last_preset_idx: int = 0
var time_scale_idx: int = 4 # 1.0x
var sim_paused: bool = false
var auto_slowmo: bool = true
var _auto_slowmo_active: bool = false
var _accum: float = 0.0
var _sim_ticks: int = 0
var _out_reset_timer: float = -1.0
var _dist_saw_distribute: bool = false

# Camera control
var cam_preset: int = 0
var _orbit_yaw: float = 0.0
var _orbit_pitch: float = 0.18
var _orbit_dist: float = 7.5
var _arena_cam_yaw: float = 0.0
var _arena_cam_pitch: float = 0.16
var _arena_cam_dist: float = 9.5
var _cam_look_w: Vector3 = Vector3.ZERO
var _dragging_rmb: bool = false
var _snap_cam_next: bool = true

# Sub-tick visual interpolation (60/120/144 FPS smooth rendering over 100 Hz C++ sim, even at 0.15x slow-mo!)
var _prev_gk_pose: Dictionary = {}
var _prev_striker_pose: Dictionary = {}
var _prev_ball_vis_pos: Vector3 = Vector3.ZERO
var _prev_ball_vis_rot: Quaternion = Quaternion.IDENTITY
var _has_prev_vis: bool = false

# Camera-relative 3rd-person input state (both gamepad + keyboard simultaneously)
var _held_dirs := {0: false, 1: false, 2: false, 3: false}
var _kb_actions := {}
var _event_sticks := {}

# 3D Debug markers (parented to actors so they share exact raw-C++ -> Godot world transform!)
var show_markers: bool = false
var _m_palm_l: MeshInstance3D
var _m_palm_r: MeshInstance3D
var _m_ik_target: MeshInstance3D
var _m_intercept: MeshInstance3D

# Contact continuity / jump telemetry
var _prev_palm_mid: Vector3 = Vector3.ZERO
var _prev_ball_pos: Vector3 = Vector3.ZERO
var _prev_valid: bool = false
var _peak_palm_jump_cm: float = 0.0
var _peak_ball_jump_cm: float = 0.0
var _last_palm_jump_cm: float = 0.0
var _last_ball_jump_cm: float = 0.0
var _prev_ball_held: bool = false
var _contact_event_log: Array[String] = []

# Full per-shot numerical telemetry recorder (100 Hz ticks -> file + stdout headlines)
var _tel_log_path: String = ""
var _tel_ring: Array[String] = []
var _tel_shot_active: bool = false
var _tel_shot_seq: int = 0
var _tel_shot_lines: Array[String] = []
var _tel_shot_ticks: int = 0
var _tel_shot_post_ticks: int = -1
var _tel_shot_header: String = ""
var _tel_prev_state: int = -1
var _tel_prev_arch: int = -1
var _tel_prev_anim: String = ""
var _tel_prev_retainer: int = -1
var _tel_prev_bvel: Vector3 = Vector3.ZERO
var _tel_prev_arm_rot: Dictionary = {}
var _tel_shot_outcome: String = "IN_FLIGHT"

# 100 Hz Striker dribble / sprint-turn telemetry recorder
var _drb_log_path: String = ""
var _drb_pending: Array[String] = []
var _drb_ring: Array[String] = []
var _drb_in_dir: Vector2 = Vector2.ZERO
var _drb_sprint: bool = false
var _drb_prev_pos: Vector3 = Vector3.ZERO
var _drb_prev_bones: Dictionary = {}
var _drb_prev_anim: String = ""
var _drb_prev_fn: int = -1
var _drb_prev_sprint: bool = false
var _drb_prev_touch_tick: int = -1
var _drb_has_prev: bool = false

# HUD
var _hud_layer: CanvasLayer
var _status_label: Label
var _help_label: Label
var _log_label: Label
var _speed_btn: Button
var _mode_btn: Button
var _auto_btn: Button
var _pause_btn: Button
var _markers_btn: Button


func _ready() -> void:
	_pkg = MATCH_FIXTURE.build()
	var env_mode := OS.get_environment("GPF_ARENA_MODE").strip_edges().to_lower()
	var start_dist := env_mode in ["dropkick", "drop_kick", "overhand", "roll"]
	if start_dist:
		_controller_side = 1
		distribute_demo_kind = "drop_kick" if env_mode == "dropkick" else env_mode
	_setup_runtime()
	_setup_scene()
	_build_markers()
	_build_hud()
	if start_dist:
		time_scale_idx = 2 # 0.25x slow-mo
		_apply_cam_preset(2)
		_orbit_dist = 5.4
		_enter_distribute_demo(distribute_demo_kind)
	else:
		_apply_cam_preset(0)
		_enter_arena_duel()
	_ready_done = true


func _setup_runtime() -> void:
	runtime = RUNTIME_SCENE.instantiate()
	runtime.set("auto_start_match", false)
	runtime.set("manual_step", true)
	runtime.set("seed", 20261229)
	runtime.set_match_package(_pkg)
	add_child(runtime)
	runtime.start_runtime_now()

	# Bind C++ striker (side -1) or GK (side +1 in Distribution mode) to keyboard controller
	var entry := InputSetup.default_entry()
	entry["side"] = "away" if _controller_side > 0 else "home"
	var applied := InputSetup.apply_to_runtime(runtime, [entry])
	_input_slots = applied.get("slots", {})
	SettingsStore.apply_to_runtime(runtime)
	runtime.restart_match()
	runtime.step_fixed(20)
	_find_actor_ids()


func _ensure_controller_side(target_side: int) -> void:
	if _controller_side == target_side:
		return
	_controller_side = target_side
	var entry := InputSetup.default_entry()
	entry["side"] = "away" if _controller_side > 0 else "home"
	var applied := InputSetup.apply_to_runtime(runtime, [entry])
	_input_slots = applied.get("slots", {})
	runtime.restart_match()
	runtime.step_fixed(15)
	_find_actor_ids()
	actors.sync_roster(runtime.get_player_ids())


func _find_actor_ids() -> void:
	_striker_id = -1
	_gk_id = -1
	for e in runtime.get_player_ids():
		var team := int(e.get("team", -1))
		var role := String(e.get("role", ""))
		var id := int(e.get("id", -1))
		if team == 1 and role == "goalkeeper":
			_gk_id = id
		elif team == 0 and role != "goalkeeper":
			_striker_id = id


func _setup_scene() -> void:
	environment_view.setup(runtime, sun_light, fill_light)
	environment_view.setup_stadium()
	environment_view.setup_stadium_materials()
	environment_view.setup_pitch_root()
	environment_view.load_pitch_grass()
	environment_view.load_pitch_overlay()
	environment_view.begin_pitch_mesh()
	while environment_view.step_pitch_mesh():
		pass
	environment_view.finish_pitch_mesh()
	environment_view.build_pitch_surface()
	environment_view.build_track_apron()
	environment_view.finish_pitch_maps()

	goal_nets.setup(runtime, environment_view)
	goal_nets.build_dynamic()

	actors.setup(runtime)
	actors.set_match_kits(_pkg)
	actors.sync_roster(runtime.get_player_ids())
	actors.set_labels_visible(false)


func _make_sphere(radius: float, col: Color) -> MeshInstance3D:
	var mi := MeshInstance3D.new()
	var sm := SphereMesh.new()
	sm.radius = radius
	sm.height = radius * 2.0
	mi.mesh = sm
	var mat := StandardMaterial3D.new()
	mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	mat.albedo_color = col
	mat.no_depth_test = true
	mi.material_override = mat
	return mi


func _build_markers() -> void:
	_m_palm_l = _make_sphere(0.055, Color(0.2, 1.0, 0.3))
	_m_palm_r = _make_sphere(0.055, Color(1.0, 0.9, 0.15))
	_m_ik_target = _make_sphere(0.075, Color(0.15, 0.85, 1.0))
	_m_intercept = _make_sphere(0.075, Color(1.0, 0.25, 0.25))
	actors.add_child(_m_palm_l)
	actors.add_child(_m_palm_r)
	actors.add_child(_m_ik_target)
	actors.add_child(_m_intercept)


func _build_hud() -> void:
	_hud_layer = CanvasLayer.new()
	_hud_layer.layer = 5
	add_child(_hud_layer)

	var top_panel := PanelContainer.new()
	top_panel.position = Vector2(14, 14)
	var sb := StyleBoxFlat.new()
	sb.bg_color = Color(0.05, 0.07, 0.11, 0.82)
	sb.set_corner_radius_all(8)
	sb.set_content_margin_all(10)
	top_panel.add_theme_stylebox_override("panel", sb)
	_hud_layer.add_child(top_panel)

	var vbox := VBoxContainer.new()
	vbox.add_theme_constant_override("separation", 6)
	top_panel.add_child(vbox)

	var title := Label.new()
	title.text = "C++ KEEPER ARENA & SLOW-MO CONTACT INSPECTOR (LIVE GDEXTENSION DLL)"
	title.add_theme_font_size_override("font_size", 15)
	title.add_theme_color_override("font_color", Color(0.95, 0.86, 0.35))
	vbox.add_child(title)

	var btn_row := HBoxContainer.new()
	btn_row.add_theme_constant_override("separation", 6)
	vbox.add_child(btn_row)

	_mode_btn = Button.new()
	_mode_btn.focus_mode = Control.FOCUS_NONE
	_mode_btn.pressed.connect(_toggle_mode)
	btn_row.add_child(_mode_btn)

	_pause_btn = Button.new()
	_pause_btn.focus_mode = Control.FOCUS_NONE
	_pause_btn.pressed.connect(_toggle_pause)
	btn_row.add_child(_pause_btn)

	var step_btn := Button.new()
	step_btn.text = "+1 тик (10ms)"
	step_btn.focus_mode = Control.FOCUS_NONE
	step_btn.pressed.connect(func(): _step_single_tick())
	btn_row.add_child(step_btn)

	_speed_btn = Button.new()
	_speed_btn.focus_mode = Control.FOCUS_NONE
	_speed_btn.pressed.connect(_cycle_speed)
	btn_row.add_child(_speed_btn)

	_auto_btn = Button.new()
	_auto_btn.focus_mode = Control.FOCUS_NONE
	_auto_btn.pressed.connect(func():
		auto_slowmo = not auto_slowmo
		_auto_slowmo_active = false
		_refresh_buttons()
	)
	btn_row.add_child(_auto_btn)

	var cam_btn := Button.new()
	cam_btn.text = "Камера (C)"
	cam_btn.focus_mode = Control.FOCUS_NONE
	cam_btn.pressed.connect(func(): _apply_cam_preset((cam_preset + 1) % CAM_NAMES.size()))
	btn_row.add_child(cam_btn)

	_markers_btn = Button.new()
	_markers_btn.focus_mode = Control.FOCUS_NONE
	_markers_btn.pressed.connect(func():
		show_markers = not show_markers
		_refresh_buttons()
	)
	btn_row.add_child(_markers_btn)

	var reset_btn := Button.new()
	reset_btn.text = "Сброс / Повтор (R)"
	reset_btn.focus_mode = Control.FOCUS_NONE
	reset_btn.pressed.connect(_reset_current)
	btn_row.add_child(reset_btn)

	var preset_row := HBoxContainer.new()
	preset_row.add_theme_constant_override("separation", 4)
	vbox.add_child(preset_row)
	var preset_row2 := HBoxContainer.new()
	preset_row2.add_theme_constant_override("separation", 4)
	vbox.add_child(preset_row2)
	for idx in SHOT_PRESETS.size():
		var p: Dictionary = SHOT_PRESETS[idx]
		var b := Button.new()
		b.text = "[%s] %s" % [p["key"], p["name"]]
		b.focus_mode = Control.FOCUS_NONE
		var captured_idx := idx
		b.pressed.connect(func(): _fire_preset(captured_idx))
		if idx < 7:
			preset_row.add_child(b)
		else:
			preset_row2.add_child(b)

	for dist_spec in [
		{"key": "K", "kind": "drop_kick", "label": "[K] Выбив с ноги (C++)"},
		{"key": "O", "kind": "overhand", "label": "[O] Бросок поверху (C++)"},
		{"key": "L", "kind": "roll", "label": "[L] Покат низом (C++)"},
	]:
		var db := Button.new()
		db.text = String(dist_spec["label"])
		db.focus_mode = Control.FOCUS_NONE
		var d_kind := String(dist_spec["kind"])
		db.pressed.connect(func(): _enter_distribute_demo(d_kind))
		preset_row2.add_child(db)

	_status_label = Label.new()
	_status_label.add_theme_font_size_override("font_size", 13)
	_status_label.add_theme_color_override("font_color", Color(0.90, 0.96, 1.0))
	vbox.add_child(_status_label)

	_log_label = Label.new()
	_log_label.add_theme_font_size_override("font_size", 12)
	_log_label.add_theme_color_override("font_color", Color(0.75, 0.95, 0.78))
	vbox.add_child(_log_label)

	_help_label = Label.new()
	_help_label.position = Vector2(14, 0)
	_help_label.set_anchors_preset(Control.PRESET_BOTTOM_LEFT)
	_help_label.offset_left = 14
	_help_label.offset_bottom = -12
	_help_label.offset_top = -44
	_help_label.add_theme_font_size_override("font_size", 13)
	_help_label.add_theme_color_override("font_color", Color(0.92, 0.94, 0.98, 0.92))
	_help_label.text = "Tab: Арена / Пушка | K/O/L: Выбив/Бросок/Покат (C++) | 1-9,0: удары | R: повтор | Space: пауза | . : +10ms | [ ]: скорость | C: камера | V: маркеры"
	_hud_layer.add_child(_help_label)
	_refresh_buttons()


func _refresh_buttons() -> void:
	if _mode_btn != null:
		if mode_distribute:
			_mode_btn.text = "Режим: ВВОД (%s) (Tab)" % distribute_demo_kind
		else:
			_mode_btn.text = "Режим: ПУШКА (Tab)" if mode_cannon else "Режим: 1v1 АРЕНА (Tab)"
	if _pause_btn != null:
		_pause_btn.text = "Продолжить (Space)" if sim_paused else "Пауза (Space)"
	if _speed_btn != null:
		var spd: float = TIME_SCALES[time_scale_idx]
		_speed_btn.text = "Скорость: %.2fx ([/])" % spd
	if _auto_btn != null:
		_auto_btn.text = "Авто-слоумо 0.15x: ВКЛ (M)" if auto_slowmo else "Авто-слоумо: ВЫКЛ (M)"
	if _markers_btn != null:
		_markers_btn.text = "Маркеры: ВКЛ (V)" if show_markers else "Маркеры: ВЫКЛ (V)"


func _reset_jump_stats() -> void:
	if _tel_shot_active:
		_flush_shot_telemetry("RESET")
	_flush_dribble_pending()
	_drb_has_prev = false
	_drb_prev_bones.clear()
	_drb_prev_anim = ""
	_drb_prev_fn = -1
	_prev_valid = false
	_has_prev_vis = false
	_prev_gk_pose = {}
	_prev_striker_pose = {}
	_peak_palm_jump_cm = 0.0
	_peak_ball_jump_cm = 0.0
	_last_palm_jump_cm = 0.0
	_last_ball_jump_cm = 0.0
	_prev_ball_held = false
	_auto_slowmo_active = false
	_out_reset_timer = -1.0
	_contact_event_log.clear()
	_tel_prev_state = -1
	_tel_prev_arch = -1
	_tel_prev_anim = ""
	_tel_prev_retainer = -1
	_tel_prev_bvel = Vector3.ZERO
	_tel_prev_arm_rot.clear()


func _enter_arena_duel() -> void:
	mode_cannon = false
	mode_distribute = false
	_dist_saw_distribute = false
	_ensure_controller_side(-1)
	_snap_cam_next = true
	_reset_jump_stats()
	runtime.set_solo_arena_duel_mode(true, _striker_id, _gk_id)
	# SetSoloArenaMode(true) disables C++ KeeperV2 by default (for the legacy GDScript lab);
	# explicitly re-enable real C++ KeeperV2Controller so the GK defends the goal properly!
	runtime.set_cpp_keeper_v2_enabled(true)
	var striker_pos := Vector3(33.0, 0.0, 0.0)
	var gk_pos := Vector3(53.5, 0.0, 0.0)
	var ball_off := striker_pos - gk_pos + Vector3(0.75, 0.0, 0.0)
	runtime.debug_reset_arena_duel(striker_pos, gk_pos, ball_off)
	runtime.debug_set_last_touch_team(0)
	runtime.step_fixed(4)
	_sync_visuals()
	_refresh_buttons()


func _fire_preset(idx: int) -> void:
	mode_cannon = true
	mode_distribute = false
	_dist_saw_distribute = false
	_ensure_controller_side(-1)
	last_preset_idx = clampi(idx, 0, SHOT_PRESETS.size() - 1)
	_reset_jump_stats()
	_release_striker_inputs()
	runtime.set_solo_arena_duel_mode(true, _striker_id, _gk_id)
	runtime.set_cpp_keeper_v2_enabled(true)
	var striker_park := Vector3(22.0, -14.0, 0.0)
	var gk_pos := Vector3(53.5, 0.0, 0.0)
	runtime.debug_reset_arena_duel(striker_park, gk_pos, Vector3(-16.0, 0.0, 0.0))
	runtime.step_fixed(18)
	var p: Dictionary = SHOT_PRESETS[last_preset_idx]
	runtime.debug_set_last_touch_team(0)
	runtime.debug_set_ball(p["pos"], p["vel"])
	sim_paused = false
	_sync_visuals()
	_refresh_buttons()


func _enter_distribute_demo(kind: String = "drop_kick") -> void:
	mode_cannon = true
	mode_distribute = true
	distribute_demo_kind = kind
	_dist_saw_distribute = false
	_ensure_controller_side(1)
	_reset_jump_stats()
	_release_striker_inputs()
	runtime.set_solo_arena_duel_mode(true, _striker_id, _gk_id)
	runtime.set_cpp_keeper_v2_enabled(true)
	var striker_park := Vector3(16.0, -16.0, 0.0)
	var gk_pos := Vector3(52.2, 0.0, 0.0)
	runtime.debug_reset_arena_duel(striker_park, gk_pos, Vector3(-10.0, 0.0, 0.0))
	runtime.step_fixed(12)
	# Feed a gentle catchable ball straight into GK1's hands and fast-forward until HOLDING_BALL.
	runtime.debug_set_last_touch_team(0)
	runtime.debug_set_ball(Vector3(44.5, 0.0, 0.30), Vector3(13.0, 0.0, 2.2))
	var in_hold := false
	for _i in 240:
		runtime.step_fixed(1)
		var p: Dictionary = runtime.get_player_pose(_gk_id)
		var s: Dictionary = runtime.get_snapshot()
		if int(s.get("ball_retainer", -1)) == _gk_id and int(p.get("gk_state", -1)) == 7:
			in_hold = true
			break
	if in_hold:
		# Settle 2 ticks so edge detectors arm, then drive real C++ human input for this distribution!
		runtime.step_fixed(2)
		runtime.set_keyboard_direction_override(true, Vector2(-1.0, 0.0)) # aim straight downfield (-X)
		if kind == "drop_kick":
			runtime.set_button(7, true) # X = instant full-power drop-kick
			runtime.step_fixed(1)
			runtime.set_button(7, false)
		elif kind == "overhand":
			runtime.set_button(6, true) # A held 450 ms = overhand throw
			runtime.step_fixed(45)
			runtime.set_button(6, false)
			runtime.step_fixed(1)
		else:
			runtime.set_button(6, true) # A tap 60 ms = low grass roll
			runtime.step_fixed(6)
			runtime.set_button(6, false)
			runtime.step_fixed(1)
		runtime.set_keyboard_direction_override(false, Vector2.ZERO)
		_dist_saw_distribute = (int(runtime.get_player_pose(_gk_id).get("gk_state", -1)) == 10)
	sim_paused = false
	_accum = 0.0
	_sync_visuals(1.0, 0.016)
	_refresh_buttons()


func _toggle_mode() -> void:
	if mode_distribute or mode_cannon:
		_enter_arena_duel()
	else:
		_fire_preset(last_preset_idx)


func _reset_current() -> void:
	if mode_distribute:
		_enter_distribute_demo(distribute_demo_kind)
	elif mode_cannon:
		_fire_preset(last_preset_idx)
	else:
		_enter_arena_duel()


func _toggle_pause() -> void:
	sim_paused = not sim_paused
	if sim_paused:
		_dump_recent_ring_telemetry()
	_refresh_buttons()


func _cycle_speed() -> void:
	time_scale_idx = (time_scale_idx + 1) % TIME_SCALES.size()
	_refresh_buttons()


func _apply_cam_preset(idx: int) -> void:
	cam_preset = idx
	match cam_preset:
		0: # Behind striker / 1v1
			_orbit_yaw = 0.0
			_orbit_pitch = 0.17
			_orbit_dist = 13.5
		1: # GK Close-up front
			_orbit_yaw = 0.0
			_orbit_pitch = 0.10
			_orbit_dist = 6.2
		2: # Goal-line side profile (best to inspect reach & contact depth!)
			_orbit_yaw = 1.50
			_orbit_pitch = 0.08
			_orbit_dist = 7.2
		3: # Behind the net
			_orbit_yaw = 3.14
			_orbit_pitch = 0.18
			_orbit_dist = 6.5
		4: # Broadcast
			_orbit_yaw = -1.55
			_orbit_pitch = 0.44
			_orbit_dist = 24.0


func _step_single_tick() -> void:
	sim_paused = true
	_accum = 0.0
	_advance_one_tick()
	_sync_visuals(1.0, 0.016)
	_refresh_buttons()


func _advance_one_tick() -> void:
	# Snapshot pre-tick visual state for exact sub-tick interpolation (alpha)
	var pre_snap: Dictionary = runtime.get_snapshot()
	if not pre_snap.is_empty():
		_prev_gk_pose = runtime.get_player_pose(_gk_id)
		_prev_striker_pose = runtime.get_player_pose(_striker_id)
		_prev_ball_vis_pos = pre_snap.get("ball_pos", Vector3.ZERO)
		_prev_ball_vis_rot = pre_snap.get("ball_rot", Quaternion.IDENTITY)
		_has_prev_vis = true

	runtime.step_fixed(1)
	_sim_ticks += 1
	var snap: Dictionary = runtime.get_snapshot()
	var gk_pose: Dictionary = runtime.get_player_pose(_gk_id)
	if snap.is_empty() or gk_pose.is_empty():
		return

	var t_imp := float(gk_pose.get("gk_t_to_impact", 99.0))
	var gk_st := int(gk_pose.get("gk_state", 0))
	var ball_raw: Vector3 = snap.get("ball_pos", Vector3.ZERO)
	var held := (int(snap.get("ball_retainer", -1)) == _gk_id)

	# Auto-reset attack (just like pressing R) ~1.15 s after the ball leaves pitch bounds or scores!
	if mode_distribute:
		if gk_st == 10:
			_dist_saw_distribute = true
		elif _dist_saw_distribute and gk_st != 7 and _out_reset_timer < 0.0:
			_out_reset_timer = 0.65
		_auto_slowmo_active = false
	elif not held:
		var out_of_bounds := (absf(ball_raw.x) > 55.25) or (absf(ball_raw.y) > 36.25)
		var dead_or_goal := bool(snap.get("goal_scored", false)) or (not bool(snap.get("in_play", true)))
		if (out_of_bounds or dead_or_goal) and _out_reset_timer < 0.0:
			_out_reset_timer = 1.15
			_auto_slowmo_active = false

	# Auto Slow-Mo window: engage 0.15x right before contact & through 250ms post-contact!
	if not mode_distribute and auto_slowmo and _out_reset_timer < 0.0:
		var near_contact := (gk_st in [3, 4, 5] and t_imp >= -0.26 and t_imp <= 0.30) or (held and not _prev_ball_held)
		if near_contact:
			_auto_slowmo_active = true
		elif gk_st in [0, 6, 7] and t_imp < -0.30:
			_auto_slowmo_active = false
		elif ball_raw.x < 34.0:
			_auto_slowmo_active = false

	# Measure 1-tick palm & ball displacement in cm
	var palms := _compute_gk_palms_raw(gk_pose)
	var palm_mid: Vector3 = (palms[0] + palms[1]) * 0.5
	if _prev_valid:
		_last_palm_jump_cm = (palm_mid - _prev_palm_mid).length() * 100.0
		_last_ball_jump_cm = (ball_raw - _prev_ball_pos).length() * 100.0
		if gk_st in [3, 4, 5, 7]:
			_peak_palm_jump_cm = maxf(_peak_palm_jump_cm, _last_palm_jump_cm)
			if held or _prev_ball_held:
				_peak_ball_jump_cm = maxf(_peak_ball_jump_cm, _last_ball_jump_cm)
		if held and not _prev_ball_held:
			_push_log("CATCH t=%d | Δpalm=%.1fcm Δball=%.1fcm | %s f=%d" % [
				_sim_ticks, _last_palm_jump_cm, _last_ball_jump_cm,
				String(gk_pose.get("anim", "")).get_file(), int(gk_pose.get("frame", 0))
			])
		elif _last_palm_jump_cm > 12.0 and gk_st in [3, 4, 5, 7]:
			_push_log("SPIKE t=%d | Δpalm=%.1fcm st=%s f=%d" % [
				_sim_ticks, _last_palm_jump_cm, GK_STATE_NAMES.get(gk_st, str(gk_st)), int(gk_pose.get("frame", 0))
			])
	_prev_palm_mid = palm_mid
	_prev_ball_pos = ball_raw
	_prev_ball_held = held
	_prev_valid = true
	var st_pose_now: Dictionary = runtime.get_player_pose(_striker_id)
	_record_telemetry_tick(snap, gk_pose, st_pose_now, palms, palm_mid)
	_record_dribble_tick(snap, st_pose_now)


func _ensure_telemetry_log_open() -> void:
	if not _tel_log_path.is_empty():
		return
	var env_path := OS.get_environment("GPF_ARENA_LOG").strip_edges()
	_tel_log_path = env_path if not env_path.is_empty() else ProjectSettings.globalize_path("user://cpp_keeper_arena_telemetry.log")
	var f := FileAccess.open(_tel_log_path, FileAccess.WRITE)
	if f != null:
		f.store_line("# C++ Keeper Arena 100 Hz Telemetry Log (started %s)" % Time.get_datetime_string_from_system())
		f.store_line("# Coords: raw GPF world (+X toward GK goal at +55.0, +Y pitch width +-36.0, +Z up)")
		f.close()
	print("[ARENA_LOG] path=%s" % _tel_log_path)


func _append_telemetry_block(lines: Array[String]) -> void:
	_ensure_telemetry_log_open()
	var f := FileAccess.open(_tel_log_path, FileAccess.READ_WRITE)
	if f == null:
		f = FileAccess.open(_tel_log_path, FileAccess.WRITE)
	if f == null:
		return
	f.seek_end()
	for ln in lines:
		f.store_line(ln)
	f.flush()
	f.close()


func _quat_ang_deg(a: Quaternion, b: Quaternion) -> float:
	return rad_to_deg(2.0 * acos(clampf(absf(a.normalized().dot(b.normalized())), 0.0, 1.0)))


func _elbow_info(el_q: Quaternion) -> Vector2:
	var fore := el_q.normalized() * Vector3(0.0, 0.0, -1.0)
	var flex_deg := rad_to_deg(atan2(-fore.y, -fore.z))
	var side_deg := rad_to_deg(asin(clampf(absf(fore.x), 0.0, 1.0)))
	return Vector2(flex_deg, side_deg)


func _flush_shot_telemetry(end_reason: String) -> void:
	if not _tel_shot_active:
		return
	var block: Array[String] = []
	block.append("")
	block.append("=== SHOT #%d [%s | %s] ticks=%d ===" % [_tel_shot_seq, _tel_shot_outcome, end_reason, _tel_shot_ticks])
	block.append(_tel_shot_header)
	for ln in _tel_shot_lines:
		block.append(ln)
	block.append("=== END SHOT #%d ===" % _tel_shot_seq)
	_append_telemetry_block(block)
	print("[ARENA_SHOT #%d] outcome=%s reason=%s ticks=%d | %s" % [
		_tel_shot_seq, _tel_shot_outcome, end_reason, _tel_shot_ticks, _tel_shot_header
	])
	_tel_shot_active = false
	_tel_shot_lines.clear()
	_tel_shot_ticks = 0
	_tel_shot_post_ticks = -1
	_tel_shot_outcome = "IN_FLIGHT"


func _dump_recent_ring_telemetry() -> void:
	var block: Array[String] = []
	block.append("")
	block.append("=== MANUAL_DUMP_F9 (last %d ticks @ t=%d) ===" % [_tel_ring.size(), _sim_ticks])
	for ln in _tel_ring:
		block.append(ln)
	block.append("=== END MANUAL_DUMP_F9 ===")
	_append_telemetry_block(block)
	_flush_dribble_pending()
	if not _drb_ring.is_empty():
		var dblock: Array[String] = ["", "=== DRIBBLE_DUMP (last %d ticks @ t=%d) ===" % [_drb_ring.size(), _sim_ticks]]
		for ln in _drb_ring:
			dblock.append(ln)
		dblock.append("=== END DRIBBLE_DUMP ===")
		_append_dribble_block(dblock)
	_push_log("F9 DUMP saved (%d gk / %d drb ticks) -> log" % [_tel_ring.size(), _drb_ring.size()])
	print("[ARENA_LOG] MANUAL_DUMP_F9 saved (%d ticks) to %s" % [_tel_ring.size(), _tel_log_path])


func _ensure_dribble_log_open() -> void:
	if not _drb_log_path.is_empty():
		return
	var env_path := OS.get_environment("GPF_DRIBBLE_LOG").strip_edges()
	if not env_path.is_empty():
		_drb_log_path = env_path
	else:
		_ensure_telemetry_log_open()
		_drb_log_path = _tel_log_path.get_base_dir().path_join("dribble_telemetry.log")
	var f := FileAccess.open(_drb_log_path, FileAccess.WRITE)
	if f != null:
		f.store_line("# 100 Hz Striker Dribble & Sprint-Turn Telemetry Log (started %s)" % Time.get_datetime_string_from_system())
		f.store_line("# Fields: t | anim f/tf fn ev | pos vel spd | in=(x,y) S=sprint | smug/off | dBall dPos_cm dBody_deg maxB(bone=deg) | EVT")
		f.close()
	print("[DRIBBLE_LOG] path=%s" % _drb_log_path)


func _append_dribble_block(lines: Array[String]) -> void:
	if lines.is_empty():
		return
	_ensure_dribble_log_open()
	var f := FileAccess.open(_drb_log_path, FileAccess.READ_WRITE)
	if f == null:
		f = FileAccess.open(_drb_log_path, FileAccess.WRITE)
	if f == null:
		return
	f.seek_end()
	for ln in lines:
		f.store_line(ln)
	f.flush()
	f.close()


func _flush_dribble_pending() -> void:
	if _drb_pending.is_empty():
		return
	_append_dribble_block(_drb_pending)
	_drb_pending.clear()


func _record_dribble_tick(snap: Dictionary, st_pose: Dictionary) -> void:
	if mode_cannon or st_pose.is_empty():
		return
	_ensure_dribble_log_open()
	var dbg: Dictionary = runtime.get_dribble_debug_info()
	var pos: Vector3 = st_pose.get("pos", Vector3.ZERO)
	var vel: Vector3 = dbg.get("player_vel", Vector3.ZERO)
	var spd: float = float(dbg.get("player_speed_mps", 0.0))
	var ev: int = int(dbg.get("player_enum_vel", 0))
	var anim: String = String(dbg.get("anim", st_pose.get("anim", ""))).get_file()
	var fn: int = int(dbg.get("function", -1))
	var fr: int = int(dbg.get("frame", st_pose.get("frame", 0)))
	var tf: int = int(dbg.get("touch_frame", -1))
	var smug: float = float(dbg.get("smuggle_m", 0.0))
	var smug_off: float = float(dbg.get("smuggle_offset_m", 0.0))
	var poss: int = 1 if bool(dbg.get("has_possession", false)) else 0
	var bp: Vector3 = snap.get("ball_pos", Vector3.ZERO)
	var bv: Vector3 = snap.get("ball_vel", Vector3.ZERO)
	var d_ball: float = Vector2(bp.x - pos.x, bp.y - pos.y).length()

	var cur_bones := {}
	for b in st_pose.get("bones", []):
		var bn := String(b.get("name", ""))
		if bn != "player":
			cur_bones[bn] = (b.get("rot", Quaternion.IDENTITY) as Quaternion).normalized()

	var d_pos_cm := 0.0
	var d_body_deg := 0.0
	var max_b_deg := 0.0
	var max_b_name := "-"
	if _drb_has_prev:
		d_pos_cm = (pos - _drb_prev_pos).length() * 100.0
		if _drb_prev_bones.has("body") and cur_bones.has("body"):
			d_body_deg = _quat_ang_deg(_drb_prev_bones["body"], cur_bones["body"])
		for bn in cur_bones.keys():
			if _drb_prev_bones.has(bn):
				var ang := _quat_ang_deg(_drb_prev_bones[bn], cur_bones[bn])
				if ang > max_b_deg:
					max_b_deg = ang
					max_b_name = bn

	var evts: Array[String] = []
	if not _drb_prev_anim.is_empty() and anim != _drb_prev_anim:
		evts.append("CLIP:%s->%s(f=%d,tf=%d)" % [_drb_prev_anim, anim, fr, tf])
	if _drb_prev_fn >= 0 and fn != _drb_prev_fn:
		evts.append("FN:%d->%d" % [_drb_prev_fn, fn])
	if _drb_has_prev and _drb_sprint != _drb_prev_sprint:
		evts.append("SPRINT_ON" if _drb_sprint else "SPRINT_OFF")
	var lt: Dictionary = dbg.get("last_touch", {})
	var lt_tick := int(lt.get("tick", -1))
	if lt_tick > 0 and lt_tick != _drb_prev_touch_tick and int(lt.get("player_id", -1)) == _striker_id:
		evts.append("TOUCH(f=%d/%d,d=%.2f,sm=%.2f,cc=%d)" % [
			int(lt.get("frame", 0)), int(lt.get("touch_frame", -1)),
			float(lt.get("ball_dist_m", 0.0)), float(lt.get("smuggle_m", 0.0)),
			1 if bool(lt.get("was_controlled_collision", false)) else 0
		])
		_drb_prev_touch_tick = lt_tick
	if max_b_deg >= 18.0 or d_body_deg >= 14.0 or d_pos_cm >= 14.0:
		evts.append("JERK(%s=%.1fdeg,body=%.1fdeg,dPos=%.1fcm)" % [max_b_name, max_b_deg, d_body_deg, d_pos_cm])

	var evt_str := (" | EVT=[" + ", ".join(evts) + "]") if not evts.is_empty() else ""
	var line := "t=%5d | anim=%-34s f=%3d/%3d fn=%2d ev=%d P=%d | pos=(%6.2f,%6.2f,%4.2f) vel=(%5.1f,%5.1f) spd=%4.2f | in=(%5.2f,%5.2f) S=%d | sm=%.2f/%.2f | ball=(%6.2f,%6.2f) bv=(%5.1f,%5.1f) dB=%4.2f | dPos=%4.1fcm dBody=%4.1f maxB=%4.1f(%s)%s" % [
		_sim_ticks, anim, fr, tf, fn, ev, poss,
		pos.x, pos.y, pos.z, vel.x, vel.y, spd,
		_drb_in_dir.x, _drb_in_dir.y, 1 if _drb_sprint else 0,
		smug, smug_off, bp.x, bp.y, bv.x, bv.y, d_ball,
		d_pos_cm, d_body_deg, max_b_deg, max_b_name, evt_str
	]
	_drb_ring.append(line)
	if _drb_ring.size() > 600:
		_drb_ring.remove_at(0)

	var active := (spd > 0.35) or (_drb_in_dir.length() > 0.05) or (not evts.is_empty())
	if active:
		_drb_pending.append(line)
		if _drb_pending.size() >= 50 or not evts.is_empty():
			_flush_dribble_pending()
	elif not _drb_pending.is_empty():
		_flush_dribble_pending()

	_drb_prev_pos = pos
	_drb_prev_bones = cur_bones
	_drb_prev_anim = anim
	_drb_prev_fn = fn
	_drb_prev_sprint = _drb_sprint
	_drb_has_prev = true


func _record_telemetry_tick(snap: Dictionary, gk_pose: Dictionary, st_pose: Dictionary, palms: Array[Vector3], palm_mid: Vector3) -> void:
	_ensure_telemetry_log_open()
	var gk_st := int(gk_pose.get("gk_state", 0))
	var gk_arch := int(gk_pose.get("gk_archetype", 0))
	var gk_anim := String(gk_pose.get("anim", "")).get_file()
	var gk_fr := int(gk_pose.get("frame", 0))
	var gk_pos: Vector3 = gk_pose.get("pos", Vector3.ZERO)
	var st_pos: Vector3 = st_pose.get("pos", Vector3.ZERO) if not st_pose.is_empty() else Vector3.ZERO
	var st_anim := String(st_pose.get("anim", "")).get_file() if not st_pose.is_empty() else "-"

	var bp: Vector3 = snap.get("ball_pos", Vector3.ZERO)
	var bv: Vector3 = snap.get("ball_vel", Vector3.ZERO)
	var ret_id := int(snap.get("ball_retainer", -1))
	var ret_tag := "GK" if ret_id == _gk_id else ("STR" if ret_id == _striker_id else "NONE")
	var goal_now := bool(snap.get("goal_scored", false))
	var in_play := bool(snap.get("in_play", true))
	var out_now := (absf(bp.x) > 55.25) or (absf(bp.y) > 36.25)

	var arm_w := float(gk_pose.get("gk_ik_arm_weight", 0.0))
	var left_w := float(gk_pose.get("gk_ik_left_weight", 0.0))
	var right_w := float(gk_pose.get("gk_ik_right_weight", 0.0))
	var ik_t: Vector3 = gk_pose.get("gk_ik_target_pos", Vector3.ZERO)
	var ic_t: Vector3 = gk_pose.get("gk_intercept_pos", Vector3.ZERO)
	var t_imp := float(gk_pose.get("gk_t_to_impact", 99.0))

	# Extract elbow flexion/sideways & per-tick arm angular jumps
	var arm_rots := {}
	for b in gk_pose.get("bones", []):
		var n := String(b.get("name", ""))
		if n in ["left_shoulder", "left_elbow", "right_shoulder", "right_elbow"]:
			arm_rots[n] = (b.get("rot", Quaternion.IDENTITY) as Quaternion).normalized()
	var el_l := _elbow_info(arm_rots.get("left_elbow", Quaternion.IDENTITY))
	var el_r := _elbow_info(arm_rots.get("right_elbow", Quaternion.IDENTITY))
	var d_sh_l := _quat_ang_deg(_tel_prev_arm_rot["left_shoulder"], arm_rots["left_shoulder"]) if (_tel_prev_arm_rot.has("left_shoulder") and arm_rots.has("left_shoulder")) else 0.0
	var d_sh_r := _quat_ang_deg(_tel_prev_arm_rot["right_shoulder"], arm_rots["right_shoulder"]) if (_tel_prev_arm_rot.has("right_shoulder") and arm_rots.has("right_shoulder")) else 0.0
	var d_el_l := _quat_ang_deg(_tel_prev_arm_rot["left_elbow"], arm_rots["left_elbow"]) if (_tel_prev_arm_rot.has("left_elbow") and arm_rots.has("left_elbow")) else 0.0
	var d_el_r := _quat_ang_deg(_tel_prev_arm_rot["right_elbow"], arm_rots["right_elbow"]) if (_tel_prev_arm_rot.has("right_elbow") and arm_rots.has("right_elbow")) else 0.0

	var d_pl_cm := (bp - palms[0]).length() * 100.0
	var d_pr_cm := (bp - palms[1]).length() * 100.0
	var d_pm_cm := (bp - palm_mid).length() * 100.0
	var d_min_cm := minf(d_pm_cm, minf(d_pl_cm, d_pr_cm))

	# Detect discrete events on this tick
	var evts: Array[String] = []
	var dv := (bv - _tel_prev_bvel).length()
	var is_new_shot := (not _tel_shot_active) and (ret_id != _gk_id) and (
		(bv.x > 7.5 and (_tel_prev_bvel.x <= 7.5 or dv > 6.5) and bp.x > 12.0 and bp.x < 54.0) or
		(gk_st in [2, 3, 4] and _tel_prev_state not in [2, 3, 4, 5, 6] and bv.x > 2.5)
	)
	if is_new_shot:
		evts.append("SHOT_START")
	if _tel_prev_state >= 0 and gk_st != _tel_prev_state:
		evts.append("ST:%s->%s" % [GK_STATE_NAMES.get(_tel_prev_state, str(_tel_prev_state)), GK_STATE_NAMES.get(gk_st, str(gk_st))])
	if _tel_prev_arch >= 0 and gk_arch != _tel_prev_arch:
		evts.append("ARCH:%s->%s" % [ARCH_NAMES.get(_tel_prev_arch, str(_tel_prev_arch)), ARCH_NAMES.get(gk_arch, str(gk_arch))])
	if not _tel_prev_anim.is_empty() and gk_anim != _tel_prev_anim:
		evts.append("CLIP:%s->%s(f=%d)" % [_tel_prev_anim, gk_anim, gk_fr])
		if STANDING_CATCH_CLIPS.has(_tel_prev_anim) and ret_id != _gk_id and _tel_prev_retainer != _gk_id:
			evts.append("ABORT_CATCH(%s->%s)" % [_tel_prev_anim, gk_anim])
			_push_log("ABORT_CATCH t=%d | %s -> %s" % [_sim_ticks, _tel_prev_anim, gk_anim])
	if STANDING_CATCH_CLIPS.has(gk_anim) and ret_id != _gk_id:
		var touch_f := int(STANDING_CATCH_CLIPS[gk_anim])
		if gk_fr == touch_f + 12:
			evts.append("WARN_EMPTY_CATCH_CRADLE(%s f=%d)" % [gk_anim, gk_fr])
			_push_log("WARN EMPTY CATCH t=%d | %s f=%d" % [_sim_ticks, gk_anim, gk_fr])
	if ret_id == _gk_id and _tel_prev_retainer != _gk_id:
		evts.append("BALL_ASSIGNED_TO_GK(dMin=%.1fcm)" % d_min_cm)
		if _tel_shot_active:
			_tel_shot_outcome = "CAUGHT"
			if _tel_shot_post_ticks < 0:
				_tel_shot_post_ticks = 0
	elif _tel_prev_retainer == _gk_id and ret_id != _gk_id:
		evts.append("BALL_RELEASED_BY_GK(bv=%.1f,%.1f,%.1f)" % [bv.x, bv.y, bv.z])
	elif ret_id != _gk_id and dv > 6.0 and (bp - gk_pos).length() < 3.2 and _tel_prev_bvel.x > 2.0 and bv.x < _tel_prev_bvel.x - 4.0:
		evts.append("DEFLECT(dMin=%.1fcm,dv=%.1f)" % [d_min_cm, dv])
		if _tel_shot_active:
			_tel_shot_outcome = "DEFLECTED"
			if _tel_shot_post_ticks < 0:
				_tel_shot_post_ticks = 0
	if goal_now and _tel_shot_active and _tel_shot_outcome == "IN_FLIGHT":
		evts.append("GOAL")
		_tel_shot_outcome = "GOAL"
		if _tel_shot_post_ticks < 0:
			_tel_shot_post_ticks = 0
	elif (out_now or not in_play) and _tel_shot_active and _tel_shot_post_ticks < 0:
		evts.append("OUT")
		if _tel_shot_outcome == "IN_FLIGHT":
			_tel_shot_outcome = "MISS_OUT"
		_tel_shot_post_ticks = 0

	var evt_str := (" | EVT=[" + ", ".join(evts) + "]") if not evts.is_empty() else ""
	var line := "t=%5d | st=%-12s arch=%-15s clip=%-32s f=%3d | gk=(%6.2f,%6.2f,%4.2f) | ball=(%6.2f,%6.2f,%4.2f) bv=(%5.1f,%5.1f,%4.1f) ret=%-4s | pL=(%6.2f,%6.2f,%4.2f) pR=(%6.2f,%6.2f,%4.2f) dMin=%5.1fcm | ik=(%.2f/%.2f/%.2f) tI=%5.2f ikT=(%5.2f,%5.2f,%4.2f) icpt=(%5.2f,%5.2f,%4.2f) | elL=%5.1f(s%.1f) elR=%5.1f(s%.1f) dSh=(%4.1f,%4.1f) dEl=(%4.1f,%4.1f)%s" % [
		_sim_ticks,
		GK_STATE_NAMES.get(gk_st, str(gk_st)),
		ARCH_NAMES.get(gk_arch, str(gk_arch)),
		gk_anim, gk_fr,
		gk_pos.x, gk_pos.y, gk_pos.z,
		bp.x, bp.y, bp.z,
		bv.x, bv.y, bv.z,
		ret_tag,
		palms[0].x, palms[0].y, palms[0].z,
		palms[1].x, palms[1].y, palms[1].z,
		d_min_cm,
		arm_w, left_w, right_w, clampf(t_imp, -9.99, 9.99),
		ik_t.x, ik_t.y, ik_t.z,
		ic_t.x, ic_t.y, ic_t.z,
		el_l.x, el_l.y, el_r.x, el_r.y,
		d_sh_l, d_sh_r, d_el_l, d_el_r,
		evt_str
	]

	_tel_ring.append(line)
	if _tel_ring.size() > 450:
		_tel_ring.remove_at(0)

	if is_new_shot:
		_tel_shot_seq += 1
		_tel_shot_active = true
		_tel_shot_ticks = 0
		_tel_shot_post_ticks = -1
		_tel_shot_outcome = "IN_FLIGHT"
		_tel_shot_header = "REPRO: mode=%s striker=(%.2f,%.2f,%.2f) st_anim=%s gk=(%.2f,%.2f,%.2f) ball_pos=Vector3(%.3f,%.3f,%.3f) ball_vel=Vector3(%.3f,%.3f,%.3f)" % [
			"CANNON" if mode_cannon else "1v1",
			st_pos.x, st_pos.y, st_pos.z, st_anim,
			gk_pos.x, gk_pos.y, gk_pos.z,
			bp.x, bp.y, bp.z, bv.x, bv.y, bv.z
		]
		_tel_shot_lines.clear()
		var pre_n := mini(20, _tel_ring.size() - 1)
		for i in range(_tel_ring.size() - 1 - pre_n, _tel_ring.size() - 1):
			_tel_shot_lines.append(_tel_ring[i])
		print("[ARENA_SHOT #%d START] %s" % [_tel_shot_seq, _tel_shot_header])

	if _tel_shot_active:
		_tel_shot_lines.append(line)
		_tel_shot_ticks += 1
		if _tel_shot_post_ticks >= 0:
			_tel_shot_post_ticks += 1
		var done_post := (_tel_shot_post_ticks >= 140)
		var done_timeout := (_tel_shot_ticks >= 320)
		if done_post or done_timeout:
			_flush_shot_telemetry("POST_COMPLETE" if done_post else "TIMEOUT")

	_tel_prev_state = gk_st
	_tel_prev_arch = gk_arch
	_tel_prev_anim = gk_anim
	_tel_prev_retainer = ret_id
	_tel_prev_bvel = bv
	_tel_prev_arm_rot = arm_rots


func _push_log(msg: String) -> void:
	_contact_event_log.append(msg)
	if _contact_event_log.size() > 5:
		_contact_event_log.remove_at(0)


func _compute_gk_palms_raw(gk_pose: Dictionary) -> Array[Vector3]:
	var bones: Array = gk_pose.get("bones", [])
	var by_name := {}
	for b in bones:
		by_name[String(b.get("name", ""))] = b
	var p_pos: Vector3 = by_name.get("player", {}).get("pos", Vector3.ZERO)
	var b_rot: Quaternion = by_name.get("body", {}).get("rot", Quaternion.IDENTITY)
	var m_rot: Quaternion = b_rot * (by_name.get("middle", {}).get("rot", Quaternion.IDENTITY) as Quaternion)
	var p_body := p_pos + Vector3(0.0, 0.0, 0.96)
	var p_mid := p_body + b_rot * Vector3(0.0, 0.0, 0.15)
	var out: Array[Vector3] = []
	for side in ["left", "right"]:
		var sgn := 1.0 if side == "left" else -1.0
		var sh_p := p_mid + m_rot * Vector3(0.16 * sgn, -0.01, 0.48)
		var sh_r: Quaternion = m_rot * (by_name.get(side + "_shoulder", {}).get("rot", Quaternion.IDENTITY) as Quaternion)
		var el_p := sh_p + sh_r * Vector3(-0.01 * sgn, 0.0, -0.33)
		var el_r: Quaternion = sh_r * (by_name.get(side + "_elbow", {}).get("rot", Quaternion.IDENTITY) as Quaternion)
		var palm_p := el_p + el_r * Vector3(0.012 * sgn, -0.003, -0.350)
		out.append(palm_p)
	return out


func _is_gamepad_code_pressed(dev: int, code: int) -> bool:
	if code >= 0:
		return Input.is_joy_button_pressed(dev, code)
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


func _release_striker_inputs() -> void:
	for i in 4:
		_held_dirs[i] = false
	_kb_actions.clear()
	_event_sticks.clear()
	if runtime != null and is_instance_valid(runtime):
		runtime.set_keyboard_direction_override(false, Vector2.ZERO)
		for fn in 18:
			runtime.set_button(fn, false)


func _sync_arena_inputs() -> void:
	if runtime == null or not is_instance_valid(runtime) or mode_cannon:
		return
	var kb_up := bool(_held_dirs[0]) or _is_phys_fn_pressed(0)
	var kb_right := bool(_held_dirs[1]) or _is_phys_fn_pressed(1)
	var kb_down := bool(_held_dirs[2]) or _is_phys_fn_pressed(2)
	var kb_left := bool(_held_dirs[3]) or _is_phys_fn_pressed(3)
	var move_r := (1.0 if kb_right else 0.0) - (1.0 if kb_left else 0.0)
	var move_f := (1.0 if kb_up else 0.0) - (1.0 if kb_down else 0.0)

	var pads := Input.get_connected_joypads()
	var gp_buttons: Array = SettingsStore.gamepad_buttons()
	var gp_funcs: Array = SettingsStore.gamepad_functions()

	for dev_v in pads:
		var dev := int(dev_v)
		var sx := Input.get_joy_axis(dev, JOY_AXIS_LEFT_X)
		var sy := Input.get_joy_axis(dev, JOY_AXIS_LEFT_Y)
		var stick := Vector2(sx, -sy) # +X = screen right, +Y = screen up/forward
		if stick.length() <= 0.16 and _event_sticks.has(dev):
			var ev_s: Vector2 = _event_sticks[dev]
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

	# Project screen-space stick/keys onto LIVE camera horizontal basis -> C++ match (X, Y)
	var dir_match := Vector2.ZERO
	if screen_v.length_squared() > 0.01:
		var cam_b := camera.global_transform.basis
		var fwd_w := Vector3(-cam_b.z.x, 0.0, -cam_b.z.z)
		fwd_w = fwd_w.normalized() if fwd_w.length_squared() > 1e-4 else Vector3(-1.0, 0.0, 0.0)
		var right_w := Vector3(cam_b.x.x, 0.0, cam_b.x.z)
		right_w = right_w.normalized() if right_w.length_squared() > 1e-4 else Vector3(0.0, 0.0, -1.0)
		var inv_b := actors.global_transform.basis.inverse()
		var fwd_m := inv_b * fwd_w
		var right_m := inv_b * right_w
		var dm := Vector2(
			fwd_m.x * screen_v.y + right_m.x * screen_v.x,
			fwd_m.y * screen_v.y + right_m.y * screen_v.x
		)
		if dm.length_squared() > 1e-4:
			dir_match = dm.normalized()
	runtime.set_keyboard_direction_override(true, dir_match)
	_drb_in_dir = dir_match
	var sprint_active := false

	# Forward all action buttons (fn 4..15) from BOTH keyboard and gamepad
	for fn in range(4, 16):
		var active := bool(_kb_actions.get(fn, false)) or _is_phys_fn_pressed(fn)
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
		if fn == 14:
			sprint_active = active
		runtime.set_button(fn, active)
	_drb_sprint = sprint_active


func _process(delta: float) -> void:
	if not _ready_done or runtime == null:
		return
	_sync_arena_inputs()
	if not sim_paused:
		if _out_reset_timer >= 0.0:
			_out_reset_timer -= minf(delta, 0.05)
			if _out_reset_timer <= 0.0:
				_reset_current()
				return
		var eff_scale: float = TIME_SCALES[time_scale_idx]
		if auto_slowmo and _auto_slowmo_active:
			eff_scale = minf(eff_scale, 0.15)
		_accum += minf(delta, 0.05) * eff_scale
		var steps := 0
		while _accum >= SIM_DT and steps < 6:
			_accum -= SIM_DT
			_advance_one_tick()
			steps += 1
	var alpha := 1.0 if (sim_paused or not _has_prev_vis) else clampf(_accum / SIM_DT, 0.0, 1.0)
	_sync_visuals(alpha, delta)


func _interp_pose(prev_p: Dictionary, cur_p: Dictionary, alpha: float) -> Dictionary:
	if prev_p.is_empty() or cur_p.is_empty() or alpha >= 0.999:
		return cur_p
	var p0: Vector3 = prev_p.get("pos", Vector3.ZERO)
	var p1: Vector3 = cur_p.get("pos", Vector3.ZERO)
	if p0.distance_squared_to(p1) > 2.25:
		return cur_p
	var prev_bones: Array = prev_p.get("bones", [])
	var cur_bones: Array = cur_p.get("bones", [])
	if prev_bones.size() != cur_bones.size() or cur_bones.is_empty():
		return cur_p
	var out: Dictionary = cur_p.duplicate(false)
	out["pos"] = p0.lerp(p1, alpha)
	var interp_bones: Array = []
	interp_bones.resize(cur_bones.size())
	for i in cur_bones.size():
		var pb: Dictionary = prev_bones[i]
		var cb: Dictionary = cur_bones[i]
		var qa: Quaternion = pb.get("rot", Quaternion.IDENTITY)
		var qb: Quaternion = cb.get("rot", Quaternion.IDENTITY)
		if qa.dot(qb) < 0.0:
			qb = -qb
		interp_bones[i] = {
			"name": cb.get("name", ""),
			"pos": (pb.get("pos", Vector3.ZERO) as Vector3).lerp(cb.get("pos", Vector3.ZERO) as Vector3, alpha),
			"rot": qa.slerp(qb, alpha).normalized(),
		}
	out["bones"] = interp_bones
	return out


func _sync_visuals(alpha: float = 1.0, delta: float = 0.016) -> void:
	var snap: Dictionary = runtime.get_snapshot()
	if snap.is_empty():
		return
	var cur_ball_pos: Vector3 = snap.get("ball_pos", Vector3.ZERO)
	var cur_ball_rot: Quaternion = snap.get("ball_rot", Quaternion.IDENTITY)
	var render_ball_pos := cur_ball_pos
	var render_ball_rot := cur_ball_rot
	if _has_prev_vis and alpha < 0.999 and _prev_ball_vis_pos.distance_squared_to(cur_ball_pos) < 4.0:
		render_ball_pos = _prev_ball_vis_pos.lerp(cur_ball_pos, alpha)
		var qr := cur_ball_rot
		if _prev_ball_vis_rot.dot(qr) < 0.0:
			qr = -qr
		render_ball_rot = _prev_ball_vis_rot.slerp(qr, alpha).normalized()

	var gk_pose_raw: Dictionary = runtime.get_player_pose(_gk_id)
	var striker_pose_raw: Dictionary = runtime.get_player_pose(_striker_id)
	var gk_pose_vis := _interp_pose(_prev_gk_pose, gk_pose_raw, alpha)
	var striker_pose_vis := _interp_pose(_prev_striker_pose, striker_pose_raw, alpha)

	actors.set_controlled_ids(runtime.get_human_player_ids())
	var vis_poses := {}
	if not gk_pose_vis.is_empty():
		vis_poses[_gk_id] = gk_pose_vis
	if not mode_cannon and not striker_pose_vis.is_empty():
		vis_poses[_striker_id] = striker_pose_vis
	actors.apply_poses(vis_poses, render_ball_pos)

	var snap_vis: Dictionary = snap.duplicate(false)
	snap_vis["ball_pos"] = render_ball_pos
	snap_vis["ball_rot"] = render_ball_rot
	actors.sync_ball(snap_vis)

	for entry in actors.actors:
		var aid := int(entry.get("id", -1))
		var body: Node3D = actors.actor_bodies.get(aid)
		if body != null:
			body.visible = (aid == _gk_id) or (not mode_cannon and aid == _striker_id)
	goal_nets.update()

	_update_markers(gk_pose_vis)
	_update_camera(gk_pose_vis, striker_pose_vis, snap_vis, delta)
	_update_hud_text(gk_pose_raw, striker_pose_raw, snap)


func _update_markers(gk_pose: Dictionary) -> void:
	var vis := show_markers and not gk_pose.is_empty()
	_m_palm_l.visible = vis
	_m_palm_r.visible = vis
	_m_ik_target.visible = vis
	_m_intercept.visible = vis
	if not vis:
		return
	var palms := _compute_gk_palms_raw(gk_pose)
	_m_palm_l.position = palms[0]
	_m_palm_r.position = palms[1]
	var ik_t: Vector3 = gk_pose.get("gk_ik_target_pos", Vector3.ZERO)
	var ic_t: Vector3 = gk_pose.get("gk_intercept_pos", Vector3.ZERO)
	var arm_w: float = float(gk_pose.get("gk_ik_arm_weight", 0.0))
	_m_ik_target.visible = vis and arm_w > 0.02 and ik_t.length_squared() > 0.1
	_m_intercept.visible = vis and ic_t.length_squared() > 0.1
	_m_ik_target.position = ik_t
	_m_intercept.position = ic_t


func _raw_to_world(raw_v: Vector3) -> Vector3:
	return actors.global_transform * raw_v


func _update_camera(gk_pose: Dictionary, striker_pose: Dictionary, snap: Dictionary, delta: float = 0.016) -> void:
	var gk_raw: Vector3 = gk_pose.get("pos", Vector3(53.5, 0.0, 0.0))
	var striker_raw: Vector3 = striker_pose.get("pos", Vector3(33.0, 0.0, 0.0))
	var ball_raw: Vector3 = snap.get("ball_pos", Vector3(45.0, 0.0, 0.11))

	var pivot_raw := Vector3(gk_raw.x, gk_raw.y, 1.15)
	if cam_preset == 0 and not mode_cannon:
		# Exact keeper_v2_lab.gd 3rd-person camera along goal -> striker axis so the goal stays centered!
		var goal_raw := Vector3(55.0, 0.0, 1.05)
		var from_goal := Vector2(striker_raw.x - goal_raw.x, striker_raw.y - goal_raw.y)
		if from_goal.length_squared() < 1.0:
			from_goal = Vector2(-1.0, 0.0)
		else:
			from_goal = from_goal.normalized()
		var back_2d := from_goal.rotated(_arena_cam_yaw)
		var cam_z := 1.45 + _arena_cam_dist * sin(_arena_cam_pitch)
		var cam_horiz := _arena_cam_dist * cos(_arena_cam_pitch)
		var cam_raw := Vector3(striker_raw.x + back_2d.x * cam_horiz, striker_raw.y + back_2d.y * cam_horiz, cam_z)
		var look_raw := striker_raw.lerp(goal_raw, 0.36) + Vector3(0.0, 0.0, 0.90)
		var target_w := _raw_to_world(cam_raw)
		var look_w := _raw_to_world(look_raw)
		if _snap_cam_next:
			camera.global_position = target_w
			_cam_look_w = look_w
			_snap_cam_next = false
		else:
			var dt_c := clampf(delta, 0.0, 0.05)
			camera.global_position = camera.global_position.lerp(target_w, 1.0 - exp(-9.5 * dt_c))
			_cam_look_w = _cam_look_w.lerp(look_w, 1.0 - exp(-14.0 * dt_c))
		camera.look_at(_cam_look_w, Vector3.UP)
		return

	if cam_preset == 0 and mode_cannon:
		pivot_raw = Vector3(lerpf(53.5, ball_raw.x, 0.20), lerpf(0.0, ball_raw.y, 0.25), 1.2)

	var pivot_w := _raw_to_world(pivot_raw)
	# In actors world frame: raw +X -> world -X (so toward goal is -X, facing goal from pitch is +X)
	var cos_p := cos(_orbit_pitch)
	var sin_p := sin(_orbit_pitch)
	var dir_w := Vector3(cos(_orbit_yaw) * cos_p, sin_p, sin(_orbit_yaw) * cos_p)
	camera.global_position = pivot_w + dir_w * _orbit_dist
	camera.look_at(pivot_w, Vector3.UP)


func _update_hud_text(gk_pose: Dictionary, striker_pose: Dictionary, snap: Dictionary) -> void:
	if _status_label == null:
		return
	var st := int(gk_pose.get("gk_state", -1))
	var arch := int(gk_pose.get("gk_archetype", 0))
	var anim := String(gk_pose.get("anim", "")).get_file()
	var frame := int(gk_pose.get("frame", 0))
	var arm_w := float(gk_pose.get("gk_ik_arm_weight", 0.0))
	var t_imp := float(gk_pose.get("gk_t_to_impact", 99.0))
	var held := (int(snap.get("ball_retainer", -1)) == _gk_id)
	var bvel: Vector3 = snap.get("ball_vel", Vector3.ZERO)
	var st_fn := int(striker_pose.get("function", 0))
	var st_anim := String(striker_pose.get("anim", "")).get_file()
	var st_fr := int(striker_pose.get("frame", 0))
	var eff_spd: float = minf(float(TIME_SCALES[time_scale_idx]), 0.15) if (auto_slowmo and _auto_slowmo_active) else float(TIME_SCALES[time_scale_idx])
	var slo_tag := " [AUTO-SLOWMO]" if (auto_slowmo and _auto_slowmo_active) else ""
	_status_label.text = (
		"Камера: %s | Скорость: %.2fx%s | Tick: %d\n" +
		"GK: %s | Arch: %s | Clip: %s (f=%d) | Held: %s\n" +
		"Striker: fn=%d | Clip: %s (f=%d)\n" +
		"IK w=%.2f | tImpact=%.2fs | Ball=%.1f m/s | Δpalm=%.1fcm (peak %.1fcm) | Δball=%.1fcm (peak %.1fcm)"
	) % [
		CAM_NAMES[cam_preset], eff_spd, slo_tag, _sim_ticks,
		GK_STATE_NAMES.get(st, str(st)), ARCH_NAMES.get(arch, str(arch)),
		anim, frame, str(held),
		st_fn, st_anim, st_fr,
		arm_w, clampf(t_imp, -9.99, 9.99), bvel.length(),
		_last_palm_jump_cm, _peak_palm_jump_cm, _last_ball_jump_cm, _peak_ball_jump_cm
	]
	if _log_label != null:
		_log_label.text = "\n".join(_contact_event_log)


func _input(event: InputEvent) -> void:
	if not _ready_done:
		return
	if event is InputEventMouseButton:
		var mb := event as InputEventMouseButton
		if mb.button_index == MOUSE_BUTTON_RIGHT:
			_dragging_rmb = mb.pressed
		elif mb.pressed and mb.button_index == MOUSE_BUTTON_WHEEL_UP:
			if cam_preset == 0 and not mode_cannon:
				_arena_cam_dist = clampf(_arena_cam_dist * 0.88, 4.5, 24.0)
			else:
				_orbit_dist = clampf(_orbit_dist - 0.8, 3.0, 32.0)
		elif mb.pressed and mb.button_index == MOUSE_BUTTON_WHEEL_DOWN:
			if cam_preset == 0 and not mode_cannon:
				_arena_cam_dist = clampf(_arena_cam_dist * 1.14, 4.5, 24.0)
			else:
				_orbit_dist = clampf(_orbit_dist + 0.8, 3.0, 32.0)
		return
	if event is InputEventMouseMotion and _dragging_rmb:
		var mm := event as InputEventMouseMotion
		if cam_preset == 0 and not mode_cannon:
			_arena_cam_yaw = clampf(_arena_cam_yaw - mm.relative.x * 0.006, -1.35, 1.35)
			_arena_cam_pitch = clampf(_arena_cam_pitch + mm.relative.y * 0.005, 0.06, 0.72)
		else:
			_orbit_yaw -= mm.relative.x * 0.008
			_orbit_pitch = clampf(_orbit_pitch + mm.relative.y * 0.006, 0.03, 1.15)
		return

	if event is InputEventJoypadButton:
		var jb := event as InputEventJoypadButton
		if jb.pressed and jb.button_index == JOY_BUTTON_BACK:
			_reset_current()
		elif jb.pressed and jb.button_index == JOY_BUTTON_LEFT_STICK:
			_apply_cam_preset(4 if cam_preset != 4 else 0)
		return
	if event is InputEventJoypadMotion:
		var jm := event as InputEventJoypadMotion
		if jm.axis == JOY_AXIS_LEFT_X or jm.axis == JOY_AXIS_LEFT_Y:
			var cur: Vector2 = _event_sticks.get(jm.device, Vector2.ZERO)
			if jm.axis == JOY_AXIS_LEFT_X:
				cur.x = jm.axis_value
			else:
				cur.y = jm.axis_value
			_event_sticks[jm.device] = cur
		return

	if not (event is InputEventKey):
		return
	var ke := event as InputEventKey
	if ke.echo:
		return

	# Lab hotkeys on press
	if ke.pressed:
		match ke.keycode:
			KEY_TAB:
				_toggle_mode()
				return
			KEY_SPACE, KEY_P:
				_toggle_pause()
				return
			KEY_PERIOD:
				_step_single_tick()
				return
			KEY_BRACKETLEFT:
				time_scale_idx = maxi(0, time_scale_idx - 1)
				_refresh_buttons()
				return
			KEY_BRACKETRIGHT:
				time_scale_idx = mini(TIME_SCALES.size() - 1, time_scale_idx + 1)
				_refresh_buttons()
				return
			KEY_M:
				auto_slowmo = not auto_slowmo
				_auto_slowmo_active = false
				_refresh_buttons()
				return
			KEY_C:
				_apply_cam_preset((cam_preset + 1) % CAM_NAMES.size())
				return
			KEY_V:
				show_markers = not show_markers
				_refresh_buttons()
				return
			KEY_R:
				_reset_current()
				return
			KEY_F9:
				_dump_recent_ring_telemetry()
				return
			KEY_1, KEY_2, KEY_3, KEY_4, KEY_5, KEY_6, KEY_7, KEY_8, KEY_9:
				_fire_preset(int(ke.keycode) - int(KEY_1))
				return
			KEY_0:
				_fire_preset(9)
				return
			KEY_K:
				_enter_distribute_demo("drop_kick")
				return
			KEY_O:
				_enter_distribute_demo("overhand")
				return
			KEY_L:
				_enter_distribute_demo("roll")
				return

	# Record keyboard bindings for camera-relative _sync_arena_inputs()
	if not mode_cannon:
		for fn_v in SettingsStore.functions_for_key(ke.keycode):
			var fn := int(fn_v)
			if fn >= 0 and fn <= 3:
				_held_dirs[fn] = ke.pressed
			elif fn >= 4 and fn <= 15:
				_kb_actions[fn] = ke.pressed
		if ke.keycode == KEY_SHIFT:
			_kb_actions[14] = ke.pressed
