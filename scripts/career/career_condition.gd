class_name CareerCondition
extends RefCounted
# Player condition, season stats and match outcomes ported from
# server/career/condition.py. Career stores the prototype's player_state map in
# its JSON, so these helpers read and write career.data directly.

const STAT_KEYS := [
	"apps", "starts", "minutes", "goals", "assists", "yellow", "red", "clean_sheets",
	"goals_conceded",
]
const DEFAULT_COMPETITION := "league"
const FATIGUE_PER_MATCH := 35
const FATIGUE_PER_SUB := 15
const FATIGUE_RECOVERY_PER_DAY := 4
const YELLOW_SUSPENSION_THRESHOLD := 5
const INJURY_TYPES := ["Muscle", "Ligaments", "Ankle", "Knee", "Thigh"]
const INJURY_DAYS := [7, 10, 14, 21, 28]


static func empty_stats() -> Dictionary:
	var stats := {}
	for key in STAT_KEYS:
		stats[key] = 0
	return stats


static func default_player_state() -> Dictionary:
	return {
		"fatigue": 100,
		"injury": null,
		"suspension": null,
		"stats": empty_stats(),
		"stats_by_competition": {},
		"available_matches": 0,
		"expected_minutes": 0,
	}


static func competition_key(career: Career) -> String:
	return career.league_id if not career.league_id.is_empty() else DEFAULT_COMPETITION


static func competition_stats(state: Dictionary, competition_id: String) -> Dictionary:
	if not (state.get("stats_by_competition") is Dictionary):
		state["stats_by_competition"] = {}
	var blocks: Dictionary = state["stats_by_competition"]
	var block = blocks.get(competition_id)
	if not (block is Dictionary):
		block = {}
	for key in STAT_KEYS:
		if not block.has(key):
			block[key] = 0
	blocks[competition_id] = block
	return block


static func ensure_player_states(career: Career, player_ids: Array) -> void:
	if not (career.data.get("player_state") is Dictionary):
		career.data["player_state"] = {}
	var states: Dictionary = career.data["player_state"]
	var current := competition_key(career)
	for player_id in player_ids:
		var key := str(player_id)
		var state = states.get(key)
		if not (state is Dictionary):
			state = default_player_state()
		for field in ["fatigue", "injury", "suspension", "available_matches",
				"expected_minutes"]:
			if not state.has(field):
				state[field] = default_player_state()[field]
		if not (state.get("stats") is Dictionary):
			state["stats"] = empty_stats()
		for stat_key in STAT_KEYS:
			if not state["stats"].has(stat_key):
				state["stats"][stat_key] = 0
		competition_stats(state, current)
		states[key] = state
	if career.data.get("condition_date") == null:
		career.data["condition_date"] = career.date


static func reset_season_state(career: Career) -> void:
	# New season, clean slate: fatigue, injuries, suspensions and last season's
	# stats do not carry over (condition.py reset_season_state).
	var states = career.data.get("player_state")
	if states is Dictionary:
		for state in states.values():
			if not (state is Dictionary):
				continue
			state["fatigue"] = 100
			state["injury"] = null
			state["suspension"] = null
			state["stats"] = empty_stats()
			state["stats_by_competition"] = {}
			state["available_matches"] = 0
			state["expected_minutes"] = 0
	career.data["condition_date"] = career.season_start


static func recover_condition(career: Career, target_date: String) -> void:
	var states = career.data.get("player_state")
	if not (states is Dictionary) or states.is_empty():
		career.data["condition_date"] = target_date
		return
	var previous = career.data.get("condition_date")
	if previous == null:
		career.data["condition_date"] = target_date
		return
	var elapsed := CareerSeason.days_between(str(previous), target_date)
	if elapsed <= 0:
		return
	for state in states.values():
		var fatigue := int(state.get("fatigue", 0))
		state["fatigue"] = mini(100, fatigue + FATIGUE_RECOVERY_PER_DAY * elapsed)
		var injury = state.get("injury")
		if injury is Dictionary and str(injury.get("until", "")) <= target_date:
			state["injury"] = null
	career.data["condition_date"] = target_date


static func blocked_player_ids(career: Career) -> Array:
	var blocked: Array = []
	var states = career.data.get("player_state")
	if not (states is Dictionary):
		return blocked
	for player_id in states:
		var state = states[player_id]
		if not (state is Dictionary):
			continue
		if state.get("injury"):
			blocked.append(str(player_id))
			continue
		var suspension = state.get("suspension")
		if suspension is Dictionary and int(suspension.get("matches", 0)) > 0:
			blocked.append(str(player_id))
	return blocked


static func apply_match_outcome(career: Career, fixture: Dictionary, setup: Dictionary,
		match: Dictionary, competition_id: String = "",
		real_fatigue_map: Dictionary = {}, forfeit_mode: bool = false,
		ended_minute_override: int = -1) -> Array:
	var side := "home" if bool(setup.get("home", false)) else "away"
	var competition := competition_id if not competition_id.is_empty() \
		else competition_key(career)
	var lineup: Dictionary = setup["%s_lineup" % side]
	var starters: Array = []
	for slot in lineup["slots"]:
		starters.append(slot["player"])
	var bench: Array = lineup.get("bench", [])
	var events: Array = []
	for event in match.get("events", []):
		if str(event.get("team", "")) == side:
			events.append(event)

	var states: Dictionary = career.data.get("player_state", {})
	var suspended_before := {}
	var injured_before := {}
	for player_id in states:
		var state = states[player_id]
		if not (state is Dictionary):
			continue
		if int(_dict(state.get("suspension")).get("matches", 0)) > 0:
			suspended_before[str(player_id)] = true
		if state.get("injury"):
			injured_before[str(player_id)] = true
	for raw_pid in career.player_ids:
		var pid := str(raw_pid)
		if suspended_before.has(pid) or injured_before.has(pid):
			continue
		var pstate := _player_state(career, pid)
		pstate["available_matches"] = int(pstate.get("available_matches", 0)) + 1

	var score = match.get("score")
	if not (score is Dictionary):
		score = {}
	var has_et := (score as Dictionary).get("et") is Dictionary \
		or match.get("et") is Dictionary
	var base_minutes := ended_minute_override if ended_minute_override > 0 else (120 if has_et else 90)

	var minutes := {}
	for player in starters:
		minutes[str(player["id"])] = base_minutes
	var blocks := {}
	var player_names := {}
	for player in starters + bench:
		var pid := str(player["id"])
		var state := _player_state(career, player["id"])
		blocks[pid] = [
			state["stats"], competition_stats(state, competition),
		]
		player_names[pid] = str(player.get("name", ""))
	var outcome_events: Array = []

	for event in events:
		var minute := int(event.get("minute", 0))
		var player := _dict(event.get("player"))
		var player_id := str(player.get("id", ""))
		if player_id.is_empty() or not blocks.has(player_id):
			continue
		var total: Dictionary = blocks[player_id][0]
		var by_competition: Dictionary = blocks[player_id][1]
		match str(event.get("type", "")):
			"sub":
				var outgoing := _dict(event.get("player_out"))
				var outgoing_id := str(outgoing.get("id", ""))
				if not outgoing_id.is_empty():
					minutes[outgoing_id] = mini(int(minutes.get(outgoing_id, base_minutes)), minute)
				minutes[player_id] = maxi(0, base_minutes - minute)
				_bump(total, "apps")
				_bump(by_competition, "apps")
			"goal", "penalty":
				_bump(total, "goals")
				_bump(by_competition, "goals")
				var assist := _dict(event.get("assist"))
				var assist_id := str(assist.get("id", ""))
				if blocks.has(assist_id):
					_bump(blocks[assist_id][0], "assists")
					_bump(blocks[assist_id][1], "assists")
			"yellow":
				_bump(total, "yellow")
				_bump(by_competition, "yellow")
				if int(total.get("yellow", 0)) % YELLOW_SUSPENSION_THRESHOLD == 0:
					_add_suspension(_player_state(career, player_id), "yellow")
					outcome_events.append({
						"type": "squad.suspension",
						"player_id": player_id,
						"player_name": str(player_names.get(player_id, "")),
						"detail": "yellow",
					})
			"yellow_red":
				_bump(total, "yellow")
				_bump(by_competition, "yellow")
				_bump(total, "red")
				_bump(by_competition, "red")
				minutes[player_id] = mini(int(minutes.get(player_id, base_minutes)), minute)
				_add_suspension(_player_state(career, player_id), "red")
				outcome_events.append({
					"type": "squad.suspension",
					"player_id": player_id,
					"player_name": str(player_names.get(player_id, "")),
					"detail": "red",
				})
			"red":
				_bump(total, "red")
				_bump(by_competition, "red")
				minutes[player_id] = mini(int(minutes.get(player_id, base_minutes)), minute)
				_add_suspension(_player_state(career, player_id), "red")
				outcome_events.append({
					"type": "squad.suspension",
					"player_id": player_id,
					"player_name": str(player_names.get(player_id, "")),
					"detail": "red",
				})
			"injury":
				var state := _player_state(career, player_id)
				var fallback := _injury_for(career, fixture, player_id)
				var injury_type := str(event.get("injury_type", fallback["type"]))
				var injury_until := str(event.get("injury_until", fallback["until"]))
				state["injury"] = {
					"type": injury_type,
					"until": injury_until,
				}
				outcome_events.append({
					"type": "squad.injury",
					"player_id": player_id,
					"player_name": str(player_names.get(player_id, "")),
					"detail": injury_type,
					"until": injury_until,
				})

	for player in starters:
		var total: Dictionary = blocks[str(player["id"])][0]
		var by_competition: Dictionary = blocks[str(player["id"])][1]
		_bump(total, "apps")
		_bump(total, "starts")
		_bump(by_competition, "apps")
		_bump(by_competition, "starts")
	for player_id in minutes:
		if not blocks.has(player_id):
			continue
		_bump(blocks[player_id][0], "minutes", maxi(0, int(minutes[player_id])))
		_bump(blocks[player_id][1], "minutes", maxi(0, int(minutes[player_id])))

	var goals_against := int((score as Dictionary).get("away" if side == "home" else "home", 0))
	var keeper_id := ""
	for slot in lineup["slots"]:
		if str(slot.get("position", "")) == "GK":
			keeper_id = str(slot["player"].get("id", ""))
			break
	if keeper_id.is_empty():
		for player in starters:
			if str(player.get("role", "")) == "GK":
				keeper_id = str(player.get("id", ""))
				break
	if not forfeit_mode:
		if not keeper_id.is_empty() and blocks.has(keeper_id) and goals_against == 0:
			_bump(blocks[keeper_id][0], "clean_sheets")
			_bump(blocks[keeper_id][1], "clean_sheets")

		# Track goalkeeper substitutions to attribute opponent goals to the keeper on the pitch.
		var gk_subs: Array = []
		for event in events:
			if str(event.get("type", "")) != "sub":
				continue
			var in_p := _dict(event.get("player"))
			var out_p := _dict(event.get("player_out"))
			var in_id := str(in_p.get("id", ""))
			var out_id := str(out_p.get("id", ""))
			if str(in_p.get("role", "")) == "GK" or out_id == keeper_id:
				gk_subs.append({
					"minute": int(event.get("minute", 0)),
					"in_id": in_id,
					"out_id": out_id,
				})
		gk_subs.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
			return int(a["minute"]) < int(b["minute"]))
		var opp_goal_events := 0
		for event in match.get("events", []):
			if not (event is Dictionary):
				continue
			if not (str(event.get("type", "")) in ["goal", "penalty", "own_goal"]):
				continue
			if str(event.get("team", "")) == side:
				continue
			opp_goal_events += 1
			var goal_min := int(event.get("minute", 0))
			var active_gk := keeper_id
			for gsub in gk_subs:
				if int(gsub["minute"]) <= goal_min and not str(gsub["in_id"]).is_empty():
					if str(gsub["out_id"]) == active_gk or active_gk.is_empty():
						active_gk = str(gsub["in_id"])
			if active_gk.is_empty():
				active_gk = keeper_id
			if not active_gk.is_empty() and blocks.has(active_gk):
				_bump(blocks[active_gk][0], "goals_conceded")
				_bump(blocks[active_gk][1], "goals_conceded")
		if opp_goal_events == 0 and goals_against > 0 and not keeper_id.is_empty() and blocks.has(keeper_id):
			_bump(blocks[keeper_id][0], "goals_conceded", goals_against)
			_bump(blocks[keeper_id][1], "goals_conceded", goals_against)

	if not real_fatigue_map.is_empty() or forfeit_mode:
		for pid in minutes:
			var state := _player_state(career, pid)
			var current_fat := int(state.get("fatigue", 100))
			if real_fatigue_map.has(pid):
				var real_fat := clampi(int(real_fatigue_map[pid]), 0, 100)
				if forfeit_mode:
					state["fatigue"] = clampi(mini(real_fat, current_fat - FATIGUE_PER_SUB), 0, 100)
				else:
					state["fatigue"] = real_fat
			else:
				if forfeit_mode:
					state["fatigue"] = clampi(current_fat - FATIGUE_PER_SUB, 0, 100)
				else:
					var drop := FATIGUE_PER_MATCH if int(minutes[pid]) >= 60 else FATIGUE_PER_SUB
					state["fatigue"] = maxi(0, current_fat - drop)
	else:
		for player in starters:
			var state := _player_state(career, player["id"])
			state["fatigue"] = maxi(0, int(state.get("fatigue", 0)) - FATIGUE_PER_MATCH)
		for event in events:
			if str(event.get("type", "")) != "sub":
				continue
			var player_id := str(_dict(event.get("player")).get("id", ""))
			if not player_id.is_empty():
				var state := _player_state(career, player_id)
				state["fatigue"] = maxi(0, int(state.get("fatigue", 0)) - FATIGUE_PER_SUB)

	for player_id in suspended_before:
		var state := _player_state(career, player_id)
		var suspension: Dictionary = state.get("suspension") \
			if state.get("suspension") is Dictionary else {}
		var matches := int(suspension.get("matches", 0)) - 1
		if matches > 0:
			var next: Dictionary = suspension.duplicate()
			next["matches"] = matches
			state["suspension"] = next
		else:
			state["suspension"] = null
	return outcome_events


static func _player_state(career: Career, player_id) -> Dictionary:
	if not (career.data.get("player_state") is Dictionary):
		career.data["player_state"] = {}
	var states: Dictionary = career.data["player_state"]
	var key := str(player_id)
	if not (states.get(key) is Dictionary):
		states[key] = default_player_state()
	return states[key]


static func _dict(value) -> Dictionary:
	return value if value is Dictionary else {}


static func _injury_for(career: Career, fixture: Dictionary, player_id: String) -> Dictionary:
	var rng := RandomNumberGenerator.new()
	rng.seed = ("%d:%s:injury:%s" % [
		career.seed, str(fixture.get("id", "")), player_id,
	]).hash()
	var days: int = INJURY_DAYS[rng.randi_range(0, INJURY_DAYS.size() - 1)]
	return {
		"type": INJURY_TYPES[rng.randi_range(0, INJURY_TYPES.size() - 1)],
		"until": CareerSeason.add_days(str(fixture.get("date", "")), days),
	}


static func _add_suspension(state: Dictionary, reason: String) -> void:
	var current := _dict(state.get("suspension"))
	var matches := maxi(1, int(current.get("matches", 0)))
	state["suspension"] = {"matches": matches, "reason": reason}


static func _bump(stats: Dictionary, key: String, amount: int = 1) -> void:
	stats[key] = int(stats.get(key, 0)) + amount
