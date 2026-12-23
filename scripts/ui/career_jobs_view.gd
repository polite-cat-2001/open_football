class_name CareerJobsView
extends Control
# OFFICE > BROWSE JOBS sub-screen:
# - OFFERS: incoming managerial offers with Accept / Decline.
# - APPLY TO CLUB: New Career / Quick Match style TeamPanel picker
#   (Country / Club / League with flag, crest, league logo, stars & ATT/MID/DEF)
#   paired with club overview, prestige, top-11 OVR, chance badge, and always-
#   enabled Submit Application.
# - APPLICATIONS: up to 3 active applications with Withdraw.
# - Animated UiTabBar marker (280 ms) + directional slide+fade tab transitions.
# - Always-accessible RESIGN FROM CLUB while employed.

signal closed
signal changed
signal state_changed
signal club_switched
signal retention_requested(context: Dictionary)

const TABS: Array[String] = ["OFFERS", "APPLY TO CLUB", "APPLICATIONS"]
const TAB_IDS: Array[String] = ["offers", "apply", "applications"]
const FIELD_ORDER: Array[String] = ["country", "team", "competition"]
const GAP := 10.0
const TAB_H := 48.0

const COL_DARK := UiTokens.FOCUS_FILL
const COL_PANEL := UiTokens.TILE
const COL_CARD := Color(0.113725, 0.129412, 0.219608, 0.055)
const COL_POS := UiTokens.MARK_WIN
const COL_NEG := UiTokens.MARK_LOSS
const COL_ACCENT := UiTokens.FOCUS_FILL
const COL_AMBER := UiTokens.MARK_WARN
const COL_SLATE := UiTokens.INK_2

var _career: Career
var _catalog: TeamCatalog
var _open := false
var _tab := 0
var _snap: Dictionary = {}
var _status := ""
var _status_error := false

# Offers state
var _offer_idx := 0
var _offer_btn := 0 # 0=ACCEPT, 1=DECLINE

# Apply state (TeamPanel: Country -> Team -> Competition, matching New Career)
var _countries: Array = []
var _leagues: Array = []
var _clubs: Array = []
var _country_idx := 0
var _league_idx := 0
var _club_idx := 0
var _focus_field := "team"
var _ovr_cache := {}
var _squad_meta_cache := {}

# Applications state
var _app_idx := 0

# Tab transition state
var _tab_tween: Tween
var _switching := false
var _last_offers_badge := -1
var _last_apps_badge := -1

# Child nodes
var _tab_bar: UiTabBar
var _stage: Control
var _canvas: _JobsCanvas
var _team_panel: TeamPanel

# Interactive rects (in _stage local coordinates)
var _content_rect := Rect2()
var _resign_rect := Rect2()
var _team_panel_rect := Rect2()
var _list_rects: Array[Rect2] = []
var _primary_btn_rect := Rect2()
var _secondary_btn_rect := Rect2()


func _tab_labels() -> Array[String]:
	return [
		UiText.t("career.jobs.tab.offers"),
		UiText.t("career.jobs.tab.apply"),
		UiText.t("career.jobs.tab.applications"),
	]


func _apply_locale() -> void:
	if _tab_bar != null:
		_tab_bar.set_labels(_tab_labels())
		_tab_bar.fit_width(false)
	_refresh_team_panel()
	_redraw_all()


func _ready() -> void:
	mouse_filter = Control.MOUSE_FILTER_STOP
	focus_mode = Control.FOCUS_NONE

	_tab_bar = UiTabBar.new()
	_tab_bar.name = "JobsTabs"
	_tab_bar.setup(_tab_labels())
	_tab_bar.tab_selected.connect(_on_tab_selected)
	add_child(_tab_bar)

	_stage = Control.new()
	_stage.name = "TabStage"
	_stage.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(_stage)

	_canvas = _JobsCanvas.new()
	_canvas.name = "JobsCanvas"
	_canvas.owner_view = self
	_canvas.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_stage.add_child(_canvas)

	_team_panel = TeamPanel.new()
	_team_panel.name = "ApplyTeamPanel"
	_team_panel.visible = false
	_stage.add_child(_team_panel)

	_connect_nav()
	resized.connect(_layout)
	call_deferred("_layout")


func open(career: Career, catalog: TeamCatalog, payload: Dictionary = {}) -> void:
	_career = career
	_catalog = catalog
	_open = true
	visible = true
	_status = ""
	_status_error = false
	_kill_tab_tween()
	var sub := str(payload.get("subtab", "offers")).to_lower()
	var idx := TAB_IDS.find(sub)
	_tab = idx if idx >= 0 else 0
	_tab_bar.select_tab(_tab, false)
	_offer_idx = 0
	_offer_btn = 0
	_app_idx = 0
	_focus_field = "team"
	_ovr_cache.clear()
	_squad_meta_cache.clear()
	_load_countries()
	refresh()
	_layout()
	_sync_stage_visibility()
	state_changed.emit()


func close() -> void:
	_open = false
	_kill_tab_tween()
	visible = false


func refresh() -> void:
	if _career == null:
		return
	_snap = CareerJobs.snapshot(_career, _catalog)
	var offers: Array = _snap.get("offers", [])
	var apps: Array = _snap.get("applications", [])
	_offer_idx = clampi(_offer_idx, 0, maxi(0, offers.size() - 1))
	_app_idx = clampi(_app_idx, 0, maxi(0, apps.size() - 1))
	var off_n := offers.size()
	var app_n := apps.size()
	if off_n != _last_offers_badge or app_n != _last_apps_badge:
		_last_offers_badge = off_n
		_last_apps_badge = app_n
		_tab_bar.set_badge(0, off_n)
		_tab_bar.set_badge(2, app_n)
		_tab_bar.fit_width(false)
	if not _leagues.is_empty():
		_load_clubs(false)
	_refresh_team_panel()
	_sync_stage_visibility()
	_redraw_all()


func focus_initial() -> void:
	if get_viewport() != null:
		get_viewport().gui_release_focus()
	_redraw_all()


func active_tab() -> String:
	return TAB_IDS[_tab]


func switch_tab(tab_name: String) -> void:
	var idx := TAB_IDS.find(tab_name.to_lower())
	if idx >= 0:
		_on_tab_selected(idx)


func status() -> String:
	return _status


func status_error() -> bool:
	return _status_error


func hints() -> Array:
	var nav := _ui_nav()
	var gp: bool = nav != null and bool(nav.call("using_gamepad"))
	var out: Array = [
		{"keys": ["LB", "RB"] if gp else ["Q", "E"], "label": UiText.t("career.finances.hint.sections")},
	]
	if _tab == 0:
		out.append({"keys": ["A"] if gp else ["ENTER"], "label": UiText.t("career.jobs.hint.accept_decline")})
	elif _tab == 1:
		out.append({"keys": ["↑", "↓"], "label": UiText.t("career.jobs.hint.browse_fields")})
		out.append({"keys": ["←", "→"], "label": UiText.t("hints.change")})
		out.append({"keys": ["A"] if gp else ["ENTER"], "label": UiText.t("career.jobs.hint.submit")})
	else:
		out.append({"keys": ["A"] if gp else ["ENTER"], "label": UiText.t("career.jobs.hint.withdraw")})
	if _career != null and not CareerJobs.is_unemployed(_career):
		out.append({"keys": ["Y"] if gp else ["R"], "label": UiText.t("career.jobs.hint.resign")})
	out.append({"keys": ["B"] if gp else ["ESC"], "label": UiText.t("career.board.hint.office")})
	return out


# Programmatic actions (also used by UI buttons & headless tests) ------------

func select_country(country_id: int) -> bool:
	for i in range(_countries.size()):
		if int((_countries[i] as Dictionary).get("id", -1)) == country_id:
			_select_country_idx(i)
			return true
	return false


func select_league(league_id: String) -> bool:
	for i in range(_leagues.size()):
		if str((_leagues[i] as Dictionary).get("id", "")) == league_id:
			_select_league_idx(i)
			return true
	return false


func select_club(club_id: String) -> bool:
	for i in range(_clubs.size()):
		if str((_clubs[i] as Dictionary).get("id", "")) == str(club_id):
			_select_club_idx(i)
			return true
	return false


func selected_apply_club() -> Dictionary:
	if _clubs.is_empty():
		return {}
	return _clubs[clampi(_club_idx, 0, _clubs.size() - 1)]


func submit_selected_application() -> Dictionary:
	var club := selected_apply_club()
	if club.is_empty():
		_set_status(UiText.t("career.jobs.status.select_club"), true)
		return {"ok": false, "error": "no club selected"}
	var res := CareerJobs.submit_application(_career, _catalog, str(club.get("id", "")))
	if bool(res.get("ok", false)):
		_set_status(UiText.t("career.jobs.status.submitted", {
			"club": UiText.ltr_isolate(str(club.get("name", ""))),
		}), false)
		refresh()
		changed.emit()
	else:
		var err := UiText.resolve_record(res, "error")
		_set_status(err if not err.is_empty() else UiText.t("career.jobs.status.submit_failed"), true)
	return res


func withdraw_selected_application() -> Dictionary:
	var apps: Array = _snap.get("applications", [])
	if apps.is_empty():
		return {"ok": false, "error": "no active applications"}
	var app: Dictionary = apps[clampi(_app_idx, 0, apps.size() - 1)]
	var res := CareerJobs.withdraw_application(_career, str(app.get("id", "")))
	if bool(res.get("ok", false)):
		_set_status(UiText.t("career.jobs.status.withdrew", {
			"club": UiText.ltr_isolate(str(app.get("club_name", ""))),
		}), false)
		refresh()
		changed.emit()
	else:
		var err := UiText.resolve_record(res, "error")
		_set_status(err if not err.is_empty() else UiText.t("career.jobs.status.withdraw_failed"), true)
	return res


var _switching_club := false


func _accept_selected_offer_async() -> void:
	if _switching_club:
		return
	var offers: Array = _snap.get("offers", [])
	if offers.is_empty():
		return
	var offer: Dictionary = offers[clampi(_offer_idx, 0, offers.size() - 1)]
	if CareerJobs.needs_retention_offer(_career):
		var ret := CareerJobs.build_retention_offer(_career)
		retention_requested.emit({
			"kind": "offer",
			"offer": offer.duplicate(true),
			"offer_id": str(offer.get("id", "")),
			"club_id": str(offer.get("club_id", "")),
			"club_name": str(offer.get("club_name", "")),
			"retention": ret,
		})
		return
	_switching_club = true
	var busy := get_node_or_null("/root/UiBusy")
	var tok := -1
	if busy != null:
		tok = int(busy.call("begin", -1, Color(-1.0, 0.0, 0.0, 0.0), true))
	var res := await CareerJobs.switch_club_async(
		get_tree(), _career, _catalog, str(offer.get("club_id", "")), offer)
	if busy != null and tok >= 0:
		busy.call("end", tok)
	_switching_club = false
	if not is_inside_tree():
		return
	if bool(res.get("ok", false)):
		_set_status(UiText.t("career.jobs.note.joined_club", {
			"club": UiText.ltr_isolate(str(offer.get("club_name", ""))),
		}), false)
		refresh()
		club_switched.emit()
		changed.emit()
	else:
		var err := UiText.resolve_record(res, "error")
		_set_status(err if not err.is_empty() else UiText.t("career.jobs.status.accept_failed"), true)


func accept_selected_offer() -> Dictionary:
	var offers: Array = _snap.get("offers", [])
	if offers.is_empty():
		return {"ok": false, "error": "no active offers"}
	var offer: Dictionary = offers[clampi(_offer_idx, 0, offers.size() - 1)]
	if CareerJobs.needs_retention_offer(_career):
		var ret := CareerJobs.build_retention_offer(_career)
		retention_requested.emit({
			"kind": "offer",
			"offer": offer.duplicate(true),
			"offer_id": str(offer.get("id", "")),
			"club_id": str(offer.get("club_id", "")),
			"club_name": str(offer.get("club_name", "")),
			"retention": ret,
		})
		return {"ok": true, "needs_retention_confirm": true, "retention": ret}
	var res := CareerJobs.switch_club(_career, _catalog, str(offer.get("club_id", "")), offer)
	if bool(res.get("ok", false)):
		_set_status(UiText.t("career.jobs.note.joined_club", {
			"club": UiText.ltr_isolate(str(offer.get("club_name", ""))),
		}), false)
		refresh()
		club_switched.emit()
		changed.emit()
	else:
		var err := UiText.resolve_record(res, "error")
		_set_status(err if not err.is_empty() else UiText.t("career.jobs.status.accept_failed"), true)
	return res


func decline_selected_offer() -> Dictionary:
	var offers: Array = _snap.get("offers", [])
	if offers.is_empty():
		return {"ok": false, "error": "no active offers"}
	var offer: Dictionary = offers[clampi(_offer_idx, 0, offers.size() - 1)]
	var res := CareerJobs.decline_offer(_career, str(offer.get("id", "")))
	if bool(res.get("ok", false)):
		_set_status(UiText.t("career.jobs.status.declined", {
			"club": UiText.ltr_isolate(str(offer.get("club_name", ""))),
		}), false)
		refresh()
		changed.emit()
	else:
		var err := UiText.resolve_record(res, "error")
		_set_status(err if not err.is_empty() else UiText.t("career.jobs.status.decline_failed"), true)
	return res


func request_resign() -> void:
	if _career == null or CareerJobs.is_unemployed(_career):
		return
	var needs_ret := CareerJobs.needs_retention_offer(_career)
	var ctx := {
		"kind": "resign",
		"needs_retention": needs_ret,
		"mid_season": not CareerSeason.next_fixture(_career).is_empty(),
	}
	if needs_ret:
		ctx["retention"] = CareerJobs.build_retention_offer(_career)
	retention_requested.emit(ctx)


# TeamPanel data loading (matching CareerNew) --------------------------------

func _load_countries() -> void:
	_countries = []
	_leagues = []
	_clubs = []
	if _catalog == null:
		return
	for c in _catalog.countries():
		if c is Dictionary:
			_countries.append(c)
	if _countries.is_empty():
		return
	# Start on the current club's country (or England / first available) for quick browsing.
	var start_country_id := -1
	if _career != null and not CareerJobs.is_unemployed(_career) and _career.club_id.is_valid_int():
		var cur_club := _catalog.career_club(int(_career.club_id))
		start_country_id = int(cur_club.get("country_id", -1))
	_country_idx = 0
	if start_country_id > 0:
		for i in range(_countries.size()):
			if int((_countries[i] as Dictionary).get("id", -1)) == start_country_id:
				_country_idx = i
				break
	_load_leagues()


func _select_country_idx(index: int) -> void:
	if _countries.is_empty():
		return
	_country_idx = posmod(index, _countries.size())
	_load_leagues()
	_refresh_team_panel()
	_redraw_all()


func _load_leagues() -> void:
	_leagues = []
	_clubs = []
	if _catalog == null or _countries.is_empty():
		return
	var cid := int((_countries[_country_idx] as Dictionary).get("id", 0))
	for l in _catalog.leagues_for_country(cid):
		if l is Dictionary and str(l.get("name", "")) != TeamCatalog.NATIONAL_LEAGUE_NAME:
			_leagues.append(l)
	_league_idx = 0
	_load_clubs(true)


func _select_league_idx(index: int) -> void:
	if _leagues.is_empty():
		return
	_league_idx = posmod(index, _leagues.size())
	_load_clubs(true)
	_refresh_team_panel()
	_redraw_all()


func _load_clubs(reset_index := true) -> void:
	_clubs = []
	if _catalog == null or _leagues.is_empty():
		return
	var lid := str((_leagues[clampi(_league_idx, 0, _leagues.size() - 1)] as Dictionary).get("id", ""))
	var own_id := "" if _career == null or CareerJobs.is_unemployed(_career) else _career.club_id
	for t in _catalog.all_teams_for_league(lid):
		if not (t is Dictionary):
			continue
		if not own_id.is_empty() and str(t.get("id", "")) == own_id:
			continue
		_clubs.append(t)
	if reset_index:
		_club_idx = 0
	else:
		_club_idx = clampi(_club_idx, 0, maxi(0, _clubs.size() - 1))


func _select_club_idx(index: int) -> void:
	if _clubs.is_empty():
		return
	_club_idx = posmod(index, _clubs.size())
	_refresh_team_panel()
	_redraw_all()


func _refresh_team_panel() -> void:
	if _team_panel == null or _catalog == null:
		return
	var country: Dictionary = _countries[_country_idx] if not _countries.is_empty() else {}
	var league: Dictionary = _leagues[_league_idx] if not _leagues.is_empty() else {}
	var club: Dictionary = _clubs[_club_idx] if not _clubs.is_empty() else {}
	var team := _catalog.team_by_id(int(club.get("id", 0))) if not club.is_empty() else {}
	var rating := _catalog.load_team_rating(int(club.get("id", 0))) if not club.is_empty() else {}
	var country_entry := country.duplicate()
	country_entry["texture"] = UiAssets.usable_texture(UiAssets.country_flag(country)) if not country.is_empty() else null
	var league_entry := league.duplicate()
	league_entry["texture"] = UiAssets.usable_texture(UiAssets.league_logo(league)) if not league.is_empty() else null
	var team_entry := team.duplicate()
	team_entry["texture"] = UiAssets.usable_texture(UiAssets.team_logo(team)) if not team.is_empty() else null
	_team_panel.setup({
		"label": "",
		"owner": "",
		"ready": false,
		"live": true,
		"focus": _focus_field,
		"choices": {
			"country": _countries.size(),
			"competition": _leagues.size(),
			"team": _clubs.size(),
		},
		"country": country_entry,
		"competition": league_entry,
		"team": team_entry,
		"rating": rating,
	})
	_team_panel.set_focus(_focus_field)


func _club_meta(club_id: String) -> Dictionary:
	if _squad_meta_cache.has(club_id):
		return _squad_meta_cache[club_id]
	var info := {
		"ovr": 65,
		"squad_size": 0,
		"avg_age": 0.0,
		"value": 0,
		"stadium": "",
		"seats": 0,
	}
	if _catalog != null and club_id.is_valid_int():
		var roster := CareerSquad.roster(_catalog, _career, int(club_id), false)
		info["ovr"] = int(roundf(CareerSeason.squad_strength(roster)))
		info["squad_size"] = roster.size()
		var age_sum := 0.0
		var val_sum := 0
		for p in roster:
			age_sum += float(p.get("age", 24))
			val_sum += int(p.get("market_value", 0))
		if not roster.is_empty():
			info["avg_age"] = age_sum / float(roster.size())
		info["value"] = val_sum
		var full := _catalog.career_club(int(club_id))
		info["stadium"] = str(full.get("stadium_name", ""))
		info["seats"] = int(full.get("stadium_seats", 0))
	_squad_meta_cache[club_id] = info
	return info


# Layout & Animated Tab Switching --------------------------------------------

func _layout() -> void:
	if size.x <= 0.0 or size.y <= 0.0:
		return
	if _tab_bar != null:
		_tab_bar.position = Vector2.ZERO
		_tab_bar.fit_width(false)
	_resign_rect = Rect2(size.x - 248.0, 2.0, 248.0, TAB_H - 4.0)
	_content_rect = Rect2(0.0, TAB_H + GAP, size.x, maxf(100.0, size.y - TAB_H - GAP))
	if _stage != null:
		_stage.position = _content_rect.position
		_stage.size = _content_rect.size
	if _canvas != null:
		_canvas.position = Vector2.ZERO
		_canvas.size = _content_rect.size
	if _team_panel != null:
		var scale_f := clampf(_content_rect.size.y / UiTokens.TEAM_PANEL_H, 0.45, 1.0)
		var scaled_w := roundf(UiTokens.TEAM_PANEL_W * scale_f)
		var scaled_h := roundf(UiTokens.TEAM_PANEL_H * scale_f)
		_team_panel.position = Vector2(0.0, 0.0)
		_team_panel.size = Vector2(UiTokens.TEAM_PANEL_W, UiTokens.TEAM_PANEL_H)
		_team_panel.scale = Vector2(scale_f, scale_f)
		_team_panel_rect = Rect2(0.0, 0.0, scaled_w, scaled_h)
	_redraw_all()


func _sync_stage_visibility() -> void:
	if _team_panel != null:
		_team_panel.visible = (_tab == 1)


func _kill_tab_tween() -> void:
	_switching = false
	if _tab_tween != null and _tab_tween.is_valid():
		_tab_tween.kill()
	_tab_tween = null
	if _stage != null:
		_stage.modulate.a = 1.0
		_stage.position = _content_rect.position


func _on_tab_selected(index: int) -> void:
	var next_tab := clampi(index, 0, TABS.size() - 1)
	if next_tab == _tab:
		_tab_bar.select_tab(_tab, false)
		return
	var dir := 1 if next_tab > _tab else -1
	_tab_bar.select_tab(next_tab, false)
	var tr := get_node_or_null("/root/UiTransition")
	var instant := tr != null and bool(tr.get("instant"))
	if instant or not is_inside_tree() or not visible or _stage == null:
		_tab = next_tab
		refresh()
		state_changed.emit()
		return
	_kill_tab_tween()
	_switching = true
	var base_pos := _content_rect.position
	_tab_tween = create_tween()
	_tab_tween.set_parallel(true)
	_tab_tween.tween_property(_stage, "modulate:a", 0.0, 0.09) \
		.set_trans(Tween.TRANS_QUAD).set_ease(Tween.EASE_IN)
	_tab_tween.tween_property(_stage, "position:x", base_pos.x - 24.0 * float(dir), 0.09) \
		.set_trans(Tween.TRANS_QUAD).set_ease(Tween.EASE_IN)
	_tab_tween.chain().tween_callback(func() -> void:
		_tab = next_tab
		refresh()
		state_changed.emit()
		_stage.position.x = base_pos.x + 42.0 * float(dir)
	)
	_tab_tween.chain().set_parallel(true)
	_tab_tween.tween_property(_stage, "modulate:a", 1.0, 0.20) \
		.set_trans(Tween.TRANS_CUBIC).set_ease(Tween.EASE_OUT)
	_tab_tween.tween_property(_stage, "position:x", base_pos.x, 0.20) \
		.set_trans(Tween.TRANS_CUBIC).set_ease(Tween.EASE_OUT)
	_tab_tween.chain().tween_callback(func() -> void:
		_switching = false
	)


func _redraw_all() -> void:
	queue_redraw()
	if _canvas != null:
		_canvas.queue_redraw()


# Input ----------------------------------------------------------------------

func _connect_nav() -> void:
	var nav := _ui_nav()
	if nav == null:
		return
	nav.moved.connect(_on_nav_moved)
	nav.confirmed.connect(_on_nav_confirmed)
	nav.cancelled.connect(_on_nav_cancelled)
	nav.tab_previous.connect(_on_nav_tab_prev)
	nav.tab_next.connect(_on_nav_tab_next)


func _input(event: InputEvent) -> void:
	if not _open or not is_visible_in_tree():
		return
	var nav := _ui_nav()
	if nav != null and bool(nav.call("is_modal")):
		return
	if event is InputEventKey:
		var ke := event as InputEventKey
		if ke.pressed and not ke.echo:
			if ke.keycode == KEY_Q:
				get_viewport().set_input_as_handled()
				_on_nav_tab_prev()
			elif ke.keycode == KEY_E:
				get_viewport().set_input_as_handled()
				_on_nav_tab_next()
			elif ke.keycode == KEY_R and _career != null and not CareerJobs.is_unemployed(_career):
				get_viewport().set_input_as_handled()
				request_resign()
	elif event is InputEventJoypadButton:
		var jb := event as InputEventJoypadButton
		if jb.pressed and jb.button_index == JOY_BUTTON_Y \
				and _career != null and not CareerJobs.is_unemployed(_career):
			get_viewport().set_input_as_handled()
			request_resign()


func _gui_input(event: InputEvent) -> void:
	if not _open or not is_visible_in_tree():
		return
	if event is InputEventMouseButton:
		var mb := event as InputEventMouseButton
		if mb.pressed and mb.button_index == MOUSE_BUTTON_LEFT:
			if _career != null and not CareerJobs.is_unemployed(_career) \
					and _resign_rect.has_point(mb.position):
				request_resign()
				return
			_handle_stage_click(mb.position - _content_rect.position)
		elif mb.pressed and (mb.button_index == MOUSE_BUTTON_WHEEL_UP or mb.button_index == MOUSE_BUTTON_WHEEL_DOWN):
			var d := -1 if mb.button_index == MOUSE_BUTTON_WHEEL_UP else 1
			if _tab == 1:
				var local_p := mb.position - _content_rect.position
				var fld := _field_at_point(local_p)
				if not fld.is_empty():
					_focus_field = fld
					_cycle_apply_field(d)
			elif _tab == 0:
				_step_offer(d)
			else:
				_step_app(d)


func _field_at_point(pos: Vector2) -> String:
	if not _team_panel_rect.has_point(pos):
		return ""
	var rel_y := (pos.y - _team_panel_rect.position.y) / maxf(1.0, _team_panel_rect.size.y)
	if rel_y < UiTokens.TEAM_BLOCK_COUNTRY_RATIO:
		return "country"
	if rel_y > 1.0 - UiTokens.TEAM_BLOCK_COMPETITION_RATIO:
		return "competition"
	return "team"


func _handle_stage_click(pos: Vector2) -> void:
	if _tab == 0:
		for i in range(_list_rects.size()):
			if _list_rects[i].has_point(pos):
				_offer_idx = i
				_redraw_all()
				return
		if _primary_btn_rect.has_point(pos):
			_accept_selected_offer_async()
		elif _secondary_btn_rect.has_point(pos):
			decline_selected_offer()
	elif _tab == 1:
		var fld := _field_at_point(pos)
		if not fld.is_empty():
			_focus_field = fld
			var delta := -1 if pos.x < _team_panel_rect.position.x + _team_panel_rect.size.x * 0.5 else 1
			_cycle_apply_field(delta)
			return
		if _primary_btn_rect.has_point(pos):
			submit_selected_application()
	else:
		for i in range(_list_rects.size()):
			if _list_rects[i].has_point(pos):
				_app_idx = i
				_redraw_all()
				return
		if _primary_btn_rect.has_point(pos):
			withdraw_selected_application()


func _cycle_apply_field(delta: int) -> void:
	match _focus_field:
		"country":
			_select_country_idx(_country_idx + delta)
		"competition":
			_select_league_idx(_league_idx + delta)
		_:
			_select_club_idx(_club_idx + delta)


func _on_nav_tab_prev() -> void:
	if not _open or not is_visible_in_tree():
		return
	var nav := _ui_nav()
	if nav != null and bool(nav.call("is_modal")):
		return
	_on_tab_selected(posmod(_tab - 1, TABS.size()))


func _on_nav_tab_next() -> void:
	if not _open or not is_visible_in_tree():
		return
	var nav := _ui_nav()
	if nav != null and bool(nav.call("is_modal")):
		return
	_on_tab_selected(posmod(_tab + 1, TABS.size()))


func _on_nav_moved(dir: Vector2i) -> void:
	if not _open or not is_visible_in_tree():
		return
	var nav := _ui_nav()
	if nav != null and bool(nav.call("is_modal")):
		return
	if _tab == 0:
		if dir == Vector2i.UP:
			_step_offer(-1)
		elif dir == Vector2i.DOWN:
			_step_offer(1)
		elif dir == Vector2i.LEFT or dir == Vector2i.RIGHT:
			_offer_btn = 1 - _offer_btn
			_redraw_all()
	elif _tab == 1:
		if dir == Vector2i.UP or dir == Vector2i.DOWN:
			var idx := FIELD_ORDER.find(_focus_field)
			idx = clampi(idx + (-1 if dir == Vector2i.UP else 1), 0, FIELD_ORDER.size() - 1)
			_focus_field = FIELD_ORDER[idx]
			if _team_panel != null:
				_team_panel.set_focus(_focus_field)
			_redraw_all()
		elif dir == Vector2i.LEFT or dir == Vector2i.RIGHT:
			_cycle_apply_field(1 if dir == Vector2i.RIGHT else -1)
	else:
		if dir == Vector2i.UP:
			_step_app(-1)
		elif dir == Vector2i.DOWN:
			_step_app(1)


func _on_nav_confirmed() -> void:
	if not _open or not is_visible_in_tree():
		return
	var nav := _ui_nav()
	if nav != null and bool(nav.call("is_modal")):
		return
	if _tab == 0:
		if _offer_btn == 0:
			_accept_selected_offer_async()
		else:
			decline_selected_offer()
	elif _tab == 1:
		submit_selected_application()
	else:
		withdraw_selected_application()


func _on_nav_cancelled() -> void:
	if not _open or not is_visible_in_tree():
		return
	var nav := _ui_nav()
	if nav != null and bool(nav.call("is_modal")):
		return
	closed.emit()


func _step_offer(delta: int) -> void:
	var offers: Array = _snap.get("offers", [])
	if offers.is_empty():
		return
	_offer_idx = clampi(_offer_idx + delta, 0, offers.size() - 1)
	_redraw_all()


func _step_app(delta: int) -> void:
	var apps: Array = _snap.get("applications", [])
	if apps.is_empty():
		return
	_app_idx = clampi(_app_idx + delta, 0, apps.size() - 1)
	_redraw_all()


# Drawing --------------------------------------------------------------------

func _draw() -> void:
	if not visible or size.x <= 0.0 or size.y <= 0.0:
		return
	# Always-visible RESIGN button in top-right while employed (stays stationary during tab slides)
	if _career != null and not CareerJobs.is_unemployed(_career):
		draw_rect(_resign_rect, UiTokens.FOCUS_FILL, true)
		draw_rect(Rect2(_resign_rect.position.x, _resign_rect.position.y, 4.0, _resign_rect.size.y),
			UiTokens.RAIL, true)
		draw_string(UiTheme.barlow(700), Vector2(_resign_rect.position.x + 6.0, _resign_rect.position.y + 30.0),
			UiText.t("career.jobs.resign_btn"), HORIZONTAL_ALIGNMENT_CENTER, _resign_rect.size.x - 6.0, 18, UiTokens.FOCUS_INK)


func _draw_stage(canvas: Control) -> void:
	var area := Rect2(Vector2.ZERO, canvas.size)
	if area.size.x <= 0.0 or area.size.y <= 0.0:
		return
	_list_rects.clear()
	_primary_btn_rect = Rect2()
	_secondary_btn_rect = Rect2()

	if _tab == 0:
		_draw_offers(canvas, area)
	elif _tab == 1:
		_draw_apply_detail(canvas, area)
	else:
		_draw_applications(canvas, area)


func _draw_offers(c: Control, area: Rect2) -> void:
	var list_w := floorf(area.size.x * 0.54)
	var detail_x := list_w + GAP
	var detail_w := area.size.x - list_w - GAP
	c.draw_rect(Rect2(0.0, 0.0, list_w, area.size.y), COL_PANEL, true)
	c.draw_rect(Rect2(detail_x, 0.0, detail_w, area.size.y), COL_PANEL, true)

	var offers: Array = _snap.get("offers", [])
	if offers.is_empty():
		c.draw_string(UiTheme.barlow(700), Vector2(28.0, 52.0),
			UiText.t("career.jobs.offers.empty_title"), HORIZONTAL_ALIGNMENT_LEFT, list_w - 56.0, 26, UiTokens.INK)
		c.draw_string(UiTheme.inter(500), Vector2(28.0, 88.0),
			UiText.t("career.jobs.offers.empty_sub", {"date": str(_snap.get("next_window_date", ""))}),
			HORIZONTAL_ALIGNMENT_LEFT, list_w - 56.0, 16, UiTokens.INK_2)
		return

	var ry := 12.0
	for i in range(offers.size()):
		if ry + 78.0 > area.size.y - 8.0:
			break
		var o: Dictionary = offers[i]
		var r := Rect2(12.0, ry, list_w - 24.0, 74.0)
		_list_rects.append(r)
		var sel := i == _offer_idx
		c.draw_rect(r, COL_DARK if sel else COL_CARD, true)
		var ink := UiTokens.FOCUS_MARK if sel else UiTokens.INK
		var sub := UiTokens.FOCUS_INK_2 if sel else UiTokens.INK_2
		c.draw_string(UiTheme.barlow(700), Vector2(r.position.x + 18.0, r.position.y + 32.0),
			str(o.get("club_name", "")), HORIZONTAL_ALIGNMENT_LEFT, r.size.x - 190.0, 22, ink)
		c.draw_string(UiTheme.inter(500), Vector2(r.position.x + 18.0, r.position.y + 56.0),
			UiText.t("career.jobs.offers.row_sub", {
				"league": UiText.ltr_isolate(str(o.get("league_name", ""))),
				"prestige": int(o.get("prestige", 0)),
			}),
			HORIZONTAL_ALIGNMENT_LEFT, r.size.x - 190.0, 14, sub)
		c.draw_string(UiTheme.barlow(700), Vector2(r.end.x - 168.0, r.position.y + 32.0),
			UiText.format_money(int(o.get("salary", 0)), true),
			HORIZONTAL_ALIGNMENT_RIGHT, 152.0, 20, UiTokens.FOCUS_INK if sel else UiTokens.INK)
		c.draw_string(UiTheme.inter(500), Vector2(r.end.x - 168.0, r.position.y + 56.0),
			UiText.t("career.jobs.offers.exp", {"date": str(o.get("expires_at", ""))}),
			HORIZONTAL_ALIGNMENT_RIGHT, 152.0, 14, sub)
		ry += 82.0

	var sel_o: Dictionary = offers[clampi(_offer_idx, 0, offers.size() - 1)]
	var dx := detail_x + 28.0
	var dy := 36.0
	var dw := detail_w - 56.0
	var src_raw := str(sel_o.get("source", "offer")).to_lower()
	var src_key := "career.jobs.source." + src_raw
	var src_txt := UiText._lookup(UiText.locale(), src_key)
	if src_txt.is_empty():
		src_txt = UiText._lookup(UiText.FALLBACK, src_key)
	var src_lbl := src_txt if not src_txt.is_empty() else UiText.upper(src_raw)
	c.draw_string(UiTheme.inter(700), Vector2(dx, dy),
		UiText.t("career.jobs.offers.header", {"source": src_lbl}),
		HORIZONTAL_ALIGNMENT_LEFT, dw, 14, UiTokens.INK_2)
	c.draw_string(UiTheme.barlow(700), Vector2(dx, dy + 42.0),
		str(sel_o.get("club_name", "")), HORIZONTAL_ALIGNMENT_LEFT, dw, 34, UiTokens.INK)
	c.draw_string(UiTheme.inter(500), Vector2(dx, dy + 72.0),
		"%s  ·  %s" % [str(sel_o.get("league_name", "")), UiText.country(str(sel_o.get("country_name", "")))],
		HORIZONTAL_ALIGNMENT_LEFT, dw, 16, UiTokens.INK_2)

	var rows := [
		[UiText.t("career.board.kpi.prestige"), "%d / 100" % int(sel_o.get("prestige", 0))],
		[UiText.t("career.squad.finance.transfer_budget"), UiText.format_money(int(sel_o.get("transfer_budget", 0)))],
		[UiText.t("career.summary.weekly_salary"), UiText.format_money(int(sel_o.get("salary", 0)), true)],
		[UiText.t("career.jobs.offers.expires"), str(sel_o.get("expires_at", "—"))],
	]
	var row_y := dy + 114.0
	for pair in rows:
		c.draw_rect(Rect2(dx, row_y - 24.0, dw, 44.0), COL_CARD, true)
		c.draw_string(UiTheme.inter(600), Vector2(dx + 14.0, row_y + 4.0),
			str(pair[0]), HORIZONTAL_ALIGNMENT_LEFT, dw * 0.55, 14, UiTokens.INK_2)
		c.draw_string(UiTheme.barlow(700), Vector2(dx + 14.0, row_y + 5.0),
			str(pair[1]), HORIZONTAL_ALIGNMENT_RIGHT, dw - 28.0, 20, UiTokens.INK)
		row_y += 52.0

	var btn_y := area.size.y - 72.0
	var half_b := (dw - GAP) * 0.5
	_primary_btn_rect = Rect2(dx, btn_y, half_b, 50.0)
	_secondary_btn_rect = Rect2(dx + half_b + GAP, btn_y, dw - half_b - GAP, 50.0)
	c.draw_rect(_primary_btn_rect, UiTokens.FOCUS_FILL if _offer_btn == 0 else Color(UiTokens.INK, 0.10), true)
	c.draw_string(UiTheme.barlow(700), Vector2(_primary_btn_rect.position.x, _primary_btn_rect.position.y + 33.0),
		UiText.t("career.jobs.choice.accept"), HORIZONTAL_ALIGNMENT_CENTER, _primary_btn_rect.size.x, 20,
		UiTokens.FOCUS_MARK if _offer_btn == 0 else UiTokens.INK)
	c.draw_rect(_secondary_btn_rect, UiTokens.FOCUS_FILL if _offer_btn == 1 else Color(UiTokens.INK, 0.10), true)
	c.draw_string(UiTheme.barlow(700), Vector2(_secondary_btn_rect.position.x, _secondary_btn_rect.position.y + 33.0),
		UiText.t("career.jobs.choice.decline"), HORIZONTAL_ALIGNMENT_CENTER, _secondary_btn_rect.size.x, 20,
		UiTokens.FOCUS_MARK if _offer_btn == 1 else UiTokens.INK)


func _draw_apply_detail(c: Control, area: Rect2) -> void:
	# Left side is rendered by the live TeamPanel node (_team_panel_rect).
	var detail_x := _team_panel_rect.end.x + GAP
	var detail_w := area.size.x - detail_x
	var dr := Rect2(detail_x, 0.0, detail_w, area.size.y)
	c.draw_rect(dr, COL_PANEL, true)
	c.draw_rect(dr, Color(0.0, 0.0, 0.0, 0.08), false, 1.0)

	var club := selected_apply_club()
	if club.is_empty():
		c.draw_string(UiTheme.barlow(700), Vector2(dr.position.x + 32.0, 62.0),
			UiText.t("career.jobs.apply.empty_title"), HORIZONTAL_ALIGNMENT_LEFT, dr.size.x - 64.0, 28, UiTokens.INK)
		c.draw_string(UiTheme.inter(500), Vector2(dr.position.x + 32.0, 96.0),
			UiText.t("career.jobs.apply.empty_sub"),
			HORIZONTAL_ALIGNMENT_LEFT, dr.size.x - 64.0, 16, UiTokens.INK_2)
		return

	var cid := str(club.get("id", ""))
	var chance := CareerJobs.application_chance(_career, _catalog, cid)
	var c_raw := str(chance.get("label", "LOW"))
	var c_col := COL_POS if c_raw == "HIGH" else (COL_ACCENT if c_raw == "MODERATE"
		else (COL_AMBER if c_raw == "LOW" else COL_NEG))
	var c_label := UiText.resolve_record(chance, "label")
	if c_label == c_raw:
		var ck := "career.jobs.chance." + c_raw.to_lower()
		var c_txt := UiText._lookup(UiText.locale(), ck)
		if c_txt.is_empty():
			c_txt = UiText._lookup(UiText.FALLBACK, ck)
		if not c_txt.is_empty():
			c_label = c_txt
	var meta := _club_meta(cid)
	var apps_n := int(_snap.get("applications_count", 0))
	var lname := str((_leagues[clampi(_league_idx, 0, _leagues.size() - 1)] as Dictionary).get("name", ""))
	var cname := UiText.country(str((_countries[clampi(_country_idx, 0, _countries.size() - 1)] as Dictionary).get("name", "")))

	var pad := 34.0
	var dx := dr.position.x + pad
	var dw := dr.size.x - pad * 2.0

	c.draw_string(UiTheme.inter(700), Vector2(dx, 38.0),
		UiText.t("career.jobs.apply.header", {"count": apps_n, "max": CareerJobs.MAX_APPLICATIONS}),
		HORIZONTAL_ALIGNMENT_LEFT, dw, 14, UiTokens.INK_2)
	c.draw_string(UiTheme.barlow(700), Vector2(dx, 86.0),
		str(club.get("name", "")), HORIZONTAL_ALIGNMENT_LEFT, dw, 42, UiTokens.INK)
	var sub_parts: Array[String] = [lname, cname]
	if not str(meta["stadium"]).is_empty():
		var st_str := str(meta["stadium"])
		if int(meta["seats"]) > 0:
			st_str += " (%d)" % int(meta["seats"])
		sub_parts.append(st_str)
	c.draw_string(UiTheme.inter(500), Vector2(dx, 118.0),
		"  ·  ".join(sub_parts), HORIZONTAL_ALIGNMENT_LEFT, dw, 16, UiTokens.INK_2)

	# 4-card KPI strip: TOP-11 OVR | CLUB PRESTIGE | YOUR AUTHORITY | CHANCE
	var kpi_y := 146.0
	var kpi_h := 112.0
	var kpi_w := (dw - GAP * 3.0) / 4.0
	var kpis := [
		{"cap": UiText.t("career.jobs.apply.kpi_ovr"), "val": str(int(meta["ovr"])), "sub": UiText.t("career.jobs.apply.players_n", {"count": int(meta["squad_size"])}), "col": COL_DARK},
		{"cap": UiText.t("career.board.kpi.prestige"), "val": "%d / 100" % int(chance.get("prestige", 50)), "sub": UiText.t("career.jobs.apply.expectation_tier"), "col": COL_SLATE},
		{"cap": UiText.t("career.jobs.apply.kpi_auth"), "val": "%d / 100" % int(_snap.get("authority", 50)), "sub": UiText.t("career.jobs.apply.reputation"), "col": COL_ACCENT},
		{"cap": UiText.t("career.jobs.apply.kpi_chance"), "val": c_label, "sub": UiText.t("career.jobs.apply.assessment"), "col": c_col},
	]
	for i in range(4):
		var kr := Rect2(dx + float(i) * (kpi_w + GAP), kpi_y, kpi_w, kpi_h)
		c.draw_rect(kr, COL_CARD, true)
		c.draw_string(UiTheme.inter(700), Vector2(kr.position.x + 16.0, kr.position.y + 30.0),
			str(kpis[i]["cap"]), HORIZONTAL_ALIGNMENT_LEFT, kr.size.x - 32.0, 14, UiTokens.INK_2)
		c.draw_string(UiTheme.barlow(700), Vector2(kr.position.x + 16.0, kr.position.y + 74.0),
			str(kpis[i]["val"]), HORIZONTAL_ALIGNMENT_LEFT, kr.size.x - 32.0, 32,
			kpis[i]["col"] if i == 3 else UiTokens.INK)
		c.draw_string(UiTheme.inter(500), Vector2(kr.position.x + 16.0, kr.end.y - 14.0),
			str(kpis[i]["sub"]), HORIZONTAL_ALIGNMENT_LEFT, kr.size.x - 32.0, 14, UiTokens.INK_2)

	# Club summary rows
	var rows := [
		[UiText.t("career.jobs.apply.squad_value"), UiText.format_money(int(meta["value"]))],
		[UiText.t("career.jobs.apply.avg_age"), UiText.t("career.jobs.apply.avg_age_val", {"age": "%.1f" % float(meta["avg_age"])})],
		[UiText.t("career.jobs.apply.response_window"), UiText.t("career.jobs.apply.response_window_val")],
	]
	var ry := kpi_y + kpi_h + 44.0
	for pair in rows:
		c.draw_rect(Rect2(dx, ry - 26.0, dw, 46.0), COL_CARD, true)
		c.draw_string(UiTheme.inter(600), Vector2(dx + 16.0, ry + 4.0),
			str(pair[0]), HORIZONTAL_ALIGNMENT_LEFT, dw * 0.55, 14, UiTokens.INK_2)
		c.draw_string(UiTheme.barlow(700), Vector2(dx + 16.0, ry + 5.0),
			str(pair[1]), HORIZONTAL_ALIGNMENT_RIGHT, dw - 32.0, 20, UiTokens.INK)
		ry += 54.0

	_primary_btn_rect = Rect2(dx, dr.end.y - 78.0, dw, 54.0)
	var at_limit := apps_n >= CareerJobs.MAX_APPLICATIONS
	c.draw_rect(_primary_btn_rect, Color(UiTokens.INK, 0.14) if at_limit else UiTokens.FOCUS_FILL, true)
	c.draw_string(UiTheme.barlow(700), Vector2(_primary_btn_rect.position.x, _primary_btn_rect.position.y + 36.0),
		UiText.t("career.jobs.apply.max_apps", {"max": CareerJobs.MAX_APPLICATIONS}) if at_limit \
			else UiText.t("career.jobs.apply.submit_btn"),
		HORIZONTAL_ALIGNMENT_CENTER, _primary_btn_rect.size.x, 22,
		UiTokens.INK_2 if at_limit else UiTokens.FOCUS_MARK)


func _draw_applications(c: Control, area: Rect2) -> void:
	var list_w := floorf(area.size.x * 0.56)
	var detail_x := list_w + GAP
	var detail_w := area.size.x - list_w - GAP
	c.draw_rect(Rect2(0.0, 0.0, list_w, area.size.y), COL_PANEL, true)
	c.draw_rect(Rect2(detail_x, 0.0, detail_w, area.size.y), COL_PANEL, true)

	var apps: Array = _snap.get("applications", [])
	if apps.is_empty():
		c.draw_string(UiTheme.barlow(700), Vector2(28.0, 52.0),
			UiText.t("career.jobs.apps.empty_title"), HORIZONTAL_ALIGNMENT_LEFT, list_w - 56.0, 26, UiTokens.INK)
		c.draw_string(UiTheme.inter(500), Vector2(28.0, 88.0),
			UiText.t("career.jobs.apps.empty_sub"),
			HORIZONTAL_ALIGNMENT_LEFT, list_w - 56.0, 16, UiTokens.INK_2)
		return

	var ry := 12.0
	for i in range(apps.size()):
		var a: Dictionary = apps[i]
		var r := Rect2(12.0, ry, list_w - 24.0, 76.0)
		_list_rects.append(r)
		var sel := i == _app_idx
		c.draw_rect(r, COL_DARK if sel else COL_CARD, true)
		var ink := UiTokens.FOCUS_MARK if sel else UiTokens.INK
		var sub := UiTokens.FOCUS_INK_2 if sel else UiTokens.INK_2
		c.draw_string(UiTheme.barlow(700), Vector2(r.position.x + 18.0, r.position.y + 32.0),
			str(a.get("club_name", "")), HORIZONTAL_ALIGNMENT_LEFT, r.size.x - 180.0, 22, ink)
		c.draw_string(UiTheme.inter(500), Vector2(r.position.x + 18.0, r.position.y + 56.0),
			UiText.t("career.jobs.apps.row_sub", {
				"league": UiText.ltr_isolate(str(a.get("league_name", ""))),
				"date": str(a.get("submitted_at", "")),
			}),
			HORIZONTAL_ALIGNMENT_LEFT, r.size.x - 180.0, 14, sub)
		c.draw_string(UiTheme.inter(700), Vector2(r.end.x - 156.0, r.position.y + 44.0),
			UiText.t("career.jobs.apps.under_review"), HORIZONTAL_ALIGNMENT_RIGHT, 140.0, 14,
			UiTokens.FOCUS_INK if sel else UiTokens.INK_2)
		ry += 84.0

	var sel_a: Dictionary = apps[clampi(_app_idx, 0, apps.size() - 1)]
	var dx := detail_x + 28.0
	var dy := 36.0
	var dw := detail_w - 56.0
	c.draw_string(UiTheme.inter(700), Vector2(dx, dy),
		UiText.t("career.jobs.apps.header"), HORIZONTAL_ALIGNMENT_LEFT, dw, 14, UiTokens.INK_2)
	c.draw_string(UiTheme.barlow(700), Vector2(dx, dy + 42.0),
		str(sel_a.get("club_name", "")), HORIZONTAL_ALIGNMENT_LEFT, dw, 34, UiTokens.INK)
	c.draw_string(UiTheme.inter(500), Vector2(dx, dy + 72.0),
		"%s  ·  %s" % [str(sel_a.get("league_name", "")), UiText.country(str(sel_a.get("country_name", "")))],
		HORIZONTAL_ALIGNMENT_LEFT, dw, 16, UiTokens.INK_2)

	var rows := [
		[UiText.t("career.jobs.apps.submitted_on"), str(sel_a.get("submitted_at", "—"))],
		[UiText.t("career.board.kpi.prestige"), "%d / 100" % int(sel_a.get("prestige", 0))],
		[UiText.t("career.jobs.apps.review_window"), UiText.t("career.jobs.apps.review_window_val")],
	]
	var row_y := dy + 114.0
	for pair in rows:
		c.draw_rect(Rect2(dx, row_y - 24.0, dw, 44.0), COL_CARD, true)
		c.draw_string(UiTheme.inter(600), Vector2(dx + 14.0, row_y + 4.0),
			str(pair[0]), HORIZONTAL_ALIGNMENT_LEFT, dw * 0.55, 14, UiTokens.INK_2)
		c.draw_string(UiTheme.barlow(700), Vector2(dx + 14.0, row_y + 5.0),
			str(pair[1]), HORIZONTAL_ALIGNMENT_RIGHT, dw - 28.0, 20, UiTokens.INK)
		row_y += 52.0

	_primary_btn_rect = Rect2(dx, area.size.y - 72.0, dw, 50.0)
	c.draw_rect(_primary_btn_rect, UiTokens.FOCUS_FILL, true)
	c.draw_rect(Rect2(_primary_btn_rect.position.x, _primary_btn_rect.position.y, 4.0, _primary_btn_rect.size.y),
		UiTokens.RAIL, true)
	c.draw_string(UiTheme.barlow(700), Vector2(_primary_btn_rect.position.x, _primary_btn_rect.position.y + 33.0),
		UiText.t("career.jobs.apps.withdraw_btn"), HORIZONTAL_ALIGNMENT_CENTER, _primary_btn_rect.size.x, 20, UiTokens.FOCUS_MARK)


func _set_status(text: String, is_err: bool) -> void:
	_status = text
	_status_error = is_err
	state_changed.emit()


func _ui_nav() -> Node:
	return get_node_or_null("/root/UiNav")


class _JobsCanvas extends Control:
	var owner_view: CareerJobsView

	func _draw() -> void:
		if owner_view != null:
			owner_view._draw_stage(self)
