extends SceneTree
# Headless parity & performance check for Ticket 04:
# CareerSeason.next_season() speedup (batch_club_strengths + composite
# precomputed_finished cache) and CareerJobs._catchup_simulate_before().
#
# Run: godot --headless --path . -s res://tests/check_next_season_parity.gd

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
	print("== check_next_season_parity: ", "PASS" if failures.is_empty() else "FAIL",
		" (", failures.size(), " failures) ==")
	quit(0 if failures.is_empty() else 1)


func _finish_own_season(career: Career, catalog: TeamCatalog) -> Dictionary:
	var clubs := catalog.all_teams_for_league(career.league_id)
	var cids: Array = []
	for c in clubs:
		cids.append(str((c as Dictionary).get("id", "")))
	var rosters := CareerSquad.rosters_batch(catalog, career, cids, false)
	var strengths := {}
	for cid in cids:
		strengths[cid] = CareerSeason.squad_strength(rosters.get(cid, []))
	# Play all remaining fixtures quickly.
	for _guard in range(80):
		var nf := CareerSeason.next_fixture(career)
		if nf.is_empty():
			break
		CareerSeason.advance_to(career, str(nf["date"]), clubs, strengths, catalog)
		CareerSeason.play_next_match(career, clubs, strengths, catalog)
	var end_date := CareerSeason.season_end(career)
	if not end_date.is_empty() and career.date < end_date:
		CareerSeason.advance_to(career, end_date, clubs, strengths, catalog)
	return CareerSeason.transition(catalog, career)


func _run() -> void:
	var catalog := TeamCatalog.new()
	_check(catalog.load_data_root(), "catalog opens DB: " + catalog.error)
	if not catalog.is_loaded():
		_finish()
		return

	# 1. Create UEFA Barcelona career (seed 42), open GB1/IT1/DE1 + BRA1, finish season.
	var career_a := CareerFactory.create(catalog, 131, "Rollover Tester", 189, 42, "real", "static")
	_check(career_a != null, "created UEFA Barcelona career")
	if career_a == null:
		catalog.close()
		_finish()
		return
	for lid in ["GB1", "IT1", "DE1", "BRA1"]:
		CareerWorldLeagues.ensure_up_to(career_a, catalog, lid, "2026-10-15")
	var trans_a := _finish_own_season(career_a, catalog)
	_check(not trans_a.is_empty(), "finished season 1 and built transition")

	# Clone identical pre-next_season state for unoptimized baseline comparison.
	var career_b := Career.from_save(career_a.to_save().duplicate(true))

	# 2. Verify world_season + rollover + archive_expired bit-for-bit parity.
	var old_sk := career_a.season_start
	var new_start := CareerSeason.next_season_start(career_a)
	var base_strengths := catalog.batch_club_strengths()
	var finished_out := {}
	var ws_fast := CareerWorld.world_season(catalog, old_sk, career_a.seed,
		career_a.league_id, [], career_a, base_strengths, finished_out)
	var ws_ref := CareerWorld.world_season(catalog, old_sk, career_b.seed,
		career_b.league_id, [], career_b)
	_check(ws_fast.size() >= 100,
		"world_season covers all T1 leagues (count=%d)" % ws_fast.size())
	_check(ws_fast == ws_ref,
		"world_season with base_strengths matches baseline bit-for-bit")
	_check(finished_out.size() == ws_fast.size(),
		"finished_out captured every simulated T1 league (%d)" % finished_out.size())

	# Compare archive_expired with precomputed_finished+base_strengths vs without.
	var career_arch_fast := Career.from_save(career_b.to_save().duplicate(true))
	var career_arch_ref := Career.from_save(career_b.to_save().duplicate(true))
	CareerWorldLeagues.archive_expired(career_arch_fast, catalog, new_start,
		finished_out, base_strengths)
	CareerWorldLeagues.archive_expired(career_arch_ref, catalog, new_start)
	_check(career_arch_fast.data.get("world_leagues_archive") == career_arch_ref.data.get("world_leagues_archive"),
		"archive_expired world_leagues_archive matches baseline bit-for-bit")
	_check(career_arch_fast.data.get("world_league_rosters") == career_arch_ref.data.get("world_league_rosters"),
		"archive_expired world_league_rosters matches baseline bit-for-bit")

	# 3. Full CareerSeason.next_season() timing on fresh clone (with world_leagues GB1/IT1/DE1 + UEFA).
	var career_timed := CareerFactory.create(catalog, 131, "Perf Tester", 189, 42, "real", "static")
	for lid in ["GB1", "IT1", "DE1"]:
		CareerWorldLeagues.ensure_up_to(career_timed, catalog, lid, "2026-10-15")
	var trans_timed := _finish_own_season(career_timed, catalog)

	var t0 := Time.get_ticks_usec()
	var ok := CareerSeason.next_season(career_timed, catalog, trans_timed)
	var elapsed_ms := float(Time.get_ticks_usec() - t0) / 1000.0
	_check(ok, "CareerSeason.next_season() succeeded: " + CareerSeason.last_error)
	_check(elapsed_ms <= 2500.0,
		"CareerSeason.next_season() <= 2500 ms (actual=%.1f ms)" % elapsed_ms)
	_check((career_timed.data.get("world_seasons", {}) as Dictionary).has(career_timed.season_start),
		"next_season populated world_seasons")
	_check(not (career_timed.data.get("world_leagues_archive", {}) as Dictionary).is_empty(),
		"next_season populated world_leagues_archive")
	_check(not (career_timed.data.get("world_league_rosters", {}) as Dictionary).is_empty(),
		"next_season populated world_league_rosters")
	_check(not career_timed.schedule.is_empty(), "next_season built new schedule")

	# 4. CareerJobs._catchup_simulate_before() parity including 0-player club -> 60.0 default.
	var db := catalog.sql_query()
	var zero_rows: Array = db.call("select",
		"SELECT t.id AS id FROM teams t LEFT JOIN players p ON p.team_id = t.id " \
		+ "WHERE t.league_id <> 'NAT' GROUP BY t.id HAVING COUNT(p.id) = 0 LIMIT 1", [])
	var zero_cid := str((zero_rows[0] as Dictionary).get("id", "99999999")) if not zero_rows.is_empty() else "99999999"
	var dummy_career := Career.new({
		"seed": 777,
		"club_id": "131",
		"league_id": "ES1",
		"season_start": "2026-07-01",
		"date": "2026-09-01",
		"league_club_ids": ["131", zero_cid],
		"schedule": [
			{"id": "f1", "date": "2026-08-15", "home": "131", "away": zero_cid, "competition": "ES1"},
		],
		"results": {},
	})
	CareerJobs._catchup_simulate_before(dummy_career, catalog, "2026-09-01")
	var expected_strengths := {
		"131": float(catalog.load_team_rating(131).get("average", 60.0)),
		zero_cid: 60.0,
	}
	var expected_score := CareerSeason.simulate(777, dummy_career.schedule[0], expected_strengths)
	_check(dummy_career.results.get("f1") == expected_score,
		"CareerJobs._catchup_simulate_before preserves 60.0 default for zero-player club")

	catalog.close()
	_finish()
