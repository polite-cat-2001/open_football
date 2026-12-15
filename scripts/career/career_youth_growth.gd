class_name CareerYouthGrowth
extends RefCounted
# Monthly (every 30 days) attribute/OVR progression for generated_players toward
# their potential (POT). Academy prospects grow at full speed (no playtime
# penalty); promoted senior players scale by match minutes / available_matches;
# AI-club generated players grow at 0.95x. Real DB players are untouched.

const GROWTH_INTERVAL_DAYS := 30
const MAX_GROWTH_AGE := 26


static func process_due(career: Career, today := "") -> int:
	if career == null:
		return 0
	var store = career.data.get("generated_players")
	if not (store is Dictionary) or (store as Dictionary).is_empty():
		return 0
	var reference := str(today).substr(0, 10) if not str(today).is_empty() else career.date

	var academy_set := CareerYouthAcademy.academy_player_ids(career)
	var own_set := {}
	for pid in career.player_ids:
		own_set[str(pid)] = true
	var ai_set := {}
	for cid in career.club_deltas:
		if str(cid) == career.club_id:
			continue
		var delta = career.club_deltas[cid]
		if delta is Dictionary and delta.get("in") is Array:
			for pid in delta["in"]:
				ai_set[str(pid)] = true

	var ids := (store as Dictionary).keys()
	ids.sort()
	var grown := 0
	for raw_id in ids:
		var pid := str(raw_id)
		var in_academy := academy_set.has(pid)
		var in_own := own_set.has(pid)
		var in_ai := ai_set.has(pid)
		if not (in_academy or in_own or in_ai):
			continue
		var gen = (store as Dictionary)[raw_id]
		if not (gen is Dictionary):
			continue
		var last := str(gen.get("last_growth_date", career.date))
		if last.is_empty():
			last = career.date
			gen["last_growth_date"] = last
		var next_at := CareerSearch.add_days(last, GROWTH_INTERVAL_DAYS)
		if reference < next_at:
			continue

		var updated := false
		while reference >= next_at:
			var pot := float(gen.get("pot", 70.0))
			var ovr := float(gen.get("overall", 52.0))
			var age := CareerSearch.age_from_birth_date(str(gen.get("birth_date", "")), next_at)
			if ovr < pot - 0.05 and age <= MAX_GROWTH_AGE:
				var playtime := _playtime_factor(career, pid, in_academy, in_own)
				_grow_one_month(career, gen, pid, age, playtime, next_at)
				updated = true
			last = next_at
			gen["last_growth_date"] = last
			next_at = CareerSearch.add_days(last, GROWTH_INTERVAL_DAYS)
		if updated:
			grown += 1
	return grown


static func _playtime_factor(career: Career, player_id: String, in_academy: bool,
		in_own: bool) -> float:
	if in_academy:
		return 1.0
	if not in_own:
		return 0.95
	var states = career.data.get("player_state")
	if not (states is Dictionary):
		return 1.0
	var state = (states as Dictionary).get(player_id)
	if not (state is Dictionary):
		return 1.0
	var avail := int(state.get("available_matches", 0))
	if avail < 5:
		return 1.0
	var stats = state.get("stats")
	var minutes := int((stats as Dictionary).get("minutes", 0)) if stats is Dictionary else 0
	var share := float(minutes) / float(avail * 90)
	if share >= 0.50:
		return 1.15
	if share >= 0.20:
		return 1.0
	return 0.55


static func _grow_one_month(career: Career, gen: Dictionary, player_id: String,
		age: int, playtime_factor: float, date_key: String) -> void:
	var pot := float(gen.get("pot", 70.0))
	var ovr := float(gen.get("overall", 52.0))
	var gap := maxf(0.0, pot - ovr)
	if gap <= 0.0:
		return

	var age_factor := 1.15 if age <= 17 else (1.0 if age <= 20 else (0.75 if age <= 23 else 0.45))
	var base_delta := clampf(gap * 0.022 * age_factor, 0.12, 0.55)
	var delta := minf(gap, base_delta * playtime_factor)
	if delta <= 0.0:
		return

	var role := str(gen.get("career_role", gen.get("role", "CM")))
	var arch := str(gen.get("archetype", "any"))
	var role_keys: Array = CareerYouthGenerator.ROLE_KEY_STATS.get(role,
		CareerYouthGenerator.ROLE_KEY_STATS["CM"])
	var arch_keys: Array = CareerYouthGenerator.ARCHETYPE_PRIORITY_STATS.get(arch, [])
	var arch_cats := {}
	for k in arch_keys:
		arch_cats[str(k).get_slice("_", 0)] = true

	var role_w := CareerYouthGenerator.role_weights(role)
	var rng := CareerRng.seeded("%d:youth-growth:%s:%s" % [career.seed, player_id, date_key])
	var raw_steps := {}
	var weighted_sum := 0.0
	for stat in PlayerStats.STAT_NAMES:
		var w := 0.45
		if role_keys.has(stat) or arch_keys.has(stat):
			w = 1.35
		elif arch_cats.has(str(stat).get_slice("_", 0)):
			w = 0.90
		var step := w * rng.uniform(0.85, 1.15)
		raw_steps[stat] = step
		weighted_sum += float(role_w.get(stat, 0.0)) * step

	var scale := delta / maxf(0.0001, weighted_sum)
	var stats: Dictionary = gen.get("stats", {})
	if stats.is_empty():
		return
	for stat in PlayerStats.STAT_NAMES:
		var cur := float(stats.get(stat, 45.0))
		var next_val := clampf(roundf((cur + float(raw_steps[stat]) * scale) * 10.0) / 10.0,
			1.0, 99.0)
		stats[stat] = next_val

	var next_ovr := minf(pot, CareerYouthGenerator.calculate_overall(role, stats))
	gen["overall"] = next_ovr
	gen["base_stat"] = clampf(next_ovr / 100.0, 0.01, 1.0)
	var next_val_money := CareerYouthGenerator.market_value(next_ovr, age)
	gen["market_value"] = next_val_money
	if career.player_ids.has(player_id):
		var values: Dictionary = career.player_values
		values[player_id] = next_val_money
		career.player_values = values
		var ages: Dictionary = career.player_ages
		ages[player_id] = age
		career.player_ages = ages
