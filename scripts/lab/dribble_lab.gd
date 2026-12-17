extends Node3D
# Isolated Dribble & Ball-Touch Lab (scenes/lab/dribble_lab.tscn).
# Runs the real C++ GameplayFootball engine with a single visible human footballer
# on an empty pitch and live A/B toggles for every ball-touch / smoother / smuggle fix.
# All experimental fix flags default to OFF so normal matches stay untouched.

const RUNTIME_SCENE := preload("res://scenes/gpf_runtime.tscn")
const MATCH_FIXTURE := preload("res://tests/match_package_fixture.gd")

const BALL_RADIUS := 0.11
const FUNC_NAMES := {
	0: "None",
	1: "Movement",
	2: "BallControl",
	3: "Trap",
	4: "ShortPass",
	5: "LongPass",
	6: "HighPass",
	7: "Header",
	8: "Shot",
	9: "Deflect",
	10: "Catch",
	11: "Interfere",
	12: "Trip",
	13: "Sliding",
	14: "Special",
}
const VEL_NAMES := {
	0: "IDLE",
	1: "DRIBBLE",
	2: "WALK",
	3: "SPRINT",
}

const CAM_PRESETS := [
	{"name": "Close", "dist": 5.2, "height": 1.45, "yaw": 0.0, "fov": 42.0, "broadcast": false},
	{"name": "Medium", "dist": 10.5, "height": 3.8, "yaw": 0.0, "fov": 45.0, "broadcast": false},
	{"name": "Broadcast", "dist": 30.0, "height": 16.0, "yaw": 0.0, "fov": 45.0, "broadcast": true},
	{"name": "Ground", "dist": 3.0, "height": 0.55, "yaw": 0.0, "fov": 38.0, "broadcast": false},
]

@onready var camera: Camera3D = $Camera3D
@onready var sun: DirectionalLight3D = $Sun
@onready var fill_light: DirectionalLight3D = $FillLight
@onready var environment_view: GpfEnvironment = $Environment
@onready var actors: GpfActors = $Actors

var runtime: Node = null
var human_id: int = -1
var started: bool = false
var paused: bool = false

# Input state
var _held_arrows := {0: false, 1: false, 2: false, 3: false}
var _held_sprint_key: bool = false
var _held_dribble_key: bool = false
var _sprint_lock: bool = false
var _auto_sprint: bool = false

# Camera orbit state
var _cam_preset_idx: int = 0
var _cam_dist: float = 5.2
var _cam_height: float = 1.45
var _cam_yaw: float = 0.0
var _cam_fov: float = 42.0
var _cam_broadcast: bool = false
var _dragging_orbit: bool = false
var _cam_target_smooth: Vector3 = Vector3.ZERO

# Fix toggles (initialized to the active game defaults)
var _sync_smoother: bool = true
var _fix_root_z: bool = true
var _fix_smuggle: bool = true
var _forward_floor_m: float = 0.12
var _disable_ctrl_coll: bool = false
var _fix_turn_rollout: bool = true
var _walk_power_scale: float = 1.06
var _sprint_power_scale: float = 1.32
var _knock_on_mult: float = 1.35
var _linear_friction: float = 2.05
var _show_markers: bool = true

# Telemetry & visual guides
var _last_touch_tick: int = -1
var _last_touch_visual_cm: float = -1.0
var _touch_window_rem_s: float = 0.0
var _touch_window_min_cm: float = 999.0
var _touch_flash_s: float = 0.0
var _touch_history: Array[String] = []
var _marker_root: Node3D
var _left_foot_dot: MeshInstance3D
var _right_foot_dot: MeshInstance3D
var _ball_ring: MeshInstance3D
var _gap_line: MeshInstance3D
var _gap_line_mesh: ImmediateMesh
var _gap_line_mat: StandardMaterial3D

# UI refs
var _ui_layer: CanvasLayer
var _chk_sprint_lock: CheckBox
var _chk_auto_sprint: CheckBox
var _chk_sync: CheckBox
var _chk_z: CheckBox
var _chk_smuggle: CheckBox
var _chk_no_coll: CheckBox
var _chk_turn_rollout: CheckBox
var _chk_markers: CheckBox
var _sld_floor: HSlider
var _lbl_floor: Label
var _sld_walk_pwr: HSlider
var _lbl_walk_pwr: Label
var _sld_sprint_pwr: HSlider
var _lbl_sprint_pwr: Label
var _sld_knock_on: HSlider
var _lbl_knock_on: Label
var _sld_lin_fric: HSlider
var _lbl_lin_fric: Label
var _btn_pause: Button
var _lbl_telemetry: Label
var _lbl_history: Label
var _fps_cap_value: int = 0
var _updating_ui: bool = false


func _ready() -> void:
	var music := get_node_or_null("/root/UiMusic")
	if music != null and music.has_method("set_match_active"):
		music.set_match_active(true)

	_build_ui()
	_build_markers()

	if not _start_runtime():
		if _lbl_telemetry != null:
			_lbl_telemetry.text = "ERROR: Failed to initialize GpfRuntimeNode."
		return

	_apply_cam_preset(0)
	_apply_fix_config()
	started = true


func _exit_tree() -> void:
	Engine.max_fps = 0
	if runtime != null and is_instance_valid(runtime):
		if runtime.has_method("set_solo_dribble_mode"):
			runtime.set_solo_dribble_mode(false, -1)
		if runtime.has_method("set_sim_time_scale"):
			runtime.set_sim_time_scale(1.0)
		if runtime.has_method("set_ball_touch_debug"):
			runtime.set_ball_touch_debug({
				"sync_humanoid_smoother": true,
				"fix_smuggle_discard": true,
				"dribble_forward_smuggle_floor": 0.12,
				"disable_controlled_ball_collisions": false,
				"fix_turn_ball_rollout": true,
				"fix_low_speed_dribble_spacing": false,
				"walk_dribble_power_scale": 1.06,
				"sprint_dribble_power_scale": 1.32,
				"knock_on_multiplier": 1.35,
				"linear_friction_override": 0.0,
			})
		if runtime.has_method("stop_match"):
			runtime.stop_match()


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
		push_error("DribbleLab: GpfRuntimeNode unavailable")
		return false

	runtime.set_manual_step(false)
	runtime.set_human_control(true)
	if not runtime.is_runtime_ready():
		runtime.start_runtime_now()
	if not runtime.is_runtime_ready():
		push_error("DribbleLab: runtime failed: " + str(runtime.get_last_error()))
		return false

	var data_root := String(runtime.get_data_root())
	var pkg: Dictionary = MATCH_FIXTURE.build(data_root)
	if pkg.is_empty():
		push_error("DribbleLab: failed to build match package from " + data_root)
		return false

	runtime.set_match_package(pkg)
	runtime.set_controller_setup([{"side": -1, "kind": "keyboard", "slot": 0}])
	if not runtime.restart_match():
		push_error("DribbleLab: restart_match failed: " + str(runtime.get_last_error()))
		return false

	# Build crisp grass pitch without heavy stadium geometry.
	environment_view.setup(runtime, sun, fill_light)
	environment_view.setup_pitch()
	environment_view.finish_pitch_maps()

	# Setup actors and spawn ONLY the single controlled footballer.
	actors.setup(runtime)
	actors.set_match_kits(pkg)
	actors.set_labels_visible(false)

	var all_ids: Array = runtime.get_player_ids()
	human_id = int(runtime.get_human_player_id())
	var solo_entry: Dictionary = {}
	for entry in all_ids:
		if int(entry.get("id", -1)) == human_id:
			solo_entry = entry
			break
	if solo_entry.is_empty():
		for entry in all_ids:
			if int(entry.get("team", -1)) == 0 and String(entry.get("role", "")) != "goalkeeper":
				solo_entry = entry
				human_id = int(entry.get("id", -1))
				break
	if solo_entry.is_empty():
		push_error("DribbleLab: no outfield player found")
		return false

	actors.spawn([solo_entry])
	actors.set_controlled(human_id)

	runtime.set_solo_dribble_mode(true, human_id)
	_reset_dribble()
	return true


func _reset_dribble() -> void:
	if runtime == null:
		return
	runtime.debug_reset_solo_dribble(Vector3(0.0, 0.0, 0.0), Vector3(0.55, 0.0, 0.11))
	_cam_target_smooth = _raw_to_world(Vector3(0.0, 0.0, 0.5))
	_last_touch_tick = -1
	_last_touch_visual_cm = -1.0


func _raw_to_world(raw: Vector3) -> Vector3:
	return actors.transform * raw


func _process(delta: float) -> void:
	if not started or runtime == null:
		return

	_drive_input()

	var snap: Dictionary = runtime.get_snapshot()
	var poses: Dictionary = actors.apply_runtime()
	actors.sync_ball(snap)

	var info: Dictionary = runtime.get_dribble_debug_info()
	if _auto_sprint:
		var ppos: Vector3 = info.get("player_pos", Vector3.ZERO)
		if ppos.x > 40.0 or absf(ppos.y) > 25.0:
			_reset_dribble()

	if _touch_flash_s > 0.0:
		_touch_flash_s = maxf(0.0, _touch_flash_s - delta)
	if _touch_window_rem_s > 0.0:
		_touch_window_rem_s = maxf(0.0, _touch_window_rem_s - delta)

	_update_camera(snap, poses, delta)
	_update_markers_and_telemetry(snap, info)


func _drive_input() -> void:
	if _auto_sprint:
		runtime.set_button(0, false)
		runtime.set_button(1, true)
		runtime.set_button(2, false)
		runtime.set_button(3, false)
		runtime.set_button(14, true)
		runtime.set_button(15, false)
		return
	runtime.set_button(0, bool(_held_arrows[0]))
	runtime.set_button(1, bool(_held_arrows[1]))
	runtime.set_button(2, bool(_held_arrows[2]))
	runtime.set_button(3, bool(_held_arrows[3]))
	runtime.set_button(14, _held_sprint_key or _sprint_lock)
	runtime.set_button(15, _held_dribble_key)


func _unhandled_input(event: InputEvent) -> void:
	if not started or runtime == null:
		return

	if event is InputEventMouseButton:
		var mb := event as InputEventMouseButton
		if mb.button_index == MOUSE_BUTTON_RIGHT:
			_dragging_orbit = mb.pressed
		elif mb.pressed and mb.button_index == MOUSE_BUTTON_WHEEL_UP:
			_cam_dist = clampf(_cam_dist * 0.88, 1.8, 35.0)
			_cam_broadcast = false
		elif mb.pressed and mb.button_index == MOUSE_BUTTON_WHEEL_DOWN:
			_cam_dist = clampf(_cam_dist * 1.14, 1.8, 35.0)
			_cam_broadcast = false
		return

	if event is InputEventMouseMotion and _dragging_orbit:
		var mm := event as InputEventMouseMotion
		_cam_yaw -= mm.relative.x * 0.008
		_cam_height = clampf(_cam_height + mm.relative.y * 0.02, 0.25, 18.0)
		_cam_broadcast = false
		return

	if event is InputEventKey:
		var k := event as InputEventKey
		if k.echo:
			return
		var pressed := k.pressed
		match k.keycode:
			KEY_UP:
				_held_arrows[0] = pressed
			KEY_RIGHT:
				_held_arrows[1] = pressed
			KEY_DOWN:
				_held_arrows[2] = pressed
			KEY_LEFT:
				_held_arrows[3] = pressed
			KEY_SHIFT, KEY_E:
				_held_sprint_key = pressed
			KEY_CTRL, KEY_C:
				_held_dribble_key = pressed
			KEY_W:
				runtime.set_button(4, pressed)
			KEY_A:
				runtime.set_button(5, pressed)
			KEY_S:
				runtime.set_button(6, pressed)
			KEY_D:
				runtime.set_button(7, pressed)
			KEY_R:
				if pressed:
					_reset_dribble()
			KEY_SPACE:
				if pressed:
					_toggle_pause()
			KEY_N:
				if pressed and paused:
					_step_one_tick()
			KEY_1:
				if pressed:
					_apply_cam_preset(0)
			KEY_2:
				if pressed:
					_apply_cam_preset(1)
			KEY_3:
				if pressed:
					_apply_cam_preset(2)
			KEY_4:
				if pressed:
					_apply_cam_preset(3)


func _toggle_pause() -> void:
	paused = not paused
	runtime.set_manual_step(paused)
	if _btn_pause != null:
		_btn_pause.text = "Resume (Space)" if paused else "Pause (Space)"


func _step_one_tick() -> void:
	if not paused:
		_toggle_pause()
	_drive_input()
	runtime.step_fixed(1)


func _apply_cam_preset(idx: int) -> void:
	_cam_preset_idx = clampi(idx, 0, CAM_PRESETS.size() - 1)
	var p: Dictionary = CAM_PRESETS[_cam_preset_idx]
	_cam_dist = float(p["dist"])
	_cam_height = float(p["height"])
	_cam_yaw = float(p["yaw"])
	_cam_fov = float(p["fov"])
	_cam_broadcast = bool(p["broadcast"])


func _update_camera(snap: Dictionary, poses: Dictionary, delta: float) -> void:
	if camera == null:
		return
	if _cam_broadcast:
		var raw_pos: Vector3 = snap.get("camera_pos", Vector3.ZERO)
		var raw_rot: Quaternion = snap.get("camera_rot", Quaternion.IDENTITY)
		var cam_basis: Basis = actors.basis * Basis(raw_rot)
		var origin: Vector3 = actors.transform * raw_pos
		camera.global_transform = Transform3D(cam_basis, origin)
		camera.fov = clampf(float(snap.get("camera_fov", 45.0)), 15.0, 90.0)
		camera.near = maxf(0.05, float(snap.get("camera_near", 0.5)))
		camera.far = maxf(camera.near + 1.0, float(snap.get("camera_far", 220.0)))
		return

	var ball_world: Vector3 = actors.ball_root.global_position if actors.ball_root != null else Vector3.ZERO
	var player_world := ball_world
	if poses.has(human_id):
		var raw_p: Vector3 = (poses[human_id] as Dictionary).get("pos", Vector3.ZERO)
		player_world = _raw_to_world(raw_p)
	var focus := player_world.lerp(ball_world, 0.35)
	focus.y = clampf(ball_world.y * 0.5 + 0.35, 0.25, 2.5)
	if _cam_target_smooth == Vector3.ZERO:
		_cam_target_smooth = focus
	else:
		var alpha := clampf(delta * 14.0, 0.0, 1.0)
		_cam_target_smooth = _cam_target_smooth.lerp(focus, alpha)

	# Default yaw = 0 places camera at -Z looking toward +Z, so screen Right = -X = raw +X
	# and screen Up = +Z = raw +Y, matching arrow key directions 1:1.
	var offset := Vector3(
		sin(_cam_yaw) * _cam_dist,
		_cam_height,
		-cos(_cam_yaw) * _cam_dist
	)
	camera.global_position = _cam_target_smooth + offset
	camera.look_at(_cam_target_smooth, Vector3.UP)
	camera.fov = _cam_fov
	camera.near = 0.08
	camera.far = 250.0


func _bone_world_pos(skeleton: Skeleton3D, bone_name: String) -> Vector3:
	var idx: int = actors.bone_indices.get(bone_name, -1)
	if idx < 0:
		return Vector3.ZERO
	return skeleton.global_transform * skeleton.get_bone_global_pose(idx).origin


func _update_markers_and_telemetry(_snap: Dictionary, info: Dictionary) -> void:
	var ball_world := actors.ball_root.global_position if actors.ball_root != null else Vector3.ZERO
	var skeleton: Skeleton3D = actors.skeletons.get(human_id)

	var left_foot := Vector3.ZERO
	var right_foot := Vector3.ZERO
	var have_feet := false
	var closest_foot := Vector3.ZERO
	var visual_gap_m := -1.0

	if skeleton != null:
		left_foot = _bone_world_pos(skeleton, "left_ankle")
		right_foot = _bone_world_pos(skeleton, "right_ankle")
		if left_foot != Vector3.ZERO or right_foot != Vector3.ZERO:
			have_feet = true
			var dl := left_foot.distance_to(ball_world)
			var dr := right_foot.distance_to(ball_world)
			if dl <= dr:
				closest_foot = left_foot
				visual_gap_m = maxf(0.0, dl - BALL_RADIUS)
			else:
				closest_foot = right_foot
				visual_gap_m = maxf(0.0, dr - BALL_RADIUS)

	var lt: Dictionary = info.get("last_touch", {})
	var lt_tick := int(lt.get("tick", -1))
	if _touch_window_rem_s > 0.0 and visual_gap_m >= 0.0:
		var cur_cm := visual_gap_m * 100.0
		if cur_cm < _touch_window_min_cm:
			_touch_window_min_cm = cur_cm
			_last_touch_visual_cm = cur_cm
			if not _touch_history.is_empty():
				var kind_w := "COLL" if bool(lt.get("was_controlled_collision", false)) else "ANIM"
				var sim_w := float(lt.get("ball_dist_m", 0.0)) * 100.0
				var smg_w := float(lt.get("smuggle_m", 0.0)) * 100.0
				var spd_w := float(lt.get("player_speed_mps", 0.0))
				_touch_history[0] = "#%d [%s] v=%.1f | vis=%.1fcm sim=%.1fcm smg=%.1fcm" % [
					_last_touch_tick, kind_w, spd_w, _last_touch_visual_cm, sim_w, smg_w
				]
	if lt_tick > 0 and lt_tick != _last_touch_tick and int(lt.get("player_id", -1)) == human_id:
		_last_touch_tick = lt_tick
		_last_touch_visual_cm = visual_gap_m * 100.0 if visual_gap_m >= 0.0 else -1.0
		_touch_window_min_cm = _last_touch_visual_cm if _last_touch_visual_cm >= 0.0 else 999.0
		# TemporalSmoother delays presentation by ~20 ms; track min visual gap across the visual touch window.
		_touch_window_rem_s = 0.06 / maxf(0.1, float(info.get("sim_time_scale", 1.0)))
		_touch_flash_s = 0.25
		var kind := "COLL" if bool(lt.get("was_controlled_collision", false)) else "ANIM"
		var sim_cm := float(lt.get("ball_dist_m", 0.0)) * 100.0
		var smg_cm := float(lt.get("smuggle_m", 0.0)) * 100.0
		var spd := float(lt.get("player_speed_mps", 0.0))
		var line := "#%d [%s] v=%.1f | vis=%.1fcm sim=%.1fcm smg=%.1fcm" % [
			lt_tick, kind, spd, _last_touch_visual_cm, sim_cm, smg_cm
		]
		_touch_history.push_front(line)
		if _touch_history.size() > 6:
			_touch_history.resize(6)

	if _marker_root != null:
		_marker_root.visible = _show_markers
	if _show_markers and have_feet:
		_left_foot_dot.global_position = left_foot
		_right_foot_dot.global_position = right_foot
		_ball_ring.global_position = Vector3(ball_world.x, maxf(0.03, ball_world.y), ball_world.z)
		_gap_line_mesh.clear_surfaces()
		_gap_line_mesh.surface_begin(Mesh.PRIMITIVE_LINES, _gap_line_mat)
		var dir := (ball_world - closest_foot).normalized()
		var ball_surface := ball_world - dir * BALL_RADIUS
		_gap_line_mesh.surface_add_vertex(closest_foot)
		_gap_line_mesh.surface_add_vertex(ball_surface)
		_gap_line_mesh.surface_end()
		_gap_line_mat.albedo_color = Color(1.0, 0.95, 0.2) if _touch_flash_s > 0.0 else Color(0.2, 0.95, 1.0)

	if _lbl_telemetry != null:
		var spd := float(info.get("player_speed_mps", 0.0))
		var bspd := float(info.get("ball_speed_mps", 0.0))
		var vel_name: String = VEL_NAMES.get(int(info.get("player_enum_vel", 0)), "?")
		var fn_name: String = FUNC_NAMES.get(int(info.get("function", 0)), "?")
		var anim_name := String(info.get("anim", ""))
		var frame := int(info.get("frame", -1))
		var tf := int(info.get("touch_frame", -1))
		var smg_cm := float(info.get("smuggle_m", 0.0)) * 100.0
		var fps := Engine.get_frames_per_second()
		var cap_txt := "MAX" if _fps_cap_value <= 0 else "%d" % _fps_cap_value
		var vis_txt := "%.1f cm" % (visual_gap_m * 100.0) if visual_gap_m >= 0.0 else "—"
		var lt_kind := "NONE"
		if lt_tick > 0:
			lt_kind = "ANIM-LESS COLLISION" if bool(lt.get("was_controlled_collision", false)) else "ANIM TOUCH"
		_lbl_telemetry.text = (
			"FPS: %d (cap %s)  |  Time: %.2fx\n"
			+ "Player: %.2f m/s (%s)  |  Ball: %.2f m/s\n"
			+ "Anim: %s\n"
			+ "Func: %s  |  Frame: %d / touch %d\n"
			+ "Live Foot->Ball Surface: %s  |  Smuggle: %.1f cm\n"
			+ "Last Touch: %s\n"
			+ "  Visual gap: %.1f cm  |  Sim dist: %.1f cm  |  v=%.2f m/s"
		) % [
			fps, cap_txt, float(info.get("sim_time_scale", 1.0)),
			spd, vel_name, bspd,
			anim_name if anim_name != "" else "—",
			fn_name, frame, tf,
			vis_txt, smg_cm,
			lt_kind,
			_last_touch_visual_cm if _last_touch_visual_cm >= 0.0 else 0.0,
			float(lt.get("ball_dist_m", 0.0)) * 100.0,
			float(lt.get("player_speed_mps", 0.0)),
		]

	if _lbl_history != null:
		_lbl_history.text = "Recent touches:\n" + ("\n".join(_touch_history) if not _touch_history.is_empty() else "  (dribble to record)")


func _apply_fix_config() -> void:
	actors.fix_root_z_scale = _fix_root_z
	if runtime != null and runtime.has_method("set_ball_touch_debug"):
		runtime.set_ball_touch_debug({
			"sync_humanoid_smoother": _sync_smoother,
			"fix_smuggle_discard": _fix_smuggle,
			"dribble_forward_smuggle_floor": _forward_floor_m,
			"disable_controlled_ball_collisions": _disable_ctrl_coll,
			"fix_turn_ball_rollout": _fix_turn_rollout,
			"fix_low_speed_dribble_spacing": false,
			"walk_dribble_power_scale": _walk_power_scale,
			"sprint_dribble_power_scale": _sprint_power_scale,
			"knock_on_multiplier": _knock_on_mult,
			"linear_friction_override": 0.0 if is_equal_approx(_linear_friction, 2.05) else _linear_friction,
		})
	_sync_ui_from_state()


func _sync_ui_from_state() -> void:
	_updating_ui = true
	if _chk_sync != null: _chk_sync.button_pressed = _sync_smoother
	if _chk_z != null: _chk_z.button_pressed = _fix_root_z
	if _chk_smuggle != null: _chk_smuggle.button_pressed = _fix_smuggle
	if _chk_no_coll != null: _chk_no_coll.button_pressed = _disable_ctrl_coll
	if _chk_turn_rollout != null: _chk_turn_rollout.button_pressed = _fix_turn_rollout
	if _sld_floor != null: _sld_floor.value = _forward_floor_m
	if _lbl_floor != null: _lbl_floor.text = "Step 3a: Sprint Forward Floor = %.2f m" % _forward_floor_m
	if _sld_walk_pwr != null: _sld_walk_pwr.value = _walk_power_scale
	if _lbl_walk_pwr != null: _lbl_walk_pwr.text = "Walk Tap Impulse = %.2fx (no Ctrl)" % _walk_power_scale
	if _sld_sprint_pwr != null: _sld_sprint_pwr.value = _sprint_power_scale
	if _lbl_sprint_pwr != null: _lbl_sprint_pwr.text = "Sprint Push = %.2fx" % _sprint_power_scale
	if _sld_knock_on != null: _sld_knock_on.value = _knock_on_mult
	if _lbl_knock_on != null: _lbl_knock_on.text = "Knock-On (x2 Sprint) = %.2fx" % _knock_on_mult
	if _sld_lin_fric != null: _sld_lin_fric.value = _linear_friction
	if _lbl_lin_fric != null: _lbl_lin_fric.text = "Grass Linear Friction = %.2f m/s^2 (def 2.05)" % _linear_friction
	_updating_ui = false


func _build_markers() -> void:
	_marker_root = Node3D.new()
	_marker_root.name = "DebugMarkers"
	add_child(_marker_root)

	var dot_mesh := SphereMesh.new()
	dot_mesh.radius = 0.035
	dot_mesh.height = 0.07

	var mat_l := StandardMaterial3D.new()
	mat_l.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	mat_l.albedo_color = Color(0.2, 1.0, 0.35)
	mat_l.no_depth_test = true
	_left_foot_dot = MeshInstance3D.new()
	_left_foot_dot.mesh = dot_mesh
	_left_foot_dot.material_override = mat_l
	_marker_root.add_child(_left_foot_dot)

	var mat_r := StandardMaterial3D.new()
	mat_r.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	mat_r.albedo_color = Color(1.0, 0.55, 0.15)
	mat_r.no_depth_test = true
	_right_foot_dot = MeshInstance3D.new()
	_right_foot_dot.mesh = dot_mesh
	_right_foot_dot.material_override = mat_r
	_marker_root.add_child(_right_foot_dot)

	var ring := TorusMesh.new()
	ring.inner_radius = BALL_RADIUS - 0.008
	ring.outer_radius = BALL_RADIUS + 0.008
	ring.rings = 16
	ring.ring_segments = 8
	var mat_ring := StandardMaterial3D.new()
	mat_ring.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	mat_ring.albedo_color = Color(0.2, 0.95, 1.0, 0.85)
	mat_ring.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	_ball_ring = MeshInstance3D.new()
	_ball_ring.mesh = ring
	_ball_ring.material_override = mat_ring
	_marker_root.add_child(_ball_ring)

	_gap_line_mesh = ImmediateMesh.new()
	_gap_line_mat = StandardMaterial3D.new()
	_gap_line_mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	_gap_line_mat.albedo_color = Color(0.2, 0.95, 1.0)
	_gap_line_mat.no_depth_test = true
	_gap_line = MeshInstance3D.new()
	_gap_line.mesh = _gap_line_mesh
	_marker_root.add_child(_gap_line)


func _no_focus(ctrl: Control) -> Control:
	ctrl.focus_mode = Control.FOCUS_NONE
	return ctrl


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
	s.set_content_margin_all(10)
	return s


func _build_ui() -> void:
	_ui_layer = CanvasLayer.new()
	_ui_layer.layer = 5
	add_child(_ui_layer)

	# Left control panel
	var left := PanelContainer.new()
	left.add_theme_stylebox_override("panel", _panel_style())
	left.position = Vector2(14, 14)
	left.custom_minimum_size = Vector2(340, 0)
	_ui_layer.add_child(left)

	var v := VBoxContainer.new()
	v.add_theme_constant_override("separation", 6)
	left.add_child(v)

	var title := Label.new()
	title.text = "DRIBBLE & BALL-TOUCH LAB"
	title.add_theme_font_size_override("font_size", 16)
	title.add_theme_color_override("font_color", Color(0.95, 0.85, 0.3))
	v.add_child(title)

	var help := Label.new()
	help.text = "Arrows: Dribble | Shift/E: Sprint (x2 Knock-On)\nCtrl/C: Close Dribble | R: Reset | RMB: Orbit"
	help.add_theme_font_size_override("font_size", 12)
	help.add_theme_color_override("font_color", Color(0.78, 0.84, 0.9))
	v.add_child(help)

	var row_actions := HBoxContainer.new()
	row_actions.add_child(_make_btn("Reset (R)", _reset_dribble))
	_btn_pause = _make_btn("Pause (Space)", _toggle_pause)
	row_actions.add_child(_btn_pause)
	row_actions.add_child(_make_btn("+10ms (N)", _step_one_tick))
	v.add_child(row_actions)

	var row_drive := HBoxContainer.new()
	_chk_sprint_lock = _make_chk("Sprint Lock", false, func(on: bool) -> void: _sprint_lock = on)
	_chk_auto_sprint = _make_chk("Auto-Sprint ->", false, func(on: bool) -> void:
		_auto_sprint = on
		if on:
			_reset_dribble()
	)
	row_drive.add_child(_chk_sprint_lock)
	row_drive.add_child(_chk_auto_sprint)
	v.add_child(row_drive)

	# Time scale
	var row_time := HBoxContainer.new()
	var lbl_t := Label.new()
	lbl_t.text = "Speed:"
	row_time.add_child(lbl_t)
	for s in [1.0, 0.5, 0.25, 0.15]:
		var scale_val: float = s
		row_time.add_child(_make_btn(str(scale_val) + "x", func() -> void:
			if runtime != null:
				runtime.set_sim_time_scale(scale_val)
		))
	v.add_child(row_time)

	# FPS cap simulator
	var row_fps := HBoxContainer.new()
	var lbl_f := Label.new()
	lbl_f.text = "FPS Cap:"
	row_fps.add_child(lbl_f)
	for cap in [0, 60, 120, 240]:
		var cap_val: int = cap
		row_fps.add_child(_make_btn("Max" if cap_val == 0 else str(cap_val), func() -> void:
			_fps_cap_value = cap_val
			Engine.max_fps = cap_val
		))
	v.add_child(row_fps)

	# Camera presets
	var row_cam := HBoxContainer.new()
	var lbl_c := Label.new()
	lbl_c.text = "Cam:"
	row_cam.add_child(lbl_c)
	for i in CAM_PRESETS.size():
		var idx: int = i
		row_cam.add_child(_make_btn("%d:%s" % [idx + 1, CAM_PRESETS[idx]["name"]], func() -> void:
			_apply_cam_preset(idx)
		))
	v.add_child(row_cam)

	v.add_child(HSeparator.new())

	var fix_hdr := Label.new()
	fix_hdr.text = "EXPERIMENTAL FIXES (OFF = Original Game)"
	fix_hdr.add_theme_font_size_override("font_size", 13)
	fix_hdr.add_theme_color_override("font_color", Color(0.55, 0.9, 1.0))
	v.add_child(fix_hdr)

	_chk_sync = _make_chk("Step 1: Sync Humanoid Smoother (100 Hz)", false, func(on: bool) -> void:
		if _updating_ui: return
		_sync_smoother = on
		_apply_fix_config()
	)
	v.add_child(_chk_sync)

	_chk_z = _make_chk("Step 1b: Fix Root Bone Z-Scale", false, func(on: bool) -> void:
		if _updating_ui: return
		_fix_root_z = on
		_apply_fix_config()
	)
	v.add_child(_chk_z)

	_chk_smuggle = _make_chk("Step 2: Fix Smuggle Discard (min -> max)", false, func(on: bool) -> void:
		if _updating_ui: return
		_fix_smuggle = on
		_apply_fix_config()
	)
	v.add_child(_chk_smuggle)

	_lbl_floor = Label.new()
	_lbl_floor.text = "Step 3a: Sprint Forward Floor = 0.00 m"
	_lbl_floor.add_theme_font_size_override("font_size", 12)
	v.add_child(_lbl_floor)

	_sld_floor = HSlider.new()
	_sld_floor.min_value = 0.0
	_sld_floor.max_value = 0.25
	_sld_floor.step = 0.01
	_sld_floor.value = 0.0
	_sld_floor.focus_mode = Control.FOCUS_NONE
	_sld_floor.value_changed.connect(func(val: float) -> void:
		if _updating_ui: return
		_forward_floor_m = val
		_apply_fix_config()
	)
	v.add_child(_sld_floor)

	_chk_no_coll = _make_chk("Step 3b: Disable Anim-less Ball Collision", false, func(on: bool) -> void:
		if _updating_ui: return
		_disable_ctrl_coll = on
		_apply_fix_config()
	)
	v.add_child(_chk_no_coll)

	_chk_turn_rollout = _make_chk("Step 4a: Fix 180/Turn Ball Roll-Out", false, func(on: bool) -> void:
		if _updating_ui: return
		_fix_turn_rollout = on
		_apply_fix_config()
	)
	v.add_child(_chk_turn_rollout)

	v.add_child(HSeparator.new())

	var feel_hdr := Label.new()
	feel_hdr.text = "DRIBBLE IMPULSE FEEL (1.00x / 1.35x = Current)"
	feel_hdr.add_theme_font_size_override("font_size", 12)
	feel_hdr.add_theme_color_override("font_color", Color(0.95, 0.78, 0.4))
	v.add_child(feel_hdr)

	_lbl_walk_pwr = Label.new()
	_lbl_walk_pwr.text = "Walk Tap Impulse = 1.00x (no Ctrl)"
	_lbl_walk_pwr.add_theme_font_size_override("font_size", 12)
	v.add_child(_lbl_walk_pwr)

	_sld_walk_pwr = HSlider.new()
	_sld_walk_pwr.min_value = 1.0
	_sld_walk_pwr.max_value = 1.35
	_sld_walk_pwr.step = 0.02
	_sld_walk_pwr.value = 1.0
	_sld_walk_pwr.focus_mode = Control.FOCUS_NONE
	_sld_walk_pwr.value_changed.connect(func(val: float) -> void:
		if _updating_ui: return
		_walk_power_scale = val
		_apply_fix_config()
	)
	v.add_child(_sld_walk_pwr)

	_lbl_sprint_pwr = Label.new()
	_lbl_sprint_pwr.text = "Sprint Push = 1.00x"
	_lbl_sprint_pwr.add_theme_font_size_override("font_size", 12)
	v.add_child(_lbl_sprint_pwr)

	_sld_sprint_pwr = HSlider.new()
	_sld_sprint_pwr.min_value = 1.0
	_sld_sprint_pwr.max_value = 1.50
	_sld_sprint_pwr.step = 0.02
	_sld_sprint_pwr.value = 1.0
	_sld_sprint_pwr.focus_mode = Control.FOCUS_NONE
	_sld_sprint_pwr.value_changed.connect(func(val: float) -> void:
		if _updating_ui: return
		_sprint_power_scale = val
		_apply_fix_config()
	)
	v.add_child(_sld_sprint_pwr)

	_lbl_knock_on = Label.new()
	_lbl_knock_on.text = "Knock-On (x2 Sprint) = 1.35x"
	_lbl_knock_on.add_theme_font_size_override("font_size", 12)
	v.add_child(_lbl_knock_on)

	_sld_knock_on = HSlider.new()
	_sld_knock_on.min_value = 1.20
	_sld_knock_on.max_value = 1.90
	_sld_knock_on.step = 0.05
	_sld_knock_on.value = 1.35
	_sld_knock_on.focus_mode = Control.FOCUS_NONE
	_sld_knock_on.value_changed.connect(func(val: float) -> void:
		if _updating_ui: return
		_knock_on_mult = val
		_apply_fix_config()
	)
	v.add_child(_sld_knock_on)

	_lbl_lin_fric = Label.new()
	_lbl_lin_fric.text = "Grass Linear Friction = 2.05 m/s^2 (def 2.05)"
	_lbl_lin_fric.add_theme_font_size_override("font_size", 12)
	v.add_child(_lbl_lin_fric)

	_sld_lin_fric = HSlider.new()
	_sld_lin_fric.min_value = 1.00
	_sld_lin_fric.max_value = 4.00
	_sld_lin_fric.step = 0.05
	_sld_lin_fric.value = 2.05
	_sld_lin_fric.focus_mode = Control.FOCUS_NONE
	_sld_lin_fric.value_changed.connect(func(val: float) -> void:
		if _updating_ui: return
		_linear_friction = val
		_apply_fix_config()
	)
	v.add_child(_sld_lin_fric)

	var row_presets := HBoxContainer.new()
	row_presets.add_child(_make_btn("All OFF (Orig)", func() -> void:
		_sync_smoother = false
		_fix_root_z = false
		_fix_smuggle = false
		_forward_floor_m = 0.0
		_disable_ctrl_coll = false
		_fix_turn_rollout = false
		_walk_power_scale = 1.0
		_sprint_power_scale = 1.0
		_knock_on_mult = 1.35
		_linear_friction = 1.65
		_apply_fix_config()
	))
	row_presets.add_child(_make_btn("Core Fixes", func() -> void:
		_sync_smoother = true
		_fix_root_z = true
		_fix_smuggle = true
		_forward_floor_m = 0.12
		_disable_ctrl_coll = false
		_fix_turn_rollout = true
		_walk_power_scale = 1.0
		_sprint_power_scale = 1.0
		_knock_on_mult = 1.35
		_linear_friction = 1.65
		_apply_fix_config()
	))
	row_presets.add_child(_make_btn("Game Default", func() -> void:
		_sync_smoother = true
		_fix_root_z = true
		_fix_smuggle = true
		_forward_floor_m = 0.12
		_disable_ctrl_coll = false
		_fix_turn_rollout = true
		_walk_power_scale = 1.06
		_sprint_power_scale = 1.32
		_knock_on_mult = 1.35
		_linear_friction = 2.05
		_apply_fix_config()
	))
	v.add_child(row_presets)

	_chk_markers = _make_chk("Show Foot & Ball Contact Markers", true, func(on: bool) -> void:
		_show_markers = on
	)
	v.add_child(_chk_markers)

	# Right telemetry panel
	var right := PanelContainer.new()
	right.add_theme_stylebox_override("panel", _panel_style())
	right.anchor_left = 1.0
	right.anchor_right = 1.0
	right.offset_left = -430
	right.offset_right = -14
	right.offset_top = 14
	_ui_layer.add_child(right)

	var rv := VBoxContainer.new()
	rv.add_theme_constant_override("separation", 6)
	right.add_child(rv)

	_lbl_telemetry = Label.new()
	_lbl_telemetry.add_theme_font_size_override("font_size", 13)
	_lbl_telemetry.text = "Initializing Dribble Lab..."
	rv.add_child(_lbl_telemetry)

	rv.add_child(HSeparator.new())

	_lbl_history = Label.new()
	_lbl_history.add_theme_font_size_override("font_size", 12)
	_lbl_history.add_theme_color_override("font_color", Color(0.82, 0.9, 0.85))
	_lbl_history.text = "Recent touches:\n  (dribble to record)"
	rv.add_child(_lbl_history)
