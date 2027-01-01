class_name CareerMatchEvents
extends RefCounted
# Lightweight deterministic match-event generator for AI-vs-AI fixtures and
# protocol serializer for the player's own matches. Produces compact JSON for
# career.data["match_events"] and updates competition_player_stats / world
# league player_stats.

const GOAL_WEIGHTS := {
	"CF": 5.0,
	"AM": 3.0,
	"LM": 2.6,
	"RM": 2.6,
	"CM": 1.4,
	"DM": 0.8,
	"CB": 0.45,
	"LB": 0.45,
	"RB": 0.45,
	"GK": 0.02,
}

const ASSIST_WEIGHTS := {
	"AM": 3.4,
	"LM": 3.4,
	"RM": 3.4,
	"CM": 2.6,
	"CF": 1.6,
	"LB": 1.6,
	"RB": 1.6,
	"DM": 1.1,
	"CB": 0.35,
	"GK": 0.05,
}

const CARD_WEIGHTS := {
	"CB": 2.2,
	"DM": 2.2,
	"LB": 1.7,
	"RB": 1.7,
	"CM": 1.4,
	"AM": 0.9,
	"LM": 0.9,
	"RM": 0.9,
	"CF": 0.8,
	"GK": 0.15,
}

const YELLOW_COUNTS := [0, 1, 2, 3, 4, 5]
const YELLOW_WEIGHTS := [14.0, 28.0, 30.0, 18.0, 8.0, 2.0]


static func simulate_events(
	seed: int,
	season_key: String,
	comp_id: String,
	fixture: Dictionary,
	score: Dictionary,
	home_roster: Array,
	away_roster: Array
) -> Dictionary:
	var fixture_id := str(fixture.get("id", ""))
	var rng := CareerRng.seeded("%d:%s:%s:%s:ai_events" % [
		seed, season_key, comp_id, fixture_id,
	])
	var has_et := score.get("et") is Dictionary
	var base_min := 120 if has_et else 90
	var final_h := maxi(0, int(score.get("home", 0)))
	var final_a := maxi(0, int(score.get("away", 0)))

	var home_team := _pick_team(rng, home_roster, base_min)
	var away_team := _pick_team(rng, away_roster, base_min)
	var teams := {"h": home_team, "a": away_team}

	# Cards (generated first so red cards cap player minutes & eligibility).
	var cards: Array = []
	for side in ["h", "a"]:
		var team: Dictionary = teams[side]
		var participants: Array = team["participants"]
		if participants.is_empty():
			continue
		var yellows := _weighted_int(rng, YELLOW_COUNTS, YELLOW_WEIGHTS)
		var first_yellows: Array = []
		var yellow_set := {}
		var sent_off := {}
		for _i in range(yellows):
			var minute := rng.randint(10, base_min - 1)
			var active := _active_at(participants, minute, sent_off, yellow_set)
			if active.is_empty():
				continue
			var chosen := _pick_weighted(rng, active, _card_weight)
			if chosen.is_empty():
				continue
			var pid := str(chosen["id"])
			yellow_set[pid] = true
			first_yellows.append({"p": chosen, "m": minute})
			cards.append({"m": minute, "t": side, "p": pid, "k": "y"})
		for entry in first_yellows:
			if rng.next_float() < 0.04:
				var chosen: Dictionary = entry["p"]
				var pid := str(chosen["id"])
				var m1 := int(entry["m"])
				var leave := int(chosen["leave"])
				if m1 + 2 < leave:
					var m2 := rng.randint(mini(m1 + 5, leave), leave)
					cards.append({"m": m2, "t": side, "p": pid, "k": "yr"})
					chosen["leave"] = mini(leave, m2)
					sent_off[pid] = true
		if rng.next_float() < 0.05:
			var minute := rng.randint(18, base_min - 1)
			var active := _active_at(participants, minute, sent_off, {})
			if not active.is_empty():
				var chosen := _pick_weighted(rng, active, _card_weight)
				if not chosen.is_empty():
					var pid := str(chosen["id"])
					cards.append({"m": minute, "t": side, "p": pid, "k": "r"})
					chosen["leave"] = mini(int(chosen["leave"]), minute)
					sent_off[pid] = true

	# Goals & assists.
	var goals: Array = []
	if has_et:
		var et: Dictionary = score["et"]
		var et_h := maxi(0, int(et.get("home", 0)))
		var et_a := maxi(0, int(et.get("away", 0)))
		var reg_h := maxi(0, final_h - et_h)
		var reg_a := maxi(0, final_a - et_a)
		_append_goals(rng, goals, "h", home_team, reg_h, 1, 90)
		_append_goals(rng, goals, "a", away_team, reg_a, 1, 90)
		_append_goals(rng, goals, "h", home_team, et_h, 91, 120)
		_append_goals(rng, goals, "a", away_team, et_a, 91, 120)
	else:
		_append_goals(rng, goals, "h", home_team, final_h, 1, 90)
		_append_goals(rng, goals, "a", away_team, final_a, 1, 90)

	goals.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		var ma := int(a["m"])
		var mb := int(b["m"])
		if ma != mb:
			return ma < mb
		return str(a["p"]) < str(b["p"]))
	cards.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		var ma := int(a["m"])
		var mb := int(b["m"])
		if ma != mb:
			return ma < mb
		return str(a["p"]) < str(b["p"]))

	var appearances: Array = []
	for side in ["h", "a"]:
		var team: Dictionary = teams[side]
		for p in team["participants"]:
			var mins := maxi(1, int(p["leave"]) - int(p["enter"]))
			appearances.append({
				"p": str(p["id"]),
				"t": side,
				"start": bool(p["start"]),
				"min": mins,
			})

	var event := {
		"goals": goals,
		"cards": cards,
		"gk": {
			"h": str(home_team.get("gk", "")),
			"a": str(away_team.get("gk", "")),
		},
	}
	return {
		"event": event,
		"appearances": appearances,
		"score": {"home": final_h, "away": final_a},
	}


static func from_own_match(fixture: Dictionary, setup: Dictionary,
		score: Dictionary, match: Dictionary) -> Dictionary:
	var goals: Array = []
	var cards: Array = []
	var subs: Array = []
	var injuries: Array = []
	var yellow_counts := {}

	for ev in match.get("events", []):
		if not (ev is Dictionary):
			continue
		var minute := int(ev.get("minute", 0))
		var side := "h" if str(ev.get("team", "")) == "home" else "a"
		var player = ev.get("player")
		var pid := str((player as Dictionary).get("id", "")) if player is Dictionary else ""
		match str(ev.get("type", "")):
			"goal", "penalty":
				var assist = ev.get("assist")
				var aid := str((assist as Dictionary).get("id", "")) if assist is Dictionary else ""
				goals.append({
					"m": minute,
					"t": side,
					"p": pid,
					"a": aid,
					"pen": str(ev.get("type", "")) == "penalty",
				})
			"own_goal":
				goals.append({
					"m": minute,
					"t": side,
					"p": pid,
					"a": "",
					"pen": false,
					"og": true,
				})
			"yellow":
				var key := "%s:%s" % [side, pid]
				var prev := int(yellow_counts.get(key, 0)) + 1
				yellow_counts[key] = prev
				cards.append({
					"m": minute,
					"t": side,
					"p": pid,
					"k": "yr" if prev >= 2 else "y",
				})
			"yellow_red":
				var key := "%s:%s" % [side, pid]
				yellow_counts[key] = maxi(2, int(yellow_counts.get(key, 0)) + 1)
				cards.append({
					"m": minute,
					"t": side,
					"p": pid,
					"k": "yr",
				})
			"red":
				cards.append({"m": minute, "t": side, "p": pid, "k": "r"})
			"sub":
				var out_p = ev.get("player_out")
				var out_id := str((out_p as Dictionary).get("id", "")) if out_p is Dictionary else ""
				subs.append({"m": minute, "t": side, "in": pid, "out": out_id})
			"injury":
				injuries.append({
					"m": minute,
					"t": side,
					"p": pid,
					"kind": str(ev.get("injury_type", "")),
				})

	var home_lu: Dictionary = setup.get("home_lineup", {}) if setup.get("home_lineup") is Dictionary else {}
	var away_lu: Dictionary = setup.get("away_lineup", {}) if setup.get("away_lineup") is Dictionary else {}
	var et_val = null
	if score.get("et") is Dictionary:
		et_val = {
			"home": int((score["et"] as Dictionary).get("home", 0)),
			"away": int((score["et"] as Dictionary).get("away", 0)),
		}
	var pens_val = null
	if score.get("pens") is Dictionary:
		pens_val = {
			"home": int((score["pens"] as Dictionary).get("home", 0)),
			"away": int((score["pens"] as Dictionary).get("away", 0)),
		}
	return {
		"own": true,
		"goals": goals,
		"cards": cards,
		"gk": {
			"h": _lineup_gk(home_lu),
			"a": _lineup_gk(away_lu),
		},
		"subs": subs,
		"injuries": injuries,
		"lineups": {
			"h": _lineup_summary(home_lu),
			"a": _lineup_summary(away_lu),
		},
		"et": et_val,
		"pens": pens_val,
		"decided_by": str(score.get("decided_by", "")),
	}


static func apply_to_player_stats(stats_map: Dictionary, fixture: Dictionary,
		sim_out: Dictionary) -> void:
	var home_club := str(fixture.get("home", ""))
	var away_club := str(fixture.get("away", ""))
	var appearances: Array = sim_out.get("appearances", [])
	for app in appearances:
		var pid := str(app.get("p", ""))
		if pid.is_empty():
			continue
		var club_id := home_club if str(app.get("t", "h")) == "h" else away_club
		var rec := _ensure_stat_row(stats_map, pid, club_id)
		rec["club_id"] = club_id
		rec["apps"] = int(rec.get("apps", 0)) + 1
		if bool(app.get("start", false)):
			rec["starts"] = int(rec.get("starts", 0)) + 1
		rec["minutes"] = int(rec.get("minutes", 0)) + maxi(0, int(app.get("min", 0)))

	var event: Dictionary = sim_out.get("event", {})
	for g in event.get("goals", []):
		if bool(g.get("og", false)):
			continue
		var pid := str(g.get("p", ""))
		var club_id := home_club if str(g.get("t", "h")) == "h" else away_club
		if not pid.is_empty() and stats_map.has(pid):
			var rec: Dictionary = stats_map[pid]
			rec["goals"] = int(rec.get("goals", 0)) + 1
		var aid := str(g.get("a", ""))
		if not aid.is_empty() and stats_map.has(aid):
			var arec: Dictionary = stats_map[aid]
			arec["assists"] = int(arec.get("assists", 0)) + 1
			if str(arec.get("club_id", "")).is_empty():
				arec["club_id"] = club_id

	for c in event.get("cards", []):
		var pid := str(c.get("p", ""))
		if pid.is_empty() or not stats_map.has(pid):
			continue
		var rec: Dictionary = stats_map[pid]
		var kind := str(c.get("k", "y"))
		if kind == "y":
			rec["yellow"] = int(rec.get("yellow", 0)) + 1
		elif kind == "yr":
			rec["yellow"] = int(rec.get("yellow", 0)) + 1
			rec["red"] = int(rec.get("red", 0)) + 1
		elif kind == "r":
			rec["red"] = int(rec.get("red", 0)) + 1

	var score: Dictionary = sim_out.get("score", {})
	var final_h := maxi(0, int(score.get("home", 0)))
	var final_a := maxi(0, int(score.get("away", 0)))
	var gk: Dictionary = event.get("gk", {}) if event.get("gk") is Dictionary else {}
	var gk_h := str(gk.get("h", ""))
	if not gk_h.is_empty() and stats_map.has(gk_h):
		var hrec: Dictionary = stats_map[gk_h]
		if final_a == 0:
			hrec["clean_sheets"] = int(hrec.get("clean_sheets", 0)) + 1
		hrec["goals_conceded"] = int(hrec.get("goals_conceded", 0)) + final_a
	var gk_a := str(gk.get("a", ""))
	if not gk_a.is_empty() and stats_map.has(gk_a):
		var arec: Dictionary = stats_map[gk_a]
		if final_h == 0:
			arec["clean_sheets"] = int(arec.get("clean_sheets", 0)) + 1
		arec["goals_conceded"] = int(arec.get("goals_conceded", 0)) + final_h


static func record_ai_fixture(career: Career, catalog: TeamCatalog,
		fixture: Dictionary, score: Dictionary, comp_id: String,
		roster_cache: Dictionary = {}) -> void:
	if career == null or catalog == null or fixture.is_empty() or score.is_empty():
		return
	var fid := str(fixture.get("id", ""))
	if fid.is_empty():
		return
	if not (career.data.get("match_events") is Dictionary):
		career.data["match_events"] = {}
	var events_map: Dictionary = career.data["match_events"]
	if events_map.has(fid):
		return
	var home_id := str(fixture.get("home", ""))
	var away_id := str(fixture.get("away", ""))
	if home_id.is_empty() or away_id.is_empty():
		return
	var home_roster := _roster_for(catalog, career, home_id, roster_cache)
	var away_roster := _roster_for(catalog, career, away_id, roster_cache)
	var comp := comp_id if not comp_id.is_empty() else str(fixture.get("competition", career.league_id))
	var sim_out := simulate_events(
		career.seed, career.season_start, comp, fixture, score,
		home_roster, away_roster)
	events_map[fid] = sim_out["event"]
	if not (career.data.get("competition_player_stats") is Dictionary):
		career.data["competition_player_stats"] = {}
	var cps: Dictionary = career.data["competition_player_stats"]
	if not (cps.get(comp) is Dictionary):
		cps[comp] = {}
	apply_to_player_stats(cps[comp], fixture, sim_out)


static func _roster_for(catalog: TeamCatalog, career: Career, club_id: String,
		cache: Dictionary) -> Array:
	if cache.has(club_id):
		return cache[club_id]
	var roster := CareerSquad.roster(catalog, career, int(club_id), false)
	cache[club_id] = roster
	return roster


static func _ensure_stat_row(stats_map: Dictionary, pid: String, club_id: String) -> Dictionary:
	var rec = stats_map.get(pid)
	if not (rec is Dictionary):
		rec = CareerCondition.empty_stats()
		rec["club_id"] = club_id
		stats_map[pid] = rec
	return rec


static func _pick_team(rng: CareerRng, roster: Array, base_min: int) -> Dictionary:
	if roster.is_empty():
		return {"participants": [], "gk": ""}
	var ordered: Array = roster.duplicate()
	ordered.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		var oa := float(a.get("overall", 50.0))
		var ob := float(b.get("overall", 50.0))
		if not is_equal_approx(oa, ob):
			return oa > ob
		return str(a.get("id", "")) < str(b.get("id", "")))

	var starters: Array = []
	var used := {}
	var gk_id := ""
	for p in ordered:
		if str(p.get("role", "")) == "GK":
			starters.append(p)
			gk_id = str(p.get("id", ""))
			used[gk_id] = true
			break
	for p in ordered:
		if starters.size() >= 11:
			break
		var pid := str(p.get("id", ""))
		if used.has(pid):
			continue
		starters.append(p)
		used[pid] = true

	var bench_outfield: Array = []
	var bench_gk: Array = []
	for p in ordered:
		var pid := str(p.get("id", ""))
		if used.has(pid):
			continue
		if str(p.get("role", "")) == "GK":
			bench_gk.append(p)
		else:
			bench_outfield.append(p)
	var bench: Array = bench_outfield
	if bench.is_empty():
		bench = bench_gk

	var participants: Array = []
	var outfield_indices: Array = []
	for i in range(starters.size()):
		var p: Dictionary = starters[i]
		var role := str(p.get("role", "CM"))
		participants.append({
			"id": str(p.get("id", "")),
			"role": role,
			"overall": float(p.get("overall", 55.0)),
			"start": true,
			"enter": 0,
			"leave": base_min,
		})
		if role != "GK":
			outfield_indices.append(i)

	var max_subs := mini(3, mini(bench.size(), outfield_indices.size()))
	if max_subs > 0:
		var sub_count := rng.randint(1, max_subs)
		var out_pool := outfield_indices.duplicate()
		var sub_mins: Array = []
		for _s in range(sub_count):
			sub_mins.append(rng.randint(60, 85))
		sub_mins.sort()
		for s_idx in range(sub_count):
			var pick_pos := rng.randbelow(out_pool.size())
			var starter_idx := int(out_pool[pick_pos])
			out_pool.remove_at(pick_pos)
			var sub_min := int(sub_mins[s_idx])
			participants[starter_idx]["leave"] = sub_min
			var sub_p: Dictionary = bench[s_idx]
			participants.append({
				"id": str(sub_p.get("id", "")),
				"role": str(sub_p.get("role", "CM")),
				"overall": float(sub_p.get("overall", 55.0)),
				"start": false,
				"enter": sub_min,
				"leave": base_min,
			})

	return {"participants": participants, "gk": gk_id}


static func _append_goals(rng: CareerRng, goals: Array, side: String,
		team: Dictionary, count: int, min_low: int, min_high: int) -> void:
	var participants: Array = team["participants"]
	if participants.is_empty() or count <= 0:
		return
	for _i in range(count):
		var minute := rng.randint(min_low, min_high)
		var active := _active_at(participants, minute, {}, {})
		if active.is_empty():
			active = participants
		var scorer := _pick_weighted(rng, active, _goal_weight)
		if scorer.is_empty():
			continue
		var scorer_id := str(scorer["id"])
		var is_pen := rng.next_float() < 0.11
		var assist_id := ""
		if not is_pen and rng.next_float() < 0.78:
			var candidates: Array = []
			for p in active:
				if str(p["id"]) != scorer_id:
					candidates.append(p)
			if not candidates.is_empty():
				var assister := _pick_weighted(rng, candidates, _assist_weight)
				if not assister.is_empty():
					assist_id = str(assister["id"])
		goals.append({
			"m": minute,
			"t": side,
			"p": scorer_id,
			"a": assist_id,
			"pen": is_pen,
		})


static func _active_at(participants: Array, minute: int,
		exclude_a: Dictionary, exclude_b: Dictionary) -> Array:
	var out: Array = []
	for p in participants:
		var pid := str(p["id"])
		if exclude_a.has(pid) or exclude_b.has(pid):
			continue
		if int(p["enter"]) <= minute and minute <= int(p["leave"]):
			out.append(p)
	return out


static func _goal_weight(p: Dictionary) -> float:
	var base := float(GOAL_WEIGHTS.get(str(p.get("role", "CM")), 1.0))
	return base * (0.6 + float(p.get("overall", 55.0)) / 100.0)


static func _assist_weight(p: Dictionary) -> float:
	var base := float(ASSIST_WEIGHTS.get(str(p.get("role", "CM")), 1.0))
	return base * (0.6 + float(p.get("overall", 55.0)) / 100.0)


static func _card_weight(p: Dictionary) -> float:
	return float(CARD_WEIGHTS.get(str(p.get("role", "CM")), 1.0))


static func _pick_weighted(rng: CareerRng, items: Array, weight_fn: Callable) -> Dictionary:
	if items.is_empty():
		return {}
	var total := 0.0
	var weights: Array = []
	for item in items:
		var w := maxf(0.0, float(weight_fn.call(item)))
		weights.append(w)
		total += w
	if total <= 0.0:
		return items[0]
	var point := rng.next_float() * total
	var acc := 0.0
	for i in range(items.size()):
		acc += float(weights[i])
		if point <= acc:
			return items[i]
	return items[-1]


static func _weighted_int(rng: CareerRng, values: Array, weights: Array) -> int:
	var total := 0.0
	for w in weights:
		total += float(w)
	var point := rng.next_float() * total
	var acc := 0.0
	for i in range(values.size()):
		acc += float(weights[i])
		if point < acc:
			return int(values[i])
	return int(values[-1])


static func _lineup_gk(lineup: Dictionary) -> String:
	for slot in lineup.get("slots", []):
		if not (slot is Dictionary):
			continue
		if str(slot.get("position", "")) == "GK":
			var p = slot.get("player")
			if p is Dictionary:
				return str((p as Dictionary).get("id", ""))
	for slot in lineup.get("slots", []):
		if slot is Dictionary and slot.get("player") is Dictionary:
			var p: Dictionary = slot["player"]
			if str(p.get("role", "")) == "GK":
				return str(p.get("id", ""))
	return ""


static func _lineup_summary(lineup: Dictionary) -> Dictionary:
	var xi: Array = []
	for slot in lineup.get("slots", []):
		if slot is Dictionary and slot.get("player") is Dictionary:
			xi.append(str((slot["player"] as Dictionary).get("id", "")))
	return {
		"formation": str(lineup.get("formation", Career.DEFAULT_FORMATION)),
		"xi": xi,
	}
