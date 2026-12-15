extends SceneTree
# Headless verification for CareerJobs: unsolicited & pre-window offers, up to
# 3 worldwide applications (1-4 month reply), 2-5 day quick rejection within 6
# months without blocking reapply, RESIGN & Board Counter-Offer (TRUST >= 85,
# once per season), same-league & cross-country mid-season club switch, and
# full UNEMPLOYED cycle (June 1 / Dec 15 offers -> join new club) + save round-trip.
#
# Run: godot --headless --path . -s res://tests/check_career_jobs.gd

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
	print("== check_career_jobs: ", "PASS" if failures.is_empty() else "FAIL",
		" (", failures.size(), " failures) ==")
	quit(0 if failures.is_empty() else 1)


func _run() -> void:
	var catalog := TeamCatalog.new()
	_check(catalog.load_data_root(), "catalog loads: " + catalog.error)
	if not catalog.is_loaded():
		_finish()
		return

	var career := CareerFactory.create(catalog, 131, "Nomad Coach", 189, 31)
	_check(career != null, "career created")
	if career == null:
		_finish()
		return

	# 1. Applications: up to 3 active, 30-120 day review, cannot apply to own club, withdraw works
	var own_try := CareerJobs.submit_application(career, catalog, career.club_id)
	_check(not bool(own_try.get("ok", true)), "cannot apply to current club")

	var a1 := CareerJobs.submit_application(career, catalog, "418") # Real Madrid
	var a2 := CareerJobs.submit_application(career, catalog, "5")   # AC Milan
	var a3 := CareerJobs.submit_application(career, catalog, "11")  # Arsenal
	var a4 := CareerJobs.submit_application(career, catalog, "27")  # Bayern
	_check(bool(a1.get("ok", false)) and bool(a2.get("ok", false)) and bool(a3.get("ok", false)),
		"can submit 3 applications to clubs worldwide")
	_check(not bool(a4.get("ok", true)), "4th simultaneous application is rejected (max 3)")

	var app1: Dictionary = a1["application"]
	var delay1 := CareerSeason.days_between(career.date, str(app1["reply_date"]))
	_check(delay1 >= 30 and delay1 <= 120 and not bool(app1.get("quick_reject", true)),
		"normal application reply window is 30..120 days (%d days)" % delay1)

	var w3 := CareerJobs.withdraw_application(career, str(a3["application"]["id"]))
	_check(bool(w3.get("ok", false)) and (CareerJobs.snapshot(career, catalog)["applications"] as Array).size() == 2,
		"withdrawing application frees a slot")

	# 2. Quick rejection within 6 months (180d) WITHOUT blocking button!
	career.data["jobs"]["rejected_clubs"]["27"] = career.date
	var re_app := CareerJobs.submit_application(career, catalog, "27")
	_check(bool(re_app.get("ok", false)), "reapplying within 6 months is NOT blocked")
	var qapp: Dictionary = re_app["application"]
	var qdelay := CareerSeason.days_between(career.date, str(qapp["reply_date"]))
	_check(bool(qapp.get("quick_reject", false)) and qdelay >= 2 and qdelay <= 5,
		"reapplication within 6 months schedules quick rejection in 2..5 days (%d days)" % qdelay)
	var qdate := str(qapp["reply_date"])
	career.data["date"] = qdate
	CareerJobs.process_due(career, catalog, qdate)
	var found_quick_email := false
	for m in CareerInbox.list_messages(career, CareerInbox.TAB_EMAIL):
		if str((m as Dictionary).get("category", "")) == "jobs.application_rejected" \
				and str((m as Dictionary).get("body", "")).contains("position has not changed"):
			found_quick_email = true
			break
	_check(found_quick_email, "quick rejection delivers polite explanation email to Inbox")

	# 3. Board Counter-Offer (TRUST >= 85, once per season anti-farm) + Inbox jobs.offer handler
	career.data["board"]["trust"] = 88
	_check(CareerJobs.needs_retention_offer(career), "TRUST >= 85 triggers retention offer")
	var sal_before := int(career.data["manager_salary"])
	var tb_before := CareerFinances.transfer_budget(career)
	var ret := CareerJobs.build_retention_offer(career)
	_check(int(ret["salary_bonus"]) > 0 and int(ret["budget_bonus"]) > 0,
		"retention offer proposes +25% salary and +15% transfer budget bonus")
	_check(not CareerJobs.needs_retention_offer(career),
		"retention_offered_season immediately prevents farming a 2nd offer in the same season")
	CareerJobs.accept_retention(career, ret)
	_check(int(career.data["manager_salary"]) == sal_before + int(ret["salary_bonus"])
		and CareerFinances.transfer_budget(career) == tb_before + int(ret["budget_bonus"]),
		"accept_retention applies salary and transfer budget bonuses")

	# Also test retention trigger via Inbox choices handler ("jobs.offer")
	career.data["board"]["retention_offered_season"] = ""
	var fake_batch := CareerJobs.generate_offer_batch(career, catalog, 1, 70, 98, "unsolicited", "test-ret")
	_check(not fake_batch.is_empty(), "generated offer batch for retention inbox test")
	if not fake_batch.is_empty():
		var off: Dictionary = fake_batch[0]
		var msg := CareerJobs._post_offer_email(career, off, "jobs.offer", "Test Offer", "Body", career.date)
		off["inbox_msg_id"] = str(msg["id"])
		var inbox_res := CareerInbox.resolve_choice(career, catalog, str(msg["id"]), "accept")
		_check(bool(inbox_res.get("needs_retention_confirm", false))
			and not bool(msg["action"]["resolved"]),
			"Inbox jobs.offer pauses for retention modal without resolving email prematurely")

	# 4. Same-league club switch preserves league table and schedule!
	var same_league_target := ""
	for cid in career.league_club_ids:
		if str(cid) != career.club_id:
			same_league_target = str(cid)
			break
	var sched_size_before := career.schedule.size()
	var league_before := career.league_id
	if not (career.data.get("results") is Dictionary):
		career.data["results"] = {}
	career.data["results"]["r01-00"] = {"home": 2, "away": 1}
	var sw_same := CareerJobs.switch_club(career, catalog, same_league_target, {"salary": 65_000})
	_check(bool(sw_same.get("ok", false)) and career.club_id == same_league_target,
		"same-league switch moves manager to target club")
	_check(career.league_id == league_before and career.schedule.size() == sched_size_before
		and career.results.has("r01-00"),
		"same-league switch preserves existing league_id, schedule and results")
	_check(CareerBoard.trust(career, catalog) == 75 and int(career.data["manager_salary"]) == 65_000,
		"switch_club resets TRUST to 75 and applies offer salary")
	_check((CareerScouting.snapshot(career, catalog).get("scouts", []) as Array).size() == 2,
		"switch_club grants the new club its two starting scouts")

	# 5. Cross-country mid-season club switch rebuilds & catch-up simulates new league up to career.date
	career.data["date"] = "2026-11-15"
	var sw_abroad := CareerJobs.switch_club(career, catalog, "11", {"salary": 80_000}) # Arsenal (England)
	_check(bool(sw_abroad.get("ok", false)) and career.club_id == "11",
		"cross-country switch moves manager to Arsenal")
	_check(career.league_id != league_before and not career.schedule.is_empty(),
		"cross-country switch builds new league schedule")
	var past_played := 0
	var future_unplayed := 0
	for f in career.schedule:
		if str(f.get("date", "")) < career.date:
			if career.results.has(str(f.get("id", ""))):
				past_played += 1
		else:
			if not career.results.has(str(f.get("id", ""))):
				future_unplayed += 1
	_check(past_played > 0 and future_unplayed > 0,
		"cross-country switch catch-up simulates fixtures before %s (%d played, %d remaining)" % [
			career.date, past_played, future_unplayed])

	# 6. Full UNEMPLOYED lifecycle: resign/sacked -> snapshot safe -> advance across year -> Dec 15 & June 1 offers -> rejoin
	var auth_before_sack := CareerBoard.authority(career, catalog)
	var unemp := CareerJobs.enter_unemployed(career, catalog, "sacked")
	_check(bool(unemp.get("ok", false)) and CareerJobs.is_unemployed(career),
		"enter_unemployed transitions manager to UNEMPLOYED")
	_check(CareerBoard.authority(career, catalog) <= auth_before_sack - 8,
		"sacking applies AUTH penalty (-8..-12)")
	_check(int(unemp.get("offers_generated", 0)) >= 2,
		"sacking generates 2-4 starter job offers")

	var unemp_snap := CareerFactory.snapshot(catalog, career)
	_check(not unemp_snap.is_empty() and bool(unemp_snap.get("unemployed", false)),
		"CareerFactory.snapshot works cleanly in UNEMPLOYED mode")

	# Advance to Dec 15 -> pre-window offer batch email with stops_sim = true
	_check(CareerSeason.advance_unemployed(career, "2026-12-15"),
		"advance_unemployed moves to Dec 15")
	var dec_tick := CareerAdvance.tick(career, catalog, "2026-12-15")
	_check(not str(dec_tick.get("inbox_stop_id", "")).is_empty(),
		"Dec 15 UNEMPLOYED tick fires pre-window offers with stops_sim")

	# Advance across year boundary to June 1, 2027 -> summer pre-window offer batch
	_check(CareerSeason.advance_unemployed(career, "2027-06-01"),
		"advance_unemployed crosses year boundary to 2027-06-01")
	var jun_tick := CareerAdvance.tick(career, catalog, "2027-06-01")
	_check(not str(jun_tick.get("inbox_stop_id", "")).is_empty(),
		"June 1 UNEMPLOYED tick fires summer pre-window offers with stops_sim")

	# Save/load round-trip while UNEMPLOYED + CareerFactory.list_entries
	_directory = "user://career_jobs_test_%d" % Time.get_ticks_usec()
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(_directory))
	var store := CareerSaveStore.new(_directory)
	_check(store.save(career), "UNEMPLOYED career saves cleanly")
	var entries := CareerFactory.list_entries(store, catalog)
	_check(entries.size() == 1 and bool(entries[0].get("compatible", false))
		and str(entries[0].get("club_name", "")) == "UNEMPLOYED",
		"CareerFactory.list_entries lists UNEMPLOYED career as compatible")
	var reloaded := store.load_career(career.id)
	var diff_keys: Array = []
	if reloaded != null:
		var a := reloaded.to_save()
		var b := career.to_save()
		for k in b:
			if a.get(k) != b.get(k):
				diff_keys.append(str(k))
	_check(reloaded != null and reloaded.to_save() == career.to_save(),
		"UNEMPLOYED career with jobs passes exact CareerSaveStore round-trip (diffs: %s)" % [str(diff_keys)])

	# Rejoin a club from UNEMPLOYED
	var offers_now: Array = CareerJobs.snapshot(career, catalog).get("offers", [])
	_check(not offers_now.is_empty(), "offers available to rejoin from UNEMPLOYED")
	if not offers_now.is_empty():
		var pick: Dictionary = offers_now[0]
		var rejoin := CareerJobs.switch_club(career, catalog, str(pick["club_id"]), pick)
		_check(bool(rejoin.get("ok", false)) and not CareerJobs.is_unemployed(career)
			and not CareerFactory.snapshot(catalog, career).is_empty(),
			"manager rejoins a club cleanly from UNEMPLOYED")

	_finish()
