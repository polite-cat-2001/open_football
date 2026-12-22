extends SceneTree
# Headless parity & multi-frame yield check for Ticket 07:
# CareerFactory.create_async() and CareerSeason.next_season_async().
#
# Run: godot --headless --path . -s res://tests/check_career_async_lifecycle.gd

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
	print("== check_career_async_lifecycle: ", "PASS" if failures.is_empty() else "FAIL",
		" (", failures.size(), " failures) ==")
	quit(0 if failures.is_empty() else 1)


func _normalized_save(career: Career) -> Dictionary:
	var d := career.to_save().duplicate(true)
	d.erase("id")
	d.erase("created_at")
	d.erase("updated_at")
	return d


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
	var catalog := TeamCatalog.new()
	_check(catalog.load_data_root(), "catalog opens DB: " + catalog.error)
	if not catalog.is_loaded():
		_finish()
		return

	# 1. CareerFactory.create_async() parity vs create() — europe_mode = "real" and "none".
	for emode in ["real", "none"]:
		var sync_c := CareerFactory.create(catalog, 131, "Async Boss", 189, 777, emode, "static")
		var f0 := Engine.get_process_frames()
		var async_c := await CareerFactory.create_async(
			self, catalog, 131, "Async Boss", 189, 777, emode, "static", 5.0, true)
		var yields := Engine.get_process_frames() - f0
		_check(sync_c != null and async_c != null,
			"create_async[%s] produced a valid career" % emode)
		_check(yields >= 2,
			"create_async[%s] yielded >= 2 frames (yields=%d)" % [emode, yields])
		if sync_c != null and async_c != null:
			_check(JSON.stringify(_normalized_save(async_c)) == JSON.stringify(_normalized_save(sync_c)),
				"create_async[%s] matches create() bit-for-bit" % emode)

	# 2. CareerSeason.next_season_async() parity vs next_season() on UEFA + 3 open world leagues.
	var base := CareerFactory.create(catalog, 131, "Rollover Boss", 189, 42, "real", "static")
	for lid in ["GB1", "IT1", "DE1"]:
		CareerWorldLeagues.ensure_up_to(base, catalog, lid, "2026-10-15")
	var trans := _finish_own_season(base, catalog)
	_check(not trans.is_empty(), "season 1 completed and transition built")

	var c_sync := Career.from_save(base.to_save().duplicate(true))
	var c_async := Career.from_save(base.to_save().duplicate(true))
	var trans_sync := trans.duplicate(true)
	var trans_async := trans.duplicate(true)

	var ok_sync := CareerSeason.next_season(c_sync, catalog, trans_sync)
	var nf0 := Engine.get_process_frames()
	var ok_async := await CareerSeason.next_season_async(
		self, c_async, catalog, trans_async, 5.0, true)
	var n_yields := Engine.get_process_frames() - nf0

	_check(ok_sync and ok_async, "both next_season and next_season_async succeeded")
	_check(n_yields >= 2, "next_season_async yielded >= 2 frames (yields=%d)" % n_yields)
	_check(JSON.stringify(c_async.to_save()) == JSON.stringify(c_sync.to_save()),
		"next_season_async matches next_season bit-for-bit (world_seasons/berths/continental/rosters/archive/schedule)")

	var busy := root.get_node_or_null("UiBusy")
	_check(busy != null and not bool(busy.call("is_busy")),
		"UiBusy is idle after async lifecycle checks")

	catalog.close()
	_finish()
