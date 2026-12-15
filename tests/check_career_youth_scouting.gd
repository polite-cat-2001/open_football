extends SceneTree
# Headless test for CareerYouthScouting: starter scout, hiring, monthly pool,
# 3/6/9m missions, fog narrowing, AI poaching + Search merge-sort pagination,
# recall/dismiss report retention, and CareerInbox integration.
# Run: godot --headless --path . -s res://tests/check_career_youth_scouting.gd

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
	print("== check_career_youth_scouting: ", "PASS" if failures.is_empty() else "FAIL",
		" (", failures.size(), " failures) ==")
	quit(0 if failures.is_empty() else 1)


func _run() -> void:
	var catalog := TeamCatalog.new()
	_check(catalog.load_data_root(), "catalog opens the database: " + catalog.error)
	if not catalog.is_loaded():
		_finish()
		return

	var career := CareerFactory.create(catalog, 131, "Scout Manager", 189, 202)
	_check(career != null, "career is created")
	if career == null:
		_finish()
		return
	career.balance = 50_000_000

	# 1. Starter scout & monthly 5-candidate pool.
	var snap0 := CareerYouthScouting.snapshot(career, catalog)
	var scouts0: Array = snap0.get("scouts", [])
	_check(scouts0.size() == 1, "new career starts with 1 free youth scout")
	var starter: Dictionary = scouts0[0]
	var starter_id := str(starter["id"])
	_check(int(starter["experience"]) in [1, 2] and int(starter["judgement"]) in [1, 2]
		and int(starter["experience"]) + int(starter["judgement"]) <= 3,
		"starter youth scout has 1-2 stars (sum 2..3)")
	var pool0: Array = snap0.get("candidates", [])
	_check(pool0.size() == 5, "monthly hire pool has 5 candidates")
	_check(int(pool0[0]["experience"]) <= 2 and int(pool0[4]["experience"]) >= 4,
		"pool follows budget / mid / top star tier distribution")
	_check(not str(pool0[0].get("flag", "")).is_empty() and pool0[0].has("affordable"),
		"snapshot enriches candidates with flag and affordable for CareerScoutHireModal")

	# Hire up to 3 scouts; 4th hire rejected.
	var h1 := CareerYouthScouting.hire(career, str(pool0[0]["id"]))
	var h2 := CareerYouthScouting.hire(career, str(pool0[1]["id"]))
	var h3 := CareerYouthScouting.hire(career, str(pool0[2]["id"]))
	_check(bool(h1.get("ok", false)) and bool(h2.get("ok", false)) and not bool(h3.get("ok", true)),
		"hiring works up to MAX_YOUTH_SCOUTS (3) and rejects 4th")

	# Pool refreshes when month changes.
	var old_month := str(career.data["youth_scouting"]["pool_month"])
	var next_month_day := CareerSearch.add_days(career.date, 35)
	_check(CareerYouthScouting.refresh_pool_if_needed(career, next_month_day),
		"candidate pool refreshes on new YYYY-MM")
	_check(str(career.data["youth_scouting"]["pool_month"]) != old_month
		and (career.data["youth_scouting"]["pool"] as Array).size() == 5,
		"refreshed monthly pool has 5 new candidates")

	# 2. Assign a 3-month mission in Spain (free), advance 30 days -> report #1 + stops_sim email.
	var spain_id := ""
	for c in catalog.countries():
		if str((c as Dictionary).get("name", "")) == "Spain":
			spain_id = str((c as Dictionary).get("id", ""))
			break
	var bal_before := int(career.balance)
	var assign := CareerYouthScouting.assign_mission(career, catalog, starter_id,
		"south-europe", spain_id, "technically_gifted", 3)
	_check(bool(assign.get("ok", false)) and int(career.balance) == bal_before,
		"assign_mission succeeds and is free")

	var day30 := CareerSearch.add_days(career.date, 30)
	var tick1 := CareerAdvance.tick(career, catalog, day30)
	_check(not str(tick1.get("inbox_stop_id", "")).is_empty(),
		"monthly youth report triggers stops_sim email (inbox_stop_id)")
	var snap1 := CareerYouthScouting.snapshot(career, catalog)
	var reps1: Array = snap1.get("reports", [])
	_check(reps1.size() >= 2 and reps1.size() <= 4,
		"month 1 report generates prospects (%d)" % reps1.size())
	var first_rep: Dictionary = reps1[0]
	var first_pid := str(first_rep["player_id"])
	var first_width := int(first_rep["estimate"]["pot_max"]) - int(first_rep["estimate"]["pot_min"])
	var first_gen := CareerPlayers.raw_generated(career, first_pid)
	var true_pot := int(roundf(float(first_gen["pot"])))
	_check(int(first_rep["estimate"]["pot_min"]) <= true_pot
		and true_pot <= int(first_rep["estimate"]["pot_max"]),
		"initial fog-of-war POT range contains true potential")

	# 3. Advance another 30 days -> report narrows ranges & increments months_observed.
	var day60 := CareerSearch.add_days(day30, 30)
	CareerAdvance.tick(career, catalog, day60)
	var updated_rep := CareerYouthScouting.find_report(career, first_pid)
	var new_width := int(updated_rep["estimate"]["pot_max"]) - int(updated_rep["estimate"]["pot_min"])
	_check(int(updated_rep.get("months_observed", 0)) == 2 and new_width <= first_width,
		"second month increments months_observed and narrows estimate range (%d -> %d)" % [
			first_width, new_width])

	# 4. AI poaching check (including small country fallback + CareerSearch pagination).
	# Force high POT (92) and months_observed >= 2 on a small-country scout mission to verify fallback.
	var sm_id := ""
	for c in catalog.countries():
		if str((c as Dictionary).get("name", "")) == "San Marino":
			sm_id = str((c as Dictionary).get("id", ""))
			break
	var hired_id := str(h1["scout"]["id"])
	CareerYouthScouting.assign_mission(career, catalog, hired_id, "south-europe", sm_id, "attacker", 3)
	var day90 := CareerSearch.add_days(day60, 30)
	CareerAdvance.tick(career, catalog, day90)
	# Month 3 finishes starter_id's 3-month mission -> mission_done email & mission removed.
	_check(not (career.data["youth_scouting"]["missions"] as Dictionary).has(starter_id),
		"3-month mission ends automatically after 3rd report")

	# Boost hired_id's finds to POT 95 and advance multiple months until at least one is poached.
	for rep in career.data["youth_scouting"]["reports"]:
		if str(rep.get("scout_id", "")) == hired_id and str(rep.get("status", "")) == "available":
			var gen := CareerPlayers.raw_generated(career, str(rep["player_id"]))
			gen["pot"] = 95.0
			rep["months_observed"] = 3
	var day120 := CareerSearch.add_days(day90, 30)
	CareerAdvance.tick(career, catalog, day120)
	var poached_pid := ""
	var poached_club := ""
	for rep in career.data["youth_scouting"]["reports"]:
		if str(rep.get("status", "")) == "poached":
			poached_pid = str(rep["player_id"])
			poached_club = str(rep["poached_by_club_id"])
			break
	_check(not poached_pid.is_empty() and not poached_club.is_empty()
		and poached_club != career.club_id,
		"high-POT prospect gets poached by an AI club (even with small-country fallback)")
	if not poached_pid.is_empty():
		_check(CareerWorldMarket.current_club_id(career, poached_pid, "") == poached_club,
			"poached prospect is added to AI club via club_deltas")
		var p_gen := CareerPlayers.by_id(career, catalog, poached_pid, false)
		var p_name := str(p_gen.get("name", ""))
		var s_exact := CareerSearch.search(catalog, career, {"name": p_name, "club": poached_club}, 40, 0)
		var found_in_search := false
		for item in s_exact.get("items", []):
			if str((item as Dictionary).get("player_id", "")) == poached_pid:
				found_in_search = true
		_check(found_in_search, "poached prospect is findable in CareerSearch")
		# Check pagination boundary with offset > 0!
		var page0 := CareerSearch.search(catalog, career, {"club": poached_club, "sort": "name"}, 5, 0)
		var page1 := CareerSearch.search(catalog, career, {"club": poached_club, "sort": "name"}, 5, 5)
		var full := CareerSearch.search(catalog, career, {"club": poached_club, "sort": "name"}, 10, 0)
		var ids01: Array = []
		for it in page0["items"] + page1["items"]:
			ids01.append(str((it as Dictionary).get("player_id", "")))
		var ids_full: Array = []
		for it in full["items"]:
			ids_full.append(str((it as Dictionary).get("player_id", "")))
		_check(ids01 == ids_full and int(page0["total"]) == int(full["total"]),
			"CareerSearch merge-sort pagination is exact across offset > 0")

	# 5. Recall & Dismiss keep existing reports intact.
	var before_dismiss_count := (career.data["youth_scouting"]["reports"] as Array).size()
	var rec := CareerYouthScouting.recall(career, hired_id)
	_check(bool(rec.get("ok", false)), "recall cancels active mission")
	var dis := CareerYouthScouting.dismiss(career, hired_id)
	_check(bool(dis.get("ok", false))
		and (career.data["youth_scouting"]["reports"] as Array).size() == before_dismiss_count,
		"dismiss removes scout while keeping existing reports")

	_finish()
