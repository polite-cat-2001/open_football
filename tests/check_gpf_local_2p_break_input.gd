extends SceneTree
# Shell regression: local 2P (keyboard home + gamepad away) through the real
# gpf_slice, a real half-time break, resume with the gamepad (A on the break
# screen), second-half kickoff, then the stick must move the pad's player.
#
# Run:  godot --headless --path . -s res://tests/check_gpf_local_2p_break_input.gd

const DATA_ROOT := "C:/Users/Egor/Desktop/projects/GameplayFootball-of_port/data"
const MatchPackageFixture := preload("res://tests/match_package_fixture.gd")

var failures: Array[String] = []
var scene: Node
var runtime: Node
var slot := -1


func _init() -> void:
	call_deferred("_run")


func _check(condition: bool, message: String) -> void:
	print(("  ok: " if condition else "  FAIL: ") + message)
	if not condition:
		failures.append(message)


func _snap() -> Dictionary:
	return runtime.get_snapshot()


func _joy(button: int, pressed: bool) -> InputEventJoypadButton:
	var event := InputEventJoypadButton.new()
	event.device = 0
	event.button_index = button
	event.pressed = pressed
	return event


func _stick(value: float) -> InputEventJoypadMotion:
	var event := InputEventJoypadMotion.new()
	event.device = 0
	event.axis = 1
	event.axis_value = value
	return event


func _step(ticks := 10) -> void:
	runtime.step_fixed(ticks)
	await process_frame
	await process_frame


func _wait_state(want_in_play: bool, want_set_piece: bool, limit := 4000) -> Dictionary:
	var guard := 0
	var snap: Dictionary = _snap()
	while guard < limit and not (bool(snap.get("in_play", false)) == want_in_play
			and bool(snap.get("in_set_piece", false)) == want_set_piece):
		runtime.step_fixed(10)
		await process_frame
		guard += 10
		snap = _snap()
	return snap


func _wait_break(limit := 8000) -> Dictionary:
	var guard := 0
	var snap: Dictionary = _snap()
	while guard < limit and not bool(snap.get("phase_break_pending", false)):
		runtime.step_fixed(10)
		await process_frame
		guard += 10
		snap = _snap()
	return snap


func _run() -> void:
	var package := MatchPackageFixture.build(DATA_ROOT, 4, 5)
	if package.is_empty():
		quit(1)
		return
	ShellState.set_match_package(package)
	scene = load("res://scenes/gpf_slice.tscn").instantiate()
	get_root().add_child(scene)
	await process_frame
	runtime = get_first_node_in_group("gpf_runtime")
	runtime.set("manual_step", true)
	for i in 4:
		await process_frame

	slot = int(runtime.register_gamepad(0))
	runtime.set_controller_setup([
		{"side": -1, "kind": "keyboard", "slot": -1},
		{"side": 1, "kind": "gamepad", "slot": slot},
	])
	runtime.restart_match()
	scene.set("input_slots", {0: slot})
	_check(slot > 0, "the pad slot registered")
	await _step(20)

	# Opening kickoff belongs to the keyboard side (team 0).
	var snap: Dictionary = await _wait_state(true, true)
	if int(snap.get("referee_team", -1)) == 0:
		runtime.select_player(int(snap.get("referee_taker", -1)))
		runtime.set_button(6, true)
		await _step(5)
		runtime.set_button(6, false)
	snap = await _wait_state(true, false)
	_check(bool(snap.get("in_play", false)) and not bool(snap.get("in_set_piece", false)),
		"open play before the break")

	runtime.debug_skip_to_period_end()
	snap = await _wait_break()
	_check(bool(snap.get("phase_break_pending", false)), "the break latch arrives")
	var pause = scene.get("pause_menu")
	for i in 30:
		await process_frame
	_check(pause != null and pause.is_break(), "the shell opens the break screen")

	# The pad presses A on the break screen.
	scene.call("_input", _joy(0, true))
	await _step(5)
	scene.call("_input", _joy(0, false))
	await _step(30)
	_check(pause == null or not pause.is_open(), "the break screen closes after pad A")
	snap = _snap()
	_check(not bool(snap.get("paused", true)), "the match resumed")

	# Second-half kickoff belongs to team 1 (the pad side).
	snap = await _wait_state(true, true)
	print("2nd kickoff: ref_team=", snap.get("referee_team"),
		" taker=", snap.get("referee_taker"), " phase=", snap.get("match_phase"))
	if int(snap.get("referee_team", -1)) == 1:
		runtime.select_player(int(snap.get("referee_taker", -1)))
		scene.call("_input", _joy(0, true))
		await _step(5)
		scene.call("_input", _joy(0, false))
	snap = await _wait_state(true, false)
	_check(bool(snap.get("in_play", false)) and not bool(snap.get("in_set_piece", false)),
		"open play after the second-half kickoff")

	var pad_id := -1
	for entry in runtime.get_player_ids():
		if int(entry.get("team", -1)) == 1 and int(entry.get("owner_id", -1)) == 0:
			pad_id = int(entry.get("id", -1))
			break
	_check(pad_id > 0, "the pad controls a player")
	if pad_id > 0:
		var before: Vector3 = runtime.get_player_pose(pad_id).get("pos", Vector3.ZERO)
		scene.call("_input", _stick(-1.0))
		await _step(100)
		scene.call("_input", _stick(0.0))
		await _step(10)
		var after: Vector3 = runtime.get_player_pose(pad_id).get("pos", Vector3.ZERO)
		print("pad move through shell = ", (after - before).length())
		_check((after - before).length() > 0.5,
			"the pad moves its player after the break (shell)")

	print("== check_gpf_local_2p_break_input: ",
		"PASS" if failures.is_empty() else "FAIL", " ==")
	quit(0 if failures.is_empty() else 1)
