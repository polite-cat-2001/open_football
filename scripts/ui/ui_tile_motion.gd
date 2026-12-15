class_name UiTileMotion
extends RefCounted
# Shared BentoTile focus-lift motion: pushes a tile 6px away from its grid
# centre, scales to UiTokens.SELECTED_SCALE (1.008) around its centre, raises
# z_index (3 vs 1) and tweens smoothly over UiTokens.TILE_MOVE (0.22s).

const META_BASE := &"_tile_motion_base"
const META_PUSH := &"_tile_motion_push"
const META_SELECTED := &"_tile_motion_selected"
const META_TWEEN := &"_tile_motion_tween"


static func grid_push(rect: Rect2, grid_size: Vector2) -> Vector2:
	var center := grid_size * 0.5
	var cell_center := rect.position + rect.size * 0.5
	var dx := cell_center.x - center.x
	var dy := cell_center.y - center.y
	var push := Vector2(
		0.0 if absf(dx) < 1.0 else signf(dx),
		0.0 if absf(dy) < 1.0 else signf(dy)
	) * UiTokens.SELECTED_PUSH
	# A single dead-centre cell (e.g. middle column of a 3×1 strip) lifts
	# slightly upward so every tile in the strip has matching tactile feedback.
	if push == Vector2.ZERO:
		push = Vector2(0.0, -UiTokens.SELECTED_PUSH)
	return push


static func _kill_tween(ctrl: Control) -> void:
	if ctrl == null or not ctrl.has_meta(META_TWEEN):
		return
	var ref: Variant = ctrl.get_meta(META_TWEEN)
	ctrl.remove_meta(META_TWEEN)
	if ref is WeakRef:
		var tw: Variant = (ref as WeakRef).get_ref()
		if tw is Tween and (tw as Tween).is_valid():
			(tw as Tween).kill()


static func set_base_rect(ctrl: Control, rect: Rect2, push: Vector2,
		selected := false) -> void:
	if ctrl == null:
		return
	_kill_tween(ctrl)
	ctrl.set_meta(META_BASE, rect)
	ctrl.set_meta(META_PUSH, push)
	ctrl.set_meta(META_SELECTED, selected)
	ctrl.size = rect.size
	ctrl.pivot_offset = rect.size * 0.5
	ctrl.position = rect.position + (push if selected else Vector2.ZERO)
	ctrl.scale = Vector2.ONE * (UiTokens.SELECTED_SCALE if selected else 1.0)
	ctrl.z_index = 3 if selected else 1


static func apply_focus(ctrl: Control, selected: bool, animate := true) -> void:
	if ctrl == null or not ctrl.has_meta(META_BASE):
		return
	var prev_selected := bool(ctrl.get_meta(META_SELECTED)) if ctrl.has_meta(META_SELECTED) else false
	ctrl.set_meta(META_SELECTED, selected)
	var base: Rect2 = ctrl.get_meta(META_BASE)
	var push: Vector2 = ctrl.get_meta(META_PUSH) if ctrl.has_meta(META_PUSH) else Vector2.ZERO
	var target_pos := base.position + (push if selected else Vector2.ZERO)
	var target_scale := Vector2.ONE * (UiTokens.SELECTED_SCALE if selected else 1.0)
	ctrl.pivot_offset = base.size * 0.5
	ctrl.z_index = 3 if selected else 1

	_kill_tween(ctrl)

	var in_tree := ctrl.is_inside_tree()
	var tr: Node = ctrl.get_node_or_null("/root/UiTransition") if in_tree else null
	var instant := (tr != null and bool(tr.get("instant"))) or not animate \
		or not in_tree or prev_selected == selected
	if instant:
		ctrl.position = target_pos
		ctrl.scale = target_scale
		return
	var tw := ctrl.create_tween().set_parallel(true)
	tw.set_trans(Tween.TRANS_CUBIC).set_ease(Tween.EASE_OUT)
	tw.tween_property(ctrl, "position", target_pos, UiTokens.TILE_MOVE)
	tw.tween_property(ctrl, "scale", target_scale, UiTokens.TILE_MOVE)
	ctrl.set_meta(META_TWEEN, weakref(tw))
