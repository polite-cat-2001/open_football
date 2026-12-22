extends SceneTree
# Headless verification for Ticket 03: compact JSON (SAVE_VERSION = 2),
# .meta.json sidecars, CareerSaveStore.scan_meta(), CareerFactory.list_entries(),
# and MainMenu / CareerStart CONTINUE tile (including UNEMPLOYED saves).
#
# Run: godot --headless --path . -s res://tests/check_career_save_meta.gd

var failures: Array[String] = []
var _dir := ""


func _init() -> void:
	call_deferred("_run")


func _check(condition: bool, message: String) -> void:
	if condition:
		print("  ok: ", message)
	else:
		failures.append(message)
		print("  FAIL: ", message)


func _cleanup() -> void:
	CareerSaveStore.root_override = ""
	if _dir.is_empty():
		return
	var d := DirAccess.open(_dir)
	if d != null:
		d.list_dir_begin()
		var n := d.get_next()
		while not n.is_empty():
			if not d.current_is_dir():
				d.remove(n)
			n = d.get_next()
		d.list_dir_end()
	DirAccess.remove_absolute(ProjectSettings.globalize_path(_dir))


func _finish() -> void:
	_cleanup()
	print("== check_career_save_meta: ", "PASS" if failures.is_empty() else "FAIL",
		" (", failures.size(), " failures) ==")
	quit(0 if failures.is_empty() else 1)


func _run() -> void:
	_dir = "user://career_meta_test_%d" % Time.get_ticks_usec()
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(_dir))
	CareerSaveStore.root_override = _dir

	var store := CareerSaveStore.new(_dir)
	var catalog := TeamCatalog.shared()
	_check(catalog.load_data_root(), "shared catalog opens DB: " + catalog.error)
	if not catalog.is_loaded():
		_finish()
		return

	# 1. Compact JSON + SAVE_VERSION == 2 + atomic sidecar creation.
	var c1 := CareerFactory.create(catalog, 131, "Manager One", 189, 101)
	c1.data["updated_at"] = "2026-10-10T10:00:00Z"
	_check(Career.SAVE_VERSION == 2, "Career.SAVE_VERSION stays 2")
	_check(store.save(c1), "save(c1) succeeds: " + store.last_error)

	var save_path := store.path_for(c1.id)
	var meta_path := store.meta_path_for(c1.id)
	var raw_text := FileAccess.get_file_as_string(save_path)
	_check(not raw_text.contains("\n  "), "main save JSON is compact (no pretty-print indentation)")
	_check(FileAccess.file_exists(meta_path), "sidecar .meta.json was written")

	var meta = JSON.parse_string(FileAccess.get_file_as_string(meta_path))
	_check(meta is Dictionary, "sidecar parses as Dictionary")
	if meta is Dictionary:
		var m := meta as Dictionary
		_check(int(m.get("version", 0)) == 2
			and str(m.get("id", "")) == c1.id
			and int(m.get("seed", 0)) == 101
			and str(m.get("club_id", "")) == "131"
			and str(m.get("league_id", "")) == "ES1"
			and not bool(m.get("unemployed", true))
			and str((m.get("manager", {}) as Dictionary).get("name", "")) == "Manager One"
			and int(m.get("save_mtime", -1)) == FileAccess.get_modified_time(save_path),
			"sidecar schema matches spec §4.3 with exact save_mtime")

	# 2. Orphaned .meta.json is ignored by both scan() and scan_meta().
	var orphan_id := "11111111111111111111111111111111"
	var orphan_file := FileAccess.open(_dir.path_join(orphan_id + ".meta.json"), FileAccess.WRITE)
	orphan_file.store_string(JSON.stringify({"version": 2, "id": orphan_id, "manager": {"name": "Ghost"}}))
	orphan_file.close()
	_check(store.scan().size() == 1, "scan() ignores *.meta.json and orphaned sidecars")
	_check(store.scan_meta().size() == 1, "scan_meta() ignores *.meta.json and orphaned sidecars")

	# 3. Pretty-JSON legacy v2 save without .meta.json + lazy sidecar regeneration.
	var c2 := CareerFactory.create(catalog, 418, "Pretty Legacy", 189, 202)
	c2.data["updated_at"] = "2026-10-12T12:30:00Z"
	var c2_file := FileAccess.open(store.path_for(c2.id), FileAccess.WRITE)
	c2_file.store_string(JSON.stringify(c2.to_save(), "  ", false))
	c2_file.close()
	_check(not FileAccess.file_exists(store.meta_path_for(c2.id)),
		"legacy pretty-JSON save initially has no .meta.json")
	var scanned := store.scan_meta()
	_check(scanned.size() == 2, "scan_meta() returns both saves")
	_check(FileAccess.file_exists(store.meta_path_for(c2.id)),
		"scan_meta() lazily regenerated missing .meta.json for legacy save")

	# 4. Stale save_mtime triggers fallback & sidecar refresh.
	var stale_meta: Dictionary = JSON.parse_string(FileAccess.get_file_as_string(meta_path))
	stale_meta["save_mtime"] = int(stale_meta["save_mtime"]) - 99
	stale_meta["date"] = "1999-01-01"
	var mf := FileAccess.open(meta_path, FileAccess.WRITE)
	mf.store_string(JSON.stringify(stale_meta))
	mf.close()
	var after_stale := store.scan_meta()
	var refreshed_c1 := {}
	for e in after_stale:
		if str(e["id"]) == c1.id:
			refreshed_c1 = e["meta"]
	_check(str(refreshed_c1.get("date", "")) == c1.date
		and int(refreshed_c1.get("save_mtime", -1)) == FileAccess.get_modified_time(save_path),
		"stale save_mtime triggers fallback load and refreshes .meta.json")

	# 5. UNEMPLOYED save + incompatible/corrupt saves + CareerFactory.list_entries() parity.
	var c3 := CareerFactory.create(catalog, 131, "Free Boss", 189, 303)
	c3.data["unemployed"] = true
	c3.data["club_id"] = ""
	c3.data["league_id"] = ""
	c3.data["updated_at"] = "2026-10-15T15:45:00Z"
	_check(store.save(c3), "unemployed career saves cleanly")

	var bad_ver := c1.to_save()
	bad_ver["version"] = 99
	bad_ver["updated_at"] = "2026-10-01T00:00:00Z"
	var bad_ver_id := "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
	var bvf := FileAccess.open(_dir.path_join(bad_ver_id + ".json"), FileAccess.WRITE)
	bvf.store_string(JSON.stringify(bad_ver))
	bvf.close()

	var corrupt_id := "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
	var cf := FileAccess.open(_dir.path_join(corrupt_id + ".json"), FileAccess.WRITE)
	cf.store_string("{corrupt")
	cf.close()

	var listed := CareerFactory.list_entries(store, catalog)
	_check(listed.size() == 5, "list_entries returns all 5 saves (got %d)" % listed.size())
	_check(str(listed[0]["id"]) == c3.id and bool(listed[0].get("unemployed", false))
		and str(listed[0].get("club_name", "")) == "UNEMPLOYED"
		and str(listed[0].get("league_name", "")) == "FREE AGENT",
		"list_entries orders latest first and formats UNEMPLOYED entry identically")
	_check(str(listed[1]["id"]) == c2.id and bool(listed[1].get("compatible", false)),
		"list_entries preserves club entry order and compatibility")
	_check(not FileAccess.file_exists(_dir.path_join(bad_ver_id + ".meta.json"))
		and not FileAccess.file_exists(_dir.path_join(corrupt_id + ".meta.json")),
		"scan_meta does not create .meta.json for incompatible or corrupt saves")

	# 6. Timing check on fresh sidecars (4 valid saves <= 10 ms).
	var c4 := CareerFactory.create(catalog, 13, "Club Four", 189, 404)
	c4.data["updated_at"] = "2026-10-11T08:00:00Z"
	store.save(c4)
	# Remove bad_ver & corrupt for clean 4-save fast-path timing.
	DirAccess.remove_absolute(ProjectSettings.globalize_path(_dir.path_join(bad_ver_id + ".json")))
	DirAccess.remove_absolute(ProjectSettings.globalize_path(_dir.path_join(corrupt_id + ".json")))
	var t0 := Time.get_ticks_usec()
	var fast_entries := store.scan_meta()
	var scan_ms := float(Time.get_ticks_usec() - t0) / 1000.0
	_check(fast_entries.size() == 4 and scan_ms <= 10.0,
		"scan_meta() on 4 fresh saves took %.2f ms (<= 10 ms)" % scan_ms)

	# 7. MainMenu and CareerStart CONTINUE tile for UNEMPLOYED (latest) and Club save.
	var main_menu := (load("res://scenes/main_menu.tscn") as PackedScene).instantiate()
	root.add_child(main_menu)
	await process_frame
	_check(not main_menu.continue_tile.disabled
		and main_menu.continue_tile.subtitle == "UNEMPLOYED · Free Boss"
		and main_menu._career_catalog == TeamCatalog.shared(),
		"MainMenu shows UNEMPLOYED latest save via scan_meta and TeamCatalog.shared()")
	main_menu.queue_free()
	await process_frame

	var career_start := (load("res://scenes/career_start.tscn") as PackedScene).instantiate()
	root.add_child(career_start)
	await process_frame
	_check(not career_start.continue_tile.disabled
		and career_start.continue_tile.subtitle == "UNEMPLOYED · Free Boss"
		and career_start._catalog == TeamCatalog.shared()
		and CareerSession.catalog == TeamCatalog.shared(),
		"CareerStart shows UNEMPLOYED latest save via scan_meta and TeamCatalog.shared()")

	# 8. Delete removes both .json and .meta.json; next latest is club save c2.
	_check(store.delete(c3.id), "delete(c3) succeeds")
	_check(not FileAccess.file_exists(store.path_for(c3.id))
		and not FileAccess.file_exists(store.meta_path_for(c3.id)),
		"delete() removes both .json and .meta.json")
	career_start._refresh()
	_check(not career_start.continue_tile.disabled
		and career_start.continue_tile.subtitle.contains("Pretty Legacy"),
		"CareerStart falls through to next latest club save after delete")
	career_start.queue_free()
	await process_frame

	_finish()
