extends SceneTree
# Headless verification for CareerBoard: club_prestige, TRUST & AUTH independence,
# 5 objective categories (continental only when participating), live progress,
# idempotent warnings (<50/<40, stops_sim), mid-season & end-of-season sacking
# thresholds, AUTH dynamics, and CareerSaveStore round-trip.
#
# Run: godot --headless --path . -s res://tests/check_career_board.gd

var failures: Array[String] = []
var _directory := ""


func _init() -> void:
	call_deferred("_run")


func _check(condition: bool, message: String) -> void:
	if condition:
		print("  ok: ", message)
	else:
		failures.append(message)
		print("  FAIL: ", message)


func _finish() -> void:
	if not _directory.is_empty():
		var abs_dir := ProjectSettings.globalize_path(_directory)
		if DirAccess.dir_exists_absolute(abs_dir):
			var dir := DirAccess.open(_directory)
			if dir != null:
				dir.list_dir_begin()
				var name := dir.get_next()
				while not name.is_empty():
					if not dir.current_is_dir():
						dir.remove(name)
					name = dir.get_next()
				dir.list_dir_end()
			DirAccess.remove_absolute(abs_dir)
	print("== check_career_board: ", "PASS" if failures.is_empty() else "FAIL",
		" (", failures.size(), " failures) ==")
	quit(0 if failures.is_empty() else 1)


func _has_cat(snap: Dictionary, cat_id: String) -> bool:
	for cat in snap.get("categories", []):
		if str((cat as Dictionary).get("id", "")) == cat_id:
			return true
	return false


func _find_obj(career: Career, kind: String) -> Dictionary:
	for obj in career.data.get("board", {}).get("objectives", []):
		if obj is Dictionary and str(obj.get("kind", "")) == kind:
			return obj
	return {}


func _run() -> void:
	var catalog := TeamCatalog.new()
	_check(catalog.load_data_root(), "catalog loads: " + catalog.error)
	if not catalog.is_loaded():
		_finish()
		return

	# 1. Club prestige ordering & independent TRUST / AUTH
	var barca := CareerFactory.create(catalog, 131, "Board Boss", 189, 11, "none")
	_check(barca != null, "non-continental career created")
	if barca == null:
		_finish()
		return
	var p_barca := CareerBoard.club_prestige(catalog, barca, "131")
	_check(p_barca >= 75 and p_barca <= 98, "top club prestige in [75, 98] (%d)" % p_barca)
	_check(CareerBoard.trust(barca, catalog) == 75, "starting TRUST is 75")
	_check(CareerBoard.authority(barca, catalog) == clampi(p_barca - 10, 25, 65),
		"starting AUTH is clamp(prestige - 10, 25, 65)")

	var snap_no_euro := CareerBoard.snapshot(barca, catalog)
	_check(not _has_cat(snap_no_euro, "continental"),
		"continental category is absent when club is not in continental competition")
	_check(_has_cat(snap_no_euro, "domestic") and _has_cat(snap_no_euro, "youth")
		and _has_cat(snap_no_euro, "finances") and _has_cat(snap_no_euro, "brand"),
		"all 4 core categories present without continental")
	_check((snap_no_euro.get("featured_objectives", []) as Array).size() == 3,
		"featured_objectives exposes top 3 objectives for OFFICE tile")

	# Continental career includes continental category
	var barca_cl := CareerFactory.create(catalog, 131, "Euro Boss", 189, 11, "real")
	_check(barca_cl != null, "continental career created")
	if barca_cl != null:
		var snap_cl := CareerBoard.snapshot(barca_cl, catalog)
		_check(_has_cat(snap_cl, "continental"),
			"continental category is present when club plays in UCL")

	# 2. Live progress on match, transfer and youth events
	var first_home: Dictionary = {}
	for f in barca.schedule:
		if str(f.get("competition", barca.league_id)) == barca.league_id \
				and str(f.get("home", "")) == barca.club_id:
			first_home = f
			break
	var trust0 := CareerBoard.trust(barca, catalog)
	if not (barca.data.get("results") is Dictionary):
		barca.data["results"] = {}
	barca.data["results"][str(first_home["id"])] = {"home": 3, "away": 0}
	CareerBoard.on_match_played(barca, catalog, first_home, {"home": 3, "away": 0})
	_check(CareerBoard.trust(barca, catalog) > trust0, "winning raises TRUST")
	_check(int(_find_obj(barca, "home_wins").get("progress", 0)) == 1,
		"home win immediately updates home_wins progress")
	_check(int(_find_obj(barca, "unbeaten_streak").get("progress", 0)) == 1,
		"unbeaten match immediately updates unbeaten_streak progress")

	CareerBoard.on_transfer_signed(barca, catalog, 90.0)
	var star_obj := _find_obj(barca, "sign_star")
	_check(not star_obj.is_empty() and str(star_obj.get("status", "")) == "completed",
		"marquee transfer completes sign_star objective immediately")

	CareerBoard.on_youth_event(barca, catalog, "signed")
	CareerBoard.on_youth_event(barca, catalog, "promoted")
	_check(int(_find_obj(barca, "youth_sign").get("progress", 0)) == 1,
		"youth sign event updates youth_sign progress")

	# 3. Warnings (<50 and <40) sent once per season with stops_sim = true
	barca.data["board"]["trust"] = 48
	CareerBoard._check_warnings(barca, barca.data["board"])
	CareerBoard._check_warnings(barca, barca.data["board"])
	var msgs_warn := CareerInbox.list_messages(barca, CareerInbox.TAB_EMAIL)
	var warn_count := 0
	var warn_stops := false
	for m in msgs_warn:
		if str((m as Dictionary).get("category", "")) == "board.warning":
			warn_count += 1
			warn_stops = bool((m as Dictionary).get("stops_sim", false))
	_check(warn_count == 1 and warn_stops,
		"TRUST < 50 posts exactly one board.warning email with stops_sim = true")

	barca.data["board"]["trust"] = 38
	CareerBoard._check_warnings(barca, barca.data["board"])
	CareerBoard._check_warnings(barca, barca.data["board"])
	var final_warn_count := 0
	for m in CareerInbox.list_messages(barca, CareerInbox.TAB_EMAIL):
		if str((m as Dictionary).get("category", "")) == "board.final_warning":
			final_warn_count += 1
	_check(final_warn_count == 1,
		"TRUST < 40 posts exactly one board.final_warning email")

	# 4. Mid-season sacking protection before 30% of league vs sacking after threshold
	barca.data["board"]["trust"] = 20
	var early_res := CareerBoard.on_match_played(barca, catalog, first_home, {"home": 0, "away": 3})
	_check(not bool(early_res.get("sacked", true)),
		"cannot be sacked before 30% of league matches are played even with TRUST < 30")

	var played := 0
	var last_league_fix: Dictionary = {}
	for f in barca.schedule:
		if str(f.get("competition", barca.league_id)) != barca.league_id:
			continue
		if str(f.get("home", "")) != barca.club_id and str(f.get("away", "")) != barca.club_id:
			continue
		barca.data["results"][str(f["id"])] = {"home": 0, "away": 2}
		last_league_fix = f
		played += 1
		if played >= 14:
			break
	barca.data["board"]["trust"] = 25
	var late_res := CareerBoard.on_match_played(barca, catalog, last_league_fix, {"home": 0, "away": 2})
	_check(bool(late_res.get("sacked", false)),
		"sacked mid-season when >= 30% league played and TRUST < 30")

	# 5. End-of-season evaluate_season: AUTH up on title, sacked on TRUST < 45
	var auth_before := CareerBoard.authority(barca, catalog)
	barca.data["board"]["trust"] = 80
	var good_review := {
		"league": {"id": barca.league_id},
		"movement": null,
		"standings": [
			{"club_id": barca.club_id, "position": 1},
			{"club_id": "418", "position": 2},
		],
	}
	var eval_good := CareerBoard.evaluate_season(barca, catalog, good_review)
	_check(int(eval_good["authority"]) > auth_before and not bool(eval_good["sacked"]),
		"winning league increases AUTH and avoids sacking")

	barca.data["board"]["trust"] = 35
	var bad_review := {
		"league": {"id": barca.league_id},
		"movement": "down",
		"standings": [
			{"club_id": "418", "position": 1},
			{"club_id": barca.club_id, "position": 20},
		],
	}
	var auth_before_rel := CareerBoard.authority(barca, catalog)
	var eval_bad := CareerBoard.evaluate_season(barca, catalog, bad_review)
	_check(bool(eval_bad["sacked"]) and int(eval_bad["authority"]) < auth_before_rel,
		"relegation & TRUST < 45 lowers AUTH and triggers end-of-season sacking")

	# 6. Round-trip CareerSaveStore
	_directory = "user://career_board_test_%d" % Time.get_ticks_usec()
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(_directory))
	var store := CareerSaveStore.new(_directory)
	_check(store.save(barca), "career with board saves")
	var reloaded := store.load_career(barca.id)
	_check(reloaded != null and reloaded.to_save() == barca.to_save(),
		"board and manager_authority pass exact CareerSaveStore round-trip")

	_finish()
