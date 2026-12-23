class_name CareerAcademyView
extends Control
# ACADEMY tab host: two equal large BentoTiles on landing (left YOUTH ACADEMY,
# right YOUTH SCOUTS) and smooth fade+scale sub-screens for roster & scouts.
# Follows the exact host contract of CareerTransfersView for CareerHub.

signal changed
signal view_changed
signal view_opening(view: String)
signal exit_requested
signal tab_requested(delta: int)
signal edge_requested(direction: Vector2i)

const GAP := 10.0
const CRUMBS := {
	"roster": "YOUTH ACADEMY",
	"scouts": "YOUTH SCOUTS",
}

var _career: Career
var _catalog: TeamCatalog
var _current := "hub"
var _open := false
var _busy := false
var _shell_focused := false
var _suppress_next := false
var _view_tween: Tween

var _landing: Control
var _academy_tile: BentoTile
var _scouts_tile: BentoTile
var _roster_view: CareerYouthRosterView
var _scouts_view: CareerYouthScoutsView


func _ready() -> void:
	mouse_filter = Control.MOUSE_FILTER_PASS
	# Connect before building so subviews' cancelled signal never cascades into
	# the landing's cancelled handler during the same UiNav dispatch.
	_connect_nav()
	_build()
	resized.connect(_layout)
	call_deferred("_layout")


func open(career: Career, catalog: TeamCatalog, start := "hub",
		payload: Dictionary = {}) -> void:
	_career = career
	_catalog = catalog
	_open = true
	visible = true
	suppress_event()
	_show(start, payload)


func open_route(career: Career, catalog: TeamCatalog, route: Dictionary) -> void:
	var view := str(route.get("view", "hub"))
	if view != "roster" and view != "scouts":
		view = "hub"
	open(career, catalog, view, route)


func close() -> void:
	_open = false
	_busy = false
	if _view_tween != null:
		_view_tween.kill()
		_view_tween = null
	visible = false
	if _landing != null:
		_landing.modulate.a = 1.0
		_landing.scale = Vector2.ONE
	if _roster_view != null:
		_roster_view.modulate.a = 1.0
		_roster_view.scale = Vector2.ONE
		_roster_view.close()
	if _scouts_view != null:
		_scouts_view.modulate.a = 1.0
		_scouts_view.scale = Vector2.ONE
		_scouts_view.close()


func current_view() -> String:
	return _current


func is_overlay() -> bool:
	return _current != "hub"


func set_shell_focused(value: bool) -> void:
	if value:
		_shell_focused = true
		return
	set_deferred("_shell_focused", false)


func suppress_event() -> void:
	_suppress_next = true
	call_deferred("_clear_suppress")


func focus_initial() -> void:
	if not _open or not is_inside_tree():
		return
	if _current == "hub":
		if _academy_tile != null:
			_academy_tile.grab_focus()
	elif _current == "roster" and _roster_view != null:
		_roster_view.focus_initial()
	elif _current == "scouts" and _scouts_view != null:
		_scouts_view.focus_initial()


func _crumb_label(view: String) -> String:
	if view == "roster":
		return UiText.t("career.office.youth_academy.title")
	if view == "scouts":
		return UiText.t("career.office.youth_scouts.title")
	return str(CRUMBS.get(view, UiText.upper(view)))


func _apply_locale() -> void:
	_refresh_landing()
	if _roster_view != null and _roster_view.has_method("_apply_locale"):
		_roster_view.call("_apply_locale")
	if _scouts_view != null and _scouts_view.has_method("_apply_locale"):
		_scouts_view.call("_apply_locale")
	view_changed.emit()


func breadcrumb(view := _current) -> Array[String]:
	if view == "hub":
		return []
	return [UiText.t("menu.career"), UiText.t("career.academy.crumb.academy"), _crumb_label(view)]


func hints() -> Array:
	if _current == "roster" and _roster_view != null:
		return _roster_view.hints()
	if _current == "scouts" and _scouts_view != null:
		return _scouts_view.hints()
	var nav := _ui_nav()
	var gamepad: bool = nav != null and bool(nav.call("using_gamepad"))
	return [
		{"keys": ["LB", "RB"] if gamepad else ["Q", "E"], "label": UiText.t("hints.tabs")},
		{"keys": ["A"] if gamepad else ["ENTER"], "label": UiText.t("hints.open")},
		{"keys": ["B"] if gamepad else ["ESC"], "label": UiText.t("career.hub.hint.centre")},
	]


func status() -> String:
	if _current == "roster" and _roster_view != null:
		return _roster_view.status()
	if _current == "scouts" and _scouts_view != null:
		return _scouts_view.status()
	return ""


func status_error() -> bool:
	if _current == "roster" and _roster_view != null:
		return _roster_view.status_error()
	if _current == "scouts" and _scouts_view != null:
		return _scouts_view.status_error()
	return false


func refresh() -> void:
	_refresh_landing()


func academy_tile() -> BentoTile:
	return _academy_tile


func scouts_tile() -> BentoTile:
	return _scouts_tile


func roster_view() -> CareerYouthRosterView:
	return _roster_view


func scouts_view() -> CareerYouthScoutsView:
	return _scouts_view


# Build ----------------------------------------------------------------------

func _build() -> void:
	_landing = Control.new()
	_landing.name = "Hub"
	add_child(_landing)

	_academy_tile = BentoTile.new()
	_academy_tile.name = "YouthAcademyTile"
	_academy_tile.title = UiText.t("career.office.youth_academy.title")
	_academy_tile.subtitle = UiText.t("career.office.youth_academy.sub")
	_academy_tile.glyph_name = "layers"
	_academy_tile.hero = true
	_academy_tile.pressed.connect(func() -> void: _show("roster", {}))
	_academy_tile.focus_entered.connect(func() -> void: set_deferred("_shell_focused", false))
	_landing.add_child(_academy_tile)

	_scouts_tile = BentoTile.new()
	_scouts_tile.name = "YouthScoutsTile"
	_scouts_tile.title = UiText.t("career.office.youth_scouts.title")
	_scouts_tile.subtitle = UiText.t("career.academy.scouts.sub")
	_scouts_tile.glyph_name = "globe"
	_scouts_tile.pressed.connect(func() -> void: _show("scouts", {}))
	_scouts_tile.focus_entered.connect(func() -> void: set_deferred("_shell_focused", false))
	_landing.add_child(_scouts_tile)

	_roster_view = CareerYouthRosterView.new()
	_roster_view.name = "RosterView"
	_roster_view.visible = false
	_roster_view.closed.connect(_on_sub_closed)
	_roster_view.changed.connect(_on_sub_changed)
	_roster_view.state_changed.connect(func() -> void: view_changed.emit())
	add_child(_roster_view)

	_scouts_view = CareerYouthScoutsView.new()
	_scouts_view.name = "ScoutsView"
	_scouts_view.visible = false
	_scouts_view.closed.connect(_on_sub_closed)
	_scouts_view.changed.connect(_on_sub_changed)
	_scouts_view.state_changed.connect(func() -> void: view_changed.emit())
	add_child(_scouts_view)


func _layout() -> void:
	if _landing == null or size.x <= 0.0 or size.y <= 0.0:
		return
	_landing.position = Vector2.ZERO
	_landing.size = size
	var half_w := floorf((size.x - GAP) * 0.5)
	_academy_tile.set_base_rect(Rect2(0.0, 0.0, half_w, size.y), Vector2(0.0, -UiTokens.SELECTED_PUSH))
	_scouts_tile.set_base_rect(Rect2(half_w + GAP, 0.0, size.x - half_w - GAP, size.y),
		Vector2(0.0, -UiTokens.SELECTED_PUSH))

	_roster_view.position = Vector2.ZERO
	_roster_view.size = size
	_scouts_view.position = Vector2.ZERO
	_scouts_view.size = size


func _refresh_landing() -> void:
	if _career == null or _catalog == null or _academy_tile == null:
		return
	var ya := CareerYouthAcademy.summary(_career, _catalog)
	var ys := CareerYouthScouting.summary(_career)
	var ready := int(ya.get("ready", 0))
	var ya_sub := UiText.t("career.office.youth.players_count", {
		"count": int(ya.get("count", 0)),
		"max": int(ya.get("max", 16)),
	})
	var ya_meta := UiText.t("career.office.youth.ready_promote", {"count": ready}) if ready > 0 \
		else UiText.t("career.office.youth.promote_at_16")
	_academy_tile.set_copy(UiText.t("career.office.youth_academy.title"), ya_sub, ya_meta)
	_academy_tile.set_badge(UiText.t("career.office.youth.ultimatum") if bool(ya.get("has_ultimatum", false)) else "")

	var ys_sub := UiText.t("career.office.youth.scouts_count", {
		"count": int(ys.get("scouts", 0)),
		"max": int(ys.get("max_scouts", 3)),
	})
	var active := int(ys.get("active_missions", 0))
	var ys_meta := UiText.plural("career.academy.active_assignments", active) if active > 0 \
		else UiText.t("career.academy.no_assignments")
	var unread := int(ys.get("unread", 0))
	_scouts_tile.set_copy(UiText.t("career.office.youth_scouts.title"), ys_sub, ys_meta)
	_scouts_tile.set_badge("" if unread == 0 else UiText.t("career.hub.badge.new", {"count": unread}))


func _screen_for(view: String) -> Control:
	if view == "roster":
		return _roster_view
	if view == "scouts":
		return _scouts_view
	return _landing


func _is_instant() -> bool:
	var tr := get_node_or_null("/root/UiTransition")
	return tr != null and bool(tr.get("instant"))


func _show(view: String, payload: Dictionary) -> void:
	if not _open or _busy:
		return
	var target := view if view in ["hub", "roster", "scouts"] else "hub"
	var next := _screen_for(target)
	var previous := _screen_for(_current)
	if previous != null and not previous.visible:
		previous = null
	if previous == next and next != null and next.visible:
		if target == "hub":
			_refresh_landing()
		elif target == "roster":
			_roster_view.open(_career, _catalog, payload)
		elif target == "scouts":
			_scouts_view.open(_career, _catalog, payload)
		_layout()
		view_changed.emit()
		call_deferred("focus_initial")
		return

	_busy = true
	view_opening.emit(target)
	var swap := func() -> void:
		if previous != null and previous != next:
			previous.visible = false
			previous.modulate.a = 1.0
			previous.scale = Vector2.ONE
		_current = target
		_landing.visible = target == "hub"
		if target == "hub":
			_roster_view.close()
			_scouts_view.close()
			_refresh_landing()
		elif target == "roster":
			_scouts_view.close()
			_roster_view.open(_career, _catalog, payload)
		elif target == "scouts":
			_roster_view.close()
			_scouts_view.open(_career, _catalog, payload)
		_layout()
		if next != null:
			next.visible = true
			next.modulate.a = 1.0
			next.scale = Vector2.ONE

	if _is_instant() or previous == null or next == null or not is_inside_tree():
		swap.call()
		_busy = false
		view_changed.emit()
		call_deferred("focus_initial")
		return

	if _view_tween != null:
		_view_tween.kill()
	previous.pivot_offset = previous.size * 0.5
	var out := create_tween().set_parallel(true)
	out.set_trans(Tween.TRANS_QUAD).set_ease(Tween.EASE_IN)
	out.tween_property(previous, "modulate:a", 0.0, UiTokens.SCREEN_OUT)
	out.tween_property(previous, "scale", Vector2(0.96, 0.96), UiTokens.SCREEN_OUT)
	_view_tween = out
	out.finished.connect(func() -> void:
		if not _open:
			_busy = false
			return
		swap.call()
		if not _shell_focused:
			focus_initial()
		next.pivot_offset = next.size * 0.5
		next.modulate.a = 0.0
		next.scale = Vector2(0.96, 0.96)
		var enter := create_tween().set_parallel(true)
		enter.set_trans(Tween.TRANS_CUBIC).set_ease(Tween.EASE_OUT)
		enter.tween_property(next, "modulate:a", 1.0, UiTokens.SCREEN_IN)
		enter.tween_property(next, "scale", Vector2.ONE, UiTokens.SCREEN_IN)
		_view_tween = enter
		enter.finished.connect(func() -> void:
			_busy = false
			if _open:
				view_changed.emit()))


func _on_sub_closed() -> void:
	_suppress_next = true
	_show("hub", {})
	call_deferred("_clear_suppress")


func _clear_suppress() -> void:
	_suppress_next = false


func _on_sub_changed() -> void:
	_refresh_landing()
	changed.emit()


# Landing input --------------------------------------------------------------

func _connect_nav() -> void:
	var nav := _ui_nav()
	if nav == null:
		return
	nav.moved.connect(_on_nav_moved)
	nav.confirmed.connect(_on_nav_confirmed)
	nav.cancelled.connect(_on_nav_cancelled)


func _on_nav_moved(direction: Vector2i) -> void:
	if not _open or not is_visible_in_tree() or _current != "hub" or _shell_focused:
		return
	if _suppress_next:
		_suppress_next = false
		return
	var owner := get_viewport().gui_get_focus_owner()
	if owner != _academy_tile and owner != _scouts_tile:
		_academy_tile.grab_focus()
		return
	if direction == Vector2i.UP:
		edge_requested.emit(Vector2i.UP)
		return
	if direction == Vector2i.LEFT:
		if owner == _scouts_tile:
			_academy_tile.grab_focus()
		else:
			edge_requested.emit(Vector2i.LEFT)
	elif direction == Vector2i.RIGHT:
		if owner == _academy_tile:
			_scouts_tile.grab_focus()
		else:
			edge_requested.emit(Vector2i.RIGHT)


func _on_nav_confirmed() -> void:
	if not _open or not is_visible_in_tree() or _current != "hub" or _shell_focused:
		return
	if _suppress_next:
		_suppress_next = false
		return
	var owner := get_viewport().gui_get_focus_owner()
	if owner == _academy_tile:
		_show("roster", {})
	elif owner == _scouts_tile:
		_show("scouts", {})


func _on_nav_cancelled() -> void:
	if not _open or not is_visible_in_tree() or _current != "hub" or _shell_focused:
		return
	if _suppress_next:
		_suppress_next = false
		return
	exit_requested.emit()


func _ui_nav() -> Node:
	return get_node_or_null("/root/UiNav")
