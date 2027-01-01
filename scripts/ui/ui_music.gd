extends CanvasLayer
# Shell background music: scans res://assets/music, shuffles the tracks and
# plays them with a fade-out -> short gap -> fade-in. The file name is the
# display title (no ID3 parsing). Match scenes stop it through
# set_match_active(); the now-playing pill sits in the screen's bottom-right
# corner and is shown for every new track.

const TRACK_DIR := "res://assets/music"
const FADE_OUT := 0.8
const GAP := 0.4
const FADE_IN := 0.8
const PILL_HOLD := 4.0
const PILL_DELAY := 1.0
const PILL_MARGIN := 32.0
const PILL_MAX_W := 560.0
const PILL_H := 52.0

var instant := false

static var _site_regex: RegEx = null
var _shortcut_blockers: Array[Object] = []

var _player: AudioStreamPlayer
var _tracks: Array[Dictionary] = []
var _order := MusicOrder.new()
var _rng := RandomNumberGenerator.new()
var _current := -1
var _started := false
var _match_active := false

var _volume := SettingsStore.MUSIC_DEFAULT
var _gain := 1.0
var _fade_from := 1.0
var _fade_to := 1.0
var _fade_total := 0.0
var _fade_left := 0.0
var _token := 0
var _advancing := false

var _pill_root: Control
var _pill: PanelContainer
var _pill_label: Label
var _pill_hint: HBoxContainer
var _pill_hint_label: Label
var _pill_caption: Label
var _pill_token := 0
var _pill_tween: Tween


func _ready() -> void:
	layer = 10
	process_mode = Node.PROCESS_MODE_ALWAYS
	instant = DisplayServer.get_name() == "headless"
	set_process(false)
	_volume = SettingsStore.music_volume()
	_rng.randomize()
	_build_pill()
	var nav := get_node_or_null("/root/UiNav")
	if nav != null and not nav.device_changed.is_connected(_on_device_changed):
		nav.device_changed.connect(_on_device_changed)
	var ui_locale := get_node_or_null("/root/UiLocale")
	if ui_locale != null and ui_locale.has_signal("locale_changed") \
			and not ui_locale.locale_changed.is_connected(_on_locale_changed):
		ui_locale.locale_changed.connect(_on_locale_changed)
	_player = AudioStreamPlayer.new()
	_player.name = "Player"
	add_child(_player)
	_player.finished.connect(_on_finished)
	_tracks = _scan_tracks()
	# Headless checks only need the scan (the settings page reports an empty
	# folder); playback and timers stay out of the test process.
	if _tracks.is_empty() or instant:
		return
	call_deferred("_autostart_if_not_boot")


func _autostart_if_not_boot() -> void:
	var tree := get_tree()
	if tree == null:
		return
	var cs := tree.current_scene
	if cs == null or cs.scene_file_path != "res://scenes/boot.tscn":
		start_if_needed()


func start_if_needed() -> void:
	if _started or _match_active or _tracks.is_empty() or instant:
		return
	_started = true
	_order.reset(_tracks.size(), _rng)
	_current = _order.current()
	_start_track(_current, true, PILL_DELAY)


func _process(delta: float) -> void:
	if _fade_total <= 0.0:
		set_process(false)
		return
	_fade_left = maxf(_fade_left - delta, 0.0)
	var t := 1.0 - _fade_left / _fade_total
	_apply_gain(lerpf(_fade_from, _fade_to, t))
	if _fade_left <= 0.0:
		set_process(false)
		_apply_gain(_fade_to)


# Public ------------------------------------------------------------------

func has_tracks() -> bool:
	return not _tracks.is_empty()


func track_count() -> int:
	return _tracks.size()


func current_title() -> String:
	if _current < 0 or _current >= _tracks.size():
		return ""
	return str(_tracks[_current]["title"])


func set_volume(value: float) -> void:
	_volume = clampf(value, 0.0, 1.0)
	_apply_gain(_gain)


# Overlays that use the same key/button (settings rebind, game plan Y) block
# the shortcut while they own input.
func block_shortcuts(owner: Object) -> void:
	if owner != null and not _shortcut_blockers.has(owner):
		_shortcut_blockers.append(owner)


func unblock_shortcuts(owner: Object) -> void:
	_shortcut_blockers.erase(owner)


func shortcuts_enabled() -> bool:
	_prune_shortcut_blockers()
	return _shortcut_blockers.is_empty()


func stop_for_reload() -> void:
	_bump()
	_advancing = false
	_fade_total = 0.0
	set_process(false)
	_hide_pill_now()
	if _player != null:
		_player.stop()
		_player.stream = null
	_tracks.clear()
	_current = -1


func reload_tracks() -> void:
	var was_started := _started
	stop_for_reload()
	_tracks = _scan_tracks()
	_started = false
	if not _tracks.is_empty() and not instant and not _match_active and was_started:
		start_if_needed()


func skip_next() -> void:
	_advance()


func _input(event: InputEvent) -> void:
	if not shortcuts_enabled():
		return
	var skip := false
	if event is InputEventKey:
		var key := event as InputEventKey
		skip = key.pressed and not key.echo and key.keycode == KEY_N
	elif event is InputEventJoypadButton:
		var joy := event as InputEventJoypadButton
		skip = joy.pressed and joy.button_index == JOY_BUTTON_Y
	if not skip:
		return
	if _match_active or not _started or _tracks.is_empty():
		return
	var nav := get_node_or_null("/root/UiNav")
	if nav != null and nav.is_modal():
		return
	if get_viewport().gui_get_focus_owner() is LineEdit:
		return
	_advance()
	get_viewport().set_input_as_handled()


func _prune_shortcut_blockers() -> void:
	var index := _shortcut_blockers.size() - 1
	while index >= 0:
		if not is_instance_valid(_shortcut_blockers[index]):
			_shortcut_blockers.remove_at(index)
		index -= 1


# Called by the match scene: stop under the loader and start a fresh (next)
# track when the shell comes back.
func set_match_active(active: bool) -> void:
	if _match_active == active:
		return
	_match_active = active
	_advancing = false
	_bump()
	_hide_pill_now()
	if not _started:
		return
	if active:
		_stop_for_match()
	else:
		_resume_after_match()


static func display_name(path: String) -> String:
	var name := path.get_file().get_basename()
	name = _strip_trailing_id(name)
	name = _strip_site_tags(name)
	name = name.replace("_", " ").strip_edges()
	var split := name.find(" - ")
	if split > 0:
		var artist := name.substr(0, split).strip_edges()
		var title := name.substr(split + 3).strip_edges()
		if not artist.is_empty() and not title.is_empty():
			return artist + " — " + title
	return name


# Downloader names look like `Blur_-_Song_2_28555278`; a 5+ digit tail is an
# id, not part of the title (`Song_2` keeps its 2).
static func _strip_trailing_id(name: String) -> String:
	var cut := name.length()
	while cut > 0 and name[cut - 1].is_valid_int():
		cut -= 1
	if name.length() - cut >= 5 and cut > 0 and name[cut - 1] == "_":
		return name.substr(0, cut - 1)
	return name


static func _strip_site_tags(name: String) -> String:
	if _site_regex == null:
		_site_regex = RegEx.new()
		_site_regex.compile("(?i)\\s*[\\[\\(][^\\]\\)]*\\.[a-z]{2,6}[\\]\\)]\\s*")
	return _site_regex.sub(name, " ", true).strip_edges()


# Tracks ------------------------------------------------------------------

func _scan_tracks() -> Array[Dictionary]:
	var result: Array[Dictionary] = []
	var patch_music := PatchRegistry.active_music_sources()
	var replace_base := bool(patch_music.get("replace_base", false))
	if not replace_base and DirAccess.dir_exists_absolute(TRACK_DIR):
		for name in ResourceLoader.list_directory(TRACK_DIR):
			if name.ends_with("/") or name.get_extension().to_lower() != "mp3":
				continue
			var path := TRACK_DIR.path_join(name)
			var stream := load(path) as AudioStream
			if stream == null:
				continue
			result.append({
				"path": path,
				"title": display_name(path),
				"stream": stream,
			})
	for raw_path in patch_music.get("paths", []):
		var abs_path := str(raw_path)
		if abs_path.is_empty() or not FileAccess.file_exists(abs_path):
			continue
		var probe := FileAccess.open(abs_path, FileAccess.READ)
		var fsize := probe.get_length() if probe != null else 0
		if probe != null:
			probe.close()
		if fsize <= 0:
			push_warning("UiMusic: skipping unreadable patch track: %s" % abs_path)
			continue
		var ext_stream := AudioStreamMP3.load_from_file(abs_path)
		if ext_stream == null or ext_stream.data.is_empty():
			push_warning("UiMusic: skipping unreadable patch track: %s" % abs_path)
			continue
		result.append({
			"path": abs_path,
			"title": display_name(abs_path),
			"stream": ext_stream,
		})
	result.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		return str(a["path"]) < str(b["path"]))
	return result


func _start_track(index: int, fade_in: bool, pill_delay := 0.0) -> void:
	if index < 0 or index >= _tracks.size():
		return
	_current = index
	var token := _bump()
	var stream: AudioStream = _tracks[index]["stream"]
	_player.stream = stream
	_gain = 0.0 if fade_in else 1.0
	_apply_gain(_gain)
	_player.play()
	_announce(pill_delay)
	if fade_in:
		_fade_to_gain(1.0, FADE_IN)
	var length := stream.get_length()
	if length > 0.0:
		_end_after(token, maxf(length - FADE_OUT, 0.0))
	# A zero-length stream (or a format that reports no length) falls back to
	# the player's finished signal.
	# shortcut: such a stream ends at full volume and gets only the gap; add a
	# playlist/fade layer if VBR files without a length header matter.


func _end_after(token: int, wait: float) -> void:
	await get_tree().create_timer(wait).timeout
	if token != _token or _match_active:
		return
	_advance()


func _on_finished() -> void:
	if _match_active or _advancing:
		return
	_advance()


func _advance() -> void:
	if _advancing or _match_active or _tracks.is_empty():
		return
	_advancing = true
	var token := _bump()
	_pill_token += 1
	_hide_pill()
	await _fade_to_gain(0.0, FADE_OUT)
	if token != _token:
		return
	_player.stop()
	if not instant:
		await get_tree().create_timer(GAP).timeout
	if token != _token:
		return
	_current = _order.advance(_tracks.size(), _rng)
	_start_track(_current, true)
	_advancing = false


func _stop_for_match() -> void:
	if not _player.playing:
		_player.stop()
		return
	await _fade_to_gain(0.0, FADE_OUT)
	if _match_active:
		_player.stop()


func _resume_after_match() -> void:
	if _tracks.is_empty():
		return
	_current = _order.advance(_tracks.size(), _rng)
	_start_track(_current, true)


# Fades -------------------------------------------------------------------

func _bump() -> int:
	_token += 1
	return _token


func _fade_to_gain(target: float, time: float) -> void:
	if instant or time <= 0.0:
		_fade_total = 0.0
		set_process(false)
		_apply_gain(target)
		return
	_fade_from = _gain
	_fade_to = target
	_fade_total = time
	_fade_left = time
	set_process(true)
	await get_tree().create_timer(time).timeout


func _apply_gain(value: float) -> void:
	_gain = clampf(value, 0.0, 1.0)
	if _player == null:
		return
	var linear := _volume * _gain
	_player.volume_db = linear_to_db(linear) if linear > 0.0001 else -80.0


# Now-playing pill --------------------------------------------------------

func _build_pill() -> void:
	_pill_root = Control.new()
	_pill_root.name = "NowPlaying"
	_pill_root.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_pill_root.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	add_child(_pill_root)

	_pill = PanelContainer.new()
	_pill.name = "Pill"
	_pill.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_pill.visible = false
	_pill.custom_minimum_size = Vector2(0.0, PILL_H)
	var style := StyleBoxFlat.new()
	style.bg_color = Color(0.02, 0.02, 0.03, 0.94)
	style.set_corner_radius_all(int(PILL_H * 0.5))
	style.content_margin_left = 18.0
	style.content_margin_right = 22.0
	style.content_margin_top = 12.0
	style.content_margin_bottom = 12.0
	style.shadow_color = Color(0.0, 0.0, 0.0, 0.35)
	style.shadow_size = 16
	style.shadow_offset = Vector2(0.0, 6.0)
	_pill.add_theme_stylebox_override("panel", style)
	_pill_root.add_child(_pill)

	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 12)
	_pill.add_child(row)

	var icon := TextureRect.new()
	icon.name = "Note"
	icon.texture = UiIcon.texture("music")
	icon.custom_minimum_size = Vector2(22.0, 22.0)
	icon.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	icon.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	icon.modulate = Color.WHITE
	icon.mouse_filter = Control.MOUSE_FILTER_IGNORE
	row.add_child(icon)

	_pill_label = Label.new()
	_pill_label.name = "Title"
	_pill_label.add_theme_font_override("font", UiTheme.barlow(600))
	_pill_label.add_theme_font_size_override("font_size", 20)
	_pill_label.add_theme_color_override("font_color", Color.WHITE)
	_pill_label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	_pill_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_pill_label.clip_text = true
	_pill_label.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	_pill_label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	row.add_child(_pill_label)

	_pill_hint = HBoxContainer.new()
	_pill_hint.name = "SwitchHint"
	_pill_hint.add_theme_constant_override("separation", 7)
	_pill_hint.mouse_filter = Control.MOUSE_FILTER_IGNORE
	row.add_child(_pill_hint)

	var cap := PanelContainer.new()
	cap.mouse_filter = Control.MOUSE_FILTER_IGNORE
	var cap_style := StyleBoxFlat.new()
	cap_style.bg_color = UiTokens.KBD_FILL
	cap_style.border_color = UiTokens.KBD_BORDER
	cap_style.set_border_width_all(1)
	cap_style.set_corner_radius_all(5)
	cap_style.content_margin_left = 7.0
	cap_style.content_margin_right = 7.0
	cap_style.content_margin_top = 1.0
	cap_style.content_margin_bottom = 1.0
	cap.add_theme_stylebox_override("panel", cap_style)
	_pill_hint.add_child(cap)

	_pill_hint_label = Label.new()
	_pill_hint_label.name = "Key"
	_pill_hint_label.text = "N / Y"
	_pill_hint_label.add_theme_font_override("font", UiTheme.barlow(600))
	_pill_hint_label.add_theme_font_size_override("font_size", 13)
	_pill_hint_label.add_theme_color_override("font_color", Color(1.0, 1.0, 1.0, 0.9))
	_pill_hint_label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	_pill_hint_label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	cap.add_child(_pill_hint_label)

	_pill_caption = Label.new()
	_pill_caption.name = "Caption"
	_pill_caption.text = UiText.t("hints.next")
	_pill_caption.add_theme_font_override("font", UiTheme.barlow(600))
	_pill_caption.add_theme_font_size_override("font_size", 11)
	_pill_caption.add_theme_color_override("font_color", Color(1.0, 1.0, 1.0, 0.55))
	_pill_caption.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	_pill_caption.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_pill_hint.add_child(_pill_caption)

	get_viewport().size_changed.connect(_layout_pill)
	_layout_pill()


func _layout_pill() -> void:
	if _pill == null or not is_instance_valid(_pill):
		return
	var view := get_viewport().get_visible_rect().size
	var width := 180.0
	if _pill_label != null:
		var font := _pill_label.get_theme_font(&"font")
		var font_size := _pill_label.get_theme_font_size(&"font_size")
		var text_width := font.get_string_size(_pill_label.text,
			HORIZONTAL_ALIGNMENT_LEFT, -1, font_size).x
		var hint_width := 0.0
		if _pill_hint != null:
			hint_width = _pill_hint.get_combined_minimum_size().x
		width = clampf(text_width + 18.0 + 22.0 + 12.0 + 12.0 + hint_width + 22.0,
			180.0, PILL_MAX_W)
	_pill.size = Vector2(width, PILL_H)
	_pill.position = Vector2(view.x - PILL_MARGIN - width,
		view.y - PILL_MARGIN - PILL_H)


func _announce(delay: float) -> void:
	if _tracks.is_empty() or _current < 0:
		return
	_pill_token += 1
	var token := _pill_token
	if delay > 0.0:
		await get_tree().create_timer(delay).timeout
	if token != _pill_token or _match_active:
		return
	_show_pill(token)


func _on_device_changed(gamepad: bool) -> void:
	if _pill_hint_label == null:
		return
	_pill_hint_label.text = "Y" if gamepad else "N"
	if _pill != null and _pill.visible:
		_layout_pill()


func _on_locale_changed(_lang_id: String) -> void:
	if _pill_caption != null:
		_pill_caption.text = UiText.t("hints.next")
	if _pill != null and _pill.visible:
		_layout_pill()


func _exit_tree() -> void:
	var ui_locale := get_node_or_null("/root/UiLocale")
	if ui_locale != null and ui_locale.has_signal("locale_changed") \
			and ui_locale.locale_changed.is_connected(_on_locale_changed):
		ui_locale.locale_changed.disconnect(_on_locale_changed)


func _hint_key() -> String:
	var nav := get_node_or_null("/root/UiNav")
	if nav != null and nav.has_method("hint_text"):
		return str(nav.hint_text("N", "Y"))
	return "N"


func _show_pill(token: int) -> void:
	if _pill == null or not is_instance_valid(_pill):
		return
	if _pill_tween != null and _pill_tween.is_valid():
		_pill_tween.kill()
	_pill_label.text = current_title()
	_pill_hint_label.text = _hint_key()
	_layout_pill()
	_pill.visible = true
	_pill.modulate.a = 1.0
	if not instant:
		_pill.modulate.a = 0.0
		var base := _pill.position
		_pill.position = base + Vector2(0.0, 12.0)
		_pill_tween = create_tween().set_parallel(true)
		_pill_tween.tween_property(_pill, "modulate:a", 1.0, 0.2)
		_pill_tween.tween_property(_pill, "position", base, 0.2) \
			.set_trans(Tween.TRANS_CUBIC).set_ease(Tween.EASE_OUT)
	await get_tree().create_timer(PILL_HOLD).timeout
	if token != _pill_token:
		return
	_hide_pill()


func _hide_pill() -> void:
	if _pill == null or not _pill.visible:
		return
	if instant:
		_pill.visible = false
		return
	var token := _pill_token
	if _pill_tween != null and _pill_tween.is_valid():
		_pill_tween.kill()
	_pill_tween = create_tween()
	_pill_tween.tween_property(_pill, "modulate:a", 0.0, 0.2)
	_pill_tween.tween_callback(func() -> void:
		if token == _pill_token and _pill != null:
			_pill.visible = false)


func _hide_pill_now() -> void:
	_pill_token += 1
	if _pill == null:
		return
	if _pill_tween != null and _pill_tween.is_valid():
		_pill_tween.kill()
	_pill.visible = false
