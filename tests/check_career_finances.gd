extends SceneTree
# Headless verification for CareerFinances: 80/20 init, 52:1 slider invariant,
# spend/credit/wage/board_bonus, home gate + cup/continental prizes, weekly
# payroll & monthly TV without touching transfer_budget, season rollover, and
# lazy v2 save migration + CareerSaveStore round-trip.
#
# Run: godot --headless --path . -s res://tests/check_career_finances.gd

const PROTOTYPE_SAVE := "res://tests/fixtures/career_save_prototype.json"

var failures: Array[String] = []
var _directory := ""


func _init() -> void:
	call_deferred("_run")


func _check(condition: bool, message: String) -> void:
	if condition:
		print("  ok: ", message)
	else:
		failures.append(message)
		print("  FAIL: ", message)


func _finish() -> void:
	if not _directory.is_empty():
		var abs_dir := ProjectSettings.globalize_path(_directory)
		if DirAccess.dir_exists_absolute(abs_dir):
			var dir := DirAccess.open(_directory)
			if dir != null:
				dir.list_dir_begin()
				var name := dir.get_next()
				while not name.is_empty():
					if not dir.current_is_dir():
						dir.remove(name)
					name = dir.get_next()
				dir.list_dir_end()
			DirAccess.remove_absolute(abs_dir)
	print("== check_career_finances: ", "PASS" if failures.is_empty() else "FAIL",
		" (", failures.size(), " failures) ==")
	quit(0 if failures.is_empty() else 1)


func _run() -> void:
	var catalog := TeamCatalog.new()
	_check(catalog.load_data_root(), "catalog loads: " + catalog.error)
	if not catalog.is_loaded():
		_finish()
		return

	var career := CareerFactory.create(catalog, 131, "Finance Tester", 189, 42)
	_check(career != null, "career created")
	if career == null:
		_finish()
		return

	var fin: Dictionary = career.data.get("finances", {})
	_check(not fin.is_empty(), "career creation initializes finances block")
	var tb := CareerFinances.transfer_budget(career)
	var wb := CareerFinances.wage_budget(career)
	_check(tb > 0 and wb >= CareerFinances.MIN_WAGE_BUDGET,
		"initial transfer_budget (%d) and wage_budget (%d) are positive" % [tb, wb])
	_check(int(career.balance) == tb, "career.balance mirrors transfer_budget")
	_check(int(fin.get("starting_transfer_budget", -1)) == tb
		and int(fin.get("starting_wage_budget", -1)) == wb,
		"starting budgets match initial split")

	# 52:1 allocation slider invariant across ratios
	var initial_pool := CareerFinances.total_pool(career)
	var invariant_ok := true
	for ratio in [0.0, 0.01, 0.15, 0.33, 0.5, 0.67, 0.80, 0.99, 1.0]:
		var res := CareerFinances.allocate(career, ratio)
		var nt := int(res["transfer_budget"])
		var nw := int(res["wage_budget"])
		if nt < 0 or nw < 0 or nt + nw * 52 != initial_pool:
			invariant_ok = false
			break
		if int(career.balance) != nt:
			invariant_ok = false
			break
	_check(invariant_ok, "allocate preserves transfer + wage*52 == pool and >= 0 across all ratios")
	CareerFinances.allocate(career, 0.80)

	# Spend, credit, wage adjustment, board bonus
	var before_tb := CareerFinances.transfer_budget(career)
	var before_wb := CareerFinances.wage_budget(career)
	_check(CareerFinances.can_afford_transfer(career, 1_000_000), "can afford 1M transfer")
	_check(not CareerFinances.can_afford_transfer(career, before_tb + 1), "cannot afford > transfer_budget")
	_check(CareerFinances.spend_transfer(career, 2_000_000, "transfer_in", {
		"player_id": "99", "player_name": "Test Striker", "club_id": "418", "weekly_wage": 15_000,
	}), "spend_transfer succeeds")
	_check(CareerFinances.transfer_budget(career) == before_tb - 2_000_000, "transfer_budget decremented")
	_check(int(career.data["finances"]["expenses"]) == 2_000_000, "expenses incremented by transfer_in")

	CareerFinances.credit_transfer(career, 3_500_000, "transfer_out", {
		"player_id": "88", "player_name": "Sold Midfielder", "club_id": "5",
	})
	_check(CareerFinances.transfer_budget(career) == before_tb + 1_500_000, "credit_transfer adds to transfer_budget")
	_check(int(career.data["finances"]["revenue"]) == 3_500_000, "revenue incremented by transfer_out")

	CareerFinances.adjust_wage_budget(career, 10_000)
	_check(CareerFinances.wage_budget(career) == before_wb - 10_000, "adjust_wage_budget(+) deducts wage_budget")
	CareerFinances.adjust_wage_budget(career, -4_000)
	_check(CareerFinances.wage_budget(career) == before_wb - 6_000, "adjust_wage_budget(-) returns wage_budget")

	var rev_before_bonus := int(career.data["finances"]["revenue"])
	var exp_before_bonus := int(career.data["finances"]["expenses"])
	var tb_before_bonus := CareerFinances.transfer_budget(career)
	CareerFinances.grant_board_bonus(career, 5_000_000)
	_check(CareerFinances.transfer_budget(career) == tb_before_bonus + 5_000_000,
		"grant_board_bonus increases transfer_budget")
	_check(int(career.data["finances"]["revenue"]) == rev_before_bonus
		and int(career.data["finances"]["expenses"]) == exp_before_bonus,
		"grant_board_bonus is a capital injection (does not alter P&L)")

	# Home match gate receipts vs away match, cup & continental prizes
	var tb_before_home := CareerFinances.transfer_budget(career)
	var rev_before_home := int(career.data["finances"]["revenue"])
	var league_fix := {"id": "r01-00", "date": "2026-08-22", "home": career.club_id, "away": "418",
		"competition": career.league_id}
	var home_res := CareerFinances.on_match_played(career, catalog, league_fix, {"home": 2, "away": 1}, true, 75)
	_check(int(home_res["gate"]) > 0 and int(home_res["prize"]) == 0,
		"home league match produces gate receipts and no cup prize")
	_check(CareerFinances.transfer_budget(career) == tb_before_home,
		"home gate receipts do NOT change transfer_budget")
	_check(int(career.data["finances"]["revenue"]) == rev_before_home + int(home_res["gate"]),
		"home gate receipts added to revenue")
	var rollups: Dictionary = career.data["finances"]["monthly_rollups"]
	_check(rollups.has("2026-08:gate") and int(rollups["2026-08:gate"]["amount"]) == int(home_res["gate"]),
		"home gate receipts aggregated in monthly_rollups")

	var away_res := CareerFinances.on_match_played(career, catalog,
		{"id": "r02-00", "date": "2026-08-29", "home": "418", "away": career.club_id,
			"competition": career.league_id},
		{"home": 0, "away": 2}, false, 75)
	_check(int(away_res["gate"]) == 0 and int(away_res["prize"]) == 0, "away league match gives no gate")

	var tb_before_cup := CareerFinances.transfer_budget(career)
	var rev_before_cup := int(career.data["finances"]["revenue"])
	var cup_res := CareerFinances.on_match_played(career, catalog,
		{"id": "cup-1", "date": "2026-09-10", "home": "418", "away": career.club_id,
			"competition": "copa_del_rey", "stage_round": 1},
		{"home": 0, "away": 1}, false, 75)
	_check(int(cup_res["prize"]) > 0, "cup win produces prize money")
	_check(CareerFinances.transfer_budget(career) == tb_before_cup + int(cup_res["prize"])
		and int(career.data["finances"]["revenue"]) == rev_before_cup + int(cup_res["prize"]),
		"cup prize increases both transfer_budget and revenue")

	var tb_before_ucl := CareerFinances.transfer_budget(career)
	var ucl_res := CareerFinances.on_match_played(career, catalog,
		{"id": "CL:l01-00", "date": "2026-09-17", "home": "5", "away": career.club_id,
			"competition": "CL", "stage": "CL"},
		{"home": 1, "away": 2}, false, 75)
	_check(int(ucl_res["prize"]) == 1_500_000, "UCL win awards €1.5M prize")
	_check(CareerFinances.transfer_budget(career) == tb_before_ucl + 1_500_000,
		"UCL prize credited to transfer_budget")

	# Weekly payroll & monthly TV via process_due without changing transfer_budget
	var tb_before_due := CareerFinances.transfer_budget(career)
	var rev_before_due := int(career.data["finances"]["revenue"])
	var exp_before_due := int(career.data["finances"]["expenses"])
	var future_date := CareerSeason.add_days(career.date, 35)
	CareerFinances.process_due(career, catalog, future_date)
	_check(CareerFinances.transfer_budget(career) == tb_before_due,
		"payroll and TV rights do NOT change transfer_budget")
	_check(int(career.data["finances"]["expenses"]) > exp_before_due,
		"weekly payroll accrued in expenses")
	_check(int(career.data["finances"]["revenue"]) > rev_before_due,
		"monthly TV payout accrued in revenue")

	# Snapshot & transaction filtering
	var snap_all := CareerFinances.snapshot(career, catalog, "all")
	var snap_tr := CareerFinances.snapshot(career, catalog, "transfers")
	var snap_ops := CareerFinances.snapshot(career, catalog, "club_ops")
	_check(int(snap_all["profit"]) == int(snap_all["revenue"]) - int(snap_all["expenses"]),
		"snapshot profit equals revenue - expenses")
	_check(int(snap_all["club_worth"]) > 0 and snap_all.has("club_worth_forecast"),
		"snapshot includes club_worth and club_worth_forecast")
	_check((snap_tr["transactions"] as Array).size() == 2,
		"transfers filter returns exactly the 2 transfer ledger rows")
	_check((snap_ops["transactions"] as Array).size() > 0
		and (snap_all["transactions"] as Array).size()
			== (snap_tr["transactions"] as Array).size() + (snap_ops["transactions"] as Array).size(),
		"all transactions == transfers + club_ops")

	# Season rollover
	var review := {
		"league": {"id": career.league_id},
		"standings": [
			{"club_id": career.club_id, "position": 1},
			{"club_id": "418", "position": 2},
		],
	}
	var roll := CareerFinances.on_season_rollover(career, catalog, review)
	_check(int(roll.get("league_prize", 0)) > 0, "season rollover awards league final prize")
	_check(int(career.data["finances"]["revenue"]) == 0
		and int(career.data["finances"]["expenses"]) == 0
		and (career.data["finances"]["ledger"] as Array).is_empty()
		and (career.data["finances"]["monthly_rollups"] as Dictionary).is_empty(),
		"season rollover resets P&L, ledger and monthly_rollups")
	_check(CareerFinances.transfer_budget(career) > 0 and CareerFinances.wage_budget(career) >= CareerFinances.MIN_WAGE_BUDGET,
		"season rollover allocates fresh transfer and wage budgets")

	# Lazy migration of legacy v2 save + CareerSaveStore round-trip
	_directory = "user://career_finances_test_%d" % Time.get_ticks_usec()
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(_directory))
	var store := CareerSaveStore.new(_directory)
	var proto_raw = JSON.parse_string(FileAccess.get_file_as_string(PROTOTYPE_SAVE))
	_check(proto_raw is Dictionary, "prototype v2 save loads")
	if proto_raw is Dictionary:
		proto_raw["balance"] = 20_000_000
		proto_raw["transfer_history"] = [{
			"date": "2026-07-10", "kind": "transfer", "fee": 4_000_000,
			"from_club_id": "418", "to_club_id": str(proto_raw["club_id"]),
			"player_id": "777", "player_name": "Legacy Signing",
		}]
		var legacy := Career.from_save(proto_raw)
		_check(legacy != null and not legacy.data.has("finances"),
			"Career.from_save preserves absence of finances on legacy save")
		var migrated := CareerFinances.ensure_initialized(legacy, catalog)
		_check(int(migrated["transfer_budget"]) + int(migrated["wage_budget"]) * 52 == 20_000_000,
			"legacy balance migrates cleanly with 80/20 split preserving total pool")
		_check(int(migrated["expenses"]) == 4_000_000 and (migrated["ledger"] as Array).size() == 1,
			"legacy current-season transfer_history imports into ledger and expenses")
		_check(store.save(legacy), "migrated career saves cleanly")
		var reloaded := store.load_career(legacy.id)
		_check(reloaded != null and reloaded.to_save() == legacy.to_save(),
			"migrated career with finances passes exact CareerSaveStore round-trip")

	# Ticket 02 integration checks: renewal delta wage, release wage return, departure wage return, scout hire ledger
	var int_career := CareerFactory.create(catalog, 131, "Budget Flow", 189, 77)
	_check(int_career != null, "integration career created")
	if int_career != null:
		# 1. Renewal adjusts wage_budget by delta only
		var p0 := str(int_career.player_ids[0])
		var old_w := int((int_career.player_contracts[p0] as Dictionary)["weekly_wage"])
		var wb0 := CareerFinances.wage_budget(int_career)
		CareerSquadActions._apply_contract(int_career, p0, {
			"years": 3, "weekly_wage": old_w + 5_000,
			"squad_role": "rotation", "release_clause": 10_000_000,
		})
		_check(CareerFinances.wage_budget(int_career) == wb0 - 5_000,
			"renewal deducts only delta (new_wage - old_wage) from wage_budget")
		# 2. Release player returns weekly wage to wage_budget without fee penalty
		var wb_before_rel := CareerFinances.wage_budget(int_career)
		var tb_before_rel := CareerFinances.transfer_budget(int_career)
		var rel := CareerSquadActions.release_player(int_career, catalog, p0)
		_check(bool(rel.get("ok", false))
			and CareerFinances.wage_budget(int_career) == wb_before_rel + old_w + 5_000
			and CareerFinances.transfer_budget(int_career) == tb_before_rel,
			"release_player returns full weekly wage to wage_budget with zero fee")
		# 3. Incoming departure returns old_wage and credits fee to transfer_budget + ledger
		var p1 := str(int_career.player_ids[0])
		var p1_wage := int((int_career.player_contracts[p1] as Dictionary)["weekly_wage"])
		var wb_before_dep := CareerFinances.wage_budget(int_career)
		var tb_before_dep := CareerFinances.transfer_budget(int_career)
		var ledger_before_dep := (int_career.data["finances"]["ledger"] as Array).size()
		CareerIncomingOffers._execute_departure(int_career, {
			"player_id": p1, "club_id": "418", "offer_id": "", "fee": 12_000_000,
			"kind": "transfer", "player_name": "Departing Star",
		})
		_check(CareerFinances.transfer_budget(int_career) == tb_before_dep + 12_000_000
			and CareerFinances.wage_budget(int_career) == wb_before_dep + p1_wage
			and (int_career.data["finances"]["ledger"] as Array).size() == ledger_before_dep + 1,
			"departure credits fee to transfer_budget, writes ledger and returns old_wage")
		# 4. Senior & youth scout hire deduct transfer_budget and write scout_hire to ledger
		var sc_snap := CareerScouting.snapshot(int_career, catalog)
		var cand: Dictionary = (sc_snap["candidates"] as Array)[0]
		var tb_before_sc := CareerFinances.transfer_budget(int_career)
		var hire_ok := CareerScouting.hire(int_career, cand["id"])
		_check(bool(hire_ok.get("ok", false))
			and CareerFinances.transfer_budget(int_career) == tb_before_sc - int(cand["price"]),
			"senior scout hire spends transfer_budget and records ledger entry")
		var ysc_snap := CareerYouthScouting.snapshot(int_career, catalog)
		var ycand: Dictionary = (ysc_snap["candidates"] as Array)[0]
		var tb_before_ysc := CareerFinances.transfer_budget(int_career)
		var yhire_ok := CareerYouthScouting.hire(int_career, str(ycand["id"]))
		_check(bool(yhire_ok.get("ok", false))
			and CareerFinances.transfer_budget(int_career) == tb_before_ysc - int(ycand["price"]),
			"youth scout hire spends transfer_budget and records ledger entry")
		var scout_entries := 0
		for tx in int_career.data["finances"]["ledger"]:
			if tx is Dictionary and str(tx.get("kind", "")) == "scout_hire":
				scout_entries += 1
		_check(scout_entries == 2, "both scout hires appear as scout_hire in ledger")

	_finish()
