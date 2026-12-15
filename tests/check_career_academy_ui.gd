extends SceneTree
# Headless UI test for CareerAcademyView, Youth Roster, Youth Scouts,
# Map -> Mission flow, Inbox route into Academy, and PLAYER CHAT ultimatum.
# Run: godot --headless --path . -s res://tests/check_career_academy_ui.gd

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
	_cleanup()
	CareerSaveStore.root_override = ""
	CareerSession.clear()
	print("== check_career_academy_ui: ", "PASS" if failures.is_empty() else "FAIL",
		" (", failures.size(), " failures) ==")
	quit(0 if failures.is_empty() else 1)


func _run() -> void:
	_directory = "user://career_academy_ui_test_%d" % Time.get_ticks_usec()
	CareerSaveStore.root_override = _directory
	CareerSession.clear()
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(_directory))
	var nav := root.get_node("UiNav")

	var catalog := TeamCatalog.new()
	_check(catalog.load_data_root(), "catalog opens the database: " + catalog.error)
	if not catalog.is_loaded():
		_finish()
		return
	var career := CareerFactory.create(catalog, 131, "Academy UI Mgr", 189, 505)
	_check(career != null, "career is created")
	if career == null:
		_finish()
		return
	career.balance = 50_000_000

	# Make starter[0] age 16 so it can be promoted, starter[1] age 18 for initial ULTIMATUM badge
	# (which will also expire after 30 days), and starter[2] turn 18 on day 30 for PLAYER CHAT reply.
	var starter_entries: Array = career.data["youth_academy"]["players"]
	var prom_pid := str((starter_entries[0] as Dictionary)["player_id"])
	var expired_ult_pid := str((starter_entries[1] as Dictionary)["player_id"])
	var ult_pid := str((starter_entries[2] as Dictionary)["player_id"])
	CareerPlayers.raw_generated(career, prom_pid)["birth_date"] = "2010-01-01"
	CareerPlayers.raw_generated(career, expired_ult_pid)["birth_date"] = "2008-01-01"
	CareerPlayers.raw_generated(career, ult_pid)["birth_date"] = "2008-07-20"
	CareerYouthAcademy.process_due(career, catalog, career.date)

	var store := CareerSaveStore.new(_directory)
	store.save(career)
	CareerSession.career = career
	CareerSession.catalog = catalog
	CareerSession.store = store

	change_scene_to_file(HUB)
	await _frames(12)
	var hub := current_scene
	_check(hub != null and hub.name == "CareerHub", "career hub opens")
	if hub == null or hub.name != "CareerHub":
		_finish()
		return

	var tab_bar = hub.get_node("Design/PanelWrap/Body/TabBar")
	var office_view = hub.get_node("Design/PanelWrap/Body/OfficeView")
	var placeholder = hub.get_node("Design/PanelWrap/Body/Placeholder")
	var inbox_tile = hub.get_node("Design/PanelWrap/Body/Grid/NewsTile")
	var inbox_view = hub.get_node("Design/PanelWrap/Body/InboxView")

	# 1. Switch to OFFICE tab -> Youth tile toggles YOUTH ACADEMY / YOUTH SCOUTS, no placeholder.
	var office_idx := CareerHubModel.TAB_IDS.find("office")
	hub.call("_set_section", office_idx, 1)
	await _frames(6)
	_check(tab_bar.get_active_tab() == office_idx and office_view.visible and not placeholder.visible,
		"OFFICE tab shows CareerOfficeView instead of placeholder")
	var youth_tile = office_view.youth_tile()
	_check(youth_tile.title == "YOUTH ACADEMY",
		"OFFICE youth tile starts on YOUTH ACADEMY mode")
	_check(str((youth_tile.get("_badge_label") as Label).text) == "ULTIMATUM",
		"YOUTH ACADEMY tile displays ULTIMATUM badge when 18 y.o. awaits decision")
	office_view.toggle_youth_mode(1)
	await _frames(2)
	_check(youth_tile.title == "YOUTH SCOUTS",
		"toggling youth tile switches to YOUTH SCOUTS mode")

	# 2. Enter YOUTH SCOUTS -> hire a youth scout, assign mission via Map -> Mission panel.
	youth_tile.pressed.emit()
	await _frames(5)
	_check(office_view.current_view() == "youth_scouts", "clicking YOUTH SCOUTS opens scouts view")
	var scouts_view = office_view.scouts_view()
	_check(scouts_view.mode() == "scouts", "scouts view opens on SCOUTS tab")
	scouts_view.switch_top_tab("reports")
	await _frames(3)
	_check(scouts_view.mode() == "reports", "switch_top_tab switches SCOUTS -> REPORTS without recursion")
	scouts_view.switch_top_tab("scouts")
	await _frames(3)
	_check(scouts_view.mode() == "scouts", "switch_top_tab switches REPORTS -> SCOUTS cleanly")

	var starter_scout_id := str((career.data["youth_scouting"]["scouts"][0] as Dictionary)["id"])
	scouts_view.open_hire_modal()
	await _frames(3)
	var hire_modal = scouts_view.get("_hire_modal")
	_check(hire_modal != null and hire_modal.is_open(), "hire youth scout modal opens")
	var cand_ids: Array = hire_modal.candidate_ids()
	_check(cand_ids.size() == 5, "hire modal lists 5 youth scout candidates")
	scouts_view.call("_on_hire_selected", str(cand_ids[0]))
	await _frames(3)
	_check((career.data["youth_scouting"]["scouts"] as Array).size() == 2,
		"hiring from modal adds second youth scout")

	# Start mission flow: map_region -> map_country -> mission -> confirm.
	scouts_view.begin_assignment(starter_scout_id)
	await _frames(3)
	_check(scouts_view.mode() == "map_region", "begin_assignment opens region map")
	nav.confirmed.emit()
	await _frames(3)
	_check(scouts_view.mode() == "map_country", "confirm advances to country selection")
	nav.confirmed.emit()
	await _frames(3)
	_check(scouts_view.mode() == "mission", "confirm advances to mission archetype/duration panel")
	var mission_panel = scouts_view.get("_mission_panel")
	mission_panel.select_archetype("playmaker")
	mission_panel.select_duration(3)
	mission_panel.emit_signal("confirmed", "playmaker", 3)
	await _frames(4)
	_check(scouts_view.mode() == "scouts"
		and (career.data["youth_scouting"]["missions"] as Dictionary).has(starter_scout_id),
		"confirming mission assigns youth scout and returns to SCOUTS")

	# 3. Advance 30 days to generate a real report + stops_sim Inbox email, route from Inbox -> REPORTS!
	var day30 := CareerSearch.add_days(career.date, 30)
	var tick := CareerAdvance.tick(career, catalog, day30)
	var stop_id := str(tick.get("inbox_stop_id", ""))
	_check(not stop_id.is_empty(), "monthly youth report creates stops_sim inbox email")

	# Return to Centre, open Inbox on that report email, activate navigate CTA!
	hub.call("_set_section", 0, -1)
	await _frames(4)
	hub.call("_open_inbox", stop_id)
	await _frames(4)
	_check(inbox_view.is_open() and inbox_view.selected_id() == stop_id,
		"Inbox opens directly on the monthly youth report email")
	nav.confirmed.emit()
	await _frames(6)
	_check(tab_bar.get_active_tab() == office_idx and office_view.current_view() == "youth_scouts"
		and scouts_view.mode() == "reports" and scouts_view.scout_filter() == starter_scout_id,
		"Inbox route opens OFFICE > YOUTH SCOUTS > REPORTS pre-filtered by scout_id")
	var rep_ids: Array = scouts_view.report_player_ids()
	_check(rep_ids.size() >= 2, "REPORTS shows the scout's discovered prospects (%d)" % rep_ids.size())
	var rep_cards: Array = scouts_view.get("_rep_cards")
	var rep_pane: CareerPlayerPane = scouts_view.get("_rep_pane")
	var rep_card_crest := rep_cards[0].get_node("Crest") as TextureRect if not rep_cards.is_empty() else null
	var rep_pane_flag := rep_pane.get_node("Card/Content/Head/Club/Crest") as Control
	var rep_pane_nat := rep_pane.get_node("Card/Content/Head/Club/ClubName") as Label
	_check(rep_card_crest != null and rep_card_crest.visible and rep_card_crest.texture != null,
		"youth report card displays player's country flag")
	_check(rep_pane_flag.visible and not rep_pane_nat.text.is_empty() and rep_pane_nat.text != "Youth Prospect",
		"youth report pane displays player's flag and nationality (%s)" % rep_pane_nat.text)

	# Sign first prospect from REPORTS into Youth Academy.
	var signed_pid := str(rep_ids[0])
	var before_acad := (career.data["youth_academy"]["players"] as Array).size()
	scouts_view.trigger_report_action("sign")
	await _frames(4)
	_check((career.data["youth_academy"]["players"] as Array).size() == before_acad + 1,
		"SIGN TO ACADEMY adds prospect from report to Youth Academy")

	# 4. Open YOUTH ACADEMY roster -> sort with S, promote prom_pid, release signed_pid.
	nav.cancelled.emit()
	await _frames(4)
	_check(office_view.current_view() == "hub", "Back returns to OFFICE landing")
	office_view.toggle_youth_mode(-1)
	await _frames(2)
	youth_tile.pressed.emit()
	await _frames(4)
	var roster_view = office_view.roster_view()
	_check(office_view.current_view() == "youth_roster", "YOUTH ACADEMY opens roster view")
	var roster_cards: Array = roster_view.get("_cards")
	var roster_pane: CareerPlayerPane = roster_view.get("_pane")
	var roster_card_crest := roster_cards[0].get_node("Crest") as TextureRect if not roster_cards.is_empty() else null
	var roster_pane_flag := roster_pane.get_node("Card/Content/Head/Club/Crest") as Control
	var roster_pane_nat := roster_pane.get_node("Card/Content/Head/Club/ClubName") as Label
	_check(roster_card_crest != null and roster_card_crest.visible and roster_card_crest.texture != null,
		"youth academy card displays player's country flag")
	_check(roster_pane_flag.visible and not roster_pane_nat.text.is_empty() and roster_pane_nat.text != "Youth Academy",
		"youth academy pane displays player's flag and nationality (%s)" % roster_pane_nat.text)
	var sort_before := str(roster_view.sort_mode())
	var s_key := InputEventKey.new()
	s_key.keycode = KEY_S
	s_key.physical_keycode = KEY_S
	s_key.pressed = true
	Input.parse_input_event(s_key)
	await _frames(3)
	_check(str(roster_view.sort_mode()) != sort_before,
		"S cycles Youth Academy sort without leaking to hub save")

	roster_view.set("_selected_id", prom_pid)
	roster_view.call("_refresh_detail")
	roster_view.trigger_action("promote")
	await _frames(4)
	_check(career.player_ids.has(prom_pid), "PROMOTE TO FIRST TEAM moves 16+ prospect to senior squad")

	# 5. Respond to fresh 18 y.o. ultimatum (triggered on day30) via PLAYER CHAT in CareerInboxView!
	# (Note: expired_ult_pid from day 0 already expired past 14 days on day30.)
	_check(not CareerYouthAcademy.academy_player_ids(career).has(expired_ult_pid),
		"ignored day-0 ultimatum expired after 14 days and player left academy")
	hub.call("_set_section", 0, -1)
	await _frames(4)
	inbox_tile.pressed.emit()
	await _frames(4)
	inbox_view.switch_tab(CareerInbox.TAB_PLAYER_CHAT)
	await _frames(3)
	_check(not inbox_view.is_empty_state(), "18 y.o. ultimatum is visible in PLAYER CHAT")
	nav.confirmed.emit()
	await _frames(2)
	# First option is PROMOTE TO FIRST TEAM!
	nav.confirmed.emit()
	await _frames(4)
	_check(career.player_ids.has(ult_pid),
		"answering PROMOTE in PLAYER CHAT ultimatum promotes player directly into senior squad")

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
