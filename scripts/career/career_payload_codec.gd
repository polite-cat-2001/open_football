class_name CareerPayloadCodec
extends RefCounted
# Compact JSON codec for transferring a single career 3D match package over
# LAN (e_NetMessage_CareerPayload = 22) without exposing the career save or
# relying on the client's local SQLite rosters.

static var last_error := ""


static func encode(pkg: Dictionary) -> String:
	last_error = ""
	if pkg.is_empty() or not (pkg.get("home") is Dictionary) or not (pkg.get("away") is Dictionary):
		last_error = "Match package is incomplete."
		return ""
	var fixture_meta: Dictionary = pkg.get("fixture_meta", {}) if pkg.get("fixture_meta") is Dictionary else {}
	var rules: Dictionary = pkg.get("rules", {}) if pkg.get("rules") is Dictionary else {}
	var options: Dictionary = pkg.get("options", {}) if pkg.get("options") is Dictionary else {}
	var wire := {
		"version": int(pkg.get("version", MatchPackage.VERSION)),
		"career": true,
		"fixture_meta": {
			"fixture_id": str(fixture_meta.get("fixture_id", "")),
			"competition_id": str(fixture_meta.get("competition_id", "")),
			"competition_name": str(fixture_meta.get("competition_name", "")),
			"round": int(fixture_meta.get("round", 0)),
			"round_label": str(fixture_meta.get("round_label", "")),
			"date": str(fixture_meta.get("date", "")),
			"own_side": str(fixture_meta.get("own_side", "home")),
		},
		"rules": {
			"allow_draw": bool(rules.get("allow_draw", true)),
			"tiebreak_method": str(rules.get("tiebreak_method", "none")),
			"is_second_leg": bool(rules.get("is_second_leg", false)),
			"leg1_home": int(rules.get("leg1_home", 0)),
			"leg1_away": int(rules.get("leg1_away", 0)),
			"away_goals": bool(rules.get("away_goals", false)),
			"away_goals_extra_time": bool(rules.get("away_goals_extra_time", true)),
		},
		"options": {
			"duration": float(options.get("duration", MatchPackage.DEFAULT_DURATION)),
			"difficulty": float(options.get("difficulty", 0.8)),
		},
		"home": _encode_team(pkg["home"] as Dictionary),
		"away": _encode_team(pkg["away"] as Dictionary),
	}
	return JSON.stringify(wire)


static func decode_teams(json_str: String) -> Dictionary:
	var parsed := _parse(json_str)
	if parsed.is_empty():
		return {}
	var fixture_meta: Dictionary = parsed.get("fixture_meta", {}) if parsed.get("fixture_meta") is Dictionary else {}
	return {
		"home": _decode_team_meta(parsed["home"] as Dictionary),
		"away": _decode_team_meta(parsed["away"] as Dictionary),
		"own_side": str(fixture_meta.get("own_side", "home")),
	}


static func decode_package(json_str: String, local_kits: Dictionary = {}) -> Dictionary:
	var parsed := _parse(json_str)
	if parsed.is_empty():
		return {}
	var fixture_meta := _decode_fixture_meta(parsed.get("fixture_meta", {}))
	var rules := _decode_rules(parsed.get("rules", {}))
	var options_raw: Dictionary = parsed.get("options", {}) if parsed.get("options") is Dictionary else {}
	var options := {
		"duration": clampf(float(options_raw.get("duration", MatchPackage.DEFAULT_DURATION)), 0.0, 2.0),
		"difficulty": clampf(float(options_raw.get("difficulty", 0.8)), 0.0, 1.0),
	}
	var home_meta := _decode_team_meta(parsed["home"] as Dictionary)
	var away_meta := _decode_team_meta(parsed["away"] as Dictionary)
	var home_kit := _resolve_local_kit(local_kits, "home", home_meta, 0, {})
	var away_kit := _resolve_local_kit(local_kits, "away", away_meta, 1, home_kit)
	return {
		"version": int(parsed.get("version", MatchPackage.VERSION)),
		"career": true,
		"fixture_meta": fixture_meta,
		"rules": rules,
		"options": options,
		"home": _decode_team_package(parsed["home"] as Dictionary, home_kit),
		"away": _decode_team_package(parsed["away"] as Dictionary, away_kit),
	}


static func decode_lineups(json_str: String) -> Dictionary:
	var parsed := _parse(json_str)
	if parsed.is_empty():
		return {}
	return {
		"home": _decode_team_lineup(parsed["home"] as Dictionary),
		"away": _decode_team_lineup(parsed["away"] as Dictionary),
	}


static func _parse(json_str: String) -> Dictionary:
	last_error = ""
	if json_str.strip_edges().is_empty():
		last_error = "Career payload JSON is empty."
		return {}
	var parsed = JSON.parse_string(json_str)
	if not (parsed is Dictionary):
		last_error = "Career payload JSON is malformed."
		return {}
	var data := parsed as Dictionary
	if not (data.get("home") is Dictionary) or not (data.get("away") is Dictionary):
		last_error = "Career payload JSON is missing home/away teams."
		return {}
	return data


static func _encode_team(team: Dictionary) -> Dictionary:
	var formation_out: Array = []
	for entry in team.get("formation", []):
		if not (entry is Dictionary):
			continue
		var e: Dictionary = entry
		formation_out.append({
			"slot": int(e.get("slot", 0)),
			"role": str(e.get("role", "CM")),
			"database_position": _vec2_to_array(e.get("database_position", Vector2.ZERO)),
			"position": _vec2_to_array(e.get("position", Vector2.ZERO)),
		})
	var roles_out: Array = []
	for r in team.get("roles", [-1, -1, -1, -1, -1, -1]):
		roles_out.append(int(r))
	var bench_ids_out: Array = []
	for bid in team.get("bench_ids", []):
		bench_ids_out.append(int(bid))
	var players_out: Array = []
	for raw_p in team.get("players", []):
		if not (raw_p is Dictionary):
			continue
		var p: Dictionary = raw_p
		var stats_out := {}
		var raw_stats = p.get("stats", {})
		if raw_stats is Dictionary:
			for k in PlayerStats.STAT_NAMES:
				if (raw_stats as Dictionary).has(k):
					stats_out[k] = float((raw_stats as Dictionary)[k])
		players_out.append({
			"database_id": int(p.get("database_id", 0)),
			"first_name": str(p.get("first_name", "")),
			"last_name": str(p.get("last_name", "")),
			"role": str(p.get("role", "CM")),
			"skin_color": int(p.get("skin_color", 1)),
			"hair_style": str(p.get("hair_style", "short01")),
			"hair_color": str(p.get("hair_color", "darkblonde")),
			"height": float(p.get("height", 1.8)),
			"strong_foot": int(p.get("strong_foot", 0)),
			"tm_id": int(p.get("tm_id", 0)),
			"shirt_number": int(p.get("shirt_number", -1)),
			"base_stat": float(p.get("base_stat", 0.6)),
			"fatigue": clampi(int(p.get("fatigue", 100)), 0, 100),
			"blocked": bool(p.get("blocked", false)),
			"unavailable_reason": str(p.get("unavailable_reason", "")),
			"stats": stats_out,
		})
	var db_id := int(team.get("database_id", 0))
	var tm_id := str(team.get("tm_id", str(db_id)))
	return {
		"database_id": db_id,
		"tm_id": tm_id,
		"league_id": str(team.get("league_id", "")),
		"country_id": int(team.get("country_id", 0)),
		"name": str(team.get("name", "")),
		"short_name": str(team.get("short_name", "")),
		"league": str(team.get("league", "")),
		"career_logo": str(team.get("career_logo", "")),
		"logo_url": str(team.get("logo_url", "")),
		"kit_url": str(team.get("kit_url", "")),
		"color1": _vec3_to_array(team.get("color1", Vector3.ZERO)),
		"color2": _vec3_to_array(team.get("color2", Vector3.ZERO)),
		"formation_xml": str(team.get("formation_xml", "")),
		"formation_factory_xml": str(team.get("formation_factory_xml", "")),
		"tactics_xml": str(team.get("tactics_xml", "")),
		"tactics_factory_xml": str(team.get("tactics_factory_xml", "")),
		"roles": roles_out,
		"bench_ids": bench_ids_out,
		"formation": formation_out,
		"players": players_out,
	}


static func _decode_team_meta(team: Dictionary) -> Dictionary:
	var db_id := int(team.get("database_id", 0))
	var short_name := str(team.get("short_name", ""))
	var tm_id := str(team.get("tm_id", str(db_id)))
	if tm_id.is_empty():
		tm_id = str(db_id)
	return {
		"id": db_id,
		"database_id": db_id,
		"tm_id": tm_id,
		"name": str(team.get("name", "")),
		"short_name": short_name,
		"shortname": short_name,
		"league_id": str(team.get("league_id", "")),
		"league": str(team.get("league", "")),
		"country_id": int(team.get("country_id", 0)),
		"career_logo": str(team.get("career_logo", "")),
		"logo_url": str(team.get("logo_url", "")),
		"kit_url": str(team.get("kit_url", "")),
		"color1": _array_to_vec3(team.get("color1")),
		"color2": _array_to_vec3(team.get("color2")),
	}


static func _decode_team_package(team: Dictionary, kit: Dictionary) -> Dictionary:
	var db_id := int(team.get("database_id", 0))
	var tm_id := str(team.get("tm_id", str(db_id)))
	if tm_id.is_empty():
		tm_id = str(db_id)
	var formation: Array[Dictionary] = []
	for raw_e in team.get("formation", []):
		if not (raw_e is Dictionary):
			continue
		var e: Dictionary = raw_e
		formation.append({
			"slot": int(e.get("slot", 0)),
			"role": str(e.get("role", "CM")),
			"database_position": _array_to_vec2(e.get("database_position")),
			"position": _array_to_vec2(e.get("position")),
		})
	var roles: Array = []
	for r in team.get("roles", [-1, -1, -1, -1, -1, -1]):
		roles.append(int(r))
	var bench_ids: Array[int] = []
	for bid in team.get("bench_ids", []):
		bench_ids.append(int(bid))
	var players: Array[Dictionary] = []
	for raw_p in team.get("players", []):
		if not (raw_p is Dictionary):
			continue
		var p: Dictionary = raw_p
		var stats := {}
		var raw_stats = p.get("stats", {})
		if raw_stats is Dictionary:
			for k in PlayerStats.STAT_NAMES:
				if (raw_stats as Dictionary).has(k):
					stats[k] = float((raw_stats as Dictionary)[k])
		players.append({
			"database_id": int(p.get("database_id", 0)),
			"first_name": str(p.get("first_name", "")),
			"last_name": str(p.get("last_name", "")),
			"role": str(p.get("role", "CM")),
			"skin_color": int(p.get("skin_color", 1)),
			"hair_style": str(p.get("hair_style", "short01")),
			"hair_color": str(p.get("hair_color", "darkblonde")),
			"height": clampf(float(p.get("height", 1.8)), 1.4, 2.3),
			"strong_foot": int(p.get("strong_foot", 0)),
			"tm_id": int(p.get("tm_id", 0)),
			"shirt_number": int(p.get("shirt_number", -1)),
			"base_stat": clampf(float(p.get("base_stat", 0.6)), 0.01, 1.0),
			"fatigue": clampi(int(p.get("fatigue", 100)), 0, 100),
			"blocked": bool(p.get("blocked", false)),
			"unavailable_reason": str(p.get("unavailable_reason", "")),
			"stats": stats,
		})
	return {
		"database_id": db_id,
		"tm_id": tm_id,
		"league_id": str(team.get("league_id", "")),
		"country_id": int(team.get("country_id", 0)),
		"name": str(team.get("name", "")),
		"short_name": str(team.get("short_name", "")),
		"league": str(team.get("league", "")),
		"career_logo": str(team.get("career_logo", "")),
		"logo_url": str(team.get("logo_url", "")),
		"kit_url": str(team.get("kit_url", "")),
		"kit": kit,
		"color1": _array_to_vec3(team.get("color1")),
		"color2": _array_to_vec3(team.get("color2")),
		"formation_xml": str(team.get("formation_xml", "")),
		"formation_factory_xml": str(team.get("formation_factory_xml", "")),
		"tactics_xml": str(team.get("tactics_xml", "")),
		"tactics_factory_xml": str(team.get("tactics_factory_xml", "")),
		"formation": formation,
		"roles": roles,
		"bench_ids": bench_ids,
		"players": players,
	}


static func _decode_team_lineup(team: Dictionary) -> MatchLineup:
	var ml := MatchLineup.new()
	ml.team_id = int(team.get("database_id", 0))
	ml.team_name = str(team.get("name", ""))
	for raw_e in team.get("formation", []):
		if not (raw_e is Dictionary):
			continue
		var e: Dictionary = raw_e
		ml.formation.append({
			"slot": int(e.get("slot", 0)),
			"role": str(e.get("role", "CM")),
			"database_position": _array_to_vec2(e.get("database_position")),
			"position": _array_to_vec2(e.get("position")),
		})
	var raw_roles: Array = team.get("roles", [])
	for role_idx in range(mini(raw_roles.size(), MatchLineup.TEAM_ROLE_COUNT)):
		var slot := int(raw_roles[role_idx])
		if slot >= 0:
			ml.roles[role_idx] = slot

	var explicit_bench := {}
	var has_explicit_bench := team.has("bench_ids") and team.get("bench_ids") is Array
	if has_explicit_bench:
		for bid in team["bench_ids"]:
			explicit_bench[int(bid)] = true

	var raw_players: Array = team.get("players", [])
	for index in range(raw_players.size()):
		if not (raw_players[index] is Dictionary):
			continue
		var p: Dictionary = raw_players[index]
		var pid := int(p.get("database_id", 0))
		var first := str(p.get("first_name", ""))
		var last := str(p.get("last_name", ""))
		var stats := {}
		var raw_stats = p.get("stats", {})
		if raw_stats is Dictionary:
			for k in PlayerStats.STAT_NAMES:
				if (raw_stats as Dictionary).has(k):
					stats[k] = float((raw_stats as Dictionary)[k])
		var blocked := bool(p.get("blocked", false))
		var reason := str(p.get("unavailable_reason", ""))
		var injury_val = {"type": "Injury"} if (blocked and reason == "injury") else null
		var suspension_val = {"matches": 1} if (blocked and reason == "suspension") else null
		var base_stat := clampf(float(p.get("base_stat", 0.6)), 0.01, 1.0)
		var entry := {
			"id": pid,
			"database_id": pid,
			"firstname": first,
			"lastname": last,
			"first_name": first,
			"last_name": last,
			"name": ("%s %s" % [first, last]).strip_edges(),
			"role": str(p.get("role", "CM")),
			"skin_color": int(p.get("skin_color", 1)),
			"hair_style": str(p.get("hair_style", "short01")),
			"hair_color": str(p.get("hair_color", "darkblonde")),
			"height": clampf(float(p.get("height", 1.8)), 1.4, 2.3),
			"strong_foot": int(p.get("strong_foot", 0)),
			"tm_id": int(p.get("tm_id", 0)),
			"shirt_number": int(p.get("shirt_number", -1)),
			"base_stat": base_stat,
			"overall": base_stat * 100.0,
			"stats": stats,
			"average": PlayerStats.average(stats),
			"fatigue": clampi(int(p.get("fatigue", 100)), 0, 100),
			"blocked": blocked,
			"unavailable_reason": reason,
			"available": not blocked,
			"injury": injury_val,
			"suspension": suspension_val,
		}
		ml.players.append(entry)
		if ml.lineup.size() < MatchLineup.SLOT_COUNT:
			ml.lineup.append(pid)
		elif not blocked and ml.bench.size() < MatchLineup.BENCH_SIZE \
				and (not has_explicit_bench or explicit_bench.has(pid)):
			ml.bench.append(pid)
		else:
			ml.reserve.append(pid)
	ml._reindex()
	return ml


static func _decode_fixture_meta(raw) -> Dictionary:
	var d: Dictionary = raw if raw is Dictionary else {}
	return {
		"fixture_id": str(d.get("fixture_id", "")),
		"competition_id": str(d.get("competition_id", "")),
		"competition_name": str(d.get("competition_name", "")),
		"round": int(d.get("round", 0)),
		"round_label": str(d.get("round_label", "")),
		"date": str(d.get("date", "")),
		"own_side": str(d.get("own_side", "home")),
	}


static func _decode_rules(raw) -> Dictionary:
	var d: Dictionary = raw if raw is Dictionary else {}
	return {
		"allow_draw": bool(d.get("allow_draw", true)),
		"tiebreak_method": str(d.get("tiebreak_method", "none")),
		"is_second_leg": bool(d.get("is_second_leg", false)),
		"leg1_home": int(d.get("leg1_home", 0)),
		"leg1_away": int(d.get("leg1_away", 0)),
		"away_goals": bool(d.get("away_goals", false)),
		"away_goals_extra_time": bool(d.get("away_goals_extra_time", true)),
	}


static func _resolve_local_kit(local_kits: Dictionary, side: String, team: Dictionary,
		index: int, opponent_kit: Dictionary) -> Dictionary:
	var kit = local_kits.get(side, {})
	if kit is Dictionary and not (kit as Dictionary).is_empty():
		return (kit as Dictionary).duplicate(true)
	var kit_catalog := KitCatalog.new()
	kit_catalog.load_data_root()
	if side == "away":
		return kit_catalog.default_away_kit(team, opponent_kit)
	return kit_catalog.default_kit(team, index)


static func _vec2_to_array(value) -> Array:
	if value is Vector2:
		var v: Vector2 = value
		return [v.x, v.y]
	if value is Array and (value as Array).size() >= 2:
		return [float((value as Array)[0]), float((value as Array)[1])]
	return [0.0, 0.0]


static func _array_to_vec2(value) -> Vector2:
	if value is Vector2:
		return value
	if value is Array and (value as Array).size() >= 2:
		return Vector2(float((value as Array)[0]), float((value as Array)[1]))
	return Vector2.ZERO


static func _vec3_to_array(value) -> Array:
	if value is Vector3:
		var v: Vector3 = value
		return [v.x, v.y, v.z]
	if value is Array and (value as Array).size() >= 3:
		return [float((value as Array)[0]), float((value as Array)[1]), float((value as Array)[2])]
	return [0.0, 0.0, 0.0]


static func _array_to_vec3(value) -> Vector3:
	if value is Vector3:
		return value
	if value is Array and (value as Array).size() >= 3:
		return Vector3(float((value as Array)[0]), float((value as Array)[1]), float((value as Array)[2]))
	return Vector3.ZERO
