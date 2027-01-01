class_name MatchPackage
extends RefCounted
# Builds the self-contained match package the C++ runtime consumes: both teams,
# their full squads with final (age-adjusted) stats, the normalized formation and
# prematch options. C++ builds the Match from this package and does not read the
# database for the match.
#
# Schema (all keys are required by GpfRuntimeNode::set_match_package):
#   { version, options: {duration, difficulty}, home: team, away: team }
#   team: { database_id, name, short_name, logo_url, kit_url, kit,
#           formation_xml, formation_factory_xml, tactics_xml,
#           tactics_factory_xml, formation[11], players[] }
#   player: { database_id, first_name, last_name, role, skin_color, hair_style,
#             hair_color, height, strong_foot, tm_id, stats{} }
#
# `lineups` (optional) carries a MatchLineup per side. Its starters are written
# first and the bench after, because C++ activates the first eleven players in
# package order; its formation (roles + dragged positions) replaces the default.

const VERSION := 1
# Match length is chosen in minutes of real play; the original runtime compresses
# the 90-minute clock by factor = 0.2*duration + 0.05, so the same knob is
# duration = (minutes - 4.5) / 18 (Match::matchDurationFactor in of_port).
const MINUTES_BASE := 4.5
const MINUTES_PER_DURATION := 18.0
const LENGTH_PRESETS := [5.0, 7.0, 10.0, 12.0, 15.0]
const DEFAULT_MINUTES := 10.0
const DEFAULT_DURATION := (DEFAULT_MINUTES - MINUTES_BASE) / MINUTES_PER_DURATION
const DIFFICULTY_PRESETS := [
	{"id": "novice", "label": "NOVICE", "value": 0.25},
	{"id": "amateur", "label": "AMATEUR", "value": 0.50},
	{"id": "pro", "label": "PRO", "value": 0.75},
	{"id": "legend", "label": "LEGEND", "value": 1.00},
]
const DEFAULT_DIFFICULTY := 0.75
const DEFAULT_OPTIONS := {
	"duration": DEFAULT_DURATION,
	"difficulty": DEFAULT_DIFFICULTY,
}

var error := ""


static func minutes_from_duration(duration: float) -> float:
	return MINUTES_BASE + MINUTES_PER_DURATION * duration


static func duration_from_minutes(minutes: float) -> float:
	return (minutes - MINUTES_BASE) / MINUTES_PER_DURATION


static func difficulty_values() -> Array:
	var values: Array = []
	for preset in DIFFICULTY_PRESETS:
		values.append(float(preset["value"]))
	return values


static func difficulty_preset(value: float) -> Dictionary:
	var best: Dictionary = DIFFICULTY_PRESETS[0]
	var best_delta := INF
	for preset in DIFFICULTY_PRESETS:
		var delta := absf(float(preset["value"]) - value)
		if delta < best_delta:
			best_delta = delta
			best = preset
	return best


static func difficulty_label(value: float) -> String:
	var preset := difficulty_preset(value)
	var id := str(preset.get("id", "pro"))
	var key := "settings.difficulty." + id
	var localized := UiText.t(key)
	return localized if localized != key else str(preset["label"])


func build(catalog: TeamCatalog, home_team: Dictionary, away_team: Dictionary,
		options: Dictionary = {}, lineups: Dictionary = {}, kits: Dictionary = {}) -> Dictionary:
	error = ""
	if home_team.is_empty() or away_team.is_empty():
		error = "Match package needs two selected teams."
		return {}
	if int(home_team.get("id", 0)) == int(away_team.get("id", 0)):
		error = "Home and away teams must be different."
		return {}

	var home_squad := catalog.load_squad(int(home_team["id"]))
	if not catalog.error.is_empty() or home_squad.is_empty():
		error = catalog.error if not catalog.error.is_empty() else "Home squad could not be loaded."
		return {}
	var away_squad := catalog.load_squad(int(away_team["id"]))
	if not catalog.error.is_empty() or away_squad.is_empty():
		error = catalog.error if not catalog.error.is_empty() else "Away squad could not be loaded."
		return {}

	var home_kit := _kit_for_side(kits, "home", home_team, 0, {})
	var away_kit := _kit_for_side(kits, "away", away_team, 1, home_kit)
	var home_league := _league_name(catalog, home_team)
	var away_league := _league_name(catalog, away_team)
	var home := _team_package(home_squad, lineups.get("home"), "Home", home_kit, home_league)
	if not error.is_empty():
		return {}
	var away := _team_package(away_squad, lineups.get("away"), "Away", away_kit, away_league)
	if not error.is_empty():
		return {}

	return {
		"version": VERSION,
		"options": _options(options),
		"home": home,
		"away": away,
	}


func build_from_ids(catalog: TeamCatalog, home_id: int, away_id: int,
		options: Dictionary = {}, lineups: Dictionary = {}, kits: Dictionary = {}) -> Dictionary:
	return build(catalog, catalog.team_by_id(home_id), catalog.team_by_id(away_id),
		options, lineups, kits)


func build_from_career(catalog: TeamCatalog, career: Career, ctx: Dictionary,
		lineups: Dictionary = {}, options: Dictionary = {}, kits: Dictionary = {}) -> Dictionary:
	error = ""
	if career == null or ctx.is_empty():
		error = "Career match context is missing."
		return {}
	var home_team: Dictionary = ctx.get("home_team", {})
	var away_team: Dictionary = ctx.get("away_team", {})
	if home_team.is_empty() or away_team.is_empty():
		error = "Career match context needs home and away team metadata."
		return {}

	var home_lineup: MatchLineup = lineups.get("home") if lineups.get("home") is MatchLineup \
		else ctx.get("home_lineup")
	var away_lineup: MatchLineup = lineups.get("away") if lineups.get("away") is MatchLineup \
		else ctx.get("away_lineup")
	if home_lineup == null or away_lineup == null:
		error = "Career match context needs home and away lineups."
		return {}

	var merged_options: Dictionary = (ctx.get("options", {}) as Dictionary).duplicate(true)
	for key in options:
		merged_options[key] = options[key]

	var home_kit := _kit_for_side(kits, "home", home_team, 0, {})
	var away_kit := _kit_for_side(kits, "away", away_team, 1, home_kit)
	var own_side := str(ctx.get("own_side", "home"))
	var home := _career_team_package(catalog, career, home_team, home_lineup,
		"Home", home_kit, own_side == "home",
		ctx.get("fatigue_home", {}), ctx.get("blocked_home", {}))
	if not error.is_empty():
		return {}
	var away := _career_team_package(catalog, career, away_team, away_lineup,
		"Away", away_kit, own_side == "away",
		ctx.get("fatigue_away", {}), ctx.get("blocked_away", {}))
	if not error.is_empty():
		return {}

	var fixture: Dictionary = ctx.get("fixture", {})
	var rules: Dictionary = (ctx.get("rules", {}) as Dictionary).duplicate(true)
	return {
		"version": VERSION,
		"career": true,
		"options": _options(merged_options),
		"rules": rules,
		"fixture_meta": {
			"fixture_id": str(fixture.get("id", "")),
			"competition_id": str(ctx.get("competition_id", "")),
			"competition_name": str(ctx.get("competition_name", "")),
			"round": int(fixture.get("round", 0)),
			"round_label": str(ctx.get("round_label", "")),
			"date": str(fixture.get("date", "")),
			"own_side": own_side,
		},
		"home": home,
		"away": away,
	}


func _career_team_package(catalog: TeamCatalog, career: Career, team_meta: Dictionary,
		lineup: MatchLineup, side: String, kit: Dictionary, is_own: bool,
		fatigue_map: Dictionary, blocked_map: Dictionary) -> Dictionary:
	var team_id := int(team_meta.get("id", team_meta.get("database_id", 0)))
	if team_id <= 0:
		error = "%s team has invalid database id." % side
		return {}
	if lineup.team_id != 0 and lineup.team_id != team_id:
		error = "%s lineup belongs to team %d, not team %d." % [side, lineup.team_id, team_id]
		return {}
	var validation := lineup.validate()
	if not bool(validation.get("ok", false)):
		error = "%s lineup: %s" % [side, str(validation.get("error", "invalid lineup"))]
		return {}

	var roster := CareerSquad.roster(catalog, career, str(team_id), true) if catalog != null else []
	var state_map: Dictionary = career.data.get("player_state", {}) if (is_own and career.data.get("player_state") is Dictionary) else {}
	var hydrated := CareerMatchContext.hydrate_players_for_match(
		catalog, career, roster, is_own, fatigue_map, blocked_map, state_map)

	var package_players: Array[Dictionary] = []
	for lp in lineup.ordered_players():
		var pid := int(lp.get("id", lp.get("database_id", 0)))
		var src: Dictionary = hydrated.get(pid, lp)
		var stats: Dictionary = src.get("stats", {})
		if stats.is_empty():
			error = "Player %s has no stats." % str(src.get("name", "?"))
			return {}
		var is_blocked := bool(blocked_map.has(pid)) if not blocked_map.is_empty() else bool(src.get("blocked", false))
		var reason := str(blocked_map.get(pid, src.get("unavailable_reason", "")))
		package_players.append({
			"database_id": pid,
			"first_name": str(src.get("first_name", src.get("firstname", ""))),
			"last_name": str(src.get("last_name", src.get("lastname", ""))),
			"role": str(src.get("role", "CM")),
			"skin_color": int(src.get("skin_color", 1)),
			"hair_style": str(src.get("hair_style", "short01")),
			"hair_color": str(src.get("hair_color", "darkblonde")),
			"height": clampf(float(src.get("height", 1.8)), 1.4, 2.3),
			"strong_foot": int(src.get("strong_foot", 0)),
			"tm_id": int(src.get("tm_id", 0)),
			"shirt_number": int(src.get("shirt_number", -1)),
			"base_stat": clampf(float(src.get("base_stat", 0.6)), 0.01, 1.0),
			"fatigue": clampi(int(fatigue_map.get(pid, src.get("fatigue", 100))), 0, 100),
			"blocked": is_blocked,
			"unavailable_reason": reason if is_blocked else "",
			"stats": stats.duplicate(),
		})

	var package_formation: Array[Dictionary] = []
	for entry in lineup.formation:
		package_formation.append({
			"slot": int(entry.get("slot", 0)),
			"role": str(entry.get("role", "CM")),
			"database_position": entry.get("database_position", Vector2.ZERO),
			"position": entry.get("position", Vector2.ZERO),
		})

	var tm_id := str(team_meta.get("tm_id", str(team_id)))
	if tm_id.is_empty():
		tm_id = str(team_id)
	var short_name := str(team_meta.get("short_name", team_meta.get("shortname", "")))
	var bench_ids: Array[int] = []
	for bid in lineup.bench:
		bench_ids.append(int(bid))
	return {
		"database_id": team_id,
		"tm_id": tm_id,
		"league_id": str(team_meta.get("league_id", "")),
		"country_id": int(team_meta.get("country_id", 0)),
		"name": str(team_meta.get("name", "")),
		"short_name": short_name,
		"league": str(team_meta.get("league", "")),
		"career_logo": str(team_meta.get("career_logo", "")),
		"logo_url": _asset_url_once(team_meta.get("logo_url", "")),
		"kit_url": _asset_url_once(team_meta.get("kit_url", "")),
		"kit": kit,
		"color1": _color_vec3(team_meta.get("color1", "")),
		"color2": _color_vec3(team_meta.get("color2", "")),
		"formation_xml": str(team_meta.get("formation_xml", "")),
		"formation_factory_xml": str(team_meta.get("formation_factory_xml", "")),
		"tactics_xml": str(team_meta.get("tactics_xml", "")),
		"tactics_factory_xml": str(team_meta.get("tactics_factory_xml", "")),
		"formation": package_formation,
		"roles": lineup.roles_to_array(),
		"bench_ids": bench_ids,
		"players": package_players,
	}


func _asset_url_once(value) -> String:
	var text := str(value)
	if text.begins_with("databases/default/"):
		return text
	return _asset_url(text)


func _color_vec3(value) -> Vector3:
	if value is Vector3:
		return value
	return _color(value)


func _options(options: Dictionary) -> Dictionary:
	return {
		"duration": clampf(float(options.get("duration", DEFAULT_OPTIONS["duration"])), 0.0, 2.0),
		"difficulty": clampf(float(options.get("difficulty", DEFAULT_OPTIONS["difficulty"])), 0.0, 1.0),
	}


func _kit_for_side(kits: Dictionary, side: String, team: Dictionary, index: int,
		opponent_kit: Dictionary) -> Dictionary:
	var kit = kits.get(side, {})
	if kit is Dictionary and not (kit as Dictionary).is_empty():
		return (kit as Dictionary).duplicate(true)
	var kit_catalog := KitCatalog.new()
	kit_catalog.load_data_root()
	if side == "away":
		return kit_catalog.default_away_kit(team, opponent_kit)
	return kit_catalog.default_kit(team, index)


func _league_name(catalog: TeamCatalog, team: Dictionary) -> String:
	var league := catalog.league_by_id(str(team.get("league_id", "")))
	return str(league.get("name", ""))


func _team_package(squad: Dictionary, lineup: MatchLineup, side: String,
		kit: Dictionary, league_name: String) -> Dictionary:
	var team: Dictionary = squad.get("team", {})
	var formation: Array = squad.get("formation", [])
	var players: Array = squad.get("players", [])
	var team_id := int(team.get("id", 0))
	if team_id <= 0:
		error = "A squad has no team row."
		return {}
	if formation.size() != Formation.SLOT_COUNT:
		error = "Team %d formation has %d slots, expected %d." \
			% [team_id, formation.size(), Formation.SLOT_COUNT]
		return {}
	if players.size() < Formation.SLOT_COUNT:
		error = "Team %d has %d players, expected at least %d." \
			% [team_id, players.size(), Formation.SLOT_COUNT]
		return {}

	var ordered_players := players
	if lineup != null:
		if lineup.team_id != 0 and lineup.team_id != team_id:
			error = "%s lineup belongs to team %d, not team %d." \
				% [side, lineup.team_id, team_id]
			return {}
		var validation := lineup.validate()
		if not bool(validation.get("ok", false)):
			error = "%s lineup: %s" % [side, validation.get("error", "invalid lineup")]
			return {}
		formation = lineup.formation
		ordered_players = lineup.ordered_players()

	var package_players: Array[Dictionary] = []
	for player in ordered_players:
		var stats: Dictionary = player.get("stats", {})
		if stats.is_empty():
			error = "Player %s has no stats." % str(player.get("name", "?"))
			return {}
		package_players.append({
			"database_id": int(player.get("id", 0)),
			"first_name": str(player.get("firstname", "")),
			"last_name": str(player.get("lastname", "")),
			"role": str(player.get("role", "")),
			"skin_color": int(player.get("skin_color", 1)),
			"hair_style": str(player.get("hair_style", "short01")),
			"hair_color": str(player.get("hair_color", "darkblonde")),
			"height": float(player.get("height", 1.8)),
			"strong_foot": int(player.get("strong_foot", 0)),
			"tm_id": int(player.get("tm_id", 0)),
			"base_stat": float(player.get("base_stat", 0.0)),
			"stats": stats.duplicate(),
		})

	var package_formation: Array[Dictionary] = []
	for entry in formation:
		package_formation.append({
			"slot": int(entry.get("slot", 0)),
			"role": str(entry.get("role", "CM")),
			"database_position": entry.get("database_position", Vector2.ZERO),
			"position": entry.get("position", Vector2.ZERO),
		})

	var raw_country = team.get("country_id")
	var country_id := int(raw_country) if raw_country != null else 0
	var raw_career_logo = team.get("career_logo")
	var career_logo := str(raw_career_logo) if raw_career_logo != null else ""
	var raw_league_id = team.get("league_id")
	var league_id := str(raw_league_id) if raw_league_id != null else ""

	return {
		"database_id": team_id,
		"league_id": league_id,
		"country_id": country_id,
		"name": str(team.get("name", "")),
		"short_name": str(team.get("shortname", "")),
		"league": league_name,
		"career_logo": career_logo,
		"logo_url": _asset_url(team.get("logo_url", "")),
		"kit_url": _asset_url(team.get("kit_url", "")),
		"kit": kit,
		"color1": _color(team.get("color1", "")),
		"color2": _color(team.get("color2", "")),
		"formation_xml": str(team.get("formation_xml", "")),
		"formation_factory_xml": str(team.get("formation_factory_xml", "")),
		"tactics_xml": str(team.get("tactics_xml", "")),
		"tactics_factory_xml": str(team.get("tactics_factory_xml", "")),
		"formation": package_formation,
		"roles": lineup.roles_to_array() if lineup != null else [-1, -1, -1, -1, -1, -1],
		"players": package_players,
	}


func _asset_url(value) -> String:
	# TeamData's database loader prefixes the asset directory; the package has to
	# carry the same paths because C++ no longer touches the teams table.
	var text := str(value).strip_edges()
	if text.is_empty():
		return ""
	if text.begins_with("databases/default/"):
		return text
	return "databases/default/" + text


func _color(value) -> Vector3:
	# Support hex strings from patch overlays ("#RRGGBB" / "RRGGBB") alongside
	# the original comma-separated float format ("r, g, b").
	var text := str(value).strip_edges()
	if not text.is_empty() and not text.contains(","):
		var hex := text if text.begins_with("#") else ("#" + text)
		if (hex.length() == 7 or hex.length() == 9) and Color.html_is_valid(hex):
			var c := Color.html(hex)
			return Vector3(c.r, c.g, c.b)
	var parts := text.split(",", false)
	var color := Vector3.ZERO
	if parts.size() > 0:
		color.x = parts[0].strip_edges().to_float()
	if parts.size() > 1:
		color.y = parts[1].strip_edges().to_float()
	if parts.size() > 2:
		color.z = parts[2].strip_edges().to_float()
	return color


# Wire serialization (Stage 2 / Ticket 12): explicitly encodes Godot Vector2
# (`database_position`, `position`) and Vector3 (`color1`, `color2`) into plain
# JSON-safe float arrays so JSON + GZIP round-trips preserve exact types.
static func to_wire_dict(pkg: Dictionary) -> Dictionary:
	if pkg.is_empty():
		return {}
	var opts_raw = pkg.get("options", {})
	var opts: Dictionary = opts_raw if opts_raw is Dictionary else {}
	return {
		"version": int(pkg.get("version", VERSION)),
		"options": {
			"duration": float(opts.get("duration", DEFAULT_OPTIONS["duration"])),
			"difficulty": float(opts.get("difficulty", DEFAULT_OPTIONS["difficulty"])),
		},
		"home": _team_to_wire(pkg.get("home", {})),
		"away": _team_to_wire(pkg.get("away", {})),
	}


static func from_wire_dict(wire: Dictionary) -> Dictionary:
	if wire.is_empty():
		return {}
	var opts_raw = wire.get("options", {})
	var opts: Dictionary = opts_raw if opts_raw is Dictionary else {}
	var home := _team_from_wire(wire.get("home", {}))
	var away := _team_from_wire(wire.get("away", {}))
	if home.is_empty() or away.is_empty():
		return {}
	return {
		"version": int(wire.get("version", VERSION)),
		"options": {
			"duration": float(opts.get("duration", DEFAULT_OPTIONS["duration"])),
			"difficulty": float(opts.get("difficulty", DEFAULT_OPTIONS["difficulty"])),
		},
		"home": home,
		"away": away,
	}


static func encode_wire_gzip(pkg: Dictionary) -> PackedByteArray:
	var wire := to_wire_dict(pkg)
	if wire.is_empty():
		return PackedByteArray()
	var json_bytes := JSON.stringify(wire).to_utf8_buffer()
	return json_bytes.compress(FileAccess.COMPRESSION_GZIP)


static func decode_wire_gzip(compressed: PackedByteArray,
		max_uncompressed: int = 8 * 1024 * 1024) -> Dictionary:
	if compressed.is_empty():
		return {}
	var raw := compressed.decompress_dynamic(max_uncompressed, FileAccess.COMPRESSION_GZIP)
	if raw.is_empty() or raw.size() > max_uncompressed:
		return {}
	var parsed = JSON.parse_string(raw.get_string_from_utf8())
	if typeof(parsed) != TYPE_DICTIONARY:
		return {}
	return from_wire_dict(parsed as Dictionary)


static func _vec2_to_wire(v) -> Array:
	if v is Vector2:
		var vv: Vector2 = v
		return [vv.x, vv.y]
	if v is Array and (v as Array).size() >= 2:
		return [float(v[0]), float(v[1])]
	return [0.0, 0.0]


static func _vec2_from_wire(v) -> Vector2:
	if v is Vector2:
		return v
	if v is Array and (v as Array).size() >= 2:
		return Vector2(float(v[0]), float(v[1]))
	return Vector2.ZERO


static func _vec3_to_wire(v) -> Array:
	if v is Vector3:
		var vv: Vector3 = v
		return [vv.x, vv.y, vv.z]
	if v is Array and (v as Array).size() >= 3:
		return [float(v[0]), float(v[1]), float(v[2])]
	return [0.0, 0.0, 0.0]


static func _vec3_from_wire(v) -> Vector3:
	if v is Vector3:
		return v
	if v is Array and (v as Array).size() >= 3:
		return Vector3(float(v[0]), float(v[1]), float(v[2]))
	return Vector3.ZERO


static func _team_to_wire(raw) -> Dictionary:
	if not (raw is Dictionary) or (raw as Dictionary).is_empty():
		return {}
	var team: Dictionary = raw
	var out_formation: Array = []
	for entry_raw in team.get("formation", []):
		if not (entry_raw is Dictionary):
			continue
		var entry: Dictionary = entry_raw
		out_formation.append({
			"slot": int(entry.get("slot", 0)),
			"role": str(entry.get("role", "CM")),
			"database_position": _vec2_to_wire(entry.get("database_position", Vector2.ZERO)),
			"position": _vec2_to_wire(entry.get("position", Vector2.ZERO)),
		})
	var out_players: Array = []
	for p_raw in team.get("players", []):
		if not (p_raw is Dictionary):
			continue
		var p: Dictionary = p_raw
		var stats_out := {}
		var stats_in = p.get("stats", {})
		if stats_in is Dictionary:
			for k in (stats_in as Dictionary):
				stats_out[str(k)] = float((stats_in as Dictionary)[k])
		out_players.append({
			"database_id": int(p.get("database_id", 0)),
			"first_name": str(p.get("first_name", "")),
			"last_name": str(p.get("last_name", "")),
			"role": str(p.get("role", "")),
			"skin_color": int(p.get("skin_color", 1)),
			"hair_style": str(p.get("hair_style", "short01")),
			"hair_color": str(p.get("hair_color", "darkblonde")),
			"height": float(p.get("height", 1.8)),
			"strong_foot": int(p.get("strong_foot", 0)),
			"tm_id": int(p.get("tm_id", 0)),
			"base_stat": float(p.get("base_stat", 0.0)),
			"stats": stats_out,
		})
	var out_roles: Array = []
	for r in team.get("roles", [-1, -1, -1, -1, -1, -1]):
		out_roles.append(int(r))
	var kit_raw = team.get("kit", {})
	var kit_out: Dictionary = (kit_raw as Dictionary).duplicate(true) if kit_raw is Dictionary else {}
	# Strip host-local filesystem paths from wire kit dict (actual PNG travels in bundle)
	kit_out.erase("texture_path")
	kit_out.erase("texture_mtime")
	return {
		"database_id": int(team.get("database_id", 0)),
		"league_id": str(team.get("league_id", "")),
		"country_id": int(team.get("country_id", 0)),
		"name": str(team.get("name", "")),
		"short_name": str(team.get("short_name", "")),
		"league": str(team.get("league", "")),
		"career_logo": str(team.get("career_logo", "")),
		"logo_url": str(team.get("logo_url", "")),
		"kit_url": str(team.get("kit_url", "")),
		"kit": kit_out,
		"color1": _vec3_to_wire(team.get("color1", Vector3.ZERO)),
		"color2": _vec3_to_wire(team.get("color2", Vector3.ZERO)),
		"formation_xml": str(team.get("formation_xml", "")),
		"formation_factory_xml": str(team.get("formation_factory_xml", "")),
		"tactics_xml": str(team.get("tactics_xml", "")),
		"tactics_factory_xml": str(team.get("tactics_factory_xml", "")),
		"formation": out_formation,
		"roles": out_roles,
		"players": out_players,
	}


static func _team_from_wire(raw) -> Dictionary:
	if not (raw is Dictionary) or (raw as Dictionary).is_empty():
		return {}
	var team: Dictionary = raw
	var team_id := int(team.get("database_id", 0))
	if team_id <= 0:
		return {}
	var out_formation: Array[Dictionary] = []
	for entry_raw in team.get("formation", []):
		if not (entry_raw is Dictionary):
			continue
		var entry: Dictionary = entry_raw
		out_formation.append({
			"slot": int(entry.get("slot", 0)),
			"role": str(entry.get("role", "CM")),
			"database_position": _vec2_from_wire(entry.get("database_position", [0.0, 0.0])),
			"position": _vec2_from_wire(entry.get("position", [0.0, 0.0])),
		})
	var out_players: Array[Dictionary] = []
	for p_raw in team.get("players", []):
		if not (p_raw is Dictionary):
			continue
		var p: Dictionary = p_raw
		var stats_out := {}
		var stats_in = p.get("stats", {})
		if stats_in is Dictionary:
			for k in (stats_in as Dictionary):
				stats_out[str(k)] = float((stats_in as Dictionary)[k])
		out_players.append({
			"database_id": int(p.get("database_id", 0)),
			"first_name": str(p.get("first_name", "")),
			"last_name": str(p.get("last_name", "")),
			"role": str(p.get("role", "")),
			"skin_color": int(p.get("skin_color", 1)),
			"hair_style": str(p.get("hair_style", "short01")),
			"hair_color": str(p.get("hair_color", "darkblonde")),
			"height": float(p.get("height", 1.8)),
			"strong_foot": int(p.get("strong_foot", 0)),
			"tm_id": int(p.get("tm_id", 0)),
			"base_stat": float(p.get("base_stat", 0.0)),
			"stats": stats_out,
		})
	var out_roles: Array = []
	for r in team.get("roles", [-1, -1, -1, -1, -1, -1]):
		out_roles.append(int(r))
	var kit_raw = team.get("kit", {})
	var kit_out: Dictionary = (kit_raw as Dictionary).duplicate(true) if kit_raw is Dictionary else {}
	if not kit_out.is_empty() and not kit_out.has("team_id"):
		kit_out["team_id"] = team_id
	return {
		"database_id": team_id,
		"league_id": str(team.get("league_id", "")),
		"country_id": int(team.get("country_id", 0)),
		"name": str(team.get("name", "")),
		"short_name": str(team.get("short_name", "")),
		"league": str(team.get("league", "")),
		"career_logo": str(team.get("career_logo", "")),
		"logo_url": str(team.get("logo_url", "")),
		"kit_url": str(team.get("kit_url", "")),
		"kit": kit_out,
		"color1": _vec3_from_wire(team.get("color1", [0.0, 0.0, 0.0])),
		"color2": _vec3_from_wire(team.get("color2", [0.0, 0.0, 0.0])),
		"formation_xml": str(team.get("formation_xml", "")),
		"formation_factory_xml": str(team.get("formation_factory_xml", "")),
		"tactics_xml": str(team.get("tactics_xml", "")),
		"tactics_factory_xml": str(team.get("tactics_factory_xml", "")),
		"formation": out_formation,
		"roles": out_roles,
		"players": out_players,
	}
