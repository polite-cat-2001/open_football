class_name CareerAdvance
extends RefCounted
# The single dated tick the career hub runs after it moves the calendar:
# incoming AI offers, the AI-to-AI world market, the club's answers to our
# offers and contracts, contract completion, renewal talks, deferred departures
# and the scouts — in that order, once per day. Every sub-step keeps its own date
# marker, so running the tick twice for the same day adds nothing.


static func tick(career: Career, catalog: TeamCatalog, today := "") -> Dictionary:
	if career == null or catalog == null:
		return {"events": [], "changed": false, "inbox_stop_id": ""}
	var reference := str(today).substr(0, 10) if not str(today).is_empty() else career.date
	# The hub runs the tick every time it opens; a day that was already ticked
	# must cost nothing. Without this a career (or an older save, which has no
	# marker yet) pays for the whole world market on its first frame; the
	# prototype only advances on a new day.
	var marker := str(career.data.get("last_tick_date", "")).substr(0, 10)
	if marker.is_empty():
		marker = career.date
	if marker == reference:
		return {"events": [], "changed": false, "inbox_stop_id": ""}
	var before := _signature(career)
	var before_inbox_id := _next_inbox_id(career)
	var events: Array = []

	# The tick is the calendar step, so every sub-step sees the same day.
	career.data["date"] = reference
	if CareerJobs.is_unemployed(career):
		var previous_world_u := career.world_market_date
		events.append_array(CareerWorldMarket.process_days(career, catalog, previous_world_u,
			reference))
		events.append_array(CareerJobs.process_due(career, catalog, reference))
		CareerInbox.process_due(career, catalog, reference)
		var inbox_stop_u := _first_stop_since(career, before_inbox_id)
		_annotate_event_messages(events)
		career.data["last_tick_date"] = reference
		return {
			"events": events,
			"changed": before != _signature(career) or not events.is_empty(),
			"inbox_stop_id": inbox_stop_u,
		}
	CareerEurope.simulate_due(career, catalog, reference)
	CareerEurope.ensure_qualifying(career, catalog)
	CareerConfederation.ensure(career, catalog)

	var previous_incoming := career.incoming_market_date
	if previous_incoming.is_empty():
		previous_incoming = reference
	events.append_array(CareerIncomingOffers.process_days(career, catalog,
		previous_incoming, reference))

	var previous_world := career.world_market_date
	events.append_array(CareerWorldMarket.process_days(career, catalog, previous_world,
		reference))

	events.append_array(CareerTransferOffers.process_due(career, catalog, reference))
	events.append_array(CareerTransferContracts.process_due(career, catalog, reference))
	events.append_array(CareerTransferContracts.execute_pending(career, catalog, reference))
	events.append_array(CareerSquadActions.process_due(career, catalog, reference))
	events.append_array(CareerIncomingOffers.execute_pending_departures(career, catalog,
		reference))
	events.append_array(CareerScouting.process_days(career, catalog, previous_incoming,
		reference))
	events.append_array(CareerYouthScouting.process_due(career, catalog, reference))
	events.append_array(CareerYouthAcademy.process_due(career, catalog, reference))
	CareerYouthGrowth.process_due(career, reference)
	CareerFinances.process_due(career, catalog, reference)
	CareerBoard.process_due(career, catalog, reference)
	events.append_array(CareerJobs.process_due(career, catalog, reference))

	CareerInbox.ingest_events(career, catalog, events, reference)
	CareerInbox.check_expiring_contracts(career, catalog, reference)
	CareerInbox.process_due(career, catalog, reference)

	var inbox_stop_id := _first_stop_since(career, before_inbox_id)

	_annotate_event_messages(events)
	career.data["last_tick_date"] = reference
	return {
		"events": events,
		"changed": before != _signature(career) or not events.is_empty(),
		"inbox_stop_id": inbox_stop_id,
	}


static func _signature(career: Career) -> String:
	# Cheap change probe: sizes and the balance cover every list the tick grows.
	var inbox_total := 0
	var inbox_unread := 0
	var inbox_unresolved := 0
	var inbox_raw = career.data.get("inbox")
	if inbox_raw is Dictionary and inbox_raw.get("messages") is Array:
		var msgs: Array = inbox_raw["messages"]
		inbox_total = msgs.size()
		for item in msgs:
			if not (item is Dictionary):
				continue
			if not bool(item.get("read", false)):
				inbox_unread += 1
			if CareerInbox.has_unresolved_choice(item):
				inbox_unresolved += 1
	var ys = career.data.get("youth_scouting")
	var ys_sig := "0|0|0"
	if ys is Dictionary:
		ys_sig = "%d|%d|%s" % [
			(ys.get("reports", []) as Array).size() if ys.get("reports") is Array else 0,
			(ys.get("missions", {}) as Dictionary).size() if ys.get("missions") is Dictionary else 0,
			str(ys.get("pool_month", "")),
		]
	var ya = career.data.get("youth_academy")
	var ya_count := (ya.get("players", []) as Array).size() \
		if ya is Dictionary and ya.get("players") is Array else 0
	var gen = career.data.get("generated_players")
	var gen_count := 0
	var gen_ovr_sum := 0
	if gen is Dictionary:
		gen_count = (gen as Dictionary).size()
		for item in (gen as Dictionary).values():
			if item is Dictionary:
				gen_ovr_sum += int(roundf(float(item.get("overall", 0.0)) * 10.0))
	var fin = career.data.get("finances")
	var fin_sig := "0|0|0|0|0"
	if fin is Dictionary:
		fin_sig = "%d|%d|%d|%d|%d" % [
			int(fin.get("transfer_budget", 0)),
			int(fin.get("wage_budget", 0)),
			int(fin.get("revenue", 0)),
			int(fin.get("expenses", 0)),
			(fin.get("ledger", []) as Array).size() if fin.get("ledger") is Array else 0,
		]
	var bd = career.data.get("board")
	var bd_sig := "%d|%d" % [
		int((bd as Dictionary).get("trust", 0)) if bd is Dictionary else 0,
		int(career.data.get("manager_authority", 0)),
	]
	var jobs = career.data.get("jobs")
	var jobs_sig := "%s|%d|%d" % [
		str(bool(career.data.get("unemployed", false))),
		(jobs.get("offers", []) as Array).size() if jobs is Dictionary and jobs.get("offers") is Array else 0,
		(jobs.get("applications", []) as Array).size() if jobs is Dictionary and jobs.get("applications") is Array else 0,
	]
	return "%d|%d|%d|%d|%d|%d|%d|%d|%s|%d|%d|%d|%s|%d|%d|%d|%s|%s|%s" % [
		career.incoming_offers.size(),
		career.world_transfers.size(),
		career.transfer_offers.size(),
		career.transfer_contracts.size(),
		career.pending_transfers.size(),
		career.pending_departures.size(),
		career.negotiations.size(),
		career.player_ids.size(),
		str(career.balance),
		inbox_total,
		inbox_unread,
		inbox_unresolved,
		ys_sig,
		ya_count,
		gen_count,
		gen_ovr_sum,
		fin_sig,
		bd_sig,
		jobs_sig,
	]


static func _annotate_event_messages(events: Array) -> void:
	for event in events:
		if not (event is Dictionary):
			continue
		if str(event.get("message", "")).is_empty():
			event["message"] = _fallback_message(event)
		if str(event.get("message_key", "")).is_empty():
			_assign_event_message_key(event)


static func _assign_event_message_key(event: Dictionary) -> void:
	var kind := str(event.get("type", ""))
	var player_name := str(event.get("player_name", ""))
	if kind.begins_with("contract.negotiation."):
		var status := str(event.get("status", kind.trim_prefix("contract.negotiation.")))
		var mapped := CareerInbox._map_contract_message_key(
			str(event.get("message", "")), status)
		if not str(mapped.get("key", "")).is_empty():
			event["message_key"] = str(mapped["key"])
			event["message_params"] = (mapped.get("params", {}) as Dictionary).duplicate(true)
			return
	if kind == "scouting.report.ready" and not player_name.is_empty():
		event["message_key"] = "career.advance.scouting_report_ready"
		event["message_params"] = {"player": player_name}
		return
	if kind == "scouting.found" and not player_name.is_empty():
		event["message_key"] = "career.advance.scouting_found"
		event["message_params"] = {"player": player_name}
		return
	if not player_name.is_empty():
		event["message_key"] = "career.advance.event_with_player"
		event["message_params"] = {"type": kind, "player": player_name}
	else:
		event["message_key"] = "career.advance.event_generic"
		event["message_params"] = {"type": kind}


static func _fallback_message(event: Dictionary) -> String:
	var player_name := str(event.get("player_name", ""))
	if not player_name.is_empty():
		return "%s: %s" % [str(event.get("type", "")), player_name]
	return str(event.get("type", ""))


static func _next_inbox_id(career: Career) -> int:
	var raw = career.data.get("inbox")
	if raw is Dictionary:
		return maxi(1, int(raw.get("next_id", 1)))
	return 1


static func _first_stop_since(career: Career, min_id: int) -> String:
	var raw = career.data.get("inbox")
	if not (raw is Dictionary) or not (raw.get("messages") is Array):
		return ""
	for item in raw["messages"]:
		if not (item is Dictionary) or not bool(item.get("stops_sim", false)):
			continue
		if CareerInbox._id_number(str(item.get("id", ""))) >= min_id:
			return str(item.get("id", ""))
	return ""
