extends SceneTree
# Regression for the half-transparent bento tile: focus (mouse hover) during a
# delayed entrance fade used to cancel the tween before alpha reached 1.0.

var failures: Array[String] = []


func _init() -> void:
	call_deferred("_run")


func _check(condition: bool, message: String) -> void:
	if condition:
		print("  ok: ", message)
	else:
		failures.append(message)
		print("  FAIL: ", message)


func _run() -> void:
	print("== check_bento_tile ==")
	var host := Control.new()
	root.add_child(host)
	host.size = Vector2(400.0, 300.0)
	var tile := BentoTile.new()
	host.add_child(tile)
	tile.size = Vector2(200.0, 200.0)
	await process_frame

	tile.play_entrance(1, 0.5)
	_check(tile.modulate.a < 0.01, "the delayed entrance starts transparent")
	tile.grab_focus()
	await process_frame
	_check(is_equal_approx(tile.modulate.a, 1.0),
		"focus during the entrance restores full opacity")

	tile.release_focus()
	await process_frame
	_check(is_equal_approx(tile.modulate.a, 1.0),
		"leaving focus keeps full opacity")

	host.queue_free()
	await process_frame
	print("== check_bento_tile: ", "PASS" if failures.is_empty() else "FAIL",
		" (", failures.size(), " failures) ==")
	quit(0 if failures.is_empty() else 1)
