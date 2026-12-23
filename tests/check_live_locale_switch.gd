extends SceneTree
# End-to-end live locale switching verification (spec §11.5, Ticket 12):
# - MainMenu, SettingsScreen (8th tile LANGUAGE + skipping disabled slot 6),
#   PauseScreen, GpfGamePlan, CareerHub update immediately via UiLocale.set_language()
#   without recreating scenes.
# - UiCalendarLocale.weekday_labels() updates live on locale change.
# - CareerInbox (sender/subject/body/options/reason/chosen_label/resolution_note
#   + PLAYER CHAT raw player sender) and CareerBoard objectives (title_key/title_params)
#   created on en render dynamically on ru and de, while legacy raw saves keep working.
#
# Run: godot --headless --path . -s res://tests/check_live_locale_switch.gd

const MAIN_MENU := "res://scenes/main_menu.tscn"
const SETTINGS_SCENE := "res://scenes/ui/settings_screen.tscn"
const PAUSE_SCENE := "res://scenes/match/pause_screen.tscn"
const CAREER_HUB := "res://scenes/career_hub.tscn"

var failures: Array[String] = []


func _init() -> void:
	call_deferred("_run")


func _check(condition: bool, message: String) -> void:
	if condition:
		print("  ok: ", message)
	else:
		failures.append(message)
		print("  FAIL: ", message)


func _check_eq(actual, expected, message: String) -> void:
	_check(actual == expected, "%s (actual=%s, expected=%s)" % [
		message, str(actual), str(expected)])


func _frames(count: int) -> void:
	for _i in count:
		await process_frame


func _run() -> void:
	var ui_locale := root.get_node("UiLocale")
	ui_locale.reset_for_tests("en")

	await _test_main_menu_and_calendar(ui_locale)
	await _test_settings_screen_live_switch(ui_locale)
	await _test_pause_and_game_plan_live_switch(ui_locale)
	await _test_career_hub_and_saves_live_switch(ui_locale)

	ui_locale.reset_for_tests("en")
	print("== check_live_locale_switch: ",
		"PASS" if failures.is_empty() else "FAIL",
		" (", failures.size(), " failures) ==")
	quit(0 if failures.is_empty() else 1)


func _test_main_menu_and_calendar(ui_locale: Node) -> void:
	print("-- MainMenu & UiCalendarLocale live switch")
	CareerSaveStore.root_override = "user://live_l10n_menu_%d" % Time.get_ticks_usec()
	var vp := SubViewport.new()
	vp.size = Vector2i(1920, 1080)
	vp.render_target_update_mode = SubViewport.UPDATE_DISABLED
	root.add_child(vp)
	var menu: Node = (load(MAIN_MENU) as PackedScene).instantiate()
	vp.add_child(menu)
	await _frames(6)

	var tab_bar := menu.get_node("Design/PanelWrap/TabBar") as UiTabBar
	var quick_tile := menu.get_node("Design/PanelWrap/PlayGrid/QuickMatchTile") as BentoTile
	var lang_tile := menu.get_node("Design/PanelWrap/SettingsGrid/LanguageTile") as BentoTile
	var en_tab0 := tab_bar.get_tab_button(0).text
	var en_tab1 := tab_bar.get_tab_button(1).text
	var en_quick := quick_tile.title
	var en_flag: Texture2D = lang_tile.get("_flag_rect").texture

	_check_eq(UiCalendarLocale.weekday_labels("ru_RU")[0], "MON",
		"calendar weekday_labels('ru_RU') starts with MON in en")

	ui_locale.set_language("ru", false)
	await _frames(3)
	_check(tab_bar.get_tab_button(0).text != en_tab0,
		"MainMenu UiTabBar tab 0 updated live to ru: " + tab_bar.get_tab_button(0).text)
	_check(tab_bar.get_tab_button(1).text != en_tab1,
		"MainMenu UiTabBar tab 1 updated live to ru: " + tab_bar.get_tab_button(1).text)
	_check(quick_tile.title != en_quick,
		"MainMenu QuickMatchTile updated live to ru: " + quick_tile.title)
	_check_eq(lang_tile.subtitle, "Русский", "LanguageTile endonym updated live to Русский")
	var ru_flag: Texture2D = lang_tile.get("_flag_rect").texture
	_check(ru_flag != null and ru_flag != en_flag, "LanguageTile flag texture switched live to ru")
	var ru_days := UiCalendarLocale.weekday_labels("ru_RU")
	_check(ru_days[0] != "MON" and ru_days[0] == UiText.upper(UiText.format_weekday(1, true, "ru"), "ru"),
		"UiCalendarLocale.weekday_labels('ru_RU') reflects ru live: " + str(ru_days))

	ui_locale.set_language("en", false)
	await _frames(3)
	_check_eq(tab_bar.get_tab_button(0).text, en_tab0, "MainMenu tab 0 restored to en")
	_check_eq(quick_tile.title, en_quick, "MainMenu QuickMatchTile restored to en")
	_check_eq(lang_tile.subtitle, "English", "LanguageTile endonym restored to English")
	_check_eq(UiCalendarLocale.weekday_labels("ru_RU")[0], "MON",
		"UiCalendarLocale restored to MON on en")

	vp.queue_free()
	await _frames(2)


func _test_settings_screen_live_switch(ui_locale: Node) -> void:
	print("-- SettingsScreen live switch & disabled tile skip")
	var host := Control.new()
	host.size = Vector2(1480.0, 900.0)
	root.add_child(host)
	var settings := (load(SETTINGS_SCENE) as PackedScene).instantiate() as SettingsScreen
	host.add_child(settings)
	settings.size = Vector2(1480.0, 900.0)
	await _frames(2)
	settings.open({})
	await _frames(2)

	# Navigate MATCH OPTIONS [5] -> Right skips disabled SIDE SELECTION [6] -> LANGUAGE [7]
	settings.handle_nav(Vector2i.DOWN)
	settings.handle_nav(Vector2i.RIGHT)
	settings.handle_nav(Vector2i.RIGHT)
	_check_eq(int(settings.get("_tile_index")), 7,
		"SettingsScreen Right from MATCH OPTIONS skips disabled slot 6 to LANGUAGE")
	var tiles: Array = settings.get("_tiles")
	var lang_tile: BentoTile = tiles[7]
	var gameplay_tile: BentoTile = tiles[0]
	var en_gp := gameplay_tile.title

	ui_locale.set_language("ru", false)
	await _frames(2)
	_check_eq(lang_tile.subtitle, "Русский", "SettingsScreen LANGUAGE tile endonym updated to Русский")
	_check(gameplay_tile.title != en_gp,
		"SettingsScreen Gameplay tile title updated to ru: " + gameplay_tile.title)

	ui_locale.set_language("en", false)
	await _frames(2)
	_check_eq(lang_tile.subtitle, "English", "SettingsScreen LANGUAGE tile restored to English")
	_check_eq(gameplay_tile.title, en_gp, "SettingsScreen Gameplay tile restored to en")

	settings.dismiss()
	host.queue_free()
	await _frames(2)


func _test_pause_and_game_plan_live_switch(ui_locale: Node) -> void:
	print("-- PauseScreen & GpfGamePlan live switch")
	var pause := (load(PAUSE_SCENE) as PackedScene).instantiate() as PauseScreen
	root.add_child(pause)
	pause.size = Vector2(1920.0, 1080.0)
	await _frames(2)
	var en_cont := pause.continue_tile.title

	ui_locale.set_language("ru", false)
	await _frames(2)
	_check(pause.continue_tile.title != en_cont,
		"PauseScreen continue tile updated live to ru: " + pause.continue_tile.title)

	ui_locale.set_language("en", false)
	await _frames(2)
	_check_eq(pause.continue_tile.title, en_cont, "PauseScreen continue tile restored to en")
	pause.queue_free()
	await _frames(2)

	# GpfGamePlan live switch
	var plan := GpfGamePlan.new()
	root.add_child(plan)
	plan.size = Vector2(1920.0, 1080.0)
	await _frames(2)
	var plan_tabs: UiTabBar = plan.get("_tabs_bar")
	if plan_tabs != null and plan_tabs.tab_count() >= 3:
		var en_t0 := plan_tabs.get_tab_button(0).text
		var en_t1 := plan_tabs.get_tab_button(1).text
		ui_locale.set_language("ru", false)
		await _frames(2)
		_check(plan_tabs.get_tab_button(0).text != en_t0
			and plan_tabs.get_tab_button(1).text != en_t1,
			"GpfGamePlan tabs updated live to ru: %s / %s" % [
				plan_tabs.get_tab_button(0).text, plan_tabs.get_tab_button(1).text])
		ui_locale.set_language("en", false)
		await _frames(2)
		_check_eq(plan_tabs.get_tab_button(0).text, en_t0, "GpfGamePlan tab 0 restored to en")
	else:
		_check(plan.has_method("_apply_locale"), "GpfGamePlan implements _apply_locale()")
	plan.queue_free()
	await _frames(2)


func _test_career_hub_and_saves_live_switch(ui_locale: Node) -> void:
	print("-- CareerHub & Career saves (CareerInbox + CareerBoard + legacy fallback)")
	var catalog := TeamCatalog.shared()
	catalog.load_data_root()
	var career := CareerFactory.create(catalog, 131, "Alex Manager", 189, 77)
	_check(career != null, "created test career for live switch")
	if career == null:
		return

	# 1. CareerBoard objective created on en renders dynamically on ru & de
	var board_objs: Array = career.data.get("board", {}).get("objectives", [])
	_check(not board_objs.is_empty(), "career has board objectives")
	if not board_objs.is_empty():
		var obj: Dictionary = board_objs[0]
		_check(not str(obj.get("title_key", "")).is_empty(),
			"CareerBoard objective stores title_key")
		var en_title := UiText.resolve_record(obj, "title", "en")
		var ru_title := UiText.resolve_record(obj, "title", "ru")
		var de_title := UiText.resolve_record(obj, "title", "de")
		_check(en_title != ru_title and en_title != de_title and ru_title != de_title,
			"Board objective translates live en/ru/de: %s | %s | %s" % [en_title, ru_title, de_title])

	# 2. CareerInbox: CEO message + PLAYER CHAT raw sender + refresh_options + resolve_external + process_due + legacy
	var ceo_msg := CareerInbox.post(career, {
		"category": "board",
		"subject": "Board warning",
		"subject_key": "career.board.email.warn_subject",
		"body": "Expectations are high.",
		"body_key": "career.board.email.warn_body",
		"body_params": {"trust": 45},
		"action": {
			"kind": "choices",
			"label": "Respond",
			"label_key": "career.inbox.action.respond",
			"expires_at": "2026-07-02",
			"options": [
				{"id": "accept", "label": "OPEN", "label_key": "career.inbox.action.open"},
				{"id": "decline", "label": "BROWSE OFFERS", "label_key": "career.inbox.action.browse_offers"},
			],
		},
	})
	_check_eq(str(ceo_msg.get("sender_key", "")), "career.inbox.sender.ceo",
		"default CareerInbox.post sets sender_key to ceo")
	var en_sender := UiText.resolve_record(ceo_msg, "sender", "en")
	var ru_sender := UiText.resolve_record(ceo_msg, "sender", "ru")
	var de_sender := UiText.resolve_record(ceo_msg, "sender", "de")
	_check(en_sender != ru_sender and en_sender != de_sender,
		"CEO sender translates live: %s | %s | %s" % [en_sender, ru_sender, de_sender])

	# refresh_options preserves option label_key/reason_key
	CareerInbox.refresh_options(career, catalog, ceo_msg)
	var opt0: Dictionary = ceo_msg["action"]["options"][0]
	_check_eq(str(opt0.get("label_key", "")), "career.inbox.action.open",
		"refresh_options preserves option label_key")
	_check(UiText.resolve_record(opt0, "label", "ru") != UiText.resolve_record(opt0, "label", "en"),
		"option label translates live after refresh_options")

	# resolve_external stores chosen_label_key and resolution_note_key
	CareerInbox.resolve_external(career, str(ceo_msg["id"]), "accept", "OPEN", "Done",
		"career.inbox.action.open", {}, "career.inbox.expired", {})
	_check_eq(str(ceo_msg["action"].get("chosen_label_key", "")), "career.inbox.action.open",
		"resolve_external persists chosen_label_key")
	_check_eq(str(ceo_msg["action"].get("resolution_note_key", "")), "career.inbox.expired",
		"resolve_external persists resolution_note_key")
	_check(UiText.resolve_record(ceo_msg["action"], "chosen_label", "de") != UiText.resolve_record(ceo_msg["action"], "chosen_label", "en"),
		"chosen_label translates live on de")

	# process_due sets expired keys on overdue choice
	var due_msg := CareerInbox.post(career, {
		"category": "board",
		"subject": "Expiring notice",
		"body": "Respond soon.",
		"action": {
			"kind": "choices",
			"expires_at": "2020-01-01",
			"options": [{"id": "ok", "label": "OK"}],
		},
	})
	CareerInbox.process_due(career, catalog)
	_check_eq(str(due_msg["action"].get("chosen_label_key", "")), "career.inbox.expired",
		"process_due writes chosen_label_key = career.inbox.expired")
	_check(UiText.resolve_record(due_msg["action"], "chosen_label", "ru") != UiText.resolve_record(due_msg["action"], "chosen_label", "en"),
		"expired chosen_label translates live on ru")

	# PLAYER CHAT keeps raw player name (sender_key == "") without substituting CEO
	var chat_msg := CareerInbox.post(career, {
		"category": "player_chat",
		"sender": "Pedri Gonzalez",
		"subject": "Playing time",
		"body": "Boss, I want to start.",
	})
	_check_eq(str(chat_msg.get("sender_key", "")), "",
		"PLAYER CHAT leaves sender_key empty so raw player name is preserved")
	_check_eq(UiText.resolve_record(chat_msg, "sender", "ru"), "Pedri Gonzalez",
		"PLAYER CHAT sender stays raw player name on ru")

	# Legacy raw record without *_key renders cleanly without error
	var legacy_msg := {"sender": "Old Scout", "subject": "Legacy Subject", "body": "Legacy Body"}
	var legacy_obj := {"title": "Legacy Objective"}
	_check_eq(UiText.resolve_record(legacy_msg, "subject", "ru"), "Legacy Subject",
		"legacy inbox message without _key falls back cleanly")
	_check_eq(UiText.resolve_record(legacy_obj, "title", "de"), "Legacy Objective",
		"legacy board objective without _key falls back cleanly")

	# 3. CareerHub live switch
	var save_dir := "user://live_l10n_hub_%d" % Time.get_ticks_usec()
	var store := CareerSaveStore.new(save_dir)
	store.save(career)
	CareerSession.career = career
	CareerSession.store = store
	CareerSession.catalog = catalog

	var vp := SubViewport.new()
	vp.size = Vector2i(1920, 1080)
	vp.render_target_update_mode = SubViewport.UPDATE_DISABLED
	root.add_child(vp)
	var hub: Node = (load(CAREER_HUB) as PackedScene).instantiate()
	vp.add_child(hub)
	await _frames(8)

	var hub_tabs := hub.get_node("Design/PanelWrap/Body/TabBar") as UiTabBar
	var en_hub_tab0 := hub_tabs.get_tab_button(0).text
	var en_hub_tab1 := hub_tabs.get_tab_button(1).text

	ui_locale.set_language("ru", false)
	await _frames(4)
	_check(hub_tabs.get_tab_button(0).text != en_hub_tab0
		and hub_tabs.get_tab_button(1).text != en_hub_tab1,
		"CareerHub UiTabBar updated live to ru: %s / %s" % [
			hub_tabs.get_tab_button(0).text, hub_tabs.get_tab_button(1).text])

	ui_locale.set_language("en", false)
	await _frames(4)
	_check_eq(hub_tabs.get_tab_button(0).text, en_hub_tab0, "CareerHub tab 0 restored to en")
	_check_eq(hub_tabs.get_tab_button(1).text, en_hub_tab1, "CareerHub tab 1 restored to en")

	vp.queue_free()
	CareerSession.clear()
	await _frames(2)
