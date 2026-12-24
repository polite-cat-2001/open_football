extends Node3D
# Interactive Penalty Shootout & Goalkeeper Dive Lab (scenes/lab/penalty_lab.tscn).
# Playable penalty shootout (alternating: you shoot vs AI keeper, then AI shoots
# while you choose the dive corner) with live A/B toggles for penalty dive physics,
# animation selection, slow-motion, camera angles, and decomposed speed telemetry.
# All experimental C++ flags default to OFF so normal matches stay untouched.

const RUNTIME_SCENE := preload("res://scenes/gpf_runtime.tscn")
const MATCH_FIXTURE := preload("res://tests/match_package_fixture.gd")

const PHASE_NAMES := {
	0: "Неактивна",
	1: "Подготовка",
	2: "Прицел",
	3: "Полёт мяча",
	4: "Пауза исхода",
	5: "Празднование",
	6: "Завершена",
	7: "Переход",
}

const OUTCOME_NAMES := {
	0: "—",
	1: "ГОЛ",
	2: "СЕЙВ",
	3: "ПРОМАХ",
}

const SAVE_PART_NAMES := {
	0: "—",
	1: "РУКА",
	2: "ТЕЛО",
	3: "НОГА",
}

const ZONE_NAMES := {
	-1: "Авто",
	0: "Низ-Л",
	1: "Сред-Л",
	2: "Верх-Л",
	3: "Низ-П",
	4: "Сред-П",
	5: "Верх-П",
	6: "Центр",
}

const DRIVE_MODE_NAMES := [
	"0: Сложение (как сейчас)",
	"1: Выкл (чистый клип)",
	"2: Ограничение скорости",
]

const CAM_PRESETS := [
	{"name": "Игра",       "mode": "game",  "dist": 16.0, "height": 2.4,  "yaw": 0.0,      "fov": 45.0},
	{"name": "Спереди",    "mode": "orbit", "dist": 8.5,  "height": 1.8,  "yaw": 0.0,      "fov": 42.0},
	{"name": "Сбоку",      "mode": "orbit", "dist": 9.5,  "height": 1.35, "yaw": PI * 0.5, "fov": 40.0},
	{"name": "За воротами","mode": "orbit", "dist": 6.5,  "height": 2.1,  "yaw": PI,       "fov": 46.0},
]

@onready var camera: Camera3D = $Camera3D
@onready var sun: DirectionalLight3D = $Sun
@onready var fill_light: DirectionalLight3D = $FillLight
@onready var environment_view: GpfEnvironment = $Environment
@onready var actors: GpfActors = $Actors
@onready var goal_nets: GpfGoalNets = $GoalNets
@onready var camera_rig: GpfCameraRig = $CameraRig
@onready var shootout_view: GpfShootoutView = $ShootoutView

var runtime: Node = null
var started: bool = false
var paused: bool = false
var input_slots: Dictionary = {}

# Playable shootout by default: Team 0 = human (shoots & dives), Team 1 = AI.
var _auto_shoot: bool = false
var _auto_loop: bool = true
var _use_gamepad: bool = false

# Camera state (default 0 = Game shootout camera via GpfCameraRig, rock-solid)
var _cam_preset_idx: int = 0
var _cam_mode: String = "game"
var _cam_dist: float = 8.5
var _cam_height: float = 1.8
var _cam_yaw: float = 0.0
var _cam_fov: float = 42.0
var _dragging_orbit: bool = false

# Penalty dive debug toggles (defaults = Current game behavior)
var _allow_mixamo: bool = true
var _skip_compact_blocks: bool = false
var _best_fit_clip: bool = false
var _ignore_fwd_offset: bool = false
var _disable_synth_smuggle: bool = false
var _drive_mode: int = 0
var _drive_speed: float = 4.5
var _stop_on_ground: bool = false
var _fix_center_no_air_catch: bool = false
var _real_contact_save: bool = false
var _penalty_real_ik: bool = false
var _foot_save_ik: bool = false
var _fix_get_up_after_dive: bool = false
var _forced_dive_zone: int = -1
var _show_markers: bool = false
var _active_preset_name: String = "Текущий (скольжение)"

# Per-kick telemetry
var _kick_counter: int = 0
var _last_phase: int = -1
var _last_outcome_counter: int = 0
var _kick_start_pos: Vector3 = Vector3.ZERO
var _kick_peak_total_v: float = 0.0
var _kick_peak_anim_v: float = 0.0
var _kick_peak_drive_v: float = 0.0
var _kick_max_dy: float = 0.0
var _kick_dive_anim: String = ""
var _kick_zone: int = -1
var _kick_logged: bool = false
var _kick_history: Array[String] = []
var _trail_points: PackedVector3Array = PackedVector3Array()
var _restarting_series: bool = false

# 3D markers
var _marker_root: Node3D
var _body_target_dot: MeshInstance3D
var _clip_target_dot: MeshInstance3D
var _trail_mesh_inst: MeshInstance3D
var _trail_mesh: ImmediateMesh
var _trail_mat: StandardMaterial3D

# UI refs
var _ui_layer: CanvasLayer
var _btn_pause: Button
var _chk_auto_shoot: CheckBox
var _chk_allow_mixamo: CheckBox
var _chk_skip_compact: CheckBox
var _chk_best_fit: CheckBox
var _chk_ignore_fwd: CheckBox
var _chk_no_smuggle: CheckBox
var _chk_stop_ground: CheckBox
var _chk_fix_center_air: CheckBox
var _chk_real_contact: CheckBox
var _chk_pen_real_ik: CheckBox
var _chk_foot_save_ik: CheckBox
var _chk_fix_get_up: CheckBox
var _chk_markers: CheckBox
var _sld_drive_speed: HSlider
var _lbl_drive_speed: Label
var _lbl_drive_mode: Label
var _lbl_zone_cur: Label
var _lbl_turn: Label
var _charge_bg: ColorRect
var _charge_fill: ColorRect
var _lbl_telemetry: Label
var _lbl_history: Label
var _updating_ui: bool = false


func _ready() -> void:
	var music := get_node_or_null("/root/UiMusic")
	if music != null and music.has_method("set_match_active"):
		music.set_match_active(true)

	_use_gamepad = false
	_build_ui()
	_build_markers()

	if not _start_runtime():
		if _lbl_telemetry != null:
			_lbl_telemetry.text = "ОШИБКА: не удалось запустить GpfRuntimeNode."
		return

	_apply_cam_preset(0)
	_apply_debug_config()
	started = true


func _exit_tree() -> void:
	if runtime != null and is_instance_valid(runtime):
		if runtime.has_method("set_sim_time_scale"):
			runtime.set_sim_time_scale(1.0)
		if runtime.has_method("set_penalty_dive_debug"):
			runtime.set_penalty_dive_debug({
				"allow_mixamo": true,
				"skip_compact_blocks": false,
				"best_fit_clip": false,
				"ignore_forward_penalty_offset": false,
				"disable_synthetic_smuggle": false,
				"drive_mode": 0,
				"drive_speed": 4.5,
				"stop_drive_on_ground": false,
				"fix_center_no_air_catch": false,
				"real_contact_save": false,
				"penalty_real_ik": false,
				"foot_save_ik": false,
				"fix_get_up_after_dive": false,
				"forced_dive_zone": -1,
			})
		if runtime.has_method("stop_match"):
			runtime.stop_match()


func _apply_controller_mode() -> void:
	input_slots.clear()
	if runtime == null:
		return
	if _auto_shoot:
		runtime.set_human_control(false)
		runtime.set_controller_setup([])
		return
	runtime.set_human_control(true)
	var entries: Array = []
	if _use_gamepad and not Input.get_connected_joypads().is_empty():
		var joy_id := int(Input.get_connected_joypads()[0])
		entries.append({"side": "home", "kind": "gamepad", "device": joy_id})
	else:
		entries.append({"side": "home", "kind": "keyboard", "device": InputSetup.KEYBOARD_DEVICE})
	var applied := InputSetup.apply_to_runtime(runtime, entries)
	input_slots = applied.get("slots", {})


func _start_runtime() -> bool:
	var existing := get_tree().get_nodes_in_group("gpf_runtime")
	if not existing.is_empty():
		runtime = existing[0]
	else:
		runtime = RUNTIME_SCENE.instantiate()
		runtime.set("auto_start_match", false)
		runtime.add_to_group("gpf_runtime")
		add_child(runtime)

	if runtime == null:
		push_error("PenaltyLab: GpfRuntimeNode unavailable")
		return false

	runtime.set_manual_step(false)
	if not runtime.is_runtime_ready():
		runtime.start_runtime_now()
	if not runtime.is_runtime_ready():
		push_error("PenaltyLab: runtime failed: " + str(runtime.get_last_error()))
		return false

	var pkg: Dictionary = MATCH_FIXTURE.build("", 7633, 8590, {"duration": 0.0})
	if pkg.is_empty():
		push_error("PenaltyLab: failed to build match package")
		return false

	runtime.set_match_package(pkg)
	_apply_controller_mode()
	if not runtime.restart_match():
		push_error("PenaltyLab: restart_match failed: " + str(runtime.get_last_error()))
		return false

	environment_view.setup(runtime, sun, fill_light)
	environment_view.setup_pitch()
	environment_view.finish_pitch_maps()

	goal_nets.setup(runtime, environment_view)
	goal_nets.build_dynamic()

	actors.setup(runtime)
	actors.set_match_kits(pkg)
	actors.set_labels_visible(false)

	camera_rig.setup(camera, actors)
	shootout_view.setup()

	var all_ids: Array = runtime.get_player_ids()
	actors.spawn(all_ids)

	var outfield_id := -1
	for entry in all_ids:
		if int(entry.get("team", -1)) == 0 and String(entry.get("role", "")) == "player":
			outfield_id = int(entry.get("id", -1))
			break
	if outfield_id < 0:
		push_error("PenaltyLab: no outfield player found")
		return false

	# Enter the penalty shootout cleanly.
	runtime.set_manual_step(true)
	runtime.start_open_play(outfield_id)
	runtime.step_fixed(120)
	runtime.debug_force_shootout()
	runtime.step_fixed(5)
	runtime.set_manual_step(paused)
	return true


func _raw_to_world(raw: Vector3) -> Vector3:
	return actors.transform * raw


func _process(delta: float) -> void:
	if not started or runtime == null:
		return

	var current_ids: Array = runtime.get_human_player_ids()
	if not current_ids.is_empty():
		actors.set_controlled_ids(current_ids)

	var snap: Dictionary = runtime.get_snapshot()
	if snap.is_empty():
		return

	var poses: Dictionary = actors.apply_runtime()
	actors.sync_ball(snap)
	actors.update_reticle(snap)
	goal_nets.update()
	shootout_view.update(snap, delta)

	var info: Dictionary = runtime.get_penalty_dive_debug_info()
	_track_kick_telemetry(snap, info)
	_update_camera(snap)
	_update_charge_bar(snap, poses)
	_update_markers_and_ui(snap, info)

	# Auto-start a fresh 5-kick shootout after the decisive celebration ends.
	var phase := int(snap.get("shootout_phase", 0))
	if phase != 6 and not bool(snap.get("game_over", false)):
		_restarting_series = false
	elif _auto_loop and not paused and not _restarting_series:
		_restarting_series = true
		shootout_view.reset()
		runtime.debug_restart_shootout()


func _input(event: InputEvent) -> void:
	if not started or runtime == null:
		return

	if event is InputEventMouseButton:
		var mb := event as InputEventMouseButton
		if mb.button_index == MOUSE_BUTTON_RIGHT:
			_dragging_orbit = mb.pressed
		elif mb.pressed and mb.button_index == MOUSE_BUTTON_WHEEL_UP and _cam_mode == "orbit":
			_cam_dist = clampf(_cam_dist * 0.88, 2.5, 28.0)
		elif mb.pressed and mb.button_index == MOUSE_BUTTON_WHEEL_DOWN and _cam_mode == "orbit":
			_cam_dist = clampf(_cam_dist * 1.14, 2.5, 28.0)
		return

	if event is InputEventMouseMotion and _dragging_orbit:
		var mm := event as InputEventMouseMotion
		if _cam_mode == "game":
			_apply_cam_preset(1)
		_cam_yaw -= mm.relative.x * 0.008
		_cam_height = clampf(_cam_height + mm.relative.y * 0.02, 0.3, 12.0)
		return

	# Route gamepad events identically to gpf_slice.gd
	if not _auto_shoot and InputSetup.window_focused(self):
		if event is InputEventJoypadButton:
			var joy := event as InputEventJoypadButton
			var device := int(joy.device)
			if input_slots.has(device):
				runtime.set_gamepad_button(int(input_slots[device]), int(joy.button_index), joy.pressed)
			return
		if event is InputEventJoypadMotion:
			var motion := event as InputEventJoypadMotion
			var device := int(motion.device)
			if input_slots.has(device):
				runtime.set_gamepad_axis(int(input_slots[device]), int(motion.axis), motion.axis_value)
			return

	if event is InputEventKey:
		var k := event as InputEventKey
		if k.echo:
			return
		# Lab hotkeys (do not steal gameplay keys from SettingsStore)
		if k.pressed:
			match k.keycode:
				KEY_F5:
					_next_kick()
					return
				KEY_F6:
					_restart_series()
					return
				KEY_F8:
					_toggle_pause()
					return
				KEY_F9:
					_step_one_tick()
					return
				KEY_1:
					_apply_cam_preset(0)
					return
				KEY_2:
					_apply_cam_preset(1)
					return
				KEY_3:
					_apply_cam_preset(2)
					return
				KEY_4:
					_apply_cam_preset(3)
					return

		# Forward gameplay keys using the player's exact SettingsStore bindings
		if not _auto_shoot:
			var functions := SettingsStore.functions_for_key(k.keycode)
			for fn in functions:
				runtime.set_button(int(fn), k.pressed)


func _next_kick() -> void:
	if runtime == null:
		return
	shootout_view.reset()
	runtime.debug_next_shootout_kick()
	_reset_kick_trackers()


func _restart_series() -> void:
	if runtime == null:
		return
	shootout_view.reset()
	runtime.debug_restart_shootout()
	_kick_history.clear()
	_kick_counter = 0
	_reset_kick_trackers()


func _rebind_and_restart_shootout() -> void:
	if runtime == null:
		return
	_apply_controller_mode()
	runtime.restart_match()
	var all_ids: Array = runtime.get_player_ids()
	var outfield_id := -1
	for entry in all_ids:
		if int(entry.get("team", -1)) == 0 and String(entry.get("role", "")) == "player":
			outfield_id = int(entry.get("id", -1))
			break
	if outfield_id >= 0:
		runtime.set_manual_step(true)
		runtime.start_open_play(outfield_id)
		runtime.step_fixed(120)
		runtime.debug_force_shootout()
		runtime.step_fixed(5)
		runtime.set_manual_step(paused)
	shootout_view.reset()
	_kick_history.clear()
	_kick_counter = 0
	_reset_kick_trackers()
	_apply_debug_config()


func _toggle_pause() -> void:
	paused = not paused
	runtime.set_manual_step(paused)
	if _btn_pause != null:
		_btn_pause.text = "Пуск (F8)" if paused else "Пауза (F8)"


func _step_one_tick() -> void:
	if not paused:
		_toggle_pause()
	runtime.step_fixed(1)


func _apply_cam_preset(idx: int) -> void:
	_cam_preset_idx = clampi(idx, 0, CAM_PRESETS.size() - 1)
	var p: Dictionary = CAM_PRESETS[_cam_preset_idx]
	_cam_mode = String(p["mode"])
	_cam_dist = float(p["dist"])
	_cam_height = float(p["height"])
	_cam_yaw = float(p["yaw"])
	_cam_fov = float(p["fov"])


func _update_camera(snap: Dictionary) -> void:
	if camera == null:
		return
	if _cam_mode == "game":
		camera_rig.update(snap)
		return

	# Anchor alternate lab cameras steadily to the goal center (zero keeper-tracking jitter).
	var goal_x := float(snap.get("shootout_goal_x", -55.0))
	if absf(goal_x) < 10.0:
		goal_x = -55.0
	var goal_sign := 1.0 if goal_x > 0.0 else -1.0
	var focus := _raw_to_world(Vector3(goal_x, 0.0, 1.05))
	var spot_w := _raw_to_world(Vector3(goal_x - goal_sign * 11.0, 0.0, 1.05))
	var fwd := spot_w - focus
	fwd.y = 0.0
	fwd = fwd.normalized() if fwd.length_squared() > 1e-4 else Vector3(1.0, 0.0, 0.0)
	var side := Vector3.UP.cross(fwd).normalized()

	var dir_horiz := fwd * cos(_cam_yaw) + side * sin(_cam_yaw)
	camera.global_position = focus + dir_horiz * _cam_dist + Vector3(0.0, _cam_height, 0.0)
	camera.look_at(focus, Vector3.UP)
	camera.fov = _cam_fov
	camera.near = 0.08
	camera.far = 250.0


func _update_charge_bar(snap: Dictionary, poses: Dictionary) -> void:
	if _charge_bg == null or _charge_fill == null:
		return
	var ratio := float(snap.get("charge_ratio", 0.0))
	var player_id := int(snap.get("charge_player_id", -1))
	if ratio <= 0.0 or player_id < 0:
		_charge_bg.visible = false
		return
	var pose: Dictionary = poses.get(player_id, {})
	var root: Vector3 = pose.get("pos", Vector3.INF)
	if not root.is_finite():
		_charge_bg.visible = false
		return
	var anchor := actors.global_transform * Vector3(root.x, root.y, 2.45)
	if camera.is_position_behind(anchor):
		_charge_bg.visible = false
		return
	var screen := camera.unproject_position(anchor)
	_charge_bg.position = Vector2(screen.x - 42.0, screen.y - 26.0)
	_charge_fill.size.x = clampf(ratio, 0.0, 1.0) * 80.0
	_charge_fill.color = Color(0.25, 0.95, 0.35).lerp(Color(1.0, 0.25, 0.15), clampf(ratio, 0.0, 1.0))
	_charge_bg.visible = true


func _reset_kick_trackers() -> void:
	_kick_peak_total_v = 0.0
	_kick_peak_anim_v = 0.0
	_kick_peak_drive_v = 0.0
	_kick_max_dy = 0.0
	_kick_dive_anim = ""
	_kick_zone = -1
	_kick_logged = false
	_trail_points.clear()


func _track_kick_telemetry(snap: Dictionary, info: Dictionary) -> void:
	var phase := int(snap.get("shootout_phase", 0))
	var gk_pos: Vector3 = info.get("keeper_pos", Vector3.ZERO)
	if phase == 2 and _last_phase != 2:
		_reset_kick_trackers()
		_kick_start_pos = gk_pos
	elif phase == 2:
		_kick_start_pos = gk_pos

	if phase == 3 and _last_phase != 3:
		_kick_counter += 1
		_kick_logged = false
		_trail_points.clear()

	if phase == 3 or phase == 4:
		var gk_fn := int(info.get("keeper_function", 0))
		var gk_anim := String(info.get("keeper_anim", ""))
		if gk_fn == 9 and _kick_dive_anim.is_empty():
			_kick_dive_anim = gk_anim.get_file()
		var gk_vel: Vector3 = info.get("keeper_vel", Vector3.ZERO)
		var total_lat_v := absf(gk_vel.y)
		var anim_v := absf(float(info.get("anim_lat_speed_mps", 0.0)))
		var drive_v := absf(float(info.get("drive_speed_mps", 0.0)))
		var dy := gk_pos.y - _kick_start_pos.y

		if total_lat_v > _kick_peak_total_v: _kick_peak_total_v = total_lat_v
		if anim_v > _kick_peak_anim_v: _kick_peak_anim_v = anim_v
		if drive_v > _kick_peak_drive_v: _kick_peak_drive_v = drive_v
		if absf(dy) > absf(_kick_max_dy): _kick_max_dy = dy
		if bool(info.get("dive_pending", false)):
			_kick_zone = int(info.get("dive_zone", -1))

		var gk_w := _raw_to_world(Vector3(gk_pos.x, gk_pos.y, 0.08))
		if _trail_points.is_empty() or _trail_points[_trail_points.size() - 1].distance_to(gk_w) > 0.08:
			if _trail_points.size() < 120:
				_trail_points.append(gk_w)

	var out_cnt := int(snap.get("shootout_outcome_counter", 0))
	if out_cnt != _last_outcome_counter and out_cnt > 0 and not _kick_logged:
		_last_outcome_counter = out_cnt
		_kick_logged = true
		var out_code := int(snap.get("shootout_outcome", 0))
		var outcome: String = OUTCOME_NAMES.get(out_code, "?")
		if out_code == 2:
			var part_code := int(info.get("last_save_part", 0))
			if part_code > 0:
				outcome += "(%s)" % String(SAVE_PART_NAMES.get(part_code, "?"))
		var zname: String = ZONE_NAMES.get(_kick_zone, "?")
		var aname := _kick_dive_anim if not _kick_dive_anim.is_empty() else "none"
		var line := "#%d %-5s | %-24s | v=%.1f (a=%.1f d=%.1f) | dy=%+.2f | %s" % [
			_kick_counter, zname, aname.left(24),
			_kick_peak_total_v, _kick_peak_anim_v, _kick_peak_drive_v,
			_kick_max_dy, outcome
		]
		_kick_history.push_front(line)
		if _kick_history.size() > 6:
			_kick_history.resize(6)

	_last_phase = phase


func _update_markers_and_ui(snap: Dictionary, info: Dictionary) -> void:
	if _marker_root != null:
		_marker_root.visible = _show_markers
	if _show_markers:
		var dive_pending := bool(info.get("dive_pending", false))
		var dt_raw: Vector3 = info.get("dive_target", Vector3.ZERO)
		var ct_raw: Vector3 = info.get("dive_clip_target", Vector3.ZERO)
		var has_targets := dt_raw.length_squared() > 1.0
		_body_target_dot.visible = has_targets
		_clip_target_dot.visible = has_targets
		if has_targets:
			_body_target_dot.global_position = _raw_to_world(dt_raw)
			_clip_target_dot.global_position = _raw_to_world(ct_raw)

		_trail_mesh.clear_surfaces()
		if _trail_points.size() >= 2:
			_trail_mat.albedo_color = Color(1.0, 0.35, 0.2) if dive_pending else Color(0.25, 0.95, 0.45)
			_trail_mesh.surface_begin(Mesh.PRIMITIVE_LINE_STRIP, _trail_mat)
			for pt in _trail_points:
				_trail_mesh.surface_add_vertex(pt)
			_trail_mesh.surface_end()

	if _lbl_turn != null:
		var phase := int(snap.get("shootout_phase", 0))
		var taker_team := int(snap.get("shootout_taker_team", -1))
		if _auto_shoot:
			_lbl_turn.text = "АВТО-СЕРИЯ (ИИ против ИИ)"
			_lbl_turn.add_theme_color_override("font_color", Color(0.7, 0.85, 1.0))
		elif phase == 2 or phase == 1:
			if taker_team == 0:
				_lbl_turn.text = "ТВОЙ УДАР — целься и бей"
				_lbl_turn.add_theme_color_override("font_color", Color(0.35, 1.0, 0.45))
			else:
				_lbl_turn.text = "ТВОЙ СЕЙВ — держи направление угла для прыжка"
				_lbl_turn.add_theme_color_override("font_color", Color(1.0, 0.82, 0.25))
		else:
			_lbl_turn.text = "Серия пенальти (%s)" % PHASE_NAMES.get(phase, "")
			_lbl_turn.add_theme_color_override("font_color", Color(0.85, 0.88, 0.92))

	if _lbl_telemetry != null:
		var phase := int(snap.get("shootout_phase", 0))
		var phase_txt: String = PHASE_NAMES.get(phase, "?")
		var z_txt: String = ZONE_NAMES.get(int(info.get("dive_zone", -1)), "?")
		var guessed_txt := "ДА" if bool(info.get("dive_guessed", false)) else "нет"
		var aname := String(info.get("keeper_anim", "—")).get_file()
		var fr := int(info.get("keeper_frame", 0))
		var fc := int(info.get("keeper_frame_count", 0))
		var tf := int(info.get("keeper_touch_frame", -1))
		var gk_vel: Vector3 = info.get("keeper_vel", Vector3.ZERO)
		var anim_v := float(info.get("anim_lat_speed_mps", 0.0))
		var drive_v := float(info.get("drive_speed_mps", 0.0))
		var smg_cm := float(info.get("keeper_smuggle_m", 0.0)) * 100.0
		var drv_tot := float(info.get("drive_offset_total_m", 0.0))
		var pelvis_z := 0.96 + float(info.get("keeper_root_z", 0.0))
		var save_part: String = SAVE_PART_NAMES.get(int(info.get("last_save_part", 0)), "—")

		_lbl_telemetry.text = (
			"Пресет: %s  |  Скорость: %.2fx  |  FPS: %d\n"
			+ "Удар #%d  |  Фаза: %s  |  Угол: %s (угадал: %s)\n"
			+ "Клип ГК: %s  |  Контакт: %s\n"
			+ "Кадр: %d / %d (контакт %d)  |  Высота таза: %.2f м\n"
			+ "Сейчас: всего=%.1f | клип=%.1f | тяга=%.1f м/с\n"
			+ "Пик:    всего=%.1f | клип=%.1f | тяга=%.1f м/с\n"
			+ "Сдвиг:  dy=%+.2f м | тяга=%.2f м | smuggle=%.0f см"
		) % [
			_active_preset_name, float(info.get("sim_time_scale", 1.0)), Engine.get_frames_per_second(),
			_kick_counter, phase_txt, z_txt, guessed_txt,
			aname if not aname.is_empty() else "—", save_part,
			fr, fc, tf, pelvis_z,
			absf(gk_vel.y), anim_v, drive_v,
			_kick_peak_total_v, _kick_peak_anim_v, _kick_peak_drive_v,
			_kick_max_dy, drv_tot, smg_cm,
		]

	if _lbl_history != null:
		_lbl_history.text = "Последние удары:\n" + ("\n".join(_kick_history) if not _kick_history.is_empty() else "  (бей / лови для записи)")


func _apply_debug_config() -> void:
	if runtime != null and runtime.has_method("set_penalty_dive_debug"):
		runtime.set_penalty_dive_debug({
			"allow_mixamo": _allow_mixamo,
			"skip_compact_blocks": _skip_compact_blocks,
			"best_fit_clip": _best_fit_clip,
			"ignore_forward_penalty_offset": _ignore_fwd_offset,
			"disable_synthetic_smuggle": _disable_synth_smuggle,
			"drive_mode": _drive_mode,
			"drive_speed": _drive_speed,
			"stop_drive_on_ground": _stop_on_ground,
			"fix_center_no_air_catch": _fix_center_no_air_catch,
			"real_contact_save": _real_contact_save,
			"penalty_real_ik": _penalty_real_ik,
			"foot_save_ik": _foot_save_ik,
			"fix_get_up_after_dive": _fix_get_up_after_dive,
			"forced_dive_zone": _forced_dive_zone,
		})
	_sync_ui_from_state()


func apply_preset(preset_id: String) -> void:
	match preset_id:
		"current":
			_active_preset_name = "Текущий (скольжение)"
			_allow_mixamo = true
			_skip_compact_blocks = false
			_best_fit_clip = false
			_ignore_fwd_offset = false
			_disable_synth_smuggle = false
			_drive_mode = 0
			_drive_speed = 4.5
			_stop_on_ground = false
			_fix_center_no_air_catch = false
			_real_contact_save = false
			_penalty_real_ik = false
			_foot_save_ik = false
			_fix_get_up_after_dive = false
		"legacy":
			_active_preset_name = "Исходные 090_*"
			_allow_mixamo = false
			_skip_compact_blocks = true
			_best_fit_clip = true
			_ignore_fwd_offset = false
			_disable_synth_smuggle = false
			_drive_mode = 0
			_drive_speed = 4.5
			_stop_on_ground = false
			_fix_center_no_air_catch = false
			_real_contact_save = false
			_penalty_real_ik = false
			_foot_save_ik = false
			_fix_get_up_after_dive = false
		"fixed":
			_active_preset_name = "Исправленный Mixamo + IK"
			_allow_mixamo = true
			_skip_compact_blocks = true
			_best_fit_clip = true
			_ignore_fwd_offset = true
			_disable_synth_smuggle = true
			_drive_mode = 2
			_drive_speed = 4.5
			_stop_on_ground = true
			_fix_center_no_air_catch = true
			_real_contact_save = true
			_penalty_real_ik = true
			_foot_save_ik = true
			_fix_get_up_after_dive = true
		"pure":
			_active_preset_name = "Чистая анимация + IK"
			_allow_mixamo = true
			_skip_compact_blocks = true
			_best_fit_clip = true
			_ignore_fwd_offset = true
			_disable_synth_smuggle = true
			_drive_mode = 1
			_drive_speed = 4.5
			_stop_on_ground = true
			_fix_center_no_air_catch = true
			_real_contact_save = true
			_penalty_real_ik = true
			_foot_save_ik = true
			_fix_get_up_after_dive = true
	_apply_debug_config()


func _sync_ui_from_state() -> void:
	_updating_ui = true
	if _chk_allow_mixamo != null: _chk_allow_mixamo.button_pressed = _allow_mixamo
	if _chk_skip_compact != null: _chk_skip_compact.button_pressed = _skip_compact_blocks
	if _chk_best_fit != null: _chk_best_fit.button_pressed = _best_fit_clip
	if _chk_ignore_fwd != null: _chk_ignore_fwd.button_pressed = _ignore_fwd_offset
	if _chk_no_smuggle != null: _chk_no_smuggle.button_pressed = _disable_synth_smuggle
	if _chk_stop_ground != null: _chk_stop_ground.button_pressed = _stop_on_ground
	if _chk_fix_center_air != null: _chk_fix_center_air.button_pressed = _fix_center_no_air_catch
	if _chk_real_contact != null: _chk_real_contact.button_pressed = _real_contact_save
	if _chk_pen_real_ik != null: _chk_pen_real_ik.button_pressed = _penalty_real_ik
	if _chk_foot_save_ik != null: _chk_foot_save_ik.button_pressed = _foot_save_ik
	if _chk_fix_get_up != null: _chk_fix_get_up.button_pressed = _fix_get_up_after_dive
	if _sld_drive_speed != null: _sld_drive_speed.value = _drive_speed
	if _lbl_drive_speed != null: _lbl_drive_speed.text = "Скорость / лимит тяги = %.2f м/с" % _drive_speed
	if _lbl_drive_mode != null: _lbl_drive_mode.text = "Режим тяги: %s" % DRIVE_MODE_NAMES[_drive_mode]
	if _lbl_zone_cur != null: _lbl_zone_cur.text = "Принуд. угол ГК: %s" % ZONE_NAMES.get(_forced_dive_zone, "Авто")
	_updating_ui = false


func _build_markers() -> void:
	_marker_root = Node3D.new()
	_marker_root.name = "PenaltyMarkers"
	add_child(_marker_root)

	var sp := SphereMesh.new()
	sp.radius = 0.12
	sp.height = 0.24

	var mat_body := StandardMaterial3D.new()
	mat_body.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	mat_body.albedo_color = Color(1.0, 0.85, 0.15)
	mat_body.no_depth_test = true
	_body_target_dot = MeshInstance3D.new()
	_body_target_dot.mesh = sp
	_body_target_dot.material_override = mat_body
	_body_target_dot.visible = false
	_marker_root.add_child(_body_target_dot)

	var mat_clip := StandardMaterial3D.new()
	mat_clip.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	mat_clip.albedo_color = Color(0.2, 0.95, 1.0)
	mat_clip.no_depth_test = true
	_clip_target_dot = MeshInstance3D.new()
	_clip_target_dot.mesh = sp
	_clip_target_dot.material_override = mat_clip
	_clip_target_dot.visible = false
	_marker_root.add_child(_clip_target_dot)

	_trail_mesh = ImmediateMesh.new()
	_trail_mat = StandardMaterial3D.new()
	_trail_mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	_trail_mat.albedo_color = Color(1.0, 0.35, 0.2)
	_trail_mat.no_depth_test = true
	_trail_mesh_inst = MeshInstance3D.new()
	_trail_mesh_inst.mesh = _trail_mesh
	_marker_root.add_child(_trail_mesh_inst)


func _make_btn(label: String, on_click: Callable) -> Button:
	var b := Button.new()
	b.text = label
	b.focus_mode = Control.FOCUS_NONE
	b.pressed.connect(on_click)
	return b


func _make_chk(label: String, initial: bool, on_toggle: Callable) -> CheckBox:
	var c := CheckBox.new()
	c.text = label
	c.button_pressed = initial
	c.focus_mode = Control.FOCUS_NONE
	c.toggled.connect(on_toggle)
	return c


func _panel_style() -> StyleBoxFlat:
	var s := StyleBoxFlat.new()
	s.bg_color = Color(0.06, 0.08, 0.11, 0.82)
	s.border_color = Color(0.25, 0.35, 0.45, 0.7)
	s.set_border_width_all(1)
	s.set_corner_radius_all(6)
	s.set_content_margin_all(9)
	return s


func _build_ui() -> void:
	_ui_layer = CanvasLayer.new()
	_ui_layer.layer = 5
	add_child(_ui_layer)

	# Shot power charge bar (floats above kicker head during aim)
	_charge_bg = ColorRect.new()
	_charge_bg.color = Color(0.05, 0.05, 0.08, 0.8)
	_charge_bg.size = Vector2(84.0, 12.0)
	_charge_bg.visible = false
	_charge_bg.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_ui_layer.add_child(_charge_bg)

	_charge_fill = ColorRect.new()
	_charge_fill.color = Color(0.25, 0.95, 0.35)
	_charge_fill.position = Vector2(2.0, 2.0)
	_charge_fill.size = Vector2(0.0, 8.0)
	_charge_fill.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_charge_bg.add_child(_charge_fill)

	# Top-center turn banner
	var turn_panel := PanelContainer.new()
	turn_panel.add_theme_stylebox_override("panel", _panel_style())
	turn_panel.anchor_left = 0.5
	turn_panel.anchor_right = 0.5
	turn_panel.offset_left = -210
	turn_panel.offset_right = 210
	turn_panel.offset_top = 12
	turn_panel.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_ui_layer.add_child(turn_panel)

	_lbl_turn = Label.new()
	_lbl_turn.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_lbl_turn.add_theme_font_size_override("font_size", 15)
	_lbl_turn.text = "Лаба серии пенальти"
	turn_panel.add_child(_lbl_turn)

	# Left control panel (scrollable so it fits comfortably on 720p and 1080p)
	var left := PanelContainer.new()
	left.add_theme_stylebox_override("panel", _panel_style())
	left.anchor_top = 0.0
	left.anchor_bottom = 1.0
	left.offset_left = 14
	left.offset_top = 104
	left.offset_right = 392
	left.offset_bottom = -14
	_ui_layer.add_child(left)

	var scroll := ScrollContainer.new()
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	scroll.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	left.add_child(scroll)

	var v := VBoxContainer.new()
	v.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	v.add_theme_constant_override("separation", 3)
	scroll.add_child(v)

	var title := Label.new()
	title.text = "ПЕНАЛЬТИ-ЛАБА (1И vs ИИ)"
	title.add_theme_font_size_override("font_size", 14)
	title.add_theme_color_override("font_color", Color(0.95, 0.85, 0.3))
	v.add_child(title)

	var help := Label.new()
	help.text = "Обычное управление матча (клавиатура/геймпад)\nF5: след. удар | F6: заново | F8: пауза | F9: +10мс | 1..4: камера"
	help.add_theme_font_size_override("font_size", 11)
	help.add_theme_color_override("font_color", Color(0.78, 0.84, 0.9))
	v.add_child(help)

	var row_act := HBoxContainer.new()
	row_act.add_child(_make_btn("След. (F5)", _next_kick))
	row_act.add_child(_make_btn("Заново (F6)", _restart_series))
	_btn_pause = _make_btn("Пауза (F8)", _toggle_pause)
	row_act.add_child(_btn_pause)
	row_act.add_child(_make_btn("+10мс", _step_one_tick))
	v.add_child(row_act)

	var row_mode := HBoxContainer.new()
	_chk_auto_shoot = _make_chk("ИИ против ИИ (авто)", _auto_shoot, func(on: bool) -> void:
		_auto_shoot = on
		if runtime != null:
			_rebind_and_restart_shootout()
	)
	row_mode.add_child(_chk_auto_shoot)
	if not Input.get_connected_joypads().is_empty():
		row_mode.add_child(_make_chk("Геймпад", _use_gamepad, func(on: bool) -> void:
			_use_gamepad = on
			if not _auto_shoot and runtime != null:
				_rebind_and_restart_shootout()
		))
	v.add_child(row_mode)

	# Time scale
	var row_time := HBoxContainer.new()
	var lbl_t := Label.new()
	lbl_t.text = "Темп:"
	row_time.add_child(lbl_t)
	for s in [1.0, 0.5, 0.25, 0.1]:
		var scale_val: float = s
		row_time.add_child(_make_btn(str(scale_val) + "x", func() -> void:
			if runtime != null:
				runtime.set_sim_time_scale(scale_val)
		))
	v.add_child(row_time)

	# Camera presets
	var row_cam := HBoxContainer.new()
	for i in CAM_PRESETS.size():
		var idx: int = i
		row_cam.add_child(_make_btn("%d:%s" % [idx + 1, CAM_PRESETS[idx]["name"]], func() -> void:
			_apply_cam_preset(idx)
		))
	v.add_child(row_cam)

	v.add_child(HSeparator.new())

	# Presets A/B
	var pre_hdr := Label.new()
	pre_hdr.text = "A/B ПРЕСЕТЫ ПРЫЖКА ВРАТАРЯ"
	pre_hdr.add_theme_font_size_override("font_size", 12)
	pre_hdr.add_theme_color_override("font_color", Color(0.55, 0.9, 1.0))
	v.add_child(pre_hdr)

	var row_p1 := HBoxContainer.new()
	row_p1.add_child(_make_btn("Текущий (баг)", func() -> void: apply_preset("current")))
	row_p1.add_child(_make_btn("Исходные 090_*", func() -> void: apply_preset("legacy")))
	v.add_child(row_p1)

	var row_p2 := HBoxContainer.new()
	row_p2.add_child(_make_btn("Фикс Mixamo", func() -> void: apply_preset("fixed")))
	row_p2.add_child(_make_btn("Чистая анимация", func() -> void: apply_preset("pure")))
	v.add_child(row_p2)

	v.add_child(HSeparator.new())

	# Forced GK Zone buttons
	_lbl_zone_cur = Label.new()
	_lbl_zone_cur.text = "Принуд. угол ГК: Авто"
	_lbl_zone_cur.add_theme_font_size_override("font_size", 11)
	_lbl_zone_cur.add_theme_color_override("font_color", Color(0.95, 0.78, 0.4))
	v.add_child(_lbl_zone_cur)

	var row_z1 := HBoxContainer.new()
	for z_id in [-1, 0, 1, 2]:
		var zid: int = z_id
		row_z1.add_child(_make_btn(ZONE_NAMES[zid], func() -> void:
			_forced_dive_zone = zid
			_apply_debug_config()
		))
	v.add_child(row_z1)

	var row_z2 := HBoxContainer.new()
	for z_id in [3, 4, 5, 6]:
		var zid: int = z_id
		row_z2.add_child(_make_btn(ZONE_NAMES[zid], func() -> void:
			_forced_dive_zone = zid
			_apply_debug_config()
		))
	v.add_child(row_z2)

	v.add_child(HSeparator.new())

	# Individual fix switches
	_chk_allow_mixamo = _make_chk("Разрешить клипы Mixamo", _allow_mixamo, func(on: bool) -> void:
		if _updating_ui: return
		_allow_mixamo = on
		_active_preset_name = "Свой"
		_apply_debug_config()
	)
	v.add_child(_chk_allow_mixamo)

	_chk_skip_compact = _make_chk("Исключить компактные/стоячие блоки", _skip_compact_blocks, func(on: bool) -> void:
		if _updating_ui: return
		_skip_compact_blocks = on
		_active_preset_name = "Свой"
		_apply_debug_config()
	)
	v.add_child(_chk_skip_compact)

	_chk_best_fit = _make_chk("Подбор ближайшего клипа (не 1-го по алфавиту)", _best_fit_clip, func(on: bool) -> void:
		if _updating_ui: return
		_best_fit_clip = on
		_active_preset_name = "Свой"
		_apply_debug_config()
	)
	v.add_child(_chk_best_fit)

	_chk_ignore_fwd = _make_chk("Матчинг по X+Z (допускать выпад вперёд)", _ignore_fwd_offset, func(on: bool) -> void:
		if _updating_ui: return
		_ignore_fwd_offset = on
		_active_preset_name = "Свой"
		_apply_debug_config()
	)
	v.add_child(_chk_ignore_fwd)

	_chk_no_smuggle = _make_chk("Отключить синтетический smuggle", _disable_synth_smuggle, func(on: bool) -> void:
		if _updating_ui: return
		_disable_synth_smuggle = on
		_active_preset_name = "Свой"
		_apply_debug_config()
	)
	v.add_child(_chk_no_smuggle)

	_chk_stop_ground = _make_chk("Останавливать тягу после приземления", _stop_on_ground, func(on: bool) -> void:
		if _updating_ui: return
		_stop_on_ground = on
		_active_preset_name = "Свой"
		_apply_debug_config()
	)
	v.add_child(_chk_stop_ground)

	v.add_child(HSeparator.new())

	var ik_hdr := Label.new()
	ik_hdr.text = "КОНТАКТ И IK НА ПЕНАЛЬТИ"
	ik_hdr.add_theme_font_size_override("font_size", 11)
	ik_hdr.add_theme_color_override("font_color", Color(0.55, 0.95, 0.65))
	v.add_child(ik_hdr)

	_chk_fix_center_air = _make_chk("Без фейк-ловли воздуха в центре", _fix_center_no_air_catch, func(on: bool) -> void:
		if _updating_ui: return
		_fix_center_no_air_catch = on
		_active_preset_name = "Свой"
		_apply_debug_config()
	)
	v.add_child(_chk_fix_center_air)

	_chk_real_contact = _make_chk("Реальный контакт руками/телом/ногами", _real_contact_save, func(on: bool) -> void:
		if _updating_ui: return
		_real_contact_save = on
		_active_preset_name = "Свой"
		_apply_debug_config()
	)
	v.add_child(_chk_real_contact)

	_chk_pen_real_ik = _make_chk("Честный Arm IK на пенальти", _penalty_real_ik, func(on: bool) -> void:
		if _updating_ui: return
		_penalty_real_ik = on
		_active_preset_name = "Свой"
		_apply_debug_config()
	)
	v.add_child(_chk_pen_real_ik)

	_chk_foot_save_ik = _make_chk("IK сейвов ногами в полёте", _foot_save_ik, func(on: bool) -> void:
		if _updating_ui: return
		_foot_save_ik = on
		_active_preset_name = "Свой"
		_apply_debug_config()
	)
	v.add_child(_chk_foot_save_ik)

	_chk_fix_get_up = _make_chk("Плавное вставание после прыжка", _fix_get_up_after_dive, func(on: bool) -> void:
		if _updating_ui: return
		_fix_get_up_after_dive = on
		_active_preset_name = "Свой"
		_apply_debug_config()
	)
	v.add_child(_chk_fix_get_up)

	_lbl_drive_mode = Label.new()
	_lbl_drive_mode.text = "Режим тяги: " + DRIVE_MODE_NAMES[0]
	_lbl_drive_mode.add_theme_font_size_override("font_size", 11)
	v.add_child(_lbl_drive_mode)

	var dm_labels: Array[String] = ["Сложение", "Выкл (клип)", "Лимит скор."]
	var row_dm := HBoxContainer.new()
	for dm in 3:
		var dmi: int = dm
		var lbl: String = dm_labels[dmi]
		row_dm.add_child(_make_btn(lbl, func() -> void:
			_drive_mode = dmi
			_active_preset_name = "Свой"
			_apply_debug_config()
		))
	v.add_child(row_dm)

	_lbl_drive_speed = Label.new()
	_lbl_drive_speed.text = "Скорость / лимит тяги = 4.50 м/с"
	_lbl_drive_speed.add_theme_font_size_override("font_size", 11)
	v.add_child(_lbl_drive_speed)

	_sld_drive_speed = HSlider.new()
	_sld_drive_speed.min_value = 0.0
	_sld_drive_speed.max_value = 6.5
	_sld_drive_speed.step = 0.25
	_sld_drive_speed.value = 4.5
	_sld_drive_speed.focus_mode = Control.FOCUS_NONE
	_sld_drive_speed.value_changed.connect(func(val: float) -> void:
		if _updating_ui: return
		_drive_speed = val
		_active_preset_name = "Свой"
		_apply_debug_config()
	)
	v.add_child(_sld_drive_speed)

	_chk_markers = _make_chk("Показать цели в воротах и след ГК", _show_markers, func(on: bool) -> void:
		_show_markers = on
	)
	v.add_child(_chk_markers)

	# Right telemetry panel
	var right := PanelContainer.new()
	right.add_theme_stylebox_override("panel", _panel_style())
	right.anchor_left = 1.0
	right.anchor_right = 1.0
	right.offset_left = -460
	right.offset_right = -14
	right.offset_top = 14
	_ui_layer.add_child(right)

	var rv := VBoxContainer.new()
	rv.add_theme_constant_override("separation", 5)
	right.add_child(rv)

	_lbl_telemetry = Label.new()
	_lbl_telemetry.add_theme_font_size_override("font_size", 12)
	_lbl_telemetry.text = "Инициализация пенальти-лабы..."
	rv.add_child(_lbl_telemetry)

	rv.add_child(HSeparator.new())

	_lbl_history = Label.new()
	_lbl_history.add_theme_font_size_override("font_size", 11)
	_lbl_history.add_theme_color_override("font_color", Color(0.82, 0.9, 0.85))
	_lbl_history.text = "Последние удары:\n  (бей / лови для записи)"
	rv.add_child(_lbl_history)
