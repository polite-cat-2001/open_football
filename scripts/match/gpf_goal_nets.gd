class_name GpfGoalNets
extends Node3D
# Goal presentation: the imported white frames (parented to the environment frame) and
# the live net rendered from the original C++ NetSim node positions as a lit,
# textured triangle mesh (the original game's goalnetting material).

const GOALS_SCENE := "res://assets/models/gpf_goals.glb"
const NET_SHADER := "res://shaders/goal_net.gdshader"

var goal_net_meshes: Array[MeshInstance3D] = []
var goal_net_positions_cache: Array = []
var goal_net_material: Material
var _frame_materials: Array[StandardMaterial3D] = []
var _net_uvs := PackedVector2Array()
var _net_indices := PackedInt32Array()
var _net_drawn: Array = []
var _rest_positions: Array = []
var _rest_normals: Array = []
var _net_was_sleeping: Array[bool] = []
# Imported frame meshes, one processed per drawn frame by gpf_slice.
var _frame_meshes: Array = []
var _frame_mesh_index := 0

var _runtime: Node

# Process-wide: the goal-net shader material and the imported frames never
# change between matches.
static var _net_material_cache: ShaderMaterial = null
static var _goals_scene: PackedScene = null


func setup(runtime: Node, environment: Node3D) -> void:
	setup_material(runtime)
	build_frames(environment)


# Staged by gpf_slice: the material and the imported frames each get a drawn
# frame of their own.
func setup_material(runtime: Node) -> void:
	_runtime = runtime
	_build_material()


# One-shot form.
func build_frames(environment: Node3D) -> void:
	begin_frames(environment)
	while build_next_frame():
		pass


func begin_frames(environment: Node3D) -> void:
	if _goals_scene == null:
		_goals_scene = load(GOALS_SCENE) as PackedScene
	if _goals_scene == null:
		push_warning("Could not load " + GOALS_SCENE)
		return
	var frames := _goals_scene.instantiate() as Node3D
	frames.name = "GoalFrames"
	environment.add_child(frames)
	_frame_meshes = frames.find_children("*", "MeshInstance3D", true, false)
	_frame_mesh_index = 0
	for node in _frame_meshes:
		(node as MeshInstance3D).visible = false


func build_next_frame() -> bool:
	if _frame_mesh_index >= _frame_meshes.size():
		return false
	var mesh_instance := _frame_meshes[_frame_mesh_index] as MeshInstance3D
	_frame_mesh_index += 1
	_process_frame_mesh(mesh_instance)
	return _frame_mesh_index < _frame_meshes.size()


func build_dynamic() -> void:
	var topo: Dictionary = _runtime.get_goal_net_topology()
	if topo.is_empty():
		push_warning("GpfRuntime returned no goal-net topology")
		return
	_net_uvs = topo.get("uvs", PackedVector2Array())
	_net_indices = topo.get("indices", PackedInt32Array())
	goal_net_meshes.clear()
	goal_net_positions_cache.clear()
	_net_drawn.clear()
	_rest_positions.clear()
	_rest_normals.clear()
	_net_was_sleeping.clear()
	for goal in 2:
		var net := MeshInstance3D.new()
		net.name = "GoalNet%d" % goal
		net.mesh = ArrayMesh.new()
		net.material_override = goal_net_material
		net.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		add_child(net)
		goal_net_meshes.append(net)
		goal_net_positions_cache.append(PackedVector3Array())
		_net_drawn.append(null)
		_rest_positions.append(PackedVector3Array())
		_rest_normals.append(PackedVector3Array())
		_net_was_sleeping.append(false)
		_redraw(goal)


func update() -> void:
	for goal in goal_net_meshes.size():
		var mesh_data: Dictionary = _runtime.get_goal_net_mesh(goal)
		if mesh_data.is_empty():
			continue
		var sleeping := bool(mesh_data.get("sleeping", false))
		if sleeping and _net_was_sleeping[goal] and not (_rest_positions[goal] as PackedVector3Array).is_empty():
			goal_net_positions_cache[goal] = _rest_positions[goal]
			continue
		var positions: PackedVector3Array = mesh_data.get("positions", PackedVector3Array())
		var normals: PackedVector3Array = mesh_data.get("normals", PackedVector3Array())
		if sleeping:
			_rest_positions[goal] = positions
			_rest_normals[goal] = normals
			goal_net_positions_cache[goal] = _rest_positions[goal]
		else:
			goal_net_positions_cache[goal] = positions
		draw(goal, positions, normals)
		_net_was_sleeping[goal] = sleeping


# The imported frame is white but the floodlights leave its crossbar black from
# some angles; a slight night emission keeps the goal readable.
func set_frame_night(enabled: bool) -> void:
	for material in _frame_materials:
		material.emission_enabled = enabled
		material.emission = Color(0.55, 0.60, 0.70)
		material.emission_energy_multiplier = 0.6


func get_positions() -> Array:
	return goal_net_positions_cache.duplicate()


func apply_positions(positions: Array) -> void:
	for goal in mini(goal_net_meshes.size(), positions.size()):
		var pos: PackedVector3Array = positions[goal]
		_net_was_sleeping[goal] = false
		if goal < _rest_positions.size() and pos == _rest_positions[goal] \
				and not (_rest_normals[goal] as PackedVector3Array).is_empty():
			draw(goal, pos, _rest_normals[goal])
		else:
			draw(goal, pos)


func draw(goal: int, positions: PackedVector3Array,
		normals: PackedVector3Array = PackedVector3Array()) -> void:
	if goal < 0 or goal >= goal_net_meshes.size():
		return
	var net := goal_net_meshes[goal]
	if positions.is_empty():
		net.visible = false
		return
	net.visible = true
	# The cloth only moves while awake; skip redundant GPU uploads.
	if positions == _net_drawn[goal]:
		return
	if positions.size() != _net_uvs.size():
		push_warning("Goal-net vertex count does not match BoxNetSim topology")
		net.visible = false
		return
	var use_normals := normals
	if use_normals.size() != positions.size():
		use_normals = _compute_smooth_normals(positions)
	_net_drawn[goal] = positions
	var arrays := []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = positions
	arrays[Mesh.ARRAY_NORMAL] = use_normals
	arrays[Mesh.ARRAY_TEX_UV] = _net_uvs
	arrays[Mesh.ARRAY_INDEX] = _net_indices
	var mesh := net.mesh as ArrayMesh
	mesh.clear_surfaces()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)


func _compute_smooth_normals(positions: PackedVector3Array) -> PackedVector3Array:
	var count := positions.size()
	var accum := PackedVector3Array()
	accum.resize(count)
	accum.fill(Vector3.ZERO)
	var idx_count := _net_indices.size()
	var t := 0
	while t + 2 < idx_count:
		var a := _net_indices[t]
		var b := _net_indices[t + 1]
		var c := _net_indices[t + 2]
		var fn := (positions[b] - positions[a]).cross(positions[c] - positions[a])
		accum[a] += fn
		accum[b] += fn
		accum[c] += fn
		t += 3
	for i in count:
		var n := accum[i]
		var len_sq := n.length_squared()
		accum[i] = n / sqrt(len_sq) if len_sq > 1e-12 else Vector3.UP
	return accum


func _build_material() -> void:
	if _net_material_cache == null:
		var shader := load(NET_SHADER) as Shader
		if shader == null:
			push_warning("Could not load the goal-net shader")
			return
		_net_material_cache = ShaderMaterial.new()
		_net_material_cache.shader = shader
		_net_material_cache.set_shader_parameter("use_vertex_normal", true)
		_net_material_cache.set_shader_parameter("use_pristine_grid", true)
		_net_material_cache.set_shader_parameter("net_thread", 0.038)
		_net_material_cache.set_shader_parameter("net_uv_scale", 1.0)
		_net_material_cache.set_shader_parameter("net_tint", Color(0.97, 0.985, 1.0, 0.96))
	goal_net_material = _net_material_cache


func _process_frame_mesh(mesh_instance: MeshInstance3D) -> void:
	if mesh_instance == null or mesh_instance.mesh == null:
		return
	var is_frame := false
	for surface in mesh_instance.mesh.get_surface_count():
		var source := mesh_instance.mesh.surface_get_material(surface)
		if source != null and GpfAssets.material_index(source.resource_name) == 0:
			is_frame = true
			break
	# gpf_goals.glb also contains the static net panels; the live net is
	# rendered from the C++ NetSim positions instead.
	mesh_instance.visible = is_frame
	mesh_instance.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_ON if is_frame \
		else GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	if is_frame:
		for surface in mesh_instance.mesh.get_surface_count():
			var source := mesh_instance.mesh.surface_get_material(surface)
			if source == null:
				continue
			var frame_material := source.duplicate() as StandardMaterial3D
			if frame_material != null:
				mesh_instance.set_surface_override_material(surface, frame_material)
				_frame_materials.append(frame_material)


func _redraw(goal: int) -> void:
	var mesh_data: Dictionary = _runtime.get_goal_net_mesh(goal)
	var positions: PackedVector3Array = mesh_data.get("positions", PackedVector3Array())
	var normals: PackedVector3Array = mesh_data.get("normals", PackedVector3Array())
	_rest_positions[goal] = positions
	_rest_normals[goal] = normals
	goal_net_positions_cache[goal] = _rest_positions[goal]
	_net_was_sleeping[goal] = bool(mesh_data.get("sleeping", true))
	draw(goal, positions, normals)
