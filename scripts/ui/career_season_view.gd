class_name CareerSeasonView
extends Control
# SEASON tab host: 6-tile asymmetric bento landing (CALENDAR, OTHER LEAGUES,
# TEAM STATS, PLAYER STATS, FIXTURES, SETTINGS) and lazy-loaded subscreens with
# fade+scale transitions and CareerHub-compatible navigation signals.

signal changed
signal world_changed
signal view_changed
signal view_opening(view: String)
signal exit_requested
signal tab_requested(delta: int)
signal edge_requested(direction: Vector2i)
signal settings_requested
signal tournament_requested(competition_id: String)
signal transfer_route_requested(view: String, payload: Dictionary)
signal squad_player_requested(player_id: String)
signal inbox_requested

const GAP := 10.0
const TOP_H := 214.0
const MID_H := 196.0
const FocusGrid := preload("res://scripts/ui/ui_focus_grid.gd")

const SCREENS := {
	"calendar": "res://scripts/ui/career_calendar_view.gd",
	"other_leagues": "res://scripts/ui/career_other_leagues_view.gd",
	"team_stats": "res://scripts/ui/career_team_stats_view.gd",
	"player_stats": "res://scripts/ui/career_player_stats_view.gd",
	"fixtures": "res://scripts/ui/career_fixtures_view.gd",
}
const CRUMBS := {
	"calendar": "CALENDAR",
	"other_leagues": "OTHER LEAGUES",
	"team_stats": "TEAM STATS",
	"player_stats": "PLAYER STATS",
	"fixtures": "FIXTURES",
}
const CRUMB_KEYS := {
	"calendar": "career.season.tile.calendar",
	"other_leagues": "career.season.tile.other_leagues",
	"team_stats": "career.season.tile.team_stats",
	"player_stats": "career.season.tile.player_stats",
	"fixtures": "career.season.tile.fixtures",
}

static var last_other_league_id := ""

var _career: Career
var _catalog: TeamCatalog
var _current := "hub"
var _open := false
var _busy := false
var _shell_focused := false
var _suppress_next := false
var _landing_dirty := true
var _fade_token := 0

var _landing: Control
var _calendar_tile: BentoTile
var _other_leagues_tile: BentoTile
var _team_stats_tile: BentoTile
var _team_form_dots: _FormDots
var _player_stats_tile: BentoTile
var _fixtures_tile: BentoTile
var _settings_tile: BentoTile

var _screens: Dictionary = {}
var _placeholder: UiMenuPanel


func _ready() -> void:
	mouse_filter = Control.MOUSE_FILTER_PASS
	_connect_nav()
	_build()
	resized.connect(_layout)
	call_deferred("_layout")


func open(career: Career, catalog: TeamCatalog, start := "hub",
		payload: Dictionary = {}) -> void:
	_career = career
	_catalog = catalog
	_open = true
	_landing_dirty = true
	visible = true
	suppress_event()
	_show(_normalize_view(start), payload)


func open_route(career: Career, catalog: TeamCatalog, route: Dictionary) -> void:
	var view := _normalize_view(str(route.get("view", "hub")))
	var payload: Dictionary = route.get("payload", route) \
		if route.get("payload") is Dictionary else route
	open(career, catalog, view, payload)


func close() -> void:
	_open = false
	_busy = false
	_fade_token += 1
	_cancel_crossfade()
	_freeze_landing(false)
	visible = false
	for node in _all_screens():
		if node != null:
			node.modulate.a = 1.0
			node.scale = Vector2.ONE
			node.z_index = 0
			if node != _landing and node.has_method("close"):
				node.call("close")
			elif node != _landing:
				node.visible = false


func _exit_tree() -> void:
	_fade_token += 1
	_cancel_crossfade()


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
		if _calendar_tile != null and not _calendar_tile.disabled:
			_calendar_tile.grab_focus()
		return
	var active := _screen_for(_current)
	if active != null and active.has_method("focus_initial"):
		active.call("focus_initial")


func focus_settings_tile(snap := false) -> void:
	if not _open or _current != "hub" or _settings_tile == null:
		return
	_shell_focused = false
	_settings_tile.grab_focus()
	if snap:
		_snap_landing()


func breadcrumb(view := _current) -> Array[String]:
	var norm := _normalize_view(view)
	if norm == "hub":
		return []
	var leaf := UiText.t(str(CRUMB_KEYS[norm])) if CRUMB_KEYS.has(norm) else UiText.upper(norm)
	return [UiText.t("career.crumb.career"), UiText.t("career.tab.season"), leaf]


func hints() -> Array:
	var active := _screen_for(_current)
	if _current != "hub" and active != null and active.has_method("hints"):
		return active.call("hints")
	var nav := _ui_nav()
	var gamepad: bool = nav != null and bool(nav.call("using_gamepad"))
	return [
		{"keys": ["LB", "RB"] if gamepad else ["Q", "E"], "label": UiText.t("career.hint.tabs")},
		{"keys": ["A"] if gamepad else ["ENTER"], "label": UiText.t("career.hint.open")},
		{"keys": ["B"] if gamepad else ["ESC"], "label": UiText.t("career.hint.centre")},
	]


func status() -> String:
	var active := _screen_for(_current)
	if _current != "hub" and active != null and active.has_method("status"):
		return str(active.call("status"))
	return ""


func status_error() -> bool:
	var active := _screen_for(_current)
	if _current != "hub" and active != null and active.has_method("status_error"):
		return bool(active.call("status_error"))
	return false


func refresh() -> void:
	_refresh_landing()
	if _current != "hub":
		var active := _screen_for(_current)
		if active != null and active.has_method("refresh"):
			active.call("refresh")


func _apply_locale() -> void:
	if _calendar_tile != null:
		_refresh_landing()
	for node in _screens.values():
		if node != null and node.has_method("_apply_locale"):
			node.call("_apply_locale")
	if _current != "hub" and _screen_for(_current) == _placeholder and _placeholder != null:
		var title := UiText.t(str(CRUMB_KEYS[_current])) if CRUMB_KEYS.has(_current) else UiText.upper(_current)
		_placeholder.setup(title, [])


func calendar_tile() -> BentoTile:
	return _calendar_tile


func other_leagues_tile() -> BentoTile:
	return _other_leagues_tile


func team_stats_tile() -> BentoTile:
	return _team_stats_tile


func player_stats_tile() -> BentoTile:
	return _player_stats_tile


func fixtures_tile() -> BentoTile:
	return _fixtures_tile


func settings_tile() -> BentoTile:
	return _settings_tile


func landing_tiles() -> Array[BentoTile]:
	return [
		_calendar_tile, _other_leagues_tile, _team_stats_tile,
		_player_stats_tile, _fixtures_tile, _settings_tile,
	]


func subview(id: String) -> Control:
	return _screen_for(_normalize_view(id))


# Build ----------------------------------------------------------------------

func _build() -> void:
	_landing = Control.new()
	_landing.name = "Hub"
	_landing.mouse_filter = Control.MOUSE_FILTER_STOP
	add_child(_landing)

	_calendar_tile = _make_tile("CalendarTile", UiText.t("career.season.tile.calendar"),
		UiText.t("career.season.tile.calendar_sub"), "pitch", true, true)
	_calendar_tile.pressed.connect(func() -> void: _show("calendar", {}))

	_other_leagues_tile = _make_tile("OtherLeaguesTile", UiText.t("career.season.tile.other_leagues"),
		UiText.t("career.season.tile.other_leagues_sub"), "globe", false, true)
	_other_leagues_tile.pressed.connect(func() -> void: _show("other_leagues", {}))

	_team_stats_tile = _make_tile("TeamStatsTile", UiText.t("career.season.tile.team_stats"),
		UiText.t("career.season.tile.team_stats_sub"), "ratings", false, true)
	_team_stats_tile.pressed.connect(func() -> void: _show("team_stats", {}))
	_team_form_dots = _FormDots.new()
	_team_form_dots.name = "FormDots"
	_team_stats_tile.add_child(_team_form_dots)

	_player_stats_tile = _make_tile("PlayerStatsTile", UiText.t("career.season.tile.player_stats"),
		UiText.t("career.season.tile.player_stats_sub"), "skills", false, true)
	_player_stats_tile.pressed.connect(func() -> void: _show("player_stats", {}))

	_fixtures_tile = _make_tile("FixturesTile", UiText.t("career.season.tile.fixtures"),
		UiText.t("career.season.tile.fixtures_sub"), "tactics", false, false)
	_fixtures_tile.pressed.connect(func() -> void: _show("fixtures", {}))

	_settings_tile = _make_tile("SettingsTile", UiText.t("career.season.tile.settings"),
		UiText.t("career.season.tile.settings_sub"), "gear", false, false)
	_settings_tile.pressed.connect(func() -> void: settings_requested.emit())

	_placeholder = UiMenuPanel.new()
	_placeholder.name = "SeasonPlaceholder"
	_placeholder.visible = false
	add_child(_placeholder)


func _make_tile(node_name: String, tile_title: String, tile_sub: String,
		glyph: String, is_hero: bool, is_wide: bool) -> BentoTile:
	var tile := BentoTile.new()
	tile.name = node_name
	tile.title = tile_title
	tile.subtitle = tile_sub
	tile.glyph_name = glyph
	tile.hero = is_hero
	tile.wide = is_wide
	tile.focus_entered.connect(_on_tile_focused)
	_landing.add_child(tile)
	return tile


func _ensure_subview(view: String) -> Control:
	if _screens.has(view):
		return _screens[view] as Control
	var path := str(SCREENS.get(view, ""))
	if path.is_empty() or not ResourceLoader.exists(path):
		return null
	var script := load(path) as Script
	if script == null:
		return null
	var inst := script.new() as Control
	if inst == null:
		return null
	inst.name = view.capitalize() + "View"
	inst.visible = false
	if inst.has_signal("closed"):
		inst.connect("closed", _on_sub_closed)
	if inst.has_signal("changed"):
		inst.connect("changed", _on_sub_changed)
	if inst.has_signal("world_changed"):
		inst.connect("world_changed", func() -> void: world_changed.emit())
	if inst.has_signal("state_changed"):
		inst.connect("state_changed", func() -> void: view_changed.emit())
	if inst.has_signal("tournament_requested"):
		inst.connect("tournament_requested", func(comp_id: String) -> void:
			tournament_requested.emit(comp_id))
	if inst.has_signal("transfer_route_requested"):
		inst.connect("transfer_route_requested", func(v: String, p: Dictionary) -> void:
			transfer_route_requested.emit(v, p))
	if inst.has_signal("squad_player_requested"):
		inst.connect("squad_player_requested", func(pid: String) -> void:
			squad_player_requested.emit(pid))
	if inst.has_signal("inbox_requested"):
		inst.connect("inbox_requested", func() -> void:
			inbox_requested.emit())
	add_child(inst)
	_screens[view] = inst
	return inst


func _layout() -> void:
	if _landing == null or size.x <= 0.0 or size.y <= 0.0:
		return
	_landing.position = Vector2.ZERO
	_landing.size = size

	var left_w := floorf((size.x - GAP) * 0.5)
	var right_w := size.x - GAP - left_w
	var scale_y := size.y / UiTokens.GRID_H if UiTokens.GRID_H > 0.0 else 1.0
	var top_h := TOP_H if absf(size.y - UiTokens.GRID_H) < 2.0 else floorf(TOP_H * scale_y)
	var mid_h := MID_H if absf(size.y - UiTokens.GRID_H) < 2.0 else floorf(MID_H * scale_y)
	var bot_y := top_h + GAP + mid_h + GAP
	var bot_h := maxf(100.0, size.y - bot_y)

	# Left column (735px): CALENDAR (214), TEAM STATS (196), PLAYER STATS (196.4)
	_calendar_tile.set_base_rect(
		Rect2(0.0, 0.0, left_w, top_h),
		Vector2(-UiTokens.SELECTED_PUSH, -UiTokens.SELECTED_PUSH))
	_team_stats_tile.set_base_rect(
		Rect2(0.0, top_h + GAP, left_w, mid_h),
		Vector2(-UiTokens.SELECTED_PUSH, 0.0))
	_player_stats_tile.set_base_rect(
		Rect2(0.0, bot_y, left_w, bot_h),
		Vector2(-UiTokens.SELECTED_PUSH, UiTokens.SELECTED_PUSH))

	# Right column (735px): OTHER LEAGUES (214), below FIXTURES (362x402) + SETTINGS (363x402)
	var rx := left_w + GAP
	var ry := top_h + GAP
	var tall_h := maxf(160.0, size.y - ry)
	var fix_w := floorf((right_w - GAP) * 0.5)
	var set_w := right_w - GAP - fix_w
	_other_leagues_tile.set_base_rect(
		Rect2(rx, 0.0, right_w, top_h),
		Vector2(UiTokens.SELECTED_PUSH, -UiTokens.SELECTED_PUSH))
	_fixtures_tile.set_base_rect(
		Rect2(rx, ry, fix_w, tall_h),
		Vector2(0.0, UiTokens.SELECTED_PUSH))
	_settings_tile.set_base_rect(
		Rect2(rx + fix_w + GAP, ry, set_w, tall_h),
		Vector2(UiTokens.SELECTED_PUSH, UiTokens.SELECTED_PUSH))

	if _team_form_dots != null:
		_team_form_dots.position = Vector2(22.0, 114.0)
		_team_form_dots.size = Vector2(104.0, 18.0)

	for node in _all_screens():
		if node != null and node != _landing:
			node.position = Vector2.ZERO
			node.size = size


func _refresh_landing() -> void:
	if _career == null or _catalog == null or _calendar_tile == null:
		return
	_landing_dirty = false
	var unemployed := CareerJobs.is_unemployed(_career)

	# 1. CALENDAR
	var month_txt := CareerHubModel.month_label(_career.date)
	if unemployed:
		_calendar_tile.set_copy(UiText.t("career.season.tile.calendar"),
			UiText.t("career.season.calendar.free_agent_sub", {"month": month_txt}),
			UiText.t("career.season.calendar.free_agent_desc"),
			UiText.t("career.season.eyebrow.schedule"))
		_calendar_tile.set_art(null)
		_calendar_tile.set_badge("")
	else:
		var next := CareerSeason.next_fixture(_career)
		if next.is_empty():
			_calendar_tile.set_copy(UiText.t("career.season.tile.calendar"),
				UiText.t("career.season.calendar.off_season_sub", {"month": month_txt}),
				UiText.t("career.season.calendar.off_season_desc"),
				UiText.t("career.season.eyebrow.schedule"))
			_calendar_tile.set_art(null)
			_calendar_tile.set_badge("")
		else:
			var is_home := str(next.get("home", "")) == _career.club_id
			var opp_id := str(next.get("away", "")) if is_home else str(next.get("home", ""))
			var opp := _catalog.career_club(int(opp_id)) if opp_id.is_valid_int() else {}
			var opp_name := str(opp.get("name", opp_id))
			var comp_id := str(next.get("competition", _career.league_id))
			var comp_name := _competition_label(comp_id)
			var next_date := CareerHubModel.short_date(str(next.get("date", "")))
			_calendar_tile.set_copy(UiText.t("career.season.tile.calendar"),
				UiText.t("career.season.calendar.next_sub", {"month": month_txt, "date": next_date}),
				UiText.t("career.season.calendar.next_home_desc" if is_home else "career.season.calendar.next_away_desc", {
					"opponent": UiText.ltr_isolate(opp_name),
					"competition": UiText.ltr_isolate(comp_name),
				}),
				UiText.t("career.season.eyebrow.schedule"))
			var opp_logo := str(opp.get("career_logo", opp.get("logo", "")))
			_calendar_tile.set_art(_logo(opp_logo))
			_calendar_tile.set_badge(UiText.t("common.home" if is_home else "common.away"))

	# 2. OTHER LEAGUES
	var leagues_count := _catalog.career_leagues().size()
	var sub_other := UiText.t("career.season.other_leagues.sub", {"count": leagues_count})
	var badge_other := ""
	if not last_other_league_id.is_empty():
		var lg := _catalog.league_by_id(last_other_league_id)
		badge_other = UiText.upper(str(lg.get("name", last_other_league_id)))
	_other_leagues_tile.set_copy(UiText.t("career.season.tile.other_leagues"), sub_other,
		UiText.t("career.season.other_leagues.desc"), UiText.t("career.season.eyebrow.world"))
	_other_leagues_tile.set_badge(badge_other)

	# 3. TEAM STATS
	if unemployed:
		_team_stats_tile.set_copy(UiText.t("career.season.tile.team_stats"),
			UiText.t("career.season.team_stats.unemployed_sub"),
			UiText.t("career.season.team_stats.unemployed_desc"),
			UiText.t("career.season.eyebrow.analytics"))
		_team_stats_tile.set_badge("")
		_team_form_dots.set_form([])
	else:
		var tmodel := CareerTeamStatsModel.build(_career, _catalog, _career.league_id)
		var own_row: Dictionary = {}
		for r in tmodel.get("rows", []):
			if bool(r.get("own", false)):
				own_row = r
				break
		if own_row.is_empty():
			_team_stats_tile.set_copy(UiText.t("career.season.tile.team_stats"),
				_competition_label(_career.league_id),
				UiText.t("career.season.team_stats.empty_desc"),
				UiText.t("career.season.eyebrow.analytics"))
			_team_stats_tile.set_badge("")
			_team_form_dots.set_form([])
		else:
			var pos := int(own_row.get("position", 0))
			var gf := int(own_row.get("goals_for", 0))
			var ga := int(own_row.get("goals_against", 0))
			var pts := int(own_row.get("points", 0))
			var form: Array = own_row.get("form", [])
			_team_stats_tile.set_copy(UiText.t("career.season.tile.team_stats"),
				UiText.t("career.season.team_stats.own_sub", {
					"pos": pos,
					"league": UiText.ltr_isolate(_competition_label(_career.league_id)),
					"gf": gf,
					"ga": ga,
				}),
				UiText.t("career.season.team_stats.own_desc", {
					"pts": pts,
					"played": int(own_row.get("played", 0)),
				}),
				UiText.t("career.season.eyebrow.analytics"))
			_team_stats_tile.set_badge("")
			_team_form_dots.set_form(form)

	# 4. PLAYER STATS
	if unemployed:
		_player_stats_tile.set_copy(UiText.t("career.season.tile.player_stats"),
			UiText.t("career.season.player_stats.unemployed_sub"),
			UiText.t("career.season.player_stats.unemployed_desc"),
			UiText.t("career.season.eyebrow.leaders"))
		_player_stats_tile.set_badge("")
	else:
		var scorers := CareerPlayerStatsModel.top_scorers(_career, _catalog, _career.league_id, 1)
		if scorers.is_empty():
			_player_stats_tile.set_copy(UiText.t("career.season.tile.player_stats"),
				UiText.t("career.season.player_stats.empty_sub"),
				UiText.t("career.season.player_stats.empty_desc"),
				UiText.t("career.season.eyebrow.leaders"))
			_player_stats_tile.set_badge("")
		else:
			var top: Dictionary = scorers[0]
			_player_stats_tile.set_copy(UiText.t("career.season.tile.player_stats"),
				UiText.t("career.season.player_stats.top_sub", {
					"name": UiText.ltr_isolate(str(top.get("name", ""))),
					"goals": int(top.get("goals", 0)),
				}),
				UiText.t("career.season.player_stats.top_desc", {
					"club": UiText.ltr_isolate(str(top.get("club_name", ""))),
					"apps": int(top.get("apps", 0)),
				}),
				UiText.t("career.season.eyebrow.leaders"))
			_player_stats_tile.set_badge(UiText.t("career.season.player_stats.top_badge"))

	# 5. FIXTURES
	if unemployed:
		_fixtures_tile.set_copy(UiText.t("career.season.tile.fixtures"),
			UiText.t("career.office.unemployed_unavailable"),
			UiText.t("career.season.fixtures.unemployed_desc"),
			UiText.t("career.season.eyebrow.competitions"))
		_fixtures_tile.set_badge("")
		_fixtures_tile.set_tile_disabled(true)
	else:
		_fixtures_tile.set_tile_disabled(false)
		var last_line := _last_match_summary()
		var next_fix := CareerSeason.next_fixture(_career)
		var next_line := UiText.t("career.season.fixtures.no_upcoming")
		if not next_fix.is_empty():
			var ih := str(next_fix.get("home", "")) == _career.club_id
			var oid := str(next_fix.get("away", "")) if ih else str(next_fix.get("home", ""))
			var oclub := _catalog.career_club(int(oid)) if oid.is_valid_int() else {}
			next_line = UiText.t("career.season.fixtures.next_home" if ih else "career.season.fixtures.next_away", {
				"opponent": UiText.ltr_isolate(str(oclub.get("name", oid))),
			})
		var played_rnd := _played_league_round()
		_fixtures_tile.set_copy(UiText.t("career.season.tile.fixtures"),
			last_line if not last_line.is_empty() else next_line,
			next_line if not last_line.is_empty() else UiText.t("career.season.fixtures.browse_desc"),
			UiText.t("career.season.eyebrow.competitions"))
		_fixtures_tile.set_badge(UiText.t("career.match.round_num", {"round": played_rnd}) if played_rnd > 0 else "")

	# 6. SETTINGS (always active)
	refresh_settings_tile()


func refresh_settings_tile() -> void:
	if _career == null or _settings_tile == null:
		return
	_settings_tile.set_tile_disabled(false)
	var opts := _career.match_settings()
	var mins := int(roundf(MatchPackage.minutes_from_duration(
		float(opts.get("duration", MatchPackage.DEFAULT_DURATION)))))
	var diff := float(opts.get("difficulty", MatchPackage.DEFAULT_DIFFICULTY))
	var auto_on := _career.autosave
	_settings_tile.set_copy(UiText.t("career.season.tile.settings"),
		UiText.t("career.season.settings.sub", {"mins": mins, "diff": MatchPackage.difficulty_label(diff)}),
		UiText.t("career.season.settings.desc"), UiText.t("career.crumb.career"))
	_settings_tile.set_badge(
		UiText.t("career.season.autosave_on" if auto_on else "career.season.autosave_off"),
		Color("1f7a44") if auto_on else Color("5c6675"),
		Color.WHITE)


func _last_match_summary() -> String:
	var best_date := ""
	var best_fix: Dictionary = {}
	var best_res: Dictionary = {}
	for f in _career.schedule:
		if not (f is Dictionary):
			continue
		if str(f.get("home", "")) != _career.club_id and str(f.get("away", "")) != _career.club_id:
			continue
		var fid := str(f.get("id", ""))
		var res = _career.results.get(fid)
		if not (res is Dictionary):
			continue
		var d := str(f.get("date", ""))
		if d >= best_date:
			best_date = d
			best_fix = f
			best_res = res
	if best_fix.is_empty():
		return ""
	var is_home := str(best_fix.get("home", "")) == _career.club_id
	var hg := int(best_res.get("home", 0))
	var ag := int(best_res.get("away", 0))
	var ours := hg if is_home else ag
	var theirs := ag if is_home else hg
	var wdl := UiText.t("table.col.w") if ours > theirs else (UiText.t("table.col.d") if ours == theirs else UiText.t("table.col.l"))
	var opp_id := str(best_fix.get("away", "")) if is_home else str(best_fix.get("home", ""))
	var opp := _catalog.career_club(int(opp_id)) if opp_id.is_valid_int() else {}
	return UiText.t("career.season.fixtures.last_match", {
		"wdl": wdl,
		"score": UiText.ltr_isolate("%d–%d" % [hg, ag]),
		"opponent": UiText.ltr_isolate(str(opp.get("name", opp_id))),
	})


func _played_league_round() -> int:
	var best := 0
	for f in _career.schedule:
		if not (f is Dictionary):
			continue
		if str(f.get("competition", _career.league_id)) != _career.league_id:
			continue
		if _career.results.has(str(f.get("id", ""))):
			best = maxi(best, int(f.get("round", 0)))
	return best


func _competition_label(comp_id: String) -> String:
	if _catalog == null or comp_id.is_empty():
		return comp_id
	var lg := _catalog.league_by_id(comp_id)
	if not lg.is_empty():
		return str(lg.get("name", comp_id))
	return comp_id


func _normalize_view(view: String) -> String:
	if SCREENS.has(view):
		return view
	return "hub"


func _all_screens() -> Array:
	var out: Array = [_landing, _placeholder]
	for v in _screens.values():
		out.append(v)
	return out


func _screen_for(view: String) -> Control:
	if view == "hub":
		return _landing
	var inst := _ensure_subview(view)
	return inst if inst != null else _placeholder


func _is_instant() -> bool:
	var tr := get_node_or_null("/root/UiTransition")
	return tr != null and bool(tr.get("instant"))


func _cancel_crossfade() -> void:
	var tr := get_node_or_null("/root/UiTransition") if is_inside_tree() else null
	if tr != null and tr.has_method("cancel_owner"):
		tr.call("cancel_owner", self)


func _freeze_landing(frozen: bool) -> void:
	for tile in landing_tiles():
		if tile != null:
			tile.set_visual_frozen(frozen)


func _snap_landing() -> void:
	for tile in landing_tiles():
		if tile != null:
			tile.snap_selection()


func _layout_screen(node: Control) -> void:
	if node == null or size.x <= 0.0 or size.y <= 0.0:
		return
	if node == _landing:
		_layout()
	else:
		node.position = Vector2.ZERO
		node.size = size


func _tile_for_view(view: String) -> BentoTile:
	match _normalize_view(view):
		"calendar":
			return _calendar_tile
		"other_leagues":
			return _other_leagues_tile
		"team_stats":
			return _team_stats_tile
		"player_stats":
			return _player_stats_tile
		"fixtures":
			return _fixtures_tile
	return null


func _focus_return_tile(from_view: String) -> void:
	var tile := _tile_for_view(from_view)
	if tile != null and tile.visible and not tile.disabled \
			and tile.focus_mode != Control.FOCUS_NONE:
		tile.grab_focus()
		return
	focus_initial()


func _show(view: String, payload: Dictionary) -> void:
	if not _open or _busy:
		return
	var target := _normalize_view(view)
	if _career != null and CareerJobs.is_unemployed(_career) and target == "fixtures":
		target = "hub"
	var from_view := _current
	var next := _screen_for(target)
	var previous := _screen_for(_current)
	if previous != null and not previous.visible:
		previous = null
	var returning_hub := target == "hub" and previous != null and from_view != "hub"
	if previous == next and next != null and next.visible:
		_open_screen(target, next, payload)
		_layout()
		view_changed.emit()
		if target != "hub" or not _shell_focused:
			focus_initial()
		return

	var tr := get_node_or_null("/root/UiTransition") if is_inside_tree() else null
	if tr == null or bool(tr.get("instant")) or previous == null or next == null or not is_inside_tree():
		_busy = true
		view_opening.emit(target)
		for s in _all_screens():
			if s != null and s != next:
				s.visible = false
				s.modulate.a = 1.0
				s.scale = Vector2.ONE
				if s != _landing and s.has_method("close"):
					s.call("close")
		_current = target
		_open_screen(target, next, payload)
		_layout()
		if next != null:
			next.visible = true
			next.modulate.a = 1.0
			next.scale = Vector2.ONE
		_busy = false
		view_changed.emit()
		if target != "hub" or not _shell_focused:
			if returning_hub:
				_focus_return_tile(from_view)
			else:
				focus_initial()
		return

	_busy = true
	if previous == _landing:
		_freeze_landing(true)
	for s in _all_screens():
		if s != null and s != previous and s != next:
			s.visible = false
			s.modulate.a = 1.0
			s.scale = Vector2.ONE
			if s != _landing and s.has_method("close"):
				s.call("close")
	move_child(next, get_child_count() - 1)
	_current = target
	if next == _landing:
		_freeze_landing(false)
	next.modulate.a = 0.0
	next.scale = Vector2.ONE * UiTokens.CROSS_SCALE_FROM
	_open_screen(target, next, payload)
	_layout_screen(next)
	next.visible = true
	next.modulate.a = 0.0
	next.scale = Vector2.ONE * UiTokens.CROSS_SCALE_FROM
	if target != "hub" or not _shell_focused:
		if returning_hub:
			_focus_return_tile(from_view)
		else:
			focus_initial()
	if next == _landing:
		_snap_landing()
	_run_crossfade(tr, previous, next, target)


func _run_crossfade(tr: Node, previous: Control, next: Control, target: String) -> void:
	_fade_token += 1
	var token := _fade_token
	await tr.crossfade_controls(previous, next, [], [],
		func() -> void: view_opening.emit(target), self)
	if _fade_token != token or not _open or not is_inside_tree():
		return
	if is_instance_valid(previous):
		previous.visible = false
		previous.modulate.a = 1.0
		previous.scale = Vector2.ONE
		if previous == _landing:
			_freeze_landing(false)
		elif previous.has_method("close"):
			previous.call("close")
	if is_instance_valid(next):
		next.modulate.a = 1.0
		next.scale = Vector2.ONE
	_busy = false
	view_changed.emit()


func _open_screen(target: String, node: Control, payload: Dictionary) -> void:
	if target == "hub":
		if _landing_dirty:
			_refresh_landing()
		elif _other_leagues_tile != null and _catalog != null and not last_other_league_id.is_empty():
			var lg := _catalog.league_by_id(last_other_league_id)
			_other_leagues_tile.set_badge(UiText.upper(str(lg.get("name", last_other_league_id))))
		return
	if node == _placeholder:
		var title := UiText.t(str(CRUMB_KEYS[target])) if CRUMB_KEYS.has(target) else UiText.upper(target)
		_placeholder.setup(title, [])
		return
	if node != null and node.has_method("open"):
		node.call("open", _career, _catalog, payload)


func _on_sub_closed() -> void:
	_suppress_next = true
	_show("hub", {})
	call_deferred("_clear_suppress")


func _clear_suppress() -> void:
	_suppress_next = false


func _on_sub_changed() -> void:
	_landing_dirty = true
	if _current == "hub":
		_refresh_landing()
	changed.emit()


func _on_tile_focused() -> void:
	set_deferred("_shell_focused", false)
	if _busy:
		return
	view_changed.emit()


# Landing input --------------------------------------------------------------

func _connect_nav() -> void:
	var nav := _ui_nav()
	if nav == null:
		return
	nav.moved.connect(_on_nav_moved)
	nav.confirmed.connect(_on_nav_confirmed)
	nav.cancelled.connect(_on_nav_cancelled)


func _focusable_tiles() -> Array[Control]:
	var list: Array[Control] = []
	for tile in landing_tiles():
		if tile != null and tile.visible and not tile.disabled \
				and tile.focus_mode != Control.FOCUS_NONE:
			list.append(tile)
	return list


func _on_nav_moved(direction: Vector2i) -> void:
	if not _open or not is_visible_in_tree() or _current != "hub" or _shell_focused:
		return
	if _suppress_next:
		_suppress_next = false
		return
	var tiles := _focusable_tiles()
	if tiles.is_empty():
		return
	var owner := get_viewport().gui_get_focus_owner() as Control
	if owner == null or not tiles.has(owner):
		focus_initial()
		return
	var rects: Array[Rect2] = []
	for t in tiles:
		rects.append(t.get_global_rect())
	var idx := FocusGrid.neighbour(rects, owner.get_global_rect(), direction,
		UiTokens.SELECTED_PUSH * 2.0)
	if idx >= 0:
		tiles[idx].grab_focus()
		return
	if direction == Vector2i.UP or direction == Vector2i.LEFT or direction == Vector2i.RIGHT:
		edge_requested.emit(direction)


func _on_nav_confirmed() -> void:
	if not _open or not is_visible_in_tree() or _current != "hub" or _shell_focused:
		return
	if _suppress_next:
		_suppress_next = false
		return
	var owner := get_viewport().gui_get_focus_owner()
	if owner is BaseButton and not (owner as BaseButton).disabled:
		(owner as BaseButton).pressed.emit()


func _on_nav_cancelled() -> void:
	if not _open or not is_visible_in_tree() or _shell_focused:
		return
	if _suppress_next:
		_suppress_next = false
		return
	if _current != "hub":
		if _screen_for(_current) == _placeholder:
			_on_sub_closed()
		return
	exit_requested.emit()


func _ui_nav() -> Node:
	return get_node_or_null("/root/UiNav")


func _logo(path: String) -> Texture2D:
	if path.is_empty():
		return null
	return UiAssets.usable_texture(
		UiAssets.load_texture_mipmapped(path.trim_prefix("/")))


class _FormDots extends Control:
	const COL_W := Color("2f7d4f")
	const COL_D := Color("b07a12")
	const COL_L := Color("b23a48")
	const COL_EMPTY := Color(0.5, 0.54, 0.6, 0.25)

	var _form: Array = []

	func _ready() -> void:
		mouse_filter = Control.MOUSE_FILTER_IGNORE

	func set_form(form: Array) -> void:
		_form = form.duplicate()
		visible = not _form.is_empty()
		queue_redraw()

	func _draw() -> void:
		if _form.is_empty():
			return
		var count := mini(5, _form.size())
		var start := _form.size() - count
		var step := 18.0
		var r := 5.5
		var cy := size.y * 0.5
		var start_x := r + 2.0
		for i in range(5):
			var col := COL_EMPTY
			if i < count:
				var ch := str(_form[start + i]).to_upper()
				if ch == "W":
					col = COL_W
				elif ch == "D":
					col = COL_D
				elif ch == "L":
					col = COL_L
			draw_circle(Vector2(start_x + float(i) * step, cy), r, col)
