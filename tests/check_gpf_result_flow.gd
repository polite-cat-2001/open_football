extends SceneTree
# Headless flow for the end-of-match screens: a level 90:00 opens the draw choice,
# penalties start the series from the break, classic resumes extra time, draw ends
# the match on the result screen.
#
# Run:  godot --headless --path . -s res://tests/check_gpf_result_flow.gd

const DATA_ROOT := "C:/Users/Egor/Desktop/projects/GameplayFootball-of_port/data"
const MatchPackageFixture := preload("res://tests/match_package_fixture.gd")
const GpfSliceScript := preload("res://scripts/match/gpf_slice.gd")

var scene: Node
var runtime: Node
var failures: Array[String] = []


func _init() -> void:
	call_deferred("_run")


func _run() -> void:
	_check_routing()
	var package := MatchPackageFixture.build(DATA_ROOT, 4, 5)
	if package.is_empty():
		_check(false, "match package could not be built")
		_finish()
		return
	ShellState.set_match_package(package)

	var packed: PackedScene = load("res://scenes/gpf_slice.tscn")
	scene = packed.instantiate()
	get_root().add_child(scene)
	await process_frame
	runtime = get_first_node_in_group("gpf_runtime")
	runtime.set("manual_step", true)
	runtime.set("data_root", DATA_ROOT)
	for i in 4:
		await process_frame

	var over = scene.get("match_over")
	_check(over != null, "the match-over carrier is wired into the slice")

	# The choice screen: the break latch at 90:00 with a level score.
	var snap: Dictionary = runtime.get_snapshot()
	_check(int(snap.get("score0", -1)) == int(snap.get("score1", 0)),
		"the level-score assumption holds at kickoff")
	runtime.debug_force_phase_break(3)
	await _frames(10)
	_check(over.is_choice(), "a level 90:00 opens the draw choice")
	_check(bool(runtime.get_snapshot().get("paused", false)),
		"the draw choice pauses the match")

	# PENALTIES (Down from CLASSIC) opens the pre-series order screen; READY
	# then starts the series with the reordered queue.
	scene.call("_input", _key(KEY_DOWN))
	scene.call("_input", _key(KEY_ENTER))
	await _frames(10)
	var order = scene.get("shootout_order")
	_check(order != null and order.is_open(), "penalties open the shootout order screen")
	_check(bool(runtime.get_snapshot().get("shootout_order_pending", false)),
		"the host flags the client waiting panel")
	if order != null and order.is_open():
		await create_timer(0.3).timeout
		_check(not over.is_open(),
			"the draw choice closes under the order screen")
		# PENALTIES is irreversible: Esc does not leave the order screen.
		order.handle_key(_key(KEY_ESCAPE))
		await _frames(4)
		_check(order.is_open() and not over.is_choice(),
			"Esc does not return from the order screen to the choice")
		_check(bool(runtime.get_snapshot().get("shootout_order_pending", false)),
			"the client waiting flag stays set")
		var order_list: Dictionary = order.panel.lists[0]
		var cursor_before := int(order_list.get("cursor", 0))
		scene.call("_input", _key(KEY_DOWN))
		await process_frame
		_check(int(order_list.get("cursor", 0)) == cursor_before + 1
			and not over.is_choice(),
			"order input stays on the overlay and the choice stays closed")
		var ordered_ids: Array = []
		for entry in order_list["entries"]:
			ordered_ids.append(int(entry.get("id", -1)))
		order_list["held"] = 0
		order_list["cursor"] = 1
		order.handle_key(_key(KEY_ENTER))
		order_list["cursor"] = (order_list["entries"] as Array).size()
		order.handle_key(_key(KEY_ENTER))
		await create_timer(0.8).timeout
		await _frames(10)
		snap = runtime.get_snapshot()
		_check(bool(snap.get("shootout_active", false)),
			"penalties start the shootout from the break")
		_check(not bool(snap.get("shootout_order_pending", true)),
			"the series clears the client waiting flag")
		var started_order: Array = runtime.get_shootout_order(0)
		_check(not started_order.is_empty()
			and int(started_order[0].get("id", -1)) == ordered_ids[1],
			"the series starts with the reordered first taker")
		_check(not over.is_open(), "the choice screen closes when the series starts")

	# Restart, then CLASSIC resumes the match after the break.
	scene.call("_start_fresh_match")
	await _frames(10)
	runtime.debug_force_phase_break(3)
	await _frames(10)
	_check(over.is_choice(), "the choice reopens on a fresh level 90:00")
	scene.call("_input", _key(KEY_ENTER))
	await _frames(10)
	snap = runtime.get_snapshot()
	_check(not bool(snap.get("paused", true)), "classic unpauses the match")
	_check(not bool(snap.get("phase_break", true)), "classic clears the period break")
	_check(not bool(snap.get("shootout_active", false)),
		"classic does not start the series")
	_check(not over.is_open(), "the choice screen closes after classic")

	# DRAW accepts the draw and lands on the result screen.
	runtime.debug_force_phase_break(3)
	await _frames(10)
	scene.call("_input", _key(KEY_DOWN))
	scene.call("_input", _key(KEY_RIGHT))
	scene.call("_input", _key(KEY_ENTER))
	await _frames(10)
	_check(bool(runtime.get_snapshot().get("game_over", false)),
		"draw ends the match")
	_check(over.is_open() and not over.is_choice(), "draw shows the result screen")
	_check(over.result.tiles().size() == 4
		and over.result.tiles()[1].title == "RESTART MATCH",
		"the result screen carries the live tiles")

	# RESTART MATCH starts a fresh match with the same package and drops the
	# previous match's committed plan from the pause preview.
	var pause = scene.get("pause_menu")
	var stale: Array = []
	for index in 11:
		stale.append({"name": "STALE%d" % index, "role": "CM",
			"position": Vector2.ZERO, "rating": 50})
	pause.set_plan_lineups({0: stale})
	over.result.call("_on_tile_pressed", "restart")
	await _frames(10)
	_check(not bool(runtime.get_snapshot().get("game_over", true)),
		"restart match starts a fresh match")
	_check(not over.is_open(), "restart closes the result screen")
	_check((pause.get("_plan_lineups") as Dictionary).is_empty(),
		"restart clears the previous plan XI")

	# 120' draw: the referee parks the series (shootout_order_pending) instead
	# of starting it. The host orders, cannot back out, and READY starts it.
	runtime.debug_park_shootout_order()
	await _frames(10)
	snap = runtime.get_snapshot()
	_check(bool(snap.get("shootout_order_pending", false)),
		"the 120' park is carried by the snapshot")
	_check(order.is_open(),
		"the parked series opens the order screen")
	var parked_list: Dictionary = order.panel.lists[0]
	var parked_count := (parked_list["entries"] as Array).size()
	order.handle_key(_key(KEY_ESCAPE))
	_check(order.is_open() and bool(snap.get("shootout_order_pending", false)),
		"Esc cannot cancel the 120' order screen")
	parked_list["cursor"] = parked_count
	order.handle_key(_key(KEY_ENTER))
	await create_timer(0.8).timeout
	await _frames(10)
	snap = runtime.get_snapshot()
	_check(bool(snap.get("shootout_active", false))
		and not bool(snap.get("shootout_order_pending", true)),
		"READY starts the parked series")
	await create_timer(0.3).timeout
	_check(not order.is_open(), "the order screen closes when the series starts")
	scene.call("_start_fresh_match")
	await _frames(10)

	# ADVANCE closes the result screen and leaves for the main menu (the close is
	# animated in the app; headless swaps instantly).
	runtime.debug_force_game_over()
	await _frames(10)
	_check(over.is_open() and not over.is_choice(), "the result screen reopens after a game over")
	over.result.call("_on_tile_pressed", "advance")
	await _frames(20)
	# The overlay itself is hidden by the animated close (not asserted headless:
	# this harness keeps the scene mounted); the swap proves the close completed.
	_check(current_scene != null and current_scene.name == "MainMenu",
		"advance returns to the main menu")

	_finish()


func _frames(count: int) -> void:
	for i in count:
		await process_frame


# Routing predicate only: the host latches the next period, a thin client has
# the host's match phase instead (3 = extra time).
func _check_routing() -> void:
	var host := {"phase_break_pending": true, "phase_break_next_phase": 3,
		"match_phase": 3, "score0": 1, "score1": 1}
	_check(GpfSliceScript.choice_needed(host), "a latched level 90:00 wants the choice")
	_check(not GpfSliceScript.choice_needed({
		"phase_break_pending": true, "phase_break_next_phase": 2,
		"match_phase": 2, "score0": 1, "score1": 1}),
		"a latched level half-time does not")
	var client := {"phase_break": true, "phase_break_next_phase": 0,
		"match_phase": 3, "score0": 1, "score1": 1}
	_check(GpfSliceScript.choice_needed(client),
		"a thin client with no latch routes by its match phase")
	_check(not GpfSliceScript.choice_needed({
		"phase_break": true, "phase_break_next_phase": 0,
		"match_phase": 2, "score0": 0, "score1": 0}),
		"a thin client at a level half-time stays on the break screen")
	_check(not GpfSliceScript.choice_needed({
		"phase_break": true, "phase_break_next_phase": 0,
		"match_phase": 3, "score0": 2, "score1": 1}),
		"a thin client with a winner goes to extra time")
	_check(not GpfSliceScript.choice_needed({
		"phase_break": true, "phase_break_next_phase": 0,
		"match_phase": 3, "score0": 1, "score1": 1, "game_over": true}),
		"a finished match never wants the choice")


func _key(code: int) -> InputEventKey:
	var event := InputEventKey.new()
	event.keycode = code
	event.pressed = true
	return event


func _check(condition: bool, message: String) -> void:
	if condition:
		print("  ok: ", message)
	else:
		failures.append(message)
		print("  FAIL: ", message)


func _finish() -> void:
	if failures.is_empty():
		print("CHECK PASS: gpf result flow")
		quit(0)
	else:
		print("CHECK FAIL: ", failures[0])
		quit(1)
