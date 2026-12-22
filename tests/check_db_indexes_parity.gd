extends SceneTree
# Parity and isolation check for permanent `of_names` and SQLite indexes
# in `open_football.sqlite` (ticket 01).
#
# Run: godot --headless --path . -s res://tests/check_db_indexes_parity.gd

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
	print("== check_db_indexes_parity: ", "PASS" if failures.is_empty() else "FAIL",
		" (", failures.size(), " failures) ==")
	quit(0 if failures.is_empty() else 1)


func _merge_filters(extra: Dictionary) -> Dictionary:
	var f := CareerSearch.filters_default()
	for key in extra:
		f[key] = extra[key]
	return f


func _result_ids(res: Dictionary) -> Array:
	var ids: Array = []
	for item in res.get("items", []):
		ids.append(str((item as Dictionary).get("id", "")))
	return ids


func _cleanup_dir(path: String) -> void:
	var dir := DirAccess.open(path)
	if dir == null:
		return
	dir.list_dir_begin()
	var entry := dir.get_next()
	while not entry.is_empty():
		if entry != "." and entry != "..":
			var full := path.path_join(entry)
			if dir.current_is_dir():
				_cleanup_dir(full)
				DirAccess.remove_absolute(full)
			else:
				DirAccess.remove_absolute(full)
		entry = dir.get_next()
	dir.list_dir_end()
	DirAccess.remove_absolute(path)


func _run() -> void:
	var indexed_catalog := TeamCatalog.new()
	_check(indexed_catalog.load_data_root(), "indexed catalog opens DB: " + indexed_catalog.error)
	if not indexed_catalog.is_loaded():
		_finish()
		return

	var db := indexed_catalog.sql_query()
	_check(db != null, "native SqliteQuery bridge is available")
	if db == null:
		indexed_catalog.close()
		_finish()
		return

	# 1. Permanent of_names matches C++ of_lower() on 100% of players rows.
	var counts: Array = db.call("select",
		"SELECT (SELECT COUNT(*) FROM players) AS p_cnt, (SELECT COUNT(*) FROM of_names) AS n_cnt",
		[])
	var p_cnt := int((counts[0] as Dictionary).get("p_cnt", -1)) if not counts.is_empty() else -1
	var n_cnt := int((counts[0] as Dictionary).get("n_cnt", -2)) if not counts.is_empty() else -2
	_check(p_cnt > 0 and p_cnt == n_cnt,
		"of_names row count (%d) matches players (%d)" % [n_cnt, p_cnt])

	var mismatches: Array = db.call("select",
		"SELECT COUNT(*) AS cnt FROM players p JOIN of_names n ON n.id = p.id " \
		+ "WHERE n.low <> of_lower(p.name) OR (n.low IS NULL) <> (of_lower(p.name) IS NULL)",
		[])
	var mismatch_cnt := int((mismatches[0] as Dictionary).get("cnt", -1)) if not mismatches.is_empty() else -1
	_check(mismatch_cnt == 0,
		"of_names.low matches C++ of_lower(name) on 100%% of rows (mismatches=%d)" % mismatch_cnt)

	# 2. All 7 indexes exist in sqlite_master.
	var expected_indexes := [
		"idx_of_names_low",
		"idx_players_overall",
		"idx_players_eff_role_overall",
		"idx_players_market_value",
		"idx_players_free_agents",
		"idx_players_team_market",
		"idx_players_team_base_stat",
	]
	var idx_rows: Array = db.call("select",
		"SELECT name FROM sqlite_master WHERE type='index'", [])
	var idx_set := {}
	for row in idx_rows:
		idx_set[str((row as Dictionary).get("name", ""))] = true
	for idx_name in expected_indexes:
		_check(idx_set.has(idx_name), "index exists: " + idx_name)

	# 3. prepare_sql_names() on indexed DB creates NO TEMP TABLE.
	_check(indexed_catalog.prepare_sql_names(), "prepare_sql_names() succeeds on indexed DB")
	var temp_rows: Array = db.call("select",
		"SELECT COUNT(*) AS cnt FROM sqlite_temp_master WHERE name='of_names'", [])
	var temp_cnt := int((temp_rows[0] as Dictionary).get("cnt", -1)) if not temp_rows.is_empty() else -1
	_check(temp_cnt == 0,
		"sqlite_temp_master has no TEMP TABLE of_names on indexed DB (cnt=%d)" % temp_cnt)

	# 3b. SqliteReader rowid/indexed lookups remain intact with composite/DESC/partial indexes.
	var probe_player := indexed_catalog.career_player(561613, false)
	_check(not probe_player.is_empty() and str(probe_player.get("id", "")) == "561613",
		"SqliteReader career_player(561613) succeeds on indexed DB")
	var probe_squad := indexed_catalog.career_squad(131, false)
	_check(probe_squad.size() >= 11,
		"SqliteReader career_squad(131) succeeds on indexed DB (size=%d)" % probe_squad.size())

	# 4. Create an isolated unindexed copy of open_football.sqlite in a temp root.
	var tmp_root := ProjectSettings.globalize_path("user://tmp_db_indexes_parity_%d" % Time.get_ticks_usec())
	var tmp_db_dir := tmp_root.path_join("databases/default")
	var mk_err := DirAccess.make_dir_recursive_absolute(tmp_db_dir)
	_check(mk_err == OK, "temp data root created: " + tmp_db_dir)
	var src_db := indexed_catalog.database_path()
	var dst_db := tmp_db_dir.path_join("open_football.sqlite")
	var cp_err := DirAccess.copy_absolute(src_db, dst_db)
	_check(cp_err == OK, "copied open_football.sqlite to temp root")

	var py_out: Array = []
	var py_script := (
		"import sqlite3, sys; c = sqlite3.connect(sys.argv[1]); "
		+ "c.executescript('''"
		+ "DROP INDEX IF EXISTS idx_of_names_low;"
		+ "DROP INDEX IF EXISTS idx_players_overall;"
		+ "DROP INDEX IF EXISTS idx_players_eff_role_overall;"
		+ "DROP INDEX IF EXISTS idx_players_market_value;"
		+ "DROP INDEX IF EXISTS idx_players_free_agents;"
		+ "DROP INDEX IF EXISTS idx_players_team_market;"
		+ "DROP INDEX IF EXISTS idx_players_team_base_stat;"
		+ "DROP TABLE IF EXISTS of_names;"
		+ "'''); c.commit(); c.close()"
	)
	var py_code := OS.execute("python", ["-c", py_script, dst_db], py_out, true)
	_check(py_code == 0, "stripped of_names & indexes from temp copy: " + str(py_out))

	if py_code == 0:
		var unindexed_catalog := TeamCatalog.new()
		_check(unindexed_catalog.load_data_root(tmp_root),
			"unindexed catalog opens isolated tmp_root: " + unindexed_catalog.error)
		var unindexed_db := unindexed_catalog.sql_query()
		_check(unindexed_db != null, "unindexed catalog opens native SqliteQuery")
		if unindexed_db != null:
			# Verify _loaded_root isolation: permanent of_names must NOT exist in unindexed_db.
			var perm_rows: Array = unindexed_db.call("select",
				"SELECT COUNT(*) AS cnt FROM sqlite_master WHERE type='table' AND name='of_names'",
				[])
			var perm_cnt := int((perm_rows[0] as Dictionary).get("cnt", -1)) if not perm_rows.is_empty() else -1
			_check(perm_cnt == 0,
				"sql_query() opened isolated tmp_root DB (permanent of_names cnt=%d)" % perm_cnt)

			# Verify fallback path creates TEMP TABLE of_names.
			_check(unindexed_catalog.prepare_sql_names(),
				"prepare_sql_names() falls back cleanly on unindexed DB")
			var fb_temp: Array = unindexed_db.call("select",
				"SELECT COUNT(*) AS cnt FROM sqlite_temp_master WHERE name='of_names'", [])
			var fb_cnt := int((fb_temp[0] as Dictionary).get("cnt", -1)) if not fb_temp.is_empty() else -1
			_check(fb_cnt == 1,
				"fallback created TEMP TABLE of_names (cnt=%d)" % fb_cnt)

			# Verify warm_clubs() works on isolated tmp_root without errors.
			unindexed_catalog.warm_clubs()
			var warmed_clubs := unindexed_catalog.career_clubs()
			_check(warmed_clubs.size() > 100,
				"warm_clubs() works on isolated _loaded_root (clubs=%d)" % warmed_clubs.size())

			# 5. Compare CareerSearch.search() bit-for-bit across all 5 filter presets.
			var career := CareerFactory.create(indexed_catalog, 131, "Test Manager", 189, 42)
			_check(career != null, "created career for search parity")
			if career != null:
				var cases := [
					{"label": "default", "filters": CareerSearch.filters_default()},
					{"label": "FWD overall desc", "filters": _merge_filters({
						"group": "FWD", "sort": "overall", "direction": "desc",
					})},
					{"label": "name silva", "filters": _merge_filters({"name": "silva"})},
					{"label": "value desc", "filters": _merge_filters({
						"sort": "value", "direction": "desc",
					})},
					{"label": "status free", "filters": _merge_filters({"status": "free"})},
				]
				for test_case in cases:
					var label := str(test_case["label"])
					var filters: Dictionary = test_case["filters"]
					var a := CareerSearch.search(indexed_catalog, career, filters, 40, 0)
					var b := CareerSearch.search(unindexed_catalog, career, filters, 40, 0)
					var ids_a := _result_ids(a)
					var ids_b := _result_ids(b)
					_check(int(a.get("total", -1)) == int(b.get("total", -2)),
						"search[%s]: total matches (%d == %d)" % [
							label, int(a.get("total", -1)), int(b.get("total", -2)),
						])
					_check(ids_a == ids_b,
						"search[%s]: IDs and order match exactly (%d items)" % [label, ids_a.size()])

		unindexed_catalog.close()

	indexed_catalog.close()
	_cleanup_dir(tmp_root)
	_finish()
