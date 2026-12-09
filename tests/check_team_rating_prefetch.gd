extends SceneTree
# Headless check for the background rating prefetch: a league's ratings arrive
# from a worker, land in the catalog's cache, agree with the synchronous path,
# and the worker is joined before exit.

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
	var catalog := TeamCatalog.new()
	if not catalog.load_data_root(""):
		_check(false, "the catalog opens: " + catalog.error)
		_finish()
		return

	var ids: Array = []
	for country in catalog.countries():
		var leagues := catalog.leagues_for_country(int(country.get("id", 0)))
		if leagues.is_empty():
			continue
		for team in catalog.teams_for_league(int(leagues[0].get("id", 0))):
			ids.append(int(team.get("id", 0)))
		if ids.size() >= 2:
			break
	_check(ids.size() >= 2, "a league lists several teams")
	if ids.size() < 2:
		_finish()
		return
	_check(catalog.cached_team_rating(int(ids[0])).is_empty(),
		"nothing is cached before the prefetch")

	var reported: Array = []
	catalog.rating_ready.connect(func(team_id: int) -> void: reported.append(team_id))
	catalog.prefetch_ratings(ids)
	var deadline := Time.get_ticks_msec() + 15000
	while reported.size() < ids.size() and Time.get_ticks_msec() < deadline:
		await process_frame
	_check(reported.size() == ids.size(),
		"rating_ready fires for every requested team (%d/%d)" % [reported.size(), ids.size()])

	var cached := true
	for team_id in ids:
		if catalog.cached_team_rating(team_id).is_empty():
			cached = false
			break
	_check(cached, "every prefetched rating is cached")
	# A team outside the prefetched league: the synchronous path must still compute.
	var national := catalog.national_league_id()
	var outside_id := 0
	if national > 0:
		var outside := catalog.teams_for_league(national)
		if not outside.is_empty():
			outside_id = int((outside[0] as Dictionary).get("id", 0))
	_check(outside_id > 0 and not ids.has(outside_id),
		"a team outside the prefetched league is available")
	if outside_id > 0:
		_check(catalog.cached_team_rating(outside_id).is_empty(),
			"the outside team is not cached yet")
		_check(not catalog.load_team_rating(outside_id).is_empty(),
			"load_team_rating still computes synchronously")
		_check(not catalog.cached_team_rating(outside_id).is_empty(),
			"the synchronous load lands in the cache")

	# Same database, same formula: the worker must agree with a synchronous load.
	var sync := TeamCatalog.new()
	sync.load_data_root("")
	var equal := true
	for team_id in ids:
		if catalog.cached_team_rating(team_id) != sync.load_team_rating(team_id):
			equal = false
			break
	_check(equal, "prefetched ratings equal a synchronous load")

	# Teardown must never leave the worker running under the engine shutdown.
	catalog.prefetch_wait()
	_finish()


func _finish() -> void:
	if failures.is_empty():
		print("CHECK PASS: team rating prefetch")
		quit(0)
	else:
		for failure in failures:
			print("CHECK FAIL: ", failure)
		quit(1)
