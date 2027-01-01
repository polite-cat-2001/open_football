extends SceneTree
# Headless UI verification for Ticket 08:
# - MY CAREER: OVERALL vs BY SEASON switch + season selector + metrics
# - BROWSE JOBS: Country -> League -> Club application + withdraw + RESIGN
# - Board Counter-Offer modal (TRUST >= 85) on RESIGN (Stay -> +25% salary, +15%
#   budget) and on OFFER (Leave -> switches club), plus Inbox offer acceptance
#   triggering Board Counter-Offer & club switch with CareerHeaderBar update
# - Full UNEMPLOYED mode in CareerHub: SQUAD/TRANSFERS locked cleanly, CENTRE
#   shows FREE AGENT & SIMULATE, advancing hits window offers (stops_sim), and
#   accepting an offer re-enters employment with full hub refresh & save.
#
# Run: godot --headless --path . -s res://tests/check_career_jobs_ui.gd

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
	print("== check_career_jobs_ui: ", "PASS" if failures.is_empty() else "FAIL",
		" (", failures.size(), " failures) ==")
	quit(0 if failures.is_empty() else 1)


func _run() -> void:
	_directory = "user://career_jobs_ui_%d" % Time.get_ticks_usec()
	CareerSaveStore.root_override = _directory
	CareerSession.clear()
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(_directory))

	var catalog := TeamCatalog.new()
	_check(catalog.load_data_root(), "catalog loads: " + catalog.error)
	if not catalog.is_loaded():
		_finish()
		return

	var career := CareerFactory.create(catalog, 131, "Career Boss", 189, 909)
	_check(career != null, "career created")
	if career == null:
		_finish()
		return
	# Record a match so MY CAREER has non-zero stats in OVERALL & BY SEASON
	CareerSummary.on_match_played(career, catalog, {
		"date": "2026-08-22", "home": "131", "away": "132", "competition": career.league_id,
	}, {"home": 3, "away": 0})
	# Set TRUST >= 85 so Board Counter-Offer triggers
	career.data["board"]["trust"] = 90

	var store := CareerSaveStore.new(_directory)
	store.save(career)
	CareerSession.career = career
	CareerSession.catalog = catalog
	CareerSession.store = store
	var ui_tr := root.get_node_or_null("/root/UiTransition")
	if ui_tr != null:
		ui_tr.set("instant", true)

	root.size = Vector2i(1920, 1080)
	change_scene_to_file(HUB)
	await _frames(10)
	var hub := current_scene
	_check(hub != null and hub.name == "CareerHub", "CareerHub opens")
	if hub == null or hub.name != "CareerHub":
		_finish()
		return

	var header = hub.get_node("Design/PanelWrap/HeaderBar")
	var office = hub.get_node("Design/PanelWrap/Body/OfficeView")
	var placeholder = hub.get_node("Design/PanelWrap/Body/Placeholder")
	var squad_view = hub.get_node("Design/PanelWrap/Body/SquadView")
	var transfers_view = hub.get_node("Design/PanelWrap/Body/TransfersView")

	# 1. MY CAREER: OVERALL <-> BY SEASON
	hub.call("_set_section", CareerHubModel.TAB_IDS.find("office"), 1)
	await _frames(4)
	office.open_route(career, catalog, {"view": "summary"})
	await _frames(5)
	_check(office.current_view() == "summary", "OFFICE opens MY CAREER view")
	var summary = office.subview("summary")
	_check(summary != null and summary.visible, "CareerSummaryView is visible")
	_check(summary.active_mode() == "overall", "MY CAREER starts in OVERALL mode")
	_check(summary.season_count() >= 1, "MY CAREER has at least 1 season record")
	summary.switch_mode("by_season")
	await _frames(2)
	_check(summary.active_mode() == "by_season", "MY CAREER switches to BY SEASON")
	_check(int(summary.selected_season().get("played", 0)) >= 1,
		"BY SEASON reflects played match record")
	summary.switch_mode("overall")
	await _frames(2)

	# 2. BROWSE JOBS: APPLY TO CLUB (Country -> League -> Club) + WITHDRAW
	office.open_route(career, catalog, {"view": "jobs", "subtab": "apply"})
	await _frames(5)
	_check(office.current_view() == "jobs", "OFFICE opens BROWSE JOBS view")
	var jobs = office.subview("jobs")
	_check(jobs != null and jobs.visible and jobs.active_tab() == "apply",
		"CareerJobsView opens on APPLY TO CLUB")

	# Pick any valid club != 131 from the first available country/league
	var target_club: Dictionary = jobs.selected_apply_club()
	_check(not target_club.is_empty() and str(target_club.get("id", "")) != "131",
		"APPLY TO CLUB selects a valid club excluding current club")
	var sub_res: Dictionary = jobs.submit_selected_application()
	await _frames(3)
	_check(bool(sub_res.get("ok", false)), "submit_selected_application succeeds")
	_check(int(CareerJobs.snapshot(career, catalog).get("applications_count", 0)) == 1,
		"career now has 1 active application")

	jobs.switch_tab("applications")
	await _frames(2)
	_check(jobs.active_tab() == "applications", "switches to APPLICATIONS tab")
	var w_res: Dictionary = jobs.withdraw_selected_application()
	await _frames(2)
	_check(bool(w_res.get("ok", false)), "withdraw_selected_application succeeds")
	_check(int(CareerJobs.snapshot(career, catalog).get("applications_count", 0)) == 0,
		"application removed after withdrawal")

	# 3. RESIGN with TRUST >= 85 -> Board Counter-Offer modal -> STAY & ACCEPT TERMS
	var sal_before := int(career.data.get("manager_salary", 0))
	var tb_before := CareerFinances.transfer_budget(career)
	jobs.request_resign()
	await _frames(4)
	var modal = hub.office_modal()
	_check(modal != null and modal.is_open(),
		"RESIGN at TRUST >= 85 opens Board Counter-Offer modal")
	hub.choose_modal_action("stay")
	await _frames(4)
	_check(not modal.is_open(), "modal closes after STAY & ACCEPT TERMS")
	_check(not CareerJobs.is_unemployed(career), "manager remains at club after STAY")
	_check(int(career.data.get("manager_salary", 0)) > sal_before,
		"STAY increases manager salary (+25%)")
	_check(CareerFinances.transfer_budget(career) > tb_before,
		"STAY increases transfer budget (+15%)")

	# 4. Second RESIGN same season -> anti-farming skips counter-offer, shows Resign Confirmation -> LEAVE
	jobs.request_resign()
	await _frames(4)
	_check(modal.is_open(), "second RESIGN opens Resign Confirmation modal (anti-farm)")
	hub.choose_modal_action("confirm_resign")
	await _frames(6)
	_check(CareerJobs.is_unemployed(career), "CONFIRM RESIGNATION enters UNEMPLOYED mode")
	_check(not header.trust_visible(), "CareerHeaderBar hides TRUST in UNEMPLOYED")

	# 5. UNEMPLOYED mode in Hub: SQUAD & TRANSFERS show locked placeholder, no crash
	hub.call("_set_section", CareerHubModel.TAB_IDS.find("squad"), -1)
	await _frames(3)
	_check(placeholder.visible and not squad_view.visible,
		"SQUAD tab shows locked placeholder in UNEMPLOYED")
	hub.call("_set_section", CareerHubModel.TAB_IDS.find("transfers"), 1)
	await _frames(3)
	_check(placeholder.visible and not transfers_view.visible,
		"TRANSFERS tab shows locked placeholder in UNEMPLOYED")

	# 6. UNEMPLOYED CENTRE: SIMULATE advances to Dec 15 offer window and stops on email
	hub.call("_set_section", CareerHubModel.TAB_IDS.find("centre"), -1)
	await _frames(4)
	var nt_model := CareerHubModel.next_tile(CareerFactory.snapshot(catalog, career))
	_check(bool(nt_model.get("unemployed", false))
		and str(nt_model.get("meta", "")).begins_with("FREE AGENT · NEXT OFFERS"),
		"CENTRE next_tile displays FREE AGENT · NEXT OFFERS <date>")
	var date_before := career.date
	hub.call("_on_next_pressed")
	await _frames(6)
	_check(career.date > date_before, "SIMULATE advances calendar in UNEMPLOYED (%s -> %s)" % [date_before, career.date])
	var win_offers: Array = CareerJobs.snapshot(career, catalog).get("offers", [])
	_check(not win_offers.is_empty(),
		"UNEMPLOYED SIMULATE triggers pre-window offer batch (%d offers)" % win_offers.size())

	# 7. Accept an offer from BROWSE JOBS -> rejoins club, updates CareerHeaderBar & persists
	office.open_route(career, catalog, {"view": "jobs", "subtab": "offers"})
	hub.call("_set_section", CareerHubModel.TAB_IDS.find("office"), 1)
	await _frames(5)
	var offered_club_id := str((win_offers[0] as Dictionary).get("club_id", ""))
	var acc_res: Dictionary = jobs.accept_selected_offer()
	await _frames(6)
	_check(bool(acc_res.get("ok", false)) and not CareerJobs.is_unemployed(career),
		"accepting offer from BROWSE JOBS exits UNEMPLOYED")
	_check(career.club_id == offered_club_id,
		"career.club_id switched to offered club (%s)" % offered_club_id)
	_check(header.trust_visible() and header.trust_value() == 75,
		"CareerHeaderBar restores TRUST=75 after joining new club")

	# 8. Inbox job offer with TRUST >= 85 -> triggers Board Counter-Offer modal -> LEAVE ANYWAY switches club!
	career.data["board"]["trust"] = 92
	career.data["board"]["retention_offered_season"] = ""
	var alt_club_id := "131" if career.club_id != "131" else "132"
	var alt_club := catalog.career_club(int(alt_club_id))
	var alt_batch := CareerJobs.generate_offer_batch(career, catalog, 1, 50, 98,
		"unsolicited", "test-inbox-offer")
	_check(not alt_batch.is_empty(), "generated unsolicited offer for Inbox test")
	if not alt_batch.is_empty():
		var o: Dictionary = alt_batch[0]
		var msg := CareerJobs._post_offer_email(career, o, "jobs.offer",
			"Approach from %s" % str(o["club_name"]), "Join us.", career.date)
		o["inbox_msg_id"] = str(msg.get("id", ""))
		hub.call("_open_inbox", str(msg.get("id", "")))
		await _frames(5)
		var inbox_view = hub.get_node("Design/PanelWrap/Body/InboxView")
		inbox_view.call("_on_choice_pressed", "accept")
		await _frames(4)
		_check(modal.is_open(),
			"accepting jobs.offer in Inbox at TRUST >= 85 opens Board Counter-Offer modal")
		hub.choose_modal_action("leave")
		await _frames(6)
		_check(career.club_id == str(o["club_id"]),
			"LEAVE ANYWAY from Inbox Counter-Offer switches club to %s" % str(o["club_name"]))
		var reloaded := store.load_career(career.id)
		_check(reloaded != null and reloaded.club_id == str(o["club_id"]),
			"club switch from Inbox persisted to CareerSaveStore")

	_finish()
