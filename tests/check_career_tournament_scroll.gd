extends SceneTree
# The tournament screen opens on the club's current table: with four current
# tables, the club in the bottom-right one must make the view scroll down.
#
# Run:  godot --headless --path . -s res://tests/check_career_tournament_scroll.gd

const SIZE := Vector2i(1920, 1080)

var failures: Array[String] = []


func _init() -> void:
	call_deferred("_run")


func _check(condition: bool, message: String) -> void:
	if condition:
		print("  ok: ", message)
	else:
		failures.append(message)
		print("  FAIL: ", message)


func _frames(count: int) -> void:
	for index in count:
		await process_frame


func _rows(own: bool) -> Array:
	var rows: Array = []
	for index in range(20):
		var club_id := "71" if own and index == 6 else str(100 + index)
		rows.append({
			"club_id": club_id, "club_name": "Club %02d" % (index + 1),
			"position": index + 1, "played": 5, "won": 3, "drawn": 1,
			"lost": 1, "goals_for": 10, "goals_against": 5,
			"goal_difference": 5, "points": 10, "own": own and index == 6,
		})
	return rows


func _model() -> Dictionary:
	var tables: Array = []
	for index in range(4):
		tables.append({
			"id": "group_%d" % index, "label": "GROUP " + String.chr(65 + index),
			"stage_label": "GROUP " + String.chr(65 + index),
			"rows": _rows(index == 3), "markers": [], "note": "",
			"current": true, "meta": "MATCHDAY 5 / 10",
		})
	return {
		"club_id": "71",
		"competitions": [{"id": "TEST", "kind": "league", "label": "Test",
			"country": "Test", "logo_type": "league"}],
		"sections": {"TEST": {
			"id": "TEST", "kind": "league", "label": "Test", "eyebrow": "TEST",
			"view": "tables", "meta": "4 TABLES", "note": "",
			"tables": tables,
		}},
	}


func _run() -> void:
	var viewport := SubViewport.new()
	viewport.size = SIZE
	viewport.render_target_update_mode = SubViewport.UPDATE_ALWAYS
	root.add_child(viewport)
	var host := Control.new()
	host.theme = UiTheme.load_or_build()
	viewport.add_child(host)
	host.size = Vector2(SIZE)
	var view := CareerTournamentView.new()
	host.add_child(view)
	view.set_size(Vector2(SIZE))
	view.layout_overlay(Rect2(Vector2.ZERO, Vector2(SIZE)))
	view.setup(_model())
	view.open()
	await _frames(4)
	var scroll = view.get("_scroll")
	_check(scroll != null, "the screen has a scroll container")
	if scroll != null:
		_check(int(view.get("_own_table_y")) > 0,
			"the club's table is the bottom grid row")
		_check(scroll.scroll_vertical > 0,
			"opening scrolls to the club's current table")
	view.close()
	viewport.queue_free()
	print("== check_career_tournament_scroll: ",
		"PASS" if failures.is_empty() else "FAIL", " (", failures.size(),
		" failures) ==")
	quit(0 if failures.is_empty() else 1)
