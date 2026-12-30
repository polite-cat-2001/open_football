extends SceneTree

# Ticket 05 integration test (Spec §10 Test 3):
# - TeamCatalog overlays (tournaments, clubs, colors sync, load_squad, players) in both
#   SqliteReader and SqliteQuery paths + NAT rename safety + post-overlay sorting.
# - CareerSearch search/filter/sort via temp.of_names & temp.of_birth_dates.
# - career_player_facts() BEFORE first CareerSearch.search().
# - MatchPackage._color() hex + floats & _asset_url() empty/prefixed.
# - All 9 runtime assets/data/*.json modules via PatchRegistry.resolve_data_json() + reload().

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
	assert(f != null, "Failed to open for write: " + path)
	f.store_string(JSON.stringify(data, "\t"))
	f.close()


func _write_text(path: String, text: String) -> void:
	DirAccess.make_dir_recursive_absolute(path.get_base_dir())
	var f := FileAccess.open(path, FileAccess.WRITE)
	assert(f != null, "Failed to open for write: " + path)
	f.store_string(text)
	f.close()


func _rm_tree(path: String) -> void:
	if not DirAccess.dir_exists_absolute(path):
		return
	var dir := DirAccess.open(path)
	if dir == null:
		return
	dir.list_dir_begin()
	while true:
		var name := dir.get_next()
		if name.is_empty():
			break
		if name == "." or name == "..":
			continue
		var full := path.path_join(name)
		if dir.current_is_dir():
			_rm_tree(full)
		else:
			DirAccess.remove_absolute(full)
	dir.list_dir_end()
	DirAccess.remove_absolute(path)


func _init() -> void:
	call_deferred("_run")


func _run() -> void:
	var data_root := OS.get_environment("GPF_DATA_ROOT")
	if data_root.is_empty():
		data_root = ProjectSettings.globalize_path("res://data")
	var base_db := data_root.path_join(TeamCatalog.DATABASE_RELATIVE_PATH)
	if not FileAccess.file_exists(base_db):
		printerr("SKIP/FAIL: base database not found at " + base_db)
		quit(1)
		return

	var tmp_root := OS.get_user_data_dir().path_join("test_patch_t05_%d" % Time.get_ticks_msec())
	_rm_tree(tmp_root)
	DirAccess.make_dir_recursive_absolute(tmp_root)

	# First inspect clean IDs from base DB without overlays.
	PatchRegistry.set_root_override(tmp_root)
	PatchRegistry.ensure_ready()

	var probe := TeamCatalog.new()
	_check(probe.load_data_root(data_root), "base catalog loads cleanly")
	var es1_teams := probe.teams_for_league("ES1")
	_check(es1_teams.size() >= 2, "ES1 has >= 2 teams")
	var sample_team: Dictionary = es1_teams[0]
	var sample_tid := int(sample_team["id"])
	var sample_has_sort_order := int(sample_team.get("sort_order", 0)) > 0
	var sample_squad := probe.career_squad(sample_tid, false)
	_check(sample_squad.size() >= 2, "sample team %d has >= 2 career players" % sample_tid)
	var p1_id := int(str(sample_squad[0]["id"]))
	var p1_old_name := str(sample_squad[0]["name"])
	var p2_id := int(str(sample_squad[1]["id"]))
	probe.close()

	# Build test overlay patch
	var ov_dir := tmp_root.path_join("ov_test")
	_write_json(ov_dir.path_join("patch.json"), {
		"id": "ov_test",
		"name": "Test Overlay 05",
		"version": "1.0.0",
		"type": "overlay",
		"format_version": 1,
		"description": "Ticket 05 integration test overlay",
	})
	_write_json(ov_dir.path_join("tournaments.json"), {
		"tournaments": {
			"NAT": {"name": "World XI", "short_name": "WXI"},
			"ES1": {"name": "Liga Estrella", "short_name": "LES"},
		}
	})
	_write_json(ov_dir.path_join("teams.json"), {
		"teams": {
			str(sample_tid): {
				"name": "ZZZ Blaugrana",
				"shortname": "ZBG",
				"stadium_name": "Estadio Prueba",
				"color1": "#A50044",
				"color2": "#004D98",
			}
		}
	})
	var tsv := "id\tname\tfirstname\tlastname\tbirth_date\n"
	tsv += "%d\tZaphod Beeblebrox\tZaphod\tBeeblebrox\t2005-01-01\n" % p1_id
	tsv += "%d\t!Aaaardvark Alpha\t!Aaaardvark\tAlpha\t1980-01-01\n" % p2_id
	_write_text(ov_dir.path_join("players.tsv"), tsv)

	_write_json(tmp_root.path_join("load_order.json"), {
		"version": 1,
		"active_database": "builtin:clean",
		"enabled_overlays": ["ov_test"],
		"conflict_resolutions": {"category_order": {}, "items": {}},
	})

	PatchRegistry.set_root_override(tmp_root)
	PatchRegistry.ensure_ready()

	# 1. TeamCatalog overlays + NAT rename + sorting
	var cat := TeamCatalog.new()
	_check(cat.load_data_root(data_root), "catalog loads with active overlay")
	_check(cat.national_league_id() == TeamCatalog.NATIONAL_LEAGUE_ID,
		"national_league_id stays NAT when NAT is renamed in tournaments.json")
	var nat_league := cat.league_by_id("NAT")
	_check(str(nat_league.get("name", "")) == "World XI",
		"league_by_id('NAT') applies tournament overlay ('World XI')")
	var es1_league := cat.league_by_id("ES1")
	_check(str(es1_league.get("name", "")) == "Liga Estrella",
		"league_by_id('ES1') applies tournament overlay ('Liga Estrella')")

	var career_lgs := cat.career_leagues()
	var found_nat := false
	var found_es1_name := ""
	for lg in career_lgs:
		var lid := str((lg as Dictionary).get("id", ""))
		if lid == "NAT":
			found_nat = true
		if lid == "ES1":
			found_es1_name = str((lg as Dictionary).get("name", ""))
	_check(not found_nat, "career_leagues excludes NAT even when renamed")
	_check(found_es1_name == "Liga Estrella", "career_leagues shows overlaid ES1 name")

	var ov_teams := cat.teams_for_league("ES1")
	_check(ov_teams.size() >= 2, "teams_for_league('ES1') returns >= 2 teams")
	var ov_sample_team: Dictionary = {}
	var other_team: Dictionary = {}
	var ov_sample_idx := -1
	for i in range(ov_teams.size()):
		var t: Dictionary = ov_teams[i]
		if int(t.get("id", 0)) == sample_tid:
			ov_sample_team = t
			ov_sample_idx = i
		elif other_team.is_empty():
			other_team = t
	_check(not ov_sample_team.is_empty() and str(ov_sample_team.get("name", "")) == "ZZZ Blaugrana",
		"teams_for_league applies overlaid team name 'ZZZ Blaugrana'")
	if sample_has_sort_order:
		_check(ov_sample_idx == 0,
			"teams_for_league preserves numeric sort_order for overlaid team 'ZZZ Blaugrana' (idx=%d)" % ov_sample_idx)
	else:
		_check(ov_sample_idx == ov_teams.size() - 1,
			"teams_for_league sorts overlaid team 'ZZZ Blaugrana' to end when sort_order is absent (idx=%d)" % ov_sample_idx)
	var sample_colors: Array = ov_sample_team.get("colors", [])
	_check(str(ov_sample_team.get("color1", "")) == "#A50044" and str(ov_sample_team.get("color2", "")) == "#004D98",
		"team overlay sets color1/color2")
	_check(sample_colors.size() >= 2 and str(sample_colors[0]) == "#A50044" and str(sample_colors[1]) == "#004D98",
		"team overlay syncs color1/color2 into colors array")

	var all_es1 := cat.all_teams_for_league("ES1")
	var all_sample_idx := -1
	var all_sample_name := ""
	for i in range(all_es1.size()):
		var t: Dictionary = all_es1[i]
		if int(t.get("id", 0)) == sample_tid:
			all_sample_idx = i
			all_sample_name = str(t.get("name", ""))
			break
	_check(all_sample_idx >= 0 and all_sample_name == "ZZZ Blaugrana",
		"all_teams_for_league (SQL path) applies overlay 'ZZZ Blaugrana'")
	if sample_has_sort_order:
		_check(all_sample_idx == 0,
			"all_teams_for_league preserves numeric sort_order (idx=%d)" % all_sample_idx)
	else:
		_check(all_sample_idx == all_es1.size() - 1,
			"all_teams_for_league sorts 'ZZZ Blaugrana' last when sort_order is absent (idx=%d)" % all_sample_idx)

	var squad := cat.load_squad(sample_tid)
	var sq_team: Dictionary = squad.get("team", {})
	_check(str(sq_team.get("name", "")) == "ZZZ Blaugrana", "load_squad applies team overlay to team_row")
	_check(str(sq_team.get("color1", "")) == "#A50044", "load_squad applies color1 overlay to team_row")
	var sq_colors: Array = sq_team.get("colors", [])
	_check(sq_colors.size() >= 2 and str(sq_colors[0]) == "#A50044", "load_squad syncs colors on team_row")

	var found_p1_in_sq := false
	for sp in squad.get("players", []):
		if int((sp as Dictionary).get("id", 0)) == p1_id:
			found_p1_in_sq = str((sp as Dictionary).get("name", "")) == "Zaphod Beeblebrox" \
				and str((sp as Dictionary).get("lastname", "")) == "Beeblebrox"
			break
	_check(found_p1_in_sq, "load_squad applies player overlay to squad players")

	var briefs := cat.career_player_briefs([p1_id])
	_check(str((briefs.get(str(p1_id), {}) as Dictionary).get("name", "")) == "Zaphod Beeblebrox",
		"career_player_briefs applies player overlay")

	# 2. career_player_facts BEFORE first CareerSearch.search()
	var facts := cat.career_player_facts([p1_id, p2_id], "2026-07-01")
	_check(int((facts.get(p1_id, {}) as Dictionary).get("age", 0)) == 21,
		"career_player_facts before CareerSearch returns overlaid age 21 for p1 (no missing temp.of_birth_dates)")
	_check(int((facts.get(p2_id, {}) as Dictionary).get("age", 0)) == 46,
		"career_player_facts before CareerSearch returns overlaid age 46 for p2")

	# 3. CareerSearch via temp.of_names & temp.of_birth_dates
	var career := Career.new()
	career.date = "2026-07-01"
	career.created_at = "2026-07-01"
	career.seed = 42

	var f_new := CareerSearch.filters_default()
	f_new["name"] = "zaphod"
	var res_new := CareerSearch.search(cat, career, f_new, 20, 0)
	_check(CareerSearch.last_error.is_empty(), "CareerSearch(zaphod) has no SQL error: " + CareerSearch.last_error)
	var hit_p1 := false
	for item in res_new.get("items", []):
		var it: Dictionary = item
		if str(it.get("player_id", "")) == str(p1_id):
			hit_p1 = str(it.get("name", "")) == "Zaphod Beeblebrox" and int(it.get("age", 0)) == 21
	_check(hit_p1, "CareerSearch finds p1 by overlaid name 'zaphod' with age 21")

	if not p1_old_name.is_empty() and p1_old_name.to_lower() != "zaphod beeblebrox":
		var f_old := CareerSearch.filters_default()
		f_old["name"] = p1_old_name
		var res_old := CareerSearch.search(cat, career, f_old, 50, 0)
		var old_hit_p1 := false
		for item in res_old.get("items", []):
			if str((item as Dictionary).get("player_id", "")) == str(p1_id):
				old_hit_p1 = true
		_check(not old_hit_p1, "CareerSearch does NOT match p1 by overwritten old name '%s'" % p1_old_name)

	var f_short := CareerSearch.filters_default()
	f_short["name"] = "a"
	f_short["sort"] = "name"
	f_short["direction"] = "asc"
	var res_short := CareerSearch.search(cat, career, f_short, 40, 0)
	_check(CareerSearch.last_error.is_empty(), "CareerSearch(name='a') has no SQL error")
	var first_item: Dictionary = res_short["items"][0] if not (res_short.get("items", []) as Array).is_empty() else {}
	_check(str(first_item.get("player_id", "")) == str(p2_id) and str(first_item.get("name", "")) == "!Aaaardvark Alpha",
		"CareerSearch short query 'a' sorts overlaid '!Aaaardvark Alpha' first (got: %s)" % str(first_item.get("name", "")))

	var f_age := CareerSearch.filters_default()
	f_age["name"] = "aaaardvark"
	f_age["age_min"] = 45
	f_age["age_max"] = 47
	f_age["sort"] = "age"
	f_age["direction"] = "desc"
	var res_age := CareerSearch.search(cat, career, f_age, 20, 0)
	_check(CareerSearch.last_error.is_empty(), "CareerSearch age filter+sort has no SQL error")
	_check(int(res_age.get("total", 0)) == 1 and str((res_age["items"][0] as Dictionary).get("player_id", "")) == str(p2_id),
		"CareerSearch filters and sorts by overlaid birth_date (age 46)")

	var f_wage := CareerSearch.filters_default()
	f_wage["club"] = sample_tid
	f_wage["sort"] = "wage"
	f_wage["direction"] = "desc"
	var res_wage := CareerSearch.search(cat, career, f_wage, 40, 0)
	_check(CareerSearch.last_error.is_empty() and int(res_wage.get("total", 0)) >= 2,
		"CareerSearch sort='wage' with overlaid birth_dates succeeds without SQL error")

	# 4. MatchPackage._color() & _asset_url()
	var mp := MatchPackage.new()
	var c_hex := mp._color("#A50044")
	var expected_c := Color.html("#A50044")
	_check(c_hex.is_equal_approx(Vector3(expected_c.r, expected_c.g, expected_c.b)),
		"MatchPackage._color('#A50044') converts hex to Vector3")
	var c_hex_bare := mp._color("A50044")
	_check(c_hex_bare.is_equal_approx(Vector3(expected_c.r, expected_c.g, expected_c.b)),
		"MatchPackage._color('A50044') converts bare hex to Vector3")
	var c_legacy := mp._color("0.5, 0.25, 0.75")
	_check(c_legacy.is_equal_approx(Vector3(0.5, 0.25, 0.75)),
		"MatchPackage._color preserves comma-separated float parsing")
	_check(mp._asset_url("") == "", "MatchPackage._asset_url('') returns empty string")
	_check(mp._asset_url("databases/default/foo.png") == "databases/default/foo.png",
		"MatchPackage._asset_url does not double-prefix databases/default/")
	_check(mp._asset_url("foo.png") == "databases/default/foo.png",
		"MatchPackage._asset_url prefixes bare asset path")

	var pkg := mp.build(cat, ov_sample_team, other_team)
	var home_pkg: Dictionary = pkg.get("home", {})
	_check(str(home_pkg.get("name", "")) == "ZZZ Blaugrana", "MatchPackage carries overlaid team name")
	_check((home_pkg.get("color1", Vector3.ZERO) as Vector3).is_equal_approx(
		Vector3(expected_c.r, expected_c.g, expected_c.b)),
		"MatchPackage converts overlaid hex color1 into Vector3")

	cat.close()

	# 5. All 9 runtime JSON modules override + reload()
	var db_dir := tmp_root.path_join("db_json_test")
	DirAccess.make_dir_recursive_absolute(db_dir.path_join("database/data"))
	_write_json(db_dir.path_join("patch.json"), {
		"id": "db_json_test",
		"name": "DB JSON Override Test",
		"version": "1.0.0",
		"type": "database",
		"format_version": 1,
	})
	var tiny_db := db_dir.path_join("database/open_football.sqlite")
	var z := Marshalls.base64_to_raw(MINIMAL_SQLITE_ZLIB_B64)
	var db_bytes := z.decompress(24576, FileAccess.COMPRESSION_DEFLATE)
	var f_db := FileAccess.open(tiny_db, FileAccess.WRITE)
	_check(f_db != null and not db_bytes.is_empty(), "create tiny valid sqlite for DB pack test")
	if f_db != null:
		f_db.store_buffer(db_bytes)
		f_db.close()

	var data_dir := db_dir.path_join("database/data")
	_write_json(data_dir.path_join("league_regulations.json"), {"leagues": {"TEST_REG": {"start_md": "08-01", "end_md": "05-01"}}})
	_write_json(data_dir.path_join("competitions.json"), {"competitions": {"TEST_CUP": {"label": "Test Cup"}}})
	_write_json(data_dir.path_join("confederations.json"), {"test_marker": true})
	_write_json(data_dir.path_join("league_pyramids.json"), {"leagues": {"TEST_PYR": {"level": 1}}})
	_write_json(data_dir.path_join("europe_2026_27.json"), {"season": "2099-00", "competitions": {}})
	_write_json(data_dir.path_join("continental_2026.json"), {"AFC": {"competitions": {"ACLE": {"entries": {"test": [1]}}}}})
	_write_json(data_dir.path_join("club_coefficients.json"), {"season": "2099-00", "clubs": {}})
	_write_json(data_dir.path_join("country_coefficients.json"), {"seasons": ["2099-00"], "associations": {}})
	_write_json(data_dir.path_join("intl_calendar.json"), {"rules": [{"label": "TEST_WINDOW", "start": "2099-01-01", "end": "2099-01-02"}]})

	_write_json(tmp_root.path_join("load_order.json"), {
		"version": 1,
		"active_database": "db_json_test",
		"enabled_overlays": [],
		"conflict_resolutions": {"category_order": {}, "items": {}},
	})
	PatchRegistry.set_root_override(tmp_root)
	PatchRegistry.ensure_ready()

	LeagueRegulations.reload()
	CareerCompetitions.reload()
	CareerBerths.reload()
	CareerPyramids.reload()
	CareerEurope.reload()
	CareerConfederation.reload()
	CareerCoefficients.reload()
	CareerCountryCoefficients.reload()
	IntlCalendar.reload()

	_check(not LeagueRegulations.record("TEST_REG").is_empty(), "LeagueRegulations reads DB pack override + reload()")
	_check(CareerCompetitions.records().has("TEST_CUP"), "CareerCompetitions reads DB pack override + reload()")
	_check(bool(CareerBerths.access().get("test_marker", false)), "CareerBerths reads DB pack override + reload()")
	_check(CareerPyramids.has_record("TEST_PYR"), "CareerPyramids reads DB pack override + reload()")
	_check(CareerEurope.season() == "2099-00", "CareerEurope reads DB pack override + reload()")
	_check(not CareerConfederation.first_season("AFC", "2026-07-01").is_empty(), "CareerConfederation reads DB pack override + reload()")
	_check(CareerCoefficients.season() == "2099-00", "CareerCoefficients reads DB pack override + reload()")
	_check(CareerCountryCoefficients.seasons() == ["2099-00"], "CareerCountryCoefficients reads DB pack override + reload()")
	_check(IntlCalendar.rules().size() == 1 and str((IntlCalendar.rules()[0] as Dictionary).get("label", "")) == "TEST_WINDOW",
		"IntlCalendar reads DB pack override + reload()")

	# Cleanup and restore
	PatchRegistry.set_root_override("")
	LeagueRegulations.reload()
	CareerCompetitions.reload()
	CareerBerths.reload()
	CareerPyramids.reload()
	CareerEurope.reload()
	CareerConfederation.reload()
	CareerCoefficients.reload()
	CareerCountryCoefficients.reload()
	IntlCalendar.reload()
	_rm_tree(tmp_root)

	print("=== Ticket 05 integration: %d failure(s) ===" % _failures)
	quit(0 if _failures == 0 else 1)
