extends SceneTree
# Headless unit and integration test for CareerInbox (Stage 1).
# Run: godot --headless --path . -s res://tests/check_career_inbox.gd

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
	CareerInbox.clear_handlers()
	_cleanup()
	CareerSaveStore.root_override = ""
	print("== check_career_inbox: ", "PASS" if failures.is_empty() else "FAIL",
		" (", failures.size(), " failures) ==")
	quit(0 if failures.is_empty() else 1)


func _run() -> void:
	_directory = "user://career_inbox_test_%d" % Time.get_ticks_usec()
	CareerSaveStore.root_override = _directory
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(_directory))

	var catalog := TeamCatalog.new()
	_check(catalog.load_data_root(), "catalog opens the database: " + catalog.error)
	if not catalog.is_loaded():
		_finish()
		return

	var career := CareerFactory.create(catalog, 131, "Inbox Manager", 189, 77)
	_check(career != null, "career is created")
	if career == null:
		_finish()
		return

	# 1. Read-only helpers never mutate a save without the "inbox" key.
	var before_json := JSON.stringify(career.to_save())
	var counts0 := CareerInbox.unread_counts(career)
	var latest0 := CareerInbox.latest_preview(career)
	var list0 := CareerInbox.list_messages(career, CareerInbox.TAB_EMAIL)
	_check(int(counts0.get("total", -1)) == 0 and latest0.is_empty() and list0.is_empty(),
		"empty career reports zero unread and empty inbox")
	_check(not career.data.has("inbox") and JSON.stringify(career.to_save()) == before_json,
		"read-only inbox methods do not mutate career.data")

	# 2. post, monotonic IDs, dedup via emitted_keys (even after delete), sorting, archive, delete.
	var m1 := CareerInbox.post(career, {
		"date": "2026-07-07",
		"sender": "Chief Executive",
		"subject": "First",
		"body": "Body 1",
		"source_key": "test:first",
	})
	var m2 := CareerInbox.post(career, {
		"date": "2026-07-08",
		"sender": "Assistant Manager",
		"subject": "Second",
		"body": "Body 2",
		"source_key": "test:second",
		"stops_sim": true,
	})
	var m3 := CareerInbox.post(career, {
		"date": "2026-07-08",
		"sender": "Player",
		"tab": CareerInbox.TAB_PLAYER_CHAT,
		"subject": "Chat 1",
		"body": "Boss, I want to play",
	})
	_check(str(m1.get("id", "")) == "msg-1" and str(m2.get("id", "")) == "msg-2"
		and str(m3.get("id", "")) == "msg-3",
		"posted messages get monotonic msg-N IDs")
	var dup := CareerInbox.post(career, {
		"date": "2026-07-09",
		"subject": "Duplicate",
		"source_key": "test:first",
	})
	_check(dup.is_empty(), "duplicate source_key is ignored")

	var emails := CareerInbox.list_messages(career, CareerInbox.TAB_EMAIL)
	_check(emails.size() == 2 and str(emails[0].get("id", "")) == "msg-2"
		and str(emails[1].get("id", "")) == "msg-1",
		"messages sort newest first by date DESC then id DESC")
	_check(CareerInbox.unread_counts(career) == {"email": 2, "player_chat": 1, "total": 3},
		"unread counts track email and player_chat separately")
	_check(str(CareerInbox.latest_preview(career).get("id", "")) == "msg-3",
		"latest_preview returns newest unread message across tabs")

	_check(CareerInbox.mark_read(career, "msg-2"), "mark_read marks unread message")
	_check(not CareerInbox.mark_read(career, "msg-2"), "mark_read returns false if already read")
	var arch := CareerInbox.archive(career, "msg-1")
	_check(bool(arch.get("ok", false)), "archive moves email to ARCHIVE")
	_check(CareerInbox.list_messages(career, CareerInbox.TAB_ARCHIVE).size() == 1
		and CareerInbox.list_messages(career, CareerInbox.TAB_EMAIL).size() == 1,
		"archived message appears only in ARCHIVE tab")
	var del1 := CareerInbox.delete(career, "msg-1")
	_check(bool(del1.get("ok", false)), "delete removes archived message")
	var dup_after_del := CareerInbox.post(career, {
		"date": "2026-07-10",
		"subject": "Re-sent after delete",
		"source_key": "test:first",
	})
	_check(dup_after_del.is_empty(),
		"emitted_keys blocks re-posting a deleted source_key in the same season")

	# 3. Choices: registration, validation, disabled rejection, delete block, resolve, resolve_external, expiry.
	var handled_log: Array = []
	CareerInbox.register_handler("test.decision",
		func(_c: Career, _cat: TeamCatalog, payload: Dictionary, opt: String) -> Dictionary:
			handled_log.append(opt)
			if opt == "fail":
				return {"ok": false, "error": "boom", "note": ""}
			if opt == "__expired__":
				return {"ok": true, "error": "", "note": "Timed out"}
			return {"ok": true, "error": "", "note": "Done %s" % str(payload.get("tag", ""))},
		func(_c: Career, _cat: TeamCatalog, _payload: Dictionary, options: Array) -> Array:
			var out: Array = []
			for o in options:
				var copy: Dictionary = (o as Dictionary).duplicate()
				if str(copy.get("id", "")) == "blocked":
					copy["enabled"] = false
					copy["reason"] = "INSUFFICIENT BUDGET"
				out.append(copy)
			return out
	)

	var mc := CareerInbox.post(career, {
		"tab": CareerInbox.TAB_PLAYER_CHAT,
		"date": "2026-07-10",
		"sender": "Youth Star",
		"subject": "Promote me",
		"body": "Give me a chance",
		"stops_sim": true,
		"action": {
			"kind": "choices",
			"handler": "test.decision",
			"payload": {"tag": "ok"},
			"options": [
				{"id": "blocked", "label": "BLOCKED", "enabled": true, "reason": ""},
				{"id": "fail", "label": "FAIL", "enabled": true, "reason": ""},
				{"id": "accept", "label": "ACCEPT", "enabled": true, "reason": ""},
			],
		},
	})
	var mc_id := str(mc.get("id", ""))
	_check(str(mc.get("action", {}).get("expires_at", "")) == "2026-07-24",
		"choices defaults expires_at to +14 days")
	_check(not bool(CareerInbox.delete(career, mc_id).get("ok", true)),
		"unresolved choices message cannot be deleted")
	var refreshed := CareerInbox.refresh_options(career, catalog, mc)
	_check(not bool((refreshed[0] as Dictionary).get("enabled", true))
		and str((refreshed[0] as Dictionary).get("reason", "")) == "INSUFFICIENT BUDGET",
		"refresh_options applies live validator")
	var res_blocked := CareerInbox.resolve_choice(career, catalog, mc_id, "blocked")
	_check(not bool(res_blocked.get("ok", true))
		and str(res_blocked.get("error", "")) == "INSUFFICIENT BUDGET",
		"disabled choice is rejected with validator reason")
	var res_fail := CareerInbox.resolve_choice(career, catalog, mc_id, "fail")
	_check(not bool(res_fail.get("ok", true)) and CareerInbox.has_unresolved_choice(mc),
		"handler error keeps choice unresolved")
	var res_ok := CareerInbox.resolve_choice(career, catalog, mc_id, "accept")
	_check(bool(res_ok.get("ok", false)) and not CareerInbox.has_unresolved_choice(mc)
		and str(mc["action"]["chosen_id"]) == "accept"
		and str(mc["action"]["resolution_note"]) == "Done ok",
		"successful choice marks resolved and records note")
	_check(bool(CareerInbox.delete(career, mc_id).get("ok", false)),
		"resolved choices message can be deleted")

	var m_ext := CareerInbox.post(career, {
		"tab": CareerInbox.TAB_PLAYER_CHAT,
		"date": "2026-07-10",
		"subject": "External resolve",
		"action": {
			"kind": "choices",
			"handler": "test.decision",
			"options": [{"id": "a", "label": "A"}],
		},
	})
	_check(CareerInbox.resolve_external(career, str(m_ext["id"]), "promoted", "PROMOTED", "Manual"),
		"resolve_external marks open choice resolved")
	_check(not CareerInbox.has_unresolved_choice(m_ext),
		"externally resolved choice is no longer unresolved")

	var m_exp := CareerInbox.post(career, {
		"tab": CareerInbox.TAB_PLAYER_CHAT,
		"date": "2026-07-10",
		"subject": "Will expire",
		"action": {
			"kind": "choices",
			"handler": "test.decision",
			"options": [{"id": "a", "label": "A"}],
		},
	})
	_check(CareerInbox.process_due(career, catalog, "2026-07-23").is_empty(),
		"choices does not expire before expires_at")
	var exp := CareerInbox.process_due(career, catalog, "2026-07-24")
	_check(exp.size() == 1 and str(m_exp["action"]["chosen_id"]) == "__expired__"
		and str(m_exp["action"]["resolution_note"]) == "Timed out",
		"choices auto-expires on expires_at with __expired__")

	# 4. Limits: MAX_ACTIVE (100) never evicts unresolved choices; MAX_ARCHIVE (200).
	var pinned := CareerInbox.post(career, {
		"tab": CareerInbox.TAB_PLAYER_CHAT,
		"date": "2026-07-01",
		"subject": "Pinned choice",
		"action": {
			"kind": "choices",
			"handler": "test.decision",
			"options": [{"id": "a", "label": "A"}],
		},
	})
	var pinned_id := str(pinned["id"])
	for i in range(115):
		var m := CareerInbox.post(career, {
			"date": "2026-07-11",
			"subject": "Bulk %d" % i,
			"read": i < 50,
		})
	var active_count := CareerInbox.list_messages(career, CareerInbox.TAB_EMAIL).size() \
		+ CareerInbox.list_messages(career, CareerInbox.TAB_PLAYER_CHAT).size()
	_check(active_count == CareerInbox.MAX_ACTIVE,
		"active inbox caps at MAX_ACTIVE (100), got %d" % active_count)
	_check(not CareerInbox.get_message(career, pinned_id).is_empty(),
		"oldest unresolved choices message is never evicted by active cap")

	for i in range(205):
		var ma := CareerInbox.post(career, {"date": "2026-07-12", "subject": "Arch %d" % i})
		CareerInbox.archive(career, str(ma["id"]))
	_check(CareerInbox.list_messages(career, CareerInbox.TAB_ARCHIVE).size() == CareerInbox.MAX_ARCHIVE,
		"archive caps at MAX_ARCHIVE (200)")

	# 5. CareerSaveStore round-trip preserves inbox cleanly (including int next_id).
	var store := CareerSaveStore.new(_directory)
	_check(store.save(career), "career with inbox saves")
	var loaded := store.load_career(career.id)
	_check(loaded != null, "career with inbox loads: " + store.last_error)
	if loaded != null:
		_check(typeof(loaded.data["inbox"]["next_id"]) == TYPE_INT,
			"from_save normalizes inbox.next_id to int")
		_check(JSON.stringify(loaded.to_save()) == JSON.stringify(career.to_save()),
			"save/load round-trip preserves inbox identically")

	# 6. Event ingestion + CareerAdvance.tick + scouting.found ignored + expiring contracts.
	var c2 := CareerFactory.create(catalog, 131, "Events Manager", 189, 88)
	var first_pid := str(c2.player_ids[0])
	var ingested := CareerInbox.ingest_events(c2, catalog, [
		{
			"type": "transfer.received",
			"offer_id": "inc-1",
			"player_id": first_pid,
			"club_id": "11",
			"club_name": "Club 11",
			"kind": "transfer",
			"amount": 5000000,
		},
		{
			"type": "scouting.found",
			"player_id": "999",
			"scout_id": "s1",
		},
		{
			"type": "scouting.report.ready",
			"player_id": first_pid,
			"scout_id": "s1",
		},
	], "2026-07-10")
	_check(ingested.size() == 2,
		"ingest_events creates emails for transfer.received & scouting.report.ready and ignores scouting.found")
	_check(bool((ingested[0] as Dictionary).get("stops_sim", false))
		and str((ingested[0] as Dictionary).get("sender_club_id", "")) == "11",
		"transfer.received sets stops_sim=true and sender_club_id")
	_check(not bool((ingested[1] as Dictionary).get("stops_sim", true)),
		"scouting.report.ready sets stops_sim=false")

	# Outgoing offer response includes seller club_id and triggers inbox_stop_id in CareerAdvance.tick.
	var target_pid := ""
	for p in catalog.career_squad(11):
		var pid := str((p as Dictionary).get("id", ""))
		if not c2.player_ids.has(pid):
			target_pid = pid
			break
	if not target_pid.is_empty():
		var sent := CareerTransferOffers.submit(c2, catalog, target_pid, "transfer", 50000000)
		_check(bool(sent.get("ok", false)), "test outgoing offer submits")
		var due := str(sent.get("offer", {}).get("due", ""))
		var tick := CareerAdvance.tick(c2, catalog, due)
		_check(not str(tick.get("inbox_stop_id", "")).is_empty() and bool(tick.get("changed", false)),
			"CareerAdvance.tick returns inbox_stop_id on outgoing offer response")
		var stop_msg := CareerInbox.get_message(c2, str(tick.get("inbox_stop_id", "")))
		_check(not str(stop_msg.get("sender_club_id", "")).is_empty(),
			"outgoing offer response email carries seller club_id")

	# Expiring contracts check: outside 186 days = 0, inside 186 days = emitted once per season.
	CareerSquad.ensure_finances(c2, CareerSquad.roster(catalog, c2, int(c2.club_id), false))
	c2.player_contracts[first_pid]["years"] = 1
	_check(CareerInbox.check_expiring_contracts(c2, catalog, "2026-09-01").is_empty(),
		"expiring contracts do not fire more than 186 days before season end")
	var exp_msgs := CareerInbox.check_expiring_contracts(c2, catalog, "2027-02-01")
	var found_first := false
	for em in exp_msgs:
		if str((em as Dictionary).get("sender_player_id", "")) == first_pid:
			found_first = true
	_check(found_first, "expiring contract email fires within 186 days of season end")
	_check(CareerInbox.check_expiring_contracts(c2, catalog, "2027-03-01").is_empty(),
		"expiring contract reminder does not repeat in the same season")

	# 7. Post-match injury and suspension events from CareerCondition.apply_match_outcome.
	var p0 := catalog.career_player(int(first_pid), false)
	var fake_slots: Array = []
	for idx in range(mini(11, c2.player_ids.size())):
		var pl := catalog.career_player(int(c2.player_ids[idx]), false)
		fake_slots.append({"position": "GK" if idx == 0 else "CM", "player": pl})
	var fake_setup := {
		"home": true,
		"home_lineup": {"slots": fake_slots, "bench": []},
		"away_lineup": {"slots": [], "bench": []},
	}
	var fake_match := {
		"score": {"home": 1, "away": 0},
		"events": [
			{"team": "home", "type": "injury", "minute": 30, "player": p0,
				"injury_type": "Knee", "injury_until": "2026-09-01"},
			{"team": "home", "type": "red", "minute": 80, "player": p0},
		],
	}
	var outcome_events := CareerCondition.apply_match_outcome(
		c2, {"id": "f1", "date": "2026-08-15"}, fake_setup, fake_match, c2.league_id)
	_check(outcome_events.size() == 2,
		"apply_match_outcome returns injury and suspension events")
	var match_msgs := CareerInbox.ingest_events(c2, catalog, outcome_events, "2026-08-15")
	_check(match_msgs.size() == 2
		and not bool((match_msgs[0] as Dictionary).get("stops_sim", true))
		and not bool((match_msgs[1] as Dictionary).get("stops_sim", true)),
		"post-match injury/suspension create non-stopping emails")

	# 8. Season rollover clears messages and emitted_keys, preserving next_id.
	var next_before := int(c2.data["inbox"]["next_id"])
	CareerInbox.reset_season(c2)
	_check((c2.data["inbox"]["messages"] as Array).is_empty()
		and (c2.data["inbox"]["emitted_keys"] as Array).is_empty()
		and int(c2.data["inbox"]["next_id"]) == next_before,
		"reset_season clears messages and emitted_keys while preserving next_id")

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
