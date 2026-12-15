extends SceneTree
# Headless test for CareerYouthGrowth: monthly growth toward POT, full speed in
# academy, available_matches increment in CareerCondition.apply_match_outcome,
# playtime-weighted growth after promotion, market_value sync, and DB players untouched.
# Run: godot --headless --path . -s res://tests/check_career_youth_growth.gd

var failures: Array[String] = []


func _init() -> void:
	call_deferred("_run")


func _check(condition: bool, message: String) -> void:
	if condition:
		print("  ok: ", message)
	else:
		failures.append(message)
		print("  FAIL: ", message)


func _finish() -> void:
	print("== check_career_youth_growth: ", "PASS" if failures.is_empty() else "FAIL",
		" (", failures.size(), " failures) ==")
	quit(0 if failures.is_empty() else 1)


func _run() -> void:
	var catalog := TeamCatalog.new()
	_check(catalog.load_data_root(), "catalog opens the database: " + catalog.error)
	if not catalog.is_loaded():
		_finish()
		return

	var career := CareerFactory.create(catalog, 131, "Growth Manager", 189, 404)
	_check(career != null, "career is created")
	if career == null:
		_finish()
		return
	career.balance = 50_000_000

	var starters: Array = career.data["youth_academy"]["players"]
	var acad_pid := str((starters[0] as Dictionary)["player_id"])
	var high_play_pid := str((starters[1] as Dictionary)["player_id"])
	var low_play_pid := str((starters[2] as Dictionary)["player_id"])

	# Give all 3 identical baseline stats, OVR=55, POT=88, age=16 so growth is directly comparable.
	for pid in [acad_pid, high_play_pid, low_play_pid]:
		var g := CareerPlayers.raw_generated(career, pid)
		g["birth_date"] = "2010-01-01"
		g["pot"] = 88.0
		g["career_role"] = "CM"
		g["role"] = "CM"
		g["archetype"] = "playmaker"
		for k in PlayerStats.STAT_NAMES:
			g["stats"][k] = 55.0
		g["overall"] = 55.0
		g["base_stat"] = 0.55
		g["market_value"] = CareerYouthGenerator.market_value(55.0, 16)
		g["last_growth_date"] = career.date

	# Keep acad_pid in academy; promote high_play_pid and low_play_pid to senior squad.
	_check(bool(CareerYouthAcademy.promote_to_first_team(career, catalog, high_play_pid).get("ok", false)),
		"high-playtime prospect promoted")
	_check(bool(CareerYouthAcademy.promote_to_first_team(career, catalog, low_play_pid).get("ok", false)),
		"low-playtime prospect promoted")

	# Simulate 6 matches through CareerCondition.apply_match_outcome:
	# high_play_pid starts all 6 (540 min), low_play_pid sits unused (0 min).
	var high_p := CareerPlayers.by_id(career, catalog, high_play_pid, false)
	var low_p := CareerPlayers.by_id(career, catalog, low_play_pid, false)
	var slots: Array = [{"position": "CM", "player": high_p}]
	for idx in range(10):
		var dbp := catalog.career_player(int(career.player_ids[idx]), false)
		slots.append({"position": "GK" if idx == 0 else "CB", "player": dbp})
	var setup := {
		"home": true,
		"home_lineup": {"slots": slots, "bench": [low_p]},
		"away_lineup": {"slots": [], "bench": []},
	}
	for m in range(6):
		CareerCondition.apply_match_outcome(
			career, {"id": "gm-%d" % m, "date": career.date}, setup,
			{"score": {"home": 1, "away": 0}, "events": []}, career.league_id)

	var high_state: Dictionary = career.data["player_state"][high_play_pid]
	var low_state: Dictionary = career.data["player_state"][low_play_pid]
	_check(int(high_state.get("available_matches", 0)) == 6
		and int(low_state.get("available_matches", 0)) == 6,
		"apply_match_outcome increments available_matches for available squad players")

	# Real DB player baseline value/overall check.
	var real_pid := str(career.player_ids[0])
	var real_before := catalog.career_player(int(real_pid), true)

	# Grow 6 months (180 days).
	var val_before := int(career.player_values[high_play_pid])
	var after_6m := CareerSearch.add_days(career.date, 180)
	var grown_count := CareerYouthGrowth.process_due(career, after_6m)
	_check(grown_count >= 3, "CareerYouthGrowth processes active generated players (%d)" % grown_count)

	var ovr_acad := float(CareerPlayers.raw_generated(career, acad_pid)["overall"])
	var ovr_high := float(CareerPlayers.raw_generated(career, high_play_pid)["overall"])
	var ovr_low := float(CareerPlayers.raw_generated(career, low_play_pid)["overall"])
	_check(ovr_acad > 57.0 and ovr_acad < 88.0,
		"academy prospect grows at full speed without playtime penalty (55.0 -> %.1f)" % ovr_acad)
	_check(ovr_high > ovr_acad and ovr_acad > ovr_low and ovr_low > 55.5,
		"playtime weights senior growth cleanly (high=%.1f > acad=%.1f > low=%.1f)" % [
			ovr_high, ovr_acad, ovr_low])
	_check(int(career.player_values[high_play_pid]) > val_before,
		"growth synchronously updates market_value and career.player_values (%d -> %d)" % [
			val_before, int(career.player_values[high_play_pid])])

	# Real DB players are never modified by CareerYouthGrowth.
	var real_after := catalog.career_player(int(real_pid), true)
	_check(is_equal_approx(float(real_before["overall"]), float(real_after["overall"]))
		and not CareerPlayers.is_generated(career, real_pid),
		"real DB players are untouched by CareerYouthGrowth")

	_finish()
