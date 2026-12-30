class_name CareerJobs
extends RefCounted
# Manager career mobility: unsolicited & pre-window job offers, worldwide club
# applications (1-4 month review, 2-5 day quick rejection inside 6 months),
# voluntary resignation, Board Counter-Offer retention (TRUST >= 85, once per
# season), atomic club switching (same-league & cross-country mid-season sync),
# and full UNEMPLOYED lifecycle.

const MAX_APPLICATIONS := 3
const MAX_UNSOLICITED_PER_SEASON := 2
const OFFER_DEADLINE_DAYS := 14
const QUICK_REJECT_WINDOW_DAYS := 180
const RETENTION_TRUST_MIN := 85


static func ensure_initialized(career: Career) -> Dictionary:
	if career == null:
		return {}
	var store = career.data.get("jobs")
	if not (store is Dictionary):
		store = {
			"next_offer_id": 1,
			"next_app_id": 1,
			"last_unsolicited_month": career.date.substr(0, 7),
			"unsolicited_this_season": 0,
			"last_window_batch": "",
			"offers": [],
			"applications": [],
			"rejected_clubs": {},
		}
		career.data["jobs"] = store
	if not store.has("next_offer_id"):
		store["next_offer_id"] = 1
	if not store.has("next_app_id"):
		store["next_app_id"] = 1
	if not (store.get("offers") is Array):
		store["offers"] = []
	if not (store.get("applications") is Array):
		store["applications"] = []
	if not (store.get("rejected_clubs") is Dictionary):
		store["rejected_clubs"] = {}
	return store


static func is_unemployed(career: Career) -> bool:
	if career == null:
		return false
	return bool(career.data.get("unemployed", false)) or career.club_id.is_empty()


static func next_offer_window_date(iso_date: String) -> String:
	var d := iso_date.substr(0, 10)
	if d.length() < 10:
		return "2026-12-15"
	var year := int(d.substr(0, 4))
	var june := "%04d-06-01" % year
	var dec := "%04d-12-15" % year
	if d < june:
		return june
	if d < dec:
		return dec
	return "%04d-06-01" % (year + 1)


static func application_chance(career: Career, catalog: TeamCatalog,
		club_id: String) -> Dictionary:
	var auth := CareerBoard.authority(career, catalog)
	var employed := not is_unemployed(career)
	var trust_mod := clampi((CareerBoard.trust(career, catalog) - 70) / 5, -6, 6) if employed else 0
	var effective_auth := auth + trust_mod
	var prestige := CareerBoard.club_prestige(catalog, career, club_id)
	var diff := effective_auth - prestige
	var prob := 0.0
	if diff >= -3:
		prob = clampf(0.75 + float(diff + 3) * 0.02, 0.75, 0.95)
	elif diff >= -12:
		prob = 0.15 + float(diff + 12) / 8.0 * 0.45
	else:
		prob = clampf(0.05 + float(diff + 12) * 0.004, 0.0, 0.05)
	var chance_id := "unlikely"
	if prob >= 0.70:
		chance_id = "high"
	elif prob >= 0.40:
		chance_id = "moderate"
	elif prob >= 0.15:
		chance_id = "low"
	var label_key := "career.jobs.chance.%s" % chance_id
	return {
		"probability": prob,
		"label": UiText.t(label_key),
		"label_key": label_key,
		"prestige": prestige,
		"effective_auth": effective_auth,
	}


static func snapshot(career: Career, catalog: TeamCatalog) -> Dictionary:
	if career == null:
		return {}
	var store := ensure_initialized(career)
	var offers: Array = []
	for o in store["offers"]:
		if o is Dictionary:
			offers.append((o as Dictionary).duplicate(true))
	var apps: Array = []
	for a in store["applications"]:
		if a is Dictionary:
			apps.append((a as Dictionary).duplicate(true))
	return {
		"unemployed": is_unemployed(career),
		"offers": offers,
		"offers_count": offers.size(),
		"applications": apps,
		"applications_count": apps.size(),
		"max_applications": MAX_APPLICATIONS,
		"can_resign": not is_unemployed(career),
		"next_window_date": next_offer_window_date(career.date),
		"authority": CareerBoard.authority(career, catalog),
		"trust": CareerBoard.trust(career, catalog),
	}


static func find_offer(career: Career, offer_id: String) -> Dictionary:
	var store := ensure_initialized(career)
	for o in store["offers"]:
		if o is Dictionary and str(o.get("id", "")) == offer_id:
			return o
	return {}


static func submit_application(career: Career, catalog: TeamCatalog,
		club_id: String) -> Dictionary:
	if career == null or catalog == null:
		return {"ok": false, "error": "career is missing",
			"error_key": "career.err.career_missing", "error_params": {}}
	var cid := str(club_id)
	if not cid.is_valid_int():
		return {"ok": false, "error": "invalid club",
			"error_key": "career.jobs.err.invalid_club", "error_params": {}}
	if not is_unemployed(career) and cid == career.club_id:
		return {"ok": false, "error": "you already manage this club",
			"error_key": "career.jobs.err.already_manage", "error_params": {}}
	var store := ensure_initialized(career)
	var apps: Array = store["applications"]
	if apps.size() >= MAX_APPLICATIONS:
		return {"ok": false,
			"error": "maximum of %d active applications reached" % MAX_APPLICATIONS,
			"error_key": "career.jobs.err.max_applications",
			"error_params": {"max": MAX_APPLICATIONS}}
	for a in apps:
		if a is Dictionary and str(a.get("club_id", "")) == cid:
			return {"ok": false, "error": "application already pending for this club",
				"error_key": "career.jobs.err.app_pending", "error_params": {}}
	for o in store["offers"]:
		if o is Dictionary and str(o.get("club_id", "")) == cid:
			return {"ok": false, "error": "you already have an active offer from this club",
				"error_key": "career.jobs.err.offer_active", "error_params": {}}
	var club := catalog.career_club(int(cid))
	if club.is_empty():
		return {"ok": false, "error": "club not found",
			"error_key": "career.jobs.err.club_not_found", "error_params": {}}

	var rejected: Dictionary = store["rejected_clubs"]
	var prev_rej := str(rejected.get(cid, ""))
	var quick_reject := not prev_rej.is_empty() \
		and CareerSeason.days_between(prev_rej, career.date) < QUICK_REJECT_WINDOW_DAYS

	var seq := int(store.get("next_app_id", 1))
	store["next_app_id"] = seq + 1
	var rng := CareerRng.seeded("%d:job-app:%s:%s:%d" % [career.seed, cid, career.date, seq])
	var delay := rng.randint(2, 5) if quick_reject else rng.randint(30, 120)
	var reply_date := CareerSeason.add_days(career.date, delay)
	var prestige := CareerBoard.club_prestige(catalog, career, cid)
	var app := {
		"id": "app-%d" % seq,
		"club_id": cid,
		"club_name": str(club.get("name", cid)),
		"league_id": str(club.get("league_id", "")),
		"league_name": str(club.get("league_name", "")),
		"country_name": str(club.get("country_name", "")),
		"prestige": prestige,
		"submitted_at": career.date,
		"reply_date": reply_date,
		"quick_reject": quick_reject,
		"previous_rejection_date": prev_rej if quick_reject else "",
	}
	apps.append(app)
	return {"ok": true, "error": "", "error_key": "", "error_params": {}, "application": app}


static func withdraw_application(career: Career, app_id: String) -> Dictionary:
	if career == null:
		return {"ok": false, "error": "career is missing",
			"error_key": "career.err.career_missing", "error_params": {}}
	var store := ensure_initialized(career)
	var apps: Array = store["applications"]
	for i in range(apps.size()):
		if apps[i] is Dictionary and str(apps[i].get("id", "")) == app_id:
			apps.remove_at(i)
			return {"ok": true, "error": "", "error_key": "", "error_params": {}}
	return {"ok": false, "error": "application not found",
		"error_key": "career.jobs.err.app_not_found", "error_params": {}}


static func decline_offer(career: Career, offer_id: String) -> Dictionary:
	if career == null:
		return {"ok": false, "error": "career is missing",
			"error_key": "career.err.career_missing", "error_params": {}}
	var store := ensure_initialized(career)
	var offers: Array = store["offers"]
	for i in range(offers.size()):
		if offers[i] is Dictionary and str(offers[i].get("id", "")) == offer_id:
			var msg_id := str(offers[i].get("inbox_msg_id", ""))
			offers.remove_at(i)
			if not msg_id.is_empty():
				CareerInbox.resolve_external(career, msg_id, "decline",
					"DECLINE", "Job offer declined.",
					"career.jobs.choice.decline", {},
					"career.jobs.note.offer_declined", {})
			return {
				"ok": true,
				"error": "",
				"error_key": "",
				"error_params": {},
				"note": "OFFER DECLINED",
				"note_key": "career.jobs.note.offer_declined_short",
				"note_params": {},
			}
	return {"ok": false, "error": "offer not found",
		"error_key": "career.jobs.err.offer_not_found", "error_params": {}}


static func needs_retention_offer(career: Career) -> bool:
	if career == null or is_unemployed(career):
		return false
	var board = career.data.get("board")
	if not (board is Dictionary):
		return false
	if int(board.get("trust", 0)) < RETENTION_TRUST_MIN:
		return false
	return str(board.get("retention_offered_season", "")) != career.season_start


static func build_retention_offer(career: Career) -> Dictionary:
	if career == null or is_unemployed(career):
		return {}
	var board := CareerBoard.ensure_initialized(career)
	# Immediately lock for the rest of this season to prevent farming.
	board["retention_offered_season"] = career.season_start
	var cur_salary := maxi(CareerSummary.MIN_SALARY, int(career.data.get("manager_salary", 10_000)))
	var salary_bonus := CareerFinances._round_100(float(cur_salary) * 0.25)
	var fin := CareerFinances.ensure_initialized(career)
	var base_tb := maxi(int(fin.get("starting_transfer_budget", 0)), int(fin.get("transfer_budget", 0)))
	var budget_bonus := maxi(100_000, CareerFinances._round_1000(float(base_tb) * 0.15))
	return {
		"current_salary": cur_salary,
		"salary_bonus": salary_bonus,
		"new_salary": cur_salary + salary_bonus,
		"budget_bonus": budget_bonus,
		"new_transfer_budget": int(fin.get("transfer_budget", 0)) + budget_bonus,
	}


static func accept_retention(career: Career, retention: Dictionary,
		offer_id := "") -> Dictionary:
	if career == null or is_unemployed(career):
		return {"ok": false, "error": "cannot accept retention while unemployed",
			"error_key": "career.jobs.err.retention_unemployed", "error_params": {}}
	var sal_bonus := maxi(0, int(retention.get("salary_bonus", 0)))
	var bud_bonus := maxi(0, int(retention.get("budget_bonus", 0)))
	career.data["manager_salary"] = int(career.data.get("manager_salary", 0)) + sal_bonus
	if bud_bonus > 0:
		CareerFinances.grant_board_bonus(career, bud_bonus, {
			"label": "Board Counter-Offer Budget Bonus",
			"label_key": "career.finances.ledger.board_counter_offer_bonus",
		})
	if not offer_id.is_empty():
		var offer := find_offer(career, offer_id)
		var msg_id := str(offer.get("inbox_msg_id", ""))
		_remove_offer(career, offer_id)
		if not msg_id.is_empty():
			CareerInbox.resolve_external(career, msg_id, "decline",
				"STAYED AT CLUB", "Accepted board counter-offer to remain at the club.",
				"career.jobs.choice.stayed_at_club", {},
				"career.jobs.note.stayed_retention", {})
	return {
		"ok": true,
		"error": "",
		"error_key": "",
		"error_params": {},
		"note": "STAYED AT CLUB",
		"note_key": "career.jobs.choice.stayed_at_club",
		"note_params": {},
	}


static func enter_unemployed(career: Career, catalog: TeamCatalog,
		reason := "resigned") -> Dictionary:
	if career == null:
		return {"ok": false, "error": "career is missing",
			"error_key": "career.err.career_missing", "error_params": {}}
	var old_club_id := career.club_id
	var old_league_id := career.league_id
	var old_trust := CareerBoard.trust(career, catalog)
	var season_unfinished := not is_unemployed(career) and not CareerSeason.next_fixture(career).is_empty()

	if not is_unemployed(career):
		CareerSummary.on_club_exit(career, reason)

	var auth_penalty := 0
	if reason == "sacked":
		auth_penalty = -clampi(8 + maxi(0, (45 - old_trust) / 10), 8, 12)
	elif reason == "resigned" and season_unfinished:
		auth_penalty = -3
	if auth_penalty != 0:
		CareerBoard.adjust_authority(career, auth_penalty)

	career.data["unemployed"] = true
	career.data["last_club_id"] = old_club_id
	career.data["last_league_id"] = old_league_id
	career.data["club_id"] = ""
	career.data["club_name"] = ""
	career.data["league_id"] = ""
	career.data["league_name"] = ""
	career.data["player_ids"] = []
	career.data["lineup"] = []
	career.data["bench"] = []
	career.data["schedule"] = []
	career.data["results"] = {}
	career.data["competitions"] = []
	career.data["manager_salary"] = 0

	_clear_club_ephemeral_state(career)
	career.data.erase("finances")
	career.data.erase("board")
	career.data.erase("youth_scouting")
	career.data.erase("youth_academy")

	var store := ensure_initialized(career)
	var starter_offers: Array = []
	if reason == "sacked" and catalog != null:
		var auth := CareerBoard.authority(career, catalog)
		var rng := CareerRng.seeded("%d:sacked-offers:%s" % [career.seed, career.date])
		var cnt := rng.randint(2, 4)
		starter_offers = generate_offer_batch(career, catalog, cnt,
			maxi(15, auth - 12), maxi(25, auth), "sacked", "sacked:%s" % career.date)
		var old_name := CareerSummary._club_name(catalog, old_club_id)
		CareerInbox.post(career, {
			"tab": CareerInbox.TAB_EMAIL,
			"date": career.date,
			"sender": "Board of Directors",
			"sender_key": "career.inbox.sender.board",
			"sender_kind": "board",
			"subject": "Termination of manager contract at %s" % old_name,
			"subject_key": "career.jobs.email.sacked.subject",
			"subject_params": {"club": old_name},
			"body": "The Board of %s has decided to relieve you of your duties with immediate effect. You are now a free agent — review incoming job offers or apply to clubs in Browse Jobs." % old_name,
			"body_key": "career.jobs.email.sacked.body",
			"body_params": {"club": old_name},
			"category": "board.sacked",
			"source_key": "board.sacked:%s:%s" % [old_club_id, career.date],
			"stops_sim": true,
			"action": {
				"kind": "navigate",
				"label": "VIEW JOB OFFERS",
				"label_key": "career.inbox.action.view_job_offers",
				"route": {"tab": "office", "view": "jobs", "subtab": "offers"},
			},
		})
	return {
		"ok": true,
		"error": "",
		"unemployed": true,
		"reason": reason,
		"auth_penalty": auth_penalty,
		"offers_generated": starter_offers.size(),
	}


static func switch_club(career: Career, catalog: TeamCatalog, new_club_id: String,
		offer: Dictionary = {}) -> Dictionary:
	if career == null or catalog == null:
		return {"ok": false, "error": "career or catalog is missing",
			"error_key": "career.jobs.err.missing_context", "error_params": {},
			"note": "", "note_key": "", "note_params": {}}
	var cid := str(new_club_id)
	if not cid.is_valid_int():
		return {"ok": false, "error": "invalid target club",
			"error_key": "career.jobs.err.invalid_target", "error_params": {},
			"note": "", "note_key": "", "note_params": {}}
	var club := catalog.career_club(int(cid))
	if club.is_empty():
		return {"ok": false, "error": "target club not found",
			"error_key": "career.jobs.err.target_not_found", "error_params": {},
			"note": "", "note_key": "", "note_params": {}}

	var was_unemployed := is_unemployed(career)
	var base_league_id := str(club.get("league_id", ""))
	var new_country := str(club.get("country_name", ""))
	if new_country.is_empty() and not base_league_id.is_empty():
		var lg_info := catalog.league_by_id(base_league_id)
		new_country = str(catalog.country_by_id(int(lg_info.get("country_id", 0))).get("name", ""))
	var probe_sk := season_start_covering(base_league_id, career.date)
	var probe_year := CareerWorldLeagues.season_year_of(base_league_id, probe_sk)
	if not new_country.is_empty():
		CareerWorldLeagues.ensure_country_pyramid_current(career, catalog, new_country, probe_year)

	var same_league := not was_unemployed and career.league_club_ids.has(cid)
	var target_league_id := career.league_id if same_league \
		else CareerWorldLeagues.find_club_league(career, catalog, cid, base_league_id)
	var transferred_club_stats := {}

	# 1. Close old club stint & clear active club negotiations (keep club_deltas & generated_players).
	if not was_unemployed:
		CareerSummary.on_club_exit(career, "switched")
		if not same_league:
			CareerWorldLeagues.export_active_league(career, catalog)
	_clear_club_ephemeral_state(career)

	# 2. Switch club & synchronize league calendar if changing league/country or joining from UNEMPLOYED.
	if not same_league:
		var new_season_start := season_start_covering(target_league_id, career.date)
		var wl_all = career.data.get("world_leagues")
		var has_world_state := wl_all is Dictionary \
			and (wl_all as Dictionary).get(new_season_start) is Dictionary \
			and ((wl_all as Dictionary)[new_season_start] as Dictionary).get(target_league_id) is Dictionary
		var prev_day := CareerSeason.add_days(career.date, -1)
		var wl_state := CareerWorldLeagues.ensure_up_to(career, catalog,
			target_league_id, prev_day, true) if has_world_state else {}

		career.data["unemployed"] = false
		career.data["club_id"] = cid
		career.data["club_name"] = str(club.get("name", ""))
		career.data["league_id"] = target_league_id
		var _new_lg := catalog.league_by_id(target_league_id)
		career.data["league_name"] = str(_new_lg.get("name", club.get("league_name", "")))

		if has_world_state and not wl_state.is_empty():
			var league_ids: Array = (wl_state.get("league_club_ids", []) as Array).duplicate()
			if not league_ids.has(cid):
				league_ids.append(cid)
			league_ids.sort()
			career.data["league_club_ids"] = league_ids
			career.data["season_start"] = new_season_start

			var transferred_schedule: Array = (wl_state.get("schedule", []) as Array).duplicate(true)
			var transferred_stages: Dictionary = (wl_state.get("stages_generated", {}) as Dictionary).duplicate(true)
			var transferred_results: Dictionary = (wl_state.get("results", {}) as Dictionary).duplicate(true)
			var transferred_events: Dictionary = (wl_state.get("match_events", {}) as Dictionary).duplicate(true)
			var transferred_pstats: Dictionary = (wl_state.get("player_stats", {}) as Dictionary).duplicate(true)

			# Build domestic cups/super cups on top of the transferred league schedule.
			var built := CareerCompetitions.build_season(catalog, target_league_id, league_ids,
				new_season_start, {}, {}, cid, career.seed)
			var merged_schedule := transferred_schedule
			for f in built.get("schedule", []):
				if f is Dictionary and str((f as Dictionary).get("competition", target_league_id)) != target_league_id:
					merged_schedule.append(f)
			merged_schedule.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
				var da := str(a.get("date", ""))
				var db := str(b.get("date", ""))
				if da != db:
					return da < db
				return str(a.get("id", "")) < str(b.get("id", "")))
			career.data["schedule"] = merged_schedule
			career.data["stages_generated"] = transferred_stages
			career.data["competitions"] = built.get("competitions", [])
			career.data["results"] = transferred_results
			career.data["match_events"] = transferred_events
			career.data["schedule_version"] = CareerFactory.SCHEDULE_VERSION

			# Split player_stats: new club's players go to player_state after step 3,
			# remaining clubs go to competition_player_stats[target_league_id].
			var other_stats := {}
			for pid in transferred_pstats:
				var rec = transferred_pstats[pid]
				if not (rec is Dictionary):
					continue
				if str((rec as Dictionary).get("club_id", "")) == cid:
					transferred_club_stats[str(pid)] = (rec as Dictionary).duplicate(true)
				else:
					other_stats[str(pid)] = (rec as Dictionary).duplicate(true)
			career.data["competition_player_stats"] = {target_league_id: other_stats}

			# Remove now-active league from world_leagues so it isn't duplicated.
			var season_map: Dictionary = (wl_all as Dictionary)[new_season_start]
			season_map.erase(target_league_id)
			if season_map.is_empty():
				(wl_all as Dictionary).erase(new_season_start)

			# Catch-up simulate only unplayed cup/supercup fixtures before career.date.
			_catchup_simulate_before(career, catalog, career.date)
		else:
			var league_ids := CareerWorldLeagues.league_roster(career, catalog, target_league_id)
			if not league_ids.has(cid):
				league_ids.append(cid)
			league_ids.sort()
			career.data["league_club_ids"] = league_ids
			career.data["season_start"] = new_season_start
			var built := CareerCompetitions.build_season(catalog, target_league_id, league_ids,
				new_season_start, {}, {}, cid, career.seed)
			career.data["schedule"] = built.get("schedule", [])
			career.data["stages_generated"] = built.get("stages_generated", {})
			career.data["competitions"] = built.get("competitions", [])
			career.data["results"] = {}
			career.data["match_events"] = {}
			career.data["competition_player_stats"] = {}
			career.data["schedule_version"] = CareerFactory.SCHEDULE_VERSION
			_catchup_simulate_before(career, catalog, career.date)
	else:
		career.data["unemployed"] = false
		career.data["club_id"] = cid
		career.data["club_name"] = str(club.get("name", ""))
		var _cur_lg := catalog.league_by_id(str(career.data.get("league_id", "")))
		if not _cur_lg.is_empty():
			career.data["league_name"] = str(_cur_lg.get("name", club.get("league_name", "")))

	# 3. Rebuild squad for the new club from effective world roster (respects club_deltas!).
	var roster := CareerSquad.roster(catalog, career, int(cid), false)
	var player_ids: Array = []
	for p in roster:
		player_ids.append(str(p.get("id", "")))
	career.data["player_ids"] = player_ids
	career.data["lineup"] = []
	career.data["bench"] = []
	career.data["role_assignments"] = {}
	career.data["player_contracts"] = {}
	career.data["player_values"] = {}
	career.data["player_ages"] = {}
	career.data["shirt_numbers"] = {}
	career.data["player_state"] = {}
	if not transferred_club_stats.is_empty():
		CareerCondition.ensure_player_states(career, player_ids)
		for pid in transferred_club_stats:
			var src: Dictionary = transferred_club_stats[pid]
			var st: Dictionary = CareerCondition._player_state(career, pid)
			var comp_blk := CareerCondition.competition_stats(st, target_league_id)
			for sk in CareerCondition.STAT_KEYS:
				var val := int(src.get(sk, 0))
				st["stats"][sk] = val
				comp_blk[sk] = val
	career.data.erase("finances")
	career.data["balance"] = null
	CareerSquad.ensure_finances(career, roster)

	# 4. Fresh club subsystems.
	CareerFinances.init_for_club(career, catalog, roster)
	if int(offer.get("transfer_budget", 0)) > 0:
		var fin: Dictionary = career.data["finances"]
		fin["transfer_budget"] = int(offer["transfer_budget"])
		fin["starting_transfer_budget"] = int(offer["transfer_budget"])
		career.balance = int(fin["transfer_budget"])
	CareerYouthScouting.reset_for_club(career, catalog)
	CareerYouthAcademy.reset_for_club(career, catalog)

	var rem_ratio := _remaining_season_ratio(career)
	CareerBoard.init_for_club(career, catalog, rem_ratio)

	# 5. Update manager salary, open new CareerSummary stint, clear active offers/applications.
	var offer_salary := int(offer.get("salary", -1))
	CareerSummary.on_club_join(career, catalog, cid, offer_salary)

	var club_name := str(club.get("name", cid))
	var store := ensure_initialized(career)
	var accepted_id := str(offer.get("id", ""))
	for o in store["offers"]:
		if not (o is Dictionary):
			continue
		var oid := str(o.get("id", ""))
		var msg_id := str(o.get("inbox_msg_id", ""))
		if not msg_id.is_empty():
			if oid == accepted_id:
				CareerInbox.resolve_external(career, msg_id, "accept",
					"ACCEPT OFFER", "Joined %s." % club_name,
					"career.jobs.choice.accept", {},
					"career.jobs.note.joined_club", {"club": club_name})
			else:
				CareerInbox.resolve_external(career, msg_id, "decline",
					"SUPERSEDED", "Accepted another managerial post.",
					"career.jobs.choice.superseded", {},
					"career.jobs.note.superseded", {})
	store["offers"] = []
	store["applications"] = []
	store["unsolicited_this_season"] = 0
	store["last_unsolicited_month"] = career.date.substr(0, 7)

	career.incoming_market_date = career.date
	career.data["last_tick_date"] = career.date

	CareerInbox.post(career, {
		"tab": CareerInbox.TAB_EMAIL,
		"date": career.date,
		"sender": "%s Board" % club_name,
		"sender_key": "career.inbox.sender.club_board",
		"sender_params": {"club": club_name},
		"sender_kind": "board",
		"sender_club_id": cid,
		"subject": "Welcome to %s" % club_name,
		"subject_key": "career.jobs.email.welcome.subject",
		"subject_params": {"club": club_name},
		"body": "Welcome to %s! The Board has set your objectives and transfer budgets for the remainder of the season. Best of luck on the touchline." % club_name,
		"body_key": "career.jobs.email.welcome.body",
		"body_params": {"club": club_name},
		"category": "board.welcome",
		"source_key": "board.welcome:%s:%s" % [cid, career.date],
		"stops_sim": false,
		"action": {
			"kind": "navigate",
			"label": "VIEW EXPECTATIONS",
			"label_key": "career.inbox.action.view_expectations",
			"route": {"tab": "office", "view": "board", "subtab": ""},
		},
	})
	return {
		"ok": true,
		"error": "",
		"error_key": "",
		"error_params": {},
		"switched_club": true,
		"club_id": cid,
		"club_name": club_name,
		"note": "JOINED %s" % club_name.to_upper(),
		"note_key": "career.jobs.note.joined_club_upper",
		"note_params": {"club": club_name},
	}


static func switch_club_async(tree: SceneTree, career: Career, catalog: TeamCatalog,
		new_club_id: String, offer: Dictionary = {},
		budget_ms := 5.0, force_slice := false) -> Dictionary:
	if tree == null or budget_ms <= 0.0 \
			or (not force_slice and DisplayServer.get_name() == "headless"):
		return switch_club(career, catalog, new_club_id, offer)
	if career == null or catalog == null:
		return {"ok": false, "error": "career or catalog is missing",
			"error_key": "career.jobs.err.missing_context", "error_params": {},
			"note": "", "note_key": "", "note_params": {}}
	var cid := str(new_club_id)
	if not cid.is_valid_int():
		return {"ok": false, "error": "invalid target club",
			"error_key": "career.jobs.err.invalid_target", "error_params": {},
			"note": "", "note_key": "", "note_params": {}}
	var club := catalog.career_club(int(cid))
	if club.is_empty():
		return {"ok": false, "error": "target club not found",
			"error_key": "career.jobs.err.target_not_found", "error_params": {},
			"note": "", "note_key": "", "note_params": {}}

	var budget_usec := int(budget_ms * 1000.0)
	var slice_start := Time.get_ticks_usec()

	var was_unemployed := is_unemployed(career)
	var base_league_id := str(club.get("league_id", ""))
	var new_country := str(club.get("country_name", ""))
	if new_country.is_empty() and not base_league_id.is_empty():
		var lg_info := catalog.league_by_id(base_league_id)
		new_country = str(catalog.country_by_id(int(lg_info.get("country_id", 0))).get("name", ""))
	var probe_sk := season_start_covering(base_league_id, career.date)
	var probe_year := CareerWorldLeagues.season_year_of(base_league_id, probe_sk)
	if not new_country.is_empty():
		CareerWorldLeagues.ensure_country_pyramid_current(career, catalog, new_country, probe_year)

	var same_league := not was_unemployed and career.league_club_ids.has(cid)
	var target_league_id := career.league_id if same_league \
		else CareerWorldLeagues.find_club_league(career, catalog, cid, base_league_id)
	var transferred_club_stats := {}

	if not was_unemployed:
		CareerSummary.on_club_exit(career, "switched")
		if not same_league:
			CareerWorldLeagues.export_active_league(career, catalog)
	_clear_club_ephemeral_state(career)
	if force_slice or Time.get_ticks_usec() - slice_start >= budget_usec:
		await tree.process_frame
		slice_start = Time.get_ticks_usec()

	if not same_league:
		var new_season_start := season_start_covering(target_league_id, career.date)
		var wl_all = career.data.get("world_leagues")
		var has_world_state := wl_all is Dictionary \
			and (wl_all as Dictionary).get(new_season_start) is Dictionary \
			and ((wl_all as Dictionary)[new_season_start] as Dictionary).get(target_league_id) is Dictionary
		var prev_day := CareerSeason.add_days(career.date, -1)
		var wl_state := await CareerWorldLeagues.ensure_up_to_async(tree, career, catalog,
			target_league_id, prev_day, true, budget_ms, Callable(), force_slice) if has_world_state else {}

		career.data["unemployed"] = false
		career.data["club_id"] = cid
		career.data["club_name"] = str(club.get("name", ""))
		career.data["league_id"] = target_league_id
		var _new_lg := catalog.league_by_id(target_league_id)
		career.data["league_name"] = str(_new_lg.get("name", club.get("league_name", "")))

		if has_world_state and not wl_state.is_empty():
			var league_ids: Array = (wl_state.get("league_club_ids", []) as Array).duplicate()
			if not league_ids.has(cid):
				league_ids.append(cid)
			league_ids.sort()
			career.data["league_club_ids"] = league_ids
			career.data["season_start"] = new_season_start

			var transferred_schedule: Array = (wl_state.get("schedule", []) as Array).duplicate(true)
			var transferred_stages: Dictionary = (wl_state.get("stages_generated", {}) as Dictionary).duplicate(true)
			var transferred_results: Dictionary = (wl_state.get("results", {}) as Dictionary).duplicate(true)
			var transferred_events: Dictionary = (wl_state.get("match_events", {}) as Dictionary).duplicate(true)
			var transferred_pstats: Dictionary = (wl_state.get("player_stats", {}) as Dictionary).duplicate(true)

			var built := CareerCompetitions.build_season(catalog, target_league_id, league_ids,
				new_season_start, {}, {}, cid, career.seed)
			var merged_schedule := transferred_schedule
			for f in built.get("schedule", []):
				if f is Dictionary and str((f as Dictionary).get("competition", target_league_id)) != target_league_id:
					merged_schedule.append(f)
			merged_schedule.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
				var da := str(a.get("date", ""))
				var db := str(b.get("date", ""))
				if da != db:
					return da < db
				return str(a.get("id", "")) < str(b.get("id", "")))
			career.data["schedule"] = merged_schedule
			career.data["stages_generated"] = transferred_stages
			career.data["competitions"] = built.get("competitions", [])
			career.data["results"] = transferred_results
			career.data["match_events"] = transferred_events
			career.data["schedule_version"] = CareerFactory.SCHEDULE_VERSION

			var other_stats := {}
			for pid in transferred_pstats:
				var rec = transferred_pstats[pid]
				if not (rec is Dictionary):
					continue
				if str((rec as Dictionary).get("club_id", "")) == cid:
					transferred_club_stats[str(pid)] = (rec as Dictionary).duplicate(true)
				else:
					other_stats[str(pid)] = (rec as Dictionary).duplicate(true)
			career.data["competition_player_stats"] = {target_league_id: other_stats}

			var season_map: Dictionary = (wl_all as Dictionary)[new_season_start]
			season_map.erase(target_league_id)
			if season_map.is_empty():
				(wl_all as Dictionary).erase(new_season_start)

			await _catchup_simulate_before_async(tree, career, catalog, career.date,
				budget_ms, force_slice)
		else:
			var league_ids := CareerWorldLeagues.league_roster(career, catalog, target_league_id)
			if not league_ids.has(cid):
				league_ids.append(cid)
			league_ids.sort()
			career.data["league_club_ids"] = league_ids
			career.data["season_start"] = new_season_start
			var built := CareerCompetitions.build_season(catalog, target_league_id, league_ids,
				new_season_start, {}, {}, cid, career.seed)
			career.data["schedule"] = built.get("schedule", [])
			career.data["stages_generated"] = built.get("stages_generated", {})
			career.data["competitions"] = built.get("competitions", [])
			career.data["results"] = {}
			career.data["match_events"] = {}
			career.data["competition_player_stats"] = {}
			career.data["schedule_version"] = CareerFactory.SCHEDULE_VERSION
			await _catchup_simulate_before_async(tree, career, catalog, career.date,
				budget_ms, force_slice)
	else:
		career.data["unemployed"] = false
		career.data["club_id"] = cid
		career.data["club_name"] = str(club.get("name", ""))
		var _cur_lg := catalog.league_by_id(str(career.data.get("league_id", "")))
		if not _cur_lg.is_empty():
			career.data["league_name"] = str(_cur_lg.get("name", club.get("league_name", "")))

	slice_start = Time.get_ticks_usec()
	var roster := CareerSquad.roster(catalog, career, int(cid), false)
	var player_ids: Array = []
	for p in roster:
		player_ids.append(str(p.get("id", "")))
	career.data["player_ids"] = player_ids
	career.data["lineup"] = []
	career.data["bench"] = []
	career.data["role_assignments"] = {}
	career.data["player_contracts"] = {}
	career.data["player_values"] = {}
	career.data["player_ages"] = {}
	career.data["shirt_numbers"] = {}
	career.data["player_state"] = {}
	if not transferred_club_stats.is_empty():
		CareerCondition.ensure_player_states(career, player_ids)
		for pid in transferred_club_stats:
			var src: Dictionary = transferred_club_stats[pid]
			var st: Dictionary = CareerCondition._player_state(career, pid)
			var comp_blk := CareerCondition.competition_stats(st, target_league_id)
			for sk in CareerCondition.STAT_KEYS:
				var val := int(src.get(sk, 0))
				st["stats"][sk] = val
				comp_blk[sk] = val
	career.data.erase("finances")
	career.data["balance"] = null
	CareerSquad.ensure_finances(career, roster)
	if force_slice or Time.get_ticks_usec() - slice_start >= budget_usec:
		await tree.process_frame

	CareerFinances.init_for_club(career, catalog, roster)
	if int(offer.get("transfer_budget", 0)) > 0:
		var fin: Dictionary = career.data["finances"]
		fin["transfer_budget"] = int(offer["transfer_budget"])
		fin["starting_transfer_budget"] = int(offer["transfer_budget"])
		career.balance = int(fin["transfer_budget"])
	CareerYouthScouting.reset_for_club(career, catalog)
	CareerYouthAcademy.reset_for_club(career, catalog)

	var rem_ratio := _remaining_season_ratio(career)
	CareerBoard.init_for_club(career, catalog, rem_ratio)

	var offer_salary := int(offer.get("salary", -1))
	CareerSummary.on_club_join(career, catalog, cid, offer_salary)

	var club_name := str(club.get("name", cid))
	var store := ensure_initialized(career)
	var accepted_id := str(offer.get("id", ""))
	for o in store["offers"]:
		if not (o is Dictionary):
			continue
		var oid := str(o.get("id", ""))
		var msg_id := str(o.get("inbox_msg_id", ""))
		if not msg_id.is_empty():
			if oid == accepted_id:
				CareerInbox.resolve_external(career, msg_id, "accept",
					"ACCEPT OFFER", "Joined %s." % club_name,
					"career.jobs.choice.accept", {},
					"career.jobs.note.joined_club", {"club": club_name})
			else:
				CareerInbox.resolve_external(career, msg_id, "decline",
					"SUPERSEDED", "Accepted another managerial post.",
					"career.jobs.choice.superseded", {},
					"career.jobs.note.superseded", {})
	store["offers"] = []
	store["applications"] = []
	store["unsolicited_this_season"] = 0
	store["last_unsolicited_month"] = career.date.substr(0, 7)

	career.incoming_market_date = career.date
	career.data["last_tick_date"] = career.date

	CareerInbox.post(career, {
		"tab": CareerInbox.TAB_EMAIL,
		"date": career.date,
		"sender": "%s Board" % club_name,
		"sender_key": "career.inbox.sender.club_board",
		"sender_params": {"club": club_name},
		"sender_kind": "board",
		"sender_club_id": cid,
		"subject": "Welcome to %s" % club_name,
		"subject_key": "career.jobs.email.welcome.subject",
		"subject_params": {"club": club_name},
		"body": "Welcome to %s! The Board has set your objectives and transfer budgets for the remainder of the season. Best of luck on the touchline." % club_name,
		"body_key": "career.jobs.email.welcome.body",
		"body_params": {"club": club_name},
		"category": "board.welcome",
		"source_key": "board.welcome:%s:%s" % [cid, career.date],
		"stops_sim": false,
		"action": {
			"kind": "navigate",
			"label": "VIEW EXPECTATIONS",
			"label_key": "career.inbox.action.view_expectations",
			"route": {"tab": "office", "view": "board", "subtab": ""},
		},
	})
	return {
		"ok": true,
		"error": "",
		"error_key": "",
		"error_params": {},
		"switched_club": true,
		"club_id": cid,
		"club_name": club_name,
		"note": "JOINED %s" % club_name.to_upper(),
		"note_key": "career.jobs.note.joined_club_upper",
		"note_params": {"club": club_name},
	}


static func process_due(career: Career, catalog: TeamCatalog,
		reference_date := "") -> Array:
	if career == null or catalog == null:
		return []
	var ref := str(reference_date).substr(0, 10) if not str(reference_date).is_empty() else career.date
	if ref.length() < 10:
		return []
	var store := ensure_initialized(career)
	var events: Array = []

	# 1. Remove expired offers.
	var active_offers: Array = []
	for o in store["offers"]:
		if not (o is Dictionary):
			continue
		var exp := str(o.get("expires_at", ""))
		if not exp.is_empty() and ref > exp:
			continue
		active_offers.append(o)
	store["offers"] = active_offers

	# 2. Process due applications (1-4 months normal, 2-5 days quick_reject).
	var remaining_apps: Array = []
	for app in store["applications"]:
		if not (app is Dictionary):
			continue
		if ref < str(app.get("reply_date", "9999-12-31")):
			remaining_apps.append(app)
			continue
		_resolve_application(career, catalog, store, app, ref, events)
	store["applications"] = remaining_apps

	# 3. Branch: UNEMPLOYED pre-window batches (June 1 & Dec 15) vs Employed unsolicited offers.
	if is_unemployed(career):
		_process_unemployed_windows(career, catalog, store, ref, events)
	else:
		_process_unsolicited_offers(career, catalog, store, ref, events)

	return events


static func generate_offer_batch(career: Career, catalog: TeamCatalog,
		count: int, min_prestige: int, max_prestige: int, source: String,
		salt: String) -> Array:
	if career == null or catalog == null or count <= 0:
		return []
	var store := ensure_initialized(career)
	var existing_ids := {}
	if not career.club_id.is_empty():
		existing_ids[career.club_id] = true
	for o in store["offers"]:
		if o is Dictionary:
			existing_ids[str(o.get("club_id", ""))] = true
	for a in store["applications"]:
		if a is Dictionary:
			existing_ids[str(a.get("club_id", ""))] = true

	var ref_club_id := career.club_id if not career.club_id.is_empty() \
		else str(career.data.get("last_club_id", ""))
	var ref_country := ""
	if ref_club_id.is_valid_int():
		ref_country = str(catalog.career_club(int(ref_club_id)).get("country_name", ""))

	var all_clubs := catalog.career_clubs()
	if all_clubs.is_empty():
		return []
	var rng := CareerRng.seeded("%d:job-batch:%s" % [career.seed, salt])

	# Sample a deterministic pool of candidates (both local/regional & global) for fast prestige evaluation.
	var local_pool: Array = []
	var world_pool: Array = []
	for c in all_clubs:
		if not (c is Dictionary):
			continue
		var cid := str(c.get("id", ""))
		if cid.is_empty() or existing_ids.has(cid):
			continue
		if not ref_country.is_empty() and str(c.get("country_name", "")) == ref_country:
			local_pool.append(c)
		else:
			world_pool.append(c)

	var picked_local := _pick_candidates_in_range(career, catalog, local_pool,
		(count + 1) / 2, min_prestige, max_prestige, rng)
	var picked_world := _pick_candidates_in_range(career, catalog, world_pool,
		count - picked_local.size(), min_prestige, max_prestige, rng)
	var chosen: Array = []
	chosen.append_array(picked_local)
	chosen.append_array(picked_world)
	if chosen.size() < count:
		var used_now := {}
		for ch in chosen:
			used_now[str(ch["club_id"])] = true
		var extra := _pick_candidates_in_range(career, catalog, world_pool,
			count - chosen.size(), maxi(15, min_prestige - 15), mini(98, max_prestige + 10),
			rng, used_now)
		chosen.append_array(extra)

	var auth := CareerBoard.authority(career, catalog)
	var created: Array = []
	for item in chosen:
		var offer := _append_offer(career, catalog, store, item["club"],
			int(item["prestige"]), auth, source, "")
		created.append(offer)
	return created


# --- Inbox choices handler & validator ("jobs.offer") ----------------------

static func validate_offer_choice(career: Career, _catalog: TeamCatalog,
		payload: Dictionary, options: Array) -> Array:
	var oid := str(payload.get("offer_id", ""))
	var active := not find_offer(career, oid).is_empty()
	var out: Array = []
	for opt in options:
		if not (opt is Dictionary):
			continue
		var copy: Dictionary = (opt as Dictionary).duplicate()
		if str(copy.get("id", "")) == "accept" and not active:
			copy["enabled"] = false
			copy["reason"] = "OFFER EXPIRED"
			copy["reason_key"] = "career.jobs.reason.offer_expired"
			copy["reason_params"] = {}
		out.append(copy)
	return out


static func handle_offer_choice(career: Career, catalog: TeamCatalog,
		payload: Dictionary, option_id: String) -> Dictionary:
	var oid := str(payload.get("offer_id", ""))
	if option_id == "decline":
		_remove_offer(career, oid)
		return {
			"ok": true,
			"error": "",
			"error_key": "",
			"error_params": {},
			"note": "OFFER DECLINED",
			"note_key": "career.jobs.note.offer_declined_short",
			"note_params": {},
		}
	if option_id == "__expired__":
		_remove_offer(career, oid)
		return {
			"ok": true,
			"error": "",
			"error_key": "",
			"error_params": {},
			"note": "OFFER EXPIRED",
			"note_key": "career.jobs.reason.offer_expired",
			"note_params": {},
		}
	if option_id == "accept":
		var offer := find_offer(career, oid)
		if offer.is_empty():
			return {
				"ok": false,
				"error": "offer expired",
				"error_key": "career.jobs.err.offer_expired",
				"error_params": {},
				"note": "",
				"note_key": "",
				"note_params": {},
			}
		if needs_retention_offer(career):
			var ret := build_retention_offer(career)
			return {
				"ok": true,
				"error": "",
				"error_key": "",
				"error_params": {},
				"needs_retention_confirm": true,
				"retention": ret,
				"offer_id": oid,
				"club_id": str(offer.get("club_id", "")),
				"club_name": str(offer.get("club_name", "")),
				"note": "",
				"note_key": "",
				"note_params": {},
			}
		return switch_club(career, catalog, str(offer.get("club_id", "")), offer)
	return {
		"ok": false,
		"error": "unknown option",
		"error_key": "career.inbox.err.unknown_option",
		"error_params": {},
		"note": "",
		"note_key": "",
		"note_params": {},
	}


# --- internal helpers ------------------------------------------------------

static func _resolve_application(career: Career, catalog: TeamCatalog,
		store: Dictionary, app: Dictionary, ref: String, events: Array) -> void:
	var cid := str(app.get("club_id", ""))
	var club_name := str(app.get("club_name", cid))
	if bool(app.get("quick_reject", false)):
		var prev_date := str(app.get("previous_rejection_date", ref))
		CareerInbox.post(career, {
			"tab": CareerInbox.TAB_EMAIL,
			"date": ref,
			"sender": "%s Board" % club_name,
			"sender_key": "career.inbox.sender.club_board",
			"sender_params": {"club": club_name},
			"sender_kind": "board",
			"sender_club_id": cid,
			"subject": "Application update: %s" % club_name,
			"subject_key": "career.jobs.email.app_update.subject",
			"subject_params": {"club": club_name},
			"body": "We reviewed your candidacy recently on %s and our board's position has not changed. Please consider applying again later." % prev_date,
			"body_key": "career.jobs.email.app_quick_reject.body",
			"body_params": {"date": CareerInbox._date_token(prev_date)},
			"category": "jobs.application_rejected",
			"source_key": "jobs.app_qrej:%s:%s" % [str(app.get("id", "")), ref],
			"stops_sim": false,
		})
		events.append({
			"type": "jobs.application_rejected",
			"club_id": cid,
			"club_name": club_name,
			"message": "Application declined by %s." % club_name,
			"message_key": "career.advance.jobs_app_rejected",
			"message_params": {"club": club_name},
		})
		return

	var chance := application_chance(career, catalog, cid)
	var prob := float(chance["probability"])
	var rng := CareerRng.seeded("%d:job-eval:%s:%s" % [career.seed, str(app.get("id", "")), ref])
	if rng.next_float() < prob:
		var club := catalog.career_club(int(cid))
		var auth := CareerBoard.authority(career, catalog)
		var offer := _append_offer(career, catalog, store, club,
			int(chance["prestige"]), auth, "application", "")
		var msg := _post_offer_email(career, offer, "jobs.application_approved",
			"Job offer from %s" % club_name,
			"Following your application, the Board of %s is pleased to offer you the position of First Team Manager on %s with a transfer budget of %s." % [
				club_name, UiText.format_money(int(offer["salary"]), true),
				UiText.format_money(int(offer["transfer_budget"])),
			], ref,
			"career.jobs.email.app_approved.subject", {"club": club_name},
			"career.jobs.email.app_approved.body", {
				"club": club_name,
				"salary": {"_money": int(offer["salary"]), "_pw": true},
				"budget": {"_money": int(offer["transfer_budget"])},
			})
		offer["inbox_msg_id"] = str(msg.get("id", ""))
		events.append({
			"type": "jobs.application_approved",
			"club_id": cid,
			"club_name": club_name,
			"offer_id": offer["id"],
			"message": "Job offer received from %s." % club_name,
			"message_key": "career.advance.jobs_offer",
			"message_params": {"club": club_name},
		})
	else:
		var rejected: Dictionary = store["rejected_clubs"]
		rejected[cid] = ref
		CareerInbox.post(career, {
			"tab": CareerInbox.TAB_EMAIL,
			"date": ref,
			"sender": "%s Board" % club_name,
			"sender_key": "career.inbox.sender.club_board",
			"sender_params": {"club": club_name},
			"sender_kind": "board",
			"sender_club_id": cid,
			"subject": "Application declined: %s" % club_name,
			"subject_key": "career.jobs.email.app_declined.subject",
			"subject_params": {"club": club_name},
			"body": "Thank you for your interest in managing %s. After reviewing your profile and current standing, the Board has decided to pursue other candidates at this time." % club_name,
			"body_key": "career.jobs.email.app_declined.body",
			"body_params": {"club": club_name},
			"category": "jobs.application_rejected",
			"source_key": "jobs.app_rej:%s:%s" % [str(app.get("id", "")), ref],
			"stops_sim": true,
		})
		events.append({
			"type": "jobs.application_rejected",
			"club_id": cid,
			"club_name": club_name,
			"message": "Application declined by %s." % club_name,
			"message_key": "career.advance.jobs_app_rejected",
			"message_params": {"club": club_name},
		})


static func _process_unemployed_windows(career: Career, catalog: TeamCatalog,
		store: Dictionary, ref: String, events: Array) -> void:
	var year := int(ref.substr(0, 4))
	var june_date := "%04d-06-01" % year
	var dec_date := "%04d-12-15" % year
	var batch_key := ""
	if ref >= dec_date:
		batch_key = "%04d-12" % year
	elif ref >= june_date and ref < "%04d-07-15" % year:
		batch_key = "%04d-06" % year
	if batch_key.is_empty() or str(store.get("last_window_batch", "")) == batch_key:
		return
	store["last_window_batch"] = batch_key
	var auth := CareerBoard.authority(career, catalog)
	var rng := CareerRng.seeded("%d:window-batch:%s" % [career.seed, batch_key])
	var cnt := rng.randint(3, 5)
	var created := generate_offer_batch(career, catalog, cnt,
		maxi(15, auth - 15), mini(98, auth + 4), "window", batch_key)
	if created.is_empty():
		return
	CareerInbox.post(career, {
		"tab": CareerInbox.TAB_EMAIL,
		"date": ref,
		"sender": "Football Agents Network",
		"sender_key": "career.inbox.sender.agents_network",
		"sender_kind": "agent",
		"subject": "New managerial vacancies ahead of the transfer window",
		"subject_key": "career.jobs.email.window_offers.subject",
		"body": "%d clubs have approached your representative with formal managerial offers ahead of the upcoming transfer window. Open Browse Jobs to compare offers and return to management." % created.size(),
		"body_key": "career.jobs.email.window_offers.body",
		"body_params": {
			"clubs": {
				"_plural": "career.jobs.email.window_offers.clubs",
				"_count": created.size(),
			},
		},
		"category": "jobs.window_offers",
		"source_key": "jobs.window_offers:%s" % batch_key,
		"stops_sim": true,
		"action": {
			"kind": "navigate",
			"label": "BROWSE OFFERS",
			"label_key": "career.inbox.action.browse_offers",
			"route": {"tab": "office", "view": "jobs", "subtab": "offers"},
		},
	})
	events.append({
		"type": "jobs.window_offers",
		"count": created.size(),
		"message": "%d new managerial offers available." % created.size(),
		"message_key": "career.advance.jobs_window_offers",
		"message_params": {
			"offers": {"_plural": "career.advance.jobs_window_offers.offers", "_count": created.size()},
		},
	})


static func _process_unsolicited_offers(career: Career, catalog: TeamCatalog,
		store: Dictionary, ref: String, events: Array) -> void:
	var ref_month := ref.substr(0, 7)
	if ref_month <= str(store.get("last_unsolicited_month", "")):
		return
	store["last_unsolicited_month"] = ref_month
	if int(store.get("unsolicited_this_season", 0)) >= MAX_UNSOLICITED_PER_SEASON:
		return
	var trust_val := CareerBoard.trust(career, catalog)
	var auth := CareerBoard.authority(career, catalog)
	var own_prestige := CareerBoard.club_prestige(catalog, career, career.club_id)
	var qualified := trust_val >= 72 or auth >= own_prestige + 5
	if not qualified:
		return
	var month_num := int(ref.substr(5, 2))
	var chance := 0.55 if month_num in [5, 6, 11, 12] else 0.25
	var rng := CareerRng.seeded("%d:unsolicited:%s" % [career.seed, ref_month])
	if rng.next_float() >= chance:
		return
	var batch := generate_offer_batch(career, catalog, 1,
		own_prestige, mini(98, maxi(own_prestige + 4, auth + 10)),
		"unsolicited", "uns:%s" % ref_month)
	if batch.is_empty():
		return
	var offer: Dictionary = batch[0]
	store["unsolicited_this_season"] = int(store.get("unsolicited_this_season", 0)) + 1
	var cname := str(offer["club_name"])
	var msg := _post_offer_email(career, offer, "jobs.offer",
		"Managerial approach from %s" % cname,
		"Impressed by your recent work, %s would like to appoint you as First Team Manager immediately on %s with a transfer budget of %s." % [
			cname, UiText.format_money(int(offer["salary"]), true),
			UiText.format_money(int(offer["transfer_budget"])),
		], ref,
		"career.jobs.email.unsolicited.subject", {"club": cname},
		"career.jobs.email.unsolicited.body", {
			"club": cname,
			"salary": {"_money": int(offer["salary"]), "_pw": true},
			"budget": {"_money": int(offer["transfer_budget"])},
		})
	offer["inbox_msg_id"] = str(msg.get("id", ""))
	events.append({
		"type": "jobs.offer",
		"offer_id": offer["id"],
		"club_id": offer["club_id"],
		"club_name": cname,
		"message": "Job offer received from %s." % cname,
		"message_key": "career.advance.jobs_offer",
		"message_params": {"club": cname},
	})


static func _post_offer_email(career: Career, offer: Dictionary,
		category: String, subject: String, body: String, ref: String,
		subject_key := "", subject_params: Dictionary = {},
		body_key := "", body_params: Dictionary = {}) -> Dictionary:
	var cname := str(offer["club_name"])
	return CareerInbox.post(career, {
		"tab": CareerInbox.TAB_EMAIL,
		"date": ref,
		"sender": "%s Board" % cname,
		"sender_key": "career.inbox.sender.club_board",
		"sender_params": {"club": cname},
		"sender_kind": "board",
		"sender_club_id": str(offer["club_id"]),
		"subject": subject,
		"subject_key": subject_key,
		"subject_params": subject_params,
		"body": body,
		"body_key": body_key,
		"body_params": body_params,
		"category": category,
		"source_key": "%s:%s" % [category, str(offer["id"])],
		"stops_sim": true,
		"action": {
			"kind": "choices",
			"handler": "jobs.offer",
			"payload": {
				"offer_id": str(offer["id"]),
				"club_id": str(offer["club_id"]),
			},
			"expires_at": str(offer["expires_at"]),
			"options": [
				{
					"id": "accept",
					"label": "ACCEPT OFFER",
					"label_key": "career.jobs.choice.accept",
					"enabled": true,
					"reason": "",
				},
				{
					"id": "decline",
					"label": "DECLINE",
					"label_key": "career.jobs.choice.decline",
					"enabled": true,
					"reason": "",
				},
			],
		},
	})


static func _pick_candidates_in_range(career: Career, catalog: TeamCatalog,
		pool: Array, want: int, min_p: int, max_p: int, rng: CareerRng,
		exclude: Dictionary = {}) -> Array:
	if want <= 0 or pool.is_empty():
		return []
	var indices: Array = []
	for i in range(pool.size()):
		indices.append(i)
	var sampled: Array = []
	var probe_limit := mini(pool.size(), maxi(want * 14, 48))
	for step in range(probe_limit):
		if indices.is_empty() or sampled.size() >= want:
			break
		var pick_pos := rng.randint(0, indices.size() - 1)
		var idx := int(indices[pick_pos])
		indices.remove_at(pick_pos)
		var raw_club: Dictionary = pool[idx]
		var cid := str(raw_club.get("id", ""))
		if cid.is_empty() or exclude.has(cid) or not cid.is_valid_int():
			continue
		var full_club := catalog.career_club(int(cid))
		if full_club.is_empty():
			continue
		var p := _fast_club_prestige(catalog, full_club)
		if p >= min_p and p <= max_p:
			exclude[cid] = true
			sampled.append({"club_id": cid, "club": full_club, "prestige": p})
	return sampled


static func _fast_club_prestige(catalog: TeamCatalog, club: Dictionary) -> int:
	var cid := int(str(club.get("id", "0")))
	var tier := maxi(1, int(club.get("tier", 1)))
	var country := str(club.get("country_name", ""))
	var rating := catalog.load_team_rating(cid)
	var avg := float(rating.get("average", 65.0))
	var tier_bonus := 8.0 if tier <= 1 else (0.0 if tier == 2 else (-8.0 if tier == 3 else -14.0))
	var assoc_bonus := 6.0 if country in CareerFinances.TOP5_COUNTRIES else (
		2.0 if country in CareerFinances.UEFA_TOP15_COUNTRIES else 0.0)
	return clampi(int(roundf((avg - 45.0) * 1.9 + tier_bonus + assoc_bonus)), 15, 98)


static func _append_offer(career: Career, catalog: TeamCatalog, store: Dictionary,
		club: Dictionary, prestige: int, auth: int, source: String,
		inbox_msg_id: String) -> Dictionary:
	var seq := int(store.get("next_offer_id", 1))
	store["next_offer_id"] = seq + 1
	var cid := str(club.get("id", ""))
	var squad := catalog.career_squad(int(cid), false) if cid.is_valid_int() else []
	var sq_val := 0
	for p in squad:
		sq_val += maxi(CareerSquad.MIN_MARKET_VALUE, int(p.get("market_value", 0)))
	var est_pool := maxi(CareerFinances.MIN_BASE_POOL,
		CareerFinances._round_1000(float(sq_val) * CareerFinances.STARTING_POOL_RATIO))
	var est_tb := CareerFinances._round_1000(float(est_pool) * CareerFinances.TRANSFER_SHARE)
	var offer := {
		"id": "job-%d" % seq,
		"club_id": cid,
		"club_name": str(club.get("name", cid)),
		"league_id": str(club.get("league_id", "")),
		"league_name": str(club.get("league_name", "")),
		"country_name": str(club.get("country_name", "")),
		"prestige": prestige,
		"salary": CareerSummary.recommended_salary(prestige, auth),
		"transfer_budget": est_tb,
		"source": source,
		"created_at": career.date,
		"expires_at": CareerSeason.add_days(career.date, OFFER_DEADLINE_DAYS),
		"inbox_msg_id": inbox_msg_id,
	}
	(store["offers"] as Array).append(offer)
	return offer


static func _remove_offer(career: Career, offer_id: String) -> void:
	var store := ensure_initialized(career)
	var offers: Array = store["offers"]
	for i in range(offers.size() - 1, -1, -1):
		if offers[i] is Dictionary and str(offers[i].get("id", "")) == offer_id:
			offers.remove_at(i)


static func _clear_club_ephemeral_state(career: Career) -> void:
	for arr_key in ["transfer_offers", "incoming_offers", "pending_transfers",
			"pending_departures", "shortlist"]:
		career.data[arr_key] = []
	career.data.erase("scouts")
	for dict_key in ["transfer_contracts", "negotiations", "player_transfers",
			"scout_assignments", "scout_tasks", "scout_reports", "scout_found"]:
		career.data[dict_key] = {}


static func season_start_covering(league_id: String, iso_date: String) -> String:
	var year := int(iso_date.substr(0, 4))
	var candidates: Array = []
	for y in [year - 1, year, year + 1]:
		var b := LeagueRegulations.boundary(league_id, y)
		if not b.is_empty():
			candidates.append(b)
	candidates.sort()
	var chosen := ""
	for b in candidates:
		if str(b) <= iso_date:
			chosen = str(b)
	if not chosen.is_empty():
		return chosen
	var fallback := "%04d-07-01" % (year if iso_date >= "%04d-07-01" % year else year - 1)
	return fallback


static func _season_start_covering(league_id: String, iso_date: String) -> String:
	return season_start_covering(league_id, iso_date)


static func _catchup_simulate_before(career: Career, catalog: TeamCatalog,
		cutoff_date: String) -> void:
	var strengths := {}
	for _pass in range(6):
		CareerFactory.ensure_stages(career)
		CareerCompetitions.ensure(career)
		var missing_cids: Array = []
		var missing_seen := {}
		for f in career.schedule:
			if not (f is Dictionary):
				continue
			if str((f as Dictionary).get("date", "")) >= cutoff_date:
				continue
			for side in ["home", "away"]:
				var cid := str((f as Dictionary).get(side, ""))
				if not cid.is_empty() and not strengths.has(cid) and not missing_seen.has(cid):
					missing_seen[cid] = true
					missing_cids.append(cid)
		if not missing_cids.is_empty():
			var batched := catalog.batch_club_strengths(missing_cids)
			for cid in missing_cids:
				strengths[cid] = float(batched.get(cid, 60.0))
		var results: Dictionary = career.data.get("results", {})
		var simulated_any := false
		for f in career.schedule:
			if not (f is Dictionary):
				continue
			var fid := str(f.get("id", ""))
			if results.has(fid):
				continue
			if str(f.get("date", "")) >= cutoff_date:
				continue
			results[fid] = CareerSeason.simulate(career.seed, f, strengths)
			simulated_any = true
		career.data["results"] = results
		if not simulated_any:
			break


static func _catchup_simulate_before_async(tree: SceneTree, career: Career, catalog: TeamCatalog,
		cutoff_date: String, budget_ms := 5.0, force_slice := false) -> void:
	if tree == null or budget_ms <= 0.0 \
			or (not force_slice and DisplayServer.get_name() == "headless"):
		_catchup_simulate_before(career, catalog, cutoff_date)
		return
	var strengths := {}
	var budget_usec := int(budget_ms * 1000.0)
	var slice_start := Time.get_ticks_usec()
	for _pass in range(6):
		CareerFactory.ensure_stages(career)
		CareerCompetitions.ensure(career)
		var missing_cids: Array = []
		var missing_seen := {}
		for f in career.schedule:
			if not (f is Dictionary):
				continue
			if str((f as Dictionary).get("date", "")) >= cutoff_date:
				continue
			for side in ["home", "away"]:
				var cid := str((f as Dictionary).get(side, ""))
				if not cid.is_empty() and not strengths.has(cid) and not missing_seen.has(cid):
					missing_seen[cid] = true
					missing_cids.append(cid)
		if not missing_cids.is_empty():
			var batched := catalog.batch_club_strengths(missing_cids)
			for cid in missing_cids:
				strengths[cid] = float(batched.get(cid, 60.0))
		var results: Dictionary = career.data.get("results", {})
		var simulated_any := false
		for f in career.schedule:
			if not (f is Dictionary):
				continue
			var fid := str(f.get("id", ""))
			if results.has(fid):
				continue
			if str(f.get("date", "")) >= cutoff_date:
				continue
			if Time.get_ticks_usec() - slice_start >= budget_usec:
				career.data["results"] = results
				await tree.process_frame
				slice_start = Time.get_ticks_usec()
			results[fid] = CareerSeason.simulate(career.seed, f, strengths)
			simulated_any = true
		career.data["results"] = results
		if not simulated_any:
			break
		if force_slice or Time.get_ticks_usec() - slice_start >= budget_usec:
			await tree.process_frame
			slice_start = Time.get_ticks_usec()


static func _remaining_season_ratio(career: Career) -> float:
	var total := 0
	var unplayed := 0
	for f in career.schedule:
		if not (f is Dictionary):
			continue
		if str(f.get("competition", career.league_id)) != career.league_id:
			continue
		if str(f.get("home", "")) != career.club_id and str(f.get("away", "")) != career.club_id:
			continue
		total += 1
		if not career.results.has(str(f.get("id", ""))):
			unplayed += 1
	if total <= 0:
		return 1.0
	return clampf(float(unplayed) / float(total), 0.20, 1.0)
