class_name CareerCalendarSim
extends RefCounted
# Non-stop day-by-day calendar simulation engine for CareerCalendarView.
# Runs the strict §6.4 per-day pipeline: temporary fatigue/injury/suspension
# auto-subs (never mutating career.lineup or career.bench_order), AI match
# events strictly after settle_ties, full post-match hooks, emergency stop on
# board dismissal (TRUST < 30), and 2-arg UNEMPLOYED advancement.


static func build_auto_setup(career: Career, catalog: TeamCatalog,
		fixture: Dictionary) -> Dictionary:
	if career == null or catalog == null or fixture.is_empty():
		return {}
	var clubs := {}
	var home_id := str(fixture.get("home", ""))
	var away_id := str(fixture.get("away", ""))
	for cid in [home_id, away_id]:
		clubs[cid] = catalog.career_club(int(cid)) if cid.is_valid_int() else {}

	var our_players := CareerSquad.roster(catalog, career, int(career.club_id), false)
	if our_players.is_empty():
		return {}
	var blocked := CareerCondition.blocked_player_ids(career)
	var blocked_set := {}
	for bid in blocked:
		blocked_set[str(bid)] = true
	var own_home := home_id == career.club_id
	var opp_id := away_id if own_home else home_id
	var opp_players := CareerSquad.roster(catalog, career, int(opp_id), false)

	var own_lineup := CareerMatch.build_lineup(
		our_players,
		career.lineup,
		career.bench_order,
		blocked,
		career.formation)
	_apply_fatigue_subs(career, our_players, own_lineup, blocked_set)
	var opp_lineup := CareerMatch.build_lineup(
		opp_players, [], [], [], CareerFormations.DEFAULT)

	var home_lu := own_lineup if own_home else opp_lineup
	var away_lu := opp_lineup if own_home else own_lineup
	var comp_id := str(fixture.get("competition", career.league_id))
	var comp_label := _competition_label(career, catalog, comp_id)
	return CareerMatch.build_match_setup(
		career, fixture, comp_label, clubs, home_lu, away_lu)


static func step_day(career: Career, catalog: TeamCatalog, day: String,
		is_initial_day := false, roster_cache: Dictionary = {},
		strength_cache: Dictionary = {}, play_own_match := true) -> Dictionary:
	var out := {
		"date": day,
		"played_match": false,
		"has_unplayed_own_match": false,
		"match_summary": {},
		"new_messages": 0,
		"injuries": [],
		"dismissed": false,
		"season_ended": false,
	}
	if career == null or catalog == null:
		return out

	var msgs_before := _inbox_count(career)

	# UNEMPLOYED path: 2-arg advance_unemployed + tick, skip club match steps.
	if CareerJobs.is_unemployed(career):
		if not is_initial_day:
			CareerSeason.advance_unemployed(career, day)
		CareerAdvance.tick(career, catalog, day)
		out["new_messages"] = maxi(0, _inbox_count(career) - msgs_before)
		return out

	# Step 1: advance date (unless step 0 on today's unplayed match).
	if not is_initial_day:
		career.data["date"] = day

	# Step 2: daily tick (ignore inbox_stop_id — messages accumulate for summary).
	CareerAdvance.tick(career, catalog, day)

	# Step 3: ensure stages/cups/continental & simulate due AI-vs-AI fixtures <= day.
	_ensure_all_competitions(career, catalog)
	if not (career.data.get("results") is Dictionary):
		career.data["results"] = {}
	var results: Dictionary = career.data["results"]
	var own_on_day := _own_fixture_on_day(career, day)
	var ai_cutoff_strict := (not play_own_match) and (not own_on_day.is_empty())
	var ai_due: Array = []
	for f in career.schedule:
		if not (f is Dictionary):
			continue
		var fid := str(f.get("id", ""))
		if results.has(fid):
			continue
		var fd := str(f.get("date", ""))
		if ai_cutoff_strict:
			if fd >= day:
				continue
		else:
			if fd > day:
				continue
		var h_id := str(f.get("home", ""))
		var a_id := str(f.get("away", ""))
		if h_id == career.club_id or a_id == career.club_id:
			continue
		_ensure_club_strength(career, catalog, h_id, roster_cache, strength_cache)
		_ensure_club_strength(career, catalog, a_id, roster_cache, strength_cache)
		results[fid] = CareerSeason.simulate(career.seed, f, strength_cache)
		ai_due.append(f)

	# Strict order: settle_ties BEFORE record_ai_fixture!
	_ensure_all_competitions(career, catalog)
	for f in ai_due:
		var fid := str(f.get("id", ""))
		var comp_id := str(f.get("competition", career.league_id))
		CareerMatchEvents.record_ai_fixture(
			career, catalog, f, career.results.get(fid, {}), comp_id, roster_cache)

	# Step 4: check for our club's unplayed fixture on `day`.
	var own_fixture := _own_fixture_on_day(career, day) if play_own_match else {}
	if not play_own_match:
		out["has_unplayed_own_match"] = not _own_fixture_on_day(career, day).is_empty()
	if not own_fixture.is_empty():
		var fid := str(own_fixture.get("id", ""))
		var comp_id := str(own_fixture.get("competition", career.league_id))
		var h_id := str(own_fixture.get("home", ""))
		var a_id := str(own_fixture.get("away", ""))

		# 4.1 Ensure & recover condition BEFORE fatigue check and auto-setup.
		CareerCondition.ensure_player_states(career, career.player_ids)
		CareerCondition.recover_condition(career, day)

		# 4.2 Mark competition intro seen so no popup interrupts later.
		CareerIntro.mark_seen(career, comp_id)

		# 4.3 Temporary auto-setup (never mutates career.lineup / bench_order).
		var setup := build_auto_setup(career, catalog, own_fixture)

		# 4.4 Simulate score + settle ties for knockouts BEFORE timeline.
		_ensure_club_strength(career, catalog, h_id, roster_cache, strength_cache)
		_ensure_club_strength(career, catalog, a_id, roster_cache, strength_cache)
		career.data["results"][fid] = CareerSeason.simulate(career.seed, own_fixture, strength_cache)
		_ensure_all_competitions(career, catalog)
		var score: Dictionary = career.results.get(fid, {})

		# 4.5 Build match timeline & save own match_events.
		var match_sim := CareerMatch.build_match_simulation(career.seed, own_fixture, setup, score)
		if not (career.data.get("match_events") is Dictionary):
			career.data["match_events"] = {}
		career.data["match_events"][fid] = CareerMatchEvents.from_own_match(
			own_fixture, setup, score, match_sim)

		# 4.6 Apply condition & stats with the match's real comp_id.
		var outcome_events := CareerCondition.apply_match_outcome(
			career, own_fixture, setup, match_sim, comp_id)

		# 4.7 Post-match hooks (Finances, Summary, Board, Inbox, Journal).
		var is_home := (h_id == career.club_id)
		CareerFinances.on_match_played(career, catalog, own_fixture, score, is_home)
		CareerSummary.on_match_played(career, catalog, own_fixture, score)
		var verdict := CareerBoard.on_match_played(career, catalog, own_fixture, score, setup)
		CareerInbox.ingest_events(career, catalog, outcome_events, day)
		var journal: Array = career.data.get("journal", [])
		journal.append({
			"seq": journal.size() + 1,
			"type": "match.played",
			"payload": {
				"fixture_id": fid,
				"round": int(own_fixture.get("round", 0)),
				"home": int(score.get("home", 0)),
				"away": int(score.get("away", 0)),
			},
		})
		career.data["journal"] = journal

		var opp_id := a_id if is_home else h_id
		var opp_club := catalog.career_club(int(opp_id)) if opp_id.is_valid_int() else {}
		var hg := int(score.get("home", 0))
		var ag := int(score.get("away", 0))
		var our_g := hg if is_home else ag
		var opp_g := ag if is_home else hg
		var outcome := "W" if our_g > opp_g else ("D" if our_g == opp_g else "L")
		if outcome == "D" and score.get("pens") is Dictionary:
			var ph := int((score["pens"] as Dictionary).get("home", 0))
			var pa := int((score["pens"] as Dictionary).get("away", 0))
			var our_p := ph if is_home else pa
			var opp_p := pa if is_home else ph
			if our_p > opp_p:
				outcome = "W"
			elif our_p < opp_p:
				outcome = "L"

		var injuries: Array = []
		for ev in outcome_events:
			if ev is Dictionary and str((ev as Dictionary).get("type", "")) in ["squad.injury", "squad.suspension"]:
				injuries.append(ev)

		out["played_match"] = true
		out["injuries"] = injuries
		out["match_summary"] = {
			"fixture_id": fid,
			"date": day,
			"competition": comp_id,
			"competition_label": _competition_label(career, catalog, comp_id),
			"opponent_id": opp_id,
			"opponent_name": str(opp_club.get("name", opp_id)),
			"home": is_home,
			"home_goals": hg,
			"away_goals": ag,
			"score": score.duplicate(true),
			"outcome": outcome,
		}

		# 4.8 Emergency dismissal check.
		if bool(verdict.get("sacked", false)):
			CareerJobs.enter_unemployed(career, catalog, "sacked")
			out["dismissed"] = true
	else:
		CareerCondition.recover_condition(career, day)

	out["new_messages"] = maxi(0, _inbox_count(career) - msgs_before)
	if not bool(out["dismissed"]) and not CareerJobs.is_unemployed(career):
		out["season_ended"] = day >= CareerSeason.season_end(career)
	return out


static func run_to_date_sync(career: Career, catalog: TeamCatalog,
		target_date: String, on_step: Callable = Callable(),
		should_stop: Callable = Callable()) -> Dictionary:
	var summary := {
		"start_date": career.date if career != null else "",
		"end_date": career.date if career != null else "",
		"days_advanced": 0,
		"matches": [],
		"wins": 0,
		"draws": 0,
		"losses": 0,
		"injuries": [],
		"new_messages": 0,
		"dismissed": false,
		"season_ended": false,
	}
	if career == null or catalog == null:
		return summary

	var roster_cache := {}
	var strength_cache := {}

	# Step 0: unplayed own fixture already sitting on today's date.
	if not CareerJobs.is_unemployed(career) and not _own_fixture_on_day(career, career.date).is_empty():
		var step0 := step_day(career, catalog, career.date, true, roster_cache, strength_cache)
		_accumulate(summary, step0, false)
		if on_step.is_valid():
			on_step.call(step0)
		if bool(step0.get("dismissed", false)) \
				or (should_stop.is_valid() and bool(should_stop.call())):
			summary["end_date"] = career.date
			return summary

	var cap := target_date
	if not CareerJobs.is_unemployed(career):
		var s_end := CareerSeason.season_end(career)
		if cap > s_end:
			cap = s_end

	while career.date < cap:
		if should_stop.is_valid() and bool(should_stop.call()):
			break
		var next_day := CareerSeason.add_days(career.date, 1)
		if next_day > cap:
			next_day = cap
		var step := step_day(career, catalog, next_day, false, roster_cache, strength_cache)
		_accumulate(summary, step, true)
		if on_step.is_valid():
			on_step.call(step)
		if bool(step.get("dismissed", false)):
			break
		if bool(step.get("season_ended", false)):
			break

	summary["end_date"] = career.date
	return summary


static func _accumulate(summary: Dictionary, step: Dictionary, count_day: bool) -> void:
	if count_day:
		summary["days_advanced"] = int(summary["days_advanced"]) + 1
	summary["new_messages"] = int(summary["new_messages"]) + int(step.get("new_messages", 0))
	for inj in step.get("injuries", []):
		(summary["injuries"] as Array).append(inj)
	if bool(step.get("played_match", false)):
		var ms: Dictionary = step.get("match_summary", {})
		(summary["matches"] as Array).append(ms)
		match str(ms.get("outcome", "")):
			"W":
				summary["wins"] = int(summary["wins"]) + 1
			"D":
				summary["draws"] = int(summary["draws"]) + 1
			"L":
				summary["losses"] = int(summary["losses"]) + 1
	if bool(step.get("dismissed", false)):
		summary["dismissed"] = true
	if bool(step.get("season_ended", false)):
		summary["season_ended"] = true


static func _apply_fatigue_subs(career: Career, our_players: Array,
		own_lineup: Dictionary, blocked_set: Dictionary) -> void:
	var pstates: Dictionary = career.data.get("player_state", {}) \
		if career.data.get("player_state") is Dictionary else {}
	var slots: Array = own_lineup.get("slots", [])
	var starter_ids := {}
	for slot in slots:
		var p = slot.get("player")
		if p is Dictionary:
			starter_ids[str((p as Dictionary).get("id", ""))] = true

	var swapped_any := false
	for slot in slots:
		var p = slot.get("player")
		if not (p is Dictionary):
			continue
		var pid := str((p as Dictionary).get("id", ""))
		var st = pstates.get(pid)
		var fatigue := int((st as Dictionary).get("fatigue", 100)) if st is Dictionary else 100
		if fatigue >= 50:
			continue
		var slot_role := str(slot.get("role", (p as Dictionary).get("role", "CM")))
		var want_gk := (slot_role == "GK")
		var slot_fam := int(CareerMatch.ROLE_FAMILY.get(slot_role, 2))
		var best := {}
		var best_dist := 99
		var best_ovr := -1.0
		for cand in our_players:
			var cid := str(cand.get("id", ""))
			if blocked_set.has(cid) or starter_ids.has(cid):
				continue
			var cst = pstates.get(cid)
			var cfat := int((cst as Dictionary).get("fatigue", 100)) if cst is Dictionary else 100
			if cfat < 65:
				continue
			var crole := str(cand.get("role", "CM"))
			if want_gk:
				if crole != "GK":
					continue
			else:
				if crole == "GK":
					continue
			var cfam := int(CareerMatch.ROLE_FAMILY.get(crole, 2))
			var dist := 0 if crole == slot_role else (1 if cfam == slot_fam else (2 if absi(cfam - slot_fam) == 1 else 99))
			if not want_gk and dist > 2:
				continue
			var ovr := float(cand.get("overall", 50.0))
			if best.is_empty() or dist < best_dist or (dist == best_dist and ovr > best_ovr):
				best = cand
				best_dist = dist
				best_ovr = ovr
		if not best.is_empty():
			starter_ids.erase(pid)
			starter_ids[str(best["id"])] = true
			slot["player"] = CareerMatch.player_ref(best)
			swapped_any = true

	if swapped_any:
		var bench_refs: Array = []
		var pool: Array = []
		for p in our_players:
			var cid := str(p.get("id", ""))
			if blocked_set.has(cid) or starter_ids.has(cid):
				continue
			pool.append(p)
		pool.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
			return float(a.get("overall", 0.0)) > float(b.get("overall", 0.0)))
		for p in pool:
			bench_refs.append(CareerMatch.player_ref(p))
			if bench_refs.size() >= CareerMatch.MATCHDAY_BENCH:
				break
		own_lineup["bench"] = bench_refs


static func _own_fixture_on_day(career: Career, day: String) -> Dictionary:
	for f in career.schedule:
		if not (f is Dictionary):
			continue
		var fid := str(f.get("id", ""))
		if career.results.has(fid):
			continue
		if str(f.get("date", "")) != day:
			continue
		if str(f.get("home", "")) == career.club_id or str(f.get("away", "")) == career.club_id:
			return f
	return {}


static func _ensure_all_competitions(career: Career, catalog: TeamCatalog) -> void:
	CareerFactory.ensure_stages(career)
	CareerCompetitions.ensure(career)
	CareerEurope.ensure_knockout(career)
	CareerConfederation.ensure(career, catalog)


static func _ensure_club_strength(career: Career, catalog: TeamCatalog, club_id: String,
		roster_cache: Dictionary, strength_cache: Dictionary) -> void:
	if club_id.is_empty() or strength_cache.has(club_id):
		return
	var roster: Array
	if roster_cache.has(club_id):
		roster = roster_cache[club_id]
	else:
		roster = CareerSquad.roster(catalog, career, int(club_id), false) \
			if club_id.is_valid_int() else []
		roster_cache[club_id] = roster
	strength_cache[club_id] = CareerSeason.squad_strength(roster)


static func _inbox_count(career: Career) -> int:
	var inbox = career.data.get("inbox")
	if inbox is Dictionary and (inbox as Dictionary).get("messages") is Array:
		return ((inbox as Dictionary)["messages"] as Array).size()
	return 0


static func _competition_label(career: Career, catalog: TeamCatalog, comp_id: String) -> String:
	var fallback := comp_id
	var entries = career.data.get("competitions")
	if entries is Array:
		for e in entries:
			if e is Dictionary and str((e as Dictionary).get("id", "")) == comp_id:
				fallback = str((e as Dictionary).get("label", comp_id))
				break
	if fallback == comp_id and catalog != null:
		var lg := catalog.league_by_id(comp_id)
		if not lg.is_empty():
			fallback = str(lg.get("name", comp_id))
	return TournamentNames.label(comp_id, fallback)
