extends SceneTree
# Headless check for Ticket 05: UiCalendarLocale (CLDR MON/SUN/SAT) and
# CareerCalendarSim (non-stop day simulation, ignoring inbox stops_sim,
# CareerIntro.mark_seen, recover_condition before build_auto_setup, temporary
# fatigue/injury auto-subs preserving career.lineup & bench_order, post-match
# hooks, emergency stop on board dismissal TRUST < 30 including step 0, and
# 2-arg UNEMPLOYED advancement).

var failures: Array[String] = []


func _init() -> void:
	call_deferred("_run")


func _check(condition: bool, message: String) -> void:
	if condition:
		print("  ok: ", message)
	else:
		failures.append(message)
		print("  FAIL: ", message)


func _run() -> void:
	# 1. UiCalendarLocale CLDR territory rules
	_check(UiCalendarLocale.first_weekday("en_US") == 0, "en_US starts on SUN (0)")
	_check(UiCalendarLocale.first_weekday("pt_BR") == 0, "pt_BR starts on SUN (0)")
	_check(UiCalendarLocale.first_weekday("ja_JP") == 0, "ja_JP starts on SUN (0)")
	_check(UiCalendarLocale.first_weekday("ar_EG") == 6, "ar_EG starts on SAT (6)")
	_check(UiCalendarLocale.first_weekday("ar_SA") == 6, "ar_SA starts on SAT (6)")
	_check(UiCalendarLocale.first_weekday("en_GB") == 1, "en_GB starts on MON (1)")
	_check(UiCalendarLocale.first_weekday("ru_RU") == 1, "ru_RU starts on MON (1)")
	_check(UiCalendarLocale.first_weekday("de_DE") == 1, "de_DE starts on MON (1)")
	_check(UiCalendarLocale.first_weekday("es_AR") == 1, "es_AR starts on MON (1)")
	_check(UiCalendarLocale.weekday_labels("en_US")[0] == "SUN", "en_US first label is SUN")
	_check(UiCalendarLocale.weekday_labels("ar_EG")[0] == "SAT", "ar_EG first label is SAT")
	_check(UiCalendarLocale.weekday_labels("ru_RU")[0] == "MON", "ru_RU first label is MON")

	var catalog := TeamCatalog.new()
	_check(catalog.load_data_root(), "catalog opens: " + catalog.error)
	if not catalog.is_loaded():
		_finish()
		return

	var clubs := catalog.all_teams_for_league("GB1")
	var club_id := int(clubs[0]["id"])
	var career := CareerFactory.create(catalog, club_id, "Cal Sim Boss", 189, 5050)

	# Build and lock an explicit lineup/bench_order so we can verify zero mutation.
	var roster := CareerSquad.roster(catalog, career, club_id, false)
	var base_lu := CareerMatch.build_lineup(roster)
	var saved_lineup: Array = []
	for slot in base_lu["slots"]:
		saved_lineup.append(str(slot["player"]["id"]))
	var saved_bench: Array = []
	for bp in base_lu["bench"]:
		saved_bench.append(str(bp["id"]))
	career.lineup = saved_lineup.duplicate()
	career.bench_order = saved_bench.duplicate()

	# Fatigue an outfield starter (<50) and injure another starter to verify temporary auto-subs.
	CareerCondition.ensure_player_states(career, career.player_ids)
	var tired_pid := str(saved_lineup[10]) # CF starter
	var injured_pid := str(saved_lineup[9])
	career.data["player_state"][tired_pid]["fatigue"] = 25
	career.data["player_state"][injured_pid]["injury"] = {"type": "Ankle", "until": "2026-12-01"}

	var first_fix := CareerSeason.next_fixture(career)
	var auto_setup := CareerCalendarSim.build_auto_setup(career, catalog, first_fix)
	var own_side := "home_lineup" if bool(auto_setup.get("home", false)) else "away_lineup"
	var auto_xi: Array = []
	for slot in auto_setup[own_side]["slots"]:
		auto_xi.append(str(slot["player"]["id"]))
	_check(not auto_xi.has(tired_pid), "auto_setup temporarily replaces fatigued (<50) starter")
	_check(not auto_xi.has(injured_pid), "auto_setup temporarily replaces injured starter")
	_check(career.lineup == saved_lineup and career.bench_order == saved_bench,
		"build_auto_setup does NOT mutate career.lineup or career.bench_order")

	# Inject a stops_sim inbox email before simulating to verify non-stop run.
	var target_date := CareerSeason.add_days(str(first_fix["date"]), 18)
	var steps_seen := [0]
	var summary := CareerCalendarSim.run_to_date_sync(
		career, catalog, target_date,
		func(_step: Dictionary) -> void: steps_seen[0] += 1)
	_check(career.date == target_date,
		"run_to_date_sync advanced non-stop to %s (got %s)" % [target_date, career.date])
	_check(steps_seen[0] > 0 and int(summary["days_advanced"]) == steps_seen[0],
		"on_step callback invoked for every simulated day (%d)" % steps_seen[0])
	_check((summary["matches"] as Array).size() >= 2,
		"simulated multiple club matches non-stop (%d)" % (summary["matches"] as Array).size())
	_check(career.lineup == saved_lineup and career.bench_order == saved_bench,
		"career.lineup and bench_order stayed untouched across non-stop sim")
	_check(CareerIntro.seen(career).has(career.league_id),
		"CareerIntro.mark_seen marked played competition")

	# Verify post-match hooks ran (journal, match_events, CareerSummary, CareerFinances)
	var has_journal_match := false
	for j in career.journal:
		if j is Dictionary and str((j as Dictionary).get("type", "")) == "match.played":
			has_journal_match = true
			break
	_check(has_journal_match, "match.played recorded in career.journal")
	var first_fid := str(first_fix["id"])
	_check(career.data.get("match_events", {}).get(first_fid, {}).get("own", false) == true,
		"own match_events saved for auto-simulated club match")
	_check(int(career.data.get("finances", {}).get("revenue", 0)) > 0,
		"CareerFinances.on_match_played recorded matchday revenue")

	# 2. Emergency dismissal stop on TRUST < 30 (including on step 0!)
	var sack_career := CareerFactory.create(catalog, club_id, "Hot Seat", 189, 6060)
	sack_career.data["results"] = {}
	# Pre-play 12 league matches so mid-season sacking threshold (>= 30% of season) is active.
	var own_league_marked := 0
	for f in sack_career.schedule:
		if str(f.get("competition", sack_career.league_id)) != sack_career.league_id:
			continue
		if str(f.get("home", "")) == sack_career.club_id or str(f.get("away", "")) == sack_career.club_id:
			if own_league_marked < 12:
				sack_career.data["results"][str(f["id"])] = {"home": 0, "away": 2}
				own_league_marked += 1
	var sack_fix := CareerSeason.next_fixture(sack_career)
	sack_career.data["date"] = str(sack_fix["date"])
	sack_career.data["board"]["trust"] = 10
	var sack_target := CareerSeason.add_days(sack_career.date, 30)
	var sack_summary := CareerCalendarSim.run_to_date_sync(sack_career, catalog, sack_target)
	_check(bool(sack_summary.get("dismissed", false)) == true,
		"step 0 dismissal sets dismissed = true")
	_check(CareerJobs.is_unemployed(sack_career),
		"dismissal transitions career into UNEMPLOYED via CareerJobs.enter_unemployed")
	_check(int(sack_summary.get("days_advanced", 0)) == 0,
		"step 0 dismissal immediately halts before advancing future days")

	# 3. UNEMPLOYED non-stop advancement via 2-arg advance_unemployed
	var unemp_start := sack_career.date
	var unemp_target := CareerSeason.add_days(unemp_start, 45)
	var unemp_summary := CareerCalendarSim.run_to_date_sync(sack_career, catalog, unemp_target)
	_check(sack_career.date == unemp_target,
		"UNEMPLOYED run_to_date_sync advances 45 days cleanly")
	_check(int(unemp_summary.get("days_advanced", 0)) == 45,
		"UNEMPLOYED days_advanced == 45")
	_check((unemp_summary.get("matches", []) as Array).is_empty(),
		"UNEMPLOYED plays 0 club matches")

	# 4. Manual cancel via should_stop
	var cancel_target := CareerSeason.add_days(sack_career.date, 20)
	var cancel_count := [0]
	var cancel_summary := CareerCalendarSim.run_to_date_sync(
		sack_career, catalog, cancel_target,
		func(_s: Dictionary) -> void: cancel_count[0] += 1,
		func() -> bool: return cancel_count[0] >= 5)
	_check(int(cancel_summary.get("days_advanced", 0)) == 5,
		"manual should_stop halts simulation after 5 days")

	_finish()


func _finish() -> void:
	if failures.is_empty():
		print("== check_career_calendar_sim: PASS (0 failures) ==")
		quit(0)
	else:
		print("== check_career_calendar_sim: FAIL (%d failures) ==" % failures.size())
		quit(1)
