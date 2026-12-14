extends SceneTree
# Headless check for the Korean league data: K League 1's 33-round regular
# season, the Final A / Final B split and the promotion / relegation move with
# K League 2. The database rows are not created here; the test expects the
# Korea append to be present in the game database.
#
# Run:  godot --headless --path . -s res://tests/check_korea_league.gd

const CLUB_ID := 6500  # FC Seoul
const SECOND_TIER_CLUB := 3301  # Suwon Samsung Bluewings
const NATIONALITY := 87  # South Korea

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
	print("== check_korea_league: ", "PASS" if failures.is_empty() else "FAIL",
		" (", failures.size(), " failures) ==")
	quit(0 if failures.is_empty() else 1)


func _run() -> void:
	var catalog := TeamCatalog.new()
	_check(catalog.load_data_root(), "catalog opens the database: " + catalog.error)
	if not catalog.is_loaded():
		_finish()
		return
	_check(catalog.all_teams_for_league("RSK1").size() == 12,
		"K League 1 has 12 clubs")
	_check(catalog.all_teams_for_league("RSK2").size() == 17,
		"K League 2 has 17 clubs")
	var regulations := LeagueRegulations.record("RSK1")
	var format = regulations.get("format")
	_check(format is Dictionary, "K League 1 has a season format")
	if format is Dictionary:
		_check((format.get("stages", []) as Array).size() == 3,
			"the format has a regular season and two split groups")
		_check((format.get("relegation", []) as Array).size() == 1,
			"the bottom of Final B is the relegation rule")
	_check(CareerPyramids.record("RSK1").get("level") == 1,
		"K League 1 is the top tier")
	_check(CareerPyramids.record("RSK2").get("level") == 2,
		"K League 2 is the second tier")
	_check(int(CareerPyramids.record("RSK2").get("format", {}).get("rounds", 0)) == 34,
		"K League 2 plays 34 rounds")

	var career := CareerFactory.create(catalog, CLUB_ID, "Korea Manager",
		NATIONALITY, 189)
	_check(career != null, "the Korean career is created: " + CareerFactory.last_error)
	if career == null:
		_finish()
		return
	var window := LeagueRegulations.window_for_season("RSK1", career.season_start)
	_check(str(window.get("start", "")) == "2026-02-28",
		"the first season opens on 28 February 2026")
	var regular := _stage_fixtures(career, "regular")
	_check(regular.size() == 198, "the regular season is 33 rounds of six games")
	var max_round := 0
	for fixture in regular:
		max_round = maxi(max_round, int((fixture as Dictionary).get("stage_round", 0)))
	_check(max_round == 33, "the regular season runs to matchday 33")

	var strengths := {}
	for value in catalog.all_teams_for_league("RSK1"):
		var club_id := str((value as Dictionary).get("id", ""))
		strengths[club_id] = float(
			catalog.load_team_rating(int(club_id)).get("average", 55.0))
	_play_all(career, catalog, strengths, "regular")
	var last_regular := ""
	for fixture in _stage_fixtures(career, "regular"):
		last_regular = maxi_date(last_regular, str((fixture as Dictionary).get("date", "")))
	career.data["date"] = CareerSeason.add_days(last_regular, 1)
	CareerFactory.ensure_stages(career)
	_check(_stage_fixtures(career, "championship").size() == 15,
		"Final A is generated after the regular season")
	_check(_stage_fixtures(career, "relegation").size() == 15,
		"Final B is generated after the regular season")
	_check(CareerFactory.stage_table(career, {}, "championship").size() == 6,
		"Final A holds the top six")
	_check(CareerFactory.stage_table(career, {}, "relegation").size() == 6,
		"Final B holds the bottom six")

	_play_all(career, catalog, strengths)
	_check(CareerSeason.next_fixture(career).is_empty(),
		"the whole season is played")
	var transition := CareerSeason.transition(catalog, career)
	_check(not transition.is_empty(), "the season transition is built")
	if not transition.is_empty():
		var review: Dictionary = transition.get("review", {})
		_check((review.get("relegated", []) as Array).size() == 1,
			"one club is relegated from K League 1")
		_check((transition.get("league_club_ids", []) as Array).size() == 12,
			"the league stays at twelve clubs")
		_check(str(transition.get("league_id", "")) == "RSK1",
			"FC Seoul stays in K League 1")

	var second := CareerFactory.create(catalog, SECOND_TIER_CLUB, "Korea Manager",
		NATIONALITY, 190)
	_check(second != null, "the K League 2 career is created: " + CareerFactory.last_error)
	if second != null:
		_check(second.schedule.size() == 272,
			"K League 2 plays 272 fixtures")

	catalog.close()
	_finish()


func _stage_fixtures(career: Career, stage_id: String) -> Array:
	var fixtures: Array = []
	for value in career.schedule:
		if str((value as Dictionary).get("stage", "")) == stage_id:
			fixtures.append(value)
	return fixtures


func _play_all(career: Career, catalog: TeamCatalog, strengths: Dictionary,
		only_stage := "") -> void:
	for _pass in range(8):
		CareerFactory.ensure_stages(career)
		var pending: Array = []
		for value in career.schedule:
			var fixture: Dictionary = value
			if not only_stage.is_empty() and str(fixture.get("stage", "")) != only_stage:
				continue
			if not career.results.has(str(fixture.get("id", ""))):
				pending.append(fixture)
		if pending.is_empty():
			return
		for value in pending:
			var fixture: Dictionary = value
			for side in ["home", "away"]:
				var club_id := str(fixture.get(side, ""))
				if not strengths.has(club_id):
					strengths[club_id] = float(
						catalog.load_team_rating(int(club_id)).get("average", 55.0))
			career.data["results"][str(fixture.get("id", ""))] = \
				CareerSeason.simulate(career.seed, fixture, strengths)
		if not only_stage.is_empty():
			return


func maxi_date(a: String, b: String) -> String:
	return b if b > a else a
