extends SceneTree
# Headless check for Ticket 07: CareerCalendarView (locale weekdays, TODAY,
# transfer window, month bounds, immediate cell score update during smooth
# simulation, Simulation Summary with OPEN INBOX/CLOSE & dismissal banner,
# UNEMPLOYED 12-month range) and CareerMatchReportModal (scoreboard, events,
# LINEUPS tab for own matches).
#
# Run:  godot --headless --path . -s res://tests/check_career_calendar_ui.gd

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
	for i in count:
		await process_frame


func _finish() -> void:
	_cleanup()
	CareerSaveStore.root_override = ""
	CareerSession.clear()
	print("== check_career_calendar_ui: ",
		"PASS" if failures.is_empty() else "FAIL",
		" (", failures.size(), " failures) ==")
	quit(0 if failures.is_empty() else 1)


func _run() -> void:
	_directory = "user://career_calendar_ui_test_%d" % Time.get_ticks_usec()
	CareerSaveStore.root_override = _directory
	CareerSession.clear()
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(_directory))
	var nav := root.get_node("UiNav")
	var tr := root.get_node("UiTransition")
	tr.set("instant", true)

	var catalog := TeamCatalog.new()
	_check(catalog.load_data_root(), "catalog opens: " + catalog.error)
	if not catalog.is_loaded():
		_finish()
		return

	var career := CareerFactory.create(catalog, 131, "Calendar Boss", 189, 101)
	_check(career != null, "career created")
	if career == null:
		_finish()
		return
	var store := CareerSaveStore.new(_directory)
	_check(store.save(career), "career saves")
	CareerSession.career = career
	CareerSession.store = store
	CareerSession.catalog = catalog

	change_scene_to_file(HUB)
	await _frames(12)
	var hub := current_scene
	_check(hub != null and hub.name == "CareerHub", "CareerHub opens")
	if hub == null or hub.name != "CareerHub":
		_finish()
		return

	var season_view: CareerSeasonView = hub.get_node("Design/PanelWrap/Body/SeasonView")
	hub.call("_set_section", 4, 1)
	await _frames(4)
	season_view.calendar_tile().pressed.emit()
	await _frames(6)
	_check(season_view.current_view() == "calendar", "CALENDAR tile opens CareerCalendarView")
	var cal: CareerCalendarView = season_view.subview("calendar") as CareerCalendarView
	_check(cal != null and cal.visible, "CareerCalendarView is mounted and visible")
	if cal == null:
		_finish()
		return

	# 1. Locale weekday order
	cal.set_locale_override("en_US")
	_check(cal.weekday_headers()[0] == "SUN" and cal.weekday_headers()[6] == "SAT",
		"en_US orders weekdays SUN..SAT")
	cal.set_locale_override("ar_EG")
	_check(cal.weekday_headers()[0] == "SAT" and cal.weekday_headers()[6] == "FRI",
		"ar_EG orders weekdays SAT..FRI")
	cal.set_locale_override("ru_RU")
	_check(cal.weekday_headers()[0] == "MON" and cal.weekday_headers()[6] == "SUN",
		"ru_RU orders weekdays MON..SUN")

	# 2. TODAY cell, transfer window marker, month switching
	var today_cell := cal.cell_for_date(career.date)
	_check(today_cell != null and bool(today_cell.get("is_today")),
		"TODAY cell is highlighted on career.date (%s)" % career.date)
	var in_july_window := CareerTransferContracts.window_open(career.date)
	_check(bool(today_cell.get("window_open")) == in_july_window,
		"transfer window marker matches CareerTransferContracts.window_open")
	var month0 := cal.current_month_label()
	cal.change_month(1)
	await _frames(2)
	var month1 := cal.current_month_label()
	_check(month1 != month0, "change_month(1) advances month (%s -> %s)" % [month0, month1])
	cal.change_month(-1)
	await _frames(2)
	_check(cal.current_month_label() == month0, "change_month(-1) returns to start month")

	# 2b. Vertical UP across month boundary lands on last row (-7 days), not top row
	var next_m_first := CareerSeason.add_days(career.date, 35)
	var nm_y := int(next_m_first.substr(0, 4))
	var nm_m := int(next_m_first.substr(5, 2))
	var top_row_date := "%04d-%02d-03" % [nm_y, nm_m]
	cal.select_date(top_row_date)
	await _frames(2)
	nav.moved.emit(Vector2i.UP)
	await _frames(2)
	var expected_up := CareerSeason.add_days(top_row_date, -7)
	_check(cal.selected_date() == expected_up,
		"UP from top row steps 1 week back (%s -> %s)" % [top_row_date, cal.selected_date()])
	nav.moved.emit(Vector2i.UP)
	await _frames(2)
	_check(cal.selected_date() == CareerSeason.add_days(expected_up, -7),
		"second UP stays in previous month one row higher (%s)" % cal.selected_date())

	# 3. Simulate TO match_date -> arrives on match day WITHOUT simulating the match yet
	var first_fix := CareerSeason.next_fixture(career)
	_check(not first_fix.is_empty(), "career has an upcoming club fixture")
	var match_date := str(first_fix.get("date", ""))
	var first_fid := str(first_fix.get("id", ""))
	var target_date := CareerSeason.add_days(match_date, 2)
	var start_month := career.date.substr(0, 7)

	cal.select_date(match_date)
	await _frames(2)
	nav.confirmed.emit()
	await _frames(3)
	_check(cal.confirm_modal().is_open(), "Enter on match_date opens confirmation UiModal")
	cal.confirm_modal().activate_focused()
	await _frames(10)
	_check(career.date == match_date,
		"simulating to match_date stops on match_date (%s)" % career.date)
	_check(not career.results.has(first_fid),
		"arriving on match_date leaves own match unplayed so player can play it")

	# 3b. Now simulate past match_date -> leaving match_date calculates the result immediately
	cal.select_date(target_date)
	await _frames(2)
	nav.confirmed.emit()
	await _frames(3)
	_check(cal.confirm_modal().is_open(), "Enter on future date opens confirmation UiModal")

	# Track immediate cell score update when leaving match day via sim_day_applied signal
	var match_cell_updated_immediately := [false]
	var month_flipped := [false]
	cal.sim_day_applied.connect(func(d: String, step_res: Dictionary) -> void:
		if d.substr(0, 7) != start_month:
			month_flipped[0] = true
		if bool(step_res.get("played_match", false)):
			var mc := cal.cell_for_date(d)
			if mc != null and not str(mc.get("score_text")).is_empty() \
					and str(mc.get("outcome")) in ["W", "D", "L"]:
				match_cell_updated_immediately[0] = true)

	# Confirm SIMULATE
	cal.confirm_modal().activate_focused()
	await _frames(10)

	_check(not cal.is_simulating(), "simulation finished cleanly in instant mode")
	_check(career.date == target_date,
		"career date advanced to target_date (%s == %s)" % [career.date, target_date])
	_check(career.results.has(first_fid),
		"leaving match_date simulated the match result")
	_check(match_cell_updated_immediately[0],
		"played match cell displayed W/D/L score pill immediately when moving past match day")
	if match_date.substr(0, 7) != start_month:
		_check(month_flipped[0], "calendar auto-flipped month during simulation")

	# 4. No Simulation Summary modal after simulation; focus lands on TODAY
	var summary := cal.summary_modal()
	_check(summary == null or not bool(summary.call("is_open")),
		"Simulation Summary modal does not open after simulation")
	_check(cal.selected_date() == career.date,
		"calendar selection lands on new TODAY (%s)" % cal.selected_date())

	# 5. Past days (including played matches) are greyed out & disabled, score pill stays visible
	cal.select_date(match_date)
	await _frames(2)
	var past_cell := cal.cell_for_date(match_date)
	_check(past_cell != null and bool(past_cell.get("is_past")) and bool(past_cell.get("disabled")),
		"past match cell is marked past and disabled")
	_check(past_cell != null and not str(past_cell.get("score_text")).is_empty(),
		"past match cell still displays played score")
	nav.confirmed.emit()
	await _frames(3)
	var report := cal.report_modal()
	_check(not report.is_open(), "past match cell cannot be activated to open match report")

	# Direct CareerMatchReportModal smoke check (used by FIXTURES)
	var fid := str(first_fix.get("id", ""))
	report.open(career, catalog, first_fix, career.results.get(fid, {}),
		career.data.get("match_events", {}).get(fid, {}))
	await _frames(3)
	_check(report.is_open(), "CareerMatchReportModal opens cleanly")
	_check(report.score_text().find("–") >= 0, "report modal renders scoreboard (%s)" % report.score_text())
	_check(report.has_lineups(), "own match report enables LINEUPS tab")
	report.switch_tab("lineups")
	await _frames(2)
	_check(report.active_tab() == "lineups", "LINEUPS tab switches cleanly")
	nav.cancelled.emit()
	await _frames(4)
	_check(not report.is_open(), "Esc closes CareerMatchReportModal")

	# 6. Dismissal emergency stop
	# Pre-mark >= 12 league matches played & set low board trust so next match triggers sacking
	var own_played := 0
	for f in career.schedule:
		if f is Dictionary and str(f.get("competition", career.league_id)) == career.league_id \
				and (str(f.get("home", "")) == career.club_id or str(f.get("away", "")) == career.club_id) \
				and career.results.has(str(f.get("id", ""))):
			own_played += 1
	for f in career.schedule:
		if own_played >= 12:
			break
		if f is Dictionary and str(f.get("competition", career.league_id)) == career.league_id \
				and (str(f.get("home", "")) == career.club_id or str(f.get("away", "")) == career.club_id):
			var f_id := str(f.get("id", ""))
			if not career.results.has(f_id) and str(f.get("date", "")) > CareerSeason.add_days(career.date, 40):
				var is_h := str(f.get("home", "")) == career.club_id
				career.results[f_id] = {"home": 0, "away": 3} if is_h else {"home": 3, "away": 0}
				own_played += 1
	if not (career.data.get("board") is Dictionary):
		CareerBoard.ensure_initialized(career, catalog)
	career.data["board"]["trust"] = 5
	var next_fix := CareerSeason.next_fixture(career)
	if not next_fix.is_empty():
		var sack_target := CareerSeason.add_days(str(next_fix.get("date", career.date)), 14)
		cal.refresh()
		cal.select_date(sack_target)
		await _frames(2)
		nav.confirmed.emit()
		await _frames(3)
		cal.confirm_modal().activate_focused()
		await _frames(10)
		_check(CareerJobs.is_unemployed(career),
			"emergency dismissal switches career to UNEMPLOYED")
		_check(career.date < sack_target,
			"simulation stopped immediately on dismissal day (%s < %s)" % [career.date, sack_target])
		_check(summary == null or not bool(summary.call("is_open")),
			"no summary modal opens on dismissal stop")

	# 7. UNEMPLOYED 12-month calendar simulation
	_check(CareerJobs.is_unemployed(career), "career is now UNEMPLOYED")
	var unemp_target := CareerSeason.add_days(career.date, 5)
	cal.select_date(unemp_target)
	await _frames(2)
	nav.confirmed.emit()
	await _frames(3)
	_check(cal.confirm_modal().is_open(), "UNEMPLOYED future date opens confirmation modal")
	cal.confirm_modal().activate_focused()
	await _frames(8)
	_check(career.date == unemp_target, "UNEMPLOYED calendar simulation advances date cleanly")

	_finish()


func _cleanup() -> void:
	if _directory.is_empty():
		return
	var dir := DirAccess.open(_directory)
	if dir == null:
		return
	dir.list_dir_begin()
	var name := dir.get_next()
	while not name.is_empty():
		if not dir.current_is_dir():
			dir.remove(name)
		name = dir.get_next()
	dir.list_dir_end()
	DirAccess.remove_absolute(ProjectSettings.globalize_path(_directory))
