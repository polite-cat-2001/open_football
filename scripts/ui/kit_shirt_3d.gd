class_name KitShirt3D
extends Control
# Fixed front-facing 3D jersey showcase for the hero slot of KitPanel.
# Uses the smoothed torso-only gpf_kit_showcase.glb (outer gpf_kit + shadowed
# inner lining gpf_kit_inner) with studio 3-point lighting, self-shadowing and
# the same kit_uv.gdshader + cloth normal map as the match.

const SHIRT_SCENE := "res://assets/models/gpf_kit_showcase.glb"
const VIEWPORT_SIZE := Vector2i(384, 384)
const NEIGHBOR_VIEWPORT_SIZE := Vector2i(160, 160)
const RENDER_FRAMES := 3

static var _shirt_source: PackedScene = null

var kit: Dictionary = {}
var viewport_size := VIEWPORT_SIZE

var _viewport: SubViewport
var _texture_rect: TextureRect
var _shirt: Node3D
var _built := false
var _render_frames := 0


func _ready() -> void:
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	_ensure_built()
	if not kit.is_empty():
		_apply_kit()
	resized.connect(_layout)
	_layout()


func _process(_delta: float) -> void:
	if _render_frames <= 0 or _viewport == null:
		return
	if _viewport.render_target_update_mode != SubViewport.UPDATE_ALWAYS:
		_viewport.render_target_update_mode = SubViewport.UPDATE_ALWAYS
	_render_frames -= 1
	if _render_frames == 0:
		_viewport.render_target_update_mode = SubViewport.UPDATE_DISABLED


func set_kit(value: Dictionary) -> void:
	kit = value.duplicate(true) if value is Dictionary else {}
	if _built:
		_apply_kit()


func current_kit() -> Dictionary:
	return kit


static func set_preloaded_scene(scene: PackedScene) -> void:
	if scene != null and _shirt_source == null:
		_shirt_source = scene


static func warm() -> void:
	if _shirt_source == null and ResourceLoader.exists(SHIRT_SCENE):
		_shirt_source = load(SHIRT_SCENE) as PackedScene


static func shirt_scene() -> PackedScene:
	warm()
	return _shirt_source


func _ensure_built() -> void:
	if _built:
		return
	_built = true
	if DisplayServer.get_name() == "headless":
		return
	warm()
	if _shirt_source == null:
		return

	_viewport = SubViewport.new()
	_viewport.name = "ShirtViewport"
	_viewport.size = viewport_size
	_viewport.transparent_bg = true
	_viewport.own_world_3d = true
	_viewport.msaa_3d = Viewport.MSAA_4X
	_viewport.positional_shadow_atlas_size = 0
	_viewport.render_target_update_mode = SubViewport.UPDATE_DISABLED
	add_child(_viewport)

	_build_stage(_viewport)

	_shirt = _shirt_source.instantiate() as Node3D
	if _shirt != null:
		_shirt.name = "ShowcaseShirt"
		for mesh in _shirt.find_children("*", "MeshInstance3D", true, false):
			var mi := mesh as MeshInstance3D
			if mi != null:
				mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_ON
		_viewport.add_child(_shirt)

	_texture_rect = TextureRect.new()
	_texture_rect.name = "ShirtTexture"
	_texture_rect.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_texture_rect.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	_texture_rect.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	_texture_rect.texture = _viewport.get_texture()
	add_child(_texture_rect)
	_layout()


func _build_stage(viewport: SubViewport) -> void:
	var env := Environment.new()
	env.background_mode = Environment.BG_COLOR
	env.background_color = Color(0.0, 0.0, 0.0, 0.0)
	env.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	env.ambient_light_color = Color(0.54, 0.58, 0.66)
	env.ambient_light_energy = 0.28
	env.tonemap_mode = Environment.TONE_MAPPER_ACES
	env.tonemap_exposure = 0.94
	env.adjustment_enabled = true
	env.adjustment_contrast = 1.08
	env.adjustment_saturation = 1.05
	var world := WorldEnvironment.new()
	world.name = "WorldEnvironment"
	world.environment = env
	viewport.add_child(world)

	# Studio 3-point rig: side-elevated key with self-shadowing sculpts the
	# chest, folds and collar cavity; cool rim separates dark kits from dark cards.
	var key := DirectionalLight3D.new()
	key.name = "KeyLight"
	key.rotation_degrees = Vector3(-30.0, -52.0, 0.0)
	key.light_color = Color(1.0, 0.97, 0.93)
	key.light_energy = 1.15
	key.shadow_enabled = true
	key.shadow_blur = 2.0
	key.shadow_bias = 0.008
	key.shadow_normal_bias = 0.35
	key.directional_shadow_mode = DirectionalLight3D.SHADOW_ORTHOGONAL
	key.directional_shadow_max_distance = 5.0
	viewport.add_child(key)

	var rim := DirectionalLight3D.new()
	rim.name = "RimLight"
	rim.rotation_degrees = Vector3(-18.0, 138.0, 0.0)
	rim.light_color = Color(0.82, 0.90, 1.0)
	rim.light_energy = 0.78
	rim.shadow_enabled = false
	viewport.add_child(rim)

	var fill := DirectionalLight3D.new()
	fill.name = "FillLight"
	fill.rotation_degrees = Vector3(14.0, 52.0, 0.0)
	fill.light_color = Color(0.74, 0.80, 0.94)
	fill.light_energy = 0.24
	fill.shadow_enabled = false
	viewport.add_child(fill)

	# Straight-on camera with slight elevation so the neckline interior, raised
	# sleeves and curved hem clearly read as a hollow 3D jersey.
	var camera := Camera3D.new()
	camera.name = "Camera"
	camera.position = Vector3(0.0, 0.25, 1.72)
	camera.fov = 29.0
	camera.near = 0.1
	camera.far = 10.0
	camera.current = true
	viewport.add_child(camera)
	camera.look_at(Vector3(0.0, -0.02, 0.0), Vector3.UP)


func _apply_kit() -> void:
	if _shirt == null:
		return
	if kit.is_empty():
		_shirt.visible = false
	else:
		_shirt.visible = true
		KitTexture.apply_to_body(_shirt, kit)
	_render_frames = RENDER_FRAMES


func _layout() -> void:
	if _texture_rect != null:
		_texture_rect.position = Vector2.ZERO
		_texture_rect.size = size
