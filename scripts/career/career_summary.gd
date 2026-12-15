class_name CareerSummary
extends RefCounted
# Incremental career statistics (OVERALL & BY SEASON), match & transfer records,
# trophies, club timeline, and cosmetic manager weekly salary.

const MIN_SALARY := 5_000
const MAX_SALARY := 120_000


static func ensure_initialized(career: Career, catalog: TeamCatalog = null) -> Dictionary:
	if career == null:
		return {}
	var summary = career.data.get("career_summary")
	if not (summary is Dictionary):
		summary = {"clubs": [], "seasons": []}
		career.data["career_summary"] = summary
	if not (summary.get("clubs") is Array):
		summary["clubs"] = []
	if not (summary.get("seasons") is Array):
		summary["seasons"] = []

	var unemployed := bool(career.data.get("unemployed", false)) or career.club_id.is_empty()
	if not unemployed:
		var clubs: Array = summary["clubs"]
		var has_open_stint := false
		for stint in clubs:
			if stint is Dictionary and str(stint.get("club_id", "")) == career.club_id \
					and str(stint.get("to_date", "")).is_empty():
				has_open_stint = true
				break
		if not has_open_stint:
			clubs.append(_new_stint(career, catalog, career.club_id, career.league_id))
		_ensure_open_season(career, catalog, summary)
		if not career.data.has("manager_salary") or int(career.data.get("manager_salary", 0)) <= 0:
			var prestige := CareerFinances._club_prestige_estimate(career, catalog)
			var auth := int(career.data.get("manager_authority", clampi(prestige - 10, 25, 65)))
			career.data["manager_salary"] = recommended_salary(prestige, auth)
	else:
		if not career.data.has("manager_salary"):
			career.data["manager_salary"] = 0
	return summary


static func recommended_salary(prestige: int, authority: int) -> int:
	var p := clampf((float(prestige) - 15.0) / 83.0, 0.0, 1.0)
	var a := clampf((float(authority) - 20.0) / 80.0, 0.0, 1.0)
	var blend := p * 0.72 + a * 0.28
	var raw := float(MIN_SALARY) + pow(blend, 1.65) * float(MAX_SALARY - MIN_SALARY)
	return clampi(int(round(raw / 500.0)) * 500, MIN_SALARY, MAX_SALARY)


static func season_label(season_start: String) -> String:
	if season_start.length() < 7:
		return season_start
	var year := int(season_start.substr(0, 4))
	var month := int(season_start.substr(5, 2))
	if month >= 6:
		return "%d/%02d" % [year, (year + 1) % 100]
	return "%d" % year


static func on_match_played(career: Career, catalog: TeamCatalog,
		fixture: Dictionary, score: Dictionary) -> void:
	if career == null or bool(career.data.get("unemployed", false)) or career.club_id.is_empty():
		return
	var summary := ensure_initialized(career, catalog)
	var rec := _ensure_open_season(career, catalog, summary)
	var home_id := str(fixture.get("home", ""))
	var away_id := str(fixture.get("away", ""))
	if career.club_id != home_id and career.club_id != away_id:
		return
	var is_home := career.club_id == home_id
	var hg := int(score.get("home", 0))
	var ag := int(score.get("away", 0))
	var gf := hg if is_home else ag
	var ga := ag if is_home else hg
	var opp_id := away_id if is_home else home_id
	var opp_name := _club_name(catalog, opp_id)
	var match_date := str(fixture.get("date", career.date)).substr(0, 10)

	rec["played"] = int(rec.get("played", 0)) + 1
	rec["gf"] = int(rec.get("gf", 0)) + gf
	rec["ga"] = int(rec.get("ga", 0)) + ga
	if gf > ga:
		rec["won"] = int(rec.get("won", 0)) + 1
		var diff := gf - ga
		var cur_win = rec.get("biggest_win")
		if not (cur_win is Dictionary) or diff > int((cur_win as Dictionary).get("diff", -1)) \
				or (diff == int((cur_win as Dictionary).get("diff", -1))
					and gf > int((cur_win as Dictionary).get("gf", -1))):
			rec["biggest_win"] = {
				"score": "%d-%d" % [gf, ga],
				"diff": diff,
				"gf": gf,
				"ga": ga,
				"opponent": opp_name,
				"date": match_date,
			}
	elif gf < ga:
		rec["lost"] = int(rec.get("lost", 0)) + 1
		var diff := ga - gf
		var cur_loss = rec.get("biggest_defeat")
		if not (cur_loss is Dictionary) or diff > int((cur_loss as Dictionary).get("diff", -1)) \
				or (diff == int((cur_loss as Dictionary).get("diff", -1))
					and ga > int((cur_loss as Dictionary).get("ga", -1))):
			rec["biggest_defeat"] = {
				"score": "%d-%d" % [gf, ga],
				"diff": diff,
				"gf": gf,
				"ga": ga,
				"opponent": opp_name,
				"date": match_date,
			}
	else:
		rec["drawn"] = int(rec.get("drawn", 0)) + 1


static func on_transfer(career: Career, direction: String, amount: int,
		player_name: String, date := "") -> void:
	if career == null or bool(career.data.get("unemployed", false)) or career.club_id.is_empty():
		return
	var summary := ensure_initialized(career)
	var rec := _ensure_open_season(career, null, summary)
	var amt := maxi(0, amount)
	var d := str(date).substr(0, 10) if not str(date).is_empty() else career.date
	var pname := player_name if not player_name.is_empty() else "Player"
	if direction == "in":
		rec["total_spent"] = int(rec.get("total_spent", 0)) + amt
		if amt > 0:
			var cur = rec.get("record_fee_paid")
			if not (cur is Dictionary) or amt > int((cur as Dictionary).get("amount", 0)):
				rec["record_fee_paid"] = {
					"amount": amt,
					"player_name": pname,
					"date": d,
				}
	elif direction == "out":
		rec["total_earned"] = int(rec.get("total_earned", 0)) + amt
		if amt > 0:
			var cur = rec.get("record_fee_received")
			if not (cur is Dictionary) or amt > int((cur as Dictionary).get("amount", 0)):
				rec["record_fee_received"] = {
					"amount": amt,
					"player_name": pname,
					"date": d,
				}


static func on_season_complete(career: Career, catalog: TeamCatalog,
		review: Dictionary, cups_won := -1, continental_won := -1) -> void:
	if career == null or bool(career.data.get("unemployed", false)) or career.club_id.is_empty():
		return
	var summary := ensure_initialized(career, catalog)
	var rec := _ensure_open_season(career, catalog, summary)
	var standings = review.get("standings", [])
	var pos := 0
	if standings is Array:
		for idx in range((standings as Array).size()):
			var row = standings[idx]
			if row is Dictionary and str(row.get("club_id", "")) == career.club_id:
				pos = int(row.get("position", idx + 1))
				break
	rec["final_position"] = pos
	if pos == 1:
		rec["league_titles"] = int(rec.get("league_titles", 0)) + 1
	var domestic_cups := cups_won if cups_won >= 0 else _count_domestic_cups_won(career)
	var cont_cups := continental_won if continental_won >= 0 else _count_continental_cups_won(career)
	rec["domestic_cups"] = int(rec.get("domestic_cups", 0)) + maxi(0, domestic_cups)
	rec["continental_cups"] = int(rec.get("continental_cups", 0)) + maxi(0, cont_cups)
	rec["closed"] = true


static func open_season(career: Career, catalog: TeamCatalog = null) -> Dictionary:
	if career == null or bool(career.data.get("unemployed", false)) or career.club_id.is_empty():
		return {}
	var summary := ensure_initialized(career, catalog)
	return _ensure_open_season(career, catalog, summary)


static func on_club_exit(career: Career, exit_reason := "left") -> void:
	if career == null:
		return
	var summary := ensure_initialized(career)
	var clubs: Array = summary["clubs"]
	for i in range(clubs.size() - 1, -1, -1):
		var stint = clubs[i]
		if stint is Dictionary and str(stint.get("to_date", "")).is_empty():
			stint["to_date"] = career.date
			stint["exit_reason"] = exit_reason
			break
	var seasons: Array = summary["seasons"]
	for i in range(seasons.size() - 1, -1, -1):
		var rec = seasons[i]
		if rec is Dictionary and not bool(rec.get("closed", false)):
			rec["closed"] = true
			break
	if exit_reason in ["sacked", "resigned"]:
		career.data["manager_salary"] = 0


static func on_club_join(career: Career, catalog: TeamCatalog, club_id: String,
		salary := -1) -> void:
	if career == null or club_id.is_empty():
		return
	var summary := ensure_initialized(career, catalog)
	var clubs: Array = summary["clubs"]
	# Ensure any previous stint is closed before opening a new one.
	for stint in clubs:
		if stint is Dictionary and str(stint.get("to_date", "")).is_empty():
			if str(stint.get("club_id", "")) == club_id:
				break
			stint["to_date"] = career.date
			if str(stint.get("exit_reason", "")).is_empty():
				stint["exit_reason"] = "switched"
	var already_open := false
	for stint in clubs:
		if stint is Dictionary and str(stint.get("club_id", "")) == club_id \
				and str(stint.get("to_date", "")).is_empty():
			already_open = true
			break
	if not already_open:
		clubs.append(_new_stint(career, catalog, club_id, career.league_id))
	_ensure_open_season(career, catalog, summary)
	if salary >= 0:
		career.data["manager_salary"] = salary
	else:
		var prestige := CareerFinances._club_prestige_estimate(career, catalog)
		var auth := int(career.data.get("manager_authority", clampi(prestige - 10, 25, 65)))
		career.data["manager_salary"] = recommended_salary(prestige, auth)


static func overall_view(career: Career, catalog: TeamCatalog = null) -> Dictionary:
	if career == null:
		return {}
	var summary := _read_summary(career, catalog)
	var seasons: Array = summary.get("seasons", [])
	var clubs: Array = summary.get("clubs", [])
	var played := 0
	var won := 0
	var drawn := 0
	var lost := 0
	var gf := 0
	var ga := 0
	var league_titles := 0
	var domestic_cups := 0
	var continental_cups := 0
	var total_spent := 0
	var total_earned := 0
	var biggest_win = null
	var biggest_defeat = null
	var record_paid = null
	var record_received = null

	for item in seasons:
		if not (item is Dictionary):
			continue
		played += int(item.get("played", 0))
		won += int(item.get("won", 0))
		drawn += int(item.get("drawn", 0))
		lost += int(item.get("lost", 0))
		gf += int(item.get("gf", 0))
		ga += int(item.get("ga", 0))
		league_titles += int(item.get("league_titles", 0))
		domestic_cups += int(item.get("domestic_cups", 0))
		continental_cups += int(item.get("continental_cups", 0))
		total_spent += int(item.get("total_spent", 0))
		total_earned += int(item.get("total_earned", 0))
		var bw = item.get("biggest_win")
		if bw is Dictionary:
			if biggest_win == null or int(bw.get("diff", 0)) > int(biggest_win.get("diff", 0)) \
					or (int(bw.get("diff", 0)) == int(biggest_win.get("diff", 0))
						and int(bw.get("gf", 0)) > int(biggest_win.get("gf", 0))):
				biggest_win = (bw as Dictionary).duplicate(true)
		var bd = item.get("biggest_defeat")
		if bd is Dictionary:
			if biggest_defeat == null or int(bd.get("diff", 0)) > int(biggest_defeat.get("diff", 0)) \
					or (int(bd.get("diff", 0)) == int(biggest_defeat.get("diff", 0))
						and int(bd.get("ga", 0)) > int(biggest_defeat.get("ga", 0))):
				biggest_defeat = (bd as Dictionary).duplicate(true)
		var rp = item.get("record_fee_paid")
		if rp is Dictionary:
			if record_paid == null or int(rp.get("amount", 0)) > int(record_paid.get("amount", 0)):
				record_paid = (rp as Dictionary).duplicate(true)
		var rr = item.get("record_fee_received")
		if rr is Dictionary:
			if record_received == null or int(rr.get("amount", 0)) > int(record_received.get("amount", 0)):
				record_received = (rr as Dictionary).duplicate(true)

	var unique_clubs := {}
	for stint in clubs:
		if stint is Dictionary and not str(stint.get("club_id", "")).is_empty():
			unique_clubs[str(stint["club_id"])] = true

	var win_rate := roundf(float(won) / float(played) * 1000.0) / 10.0 if played > 0 else 0.0
	return {
		"played": played,
		"won": won,
		"drawn": drawn,
		"lost": lost,
		"gf": gf,
		"ga": ga,
		"gd": gf - ga,
		"win_rate": win_rate,
		"league_titles": league_titles,
		"domestic_cups": domestic_cups,
		"continental_cups": continental_cups,
		"total_trophies": league_titles + domestic_cups + continental_cups,
		"biggest_win": biggest_win,
		"biggest_defeat": biggest_defeat,
		"record_fee_paid": record_paid,
		"record_fee_received": record_received,
		"record_transfer": _pick_record_transfer(record_paid, record_received),
		"total_spent": total_spent,
		"total_earned": total_earned,
		"clubs_count": maxi(unique_clubs.size(), clubs.size()),
		"clubs": clubs.duplicate(true),
		"seasons_count": seasons.size(),
		"manager_salary": int(career.data.get("manager_salary", 0)),
		"authority": int(career.data.get("manager_authority", 50)),
	}


static func season_views(career: Career, catalog: TeamCatalog = null) -> Array:
	if career == null:
		return []
	var summary := _read_summary(career, catalog)
	var seasons: Array = summary.get("seasons", [])
	var out: Array = []
	for i in range(seasons.size() - 1, -1, -1):
		var item = seasons[i]
		if not (item is Dictionary):
			continue
		var copy: Dictionary = (item as Dictionary).duplicate(true)
		var played := int(copy.get("played", 0))
		var won := int(copy.get("won", 0))
		var gf := int(copy.get("gf", 0))
		var ga := int(copy.get("ga", 0))
		copy["gd"] = gf - ga
		copy["win_rate"] = roundf(float(won) / float(played) * 1000.0) / 10.0 if played > 0 else 0.0
		copy["total_trophies"] = int(copy.get("league_titles", 0)) \
			+ int(copy.get("domestic_cups", 0)) + int(copy.get("continental_cups", 0))
		copy["record_transfer"] = _pick_record_transfer(
			copy.get("record_fee_paid"), copy.get("record_fee_received"))
		var lid := str(copy.get("league_id", ""))
		copy["league_name"] = str(catalog.league_by_id(lid).get("name", lid)) \
			if catalog != null and not lid.is_empty() else lid
		out.append(copy)
	return out


static func _read_summary(career: Career, catalog: TeamCatalog) -> Dictionary:
	var existing = career.data.get("career_summary")
	if existing is Dictionary and existing.get("seasons") is Array and existing.get("clubs") is Array:
		return existing
	return ensure_initialized(career, catalog)


static func _ensure_open_season(career: Career, catalog: TeamCatalog,
		summary: Dictionary) -> Dictionary:
	var seasons: Array = summary["seasons"]
	for i in range(seasons.size() - 1, -1, -1):
		var item = seasons[i]
		if not (item is Dictionary):
			continue
		if not bool(item.get("closed", false)) \
				and str(item.get("season_start", "")) == career.season_start \
				and str(item.get("club_id", "")) == career.club_id:
			return item
	var rec := {
		"season_label": season_label(career.season_start),
		"season_start": career.season_start,
		"club_id": career.club_id,
		"club_name": _club_name(catalog, career.club_id),
		"league_id": career.league_id,
		"final_position": 0,
		"played": 0,
		"won": 0,
		"drawn": 0,
		"lost": 0,
		"gf": 0,
		"ga": 0,
		"league_titles": 0,
		"domestic_cups": 0,
		"continental_cups": 0,
		"biggest_win": null,
		"biggest_defeat": null,
		"record_fee_paid": null,
		"record_fee_received": null,
		"total_spent": 0,
		"total_earned": 0,
		"closed": false,
	}
	seasons.append(rec)
	return rec


static func _new_stint(career: Career, catalog: TeamCatalog, club_id: String,
		league_id: String) -> Dictionary:
	return {
		"club_id": club_id,
		"club_name": _club_name(catalog, club_id),
		"league_id": league_id,
		"from_date": career.date,
		"to_date": "",
		"exit_reason": "",
	}


static func _club_name(catalog: TeamCatalog, club_id: String) -> String:
	if catalog != null and club_id.is_valid_int():
		var club := catalog.career_club(int(club_id))
		if not club.is_empty():
			return str(club.get("name", club_id))
	return club_id


static func _count_domestic_cups_won(career: Career) -> int:
	var total := 0
	var comps = career.data.get("competitions", [])
	if comps is Array:
		for entry in comps:
			if not (entry is Dictionary):
				continue
			if str(entry.get("kind", "")) == "cup" and str(entry.get("winner", "")) == career.club_id:
				total += 1
	return total


static func _count_continental_cups_won(career: Career) -> int:
	var total := 0
	var block = career.data.get("continental", {}).get(career.season_start, {})
	if not (block is Dictionary):
		return 0
	var comps = block.get("competitions", {})
	if comps is Dictionary:
		for comp in comps.values():
			if comp is Dictionary and str(comp.get("champion", "")) == career.club_id:
				total += 1
	var confs = block.get("confederations", {})
	if confs is Dictionary:
		for conf in confs.values():
			if not (conf is Dictionary):
				continue
			var ccomps = (conf as Dictionary).get("competitions", {})
			if ccomps is Dictionary:
				for comp in ccomps.values():
					if comp is Dictionary and str(comp.get("champion", "")) == career.club_id:
						total += 1
	return total


static func _pick_record_transfer(paid, received):
	var p_amt := int((paid as Dictionary).get("amount", 0)) if paid is Dictionary else 0
	var r_amt := int((received as Dictionary).get("amount", 0)) if received is Dictionary else 0
	if p_amt <= 0 and r_amt <= 0:
		return null
	if p_amt >= r_amt:
		var out: Dictionary = (paid as Dictionary).duplicate(true)
		out["direction"] = "in"
		return out
	var out: Dictionary = (received as Dictionary).duplicate(true)
	out["direction"] = "out"
	return out
