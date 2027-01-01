extends Control
# Short boot warmup screen (res://scenes/boot.tscn):
# Under the unified UiBusy (Symbol.PITCH) curtain, warms config/theme, shared
# TeamCatalog, 3D kit preview, C++ runtime (without match 3D assets), and
# compiles all 45 UI scripts in CareerWarmup.ALL + main_menu.tscn on background
# threads (ResourceLoader.load_threaded_request + WorkerThreadPool) while
# keeping the main thread under ~4 ms/frame so UiBusy animates at 60+ FPS.
# In --headless or with GPF_SKIP_BOOT=1, skips warmup and jumps straight to
# MainMenu without raising UiBusy.

const MAIN_MENU_SCENE := "res://scenes/main_menu.tscn"
const LANGUAGE_FIRST_RUN_SCENE := "res://scenes/language_first_run.tscn"
const GpfSliceScript := preload("res://scripts/match/gpf_slice.gd")
const MAX_THREADED_IN_FLIGHT := 4

var _runtime_job: CareerJob = null
var _runtime_node: Node = null


func _ready() -> void:
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	var bg := ColorRect.new()
	bg.name = "StageBg"
	bg.color = UiTokens.STAGE_BG
	bg.mouse_filter = Control.MOUSE_FILTER_IGNORE
	bg.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	add_child(bg)

	if _should_skip():
		get_tree().change_scene_to_file.call_deferred(MAIN_MENU_SCENE)
		return

	var busy := get_node_or_null("/root/UiBusy")
	if busy != null:
		busy.call("begin_named", &"scene_load", -1, Color(-1.0, 0.0, 0.0, 0.0), true, true)
	call_deferred("_run_warmup")


func _exit_tree() -> void:
	if _runtime_job != null:
		_runtime_job.take()
		_runtime_job = null
	if _runtime_node != null and is_instance_valid(_runtime_node):
		_runtime_node.set_process(true)
	_runtime_node = null
	PatchRegistry.finish_background_players_load()


static func _should_skip() -> bool:
	return DisplayServer.get_name() == "headless" \
		or OS.get_environment("GPF_SKIP_BOOT") == "1"


static func target_scene_after_boot(force_non_skip := false) -> String:
	if (force_non_skip or not _should_skip()) and not SettingsStore.has_saved_language():
		return LANGUAGE_FIRST_RUN_SCENE
	return MAIN_MENU_SCENE


func _run_warmup() -> void:
	var tree := get_tree()
	if tree == null or not is_inside_tree():
		return

	# Let the window and UiBusy radar draw two clean frames before starting work.
	await tree.process_frame
	if not is_inside_tree():
		return
	await tree.process_frame
	if not is_inside_tree():
		return

	# Step 1: lightweight config, theme, patch manifest (Phase 1) & shared catalog open
	# (+ background clubs job & Phase 2 player-overlay job).
	UiTheme.load_or_build()
	SettingsStore.apply_graphics_once()
	SettingsStore.apply_audio()
	ShellState.set_match_options(SettingsStore.match_options())
	PatchRegistry.ensure_manifest_ready()
	var cat := TeamCatalog.shared()
	cat.load_data_root()
	cat.warm_clubs()
	PatchRegistry.start_background_players_load()
	await tree.process_frame
	if not is_inside_tree():
		return

	# Step 2: start C++ match runtime initialization off the main thread.
	var rt := GpfSliceScript.acquire_runtime(tree)
	if rt != null and rt.is_inside_tree() and not bool(rt.is_runtime_ready()):
		rt.set_process(false)
		_runtime_node = rt
		_runtime_job = CareerJob.new()
		_runtime_job.start(func() -> bool:
			rt.start_runtime_now()
			return bool(rt.is_runtime_ready()))

	# Step 3: load 3D kit preview GLBs, all 45 UI scripts, and main_menu.tscn on
	# Godot's background resource-loader threads (zero main-thread compile stalls).
	var pending: Array[String] = [
		KitPreview3D.BODY_SCENE,
		KitPreview3D.BALL_SCENE,
		KitShirt3D.SHIRT_SCENE,
	]
	pending.append_array(CareerWarmup.ALL)
	pending.append(MAIN_MENU_SCENE)
	if not SettingsStore.has_saved_language():
		pending.append(LANGUAGE_FIRST_RUN_SCENE)

	var in_flight: Array[String] = []
	var loaded_assets: Dictionary = {}
	var kit_prewarm_started := false

	while not pending.is_empty() or not in_flight.is_empty():
		while in_flight.size() < MAX_THREADED_IN_FLIGHT and not pending.is_empty():
			var next_path: String = pending.pop_front()
			if not ResourceLoader.exists(next_path):
				continue
			var req_err := ResourceLoader.load_threaded_request(next_path, "", false)
			if req_err == OK:
				in_flight.append(next_path)
			else:
				loaded_assets[next_path] = load(next_path)

		await tree.process_frame
		if not is_inside_tree():
			return

		var remaining: Array[String] = []
		for path in in_flight:
			var status := ResourceLoader.load_threaded_get_status(path)
			if status == ResourceLoader.THREAD_LOAD_IN_PROGRESS:
				remaining.append(path)
			elif status == ResourceLoader.THREAD_LOAD_LOADED:
				loaded_assets[path] = ResourceLoader.load_threaded_get(path)
			else:
				# Fallback if threaded load failed or became invalid.
				loaded_assets[path] = load(path)
		in_flight = remaining

		# As soon as the 3 kit preview GLBs finish loading in background, build
		# the 3D kit diorama incrementally (4 ms/frame slices) in parallel with
		# the remaining script/runtime background jobs.
		if not kit_prewarm_started \
				and loaded_assets.has(KitPreview3D.BODY_SCENE) \
				and loaded_assets.has(KitPreview3D.BALL_SCENE) \
				and loaded_assets.has(KitShirt3D.SHIRT_SCENE):
			kit_prewarm_started = true
			KitPreview3D.set_preloaded_scenes(
				loaded_assets.get(KitPreview3D.BODY_SCENE) as PackedScene,
				loaded_assets.get(KitPreview3D.BALL_SCENE) as PackedScene)
			KitShirt3D.set_preloaded_scene(
				loaded_assets.get(KitShirt3D.SHIRT_SCENE) as PackedScene)
			await KitPreview3D.prewarm_async(self, 4.0)
			if not is_inside_tree():
				return

	CareerWarmup.mark_warmed()

	if not kit_prewarm_started:
		await KitPreview3D.prewarm_async(self, 4.0)
		if not is_inside_tree():
			return

	# Wait cleanly for the background C++ runtime init to finish (animation keeps running).
	while _runtime_job != null and not _runtime_job.done():
		await tree.process_frame
		if not is_inside_tree():
			return
	if _runtime_job != null:
		_runtime_job.take()
		_runtime_job = null
	if _runtime_node != null and is_instance_valid(_runtime_node):
		_runtime_node.set_process(true)
	_runtime_node = null

	# Wait cleanly for background player overlays (Phase 2) before handing off.
	while not PatchRegistry.is_players_load_done():
		await tree.process_frame
		if not is_inside_tree():
			return
	PatchRegistry.finish_background_players_load()

	# Final handoff: first-run language picker if unsaved, otherwise MainMenu.
	await tree.process_frame
	if not is_inside_tree():
		return
	var next_scene := target_scene_after_boot()
	var packed := loaded_assets.get(next_scene) as PackedScene
	if packed == null:
		packed = load(next_scene) as PackedScene
	if packed == null or tree.change_scene_to_packed(packed) != OK:
		var busy := get_node_or_null("/root/UiBusy")
		if busy != null:
			busy.call("end_named", &"scene_load")
