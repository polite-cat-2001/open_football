class_name GpfEnvironment
extends Node3D
# Presentation of the stadium world: procedural sky/fog, sun/fill lighting presets,
# the imported stadium and the merged pitch with its C++ generated texture.
# The node transform is the raw-asset -> world basis (set in gpf_slice.tscn).

const AdBoards := preload("res://scripts/match/gpf_ad_boards.gd")
const STADIUM_SCENE := "res://assets/models/gpf_stadium.glb"
const PITCH_SCENE := "res://assets/models/gpf_pitch.glb"
const PITCH_SHADER := "res://shaders/pitch.gdshader"
# The original generator's inputs (GameplayFootball data/media/textures/pitch).
const PITCH_GRASS_TEXTURE := "res://assets/gpf/media/textures/pitch/seamlessgrass08.png"
const PITCH_OVERLAY_TEXTURE := "res://assets/gpf/media/textures/pitch/overlay.png"
# 34 px/m, the original's macro-map density (the pitch is 120 x 80 m).
const PITCH_TEXTURE_WIDTH := 4096
const PITCH_TEXTURE_HEIGHT := 2731
# Detail layer: the grass tile repeated every 2 m in world space, because one
# macro map stretched over the whole plane has no micro-detail when the camera
# is low. The pitch shader fades it out once its texels go sub-pixel.
const PITCH_DETAIL_METERS := 2.0
const PITCH_DETAIL_SIZE := 1024
const PITCH_DETAIL_STRENGTH := 0.7
# Luminance slope to height scale for the detail normal (higher = flatter).
const PITCH_DETAIL_NORMAL_STRENGTH := 8.0
const PITCH_THEMES := {
	"dry": {"albedo": Color(1.0, 1.0, 1.0), "roughness": 0.95},
	"wet": {"albedo": Color(0.72, 0.82, 0.78), "roughness": 0.28},
	"damp": {"albedo": Color(0.86, 0.92, 0.86), "roughness": 0.62},
	"snow": {"albedo": Color(0.92, 0.95, 0.98), "roughness": 0.82},
}
# The four floodlight truss clusters in mat28_metal (raw space: Z up, Y across
# the pitch). Fixtures and their night cones hang just inside each cluster.
const FLOODLIGHT_CENTERS := [
	Vector3(33.0, 50.4, 37.2), Vector3(-33.0, 50.4, 37.2),
	Vector3(33.0, -50.4, 37.2), Vector3(-33.0, -50.4, 37.2),
]

# Derived from Match::SetRandomSunParams (match.cpp): the original picks a
# random sun direction and blends a cool noon colour with a warm dusk colour.
# The presets extend that idea into distinct debug moods.
const LIGHTING_PRESETS := [
	{
		"name": "Noon",
		"sun_pos": Vector3(-0.30, 0.60, 1.10),
		"sun_color": Color(1.00, 0.92, 0.80),
		"sun_energy": 1.00,
		"ambient": 0.42,
		"ambient_color": Color(0.68, 0.66, 0.62),
		"fill_energy": 0.15,
		"fill_color": Color(0.82, 0.82, 0.84),
		"exposure": 1.00,
		"sky_top": Color(0.22, 0.40, 0.62),
		"sky_horizon": Color(0.86, 0.87, 0.88),
		"ground_horizon": Color(0.38, 0.36, 0.33),
		"sky_energy": 1.00,
		"fog_color": Color(0.68, 0.80, 0.94),
		"fog_density": 0.0,
		"sun_disk": 1.0,
		"contrast": 1.02,
		"saturation": 1.0,
		"brightness": 1.0,
		"shadows": true,
	},
	{
		"name": "Afternoon",
		"sun_pos": Vector3(0.90, 0.60, 0.90),
		"sun_color": Color(1.0, 0.84, 0.65),
		"sun_energy": 0.70,
		"ambient": 0.38,
		"ambient_color": Color(0.57, 0.61, 0.72),
		"fill_energy": 0.28,
		"fill_color": Color(0.95, 0.82, 0.70),
		"exposure": 0.95,
		"sky_top": Color(0.16, 0.36, 0.62),
		"sky_horizon": Color(0.92, 0.75, 0.58),
		"ground_horizon": Color(0.38, 0.34, 0.30),
		"sky_energy": 0.90,
		"fog_color": Color(0.85, 0.72, 0.58),
		"fog_density": 0.0001,
		"sun_disk": 1.5,
		"contrast": 1.03,
		"saturation": 1.03,
		"brightness": 1.0,
		"shadows": true,
	},
	{
		"name": "Sunset",
		"sun_pos": Vector3(-1.10, 0.35, 0.80),
		"sun_color": Color(1.0, 0.58, 0.34),
		"sun_energy": 0.75,
		"ambient": 0.50,
		"ambient_color": Color(0.60, 0.50, 0.52),
		"fill_energy": 0.45,
		"fill_color": Color(0.92, 0.68, 0.50),
		"exposure": 1.0,
		"sky_top": Color(0.16, 0.13, 0.28),
		"sky_horizon": Color(0.90, 0.62, 0.42),
		"ground_horizon": Color(0.32, 0.24, 0.22),
		"sky_energy": 0.9,
		"fog_color": Color(0.82, 0.58, 0.44),
		"fog_density": 0.00008,
		"sun_disk": 2.0,
		"contrast": 1.03,
		"saturation": 1.0,
		"brightness": 1.0,
		# The warm low sun turns the shaded mow bands brown; green them back and
		# soften the stripe relief.
		"pitch_tint": Color(1.06, 1.16, 1.04),
		"pitch_normal_strength": 0.55,
		"shadows": true,
	},
	{
		"name": "Night",
		"sun_pos": Vector3(0.70, 0.70, 0.55),
		"sun_color": Color(0.85, 0.90, 1.00),
		"sun_energy": 0.65,
		# The roof blocks the key on the stands; a cool ambient/fill lift keeps the
		# bowl readable while the four cones keep the pitch and its shadows.
		"ambient": 0.34,
		"ambient_color": Color(0.20, 0.24, 0.34),
		"fill_energy": 0.32,
		"fill_color": Color(0.80, 0.88, 1.00),
		"exposure": 1.0,
		"sky_top": Color(0.015, 0.03, 0.08),
		"sky_horizon": Color(0.05, 0.09, 0.17),
		"ground_horizon": Color(0.02, 0.025, 0.04),
		"sky_energy": 0.90,
		"fog_color": Color(0.05, 0.08, 0.14),
		"fog_density": 0.00012,
		"sun_disk": 0.0,
		"contrast": 1.05,
		"saturation": 0.95,
		"brightness": 1.0,
		# Floodlit grass reads cool against the dark stands; soften the stripes.
		"pitch_tint": Color(0.86, 0.96, 1.10),
		"pitch_normal_strength": 1.0,
		"floodlights": true,
		"shadows": true,
	},
]

var pitch_root: Node3D
var pitch_materials: Array[ShaderMaterial] = []
var pitch_theme := "dry"
var world_environment: Environment
var sky_material: ProceduralSkyMaterial
var sun_light: DirectionalLight3D
var fill_light: DirectionalLight3D
var lighting_index := 1
var floodlights: Node3D
var flood_lights: Array[Light3D] = []
var goal_lights: Array[SpotLight3D] = []
var _seat_materials: Array[StandardMaterial3D] = []
var _ad_board_materials: Dictionary = {}  # material_index (3..25) -> StandardMaterial3D
var _ad_board_locale := ""
var _ad_board_textures: Array[ImageTexture] = []
var _stadium_meshes: Array[MeshInstance3D] = []
# Staged material pass: one entry per [mesh, surface, source, material index].
var _stadium_work: Array = []
var _stadium_work_index := 0
var _seat_copies := {}
# Material resource names processed by the last step (GPF_PERF diagnostics).
var last_batch_materials: Array[String] = []

var _runtime: Node
var _stadium: Node3D
var _pitch_grass: Image
var _pitch_overlay: Image
# Staged merged-pitch mesh (the 4 gpf_pitch.glb chunks, one per frame).
var _pitch_merge_chunks: Array = []
var _pitch_merge_index := 0
var _pitch_merge_vertices := PackedVector3Array()
var _pitch_merge_normals := PackedVector3Array()
var _pitch_merge_uvs := PackedVector2Array()
var _pitch_merge_indices := PackedInt32Array()
# Staged macro-map texture creation (one 4K/2K map per frame).
var _pitch_map_images := {}
var _pitch_map_queue: Array = []
var _pitch_pending_textures := {}
var _pitch_pending_detail := {}
var _pitch_join_done := false

static var _pitch_detail_cache := {}
# The three macro maps cost ~0.6 s of single-threaded pixel work; they are made
# once per process (the pattern is clock-seeded, so a rematch keeps it) and stay
# in memory (~100 MB of textures) until exit.
static var _pitch_map_cache := {}
static var _pitch_mesh_cache: ArrayMesh = null
# Source tiles: same every match, ~70 ms of image decode + format conversion each.
static var _pitch_sources := {}
# Worker that generates the maps for the first match (joined before the curtain).
static var _pitch_thread: Thread = null
static var _pitch_generated: Dictionary = {}
# Worker that loads the two source textures (started from the hub). get_image()
# must stay on the main thread, but it is free once the texture is loaded; the
# strong refs here keep the ResourceCache hit for the match.
static var _pitch_texture_thread: Thread = null
static var _pitch_texture_refs := {}
# The imported stadium and its processed surface overrides never change between
# matches: one instance source and 31 materials per process. The overrides are
# deterministic (the only per-match value is the night seat tint, which
# _apply_lighting rewrites from the preset every setup).
static var _stadium_source: PackedScene = null
static var _stadium_materials := {}
static var _pitch_scene: PackedScene = null
# Deterministic pitch resources: the merged surface material (maps + detail) and
# the track apron never change between matches, only their per-match tint.
static var _pitch_surface_material: ShaderMaterial = null
static var _pitch_detail_textures := {}
static var _apron_mesh: PlaneMesh = null
static var _apron_material: StandardMaterial3D = null


# Staged on purpose: gpf_slice yields a frame between these calls so the loader
# keeps animating, and the expensive parts (stadium instantiation, the first
# material pass) stay on their own frame.
func setup(runtime: Node, sun: DirectionalLight3D, fill: DirectionalLight3D) -> void:
	_runtime = runtime
	_build_world_environment(sun, fill)


func load_stadium() -> void:
	if _stadium_source == null:
		_stadium_source = load(STADIUM_SCENE) as PackedScene


func setup_stadium() -> void:
	load_stadium()
	if _stadium_source == null:
		return
	_stadium = _stadium_source.instantiate() as Node3D
	if _stadium == null:
		return
	_stadium.name = "Stadium"
	add_child(_stadium)


func setup_stadium_materials() -> void:
	begin_stadium_materials()
	while step_stadium_materials(1 << 20):
		pass
	finish_stadium_materials()


# first match costs ~140 ms (31 duplicates + mipmaps), the second ~50 ms just
# assigning the cached copies: gpf_slice feeds it a few surfaces per drawn frame.
func begin_stadium_materials() -> void:
	if _stadium == null:
		return
	_stadium_work.clear()
	_stadium_work_index = 0
	_seat_copies.clear()
	_ad_board_materials.clear()
	_request_ad_boards_for_locale(_active_locale())
	for node in _stadium.find_children("*", "MeshInstance3D", true, false):
		var mesh_instance := node as MeshInstance3D
		if mesh_instance.mesh == null:
			continue
		mesh_instance.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_ON
		_stadium_meshes.append(mesh_instance)
		for surface in mesh_instance.mesh.get_surface_count():
			var source := mesh_instance.mesh.surface_get_material(surface)
			if source == null:
				continue
			var material_index := GpfAssets.material_index(source.resource_name)
			if material_index < 0 or material_index == 2 or material_index > 30:
				continue
			_stadium_work.append([mesh_instance, surface, source, material_index])


# Processes up to `count` surface assignments; false when the pass is complete.
func step_stadium_materials(count: int) -> bool:
	last_batch_materials.clear()
	var end := mini(_stadium_work_index + count, _stadium_work.size())
	# The tail (metal / barrier / seats) is the most expensive per surface, so it
	# gets one surface per frame even when the general chunk is larger.
	if _stadium_work_index < _stadium_work.size() \
			and int((_stadium_work[_stadium_work_index] as Array)[3]) >= 28:
		end = _stadium_work_index + 1
	while _stadium_work_index < end:
		var item: Array = _stadium_work[_stadium_work_index]
		_stadium_work_index += 1
		var mesh_instance: MeshInstance3D = item[0]
		var surface: int = item[1]
		var source: Material = item[2]
		var material_index: int = item[3]
		last_batch_materials.append(str(source.resource_name))
		var material: Material = _stadium_material(source, material_index)
		if material == null:
			continue
		if material_index == 30:
			# The seat albedo is the one per-match mutation (_apply_lighting
			# lifts it at night): keep a private copy per environment so two
			# stadiums can never fight over it.
			if not _seat_copies.has(material):
				var seat := (material as StandardMaterial3D).duplicate() as StandardMaterial3D
				_seat_copies[material] = seat
				_seat_materials.append(seat)
			material = _seat_copies[material]
		elif material_index >= 3 and material_index <= 25 and material is StandardMaterial3D:
			var board_mat := material as StandardMaterial3D
			_ad_board_materials[material_index] = board_mat
			_apply_ad_board_material(board_mat, material_index)
		mesh_instance.set_surface_override_material(surface, material)
	return _stadium_work_index < _stadium_work.size()


func last_stadium_batch() -> Array[String]:
	return last_batch_materials


func finish_stadium_materials() -> void:
	_stadium_work.clear()
	_stadium_work_index = 0
	if _stadium == null:
		return
	# Materials before the floodlight fixtures: the override pass treats every
	# stadium mesh as shadow-casting, and the emissive panels are not.
	_build_floodlights(_stadium)
	_apply_lighting()


# One-shot pitch build; gpf_slice calls the staged parts below instead.
func setup_pitch() -> void:
	setup_pitch_root()
	load_pitch_grass()
	load_pitch_overlay()
	begin_pitch_mesh()
	while step_pitch_mesh():
		pass
	finish_pitch_mesh()
	build_pitch_surface()
	build_track_apron()


func setup_pitch_root() -> void:
	if _pitch_scene == null:
		_pitch_scene = load(PITCH_SCENE) as PackedScene
	if _pitch_scene == null:
		return
	pitch_root = _pitch_scene.instantiate() as Node3D
	pitch_root.name = "Pitch"
	pitch_root.position = Vector3(0.0, 0.0, 0.01)
	add_child(pitch_root)
	# The merged surface replaces the shipped chunks on every match; the merged
	# mesh itself is cached.
	for node in pitch_root.find_children("*", "MeshInstance3D", true, false):
		(node as MeshInstance3D).visible = false


# The two source tiles decode once per process (~3.7 MB of PNG): each is its own
# stage on the first match, then a cache hit.
func load_pitch_grass() -> void:
	_pitch_grass = _pitch_source_image(PITCH_GRASS_TEXTURE)


func load_pitch_overlay() -> void:
	_pitch_overlay = _pitch_source_image(PITCH_OVERLAY_TEXTURE)


# One gpf_pitch.glb chunk per call; the tangents/surface pass is finish_pitch_mesh.
func begin_pitch_mesh() -> void:
	if _pitch_mesh_cache != null or pitch_root == null:
		return
	_pitch_merge_chunks = pitch_root.find_children("*", "MeshInstance3D", true, false)
	_pitch_merge_index = 0
	_pitch_merge_vertices = PackedVector3Array()
	_pitch_merge_normals = PackedVector3Array()
	_pitch_merge_uvs = PackedVector2Array()
	_pitch_merge_indices = PackedInt32Array()


func step_pitch_mesh() -> bool:
	if _pitch_mesh_cache != null or _pitch_merge_index >= _pitch_merge_chunks.size():
		return false
	_merge_pitch_chunk(_pitch_merge_chunks[_pitch_merge_index] as MeshInstance3D)
	_pitch_merge_index += 1
	return _pitch_merge_index < _pitch_merge_chunks.size()


func finish_pitch_mesh() -> void:
	if _pitch_mesh_cache != null or _pitch_merge_chunks.is_empty():
		return
	var arrays := []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = _pitch_merge_vertices
	arrays[Mesh.ARRAY_NORMAL] = _pitch_merge_normals
	arrays[Mesh.ARRAY_TEX_UV] = _pitch_merge_uvs
	arrays[Mesh.ARRAY_INDEX] = _pitch_merge_indices
	var combined := ArrayMesh.new()
	combined.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	# The merged chunk mesh ships without tangents; the normal map needs them.
	var tangent_tool := SurfaceTool.new()
	tangent_tool.create_from(combined, 0)
	tangent_tool.generate_tangents()
	_pitch_mesh_cache = tangent_tool.commit()
	_pitch_merge_chunks.clear()


func build_pitch_surface() -> void:
	if pitch_root == null or _pitch_mesh_cache == null:
		return
	if _pitch_grass == null or _pitch_overlay == null:
		push_warning("GpfEnvironment: pitch source images are missing")
		return
	# Empty while the generator runs on its worker; the map textures are staged
	# in later, before the loader curtain is dropped.
	var maps := _pitch_map_textures(_pitch_grass, _pitch_overlay)
	# One material per process: shader, macro maps and detail maps are the same
	# every match; only the tint is re-applied by set_pitch_theme() below.
	if _pitch_surface_material == null:
		_pitch_surface_material = ShaderMaterial.new()
		_pitch_surface_material.shader = load(PITCH_SHADER)
	_assign_pitch_maps(_pitch_surface_material, maps)
	_assign_pitch_detail(_pitch_surface_material, _pitch_detail_cache)
	pitch_materials.append(_pitch_surface_material)
	var surface := MeshInstance3D.new()
	surface.name = "PitchSurface"
	surface.mesh = _pitch_mesh_cache
	surface.material_override = _pitch_surface_material
	surface.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	pitch_root.add_child(surface)
	set_pitch_theme(pitch_theme)


func build_track_apron() -> void:
	# The apron outside the grass reads as an athletics track. The stadium's own
	# floor there is concrete and read as a black band behind the goals at night.
	# Mesh + material are deterministic: build them once per process.
	if _apron_mesh == null:
		_apron_mesh = PlaneMesh.new()
		_apron_mesh.size = Vector2(160.0, 118.0)
	if _apron_material == null:
		_apron_material = StandardMaterial3D.new()
		var grain := FastNoiseLite.new()
		grain.frequency = 1.4
		grain.fractal_octaves = 3
		var ramp := Gradient.new()
		ramp.set_color(0, Color(0.38, 0.38, 0.38))
		ramp.set_color(1, Color.WHITE)
		var grain_texture := NoiseTexture2D.new()
		grain_texture.width = 512
		grain_texture.height = 512
		grain_texture.seamless = true
		grain_texture.noise = grain
		grain_texture.color_ramp = ramp
		var grain_normal := NoiseTexture2D.new()
		grain_normal.width = 256
		grain_normal.height = 256
		grain_normal.seamless = true
		grain_normal.noise = grain
		grain_normal.as_normal_map = true
		grain_normal.bump_strength = 8.0
		_apron_material.albedo_texture = grain_texture
		_apron_material.albedo_color = Color(0.62, 0.30, 0.15)
		_apron_material.uv1_scale = Vector3(60.0, 60.0, 1.0)
		_apron_material.roughness = 0.9
		_apron_material.roughness_texture = grain_texture
		_apron_material.normal_enabled = true
		_apron_material.normal_texture = grain_normal
		_apron_material.normal_scale = 0.8
	var apron := MeshInstance3D.new()
	apron.name = "TrackApron"
	apron.mesh = _apron_mesh
	apron.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	apron.material_override = _apron_material
	apron.position = Vector3(0.0, 0.004, 0.0)
	get_parent().add_child(apron)


func set_lighting(index: int) -> void:
	lighting_index = posmod(index, LIGHTING_PRESETS.size())
	_apply_lighting()


func set_lighting_by_name(name: String) -> void:
	for i in LIGHTING_PRESETS.size():
		if String(LIGHTING_PRESETS[i]["name"]).to_lower() == name.to_lower():
			set_lighting(i)
			return


func cycle_lighting() -> void:
	set_lighting(lighting_index + 1)


func lighting_name() -> String:
	return String(LIGHTING_PRESETS[lighting_index % LIGHTING_PRESETS.size()]["name"])


func set_pitch_theme(theme: String) -> void:
	pitch_theme = theme
	_refresh_pitch_tint()


func _build_world_environment(sun: DirectionalLight3D, fill: DirectionalLight3D) -> void:
	var world := WorldEnvironment.new()
	world.name = "WorldEnvironment"
	var environment := Environment.new()
	environment.background_mode = Environment.BG_SKY
	var sky := Sky.new()
	sky_material = ProceduralSkyMaterial.new()
	sky_material.sky_curve = 0.12
	sky_material.ground_curve = 0.08
	sky_material.sun_curve = 0.08
	sky.sky_material = sky_material
	environment.sky = sky
	environment.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	environment.ambient_light_color = Color(0.56, 0.64, 0.78)
	environment.ambient_light_energy = 0.40
	environment.tonemap_mode = Environment.TONE_MAPPER_ACES
	environment.tonemap_exposure = 1.0
	environment.adjustment_enabled = true
	environment.fog_enabled = true
	environment.fog_light_energy = 0.65
	environment.fog_density = 0.002
	world.environment = environment
	world_environment = environment
	add_child(world)

	sun_light = sun
	if sun_light == null:
		sun_light = DirectionalLight3D.new()
		sun_light.name = "Sun"
		add_child(sun_light)
	sun_light.shadow_enabled = true
	sun_light.directional_shadow_mode = DirectionalLight3D.SHADOW_ORTHOGONAL
	sun_light.directional_shadow_max_distance = 170.0
	sun_light.shadow_bias = 0.04
	sun_light.shadow_normal_bias = 1.2

	fill_light = fill
	if fill_light == null:
		fill_light = DirectionalLight3D.new()
		fill_light.name = "FillLight"
		add_child(fill_light)
	fill_light.light_color = Color(0.62, 0.74, 1.0)
	fill_light.light_energy = 0.16
	fill_light.shadow_enabled = false

	# Night's floodlight rig: four shadowless cones from the roof fixtures. One
	# shadowed key (Sun) plus these reads as a floodlit pitch; stands and the
	# outside slab stay night-dark instead of being flattened by extra fills.
	flood_lights.clear()
	for i in FLOODLIGHT_CENTERS.size():
		var raw: Vector3 = FLOODLIGHT_CENTERS[i]
		var spot := SpotLight3D.new()
		spot.name = "Floodlight%d" % i
		spot.light_color = Color(0.88, 0.93, 1.0)
		# Inverse-square at ~50 m: single-digit energy is invisible, four digits
		# blow the tonemap white. 45 per bank plus the key reads floodlit; the
		# shadows let the players ground instead of floating in flat light.
		spot.light_energy = 45.0
		spot.spot_range = 220.0
		spot.spot_angle = 55.0
		spot.spot_angle_attenuation = 1.0
		# The floodlights are fill; the low night key sun casts the single shadow.
		spot.shadow_enabled = false
		# The Environment basis mirrors raw space (det -1); the rig lives beside
		# it in world space, like the Sun and FillLight in the slice scene.
		get_parent().add_child(spot)
		spot.global_position = Vector3(raw.x, raw.z, raw.y)
		# Each bank lights its own quarter, so the centre is not quadruple-lit and
		# the corners/goals stay inside a cone.
		spot.look_at(Vector3(signf(raw.x) * 25.0, 0.0, signf(raw.y) * 18.0), Vector3.UP)
		spot.visible = false
		flood_lights.append(spot)

	# Two washes aimed at the end stands: the pitch cones leave the frames and
	# the lower end stands black, and a stadium never is. An omni was too weak
	# at stand distance, so aim a cone from above the goal at the end tier.
	for goal in 2:
		var wash := SpotLight3D.new()
		wash.name = "GoalWash%d" % goal
		wash.light_color = Color(0.85, 0.90, 1.0)
		wash.light_energy = 50.0
		wash.spot_range = 50.0
		wash.spot_angle = 70.0
		wash.spot_angle_attenuation = 1.0
		wash.shadow_enabled = false
		get_parent().add_child(wash)
		var end_sign := 1.0 if goal == 0 else -1.0
		# Sit above the goal and aim at the track behind it: the frame, the
		# crossbar, the run-off strip and the lower tier are all inside the cone.
		wash.global_position = Vector3(0.0, 8.0, end_sign * 50.0)
		wash.look_at(Vector3(0.0, 0.0, end_sign * 58.0), Vector3.UP)
		wash.visible = false
		goal_lights.append(wash)

	_apply_lighting()


func _apply_lighting() -> void:
	if sun_light == null or world_environment == null:
		return
	var preset: Dictionary = LIGHTING_PRESETS[lighting_index % LIGHTING_PRESETS.size()]
	var raw_position: Vector3 = preset["sun_pos"]
	var sun_position := Vector3(raw_position.x, raw_position.z, raw_position.y).normalized()
	sun_light.look_at_from_position(sun_position * 100.0, Vector3.ZERO, Vector3.UP)
	sun_light.light_color = preset["sun_color"]
	sun_light.light_energy = preset["sun_energy"]
	sun_light.shadow_enabled = preset["shadows"]
	world_environment.ambient_light_color = preset["ambient_color"]
	world_environment.ambient_light_energy = preset["ambient"]
	world_environment.tonemap_exposure = preset["exposure"]
	world_environment.adjustment_contrast = preset["contrast"]
	world_environment.adjustment_saturation = preset["saturation"]
	world_environment.adjustment_brightness = preset["brightness"]
	world_environment.fog_light_color = preset["fog_color"]
	world_environment.fog_density = preset["fog_density"]
	if sky_material != null:
		sky_material.sky_top_color = preset["sky_top"]
		sky_material.sky_horizon_color = preset["sky_horizon"]
		sky_material.ground_horizon_color = preset["ground_horizon"]
		sky_material.sky_energy_multiplier = preset["sky_energy"]
		sky_material.ground_energy_multiplier = preset["sky_energy"]
		sky_material.sun_angle_max = preset["sun_disk"]
	if fill_light != null:
		var fill_position := Vector3(-sun_position.x, 0.85, -sun_position.z).normalized()
		fill_light.look_at_from_position(fill_position * 100.0, Vector3.ZERO, Vector3.UP)
		fill_light.light_color = preset["fill_color"]
		fill_light.light_energy = preset["fill_energy"]
	var floodlit := bool(preset.get("floodlights", false))
	if floodlights != null:
		floodlights.visible = floodlit
	for flood in flood_lights:
		flood.visible = floodlit
	for lamp in goal_lights:
		lamp.visible = floodlit
	# At night the key sun sits above the roof, so the bowl would throw a huge
	# "night sun" shadow across the pitch. Floodlights would never do that;
	# players, ball and props keep casting their shadows.
	for mesh in _stadium_meshes:
		mesh.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF if floodlit \
			else GeometryInstance3D.SHADOW_CASTING_SETTING_ON
	# The crowd/seat texture is near-black; at night it reads as a void. Lift the
	# albedo instead of adding more lights (the fixtures are already lit).
	for seat in _seat_materials:
		seat.albedo_color = Color(1.2, 1.25, 1.35) if floodlit else Color.WHITE
	var board_emission := 0.22 if floodlit else 0.06
	for mat in _ad_board_materials.values():
		(mat as StandardMaterial3D).emission_energy_multiplier = board_emission
	_refresh_pitch_tint()


# One processed material per matN resource per process: the source glb is a
# single shared resource and every override below is deterministic, so a rematch
# reuses the first match's copy instead of duplicating 31 stadium materials again.
func _stadium_material(source: Material, material_index: int) -> Material:
	var key := source.resource_name
	if _stadium_materials.has(key):
		return _stadium_materials[key]
	var material := source.duplicate() as StandardMaterial3D
	if material == null:
		return null
	if material_index == 0:
		# The flat run-off apron around the pitch: an athletics-track surface
		# instead of the dark green floor.
		material.albedo_color = Color(0.62, 0.30, 0.14)
		material.roughness = 0.92
	elif material_index == 1:
		# The concrete bowl wall is one-sided in the .ase; from inside the bowl
		# its back faces were culled into a black band.
		material.cull_mode = BaseMaterial3D.CULL_DISABLED
	else:
		material.texture_filter = BaseMaterial3D.TEXTURE_FILTER_LINEAR_WITH_MIPMAPS_ANISOTROPIC
		if material_index <= 25:
			material.uv1_scale = Vector3(-1.0, 1.0, 1.0)
			material.uv1_offset = Vector3(1.0, 0.0, 0.0)
			# test.ase stores each ad panel as a coplanar front/back pair;
			# rendering both sides makes the pair z-fight.
			material.cull_mode = BaseMaterial3D.CULL_BACK
			material.albedo_color = Color.WHITE
			material.roughness = 0.72
			material.metallic = 0.0
			material.emission_enabled = true
			material.emission_operator = BaseMaterial3D.EMISSION_OP_MULTIPLY
			material.emission = Color.WHITE
			material.emission_energy_multiplier = 0.06
		else:
			var texture := material.albedo_texture
			if texture is ImageTexture:
				var image := (texture as ImageTexture).get_image()
				if image != null and not image.has_mipmaps():
					image.generate_mipmaps()
					material.albedo_texture = ImageTexture.create_from_image(image)
		if material_index == 30:
			material.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA_SCISSOR
			material.alpha_scissor_threshold = 0.12
		if material_index == 29:
			# The pitch barrier (hekje) is a one-sided wall in the .ase; from
			# inside the bowl its inner face was culled and read as a black void.
			material.cull_mode = BaseMaterial3D.CULL_DISABLED
			# The barrier reads as the athletics-track apron behind the ads.
			material.albedo_color = Color(0.72, 0.33, 0.16)
	_stadium_materials[key] = material
	return material


# The floodlight truss (mat28_metal) runs along the roof rim in four clusters;
# the emissive panels sit just inside each cluster, facing the pitch. Children of
# the imported stadium, so they inherit its raw-space transform.
func _build_floodlights(stadium: Node3D) -> void:
	var group := Node3D.new()
	group.name = "Floodlights"
	stadium.add_child(group)
	var panel := BoxMesh.new()
	panel.size = Vector3(20.0, 0.4, 2.6)
	var material := StandardMaterial3D.new()
	material.resource_name = "FloodlightPanel"
	material.albedo_color = Color(1.0, 0.97, 0.88)
	material.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	material.emission_enabled = true
	material.emission = Color(1.0, 0.95, 0.84)
	material.emission_energy_multiplier = 4.0
	material.cull_mode = BaseMaterial3D.CULL_DISABLED
	for i in FLOODLIGHT_CENTERS.size():
		var fixture := MeshInstance3D.new()
		fixture.name = "Panel%d" % i
		fixture.mesh = panel
		fixture.material_override = material
		fixture.position = FLOODLIGHT_CENTERS[i]
		fixture.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		group.add_child(fixture)
	group.visible = false
	floodlights = group


# Per-chunk merge for the one process-wide pitch mesh: the four gpf_pitch.glb
# chunks and their transforms never change, and the GDScript vertex merge is the
# expensive half of building the surface, so gpf_slice merges one chunk a frame.
func _merge_pitch_chunk(mesh_instance: MeshInstance3D) -> void:
	if mesh_instance == null or mesh_instance.mesh == null:
		return
	var xform := mesh_instance.transform
	for surface in mesh_instance.mesh.get_surface_count():
		var arrays: Array = mesh_instance.mesh.surface_get_arrays(surface)
		var src_vertices: PackedVector3Array = arrays[Mesh.ARRAY_VERTEX]
		var src_normals: PackedVector3Array = arrays[Mesh.ARRAY_NORMAL]
		var src_indices: PackedInt32Array = arrays[Mesh.ARRAY_INDEX]
		var base := _pitch_merge_vertices.size()
		for i in src_vertices.size():
			var position: Vector3 = xform * src_vertices[i]
			_pitch_merge_vertices.append(position)
			var normal_vector := Vector3.UP
			if i < src_normals.size():
				normal_vector = (xform.basis * src_normals[i]).normalized()
			_pitch_merge_normals.append(normal_vector)
			_pitch_merge_uvs.append(Vector2(
				clampf((position.x + 60.0) / 120.0, 0.0, 1.0),
				clampf((40.0 - position.y) / 80.0, 0.0, 1.0)
			))
		if src_indices.is_empty():
			for i in src_vertices.size():
				_pitch_merge_indices.append(base + i)
		else:
			for index in src_indices:
				_pitch_merge_indices.append(base + index)



# Macro maps (albedo/normal/roughness) for the pitch shader. The C++ generator
# seeds its Perlin from the wall clock, so the pattern is fixed once per process
# (a rematch keeps the same grass); F7 is the way to re-roll it. Generating costs
# ~0.6 s of single-threaded pixel work and runs on a worker; the shell awaits
# is_pitch_pending() and calls finish_pitch_maps() (textures are created here,
# on the main thread) before dropping the loader curtain.
func _pitch_map_textures(grass: Image, overlay: Image) -> Dictionary:
	if not _pitch_map_cache.is_empty():
		return _pitch_map_cache
	if _pitch_thread == null:
		_pitch_generated = {}
		_pitch_thread = Thread.new()
		_pitch_thread.start(_generate_pitch_maps.bind(_runtime, grass, overlay))
	return {}


func is_pitch_pending() -> bool:
	return _pitch_thread != null and _pitch_thread.is_alive()


# Main thread: join the generator (a 0.7 s worker, first match only) and queue
# its three 4K/2K maps. step_pitch_map() creates one ImageTexture per frame (the
# mipmap + upload pass is the 75 ms block); apply_pitch_maps() assigns them.
func join_pitch_maps() -> void:
	if _pitch_thread == null:
		return
	_pitch_thread.wait_to_finish()
	_pitch_thread = null
	var generated: Dictionary = _pitch_generated
	_pitch_generated = {}
	_pitch_map_images = generated.get("maps", {})
	_pitch_pending_detail = generated.get("detail", {})
	_pitch_map_queue = ["albedo", "normal", "roughness"]
	_pitch_pending_textures = {}
	_pitch_join_done = true


# Builds one macro-map texture per call; false when none remain.
func step_pitch_map() -> bool:
	if _pitch_map_queue.is_empty():
		return false
	var key: String = _pitch_map_queue.pop_front()
	var image: Image = _pitch_map_images.get(key)
	if image != null:
		# Mipmaps were built on the generator worker; this is only the upload.
		_pitch_pending_textures[key] = ImageTexture.create_from_image(image)
	_pitch_map_images.erase(key)
	return not _pitch_map_queue.is_empty()


func apply_pitch_maps() -> void:
	if not _pitch_join_done:
		return
	_pitch_join_done = false
	if _pitch_pending_textures.is_empty():
		push_warning("GpfRuntime returned no pitch maps")
		return
	_pitch_map_cache = _pitch_pending_textures
	_pitch_pending_textures = {}
	var detail: Dictionary = _pitch_pending_detail
	_pitch_pending_detail = {}
	for material in pitch_materials:
		_assign_pitch_maps(material, _pitch_map_cache)
		_assign_pitch_detail(material, detail)


# One-shot form: headless checks count frames, so they cannot wait on the worker.
func finish_pitch_maps() -> void:
	join_pitch_maps()
	while step_pitch_map():
		pass
	apply_pitch_maps()


func _generate_pitch_maps(runtime: Node, grass: Image, overlay: Image) -> void:
	var maps: Dictionary = runtime.generate_pitch_maps(
		PITCH_TEXTURE_WIDTH, PITCH_TEXTURE_HEIGHT, grass, overlay)
	# The mipmap levels are plain pixel work: the generator worker builds them so
	# the main thread only pays the texture upload (one map per frame).
	for key in ["albedo", "normal", "roughness"]:
		var image: Image = maps.get(key)
		if image != null:
			image.generate_mipmaps()
	_pitch_generated = {
		"maps": maps,
		# The micro-detail maps are GDScript pixel work too (~0.3 s): same worker.
		"detail": pitch_detail_maps(grass),
	}


func _pitch_textures_from_images(generated: Dictionary) -> Dictionary:
	var albedo := generated.get("albedo") as Image
	var normal := generated.get("normal") as Image
	var roughness := generated.get("roughness") as Image
	if albedo == null or albedo.is_empty() or normal == null or roughness == null:
		return {}
	var textures := {}
	for pair in [["albedo", albedo], ["normal", normal], ["roughness", roughness]]:
		var image: Image = pair[1]
		image.generate_mipmaps()
		textures[pair[0]] = ImageTexture.create_from_image(image)
	return textures


func _assign_pitch_maps(material: ShaderMaterial, maps: Dictionary) -> void:
	if maps.is_empty():
		return
	material.set_shader_parameter("albedo_map", maps["albedo"])
	material.set_shader_parameter("normal_map", maps["normal"])
	material.set_shader_parameter("roughness_map", maps["roughness"])


func _assign_pitch_detail(material: ShaderMaterial, detail: Dictionary) -> void:
	if detail.is_empty():
		return
	# The detail tiles are immutable: build the two textures once per process.
	if _pitch_detail_textures.is_empty():
		_pitch_detail_textures["albedo"] = ImageTexture.create_from_image(detail["albedo"])
		_pitch_detail_textures["normal"] = ImageTexture.create_from_image(detail["normal"])
	material.set_shader_parameter("detail_albedo", _pitch_detail_textures["albedo"])
	material.set_shader_parameter("detail_normal", _pitch_detail_textures["normal"])
	material.set_shader_parameter("detail_meters", PITCH_DETAIL_METERS)
	material.set_shader_parameter("detail_strength", PITCH_DETAIL_STRENGTH)



func _pitch_source_image(path: String) -> Image:
	# The hub pre-loads both textures on its worker; get_image() is a main-thread
	# call but it is free once the texture resource is in the cache.
	join_pitch_texture_warm()
	if _pitch_sources.has(path):
		return _pitch_sources[path]
	var texture := load(path) as Texture2D
	if texture == null:
		return null
	var image := texture.get_image()
	if image == null:
		return null
	if image.get_format() != Image.FORMAT_RGBA8:
		image.convert(Image.FORMAT_RGBA8)
	_pitch_sources[path] = image
	return image


# The two source textures take ~25 ms each to load (~3.7 MB of PNG). The hub
# starts this on a worker after its entry fade; the match joins it on first use.
# get_image() itself stays on the main thread (it must); it is ~0 ms then.
static func start_pitch_texture_warm() -> void:
	if _pitch_texture_thread != null:
		return
	if _pitch_texture_refs.has(PITCH_GRASS_TEXTURE) \
			and _pitch_texture_refs.has(PITCH_OVERLAY_TEXTURE):
		return
	_pitch_texture_thread = Thread.new()
	_pitch_texture_thread.start(_warm_pitch_textures)


static func join_pitch_texture_warm() -> void:
	if _pitch_texture_thread == null:
		return
	_pitch_texture_thread.wait_to_finish()
	_pitch_texture_thread = null


static func _warm_pitch_textures() -> void:
	for path in [PITCH_GRASS_TEXTURE, PITCH_OVERLAY_TEXTURE]:
		if _pitch_texture_refs.has(path):
			continue
		var texture := load(path) as Texture2D
		if texture != null:
			_pitch_texture_refs[path] = texture


# Micro-detail for the pitch plane, built from the same seamless grass tile:
# the tile itself (the shader blends it in) plus a tangent-space normal from its
# luminance (central differences, wrapped so the normal tiles seamlessly too).
# Cached for the process; the source tile never changes.
static func pitch_detail_maps(grass: Image) -> Dictionary:
	if not _pitch_detail_cache.is_empty():
		return _pitch_detail_cache
	var size := PITCH_DETAIL_SIZE
	var tile := grass.duplicate() as Image
	tile.convert(Image.FORMAT_RGBA8)
	tile.resize(size, size, Image.INTERPOLATE_LANCZOS)
	var texels := tile.get_data()
	var height := PackedFloat32Array()
	height.resize(size * size)
	for i in size * size:
		height[i] = texels[i * 4] * 0.299 + texels[i * 4 + 1] * 0.587 + texels[i * 4 + 2] * 0.114
	var normal_bytes := PackedByteArray()
	normal_bytes.resize(size * size * 4)
	var flat := 255.0 / PITCH_DETAIL_NORMAL_STRENGTH
	for y in size:
		var up := ((y + size - 1) % size) * size
		var down := ((y + 1) % size) * size
		var row := y * size
		for x in size:
			var left := (x + size - 1) % size
			var right := (x + 1) % size
			var n := Vector3(
				-(height[row + right] - height[row + left]) * 0.5,
				-(height[down + x] - height[up + x]) * 0.5,
				flat
			).normalized()
			var i := (row + x) * 4
			normal_bytes[i] = int((n.x * 0.5 + 0.5) * 255.0)
			normal_bytes[i + 1] = int((n.y * 0.5 + 0.5) * 255.0)
			normal_bytes[i + 2] = int((n.z * 0.5 + 0.5) * 255.0)
			normal_bytes[i + 3] = 255
	var detail_albedo := Image.create_from_data(size, size, false, Image.FORMAT_RGBA8, texels)
	var detail_normal := Image.create_from_data(size, size, false, Image.FORMAT_RGBA8, normal_bytes)
	for image in [detail_albedo, detail_normal]:
		image.generate_mipmaps()
	_pitch_detail_cache = {"albedo": detail_albedo, "normal": detail_normal}
	return _pitch_detail_cache


# Debug key F7: re-roll the mottling and the mow pattern without a new match.
# The generator takes ~0.6 s, so this is a deliberate one-frame hitch.
func regenerate_pitch() -> void:
	if _pitch_grass == null or _pitch_overlay == null or pitch_materials.is_empty():
		return
	var started := Time.get_ticks_msec()
	_pitch_map_cache.clear()
	var textures := _pitch_textures_from_images(_runtime.generate_pitch_maps(
		PITCH_TEXTURE_WIDTH, PITCH_TEXTURE_HEIGHT, _pitch_grass, _pitch_overlay))
	if textures.is_empty():
		return
	_pitch_map_cache = textures
	for material in pitch_materials:
		_assign_pitch_maps(material, textures)
	print("pitch regenerated in ", Time.get_ticks_msec() - started, " ms")


func _exit_tree() -> void:
	AdBoards.cancel(self)
	# Never leave a worker dangling when the scene goes away.
	if _pitch_thread != null:
		_pitch_thread.wait_to_finish()
		_pitch_thread = null
	join_pitch_texture_warm()


func refresh_ad_boards() -> void:
	_request_ad_boards_for_locale(_active_locale())


func _active_locale() -> String:
	var ui_locale := get_node_or_null("/root/UiLocale")
	if ui_locale != null and ui_locale.has_method("current"):
		return str(ui_locale.call("current"))
	return LocaleRegistry.DEFAULT_ID


func _request_ad_boards_for_locale(lang_id: String) -> void:
	_ad_board_locale = lang_id
	_ad_board_textures = AdBoards.request_textures(lang_id, _on_ad_boards_baked, self)
	_apply_all_ad_boards()


func _on_ad_boards_baked(textures: Array[ImageTexture], lang_id: String) -> void:
	if lang_id != _ad_board_locale or textures.is_empty():
		return
	_ad_board_textures = textures
	_apply_all_ad_boards()


func _apply_all_ad_boards() -> void:
	for mat_index in _ad_board_materials.keys():
		_apply_ad_board_material(_ad_board_materials[mat_index] as StandardMaterial3D, int(mat_index))


func _apply_ad_board_material(material: StandardMaterial3D, material_index: int) -> void:
	if material == null or _ad_board_textures.is_empty():
		return
	var variant := AdBoards.variant_for_material(material_index)
	var tex: ImageTexture = _ad_board_textures[variant % _ad_board_textures.size()]
	material.albedo_texture = tex
	material.emission_texture = tex
	var preset: Dictionary = LIGHTING_PRESETS[lighting_index % LIGHTING_PRESETS.size()]
	material.emission_energy_multiplier = 0.22 if bool(preset.get("floodlights", false)) else 0.06


func _refresh_pitch_tint() -> void:
	var colors: Dictionary = PITCH_THEMES.get(pitch_theme, PITCH_THEMES["dry"])
	var preset: Dictionary = LIGHTING_PRESETS[lighting_index % LIGHTING_PRESETS.size()]
	var tint: Color = preset.get("pitch_tint", Color.WHITE)
	for material in pitch_materials:
		material.set_shader_parameter("pitch_tint", Color(
			colors["albedo"].r * tint.r,
			colors["albedo"].g * tint.g,
			colors["albedo"].b * tint.b,
			colors["albedo"].a
		))
		material.set_shader_parameter("pitch_roughness", colors["roughness"])
		material.set_shader_parameter("pitch_normal_strength",
			float(preset.get("pitch_normal_strength", 1.0)))
