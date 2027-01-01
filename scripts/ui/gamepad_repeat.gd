class_name GamepadRepeat
extends RefCounted
# Stick navigation for menus that route their own input (in-match pause):
# polling, not motion events. One step when the direction changes, then one
# step every REPEAT_MS while held (same cadence as UiNav / the set-piece menu).

const DEADZONE := 0.5
const REPEAT_MS := 220

var _direction := Vector2i.ZERO
var _next_ms := 0


func poll() -> Vector2i:
	for device in Input.get_connected_joypads():
		var direction := _read_device(int(device))
		if direction != Vector2i.ZERO:
			return _step(direction)
	return _step(Vector2i.ZERO)


func poll_device(device: int) -> Vector2i:
	if device < 0:
		return _step(Vector2i.ZERO)
	return _step(_read_device(device))


func reset() -> void:
	_direction = Vector2i.ZERO
	_next_ms = 0


func _step(direction: Vector2i) -> Vector2i:
	var now := Time.get_ticks_msec()
	if direction == Vector2i.ZERO:
		_direction = Vector2i.ZERO
		return Vector2i.ZERO
	if direction != _direction:
		_direction = direction
		_next_ms = now + REPEAT_MS
		return direction
	if now >= _next_ms:
		_next_ms = now + REPEAT_MS
		return direction
	return Vector2i.ZERO


func _read_device(device: int) -> Vector2i:
	var x := Input.get_joy_axis(device, JOY_AXIS_LEFT_X)
	var y := Input.get_joy_axis(device, JOY_AXIS_LEFT_Y)
	if absf(x) > absf(y):
		if absf(x) > DEADZONE:
			return Vector2i(1 if x > 0.0 else -1, 0)
	elif absf(y) > DEADZONE:
		return Vector2i(0, 1 if y > 0.0 else -1)
	return Vector2i.ZERO
