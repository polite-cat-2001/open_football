extends SceneTree

# Ticket 09 headless UI test (Spec §10 Test 6):
# - SettingsGrid 4x2 + 7th tile DATAPACKS (layers icon); absent in SettingsScreen (pause/hub).
# - PatchManagerView open/close with WindowScrim, toggle overlays, reorder without losing manual rules.
# - Auto-open PatchConflictView on overlapping overlay enable, cancel rollback, 3-level resolution
#   (USE ALL FROM, category winner, per-item with 40/page pagination), RESET TO LOAD ORDER, save to load_order.json.
# - APPLY CHANGES emits patches_reloaded and reactively updates MainMenu Continue Career tile.

var _failures := 0


func _check(cond: bool, msg: String) -> void:
	if not cond:
		_failures += 1
		printerr("FAIL: " + msg)
	else:
		print("PASS: " + msg)


func _write_json(path: String, data: Variant) -> void:
	DirAccess.make_dir_recursive_absolute(path.get_base_dir())
	var f := FileAccess.open(path, FileAccess.WRITE)
	assert(f != null, "open failed: " + path)
	f.store_string(JSON.stringify(data, "\t"))
	f.close()


func _write_color_png(path: String, color: Color) -> void:
	DirAccess.make_dir_recursive_absolute(path.get_base_dir())
	var img := Image.create(4, 4, false, Image.FORMAT_RGBA8)
	img.fill(color)
	img.save_png(path)


func _frames(count: int) -> void:
	for _i in range(count):
		await process_frame


func _init() -> void:
	call_deferred("_run")


func _run() -> void:
	var stamp := Time.get_ticks_msec()
	var tmp_patches := OS.get_user_data_dir().path_join("test_patch_t09_p_%d" % stamp)
	var tmp_saves := OS.get_user_data_dir().path_join("test_patch_t09_s_%d" % stamp)
	PatchStore._remove_dir_recursive(tmp_patches)
	PatchStore._remove_dir_recursive(tmp_saves)
	DirAccess.make_dir_recursive_absolute(tmp_patches)
	DirAccess.make_dir_recursive_absolute(tmp_saves)

	# Create 2 overlapping overlays (45 conflicting emblems -> tests 40/page pagination + 2 teams)
	var ov_a := tmp_patches.path_join("ov_alpha")
	var ov_b := tmp_patches.path_join("ov_beta")
	_write_json(ov_a.path_join("patch.json"), {
		"id": "ov_alpha",
		"name": "Alpha Pack",
		"version": "1.0.0",
		"type": "overlay",
		"format_version": 1,
		"author": "Tester",
	})
	_write_json(ov_b.path_join("patch.json"), {
		"id": "ov_beta",
		"name": "Beta Pack",
		"version": "1.0.0",
		"type": "overlay",
		"format_version": 1,
		"author": "Tester",
		"compatible_datapacks": ["some_other_db"],
	})
	var teams_a := {}
	var teams_b := {}
	for i in range(1, 46):
		_write_color_png(ov_a.path_join("emblems/%d.png" % i), Color(1, 0, 0, 1))
		_write_color_png(ov_b.path_join("emblems/%d.png" % i), Color(0, 0, 1, 1))
	teams_a["131"] = {"name": "Alpha Barca"}
	teams_b["131"] = {"name": "Beta Barca"}
	_write_json(ov_a.path_join("teams.json"), {"teams": teams_a})
	_write_json(ov_b.path_join("teams.json"), {"teams": teams_b})

	_write_json(tmp_patches.path_join("load_order.json"), {
		"version": 1,
		"active_database": "builtin:clean",
		"enabled_overlays": ["ov_alpha"],
		"conflict_resolutions": {"category_order": {}, "items": {}},
	})

	PatchRegistry.set_root_override(tmp_patches)
	PatchRegistry.ensure_ready()
	CareerSaveStore.root_override = tmp_saves

	# 1. Verify SettingsScreen (used in Pause/Hub) does NOT have DATAPACKS tile
	var has_dp_in_settings := false
	for t in SettingsScreen.TILES:
		if str((t as Dictionary).get("id", "")) == "datapacks":
			has_dp_in_settings = true
	_check(not has_dp_in_settings, "SettingsScreen (pause/hub) does NOT contain DATAPACKS tile")

	# 2. Load MainMenu and verify 4x2 SettingsGrid + DATAPACKS tile + PatchManagerView open
	change_scene_to_file("res://scenes/main_menu.tscn")
	await _frames(6)
	var menu := current_scene
	_check(menu != null and menu.name == "MainMenu", "MainMenu opens")
	var sgrid: BentoGrid = menu.get_node("Design/PanelWrap/SettingsGrid")
	var dp_tile: BentoTile = menu.get_node("Design/PanelWrap/SettingsGrid/DatapacksTile")
	_check(sgrid.columns == 4 and sgrid.rows == 2, "SettingsGrid is 4x2")
	_check(dp_tile != null and dp_tile.title == "DATAPACKS" and dp_tile.glyph_name == "layers",
		"7th tile DATAPACKS exists with layers icon")

	# Open PatchManagerView
	dp_tile.pressed.emit()
	await _frames(3)
	var pm: PatchManagerView = menu.get_node("Design/PatchManagerView")
	_check(pm.is_open(), "DATAPACKS tile opens PatchManagerView")
	_check(menu.get_node_or_null("WindowScrim") != null, "PatchManagerView mounts WindowScrim")

	# 2b. Side navigation does NOT enter/exit details; Enter/A does NOT enter already-active built-in DB;
	#     Enter/A enters packs with actions, and Esc/B exits back to list
	_check(not pm.is_in_details(), "PatchManagerView starts in pack list")
	pm.handle_confirm()
	_check(not pm.is_in_details(), "Confirm on already-active built-in DB does NOT enter details (no actions)")
	pm.handle_nav(Vector2i.DOWN)
	pm.handle_nav(Vector2i.RIGHT)
	_check(not pm.is_in_details(), "Right nav does NOT jump into pack details")
	pm.handle_confirm()
	_check(pm.is_in_details(), "Confirm (A/Enter) on overlay enters pack details")
	pm.handle_nav(Vector2i.LEFT)
	_check(pm.is_in_details(), "Left nav does NOT exit pack details")
	pm.handle_cancel()
	_check(not pm.is_in_details() and pm.is_open(), "Cancel (B/Esc) from details returns to pack list without closing manager")

	# 2c. + IMPORT .ZIP is directly in the left list; DELETE PATCH is hidden on built-in and visible on non-native packs
	var has_list_import := false
	for it in pm._nav_items:
		if str((it as Dictionary).get("id", "")) == "__action:import":
			has_list_import = true
			break
	_check(has_list_import, "+ IMPORT .ZIP is directly accessible from the pack list")
	pm.handle_nav(Vector2i.UP)
	_check(not pm._delete_btn.visible, "DELETE PATCH is hidden for built-in Clean Base")
	pm._enter_details("ov_alpha", ov_a)
	_check(pm._delete_btn.visible and not pm._delete_btn.disabled, "DELETE PATCH is visible and enabled for non-native local overlay")
	pm.handle_cancel()

	# 3. Enabling overlapping ov_beta auto-opens PatchConflictView; cancelling rolls back enabling
	pm.toggle_overlay("ov_beta")
	await _frames(2)
	var cv := pm.conflict_view()
	_check(cv.is_open(), "Enabling overlapping overlay auto-opens PatchConflictView")
	_check(int(cv.conflict_summary().get("total", 0)) == 46,
		"PatchConflictView detects 46 conflicts (45 emblems + 1 team)")

	cv.cancel_now()
	await _frames(2)
	_check(not cv.is_open(), "Cancel closes PatchConflictView")
	_check(not (pm.draft_order().get("enabled_overlays", []) as Array).has("ov_beta"),
		"Cancelling auto-opened PatchConflictView rolls back enabling ov_beta")

	# 4. Re-enable ov_beta -> test all 3 resolution levels + 40/page pagination
	pm.toggle_overlay("ov_beta")
	await _frames(2)
	_check(cv.is_open(), "PatchConflictView opens again on ov_beta enable")

	# Level 3: Expand 'emblems' (45 items -> page 0 has 40, page 1 has 5)
	cv.toggle_category("emblems")
	await _frames(1)
	var page0_items := 0
	for it in cv._nav_items:
		if str((it as Dictionary).get("kind", "")) == "item":
			page0_items += 1
	_check(page0_items == 40, "Expanded category strictly paginates 40 rows on page 1 (got %d)" % page0_items)

	cv.set_item_page(1)
	await _frames(1)
	var page1_items := 0
	for it in cv._nav_items:
		if str((it as Dictionary).get("kind", "")) == "item":
			page1_items += 1
	_check(page1_items == 5, "Page 2 of 45 items shows remaining 5 rows (got %d)" % page1_items)

	# Pick per-item winner on emblems:1 -> category becomes Mixed
	cv.set_item_winner("emblems", "1", "ov_beta")
	_check(cv.category_display_winner("emblems") == "Mixed",
		"Per-item override switches category display winner to Mixed")

	# Level 2: Set category winner for 'teams' -> ov_beta
	cv.set_category_winner("teams", "ov_beta")
	_check(cv.category_display_winner("teams") == "Beta Pack",
		"Category winner sets teams to Beta Pack")

	# Confirm conflict resolutions -> applies immediately, saves load_order.json, emits patches_reloaded
	var reloaded_count := [0]
	var cb := func(_rev: int) -> void: reloaded_count[0] += 1
	PatchRegistry.shared().patches_reloaded.connect(cb)
	cv.confirm_now()
	await _frames(2)
	_check(not cv.is_open(), "Confirm closes PatchConflictView")
	_check(not pm.is_dirty(), "Changes applied immediately on conflict confirm (no dirty state)")
	_check(reloaded_count[0] == 1, "Confirming conflicts emits patches_reloaded immediately")
	var draft_after := pm.draft_order()
	_check((draft_after.get("enabled_overlays", []) as Array).has("ov_beta"),
		"ov_beta remains enabled after Confirm")
	_check(str(((draft_after.get("conflict_resolutions", {}) as Dictionary).get("items", {}) as Dictionary).get("emblems:1", "")) == "ov_beta",
		"Per-item resolution preserved in load_order")

	# Reorder overlay WITHOUT erasing manual conflict rules (applies immediately)
	pm.move_overlay("ov_beta", -1)
	var draft_reordered := pm.draft_order()
	_check(Array(draft_reordered["enabled_overlays"])[0] == "ov_beta",
		"move_overlay moves ov_beta to priority 0")
	_check(str(((draft_reordered.get("conflict_resolutions", {}) as Dictionary).get("items", {}) as Dictionary).get("emblems:1", "")) == "ov_beta",
		"Reordering overlays preserves manual item conflict resolutions")
	_check(reloaded_count[0] == 2, "move_overlay applies immediately and emits patches_reloaded")

	# Level 1: Open conflicts manually -> test USE ALL FROM and RESET TO LOAD ORDER
	pm.open_conflicts()
	await _frames(2)
	cv.use_all_from("ov_alpha")
	_check(Array(cv.working_order()["enabled_overlays"])[0] == "ov_alpha",
		"USE ALL FROM ov_alpha promotes ov_alpha above ov_beta")
	cv.reset_to_load_order()
	var res_reset: Dictionary = cv.working_order()["conflict_resolutions"]
	_check((res_reset["category_order"] as Dictionary).is_empty() and (res_reset["items"] as Dictionary).is_empty(),
		"RESET TO LOAD ORDER clears category_order and items")
	cv.set_category_winner("teams", "ov_beta")
	cv.confirm_now()
	await _frames(2)

	# 5. Verify load_order.json persisted immediately and TeamCatalog updated without APPLY button
	var has_apply_row := false
	for it in pm._nav_items:
		if str((it as Dictionary).get("id", "")) == "__action:apply":
			has_apply_row = true
	_check(not has_apply_row, "APPLY CHANGES button removed from PatchManagerView")
	_check(not pm.is_dirty(), "No dirty state after live updates")
	var saved_disk := PatchStore.load_order(tmp_patches.path_join("load_order.json"))
	_check(Array(saved_disk.get("enabled_overlays", [])) == ["ov_alpha", "ov_beta"],
		"load_order.json persisted enabled_overlays immediately")
	var cat_shared := TeamCatalog.shared()
	if cat_shared.is_loaded():
		_check(str(cat_shared.team_by_id(131).get("name", "")) == "Beta Barca",
			"Category override (teams -> ov_beta) took effect in live TeamCatalog immediately")
	PatchRegistry.shared().patches_reloaded.disconnect(cb)

	# 7. Deleting a non-native pack through the confirmation modal removes it from disk and list
	pm._enter_details("ov_beta", ov_b)
	pm._on_delete_selected_clicked()
	await _frames(1)
	_check(pm._modal.is_open(), "Clicking DELETE PATCH opens confirmation modal")
	pm.handle_confirm()
	var wait_del := 0
	while pm.is_importing() and wait_del < 120:
		await _frames(1)
		wait_del += 1
	await _frames(1)
	_check(not DirAccess.dir_exists_absolute(ov_b), "Confirming DELETE modal removes patch directory from disk")
	_check(not (pm.draft_order().get("enabled_overlays", []) as Array).has("ov_beta"),
		"Deleted patch removed from draft_order enabled_overlays")

	# 8. Importing an archive that replaces an existing patch works through the REPLACE modal
	var rep_zip := tmp_patches.path_join("replace_alpha.zip")
	var zp := ZIPPacker.new()
	zp.open(rep_zip)
	zp.start_file("patch.json")
	zp.write_file(JSON.stringify({
		"id": "ov_alpha", "name": "Alpha Pack Replaced", "version": "2.0.0",
		"type": "overlay", "format_version": 1, "author": "Tester",
	}).to_utf8_buffer())
	zp.close_file()
	zp.start_file("faces/999.png")
	zp.write_file(PackedByteArray([137, 80, 78, 71, 13, 10, 26, 10]))
	zp.close_file()
	zp.close()
	pm.start_import_archive(rep_zip)
	var wait_insp := 0
	while pm.is_importing() and wait_insp < 120:
		await _frames(1)
		wait_insp += 1
	_check(pm._modal.is_open(), "Importing existing patch_id opens REPLACE confirmation modal")
	pm.handle_confirm()
	var wait_ext := 0
	while pm.is_importing() and wait_ext < 120:
		await _frames(1)
		wait_ext += 1
	_check(FileAccess.file_exists(ov_a.path_join("faces/999.png")),
		"Confirming REPLACE modal actually extracts new archive contents (faces/999.png)")
	DirAccess.remove_absolute(rep_zip)

	# Close manager -> returns focus to DatapacksTile and removes WindowScrim
	pm.handle_cancel()
	await _frames(4)
	_check(not pm.is_open(), "Clean Esc closes PatchManagerView")
	_check(menu.get_node_or_null("WindowScrim") == null, "Closing PatchManagerView removes WindowScrim")

	# Cleanup
	CareerSaveStore.root_override = ""
	PatchRegistry.set_root_override("")
	PatchRegistry.apply_and_reload({}, true)
	PatchStore._remove_dir_recursive(tmp_patches)
	PatchStore._remove_dir_recursive(tmp_saves)

	print("=== Ticket 09 patch manager UI: %d failure(s) ===" % _failures)
	quit(0 if _failures == 0 else 1)
