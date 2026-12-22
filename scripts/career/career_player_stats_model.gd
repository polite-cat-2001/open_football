class_name CareerPlayerStatsModel
extends RefCounted
# Pure read-only player leaderboard model for PLAYER STATS, OTHER LEAGUES
# TOP SCORERS, and the CENTRE SCORERS tile section. Never mutates career.data.

const POSITION_GROUPS := {
	"GK": ["GK"],
	"DEF": ["CB", "LB", "RB"],
	"MID": ["DM", "CM", "AM", "LM", "RM"],
	"FWD": ["CF"],
}


static func position_group_of(role: String) -> String:
	var r := role.to_upper()
	for grp in POSITION_GROUPS:
		if (POSITION_GROUPS[grp] as Array).has(r):
			return str(grp)
	return "MID"


static func build(career: Career, catalog: TeamCatalog, scope: Dictionary) -> Dictionary:
	if catalog == null:
		return {"rows": [], "clubs": [], "category": str(scope.get("category", "goals"))}
	var mode := str(scope.get("mode", "my_competitions"))
	var category := str(scope.get("category", "goals"))
	var filter_club_id := str(scope.get("club_id", ""))
	var filter_pos := str(scope.get("position_group", "ALL")).to_upper()
	var sort_key := str(scope.get("sort_key", ""))
	var sort_desc := bool(scope.get("sort_desc", true))
	var limit := int(scope.get("limit", 100))

	if mode == "archive":
		return _build_from_archive(catalog, scope, category, filter_club_id,
			filter_pos, sort_key, sort_desc, limit)

	var merged := {} # pid -> {club_id, fallback_club_id, apps, starts, minutes, goals, assists, yellow, red, clean_sheets, goals_conceded}
	var own_club_id := "" if (career == null or CareerJobs.is_unemployed(career)) else career.club_id

	if mode == "other_league":
		var wl_state: Dictionary = scope.get("world_league_state", {}) \
			if scope.get("world_league_state") is Dictionary else {}
		var ps = wl_state.get("player_stats", {})
		if ps is Dictionary:
			for pid in ps:
				var rec = ps[pid]
				if not (rec is Dictionary):
					continue
				if int((rec as Dictionary).get("apps", 0)) <= 0:
					continue
				var copy := _empty_row(str(pid), str((rec as Dictionary).get("club_id", "")))
				_add_stats(copy, rec)
				merged[str(pid)] = copy
	elif career != null:
		var comp_id := str(scope.get("competition_id", career.league_id))
		var comp_ids := _resolve_competitions(career, comp_id)
		var pstates = career.data.get("player_state", {})
		if pstates is Dictionary:
			for pid in pstates:
				var st = pstates[pid]
				if not (st is Dictionary):
					continue
				var by_comp = (st as Dictionary).get("stats_by_competition", {})
				if not (by_comp is Dictionary):
					continue
				for cid in comp_ids:
					var blk = (by_comp as Dictionary).get(cid)
					if not (blk is Dictionary):
						continue
					if int((blk as Dictionary).get("apps", 0)) <= 0:
						continue
					var key := str(pid)
					if not merged.has(key):
						merged[key] = _empty_row(key, own_club_id)
					_add_stats(merged[key], blk)

		var cps = career.data.get("competition_player_stats", {})
		if cps is Dictionary:
			for cid in comp_ids:
				var cmap = (cps as Dictionary).get(cid)
				if not (cmap is Dictionary):
					continue
				for pid in cmap:
					var rec = cmap[pid]
					if not (rec is Dictionary):
						continue
					if int((rec as Dictionary).get("apps", 0)) <= 0:
						continue
					var key := str(pid)
					var fb := str((rec as Dictionary).get("club_id", ""))
					if not merged.has(key):
						merged[key] = _empty_row(key, fb)
					elif str(merged[key]["fallback_club_id"]).is_empty():
						merged[key]["fallback_club_id"] = fb
					_add_stats(merged[key], rec)

	var gen_players: Dictionary = career.data.get("generated_players", {}) \
		if (career != null and career.data.get("generated_players") is Dictionary) else {}
	var db_ids: Array = []
	for pid in merged:
		if not gen_players.has(pid) and str(pid).is_valid_int():
			db_ids.append(pid)
	var briefs := catalog.career_player_briefs(db_ids)

	var club_cache := {}
	var clubs_in_scope := {}
	var rows: Array = []

	for pid in merged:
		var entry: Dictionary = merged[pid]
		var fallback_cid := str(entry.get("fallback_club_id", ""))
		var display_cid := CareerWorldMarket.current_club_id(career, pid, fallback_cid) \
			if career != null else fallback_cid
		if display_cid.is_empty():
			display_cid = fallback_cid
		if mode == "my_club":
			var is_ours := (not own_club_id.is_empty() and display_cid == own_club_id) \
				or (career != null and career.player_ids.has(pid))
			if not is_ours:
				continue

		var pinfo: Dictionary = {}
		if gen_players.has(pid) and gen_players[pid] is Dictionary:
			pinfo = gen_players[pid]
		elif briefs.has(pid):
			pinfo = briefs[pid]
		var role := str(pinfo.get("role", "CM")).to_upper()
		var pos_group := position_group_of(role)
		var cinfo := _club_meta(catalog, display_cid, club_cache)
		clubs_in_scope[display_cid] = cinfo["name"]

		if category == "clean_sheets" and role != "GK":
			continue
		if not filter_club_id.is_empty() and display_cid != filter_club_id:
			continue
		if filter_pos != "ALL" and not filter_pos.is_empty() and pos_group != filter_pos:
			continue

		var mins := int(entry["minutes"])
		var goals := int(entry["goals"])
		var assists := int(entry["assists"])
		var ga := int(entry["goals_conceded"])
		var g90 = (float(goals) * 90.0 / float(mins)) if mins > 0 else null
		var ga90 = (float(ga) * 90.0 / float(mins)) if mins > 0 else null

		rows.append({
			"rank": 0,
			"player_id": pid,
			"name": str(pinfo.get("name", pid)),
			"role": role,
			"position_group": pos_group,
			"club_id": display_cid,
			"club_name": cinfo["name"],
			"club_logo": cinfo["logo"],
			"own": (not own_club_id.is_empty() and display_cid == own_club_id),
			"apps": int(entry["apps"]),
			"starts": int(entry["starts"]),
			"minutes": mins,
			"goals": goals,
			"assists": assists,
			"goal_contributions": goals + assists,
			"yellow": int(entry["yellow"]),
			"red": int(entry["red"]),
			"clean_sheets": int(entry["clean_sheets"]),
			"goals_conceded": ga,
			"goals_per_90": g90,
			"goals_per_90_text": "—" if g90 == null else "%.2f" % float(g90),
			"ga_per_90": ga90,
			"ga_per_90_text": "—" if ga90 == null else "%.2f" % float(ga90),
		})

	_sort_player_rows(rows, category, sort_key, sort_desc)
	if limit > 0 and rows.size() > limit:
		rows = rows.slice(0, limit)
	for i in range(rows.size()):
		rows[i]["rank"] = i + 1

	var club_list: Array = []
	for cid in clubs_in_scope:
		if not str(cid).is_empty():
			club_list.append({"club_id": str(cid), "club_name": str(clubs_in_scope[cid])})
	club_list.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		return str(a["club_name"]) < str(b["club_name"]))

	return {
		"category": category,
		"rows": rows,
		"clubs": club_list,
	}


static func top_scorers(career: Career, catalog: TeamCatalog, league_id: String,
		limit := 6) -> Array:
	if career == null or catalog == null or league_id.is_empty():
		return []
	var built := build(career, catalog, {
		"mode": "my_competitions",
		"competition_id": league_id,
		"category": "goals",
		"limit": limit,
	})
	var out: Array = []
	for row in built.get("rows", []):
		if int(row.get("goals", 0)) <= 0:
			continue
		out.append({
			"rank": int(row.get("rank", out.size() + 1)),
			"player_id": str(row.get("player_id", "")),
			"name": str(row.get("name", "")),
			"club_id": str(row.get("club_id", "")),
			"club_name": str(row.get("club_name", "")),
			"club_logo": str(row.get("club_logo", "")),
			"apps": int(row.get("apps", 0)),
			"goals": int(row.get("goals", 0)),
			"own": bool(row.get("own", false)),
		})
	return out


static func _build_from_archive(catalog: TeamCatalog, scope: Dictionary,
		category: String, filter_club_id: String, filter_pos: String,
		sort_key: String, sort_desc: bool, limit: int) -> Dictionary:
	var archive_entry: Dictionary = scope.get("archive_entry", {}) \
		if scope.get("archive_entry") is Dictionary else {}
	var leaders: Dictionary = archive_entry.get("leaders", {}) \
		if archive_entry.get("leaders") is Dictionary else {}
	var source_key := category
	if category == "discipline":
		source_key = "yellow"
	elif category == "appearances":
		source_key = "goals"
	var raw_list: Array = leaders.get(source_key, []) \
		if leaders.get(source_key) is Array else []
	var archive_pids: Array = []
	for item in raw_list:
		if item is Dictionary:
			var pid := str((item as Dictionary).get("player_id", ""))
			if pid.is_valid_int():
				archive_pids.append(pid)
	var briefs := catalog.career_player_briefs(archive_pids)

	var club_cache := {}
	var clubs_in_scope := {}
	var rows: Array = []
	for item in raw_list:
		if not (item is Dictionary):
			continue
		var pid := str(item.get("player_id", ""))
		var cid := str(item.get("club_id", ""))
		var cinfo := _club_meta(catalog, cid, club_cache)
		clubs_in_scope[cid] = cinfo["name"]
		var pinfo: Dictionary = briefs.get(pid, {})
		var role := str(pinfo.get("role", "GK" if category == "clean_sheets" else "CM")).to_upper()
		var pos_group := position_group_of(role)
		if not filter_club_id.is_empty() and cid != filter_club_id:
			continue
		if filter_pos != "ALL" and not filter_pos.is_empty() and pos_group != filter_pos:
			continue
		var mins := int(item.get("minutes", 0))
		var apps := int(item.get("apps", 0))
		var val := int(item.get("value", 0))
		var goals := val if source_key == "goals" else 0
		var assists := val if source_key == "assists" else 0
		var cs := val if source_key == "clean_sheets" else 0
		var yc := val if source_key == "yellow" else 0
		var rc := val if source_key == "red" else 0
		var ga := int(item.get("ga", 0))
		var g90 = (float(goals) * 90.0 / float(mins)) if mins > 0 else null
		var ga90 = (float(ga) * 90.0 / float(mins)) if mins > 0 else null
		rows.append({
			"rank": 0,
			"player_id": pid,
			"name": str(item.get("name", pinfo.get("name", pid))),
			"role": role,
			"position_group": pos_group,
			"club_id": cid,
			"club_name": cinfo["name"],
			"club_logo": cinfo["logo"],
			"own": false,
			"apps": apps,
			"starts": apps,
			"minutes": mins,
			"goals": goals,
			"assists": assists,
			"goal_contributions": goals + assists,
			"yellow": yc,
			"red": rc,
			"clean_sheets": cs,
			"goals_conceded": ga,
			"goals_per_90": g90,
			"goals_per_90_text": "—" if g90 == null else "%.2f" % float(g90),
			"ga_per_90": ga90,
			"ga_per_90_text": "—" if ga90 == null else "%.2f" % float(ga90),
		})
	_sort_player_rows(rows, category, sort_key, sort_desc)
	if limit > 0 and rows.size() > limit:
		rows = rows.slice(0, limit)
	for i in range(rows.size()):
		rows[i]["rank"] = i + 1
	var club_list: Array = []
	for cid in clubs_in_scope:
		if not str(cid).is_empty():
			club_list.append({"club_id": str(cid), "club_name": str(clubs_in_scope[cid])})
	club_list.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		return str(a["club_name"]) < str(b["club_name"]))
	return {"category": category, "rows": rows, "clubs": club_list}


static func _resolve_competitions(career: Career, comp_id: String) -> Array:
	if comp_id != "all" and not comp_id.is_empty():
		return [comp_id]
	var seen := {}
	if not career.league_id.is_empty():
		seen[career.league_id] = true
	var cps = career.data.get("competition_player_stats", {})
	if cps is Dictionary:
		for k in cps:
			seen[str(k)] = true
	var pstates = career.data.get("player_state", {})
	if pstates is Dictionary:
		for pid in pstates:
			var st = pstates[pid]
			if st is Dictionary and (st as Dictionary).get("stats_by_competition") is Dictionary:
				for k in (st as Dictionary)["stats_by_competition"]:
					seen[str(k)] = true
	var out := seen.keys()
	out.sort()
	return out


static func _empty_row(pid: String, fallback_club_id: String) -> Dictionary:
	var row := CareerCondition.empty_stats()
	row["player_id"] = pid
	row["fallback_club_id"] = fallback_club_id
	return row


static func _add_stats(dst: Dictionary, src: Dictionary) -> void:
	for sk in CareerCondition.STAT_KEYS:
		dst[sk] = int(dst.get(sk, 0)) + int(src.get(sk, 0))


static func _club_meta(catalog: TeamCatalog, club_id: String, cache: Dictionary) -> Dictionary:
	if cache.has(club_id):
		return cache[club_id]
	var club := catalog.career_club(int(club_id)) if club_id.is_valid_int() else {}
	var logo := str(club.get("career_logo", ""))
	if logo.is_empty():
		logo = str(club.get("logo", ""))
	var info := {"name": str(club.get("name", club_id)), "logo": logo}
	cache[club_id] = info
	return info


static func _sort_player_rows(rows: Array, category: String,
		sort_key: String, sort_desc: bool) -> void:
	if not sort_key.is_empty():
		rows.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
			var va = a.get(sort_key)
			var vb = b.get(sort_key)
			if va == null and vb == null:
				return _default_less(a, b, category)
			if va == null:
				return false
			if vb == null:
				return true
			if va is String or vb is String:
				var sa := str(va)
				var sb := str(vb)
				if sa != sb:
					return (sa > sb) if sort_desc else (sa < sb)
				return _default_less(a, b, category)
			var fa := float(va)
			var fb := float(vb)
			if not is_equal_approx(fa, fb):
				return (fa > fb) if sort_desc else (fa < fb)
			return _default_less(a, b, category))
		return
	rows.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		return _default_less(a, b, category))


static func _default_less(a: Dictionary, b: Dictionary, category: String) -> bool:
	match category:
		"goals":
			if int(a["goals"]) != int(b["goals"]):
				return int(a["goals"]) > int(b["goals"])
			if int(a["assists"]) != int(b["assists"]):
				return int(a["assists"]) > int(b["assists"])
			if int(a["minutes"]) != int(b["minutes"]):
				return int(a["minutes"]) < int(b["minutes"])
		"assists":
			if int(a["assists"]) != int(b["assists"]):
				return int(a["assists"]) > int(b["assists"])
			if int(a["goals"]) != int(b["goals"]):
				return int(a["goals"]) > int(b["goals"])
			if int(a["minutes"]) != int(b["minutes"]):
				return int(a["minutes"]) < int(b["minutes"])
		"clean_sheets":
			if int(a["clean_sheets"]) != int(b["clean_sheets"]):
				return int(a["clean_sheets"]) > int(b["clean_sheets"])
			if int(a["goals_conceded"]) != int(b["goals_conceded"]):
				return int(a["goals_conceded"]) < int(b["goals_conceded"])
			if int(a["minutes"]) != int(b["minutes"]):
				return int(a["minutes"]) > int(b["minutes"])
		"discipline":
			if int(a["red"]) != int(b["red"]):
				return int(a["red"]) > int(b["red"])
			if int(a["yellow"]) != int(b["yellow"]):
				return int(a["yellow"]) > int(b["yellow"])
			if int(a["minutes"]) != int(b["minutes"]):
				return int(a["minutes"]) > int(b["minutes"])
		"appearances":
			if int(a["apps"]) != int(b["apps"]):
				return int(a["apps"]) > int(b["apps"])
			if int(a["minutes"]) != int(b["minutes"]):
				return int(a["minutes"]) > int(b["minutes"])
			if int(a["starts"]) != int(b["starts"]):
				return int(a["starts"]) > int(b["starts"])
	return str(a.get("name", "")) < str(b.get("name", ""))
