class_name KitCatalog
extends RefCounted
# Reads the kit specs imported from gf-ui-prototype (databases/default/kits.json,
# tools/import_prototype_kits.py). The file is optional: without it every team
# falls back to a plain kit built from its database colours, so the kit screen
# still works in a minimal data tree.

const FILE := "databases/default/kits.json"
const VERSION := 1
const KIT_IDS := ["main", "white", "black", "reserve"]
const KIT_LABELS := {
	"main": "HOME",
	"white": "AWAY",
	"black": "THIRD",
	"reserve": "FOURTH",
}
const FALLBACK_PALETTE := [
	Color(0.960784, 0.968627, 0.980392, 1.0),
	Color(0.090196, 0.105882, 0.247059, 1.0),
	Color(0.352941, 0.372549, 0.470588, 1.0),
	Color(0.113725, 0.129412, 0.219608, 1.0),
]

var error := ""
var available := false
var data_root := ""

var _teams := {}
var _loaded := false

# The kit file is ~1.9 MB; parsing it on every kit-screen open caused a visible
# hitch. The parsed teams object is immutable, so share it between instances.
static var _file_cache := {}
# Team select starts a worker for that parse while the player picks teams.
static var _warm_thread: Thread = null
static var _warm_owner: KitCatalog = null
static var _warm_path := ""
static var _warm_revision := -1
static var _warm_teams := {}


static func clear_cache() -> void:
	warm_join()
	_file_cache.clear()


func load_data_root(root: String = "") -> bool:
	error = ""
	available = false
	_teams.clear()
	_loaded = true
	PatchRegistry.ensure_manifest_ready()
	var rev := PatchRegistry.revision()
	data_root = root if not root.is_empty() else TeamCatalog.new().resolve_data_root()
	var path := data_root.path_join(FILE)
	var cache_key := "%s|rev:%d" % [path, rev]
	warm_join()
	if _file_cache.has(cache_key):
		_teams = _file_cache[cache_key]
		available = not _teams.is_empty()
		return true
	var base_teams: Dictionary = {}
	if FileAccess.file_exists(path):
		var parsed = _parse_teams(path)
		if not (parsed is Dictionary):
			error = "Kit specs could not be read: " + path
			return false
		base_teams = parsed
	var overrides := PatchRegistry.kit_spec_overrides()
	_teams = _merge_spec_overrides(base_teams, overrides)
	if not _teams.is_empty():
		_file_cache[cache_key] = _teams
	available = not _teams.is_empty()
	return true


# Keeps kits.json off the kit screen's first frame: the parse runs on a worker
# and the result is published to _file_cache from the main thread.
static func warm_async(root: String = "") -> void:
	if _warm_thread != null:
		return
	PatchRegistry.ensure_manifest_ready()
	var rev := PatchRegistry.revision()
	var resolved_root := root if not root.is_empty() else TeamCatalog.new().resolve_data_root()
	var path := resolved_root.path_join(FILE)
	var cache_key := "%s|rev:%d" % [path, rev]
	var overrides := PatchRegistry.kit_spec_overrides()
	if _file_cache.has(cache_key):
		return
	if not FileAccess.file_exists(path) and overrides.is_empty():
		return
	_warm_path = cache_key
	_warm_revision = rev
	_warm_teams = {}
	_warm_owner = KitCatalog.new()
	_warm_thread = Thread.new()
	_warm_thread.start(_warm_owner._warm_worker.bind(path, overrides))


# Main thread: adopt a running or finished warmup instead of parsing here.
static func warm_join() -> void:
	if _warm_owner != null:
		_warm_owner._warm_finish()


func _warm_worker(path: String, overrides: Dictionary) -> void:
	var base_teams: Variant = _parse_teams(path) if FileAccess.file_exists(path) else {}
	if base_teams is Dictionary:
		_warm_teams = _merge_spec_overrides(base_teams, overrides)
	call_deferred("_warm_finish")


func _warm_finish() -> void:
	if _warm_thread != null:
		_warm_thread.wait_to_finish()
		_warm_thread = null
	if not _warm_path.is_empty() and _warm_revision == PatchRegistry.revision() \
			and not _warm_teams.is_empty():
		_file_cache[_warm_path] = _warm_teams
	_warm_path = ""
	_warm_revision = -1
	_warm_teams = {}
	_warm_owner = null


static func _merge_spec_overrides(base_teams: Dictionary, overrides: Dictionary) -> Dictionary:
	if overrides.is_empty():
		return base_teams
	var merged := base_teams.duplicate()
	for raw_tid in overrides.keys():
		var tid_str := str(raw_tid)
		var patch_map: Dictionary = overrides[raw_tid]
		if patch_map.is_empty():
			continue
		if merged.has(tid_str) and merged[tid_str] is Dictionary:
			var existing_entry: Dictionary = merged[tid_str]
			var existing_kits: Array = existing_entry.get("kits", [])
			var by_id := {}
			var order: Array[String] = []
			for k in existing_kits:
				if k is Dictionary:
					var kid := str((k as Dictionary).get("id", "main"))
					if not by_id.has(kid):
						order.append(kid)
					by_id[kid] = k
			for kid in KIT_IDS:
				if patch_map.has(kid):
					if not by_id.has(kid):
						order.append(kid)
					by_id[kid] = patch_map[kid]
			for kid in patch_map.keys():
				var ks := str(kid)
				if not by_id.has(ks):
					order.append(ks)
				by_id[ks] = patch_map[kid]
			var out_kits: Array = []
			for kid in order:
				out_kits.append(by_id[kid])
			merged[tid_str] = {"kits": out_kits}
		else:
			merged[tid_str] = {"_partial": true, "_by_id": patch_map.duplicate(true)}
	return merged


# null means unreadable or invalid (the caller reports it); a valid file with an
# empty teams object parses to {} so the colour fallback still applies.
static func _parse_teams(path: String) -> Variant:
	if not FileAccess.file_exists(path):
		return null
	var text := FileAccess.get_file_as_string(path)
	if text.is_empty():
		return null
	var parsed = JSON.parse_string(text)
	if not (parsed is Dictionary):
		return null
	var teams = parsed.get("teams", {})
	return teams if teams is Dictionary else null


func is_loaded() -> bool:
	return _loaded


func teams_count() -> int:
	return _teams.size()


func kits_for(team: Dictionary) -> Array:
	if not _loaded:
		load_data_root()
	var raw_id = team.get("id", team.get("database_id", 0))
	var team_id := int(raw_id) if raw_id != null else 0
	var tm_id := str(team.get("tm_id", "")).strip_edges()
	if tm_id.is_empty() and team_id > 0:
		tm_id = str(team_id)
	if team_id <= 0 and tm_id.is_valid_int():
		team_id = int(tm_id)

	var result: Array = []
	if not tm_id.is_empty() and _teams.has(tm_id):
		var entry = _teams[tm_id]
		if entry is Dictionary:
			if bool((entry as Dictionary).get("_partial", false)):
				var by_id: Dictionary = (entry as Dictionary).get("_by_id", {})
				for base_kit in default_kits(team):
					var kid := str((base_kit as Dictionary).get("id", "main"))
					if by_id.has(kid) and by_id[kid] is Dictionary:
						result.append(_normalize_kit(by_id[kid]))
					else:
						result.append(base_kit)
			else:
				var kits = (entry as Dictionary).get("kits", [])
				if kits is Array and not kits.is_empty():
					for kit in kits:
						if kit is Dictionary:
							result.append(_normalize_kit(kit))
	if result.is_empty():
		result = default_kits(team)

	# Unified final enrichment pass: attach custom PNG kit texture_path + mtime
	# across every branch (base kits.json, patch kits.json, and default_kits fallback).
	if team_id > 0:
		for kit in result:
			if not (kit is Dictionary):
				continue
			var kid := str((kit as Dictionary).get("id", ""))
			if kid.is_empty():
				continue
			var tex_info := PatchRegistry.resolve_kit_texture(team_id, kid)
			if not tex_info.is_empty():
				(kit as Dictionary)["texture_path"] = str(tex_info.get("path", ""))
				(kit as Dictionary)["texture_mtime"] = int(tex_info.get("mtime", 0))
	return result


func default_kit(team: Dictionary, index: int) -> Dictionary:
	var kits := kits_for(team)
	return kits[clampi(index, 0, kits.size() - 1)]


func default_away_kit(team: Dictionary, opponent_kit: Dictionary) -> Dictionary:
	var kits := kits_for(team)
	return kits[default_away_index(kits, opponent_kit)]


func default_away_index(kits: Array, opponent_kit: Dictionary) -> int:
	if kits.is_empty():
		return 0
	var main_index := kit_index(kits, "main")
	if opponent_kit.is_empty():
		return main_index if main_index >= 0 else 0
	var scores: Array[float] = []
	var best := -1.0
	var best_index := 0
	for index in kits.size():
		var score := _contrast(kits[index], opponent_kit)
		scores.append(score)
		if score > best:
			best = score
			best_index = index
	# Keep the away team's home (main) shirt when it is distinct enough from
	# the home side; only fall back to the most contrasting strip otherwise.
	if main_index >= 0 and scores[main_index] >= best * 0.72:
		return main_index
	return best_index


func _contrast(first: Dictionary, second: Dictionary) -> float:
	var first_shirt := _parse_color(str(first.get("shirt", "")), Color.WHITE)
	var second_shirt := _parse_color(str(second.get("shirt", "")), Color.WHITE)
	var first_shorts := _parse_color(str(first.get("shorts", "")), Color.WHITE)
	var second_shorts := _parse_color(str(second.get("shorts", "")), Color.WHITE)
	var shirt_distance := Vector3(
		first_shirt.r - second_shirt.r,
		first_shirt.g - second_shirt.g,
		first_shirt.b - second_shirt.b
	).length() / sqrt(3.0)
	var shorts_distance := Vector3(
		first_shorts.r - second_shorts.r,
		first_shorts.g - second_shorts.g,
		first_shorts.b - second_shorts.b
	).length() / sqrt(3.0)
	var luminance := absf(first_shirt.get_luminance() - second_shirt.get_luminance())
	return shirt_distance * 0.7 + shorts_distance * 0.15 + luminance * 0.15


func kit_index(kits: Array, kit_id: String) -> int:
	for index in kits.size():
		if str((kits[index] as Dictionary).get("id", "")) == kit_id:
			return index
	return -1


func default_index(side: int) -> int:
	return 0 if side == 0 else 1


func default_kits(team: Dictionary) -> Array:
	var first := _parse_color(str(team.get("color1", "")), FALLBACK_PALETTE[0])
	var second := _parse_color(str(team.get("color2", "")), FALLBACK_PALETTE[1])
	return [
		_kit("main", first, second, "plain", null),
		_kit("white", FALLBACK_PALETTE[0], first, "plain", null),
		_kit("black", FALLBACK_PALETTE[1], first, "plain", null),
		_kit("reserve", second, first, "plain", null),
	]


func _normalize_kit(kit: Dictionary) -> Dictionary:
	var id := str(kit.get("id", "main"))
	if not KIT_IDS.has(id):
		id = "main"
	var shirt := _color_string(kit.get("shirt"), FALLBACK_PALETTE[0])
	var shorts := _color_string(kit.get("shorts"), FALLBACK_PALETTE[1])
	var socks_raw = kit.get("socks", null)
	var socks := _color_string(socks_raw, _parse_color(shirt, FALLBACK_PALETTE[0])) \
		if socks_raw != null and not str(socks_raw).strip_edges().is_empty() else shirt
	var pattern := str(kit.get("pattern", "plain"))
	if not ["plain", "stripes", "halves", "hoops", "sash"].has(pattern):
		pattern = "plain"
	var pattern_color = kit.get("pattern_color", null)
	if pattern == "plain" or pattern_color == null:
		pattern_color = null
	else:
		pattern_color = _color_string(pattern_color, FALLBACK_PALETTE[3])
	return {
		"id": id,
		"label": str(KIT_LABELS.get(id, id.to_upper())),
		"shirt": shirt,
		"shorts": shorts,
		"socks": socks,
		"pattern": pattern,
		"pattern_color": pattern_color,
	}


func _kit(id: String, shirt: Color, shorts: Color, pattern: String,
		pattern_color, socks = null) -> Dictionary:
	var socks_color: Color = socks if socks is Color else shirt
	return {
		"id": id,
		"label": str(KIT_LABELS.get(id, id.to_upper())),
		"shirt": shirt.to_html(false),
		"shorts": shorts.to_html(false),
		"socks": socks_color.to_html(false),
		"pattern": pattern,
		"pattern_color": pattern_color,
	}


func _color_string(value, fallback: Color) -> String:
	if value is Color:
		return (value as Color).to_html(false)
	var text := str(value).strip_edges()
	if text.begins_with("#") and (text.length() == 7 or text.length() == 9):
		return text.trim_prefix("#").substr(0, 6).to_upper()
	return _parse_color(text, fallback).to_html(false)


func _parse_color(value: String, fallback: Color) -> Color:
	var text := value.strip_edges()
	if text.is_empty():
		return fallback
	if not text.begins_with("#"):
		text = "#" + text
	return Color.from_string(text, fallback)
