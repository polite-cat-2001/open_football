extends SceneTree
# Headless check for Ticket 01: CareerMatchContext, TeamCatalog hydration,
# CareerPlayers.to_match_player, MatchPackage.build_from_career,
# MatchLineup.apply_plan blocked-player guard, and CareerPayloadCodec round-trip.
#
# Run:  godot --headless --path . -s res://tests/check_career_match_context.gd

var failures: Array[String] = []


func _init() -> void:
	var catalog := TeamCatalog.new()
	if not catalog.load_data_root():
		_fail("catalog did not load: " + catalog.error)
		_finish()
		return

	_test_catalog_hydration(catalog)
	_test_to_match_player()
	_test_career_session_fields()
	_test_context_package_and_codec(catalog)
	_test_forced_pad_under_11(catalog)
	_test_resolve_rules(catalog)
	_test_match_lineup_apply_plan_blocked()

	catalog.close()
	_finish()


func _test_catalog_hydration(catalog: TeamCatalog) -> void:
	var team_id := ShellState.DEFAULT_HOME_TEAM_ID
	var tactics := catalog.load_team_tactics(team_id)
	_check(not tactics.is_empty(), "load_team_tactics returns data for club %d" % team_id)
	for key in ["formation_xml", "formation_factory_xml", "tactics_xml", "tactics_factory_xml", "short_name"]:
		_check(tactics.has(key), "load_team_tactics has key '%s'" % key)
	_check(not str(tactics.get("short_name", "")).is_empty(), "load_team_tactics short_name is non-empty")

	var squad := catalog.career_squad(team_id, false)
	_check(squad.size() >= 11, "career_squad returns >= 11 players")
	var sample_ids: Array[int] = []
	for i in mini(5, squad.size()):
		sample_ids.append(int(str((squad[i] as Dictionary).get("id", "0"))))
	var hydrated := catalog.load_match_players_by_ids(sample_ids)
	_check(hydrated.size() == sample_ids.size(),
		"load_match_players_by_ids returns all %d requested rows" % sample_ids.size())
	var first_row: Dictionary = hydrated.get(sample_ids[0], {})
	for key in ["skin_color", "hair_style", "hair_color", "height_m", "strong_foot",
			"base_stat", "age", "profile_xml", "firstname", "lastname"]:
		_check(first_row.has(key), "load_match_players_by_ids row has key '%s'" % key)
	_check(float(first_row.get("height_m", 0.0)) > 1.0 and float(first_row.get("height_m", 0.0)) < 2.5,
		"load_match_players_by_ids height_m is in meters")


func _test_to_match_player() -> void:
	var empty_stats_player := {
		"id": "10",
		"height": 0,
		"stats": {},
	}
	var converted := CareerPlayers.to_match_player(empty_stats_player, 1.84)
	_check(is_equal_approx(float(converted.get("height", 0.0)), 1.84),
		"to_match_player uses fallback_height_m when height <= 0")
	_check((converted.get("stats", {"x": 1}) as Dictionary).is_empty(),
		"to_match_player does not fill empty stats with flat 0.50")

	var cm_player := {
		"id": "11",
		"height": 192,
		"stats": {"technical_shot": 82, "physical_velocity": 75},
	}
	var conv_cm := CareerPlayers.to_match_player(cm_player)
	_check(is_equal_approx(float(conv_cm.get("height", 0.0)), 1.92),
		"to_match_player converts cm (>3.0) to meters")
	var st: Dictionary = conv_cm.get("stats", {})
	_check(st.size() == PlayerStats.STAT_NAMES.size(),
		"to_match_player scales non-empty raw_stats to 22 keys")
	_check(is_equal_approx(float(st.get("technical_shot", 0.0)), 0.82),
		"to_match_player scales 1..99 stat to 0.01..1.0")

	var extreme_low := CareerPlayers.to_match_player({"height": 90})
	var extreme_high := CareerPlayers.to_match_player({"height": 290})
	_check(is_equal_approx(float(extreme_low.get("height", 0.0)), 1.4),
		"to_match_player clamps low height to 1.4")
	_check(is_equal_approx(float(extreme_high.get("height", 0.0)), 2.3),
		"to_match_player clamps high height to 2.3")


func _test_career_session_fields() -> void:
	CareerSession.pending_match = {"mode": "local"}
	CareerSession.post_match_result = {"fixture": {"id": "f1"}}
	CareerSession.options_dirty = true
	CareerSession.clear_pending_match()
	_check(CareerSession.pending_match.is_empty(), "CareerSession.clear_pending_match clears pending_match")
	_check(not CareerSession.post_match_result.is_empty(), "clear_pending_match preserves post_match_result")
	CareerSession.clear()
	_check(CareerSession.post_match_result.is_empty() and not CareerSession.options_dirty,
		"CareerSession.clear resets post_match_result and options_dirty")


func _test_context_package_and_codec(catalog: TeamCatalog) -> void:
	var club_id := ShellState.DEFAULT_HOME_TEAM_ID
	var other_club_id := ShellState.DEFAULT_AWAY_TEAM_ID
	var career := CareerFactory.create(catalog, club_id, "Test Manager", 1, 4242, "none", "static")
	_check(career != null, "CareerFactory.create succeeds: " + CareerFactory.last_error)
	if career == null:
		return

	# Pick a player from another club to inject via club_deltas (transfer-in).
	var other_squad := catalog.career_squad(other_club_id, false)
	var transfer_pid := str((other_squad[0] as Dictionary).get("id", ""))
	career.club_deltas[str(club_id)] = {"in": [transfer_pid], "out": []}
	career.club_deltas[str(other_club_id)] = {"in": [], "out": [transfer_pid]}

	# Add a generated youth academy player (>= 900_000_001).
	var gen_id := CareerPlayers.allocate_id(career)
	var gen_stats := {}
	for k in PlayerStats.STAT_NAMES:
		gen_stats[k] = 74
	CareerPlayers.store_generated(career, {
		"id": gen_id,
		"name": "Luka Academy",
		"firstname": "Luka",
		"lastname": "Academy",
		"birth_date": "2008-05-10",
		"role": "CM",
		"career_role": "CM",
		"height": 181,
		"height_cm": 181,
		"foot": "left",
		"strong_foot": 1,
		"skin_color": 2,
		"hair_style": "short02",
		"hair_color": "brown",
		"overall": 73.0,
		"pot": 88.0,
		"shirt_number": 47,
		"generated": true,
		"stats": gen_stats,
	})
	(career.club_deltas[str(club_id)]["in"] as Array).append(gen_id)
	career.player_ids.append(transfer_pid)
	career.player_ids.append(gen_id)
	career.shirt_numbers[gen_id] = 47

	# Set custom fatigue, one injured player, and one suspended player (distinct from transfer/gen).
	var own_roster := CareerSquad.roster(catalog, career, str(club_id), false)
	var distinct_db_pids: Array[String] = []
	for rp in own_roster:
		var rpid := str((rp as Dictionary).get("id", ""))
		if rpid != transfer_pid and rpid != gen_id:
			distinct_db_pids.append(rpid)
	var pid_fatigued := distinct_db_pids[0]
	var pid_injured := distinct_db_pids[distinct_db_pids.size() - 1]
	var pid_suspended := distinct_db_pids[distinct_db_pids.size() - 2]
	CareerCondition.ensure_player_states(career, career.player_ids)
	career.player_state[pid_fatigued]["fatigue"] = 62
	career.player_state[pid_injured]["injury"] = {"type": "Ankle", "until": "2026-12-01"}
	career.player_state[pid_suspended]["suspension"] = {"matches": 2, "reason": "red"}

	# Advance date to next fixture date so build() succeeds.
	var fixture := CareerSeason.next_fixture(career)
	career.data["date"] = str(fixture.get("date", career.date))
	var original_lineup := career.lineup.duplicate(true)

	var ctx := CareerMatchContext.build(catalog, career, "local")
	_check(not ctx.is_empty(), "CareerMatchContext.build succeeds: " + CareerMatchContext.last_error)
	if ctx.is_empty():
		return

	var own_side := str(ctx["own_side"])
	var own_lineup: MatchLineup = ctx["%s_lineup" % own_side]
	var own_blocked: Dictionary = ctx["blocked_%s" % own_side]
	var own_fatigue: Dictionary = ctx["fatigue_%s" % own_side]
	_check(own_lineup.is_valid(), "own MatchLineup validates cleanly")
	_check(int(own_fatigue.get(int(pid_fatigued), -1)) == 62,
		"fatigue map carries custom fatigue 62")
	_check(str(own_blocked.get(int(pid_injured), "")) == "injury",
		"blocked map records injury")
	_check(str(own_blocked.get(int(pid_suspended), "")) == "suspension",
		"blocked map records suspension")
	_check(not own_lineup.lineup.has(int(pid_injured)) and not own_lineup.bench.has(int(pid_injured)),
		"injured player is kept in reserve, not starters/bench")
	_check(not own_lineup.lineup.has(int(pid_suspended)) and not own_lineup.bench.has(int(pid_suspended)),
		"suspended player is kept in reserve, not starters/bench")
	_check(not own_lineup.player_by_id(int(transfer_pid)).is_empty(),
		"transferred-in player from club_deltas is in MatchLineup")
	_check(not own_lineup.player_by_id(int(gen_id)).is_empty(),
		"generated academy player (>= 900_000_001) is in MatchLineup")
	_check(career.lineup == original_lineup,
		"CareerMatchContext.build does not mutate career.lineup")

	var builder := MatchPackage.new()
	var pkg := builder.build_from_career(catalog, career, ctx)
	_check(not pkg.is_empty(), "MatchPackage.build_from_career succeeds: " + builder.error)
	if pkg.is_empty():
		return
	_check(bool(pkg.get("career", false)) == true, "package has top-level career=true")
	_check(pkg.get("rules") is Dictionary and pkg.get("fixture_meta") is Dictionary,
		"package carries top-level rules and fixture_meta")

	var own_pkg_team: Dictionary = pkg[own_side]
	_check(not str(own_pkg_team.get("tm_id", "")).is_empty(), "team package carries tm_id")
	_check(not str(own_pkg_team.get("tactics_xml", "")).is_empty(), "team package carries tactics_xml")

	var found_gen := {}
	var found_transfer := {}
	var found_fatigued := {}
	var found_injured := {}
	var found_suspended := {}
	var all_heights_valid := true
	var all_stats_valid := true
	for p in own_pkg_team.get("players", []):
		var pid := int(p["database_id"])
		var h := float(p["height"])
		if h < 1.4 or h > 2.3:
			all_heights_valid = false
		var st: Dictionary = p.get("stats", {})
		if st.size() != PlayerStats.STAT_NAMES.size():
			all_stats_valid = false
		else:
			for k in PlayerStats.STAT_NAMES:
				var v := float(st.get(k, -1.0))
				if v < 0.01 or v > 1.0:
					all_stats_valid = false
		if pid == int(gen_id):
			found_gen = p
		elif pid == int(transfer_pid):
			found_transfer = p
		elif pid == int(pid_fatigued):
			found_fatigued = p
		elif pid == int(pid_injured):
			found_injured = p
		elif pid == int(pid_suspended):
			found_suspended = p

	_check(all_heights_valid, "all package player heights are in [1.4, 2.3] meters")
	_check(all_stats_valid, "all package players have 22 stats in [0.01, 1.0]")
	_check(not found_gen.is_empty(), "package contains generated academy player")
	_check(int(found_gen.get("tm_id", -1)) == 0, "generated academy player has tm_id == 0")
	_check(int(found_gen.get("strong_foot", -1)) == 1, "generated academy player preserves strong_foot == 1")
	_check(int(found_gen.get("shirt_number", -1)) == 47, "generated academy player preserves shirt_number == 47")
	_check(is_equal_approx(float(found_gen.get("height", 0.0)), 1.81), "generated academy player height is 1.81m")
	_check(not found_transfer.is_empty(), "package contains transferred-in DB player")
	_check(int(found_transfer.get("tm_id", -1)) == int(transfer_pid), "DB player has tm_id == database_id")
	_check(int(found_fatigued.get("fatigue", -1)) == 62, "package carries player fatigue=62")
	_check(bool(found_injured.get("blocked", false)) == true
		and str(found_injured.get("unavailable_reason", "")) == "injury",
		"package marks injured player as blocked/injury")
	_check(bool(found_suspended.get("blocked", false)) == true
		and str(found_suspended.get("unavailable_reason", "")) == "suspension",
		"package marks suspended player as blocked/suspension")

	# CareerPayloadCodec round-trip (no SQLite on decode).
	var json_str := CareerPayloadCodec.encode(pkg)
	_check(not json_str.is_empty(), "CareerPayloadCodec.encode produces non-empty JSON")
	_check(json_str.to_utf8_buffer().size() <= 524288, "encoded career payload fits <= 512 KB limit")
	_check(json_str.find("\"finances\"") < 0 and json_str.find("\"inbox\"") < 0
		and json_str.find("\"schedule\"") < 0,
		"encoded payload contains no career save secrets")

	var dec_teams := CareerPayloadCodec.decode_teams(json_str)
	_check(int(dec_teams.get("home", {}).get("id", 0)) == int(pkg["home"]["database_id"]),
		"decode_teams preserves home id")
	_check(str(dec_teams.get("home", {}).get("tm_id", "")) == str(pkg["home"]["tm_id"]),
		"decode_teams preserves tm_id")
	_check(str(dec_teams.get("home", {}).get("short_name", "")) == str(dec_teams.get("home", {}).get("shortname", "")),
		"decode_teams populates both short_name and shortname")
	_check(dec_teams.get("home", {}).get("color1") is Vector3,
		"decode_teams restores Vector3 color1")
	_check(str(dec_teams.get("own_side", "")) == own_side,
		"decode_teams restores own_side")

	var dec_pkg := CareerPayloadCodec.decode_package(json_str)
	_check(bool(dec_pkg.get("career", false)) == true, "decode_package restores career=true")
	_check(dec_pkg.get("rules") is Dictionary and dec_pkg.get("fixture_meta") is Dictionary,
		"decode_package restores rules and fixture_meta")
	_check(dec_pkg["home"]["color1"] is Vector3 and dec_pkg["home"]["color2"] is Vector3,
		"decode_package restores Vector3 team colors")
	_check(dec_pkg["home"]["formation"][0]["position"] is Vector2
		and dec_pkg["home"]["formation"][0]["database_position"] is Vector2,
		"decode_package restores Vector2 formation positions")
	var dec_own_players: Array = dec_pkg[own_side]["players"]
	var dec_gen := {}
	for p in dec_own_players:
		if int(p["database_id"]) == int(gen_id):
			dec_gen = p
			break
	_check(not dec_gen.is_empty() and typeof(dec_gen["database_id"]) == TYPE_INT
		and typeof(dec_gen["tm_id"]) == TYPE_INT and int(dec_gen["tm_id"]) == 0,
		"decode_package restores strict int types and academy tm_id=0")

	var dec_lineups := CareerPayloadCodec.decode_lineups(json_str)
	var dec_own_ml: MatchLineup = dec_lineups[own_side]
	_check(dec_own_ml != null and dec_own_ml.is_valid(),
		"decode_lineups produces valid MatchLineup without SQLite")
	var dec_inj := dec_own_ml.player_by_id(int(pid_injured))
	var dec_susp := dec_own_ml.player_by_id(int(pid_suspended))
	_check(bool(dec_inj.get("available", true)) == false and dec_inj.get("injury") is Dictionary,
		"decode_lineups sets available=false and injury dict for injured player")
	_check(bool(dec_susp.get("available", true)) == false and dec_susp.get("suspension") is Dictionary,
		"decode_lineups sets available=false and suspension dict for suspended player")
	_check(not dec_own_ml.bench.has(int(pid_injured)) and not dec_own_ml.bench.has(int(pid_suspended)),
		"decode_lineups keeps blocked players out of bench")
	var rating := TeamRatings.from_players(dec_own_ml.players)
	_check(not rating.is_empty() and float(rating.get("stars", 0.0)) >= 0.5,
		"TeamRatings.from_players works directly on decoded lineup players")


func _test_forced_pad_under_11(catalog: TeamCatalog) -> void:
	var club_id := ShellState.DEFAULT_HOME_TEAM_ID
	var career := CareerFactory.create(catalog, club_id, "Pad Manager", 1, 777, "none", "static")
	if career == null:
		_fail("pad test career creation failed")
		return
	var roster := CareerSquad.roster(catalog, career, str(club_id), false)
	CareerCondition.ensure_player_states(career, career.player_ids)
	# Block all but 9 players so forced padding from blocked reserve must activate.
	for i in range(9, roster.size()):
		var pid := str((roster[i] as Dictionary).get("id", ""))
		if career.player_state.has(pid):
			career.player_state[pid]["injury"] = {"type": "Muscle", "until": "2026-12-31"}
	var fixture := CareerSeason.next_fixture(career)
	career.data["date"] = str(fixture.get("date", career.date))

	var ctx := CareerMatchContext.build(catalog, career, "local")
	_check(not ctx.is_empty(), "build succeeds even when < 11 players are available")
	if ctx.is_empty():
		return
	var own_side := str(ctx["own_side"])
	var own_ml: MatchLineup = ctx["%s_lineup" % own_side]
	var own_blocked: Dictionary = ctx["blocked_%s" % own_side]
	_check(own_ml.lineup.size() == 11 and own_ml.is_valid(),
		"forced pad fills 11 valid starters when < 11 available")
	var forced_ok := true
	for sid in own_ml.lineup:
		if own_blocked.has(sid):
			forced_ok = false
		if not bool(own_ml.player_by_id(sid).get("available", false)):
			forced_ok = false
		if own_ml.reserve.has(sid):
			forced_ok = false
	_check(forced_ok, "forced starters are removed from reserve & blocked and marked available=true")


func _test_resolve_rules(catalog: TeamCatalog) -> void:
	var club_id := ShellState.DEFAULT_HOME_TEAM_ID
	var career := CareerFactory.create(catalog, club_id, "Rules Manager", 1, 100, "none", "static")
	if career == null:
		_fail("rules test career creation failed")
		return

	# 1. League match
	var league_fix := {"id": "r01-00", "round": 1, "home": str(club_id), "away": "418"}
	var r_league := CareerMatchContext.resolve_rules(career, league_fix)
	_check(bool(r_league["allow_draw"]) == true and str(r_league["tiebreak_method"]) == "none"
		and bool(r_league["is_second_leg"]) == false,
		"resolve_rules: league allows draw, no tiebreak")

	# 2. Single-leg cup (extra_time_pens)
	career.data["competitions"] = [
		{
			"id": "TEST_CUP", "kind": "cup", "label": "Test Cup",
			"rounds": [{"name": "semi", "legs": 1}],
			"tiebreak": {"method": "extra_time_pens", "away_goals": false},
		},
		{
			"id": "TEST_SC", "kind": "super_cup", "label": "Test Super Cup",
			"rounds": [{"name": "final", "legs": 1}],
			"tiebreak": {"method": "pens"},
		},
		{
			"id": "TEST_GG", "kind": "cup", "label": "Test Golden Goal Cup",
			"rounds": [{"name": "final", "legs": 1}],
			"tiebreak": {"method": "golden_goal"},
		},
		{
			"id": "TEST_2LEG", "kind": "cup", "label": "Test Two-Legged Cup",
			"rounds": [{"name": "qf", "legs": 2}],
			"tiebreak": {"method": "extra_time_pens", "away_goals": true, "away_goals_extra_time": false},
		},
	]

	var cup_fix := {
		"id": "TEST_CUP:semi:00:0", "competition": "TEST_CUP", "stage": "TEST_CUP",
		"stage_round": 1, "tie": "semi:00", "leg": 0, "home": str(club_id), "away": "418",
	}
	var r_cup := CareerMatchContext.resolve_rules(career, cup_fix)
	_check(bool(r_cup["allow_draw"]) == false and str(r_cup["tiebreak_method"]) == "extra_time_pens"
		and bool(r_cup["is_second_leg"]) == false,
		"resolve_rules: single-leg cup uses extra_time_pens")

	# 3. Super cup (pens)
	var sc_fix := {
		"id": "TEST_SC:final:00:0", "competition": "TEST_SC", "stage": "TEST_SC",
		"stage_round": 1, "tie": "final:00", "leg": 0, "home": str(club_id), "away": "418",
	}
	var r_sc := CareerMatchContext.resolve_rules(career, sc_fix)
	_check(bool(r_sc["allow_draw"]) == false and str(r_sc["tiebreak_method"]) == "pens",
		"resolve_rules: super cup maps to pens")

	# 4. Golden goal maps to extra_time_pens in v1
	var gg_fix := {
		"id": "TEST_GG:final:00:0", "competition": "TEST_GG", "stage": "TEST_GG",
		"stage_round": 1, "tie": "final:00", "leg": 0, "home": str(club_id), "away": "418",
	}
	var r_gg := CareerMatchContext.resolve_rules(career, gg_fix)
	_check(bool(r_gg["allow_draw"]) == false and str(r_gg["tiebreak_method"]) == "extra_time_pens",
		"resolve_rules: golden_goal maps to extra_time_pens")

	# 5. Two-legged tie: Leg 1 (418 home vs club_id away, ended 2-1) -> Leg 2 (club_id home vs 418 away)
	var leg1_fix := {
		"id": "TEST_2LEG:qf:00:0", "competition": "TEST_2LEG", "stage": "TEST_2LEG",
		"stage_round": 1, "tie": "qf:00", "leg": 0, "home": "418", "away": str(club_id),
	}
	var leg2_fix := {
		"id": "TEST_2LEG:qf:00:1", "competition": "TEST_2LEG", "stage": "TEST_2LEG",
		"stage_round": 1, "tie": "qf:00", "leg": 1, "home": str(club_id), "away": "418",
	}
	career.schedule.append(leg1_fix)
	career.schedule.append(leg2_fix)
	career.data["results"] = {"TEST_2LEG:qf:00:0": {"home": 2, "away": 1}}

	var r_leg1 := CareerMatchContext.resolve_rules(career, leg1_fix)
	_check(bool(r_leg1["allow_draw"]) == true and bool(r_leg1["is_second_leg"]) == false,
		"resolve_rules: 1st leg of two-legged tie allows draw")

	var r_leg2 := CareerMatchContext.resolve_rules(career, leg2_fix)
	_check(bool(r_leg2["allow_draw"]) == false and bool(r_leg2["is_second_leg"]) == true
		and int(r_leg2["leg1_home"]) == 1 and int(r_leg2["leg1_away"]) == 2
		and bool(r_leg2["away_goals"]) == true and bool(r_leg2["away_goals_extra_time"]) == false,
		"resolve_rules: 2nd leg maps leg1_home=away(1), leg1_away=home(2), away_goals=true, away_goals_et=false")


func _test_match_lineup_apply_plan_blocked() -> void:
	var ml := MatchLineup.new()
	ml.team_id = 1
	ml.team_name = "Test FC"
	var order := PackedInt32Array()
	for i in range(1, 16):
		var avail := (i != 12 and i != 13)
		ml.players.append({
			"id": i,
			"name": "P%d" % i,
			"role": "GK" if i == 1 else "CM",
			"available": avail,
		})
		order.append(i)
	for s in range(11):
		ml.formation.append({
			"slot": s,
			"role": "GK" if s == 0 else "CM",
			"database_position": Vector2.ZERO,
			"position": Vector2.ZERO,
		})
	ml._reindex()
	ml.apply_plan({"order": order, "formation": ml.formation, "roles": PackedInt32Array()})
	_check(ml.lineup.size() == 11, "apply_plan keeps 11 starters")
	_check(not ml.bench.has(12) and not ml.bench.has(13),
		"apply_plan never places unavailable players in bench even with < 18 total")
	_check(ml.bench.has(14) and ml.bench.has(15) and ml.reserve.has(12) and ml.reserve.has(13),
		"apply_plan routes unavailable players to reserve and available ones to bench")


func _check(condition: bool, message: String) -> void:
	if condition:
		print("  ok: ", message)
	else:
		_fail(message)


func _fail(message: String) -> void:
	failures.append(message)
	print("  FAIL: ", message)


func _finish() -> void:
	if failures.is_empty():
		print("CHECK PASS: career match context")
		quit(0)
	else:
		print("CHECK FAIL: ", failures[0])
		quit(1)
