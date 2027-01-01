class_name CareerOtherLeaguesView
extends Control
# World leagues explorer (1480 x 626.4) for SEASON > OTHER LEAGUES.
# Left 360px navigator: MY COUNTRY, TOP LEAGUES (10 including RU1, BRA1, ARGC),
# and ALL COUNTRIES (with flags + expandable tier-sorted leagues with logos).
# Right 1110px main area: league header + season switcher (current + archive),
# 3 UiTabBar tabs: STANDINGS (embedded CareerTournamentView with phase chips),
# FIXTURES (reused CareerFixturesView + CareerMatchReportModal), and
# TOP SCORERS (reused CareerPlayerStatsView + CareerPlayerActions).

signal closed
signal changed
signal world_changed
signal state_changed
signal transfer_route_requested(view: String, payload: Dictionary)
signal squad_player_requested(player_id: String)

const NAV_W := 360.0
const GAP := 10.0
const HEADER_H := 76.0
const TOP_LEAGUES: Array[String] = [
	"GB1", "ES1", "IT1", "L1", "FR1", "NL1", "PO1", "BRA1", "ARGC", "RU1",
]
const TABS: Array[String] = ["STANDINGS", "FIXTURES", "TOP SCORERS"]
const TAB_KEYS: Array[String] = [
	"career.other_leagues.tab.standings",
	"career.other_leagues.tab.fixtures",
	"career.other_leagues.tab.top_scorers",
]
const ARCHIVE_FIXTURES_NOTE := "Match-by-match schedule is archived for completed seasons"
const FLAG_BUDGET_MS := 4.0

var _career: Career
var _catalog: TeamCatalog
var _open := false
var _loading := false
var _selected_league_id := ""
var _selected_season_key := "" # "" = current live season, else archive season_key
var _tab := 0 # 0 = STANDINGS, 1 = FIXTURES, 2 = TOP SCORERS
var _expanded_countries: Dictionary = {}
var _league_state: Dictionary = {}
var _archive_entry: Dictionary = {}
var _by_country: Dictionary = {} # country_name -> Array[Dictionary] (tier-sorted leagues)
var _country_nodes: Dictionary = {} # country_name -> {btn, box, built, leagues_meta, leagues_btns}
var _top_section_btns: Array[Button] = []
var _top_section_meta: Array[Dictionary] = []
var _country_order: Array[String] = []
var _nav_buttons: Array[Button] = []
var _nav_meta: Array[Dictionary] = []
var _focus_zone := "nav" # "nav" (left league list) | "content" (right tab content)
var _nav_focus_idx := 0
var _pending_focus_country := ""
var _modal_just_closed := false

# Nodes
var _nav_panel: Panel
var _nav_scroll: ScrollContainer
var _nav_box: VBoxContainer

var _main_area: Control
var _header_panel: Panel
var _league_logo: TextureRect
var _league_title: Label
var _league_meta: Label
var _season_strip: HBoxContainer
var _tab_bar: UiTabBar
var _content_host: Control
var _tournament_view: CareerTournamentView
var _fixtures_view: CareerFixturesView
var _scorers_view: CareerPlayerStatsView
var _load_gen := 0
var _busy_token := -1
var _rendered_tabs: Dictionary = {}
var _world_dirty := false
var _nav_cache_key := ""
var _flag_queue: Array[Dictionary] = []
var _flag_frame_box: StyleBoxFlat
var _nav_style_cache: Dictionary = {}
var _font_inter_600: Font
var _font_inter_700: Font


func _ready() -> void:
	mouse_filter = Control.MOUSE_FILTER_STOP
	set_process(false)
	_build()
	_connect_nav()
	resized.connect(_layout)
	call_deferred("_layout")


func _process(_delta: float) -> void:
	if _flag_queue.is_empty():
		set_process(false)
		return
	if modulate.a < 0.99:
		return
	var deadline := Time.get_ticks_usec() + int(FLAG_BUDGET_MS * 1000.0)
	var scroll_rect := _nav_scroll.get_global_rect() \
		if (_nav_scroll != null and _nav_scroll.is_visible_in_tree()) else Rect2()
	while not _flag_queue.is_empty():
		var pick := -1
		if scroll_rect.size.x > 0.0 and scroll_rect.size.y > 0.0:
			for i in range(_flag_queue.size()):
				var rect: Variant = _flag_queue[i].get("rect")
				if is_instance_valid(rect) and (rect as Control).is_visible_in_tree():
					if scroll_rect.intersects((rect as Control).get_global_rect()):
						pick = i
						break
		if pick < 0:
			pick = 0
		var item: Dictionary = _flag_queue[pick]
		_flag_queue.remove_at(pick)
		var flag_rect: Variant = item.get("rect")
		if is_instance_valid(flag_rect):
			var tex: Texture2D = null
			if item.has("league"):
				tex = UiAssets.usable_texture(
					UiAssets.league_logo(item.get("league", {}) as Dictionary))
			else:
				tex = UiAssets.usable_texture(
					UiAssets.country_flag(item.get("country", {}) as Dictionary))
			if tex != null:
				(flag_rect as TextureRect).texture = tex
		if Time.get_ticks_usec() >= deadline:
			break
	if _flag_queue.is_empty():
		set_process(false)


func open(career: Career, catalog: TeamCatalog, payload: Dictionary = {}) -> void:
	_career = career
	_catalog = catalog
	_open = true
	visible = true
	_focus_zone = "nav"
	_pending_focus_country = ""
	_rendered_tabs.clear()
	_world_dirty = false
	_tab = clampi(int(payload.get("tab", 0)), 0, TABS.size() - 1)
	_tab_bar.select_tab(_tab, false)
	_selected_season_key = str(payload.get("season_key", ""))
	var nav_key := "%d:%s" % [_career.get_instance_id() if _career != null else 0, _my_country_name()]
	if nav_key != _nav_cache_key or _nav_buttons.is_empty():
		_nav_cache_key = nav_key
		_rebuild_navigator()
	else:
		_apply_nav_focus_styles()
		if not _flag_queue.is_empty() and DisplayServer.get_name() != "headless":
			set_process(true)

	var initial_lid := str(payload.get("league_id", ""))
	if initial_lid.is_empty():
		initial_lid = CareerSeasonView.last_other_league_id
	if initial_lid.is_empty():
		initial_lid = _default_league_id()
	_layout()
	select_league(initial_lid, _selected_season_key, false)


func close() -> void:
	_load_gen += 1
	_loading = false
	_flag_queue.clear()
	set_process(false)
	_busy_end()
	_open = false
	visible = false
	if _fixtures_view != null:
		_fixtures_view.close()
	if _scorers_view != null:
		_scorers_view.close()
	if _world_dirty:
		_world_dirty = false
		world_changed.emit()


func _exit_tree() -> void:
	_load_gen += 1
	_loading = false
	_flag_queue.clear()
	set_process(false)
	_busy_end()


func refresh() -> void:
	if not _open or _career == null or _selected_league_id.is_empty():
		return
	select_league(_selected_league_id, _selected_season_key)


func _apply_locale() -> void:
	if _tab_bar != null:
		_tab_bar.set_labels(_tab_labels())
	if _nav_box != null:
		var my_hdr := _nav_box.get_node_or_null("MyCountryHeader") as Label
		if my_hdr != null:
			var my_cn := _my_country_name()
			my_hdr.text = UiText.t("career.other_leagues.my_country", {
				"country": UiText.upper(_country_display(my_cn)),
			})
		var top_hdr := _nav_box.get_node_or_null("TopLeaguesHeader") as Label
		if top_hdr != null:
			top_hdr.text = UiText.t("career.other_leagues.top_leagues")
		var all_hdr := _nav_box.get_node_or_null("AllCountriesHeader") as Label
		if all_hdr != null:
			all_hdr.text = UiText.t("career.other_leagues.all_countries")
	for cname in _country_nodes:
		var entry: Dictionary = _country_nodes[cname]
		var cbtn: Button = entry.get("btn")
		if cbtn != null:
			var expanded := bool(_expanded_countries.get(cname, false))
			var txt := "%s %s" % ["▾" if expanded else "▸", _country_display(str(cname))]
			var clbl: Label = cbtn.get_meta("label", null)
			if clbl != null:
				clbl.text = txt
			else:
				cbtn.text = txt
	if _open and not _selected_league_id.is_empty():
		_populate_header()
		_rendered_tabs.clear()
		_render_tab(_tab)
	if _fixtures_view != null and _fixtures_view.has_method("_apply_locale"):
		_fixtures_view.call("_apply_locale")
	if _scorers_view != null and _scorers_view.has_method("_apply_locale"):
		_scorers_view.call("_apply_locale")


func _tab_labels() -> Array[String]:
	var out: Array[String] = []
	for k in TAB_KEYS:
		out.append(UiText.t(k))
	return out


func _country_display(cname: String) -> String:
	if cname == "Other":
		return UiText.t("career.other_leagues.country_other")
	return UiText.country(cname)


func focus_initial() -> void:
	if not _open or not is_inside_tree():
		return
	if _focus_zone == "content":
		if _tab == 1 and _fixtures_view != null and _fixtures_view.visible:
			_fixtures_view.focus_initial()
			return
		if _tab == 2 and _scorers_view != null and _scorers_view.visible:
			_scorers_view.focus_initial()
			return
	_focus_zone = "nav"
	_focus_nav_button(_resolve_nav_focus_idx())


func hints() -> Array:
	var nav := _safe_nav()
	var gp: bool = nav != null and bool(nav.call("using_gamepad"))
	var out: Array = []
	if _focus_zone == "nav":
		out.append({"keys": ["↑", "↓"], "label": UiText.t("career.other_leagues.hint.leagues")})
		out.append({"keys": ["A"] if gp else ["ENTER"], "label": UiText.t("career.hint.open")})
		out.append({"keys": ["B"] if gp else ["ESC"], "label": UiText.t("career.hint.back")})
		return out
	out.append({"keys": ["LB", "RB"] if gp else ["Q", "E"], "label": UiText.t("career.other_leagues.hint.tab")})
	if _tab == 0 and _tournament_view != null and _tournament_view.has_phase_chips():
		out.append({"keys": ["RS"] if gp else ["Z", "X"], "label": UiText.t("career.other_leagues.hint.phase")})
	if _tab == 0:
		out.append({"keys": ["↑", "↓"], "label": UiText.t("career.hint.scroll")})
	elif _tab == 1:
		out.append({"keys": ["←", "→"], "label": UiText.t("career.fixtures.hint.round")})
		out.append({"keys": ["A"] if gp else ["ENTER"], "label": UiText.t("career.other_leagues.hint.report")})
	elif _tab == 2:
		out.append({"keys": ["←", "→"], "label": UiText.t("career.player_stats.hint.category")})
		if _selected_season_key.is_empty():
			out.append({"keys": ["A"] if gp else ["ENTER"], "label": UiText.t("career.player_stats.hint.player")})
	out.append({"keys": ["B"] if gp else ["ESC"], "label": UiText.t("career.other_leagues.hint.leagues")})
	return out


func status() -> String:
	return ""


func status_error() -> bool:
	return false


# Public / test helpers ------------------------------------------------------

func selected_league_id() -> String:
	return _selected_league_id


func selected_season_key() -> String:
	return _selected_season_key


func active_tab() -> int:
	return _tab


func set_tab(index: int) -> void:
	_tab = clampi(index, 0, TABS.size() - 1)
	_tab_bar.select_tab(_tab, false)
	if not _rendered_tabs.has(_tab) and not _selected_league_id.is_empty():
		_render_tab(_tab)
	_sync_tab_visibility()
	if _focus_zone == "content":
		_enter_content_zone()
	state_changed.emit()


func focus_zone() -> String:
	return _focus_zone


func select_league(league_id: String, archive_season_key := "", enter_content := false) -> void:
	if _career == null or _catalog == null or league_id.is_empty():
		return
	_selected_league_id = league_id
	_selected_season_key = archive_season_key
	CareerSeasonView.last_other_league_id = league_id
	_load_league_async(league_id, archive_season_key, enter_content)


func select_season(archive_season_key: String) -> void:
	if _selected_league_id.is_empty():
		return
	select_league(_selected_league_id, archive_season_key)


func available_archived_seasons(league_id := _selected_league_id) -> Array[String]:
	var out: Array[String] = []
	if _career == null or league_id.is_empty():
		return out
	var arch = _career.data.get("world_leagues_archive")
	if not (arch is Dictionary):
		return out
	for sk in (arch as Dictionary).keys():
		var smap = (arch as Dictionary)[sk]
		if smap is Dictionary and (smap as Dictionary).has(league_id):
			out.append(str(sk))
	out.sort()
	out.reverse()
	return out


func has_my_country_section() -> bool:
	return _nav_box != null and _nav_box.get_node_or_null("MyCountryHeader") != null


const COUNTRY_OPEN_TIME := 0.20
const COUNTRY_CLOSE_TIME := 0.16
const COUNTRY_LEAGUE_H := 32.0
const COUNTRY_LEAGUE_GAP := 4.0


func toggle_country(country_name: String) -> void:
	var expanded := not bool(_expanded_countries.get(country_name, false))
	_expanded_countries[country_name] = expanded
	_pending_focus_country = country_name
	_focus_zone = "nav"
	var entry = _country_nodes.get(country_name)
	if entry is Dictionary:
		var cbtn: Button = entry["btn"]
		var disp := _country_display(country_name)
		var clbl: Label = cbtn.get_meta("label", null)
		if clbl != null:
			clbl.text = "%s %s" % ["▾" if expanded else "▸", disp]
		else:
			cbtn.text = "%s %s" % ["▾" if expanded else "▸", disp]
		if expanded and not bool(entry["built"]):
			_ensure_country_clip(entry, true)
			var cbox: VBoxContainer = entry["box"]
			var clist: Array = _by_country.get(country_name, [])
			var lbtns: Array[Button] = []
			var lmeta: Array[Dictionary] = []
			for lg in clist:
				var pair := _create_league_nav_button(lg as Dictionary, true)
				cbox.add_child(pair["btn"])
				lbtns.append(pair["btn"])
				lmeta.append(pair["meta"])
			entry["leagues_btns"] = lbtns
			entry["leagues_meta"] = lmeta
			entry["built"] = true
		_sync_visible_nav_lists()
		if not _flag_queue.is_empty() and DisplayServer.get_name() != "headless":
			set_process(true)
		_focus_nav_button(_resolve_nav_focus_idx())
		if entry.get("clip") != null:
			_animate_country_disclosure(country_name, entry, expanded)
	else:
		_rebuild_navigator()
		_focus_nav_button(_resolve_nav_focus_idx())
	state_changed.emit()


func _ensure_country_clip(entry: Dictionary, visible_now: bool) -> void:
	if entry.get("clip") != null:
		return
	var cbtn: Button = entry["btn"]
	var clip := Control.new()
	clip.clip_contents = true
	clip.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	clip.mouse_filter = Control.MOUSE_FILTER_PASS
	clip.visible = visible_now
	clip.custom_minimum_size.y = 0.0
	clip.modulate.a = 0.0
	_nav_box.add_child(clip)
	if cbtn != null and cbtn.get_parent() == _nav_box:
		_nav_box.move_child(clip, cbtn.get_index() + 1)

	var cbox := VBoxContainer.new()
	cbox.set_anchors_and_offsets_preset(Control.PRESET_TOP_WIDE)
	cbox.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	cbox.add_theme_constant_override(&"separation", int(COUNTRY_LEAGUE_GAP))
	clip.add_child(cbox)
	entry["clip"] = clip
	entry["box"] = cbox


func _country_full_height(entry: Dictionary) -> float:
	var cbox: VBoxContainer = entry["box"]
	var lbtns: Array = entry.get("leagues_btns", [])
	var count := lbtns.size()
	var calc_h := float(count) * COUNTRY_LEAGUE_H + float(maxi(0, count - 1)) * COUNTRY_LEAGUE_GAP
	if cbox != null:
		return maxf(calc_h, cbox.get_combined_minimum_size().y)
	return calc_h


func _animate_country_disclosure(country_name: String, entry: Dictionary,
		expanded: bool) -> void:
	var cbtn: Button = entry["btn"]
	var clip: Control = entry["clip"]
	var prev_tw = entry.get("tween")
	if prev_tw is Tween and (prev_tw as Tween).is_valid():
		(prev_tw as Tween).kill()
	entry["tween"] = null

	var full_h := _country_full_height(entry)
	if _is_instant() or not is_inside_tree():
		clip.visible = expanded
		clip.custom_minimum_size.y = full_h if expanded else 0.0
		clip.modulate.a = 1.0 if expanded else 0.0
		if expanded:
			_keep_country_group_visible(cbtn, full_h)
		return

	var start_h := clip.custom_minimum_size.y if clip.visible else 0.0
	var start_a := clip.modulate.a if clip.visible else 0.0
	if expanded:
		clip.visible = true
		clip.custom_minimum_size.y = start_h
		clip.modulate.a = start_a
		var tw := create_tween()
		tw.set_trans(Tween.TRANS_CUBIC).set_ease(Tween.EASE_OUT)
		tw.tween_method(func(t: float) -> void:
			var cur_h := lerpf(start_h, full_h, t)
			clip.custom_minimum_size.y = cur_h
			clip.modulate.a = lerpf(start_a, 1.0, t)
			_keep_country_group_visible.call_deferred(cbtn, cur_h),
			0.0, 1.0, COUNTRY_OPEN_TIME)
		tw.tween_callback(func() -> void:
			if bool(_expanded_countries.get(country_name, false)):
				clip.custom_minimum_size.y = full_h
				clip.modulate.a = 1.0
				_keep_country_group_visible.call_deferred(cbtn, full_h))
		entry["tween"] = tw
	else:
		if not clip.visible or start_h <= 0.0:
			clip.visible = false
			clip.custom_minimum_size.y = 0.0
			clip.modulate.a = 0.0
			return
		var tw := create_tween()
		tw.set_trans(Tween.TRANS_QUAD).set_ease(Tween.EASE_IN)
		tw.tween_method(func(t: float) -> void:
			clip.custom_minimum_size.y = start_h * (1.0 - t)
			clip.modulate.a = start_a * (1.0 - t),
			0.0, 1.0, COUNTRY_CLOSE_TIME)
		tw.tween_callback(func() -> void:
			if not bool(_expanded_countries.get(country_name, false)):
				clip.visible = false
				clip.custom_minimum_size.y = 0.0
				clip.modulate.a = 0.0)
		entry["tween"] = tw


func _keep_country_group_visible(cbtn: Button, expanded_h: float) -> void:
	if _nav_scroll == null or cbtn == null or not is_instance_valid(cbtn):
		return
	var view_h := _nav_scroll.size.y
	if view_h <= 0.0:
		return
	var row_top := cbtn.position.y
	var group_bottom := row_top + cbtn.size.y + COUNTRY_LEAGUE_GAP + expanded_h + 10.0
	var cur_scroll := float(_nav_scroll.scroll_vertical)
	var needed := group_bottom - view_h
	if needed > cur_scroll:
		# Reveal the expanded leagues while never pushing the country header off the top.
		var target := minf(needed, maxf(0.0, row_top - 8.0))
		if target > cur_scroll:
			_nav_scroll.scroll_vertical = int(ceilf(target))


func tournament_view() -> CareerTournamentView:
	return _tournament_view


func fixtures_view() -> CareerFixturesView:
	return _fixtures_view


func scorers_view() -> CareerPlayerStatsView:
	return _scorers_view


func is_loading() -> bool:
	return _loading


# Build ----------------------------------------------------------------------

func _build() -> void:
	_nav_panel = Panel.new()
	_nav_panel.name = "NavigatorPanel"
	var nbox := StyleBoxFlat.new()
	nbox.bg_color = Color(UiTokens.TILE, 1.0)
	_nav_panel.add_theme_stylebox_override(&"panel", nbox)
	add_child(_nav_panel)

	_nav_scroll = ScrollContainer.new()
	_nav_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	_nav_panel.add_child(_nav_scroll)

	_nav_box = VBoxContainer.new()
	_nav_box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_nav_box.add_theme_constant_override(&"separation", 4)
	_nav_scroll.add_child(_nav_box)

	_main_area = Control.new()
	_main_area.name = "MainArea"
	add_child(_main_area)

	_header_panel = Panel.new()
	_header_panel.name = "LeagueHeader"
	var hbox := StyleBoxFlat.new()
	hbox.bg_color = UiTokens.FOCUS_FILL
	_header_panel.add_theme_stylebox_override(&"panel", hbox)
	_main_area.add_child(_header_panel)

	_league_logo = TextureRect.new()
	_league_logo.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	_league_logo.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	_league_logo.texture_filter = CanvasItem.TEXTURE_FILTER_LINEAR_WITH_MIPMAPS
	_header_panel.add_child(_league_logo)

	_league_title = _label(26, UiTheme.barlow(700), UiTokens.FOCUS_INK)
	_league_title.clip_text = true
	_header_panel.add_child(_league_title)

	_league_meta = _label(13, UiTheme.inter(600), UiTokens.FOCUS_INK_2)
	_header_panel.add_child(_league_meta)

	_season_strip = HBoxContainer.new()
	_season_strip.add_theme_constant_override(&"separation", 6)
	_season_strip.alignment = BoxContainer.ALIGNMENT_END
	_header_panel.add_child(_season_strip)

	_tab_bar = UiTabBar.new()
	_tab_bar.name = "OtherLeaguesTabBar"
	_tab_bar.solid_style = true
	_tab_bar.external_focus = true
	_tab_bar.setup(_tab_labels())
	_tab_bar.tab_selected.connect(func(idx: int) -> void: set_tab(idx))
	_main_area.add_child(_tab_bar)

	_content_host = Control.new()
	_content_host.name = "ContentHost"
	_main_area.add_child(_content_host)

	_tournament_view = CareerTournamentView.new()
	_tournament_view.name = "EmbeddedTournament"
	_content_host.add_child(_tournament_view)
	_tournament_view.set_embedded(true)

	_fixtures_view = CareerFixturesView.new()
	_fixtures_view.name = "EmbeddedFixtures"
	_fixtures_view.visible = false
	_fixtures_view.state_changed.connect(func() -> void: state_changed.emit())
	_content_host.add_child(_fixtures_view)
	if _fixtures_view.report_modal() != null:
		_fixtures_view.report_modal().closed.connect(_arm_modal_guard)

	_scorers_view = CareerPlayerStatsView.new()
	_scorers_view.name = "EmbeddedScorers"
	_scorers_view.visible = false
	_scorers_view.changed.connect(func() -> void: changed.emit())
	_scorers_view.state_changed.connect(func() -> void: state_changed.emit())
	_scorers_view.transfer_route_requested.connect(func(v: String, p: Dictionary) -> void:
		transfer_route_requested.emit(v, p))
	_scorers_view.squad_player_requested.connect(func(pid: String) -> void:
		squad_player_requested.emit(pid))
	_content_host.add_child(_scorers_view)
	if _scorers_view.actions_modal() != null:
		_scorers_view.actions_modal().closed.connect(_arm_modal_guard)


func _layout() -> void:
	if _nav_panel == null or size.x <= 0.0 or size.y <= 0.0:
		return
	var nw := minf(NAV_W, floorf(size.x * 0.28))
	var mw := size.x - nw - GAP
	_nav_panel.position = Vector2.ZERO
	_nav_panel.size = Vector2(nw, size.y)
	_nav_scroll.position = Vector2(10.0, 10.0)
	_nav_scroll.size = Vector2(nw - 20.0, size.y - 20.0)
	_nav_box.custom_minimum_size = Vector2(nw - 28.0, 0.0)

	_main_area.position = Vector2(nw + GAP, 0.0)
	_main_area.size = Vector2(mw, size.y)
	_header_panel.position = Vector2.ZERO
	_header_panel.size = Vector2(mw, HEADER_H)
	_league_logo.position = Vector2(18.0, 14.0)
	_league_logo.size = Vector2(48.0, 48.0)
	_league_title.position = Vector2(78.0, 12.0)
	_league_title.size = Vector2(mw - 380.0, 32.0)
	_league_meta.position = Vector2(78.0, 46.0)
	_league_meta.size = Vector2(mw - 380.0, 20.0)
	_season_strip.position = Vector2(mw - 296.0, 22.0)
	_season_strip.size = Vector2(280.0, 32.0)

	_tab_bar.position = Vector2(0.0, HEADER_H + 8.0)
	_tab_bar.fit_width()

	var cy := HEADER_H + 8.0 + UiTokens.TAB_H + 8.0
	var ch := maxf(120.0, size.y - cy)
	_content_host.position = Vector2(0.0, cy)
	_content_host.size = Vector2(mw, ch)
	_tournament_view.position = Vector2.ZERO
	_tournament_view.size = Vector2(mw, ch)
	_tournament_view.layout_overlay(Rect2(Vector2.ZERO, Vector2(mw, ch)))
	_fixtures_view.position = Vector2.ZERO
	_fixtures_view.size = Vector2(mw, ch)
	_scorers_view.position = Vector2.ZERO
	_scorers_view.size = Vector2(mw, ch)


# Navigator ------------------------------------------------------------------

func _default_league_id() -> String:
	if _career != null and not CareerJobs.is_unemployed(_career):
		for lid in TOP_LEAGUES:
			if lid != _career.league_id:
				return lid
	if _career != null:
		var last_id := str(_career.data.get("last_league_id", ""))
		if not last_id.is_empty():
			return last_id
	return "GB1"


func _country_name_map() -> Dictionary:
	var out := {}
	if _catalog == null:
		return out
	for co in _catalog.countries():
		if co is Dictionary:
			out[int((co as Dictionary).get("id", 0))] = str((co as Dictionary).get("name", ""))
	return out


func _league_country_name(lg: Dictionary, cmap: Dictionary) -> String:
	var cn := str(lg.get("country_name", ""))
	if not cn.is_empty():
		return cn
	var cid := int(lg.get("country_id", 0))
	return str(cmap.get(cid, ""))


func _my_country_name() -> String:
	if _career == null or _catalog == null:
		return ""
	var lid := _career.league_id if not CareerJobs.is_unemployed(_career) \
		else str(_career.data.get("last_league_id", ""))
	if lid.is_empty():
		return ""
	var lg := _catalog.league_by_id(lid)
	return _league_country_name(lg, _country_name_map())


func _rebuild_navigator() -> void:
	_flag_queue.clear()
	set_process(false)
	var detached := _nav_scroll != null and _nav_box != null and _nav_box.get_parent() == _nav_scroll
	if detached:
		_nav_scroll.remove_child(_nav_box)
	for c in _nav_box.get_children():
		_nav_box.remove_child(c)
		c.queue_free()
	_nav_buttons.clear()
	_nav_meta.clear()
	_top_section_btns.clear()
	_top_section_meta.clear()
	_country_nodes.clear()
	_country_order.clear()
	_by_country.clear()
	if _catalog == null:
		if detached:
			_nav_scroll.add_child(_nav_box)
		return

	var cmap := _country_name_map()
	var all_leagues := _catalog.career_leagues()
	var by_id := {}
	for lg in all_leagues:
		if not (lg is Dictionary):
			continue
		var lid := str((lg as Dictionary).get("id", ""))
		by_id[lid] = lg
		var cn := _league_country_name(lg as Dictionary, cmap)
		if cn.is_empty():
			cn = "Other"
		if not _by_country.has(cn):
			_by_country[cn] = []
		(_by_country[cn] as Array).append(lg)

	for cn in _by_country:
		(_by_country[cn] as Array).sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
			var ta := int(a.get("tier", 99))
			var tb := int(b.get("tier", 99))
			return ta < tb if ta != tb else str(a.get("name", "")) < str(b.get("name", "")))

	# 1. MY COUNTRY
	var my_cn := _my_country_name()
	if not my_cn.is_empty() and _by_country.has(my_cn):
		var hdr := _nav_section_header(UiText.t("career.other_leagues.my_country", {
			"country": UiText.upper(_country_display(my_cn)),
		}), "MyCountryHeader")
		_nav_box.add_child(hdr)
		for lg in _by_country[my_cn]:
			var pair := _create_league_nav_button(lg as Dictionary, false)
			_nav_box.add_child(pair["btn"])
			_top_section_btns.append(pair["btn"])
			_top_section_meta.append(pair["meta"])

	# 2. TOP LEAGUES (all 10)
	_nav_box.add_child(_nav_section_header(UiText.t("career.other_leagues.top_leagues"), "TopLeaguesHeader"))
	for lid in TOP_LEAGUES:
		if by_id.has(lid):
			var pair := _create_league_nav_button(by_id[lid] as Dictionary, false)
			_nav_box.add_child(pair["btn"])
			_top_section_btns.append(pair["btn"])
			_top_section_meta.append(pair["meta"])

	# 3. ALL COUNTRIES (lazy per-country league list)
	_nav_box.add_child(_nav_section_header(UiText.t("career.other_leagues.all_countries"), "AllCountriesHeader"))
	var countries: Array = _by_country.keys()
	countries.sort()
	var country_by_name := {}
	for co in _catalog.countries():
		if co is Dictionary:
			country_by_name[str((co as Dictionary).get("name", ""))] = co
	for cn in countries:
		var cname := str(cn)
		_country_order.append(cname)
		var expanded := bool(_expanded_countries.get(cname, false))
		var cbtn := _country_nav_button(cname, country_by_name.get(cname, {"name": cname}), expanded)
		_nav_box.add_child(cbtn)
		var lbtns: Array[Button] = []
		var lmeta: Array[Dictionary] = []
		var entry := {
			"btn": cbtn,
			"clip": null,
			"box": null,
			"tween": null,
			"built": expanded,
			"leagues_btns": lbtns,
			"leagues_meta": lmeta,
		}
		if expanded:
			_ensure_country_clip(entry, true)
			var cbox: VBoxContainer = entry["box"]
			var clip: Control = entry["clip"]
			for lg in _by_country[cname]:
				var pair := _create_league_nav_button(lg as Dictionary, true)
				cbox.add_child(pair["btn"])
				lbtns.append(pair["btn"])
				lmeta.append(pair["meta"])
			var init_h := float(lbtns.size()) * COUNTRY_LEAGUE_H \
				+ float(maxi(0, lbtns.size() - 1)) * COUNTRY_LEAGUE_GAP
			clip.custom_minimum_size.y = init_h
			clip.modulate.a = 1.0
		_country_nodes[cname] = entry

	if detached:
		_nav_scroll.add_child(_nav_box)
	_sync_visible_nav_lists()
	if not _flag_queue.is_empty() and DisplayServer.get_name() != "headless":
		# Pre-drain the top visible sidebar items (MY COUNTRY + TOP LEAGUES + first
		# countries) before the crossfade starts so visible icons never pop in mid-fade.
		_drain_initial_flags(16, 12.0)
		if not _flag_queue.is_empty():
			set_process(true)


func _drain_initial_flags(max_count: int, budget_ms: float) -> void:
	var deadline := Time.get_ticks_usec() + int(budget_ms * 1000.0)
	var done := 0
	while not _flag_queue.is_empty() and done < max_count:
		var item: Dictionary = _flag_queue.pop_front()
		var flag_rect: Variant = item.get("rect")
		if is_instance_valid(flag_rect):
			var tex: Texture2D = null
			if item.has("league"):
				tex = UiAssets.usable_texture(
					UiAssets.league_logo(item.get("league", {}) as Dictionary))
			else:
				tex = UiAssets.usable_texture(
					UiAssets.country_flag(item.get("country", {}) as Dictionary))
			if tex != null:
				(flag_rect as TextureRect).texture = tex
		done += 1
		if Time.get_ticks_usec() >= deadline:
			break


func _sync_visible_nav_lists() -> void:
	_nav_buttons.clear()
	_nav_meta.clear()
	for i in range(_top_section_btns.size()):
		_nav_buttons.append(_top_section_btns[i])
		_nav_meta.append(_top_section_meta[i])
	for cname in _country_order:
		var entry: Dictionary = _country_nodes[cname]
		_nav_buttons.append(entry["btn"])
		_nav_meta.append({"kind": "country", "name": cname})
		if bool(_expanded_countries.get(cname, false)) and bool(entry["built"]):
			var lbtns: Array = entry["leagues_btns"]
			var lmeta: Array = entry["leagues_meta"]
			for j in range(lbtns.size()):
				_nav_buttons.append(lbtns[j])
				_nav_meta.append(lmeta[j])
	_apply_nav_focus_styles()


func _nav_section_header(txt: String, node_name: String) -> Label:
	var l := _label(12, UiTheme.barlow(700), UiTokens.INK_2)
	l.name = node_name
	l.text = txt
	l.custom_minimum_size = Vector2(0.0, 24.0)
	return l


func _apply_initial_nav_idle_style(b: Button, lbl: Label, indented: bool,
		is_country: bool) -> void:
	if _font_inter_600 == null:
		_font_inter_600 = UiTheme.inter(600)
	var pair := _nav_style_pair("idle", indented, is_country)
	var sb: StyleBoxFlat = pair[0]
	var sb_hover: StyleBoxFlat = pair[1]
	lbl.add_theme_font_override(&"font", _font_inter_600)
	lbl.add_theme_color_override(&"font_color", UiTokens.INK)
	b.add_theme_stylebox_override(&"normal", sb)
	b.add_theme_stylebox_override(&"focus", sb)
	b.add_theme_stylebox_override(&"hover", sb_hover)
	b.add_theme_stylebox_override(&"pressed", sb_hover)
	b.set_meta("nav_state", "idle")


func _create_league_nav_button(lg: Dictionary, indented := false) -> Dictionary:
	var lid := str(lg.get("id", ""))
	var b := Button.new()
	b.text = ""
	b.custom_minimum_size = Vector2(0.0, 32.0)
	b.focus_mode = Control.FOCUS_ALL
	b.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND

	var left_pad := 18.0 if indented else 10.0
	var logo := TextureRect.new()
	logo.position = Vector2(left_pad, 6.0)
	logo.size = Vector2(20.0, 20.0)
	logo.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	logo.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	logo.texture_filter = CanvasItem.TEXTURE_FILTER_LINEAR_WITH_MIPMAPS
	logo.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_flag_queue.append({"rect": logo, "league": lg})
	b.add_child(logo)

	var lbl := Label.new()
	lbl.text = str(lg.get("name", lid))
	lbl.anchor_left = 0.0
	lbl.anchor_top = 0.0
	lbl.anchor_right = 1.0
	lbl.anchor_bottom = 1.0
	lbl.offset_left = left_pad + 28.0
	lbl.offset_right = -8.0
	lbl.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	lbl.clip_text = true
	lbl.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	lbl.add_theme_font_size_override(&"font_size", 13)
	lbl.mouse_filter = Control.MOUSE_FILTER_IGNORE
	b.add_child(lbl)
	b.set_meta("label", lbl)
	_apply_initial_nav_idle_style(b, lbl, indented, false)

	b.pressed.connect(func() -> void:
		var idx := _nav_buttons.find(b)
		if idx >= 0:
			_nav_focus_idx = idx
		_pending_focus_country = ""
		select_league(lid, "", true))
	b.focus_entered.connect(_on_nav_button_node_focused.bind(b))
	return {"btn": b, "meta": {"kind": "league", "id": lid, "indented": indented}}


func _country_nav_button(country_name: String, country_dict: Dictionary, expanded: bool) -> Button:
	var b := Button.new()
	b.text = ""
	b.custom_minimum_size = Vector2(0.0, 30.0)
	b.focus_mode = Control.FOCUS_ALL
	b.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND

	# Fixed 24x16 (3:2) flag slot so every country flag has identical dimensions
	# and every country name aligns in a single vertical column.
	var flag_frame := Panel.new()
	flag_frame.position = Vector2(10.0, 7.0)
	flag_frame.size = Vector2(24.0, 16.0)
	flag_frame.mouse_filter = Control.MOUSE_FILTER_IGNORE
	if _flag_frame_box == null:
		_flag_frame_box = StyleBoxFlat.new()
		_flag_frame_box.bg_color = Color(UiTokens.INK, 0.08)
		_flag_frame_box.set_border_width_all(1)
		_flag_frame_box.border_color = Color(UiTokens.INK, 0.16)
	flag_frame.add_theme_stylebox_override(&"panel", _flag_frame_box)
	b.add_child(flag_frame)

	var flag_rect := TextureRect.new()
	flag_rect.position = Vector2(1.0, 1.0)
	flag_rect.size = Vector2(22.0, 14.0)
	flag_rect.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	flag_rect.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_COVERED
	flag_rect.clip_contents = true
	flag_rect.texture_filter = CanvasItem.TEXTURE_FILTER_LINEAR_WITH_MIPMAPS
	flag_rect.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_flag_queue.append({"rect": flag_rect, "country": country_dict})
	flag_frame.add_child(flag_rect)

	var lbl := Label.new()
	lbl.text = "%s %s" % ["▾" if expanded else "▸", _country_display(country_name)]
	lbl.anchor_left = 0.0
	lbl.anchor_top = 0.0
	lbl.anchor_right = 1.0
	lbl.anchor_bottom = 1.0
	lbl.offset_left = 42.0
	lbl.offset_right = -8.0
	lbl.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	lbl.clip_text = true
	lbl.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	lbl.add_theme_font_size_override(&"font_size", 13)
	lbl.mouse_filter = Control.MOUSE_FILTER_IGNORE
	b.add_child(lbl)
	b.set_meta("label", lbl)
	_apply_initial_nav_idle_style(b, lbl, false, true)

	b.pressed.connect(func() -> void: toggle_country(country_name))
	b.focus_entered.connect(_on_nav_button_node_focused.bind(b))
	return b


func _on_nav_button_node_focused(btn: Button) -> void:
	var idx := _nav_buttons.find(btn)
	if idx >= 0:
		_on_nav_button_focused(idx)


func _nav_style_pair(state: String, indented: bool, is_country: bool) -> Array:
	var key := "%s|%d|%d" % [state, 1 if indented else 0, 1 if is_country else 0]
	if _nav_style_cache.has(key):
		return _nav_style_cache[key]
	var sb := StyleBoxFlat.new()
	sb.content_margin_left = 14 if indented else 10
	sb.content_margin_right = 8
	var sb_hover := sb.duplicate() as StyleBoxFlat
	if state == "focused_selected":
		sb.bg_color = UiTokens.FOCUS_FILL
		sb.border_width_left = 4
		sb.border_color = UiTokens.RAIL
		sb_hover.bg_color = UiTokens.FOCUS_FILL
		sb_hover.border_width_left = 4
		sb_hover.border_color = UiTokens.RAIL
	elif state == "focused":
		sb.bg_color = UiTokens.FOCUS_FILL
		sb.border_width_left = 4
		sb.border_color = UiTokens.FOCUS_MARK
		sb_hover.bg_color = UiTokens.FOCUS_FILL
		sb_hover.border_width_left = 4
		sb_hover.border_color = UiTokens.FOCUS_MARK
	elif state == "selected":
		sb.bg_color = Color("dde2ec")
		sb.border_width_left = 4
		sb.border_color = UiTokens.RAIL
		sb_hover.bg_color = Color("d2d8e6")
		sb_hover.border_width_left = 4
		sb_hover.border_color = UiTokens.RAIL
	else:
		sb.bg_color = Color(UiTokens.INK, 0.06) if is_country else Color("f3f5f9")
		sb_hover.bg_color = Color(UiTokens.INK, 0.13)
	var pair := [sb, sb_hover]
	_nav_style_cache[key] = pair
	return pair


func _style_nav_button(idx: int) -> void:
	if idx < 0 or idx >= _nav_buttons.size() or idx >= _nav_meta.size():
		return
	var b := _nav_buttons[idx]
	var meta := _nav_meta[idx]
	var kind := str(meta.get("kind", "league"))
	var is_focused := (_focus_zone == "nav" and idx == _nav_focus_idx)
	var is_selected := (kind == "league" and str(meta.get("id", "")) == _selected_league_id)
	var indented := bool(meta.get("indented", false))
	var state := "idle"
	if is_focused:
		state = "focused_selected" if is_selected else "focused"
	elif is_selected:
		state = "selected"
	if str(b.get_meta("nav_state", "")) == state:
		return
	b.set_meta("nav_state", state)
	var pair := _nav_style_pair(state, indented, kind == "country")
	var sb: StyleBoxFlat = pair[0]
	var sb_hover: StyleBoxFlat = pair[1]
	if _font_inter_600 == null:
		_font_inter_600 = UiTheme.inter(600)
	if _font_inter_700 == null:
		_font_inter_700 = UiTheme.inter(700)

	var lbl: Label = b.get_meta("label", null)
	if is_focused:
		if lbl != null:
			lbl.add_theme_font_override(&"font", _font_inter_700)
			lbl.add_theme_color_override(&"font_color", UiTokens.FOCUS_MARK)
		else:
			b.add_theme_font_override(&"font", _font_inter_700)
			for ck in [&"font_color", &"font_hover_color", &"font_focus_color", &"font_pressed_color"]:
				b.add_theme_color_override(ck, UiTokens.FOCUS_MARK)
	elif is_selected:
		if lbl != null:
			lbl.add_theme_font_override(&"font", _font_inter_700)
			lbl.add_theme_color_override(&"font_color", UiTokens.INK)
		else:
			b.add_theme_font_override(&"font", _font_inter_700)
			for ck in [&"font_color", &"font_hover_color", &"font_focus_color", &"font_pressed_color"]:
				b.add_theme_color_override(ck, UiTokens.INK)
	else:
		if lbl != null:
			lbl.add_theme_font_override(&"font", _font_inter_600)
			lbl.add_theme_color_override(&"font_color", UiTokens.INK)
		else:
			b.add_theme_font_override(&"font", _font_inter_600)
			for ck in [&"font_color", &"font_hover_color", &"font_focus_color", &"font_pressed_color"]:
				b.add_theme_color_override(ck, UiTokens.INK)

	b.add_theme_stylebox_override(&"normal", sb)
	b.add_theme_stylebox_override(&"focus", sb)
	b.add_theme_stylebox_override(&"hover", sb_hover)
	b.add_theme_stylebox_override(&"pressed", sb_hover)


func _apply_nav_focus_styles() -> void:
	for i in range(_nav_buttons.size()):
		_style_nav_button(i)


func _on_nav_button_focused(idx: int) -> void:
	_focus_zone = "nav"
	_nav_focus_idx = idx
	_apply_nav_focus_styles()
	state_changed.emit()


func _resolve_nav_focus_idx() -> int:
	if _nav_buttons.is_empty():
		return -1
	if not _pending_focus_country.is_empty():
		for i in range(_nav_meta.size()):
			if str(_nav_meta[i].get("kind", "")) == "country" \
					and str(_nav_meta[i].get("name", "")) == _pending_focus_country:
				return i
	if _nav_focus_idx >= 0 and _nav_focus_idx < _nav_meta.size():
		if str(_nav_meta[_nav_focus_idx].get("kind", "")) == "league" \
				and str(_nav_meta[_nav_focus_idx].get("id", "")) == _selected_league_id:
			return _nav_focus_idx
	for i in range(_nav_meta.size()):
		if str(_nav_meta[i].get("kind", "")) == "league" \
				and str(_nav_meta[i].get("id", "")) == _selected_league_id:
			return i
	return clampi(_nav_focus_idx, 0, _nav_buttons.size() - 1)


func _focus_nav_button(idx: int) -> void:
	if idx < 0 or idx >= _nav_buttons.size():
		return
	_nav_focus_idx = idx
	_apply_nav_focus_styles()
	if is_inside_tree():
		var btn := _nav_buttons[idx]
		btn.grab_focus()
		call_deferred("_ensure_nav_visible", btn)


func _ensure_nav_visible(btn: Button) -> void:
	if is_instance_valid(btn) and _nav_scroll != null and _nav_scroll.is_inside_tree():
		_nav_scroll.ensure_control_visible(btn)


func _enter_nav_zone() -> void:
	_focus_zone = "nav"
	_focus_nav_button(_resolve_nav_focus_idx())
	state_changed.emit()


func _enter_content_zone() -> void:
	_focus_zone = "content"
	if is_inside_tree():
		var owner := get_viewport().gui_get_focus_owner()
		if owner != null and _nav_panel.is_ancestor_of(owner):
			owner.release_focus()
	_apply_nav_focus_styles()
	if _tab == 1 and _fixtures_view != null and _fixtures_view.visible:
		_fixtures_view.focus_initial()
	elif _tab == 2 and _scorers_view != null and _scorers_view.visible:
		_scorers_view.focus_initial()
	state_changed.emit()


# League loading & rendering -------------------------------------------------

func _load_league_async(league_id: String, archive_season_key: String,
		enter_content := false) -> void:
	if _career == null or _catalog == null:
		return
	_load_gen += 1
	var gen := _load_gen
	var is_archive := not archive_season_key.is_empty()
	_archive_entry = {}
	_league_state = {}
	_rendered_tabs.clear()

	var used_busy := false
	if not is_archive:
		var needs_sim := CareerWorldLeagues.needs_simulation(
			_career, league_id, _career.date, true)
		if needs_sim and not _is_instant() and is_inside_tree():
			_loading = true
			_busy_begin()
			used_busy = true
			var cancel_cb := func() -> bool:
				return not _open or _load_gen != gen or _selected_league_id != league_id
			var state := await CareerWorldLeagues.ensure_up_to_async(
				get_tree(), _career, _catalog, league_id, _career.date, true, 5.0, cancel_cb)
			if not _open or _load_gen != gen or _selected_league_id != league_id:
				_busy_end()
				_loading = false
				return
			_league_state = state
			# Pre-warm club crests in 5 ms slices while UiBusy is smoothly animating,
			# so standings UI setup never stalls the fade-out frame.
			await _prewarm_crests_async(_league_state.get("league_club_ids", []), 5.0, cancel_cb)
			if not _open or _load_gen != gen or _selected_league_id != league_id:
				_busy_end()
				_loading = false
				return
			_loading = false
		else:
			_league_state = CareerWorldLeagues.ensure_up_to(
				_career, _catalog, league_id, _career.date, true)
			_loading = false
		if needs_sim and not _league_state.is_empty():
			# Persist once on closing OTHER LEAGUES (or immediately in headless)
			# so browsing leagues never stalls a frame rewriting a multi-MB save.
			if _is_instant():
				changed.emit()
			else:
				_world_dirty = true
	else:
		var arch = _career.data.get("world_leagues_archive", {}).get(archive_season_key, {}).get(league_id)
		if arch is Dictionary:
			_archive_entry = arch

	_populate_header()
	_render_tab(0)
	if _tab != 0:
		_render_tab(_tab)
	_sync_tab_visibility()
	if enter_content:
		_enter_content_zone()
	elif _focus_zone == "nav":
		_focus_nav_button(_resolve_nav_focus_idx())
	else:
		_apply_nav_focus_styles()
	state_changed.emit()
	if used_busy:
		if is_inside_tree():
			await get_tree().process_frame
		if _load_gen == gen:
			_busy_end()


func _prewarm_crests_async(club_ids: Array, budget_ms: float,
		cancel_cb: Callable) -> void:
	if _catalog == null or club_ids.is_empty() or not is_inside_tree():
		return
	var budget_usec := int(budget_ms * 1000.0)
	var slice_start := Time.get_ticks_usec()
	for raw_cid in club_ids:
		var cid := str(raw_cid)
		if cid.is_valid_int():
			var team := _catalog.team_by_id(int(cid))
			if not team.is_empty():
				UiAssets.usable_texture(UiAssets.team_logo(team))
		if Time.get_ticks_usec() - slice_start >= budget_usec:
			await get_tree().process_frame
			if cancel_cb.is_valid() and bool(cancel_cb.call()):
				return
			slice_start = Time.get_ticks_usec()


func _busy_begin() -> void:
	_busy_end()
	var busy := get_node_or_null("/root/UiBusy") if is_inside_tree() else null
	if busy != null:
		_busy_token = int(busy.call("begin"))


func _busy_end() -> void:
	if _busy_token < 0:
		return
	var tok := _busy_token
	_busy_token = -1
	var busy := get_node_or_null("/root/UiBusy") if is_inside_tree() else null
	if busy != null:
		busy.call("end", tok)


func _populate_header() -> void:
	var lg := _catalog.league_by_id(_selected_league_id) if _catalog != null else {}
	_league_title.text = UiText.upper(str(lg.get("name", _selected_league_id)))
	var cn := _league_country_name(lg, _country_name_map())
	var tier := int(lg.get("tier", 1))
	var date_txt := UiText.t("career.other_leagues.meta_archive", {
		"season": CareerHubModel.season_label(_selected_season_key),
	}) if not _selected_season_key.is_empty() \
		else UiText.t("career.other_leagues.meta_as_of", {
			"date": CareerMatchReportModal._date_long(_career.date),
		})
	_league_meta.text = UiText.t("career.other_leagues.meta_line", {
		"country": UiText.upper(_country_display(cn)),
		"tier": tier,
		"date": date_txt,
	})
	_league_logo.texture = UiAssets.usable_texture(UiAssets.league_logo(lg))

	for c in _season_strip.get_children():
		c.queue_free()
	var cur_lbl := CareerHubModel.season_label(_career.date)
	_season_strip.add_child(_season_chip(cur_lbl, "", _selected_season_key.is_empty()))
	for sk in available_archived_seasons(_selected_league_id):
		_season_strip.add_child(_season_chip(CareerHubModel.season_label(sk), sk,
			_selected_season_key == sk))


func _season_chip(lbl: String, sk: String, active: bool) -> Button:
	var b := Button.new()
	b.text = lbl
	b.focus_mode = Control.FOCUS_NONE
	b.add_theme_font_override(&"font", UiTheme.inter(700))
	b.add_theme_font_size_override(&"font_size", 12)
	var sb := StyleBoxFlat.new()
	sb.bg_color = UiTokens.FOCUS_MARK if active else Color(1.0, 1.0, 1.0, 0.14)
	sb.content_margin_left = 10
	sb.content_margin_right = 10
	for st in [&"normal", &"hover", &"pressed", &"focus"]:
		b.add_theme_stylebox_override(st, sb)
	b.add_theme_color_override(&"font_color", UiTokens.FOCUS_FILL if active else UiTokens.FOCUS_INK)
	b.pressed.connect(func() -> void: select_season(sk))
	return b


func _render_active_content() -> void:
	_render_tab(_tab)


func _render_tab(tab_idx: int) -> void:
	var is_archive := not _selected_season_key.is_empty()
	if is_archive:
		match tab_idx:
			0:
				var tmodel := CareerTournamentModel.for_archived_league(
					_archive_entry, _selected_league_id, _catalog)
				_tournament_view.setup(tmodel)
			1:
				_fixtures_view.render_external_league(_career, _catalog, [], {}, {},
					_selected_league_id, UiText.t("career.other_leagues.archive_fixtures_note"))
			2:
				_scorers_view.render_archive_leaders(_career, _catalog,
					_archive_entry, _selected_league_id)
	else:
		match tab_idx:
			0:
				var tmodel := CareerTournamentModel.for_world_league(
					_league_state, _selected_league_id, _catalog)
				_tournament_view.setup(tmodel)
			1:
				_fixtures_view.render_external_league(_career, _catalog,
					_league_state.get("schedule", []),
					_league_state.get("results", {}),
					_league_state.get("match_events", {}),
					_selected_league_id)
			2:
				_scorers_view.render_external_league(_career, _catalog,
					_league_state, _selected_league_id, "other_leagues")
	_rendered_tabs[tab_idx] = true
	_layout()


func _sync_tab_visibility() -> void:
	_tournament_view.visible = (_tab == 0)
	_fixtures_view.visible = (_tab == 1)
	_scorers_view.visible = (_tab == 2)


# Input ----------------------------------------------------------------------

func _connect_nav() -> void:
	var nav := _safe_nav()
	if nav == null:
		return
	nav.moved.connect(_on_nav_moved)
	nav.confirmed.connect(_on_nav_confirmed)
	nav.cancelled.connect(_on_nav_cancelled)
	nav.tab_previous.connect(_on_nav_tab_prev)
	nav.tab_next.connect(_on_nav_tab_next)


func _arm_modal_guard() -> void:
	_modal_just_closed = true
	call_deferred("_clear_modal_guard")


func _clear_modal_guard() -> void:
	_modal_just_closed = false


func _modal_busy() -> bool:
	var nav := _safe_nav()
	var nm := nav != null and (bool(nav.call("is_modal")) or bool(nav.call("event_was_modal")))
	return _modal_just_closed or nm \
		or (_fixtures_view != null and _fixtures_view.report_modal() != null and _fixtures_view.report_modal().is_open()) \
		or (_scorers_view != null and _scorers_view.actions_modal() != null and _scorers_view.actions_modal().is_open())


func _on_nav_moved(dir: Vector2i) -> void:
	if not _open or not is_visible_in_tree() or _loading or _modal_busy():
		return
	if _focus_zone == "nav":
		if dir == Vector2i.UP or dir == Vector2i.DOWN:
			if not _nav_buttons.is_empty():
				_pending_focus_country = ""
				var nxt := clampi(_nav_focus_idx + dir.y, 0, _nav_buttons.size() - 1)
				_focus_nav_button(nxt)
		return
	# Content zone
	if _tab == 0 and (dir == Vector2i.UP or dir == Vector2i.DOWN):
		_tournament_view.scroll_step(dir.y)
	elif _tab == 2 and (dir == Vector2i.LEFT or dir == Vector2i.RIGHT):
		# Fallback if current category has 0 rows so _scorers_view had nothing focused
		var owner := get_viewport().gui_get_focus_owner() if get_viewport() != null else null
		if owner == null or not _scorers_view.is_ancestor_of(owner):
			_scorers_view.set_category(posmod(
				CareerPlayerStatsView.CAT_IDS.find(_scorers_view.active_category()) + dir.x,
				CareerPlayerStatsView.CAT_IDS.size()))
			_scorers_view.call_deferred("focus_initial")


func _on_nav_confirmed() -> void:
	if not _open or not is_visible_in_tree() or _loading or _modal_busy():
		return
	if _focus_zone == "nav" and _nav_focus_idx >= 0 and _nav_focus_idx < _nav_buttons.size():
		_nav_buttons[_nav_focus_idx].pressed.emit()


func _on_nav_cancelled() -> void:
	if not _open or not is_visible_in_tree() or _loading or _modal_busy():
		return
	if _focus_zone == "content":
		_enter_nav_zone()
		return
	closed.emit()


func _on_nav_tab_prev() -> void:
	if not _open or not is_visible_in_tree() or _loading or _modal_busy():
		return
	set_tab(posmod(_tab - 1, TABS.size()))


func _on_nav_tab_next() -> void:
	if not _open or not is_visible_in_tree() or _loading or _modal_busy():
		return
	set_tab(posmod(_tab + 1, TABS.size()))


func _input(event: InputEvent) -> void:
	if not _open or not is_visible_in_tree() or _loading or _modal_busy():
		return
	if event is InputEventKey:
		var ke := event as InputEventKey
		if ke.pressed and not ke.echo:
			if ke.keycode == KEY_TAB or ke.physical_keycode == KEY_TAB:
				get_viewport().set_input_as_handled()
				if _focus_zone == "nav":
					_enter_content_zone()
				else:
					_enter_nav_zone()
			elif ke.keycode == KEY_Q or ke.physical_keycode == KEY_Q:
				get_viewport().set_input_as_handled()
				set_tab(posmod(_tab - 1, TABS.size()))
			elif ke.keycode == KEY_E or ke.physical_keycode == KEY_E:
				get_viewport().set_input_as_handled()
				set_tab(posmod(_tab + 1, TABS.size()))
			elif _tab == 0 and (ke.keycode == KEY_Z or ke.physical_keycode == KEY_Z):
				if _tournament_view.has_phase_chips():
					get_viewport().set_input_as_handled()
					_tournament_view.switch_competition(-1)
			elif _tab == 0 and (ke.keycode == KEY_X or ke.physical_keycode == KEY_X):
				if _tournament_view.has_phase_chips():
					get_viewport().set_input_as_handled()
					_tournament_view.switch_competition(1)
			elif _tab == 2 and (ke.keycode == KEY_Z or ke.physical_keycode == KEY_Z):
				get_viewport().set_input_as_handled()
				_scorers_view.set_category(posmod(
					CareerPlayerStatsView.CAT_IDS.find(_scorers_view.active_category()) - 1,
					CareerPlayerStatsView.CAT_IDS.size()))
			elif _tab == 2 and (ke.keycode == KEY_X or ke.physical_keycode == KEY_X):
				get_viewport().set_input_as_handled()
				_scorers_view.set_category(posmod(
					CareerPlayerStatsView.CAT_IDS.find(_scorers_view.active_category()) + 1,
					CareerPlayerStatsView.CAT_IDS.size()))


func _safe_nav() -> Node:
	if not is_inside_tree():
		return null
	return get_node_or_null("/root/UiNav")


func _is_instant() -> bool:
	if not is_inside_tree():
		return true
	var tr := get_node_or_null("/root/UiTransition")
	return tr != null and bool(tr.get("instant"))


func _label(px: int, font: Font, col: Color) -> Label:
	var l := Label.new()
	l.mouse_filter = Control.MOUSE_FILTER_IGNORE
	l.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	l.add_theme_font_override(&"font", font)
	l.add_theme_font_size_override(&"font_size", px)
	l.add_theme_color_override(&"font_color", col)
	return l
