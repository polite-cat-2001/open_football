extends SceneTree
# Reproducible headless KPI benchmark for UI performance & loading (Spec §7):
# Synthetic fixture: seed = 42, UEFA career as FC Barcelona (131) with 3 open
# world leagues (GB1/IT1/DE1) and 4 saved slots in a temporary directory.
#
# Run: godot --headless --path . -s res://tests/bench_ui_perf.gd

var failures: Array[String] = []
var _save_dir := ""


func _init() -> void:
	call_deferred("_run")


func _check(condition: bool, message: String) -> void:
	if condition:
		print("  ok: ", message)
	else:
		failures.append(message)
		print("  FAIL: ", message)


func _cleanup() -> void:
	if _save_dir.is_empty():
		return
	var abs_dir := ProjectSettings.globalize_path(_save_dir)
	if DirAccess.dir_exists_absolute(abs_dir):
		var dir := DirAccess.open(_save_dir)
		if dir != null:
			dir.list_dir_begin()
			var name := dir.get_next()
			while not name.is_empty():
				if not dir.current_is_dir():
					dir.remove(name)
				name = dir.get_next()
			dir.list_dir_end()
		DirAccess.remove_absolute(abs_dir)


func _finish() -> void:
	_cleanup()
	print("== bench_ui_perf: ", "PASS" if failures.is_empty() else "FAIL",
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
	print("== bench_ui_perf (seed=42, UEFA FC Barcelona + GB1/IT1/DE1) ==")

	# 1. Cold CareerSearch.search KPIs + sqlite_temp_master memory invariant.
	var search_cat := TeamCatalog.new()
	_check(search_cat.load_data_root(), "search catalog opens DB: " + search_cat.error)
	if not search_cat.is_loaded():
		_finish()
		return
	var search_career := CareerFactory.create(search_cat, 131, "Bench Boss", 189, 42, "real", "static")
	_check(search_career != null, "fixture career created (seed=42)")
	if search_career == null:
		search_cat.close()
		_finish()
		return

	var t0 := Time.get_ticks_usec()
	var res_def := CareerSearch.search(search_cat, search_career, {})
	var ms_search_def := float(Time.get_ticks_usec() - t0) / 1000.0
	_check(not (res_def.get("items", []) as Array).is_empty() and ms_search_def <= 50.0,
		"CareerSearch.search (cold default): %.2f ms <= 50.0 ms" % ms_search_def)

	t0 = Time.get_ticks_usec()
	var res_fwd := CareerSearch.search(search_cat, search_career, {
		"group": "FWD",
		"sort": "overall",
		"order": "desc",
	})
	var ms_search_fwd := float(Time.get_ticks_usec() - t0) / 1000.0
	_check(not (res_fwd.get("items", []) as Array).is_empty() and ms_search_fwd <= 60.0,
		"CareerSearch.search (group=FWD, sort=overall): %.2f ms <= 60.0 ms" % ms_search_fwd)

	t0 = Time.get_ticks_usec()
	var res_silva := CareerSearch.search(search_cat, search_career, {"name": "silva"})
	var ms_search_silva := float(Time.get_ticks_usec() - t0) / 1000.0
	_check(not (res_silva.get("items", []) as Array).is_empty() and ms_search_silva <= 200.0,
		"CareerSearch.search (name=silva): %.2f ms <= 200.0 ms" % ms_search_silva)

	var db := search_cat.sql_query()
	var temp_rows: Array = db.call("select",
		"SELECT COUNT(*) AS cnt FROM sqlite_temp_master WHERE name='of_names'", []) if db != null else []
	var temp_cnt := int((temp_rows[0] as Dictionary).get("cnt", -1)) if not temp_rows.is_empty() else -1
	_check(temp_cnt == 0,
		"sqlite_temp_master has 0 TEMP TABLE of_names (got %d)" % temp_cnt)

	# 2. Day-1 transfer window (CareerWorldMarket cold with warmed warm_clubs) <= 280 ms.
	search_cat.warm_clubs()
	var _warmed := search_cat.career_clubs()
	CareerWorldMarket._catalog = null
	var market_career := Career.from_save(search_career.to_save().duplicate(true))
	market_career.world_market_date = "2026-06-30"
	t0 = Time.get_ticks_usec()
	var market_events := CareerWorldMarket.process_days(
		market_career, search_cat, "2026-06-30", "2026-07-01")
	var ms_market := float(Time.get_ticks_usec() - t0) / 1000.0
	_check(ms_market <= 280.0,
		"CareerWorldMarket Day-1 cold (warm_clubs ready): %.2f ms <= 280.0 ms (%d events)" % [
			ms_market, market_events.size()])

	# 3. Play full season 1 with 3 open world leagues (GB1, IT1, DE1) for realistic
	# post-season save, stats models, Office/OtherLeagues UI, and next_season rollover.
	var catalog := search_cat
	var career := search_career
	for lid in ["GB1", "IT1", "DE1"]:
		CareerWorldLeagues.ensure_up_to(career, catalog, lid, "2026-10-15")
	var transition := _finish_own_season(career, catalog)
	_check(not transition.is_empty(), "season 1 finished and transition built")

	# 4. CareerSaveStore.save (<= 70 ms), load_career (<= 110 ms), scan_meta on 4 saves (<= 10 ms).
	_save_dir = "user://bench_ui_perf_%d" % Time.get_ticks_usec()
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(_save_dir))
	var store := CareerSaveStore.new(_save_dir)

	t0 = Time.get_ticks_usec()
	var ok_save := store.save(career)
	var ms_save := float(Time.get_ticks_usec() - t0) / 1000.0
	_check(ok_save and ms_save <= 70.0,
		"CareerSaveStore.save (post-season): %.2f ms <= 70.0 ms" % ms_save)

	t0 = Time.get_ticks_usec()
	var loaded := store.load_career(career.id)
	var ms_load := float(Time.get_ticks_usec() - t0) / 1000.0
	_check(loaded != null and ms_load <= 110.0,
		"CareerSaveStore.load_career (post-season): %.2f ms <= 110.0 ms" % ms_load)

	for i in range(1, 4):
		var clone_data := career.to_save().duplicate(true)
		clone_data["id"] = "%032x" % (1000 + i)
		clone_data["updated_at"] = "2027-06-0%dT12:00:00Z" % (i + 1)
		var clone_c := Career.from_save(clone_data)
		store.save(clone_c)

	t0 = Time.get_ticks_usec()
	var scanned := store.scan_meta()
	var ms_scan := float(Time.get_ticks_usec() - t0) / 1000.0
	_check(scanned.size() == 4 and ms_scan <= 10.0,
		"CareerSaveStore.scan_meta (4 post-season saves): %.2f ms <= 10.0 ms" % ms_scan)

	# 5. CareerPlayerStatsModel.build (<= 20 ms) and CareerTeamStatsModel.build (<= 25 ms), warm.
	var pstats_opts := {
		"mode": "my_competitions",
		"competition_id": career.league_id,
		"category": "goals",
	}
	CareerPlayerStatsModel.build(career, catalog, pstats_opts)
	t0 = Time.get_ticks_usec()
	var pstats := CareerPlayerStatsModel.build(career, catalog, pstats_opts)
	var ms_pstats := float(Time.get_ticks_usec() - t0) / 1000.0
	_check(not pstats.is_empty() and ms_pstats <= 20.0,
		"CareerPlayerStatsModel.build (warm): %.2f ms <= 20.0 ms" % ms_pstats)

	CareerTeamStatsModel.build(career, catalog, career.league_id)
	t0 = Time.get_ticks_usec()
	var tstats := CareerTeamStatsModel.build(career, catalog, career.league_id)
	var ms_tstats := float(Time.get_ticks_usec() - t0) / 1000.0
	_check(not tstats.is_empty() and ms_tstats <= 25.0,
		"CareerTeamStatsModel.build (warm): %.2f ms <= 25.0 ms" % ms_tstats)

	# 6. CareerOfficeView._ready() (<= 15 ms).
	var office_host := Control.new()
	office_host.size = Vector2(1920.0, 1080.0)
	root.add_child(office_host)
	var office := CareerOfficeView.new()
	office.size = Vector2(1920.0, 1080.0)
	t0 = Time.get_ticks_usec()
	office_host.add_child(office)
	var ms_office := float(Time.get_ticks_usec() - t0) / 1000.0
	_check(ms_office <= 15.0,
		"CareerOfficeView._ready() (lazy subviews): %.2f ms <= 15.0 ms" % ms_office)
	office_host.queue_free()

	# 7. First entry into CareerOtherLeaguesView (sync open <= 100 ms; GB1 already up to date).
	CareerWorldLeagues.ensure_up_to(career, catalog, "GB1", career.date)
	var ol_host := Control.new()
	ol_host.size = Vector2(1920.0, 1080.0)
	root.add_child(ol_host)
	var ol := CareerOtherLeaguesView.new()
	ol.size = Vector2(1920.0, 1080.0)
	ol_host.add_child(ol)
	t0 = Time.get_ticks_usec()
	ol.open(career, catalog, {"league_id": "GB1"})
	var ms_ol := float(Time.get_ticks_usec() - t0) / 1000.0
	_check(ms_ol <= 100.0,
		"CareerOtherLeaguesView first open (sync part): %.2f ms <= 100.0 ms" % ms_ol)
	ol.close()
	ol_host.queue_free()
	await process_frame

	# 8. CareerSeason.next_season (<= 2500 ms).
	t0 = Time.get_ticks_usec()
	var ok_next := CareerSeason.next_season(career, catalog, transition)
	var ms_next := float(Time.get_ticks_usec() - t0) / 1000.0
	_check(ok_next and ms_next <= 2500.0,
		"CareerSeason.next_season (UEFA + 3 open world leagues): %.2f ms <= 2500.0 ms" % ms_next)

	catalog.close()
	_finish()
