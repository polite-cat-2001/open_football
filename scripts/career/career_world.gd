class_name CareerWorld
extends RefCounted
# Background simulation of another league's season. The format drives it: the
# same stage engine builds every phase and bracket, the fixtures are simulated
# with one seed, and the promotion clauses pick the clubs that go up. The
# career transition uses it so a league keeps its size with real promoted clubs
# instead of guessing by rating.

static func league_season(catalog: TeamCatalog, league_id: String,
		season_start: String, seed: int, career: Career = null,
		base_strengths: Dictionary = {}) -> Dictionary:
	if career != null:
		return CareerWorldLeagues.finish_season(
			career, catalog, league_id, season_start, false, base_strengths)
	var format = LeagueRegulations.record(league_id).get("format")
	var ids: Array = []
	for team in catalog.all_teams_for_league(league_id):
		ids.append(str(team.get("id", "")))
	if ids.is_empty():
		return {}
	ids.sort()
	var clubs := {}
	for club_id in ids:
		clubs[str(club_id)] = {"id": str(club_id), "name": str(club_id)}
	var built := CareerFactory.season_schedule(league_id, ids, season_start)
	if not (built.get("schedule") is Array) or (built["schedule"] as Array).is_empty():
		return {}
	var world := Career.new({
		"seed": seed, "club_id": "", "league_id": league_id,
		"season_start": season_start, "league_club_ids": ids,
		"schedule": built["schedule"],
		"stages_generated": built.get("stages_generated", {}),
		"results": {},
	})
	var strengths := {}
	for club_id in ids:
		var cid := str(club_id)
		if base_strengths.has(cid):
			strengths[cid] = float(base_strengths[cid])
		elif not base_strengths.is_empty():
			strengths[cid] = 55.0
		else:
			strengths[cid] = float(
				catalog.load_team_rating(int(cid)).get("average", 55.0))
	for guard in range(64):
		CareerFactory.ensure_stages(world)
		var pending: Array = []
		for fixture in world.schedule:
			if not world.results.has(str(fixture.get("id", ""))):
				pending.append(fixture)
		if pending.is_empty():
			break
		for fixture in pending:
			world.data["results"][str(fixture.get("id", ""))] = \
				CareerSeason.simulate(seed, fixture, strengths)
	var stages := {}
	var decided := {}
	if format is Dictionary:
		for stage in CareerStages.stages(format):
			var stage_id := str(stage.get("id", ""))
			if str(stage.get("kind", "")) == "knockout":
				decided[stage_id] = CareerFactory.stage_decided(world, stage_id)
			else:
				stages[stage_id] = CareerFactory.stage_table(world, {}, stage_id)
	return {
		"table": CareerFactory.season_table(world, clubs),
		"stages": stages,
		"decided": decided,
	}


static func world_season(catalog: TeamCatalog, season_start: String, seed: int,
		skip_league := "", league_ids: Array = [], career: Career = null,
		base_strengths: Dictionary = {}, finished_out: Dictionary = {}) -> Dictionary:
	# One background table per top league. The career's own league is skipped:
	# its table is the one the career actually played. A league list is only for
	# tests; the real run walks every top tier.
	var wanted := {}
	for league_id in league_ids:
		wanted[str(league_id)] = true
	var season_year := CareerWorldLeagues.season_year_of(
		skip_league if not skip_league.is_empty() else "GB1", season_start)
	var tables := {}
	for league in catalog.career_leagues():
		if int(league.get("tier", 0)) != 1:
			continue
		var league_id := str(league.get("id", ""))
		if league_id.is_empty() or league_id == skip_league:
			continue
		if not wanted.is_empty() and not wanted.has(league_id):
			continue
		var sk := CareerWorldLeagues.season_key_for(league_id, season_year) \
			if career != null else season_start
		var season := league_season(catalog, league_id, sk, seed, career, base_strengths)
		if season.is_empty():
			continue
		finished_out["%s|%s" % [sk, league_id]] = season
		var rows: Array = []
		for row in season.get("table", []):
			rows.append({
				"club_id": str(row.get("club_id", row.get("id", ""))),
				"position": int(row.get("position", 0)),
				"points": int(row.get("points", 0)),
				"played": int(row.get("played", 0)),
			})
		if not rows.is_empty():
			tables[league_id] = rows
	return tables


static func world_season_async(tree: SceneTree, catalog: TeamCatalog, season_start: String,
		seed: int, skip_league := "", league_ids: Array = [], career: Career = null,
		base_strengths: Dictionary = {}, finished_out: Dictionary = {},
		budget_ms := 5.0, force_slice := false) -> Dictionary:
	if tree == null or budget_ms <= 0.0 \
			or (not force_slice and DisplayServer.get_name() == "headless"):
		return world_season(catalog, season_start, seed, skip_league, league_ids,
			career, base_strengths, finished_out)
	var wanted := {}
	for league_id in league_ids:
		wanted[str(league_id)] = true
	var season_year := CareerWorldLeagues.season_year_of(
		skip_league if not skip_league.is_empty() else "GB1", season_start)
	var tables := {}
	var budget_usec := int(budget_ms * 1000.0)
	var slice_start := Time.get_ticks_usec()
	for league in catalog.career_leagues():
		if int(league.get("tier", 0)) != 1:
			continue
		var league_id := str(league.get("id", ""))
		if league_id.is_empty() or league_id == skip_league:
			continue
		if not wanted.is_empty() and not wanted.has(league_id):
			continue
		if Time.get_ticks_usec() - slice_start >= budget_usec:
			await tree.process_frame
			slice_start = Time.get_ticks_usec()
		var sk := CareerWorldLeagues.season_key_for(league_id, season_year) \
			if career != null else season_start
		var season := league_season(catalog, league_id, sk, seed, career, base_strengths)
		if season.is_empty():
			continue
		finished_out["%s|%s" % [sk, league_id]] = season
		var rows: Array = []
		for row in season.get("table", []):
			rows.append({
				"club_id": str(row.get("club_id", row.get("id", ""))),
				"position": int(row.get("position", 0)),
				"points": int(row.get("points", 0)),
				"played": int(row.get("played", 0)),
			})
		if not rows.is_empty():
			tables[league_id] = rows
	return tables


static func world_cups(catalog: TeamCatalog, season_start: String,
		seed: int, base_strengths: Dictionary = {}) -> Dictionary:
	# Cup winners for every UEFA association, needed by the berth map. The
	# career's own country is overwritten with the cups the career actually
	# played, so its real winner and runner-up are not simulated twice.
	var access := CareerBerths.access()
	var associations := {}
	var uefa = access.get("uefa", {})
	if uefa is Dictionary:
		for row in uefa.get("coefficients", []):
			associations[str((row as Dictionary).get("association", ""))] = true
	for key in access:
		if str(key) == "uefa":
			continue
		var conf = access[key]
		if not (conf is Dictionary):
			continue
		for slot in conf.get("slots", []):
			associations[str((slot as Dictionary).get("country", ""))] = true
	var bs := base_strengths if not base_strengths.is_empty() \
		else catalog.batch_club_strengths()
	var cups := {}
	for cup_id in CareerCompetitions.records():
		var record: Dictionary = CareerCompetitions.records()[cup_id]
		if str(record.get("kind", "")) != "cup":
			continue
		var country := str(record.get("country", ""))
		if not associations.has(country):
			continue
		var result := CareerCompetitions.simulate_cup(catalog, record, cup_id, seed, bs)
		if result.is_empty():
			continue
		var by_label: Dictionary = cups.get(country, {})
		by_label[str(record.get("label", cup_id))] = {
			"winner": str(result.get("winner", "")),
			"runner_up": str(result.get("runner_up", "")),
		}
		cups[country] = by_label
	return cups


static func world_cups_async(tree: SceneTree, catalog: TeamCatalog, season_start: String,
		seed: int, base_strengths: Dictionary = {},
		budget_ms := 5.0, force_slice := false) -> Dictionary:
	if tree == null or budget_ms <= 0.0 \
			or (not force_slice and DisplayServer.get_name() == "headless"):
		return world_cups(catalog, season_start, seed, base_strengths)
	var access := CareerBerths.access()
	var associations := {}
	var uefa = access.get("uefa", {})
	if uefa is Dictionary:
		for row in uefa.get("coefficients", []):
			associations[str((row as Dictionary).get("association", ""))] = true
	for key in access:
		if str(key) == "uefa":
			continue
		var conf = access[key]
		if not (conf is Dictionary):
			continue
		for slot in conf.get("slots", []):
			associations[str((slot as Dictionary).get("country", ""))] = true
	var bs := base_strengths if not base_strengths.is_empty() \
		else catalog.batch_club_strengths()
	var cups := {}
	var budget_usec := int(budget_ms * 1000.0)
	var slice_start := Time.get_ticks_usec()
	for cup_id in CareerCompetitions.records():
		var record: Dictionary = CareerCompetitions.records()[cup_id]
		if str(record.get("kind", "")) != "cup":
			continue
		var country := str(record.get("country", ""))
		if not associations.has(country):
			continue
		if Time.get_ticks_usec() - slice_start >= budget_usec:
			await tree.process_frame
			slice_start = Time.get_ticks_usec()
		var result := CareerCompetitions.simulate_cup(catalog, record, cup_id, seed, bs)
		if result.is_empty():
			continue
		var by_label: Dictionary = cups.get(country, {})
		by_label[str(record.get("label", cup_id))] = {
			"winner": str(result.get("winner", "")),
			"runner_up": str(result.get("runner_up", "")),
		}
		cups[country] = by_label
	return cups


static func promoted_clubs(catalog: TeamCatalog, league_id: String,
		season_start: String, seed: int, career: Career = null) -> Array:
	var format = LeagueRegulations.record(league_id).get("format")
	if not (format is Dictionary):
		return []
	var season := league_season(catalog, league_id, season_start, seed, career)
	if season.is_empty():
		return []
	return _promoted_from_season(season, format)


static func _promoted_from_season(season: Dictionary, format: Dictionary) -> Array:
	var promoted: Array = []
	for clause in format.get("promotion", []):
		var rule := str(clause.get("rule", ""))
		var source := str(clause.get("from", ""))
		var slots := maxi(1, int(clause.get("slots", 1)))
		if rule == "top":
			var table: Array = season.get("stages", {}).get(source, season.get("table", []))
			take_top(table, int(clause.get("rank", 1)), slots, promoted)
		elif rule == "winner" or rule.begins_with("losers"):
			var decided: Dictionary = season.get("decided", {}).get(source, {})
			var key := "winner" if rule == "winner" else "loser"
			var club_id := str(decided.get(key, ""))
			if not club_id.is_empty() and not promoted.has(club_id):
				promoted.append(club_id)
	return promoted


static func relegated_clubs(catalog: TeamCatalog, league_id: String,
		season_start: String, seed: int, career: Career = null) -> Array:
	var format = LeagueRegulations.record(league_id).get("format")
	if not (format is Dictionary):
		return []
	var season := league_season(catalog, league_id, season_start, seed, career)
	if season.is_empty():
		return []
	return _relegated_from_season(season, format)


static func _relegated_from_season(season: Dictionary, format: Dictionary) -> Array:
	var relegated: Array = []
	var named := {}
	for clause in format.get("relegation", []):
		var rule := str(clause.get("rule", ""))
		if rule in ["none", "unknown"]:
			continue
		var slots := maxi(1, int(clause.get("slots", 1)))
		var source := str(clause.get("from", ""))
		var table: Array = season.get("stages", {}).get(source, season.get("table", []))
		var index := table.size() - maxi(1, int(clause.get("rank", 1)))
		var added := 0
		while index >= 0 and added < slots:
			var row: Dictionary = table[index]
			var club_id := str(row.get("club_id", row.get("id", "")))
			if not club_id.is_empty() and not named.has(club_id):
				relegated.append(club_id)
				named[club_id] = true
				added += 1
			index -= 1
	return relegated


static func take_top(table: Array, rank: int, count: int, into: Array) -> void:
	var index := rank - 1
	var added := 0
	while index < table.size() and added < count:
		var row: Dictionary = table[index]
		var club_id := str(row.get("club_id", row.get("id", "")))
		if not club_id.is_empty() and not into.has(club_id):
			into.append(club_id)
			added += 1
		index += 1
