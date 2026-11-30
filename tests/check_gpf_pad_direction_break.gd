extends SceneTree
# Direction check for the local-2P gamepad across half-time: for each stick
# direction, the pad player's world delta must be the same before and after the
# break (the broadcast camera does not flip, so the input mapping must not
# either).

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


func _stick_axis(axis: int, value: float) -> InputEventJoypadMotion:
	var event := InputEventJoypadMotion.new()
	event.device = 0
	event.axis = axis
	event.axis_value = value
	return event


func _step(ticks := 10) -> void:
	runtime.step_fixed(ticks)
	await process_frame
	await process_frame


func _pad_id() -> int:
	for entry in runtime.get_player_ids():
		if int(entry.get("team", -1)) == 1 and int(entry.get("owner_id", -1)) == 0:
			return int(entry.get("id", -1))
	return -1


func _pad_pos() -> Vector3:
	var id := _pad_id()
	if id <= 0:
		return Vector3.ZERO
	return runtime.get_player_pose(id).get("pos", Vector3.ZERO)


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


func _kickoff_with_pad(team: int) -> void:
	var snap: Dictionary = _snap()
	if int(snap.get("referee_team", -1)) == team \
			and int(snap.get("referee_taker", -1)) > 0:
		runtime.select_player(int(snap.get("referee_taker", -1)))
		scene.call("_input", _joy(0, true))
		await _step(5)
		scene.call("_input", _joy(0, false))


func _measure(axis: int, value: float, tag: String) -> Vector3:
	var before := _pad_pos()
	scene.call("_input", _stick_axis(axis, value))
	await _step(60)
	scene.call("_input", _stick_axis(axis, 0.0))
	await _step(12)
	var delta := _pad_pos() - before
	print("  ", tag, " axis=", axis, " v=", value, " delta=", delta)
	return delta


func _dominant(delta: Vector3) -> int:
	if absf(delta.x) > absf(delta.z):
		return 0 if delta.x > 0.0 else 2
	return 1 if delta.z > 0.0 else 3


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
	await _step(20)

	# First half baseline: take the opening kickoff with the keyboard.
	var snap: Dictionary = await _wait_state(true, true)
	if int(snap.get("referee_team", -1)) == 0:
		runtime.select_player(int(snap.get("referee_taker", -1)))
		runtime.set_button(6, true)
		await _step(5)
		runtime.set_button(6, false)
	await _wait_state(true, false)
	await _step(30)
	_check(_pad_id() > 0, "first half: the pad controls a player")
	print("  H1 camera=", _snap().get("camera_pos"), " ball=", _snap().get("ball_pos"))
	var h1_right := await _measure(0, 1.0, "H1")
	var h1_down := await _measure(1, 1.0, "H1")

	# Half-time, resume, second-half kickoff.
	runtime.debug_skip_to_period_end()
	var guard := 0
	snap = _snap()
	while guard < 8000 and not bool(snap.get("phase_break_pending", false)):
		runtime.step_fixed(10)
		await process_frame
		guard += 10
		snap = _snap()
	_check(bool(snap.get("phase_break_pending", false)), "the break latch arrives")
	runtime.begin_phase_break()
	runtime.continue_after_phase_break()
	snap = await _wait_state(true, true)
	await _kickoff_with_pad(1)
	await _wait_state(true, false)
	await _step(30)
	_check(_pad_id() > 0, "second half: the pad controls a player")
	print("  H2 camera=", _snap().get("camera_pos"), " ball=", _snap().get("ball_pos"))
	var h2_right := await _measure(0, 1.0, "H2")
	var h2_down := await _measure(1, 1.0, "H2")

	_check(h1_right.x > 0.3 and h2_right.x > 0.3,
		"stick right moves across the pitch (screen right)")
	_check((h1_right.x > 0.0) == (h2_right.x > 0.0),
		"stick right keeps its world direction after the break")
	_check(h1_down.y < -0.3, "stick down moves toward the camera")
	_check(h2_down.y < 0.0, "stick down keeps its world direction after the break")

	print("== check_gpf_pad_direction_break: ",
		"PASS" if failures.is_empty() else "FAIL", " ==")
	quit(0 if failures.is_empty() else 1)
