extends SceneTree
# Headless check for the pre-series penalty order overlay (ticket 11): every
# active player is listed, A picks a player and A on another swaps them, the
# READY row confirms, Esc/B clears the held player then closes, and 2P lists are
# driven by their own devices.
#
# Run:  godot --headless --path . -s res://tests/check_gpf_shootout_order_ui.gd

const OrderScript := preload("res://scripts/match/gpf_shootout_order.gd")

var failures: Array[String] = []


func _init() -> void:
	call_deferred("_run")


func _check(condition: bool, message: String) -> void:
	if condition:
		print("  ok: ", message)
	else:
		failures.append(message)
		print("  FAIL: ", message)


func _key(code: int) -> InputEventKey:
	var event := InputEventKey.new()
	event.keycode = code
	event.pressed = true
	return event


func _joy(button: int, device := 0) -> InputEventJoypadButton:
	var event := InputEventJoypadButton.new()
	event.button_index = button
	event.device = device
	event.pressed = true
	return event


func _motion(value: float, device := 0) -> InputEventJoypadMotion:
	var event := InputEventJoypadMotion.new()
	event.axis = JOY_AXIS_LEFT_Y
	event.axis_value = value
	event.device = device
	return event


func _entries(first := 10) -> Array:
	var entries: Array = []
	for i in 5:
		entries.append({
			"id": first + i,
			"name": "PLAYER %d" % (first + i),
			"rating": 80 - i,
			"penalty": 90 - i,
			"calmness": 70 + i,
		})
	return entries


func _open(order: GpfShootoutOrder, team_name: String, entries: Array) -> void:
	order.open_lists([{"team": 0, "name": team_name, "entries": entries,
		"device_kind": "keyboard", "device_id": 0}])


func _run() -> void:
	var order: GpfShootoutOrder = OrderScript.new()
	get_root().add_child(order)
	order.setup()
	var confirmed: Array = []
	var emits := [0]
	order.confirmed.connect(func(orders: Array):
		emits[0] += 1
		confirmed.clear()
		confirmed.append_array(orders))

	_open(order, "ALASHKERT", _entries())
	_check(order.is_open(), "the overlay opens")
	_check(order.panel.orders()[0]["ids"] == [10, 11, 12, 13, 14],
		"the whole list is shown in the default order")

	# Pick row 2, move to row 3, swap.
	order.handle_key(_key(KEY_DOWN))
	order.handle_key(_key(KEY_ENTER))
	_check(int(order.panel.lists[0].get("held")) == 1, "A marks the selected player")
	order.handle_key(_key(KEY_DOWN))
	order.handle_key(_key(KEY_ENTER))
	_check(order.panel.orders()[0]["ids"] == [10, 12, 11, 13, 14],
		"A on another player swaps the two rows")
	_check(int(order.panel.lists[0].get("held")) == -1, "the selection clears after the swap")

	# Move to the READY row and confirm.
	for i in 3:
		order.handle_key(_key(KEY_DOWN))
	_check(int(order.panel.lists[0].get("cursor")) == 5, "the cursor reaches READY")
	order.handle_key(_key(KEY_ENTER))
	await create_timer(0.8).timeout
	_check(confirmed.size() == 1 and confirmed[0]["team"] == 0
		and confirmed[0]["ids"] == [10, 12, 11, 13, 14],
		"READY emits the final order")
	# Esc + READY again must re-arm the confirm (the net start gate relies on it).
	order.handle_key(_key(KEY_ESCAPE))
	_check(not bool(order.panel.lists[0].get("ready", false)),
		"Esc brings the confirmed list back")
	order.handle_key(_key(KEY_ENTER))
	await create_timer(0.8).timeout
	_check(emits[0] == 2, "re-readying emits the order again")
	order.close_now()

	# Esc clears a held player; the screen itself cannot be cancelled.
	_open(order, "ALASHKERT", _entries())
	order.handle_key(_key(KEY_DOWN))
	order.handle_key(_key(KEY_ENTER))
	order.handle_key(_key(KEY_ESCAPE))
	_check(int(order.panel.lists[0].get("held")) == -1,
		"Esc clears the held player")
	order.handle_key(_key(KEY_ESCAPE))
	_check(order.is_open(), "Esc does not cancel the order screen")
	order.close_now()

	# 2P: two lists, one per device; both must reach READY.
	confirmed.clear()
	order.open_lists([
		{"team": 0, "name": "HOME", "entries": _entries(10),
			"device_kind": "keyboard", "device_id": 0},
		{"team": 1, "name": "AWAY", "entries": _entries(20),
			"device_kind": "gamepad", "device_id": 3},
	])
	for i in 5:
		order.handle_key(_key(KEY_DOWN))
	order.handle_key(_key(KEY_ENTER))
	_check(confirmed.is_empty(), "one ready list does not start the series")
	_check(bool(order.panel.lists[0].get("ready", false)),
		"the confirmed list turns into the READY widget")
	var unreadied: Array = []
	order.unreadied.connect(func(team: int): unreadied.append(team))
	order.handle_key(_key(KEY_ESCAPE))
	_check(not bool(order.panel.lists[0].get("ready", false)),
		"Esc cancels readiness and brings the list back")
	_check(unreadied == [0], "un-readying reports the team")
	order.handle_key(_key(KEY_ENTER))
	for i in 5:
		order.handle_joy(_joy(JOY_BUTTON_DPAD_DOWN, 3))
	order.handle_joy(_joy(JOY_BUTTON_A, 3))
	await create_timer(0.8).timeout
	_check(confirmed.size() == 2 and int(confirmed[1]["team"]) == 1,
		"both 2P lists emit their orders")
	order.close_now()

	# A ready plate for a side this peer does not own (AI/opponent) is not part
	# of the commit and does not gate readiness.
	order.open_lists([
		{"team": 0, "name": "HOME", "entries": _entries(10),
			"device_kind": "keyboard", "device_id": 0, "local": true},
		{"team": 1, "name": "AWAY", "entries": _entries(20),
			"device_kind": "", "device_id": -1, "ready": true, "local": false},
	])
	_check(not order.panel.all_ready(), "an unready local half blocks readiness")
	_check(order.panel.orders().size() == 1
		and int(order.panel.orders()[0]["team"]) == 0,
		"the opponent plate is not committed")
	order.panel.lists[0]["ready"] = true
	_check(order.panel.all_ready(), "the local half alone gates readiness")
	_check(order.local_team() == 0, "the local half names its team")
	order.set_plate_ready(1, false)
	_check(not bool(order.panel.lists[1].get("ready", true)),
		"the opponent plate waits until that side confirms")
	order.set_plate_ready(1, true)
	_check(bool(order.panel.lists[1].get("ready", false)),
		"the opponent plate turns READY")
	order.close_now()

	# A single list routed to a gamepad still accepts the pad even when the
	# stored device id does not match (the WLAN host can rebind devices).
	order.open_lists([{
		"team": 0, "name": "SOLO", "entries": _entries(30),
		"device_kind": "keyboard", "device_id": 0,
	}])
	order.handle_joy(_joy(JOY_BUTTON_DPAD_DOWN, 7))
	_check(int(order.panel.lists[0].get("cursor")) == 1,
		"a pad controls the only list even when it is labelled keyboard")
	_check(String(order.panel.lists[0].get("device_kind")) == "gamepad",
		"the hint follows the pad that last drove the list")
	order.handle_key(_key(KEY_DOWN))
	_check(int(order.panel.lists[0].get("cursor")) == 2
		and String(order.panel.lists[0].get("device_kind")) == "keyboard",
		"the hint switches back to the keyboard")
	order.close_now()

	# The left stick mirrors the D-pad on the order screen.
	order.open_lists([{
		"team": 0, "name": "HOME", "entries": _entries(10),
		"device_kind": "gamepad", "device_id": 3,
	}])
	order.handle_joy_motion(_motion(0.9, 3))
	_check(int(order.panel.lists[0].get("cursor")) == 1,
		"left stick down moves the order cursor")
	order.close_now()

	order.queue_free()

	if failures.is_empty():
		print("CHECK PASS: shootout order UI")
		quit(0)
	else:
		for failure in failures:
			print("CHECK FAIL: ", failure)
		quit(1)
