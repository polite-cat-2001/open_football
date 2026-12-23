class_name CareerYouthScouting
extends RefCounted
# Youth scouts, monthly hire pool, 3/6/9-month missions, fog-of-war reports
# with narrowing ranges, and AI club poaching of high-potential prospects.

const MAX_YOUTH_SCOUTS := 3
const CANDIDATES_SHOWN := 5
const REPORT_INTERVAL_DAYS := 30
const POST_MISSION_EXPIRY_DAYS := 30
const DURATIONS := [3, 6, 9]

# [min_count, max_count] per scout experience star (1..5).
const FINDS_BY_EXP := {
	1: [2, 3],
	2: [2, 4],
	3: [3, 5],
	4: [4, 5],
	5: [4, 6],
}

# Initial fog half-widths [ovr, pot, stats] per scout judgement star (1..5).
const FOG_BY_JUDG := {
	1: [9, 14, 12],
	2: [7, 12, 10],
	3: [6, 10, 8],
	4: [4, 8, 6],
	5: [3, 6, 5],
}

const YOUTH_SCOUT_NAMES := [
	["Tomasz Kowalski", "Poland"],
	["Matteo Conti", "Italy"],
	["Sergio Morales", "Spain"],
	["Olivier Bernard", "France"],
	["Jonas Lindholm", "Sweden"],
	["Henrik Olsen", "Norway"],
	["Bram de Vries", "Netherlands"],
	["Lukas Weber", "Germany"],
	["Diogo Ferreira", "Portugal"],
	["Liam Gallagher", "England"],
	["Ewan Stewart", "Scotland"],
	["Gavin Murphy", "Ireland"],
	["Filip Horvat", "Croatia"],
	["Milan Petrovic", "Serbia"],
	["Emre Yilmaz", "Türkiye"],
	["Thiago Mendes", "Brazil"],
	["Facundo Gomez", "Argentina"],
	["Mateo Rojas", "Uruguay"],
	["Carlos Navarro", "Mexico"],
	["Kenji Takahashi", "Japan"],
	["Tariq Haddad", "Morocco"],
	["Samuel Mensah", "Ghana"],
]


# --- initialization & pool -------------------------------------------------

static func reset_for_club(career: Career, catalog: TeamCatalog = null) -> void:
	if career == null:
		return
	career.data.erase("youth_scouting")
	ensure_initialized(career, catalog)


static func ensure_initialized(career: Career, _catalog: TeamCatalog = null) -> void:
	if career == null:
		return
	var store := _ensure_store(career)
	var scouts: Array = store["scouts"]
	if not bool(store.get("initialized", false)):
		store["initialized"] = true
		if scouts.is_empty():
			var rng := CareerRng.seeded("%d:youth-starter-scout" % career.seed)
			var identity: Array = rng.choice(YOUTH_SCOUT_NAMES)
			var exp := rng.randint(1, 2)
			var judg := 1 if exp == 2 else rng.randint(1, 2)
			var seq := int(store.get("next_scout_seq", 1))
			store["next_scout_seq"] = seq + 1
			scouts.append({
				"id": "yscout-%d" % seq,
				"name": str(identity[0]),
				"nationality": str(identity[1]),
				"experience": exp,
				"judgement": judg,
				"price": _scout_price(exp, judg, rng),
				"hired_at": career.date,
			})
	refresh_pool_if_needed(career, career.date)


static func refresh_pool_if_needed(career: Career, today := "") -> bool:
	if career == null:
		return false
	var store := _ensure_store(career)
	var reference := str(today).substr(0, 10) if not str(today).is_empty() else career.date
	var ym := reference.substr(0, 7)
	if str(store.get("pool_month", "")) == ym and not (store.get("pool", []) as Array).is_empty():
		return false
	var rng := CareerRng.seeded("%d:youth-pool:%s" % [career.seed, ym])
	var hired_names := {}
	for s in store.get("scouts", []):
		if s is Dictionary:
			hired_names[str(s.get("name", ""))] = true
	var available_names: Array = []
	for pair in YOUTH_SCOUT_NAMES:
		if not hired_names.has(str(pair[0])):
			available_names.append(pair)
	if available_names.size() < CANDIDATES_SHOWN:
		available_names = YOUTH_SCOUT_NAMES.duplicate()
	_shuffle(rng, available_names)

	# Slots 0..1 budget (1..2★), slots 2..3 mid (2..4★), slot 4 top (4..5★).
	var tiers := [[1, 2], [1, 2], [2, 4], [2, 4], [4, 5]]
	var pool: Array = []
	for i in range(CANDIDATES_SHOWN):
		var pair: Array = available_names[i % available_names.size()]
		var lo: int = tiers[i][0]
		var hi: int = tiers[i][1]
		var exp := rng.randint(lo, hi)
		var judg := rng.randint(lo, hi)
		pool.append({
			"id": "ycand-%s-%d" % [ym, i + 1],
			"name": str(pair[0]),
			"nationality": str(pair[1]),
			"experience": exp,
			"judgement": judg,
			"price": _scout_price(exp, judg, rng),
		})
	store["pool"] = pool
	store["pool_month"] = ym
	return true


# --- actions ---------------------------------------------------------------

static func hire(career: Career, candidate_id: String) -> Dictionary:
	if career == null:
		return _fail("career is missing", "career.err.career_missing")
	var store := _ensure_store(career)
	var scouts: Array = store["scouts"]
	if scouts.size() >= MAX_YOUTH_SCOUTS:
		return _fail("all youth scout slots are occupied", "career.youth.err.slots_full")
	var pool: Array = store["pool"]
	var found_idx := -1
	for i in range(pool.size()):
		if pool[i] is Dictionary and str(pool[i].get("id", "")) == candidate_id:
			found_idx = i
			break
	if found_idx < 0:
		return _fail("youth scout candidate is not available", "career.youth.err.candidate_unavailable")
	var candidate: Dictionary = pool[found_idx]
	var price := int(candidate.get("price", 0))
	if not CareerFinances.can_afford_transfer(career, price):
		return _fail("not enough transfer budget to hire this scout", "career.youth.err.hire_budget")
	CareerFinances.spend_transfer(career, price, "scout_hire", {
		"scout_name": str(candidate.get("name", "Youth Scout")),
	})
	var seq := int(store.get("next_scout_seq", scouts.size() + 1))
	store["next_scout_seq"] = seq + 1
	var hired := {
		"id": "yscout-%d" % seq,
		"name": str(candidate.get("name", "")),
		"nationality": str(candidate.get("nationality", "")),
		"experience": int(candidate.get("experience", 1)),
		"judgement": int(candidate.get("judgement", 1)),
		"price": price,
		"hired_at": career.date,
	}
	scouts.append(hired)
	pool.remove_at(found_idx)
	_journal(career, "youth.scout.hired", {"scout_id": hired["id"], "price": price})
	return {"ok": true, "error": "", "scout": hired}


static func dismiss(career: Career, scout_id: String) -> Dictionary:
	if career == null:
		return _fail("career is missing", "career.err.career_missing")
	var store := _ensure_store(career)
	var scouts: Array = store["scouts"]
	var idx := -1
	for i in range(scouts.size()):
		if scouts[i] is Dictionary and str(scouts[i].get("id", "")) == scout_id:
			idx = i
			break
	if idx < 0:
		return _fail("youth scout not found", "career.youth.err.scout_not_found")
	scouts.remove_at(idx)
	(store["missions"] as Dictionary).erase(scout_id)
	# Existing reports remain available until their expires_at (stop narrowing).
	_journal(career, "youth.scout.dismissed", {"scout_id": scout_id})
	return {"ok": true, "error": ""}


const WORLD_MAP_PATH := "res://assets/data/world_map.json"
static var _world_countries_cache: Dictionary = {}


static func _world_countries() -> Dictionary:
	if not _world_countries_cache.is_empty():
		return _world_countries_cache
	if not FileAccess.file_exists(WORLD_MAP_PATH):
		return {}
	var parsed = JSON.parse_string(FileAccess.get_file_as_string(WORLD_MAP_PATH))
	if parsed is Dictionary and parsed.get("countries") is Dictionary:
		_world_countries_cache = parsed["countries"]
	return _world_countries_cache


static func _resolve_country_name(catalog: TeamCatalog, country_id: String) -> String:
	if catalog != null and country_id.is_valid_int():
		var name := str(catalog.country_by_id(int(country_id)).get("name", ""))
		if not name.is_empty():
			return name
	if country_id.begins_with("iso:"):
		var target_iso := country_id.substr(4).to_lower()
		var world := _world_countries()
		for cname in world:
			var entry = world[cname]
			if entry is Dictionary and str(entry.get("iso2", "")).to_lower() == target_iso:
				return str(cname)
	var world_by_name := _world_countries()
	if world_by_name.has(country_id):
		return country_id
	return ""


static func assign_mission(career: Career, catalog: TeamCatalog, scout_id: String,
		region_id: String, country_id: String, archetype: String,
		duration_months: int) -> Dictionary:
	if career == null:
		return _fail("career is missing", "career.err.career_missing")
	var store := _ensure_store(career)
	var scout := _find_scout(store, scout_id)
	if scout.is_empty():
		return _fail("youth scout not found", "career.youth.err.scout_not_found")
	var missions: Dictionary = store["missions"]
	if missions.has(scout_id):
		return _fail("this scout is already on assignment", "career.youth.err.already_assigned")
	if not DURATIONS.has(duration_months):
		return _fail("duration must be 3, 6 or 9 months", "career.youth.err.invalid_duration")
	if not CareerYouthGenerator.ARCHETYPE_ORDER.has(archetype):
		return _fail("unknown scouting archetype", "career.youth.err.unknown_archetype")

	var country_name := _resolve_country_name(catalog, country_id)
	if country_name.is_empty():
		return _fail("country not found", "career.youth.err.country_not_found")
	var resolved_region := region_id if not region_id.is_empty() \
		else str((_world_countries().get(country_name, {}) as Dictionary).get(
			"region", CareerYouthGenerator._region_for_country(country_name)))

	var started := career.date
	var mission := {
		"scout_id": scout_id,
		"region_id": resolved_region,
		"country_id": country_id,
		"country_name": country_name,
		"archetype": archetype,
		"duration_months": duration_months,
		"reports_sent": 0,
		"started_at": started,
		"next_report_at": CareerSearch.add_days(started, REPORT_INTERVAL_DAYS),
		"ends_at": CareerSearch.add_days(started, duration_months * REPORT_INTERVAL_DAYS),
	}
	missions[scout_id] = mission
	_journal(career, "youth.mission.started", {
		"scout_id": scout_id,
		"country_id": country_id,
		"archetype": archetype,
		"duration_months": duration_months,
	})
	return {"ok": true, "error": "", "mission": mission}


static func recall(career: Career, scout_id: String) -> Dictionary:
	if career == null:
		return _fail("career is missing", "career.err.career_missing")
	var store := _ensure_store(career)
	var missions: Dictionary = store["missions"]
	if not missions.has(scout_id):
		return _fail("scout has no active assignment", "career.youth.err.no_assignment")
	missions.erase(scout_id)
	_journal(career, "youth.mission.recalled", {"scout_id": scout_id})
	return {"ok": true, "error": "", "error_key": "", "error_params": {}}


static func reject_report(career: Career, player_id: String) -> Dictionary:
	if career == null:
		return _fail("career is missing", "career.err.career_missing")
	var store := _ensure_store(career)
	var reports: Array = store["reports"]
	for i in range(reports.size()):
		var rep = reports[i]
		if rep is Dictionary and str(rep.get("player_id", "")) == player_id:
			var status := str(rep.get("status", "available"))
			reports.remove_at(i)
			if status == "available":
				CareerPlayers.erase_generated(career, player_id)
			return {"ok": true, "error": "", "error_key": "", "error_params": {}}
	return _fail("report entry not found", "career.youth.err.report_not_found")


static func remove_report_only(career: Career, player_id: String) -> Dictionary:
	var store := _store_readonly(career)
	var reports = store.get("reports")
	if not (reports is Array):
		return {}
	for i in range((reports as Array).size()):
		var rep = reports[i]
		if rep is Dictionary and str(rep.get("player_id", "")) == player_id:
			var copy: Dictionary = rep
			(reports as Array).remove_at(i)
			return copy
	return {}


static func find_report(career: Career, player_id: String) -> Dictionary:
	var store := _store_readonly(career)
	var reports = store.get("reports")
	if not (reports is Array):
		return {}
	for rep in reports:
		if rep is Dictionary and str(rep.get("player_id", "")) == player_id:
			return rep
	return {}


static func acknowledge_reports(career: Career, scout_id := "") -> void:
	var store := _store_readonly(career)
	var reports = store.get("reports")
	if not (reports is Array):
		return
	for rep in reports:
		if not (rep is Dictionary):
			continue
		if not scout_id.is_empty() and str(rep.get("scout_id", "")) != scout_id:
			continue
		rep["acknowledged"] = true


# --- daily tick ------------------------------------------------------------

static func process_due(career: Career, catalog: TeamCatalog,
		today := "") -> Array:
	if career == null or catalog == null:
		return []
	var store_ro := _store_readonly(career)
	if store_ro.is_empty():
		return []
	var reference := str(today).substr(0, 10) if not str(today).is_empty() else career.date
	var store := _ensure_store(career)
	refresh_pool_if_needed(career, reference)

	var events: Array = []
	var missions: Dictionary = store["missions"]
	var reports: Array = store["reports"]
	var scout_ids := missions.keys()
	scout_ids.sort()

	for raw_sid in scout_ids:
		var scout_id := str(raw_sid)
		var scout := _find_scout(store, scout_id)
		if scout.is_empty():
			missions.erase(scout_id)
			continue
		while missions.has(scout_id):
			var mission: Dictionary = missions[scout_id]
			var next_at := str(mission.get("next_report_at", ""))
			if next_at.is_empty() or reference < next_at:
				break
			var report_date := next_at
			var scout_name := str(scout.get("name", "Youth Scout"))
			var exp := clampi(int(scout.get("experience", 1)), 1, 5)
			var judg := clampi(int(scout.get("judgement", 1)), 1, 5)
			var country_id := str(mission.get("country_id", ""))
			var country_name := str(mission.get("country_name", ""))
			var region_id := str(mission.get("region_id", ""))
			var archetype := str(mission.get("archetype", "any"))
			var started_at := str(mission.get("started_at", ""))
			var ends_at := str(mission.get("ends_at", report_date))
			var report_num := int(mission.get("reports_sent", 0)) + 1

			# 1. Refine existing available reports from this scout.
			for rep in reports:
				if not (rep is Dictionary):
					continue
				if str(rep.get("scout_id", "")) != scout_id \
						or str(rep.get("status", "")) != "available":
					continue
				rep["months_observed"] = int(rep.get("months_observed", 1)) + 1
				var player := CareerPlayers.raw_generated(career, str(rep.get("player_id", "")))
				if not player.is_empty():
					_narrow_estimate(rep, player)

			# 2. Check AI club poaching (months_observed >= 2, pot >= 75, any age 14..17).
			for rep in reports:
				if not (rep is Dictionary):
					continue
				if str(rep.get("scout_id", "")) != scout_id \
						or str(rep.get("status", "")) != "available":
					continue
				var obs := int(rep.get("months_observed", 1))
				if obs < 2:
					continue
				var pid := str(rep.get("player_id", ""))
				var player := CareerPlayers.raw_generated(career, pid)
				if player.is_empty():
					continue
				var pot := float(player.get("pot", 60.0))
				if pot < 75.0:
					continue
				var prob := clampf((pot - 74.0) * 0.02 + float(obs - 1) * 0.12, 0.05, 0.75)
				var prng := CareerRng.seeded("%d:youth-poach:%s:%s" % [career.seed, pid, report_date])
				if prng.next_float() >= prob:
					continue
				var ai_club := _pick_poaching_club(career, catalog, country_id, region_id,
					pot, prng)
				if ai_club.is_empty():
					continue
				var ai_id := str(ai_club.get("id", ""))
				var ai_name := str(ai_club.get("name", "Another club"))
				CareerWorldMarket.apply_delta(career, ai_id, pid, true)
				rep["status"] = "poached"
				rep["poached_by_club_id"] = ai_id
				rep["poached_by_club_name"] = ai_name
				rep["poached_at"] = report_date
				var pname := str(player.get("name", ""))
				CareerInbox.post(career, {
					"tab": CareerInbox.TAB_EMAIL,
					"date": report_date,
					"sender": "Scout %s" % scout_name,
					"sender_key": "career.inbox.sender.scout_named",
					"sender_params": {"name": scout_name},
					"sender_kind": "other_club",
					"sender_club_id": ai_id,
					"subject": "Prospect signed by %s: %s" % [ai_name, pname],
					"subject_key": "career.youth.email.poached.subject",
					"subject_params": {"club": ai_name, "player": pname},
					"body": "%s have moved ahead and signed %s before we offered him an academy contract.\n\nHe has joined their club and can now be approached on the transfer market." % [
						ai_name, pname,
					],
					"body_key": "career.youth.email.poached.body",
					"body_params": {"club": ai_name, "player": pname},
					"category": "youth.poached",
					"source_key": "youth.poached:%s" % pid,
					"stops_sim": false,
					"action": {
						"kind": "navigate",
						"label": "VIEW SCOUT REPORTS",
						"label_key": "career.inbox.action.view_scout_reports",
						"route": {
							"tab": "academy",
							"view": "scouts",
							"subtab": "reports",
							"player_id": pid,
							"scout_id": scout_id,
						},
					},
				})
				events.append({
					"type": "youth.poached",
					"player_id": pid,
					"player_name": pname,
					"club_id": ai_id,
					"club_name": ai_name,
					"message": "%s signed prospect %s." % [ai_name, pname],
					"message_key": "career.advance.youth_poached",
					"message_params": {"club": ai_name, "player": pname},
				})

			# 3. Generate new prospects for this monthly report.
			var find_bounds: Array = FINDS_BY_EXP.get(exp, [2, 3])
			var mrng := CareerRng.seeded("%d:youth-report:%s:%s:%d" % [
				career.seed, scout_id, started_at, report_num,
			])
			var count := mrng.randint(int(find_bounds[0]), int(find_bounds[1]))
			var expires_at := CareerSearch.add_days(ends_at, POST_MISSION_EXPIRY_DAYS)
			for i in range(count):
				var p_rng := CareerRng.seeded("%d:youth-prospect:%s:%s:%d:%d" % [
					career.seed, scout_id, started_at, report_num, i,
				])
				var player := CareerYouthGenerator.generate(career, catalog, {
					"rng": p_rng,
					"date": report_date,
					"country_id": country_id,
					"country_name": country_name,
					"region_id": region_id,
					"archetype": archetype,
					"experience": exp,
					"judgement": judg,
				})
				var est := _initial_estimate(player, judg, p_rng)
				reports.append({
					"player_id": str(player["id"]),
					"scout_id": scout_id,
					"scout_name": scout_name,
					"country_id": country_id,
					"country_name": country_name,
					"found_at": report_date,
					"expires_at": expires_at,
					"months_observed": 1,
					"acknowledged": false,
					"status": "available",
					"poached_by_club_id": "",
					"poached_by_club_name": "",
					"poached_at": "",
					"estimate": est,
				})

			# 4. Update mission progress and post report email (stops_sim = true).
			mission["reports_sent"] = report_num
			CareerInbox.post(career, {
				"tab": CareerInbox.TAB_EMAIL,
				"date": report_date,
				"sender": "Scout %s" % scout_name,
				"sender_key": "career.inbox.sender.scout_named",
				"sender_params": {"name": scout_name},
				"sender_kind": "scout",
				"subject": "Monthly youth report: %s (%d new)" % [country_name, count],
				"subject_key": "career.youth.email.report.subject",
				"subject_params": {"country": {"_country": country_name}, "count": count},
				"body": "%s has delivered monthly report #%d from %s with %d new prospect%s.\n\nReview the report in Youth Scouts before rival clubs move in." % [
					scout_name, report_num, country_name, count, "" if count == 1 else "s",
				],
				"body_key": "career.youth.email.report.body",
				"body_params": {
					"scout": scout_name,
					"number": report_num,
					"country": {"_country": country_name},
					"prospects": {"_plural": "career.youth.email.report.prospects", "_count": count},
				},
				"category": "youth.report",
				"source_key": "youth.report:%s:%s:%d" % [scout_id, started_at, report_num],
				"stops_sim": true,
				"action": {
					"kind": "navigate",
					"label": "OPEN YOUTH REPORTS",
					"label_key": "career.inbox.action.open_youth_reports",
					"route": {
						"tab": "academy",
						"view": "scouts",
						"subtab": "reports",
						"player_id": "",
						"scout_id": scout_id,
					},
				},
			})
			events.append({
				"type": "youth.report",
				"scout_id": scout_id,
				"count": count,
				"message": "Monthly youth report from %s (%d new)." % [country_name, count],
				"message_key": "career.advance.youth_report",
				"message_params": {"country": {"_country": country_name}, "count": count},
			})

			var duration := int(mission.get("duration_months", 3))
			if report_num >= duration:
				missions.erase(scout_id)
				CareerInbox.post(career, {
					"tab": CareerInbox.TAB_EMAIL,
					"date": report_date,
					"sender": "Scout %s" % scout_name,
					"sender_key": "career.inbox.sender.scout_named",
					"sender_params": {"name": scout_name},
					"sender_kind": "scout",
					"subject": "Youth assignment completed: %s" % country_name,
					"subject_key": "career.youth.email.mission_done.subject",
					"subject_params": {"country": {"_country": country_name}},
					"body": "%s has finished his %d-month scouting assignment in %s and is ready for a new mission.\n\nExisting reports remain available for 30 more days." % [
						scout_name, duration, country_name,
					],
					"body_key": "career.youth.email.mission_done.body",
					"body_params": {
						"scout": scout_name,
						"months": duration,
						"country": {"_country": country_name},
						"days": POST_MISSION_EXPIRY_DAYS,
					},
					"category": "youth.mission_done",
					"source_key": "youth.mission_done:%s:%s" % [scout_id, started_at],
					"stops_sim": false,
					"action": {
						"kind": "navigate",
						"label": "ASSIGN YOUTH SCOUT",
						"label_key": "career.inbox.action.assign_youth_scout",
						"route": {
							"tab": "academy",
							"view": "scouts",
							"subtab": "scouts",
							"player_id": "",
							"scout_id": scout_id,
						},
					},
				})
				events.append({
					"type": "youth.mission_done",
					"scout_id": scout_id,
					"message": "%s completed youth scouting in %s." % [scout_name, country_name],
					"message_key": "career.advance.youth_mission_done",
					"message_params": {"scout": scout_name, "country": {"_country": country_name}},
				})
			else:
				mission["next_report_at"] = CareerSearch.add_days(report_date, REPORT_INTERVAL_DAYS)

	# 5. Expire old reports daily.
	var kept: Array = []
	for rep in reports:
		if not (rep is Dictionary):
			continue
		var exp_date := str(rep.get("expires_at", ""))
		if not exp_date.is_empty() and reference > exp_date:
			if str(rep.get("status", "available")) == "available":
				CareerPlayers.erase_generated(career, str(rep.get("player_id", "")))
			continue
		kept.append(rep)
	store["reports"] = kept
	return events


# --- non-mutating read helpers ---------------------------------------------

static func unread_count(career: Career) -> int:
	var store := _store_readonly(career)
	var reports = store.get("reports")
	if not (reports is Array):
		return 0
	var count := 0
	for rep in reports:
		if rep is Dictionary and not bool(rep.get("acknowledged", false)):
			count += 1
	return count


static func summary(career: Career) -> Dictionary:
	var store := _store_readonly(career)
	var scouts: Array = store.get("scouts", []) if store.get("scouts") is Array else []
	var missions: Dictionary = store.get("missions", {}) if store.get("missions") is Dictionary else {}
	var reports: Array = store.get("reports", []) if store.get("reports") is Array else []
	return {
		"scouts": scouts.size(),
		"max_scouts": MAX_YOUTH_SCOUTS,
		"active_missions": missions.size(),
		"reports": reports.size(),
		"unread": unread_count(career),
	}


static func snapshot(career: Career, catalog: TeamCatalog) -> Dictionary:
	var store := _store_readonly(career)
	var countries := _country_index(catalog)
	var scouts_raw: Array = store.get("scouts", []) if store.get("scouts") is Array else []
	var missions: Dictionary = store.get("missions", {}) if store.get("missions") is Dictionary else {}
	var reports_raw: Array = store.get("reports", []) if store.get("reports") is Array else []
	var pool_raw: Array = store.get("pool", []) if store.get("pool") is Array else []

	var report_counts := {}
	for rep in reports_raw:
		if rep is Dictionary:
			var sid := str(rep.get("scout_id", ""))
			report_counts[sid] = int(report_counts.get(sid, 0)) + 1

	var scouts: Array = []
	for s in scouts_raw:
		if not (s is Dictionary):
			continue
		var sid := str(s.get("id", ""))
		var nat := str(s.get("nationality", ""))
		var c: Dictionary = countries.get(nat, {})
		var mission = missions.get(sid)
		var view: Dictionary = s.duplicate(true)
		view["nationality_id"] = str(c.get("id", ""))
		view["flag"] = str(c.get("name", nat))
		view["mission"] = (mission as Dictionary).duplicate(true) if mission is Dictionary else null
		view["reports_count"] = int(report_counts.get(sid, 0))
		scouts.append(view)

	var candidates: Array = []
	for cand in pool_raw:
		if not (cand is Dictionary):
			continue
		var copy: Dictionary = cand.duplicate(true)
		var nat := str(copy.get("nationality", ""))
		var c: Dictionary = countries.get(nat, {})
		copy["nationality_id"] = str(c.get("id", ""))
		copy["flag"] = str(c.get("name", nat))
		copy["affordable"] = CareerFinances.can_afford_transfer(
			career, int(copy.get("price", 0)))
		candidates.append(copy)

	var reports: Array = []
	for rep in reports_raw:
		if not (rep is Dictionary):
			continue
		var pid := str(rep.get("player_id", ""))
		var player := CareerPlayers.by_id(career, catalog, pid, true)
		if player.is_empty():
			continue
		var entry: Dictionary = rep.duplicate(true)
		entry["player"] = _report_player_view(career, catalog, player, entry)
		reports.append(entry)
	reports.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		var da := str(a.get("found_at", ""))
		var db := str(b.get("found_at", ""))
		if da != db:
			return da > db
		return int(a.get("estimate", {}).get("pot_max", 0)) > int(b.get("estimate", {}).get("pot_max", 0)))

	return {
		"scouts": scouts,
		"candidates": candidates,
		"reports": reports,
		"regions": _regions_view(catalog, countries),
		"unread": unread_count(career),
		"max_scouts": MAX_YOUTH_SCOUTS,
		"balance": CareerFinances.transfer_budget(career),
	}


# --- internal helpers ------------------------------------------------------

static func _store_readonly(career: Career) -> Dictionary:
	if career == null:
		return {}
	var raw = career.data.get("youth_scouting")
	return raw if raw is Dictionary else {}


static func _ensure_store(career: Career) -> Dictionary:
	var raw = career.data.get("youth_scouting")
	if not (raw is Dictionary):
		raw = {
			"initialized": false,
			"scouts": [],
			"pool": [],
			"pool_month": "",
			"next_scout_seq": 1,
			"missions": {},
			"reports": [],
		}
		career.data["youth_scouting"] = raw
	if not (raw.get("scouts") is Array):
		raw["scouts"] = []
	if not (raw.get("pool") is Array):
		raw["pool"] = []
	if not (raw.get("missions") is Dictionary):
		raw["missions"] = {}
	if not (raw.get("reports") is Array):
		raw["reports"] = []
	if not raw.has("next_scout_seq"):
		raw["next_scout_seq"] = (raw["scouts"] as Array).size() + 1
	return raw


static func _find_scout(store: Dictionary, scout_id: String) -> Dictionary:
	for s in store.get("scouts", []):
		if s is Dictionary and str(s.get("id", "")) == scout_id:
			return s
	return {}


static func _scout_price(exp: int, judg: int, rng: CareerRng) -> int:
	return maxi(10_000, int(CareerRng.python_round(
		(float(exp * exp + judg * judg) * 30_000.0
			+ float(rng.randint(0, 24)) * 5_000.0) / 1_000.0)) * 1_000)


static func _initial_estimate(player: Dictionary, judgement: int,
		rng: CareerRng) -> Dictionary:
	var widths: Array = FOG_BY_JUDG.get(judgement, FOG_BY_JUDG[2])
	var ovr_half: int = widths[0]
	var pot_half: int = widths[1]
	var stat_half: int = widths[2]

	var ovr := float(player.get("overall", 52.0))
	var pot := float(player.get("pot", 75.0))
	var ovr_range := _biased_range(ovr, ovr_half, 1, 99, rng)
	var pot_range := _biased_range(pot, pot_half, 40, 99, rng)
	var stat_ranges := {}
	var stats: Dictionary = player.get("stats", {})
	for key in PlayerStats.STAT_NAMES:
		var val := float(stats.get(key, 50.0))
		stat_ranges[key] = _biased_range(val, stat_half, 1, 99, rng)
	return {
		"ovr_min": ovr_range[0],
		"ovr_max": ovr_range[1],
		"pot_min": pot_range[0],
		"pot_max": pot_range[1],
		"stats": stat_ranges,
	}


static func _biased_range(truth: float, half_width: int, min_bound: int,
		max_bound: int, rng: CareerRng) -> Array:
	var t := int(roundf(truth))
	var shift := rng.randint(-maxi(1, half_width / 3), maxi(1, half_width / 3))
	var lo := clampi(t + shift - half_width, min_bound, t)
	var hi := clampi(t + shift + half_width, t, max_bound)
	return [lo, hi]


static func _narrow_estimate(rep: Dictionary, player: Dictionary) -> void:
	var est: Dictionary = rep.get("estimate", {})
	if est.is_empty():
		return
	var ovr := int(roundf(float(player.get("overall", 52.0))))
	var pot := int(roundf(float(player.get("pot", 75.0))))
	var new_ovr := _shrink_pair(int(est.get("ovr_min", ovr)), int(est.get("ovr_max", ovr)),
		ovr, 2, 1, 99)
	est["ovr_min"] = new_ovr[0]
	est["ovr_max"] = new_ovr[1]
	var new_pot := _shrink_pair(int(est.get("pot_min", pot)), int(est.get("pot_max", pot)),
		pot, 2, 40, 99)
	est["pot_min"] = new_pot[0]
	est["pot_max"] = new_pot[1]
	var stat_map: Dictionary = est.get("stats", {})
	var true_stats: Dictionary = player.get("stats", {})
	for key in PlayerStats.STAT_NAMES:
		var tv := int(roundf(float(true_stats.get(key, 50.0))))
		var pair = stat_map.get(key, [maxi(1, tv - 8), mini(99, tv + 8)])
		if pair is Array and pair.size() >= 2:
			stat_map[key] = _shrink_pair(int(pair[0]), int(pair[1]), tv, 3, 1, 99)
	est["stats"] = stat_map
	rep["estimate"] = est


static func _shrink_pair(lo: int, hi: int, truth: int, min_half: int,
		min_bound: int, max_bound: int) -> Array:
	var cur_half := maxi(min_half, int(roundf(float(hi - lo) * 0.5)))
	var next_half := maxi(min_half, int(floorf(float(cur_half) * 0.70)))
	var new_lo := clampi(maxi(lo, truth - next_half), min_bound, truth)
	var new_hi := clampi(mini(hi, truth + next_half), truth, max_bound)
	return [new_lo, new_hi]


static func _pick_poaching_club(career: Career, catalog: TeamCatalog,
		country_id: String, region_id: String, pot: float,
		rng: CareerRng) -> Dictionary:
	var all_clubs := CareerWorldMarket.clubs(catalog)
	var own_id := str(career.club_id)
	var market_stats := CareerWorldMarket.club_market_stats(catalog)

	# 1. Same country.
	var same_country: Array = []
	for club in all_clubs:
		if str(club.get("id", "")) == own_id:
			continue
		if str(club.get("country_id", "")) == country_id:
			same_country.append(club)
	var picked := _choose_ai_club(career, same_country, market_stats, pot, rng)
	if not picked.is_empty():
		return picked

	# 2. Fallback 1: same region.
	var region_countries := {}
	for spec in CareerScouting.REGION_SPECS:
		if str(spec.get("id", "")) == region_id:
			for cname in spec.get("countries", []):
				region_countries[str(cname)] = true
			break
	var same_region: Array = []
	for club in all_clubs:
		if str(club.get("id", "")) == own_id:
			continue
		if region_countries.has(str(club.get("country_name", ""))):
			same_region.append(club)
	picked = _choose_ai_club(career, same_region, market_stats, pot, rng)
	if not picked.is_empty():
		return picked

	# 3. Fallback 2: any world club.
	var world_pool: Array = []
	for club in all_clubs:
		if str(club.get("id", "")) != own_id:
			world_pool.append(club)
	return _choose_ai_club(career, world_pool, market_stats, pot, rng)


static func _choose_ai_club(career: Career, pool: Array, market_stats: Dictionary,
		pot: float, rng: CareerRng) -> Dictionary:
	if pool.is_empty():
		return {}
	var under_cap: Array = []
	for club in pool:
		var cid := str(club.get("id", ""))
		var base_count := int((market_stats.get(cid, {}) as Dictionary).get("count", 22))
		var delta: Dictionary = career.club_deltas.get(cid, {}) \
			if career.club_deltas.get(cid) is Dictionary else {}
		var eff_count := base_count + (delta.get("in", []) as Array).size() \
			- (delta.get("out", []) as Array).size()
		if eff_count < CareerWorldMarket.SQUAD_MAX:
			under_cap.append(club)
	var candidates := under_cap if not under_cap.is_empty() else pool
	if pot >= 83.0:
		var tier1: Array = []
		for club in candidates:
			if int(club.get("tier_rank", 99)) == 1:
				tier1.append(club)
		if not tier1.is_empty():
			candidates = tier1
	return rng.choice(candidates)


static func nationality_info(player: Dictionary, catalog: TeamCatalog = null,
		fallback_name := "", fallback_id := "") -> Dictionary:
	var name := str(player.get("nationality", "")).strip_edges()
	if name.is_empty():
		var cit = player.get("citizenship", [])
		if cit is Array and not (cit as Array).is_empty():
			name = str((cit as Array)[0]).strip_edges()
	var cid := str(player.get("nationality_id", player.get("country_id", ""))).strip_edges()
	if cid.is_empty():
		cid = fallback_id.strip_edges()
	if name.is_empty():
		name = fallback_name.strip_edges()
	if name.is_empty() and not cid.is_empty():
		name = _resolve_country_name(catalog, cid)
	var world := _world_countries()
	var iso2 := ""
	if cid.begins_with("iso:"):
		iso2 = cid.substr(4).to_lower()
	if iso2.is_empty() and not name.is_empty() and world.has(name):
		var w = world[name]
		if w is Dictionary:
			iso2 = str(w.get("iso2", "")).to_lower()
	if cid.is_empty() and not name.is_empty():
		if catalog != null:
			var idx := _country_index(catalog)
			if idx.has(name):
				cid = str((idx[name] as Dictionary).get("id", ""))
		if cid.is_empty() and not iso2.is_empty():
			cid = "iso:%s" % iso2
	return {
		"nationality": name,
		"nationality_id": cid,
		"nationality_iso2": iso2,
	}


static func _report_player_view(career: Career, catalog: TeamCatalog,
		player: Dictionary, rep: Dictionary) -> Dictionary:
	var est: Dictionary = rep.get("estimate", {})
	var role := str(player.get("career_role", player.get("role", "CM")))
	var group := str(CareerSearch.POSITION_GROUP.get(str(player.get("position", "")),
		CareerSquad.LINE_BY_ROLE.get(role, "MID")))
	if group == "ATT":
		group = "FWD"
	var ovr_min := int(est.get("ovr_min", int(roundf(float(player.get("overall", 50.0))))))
	var ovr_max := int(est.get("ovr_max", ovr_min))
	var pot_min := int(est.get("pot_min", int(roundf(float(player.get("pot", 70.0))))))
	var pot_max := int(est.get("pot_max", pot_min))
	var stat_strings := {}
	var raw_est_stats: Dictionary = est.get("stats", {})
	for key in PlayerStats.STAT_NAMES:
		var pair = raw_est_stats.get(key)
		if pair is Array and pair.size() >= 2:
			stat_strings[key] = "%d–%d" % [int(pair[0]), int(pair[1])]
		else:
			stat_strings[key] = "?"
	var status := str(rep.get("status", "available"))
	var poached_by := str(rep.get("poached_by_club_name", ""))
	var arch_id := str(player.get("archetype", "any"))
	var nat := nationality_info(player, catalog,
		str(rep.get("country_name", "")), str(rep.get("country_id", "")))
	return {
		"id": str(player.get("id", "")),
		"player_id": str(player.get("id", "")),
		"name": str(player.get("name", "")),
		"position": str(player.get("position", "")),
		"position_group": group,
		"role": role,
		"career_role": role,
		"age": int(player.get("age", 16)),
		"height": int(player.get("height", 176)),
		"foot": str(player.get("foot", "Right")),
		"citizenship": player.get("citizenship", []),
		"nationality": str(nat.get("nationality", "")),
		"nationality_id": str(nat.get("nationality_id", "")),
		"nationality_iso2": str(nat.get("nationality_iso2", "")),
		"photo": 0,
		"scouted": true,
		"overall": float(ovr_min + ovr_max) * 0.5,
		"ovr_text": "%d–%d" % [ovr_min, ovr_max] if ovr_min != ovr_max else str(ovr_min),
		"pot_text": "%d–%d" % [pot_min, pot_max] if pot_min != pot_max else str(pot_min),
		"stat_ranges": stat_strings,
		"archetype": arch_id,
		"archetype_label": str(CareerYouthGenerator.ARCHETYPE_LABELS.get(arch_id, arch_id.to_upper())),
		"scout_id": str(rep.get("scout_id", "")),
		"scout_name": str(rep.get("scout_name", "")),
		"found_at": str(rep.get("found_at", "")),
		"expires_at": str(rep.get("expires_at", "")),
		"months_observed": int(rep.get("months_observed", 1)),
		"status": status,
		"poached_by_club_id": str(rep.get("poached_by_club_id", "")),
		"poached_by_club_name": poached_by,
		"acknowledged": bool(rep.get("acknowledged", false)),
		"club_name": poached_by if status == "poached" else str(rep.get("country_name", "")),
	}


static func _country_index(catalog: TeamCatalog) -> Dictionary:
	var out := {}
	if catalog == null:
		return out
	for c in catalog.countries():
		if c is Dictionary:
			out[str(c.get("name", ""))] = c
	return out


static func _regions_view(_catalog: TeamCatalog, countries: Dictionary) -> Array:
	var world := _world_countries()
	var by_region := {}
	for cname in world:
		var wdata = world[cname]
		if not (wdata is Dictionary):
			continue
		var rid := str(wdata.get("region", ""))
		if rid.is_empty():
			continue
		var iso2 := str(wdata.get("iso2", "")).to_lower()
		var c: Dictionary = countries.get(str(cname), {})
		var cid := str(c.get("id", ""))
		if cid.is_empty():
			cid = ("iso:%s" % iso2) if not iso2.is_empty() else str(cname)
		var arr: Array = by_region.get(rid, [])
		arr.append({
			"id": cid,
			"iso2": iso2,
			"name": str(cname),
			"flag": str(cname),
			"has_network": false,
		})
		by_region[rid] = arr

	var out: Array = []
	for spec in CareerScouting.REGION_SPECS:
		var rid := str(spec.get("id", ""))
		var list: Array = by_region.get(rid, [])
		if list.is_empty():
			for cname in spec.get("countries", []):
				var c: Dictionary = countries.get(str(cname), {})
				if c.is_empty():
					continue
				list.append({
					"id": str(c.get("id", "")),
					"name": str(c.get("name", "")),
					"flag": str(c.get("name", "")),
					"has_network": false,
				})
		list.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
			return str(a.get("name", "")) < str(b.get("name", "")))
		out.append({
			"id": rid,
			"name": str(spec.get("name", "")),
			"x": int(spec.get("x", 50)),
			"y": int(spec.get("y", 50)),
			"countries": list,
		})
	return out


static func _shuffle(rng: CareerRng, items: Array) -> void:
	for i in range(items.size() - 1, 0, -1):
		var j := rng.randint(0, i)
		var tmp = items[i]
		items[i] = items[j]
		items[j] = tmp


static func _journal(career: Career, kind: String, payload: Dictionary) -> void:
	career.journal.append({
		"seq": career.journal.size() + 1,
		"type": kind,
		"payload": payload,
	})


static func _fail(msg: String, error_key := "", error_params: Dictionary = {}) -> Dictionary:
	return {
		"ok": false,
		"error": msg,
		"error_key": error_key,
		"error_params": error_params.duplicate(true),
	}
