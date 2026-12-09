class_name UiModalShell
extends Control
# Shared chrome of a modal: the dim layer covers the whole window (the 1920x1080
# design canvas is letterboxed, so a scrim inside it leaves the bars bright),
# and the card fades + scales in 240 ms and out in 150 ms. A modal extends this
# class, keeps its own card and scrim (layout and click-to-close stay local) and
# calls present() / dismiss(); the design scrim is made transparent while the
# window scrim covers the same area, so the dim is never applied twice. The
# window scrim is refcounted, so nested modals share one dim layer.

const SHELL_SCALE_FROM := 0.96
const SHELL_SCRIM := Color(0.024, 0.047, 0.102, 0.68)
const WINDOW_SCRIM_NAME := "UiModalWindowScrim"
const WINDOW_SCRIM_Z := 90
const SCREEN_META := "ui_modal_shells"

var _shell_card: Control
var _shell_scrim: ColorRect
var _shell_window_scrim: ColorRect
var _shell_scrim_color := Color.TRANSPARENT
var _shell_tween: Tween


func present(card: Control, scrim: ColorRect) -> void:
	if card == null or scrim == null:
		return
	_shell_card = card
	_shell_scrim = scrim
	# The modal sits on the scaled design canvas; the window scrim is its
	# sibling on the screen root, so the card needs a higher z.
	z_index = maxi(z_index, 100)
	card.pivot_offset = card.size * 0.5
	_host_window_scrim(scrim)
	if not tree_exiting.is_connected(release_modal_scrim):
		tree_exiting.connect(release_modal_scrim)
	scrim.modulate.a = 0.0
	if _shell_window_scrim != null:
		_shell_window_scrim.modulate.a = 0.0
	if _instant():
		card.modulate.a = 1.0
		card.scale = Vector2.ONE
		scrim.modulate.a = 1.0
		if _shell_window_scrim != null:
			_shell_window_scrim.modulate.a = 1.0
		return
	card.modulate.a = 0.0
	card.scale = Vector2.ONE * SHELL_SCALE_FROM
	_kill_tween()
	_shell_tween = create_tween().set_parallel(true)
	_shell_tween.set_trans(Tween.TRANS_CUBIC).set_ease(Tween.EASE_OUT)
	_shell_tween.tween_property(card, "modulate:a", 1.0, UiTokens.SCREEN_IN)
	_shell_tween.tween_property(card, "scale", Vector2.ONE, UiTokens.SCREEN_IN)
	_shell_tween.tween_property(scrim, "modulate:a", 1.0, UiTokens.SCREEN_OUT)
	if _shell_window_scrim != null:
		_shell_tween.tween_property(_shell_window_scrim, "modulate:a", 1.0,
			UiTokens.SCREEN_OUT)


func dismiss_modal(card: Control, scrim: ColorRect, finished := Callable()) -> void:
	if card == null or scrim == null:
		return
	_kill_tween()
	if _instant():
		_finish(card, scrim, finished)
		return
	_shell_tween = create_tween().set_parallel(true)
	_shell_tween.set_trans(Tween.TRANS_QUAD).set_ease(Tween.EASE_IN)
	_shell_tween.tween_property(card, "modulate:a", 0.0, UiTokens.SCREEN_OUT)
	_shell_tween.tween_property(card, "scale", Vector2.ONE * SHELL_SCALE_FROM,
		UiTokens.SCREEN_OUT)
	_shell_tween.tween_property(scrim, "modulate:a", 0.0, UiTokens.SCREEN_OUT)
	if _shell_window_scrim != null and _shell_count() <= 1:
		_shell_tween.tween_property(_shell_window_scrim, "modulate:a", 0.0,
			UiTokens.SCREEN_OUT)
	_shell_tween.chain().tween_callback(
		func() -> void: _finish(card, scrim, finished))


# Host teardown without a fade: drop the dim and the modal chrome at once.
func release_modal_scrim() -> void:
	_kill_tween()
	_finish(_shell_card, _shell_scrim, Callable())


# A Career overlay is hosted on the full-screen design canvas (the 1920x1080
# node the hub's own overlays live on) while it is open; a scrim parented to a
# smaller body would only dim that widget and clip a tall card. Headless tests
# host the screen in a plain full-rect control, which is found the same way.
static func host_overlay(overlay: Control) -> void:
	var host: Control = null
	var node := overlay.get_parent()
	while node != null and node is Control:
		if is_equal_approx((node as Control).size.x, UiTokens.DESIGN_SIZE.x) \
				and is_equal_approx((node as Control).size.y, UiTokens.DESIGN_SIZE.y):
			host = node as Control
		node = node.get_parent()
	if host == null or host == overlay.get_parent():
		return
	overlay.reparent(host, false)
	overlay.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)


func _host_window_scrim(scrim: ColorRect) -> void:
	var screen := _screen_root()
	if screen == null:
		return
	# A quick reopen (the intro queue) kills the close tween before it released
	# the scrim; reuse the layer instead of counting it twice.
	if _shell_window_scrim != null and is_instance_valid(_shell_window_scrim):
		scrim.color = Color(_shell_scrim_color, 0.0)
		return
	var existing := screen.get_node_or_null(WINDOW_SCRIM_NAME) as ColorRect
	if existing == null:
		existing = ColorRect.new()
		existing.name = WINDOW_SCRIM_NAME
		existing.color = scrim.color
		existing.mouse_filter = Control.MOUSE_FILTER_IGNORE
		existing.z_index = WINDOW_SCRIM_Z
		existing.modulate.a = 0.0
		screen.add_child(existing)
		existing.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_shell_window_scrim = existing
	screen.set_meta(SCREEN_META, int(screen.get_meta(SCREEN_META, 0)) + 1)
	if _shell_scrim_color.a <= 0.0:
		_shell_scrim_color = scrim.color
	scrim.color = Color(_shell_scrim_color, 0.0)


func _release_window_scrim() -> void:
	if _shell_window_scrim == null:
		return
	var valid := is_instance_valid(_shell_window_scrim)
	var screen := _screen_root()
	var count := 0
	if screen != null:
		count = maxi(0, int(screen.get_meta(SCREEN_META, 1)) - 1)
		screen.set_meta(SCREEN_META, count)
	if count == 0 and valid:
		_shell_window_scrim.queue_free()
	_shell_window_scrim = null


func _finish(card: Control, scrim: ColorRect, finished: Callable) -> void:
	if card != null:
		card.modulate.a = 1.0
		card.scale = Vector2.ONE
	if scrim != null and _shell_scrim_color.a > 0.0:
		scrim.color = _shell_scrim_color
	_release_window_scrim()
	if finished.is_valid():
		finished.call()


func _shell_count() -> int:
	var screen := _screen_root()
	return int(screen.get_meta(SCREEN_META, 0)) if screen != null else 0


func _screen_root() -> Control:
	var tree := get_tree()
	if tree == null:
		return null
	var screen := tree.current_scene
	if not (screen is Control) or screen == self:
		return null
	return screen as Control


func _instant() -> bool:
	var transition := get_node_or_null("/root/UiTransition")
	return transition != null and bool(transition.get("instant"))


func _ui_nav() -> Node:
	return get_node_or_null("/root/UiNav")


func _kill_tween() -> void:
	if _shell_tween != null:
		_shell_tween.kill()
		_shell_tween = null
