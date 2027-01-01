class_name PatchStore
extends RefCounted
# File-system and validation layer for the two-tier patch system (DB datapacks
# + cosmetic overlays). Pure RefCounted with zero autoload or UI dependencies.

const FORMAT_VERSION := 1
const LOAD_ORDER_VERSION := 1
const BUILTIN_DATABASE_ID := "builtin:clean"
const REQUIRED_DB_TABLES := ["countries", "leagues", "teams", "players"]
const HASH_CHUNK_BYTES := 65536
const VALID_TYPES := ["overlay", "database"]
const VALID_MUSIC_MODES := ["append", "replace"]

static var _id_regex: RegEx = null


static func _get_id_regex() -> RegEx:
	if _id_regex == null:
		_id_regex = RegEx.new()
		_id_regex.compile("^[a-z0-9][a-z0-9._-]{1,63}$")
	return _id_regex


static func is_valid_patch_id(patch_id: String) -> bool:
	return _get_id_regex().search(patch_id) != null


static func cleanup_temp_dirs(local_root: String) -> void:
	if local_root.is_empty() or not DirAccess.dir_exists_absolute(local_root):
		return
	var dir := DirAccess.open(local_root)
	if dir == null:
		return
	var tmp_dirs: Array[String] = []
	var bak_dirs: Array[String] = []
	dir.list_dir_begin()
	while true:
		var entry := dir.get_next()
		if entry.is_empty():
			break
		if entry == "." or entry == "..":
			continue
		if dir.current_is_dir():
			if entry.begins_with(".tmp_"):
				tmp_dirs.append(entry)
			elif entry.begins_with(".bak_"):
				bak_dirs.append(entry)
	dir.list_dir_end()

	for tmp_name in tmp_dirs:
		_remove_dir_recursive(local_root.path_join(tmp_name))

	for bak_name in bak_dirs:
		var bak_path := local_root.path_join(bak_name)
		var target_name := _extract_bak_target_name(bak_name)
		if not target_name.is_empty():
			var target_path := local_root.path_join(target_name)
			if not DirAccess.dir_exists_absolute(target_path):
				var err := DirAccess.rename_absolute(bak_path, target_path)
				if err == OK:
					push_warning("PatchStore: restored orphaned backup '%s' -> '%s'" % [bak_name, target_name])
				else:
					push_warning("PatchStore: orphaned backup '%s' could not be restored (err %d)" % [bak_name, err])
				continue
		push_warning("PatchStore: removing stale backup directory '%s'" % bak_name)
		_remove_dir_recursive(bak_path)


static func _extract_bak_target_name(bak_name: String) -> String:
	# Format: .bak_<target>_<ticks>
	if not bak_name.begins_with(".bak_"):
		return ""
	var body := bak_name.substr(5)
	var last_us := body.rfind("_")
	if last_us <= 0:
		return ""
	var suffix := body.substr(last_us + 1)
	if not suffix.is_valid_int():
		return ""
	var candidate := body.substr(0, last_us)
	if candidate.begins_with(".") or candidate.contains("/") or candidate.contains("\\"):
		return ""
	return candidate


static func _remove_dir_recursive(abs_path: String) -> bool:
	if not DirAccess.dir_exists_absolute(abs_path):
		return true
	var dir := DirAccess.open(abs_path)
	if dir == null:
		return false
	var subdirs: Array[String] = []
	var files: Array[String] = []
	dir.list_dir_begin()
	while true:
		var name := dir.get_next()
		if name.is_empty():
			break
		if name == "." or name == "..":
			continue
		if dir.current_is_dir():
			subdirs.append(name)
		else:
			files.append(name)
	dir.list_dir_end()
	for f in files:
		DirAccess.remove_absolute(abs_path.path_join(f))
	for sub in subdirs:
		_remove_dir_recursive(abs_path.path_join(sub))
	return DirAccess.remove_absolute(abs_path) == OK


static func validate_patch_dir(dir_path: String, source_id: String, read_only: bool) -> Dictionary:
	var norm_dir := dir_path.simplify_path()
	var info := {
		"id": "",
		"name": norm_dir.get_file(),
		"version": "",
		"author": "",
		"description": "",
		"type": "",
		"music_mode": "append",
		"compatible_datapacks": ["*"],
		"path": norm_dir,
		"source_id": source_id,
		"read_only": read_only,
		"status": "error",
		"error_message": "",
		"duplicate_warning": "",
		"counts": {},
	}
	var manifest_path := norm_dir.path_join("patch.json")
	if not FileAccess.file_exists(manifest_path):
		info["error_message"] = UiText.t("patches.err.missing_manifest")
		return info

	var raw_text := FileAccess.get_file_as_string(manifest_path)
	if raw_text.is_empty():
		info["error_message"] = UiText.t("patches.err.empty_manifest")
		return info

	var parsed = JSON.parse_string(raw_text)
	if typeof(parsed) != TYPE_DICTIONARY:
		info["error_message"] = UiText.t("patches.err.invalid_manifest_json")
		return info
	var data: Dictionary = parsed

	var fmt = data.get("format_version", -1)
	if (typeof(fmt) != TYPE_INT and typeof(fmt) != TYPE_FLOAT) or int(fmt) != FORMAT_VERSION or float(fmt) != float(FORMAT_VERSION):
		info["error_message"] = UiText.t("patches.err.unsupported_format_version", {
			"version": str(fmt),
			"expected": FORMAT_VERSION,
		})
		return info

	var pid := str(data.get("id", "")).strip_edges()
	if not is_valid_patch_id(pid):
		info["error_message"] = UiText.t("patches.err.invalid_patch_id_regex", {
			"id": pid,
			"pattern": "^[a-z0-9][a-z0-9._-]{1,63}$",
		})
		return info
	info["id"] = pid

	var pname := str(data.get("name", "")).strip_edges()
	if pname.is_empty():
		info["error_message"] = UiText.t("patches.err.missing_name")
		return info
	info["name"] = pname

	var ptype := str(data.get("type", "")).strip_edges()
	if not VALID_TYPES.has(ptype):
		info["error_message"] = UiText.t("patches.err.invalid_patch_type_expected", {"type": ptype})
		return info
	info["type"] = ptype

	info["version"] = str(data.get("version", "0.0.0")).strip_edges()
	info["author"] = str(data.get("author", "")).strip_edges()
	info["description"] = str(data.get("description", "")).strip_edges()

	var music_mode := str(data.get("music_mode", "append")).strip_edges()
	if not VALID_MUSIC_MODES.has(music_mode):
		info["error_message"] = UiText.t("patches.err.invalid_music_mode_expected", {"mode": music_mode})
		return info
	info["music_mode"] = music_mode

	var compat_raw = data.get("compatible_datapacks", ["*"])
	if typeof(compat_raw) != TYPE_ARRAY:
		info["error_message"] = UiText.t("patches.err.compat_array_strings")
		return info
	var compat: Array[String] = []
	for item in (compat_raw as Array):
		var s := str(item).strip_edges()
		if not s.is_empty():
			compat.append(s)
	if compat.is_empty():
		compat.append("*")
	info["compatible_datapacks"] = compat

	if ptype == "database":
		var db_err := _validate_database_file(norm_dir.path_join("database/open_football.sqlite"))
		if not db_err.is_empty():
			info["error_message"] = db_err
			return info

	info["counts"] = _collect_lightweight_counts(norm_dir)
	info["status"] = "ok"
	return info


static func _validate_database_file(db_path: String) -> String:
	if not FileAccess.file_exists(db_path):
		return UiText.t("patches.err.missing_db_file")
	var reader := SqliteReader.new()
	if not reader.open(db_path):
		var err := reader.error
		reader.close()
		return UiText.t("patches.err.invalid_sqlite", {"error": err})
	for table_name in REQUIRED_DB_TABLES:
		if not reader.has_table(table_name):
			reader.close()
			return UiText.t("patches.err.db_missing_table", {"table": table_name})
	var leagues := reader.select_all("leagues", PackedStringArray(["id"]))
	var read_err := reader.error
	reader.close()
	if not read_err.is_empty():
		return UiText.t("patches.err.db_leagues_read", {"error": read_err})
	if leagues.is_empty():
		return UiText.t("patches.err.db_empty_leagues")
	return ""


static func _collect_lightweight_counts(patch_dir: String) -> Dictionary:
	# Keep Phase 1 fast (< 10 ms): count files/presence only; never parse players.tsv here.
	var counts := {
		"has_tournaments": FileAccess.file_exists(patch_dir.path_join("tournaments.json")),
		"has_teams": FileAccess.file_exists(patch_dir.path_join("teams.json")),
		"has_players": FileAccess.file_exists(patch_dir.path_join("players.tsv"))
			or FileAccess.file_exists(patch_dir.path_join("players.json")),
		"has_kits_spec": FileAccess.file_exists(patch_dir.path_join("kits.json")),
		"emblems": _count_ext_in_dir(patch_dir.path_join("emblems"), ".png"),
		"tournament_logos": _count_ext_in_dir(patch_dir.path_join("tournaments"), ".png"),
		"faces": _count_ext_in_dir(patch_dir.path_join("faces"), ".png"),
		"kits_texture": _count_kit_textures(patch_dir.path_join("kits")),
		"music": _count_ext_in_dir(patch_dir.path_join("music"), ".mp3"),
	}
	return counts


static func _count_ext_in_dir(abs_dir: String, ext: String) -> int:
	if not DirAccess.dir_exists_absolute(abs_dir):
		return 0
	var dir := DirAccess.open(abs_dir)
	if dir == null:
		return 0
	var count := 0
	dir.list_dir_begin()
	while true:
		var name := dir.get_next()
		if name.is_empty():
			break
		if not dir.current_is_dir() and name.to_lower().ends_with(ext):
			count += 1
	dir.list_dir_end()
	return count


static func _count_kit_textures(kits_dir: String) -> int:
	if not DirAccess.dir_exists_absolute(kits_dir):
		return 0
	var dir := DirAccess.open(kits_dir)
	if dir == null:
		return 0
	var total := 0
	dir.list_dir_begin()
	while true:
		var sub := dir.get_next()
		if sub.is_empty():
			break
		if sub == "." or sub == "..":
			continue
		if dir.current_is_dir():
			total += _count_ext_in_dir(kits_dir.path_join(sub), ".png")
	dir.list_dir_end()
	return total


static func scan_roots(roots: Array[Dictionary]) -> Array[Dictionary]:
	var discovered: Array[Dictionary] = []
	for root_idx in range(roots.size()):
		var root: Dictionary = roots[root_idx]
		var source_id := str(root.get("id", "source_%d" % root_idx))
		var root_path := str(root.get("path", "")).simplify_path()
		var read_only := bool(root.get("read_only", true))
		if root_path.is_empty() or not DirAccess.dir_exists_absolute(root_path):
			continue
		var dir := DirAccess.open(root_path)
		if dir == null:
			continue
		var subdirs: Array[String] = []
		dir.list_dir_begin()
		while true:
			var entry := dir.get_next()
			if entry.is_empty():
				break
			if entry == "." or entry == ".." or entry.begins_with("."):
				continue
			if dir.current_is_dir():
				subdirs.append(entry)
		dir.list_dir_end()
		subdirs.sort()

		for sub in subdirs:
			var info := validate_patch_dir(root_path.path_join(sub), source_id, read_only)
			info["_root_idx"] = root_idx
			discovered.append(info)

	# Resolve duplicate patch IDs:
	# - Between roots: 'local' always beats non-local; otherwise earlier root wins.
	# - Within the same root: higher semver/natural version wins; on tie,
	#   lexicographically last folder name wins.
	var by_id := {}
	for entry in discovered:
		var pid := str(entry.get("id", ""))
		if pid.is_empty():
			continue
		if not by_id.has(pid):
			by_id[pid] = []
		(by_id[pid] as Array).append(entry)

	for pid in by_id.keys():
		var group: Array = by_id[pid]
		if group.size() <= 1:
			continue
		# Prefer status == "ok" candidates when picking a winner; if all are errors, pick first.
		var ok_group: Array = []
		for item in group:
			if str(item.get("status", "")) == "ok":
				ok_group.append(item)
		var pool: Array = ok_group if not ok_group.is_empty() else group
		var winner: Dictionary = pool[0]
		for i in range(1, pool.size()):
			if _beats_duplicate(pool[i], winner):
				winner = pool[i]
		for item in group:
			if item != winner:
				item["duplicate_warning"] = UiText.t("patches.err.duplicate_superseded", {
					"id": pid,
					"path": str(winner.get("path", "")),
				})

	for entry in discovered:
		entry.erase("_root_idx")
	return discovered


static func _beats_duplicate(a: Dictionary, b: Dictionary) -> bool:
	var src_a := str(a.get("source_id", ""))
	var src_b := str(b.get("source_id", ""))
	if src_a != src_b:
		if src_a == "local":
			return true
		if src_b == "local":
			return false
		return int(a.get("_root_idx", 0)) < int(b.get("_root_idx", 0))
	var cmp := compare_versions(str(a.get("version", "")), str(b.get("version", "")))
	if cmp != 0:
		return cmp > 0
	return str(a.get("path", "")).get_file() > str(b.get("path", "")).get_file()


static func compare_versions(a: String, b: String) -> int:
	var parts_a := _tokenize_version(a)
	var parts_b := _tokenize_version(b)
	var n := maxi(parts_a.size(), parts_b.size())
	for i in range(n):
		var ta = parts_a[i] if i < parts_a.size() else 0
		var tb = parts_b[i] if i < parts_b.size() else 0
		if typeof(ta) == TYPE_INT and typeof(tb) == TYPE_INT:
			if int(ta) != int(tb):
				return 1 if int(ta) > int(tb) else -1
		else:
			var sa := str(ta)
			var sb := str(tb)
			if sa != sb:
				return 1 if sa > sb else -1
	return 0


static func _tokenize_version(ver: String) -> Array:
	var out: Array = []
	var s := ver.strip_edges()
	if s.begins_with("v") or s.begins_with("V"):
		s = s.substr(1)
	var buf := ""
	var buf_is_num := false
	for i in range(s.length()):
		var ch := s[i]
		var is_digit := ch >= "0" and ch <= "9"
		var is_sep := ch == "." or ch == "-" or ch == "_" or ch == "+"
		if is_sep:
			if not buf.is_empty():
				out.append(int(buf) if buf_is_num else buf.to_lower())
				buf = ""
			continue
		if buf.is_empty():
			buf = ch
			buf_is_num = is_digit
		elif is_digit == buf_is_num:
			buf += ch
		else:
			out.append(int(buf) if buf_is_num else buf.to_lower())
			buf = ch
			buf_is_num = is_digit
	if not buf.is_empty():
		out.append(int(buf) if buf_is_num else buf.to_lower())
	return out


static func default_load_order() -> Dictionary:
	return {
		"version": LOAD_ORDER_VERSION,
		"active_database": BUILTIN_DATABASE_ID,
		"enabled_overlays": [] as Array[String],
		"conflict_resolutions": {
			"category_order": {},
			"items": {},
		},
	}


static func load_order(path: String) -> Dictionary:
	var out := default_load_order()
	if path.is_empty() or not FileAccess.file_exists(path):
		return out
	var raw := FileAccess.get_file_as_string(path)
	if raw.is_empty():
		return out
	var parsed = JSON.parse_string(raw)
	if typeof(parsed) != TYPE_DICTIONARY:
		push_warning("PatchStore: invalid JSON in load_order: %s" % path)
		return out
	var d: Dictionary = parsed
	var active_db := str(d.get("active_database", BUILTIN_DATABASE_ID)).strip_edges()
	if not active_db.is_empty():
		out["active_database"] = active_db

	var overlays: Array[String] = []
	var seen := {}
	if typeof(d.get("enabled_overlays", null)) == TYPE_ARRAY:
		for item in (d["enabled_overlays"] as Array):
			var s := str(item).strip_edges()
			if not s.is_empty() and not seen.has(s):
				seen[s] = true
				overlays.append(s)
	out["enabled_overlays"] = overlays

	var res_out := {"category_order": {}, "items": {}}
	var res_in = d.get("conflict_resolutions", {})
	if typeof(res_in) == TYPE_DICTIONARY:
		var cat_in = (res_in as Dictionary).get("category_order", {})
		if typeof(cat_in) == TYPE_DICTIONARY:
			for cat in (cat_in as Dictionary).keys():
				var arr_raw = (cat_in as Dictionary)[cat]
				if typeof(arr_raw) == TYPE_ARRAY:
					var arr: Array[String] = []
					for pid in (arr_raw as Array):
						var ps := str(pid).strip_edges()
						if not ps.is_empty() and not arr.has(ps):
							arr.append(ps)
					res_out["category_order"][str(cat)] = arr
		var items_in = (res_in as Dictionary).get("items", {})
		if typeof(items_in) == TYPE_DICTIONARY:
			for k in (items_in as Dictionary).keys():
				var v := str((items_in as Dictionary)[k]).strip_edges()
				if not v.is_empty():
					res_out["items"][str(k)] = v
	out["conflict_resolutions"] = res_out
	return out


static func save_order(path: String, data: Dictionary) -> bool:
	if path.is_empty():
		return false
	var parent := path.get_base_dir()
	if not parent.is_empty() and not DirAccess.dir_exists_absolute(parent):
		if DirAccess.make_dir_recursive_absolute(parent) != OK:
			return false
	var payload := {
		"version": LOAD_ORDER_VERSION,
		"active_database": str(data.get("active_database", BUILTIN_DATABASE_ID)),
		"enabled_overlays": Array(data.get("enabled_overlays", [])),
		"conflict_resolutions": data.get("conflict_resolutions", {"category_order": {}, "items": {}}),
	}
	return _atomic_write_text(path, JSON.stringify(payload, "\t"))


static func _atomic_write_text(path: String, content: String) -> bool:
	var ticks := Time.get_ticks_usec()
	var tmp_path := "%s.tmp_%d" % [path, ticks]
	var bak_path := "%s.bak_%d" % [path, ticks]

	var f := FileAccess.open(tmp_path, FileAccess.WRITE)
	if f == null:
		return false
	f.store_string(content)
	f.flush()
	f.close()

	var had_existing := FileAccess.file_exists(path)
	if had_existing:
		if DirAccess.rename_absolute(path, bak_path) != OK:
			DirAccess.remove_absolute(tmp_path)
			return false

	if DirAccess.rename_absolute(tmp_path, path) != OK:
		if had_existing and FileAccess.file_exists(bak_path):
			DirAccess.rename_absolute(bak_path, path)
		DirAccess.remove_absolute(tmp_path)
		return false

	if had_existing and FileAccess.file_exists(bak_path):
		DirAccess.remove_absolute(bak_path)
	return true


static func compute_file_hash16(path: String, cache_path: String) -> String:
	if path.is_empty() or not FileAccess.file_exists(path):
		return ""
	var norm_path := path.simplify_path()
	var mtime := int(FileAccess.get_modified_time(norm_path))
	var f := FileAccess.open(norm_path, FileAccess.READ)
	if f == null:
		return ""
	var size := int(f.get_length())

	var cache := _load_hash_cache(cache_path)
	if cache.has(norm_path):
		var entry = cache[norm_path]
		if typeof(entry) == TYPE_DICTIONARY:
			var ed: Dictionary = entry
			if int(ed.get("size", -1)) == size and int(ed.get("mtime", -1)) == mtime:
				var cached := str(ed.get("hash16", ""))
				if cached.length() == 16:
					f.close()
					return cached

	var ctx := HashingContext.new()
	ctx.start(HashingContext.HASH_SHA256)
	while f.get_position() < size:
		var chunk := f.get_buffer(HASH_CHUNK_BYTES)
		if chunk.is_empty():
			break
		ctx.update(chunk)
	f.close()
	var hash16 := ctx.finish().hex_encode().substr(0, 16).to_lower()

	if not cache_path.is_empty():
		cache[norm_path] = {"size": size, "mtime": mtime, "hash16": hash16}
		var parent := cache_path.get_base_dir()
		if not parent.is_empty() and not DirAccess.dir_exists_absolute(parent):
			DirAccess.make_dir_recursive_absolute(parent)
		_atomic_write_text(cache_path, JSON.stringify(cache, "\t"))
	return hash16


static func _load_hash_cache(cache_path: String) -> Dictionary:
	if cache_path.is_empty() or not FileAccess.file_exists(cache_path):
		return {}
	var raw := FileAccess.get_file_as_string(cache_path)
	if raw.is_empty():
		return {}
	var parsed = JSON.parse_string(raw)
	return parsed if typeof(parsed) == TYPE_DICTIONARY else {}
