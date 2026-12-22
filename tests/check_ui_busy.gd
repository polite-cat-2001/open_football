extends SceneTree
# Headless verification of UiBusy presets/ref-counting and frame-budgeted
# CareerWorldLeagues.ensure_up_to_async parity & cancellation.

const UiBusyScript := preload("res://scripts/ui/ui_busy.gd")

var _fails := 0


func _check(cond: bool, msg: String) -> void:
	if cond:
		print("PASS: ", msg)
	else:
		print("FAIL: ", msg)
		_fails += 1


func _init() -> void:
	call_deferred("_run")


func _run() -> void:
	# 1. UiBusy lifecycle, ref-counting, and all 3 symbol presets (PITCH/CIRCLE/GOAL).
	var busy := UiBusyScript.new()
	root.add_child(busy)
	await process_frame

	_check(not busy.is_busy(), "UiBusy starts idle")
	_check(busy.active_symbol() == UiBusyScript.Symbol.PITCH, "UiBusy default symbol is PITCH (Variant C)")

	var t1: int = busy.begin()
	_check(busy.is_busy(), "UiBusy.begin() marks busy")
	var t2: int = busy.begin(UiBusyScript.Symbol.CIRCLE, UiTokens.RAIL)
	_check(busy.active_symbol() == UiBusyScript.Symbol.CIRCLE, "Nested begin switches active preset to CIRCLE (Variant B)")
	var t3: int = busy.begin(UiBusyScript.Symbol.GOAL, UiTokens.FOCUS_INK)
	_check(busy.active_symbol() == UiBusyScript.Symbol.GOAL, "Nested begin switches active preset to GOAL (Variant E)")

	busy.end(t3)
	_check(busy.is_busy() and busy.active_symbol() == UiBusyScript.Symbol.CIRCLE, "Ending top token restores previous preset")
	busy.end(t2)
	_check(busy.is_busy() and busy.active_symbol() == UiBusyScript.Symbol.PITCH, "Ending second token restores PITCH")
	busy.end(t1)
	_check(not busy.is_busy(), "Ending last token clears busy state")

	# Exercise _draw for every preset without runtime errors.
	for sym in [UiBusyScript.Symbol.PITCH, UiBusyScript.Symbol.CIRCLE, UiBusyScript.Symbol.GOAL]:
		var tok: int = busy.begin(sym)
		busy._emblem.queue_redraw()
		await process_frame
		busy.end(tok)
	_check(not busy.is_busy(), "All 3 symbol presets redraw cleanly")

	# Verify smooth multi-step fade-in and fade-out (even under a 200 ms frame spike).
	busy._reveal_now()
	_check(busy.visible and is_equal_approx(busy._root.modulate.a, 0.0),
		"Reveal starts from alpha 0.0")
	busy._process(0.06)
	var mid_in: float = busy._root.modulate.a
	_check(mid_in > 0.01 and mid_in < 0.99, "Fade-in progresses smoothly (mid=%.3f)" % mid_in)
	for _i in 10:
		busy._process(0.03)
	_check(is_equal_approx(busy._root.modulate.a, 1.0), "Fade-in reaches 1.0")
	busy._start_fade_out()
	busy._process(0.20) # simulated 200 ms spike: clamped to MAX_FADE_STEP
	var mid_out: float = busy._root.modulate.a
	_check(busy.visible and mid_out > 0.80 and mid_out < 0.999,
		"Fade-out clamps large frame spikes instead of snapping (after 200ms spike alpha=%.3f)" % mid_out)
	for _i in 20:
		if busy.visible:
			busy._process(0.02)
	_check(not busy.visible and is_equal_approx(busy._root.modulate.a, 0.0),
		"Fade-out finishes cleanly and hides overlay")

	# 1b. Named channels: begin_named / end_named / has_named / idempotency / cleanup.
	busy.begin_named(&"scene_load", UiBusyScript.Symbol.PITCH)
	var tok_count_1: int = busy._tokens.size()
	busy.begin_named(&"scene_load", UiBusyScript.Symbol.CIRCLE)
	_check(busy.has_named(&"scene_load") and busy._tokens.size() == tok_count_1
		and busy.active_symbol() == UiBusyScript.Symbol.CIRCLE,
		"Repeated begin_named updates existing token idempotently without leaking")
	var raw_named_tok: int = int(busy._named_tokens[&"scene_load"])
	busy.end(raw_named_tok)
	_check(not busy.has_named(&"scene_load") and busy._named_tokens.is_empty() and not busy.is_busy(),
		"end(tok) cleans up matching _named_tokens entry")
	busy.begin_named(&"net_connect")
	busy.end_named(&"net_connect")
	busy.end_named(&"net_connect") # idempotent second call
	_check(not busy.has_named(&"net_connect") and not busy.is_busy(),
		"end_named is idempotent and clears channel")
	busy.begin_named(&"scene_load")
	busy.hide_now()
	_check(busy._tokens.is_empty() and busy._named_tokens.is_empty() and not busy.has_named(&"scene_load"),
		"hide_now clears both _tokens and _named_tokens")

	# 1c. is_opaque() and instant reveal (from idle and over closing overlay).
	_check(busy.is_opaque(), "is_opaque() returns true in headless")
	busy._apply_instant_reveal()
	_check(busy.visible and busy._shown and not busy._closing
		and is_equal_approx(busy._fade_t, 1.0) and is_equal_approx(busy._root.modulate.a, 1.0)
		and busy._emblem.scale == Vector2.ONE,
		"instant reveal from idle sets full opacity, scale 1, visible immediately")
	busy._closing = true
	busy._fade_dir = -1
	busy._fade_t = 0.4
	busy._hold_remaining = 0.25
	busy._apply_instant_reveal()
	_check(busy.visible and busy._shown and not busy._closing
		and is_equal_approx(busy._hold_remaining, 0.0) and is_equal_approx(busy._fade_t, 1.0)
		and busy._fade_dir == 0 and is_equal_approx(busy._root.modulate.a, 1.0),
		"instant reveal over closing overlay snaps back to full opacity")
	busy.hide_now()

	# 1d. cancel callback: ESC, Backspace, JOY_BUTTON_B, single-fire, keeps token active.
	var cancel_hits := [0]
	var on_cancel := func() -> void: cancel_hits[0] = int(cancel_hits[0]) + 1
	busy.begin_named(&"net_connect", -1, Color(-1.0, 0.0, 0.0, 0.0), false, false, on_cancel)
	_check(busy._cancel_label != null and busy._cancel_label.visible,
		"cancel hint label is visible when top token has valid cancel")
	var ev_esc := InputEventKey.new()
	ev_esc.keycode = KEY_ESCAPE
	ev_esc.pressed = true
	busy._input(ev_esc)
	busy._input(ev_esc) # second press must NOT double-fire
	_check(int(cancel_hits[0]) == 1, "cancel callback fires once on KEY_ESCAPE")
	_check(busy.is_busy() and busy.has_named(&"net_connect"),
		"cancel callback keeps busy token active until caller ends it")
	_check(not busy._cancel_label.visible,
		"cancel hint hides after cancel callback fires")
	busy.end_named(&"net_connect")

	cancel_hits[0] = 0
	var tok_bs: int = busy.begin(-1, Color(-1.0, 0.0, 0.0, 0.0), false, false, on_cancel)
	var ev_bs := InputEventKey.new()
	ev_bs.keycode = KEY_BACKSPACE
	ev_bs.pressed = true
	busy._input(ev_bs)
	_check(int(cancel_hits[0]) == 1 and busy.is_busy(),
		"cancel callback fires on KEY_BACKSPACE during SHOW_DELAY / headless")
	busy.end(tok_bs)

	cancel_hits[0] = 0
	var tok_b: int = busy.begin(-1, Color(-1.0, 0.0, 0.0, 0.0), false, false, on_cancel)
	var ev_b := InputEventJoypadButton.new()
	ev_b.button_index = JOY_BUTTON_B
	ev_b.pressed = true
	busy._input(ev_b)
	_check(int(cancel_hits[0]) == 1 and busy.is_busy(),
		"cancel callback fires on JOY_BUTTON_B")
	busy.end(tok_b)

	var tok_clean: int = busy.begin()
	_check(not busy._cancel_label.visible,
		"cancel hint stays hidden when no cancel callable is provided")
	busy.end(tok_clean)

	# 1e. UiTransition.change_scene_loading returns false when _busy without raising &"scene_load".
	var tr := root.get_node_or_null("UiTransition")
	var autoload_busy := root.get_node_or_null("UiBusy")
	if tr != null and autoload_busy != null:
		tr.set("_busy", true)
		var rejected: bool = bool(tr.call("change_scene_loading", "res://scenes/main_menu.tscn"))
		tr.set("_busy", false)
		_check(not rejected and not bool(autoload_busy.call("has_named", &"scene_load")),
			"UiTransition.change_scene_loading returns false when busy without leaking scene_load")

	# 2. Time-sliced CareerWorldLeagues.ensure_up_to_async parity vs sync ensure_up_to.
	var catalog := TeamCatalog.new()
	_check(catalog.load_data_root(), "catalog loads: " + catalog.error)
	var es1_clubs := catalog.all_teams_for_league("ES1")
	var club_id := int(es1_clubs[0]["id"])

	var c_sync := CareerFactory.create(catalog, club_id, "Tester", 189, 4242)
	c_sync.data["date"] = "2026-10-25"
	var c_async := CareerFactory.create(catalog, club_id, "Tester", 189, 4242)
	c_async.data["date"] = "2026-10-25"

	var target_lid := "GB1"
	_check(CareerWorldLeagues.needs_simulation(c_async, target_lid, c_async.date, true),
		"needs_simulation is true before first load")

	var sync_state := CareerWorldLeagues.ensure_up_to(c_sync, catalog, target_lid, c_sync.date, true)

	var frame_before := Engine.get_process_frames()
	var async_state := await CareerWorldLeagues.ensure_up_to_async(
		self, c_async, catalog, target_lid, c_async.date, true, 1.0, Callable(), true)
	var frames_spent := Engine.get_process_frames() - frame_before

	_check(frames_spent >= 1, "ensure_up_to_async yields across frames (frames=%d)" % frames_spent)
	_check(not CareerWorldLeagues.needs_simulation(c_async, target_lid, c_async.date, true),
		"needs_simulation is false after async load")
	_check(JSON.stringify(async_state.get("results", {})) == JSON.stringify(sync_state.get("results", {})),
		"async results match sync ensure_up_to bit-for-bit")
	_check(JSON.stringify(async_state.get("match_events", {})) == JSON.stringify(sync_state.get("match_events", {})),
		"async match_events match sync ensure_up_to bit-for-bit")
	_check(JSON.stringify(async_state.get("player_stats", {})) == JSON.stringify(sync_state.get("player_stats", {})),
		"async player_stats match sync ensure_up_to bit-for-bit")

	# 3. Cancellation leaves league incomplete and resumable.
	var c_cancel := CareerFactory.create(catalog, club_id, "Tester", 189, 4242)
	c_cancel.data["date"] = "2026-10-25"
	var cancelled_state := await CareerWorldLeagues.ensure_up_to_async(
		self, c_cancel, catalog, "IT1", c_cancel.date, true, 0.2,
		func() -> bool: return true, true)
	_check(cancelled_state.is_empty(), "Cancelled ensure_up_to_async returns empty dict")
	_check(CareerWorldLeagues.needs_simulation(c_cancel, "IT1", c_cancel.date, true),
		"Cancelled league still reports needs_simulation == true")
	var resumed := await CareerWorldLeagues.ensure_up_to_async(
		self, c_cancel, catalog, "IT1", c_cancel.date, true, 6.0, Callable(), true)
	_check(not resumed.is_empty() and not CareerWorldLeagues.needs_simulation(c_cancel, "IT1", c_cancel.date, true),
		"Resuming a cancelled league completes cleanly")

	busy.queue_free()
	quit(1 if _fails > 0 else 0)
