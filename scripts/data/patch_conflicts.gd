class_name PatchConflicts
extends RefCounted
# Strictly transitive conflict computation and priority resolution for K >= 2
# active cosmetic overlays across 9 independent categories.
#
# Priority hierarchy (TOP -> BOTTOM):
#   1. resolutions.items["<category>:<item_key>"]   (highest: explicit pin)
#   2. resolutions.category_order[category]         (category total order)
#   3. enabled_overlays                             (global load order, index 0 = highest)

const CATEGORIES: Array[String] = [
	"tournaments",
	"tournament_logos",
	"teams",
	"emblems",
	"kits_spec",
	"kits_texture",
	"players",
	"faces",
	"music",
]

const TOURNAMENT_FIELDS := ["name", "short_name"]
const TEAM_FIELDS := ["name", "shortname", "stadium_name", "color1", "color2"]
const PLAYER_FIELDS := ["name", "firstname", "lastname", "birth_date"]

# Cache of per-patch extracted item-key indices keyed by "<path>|<mtime_sig>".
static var _index_cache := {}


static func clear_cache() -> void:
	_index_cache.clear()


static func resolve_winner(
	category: String,
	item_key: String,
	candidates: Array[String],
	enabled_overlays: Array[String],
	resolutions: Dictionary
) -> String:
	if candidates.is_empty():
		return ""
	if candidates.size() == 1:
		return candidates[0]
	var ordered := merge_priority(category, item_key, candidates, enabled_overlays, resolutions)
	return ordered[ordered.size() - 1]


# Returns candidates ordered from LOWEST priority to HIGHEST priority, so
# applying layers in returned order leaves the winner on top (last element).
static func merge_priority(
	category: String,
	item_key: String,
	candidates: Array[String],
	enabled_overlays: Array[String],
	resolutions: Dictionary
) -> Array[String]:
	if candidates.size() <= 1:
		return candidates.duplicate()

	var items_map: Dictionary = resolutions.get("items", {}) \
		if typeof(resolutions.get("items", null)) == TYPE_DICTIONARY else {}
	var cat_orders: Dictionary = resolutions.get("category_order", {}) \
		if typeof(resolutions.get("category_order", null)) == TYPE_DICTIONARY else {}
	var cat_order: Array = cat_orders.get(category, []) \
		if typeof(cat_orders.get(category, null)) == TYPE_ARRAY else []

	var pinned := str(items_map.get("%s:%s" % [category, item_key], ""))

	# Precompute O(1) index maps for strict total ordering.
	var cat_pos := {}
	for i in range(cat_order.size()):
		cat_pos[str(cat_order[i])] = i
	var global_pos := {}
	for i in range(enabled_overlays.size()):
		global_pos[str(enabled_overlays[i])] = i

	var dedup: Array[String] = []
	var seen := {}
	for c in candidates:
		if not seen.has(c):
			seen[c] = true
			dedup.append(c)

	# Sort ascending from LOWEST priority (largest rank) to HIGHEST priority (smallest rank).
	dedup.sort_custom(func(a: String, b: String) -> bool:
		return _priority_compare_lower_first(a, b, pinned, cat_pos, global_pos)
	)
	return dedup


static func _priority_compare_lower_first(
	a: String,
	b: String,
	pinned: String,
	cat_pos: Dictionary,
	global_pos: Dictionary
) -> bool:
	var ra := _rank_tuple(a, pinned, cat_pos, global_pos)
	var rb := _rank_tuple(b, pinned, cat_pos, global_pos)
	# Larger tier / index = LOWER priority -> comes FIRST in merge_priority.
	if int(ra[0]) != int(rb[0]):
		return int(ra[0]) > int(rb[0])
	if int(ra[1]) != int(rb[1]):
		return int(ra[1]) > int(rb[1])
	return a > b


static func _rank_tuple(
	patch_id: String,
	pinned: String,
	cat_pos: Dictionary,
	global_pos: Dictionary
) -> Array:
	if not pinned.is_empty() and patch_id == pinned:
		return [0, 0]
	if cat_pos.has(patch_id):
		return [1, int(cat_pos[patch_id])]
	if global_pos.has(patch_id):
		return [2, int(global_pos[patch_id])]
	return [3, 0]


static func compute(
	patches_by_id: Dictionary,
	enabled_overlays: Array[String],
	resolutions: Dictionary
) -> Dictionary:
	var by_patch := {}
	var categories := {}
	for cat in CATEGORIES:
		categories[cat] = {"count": 0, "items": {}}

	var active: Array[String] = []
	for pid in enabled_overlays:
		if patches_by_id.has(pid):
			var p: Dictionary = patches_by_id[pid]
			if str(p.get("status", "")) == "ok" and str(p.get("type", "")) == "overlay":
				active.append(pid)
				by_patch[pid] = 0

	if active.size() < 2:
		return {"total": 0, "by_patch": by_patch, "categories": categories}

	# Load/cache key indices for each active overlay.
	var indices := {}
	for pid in active:
		indices[pid] = _patch_index(patches_by_id[pid])

	var total := 0

	# Field-merged text categories: conflict ONLY when 2+ patches specify the same non-empty field.
	for cat in ["tournaments", "teams", "players"]:
		total += _compute_field_category(cat, active, indices, enabled_overlays, resolutions, categories, by_patch)

	# Whole-item / file categories: conflict when 2+ patches provide the same item_key.
	for cat in ["tournament_logos", "emblems", "kits_spec", "kits_texture", "faces", "music"]:
		total += _compute_key_category(cat, active, indices, enabled_overlays, resolutions, categories, by_patch)

	return {
		"total": total,
		"by_patch": by_patch,
		"categories": categories,
	}


static func _compute_field_category(
	cat: String,
	active: Array[String],
	indices: Dictionary,
	enabled_overlays: Array[String],
	resolutions: Dictionary,
	categories: Dictionary,
	by_patch: Dictionary
) -> int:
	# item_key -> {field_name -> Array[String] of patch_ids}
	var per_item := {}
	for pid in active:
		var cat_map: Dictionary = (indices[pid] as Dictionary).get(cat, {})
		for item_key in cat_map.keys():
			var fields_mask: int = int(cat_map[item_key])
			if fields_mask == 0:
				continue
			if not per_item.has(item_key):
				per_item[item_key] = {}
			var fm: Dictionary = per_item[item_key]
			fm[pid] = fields_mask

	var cat_items: Dictionary = (categories[cat] as Dictionary)["items"]
	var count := 0
	var field_names := _field_names_for(cat)

	for item_key in per_item.keys():
		var fm: Dictionary = per_item[item_key]
		if fm.size() < 2:
			continue
		# Check bitmask intersections across all pairs in fm.
		var conflicting_fields: Array[String] = []
		var conflicting_patch_set := {}
		for bit_idx in range(field_names.size()):
			var bit := 1 << bit_idx
			var holders: Array[String] = []
			for pid in fm.keys():
				if (int(fm[pid]) & bit) != 0:
					holders.append(str(pid))
			if holders.size() >= 2:
				conflicting_fields.append(field_names[bit_idx])
				for h in holders:
					conflicting_patch_set[h] = true

		if conflicting_fields.is_empty():
			continue

		var cands: Array[String] = []
		for pid in active:
			if conflicting_patch_set.has(pid):
				cands.append(pid)
		var winner := resolve_winner(cat, str(item_key), cands, enabled_overlays, resolutions)
		cat_items[str(item_key)] = {
			"candidates": cands,
			"winner": winner,
			"fields": conflicting_fields,
		}
		count += 1
		for pid in cands:
			by_patch[pid] = int(by_patch.get(pid, 0)) + 1

	(categories[cat] as Dictionary)["count"] = count
	return count


static func _compute_key_category(
	cat: String,
	active: Array[String],
	indices: Dictionary,
	enabled_overlays: Array[String],
	resolutions: Dictionary,
	categories: Dictionary,
	by_patch: Dictionary
) -> int:
	var per_item := {}
	for pid in active:
		var cat_set: Dictionary = (indices[pid] as Dictionary).get(cat, {})
		for item_key in cat_set.keys():
			if not per_item.has(item_key):
				per_item[item_key] = [] as Array[String]
			(per_item[item_key] as Array[String]).append(pid)

	var cat_items: Dictionary = (categories[cat] as Dictionary)["items"]
	var count := 0
	for item_key in per_item.keys():
		var cands: Array[String] = per_item[item_key]
		if cands.size() < 2:
			continue
		var winner := resolve_winner(cat, str(item_key), cands, enabled_overlays, resolutions)
		cat_items[str(item_key)] = {
			"candidates": cands,
			"winner": winner,
			"fields": [] as Array[String],
		}
		count += 1
		for pid in cands:
			by_patch[pid] = int(by_patch.get(pid, 0)) + 1

	(categories[cat] as Dictionary)["count"] = count
	return count


static func _field_names_for(cat: String) -> Array[String]:
	if cat == "tournaments":
		return ["name", "short_name", "label"]
	if cat == "teams":
		return ["name", "shortname", "stadium_name", "color1", "color2"]
	if cat == "players":
		return ["name", "firstname", "lastname", "birth_date"]
	return []


static func _patch_index(patch_info: Dictionary) -> Dictionary:
	var patch_path := str(patch_info.get("path", ""))
	var sig := _mtime_signature(patch_path, str(patch_info.get("music_mode", "append")))
	var cache_key := "%s|%s" % [patch_path, sig]
	if _index_cache.has(cache_key):
		return _index_cache[cache_key]

	var idx := {
		"tournaments": _index_tournaments(patch_path),
		"tournament_logos": _index_tournament_logos(patch_path),
		"teams": _index_teams(patch_path),
		"emblems": _index_png_dir(patch_path.path_join("emblems")),
		"kits_spec": _index_kits_spec(patch_path),
		"kits_texture": _index_kits_texture(patch_path),
		"players": _index_players(patch_path),
		"faces": _index_png_dir(patch_path.path_join("faces")),
		"music": _index_music(patch_path, str(patch_info.get("music_mode", "append"))),
	}
	_index_cache[cache_key] = idx
	return idx


static func _mtime_signature(patch_path: String, music_mode: String) -> String:
	var parts := PackedStringArray([music_mode])
	for rel in [
		"patch.json", "tournaments.json", "teams.json", "kits.json",
		"players.tsv", "players.json", "emblems", "tournaments", "faces", "kits", "music",
	]:
		var full := patch_path.path_join(rel)
		if FileAccess.file_exists(full) or DirAccess.dir_exists_absolute(full):
			parts.append("%s:%d" % [rel, int(FileAccess.get_modified_time(full))])
	return "|".join(parts)


static func _index_tournaments(patch_path: String) -> Dictionary:
	var out := {}
	var p := patch_path.path_join("tournaments.json")
	if not FileAccess.file_exists(p):
		return out
	var parsed = JSON.parse_string(FileAccess.get_file_as_string(p))
	if typeof(parsed) != TYPE_DICTIONARY:
		return out
	var d: Dictionary = parsed
	var tourns = d.get("tournaments", {})
	if typeof(tourns) == TYPE_DICTIONARY:
		for raw_k in (tourns as Dictionary).keys():
			var entry = (tourns as Dictionary)[raw_k]
			if typeof(entry) != TYPE_DICTIONARY:
				continue
			var cid := PatchRegistry.canonical_tournament_id(str(raw_k))
			var mask := 0
			if not str((entry as Dictionary).get("name", "")).strip_edges().is_empty():
				mask |= 1
			if not str((entry as Dictionary).get("short_name", "")).strip_edges().is_empty():
				mask |= 2
			if mask != 0:
				out[cid] = int(out.get(cid, 0)) | mask
	var confs = d.get("confederations", {})
	if typeof(confs) == TYPE_DICTIONARY:
		for raw_c in (confs as Dictionary).keys():
			if not str((confs as Dictionary)[raw_c]).strip_edges().is_empty():
				var ck := "conf:%s" % str(raw_c).strip_edges().to_upper()
				out[ck] = int(out.get(ck, 0)) | 4
	return out


static func _index_teams(patch_path: String) -> Dictionary:
	var out := {}
	var p := patch_path.path_join("teams.json")
	if not FileAccess.file_exists(p):
		return out
	var parsed = JSON.parse_string(FileAccess.get_file_as_string(p))
	if typeof(parsed) != TYPE_DICTIONARY:
		return out
	var teams = (parsed as Dictionary).get("teams", {})
	if typeof(teams) != TYPE_DICTIONARY:
		return out
	for raw_k in (teams as Dictionary).keys():
		var entry = (teams as Dictionary)[raw_k]
		if typeof(entry) != TYPE_DICTIONARY:
			continue
		var ed: Dictionary = entry
		var mask := 0
		if not str(ed.get("name", "")).strip_edges().is_empty():
			mask |= 1
		if not str(ed.get("shortname", "")).strip_edges().is_empty():
			mask |= 2
		if not str(ed.get("stadium_name", "")).strip_edges().is_empty():
			mask |= 4
		if not PatchRegistry.normalize_hex_color(str(ed.get("color1", ""))).is_empty():
			mask |= 8
		if not PatchRegistry.normalize_hex_color(str(ed.get("color2", ""))).is_empty():
			mask |= 16
		if mask != 0:
			out[str(raw_k).strip_edges()] = mask
	return out


static func _index_kits_spec(patch_path: String) -> Dictionary:
	var out := {}
	var p := patch_path.path_join("kits.json")
	if not FileAccess.file_exists(p):
		return out
	var parsed = JSON.parse_string(FileAccess.get_file_as_string(p))
	if typeof(parsed) != TYPE_DICTIONARY:
		return out
	var teams = (parsed as Dictionary).get("teams", {})
	if typeof(teams) != TYPE_DICTIONARY:
		return out
	for raw_tid in (teams as Dictionary).keys():
		var t_entry = (teams as Dictionary)[raw_tid]
		if typeof(t_entry) != TYPE_DICTIONARY:
			continue
		var kits_arr = (t_entry as Dictionary).get("kits", [])
		if typeof(kits_arr) != TYPE_ARRAY:
			continue
		var tid := str(raw_tid).strip_edges()
		for k in (kits_arr as Array):
			if typeof(k) != TYPE_DICTIONARY:
				continue
			var kit_id := str((k as Dictionary).get("id", "")).strip_edges()
			if not kit_id.is_empty():
				out["%s:%s" % [tid, kit_id]] = true
	return out


static func _index_kits_texture(patch_path: String) -> Dictionary:
	var out := {}
	var kits_dir := patch_path.path_join("kits")
	if not DirAccess.dir_exists_absolute(kits_dir):
		return out
	var dir := DirAccess.open(kits_dir)
	if dir == null:
		return out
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
				var kid := fname.get_basename()
				out["%s:%s" % [tid, kid]] = true
		sub.list_dir_end()
	dir.list_dir_end()
	return out


static func _index_tournament_logos(patch_path: String) -> Dictionary:
	var out := {}
	var tdir := patch_path.path_join("tournaments")
	if not DirAccess.dir_exists_absolute(tdir):
		return out
	var dir := DirAccess.open(tdir)
	if dir == null:
		return out
	dir.list_dir_begin()
	while true:
		var fname := dir.get_next()
		if fname.is_empty():
			break
		if not dir.current_is_dir() and fname.to_lower().ends_with(".png"):
			var base := fname.get_basename()
			if base.ends_with("_outline"):
				base = base.substr(0, base.length() - 8)
			if not base.is_empty():
				out[base] = true
	dir.list_dir_end()
	return out


static func _index_png_dir(abs_dir: String) -> Dictionary:
	var out := {}
	if not DirAccess.dir_exists_absolute(abs_dir):
		return out
	var dir := DirAccess.open(abs_dir)
	if dir == null:
		return out
	dir.list_dir_begin()
	while true:
		var fname := dir.get_next()
		if fname.is_empty():
			break
		if not dir.current_is_dir() and fname.to_lower().ends_with(".png"):
			var base := fname.get_basename()
			if not base.is_empty():
				out[base] = true
	dir.list_dir_end()
	return out


static func _index_players(patch_path: String) -> Dictionary:
	var out := {}
	var parsed := PatchRegistry.parse_patch_players(patch_path)
	for pid in parsed.keys():
		var rec: PackedStringArray = parsed[pid]
		var mask := 0
		if not rec[0].is_empty():
			mask |= 1
		if not rec[1].is_empty():
			mask |= 2
		if not rec[2].is_empty():
			mask |= 4
		if not rec[3].is_empty():
			mask |= 8
		if mask != 0:
			out[str(pid)] = mask
	return out


static func _index_music(patch_path: String, music_mode: String) -> Dictionary:
	if music_mode != "replace":
		return {}
	var mdir := patch_path.path_join("music")
	if not DirAccess.dir_exists_absolute(mdir):
		return {}
	var dir := DirAccess.open(mdir)
	if dir == null:
		return {}
	var has_mp3 := false
	dir.list_dir_begin()
	while true:
		var fname := dir.get_next()
		if fname.is_empty():
			break
		if not dir.current_is_dir() and fname.to_lower().ends_with(".mp3"):
			has_mp3 = true
			break
	dir.list_dir_end()
	return {"replace": true} if has_mp3 else {}
