class_name CareerYouthGenerator
extends RefCounted
# Deterministic youth prospect generator: samples real country names via
# open_football.sqlite, applies 8 scouting archetypes to both position and
# 22-stat profiles (canonical TeamCatalog 1..99 scale), computes role-weighted
# overall and market value, and uses GpfActors appearance enums.

const ARCHETYPE_ORDER := [
	"any",
	"technically_gifted",
	"winger",
	"physically_strong",
	"playmaker",
	"goalkeeper",
	"attacker",
	"defensive_minded",
]

const ARCHETYPE_LABELS := {
	"any": "ANY",
	"technically_gifted": "TECHNICALLY GIFTED",
	"winger": "WINGER",
	"physically_strong": "PHYSICALLY STRONG",
	"playmaker": "PLAYMAKER",
	"goalkeeper": "GOALKEEPER",
	"attacker": "ATTACKER",
	"defensive_minded": "DEFENSIVE MINDED",
}

const ARCHETYPE_POSITIONS := {
	"technically_gifted": [
		["AM", "Attacking Midfield"], ["CM", "Central Midfield"],
		["LM", "Left Midfield"], ["RM", "Right Midfield"], ["CF", "Centre-Forward"],
	],
	"winger": [
		["LM", "Left Winger"], ["RM", "Right Winger"],
		["LM", "Left Midfield"], ["RM", "Right Midfield"],
		["LB", "Left-Back"], ["RB", "Right-Back"],
	],
	"physically_strong": [
		["CB", "Centre-Back"], ["DM", "Defensive Midfield"],
		["CF", "Striker"], ["LB", "Left-Back"], ["RB", "Right-Back"],
	],
	"playmaker": [
		["CM", "Central Midfield"], ["AM", "Attacking Midfield"],
		["DM", "Defensive Midfield"],
	],
	"goalkeeper": [
		["GK", "Goalkeeper"],
	],
	"attacker": [
		["CF", "Striker"], ["CF", "Centre-Forward"],
		["LM", "Left Winger"], ["RM", "Right Winger"], ["AM", "Attacking Midfield"],
	],
	"defensive_minded": [
		["CB", "Centre-Back"], ["LB", "Left-Back"],
		["RB", "Right-Back"], ["DM", "Defensive Midfield"],
	],
}

const ARCHETYPE_PRIORITY_STATS := {
	"technically_gifted": [
		"technical_ballcontrol", "technical_dribble", "technical_shortpass",
		"technical_highpass", "mental_vision",
	],
	"winger": [
		"physical_velocity", "physical_acceleration", "physical_agility",
		"technical_dribble", "technical_highpass",
	],
	"physically_strong": [
		"physical_stamina", "physical_balance", "mental_resilience",
		"technical_header", "physical_shotpower",
	],
	"playmaker": [
		"mental_vision", "technical_shortpass", "technical_highpass",
		"mental_calmness", "technical_ballcontrol",
	],
	"goalkeeper": [
		"physical_reaction", "physical_agility", "mental_calmness",
		"technical_highpass", "physical_balance",
	],
	"attacker": [
		"technical_shot", "physical_shotpower", "technical_volley",
		"mental_offensivepositioning", "physical_acceleration",
	],
	"defensive_minded": [
		"technical_standingtackle", "technical_slidingtackle",
		"mental_defensivepositioning", "technical_header", "mental_resilience",
	],
}

const ROLE_KEY_STATS := {
	"GK": ["physical_reaction", "physical_agility", "mental_calmness",
		"technical_highpass", "physical_balance"],
	"CB": ["technical_standingtackle", "technical_slidingtackle",
		"mental_defensivepositioning", "technical_header", "mental_resilience",
		"physical_balance"],
	"LB": ["physical_velocity", "physical_acceleration", "physical_stamina",
		"technical_standingtackle", "mental_defensivepositioning", "technical_highpass"],
	"RB": ["physical_velocity", "physical_acceleration", "physical_stamina",
		"technical_standingtackle", "mental_defensivepositioning", "technical_highpass"],
	"DM": ["technical_standingtackle", "mental_defensivepositioning",
		"technical_shortpass", "physical_stamina", "mental_workrate", "mental_calmness"],
	"CM": ["technical_shortpass", "technical_highpass", "mental_vision",
		"technical_ballcontrol", "physical_stamina", "mental_workrate"],
	"LM": ["physical_velocity", "physical_acceleration", "technical_dribble",
		"technical_highpass", "technical_ballcontrol", "physical_agility"],
	"RM": ["physical_velocity", "physical_acceleration", "technical_dribble",
		"technical_highpass", "technical_ballcontrol", "physical_agility"],
	"AM": ["mental_vision", "technical_shortpass", "technical_ballcontrol",
		"technical_dribble", "technical_shot", "mental_offensivepositioning"],
	"CF": ["technical_shot", "physical_shotpower", "technical_volley",
		"mental_offensivepositioning", "technical_ballcontrol", "technical_header"],
}

# Potential distribution per scout judgement (1..5): [min, max, mode, breakthrough_prob].
const POT_CURVE := {
	1: [56.0, 82.0, 67.0, 0.04],
	2: [59.0, 85.0, 71.0, 0.06],
	3: [62.0, 88.0, 75.0, 0.08],
	4: [65.0, 91.0, 79.0, 0.10],
	5: [68.0, 94.0, 83.0, 0.12],
}

const OVR_BY_AGE := {
	14: [42.0, 55.0],
	15: [46.0, 59.0],
	16: [50.0, 63.0],
	17: [54.0, 67.0],
}

const FALLBACK_FIRST := ["Alex", "Lucas", "Mateo", "Leo", "Hugo", "Daniel", "Marco", "David", "Noah", "Liam"]
const FALLBACK_LAST := ["Silva", "Garcia", "Rossi", "Muller", "Martin", "Smith", "Costa", "Novak", "Kowalski", "Lopez"]

static var _name_cache: Dictionary = {}
static var _quality_cache: Dictionary = {}


static func role_weights(role: String) -> Dictionary:
	var keys: Array = ROLE_KEY_STATS.get(role, ROLE_KEY_STATS["CM"])
	var key_set := {}
	for k in keys:
		key_set[str(k)] = true
	var key_w := 0.65 / float(maxi(1, keys.size()))
	var rest_count := maxi(1, PlayerStats.STAT_NAMES.size() - key_set.size())
	var rest_w := 0.35 / float(rest_count)
	var weights := {}
	for stat in PlayerStats.STAT_NAMES:
		weights[stat] = key_w if key_set.has(stat) else rest_w
	return weights


static func calculate_overall(role: String, stats: Dictionary) -> float:
	var weights := role_weights(role)
	var total := 0.0
	for stat in PlayerStats.STAT_NAMES:
		total += float(stats.get(stat, 45.0)) * float(weights.get(stat, 0.0))
	return clampf(roundf(total * 10.0) / 10.0, 1.0, 99.0)


static func market_value(overall: float, age: int) -> int:
	var base := 50_000.0 * pow(1.135, maxf(0.0, overall - 48.0))
	var age_mult := 1.25 if age <= 17 else (1.15 if age <= 21 else (1.05 if age <= 25 else 0.90))
	return maxi(CareerSearch.MIN_MARKET_VALUE, _round_money(base * age_mult))


static func country_quality(catalog: TeamCatalog, country_name: String) -> float:
	var key := country_name.strip_edges()
	if key.is_empty():
		return 0.95
	if _quality_cache.has(key):
		return float(_quality_cache[key])
	var value := 0.95
	if catalog != null:
		var db := catalog.sql_query()
		if db != null:
			var rows: Array = db.call("select",
				"SELECT overall FROM players WHERE instr(citizenship, ?) > 0 AND overall > 0 ORDER BY overall DESC LIMIT 30",
				['"%s"' % key])
			if not rows.is_empty():
				var sum := 0.0
				for r in rows:
					sum += float((r as Dictionary).get("overall", 60.0))
				var avg := sum / float(rows.size())
				value = clampf((avg - 60.0) / 100.0 + 1.0, 0.88, 1.12)
	_quality_cache[key] = value
	return value


static func sample_name(catalog: TeamCatalog, country_name: String, region_id: String,
		rng: CareerRng) -> Array:
	var pool := _name_pool_for_country(catalog, country_name)
	if (pool["first"] as Array).size() < 10 or (pool["last"] as Array).size() < 10:
		pool = _name_pool_for_region(catalog, region_id, pool)
	var firsts: Array = pool["first"]
	var lasts: Array = pool["last"]
	if firsts.is_empty():
		firsts = FALLBACK_FIRST
	if lasts.is_empty():
		lasts = FALLBACK_LAST
	return [str(rng.choice(firsts)), str(rng.choice(lasts))]


static func generate(career: Career, catalog: TeamCatalog, opts: Dictionary) -> Dictionary:
	var rng: CareerRng = opts.get("rng") if opts.get("rng") is CareerRng \
		else CareerRng.seeded(str(opts.get("rng_key", "%d:youth" % career.seed)))
	var today := str(opts.get("date", career.date)).substr(0, 10)
	var country_id := str(opts.get("country_id", ""))
	var country_name := str(opts.get("country_name", "England"))
	var region_id := str(opts.get("region_id", _region_for_country(country_name)))
	var requested_archetype := str(opts.get("archetype", "any"))
	var experience := clampi(int(opts.get("experience", 2)), 1, 5)
	var judgement := clampi(int(opts.get("judgement", 2)), 1, 5)

	# 1. Resolve actual archetype (goalkeeper always matches; others match with 55% + 10% * exp).
	var actual_archetype := _pick_archetype(requested_archetype, experience, rng)
	var pairs: Array = ARCHETYPE_POSITIONS.get(actual_archetype, ARCHETYPE_POSITIONS["playmaker"])
	var pair: Array = rng.choice(pairs)
	var career_role := str(pair[0])
	var position := str(pair[1])

	# 2. Age (14..17) & birth_date.
	var age_days := rng.randint(14 * 365, 17 * 365 + 364)
	var birth_date := CareerSearch.add_days(today, -age_days)
	var age := clampi(CareerSearch.age_from_birth_date(birth_date, today), 14, 17)

	# 3. Name, physicals & appearance (strictly valid GpfActors enums).
	var name_pair := sample_name(catalog, country_name, region_id, rng)
	var firstname := str(name_pair[0])
	var lastname := str(name_pair[1])
	var full_name := "%s %s" % [firstname, lastname]

	var height := _pick_height(career_role, actual_archetype, rng)
	var weight := int(roundf(float(height - 100) * rng.uniform(0.86, 0.98)))
	var left_prob := 0.65 if (career_role in ["LB", "LM"] or position == "Left Winger") else 0.22
	var is_left := rng.next_float() < left_prob
	var foot := "Left" if is_left else "Right"
	var strong_foot := 1 if is_left else 0
	var weak_foot := rng.randint(2, 4)
	var skill_moves := rng.randint(3, 4) if actual_archetype in ["technically_gifted", "winger", "attacker"] \
		else rng.randint(2, 3)

	var appearance := _pick_appearance(region_id, rng)

	# 4. Potential & target starting overall.
	var pot := 0.0
	if opts.has("pot_min_override") and opts.has("pot_max_override"):
		var lo := float(opts["pot_min_override"])
		var hi := float(opts["pot_max_override"])
		pot = clampf(roundf(rng.uniform(lo, hi)), 55.0, 95.0)
	else:
		pot = _pick_potential(catalog, country_name, judgement, rng)

	var ovr_bounds: Array = OVR_BY_AGE.get(age, [48.0, 61.0])
	var pot_norm := clampf((pot - 55.0) / 40.0, 0.0, 1.0)
	var ovr_lo := float(ovr_bounds[0])
	var ovr_hi := float(ovr_bounds[1])
	var biased_mid := lerpf(ovr_lo, ovr_hi, 0.25 + 0.55 * pot_norm)
	var target_ovr := clampf(
		roundf(biased_mid + rng.uniform(-3.5, 3.5)),
		ovr_lo, minf(ovr_hi, pot - 6.0))
	target_ovr = maxf(38.0, minf(target_ovr, pot - 6.0))

	# 5. Build 22 stats in 1.0..99.0 scale matching role + archetype + target_ovr.
	var stats := _generate_stats(career_role, actual_archetype, target_ovr, rng)
	var overall := calculate_overall(career_role, stats)
	if overall > pot - 2.0:
		overall = maxf(35.0, pot - 2.0)
	var base_stat := clampf(overall / 100.0, 0.01, 1.0)
	var val := market_value(overall, age)

	var player_id := CareerPlayers.allocate_id(career)
	var player := {
		"id": player_id,
		"generated": true,
		"firstname": firstname,
		"lastname": lastname,
		"name": full_name,
		"birth_date": birth_date,
		"citizenship": [country_name],
		"country_id": country_id,
		"role": career_role,
		"career_role": career_role,
		"position": position,
		"position_other": [],
		"archetype": actual_archetype,
		"height": height,
		"height_cm": height,
		"weight": weight,
		"foot": foot,
		"strong_foot": strong_foot,
		"weak_foot": weak_foot,
		"skill_moves": skill_moves,
		"skin_color": int(appearance["skin_color"]),
		"hair_style": str(appearance["hair_style"]),
		"hair_color": str(appearance["hair_color"]),
		"photo": 0,
		"base_stat": base_stat,
		"overall": overall,
		"pot": pot,
		"market_value": val,
		"stats": stats,
		"last_growth_date": today,
		"promoted_at": "",
	}
	CareerPlayers.store_generated(career, player)
	return player


static func _pick_archetype(requested: String, experience: int, rng: CareerRng) -> String:
	var non_any := [
		"technically_gifted", "winger", "physically_strong",
		"playmaker", "attacker", "defensive_minded",
	]
	if requested == "any" or not ARCHETYPE_POSITIONS.has(requested):
		if rng.next_float() < 0.08:
			return "goalkeeper"
		return str(rng.choice(non_any))
	if requested == "goalkeeper":
		return "goalkeeper"
	var match_prob := minf(1.0, 0.55 + 0.10 * float(experience))
	if rng.next_float() <= match_prob:
		return requested
	var others: Array = []
	for a in non_any:
		if a != requested:
			others.append(a)
	return str(rng.choice(others))


static func _pick_height(role: String, archetype: String, rng: CareerRng) -> int:
	if role == "GK":
		return rng.randint(183, 197)
	if role == "CB" or archetype == "physically_strong":
		return rng.randint(178, 194)
	if archetype == "winger" or archetype == "playmaker":
		return rng.randint(166, 182)
	return rng.randint(170, 188)


static func _pick_appearance(region_id: String, rng: CareerRng) -> Dictionary:
	var skin_weights: Array
	var hair_color_weights: Array
	match region_id:
		"north-europe", "british-isles", "west-europe", "east-europe":
			skin_weights = [0.55, 0.30, 0.10, 0.05]
			hair_color_weights = [0.22, 0.22, 0.32, 0.18, 0.06]
		"africa":
			skin_weights = [0.05, 0.15, 0.30, 0.50]
			hair_color_weights = [0.75, 0.02, 0.18, 0.04, 0.01]
		"asia-pacific":
			skin_weights = [0.25, 0.45, 0.25, 0.05]
			hair_color_weights = [0.70, 0.03, 0.22, 0.04, 0.01]
		_:
			skin_weights = [0.25, 0.40, 0.25, 0.10]
			hair_color_weights = [0.45, 0.08, 0.34, 0.10, 0.03]
	var skin := int(_weighted_pick([1, 2, 3, 4], skin_weights, rng))
	var hair_color := str(_weighted_pick(GpfActors.HAIR_COLORS, hair_color_weights, rng))
	# Youth players rarely bald; weight short/medium styles heavily.
	var hair_style := str(_weighted_pick(GpfActors.HAIR_STYLES,
		[0.03, 0.36, 0.26, 0.18, 0.11, 0.06], rng))
	return {
		"skin_color": skin,
		"hair_style": hair_style,
		"hair_color": hair_color,
	}


static func _pick_potential(catalog: TeamCatalog, country_name: String,
		judgement: int, rng: CareerRng) -> float:
	var curve: Array = POT_CURVE.get(judgement, POT_CURVE[2])
	var lo := float(curve[0])
	var hi := float(curve[1])
	var mode := float(curve[2])
	var breakthrough := float(curve[3])
	var pot := _triangular(lo, hi, mode, rng)
	if rng.next_float() < breakthrough:
		pot += rng.uniform(6.0, 10.0)
	var cq := country_quality(catalog, country_name)
	pot += roundf((cq - 1.0) * 25.0)
	return clampf(roundf(pot), 55.0, 95.0)


static func _generate_stats(role: String, archetype: String, target_ovr: float,
		rng: CareerRng) -> Dictionary:
	var role_keys: Array = ROLE_KEY_STATS.get(role, ROLE_KEY_STATS["CM"])
	var arch_keys: Array = ARCHETYPE_PRIORITY_STATS.get(archetype, [])
	var stats := {}
	for stat in PlayerStats.STAT_NAMES:
		var mult := 1.0
		if role_keys.has(stat):
			mult *= 1.08
		else:
			mult *= 0.90
		if arch_keys.has(stat):
			mult *= 1.25
		var raw := target_ovr * mult + rng.uniform(-5.0, 5.0)
		stats[stat] = clampf(roundf(raw * 10.0) / 10.0, 15.0, 99.0)
	# One shift pass so calculate_overall(role, stats) lands within ±0.5 of target_ovr.
	var current := calculate_overall(role, stats)
	var diff := target_ovr - current
	if absf(diff) > 0.2:
		for stat in PlayerStats.STAT_NAMES:
			stats[stat] = clampf(roundf((float(stats[stat]) + diff) * 10.0) / 10.0, 15.0, 99.0)
	return stats


static func _name_pool_for_country(catalog: TeamCatalog, country_name: String) -> Dictionary:
	var key := country_name.strip_edges()
	if _name_cache.has(key):
		return _name_cache[key]
	var firsts: Array = []
	var lasts: Array = []
	if catalog != null and not key.is_empty():
		var db := catalog.sql_query()
		if db != null:
			var rows: Array = db.call("select",
				"SELECT name FROM players WHERE instr(citizenship, ?) > 0 LIMIT 500",
				['"%s"' % key])
			var seen_first := {}
			var seen_last := {}
			for row in rows:
				var full := str((row as Dictionary).get("name", "")).strip_edges()
				var space := full.find(" ")
				if space <= 0 or space >= full.length() - 1:
					continue
				var fn := full.substr(0, space).strip_edges()
				var ln := full.substr(space + 1).strip_edges()
				if fn.length() >= 2 and not seen_first.has(fn):
					seen_first[fn] = true
					firsts.append(fn)
				if ln.length() >= 2 and not seen_last.has(ln):
					seen_last[ln] = true
					lasts.append(ln)
	var pool := {"first": firsts, "last": lasts}
	_name_cache[key] = pool
	return pool


static func _name_pool_for_region(catalog: TeamCatalog, region_id: String,
		base: Dictionary) -> Dictionary:
	var cache_key := "region:" + region_id
	if _name_cache.has(cache_key):
		return _name_cache[cache_key]
	var firsts: Array = (base["first"] as Array).duplicate()
	var lasts: Array = (base["last"] as Array).duplicate()
	var seen_first := {}
	var seen_last := {}
	for f in firsts:
		seen_first[f] = true
	for l in lasts:
		seen_last[l] = true
	for spec in CareerScouting.REGION_SPECS:
		if str(spec.get("id", "")) != region_id:
			continue
		for country_name in spec.get("countries", []):
			var sub := _name_pool_for_country(catalog, str(country_name))
			for f in sub["first"]:
				if not seen_first.has(f):
					seen_first[f] = true
					firsts.append(f)
			for l in sub["last"]:
				if not seen_last.has(l):
					seen_last[l] = true
					lasts.append(l)
			if firsts.size() >= 60 and lasts.size() >= 60:
				break
		break
	var pool := {"first": firsts, "last": lasts}
	_name_cache[cache_key] = pool
	return pool


static func _region_for_country(country_name: String) -> String:
	for spec in CareerScouting.REGION_SPECS:
		var countries: Array = spec.get("countries", [])
		if countries.has(country_name):
			return str(spec.get("id", "west-europe"))
	return "west-europe"


static func _triangular(lo: float, hi: float, mode: float, rng: CareerRng) -> float:
	var u := rng.next_float()
	var c := (mode - lo) / maxf(0.0001, hi - lo)
	if u < c:
		return lo + sqrt(u * (hi - lo) * (mode - lo))
	return hi - sqrt((1.0 - u) * (hi - lo) * (hi - mode))


static func _weighted_pick(items: Array, weights: Array, rng: CareerRng):
	var total := 0.0
	for w in weights:
		total += float(w)
	var roll := rng.next_float() * total
	var acc := 0.0
	for i in range(mini(items.size(), weights.size())):
		acc += float(weights[i])
		if roll <= acc:
			return items[i]
	return items[-1]


static func _round_money(value: float) -> int:
	if value >= 1_000_000.0:
		return int(CareerRng.python_round(value / 50_000.0)) * 50_000
	if value >= 100_000.0:
		return int(CareerRng.python_round(value / 10_000.0)) * 10_000
	return int(CareerRng.python_round(value / 5_000.0)) * 5_000
