extends Node3D
# Interactive 3D Goalkeeper Plasticity & Animation Lab.
# Loads GameplayFootball .anim clips directly (original or Mixamo-converted),
# plays them on the shipped 14-bone gpf_fullbody.glb skeleton, and lets you
# experiment with live 2-bone arm IK, torso follow, target ball offsets,
# ballistic shots, slow-motion, frame stepping, and raw-arm ghost comparisons.

const _Hands := preload("res://scripts/match/gpf_hands.gd")
const _Deflection := preload("res://scripts/lab/keeper_deflection.gd")
const BODY_SCENE := "res://assets/models/gpf_fullbody.glb"
const BALL_SCENE := "res://assets/models/gpf_ball.glb"
const BALL_TEXTURE := "res://assets/gpf/media/objects/balls/ball.jpg"
const GOALIE_KIT := "res://assets/models/players/goalie_kit.png"
const SKIN_TEX := "res://assets/models/players/skin01.png"
const HAIR_TEX := "res://assets/models/players/hair/darkblonde.png"

# Raw GPF -> Godot world basis (identical to scenes/gpf_slice.tscn Actors node).
# Raw +X (left) -> Godot -X, Raw +Y (behind keeper) -> Godot +Z, Raw +Z (up) -> Godot +Y.
const RAW_TO_WORLD := Basis(
	Vector3(-1.0, 0.0, 0.0),
	Vector3(0.0, 0.0, 1.0),
	Vector3(0.0, 1.0, 0.0)
)

const GOAL_LINE_Y := 0.55
const GOAL_HALF_W := 3.7
const GOAL_HEIGHT := 2.5
const GOAL_DEPTH := 2.55
const GRAVITY := 9.81
const CONTACT_THRESHOLD_M := 0.065

enum BallMode {
	REALISTIC_SHOT = 0,
	GPF_FORCE_TOUCH = 1,
	STATIC_TARGET = 2,
}

# Scene nodes
var _stage: Node3D
var _camera: Camera3D
var _body_root: Node3D
var _skeleton: Skeleton3D
var _skin_mat: StandardMaterial3D
var _bone_indices: Dictionary = {}
var _ball_node: Node3D
var _nominal_marker: MeshInstance3D
var _target_marker: MeshInstance3D
var _origin_marker: MeshInstance3D
var _target_drop_line: MeshInstance3D
var _gap_line: MeshInstance3D
var _ghost_root: Node3D
var _ghost_segments: Dictionary = {}
var _trajectory_mesh: MeshInstance3D
var _deflect_trajectory_mesh: MeshInstance3D
var _claim_zone_mesh: MeshInstance3D
var _claim_zone_mat: StandardMaterial3D

# Data & playback state
var _anim_root: String = ""
var _all_entries: Array[Dictionary] = []
var _filtered_entries: Array[Dictionary] = []
var _base_clip: GpfAnimClip
var _clip: GpfAnimClip
var _ik := KeeperArmIk.new()

var _mirror: bool = false
var _playing: bool = true
var _loop: bool = true
var _speed: float = 0.5
var _frame_f: float = 0.0
var _target_offset: Vector3 = Vector3(0.0, 0.0, 0.25)
var _use_abs_target: bool = false
var _abs_target: Vector3 = Vector3(-2.6, -0.4, 1.85)
var _use_custom_origin: bool = false
var _origin_x: float = 0.0
var _origin_dist: float = 16.0
var _origin_z: float = 0.11
var _keeper_advance_y: float = 0.0
var _pass_yaw_deg: float = 0.0
var _ball_mode: int = BallMode.REALISTIC_SHOT
var _shot_speed: float = 26.0
var _deflect_mode: int = _Deflection.Mode.AUTO
var _gk_skill: float = 0.75
var _allow_power_through: bool = true
var _show_ghost: bool = true
var _show_markers: bool = true
var _show_claim_zone: bool = false
var _wear_gloves: bool = true

# Cached shot kinematics (computed per clip + target offset)
var _shot_start: Vector3 = Vector3(0.0, -10.5, 0.11)
var _shot_launch_frame: float = 0.0
var _shot_v0: Vector3 = Vector3.ZERO
var _shot_v_at_touch: Vector3 = Vector3.ZERO
var _touch_stats_cache: Dictionary = {}
var _deflect_result: Dictionary = {}
var _last_stats: Dictionary = {}

# Orbit camera state (in Godot world space)
var _cam_pivot: Vector3 = Vector3(0.0, 1.15, 0.0)
var _cam_yaw: float = 0.28
var _cam_pitch: float = 0.22
var _cam_dist: float = 5.4
var _dragging_orbit: bool = false
var _dragging_pan: bool = false

# UI widgets
var _ui_panel: PanelContainer
var _category_opt: OptionButton
var _anim_opt: OptionButton
var _mirror_chk: CheckBox
var _play_btn: Button
var _loop_chk: CheckBox
var _frame_slider: HSlider
var _frame_label: Label
var _speed_buttons: Dictionary = {}

var _target_mode_opt: OptionButton
var _off_x_slider: HSlider
var _off_y_slider: HSlider
var _off_z_slider: HSlider
var _off_x_val: Label
var _off_y_val: Label
var _off_z_val: Label
var _envelope_label: Label
var _abs_x_slider: HSlider
var _abs_y_slider: HSlider
var _abs_z_slider: HSlider
var _abs_x_val: Label
var _abs_y_val: Label
var _abs_z_val: Label
var _offset_box: VBoxContainer
var _abs_box: VBoxContainer
var _origin_custom_chk: CheckBox
var _orig_x_slider: HSlider
var _orig_dist_slider: HSlider
var _orig_z_slider: HSlider
var _orig_x_val: Label
var _orig_dist_val: Label
var _orig_z_val: Label
var _keeper_adv_slider: HSlider
var _keeper_adv_val: Label
var _pass_yaw_slider: HSlider
var _pass_yaw_val: Label
var _ball_mode_opt: OptionButton
var _shot_speed_slider: HSlider
var _shot_speed_val: Label
var _deflect_mode_opt: OptionButton
var _gk_skill_slider: HSlider
var _gk_skill_val: Label
var _power_thru_chk: CheckBox

var _ik_chk: CheckBox
var _ghost_chk: CheckBox
var _markers_chk: CheckBox
var _arm_mode_opt: OptionButton
var _strength_slider: HSlider
var _torso_slider: HSlider
var _shoulder_slider: HSlider
var _window_slider: HSlider
var _boost_slider: HSlider
var _strength_val: Label
var _torso_val: Label
var _shoulder_val: Label
var _window_val: Label
var _boost_val: Label

var _hud_title: Label
var _hud_meta: Label
var _hud_gap_raw: Label
var _hud_gap_ik: Label
var _hud_deltas: Label
var _hud_deflect: Label
var _hud_claim: Label
var _hud_outcome: Label
var _claim_zone_chk: CheckBox
var _updating_ui: bool = false


func _ready() -> void:
	# Silence shell music autoload inside the standalone lab.
	var music := get_node_or_null("/root/UiMusic")
	if music != null and music.has_method("set_match_active"):
		music.set_match_active(true)
	_build_environment()
	_build_stage()
	_build_keeper()
	_build_ball_and_markers()
	_build_ghost_arms()
	_build_ui()

	_anim_root = GpfAnimClip.find_default_anim_root()
	_reload_catalog("mixamo")
	_apply_camera_preset(1)


func _process(delta: float) -> void:
	if _clip == null:
		return
	if _playing:
		# GameplayFootball .anim runs at 100 Hz (10 ms per frame).
		var total := maxf(1.0, float(_clip.frame_count))
		# Add 25 frames of post-clip tail so ball bounce / landing is visible before looping.
		var loop_end := total + 25.0
		_frame_f += delta * 100.0 * _speed
		if _frame_f > loop_end:
			if _loop:
				_frame_f = 0.0
			else:
				_frame_f = loop_end
				_playing = false
				_sync_play_button()
		_update_frame_ui()
	_evaluate_and_render()


func _unhandled_input(event: InputEvent) -> void:
	if event is InputEventMouseButton:
		var mb := event as InputEventMouseButton
		if mb.button_index == MOUSE_BUTTON_WHEEL_UP and mb.pressed:
			_cam_dist = clampf(_cam_dist * 0.9, 1.4, 24.0)
			_update_camera()
		elif mb.button_index == MOUSE_BUTTON_WHEEL_DOWN and mb.pressed:
			_cam_dist = clampf(_cam_dist * 1.11, 1.4, 24.0)
			_update_camera()
		elif mb.button_index == MOUSE_BUTTON_RIGHT or mb.button_index == MOUSE_BUTTON_LEFT:
			if mb.shift_pressed:
				_dragging_pan = mb.pressed
				if not mb.pressed:
					_dragging_orbit = false
			else:
				_dragging_orbit = mb.pressed
				if not mb.pressed:
					_dragging_pan = false
		elif mb.button_index == MOUSE_BUTTON_MIDDLE:
			_dragging_pan = mb.pressed
	elif event is InputEventMouseMotion:
		var mm := event as InputEventMouseMotion
		if _dragging_orbit:
			_cam_yaw -= mm.relative.x * 0.007
			_cam_pitch = clampf(_cam_pitch + mm.relative.y * 0.007, -0.35, 1.45)
			_update_camera()
		elif _dragging_pan:
			var right := _camera.global_basis.x
			var up := _camera.global_basis.y
			var pan_scale := _cam_dist * 0.0018
			_cam_pivot -= right * mm.relative.x * pan_scale
			_cam_pivot += up * mm.relative.y * pan_scale
			_update_camera()
	elif event is InputEventKey:
		var ke := event as InputEventKey
		if not ke.pressed or ke.echo:
			return
		match ke.keycode:
			KEY_SPACE:
				_toggle_play()
			KEY_LEFT:
				_step_frame(-1)
			KEY_RIGHT:
				_step_frame(1)
			KEY_T:
				_jump_to_touch()
			KEY_I:
				_ik.enabled = not _ik.enabled
				_ik_chk.button_pressed = _ik.enabled
				_recompute_shot_and_touch_cache()
				_evaluate_and_render()
			KEY_M:
				_mirror = not _mirror
				_mirror_chk.button_pressed = _mirror
				_apply_mirror_state()
			KEY_G:
				_show_ghost = not _show_ghost
				_ghost_chk.button_pressed = _show_ghost
				_evaluate_and_render()
			KEY_V:
				_show_markers = not _show_markers
				_markers_chk.button_pressed = _show_markers
				_evaluate_and_render()
			KEY_R:
				_randomize_offset()
			KEY_H:
				_ui_panel.visible = not _ui_panel.visible
			KEY_1:
				_apply_camera_preset(1)
			KEY_2:
				_apply_camera_preset(2)
			KEY_3:
				_apply_camera_preset(3)
			KEY_4:
				_apply_camera_preset(4)
			KEY_5:
				_apply_camera_preset(5)


# ---------------------------------------------------------------------------
# Public API (also used by headless verification tests)
# ---------------------------------------------------------------------------

func load_clip_by_path(path: String, label: String = "") -> bool:
	var loaded := GpfAnimClip.load_from_file(path, label)
	if loaded == null:
		return false
	_base_clip = loaded
	# Auto-stage gk_miss 2.6 m off the goal line with a looping chip ("за шиворот")
	# and catch_out_jump with a high flank cross + Cross Claim Zone visualization!
	var low_name := loaded.display_name.to_lower()
	var is_miss_lob := low_name.contains("gk_miss")
	var is_cross_claim := low_name.contains("catch_out_jump")
	if is_miss_lob:
		_keeper_advance_y = 3.2
		_use_abs_target = false
		_target_offset = Vector3.ZERO
		_use_custom_origin = true
		_origin_x = 0.0
		_origin_dist = 16.5
		_origin_z = 0.11
		_shot_speed = 12.0
		_show_claim_zone = false
	elif is_cross_claim:
		_keeper_advance_y = 2.0
		_use_abs_target = false
		_target_offset = Vector3.ZERO
		_use_custom_origin = true
		_origin_x = 18.0
		_origin_dist = 9.5
		_origin_z = 0.11
		_shot_speed = 15.0
		_show_claim_zone = true
		_set_speed(1.35)
		_cam_pivot = Vector3(0.0, 1.35, -2.6)
		_cam_yaw = -0.45
		_cam_pitch = 0.28
		_cam_dist = 11.5
		_update_camera()
	else:
		_show_claim_zone = low_name.contains("catch_top_jump")
		if _keeper_advance_y > 0.01:
			_keeper_advance_y = 0.0
			_use_custom_origin = false
			_shot_speed = 26.0
	if _claim_zone_chk != null:
		_updating_ui = true
		_claim_zone_chk.button_pressed = _show_claim_zone
		_updating_ui = false
	_sync_keeper_advance_ui()
	_sync_origin_ui()
	if _shot_speed_slider != null:
		_updating_ui = true
		_shot_speed_slider.value = _shot_speed
		_shot_speed_val.text = "%.0f m/s" % _shot_speed
		_updating_ui = false
	_apply_mirror_state()
	return true


func set_keeper_advance(meters: float) -> void:
	_keeper_advance_y = clampf(meters, 0.0, 9.0)
	_sync_keeper_advance_ui()
	_recompute_shot_and_touch_cache()
	_evaluate_and_render()


func set_pass_yaw(deg: float) -> void:
	_pass_yaw_deg = clampf(deg, -90.0, 90.0)
	if _pass_yaw_slider != null:
		_updating_ui = true
		_pass_yaw_slider.value = _pass_yaw_deg
		_pass_yaw_val.text = "%+.0f°" % _pass_yaw_deg
		_updating_ui = false
	_recompute_shot_and_touch_cache()
	_evaluate_and_render()


# Mimics C++ GameplayFootball rotationSmuggle: smoothly pivots up to 40 deg during wind-up,
# pre-orienting any remainder beyond 40 deg at frame 0.
func _distribution_yaw_rad(frame_f: float) -> float:
	if _clip == null or not _clip.is_distribution() or absf(_pass_yaw_deg) < 0.1:
		return 0.0
	var total_rad := deg_to_rad(_pass_yaw_deg)
	var max_smuggle := deg_to_rad(40.0)
	var smuggle := clampf(total_rad, -max_smuggle, max_smuggle)
	var base_rad := total_rad - smuggle
	var pivot_end := float(_clip.drop_frame()) if _clip.is_drop_kick() else float(_clip.touch_frame)
	var tf := maxf(1.0, pivot_end)
	var u := clampf(frame_f / tf, 0.0, 1.0)
	var ease_u := 0.5 - 0.5 * cos(PI * u)
	return base_rad + smuggle * ease_u


func _apply_yaw_to_pose_and_stats(pose: Dictionary, stats: Dictionary, yaw_rad: float) -> void:
	if absf(yaw_rad) < 1e-4:
		return
	var qz := Quaternion(Vector3(0.0, 0.0, 1.0), yaw_rad)
	var bz := Basis(qz)
	pose["player"]["pos"] = qz * (pose["player"]["pos"] as Vector3)
	pose["body"]["rot"] = (qz * (pose["body"]["rot"] as Quaternion)).normalized()
	var fk := KeeperArmIk.compute_fk(pose)
	stats["left_palm_ik"] = (fk["left_palm"] as Transform3D).origin
	stats["right_palm_ik"] = (fk["right_palm"] as Transform3D).origin
	stats["left_elbow_tf"] = fk["left_elbow"]
	stats["right_elbow_tf"] = fk["right_elbow"]
	# Keep raw refs consistent for debug overlays.
	stats["left_shoulder_raw"] = bz * (stats["left_shoulder_raw"] as Vector3)
	stats["right_shoulder_raw"] = bz * (stats["right_shoulder_raw"] as Vector3)


func _sync_keeper_advance_ui() -> void:
	if _body_root != null:
		_body_root.position = Vector3(0.0, -_keeper_advance_y, 0.0)
	if _ghost_root != null:
		_ghost_root.position = Vector3(0.0, -_keeper_advance_y, 0.0)
	if _keeper_adv_slider != null:
		_updating_ui = true
		_keeper_adv_slider.value = _keeper_advance_y
		_keeper_adv_val.text = "%.1f m" % _keeper_advance_y
		_updating_ui = false


func set_target_offset(offset: Vector3) -> void:
	_use_abs_target = false
	_target_offset = offset
	_sync_target_mode_ui()
	_sync_offset_sliders()
	_recompute_shot_and_touch_cache()
	_evaluate_and_render()


func set_ik_enabled(val: bool) -> void:
	_ik.enabled = val
	if _ik_chk != null:
		_ik_chk.button_pressed = val
	_recompute_shot_and_touch_cache()
	_evaluate_and_render()


func set_frame(frame_f: float) -> void:
	_frame_f = maxf(0.0, frame_f)
	_update_frame_ui()
	_evaluate_and_render()


func get_current_stats() -> Dictionary:
	return _last_stats.duplicate(true)


func get_touch_stats() -> Dictionary:
	return _touch_stats_cache.duplicate(true)


func get_ik_solver() -> KeeperArmIk:
	return _ik


func get_current_clip() -> GpfAnimClip:
	return _clip


func set_shot_speed(spd: float) -> void:
	_shot_speed = clampf(spd, 10.0, 36.0)
	if _shot_speed_slider != null:
		_updating_ui = true
		_shot_speed_slider.value = _shot_speed
		_shot_speed_val.text = "%.0f m/s" % _shot_speed
		_updating_ui = false
	_recompute_shot_and_touch_cache()
	_evaluate_and_render()


func set_gk_skill(skill: float) -> void:
	_gk_skill = clampf(skill, 0.20, 1.0)
	if _gk_skill_slider != null:
		_updating_ui = true
		_gk_skill_slider.value = _gk_skill
		_gk_skill_val.text = "%.2f" % _gk_skill
		_updating_ui = false
	_recompute_shot_and_touch_cache()
	_evaluate_and_render()


func set_deflection_mode(mode: int) -> void:
	_deflect_mode = mode
	if _deflect_mode_opt != null:
		_updating_ui = true
		_deflect_mode_opt.select(mode)
		_updating_ui = false
	_recompute_shot_and_touch_cache()
	_evaluate_and_render()


func set_allow_power_through(val: bool) -> void:
	_allow_power_through = val
	if _power_thru_chk != null:
		_updating_ui = true
		_power_thru_chk.button_pressed = val
		_updating_ui = false
	_recompute_shot_and_touch_cache()
	_evaluate_and_render()


func get_deflection_result() -> Dictionary:
	return _deflect_result.duplicate(true)


# ---------------------------------------------------------------------------
# Scene construction
# ---------------------------------------------------------------------------

func _build_environment() -> void:
	var env := Environment.new()
	var sky := Sky.new()
	var sky_mat := ProceduralSkyMaterial.new()
	sky_mat.sky_top_color = Color(0.24, 0.44, 0.72)
	sky_mat.sky_horizon_color = Color(0.68, 0.78, 0.88)
	sky_mat.ground_bottom_color = Color(0.14, 0.24, 0.14)
	sky_mat.ground_horizon_color = Color(0.26, 0.36, 0.24)
	sky.sky_material = sky_mat
	env.background_mode = Environment.BG_SKY
	env.sky = sky
	env.ambient_light_source = Environment.AMBIENT_SOURCE_SKY
	env.ambient_light_energy = 0.55
	env.tonemap_mode = Environment.TONE_MAPPER_ACES

	var world_env := WorldEnvironment.new()
	world_env.name = "WorldEnvironment"
	world_env.environment = env
	add_child(world_env)

	var sun := DirectionalLight3D.new()
	sun.name = "Sun"
	sun.rotation_degrees = Vector3(-42.0, -32.0, 0.0)
	sun.light_energy = 1.25
	sun.shadow_enabled = true
	add_child(sun)

	var fill := DirectionalLight3D.new()
	fill.name = "FillLight"
	fill.rotation_degrees = Vector3(-25.0, 145.0, 0.0)
	fill.light_energy = 0.42
	fill.shadow_enabled = false
	add_child(fill)

	_camera = Camera3D.new()
	_camera.name = "OrbitCamera"
	_camera.fov = 48.0
	_camera.current = true
	add_child(_camera)


func _build_stage() -> void:
	_stage = Node3D.new()
	_stage.name = "RawGpfStage"
	_stage.transform = Transform3D(RAW_TO_WORLD, Vector3.ZERO)
	add_child(_stage)

	# Striped green grass turf (in raw GPF: XY plane at Z=0).
	var pitch_root := Node3D.new()
	pitch_root.name = "Pitch"
	_stage.add_child(pitch_root)

	var mat_grass_a := StandardMaterial3D.new()
	mat_grass_a.albedo_color = Color(0.18, 0.44, 0.19)
	mat_grass_a.roughness = 0.92
	var mat_grass_b := StandardMaterial3D.new()
	mat_grass_b.albedo_color = Color(0.15, 0.39, 0.17)
	mat_grass_b.roughness = 0.92

	for i in range(-8, 9):
		var stripe := MeshInstance3D.new()
		var box := BoxMesh.new()
		box.size = Vector3(2.0, 26.0, 0.04)
		stripe.mesh = box
		stripe.material_override = mat_grass_a if (i % 2 == 0) else mat_grass_b
		stripe.position = Vector3(float(i) * 2.0, -6.5, -0.02)
		stripe.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		pitch_root.add_child(stripe)

	# Crisp white pitch markings (goal line, 6-yard box, penalty spot, 1m ruler ticks).
	var line_mat := StandardMaterial3D.new()
	line_mat.albedo_color = Color(0.95, 0.96, 0.94)
	line_mat.roughness = 0.75

	_add_line_strip(pitch_root, line_mat, Vector3(0.0, GOAL_LINE_Y, 0.004), Vector3(32.0, 0.12, 0.008))
	# 6-yard box (18.32 m wide, 5.5 m deep)
	_add_line_strip(pitch_root, line_mat, Vector3(0.0, GOAL_LINE_Y - 5.5, 0.004), Vector3(18.32, 0.12, 0.008))
	_add_line_strip(pitch_root, line_mat, Vector3(-9.16, GOAL_LINE_Y - 2.75, 0.004), Vector3(0.12, 5.5, 0.008))
	_add_line_strip(pitch_root, line_mat, Vector3(9.16, GOAL_LINE_Y - 2.75, 0.004), Vector3(0.12, 5.5, 0.008))
	# Penalty spot at 11 m from goal line
	var spot := MeshInstance3D.new()
	var cyl := CylinderMesh.new()
	cyl.top_radius = 0.14
	cyl.bottom_radius = 0.14
	cyl.height = 0.01
	spot.mesh = cyl
	spot.rotation_degrees = Vector3(90.0, 0.0, 0.0)
	spot.position = Vector3(0.0, GOAL_LINE_Y - 11.0, 0.005)
	spot.material_override = line_mat
	pitch_root.add_child(spot)

	# 1m scale ticks along the keeper line (Y=0) so dive distance is readable at a glance.
	var tick_mat := StandardMaterial3D.new()
	tick_mat.albedo_color = Color(1.0, 1.0, 1.0, 0.35)
	tick_mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	for m in range(-4, 5):
		_add_line_strip(pitch_root, tick_mat, Vector3(float(m), 0.0, 0.005), Vector3(0.04, 0.35, 0.006))

	# White goal frame (7.4 m x 2.5 m x 2.55 m) + translucent net behind the keeper at Y = GOAL_LINE_Y.
	_build_goal_frame(pitch_root)

	# Cross-Claim Zone overlay (shows keeper's high-cross / corner claim territory in front of goal).
	_claim_zone_mesh = MeshInstance3D.new()
	var cz_box := BoxMesh.new()
	cz_box.size = Vector3(17.0, 8.5, 0.012)
	_claim_zone_mesh.mesh = cz_box
	_claim_zone_mat = StandardMaterial3D.new()
	_claim_zone_mat.albedo_color = Color(0.18, 0.92, 0.62, 0.24)
	_claim_zone_mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	_claim_zone_mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	_claim_zone_mesh.material_override = _claim_zone_mat
	_claim_zone_mesh.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	_claim_zone_mesh.visible = _show_claim_zone
	pitch_root.add_child(_claim_zone_mesh)


func _add_line_strip(parent: Node3D, mat: Material, pos: Vector3, size: Vector3) -> void:
	var mi := MeshInstance3D.new()
	var box := BoxMesh.new()
	box.size = size
	mi.mesh = box
	mi.material_override = mat
	mi.position = pos
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	parent.add_child(mi)


func _build_goal_frame(parent: Node3D) -> void:
	var goal_root := Node3D.new()
	goal_root.name = "Goal"
	parent.add_child(goal_root)

	var post_mat := StandardMaterial3D.new()
	post_mat.albedo_color = Color(0.96, 0.96, 0.96)
	post_mat.roughness = 0.35
	post_mat.metallic = 0.1

	var r := 0.06
	# Left & right posts (along Z)
	for sx in [-1.0, 1.0]:
		var post := _make_cylinder(r, GOAL_HEIGHT, post_mat)
		post.rotation_degrees = Vector3(90.0, 0.0, 0.0)
		post.position = Vector3(sx * GOAL_HALF_W, GOAL_LINE_Y, GOAL_HEIGHT * 0.5)
		goal_root.add_child(post)

		# Back stanchions (top & bottom depth bars)
		var top_bar := _make_cylinder(r * 0.6, GOAL_DEPTH, post_mat)
		top_bar.position = Vector3(sx * GOAL_HALF_W, GOAL_LINE_Y + GOAL_DEPTH * 0.5, GOAL_HEIGHT)
		goal_root.add_child(top_bar)

		var bot_bar := _make_cylinder(r * 0.6, GOAL_DEPTH, post_mat)
		bot_bar.position = Vector3(sx * GOAL_HALF_W, GOAL_LINE_Y + GOAL_DEPTH * 0.5, 0.03)
		goal_root.add_child(bot_bar)

		var back_post := _make_cylinder(r * 0.6, GOAL_HEIGHT, post_mat)
		back_post.rotation_degrees = Vector3(90.0, 0.0, 0.0)
		back_post.position = Vector3(sx * GOAL_HALF_W, GOAL_LINE_Y + GOAL_DEPTH, GOAL_HEIGHT * 0.5)
		goal_root.add_child(back_post)

	# Crossbar & back top/bottom bars (along X)
	var crossbar := _make_cylinder(r, GOAL_HALF_W * 2.0 + r * 2.0, post_mat)
	crossbar.rotation_degrees = Vector3(0.0, 0.0, 90.0)
	crossbar.position = Vector3(0.0, GOAL_LINE_Y, GOAL_HEIGHT)
	goal_root.add_child(crossbar)

	var back_top := _make_cylinder(r * 0.55, GOAL_HALF_W * 2.0, post_mat)
	back_top.rotation_degrees = Vector3(0.0, 0.0, 90.0)
	back_top.position = Vector3(0.0, GOAL_LINE_Y + GOAL_DEPTH, GOAL_HEIGHT)
	goal_root.add_child(back_top)

	# Translucent net panels (back, roof, left, right)
	var net_mat := StandardMaterial3D.new()
	net_mat.albedo_color = Color(0.92, 0.96, 1.0, 0.14)
	net_mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	net_mat.cull_mode = BaseMaterial3D.CULL_DISABLED
	net_mat.roughness = 0.8

	_add_line_strip(goal_root, net_mat, Vector3(0.0, GOAL_LINE_Y + GOAL_DEPTH, GOAL_HEIGHT * 0.5), Vector3(GOAL_HALF_W * 2.0, 0.02, GOAL_HEIGHT))
	_add_line_strip(goal_root, net_mat, Vector3(0.0, GOAL_LINE_Y + GOAL_DEPTH * 0.5, GOAL_HEIGHT), Vector3(GOAL_HALF_W * 2.0, GOAL_DEPTH, 0.02))
	_add_line_strip(goal_root, net_mat, Vector3(-GOAL_HALF_W, GOAL_LINE_Y + GOAL_DEPTH * 0.5, GOAL_HEIGHT * 0.5), Vector3(0.02, GOAL_DEPTH, GOAL_HEIGHT))
	_add_line_strip(goal_root, net_mat, Vector3(GOAL_HALF_W, GOAL_LINE_Y + GOAL_DEPTH * 0.5, GOAL_HEIGHT * 0.5), Vector3(0.02, GOAL_DEPTH, GOAL_HEIGHT))


func _make_cylinder(radius: float, height: float, mat: Material) -> MeshInstance3D:
	var mi := MeshInstance3D.new()
	var cyl := CylinderMesh.new()
	cyl.top_radius = radius
	cyl.bottom_radius = radius
	cyl.height = height
	cyl.radial_segments = 12
	mi.mesh = cyl
	mi.material_override = mat
	return mi


func _build_keeper() -> void:
	var packed := load(BODY_SCENE) as PackedScene
	if packed == null:
		push_error("KeeperLab: could not load " + BODY_SCENE)
		return
	_body_root = packed.instantiate() as Node3D
	_body_root.name = "Goalkeeper"
	_stage.add_child(_body_root)

	var found := _body_root.find_children("*", "Skeleton3D", true, false)
	if not found.is_empty():
		_skeleton = found[0] as Skeleton3D
		for i in _skeleton.get_bone_count():
			_bone_indices[_skeleton.get_bone_name(i)] = i

	# Dress as goalkeeper (same material slot convention as GpfActors).
	var kit_tex := load(GOALIE_KIT) as Texture2D
	var skin_tex := load(SKIN_TEX) as Texture2D
	var hair_tex := load(HAIR_TEX) as Texture2D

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
					if kit_tex != null:
						dup.albedo_texture = kit_tex
					mi.set_surface_override_material(surf, dup)
				"gpf_skin", "gpf_arm", "gpf_knee":
					if skin_tex != null:
						dup.albedo_texture = skin_tex
					mi.set_surface_override_material(surf, dup)
					if src.resource_name == "gpf_skin" or _skin_mat == null:
						_skin_mat = dup
				"gpf_hair":
					if hair_tex != null:
						dup.albedo_texture = hair_tex
					dup.cull_mode = BaseMaterial3D.CULL_DISABLED
					mi.set_surface_override_material(surf, dup)
	_Hands.attach_to_skeleton(_skeleton, _wear_gloves, _skin_mat)


func _build_ball_and_markers() -> void:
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
				(node as MeshInstance3D).cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_ON
		_stage.add_child(_ball_node)
	else:
		var fallback := MeshInstance3D.new()
		var sp := SphereMesh.new()
		sp.radius = KeeperArmIk.BALL_RADIUS
		sp.height = KeeperArmIk.BALL_RADIUS * 2.0
		fallback.mesh = sp
		_ball_node = fallback
		_stage.add_child(_ball_node)

	# Nominal .anim touch point marker (cyan translucent sphere).
	_nominal_marker = MeshInstance3D.new()
	var sp_nom := SphereMesh.new()
	sp_nom.radius = 0.085
	sp_nom.height = 0.17
	_nominal_marker.mesh = sp_nom
	var mat_nom := StandardMaterial3D.new()
	mat_nom.albedo_color = Color(0.15, 0.85, 1.0, 0.45)
	mat_nom.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	mat_nom.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	_nominal_marker.material_override = mat_nom
	_stage.add_child(_nominal_marker)

	# Target ball point marker (yellow wireframe-like torus).
	_target_marker = MeshInstance3D.new()
	var torus := TorusMesh.new()
	torus.inner_radius = 0.115
	torus.outer_radius = 0.145
	_target_marker.mesh = torus
	var mat_tgt := StandardMaterial3D.new()
	mat_tgt.albedo_color = Color(1.0, 0.82, 0.12, 0.85)
	mat_tgt.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	mat_tgt.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	_target_marker.material_override = mat_tgt
	_stage.add_child(_target_marker)

	# Shot origin ring on the pitch (orange circle showing where the striker kicks from).
	_origin_marker = MeshInstance3D.new()
	var o_torus := TorusMesh.new()
	o_torus.inner_radius = 0.22
	o_torus.outer_radius = 0.30
	_origin_marker.mesh = o_torus
	var mat_orig := StandardMaterial3D.new()
	mat_orig.albedo_color = Color(1.0, 0.48, 0.12, 0.85)
	mat_orig.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	mat_orig.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	_origin_marker.material_override = mat_orig
	_stage.add_child(_origin_marker)

	# Vertical drop line from target to ground.
	_target_drop_line = MeshInstance3D.new()
	var drop_cyl := CylinderMesh.new()
	drop_cyl.top_radius = 0.008
	drop_cyl.bottom_radius = 0.008
	drop_cyl.height = 1.0
	_target_drop_line.mesh = drop_cyl
	var mat_drop := StandardMaterial3D.new()
	mat_drop.albedo_color = Color(1.0, 0.82, 0.12, 0.45)
	mat_drop.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	mat_drop.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	_target_drop_line.material_override = mat_drop
	_stage.add_child(_target_drop_line)

	# Contact gap line between closest active palm and ball surface.
	_gap_line = MeshInstance3D.new()
	var gap_cyl := CylinderMesh.new()
	gap_cyl.top_radius = 0.012
	gap_cyl.bottom_radius = 0.012
	gap_cyl.height = 1.0
	_gap_line.mesh = gap_cyl
	var mat_gap := StandardMaterial3D.new()
	mat_gap.albedo_color = Color(1.0, 0.25, 0.25, 0.9)
	mat_gap.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	_gap_line.material_override = mat_gap
	_stage.add_child(_gap_line)

	# Shot trajectory preview curve (ImmediateMesh).
	_trajectory_mesh = MeshInstance3D.new()
	_trajectory_mesh.mesh = ImmediateMesh.new()
	var traj_mat := StandardMaterial3D.new()
	traj_mat.albedo_color = Color(1.0, 0.95, 0.55, 0.55)
	traj_mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	traj_mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	_trajectory_mesh.material_override = traj_mat
	_stage.add_child(_trajectory_mesh)

	# Outgoing deflection trajectory preview curve (color-coded by save outcome).
	_deflect_trajectory_mesh = MeshInstance3D.new()
	_deflect_trajectory_mesh.mesh = ImmediateMesh.new()
	var def_mat := StandardMaterial3D.new()
	def_mat.albedo_color = Color(0.25, 0.95, 0.85, 0.85)
	def_mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	def_mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	_deflect_trajectory_mesh.material_override = def_mat
	_stage.add_child(_deflect_trajectory_mesh)


func _build_ghost_arms() -> void:
	_ghost_root = Node3D.new()
	_ghost_root.name = "GhostRawArms"
	_stage.add_child(_ghost_root)

	var ghost_mat := StandardMaterial3D.new()
	ghost_mat.albedo_color = Color(0.25, 0.65, 1.0, 0.42)
	ghost_mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	ghost_mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	ghost_mat.no_depth_test = true

	var palm_mat := StandardMaterial3D.new()
	palm_mat.albedo_color = Color(0.25, 0.78, 1.0, 0.75)
	palm_mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	palm_mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	palm_mat.no_depth_test = true

	for key in ["l_upper", "l_fore", "r_upper", "r_fore"]:
		var seg := MeshInstance3D.new()
		var cyl := CylinderMesh.new()
		cyl.top_radius = 0.022
		cyl.bottom_radius = 0.022
		cyl.height = 1.0
		seg.mesh = cyl
		seg.material_override = ghost_mat
		_ghost_root.add_child(seg)
		_ghost_segments[key] = seg

	for key in ["l_palm", "r_palm"]:
		var sp_node := MeshInstance3D.new()
		var sp := SphereMesh.new()
		sp.radius = 0.045
		sp.height = 0.09
		sp_node.mesh = sp
		sp_node.material_override = palm_mat
		_ghost_root.add_child(sp_node)
		_ghost_segments[key] = sp_node


# ---------------------------------------------------------------------------
# Catalog & Clip selection
# ---------------------------------------------------------------------------

func _reload_catalog(preferred_category: String = "") -> void:
	_all_entries = GpfAnimClip.scan_directory(_anim_root)
	var lab_dir := ProjectSettings.globalize_path("res://assets/lab_anims")
	if DirAccess.dir_exists_absolute(lab_dir):
		var lab_entries := GpfAnimClip.scan_directory(lab_dir)
		for e in lab_entries:
			_all_entries.append(e)

	var categories_map := {}
	for e in _all_entries:
		categories_map[String(e["category"])] = true
	var categories: Array[String] = []
	for c in categories_map.keys():
		categories.append(String(c))
	categories.sort()

	_updating_ui = true
	_category_opt.clear()
	var selected_cat_idx := 0
	var fallback_deflect_idx := -1
	var found_preferred := false
	for i in categories.size():
		_category_opt.add_item(categories[i])
		if categories[i] == preferred_category:
			selected_cat_idx = i
			found_preferred = true
		if categories[i] == "deflect":
			fallback_deflect_idx = i
	_category_opt.add_item("ALL")
	if not found_preferred and fallback_deflect_idx >= 0:
		selected_cat_idx = fallback_deflect_idx
	_category_opt.select(selected_cat_idx)
	_updating_ui = false

	_populate_anim_list()


func _populate_anim_list() -> void:
	_filtered_entries.clear()
	var cat := _category_opt.get_item_text(_category_opt.selected) if _category_opt.item_count > 0 else "ALL"
	for e in _all_entries:
		if cat == "ALL" or String(e["category"]) == cat:
			_filtered_entries.append(e)

	_updating_ui = true
	_anim_opt.clear()
	var default_idx := 0
	for i in _filtered_entries.size():
		var name_str := String(_filtered_entries[i]["name"])
		_anim_opt.add_item(name_str)
		# Pick catch_out_jump (or fallback gk_drop_kick / diving_save_9) as the initial showcase clip.
		if name_str.ends_with("catch_out_jump"):
			default_idx = i
		elif default_idx == 0 and (name_str.ends_with("gk_drop_kick") or name_str.ends_with("diving_save_9") or name_str.ends_with("090_midheight_deflect_far")):
			default_idx = i
	if _anim_opt.item_count > 0:
		_anim_opt.select(default_idx)
	_updating_ui = false

	if not _filtered_entries.is_empty():
		var entry := _filtered_entries[default_idx]
		load_clip_by_path(String(entry["path"]), String(entry["name"]))


func _apply_mirror_state() -> void:
	if _base_clip == null:
		return
	_clip = _base_clip.mirrored() if _mirror else _base_clip
	_frame_f = 0.0
	if _frame_slider != null:
		_updating_ui = true
		_frame_slider.max_value = maxf(1.0, float(_clip.frame_count))
		_frame_slider.value = 0.0
		_updating_ui = false
	_apply_clip_envelope_to_sliders()
	_recompute_shot_and_touch_cache()
	_evaluate_and_render()


func _apply_clip_envelope_to_sliders() -> void:
	if _clip == null or _off_x_slider == null:
		return
	var env := KeeperArmIk.compute_clip_envelope(_clip)
	var use_env := _ik.respect_clip_envelope and _clip.touch_frame >= 0
	var xmin := float(env["dx_min"]) if use_env else -0.60
	var xmax := float(env["dx_max"]) if use_env else 0.60
	var ymin := float(env["dy_min"]) if use_env else -0.45
	var ymax := float(env["dy_max"]) if use_env else 0.45
	var zmin := float(env["dz_min"]) if use_env else maxf(-0.60, KeeperArmIk.BALL_RADIUS - _clip.touch_pos.z)
	var zmax := float(env["dz_max"]) if use_env else 0.65

	_updating_ui = true
	_off_x_slider.min_value = xmin
	_off_x_slider.max_value = xmax
	_off_y_slider.min_value = ymin
	_off_y_slider.max_value = ymax
	_off_z_slider.min_value = zmin
	_off_z_slider.max_value = zmax
	_target_offset = Vector3(
		clampf(_target_offset.x, xmin, xmax),
		clampf(_target_offset.y, ymin, ymax),
		clampf(_target_offset.z, zmin, zmax)
	)
	_updating_ui = false
	_sync_offset_sliders()

	if _envelope_label != null:
		if _clip.touch_frame < 0:
			_envelope_label.text = "Zone: Movement / No ball touch"
		else:
			_envelope_label.text = "Zone: %s  (Z %.2f..%.2f m, dZ %+.2f..%+.2f)" % [
				String(env["label"]), float(env["z_min"]), float(env["z_max"]), float(env["dz_min"]), float(env["dz_max"])
			]


# ---------------------------------------------------------------------------
# Kinematics, IK evaluation & rendering
# ---------------------------------------------------------------------------

func _keeper_offset() -> Vector3:
	return Vector3(0.0, -_keeper_advance_y, 0.0)


func _target_ball_pos() -> Vector3:
	if _use_abs_target:
		return Vector3(_abs_target.x, _abs_target.y, maxf(KeeperArmIk.BALL_RADIUS, _abs_target.z))
	if _clip == null:
		return Vector3(0.0, 0.0, KeeperArmIk.BALL_RADIUS) + _keeper_offset()
	if _clip.touch_frame < 0:
		var p_def := Vector3(0.0, -0.5, 1.2) + _target_offset + _keeper_offset()
		p_def.z = maxf(KeeperArmIk.BALL_RADIUS, p_def.z)
		return p_def
	var p := _clip.touch_pos + _target_offset + _keeper_offset()
	p.z = maxf(KeeperArmIk.BALL_RADIUS, p.z)
	return p


func set_absolute_target(pos: Vector3) -> void:
	_use_abs_target = true
	_abs_target = pos
	_sync_target_mode_ui()
	_recompute_shot_and_touch_cache()
	_evaluate_and_render()


func set_custom_origin(ox: float, dist: float, oz: float = 0.11) -> void:
	_use_custom_origin = true
	_origin_x = ox
	_origin_dist = dist
	_origin_z = oz
	_sync_origin_ui()
	_recompute_shot_and_touch_cache()
	_evaluate_and_render()


func _recompute_shot_and_touch_cache() -> void:
	if _clip == null:
		return
	var target := _target_ball_pos()
	if _clip.is_drop_kick() and _clip.touch_frame > _clip.drop_frame():
		var df := float(_clip.drop_frame())
		var tf := float(_clip.touch_frame)
		var res_drop := _ik.solve(_clip, df, target - _keeper_offset())
		var yaw_rel := _distribution_yaw_rad(df)
		_apply_yaw_to_pose_and_stats(res_drop["pose"], res_drop["stats"], yaw_rel)
		var db_drop := _compute_distribution_wrist_and_ball(res_drop["stats"], _clip, df, false)
		var p_drop: Vector3 = db_drop["pos"]
		var release_wrist_q: Quaternion = db_drop["wrist_q"]

		var res_kick := _ik.solve(_clip, tf, target - _keeper_offset())
		_apply_yaw_to_pose_and_stats(res_kick["pose"], res_kick["stats"], yaw_rel)
		_touch_stats_cache = res_kick["stats"]
		var qz_rel := Quaternion(Vector3(0.0, 0.0, 1.0), yaw_rel)
		var p_strike: Vector3 = qz_rel * _clip.touch_pos + _keeper_offset()
		p_strike.z = maxf(KeeperArmIk.BALL_RADIUS, p_strike.z)

		var drop_dur := maxf(0.05, (tf - df) * 0.01)
		var drop_arc := _build_drop_kick_drop_arc(p_drop, p_strike, drop_dur)

		var bdir := qz_rel * _clip.ball_direction()
		var side_perp := Vector3(-bdir.y, bdir.x, 0.0)
		var aim_dir := Vector3(bdir.x, bdir.y, 0.0) + side_perp * clampf(_target_offset.x * 0.6, -0.35, 0.35)
		aim_dir = aim_dir.normalized() if aim_dir.length_squared() > 1e-4 else Vector3(0.0, -1.0, 0.0)
		var kick_spd := clampf(_shot_speed * 1.05, 16.0, 34.0)
		var v_kick := aim_dir * kick_spd + Vector3(0.0, 0.0, clampf(kick_spd * 0.48, 8.5, 14.5))
		var sim_k := _Deflection._simulate_flight(p_strike, v_kick, 4.0)
		_deflect_result = {
			"is_distribution": true,
			"is_drop_kick": true,
			"outcome": _Deflection.Outcome.PARRY_WIDE,
			"outcome_name": "DROP KICK PUNT (%.1f m/s, yaw %+.0f°)" % [kick_spd, _pass_yaw_deg],
			"made_contact": true,
			"ball_held": false,
			"v_out": v_kick,
			"pass_speed": kick_spd,
			"release_wrist_q": release_wrist_q,
			"drop_points": drop_arc["points"],
			"drop_dt": float(drop_arc["step_dt"]),
			"drop_bounce_t": float(drop_arc["bounce_t"]),
			"flight_points": sim_k["points"],
			"flight_dt": float(sim_k["step_dt"]),
		}
		_shot_start = p_drop
		_shot_launch_frame = df
		_shot_v0 = v_kick
		_shot_v_at_touch = v_kick
	elif _clip.is_distribution() and _clip.touch_frame > 0:
		var res_d := _ik.solve(_clip, float(_clip.touch_frame), target - _keeper_offset())
		var yaw_rel := _distribution_yaw_rad(float(_clip.touch_frame))
		_apply_yaw_to_pose_and_stats(res_d["pose"], res_d["stats"], yaw_rel)
		_touch_stats_cache = res_d["stats"]
		var db_rel := _compute_distribution_wrist_and_ball(_touch_stats_cache, _clip, float(_clip.touch_frame), false)
		var release_pos: Vector3 = db_rel["pos"]
		var release_wrist_q: Quaternion = db_rel["wrist_q"]
		var bdir := Quaternion(Vector3(0.0, 0.0, 1.0), yaw_rel) * _clip.ball_direction()
		# Allow dX slider to fine-tune the pass angle slightly left/right on top of body yaw.
		var side_perp := Vector3(-bdir.y, bdir.x, 0.0)
		var aim_dir := Vector3(bdir.x, bdir.y, 0.0) + side_perp * clampf(_target_offset.x * 0.6, -0.35, 0.35)
		aim_dir = aim_dir.normalized() if aim_dir.length_squared() > 1e-4 else Vector3(0.0, -1.0, 0.0)
		var anim_t := String(_clip.meta.get("type", "shortpass"))
		var is_roll := (anim_t == "shortpass")
		var pass_spd := clampf(_shot_speed * 0.55, 7.0, 17.0) if is_roll else clampf(_shot_speed * 0.85, 11.0, 28.0)
		var v_pass := aim_dir * pass_spd + Vector3(0.0, 0.0, 0.0 if is_roll else clampf(pass_spd * 0.36, 4.5, 10.5))
		var sim_d := _Deflection._simulate_flight(release_pos, v_pass, 2.4 if is_roll else 3.6)
		_deflect_result = {
			"is_distribution": true,
			"outcome": _Deflection.Outcome.PARRY_WIDE,
			"outcome_name": "GROUND ROLL PASS (%.1f m/s, yaw %+.0f°)" % [pass_spd, _pass_yaw_deg] if is_roll else "OVERHAND THROW (%.1f m/s, yaw %+.0f°)" % [pass_spd, _pass_yaw_deg],
			"made_contact": true,
			"ball_held": false,
			"v_out": v_pass,
			"pass_speed": pass_spd,
			"release_wrist_q": release_wrist_q,
			"flight_points": sim_d["points"],
			"flight_dt": float(sim_d["step_dt"]),
		}
		_shot_start = release_pos
		_shot_launch_frame = float(_clip.touch_frame)
		_shot_v0 = v_pass
		_shot_v_at_touch = v_pass
	elif _clip.touch_frame > 0:
		var t_touch := float(_clip.touch_frame) * 0.01
		var spd := clampf(_shot_speed, 10.0, 36.0)
		var flight_t: float
		if _use_custom_origin:
			_shot_start = Vector3(_origin_x, GOAL_LINE_Y - _origin_dist, _origin_z)
			var raw_dist := (target - _shot_start).length()
			# Allow longer flight times (negative launch frame) for slow looping chips, crosses & corners!
			flight_t = clampf(raw_dist / spd, 0.14, 2.40)
			_shot_launch_frame = float(_clip.touch_frame) - flight_t * 100.0
		else:
			var in_dir := _clip.incoming_ball_direction()
			var horiz := Vector3(in_dir.x, in_dir.y, 0.0)
			if horiz.length_squared() < 0.01:
				horiz = Vector3(0.0, 1.0, 0.0)
			else:
				horiz = horiz.normalized()
			var max_flight_t := 19.0 / spd
			flight_t = clampf(minf(t_touch, max_flight_t), 0.12, max_flight_t)
			var dist := clampf(spd * flight_t, 3.5, 19.5)
			_shot_launch_frame = maxf(0.0, float(_clip.touch_frame) - flight_t * 100.0)
			_shot_start = Vector3(target.x, target.y, KeeperArmIk.BALL_RADIUS) - horiz * dist

		# Solve exact ballistic launch velocity so p(flight_t) == target.
		_shot_v0 = Vector3(
			(target.x - _shot_start.x) / flight_t,
			(target.y - _shot_start.y) / flight_t,
			(target.z - _shot_start.z + 0.5 * GRAVITY * flight_t * flight_t) / flight_t
		)
		_shot_v_at_touch = _shot_v0 + Vector3(0.0, 0.0, -GRAVITY * flight_t)

		# Pre-evaluate stats at exact touch_frame (in clip-local coordinates).
		var res := _ik.solve(_clip, float(_clip.touch_frame), target - _keeper_offset())
		_touch_stats_cache = res["stats"]
		var active_gap: float = float(_touch_stats_cache.get("gap_ik", 99.0)) if _ik.enabled else float(_touch_stats_cache.get("gap_raw", 99.0))
		_deflect_result = _Deflection.evaluate(
			target,
			_shot_v_at_touch,
			_touch_stats_cache,
			active_gap,
			_clip.is_holdball(),
			_ball_mode == BallMode.GPF_FORCE_TOUCH,
			_gk_skill,
			_deflect_mode,
			_allow_power_through
		)
	else:
		_shot_start = Vector3(0.0, -8.0, KeeperArmIk.BALL_RADIUS)
		_shot_launch_frame = 0.0
		_shot_v0 = Vector3.ZERO
		_shot_v_at_touch = Vector3.ZERO
		_touch_stats_cache = {}
		_deflect_result = {}
	_rebuild_trajectory_preview()


func _evaluate_and_render() -> void:
	if _clip == null:
		return
	var clamped_frame := clampf(_frame_f, 0.0, float(_clip.frame_count))
	var target := _target_ball_pos()
	var k_off := _keeper_offset()
	var solved := _ik.solve(_clip, clamped_frame, target - k_off)
	var pose: Dictionary = solved["pose"]
	_last_stats = solved["stats"]
	if _clip.is_distribution():
		_apply_yaw_to_pose_and_stats(pose, _last_stats, _distribution_yaw_rad(clamped_frame))
	if _body_root != null:
		_body_root.position = k_off
	if _ghost_root != null:
		_ghost_root.position = k_off

	_apply_pose_to_skeleton(pose)
	_update_wrists_and_ball(target)
	_update_markers_and_ghost(target)
	_update_hud()


func _apply_pose_to_skeleton(pose: Dictionary) -> void:
	if _skeleton == null:
		return
	for bone_name in GpfAnimClip.BONE_NAMES:
		var idx: int = _bone_indices.get(bone_name, -1)
		if idx < 0:
			continue
		var entry: Dictionary = pose[bone_name]
		_skeleton.set_bone_pose_position(idx, entry["pos"])
		_skeleton.set_bone_pose_rotation(idx, entry["rot"])


func _compute_distribution_wrist_and_ball(stats_dict: Dictionary, clip: GpfAnimClip, frame_f: float, apply_to_skeleton: bool) -> Dictionary:
	var k_off := _keeper_offset()
	var l_p: Vector3 = (stats_dict.get("left_palm_ik", Vector3.ZERO) as Vector3) + k_off
	var r_p: Vector3 = (stats_dict.get("right_palm_ik", Vector3.ZERO) as Vector3) + k_off
	var l_el_tf: Transform3D = stats_dict.get("left_elbow_tf", Transform3D.IDENTITY)
	var r_el_tf: Transform3D = stats_dict.get("right_elbow_tf", Transform3D.IDENTITY)
	var pdist := (l_p - r_p).length()
	var retain_side := "left" if clip.incoming_retain_bone().begins_with("left") else "right"
	var other_side := "right" if retain_side == "left" else "left"
	var retain_el_tf := l_el_tf if retain_side == "left" else r_el_tf
	var other_el_tf := r_el_tf if retain_side == "left" else l_el_tf
	var ret_p := l_p if retain_side == "left" else r_p
	var oth_p := r_p if retain_side == "left" else l_p
	var span_v := oth_p - ret_p
	var span_dir := span_v.normalized() if span_v.length_squared() > 1e-5 else Vector3(1.0, 0.0, 0.0)
	# Keep ball flush against the retaining palm as the free hand pulls away (never dragged into mid-air!).
	var two_hand := ret_p + span_dir * minf(pdist * 0.5, KeeperArmIk.BALL_RADIUS + 0.018)
	var u_ball := 1.0 - clampf((pdist - 0.25) / 0.16, 0.0, 1.0)
	var two_w := u_ball * u_ball * (3.0 - 2.0 * u_ball)
	# Wider blend window for wrist orientation so fast hand separation on overhand wind-up never flicks.
	var u_wr := 1.0 - clampf((pdist - 0.24) / 0.56, 0.0, 1.0)
	var wr_two_w := u_wr * u_wr * (3.0 - 2.0 * u_wr)

	# Progress toward release (0 = early wind-up, 1 = hand release).
	var tf := maxf(1.0, float(clip.drop_frame()) if clip.is_drop_kick() else float(clip.touch_frame))
	var rel_u := clampf(frame_f / tf, 0.0, 1.0)
	var yaw_q := Quaternion(Vector3(0.0, 0.0, 1.0), _distribution_yaw_rad(frame_f))
	var is_drop := clip.is_drop_kick()
	var is_overhand := not is_drop and String(clip.meta.get("type", "shortpass")) != "shortpass"
	var l_sh: Vector3 = stats_dict.get("left_shoulder_raw", Vector3(0.16, 0.0, 1.4))
	var r_sh: Vector3 = stats_dict.get("right_shoulder_raw", Vector3(-0.16, 0.0, 1.4))
	var sh_in_left := (r_sh - l_sh).normalized() if (r_sh - l_sh).length_squared() > 1e-4 else Vector3(-1.0, 0.0, 0.0)
	var two_hand_dir_ret := sh_in_left if retain_side == "left" else -sh_in_left
	# Desired palm normal:
	# - Drop kick: keep wrist calm & anatomical (cradling inward-upward along shoulder line, no twist spasm!).
	# - Ground roll (shortpass): cradles upward-forward during backswing -> bowls forward at grass level.
	# - Overhand throw (highpass): supinates palm upward-forward behind back -> drives forward-upward over the top.
	var cradle_dir: Vector3
	var cup_single: float
	var max_tw_deg: float
	if is_drop:
		cradle_dir = (two_hand_dir_ret * 0.85 + Vector3(0.0, 0.0, 0.52)).normalized()
		cup_single = 0.16 * (1.0 - 0.35 * rel_u)
		max_tw_deg = 22.0
	elif is_overhand:
		cradle_dir = (yaw_q * Vector3(0.0, -0.50, 0.86).lerp(Vector3(0.0, -0.86, 0.51), rel_u * rel_u)).normalized()
		cup_single = 0.16 * (1.0 - 0.65 * rel_u * rel_u)
		max_tw_deg = 85.0
	else:
		cradle_dir = (yaw_q * Vector3(0.0, -0.45, 0.90).lerp(Vector3(0.0, -0.90, 0.42), rel_u * rel_u)).normalized()
		cup_single = 0.24
		max_tw_deg = 45.0
	var desired_ret_dir := cradle_dir.lerp(two_hand_dir_ret, wr_two_w).normalized()

	var skel_arg: Skeleton3D = _skeleton if apply_to_skeleton else null
	var eff_max_tw := lerpf(max_tw_deg, 42.0, wr_two_w)
	var q_ret := _Hands.aim_wrist_normal(skel_arg, retain_side, retain_el_tf, desired_ret_dir, 1.0, cup_single * (1.0 - wr_two_w) + 0.12 * wr_two_w, eff_max_tw)
	if apply_to_skeleton:
		var two_hand_dir_oth := sh_in_left if other_side == "left" else -sh_in_left
		if wr_two_w > 0.02:
			_Hands.aim_wrist_normal(_skeleton, other_side, other_el_tf, two_hand_dir_oth, wr_two_w * 0.85, 0.12)
		else:
			_Hands.aim_wrist_normal(_skeleton, other_side, other_el_tf, Vector3.ZERO, 0.0)

	var single_hand := _Hands.compute_ball_on_palm_raw(retain_side, retain_el_tf, q_ret, KeeperArmIk.BALL_RADIUS, 0.018) + k_off
	var pos := two_hand.lerp(single_hand, 1.0 - two_w)
	pos.z = maxf(KeeperArmIk.BALL_RADIUS, pos.z)
	return {"pos": pos, "wrist_q": q_ret, "retain_side": retain_side}


func _compute_distribution_ball_pos(stats_dict: Dictionary, clip: GpfAnimClip) -> Vector3:
	var tf := float(clip.touch_frame) if clip != null else 0.0
	return _compute_distribution_wrist_and_ball(stats_dict, clip, tf, false)["pos"]


func _build_drop_kick_drop_arc(p_drop: Vector3, p_strike: Vector3, duration_s: float) -> Dictionary:
	var step_dt := 0.01
	var steps := maxi(2, int(roundf(duration_s / step_dt)))
	var pts := PackedVector3Array()
	var r_ball := KeeperArmIk.BALL_RADIUS
	var z0 := maxf(r_ball + 0.05, p_drop.z)
	var z_end := maxf(r_ball, p_strike.z)
	var vz0 := -0.30
	# Exact time to hit turf from z0 under gravity: 0.5*g*t^2 - vz0*t - (z0 - r_ball) = 0
	var disc := vz0 * vz0 + 2.0 * GRAVITY * (z0 - r_ball)
	var t_bounce := (vz0 + sqrt(maxf(0.0, disc))) / GRAVITY
	var has_bounce := t_bounce > 0.05 and t_bounce < duration_s - 0.04
	var v_up := 0.0
	if has_bounce:
		var t2 := duration_s - t_bounce
		v_up = (z_end - r_ball + 0.5 * GRAVITY * t2 * t2) / t2
	else:
		# Fallback: direct ballistic arc from hand to foot without bounce.
		vz0 = (z_end - z0 + 0.5 * GRAVITY * duration_s * duration_s) / duration_s
		t_bounce = -1.0

	for i in range(steps + 1):
		var t := minf(float(i) * step_dt, duration_s)
		var u := t / maxf(1e-4, duration_s)
		var xy := Vector2(p_drop.x, p_drop.y).lerp(Vector2(p_strike.x, p_strike.y), u)
		var z := r_ball
		if not has_bounce or t <= t_bounce:
			z = z0 + vz0 * t - 0.5 * GRAVITY * t * t
		else:
			var tau := t - t_bounce
			z = r_ball + v_up * tau - 0.5 * GRAVITY * tau * tau
		pts.append(Vector3(xy.x, xy.y, maxf(r_ball, z)))
	return {"points": pts, "step_dt": step_dt, "bounce_t": t_bounce}


static func _sample_drop_arc(result: Dictionary, dt: float) -> Vector3:
	var pts: PackedVector3Array = result.get("drop_points", PackedVector3Array())
	if pts.is_empty():
		return Vector3.ZERO
	var step_dt := float(result.get("drop_dt", 0.01))
	var f_idx := clampf(dt / maxf(1e-4, step_dt), 0.0, float(pts.size() - 1))
	var i0 := int(floor(f_idx))
	var i1 := mini(pts.size() - 1, i0 + 1)
	return pts[i0].lerp(pts[i1], f_idx - float(i0))


func _update_wrists_and_ball(target: Vector3) -> void:
	if _clip == null:
		return
	if _clip.is_drop_kick() and _clip.touch_frame > _clip.drop_frame():
		var df := float(_clip.drop_frame())
		var tf := float(_clip.touch_frame)
		if _frame_f <= df:
			var db := _compute_distribution_wrist_and_ball(_last_stats, _clip, _frame_f, true)
			if _ball_node != null:
				_ball_node.position = db["pos"]
		else:
			# Relax hand-release wrist smoothly over 20 frames while ball drops, bounces & gets kicked.
			var u_rel := clampf((_frame_f - df) / 20.0, 0.0, 1.0)
			var smooth_u := u_rel * u_rel * (3.0 - 2.0 * u_rel)
			if smooth_u < 0.995:
				var retain_side := "left" if _clip.incoming_retain_bone().begins_with("left") else "right"
				var other_side := "right" if retain_side == "left" else "left"
				var q_rel: Quaternion = _deflect_result.get("release_wrist_q", Quaternion.IDENTITY)
				var wr_ret := _Hands._get_wrist_pivot(_skeleton, retain_side)
				if wr_ret != null:
					wr_ret.basis = Basis(q_rel.slerp(Quaternion.IDENTITY, smooth_u).normalized())
				_Hands.aim_wrist_normal(_skeleton, other_side, Transform3D.IDENTITY, Vector3.ZERO, 0.0)
			else:
				_Hands.reset_wrists(_skeleton)
			if _ball_node != null:
				if _frame_f <= tf:
					var dt_drop := (_frame_f - df) * 0.01
					_ball_node.position = _sample_drop_arc(_deflect_result, dt_drop)
					_ball_node.rotate_x(-0.08 * _speed)
				else:
					var dt_kick := (_frame_f - tf) * 0.01
					_ball_node.position = _Deflection.sample_flight(_deflect_result, dt_kick)
					_ball_node.rotate_x(-0.30 * _speed)
		return
	if _clip.is_distribution() and _clip.touch_frame > 0:
		var tf := float(_clip.touch_frame)
		if _frame_f <= tf:
			var db := _compute_distribution_wrist_and_ball(_last_stats, _clip, _frame_f, true)
			if _ball_node != null:
				_ball_node.position = db["pos"]
		else:
			# Smoothly relax the release wrist quaternion back to neutral over 24 frames (zero follow-through flips!).
			var u_rel := clampf((_frame_f - tf) / 24.0, 0.0, 1.0)
			var smooth_u := u_rel * u_rel * (3.0 - 2.0 * u_rel)
			if smooth_u < 0.995:
				var retain_side := "left" if _clip.incoming_retain_bone().begins_with("left") else "right"
				var other_side := "right" if retain_side == "left" else "left"
				var q_rel: Quaternion = _deflect_result.get("release_wrist_q", Quaternion.IDENTITY)
				var wr_ret := _Hands._get_wrist_pivot(_skeleton, retain_side)
				if wr_ret != null:
					wr_ret.basis = Basis(q_rel.slerp(Quaternion.IDENTITY, smooth_u).normalized())
				_Hands.aim_wrist_normal(_skeleton, other_side, Transform3D.IDENTITY, Vector3.ZERO, 0.0)
			else:
				_Hands.reset_wrists(_skeleton)
			if _ball_node != null:
				var dt_rel := (_frame_f - tf) * 0.01
				_ball_node.position = _Deflection.sample_flight(_deflect_result, dt_rel)
				_ball_node.rotate_x(-0.22 * _speed)
		return

	# Non-distribution clips (saves, catches, movement): update ball first, then smoothly orient active wrists
	# using STABLE directions (incoming shot normal for parries, shoulder axis for catches — never unstable palm->ball!).
	_update_ball_visual(target)
	if _skeleton == null or not _wear_gloves:
		return
	var w_ik := float(_last_stats.get("ik_weight", 0.0))
	var is_holding := _clip.is_holdball() and _clip.touch_frame >= 0 and _frame_f >= float(_clip.touch_frame)
	if not is_holding and w_ik <= 0.02:
		_Hands.reset_wrists(_skeleton)
		return

	var active_arms: Array = _last_stats.get("arms_list", [])
	var l_sh: Vector3 = _last_stats.get("left_shoulder_raw", Vector3(0.16, 0.0, 1.4))
	var r_sh: Vector3 = _last_stats.get("right_shoulder_raw", Vector3(-0.16, 0.0, 1.4))
	var sh_in_left := (r_sh - l_sh).normalized() if (r_sh - l_sh).length_squared() > 1e-4 else Vector3(-1.0, 0.0, 0.0)
	var shot_face := (-_shot_v_at_touch.normalized()) if _shot_v_at_touch.length_squared() > 0.1 else Vector3(0.0, -1.0, 0.0)

	for side_raw in ["left", "right"]:
		var side := String(side_raw)
		var el_tf: Transform3D = _last_stats.get(side + "_elbow_tf", Transform3D.IDENTITY)
		if is_holding:
			var inward := sh_in_left if side == "left" else -sh_in_left
			_Hands.aim_wrist_normal(_skeleton, side, el_tf, inward, 0.85, 0.12)
		elif active_arms.has(side):
			if _clip.is_holdball():
				var inward_c := sh_in_left if side == "left" else -sh_in_left
				_Hands.aim_wrist_normal(_skeleton, side, el_tf, inward_c, w_ik * 0.85, 0.10)
			else:
				# Firm steady parry palm facing the incoming shot — zero waving/flicking!
				_Hands.aim_wrist_normal(_skeleton, side, el_tf, shot_face, w_ik * 0.75, -0.18)
		else:
			_Hands.aim_wrist_normal(_skeleton, side, el_tf, Vector3.ZERO, 0.0)


func _update_ball_visual(target: Vector3) -> void:
	if _ball_node == null or _clip == null:
		return
	if _clip.touch_frame <= 0 or _ball_mode == BallMode.STATIC_TARGET:
		_ball_node.position = target
		return

	var tf := float(_clip.touch_frame)
	var t_now := _frame_f * 0.01
	var t_touch := tf * 0.01

	if _frame_f <= _shot_launch_frame:
		_ball_node.position = _shot_start
		return

	if _frame_f <= tf:
		var t_flight := (_frame_f - _shot_launch_frame) * 0.01
		var p := _shot_start + _shot_v0 * t_flight + Vector3(0.0, 0.0, -0.5 * GRAVITY * t_flight * t_flight)
		p.z = maxf(KeeperArmIk.BALL_RADIUS, p.z)
		_ball_node.position = p
		_ball_node.rotate_x(0.14 * _speed)
		return

	# Post-touch flight or catch (driven by hybrid KeeperDeflection solver).
	var dt := t_now - t_touch
	if bool(_deflect_result.get("ball_held", false)):
		# Ball is caught cleanly between both palms (in stage space).
		var k_off := _keeper_offset()
		var l_p: Vector3 = (_last_stats.get("left_palm_ik", target - k_off) as Vector3) + k_off
		var r_p: Vector3 = (_last_stats.get("right_palm_ik", target - k_off) as Vector3) + k_off
		var hold_pos := (l_p + r_p) * 0.5
		hold_pos.z = maxf(KeeperArmIk.BALL_RADIUS, hold_pos.z)
		_ball_node.position = hold_pos
	else:
		var p_post := _Deflection.sample_flight(_deflect_result, dt)
		_ball_node.position = p_post
		_ball_node.rotate_x(0.11 * _speed)


func _update_markers_and_ghost(target: Vector3) -> void:
	var has_touch := _clip != null and _clip.touch_frame >= 0
	var is_dist := _clip != null and _clip.is_distribution()
	var is_dk := _clip != null and _clip.is_drop_kick()
	_nominal_marker.visible = _show_markers and has_touch and not is_dist
	_target_marker.visible = _show_markers and has_touch and not is_dist
	_origin_marker.visible = _show_markers and has_touch and not is_dist and _ball_mode != BallMode.STATIC_TARGET
	_target_drop_line.visible = _show_markers and has_touch and not is_dist
	_trajectory_mesh.visible = _show_markers and has_touch and (not is_dist or is_dk) and _ball_mode != BallMode.STATIC_TARGET
	_deflect_trajectory_mesh.visible = _show_markers and has_touch and _ball_mode != BallMode.STATIC_TARGET and not bool(_deflect_result.get("ball_held", false))

	if has_touch:
		_nominal_marker.position = _clip.touch_pos + _keeper_offset()
		_target_marker.position = target
		_target_marker.rotation_degrees = Vector3(90.0, 0.0, 0.0)
		_origin_marker.position = Vector3(_shot_start.x, _shot_start.y, 0.02)
		_origin_marker.rotation_degrees = Vector3(90.0, 0.0, 0.0)
		_place_cylinder_between(_target_drop_line, Vector3(target.x, target.y, 0.0), target)

	# Gap connector line (shown around touch frame on saves).
	var near_touch := has_touch and not is_dist and absf(_frame_f - float(_clip.touch_frame)) <= 8.0
	_gap_line.visible = _show_markers and near_touch
	if _gap_line.visible:
		var k_off := _keeper_offset()
		var arms: Array = _last_stats.get("arms_list", ["right"])
		var best_palm: Vector3 = (_last_stats.get("right_palm_ik", Vector3.ZERO) as Vector3) + k_off
		var best_d := 999.0
		for side in arms:
			var p: Vector3 = (_last_stats.get(String(side) + "_palm_ik", Vector3.ZERO) as Vector3) + k_off
			var d := (p - target).length()
			if d < best_d:
				best_d = d
				best_palm = p
		var dir_to_palm := (best_palm - target)
		var ball_surf := target + (dir_to_palm.normalized() * KeeperArmIk.BALL_RADIUS if dir_to_palm.length() > 1e-4 else Vector3.ZERO)
		var gap := maxf(0.0, best_d - KeeperArmIk.BALL_RADIUS)
		var mat := _gap_line.material_override as StandardMaterial3D
		if mat != null:
			mat.albedo_color = Color(0.2, 0.95, 0.35) if gap < 0.03 else (Color(1.0, 0.8, 0.15) if gap < CONTACT_THRESHOLD_M else Color(1.0, 0.2, 0.2))
		_place_cylinder_between(_gap_line, ball_surf, best_palm)

	# Ghost raw arms (unmodified animation overlay).
	_ghost_root.visible = _show_ghost and _ik.enabled and float(_last_stats.get("ik_weight", 0.0)) > 0.02
	if _ghost_root.visible:
		var l_sh: Vector3 = _last_stats["left_shoulder_raw"]
		var l_el: Vector3 = _last_stats["left_elbow_raw"]
		var l_pl: Vector3 = _last_stats["left_palm_raw"]
		var r_sh: Vector3 = _last_stats["right_shoulder_raw"]
		var r_el: Vector3 = _last_stats["right_elbow_raw"]
		var r_pl: Vector3 = _last_stats["right_palm_raw"]
		_place_cylinder_between(_ghost_segments["l_upper"], l_sh, l_el)
		_place_cylinder_between(_ghost_segments["l_fore"], l_el, l_pl)
		_place_cylinder_between(_ghost_segments["r_upper"], r_sh, r_el)
		_place_cylinder_between(_ghost_segments["r_fore"], r_el, r_pl)
		(_ghost_segments["l_palm"] as MeshInstance3D).position = l_pl
		(_ghost_segments["r_palm"] as MeshInstance3D).position = r_pl


func _place_cylinder_between(cyl_node: MeshInstance3D, a: Vector3, b: Vector3) -> void:
	var diff := b - a
	var length := diff.length()
	if length < 0.004:
		cyl_node.visible = false
		return
	cyl_node.position = (a + b) * 0.5
	var y_axis := diff / length
	var up_ref := Vector3(0.0, 0.0, 1.0) if absf(y_axis.z) < 0.95 else Vector3(1.0, 0.0, 0.0)
	var x_axis := up_ref.cross(y_axis).normalized()
	var z_axis := x_axis.cross(y_axis).normalized()
	cyl_node.basis = Basis(x_axis, y_axis, z_axis).scaled(Vector3(1.0, length, 1.0))


func _rebuild_trajectory_preview() -> void:
	var im := _trajectory_mesh.mesh as ImmediateMesh
	if im == null:
		return
	im.clear_surfaces()
	if _clip == null or _clip.touch_frame <= 0:
		return
	if _clip.is_drop_kick():
		var dpts: PackedVector3Array = _deflect_result.get("drop_points", PackedVector3Array())
		if dpts.size() >= 2:
			im.surface_begin(Mesh.PRIMITIVE_LINE_STRIP)
			for pt in dpts:
				im.surface_add_vertex(pt)
			im.surface_end()
	else:
		var flight_t := maxf(0.01, (float(_clip.touch_frame) - _shot_launch_frame) * 0.01)
		im.surface_begin(Mesh.PRIMITIVE_LINE_STRIP)
		var steps := 24
		for i in range(steps + 1):
			var t := flight_t * (float(i) / float(steps))
			var p := _shot_start + _shot_v0 * t + Vector3(0.0, 0.0, -0.5 * GRAVITY * t * t)
			p.z = maxf(KeeperArmIk.BALL_RADIUS, p.z)
			im.surface_add_vertex(p)
		im.surface_end()

	# Outgoing deflection curve (color-coded by hybrid deflection outcome).
	var dim := _deflect_trajectory_mesh.mesh as ImmediateMesh
	if dim == null:
		return
	dim.clear_surfaces()
	var pts: PackedVector3Array = _deflect_result.get("flight_points", PackedVector3Array())
	if pts.size() < 2:
		return
	var d_mat := _deflect_trajectory_mesh.material_override as StandardMaterial3D
	if d_mat != null:
		var out_code := int(_deflect_result.get("outcome", _Deflection.Outcome.MISS))
		match out_code:
			_Deflection.Outcome.PARRY_WIDE, _Deflection.Outcome.CATCH:
				d_mat.albedo_color = Color(0.28, 0.96, 0.48, 0.88)
			_Deflection.Outcome.TIP_OVER, _Deflection.Outcome.TIP_WIDE:
				d_mat.albedo_color = Color(0.22, 0.88, 1.0, 0.90)
			_Deflection.Outcome.REBOUND:
				d_mat.albedo_color = Color(1.0, 0.78, 0.20, 0.90)
			_Deflection.Outcome.POWERED_THROUGH:
				d_mat.albedo_color = Color(1.0, 0.36, 0.16, 0.95)
			_:
				d_mat.albedo_color = Color(1.0, 0.22, 0.22, 0.75)
	dim.surface_begin(Mesh.PRIMITIVE_LINE_STRIP)
	var is_high_dist := _clip.is_distribution() and String(_clip.meta.get("type", "shortpass")) != "shortpass"
	var max_pts := pts.size() if is_high_dist else mini(pts.size(), 95)
	var step_i := 3 if is_high_dist else 2
	for i in range(0, max_pts, step_i):
		dim.surface_add_vertex(pts[i])
	dim.surface_add_vertex(pts[max_pts - 1])
	dim.surface_end()


# ---------------------------------------------------------------------------
# Camera presets & orbit
# ---------------------------------------------------------------------------

func _apply_camera_preset(preset: int) -> void:
	match preset:
		1: # Striker view (front-3/4)
			_cam_pivot = Vector3(0.0, 1.2, 0.0)
			_cam_yaw = 0.25
			_cam_pitch = 0.18
			_cam_dist = 5.6
		2: # Behind goal (see gloves + net depth)
			_cam_pivot = Vector3(0.0, 1.25, 0.2)
			_cam_yaw = PI - 0.30
			_cam_pitch = 0.22
			_cam_dist = 5.2
		3: # Close-up on touch point & gloves
			var t_world := RAW_TO_WORLD * _target_ball_pos()
			_cam_pivot = t_world
			_cam_yaw = 0.45
			_cam_pitch = 0.12
			_cam_dist = 2.35
		4: # Side profile (check depth / elbow bend)
			_cam_pivot = Vector3(0.0, 1.15, 0.0)
			_cam_yaw = PI * 0.5
			_cam_pitch = 0.12
			_cam_dist = 5.0
		5: # Top-down tactical angle
			_cam_pivot = Vector3(0.0, 0.5, 0.0)
			_cam_yaw = 0.0
			_cam_pitch = 1.28
			_cam_dist = 6.8
	_update_camera()


func _update_camera() -> void:
	if _camera == null:
		return
	var horiz := cos(_cam_pitch) * _cam_dist
	var pos := _cam_pivot + Vector3(
		sin(_cam_yaw) * horiz,
		sin(_cam_pitch) * _cam_dist,
		-cos(_cam_yaw) * horiz
	)
	_camera.global_position = pos
	_camera.look_at(_cam_pivot, Vector3.UP)


# ---------------------------------------------------------------------------
# Playback & Offset helpers
# ---------------------------------------------------------------------------

func _toggle_play() -> void:
	_playing = not _playing
	_sync_play_button()


func _step_frame(delta_frames: int) -> void:
	if _clip == null:
		return
	_playing = false
	_sync_play_button()
	_frame_f = clampf(roundf(_frame_f) + float(delta_frames), 0.0, float(_clip.frame_count))
	_update_frame_ui()
	_evaluate_and_render()


func _jump_to_touch() -> void:
	if _clip == null or _clip.touch_frame < 0:
		return
	_playing = false
	_sync_play_button()
	_frame_f = float(_clip.touch_frame)
	_update_frame_ui()
	_evaluate_and_render()


func _set_speed(val: float) -> void:
	_speed = val
	for spd in _speed_buttons.keys():
		var btn: Button = _speed_buttons[spd]
		btn.button_pressed = is_equal_approx(float(spd), _speed)


func _randomize_offset() -> void:
	var rng := RandomNumberGenerator.new()
	rng.randomize()
	var env := KeeperArmIk.compute_clip_envelope(_clip)
	set_target_offset(Vector3(
		snappedf(rng.randf_range(float(env["dx_min"]), float(env["dx_max"])), 0.02),
		snappedf(rng.randf_range(float(env["dy_min"]), float(env["dy_max"])), 0.02),
		snappedf(rng.randf_range(float(env["dz_min"]), float(env["dz_max"])), 0.02)
	))
	_frame_f = 0.0
	_playing = true
	_sync_play_button()


func _sync_play_button() -> void:
	if _play_btn != null:
		_play_btn.text = "Pause [Space]" if _playing else "Play [Space]"


func _sync_offset_sliders() -> void:
	if _off_x_slider == null:
		return
	_updating_ui = true
	_off_x_slider.value = _target_offset.x
	_off_y_slider.value = _target_offset.y
	_off_z_slider.value = _target_offset.z
	_off_x_val.text = "%+.2f m" % _target_offset.x
	_off_y_val.text = "%+.2f m" % _target_offset.y
	_off_z_val.text = "%+.2f m" % _target_offset.z
	_updating_ui = false


func _sync_target_mode_ui() -> void:
	if _target_mode_opt == null:
		return
	_updating_ui = true
	_target_mode_opt.select(1 if _use_abs_target else 0)
	_offset_box.visible = not _use_abs_target
	_abs_box.visible = _use_abs_target
	if _abs_x_slider != null:
		_abs_x_slider.value = _abs_target.x
		_abs_y_slider.value = _abs_target.y
		_abs_z_slider.value = _abs_target.z
		_abs_x_val.text = "%+.2f m" % _abs_target.x
		_abs_y_val.text = "%+.2f m" % _abs_target.y
		_abs_z_val.text = "%.2f m" % _abs_target.z
	_updating_ui = false


func _sync_origin_ui() -> void:
	if _origin_custom_chk == null:
		return
	_updating_ui = true
	_origin_custom_chk.button_pressed = _use_custom_origin
	_orig_x_slider.value = _origin_x
	_orig_dist_slider.value = _origin_dist
	_orig_z_slider.value = _origin_z
	_orig_x_val.text = "%+.1f m" % _origin_x
	_orig_dist_val.text = "%.1f m" % _origin_dist
	_orig_z_val.text = "%.2f m" % _origin_z
	_updating_ui = false


func _update_frame_ui() -> void:
	if _clip == null or _frame_slider == null:
		return
	_updating_ui = true
	_frame_slider.value = clampf(_frame_f, 0.0, float(_clip.frame_count))
	var touch_txt := str(_clip.touch_frame) if _clip.touch_frame >= 0 else "-"
	_frame_label.text = "Frame %d / %d   (Touch: %s)" % [int(roundf(clampf(_frame_f, 0.0, float(_clip.frame_count)))), _clip.frame_count, touch_txt]
	_updating_ui = false


func _update_hud() -> void:
	if _clip == null or _hud_title == null:
		return
	_hud_title.text = _clip.display_name
	var flags: Array[String] = []
	flags.append("type=%s" % String(_clip.meta.get("type", "?")))
	if _clip.is_holdball():
		flags.append("CATCH (%s)" % _clip.retain_bone())
	if not _clip.outgoing_special_state().is_empty():
		flags.append("end=%s" % _clip.outgoing_special_state())
	flags.append("arms=%s" % String(_last_stats.get("active_arms", "-")))
	_hud_meta.text = " | ".join(flags)

	var gap_raw_cm: float = float(_touch_stats_cache.get("gap_raw", _last_stats.get("gap_raw", 0.0))) * 100.0
	var gap_ik_cm: float = float(_touch_stats_cache.get("gap_ik", _last_stats.get("gap_ik", 0.0))) * 100.0

	_hud_gap_raw.text = "Touch gap (RAW clip):  %.1f cm" % gap_raw_cm
	_hud_gap_raw.modulate = Color(0.55, 0.95, 0.55) if gap_raw_cm < 3.0 else Color(1.0, 0.45, 0.40)

	if _ik.enabled:
		_hud_gap_ik.text = "Touch gap (WITH IK):   %.1f cm" % gap_ik_cm
		_hud_gap_ik.modulate = Color(0.35, 1.0, 0.50) if gap_ik_cm < 3.0 else (Color(1.0, 0.85, 0.25) if gap_ik_cm < CONTACT_THRESHOLD_M * 100.0 else Color(1.0, 0.35, 0.35))
	else:
		_hud_gap_ik.text = "Arm IK: OFF (comparing raw clip)"
		_hud_gap_ik.modulate = Color(0.85, 0.72, 0.35)

	_hud_deltas.text = "IK w=%.2f | Sh %.1f° | El %.1f° | Torso %.1f° | Boost %.0f cm" % [
		float(_last_stats.get("ik_weight", 0.0)),
		float(_last_stats.get("shoulder_delta_deg", 0.0)),
		float(_last_stats.get("elbow_delta_deg", 0.0)),
		float(_last_stats.get("torso_delta_deg", 0.0)),
		float(_last_stats.get("body_boost_m", 0.0)) * 100.0,
	]

	var active_gap_m := (gap_ik_cm if _ik.enabled else gap_raw_cm) / 100.0
	if _clip.is_distribution():
		_hud_gap_raw.text = "Distribution: Hold -> Release @ f=%d" % _clip.touch_frame
		_hud_gap_raw.modulate = Color(0.60, 0.90, 1.0)
		_hud_gap_ik.text = "Hand: %s  (dX aims L/R)" % _clip.incoming_retain_bone()
		_hud_gap_ik.modulate = Color(0.65, 0.95, 0.72)
		_hud_deflect.text = "Ball Speed: %.1f m/s (adjust via Shot Speed)" % float(_deflect_result.get("pass_speed", 0.0))
		_hud_outcome.text = String(_deflect_result.get("outcome_name", "DISTRIBUTION"))
		_hud_outcome.modulate = Color(0.28, 0.96, 0.68)
	elif _clip.touch_frame < 0:
		_hud_deflect.text = "Deflection: -"
		_hud_outcome.text = "NO BALL TOUCH IN CLIP"
		_hud_outcome.modulate = Color(0.75, 0.75, 0.8)
	else:
		var out_code := int(_deflect_result.get("outcome", _Deflection.Outcome.MISS))
		var out_name := String(_deflect_result.get("outcome_name", "MISS"))
		var firm_pct := int(roundf(float(_deflect_result.get("glove_firmness", 0.0)) * 100.0))
		var dv_b := float(_deflect_result.get("impulse_budget", 0.0))
		var dv_u := float(_deflect_result.get("impulse_used", 0.0))
		var bend := float(_deflect_result.get("deflect_angle_deg", 0.0))
		_hud_deflect.text = "Glove: %d%% firm | Δv %.1f/%.1f m/s | Bend %.0f°" % [firm_pct, dv_u, dv_b, bend]

		if bool(_touch_stats_cache.get("outside_envelope", false)):
			var env_hint := String(_touch_stats_cache.get("envelope_hint", "Outside clip zone"))
			_hud_outcome.text = env_hint
			_hud_outcome.modulate = Color(1.0, 0.65, 0.22)
		elif _ball_mode == BallMode.GPF_FORCE_TOUCH and active_gap_m > CONTACT_THRESHOLD_M:
			_hud_outcome.text = "AIR BOUNCE (GPF cheat %.0fcm) -> %s" % [active_gap_m * 100.0, out_name]
			_hud_outcome.modulate = Color(1.0, 0.55, 0.20)
		else:
			_hud_outcome.text = out_name
			match out_code:
				_Deflection.Outcome.CATCH, _Deflection.Outcome.PARRY_WIDE:
					_hud_outcome.modulate = Color(0.30, 0.98, 0.52)
				_Deflection.Outcome.TIP_OVER, _Deflection.Outcome.TIP_WIDE:
					_hud_outcome.modulate = Color(0.28, 0.90, 1.0)
				_Deflection.Outcome.REBOUND:
					_hud_outcome.modulate = Color(1.0, 0.80, 0.22)
				_Deflection.Outcome.POWERED_THROUGH:
					_hud_outcome.modulate = Color(1.0, 0.42, 0.18)
				_:
					_hud_outcome.modulate = Color(1.0, 0.32, 0.32)


	_update_claim_zone_visual(_target_ball_pos())


func _update_claim_zone_visual(target: Vector3) -> void:
	var zone_depth := lerpf(5.8, 10.5, clampf(_gk_skill, 0.15, 1.0))
	var zone_half_w := 8.5
	var target_depth := GOAL_LINE_Y - target.y
	var target_lat := absf(target.x)
	var in_zone := (target_depth >= 0.4 and target_depth <= zone_depth and target_lat <= zone_half_w)
	var high_cross := (target.z >= 1.60 and target.z <= 2.75)
	var t_flight := maxf(0.0, (float(_clip.touch_frame) - _shot_launch_frame) * 0.01) if _clip != null else 0.0
	var run_dist := maxf(0.0, (Vector2(target.x, target.y) - Vector2(0.0, -_keeper_advance_y)).length())
	var gk_max_v := lerpf(4.6, 6.2, clampf(_gk_skill, 0.15, 1.0))
	var t_gk := run_dist / gk_max_v
	var can_claim := in_zone and high_cross and (t_flight >= 0.35) and (t_gk <= t_flight + 0.12)

	if _claim_zone_mesh != null:
		_claim_zone_mesh.visible = _show_claim_zone
		var bm := _claim_zone_mesh.mesh as BoxMesh
		if bm != null:
			bm.size = Vector3(zone_half_w * 2.0, zone_depth, 0.012)
		_claim_zone_mesh.position = Vector3(0.0, GOAL_LINE_Y - zone_depth * 0.5, 0.008)
		if _claim_zone_mat != null:
			_claim_zone_mat.albedo_color = Color(0.18, 0.92, 0.60, 0.26) if can_claim else Color(1.0, 0.52, 0.18, 0.22)

	if _hud_claim != null:
		_hud_claim.visible = _show_claim_zone
		if _show_claim_zone:
			var reason := "RUN OUT & CLAIM" if can_claim else (
				"STAY ON LINE (outside %.1fm zone)" % zone_depth if not in_zone else (
					"STAY ON LINE (height %.2fm)" % target.z if not high_cross else "STAY ON LINE (too fast)"
				)
			)
			_hud_claim.text = "Claim Zone %.1fm (GK %d%%) | tgt d=%.1fm z=%.2fm -> %s" % [
				zone_depth, int(roundf(_gk_skill * 100.0)), target_depth, target.z, reason
			]
			_hud_claim.modulate = Color(0.32, 0.98, 0.65) if can_claim else Color(1.0, 0.62, 0.25)


# ---------------------------------------------------------------------------
# UI construction
# ---------------------------------------------------------------------------

func _build_ui() -> void:
	var canvas := CanvasLayer.new()
	canvas.name = "LabUI"
	add_child(canvas)

	# Left control panel
	_ui_panel = PanelContainer.new()
	_ui_panel.position = Vector2(14, 14)
	_ui_panel.custom_minimum_size = Vector2(348, 0)
	_ui_panel.size = Vector2(348, 690)
	var panel_style := StyleBoxFlat.new()
	panel_style.bg_color = Color(0.07, 0.09, 0.13, 0.88)
	panel_style.border_color = Color(0.24, 0.32, 0.44, 0.9)
	panel_style.set_border_width_all(1)
	panel_style.set_corner_radius_all(8)
	panel_style.set_content_margin_all(10)
	_ui_panel.add_theme_stylebox_override("panel", panel_style)
	canvas.add_child(_ui_panel)

	var scroll := ScrollContainer.new()
	scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	_ui_panel.add_child(scroll)

	var vbox := VBoxContainer.new()
	vbox.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	vbox.add_theme_constant_override("separation", 6)
	scroll.add_child(vbox)

	var header := Label.new()
	header.text = "KEEPER PLASTICITY LAB"
	header.add_theme_font_size_override("font_size", 16)
	header.modulate = Color(0.55, 0.85, 1.0)
	vbox.add_child(header)

	# --- Animation browser ---
	_add_section_label(vbox, "Animation (.anim)")
	var cat_row := HBoxContainer.new()
	vbox.add_child(cat_row)
	_category_opt = OptionButton.new()
	_category_opt.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_category_opt.item_selected.connect(func(_idx: int) -> void:
		if not _updating_ui:
			_populate_anim_list()
	)
	cat_row.add_child(_category_opt)

	var reload_btn := Button.new()
	reload_btn.text = "Reload"
	reload_btn.pressed.connect(func() -> void:
		var cur_cat := _category_opt.get_item_text(_category_opt.selected) if _category_opt.item_count > 0 else "deflect"
		_reload_catalog(cur_cat)
	)
	cat_row.add_child(reload_btn)

	_anim_opt = OptionButton.new()
	_anim_opt.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_anim_opt.clip_text = true
	_anim_opt.item_selected.connect(func(idx: int) -> void:
		if not _updating_ui and idx >= 0 and idx < _filtered_entries.size():
			var e := _filtered_entries[idx]
			load_clip_by_path(String(e["path"]), String(e["name"]))
	)
	vbox.add_child(_anim_opt)

	_mirror_chk = CheckBox.new()
	_mirror_chk.text = "Mirror Left / Right [M]"
	_mirror_chk.toggled.connect(func(on: bool) -> void:
		_mirror = on
		_apply_mirror_state()
	)
	vbox.add_child(_mirror_chk)

	# --- Playback ---
	_add_section_label(vbox, "Playback (100 Hz)")
	var play_row := HBoxContainer.new()
	vbox.add_child(play_row)
	_play_btn = Button.new()
	_play_btn.text = "Pause [Space]"
	_play_btn.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_play_btn.pressed.connect(_toggle_play)
	play_row.add_child(_play_btn)

	var prev_btn := Button.new()
	prev_btn.text = "-1"
	prev_btn.pressed.connect(func() -> void: _step_frame(-1))
	play_row.add_child(prev_btn)

	var next_btn := Button.new()
	next_btn.text = "+1"
	next_btn.pressed.connect(func() -> void: _step_frame(1))
	play_row.add_child(next_btn)

	var touch_btn := Button.new()
	touch_btn.text = "Touch [T]"
	touch_btn.pressed.connect(_jump_to_touch)
	play_row.add_child(touch_btn)

	var spd_row := HBoxContainer.new()
	vbox.add_child(spd_row)
	for spd in [0.25, 0.5, 1.0, 1.35]:
		var sb := Button.new()
		sb.text = str(spd) + "x"
		sb.toggle_mode = true
		sb.button_pressed = is_equal_approx(spd, _speed)
		sb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		sb.pressed.connect(func() -> void: _set_speed(spd))
		spd_row.add_child(sb)
		_speed_buttons[spd] = sb

	_loop_chk = CheckBox.new()
	_loop_chk.text = "Loop"
	_loop_chk.button_pressed = _loop
	_loop_chk.toggled.connect(func(on: bool) -> void: _loop = on)
	spd_row.add_child(_loop_chk)

	_frame_label = Label.new()
	_frame_label.text = "Frame 0 / 0"
	vbox.add_child(_frame_label)

	_frame_slider = HSlider.new()
	_frame_slider.min_value = 0.0
	_frame_slider.max_value = 60.0
	_frame_slider.step = 0.5
	_frame_slider.value_changed.connect(func(v: float) -> void:
		if not _updating_ui:
			_playing = false
			_sync_play_button()
			_frame_f = v
			_update_frame_ui()
			_evaluate_and_render()
	)
	vbox.add_child(_frame_slider)

	# --- Shot Target ("Where ball goes") ---
	_add_section_label(vbox, "Shot Target (Where)")
	_target_mode_opt = OptionButton.new()
	_target_mode_opt.add_item("Target: Offset from Clip Nominal")
	_target_mode_opt.add_item("Target: Absolute Goal Coordinates")
	_target_mode_opt.item_selected.connect(func(idx: int) -> void:
		if _updating_ui:
			return
		var want_abs := (idx == 1)
		if want_abs and not _use_abs_target:
			# Seed absolute coordinates from current target so switching is seamless.
			_abs_target = _target_ball_pos()
		_use_abs_target = want_abs
		_sync_target_mode_ui()
		_recompute_shot_and_touch_cache()
		_evaluate_and_render()
	)
	vbox.add_child(_target_mode_opt)

	_offset_box = VBoxContainer.new()
	_offset_box.add_theme_constant_override("separation", 4)
	vbox.add_child(_offset_box)

	_envelope_label = Label.new()
	_envelope_label.add_theme_font_size_override("font_size", 11)
	_envelope_label.modulate = Color(0.68, 0.86, 0.96)
	_envelope_label.text = "Zone: -"
	_offset_box.add_child(_envelope_label)

	var ox := _add_slider_row(_offset_box, "dX (L/R)", -0.60, 0.60, 0.02, _target_offset.x, "%+.2f m", func(v: float) -> void:
		_target_offset.x = v
		_recompute_shot_and_touch_cache()
		_evaluate_and_render()
	)
	_off_x_slider = ox["slider"]
	_off_x_val = ox["label"]

	var oy := _add_slider_row(_offset_box, "dY (Depth)", -0.45, 0.45, 0.02, _target_offset.y, "%+.2f m", func(v: float) -> void:
		_target_offset.y = v
		_recompute_shot_and_touch_cache()
		_evaluate_and_render()
	)
	_off_y_slider = oy["slider"]
	_off_y_val = oy["label"]

	var oz := _add_slider_row(_offset_box, "dZ (Height)", -0.60, 0.60, 0.02, _target_offset.z, "%+.2f m", func(v: float) -> void:
		_target_offset.z = v
		_recompute_shot_and_touch_cache()
		_evaluate_and_render()
	)
	_off_z_slider = oz["slider"]
	_off_z_val = oz["label"]

	var preset_row := HBoxContainer.new()
	_offset_box.add_child(preset_row)
	for pair in [
		["0", Vector3.ZERO],
		["+Z 30", Vector3(0.0, 0.0, 0.30)],
		["-Z 30", Vector3(0.0, 0.0, -0.30)],
		["+X 30", Vector3(0.30, 0.0, 0.0)],
	]:
		var pb := Button.new()
		pb.text = String(pair[0])
		pb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		var vec: Vector3 = pair[1]
		pb.pressed.connect(func() -> void: set_target_offset(vec))
		preset_row.add_child(pb)

	var rand_btn := Button.new()
	rand_btn.text = "Rand [R]"
	rand_btn.pressed.connect(_randomize_offset)
	preset_row.add_child(rand_btn)

	_abs_box = VBoxContainer.new()
	_abs_box.visible = false
	_abs_box.add_theme_constant_override("separation", 4)
	vbox.add_child(_abs_box)

	var ax := _add_slider_row(_abs_box, "Goal X", -3.60, 3.60, 0.05, _abs_target.x, "%+.2f m", func(v: float) -> void:
		_abs_target.x = v
		_recompute_shot_and_touch_cache()
		_evaluate_and_render()
	)
	_abs_x_slider = ax["slider"]
	_abs_x_val = ax["label"]

	var ay := _add_slider_row(_abs_box, "Depth Y", -2.20, 0.50, 0.05, _abs_target.y, "%+.2f m", func(v: float) -> void:
		_abs_target.y = v
		_recompute_shot_and_touch_cache()
		_evaluate_and_render()
	)
	_abs_y_slider = ay["slider"]
	_abs_y_val = ay["label"]

	var az := _add_slider_row(_abs_box, "Height Z", 0.12, 2.50, 0.05, _abs_target.z, "%.2f m", func(v: float) -> void:
		_abs_target.z = v
		_recompute_shot_and_touch_cache()
		_evaluate_and_render()
	)
	_abs_z_slider = az["slider"]
	_abs_z_val = az["label"]

	# 3x2 quick goal zone grid
	for grid_row in [
		[["Top-L", Vector3(2.6, -0.8, 1.85)], ["Top-C", Vector3(0.0, -0.6, 2.05)], ["Top-R", Vector3(-2.6, -0.8, 1.85)]],
		[["Low-L", Vector3(2.3, -0.6, 0.35)], ["Mid-C", Vector3(0.0, -0.6, 1.10)], ["Low-R", Vector3(-2.3, -0.6, 0.35)]],
	]:
		var gr := HBoxContainer.new()
		_abs_box.add_child(gr)
		for cell in grid_row:
			var gb := Button.new()
			gb.text = String(cell[0])
			gb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			var pt: Vector3 = cell[1]
			gb.pressed.connect(func() -> void: set_absolute_target(pt))
			gr.add_child(gb)

	# --- Shot Origin ("Where ball comes from") ---
	_add_section_label(vbox, "Shot Origin (From)")
	_origin_custom_chk = CheckBox.new()
	_origin_custom_chk.text = "Custom Shot Origin (off = auto from clip)"
	_origin_custom_chk.button_pressed = _use_custom_origin
	_origin_custom_chk.toggled.connect(func(on: bool) -> void:
		_use_custom_origin = on
		_recompute_shot_and_touch_cache()
		_evaluate_and_render()
	)
	vbox.add_child(_origin_custom_chk)

	var sx := _add_slider_row(vbox, "From X", -26.0, 26.0, 0.5, _origin_x, "%+.1f m", func(v: float) -> void:
		_origin_x = v
		_use_custom_origin = true
		_origin_custom_chk.button_pressed = true
		_recompute_shot_and_touch_cache()
		_evaluate_and_render()
	)
	_orig_x_slider = sx["slider"]
	_orig_x_val = sx["label"]

	var sd := _add_slider_row(vbox, "Distance", 0.5, 28.0, 0.5, _origin_dist, "%.1f m", func(v: float) -> void:
		_origin_dist = v
		_use_custom_origin = true
		_origin_custom_chk.button_pressed = true
		_recompute_shot_and_touch_cache()
		_evaluate_and_render()
	)
	_orig_dist_slider = sd["slider"]
	_orig_dist_val = sd["label"]

	var sz := _add_slider_row(vbox, "Launch Z", 0.11, 2.20, 0.05, _origin_z, "%.2f m", func(v: float) -> void:
		_origin_z = v
		_use_custom_origin = true
		_origin_custom_chk.button_pressed = true
		_recompute_shot_and_touch_cache()
		_evaluate_and_render()
	)
	_orig_z_slider = sz["slider"]
	_orig_z_val = sz["label"]

	var ka := _add_slider_row(vbox, "Keeper Out", 0.0, 9.0, 0.1, _keeper_advance_y, "%.1f m", func(v: float) -> void:
		_keeper_advance_y = v
		_sync_keeper_advance_ui()
		_recompute_shot_and_touch_cache()
		_evaluate_and_render()
	)
	_keeper_adv_slider = ka["slider"]
	_keeper_adv_val = ka["label"]

	var py := _add_slider_row(vbox, "Pass Yaw", -90.0, 90.0, 5.0, _pass_yaw_deg, "%+.0f°", func(v: float) -> void:
		_pass_yaw_deg = v
		_recompute_shot_and_touch_cache()
		_evaluate_and_render()
	)
	_pass_yaw_slider = py["slider"]
	_pass_yaw_val = py["label"]

	var yaw_presets := HBoxContainer.new()
	vbox.add_child(yaw_presets)
	for yd in [-75.0, -40.0, 0.0, 40.0, 75.0]:
		var yb := Button.new()
		yb.text = "%+.0f°" % yd if yd != 0.0 else "0°"
		yb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		var y_val: float = yd
		yb.pressed.connect(func() -> void: set_pass_yaw(y_val))
		yaw_presets.add_child(yb)

	var orig_presets := HBoxContainer.new()
	vbox.add_child(orig_presets)
	for op in [
		["Pen 11m", 0.0, 11.0, 0.11],
		["Box 17m", 0.0, 17.0, 0.11],
		["Wing L", 10.0, 14.0, 0.11],
		["Wing R", -10.0, 14.0, 0.11],
		["Long 24m", 0.0, 24.0, 0.11],
	]:
		var ob := Button.new()
		ob.text = String(op[0])
		ob.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		var px: float = op[1]
		var pd: float = op[2]
		var pz: float = op[3]
		ob.pressed.connect(func() -> void: set_custom_origin(px, pd, pz))
		orig_presets.add_child(ob)

	var cross_presets := HBoxContainer.new()
	vbox.add_child(cross_presets)
	for cp in [
		["Corner L", 22.0, 0.6, 14.0],
		["Corner R", -22.0, 0.6, 14.0],
		["Cross L", 18.0, 9.5, 15.0],
		["Cross R", -18.0, 9.5, 15.0],
	]:
		var cb_x := Button.new()
		cb_x.text = String(cp[0])
		cb_x.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		var cx: float = cp[1]
		var cd: float = cp[2]
		var cspd: float = cp[3]
		cb_x.pressed.connect(func() -> void:
			_shot_speed = cspd
			if _shot_speed_slider != null:
				_updating_ui = true
				_shot_speed_slider.value = _shot_speed
				_shot_speed_val.text = "%.0f m/s" % _shot_speed
				_updating_ui = false
			_show_claim_zone = true
			if _claim_zone_chk != null:
				_updating_ui = true
				_claim_zone_chk.button_pressed = true
				_updating_ui = false
			set_custom_origin(cx, cd, 0.11)
		)
		cross_presets.add_child(cb_x)

	_claim_zone_chk = CheckBox.new()
	_claim_zone_chk.text = "Show Cross Claim Zone"
	_claim_zone_chk.button_pressed = _show_claim_zone
	_claim_zone_chk.toggled.connect(func(on: bool) -> void:
		_show_claim_zone = on
		_evaluate_and_render()
	)
	vbox.add_child(_claim_zone_chk)

	_ball_mode_opt = OptionButton.new()
	_ball_mode_opt.add_item("Ball: Realistic Contact (misses if air gap)")
	_ball_mode_opt.add_item("Ball: Original GPF Cheat (air bounce)")
	_ball_mode_opt.add_item("Ball: Static at Target")
	_ball_mode_opt.item_selected.connect(func(idx: int) -> void:
		_ball_mode = idx
		_recompute_shot_and_touch_cache()
		_evaluate_and_render()
	)
	vbox.add_child(_ball_mode_opt)

	var ss := _add_slider_row(vbox, "Shot Speed", 10.0, 36.0, 1.0, _shot_speed, "%.0f m/s", func(v: float) -> void:
		_shot_speed = v
		_recompute_shot_and_touch_cache()
		_evaluate_and_render()
	)
	_shot_speed_slider = ss["slider"]
	_shot_speed_val = ss["label"]

	# --- Hybrid Deflection & Glove Power-Through ---
	_add_section_label(vbox, "Deflection & Glove Physics")
	_deflect_mode_opt = OptionButton.new()
	_deflect_mode_opt.add_item("Deflect: Auto (Hybrid Physics + Tactics)")
	_deflect_mode_opt.add_item("Deflect: Force Safe Parry Wide")
	_deflect_mode_opt.add_item("Deflect: Force Tip Over Bar (Corner)")
	_deflect_mode_opt.add_item("Deflect: Force Tip Wide (Corner)")
	_deflect_mode_opt.add_item("Deflect: Force Hard Rebound")
	_deflect_mode_opt.item_selected.connect(func(idx: int) -> void:
		_deflect_mode = idx
		_recompute_shot_and_touch_cache()
		_evaluate_and_render()
	)
	vbox.add_child(_deflect_mode_opt)

	var gs := _add_slider_row(vbox, "GK Hands", 0.20, 1.00, 0.05, _gk_skill, "%.2f", func(v: float) -> void:
		_gk_skill = v
		_recompute_shot_and_touch_cache()
		_evaluate_and_render()
	)
	_gk_skill_slider = gs["slider"]
	_gk_skill_val = gs["label"]

	_power_thru_chk = CheckBox.new()
	_power_thru_chk.text = "Glove Power-Through (rockets can beat hand)"
	_power_thru_chk.button_pressed = _allow_power_through
	_power_thru_chk.toggled.connect(func(on: bool) -> void:
		_allow_power_through = on
		_recompute_shot_and_touch_cache()
		_evaluate_and_render()
	)
	vbox.add_child(_power_thru_chk)

	var def_presets := HBoxContainer.new()
	vbox.add_child(def_presets)
	for dp in [
		["Parry", Vector3(0.20, 0.0, -0.08), 19.0, 0.85],
		["Tip Bar", Vector3(0.0, 0.0, 0.50), 25.0, 0.82],
		["Tip Wide", Vector3(0.0, 0.0, 0.20), 25.0, 0.78],
		["Power-Thru", Vector3(0.0, 0.0, 0.55), 35.0, 0.55],
	]:
		var db := Button.new()
		db.text = String(dp[0])
		db.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		var d_off: Vector3 = dp[1]
		var d_spd: float = dp[2]
		var d_sk: float = dp[3]
		db.pressed.connect(func() -> void:
			_use_abs_target = false
			_sync_target_mode_ui()
			_use_custom_origin = false
			_sync_origin_ui()
			_deflect_mode = _Deflection.Mode.AUTO
			_deflect_mode_opt.select(0)
			_allow_power_through = true
			_power_thru_chk.button_pressed = true
			_target_offset = d_off
			_sync_offset_sliders()
			_shot_speed = d_spd
			_updating_ui = true
			_shot_speed_slider.value = d_spd
			_shot_speed_val.text = "%.0f m/s" % d_spd
			_gk_skill = d_sk
			_gk_skill_slider.value = d_sk
			_gk_skill_val.text = "%.2f" % d_sk
			_updating_ui = false
			_recompute_shot_and_touch_cache()
			_frame_f = 0.0
			_playing = true
			_sync_play_button()
			_evaluate_and_render()
		)
		def_presets.add_child(db)

	# --- Arm IK Controls ---
	_add_section_label(vbox, "Flexible Arm IK Solver")
	var ik_toggles := HBoxContainer.new()
	vbox.add_child(ik_toggles)
	_ik_chk = CheckBox.new()
	_ik_chk.text = "Arm IK [I]"
	_ik_chk.button_pressed = _ik.enabled
	_ik_chk.toggled.connect(func(on: bool) -> void:
		_ik.enabled = on
		_recompute_shot_and_touch_cache()
		_evaluate_and_render()
	)
	ik_toggles.add_child(_ik_chk)

	_ghost_chk = CheckBox.new()
	_ghost_chk.text = "Ghost [G]"
	_ghost_chk.button_pressed = _show_ghost
	_ghost_chk.toggled.connect(func(on: bool) -> void:
		_show_ghost = on
		_evaluate_and_render()
	)
	ik_toggles.add_child(_ghost_chk)

	_markers_chk = CheckBox.new()
	_markers_chk.text = "Guides [V]"
	_markers_chk.button_pressed = _show_markers
	_markers_chk.toggled.connect(func(on: bool) -> void:
		_show_markers = on
		_evaluate_and_render()
	)
	ik_toggles.add_child(_markers_chk)

	var gloves_chk := CheckBox.new()
	gloves_chk.text = "Goalkeeper Gloves (off = bare hands)"
	gloves_chk.button_pressed = _wear_gloves
	gloves_chk.toggled.connect(func(on: bool) -> void:
		_wear_gloves = on
		_Hands.attach_to_skeleton(_skeleton, _wear_gloves, _skin_mat)
	)
	vbox.add_child(gloves_chk)

	_arm_mode_opt = OptionButton.new()
	_arm_mode_opt.add_item("Active Arms: Auto (3-Zone + Top Hand)")
	_arm_mode_opt.add_item("Active Arms: Left only")
	_arm_mode_opt.add_item("Active Arms: Right only")
	_arm_mode_opt.add_item("Active Arms: Both (Two-handed)")
	_arm_mode_opt.item_selected.connect(func(idx: int) -> void:
		_ik.arm_mode = idx
		_recompute_shot_and_touch_cache()
		_evaluate_and_render()
	)
	vbox.add_child(_arm_mode_opt)

	var top_hand_chk := CheckBox.new()
	top_hand_chk.text = "Top-Hand Rule (far/upper arm on high dives)"
	top_hand_chk.button_pressed = _ik.top_hand_rule
	top_hand_chk.toggled.connect(func(on: bool) -> void:
		_ik.top_hand_rule = on
		_recompute_shot_and_touch_cache()
		_evaluate_and_render()
	)
	vbox.add_child(top_hand_chk)

	var env_chk := CheckBox.new()
	env_chk.text = "Respect Clip Envelope (lock realistic height zone)"
	env_chk.button_pressed = _ik.respect_clip_envelope
	env_chk.toggled.connect(func(on: bool) -> void:
		_ik.respect_clip_envelope = on
		_apply_clip_envelope_to_sliders()
		_recompute_shot_and_touch_cache()
		_evaluate_and_render()
	)
	vbox.add_child(env_chk)

	var st := _add_slider_row(vbox, "IK Weight", 0.0, 1.0, 0.05, _ik.ik_strength, "%.2f", func(v: float) -> void:
		_ik.ik_strength = v
		_recompute_shot_and_touch_cache()
		_evaluate_and_render()
	)
	_strength_slider = st["slider"]
	_strength_val = st["label"]

	var tf := _add_slider_row(vbox, "Torso Follow", 0.0, 0.80, 0.05, _ik.torso_follow, "%.2f", func(v: float) -> void:
		_ik.torso_follow = v
		_recompute_shot_and_touch_cache()
		_evaluate_and_render()
	)
	_torso_slider = tf["slider"]
	_torso_val = tf["label"]

	var ms := _add_slider_row(vbox, "Max Shoulder", 10.0, 85.0, 1.0, _ik.max_shoulder_deg, "%.0f°", func(v: float) -> void:
		_ik.max_shoulder_deg = v
		_recompute_shot_and_touch_cache()
		_evaluate_and_render()
	)
	_shoulder_slider = ms["slider"]
	_shoulder_val = ms["label"]

	var wn := _add_slider_row(vbox, "Blend Window", 4.0, 24.0, 1.0, _ik.lead_frames, "%.0f fr", func(v: float) -> void:
		_ik.lead_frames = v
		_ik.trail_frames = maxf(4.0, v - 2.0)
		_recompute_shot_and_touch_cache()
		_evaluate_and_render()
	)
	_window_slider = wn["slider"]
	_window_val = wn["label"]

	var bb := _add_slider_row(vbox, "Dive Boost", 0.0, 0.30, 0.01, _ik.body_reach_boost, "%.2f m", func(v: float) -> void:
		_ik.body_reach_boost = v
		_recompute_shot_and_touch_cache()
		_evaluate_and_render()
	)
	_boost_slider = bb["slider"]
	_boost_val = bb["label"]

	# --- Camera presets ---
	_add_section_label(vbox, "Camera Presets")
	var cam_row := HBoxContainer.new()
	vbox.add_child(cam_row)
	for pair in [[1, "1:Front"], [2, "2:Goal"], [3, "3:Gloves"], [4, "4:Side"], [5, "5:Top"]]:
		var cb := Button.new()
		cb.text = String(pair[1])
		cb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		var pid: int = pair[0]
		cb.pressed.connect(func() -> void: _apply_camera_preset(pid))
		cam_row.add_child(cb)

	# Right-top HUD telemetry card
	var hud_panel := PanelContainer.new()
	hud_panel.anchor_left = 1.0
	hud_panel.anchor_right = 1.0
	hud_panel.offset_left = -410.0
	hud_panel.offset_right = -14.0
	hud_panel.offset_top = 14.0
	hud_panel.offset_bottom = 240.0
	hud_panel.add_theme_stylebox_override("panel", panel_style.duplicate())
	canvas.add_child(hud_panel)

	var hv := VBoxContainer.new()
	hv.add_theme_constant_override("separation", 4)
	hud_panel.add_child(hv)

	_hud_title = Label.new()
	_hud_title.add_theme_font_size_override("font_size", 15)
	_hud_title.modulate = Color(0.95, 0.97, 1.0)
	hv.add_child(_hud_title)

	_hud_meta = Label.new()
	_hud_meta.add_theme_font_size_override("font_size", 12)
	_hud_meta.modulate = Color(0.68, 0.76, 0.86)
	hv.add_child(_hud_meta)

	_hud_gap_raw = Label.new()
	_hud_gap_raw.add_theme_font_size_override("font_size", 13)
	hv.add_child(_hud_gap_raw)

	_hud_gap_ik = Label.new()
	_hud_gap_ik.add_theme_font_size_override("font_size", 13)
	hv.add_child(_hud_gap_ik)

	_hud_deltas = Label.new()
	_hud_deltas.add_theme_font_size_override("font_size", 12)
	_hud_deltas.modulate = Color(0.82, 0.88, 0.95)
	hv.add_child(_hud_deltas)

	_hud_deflect = Label.new()
	_hud_deflect.add_theme_font_size_override("font_size", 12)
	_hud_deflect.modulate = Color(0.75, 0.92, 0.98)
	hv.add_child(_hud_deflect)

	_hud_claim = Label.new()
	_hud_claim.add_theme_font_size_override("font_size", 12)
	_hud_claim.visible = false
	hv.add_child(_hud_claim)

	_hud_outcome = Label.new()
	_hud_outcome.add_theme_font_size_override("font_size", 14)
	hv.add_child(_hud_outcome)

	# Bottom shortcut bar
	var hint_bar := Label.new()
	hint_bar.anchor_top = 1.0
	hint_bar.anchor_bottom = 1.0
	hint_bar.anchor_right = 1.0
	hint_bar.offset_left = 14.0
	hint_bar.offset_right = -14.0
	hint_bar.offset_top = -28.0
	hint_bar.offset_bottom = -6.0
	hint_bar.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	hint_bar.add_theme_font_size_override("font_size", 12)
	hint_bar.modulate = Color(0.85, 0.9, 0.96, 0.85)
	hint_bar.text = "Drag: Orbit | Shift+Drag: Pan | Wheel: Zoom | Space: Play | ←/→: Step | T: Touch | I: IK | G: Ghost | M: Mirror | R: Random | H: UI"
	canvas.add_child(hint_bar)


func _add_section_label(parent: VBoxContainer, title: String) -> void:
	var sep := HSeparator.new()
	parent.add_child(sep)
	var lbl := Label.new()
	lbl.text = title
	lbl.add_theme_font_size_override("font_size", 13)
	lbl.modulate = Color(0.75, 0.86, 0.98)
	parent.add_child(lbl)


func _add_slider_row(
	parent: VBoxContainer,
	title: String,
	min_v: float,
	max_v: float,
	step_v: float,
	init_v: float,
	fmt: String,
	on_change: Callable
) -> Dictionary:
	var row := HBoxContainer.new()
	parent.add_child(row)

	var name_lbl := Label.new()
	name_lbl.text = title
	name_lbl.custom_minimum_size = Vector2(92, 0)
	name_lbl.add_theme_font_size_override("font_size", 12)
	row.add_child(name_lbl)

	var slider := HSlider.new()
	slider.min_value = min_v
	slider.max_value = max_v
	slider.step = step_v
	slider.value = init_v
	slider.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	row.add_child(slider)

	var val_lbl := Label.new()
	val_lbl.text = fmt % init_v
	val_lbl.custom_minimum_size = Vector2(56, 0)
	val_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	val_lbl.add_theme_font_size_override("font_size", 12)
	row.add_child(val_lbl)

	slider.value_changed.connect(func(v: float) -> void:
		val_lbl.text = fmt % v
		if not _updating_ui:
			on_change.call(v)
	)
	return {"slider": slider, "label": val_lbl}
