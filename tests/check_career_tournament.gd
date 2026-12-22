extends SceneTree
# Headless checks for the career tournament screen's read model: the league
# zones, the full cup bracket, the continental table, the synthetic super cup
# and a confederation competition. Mirrors the screen's data without the UI.
#
# Run:  godot --headless --path . -s res://tests/check_career_tournament.gd

var failures: Array[String] = []


func _init() -> void:
	call_deferred("_run")


func _check(condition: bool, message: String) -> void:
	if condition:
		print("  ok: ", message)
	else:
		failures.append(message)
		print("  FAIL: ", message)


func _has_marker(markers: Array, label: String) -> bool:
	for value in markers:
		if str((value as Dictionary).get("label", "")).contains(label):
			return true
	return false


func _run() -> void:
	var catalog := TeamCatalog.new()
	_check(catalog.load_data_root(), "catalog opens the database: " + catalog.error)
	if not catalog.is_loaded():
		_finish()
		return
	var teams: Array = catalog.all_teams_for_league("ES1")
	_check(not teams.is_empty(), "La Liga has clubs")
	if teams.is_empty():
		_finish()
		return
	var club_id := int(str((teams[0] as Dictionary).get("id", "0")))
	var career := CareerFactory.create(catalog, club_id, "Tournament Test", 189,
		31, "simulated")
	_check(career != null, "the career is created: " + CareerFactory.last_error)
	if career == null:
		_finish()
		return
	var snapshot := CareerFactory.snapshot(catalog, career)
	var model := CareerTournamentModel.screen(snapshot, career, catalog)
	var competitions: Array = model.get("competitions", [])
	_check(competitions.size() >= 3, "the club has a league, a cup and Europe")
	_check(str((competitions[0] as Dictionary).get("id", "")) == career.league_id,
		"the league is first")
	var league: Dictionary = model["sections"][career.league_id]
	_check(str(league.get("view", "")) == "table", "the league opens as a table")
	_check((league.get("rows", []) as Array).size() == 20,
		"the league table lists all twenty clubs")
	var markers: Array = league.get("markers", [])
	_check(_has_marker(markers, TournamentNames.short_label("CL")),
		"the league marks the top continental places")
	_check(_has_marker(markers, "Relegation"), "the league marks relegation")
	_check(str(league.get("note", "")).contains("Cup winner"),
		"the cup winner goes in the legend note")
	var cup_id := ""
	var continental_id := ""
	for value in competitions:
		var competition: Dictionary = value
		if str(competition.get("kind", "")) == "cup":
			cup_id = str(competition.get("id", ""))
		elif str(competition.get("kind", "")) == "continental":
			continental_id = str(competition.get("id", ""))
	_check(not cup_id.is_empty(), "the national cup is in the cycle")
	_check(not continental_id.is_empty(), "the continental cup is in the cycle")
	var cup: Dictionary = model["sections"][cup_id]
	_check(str(cup.get("view", "")) == "bracket", "the cup opens as a bracket")
	var rounds: Array = cup.get("rounds", [])
	_check(rounds.size() == 8, "the cup bracket has all eight rounds")
	var first: Dictionary = rounds[0]
	var real := 0
	for value in first.get("ties", []):
		if not bool((value as Dictionary).get("bye", false)):
			real += 1
	_check(real == 26, "the first cup round has 26 real ties")
	_check(int(cup.get("byes", 0)) == 102, "102 clubs receive a bye")
	var own_ties := 0
	for value in rounds:
		for tie_value in (value as Dictionary).get("ties", []):
			var tie: Dictionary = tie_value
			if bool(tie.get("own", false)) and not bool(tie.get("bye", false)):
				own_ties += 1
	_check(own_ties > 0, "the club is highlighted in the bracket")
	var continental: Dictionary = model["sections"][continental_id]
	_check(str(continental.get("view", "")) == "table",
		"the UEFA league phase opens as a table")
	_check((continental.get("rows", []) as Array).size() == 36,
		"the UEFA league phase lists all thirty-six clubs")
	_check(_has_marker(continental.get("markers", []), "Round of 16"),
		"the UEFA table marks the direct round of 16")
	_check(_has_marker(continental.get("markers", []), "Play-off"),
		"the UEFA table marks the play-off")

	# The table stays complete after the first matches, and the cup starts.
	var clubs: Array = []
	var strengths := {}
	for value in teams:
		clubs.append(value)
		var team_id := str((value as Dictionary).get("id", ""))
		strengths[team_id] = float(
			catalog.load_team_rating(int(team_id)).get("average", 55.0))
	for step in range(3):
		var fixture := CareerSeason.next_fixture(career)
		if fixture.is_empty():
			break
		CareerSeason.advance_to(career, str(fixture.get("date", "")), clubs,
			strengths)
		if career.club_id in [str(fixture.get("home", "")),
				str(fixture.get("away", ""))]:
			CareerSeason.play_next_match(career, clubs, strengths)
	var played_snapshot := CareerFactory.snapshot(catalog, career)
	var played_model := CareerTournamentModel.screen(played_snapshot, career,
		catalog)
	var played_league: Dictionary = played_model["sections"][career.league_id]
	_check((played_league.get("rows", []) as Array).size() == 20,
		"the league table stays complete after matches")

	# Play two cup rounds. The later rounds must read their scores from the
	# scheduled fixtures instead of showing placeholders.
	if not (career.data.get("results") is Dictionary):
		career.data["results"] = {}
	for step in range(2):
		for value in career.schedule:
			var fixture: Dictionary = value
			if str(fixture.get("competition", "")) != cup_id:
				continue
			var fixture_id := str(fixture.get("id", ""))
			if career.data["results"].has(fixture_id):
				continue
			career.data["results"][fixture_id] = CareerSeason.simulate(
				career.seed, fixture, strengths)
		CareerCompetitions.ensure(career)
	var cup_score_snapshot := CareerFactory.snapshot(catalog, career)
	var cup_score_model := CareerTournamentModel.screen(cup_score_snapshot, career,
		catalog)
	var cup_score_rounds: Array = cup_score_model["sections"][cup_id].get("rounds", [])
	var scored_ties := 0
	for value in (cup_score_rounds[1] as Dictionary).get("ties", []):
		var tie: Dictionary = value
		if bool(tie.get("bye", false)):
			continue
		_check(not str(tie.get("score", "")).is_empty(),
			"a played second-round tie shows its score")
		scored_ties += 1
		if scored_ties >= 2:
			break

	# A synthetic super cup: one final, then the score.
	var opponent := "418"
	(career.data["competitions"] as Array).append({
		"id": "TESTSUPER", "kind": "super_cup", "label": "Test Super Cup",
		"country": "Spain", "entrants": [career.club_id, opponent],
		"rounds": [{"name": "final", "legs": 1}], "winner": null,
		"runner_up": null, "tiebreak": {}, "dates": ["2026-08-10"],
	})
	(career.schedule as Array).append({
		"id": "TESTSUPER:final:00:0", "round": 99, "date": "2026-08-10",
		"home": career.club_id, "away": opponent, "tie": "final:00", "leg": 0,
		"group": -1, "stage": "TESTSUPER", "stage_round": 1,
		"competition": "TESTSUPER",
	})
	var super_snapshot := CareerFactory.snapshot(catalog, career)
	var super_model := CareerTournamentModel.screen(super_snapshot, career, catalog)
	var super_section: Dictionary = super_model["sections"].get("TESTSUPER", {})
	_check(not super_section.is_empty(), "the super cup is in the cycle")
	_check(str(super_section.get("view", "")) == "match",
		"the single final opens as a match")
	_check(str((super_section.get("match", {}) as Dictionary).get("home", {}).get(
		"id", "")) == career.club_id, "the club is the home side")
	(career.results as Dictionary)["TESTSUPER:final:00:0"] = {
		"home": 2, "away": 1,
	}
	var scored_snapshot := CareerFactory.snapshot(catalog, career)
	var scored_model := CareerTournamentModel.screen(scored_snapshot, career,
		catalog)
	var scored_super: Dictionary = scored_model["sections"].get("TESTSUPER", {})
	_check(str((scored_super.get("match", {}) as Dictionary).get("score", "")) \
		== "2–1", "the super cup shows the score")

	# A confederation career: 333 is a Copa Libertadores entrant, so the block
	# has the club's entry and the current stage is either the groups or the
	# knockout, never a crash on the missing schedule fixtures.
	var conf_club := 333
	var bra_career := CareerFactory.create(catalog, conf_club, "Conf Test", 189, 32)
	_check(bra_career != null,
		"the confederation career is created: " + CareerFactory.last_error)
	if bra_career != null:
		var bra_snapshot := CareerFactory.snapshot(catalog, bra_career)
		var bra_model := CareerTournamentModel.screen(bra_snapshot, bra_career,
			catalog)
		var conf_id := ""
		for value in bra_model.get("competitions", []):
			if str((value as Dictionary).get("kind", "")) == "continental":
				conf_id = str((value as Dictionary).get("id", ""))
		_check(not conf_id.is_empty(), "the confederation cup is in the cycle")
		if not conf_id.is_empty():
			var conf: Dictionary = bra_model["sections"][conf_id]
			var view := str(conf.get("view", ""))
			_check(view == "groups" or view == "bracket",
				"the confederation shows its current stage")
			if view == "groups":
				_check((conf.get("groups", []) as Array).size() > 0,
					"the confederation groups are drawn")
			else:
				_check((conf.get("rounds", []) as Array).size() > 0,
					"the confederation bracket is drawn")

	# A split season: the regular table and both group tables are in the model,
	# the current groups first, zones only on the table that decides them.
	var dk_teams: Array = catalog.all_teams_for_league("DK1")
	_check(not dk_teams.is_empty(), "the Danish league has clubs")
	if not dk_teams.is_empty():
		var dk_id := int(str((dk_teams[0] as Dictionary).get("id", "0")))
		var dk := CareerFactory.create(catalog, dk_id, "Split Test", 189, 33)
		_check(dk != null, "the Danish career is created: " + CareerFactory.last_error)
		if dk != null:
			var dk_strengths := {}
			for value in dk_teams:
				var id := str((value as Dictionary).get("id", ""))
				dk_strengths[id] = float(
					catalog.load_team_rating(int(id)).get("average", 55.0))
			if not (dk.data.get("results") is Dictionary):
				dk.data["results"] = {}
			for value in dk.schedule:
				var fixture: Dictionary = value
				if str(fixture.get("stage", "")) == "regular":
					dk.data["results"][str(fixture.get("id", ""))] = \
						CareerSeason.simulate(dk.seed, fixture, dk_strengths)
			CareerFactory.ensure_stages(dk)
			var undated := 0
			for value in dk.schedule:
				var fixture: Dictionary = value
				if ["championship", "qualifying"].has(
						str(fixture.get("stage", ""))) \
						and str(fixture.get("date", "")).is_empty():
					undated += 1
			_check(undated == 0, "both split groups get fixture dates")
			for value in dk.schedule:
				var fixture: Dictionary = value
				if not ["championship", "qualifying"].has(
						str(fixture.get("stage", ""))):
					continue
				if int(fixture.get("stage_round", 0)) > 4:
					continue
				dk.data["results"][str(fixture.get("id", ""))] = \
					CareerSeason.simulate(dk.seed, fixture, dk_strengths)
			var last_date := ""
			for value in dk.schedule:
				var fixture: Dictionary = value
				var date := str(fixture.get("date", ""))
				if dk.results.has(str(fixture.get("id", ""))) and date > last_date:
					last_date = date
			if not last_date.is_empty():
				dk.data["date"] = CareerSeason.add_days(last_date, 1)
			var dk_snapshot := CareerFactory.snapshot(catalog, dk)
			var dk_model := CareerTournamentModel.screen(dk_snapshot, dk, catalog)
			var split: Dictionary = dk_model["sections"].get(dk.league_id, {})
			_check(str(split.get("view", "")) == "tables",
				"the split league shows all stage tables")
			var split_tables: Array = split.get("tables", [])
			_check(split_tables.size() == 3,
				"the split league lists the regular and both group tables")
			var split_regular: Dictionary = {}
			var split_qualifying: Dictionary = {}
			var split_champ: Dictionary = {}
			for value in split_tables:
				var table: Dictionary = value
				if str(table.get("id", "")) == "regular":
					split_regular = table
				elif str(table.get("id", "")) == "qualifying":
					split_qualifying = table
				elif str(table.get("id", "")) == "championship":
					split_champ = table
			if not split_tables.is_empty():
				_check(bool((split_tables[0] as Dictionary).get("current", false)),
					"the current stage is first")
			_check(str(split_regular.get("meta", "")).begins_with("FINAL"),
				"the regular table is marked final")
			_check(_has_marker(split_qualifying.get("markers", []), "Relegation"),
				"the qualifying table keeps its relegation zone")
			_check(_has_marker(split_champ.get("markers", []), TournamentNames.short_label("CL")),
				"the ranking table keeps the European zones")
			_check((split_regular.get("markers", []) as Array).is_empty(),
				"the regular table has no invented zones")

	# Apertura/Clausura are two tournaments: separate chips, two tables each.
	var ar_teams: Array = catalog.all_teams_for_league("ARGC")
	_check(not ar_teams.is_empty(), "the Argentine league has clubs")
	if not ar_teams.is_empty():
		var ar_id := int(str((ar_teams[0] as Dictionary).get("id", "0")))
		var ar := CareerFactory.create(catalog, ar_id, "Phase Test", 189, 34)
		_check(ar != null, "the Argentine career is created: " + CareerFactory.last_error)
		if ar != null:
			var ar_strengths := {}
			for value in ar_teams:
				var id := str((value as Dictionary).get("id", ""))
				ar_strengths[id] = float(
					catalog.load_team_rating(int(id)).get("average", 55.0))
			if not (ar.data.get("results") is Dictionary):
				ar.data["results"] = {}
			for value in ar.schedule:
				var fixture: Dictionary = value
				if str(fixture.get("stage", "")) == "apertura_regular":
					ar.data["results"][str(fixture.get("id", ""))] = \
						CareerSeason.simulate(ar.seed, fixture, ar_strengths)
			for value in ar.schedule:
				var fixture: Dictionary = value
				if str(fixture.get("stage", "")) != "clausura_regular":
					continue
				if int(fixture.get("stage_round", 0)) > 5:
					continue
				ar.data["results"][str(fixture.get("id", ""))] = \
					CareerSeason.simulate(ar.seed, fixture, ar_strengths)
			var ar_last := ""
			for value in ar.schedule:
				var fixture: Dictionary = value
				var date := str(fixture.get("date", ""))
				if ar.results.has(str(fixture.get("id", ""))) and date > ar_last:
					ar_last = date
			if not ar_last.is_empty():
				ar.data["date"] = CareerSeason.add_days(ar_last, 1)
			var ar_snapshot := CareerFactory.snapshot(catalog, ar)
			var ar_model := CareerTournamentModel.screen(ar_snapshot, ar, catalog)
			var phase_ids: Array = []
			for value in ar_model.get("competitions", []):
				var comp: Dictionary = value
				if str(comp.get("base_id", "")) == ar.league_id:
					phase_ids.append(str(comp.get("id", "")))
			_check(phase_ids.has("ARGC:apertura")
				and phase_ids.has("ARGC:clausura"),
				"the league splits into Apertura and Clausura chips")
			_check(phase_ids.has("ARGC:aggregate"),
				"the season aggregate is a separate Season chip")
			var apertura: Dictionary = ar_model["sections"].get(
				"ARGC:apertura", {})
			var clausura: Dictionary = ar_model["sections"].get(
				"ARGC:clausura", {})
			_check((apertura.get("tables", []) as Array).size() == 2,
				"the Apertura tab has its two groups")
			_check((clausura.get("tables", []) as Array).size() == 2,
				"the Clausura tab has its two groups")
			_check(bool(clausura.get("current", false)),
				"the current phase is marked")
			_check(str(clausura.get("note", "")).contains("aggregate"),
				"the link to the season aggregate is written under the table")
	_finish()


func _finish() -> void:
	print("== check_career_tournament: ",
		"PASS" if failures.is_empty() else "FAIL",
		" (", failures.size(), " failures) ==")
	quit(0 if failures.is_empty() else 1)
