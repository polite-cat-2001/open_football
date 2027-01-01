extends SceneTree
# Headless test for CareerYouthGenerator and CareerPlayers (Stage 2).
# Run: godot --headless --path . -s res://tests/check_career_youth_generator.gd

var failures: Array[String] = []


func _init() -> void:
	call_deferred("_run")


func _check(condition: bool, message: String) -> void:
	if condition:
		print("  ok: ", message)
	else:
		failures.append(message)
		print("  FAIL: ", message)


func _finish() -> void:
	print("== check_career_youth_generator: ", "PASS" if failures.is_empty() else "FAIL",
		" (", failures.size(), " failures) ==")
	quit(0 if failures.is_empty() else 1)


func _run() -> void:
	var catalog := TeamCatalog.new()
	_check(catalog.load_data_root(), "catalog opens the database: " + catalog.error)
	if not catalog.is_loaded():
		_finish()
		return

	var c1 := CareerFactory.create(catalog, 131, "Gen Manager", 189, 101)
	var c2 := CareerFactory.create(catalog, 131, "Gen Manager", 189, 101)
	_check(c1 != null and c2 != null, "two deterministic careers are created")

	# 1. Determinism across identical seeds.
	var g1 := CareerYouthGenerator.generate(c1, catalog, {
		"rng_key": "det-check-1",
		"country_id": "157",
		"country_name": "Spain",
		"archetype": "playmaker",
		"experience": 5,
		"judgement": 4,
	})
	var g2 := CareerYouthGenerator.generate(c2, catalog, {
		"rng_key": "det-check-1",
		"country_id": "157",
		"country_name": "Spain",
		"archetype": "playmaker",
		"experience": 5,
		"judgement": 4,
	})
	_check(JSON.stringify(g1) == JSON.stringify(g2),
		"identical seed and options produce identical youth prospect")

	# 2. All 8 archetypes produce canonical positions, 22 stats in 1..99, valid age/appearance.
	var spain_id := ""
	for country in catalog.countries():
		if str((country as Dictionary).get("name", "")) == "Spain":
			spain_id = str((country as Dictionary).get("id", ""))
			break
	for arch in CareerYouthGenerator.ARCHETYPE_ORDER:
		var p := CareerYouthGenerator.generate(c1, catalog, {
			"rng_key": "arch-check:%s" % arch,
			"country_id": spain_id,
			"country_name": "Spain",
			"archetype": arch,
			"experience": 5,
			"judgement": 3,
		})
		var pid := str(p.get("id", ""))
		_check(pid.is_valid_int() and int(pid) >= CareerPlayers.FIRST_GENERATED_ID,
			"archetype %s gets positive ID >= 900_000_001 (%s)" % [arch, pid])
		var pos := str(p.get("position", ""))
		_check(CareerSearch.POSITION_GROUP.has(pos),
			"archetype %s produces canonical position (%s)" % [arch, pos])
		if arch == "goalkeeper":
			_check(str(p.get("career_role", "")) == "GK" and pos == "Goalkeeper",
				"goalkeeper archetype strictly produces GK / Goalkeeper")
		var age := CareerSearch.age_from_birth_date(str(p.get("birth_date", "")), c1.date)
		_check(age >= 14 and age <= 17, "archetype %s age in 14..17 (%d)" % [arch, age])
		_check(GpfActors.HAIR_STYLES.has(str(p.get("hair_style", "")))
			and GpfActors.HAIR_COLORS.has(str(p.get("hair_color", ""))),
			"archetype %s uses valid GpfActors hair enums" % arch)
		_check(int(p.get("photo", -1)) == 0
			and p.get("citizenship") is Array and p.get("position_other") is Array
			and int(p.get("height", 0)) >= 160 and int(p.get("height", 0)) <= 205,
			"archetype %s follows canonical TeamCatalog schema (cm, arrays, photo=0)" % arch)
		var stats: Dictionary = p.get("stats", {})
		var stats_ok := stats.size() == PlayerStats.STAT_NAMES.size()
		for k in PlayerStats.STAT_NAMES:
			var v := float(stats.get(k, -1.0))
			if v < 1.0 or v > 99.0:
				stats_ok = false
		_check(stats_ok, "archetype %s has all 22 stats in 1..99 scale" % arch)
		var calc := CareerYouthGenerator.calculate_overall(str(p.get("career_role", "CM")), stats)
		_check(absf(calc - float(p.get("overall", 0.0))) <= 0.6,
			"archetype %s overall matches calculate_overall (%.1f vs %.1f)" % [
				arch, float(p.get("overall", 0.0)), calc])

	# 3. Priority stats boost check: goalkeeper vs attacker vs winger.
	var atk := CareerYouthGenerator.generate(c1, catalog, {
		"rng_key": "profile-atk", "country_name": "Spain",
		"archetype": "attacker", "experience": 5, "judgement": 4,
	})
	var def_p := CareerYouthGenerator.generate(c1, catalog, {
		"rng_key": "profile-def", "country_name": "Spain",
		"archetype": "defensive_minded", "experience": 5, "judgement": 4,
	})
	_check(float(atk["stats"]["technical_shot"]) > float(atk["stats"]["technical_slidingtackle"]),
		"attacker has higher shooting than sliding tackle")
	_check(float(def_p["stats"]["technical_standingtackle"]) > float(def_p["stats"]["technical_volley"]),
		"defensive_minded has higher standing tackle than volley")

	# 4. Small country name fallback (region pool) still produces valid non-empty names.
	var small := CareerYouthGenerator.generate(c1, catalog, {
		"rng_key": "small-country", "country_name": "San Marino",
		"region_id": "south-europe", "archetype": "any", "experience": 3, "judgement": 2,
	})
	_check(not str(small.get("firstname", "")).is_empty()
		and not str(small.get("lastname", "")).is_empty(),
		"small country falls back to region name pool cleanly")

	# 5. Market value curve and CareerPlayers.to_match_player adapter.
	var v16 := CareerYouthGenerator.market_value(55.0, 16)
	var v19 := CareerYouthGenerator.market_value(75.0, 19)
	var v21 := CareerYouthGenerator.market_value(85.0, 21)
	_check(v16 >= 100_000 and v19 > v16 * 5 and v21 > v19 * 2,
		"market_value scales smoothly with overall and age (%d / %d / %d)" % [v16, v19, v21])

	var adapted := CareerPlayers.to_match_player(g1)
	_check(float(adapted.get("height", 0.0)) > 1.5 and float(adapted.get("height", 0.0)) < 2.2,
		"to_match_player converts height cm -> meters")
	var scaled_ok := true
	for k in PlayerStats.STAT_NAMES:
		var sv := float((adapted.get("stats", {}) as Dictionary).get(k, -1.0))
		if sv < 0.01 or sv > 1.0:
			scaled_ok = false
	_check(scaled_ok, "to_match_player converts all 22 stats to 0.01..1.00")

	_finish()
