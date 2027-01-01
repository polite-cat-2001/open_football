class_name Career
extends RefCounted
# Career save object. It keeps the prototype's JSON shape (server/career/core.py
# Career.to_save/from_save) as its storage, so a prototype save loads without
# conversion and unknown fields survive a save round-trip.

const SAVE_VERSION := 2
const START_DATE := "2026-07-01"
const DEFAULT_FORMATION := "4-3-3"

static var last_error := ""

var data: Dictionary = {}


func _init(raw: Dictionary = {}) -> void:
	data = raw


var version: int:
	get:
		return int(data.get("version", SAVE_VERSION))

var id: String:
	get:
		return str(data.get("id", ""))

var seed: int:
	get:
		return int(data.get("seed", 0))

var date: String:
	get:
		return str(data.get("date", START_DATE))

var season_start: String:
	get:
		return str(data.get("season_start", START_DATE))

var created_at: String:
	get:
		return str(data.get("created_at", ""))

var updated_at: String:
	get:
		return str(data.get("updated_at", ""))

var club_id: String:
	get:
		return str(data.get("club_id", ""))

var league_id: String:
	get:
		return str(data.get("league_id", ""))

var player_ids: Array:
	get:
		return data.get("player_ids", [])

var league_club_ids: Array:
	get:
		return data.get("league_club_ids", [])

var schedule: Array:
	get:
		return data.get("schedule", [])

var schedule_version: int:
	get:
		return int(data.get("schedule_version", 0))

var results: Dictionary:
	get:
		return data.get("results", {})

var lineup: Array:
	get:
		return data.get("lineup", [])
	set(value):
		data["lineup"] = value

var bench_order: Array:
	get:
		return data.get("bench", [])
	set(value):
		data["bench"] = value

var formation: String:
	get:
		return str(data.get("formation", DEFAULT_FORMATION))
	set(value):
		data["formation"] = value

var role_assignments: Dictionary:
	get:
		var value = data.get("role_assignments", {})
		return value if value is Dictionary else {}
	set(value):
		data["role_assignments"] = value


var player_contracts: Dictionary:
	get:
		var value = data.get("player_contracts", {})
		return value if value is Dictionary else {}
	set(value):
		data["player_contracts"] = value


var player_values: Dictionary:
	get:
		var value = data.get("player_values", {})
		return value if value is Dictionary else {}
	set(value):
		data["player_values"] = value


var player_ages: Dictionary:
	get:
		var value = data.get("player_ages", {})
		return value if value is Dictionary else {}
	set(value):
		data["player_ages"] = value


var shirt_numbers: Dictionary:
	get:
		var value = data.get("shirt_numbers", {})
		return value if value is Dictionary else {}
	set(value):
		data["shirt_numbers"] = value


var player_transfers: Dictionary:
	get:
		var value = data.get("player_transfers", {})
		return value if value is Dictionary else {}
	set(value):
		data["player_transfers"] = value


var negotiations: Dictionary:
	# Contract-renewal talks with own players (server/career/squad.py).
	get:
		if not (data.get("negotiations") is Dictionary):
			data["negotiations"] = {}
		return data["negotiations"]
	set(value):
		data["negotiations"] = value


var transfer_offers: Array:
	get:
		if not (data.get("transfer_offers") is Array):
			data["transfer_offers"] = []
		return data["transfer_offers"]
	set(value):
		data["transfer_offers"] = value


var transfer_contracts: Dictionary:
	get:
		if not (data.get("transfer_contracts") is Dictionary):
			data["transfer_contracts"] = {}
		return data["transfer_contracts"]
	set(value):
		data["transfer_contracts"] = value


var pending_transfers: Array:
	get:
		if not (data.get("pending_transfers") is Array):
			data["pending_transfers"] = []
		return data["pending_transfers"]
	set(value):
		data["pending_transfers"] = value


var transfer_history: Array:
	get:
		if not (data.get("transfer_history") is Array):
			data["transfer_history"] = []
		return data["transfer_history"]
	set(value):
		data["transfer_history"] = value


var shortlist: Array:
	get:
		if not (data.get("shortlist") is Array):
			data["shortlist"] = []
		return data["shortlist"]
	set(value):
		data["shortlist"] = value


var pending_departures: Array:
	get:
		if not (data.get("pending_departures") is Array):
			data["pending_departures"] = []
		return data["pending_departures"]
	set(value):
		data["pending_departures"] = value


var incoming_offers: Array:
	get:
		if not (data.get("incoming_offers") is Array):
			data["incoming_offers"] = []
		return data["incoming_offers"]
	set(value):
		data["incoming_offers"] = value


var world_transfers: Array:
	get:
		if not (data.get("world_transfers") is Array):
			data["world_transfers"] = []
		return data["world_transfers"]
	set(value):
		data["world_transfers"] = value


var club_deltas: Dictionary:
	get:
		if not (data.get("club_deltas") is Dictionary):
			data["club_deltas"] = {}
		return data["club_deltas"]
	set(value):
		data["club_deltas"] = value


var incoming_market_date: String:
	get:
		return str(data.get("incoming_market_date", ""))
	set(value):
		data["incoming_market_date"] = value


var world_market_date: String:
	get:
		return str(data.get("world_market_date", ""))
	set(value):
		data["world_market_date"] = value


var balance:
	get:
		return data.get("balance")
	set(value):
		data["balance"] = value


var player_state: Dictionary:
	get:
		return data.get("player_state", {})
	set(value):
		data["player_state"] = value

var condition_date:
	get:
		return data.get("condition_date")
	set(value):
		data["condition_date"] = value

var journal: Array:
	get:
		return data.get("journal", [])

var manager: CareerManager:
	get:
		return CareerManager.from_save(data.get("manager", {}))
	set(value):
		data["manager"] = value.to_save()

var hub_tab: String:
	get:
		return str(data.get("hub_tab", "centre"))
	set(value):
		data["hub_tab"] = value


var autosave: bool:
	get:
		var s = data.get("settings")
		if s is Dictionary:
			return bool((s as Dictionary).get("autosave", true))
		return true
	set(value):
		var s: Dictionary
		if data.get("settings") is Dictionary:
			s = data["settings"]
		else:
			var defaults := SettingsStore.match_options()
			s = {
				"difficulty": _norm_difficulty(defaults.get("difficulty", 0.8)),
				"duration": _norm_duration(defaults.get("duration", MatchPackage.DEFAULT_DURATION)),
				"autosave": true,
			}
			data["settings"] = s
		s["autosave"] = bool(value)


func match_settings() -> Dictionary:
	var defaults := SettingsStore.match_options()
	var diff := _norm_difficulty(defaults.get("difficulty", 0.8))
	var dur := _norm_duration(defaults.get("duration", MatchPackage.DEFAULT_DURATION))
	var s = data.get("settings")
	if s is Dictionary:
		var sd := s as Dictionary
		if sd.has("difficulty"):
			diff = _norm_difficulty(sd.get("difficulty", diff))
		if sd.has("duration"):
			dur = _norm_duration(sd.get("duration", dur))
	return {"difficulty": diff, "duration": dur}


func set_match_setting(field: String, value: float) -> void:
	var s: Dictionary
	if data.get("settings") is Dictionary:
		s = data["settings"]
	else:
		var defaults := SettingsStore.match_options()
		s = {
			"difficulty": _norm_difficulty(defaults.get("difficulty", 0.8)),
			"duration": _norm_duration(defaults.get("duration", MatchPackage.DEFAULT_DURATION)),
			"autosave": true,
		}
		data["settings"] = s
	if field == "difficulty":
		s["difficulty"] = _norm_difficulty(value)
	elif field == "duration":
		s["duration"] = _norm_duration(value)


static func _norm_difficulty(value) -> float:
	return round(clampf(float(value), SettingsStore.DIFFICULTY_MIN,
		SettingsStore.DIFFICULTY_MAX) * 10000.0) / 10000.0


static func _norm_duration(value) -> float:
	return round(float(value) * 10000000.0) / 10000000.0


func touch() -> void:
	data["updated_at"] = utc_now()


func to_save() -> Dictionary:
	var payload := data.duplicate(true)
	payload["version"] = version
	payload["updated_at"] = updated_at
	if payload.has("manager"):
		payload["manager"] = manager.to_save()
	return payload


func to_save_shallow() -> Dictionary:
	# Read-only serialization view for JSON.stringify: avoids deep-copying
	# multi-megabyte nested dictionaries while emitting identical JSON.
	var payload := data.duplicate(false)
	payload["version"] = version
	payload["updated_at"] = updated_at
	if payload.has("manager"):
		payload["manager"] = manager.to_save()
	return payload


static func from_save(raw: Dictionary, own_raw := false) -> Career:
	last_error = ""
	if not raw.has("version"):
		last_error = "Save version is missing; this build requires version %d." % SAVE_VERSION
		return null
	if _as_int(raw.get("version"), -1) != SAVE_VERSION:
		last_error = "Save version %s is not supported; this build requires version %d." % [
			str(raw.get("version")), SAVE_VERSION,
		]
		return null
	for key in ["id", "seed", "date", "created_at", "updated_at", "club_id", "player_ids"]:
		if not raw.has(key):
			last_error = "Save is malformed: missing %s." % key
			return null
	if not (raw.get("manager") is Dictionary):
		last_error = "Save is malformed: missing manager."
		return null

	var payload := raw if own_raw else raw.duplicate(true)
	payload["version"] = SAVE_VERSION
	payload["id"] = str(payload["id"])
	payload["seed"] = _as_int(payload["seed"], 0)
	payload["date"] = str(payload["date"])
	if not payload.has("season_start"):
		payload["season_start"] = START_DATE
	payload["season_start"] = str(payload["season_start"])
	payload["created_at"] = str(payload["created_at"])
	payload["updated_at"] = str(payload["updated_at"])
	payload["club_id"] = str(payload["club_id"])
	payload["player_ids"] = _string_array(payload["player_ids"])
	payload["journal"] = payload.get("journal", []) if payload.get("journal") is Array else []
	for entry in payload["journal"]:
		if entry is Dictionary and entry.get("seq") != null:
			entry["seq"] = _as_int(entry["seq"], 0)

	if payload.has("league_id") and payload["league_id"] != null:
		payload["league_id"] = str(payload["league_id"])
	if payload.has("league_club_ids") and payload["league_club_ids"] is Array:
		payload["league_club_ids"] = _string_array(payload["league_club_ids"])
	if payload.has("lineup") and payload["lineup"] is Array:
		payload["lineup"] = _string_array(payload["lineup"])
	if payload.has("bench") and payload["bench"] is Array:
		payload["bench"] = _string_array(payload["bench"])
	payload["formation"] = str(payload.get("formation", DEFAULT_FORMATION))
	payload["hub_tab"] = str(payload.get("hub_tab", "centre"))
	if payload.has("role_assignments") and payload["role_assignments"] is Dictionary:
		var roles := {}
		for role in payload["role_assignments"]:
			roles[str(role)] = str(payload["role_assignments"][role])
		payload["role_assignments"] = roles
	if payload.has("player_contracts") and payload["player_contracts"] is Dictionary:
		var contracts := {}
		for player_id in payload["player_contracts"]:
			var contract_raw = payload["player_contracts"][player_id]
			if not (contract_raw is Dictionary):
				continue
			contracts[str(player_id)] = {
				"years": _as_int(contract_raw.get("years"), 1),
				"weekly_wage": _as_int(contract_raw.get("weekly_wage"), 0),
				"squad_role": str(contract_raw.get("squad_role", "rotation")),
				"release_clause": _as_int(contract_raw.get("release_clause"), 0),
			}
		payload["player_contracts"] = contracts
	for field in ["player_values", "player_ages", "shirt_numbers"]:
		if payload.has(field) and payload[field] is Dictionary:
			var values := {}
			for player_id in payload[field]:
				values[str(player_id)] = _as_int(payload[field][player_id], 0)
			payload[field] = values
	if payload.has("player_transfers") and payload["player_transfers"] is Dictionary:
		var transfers := {}
		for player_id in payload["player_transfers"]:
			transfers[str(player_id)] = str(payload["player_transfers"][player_id])
		payload["player_transfers"] = transfers
	# Transfer state: the prototype's from_save drops every offer but the last
	# one per player and keeps the nested term dictionaries as dictionaries.
	# Keys an old save does not carry stay absent: the getters create them on
	# first write, so loading and re-saving such a career does not change it.
	for key in ["transfer_offers", "incoming_offers"]:
		if payload.has(key):
			payload[key] = _offer_list(payload[key])
	if payload.has("pending_departures"):
		payload["pending_departures"] = _dict_list(payload["pending_departures"])
	if payload.has("world_transfers"):
		payload["world_transfers"] = _history_list(payload["world_transfers"])
	if payload.has("transfer_history"):
		payload["transfer_history"] = _history_list(payload["transfer_history"])
	if payload.has("pending_transfers"):
		payload["pending_transfers"] = _pending_list(payload["pending_transfers"])
	if payload.has("transfer_contracts"):
		payload["transfer_contracts"] = _contract_map(payload["transfer_contracts"])
	if payload.has("negotiations"):
		payload["negotiations"] = _negotiation_map(payload["negotiations"])
	if payload.has("shortlist"):
		payload["shortlist"] = _string_array(payload["shortlist"])
	if payload.has("club_deltas"):
		payload["club_deltas"] = _delta_map(payload["club_deltas"])
	for key in ["incoming_market_date", "world_market_date"]:
		if payload.has(key):
			payload[key] = "" if payload[key] == null else str(payload[key])
	if payload.has("balance") and payload["balance"] != null:
		payload["balance"] = _as_int(payload["balance"], 0)
	if payload.has("finances") and payload["finances"] is Dictionary:
		var fin: Dictionary = (payload["finances"] as Dictionary).duplicate(true)
		_int_fields(fin, ["transfer_budget", "wage_budget", "starting_transfer_budget",
			"starting_wage_budget", "revenue", "expenses", "next_ledger_id"])
		fin["last_payroll_date"] = str(fin.get("last_payroll_date", ""))
		fin["last_tv_month"] = str(fin.get("last_tv_month", ""))
		if fin.get("ledger") is Array:
			var ledger_out: Array = []
			for item in fin["ledger"]:
				if not (item is Dictionary):
					continue
				var copy: Dictionary = (item as Dictionary).duplicate(true)
				_int_fields(copy, ["amount", "weekly_wage"])
				if copy.get("label_params") is Dictionary:
					copy["label_params"] = _normalize_loc_params(copy["label_params"])
				ledger_out.append(copy)
			fin["ledger"] = ledger_out
		if fin.get("monthly_rollups") is Dictionary:
			var roll_out := {}
			for key in fin["monthly_rollups"]:
				var entry = fin["monthly_rollups"][key]
				if not (entry is Dictionary):
					continue
				var copy: Dictionary = (entry as Dictionary).duplicate(true)
				_int_fields(copy, ["amount", "count"])
				roll_out[str(key)] = copy
			fin["monthly_rollups"] = roll_out
		payload["finances"] = fin
	if payload.has("manager_salary") and payload["manager_salary"] != null:
		payload["manager_salary"] = _as_int(payload["manager_salary"], 0)
	if payload.has("manager_authority") and payload["manager_authority"] != null:
		payload["manager_authority"] = _as_int(payload["manager_authority"], 50)
	if payload.has("board") and payload["board"] is Dictionary:
		var bd: Dictionary = (payload["board"] as Dictionary).duplicate(true)
		_int_fields(bd, ["trust", "starting_weekly_wage", "auth_bonus_this_season",
			"unbeaten_streak", "best_unbeaten_streak", "home_wins", "top4_wins",
			"youth_signed", "youth_promoted", "youth_appearances"])
		var objs_out: Array = []
		if bd.get("objectives") is Array:
			for o in bd["objectives"]:
				if not (o is Dictionary):
					continue
				var copy: Dictionary = (o as Dictionary).duplicate(true)
				_int_fields(copy, ["target", "progress"])
				if copy.get("title_params") is Dictionary:
					copy["title_params"] = _normalize_loc_params(copy["title_params"])
				objs_out.append(copy)
		bd["objectives"] = objs_out
		payload["board"] = bd
	if payload.has("unemployed"):
		payload["unemployed"] = bool(payload.get("unemployed", false))
	if payload.has("last_club_id"):
		payload["last_club_id"] = str(payload.get("last_club_id", ""))
	if payload.has("last_league_id"):
		payload["last_league_id"] = str(payload.get("last_league_id", ""))
	if payload.has("jobs") and payload["jobs"] is Dictionary:
		var jb: Dictionary = (payload["jobs"] as Dictionary).duplicate(true)
		_int_fields(jb, ["next_offer_id", "next_app_id", "unsolicited_this_season"])
		var offers_out: Array = []
		if jb.get("offers") is Array:
			for o in jb["offers"]:
				if not (o is Dictionary):
					continue
				var copy: Dictionary = (o as Dictionary).duplicate(true)
				_int_fields(copy, ["prestige", "salary", "transfer_budget"])
				offers_out.append(copy)
		jb["offers"] = offers_out
		var apps_out: Array = []
		if jb.get("applications") is Array:
			for a in jb["applications"]:
				if not (a is Dictionary):
					continue
				var copy: Dictionary = (a as Dictionary).duplicate(true)
				_int_fields(copy, ["prestige"])
				apps_out.append(copy)
		jb["applications"] = apps_out
		if jb.get("rejected_clubs") is Dictionary:
			var rej := {}
			for k in jb["rejected_clubs"]:
				rej[str(k)] = str(jb["rejected_clubs"][k])
			jb["rejected_clubs"] = rej
		payload["jobs"] = jb
	if payload.has("career_summary") and payload["career_summary"] is Dictionary:
		var cs: Dictionary = (payload["career_summary"] as Dictionary).duplicate(true)
		cs["clubs"] = _dict_list(cs.get("clubs"))
		var seasons_out: Array = []
		if cs.get("seasons") is Array:
			for s in cs["seasons"]:
				if not (s is Dictionary):
					continue
				var copy: Dictionary = (s as Dictionary).duplicate(true)
				_int_fields(copy, ["final_position", "played", "won", "drawn", "lost",
					"gf", "ga", "league_titles", "domestic_cups", "continental_cups",
					"total_spent", "total_earned"])
				for rk in ["biggest_win", "biggest_defeat"]:
					if copy.get(rk) is Dictionary:
						_int_fields(copy[rk], ["diff", "gf", "ga"])
				for fk in ["record_fee_paid", "record_fee_received"]:
					if copy.get(fk) is Dictionary:
						_int_fields(copy[fk], ["amount"])
				seasons_out.append(copy)
		cs["seasons"] = seasons_out
		payload["career_summary"] = cs
	if payload.has("inbox") and payload["inbox"] is Dictionary:
		var inbox_raw: Dictionary = payload["inbox"]
		inbox_raw["next_id"] = _as_int(inbox_raw.get("next_id"), 1)
		if inbox_raw.has("emitted_keys"):
			inbox_raw["emitted_keys"] = _string_array(inbox_raw.get("emitted_keys"))
		if inbox_raw.has("messages"):
			var msgs := _dict_list(inbox_raw.get("messages"))
			for m in msgs:
				if m is Dictionary:
					_normalize_inbox_msg_params(m as Dictionary)
			inbox_raw["messages"] = msgs
		payload["inbox"] = inbox_raw
	if payload.has("next_generated_player_id"):
		payload["next_generated_player_id"] = _as_int(payload.get("next_generated_player_id"),
			900_000_001)
	if payload.has("generated_players") and payload["generated_players"] is Dictionary:
		var gen_out := {}
		for pid in payload["generated_players"]:
			var item = payload["generated_players"][pid]
			if not (item is Dictionary):
				continue
			var copy: Dictionary = (item as Dictionary).duplicate(true)
			_int_fields(copy, ["height", "height_cm", "weight", "strong_foot",
				"weak_foot", "skill_moves", "skin_color", "photo", "market_value"])
			copy["citizenship"] = _string_array(copy.get("citizenship"))
			copy["position_other"] = _string_array(copy.get("position_other"))
			gen_out[str(pid)] = copy
		payload["generated_players"] = gen_out
	if payload.has("youth_scouting") and payload["youth_scouting"] is Dictionary:
		var ys: Dictionary = (payload["youth_scouting"] as Dictionary).duplicate(true)
		_int_fields(ys, ["next_scout_seq"])
		for list_key in ["scouts", "pool"]:
			if ys.get(list_key) is Array:
				for s in ys[list_key]:
					if s is Dictionary:
						_int_fields(s, ["experience", "judgement", "price"])
		if ys.get("missions") is Dictionary:
			for sid in ys["missions"]:
				var m = ys["missions"][sid]
				if m is Dictionary:
					_int_fields(m, ["duration_months", "reports_sent"])
		if ys.get("reports") is Array:
			for rep in ys["reports"]:
				if not (rep is Dictionary):
					continue
				_int_fields(rep, ["months_observed"])
				var est = rep.get("estimate")
				if est is Dictionary:
					_int_fields(est, ["ovr_min", "ovr_max", "pot_min", "pot_max"])
					if est.get("stats") is Dictionary:
						for sk in est["stats"]:
							var pair = est["stats"][sk]
							if pair is Array and pair.size() >= 2:
								est["stats"][sk] = [_as_int(pair[0], 1), _as_int(pair[1], 1)]
		payload["youth_scouting"] = ys
	if payload.has("youth_academy") and payload["youth_academy"] is Dictionary:
		var ya: Dictionary = (payload["youth_academy"] as Dictionary).duplicate(true)
		if ya.get("players") is Array:
			for entry in ya["players"]:
				if entry is Dictionary:
					_int_fields(entry, ["weekly_wage", "pot_min", "pot_max", "months_in_academy"])
		payload["youth_academy"] = ya

	if payload.has("schedule") and payload["schedule"] is Array:
		payload["schedule"] = _normalize_schedule(payload["schedule"])
		payload["schedule_version"] = _as_int(payload.get("schedule_version"), 0)

	if payload.has("seasons_completed"):
		payload["seasons_completed"] = _as_int(payload["seasons_completed"], 0)

	if payload.has("competitions") and payload["competitions"] is Array:
		var competitions: Array = []
		for item in payload["competitions"]:
			if not (item is Dictionary):
				continue
			var entry: Dictionary = item.duplicate(true)
			entry["id"] = str(entry.get("id", ""))
			entry["kind"] = str(entry.get("kind", ""))
			entry["label"] = str(entry.get("label", ""))
			if entry.has("country"):
				entry["country"] = str(entry.get("country", ""))
			if entry.has("entrants"):
				entry["entrants"] = _string_array(entry.get("entrants"))
			if entry.has("dates"):
				entry["dates"] = _string_array(entry.get("dates"))
			if entry.get("rounds") is Array:
				for spec in entry["rounds"]:
					if spec is Dictionary:
						spec["name"] = str(spec.get("name", ""))
						spec["legs"] = _as_int(spec.get("legs"), 1)
			if entry.get("winner") != null:
				entry["winner"] = str(entry["winner"])
			competitions.append(entry)
		payload["competitions"] = competitions

	if payload.has("world_seasons") and payload["world_seasons"] is Dictionary:
		var worlds := {}
		for season in payload["world_seasons"]:
			var tables = payload["world_seasons"][season]
			if not (tables is Dictionary):
				continue
			var league_tables := {}
			for league_id in tables:
				var rows: Array = []
				for row in tables[league_id]:
					if not (row is Dictionary):
						continue
					rows.append({
						"club_id": str(row.get("club_id", "")),
						"position": _as_int(row.get("position"), 0),
						"points": _as_int(row.get("points"), 0),
						"played": _as_int(row.get("played"), 0),
					})
				league_tables[str(league_id)] = rows
			worlds[str(season)] = league_tables
		payload["world_seasons"] = worlds

	if payload.has("berths") and payload["berths"] is Dictionary:
		var berths := {}
		for season in payload["berths"]:
			var block = payload["berths"][season]
			if not (block is Dictionary):
				continue
			var by_country := {}
			if block.has("association"):
				by_country[str(block.get("association", ""))] = _berth_block(block)
			else:
				for name in block:
					by_country[str(name)] = _berth_block(block[name])
			berths[str(season)] = by_country
		payload["berths"] = berths

	if payload.has("continental") and payload["continental"] is Dictionary:
		var continental := {}
		for season in payload["continental"]:
			continental[str(season)] = _continental_block(payload["continental"][season])
		payload["continental"] = continental

	if payload.has("results") and payload["results"] is Dictionary:
		payload["results"] = _normalize_results(payload["results"])

	if payload.has("settings") and payload["settings"] is Dictionary:
		var st: Dictionary = (payload["settings"] as Dictionary).duplicate(true)
		var defaults := SettingsStore.match_options()
		st["autosave"] = bool(st.get("autosave", true))
		st["difficulty"] = _norm_difficulty(st.get("difficulty", defaults.get("difficulty", 0.8)))
		st["duration"] = _norm_duration(st.get("duration", defaults.get("duration", MatchPackage.DEFAULT_DURATION)))
		payload["settings"] = st

	if payload.has("match_events") and payload["match_events"] is Dictionary:
		payload["match_events"] = _normalize_match_events(payload["match_events"])

	if payload.has("competition_player_stats") and payload["competition_player_stats"] is Dictionary:
		var cps_out := {}
		for comp_id in payload["competition_player_stats"]:
			var pmap = payload["competition_player_stats"][comp_id]
			if pmap is Dictionary:
				cps_out[str(comp_id)] = _normalize_player_stats_map(pmap)
		payload["competition_player_stats"] = cps_out

	if payload.has("world_leagues") and payload["world_leagues"] is Dictionary:
		var wl_out := {}
		for season_key in payload["world_leagues"]:
			var by_league = payload["world_leagues"][season_key]
			if not (by_league is Dictionary):
				continue
			var leagues_out := {}
			for lid in by_league:
				var st_raw = by_league[lid]
				if not (st_raw is Dictionary):
					continue
				var st_copy: Dictionary = (st_raw as Dictionary).duplicate(true)
				st_copy["simulated_through"] = str(st_copy.get("simulated_through", ""))
				if st_copy.has("league_club_ids"):
					st_copy["league_club_ids"] = _string_array(st_copy.get("league_club_ids"))
				if st_copy.has("schedule") and st_copy["schedule"] is Array:
					st_copy["schedule"] = _normalize_schedule(st_copy["schedule"])
				if st_copy.has("results") and st_copy["results"] is Dictionary:
					st_copy["results"] = _normalize_results(st_copy["results"])
				if st_copy.has("match_events") and st_copy["match_events"] is Dictionary:
					st_copy["match_events"] = _normalize_match_events(st_copy["match_events"])
				if st_copy.has("player_stats") and st_copy["player_stats"] is Dictionary:
					st_copy["player_stats"] = _normalize_player_stats_map(st_copy["player_stats"])
				leagues_out[str(lid)] = st_copy
			wl_out[str(season_key)] = leagues_out
		payload["world_leagues"] = wl_out

	if payload.has("world_league_rosters") and payload["world_league_rosters"] is Dictionary:
		var wlr_out := {}
		for lid in payload["world_league_rosters"]:
			wlr_out[str(lid)] = _string_array(payload["world_league_rosters"][lid])
		payload["world_league_rosters"] = wlr_out

	if payload.has("world_pyramid_rolled") and payload["world_pyramid_rolled"] is Dictionary:
		var wpr_out := {}
		for country_name in payload["world_pyramid_rolled"]:
			wpr_out[str(country_name)] = _as_int(payload["world_pyramid_rolled"][country_name], 0)
		payload["world_pyramid_rolled"] = wpr_out

	if payload.has("world_leagues_archive") and payload["world_leagues_archive"] is Dictionary:
		var wla_out := {}
		for season_key in payload["world_leagues_archive"]:
			var by_league = payload["world_leagues_archive"][season_key]
			if not (by_league is Dictionary):
				continue
			var leagues_out := {}
			for lid in by_league:
				var entry_raw = by_league[lid]
				if not (entry_raw is Dictionary):
					continue
				leagues_out[str(lid)] = _normalize_archive_entry(entry_raw)
			wla_out[str(season_key)] = leagues_out
		payload["world_leagues_archive"] = wla_out

	return Career.new(payload)


static func utc_now() -> String:
	var unix := Time.get_unix_time_from_system()
	var seconds := int(unix)
	var micros := int(round((unix - float(seconds)) * 1000000.0))
	if micros >= 1000000:
		seconds += 1
		micros -= 1000000
	return Time.get_datetime_string_from_unix_time(seconds, false) + ".%06dZ" % micros


static func random_id() -> String:
	var bytes := Crypto.new().generate_random_bytes(16)
	var hex := ""
	for byte in bytes:
		hex += "%02x" % int(byte)
	return hex


static func random_seed() -> int:
	var bytes := Crypto.new().generate_random_bytes(4)
	return int(bytes.decode_u32(0))


static func _string_array(value) -> Array:
	var out: Array = []
	if value is Array:
		for item in value:
			out.append(str(item))
	return out


static func _dict_list(value) -> Array:
	var out: Array = []
	if value is Array:
		for item in value:
			if item is Dictionary:
				out.append(item.duplicate(true))
	return out


static func _offer_list(value) -> Array:
	# Python's from_save walks the offers backwards and keeps the first offer it
	# meets per player, so a save with several offers for one player keeps the
	# newest one and the original order of the rest.
	var kept: Array = []
	var seen := {}
	if value is Array:
		for index in range((value as Array).size() - 1, -1, -1):
			var item = value[index]
			if not (item is Dictionary):
				continue
			var player_id := str(item.get("player_id", ""))
			if seen.has(player_id):
				continue
			seen[player_id] = true
			var offer: Dictionary = item.duplicate(true)
			offer["counter"] = _term_dict(offer.get("counter"))
			offer["demand"] = _term_dict(offer.get("demand"))
			_int_fields(offer, ["amount", "loan_fee", "wage_share", "counter_offers"])
			kept.push_front(offer)
	return kept


static func _pending_list(value) -> Array:
	var out: Array = []
	if value is Array:
		for item in value:
			if not (item is Dictionary):
				continue
			var copy: Dictionary = item.duplicate(true)
			copy["terms"] = _term_dict(copy.get("terms"))
			_int_fields(copy, ["fee", "loan_fee", "wage_share", "market_value", "age"])
			out.append(copy)
	return out


static func _contract_map(value) -> Dictionary:
	var out := {}
	if value is Dictionary:
		for player_id in value:
			var state = value[player_id]
			if not (state is Dictionary):
				continue
			var copy: Dictionary = state.duplicate(true)
			for key in ["demand", "offer", "counter", "agreed"]:
				copy[key] = _term_dict(copy.get(key))
			_int_fields(copy, ["fee", "loan_fee", "wage_share", "counter_offers",
				"rounds", "value"])
			out[str(player_id)] = copy
	return out


static func _negotiation_map(value) -> Dictionary:
	# Renewal talks keep only the keys the prototype writes; terms come back
	# from JSON as floats and are cast back to the prototype's integers.
	var out := {}
	if value is Dictionary:
		for player_id in value:
			var state = value[player_id]
			if not (state is Dictionary):
				continue
			var copy: Dictionary = state.duplicate(true)
			for key in ["demand", "offer", "counter"]:
				if copy.has(key):
					copy[key] = _term_dict(copy.get(key))
			_int_fields(copy, ["counter_offers", "rounds"])
			out[str(player_id)] = copy
	return out


static func _continental_block(value) -> Dictionary:
	if not (value is Dictionary):
		return {}
	var copy: Dictionary = (value as Dictionary).duplicate(true)
	var competitions := {}
	var source_competitions = copy.get("competitions", {})
	if source_competitions is Dictionary:
		for comp in source_competitions:
			var entry = source_competitions[comp]
			if not (entry is Dictionary):
				continue
			var rounds := {}
			var source_rounds = entry.get("rounds", {})
			if source_rounds is Dictionary:
				for round in source_rounds:
					var paths := {}
					for path in source_rounds[round]:
						var item = source_rounds[round][path]
						if not (item is Dictionary):
							continue
						paths[str(path)] = {
							"entrants": _string_array(item.get("entrants")),
							"winners": _string_array(item.get("winners")),
							"losers": _string_array(item.get("losers")),
						}
					rounds[str(round)] = paths
			var normalized: Dictionary = (entry as Dictionary).duplicate(true)
			normalized["league_phase"] = _string_array(entry.get("league_phase"))
			normalized["rounds"] = rounds
			competitions[str(comp)] = normalized
	var rebalanced := {}
	var source_rebalanced = copy.get("rebalanced", {})
	if source_rebalanced is Dictionary:
		for comp in source_rebalanced:
			rebalanced[str(comp)] = _as_int(source_rebalanced[comp], 0)
	copy["competitions"] = competitions
	copy["rebalanced"] = rebalanced
	return copy


static func _berth_block(value) -> Dictionary:
	if not (value is Dictionary):
		return {}
	var copy: Dictionary = (value as Dictionary).duplicate(true)
	copy["association"] = str(copy.get("association", ""))
	copy["rank"] = _as_int(copy.get("rank"), 0)
	copy["eps"] = bool(copy.get("eps", false))
	var entries: Array = []
	for entry in copy.get("berths", []):
		if not (entry is Dictionary):
			continue
		entries.append({
			"competition": str(entry.get("competition", "")),
			"entry": str(entry.get("entry", "")),
			"path": str(entry.get("path", "")),
			"club_id": str(entry.get("club_id", "")),
			"source": str(entry.get("source", "")),
		})
	copy["berths"] = entries
	return copy


static func _delta_map(value) -> Dictionary:
	var out := {}
	if value is Dictionary:
		for club_id in value:
			var delta = value[club_id]
			if not (delta is Dictionary):
				continue
			out[str(club_id)] = {
				"in": _string_array(delta.get("in")),
				"out": _string_array(delta.get("out")),
			}
	return out


static func _history_list(value) -> Array:
	var out := _dict_list(value)
	for record in out:
		_int_fields(record, ["fee"])
		if record.get("overall") != null:
			record["overall"] = float(record["overall"])
	return out


static func _int_fields(target: Dictionary, keys: Array) -> void:
	for key in keys:
		var value = target.get(key)
		if value == null:
			continue
		target[key] = _as_int(value, 0)


static func _term_dict(value):
	# Contract/offer terms are integers in the prototype; JSON hands them back
	# as floats, so a re-save would otherwise change every amount's type.
	if not (value is Dictionary):
		return null
	var copy: Dictionary = value.duplicate(true)
	for key in copy:
		if copy[key] is float and is_equal_approx(float(copy[key]),
				roundf(float(copy[key]))):
			copy[key] = int(copy[key])
	return copy


static func _dict_or_null(value):
	return value.duplicate(true) if value is Dictionary else null


static func _as_int(value, fallback: int) -> int:
	if value == null:
		return fallback
	if value is int or value is float or value is bool:
		return int(value)
	if value is String and value.is_valid_int():
		return int(value)
	return fallback


static func _normalize_schedule(raw_schedule: Array) -> Array:
	var fixtures: Array = []
	for item in raw_schedule:
		if not (item is Dictionary):
			continue
		var fixture := {
			"id": str(item.get("id", "")),
			"round": _as_int(item.get("round"), 0),
			"date": str(item.get("date", "")),
			"home": str(item.get("home", "")),
			"away": str(item.get("away", "")),
		}
		if item.has("stage_round"):
			fixture["stage_round"] = _as_int(item.get("stage_round"), 0)
		if item.has("stage"):
			fixture["stage"] = str(item.get("stage", ""))
		if item.has("competition"):
			fixture["competition"] = str(item.get("competition", ""))
		if item.has("group"):
			fixture["group"] = _as_int(item.get("group"), -1)
		if item.has("tie"):
			fixture["tie"] = str(item.get("tie", ""))
		if item.has("leg"):
			fixture["leg"] = _as_int(item.get("leg"), 0)
		fixtures.append(fixture)
	return fixtures


static func _normalize_results(raw_results: Dictionary) -> Dictionary:
	var normalized := {}
	for fixture_id in raw_results:
		var score = raw_results[fixture_id]
		if score is Dictionary:
			var result := {
				"home": _as_int(score.get("home"), 0),
				"away": _as_int(score.get("away"), 0),
			}
			if score.get("pens") is Dictionary:
				result["pens"] = {
					"home": _as_int(score["pens"].get("home"), 0),
					"away": _as_int(score["pens"].get("away"), 0),
				}
			if score.get("et") is Dictionary:
				result["et"] = {
					"home": _as_int(score["et"].get("home"), 0),
					"away": _as_int(score["et"].get("away"), 0),
				}
			if score.has("decided_by"):
				result["decided_by"] = str(score.get("decided_by", ""))
			if score.has("forfeit"):
				result["forfeit"] = bool(score.get("forfeit", false))
			if score.has("forfeit_loser"):
				result["forfeit_loser"] = str(score.get("forfeit_loser", ""))
			normalized[str(fixture_id)] = result
	return normalized


static func _normalize_match_events(raw_events: Dictionary) -> Dictionary:
	var out := {}
	for fid in raw_events:
		var item = raw_events[fid]
		if not (item is Dictionary):
			continue
		var copy: Dictionary = (item as Dictionary).duplicate(true)
		if copy.has("own"):
			copy["own"] = bool(copy["own"])
		if copy.get("goals") is Array:
			var goals_out: Array = []
			for g in copy["goals"]:
				if not (g is Dictionary):
					continue
				var gc: Dictionary = (g as Dictionary).duplicate(true)
				gc["m"] = _as_int(gc.get("m"), 0)
				gc["t"] = str(gc.get("t", ""))
				gc["p"] = str(gc.get("p", ""))
				gc["a"] = str(gc.get("a", ""))
				gc["pen"] = bool(gc.get("pen", false))
				if gc.has("og"):
					gc["og"] = bool(gc.get("og", false))
				goals_out.append(gc)
			copy["goals"] = goals_out
		if copy.get("cards") is Array:
			var cards_out: Array = []
			for c in copy["cards"]:
				if not (c is Dictionary):
					continue
				var cc: Dictionary = (c as Dictionary).duplicate(true)
				cc["m"] = _as_int(cc.get("m"), 0)
				cc["t"] = str(cc.get("t", ""))
				cc["p"] = str(cc.get("p", ""))
				cc["k"] = str(cc.get("k", "y"))
				cards_out.append(cc)
			copy["cards"] = cards_out
		if copy.get("gk") is Dictionary:
			copy["gk"] = {
				"h": str((copy["gk"] as Dictionary).get("h", "")),
				"a": str((copy["gk"] as Dictionary).get("a", "")),
			}
		if copy.get("subs") is Array:
			var subs_out: Array = []
			for s in copy["subs"]:
				if not (s is Dictionary):
					continue
				var sc: Dictionary = (s as Dictionary).duplicate(true)
				sc["m"] = _as_int(sc.get("m"), 0)
				sc["t"] = str(sc.get("t", ""))
				sc["in"] = str(sc.get("in", ""))
				sc["out"] = str(sc.get("out", ""))
				subs_out.append(sc)
			copy["subs"] = subs_out
		if copy.get("injuries") is Array:
			var inj_out: Array = []
			for inj in copy["injuries"]:
				if not (inj is Dictionary):
					continue
				var ic: Dictionary = (inj as Dictionary).duplicate(true)
				ic["m"] = _as_int(ic.get("m"), 0)
				ic["t"] = str(ic.get("t", ""))
				ic["p"] = str(ic.get("p", ""))
				ic["kind"] = str(ic.get("kind", ""))
				inj_out.append(ic)
			copy["injuries"] = inj_out
		if copy.get("lineups") is Dictionary:
			var lu_out := {}
			for side in copy["lineups"]:
				var side_raw = copy["lineups"][side]
				if side_raw is Dictionary:
					lu_out[str(side)] = {
						"formation": str((side_raw as Dictionary).get("formation", "")),
						"xi": _string_array((side_raw as Dictionary).get("xi")),
					}
			copy["lineups"] = lu_out
		for pair_key in ["et", "pens"]:
			if copy.has(pair_key):
				if copy[pair_key] is Dictionary:
					copy[pair_key] = {
						"home": _as_int((copy[pair_key] as Dictionary).get("home"), 0),
						"away": _as_int((copy[pair_key] as Dictionary).get("away"), 0),
					}
				else:
					copy[pair_key] = null
		if copy.has("decided_by"):
			copy["decided_by"] = str(copy.get("decided_by", ""))
		out[str(fid)] = copy
	return out


static func _normalize_player_stats_map(raw_map: Dictionary) -> Dictionary:
	var out := {}
	for pid in raw_map:
		var rec = raw_map[pid]
		if not (rec is Dictionary):
			continue
		var copy: Dictionary = (rec as Dictionary).duplicate(true)
		if copy.has("club_id"):
			copy["club_id"] = str(copy.get("club_id", ""))
		_int_fields(copy, [
			"apps", "starts", "minutes", "goals", "assists",
			"yellow", "red", "clean_sheets", "goals_conceded",
		])
		out[str(pid)] = copy
	return out


static func _normalize_archive_table(rows_raw) -> Array:
	var out: Array = []
	if not (rows_raw is Array):
		return out
	for row in rows_raw:
		if not (row is Dictionary):
			continue
		var copy: Dictionary = (row as Dictionary).duplicate(true)
		if copy.has("club_id"):
			copy["club_id"] = str(copy.get("club_id", ""))
		if copy.has("club_name"):
			copy["club_name"] = str(copy.get("club_name", ""))
		_int_fields(copy, [
			"position", "played", "won", "drawn", "lost",
			"goals_for", "goals_against", "goal_difference", "points",
		])
		out.append(copy)
	return out


static func _normalize_archive_entry(raw_entry: Dictionary) -> Dictionary:
	var copy: Dictionary = raw_entry.duplicate(true)
	if copy.has("league_id"):
		copy["league_id"] = str(copy.get("league_id", ""))
	if copy.has("table"):
		copy["table"] = _normalize_archive_table(copy["table"])
	if copy.get("stages") is Dictionary:
		var stages_out := {}
		for stage_id in copy["stages"]:
			var st = copy["stages"][stage_id]
			if not (st is Dictionary):
				continue
			var st_copy: Dictionary = (st as Dictionary).duplicate(true)
			st_copy["kind"] = str(st_copy.get("kind", ""))
			var tables_out: Array = []
			if st_copy.get("tables") is Array:
				for tbl in st_copy["tables"]:
					tables_out.append(_normalize_archive_table(tbl))
			st_copy["tables"] = tables_out
			stages_out[str(stage_id)] = st_copy
		copy["stages"] = stages_out
	if copy.get("decided") is Dictionary:
		var dec_out := {}
		for stage_id in copy["decided"]:
			var d = copy["decided"][stage_id]
			if d is Dictionary:
				dec_out[str(stage_id)] = {
					"winner": str((d as Dictionary).get("winner", "")),
					"loser": str((d as Dictionary).get("loser", "")),
				}
		copy["decided"] = dec_out
	if copy.get("leaders") is Dictionary:
		var lead_out := {}
		for cat in copy["leaders"]:
			var arr = copy["leaders"][cat]
			var arr_out: Array = []
			if arr is Array:
				for row in arr:
					if not (row is Dictionary):
						continue
					var rcopy: Dictionary = (row as Dictionary).duplicate(true)
					if rcopy.has("player_id"):
						rcopy["player_id"] = str(rcopy.get("player_id", ""))
					if rcopy.has("name"):
						rcopy["name"] = str(rcopy.get("name", ""))
					if rcopy.has("club_id"):
						rcopy["club_id"] = str(rcopy.get("club_id", ""))
					_int_fields(rcopy, ["apps", "minutes", "value", "ga"])
					arr_out.append(rcopy)
			lead_out[str(cat)] = arr_out
		copy["leaders"] = lead_out
	return copy


static func _normalize_inbox_msg_params(msg: Dictionary) -> void:
	for pk in ["sender_params", "subject_params", "body_params"]:
		if msg.get(pk) is Dictionary:
			msg[pk] = _normalize_loc_params(msg[pk])
	var action = msg.get("action")
	if action is Dictionary:
		var act: Dictionary = action
		for pk in ["label_params", "chosen_label_params", "resolution_note_params"]:
			if act.get(pk) is Dictionary:
				act[pk] = _normalize_loc_params(act[pk])
		var opts = act.get("options")
		if opts is Array:
			for opt in opts:
				if opt is Dictionary:
					var o: Dictionary = opt
					for pk in ["label_params", "reason_params"]:
						if o.get(pk) is Dictionary:
							o[pk] = _normalize_loc_params(o[pk])


static func _normalize_loc_params(value):
	if value is Dictionary:
		var out := {}
		for k in value:
			out[str(k)] = _normalize_loc_params(value[k])
		return out
	if value is Array:
		var out: Array = []
		for item in value:
			out.append(_normalize_loc_params(item))
		return out
	if value is float:
		var f: float = value
		if is_finite(f) and f == floor(f) and absf(f) < 9007199254740992.0:
			return int(f)
	return value
