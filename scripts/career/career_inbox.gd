class_name CareerInbox
extends RefCounted
# Career Message Centre (Inbox): stores EMAIL / PLAYER CHAT / ARCHIVE messages
# in career.data["inbox"], supports navigate and interactive choices actions,
# deduplicates per season via emitted_keys, and maps career tick/match events
# into readable manager emails.

const MAX_ACTIVE := 100
const MAX_ARCHIVE := 200
const DEFAULT_CHOICE_DEADLINE_DAYS := 14
const EXPIRING_WINDOW_DAYS := 186

const TAB_EMAIL := "email"
const TAB_PLAYER_CHAT := "player_chat"
const TAB_ARCHIVE := "archive"

static var _handlers: Dictionary = {}
static var _validators: Dictionary = {}


# --- handler registration & dispatch ---------------------------------------

static func register_handler(name: String, fn: Callable,
		validator: Callable = Callable()) -> void:
	if name.is_empty():
		return
	if fn.is_valid():
		_handlers[name] = fn
	if validator.is_valid():
		_validators[name] = validator
	else:
		_validators.erase(name)


static func clear_handlers() -> void:
	_handlers.clear()
	_validators.clear()


static func _dispatch_handler(handler: String, career: Career, catalog: TeamCatalog,
		payload: Dictionary, option_id: String) -> Dictionary:
	if _handlers.has(handler):
		var fn: Callable = _handlers[handler]
		if fn.is_valid():
			var result = fn.call(career, catalog, payload, option_id)
			if result is Dictionary:
				return result
	if handler == "youth.ultimatum":
		return CareerYouthAcademy.handle_ultimatum(career, catalog, payload, option_id)
	if handler == "jobs.offer":
		return CareerJobs.handle_offer_choice(career, catalog, payload, option_id)
	return {"ok": false, "error": "action handler unavailable", "note": ""}


static func _dispatch_validator(handler: String, career: Career, catalog: TeamCatalog,
		payload: Dictionary, options: Array) -> Array:
	if _validators.has(handler):
		var fn: Callable = _validators[handler]
		if fn.is_valid():
			var result = fn.call(career, catalog, payload, options)
			if result is Array:
				return result
	if handler == "youth.ultimatum":
		return CareerYouthAcademy.validate_ultimatum(career, catalog, payload, options)
	if handler == "jobs.offer":
		return CareerJobs.validate_offer_choice(career, catalog, payload, options)
	return options


# --- non-mutating read helpers ---------------------------------------------

static func _inbox_readonly(career: Career) -> Dictionary:
	if career == null:
		return {}
	var raw = career.data.get("inbox")
	return raw if raw is Dictionary else {}


static func has_unresolved_choice(msg: Dictionary) -> bool:
	var action = msg.get("action")
	if not (action is Dictionary):
		return false
	return str(action.get("kind", "")) == "choices" and not bool(action.get("resolved", false))


static func is_important_active(msg: Dictionary) -> bool:
	if not bool(msg.get("stops_sim", false)):
		return false
	return not bool(msg.get("read", false)) or has_unresolved_choice(msg)


static func unread_counts(career: Career) -> Dictionary:
	var email := 0
	var player_chat := 0
	var inbox := _inbox_readonly(career)
	var messages = inbox.get("messages")
	if messages is Array:
		for item in messages:
			if not (item is Dictionary):
				continue
			if bool(item.get("archived", false)) or bool(item.get("read", false)):
				continue
			if str(item.get("tab", TAB_EMAIL)) == TAB_PLAYER_CHAT:
				player_chat += 1
			else:
				email += 1
	return {
		"email": email,
		"player_chat": player_chat,
		"total": email + player_chat,
	}


static func list_messages(career: Career, tab: String) -> Array:
	var inbox := _inbox_readonly(career)
	var messages = inbox.get("messages")
	if not (messages is Array):
		return []
	var out: Array = []
	for item in messages:
		if not (item is Dictionary):
			continue
		var archived := bool(item.get("archived", false))
		if tab == TAB_ARCHIVE:
			if archived:
				out.append(item)
		else:
			if not archived and str(item.get("tab", TAB_EMAIL)) == tab:
				out.append(item)
	out.sort_custom(_sort_newest_first)
	return out


static func latest_preview(career: Career) -> Dictionary:
	var inbox := _inbox_readonly(career)
	var messages = inbox.get("messages")
	if not (messages is Array):
		return {}
	var active: Array = []
	var unread: Array = []
	for item in messages:
		if not (item is Dictionary) or bool(item.get("archived", false)):
			continue
		active.append(item)
		if not bool(item.get("read", false)):
			unread.append(item)
	var pool := unread if not unread.is_empty() else active
	if pool.is_empty():
		return {}
	pool.sort_custom(_sort_newest_first)
	return pool[0]


static func get_message(career: Career, msg_id: String) -> Dictionary:
	var inbox := _inbox_readonly(career)
	var messages = inbox.get("messages")
	if not (messages is Array):
		return {}
	for item in messages:
		if item is Dictionary and str(item.get("id", "")) == msg_id:
			return item
	return {}


static func refresh_options(career: Career, catalog: TeamCatalog,
		msg: Dictionary) -> Array:
	var action = msg.get("action")
	if not (action is Dictionary) or str(action.get("kind", "")) != "choices":
		return []
	var raw_options = action.get("options", [])
	var options: Array = []
	if raw_options is Array:
		for opt in raw_options:
			if opt is Dictionary:
				options.append({
					"id": str(opt.get("id", "")),
					"label": str(opt.get("label", "")),
					"enabled": bool(opt.get("enabled", true)),
					"reason": str(opt.get("reason", "")),
				})
	if bool(action.get("resolved", false)):
		return options
	var handler := str(action.get("handler", ""))
	var payload: Dictionary = action.get("payload", {}) \
		if action.get("payload") is Dictionary else {}
	return _dispatch_validator(handler, career, catalog, payload, options)


# --- mutations -------------------------------------------------------------

static func _ensure_inbox(career: Career) -> Dictionary:
	var raw = career.data.get("inbox")
	if not (raw is Dictionary):
		raw = {"next_id": 1, "emitted_keys": [], "messages": []}
		career.data["inbox"] = raw
	if not raw.has("next_id"):
		raw["next_id"] = 1
	else:
		raw["next_id"] = maxi(1, int(raw["next_id"]))
	if not (raw.get("emitted_keys") is Array):
		raw["emitted_keys"] = []
	if not (raw.get("messages") is Array):
		raw["messages"] = []
	return raw


static func post(career: Career, spec: Dictionary) -> Dictionary:
	if career == null:
		return {}
	var inbox := _ensure_inbox(career)
	var source_key := str(spec.get("source_key", ""))
	var emitted: Array = inbox["emitted_keys"]
	if not source_key.is_empty() and emitted.has(source_key):
		return {}

	var next_id := int(inbox.get("next_id", 1))
	inbox["next_id"] = next_id + 1
	if not source_key.is_empty():
		emitted.append(source_key)

	var msg_date := str(spec.get("date", career.date)).substr(0, 10)
	if msg_date.is_empty():
		msg_date = career.date
	var tab := TAB_PLAYER_CHAT if str(spec.get("tab", TAB_EMAIL)) == TAB_PLAYER_CHAT \
		else TAB_EMAIL
	var to_name := str(spec.get("to", ""))
	if to_name.is_empty():
		to_name = career.manager.name

	var action = _normalize_action(spec.get("action"), msg_date)
	var msg := {
		"id": "msg-%d" % next_id,
		"tab": tab,
		"archived": false,
		"date": msg_date,
		"sender": str(spec.get("sender", "Chief Executive")),
		"sender_kind": str(spec.get("sender_kind", "club")),
		"sender_club_id": str(spec.get("sender_club_id", "")),
		"sender_player_id": str(spec.get("sender_player_id", "")),
		"to": to_name,
		"subject": str(spec.get("subject", "")),
		"body": str(spec.get("body", "")),
		"category": str(spec.get("category", "")),
		"source_key": source_key,
		"read": bool(spec.get("read", false)),
		"stops_sim": bool(spec.get("stops_sim", false)),
		"action": action,
	}
	var messages: Array = inbox["messages"]
	messages.append(msg)
	_enforce_active_limit(messages)
	return msg


static func mark_read(career: Career, msg_id: String) -> bool:
	var msg := get_message(career, msg_id)
	if msg.is_empty():
		return false
	if bool(msg.get("read", false)):
		return false
	msg["read"] = true
	return true


static func archive(career: Career, msg_id: String) -> Dictionary:
	if career == null:
		return {"ok": false, "error": "career is missing"}
	var inbox := _inbox_readonly(career)
	var messages = inbox.get("messages")
	if not (messages is Array):
		return {"ok": false, "error": "message not found"}
	for item in messages:
		if item is Dictionary and str(item.get("id", "")) == msg_id:
			if bool(item.get("archived", false)):
				return {"ok": false, "error": "message is already archived"}
			item["archived"] = true
			item["read"] = true
			_enforce_archive_limit(messages)
			return {"ok": true, "error": ""}
	return {"ok": false, "error": "message not found"}


static func delete(career: Career, msg_id: String) -> Dictionary:
	if career == null:
		return {"ok": false, "error": "career is missing"}
	var inbox := _inbox_readonly(career)
	var messages = inbox.get("messages")
	if not (messages is Array):
		return {"ok": false, "error": "message not found"}
	for i in range((messages as Array).size()):
		var item = messages[i]
		if item is Dictionary and str(item.get("id", "")) == msg_id:
			if has_unresolved_choice(item):
				return {"ok": false, "error": "Resolve this decision before deleting."}
			(messages as Array).remove_at(i)
			return {"ok": true, "error": ""}
	return {"ok": false, "error": "message not found"}


static func resolve_choice(career: Career, catalog: TeamCatalog, msg_id: String,
		option_id: String) -> Dictionary:
	var msg := get_message(career, msg_id)
	if msg.is_empty():
		return {"ok": false, "error": "message not found", "note": ""}
	var action = msg.get("action")
	if not (action is Dictionary) or str(action.get("kind", "")) != "choices":
		return {"ok": false, "error": "message has no choices", "note": ""}
	if bool(action.get("resolved", false)):
		return {"ok": false, "error": "decision already made", "note": ""}

	var options := refresh_options(career, catalog, msg)
	var matched: Dictionary = {}
	for opt in options:
		if opt is Dictionary and str(opt.get("id", "")) == option_id:
			matched = opt
			break
	if matched.is_empty():
		return {"ok": false, "error": "invalid option", "note": ""}
	if not bool(matched.get("enabled", true)):
		var reason := str(matched.get("reason", ""))
		return {
			"ok": false,
			"error": reason if not reason.is_empty() else "option unavailable",
			"note": "",
		}

	var handler := str(action.get("handler", ""))
	var payload: Dictionary = action.get("payload", {}) \
		if action.get("payload") is Dictionary else {}
	var result := _dispatch_handler(handler, career, catalog, payload, option_id)
	if not bool(result.get("ok", false)):
		return {
			"ok": false,
			"error": str(result.get("error", "action failed")),
			"note": str(result.get("note", "")),
		}
	if bool(result.get("needs_retention_confirm", false)):
		return result
	action["resolved"] = true
	action["chosen_id"] = option_id
	action["chosen_label"] = str(matched.get("label", option_id))
	action["resolved_at"] = career.date
	action["resolution_note"] = str(result.get("note", ""))
	msg["read"] = true
	var out := {
		"ok": true,
		"error": "",
		"note": str(result.get("note", "")),
	}
	if bool(result.get("switched_club", false)):
		out["switched_club"] = true
		out["club_id"] = str(result.get("club_id", ""))
		out["club_name"] = str(result.get("club_name", ""))
	return out


static func resolve_choice_async(tree: SceneTree, career: Career, catalog: TeamCatalog,
		msg_id: String, option_id: String,
		budget_ms := 5.0, force_slice := false) -> Dictionary:
	if tree == null or budget_ms <= 0.0 \
			or (not force_slice and DisplayServer.get_name() == "headless"):
		return resolve_choice(career, catalog, msg_id, option_id)
	var msg := get_message(career, msg_id)
	if msg.is_empty():
		return {"ok": false, "error": "message not found", "note": ""}
	var action = msg.get("action")
	if not (action is Dictionary) or str(action.get("kind", "")) != "choices":
		return {"ok": false, "error": "message has no choices", "note": ""}
	if bool(action.get("resolved", false)):
		return {"ok": false, "error": "decision already made", "note": ""}

	var handler := str(action.get("handler", ""))
	if handler != "jobs.offer" or option_id != "accept" or _handlers.has(handler):
		return resolve_choice(career, catalog, msg_id, option_id)

	var options := refresh_options(career, catalog, msg)
	var matched: Dictionary = {}
	for opt in options:
		if opt is Dictionary and str(opt.get("id", "")) == option_id:
			matched = opt
			break
	if matched.is_empty():
		return {"ok": false, "error": "invalid option", "note": ""}
	if not bool(matched.get("enabled", true)):
		var reason := str(matched.get("reason", ""))
		return {
			"ok": false,
			"error": reason if not reason.is_empty() else "option unavailable",
			"note": "",
		}

	var payload: Dictionary = action.get("payload", {}) \
		if action.get("payload") is Dictionary else {}
	var oid := str(payload.get("offer_id", ""))
	var offer := CareerJobs.find_offer(career, oid)
	if offer.is_empty():
		return {"ok": false, "error": "offer expired", "note": ""}
	if CareerJobs.needs_retention_offer(career):
		return resolve_choice(career, catalog, msg_id, option_id)

	var result := await CareerJobs.switch_club_async(
		tree, career, catalog, str(offer.get("club_id", "")), offer, budget_ms, force_slice)
	if not bool(result.get("ok", false)):
		return {
			"ok": false,
			"error": str(result.get("error", "action failed")),
			"note": str(result.get("note", "")),
		}
	action["resolved"] = true
	action["chosen_id"] = option_id
	action["chosen_label"] = str(matched.get("label", option_id))
	action["resolved_at"] = career.date
	action["resolution_note"] = str(result.get("note", ""))
	msg["read"] = true
	var out := {
		"ok": true,
		"error": "",
		"note": str(result.get("note", "")),
	}
	if bool(result.get("switched_club", false)):
		out["switched_club"] = true
		out["club_id"] = str(result.get("club_id", ""))
		out["club_name"] = str(result.get("club_name", ""))
	return out


static func resolve_external(career: Career, msg_id: String, chosen_id: String,
		chosen_label: String, note := "") -> bool:
	var msg := get_message(career, msg_id)
	if msg.is_empty():
		return false
	var action = msg.get("action")
	if not (action is Dictionary) or str(action.get("kind", "")) != "choices":
		return false
	if bool(action.get("resolved", false)):
		return false
	action["resolved"] = true
	action["chosen_id"] = chosen_id
	action["chosen_label"] = chosen_label
	action["resolved_at"] = career.date
	action["resolution_note"] = note
	msg["read"] = true
	return true


static func process_due(career: Career, catalog: TeamCatalog,
		today := "") -> Array:
	if career == null:
		return []
	var inbox := _inbox_readonly(career)
	var messages = inbox.get("messages")
	if not (messages is Array):
		return []
	var reference := str(today).substr(0, 10) if not str(today).is_empty() else career.date
	var expired: Array = []
	for item in messages:
		if not (item is Dictionary) or not has_unresolved_choice(item):
			continue
		var action: Dictionary = item["action"]
		var expires_at := str(action.get("expires_at", ""))
		if expires_at.is_empty() or reference < expires_at:
			continue
		var handler := str(action.get("handler", ""))
		var payload: Dictionary = action.get("payload", {}) \
			if action.get("payload") is Dictionary else {}
		var res := _dispatch_handler(handler, career, catalog, payload, "__expired__")
		var note := str(res.get("note", ""))
		if note.is_empty():
			note = "EXPIRED"
		action["resolved"] = true
		action["chosen_id"] = "__expired__"
		action["chosen_label"] = "EXPIRED"
		action["resolved_at"] = reference
		action["resolution_note"] = note
		expired.append({
			"id": str(item.get("id", "")),
			"handler": handler,
			"note": note,
		})
	return expired


static func reset_season(career: Career) -> void:
	if career == null:
		return
	var raw = career.data.get("inbox")
	if not (raw is Dictionary):
		return
	var next_id := maxi(1, int(raw.get("next_id", 1)))
	raw["next_id"] = next_id
	raw["messages"] = []
	raw["emitted_keys"] = []


# --- event ingestion & expiring contracts ----------------------------------

static func ingest_events(career: Career, catalog: TeamCatalog, events: Array,
		today := "") -> Array:
	if career == null or events.is_empty():
		return []
	var reference := str(today).substr(0, 10) if not str(today).is_empty() else career.date
	var posted: Array = []
	for item in events:
		if not (item is Dictionary):
			continue
		var spec := _spec_from_event(career, catalog, item, reference)
		if spec.is_empty():
			continue
		var msg := post(career, spec)
		if not msg.is_empty():
			posted.append(msg)
	return posted


static func check_expiring_contracts(career: Career, catalog: TeamCatalog,
		today := "") -> Array:
	if career == null:
		return []
	var reference := str(today).substr(0, 10) if not str(today).is_empty() else career.date
	var season_end := CareerSeason.season_end(career)
	var days_left := CareerSearch.date_diff_days(reference, season_end)
	if days_left < 0 or days_left > EXPIRING_WINDOW_DAYS:
		return []
	var inbox_ro := _inbox_readonly(career)
	var emitted: Array = inbox_ro.get("emitted_keys", []) \
		if inbox_ro.get("emitted_keys") is Array else []
	var contracts := career.player_contracts
	var posted: Array = []
	for raw_id in career.player_ids:
		var player_id := str(raw_id)
		var contract = contracts.get(player_id)
		if not (contract is Dictionary):
			continue
		if int(contract.get("years", 0)) > 1:
			continue
		var key := "contract.expiring:%s:%s" % [career.season_start, player_id]
		if emitted.has(key):
			continue
		var player_name := _player_name(career, catalog, player_id)
		if player_name.is_empty():
			player_name = "Player #%s" % player_id
		var msg := post(career, {
			"tab": TAB_EMAIL,
			"date": reference,
			"sender": "Chief Executive",
			"sender_kind": "player",
			"sender_player_id": player_id,
			"subject": "Contract expiring: %s" % player_name,
			"body": "%s is in the final months of his contract.\n\nOpen the Squad Centre to open renewal talks before he can sign a pre-contract elsewhere." % player_name,
			"category": "contract.expiring",
			"source_key": key,
			"stops_sim": false,
			"action": _nav_action("GO TO SQUAD CENTRE", "squad", "centre", "", player_id),
		})
		if not msg.is_empty():
			posted.append(msg)
			emitted = _inbox_readonly(career).get("emitted_keys", [])
	return posted


static func _spec_from_event(career: Career, catalog: TeamCatalog, event: Dictionary,
		reference: String) -> Dictionary:
	var kind := str(event.get("type", ""))
	if kind.is_empty() or kind == "scouting.found":
		return {}

	var player_id := str(event.get("player_id", ""))
	var player_name := str(event.get("player_name", ""))
	if player_name.is_empty() and not player_id.is_empty():
		player_name = _player_name(career, catalog, player_id)
	if player_name.is_empty():
		player_name = "a player"

	var club_id := str(event.get("club_id", ""))
	var club_name := str(event.get("club_name", ""))
	if club_name.is_empty() and not club_id.is_empty():
		club_name = _club_name(catalog, club_id)

	var offer_id := str(event.get("offer_id", ""))
	var status := str(event.get("status", ""))
	var detail_msg := str(event.get("message", ""))

	if kind == "transfer.received":
		var deal_kind := "loan" if str(event.get("kind", "transfer")) == "loan" else "transfer"
		var amount := int(event.get("amount", 0))
		var from_label := club_name if not club_name.is_empty() else "Another club"
		var body := "%s have submitted a %s offer for %s." % [from_label, deal_kind, player_name]
		if amount > 0:
			body += "\n\nProposed fee: %s." % _format_money(amount)
		body += "\n\nReview and respond in the Transfer Centre."
		return {
			"tab": TAB_EMAIL,
			"date": reference,
			"sender": "Chief Executive",
			"sender_kind": "other_club",
			"sender_club_id": club_id,
			"subject": "%s offer for %s" % [deal_kind.capitalize(), player_name],
			"body": body,
			"category": kind,
			"source_key": "transfer.received:%s" % offer_id,
			"stops_sim": true,
			"action": _nav_action("GO TO TRANSFER CENTRE", "transfers", "centre",
				"received", player_id),
		}

	if kind.begins_with("transfer.incoming."):
		if status.is_empty():
			status = kind.trim_prefix("transfer.incoming.")
		var from_label := club_name if not club_name.is_empty() else "The buying club"
		var subj := ""
		match status:
			"accepted":
				subj = "Transfer agreed: %s" % player_name
			"refused":
				subj = "Offer withdrawn: %s" % player_name
			"expired":
				subj = "Offer expired: %s" % player_name
			_:
				subj = "Incoming offer update: %s" % player_name
		var body := detail_msg if not detail_msg.is_empty() \
			else "%s updated their offer for %s (%s)." % [from_label, player_name, status]
		return {
			"tab": TAB_EMAIL,
			"date": reference,
			"sender": "Chief Executive",
			"sender_kind": "other_club",
			"sender_club_id": club_id,
			"subject": subj,
			"body": body,
			"category": kind,
			"source_key": "transfer.incoming:%s:%s:%s" % [offer_id, status, reference],
			"stops_sim": status == "accepted",
			"action": _nav_action("GO TO TRANSFER CENTRE", "transfers", "centre",
				"received", player_id),
		}

	if kind == "transfer.departure":
		var fee := int(event.get("fee", 0))
		var dest := club_name if not club_name.is_empty() else "his new club"
		var body := "%s has completed his departure to %s." % [player_name, dest]
		if fee > 0:
			body += "\n\nTransfer fee received: %s." % _format_money(fee)
		return {
			"tab": TAB_EMAIL,
			"date": reference,
			"sender": "Chief Executive",
			"sender_kind": "player",
			"sender_player_id": player_id,
			"subject": "Player departure: %s" % player_name,
			"body": body,
			"category": kind,
			"source_key": "transfer.departure:%s:%s" % [player_id, reference],
			"stops_sim": false,
			"action": _nav_action("GO TO SQUAD CENTRE", "squad", "centre", "", ""),
		}

	if kind.begins_with("transfer.offer."):
		if status.is_empty():
			status = kind.trim_prefix("transfer.offer.")
		var subj := ""
		match status:
			"accepted":
				subj = "Offer accepted: %s" % player_name
			"refused":
				subj = "Offer rejected: %s" % player_name
			"counter":
				subj = "Counter-offer received: %s" % player_name
			_:
				subj = "Transfer offer response: %s" % player_name
		var seller := club_name if not club_name.is_empty() else "The club"
		var body := detail_msg if not detail_msg.is_empty() \
			else "%s responded to your offer for %s." % [seller, player_name]
		if status == "accepted":
			body += "\n\nYou can now negotiate personal terms in the Transfer Centre."
		return {
			"tab": TAB_EMAIL,
			"date": reference,
			"sender": "Chief Executive",
			"sender_kind": "other_club",
			"sender_club_id": club_id,
			"subject": subj,
			"body": body,
			"category": kind,
			"source_key": "transfer.offer:%s:%s:%s" % [offer_id, status, reference],
			"stops_sim": true,
			"action": _nav_action("GO TO TRANSFER CENTRE", "transfers", "centre",
				"sent", player_id),
		}

	if kind.begins_with("transfer.contract."):
		if status.is_empty():
			status = kind.trim_prefix("transfer.contract.")
		var subj := ""
		match status:
			"accepted":
				subj = "Contract agreed: %s" % player_name
			"refused":
				subj = "Contract rejected: %s" % player_name
			"counter":
				subj = "Contract counter-offer: %s" % player_name
			_:
				subj = "Contract response: %s" % player_name
		var body := detail_msg if not detail_msg.is_empty() \
			else "%s responded to your contract proposal." % player_name
		if status == "accepted":
			body += "\n\nConfirm the signing in the Transfer Centre."
		return {
			"tab": TAB_EMAIL,
			"date": reference,
			"sender": "Chief Executive",
			"sender_kind": "player",
			"sender_player_id": player_id,
			"subject": subj,
			"body": body,
			"category": kind,
			"source_key": "transfer.contract:%s:%s:%s" % [player_id, status, reference],
			"stops_sim": true,
			"action": _nav_action("GO TO TRANSFER CENTRE", "transfers", "centre",
				"sent", player_id),
		}

	if kind == "transfer.completed":
		return {
			"tab": TAB_EMAIL,
			"date": reference,
			"sender": "Chief Executive",
			"sender_kind": "player",
			"sender_player_id": player_id,
			"subject": "New arrival: %s" % player_name,
			"body": "%s has officially joined the squad and is now available for selection." % player_name,
			"category": kind,
			"source_key": "transfer.completed:%s:%s" % [player_id, reference],
			"stops_sim": false,
			"action": _nav_action("GO TO SQUAD CENTRE", "squad", "centre", "", player_id),
		}

	if kind.begins_with("contract.negotiation."):
		if status.is_empty():
			status = kind.trim_prefix("contract.negotiation.")
		var subj := ""
		match status:
			"accepted":
				subj = "Renewal agreed: %s" % player_name
			"refused":
				subj = "Renewal rejected: %s" % player_name
			"counter":
				subj = "Renewal counter-offer: %s" % player_name
			_:
				subj = "Contract renewal update: %s" % player_name
		var body := detail_msg if not detail_msg.is_empty() \
			else "%s responded to your contract renewal offer." % player_name
		return {
			"tab": TAB_EMAIL,
			"date": reference,
			"sender": "Chief Executive",
			"sender_kind": "player",
			"sender_player_id": player_id,
			"subject": subj,
			"body": body,
			"category": kind,
			"source_key": "contract.neg:%s:%s:%s" % [player_id, status, reference],
			"stops_sim": true,
			"action": _nav_action("GO TO SQUAD CENTRE", "squad", "centre", "", player_id),
		}

	if kind == "scouting.report.ready":
		var scout_name := _scout_name(career, str(event.get("scout_id", "")))
		var sender := "Scout %s" % scout_name if not scout_name.is_empty() else "Scout"
		var body := detail_msg if not detail_msg.is_empty() \
			else "%s has completed the scouting report on %s." % [sender, player_name]
		return {
			"tab": TAB_EMAIL,
			"date": reference,
			"sender": sender,
			"sender_kind": "scout",
			"subject": "Scouting report ready: %s" % player_name,
			"body": body,
			"category": kind,
			"source_key": "scouting.report:%s:%s" % [player_id, reference],
			"stops_sim": false,
			"action": _nav_action("VIEW SCOUT REPORT", "transfers", "network",
				"reports", player_id),
		}

	if kind == "squad.injury":
		var detail := str(event.get("detail", ""))
		var until := str(event.get("until", ""))
		var body := "%s picked up an injury during the match." % player_name
		if not detail.is_empty() and not until.is_empty():
			body = "%s suffered a %s injury and is expected to be out until %s." % [
				player_name, detail.to_lower(), until,
			]
		elif not detail.is_empty():
			body = "%s suffered a %s injury." % [player_name, detail.to_lower()]
		return {
			"tab": TAB_EMAIL,
			"date": reference,
			"sender": "Medical Team",
			"sender_kind": "player",
			"sender_player_id": player_id,
			"subject": "Injury update: %s" % player_name,
			"body": body,
			"category": kind,
			"source_key": "squad.injury:%s:%s" % [player_id, reference],
			"stops_sim": false,
			"action": _nav_action("GO TO SQUAD CENTRE", "squad", "centre", "", player_id),
		}

	if kind == "squad.suspension":
		var detail := str(event.get("detail", ""))
		var body := "%s has received a match suspension." % player_name
		if detail == "red":
			body = "%s was sent off and will miss the next match through suspension." % player_name
		elif detail == "yellow":
			body = "%s reached the yellow card limit and will serve a one-match suspension." % player_name
		return {
			"tab": TAB_EMAIL,
			"date": reference,
			"sender": "Assistant Manager",
			"sender_kind": "player",
			"sender_player_id": player_id,
			"subject": "Suspension notice: %s" % player_name,
			"body": body,
			"category": kind,
			"source_key": "squad.suspension:%s:%s" % [player_id, reference],
			"stops_sim": false,
			"action": _nav_action("GO TO SQUAD CENTRE", "squad", "centre", "", player_id),
		}

	return {}


# --- helpers ---------------------------------------------------------------

static func _nav_action(label: String, tab: String, view: String, subtab := "",
		player_id := "", scout_id := "") -> Dictionary:
	return {
		"kind": "navigate",
		"label": label,
		"route": {
			"tab": tab,
			"view": view,
			"subtab": subtab,
			"player_id": player_id,
			"scout_id": scout_id,
		},
	}


static func _normalize_action(raw, msg_date: String):
	if not (raw is Dictionary):
		return null
	var kind := str(raw.get("kind", ""))
	if kind == "navigate":
		var route_raw = raw.get("route")
		var route: Dictionary = route_raw if route_raw is Dictionary else {}
		return {
			"kind": "navigate",
			"label": str(raw.get("label", "OPEN")),
			"route": {
				"tab": str(route.get("tab", "")),
				"view": str(route.get("view", "")),
				"subtab": str(route.get("subtab", "")),
				"player_id": str(route.get("player_id", "")),
				"scout_id": str(route.get("scout_id", "")),
			},
		}
	if kind == "choices":
		var expires_at := str(raw.get("expires_at", ""))
		if expires_at.is_empty():
			expires_at = CareerSearch.add_days(msg_date, DEFAULT_CHOICE_DEADLINE_DAYS)
		var options: Array = []
		if raw.get("options") is Array:
			for opt in raw["options"]:
				if opt is Dictionary:
					options.append({
						"id": str(opt.get("id", "")),
						"label": str(opt.get("label", "")),
						"enabled": bool(opt.get("enabled", true)),
						"reason": str(opt.get("reason", "")),
					})
		var payload_raw = raw.get("payload")
		return {
			"kind": "choices",
			"handler": str(raw.get("handler", "")),
			"payload": payload_raw.duplicate(true) if payload_raw is Dictionary else {},
			"expires_at": expires_at,
			"options": options,
			"resolved": bool(raw.get("resolved", false)),
			"chosen_id": str(raw.get("chosen_id", "")),
			"chosen_label": str(raw.get("chosen_label", "")),
			"resolved_at": str(raw.get("resolved_at", "")),
			"resolution_note": str(raw.get("resolution_note", "")),
		}
	return null


static func _enforce_active_limit(messages: Array) -> void:
	while _active_count(messages) > MAX_ACTIVE:
		var evict_idx := _oldest_evictable_active(messages, true)
		if evict_idx < 0:
			evict_idx = _oldest_evictable_active(messages, false)
		if evict_idx < 0:
			break
		messages.remove_at(evict_idx)


static func _active_count(messages: Array) -> int:
	var count := 0
	for item in messages:
		if item is Dictionary and not bool(item.get("archived", false)):
			count += 1
	return count


static func _oldest_evictable_active(messages: Array, require_read: bool) -> int:
	var best_idx := -1
	var best_msg: Dictionary = {}
	for i in range(messages.size()):
		var item = messages[i]
		if not (item is Dictionary) or bool(item.get("archived", false)):
			continue
		if has_unresolved_choice(item):
			continue
		if require_read and not bool(item.get("read", false)):
			continue
		if best_idx < 0 or _is_older(item, best_msg):
			best_idx = i
			best_msg = item
	return best_idx


static func _enforce_archive_limit(messages: Array) -> void:
	while _archive_count(messages) > MAX_ARCHIVE:
		var best_idx := -1
		var best_msg: Dictionary = {}
		for i in range(messages.size()):
			var item = messages[i]
			if not (item is Dictionary) or not bool(item.get("archived", false)):
				continue
			if has_unresolved_choice(item):
				continue
			if best_idx < 0 or _is_older(item, best_msg):
				best_idx = i
				best_msg = item
		if best_idx < 0:
			break
		messages.remove_at(best_idx)


static func _archive_count(messages: Array) -> int:
	var count := 0
	for item in messages:
		if item is Dictionary and bool(item.get("archived", false)):
			count += 1
	return count


static func _sort_newest_first(a: Dictionary, b: Dictionary) -> bool:
	var da := str(a.get("date", ""))
	var db := str(b.get("date", ""))
	if da != db:
		return da > db
	return _id_number(str(a.get("id", ""))) > _id_number(str(b.get("id", "")))


static func _is_older(a: Dictionary, b: Dictionary) -> bool:
	var da := str(a.get("date", ""))
	var db := str(b.get("date", ""))
	if da != db:
		return da < db
	return _id_number(str(a.get("id", ""))) < _id_number(str(b.get("id", "")))


static func _id_number(msg_id: String) -> int:
	var dash := msg_id.rfind("-")
	var suffix := msg_id.substr(dash + 1) if dash >= 0 else msg_id
	return int(suffix) if suffix.is_valid_int() else 0


static func _player_name(career: Career, catalog: TeamCatalog, player_id: String) -> String:
	if player_id.is_empty():
		return ""
	if career != null:
		var gen = career.data.get("generated_players")
		if gen is Dictionary and gen.has(player_id):
			var rec = gen[player_id]
			if rec is Dictionary:
				return str(rec.get("name", ""))
	if catalog != null and player_id.is_valid_int():
		return str(catalog.career_player(int(player_id), false).get("name", ""))
	return ""


static func _club_name(catalog: TeamCatalog, club_id: String) -> String:
	if catalog == null or not club_id.is_valid_int():
		return ""
	return str(catalog.career_club(int(club_id)).get("name", ""))


static func _scout_name(career: Career, scout_id: String) -> String:
	if career == null or scout_id.is_empty():
		return ""
	var scouts = career.data.get("scouts")
	if scouts is Array:
		for s in scouts:
			if s is Dictionary and str(s.get("id", "")) == scout_id:
				return str(s.get("name", ""))
	return ""


static func _format_money(amount: int) -> String:
	if amount >= 1_000_000_000:
		return "€%.1fB" % (float(amount) / 1_000_000_000.0)
	if amount >= 1_000_000:
		var m := float(amount) / 1_000_000.0
		return "€%.1fM" % m if absf(m - roundf(m)) >= 0.05 else "€%dM" % int(roundf(m))
	if amount >= 1_000:
		return "€%dK" % int(roundf(float(amount) / 1_000.0))
	return "€%d" % amount
