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
	return str(difficulty_preset(value)["label"])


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
	return "databases/default/" + str(value)


func _color(value) -> Vector3:
	# Same rule as the original GetVectorFromString: comma-separated floats.
	var parts := str(value).split(",", false)
	var color := Vector3.ZERO
	if parts.size() > 0:
		color.x = parts[0].strip_edges().to_float()
	if parts.size() > 1:
		color.y = parts[1].strip_edges().to_float()
	if parts.size() > 2:
		color.z = parts[2].strip_edges().to_float()
	return color
