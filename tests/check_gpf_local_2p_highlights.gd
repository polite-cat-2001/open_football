extends SceneTree
# Headless check for the selected-player highlight rule:
# - a LAN host/client only sees its own selected player (owner id filter);
# - a local 2P match sees both teams' selected players.
#
# Run:  godot --headless --path . -s res://tests/check_gpf_local_2p_highlights.gd

const DATA_ROOT := "C:/Users/Egor/Desktop/projects/open_football_career/data"
const MatchPackageFixture := preload("res://tests/match_package_fixture.gd")
const HOME_ID := 4941
const AWAY_ID := 4035

var failures: Array[String] = []
var runtime: Node


func _init() -> void:
	var package := MatchPackageFixture.build(DATA_ROOT, HOME_ID, AWAY_ID, {"duration": 0.0})
	if package.is_empty():
		print("CHECK FAIL: match package could not be built")
		quit(1)
		return
	runtime = ClassDB.instantiate("GpfRuntimeNode")
	if runtime == null:
		print("CHECK FAIL: GpfRuntimeNode is not registered")
		quit(1)
		return
	runtime.set("manual_step", true)
	runtime.set("human_control", true)
	runtime.set("data_root", DATA_ROOT)
	if not runtime.set_match_package(package):
		print("CHECK FAIL: set_match_package failed: ", runtime.get_last_error())
		quit(1)
		return
	get_root().add_child(runtime)
	runtime.start_runtime_now()
	if not runtime.is_runtime_ready():
		print("CHECK FAIL: runtime did not start: ", runtime.get_last_error())
		quit(1)
		return

	_run()
	if failures.is_empty():
		print("CHECK PASS: local 2P highlights")
		quit(0)
	else:
		for failure in failures:
			print("CHECK FAIL: ", failure)
		quit(1)


func _check(condition: bool, message: String) -> void:
	if condition:
		print("  ok: ", message)
	else:
		failures.append(message)
		print("  FAIL: ", message)


func _run() -> void:
	var slot := int(runtime.register_gamepad(0))
	_check(slot >= 0, "a shell gamepad can be registered")
	if slot < 0:
		return
	runtime.set_controller_setup([
		{"side": -1, "kind": "keyboard", "slot": -1},
		{"side": 1, "kind": "gamepad", "slot": slot},
	])
	_check(bool(runtime.restart_match()), "the local 2P match starts")

	var human_ids: Array = runtime.get_human_player_ids()
	_check(human_ids.size() == 2, "local 2P highlights both selected players")
	if human_ids.size() != 2:
		return
	_check(int(human_ids[0]) != int(human_ids[1]), "the two highlights are different players")

	var by_team := {}
	var owned := 0
	for entry in runtime.get_player_ids():
		if int(entry.get("owner_id", -1)) == 0:
			owned += 1
			by_team[int(entry.get("team", -1))] = int(entry.get("id", -1))
	_check(owned == 2, "both local gamers are owned by the local peer")
	_check(by_team.has(0) and by_team.has(1), "one selected player per team is marked controlled")
	_check(int(human_ids[0]) == int(by_team.get(0, -1)) or int(human_ids[0]) == int(by_team.get(1, -1)),
		"get_human_player_id returns one of the two controlled players")
	_check(int(runtime.get_human_team_id()) >= 0, "the human team resolves")
	_check(str(runtime.debug_human_device()) != "", "the human device resolves")

	# Half-time must keep both local devices bound (local 2P regression).
	# Take the opening kickoff with the keyboard first, then skip to 45:00.
	var guard := 0
	var snap: Dictionary = runtime.get_snapshot()
	while guard < 2000 and not (bool(snap.get("in_play", false))
			and bool(snap.get("in_set_piece", false))):
		runtime.step_fixed(10)
		guard += 10
		snap = runtime.get_snapshot()
	var taker := int(snap.get("referee_taker", -1))
	if taker > 0 and int(snap.get("referee_team", -1)) == 0:
		runtime.select_player(taker)
		runtime.set_button(6, true)
		runtime.step_fixed(5)
		runtime.set_button(6, false)
	guard = 0
	snap = runtime.get_snapshot()
	while guard < 3000 and not (bool(snap.get("in_play", false))
			and not bool(snap.get("in_set_piece", false))):
		runtime.step_fixed(10)
		guard += 10
		snap = runtime.get_snapshot()
	_check(bool(snap.get("in_play", false)) and not bool(snap.get("in_set_piece", false)),
		"open play before the break")
	runtime.debug_skip_to_period_end()
	guard = 0
	snap = runtime.get_snapshot()
	while guard < 8000 and not bool(snap.get("phase_break_pending", false)):
		runtime.step_fixed(10)
		guard += 10
		snap = runtime.get_snapshot()
	_check(bool(snap.get("phase_break_pending", false)), "the half-time latch arrives")
	runtime.begin_phase_break()
	runtime.continue_after_phase_break()
	guard = 0
	snap = runtime.get_snapshot()
	while guard < 4000 and not (bool(snap.get("in_play", false))
			and bool(snap.get("in_set_piece", false))):
		runtime.step_fixed(10)
		guard += 10
		snap = runtime.get_snapshot()
	if int(snap.get("referee_team", -1)) == 1 and int(snap.get("referee_taker", -1)) > 0:
		runtime.select_player(int(snap.get("referee_taker", -1)))
		runtime.set_gamepad_button(slot, 0, true)
		runtime.step_fixed(5)
		runtime.set_gamepad_button(slot, 0, false)
	guard = 0
	snap = runtime.get_snapshot()
	while guard < 4000 and not (bool(snap.get("in_play", false))
			and not bool(snap.get("in_set_piece", false))):
		runtime.step_fixed(10)
		guard += 10
		snap = runtime.get_snapshot()
	_check(bool(snap.get("in_play", false)) and not bool(snap.get("in_set_piece", false)),
		"open play after the second-half kickoff")
	var pad_id := -1
	for entry in runtime.get_player_ids():
		if int(entry.get("team", -1)) == 1 and int(entry.get("owner_id", -1)) == 0:
			pad_id = int(entry.get("id", -1))
			break
	_check(pad_id > 0, "the gamepad player survives the break")
	if pad_id > 0:
		var before: Vector3 = runtime.get_player_pose(pad_id).get("pos", Vector3.ZERO)
		runtime.set_gamepad_axis(slot, 1, -1.0)
		runtime.step_fixed(100)
		runtime.set_gamepad_axis(slot, 1, 0.0)
		runtime.step_fixed(10)
		var after: Vector3 = runtime.get_player_pose(pad_id).get("pos", Vector3.ZERO)
		_check((after - before).length() > 0.5,
			"the gamepad moves its player after the break (%.2f)"
			% (after - before).length())
