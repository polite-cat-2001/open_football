class_name CareerYouthAcademy
extends RefCounted
# Youth Academy roster: signed youth prospects (max 16), fixed €500/wk wage,
# exact OVR/22 stats + narrowing POT range, promotion at age >= 16 any day of
# the season (with wage_fund_ok), release, and interactive 18 y.o. PLAYER CHAT
# ultimatum with 14-day deadline and clean season-rollover reset.

const MAX_ACADEMY_PLAYERS := 16
const YOUTH_WEEKLY_WAGE := 500
const MIN_PROMOTE_AGE := 16
const ULTIMATUM_AGE := 18
const WAIT_DAYS := 45
const NARROW_INTERVAL_DAYS := 30


# --- initialization --------------------------------------------------------

static func reset_for_club(career: Career, catalog: TeamCatalog) -> void:
	if career == null:
		return
	career.data.erase("youth_academy")
	ensure_initialized(career, catalog)


static func ensure_initialized(career: Career, catalog: TeamCatalog) -> void:
	if career == null or catalog == null:
		return
	var store := _ensure_store(career)
	if bool(store.get("initialized", false)):
		return
	store["initialized"] = true
	var players: Array = store["players"]
	if not players.is_empty():
		return

	var club := catalog.career_club(int(career.club_id)) if career.club_id.is_valid_int() else {}
	var league := catalog.league_by_id(career.league_id)
	var country_id := str(club.get("country_id", league.get("country_id", "")))
	var country_name := str(catalog.country_by_id(int(country_id)).get("name", "England")) \
		if country_id.is_valid_int() else "England"
	var tier := int(league.get("tier", 1))
	var pot_lo := 68.0 if tier <= 1 else (64.0 if tier == 2 else 60.0)
	var pot_hi := 88.0 if tier <= 1 else (84.0 if tier == 2 else 80.0)

	var rng := CareerRng.seeded("%d:youth-academy-init" % career.seed)
	var starter_count := rng.randint(3, 4)
	for i in range(starter_count):
		var prng := CareerRng.seeded("%d:youth-starter:%d" % [career.seed, i])
		var player := CareerYouthGenerator.generate(career, catalog, {
			"rng": prng,
			"date": career.date,
			"country_id": country_id,
			"country_name": country_name,
			"archetype": "any",
			"experience": 2,
			"judgement": 2,
			"pot_min_override": pot_lo,
			"pot_max_override": pot_hi,
		})
		var pot := int(roundf(float(player.get("pot", 74.0))))
		players.append({
			"player_id": str(player["id"]),
			"signed_at": career.date,
			"last_narrow_at": career.date,
			"weekly_wage": YOUTH_WEEKLY_WAGE,
			"pot_min": clampi(pot - 8, 45, pot),
			"pot_max": clampi(pot + 8, pot, 99),
			"months_in_academy": 0,
			"ultimatum_stage": "none",
			"ultimatum_msg_id": "",
			"wait_until": "",
		})


# --- non-mutating read helpers ---------------------------------------------

static func total_weekly_wages(career: Career) -> int:
	var store := _store_readonly(career)
	var players = store.get("players")
	if not (players is Array):
		return 0
	var total := 0
	for entry in players:
		if entry is Dictionary:
			total += int(entry.get("weekly_wage", YOUTH_WEEKLY_WAGE))
	return total


static func academy_player_ids(career: Career) -> Dictionary:
	var out := {}
	var store := _store_readonly(career)
	var players = store.get("players")
	if players is Array:
		for entry in players:
			if entry is Dictionary:
				out[str(entry.get("player_id", ""))] = true
	return out


static func summary(career: Career, catalog: TeamCatalog) -> Dictionary:
	var store := _store_readonly(career)
	var players = store.get("players")
	var count := 0
	var ready := 0
	var ultimatum := false
	if players is Array:
		count = players.size()
		for entry in players:
			if not (entry is Dictionary):
				continue
			var pid := str(entry.get("player_id", ""))
			var p := CareerPlayers.by_id(career, catalog, pid, false)
			if int(p.get("age", 0)) >= MIN_PROMOTE_AGE:
				ready += 1
			if str(entry.get("ultimatum_stage", "none")) in ["warned", "final"]:
				ultimatum = true
	return {
		"count": count,
		"max": MAX_ACADEMY_PLAYERS,
		"ready": ready,
		"has_ultimatum": ultimatum,
	}


static func can_promote(career: Career, catalog: TeamCatalog,
		player_id: String) -> Dictionary:
	var entry := _find_entry_readonly(career, player_id)
	if entry.is_empty():
		return {
			"ok": false,
			"error": "player is not in the youth academy",
			"error_key": "career.academy.err.not_in_academy",
			"error_params": {},
			"reason_code": "NOT_FOUND",
			"reason_key": "career.academy.reason.not_found",
			"reason_params": {},
			"senior_wage": 0,
		}
	var player := CareerPlayers.by_id(career, catalog, player_id, true)
	if player.is_empty():
		return {
			"ok": false,
			"error": "player not found",
			"error_key": "career.err.player_not_found",
			"error_params": {},
			"reason_code": "NOT_FOUND",
			"reason_key": "career.academy.reason.not_found",
			"reason_params": {},
			"senior_wage": 0,
		}
	var age := int(player.get("age", 0))
	if age < MIN_PROMOTE_AGE:
		return {
			"ok": false,
			"error": "player must be at least 16 years old",
			"error_key": "career.academy.err.min_age",
			"error_params": {"age": MIN_PROMOTE_AGE},
			"reason_code": "MIN AGE 16",
			"reason_key": "career.academy.reason.min_age",
			"reason_params": {"age": MIN_PROMOTE_AGE},
			"senior_wage": 0,
		}
	var senior_wage := maxi(CareerSquad.MIN_WEEKLY_WAGE,
		CareerSearch.weekly_wage(career, player, player_id))
	var delta_wage := maxi(0, senior_wage - int(entry.get("weekly_wage", YOUTH_WEEKLY_WAGE)))
	if not CareerSquad.wage_fund_ok(career, "", delta_wage):
		return {
			"ok": false,
			"error": "not enough wage budget to promote this player",
			"error_key": "career.academy.err.insufficient_budget",
			"error_params": {},
			"reason_code": "INSUFFICIENT BUDGET",
			"reason_key": "career.academy.reason.insufficient_budget",
			"reason_params": {},
			"senior_wage": senior_wage,
		}
	return {
		"ok": true,
		"error": "",
		"error_key": "",
		"error_params": {},
		"reason_code": "",
		"reason_key": "",
		"reason_params": {},
		"senior_wage": senior_wage,
	}


static func snapshot(career: Career, catalog: TeamCatalog) -> Dictionary:
	var store := _store_readonly(career)
	var entries: Array = store.get("players", []) if store.get("players") is Array else []
	var rows: Array = []
	for entry in entries:
		if not (entry is Dictionary):
			continue
		var pid := str(entry.get("player_id", ""))
		var player := CareerPlayers.by_id(career, catalog, pid, true)
		if player.is_empty():
			continue
		var check := can_promote(career, catalog, pid)
		var role := str(player.get("career_role", player.get("role", "CM")))
		var group := str(CareerSearch.POSITION_GROUP.get(str(player.get("position", "")),
			CareerSquad.LINE_BY_ROLE.get(role, "MID")))
		if group == "ATT":
			group = "FWD"
		var pot_min := int(entry.get("pot_min", int(roundf(float(player.get("pot", 70.0))))))
		var pot_max := int(entry.get("pot_max", pot_min))
		var arch_id := str(player.get("archetype", "any"))
		var stage := str(entry.get("ultimatum_stage", "none"))
		var nat := CareerYouthScouting.nationality_info(player, catalog)
		rows.append({
			"id": pid,
			"player_id": pid,
			"name": str(player.get("name", "")),
			"position": str(player.get("position", "")),
			"position_group": group,
			"role": role,
			"career_role": role,
			"age": int(player.get("age", 15)),
			"height": int(player.get("height", 176)),
			"foot": str(player.get("foot", "Right")),
			"citizenship": player.get("citizenship", []),
			"nationality": str(nat.get("nationality", "")),
			"nationality_id": str(nat.get("nationality_id", "")),
			"nationality_iso2": str(nat.get("nationality_iso2", "")),
			"photo": 0,
			"scouted": true,
			"overall": float(player.get("overall", 52.0)),
			"ovr_text": str(int(roundf(float(player.get("overall", 52.0))))),
			"pot_min": pot_min,
			"pot_max": pot_max,
			"pot_text": "%d–%d" % [pot_min, pot_max] if pot_min != pot_max else str(pot_min),
			"weekly_wage": int(entry.get("weekly_wage", YOUTH_WEEKLY_WAGE)),
			"market_value": int(player.get("market_value", CareerSearch.MIN_MARKET_VALUE)),
			"stats": player.get("stats", {}),
			"archetype": arch_id,
			"archetype_label": str(CareerYouthGenerator.ARCHETYPE_LABELS.get(arch_id, arch_id.to_upper())),
			"signed_at": str(entry.get("signed_at", "")),
			"months_in_academy": int(entry.get("months_in_academy", 0)),
			"ultimatum_stage": stage,
			"wants_promotion": stage in ["warned", "final"],
			"ready_to_promote": int(player.get("age", 0)) >= MIN_PROMOTE_AGE,
			"can_promote": bool(check.get("ok", false)),
			"promote_reason": str(check.get("reason_code", "")),
			"promote_reason_key": str(check.get("reason_key", "")),
			"promote_reason_params": (check.get("reason_params", {}) as Dictionary).duplicate(true),
			"senior_wage": int(check.get("senior_wage", 0)),
		})
	return {
		"players": rows,
		"count": rows.size(),
		"max": MAX_ACADEMY_PLAYERS,
		"wage_total": total_weekly_wages(career),
	}


# --- actions ---------------------------------------------------------------

static func sign_to_academy(career: Career, catalog: TeamCatalog,
		player_id: String) -> Dictionary:
	if career == null:
		return _fail("career is missing", "career.err.career_missing")
	var rep := CareerYouthScouting.find_report(career, player_id)
	if rep.is_empty():
		return _fail("prospect report not found", "career.academy.err.report_not_found")
	if str(rep.get("status", "available")) != "available":
		return _fail("prospect was already signed by another club", "career.academy.err.already_signed")
	var store := _ensure_store(career)
	var players: Array = store["players"]
	if players.size() >= MAX_ACADEMY_PLAYERS:
		return _fail("youth academy is full (16 / 16)", "career.academy.err.academy_full",
			{"max": MAX_ACADEMY_PLAYERS})
	if not CareerFinances.can_afford_wage(career, YOUTH_WEEKLY_WAGE):
		return _fail("not enough wage budget to sign this prospect", "career.academy.err.sign_wage_budget")

	var player := CareerPlayers.raw_generated(career, player_id)
	if player.is_empty():
		return _fail("prospect data not found", "career.academy.err.prospect_missing")
	var est: Dictionary = rep.get("estimate", {})
	var true_pot := int(roundf(float(player.get("pot", 74.0))))
	var pot_min := clampi(int(est.get("pot_min", true_pot - 8)), 40, true_pot)
	var pot_max := clampi(int(est.get("pot_max", true_pot + 8)), true_pot, 99)

	CareerYouthScouting.remove_report_only(career, player_id)
	var entry := {
		"player_id": player_id,
		"signed_at": career.date,
		"last_narrow_at": career.date,
		"weekly_wage": YOUTH_WEEKLY_WAGE,
		"pot_min": pot_min,
		"pot_max": pot_max,
		"months_in_academy": 0,
		"ultimatum_stage": "none",
		"ultimatum_msg_id": "",
		"wait_until": "",
	}
	players.append(entry)
	CareerFinances.adjust_wage_budget(career, YOUTH_WEEKLY_WAGE)
	CareerBoard.on_youth_event(career, catalog, "signed")
	player["last_growth_date"] = career.date
	_journal(career, "youth.signed", {"player_id": player_id, "weekly_wage": YOUTH_WEEKLY_WAGE})
	return {"ok": true, "error": "", "entry": entry}


static func release_from_academy(career: Career, player_id: String) -> Dictionary:
	if career == null:
		return _fail("career is missing", "career.err.career_missing")
	var store := _ensure_store(career)
	var players: Array = store["players"]
	var idx := -1
	for i in range(players.size()):
		if players[i] is Dictionary and str(players[i].get("player_id", "")) == player_id:
			idx = i
			break
	if idx < 0:
		return _fail("player is not in the youth academy", "career.academy.err.not_in_academy")
	var entry: Dictionary = players[idx]
	var youth_wage := int(entry.get("weekly_wage", YOUTH_WEEKLY_WAGE))
	var msg_id := str(entry.get("ultimatum_msg_id", ""))
	players.remove_at(idx)
	CareerFinances.adjust_wage_budget(career, -youth_wage)
	CareerPlayers.erase_generated(career, player_id)
	if not msg_id.is_empty():
		CareerInbox.resolve_external(career, msg_id, "release",
			"RELEASED FROM ACADEMY", "Player released from the youth academy.",
			"career.academy.choice.released", {},
			"career.academy.note.released", {})
	_journal(career, "youth.released", {"player_id": player_id})
	return {
		"ok": true,
		"error": "",
		"error_key": "",
		"error_params": {},
		"note": "Player released from the youth academy.",
		"note_key": "career.academy.note.released",
		"note_params": {},
	}


static func promote_to_first_team(career: Career, catalog: TeamCatalog,
		player_id: String) -> Dictionary:
	if career == null or catalog == null:
		return _fail("career is missing", "career.err.career_missing")
	var check := can_promote(career, catalog, player_id)
	if not bool(check.get("ok", false)):
		return _fail(str(check.get("error", "cannot promote player")),
			str(check.get("error_key", "career.academy.err.cannot_promote")),
			(check.get("error_params", {}) as Dictionary).duplicate(true))

	var store := _ensure_store(career)
	var players: Array = store["players"]
	var idx := -1
	for i in range(players.size()):
		if players[i] is Dictionary and str(players[i].get("player_id", "")) == player_id:
			idx = i
			break
	if idx < 0:
		return _fail("player is not in the youth academy", "career.academy.err.not_in_academy")
	var entry: Dictionary = players[idx]
	var msg_id := str(entry.get("ultimatum_msg_id", ""))
	players.remove_at(idx)

	var gen := CareerPlayers.raw_generated(career, player_id)
	if gen.is_empty():
		return _fail("player record missing", "career.academy.err.record_missing")
	var age := CareerSearch.age_from_birth_date(str(gen.get("birth_date", "")), career.date)
	var market_val := CareerYouthGenerator.market_value(float(gen.get("overall", 55.0)), age)
	gen["promoted_at"] = career.date
	gen["market_value"] = market_val

	var ids: Array = career.player_ids
	if not ids.has(player_id):
		ids.append(player_id)
		career.data["player_ids"] = ids
	CareerWorldMarket.apply_delta(career, career.club_id, player_id, true)

	var senior_wage := int(check.get("senior_wage", CareerSquad.MIN_WEEKLY_WAGE))
	var youth_wage := int(entry.get("weekly_wage", YOUTH_WEEKLY_WAGE))
	var hydrated := CareerPlayers.by_id(career, catalog, player_id, true)
	var contracts: Dictionary = career.player_contracts
	contracts[player_id] = {
		"years": 3,
		"weekly_wage": senior_wage,
		"squad_role": "prospect",
		"release_clause": CareerSearch.release_clause(career, hydrated, player_id),
	}
	career.player_contracts = contracts
	CareerFinances.adjust_wage_budget(career, senior_wage - youth_wage)
	CareerBoard.on_youth_event(career, catalog, "promoted")

	var values: Dictionary = career.player_values
	values[player_id] = market_val
	career.player_values = values

	var ages: Dictionary = career.player_ages
	ages[player_id] = age
	career.player_ages = ages

	var free_nums := CareerSquadActions.free_shirt_numbers(career, player_id)
	if not free_nums.is_empty():
		var numbers: Dictionary = career.shirt_numbers
		numbers[player_id] = int(free_nums[0])
		career.shirt_numbers = numbers

	CareerCondition.ensure_player_states(career, [player_id])
	if not msg_id.is_empty():
		CareerInbox.resolve_external(career, msg_id, "promote",
			"PROMOTED TO FIRST TEAM", "Player promoted to the senior squad.",
			"career.academy.choice.promoted", {},
			"career.academy.note.promoted_senior", {})
	_journal(career, "youth.promoted", {
		"player_id": player_id,
		"weekly_wage": senior_wage,
	})
	return {
		"ok": true,
		"error": "",
		"error_key": "",
		"error_params": {},
		"note": "Promoted to the first team.",
		"note_key": "career.academy.note.promoted",
		"note_params": {},
	}


# --- daily tick & ultimatum handlers ---------------------------------------

static func process_due(career: Career, catalog: TeamCatalog,
		today := "") -> Array:
	if career == null:
		return []
	var store_ro := _store_readonly(career)
	if store_ro.is_empty():
		return []
	var reference := str(today).substr(0, 10) if not str(today).is_empty() else career.date
	var store := _ensure_store(career)
	var entries: Array = store["players"]
	var events: Array = []

	for entry in entries:
		if not (entry is Dictionary):
			continue
		var pid := str(entry.get("player_id", ""))
		var gen := CareerPlayers.raw_generated(career, pid)
		if gen.is_empty():
			continue

		# 1. Narrow POT range every 30 days in academy.
		var last_narrow := str(entry.get("last_narrow_at", entry.get("signed_at", reference)))
		if last_narrow.is_empty():
			last_narrow = reference
		var next_narrow := CareerSearch.add_days(last_narrow, NARROW_INTERVAL_DAYS)
		while reference >= next_narrow:
			entry["months_in_academy"] = int(entry.get("months_in_academy", 0)) + 1
			var true_pot := int(roundf(float(gen.get("pot", 74.0))))
			var step := 2 if (int(entry["months_in_academy"]) % 2 == 1) else 3
			var lo := int(entry.get("pot_min", true_pot))
			var hi := int(entry.get("pot_max", true_pot))
			if hi - lo > 4:
				lo = mini(true_pot - 2, lo + step)
				hi = maxi(true_pot + 2, hi - step)
				if lo > hi:
					lo = true_pot
					hi = true_pot
			elif hi - lo > 0:
				lo = mini(true_pot, lo + 1)
				hi = maxi(true_pot, hi - 1)
			entry["pot_min"] = clampi(lo, 40, true_pot)
			entry["pot_max"] = clampi(hi, true_pot, 99)
			last_narrow = next_narrow
			entry["last_narrow_at"] = last_narrow
			next_narrow = CareerSearch.add_days(last_narrow, NARROW_INTERVAL_DAYS)

		# 2. Age >= 18 ultimatum in PLAYER CHAT.
		var age := CareerSearch.age_from_birth_date(str(gen.get("birth_date", "")), reference)
		if age < ULTIMATUM_AGE:
			continue
		var stage := str(entry.get("ultimatum_stage", "none"))
		var pname := str(gen.get("name", "Youth Player"))
		if stage == "none":
			var msg := _post_ultimatum(career, catalog, gen, pid, "warned", reference)
			if not msg.is_empty():
				entry["ultimatum_stage"] = "warned"
				entry["ultimatum_msg_id"] = str(msg.get("id", ""))
				events.append({
					"type": "youth.ultimatum",
					"player_id": pid,
					"player_name": pname,
					"stage": "warned",
					"message": "%s is requesting promotion to the first team." % pname,
					"message_key": "career.advance.youth_ultimatum",
					"message_params": {"player": pname},
				})
		elif stage == "waited":
			var wait_until := str(entry.get("wait_until", ""))
			if not wait_until.is_empty() and reference >= wait_until:
				var msg := _post_ultimatum(career, catalog, gen, pid, "final", reference)
				if not msg.is_empty():
					entry["ultimatum_stage"] = "final"
					entry["ultimatum_msg_id"] = str(msg.get("id", ""))
					events.append({
						"type": "youth.ultimatum",
						"player_id": pid,
						"player_name": pname,
						"stage": "final",
						"message": "%s has issued a final request for promotion." % pname,
						"message_key": "career.advance.youth_ultimatum_final",
						"message_params": {"player": pname},
					})
	return events


static func handle_ultimatum(career: Career, catalog: TeamCatalog,
		payload: Dictionary, option_id: String) -> Dictionary:
	var pid := str(payload.get("player_id", ""))
	if pid.is_empty():
		return {
			"ok": false,
			"error": "player id missing",
			"error_key": "career.academy.err.player_id_missing",
			"error_params": {},
			"note": "",
			"note_key": "",
			"note_params": {},
		}
	var entry := _find_entry_mut(career, pid)
	if entry.is_empty():
		return {
			"ok": true,
			"error": "",
			"error_key": "",
			"error_params": {},
			"note": "Player is no longer in the academy.",
			"note_key": "career.academy.note.no_longer_in_academy",
			"note_params": {},
		}

	match option_id:
		"promote":
			var res := promote_to_first_team(career, catalog, pid)
			var ok := bool(res.get("ok", false))
			return {
				"ok": ok,
				"error": str(res.get("error", "")),
				"error_key": str(res.get("error_key", "")),
				"error_params": (res.get("error_params", {}) as Dictionary).duplicate(true),
				"note": "Promoted to the first team." if ok else "",
				"note_key": "career.academy.note.promoted" if ok else "",
				"note_params": {},
			}
		"wait":
			if str(entry.get("ultimatum_stage", "")) != "warned":
				return {
					"ok": false,
					"error": "cannot delay again",
					"error_key": "career.academy.err.cannot_delay",
					"error_params": {},
					"note": "",
					"note_key": "",
					"note_params": {},
				}
			entry["ultimatum_stage"] = "waited"
			entry["wait_until"] = CareerSearch.add_days(career.date, WAIT_DAYS)
			entry["ultimatum_msg_id"] = ""
			var wait_date := str(entry["wait_until"])
			return {
				"ok": true,
				"error": "",
				"error_key": "",
				"error_params": {},
				"note": "Agreed to wait until %s." % wait_date,
				"note_key": "career.academy.note.agreed_wait",
				"note_params": {"date": CareerInbox._date_token(wait_date)},
			}
		"release":
			var res := release_from_academy(career, pid)
			return {
				"ok": bool(res.get("ok", false)),
				"error": str(res.get("error", "")),
				"error_key": str(res.get("error_key", "")),
				"error_params": (res.get("error_params", {}) as Dictionary).duplicate(true),
				"note": "Released from the youth academy.",
				"note_key": "career.academy.note.released_short",
				"note_params": {},
			}
		"__expired__":
			var player := CareerPlayers.raw_generated(career, pid)
			var pname := str(player.get("name", "Youth Player"))
			entry["ultimatum_msg_id"] = ""
			release_from_academy(career, pid)
			CareerInbox.post(career, {
				"tab": CareerInbox.TAB_EMAIL,
				"date": career.date,
				"sender": "Assistant Manager",
				"sender_key": "career.inbox.sender.assistant",
				"sender_kind": "club",
				"subject": "Academy departure: %s" % pname,
				"subject_key": "career.academy.email.departure.subject",
				"subject_params": {"player": pname},
				"body": "%s has left the youth academy after receiving no decision on his first-team future." % pname,
				"body_key": "career.academy.email.departure.body",
				"body_params": {"player": pname},
				"category": "youth.left",
				"source_key": "youth.left:%s:%s" % [pid, career.date],
				"stops_sim": false,
				"action": {
					"kind": "navigate",
					"label": "OPEN YOUTH ACADEMY",
					"label_key": "career.inbox.action.open_youth_academy",
					"route": {
						"tab": "academy",
						"view": "roster",
						"subtab": "",
						"player_id": "",
						"scout_id": "",
					},
				},
			})
			return {
				"ok": true,
				"error": "",
				"error_key": "",
				"error_params": {},
				"note": "Player left the academy.",
				"note_key": "career.academy.note.player_left",
				"note_params": {},
			}
	return {
		"ok": false,
		"error": "unknown option",
		"error_key": "career.inbox.err.unknown_option",
		"error_params": {},
		"note": "",
		"note_key": "",
		"note_params": {},
	}


static func validate_ultimatum(career: Career, catalog: TeamCatalog,
		payload: Dictionary, options: Array) -> Array:
	var pid := str(payload.get("player_id", ""))
	var check := can_promote(career, catalog, pid)
	var ok := bool(check.get("ok", false))
	var out: Array = []
	for opt in options:
		if not (opt is Dictionary):
			continue
		var copy: Dictionary = opt.duplicate()
		if str(copy.get("id", "")) == "promote":
			copy["enabled"] = ok
			copy["reason"] = "" if ok else str(check.get("reason_code", "UNAVAILABLE"))
			copy["reason_key"] = "" if ok \
				else str(check.get("reason_key", "career.academy.reason.unavailable"))
			copy["reason_params"] = {} if ok \
				else (check.get("reason_params", {}) as Dictionary).duplicate(true)
		out.append(copy)
	return out


static func on_season_reset(career: Career) -> void:
	if career == null:
		return
	var store := _store_readonly(career)
	var players = store.get("players")
	if not (players is Array):
		return
	for entry in players:
		if not (entry is Dictionary):
			continue
		var stage := str(entry.get("ultimatum_stage", "none"))
		if stage == "warned" or stage == "final":
			entry["ultimatum_stage"] = "none"
			entry["ultimatum_msg_id"] = ""


# --- internal helpers ------------------------------------------------------

static func _post_ultimatum(career: Career, catalog: TeamCatalog, gen: Dictionary,
		player_id: String, stage: String, today: String) -> Dictionary:
	var pname := str(gen.get("name", "Youth Player"))
	var check := can_promote(career, catalog, player_id)
	var ok := bool(check.get("ok", false))
	var options: Array = [
		{
			"id": "promote",
			"label": "PROMOTE TO FIRST TEAM",
			"label_key": "career.academy.choice.promote",
			"enabled": ok,
			"reason": "" if ok else str(check.get("reason_code", "INSUFFICIENT BUDGET")),
			"reason_key": "" if ok \
				else str(check.get("reason_key", "career.academy.reason.insufficient_budget")),
			"reason_params": {} if ok \
				else (check.get("reason_params", {}) as Dictionary).duplicate(true),
		},
	]
	if stage == "warned":
		options.append({
			"id": "wait",
			"label": "ASK TO WAIT",
			"label_key": "career.academy.choice.wait",
			"enabled": true,
			"reason": "",
		})
	options.append({
		"id": "release",
		"label": "RELEASE FROM ACADEMY",
		"label_key": "career.academy.choice.release",
		"enabled": true,
		"reason": "",
	})
	var body := ""
	var body_key := ""
	if stage == "warned":
		body = "Boss, I've turned 18 and I feel ready to step up to the first team.\n\nIf there is a place for me in the senior squad, I'd love to sign a pro contract. Otherwise I'll need to look at my options."
		body_key = "career.academy.ultimatum.warned.body"
	else:
		body = "Boss, I waited as you asked, but I can't stay in the youth academy any longer.\n\nPlease promote me to the first team or release me so I can continue my career."
		body_key = "career.academy.ultimatum.final.body"
	return CareerInbox.post(career, {
		"tab": CareerInbox.TAB_PLAYER_CHAT,
		"date": today,
		"sender": pname,
		"sender_kind": "player",
		"sender_player_id": player_id,
		"subject": "Ready for the first team" if stage == "warned" else "Final request for promotion",
		"subject_key": "career.academy.ultimatum.warned.subject" if stage == "warned" \
			else "career.academy.ultimatum.final.subject",
		"body": body,
		"body_key": body_key,
		"category": "youth.ultimatum",
		"source_key": "youth.ultimatum:%s:%s:%s" % [player_id, stage, career.season_start],
		"stops_sim": true,
		"action": {
			"kind": "choices",
			"handler": "youth.ultimatum",
			"payload": {"player_id": player_id},
			"expires_at": CareerSearch.add_days(today, CareerInbox.DEFAULT_CHOICE_DEADLINE_DAYS),
			"options": options,
		},
	})


static func _store_readonly(career: Career) -> Dictionary:
	if career == null:
		return {}
	var raw = career.data.get("youth_academy")
	return raw if raw is Dictionary else {}


static func _ensure_store(career: Career) -> Dictionary:
	var raw = career.data.get("youth_academy")
	if not (raw is Dictionary):
		raw = {"initialized": false, "players": []}
		career.data["youth_academy"] = raw
	if not (raw.get("players") is Array):
		raw["players"] = []
	return raw


static func _find_entry_readonly(career: Career, player_id: String) -> Dictionary:
	var store := _store_readonly(career)
	var players = store.get("players")
	if players is Array:
		for entry in players:
			if entry is Dictionary and str(entry.get("player_id", "")) == player_id:
				return entry
	return {}


static func _find_entry_mut(career: Career, player_id: String) -> Dictionary:
	var store := _ensure_store(career)
	for entry in store["players"]:
		if entry is Dictionary and str(entry.get("player_id", "")) == player_id:
			return entry
	return {}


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
