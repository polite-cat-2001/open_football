class_name TeamCatalog
extends RefCounted
# Godot-side catalog of leagues and teams, read straight from the game's SQLite
# database. The C++ catalog is no longer used to populate the shell: the match
# package gets the chosen teams from here.
#
# Loading is lazy, like the original TeamSelectPage queries: opening the catalog
# only validates the database, countries/leagues/teams are fetched per screen
# demand and cached, and squads/ratings only for the selected teams.

const DEFAULT_DATA_ROOT := "res://data"
const DATABASE_RELATIVE_PATH := "databases/default/open_football.sqlite"
const ELIGIBILITY_RELATIVE_PATH := "databases/default/open_football_eligibility.json"
const MANIFEST_RELATIVE_PATH := "databases/default/open_football_manifest.json"
const NATIONAL_LEAGUE_ID := "NAT"
const NATIONAL_LEAGUE_NAME := "National Teams"
const MIN_MATCH_PLAYERS := 11
const FAST_FILTER_LIMIT := 32
const SQL_IN_CHUNK := 500
const SQL_OVERLAY_BATCH := 400
const SQUAD_PLAYER_COLUMNS := [
	"id", "team_id", "nationalteam_id", "firstname", "lastname", "role", "age",
	"base_stat", "profile_xml", "formationorder", "nationalteamformationorder",
	"skincolor", "hairstyle", "haircolor", "height", "strong_foot",
]
const COUNTRY_COLUMNS := ["id", "name"]
const LEAGUE_COLUMNS := [
	"id", "legacy_id", "name", "country_id", "tier", "tier_rank", "tier_name",
	"logo_url",
]
const TEAM_COLUMNS := [
	"id", "league_id", "country_id", "name", "shortname", "color1", "color2",
	"colors", "logo_url", "career_logo", "kit_url", "stadium_name", "stadium_seats",
	"founded_on",
]
const CAREER_PLAYER_COLUMNS := [
	"id", "team_id", "name", "firstname", "lastname", "birth_date", "age", "role",
	"career_role", "position", "position_other", "height", "height_cm", "weight", "foot",
	"weak_foot", "skill_moves", "citizenship", "shirt_number", "market_value", "overall", "pot",
]
const CAREER_ROLE_ORDER := {
	"GK": 0, "CB": 1, "LB": 2, "RB": 3, "DM": 4, "CM": 5,
	"LM": 6, "RM": 7, "AM": 8, "CF": 9,
}

signal rating_ready(team_id: int)

var error := ""

# One catalog for the whole shell: the screen adapters (team select, hub, squad,
# network) all read the same read-only database, and every open re-opened it and
# re-scanned countries/leagues/teams. The instance caches those per query below.
static var _shared: TeamCatalog = null

var _reader: SqliteReader
var _loaded := false
var _loaded_root := ""
var _loaded_db_path := ""
var _loaded_patch_revision := -1
var _has_team_sort_order := false
var _countries: Array = []
var _countries_loaded := false
var _country_rows := {}
var _leagues_by_country := {}
var _league_rows := {}
var _teams_by_league := {}
var _team_rows := {}
var _team_tactics := {}
var _career_club_rows := {}
var _sql: RefCounted
var _names_ready := false
var _national_league_id := ""
var _national_league_loaded := false
var _ratings := {}
var _squads := {}
var _fieldable := {}
var _player_counts := {}
var _eligibility := {}
var _eligibility_loaded := false
var _career_leagues: Array = []
var _career_leagues_loaded := false
var _career_clubs: Array = []
var _career_clubs_loaded := false
var _career_clubs_job: CareerJob

# Team select asks for the current league's ratings on a worker: the players
# index walk behind one rating costs 8-19 ms, which a keypress used to wait for.
# The worker gets its own catalog (own reader: the shared one is not thread-safe)
# and its results land in the same _ratings cache load_team_rating reads.
var _rating_thread: Thread = null
var _rating_job: TeamCatalog = null
var _rating_job_ids: Array = []
var _rating_wanted: Array = []
var _rating_wanted_root := ""
var _rating_cancel := false


func load_data_root(root: String = "") -> bool:
	var data_root := resolve_data_root(root)
	PatchRegistry.ensure_manifest_ready()
	var paths := PatchRegistry.active_database_paths(data_root)
	var db_path := str(paths.get("sqlite", ""))
	var rev := PatchRegistry.revision()
	if _loaded and data_root == _loaded_root and db_path == _loaded_db_path and rev == _loaded_patch_revision:
		return true
	close()
	_reset()
	if not FileAccess.file_exists(db_path):
		error = ("Team database not found at %s. " \
			+ "Set GPF_DATA_ROOT to the GameplayFootball data folder.") % db_path
		return false

	var reader := SqliteReader.new()
	if not reader.open(db_path):
		error = "Team database could not be read: %s (%s)." % [db_path, reader.error]
		return false
	for table_name in ["countries", "leagues", "teams", "players"]:
		if not reader.has_table(table_name):
			error = "Team database could not be read: %s (missing table %s)." % [
				db_path, table_name,
			]
			reader.close()
			return false
	var leagues := reader.select_all("leagues", PackedStringArray(["id"]))
	if not reader.error.is_empty():
		error = "Team database could not be read: %s (%s)." % [db_path, reader.error]
		reader.close()
		return false
	if leagues.is_empty():
		error = "Team database has no leagues or teams: %s." % db_path
		reader.close()
		return false

	_reader = reader
	_loaded = true
	_loaded_root = data_root
	_loaded_db_path = db_path
	_loaded_patch_revision = rev
	_has_team_sort_order = reader.has_column("teams", "sort_order")
	_load_eligibility(str(paths.get("eligibility", "")))
	return true


func reload_patches() -> bool:
	var prev_root := _loaded_root
	close()
	_reset()
	if not prev_root.is_empty():
		return load_data_root(prev_root)
	return true


static func shared() -> TeamCatalog:
	if _shared == null:
		_shared = TeamCatalog.new()
	return _shared


static func close_shared() -> void:
	if _shared != null:
		_shared.close()
		_shared = null


func is_loaded() -> bool:
	return _loaded


func close() -> void:
	prefetch_wait()
	if _career_clubs_job != null:
		_career_clubs_job.take()
		_career_clubs_job = null
	if _sql != null:
		_sql.call("close")
		_sql = null
	_names_ready = false
	if _reader != null:
		_reader.close()
		_reader = null
	_loaded = false


func resolve_data_root(root: String = "") -> String:
	var resolved := root
	if resolved.is_empty():
		var environment := OS.get_environment("GPF_DATA_ROOT")
		resolved = environment if not environment.is_empty() else DEFAULT_DATA_ROOT
	# The C++ runtime uses std::filesystem, so hand it a real path.
	if resolved.begins_with("res://"):
		if OS.has_feature("standalone"):
			resolved = OS.get_executable_path().get_base_dir().path_join(resolved.substr(6))
		else:
			resolved = ProjectSettings.globalize_path(resolved)
	return resolved


func database_path(root: String = "") -> String:
	return str(PatchRegistry.active_database_paths(resolve_data_root(root)).get("sqlite", ""))


func countries() -> Array:
	if _countries_loaded:
		return _countries
	var reader := _require_reader("countries")
	if reader == null:
		return []
	var country_rows := reader.select_all("countries", PackedStringArray(COUNTRY_COLUMNS))
	if not _query_ok("countries"):
		return []
	var league_rows := reader.select_all("leagues", PackedStringArray(["country_id"]))
	if not _query_ok("leagues"):
		return []
	var with_leagues := {}
	for row in league_rows:
		var country_id := _int(row.get("country_id"))
		if country_id > 0:
			with_leagues[country_id] = true
	for row in country_rows:
		var id := _int(row.get("id"))
		var entry := {
			"id": id,
			"name": _text(row.get("name")),
			"tm_id": str(id),
		}
		_country_rows[id] = entry
		if with_leagues.has(id):
			_countries.append(entry)
	_countries.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		return str(a.get("name", "")) < str(b.get("name", "")))
	_countries_loaded = true
	return _countries


func leagues_for_country(country_id: int) -> Array:
	if _leagues_by_country.has(country_id):
		return _leagues_by_country[country_id]
	var reader := _require_reader("leagues")
	if reader == null:
		return []
	var rows := reader.select_indexed("leagues", "country_id", country_id,
		PackedStringArray(LEAGUE_COLUMNS))
	if not _query_ok("leagues"):
		return []
	var result: Array = []
	for row in rows:
		var league := _league_from_row(row)
		_league_rows[str(league["id"])] = league
		result.append(league)
	result.sort_custom(_compare_leagues)
	_leagues_by_country[country_id] = result
	return result


func teams_for_league(league_id: String) -> Array:
	if _teams_by_league.has(league_id):
		return _teams_by_league[league_id]
	var reader := _require_reader("teams")
	if reader == null:
		return []
	var rows := reader.select_indexed("teams", "league_id", league_id,
		_team_columns())
	if not _query_ok("teams"):
		return []
	# A team that cannot field eleven players must never appear in the picker.
	# The generated eligibility file mirrors the original SQL count (see
	# tools/build_team_eligibility.py); without it, small leagues probe the
	# players index per team and large ones pay for one whole-index count pass.
	var national := _is_national_league_id(league_id)
	var cache_key := "national" if national else "club"
	var eligibility_set: Dictionary = _eligibility.get(cache_key, {})
	var use_eligibility := _eligibility_loaded
	var column := "nationalteam_id" if national else "team_id"
	var counts := {}
	var use_counts := not use_eligibility and rows.size() > FAST_FILTER_LIMIT
	if use_counts:
		if not _player_counts.has(cache_key):
			_player_counts[cache_key] = _require_reader("players").count_index_values(
				"players", column)
		counts = _player_counts[cache_key]
	var result: Array = []
	for row in rows:
		var team := _team_from_row(row)
		var team_id := int(team["id"])
		_team_rows[team_id] = team
		var fieldable := false
		if use_eligibility:
			fieldable = eligibility_set.has(team_id)
			_fieldable[team_id] = fieldable
		elif use_counts:
			fieldable = int(counts.get(team_id, 0)) >= MIN_MATCH_PLAYERS
			_fieldable[team_id] = fieldable
		else:
			fieldable = can_field_eleven(team_id)
		if fieldable:
			result.append(team)
	result.sort_custom(_compare_teams)
	_teams_by_league[league_id] = result
	return result


func all_teams_for_league(league_id: String) -> Array:
	# Career schedules need every club, including one that is temporarily
	# unable to field eleven players (the match picker filters those out).
	if not _loaded:
		_require_reader("teams")
		return []
	var rows: Array = []
	var team_cols := _team_columns()
	var db := sql_query()
	if db != null:
		rows = db.call("select",
			"SELECT %s FROM teams WHERE league_id = ?" % ", ".join(team_cols),
			[league_id])
	else:
		var reader := _require_reader("teams")
		if reader == null:
			return []
		rows = reader.select_indexed("teams", "league_id", league_id,
			team_cols)
		if not _query_ok("teams"):
			return []
	var result: Array = []
	for row in rows:
		var team := _team_from_row(row as Dictionary)
		_team_rows[int(team["id"])] = team
		result.append(team)
	result.sort_custom(_compare_teams)
	return result


func career_squad(team_id: int, with_stats := false) -> Array:
	var reader := _require_reader("players")
	if reader == null:
		return []
	var columns := CAREER_PLAYER_COLUMNS.duplicate()
	if with_stats:
		columns.append("stats")
	var rows := reader.select_indexed("players", "team_id", team_id,
		PackedStringArray(columns))
	if not _query_ok("players"):
		return []
	var players: Array = []
	for row in rows:
		players.append(_career_player_from_row(row, with_stats))
	players.sort_custom(_compare_career_squad_players)
	return players


func _compare_career_squad_players(a: Dictionary, b: Dictionary) -> bool:
	var role_a := int(CAREER_ROLE_ORDER.get(str(a.get("role", "")), 99))
	var role_b := int(CAREER_ROLE_ORDER.get(str(b.get("role", "")), 99))
	if role_a != role_b:
		return role_a < role_b
	if not is_equal_approx(float(a.get("overall", 0.0)),
			float(b.get("overall", 0.0))):
		return float(a.get("overall", 0.0)) > float(b.get("overall", 0.0))
	if str(a.get("name", "")) != str(b.get("name", "")):
		return str(a.get("name", "")) < str(b.get("name", ""))
	return int(a.get("id", 0)) < int(b.get("id", 0))


func _sql_placeholders(count: int) -> String:
	var parts := PackedStringArray()
	parts.resize(count)
	for i in count:
		parts[i] = "?"
	return ", ".join(parts)


func career_player_briefs(player_ids: Array) -> Dictionary:
	# Batch lookup of {id, name, role} without any persistent RAM cache.
	var ids: Array[int] = []
	var seen := {}
	for raw_id in player_ids:
		var key := str(raw_id)
		if not key.is_valid_int():
			continue
		var pid := int(key)
		if pid <= 0 or seen.has(pid):
			continue
		seen[pid] = true
		ids.append(pid)
	if ids.is_empty():
		return {}
	var out := {}
	var db := sql_query()
	if db == null:
		for pid in ids:
			var player := career_player(pid, false)
			if not player.is_empty():
				var k := str(pid)
				out[k] = {
					"id": k,
					"name": str(player.get("name", "")),
					"role": str(player.get("role", "")),
				}
		return out
	var offset := 0
	while offset < ids.size():
		var chunk := ids.slice(offset, mini(offset + SQL_IN_CHUNK, ids.size()))
		offset += SQL_IN_CHUNK
		var rows: Array = db.call("select",
			"SELECT id, name, role, career_role FROM players WHERE id IN (%s)"
				% _sql_placeholders(chunk.size()), chunk)
		for raw_row in rows:
			var row := raw_row as Dictionary
			var k := str(_int(row.get("id")))
			var role := _text(row.get("career_role"))
			if role.is_empty():
				role = _text(row.get("role"))
			var entry := {
				"id": k,
				"name": _text(row.get("name")),
				"role": role,
			}
			_apply_player_overlay(entry)
			out[k] = entry
	return out


func career_squads_batch(team_ids: Array, with_stats := false) -> Dictionary:
	# Batch equivalent of career_squad() without any persistent RAM cache.
	var ids: Array[int] = []
	var seen := {}
	var out := {}
	for raw_id in team_ids:
		var key := str(raw_id)
		if not key.is_valid_int():
			continue
		var cid := int(key)
		if cid <= 0 or seen.has(cid):
			continue
		seen[cid] = true
		ids.append(cid)
		out[str(cid)] = []
	if ids.is_empty():
		return out
	var db := sql_query()
	if db == null:
		for cid in ids:
			out[str(cid)] = career_squad(cid, with_stats)
		return out
	var columns := CAREER_PLAYER_COLUMNS.duplicate()
	if with_stats:
		columns.append("stats")
	var col_sql := ", ".join(PackedStringArray(columns))
	var offset := 0
	while offset < ids.size():
		var chunk := ids.slice(offset, mini(offset + SQL_IN_CHUNK, ids.size()))
		offset += SQL_IN_CHUNK
		var rows: Array = db.call("select",
			"SELECT %s FROM players WHERE team_id IN (%s)"
				% [col_sql, _sql_placeholders(chunk.size())], chunk)
		for raw_row in rows:
			var player := _career_player_from_row(raw_row as Dictionary, with_stats)
			var cid_str := str(player.get("team_id", ""))
			if out.has(cid_str):
				(out[cid_str] as Array).append(player)
	for cid in ids:
		(out[str(cid)] as Array).sort_custom(_compare_career_squad_players)
	return out


func batch_club_strengths(club_ids: Array = []) -> Dictionary:
	# Matches TeamCatalog.load_team_rating(id)["average"] (top-11 base_stat * 100)
	# for club teams (team_id > 0) in one native SQLite pass, without caching.
	var ids: Array[int] = []
	var filtered := not club_ids.is_empty()
	if filtered:
		var seen := {}
		for raw_id in club_ids:
			var key := str(raw_id)
			if not key.is_valid_int():
				continue
			var cid := int(key)
			if cid <= 0 or seen.has(cid):
				continue
			seen[cid] = true
			ids.append(cid)
		if ids.is_empty():
			return {}
	var out := {}
	var db := sql_query()
	if db == null:
		var fallback_ids: Array[int] = ids
		if not filtered:
			fallback_ids = []
			for club in career_clubs():
				var cid := int((club as Dictionary).get("id", 0))
				if cid > 0:
					fallback_ids.append(cid)
		for cid in fallback_ids:
			var rating := load_team_rating(cid)
			if rating.has("average"):
				out[str(cid)] = float(rating["average"])
		return out
	var base_cte := (
		"WITH ranked AS ("
		+ " SELECT team_id,"
		+ " CASE WHEN COALESCE(base_stat, 0.0) > 0.0 THEN COALESCE(base_stat, 0.0) * 100.0 ELSE 0.0 END AS ovr,"
		+ " ROW_NUMBER() OVER ("
		+ " PARTITION BY team_id"
		+ " ORDER BY (CASE WHEN COALESCE(base_stat, 0.0) > 0.0 THEN COALESCE(base_stat, 0.0) * 100.0 ELSE 0.0 END) DESC, id ASC"
		+ " ) AS rn"
		+ " FROM players WHERE team_id > 0"
	)
	var tail_sql := ") SELECT team_id, AVG(ovr) AS average FROM ranked WHERE rn <= 11 GROUP BY team_id"
	if not filtered:
		var rows: Array = db.call("select", base_cte + tail_sql, [])
		for raw_row in rows:
			var row := raw_row as Dictionary
			out[str(_int(row.get("team_id")))] = _float(row.get("average"))
		return out
	var offset := 0
	while offset < ids.size():
		var chunk := ids.slice(offset, mini(offset + SQL_IN_CHUNK, ids.size()))
		offset += SQL_IN_CHUNK
		var sql := "%s AND team_id IN (%s)%s" % [base_cte, _sql_placeholders(chunk.size()), tail_sql]
		var rows: Array = db.call("select", sql, chunk)
		for raw_row in rows:
			var row := raw_row as Dictionary
			out[str(_int(row.get("team_id")))] = _float(row.get("average"))
	return out


func career_player(player_id: int, with_stats := true) -> Dictionary:
	# One player by transfermarkt id, in the same shape as career_squad rows.
	var reader := _require_reader("players")
	if reader == null or player_id <= 0:
		return {}
	var columns := CAREER_PLAYER_COLUMNS.duplicate()
	if with_stats:
		columns.append("stats")
	var rows := reader.select_indexed("players", "id", player_id,
		PackedStringArray(columns))
	if not _query_ok("players") or rows.is_empty():
		return {}
	return _career_player_from_row(rows[0], with_stats)


func career_players_by_ids(player_ids: Array, with_stats := true) -> Array:
	var players: Array = []
	for raw_id in player_ids:
		var player_id := str(raw_id)
		if not player_id.is_valid_int():
			continue
		var player := career_player(int(player_id), with_stats)
		if not player.is_empty():
			players.append(player)
	return players


func career_player_facts(player_ids: Array, today: String) -> Dictionary:
	# The sort keys of a whole feed in one statement: role, age and height. The
	# history orders by them and must not read a player per row. The age follows
	# the birth date relative to the career date, like the search's own sort.
	var facts := {}
	var ids: Array = []
	for raw_id in player_ids:
		var key := str(raw_id)
		if not key.is_valid_int() or facts.has(int(key)):
			continue
		facts[int(key)] = {"role": "", "age": 0, "height": 0}
		ids.append(int(key))
	if ids.is_empty():
		return facts
	var db := sql_query()
	if db == null:
		return facts
	prepare_sql_names()
	var placeholders := PackedStringArray()
	for _index in ids.size():
		placeholders.append("?")
	var has_bdays := PatchRegistry.has_player_birth_date_overrides()
	var bday_col := "COALESCE(bd.birth_date, p.birth_date)" if has_bdays else "p.birth_date"
	var from_sql := "FROM players p LEFT JOIN temp.of_birth_dates bd ON bd.id = p.id" \
		if has_bdays else "FROM players p"
	var age_expr := "CASE WHEN %s IS NULL OR %s = '' THEN p.age" % [bday_col, bday_col]
	age_expr += " ELSE CAST((julianday(?) - julianday(%s)) / 365.2425 AS INTEGER) END" % bday_col
	var params: Array = [today]
	params.append_array(ids)
	var rows: Array = db.call("select",
		"SELECT p.id AS id, p.career_role AS career_role, p.role AS role,"
		+ " %s AS age, p.height_cm AS height_cm, p.height AS height " % age_expr
		+ from_sql + " WHERE p.id IN (%s)" % ", ".join(placeholders), params)
	for raw_row in rows:
		var row := raw_row as Dictionary
		var role := _text(row.get("career_role"))
		if role.is_empty():
			role = _text(row.get("role"))
		facts[int(row.get("id", 0))] = {
			"role": role,
			"age": _int(row.get("age")),
			"height": _int(row.get("height_cm")) if _int(row.get("height_cm")) > 0 \
				else int(round(_float(row.get("height"), 1.8) * 100.0)),
		}
	return facts


func sql_query() -> RefCounted:
	# Native SQLite connection (GDExtension `SqliteQuery`) for the queries the
	# hand-written reader is too slow for, like the transfer search.
	if _sql != null:
		return _sql
	if not ClassDB.class_exists("SqliteQuery"):
		error = "SQLite bridge is missing: rebuild the GDExtension."
		return null
	_sql = ClassDB.instantiate("SqliteQuery")
	if _sql == null:
		error = "SQLite bridge cannot be created."
		return null
	var db_path := _loaded_db_path if not _loaded_db_path.is_empty() else database_path(_loaded_root)
	if not bool(_sql.call("open", db_path)):
		error = "cannot open the database for SQL: %s" % str(_sql.call("last_error_message"))
		_sql = null
		return null
	_names_ready = false
	return _sql


func prepare_sql_names() -> bool:
	# One sorted lowercase name per player, built once per connection: SQLite's
	# own lower() is ASCII-only, and calling the Unicode one 121k times per page
	# would cost ~0.2 s. Indexed open_football.sqlite ships a permanent `of_names`
	# table; unindexed DBs or active player-name overlays build a TEMP TABLE that
	# shadows main.of_names transparently.
	var db := sql_query()
	if db == null:
		return false
	if _names_ready:
		return true
	PatchRegistry.ensure_players_ready()
	var has_name_ov := PatchRegistry.has_player_name_overrides()
	var has_bday_ov := PatchRegistry.has_player_birth_date_overrides()
	var has_perm := _has_permanent_of_names(db)
	if has_name_ov:
		if not bool(db.call("exec",
				"CREATE TEMP TABLE IF NOT EXISTS of_names(id INTEGER PRIMARY KEY, low TEXT)")):
			return false
		if not bool(db.call("exec", "DELETE FROM temp.of_names")):
			return false
		var copy_sql := "INSERT OR REPLACE INTO temp.of_names(id, low) SELECT id, low FROM main.of_names" \
			if has_perm else "INSERT OR REPLACE INTO temp.of_names(id, low) SELECT id, of_lower(name) FROM players"
		if not bool(db.call("exec", copy_sql)):
			return false
		var name_overrides := PatchRegistry.iter_player_name_overrides()
		if not _upsert_temp_names(db, name_overrides):
			return false
		if not bool(db.call("exec",
				"CREATE INDEX IF NOT EXISTS temp.of_names_low ON of_names(low, CAST(id AS TEXT))")):
			return false
	elif not has_perm:
		if not bool(db.call("exec",
				"CREATE TEMP TABLE IF NOT EXISTS of_names(id INTEGER PRIMARY KEY, low TEXT)")):
			return false
		# OR IGNORE: a retry after a partial build must not fail on duplicate ids.
		if not bool(db.call("exec",
				"INSERT OR IGNORE INTO of_names(id, low) SELECT id, of_lower(name) FROM players")):
			return false
		if not bool(db.call("exec",
				"CREATE INDEX IF NOT EXISTS temp.of_names_low ON of_names(low, CAST(id AS TEXT))")):
			return false
	if has_bday_ov:
		if not bool(db.call("exec",
				"CREATE TEMP TABLE IF NOT EXISTS of_birth_dates(id INTEGER PRIMARY KEY, birth_date TEXT)")):
			return false
		if not bool(db.call("exec", "DELETE FROM temp.of_birth_dates")):
			return false
		var bday_overrides := PatchRegistry.iter_player_birth_date_overrides()
		if not _upsert_temp_birth_dates(db, bday_overrides):
			return false
	_names_ready = true
	return true


func _upsert_temp_names(db: RefCounted, overrides: Dictionary) -> bool:
	if overrides.is_empty():
		return true
	var keys := overrides.keys()
	if not bool(db.call("exec", "BEGIN IMMEDIATE")):
		return false
	var offset := 0
	var total := keys.size()
	while offset < total:
		var count := mini(SQL_OVERLAY_BATCH, total - offset)
		var tuples := PackedStringArray()
		tuples.resize(count)
		var params: Array = []
		params.resize(count * 2)
		for i in count:
			var pid = keys[offset + i]
			tuples[i] = "(?, of_lower(?))"
			params[i * 2] = int(pid)
			params[i * 2 + 1] = str(overrides[pid])
		var sql := "INSERT OR REPLACE INTO temp.of_names(id, low) VALUES " + ", ".join(tuples)
		db.call("select", sql, params)
		if not str(db.call("last_error_message")).is_empty():
			db.call("exec", "ROLLBACK")
			return false
		offset += count
	return bool(db.call("exec", "COMMIT"))


func _upsert_temp_birth_dates(db: RefCounted, overrides: Dictionary) -> bool:
	if overrides.is_empty():
		return true
	var keys := overrides.keys()
	if not bool(db.call("exec", "BEGIN IMMEDIATE")):
		return false
	var offset := 0
	var total := keys.size()
	while offset < total:
		var count := mini(SQL_OVERLAY_BATCH, total - offset)
		var tuples := PackedStringArray()
		tuples.resize(count)
		var params: Array = []
		params.resize(count * 2)
		for i in count:
			var pid = keys[offset + i]
			tuples[i] = "(?, ?)"
			params[i * 2] = int(pid)
			params[i * 2 + 1] = str(overrides[pid])
		var sql := "INSERT OR REPLACE INTO temp.of_birth_dates(id, birth_date) VALUES " + ", ".join(tuples)
		db.call("select", sql, params)
		if not str(db.call("last_error_message")).is_empty():
			db.call("exec", "ROLLBACK")
			return false
		offset += count
	return bool(db.call("exec", "COMMIT"))


func _has_permanent_of_names(db: RefCounted) -> bool:
	var has_table: Array = db.call("select",
		"SELECT 1 AS ok FROM sqlite_master WHERE type='table' AND name='of_names'", [])
	if has_table.is_empty():
		return false
	var has_index: Array = db.call("select",
		"SELECT 1 AS ok FROM sqlite_master WHERE type='index' " \
		+ "AND name IN ('idx_of_names_low', 'of_names_low')", [])
	if has_index.is_empty():
		return false
	var count_ok: Array = db.call("select",
		"SELECT (SELECT COUNT(*) FROM of_names) = (SELECT COUNT(*) FROM players) AS ok", [])
	if count_ok.is_empty():
		return false
	return int((count_ok[0] as Dictionary).get("ok", 0)) == 1



func career_leagues() -> Array:
	if _career_leagues_loaded:
		return _career_leagues
	var reader := _require_reader("leagues")
	if reader == null:
		return []
	countries()
	var rows := reader.select_all("leagues", PackedStringArray(LEAGUE_COLUMNS))
	if not _query_ok("leagues"):
		return []
	for row in rows:
		var row_lid := _text(row.get("id"))
		if _is_national_league_id(row_lid):
			# The unified database adds a synthetic national-team competition;
			# the prototype's career pickers only know real leagues.
			continue
		var league := _league_from_row(row)
		_league_rows[row_lid] = league
		_career_leagues.append(league)
	_career_leagues.sort_custom(_compare_leagues)
	_career_leagues_loaded = true
	return _career_leagues


func career_clubs() -> Array:
	# Every club for the transfer filter pickers, sorted by name. The synthetic
	# national-team competition is not a club league. Cached for the lifetime of
	# the loaded catalog, together with the full club dicts the result items
	# read: a teams walk costs ~0.25 s and used to run on every search open.
	if _career_clubs_loaded:
		return _career_clubs
	if _career_clubs_job != null:
		var warmed = _career_clubs_job.take()
		_career_clubs_job = null
		_take_clubs(warmed)
		if _career_clubs_loaded:
			return _career_clubs
	var reader := _require_reader("clubs")
	if reader == null:
		return []
	var teams := reader.select_all("teams", _team_columns())
	var leagues := reader.select_all("leagues", PackedStringArray(LEAGUE_COLUMNS))
	var countries := reader.select_all("countries", PackedStringArray(COUNTRY_COLUMNS))
	if not _query_ok("teams"):
		return []
	PatchRegistry.ensure_manifest_ready()
	var team_overlays := PatchRegistry.shared()._team_overlays
	var tourn_overrides := PatchRegistry.tournament_overrides()
	_take_clubs(_clubs_from_tables(teams, leagues, countries, national_league_id(),
		team_overlays, tourn_overrides))
	return _career_clubs


func warm_clubs() -> void:
	# The search screen needs every club both as a picker list and as the full
	# dict each result card reads; assemble both on a worker while the player is
	# still on the dashboard instead of one SQL read per new club per page.
	if _career_clubs_loaded or _career_clubs_job != null or not _loaded:
		return
	PatchRegistry.ensure_manifest_ready()
	var database := _loaded_db_path if not _loaded_db_path.is_empty() else database_path(_loaded_root)
	var national := national_league_id()
	var team_overlays := PatchRegistry.shared()._team_overlays
	var tourn_overrides := PatchRegistry.tournament_overrides()
	_career_clubs_job = CareerJob.new()
	_career_clubs_job.start(func() -> Dictionary:
		var reader := SqliteReader.new()
		if not reader.open(database):
			return {}
		var worker_team_cols := _team_columns(reader.has_column("teams", "sort_order"))
		var teams := reader.select_all("teams", worker_team_cols)
		var leagues := reader.select_all("leagues", PackedStringArray(LEAGUE_COLUMNS))
		var countries := reader.select_all("countries", PackedStringArray(COUNTRY_COLUMNS))
		reader.close()
		return _clubs_from_tables(teams, leagues, countries, national,
			team_overlays, tourn_overrides))


func _take_clubs(warmed) -> void:
	if not (warmed is Dictionary) or not (warmed as Dictionary).has("rows"):
		return
	if (warmed.get("clubs", []) as Array).is_empty():
		# A failed read must not be cached as success: the pickers and the market
		# would stay clubless for the whole session.
		return
	_career_club_rows = warmed["rows"]
	_career_clubs = warmed.get("clubs", [])
	_career_clubs_loaded = true


# Runs on the worker too: reads only its arguments.
func _clubs_from_tables(teams: Array, leagues: Array, countries: Array,
		national: String, team_overlays: Dictionary = {},
		tourn_overrides: Dictionary = {}) -> Dictionary:
	var country_names := {}
	for row in countries:
		country_names[str(_int(row.get("id")))] = _text(row.get("name"))
	var league_rows := {}
	for row in leagues:
		var lid := str(row.get("id", ""))
		var ldict := (row as Dictionary).duplicate()
		_apply_league_overlay_with(ldict, tourn_overrides)
		league_rows[lid] = ldict
	var rows := {}
	var clubs: Array = []
	for row in teams:
		var team := _team_from_row_with(row, team_overlays)
		var team_id := int(team.get("id", 0))
		var league_id := str(team.get("league_id", ""))
		var league: Dictionary = league_rows.get(league_id, {})
		var club := _club_from_tables(team, league,
			str(country_names.get(str(team.get("country_id", "")), "")))
		rows[team_id] = club
		if league_id == NATIONAL_LEAGUE_ID or (not national.is_empty() and league_id == national):
			continue
		var logo := str(team.get("career_logo", ""))
		clubs.append({
			"id": str(team_id),
			"name": str(team.get("name", "")),
			"sort_order": int(team.get("sort_order", 0)),
			"league_id": league_id,
			"logo": logo,
			"career_logo": logo,
		})
	clubs.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		var order_a := int(a.get("sort_order", 0))
		var order_b := int(b.get("sort_order", 0))
		if order_a > 0 and order_b > 0 and order_a != order_b:
			return order_a < order_b
		return str(a.get("name", "")) < str(b.get("name", "")))
	return {"rows": rows, "clubs": clubs}


func _club_from_tables(team: Dictionary, league: Dictionary, country_name: String) -> Dictionary:
	return {
		"id": str(team.get("id", "")),
		"tm_id": str(team.get("id", "")),
		"color1": str(team.get("color1", "")),
		"color2": str(team.get("color2", "")),
		"name": str(team.get("name", "")),
		"league_id": str(team.get("league_id", "")),
		"league_name": str(league.get("name", "")),
		"tier": int(league.get("tier", 0)),
		"tier_rank": int(league.get("tier_rank", 0)),
		"tier_name": str(league.get("tier_name", "")),
		"country_id": str(team.get("country_id", "")),
		"country_name": country_name,
		"logo": str(team.get("logo_url", "")),
		"career_logo": str(team.get("career_logo", "")),
		"colors": _json_array(team.get("colors")),
		"stadium": {
			"name": str(team.get("stadium_name", "")),
			"seats": int(team.get("stadium_seats", 0)),
		},
		"founded_on": str(team.get("founded_on", "")),
	}


func career_club(team_id: int) -> Dictionary:
	# The search results build one item per card, and every card asks for its
	# club: the assembled dict is cached so a page costs lookups, not SQL.
	if _career_clubs_job != null and _career_clubs_job.done():
		_take_clubs(_career_clubs_job.take())
		_career_clubs_job = null
	if _career_club_rows.has(team_id):
		return _career_club_rows[team_id]
	var team := team_by_id(team_id)
	if team.is_empty():
		return {}
	var league := league_by_id(str(team.get("league_id", "")))
	var country := country_by_id(int(team.get("country_id", 0)))
	var club := _club_from_tables(team, league, str(country.get("name", "")))
	_career_club_rows[team_id] = club
	return club


func country_by_id(country_id: int) -> Dictionary:
	if _country_rows.has(country_id):
		return _country_rows[country_id]
	var db := sql_query()
	if db != null:
		var sql_rows: Array = db.call("select",
			"SELECT %s FROM countries WHERE id = ? LIMIT 1" % ", ".join(COUNTRY_COLUMNS), [country_id])
		if not sql_rows.is_empty():
			var row := sql_rows[0] as Dictionary
			var sql_country := {
				"id": _int(row.get("id")),
				"name": _text(row.get("name")),
				"tm_id": str(_int(row.get("id"))),
			}
			_country_rows[int(sql_country["id"])] = sql_country
			return sql_country
		return {}
	var reader := _require_reader("countries")
	if reader == null:
		return {}
	var rows := reader.select_indexed("countries", "id", country_id,
		PackedStringArray(COUNTRY_COLUMNS))
	if not _query_ok("countries") or rows.is_empty():
		return {}
	var country := {
		"id": _int(rows[0].get("id")),
		"name": _text(rows[0].get("name")),
		"tm_id": str(_int(rows[0].get("id"))),
	}
	_country_rows[int(country["id"])] = country
	return country


func national_league_id() -> String:
	if _national_league_loaded:
		return _national_league_id
	var reader := _require_reader("leagues")
	if reader == null:
		return ""
	var rows := reader.select_indexed("leagues", "id", NATIONAL_LEAGUE_ID,
		PackedStringArray(["id"]))
	if not _query_ok("leagues"):
		return ""
	if rows.is_empty():
		rows = reader.select_any("leagues", [{"column": "name", "value": NATIONAL_LEAGUE_NAME}],
			PackedStringArray(["id"]))
		if not _query_ok("leagues") or rows.is_empty():
			_national_league_loaded = true
			_national_league_id = ""
			return _national_league_id
	_national_league_loaded = true
	_national_league_id = _text(rows[0].get("id"))
	return _national_league_id


func _is_national_league_id(league_id: String) -> bool:
	if league_id == NATIONAL_LEAGUE_ID:
		return true
	var nat_id := national_league_id()
	return not nat_id.is_empty() and league_id == nat_id


func team_by_id(team_id: int) -> Dictionary:
	if _team_rows.has(team_id):
		return _team_rows[team_id]
	var team_cols := _team_columns()
	var db := sql_query()
	if db != null:
		var sql_rows: Array = db.call("select",
			"SELECT %s FROM teams WHERE id = ? LIMIT 1" % ", ".join(team_cols), [team_id])
		if not sql_rows.is_empty():
			var sql_team := _team_from_row(sql_rows[0] as Dictionary)
			_team_rows[team_id] = sql_team
			return sql_team
		return {}
	var reader := _require_reader("teams")
	if reader == null:
		return {}
	var rows := reader.select_indexed("teams", "id", team_id,
		team_cols)
	if not _query_ok("teams") or rows.is_empty():
		return {}
	var team := _team_from_row(rows[0])
	_team_rows[team_id] = team
	return team


func load_team_tactics(team_id: int) -> Dictionary:
	if team_id <= 0:
		return {}
	if _team_tactics.has(team_id):
		return (_team_tactics[team_id] as Dictionary).duplicate(true)
	const COLS := [
		"shortname", "formation_xml", "formation_factory_xml",
		"tactics_xml", "tactics_factory_xml",
	]
	var row: Dictionary = {}
	var db := sql_query()
	if db != null:
		var sql_rows: Array = db.call("select",
			"SELECT %s FROM teams WHERE id = ? LIMIT 1" % ", ".join(COLS), [team_id])
		if not sql_rows.is_empty():
			row = sql_rows[0] as Dictionary
	else:
		var reader := _require_reader("teams")
		if reader == null:
			return {}
		var rows := reader.select_indexed("teams", "id", team_id, PackedStringArray(COLS))
		if not _query_ok("teams") or rows.is_empty():
			return {}
		row = rows[0]
	if row.is_empty():
		return {}
	var result := {
		"formation_xml": _text(row.get("formation_xml")),
		"formation_factory_xml": _text(row.get("formation_factory_xml")),
		"tactics_xml": _text(row.get("tactics_xml")),
		"tactics_factory_xml": _text(row.get("tactics_factory_xml")),
		"short_name": _text(row.get("shortname")),
	}
	_team_tactics[team_id] = result
	return result.duplicate(true)


func load_match_players_by_ids(ids: Array[int]) -> Dictionary:
	const COLS := [
		"id", "skincolor", "hairstyle", "haircolor", "height", "strong_foot",
		"base_stat", "age", "profile_xml", "firstname", "lastname",
	]
	var clean_ids: Array[int] = []
	var seen := {}
	for raw_id in ids:
		var pid := int(raw_id)
		if pid <= 0 or seen.has(pid):
			continue
		seen[pid] = true
		clean_ids.append(pid)
	if clean_ids.is_empty():
		return {}
	var out := {}
	var db := sql_query()
	if db != null:
		var col_sql := ", ".join(PackedStringArray(COLS))
		var offset := 0
		while offset < clean_ids.size():
			var chunk := clean_ids.slice(offset, mini(offset + SQL_IN_CHUNK, clean_ids.size()))
			offset += SQL_IN_CHUNK
			var rows: Array = db.call("select",
				"SELECT %s FROM players WHERE id IN (%s)" % [col_sql, _sql_placeholders(chunk.size())],
				chunk)
			for raw_row in rows:
				var row := raw_row as Dictionary
				var pid := _int(row.get("id"))
				if pid > 0:
					out[pid] = _match_player_hydration_from_row(row)
		return out
	var reader := _require_reader("players")
	if reader == null:
		return {}
	var packed := PackedStringArray(COLS)
	for pid in clean_ids:
		var rows := reader.select_indexed("players", "id", pid, packed)
		if not _query_ok("players") or rows.is_empty():
			continue
		out[pid] = _match_player_hydration_from_row(rows[0])
	return out


func _match_player_hydration_from_row(row: Dictionary) -> Dictionary:
	return {
		"skin_color": _int(row.get("skincolor"), 1),
		"hair_style": _text(row.get("hairstyle")),
		"hair_color": _text(row.get("haircolor")),
		"height_m": _float(row.get("height"), 1.8),
		"strong_foot": _int(row.get("strong_foot"), 0),
		"base_stat": _float(row.get("base_stat"), 0.0),
		"age": _int(row.get("age"), 25),
		"profile_xml": _text(row.get("profile_xml")),
		"firstname": _text(row.get("firstname")),
		"lastname": _text(row.get("lastname")),
	}


func league_by_id(league_id: String) -> Dictionary:
	if _league_rows.has(league_id):
		return _league_rows[league_id]
	var db := sql_query()
	if db != null:
		var sql_rows: Array = db.call("select",
			"SELECT %s FROM leagues WHERE id = ? LIMIT 1" % ", ".join(LEAGUE_COLUMNS), [league_id])
		if not sql_rows.is_empty():
			var sql_league := _league_from_row(sql_rows[0] as Dictionary)
			_league_rows[league_id] = sql_league
			return sql_league
		return {}
	var reader := _require_reader("leagues")
	if reader == null:
		return {}
	var rows := reader.select_indexed("leagues", "id", league_id,
		PackedStringArray(LEAGUE_COLUMNS))
	if not _query_ok("leagues") or rows.is_empty():
		return {}
	var league := _league_from_row(rows[0])
	_league_rows[league_id] = league
	return league


func read_manifest_coverage(root: String = "") -> Dictionary:
	var path := str(PatchRegistry.active_database_paths(resolve_data_root(root)).get("manifest", ""))
	if path.is_empty() or not FileAccess.file_exists(path):
		return {}
	var text := FileAccess.get_file_as_string(path)
	var data = JSON.parse_string(text)
	if typeof(data) != TYPE_DICTIONARY:
		return {}
	var coverage = data.get("coverage", {})
	if typeof(coverage) != TYPE_DICTIONARY:
		return {}
	return coverage


func load_squad(team_id: int) -> Dictionary:
	error = ""
	if _squads.has(team_id):
		# Callers (lineup models) mutate the rows they get, so hand out a copy.
		return (_squads[team_id] as Dictionary).duplicate(true)
	var team := team_by_id(team_id)
	if team.is_empty():
		if error.is_empty():
			error = "Unknown team id %d; load the catalog first." % team_id
		return {}

	var reader := _require_reader("players")
	if reader == null:
		return {}
	var league_id := str(team.get("league_id", ""))
	var league := league_by_id(league_id)
	var national := _is_national_league_id(league_id)

	var team_rows := reader.select_indexed("teams", "id", team_id,
		PackedStringArray(["id", "name", "league_id", "country_id", "shortname", "color1", "color2",
			"colors", "logo_url", "career_logo", "kit_url", "stadium_name",
			"formation_xml", "formation_factory_xml",
			"tactics_xml", "tactics_factory_xml"]))
	if not _query_ok("teams") or team_rows.is_empty():
		return {}
	var team_row: Dictionary = team_rows[0]
	team_row["colors"] = _json_array(team_row.get("colors"))
	_apply_team_overlay(team_row)
	var formation := Formation.parse_and_normalize(str(team_row.get("formation_xml", "")))

	var club_rows := reader.select_indexed("players", "team_id", team_id,
		PackedStringArray(SQUAD_PLAYER_COLUMNS))
	if not _query_ok("players"):
		return {}
	var national_rows := reader.select_indexed("players", "nationalteam_id", team_id,
		PackedStringArray(SQUAD_PLAYER_COLUMNS))
	if not _query_ok("players"):
		return {}

	var player_rows: Array = []
	var seen := {}
	for row in club_rows + national_rows:
		var player_id := _int(row.get("id"))
		if seen.has(player_id):
			continue
		seen[player_id] = true
		player_rows.append(row)

	var order_column := "nationalteamformationorder" if national else "formationorder"
	player_rows.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		var order_a := _int(a.get(order_column))
		var order_b := _int(b.get(order_column))
		if order_a != order_b:
			return order_a < order_b
		return _int(a.get("id")) < _int(b.get("id")))

	var players: Array[Dictionary] = []
	for row in player_rows:
		players.append(_player_from_row(row, order_column))

	var squad := {
		"team": team_row,
		"league": league,
		"national": national,
		"formation": formation,
		"players": players,
		"lineup": players.slice(0, Formation.SLOT_COUNT),
	}
	_squads[team_id] = squad.duplicate(true)
	return squad


func load_team_rating(team_id: int) -> Dictionary:
	if _ratings.has(team_id):
		return _ratings[team_id]
	var team := team_by_id(team_id)
	if team.is_empty():
		return {}
	var national := _is_national_league_id(str(team.get("league_id", "")))
	var reader := _require_reader("players")
	if reader == null:
		return {}
	var column := "nationalteam_id" if national else "team_id"
	var rows := reader.select_indexed("players", column, team_id,
		PackedStringArray(["role", "base_stat"]))
	if not _query_ok("players"):
		return {}
	var players: Array[Dictionary] = []
	for row in rows:
		players.append({
			"role": _text(row.get("role")),
			"base_stat": _float(row.get("base_stat")),
		})
	var rating := TeamRatings.from_players(players)
	_ratings[team_id] = rating
	return rating


func cached_team_rating(team_id: int) -> Dictionary:
	return _ratings.get(team_id, {})


# Computes the ratings of a league on a worker; rating_ready fires per team once
# the results are merged on the main thread. A request while a batch runs becomes
# the next batch, so the league the player just opened wins. The calling catalog
# must stay alive until prefetch_wait(): the worker calls back into it.
func prefetch_ratings(team_ids: Array, root: String = "") -> void:
	_rating_wanted_root = root
	_rating_wanted = []
	for raw_id in team_ids:
		var team_id := int(raw_id)
		if team_id > 0 and not _ratings.has(team_id) and not _rating_wanted.has(team_id):
			_rating_wanted.append(team_id)
	if _rating_thread == null:
		_start_rating_worker()


# Main-thread teardown: finish and merge a running prefetch instead of waiting
# for the whole league.
func prefetch_wait() -> void:
	_rating_cancel = true
	_rating_wanted = []
	_publish_ratings()
	_rating_cancel = false


func _start_rating_worker() -> void:
	var ids: Array = []
	for team_id in _rating_wanted:
		if not _ratings.has(team_id):
			ids.append(team_id)
	_rating_wanted = []
	if ids.is_empty():
		return
	PatchRegistry.ensure_manifest_ready()
	_rating_job = TeamCatalog.new()
	_rating_job_ids = ids
	_rating_thread = Thread.new()
	_rating_thread.start(_rating_worker.bind(_rating_job, ids, _rating_wanted_root,
		Callable(self, "_publish_ratings")))


func _rating_worker(job: TeamCatalog, ids: Array, root: String, done: Callable) -> void:
	# Opening the database validates the file, so that stays on the worker too.
	if job.load_data_root(root):
		for team_id in ids:
			if _rating_cancel:
				break
			job.load_team_rating(team_id)
	done.call_deferred()


func _publish_ratings() -> void:
	if _rating_thread != null:
		_rating_thread.wait_to_finish()
		_rating_thread = null
	var job := _rating_job
	_rating_job = null
	var ids := _rating_job_ids
	_rating_job_ids = []
	# Ratings computed for a different data root, database or patch revision belong to another state.
	if job != null and job._loaded_root == _loaded_root \
			and job._loaded_db_path == _loaded_db_path \
			and job._loaded_patch_revision == _loaded_patch_revision:
		for team_id in ids:
			if not _ratings.has(team_id) and job._ratings.has(team_id):
				_ratings[team_id] = job._ratings[team_id]
	if not _rating_wanted.is_empty():
		_start_rating_worker()
	for team_id in ids:
		if _ratings.has(team_id):
			rating_ready.emit(team_id)


func can_field_eleven(team_id: int) -> bool:
	if _fieldable.has(team_id):
		return bool(_fieldable[team_id])
	var team := team_by_id(team_id)
	if team.is_empty():
		return false
	var national := _is_national_league_id(str(team.get("league_id", "")))
	var result := false
	if _eligibility_loaded:
		var key := "national" if national else "club"
		result = bool((_eligibility.get(key, {}) as Dictionary).has(team_id))
	else:
		var reader := _require_reader("players")
		if reader == null:
			return false
		var column := "nationalteam_id" if national else "team_id"
		var count := reader.count_indexed("players", column, team_id)
		result = count < 0 or count >= MIN_MATCH_PLAYERS
	_fieldable[team_id] = result
	return result


func _player_from_row(row: Dictionary, order_column: String) -> Dictionary:
	var first_name := _text(row.get("firstname"))
	var last_name := _text(row.get("lastname"))
	var age := float(_int(row.get("age")))
	var base_stat := _float(row.get("base_stat"))
	var stats := PlayerStats.calculate_profile(_text(row.get("profile_xml")), base_stat, age)
	var player := {
		"id": _int(row.get("id")),
		"firstname": first_name,
		"lastname": last_name,
		"name": ("%s %s" % [first_name, last_name]).strip_edges(),
		"role": _text(row.get("role")),
		"age": int(age),
		"base_stat": base_stat,
		"formation_order": _int(row.get(order_column)),
		"stats": stats,
		"average": PlayerStats.average(stats),
		"skin_color": _int(row.get("skincolor"), 1),
		"hair_style": _text(row.get("hairstyle")),
		"hair_color": _text(row.get("haircolor")),
		"height": _float(row.get("height"), 1.8),
		"strong_foot": _int(row.get("strong_foot"), 0),
		"tm_id": _int(row.get("id"), 0),
	}
	return _apply_player_overlay(player)


func _career_player_from_row(row: Dictionary, with_stats := false) -> Dictionary:
	var first_name := _text(row.get("firstname"))
	var last_name := _text(row.get("lastname"))
	var player := {
		"id": str(_int(row.get("id"))),
		"team_id": str(_int(row.get("team_id"))),
		"firstname": first_name,
		"lastname": last_name,
		"name": _text(row.get("name")),
		"birth_date": _text(row.get("birth_date")),
		"age": _int(row.get("age")),
		"role": _text(row.get("career_role")) if not _text(
			row.get("career_role")).is_empty() else _text(row.get("role")),
		"position": _text(row.get("position")),
		"position_other": _json_array(row.get("position_other")),
		"height": _int(row.get("height_cm")) if _int(row.get("height_cm")) > 0 \
			else int(round(_float(row.get("height"), 1.8) * 100.0)),
		"weight": _int(row.get("weight")),
		"foot": _text(row.get("foot")),
		"weak_foot": _int(row.get("weak_foot")),
		"skill_moves": _int(row.get("skill_moves")),
		"citizenship": _json_array(row.get("citizenship")),
		"shirt_number": _int(row.get("shirt_number"), -1),
		"market_value": _int(row.get("market_value")),
		"overall": _float(row.get("overall")),
		"pot": _float(row.get("pot")),
	}
	if with_stats:
		player["stats"] = _json_dict(row.get("stats"))
	return _apply_player_overlay(player)


func _league_from_row(row: Dictionary) -> Dictionary:
	var country_id := _int(row.get("country_id"))
	var league := {
		"id": _text(row.get("id")),
		"legacy_id": _int(row.get("legacy_id")),
		"name": _text(row.get("name")),
		"country_id": country_id,
		"country": _text(_country_rows.get(country_id, {}).get("name", "")),
		"tier": _int(row.get("tier")),
		"tier_rank": _int(row.get("tier_rank")),
		"tier_name": _text(row.get("tier_name")),
		"logo_url": _text(row.get("logo_url")),
	}
	return _apply_league_overlay(league)


func _team_columns(with_sort: bool = _has_team_sort_order) -> PackedStringArray:
	var cols := PackedStringArray(TEAM_COLUMNS)
	if with_sort:
		cols.append("sort_order")
	return cols


func _team_from_row(row: Dictionary) -> Dictionary:
	var team_id := _int(row.get("id"))
	var league_id := _text(row.get("league_id"))
	var career_logo := _text(row.get("career_logo"))
	if career_logo.is_empty() and team_id > 0 and not _is_national_league_id(league_id):
		career_logo = "raster/teams_emblems/%d.png" % team_id
	var team := {
		"id": team_id,
		"league_id": league_id,
		"country_id": _int(row.get("country_id")),
		"name": _text(row.get("name")),
		"shortname": _text(row.get("shortname")),
		"color1": _text(row.get("color1")),
		"color2": _text(row.get("color2")),
		"colors": _json_array(row.get("colors")),
		"logo_url": _text(row.get("logo_url")),
		"career_logo": career_logo,
		"kit_url": _text(row.get("kit_url")),
		"stadium_name": _text(row.get("stadium_name")),
		"stadium_seats": _int(row.get("stadium_seats")),
		"founded_on": _text(row.get("founded_on")),
		"sort_order": _int(row.get("sort_order"), 0),
		"tm_id": str(team_id),
	}
	return _apply_team_overlay(team)


func _team_from_row_with(row: Dictionary, team_overlays: Dictionary) -> Dictionary:
	var team_id := _int(row.get("id"))
	var league_id := _text(row.get("league_id"))
	var career_logo := _text(row.get("career_logo"))
	if career_logo.is_empty() and team_id > 0 and not _is_national_league_id(league_id):
		career_logo = "raster/teams_emblems/%d.png" % team_id
	var team := {
		"id": team_id,
		"league_id": league_id,
		"country_id": _int(row.get("country_id")),
		"name": _text(row.get("name")),
		"shortname": _text(row.get("shortname")),
		"color1": _text(row.get("color1")),
		"color2": _text(row.get("color2")),
		"colors": _json_array(row.get("colors")),
		"logo_url": _text(row.get("logo_url")),
		"career_logo": career_logo,
		"kit_url": _text(row.get("kit_url")),
		"stadium_name": _text(row.get("stadium_name")),
		"stadium_seats": _int(row.get("stadium_seats")),
		"founded_on": _text(row.get("founded_on")),
		"sort_order": _int(row.get("sort_order"), 0),
		"tm_id": str(team_id),
	}
	var ov: Dictionary = team_overlays.get(int(team["id"]), {})
	return _apply_team_overlay_dict(team, ov)


func _apply_league_overlay(league: Dictionary) -> Dictionary:
	return _apply_league_overlay_with(league, PatchRegistry.tournament_overrides())


func _apply_league_overlay_with(league: Dictionary, overrides: Dictionary) -> Dictionary:
	var lid := str(league.get("id", ""))
	if overrides.has(lid):
		var ov: Dictionary = overrides[lid]
		var ov_name := str(ov.get("name", ""))
		if not ov_name.is_empty():
			league["name"] = ov_name
	return league


func _apply_team_overlay(team: Dictionary) -> Dictionary:
	var tid := _int(team.get("id"))
	if tid <= 0:
		return team
	return _apply_team_overlay_dict(team, PatchRegistry.team_overlay(tid))


func _apply_team_overlay_dict(team: Dictionary, ov: Dictionary) -> Dictionary:
	if ov.is_empty():
		return team
	if ov.has("name") and not str(ov["name"]).is_empty():
		team["name"] = str(ov["name"])
	if ov.has("shortname") and not str(ov["shortname"]).is_empty():
		team["shortname"] = str(ov["shortname"])
	if ov.has("stadium_name") and not str(ov["stadium_name"]).is_empty():
		team["stadium_name"] = str(ov["stadium_name"])
	var has_c1 := ov.has("color1") and not str(ov["color1"]).is_empty()
	var has_c2 := ov.has("color2") and not str(ov["color2"]).is_empty()
	if has_c1:
		team["color1"] = str(ov["color1"])
	if has_c2:
		team["color2"] = str(ov["color2"])
	if has_c1 or has_c2:
		var colors: Array = _json_array(team.get("colors")).duplicate()
		if has_c1:
			if colors.is_empty():
				colors.append(str(ov["color1"]))
			else:
				colors[0] = str(ov["color1"])
		if has_c2:
			if colors.is_empty():
				colors.append(str(team.get("color1", "")))
			if colors.size() < 2:
				colors.append(str(ov["color2"]))
			else:
				colors[1] = str(ov["color2"])
		team["colors"] = colors
	return team


func _apply_player_overlay(player: Dictionary) -> Dictionary:
	var raw_id := str(player.get("id", ""))
	if not raw_id.is_valid_int():
		return player
	var pid := int(raw_id)
	if pid <= 0:
		return player
	var ov := PatchRegistry.player_overlay(pid)
	if ov.size() < 4:
		return player
	var ov_name := ov[0]
	var ov_first := ov[1]
	var ov_last := ov[2]
	var ov_bday := ov[3]
	if not ov_name.is_empty():
		player["name"] = ov_name
	if player.has("firstname") or player.has("lastname"):
		if not ov_first.is_empty() or not ov_last.is_empty():
			if not ov_first.is_empty():
				player["firstname"] = ov_first
			if not ov_last.is_empty():
				player["lastname"] = ov_last
			elif not ov_first.is_empty() and ov_name == ov_first:
				player["lastname"] = ""
			if ov_name.is_empty():
				player["name"] = ("%s %s" % [
					str(player.get("firstname", "")),
					str(player.get("lastname", "")),
				]).strip_edges()
		elif not ov_name.is_empty():
			var space_idx := ov_name.rfind(" ")
			if space_idx > 0:
				player["firstname"] = ov_name.substr(0, space_idx).strip_edges()
				player["lastname"] = ov_name.substr(space_idx + 1).strip_edges()
			else:
				player["firstname"] = ov_name
				player["lastname"] = ""
	elif ov_name.is_empty() and (not ov_first.is_empty() or not ov_last.is_empty()):
		player["name"] = ("%s %s" % [ov_first, ov_last]).strip_edges()
	if not ov_bday.is_empty() and player.has("birth_date"):
		player["birth_date"] = ov_bday
	return player


func _require_reader(context: String) -> SqliteReader:
	if _reader == null:
		if error.is_empty():
			error = "Team database is not loaded (needed for %s)." % context
		return null
	return _reader


func _query_ok(context: String) -> bool:
	if _reader == null:
		return false
	if _reader.error.is_empty():
		return true
	error = "Team database could not be read (%s): %s." % [context, _reader.error]
	return false


func _compare_leagues(a: Dictionary, b: Dictionary) -> bool:
	var country_a := str(a["country"])
	var country_b := str(b["country"])
	if country_a.is_empty() != country_b.is_empty():
		return country_b.is_empty()
	if country_a != country_b:
		return country_a < country_b
	if int(a["tier"]) != int(b["tier"]):
		return int(a["tier"]) < int(b["tier"])
	return str(a["name"]) < str(b["name"])


func _compare_teams(a: Dictionary, b: Dictionary) -> bool:
	var order_a := int(a.get("sort_order", 0))
	var order_b := int(b.get("sort_order", 0))
	if order_a > 0 and order_b > 0 and order_a != order_b:
		return order_a < order_b
	return str(a["name"]) < str(b["name"])


func _text(value) -> String:
	if value == null:
		return ""
	return str(value)


func _int(value, fallback: int = 0) -> int:
	if value == null:
		return fallback
	return int(value)


func _float(value, fallback: float = 0.0) -> float:
	if value == null:
		return fallback
	return float(value)


func _json_array(value) -> Array:
	if value is Array:
		return value
	if not (value is String) or String(value).is_empty():
		return []
	var parsed = JSON.parse_string(value)
	return parsed if parsed is Array else []


func _json_dict(value) -> Dictionary:
	if value is Dictionary:
		return value
	if not (value is String) or String(value).is_empty():
		return {}
	var parsed = JSON.parse_string(value)
	return parsed if parsed is Dictionary else {}


func _load_eligibility(eligibility_path: String) -> void:
	_eligibility.clear()
	_eligibility_loaded = false
	if eligibility_path.is_empty() or not FileAccess.file_exists(eligibility_path):
		return
	var file := FileAccess.open(eligibility_path, FileAccess.READ)
	if file == null:
		return
	var parsed = JSON.parse_string(file.get_as_text())
	if typeof(parsed) != TYPE_DICTIONARY:
		return
	var club := {}
	var national := {}
	for raw_id in parsed.get("club", []):
		club[int(raw_id)] = true
	for raw_id in parsed.get("national", []):
		national[int(raw_id)] = true
	if club.is_empty() and national.is_empty():
		return
	_eligibility = {"club": club, "national": national}
	_eligibility_loaded = true


func _reset() -> void:
	error = ""
	if _sql != null:
		_sql.call("close")
		_sql = null
	_names_ready = false
	_countries.clear()
	_countries_loaded = false
	_country_rows.clear()
	_leagues_by_country.clear()
	_league_rows.clear()
	_teams_by_league.clear()
	_team_rows.clear()
	_team_tactics.clear()
	_national_league_id = ""
	_national_league_loaded = false
	_loaded_root = ""
	_loaded_db_path = ""
	_loaded_patch_revision = -1
	_has_team_sort_order = false
	_ratings.clear()
	_squads.clear()
	_fieldable.clear()
	_player_counts.clear()
	_eligibility.clear()
	_eligibility_loaded = false
	_career_leagues.clear()
	_career_leagues_loaded = false
	_career_clubs.clear()
	_career_clubs_loaded = false
	_career_club_rows.clear()
