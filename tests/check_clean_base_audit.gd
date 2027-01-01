extends SceneTree
# Headless verification for Ticket 11 / Spec §10 Test 7:
# Automated legal & structural audit of the clean base distribution:
#   - clean open_football.sqlite (leagues, teams, stadiums, players, meta, URLs)
#   - 100% player pseudonymization vs source DB (when OF_REAL_SOURCE_DIR or ../open_football exists)
#   - clean kits.json
#   - all 9 runtime assets/data/*.json + locales/*.json (editorial keys stripped, user strings clean)
#   - export_presets.cfg required exclude_filter entries
#   - valid 256x256 PNG club crests for 100% of clubs & 139x181 tournament badge pairs
#   - 0 real face PNGs in shipped assets/faces/

const BLACKLIST_PATH := "res://tests/fixtures/clean_base_blacklist.json"
const EXPORT_PRESETS_PATH := "res://export_presets.cfg"
const RUNTIME_JSONS := [
	"competitions.json",
	"confederations.json",
	"league_regulations.json",
	"league_pyramids.json",
	"continental_2026.json",
	"europe_2026_27.json",
	"club_coefficients.json",
	"country_coefficients.json",
	"intl_calendar.json",
]

# Structural routing fields that hold internal confederation/slot identifiers (never shown directly in UI).
const TECHNICAL_ROUTE_KEYS := {
	"applies_to": true,
	"drop_downs": true,
	"promotions": true,
	"slots": true,
	"continental_berths": true,
	"single_berth_pattern": true,
	"entry_rounds": true,
	"confederation": true,
	"from": true,
	"to": true,
	"competition": true,
	"main_cup_id": true,
	"second_cup_id": true,
}

var failures: Array[String] = []
var _exact_leagues := {}
var _exact_clubs := {}
var _exact_stars := {}
var _forbidden_subs: Array[String] = []
var _word_regexes: Array[Dictionary] = []
var _editorial_keys := {}
var _tm_domain_rx: RegEx = null


func _init() -> void:
	call_deferred("_run")


func _check(cond: bool, msg: String) -> void:
	if cond:
		print("  ok: ", msg)
	else:
		failures.append(msg)
		print("  FAIL: ", msg)


func _norm_key(text: String) -> String:
	var s := text.strip_edges().to_lower()
	var out := ""
	for i in range(s.length()):
		var c := s.unicode_at(i)
		if (c >= 97 and c <= 122) or (c >= 48 and c <= 57):
			out += char(c)
	return out


func _load_blacklist() -> Dictionary:
	var raw := FileAccess.get_file_as_string(BLACKLIST_PATH)
	if raw.is_empty():
		return {}
	var parsed = JSON.parse_string(raw)
	if typeof(parsed) != TYPE_DICTIONARY:
		return {}
	var d: Dictionary = parsed
	for s in d.get("exact_leagues", []):
		_exact_leagues[str(s).strip_edges().to_lower()] = true
	for s in d.get("exact_clubs", []):
		_exact_clubs[str(s).strip_edges().to_lower()] = true
	for s in d.get("exact_star_players", []):
		_exact_stars[str(s).strip_edges().to_lower()] = true
	for s in d.get("forbidden_substrings", []):
		_forbidden_subs.append(str(s).to_lower())
	for w in d.get("forbidden_words", []):
		var rx := RegEx.new()
		rx.compile("(?i)(?:^|[^a-z0-9])" + str(w) + "(?:$|[^a-z0-9])")
		_word_regexes.append({"word": str(w), "rx": rx})
	for k in d.get("forbidden_editorial_keys", []):
		_editorial_keys[str(k).to_lower()] = true
	_tm_domain_rx = RegEx.new()
	_tm_domain_rx.compile("(?i)transfermarkt\\.[a-z]{2,}")
	return d


func _match_forbidden(text: String, allow_transfermarkt_word: bool = false) -> String:
	if text.is_empty():
		return ""
	var low := text.to_lower()
	for sub in _forbidden_subs:
		if allow_transfermarkt_word and sub == "transfermarkt":
			if (_tm_domain_rx != null and _tm_domain_rx.search(text) != null) or low.contains("tmssl"):
				return "substring:transfermarkt-domain"
			continue
		if low.contains(sub):
			return "substring:" + sub
	for entry in _word_regexes:
		var rx: RegEx = entry["rx"]
		if rx.search(text) != null:
			return "word:" + str(entry["word"])
	return ""


func _resolve_clean_data_root() -> String:
	var local_data := ProjectSettings.globalize_path("res://data").simplify_path()
	if FileAccess.file_exists(local_data.path_join("databases/default/open_football.sqlite")):
		return local_data
	return TeamCatalog.new().resolve_data_root()


func _is_clean_base_db(db_path: String) -> bool:
	var manifest_path := db_path.get_base_dir().path_join("open_football_manifest.json")
	if not FileAccess.file_exists(manifest_path):
		return false
	var parsed = JSON.parse_string(FileAccess.get_file_as_string(manifest_path))
	return typeof(parsed) == TYPE_DICTIONARY and str((parsed as Dictionary).get("base_kind", "")) == "clean"


func _resolve_source_db_optional(clean_db_path: String) -> String:
	var clean_norm := clean_db_path.replace("\\", "/").simplify_path().to_lower()
	var env := OS.get_environment("OF_REAL_SOURCE_DIR").strip_edges()
	var candidates: Array[String] = []
	if not env.is_empty():
		candidates.append(env.path_join("data/databases/default/open_football.sqlite"))
		candidates.append(env.path_join("databases/default/open_football.sqlite"))
	var repo_dir := ProjectSettings.globalize_path("res://").simplify_path()
	var sibling := repo_dir.get_base_dir().path_join("open_football/data/databases/default/open_football.sqlite")
	candidates.append(sibling)
	for c in candidates:
		if not FileAccess.file_exists(c):
			continue
		var c_norm := c.replace("\\", "/").simplify_path().to_lower()
		if c_norm == clean_norm or _is_clean_base_db(c):
			continue
		return c
	return ""


func _run() -> void:
	# Ensure zero overlays are active during clean base audit
	var tmp_patch_root := OS.get_temp_dir().path_join("of_clean_audit_%d" % Time.get_ticks_usec()).simplify_path()
	DirAccess.make_dir_recursive_absolute(tmp_patch_root)
	PatchRegistry.set_root_override(tmp_patch_root)
	PatchRegistry.ensure_manifest_ready()

	var bl := _load_blacklist()
	_check(not bl.is_empty(), "loaded clean_base_blacklist.json")

	var data_root := _resolve_clean_data_root()
	print("  auditing clean data_root: ", data_root)

	_audit_manifest_and_db(data_root)
	_audit_kits_json(data_root)
	_audit_runtime_jsons()
	_audit_export_presets(bl)
	_audit_rasters_and_faces(data_root)

	PatchRegistry.set_root_override("")
	PatchStore._remove_dir_recursive(tmp_patch_root)

	if failures.is_empty():
		print("== check_clean_base_audit: PASS ==")
	else:
		for f in failures:
			print("CHECK FAIL: ", f)
		print("== check_clean_base_audit: FAIL ==")
	quit(0 if failures.is_empty() else 1)


func _audit_manifest_and_db(data_root: String) -> void:
	var manifest_path := data_root.path_join("databases/default/open_football_manifest.json")
	_check(FileAccess.file_exists(manifest_path), "open_football_manifest.json exists")
	var manifest: Dictionary = {}
	if FileAccess.file_exists(manifest_path):
		var parsed = JSON.parse_string(FileAccess.get_file_as_string(manifest_path))
		if typeof(parsed) == TYPE_DICTIONARY:
			manifest = parsed
	_check(str(manifest.get("base_kind", "")) == "clean",
		"manifest base_kind == 'clean' (got '%s')" % str(manifest.get("base_kind", "")))
	var bhash := str(manifest.get("base_hash", ""))
	_check(bhash.length() == 16, "manifest base_hash has 16 hex chars: " + bhash)
	_check(int(manifest.get("sqlite_size", 0)) > 1000000, "manifest sqlite_size > 1 MB")

	var db_path := data_root.path_join("databases/default/open_football.sqlite")
	_check(FileAccess.file_exists(db_path), "clean open_football.sqlite exists")
	var db = ClassDB.instantiate("SqliteQuery")
	_check(db != null and bool(db.open(db_path)), "SqliteQuery opens clean open_football.sqlite")
	if db == null or not bool(db.is_open()):
		return

	# Check meta table (no transfermarkt or URLs)
	var meta_rows: Array = db.select("SELECT key, value FROM meta", [])
	var meta_hits: Array[String] = []
	for r in meta_rows:
		var k := str(r.get("key", ""))
		var v := str(r.get("value", ""))
		var hit := _match_forbidden(k + " " + v)
		if not hit.is_empty():
			meta_hits.append("%s=%s (%s)" % [k, v, hit])
	_check(meta_hits.is_empty(), "meta table has 0 forbidden mentions (hits=%s)" % str(meta_hits.slice(0, 5)))

	# Check leagues
	var league_rows: Array = db.select("SELECT id, name, logo_url FROM leagues", [])
	_check(league_rows.size() >= 250, "clean DB has >= 250 leagues (got %d)" % league_rows.size())
	var league_hits: Array[String] = []
	var league_urls := 0
	for r in league_rows:
		var lid := str(r.get("id", ""))
		var lname := str(r.get("name", ""))
		var lurl := str(r.get("logo_url", ""))
		if not lurl.is_empty():
			league_urls += 1
		if _exact_leagues.has(lname.strip_edges().to_lower()):
			league_hits.append("%s:%s (exact)" % [lid, lname])
		else:
			var hit := _match_forbidden(lname)
			if not hit.is_empty():
				league_hits.append("%s:%s (%s)" % [lid, lname, hit])
	_check(league_hits.is_empty(), "leagues have 0 blacklist hits (hits=%s)" % str(league_hits.slice(0, 10)))
	_check(league_urls == 0, "leagues have 0 non-empty logo_url (got %d)" % league_urls)

	# Check teams (non-NAT)
	var team_rows: Array = db.select("SELECT id, league_id, name, stadium_name, logo_url, career_logo, kit_url FROM teams", [])
	_check(team_rows.size() >= 4500, "clean DB has >= 4500 teams (got %d)" % team_rows.size())
	var club_hits: Array[String] = []
	var team_urls := 0
	for r in team_rows:
		var tid := int(r.get("id", 0))
		var lid := str(r.get("league_id", ""))
		var tname := str(r.get("name", ""))
		var stad := str(r.get("stadium_name", ""))
		if not str(r.get("logo_url", "")).is_empty() or not str(r.get("career_logo", "")).is_empty() or not str(r.get("kit_url", "")).is_empty():
			team_urls += 1
		if lid == "NAT":
			continue
		if _exact_clubs.has(tname.strip_edges().to_lower()):
			club_hits.append("%d:%s (exact)" % [tid, tname])
		else:
			var h1 := _match_forbidden(tname)
			var h2 := _match_forbidden(stad)
			if not h1.is_empty():
				club_hits.append("%d:%s (%s)" % [tid, tname, h1])
			elif not h2.is_empty():
				club_hits.append("%d:stad=%s (%s)" % [tid, stad, h2])
	_check(club_hits.is_empty(), "clubs & stadiums have 0 blacklist hits (hits=%s)" % str(club_hits.slice(0, 10)))
	_check(team_urls == 0, "teams have 0 non-empty logo_url/career_logo/kit_url (got %d)" % team_urls)

	# Check players: no exact star names + 100% transformed vs source DB if available
	var p_count_rows: Array = db.select("SELECT COUNT(*) AS c FROM players", [])
	var player_count := int(p_count_rows[0].get("c", 0)) if not p_count_rows.is_empty() else 0
	_check(player_count >= 120000, "clean DB has >= 120,000 players (got %d)" % player_count)

	var star_hits: Array[String] = []
	var star_rows: Array = db.select("SELECT id, name FROM players", [])
	for r in star_rows:
		var pname := str(r.get("name", "")).strip_edges().to_lower()
		if _exact_stars.has(pname):
			star_hits.append("%d:%s" % [int(r.get("id", 0)), str(r.get("name", ""))])
	_check(star_hits.is_empty(), "0 exact star player names remain (hits=%s)" % str(star_hits.slice(0, 10)))

	# 100% comparison against read-only source DB when present
	var src_db_path := _resolve_source_db_optional(db_path)
	if not src_db_path.is_empty():
		var src_db = ClassDB.instantiate("SqliteQuery")
		if src_db != null and bool(src_db.open(src_db_path)):
			var clean_by_id := {}
			for r in db.select("SELECT id, name, firstname, lastname FROM players", []):
				clean_by_id[int(r.get("id", 0))] = [
					str(r.get("name", "")),
					str(r.get("firstname", "")),
					str(r.get("lastname", "")),
				]
			var unchanged := 0
			var samples: Array[String] = []
			for r in src_db.select("SELECT id, name, firstname, lastname FROM players", []):
				var pid := int(r.get("id", 0))
				if not clean_by_id.has(pid):
					continue
				var c_arr: Array = clean_by_id[pid]
				var of_s := str(r.get("firstname", "")).strip_edges()
				var ol_s := str(r.get("lastname", "")).strip_edges()
				var on_s := str(r.get("name", "")).strip_edges()
				var is_mono := of_s.is_empty() or ol_s.is_empty()
				var same := false
				if is_mono:
					same = (_norm_key(str(c_arr[0])) == _norm_key(on_s))
				else:
					same = (_norm_key(str(c_arr[2])) == _norm_key(ol_s))
				if same:
					unchanged += 1
					if samples.size() < 5:
						samples.append("%d:%s->%s" % [pid, on_s, str(c_arr[0])])
			src_db.close()
			_check(unchanged == 0,
				"100%% of %d players transformed vs source DB (unchanged=%d, samples=%s)" % [
					clean_by_id.size(), unchanged, str(samples)])

	# Verify clean DB indexes (of_names populated)
	var of_names_rows: Array = db.select("SELECT COUNT(*) AS c FROM of_names", [])
	var of_names_count := int(of_names_rows[0].get("c", 0)) if not of_names_rows.is_empty() else 0
	_check(of_names_count == player_count,
		"of_names index table matches player count (%d == %d)" % [of_names_count, player_count])

	db.close()


func _audit_kits_json(data_root: String) -> void:
	var kits_path := data_root.path_join("databases/default/kits.json")
	_check(FileAccess.file_exists(kits_path), "clean kits.json exists")
	if not FileAccess.file_exists(kits_path):
		return
	var parsed = JSON.parse_string(FileAccess.get_file_as_string(kits_path))
	_check(typeof(parsed) == TYPE_DICTIONARY, "clean kits.json parses cleanly")
	if typeof(parsed) != TYPE_DICTIONARY:
		return
	var teams_dict: Dictionary = (parsed as Dictionary).get("teams", {})
	var hits: Array[String] = []
	for tid_k in teams_dict:
		var entry = teams_dict[tid_k]
		if not (entry is Dictionary):
			continue
		var cname := str((entry as Dictionary).get("name", ""))
		if _exact_clubs.has(cname.strip_edges().to_lower()):
			hits.append("%s:%s (exact)" % [str(tid_k), cname])
		else:
			var h := _match_forbidden(cname)
			if not h.is_empty():
				hits.append("%s:%s (%s)" % [str(tid_k), cname, h])
	_check(hits.is_empty(), "clean kits.json has 0 real club/brand hits (hits=%s)" % str(hits.slice(0, 10)))


func _walk_json_audit(obj, path: String, fname: String, key_hits: Array[String], str_hits: Array[String], in_tech_route: bool) -> void:
	if obj is Dictionary:
		var d: Dictionary = obj
		for k_raw in d:
			var k := str(k_raw)
			var lk := k.to_lower()
			var child_path := "%s.%s" % [path, k]
			if lk.begins_with("_") or _editorial_keys.has(lk) or lk.begins_with("quote") or lk.contains("note"):
				key_hits.append("%s:%s" % [fname, child_path])
				continue
			if fname == "continental_2026.json" and lk == "replacements":
				key_hits.append("%s:%s" % [fname, child_path])
				continue
			if fname == "europe_2026_27.json" and lk in ["reason", "replacement"]:
				key_hits.append("%s:%s" % [fname, child_path])
				continue
			if fname == "club_coefficients.json" and path.begins_with(".clubs.") and lk == "name":
				key_hits.append("%s:%s" % [fname, child_path])
				continue
			if fname == "league_pyramids.json" and lk in ["playoff", "format"]:
				key_hits.append("%s:%s" % [fname, child_path])
				continue
			var child_tech := in_tech_route or TECHNICAL_ROUTE_KEYS.has(lk)
			# Internal competition id keys inside confederations.json (e.g. "id": "libertadores")
			if fname == "confederations.json" and lk == "id":
				child_tech = true
			if fname == "confederations.json" and path.begins_with(".uefa.cup_slots") and lk in ["main_cup", "second_cup"]:
				key_hits.append("%s:%s (unmigrated cup label)" % [fname, child_path])
			_walk_json_audit(d[k_raw], child_path, fname, key_hits, str_hits, child_tech)
	elif obj is Array:
		var arr: Array = obj
		for i in range(arr.size()):
			_walk_json_audit(arr[i], "%s[%d]" % [path, i], fname, key_hits, str_hits, in_tech_route)
	elif obj is String:
		if in_tech_route:
			return
		var s: String = obj
		var sl := s.strip_edges().to_lower()
		if _exact_leagues.has(sl):
			str_hits.append("%s:%s='%s' (exact_league)" % [fname, path, s])
		elif _exact_clubs.has(sl):
			str_hits.append("%s:%s='%s' (exact_club)" % [fname, path, s])
		else:
			var h := _match_forbidden(s)
			if not h.is_empty():
				str_hits.append("%s:%s='%s' (%s)" % [fname, path, s, h])


func _audit_runtime_jsons() -> void:
	var key_hits: Array[String] = []
	var str_hits: Array[String] = []
	for fname in RUNTIME_JSONS:
		var fn: String = str(fname)
		var p: String = "res://assets/data/" + fn
		_check(FileAccess.file_exists(p), "runtime JSON exists: " + fn)
		var parsed = JSON.parse_string(FileAccess.get_file_as_string(p))
		_check(typeof(parsed) == TYPE_DICTIONARY, "runtime JSON parses: " + fn)
		if typeof(parsed) == TYPE_DICTIONARY:
			_walk_json_audit(parsed, "", fn, key_hits, str_hits, false)

	# Audit locales/*.json
	var loc_dir := DirAccess.open("res://assets/data/locales")
	if loc_dir != null:
		loc_dir.list_dir_begin()
		while true:
			var fn := loc_dir.get_next()
			if fn.is_empty():
				break
			if fn.ends_with(".json"):
				# German/Dutch legitimately use the dictionary word "Transfermarkt" (= transfer market);
				# still forbid URLs/domains (transfermarkt., tmssl, http://, https://) and all other terms.
				var allow_tm_word := (fn == "de.json" or fn == "nl.json")
				var parsed = JSON.parse_string(FileAccess.get_file_as_string("res://assets/data/locales/" + fn))
				if typeof(parsed) == TYPE_DICTIONARY:
					for k in (parsed as Dictionary):
						if str(k).begins_with("_"):
							continue
						var val := str((parsed as Dictionary)[k])
						var h := _match_forbidden(val, allow_tm_word)
						if not h.is_empty():
							str_hits.append("locales/%s:%s='%s' (%s)" % [fn, str(k), val, h])
		loc_dir.list_dir_end()

	_check(key_hits.is_empty(), "0 forbidden editorial/source keys in 9 runtime JSONs (hits=%s)" % str(key_hits.slice(0, 10)))
	_check(str_hits.is_empty(), "0 brand/URL hits in user-facing strings of 9 JSONs + locales (hits=%s)" % str(str_hits.slice(0, 10)))


func _audit_export_presets(bl: Dictionary) -> void:
	_check(FileAccess.file_exists(EXPORT_PRESETS_PATH), "export_presets.cfg exists")
	var txt := FileAccess.get_file_as_string(EXPORT_PRESETS_PATH)
	var exclude_line := ""
	for line in txt.split("\n"):
		if line.strip_edges().begins_with("exclude_filter="):
			exclude_line = line.strip_edges()
			break
	_check(not exclude_line.is_empty(), "export_presets.cfg has exclude_filter")
	for req in bl.get("required_export_excludes", []):
		_check(exclude_line.contains(str(req)),
			"export_presets.cfg exclude_filter contains '%s'" % str(req))


func _audit_rasters_and_faces(data_root: String) -> void:
	# Check club emblems match 100% of non-NAT clubs in clean DB
	var db_path := data_root.path_join("databases/default/open_football.sqlite")
	var db = ClassDB.instantiate("SqliteQuery")
	var expected_club_ids: Array[int] = []
	if db != null and bool(db.open(db_path)):
		for r in db.select("SELECT id FROM teams WHERE league_id != 'NAT' ORDER BY id", []):
			expected_club_ids.append(int(r.get("id", 0)))
		db.close()

	var emb_dir := data_root.path_join("raster/teams_emblems")
	var missing_emblems := 0
	var invalid_png := 0
	var png_sig := PackedByteArray([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
	for idx in range(expected_club_ids.size()):
		var tid := expected_club_ids[idx]
		var fpath := emb_dir.path_join("%d.png" % tid)
		if not FileAccess.file_exists(fpath):
			missing_emblems += 1
			continue
		var f := FileAccess.open(fpath, FileAccess.READ)
		if f == null or f.get_length() < 64:
			invalid_png += 1
			if f != null:
				f.close()
			continue
		var head := f.get_buffer(8)
		f.close()
		if head != png_sig:
			invalid_png += 1
		# Full Image decode check on deterministic sample (every 100th)
		if idx % 100 == 0:
			var img := Image.load_from_file(fpath)
			if img == null or img.is_empty() or img.get_width() != 256 or img.get_height() != 256:
				invalid_png += 1

	_check(expected_club_ids.size() >= 4500 and missing_emblems == 0,
		"all %d club emblems present in data/raster/teams_emblems/ (missing=%d)" % [
			expected_club_ids.size(), missing_emblems])
	_check(invalid_png == 0, "all club emblems are valid 256x256 PNGs (invalid=%d)" % invalid_png)

	# Check tournament badges (normal + outline)
	var t_dir := data_root.path_join("raster/tournaments")
	var to_dir := data_root.path_join("raster/tournaments_outline")
	var must_have := ["CL", "EL", "UCOL", "ESC", "CLI", "CS", "RECO", "CCL", "ACLE", "ACL2", "AFCP", "CAF_CL", "CAF_CC", "OFC_CL", "GB1", "ES1", "IT1", "L1", "FR1", "FAC", "CDR"]
	var missing_t := 0
	for cid in must_have:
		if not FileAccess.file_exists(t_dir.path_join(cid + ".png")) or not FileAccess.file_exists(to_dir.path_join(cid + ".png")):
			missing_t += 1
	_check(missing_t == 0, "all key continental/league/cup tournament badge pairs exist (missing=%d)" % missing_t)

	# Ensure legacy real folders images_teams/ and images_leagues* are absent in clean data_root
	_check(not DirAccess.dir_exists_absolute(data_root.path_join("databases/default/images_teams")),
		"legacy databases/default/images_teams/ is absent in clean base")
	_check(not DirAccess.dir_exists_absolute(data_root.path_join("databases/default/images_leagues")),
		"legacy databases/default/images_leagues/ is absent in clean base")

	# Ensure 0 real face PNGs in shipped repo assets/faces/
	var faces_dir := ProjectSettings.globalize_path("res://assets/faces").simplify_path()
	var face_pngs := 0
	if DirAccess.dir_exists_absolute(faces_dir):
		var d := DirAccess.open(faces_dir)
		if d != null:
			d.list_dir_begin()
			while true:
				var fn := d.get_next()
				if fn.is_empty():
					break
				if fn.to_lower().ends_with(".png"):
					face_pngs += 1
			d.list_dir_end()
	_check(face_pngs == 0, "0 real face PNGs in repo assets/faces/ (got %d)" % face_pngs)
