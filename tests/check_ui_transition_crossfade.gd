extends SceneTree
# Headless check for the UiTransition crossfade: a scene that is already in
# memory opens on top of the old one (old visible but process-disabled, freed at
# the end) instead of the old screen fading to nothing first. Headless is
# instant by default, so the test flips `instant` off and drives real tweens;
# tween timing is wall-clock based, so waits poll with a real-time cap.
#
# Run:  godot --headless --path . -s res://tests/check_ui_transition_crossfade.gd

const TARGET_GROUP := &"ui_transition_target"

var failures: Array[String] = []
var out_count := 0
var in_count := 0
var _paths: Array[String] = []


func _init() -> void:
	call_deferred("_run")


func _check(condition: bool, message: String) -> void:
	if condition:
		print("  ok: ", message)
	else:
		failures.append(message)
		print("  FAIL: ", message)


func _frames(count: int) -> void:
	for i in count:
		await process_frame


# Tiny shell screen on disk: PackedScene.pack() drops groups, so the test writes
# real .tscn text (like the shipped screens) and loads it.
func _write_screen(scene_name: String, with_stage: bool, with_target: bool,
		with_extra_target := false) -> String:
	var text := "[gd_scene format=3]\n\n[node name=\"%s\" type=\"Control\"]\n" % scene_name
	if with_stage:
		text += "\n[node name=\"Stage\" type=\"Control\" parent=\".\"]\n"
	if with_target:
		text += "\n[node name=\"PanelWrap\" type=\"Control\" parent=\".\" groups=[\"ui_transition_target\"]]\n"
	if with_extra_target:
		text += "\n[node name=\"Brand\" type=\"Control\" parent=\".\" groups=[\"ui_transition_target\"]]\n"
	var path := "user://ui_transition_test_%d_%s.tscn" % [OS.get_process_id(), scene_name]
	var file := FileAccess.open(path, FileAccess.WRITE)
	file.store_string(text)
	file.close()
	_paths.append(path)
	return path


func _screen(scene_name: String, with_stage: bool, with_target: bool,
		with_extra_target := false) -> PackedScene:
	return load(_write_screen(scene_name, with_stage, with_target,
		with_extra_target)) as PackedScene


func _panel(scene: Node) -> Control:
	return scene.get_node_or_null("PanelWrap") as Control


func _settle(transition: Node) -> bool:
	var started := Time.get_ticks_msec()
	while transition.is_busy():
		if Time.get_ticks_msec() - started > 5000:
			return false
		await process_frame
	return true


func _wait_threaded(path: String) -> bool:
	var started := Time.get_ticks_msec()
	while ResourceLoader.load_threaded_get_status(path) != ResourceLoader.THREAD_LOAD_LOADED:
		if Time.get_ticks_msec() - started > 5000:
			return false
		await process_frame
	return true


func _on_out() -> void:
	out_count += 1


func _on_in() -> void:
	in_count += 1


func _finish() -> void:
	for path in _paths:
		if FileAccess.file_exists(path):
			DirAccess.remove_absolute(path)
	print("== check_ui_transition_crossfade: ",
		"PASS" if failures.is_empty() else "FAIL", " ==")
	quit(0 if failures.is_empty() else 1)


func _run() -> void:
	var transition := root.get_node_or_null("UiTransition")
	_check(transition != null, "UiTransition autoload exists")
	if transition == null:
		_finish()
		return
	transition.instant = false
	transition.out_started.connect(_on_out)
	transition.in_started.connect(_on_in)

	var scene_a := _screen("CrossA", true, true, true)
	var scene_b := _screen("CrossB", true, true, true)
	var no_stage := _screen("CrossNoStage", false, true)
	var no_target := _screen("CrossNoTarget", true, false)
	var old_no_stage := _screen("CrossOldNoStage", false, true)

	change_scene_to_packed(scene_a)
	await _frames(2)
	var old_scene := current_scene
	_check(old_scene != null and old_scene.name == "CrossA", "scene A is current")
	var old_target := _panel(old_scene)
	var old_brand := old_scene.get_node_or_null("Brand") as Control
	_check(old_target != null and old_target.modulate.a == 1.0,
		"scene A panel is visible")
	_check(old_brand != null and old_brand.modulate.a == 1.0,
		"scene A extra target is visible")

	transition.change_scene_packed(scene_b)
	_check(transition.is_busy(), "the crossfade blocks UI navigation")
	_check(current_scene != null and current_scene.name == "CrossB",
		"scene B is current immediately")
	_check(is_instance_valid(old_scene), "scene A stays alive during the crossfade")
	_check(old_scene.process_mode == Node.PROCESS_MODE_DISABLED,
		"scene A is process-disabled while visible")
	var new_target := _panel(current_scene)
	var new_brand := current_scene.get_node_or_null("Brand") as Control
	var new_stage := current_scene.get_node_or_null("Stage") as CanvasItem
	_check(new_target != null and new_target.modulate.a == 0.0,
		"scene B panel starts transparent")
	_check(new_brand != null and new_brand.modulate.a == 0.0,
		"scene B extra target starts transparent")
	_check(new_brand != null and new_brand.scale.is_equal_approx(Vector2.ONE),
		"extra targets keep their scale")
	_check(new_stage != null and not new_stage.visible,
		"scene B stage is hidden so scene A's stage shows through")
	_check(out_count == 1 and in_count == 0,
		"the incoming signal is staggered behind the outgoing one")

	transition.change_scene_packed(scene_a)
	_check(current_scene != null and current_scene.name == "CrossB",
		"a change during the crossfade is ignored")

	_check(await _settle(transition), "the crossfade finishes")
	await _frames(2)
	_check(not is_instance_valid(old_scene), "scene A is freed after the crossfade")
	_check(is_instance_valid(new_target)
		and new_target.modulate.a == 1.0
		and new_target.scale.is_equal_approx(Vector2.ONE),
		"scene B panel ends fully visible")
	_check(is_instance_valid(new_brand) and new_brand.modulate.a == 1.0,
		"scene B extra target ends visible")
	_check(is_instance_valid(new_stage) and new_stage.visible, "scene B stage is revealed")
	_check(out_count == 1 and in_count == 1, "each transition signal fires once")

	# Fallback: no shared stage means a synchronous-capable sequential flow.
	old_scene = current_scene
	var outs := out_count
	var ins := in_count
	transition.change_scene_packed(no_stage)
	_check(transition.is_busy(), "the sequential fallback is busy")
	_check(await _settle(transition), "the fallback finishes")
	await _frames(2)
	_check(current_scene != null and current_scene.name == "CrossNoStage",
		"a scene without a stage still opens")
	_check(not is_instance_valid(old_scene), "the fallback frees the old scene")
	_check(out_count == outs + 1 and in_count == ins + 1,
		"the fallback still emits both signals once")

	# Edge: a scene with no transition target must not hang the transition.
	old_scene = current_scene
	transition.change_scene_packed(no_target)
	_check(await _settle(transition), "a scene without a target does not hang")
	await _frames(3)
	_check(current_scene != null and current_scene.name == "CrossNoTarget",
		"a scene without a target still opens")
	_check(not is_instance_valid(old_scene), "the old scene is freed")

	# Edge: the outgoing scene has no stage, so the incoming one must not crossfade.
	old_scene = current_scene
	transition.change_scene_packed(old_no_stage)
	_check(await _settle(transition), "an old scene without a stage falls back")
	await _frames(2)
	_check(current_scene != null and current_scene.name == "CrossOldNoStage",
		"a scene without a stage still opens")
	_check(not is_instance_valid(old_scene), "the fallback frees the stageless scene")

	old_scene = current_scene
	transition.change_scene_packed(scene_a)
	_check(await _settle(transition), "coming from a stageless scene falls back")
	await _frames(2)
	_check(current_scene != null and current_scene.name == "CrossA",
		"the stage scene opens after the stageless one")
	_check(not is_instance_valid(old_scene), "the stageless scene is freed")

	# Cached string-path branch: load() then change_scene(path).
	old_scene = current_scene
	var cached_path := _write_screen("CrossCached", true, true, true)
	_check(ResourceLoader.load_threaded_get_status(cached_path)
		== ResourceLoader.THREAD_LOAD_INVALID_RESOURCE,
		"the cached scene has no pending threaded task")
	var cached_scene := load(cached_path) as PackedScene
	_check(cached_scene != null and ResourceLoader.has_cached(cached_path),
		"the cached scene is in memory")
	transition.change_scene(cached_path)
	_check(current_scene != null and current_scene.name == "CrossCached",
		"a cached string path opens immediately")
	_check(is_instance_valid(old_scene)
		and old_scene.process_mode == Node.PROCESS_MODE_DISABLED,
		"a cached string path crossfades")
	_check(await _settle(transition), "the cached crossfade finishes")
	await _frames(2)
	_check(not is_instance_valid(old_scene), "the cached crossfade frees the old scene")

	# Threaded branch: a finished prefetch must be consumed, not left LOADED.
	old_scene = current_scene
	var threaded_path := _write_screen("CrossThreaded", true, true, true)
	ResourceLoader.load_threaded_request(threaded_path, "PackedScene")
	_check(await _wait_threaded(threaded_path), "the threaded prefetch finishes")
	_check(ResourceLoader.load_threaded_get_status(threaded_path)
		== ResourceLoader.THREAD_LOAD_LOADED,
		"the prefetch is loaded before the swap")
	transition.change_scene(threaded_path)
	_check(current_scene != null and current_scene.name == "CrossThreaded",
		"a prefetched string path opens immediately")
	_check(ResourceLoader.load_threaded_get_status(threaded_path)
		== ResourceLoader.THREAD_LOAD_INVALID_RESOURCE,
		"the crossfade consumes the finished prefetch")
	_check(await _settle(transition), "the prefetched crossfade finishes")
	await _frames(2)
	_check(ResourceLoader.load_threaded_get_status(threaded_path)
		== ResourceLoader.THREAD_LOAD_INVALID_RESOURCE,
		"the prefetch task stays consumed")
	_check(not is_instance_valid(old_scene), "the prefetched crossfade frees the old scene")
	_finish()
