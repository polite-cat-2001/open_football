class_name KitThumbnail3D
extends Node
# Process-wide lazy 3D jersey thumbnail baker (256x256 RGBA, LRU cache up to 64
# kits). Uses the same gpf_kit_showcase.glb and 3-point studio rig as KitShirt3D
# so every screen (Club Info, Pause Lineup, Shirt Number, Career Squad) shows
# consistent 3D jerseys with custom PNG textures from active patches.
#
# In --headless mode, never creates a SubViewport and returns null immediately
# so callers fall back cleanly to 2D KitArt / silhouette drawing.

const THUMB_SIZE := Vector2i(256, 256)
const RENDER_FRAMES := 3
const MAX_CACHE := 64

static var _host: KitThumbnail3D = null
static var _cache: Dictionary = {}   # kit_key -> ImageTexture
static var _lru: Array[String] = []  # oldest -> newest
static var _queue: Array[Dictionary] = []  # [{key, kit, callbacks: [{cb, owner}]}]
static var _active: Dictionary = {}
static var _frames_left := 0

var _viewport: SubViewport = null
var _shirt: Node3D = null
var _built := false


static func request(kit: Dictionary, callback: Callable, owner: Object = null) -> Texture2D:
	if kit.is_empty():
		return null
	if DisplayServer.get_name() == "headless":
		return null
	var key := KitTexture.key_for(kit)
	if _cache.has(key):
		_touch_lru(key)
		return _cache[key] as Texture2D

	if not _active.is_empty() and str(_active.get("key", "")) == key:
		_append_cb(_active["callbacks"] as Array, callback, owner)
		return null

	for entry in _queue:
		if str((entry as Dictionary).get("key", "")) == key:
			_append_cb((entry as Dictionary)["callbacks"] as Array, callback, owner)
			return null

	var callbacks: Array = []
	_append_cb(callbacks, callback, owner)
	_queue.append({
		"key": key,
		"kit": kit.duplicate(true),
		"callbacks": callbacks,
	})
	_ensure_host()
	return null


static func cancel(owner: Object) -> void:
	if owner == null:
		return
	if not _active.is_empty():
		_strip_owner(_active["callbacks"] as Array, owner)
	var i := _queue.size() - 1
	while i >= 0:
		var entry: Dictionary = _queue[i]
		var cbs: Array = entry["callbacks"]
		_strip_owner(cbs, owner)
		if cbs.is_empty():
			_queue.remove_at(i)
		i -= 1


static func clear_cache() -> void:
	_cache.clear()
	_lru.clear()
	_queue.clear()
	_active = {}
	_frames_left = 0
	if _host != null and is_instance_valid(_host) and _host._viewport != null:
		_host._viewport.render_target_update_mode = SubViewport.UPDATE_DISABLED


static func cache_size() -> int:
	return _cache.size()


static func pending_count() -> int:
	return _queue.size() + (0 if _active.is_empty() else 1)


static func _append_cb(callbacks: Array, cb: Callable, owner: Object) -> void:
	if not cb.is_valid():
		return
	for existing in callbacks:
		if existing["owner"] == owner and existing["cb"] == cb:
			return
	callbacks.append({"cb": cb, "owner": owner})


static func _strip_owner(callbacks: Array, owner: Object) -> void:
	var i := callbacks.size() - 1
	while i >= 0:
		if callbacks[i]["owner"] == owner:
			callbacks.remove_at(i)
		i -= 1


static func _touch_lru(key: String) -> void:
	var idx := _lru.find(key)
	if idx >= 0:
		_lru.remove_at(idx)
	_lru.append(key)


static func _put_cache(key: String, tex: ImageTexture) -> void:
	_cache[key] = tex
	_touch_lru(key)
	while _lru.size() > MAX_CACHE:
		var oldest: String = str(_lru.pop_front())
		_cache.erase(oldest)


static func _ensure_host() -> void:
	if _host != null and is_instance_valid(_host):
		return
	var loop := Engine.get_main_loop()
	if not (loop is SceneTree):
		return
	var tree := loop as SceneTree
	if tree.root == null:
		return
	_host = KitThumbnail3D.new()
	_host.name = "KitThumbnail3DHost"
	_host.process_mode = Node.PROCESS_MODE_ALWAYS
	tree.root.add_child.call_deferred(_host)


func _ready() -> void:
	_ensure_built()


func _exit_tree() -> void:
	if _host == self:
		_host = null


func _ensure_built() -> void:
	if _built:
		return
	_built = true
	if DisplayServer.get_name() == "headless":
		return
	var shirt_scene := KitShirt3D.shirt_scene()
	if shirt_scene == null:
		return

	_viewport = SubViewport.new()
	_viewport.name = "ThumbViewport"
	_viewport.size = THUMB_SIZE
	_viewport.transparent_bg = true
	_viewport.own_world_3d = true
	_viewport.msaa_3d = Viewport.MSAA_4X
	_viewport.positional_shadow_atlas_size = 0
	_viewport.render_target_update_mode = SubViewport.UPDATE_DISABLED
	add_child(_viewport)

	_build_stage(_viewport)

	_shirt = shirt_scene.instantiate() as Node3D
	if _shirt != null:
		_shirt.name = "ThumbShirt"
		for mesh in _shirt.find_children("*", "MeshInstance3D", true, false):
			var mi := mesh as MeshInstance3D
			if mi != null:
				mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_ON
		_viewport.add_child(_shirt)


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

	var camera := Camera3D.new()
	camera.name = "Camera"
	camera.position = Vector3(0.0, 0.25, 1.72)
	camera.fov = 29.0
	camera.near = 0.1
	camera.far = 10.0
	camera.current = true
	viewport.add_child(camera)
	camera.look_at(Vector3(0.0, -0.02, 0.0), Vector3.UP)


func _process(_delta: float) -> void:
	if _viewport == null or _shirt == null:
		return
	if _active.is_empty():
		if _queue.is_empty():
			return
		_active = _queue.pop_front()
		KitTexture.apply_to_body(_shirt, _active["kit"] as Dictionary)
		_shirt.visible = true
		_viewport.render_target_update_mode = SubViewport.UPDATE_ALWAYS
		_frames_left = RENDER_FRAMES
		return

	_frames_left -= 1
	if _frames_left > 0:
		return

	_viewport.render_target_update_mode = SubViewport.UPDATE_DISABLED
	var finished := _active
	_active = {}
	var key := str(finished.get("key", ""))
	var vp_tex := _viewport.get_texture()
	var img := vp_tex.get_image() if vp_tex != null else null
	var baked: ImageTexture = null
	if img != null and not img.is_empty():
		baked = ImageTexture.create_from_image(img)
		_put_cache(key, baked)
	if baked != null:
		for item in finished.get("callbacks", []):
			var cb: Callable = item["cb"]
			var own = item["owner"]
			if cb.is_valid() and (own == null or is_instance_valid(own)):
				cb.call(baked, key)
