class_name CareerWorldLeagues
extends RefCounted
# Persistent lazy world-league simulation, inter-season pyramid rollovers
# across all countries (eager for visited/own country, lazy catch-up for the
# rest), and compact season archiving.

const MAX_PASSES_INCREMENTAL := 16
const MAX_PASSES_FINISH := 64
const ARCHIVE_LEADERS_LIMIT := 25


static func season_year_of(league_id: String, sk: String) -> int:
	var win := LeagueRegulations.window_for_season(league_id, sk)
	if not win.is_empty():
		var start_s := str(win.get("start", ""))
		if start_s.length() >= 4 and start_s.substr(0, 4).is_valid_int():
			return int(start_s.substr(0, 4))
	if sk.length() >= 4 and sk.substr(0, 4).is_valid_int():
		return int(sk.substr(0, 4))
	return int(Career.START_DATE.substr(0, 4))


static func season_key_for(league_id: String, season_year: int) -> String:
	var b := LeagueRegulations.boundary(league_id, season_year)
	if not b.is_empty():
		return b
	return "%04d-07-01" % season_year


static func season_end_for(league_id: String, sk: String) -> String:
	var next_sk := season_key_for(league_id, season_year_of(league_id, sk) + 1)
	return CareerSeason.add_days(next_sk, -1)


static func league_seed(career: Career, season_key: String, league_id: String) -> int:
	var base := career.seed if career != null else 0
	return ("%d:%s:%s" % [base, season_key, league_id]).hash()


static func league_roster(career: Career, catalog: TeamCatalog, league_id: String) -> Array:
	if career != null:
		var rosters = career.data.get("world_league_rosters")
		if rosters is Dictionary and (rosters as Dictionary).has(league_id):
			var stored = (rosters as Dictionary)[league_id]
			if stored is Array and not (stored as Array).is_empty():
				var out: Array = []
				for cid in stored:
					out.append(str(cid))
				return out
		if league_id == career.league_id and not career.league_club_ids.is_empty():
			var own_out: Array = []
			for cid in career.league_club_ids:
				own_out.append(str(cid))
			return own_out
	var ids: Array = []
	if catalog != null:
		for team in catalog.all_teams_for_league(league_id):
			ids.append(str(team.get("id", "")))
	return ids


static func find_club_league(career: Career, catalog: TeamCatalog, club_id: String,
		fallback_league_id := "") -> String:
	var cid := str(club_id)
	if career != null:
		var rosters = career.data.get("world_league_rosters")
		if rosters is Dictionary:
			for lid in rosters:
				var arr = rosters[lid]
				if arr is Array and (arr as Array).has(cid):
					return str(lid)
	if not fallback_league_id.is_empty():
		return fallback_league_id
	if catalog != null and cid.is_valid_int():
		var club := catalog.career_club(int(cid))
		return str(club.get("league_id", ""))
	return ""


static func ensure_up_to(career: Career, catalog: TeamCatalog, league_id: String,
		target_date: String, with_events := true) -> Dictionary:
	if career == null or catalog == null or league_id.is_empty():
		return {}
	if not CareerJobs.is_unemployed(career) and league_id == career.league_id:
		return _active_league_adapter(career, league_id)

	var sk := CareerJobs.season_start_covering(league_id, target_date)
	var target_year := season_year_of(league_id, sk)
	var country := _country_of_league(catalog, league_id)
	if not country.is_empty():
		ensure_country_pyramid_current(career, catalog, country, target_year)

	if not (career.data.get("world_leagues") is Dictionary):
		career.data["world_leagues"] = {}
	var wl: Dictionary = career.data["world_leagues"]
	if not (wl.get(sk) is Dictionary):
		wl[sk] = {}
	var season_map: Dictionary = wl[sk]

	var state: Dictionary
	if season_map.get(league_id) is Dictionary:
		state = season_map[league_id]
	else:
		var club_ids := league_roster(career, catalog, league_id)
		if club_ids.is_empty():
			return {}
		var built := CareerFactory.season_schedule(league_id, club_ids, sk)
		state = {
			"simulated_through": "",
			"league_club_ids": club_ids,
			"schedule": built.get("schedule", []),
			"stages_generated": built.get("stages_generated", {}),
			"results": {},
			"match_events": {},
			"player_stats": {},
		}
		season_map[league_id] = state

	var sim_through := str(state.get("simulated_through", ""))
	var rosters_cache := {}
	var strengths_cache := {}

	if sim_through >= target_date:
		if with_events:
			_backfill_events(career, catalog, sk, league_id, state, rosters_cache)
		return state

	var lseed := league_seed(career, sk, league_id)
	var world := Career.new({
		"seed": lseed,
		"club_id": "",
		"league_id": league_id,
		"season_start": sk,
		"league_club_ids": state.get("league_club_ids", []),
		"schedule": state.get("schedule", []),
		"stages_generated": state.get("stages_generated", {}),
		"results": state.get("results", {}),
	})
	_ensure_strengths(career, catalog, state.get("league_club_ids", []),
		rosters_cache, strengths_cache, true)

	for _pass in range(MAX_PASSES_INCREMENTAL):
		CareerFactory.ensure_stages(world)
		var due: Array = []
		for fixture in world.schedule:
			if not (fixture is Dictionary):
				continue
			var fid := str(fixture.get("id", ""))
			if world.results.has(fid):
				continue
			if str(fixture.get("date", "")) <= target_date:
				due.append(fixture)
		if due.is_empty():
			break
		for fixture in due:
			var fid := str(fixture.get("id", ""))
			world.data["results"][fid] = CareerSeason.simulate(lseed, fixture, strengths_cache)
		# Settle knockout ties BEFORE generating match events so ET/pens are final.
		CareerFactory.ensure_stages(world)
		if with_events:
			_record_state_events(career, catalog, sk, league_id, state, due,
				world.results, rosters_cache)

	state["schedule"] = world.schedule
	state["stages_generated"] = world.data.get("stages_generated", {})
	state["results"] = world.results
	state["simulated_through"] = target_date
	if with_events:
		_backfill_events(career, catalog, sk, league_id, state, rosters_cache)
	return state


static func needs_simulation(career: Career, league_id: String,
		target_date: String, with_events := true) -> bool:
	if career == null or league_id.is_empty():
		return false
	if not CareerJobs.is_unemployed(career) and league_id == career.league_id:
		return false
	var sk := CareerJobs.season_start_covering(league_id, target_date)
	var wl = career.data.get("world_leagues")
	if not (wl is Dictionary):
		return true
	var season_map = (wl as Dictionary).get(sk)
	if not (season_map is Dictionary):
		return true
	var existing = (season_map as Dictionary).get(league_id)
	if not (existing is Dictionary):
		return true
	var state: Dictionary = existing
	if str(state.get("simulated_through", "")) < target_date:
		return true
	if with_events:
		var results: Dictionary = state.get("results", {})
		var events_map: Dictionary = state.get("match_events", {})
		if events_map.size() < results.size():
			return true
	return false


# Frame-budgeted async variant of `ensure_up_to` that yields to `process_frame`
# whenever a slice exceeds `budget_ms`, keeping busy animations at 60 FPS.
# Produces bit-for-bit identical state to `ensure_up_to`.
static func ensure_up_to_async(tree: SceneTree, career: Career, catalog: TeamCatalog,
		league_id: String, target_date: String, with_events := true,
		budget_ms := 6.0, cancel_check: Callable = Callable(),
		force_slice := false) -> Dictionary:
	if career == null or catalog == null or league_id.is_empty():
		return {}
	if not CareerJobs.is_unemployed(career) and league_id == career.league_id:
		return _active_league_adapter(career, league_id)
	if tree == null or budget_ms <= 0.0 \
			or (not force_slice and DisplayServer.get_name() == "headless"):
		return ensure_up_to(career, catalog, league_id, target_date, with_events)

	var budget_usec := int(budget_ms * 1000.0)
	var slice_start := Time.get_ticks_usec()

	var sk := CareerJobs.season_start_covering(league_id, target_date)
	var target_year := season_year_of(league_id, sk)
	var country := _country_of_league(catalog, league_id)
	if not country.is_empty():
		ensure_country_pyramid_current(career, catalog, country, target_year)
		if Time.get_ticks_usec() - slice_start >= budget_usec:
			await tree.process_frame
			if cancel_check.is_valid() and bool(cancel_check.call()):
				return {}
			slice_start = Time.get_ticks_usec()

	if not (career.data.get("world_leagues") is Dictionary):
		career.data["world_leagues"] = {}
	var wl: Dictionary = career.data["world_leagues"]
	if not (wl.get(sk) is Dictionary):
		wl[sk] = {}
	var season_map: Dictionary = wl[sk]

	var state: Dictionary
	if season_map.get(league_id) is Dictionary:
		state = season_map[league_id]
	else:
		var club_ids := league_roster(career, catalog, league_id)
		if club_ids.is_empty():
			return {}
		var built := CareerFactory.season_schedule(league_id, club_ids, sk)
		state = {
			"simulated_through": "",
			"league_club_ids": club_ids,
			"schedule": built.get("schedule", []),
			"stages_generated": built.get("stages_generated", {}),
			"results": {},
			"match_events": {},
			"player_stats": {},
		}
		season_map[league_id] = state
		if Time.get_ticks_usec() - slice_start >= budget_usec:
			await tree.process_frame
			if cancel_check.is_valid() and bool(cancel_check.call()):
				return {}
			slice_start = Time.get_ticks_usec()

	var sim_through := str(state.get("simulated_through", ""))
	var rosters_cache := {}
	var strengths_cache := {}

	if sim_through >= target_date:
		if with_events:
			var ok_bf := await _backfill_events_async(tree, career, catalog, sk,
				league_id, state, rosters_cache, budget_usec, cancel_check)
			if not ok_bf:
				return {}
		return state

	var lseed := league_seed(career, sk, league_id)
	var world := Career.new({
		"seed": lseed,
		"club_id": "",
		"league_id": league_id,
		"season_start": sk,
		"league_club_ids": state.get("league_club_ids", []),
		"schedule": state.get("schedule", []),
		"stages_generated": state.get("stages_generated", {}),
		"results": state.get("results", {}),
	})

	# Time-sliced club roster + strength loading (biggest SQLite hotspot).
	var club_ids_list: Array = state.get("league_club_ids", [])
	for raw_cid in club_ids_list:
		var cid := str(raw_cid)
		if cid.is_empty() or strengths_cache.has(cid):
			continue
		var roster := CareerSquad.roster(catalog, career, int(cid), false) \
			if cid.is_valid_int() else []
		rosters_cache[cid] = roster
		strengths_cache[cid] = CareerSeason.squad_strength(roster)
		if Time.get_ticks_usec() - slice_start >= budget_usec:
			await tree.process_frame
			if cancel_check.is_valid() and bool(cancel_check.call()):
				return {}
			slice_start = Time.get_ticks_usec()

	for _pass in range(MAX_PASSES_INCREMENTAL):
		CareerFactory.ensure_stages(world)
		var due: Array = []
		for fixture in world.schedule:
			if not (fixture is Dictionary):
				continue
			var fid := str(fixture.get("id", ""))
			if world.results.has(fid):
				continue
			if str(fixture.get("date", "")) <= target_date:
				due.append(fixture)
		if due.is_empty():
			break
		for fixture in due:
			var fid := str(fixture.get("id", ""))
			world.data["results"][fid] = CareerSeason.simulate(lseed, fixture, strengths_cache)
			if Time.get_ticks_usec() - slice_start >= budget_usec:
				await tree.process_frame
				if cancel_check.is_valid() and bool(cancel_check.call()):
					return {}
				slice_start = Time.get_ticks_usec()
		# Settle knockout ties BEFORE generating match events so ET/pens are final.
		CareerFactory.ensure_stages(world)
		if with_events:
			var ok_ev := await _record_state_events_async(tree, career, catalog, sk,
				league_id, state, due, world.results, rosters_cache, budget_usec, cancel_check)
			if not ok_ev:
				return {}
			slice_start = Time.get_ticks_usec()

	state["schedule"] = world.schedule
	state["stages_generated"] = world.data.get("stages_generated", {})
	state["results"] = world.results
	state["simulated_through"] = target_date
	if with_events:
		var ok_end := await _backfill_events_async(tree, career, catalog, sk,
			league_id, state, rosters_cache, budget_usec, cancel_check)
		if not ok_end:
			return {}
	return state


static func _record_state_events_async(tree: SceneTree, career: Career, catalog: TeamCatalog,
		sk: String, league_id: String, state: Dictionary, fixtures: Array, results: Dictionary,
		rosters_cache: Dictionary, budget_usec: int, cancel_check: Callable) -> bool:
	if not (state.get("match_events") is Dictionary):
		state["match_events"] = {}
	if not (state.get("player_stats") is Dictionary):
		state["player_stats"] = {}
	var events_map: Dictionary = state["match_events"]
	var stats_map: Dictionary = state["player_stats"]
	var slice_start := Time.get_ticks_usec()
	for f in fixtures:
		var fid := str(f.get("id", ""))
		if fid.is_empty() or events_map.has(fid) or not results.has(fid):
			continue
		var h_id := str(f.get("home", ""))
		var a_id := str(f.get("away", ""))
		var h_roster := _cached_roster(career, catalog, h_id, rosters_cache)
		var a_roster := _cached_roster(career, catalog, a_id, rosters_cache)
		var sim_out := CareerMatchEvents.simulate_events(
			career.seed, sk, league_id, f, results[fid], h_roster, a_roster)
		events_map[fid] = sim_out["event"]
		CareerMatchEvents.apply_to_player_stats(stats_map, f, sim_out)
		if Time.get_ticks_usec() - slice_start >= budget_usec:
			await tree.process_frame
			if cancel_check.is_valid() and bool(cancel_check.call()):
				return false
			slice_start = Time.get_ticks_usec()
	return true


static func _backfill_events_async(tree: SceneTree, career: Career, catalog: TeamCatalog,
		sk: String, league_id: String, state: Dictionary, rosters_cache: Dictionary,
		budget_usec: int, cancel_check: Callable) -> bool:
	var results: Dictionary = state.get("results", {})
	if results.is_empty():
		return true
	var events_map: Dictionary = state.get("match_events", {})
	var missing: Array = []
	for f in state.get("schedule", []):
		if not (f is Dictionary):
			continue
		var fid := str(f.get("id", ""))
		if results.has(fid) and not events_map.has(fid):
			missing.append(f)
	if missing.is_empty():
		return true
	return await _record_state_events_async(tree, career, catalog, sk, league_id,
		state, missing, results, rosters_cache, budget_usec, cancel_check)


static func finish_season(career: Career, catalog: TeamCatalog, league_id: String,
		finished_sk: String, persist_if_new := false,
		base_strengths: Dictionary = {}) -> Dictionary:
	if catalog == null or league_id.is_empty():
		return {}
	var existing_state := {}
	var has_existing := false
	if career != null:
		var wl = career.data.get("world_leagues")
		if wl is Dictionary and (wl as Dictionary).get(finished_sk) is Dictionary:
			var sm: Dictionary = wl[finished_sk]
			if sm.get(league_id) is Dictionary:
				existing_state = sm[league_id]
				has_existing = true

	var club_ids: Array
	var schedule: Array
	var stages_generated: Dictionary
	var results: Dictionary
	var match_events: Dictionary
	var player_stats: Dictionary
	if has_existing:
		club_ids = existing_state.get("league_club_ids", [])
		schedule = existing_state.get("schedule", [])
		stages_generated = existing_state.get("stages_generated", {})
		results = existing_state.get("results", {})
		match_events = existing_state.get("match_events", {})
		player_stats = existing_state.get("player_stats", {})
	else:
		club_ids = league_roster(career, catalog, league_id)
		if club_ids.is_empty():
			return {}
		var built := CareerFactory.season_schedule(league_id, club_ids, finished_sk)
		schedule = built.get("schedule", [])
		if schedule.is_empty():
			return {}
		stages_generated = built.get("stages_generated", {})
		results = {}
		match_events = {}
		player_stats = {}

	var lseed := league_seed(career, finished_sk, league_id)
	var world := Career.new({
		"seed": lseed,
		"club_id": "",
		"league_id": league_id,
		"season_start": finished_sk,
		"league_club_ids": club_ids,
		"schedule": schedule,
		"stages_generated": stages_generated,
		"results": results,
	})
	var rosters_cache := {}
	var strengths_cache := {}
	var use_full_roster := has_existing or persist_if_new
	_ensure_strengths(career, catalog, club_ids, rosters_cache, strengths_cache,
		use_full_roster, base_strengths)
	var record_events := has_existing and not match_events.is_empty()

	var state_ref := {
		"simulated_through": season_end_for(league_id, finished_sk),
		"league_club_ids": club_ids,
		"schedule": schedule,
		"stages_generated": stages_generated,
		"results": results,
		"match_events": match_events,
		"player_stats": player_stats,
	}

	for _pass in range(MAX_PASSES_FINISH):
		CareerFactory.ensure_stages(world)
		var pending: Array = []
		for fixture in world.schedule:
			if not (fixture is Dictionary):
				continue
			if not world.results.has(str(fixture.get("id", ""))):
				pending.append(fixture)
		if pending.is_empty():
			break
		for fixture in pending:
			world.data["results"][str(fixture.get("id", ""))] = \
				CareerSeason.simulate(lseed, fixture, strengths_cache)
		CareerFactory.ensure_stages(world)
		if record_events and career != null:
			_record_state_events(career, catalog, finished_sk, league_id, state_ref,
				pending, world.results, rosters_cache)

	CareerFactory.ensure_stages(world)
	state_ref["schedule"] = world.schedule
	state_ref["stages_generated"] = world.data.get("stages_generated", {})
	state_ref["results"] = world.results

	if has_existing:
		existing_state["schedule"] = state_ref["schedule"]
		existing_state["stages_generated"] = state_ref["stages_generated"]
		existing_state["results"] = state_ref["results"]
		existing_state["match_events"] = state_ref["match_events"]
		existing_state["player_stats"] = state_ref["player_stats"]
		existing_state["simulated_through"] = state_ref["simulated_through"]
	elif persist_if_new and career != null:
		if not (career.data.get("world_leagues") is Dictionary):
			career.data["world_leagues"] = {}
		var wl: Dictionary = career.data["world_leagues"]
		if not (wl.get(finished_sk) is Dictionary):
			wl[finished_sk] = {}
		(wl[finished_sk] as Dictionary)[league_id] = state_ref

	var clubs := {}
	for cid in club_ids:
		clubs[str(cid)] = {"id": str(cid), "name": str(cid)}

	var stages := {}
	var stage_tables_full := {}
	var decided := {}
	var format = LeagueRegulations.record(league_id).get("format")
	if format is Dictionary:
		for stage in CareerStages.stages(format):
			var stage_id := str(stage.get("id", ""))
			var kind := str(stage.get("kind", "league"))
			if kind == "knockout":
				decided[stage_id] = CareerFactory.stage_decided(world, stage_id)
			else:
				var st_table := CareerFactory.stage_table(world, clubs, stage_id)
				stages[stage_id] = st_table
				var groups := _group_tables_for_stage(world, clubs, stage_id)
				stage_tables_full[stage_id] = {
					"kind": kind,
					"tables": groups if not groups.is_empty() else [st_table],
				}

	return {
		"table": CareerFactory.season_table(world, clubs),
		"stages": stages,
		"stage_tables_full": stage_tables_full,
		"decided": decided,
		"state": state_ref,
		"persisted": has_existing or persist_if_new,
	}


static func ensure_country_pyramid_current(career: Career, catalog: TeamCatalog,
		country_name: String, target_season_year: int) -> void:
	if career == null or catalog == null or country_name.is_empty():
		return
	var rolled: Dictionary = career.data.get("world_pyramid_rolled", {}) \
		if career.data.get("world_pyramid_rolled") is Dictionary else {}
	var default_rolled := int(Career.START_DATE.substr(0, 4)) - 1
	var last_rolled := int(rolled.get(country_name, default_rolled))
	if last_rolled >= target_season_year - 1:
		return
	for y in range(last_rolled + 1, target_season_year):
		_archive_country_open_leagues(career, catalog, country_name, y)
		rollover_country_pyramid(career, catalog, country_name, y)


static func rollover_country_pyramid(career: Career, catalog: TeamCatalog,
		country_name: String, season_year: int, precomputed: Dictionary = {},
		base_strengths: Dictionary = {}) -> void:
	if career == null or catalog == null or country_name.is_empty():
		return
	var country_leagues := _country_leagues(catalog, country_name)
	if country_leagues.is_empty():
		_mark_pyramid_rolled(career, country_name, season_year)
		return

	var levels := {}
	var rosters := {}
	var sizes := {}
	for lg in country_leagues:
		var lid := str(lg.get("id", ""))
		if lid.is_empty():
			continue
		var p_rec := CareerPyramids.record(lid)
		var lvl := int(p_rec.get("level", lg.get("tier", 1)))
		if lvl >= 90:
			continue
		if not levels.has(lvl):
			levels[lvl] = []
		(levels[lvl] as Array).append(lid)
		var r := league_roster(career, catalog, lid).duplicate()
		rosters[lid] = r
		sizes[lid] = r.size()

	for lvl in levels:
		(levels[lvl] as Array).sort()

	var boundaries := _country_boundaries(country_name, levels)
	if boundaries.is_empty():
		_mark_pyramid_rolled(career, country_name, season_year)
		return

	# Cache finished season summaries for all leagues participating in boundaries.
	var finished_cache := {}

	var moved_clubs := {}
	for edge in boundaries:
		var upper_lvl := int(edge.get("upper", 0))
		var lower_lvl := int(edge.get("lower", 0))
		var slots := CareerPyramids._total(edge, "up_total", "down_total")
		if slots <= 0:
			continue
		var upper_lids := _open_leagues_at(levels.get(upper_lvl, []), false)
		var lower_lids := _open_leagues_at(levels.get(lower_lvl, []), true)
		if upper_lids.is_empty() or lower_lids.is_empty():
			continue

		for lid in upper_lids + lower_lids:
			if not finished_cache.has(lid):
				var sk := season_key_for(lid, season_year)
				var ckey := "%s|%s" % [sk, lid]
				if precomputed.has(ckey):
					finished_cache[lid] = precomputed[ckey]
				elif precomputed.has(lid):
					finished_cache[lid] = precomputed[lid]
				else:
					finished_cache[lid] = finish_season(
						career, catalog, lid, sk, false, base_strengths)

		var down_alloc := _distribute_slots(slots, upper_lids, rosters)
		var up_alloc := _distribute_slots(slots, lower_lids, rosters)

		var down_picks: Array = [] # [{lid, club_id}]
		for i in range(upper_lids.size()):
			var lid: String = upper_lids[i]
			var need: int = int(down_alloc[i])
			if need <= 0:
				continue
			var chosen := _pick_relegated(lid, finished_cache.get(lid, {}),
				rosters[lid], need, moved_clubs)
			for cid in chosen:
				down_picks.append({"lid": lid, "club_id": cid})

		var up_picks: Array = [] # [{lid, club_id}]
		for i in range(lower_lids.size()):
			var lid: String = lower_lids[i]
			var need: int = int(up_alloc[i])
			if need <= 0:
				continue
			var chosen := _pick_promoted(lid, finished_cache.get(lid, {}),
				rosters[lid], need, moved_clubs)
			for cid in chosen:
				up_picks.append({"lid": lid, "club_id": cid})

		var swap_count := mini(down_picks.size(), up_picks.size())
		if swap_count <= 0:
			continue

		# Perform 1-for-1 balanced swaps so every league preserves its exact size.
		for k in range(swap_count):
			var d_entry: Dictionary = down_picks[k]
			var u_entry: Dictionary = up_picks[k]
			var u_lid: String = d_entry["lid"]
			var l_lid: String = u_entry["lid"]
			var down_cid: String = d_entry["club_id"]
			var up_cid: String = u_entry["club_id"]
			var upper_list: Array = rosters[u_lid]
			var lower_list: Array = rosters[l_lid]
			upper_list.erase(down_cid)
			if not upper_list.has(up_cid):
				upper_list.append(up_cid)
			lower_list.erase(up_cid)
			if not lower_list.has(down_cid):
				lower_list.append(down_cid)
			moved_clubs[down_cid] = true
			moved_clubs[up_cid] = true

	# Persist updated rosters into career.data["world_league_rosters"].
	if not (career.data.get("world_league_rosters") is Dictionary):
		career.data["world_league_rosters"] = {}
	var wlr: Dictionary = career.data["world_league_rosters"]
	for lid in rosters:
		var arr: Array = rosters[lid]
		wlr[lid] = arr.duplicate()
	_mark_pyramid_rolled(career, country_name, season_year)


static func rollover_country_pyramid_async(tree: SceneTree, career: Career, catalog: TeamCatalog,
		country_name: String, season_year: int, precomputed: Dictionary = {},
		base_strengths: Dictionary = {}, budget_ms := 5.0, force_slice := false) -> void:
	if tree == null or budget_ms <= 0.0 \
			or (not force_slice and DisplayServer.get_name() == "headless"):
		rollover_country_pyramid(career, catalog, country_name, season_year,
			precomputed, base_strengths)
		return
	if career == null or catalog == null or country_name.is_empty():
		return
	var country_leagues := _country_leagues(catalog, country_name)
	if country_leagues.is_empty():
		_mark_pyramid_rolled(career, country_name, season_year)
		return

	var levels := {}
	var rosters := {}
	for lg in country_leagues:
		var lid := str(lg.get("id", ""))
		if lid.is_empty():
			continue
		var p_rec := CareerPyramids.record(lid)
		var lvl := int(p_rec.get("level", lg.get("tier", 1)))
		if lvl >= 90:
			continue
		if not levels.has(lvl):
			levels[lvl] = []
		(levels[lvl] as Array).append(lid)
		rosters[lid] = league_roster(career, catalog, lid).duplicate()

	for lvl in levels:
		(levels[lvl] as Array).sort()

	var boundaries := _country_boundaries(country_name, levels)
	if boundaries.is_empty():
		_mark_pyramid_rolled(career, country_name, season_year)
		return

	var finished_cache := {}
	var moved_clubs := {}
	var budget_usec := int(budget_ms * 1000.0)
	var slice_start := Time.get_ticks_usec()
	for edge in boundaries:
		var upper_lvl := int(edge.get("upper", 0))
		var lower_lvl := int(edge.get("lower", 0))
		var slots := CareerPyramids._total(edge, "up_total", "down_total")
		if slots <= 0:
			continue
		var upper_lids := _open_leagues_at(levels.get(upper_lvl, []), false)
		var lower_lids := _open_leagues_at(levels.get(lower_lvl, []), true)
		if upper_lids.is_empty() or lower_lids.is_empty():
			continue

		for lid in upper_lids + lower_lids:
			if not finished_cache.has(lid):
				var sk := season_key_for(lid, season_year)
				var ckey := "%s|%s" % [sk, lid]
				if precomputed.has(ckey):
					finished_cache[lid] = precomputed[ckey]
				elif precomputed.has(lid):
					finished_cache[lid] = precomputed[lid]
				else:
					if Time.get_ticks_usec() - slice_start >= budget_usec:
						await tree.process_frame
						slice_start = Time.get_ticks_usec()
					finished_cache[lid] = finish_season(
						career, catalog, lid, sk, false, base_strengths)

		var down_alloc := _distribute_slots(slots, upper_lids, rosters)
		var up_alloc := _distribute_slots(slots, lower_lids, rosters)

		var down_picks: Array = []
		for i in range(upper_lids.size()):
			var lid: String = upper_lids[i]
			var need: int = int(down_alloc[i])
			if need <= 0:
				continue
			var chosen := _pick_relegated(lid, finished_cache.get(lid, {}),
				rosters[lid], need, moved_clubs)
			for cid in chosen:
				down_picks.append({"lid": lid, "club_id": cid})

		var up_picks: Array = []
		for i in range(lower_lids.size()):
			var lid: String = lower_lids[i]
			var need: int = int(up_alloc[i])
			if need <= 0:
				continue
			var chosen := _pick_promoted(lid, finished_cache.get(lid, {}),
				rosters[lid], need, moved_clubs)
			for cid in chosen:
				up_picks.append({"lid": lid, "club_id": cid})

		var swap_count := mini(down_picks.size(), up_picks.size())
		if swap_count <= 0:
			continue

		for k in range(swap_count):
			var d_entry: Dictionary = down_picks[k]
			var u_entry: Dictionary = up_picks[k]
			var u_lid: String = d_entry["lid"]
			var l_lid: String = u_entry["lid"]
			var down_cid: String = d_entry["club_id"]
			var up_cid: String = u_entry["club_id"]
			var upper_list: Array = rosters[u_lid]
			var lower_list: Array = rosters[l_lid]
			upper_list.erase(down_cid)
			if not upper_list.has(up_cid):
				upper_list.append(up_cid)
			lower_list.erase(up_cid)
			if not lower_list.has(down_cid):
				lower_list.append(down_cid)
			moved_clubs[down_cid] = true
			moved_clubs[up_cid] = true

	if not (career.data.get("world_league_rosters") is Dictionary):
		career.data["world_league_rosters"] = {}
	var wlr: Dictionary = career.data["world_league_rosters"]
	for lid in rosters:
		var arr: Array = rosters[lid]
		wlr[lid] = arr.duplicate()
	_mark_pyramid_rolled(career, country_name, season_year)


static func archive_league(career: Career, catalog: TeamCatalog, season_key: String,
		league_id: String, precomputed_table: Array = [],
		precomputed_stats: Dictionary = {}, precomputed_stages: Dictionary = {},
		precomputed_decided: Dictionary = {}) -> Dictionary:
	if career == null or catalog == null or league_id.is_empty() or season_key.is_empty():
		return {}
	var table: Array = precomputed_table
	var stages_full: Dictionary = precomputed_stages
	var decided: Dictionary = precomputed_decided
	var stats_map: Dictionary = precomputed_stats

	var wl_map: Dictionary = career.data.get("world_leagues", {}) \
		if career.data.get("world_leagues") is Dictionary else {}
	var season_wl: Dictionary = wl_map.get(season_key, {}) \
		if wl_map.get(season_key) is Dictionary else {}

	if table.is_empty():
		var fin := finish_season(career, catalog, league_id, season_key, false)
		table = fin.get("table", [])
		if stages_full.is_empty():
			stages_full = fin.get("stage_tables_full", {})
		if decided.is_empty():
			decided = fin.get("decided", {})
		if stats_map.is_empty():
			stats_map = fin.get("state", {}).get("player_stats", {})

	var compact_table := _compact_table_rows(table, catalog)
	var compact_stages := {}
	for stage_id in stages_full:
		var st = stages_full[stage_id]
		if st is Dictionary:
			var compact_groups: Array = []
			for tbl in st.get("tables", []):
				compact_groups.append(_compact_table_rows(tbl, catalog))
			compact_stages[str(stage_id)] = {
				"kind": str(st.get("kind", "league")),
				"tables": compact_groups,
			}

	var compact_decided := {}
	for stage_id in decided:
		var d = decided[stage_id]
		if d is Dictionary and not str(d.get("winner", "")).is_empty():
			compact_decided[str(stage_id)] = {
				"winner": str(d.get("winner", "")),
				"loser": str(d.get("loser", "")),
			}

	var leaders := _build_archive_leaders(catalog, stats_map)
	var entry := {
		"league_id": league_id,
		"table": compact_table,
		"stages": compact_stages,
		"decided": compact_decided,
		"leaders": leaders,
	}

	if not (career.data.get("world_leagues_archive") is Dictionary):
		career.data["world_leagues_archive"] = {}
	var archive: Dictionary = career.data["world_leagues_archive"]
	if not (archive.get(season_key) is Dictionary):
		archive[season_key] = {}
	(archive[season_key] as Dictionary)[league_id] = entry

	# Drop raw world_leagues state for this archived league.
	if season_wl.has(league_id):
		season_wl.erase(league_id)
		if season_wl.is_empty():
			wl_map.erase(season_key)
	return entry


static func archive_expired(career: Career, catalog: TeamCatalog,
		cutoff_date: String, precomputed: Dictionary = {},
		base_strengths: Dictionary = {}) -> void:
	if career == null or catalog == null or cutoff_date.is_empty():
		return
	var wl = career.data.get("world_leagues")
	if not (wl is Dictionary) or (wl as Dictionary).is_empty():
		return
	var expired: Array = [] # [{sk, lid, country, year}]
	for sk in (wl as Dictionary).keys():
		var season_map = wl[sk]
		if not (season_map is Dictionary):
			continue
		for lid in (season_map as Dictionary).keys():
			var end_date := season_end_for(str(lid), str(sk))
			if end_date <= cutoff_date:
				var country := _country_of_league(catalog, str(lid))
				var sy := season_year_of(str(lid), str(sk))
				expired.append({
					"sk": str(sk), "lid": str(lid), "country": country, "year": sy,
				})
	if expired.is_empty():
		return

	# Archive each expired league (finishing it first), and collect country/year pairs to roll over.
	var local_finished := precomputed.duplicate()
	var country_years := {}
	for item in expired:
		var sk: String = item["sk"]
		var lid: String = item["lid"]
		var ckey := "%s|%s" % [sk, lid]
		var fin: Dictionary = local_finished.get(ckey, local_finished.get(lid, {}))
		if fin.is_empty():
			fin = finish_season(career, catalog, lid, sk, false, base_strengths)
			local_finished[ckey] = fin
		archive_league(career, catalog, sk, lid, fin.get("table", []),
			fin.get("state", {}).get("player_stats", {}),
			fin.get("stage_tables_full", {}), fin.get("decided", {}))
		var country: String = item["country"]
		var sy: int = int(item["year"])
		if not country.is_empty():
			var key := "%s|%d" % [country, sy]
			country_years[key] = {"country": country, "year": sy}

	var rolled: Dictionary = career.data.get("world_pyramid_rolled", {}) \
		if career.data.get("world_pyramid_rolled") is Dictionary else {}
	var pairs := country_years.values()
	pairs.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		return int(a["year"]) < int(b["year"]))
	for pair in pairs:
		var country: String = pair["country"]
		var sy: int = int(pair["year"])
		var last_r := int(rolled.get(country, int(Career.START_DATE.substr(0, 4)) - 1))
		if sy > last_r:
			rollover_country_pyramid(career, catalog, country, sy, local_finished, base_strengths)
			rolled = career.data.get("world_pyramid_rolled", {})


static func archive_expired_async(tree: SceneTree, career: Career, catalog: TeamCatalog,
		cutoff_date: String, precomputed: Dictionary = {},
		base_strengths: Dictionary = {}, budget_ms := 5.0, force_slice := false) -> void:
	if tree == null or budget_ms <= 0.0 \
			or (not force_slice and DisplayServer.get_name() == "headless"):
		archive_expired(career, catalog, cutoff_date, precomputed, base_strengths)
		return
	if career == null or catalog == null or cutoff_date.is_empty():
		return
	var wl = career.data.get("world_leagues")
	if not (wl is Dictionary) or (wl as Dictionary).is_empty():
		return
	var expired: Array = []
	for sk in (wl as Dictionary).keys():
		var season_map = wl[sk]
		if not (season_map is Dictionary):
			continue
		for lid in (season_map as Dictionary).keys():
			var end_date := season_end_for(str(lid), str(sk))
			if end_date <= cutoff_date:
				var country := _country_of_league(catalog, str(lid))
				var sy := season_year_of(str(lid), str(sk))
				expired.append({
					"sk": str(sk), "lid": str(lid), "country": country, "year": sy,
				})
	if expired.is_empty():
		return

	var local_finished := precomputed.duplicate()
	var country_years := {}
	var budget_usec := int(budget_ms * 1000.0)
	var slice_start := Time.get_ticks_usec()
	for item in expired:
		if Time.get_ticks_usec() - slice_start >= budget_usec:
			await tree.process_frame
			slice_start = Time.get_ticks_usec()
		var sk: String = item["sk"]
		var lid: String = item["lid"]
		var ckey := "%s|%s" % [sk, lid]
		var fin: Dictionary = local_finished.get(ckey, local_finished.get(lid, {}))
		if fin.is_empty():
			fin = finish_season(career, catalog, lid, sk, false, base_strengths)
			local_finished[ckey] = fin
		archive_league(career, catalog, sk, lid, fin.get("table", []),
			fin.get("state", {}).get("player_stats", {}),
			fin.get("stage_tables_full", {}), fin.get("decided", {}))
		var country: String = item["country"]
		var sy: int = int(item["year"])
		if not country.is_empty():
			var key := "%s|%d" % [country, sy]
			country_years[key] = {"country": country, "year": sy}

	var rolled: Dictionary = career.data.get("world_pyramid_rolled", {}) \
		if career.data.get("world_pyramid_rolled") is Dictionary else {}
	var pairs := country_years.values()
	pairs.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		return int(a["year"]) < int(b["year"]))
	for pair in pairs:
		var country: String = pair["country"]
		var sy: int = int(pair["year"])
		var last_r := int(rolled.get(country, int(Career.START_DATE.substr(0, 4)) - 1))
		if sy > last_r:
			await rollover_country_pyramid_async(tree, career, catalog, country, sy,
				local_finished, base_strengths, budget_ms, force_slice)
			rolled = career.data.get("world_pyramid_rolled", {})


static func export_active_league(career: Career, catalog: TeamCatalog) -> void:
	# Export the player's current league into world_leagues before switching away.
	if career == null or CareerJobs.is_unemployed(career) or career.league_id.is_empty():
		return
	var lid := career.league_id
	var sk := career.season_start
	var league_schedule: Array = []
	var league_results := {}
	var league_events := {}
	var all_events: Dictionary = career.data.get("match_events", {}) \
		if career.data.get("match_events") is Dictionary else {}
	for f in career.schedule:
		if not (f is Dictionary):
			continue
		if str(f.get("competition", lid)) != lid:
			continue
		league_schedule.append((f as Dictionary).duplicate(true))
		var fid := str(f.get("id", ""))
		if career.results.has(fid):
			league_results[fid] = (career.results[fid] as Dictionary).duplicate(true)
		if all_events.has(fid):
			league_events[fid] = (all_events[fid] as Dictionary).duplicate(true)

	var merged_stats := merge_active_league_player_stats(career, lid)
	if not (career.data.get("world_leagues") is Dictionary):
		career.data["world_leagues"] = {}
	var wl: Dictionary = career.data["world_leagues"]
	if not (wl.get(sk) is Dictionary):
		wl[sk] = {}
	(wl[sk] as Dictionary)[lid] = {
		"simulated_through": career.date,
		"league_club_ids": career.league_club_ids.duplicate(),
		"schedule": league_schedule,
		"stages_generated": (career.data.get("stages_generated", {}) as Dictionary).duplicate(true),
		"results": league_results,
		"match_events": league_events,
		"player_stats": merged_stats,
	}


static func merge_active_league_player_stats(career: Career, comp_id: String) -> Dictionary:
	var out := {}
	var cps: Dictionary = career.data.get("competition_player_stats", {}) \
		if career.data.get("competition_player_stats") is Dictionary else {}
	var ai_map = cps.get(comp_id, {})
	if ai_map is Dictionary:
		for pid in ai_map:
			var rec = ai_map[pid]
			if rec is Dictionary:
				out[str(pid)] = (rec as Dictionary).duplicate(true)
	var pstates: Dictionary = career.data.get("player_state", {}) \
		if career.data.get("player_state") is Dictionary else {}
	for pid in pstates:
		var st = pstates[pid]
		if not (st is Dictionary):
			continue
		var by_comp = (st as Dictionary).get("stats_by_competition", {})
		if not (by_comp is Dictionary) or not (by_comp as Dictionary).has(comp_id):
			continue
		var own_stats: Dictionary = by_comp[comp_id]
		if int(own_stats.get("apps", 0)) <= 0:
			continue
		var key := str(pid)
		if out.has(key):
			var merged: Dictionary = out[key]
			for sk in CareerCondition.STAT_KEYS:
				merged[sk] = int(merged.get(sk, 0)) + int(own_stats.get(sk, 0))
			merged["club_id"] = career.club_id
		else:
			var copy := CareerCondition.empty_stats()
			for sk in CareerCondition.STAT_KEYS:
				copy[sk] = int(own_stats.get(sk, 0))
			copy["club_id"] = career.club_id
			out[key] = copy
	return out


static func _active_league_adapter(career: Career, league_id: String) -> Dictionary:
	var league_schedule: Array = []
	var league_results := {}
	var league_events := {}
	var all_events: Dictionary = career.data.get("match_events", {}) \
		if career.data.get("match_events") is Dictionary else {}
	for f in career.schedule:
		if not (f is Dictionary):
			continue
		if str(f.get("competition", league_id)) != league_id:
			continue
		league_schedule.append(f)
		var fid := str(f.get("id", ""))
		if career.results.has(fid):
			league_results[fid] = career.results[fid]
		if all_events.has(fid):
			league_events[fid] = all_events[fid]
	return {
		"active": true,
		"season_key": career.season_start,
		"simulated_through": career.date,
		"league_club_ids": career.league_club_ids,
		"schedule": league_schedule,
		"stages_generated": career.data.get("stages_generated", {}),
		"results": league_results,
		"match_events": league_events,
		"player_stats": merge_active_league_player_stats(career, league_id),
	}


static func _ensure_strengths(career: Career, catalog: TeamCatalog, club_ids: Array,
		rosters_cache: Dictionary, strengths_cache: Dictionary,
		full_roster: bool, base_strengths: Dictionary = {}) -> void:
	var deltas: Dictionary = career.club_deltas if career != null else {}
	var roster_cids: Array = []
	for raw_cid in club_ids:
		var cid := str(raw_cid)
		if cid.is_empty() or strengths_cache.has(cid):
			continue
		if full_roster or (career != null and deltas.has(cid)):
			if cid.is_valid_int():
				roster_cids.append(cid)
			else:
				rosters_cache[cid] = []
				strengths_cache[cid] = CareerSeason.squad_strength([])
		else:
			if base_strengths.has(cid):
				strengths_cache[cid] = float(base_strengths[cid])
			elif not base_strengths.is_empty():
				strengths_cache[cid] = 55.0
			else:
				strengths_cache[cid] = float(
					catalog.load_team_rating(int(cid)).get("average", 55.0)) \
					if cid.is_valid_int() else 55.0
	if not roster_cids.is_empty():
		var batched := CareerSquad.rosters_batch(catalog, career, roster_cids, false)
		for cid in roster_cids:
			var roster: Array = batched.get(cid, [])
			rosters_cache[cid] = roster
			strengths_cache[cid] = CareerSeason.squad_strength(roster)


static func _record_state_events(career: Career, catalog: TeamCatalog, sk: String,
		league_id: String, state: Dictionary, fixtures: Array, results: Dictionary,
		rosters_cache: Dictionary) -> void:
	if not (state.get("match_events") is Dictionary):
		state["match_events"] = {}
	if not (state.get("player_stats") is Dictionary):
		state["player_stats"] = {}
	var events_map: Dictionary = state["match_events"]
	var stats_map: Dictionary = state["player_stats"]
	for f in fixtures:
		var fid := str(f.get("id", ""))
		if fid.is_empty() or events_map.has(fid) or not results.has(fid):
			continue
		var h_id := str(f.get("home", ""))
		var a_id := str(f.get("away", ""))
		var h_roster := _cached_roster(career, catalog, h_id, rosters_cache)
		var a_roster := _cached_roster(career, catalog, a_id, rosters_cache)
		var sim_out := CareerMatchEvents.simulate_events(
			career.seed, sk, league_id, f, results[fid], h_roster, a_roster)
		events_map[fid] = sim_out["event"]
		CareerMatchEvents.apply_to_player_stats(stats_map, f, sim_out)


static func _backfill_events(career: Career, catalog: TeamCatalog, sk: String,
		league_id: String, state: Dictionary, rosters_cache: Dictionary) -> void:
	var results: Dictionary = state.get("results", {})
	if results.is_empty():
		return
	var events_map: Dictionary = state.get("match_events", {})
	var missing: Array = []
	for f in state.get("schedule", []):
		if not (f is Dictionary):
			continue
		var fid := str(f.get("id", ""))
		if results.has(fid) and not events_map.has(fid):
			missing.append(f)
	if not missing.is_empty():
		_record_state_events(career, catalog, sk, league_id, state, missing,
			results, rosters_cache)


static func _cached_roster(career: Career, catalog: TeamCatalog, club_id: String,
		cache: Dictionary) -> Array:
	if cache.has(club_id):
		return cache[club_id]
	var r := CareerSquad.roster(catalog, career, int(club_id), false) \
		if club_id.is_valid_int() else []
	cache[club_id] = r
	return r


static func _country_of_league(catalog: TeamCatalog, league_id: String) -> String:
	var p_rec := CareerPyramids.record(league_id)
	if not str(p_rec.get("country", "")).is_empty():
		return str(p_rec["country"])
	var lg := catalog.league_by_id(league_id)
	if lg.is_empty():
		return ""
	return str(catalog.country_by_id(int(lg.get("country_id", 0))).get("name", ""))


static func _country_leagues(catalog: TeamCatalog, country_name: String) -> Array:
	var out: Array = []
	for lg in catalog.career_leagues():
		var lid := str(lg.get("id", ""))
		if _country_of_league(catalog, lid) == country_name:
			out.append(lg)
	return out


static func _country_boundaries(country_name: String, levels: Dictionary) -> Array:
	var out: Array = []
	for row in CareerPyramids.data().get("boundaries", []):
		if not (row is Dictionary):
			continue
		if str((row as Dictionary).get("country", "")) == country_name:
			out.append(row)
	if out.is_empty() and levels.size() >= 2:
		var lvls := levels.keys()
		lvls.sort()
		for i in range(lvls.size() - 1):
			var u := int(lvls[i])
			var l := int(lvls[i + 1])
			if l == u + 1:
				out.append({
					"country": country_name,
					"upper": u,
					"lower": l,
					"up_total": CareerPyramids.DEFAULT,
					"down_total": CareerPyramids.DEFAULT,
				})
	out.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		return int(a.get("upper", 0)) < int(b.get("upper", 0)))
	return out


static func _open_leagues_at(lids: Array, moving_up: bool) -> Array:
	var out: Array = []
	for lid in lids:
		var rec := CareerPyramids.record(str(lid))
		if moving_up and bool(rec.get("closed_up", false)):
			continue
		if not moving_up and bool(rec.get("closed_down", false)):
			continue
		out.append(str(lid))
	return out


static func _distribute_slots(total_slots: int, lids: Array, rosters: Dictionary) -> Array:
	var count := lids.size()
	var alloc: Array = []
	if count <= 0:
		return alloc
	var base := total_slots / count
	var rem := total_slots % count
	for i in range(count):
		var lid: String = lids[i]
		var max_take := maxi(0, (rosters[lid] as Array).size() - 1)
		var want := base + (1 if i < rem else 0)
		alloc.append(mini(want, max_take))
	return alloc


static func _pick_relegated(league_id: String, finished: Dictionary, roster: Array,
		count: int, already_moved: Dictionary) -> Array:
	var roster_set := {}
	for cid in roster:
		roster_set[str(cid)] = true
	var picked: Array = []
	var seen := {}
	# 1. Precomputed explicit relegated_ids (e.g. from own career transition).
	for cid in finished.get("relegated_ids", []):
		var s := str(cid)
		if picked.size() >= count:
			break
		if roster_set.has(s) and not already_moved.has(s) and not seen.has(s):
			picked.append(s)
			seen[s] = true
	# 2. Format relegation rules if available.
	if picked.size() < count:
		var format = LeagueRegulations.record(league_id).get("format")
		if format is Dictionary:
			var fmt_rel := CareerWorld._relegated_from_season(finished, format)
			for cid in fmt_rel:
				var s := str(cid)
				if picked.size() >= count:
					break
				if roster_set.has(s) and not already_moved.has(s) and not seen.has(s):
					picked.append(s)
					seen[s] = true
	# 3. Bottom of standings table fallback (keep standings order: highest-placed relegated first).
	if picked.size() < count:
		var table: Array = finished.get("table", [])
		var tail: Array = []
		for i in range(table.size() - 1, -1, -1):
			if picked.size() + tail.size() >= count:
				break
			var row: Dictionary = table[i]
			var s := str(row.get("club_id", row.get("id", "")))
			if roster_set.has(s) and not already_moved.has(s) and not seen.has(s):
				tail.append(s)
				seen[s] = true
		tail.reverse()
		for s in tail:
			picked.append(s)
	return picked


static func _pick_promoted(league_id: String, finished: Dictionary, roster: Array,
		count: int, already_moved: Dictionary) -> Array:
	var roster_set := {}
	for cid in roster:
		roster_set[str(cid)] = true
	var picked: Array = []
	var seen := {}
	# 1. Precomputed explicit promoted_ids.
	for cid in finished.get("promoted_ids", []):
		var s := str(cid)
		if picked.size() >= count:
			break
		if roster_set.has(s) and not already_moved.has(s) and not seen.has(s):
			picked.append(s)
			seen[s] = true
	# 2. Format promotion rules if available.
	if picked.size() < count:
		var format = LeagueRegulations.record(league_id).get("format")
		if format is Dictionary:
			var fmt_prom := CareerWorld._promoted_from_season(finished, format)
			for cid in fmt_prom:
				var s := str(cid)
				if picked.size() >= count:
					break
				if roster_set.has(s) and not already_moved.has(s) and not seen.has(s):
					picked.append(s)
					seen[s] = true
	# 3. Top of standings table fallback.
	if picked.size() < count:
		var table: Array = finished.get("table", [])
		for i in range(table.size()):
			if picked.size() >= count:
				break
			var row: Dictionary = table[i]
			var s := str(row.get("club_id", row.get("id", "")))
			if roster_set.has(s) and not already_moved.has(s) and not seen.has(s):
				picked.append(s)
				seen[s] = true
	return picked


static func _mark_pyramid_rolled(career: Career, country_name: String, season_year: int) -> void:
	if not (career.data.get("world_pyramid_rolled") is Dictionary):
		career.data["world_pyramid_rolled"] = {}
	var rolled: Dictionary = career.data["world_pyramid_rolled"]
	var prev := int(rolled.get(country_name, 0))
	rolled[country_name] = maxi(prev, season_year)


static func _archive_country_open_leagues(career: Career, catalog: TeamCatalog,
		country_name: String, season_year: int) -> void:
	var wl = career.data.get("world_leagues")
	if not (wl is Dictionary):
		return
	var to_archive: Array = []
	for sk in (wl as Dictionary).keys():
		var sm = wl[sk]
		if not (sm is Dictionary):
			continue
		for lid in (sm as Dictionary).keys():
			if _country_of_league(catalog, str(lid)) == country_name \
					and season_year_of(str(lid), str(sk)) == season_year:
				to_archive.append({"sk": str(sk), "lid": str(lid)})
	for item in to_archive:
		var fin := finish_season(career, catalog, item["lid"], item["sk"], false)
		archive_league(career, catalog, item["sk"], item["lid"], fin.get("table", []),
			fin.get("state", {}).get("player_stats", {}),
			fin.get("stage_tables_full", {}), fin.get("decided", {}))


static func _group_tables_for_stage(world: Career, clubs: Dictionary, stage_id: String) -> Array:
	var numbers := {}
	for f in world.schedule:
		if str(f.get("stage", "")) == stage_id:
			var g := int(f.get("group", -1))
			if g >= 0:
				numbers[g] = true
	if numbers.is_empty():
		return []
	var keys := numbers.keys()
	keys.sort()
	var tables: Array = []
	for g in keys:
		tables.append(CareerFactory.stage_table(world, clubs, stage_id, int(g)))
	return tables


static func _compact_table_rows(rows: Array, catalog: TeamCatalog = null) -> Array:
	var out: Array = []
	for i in range(rows.size()):
		var r = rows[i]
		if not (r is Dictionary):
			continue
		var row: Dictionary = r
		var cid := str(row.get("club_id", row.get("id", "")))
		var cname := str(row.get("club_name", ""))
		if (cname.is_empty() or cname == cid) and catalog != null and cid.is_valid_int():
			var cinfo := catalog.career_club(int(cid))
			cname = str(cinfo.get("name", cid))
		if cname.is_empty():
			cname = cid
		out.append({
			"club_id": cid,
			"club_name": cname,
			"position": int(row.get("position", i + 1)),
			"played": int(row.get("played", 0)),
			"won": int(row.get("won", 0)),
			"drawn": int(row.get("drawn", 0)),
			"lost": int(row.get("lost", 0)),
			"goals_for": int(row.get("goals_for", 0)),
			"goals_against": int(row.get("goals_against", 0)),
			"goal_difference": int(row.get("goal_difference", 0)),
			"points": int(row.get("points", 0)),
		})
	return out


static func _build_archive_leaders(catalog: TeamCatalog, stats_map: Dictionary) -> Dictionary:
	var cats := {
		"goals": "goals",
		"assists": "assists",
		"clean_sheets": "clean_sheets",
		"yellow": "yellow",
		"red": "red",
	}
	var sliced_by_cat := {}
	var top_pids: Array = []
	for cat_key in cats:
		var stat_field: String = cats[cat_key]
		var rows: Array = []
		for pid in stats_map:
			var rec = stats_map[pid]
			if not (rec is Dictionary):
				continue
			var val := int((rec as Dictionary).get(stat_field, 0))
			if val <= 0:
				continue
			rows.append({
				"player_id": str(pid),
				"club_id": str((rec as Dictionary).get("club_id", "")),
				"apps": int((rec as Dictionary).get("apps", 0)),
				"minutes": int((rec as Dictionary).get("minutes", 0)),
				"value": val,
				"ga": int((rec as Dictionary).get("goals_conceded", 0)),
			})
		rows.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
			if int(a["value"]) != int(b["value"]):
				return int(a["value"]) > int(b["value"])
			if int(a["minutes"]) != int(b["minutes"]):
				return int(a["minutes"]) < int(b["minutes"])
			return str(a["player_id"]) < str(b["player_id"]))
		var sliced := rows.slice(0, mini(ARCHIVE_LEADERS_LIMIT, rows.size()))
		sliced_by_cat[cat_key] = sliced
		for row in sliced:
			top_pids.append(row["player_id"])
	var briefs := catalog.career_player_briefs(top_pids)
	var out := {}
	for cat_key in cats:
		var top: Array = []
		for row in sliced_by_cat[cat_key]:
			var pid: String = row["player_id"]
			var pinfo: Dictionary = briefs.get(pid, {})
			var item := {
				"player_id": pid,
				"name": str(pinfo.get("name", pid)),
				"club_id": row["club_id"],
				"apps": int(row["apps"]),
				"minutes": int(row["minutes"]),
				"value": int(row["value"]),
			}
			if cat_key == "clean_sheets":
				item["ga"] = int(row["ga"])
			top.append(item)
		out[cat_key] = top
	return out
