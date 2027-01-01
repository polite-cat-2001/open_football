extends SceneTree
# Headless UI check for CareerInboxView and CareerHub Inbox integration (Stage 1).
# Run: godot --headless --path . -s res://tests/check_career_inbox_ui.gd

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
	CareerInbox.clear_handlers()
	_cleanup()
	CareerSaveStore.root_override = ""
	CareerSession.clear()
	print("== check_career_inbox_ui: ", "PASS" if failures.is_empty() else "FAIL",
		" (", failures.size(), " failures) ==")
	quit(0 if failures.is_empty() else 1)


func _run() -> void:
	_directory = "user://career_inbox_ui_test_%d" % Time.get_ticks_usec()
	CareerSaveStore.root_override = _directory
	CareerSession.clear()
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(_directory))
	var nav := root.get_node("UiNav")

	var catalog := TeamCatalog.new()
	_check(catalog.load_data_root(), "catalog opens the database: " + catalog.error)
	if not catalog.is_loaded():
		_finish()
		return
	var career := CareerFactory.create(catalog, 131, "UI Inbox Manager", 189, 55)
	_check(career != null, "career is created")
	if career == null:
		_finish()
		return

	var own_pid := str(career.player_ids[0])
	var target_pid := str((catalog.career_squad(11)[0] as Dictionary).get("id", ""))
	# Seed an incoming offer + unread emails + player chat choice.
	career.incoming_offers.append({
		"id": "inc-ui-1",
		"player_id": own_pid,
		"club_id": "11",
		"club_name": "Club 11",
		"kind": "transfer",
		"amount": 3000000,
		"status": "pending",
		"acknowledged": false,
		"created_at": career.date,
		"expires_at": CareerSearch.add_days(career.date, 7),
	})
	CareerInbox.post(career, {
		"tab": CareerInbox.TAB_EMAIL,
		"date": career.date,
		"sender": "Chief Executive",
		"sender_kind": "other_club",
		"sender_club_id": "11",
		"subject": "Transfer offer for star",
		"body": "Review in Transfer Centre.",
		"stops_sim": true,
		"action": {
			"kind": "navigate",
			"label": "GO TO TRANSFER CENTRE",
			"route": {
				"tab": "transfers",
				"view": "centre",
				"subtab": "received",
				"player_id": own_pid,
				"scout_id": "",
			},
		},
	})
	CareerInbox.post(career, {
		"tab": CareerInbox.TAB_EMAIL,
		"date": career.date,
		"sender": "Medical Team",
		"sender_kind": "player",
		"sender_player_id": own_pid,
		"subject": "Medical check",
		"body": "Check player in Squad Centre.",
		"action": {
			"kind": "navigate",
			"label": "GO TO SQUAD CENTRE",
			"route": {
				"tab": "squad",
				"view": "centre",
				"subtab": "",
				"player_id": own_pid,
				"scout_id": "",
			},
		},
	})
	var choice_applied := {"id": ""}
	CareerInbox.register_handler("ui.test.choice",
		func(_c: Career, _cat: TeamCatalog, _payload: Dictionary, opt: String) -> Dictionary:
			choice_applied["id"] = opt
			return {"ok": true, "error": "", "note": "Resolved via UI"})
	var chat_msg := CareerInbox.post(career, {
		"tab": CareerInbox.TAB_PLAYER_CHAT,
		"date": career.date,
		"sender": "Young Prospect",
		"sender_kind": "player",
		"sender_player_id": own_pid,
		"subject": "Ready for senior squad",
		"body": "Promote me or let me go.",
		"stops_sim": true,
		"action": {
			"kind": "choices",
			"handler": "ui.test.choice",
			"options": [
				{"id": "disabled_opt", "label": "DISABLED", "enabled": false, "reason": "NO BUDGET"},
				{"id": "ok_opt", "label": "APPROVE", "enabled": true, "reason": ""},
			],
		},
	})
	var chat_id := str(chat_msg["id"])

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

	var inbox_tile = hub.get_node("Design/PanelWrap/Body/Grid/NewsTile")
	var inbox_view = hub.get_node("Design/PanelWrap/Body/InboxView")
	var tab_bar = hub.get_node("Design/PanelWrap/Body/TabBar")
	var breadcrumb = hub.get_node("Design/PanelWrap/Body/Breadcrumb")
	var transfers_view = hub.get_node("Design/PanelWrap/Body/TransfersView")
	var squad_view = hub.get_node("Design/PanelWrap/Body/SquadView")

	# 1. Live INBOX tile on CENTRE.
	_check(inbox_tile.focus_mode == Control.FOCUS_ALL, "INBOX tile is focusable")
	_check(inbox_tile.title == "INBOX" and inbox_tile.subtitle == "Ready for senior squad",
		"INBOX tile shows title and latest unread preview")
	var tile_badge: PanelContainer = inbox_tile.get("_badge")
	_check(tile_badge != null and tile_badge.visible
		and str((inbox_tile.get("_badge_label") as Label).text) == "3 NEW",
		"INBOX tile shows 3 NEW unread badge")

	# 2. Open Inbox, verify tabs, read marking, and independence from incoming offers badge.
	inbox_tile.pressed.emit()
	await _frames(4)
	_check(inbox_view.is_open() and inbox_view.visible, "pressing INBOX tile opens CareerInboxView")
	_check(not tab_bar.visible and breadcrumb.visible, "main tab bar swaps to CAREER > INBOX breadcrumb")
	_check(inbox_view.current_tab() == CareerInbox.TAB_EMAIL, "opens on EMAIL tab when emails are unread")
	_check(inbox_view.message_ids().size() == 2, "EMAIL tab lists both emails")
	_check(CareerIncomingOffers.unread_count(career) == 1,
		"reading emails in INBOX does not clear Transfer Centre unread badge")

	# 3. Verify Q/E/S keys do not leak into CareerHub while Inbox is open.
	var e_key := InputEventKey.new()
	e_key.keycode = KEY_E
	e_key.physical_keycode = KEY_E
	e_key.pressed = true
	Input.parse_input_event(e_key)
	await _frames(3)
	_check(inbox_view.is_open() and inbox_view.current_tab() == CareerInbox.TAB_PLAYER_CHAT,
		"E switches inbox tab to PLAYER CHAT without leaking to hub")
	_check(tab_bar.get_active_tab() == 0, "hub tab stays on Centre while inbox owns E")

	# 4. Choices inline interaction & delete block on unresolved choices.
	_check(inbox_view.selected_id() == chat_id, "PLAYER CHAT selects the choice message")
	var x_key := InputEventKey.new()
	x_key.keycode = KEY_X
	x_key.physical_keycode = KEY_X
	x_key.pressed = true
	Input.parse_input_event(x_key)
	await _frames(3)
	_check(inbox_view.message_ids().has(chat_id),
		"X does not delete unresolved choices message")

	nav.confirmed.emit()
	await _frames(3)
	_check(inbox_view.zone() == "actions", "Enter moves focus into choices options")
	nav.confirmed.emit()
	await _frames(2)
	_check(choice_applied["id"] == "", "disabled choice option does not trigger handler")
	nav.moved.emit(Vector2i.DOWN)
	await _frames(2)
	nav.confirmed.emit()
	await _frames(3)
	_check(choice_applied["id"] == "ok_opt"
		and not CareerInbox.has_unresolved_choice(CareerInbox.get_message(career, chat_id)),
		"confirming enabled choice resolves decision inline")
	var body_scroll: Control = inbox_view.get("_body_scroll")
	var action_box: Control = inbox_view.get("_action_box")
	_check(body_scroll.size.y > 120.0 and action_box.position.y > body_scroll.position.y
		and action_box.size.y > 0.0 and action_box.size.y < 140.0,
		"resolved decision banner fits at bottom without crushing body text (body_h=%.0f, action_y=%.0f, action_h=%.0f)" % [
			body_scroll.size.y, action_box.position.y, action_box.size.y,
		])

	# 5. Archive with F, verify ARCHIVE tab only allows Delete.
	var f_key := InputEventKey.new()
	f_key.keycode = KEY_F
	f_key.physical_keycode = KEY_F
	f_key.pressed = true
	Input.parse_input_event(f_key)
	await _frames(3)
	_check(inbox_view.is_empty_state(), "F archives message out of PLAYER CHAT")
	inbox_view.switch_tab(CareerInbox.TAB_ARCHIVE)
	await _frames(3)
	_check(inbox_view.message_ids().has(chat_id), "archived message appears in ARCHIVE tab")
	_check(not inbox_view.archive_selected(), "ARCHIVE tab does not support re-archiving")
	_check(inbox_view.delete_selected() and inbox_view.is_empty_state(),
		"DELETE works in ARCHIVE tab")

	# 6. Navigate action -> Transfer Centre (RECEIVED).
	inbox_view.switch_tab(CareerInbox.TAB_EMAIL)
	await _frames(3)
	# Select the "Transfer offer for star" message (older msg-1, second in list).
	nav.moved.emit(Vector2i.DOWN)
	await _frames(2)
	nav.confirmed.emit()
	await _frames(6)
	_check(not inbox_view.is_open(), "navigate closes Inbox")
	_check(tab_bar.get_active_tab() == 2 and transfers_view.current_view() == "centre",
		"navigate opens Transfers > Transfer Centre")
	var centre = transfers_view.get_node_or_null("Centre")
	_check(centre != null and centre.tab() == "received",
		"Transfer Centre opens directly on RECEIVED subtab")

	# Return to Centre, reopen Inbox, test navigate -> Squad Centre.
	hub.call("_set_section", 0, -1)
	await _frames(4)
	inbox_tile.pressed.emit()
	await _frames(4)
	# Top message in EMAIL is "Medical check" (route -> squad/centre).
	nav.confirmed.emit()
	await _frames(6)
	_check(tab_bar.get_active_tab() == 1 and squad_view.current_view() == "centre",
		"navigate opens Squad > Squad Centre")
	_check(squad_view.focused_id() == "centre-row:%s" % own_pid,
		"Squad Centre focuses the routed player")

	# 7. Step-by-step NEXT stop in UiTransition.instant on an important email day.
	hub.call("_set_section", 0, -1)
	await _frames(4)
	var stop_day := CareerSearch.add_days(career.date, 3)
	var offer_res := CareerTransferOffers.submit(career, catalog, target_pid, "transfer", 90000000)
	_check(bool(offer_res.get("ok", false)), "test offer created for NEXT stop check")
	var offer_obj := CareerTransferOffers.find_offer(career, str(offer_res["offer"]["offer_id"]))
	offer_obj["due"] = stop_day
	var next_tile = hub.get_node("Design/PanelWrap/Body/Grid/NextTile")
	next_tile.pressed.emit()
	await _frames(6)
	var stop_id := str(hub.get("_last_inbox_stop_id"))
	var stop_msg := CareerInbox.get_message(career, stop_id)
	_check(not stop_id.is_empty() and bool(stop_msg.get("stops_sim", false))
		and str(stop_msg.get("date", "")) == career.date and career.date <= stop_day,
		"NEXT in instant mode stops exactly on the important email day (%s)" % career.date)
	# Advance again if an earlier incoming offer stopped before stop_day.
	for _step in range(5):
		if career.date >= stop_day:
			break
		next_tile.pressed.emit()
		await _frames(6)
	_check(career.date == stop_day,
		"NEXT reaches and stops on the scheduled offer response day (%s, got %s)" % [
			stop_day, career.date])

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
