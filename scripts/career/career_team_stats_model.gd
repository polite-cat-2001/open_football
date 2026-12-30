class_name CareerTeamStatsModel
extends RefCounted
# Pure read-only team analytics model for TEAM STATS (3 tabs + right club
# summary card). Works over both the active career's competitions and saved
# world_leagues states without mutating career.data.


static func compute_streak(results_chrono: Array) -> String:
	if results_chrono.is_empty():
		return "—"
	var last := str(results_chrono[-1])
	var same_run := 0
	for i in range(results_chrono.size() - 1, -1, -1):
		if str(results_chrono[i]) == last:
			same_run += 1
		else:
			break
	if last == "W" and same_run >= 2:
		return "W%d" % same_run
	if last == "L" and same_run >= 2:
		return "L%d" % same_run
	if last == "D" and same_run >= 2:
		return "D%d" % same_run
	var unbeaten := 0
	for i in range(results_chrono.size() - 1, -1, -1):
		var r := str(results_chrono[i])
		if r == "W" or r == "D":
			unbeaten += 1
		else:
			break
	if unbeaten >= 3:
		return "U%d" % unbeaten
	return "%s1" % last


static func build(career: Career, catalog: TeamCatalog, competition_id: String,
		world_league_state: Dictionary = {}) -> Dictionary:
	if career == null or catalog == null or competition_id.is_empty():
		return {"competition_id": competition_id, "rows": [], "summaries": {}}

	var is_world := not world_league_state.is_empty()
	var fixtures: Array = []
	var results: Dictionary
	var match_events: Dictionary
	var club_id_set := {}
	var own_club_id := "" if CareerJobs.is_unemployed(career) else career.club_id

	if is_world:
		for f in world_league_state.get("schedule", []):
			if f is Dictionary:
				fixtures.append(f)
		results = world_league_state.get("results", {}) \
			if world_league_state.get("results") is Dictionary else {}
		match_events = world_league_state.get("match_events", {}) \
			if world_league_state.get("match_events") is Dictionary else {}
		for cid in world_league_state.get("league_club_ids", []):
			club_id_set[str(cid)] = true
	else:
		var sched = career.data.get("schedule", [])
		if sched is Array:
			for f in sched:
				if f is Dictionary and str((f as Dictionary).get("competition", career.league_id)) == competition_id:
					fixtures.append(f)
		results = career.data.get("results", {}) \
			if career.data.get("results") is Dictionary else {}
		match_events = career.data.get("match_events", {}) \
			if career.data.get("match_events") is Dictionary else {}
		if competition_id == career.league_id:
			for cid in career.data.get("league_club_ids", []):
				club_id_set[str(cid)] = true

	for f in fixtures:
		var h := str(f.get("home", ""))
		var a := str(f.get("away", ""))
		if not h.is_empty():
			club_id_set[h] = true
		if not a.is_empty():
			club_id_set[a] = true

	var club_ids: Array = club_id_set.keys()
	club_ids.sort()

	var club_info := {}
	var stats := {}
	for cid in club_ids:
		var c := catalog.career_club(int(cid)) if str(cid).is_valid_int() else {}
		var cname := str(c.get("name", cid))
		var clogo := _club_logo(c)
		club_info[cid] = {"name": cname, "logo": clogo}
		stats[cid] = {
			"club_id": cid,
			"club_name": cname,
			"club_logo": clogo,
			"own": (not own_club_id.is_empty() and cid == own_club_id),
			"played": 0, "won": 0, "drawn": 0, "lost": 0, "points": 0,
			"goals_for": 0, "goals_against": 0, "goal_difference": 0,
			"clean_sheets": 0,
			"home_played": 0, "home_points": 0,
			"away_played": 0, "away_points": 0,
			"yellow": 0, "red": 0,
			"results_chrono": [],
			"matches_chrono": [],
			"scorer_goals": {},
			"biggest_win": {},
		}

	# Sort fixtures chronologically so form/streak/last-5 are exact.
	var played_fixtures: Array = []
	for f in fixtures:
		var fid := str(f.get("id", ""))
		if results.has(fid) and results[fid] is Dictionary:
			played_fixtures.append(f)
	played_fixtures.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		var da := str(a.get("date", ""))
		var db := str(b.get("date", ""))
		if da != db:
			return da < db
		var ra := int(a.get("round", 0))
		var rb := int(b.get("round", 0))
		if ra != rb:
			return ra < rb
		return str(a.get("id", "")) < str(b.get("id", "")))

	for f in played_fixtures:
		var fid := str(f.get("id", ""))
		var h_id := str(f.get("home", ""))
		var a_id := str(f.get("away", ""))
		if not stats.has(h_id) or not stats.has(a_id):
			continue
		var sc: Dictionary = results[fid]
		var hg := int(sc.get("home", 0))
		var ag := int(sc.get("away", 0))
		var date_str := str(f.get("date", ""))
		_apply_match_to_club(stats[h_id], a_id, club_info[a_id], true, hg, ag, date_str)
		_apply_match_to_club(stats[a_id], h_id, club_info[h_id], false, ag, hg, date_str)

		var mev = match_events.get(fid)
		if mev is Dictionary:
			for c in (mev as Dictionary).get("cards", []):
				if not (c is Dictionary):
					continue
				var target_id := h_id if str(c.get("t", "h")) == "h" else a_id
				if not stats.has(target_id):
					continue
				var kind := str(c.get("k", "y"))
				if kind == "y":
					stats[target_id]["yellow"] = int(stats[target_id]["yellow"]) + 1
				elif kind == "yr":
					stats[target_id]["yellow"] = int(stats[target_id]["yellow"]) + 1
					stats[target_id]["red"] = int(stats[target_id]["red"]) + 1
				elif kind == "r":
					stats[target_id]["red"] = int(stats[target_id]["red"]) + 1
			for g in (mev as Dictionary).get("goals", []):
				if not (g is Dictionary) or bool(g.get("og", false)):
					continue
				var target_id := h_id if str(g.get("t", "h")) == "h" else a_id
				var pid := str(g.get("p", ""))
				if not pid.is_empty() and stats.has(target_id):
					var sg: Dictionary = stats[target_id]["scorer_goals"]
					sg[pid] = int(sg.get(pid, 0)) + 1

	var ages_override: Dictionary = career.data.get("player_ages", {}) \
		if career.data.get("player_ages") is Dictionary else {}
	var values_override: Dictionary = career.data.get("player_values", {}) \
		if career.data.get("player_values") is Dictionary else {}

	var rosters := CareerSquad.rosters_batch(catalog, career, club_ids, false)
	var gen_players: Dictionary = career.data.get("generated_players", {}) \
		if career.data.get("generated_players") is Dictionary else {}
	var top_scorer_by_club := {}
	var scorer_db_ids: Array = []
	for cid in club_ids:
		var s: Dictionary = stats[cid]
		var top_pid := ""
		var top_goals := 0
		var sg: Dictionary = s["scorer_goals"]
		for pid in sg:
			var gcount := int(sg[pid])
			if gcount > top_goals or (gcount == top_goals and str(pid) < top_pid):
				top_goals = gcount
				top_pid = str(pid)
		if not top_pid.is_empty() and top_goals > 0:
			top_scorer_by_club[cid] = {"pid": top_pid, "goals": top_goals}
			if not gen_players.has(top_pid) and top_pid.is_valid_int():
				scorer_db_ids.append(top_pid)
	var scorer_briefs := catalog.career_player_briefs(scorer_db_ids)

	var rows: Array = []
	var summaries := {}

	for cid in club_ids:
		var s: Dictionary = stats[cid]
		var played := int(s["played"])
		var gf := int(s["goals_for"])
		var ga := int(s["goals_against"])
		var hp := int(s["home_played"])
		var ap := int(s["away_played"])
		var chrono: Array = s["results_chrono"]
		var form: Array = chrono.slice(maxi(0, chrono.size() - 5), chrono.size())

		var roster: Array = rosters.get(cid, []) if str(cid).is_valid_int() else []
		var avg_ovr := CareerSeason.squad_strength(roster)
		var age_sum := 0.0
		var age_n := 0
		var sq_val := 0
		for p in roster:
			var pid := str(p.get("id", ""))
			var age := float(ages_override.get(pid, p.get("age", 24)))
			age_sum += age
			age_n += 1
			var val := int(values_override.get(pid, p.get("market_value", CareerSquad.MIN_MARKET_VALUE)))
			sq_val += maxi(CareerSquad.MIN_MARKET_VALUE, val)
		var avg_age := age_sum / float(age_n) if age_n > 0 else 0.0

		var row := {
			"position": 0,
			"club_id": cid,
			"club_name": s["club_name"],
			"club_logo": s["club_logo"],
			"own": bool(s["own"]),
			"played": played,
			"won": int(s["won"]),
			"drawn": int(s["drawn"]),
			"lost": int(s["lost"]),
			"points": int(s["points"]),
			"form": form,
			"streak": compute_streak(chrono),
			"goals_for": gf,
			"goals_against": ga,
			"goal_difference": gf - ga,
			"gf_per_game": (float(gf) / float(played)) if played > 0 else null,
			"ga_per_game": (float(ga) / float(played)) if played > 0 else null,
			"clean_sheets": int(s["clean_sheets"]),
			"home_ppg": (float(s["home_points"]) / float(hp)) if hp > 0 else null,
			"away_ppg": (float(s["away_points"]) / float(ap)) if ap > 0 else null,
			"yellow": int(s["yellow"]),
			"red": int(s["red"]),
			"avg_ovr": avg_ovr,
			"avg_age": avg_age,
			"squad_value": sq_val,
		}
		rows.append(row)

		var matches: Array = s["matches_chrono"]
		var last_five: Array = matches.slice(maxi(0, matches.size() - 5), matches.size())
		last_five.reverse()

		var top_scorer := {}
		if top_scorer_by_club.has(cid):
			var ts: Dictionary = top_scorer_by_club[cid]
			var top_pid: String = ts["pid"]
			var top_goals: int = ts["goals"]
			var top_name := top_pid
			if gen_players.has(top_pid) and gen_players[top_pid] is Dictionary:
				top_name = str((gen_players[top_pid] as Dictionary).get("name", top_pid))
			elif scorer_briefs.has(top_pid):
				top_name = str((scorer_briefs[top_pid] as Dictionary).get("name", top_pid))
			top_scorer = {
				"player_id": top_pid,
				"name": top_name,
				"goals": top_goals,
			}

		summaries[cid] = {
			"club_id": cid,
			"club_name": s["club_name"],
			"club_logo": s["club_logo"],
			"position": 0,
			"last_five": last_five,
			"top_scorer": top_scorer,
			"biggest_win": s["biggest_win"],
		}

	rows.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		if int(a["points"]) != int(b["points"]):
			return int(a["points"]) > int(b["points"])
		if int(a["goal_difference"]) != int(b["goal_difference"]):
			return int(a["goal_difference"]) > int(b["goal_difference"])
		if int(a["goals_for"]) != int(b["goals_for"]):
			return int(a["goals_for"]) > int(b["goals_for"])
		return str(a["club_name"]) < str(b["club_name"]))

	for i in range(rows.size()):
		rows[i]["position"] = i + 1
		var cid: String = rows[i]["club_id"]
		if summaries.has(cid):
			summaries[cid]["position"] = i + 1

	return {
		"competition_id": competition_id,
		"rows": rows,
		"summaries": summaries,
	}


static func sort_rows(rows: Array, key: String, descending := true) -> Array:
	var out: Array = rows.duplicate()
	out.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		var va = a.get(key)
		var vb = b.get(key)
		if va == null and vb == null:
			return _tie_break(a, b)
		if va == null:
			return false
		if vb == null:
			return true
		if va is String or vb is String:
			var sa := str(va)
			var sb := str(vb)
			if sa != sb:
				return (sa > sb) if descending else (sa < sb)
			return _tie_break(a, b)
		var fa := float(va)
		var fb := float(vb)
		if not is_equal_approx(fa, fb):
			return (fa > fb) if descending else (fa < fb)
		return _tie_break(a, b))
	return out


static func _tie_break(a: Dictionary, b: Dictionary) -> bool:
	var pa := int(a.get("position", 0))
	var pb := int(b.get("position", 0))
	if pa != pb:
		return pa < pb
	return str(a.get("club_name", "")) < str(b.get("club_name", ""))


static func _apply_match_to_club(s: Dictionary, opp_id: String, opp_info: Dictionary,
		is_home: bool, gf: int, ga: int, date_str: String) -> void:
	s["played"] = int(s["played"]) + 1
	s["goals_for"] = int(s["goals_for"]) + gf
	s["goals_against"] = int(s["goals_against"]) + ga
	if ga == 0:
		s["clean_sheets"] = int(s["clean_sheets"]) + 1
	var pts := 0
	var res := "D"
	if gf > ga:
		s["won"] = int(s["won"]) + 1
		pts = 3
		res = "W"
		var diff := gf - ga
		var bw: Dictionary = s["biggest_win"]
		if bw.is_empty() or diff > int(bw.get("diff", -1)) \
				or (diff == int(bw.get("diff", -1)) and gf > int(bw.get("gf", -1))):
			s["biggest_win"] = {
				"date": date_str,
				"opponent_id": opp_id,
				"opponent_name": str(opp_info.get("name", opp_id)),
				"home": is_home,
				"gf": gf,
				"ga": ga,
				"diff": diff,
				"score_text": "%d–%d" % [gf, ga],
			}
	elif gf == ga:
		s["drawn"] = int(s["drawn"]) + 1
		pts = 1
		res = "D"
	else:
		s["lost"] = int(s["lost"]) + 1
		pts = 0
		res = "L"
	s["points"] = int(s["points"]) + pts
	if is_home:
		s["home_played"] = int(s["home_played"]) + 1
		s["home_points"] = int(s["home_points"]) + pts
	else:
		s["away_played"] = int(s["away_played"]) + 1
		s["away_points"] = int(s["away_points"]) + pts
	(s["results_chrono"] as Array).append(res)
	(s["matches_chrono"] as Array).append({
		"date": date_str,
		"opponent_id": opp_id,
		"opponent_name": str(opp_info.get("name", opp_id)),
		"opponent_logo": str(opp_info.get("logo", "")),
		"home": is_home,
		"gf": gf,
		"ga": ga,
		"score_text": "%d–%d" % [gf, ga],
		"result": res,
	})


static func _club_logo(club: Dictionary) -> String:
	var career_logo := str(club.get("career_logo", ""))
	return career_logo if not career_logo.is_empty() else str(club.get("logo", ""))
