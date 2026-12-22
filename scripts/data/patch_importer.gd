class_name PatchImporter
extends RefCounted
# Two-step safe archive importer (.zip / .ofpatch) using Godot's ZIPReader.
#
# Step 1: inspect_archive(zip_path) validates manifest, paths (zip-slip), and
#         file extensions strictly in memory before writing anything to disk,
#         and detects an existing local patch by patch_id (not just folder name).
# Step 2: import_archive(zip_path, overwrite) releases Windows file locks on
#         active DB/music if replacing an active patch, extracts atomically via
#         .tmp_* -> .bak_* -> target, validates the installed patch, and rolls
#         back from .bak_* on any error.

const ALLOWED_EXTENSIONS := {
	"json": true,
	"tsv": true,
	"sqlite": true,
	"png": true,
	"jpg": true,
	"jpeg": true,
	"webp": true,
	"mp3": true,
	"txt": true,
	"md": true,
}

# Optional test hook: if set to true, simulates a post-swap failure to test .bak rollback.
static var _debug_force_post_swap_error := false


static func inspect_archive(zip_path: String) -> Dictionary:
	var out := {
		"ok": false,
		"error": "",
		"patch_id": "",
		"name": "",
		"version": "",
		"type": "",
		"existing_path": "",
		"needs_confirm": false,
		"file_count": 0,
		"total_bytes": 0,
	}
	if zip_path.is_empty() or not FileAccess.file_exists(zip_path):
		out["error"] = "Archive file not found: %s" % zip_path
		return out

	var zip := ZIPReader.new()
	var err := zip.open(zip_path)
	if err != OK:
		out["error"] = "Cannot open archive as ZIP (error %d)" % err
		return out

	var parsed := _inspect_open_zip(zip)
	zip.close()
	if not bool(parsed["ok"]):
		out["error"] = str(parsed["error"])
		return out

	var manifest: Dictionary = parsed["manifest"]
	var pid := str(manifest["id"])
	var existing_path := _find_existing_local_patch(pid)

	out["ok"] = true
	out["patch_id"] = pid
	out["name"] = str(manifest["name"])
	out["version"] = str(manifest["version"])
	out["type"] = str(manifest["type"])
	out["existing_path"] = existing_path
	out["needs_confirm"] = not existing_path.is_empty()
	out["file_count"] = int(parsed["file_count"])
	out["total_bytes"] = int(parsed["total_bytes"])
	return out


static func import_archive(zip_path: String, overwrite: bool = false) -> Dictionary:
	var out := {
		"ok": false,
		"error": "",
		"patch_id": "",
		"installed_path": "",
		"replaced_active": false,
	}

	var insp := inspect_archive(zip_path)
	out["patch_id"] = str(insp.get("patch_id", ""))
	if not bool(insp.get("ok", false)):
		out["error"] = str(insp.get("error", "Invalid archive"))
		return out

	var pid := str(insp["patch_id"])
	var existing_path := str(insp["existing_path"])
	var needs_confirm := bool(insp["needs_confirm"])
	if needs_confirm and not overwrite:
		out["error"] = "already_exists"
		out["installed_path"] = existing_path
		return out

	var local_root := PatchRegistry.local_patches_root()
	if DirAccess.make_dir_recursive_absolute(local_root) != OK:
		out["error"] = "Cannot create patches directory: %s" % local_root
		return out

	var active_db := PatchRegistry.active_database_id()
	var active_overlays := PatchRegistry.enabled_overlays()
	var replaced_active := needs_confirm and (active_db == pid or active_overlays.has(pid))

	# Release Windows file locks (.sqlite / .mp3) when replacing an existing patch.
	if needs_confirm:
		_release_windows_locks(pid, replaced_active)

	var zip := ZIPReader.new()
	var open_err := zip.open(zip_path)
	if open_err != OK:
		out["error"] = "Cannot reopen archive (error %d)" % open_err
		return out

	var parsed := _inspect_open_zip(zip)
	if not bool(parsed["ok"]):
		zip.close()
		out["error"] = str(parsed["error"])
		return out

	var strip_prefix := str(parsed["strip_prefix"])
	var file_entries: Array = parsed["file_entries"]

	var ticks := Time.get_ticks_usec()
	var target_dir := existing_path if not existing_path.is_empty() else local_root.path_join(pid)
	var target_folder := target_dir.get_file()
	var tmp_dir := local_root.path_join(".tmp_%s_%d" % [pid, ticks])
	var bak_dir := local_root.path_join(".bak_%s_%d" % [target_folder, ticks])

	if DirAccess.make_dir_recursive_absolute(tmp_dir) != OK:
		zip.close()
		out["error"] = "Cannot create temporary extraction directory"
		return out

	# Extract all validated entries into tmp_dir.
	var extract_err := _extract_entries(zip, file_entries, strip_prefix, tmp_dir)
	zip.close()
	if not extract_err.is_empty():
		PatchStore._remove_dir_recursive(tmp_dir)
		out["error"] = extract_err
		return out

	# Atomic swap: existing -> .bak_*, .tmp_* -> target.
	var had_existing := DirAccess.dir_exists_absolute(target_dir)
	if had_existing:
		var mv_bak := DirAccess.rename_absolute(target_dir, bak_dir)
		if mv_bak != OK:
			PatchStore._remove_dir_recursive(tmp_dir)
			out["error"] = "Failed to move existing patch to backup (error %d — file may be locked)" % mv_bak
			return out

	var mv_new := DirAccess.rename_absolute(tmp_dir, target_dir)
	if mv_new != OK:
		if had_existing and DirAccess.dir_exists_absolute(bak_dir):
			DirAccess.rename_absolute(bak_dir, target_dir)
		PatchStore._remove_dir_recursive(tmp_dir)
		out["error"] = "Failed to move extracted patch into place (error %d)" % mv_new
		return out

	# Post-install validation (catches corrupt SQLite or malformed structure -> rollback from .bak_*).
	var check := PatchStore.validate_patch_dir(target_dir, "local", false)
	var failed_validation := _debug_force_post_swap_error or str(check.get("status", "")) != "ok"
	if failed_validation:
		var err_msg := "Simulated post-swap failure" if _debug_force_post_swap_error \
			else str(check.get("error_message", "Patch validation failed"))
		PatchStore._remove_dir_recursive(target_dir)
		if had_existing and DirAccess.dir_exists_absolute(bak_dir):
			DirAccess.rename_absolute(bak_dir, target_dir)
		out["error"] = err_msg
		return out

	if had_existing and DirAccess.dir_exists_absolute(bak_dir):
		PatchStore._remove_dir_recursive(bak_dir)

	out["ok"] = true
	out["installed_path"] = target_dir
	out["replaced_active"] = replaced_active
	return out


static func _inspect_open_zip(zip: ZIPReader) -> Dictionary:
	var raw_files := zip.get_files()
	if raw_files.is_empty():
		return {"ok": false, "error": "Archive is empty"}

	var file_entries: Array[Dictionary] = []
	var normalized_set := {}
	var top_segments := {}

	for raw_path in raw_files:
		var safety_err := _check_entry_path_safety(raw_path)
		if not safety_err.is_empty():
			return {"ok": false, "error": safety_err}
		var norm := raw_path.replace("\\", "/")
		if norm.ends_with("/"):
			continue

		var ext := norm.get_extension().to_lower()
		if ext.is_empty() or not ALLOWED_EXTENSIONS.has(ext):
			return {
				"ok": false,
				"error": "Disallowed file extension in archive: '%s'" % norm,
			}

		var slash := norm.find("/")
		if slash > 0:
			top_segments[norm.substr(0, slash)] = true
		else:
			top_segments[""] = true

		normalized_set[norm] = raw_path
		file_entries.append({"raw": raw_path, "norm": norm})

	if file_entries.is_empty():
		return {"ok": false, "error": "Archive contains no files"}

	# Locate patch.json at archive root OR inside a single top-level directory.
	var strip_prefix := ""
	var manifest_raw_path := ""
	if normalized_set.has("patch.json"):
		strip_prefix = ""
		manifest_raw_path = str(normalized_set["patch.json"])
	elif top_segments.size() == 1 and not top_segments.has(""):
		var only_dir := str(top_segments.keys()[0])
		var nested_manifest := only_dir + "/patch.json"
		if normalized_set.has(nested_manifest):
			strip_prefix = only_dir + "/"
			manifest_raw_path = str(normalized_set[nested_manifest])

	if manifest_raw_path.is_empty():
		return {
			"ok": false,
			"error": "Archive must contain patch.json at root or inside a single top-level folder",
		}

	var manifest_bytes := zip.read_file(manifest_raw_path)
	var manifest_text := manifest_bytes.get_string_from_utf8()
	var m_res := _validate_manifest_text(manifest_text)
	if not bool(m_res["ok"]):
		return {"ok": false, "error": str(m_res["error"])}
	var manifest: Dictionary = m_res["manifest"]

	if str(manifest["type"]) == "database":
		var db_key := strip_prefix + "database/open_football.sqlite"
		if not normalized_set.has(db_key):
			return {
				"ok": false,
				"error": "Database patch archive is missing database/open_football.sqlite",
			}

	var total_bytes := 0
	for item in file_entries:
		var data := zip.read_file(str(item["raw"]))
		total_bytes += data.size()

	return {
		"ok": true,
		"error": "",
		"manifest": manifest,
		"strip_prefix": strip_prefix,
		"file_entries": file_entries,
		"file_count": file_entries.size(),
		"total_bytes": total_bytes,
	}


static func _check_entry_path_safety(raw_path: String) -> String:
	if raw_path.is_empty():
		return "Archive contains an empty path"
	for i in range(raw_path.length()):
		var c := raw_path.unicode_at(i)
		if c < 32 or c == 127:
			return "Archive path contains control characters: '%s'" % raw_path
	if raw_path.begins_with("/") or raw_path.begins_with("\\"):
		return "Archive contains absolute path: '%s'" % raw_path
	if raw_path.contains(":"):
		return "Archive path contains forbidden ':' character: '%s'" % raw_path
	var norm := raw_path.replace("\\", "/")
	var trimmed := norm.trim_suffix("/")
	for seg in trimmed.split("/"):
		if seg == ".." or seg == ".":
			return "Archive path contains path traversal ('%s'): '%s'" % [seg, raw_path]
	return ""


static func _validate_manifest_text(raw_text: String) -> Dictionary:
	if raw_text.is_empty():
		return {"ok": false, "error": "patch.json is empty"}
	var text := raw_text
	if text.unicode_at(0) == 0xFEFF:
		text = text.substr(1)
	var parsed = JSON.parse_string(text)
	if typeof(parsed) != TYPE_DICTIONARY:
		return {"ok": false, "error": "patch.json is not valid JSON"}
	var d: Dictionary = parsed

	var fmt = d.get("format_version", -1)
	if (typeof(fmt) != TYPE_INT and typeof(fmt) != TYPE_FLOAT) \
			or int(fmt) != PatchStore.FORMAT_VERSION \
			or float(fmt) != float(PatchStore.FORMAT_VERSION):
		return {"ok": false, "error": "Unsupported format_version in patch.json: %s" % str(fmt)}

	var pid := str(d.get("id", "")).strip_edges()
	if not PatchStore.is_valid_patch_id(pid):
		return {"ok": false, "error": "Invalid patch id '%s' in patch.json" % pid}

	var pname := str(d.get("name", "")).strip_edges()
	if pname.is_empty():
		return {"ok": false, "error": "Missing required 'name' in patch.json"}

	var ptype := str(d.get("type", "")).strip_edges()
	if not PatchStore.VALID_TYPES.has(ptype):
		return {"ok": false, "error": "Invalid patch type '%s' in patch.json" % ptype}

	var music_mode := str(d.get("music_mode", "append")).strip_edges()
	if not PatchStore.VALID_MUSIC_MODES.has(music_mode):
		return {"ok": false, "error": "Invalid music_mode '%s' in patch.json" % music_mode}

	var compat = d.get("compatible_datapacks", ["*"])
	if typeof(compat) != TYPE_ARRAY:
		return {"ok": false, "error": "compatible_datapacks must be an array"}

	return {
		"ok": true,
		"manifest": {
			"id": pid,
			"name": pname,
			"version": str(d.get("version", "0.0.0")).strip_edges(),
			"type": ptype,
		},
	}


static func _find_existing_local_patch(patch_id: String) -> String:
	var local_root := PatchRegistry.local_patches_root()
	if local_root.is_empty() or not DirAccess.dir_exists_absolute(local_root):
		return ""
	# Scan local root directly so newly installed or manually renamed folders are always found by patch_id.
	var scanned := PatchStore.scan_roots([{"id": "local", "path": local_root, "read_only": false}])
	for entry in scanned:
		if str(entry.get("id", "")) == patch_id and str(entry.get("duplicate_warning", "")).is_empty():
			return str(entry.get("path", ""))
	return ""


static func _release_windows_locks(_patch_id: String, _replaced_active: bool) -> void:
	# Close SQLite readers/queries so Windows allows renaming open_football.sqlite.
	TeamCatalog.shared().close()
	# Stop shell music stream if UiMusic autoload is live (headless-safe).
	var loop := Engine.get_main_loop()
	if loop is SceneTree:
		var music := (loop as SceneTree).root.get_node_or_null("UiMusic")
		if music != null and music.has_method("stop_for_reload"):
			music.call("stop_for_reload")


static func _extract_entries(
	zip: ZIPReader,
	file_entries: Array,
	strip_prefix: String,
	tmp_dir: String
) -> String:
	for item in file_entries:
		var raw_path := str(item["raw"])
		var norm := str(item["norm"])
		var rel := norm.substr(strip_prefix.length()) if not strip_prefix.is_empty() else norm
		if rel.is_empty():
			continue
		var dst := tmp_dir.path_join(rel)
		var parent := dst.get_base_dir()
		if not DirAccess.dir_exists_absolute(parent):
			if DirAccess.make_dir_recursive_absolute(parent) != OK:
				return "Failed to create directory: %s" % parent
		var bytes := zip.read_file(raw_path)
		var f := FileAccess.open(dst, FileAccess.WRITE)
		if f == null:
			return "Failed to write file: %s" % dst
		f.store_buffer(bytes)
		f.close()
	return ""
