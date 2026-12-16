extends Node3D
# Interactive 3D Goalkeeper Plasticity & Animation Lab.
# Loads GameplayFootball .anim clips directly (original or Mixamo-converted),
# plays them on the shipped 14-bone gpf_fullbody.glb skeleton, and lets you
# experiment with live 2-bone arm IK, torso follow, target ball offsets,
# ballistic shots, slow-motion, frame stepping, and raw-arm ghost comparisons.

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
var _bone_indices: Dictionary = {}
var _ball_node: Node3D
var _nominal_marker: MeshInstance3D
var _target_marker: MeshInstance3D
var _target_drop_line: MeshInstance3D
var _gap_line: MeshInstance3D
var _ghost_root: Node3D
var _ghost_segments: Dictionary = {}
var _trajectory_mesh: MeshInstance3D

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
var _ball_mode: int = BallMode.REALISTIC_SHOT
var _show_ghost: bool = true
var _show_markers: bool = true

# Cached shot kinematics (computed per clip + target offset)
var _shot_start: Vector3 = Vector3(0.0, -10.5, 0.15)
var _shot_v0: Vector3 = Vector3.ZERO
var _shot_v_at_touch: Vector3 = Vector3.ZERO
var _touch_stats_cache: Dictionary = {}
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

var _off_x_slider: HSlider
var _off_y_slider: HSlider
var _off_z_slider: HSlider
var _off_x_val: Label
var _off_y_val: Label
var _off_z_val: Label
var _ball_mode_opt: OptionButton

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
var _hud_outcome: Label
var _updating_ui: bool = false


func _ready() -> void:
	_build_environment()
	_build_stage()
	_build_keeper()
	_build_ball_and_markers()
	_build_ghost_arms()
	_build_ui()

	_anim_root = GpfAnimClip.find_default_anim_root()
	_reload_catalog("deflect")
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
	_apply_mirror_state()
	return true


func set_target_offset(offset: Vector3) -> void:
	_target_offset = offset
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
				"gpf_hair":
					if hair_tex != null:
						dup.albedo_texture = hair_tex
					dup.cull_mode = BaseMaterial3D.CULL_DISABLED
					mi.set_surface_override_material(surf, dup)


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
	for i in categories.size():
		_category_opt.add_item(categories[i])
		if categories[i] == preferred_category:
			selected_cat_idx = i
	_category_opt.add_item("ALL")
	if categories.is_empty():
		selected_cat_idx = 0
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
		# Pick an expressive mid-height diving save as the initial showcase clip
		# (so default +25 cm height offset lands cleanly inside arm reach).
		if name_str.ends_with("090_midheight_deflect_far"):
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
	_recompute_shot_and_touch_cache()
	_evaluate_and_render()


# ---------------------------------------------------------------------------
# Kinematics, IK evaluation & rendering
# ---------------------------------------------------------------------------

func _target_ball_pos() -> Vector3:
	if _clip == null:
		return Vector3.ZERO
	if _clip.touch_frame < 0:
		return Vector3(0.0, -0.5, 1.2) + _target_offset
	return _clip.touch_pos + _target_offset


func _recompute_shot_and_touch_cache() -> void:
	if _clip == null:
		return
	var target := _target_ball_pos()
	if _clip.touch_frame > 0:
		var t_touch := float(_clip.touch_frame) * 0.01
		# Launch ball from realistic box/penalty-spot distance along incoming direction.
		var in_dir := _clip.incoming_ball_direction()
		var horiz := Vector3(in_dir.x, in_dir.y, 0.0)
		if horiz.length_squared() < 0.01:
			horiz = Vector3(0.0, 1.0, 0.0)
		else:
			horiz = horiz.normalized()
		# Speed ~ 18..24 m/s scaled by available flight time so shot looks natural.
		var dist := clampf(t_touch * 20.0, 3.5, 12.0)
		_shot_start = Vector3(target.x, target.y, 0.15) - horiz * dist
		# Solve exact ballistic launch velocity so p(t_touch) == target.
		_shot_v0 = Vector3(
			(target.x - _shot_start.x) / t_touch,
			(target.y - _shot_start.y) / t_touch,
			(target.z - _shot_start.z + 0.5 * GRAVITY * t_touch * t_touch) / t_touch
		)
		_shot_v_at_touch = _shot_v0 + Vector3(0.0, 0.0, -GRAVITY * t_touch)

		# Pre-evaluate stats at exact touch_frame for HUD & post-touch outcome.
		var res := _ik.solve(_clip, float(_clip.touch_frame), target)
		_touch_stats_cache = res["stats"]
	else:
		_shot_start = Vector3(0.0, -8.0, 0.15)
		_shot_v0 = Vector3.ZERO
		_shot_v_at_touch = Vector3.ZERO
		_touch_stats_cache = {}
	_rebuild_trajectory_preview()


func _evaluate_and_render() -> void:
	if _clip == null:
		return
	var clamped_frame := clampf(_frame_f, 0.0, float(_clip.frame_count))
	var target := _target_ball_pos()
	var solved := _ik.solve(_clip, clamped_frame, target)
	var pose: Dictionary = solved["pose"]
	_last_stats = solved["stats"]

	_apply_pose_to_skeleton(pose)
	_update_ball_visual(target)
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


func _update_ball_visual(target: Vector3) -> void:
	if _ball_node == null or _clip == null:
		return
	if _clip.touch_frame <= 0 or _ball_mode == BallMode.STATIC_TARGET:
		_ball_node.position = target
		return

	var tf := float(_clip.touch_frame)
	var t_now := _frame_f * 0.01
	var t_touch := tf * 0.01

	if _frame_f <= tf:
		var p := _shot_start + _shot_v0 * t_now + Vector3(0.0, 0.0, -0.5 * GRAVITY * t_now * t_now)
		p.z = maxf(KeeperArmIk.BALL_RADIUS, p.z)
		_ball_node.position = p
		_ball_node.rotate_x(0.08 * _speed)
		return

	# Post-touch flight or catch.
	var dt := t_now - t_touch
	var active_gap: float = _touch_stats_cache.get("gap_ik", 99.0) if _ik.enabled else _touch_stats_cache.get("gap_raw", 99.0)
	var made_contact := (_ball_mode == BallMode.GPF_FORCE_TOUCH) or (active_gap <= CONTACT_THRESHOLD_M)

	if not made_contact:
		# Ball flies straight past the keeper into the goal (proves air gap!).
		var p_miss := target + _shot_v_at_touch * dt + Vector3(0.0, 0.0, -0.5 * GRAVITY * dt * dt)
		# Clamp inside back net & ground.
		p_miss.y = minf(p_miss.y, GOAL_LINE_Y + GOAL_DEPTH - KeeperArmIk.BALL_RADIUS)
		p_miss.z = maxf(KeeperArmIk.BALL_RADIUS, p_miss.z)
		_ball_node.position = p_miss
		return

	if _clip.is_holdball():
		# Ball is caught cleanly between both palms.
		var l_p: Vector3 = _last_stats.get("left_palm_ik", target)
		var r_p: Vector3 = _last_stats.get("right_palm_ik", target)
		var hold_pos := (l_p + r_p) * 0.5
		hold_pos.z = maxf(KeeperArmIk.BALL_RADIUS, hold_pos.z)
		_ball_node.position = hold_pos
	else:
		# Deflected / parried off the glove outward and upward away from goal.
		var side_sign := 1.0 if target.x >= 0.0 else -1.0
		var v_deflect := Vector3(
			side_sign * 4.2 + _shot_v_at_touch.x * 0.2,
			-absf(_shot_v_at_touch.y) * 0.28 - 2.2,
			maxf(2.4, _shot_v_at_touch.z * 0.35 + 2.6)
		)
		var p_def := target + v_deflect * dt + Vector3(0.0, 0.0, -0.5 * GRAVITY * dt * dt)
		# Simple bounce on grass.
		if p_def.z < KeeperArmIk.BALL_RADIUS:
			p_def.z = KeeperArmIk.BALL_RADIUS + absf(p_def.z - KeeperArmIk.BALL_RADIUS) * 0.45
		_ball_node.position = p_def


func _update_markers_and_ghost(target: Vector3) -> void:
	var has_touch := _clip != null and _clip.touch_frame >= 0
	_nominal_marker.visible = _show_markers and has_touch
	_target_marker.visible = _show_markers and has_touch
	_target_drop_line.visible = _show_markers and has_touch
	_trajectory_mesh.visible = _show_markers and has_touch and _ball_mode != BallMode.STATIC_TARGET

	if has_touch:
		_nominal_marker.position = _clip.touch_pos
		_target_marker.position = target
		_target_marker.rotation_degrees = Vector3(90.0, 0.0, 0.0)
		_place_cylinder_between(_target_drop_line, Vector3(target.x, target.y, 0.0), target)

	# Gap connector line (shown around touch frame).
	var near_touch := has_touch and absf(_frame_f - float(_clip.touch_frame)) <= 8.0
	_gap_line.visible = _show_markers and near_touch
	if _gap_line.visible:
		var arms: Array = _last_stats.get("arms_list", ["right"])
		var best_palm: Vector3 = _last_stats.get("right_palm_ik", Vector3.ZERO)
		var best_d := 999.0
		for side in arms:
			var p: Vector3 = _last_stats.get(String(side) + "_palm_ik", Vector3.ZERO)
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
	var t_touch := float(_clip.touch_frame) * 0.01
	im.surface_begin(Mesh.PRIMITIVE_LINE_STRIP)
	var steps := 24
	for i in range(steps + 1):
		var t := t_touch * (float(i) / float(steps))
		var p := _shot_start + _shot_v0 * t + Vector3(0.0, 0.0, -0.5 * GRAVITY * t * t)
		p.z = maxf(KeeperArmIk.BALL_RADIUS, p.z)
		im.surface_add_vertex(p)
	im.surface_end()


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
	set_target_offset(Vector3(
		snappedf(rng.randf_range(-0.40, 0.40), 0.02),
		snappedf(rng.randf_range(-0.22, 0.22), 0.02),
		snappedf(rng.randf_range(-0.38, 0.38), 0.02)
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
	if _clip.touch_frame < 0:
		_hud_outcome.text = "NO BALL TOUCH IN CLIP"
		_hud_outcome.modulate = Color(0.75, 0.75, 0.8)
	elif _ball_mode == BallMode.GPF_FORCE_TOUCH and active_gap_m > CONTACT_THRESHOLD_M:
		_hud_outcome.text = "AIR BOUNCE (Original GPF cheat: %.0f cm gap)" % (active_gap_m * 100.0)
		_hud_outcome.modulate = Color(1.0, 0.55, 0.20)
	elif active_gap_m <= CONTACT_THRESHOLD_M:
		_hud_outcome.text = "CLEAN CATCH (contact %.1f cm)" % (active_gap_m * 100.0) if _clip.is_holdball() else "CLEAN PARRY SAVE (contact %.1f cm)" % (active_gap_m * 100.0)
		_hud_outcome.modulate = Color(0.30, 0.98, 0.52)
	else:
		_hud_outcome.text = "MISS / GOAL (out of reach by %.1f cm)" % (active_gap_m * 100.0)
		_hud_outcome.modulate = Color(1.0, 0.32, 0.32)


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
	for spd in [0.1, 0.25, 0.5, 1.0]:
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

	# --- Ball target offset ---
	_add_section_label(vbox, "Target Ball Offset (vs clip nominal)")
	var ox := _add_slider_row(vbox, "dX (L/R)", -0.60, 0.60, 0.02, _target_offset.x, "%+.2f m", func(v: float) -> void:
		_target_offset.x = v
		_recompute_shot_and_touch_cache()
		_evaluate_and_render()
	)
	_off_x_slider = ox["slider"]
	_off_x_val = ox["label"]

	var oy := _add_slider_row(vbox, "dY (Depth)", -0.45, 0.45, 0.02, _target_offset.y, "%+.2f m", func(v: float) -> void:
		_target_offset.y = v
		_recompute_shot_and_touch_cache()
		_evaluate_and_render()
	)
	_off_y_slider = oy["slider"]
	_off_y_val = oy["label"]

	var oz := _add_slider_row(vbox, "dZ (Height)", -0.60, 0.60, 0.02, _target_offset.z, "%+.2f m", func(v: float) -> void:
		_target_offset.z = v
		_recompute_shot_and_touch_cache()
		_evaluate_and_render()
	)
	_off_z_slider = oz["slider"]
	_off_z_val = oz["label"]

	var preset_row := HBoxContainer.new()
	vbox.add_child(preset_row)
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
	rand_btn.text = "Random [R]"
	rand_btn.pressed.connect(_randomize_offset)
	preset_row.add_child(rand_btn)

	_ball_mode_opt = OptionButton.new()
	_ball_mode_opt.add_item("Ball: Realistic Contact (misses if air gap)")
	_ball_mode_opt.add_item("Ball: Original GPF Cheat (air bounce)")
	_ball_mode_opt.add_item("Ball: Static at Target")
	_ball_mode_opt.item_selected.connect(func(idx: int) -> void:
		_ball_mode = idx
		_evaluate_and_render()
	)
	vbox.add_child(_ball_mode_opt)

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

	_arm_mode_opt = OptionButton.new()
	_arm_mode_opt.add_item("Active Arms: Auto (detect from clip)")
	_arm_mode_opt.add_item("Active Arms: Left only")
	_arm_mode_opt.add_item("Active Arms: Right only")
	_arm_mode_opt.add_item("Active Arms: Both (Two-handed)")
	_arm_mode_opt.item_selected.connect(func(idx: int) -> void:
		_ik.arm_mode = idx
		_recompute_shot_and_touch_cache()
		_evaluate_and_render()
	)
	vbox.add_child(_arm_mode_opt)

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
	hud_panel.offset_left = -380.0
	hud_panel.offset_right = -14.0
	hud_panel.offset_top = 14.0
	hud_panel.offset_bottom = 185.0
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
