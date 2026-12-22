class_name CareerSaveStore
extends RefCounted
# JSON career saves in the prototype's shape. Layout mirrors
# server/career/saves.py: <id>.json, version checked on load.

const DEFAULT_DIRECTORY := "user://career/saves"
const SAVE_ID_PATTERN := "^[0-9a-f]{32}$"

static var root_override := ""

var directory := ""
var last_error := ""
var last_error_kind := ""

var _regex := RegEx.new()


func _init(path := "") -> void:
	directory = path if not path.is_empty() else default_directory()
	_regex.compile(SAVE_ID_PATTERN)


static func default_directory() -> String:
	return root_override if not root_override.is_empty() else DEFAULT_DIRECTORY


func ensure_directory() -> bool:
	var global := ProjectSettings.globalize_path(directory)
	var error := DirAccess.make_dir_recursive_absolute(global)
	if error != OK:
		last_error = "Cannot create save directory: %s" % error
		return false
	return true


func path_for(career_id: String) -> String:
	if _regex.search(career_id) == null:
		return ""
	return directory.path_join(career_id + ".json")


func meta_path_for(career_id: String) -> String:
	if _regex.search(career_id) == null:
		return ""
	return directory.path_join(career_id + ".meta.json")


static func meta_for(career: Career, save_mtime: int) -> Dictionary:
	var dp: Dictionary = (career.data.get("datapack") as Dictionary).duplicate(true) \
		if career.data.get("datapack") is Dictionary else {}
	return {
		"version": career.version,
		"id": career.id,
		"seed": career.seed,
		"created_at": career.created_at,
		"updated_at": career.updated_at,
		"date": career.date,
		"season_start": career.season_start,
		"club_id": career.club_id,
		"club_name": str(career.data.get("club_name", "")),
		"league_id": career.league_id,
		"league_name": str(career.data.get("league_name", "")),
		"datapack": dp,
		"unemployed": bool(career.data.get("unemployed", false)) or career.club_id.is_empty(),
		"manager": career.manager.to_save(),
		"save_mtime": save_mtime,
	}


func save(career: Career) -> bool:
	last_error = ""
	last_error_kind = ""
	var path := path_for(career.id)
	if path.is_empty():
		last_error = "Save id must be 32 lowercase hex characters."
		last_error_kind = "not_found"
		return false
	if not ensure_directory():
		return false
	var temporary := path + ".tmp"
	var file := FileAccess.open(temporary, FileAccess.WRITE)
	if file == null:
		last_error = "Save %s is not writable." % career.id
		last_error_kind = "format"
		return false
	file.store_string(JSON.stringify(career.to_save_shallow(), "", false))
	file.close()
	# Replace through a backup: deleting the old save before the rename leaves
	# nothing on disk if the process dies or the rename fails (a locked file on
	# Windows is enough), and the game would come back to "NO SAVES".
	var path_global := ProjectSettings.globalize_path(path)
	var temporary_global := ProjectSettings.globalize_path(temporary)
	var backup := path + ".bak"
	var backup_global := ProjectSettings.globalize_path(backup)
	if FileAccess.file_exists(backup):
		DirAccess.remove_absolute(backup_global)
	var had_old := FileAccess.file_exists(path)
	if had_old and DirAccess.rename_absolute(path_global, backup_global) != OK:
		last_error = "Save %s is not writable." % career.id
		last_error_kind = "format"
		return false
	if DirAccess.rename_absolute(temporary_global, path_global) != OK:
		if had_old:
			DirAccess.rename_absolute(backup_global, path_global)
		last_error = "Save %s is not writable." % career.id
		last_error_kind = "format"
		return false
	if had_old:
		DirAccess.remove_absolute(backup_global)
	var mtime := FileAccess.get_modified_time(path)
	_write_meta(career.id, meta_for(career, mtime))
	return true


func _write_meta(career_id: String, meta: Dictionary) -> void:
	# Best-effort atomic sidecar write: failure logs a warning but never rolls
	# back or fails an already-committed main save file.
	var meta_path := meta_path_for(career_id)
	if meta_path.is_empty():
		return
	var tmp_path := meta_path + ".tmp"
	var file := FileAccess.open(tmp_path, FileAccess.WRITE)
	if file == null:
		push_warning("CareerSaveStore: cannot write sidecar %s" % meta_path)
		return
	file.store_string(JSON.stringify(meta, "", false))
	file.close()
	var meta_global := ProjectSettings.globalize_path(meta_path)
	var tmp_global := ProjectSettings.globalize_path(tmp_path)
	var bak_path := meta_path + ".bak"
	var bak_global := ProjectSettings.globalize_path(bak_path)
	if FileAccess.file_exists(bak_path):
		DirAccess.remove_absolute(bak_global)
	var had_old := FileAccess.file_exists(meta_path)
	if had_old and DirAccess.rename_absolute(meta_global, bak_global) != OK:
		DirAccess.remove_absolute(tmp_global)
		push_warning("CareerSaveStore: cannot replace sidecar %s" % meta_path)
		return
	if DirAccess.rename_absolute(tmp_global, meta_global) != OK:
		if had_old:
			DirAccess.rename_absolute(bak_global, meta_global)
		DirAccess.remove_absolute(tmp_global)
		push_warning("CareerSaveStore: cannot commit sidecar %s" % meta_path)
		return
	if had_old:
		DirAccess.remove_absolute(bak_global)


func delete(career_id: String) -> bool:
	last_error = ""
	last_error_kind = ""
	var path := path_for(career_id)
	if path.is_empty() or not FileAccess.file_exists(path):
		last_error = "Save %s was not found." % career_id
		last_error_kind = "not_found"
		return false
	var error := DirAccess.remove_absolute(ProjectSettings.globalize_path(path))
	if error != OK:
		last_error = "Save %s could not be deleted." % career_id
		last_error_kind = "format"
		return false
	var meta_path := meta_path_for(career_id)
	if not meta_path.is_empty() and FileAccess.file_exists(meta_path):
		DirAccess.remove_absolute(ProjectSettings.globalize_path(meta_path))
	return true


func load_career(career_id: String) -> Career:
	last_error = ""
	last_error_kind = ""
	var path := path_for(career_id)
	if path.is_empty() or not FileAccess.file_exists(path):
		last_error = "Save %s was not found." % career_id
		last_error_kind = "not_found"
		return null
	var text := FileAccess.get_file_as_string(path)
	var raw = _parse_json(text)
	if not (raw is Dictionary):
		last_error = "Save %s is unreadable." % career_id
		last_error_kind = "format"
		return null
	var found = raw.get("version")
	var parsed := -1
	if found != null and (found is int or found is float):
		parsed = int(found)
	elif found is String and found.is_valid_int():
		parsed = int(found)
	if parsed != Career.SAVE_VERSION:
		var label := "is missing" if found == null else "%s is not supported" % str(found)
		last_error = ("Save version %s; this build requires version %d. " + \
			"Migrations are not available: start a new career or use a matching build."
			) % [label, Career.SAVE_VERSION]
		last_error_kind = "version"
		return null
	var career := Career.from_save(raw, true)
	if career == null:
		last_error = "Save %s is malformed: %s" % [career_id, Career.last_error]
		last_error_kind = "format"
		return null
	return career


func scan() -> Array:
	last_error = ""
	last_error_kind = ""
	var entries: Array = []
	if not ensure_directory():
		return entries
	var dir := DirAccess.open(directory)
	if dir == null:
		return entries
	dir.list_dir_begin()
	var name := dir.get_next()
	while not name.is_empty():
		if not dir.current_is_dir() and name.ends_with(".json") and not name.ends_with(".meta.json"):
			var career_id := name.get_basename()
			var entry := {"id": career_id, "career": null, "raw": null, "error": ""}
			var career := load_career(career_id)
			if career != null:
				entry["career"] = career
			else:
				entry["error"] = last_error
				var raw = _parse_json(
					FileAccess.get_file_as_string(directory.path_join(name)))
				entry["raw"] = raw if raw is Dictionary else null
			entries.append(entry)
		name = dir.get_next()
	dir.list_dir_end()
	return entries


func scan_meta() -> Array:
	last_error = ""
	last_error_kind = ""
	var entries: Array = []
	if not ensure_directory():
		return entries
	var dir := DirAccess.open(directory)
	if dir == null:
		return entries
	dir.list_dir_begin()
	var name := dir.get_next()
	while not name.is_empty():
		if not dir.current_is_dir() and name.ends_with(".json") and not name.ends_with(".meta.json"):
			var career_id := name.get_basename()
			var save_path := directory.path_join(name)
			var meta_path := meta_path_for(career_id)
			var fast_meta: Variant = null
			if not meta_path.is_empty() and FileAccess.file_exists(meta_path):
				var parsed = _parse_json(FileAccess.get_file_as_string(meta_path))
				if parsed is Dictionary:
					var m := parsed as Dictionary
					var save_mtime := FileAccess.get_modified_time(save_path)
					if int(m.get("version", -1)) == Career.SAVE_VERSION \
							and int(m.get("save_mtime", -1)) == save_mtime \
							and str(m.get("id", "")) == career_id \
							and m.get("manager") is Dictionary:
						fast_meta = m
			if fast_meta != null:
				entries.append({
					"id": career_id,
					"meta": fast_meta,
					"raw": null,
					"error": "",
				})
			else:
				var career := load_career(career_id)
				if career != null:
					var built := meta_for(career, FileAccess.get_modified_time(save_path))
					_write_meta(career_id, built)
					entries.append({
						"id": career_id,
						"meta": built,
						"raw": null,
						"error": "",
					})
				else:
					var err := last_error
					var raw = _parse_json(FileAccess.get_file_as_string(save_path))
					entries.append({
						"id": career_id,
						"meta": null,
						"raw": raw if raw is Dictionary else null,
						"error": err,
					})
		name = dir.get_next()
	dir.list_dir_end()
	return entries


func _parse_json(text: String):
	var json := JSON.new()
	if json.parse(text) != OK:
		return null
	return json.get_data()


func list() -> Array:
	var careers: Array = []
	for entry in scan():
		if entry["career"] != null:
			careers.append(entry["career"])
	careers.sort_custom(func(a: Career, b: Career) -> bool:
		if a.updated_at != b.updated_at:
			return a.updated_at > b.updated_at
		return a.id > b.id)
	return careers


func latest() -> Career:
	var careers := list()
	return careers[0] if not careers.is_empty() else null
