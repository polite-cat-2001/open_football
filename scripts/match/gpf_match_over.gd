class_name GpfMatchOver
extends Node
# End-of-match overlay carrier: one CanvasLayer over the frozen match holding the
# two design-system screens (result and the 90:00 draw choice). The orchestrator
# decides which one is current from the snapshot; this node only routes input and
# re-emits the chosen action.

signal advance_requested
signal restart_requested
signal choice_made(id: String)
# Forwarded from whichever screen finished its close animation, so the
# orchestrator can swap the scene after the fade instead of cutting it.
signal closed

const RESULT_SCENE := preload("res://scenes/match/match_result.tscn")
const CHOICE_SCENE := preload("res://scenes/match/match_choice.tscn")
const StickRepeat := preload("res://scripts/ui/gamepad_repeat.gd")

var layer: CanvasLayer
var result: MatchResultScreen
var choice: MatchChoiceScreen
var _stick := StickRepeat.new()

var _runtime: Node = null
var _package: Dictionary = {}
# The screen the routing wants (not the one merely still fading out): the two
# screens cross-fade, so visibility alone cannot tell a swap from a repeat.
var _want_choice := false
var _choice_device := -1
var _series_scores := Vector2i(-1, -1)


func setup() -> void:
	layer = CanvasLayer.new()
	layer.name = "MatchOver"
	layer.layer = 7
	add_child(layer)

	result = RESULT_SCENE.instantiate() as MatchResultScreen
	result.name = "Result"
	layer.add_child(result)
	result.advance_requested.connect(func(): advance_requested.emit())
	result.restart_requested.connect(func(): restart_requested.emit())

	choice = CHOICE_SCENE.instantiate() as MatchChoiceScreen
	choice.name = "Choice"
	layer.add_child(choice)
	choice.option_chosen.connect(func(id: String): choice_made.emit(id))
	result.closed.connect(func(): closed.emit())
	choice.closed.connect(func(): closed.emit())


func set_match(runtime_node: Node, package: Dictionary) -> void:
	_runtime = runtime_node
	_package = package
	# The result screen disables its local restart for any network match; the
	# draw choice stays host-only, so the client flag differs.
	result.set_online(_is_network())
	result.set_career(bool(package.get("career", false)))
	choice.set_online(_is_client())


func open_result(series_caption := "", series_scores := Vector2i(-1, -1)) -> void:
	if not _want_choice and result.is_open():
		return
	_want_choice = false
	_series_scores = series_scores
	if choice.is_open():
		choice.close()
	result.set_match_data(_data(series_caption))
	result.open()


func open_choice() -> void:
	if _want_choice and choice.is_open():
		return
	_want_choice = true
	_series_scores = Vector2i(-1, -1)
	if result.is_open():
		result.close()
	choice.set_match_data(_data(""))
	choice.open()


func _apply_locale() -> void:
	if result != null:
		if _series_scores.x >= 0 and result.is_open():
			var caption := UiText.t("result.penalties_score", {
				"home": _series_scores.x,
				"away": _series_scores.y,
			})
			result.set_match_data(_data(caption))
		result._apply_locale()
	if choice != null:
		choice._apply_locale()


func is_open() -> bool:
	return result.is_open() or choice.is_open()


func _process(_delta: float) -> void:
	if not is_open():
		_stick.reset()
		return
	if not InputSetup.window_focused(self):
		return
	var direction: Vector2i
	if _want_choice:
		direction = _stick.poll_device(_choice_device)
	else:
		direction = _stick.poll()
	if direction == Vector2i.ZERO:
		return
	if _want_choice:
		choice.handle_nav(direction)
	else:
		result.handle_nav(direction)


func set_choice_device(device: int) -> void:
	_choice_device = device
	_stick.reset()


func is_choice() -> bool:
	return _want_choice

func dismiss() -> void:
	_want_choice = false
	if result.is_open():
		result.close()
	if choice.is_open():
		choice.close()


func hide_now() -> void:
	_want_choice = false
	result.hide_now()
	choice.hide_now()


func handle_key(event: InputEventKey) -> bool:
	if choice.is_open():
		return choice.handle_key(event)
	if result.is_open():
		return result.handle_key(event)
	return false


func handle_joy(event: InputEventJoypadButton) -> bool:
	if choice.is_open():
		return choice.handle_joy(event)
	if result.is_open():
		return result.handle_joy(event)
	return false


func _is_network() -> bool:
	return _runtime != null and is_instance_valid(_runtime) \
		and _runtime.has_method("is_net_active") and bool(_runtime.is_net_active())


func _is_client() -> bool:
	return _runtime != null and is_instance_valid(_runtime) \
		and _runtime.has_method("is_net_client") and bool(_runtime.is_net_client())


func _data(caption: String) -> Dictionary:
	var home: Dictionary = _package.get("home", {})
	var away: Dictionary = _package.get("away", {})
	var snap: Dictionary = {}
	if _runtime != null and is_instance_valid(_runtime):
		snap = _runtime.get_snapshot()
	var meta_text := str(home.get("league", ""))
	var fixture_meta = _package.get("fixture_meta")
	if fixture_meta is Dictionary:
		var comp_name := str((fixture_meta as Dictionary).get("competition_name", "")).strip_edges()
		if not comp_name.is_empty():
			meta_text = comp_name
	return {
		"home": home,
		"away": away,
		"score0": int(snap.get("score0", 0)),
		"score1": int(snap.get("score1", 0)),
		"caption": caption,
		"meta": meta_text,
	}
