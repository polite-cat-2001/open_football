extends SceneTree
# Headless test for CareerYouthAcademy: 3-4 local starters, max 16 cap, €500/wk
# signing & wage_fund_ok, <16 promotion block, birthday promotion out of window,
# 18 y.o. PLAYER CHAT ultimatum (promote/wait/release/expire/season reset), and
# CareerSaveStore round-trip.
# Run: godot --headless --path . -s res://tests/check_career_youth_academy.gd

var failures: Array[String] = []
var _directory := ""


func _init() -> void:
	call_deferred("_run")


func _check(condition: bool, message: String) -> void:
	if condition:
		print("  ok: ", message)
	else:
		failures.append(message)
		print("  FAIL: ", message)


func _finish() -> void:
	_cleanup()
	CareerSaveStore.root_override = ""
	print("== check_career_youth_academy: ", "PASS" if failures.is_empty() else "FAIL",
		" (", failures.size(), " failures) ==")
	quit(0 if failures.is_empty() else 1)


func _run() -> void:
	_directory = "user://career_youth_academy_test_%d" % Time.get_ticks_usec()
	CareerSaveStore.root_override = _directory
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(_directory))

	var catalog := TeamCatalog.new()
	_check(catalog.load_data_root(), "catalog opens the database: " + catalog.error)
	if not catalog.is_loaded():
		_finish()
		return

	var career := CareerFactory.create(catalog, 131, "Academy Manager", 189, 303)
	_check(career != null, "career is created")
	if career == null:
		_finish()
		return

	# 1. Starter academy has 3-4 local prospects with €500/wk wage.
	var snap0 := CareerYouthAcademy.snapshot(career, catalog)
	var starters: Array = snap0.get("players", [])
	_check(starters.size() >= 3 and starters.size() <= 4,
		"new career starts with 3-4 local academy prospects (%d)" % starters.size())
	_check(int(snap0.get("wage_total", 0)) == starters.size() * CareerYouthAcademy.YOUTH_WEEKLY_WAGE,
		"academy weekly wage total equals count * €500")

	# 2. Youth wages are counted in CareerSquad.wage_fund_ok.
	var current_wages := CareerYouthAcademy.total_weekly_wages(career)
	for pid in career.player_ids:
		current_wages += int((career.player_contracts.get(str(pid), {}) as Dictionary).get("weekly_wage", 0))
	career.balance = current_wages * CareerSquad.WAGE_COVER_WEEKS
	_check(CareerSquad.wage_fund_ok(career, "", 0), "exact balance fits current senior + youth wages")
	_check(not CareerSquad.wage_fund_ok(career, "", CareerYouthAcademy.YOUTH_WEEKLY_WAGE),
		"insufficient balance blocks signing a new €500/wk academy prospect")
	career.balance = 50_000_000

	# 3. Sign from scout report, enforce 16-player cap, reject if full.
	var starter_pid := str(starters[0]["player_id"])
	var gen0 := CareerPlayers.raw_generated(career, starter_pid)
	# Force starter 0 to age 15 (1 day before 16th birthday).
	gen0["birth_date"] = CareerSearch.add_days(career.date, -(16 * 365) + 1)
	var block15 := CareerYouthAcademy.promote_to_first_team(career, catalog, starter_pid)
	_check(not bool(block15.get("ok", true)),
		"player younger than 16 cannot be promoted")

	# Move career to October (outside transfer window!) and past 16th birthday -> promotion works!
	career.data["date"] = "2026-10-15"
	gen0["birth_date"] = "2010-10-15" # Exactly 16 today
	# Check budget gate on promotion first!
	career.balance = 100
	var block_budget := CareerYouthAcademy.promote_to_first_team(career, catalog, starter_pid)
	_check(not bool(block_budget.get("ok", true))
		and str(CareerYouthAcademy.can_promote(career, catalog, starter_pid).get("reason_code", "")) == "INSUFFICIENT BUDGET",
		"promotion enforces wage_fund_ok budget check")

	career.balance = 50_000_000
	var prom := CareerYouthAcademy.promote_to_first_team(career, catalog, starter_pid)
	_check(bool(prom.get("ok", false)), "16 y.o. prospect promotes outside transfer window")
	_check(career.player_ids.has(starter_pid), "promoted player is in career.player_ids")
	var contract: Dictionary = career.player_contracts.get(starter_pid, {})
	_check(int(contract.get("years", 0)) == 3
		and str(contract.get("squad_role", "")) == "prospect"
		and int(contract.get("release_clause", 0)) > 0,
		"promoted contract has 3 years, squad_role=prospect and release_clause")
	# Verify visibility in CareerSquad.roster, CareerPlan, CareerTransfers shortlist!
	var roster := CareerSquad.roster(catalog, career, career.club_id, true)
	var in_roster := false
	for rp in roster:
		if str((rp as Dictionary).get("id", "")) == starter_pid:
			in_roster = true
	_check(in_roster, "promoted prospect appears in CareerSquad.roster")
	var plan := CareerPlan.build(catalog, career, int(career.club_id), 11)
	_check(not plan.is_empty(), "CareerPlan builds cleanly with promoted prospect in squad")
	var sl := CareerTransfers.toggle_shortlist(career, catalog, starter_pid)
	_check(bool(sl.get("ok", false)), "CareerTransfers works on generated player ID")

	# 4. 18 y.o. ultimatum in PLAYER CHAT: dynamic budget validation, wait (45d), final, expiry, season reset.
	var p1_id := str(starters[1]["player_id"])
	var gen1 := CareerPlayers.raw_generated(career, p1_id)
	gen1["birth_date"] = "2008-01-01" # Age 18
	CareerYouthAcademy.process_due(career, catalog, career.date)
	var chats := CareerInbox.list_messages(career, CareerInbox.TAB_PLAYER_CHAT)
	_check(chats.size() == 1 and bool((chats[0] as Dictionary).get("stops_sim", false)),
		"18 y.o. academy prospect triggers stops_sim PLAYER CHAT ultimatum")
	var ult_msg: Dictionary = chats[0]
	var ult_id := str(ult_msg["id"])

	# Dynamic budget validation disables PROMOTE when club is broke.
	career.balance = 100
	var opts_broke := CareerInbox.refresh_options(career, catalog, ult_msg)
	_check(not bool((opts_broke[0] as Dictionary).get("enabled", true))
		and str((opts_broke[0] as Dictionary).get("reason", "")) == "INSUFFICIENT BUDGET",
		"ultimatum dynamically disables PROMOTE TO FIRST TEAM on low budget")
	career.balance = 50_000_000

	# Choose ASK TO WAIT -> delays 45 days.
	var wait_res := CareerInbox.resolve_choice(career, catalog, ult_id, "wait")
	_check(bool(wait_res.get("ok", false)), "ASK TO WAIT succeeds via built-in youth.ultimatum dispatcher")
	var after_45 := CareerSearch.add_days(career.date, 45)
	career.data["date"] = after_45
	CareerYouthAcademy.process_due(career, catalog, after_45)
	var chats2 := CareerInbox.list_messages(career, CareerInbox.TAB_PLAYER_CHAT)
	_check(chats2.size() == 2, "final ultimatum arrives after 45 days")
	var final_msg: Dictionary = chats2[0]
	var final_opts: Array = final_msg["action"]["options"]
	_check(final_opts.size() == 2, "final ultimatum has no ASK TO WAIT option (only promote/release)")

	# Expire final ultimatum after 14 days -> player leaves and is deleted from generated_players.
	var after_14 := CareerSearch.add_days(after_45, 14)
	career.data["date"] = after_14
	CareerInbox.process_due(career, catalog, after_14)
	_check(not CareerPlayers.is_generated(career, p1_id),
		"expired ultimatum deletes player from academy and generated_players")

	# Season reset clears warned ultimatum so it cleanly re-triggers next season.
	var p2_id := str(starters[2]["player_id"])
	var gen2 := CareerPlayers.raw_generated(career, p2_id)
	gen2["birth_date"] = "2008-01-01"
	CareerYouthAcademy.process_due(career, catalog, after_14)
	CareerInbox.reset_season(career)
	CareerYouthAcademy.on_season_reset(career)
	var reset_ok := false
	for entry in career.data["youth_academy"]["players"]:
		if str(entry.get("player_id", "")) == p2_id \
				and str(entry.get("ultimatum_stage", "")) == "none":
			reset_ok = true
	_check(reset_ok, "on_season_reset resets warned ultimatum back to none")

	# 5. Academy cap (16) & Release deletes player cleanly.
	var scout_id := str((career.data["youth_scouting"]["scouts"][0] as Dictionary).get("id", ""))
	while (career.data["youth_academy"]["players"] as Array).size() < CareerYouthAcademy.MAX_ACADEMY_PLAYERS:
		var extra := CareerYouthGenerator.generate(career, catalog, {
			"rng_key": "cap:%d" % (career.data["youth_academy"]["players"] as Array).size(),
			"country_name": "Spain", "archetype": "any",
		})
		(career.data["youth_scouting"]["reports"] as Array).append({
			"player_id": str(extra["id"]),
			"scout_id": scout_id,
			"scout_name": "Scout",
			"status": "available",
			"estimate": {"ovr_min": 50, "ovr_max": 60, "pot_min": 70, "pot_max": 85, "stats": {}},
		})
		var sr := CareerYouthAcademy.sign_to_academy(career, catalog, str(extra["id"]))
		if not bool(sr.get("ok", false)):
			break
	_check((career.data["youth_academy"]["players"] as Array).size() == CareerYouthAcademy.MAX_ACADEMY_PLAYERS,
		"academy fills up to MAX_ACADEMY_PLAYERS (16)")
	var overflow := CareerYouthGenerator.generate(career, catalog, {
		"rng_key": "overflow", "country_name": "Spain", "archetype": "any",
	})
	(career.data["youth_scouting"]["reports"] as Array).append({
		"player_id": str(overflow["id"]), "scout_id": scout_id, "scout_name": "Scout",
		"status": "available", "estimate": {"ovr_min": 50, "ovr_max": 60, "pot_min": 70, "pot_max": 85, "stats": {}},
	})
	_check(not bool(CareerYouthAcademy.sign_to_academy(career, catalog, str(overflow["id"])).get("ok", true)),
		"signing 17th prospect is rejected when academy is full")

	var rel := CareerYouthAcademy.release_from_academy(career, p2_id)
	_check(bool(rel.get("ok", false)) and not CareerPlayers.is_generated(career, p2_id),
		"release_from_academy removes prospect from academy and generated_players")

	# 6. CareerSaveStore round-trip preserves youth_scouting, youth_academy and generated_players identically.
	var store := CareerSaveStore.new(_directory)
	_check(store.save(career), "career with youth state saves")
	var loaded := store.load_career(career.id)
	_check(loaded != null, "career with youth state loads: " + store.last_error)
	if loaded != null:
		var a := career.to_save()
		var b := loaded.to_save()
		var diff_keys: Array[String] = []
		for k in ["next_generated_player_id", "generated_players", "youth_scouting", "youth_academy", "inbox"]:
			if JSON.stringify(a.get(k)) != JSON.stringify(b.get(k)):
				diff_keys.append(k)
		_check(diff_keys.is_empty(),
			"CareerSaveStore round-trip preserves youth_scouting, youth_academy and generated_players identically (diffs=%s)" % [
				",".join(diff_keys)])

	_finish()


func _cleanup() -> void:
	if _directory.is_empty():
		return
	var dir := DirAccess.open(_directory)
	if dir == null:
		return
	dir.list_dir_begin()
	var name := dir.get_next()
	while not name.is_empty():
		if not dir.current_is_dir():
			dir.remove(name)
		name = dir.get_next()
	dir.list_dir_end()
	DirAccess.remove_absolute(ProjectSettings.globalize_path(_directory))
