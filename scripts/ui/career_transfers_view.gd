class_name CareerTransfersView
extends Control
# Transfers tab host. The prototype's TransfersTab switches between the hub,
# filters, results, centre, offer, contract, history and the scouting network;
# each of those is a self-contained Control that reads UiNav itself. This node
# only owns the view switch, the payloads and the fade+scale transition.

signal changed
signal view_changed
# Emitted when a view swap starts (before its fade), for the shell's row swap.
signal view_opening(view: String)
signal exit_requested
signal tab_requested(delta: int)
# The transfer hub's card grid was pushed at its edge: the career hub switches
# section or hands focus back to the main tab strip.
signal edge_requested(direction: Vector2i)
signal return_requested(route: Dictionary)

const SCREENS := {
	"hub": "res://scripts/ui/career_transfer_hub.gd",
	"filters": "res://scripts/ui/career_transfer_filters.gd",
	"results": "res://scripts/ui/career_transfer_results.gd",
	"centre": "res://scripts/ui/career_transfer_centre.gd",
	"offer": "res://scripts/ui/career_transfer_offer.gd",
	"contract": "res://scripts/ui/career_transfer_contract.gd",
	"history": "res://scripts/ui/career_transfer_history.gd",
	"network": "res://scripts/ui/career_scouting_view.gd",
}
const PARENT := {
	"filters": "hub", "results": "filters", "centre": "hub",
	"history": "hub", "network": "hub",
	"offer": "results", "contract": "centre",
}
const CRUMB_KEYS := {
	"filters": "career.transfer.crumb.filters",
	"results": "career.transfer.crumb.results",
	"centre": "career.transfer.crumb.centre",
	"offer": "career.transfer.crumb.offer",
	"contract": "career.transfer.crumb.contract",
	"history": "career.transfer.crumb.history",
	"network": "career.transfer.crumb.network",
}

var _career: Career
var _catalog: TeamCatalog
var _filters: Dictionary = {}
var _screens: Dictionary = {}
var _current := "hub"
var _back_view := ""
var _return_hub_index := -1
var _return_route: Dictionary = {}
var _busy := false
var _open := false
var _shell_focused := false
var _fade_token := 0
# Result of the last scout assignment; the host shows it in its hints bar.
var _notice := ""
var _notice_error := false


func _ready() -> void:
	var locale := get_node_or_null("/root/UiLocale")
	if locale != null and locale.has_signal("locale_changed"):
		locale.connect("locale_changed", _on_locale_changed)


func _on_locale_changed(_lang: String) -> void:
	_apply_locale()


func _apply_locale() -> void:
	for s in _screens.values():
		var scr := s as Control
		if scr != null and scr.has_method("_apply_locale"):
			scr.call("_apply_locale")
	if _open:
		view_changed.emit()


func open(career: Career, catalog: TeamCatalog, start := "hub",
		payload: Dictionary = {}) -> void:
	_career = career
	_catalog = catalog
	if _filters.is_empty():
		_filters = CareerSearch.filters_default()
	_open = true
	visible = true
	var translated := payload.duplicate(true)
	if translated.has("return_route") and translated["return_route"] is Dictionary:
		_return_route = (translated["return_route"] as Dictionary).duplicate(true)
	else:
		_return_route = {}
	_back_view = ""
	_return_hub_index = -1
	var subtab := str(translated.get("subtab", ""))
	if not subtab.is_empty():
		if start == "centre" and not translated.has("tab"):
			translated["tab"] = subtab
		elif start == "network" and not translated.has("mode"):
			translated["mode"] = subtab
	_show(start, translated)


func close() -> void:
	_open = false
	_busy = false
	_back_view = ""
	_return_hub_index = -1
	_return_route = {}
	_fade_token += 1
	_cancel_crossfade()
	_freeze_hub(false)
	visible = false
	var current_screen := _screens.get(_current) as Control
	for s in _screens.values():
		var scr := s as Control
		if scr == null:
			continue
		scr.modulate.a = 1.0
		scr.scale = Vector2.ONE
		scr.z_index = 0
		var was_visible := scr.visible
		scr.visible = false
		if (was_visible or scr == current_screen) and scr.has_method("close"):
			scr.close()


func _exit_tree() -> void:
	_fade_token += 1
	_cancel_crossfade()


func current_view() -> String:
	return _current


func is_overlay() -> bool:
	return _current != "hub"


func focus_initial() -> void:
	var screen := _current_screen()
	if screen != null and screen.has_method("focus_initial"):
		screen.focus_initial()


# The shell's tab strip owns input: the landing screens must ignore moves
# (they read UiNav themselves) until Down hands the focus to the page.
func set_shell_focused(value: bool) -> void:
	_shell_focused = value
	var screen := _current_screen()
	if screen != null and screen.has_method("set_shell_focused"):
		screen.set_shell_focused(value)


# Drop the move/tab event that enters the landing; the hub calls it only for
# wiring-driven entries, never for a click or a Q/E that the landing won't see.
func suppress_event() -> void:
	var screen := _current_screen()
	if screen != null and screen.has_method("suppress_event"):
		screen.suppress_event()


func hints() -> Array:
	var screen := _current_screen()
	if screen != null and screen.has_method("hints"):
		return screen.hints()
	return []


func _crumb_label(view: String) -> String:
	var key := str(CRUMB_KEYS.get(view, ""))
	return UiText.t(key) if not key.is_empty() else UiText.upper(view)


func breadcrumb(view := _current) -> Array[String]:
	if view == "hub":
		return []
	if str(_return_route.get("tab", "")) == "centre":
		if view == "centre":
			return [
				UiText.t("career.transfer.crumb.career"),
				UiText.t("career.transfer.crumb.centre"),
			]
		return [
			UiText.t("career.transfer.crumb.career"),
			UiText.t("career.transfer.crumb.centre"),
			_crumb_label(view),
		]
	return [
		UiText.t("career.transfer.crumb.career"),
		UiText.t("career.transfer.crumb.transfers"),
		_crumb_label(view),
	]


func status() -> String:
	if not _notice.is_empty():
		return _notice
	var screen := _current_screen()
	if screen != null and screen.has_method("status"):
		return str(screen.status())
	return ""


func status_error() -> bool:
	if not _notice.is_empty():
		return _notice_error
	var screen := _current_screen()
	if screen != null and screen.has_method("status_error"):
		return bool(screen.status_error())
	return false


func refresh() -> void:
	var screen := _current_screen()
	if screen != null and screen.has_method("open"):
		_configure(screen, _current, {})


func _current_screen() -> Control:
	return _screens.get(_current) as Control


# Autoloads are looked up by path: the screen is also instantiated by headless
# tests directly, where bare UiTransition identifiers do not resolve.
func _instant() -> bool:
	var transition := get_node_or_null("/root/UiTransition")
	return transition != null and bool(transition.get("instant"))


func _ensure(view: String) -> Control:
	if _screens.has(view):
		return _screens[view] as Control
	var path := str(SCREENS.get(view, ""))
	if path.is_empty() or not ResourceLoader.exists(path):
		return null
	var script := load(path) as Script
	if script == null:
		return null
	var screen := script.new() as Control
	if screen == null:
		return null
	screen.name = view.capitalize()
	screen.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	screen.visible = false
	screen.mouse_filter = Control.MOUSE_FILTER_STOP
	add_child(screen)
	_screens[view] = screen
	if screen.has_signal("navigate"):
		screen.connect("navigate", _on_navigate)
	if screen.has_signal("closed"):
		screen.connect("closed", _on_closed)
	if screen.has_signal("changed"):
		screen.connect("changed", _on_changed)
	if screen.has_signal("tab_requested"):
		screen.connect("tab_requested", func(delta: int) -> void: tab_requested.emit(delta))
	if screen.has_signal("edge_requested"):
		screen.connect("edge_requested", func(direction: Vector2i) -> void:
			edge_requested.emit(direction))
	if screen.has_signal("scout_requested"):
		screen.connect("scout_requested", _on_scout_requested)
	if screen.has_signal("applied"):
		screen.connect("applied", _on_filters_applied)
	if screen.has_signal("state_changed"):
		screen.connect("state_changed", func() -> void: view_changed.emit())
	if screen.has_signal("sort_applied"):
		screen.connect("sort_applied", func(sort: String, direction: String) -> void:
			_filters["sort"] = sort
			_filters["direction"] = direction
			view_changed.emit())
	return screen


func _cancel_crossfade() -> void:
	var tr := get_node_or_null("/root/UiTransition") if is_inside_tree() else null
	if tr != null and tr.has_method("cancel_owner"):
		tr.call("cancel_owner", self)


func _freeze_hub(frozen: bool) -> void:
	var hub := _screens.get("hub") as Control
	if hub != null and hub.has_method("set_visual_frozen"):
		hub.call("set_visual_frozen", frozen)


func _show(view: String, payload: Dictionary) -> void:
	if not _open:
		return
	var screen := _ensure(view)
	if screen == null:
		return
	_notice = ""
	if _busy:
		return
	if _current == view and screen.visible:
		_configure(screen, view, payload)
		view_changed.emit()
		return
	var from_view := _current
	var previous := _current_screen()
	if previous != null and not previous.visible:
		previous = null
	var return_index := -1
	if view == "hub" and previous != null and from_view != "hub":
		return_index = _return_hub_index if _return_hub_index >= 0 \
			else _hub_index_for(from_view)
		_return_hub_index = -1
	var tr := get_node_or_null("/root/UiTransition") if is_inside_tree() else null
	if tr == null or bool(tr.get("instant")) or previous == null or not is_inside_tree():
		_busy = true
		view_opening.emit(view)
		if previous != null:
			previous.visible = false
			previous.modulate.a = 1.0
			previous.scale = Vector2.ONE
			if previous.has_method("close"):
				previous.close()
		_current = view
		_configure(screen, view, payload)
		if screen.has_method("set_shell_focused"):
			screen.set_shell_focused(_shell_focused)
		screen.visible = true
		screen.modulate.a = 1.0
		screen.scale = Vector2.ONE
		if not _shell_focused:
			if view == "hub" and return_index >= 0 and screen.has_method("focus_index"):
				screen.call("focus_index", return_index)
			elif screen.has_method("focus_initial"):
				screen.focus_initial()
		_busy = false
		view_changed.emit()
		return

	_busy = true
	if previous == _screens.get("hub"):
		_freeze_hub(true)
	for s in _screens.values():
		var scr := s as Control
		if scr != null and scr != previous and scr != screen and scr.visible:
			scr.visible = false
			scr.modulate.a = 1.0
			scr.scale = Vector2.ONE
			if scr.has_method("close"):
				scr.close()
	move_child(screen, get_child_count() - 1)
	_current = view
	if screen == _screens.get("hub"):
		_freeze_hub(false)
	screen.modulate.a = 0.0
	screen.scale = Vector2.ONE * UiTokens.CROSS_SCALE_FROM
	_configure(screen, view, payload)
	if screen.has_method("set_shell_focused"):
		screen.set_shell_focused(_shell_focused)
	screen.visible = true
	screen.modulate.a = 0.0
	screen.scale = Vector2.ONE * UiTokens.CROSS_SCALE_FROM
	if not _shell_focused:
		if view == "hub" and return_index >= 0 and screen.has_method("focus_index"):
			screen.call("focus_index", return_index)
			_freeze_hub(false)
		elif screen.has_method("focus_initial"):
			screen.focus_initial()
	_run_crossfade(tr, previous, screen, view)


func _run_crossfade(tr: Node, previous: Control, screen: Control, view: String) -> void:
	_fade_token += 1
	var token := _fade_token
	await tr.crossfade_controls(previous, screen, [], [],
		func() -> void: view_opening.emit(view), self)
	if _fade_token != token or not _open or not is_inside_tree():
		return
	if is_instance_valid(previous):
		previous.visible = false
		previous.modulate.a = 1.0
		previous.scale = Vector2.ONE
		if previous == _screens.get("hub"):
			_freeze_hub(false)
		if previous.has_method("close"):
			previous.close()
	if is_instance_valid(screen):
		screen.modulate.a = 1.0
		screen.scale = Vector2.ONE
	_busy = false
	view_changed.emit()


func _configure(screen: Control, view: String, payload: Dictionary) -> void:
	if _career == null or _catalog == null:
		return
	match view:
		"filters":
			screen.setup(_filters, _reference())
		"results":
			var next := {"filters": _filters}
			if bool(payload.get("resume", false)):
				next["resume"] = true
			screen.setup(_career, _catalog, next)
		_:
			if screen.has_method("open"):
				screen.open(_career, _catalog, payload)
			elif screen.has_method("setup"):
				screen.setup(_career, _catalog, payload)


func _reference() -> Dictionary:
	var reference := CareerSearch.filter_reference(_catalog)
	reference["clubs"] = _catalog.career_clubs() \
		if _catalog.has_method("career_clubs") else []
	return reference


func _hub_index_for(view: String, payload: Dictionary = {}) -> int:
	match view:
		"filters", "results":
			return 1
		"centre":
			return 2
		"network":
			return 0 if str(payload.get("mode", "")) == "reports" else 3
		"history":
			return 4
	return 0


func _on_navigate(view: String, payload: Dictionary) -> void:
	if _busy:
		return
	if _current == "hub":
		_return_hub_index = _hub_index_for(view, payload)
	match view:
		"filters":
			_show("filters", {})
		"results":
			_show("results", payload)
		"centre":
			_show("centre", payload)
		"history":
			_show("history", {})
		"network":
			_show("network", payload)
		"offer":
			_back_view = _current
			_show("offer", payload)
		"contract":
			_back_view = _current
			_show("contract", payload)
		"exit":
			exit_requested.emit()
		_:
			_show(view, payload)


func _on_closed() -> void:
	if _busy:
		return
	if _current == "hub":
		exit_requested.emit()
		return
	# The offer / contract screens return where they were opened from (the
	# search results or the Transfer Centre); if none was recorded (direct route
	# from Season or Centre), honour return_route back to the caller.
	if _current in ["offer", "contract"] and not _back_view.is_empty():
		var back_view := _back_view
		_back_view = ""
		_show(back_view, {"resume": true})
		return
	if not _return_route.is_empty():
		var route := _return_route.duplicate(true)
		_return_route = {}
		_back_view = ""
		return_requested.emit(route)
		return
	var back := str(PARENT.get(_current, "hub"))
	_back_view = ""
	_show(back, {})


func _on_changed() -> void:
	if _career == null:
		return
	_career.touch()
	changed.emit()


func _on_scout_requested(player_id: String, scout_id: String) -> void:
	if _career == null or _catalog == null:
		return
	var result := CareerScouting.assign(_career, _catalog, scout_id, player_id)
	if not bool(result.get("ok", false)):
		var msg := UiText.resolve_record(result, "error")
		_notice = msg if not msg.is_empty() else UiText.t("career.transfer.err.scout_assign_failed")
		_notice_error = true
		view_changed.emit()
		return
	_notice = ""
	_notice_error = false
	_on_changed()


func _on_filters_applied(filters: Dictionary) -> void:
	_filters = filters
	if _current == "filters":
		_show("results", {"filters": _filters})
