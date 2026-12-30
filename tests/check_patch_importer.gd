extends SceneTree
# Headless verification for Ticket 03: PatchImporter safe .zip/.ofpatch import,
# zip-slip protection, extension whitelist, patch_id duplicate lookup across
# custom folder names, Windows lock release, and .bak_* rollback (Spec §4.4, §10 Test 2).

const MINIMAL_SQLITE_ZLIB_B64 := "eNrt2s9K40AcwPEZY1p3pUZhISxFOuBFQYXiC2yVIGL3X83BHqREO0ohTd0mRffYq+/g0dfwkbx487SZMWu3B9l7+H6YJJNJ8vtN5vYLOfnZHmRaXY7GwyhTe2JVSCm+KCWEcPOtImYWi+0vKf7PFbt3n2revXBXToX34K17ycpj3gUAAAAAlETfrfr1upw2sug81tdx9FuP0+JQOegErTBQYWu/HahiUG0O+uroWxgcBh31o3P0tdXpquOgu60yHQ17s4vbKomGWoXBabh1tlj1fV9OP9ss5sbU7ty5DHbo/fixjq4m2mQwMf8N/32hYl7ixkZ/vS0tDs5chmLQ5jBPzieYBdxxKn6rLsUg6evb9Fecl969aJKN7HmviNJrFh1TbC+ZxezKqt9oyKm0E7kYTZJsPNDpW2dhbjJvw++/8mxGNVPIe88ibwAAAAAAoDyWpSPWQ51mcZT0X+v/J5E3AAAAAABQCqvSWdsIm6b4V237k8FHW/+/iLwBAAAAAIDScZ21D2GzZj8LsBoAAAAAAJQZ9T8AAAAAAOX3B9pBmjY="

var failures: Array[String] = []
var _tmp_root := ""


func _init() -> void:
	call_deferred("_run")


func _check(cond: bool, msg: String) -> void:
	if cond:
		print("  ok: ", msg)
	else:
		failures.append(msg)
		print("  FAIL: ", msg)


func _minimal_sqlite_bytes() -> PackedByteArray:
	return Marshalls.base64_to_raw(MINIMAL_SQLITE_ZLIB_B64).decompress(24576, FileAccess.COMPRESSION_DEFLATE)


func _make_zip(zip_path: String, entries: Dictionary) -> void:
	DirAccess.make_dir_recursive_absolute(zip_path.get_base_dir())
	var packer := ZIPPacker.new()
	var err := packer.open(zip_path)
	assert(err == OK, "ZIPPacker.open failed: %d" % err)
	for rel_path in entries.keys():
		packer.start_file(str(rel_path))
		var val = entries[rel_path]
		if val is PackedByteArray:
			packer.write_file(val)
		else:
			packer.write_file(str(val).to_utf8_buffer())
		packer.close_file()
	packer.close()


func _run() -> void:
	_tmp_root = OS.get_temp_dir().path_join("of_import_test_%d" % Time.get_ticks_usec()).simplify_path()
	DirAccess.make_dir_recursive_absolute(_tmp_root)

	_test_valid_root_and_nested_zip()
	_test_zip_slip_and_disallowed_extensions()
	_test_replace_by_patch_id_and_rollback()
	_test_replace_active_db_windows_lock_release()
	_test_async_import_and_progress()

	PatchImporter._debug_force_post_swap_error = false
	TeamCatalog.close_shared()
	PatchRegistry.set_root_override("")
	PatchStore._remove_dir_recursive(_tmp_root)

	print("----------------------------------------")
	if failures.is_empty():
		print("PASS: check_patch_importer (0 failures)")
		quit(0)
	else:
		print("FAIL: check_patch_importer (%d failures):" % failures.size())
		for f in failures:
			print("  - ", f)
		quit(1)


func _test_valid_root_and_nested_zip() -> void:
	print("[1] Valid .zip with patch.json at root and inside single nested folder")
	var patches_dir := _tmp_root.path_join("t1/patches")
	var zips_dir := _tmp_root.path_join("t1/zips")
	PatchRegistry.set_root_override(patches_dir)

	var root_zip := zips_dir.path_join("root_pack.zip")
	_make_zip(root_zip, {
		"patch.json": JSON.stringify({
			"format_version": 1, "id": "pack.root", "name": "Root Pack",
			"version": "1.0.0", "type": "overlay",
		}),
		"teams.json": JSON.stringify({"version": 1, "teams": {"131": {"name": "FC Root"}}}),
	})

	var insp := PatchImporter.inspect_archive(root_zip)
	_check(bool(insp["ok"]) and str(insp["patch_id"]) == "pack.root"
		and str(insp["name"]) == "Root Pack" and str(insp["version"]) == "1.0.0"
		and str(insp["type"]) == "overlay" and not bool(insp["needs_confirm"])
		and int(insp["file_count"]) == 2 and int(insp["total_bytes"]) > 0,
		"inspect_archive returns exact metadata for root-level zip")

	var imp := PatchImporter.import_archive(root_zip, false)
	_check(bool(imp["ok"]) and str(imp["patch_id"]) == "pack.root"
		and not bool(imp["replaced_active"])
		and FileAccess.file_exists(str(imp["installed_path"]).path_join("teams.json")),
		"import_archive extracts root-level zip into local patches dir")

	# Nested single top-level folder (.ofpatch extension)
	var nested_zip := zips_dir.path_join("nested_pack.ofpatch")
	_make_zip(nested_zip, {
		"MyCoolPackFolder/patch.json": JSON.stringify({
			"format_version": 1, "id": "pack.nested", "name": "Nested Pack",
			"version": "2.1.0", "type": "overlay",
		}),
		"MyCoolPackFolder/tournaments.json": JSON.stringify({"version": 1, "tournaments": {"ES1": {"name": "LaLiga"}}}),
		"MyCoolPackFolder/README.md": "# Nested pack",
	})
	var imp2 := PatchImporter.import_archive(nested_zip, false)
	_check(bool(imp2["ok"])
		and FileAccess.file_exists(str(imp2["installed_path"]).path_join("patch.json"))
		and FileAccess.file_exists(str(imp2["installed_path"]).path_join("tournaments.json")),
		"import_archive strips single top-level folder prefix cleanly")


func _test_zip_slip_and_disallowed_extensions() -> void:
	print("[2] Reject zip-slip paths and disallowed extensions before any disk writes")
	var patches_dir := _tmp_root.path_join("t2/patches")
	var zips_dir := _tmp_root.path_join("t2/zips")
	PatchRegistry.set_root_override(patches_dir)

	var valid_manifest := JSON.stringify({
		"format_version": 1, "id": "evil.pack", "name": "Evil",
		"version": "1.0.0", "type": "overlay",
	})

	var slip_zip := zips_dir.path_join("slip.zip")
	_make_zip(slip_zip, {"patch.json": valid_manifest, "../evil.txt": "pwned"})
	var r_slip := PatchImporter.import_archive(slip_zip, true)
	_check(not bool(r_slip["ok"]) and not FileAccess.file_exists(_tmp_root.path_join("t2/evil.txt")),
		"rejects '../evil.txt' zip-slip without writing anything")

	var abs_zip := zips_dir.path_join("abs.zip")
	_make_zip(abs_zip, {"patch.json": valid_manifest, "/etc/passwd.txt": "nope"})
	_check(not bool(PatchImporter.inspect_archive(abs_zip)["ok"]),
		"rejects absolute path '/etc/passwd.txt'")

	var win_zip := zips_dir.path_join("win.zip")
	_make_zip(win_zip, {"patch.json": valid_manifest, "C:\\foo\\bar.txt": "nope"})
	_check(not bool(PatchImporter.inspect_archive(win_zip)["ok"]),
		"rejects Windows drive path 'C:\\foo\\bar.txt'")

	for bad_ext in ["evil.exe", "payload.dll", "hook.gd", "bundle.pck", "run.bat", "script.ps1"]:
		var bad_zip := zips_dir.path_join("bad_%s.zip" % bad_ext.get_extension())
		_make_zip(bad_zip, {"patch.json": valid_manifest, bad_ext: "bad"})
		var res := PatchImporter.inspect_archive(bad_zip)
		_check(not bool(res["ok"]) and not str(res["error"]).is_empty(),
			"rejects disallowed file '%s' with error: %s" % [bad_ext, str(res["error"])])


func _test_replace_by_patch_id_and_rollback() -> void:
	print("[3] Replace existing patch by patch_id in custom folder name + .bak_* rollback")
	var patches_dir := _tmp_root.path_join("t3/patches")
	var zips_dir := _tmp_root.path_join("t3/zips")
	# Manually pre-install under a custom folder name (NOT equal to patch_id!)
	var custom_dir := patches_dir.path_join("my_custom_manual_folder")
	DirAccess.make_dir_recursive_absolute(custom_dir)
	var f := FileAccess.open(custom_dir.path_join("patch.json"), FileAccess.WRITE)
	f.store_string(JSON.stringify({
		"format_version": 1, "id": "pack.custom", "name": "Old Custom",
		"version": "1.0.0", "type": "overlay",
	}))
	f.close()
	var f2 := FileAccess.open(custom_dir.path_join("marker.txt"), FileAccess.WRITE)
	f2.store_string("v1_original")
	f2.close()

	PatchRegistry.set_root_override(patches_dir)
	PatchRegistry.ensure_manifest_ready()

	var v2_zip := zips_dir.path_join("custom_v2.zip")
	_make_zip(v2_zip, {
		"patch.json": JSON.stringify({
			"format_version": 1, "id": "pack.custom", "name": "New Custom",
			"version": "2.0.0", "type": "overlay",
		}),
		"marker.txt": "v2_updated",
	})

	# Step 1: inspect finds custom_dir by patch_id
	var insp := PatchImporter.inspect_archive(v2_zip)
	_check(bool(insp["ok"]) and bool(insp["needs_confirm"])
		and str(insp["existing_path"]).get_file() == "my_custom_manual_folder",
		"inspect_archive finds existing patch by patch_id in custom folder name")

	# Step 2a: overwrite=false returns already_exists
	var blocked := PatchImporter.import_archive(v2_zip, false)
	_check(not bool(blocked["ok"]) and str(blocked["error"]) == "already_exists",
		"import_archive(overwrite=false) returns error='already_exists'")

	# Step 2b: forced post-swap error rolls back .bak_* cleanly so v1 survives!
	PatchImporter._debug_force_post_swap_error = true
	var failed := PatchImporter.import_archive(v2_zip, true)
	PatchImporter._debug_force_post_swap_error = false
	_check(not bool(failed["ok"])
		and FileAccess.get_file_as_string(custom_dir.path_join("marker.txt")) == "v1_original",
		"post-swap failure rolls back .bak_* and preserves original v1 files")

	# Step 2c: overwrite=true replaces the EXACT same custom folder atomically
	var ok_rep := PatchImporter.import_archive(v2_zip, true)
	_check(bool(ok_rep["ok"])
		and str(ok_rep["installed_path"]).get_file() == "my_custom_manual_folder"
		and FileAccess.get_file_as_string(custom_dir.path_join("marker.txt")) == "v2_updated"
		and not DirAccess.dir_exists_absolute(patches_dir.path_join("pack.custom")),
		"import_archive(overwrite=true) atomically replaces existing custom folder without creating duplicate")


func _test_replace_active_db_windows_lock_release() -> void:
	print("[4] Replace active DB datapack on Windows (SQLite lock release + corrupt SQLite rollback)")
	var patches_dir := _tmp_root.path_join("t4/patches")
	var zips_dir := _tmp_root.path_join("t4/zips")
	PatchRegistry.set_root_override(patches_dir)

	var db_v1_zip := zips_dir.path_join("db_v1.zip")
	_make_zip(db_v1_zip, {
		"patch.json": JSON.stringify({
			"format_version": 1, "id": "db.live", "name": "Live DB v1",
			"version": "1.0.0", "type": "database",
		}),
		"database/open_football.sqlite": _minimal_sqlite_bytes(),
	})
	var r1 := PatchImporter.import_archive(db_v1_zip, false)
	_check(bool(r1["ok"]), "initial DB datapack imports cleanly")

	# Activate DB datapack and open its SQLite via TeamCatalog.shared() to lock the file handle on Windows!
	PatchRegistry.apply_and_reload({"active_database": "db.live", "enabled_overlays": []})
	var db_path := str(r1["installed_path"]).path_join("database/open_football.sqlite")
	var reader := SqliteReader.new()
	var cat := TeamCatalog.shared()
	cat._reader = reader
	var opened := reader.open(db_path)
	cat._loaded = opened
	_check(opened, "TeamCatalog.shared() holds live open handle to active DB sqlite")

	# Attempt replacing with CORRUPT SQLite -> must fail validation & roll back to valid v1!
	var db_corrupt_zip := zips_dir.path_join("db_corrupt.zip")
	_make_zip(db_corrupt_zip, {
		"patch.json": JSON.stringify({
			"format_version": 1, "id": "db.live", "name": "Corrupt DB",
			"version": "1.5.0", "type": "database",
		}),
		"database/open_football.sqlite": "NOT A VALID SQLITE FILE",
	})
	var r_corrupt := PatchImporter.import_archive(db_corrupt_zip, true)
	var after_rollback := PatchStore.validate_patch_dir(str(r1["installed_path"]), "local", false)
	_check(not bool(r_corrupt["ok"]) and str(after_rollback["status"]) == "ok"
		and str(after_rollback["version"]) == "1.0.0",
		"corrupt SQLite replacement fails validation and rolls back to valid v1")

	# Re-open handle to verify lock release on valid v2 replacement
	var reader2 := SqliteReader.new()
	cat._reader = reader2
	cat._loaded = reader2.open(db_path)

	var db_v2_zip := zips_dir.path_join("db_v2.zip")
	_make_zip(db_v2_zip, {
		"patch.json": JSON.stringify({
			"format_version": 1, "id": "db.live", "name": "Live DB v2",
			"version": "2.0.0", "type": "database",
		}),
		"database/open_football.sqlite": _minimal_sqlite_bytes(),
	})
	var r2 := PatchImporter.import_archive(db_v2_zip, true)
	_check(bool(r2["ok"]) and bool(r2["replaced_active"]),
		"active DB datapack replaced cleanly on Windows with replaced_active=true (error=%s)" % str(r2["error"]))

	# Verify no leftover .tmp_* or .bak_* directories remain
	var d := DirAccess.open(patches_dir)
	var leftover := false
	d.list_dir_begin()
	while true:
		var e := d.get_next()
		if e.is_empty():
			break
		if e.begins_with(".tmp_") or e.begins_with(".bak_"):
			leftover = true
	d.list_dir_end()
	_check(not leftover, "no leftover .tmp_* or .bak_* directories after import")


func _test_async_import_and_progress() -> void:
	print("[5] Background thread inspect + import with progress snapshot")
	var patches_dir := _tmp_root.path_join("t5/patches")
	var zips_dir := _tmp_root.path_join("t5/zips")
	PatchRegistry.set_root_override(patches_dir)

	var entries := {
		"patch.json": JSON.stringify({
			"format_version": 1, "id": "pack.async", "name": "Async Pack",
			"version": "1.2.0", "type": "overlay",
		}),
	}
	for i in range(40):
		entries["emblems/%d.txt" % i] = "payload_%d_data" % i
	var async_zip := zips_dir.path_join("async_pack.zip")
	_make_zip(async_zip, entries)

	var insp_job := PatchImporter.start_inspect_async(async_zip)
	var insp_snap := insp_job.wait_blocking()
	var insp_res: Dictionary = insp_snap.get("result", {})
	_check(bool(insp_snap.get("finished", false)) and bool(insp_res.get("ok", false))
		and str(insp_res.get("patch_id", "")) == "pack.async"
		and int(insp_res.get("file_count", 0)) == 41,
		"start_inspect_async finishes cleanly with full metadata and cached parse")

	var imp_job := PatchImporter.start_import_async(async_zip, false, insp_res.get("_parsed", {}) as Dictionary)
	var imp_snap := imp_job.wait_blocking()
	var imp_res: Dictionary = imp_snap.get("result", {})
	_check(bool(imp_snap.get("finished", false)) and bool(imp_res.get("ok", false))
		and int(imp_snap.get("done", 0)) == 41 and int(imp_snap.get("total", 0)) == 41
		and FileAccess.file_exists(str(imp_res.get("installed_path", "")).path_join("emblems/39.txt")),
		"start_import_async extracts all files on worker thread and reports 41/41 progress")
