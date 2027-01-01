class_name CareerMatchContext
extends RefCounted
# Builds the self-contained context for a 3D career match (local or online host):
# current matchday fixture, hydrated club metadata/tactics, working MatchLineup
# copies (never mutating career.lineup), blocked/fatigue maps, strict tournament
# tie-break rules and match options.

static var last_error := ""

const DEFAULT_RULES := {
	"allow_draw": true,
	"tiebreak_method": "none",
	"is_second_leg": false,
	"leg1_home": 0,
	"leg1_away": 0,
	"away_goals": false,
	"away_goals_extra_time": true,
}

const EURO_NAMES := {
	"CL": "UEFA Champions League",
	"UCL": "UEFA Champions League",
	"EL": "UEFA Europa League",
	"UEL": "UEFA Europa League",
	"UCOL": "UEFA Conference League",
	"UECL": "UEFA Conference League",
}

const ROLE_NAME_TO_INDEX := {
	"captain": MatchLineup.TEAM_ROLE_CAPTAIN,
	"penalties": MatchLineup.TEAM_ROLE_PENALTY,
	"free_kick_left": MatchLineup.TEAM_ROLE_FREE_KICK_NEAR,
	"free_kick_right": MatchLineup.TEAM_ROLE_FREE_KICK_NEAR,
	"free_kick_long": MatchLineup.TEAM_ROLE_FREE_KICK_FAR,
	"corner_left": MatchLineup.TEAM_ROLE_CORNER_LEFT,
	"corner_right": MatchLineup.TEAM_ROLE_CORNER_RIGHT,
}


static func build(catalog: TeamCatalog, career: Career, mode: String = "local") -> Dictionary:
	last_error = ""
	if catalog == null or career == null:
		last_error = "Career or catalog is missing."
		return {}
	var fixture := CareerSeason.next_fixture(career)
	if fixture.is_empty():
		last_error = "No upcoming fixture in career."
		return {}
	if career.date < str(fixture.get("date", "")):
		last_error = "Current career date is before matchday."
		return {}
	return build_for_fixture(catalog, career, fixture, mode)


static func build_for_fixture(catalog: TeamCatalog, career: Career, fixture: Dictionary,
		mode: String = "local") -> Dictionary:
	last_error = ""
	if catalog == null or career == null or fixture.is_empty():
		last_error = "Career, catalog or fixture is missing."
		return {}
	var home_club_id := str(fixture.get("home", ""))
	var away_club_id := str(fixture.get("away", ""))
	if home_club_id.is_empty() or away_club_id.is_empty():
		last_error = "Fixture has missing club ids."
		return {}

	var own_side := "home" if home_club_id == career.club_id else "away"
	var comp_id := str(fixture.get("competition", ""))
	if comp_id.is_empty():
		comp_id = career.league_id
	var comp_name := resolve_competition_name(catalog, career, comp_id)
	var rules := resolve_rules(career, fixture)
	var round_label := resolve_round_label(career, fixture, rules)

	var home_team := _build_team_meta(catalog, int(home_club_id), comp_name)
	var away_team := _build_team_meta(catalog, int(away_club_id), comp_name)
	if home_team.is_empty() or away_team.is_empty():
		last_error = "Could not load team metadata for fixture."
		return {}

	var home_side_data := _build_side_lineup(catalog, career, home_club_id,
		home_team, own_side == "home")
	if not last_error.is_empty():
		return {}
	var away_side_data := _build_side_lineup(catalog, career, away_club_id,
		away_team, own_side == "away")
	if not last_error.is_empty():
		return {}

	var settings := career.match_settings()
	return {
		"mode": mode,
		"fixture": fixture.duplicate(true),
		"competition_id": comp_id,
		"competition_name": comp_name,
		"round_label": round_label,
		"home_club_id": home_club_id,
		"away_club_id": away_club_id,
		"own_side": own_side,
		"home_team": home_team,
		"away_team": away_team,
		"home_lineup": home_side_data["lineup"],
		"away_lineup": away_side_data["lineup"],
		"blocked_home": home_side_data["blocked"],
		"blocked_away": away_side_data["blocked"],
		"fatigue_home": home_side_data["fatigue"],
		"fatigue_away": away_side_data["fatigue"],
		"rules": rules,
		"options": {
			"duration": float(settings.get("duration", MatchPackage.DEFAULT_DURATION)),
			"difficulty": float(settings.get("difficulty", 0.8)),
		},
	}


static func resolve_competition_name(catalog: TeamCatalog, career: Career,
		comp_id: String) -> String:
	if EURO_NAMES.has(comp_id):
		return str(EURO_NAMES[comp_id])
	if career != null:
		var entries = career.data.get("competitions", [])
		if entries is Array:
			for entry in entries:
				if entry is Dictionary and str((entry as Dictionary).get("id", "")) == comp_id:
					var lbl := str((entry as Dictionary).get("label",
						(entry as Dictionary).get("name", "")))
					if not lbl.is_empty():
						return lbl
	for fmt_key in CareerConfederation.FORMATS:
		if str(fmt_key).ends_with(":" + comp_id):
			return str((CareerConfederation.FORMATS[fmt_key] as Dictionary).get("label", comp_id))
	var recs := CareerCompetitions.records()
	if recs.has(comp_id):
		var rec: Dictionary = recs[comp_id]
		var rec_lbl := str(rec.get("label", ""))
		if not rec_lbl.is_empty():
			return rec_lbl
	if catalog != null:
		var lg := catalog.league_by_id(comp_id)
		if not lg.is_empty() and not str(lg.get("name", "")).is_empty():
			return str(lg.get("name", ""))
	return comp_id


static func resolve_round_label(career: Career, fixture: Dictionary,
		rules: Dictionary) -> String:
	var tie := str(fixture.get("tie", ""))
	var stage_round := int(fixture.get("stage_round", 0))
	var round_no := int(fixture.get("round", 0))
	var leg_suffix := ""
	if bool(rules.get("is_second_leg", false)):
		leg_suffix = " · " + UiText.t("career.match.leg_num", {"leg": 2})
	elif fixture.has("leg") and _has_second_leg_sibling(career, fixture):
		leg_suffix = " · " + UiText.t("career.match.leg_num", {"leg": 1})
	if not tie.is_empty():
		var name_part := tie.split(":")[0].to_lower()
		var pretty := _pretty_round_name(name_part)
		if not pretty.is_empty():
			return pretty + leg_suffix
	var stage := str(fixture.get("stage", ""))
	if stage.begins_with("euroq:"):
		return UiText.t("career.match.qualifying_round", {"round": maxi(1, stage_round)}) + leg_suffix
	if stage.begins_with("euro:") and stage_round >= 1 and stage_round <= CareerKnockout.ROUNDS.size():
		var rname := str((CareerKnockout.ROUNDS[stage_round - 1] as Dictionary).get("name", ""))
		return _pretty_round_name(rname) + leg_suffix
	if round_no > 0:
		return UiText.t("career.match.round_num", {"round": round_no}) + leg_suffix
	return UiText.t("career.match.matchday_label") + leg_suffix


static func resolve_rules(career: Career, fixture: Dictionary) -> Dictionary:
	var out := DEFAULT_RULES.duplicate(true)
	if career == null or fixture.is_empty():
		return out
	var comp_id := str(fixture.get("competition", ""))
	var stage := str(fixture.get("stage", ""))
	var stage_round := int(fixture.get("stage_round", 0))
	var conf := str(fixture.get("confederation", ""))

	var is_knockout := false
	var legs := 1
	var tiebreak := {
		"method": "extra_time_pens",
		"away_goals": false,
		"away_goals_extra_time": true,
	}

	# 1. UEFA qualifying (2 legs, no away goals).
	if stage.begins_with("euroq:"):
		is_knockout = true
		legs = 2
	# 2. UEFA knockout phase (playoff/r16/qf/semi = 2 legs, final = 1 leg).
	elif stage.begins_with("euro:"):
		is_knockout = true
		if stage_round >= 1 and stage_round <= CareerKnockout.ROUNDS.size():
			legs = maxi(1, int((CareerKnockout.ROUNDS[stage_round - 1] as Dictionary).get("legs", 1)))
		elif int(fixture.get("leg", 0)) >= 1 or _has_second_leg_sibling(career, fixture):
			legs = 2
	# 3. UEFA league phase.
	elif comp_id in ["CL", "EL", "UCOL"] and (stage == comp_id or stage.is_empty()):
		return out
	# 4. Non-UEFA confederation competitions.
	elif not conf.is_empty():
		var key := CareerConfederation.format_key(conf, comp_id)
		var fmt = CareerConfederation.FORMATS.get(key, {})
		if fmt is Dictionary and not (fmt as Dictionary).is_empty():
			var rounds: Array = (fmt as Dictionary).get("rounds", [])
			if stage_round >= 1 and stage_round <= rounds.size():
				var spec: Dictionary = rounds[stage_round - 1]
				var spec_legs := int(spec.get("legs", 1))
				if spec_legs <= 0:
					return out
				is_knockout = true
				legs = spec_legs
		elif fixture.has("tie") or fixture.has("leg"):
			is_knockout = true
			legs = 2 if (int(fixture.get("leg", 0)) >= 1 or _has_second_leg_sibling(career, fixture)) else 1
	else:
		# 5. Domestic cup / super cup in career.data["competitions"] or competitions.json.
		var cup_entry := _find_competition_entry(career, comp_id)
		if not cup_entry.is_empty() and str(cup_entry.get("kind", "")) in ["cup", "super_cup"]:
			is_knockout = true
			var rounds: Array = cup_entry.get("rounds", [])
			if stage_round >= 1 and stage_round <= rounds.size():
				legs = maxi(1, int((rounds[stage_round - 1] as Dictionary).get("legs", 1)))
			elif int(fixture.get("leg", 0)) >= 1 or _has_second_leg_sibling(career, fixture):
				legs = 2
			var tb = cup_entry.get("tiebreak", {})
			if not (tb is Dictionary) or (tb as Dictionary).is_empty():
				tb = CareerCompetitions.records().get(comp_id, {}).get("tiebreak", {})
			if tb is Dictionary:
				_merge_tb(tiebreak, tb)
		elif not comp_id.is_empty() and CareerCompetitions.records().has(comp_id):
			var rec: Dictionary = CareerCompetitions.records()[comp_id]
			if str(rec.get("kind", "")) in ["cup", "super_cup"]:
				is_knockout = true
				legs = 2 if (int(fixture.get("leg", 0)) >= 1 or _has_second_leg_sibling(career, fixture)) else 1
				var tb = rec.get("tiebreak", {})
				if tb is Dictionary:
					_merge_tb(tiebreak, tb)
		else:
			# 6. Multi-stage league format knockout stage.
			var format = LeagueRegulations.record(career.league_id).get("format")
			if format is Dictionary and not stage.is_empty():
				for st in CareerStages.stages(format):
					if str((st as Dictionary).get("id", "")) == stage:
						if str((st as Dictionary).get("kind", "")) == "knockout":
							is_knockout = true
							var rounds: Array = (st as Dictionary).get("rounds", [])
							if stage_round >= 1 and stage_round <= rounds.size():
								legs = maxi(1, int((rounds[stage_round - 1] as Dictionary).get("legs", 1)))
							elif int(fixture.get("leg", 0)) >= 1 or _has_second_leg_sibling(career, fixture):
								legs = 2
							tiebreak = CareerStages.tiebreak(st, format)
						break

	if not is_knockout:
		return out

	var leg_idx := int(fixture.get("leg", 0))
	if legs >= 2:
		if leg_idx <= 0:
			# 1st leg of a two-legged tie: draw allowed, no ET/pens.
			return out
		var leg1 := _find_leg1_scores(career, fixture)
		out["allow_draw"] = false
		out["tiebreak_method"] = _map_tiebreak_method(str(tiebreak.get("method", "extra_time_pens")))
		out["is_second_leg"] = true
		out["leg1_home"] = int(leg1["leg1_home"])
		out["leg1_away"] = int(leg1["leg1_away"])
		out["away_goals"] = bool(tiebreak.get("away_goals", false))
		out["away_goals_extra_time"] = bool(tiebreak.get("away_goals_extra_time", true))
		return out

	# Single-leg knockout / final / super cup.
	out["allow_draw"] = false
	out["tiebreak_method"] = _map_tiebreak_method(str(tiebreak.get("method", "extra_time_pens")))
	out["is_second_leg"] = false
	out["leg1_home"] = 0
	out["leg1_away"] = 0
	out["away_goals"] = false
	out["away_goals_extra_time"] = true
	return out


static func hydrate_players_for_match(catalog: TeamCatalog, career: Career,
		roster: Array, is_own: bool, fatigue_map: Dictionary,
		blocked_map: Dictionary, state_map: Dictionary) -> Dictionary:
	var db_ids: Array[int] = []
	for p in roster:
		if not (p is Dictionary):
			continue
		var pid := int(str((p as Dictionary).get("id", "0")))
		if pid > 0 and not CareerPlayers.is_generated(career, pid):
			db_ids.append(pid)
	var db_map := catalog.load_match_players_by_ids(db_ids) if (catalog != null and not db_ids.is_empty()) else {}
	var shirt_numbers: Dictionary = career.shirt_numbers if (career != null and is_own) else {}
	var out := {}

	for raw_p in roster:
		if not (raw_p is Dictionary):
			continue
		var p: Dictionary = raw_p
		var pid_str := str(p.get("id", ""))
		if not pid_str.is_valid_int():
			continue
		var pid := int(pid_str)
		var is_gen := CareerPlayers.is_generated(career, pid)
		var db_row: Dictionary = db_map.get(pid, {}) if not is_gen else {}
		var fallback_h := float(db_row.get("height_m", 1.8)) if not db_row.is_empty() else 1.8
		var converted := CareerPlayers.to_match_player(p, fallback_h)

		var first_name := str(db_row.get("firstname", "")) if not db_row.is_empty() else ""
		var last_name := str(db_row.get("lastname", "")) if not db_row.is_empty() else ""
		if first_name.is_empty():
			first_name = str(p.get("firstname", ""))
		if last_name.is_empty():
			last_name = str(p.get("lastname", ""))
		var full_name := str(p.get("name", "")).strip_edges()
		if first_name.is_empty() and last_name.is_empty() and not full_name.is_empty():
			var sp := full_name.find(" ")
			if sp > 0:
				first_name = full_name.substr(0, sp).strip_edges()
				last_name = full_name.substr(sp + 1).strip_edges()
			else:
				last_name = full_name
		elif full_name.is_empty():
			full_name = ("%s %s" % [first_name, last_name]).strip_edges()

		var strong_foot := 0
		if not is_gen and not db_row.is_empty():
			strong_foot = int(db_row.get("strong_foot", 0))
		elif p.has("strong_foot") and p.get("strong_foot") != null:
			strong_foot = int(p.get("strong_foot", 0))
		else:
			strong_foot = 1 if str(p.get("foot", "")).strip_edges().to_lower() == "left" else 0

		var skin_color := 1
		var hair_style := "short01"
		var hair_color := "darkblonde"
		if is_gen:
			var gen_raw := CareerPlayers.raw_generated(career, pid)
			var src := gen_raw if not gen_raw.is_empty() else p
			skin_color = int(src.get("skin_color", src.get("skincolor", 1)))
			hair_style = str(src.get("hair_style", src.get("hairstyle", "short01")))
			hair_color = str(src.get("hair_color", src.get("haircolor", "darkblonde")))
		elif not db_row.is_empty():
			skin_color = int(db_row.get("skin_color", 1))
			hair_style = str(db_row.get("hair_style", "short01"))
			hair_color = str(db_row.get("hair_color", "darkblonde"))
		if hair_style.is_empty():
			hair_style = "short01"
		if hair_color.is_empty():
			hair_color = "darkblonde"

		var base_stat := clampf(float(p.get("overall", 0.0)) / 100.0, 0.01, 1.0)
		if float(p.get("overall", 0.0)) <= 0.0 and not db_row.is_empty():
			base_stat = clampf(float(db_row.get("base_stat", 0.6)), 0.01, 1.0)

		var stats: Dictionary = converted.get("stats", {}) if converted.get("stats") is Dictionary else {}
		if stats.is_empty() and not db_row.is_empty():
			var db_base := float(db_row.get("base_stat", base_stat))
			if db_base <= 0.0:
				db_base = base_stat
			var db_age := float(db_row.get("age", p.get("age", 25)))
			stats = PlayerStats.calculate_profile(str(db_row.get("profile_xml", "")), db_base, db_age)
		if stats.is_empty():
			for stat_name in PlayerStats.STAT_NAMES:
				stats[stat_name] = clampf(base_stat, 0.01, 1.0)

		var shirt_no := int(p.get("shirt_number", -1))
		if is_own and shirt_numbers.has(pid_str):
			shirt_no = int(shirt_numbers[pid_str])

		var is_blocked := blocked_map.has(pid)
		var reason := str(blocked_map.get(pid, ""))
		var pstate: Dictionary = state_map.get(pid_str, {}) if state_map.get(pid_str) is Dictionary else {}
		var injury_val = null
		var suspension_val = null
		if is_blocked:
			if reason == "injury":
				injury_val = pstate.get("injury") if pstate.get("injury") is Dictionary else {"type": "Injury"}
			elif reason == "suspension":
				suspension_val = pstate.get("suspension") if pstate.get("suspension") is Dictionary else {"matches": 1}

		var fatigue_val := clampi(int(fatigue_map.get(pid, 100)), 0, 100)
		var role := str(p.get("role", "CM"))
		if role.is_empty():
			role = "CM"

		out[pid] = {
			"id": pid,
			"database_id": pid,
			"tm_id": 0 if is_gen else pid,
			"firstname": first_name,
			"lastname": last_name,
			"first_name": first_name,
			"last_name": last_name,
			"name": full_name,
			"role": role,
			"age": int(p.get("age", db_row.get("age", 25))),
			"overall": float(p.get("overall", base_stat * 100.0)),
			"base_stat": base_stat,
			"stats": stats,
			"average": PlayerStats.average(stats),
			"skin_color": skin_color,
			"hair_style": hair_style,
			"hair_color": hair_color,
			"height": float(converted.get("height", clampf(fallback_h, 1.4, 2.3))),
			"strong_foot": strong_foot,
			"shirt_number": shirt_no,
			"fatigue": fatigue_val,
			"blocked": is_blocked,
			"unavailable_reason": reason,
			"available": not is_blocked,
			"injury": injury_val,
			"suspension": suspension_val,
		}
	return out


static func _build_team_meta(catalog: TeamCatalog, team_id: int,
		competition_name: String) -> Dictionary:
	if team_id <= 0:
		return {}
	var club := catalog.career_club(team_id)
	var team := catalog.team_by_id(team_id)
	var tactics := catalog.load_team_tactics(team_id)
	if club.is_empty() and team.is_empty():
		return {}
	var name := str(club.get("name", team.get("name", "")))
	var short_name := str(tactics.get("short_name", team.get("shortname", "")))
	if short_name.is_empty():
		short_name = CareerMatch.club_abbr(name)
	var league_id := str(club.get("league_id", team.get("league_id", "")))
	var league_name := str(club.get("league_name", ""))
	if league_name.is_empty() and not league_id.is_empty():
		league_name = str(catalog.league_by_id(league_id).get("name", ""))
	if league_name.is_empty():
		league_name = competition_name
	var country_id := int(team.get("country_id", club.get("country_id", 0)))
	var tm_id := str(team.get("tm_id", club.get("tm_id", str(team_id))))
	if tm_id.is_empty():
		tm_id = str(team_id)
	return {
		"id": team_id,
		"database_id": team_id,
		"tm_id": tm_id,
		"name": name,
		"short_name": short_name,
		"shortname": short_name,
		"league_id": league_id,
		"league": league_name,
		"country_id": country_id,
		"career_logo": str(club.get("career_logo", team.get("career_logo", ""))),
		"logo_url": str(team.get("logo_url", club.get("logo", ""))),
		"kit_url": str(team.get("kit_url", "")),
		"color1": str(team.get("color1", club.get("color1", ""))),
		"color2": str(team.get("color2", club.get("color2", ""))),
		"formation_xml": str(tactics.get("formation_xml", "")),
		"formation_factory_xml": str(tactics.get("formation_factory_xml", "")),
		"tactics_xml": str(tactics.get("tactics_xml", "")),
		"tactics_factory_xml": str(tactics.get("tactics_factory_xml", "")),
	}


static func _build_side_lineup(catalog: TeamCatalog, career: Career, club_id: String,
		team_meta: Dictionary, is_own: bool) -> Dictionary:
	var roster := CareerSquad.roster(catalog, career, club_id, true)
	if roster.size() < Formation.SLOT_COUNT:
		last_error = "Club %s has fewer than %d players (%d)." % [
			club_id, Formation.SLOT_COUNT, roster.size(),
		]
		return {}

	var state_map: Dictionary = career.data.get("player_state", {}) if (is_own and career.data.get("player_state") is Dictionary) else {}
	var blocked_map := {}
	var blocked_str_ids: Array = []
	var fatigue_map := {}
	for p in roster:
		if not (p is Dictionary):
			continue
		var pid_str := str((p as Dictionary).get("id", ""))
		if not pid_str.is_valid_int():
			continue
		var pid := int(pid_str)
		if is_own:
			var st = state_map.get(pid_str)
			if st is Dictionary:
				fatigue_map[pid] = clampi(int((st as Dictionary).get("fatigue", 100)), 0, 100)
				if (st as Dictionary).get("injury") != null:
					blocked_map[pid] = "injury"
					blocked_str_ids.append(pid_str)
				else:
					var susp = (st as Dictionary).get("suspension")
					if susp is Dictionary and int((susp as Dictionary).get("matches", 0)) > 0:
						blocked_map[pid] = "suspension"
						blocked_str_ids.append(pid_str)
			else:
				fatigue_map[pid] = 100
		else:
			fatigue_map[pid] = 100

	var formation_name := career.formation if is_own else CareerFormations.DEFAULT
	var normalized_form := CareerFormations.normalize(formation_name)
	var working_roster := CareerSquad.enrich_players(career, roster) if is_own else roster.duplicate(true)
	var order: Array = career.lineup.duplicate() if is_own else []
	var bench_order: Array = career.bench_order.duplicate() if is_own else []

	var picked := CareerSquad.lineup_for(working_roster, order, bench_order,
		blocked_str_ids, normalized_form, CareerSquad.MATCHDAY_BENCH)
	var slots: Array = (picked.get("slots", []) as Array).duplicate(true)
	var bench_list: Array = (picked.get("bench", []) as Array).duplicate(true)
	var reserve_list: Array = (picked.get("reserve", []) as Array).duplicate(true)

	# Pad starters from blocked players (descending overall) when < 11 are available,
	# so MatchLineup.validate() and C++ activePlayerCount == 11 always hold.
	if slots.size() < Formation.SLOT_COUNT:
		var template := CareerFormations.slots(normalized_form)
		var candidates: Array = reserve_list.duplicate()
		candidates.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
			var ovr_a := float(a.get("overall", 0.0))
			var ovr_b := float(b.get("overall", 0.0))
			if not is_equal_approx(ovr_a, ovr_b):
				return ovr_a > ovr_b
			return str(a.get("id", "")) < str(b.get("id", "")))
		var forced_ids := {}
		while slots.size() < Formation.SLOT_COUNT and not candidates.is_empty():
			var forced: Dictionary = candidates.pop_front()
			var forced_pid_str := str(forced.get("id", ""))
			var forced_pid := int(forced_pid_str)
			forced_ids[forced_pid_str] = true
			blocked_map.erase(forced_pid)
			var tmpl: Dictionary = template[slots.size()]
			slots.append({
				"position": str(tmpl.get("position", "CM")),
				"role": str(tmpl.get("role", "CM")),
				"x": int(tmpl.get("x", 50)),
				"y": int(tmpl.get("y", 50)),
				"player": forced,
			})
		if not forced_ids.is_empty():
			var filtered_reserve: Array = []
			for rp in reserve_list:
				if not forced_ids.has(str((rp as Dictionary).get("id", ""))):
					filtered_reserve.append(rp)
			reserve_list = filtered_reserve

	var hydrated := hydrate_players_for_match(catalog, career, roster, is_own,
		fatigue_map, blocked_map, state_map)

	var ml := MatchLineup.new()
	ml.team_id = int(team_meta.get("id", int(club_id)))
	ml.team_name = str(team_meta.get("name", ""))
	ml.formation = _formation_from_career(normalized_form)

	var seen_ids := {}
	for slot in slots:
		var p: Dictionary = (slot as Dictionary).get("player", {})
		var pid := int(str(p.get("id", "0")))
		if pid > 0 and hydrated.has(pid) and not seen_ids.has(pid):
			ml.lineup.append(pid)
			ml.players.append((hydrated[pid] as Dictionary).duplicate(true))
			seen_ids[pid] = true
	for bp in bench_list:
		var pid := int(str((bp as Dictionary).get("id", "0")))
		if pid > 0 and hydrated.has(pid) and not seen_ids.has(pid):
			var hp: Dictionary = hydrated[pid]
			if bool(hp.get("available", true)) and ml.bench.size() < MatchLineup.BENCH_SIZE:
				ml.bench.append(pid)
			else:
				ml.reserve.append(pid)
			ml.players.append(hp.duplicate(true))
			seen_ids[pid] = true
	for rp in reserve_list:
		var pid := int(str((rp as Dictionary).get("id", "0")))
		if pid > 0 and hydrated.has(pid) and not seen_ids.has(pid):
			ml.reserve.append(pid)
			ml.players.append((hydrated[pid] as Dictionary).duplicate(true))
			seen_ids[pid] = true
	for pid in hydrated:
		if not seen_ids.has(pid):
			ml.reserve.append(int(pid))
			ml.players.append((hydrated[pid] as Dictionary).duplicate(true))
			seen_ids[pid] = true

	ml._reindex()

	# Map career role assignments (captain, penalties, corners, free kicks) for own club.
	if is_own:
		var starter_dicts: Array = []
		for slot in slots:
			starter_dicts.append((slot as Dictionary).get("player", {}))
		var assigned := CareerRoles.role_assignments(career, starter_dicts)
		for role_key in ROLE_NAME_TO_INDEX:
			var assigned_pid_str := str(assigned.get(role_key, ""))
			if assigned_pid_str.is_valid_int():
				var slot_idx := ml.slot_for_player(int(assigned_pid_str))
				if slot_idx >= 0:
					var role_idx := int(ROLE_NAME_TO_INDEX[role_key])
					if not ml.roles.has(role_idx):
						ml.set_role(role_idx, slot_idx)

	var valid := ml.validate()
	if not bool(valid.get("ok", false)):
		last_error = "Invalid lineup for club %s: %s" % [club_id, str(valid.get("error", ""))]
		return {}

	return {
		"lineup": ml,
		"blocked": blocked_map,
		"fatigue": fatigue_map,
	}


static func _formation_from_career(formation_name: String) -> Array[Dictionary]:
	var template := CareerFormations.slots(formation_name)
	var entries: Array[Dictionary] = []
	for index in range(template.size()):
		var slot: Dictionary = template[index]
		var role := Formation.role_from_string(str(slot.get("role", "CM")))
		var db_pos: Vector2
		if role == "GK":
			db_pos = Vector2(-1.0, 0.0)
		else:
			var x_pct := float(slot.get("x", 50))
			var y_pct := float(slot.get("y", 50))
			var db_x := clampf((50.0 - y_pct) / 40.0, -1.0, 1.0)
			var db_y := clampf((50.0 - x_pct) / 50.0, -1.0, 1.0)
			db_pos = Vector2(db_x, db_y)
		entries.append({
			"slot": index,
			"role": role,
			"database_position": db_pos,
		})
	return Formation.normalize(entries)


static func _find_competition_entry(career: Career, comp_id: String) -> Dictionary:
	if career == null or comp_id.is_empty():
		return {}
	var entries = career.data.get("competitions", [])
	if not (entries is Array):
		return {}
	for entry in entries:
		if entry is Dictionary and str((entry as Dictionary).get("id", "")) == comp_id:
			return entry as Dictionary
	return {}


static func _merge_tb(dst: Dictionary, src: Dictionary) -> void:
	for key in ["method", "away_goals", "away_goals_extra_time"]:
		if src.has(key):
			dst[key] = src[key]


static func _map_tiebreak_method(raw: String) -> String:
	var lowered := raw.strip_edges().to_lower()
	if lowered == "pens":
		return "pens"
	if lowered == "golden_goal":
		return "extra_time_pens"
	return "extra_time_pens"


static func _has_second_leg_sibling(career: Career, fixture: Dictionary) -> bool:
	if career == null:
		return false
	var fid := str(fixture.get("id", ""))
	var stage := str(fixture.get("stage", ""))
	var stage_round := int(fixture.get("stage_round", 0))
	var tie := str(fixture.get("tie", ""))
	var home := str(fixture.get("home", ""))
	var away := str(fixture.get("away", ""))
	for other in career.schedule:
		if not (other is Dictionary):
			continue
		var f: Dictionary = other
		if str(f.get("id", "")) == fid:
			continue
		if str(f.get("stage", "")) != stage or int(f.get("stage_round", 0)) != stage_round:
			continue
		if not tie.is_empty() and str(f.get("tie", "")) == tie:
			return true
		if str(f.get("home", "")) == away and str(f.get("away", "")) == home:
			return true
	return false


static func _find_leg1_scores(career: Career, fixture: Dictionary) -> Dictionary:
	var fid := str(fixture.get("id", ""))
	var stage := str(fixture.get("stage", ""))
	var stage_round := int(fixture.get("stage_round", 0))
	var tie := str(fixture.get("tie", ""))
	var current_home := str(fixture.get("home", ""))
	var current_away := str(fixture.get("away", ""))
	for other in career.schedule:
		if not (other is Dictionary):
			continue
		var f: Dictionary = other
		var other_id := str(f.get("id", ""))
		if other_id == fid:
			continue
		if str(f.get("stage", "")) != stage or int(f.get("stage_round", 0)) != stage_round:
			continue
		var same_tie := (not tie.is_empty() and str(f.get("tie", "")) == tie and int(f.get("leg", -1)) == 0)
		var swapped := (str(f.get("home", "")) == current_away and str(f.get("away", "")) == current_home)
		if not same_tie and not swapped:
			continue
		var res = career.results.get(other_id)
		if res is Dictionary:
			var r: Dictionary = res
			# In leg 1 current_home played away (or if same orientation, handle safely).
			if str(f.get("home", "")) == current_home:
				return {
					"leg1_home": int(r.get("home", 0)),
					"leg1_away": int(r.get("away", 0)),
				}
			return {
				"leg1_home": int(r.get("away", 0)),
				"leg1_away": int(r.get("home", 0)),
			}
	return {"leg1_home": 0, "leg1_away": 0}


static func _pretty_round_name(raw: String) -> String:
	match raw:
		"final":
			return UiText.t("career.match.round.final")
		"semi", "semi_final", "sf":
			return UiText.t("career.match.round.semi_final")
		"qf", "quarter_final":
			return UiText.t("career.match.round.quarter_final")
		"r16", "round_of_16":
			return UiText.t("career.match.round.round_of_16")
		"playoff", "knockout_playoffs":
			return UiText.t("career.match.round.playoff")
		_:
			if raw.begins_with("r") and raw.substr(1).is_valid_int():
				return UiText.t("career.match.round.round_of_n", {"count": raw.substr(1)})
			return raw.replace("_", " ").to_upper()
