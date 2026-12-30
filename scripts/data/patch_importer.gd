class_name PatchImporter
extends RefCounted
# Two-step safe archive importer (.zip / .ofpatch) with O(N) ZIP & ZIP64 support
# and background-thread extraction with live progress reporting.
#
# Step 1: inspect_archive(zip_path) reads only the ZIP Central Directory +
#         patch.json in memory (O(N), milliseconds even for 70k+ files),
#         validates manifest, paths (zip-slip), and file extensions before
#         writing anything to disk, and detects an existing local patch by
#         patch_id (not just folder name).
# Step 2: import_archive(zip_path, overwrite) / start_import_async(...) releases
#         Windows file locks on active DB/music if replacing an active patch,
#         extracts sequentially in O(N) via .tmp_* -> .bak_* -> target,
#         validates the installed patch, and rolls back from .bak_* on any error.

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

const _SIG_LFH := 0x04034B50
const _SIG_CDH := 0x02014B50
const _SIG_EOCD := 0x06054B50
const _SIG_Z64_LOC := 0x07064B50
const _SIG_Z64_EOCD := 0x06064B50
const _ZIP_METHOD_STORED := 0
const _ZIP_METHOD_DEFLATE := 8
const _GZIP_HEADER := [0x1F, 0x8B, 0x08, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0xFF]

# Optional test hook: if set to true, simulates a post-swap failure to test .bak rollback.
static var _debug_force_post_swap_error := false


class ImportJob extends RefCounted:
	var _mutex := Mutex.new()
	var _thread: Thread = null
	var _joined := false
	var _phase := "inspecting"
	var _done := 0
	var _total := 0
	var _bytes_done := 0
	var _bytes_total := 0
	var _current_file := ""
	var _cancel_requested := false
	var _finished := false
	var _result: Dictionary = {}

	func start_thread(callable: Callable) -> void:
		_thread = Thread.new()
		var err := _thread.start(callable)
		if err != OK:
			_mutex.lock()
			_finished = true
			_phase = "error"
			_result = {"ok": false, "error": UiText.t("patches.err.import_thread_start", {"code": err})}
			_mutex.unlock()
			_thread = null
			_joined = true

	func set_progress(phase: String, done: int, total: int, bytes_done: int, bytes_total: int, current_file: String = "") -> void:
		_mutex.lock()
		_phase = phase
		_done = done
		_total = total
		_bytes_done = bytes_done
		_bytes_total = bytes_total
		_current_file = current_file
		_mutex.unlock()

	func finish(res: Dictionary) -> void:
		_mutex.lock()
		_result = res
		_phase = "done" if bool(res.get("ok", false)) else "error"
		_finished = true
		_mutex.unlock()

	func request_cancel() -> void:
		_mutex.lock()
		_cancel_requested = true
		_mutex.unlock()

	func is_cancel_requested() -> bool:
		_mutex.lock()
		var c := _cancel_requested
		_mutex.unlock()
		return c

	func poll() -> Dictionary:
		_mutex.lock()
		var snap := {
			"phase": _phase,
			"done": _done,
			"total": _total,
			"bytes_done": _bytes_done,
			"bytes_total": _bytes_total,
			"current_file": _current_file,
			"finished": _finished,
			"result": _result if _finished else {},
		}
		_mutex.unlock()
		if bool(snap["finished"]) and _thread != null and not _joined:
			_thread.wait_to_finish()
			_joined = true
		return snap

	func wait_blocking() -> Dictionary:
		if _thread != null and not _joined:
			_thread.wait_to_finish()
			_joined = true
		return poll()


static func _warm_locale_cache() -> void:
	var lang := UiText.locale()
	UiText.t_for(lang, "common.ok")
	if lang != UiText.FALLBACK:
		UiText.t_for(UiText.FALLBACK, "common.ok")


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
		out["error"] = UiText.t("patches.err.archive_not_found", {"path": zip_path})
		return out

	var f := FileAccess.open(zip_path, FileAccess.READ)
	if f == null:
		out["error"] = UiText.t("patches.err.archive_open_zip", {"code": FileAccess.get_open_error()})
		return out

	var parsed := _inspect_open_file(f)
	f.close()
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


static func start_inspect_async(zip_path: String) -> ImportJob:
	_warm_locale_cache()
	var job := ImportJob.new()
	job.set_progress("inspecting", 0, 0, 0, 0, zip_path.get_file())
	var local_root := PatchRegistry.local_patches_root()
	job.start_thread(func() -> void:
		var res := _inspect_archive_with_root(zip_path, local_root)
		job.finish(res)
	)
	return job


static func _inspect_archive_with_root(zip_path: String, local_root: String) -> Dictionary:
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
		out["error"] = UiText.t("patches.err.archive_not_found", {"path": zip_path})
		return out

	var f := FileAccess.open(zip_path, FileAccess.READ)
	if f == null:
		out["error"] = UiText.t("patches.err.archive_open_zip", {"code": FileAccess.get_open_error()})
		return out

	var parsed := _inspect_open_file(f)
	f.close()
	if not bool(parsed["ok"]):
		out["error"] = str(parsed["error"])
		return out

	var manifest: Dictionary = parsed["manifest"]
	var pid := str(manifest["id"])
	var existing_path := _find_existing_local_patch_in_root(pid, local_root)

	out["ok"] = true
	out["patch_id"] = pid
	out["name"] = str(manifest["name"])
	out["version"] = str(manifest["version"])
	out["type"] = str(manifest["type"])
	out["existing_path"] = existing_path
	out["needs_confirm"] = not existing_path.is_empty()
	out["file_count"] = int(parsed["file_count"])
	out["total_bytes"] = int(parsed["total_bytes"])
	out["_parsed"] = parsed
	return out


static func import_archive(zip_path: String, overwrite: bool = false) -> Dictionary:
	var prep := _prepare_import_on_main_thread(zip_path, overwrite, {})
	if not bool(prep.get("ready", false)):
		return prep["out"] as Dictionary
	return _execute_import_worker(prep, null)


static func start_import_async(zip_path: String, overwrite: bool = false, cached_parsed: Dictionary = {}) -> ImportJob:
	_warm_locale_cache()
	var job := ImportJob.new()
	job.set_progress("inspecting", 0, 0, 0, 0, zip_path.get_file())

	# Release Windows locks on the main thread before spawning worker.
	var prep := _prepare_import_on_main_thread(zip_path, overwrite, cached_parsed)
	if not bool(prep.get("ready", false)):
		job.finish(prep["out"] as Dictionary)
		return job

	var total_files := int((prep["parsed"] as Dictionary).get("file_count", 0))
	var total_bytes := int((prep["parsed"] as Dictionary).get("total_bytes", 0))
	job.set_progress("extracting", 0, total_files, 0, total_bytes, "")
	job.start_thread(func() -> void:
		var res := _execute_import_worker(prep, job)
		job.finish(res)
	)
	return job


static func _prepare_import_on_main_thread(zip_path: String, overwrite: bool, cached_parsed: Dictionary) -> Dictionary:
	var out := {
		"ok": false,
		"error": "",
		"patch_id": "",
		"installed_path": "",
		"replaced_active": false,
	}
	if zip_path.is_empty() or not FileAccess.file_exists(zip_path):
		out["error"] = UiText.t("patches.err.archive_not_found", {"path": zip_path})
		return {"ready": false, "out": out}

	var parsed: Dictionary = cached_parsed
	if parsed.is_empty() or not bool(parsed.get("ok", false)):
		var f := FileAccess.open(zip_path, FileAccess.READ)
		if f == null:
			out["error"] = UiText.t("patches.err.archive_open_zip", {"code": FileAccess.get_open_error()})
			return {"ready": false, "out": out}
		parsed = _inspect_open_file(f)
		f.close()
	if not bool(parsed.get("ok", false)):
		out["error"] = str(parsed.get("error", UiText.t("patches.err.invalid_archive")))
		return {"ready": false, "out": out}

	var manifest: Dictionary = parsed["manifest"]
	var pid := str(manifest["id"])
	out["patch_id"] = pid

	var local_root := PatchRegistry.local_patches_root()
	var existing_path := _find_existing_local_patch_in_root(pid, local_root)
	var needs_confirm := not existing_path.is_empty()
	if needs_confirm and not overwrite:
		out["error"] = "already_exists"
		out["installed_path"] = existing_path
		return {"ready": false, "out": out}

	if DirAccess.make_dir_recursive_absolute(local_root) != OK:
		out["error"] = UiText.t("patches.err.cannot_create_patches_dir", {"path": local_root})
		return {"ready": false, "out": out}

	var active_db := PatchRegistry.active_database_id()
	var active_overlays := PatchRegistry.enabled_overlays()
	var replaced_active := needs_confirm and (active_db == pid or active_overlays.has(pid))

	# Release Windows file locks (.sqlite / .mp3) on the main thread when replacing an existing patch.
	if needs_confirm:
		_release_windows_locks(pid, replaced_active)

	return {
		"ready": true,
		"zip_path": zip_path,
		"parsed": parsed,
		"pid": pid,
		"local_root": local_root,
		"existing_path": existing_path,
		"replaced_active": replaced_active,
		"force_post_swap_error": _debug_force_post_swap_error,
	}


static func _execute_import_worker(prep: Dictionary, job: ImportJob) -> Dictionary:
	var pid := str(prep["pid"])
	var zip_path := str(prep["zip_path"])
	var parsed: Dictionary = prep["parsed"]
	var local_root := str(prep["local_root"])
	var existing_path := str(prep["existing_path"])
	var replaced_active := bool(prep["replaced_active"])
	var force_post_swap_error := bool(prep["force_post_swap_error"])

	var out := {
		"ok": false,
		"error": "",
		"patch_id": pid,
		"installed_path": "",
		"replaced_active": false,
	}

	var f := FileAccess.open(zip_path, FileAccess.READ)
	if f == null:
		out["error"] = UiText.t("patches.err.cannot_reopen_archive", {"code": FileAccess.get_open_error()})
		return out

	var strip_prefix := str(parsed["strip_prefix"])
	var file_entries: Array = parsed["file_entries"]
	var total_bytes := int(parsed["total_bytes"])

	var ticks := Time.get_ticks_usec()
	var target_dir := existing_path if not existing_path.is_empty() else local_root.path_join(pid)
	var target_folder := target_dir.get_file()
	var tmp_dir := local_root.path_join(".tmp_%s_%d" % [pid, ticks])
	var bak_dir := local_root.path_join(".bak_%s_%d" % [target_folder, ticks])

	if DirAccess.make_dir_recursive_absolute(tmp_dir) != OK:
		f.close()
		out["error"] = UiText.t("patches.err.cannot_create_tmp_dir")
		return out

	# Extract all validated entries sequentially in O(N).
	var extract_err := _extract_entries(f, file_entries, strip_prefix, tmp_dir, total_bytes, job)
	f.close()
	if not extract_err.is_empty():
		PatchStore._remove_dir_recursive(tmp_dir)
		out["error"] = extract_err
		return out

	if job != null:
		job.set_progress("validating", file_entries.size(), file_entries.size(), total_bytes, total_bytes, "")

	# Atomic swap: existing -> .bak_*, .tmp_* -> target.
	var had_existing := DirAccess.dir_exists_absolute(target_dir)
	if had_existing:
		var mv_bak := DirAccess.rename_absolute(target_dir, bak_dir)
		if mv_bak != OK:
			PatchStore._remove_dir_recursive(tmp_dir)
			out["error"] = UiText.t("patches.err.backup_move_failed", {"code": mv_bak})
			return out

	var mv_new := DirAccess.rename_absolute(tmp_dir, target_dir)
	if mv_new != OK:
		if had_existing and DirAccess.dir_exists_absolute(bak_dir):
			DirAccess.rename_absolute(bak_dir, target_dir)
		PatchStore._remove_dir_recursive(tmp_dir)
		out["error"] = UiText.t("patches.err.install_move_failed", {"code": mv_new})
		return out

	# Post-install validation (catches corrupt SQLite or malformed structure -> rollback from .bak_*).
	var check := PatchStore.validate_patch_dir(target_dir, "local", false)
	var failed_validation := force_post_swap_error or str(check.get("status", "")) != "ok"
	if failed_validation:
		var err_msg := "Simulated post-swap failure" if force_post_swap_error \
			else str(check.get("error_message", UiText.t("patches.err.validation_failed")))
		PatchStore._remove_dir_recursive(target_dir)
		if had_existing and DirAccess.dir_exists_absolute(bak_dir):
			DirAccess.rename_absolute(bak_dir, target_dir)
		out["error"] = err_msg
		return out

	if had_existing and DirAccess.dir_exists_absolute(bak_dir):
		_remove_dir_with_progress(bak_dir, "cleaning", job)

	out["ok"] = true
	out["installed_path"] = target_dir
	out["replaced_active"] = replaced_active
	return out


static func delete_patch(patch_id: String, explicit_path: String = "") -> Dictionary:
	var prep := _prepare_delete_on_main_thread(patch_id, explicit_path)
	if not bool(prep.get("ready", false)):
		return prep["out"] as Dictionary
	return _execute_delete_worker(prep, null)


static func start_delete_async(patch_id: String, explicit_path: String = "") -> ImportJob:
	_warm_locale_cache()
	var job := ImportJob.new()
	job.set_progress("deleting_scan", 0, 0, 0, 0, patch_id)
	var prep := _prepare_delete_on_main_thread(patch_id, explicit_path)
	if not bool(prep.get("ready", false)):
		job.finish(prep["out"] as Dictionary)
		return job
	job.start_thread(func() -> void:
		var res := _execute_delete_worker(prep, job)
		job.finish(res)
	)
	return job


static func _prepare_delete_on_main_thread(patch_id: String, explicit_path: String) -> Dictionary:
	var out := {
		"ok": false,
		"error": "",
		"patch_id": patch_id,
		"was_active": false,
	}
	if patch_id == PatchRegistry.BUILTIN_DATABASE_ID:
		out["error"] = UiText.t("patches.err.cannot_delete_builtin")
		return {"ready": false, "out": out}

	var local_root := PatchRegistry.local_patches_root()
	var target_dir := explicit_path.strip_edges()
	if target_dir.is_empty() and not patch_id.is_empty():
		target_dir = _find_existing_local_patch_in_root(patch_id, local_root)
	if target_dir.is_empty() and not patch_id.is_empty():
		var by_id := PatchRegistry.patches_by_id()
		if by_id.has(patch_id):
			var entry: Dictionary = by_id[patch_id]
			if not bool(entry.get("read_only", false)):
				target_dir = str(entry.get("path", ""))
	if target_dir.is_empty() or not DirAccess.dir_exists_absolute(target_dir):
		out["error"] = UiText.t("patches.err.local_folder_not_found")
		return {"ready": false, "out": out}

	# Safety guard: only allow deleting directories strictly inside local_root.
	var norm_root := local_root.simplify_path().trim_suffix("/")
	var norm_target := target_dir.simplify_path().trim_suffix("/")
	if not norm_target.begins_with(norm_root + "/"):
		out["error"] = UiText.t("patches.err.delete_outside_root")
		return {"ready": false, "out": out}

	var active_db := PatchRegistry.active_database_id()
	var active_overlays := PatchRegistry.enabled_overlays()
	var was_active := (active_db == patch_id or active_overlays.has(patch_id))
	_release_windows_locks(patch_id, was_active)

	return {
		"ready": true,
		"patch_id": patch_id,
		"target_dir": norm_target,
		"was_active": was_active,
	}


static func _execute_delete_worker(prep: Dictionary, job: ImportJob) -> Dictionary:
	var patch_id := str(prep["patch_id"])
	var norm_target := str(prep["target_dir"])
	var was_active := bool(prep["was_active"])
	var out := {
		"ok": false,
		"error": "",
		"patch_id": patch_id,
		"was_active": was_active,
	}
	if not _remove_dir_with_progress(norm_target, "deleting", job):
		out["error"] = UiText.t("patches.err.delete_folder_failed")
		return out
	out["ok"] = true
	return out


static func _remove_dir_with_progress(abs_root: String, phase: String, job: ImportJob) -> bool:
	if not DirAccess.dir_exists_absolute(abs_root):
		return true
	if job != null:
		job.set_progress(phase + "_scan", 0, 0, 0, 0, abs_root.get_file())

	# Collect all files & subdirs breadth-first so we know exact total count for the progress bar.
	var files: Array[String] = []
	var dirs: Array[String] = [abs_root]
	var scan_idx := 0
	while scan_idx < dirs.size():
		var cur_dir := dirs[scan_idx]
		scan_idx += 1
		var d := DirAccess.open(cur_dir)
		if d == null:
			continue
		d.list_dir_begin()
		while true:
			var name := d.get_next()
			if name.is_empty():
				break
			if name == "." or name == "..":
				continue
			var full := cur_dir.path_join(name)
			if d.current_is_dir():
				dirs.append(full)
			else:
				files.append(full)
		d.list_dir_end()

	var total := files.size()
	var done := 0
	var last_report_ms := 0
	var root_prefix := abs_root.trim_suffix("/") + "/"
	if job != null:
		job.set_progress(phase, 0, total, 0, 0, "")

	for fpath in files:
		DirAccess.remove_absolute(fpath)
		done += 1
		if job != null:
			var now_ms := Time.get_ticks_msec()
			if done == total or (now_ms - last_report_ms) >= 50:
				last_report_ms = now_ms
				var rel := fpath.substr(root_prefix.length()) if fpath.begins_with(root_prefix) else fpath.get_file()
				job.set_progress(phase, done, total, 0, 0, rel)

	# Remove emptied directories bottom-up.
	var ok := true
	for i in range(dirs.size() - 1, -1, -1):
		if DirAccess.remove_absolute(dirs[i]) != OK:
			ok = false
	return ok and not DirAccess.dir_exists_absolute(abs_root)


# O(N) ZIP / ZIP64 Central Directory parser ----------------------------------

static func _inspect_open_file(f: FileAccess) -> Dictionary:
	var cd_res := _read_central_directory(f)
	if not bool(cd_res["ok"]):
		return {"ok": false, "error": str(cd_res["error"])}

	var entries: Array = cd_res["entries"]
	if entries.is_empty():
		return {"ok": false, "error": UiText.t("patches.err.archive_empty")}

	var file_entries: Array[Dictionary] = []
	var normalized_map := {}
	var top_segments := {}
	var total_bytes := 0

	for entry_v in entries:
		var entry: Dictionary = entry_v
		var raw_path := str(entry["raw"])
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
				"error": UiText.t("patches.err.disallowed_extension", {"path": norm}),
			}

		var method := int(entry["method"])
		if method != _ZIP_METHOD_STORED and method != _ZIP_METHOD_DEFLATE:
			return {
				"ok": false,
				"error": UiText.t("patches.err.unsupported_zip_method_file", {"method": method, "path": norm}),
			}

		var slash := norm.find("/")
		if slash > 0:
			top_segments[norm.substr(0, slash)] = true
		else:
			top_segments[""] = true

		entry["norm"] = norm
		normalized_map[norm] = entry
		file_entries.append(entry)
		total_bytes += int(entry["uncomp_size"])

	if file_entries.is_empty():
		return {"ok": false, "error": UiText.t("patches.err.archive_no_files")}

	# Locate patch.json at archive root OR inside a single top-level directory.
	var strip_prefix := ""
	var manifest_entry: Dictionary = {}
	if normalized_map.has("patch.json"):
		strip_prefix = ""
		manifest_entry = normalized_map["patch.json"]
	elif top_segments.size() == 1 and not top_segments.has(""):
		var only_dir := str(top_segments.keys()[0])
		var nested_manifest := only_dir + "/patch.json"
		if normalized_map.has(nested_manifest):
			strip_prefix = only_dir + "/"
			manifest_entry = normalized_map[nested_manifest]

	if manifest_entry.is_empty():
		return {
			"ok": false,
			"error": UiText.t("patches.err.archive_missing_manifest"),
		}

	var manifest_read := _read_zip_entry(f, manifest_entry)
	if not bool(manifest_read["ok"]):
		return {"ok": false, "error": UiText.t("patches.err.read_manifest_failed", {"error": str(manifest_read["error"])})}
	var manifest_text := (manifest_read["bytes"] as PackedByteArray).get_string_from_utf8()
	var m_res := _validate_manifest_text(manifest_text)
	if not bool(m_res["ok"]):
		return {"ok": false, "error": str(m_res["error"])}
	var manifest: Dictionary = m_res["manifest"]

	if str(manifest["type"]) == "database":
		var db_key := strip_prefix + "database/open_football.sqlite"
		if not normalized_map.has(db_key):
			return {
				"ok": false,
				"error": UiText.t("patches.err.archive_missing_db"),
			}

	# Sort by local header offset so extraction performs strictly sequential reads.
	file_entries.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		return int(a["local_off"]) < int(b["local_off"])
	)

	return {
		"ok": true,
		"error": "",
		"manifest": manifest,
		"strip_prefix": strip_prefix,
		"file_entries": file_entries,
		"file_count": file_entries.size(),
		"total_bytes": total_bytes,
	}


static func _read_central_directory(f: FileAccess) -> Dictionary:
	var file_size := f.get_length()
	if file_size < 22:
		return {"ok": false, "error": UiText.t("patches.err.zip_too_small")}

	var tail_len := mini(file_size, 65557)
	var tail_start := file_size - tail_len
	f.seek(tail_start)
	var tail := f.get_buffer(tail_len)
	if tail.size() < 22:
		return {"ok": false, "error": UiText.t("patches.err.zip_trailer_read")}

	var eocd_rel := -1
	var i := tail.size() - 22
	while i >= 0:
		if tail.decode_u32(i) == _SIG_EOCD:
			var comment_len := tail.decode_u16(i + 20)
			if i + 22 + comment_len == tail.size():
				eocd_rel = i
				break
		i -= 1

	if eocd_rel < 0:
		return {"ok": false, "error": UiText.t("patches.err.zip_no_eocd")}

	var eocd_off := tail_start + eocd_rel
	var cd_entries := tail.decode_u16(eocd_rel + 10)
	var cd_size := tail.decode_u32(eocd_rel + 12)
	var cd_offset := tail.decode_u32(eocd_rel + 16)

	# Check ZIP64 End of Central Directory Locator right before EOCD.
	var needs_z64 := (cd_entries == 0xFFFF or cd_size == 0xFFFFFFFF or cd_offset == 0xFFFFFFFF)
	if eocd_off >= 20:
		var loc_off := eocd_off - 20
		var loc_buf: PackedByteArray
		if loc_off >= tail_start:
			loc_buf = tail.slice(loc_off - tail_start, loc_off - tail_start + 20)
		else:
			f.seek(loc_off)
			loc_buf = f.get_buffer(20)
		if loc_buf.size() == 20 and loc_buf.decode_u32(0) == _SIG_Z64_LOC:
			var z64_eocd_off := loc_buf.decode_u64(8)
			if z64_eocd_off < 0 or z64_eocd_off + 56 > file_size:
				return {"ok": false, "error": UiText.t("patches.err.zip64_eocd_offset")}
			f.seek(z64_eocd_off)
			var z64 := f.get_buffer(56)
			if z64.size() < 56 or z64.decode_u32(0) != _SIG_Z64_EOCD:
				return {"ok": false, "error": UiText.t("patches.err.zip64_eocd_record")}
			cd_entries = z64.decode_u64(32)
			cd_size = z64.decode_u64(40)
			cd_offset = z64.decode_u64(48)
		elif needs_z64:
			return {"ok": false, "error": UiText.t("patches.err.zip64_missing_locator")}

	if cd_offset < 0 or cd_size < 0 or cd_offset + cd_size > file_size:
		return {"ok": false, "error": UiText.t("patches.err.zip_corrupt_cd_bounds")}

	f.seek(cd_offset)
	var cd := f.get_buffer(cd_size)
	if cd.size() != cd_size:
		return {"ok": false, "error": UiText.t("patches.err.zip_cd_read")}

	var entries: Array[Dictionary] = []
	var pos := 0
	var count := 0
	while pos + 46 <= cd.size() and count < cd_entries:
		if cd.decode_u32(pos) != _SIG_CDH:
			return {"ok": false, "error": UiText.t("patches.err.zip_corrupt_cd_entry", {"index": count})}
		var method := cd.decode_u16(pos + 10)
		var crc32 := cd.decode_u32(pos + 16)
		var comp_size := cd.decode_u32(pos + 20)
		var uncomp_size := cd.decode_u32(pos + 24)
		var name_len := cd.decode_u16(pos + 28)
		var extra_len := cd.decode_u16(pos + 30)
		var comment_len := cd.decode_u16(pos + 32)
		var local_off := cd.decode_u32(pos + 42)

		var name_start := pos + 46
		var extra_start := name_start + name_len
		var next_pos := extra_start + extra_len + comment_len
		if next_pos > cd.size():
			return {"ok": false, "error": UiText.t("patches.err.zip_truncated_cd_entry", {"index": count})}

		var raw_name := cd.slice(name_start, extra_start).get_string_from_utf8()

		# Resolve ZIP64 extra field (header ID 0x0001) when 32-bit fields saturate.
		if extra_len > 0 and (uncomp_size == 0xFFFFFFFF or comp_size == 0xFFFFFFFF or local_off == 0xFFFFFFFF):
			var ep := extra_start
			var extra_end := extra_start + extra_len
			while ep + 4 <= extra_end:
				var hid := cd.decode_u16(ep)
				var hsz := cd.decode_u16(ep + 2)
				var dpos := ep + 4
				if dpos + hsz > extra_end:
					break
				if hid == 0x0001:
					var zp := dpos
					if uncomp_size == 0xFFFFFFFF and zp + 8 <= dpos + hsz:
						uncomp_size = cd.decode_u64(zp)
						zp += 8
					if comp_size == 0xFFFFFFFF and zp + 8 <= dpos + hsz:
						comp_size = cd.decode_u64(zp)
						zp += 8
					if local_off == 0xFFFFFFFF and zp + 8 <= dpos + hsz:
						local_off = cd.decode_u64(zp)
					break
				ep = dpos + hsz

		entries.append({
			"raw": raw_name,
			"method": method,
			"crc32": crc32,
			"comp_size": comp_size,
			"uncomp_size": uncomp_size,
			"local_off": local_off,
		})
		pos = next_pos
		count += 1

	return {"ok": true, "error": "", "entries": entries}


static func _read_zip_entry(f: FileAccess, entry: Dictionary) -> Dictionary:
	var local_off := int(entry["local_off"])
	var comp_size := int(entry["comp_size"])
	var uncomp_size := int(entry["uncomp_size"])
	var method := int(entry["method"])
	var crc32 := int(entry["crc32"])
	var file_size := f.get_length()

	if local_off < 0 or local_off + 30 > file_size:
		return {"ok": false, "error": UiText.t("patches.err.zip_invalid_lfh_offset")}

	f.seek(local_off)
	var lfh := f.get_buffer(30)
	if lfh.size() < 30 or lfh.decode_u32(0) != _SIG_LFH:
		return {"ok": false, "error": UiText.t("patches.err.zip_invalid_lfh_sig")}

	var name_len := lfh.decode_u16(26)
	var extra_len := lfh.decode_u16(28)
	var data_off := local_off + 30 + name_len + extra_len
	if data_off < 0 or data_off + comp_size > file_size:
		return {"ok": false, "error": UiText.t("patches.err.zip_entry_past_eof")}

	if uncomp_size == 0:
		return {"ok": true, "error": "", "bytes": PackedByteArray()}

	f.seek(data_off)
	var raw := f.get_buffer(comp_size)
	if raw.size() != comp_size:
		return {"ok": false, "error": UiText.t("patches.err.zip_unexpected_eof")}

	if method == _ZIP_METHOD_STORED:
		return {"ok": true, "error": "", "bytes": raw}

	if method == _ZIP_METHOD_DEFLATE:
		# Wrap raw RFC 1951 deflate payload in a standard 10-byte GZIP header +
		# 8-byte CRC32/ISIZE trailer so Godot's native C++ zlib inflate verifies
		# CRC32 and decompresses in a single native call.
		var gz := PackedByteArray(_GZIP_HEADER)
		gz.append_array(raw)
		var tail := PackedByteArray()
		tail.resize(8)
		tail.encode_u32(0, crc32)
		tail.encode_u32(4, uncomp_size & 0xFFFFFFFF)
		gz.append_array(tail)
		var decomp := gz.decompress(uncomp_size, FileAccess.COMPRESSION_GZIP)
		if decomp.size() != uncomp_size:
			return {"ok": false, "error": UiText.t("patches.err.zip_deflate_failed")}
		return {"ok": true, "error": "", "bytes": decomp}

	return {"ok": false, "error": UiText.t("patches.err.unsupported_zip_method", {"method": method})}


static func _check_entry_path_safety(raw_path: String) -> String:
	if raw_path.is_empty():
		return UiText.t("patches.err.archive_empty_path")
	for i in range(raw_path.length()):
		var c := raw_path.unicode_at(i)
		if c < 32 or c == 127:
			return UiText.t("patches.err.archive_control_chars", {"path": raw_path})
	if raw_path.begins_with("/") or raw_path.begins_with("\\"):
		return UiText.t("patches.err.archive_abs_path", {"path": raw_path})
	if raw_path.contains(":"):
		return UiText.t("patches.err.archive_forbidden_colon", {"path": raw_path})
	var norm := raw_path.replace("\\", "/")
	var trimmed := norm.trim_suffix("/")
	for seg in trimmed.split("/"):
		if seg == ".." or seg == ".":
			return UiText.t("patches.err.archive_path_traversal", {"segment": seg, "path": raw_path})
	return ""


static func _validate_manifest_text(raw_text: String) -> Dictionary:
	if raw_text.is_empty():
		return {"ok": false, "error": UiText.t("patches.err.manifest_empty")}
	var text := raw_text
	if text.unicode_at(0) == 0xFEFF:
		text = text.substr(1)
	var parsed = JSON.parse_string(text)
	if typeof(parsed) != TYPE_DICTIONARY:
		return {"ok": false, "error": UiText.t("patches.err.manifest_invalid_json")}
	var d: Dictionary = parsed

	var fmt = d.get("format_version", -1)
	if (typeof(fmt) != TYPE_INT and typeof(fmt) != TYPE_FLOAT) \
			or int(fmt) != PatchStore.FORMAT_VERSION \
			or float(fmt) != float(PatchStore.FORMAT_VERSION):
		return {"ok": false, "error": UiText.t("patches.err.manifest_unsupported_version", {"version": str(fmt)})}

	var pid := str(d.get("id", "")).strip_edges()
	if not PatchStore.is_valid_patch_id(pid):
		return {"ok": false, "error": UiText.t("patches.err.manifest_invalid_id", {"id": pid})}

	var pname := str(d.get("name", "")).strip_edges()
	if pname.is_empty():
		return {"ok": false, "error": UiText.t("patches.err.missing_name")}

	var ptype := str(d.get("type", "")).strip_edges()
	if not PatchStore.VALID_TYPES.has(ptype):
		return {"ok": false, "error": UiText.t("patches.err.manifest_invalid_type", {"type": ptype})}

	var music_mode := str(d.get("music_mode", "append")).strip_edges()
	if not PatchStore.VALID_MUSIC_MODES.has(music_mode):
		return {"ok": false, "error": UiText.t("patches.err.manifest_invalid_music_mode", {"mode": music_mode})}

	var compat = d.get("compatible_datapacks", ["*"])
	if typeof(compat) != TYPE_ARRAY:
		return {"ok": false, "error": UiText.t("patches.err.manifest_compat_array")}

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
	return _find_existing_local_patch_in_root(patch_id, PatchRegistry.local_patches_root())


static func _find_existing_local_patch_in_root(patch_id: String, local_root: String) -> String:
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
	f: FileAccess,
	file_entries: Array,
	strip_prefix: String,
	tmp_dir: String,
	total_bytes: int,
	job: ImportJob
) -> String:
	var created_dirs := {tmp_dir: true}
	var total := file_entries.size()
	var done := 0
	var bytes_done := 0
	var last_report_ms := 0

	for item_v in file_entries:
		if job != null and (done & 31) == 0 and job.is_cancel_requested():
			return UiText.t("patches.err.import_cancelled")
		var item: Dictionary = item_v
		var norm := str(item["norm"])
		var rel := norm.substr(strip_prefix.length()) if not strip_prefix.is_empty() else norm
		if rel.is_empty():
			done += 1
			continue
		var dst := tmp_dir.path_join(rel)
		var parent := dst.get_base_dir()
		if not created_dirs.has(parent):
			if not DirAccess.dir_exists_absolute(parent):
				if DirAccess.make_dir_recursive_absolute(parent) != OK:
					return UiText.t("patches.err.create_dir_failed", {"path": parent})
			created_dirs[parent] = true

		var read_res := _read_zip_entry(f, item)
		if not bool(read_res["ok"]):
			return UiText.t("patches.err.extract_entry_failed", {"path": rel, "error": str(read_res["error"])})

		var out_file := FileAccess.open(dst, FileAccess.WRITE)
		if out_file == null:
			return UiText.t("patches.err.write_file_failed", {"path": dst})
		var bytes: PackedByteArray = read_res["bytes"]
		if not bytes.is_empty():
			out_file.store_buffer(bytes)
		out_file.close()

		done += 1
		bytes_done += int(item["uncomp_size"])
		if job != null:
			var now_ms := Time.get_ticks_msec()
			if done == total or (now_ms - last_report_ms) >= 50:
				last_report_ms = now_ms
				job.set_progress("extracting", done, total, bytes_done, total_bytes, rel)

	return ""
