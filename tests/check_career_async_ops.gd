extends SceneTree
# Headless parity & multi-frame yield check for Ticket 08:
# CareerJobs.switch_club_async(), CareerInbox.resolve_choice_async(),
# CareerSeason.play_next_match_async(), CareerSeason.advance_to_async().
#
# Run: godot --headless --path . -s res://tests/check_career_async_ops.gd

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
	print("== check_career_async_ops: ", "PASS" if failures.is_empty() else "FAIL",
		" (", failures.size(), " failures) ==")
	quit(0 if failures.is_empty() else 1)


func _strengths_for_league(catalog: TeamCatalog, career: Career) -> Array:
	var clubs := catalog.all_teams_for_league(career.league_id)
	var cids: Array = []
	for c in clubs:
		cids.append(str((c as Dictionary).get("id", "")))
	var rosters := CareerSquad.rosters_batch(catalog, career, cids, false)
	var strengths := {}
	for cid in cids:
		strengths[cid] = CareerSeason.squad_strength(rosters.get(cid, []))
	return [clubs, strengths]


func _find_heavy_matchday(career: Career) -> Dictionary:
	# Find a matchday where the user plays AND there are many AI fixtures on the same date
	# (e.g. UEFA UCL matchday or full league round), plus a date with many AI fixtures.
	var counts_by_date := {}
	var euro_dates := {}
	for f in career.schedule:
		var d := str((f as Dictionary).get("date", ""))
		counts_by_date[d] = int(counts_by_date.get(d, 0)) + 1
		var comp := str((f as Dictionary).get("competition", ""))
		if comp in CareerEurope.COMPETITIONS:
			euro_dates[d] = true
	var user_euro_date := ""
	var best_ai_only_date := ""
	var best_ai_count := 0
	for f in career.schedule:
		var fd: Dictionary = f
		var d := str(fd.get("date", ""))
		var is_user := career.club_id in [str(fd.get("home", "")), str(fd.get("away", ""))]
		if is_user and euro_dates.has(d) and user_euro_date.is_empty():
			user_euro_date = d
	for d in counts_by_date:
		var has_user := false
		for f in career.schedule:
			if str((f as Dictionary).get("date", "")) == str(d) \
					and career.club_id in [str((f as Dictionary).get("home", "")), str((f as Dictionary).get("away", ""))]:
				has_user = true
				break
		if not has_user and euro_dates.has(d) and int(counts_by_date[d]) > best_ai_count:
			best_ai_count = int(counts_by_date[d])
			best_ai_only_date = str(d)
	return {
		"user_euro_date": user_euro_date,
		"ai_euro_date": best_ai_only_date,
		"counts_by_date": counts_by_date,
	}


func _run() -> void:
	var catalog := TeamCatalog.new()
	_check(catalog.load_data_root(), "catalog opens DB: " + catalog.error)
	if not catalog.is_loaded():
		_finish()
		return

	# 1. CareerJobs.switch_club_async() vs switch_club() — cross-country mid-season switch.
	var base_sw := CareerFactory.create(catalog, 131, "Async Nomad", 189, 31, "real", "static")
	_check(base_sw != null, "base career created for switch_club_async")
	base_sw.data["date"] = "2026-11-15"
	var sw_sync_c := Career.from_save(base_sw.to_save().duplicate(true))
	var sw_async_c := Career.from_save(base_sw.to_save().duplicate(true))
	var offer := {"salary": 85_000}

	var res_sync := CareerJobs.switch_club(sw_sync_c, catalog, "11", offer.duplicate(true))
	var f0 := Engine.get_process_frames()
	var res_async := await CareerJobs.switch_club_async(
		self, sw_async_c, catalog, "11", offer.duplicate(true), 2.0, true)
	var sw_yields := Engine.get_process_frames() - f0

	_check(bool(res_sync.get("ok", false)) and bool(res_async.get("ok", false)),
		"both switch_club and switch_club_async succeeded")
	_check(sw_yields >= 2,
		"switch_club_async yielded >= 2 frames (yields=%d)" % sw_yields)
	_check(JSON.stringify(res_async) == JSON.stringify(res_sync),
		"switch_club_async return dict matches switch_club bit-for-bit")
	_check(JSON.stringify(sw_async_c.to_save()) == JSON.stringify(sw_sync_c.to_save()),
		"switch_club_async career state matches switch_club bit-for-bit")

	# 2. CareerInbox.resolve_choice_async() vs resolve_choice():
	# 2a. jobs.offer accept (no retention)
	var base_inb := Career.from_save(base_sw.to_save().duplicate(true))
	base_inb.data["board"]["trust"] = 70
	var batch := CareerJobs.generate_offer_batch(base_inb, catalog, 1, 70, 98, "unsolicited", "async-test")
	_check(not batch.is_empty(), "generated offer batch for inbox resolve_choice_async test")
	if not batch.is_empty():
		var off: Dictionary = batch[0]
		var msg := CareerJobs._post_offer_email(base_inb, off, "jobs.offer", "Offer", "Join us", base_inb.date)
		off["inbox_msg_id"] = str(msg["id"])
		var msg_id := str(msg["id"])

		# 2a: accept (real club switch)
		var acc_sync_c := Career.from_save(base_inb.to_save().duplicate(true))
		var acc_async_c := Career.from_save(base_inb.to_save().duplicate(true))
		var acc_sync := CareerInbox.resolve_choice(acc_sync_c, catalog, msg_id, "accept")
		var acc_f0 := Engine.get_process_frames()
		var acc_async := await CareerInbox.resolve_choice_async(
			self, acc_async_c, catalog, msg_id, "accept", 2.0, true)
		var acc_yields := Engine.get_process_frames() - acc_f0
		_check(bool(acc_sync.get("ok", false)) and bool(acc_async.get("ok", false)),
			"resolve_choice_async(accept) succeeded (yields=%d)" % acc_yields)
		_check(JSON.stringify(acc_async) == JSON.stringify(acc_sync),
			"resolve_choice_async(accept) result matches sync bit-for-bit")
		_check(JSON.stringify(acc_async_c.to_save()) == JSON.stringify(acc_sync_c.to_save()),
			"resolve_choice_async(accept) career matches sync bit-for-bit")

		# 2b: decline (instant, no switch)
		var dec_sync_c := Career.from_save(base_inb.to_save().duplicate(true))
		var dec_async_c := Career.from_save(base_inb.to_save().duplicate(true))
		var dec_sync := CareerInbox.resolve_choice(dec_sync_c, catalog, msg_id, "decline")
		var dec_async := await CareerInbox.resolve_choice_async(
			self, dec_async_c, catalog, msg_id, "decline", 2.0, true)
		_check(JSON.stringify(dec_async) == JSON.stringify(dec_sync),
			"resolve_choice_async(decline) result matches sync bit-for-bit")
		_check(JSON.stringify(dec_async_c.to_save()) == JSON.stringify(dec_sync_c.to_save()),
			"resolve_choice_async(decline) career matches sync bit-for-bit")

		# 2c: retention gate (trust >= 85 -> needs_retention_confirm)
		var ret_base := Career.from_save(base_inb.to_save().duplicate(true))
		ret_base.data["board"]["trust"] = 90
		ret_base.data["board"]["retention_offered_season"] = ""
		var ret_sync_c := Career.from_save(ret_base.to_save().duplicate(true))
		var ret_async_c := Career.from_save(ret_base.to_save().duplicate(true))
		var ret_sync := CareerInbox.resolve_choice(ret_sync_c, catalog, msg_id, "accept")
		var ret_async := await CareerInbox.resolve_choice_async(
			self, ret_async_c, catalog, msg_id, "accept", 2.0, true)
		_check(bool(ret_async.get("needs_retention_confirm", false)),
			"resolve_choice_async respects needs_retention_offer gate")
		_check(JSON.stringify(ret_async) == JSON.stringify(ret_sync),
			"resolve_choice_async(retention) result matches sync bit-for-bit")
		_check(JSON.stringify(ret_async_c.to_save()) == JSON.stringify(ret_sync_c.to_save()),
			"resolve_choice_async(retention) career matches sync bit-for-bit")

	# 3. CareerSeason.advance_to_async() & play_next_match_async() on a UEFA matchday.
	var base_md := CareerFactory.create(catalog, 131, "Euro Coach", 189, 42, "real", "static")
	var pair := _strengths_for_league(catalog, base_md)
	var clubs: Array = pair[0]
	var strengths: Dictionary = pair[1]
	var info := _find_heavy_matchday(base_md)
	var target_euro_date := str(info.get("user_euro_date", ""))
	_check(not target_euro_date.is_empty(),
		"located a UEFA matchday for FC Barcelona (%s)" % target_euro_date)

	# Advance up to the match just before target_euro_date so the next fixture IS the UEFA matchday.
	if not target_euro_date.is_empty():
		for _guard in range(30):
			var nf := CareerSeason.next_fixture(base_md)
			if nf.is_empty() or str(nf["date"]) >= target_euro_date:
				break
			CareerSeason.advance_to(base_md, str(nf["date"]), clubs, strengths, catalog)
			CareerSeason.play_next_match(base_md, clubs, strengths, catalog)

		# 3a. advance_to_async to target_euro_date (simulates all prior/same-day AI matches up to that date)
		var adv_sync_c := Career.from_save(base_md.to_save().duplicate(true))
		var adv_async_c := Career.from_save(base_md.to_save().duplicate(true))
		var ok_adv_sync := CareerSeason.advance_to(adv_sync_c, target_euro_date, clubs, strengths, catalog)
		var adv_f0 := Engine.get_process_frames()
		var ok_adv_async := await CareerSeason.advance_to_async(
			self, adv_async_c, target_euro_date, clubs, strengths, catalog, 0.5, true)
		var adv_yields := Engine.get_process_frames() - adv_f0
		_check(ok_adv_sync and ok_adv_async, "both advance_to and advance_to_async succeeded")
		_check(adv_yields >= 2,
			"advance_to_async yielded >= 2 frames on UEFA matchday (yields=%d)" % adv_yields)
		_check(JSON.stringify(adv_async_c.to_save()) == JSON.stringify(adv_sync_c.to_save()),
			"advance_to_async career matches advance_to bit-for-bit")

		# 3b. play_next_match_async on that UEFA matchday (already on target_euro_date;
		# simulates user fixture + remaining same-round fixtures such as Wed/Thu UCL ties).
		var pm_sync_c := Career.from_save(adv_sync_c.to_save().duplicate(true))
		var pm_async_c := Career.from_save(adv_sync_c.to_save().duplicate(true))
		var pm_sync := CareerSeason.play_next_match(pm_sync_c, clubs, strengths, catalog)
		var pm_f0 := Engine.get_process_frames()
		var pm_async := await CareerSeason.play_next_match_async(
			self, pm_async_c, clubs, strengths, catalog, 0.5, true)
		var pm_yields := Engine.get_process_frames() - pm_f0
		_check(not pm_sync.is_empty() and not pm_async.is_empty(),
			"both play_next_match and play_next_match_async produced results")
		_check(pm_yields >= 2,
			"play_next_match_async yielded >= 2 frames (yields=%d)" % pm_yields)
		_check(JSON.stringify(pm_async) == JSON.stringify(pm_sync),
			"play_next_match_async return dict matches play_next_match bit-for-bit")
		_check(JSON.stringify(pm_async_c.to_save()) == JSON.stringify(pm_sync_c.to_save()),
			"play_next_match_async career matches play_next_match bit-for-bit")

	var busy := root.get_node_or_null("UiBusy")
	_check(busy != null and not bool(busy.call("is_busy")),
		"UiBusy is idle after all async ops checks")

	catalog.close()
	_finish()
