extends SceneTree
# Headless verification for Ticket 09:
# - CareerWarmup.ALL (45 unique existing compilable paths)
# - CareerWarmup.is_warmed() / mark_warmed() / early-exit start()
# - scenes/boot.tscn skip-path in --headless (no UiBusy, transitions to MainMenu)
# - Standalone MainMenu launch + &"scene_load" handoff drop
# - UiMusic.start_if_needed() idempotency & boot deferral
#
# Run: godot --headless --path . -s res://tests/check_boot_screen.gd

const BOOT_SCENE := "res://scenes/boot.tscn"
const MAIN_MENU_SCENE := "res://scenes/main_menu.tscn"

var failures: Array[String] = []
var _empty_dir := ""


func _init() -> void:
	call_deferred("_run")


func _check(condition: bool, message: String) -> void:
	if condition:
		print("  ok: ", message)
	else:
		failures.append(message)
		print("  FAIL: ", message)


func _frames(count: int) -> void:
	for _i in range(count):
		await process_frame


func _finish() -> void:
	CareerSaveStore.root_override = ""
	if not _empty_dir.is_empty():
		var abs_dir := ProjectSettings.globalize_path(_empty_dir)
		if DirAccess.dir_exists_absolute(abs_dir):
			DirAccess.remove_absolute(abs_dir)
	print("== check_boot_screen: ", "PASS" if failures.is_empty() else "FAIL",
		" (", failures.size(), " failures) ==")
	quit(0 if failures.is_empty() else 1)


func _run() -> void:
	print("== check_boot_screen ==")
	_empty_dir = "user://boot_screen_test_%d" % Time.get_ticks_usec()
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(_empty_dir))
	CareerSaveStore.root_override = _empty_dir

	# 1. CareerWarmup.ALL: exact 45 paths, matches group union, unique, all load cleanly.
	var expected: Array[String] = []
	expected.append_array(CareerWarmup.ENTRY)
	expected.append_array(CareerWarmup.TRANSFERS)
	expected.append_array(CareerWarmup.INBOX)
	expected.append_array(CareerWarmup.OFFICE)
	expected.append_array(CareerWarmup.SEASON)
	expected.append_array(CareerWarmup.SHELL)
	_check(CareerWarmup.ALL.size() == 45,
		"CareerWarmup.ALL has exactly 45 scripts (got %d)" % CareerWarmup.ALL.size())
	_check(CareerWarmup.ALL == expected,
		"CareerWarmup.ALL equals ENTRY + TRANSFERS + INBOX + OFFICE + SEASON + SHELL")

	var seen := {}
	var dupes: Array[String] = []
	var missing: Array[String] = []
	var failed_load: Array[String] = []
	for path in CareerWarmup.ALL:
		if seen.has(path):
			dupes.append(path)
		seen[path] = true
		if not ResourceLoader.exists(path):
			missing.append(path)
			continue
		var res := load(path)
		if not (res is GDScript):
			failed_load.append(path)
	_check(dupes.is_empty(), "CareerWarmup.ALL has no duplicates (dupes=%s)" % [str(dupes)])
	_check(missing.is_empty(), "all 45 CareerWarmup.ALL paths exist (missing=%s)" % [str(missing)])
	_check(failed_load.is_empty(),
		"all 45 CareerWarmup.ALL scripts compile via load() (failed=%s)" % [str(failed_load)])

	# 2. CareerWarmup.is_warmed() / mark_warmed() / early exit in start().
	_check(not CareerWarmup.is_warmed(), "CareerWarmup starts unwarmed")
	var host := Node.new()
	host.name = "WarmupHostTest"
	root.add_child(host)
	CareerWarmup.start(host, ["res://scripts/ui/career_start.gd"])
	_check(host.get_node_or_null("CareerWarmup") != null,
		"CareerWarmup.start() attaches worker before mark_warmed()")
	for c in host.get_children():
		c.queue_free()
	await _frames(2)

	CareerWarmup.mark_warmed()
	_check(CareerWarmup.is_warmed(), "CareerWarmup.mark_warmed() sets is_warmed() = true")
	CareerWarmup.start(host, CareerWarmup.ALL)
	_check(host.get_node_or_null("CareerWarmup") == null,
		"CareerWarmup.start() exits early without adding child when already warmed")
	host.queue_free()
	await _frames(1)

	# 3. project.godot main_scene is res://scenes/boot.tscn.
	_check(str(ProjectSettings.get_setting("application/run/main_scene", "")) == BOOT_SCENE,
		"application/run/main_scene points to res://scenes/boot.tscn")

	# 4. Boot screen skip-path in --headless: does not raise UiBusy, jumps straight to MainMenu.
	var busy := root.get_node_or_null("UiBusy")
	_check(busy != null, "UiBusy autoload present")
	var err := change_scene_to_file(BOOT_SCENE)
	_check(err == OK, "scenes/boot.tscn loads cleanly")
	await _frames(1)
	if busy != null:
		_check(not bool(busy.call("is_busy")) and not bool(busy.call("has_named", &"scene_load")),
			"boot.tscn skip-path in headless does not raise UiBusy")
	await _frames(4)
	_check(current_scene != null and current_scene.scene_file_path == MAIN_MENU_SCENE,
		"boot.tscn skip-path transitions automatically to MainMenu (got %s)" % [
			current_scene.scene_file_path if current_scene != null else "null"
		])
	if busy != null:
		_check(not bool(busy.call("is_busy")), "UiBusy remains idle after boot -> MainMenu skip")

	# 5. Standalone MainMenu launch + &"scene_load" handoff drop.
	if busy != null:
		busy.call("begin_named", &"scene_load", -1, Color(-1.0, 0.0, 0.0, 0.0), true, true)
		_check(bool(busy.call("has_named", &"scene_load")),
			"simulated boot handoff raises &'scene_load'")
	var mm_err := change_scene_to_file(MAIN_MENU_SCENE)
	_check(mm_err == OK, "direct MainMenu launch succeeds standalone")
	await _frames(3)
	_check(current_scene != null and current_scene.scene_file_path == MAIN_MENU_SCENE,
		"standalone MainMenu scene is active")
	if busy != null:
		_check(not bool(busy.call("has_named", &"scene_load")) and not bool(busy.call("is_busy")),
			"MainMenu._ready() closes inherited &'scene_load' channel cleanly")

	# 6. UiMusic.start_if_needed() exists and is idempotent.
	var music := root.get_node_or_null("UiMusic")
	_check(music != null and music.has_method("start_if_needed"),
		"UiMusic exposes start_if_needed()")
	if music != null:
		music.call("start_if_needed")
		music.call("start_if_needed")
		_check(not bool(music.get("_started")),
			"UiMusic.start_if_needed() is idempotent and stays silent in headless")

	_finish()
