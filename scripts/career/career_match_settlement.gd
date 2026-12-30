class_name CareerMatchSettlement
extends RefCounted
# Post-match settlement for Career 3D Match (spec §9.0-9.2).
# Converts a finished (or forfeited) C++ 3D match report into the career save
# pipeline: CareerSeason.play_next_match(..., preset_own_result), match_events,
# CareerCondition (real fatigue, yellow_red, own_goal, forfeit_mode),
# CareerFinances, CareerSummary, pre-sacking matchday snapshot, CareerBoard
# (with extra_trust_delta for forfeit), CareerJobs.enter_unemployed, CareerInbox,
# CareerAdvance.tick, and autosave.


static func setup_from_package(pkg: Dictionary, own_side: String) -> Dictionary:
	var meta: Dictionary = pkg.get("fixture_meta", {}) \
		if pkg.get("fixture_meta") is Dictionary else {}
	var home_pkg: Dictionary = pkg.get("home", {}) if pkg.get("home") is Dictionary else {}
	var away_pkg: Dictionary = pkg.get("away", {}) if pkg.get("away") is Dictionary else {}
	return {
		"fixture_id": str(meta.get("fixture_id", "")),
		"round": int(meta.get("round", 0)),
		"date": str(meta.get("date", "")),
		"home": own_side == "home",
		"competition": str(meta.get("competition_name", "")),
		"home_team": _team_ref_from_pkg(home_pkg),
		"away_team": _team_ref_from_pkg(away_pkg),
		"home_lineup": _lineup_from_pkg(home_pkg),
		"away_lineup": _lineup_from_pkg(away_pkg),
	}


static func commit_played(career: Career, catalog: TeamCatalog, store,
		ctx: Dictionary, pkg: Dictionary, report: Dictionary) -> Dictionary:
	if career == null or catalog == null:
		return {}
	var fixture: Dictionary = ctx.get("fixture", {}) \
		if ctx.get("fixture") is Dictionary else {}
	var rules: Dictionary = ctx.get("rules", {}) \
		if ctx.get("rules") is Dictionary else {}
	var own_side := str(ctx.get("own_side", "home"))

	var s0 := int(report.get("score0", 0))
	var s1 := int(report.get("score1", 0))
	var score: Dictionary = {"home": s0, "away": s1}
	var had_et := bool(report.get("had_extra_time", false))
	if had_et:
		score["et"] = {
			"home": int(report.get("et_score0", 0)),
			"away": int(report.get("et_score1", 0)),
		}
	var had_shootout := bool(report.get("had_shootout", false))
	if had_shootout:
		score["pens"] = {
			"home": int(report.get("shootout_score0", 0)),
			"away": int(report.get("shootout_score1", 0)),
		}
		score["decided_by"] = "pens"
	elif bool(rules.get("is_second_leg", false)) and bool(rules.get("away_goals", false)):
		var agg0 := int(rules.get("leg1_home", 0)) + s0
		var agg1 := int(rules.get("leg1_away", 0)) + s1
		if agg0 == agg1:
			score["decided_by"] = "away_goals"
		elif had_et:
			score["decided_by"] = "extra_time"
	elif had_et:
		score["decided_by"] = "extra_time"

	var setup := setup_from_package(pkg, own_side)
	var refs_by_id := _refs_by_id_from_pkg(pkg)
	var events := _build_events(report, refs_by_id, true)
	var match_result := {
		"score": score,
		"et": score.get("et", null),
		"pens": score.get("pens", null),
		"decided_by": str(score.get("decided_by", "")),
		"forfeit": false,
		"events": events,
	}
	var fatigue_map := _fatigue_map_from_report(report)
	return _finalize_settlement(
		career, catalog, store, ctx, fixture, setup, score, match_result,
		fatigue_map, false, -1, 0)


static func commit_forfeit(career: Career, catalog: TeamCatalog, store,
		ctx: Dictionary, pkg: Dictionary, report: Dictionary) -> Dictionary:
	if career == null or catalog == null:
		return {}
	var fixture: Dictionary = ctx.get("fixture", {}) \
		if ctx.get("fixture") is Dictionary else {}
	var own_side := str(ctx.get("own_side", "home"))
	var own_idx := 0 if own_side == "home" else 1

	var s0 := int(report.get("score0", 0))
	var s1 := int(report.get("score1", 0))
	var own_goals := s0 if own_idx == 0 else s1
	var opp_goals := s1 if own_idx == 0 else s0

	var score: Dictionary = {}
	if opp_goals - own_goals > 3:
		score = {"home": s0, "away": s1}
	elif own_idx == 0:
		score = {"home": 0, "away": 3}
	else:
		score = {"home": 3, "away": 0}
	score["forfeit"] = true
	score["forfeit_loser"] = career.club_id

	if bool(report.get("had_extra_time", false)) \
			or bool(report.get("had_shootout", false)) \
			or int(report.get("match_phase", 0)) == 5:
		score["decided_by"] = "forfeit"

	var setup := setup_from_package(pkg, own_side)
	var refs_by_id := _refs_by_id_from_pkg(pkg)
	# Discard goals/assists on forfeit; preserve cards and substitutions.
	var events := _build_events(report, refs_by_id, false)
	var match_result := {
		"score": score,
		"et": null,
		"pens": null,
		"decided_by": str(score.get("decided_by", "")),
		"forfeit": true,
		"events": events,
	}
	var fatigue_map := _fatigue_map_from_report(report)
	var ended_minute := maxi(1, int(report.get("ended_minute", 1)))
	return _finalize_settlement(
		career, catalog, store, ctx, fixture, setup, score, match_result,
		fatigue_map, true, ended_minute, -5)


static func _finalize_settlement(career: Career, catalog: TeamCatalog, store,
		ctx: Dictionary, fixture: Dictionary, setup: Dictionary,
		score: Dictionary, match_result: Dictionary,
		real_fatigue_map: Dictionary, forfeit_mode: bool,
		ended_minute_override: int, extra_trust_delta: int) -> Dictionary:
	var match_date := str(fixture.get("date", career.date))
	var league_clubs := _league_clubs(career, catalog)
	var strengths := _strengths(career, catalog, league_clubs)
	var played := CareerSeason.play_next_match(
		career, league_clubs, strengths, catalog, score)
	if played.is_empty():
		return {"ok": false, "error": CareerSeason.last_error}

	var fid := str(played.get("id", fixture.get("id", "")))
	var settled_score: Dictionary = career.results.get(fid, score)
	match_result["score"] = settled_score
	match_result["et"] = settled_score.get("et", null)
	match_result["pens"] = settled_score.get("pens", null)
	match_result["decided_by"] = str(settled_score.get("decided_by", ""))

	if not (career.data.get("match_events") is Dictionary):
		career.data["match_events"] = {}
	career.data["match_events"][fid] = CareerMatchEvents.from_own_match(
		played, setup, settled_score, match_result)

	var comp_id := str(played.get("competition", career.league_id))
	var comp_name := str(ctx.get("competition_name", setup.get("competition", "")))
	var cond_events := CareerCondition.apply_match_outcome(
		career, played, setup, match_result, comp_id,
		real_fatigue_map, forfeit_mode, ended_minute_override)

	CareerFinances.on_match_played(
		career, catalog, played, settled_score,
		str(played.get("home", "")) == career.club_id)
	CareerSummary.on_match_played(career, catalog, played, settled_score)

	# Pre-compute matchday snapshot strictly BEFORE enter_unemployed() clears
	# club_id / league_id / schedule / results.
	var clubs_map := {}
	for club in league_clubs:
		var cid := str(club.get("id", ""))
		clubs_map[cid] = catalog.career_club(int(cid))
	var matchday_snapshot := CareerSeason.matchday_state(
		career, clubs_map, comp_name, played, catalog)

	var board_res := CareerBoard.on_match_played(
		career, catalog, played, settled_score, setup, extra_trust_delta)
	var sacked := bool(board_res.get("sacked", false))
	var sacked_msg_id := ""
	if sacked:
		CareerJobs.enter_unemployed(career, catalog, "sacked")
		sacked_msg_id = _latest_sacked_msg_id(career)

	CareerInbox.ingest_events(career, catalog, cond_events, match_date)
	var tick := CareerAdvance.tick(career, catalog)
	var inbox_stop_id := sacked_msg_id if not sacked_msg_id.is_empty() \
		else str(tick.get("inbox_stop_id", ""))

	var dirty := true
	if career.autosave and store != null and store.has_method("save"):
		var saved := bool(store.save(career))
		dirty = not saved

	var post_match_result := {
		"ok": true,
		"fixture": played.duplicate(true),
		"score": settled_score.duplicate(true),
		"matchday": matchday_snapshot,
		"inbox_stop_id": inbox_stop_id,
		"tick_events": tick.get("events", []),
		"dirty": dirty,
		"sacked": sacked,
		"forfeit": forfeit_mode,
	}
	CareerSession.post_match_result = post_match_result
	return post_match_result


static func _player_ref_from_pkg(p: Dictionary) -> Dictionary:
	var first := str(p.get("first_name", ""))
	var last := str(p.get("last_name", ""))
	var full := ("%s %s" % [first, last]).strip_edges()
	if full.is_empty():
		full = last
	return {
		"id": str(int(p.get("database_id", 0))),
		"name": full,
		"last_name": last,
		"shirt_number": int(p.get("shirt_number", -1)),
		"role": str(p.get("role", "CM")),
		"rating": int(round(float(p.get("base_stat", 0.6)) * 100.0)),
	}


static func _team_ref_from_pkg(team_pkg: Dictionary) -> Dictionary:
	return {
		"id": str(int(team_pkg.get("id", 0))),
		"name": str(team_pkg.get("name", "")),
		"logo": str(team_pkg.get("logo_url", "")),
	}


static func _lineup_from_pkg(team_pkg: Dictionary) -> Dictionary:
	var players: Array = team_pkg.get("players", []) \
		if team_pkg.get("players") is Array else []
	var formation: Array = team_pkg.get("formation", []) \
		if team_pkg.get("formation") is Array else []
	var slots: Array = []
	var starter_count := mini(11, players.size())
	for i in range(starter_count):
		var p: Dictionary = players[i] if players[i] is Dictionary else {}
		var f: Dictionary = formation[i] \
			if i < formation.size() and formation[i] is Dictionary else {}
		var role := str(f.get("role", p.get("role", "CM")))
		if role.is_empty():
			role = "CM"
		slots.append({
			"position": role,
			"role": role,
			"player": _player_ref_from_pkg(p),
		})
	var bench: Array = []
	for i in range(starter_count, players.size()):
		var p: Dictionary = players[i] if players[i] is Dictionary else {}
		if bool(p.get("blocked", false)):
			continue
		bench.append(_player_ref_from_pkg(p))
		if bench.size() >= CareerMatch.MATCHDAY_BENCH:
			break
	var form_code := CareerFormations.normalize(str(team_pkg.get("formation_code", CareerFormations.DEFAULT)))
	return {
		"formation": form_code,
		"formation_label": CareerFormations.label(form_code),
		"slots": slots,
		"bench": bench,
	}


static func _refs_by_id_from_pkg(pkg: Dictionary) -> Dictionary:
	var out := {}
	for side_key in ["home", "away"]:
		var team_pkg = pkg.get(side_key)
		if not (team_pkg is Dictionary):
			continue
		for p in (team_pkg as Dictionary).get("players", []):
			if not (p is Dictionary):
				continue
			var db_id := int((p as Dictionary).get("database_id", 0))
			if db_id > 0:
				out[db_id] = _player_ref_from_pkg(p)
	return out


static func _ref_for(refs_by_id: Dictionary, db_id: int) -> Dictionary:
	if db_id <= 0:
		return {}
	if refs_by_id.has(db_id):
		return (refs_by_id[db_id] as Dictionary).duplicate(true)
	return {
		"id": str(db_id),
		"name": "",
		"last_name": "",
		"shirt_number": -1,
		"role": "CM",
		"rating": 60,
	}


static func _build_events(report: Dictionary, refs_by_id: Dictionary,
		include_goals: bool) -> Array:
	var events: Array = []
	if include_goals:
		for raw_g in report.get("goals", []):
			if not (raw_g is Dictionary):
				continue
			var g: Dictionary = raw_g
			var team_str := "home" if int(g.get("team", 0)) == 0 else "away"
			var is_og := bool(g.get("own_goal", false))
			var is_pen := bool(g.get("penalty", false))
			var ev_type := "own_goal" if is_og else ("penalty" if is_pen else "goal")
			var scorer_id := int(g.get("scorer_id", -1))
			var assist_id := int(g.get("assist_id", -1))
			var assist_ref = null
			if assist_id > 0 and not is_og and not is_pen:
				assist_ref = _ref_for(refs_by_id, assist_id)
			events.append({
				"minute": int(g.get("minute", 1)),
				"team": team_str,
				"type": ev_type,
				"player": _ref_for(refs_by_id, scorer_id),
				"assist": assist_ref,
			})
	for raw_c in report.get("cards", []):
		if not (raw_c is Dictionary):
			continue
		var c: Dictionary = raw_c
		var team_str := "home" if int(c.get("team", 0)) == 0 else "away"
		var kind := str(c.get("kind", "yellow"))
		if kind not in ["yellow", "yellow_red", "red"]:
			kind = "yellow"
		events.append({
			"minute": int(c.get("minute", 1)),
			"team": team_str,
			"type": kind,
			"player": _ref_for(refs_by_id, int(c.get("player_id", -1))),
		})
	for raw_s in report.get("subs", []):
		if not (raw_s is Dictionary):
			continue
		var s: Dictionary = raw_s
		var team_str := "home" if int(s.get("team", 0)) == 0 else "away"
		events.append({
			"minute": int(s.get("minute", 1)),
			"team": team_str,
			"type": "sub",
			"player": _ref_for(refs_by_id, int(s.get("in_id", -1))),
			"player_out": _ref_for(refs_by_id, int(s.get("out_id", -1))),
		})
	events.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		return int(a.get("minute", 0)) < int(b.get("minute", 0)))
	return events


static func _fatigue_map_from_report(report: Dictionary) -> Dictionary:
	var out := {}
	var raw = report.get("fatigue", {})
	if raw is Dictionary:
		for k in raw:
			out[str(int(k))] = clampi(int(raw[k]), 0, 100)
	return out


static func _latest_sacked_msg_id(career: Career) -> String:
	var inbox = career.data.get("inbox")
	if not (inbox is Dictionary):
		return ""
	var messages = (inbox as Dictionary).get("messages")
	if not (messages is Array):
		return ""
	for i in range((messages as Array).size() - 1, -1, -1):
		var item = messages[i]
		if not (item is Dictionary):
			continue
		if bool(item.get("archived", false)) or bool(item.get("read", false)):
			continue
		if str(item.get("category", "")) == "board.sacked":
			return str(item.get("id", ""))
	return ""


static func _league_clubs(career: Career, catalog: TeamCatalog) -> Array:
	if career.league_club_ids.is_empty():
		return catalog.all_teams_for_league(career.league_id)
	var clubs: Array = []
	for club_id in career.league_club_ids:
		var club := catalog.career_club(int(club_id))
		if not club.is_empty():
			clubs.append(club)
	return clubs


static func _strengths(career: Career, catalog: TeamCatalog, league_clubs: Array) -> Dictionary:
	var out := {}
	for club in league_clubs:
		var cid := str(club.get("id", ""))
		out[cid] = CareerSeason.squad_strength(
			CareerSquad.roster(catalog, career, int(cid), false))
	return out
