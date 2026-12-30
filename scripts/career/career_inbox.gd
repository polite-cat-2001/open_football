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
	return {
		"ok": false,
		"error": "action handler unavailable",
		"error_key": "career.inbox.err.handler_unavailable",
		"error_params": {},
		"note": "",
		"note_key": "",
		"note_params": {},
	}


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
					"label_key": str(opt.get("label_key", "")),
					"label_params": _params_copy(opt.get("label_params")),
					"enabled": bool(opt.get("enabled", true)),
					"reason": str(opt.get("reason", "")),
					"reason_key": str(opt.get("reason_key", "")),
					"reason_params": _params_copy(opt.get("reason_params")),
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

	var raw_sender := str(spec.get("sender", ""))
	var sender_key := str(spec.get("sender_key", ""))
	var sender_params := _params_copy(spec.get("sender_params"))
	var sender := raw_sender
	if raw_sender.is_empty():
		sender = "Chief Executive"
		if sender_key.is_empty():
			sender_key = "career.inbox.sender.ceo"

	var action = _normalize_action(spec.get("action"), msg_date)
	var msg := {
		"id": "msg-%d" % next_id,
		"tab": tab,
		"archived": false,
		"date": msg_date,
		"sender": sender,
		"sender_key": sender_key,
		"sender_params": sender_params,
		"sender_kind": str(spec.get("sender_kind", "club")),
		"sender_club_id": str(spec.get("sender_club_id", "")),
		"sender_player_id": str(spec.get("sender_player_id", "")),
		"to": to_name,
		"subject": str(spec.get("subject", "")),
		"subject_key": str(spec.get("subject_key", "")),
		"subject_params": _params_copy(spec.get("subject_params")),
		"body": str(spec.get("body", "")),
		"body_key": str(spec.get("body_key", "")),
		"body_params": _params_copy(spec.get("body_params")),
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
		return {"ok": false, "error": "career is missing",
			"error_key": "career.inbox.err.career_missing", "error_params": {}}
	var inbox := _inbox_readonly(career)
	var messages = inbox.get("messages")
	if not (messages is Array):
		return {"ok": false, "error": "message not found",
			"error_key": "career.inbox.err.not_found", "error_params": {}}
	for item in messages:
		if item is Dictionary and str(item.get("id", "")) == msg_id:
			if bool(item.get("archived", false)):
				return {"ok": false, "error": "message is already archived",
					"error_key": "career.inbox.err.already_archived", "error_params": {}}
			item["archived"] = true
			item["read"] = true
			_enforce_archive_limit(messages)
			return {"ok": true, "error": "", "error_key": "", "error_params": {}}
	return {"ok": false, "error": "message not found",
		"error_key": "career.inbox.err.not_found", "error_params": {}}


static func delete(career: Career, msg_id: String) -> Dictionary:
	if career == null:
		return {"ok": false, "error": "career is missing",
			"error_key": "career.inbox.err.career_missing", "error_params": {}}
	var inbox := _inbox_readonly(career)
	var messages = inbox.get("messages")
	if not (messages is Array):
		return {"ok": false, "error": "message not found",
			"error_key": "career.inbox.err.not_found", "error_params": {}}
	for i in range((messages as Array).size()):
		var item = messages[i]
		if item is Dictionary and str(item.get("id", "")) == msg_id:
			if has_unresolved_choice(item):
				return {"ok": false, "error": "Resolve this decision before deleting.",
					"error_key": "career.inbox.err.resolve_before_delete", "error_params": {}}
			(messages as Array).remove_at(i)
			return {"ok": true, "error": "", "error_key": "", "error_params": {}}
	return {"ok": false, "error": "message not found",
		"error_key": "career.inbox.err.not_found", "error_params": {}}


static func resolve_choice(career: Career, catalog: TeamCatalog, msg_id: String,
		option_id: String) -> Dictionary:
	var msg := get_message(career, msg_id)
	if msg.is_empty():
		return _choice_err("message not found", "career.inbox.err.not_found")
	var action = msg.get("action")
	if not (action is Dictionary) or str(action.get("kind", "")) != "choices":
		return _choice_err("message has no choices", "career.inbox.err.no_choices")
	if bool(action.get("resolved", false)):
		return _choice_err("decision already made", "career.inbox.err.already_made")

	var options := refresh_options(career, catalog, msg)
	var matched: Dictionary = {}
	for opt in options:
		if opt is Dictionary and str(opt.get("id", "")) == option_id:
			matched = opt
			break
	if matched.is_empty():
		return _choice_err("invalid option", "career.inbox.err.invalid_option")
	if not bool(matched.get("enabled", true)):
		var reason := str(matched.get("reason", ""))
		var reason_key := str(matched.get("reason_key", ""))
		var err_key := reason_key if not reason_key.is_empty() \
			else ("" if not reason.is_empty() else "career.inbox.err.option_unavailable")
		return _choice_err(
			reason if not reason.is_empty() else "option unavailable",
			err_key, _params_copy(matched.get("reason_params")))

	var handler := str(action.get("handler", ""))
	var payload: Dictionary = action.get("payload", {}) \
		if action.get("payload") is Dictionary else {}
	var result := _dispatch_handler(handler, career, catalog, payload, option_id)
	if not bool(result.get("ok", false)):
		var err_str := str(result.get("error", ""))
		var err_key := str(result.get("error_key", ""))
		if err_str.is_empty() and err_key.is_empty():
			err_str = "action failed"
			err_key = "career.inbox.err.action_failed"
		return {
			"ok": false,
			"error": err_str,
			"error_key": err_key,
			"error_params": _params_copy(result.get("error_params")),
			"note": str(result.get("note", "")),
			"note_key": str(result.get("note_key", "")),
			"note_params": _params_copy(result.get("note_params")),
		}
	if bool(result.get("needs_retention_confirm", false)):
		return result
	var note_str := str(result.get("note", ""))
	var note_key := str(result.get("note_key", ""))
	var note_params := _params_copy(result.get("note_params"))
	action["resolved"] = true
	action["chosen_id"] = option_id
	action["chosen_label"] = str(matched.get("label", option_id))
	action["chosen_label_key"] = str(matched.get("label_key", ""))
	action["chosen_label_params"] = _params_copy(matched.get("label_params"))
	action["resolved_at"] = career.date
	action["resolution_note"] = note_str
	action["resolution_note_key"] = note_key
	action["resolution_note_params"] = note_params
	msg["read"] = true
	var out := {
		"ok": true,
		"error": "",
		"error_key": "",
		"error_params": {},
		"note": note_str,
		"note_key": note_key,
		"note_params": note_params,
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
		return _choice_err("message not found", "career.inbox.err.not_found")
	var action = msg.get("action")
	if not (action is Dictionary) or str(action.get("kind", "")) != "choices":
		return _choice_err("message has no choices", "career.inbox.err.no_choices")
	if bool(action.get("resolved", false)):
		return _choice_err("decision already made", "career.inbox.err.already_made")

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
		return _choice_err("invalid option", "career.inbox.err.invalid_option")
	if not bool(matched.get("enabled", true)):
		var reason := str(matched.get("reason", ""))
		var reason_key := str(matched.get("reason_key", ""))
		var err_key := reason_key if not reason_key.is_empty() \
			else ("" if not reason.is_empty() else "career.inbox.err.option_unavailable")
		return _choice_err(
			reason if not reason.is_empty() else "option unavailable",
			err_key, _params_copy(matched.get("reason_params")))

	var payload: Dictionary = action.get("payload", {}) \
		if action.get("payload") is Dictionary else {}
	var oid := str(payload.get("offer_id", ""))
	var offer := CareerJobs.find_offer(career, oid)
	if offer.is_empty():
		return _choice_err("offer expired", "career.jobs.err.offer_expired")
	if CareerJobs.needs_retention_offer(career):
		return resolve_choice(career, catalog, msg_id, option_id)

	var result := await CareerJobs.switch_club_async(
		tree, career, catalog, str(offer.get("club_id", "")), offer, budget_ms, force_slice)
	if not bool(result.get("ok", false)):
		var err_str := str(result.get("error", ""))
		var err_key := str(result.get("error_key", ""))
		if err_str.is_empty() and err_key.is_empty():
			err_str = "action failed"
			err_key = "career.inbox.err.action_failed"
		return {
			"ok": false,
			"error": err_str,
			"error_key": err_key,
			"error_params": _params_copy(result.get("error_params")),
			"note": str(result.get("note", "")),
			"note_key": str(result.get("note_key", "")),
			"note_params": _params_copy(result.get("note_params")),
		}
	var note_str := str(result.get("note", ""))
	var note_key := str(result.get("note_key", ""))
	var note_params := _params_copy(result.get("note_params"))
	action["resolved"] = true
	action["chosen_id"] = option_id
	action["chosen_label"] = str(matched.get("label", option_id))
	action["chosen_label_key"] = str(matched.get("label_key", ""))
	action["chosen_label_params"] = _params_copy(matched.get("label_params"))
	action["resolved_at"] = career.date
	action["resolution_note"] = note_str
	action["resolution_note_key"] = note_key
	action["resolution_note_params"] = note_params
	msg["read"] = true
	var out := {
		"ok": true,
		"error": "",
		"error_key": "",
		"error_params": {},
		"note": note_str,
		"note_key": note_key,
		"note_params": note_params,
	}
	if bool(result.get("switched_club", false)):
		out["switched_club"] = true
		out["club_id"] = str(result.get("club_id", ""))
		out["club_name"] = str(result.get("club_name", ""))
	return out


static func resolve_external(career: Career, msg_id: String, chosen_id: String,
		chosen_label: String, note := "",
		chosen_label_key := "", chosen_label_params: Dictionary = {},
		note_key := "", note_params: Dictionary = {}) -> bool:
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
	action["chosen_label_key"] = chosen_label_key
	action["chosen_label_params"] = chosen_label_params.duplicate(true)
	action["resolved_at"] = career.date
	action["resolution_note"] = note
	action["resolution_note_key"] = note_key
	action["resolution_note_params"] = note_params.duplicate(true)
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
		var note_key := str(res.get("note_key", ""))
		if note_key.is_empty():
			note_key = "career.inbox.expired"
		var note_params := _params_copy(res.get("note_params"))
		if note.is_empty():
			note = "EXPIRED"
		action["resolved"] = true
		action["chosen_id"] = "__expired__"
		action["chosen_label"] = "EXPIRED"
		action["chosen_label_key"] = "career.inbox.expired"
		action["chosen_label_params"] = {}
		action["resolved_at"] = reference
		action["resolution_note"] = note
		action["resolution_note_key"] = note_key
		action["resolution_note_params"] = note_params
		expired.append({
			"id": str(item.get("id", "")),
			"handler": handler,
			"note": note,
			"note_key": note_key,
			"note_params": note_params,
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
		var player_param = player_name
		if player_name.is_empty():
			player_name = "Player #%s" % player_id
			player_param = {"_k": "career.inbox.fallback.player_id", "_p": {"id": player_id}}
		var msg := post(career, {
			"tab": TAB_EMAIL,
			"date": reference,
			"sender": "Chief Executive",
			"sender_key": "career.inbox.sender.ceo",
			"sender_kind": "player",
			"sender_player_id": player_id,
			"subject": "Contract expiring: %s" % player_name,
			"subject_key": "career.inbox.expiring.subject",
			"subject_params": {"player": player_param},
			"body": "%s is in the final months of his contract.\n\nOpen the Squad Centre to open renewal talks before he can sign a pre-contract elsewhere." % player_name,
			"body_key": "career.inbox.expiring.body",
			"body_params": {"player": player_param},
			"category": "contract.expiring",
			"source_key": key,
			"stops_sim": false,
			"action": _nav_action("GO TO SQUAD CENTRE", "squad", "centre", "", player_id, "",
				"career.inbox.action.squad_centre"),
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
	var player_param = player_name
	if player_name.is_empty():
		player_name = "a player"
		player_param = {"_k": "career.inbox.fallback.a_player"}

	var club_id := str(event.get("club_id", ""))
	var club_name := str(event.get("club_name", ""))
	if club_name.is_empty() and not club_id.is_empty():
		club_name = _club_name(catalog, club_id)

	var offer_id := str(event.get("offer_id", ""))
	var status := str(event.get("status", ""))
	var detail_msg := str(event.get("message", ""))
	var detail_key := str(event.get("message_key", ""))
	var detail_params := _params_copy(event.get("message_params"))

	if kind == "transfer.received":
		var deal_kind := "loan" if str(event.get("kind", "transfer")) == "loan" else "transfer"
		var amount := int(event.get("amount", 0))
		var from_label := club_name if not club_name.is_empty() else "Another club"
		var from_param = club_name if not club_name.is_empty() \
			else {"_k": "career.inbox.fallback.another_club"}
		var body := "%s have submitted a %s offer for %s." % [from_label, deal_kind, player_name]
		if amount > 0:
			body += "\n\nProposed fee: %s." % UiText.format_money(amount)
		body += "\n\nReview and respond in the Transfer Centre."
		var body_key := "career.inbox.transfer_received.body.%s%s" % [
			deal_kind, "_fee" if amount > 0 else "",
		]
		var body_params := {"club": from_param, "player": player_param}
		if amount > 0:
			body_params["fee"] = {"_money": amount}
		return {
			"tab": TAB_EMAIL,
			"date": reference,
			"sender": "Chief Executive",
			"sender_key": "career.inbox.sender.ceo",
			"sender_kind": "other_club",
			"sender_club_id": club_id,
			"subject": "%s offer for %s" % [deal_kind.capitalize(), player_name],
			"subject_key": "career.inbox.transfer_received.subject.%s" % deal_kind,
			"subject_params": {"player": player_param},
			"body": body,
			"body_key": body_key,
			"body_params": body_params,
			"category": kind,
			"source_key": "transfer.received:%s" % offer_id,
			"stops_sim": true,
			"action": _nav_action("GO TO TRANSFER CENTRE", "transfers", "centre",
				"received", player_id, "", "career.inbox.action.transfer_centre"),
		}

	if kind.begins_with("transfer.incoming."):
		if status.is_empty():
			status = kind.trim_prefix("transfer.incoming.")
		var from_label := club_name if not club_name.is_empty() else "The buying club"
		var from_param = club_name if not club_name.is_empty() \
			else {"_k": "career.inbox.fallback.buying_club"}
		var subj := ""
		var subj_key := "career.inbox.incoming.subject.other"
		match status:
			"accepted":
				subj = "Transfer agreed: %s" % player_name
				subj_key = "career.inbox.incoming.subject.accepted"
			"refused":
				subj = "Offer withdrawn: %s" % player_name
				subj_key = "career.inbox.incoming.subject.refused"
			"expired":
				subj = "Offer expired: %s" % player_name
				subj_key = "career.inbox.incoming.subject.expired"
			_:
				subj = "Incoming offer update: %s" % player_name
		var body := detail_msg if not detail_msg.is_empty() \
			else "%s updated their offer for %s (%s)." % [from_label, player_name, status]
		var body_key := detail_key
		var body_params := detail_params
		if body_key.is_empty() and detail_msg.is_empty():
			body_key = "career.inbox.incoming.body.fallback"
			body_params = {
				"club": from_param,
				"player": player_param,
				"status": {"_k": "career.transfers.status.%s" % status} \
					if CareerTransfers.OFFER_STATUS_LABELS.has(status) else status,
			}
		return {
			"tab": TAB_EMAIL,
			"date": reference,
			"sender": "Chief Executive",
			"sender_key": "career.inbox.sender.ceo",
			"sender_kind": "other_club",
			"sender_club_id": club_id,
			"subject": subj,
			"subject_key": subj_key,
			"subject_params": {"player": player_param},
			"body": body,
			"body_key": body_key,
			"body_params": body_params,
			"category": kind,
			"source_key": "transfer.incoming:%s:%s:%s" % [offer_id, status, reference],
			"stops_sim": status == "accepted",
			"action": _nav_action("GO TO TRANSFER CENTRE", "transfers", "centre",
				"received", player_id, "", "career.inbox.action.transfer_centre"),
		}

	if kind == "transfer.departure":
		var fee := int(event.get("fee", 0))
		var dest := club_name if not club_name.is_empty() else "his new club"
		var dest_param = club_name if not club_name.is_empty() \
			else {"_k": "career.inbox.fallback.new_club"}
		var body := "%s has completed his departure to %s." % [player_name, dest]
		if fee > 0:
			body += "\n\nTransfer fee received: %s." % UiText.format_money(fee)
		var body_key := "career.inbox.departure.body_fee" if fee > 0 \
			else "career.inbox.departure.body"
		var body_params := {"player": player_param, "club": dest_param}
		if fee > 0:
			body_params["fee"] = {"_money": fee}
		return {
			"tab": TAB_EMAIL,
			"date": reference,
			"sender": "Chief Executive",
			"sender_key": "career.inbox.sender.ceo",
			"sender_kind": "player",
			"sender_player_id": player_id,
			"subject": "Player departure: %s" % player_name,
			"subject_key": "career.inbox.departure.subject",
			"subject_params": {"player": player_param},
			"body": body,
			"body_key": body_key,
			"body_params": body_params,
			"category": kind,
			"source_key": "transfer.departure:%s:%s" % [player_id, reference],
			"stops_sim": false,
			"action": _nav_action("GO TO SQUAD CENTRE", "squad", "centre", "", "", "",
				"career.inbox.action.squad_centre"),
		}

	if kind.begins_with("transfer.offer."):
		if status.is_empty():
			status = kind.trim_prefix("transfer.offer.")
		var subj := ""
		var subj_key := "career.inbox.offer_resp.subject.other"
		match status:
			"accepted":
				subj = "Offer accepted: %s" % player_name
				subj_key = "career.inbox.offer_resp.subject.accepted"
			"refused":
				subj = "Offer rejected: %s" % player_name
				subj_key = "career.inbox.offer_resp.subject.refused"
			"counter":
				subj = "Counter-offer received: %s" % player_name
				subj_key = "career.inbox.offer_resp.subject.counter"
			_:
				subj = "Transfer offer response: %s" % player_name
		var seller := club_name if not club_name.is_empty() else "The club"
		var seller_param = club_name if not club_name.is_empty() \
			else {"_k": "career.inbox.fallback.the_club"}
		var body := detail_msg if not detail_msg.is_empty() \
			else "%s responded to your offer for %s." % [seller, player_name]
		if status == "accepted":
			body += "\n\nYou can now negotiate personal terms in the Transfer Centre."
		var body_key := ""
		var body_params := {}
		if not detail_key.is_empty():
			if status == "accepted":
				body_key = "career.inbox.offer_resp.body.accepted_detail"
				body_params = {"detail": {"_k": detail_key, "_p": detail_params}}
			else:
				body_key = detail_key
				body_params = detail_params
		elif detail_msg.is_empty():
			body_key = "career.inbox.offer_resp.body.fallback_accepted" if status == "accepted" \
				else "career.inbox.offer_resp.body.fallback"
			body_params = {"club": seller_param, "player": player_param}
		return {
			"tab": TAB_EMAIL,
			"date": reference,
			"sender": "Chief Executive",
			"sender_key": "career.inbox.sender.ceo",
			"sender_kind": "other_club",
			"sender_club_id": club_id,
			"subject": subj,
			"subject_key": subj_key,
			"subject_params": {"player": player_param},
			"body": body,
			"body_key": body_key,
			"body_params": body_params,
			"category": kind,
			"source_key": "transfer.offer:%s:%s:%s" % [offer_id, status, reference],
			"stops_sim": true,
			"action": _nav_action("GO TO TRANSFER CENTRE", "transfers", "centre",
				"sent", player_id, "", "career.inbox.action.transfer_centre"),
		}

	if kind.begins_with("transfer.contract."):
		if status.is_empty():
			status = kind.trim_prefix("transfer.contract.")
		var subj := ""
		var subj_key := "career.inbox.contract_resp.subject.other"
		match status:
			"accepted":
				subj = "Contract agreed: %s" % player_name
				subj_key = "career.inbox.contract_resp.subject.accepted"
			"refused":
				subj = "Contract rejected: %s" % player_name
				subj_key = "career.inbox.contract_resp.subject.refused"
			"counter":
				subj = "Contract counter-offer: %s" % player_name
				subj_key = "career.inbox.contract_resp.subject.counter"
			_:
				subj = "Contract response: %s" % player_name
		var body := detail_msg if not detail_msg.is_empty() \
			else "%s responded to your contract proposal." % player_name
		if status == "accepted":
			body += "\n\nConfirm the signing in the Transfer Centre."
		var body_key := ""
		var body_params := {}
		if not detail_key.is_empty():
			if status == "accepted":
				body_key = "career.inbox.contract_resp.body.accepted_detail"
				body_params = {"detail": {"_k": detail_key, "_p": detail_params}}
			else:
				body_key = detail_key
				body_params = detail_params
		elif detail_msg.is_empty():
			body_key = "career.inbox.contract_resp.body.fallback_accepted" if status == "accepted" \
				else "career.inbox.contract_resp.body.fallback"
			body_params = {"player": player_param}
		return {
			"tab": TAB_EMAIL,
			"date": reference,
			"sender": "Chief Executive",
			"sender_key": "career.inbox.sender.ceo",
			"sender_kind": "player",
			"sender_player_id": player_id,
			"subject": subj,
			"subject_key": subj_key,
			"subject_params": {"player": player_param},
			"body": body,
			"body_key": body_key,
			"body_params": body_params,
			"category": kind,
			"source_key": "transfer.contract:%s:%s:%s" % [player_id, status, reference],
			"stops_sim": true,
			"action": _nav_action("GO TO TRANSFER CENTRE", "transfers", "centre",
				"sent", player_id, "", "career.inbox.action.transfer_centre"),
		}

	if kind == "transfer.completed":
		return {
			"tab": TAB_EMAIL,
			"date": reference,
			"sender": "Chief Executive",
			"sender_key": "career.inbox.sender.ceo",
			"sender_kind": "player",
			"sender_player_id": player_id,
			"subject": "New arrival: %s" % player_name,
			"subject_key": "career.inbox.transfer_completed.subject",
			"subject_params": {"player": player_param},
			"body": "%s has officially joined the squad and is now available for selection." % player_name,
			"body_key": "career.inbox.transfer_completed.body",
			"body_params": {"player": player_param},
			"category": kind,
			"source_key": "transfer.completed:%s:%s" % [player_id, reference],
			"stops_sim": false,
			"action": _nav_action("GO TO SQUAD CENTRE", "squad", "centre", "", player_id, "",
				"career.inbox.action.squad_centre"),
		}

	if kind.begins_with("contract.negotiation."):
		if status.is_empty():
			status = kind.trim_prefix("contract.negotiation.")
		var subj := ""
		var subj_key := "career.inbox.renewal_resp.subject.other"
		match status:
			"accepted":
				subj = "Renewal agreed: %s" % player_name
				subj_key = "career.inbox.renewal_resp.subject.accepted"
			"refused":
				subj = "Renewal rejected: %s" % player_name
				subj_key = "career.inbox.renewal_resp.subject.refused"
			"counter":
				subj = "Renewal counter-offer: %s" % player_name
				subj_key = "career.inbox.renewal_resp.subject.counter"
			_:
				subj = "Contract renewal update: %s" % player_name
		var body := detail_msg if not detail_msg.is_empty() \
			else "%s responded to your contract renewal offer." % player_name
		var body_key := detail_key
		var body_params := detail_params
		if body_key.is_empty():
			var mapped := _map_contract_message_key(detail_msg, status)
			if not str(mapped.get("key", "")).is_empty():
				body_key = str(mapped["key"])
				body_params = mapped.get("params", {})
			elif detail_msg.is_empty():
				body_key = "career.inbox.renewal_resp.body.fallback"
				body_params = {"player": player_param}
		return {
			"tab": TAB_EMAIL,
			"date": reference,
			"sender": "Chief Executive",
			"sender_key": "career.inbox.sender.ceo",
			"sender_kind": "player",
			"sender_player_id": player_id,
			"subject": subj,
			"subject_key": subj_key,
			"subject_params": {"player": player_param},
			"body": body,
			"body_key": body_key,
			"body_params": body_params,
			"category": kind,
			"source_key": "contract.neg:%s:%s:%s" % [player_id, status, reference],
			"stops_sim": true,
			"action": _nav_action("GO TO SQUAD CENTRE", "squad", "centre", "", player_id, "",
				"career.inbox.action.squad_centre"),
		}

	if kind == "scouting.report.ready":
		var scout_name := _scout_name(career, str(event.get("scout_id", "")))
		var sender := "Scout %s" % scout_name if not scout_name.is_empty() else "Scout"
		var sender_key := "career.inbox.sender.scout_named" if not scout_name.is_empty() \
			else "career.inbox.sender.scout"
		var sender_params := {"name": scout_name} if not scout_name.is_empty() else {}
		var body := detail_msg if not detail_msg.is_empty() \
			else "%s has completed the scouting report on %s." % [sender, player_name]
		var body_key := detail_key if not detail_key.is_empty() else "career.inbox.scout_report.body"
		var body_params := detail_params if not detail_key.is_empty() else {
			"scout": {"_k": sender_key, "_p": sender_params},
			"player": player_param,
		}
		return {
			"tab": TAB_EMAIL,
			"date": reference,
			"sender": sender,
			"sender_key": sender_key,
			"sender_params": sender_params,
			"sender_kind": "scout",
			"subject": "Scouting report ready: %s" % player_name,
			"subject_key": "career.inbox.scout_report.subject",
			"subject_params": {"player": player_param},
			"body": body,
			"body_key": body_key,
			"body_params": body_params,
			"category": kind,
			"source_key": "scouting.report:%s:%s" % [player_id, reference],
			"stops_sim": false,
			"action": _nav_action("VIEW SCOUT REPORT", "transfers", "network",
				"reports", player_id, "", "career.inbox.action.scout_report"),
		}

	if kind == "squad.injury":
		var detail := str(event.get("detail", ""))
		var until := str(event.get("until", ""))
		var detail_lc := detail.to_lower()
		var detail_param = {"_k": "career.injury.type.%s" % detail_lc} \
			if detail_lc in ["muscle", "ligaments", "ankle", "knee", "thigh"] else detail_lc
		var body := "%s picked up an injury during the match." % player_name
		var body_key := "career.inbox.injury.body.generic"
		var body_params := {"player": player_param}
		if not detail.is_empty() and not until.is_empty():
			body = "%s suffered a %s injury and is expected to be out until %s." % [
				player_name, detail_lc, until,
			]
			body_key = "career.inbox.injury.body.detail_until"
			body_params = {
				"player": player_param,
				"injury": detail_param,
				"until": _date_token(until),
			}
		elif not detail.is_empty():
			body = "%s suffered a %s injury." % [player_name, detail_lc]
			body_key = "career.inbox.injury.body.detail"
			body_params = {"player": player_param, "injury": detail_param}
		return {
			"tab": TAB_EMAIL,
			"date": reference,
			"sender": "Medical Team",
			"sender_key": "career.inbox.sender.medical",
			"sender_kind": "player",
			"sender_player_id": player_id,
			"subject": "Injury update: %s" % player_name,
			"subject_key": "career.inbox.injury.subject",
			"subject_params": {"player": player_param},
			"body": body,
			"body_key": body_key,
			"body_params": body_params,
			"category": kind,
			"source_key": "squad.injury:%s:%s" % [player_id, reference],
			"stops_sim": false,
			"action": _nav_action("GO TO SQUAD CENTRE", "squad", "centre", "", player_id, "",
				"career.inbox.action.squad_centre"),
		}

	if kind == "squad.suspension":
		var detail := str(event.get("detail", ""))
		var body := "%s has received a match suspension." % player_name
		var body_key := "career.inbox.suspension.body.generic"
		if detail == "red":
			body = "%s was sent off and will miss the next match through suspension." % player_name
			body_key = "career.inbox.suspension.body.red"
		elif detail == "yellow":
			body = "%s reached the yellow card limit and will serve a one-match suspension." % player_name
			body_key = "career.inbox.suspension.body.yellow"
		return {
			"tab": TAB_EMAIL,
			"date": reference,
			"sender": "Assistant Manager",
			"sender_key": "career.inbox.sender.assistant",
			"sender_kind": "player",
			"sender_player_id": player_id,
			"subject": "Suspension notice: %s" % player_name,
			"subject_key": "career.inbox.suspension.subject",
			"subject_params": {"player": player_param},
			"body": body,
			"body_key": body_key,
			"body_params": {"player": player_param},
			"category": kind,
			"source_key": "squad.suspension:%s:%s" % [player_id, reference],
			"stops_sim": false,
			"action": _nav_action("GO TO SQUAD CENTRE", "squad", "centre", "", player_id, "",
				"career.inbox.action.squad_centre"),
		}

	return {}


# --- helpers ---------------------------------------------------------------

static func _nav_action(label: String, tab: String, view: String, subtab := "",
		player_id := "", scout_id := "",
		label_key := "", label_params: Dictionary = {}) -> Dictionary:
	return {
		"kind": "navigate",
		"label": label,
		"label_key": label_key,
		"label_params": label_params.duplicate(true),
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
		var raw_label := str(raw.get("label", ""))
		var label_key := str(raw.get("label_key", ""))
		var label := raw_label
		if raw_label.is_empty():
			label = "OPEN"
			if label_key.is_empty():
				label_key = "career.inbox.action.open"
		return {
			"kind": "navigate",
			"label": label,
			"label_key": label_key,
			"label_params": _params_copy(raw.get("label_params")),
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
						"label_key": str(opt.get("label_key", "")),
						"label_params": _params_copy(opt.get("label_params")),
						"enabled": bool(opt.get("enabled", true)),
						"reason": str(opt.get("reason", "")),
						"reason_key": str(opt.get("reason_key", "")),
						"reason_params": _params_copy(opt.get("reason_params")),
					})
		var payload_raw = raw.get("payload")
		return {
			"kind": "choices",
			"handler": str(raw.get("handler", "")),
			"payload": payload_raw.duplicate(true) if payload_raw is Dictionary else {},
			"expires_at": expires_at,
			"options": options,
			"label_key": str(raw.get("label_key", "")),
			"label_params": _params_copy(raw.get("label_params")),
			"resolved": bool(raw.get("resolved", false)),
			"chosen_id": str(raw.get("chosen_id", "")),
			"chosen_label": str(raw.get("chosen_label", "")),
			"chosen_label_key": str(raw.get("chosen_label_key", "")),
			"chosen_label_params": _params_copy(raw.get("chosen_label_params")),
			"resolved_at": str(raw.get("resolved_at", "")),
			"resolution_note": str(raw.get("resolution_note", "")),
			"resolution_note_key": str(raw.get("resolution_note_key", "")),
			"resolution_note_params": _params_copy(raw.get("resolution_note_params")),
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


static func _choice_err(error_msg: String, error_key: String,
		error_params: Dictionary = {}) -> Dictionary:
	return {
		"ok": false,
		"error": error_msg,
		"error_key": error_key,
		"error_params": error_params,
		"note": "",
		"note_key": "",
		"note_params": {},
	}


static func _params_copy(value) -> Dictionary:
	return (value as Dictionary).duplicate(true) if value is Dictionary else {}


static func _date_token(iso_date: String, include_year := true):
	var parts := CareerSearch.date_parts(iso_date)
	if parts.size() >= 3:
		return {
			"_date": [int(parts[0]), int(parts[1]), int(parts[2])],
			"_year": include_year,
		}
	return iso_date


static func _map_contract_message_key(detail_msg: String, status: String) -> Dictionary:
	if status == "accepted":
		return {"key": "career.transfers.contract.accepted", "params": {}}
	if status == "refused":
		return {"key": "career.transfers.contract.refused", "params": {}}
	if status == "counter" and not detail_msg.is_empty():
		var matched_keys: Array = []
		for short_id in ["wage", "years", "role", "clause_low", "clause_high"]:
			var text := str(CareerTransferContracts.COUNTER_MESSAGES.get(short_id, ""))
			if not text.is_empty() and detail_msg.contains(text):
				matched_keys.append(short_id)
		if matched_keys.size() == 1:
			return {
				"key": "career.transfers.contract.counter.%s" % str(matched_keys[0]),
				"params": {},
			}
		if matched_keys.size() >= 2:
			return CareerTransferContracts.join_counter_keys(matched_keys)
	return {}
