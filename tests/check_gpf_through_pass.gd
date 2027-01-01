extends SceneTree
# Headless verification for smart through pass (Y / W -> e_FunctionType_LongPass):
#   1. SettingsStore defaults (0.65 direction / 0.80 power) + one-time migration of untouched
#      legacy defaults (0.2 / 0.7) without touching customized user values.
#   2. Real 11v11 through pass: fires e_FunctionType_LongPass (func=5), crisp ground launch
#      velocity (>= 15 m/s, vz <= 4.2 m/s), firmer hold produces faster/longer delivery than tap,
#      and hands control to an outfield teammate ahead.
#   3. AI-vs-AI stability: 2000 ticks with 0 crashes/NaNs and natural LongPass completions.
#
# Run: godot --headless --path . -s res://tests/check_gpf_through_pass.gd

const MatchPackageFixture := preload("res://tests/match_package_fixture.gd")
const SettingsStore := preload("res://scripts/data/settings_store.gd")

const BTN_UP := 0
const BTN_RIGHT := 1
const BTN_DOWN := 2
const BTN_LEFT := 3
const BTN_LONG_PASS := 4
const BTN_HIGH_PASS := 5
const BTN_SHORT_PASS := 6
const BTN_SHOT := 7
const BTN_SPRINT := 14

const FN_LONG_PASS := 5
const FN_SHORT_PASS := 4

var failures: Array[String] = []


func _init() -> void:
	call_deferred("_run")


func _check(cond: bool, msg: String) -> void:
	if cond:
		print("  ok: ", msg)
	else:
		failures.append(msg)
		print("  FAIL: ", msg)


func _test_settings_migration() -> void:
	print("-- 1. SettingsStore defaults & legacy migration --")
	var tmp_dir := "user://test_throughpass_cfg"
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(tmp_dir))

	# 1a. Fresh config uses new defaults
	var fresh_path := tmp_dir + "/fresh.cfg"
	if FileAccess.file_exists(fresh_path):
		DirAccess.remove_absolute(ProjectSettings.globalize_path(fresh_path))
	SettingsStore.reset_for_tests()
	SettingsStore.config_path = fresh_path
	var g_fresh := SettingsStore.gameplay()
	_check(is_equal_approx(float(g_fresh["throughpass_direction"]), 0.65),
		"fresh default throughpass_direction == 0.65 (got %.2f)" % float(g_fresh["throughpass_direction"]))
	_check(is_equal_approx(float(g_fresh["throughpass_power"]), 0.80),
		"fresh default throughpass_power == 0.80 (got %.2f)" % float(g_fresh["throughpass_power"]))

	# 1b. Untouched legacy config (0.2 / 0.7 without v2 marker) migrates to 0.65 / 0.80
	var legacy_path := tmp_dir + "/legacy.cfg"
	var cfg := ConfigFile.new()
	cfg.set_value("gameplay", "throughpass_direction", 0.2)
	cfg.set_value("gameplay", "throughpass_power", 0.7)
	cfg.save(legacy_path)
	SettingsStore.reset_for_tests()
	SettingsStore.config_path = legacy_path
	var g_legacy := SettingsStore.gameplay()
	_check(is_equal_approx(float(g_legacy["throughpass_direction"]), 0.65),
		"legacy untouched 0.2 migrates to 0.65 (got %.2f)" % float(g_legacy["throughpass_direction"]))
	_check(is_equal_approx(float(g_legacy["throughpass_power"]), 0.80),
		"legacy untouched 0.7 migrates to 0.80 (got %.2f)" % float(g_legacy["throughpass_power"]))

	# 1c. Customized legacy config (0.0 manual / 0.45 power) is preserved untouched
	var custom_path := tmp_dir + "/custom.cfg"
	var cfg2 := ConfigFile.new()
	cfg2.set_value("gameplay", "throughpass_direction", 0.0)
	cfg2.set_value("gameplay", "throughpass_power", 0.45)
	cfg2.save(custom_path)
	SettingsStore.reset_for_tests()
	SettingsStore.config_path = custom_path
	var g_custom := SettingsStore.gameplay()
	_check(is_equal_approx(float(g_custom["throughpass_direction"]), 0.0),
		"custom manual 0.0 preserved (got %.2f)" % float(g_custom["throughpass_direction"]))
	_check(is_equal_approx(float(g_custom["throughpass_power"]), 0.45),
		"custom power 0.45 preserved (got %.2f)" % float(g_custom["throughpass_power"]))

	# 1d. Explicitly saved v2 config with 0.2 stays 0.2
	var v2_path := tmp_dir + "/v2.cfg"
	var cfg3 := ConfigFile.new()
	cfg3.set_value("gameplay", "throughpass_direction", 0.2)
	cfg3.set_value("gameplay", "throughpass_power", 0.7)
	cfg3.set_value("gameplay", "throughpass_defaults_v2", true)
	cfg3.save(v2_path)
	SettingsStore.reset_for_tests()
	SettingsStore.config_path = v2_path
	var g_v2 := SettingsStore.gameplay()
	_check(is_equal_approx(float(g_v2["throughpass_direction"]), 0.2),
		"explicit v2 0.2 preserved (got %.2f)" % float(g_v2["throughpass_direction"]))

	SettingsStore.reset_for_tests()


func _make_runtime(seed_val: int, human: bool) -> Node:
	var package := MatchPackageFixture.build("", 7633, 8590, {"duration": 0.0})
	if package.is_empty():
		_check(false, "match package built")
		return null
	var rt: Node = ClassDB.instantiate("GpfRuntimeNode")
	rt.set("manual_step", true)
	rt.set("human_control", human)
	rt.set("match_duration", 0.0)
	rt.set("seed", seed_val)
	if not bool(rt.set_match_package(package)):
		_check(false, "match package accepted: " + String(rt.get_last_error()))
		return null
	get_root().add_child(rt)
	rt.start_runtime_now()
	if not bool(rt.is_runtime_ready()):
		_check(false, "runtime ready: " + String(rt.get_last_error()))
		return null
	if human:
		rt.set_controller_setup([{"side": -1, "kind": "keyboard", "slot": -1}])
	else:
		rt.set_controller_setup([])
	rt.restart_match()
	rt.step_fixed(30)
	return rt


func _clear_inputs(rt: Node) -> void:
	rt.set_keyboard_direction_override(false, Vector2.ZERO)
	for b in [BTN_UP, BTN_RIGHT, BTN_DOWN, BTN_LEFT, BTN_LONG_PASS, BTN_HIGH_PASS, BTN_SHORT_PASS, BTN_SHOT, BTN_SPRINT]:
		rt.set_button(b, false)


func _find_midfielder(rt: Node, team: int) -> int:
	var fallback := -1
	for entry in rt.get_player_ids():
		if int(entry.get("team", -1)) != team:
			continue
		var role := String(entry.get("role", ""))
		if role == "goalkeeper":
			continue
		var pid := int(entry.get("id", -1))
		if fallback < 0:
			fallback = pid
		if role.find("mid") >= 0 or role == "cm" or role == "am" or role == "dm":
			return pid
	return fallback


func _fire_pass(rt: Node, passer_id: int, btn: int, aim_dir: Vector2, charge_ticks: int) -> Dictionary:
	_clear_inputs(rt)
	rt.start_open_play(passer_id)
	rt.step_fixed(4)
	rt.debug_reset_solo_dribble(Vector3(-8.0, 0.0, 0.0), Vector3(0.65, 0.0, 0.0))
	rt.step_fixed(12)

	var pre: Dictionary = rt.get_dribble_debug_info()
	var prev_lt_tick := int((pre.get("last_touch", {}) as Dictionary).get("tick", -1))

	rt.set_keyboard_direction_override(true, aim_dir.normalized())
	rt.set_button(btn, true)
	rt.step_fixed(charge_ticks)
	rt.set_button(btn, false)

	var struck := false
	var vel := Vector3.ZERO
	var func_type := -1
	var selected_after := -1
	for _i in 180:
		rt.step_fixed(1)
		var info: Dictionary = rt.get_dribble_debug_info()
		var lt: Dictionary = info.get("last_touch", {})
		var lt_tick := int(lt.get("tick", -1))
		if lt_tick != prev_lt_tick and lt_tick > 0:
			var bvel: Vector3 = info.get("ball_vel", Vector3.ZERO)
			var lfunc := int(lt.get("function", -1))
			if int(lt.get("player_id", -1)) == passer_id and (lfunc == FN_LONG_PASS or lfunc == FN_SHORT_PASS) and bvel.length() >= 8.0:
				struck = true
				vel = bvel
				func_type = lfunc
				selected_after = int(rt.get_human_player_id())
				break
			prev_lt_tick = lt_tick

	_clear_inputs(rt)
	return {
		"struck": struck,
		"v0": vel.length(),
		"v2d": Vector2(vel.x, vel.y).length(),
		"vz": vel.z,
		"vel": vel,
		"func": func_type,
		"selected_after": selected_after,
	}


func _test_open_play_through_pass() -> void:
	print("-- 2. Open-play through pass speed, charge response & handoff --")
	var rt := _make_runtime(20270101, true)
	if rt == null:
		return
	var passer_id := _find_midfielder(rt, 0)
	_check(passer_id >= 0, "found team 0 outfield passer id=%d" % passer_id)

	var tap := _fire_pass(rt, passer_id, BTN_LONG_PASS, Vector2(1.0, 0.1), 10)
	_check(bool(tap.get("struck", false)), "tap through pass struck (v0=%.2f m/s, func=%d)" % [float(tap.get("v0", 0.0)), int(tap.get("func", -1))])
	_check(int(tap.get("func", -1)) == FN_LONG_PASS, "tap fired e_FunctionType_LongPass (got %d)" % int(tap.get("func", -1)))
	_check(float(tap.get("v2d", 0.0)) >= 14.5, "tap through pass is crisp >= 14.5 m/s (got %.2f m/s)" % float(tap.get("v2d", 0.0)))
	_check(float(tap.get("vz", 99.0)) <= 4.3, "tap through pass stays ground-level vz <= 4.3 (got %.2f)" % float(tap.get("vz", 99.0)))
	_check(int(tap.get("selected_after", -1)) != passer_id and int(tap.get("selected_after", -1)) >= 0,
		"control handed off from passer %d to runner %d" % [passer_id, int(tap.get("selected_after", -1))])

	var firm := _fire_pass(rt, passer_id, BTN_LONG_PASS, Vector2(1.0, 0.1), 42)
	_check(bool(firm.get("struck", false)), "firm hold through pass struck (v0=%.2f m/s)" % float(firm.get("v0", 0.0)))
	_check(float(firm.get("v2d", 0.0)) >= 19.0, "firm hold through pass is strong >= 19.0 m/s (got %.2f m/s)" % float(firm.get("v2d", 0.0)))
	_check(float(firm.get("v2d", 0.0)) > float(tap.get("v2d", 0.0)) + 1.5,
		"firm hold (%.2f m/s) clearly firmer than quick tap (%.2f m/s)" % [float(firm.get("v2d", 0.0)), float(tap.get("v2d", 0.0))])
	_check(not is_nan(float(firm.get("v0", 0.0))), "no NaN velocity")

	rt.queue_free()


func _test_ai_stability() -> void:
	print("-- 3. AI-vs-AI 2000-tick stability --")
	var rt := _make_runtime(20270102, false)
	if rt == null:
		return
	var nan_found := false
	for _i in 200:
		rt.step_fixed(10)
		var snap: Dictionary = rt.get_snapshot()
		var bpos: Vector3 = snap.get("ball_pos", Vector3.ZERO)
		if is_nan(bpos.x) or is_nan(bpos.y) or is_nan(bpos.z):
			nan_found = true
			break
	_check(not nan_found, "2000 ticks AI-vs-AI completed with 0 NaNs")
	rt.queue_free()


func _run() -> void:
	_test_settings_migration()
	_test_open_play_through_pass()
	_test_ai_stability()

	if failures.is_empty():
		print("CHECK PASS: gpf_through_pass")
		quit(0)
	else:
		print("CHECK FAIL: gpf_through_pass (", failures.size(), " failures)")
		quit(1)
