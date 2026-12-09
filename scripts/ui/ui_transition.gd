extends Node

# Shell screen transition (autoload). A scene that is already in memory
# crossfades with the old one over their shared static stage (0.20 s); only a
# scene that must load on the main thread falls back to fade-out / swap /
# fade-in. The animated node is the current screen's "ui_transition_target"
# member (falls back to the scene root). In headless the swap is instant so
# existing tests keep their synchronous scene-change expectations.

const OUT_TIME := 0.15
const IN_TIME := 0.24
# The loader curtain (UiConnecting) takes 0.15 s to cover the screen, so the
# hub content must be gone by then: same out-time keeps the match start hidden.
const LOAD_OUT_TIME := 0.15
const LOAD_IN_TIME := 0.18
const CROSS_TIME := 0.20
# The incoming sound waits for the content to actually appear; both signals in
# the same frame made UiSfx play close and open on top of each other.
const IN_STAGGER := 0.4
const SCALE_FROM := 0.96
const CROSS_SCALE_FROM := 0.98
const TARGET_GROUP := &"ui_transition_target"

signal out_started
signal in_started

var instant := false
var _busy := false


func _ready() -> void:
	process_mode = Node.PROCESS_MODE_ALWAYS
	instant = DisplayServer.get_name() == "headless"


func is_busy() -> bool:
	return _busy


func change_scene(path: String) -> void:
	_run_change(path, null)


# Swap into a scene whose own start-up blocks the main thread (a match builds the
# runtime for ~2 s): raise the black loader curtain first, so the player sees a
# loader instead of a frozen screen. The incoming scene closes the curtain itself.
func change_scene_loading(path: String, text := "LOADING") -> void:
	var connecting := get_tree().root.get_node_or_null("UiConnecting")
	if connecting != null:
		connecting.call("open", Callable(), text)
	change_scene(path)


func change_scene_packed(packed: PackedScene) -> void:
	_run_change("", packed)


func change_content(target: Control, swap: Callable) -> void:
	await _run_content_change(target, swap)


# Overlay open/close (e.g. the in-match pause): the same fade/scale as shell
# screens, without swapping scenes. In headless both are instant.
func show_target(target: Control) -> void:
	if target == null:
		return
	_busy = true
	if instant:
		target.modulate.a = 1.0
		target.scale = Vector2.ONE
		_busy = false
		return
	target.modulate.a = 0.0
	target.scale = Vector2.ONE * SCALE_FROM
	target.pivot_offset = target.size * 0.5
	await _animate_in(target)
	_busy = false


func hide_target(target: Control, done: Callable) -> void:
	_busy = true
	if instant or target == null:
		done.call()
		_busy = false
		return
	await _animate_out(target)
	done.call()
	_busy = false


func _run_content_change(target: Control, swap: Callable) -> void:
	if _busy:
		return
	_busy = true

	if instant:
		swap.call()
		_busy = false
		return

	await _animate_out(target)
	swap.call()
	await get_tree().process_frame
	target.modulate.a = 0.0
	target.scale = Vector2.ONE * SCALE_FROM
	target.pivot_offset = target.size * 0.5
	await _animate_in(target)
	_busy = false


func _run_change(path: String, packed: PackedScene) -> void:
	if _busy:
		return
	_busy = true

	if instant:
		_swap(path, packed)
		_busy = false
		return

	# A scene already in memory can be shown immediately, so the old screen never
	# has to fade to nothing first: both panels crossfade over the shared stage.
	var scene := _ready_scene(path, packed)
	var crossfaded := false
	if scene != null:
		crossfaded = await _crossfade(scene)
	if crossfaded:
		_busy = false
		return

	# A synchronous load cannot overlap anything: fade the old content out first
	# so the player watches the stage instead of a frozen screen while it loads.
	var target := _current_target()
	if target != null:
		await _animate_out(target, LOAD_OUT_TIME)

	var next := await _swap_overlap(path, packed, scene)
	if next != null:
		await _animate_in(next, LOAD_IN_TIME)
	_busy = false


# The scene a windowed change can use without a blocking load, or null. A
# finished threaded prefetch is consumed here: `load()` would return the same
# instance but leave the task at THREAD_LOAD_LOADED forever, and the
# prefetching screen deliberately does not consume it behind a scene swap.
func _ready_scene(path: String, packed: PackedScene) -> PackedScene:
	if packed != null:
		return packed
	if ResourceLoader.load_threaded_get_status(path) == ResourceLoader.THREAD_LOAD_LOADED:
		return ResourceLoader.load_threaded_get(path) as PackedScene
	if ResourceLoader.has_cached(path):
		return load(path) as PackedScene
	return null


func _swap(path: String, packed: PackedScene) -> void:
	var error := ERR_CANT_OPEN
	if packed != null:
		error = get_tree().change_scene_to_packed(packed)
	else:
		error = get_tree().change_scene_to_file(path)
	if error != OK:
		push_error("UiTransition: cannot change scene: " + str(error))


# Windowed scene change: add the next scene above the old one, let it render one
# frame, then free the old scene. Without the overlap the viewport shows one
# clear-colour frame between freeing the old scene and drawing the new one.
func _swap_overlap(path: String, packed: PackedScene,
		prefetched: PackedScene = null) -> Control:
	var scene := packed
	if scene == null:
		scene = prefetched
	if scene == null:
		# A hub may already be loading the scene in the background
		# (ResourceLoader.load_threaded_request); take that result instead of
		# loading it again on this thread. load_threaded_get blocks until done.
		if ResourceLoader.load_threaded_get_status(path) != ResourceLoader.THREAD_LOAD_INVALID_RESOURCE:
			scene = ResourceLoader.load_threaded_get(path) as PackedScene
		else:
			scene = load(path) as PackedScene
	if scene == null:
		push_error("UiTransition: cannot load scene: " + path)
		return null
	var old := get_tree().current_scene
	var next := scene.instantiate()
	var target := _find_target(next)
	if target == null:
		# The next screen has no explicit transition target: keep the old cut
		# (it now happens on the stage-coloured clear frame, not grey).
		next.free()
		_swap("", scene)
		return null
	get_tree().root.add_child(next)
	get_tree().current_scene = next
	target.modulate.a = 0.0
	target.scale = Vector2.ONE * SCALE_FROM
	target.pivot_offset = target.size * 0.5
	if old != null:
		old.process_mode = Node.PROCESS_MODE_DISABLED
	await get_tree().process_frame
	if old != null:
		old.queue_free()
	return target


# Windowed crossfade: both screens are already in memory and share the static
# stage, so the next scene is added above the old one with its stage hidden —
# the old identical stage shows through while the panels tween. Every node in
# the transition group fades; only the primary one also scales. Returns false
# without touching the tree when that is not possible, so the caller can fall
# back to the sequential cut. Old scene is process-disabled while visible and
# freed exactly once.
func _crossfade(scene: PackedScene) -> bool:
	var old := get_tree().current_scene
	if old == null:
		return false
	var old_targets := _scene_targets(old)
	# Fading the scene root would fade its stage too, leaving the clear colour.
	if old_targets.is_empty() or old_targets[0] == old:
		return false
	var old_stage := _find_stage(old)
	if old_stage == null:
		return false

	var next := scene.instantiate()
	if next == null:
		return false
	var next_targets := _scene_targets(next)
	var next_stage := _find_stage(next)
	if next_targets.is_empty() or next_targets[0] == next or next_stage == null:
		next.free()
		return false

	get_tree().root.add_child(next)
	get_tree().current_scene = next
	old.process_mode = Node.PROCESS_MODE_DISABLED
	next_stage.visible = false

	var old_primary: Control = old_targets[0]
	var next_primary: Control = next_targets[0]
	old_primary.pivot_offset = old_primary.size * 0.5
	next_primary.pivot_offset = next_primary.size * 0.5
	next_primary.modulate.a = 0.0
	next_primary.scale = Vector2.ONE * CROSS_SCALE_FROM
	for index in range(1, next_targets.size()):
		next_targets[index].modulate.a = 0.0

	out_started.emit()

	var tween := create_tween().set_parallel(true)
	tween.tween_property(old_primary, "modulate:a", 0.0, CROSS_TIME) \
		.set_trans(Tween.TRANS_QUAD).set_ease(Tween.EASE_IN)
	tween.tween_property(old_primary, "scale", Vector2.ONE * CROSS_SCALE_FROM, CROSS_TIME) \
		.set_trans(Tween.TRANS_QUAD).set_ease(Tween.EASE_IN)
	tween.tween_property(next_primary, "modulate:a", 1.0, CROSS_TIME) \
		.set_trans(Tween.TRANS_CUBIC).set_ease(Tween.EASE_OUT)
	tween.tween_property(next_primary, "scale", Vector2.ONE, CROSS_TIME) \
		.set_trans(Tween.TRANS_CUBIC).set_ease(Tween.EASE_OUT)
	# Extra targets have no shared backdrop of their own, so they only fade:
	# scaling them independently would tear the layout.
	for index in range(1, old_targets.size()):
		tween.tween_property(old_targets[index], "modulate:a", 0.0, CROSS_TIME) \
			.set_trans(Tween.TRANS_QUAD).set_ease(Tween.EASE_IN)
	for index in range(1, next_targets.size()):
		tween.tween_property(next_targets[index], "modulate:a", 1.0, CROSS_TIME) \
			.set_trans(Tween.TRANS_CUBIC).set_ease(Tween.EASE_OUT)
	tween.tween_callback(_emit_in_started).set_delay(CROSS_TIME * IN_STAGGER)
	await tween.finished

	if is_instance_valid(next_stage):
		next_stage.visible = true
	if is_instance_valid(old):
		old.queue_free()
		# Its handlers stay connected until the queued delete runs at the end of
		# this frame, so busy must outlive it (no stray UiNav highlight).
		await get_tree().process_frame
	return true


func _emit_in_started() -> void:
	in_started.emit()


func _scene_targets(scene: Node) -> Array[Control]:
	var found: Array[Control] = []
	_collect_targets(scene, found)
	return found


func _collect_targets(node: Node, found: Array[Control]) -> void:
	if node is Control and node.is_in_group(TARGET_GROUP):
		found.append(node)
	for child in node.get_children():
		_collect_targets(child, found)


func _find_target(scene: Node) -> Control:
	if scene.is_in_group(TARGET_GROUP):
		return scene as Control
	for child in scene.get_children():
		var found := _find_target(child)
		if found != null:
			return found
	return null


# The shell stage is the screen's opaque backdrop, outside the transition target
# (sometimes nested in a shared view, e.g. TeamSelectView/Stage).
func _find_stage(scene: Node) -> CanvasItem:
	if scene is UiStage:
		return scene as CanvasItem
	if scene.name == &"Stage" and scene is CanvasItem:
		return scene as CanvasItem
	for child in scene.get_children():
		var found := _find_stage(child)
		if found != null:
			return found
	return null


func _current_target() -> Control:
	var scene := get_tree().current_scene
	if scene == null:
		return null
	var targets := _scene_targets(scene)
	if not targets.is_empty():
		return targets[0]
	return scene as Control


func _animate_out(target: Control, duration := OUT_TIME) -> void:
	out_started.emit()
	target.pivot_offset = target.size * 0.5
	var tween := create_tween().set_parallel(true)
	tween.tween_property(target, "modulate:a", 0.0, duration) \
		.set_trans(Tween.TRANS_QUAD).set_ease(Tween.EASE_IN)
	tween.tween_property(target, "scale", Vector2.ONE * SCALE_FROM, duration) \
		.set_trans(Tween.TRANS_QUAD).set_ease(Tween.EASE_IN)
	await tween.finished


func _animate_in(target: Control, duration := IN_TIME) -> void:
	in_started.emit()
	var tween := create_tween().set_parallel(true)
	tween.tween_property(target, "modulate:a", 1.0, duration) \
		.set_trans(Tween.TRANS_CUBIC).set_ease(Tween.EASE_OUT)
	tween.tween_property(target, "scale", Vector2.ONE, duration) \
		.set_trans(Tween.TRANS_CUBIC).set_ease(Tween.EASE_OUT)
	await tween.finished
