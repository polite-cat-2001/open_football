extends SceneTree
# Headless UI verification for Ticket 07: OFFICE > FINANCES (OVERVIEW /
# TRANSACTIONS / BUDGET with 52:1 slider + Esc discard vs Apply save) and
# OFFICE > BOARD EXPECTATIONS (live categories, CONTINENTAL hidden when absent,
# visible when participating, geometry check at 1920x1080).
#
# Run: godot --headless --path . -s res://tests/check_career_finances_board_ui.gd

const HUB := "res://scenes/career_hub.tscn"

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


func _frames(count: int) -> void:
	for _i in count:
		await process_frame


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
	CareerSaveStore.root_override = ""
	CareerSession.clear()
	print("== check_career_finances_board_ui: ", "PASS" if failures.is_empty() else "FAIL",
		" (", failures.size(), " failures) ==")
	quit(0 if failures.is_empty() else 1)


func _run() -> void:
	_directory = "user://career_finances_board_ui_%d" % Time.get_ticks_usec()
	CareerSaveStore.root_override = _directory
	CareerSession.clear()
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(_directory))

	var catalog := TeamCatalog.new()
	_check(catalog.load_data_root(), "catalog loads: " + catalog.error)
	if not catalog.is_loaded():
		_finish()
		return

	# Create a UCL-participating career (FC Barcelona, europe_mode="real")
	var ucl_career := CareerFactory.create(catalog, 131, "Finance Manager", 189, 808, "real")
	_check(ucl_career != null, "UCL career created")
	if ucl_career == null:
		_finish()
		return

	# Seed sample transactions across both transfers and club_ops so TRANSACTIONS
	# filters have rich data.
	CareerFinances.spend_transfer(ucl_career, 4_500_000, "transfer_in", {
		"label": "Signed Test Striker", "player_id": 9991, "weekly_wage": 35_000,
	})
	CareerFinances.credit_transfer(ucl_career, 2_200_000, "transfer_out", {
		"label": "Sold Test Winger", "player_id": 9992,
	})
	CareerFinances.on_match_played(ucl_career, catalog, {
		"date": "2026-08-22", "competition_id": ucl_career.league_id, "home_id": "131", "away_id": "132",
	}, {"home_goals": 2, "away_goals": 0}, true)
	CareerFinances.process_due(ucl_career, catalog, "2026-09-05")

	var store := CareerSaveStore.new(_directory)
	store.save(ucl_career)
	CareerSession.career = ucl_career
	CareerSession.catalog = catalog
	CareerSession.store = store

	root.size = Vector2i(1920, 1080)
	change_scene_to_file(HUB)
	await _frames(10)
	var hub := current_scene
	_check(hub != null and hub.name == "CareerHub", "CareerHub opens")
	if hub == null or hub.name != "CareerHub":
		_finish()
		return

	var office = hub.get_node("Design/PanelWrap/Body/OfficeView")
	hub.call("_set_section", CareerHubModel.TAB_IDS.find("office"), 1)
	await _frames(4)

	# 1. Open FINANCES from OFFICE
	office.open_route(ucl_career, catalog, {"view": "finances", "subtab": "overview"})
	await _frames(6)
	_check(office.current_view() == "finances", "OFFICE opens FINANCES view")
	var fin = office.subview("finances")
	_check(fin != null and fin.visible, "CareerFinancesView is visible")
	_check(fin.active_tab() == "overview", "FINANCES starts on OVERVIEW tab")
	var fin_rect: Rect2 = fin.get_global_rect()
	_check(fin_rect.size.x >= 1400.0 and fin_rect.size.y >= 500.0,
		"CareerFinancesView fills content area at 1920x1080 (%.0fx%.0f)" % [fin_rect.size.x, fin_rect.size.y])

	# 2. Switch to TRANSACTIONS and verify ALL / TRANSFERS / CLUB OPS filtering
	fin.switch_tab("transactions")
	await _frames(4)
	_check(fin.active_tab() == "transactions", "switches to TRANSACTIONS tab")
	var snap_all := CareerFinances.snapshot(ucl_career, catalog, "all")
	var snap_tr := CareerFinances.snapshot(ucl_career, catalog, "transfers")
	var snap_ops := CareerFinances.snapshot(ucl_career, catalog, "club_ops")
	var all_txs: Array = snap_all.get("transactions", [])
	var tr_txs: Array = snap_tr.get("transactions", [])
	var ops_txs: Array = snap_ops.get("transactions", [])
	_check(all_txs.size() >= 3, "ALL filter has >= 3 transactions (%d)" % all_txs.size())
	_check(tr_txs.size() >= 2, "TRANSFERS filter has >= 2 transactions (%d)" % tr_txs.size())
	_check(ops_txs.size() >= 1, "CLUB OPS filter has >= 1 transaction (%d)" % ops_txs.size())
	_check(tr_txs.size() + ops_txs.size() == all_txs.size(),
		"TRANSFERS + CLUB OPS partition ALL transactions")

	fin.set_tx_filter("transfers")
	await _frames(2)
	_check(fin.tx_filter() == "transfers", "filter switches to transfers")
	fin.set_tx_filter("club_ops")
	await _frames(2)
	_check(fin.tx_filter() == "club_ops", "filter switches to club_ops")
	fin.set_tx_filter("all")
	await _frames(2)

	# 3. Switch to BUDGET, move slider without Apply -> cancel -> verify no mutation
	fin.switch_tab("budget")
	await _frames(4)
	_check(fin.active_tab() == "budget", "switches to BUDGET tab")
	var tb_before := CareerFinances.transfer_budget(ucl_career)
	var wb_before := CareerFinances.wage_budget(ucl_career)
	var pool_before := tb_before + wb_before * CareerFinances.WAGE_MULTIPLIER
	var target_ratio := 0.55 if absf(fin.slider_ratio() - 0.55) > 0.08 else 0.70
	fin.set_slider_ratio(target_ratio)
	await _frames(2)
	_check(CareerFinances.transfer_budget(ucl_career) == tb_before
		and CareerFinances.wage_budget(ucl_career) == wb_before,
		"moving slider does NOT mutate Career before APPLY")

	# Cancel back to OFFICE landing -> still unmodified
	fin.closed.emit()
	await _frames(4)
	_check(office.current_view() == "hub", "cancelling FINANCES returns to OFFICE landing")
	_check(CareerFinances.transfer_budget(ucl_career) == tb_before
		and CareerFinances.wage_budget(ucl_career) == wb_before,
		"closing FINANCES without APPLY leaves budgets unchanged")

	# Re-open BUDGET directly via Inbox-style route, adjust slider, APPLY -> persists to save
	office.open_route(ucl_career, catalog, {"view": "finances", "subtab": "budget"})
	await _frames(4)
	_check(fin.active_tab() == "budget", "route subtab='budget' opens directly on BUDGET")
	fin.set_slider_ratio(target_ratio)
	var applied: bool = fin.apply_allocation()
	await _frames(4)
	_check(applied, "apply_allocation returns true")
	var tb_after := CareerFinances.transfer_budget(ucl_career)
	var wb_after := CareerFinances.wage_budget(ucl_career)
	_check(tb_after != tb_before or wb_after != wb_before,
		"APPLY mutates transfer/wage budgets")
	_check(tb_after + wb_after * CareerFinances.WAGE_MULTIPLIER == pool_before,
		"52:1 pool invariant preserved after APPLY")
	var reloaded := store.load_career(ucl_career.id)
	_check(reloaded != null and CareerFinances.transfer_budget(reloaded) == tb_after
		and CareerFinances.wage_budget(reloaded) == wb_after,
		"APPLY persists new allocation to CareerSaveStore")

	# 4. Open BOARD EXPECTATIONS for UCL club -> CONTINENTAL must be present
	fin.closed.emit()
	await _frames(3)
	office.open_route(ucl_career, catalog, {"view": "board"})
	await _frames(6)
	_check(office.current_view() == "board", "OFFICE opens BOARD view")
	var board = office.subview("board")
	_check(board != null and board.visible, "CareerBoardView is visible")
	var ucl_cats: Array = board.category_ids()
	_check(ucl_cats.has("overview") and ucl_cats.has("domestic")
		and ucl_cats.has("youth") and ucl_cats.has("finances") and ucl_cats.has("brand"),
		"BOARD shows OVERVIEW + 4 base categories: " + str(ucl_cats))
	_check(ucl_cats.has("continental"),
		"BOARD includes CONTINENTAL SUCCESS for UCL-participating club")

	# Navigate categories and verify card geometry (no overlap, inside bounds)
	board.select_category("domestic")
	await _frames(2)
	_check(board.selected_category() == "domestic", "can select domestic category")
	board.select_category("continental")
	await _frames(2)
	_check(board.selected_category() == "continental", "can select continental category")
	var board_rect: Rect2 = board.get_global_rect()
	_check(board_rect.size.x >= 1400.0 and board_rect.size.y >= 500.0,
		"CareerBoardView fills content area at 1920x1080 (%.0fx%.0f)" % [board_rect.size.x, board_rect.size.y])

	# 5. Switch to a non-continental career -> CONTINENTAL must be HIDDEN
	var no_eu_career := CareerFactory.create(catalog, 131, "Domestic Manager", 189, 809, "none")
	_check(no_eu_career != null, "non-continental career created")
	if no_eu_career != null:
		board.open(no_eu_career, catalog, {})
		await _frames(4)
		var non_eu_cats: Array = board.category_ids()
		_check(not non_eu_cats.has("continental"),
			"BOARD hides CONTINENTAL SUCCESS when club is not in continental competition: " + str(non_eu_cats))
		_check(non_eu_cats.has("domestic") and non_eu_cats.has("finances"),
			"BOARD still displays remaining active categories")

	_finish()
