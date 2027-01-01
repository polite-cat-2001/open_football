class_name CareerPlayers
extends RefCounted
# Unified read layer over database.sqlite (TeamCatalog) and career-scoped
# procedurally generated players (career.data["generated_players"]).
# Generated IDs start at 900_000_001 so they are valid positive integers and
# never collide with SQLite players.id (~125k rows).

const FIRST_GENERATED_ID := 900_000_001


static func allocate_id(career: Career) -> String:
	var next_id := maxi(FIRST_GENERATED_ID, int(career.data.get("next_generated_player_id",
		FIRST_GENERATED_ID)))
	career.data["next_generated_player_id"] = next_id + 1
	return str(next_id)


static func is_generated(career: Career, player_id) -> bool:
	if career == null:
		return false
	var store = career.data.get("generated_players")
	if not (store is Dictionary):
		return false
	return (store as Dictionary).has(str(player_id))


static func raw_generated(career: Career, player_id) -> Dictionary:
	if career == null:
		return {}
	var store = career.data.get("generated_players")
	if not (store is Dictionary):
		return {}
	var item = (store as Dictionary).get(str(player_id))
	return item if item is Dictionary else {}


static func store_generated(career: Career, player: Dictionary) -> void:
	if career == null or player.is_empty():
		return
	var store = career.data.get("generated_players")
	if not (store is Dictionary):
		store = {}
		career.data["generated_players"] = store
	(store as Dictionary)[str(player.get("id", ""))] = player


static func erase_generated(career: Career, player_id) -> void:
	if career == null:
		return
	var store = career.data.get("generated_players")
	if store is Dictionary:
		(store as Dictionary).erase(str(player_id))


static func by_id(career: Career, catalog: TeamCatalog, player_id,
		with_stats := true) -> Dictionary:
	var key := str(player_id)
	if key.is_empty():
		return {}
	var gen := raw_generated(career, key)
	if not gen.is_empty():
		return _hydrate(career, gen, with_stats)
	if catalog == null or not key.is_valid_int():
		return {}
	return catalog.career_player(int(key), with_stats)


static func by_ids(career: Career, catalog: TeamCatalog, ids: Array,
		with_stats := true) -> Array:
	if ids.is_empty():
		return []
	var gen_map := {}
	var db_ids: Array = []
	for raw_id in ids:
		var key := str(raw_id)
		var gen := raw_generated(career, key)
		if not gen.is_empty():
			gen_map[key] = _hydrate(career, gen, with_stats)
		elif key.is_valid_int():
			db_ids.append(key)
	var db_map := {}
	if catalog != null and not db_ids.is_empty():
		for item in catalog.career_players_by_ids(db_ids, with_stats):
			if item is Dictionary:
				db_map[str(item.get("id", ""))] = item
	var out: Array = []
	for raw_id in ids:
		var key := str(raw_id)
		if gen_map.has(key):
			out.append(gen_map[key])
		elif db_map.has(key):
			out.append(db_map[key])
	return out


static func facts(career: Career, catalog: TeamCatalog, ids: Array,
		today := "") -> Dictionary:
	var reference := str(today).substr(0, 10) if not str(today).is_empty() \
		else (career.date if career != null else Career.START_DATE)
	var db_ids: Array = []
	var result := {}
	for raw_id in ids:
		var key := str(raw_id)
		var gen := raw_generated(career, key)
		if not gen.is_empty():
			result[key] = {
				"role": str(gen.get("career_role", gen.get("role", "CM"))),
				"age": CareerSearch.age_from_birth_date(str(gen.get("birth_date", "")), reference),
				"height": int(gen.get("height", gen.get("height_cm", 178))),
				"name": str(gen.get("name", "")),
			}
		elif key.is_valid_int():
			db_ids.append(key)
	if catalog != null and not db_ids.is_empty():
		var db_facts := catalog.career_player_facts(db_ids, reference)
		for key in db_facts:
			result[str(key)] = db_facts[key]
	return result


static func to_match_player(player: Dictionary, fallback_height_m: float = 1.8) -> Dictionary:
	var out := player.duplicate(true)
	var raw_height := float(out.get("height", out.get("height_cm", 0.0)))
	var height_m := raw_height / 100.0 if raw_height > 3.0 else raw_height
	if height_m <= 0.0:
		height_m = fallback_height_m
	out["height"] = clampf(height_m, 1.4, 2.3)
	var raw_stats = out.get("stats")
	if raw_stats is Dictionary and not (raw_stats as Dictionary).is_empty():
		var scaled := {}
		for key in PlayerStats.STAT_NAMES:
			var val := float((raw_stats as Dictionary).get(key, 50.0))
			scaled[key] = clampf(val / 100.0 if val > 1.5 else val, 0.01, 1.0)
		out["stats"] = scaled
	elif out.has("stats"):
		out["stats"] = {}
	return out


static func _hydrate(career: Career, gen: Dictionary, with_stats: bool) -> Dictionary:
	var copy: Dictionary = gen.duplicate(true)
	var key := str(copy.get("id", ""))
	var club_id := CareerWorldMarket.current_club_id(career, key, "")
	copy["team_id"] = int(club_id) if club_id.is_valid_int() else 0
	copy["club_id"] = club_id
	copy["age"] = CareerSearch.age_from_birth_date(str(copy.get("birth_date", "")),
		career.date if career != null else Career.START_DATE)
	if not with_stats:
		copy.erase("stats")
	return copy
