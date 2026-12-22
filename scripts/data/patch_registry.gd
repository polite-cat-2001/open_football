class_name PatchRegistry
extends RefCounted
# Central coordinator singleton for the two-tier PES-style patch system.
#
# Two-phase lifecycle:
#   Phase 1 (`ensure_manifest_ready`, < 10 ms, main thread): scans patch roots,
#     loads `load_order.json`, resolves active DB + hash16, music, media paths,
#     and lightweight `tournaments.json` / `teams.json` / `kits.json` overlays.
#     Never reads `players.tsv` / `players.json`.
#   Phase 2 (`start_background_players_load` -> `CareerJob` -> `finish_background_players_load`):
#     parses `players.tsv` / `players.json` off the main thread and publishes
#     the compact `{int(id): PackedStringArray([name, firstname, lastname, birth_date])}`
#     index on the main thread via one-shot `CareerJob.take()`.

signal patches_reloaded(revision: int)

const BUILTIN_DATABASE_ID := PatchStore.BUILTIN_DATABASE_ID
const DEFAULT_USER_PATCHES := "user://patches"
const LOAD_ORDER_FILE := "load_order.json"
const HASH_CACHE_FILE := "hash_cache.json"
const BASE_DB_REL := "databases/default/open_football.sqlite"
const BASE_ELIGIBILITY_REL := "databases/default/open_football_eligibility.json"
const BASE_MANIFEST_REL := "databases/default/open_football_manifest.json"

# Canonical continental tournament aliases from spec §3.4.
const CONTINENTAL_ALIASES := {
	"UCL": "CL",
	"UEFA:CL": "CL",
	"UEL": "EL",
	"UEFA:EL": "EL",
	"UECL": "UCOL",
	"UEFA:UCOL": "UCOL",
	"UEFA:ESC": "ESC",
	"CONMEBOL:CLI": "CLI",
	"LIBERTADORES": "CLI",
	"CONMEBOL:CS": "CS",
	"SUDAMERICANA": "CS",
	"CONMEBOL:RECO": "RECO",
	"CONCACAF:CCL": "CCL",
	"CHAMPIONS_CUP": "CCL",
	"AFC:ACLE": "ACLE",
	"ACL_ELITE": "ACLE",
	"AFC:ACL2": "ACL2",
	"ACL_TWO": "ACL2",
	"AFC:AFCP": "AFCP",
	"AFC_CHALLENGE_LEAGUE": "AFCP",
	"CAF:CL": "CAF_CL",
	"CAF:CHAMPIONS_LEAGUE": "CAF_CL",
	"CAF:CC": "CAF_CC",
	"CAF:CONFEDERATION_CUP": "CAF_CC",
	"CONFEDERATION_CUP": "CAF_CC",
	"OFC:CL": "OFC_CL",
	"OFC:CHAMPIONS_LEAGUE": "OFC_CL",
}

static var _shared: PatchRegistry = null

# Configuration state
var _root_override := ""
var _extra_roots: Array[Dictionary] = []

# Runtime state
var _manifest_ready := false
var _players_ready := false
var _players_job: CareerJob = null
var _revision := 0

var _local_root := ""
var _all_patches: Array[Dictionary] = []
var _patches_by_id := {} # winning non-duplicate patches: id -> info
var _load_order: Dictionary = PatchStore.default_load_order()
var _active_database_id := BUILTIN_DATABASE_ID
var _active_database_hash := ""
var _enabled_overlays: Array[String] = []
var _fallback_warning := ""

# Phase 1 lightweight overlays (immutable once built until next reload)
var _tournament_overrides := {}     # comp_id -> {name, short_name}
var _confederation_overrides := {}  # CODE -> display_label
var _team_overlays := {}            # int(team_id) -> {name?, shortname?, stadium_name?, color1?, color2?}
var _kit_spec_overrides := {}       # int(team_id) -> {kit_id -> spec_dict}
var _music_sources := {"replace_base": false, "paths": [] as Array[String]}

# Media index per overlay for O(1) conflict-aware lookup (built lazily / Phase 1)
var _media_providers := {}          # category -> {item_key -> Array[String] of overlay ids}
var _kit_tex_providers := {}        # "<team_id>:<kit_id>" -> Array[String] of overlay ids

# Phase 2 player overlays (flat parallel PackedStringArrays: zero per-row array allocs, <15 MB RAM)
var _p_idx := {}                    # int(id) -> int(row index)
var _p_name := PackedStringArray()
var _p_first := PackedStringArray()
var _p_last := PackedStringArray()
var _p_bday := PackedStringArray()
var _has_player_names := false
var _has_player_bdays := false
var _player_name_overrides := {}    # lazily built on iter_player_name_overrides()
var _player_bday_overrides := {}    # lazily built on iter_player_birth_date_overrides()
var _player_names_cache_built := false
var _player_bdays_cache_built := false


static func shared() -> PatchRegistry:
	if _shared == null:
		_shared = PatchRegistry.new()
	return _shared


static func add_source_root(id: String, path: String, read_only: bool = true) -> void:
	var inst := shared()
	var norm := path.simplify_path()
	for i in range(inst._extra_roots.size()):
		if str(inst._extra_roots[i].get("id", "")) == id:
			inst._extra_roots[i] = {"id": id, "path": norm, "read_only": read_only}
			inst._invalidate_loaded_state()
			return
	inst._extra_roots.append({"id": id, "path": norm, "read_only": read_only})
	inst._invalidate_loaded_state()


static func set_root_override(dir: String) -> void:
	var inst := shared()
	inst._finish_job_silently()
	inst._root_override = dir.simplify_path() if not dir.is_empty() else ""
	inst._extra_roots.clear()
	inst._invalidate_loaded_state()
	PatchConflicts.clear_cache()


static func clear_source_roots() -> void:
	var inst := shared()
	inst._extra_roots.clear()
	inst._invalidate_loaded_state()


static func ensure_manifest_ready() -> void:
	shared()._ensure_manifest_ready_impl()


static func start_background_players_load() -> void:
	shared()._start_background_players_load_impl()


static func is_players_load_done() -> bool:
	return shared()._is_players_load_done_impl()


static func finish_background_players_load() -> void:
	shared()._finish_background_players_load_impl()


static func ensure_players_ready() -> void:
	shared()._ensure_players_ready_impl()


static func ensure_ready() -> void:
	ensure_manifest_ready()
	ensure_players_ready()


static func revision() -> int:
	return shared()._revision


static func active_database_id() -> String:
	ensure_manifest_ready()
	return shared()._active_database_id


static func active_database_name() -> String:
	ensure_manifest_ready()
	var inst := shared()
	if inst._active_database_id == BUILTIN_DATABASE_ID:
		return "Built-in Clean Base"
	var p: Dictionary = inst._patches_by_id.get(inst._active_database_id, {})
	var n := str(p.get("name", "")).strip_edges()
	return n if not n.is_empty() else inst._active_database_id


static func active_database_hash(base_root: String = "") -> String:
	ensure_manifest_ready()
	var inst := shared()
	if not inst._active_database_hash.is_empty():
		return inst._active_database_hash
	if inst._active_database_id == BUILTIN_DATABASE_ID:
		var resolved_root := _resolve_base_root(base_root)
		var sqlite_path := resolved_root.path_join(BASE_DB_REL)
		if FileAccess.file_exists(sqlite_path):
			inst._active_database_hash = PatchStore.compute_file_hash16(
				sqlite_path, inst._local_root.path_join(HASH_CACHE_FILE)
			)
	return inst._active_database_hash


static func active_database_paths(base_root: String) -> Dictionary:
	ensure_manifest_ready()
	var inst := shared()
	var resolved_root := _resolve_base_root(base_root)
	if inst._active_database_id == BUILTIN_DATABASE_ID:
		return {
			"sqlite": resolved_root.path_join(BASE_DB_REL),
			"eligibility": resolved_root.path_join(BASE_ELIGIBILITY_REL),
			"manifest": resolved_root.path_join(BASE_MANIFEST_REL),
		}
	var pack: Dictionary = inst._patches_by_id.get(inst._active_database_id, {})
	var pack_path := str(pack.get("path", ""))
	return {
		"sqlite": pack_path.path_join("database/open_football.sqlite"),
		"eligibility": pack_path.path_join("database/open_football_eligibility.json"),
		"manifest": pack_path.path_join("database/open_football_manifest.json"),
	}


static func has_database(datapack_id: String) -> bool:
	ensure_manifest_ready()
	if datapack_id == BUILTIN_DATABASE_ID:
		return true
	var inst := shared()
	if not inst._patches_by_id.has(datapack_id):
		return false
	var p: Dictionary = inst._patches_by_id[datapack_id]
	return str(p.get("type", "")) == "database" and str(p.get("status", "")) == "ok"


static func resolve_data_json(filename: String) -> String:
	ensure_manifest_ready()
	var inst := shared()
	if inst._active_database_id != BUILTIN_DATABASE_ID and inst._patches_by_id.has(inst._active_database_id):
		var pack_path := str((inst._patches_by_id[inst._active_database_id] as Dictionary).get("path", ""))
		var override_path := pack_path.path_join("database/data").path_join(filename)
		if FileAccess.file_exists(override_path):
			return override_path
	return "res://assets/data/" + filename


static func tournament_overrides() -> Dictionary:
	ensure_manifest_ready()
	return shared()._tournament_overrides


static func confederation_overrides() -> Dictionary:
	ensure_manifest_ready()
	return shared()._confederation_overrides


static func team_overlay(team_id: int) -> Dictionary:
	ensure_manifest_ready()
	return shared()._team_overlays.get(team_id, {})


static func player_overlay(player_id: int) -> PackedStringArray:
	ensure_players_ready()
	var inst := shared()
	var row: int = int(inst._p_idx.get(player_id, -1))
	if row < 0:
		return PackedStringArray()
	return PackedStringArray([
		inst._p_name[row],
		inst._p_first[row],
		inst._p_last[row],
		inst._p_bday[row],
	])


static func has_player_name_overrides() -> bool:
	ensure_players_ready()
	return shared()._has_player_names


static func has_player_birth_date_overrides() -> bool:
	ensure_players_ready()
	return shared()._has_player_bdays


static func iter_player_name_overrides() -> Dictionary:
	ensure_players_ready()
	var inst := shared()
	if not inst._player_names_cache_built:
		inst._player_name_overrides.clear()
		var p_name := inst._p_name
		var p_first := inst._p_first
		var p_last := inst._p_last
		var out := inst._player_name_overrides
		for pid in inst._p_idx.keys():
			var row: int = int(inst._p_idx[pid])
			var eff := p_name[row]
			if eff.is_empty():
				var fn := p_first[row]
				var ln := p_last[row]
				if not fn.is_empty() and not ln.is_empty():
					eff = fn + " " + ln
				elif not ln.is_empty():
					eff = ln
				elif not fn.is_empty():
					eff = fn
			if not eff.is_empty():
				out[pid] = eff
		inst._player_names_cache_built = true
	return inst._player_name_overrides


static func iter_player_birth_date_overrides() -> Dictionary:
	ensure_players_ready()
	var inst := shared()
	if not inst._player_bdays_cache_built:
		inst._player_bday_overrides.clear()
		var p_bday := inst._p_bday
		var out := inst._player_bday_overrides
		for pid in inst._p_idx.keys():
			var row: int = int(inst._p_idx[pid])
			var bd := p_bday[row]
			if not bd.is_empty():
				out[pid] = bd
		inst._player_bdays_cache_built = true
	return inst._player_bday_overrides


static func kit_spec_overrides() -> Dictionary:
	ensure_manifest_ready()
	return shared()._kit_spec_overrides


static func resolve_media(category: String, id: String, prefer_outline: bool = false) -> String:
	ensure_manifest_ready()
	return shared()._resolve_media_impl(category, id, prefer_outline)


static func resolve_kit_texture(team_id: int, kit_id: String) -> Dictionary:
	ensure_manifest_ready()
	return shared()._resolve_kit_texture_impl(team_id, kit_id)


static func active_music_sources() -> Dictionary:
	ensure_manifest_ready()
	return shared()._music_sources


static func apply_and_reload(draft_order: Dictionary = {}, _clear_shell_state: bool = true) -> bool:
	return shared()._apply_and_reload_impl(draft_order, _clear_shell_state)


# Inspection helpers for UI & tests
static func local_patches_root() -> String:
	ensure_manifest_ready()
	return shared()._local_root


static func all_patches() -> Array[Dictionary]:
	ensure_manifest_ready()
	return shared()._all_patches


static func patches_by_id() -> Dictionary:
	ensure_manifest_ready()
	return shared()._patches_by_id


static func current_load_order() -> Dictionary:
	ensure_manifest_ready()
	return shared()._load_order.duplicate(true)


static func enabled_overlays() -> Array[String]:
	ensure_manifest_ready()
	return shared()._enabled_overlays.duplicate()


static func fallback_warning() -> String:
	ensure_manifest_ready()
	return shared()._fallback_warning


static func is_players_ready_sync() -> bool:
	return shared()._players_ready


# ---------------------------------------------------------------------------
# Internal lifecycle implementation
# ---------------------------------------------------------------------------

func _invalidate_loaded_state() -> void:
	_finish_job_silently()
	_manifest_ready = false
	_players_ready = false
	_active_database_hash = ""
	_tournament_overrides.clear()
	_confederation_overrides.clear()
	_team_overlays.clear()
	_kit_spec_overrides.clear()
	_music_sources = {"replace_base": false, "paths": [] as Array[String]}
	_media_providers.clear()
	_kit_tex_providers.clear()
	_p_idx.clear()
	_p_name.clear()
	_p_first.clear()
	_p_last.clear()
	_p_bday.clear()
	_has_player_names = false
	_has_player_bdays = false
	_player_name_overrides.clear()
	_player_bday_overrides.clear()
	_player_names_cache_built = false
	_player_bdays_cache_built = false


func _finish_job_silently() -> void:
	if _players_job != null:
		_players_job.take()
		_players_job = null


func _build_source_roots() -> Array[Dictionary]:
	var roots: Array[Dictionary] = []
	_local_root = _root_override if not _root_override.is_empty() \
		else ProjectSettings.globalize_path(DEFAULT_USER_PATCHES).simplify_path()
	roots.append({"id": "local", "path": _local_root, "read_only": false})

	# Read OF_EXTRA_PATCH_DIRS when not running in isolated test override mode.
	if _root_override.is_empty():
		var env_dirs := OS.get_environment("OF_EXTRA_PATCH_DIRS").strip_edges()
		if not env_dirs.is_empty():
			var sep := ";" if OS.get_name() == "Windows" else ":"
			var idx := 0
			for raw in env_dirs.split(sep, false):
				var p := raw.strip_edges().simplify_path()
				if not p.is_empty():
					roots.append({"id": "env_%d" % idx, "path": p, "read_only": true})
					idx += 1

	for extra in _extra_roots:
		roots.append(extra)
	return roots


func _ensure_manifest_ready_impl() -> void:
	if _manifest_ready:
		return
	var roots := _build_source_roots()
	PatchStore.cleanup_temp_dirs(_local_root)
	_all_patches = PatchStore.scan_roots(roots)

	_patches_by_id.clear()
	for entry in _all_patches:
		var pid := str(entry.get("id", ""))
		if pid.is_empty():
			continue
		if not str(entry.get("duplicate_warning", "")).is_empty():
			continue
		_patches_by_id[pid] = entry

	var order_path := _local_root.path_join(LOAD_ORDER_FILE)
	_load_order = PatchStore.load_order(order_path)

	# Validate active DB datapack with automatic fallback to builtin:clean.
	_fallback_warning = ""
	var wanted_db := str(_load_order.get("active_database", BUILTIN_DATABASE_ID))
	if wanted_db == BUILTIN_DATABASE_ID or wanted_db.is_empty():
		_active_database_id = BUILTIN_DATABASE_ID
	elif _patches_by_id.has(wanted_db) \
			and str((_patches_by_id[wanted_db] as Dictionary).get("type", "")) == "database" \
			and str((_patches_by_id[wanted_db] as Dictionary).get("status", "")) == "ok":
		_active_database_id = wanted_db
	else:
		_active_database_id = BUILTIN_DATABASE_ID
		_fallback_warning = "Active datapack '%s' is missing or invalid; reverted to Built-in Clean Base." % wanted_db
		push_warning("PatchRegistry: " + _fallback_warning)

	# Compute active DB hash16 (for custom DB right now; for builtin:clean lazily or if present).
	_active_database_hash = ""
	if _active_database_id != BUILTIN_DATABASE_ID:
		var db_pack_path := str((_patches_by_id[_active_database_id] as Dictionary).get("path", ""))
		_active_database_hash = PatchStore.compute_file_hash16(
			db_pack_path.path_join("database/open_football.sqlite"),
			_local_root.path_join(HASH_CACHE_FILE),
		)

	# Filter enabled overlays to valid, non-duplicate overlay patches.
	_enabled_overlays.clear()
	var raw_enabled: Array = _load_order.get("enabled_overlays", [])
	for item in raw_enabled:
		var pid := str(item)
		if _patches_by_id.has(pid):
			var p: Dictionary = _patches_by_id[pid]
			if str(p.get("type", "")) == "overlay" and str(p.get("status", "")) == "ok":
				_enabled_overlays.append(pid)

	# Build lightweight Phase 1 overlays (NO players.tsv / players.json reading here!).
	_build_phase1_overlays()
	_manifest_ready = true


func _active_db_pack_path() -> String:
	if _active_database_id != BUILTIN_DATABASE_ID and _patches_by_id.has(_active_database_id):
		return str((_patches_by_id[_active_database_id] as Dictionary).get("path", ""))
	return ""


func _build_phase1_overlays() -> void:
	_tournament_overrides.clear()
	_confederation_overrides.clear()
	_team_overlays.clear()
	_kit_spec_overrides.clear()
	_media_providers = {
		"emblems": {},
		"tournament_logos": {},
		"faces": {},
	}
	_kit_tex_providers.clear()

	var resolutions: Dictionary = _load_order.get("conflict_resolutions", {})
	var db_pack_path := _active_db_pack_path()

	# 1. Tournaments & Confederations
	_merge_tournaments(db_pack_path, resolutions)
	# 2. Teams
	_merge_teams(db_pack_path, resolutions)
	# 3. Kits specs (including <db_pack>/kits.json as bottom cosmetic layer)
	_merge_kits_specs(db_pack_path, resolutions)
	# 4. Media & Kit texture provider maps (fast directory scan)
	_index_active_media_providers()
	# 5. Music sources
	_build_music_sources(db_pack_path, resolutions)


func _merge_tournaments(db_pack_path: String, resolutions: Dictionary) -> void:
	# Base layer: active DB pack's root tournaments.json (if present)
	if not db_pack_path.is_empty():
		var db_t := _read_tournaments_file(db_pack_path.path_join("tournaments.json"))
		_apply_tournaments_dict(db_t.get("tournaments", {}), _tournament_overrides)
		for ck in (db_t.get("confederations", {}) as Dictionary).keys():
			_confederation_overrides[ck] = db_t["confederations"][ck]

	# Per-overlay maps
	var overlay_tourns := {}
	var overlay_confs := {}
	var tourn_holders := {} # comp_id -> Array[String]
	var conf_holders := {}  # CODE -> Array[String]
	for pid in _enabled_overlays:
		var p_path := str((_patches_by_id[pid] as Dictionary).get("path", ""))
		var parsed := _read_tournaments_file(p_path.path_join("tournaments.json"))
		var tm: Dictionary = parsed.get("tournaments", {})
		var cm: Dictionary = parsed.get("confederations", {})
		if not tm.is_empty():
			overlay_tourns[pid] = tm
			for cid in tm.keys():
				if not tourn_holders.has(cid):
					tourn_holders[cid] = [] as Array[String]
				(tourn_holders[cid] as Array[String]).append(pid)
		if not cm.is_empty():
			overlay_confs[pid] = cm
			for ck in cm.keys():
				if not conf_holders.has(ck):
					conf_holders[ck] = [] as Array[String]
				(conf_holders[ck] as Array[String]).append(pid)

	for cid in tourn_holders.keys():
		var order := PatchConflicts.merge_priority(
			"tournaments", str(cid), tourn_holders[cid], _enabled_overlays, resolutions
		)
		var merged: Dictionary = (_tournament_overrides.get(cid, {}) as Dictionary).duplicate()
		for pid in order:
			var entry: Dictionary = (overlay_tourns[pid] as Dictionary)[cid]
			if not str(entry.get("name", "")).is_empty():
				merged["name"] = entry["name"]
			if not str(entry.get("short_name", "")).is_empty():
				merged["short_name"] = entry["short_name"]
		_tournament_overrides[cid] = merged

	for ck in conf_holders.keys():
		var winner := PatchConflicts.resolve_winner(
			"tournaments", "conf:%s" % str(ck), conf_holders[ck], _enabled_overlays, resolutions
		)
		if not winner.is_empty():
			_confederation_overrides[ck] = (overlay_confs[winner] as Dictionary)[ck]


func _read_tournaments_file(path: String) -> Dictionary:
	var out := {"tournaments": {}, "confederations": {}}
	if not FileAccess.file_exists(path):
		return out
	var parsed = JSON.parse_string(FileAccess.get_file_as_string(path))
	if typeof(parsed) != TYPE_DICTIONARY:
		push_warning("PatchRegistry: invalid JSON in %s" % path)
		return out
	var d: Dictionary = parsed
	var tourns = d.get("tournaments", {})
	if typeof(tourns) == TYPE_DICTIONARY:
		for raw_k in (tourns as Dictionary).keys():
			var entry = (tourns as Dictionary)[raw_k]
			if typeof(entry) != TYPE_DICTIONARY:
				continue
			var cid := canonical_tournament_id(str(raw_k))
			var name_val := str((entry as Dictionary).get("name", "")).strip_edges()
			var short_val := str((entry as Dictionary).get("short_name", "")).strip_edges()
			if name_val.is_empty() and short_val.is_empty():
				continue
			var cur: Dictionary = out["tournaments"].get(cid, {})
			if not name_val.is_empty():
				cur["name"] = name_val
			if not short_val.is_empty():
				cur["short_name"] = short_val
			out["tournaments"][cid] = cur
	var confs = d.get("confederations", {})
	if typeof(confs) == TYPE_DICTIONARY:
		for raw_c in (confs as Dictionary).keys():
			var lbl := str((confs as Dictionary)[raw_c]).strip_edges()
			if not lbl.is_empty():
				out["confederations"][str(raw_c).strip_edges().to_upper()] = lbl
	return out


func _apply_tournaments_dict(src: Dictionary, dst: Dictionary) -> void:
	for cid in src.keys():
		var entry: Dictionary = src[cid]
		var cur: Dictionary = (dst.get(cid, {}) as Dictionary).duplicate()
		if not str(entry.get("name", "")).is_empty():
			cur["name"] = entry["name"]
		if not str(entry.get("short_name", "")).is_empty():
			cur["short_name"] = entry["short_name"]
		dst[cid] = cur


func _merge_teams(db_pack_path: String, resolutions: Dictionary) -> void:
	if not db_pack_path.is_empty():
		var db_teams := _read_teams_file(db_pack_path.path_join("teams.json"))
		for tid in db_teams.keys():
			_team_overlays[int(tid)] = (db_teams[tid] as Dictionary).duplicate()

	var overlay_teams := {}
	var holders := {} # int(tid) -> Array[String]
	for pid in _enabled_overlays:
		var p_path := str((_patches_by_id[pid] as Dictionary).get("path", ""))
		var parsed := _read_teams_file(p_path.path_join("teams.json"))
		if parsed.is_empty():
			continue
		overlay_teams[pid] = parsed
		for tid in parsed.keys():
			if not holders.has(tid):
				holders[tid] = [] as Array[String]
			(holders[tid] as Array[String]).append(pid)

	for tid in holders.keys():
		var order := PatchConflicts.merge_priority(
			"teams", str(tid), holders[tid], _enabled_overlays, resolutions
		)
		var merged: Dictionary = (_team_overlays.get(int(tid), {}) as Dictionary).duplicate()
		for pid in order:
			var entry: Dictionary = (overlay_teams[pid] as Dictionary)[tid]
			for field in entry.keys():
				merged[field] = entry[field]
		_team_overlays[int(tid)] = merged


func _read_teams_file(path: String) -> Dictionary:
	var out := {}
	if not FileAccess.file_exists(path):
		return out
	var parsed = JSON.parse_string(FileAccess.get_file_as_string(path))
	if typeof(parsed) != TYPE_DICTIONARY:
		push_warning("PatchRegistry: invalid JSON in %s" % path)
		return out
	var teams = (parsed as Dictionary).get("teams", {})
	if typeof(teams) != TYPE_DICTIONARY:
		return out
	for raw_k in (teams as Dictionary).keys():
		var ks := str(raw_k).strip_edges()
		if not ks.is_valid_int():
			continue
		var tid := int(ks)
		var entry = (teams as Dictionary)[raw_k]
		if typeof(entry) != TYPE_DICTIONARY:
			continue
		var ed: Dictionary = entry
		var clean := {}
		for field in ["name", "shortname", "stadium_name"]:
			var v := str(ed.get(field, "")).strip_edges()
			if not v.is_empty():
				clean[field] = v
		for cfield in ["color1", "color2"]:
			if ed.has(cfield) and not str(ed.get(cfield, "")).strip_edges().is_empty():
				var raw_c := str(ed[cfield])
				var norm_c := normalize_hex_color(raw_c)
				if norm_c.is_empty():
					push_warning("PatchRegistry: invalid hex color '%s' for team %d.%s in %s" % [
						raw_c, tid, cfield, path,
					])
				else:
					clean[cfield] = norm_c
		if not clean.is_empty():
			out[tid] = clean
	return out


func _merge_kits_specs(db_pack_path: String, resolutions: Dictionary) -> void:
	# Active DB pack's root kits.json is the lowest cosmetic layer under all overlays.
	if not db_pack_path.is_empty():
		var db_kits := _read_kits_spec_file(db_pack_path.path_join("kits.json"))
		for tid in db_kits.keys():
			_kit_spec_overrides[int(tid)] = (db_kits[tid] as Dictionary).duplicate(true)

	var overlay_kits := {}
	var holders := {} # "<tid>:<kit_id>" -> Array[String]
	for pid in _enabled_overlays:
		var p_path := str((_patches_by_id[pid] as Dictionary).get("path", ""))
		var parsed := _read_kits_spec_file(p_path.path_join("kits.json"))
		if parsed.is_empty():
			continue
		overlay_kits[pid] = parsed
		for tid in parsed.keys():
			var kits_map: Dictionary = parsed[tid]
			for kit_id in kits_map.keys():
				var item_key := "%d:%s" % [int(tid), str(kit_id)]
				if not holders.has(item_key):
					holders[item_key] = [] as Array[String]
				(holders[item_key] as Array[String]).append(pid)

	for item_key in holders.keys():
		var parts := str(item_key).split(":")
		var tid := int(parts[0])
		var kit_id := parts[1]
		var winner := PatchConflicts.resolve_winner(
			"kits_spec", str(item_key), holders[item_key], _enabled_overlays, resolutions
		)
		if winner.is_empty():
			continue
		if not _kit_spec_overrides.has(tid):
			_kit_spec_overrides[tid] = {}
		var spec: Dictionary = ((overlay_kits[winner] as Dictionary)[tid] as Dictionary)[kit_id]
		(_kit_spec_overrides[tid] as Dictionary)[kit_id] = spec.duplicate(true)


func _read_kits_spec_file(path: String) -> Dictionary:
	var out := {}
	if not FileAccess.file_exists(path):
		return out
	var parsed = JSON.parse_string(FileAccess.get_file_as_string(path))
	if typeof(parsed) != TYPE_DICTIONARY:
		push_warning("PatchRegistry: invalid JSON in %s" % path)
		return out
	var teams = (parsed as Dictionary).get("teams", {})
	if typeof(teams) != TYPE_DICTIONARY:
		return out
	for raw_tid in (teams as Dictionary).keys():
		var ts := str(raw_tid).strip_edges()
		if not ts.is_valid_int():
			continue
		var tid := int(ts)
		var t_entry = (teams as Dictionary)[raw_tid]
		if typeof(t_entry) != TYPE_DICTIONARY:
			continue
		var kits_arr = (t_entry as Dictionary).get("kits", [])
		if typeof(kits_arr) != TYPE_ARRAY:
			continue
		var map := {}
		for k in (kits_arr as Array):
			if typeof(k) != TYPE_DICTIONARY:
				continue
			var kd: Dictionary = k
			var kid := str(kd.get("id", "")).strip_edges()
			if not kid.is_empty():
				map[kid] = kd.duplicate(true)
		if not map.is_empty():
			out[tid] = map
	return out


func _index_active_media_providers() -> void:
	for pid in _enabled_overlays:
		var p_path := str((_patches_by_id[pid] as Dictionary).get("path", ""))
		_register_png_providers(p_path.path_join("emblems"), "emblems", pid, false)
		_register_png_providers(p_path.path_join("tournaments"), "tournament_logos", pid, true)
		_register_png_providers(p_path.path_join("faces"), "faces", pid, false)
		_register_kit_tex_providers(p_path.path_join("kits"), pid)


func _register_png_providers(abs_dir: String, category: String, pid: String, strip_outline: bool) -> void:
	if not DirAccess.dir_exists_absolute(abs_dir):
		return
	var dir := DirAccess.open(abs_dir)
	if dir == null:
		return
	var map: Dictionary = _media_providers[category]
	var local_seen := {}
	dir.list_dir_begin()
	while true:
		var fname := dir.get_next()
		if fname.is_empty():
			break
		if not dir.current_is_dir() and fname.to_lower().ends_with(".png"):
			var base := fname.get_basename()
			if strip_outline and base.ends_with("_outline"):
				base = base.substr(0, base.length() - 8)
			if base.is_empty() or local_seen.has(base):
				continue
			local_seen[base] = true
			if not map.has(base):
				map[base] = [] as Array[String]
			(map[base] as Array[String]).append(pid)
	dir.list_dir_end()


func _register_kit_tex_providers(kits_dir: String, pid: String) -> void:
	if not DirAccess.dir_exists_absolute(kits_dir):
		return
	var dir := DirAccess.open(kits_dir)
	if dir == null:
		return
	dir.list_dir_begin()
	while true:
		var tid := dir.get_next()
		if tid.is_empty():
			break
		if tid == "." or tid == ".." or not dir.current_is_dir():
			continue
		var sub := DirAccess.open(kits_dir.path_join(tid))
		if sub == null:
			continue
		sub.list_dir_begin()
		while true:
			var fname := sub.get_next()
			if fname.is_empty():
				break
			if not sub.current_is_dir() and fname.to_lower().ends_with(".png"):
				var item_key := "%s:%s" % [tid, fname.get_basename()]
				if not _kit_tex_providers.has(item_key):
					_kit_tex_providers[item_key] = [] as Array[String]
				(_kit_tex_providers[item_key] as Array[String]).append(pid)
		sub.list_dir_end()
	dir.list_dir_end()


func _resolve_media_impl(category: String, id: String, prefer_outline: bool) -> String:
	var resolutions: Dictionary = _load_order.get("conflict_resolutions", {})
	var cat_map: Dictionary = _media_providers.get(category, {})
	var cands: Array[String] = cat_map.get(id, [] as Array[String])

	# Build ordered layers: highest-priority overlay -> ... -> lowest overlay -> active DB pack.
	var layer_paths: Array[String] = []
	if not cands.is_empty():
		var ascending := PatchConflicts.merge_priority(
			category, id, cands, _enabled_overlays, resolutions
		)
		for i in range(ascending.size() - 1, -1, -1):
			var pid := ascending[i]
			if _patches_by_id.has(pid):
				layer_paths.append(str((_patches_by_id[pid] as Dictionary).get("path", "")))

	var db_path := _active_db_pack_path()
	if not db_path.is_empty():
		layer_paths.append(db_path)

	for layer_root in layer_paths:
		if category == "emblems":
			var p := layer_root.path_join("emblems/%s.png" % id)
			if FileAccess.file_exists(p):
				return p
		elif category == "faces":
			var p := layer_root.path_join("faces/%s.png" % id)
			if FileAccess.file_exists(p):
				return p
		elif category == "tournament_logos":
			# Layered priority inside one layer: if prefer_outline, try _outline.png then .png.
			# Only fall through to a lower layer if NEITHER exists in the current layer.
			var p_out := layer_root.path_join("tournaments/%s_outline.png" % id)
			var p_norm := layer_root.path_join("tournaments/%s.png" % id)
			if prefer_outline:
				if FileAccess.file_exists(p_out):
					return p_out
				if FileAccess.file_exists(p_norm):
					return p_norm
			else:
				if FileAccess.file_exists(p_norm):
					return p_norm
				if FileAccess.file_exists(p_out):
					return p_out
	return ""


func _resolve_kit_texture_impl(team_id: int, kit_id: String) -> Dictionary:
	var item_key := "%d:%s" % [team_id, kit_id]
	var resolutions: Dictionary = _load_order.get("conflict_resolutions", {})
	var cands: Array[String] = _kit_tex_providers.get(item_key, [] as Array[String])
	if not cands.is_empty():
		var winner := PatchConflicts.resolve_winner(
			"kits_texture", item_key, cands, _enabled_overlays, resolutions
		)
		if not winner.is_empty() and _patches_by_id.has(winner):
			var p := str((_patches_by_id[winner] as Dictionary).get("path", "")) \
				.path_join("kits/%d/%s.png" % [team_id, kit_id])
			if FileAccess.file_exists(p):
				return {"path": p, "mtime": int(FileAccess.get_modified_time(p))}

	var db_path := _active_db_pack_path()
	if not db_path.is_empty():
		var p := db_path.path_join("kits/%d/%s.png" % [team_id, kit_id])
		if FileAccess.file_exists(p):
			return {"path": p, "mtime": int(FileAccess.get_modified_time(p))}
	return {}


func _build_music_sources(db_pack_path: String, resolutions: Dictionary) -> void:
	var replace_cands: Array[String] = []
	var append_tracks: Array[String] = []
	var tracks_by_patch := {}

	for pid in _enabled_overlays:
		var p: Dictionary = _patches_by_id[pid]
		var mp3s := _list_mp3s(str(p.get("path", "")).path_join("music"))
		if mp3s.is_empty():
			continue
		tracks_by_patch[pid] = mp3s
		if str(p.get("music_mode", "append")) == "replace":
			replace_cands.append(pid)
		else:
			append_tracks.append_array(mp3s)

	var db_mp3s: Array[String] = []
	var db_replaces := false
	if not db_pack_path.is_empty():
		db_mp3s = _list_mp3s(db_pack_path.path_join("music"))
		if not db_mp3s.is_empty():
			var db_info: Dictionary = _patches_by_id.get(_active_database_id, {})
			db_replaces = str(db_info.get("music_mode", "append")) == "replace"

	var replace_base := false
	var final_paths: Array[String] = []
	if not replace_cands.is_empty():
		replace_base = true
		var winner := PatchConflicts.resolve_winner(
			"music", "replace", replace_cands, _enabled_overlays, resolutions
		)
		if tracks_by_patch.has(winner):
			final_paths.append_array(tracks_by_patch[winner])
		# Append overlays still add on top of the winning replace pack.
		final_paths.append_array(append_tracks)
	elif db_replaces:
		replace_base = true
		final_paths.append_array(db_mp3s)
		final_paths.append_array(append_tracks)
	else:
		replace_base = false
		final_paths.append_array(db_mp3s)
		final_paths.append_array(append_tracks)

	_music_sources = {"replace_base": replace_base, "paths": final_paths}


static func _list_mp3s(mdir: String) -> Array[String]:
	var out: Array[String] = []
	if not DirAccess.dir_exists_absolute(mdir):
		return out
	var dir := DirAccess.open(mdir)
	if dir == null:
		return out
	var names: Array[String] = []
	dir.list_dir_begin()
	while true:
		var f := dir.get_next()
		if f.is_empty():
			break
		if not dir.current_is_dir() and f.to_lower().ends_with(".mp3"):
			names.append(f)
	dir.list_dir_end()
	names.sort()
	for n in names:
		out.append(mdir.path_join(n))
	return out


# ---------------------------------------------------------------------------
# Phase 2: Async / sync players.tsv + players.json loader
# ---------------------------------------------------------------------------

func _snapshot_player_layer_args() -> Dictionary:
	var overlay_specs: Array[Dictionary] = []
	for pid in _enabled_overlays:
		var p_path := str((_patches_by_id[pid] as Dictionary).get("path", ""))
		if FileAccess.file_exists(p_path.path_join("players.tsv")) \
				or FileAccess.file_exists(p_path.path_join("players.json")):
			overlay_specs.append({"id": pid, "path": p_path})
	var db_path := _active_db_pack_path()
	if not db_path.is_empty():
		if not (FileAccess.file_exists(db_path.path_join("players.tsv"))
				or FileAccess.file_exists(db_path.path_join("players.json"))):
			db_path = ""
	return {
		"db_path": db_path,
		"overlays": overlay_specs,
		"enabled_overlays": _enabled_overlays.duplicate(),
		"resolutions": (_load_order.get("conflict_resolutions", {}) as Dictionary).duplicate(true),
	}


func _start_background_players_load_impl() -> void:
	_ensure_manifest_ready_impl()
	if _players_ready or _players_job != null:
		return
	var spec := _snapshot_player_layer_args()
	if str(spec["db_path"]).is_empty() and (spec["overlays"] as Array).is_empty():
		_players_ready = true
		return
	var job := CareerJob.new()
	_players_job = job
	job.start(func() -> Dictionary:
		return PatchRegistry._parse_all_players_job(spec)
	)


func _is_players_load_done_impl() -> bool:
	if _players_ready:
		return true
	if _players_job != null:
		return _players_job.done()
	return false


func _finish_background_players_load_impl() -> void:
	if _players_job == null:
		return
	var res = _players_job.take()
	_players_job = null
	if typeof(res) == TYPE_DICTIONARY:
		_publish_players_result(res)
	else:
		_players_ready = true


func _ensure_players_ready_impl() -> void:
	_ensure_manifest_ready_impl()
	if _players_ready:
		return
	if _players_job != null:
		_finish_background_players_load_impl()
		return
	var spec := _snapshot_player_layer_args()
	var res := PatchRegistry._parse_all_players_job(spec)
	_publish_players_result(res)


func _publish_players_result(res: Dictionary) -> void:
	_p_idx = res.get("idx", {})
	_p_name = res.get("name", PackedStringArray())
	_p_first = res.get("first", PackedStringArray())
	_p_last = res.get("last", PackedStringArray())
	_p_bday = res.get("bday", PackedStringArray())
	_has_player_names = bool(res.get("has_names", false))
	_has_player_bdays = bool(res.get("has_bdays", false))
	_player_name_overrides.clear()
	_player_bday_overrides.clear()
	_player_names_cache_built = false
	_player_bdays_cache_built = false
	_players_ready = true


static func _parse_all_players_job(spec: Dictionary) -> Dictionary:
	var db_path := str(spec.get("db_path", ""))
	var overlay_specs: Array = spec.get("overlays", [])
	var enabled: Array[String] = spec.get("enabled_overlays", [] as Array[String])
	var resolutions: Dictionary = spec.get("resolutions", {})

	# Fast path: single source parsed directly into flat parallel PackedStringArrays
	# (zero per-row Array/PackedStringArray allocations -> < 200 ms on 124k rows).
	if db_path.is_empty() and overlay_specs.size() == 1:
		return _parse_patch_players_flat(str((overlay_specs[0] as Dictionary)["path"]))
	if not db_path.is_empty() and overlay_specs.is_empty():
		return _parse_patch_players_flat(db_path)

	# Multi-layer path: merge layers with conflict resolution, then pack into flat columns.
	var merged := {}
	if not db_path.is_empty():
		merged = parse_patch_players(db_path)
	if overlay_specs.size() == 1:
		var single := parse_patch_players(str((overlay_specs[0] as Dictionary)["path"]))
		_merge_player_maps_inplace(merged, single)
	elif overlay_specs.size() >= 2:
		var per_overlay := {}
		var holders := {}
		for item in overlay_specs:
			var oid := str((item as Dictionary)["id"])
			var omap := parse_patch_players(str((item as Dictionary)["path"]))
			if omap.is_empty():
				continue
			per_overlay[oid] = omap
			for pid in omap.keys():
				if not holders.has(pid):
					holders[pid] = [oid] as Array[String]
				else:
					(holders[pid] as Array[String]).append(oid)
		var items_map: Dictionary = resolutions.get("items", {}) \
			if typeof(resolutions.get("items", null)) == TYPE_DICTIONARY else {}
		var has_player_pins := false
		for k in items_map.keys():
			if str(k).begins_with("players:"):
				has_player_pins = true
				break
		var default_order_cache := {}
		for pid in holders.keys():
			var cands: Array[String] = holders[pid]
			var order: Array[String]
			if cands.size() == 1:
				order = cands
			elif has_player_pins and items_map.has("players:%d" % int(pid)):
				order = PatchConflicts.merge_priority("players", str(pid), cands, enabled, resolutions)
			else:
				var ckey := "|".join(cands)
				if default_order_cache.has(ckey):
					order = default_order_cache[ckey]
				else:
					order = PatchConflicts.merge_priority("players", "", cands, enabled, resolutions)
					default_order_cache[ckey] = order
			var rec: PackedStringArray = merged.get(pid, PackedStringArray(["", "", "", ""]))
			for oid in order:
				var src: PackedStringArray = (per_overlay[oid] as Dictionary)[pid]
				if not src[0].is_empty():
					rec[0] = src[0]
				if not src[1].is_empty():
					rec[1] = src[1]
				if not src[2].is_empty():
					rec[2] = src[2]
				if not src[3].is_empty():
					rec[3] = src[3]
			merged[pid] = rec

	var n := merged.size()
	var idx := {}
	var p_name := PackedStringArray()
	var p_first := PackedStringArray()
	var p_last := PackedStringArray()
	var p_bday := PackedStringArray()
	p_name.resize(n)
	p_first.resize(n)
	p_last.resize(n)
	p_bday.resize(n)
	var has_names := false
	var has_bdays := false
	var row := 0
	for pid in merged.keys():
		var rec: PackedStringArray = merged[pid]
		idx[pid] = row
		p_name[row] = rec[0]
		p_first[row] = rec[1]
		p_last[row] = rec[2]
		p_bday[row] = rec[3]
		if not has_names and (not rec[0].is_empty() or not rec[1].is_empty() or not rec[2].is_empty()):
			has_names = true
		if not has_bdays and not rec[3].is_empty():
			has_bdays = true
		row += 1

	return {
		"idx": idx,
		"name": p_name,
		"first": p_first,
		"last": p_last,
		"bday": p_bday,
		"has_names": has_names,
		"has_bdays": has_bdays,
	}


static func _parse_patch_players_flat(patch_path: String) -> Dictionary:
	var idx := {}
	var p_name := PackedStringArray()
	var p_first := PackedStringArray()
	var p_last := PackedStringArray()
	var p_bday := PackedStringArray()
	var count := 0
	var has_names := false
	var has_bdays := false

	var tsv_path := patch_path.path_join("players.tsv")
	if FileAccess.file_exists(tsv_path):
		var f := FileAccess.open(tsv_path, FileAccess.READ)
		if f != null:
			var text := f.get_as_text()
			f.close()
			if not text.is_empty():
				if text.unicode_at(0) == 0xFEFF:
					text = text.substr(1)
				var has_cr := text.contains("\r")
				var lines := text.split("\n")
				var line_count := lines.size()

				var col_id := -1
				var col_name := -1
				var col_first := -1
				var col_last := -1
				var col_bday := -1
				var data_start := 0
				for i in range(line_count):
					var line := lines[i]
					if line.is_empty() or line.unicode_at(0) == 35:
						continue
					var trimmed_h := line.strip_edges()
					if trimmed_h.is_empty() or trimmed_h.begins_with("#"):
						continue
					var cols := trimmed_h.split("\t")
					for ci in range(cols.size()):
						var cname := cols[ci].strip_edges().to_lower()
						if cname == "id":
							col_id = ci
						elif cname == "name":
							col_name = ci
						elif cname == "firstname":
							col_first = ci
						elif cname == "lastname":
							col_last = ci
						elif cname == "birth_date":
							col_bday = ci
					data_start = i + 1
					break

				if col_id < 0:
					push_warning("PatchRegistry: players.tsv missing required 'id' column: %s" % tsv_path)
				else:
					var data_rows := line_count - data_start
					var num_chunks := 4 if data_rows >= 8000 else 1
					var chunks: Array = []
					chunks.resize(num_chunks)
					var chunk_size := (data_rows + num_chunks - 1) / num_chunks
					var work := func(ci: int) -> void:
						var s_idx := data_start + ci * chunk_size
						var e_idx := mini(line_count, s_idx + chunk_size)
						chunks[ci] = _parse_tsv_slice(
							lines, s_idx, e_idx, col_id, col_name, col_first, col_last, col_bday,
							has_cr, tsv_path
						)
					if num_chunks > 1:
						var gid := WorkerThreadPool.add_group_task(work, num_chunks, -1, false, "PatchPlayersTSV")
						WorkerThreadPool.wait_for_group_task_completion(gid)
					else:
						work.call(0)

					var total_rows := 0
					for ci in range(num_chunks):
						total_rows += int((chunks[ci] as Dictionary)["count"])
					p_name.resize(total_rows)
					p_first.resize(total_rows)
					p_last.resize(total_rows)
					p_bday.resize(total_rows)
					for ci in range(num_chunks):
						var ch: Dictionary = chunks[ci]
						var c_n := int(ch["count"])
						if c_n == 0:
							continue
						if bool(ch["has_names"]):
							has_names = true
						if bool(ch["has_bdays"]):
							has_bdays = true
						var c_pids: PackedInt64Array = ch["pids"]
						var c_name: PackedStringArray = ch["name"]
						var c_first: PackedStringArray = ch["first"]
						var c_last: PackedStringArray = ch["last"]
						var c_bday: PackedStringArray = ch["bday"]
						for k in range(c_n):
							var pid: int = c_pids[k]
							var row := int(idx.get(pid, -1))
							if row < 0:
								row = count
								idx[pid] = row
								count += 1
							p_name[row] = c_name[k]
							p_first[row] = c_first[k]
							p_last[row] = c_last[k]
							p_bday[row] = c_bday[k]
					if count < total_rows:
						p_name.resize(count)
						p_first.resize(count)
						p_last.resize(count)
						p_bday.resize(count)

	# Apply players.json on top of players.tsv (same patch)
	var json_path := patch_path.path_join("players.json")
	if FileAccess.file_exists(json_path):
		var jmap := {}
		_parse_players_json_into(json_path, jmap)
		if not jmap.is_empty():
			var extra_needed := 0
			for pid in jmap.keys():
				if not idx.has(pid):
					extra_needed += 1
			if extra_needed > 0:
				p_name.resize(count + extra_needed)
				p_first.resize(count + extra_needed)
				p_last.resize(count + extra_needed)
				p_bday.resize(count + extra_needed)
			for pid in jmap.keys():
				var rec: PackedStringArray = jmap[pid]
				var row := int(idx.get(pid, -1))
				if row < 0:
					row = count
					idx[pid] = row
					count += 1
				if not rec[0].is_empty():
					p_name[row] = rec[0]
				if not rec[1].is_empty():
					p_first[row] = rec[1]
				if not rec[2].is_empty():
					p_last[row] = rec[2]
				if not rec[3].is_empty():
					p_bday[row] = rec[3]
				if not has_names and (not p_name[row].is_empty() or not p_first[row].is_empty() or not p_last[row].is_empty()):
					has_names = true
				if not has_bdays and not p_bday[row].is_empty():
					has_bdays = true

	return {
		"idx": idx,
		"name": p_name,
		"first": p_first,
		"last": p_last,
		"bday": p_bday,
		"has_names": has_names,
		"has_bdays": has_bdays,
	}


static func _parse_tsv_slice(
	lines: PackedStringArray,
	s_idx: int,
	e_idx: int,
	col_id: int,
	col_name: int,
	col_first: int,
	col_last: int,
	col_bday: int,
	has_cr: bool,
	tsv_path: String
) -> Dictionary:
	var cap := maxi(0, e_idx - s_idx)
	var pids := PackedInt64Array()
	var p_name := PackedStringArray()
	var p_first := PackedStringArray()
	var p_last := PackedStringArray()
	var p_bday := PackedStringArray()
	pids.resize(cap)
	p_name.resize(cap)
	p_first.resize(cap)
	p_last.resize(cap)
	p_bday.resize(cap)
	var n := 0
	var has_names := false
	var has_bdays := false
	var warnings := 0

	for i in range(s_idx, e_idx):
		var line := lines[i]
		if line.is_empty() or line.unicode_at(0) == 35:
			continue
		var cells := line.split("\t")
		var ncells := cells.size()
		if col_id >= ncells:
			continue
		if has_cr:
			var last_c := cells[ncells - 1]
			if not last_c.is_empty() and last_c.unicode_at(last_c.length() - 1) == 13:
				cells[ncells - 1] = last_c.left(-1)

		var raw_id := cells[col_id]
		var pid := raw_id.to_int()
		if pid <= 0 or not raw_id.is_valid_int():
			raw_id = raw_id.strip_edges()
			if not raw_id.is_valid_int() or raw_id.to_int() <= 0:
				if warnings < 5:
					push_warning("PatchRegistry: invalid player id '%s' in %s:%d" % [raw_id, tsv_path, i + 1])
					warnings += 1
				continue
			pid = raw_id.to_int()

		var v_name := cells[col_name] if col_name >= 0 and col_name < ncells else ""
		var v_first := cells[col_first] if col_first >= 0 and col_first < ncells else ""
		var v_last := cells[col_last] if col_last >= 0 and col_last < ncells else ""
		var v_bday := cells[col_bday] if col_bday >= 0 and col_bday < ncells else ""

		if not v_bday.is_empty():
			var bd_ok := false
			if v_bday.length() == 10 and v_bday.unicode_at(4) == 45 and v_bday.unicode_at(7) == 45:
				var y := v_bday.to_int()
				var mh := v_bday.unicode_at(5) - 48
				var ml := v_bday.unicode_at(6) - 48
				var dh := v_bday.unicode_at(8) - 48
				var dl := v_bday.unicode_at(9) - 48
				if y >= 1000 and y <= 9999 and mh >= 0 and mh <= 9 and ml >= 0 and ml <= 9 \
						and dh >= 0 and dh <= 9 and dl >= 0 and dl <= 9:
					var m := mh * 10 + ml
					var d := dh * 10 + dl
					bd_ok = m >= 1 and m <= 12 and d >= 1 and d <= 31
			if not bd_ok:
				v_bday = v_bday.strip_edges()
				if not v_bday.is_empty() and not is_valid_iso_date(v_bday):
					if warnings < 5:
						push_warning("PatchRegistry: invalid birth_date '%s' for player %d in %s" % [v_bday, pid, tsv_path])
						warnings += 1
					v_bday = ""

		if v_name.is_empty() and v_first.is_empty() and v_last.is_empty() and v_bday.is_empty():
			continue

		if not v_name.is_empty() and v_first.is_empty() and v_last.is_empty():
			var sp := v_name.rfind(" ")
			if sp > 0:
				v_first = v_name.substr(0, sp).strip_edges()
				v_last = v_name.substr(sp + 1).strip_edges()
			else:
				v_first = ""
				v_last = v_name
		elif v_name.is_empty() and not v_first.is_empty() and not v_last.is_empty():
			v_name = v_first + " " + v_last

		pids[n] = pid
		p_name[n] = v_name
		p_first[n] = v_first
		p_last[n] = v_last
		p_bday[n] = v_bday
		if not has_names and (not v_name.is_empty() or not v_first.is_empty() or not v_last.is_empty()):
			has_names = true
		if not has_bdays and not v_bday.is_empty():
			has_bdays = true
		n += 1

	return {
		"count": n,
		"pids": pids,
		"name": p_name,
		"first": p_first,
		"last": p_last,
		"bday": p_bday,
		"has_names": has_names,
		"has_bdays": has_bdays,
	}


static func _merge_player_maps_inplace(dst: Dictionary, src: Dictionary) -> void:
	for pid in src.keys():
		var s: PackedStringArray = src[pid]
		if not dst.has(pid):
			dst[pid] = s
		else:
			var d: PackedStringArray = dst[pid]
			if not s[0].is_empty():
				d[0] = s[0]
			if not s[1].is_empty():
				d[1] = s[1]
			if not s[2].is_empty():
				d[2] = s[2]
			if not s[3].is_empty():
				d[3] = s[3]
			dst[pid] = d


# Parses players.tsv + players.json (players.json overrides players.tsv) into
# {int(id): PackedStringArray([name, firstname, lastname, birth_date])}.
static func parse_patch_players(patch_path: String) -> Dictionary:
	var out := {}
	var tsv_path := patch_path.path_join("players.tsv")
	if FileAccess.file_exists(tsv_path):
		_parse_players_tsv_into(tsv_path, out)
	var json_path := patch_path.path_join("players.json")
	if FileAccess.file_exists(json_path):
		_parse_players_json_into(json_path, out)
	return out


static func _parse_players_tsv_into(path: String, out: Dictionary) -> void:
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null:
		return
	var text := f.get_as_text()
	f.close()
	if text.is_empty():
		return
	# Strip UTF-8 BOM if present without copying full 6MB string unless needed.
	if text.unicode_at(0) == 0xFEFF:
		text = text.substr(1)

	var lines := text.split("\n")
	var col_id := -1
	var col_name := -1
	var col_first := -1
	var col_last := -1
	var col_bday := -1
	var header_found := false
	var line_count := lines.size()
	var warnings := 0

	for i in range(line_count):
		var line := lines[i]
		var llen := line.length()
		if llen == 0:
			continue
		if line.unicode_at(llen - 1) == 13: # '\r'
			line = line.substr(0, llen - 1)
			llen -= 1
			if llen == 0:
				continue
		if line.unicode_at(0) == 35: # '#'
			continue
		if not header_found:
			var trimmed_h := line.strip_edges()
			if trimmed_h.is_empty() or trimmed_h.begins_with("#"):
				continue
			var cols := line.split("\t")
			for ci in range(cols.size()):
				var cname := cols[ci].strip_edges().to_lower()
				if cname == "id":
					col_id = ci
				elif cname == "name":
					col_name = ci
				elif cname == "firstname":
					col_first = ci
				elif cname == "lastname":
					col_last = ci
				elif cname == "birth_date":
					col_bday = ci
			header_found = true
			if col_id < 0:
				push_warning("PatchRegistry: players.tsv missing required 'id' column: %s" % path)
				return
			continue

		var cells := line.split("\t")
		var ncells := cells.size()
		if col_id >= ncells:
			continue
		var raw_id := cells[col_id]
		if not raw_id.is_valid_int():
			raw_id = raw_id.strip_edges()
			if not raw_id.is_valid_int():
				if warnings < 5:
					push_warning("PatchRegistry: invalid player id '%s' in %s:%d" % [raw_id, path, i + 1])
					warnings += 1
				continue
		var pid := raw_id.to_int()
		if pid <= 0:
			if warnings < 5:
				push_warning("PatchRegistry: non-positive player id '%s' in %s:%d" % [raw_id, path, i + 1])
				warnings += 1
			continue

		var p_name := cells[col_name] if col_name >= 0 and col_name < ncells else ""
		var p_first := cells[col_first] if col_first >= 0 and col_first < ncells else ""
		var p_last := cells[col_last] if col_last >= 0 and col_last < ncells else ""
		var p_bday := cells[col_bday] if col_bday >= 0 and col_bday < ncells else ""

		if not p_name.is_empty() and (p_name.unicode_at(0) <= 32 or p_name.unicode_at(p_name.length() - 1) <= 32):
			p_name = p_name.strip_edges()
		if not p_first.is_empty() and (p_first.unicode_at(0) <= 32 or p_first.unicode_at(p_first.length() - 1) <= 32):
			p_first = p_first.strip_edges()
		if not p_last.is_empty() and (p_last.unicode_at(0) <= 32 or p_last.unicode_at(p_last.length() - 1) <= 32):
			p_last = p_last.strip_edges()
		if not p_bday.is_empty():
			if p_bday.unicode_at(0) <= 32 or p_bday.unicode_at(p_bday.length() - 1) <= 32:
				p_bday = p_bday.strip_edges()
			if not p_bday.is_empty():
				# Fast inline ISO YYYY-MM-DD validation (zero heap allocations).
				var valid_d := p_bday.length() == 10 \
					and p_bday.unicode_at(4) == 45 and p_bday.unicode_at(7) == 45
				if valid_d:
					var m_hi := p_bday.unicode_at(5) - 48
					var m_lo := p_bday.unicode_at(6) - 48
					var d_hi := p_bday.unicode_at(8) - 48
					var d_lo := p_bday.unicode_at(9) - 48
					var y0 := p_bday.unicode_at(0) - 48
					var y1 := p_bday.unicode_at(1) - 48
					var y2 := p_bday.unicode_at(2) - 48
					var y3 := p_bday.unicode_at(3) - 48
					var m := m_hi * 10 + m_lo
					var d := d_hi * 10 + d_lo
					valid_d = y0 >= 0 and y0 <= 9 and y1 >= 0 and y1 <= 9 \
						and y2 >= 0 and y2 <= 9 and y3 >= 0 and y3 <= 9 \
						and m_hi >= 0 and m_hi <= 9 and m_lo >= 0 and m_lo <= 9 \
						and d_hi >= 0 and d_hi <= 9 and d_lo >= 0 and d_lo <= 9 \
						and m >= 1 and m <= 12 and d >= 1 and d <= 31
				if not valid_d:
					if warnings < 5:
						push_warning("PatchRegistry: invalid birth_date '%s' for player %d in %s" % [p_bday, pid, path])
						warnings += 1
					p_bday = ""

		if p_name.is_empty() and p_first.is_empty() and p_last.is_empty() and p_bday.is_empty():
			continue

		# Synchronize name <-> firstname / lastname (§4.3)
		if not p_name.is_empty() and p_first.is_empty() and p_last.is_empty():
			var sp := p_name.rfind(" ")
			if sp > 0:
				p_first = p_name.substr(0, sp).strip_edges()
				p_last = p_name.substr(sp + 1).strip_edges()
			else:
				p_first = ""
				p_last = p_name
		elif p_name.is_empty() and not p_first.is_empty() and not p_last.is_empty():
			p_name = p_first + " " + p_last

		out[pid] = PackedStringArray([p_name, p_first, p_last, p_bday])


static func _parse_players_json_into(path: String, out: Dictionary) -> void:
	var parsed = JSON.parse_string(FileAccess.get_file_as_string(path))
	if typeof(parsed) != TYPE_DICTIONARY:
		push_warning("PatchRegistry: invalid JSON in %s" % path)
		return
	var players = (parsed as Dictionary).get("players", {})
	if typeof(players) != TYPE_DICTIONARY:
		return
	for raw_k in (players as Dictionary).keys():
		var ks := str(raw_k).strip_edges()
		if not ks.is_valid_int():
			continue
		var pid := int(ks)
		if pid <= 0:
			continue
		var entry = (players as Dictionary)[raw_k]
		if typeof(entry) != TYPE_DICTIONARY:
			continue
		var ed: Dictionary = entry
		var p_name := str(ed.get("name", "")).strip_edges()
		var p_first := str(ed.get("firstname", "")).strip_edges()
		var p_last := str(ed.get("lastname", "")).strip_edges()
		var p_bday := str(ed.get("birth_date", "")).strip_edges()

		if not p_bday.is_empty() and not is_valid_iso_date(p_bday):
			push_warning("PatchRegistry: invalid birth_date '%s' for player %d in %s" % [p_bday, pid, path])
			p_bday = ""

		if p_name.is_empty() and p_first.is_empty() and p_last.is_empty() and p_bday.is_empty():
			continue

		if not p_name.is_empty() and p_first.is_empty() and p_last.is_empty():
			var sp := p_name.rfind(" ")
			if sp > 0:
				p_first = p_name.substr(0, sp).strip_edges()
				p_last = p_name.substr(sp + 1).strip_edges()
			else:
				p_first = ""
				p_last = p_name
		elif p_name.is_empty() and not p_first.is_empty() and not p_last.is_empty():
			p_name = "%s %s" % [p_first, p_last]

		var rec: PackedStringArray
		if out.has(pid):
			rec = out[pid]
		else:
			rec = PackedStringArray(["", "", "", ""])
		if not p_name.is_empty():
			rec[0] = p_name
		if not p_first.is_empty():
			rec[1] = p_first
		if not p_last.is_empty():
			rec[2] = p_last
		if not p_bday.is_empty():
			rec[3] = p_bday
		out[pid] = rec


# ---------------------------------------------------------------------------
# apply_and_reload & helpers
# ---------------------------------------------------------------------------

func _apply_and_reload_impl(draft_order: Dictionary, clear_shell_state: bool) -> bool:
	# Always finish any running player-load job before mutating state.
	_finish_job_silently()
	# Rescan disk first so patches just added via PatchImporter are visible to _clean_load_order().
	_invalidate_loaded_state()
	_ensure_manifest_ready_impl()

	if not draft_order.is_empty():
		var cleaned := _clean_load_order(draft_order)
		if not PatchStore.save_order(_local_root.path_join(LOAD_ORDER_FILE), cleaned):
			return false
		_invalidate_loaded_state()
		PatchConflicts.clear_cache()
		_ensure_manifest_ready_impl()
	else:
		PatchConflicts.clear_cache()

	_ensure_players_ready_impl()
	_revision += 1

	var shell_script := load("res://scripts/data/shell_state.gd")
	if shell_script != null:
		if clear_shell_state:
			shell_script.call("clear")
		else:
			(shell_script.get("home_team") as Dictionary).clear()
			(shell_script.get("away_team") as Dictionary).clear()
			(shell_script.get("preview_team") as Dictionary).clear()
			(shell_script.get("kit_home") as Dictionary).clear()
			(shell_script.get("kit_away") as Dictionary).clear()
			(shell_script.get("match_package") as Dictionary).clear()

	for rel_script in [
		"res://scripts/data/tournament_names.gd",
		"res://scripts/data/league_regulations.gd",
		"res://scripts/career/career_competitions.gd",
		"res://scripts/career/career_berths.gd",
		"res://scripts/career/career_pyramids.gd",
		"res://scripts/career/career_europe.gd",
		"res://scripts/career/career_confederation.gd",
		"res://scripts/career/career_coefficients.gd",
		"res://scripts/career/career_country_coefficients.gd",
		"res://scripts/data/intl_calendar.gd",
	]:
		_call_script_static(rel_script, "reload")

	var tc_script := load("res://scripts/data/team_catalog.gd")
	if tc_script != null:
		var tc_shared = tc_script.call("shared")
		if tc_shared != null and tc_shared.has_method("reload_patches"):
			tc_shared.call("reload_patches")

	for cache_script in [
		"res://scripts/data/kit_catalog.gd",
		"res://scripts/data/kit_texture.gd",
		"res://scripts/ui/kit_thumbnail_3d.gd",
		"res://scripts/data/ui_assets.gd",
	]:
		_call_script_static(cache_script, "clear_cache")

	var main_loop := Engine.get_main_loop()
	if main_loop is SceneTree:
		var music := (main_loop as SceneTree).root.get_node_or_null("UiMusic")
		if music != null and music.has_method("reload_tracks"):
			music.call("reload_tracks")

	patches_reloaded.emit(_revision)
	return true


static func _call_script_static(script_path: String, method: String) -> void:
	if not ResourceLoader.exists(script_path):
		return
	var script_res := load(script_path)
	if script_res != null and script_res.has_method(method):
		script_res.call(method)


func _clean_load_order(draft: Dictionary) -> Dictionary:
	var valid_overlays := {}
	var valid_dbs := {BUILTIN_DATABASE_ID: true}
	for pid in _patches_by_id.keys():
		var p: Dictionary = _patches_by_id[pid]
		if str(p.get("status", "")) != "ok":
			continue
		if str(p.get("type", "")) == "overlay":
			valid_overlays[pid] = true
		elif str(p.get("type", "")) == "database":
			valid_dbs[pid] = true

	var active_db := str(draft.get("active_database", _active_database_id)).strip_edges()
	if not valid_dbs.has(active_db):
		active_db = BUILTIN_DATABASE_ID

	var enabled: Array[String] = []
	var seen := {}
	for raw in Array(draft.get("enabled_overlays", _enabled_overlays)):
		var pid := str(raw).strip_edges()
		if valid_overlays.has(pid) and not seen.has(pid):
			seen[pid] = true
			enabled.append(pid)

	var res_in: Dictionary = draft.get("conflict_resolutions", {}) \
		if typeof(draft.get("conflict_resolutions", null)) == TYPE_DICTIONARY else {}
	var clean_cat_order := {}
	var raw_cat_order = res_in.get("category_order", {})
	if typeof(raw_cat_order) == TYPE_DICTIONARY:
		for cat in (raw_cat_order as Dictionary).keys():
			var arr: Array[String] = []
			for raw_p in Array((raw_cat_order as Dictionary)[cat]):
				var pid := str(raw_p).strip_edges()
				if valid_overlays.has(pid) and not arr.has(pid):
					arr.append(pid)
			if not arr.is_empty():
				clean_cat_order[str(cat)] = arr

	var clean_items := {}
	var raw_items = res_in.get("items", {})
	if typeof(raw_items) == TYPE_DICTIONARY:
		for k in (raw_items as Dictionary).keys():
			var pid := str((raw_items as Dictionary)[k]).strip_edges()
			if valid_overlays.has(pid):
				clean_items[str(k)] = pid

	return {
		"version": PatchStore.LOAD_ORDER_VERSION,
		"active_database": active_db,
		"enabled_overlays": enabled,
		"conflict_resolutions": {
			"category_order": clean_cat_order,
			"items": clean_items,
		},
	}


static func _resolve_base_root(base_root: String) -> String:
	if not base_root.is_empty():
		return base_root
	var env_root := OS.get_environment("GPF_DATA_ROOT").strip_edges()
	if not env_root.is_empty():
		return env_root
	return "res://data"


static func canonical_tournament_id(comp_id: String, confederation: String = "") -> String:
	var raw := comp_id.strip_edges()
	if raw.is_empty():
		return ""
	var conf := confederation.strip_edges().to_upper()
	if not conf.is_empty():
		var prefixed := "%s:%s" % [conf, raw.to_upper()]
		if CONTINENTAL_ALIASES.has(prefixed):
			return str(CONTINENTAL_ALIASES[prefixed])
	var upper := raw.to_upper()
	if CONTINENTAL_ALIASES.has(upper):
		return str(CONTINENTAL_ALIASES[upper])
	return raw


static func normalize_hex_color(raw: String) -> String:
	var s := raw.strip_edges()
	if s.begins_with("#"):
		s = s.substr(1)
	if s.length() != 6:
		return ""
	for i in range(6):
		var c := s.unicode_at(i)
		var is_hex := (c >= 48 and c <= 57) or (c >= 65 and c <= 70) or (c >= 97 and c <= 102)
		if not is_hex:
			return ""
	return "#" + s.to_upper()


static func is_valid_iso_date(value: String) -> bool:
	if value.length() != 10:
		return false
	if value.unicode_at(4) != 45 or value.unicode_at(7) != 45:
		return false
	var y0 := value.unicode_at(0) - 48
	var y1 := value.unicode_at(1) - 48
	var y2 := value.unicode_at(2) - 48
	var y3 := value.unicode_at(3) - 48
	var m_hi := value.unicode_at(5) - 48
	var m_lo := value.unicode_at(6) - 48
	var d_hi := value.unicode_at(8) - 48
	var d_lo := value.unicode_at(9) - 48
	if y0 < 0 or y0 > 9 or y1 < 0 or y1 > 9 or y2 < 0 or y2 > 9 or y3 < 0 or y3 > 9 \
			or m_hi < 0 or m_hi > 9 or m_lo < 0 or m_lo > 9 or d_hi < 0 or d_hi > 9 or d_lo < 0 or d_lo > 9:
		return false
	var m := m_hi * 10 + m_lo
	var d := d_hi * 10 + d_lo
	return m >= 1 and m <= 12 and d >= 1 and d <= 31
