extends Node

# Shell screen transition (autoload). A scene that is already in memory
# crossfades with the old one over their shared static stage (0.20 s); only a
# scene that must load on the main thread falls back to fade-out / swap /
# fade-in. The animated node is the current screen's "ui_transition_target"
# member (falls back to the scene root). In headless the swap is instant so
# existing tests keep their synchronous scene-change expectations.

const OUT_TIME := 0.15
const IN_TIME := 0.24
# The loader curtain (UiBusy) takes 0.18 s to cover the screen (UiBusy.FADE_IN).
const LOAD_OUT_TIME := 0.18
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

class _CrossfadeJob extends RefCounted:
	signal finished
	var owner: Node
	var leaving: Control
	var arriving: Control
	var extra_leaving: Array = []
	var extra_leaving_alpha: Array[float] = []
	var extra_arriving: Array = []
	var elapsed := 0.0
	var steps := 0
	var in_emitted := false
	var saved_arr_z := 0
	var raised_arr_z := false
	var done := false


class _SwapJob extends RefCounted:
	var owner: Node
	var leaving: Control
	var arriving: Control
	var elapsed := 0.0
	var steps := 0
	var leaving_hidden := false


class _UpdateJob extends RefCounted:
	var owner: Node
	var target: Control
	var updater: Callable
	var elapsed := 0.0
	var steps := 0
	var updated := false


var instant := false
var _busy := false
var _local_busy := 0
var _active_crossfades: Array[_CrossfadeJob] = []
var _active_swaps: Array[_SwapJob] = []
var _active_updates: Array[_UpdateJob] = []


func _ready() -> void:
	process_mode = Node.PROCESS_MODE_ALWAYS
	instant = DisplayServer.get_name() == "headless"
	set_process(false)


func _process(delta: float) -> void:
	var clamped_delta := maxf(delta, 0.0)
	var ci := 0
	while ci < _active_crossfades.size():
		var job := _active_crossfades[ci]
		# Clamp the first two steps to one 60 Hz frame so a heavy setup/open()
		# frame never makes Godot's recovery delta jump 50-80% across the curve,
		# while still starting on frame 0 with zero dead freeze. Native 60/120/144/240 Hz
		# frames have delta <= cap and advance at exact monitor refresh rate.
		var cap := (1.0 / 60.0) if job.steps < 2 else (1.0 / 30.0)
		job.elapsed += minf(clamped_delta, cap)
		job.steps += 1
		_apply_crossfade_frame(job)
		if job.elapsed >= UiTokens.CROSS_TIME:
			_active_crossfades.remove_at(ci)
			_complete_crossfade(job)
		else:
			ci += 1

	var si := 0
	while si < _active_swaps.size():
		var sjob := _active_swaps[si]
		var scap := (1.0 / 60.0) if sjob.steps < 2 else (1.0 / 30.0)
		sjob.elapsed += minf(clamped_delta, scap)
		sjob.steps += 1
		_apply_swap_frame(sjob)
		if sjob.elapsed >= UiTokens.CROSS_TIME:
			_active_swaps.remove_at(si)
			_complete_swap(sjob)
		else:
			si += 1

	var ui := 0
	while ui < _active_updates.size():
		var ujob := _active_updates[ui]
		var ucap := (1.0 / 60.0) if ujob.steps < 2 else (1.0 / 30.0)
		ujob.elapsed += minf(clamped_delta, ucap)
		ujob.steps += 1
		_apply_update_frame(ujob)
		if ujob.elapsed >= UiTokens.CROSS_TIME:
			_active_updates.remove_at(ui)
			_complete_update(ujob)
		else:
			ui += 1

	if _active_crossfades.is_empty() and _active_swaps.is_empty() and _active_updates.is_empty():
		set_process(false)


func cancel_owner(owner: Node) -> void:
	if owner == null:
		return
	var ci := 0
	while ci < _active_crossfades.size():
		var job := _active_crossfades[ci]
		if job.owner == owner:
			_active_crossfades.remove_at(ci)
			_abort_crossfade(job)
		else:
			ci += 1
	var si := 0
	while si < _active_swaps.size():
		if _active_swaps[si].owner == owner:
			_active_swaps.remove_at(si)
		else:
			si += 1
	var ui := 0
	while ui < _active_updates.size():
		if _active_updates[ui].owner == owner:
			_active_updates.remove_at(ui)
		else:
			ui += 1
	if _active_crossfades.is_empty() and _active_swaps.is_empty() and _active_updates.is_empty():
		set_process(false)


func is_busy() -> bool:
	return _busy or _local_busy > 0


func push_local_busy() -> void:
	_local_busy += 1


func pop_local_busy() -> void:
	_local_busy = maxi(0, _local_busy - 1)


func change_scene(path: String) -> void:
	_run_change(path, null)


func change_scene_when_ready(path: String) -> void:
	_run_change_when_ready(path, false)


func change_scene_loading_when_ready(path: String) -> void:
	_run_change_when_ready(path, true)


func _run_change_when_ready(path: String, loading: bool) -> void:
	if instant or not is_inside_tree():
		if loading:
			change_scene_loading(path)
		else:
			change_scene(path)
		return
	var guard := 0
	while _busy and guard < 180:
		await get_tree().process_frame
		guard += 1
	if loading:
		change_scene_loading(path)
	else:
		change_scene(path)


# Swap into a scene whose own start-up blocks the main thread (a match builds the
# runtime for ~2 s or CareerHub builds its dashboard): raise UiBusy first, so the
# player sees the unified loader instead of a frozen screen. The incoming scene
# closes the &"scene_load" channel itself. Returns false if a transition is busy.
func change_scene_loading(path: String, _legacy_text := "") -> bool:
	if _busy:
		return false
	var busy := get_tree().root.get_node_or_null("UiBusy")
	if busy != null:
		busy.call("begin_named", &"scene_load", -1, Color(-1.0, 0.0, 0.0, 0.0), true, false)
	_run_change(path, null, true)
	return true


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


# Smooth overlapped crossfade between two in-scene Control screens driven by a
# delta-clamped _process clock: starts on frame 0 with zero dead freeze, never
# jumps after a slow setup/open() frame, keeps leaving gentle (QUAD EASE_IN
# 0.16 s) and arriving rich (CUBIC EASE_OUT 0.22 s @ +0.06 s = 0.28 s total),
# so opaque subscreens neither flash dark nor double-expose.
func crossfade_controls(leaving: Control, arriving: Control,
		extra_leaving: Array = [],
		extra_arriving: Array = [],
		on_start: Callable = Callable(),
		owner: Node = null) -> void:
	if instant or not is_inside_tree():
		if on_start.is_valid():
			on_start.call()
		if is_instance_valid(leaving):
			leaving.modulate.a = 0.0
			leaving.scale = Vector2.ONE * UiTokens.CROSS_SCALE_FROM
		for extra in extra_leaving:
			if is_instance_valid(extra):
				extra.modulate.a = 0.0
		if is_instance_valid(arriving):
			arriving.modulate.a = 1.0
			arriving.scale = Vector2.ONE
		for extra in extra_arriving:
			if is_instance_valid(extra):
				extra.modulate.a = 1.0
		return
	if owner != null:
		var ci := 0
		while ci < _active_crossfades.size():
			if _active_crossfades[ci].owner == owner:
				var prev := _active_crossfades[ci]
				_active_crossfades.remove_at(ci)
				_abort_crossfade(prev)
			else:
				ci += 1
	var job := _CrossfadeJob.new()
	job.owner = owner
	job.leaving = leaving
	job.arriving = arriving
	job.extra_leaving = extra_leaving
	for extra in extra_leaving:
		job.extra_leaving_alpha.append(extra.modulate.a if is_instance_valid(extra) else 1.0)
	job.extra_arriving = extra_arriving
	if is_instance_valid(leaving):
		leaving.pivot_offset = leaving.size * 0.5
		leaving.modulate.a = 1.0
		leaving.scale = Vector2.ONE
	if is_instance_valid(arriving):
		arriving.pivot_offset = arriving.size * 0.5
		arriving.modulate.a = 0.0
		arriving.scale = Vector2.ONE * UiTokens.CROSS_SCALE_FROM
	for extra in extra_arriving:
		if is_instance_valid(extra):
			extra.modulate.a = 0.0
	if is_instance_valid(arriving) and is_instance_valid(leaving) \
			and arriving.get_parent() == leaving.get_parent():
		job.saved_arr_z = arriving.z_index
		# Must exceed leaving.z_index + BentoTile child relative z_index (up to +3).
		arriving.z_index = maxi(arriving.z_index, leaving.z_index + 10)
		job.raised_arr_z = true
	push_local_busy()
	out_started.emit()
	if on_start.is_valid():
		on_start.call()
	_active_crossfades.append(job)
	set_process(true)
	await job.finished


# Delta-clamped header strip swap (e.g. TabBar <-> Breadcrumb) locked to the
# same 0.28 s clock as crossfade_controls without overlapping two text rows.
func fade_swap_controls(leaving: Control, arriving: Control, owner: Node = null) -> void:
	if owner != null:
		var si := 0
		while si < _active_swaps.size():
			if _active_swaps[si].owner == owner:
				_active_swaps.remove_at(si)
			else:
				si += 1
	if instant or not is_inside_tree():
		if is_instance_valid(leaving):
			leaving.visible = false
			leaving.modulate.a = 1.0
		if is_instance_valid(arriving):
			arriving.visible = true
			arriving.modulate.a = 1.0
		return
	if is_instance_valid(arriving):
		arriving.visible = true
		arriving.modulate.a = 0.0
	var sjob := _SwapJob.new()
	sjob.owner = owner
	sjob.leaving = leaving
	sjob.arriving = arriving
	_active_swaps.append(sjob)
	set_process(true)


# Delta-clamped midpoint content refresh (e.g. Hints bar) locked to the same
# 0.28 s clock: fades out 0..0.10 s, swaps text while invisible, fades in 0.10..0.28 s.
func fade_update_control(target: Control, updater: Callable, owner: Node = null) -> void:
	if owner != null:
		var ui := 0
		while ui < _active_updates.size():
			if _active_updates[ui].owner == owner:
				_active_updates.remove_at(ui)
			else:
				ui += 1
	if instant or not is_inside_tree() or not is_instance_valid(target):
		if updater.is_valid():
			updater.call()
		if is_instance_valid(target):
			target.modulate.a = 1.0
		return
	var ujob := _UpdateJob.new()
	ujob.owner = owner
	ujob.target = target
	ujob.updater = updater
	_active_updates.append(ujob)
	set_process(true)


func _apply_crossfade_frame(job: _CrossfadeJob) -> void:
	var t := job.elapsed
	var p_out := clampf(t / UiTokens.CROSS_OUT_TIME, 0.0, 1.0)
	var ease_out := p_out * p_out # QUAD EASE_IN
	var a_out := 1.0 - ease_out
	var s_out := lerpf(1.0, UiTokens.CROSS_SCALE_FROM, ease_out)
	if is_instance_valid(job.leaving):
		job.leaving.pivot_offset = job.leaving.size * 0.5
		job.leaving.modulate.a = a_out
		job.leaving.scale = Vector2(s_out, s_out)
	for ei in job.extra_leaving.size():
		var extra = job.extra_leaving[ei]
		if is_instance_valid(extra):
			var start_a := job.extra_leaving_alpha[ei] if ei < job.extra_leaving_alpha.size() else 1.0
			extra.modulate.a = start_a * a_out

	if not job.in_emitted and t >= UiTokens.CROSS_IN_DELAY:
		job.in_emitted = true
		in_started.emit()
	var p_in := clampf((t - UiTokens.CROSS_IN_DELAY) / UiTokens.CROSS_IN_TIME, 0.0, 1.0)
	var inv := 1.0 - p_in
	var ease_in := 1.0 - inv * inv * inv # CUBIC EASE_OUT
	var s_in := lerpf(UiTokens.CROSS_SCALE_FROM, 1.0, ease_in)
	if is_instance_valid(job.arriving):
		job.arriving.pivot_offset = job.arriving.size * 0.5
		job.arriving.modulate.a = ease_in
		job.arriving.scale = Vector2(s_in, s_in)
	for extra in job.extra_arriving:
		if is_instance_valid(extra):
			extra.modulate.a = ease_in


func _complete_crossfade(job: _CrossfadeJob) -> void:
	if job.done:
		return
	job.done = true
	if not job.in_emitted:
		job.in_emitted = true
		in_started.emit()
	if is_instance_valid(job.leaving):
		job.leaving.modulate.a = 0.0
		job.leaving.scale = Vector2.ONE * UiTokens.CROSS_SCALE_FROM
	for extra in job.extra_leaving:
		if is_instance_valid(extra):
			extra.modulate.a = 0.0
	if is_instance_valid(job.arriving):
		job.arriving.modulate.a = 1.0
		job.arriving.scale = Vector2.ONE
		if job.raised_arr_z:
			job.arriving.z_index = job.saved_arr_z
	for extra in job.extra_arriving:
		if is_instance_valid(extra):
			extra.modulate.a = 1.0
	pop_local_busy()
	job.finished.emit()


func _abort_crossfade(job: _CrossfadeJob) -> void:
	if job.done:
		return
	job.done = true
	if job.raised_arr_z and is_instance_valid(job.arriving):
		job.arriving.z_index = job.saved_arr_z
	pop_local_busy()
	job.finished.emit()


func _apply_swap_frame(job: _SwapJob) -> void:
	var t := job.elapsed
	var out_t := 0.11 if (is_instance_valid(job.leaving) and is_instance_valid(job.arriving)) \
		else UiTokens.CROSS_OUT_TIME
	var in_delay := 0.10 if (is_instance_valid(job.leaving) and is_instance_valid(job.arriving)) \
		else UiTokens.CROSS_IN_DELAY
	var in_t := maxf(0.01, UiTokens.CROSS_TIME - in_delay)
	if is_instance_valid(job.leaving) and not job.leaving_hidden:
		var po := clampf(t / out_t, 0.0, 1.0)
		job.leaving.modulate.a = 1.0 - po * po
		if po >= 1.0:
			job.leaving_hidden = true
			job.leaving.visible = false
			job.leaving.modulate.a = 1.0
	if is_instance_valid(job.arriving):
		var pi := clampf((t - in_delay) / in_t, 0.0, 1.0)
		var inv := 1.0 - pi
		job.arriving.modulate.a = 1.0 - inv * inv * inv


func _complete_swap(job: _SwapJob) -> void:
	if is_instance_valid(job.leaving):
		job.leaving.visible = false
		job.leaving.modulate.a = 1.0
	if is_instance_valid(job.arriving):
		job.arriving.visible = true
		job.arriving.modulate.a = 1.0


func _apply_update_frame(job: _UpdateJob) -> void:
	if not is_instance_valid(job.target):
		return
	var mid := 0.10
	if job.elapsed < mid:
		var po := clampf(job.elapsed / mid, 0.0, 1.0)
		job.target.modulate.a = 1.0 - po * po
	else:
		if not job.updated:
			job.updated = true
			if job.updater.is_valid():
				job.updater.call()
		var pi := clampf((job.elapsed - mid) / maxf(0.01, UiTokens.CROSS_TIME - mid), 0.0, 1.0)
		var inv := 1.0 - pi
		job.target.modulate.a = 1.0 - inv * inv * inv


func _complete_update(job: _UpdateJob) -> void:
	if not job.updated:
		job.updated = true
		if job.updater.is_valid():
			job.updater.call()
	if is_instance_valid(job.target):
		job.target.modulate.a = 1.0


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


func _run_change(path: String, packed: PackedScene, loading := false) -> void:
	if _busy:
		return
	_busy = true

	if instant:
		var ok := _swap(path, packed)
		if loading and not ok:
			_end_scene_load_busy()
		_busy = false
		return

	if loading:
		# Loading swap: wait for UiBusy to cover the viewport, skip crossfade /
		# out / in animations so UiBusy's fade-out alone reveals the new scene.
		var busy := get_tree().root.get_node_or_null("UiBusy")
		if busy != null and bool(busy.call("is_opaque")):
			await get_tree().process_frame
		else:
			var deadline := Time.get_ticks_usec() + 300_000
			while busy != null and not bool(busy.call("is_opaque")) \
					and Time.get_ticks_usec() < deadline:
				await get_tree().process_frame
		var prefetched := _ready_scene(path, packed)
		await _swap_overlap(path, packed, prefetched, true)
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
	var old_scene := get_tree().current_scene
	var targets := _scene_targets(old_scene) if old_scene != null else ([] as Array[Control])
	if not targets.is_empty():
		await _animate_out_targets(targets, LOAD_OUT_TIME)
	else:
		var target := _current_target()
		if target != null:
			await _animate_out(target, LOAD_OUT_TIME)

	var next := await _swap_overlap(path, packed, scene, false)
	if next != null:
		await _animate_in(next, LOAD_IN_TIME)
	_busy = false


func _end_scene_load_busy() -> void:
	var busy := get_tree().root.get_node_or_null("UiBusy")
	if busy != null:
		busy.call("end_named", &"scene_load")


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


func _swap(path: String, packed: PackedScene) -> bool:
	var error := ERR_CANT_OPEN
	if packed != null:
		error = get_tree().change_scene_to_packed(packed)
	else:
		error = get_tree().change_scene_to_file(path)
	if error != OK:
		push_error("UiTransition: cannot change scene: " + str(error))
		return false
	return true


# Windowed scene change: add the next scene above the old one, let it render one
# frame, then free the old scene. Without the overlap the viewport shows one
# clear-colour frame between freeing the old scene and drawing the new one.
func _swap_overlap(path: String, packed: PackedScene,
		prefetched: PackedScene = null, skip_hide := false) -> Control:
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
		if skip_hide:
			_end_scene_load_busy()
		return null
	var old := get_tree().current_scene
	var next := scene.instantiate()
	var target := _find_target(next)
	if target == null:
		# The next screen has no explicit transition target: keep the old cut
		# (it now happens on the stage-coloured clear frame, not grey).
		next.free()
		var ok := _swap("", scene)
		if skip_hide and not ok:
			_end_scene_load_busy()
		return null
	get_tree().root.add_child(next)
	get_tree().current_scene = next
	if skip_hide:
		target.modulate.a = 1.0
		target.scale = Vector2.ONE
	else:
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
	# Ensure the incoming screen renders above any high-z modal or window scrim
	# on the outgoing scene (e.g. UiModal z=100 / UiModalWindowScrim z=90).
	var saved_next_z := 0
	var raised_next_z := false
	if next is CanvasItem:
		var next_ci := next as CanvasItem
		saved_next_z = next_ci.z_index
		if next_ci.z_index < 200:
			next_ci.z_index = 200
			raised_next_z = true

	var old_primary: Control = old_targets[0]
	var next_primary: Control = next_targets[0]
	var extra_old: Array = []
	for index in range(1, old_targets.size()):
		extra_old.append(old_targets[index])
	var extra_next: Array = []
	for index in range(1, next_targets.size()):
		extra_next.append(next_targets[index])

	# Reuse the unified delta-clamped crossfade curve (0.28 s, 0.16 s out + 0.22 s
	# in @ +0.06 s, scale 0.97 <-> 1.00) so scene swaps feel identical to career
	# subscreen transitions and never jump after a heavy next._ready() frame.
	await crossfade_controls(old_primary, next_primary, extra_old, extra_next)

	if raised_next_z and is_instance_valid(next) and next is CanvasItem:
		(next as CanvasItem).z_index = saved_next_z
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


func _animate_out_targets(targets: Array[Control], duration := OUT_TIME) -> void:
	out_started.emit()
	var primary := targets[0]
	primary.pivot_offset = primary.size * 0.5
	var tween := create_tween().set_parallel(true)
	tween.tween_property(primary, "modulate:a", 0.0, duration) \
		.set_trans(Tween.TRANS_QUAD).set_ease(Tween.EASE_IN)
	tween.tween_property(primary, "scale", Vector2.ONE * SCALE_FROM, duration) \
		.set_trans(Tween.TRANS_QUAD).set_ease(Tween.EASE_IN)
	for index in range(1, targets.size()):
		tween.tween_property(targets[index], "modulate:a", 0.0, duration) \
			.set_trans(Tween.TRANS_QUAD).set_ease(Tween.EASE_IN)
	await tween.finished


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
