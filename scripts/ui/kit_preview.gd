class_name KitPreview
extends Control
# Middle column of the kit select: "MATCH PREVIEW" header, the shared 3D
# broadcast-camera diorama, and the two team names. The screen owns only 2D; the
# diorama lives in one process-wide SubViewport parked at the tree root, so the
# 320x240 World3D init is paid once at boot instead of on every kit-screen entry.

# A nested SubViewport that is not drawn never renders, so the draw waits for
# UiTransition to finish. Bounded on purpose: a stuck busy flag must not leave a
# permanent placeholder.
const RENDER_FRAMES := 3
const BUSY_WATCHDOG_MS := 2000

var home_kit: Dictionary = {}
var away_kit: Dictionary = {}

var _shadow: Panel
var _gradient: TextureRect
var _title: Label
var _sub: Label
var _pitch_bg: ColorRect
var _pitch: TextureRect
var _footer: HBoxContainer
var _home_name: Label
var _vs: Label
var _away_name: Label
var _shared: KitPreview3D
var _shared_viewport: SubViewport
var _built := false
var _render_frames := 0
var _render_wait_ms := 0


func _process(_delta: float) -> void:
	if _render_frames == 0:
		return
	# Drawing needs the screen past the fade-in; the watchdog keeps a stuck busy
	# flag from blocking the preview forever.
	# Looked up by path (not the autoload name) so headless SceneTree tests compile.
	if _blocked_by_transition(_render_wait_ms):
		return
	# The update mode is only raised here, never in _refresh_preview: under the
	# transition the viewport must stay disabled so it cannot draw at all.
	if _shared_viewport.render_target_update_mode != SubViewport.UPDATE_ALWAYS:
		_shared_viewport.render_target_update_mode = SubViewport.UPDATE_ALWAYS
		if OS.get_environment("GPF_PERF") != "":
			print("PERF preview draw begin")
	_render_frames -= 1
	if _render_frames == 0:
		_shared_viewport.render_target_update_mode = SubViewport.UPDATE_DISABLED
		# Only now swap the placeholder for the real (drawn) target.
		_pitch.visible = true
		_pitch_bg.visible = false
		if OS.get_environment("GPF_PERF") != "":
			print("PERF preview draw end")


# True while UiTransition should hold this phase back, unless its watchdog ran out.
func _blocked_by_transition(deadline_ms: int) -> bool:
	var transition := get_node_or_null("/root/UiTransition")
	if transition == null or not transition.is_busy():
		return false
	return Time.get_ticks_msec() < deadline_ms


func _ready() -> void:
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	_ensure_built()
	# setup() can run before the screen is in the tree, where shared_preview()
	# cannot park the host yet; retry now so the placeholder never sticks.
	if _shared == null:
		_ensure_shared_view()
	resized.connect(_layout)
	_layout()


func _exit_tree() -> void:
	# The shared viewport outlives screens; never leave it rendering.
	if _shared_viewport != null and is_instance_valid(_shared_viewport):
		_shared_viewport.render_target_update_mode = SubViewport.UPDATE_DISABLED


func setup(state: Dictionary) -> void:
	_ensure_built()
	var home: Dictionary = state.get("home", {})
	var away: Dictionary = state.get("away", {})
	_home_name.text = _entry_name(home)
	_away_name.text = _entry_name(away)
	home_kit = home.get("kit", {})
	away_kit = away.get("kit", {})
	if _shared != null:
		_shared.set_kits(home_kit, away_kit)
		_refresh_preview()
	_layout()


func home_name_text() -> String:
	return _home_name.text


func away_name_text() -> String:
	return _away_name.text


func pitch_rect() -> Rect2:
	return Rect2(_pitch.position, _pitch.size)


func render_size() -> Vector2i:
	return _shared_viewport.size if _shared_viewport != null else KitPreview3D.PREVIEW_SIZE


func _ensure_built() -> void:
	if _built:
		return
	_built = true
	_shadow = Panel.new()
	_shadow.name = "Shadow"
	_shadow.mouse_filter = Control.MOUSE_FILTER_IGNORE
	var shadow_box := StyleBoxFlat.new()
	shadow_box.bg_color = Color(0.0, 0.0, 0.0, 0.0)
	shadow_box.shadow_color = UiTokens.SHADOW
	shadow_box.shadow_size = 22
	shadow_box.shadow_offset = Vector2(0.0, 18.0)
	_shadow.add_theme_stylebox_override("panel", shadow_box)
	add_child(_shadow)

	_gradient = TextureRect.new()
	_gradient.name = "Gradient"
	_gradient.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_gradient.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	_gradient.stretch_mode = TextureRect.STRETCH_SCALE
	_gradient.texture = _gradient_texture()
	add_child(_gradient)

	_title = _label("Title", &"KitPreviewTitle", UiText.t("kits.match_preview"))
	_title.horizontal_alignment = HORIZONTAL_ALIGNMENT_LEFT
	add_child(_title)
	_sub = _label("Sub", &"KitPreviewSub", UiText.t("kits.top_camera"))
	_sub.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	add_child(_sub)

	_pitch = TextureRect.new()
	_pitch.name = "Pitch"
	_pitch.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_pitch.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	_pitch.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_COVERED
	_pitch.clip_contents = true
	_pitch.visible = false
	add_child(_pitch)

	# On top of the render target: it covers the shared texture until this screen
	# has drawn a frame past UiTransition (the shared host may hold a neutral one).
	_pitch_bg = ColorRect.new()
	_pitch_bg.name = "PitchPlaceholder"
	_pitch_bg.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_pitch_bg.color = UiTokens.KIT_PREVIEW_PITCH
	add_child(_pitch_bg)

	_footer = HBoxContainer.new()
	_footer.name = "Footer"
	_footer.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_footer.alignment = BoxContainer.ALIGNMENT_CENTER
	_footer.add_theme_constant_override("separation", 14)
	add_child(_footer)

	_home_name = _label("HomeName", &"KitPreviewTeam", "—")
	_home_name.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_home_name.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_footer.add_child(_home_name)
	_vs = _label("Vs", &"KitPreviewVs", UiText.t("common.vs"))
	_vs.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_vs.custom_minimum_size = Vector2(24.0, 0.0)
	_footer.add_child(_vs)
	_away_name = _label("AwayName", &"KitPreviewTeam", "—")
	_away_name.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_away_name.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_footer.add_child(_away_name)

	# One shared host for the whole process: boot prewarm usually created it, and a
	# direct kit load pays the one-time build here instead.
	_ensure_shared_view()


func _ensure_shared_view() -> void:
	var build_start := Time.get_ticks_usec()
	_shared = KitPreview3D.shared_preview(self)
	if OS.get_environment("GPF_PERF") != "":
		print("PERF preview build ", (Time.get_ticks_usec() - build_start) / 1000.0)
	if _shared == null:
		return
	_shared_viewport = _shared.get_parent() as SubViewport
	_pitch.texture = _shared_viewport.get_texture()
	if not home_kit.is_empty() or not away_kit.is_empty():
		_shared.set_kits(home_kit, away_kit)
	_refresh_preview()


# Draw the shared diorama for RENDER_FRAMES frames, then freeze it: the last
# drawn frame stays as the viewport texture. Only opens the window here; the
# update mode is raised by _process after the transition check.
func _refresh_preview() -> void:
	if _shared_viewport == null:
		return
	_render_frames = RENDER_FRAMES
	_render_wait_ms = Time.get_ticks_msec() + BUSY_WATCHDOG_MS
	_shared_viewport.render_target_update_mode = SubViewport.UPDATE_DISABLED


func _label(node_name: String, variation: StringName, text: String) -> Label:
	var label := Label.new()
	label.name = node_name
	label.theme_type_variation = variation
	label.text = text
	label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	label.clip_text = true
	label.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	return label


func _gradient_texture() -> GradientTexture2D:
	var gradient := Gradient.new()
	gradient.offsets = PackedFloat32Array([0.0, 1.0])
	gradient.colors = PackedColorArray([
		UiTokens.KIT_PANEL_TOP,
		UiTokens.KIT_PANEL_BOTTOM,
	])
	var texture := GradientTexture2D.new()
	texture.gradient = gradient
	texture.width = 8
	texture.height = 256
	texture.fill_from = Vector2(0.0, 0.0)
	texture.fill_to = Vector2(0.0, 1.0)
	return texture


func _layout() -> void:
	if not _built or size.x <= 0.0 or size.y <= 0.0:
		return
	_shadow.position = Vector2.ZERO
	_shadow.size = size
	_gradient.position = Vector2.ZERO
	_gradient.size = size
	var pad := UiTokens.KIT_PREVIEW_PAD
	var head_height := UiTokens.KIT_PREVIEW_HEAD_H
	_title.position = Vector2(pad, pad)
	_title.size = Vector2(maxf(0.0, size.x - pad * 2.0 - 120.0), head_height)
	_sub.position = Vector2(size.x - pad - 120.0, pad)
	_sub.size = Vector2(120.0, head_height)

	var foot_height := UiTokens.KIT_PREVIEW_FOOT_H
	var foot_y := size.y - pad - foot_height
	_footer.position = Vector2(pad, foot_y)
	_footer.size = Vector2(size.x - pad * 2.0, foot_height)

	var pitch_y := pad + head_height + UiTokens.KIT_PREVIEW_GAP
	var pitch_bottom := foot_y - UiTokens.KIT_PREVIEW_GAP
	_pitch.position = Vector2(pad, pitch_y)
	_pitch.size = Vector2(size.x - pad * 2.0, maxf(0.0, pitch_bottom - pitch_y))
	_pitch_bg.position = _pitch.position
	_pitch_bg.size = _pitch.size


func apply_locale() -> void:
	if not _built:
		return
	if _title != null:
		_title.text = UiText.t("kits.match_preview")
	if _sub != null:
		_sub.text = UiText.t("kits.top_camera")
	if _vs != null:
		_vs.text = UiText.t("common.vs")


func _entry_name(entry: Dictionary) -> String:
	var name := str(entry.get("name", "")).strip_edges()
	return name.to_upper() if not name.is_empty() else "—"
