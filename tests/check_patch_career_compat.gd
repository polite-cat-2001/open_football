extends SceneTree

# Ticket 07 headless test (Spec §10 Test 5):
# Career datapack compatibility, sidecar meta preservation, transparent cosmetic
# overlays on existing saves, SWITCH & LOAD / LOAD ANYWAY / hash mismatch modals.

const MINIMAL_SQLITE_ZLIB_B64 := "eNrt2s9K40AcwPEZY1p3pUZhISxFOuBFQYXiC2yVIGL3X83BHqREO0ohTd0mRffYq+/g0dfwkbx487SZMWu3B9l7+H6YJJNJ8vtN5vYLOfnZHmRaXY7GwyhTe2JVSCm+KCWEcPOtImYWi+0vKf7PFbt3n2revXBXToX34K17ycpj3gUAAAAAlETfrfr1upw2sug81tdx9FuP0+JQOegErTBQYWu/HahiUG0O+uroWxgcBh31o3P0tdXpquOgu60yHQ17s4vbKomGWoXBabh1tlj1fV9OP9ss5sbU7ty5DHbo/fixjq4m2mQwMf8N/32hYl7ixkZ/vS0tDs5chmLQ5jBPzieYBdxxKn6rLsUg6evb9Fecl969aJKN7HmviNJrFh1TbC+ZxezKqt9oyKm0E7kYTZJsPNDpW2dhbjJvw++/8mxGNVPIe88ibwAAAAAAoDyWpSPWQ51mcZT0X+v/J5E3AAAAAABQCqvSWdsIm6b4V237k8FHW/+/iLwBAAAAAIDScZ21D2GzZj8LsBoAAAAAAJQZ9T8AAAAAAOX3B9pBmjY="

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


func _write_text(path: String, text: String) -> void:
	DirAccess.make_dir_recursive_absolute(path.get_base_dir())
	var f := FileAccess.open(path, FileAccess.WRITE)
	assert(f != null, "open failed: " + path)
	f.store_string(text)
	f.close()


func _init() -> void:
	call_deferred("_run")


func _run() -> void:
	var data_root := OS.get_environment("GPF_DATA_ROOT")
	if data_root.is_empty():
		data_root = ProjectSettings.globalize_path("res://data")

	var stamp := Time.get_ticks_msec()
	var tmp_patches := OS.get_user_data_dir().path_join("test_patch_t07_p_%d" % stamp)
	var tmp_saves := OS.get_user_data_dir().path_join("test_patch_t07_s_%d" % stamp)
	PatchStore._remove_dir_recursive(tmp_patches)
	PatchStore._remove_dir_recursive(tmp_saves)
	DirAccess.make_dir_recursive_absolute(tmp_patches)
	DirAccess.make_dir_recursive_absolute(tmp_saves)

	PatchRegistry.set_root_override(tmp_patches)
	PatchRegistry.ensure_ready()
	CareerSaveStore.root_override = tmp_saves

	var cat := TeamCatalog.shared()
	_check(cat.load_data_root(data_root), "catalog loads on builtin:clean")
	var es1_teams := cat.teams_for_league("ES1")
	_check(not es1_teams.is_empty(), "ES1 has teams")
	var club_id := int(es1_teams[0]["id"])
	var orig_club_name := str(es1_teams[0]["name"])
	var orig_league_name := str(cat.league_by_id("ES1").get("name", ""))
	var squad := cat.career_squad(club_id, false)
	var real_pid := str(squad[0]["id"])
	var countries := cat.countries()
	var nat_id := int(countries[0]["id"])

	# 1. Create career on builtin:clean & verify datapack/club_name/league_name in data + .meta.json
	var career := CareerFactory.create(cat, club_id, "Coach Patch", nat_id, 12345, "real", "static")
	_check(career != null, "CareerFactory.create succeeds: " + CareerFactory.last_error)
	_check(str(career.data.get("club_name", "")) == orig_club_name,
		"career.data records club_name")
	_check(str(career.data.get("league_name", "")) == orig_league_name,
		"career.data records league_name")
	var dp: Dictionary = career.data.get("datapack", {})
	_check(str(dp.get("id", "")) == "builtin:clean" \
			and not str(dp.get("hash", "")).is_empty() \
			and str(dp.get("name", "")) == "Built-in Clean Base",
		"career.data records datapack {id, hash, name}")

	# Add a generated academy player to verify overlays never touch generated regens
	career.data["generated_players"] = {
		"gen_1": {
			"id": "gen_1",
			"name": "Youth Regen",
			"firstname": "Youth",
			"lastname": "Regen",
			"team_id": str(club_id),
			"role": "CM",
			"position": "Central Midfield",
			"birth_date": "2009-03-10",
			"age": 17,
			"overall": 62.0,
			"pot": 82.0,
		}
	}

	var store := CareerSaveStore.new(tmp_saves)
	_check(store.save(career), "save career succeeds")
	var meta_path := store.meta_path_for(career.id)
	_check(FileAccess.file_exists(meta_path), "sidecar .meta.json created")
	var meta_raw: Dictionary = JSON.parse_string(FileAccess.get_file_as_string(meta_path))
	_check(str(meta_raw.get("club_name", "")) == orig_club_name \
			and str(meta_raw.get("league_name", "")) == orig_league_name \
			and str((meta_raw.get("datapack", {}) as Dictionary).get("id", "")) == "builtin:clean",
		"meta_for copies club_name, league_name, datapack into sidecar")

	# 2. Enable cosmetic overlay on top of existing save -> transparent live updates, regen untouched
	var ov_dir := tmp_patches.path_join("ov_cosmetic")
	_write_json(ov_dir.path_join("patch.json"), {
		"id": "ov_cosmetic",
		"name": "Cosmetic Pack",
		"version": "1.0.0",
		"type": "overlay",
		"format_version": 1,
	})
	_write_json(ov_dir.path_join("tournaments.json"), {
		"tournaments": {
			"ES1": {"name": "Overlay Primera", "short_name": "OPR"},
			"CDR": {"name": "Overlay Copa", "short_name": "OCP"},
			"CL": {"name": "Overlay Champions", "short_name": "OCH"},
		},
		"confederations": {
			"UEFA": "OVERLAY_UEFA",
		},
	})
	_write_json(ov_dir.path_join("teams.json"), {
		"teams": {
			str(club_id): {"name": "Overlay Club", "shortname": "OVC"},
		}
	})
	_write_text(ov_dir.path_join("players.tsv"),
		"id\tname\tfirstname\tlastname\tbirth_date\n%s\tOverlay Star\tOverlay\tStar\t\n" % real_pid)

	var draft := PatchRegistry.current_load_order()
	draft["enabled_overlays"] = ["ov_cosmetic"]
	_check(PatchRegistry.apply_and_reload(draft, true), "apply cosmetic overlay succeeds")

	var entries_ov := CareerFactory.list_entries(store, cat)
	_check(entries_ov.size() == 1 \
			and str(entries_ov[0].get("compat_status", "")) == "ok" \
			and not bool(entries_ov[0].get("datapack_mismatch", true)) \
			and str(entries_ov[0].get("club_name", "")) == "Overlay Club" \
			and str(entries_ov[0].get("league_name", "")) == "Overlay Primera",
		"cosmetic overlay updates club/league names transparently with compat_status=='ok'")
	_check(TournamentNames.label("CDR") == "Overlay Copa",
		"domestic cup label updates via TournamentNames")
	_check(TournamentNames.label("CL") == "Overlay Champions",
		"continental competition label updates via TournamentNames")
	_check(TournamentNames.confederation_label("UEFA") == "OVERLAY_UEFA",
		"confederation eyebrow updates via TournamentNames")
	var zone_lbl := CareerTournamentModel._zone_label({
		"competition": "CL", "confederation": "UEFA", "entry": "league_phase",
	})
	_check(zone_lbl == "OCH",
		"CareerTournamentModel._zone_label reflects overlay short_name ('%s')" % zone_lbl)

	var loaded := store.load_career(career.id)
	var real_p := CareerPlayers.by_id(loaded, cat, real_pid, false)
	var gen_p := CareerPlayers.by_id(loaded, cat, "gen_1", false)
	_check(str(real_p.get("name", "")) == "Overlay Star",
		"real player name updates transparently under cosmetic overlay")
	_check(str(gen_p.get("name", "")) == "Youth Regen",
		"generated youth regen name is NOT altered by cosmetic overlay")

	# 3. Install an alternate DB pack and switch to it; verify sidecar regeneration + SWITCH & LOAD
	var db_alt := tmp_patches.path_join("db_alt")
	DirAccess.make_dir_recursive_absolute(db_alt.path_join("database"))
	_write_json(db_alt.path_join("patch.json"), {
		"id": "db_alt",
		"name": "Retro 2005 DB",
		"version": "1.0.0",
		"type": "database",
		"format_version": 1,
	})
	var z := Marshalls.base64_to_raw(MINIMAL_SQLITE_ZLIB_B64)
	var db_bytes := z.decompress(24576, FileAccess.COMPRESSION_DEFLATE)
	var f_db := FileAccess.open(db_alt.path_join("database/open_football.sqlite"), FileAccess.WRITE)
	f_db.store_buffer(db_bytes)
	f_db.close()

	var draft_alt := PatchRegistry.current_load_order()
	draft_alt["active_database"] = "db_alt"
	draft_alt["enabled_overlays"] = []
	_check(PatchRegistry.apply_and_reload(draft_alt, true), "switch active DB to db_alt")
	_check(PatchRegistry.active_database_id() == "db_alt", "active_database_id is now db_alt")

	# Delete sidecar .meta.json under the OTHER datapack and verify scan_meta() restores club_name/league_name/datapack
	DirAccess.remove_absolute(ProjectSettings.globalize_path(meta_path))
	_check(not FileAccess.file_exists(meta_path), "deleted sidecar .meta.json")
	var entries_alt := CareerFactory.list_entries(store, cat)
	_check(FileAccess.file_exists(meta_path), "scan_meta regenerated sidecar .meta.json")
	_check(entries_alt.size() == 1 \
			and bool(entries_alt[0].get("compatible", false)) \
			and bool(entries_alt[0].get("datapack_mismatch", false)) \
			and bool(entries_alt[0].get("datapack_installed", false)) \
			and str(entries_alt[0].get("compat_status", "")) == "switch_available" \
			and str(entries_alt[0].get("club_name", "")) == orig_club_name \
			and str(entries_alt[0].get("league_name", "")) == orig_league_name,
		"list_entries keeps save from builtin:clean visible under db_alt with fallback names and switch_available")

	# Verify MainMenu._refresh_career() shows Continue enabled for installed other datapack + SWITCH & LOAD works
	var menu_packed := load("res://scenes/main_menu.tscn") as PackedScene
	var menu := menu_packed.instantiate()
	root.add_child(menu)
	await process_frame
	_check(not menu.continue_tile.disabled,
		"MainMenu Continue tile stays enabled for save from other installed datapack")
	_check(str(menu._latest_career_compat.get("status", "")) == "switch_available",
		"MainMenu detects switch_available for Continue save")
	menu._continue_career()
	_check(menu._compat_modal.is_open(), "MainMenu Continue opens SWITCH & LOAD modal")
	var modal_ids: Array[String] = []
	for r in menu._compat_modal._rows:
		modal_ids.append(str(r.id))
	_check(modal_ids.has("switch_load") and modal_ids.has("cancel"),
		"MainMenu SWITCH & LOAD modal has switch_load and cancel actions")
	# Simulate clicking SWITCH & LOAD -> switches active database back to builtin:clean
	menu._on_compat_action("switch_load")
	_check(PatchRegistry.active_database_id() == "builtin:clean",
		"SWITCH & LOAD switches active database back to builtin:clean")
	menu.queue_free()
	await process_frame

	# 4. Verify uninstalled datapack (missing_can_force & missing_blocked) + hash mismatch (hash_warn & hash_blocked)
	var meta_uninst_ok := {
		"club_id": str(club_id),
		"league_id": "ES1",
		"unemployed": false,
		"datapack": {"id": "uninstalled_pack", "hash": "1111222233334444", "name": "Uninstalled Pack"},
	}
	var c_uninst_ok := CareerFactory.evaluate_datapack_compat(meta_uninst_ok, cat)
	_check(str(c_uninst_ok.get("status", "")) == "missing_can_force",
		"uninstalled datapack with existing club/league -> missing_can_force")

	var meta_uninst_bad := {
		"club_id": "9999999",
		"league_id": "NOPE",
		"unemployed": false,
		"datapack": {"id": "uninstalled_pack", "hash": "1111222233334444", "name": "Uninstalled Pack"},
	}
	var c_uninst_bad := CareerFactory.evaluate_datapack_compat(meta_uninst_bad, cat)
	_check(str(c_uninst_bad.get("status", "")) == "missing_blocked",
		"uninstalled datapack with missing club/league -> missing_blocked")

	var meta_hash_ok := {
		"club_id": str(club_id),
		"league_id": "ES1",
		"unemployed": false,
		"datapack": {"id": "builtin:clean", "hash": "0000000000000000", "name": "Built-in Clean Base"},
	}
	var c_hash_ok := CareerFactory.evaluate_datapack_compat(meta_hash_ok, cat)
	_check(str(c_hash_ok.get("status", "")) == "hash_warn",
		"same datapack id with different hash and existing club/league -> hash_warn")

	var meta_hash_bad := {
		"club_id": "9999999",
		"league_id": "NOPE",
		"unemployed": false,
		"datapack": {"id": "builtin:clean", "hash": "0000000000000000", "name": "Built-in Clean Base"},
	}
	var c_hash_bad := CareerFactory.evaluate_datapack_compat(meta_hash_bad, cat)
	_check(str(c_hash_bad.get("status", "")) == "hash_blocked",
		"same datapack id with different hash and missing club/league -> hash_blocked")

	var meta_legacy := {
		"club_id": str(club_id),
		"league_id": "ES1",
		"unemployed": false,
	}
	var c_legacy := CareerFactory.evaluate_datapack_compat(meta_legacy, cat)
	_check(str(c_legacy.get("status", "")) == "ok",
		"legacy save without datapack field loads with status 'ok'")

	# Verify CareerLoad modal actions for missing_can_force, missing_blocked, hash_warn, hash_blocked
	var load_packed := load("res://scenes/career_load.tscn") as PackedScene
	var load_screen := load_packed.instantiate()
	root.add_child(load_screen)
	await process_frame

	load_screen._open_compat_modal({"datapack_id": "x", "datapack_name": "X"}, "missing_can_force")
	var ids_force: Array[String] = []
	for r in load_screen._compat_modal._rows:
		ids_force.append(str(r.id))
	_check(ids_force == ["load_anyway", "cancel"], "CareerLoad missing_can_force shows LOAD ANYWAY + BACK")
	load_screen._compat_modal.close()

	load_screen._open_compat_modal({"datapack_id": "x", "datapack_name": "X"}, "missing_blocked")
	var ids_block: Array[String] = []
	for r in load_screen._compat_modal._rows:
		ids_block.append(str(r.id))
	_check(ids_block == ["cancel"], "CareerLoad missing_blocked disables LOAD ANYWAY (only BACK)")
	load_screen._compat_modal.close()

	load_screen._open_compat_modal({"datapack_id": "builtin:clean", "datapack_name": "Built-in Clean Base"}, "hash_warn")
	var ids_hw: Array[String] = []
	for r in load_screen._compat_modal._rows:
		ids_hw.append(str(r.id))
	_check(ids_hw == ["load_anyway", "cancel"], "CareerLoad hash_warn shows LOAD + CANCEL")
	load_screen._compat_modal.close()

	load_screen._open_compat_modal({"datapack_id": "builtin:clean", "datapack_name": "Built-in Clean Base"}, "hash_blocked")
	var ids_hb: Array[String] = []
	for r in load_screen._compat_modal._rows:
		ids_hb.append(str(r.id))
	_check(ids_hb == ["cancel"], "CareerLoad hash_blocked blocks load (only BACK)")
	load_screen._compat_modal.close()

	load_screen.queue_free()
	await process_frame

	# Cleanup
	CareerSaveStore.root_override = ""
	PatchRegistry.set_root_override("")
	PatchRegistry.apply_and_reload({}, true)
	PatchStore._remove_dir_recursive(tmp_patches)
	PatchStore._remove_dir_recursive(tmp_saves)

	print("=== Ticket 07 career compat: %d failure(s) ===" % _failures)
	quit(0 if _failures == 0 else 1)
