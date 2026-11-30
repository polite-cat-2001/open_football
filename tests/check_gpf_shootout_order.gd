extends SceneTree
# Headless check for the host/P1 penalty order (ticket 11): the bridge exposes
# the whole active squad, accepts a reordered queue, keeps the pool unchanged and
# the series starts with that order. Invalid input is rejected atomically.
#
# Run:  godot --headless --path . -s res://tests/check_gpf_shootout_order.gd

const DATA_ROOT := "C:/Users/Egor/Desktop/projects/GameplayFootball-of_port/data"
const MatchPackageFixture := preload("res://tests/match_package_fixture.gd")

var failures: Array[String] = []
var runtime: Node


func _init() -> void:
	runtime = ClassDB.instantiate("GpfRuntimeNode")
	if runtime == null:
		print("CHECK FAIL: GpfRuntimeNode is not registered")
		quit(1)
		return
	runtime.set("manual_step", true)
	runtime.set("human_control", true)
	runtime.set("match_duration", 0.0)
	runtime.set("data_root", DATA_ROOT)
	var package := MatchPackageFixture.build(DATA_ROOT, 3, 8, {"duration": 0.0})
	if package.is_empty() or not runtime.set_match_package(package):
		print("CHECK FAIL: match package could not be built")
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
		print("CHECK PASS: shootout order")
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


func _ids(entries: Array) -> Array:
	var ids: Array = []
	for entry in entries:
		ids.append(int(entry.get("id", -1)))
	return ids


func _run() -> void:
	var players: Array = runtime.get_player_ids()
	var outfield := -1
	for entry in players:
		if int(entry.get("team", -1)) == 0 and String(entry.get("role", "")) == "player":
			outfield = int(entry.get("id", -1))
			break
	_check(outfield >= 0, "a human outfield exists")
	if outfield < 0:
		return
	runtime.start_open_play(outfield)
	runtime.step_fixed(120)

	var default_entries: Array = runtime.get_shootout_order(0)
	var default_order := _ids(default_entries)
	_check(default_order.size() >= 5, "the default order lists the whole active squad")
	_check(not default_entries.is_empty()
		and int(default_entries[0].get("rating", 0)) > 0,
		"the order carries the player overall")
	if default_order.size() < 5:
		return
	var reordered := default_order.duplicate()
	reordered.reverse()
	_check(bool(runtime.set_shootout_order(0, reordered)), "the whole reordered squad is accepted")
	_check(_ids(runtime.get_shootout_order(0)) == reordered,
		"the bridge returns the configured order")
	_check(bool(runtime.is_shootout_order_prepared(0)),
		"a confirmed order is marked prepared")
	_check(not bool(runtime.is_shootout_order_prepared(1)),
		"a preview-only team is not prepared")
	runtime.set_shootout_order_prepared(1, true)
	_check(bool(runtime.is_shootout_order_prepared(1)),
		"the prepared flag can be mirrored")
	runtime.set_shootout_order_prepared(1, false)
	_check(not bool(runtime.is_shootout_order_prepared(1)),
		"un-readying clears the prepared flag")

	_check(not bool(runtime.set_shootout_order(0, [-1])),
		"an unknown player id is rejected")
	_check(not bool(runtime.set_shootout_order(0, [default_order[0], default_order[0]])),
		"a duplicate player id is rejected")
	var too_many: Array = default_order.duplicate()
	too_many.append(default_order[0])
	_check(not bool(runtime.set_shootout_order(0, too_many)),
		"more ids than active players are rejected")
	_check(_ids(runtime.get_shootout_order(0)) == reordered,
		"a rejected order leaves the queue untouched")

	_check(bool(runtime.start_shootout()), "start_shootout starts the series")
	runtime.step_fixed(5)
	_check(bool(runtime.get_snapshot().get("shootout_active", false)),
		"the shootout starts")
	_check(_ids(runtime.get_shootout_order(0)) == reordered,
		"StartShootout keeps the configured order")
	_check(not bool(runtime.set_shootout_order(0, [default_order[0]])),
		"the order is locked once the series is live")
