extends SceneTree
# Headless regression check for set-piece charge hold and camera release:
#   - Holding a kick button past 500 ms during a set piece does NOT start the
#     run-up or release the set-piece camera; full charge can be reached.
#   - On release, the taker runs up to the ball while the set-piece camera stays
#     frozen until the ball is actually struck (then switches to broadcast for
#     corners/goal kicks/free-kick passes, or holds 1.5 s for free-kick shots
#     and penalties).
#
# Run: godot --headless --path . -s res://tests/check_gpf_setpiece_hold.gd

const MatchPackageFixture := preload("res://tests/match_package_fixture.gd")

const BTN_HIGH_PASS := 5
const BTN_SHORT_PASS := 6
const BTN_SHOT := 7

const SP_GOAL_KICK := 2
const SP_FREE_KICK := 3
const SP_CORNER := 4
const SP_PENALTY := 6

var failures: Array[String] = []
var runtime: Node


func _init() -> void:
	call_deferred("_run")


func _check(condition: bool, message: String) -> void:
	if condition:
		print("  ok: ", message)
	else:
		failures.append(message)
		print("  FAIL: ", message)


func _step(n: int) -> Dictionary:
	runtime.step_fixed(n)
	return runtime.get_snapshot()


func _force_live_set_piece(sp_type: int, team: int = 0) -> Dictionary:
	runtime.debug_force_set_piece(sp_type, team)
	var snap: Dictionary = runtime.get_snapshot()
	for i in 500:
		snap = _step(10)
		if int(snap.get("referee_set_piece", -1)) == sp_type and bool(snap.get("in_set_piece", false)):
			return snap
	return snap


func _run() -> void:
	var data_root := TeamCatalog.new().resolve_data_root()
	var package := MatchPackageFixture.build("", 7633, 8590, {"duration": 0.0})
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
	runtime.set("match_duration", 0.0)
	runtime.set("data_root", data_root)
	if not bool(runtime.set_match_package(package)):
		print("CHECK FAIL: match package rejected: ", runtime.get_last_error())
		quit(1)
		return
	get_root().add_child(runtime)
	runtime.start_runtime_now()
	if not bool(runtime.is_runtime_ready()):
		print("CHECK FAIL: runtime did not start: ", runtime.get_last_error())
		quit(1)
		return
	runtime.set_controller_setup([{"side": -1, "kind": "keyboard", "slot": -1}])
	runtime.restart_match()
	_step(30)

	# Enter open play first so debug_force_set_piece behaves identically to live match.
	var ids: Array = runtime.get_player_ids()
	var outfield := -1
	for entry in ids:
		if int(entry.get("team", -1)) == 0 and String(entry.get("role", "")) == "player":
			outfield = int(entry.get("id", -1))
			break
	_check(outfield >= 0, "human outfield exists")
	if outfield >= 0:
		runtime.start_open_play(outfield)
		_step(80)
		_test_hold_and_release("corner high pass", SP_CORNER, BTN_HIGH_PASS, 85, 0.75, false)
		_test_hold_and_release("goal kick high pass", SP_GOAL_KICK, BTN_HIGH_PASS, 85, 0.75, false)
		_test_hold_and_release("free kick shot", SP_FREE_KICK, BTN_SHOT, 80, 0.95, true)
		_test_hold_and_release("penalty shot", SP_PENALTY, BTN_SHOT, 80, 0.95, true)

	if failures.is_empty():
		print("CHECK PASS: set-piece hold and camera timing")
		quit(0)
	else:
		for failure in failures:
			print("CHECK FAIL: ", failure)
		quit(1)


func _test_hold_and_release(label: String, sp_type: int, button: int,
		hold_ticks: int, min_charge: float, expects_post_strike_hold: bool) -> void:
	print("-- ", label, " --")
	var snap := _force_live_set_piece(sp_type, 0)
	_check(bool(snap.get("in_set_piece", false)) and int(snap.get("referee_set_piece", -1)) == sp_type,
		"%s reached live set piece" % label)
	var taker := int(snap.get("referee_taker", -1))
	_check(taker >= 0, "%s has a valid taker" % label)
	if taker < 0:
		return

	# Settle a few ticks so initial position and set-piece camera are steady.
	snap = _step(5)
	var start_pos: Vector3 = runtime.get_player_pose(taker).get("pos", Vector3.ZERO)
	var sp_cam: Vector3 = snap.get("camera_pos", Vector3.ZERO)

	# Hold button well past 500 ms (50 ticks).
	runtime.set_button(button, true)
	snap = _step(hold_ticks)
	var held_pos: Vector3 = runtime.get_player_pose(taker).get("pos", Vector3.ZERO)
	var held_cam: Vector3 = snap.get("camera_pos", Vector3.ZERO)
	var held_charge := float(snap.get("charge_ratio", 0.0))

	_check(bool(snap.get("in_set_piece", false)),
		"%s stays in set piece while button held %d ms" % [label, hold_ticks * 10])
	_check(held_pos.distance_to(start_pos) < 0.25,
		"%s taker waits before release (moved %.2f m)" % [label, held_pos.distance_to(start_pos)])
	_check(held_charge >= min_charge,
		"%s reaches high charge while held (%.2f >= %.2f)" % [label, held_charge, min_charge])
	_check(held_cam.distance_to(sp_cam) < 0.05,
		"%s camera stays on set-piece view while held (drift %.2f m)" % [label, held_cam.distance_to(sp_cam)])

	# Release button: taker runs up, camera stays frozen until ball is struck.
	runtime.set_button(button, false)
	var struck := false
	var saw_runup_cam_hold := false
	var strike_ticks := 0
	for i in 300:
		snap = _step(2)
		strike_ticks += 2
		var cam_now: Vector3 = snap.get("camera_pos", Vector3.ZERO)
		if bool(snap.get("in_set_piece", false)):
			if strike_ticks >= 10:
				saw_runup_cam_hold = cam_now.distance_to(sp_cam) < 0.05
		else:
			struck = true
			break

	_check(struck, "%s taker executes kick after release (%d ms)" % [label, strike_ticks * 10])
	_check(saw_runup_cam_hold, "%s camera stays on set-piece view during run-up" % label)

	var after_strike_cam: Vector3 = snap.get("camera_pos", Vector3.ZERO)
	if expects_post_strike_hold:
		# Free-kick shot / penalty: hold set-piece camera after strike (unless goal already scored).
		if not bool(snap.get("goal_scored", false)):
			var mid := _step(30)
			if not bool(mid.get("goal_scored", false)):
				var mid_cam: Vector3 = mid.get("camera_pos", Vector3.ZERO)
				_check(mid_cam.distance_to(sp_cam) < 0.05,
					"%s camera holds view after strike (drift %.2f m)" % [label, mid_cam.distance_to(sp_cam)])
		var later := _step(150)
		var later_cam: Vector3 = later.get("camera_pos", Vector3.ZERO)
		_check(later_cam.distance_to(sp_cam) > 1.0,
			"%s camera returns to broadcast after hold (moved %.2f m)" % [label, later_cam.distance_to(sp_cam)])
	else:
		# Corner / goal kick: release to broadcast right after ball strike.
		var post := _step(4)
		var post_cam: Vector3 = post.get("camera_pos", Vector3.ZERO)
		_check(after_strike_cam.distance_to(sp_cam) > 0.5 or post_cam.distance_to(sp_cam) > 0.5,
			"%s camera switches to broadcast on strike (moved %.2f m)" % [label, post_cam.distance_to(sp_cam)])
