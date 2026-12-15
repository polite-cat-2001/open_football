class_name KitCarousel3D
extends Control
# Circular 3D jersey carousel for KitPanel. All kits for the team live on a
# horizontal 3D ring inside a single SubViewport and revolve smoothly around
# the circle when the selection changes. When idle, the SubViewport freezes
# (UPDATE_DISABLED) so resting cost is zero.

const VIEWPORT_SIZE := Vector2i(740, 392)
const RENDER_FRAMES := 3

# Horizontal ring geometry in 3D space (ring center at origin, front at +Z).
const RING_RADIUS_X := 0.82
const RING_RADIUS_Z := 1.08
const BACK_Y_DROP := 0.035

# Scale & depth shading across the ring (front_factor: 1.0 front, 0.0 back).
const FRONT_SCALE := 1.04
const BACK_SCALE := 0.72
const SIDE_YAW_DEG := 14.0
const FRONT_SHADE := 1.0
const BACK_SHADE := 0.56
const FRONT_INNER_SHADE := 0.38
const BACK_INNER_SHADE := 0.20

# Critically damped spring for smooth circular rotation (~0.32 s settle,
# preserves angular momentum across rapid repeated Left/Right taps).
const SPRING_OMEGA := 17.5
const SETTLE_POS_EPS := 0.0015
const SETTLE_VEL_EPS := 0.01

var _viewport: SubViewport
var _texture_rect: TextureRect
var _ring_root: Node3D
var _slots: Array[Dictionary] = []

var _kits: Array = []
var _kits_signature := ""
var _kit_index := 0
var _slot_count := 0
var _carousel_pos := 0.0
var _target_pos := 0.0
var _carousel_vel := 0.0

var _built := false
var _animating := false
var _render_frames := 0


func _ready() -> void:
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	_ensure_built()
	if not _kits.is_empty():
		_rebuild_slots()
		_update_slot_transforms()
		_request_frames(RENDER_FRAMES)
	resized.connect(_layout)
	_layout()


func _process(delta: float) -> void:
	if _animating:
		var dt := clampf(delta, 0.0, 0.05)
		var x := _carousel_pos - _target_pos
		var exp_term := exp(-SPRING_OMEGA * dt)
		var new_x := (x + (_carousel_vel + SPRING_OMEGA * x) * dt) * exp_term
		_carousel_vel = (_carousel_vel - (_carousel_vel + SPRING_OMEGA * x) * SPRING_OMEGA * dt) * exp_term
		_carousel_pos = _target_pos + new_x
		if absf(new_x) <= SETTLE_POS_EPS and absf(_carousel_vel) <= SETTLE_VEL_EPS:
			_carousel_pos = _target_pos
			_carousel_vel = 0.0
			_animating = false
			_normalize_phase()
			_render_frames = maxi(_render_frames, 2)
		_update_slot_transforms()
		if _viewport != null and _viewport.render_target_update_mode != SubViewport.UPDATE_ALWAYS:
			_viewport.render_target_update_mode = SubViewport.UPDATE_ALWAYS
		return

	if _render_frames <= 0 or _viewport == null:
		return
	if _viewport.render_target_update_mode != SubViewport.UPDATE_ALWAYS:
		_viewport.render_target_update_mode = SubViewport.UPDATE_ALWAYS
	_render_frames -= 1
	if _render_frames == 0:
		_viewport.render_target_update_mode = SubViewport.UPDATE_DISABLED


func set_kits(kits: Array, index: int, move_delta := 0, animate := true) -> void:
	var safe_kits: Array = kits if kits is Array else []
	var clamped_index := clampi(index, 0, maxi(0, safe_kits.size() - 1))
	var signature := _signature_for(safe_kits)
	var same_kits := signature == _kits_signature and not _kits.is_empty()

	if same_kits:
		var prev_index := _kit_index
		_kit_index = clamped_index
		if prev_index == clamped_index:
			return
		var step := _resolve_step(prev_index, clamped_index, safe_kits.size(), move_delta)
		if animate and _slot_count > 1 and DisplayServer.get_name() != "headless":
			_target_pos += float(step)
			_animating = true
			if _viewport != null:
				_viewport.render_target_update_mode = SubViewport.UPDATE_ALWAYS
		else:
			_target_pos += float(step)
			_carousel_pos = _target_pos
			_carousel_vel = 0.0
			_animating = false
			_normalize_phase()
			_update_slot_transforms()
			_request_frames(RENDER_FRAMES)
		return

	_kits = safe_kits.duplicate(true)
	_kits_signature = signature
	_kit_index = clamped_index
	_slot_count = _display_slot_count(_kits.size())
	_carousel_pos = float(_kit_index)
	_target_pos = float(_kit_index)
	_carousel_vel = 0.0
	_animating = false
	if _built:
		_rebuild_slots()
		_update_slot_transforms()
		_request_frames(RENDER_FRAMES)


func current_kit_index() -> int:
	return _kit_index


func current_carousel_position() -> float:
	return _carousel_pos


func target_carousel_position() -> float:
	return _target_pos


func is_animating() -> bool:
	return _animating


func slot_count() -> int:
	return _slot_count


# Useful for visual inspection scripts to freeze the ring at an arbitrary
# fractional position (e.g. 0.5 midway between kit 0 and kit 1).
func set_preview_phase(phase: float) -> void:
	_carousel_pos = phase
	_target_pos = phase
	_carousel_vel = 0.0
	_animating = false
	_update_slot_transforms()
	_request_frames(RENDER_FRAMES)


func _ensure_built() -> void:
	if _built:
		return
	_built = true
	if DisplayServer.get_name() == "headless":
		return
	if KitShirt3D.shirt_scene() == null:
		return

	_viewport = SubViewport.new()
	_viewport.name = "CarouselViewport"
	_viewport.size = VIEWPORT_SIZE
	_viewport.transparent_bg = true
	_viewport.own_world_3d = true
	_viewport.msaa_3d = Viewport.MSAA_4X
	_viewport.positional_shadow_atlas_size = 0
	_viewport.render_target_update_mode = SubViewport.UPDATE_DISABLED
	add_child(_viewport)

	_build_stage(_viewport)

	_ring_root = Node3D.new()
	_ring_root.name = "RingRoot"
	_viewport.add_child(_ring_root)

	_texture_rect = TextureRect.new()
	_texture_rect.name = "CarouselTexture"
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

	# Studio 3-point rig matching KitShirt3D: side-elevated key with self-shadowing
	# sculpts folds and collar depth; cool rim separates dark kits from dark cards.
	var key := DirectionalLight3D.new()
	key.name = "KeyLight"
	key.rotation_degrees = Vector3(-32.0, -52.0, 0.0)
	key.light_color = Color(1.0, 0.97, 0.93)
	key.light_energy = 1.15
	key.shadow_enabled = true
	key.shadow_blur = 2.0
	key.shadow_bias = 0.008
	key.shadow_normal_bias = 0.35
	key.directional_shadow_mode = DirectionalLight3D.SHADOW_ORTHOGONAL
	key.directional_shadow_max_distance = 7.0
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

	# Straight-on camera with gentle elevation: at front of the ring (z = +RING_RADIUS_Z)
	# distance matches the hero showcase (~1.72 m), while side shirts sit naturally
	# further back on the circle and the opposite shirt tucks neatly behind the hero.
	var camera := Camera3D.new()
	camera.name = "Camera"
	camera.position = Vector3(0.0, 0.30, 3.05)
	camera.fov = 27.5
	camera.near = 0.1
	camera.far = 12.0
	camera.current = true
	viewport.add_child(camera)
	camera.look_at(Vector3(0.0, -0.02, RING_RADIUS_Z * 0.22), Vector3.UP)


func _rebuild_slots() -> void:
	if _ring_root == null:
		return
	for slot in _slots:
		var node: Node3D = slot.get("node")
		if node != null and is_instance_valid(node):
			_ring_root.remove_child(node)
			node.queue_free()
	_slots.clear()

	var source := KitShirt3D.shirt_scene()
	if source == null or _kits.is_empty():
		return

	for i in _slot_count:
		var kit: Dictionary = _kits[i % _kits.size()]
		var holder := Node3D.new()
		holder.name = "KitSlot%d" % i
		var shirt := source.instantiate() as Node3D
		if shirt == null:
			holder.queue_free()
			continue
		shirt.name = "ShowcaseShirt"
		for mesh in shirt.find_children("*", "MeshInstance3D", true, false):
			var mi := mesh as MeshInstance3D
			if mi != null:
				mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_ON
		holder.add_child(shirt)
		_ring_root.add_child(holder)
		KitTexture.apply_to_body(shirt, kit)
		var materials := _collect_shirt_materials(shirt)
		_slots.append({
			"node": holder,
			"outer": materials["outer"],
			"inner": materials["inner"],
		})


func _collect_shirt_materials(shirt: Node3D) -> Dictionary:
	var outer: Array[ShaderMaterial] = []
	var inner: Array[ShaderMaterial] = []
	for child in shirt.find_children("*", "MeshInstance3D", true, false):
		var mi := child as MeshInstance3D
		if mi == null or mi.mesh == null:
			continue
		for surface in mi.mesh.get_surface_count():
			var mat := mi.get_surface_override_material(surface) as ShaderMaterial
			if mat == null:
				continue
			var source := mi.mesh.surface_get_material(surface)
			var mat_name := source.resource_name.to_lower() if source != null else ""
			if mat_name.contains("kit_inner"):
				inner.append(mat)
			elif mat_name.contains("kit"):
				outer.append(mat)
	return {"outer": outer, "inner": inner}


func _update_slot_transforms() -> void:
	if _slots.is_empty():
		return
	var count := _slots.size()
	if count == 1:
		var single: Node3D = _slots[0]["node"]
		single.position = Vector3(0.0, 0.0, RING_RADIUS_Z)
		single.rotation = Vector3.ZERO
		single.scale = Vector3.ONE * FRONT_SCALE
		_apply_slot_shade(_slots[0], 1.0)
		return

	var step_angle := TAU / float(count)
	for i in count:
		var slot: Dictionary = _slots[i]
		var node: Node3D = slot["node"]
		var theta := (float(i) - _carousel_pos) * step_angle
		var s := sin(theta)
		var c := cos(theta)
		var front_factor := clampf((c + 1.0) * 0.5, 0.0, 1.0)
		var smooth_front := front_factor * front_factor * (3.0 - 2.0 * front_factor)

		var x := RING_RADIUS_X * s
		var z := RING_RADIUS_Z * c
		var y := -BACK_Y_DROP * (1.0 - smooth_front)
		var scale_value := lerpf(BACK_SCALE, FRONT_SCALE, smooth_front)

		node.position = Vector3(x, y, z)
		node.rotation = Vector3(0.0, -s * deg_to_rad(SIDE_YAW_DEG), 0.0)
		node.scale = Vector3.ONE * scale_value
		_apply_slot_shade(slot, smooth_front)


func _apply_slot_shade(slot: Dictionary, front_factor: float) -> void:
	var outer_shade := lerpf(BACK_SHADE, FRONT_SHADE, front_factor)
	var inner_shade := lerpf(BACK_INNER_SHADE, FRONT_INNER_SHADE, front_factor)
	for mat in slot["outer"]:
		(mat as ShaderMaterial).set_shader_parameter("shade_multiplier", outer_shade)
	for mat in slot["inner"]:
		(mat as ShaderMaterial).set_shader_parameter("shade_multiplier", inner_shade)


func _normalize_phase() -> void:
	if _slot_count <= 0:
		return
	var wraps := floorf(_target_pos / float(_slot_count))
	if wraps != 0.0:
		var offset := wraps * float(_slot_count)
		_target_pos -= offset
		_carousel_pos -= offset


func _request_frames(count: int) -> void:
	if _viewport == null:
		return
	_render_frames = maxi(_render_frames, count)
	_viewport.render_target_update_mode = SubViewport.UPDATE_ALWAYS


func _layout() -> void:
	if _texture_rect != null:
		_texture_rect.position = Vector2.ZERO
		_texture_rect.size = size


static func _display_slot_count(kit_count: int) -> int:
	if kit_count == 2:
		# Mirror 2-kit teams into 4 alternating slots [A, B, A, B] so both
		# left and right neighbors remain visible at rest and orbit symmetrically.
		return 4
	return kit_count


static func _resolve_step(prev_index: int, next_index: int, count: int, move_delta: int) -> int:
	if count <= 1:
		return 0
	if move_delta != 0:
		var sign_step := 1 if move_delta > 0 else -1
		if posmod(prev_index + sign_step, count) == next_index:
			return sign_step
	var forward := posmod(next_index - prev_index, count)
	var backward := forward - count
	return forward if forward <= absi(backward) else backward


static func _signature_for(kits: Array) -> String:
	var parts := PackedStringArray()
	for entry in kits:
		if not (entry is Dictionary):
			parts.append("")
			continue
		var kit: Dictionary = entry
		parts.append("%s|%s|%s|%s|%s|%s" % [
			str(kit.get("id", "")),
			str(kit.get("shirt", "")),
			str(kit.get("shorts", "")),
			str(kit.get("socks", "")),
			str(kit.get("pattern", "")),
			str(kit.get("pattern_color", "")),
		])
	return ";".join(parts)
