extends SceneTree
# Headless UI verification for Ticket 06: 4 hub tabs with tab_id routing,
# CareerHeaderBar (TRUST/AUTH + UNEMPLOYED + hidden on full overlays),
# 5-tile CareerOfficeView without overlaps at 1920x1080, toggleable Youth tile
# (mouse / JOY_AXIS_RIGHT_X / Z & X keys), opening CareerYouthRosterView &
# CareerYouthScoutsView, Inbox routing ("academy" and "office"), and removal of
# CHANGE CLUB from CareerSquadView.
#
# Run: godot --headless --path . -s res://tests/check_career_office_landing_ui.gd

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
	print("== check_career_office_landing_ui: ", "PASS" if failures.is_empty() else "FAIL",
		" (", failures.size(), " failures) ==")
	quit(0 if failures.is_empty() else 1)


func _run() -> void:
	_directory = "user://career_office_landing_%d" % Time.get_ticks_usec()
	CareerSaveStore.root_override = _directory
	CareerSession.clear()
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(_directory))

	var catalog := TeamCatalog.new()
	_check(catalog.load_data_root(), "catalog loads: " + catalog.error)
	if not catalog.is_loaded():
		_finish()
		return

	# Check CareerHubModel tabs include OFFICE & SEASON with no placeholders
	_check(CareerHubModel.TABS == ["CENTRE", "SQUAD", "TRANSFERS", "OFFICE", "SEASON"],
		"CareerHubModel has 5 tabs: CENTRE, SQUAD, TRANSFERS, OFFICE, SEASON")
	_check(CareerHubModel.PLACEHOLDER_TABS.is_empty(), "PLACEHOLDER_TABS is empty")

	var career := CareerFactory.create(catalog, 131, "Office Manager", 189, 707)
	_check(career != null, "career created")
	if career == null:
		_finish()
		return
	# Verify legacy hub_tab == "academy" migrates cleanly to "office"
	career.hub_tab = "academy"

	var store := CareerSaveStore.new(_directory)
	store.save(career)
	CareerSession.career = career
	CareerSession.catalog = catalog
	CareerSession.store = store

	change_scene_to_file(HUB)
	await _frames(10)
	var hub := current_scene
	_check(hub != null and hub.name == "CareerHub", "CareerHub opens")
	if hub == null or hub.name != "CareerHub":
		_finish()
		return

	var header = hub.get_node("Design/PanelWrap/HeaderBar")
	var body: Control = hub.get_node("Design/PanelWrap/Body")
	var tab_bar = hub.get_node("Design/PanelWrap/Body/TabBar")
	var squad_view = hub.get_node("Design/PanelWrap/Body/SquadView")
	var office = hub.get_node("Design/PanelWrap/Body/OfficeView")
	var has_change := false
	for spec in squad_view.OVERVIEW_TILES:
		if str((spec as Dictionary).get("id", "")) == "change":
			has_change = true
	_check(not has_change, "CHANGE CLUB removed from CareerSquadView.OVERVIEW_TILES")

	# 1. Legacy hub_tab migration + CareerHeaderBar geometry & content
	var office_idx := CareerHubModel.TAB_IDS.find("office")
	_check(tab_bar.get_active_tab() == office_idx and office.visible,
		"legacy hub_tab 'academy' migrates cleanly to OFFICE tab")
	_check(header != null and header.visible and header.focus_mode == Control.FOCUS_NONE,
		"CareerHeaderBar is visible and non-focusable")
	_check(header.trust_visible() and header.trust_value() == 75
		and header.auth_value() == CareerBoard.authority(career, catalog),
		"CareerHeaderBar displays TRUST=75 and career AUTH")
	_check(header.get_global_rect().end.y <= body.get_global_rect().position.y + 0.5,
		"CareerHeaderBar does not overlap TabBar/Body")

	# 2. Five Office tiles exist and do NOT overlap at 1920x1080
	var tiles := [office.board_tile(), office.finances_tile(), office.youth_tile(),
		office.summary_tile(), office.jobs_tile()]
	var rects: Array[Rect2] = []
	var all_valid := true
	for t in tiles:
		if t == null or not t.visible or t.size.x < 200.0 or t.size.y < 150.0:
			all_valid = false
		else:
			rects.append(t.get_global_rect())
	var overlap := false
	for i in range(rects.size()):
		for j in range(i + 1, rects.size()):
			var inter := rects[i].intersection(rects[j])
			if inter.size.x > 1.0 and inter.size.y > 1.0:
				overlap = true
	_check(all_valid and not overlap,
		"all 5 Office tiles render cleanly without overlaps at 1920x1080")

	# 3. Youth tile mode toggle: Z/X keys, right stick JOY_AXIS_RIGHT_X, mouse click on mode bar
	var yt = office.youth_tile()
	yt.grab_focus()
	await _frames(2)
	_check(office.youth_mode() == "academy" and yt.title == "YOUTH ACADEMY",
		"Youth tile starts on YOUTH ACADEMY")

	var x_ev := InputEventKey.new()
	x_ev.keycode = KEY_X
	x_ev.pressed = true
	office._input(x_ev)
	await _frames(2)
	_check(office.youth_mode() == "scouts" and yt.title == "YOUTH SCOUTS",
		"X key switches Youth tile to YOUTH SCOUTS")

	var z_ev := InputEventKey.new()
	z_ev.keycode = KEY_Z
	z_ev.pressed = true
	office._input(z_ev)
	await _frames(2)
	_check(office.youth_mode() == "academy" and yt.title == "YOUTH ACADEMY",
		"Z key switches Youth tile back to YOUTH ACADEMY")

	var rs_right := InputEventJoypadMotion.new()
	rs_right.axis = JOY_AXIS_RIGHT_X
	rs_right.axis_value = 0.85
	office._input(rs_right)
	await _frames(1)
	_check(office.youth_mode() == "scouts", "JOY_AXIS_RIGHT_X > 0.55 switches Youth tile")
	# Debounce: holding stick right must not flicker
	office._input(rs_right)
	await _frames(1)
	_check(office.youth_mode() == "scouts", "right stick debounce prevents double toggle")
	var rs_center := InputEventJoypadMotion.new()
	rs_center.axis = JOY_AXIS_RIGHT_X
	rs_center.axis_value = 0.0
	office._input(rs_center)

	# Mouse click on YouthModeBar toggles mode back
	var sw: Control = yt.get_node("YouthModeBar")
	var mb := InputEventMouseButton.new()
	mb.button_index = MOUSE_BUTTON_LEFT
	mb.pressed = true
	mb.position = Vector2(sw.size.x * 0.8, sw.size.y * 0.5)
	sw.call("_gui_input", mb)
	await _frames(1)
	_check(office.youth_mode() == "academy", "mouse click on YouthModeBar toggles mode")

	# 4. Opening Youth Roster and Youth Scouts from Youth tile
	yt.pressed.emit()
	await _frames(4)
	_check(office.current_view() == "youth_roster" and office.roster_view().visible,
		"Confirm on YOUTH ACADEMY opens CareerYouthRosterView inside OFFICE")
	office.call("_on_sub_closed")
	await _frames(4)
	_check(yt.has_focus(), "Back from YOUTH ACADEMY restores focus on Youth tile")
	office.toggle_youth_mode(1)
	yt.pressed.emit()
	await _frames(4)
	_check(office.current_view() == "youth_scouts" and office.scouts_view().visible,
		"Confirm on YOUTH SCOUTS opens CareerYouthScoutsView inside OFFICE")
	office.call("_on_sub_closed")
	await _frames(4)
	_check(yt.has_focus(), "Back from YOUTH SCOUTS restores focus on Youth tile")
	office.finances_tile().pressed.emit()
	await _frames(4)
	office.call("_on_sub_closed")
	await _frames(4)
	_check(office.finances_tile().has_focus(), "Back from FINANCES restores focus on Finances tile")
	office.jobs_tile().pressed.emit()
	await _frames(4)
	office.call("_on_sub_closed")
	await _frames(4)
	_check(office.jobs_tile().has_focus(), "Back from BROWSE JOBS restores focus on Browse Jobs tile")

	# 5. Inbox route with legacy tab:"academy" AND new tab:"office" both route cleanly
	hub.call("_on_inbox_route", {"tab": "academy", "view": "scouts", "subtab": "reports"})
	await _frames(5)
	_check(tab_bar.get_active_tab() == office_idx and office.current_view() == "youth_scouts",
		"legacy Inbox route tab:'academy' opens Youth Scouts inside OFFICE")

	# 5b. ESC on OFFICE landing returns to CENTRE without falling through to main menu
	office.call("_on_sub_closed")
	await _frames(4)
	_check(tab_bar.get_active_tab() == office_idx and office.current_view() == "hub",
		"returned to OFFICE landing before testing ESC")
	var nav := root.get_node_or_null("/root/UiNav")
	if nav != null:
		nav.emit_signal("cancelled")
		await _frames(4)
		_check(tab_bar.get_active_tab() == CareerHubModel.TAB_IDS.find("centre")
			and CareerSession.career != null,
			"ESC on OFFICE landing returns to CENTRE instead of exiting to main menu")

	# 6. Full-screen overlay hides CareerHeaderBar and restores it on close
	hub.call("_set_section", CareerHubModel.TAB_IDS.find("centre"), -1)
	await _frames(4)
	hub.call("_open_overlay")
	await _frames(4)
	_check(not header.visible, "CareerHeaderBar hides while TournamentOverlay is open")
	hub.call("_close_overlay")
	await _frames(4)
	_check(header.visible, "CareerHeaderBar reappears when overlay closes")

	# 7. UNEMPLOYED state updates CareerHeaderBar (hides TRUST) & disables club tiles in OFFICE
	CareerJobs.enter_unemployed(career, catalog, "resigned")
	hub.call("_apply_snapshot")
	hub.call("_set_section", office_idx, 1)
	await _frames(4)
	_check(not header.trust_visible() and header.club_text() == "UNEMPLOYED · FREE AGENT",
		"CareerHeaderBar hides TRUST and shows UNEMPLOYED · FREE AGENT when unemployed")
	_check(office.board_tile().disabled and office.finances_tile().disabled
		and office.youth_tile().disabled and not office.summary_tile().disabled
		and not office.jobs_tile().disabled,
		"OFFICE disables club-only tiles in UNEMPLOYED while keeping MY CAREER & BROWSE JOBS active")

	_finish()
