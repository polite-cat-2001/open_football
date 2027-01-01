extends SceneTree
# Headless verification for CareerSummary: matches (W/D/L, biggest win/defeat),
# transfer records, season rollover archival after results clear, OVERALL vs
# BY SEASON views, club switch stints, lazy init on legacy v2 saves and round-trip.
#
# Run: godot --headless --path . -s res://tests/check_career_summary.gd

const PROTOTYPE_SAVE := "res://tests/fixtures/career_save_prototype.json"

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
	print("== check_career_summary: ", "PASS" if failures.is_empty() else "FAIL",
		" (", failures.size(), " failures) ==")
	quit(0 if failures.is_empty() else 1)


func _run() -> void:
	var catalog := TeamCatalog.new()
	_check(catalog.load_data_root(), "catalog loads: " + catalog.error)
	if not catalog.is_loaded():
		_finish()
		return

	var career := CareerFactory.create(catalog, 131, "Summary Coach", 189, 19)
	_check(career != null, "career created")
	if career == null:
		_finish()
		return

	_check(int(career.data.get("manager_salary", 0)) >= CareerSummary.MIN_SALARY,
		"manager_salary initialized (%d)" % int(career.data.get("manager_salary", 0)))
	var init_overall := CareerSummary.overall_view(career, catalog)
	_check(int(init_overall["clubs_count"]) == 1 and int(init_overall["played"]) == 0,
		"initial summary has 1 club stint and 0 matches")

	# Record matches: 4-0 home win, 1-1 draw, 0-3 away defeat, 5-1 home win (same diff=4, higher gf=5)
	CareerSummary.on_match_played(career, catalog,
		{"date": "2026-08-18", "home": career.club_id, "away": "418"}, {"home": 4, "away": 0})
	CareerSummary.on_match_played(career, catalog,
		{"date": "2026-08-25", "home": "418", "away": career.club_id}, {"home": 1, "away": 1})
	CareerSummary.on_match_played(career, catalog,
		{"date": "2026-09-01", "home": "418", "away": career.club_id}, {"home": 3, "away": 0})
	CareerSummary.on_match_played(career, catalog,
		{"date": "2026-09-08", "home": career.club_id, "away": "418"}, {"home": 5, "away": 1})

	CareerSummary.on_transfer(career, "in", 12_000_000, "Midfielder A", "2026-07-15")
	CareerSummary.on_transfer(career, "in", 25_000_000, "Striker B", "2026-08-02")
	CareerSummary.on_transfer(career, "out", 18_000_000, "Winger C", "2026-08-10")

	var ov1 := CareerSummary.overall_view(career, catalog)
	_check(int(ov1["played"]) == 4 and int(ov1["won"]) == 2 and int(ov1["drawn"]) == 1 and int(ov1["lost"]) == 1,
		"match record P=4 W=2 D=1 L=1")
	_check(int(ov1["gf"]) == 10 and int(ov1["ga"]) == 5 and int(ov1["gd"]) == 5,
		"goals GF=10 GA=5 GD=+5")
	_check(is_equal_approx(float(ov1["win_rate"]), 50.0), "win_rate is 50.0%")
	_check(str(ov1["biggest_win"]["score"]) == "5-1" and int(ov1["biggest_win"]["diff"]) == 4,
		"biggest_win tracks highest diff + goals scored (5-1)")
	_check(str(ov1["biggest_defeat"]["score"]) == "0-3" and int(ov1["biggest_defeat"]["diff"]) == 3,
		"biggest_defeat tracks worst loss (0-3)")
	_check(int(ov1["total_spent"]) == 37_000_000 and int(ov1["total_earned"]) == 18_000_000,
		"total_spent and total_earned accumulate accurately")
	_check(int(ov1["record_fee_paid"]["amount"]) == 25_000_000
		and str(ov1["record_fee_paid"]["player_name"]) == "Striker B",
		"record_fee_paid picks largest incoming fee")
	_check(int(ov1["record_fee_received"]["amount"]) == 18_000_000,
		"record_fee_received picks largest outgoing fee")

	# Season complete + rollover simulation (results cleared!)
	var review := {
		"league": {"id": career.league_id},
		"standings": [
			{"club_id": career.club_id, "position": 1},
			{"club_id": "418", "position": 2},
		],
	}
	CareerSummary.on_season_complete(career, catalog, review, 1, 0)
	career.data["results"] = {}
	career.data["season_start"] = "2027-07-07"
	career.data["date"] = "2027-07-07"
	CareerSummary.open_season(career, catalog)
	CareerSummary.on_match_played(career, catalog,
		{"date": "2027-08-20", "home": career.club_id, "away": "418"}, {"home": 2, "away": 0})

	var sv := CareerSummary.season_views(career, catalog)
	_check(sv.size() == 2, "season_views lists both seasons after rollover")
	_check(str(sv[0]["season_label"]) == "2027/28" and int(sv[0]["played"]) == 1,
		"newest season is first in season_views (2027/28)")
	_check(str(sv[1]["season_label"]) == "2026/27" and int(sv[1]["played"]) == 4
		and int(sv[1]["final_position"]) == 1 and int(sv[1]["league_titles"]) == 1
		and int(sv[1]["domestic_cups"]) == 1,
		"archived 2026/27 season preserves stats & trophies after career.results clear")

	var ov2 := CareerSummary.overall_view(career, catalog)
	_check(int(ov2["played"]) == 5 and int(ov2["won"]) == 3
		and int(ov2["league_titles"]) == 1 and int(ov2["domestic_cups"]) == 1
		and int(ov2["total_trophies"]) == 2,
		"overall_view aggregates across both seasons")

	# Club exit + join new club
	career.data["date"] = "2027-10-01"
	CareerSummary.on_club_exit(career, "switched")
	career.data["club_id"] = "418"
	CareerSummary.on_club_join(career, catalog, "418", 95_000)
	var ov3 := CareerSummary.overall_view(career, catalog)
	_check(int(ov3["clubs_count"]) == 2 and int(ov3["manager_salary"]) == 95_000,
		"club switch records 2nd club stint and updates manager_salary")
	var clubs: Array = ov3["clubs"]
	_check(str(clubs[0]["to_date"]) == "2027-10-01" and str(clubs[0]["exit_reason"]) == "switched"
		and str(clubs[1]["club_id"]) == "418" and str(clubs[1]["to_date"]) == "",
		"stint timeline closes previous club and opens new club")

	# Lazy migration on legacy v2 save + CareerSaveStore round-trip
	_directory = "user://career_summary_test_%d" % Time.get_ticks_usec()
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(_directory))
	var store := CareerSaveStore.new(_directory)
	var proto_raw = JSON.parse_string(FileAccess.get_file_as_string(PROTOTYPE_SAVE))
	if proto_raw is Dictionary:
		var legacy := Career.from_save(proto_raw)
		_check(legacy != null and not legacy.data.has("career_summary"),
			"legacy v2 save loads without mutating career_summary")
		var leg_ov := CareerSummary.overall_view(legacy, catalog)
		_check(int(leg_ov["clubs_count"]) == 1 and int(legacy.data.get("manager_salary", 0)) > 0,
			"lazy initialization populates clubs and manager_salary on legacy v2 save")
		_check(store.save(legacy), "legacy save with career_summary saves")
		var reloaded := store.load_career(legacy.id)
		_check(reloaded != null and reloaded.to_save() == legacy.to_save(),
			"career_summary passes exact CareerSaveStore round-trip")

	_check(store.save(career), "multi-season career saves")
	var reloaded_multi := store.load_career(career.id)
	_check(reloaded_multi != null and reloaded_multi.to_save() == career.to_save(),
		"multi-season career_summary passes exact round-trip")

	_finish()
