class_name MatchResultScreen
extends MatchOverScreen
# Match result: ADVANCE (main menu) and RESTART MATCH are live; highlights and
# performance are SOON placeholders, as is the right-hand info panel.

signal advance_requested
signal restart_requested

var _career := false


func set_career(enabled: bool) -> void:
	_career = enabled
	_apply_restart_state()


func _tile_specs() -> Array:
	return [
		{"name": "AdvanceTile", "id": "advance", "title": "ADVANCE",
			"glyph": "exit"},
		{"name": "RestartTile", "id": "restart", "title": "RESTART MATCH",
			"glyph": "resume"},
		{"name": "HighlightsTile", "id": "highlights",
			"title": "MATCH HIGHLIGHTS", "glyph": "replay", "chip": "SOON",
			"disabled": true},
		{"name": "PerformanceTile", "id": "performance", "title": "PERFORMANCE",
			"glyph": "skills", "chip": "SOON", "disabled": true},
	]


func _info_spec() -> Dictionary:
	return {"title": "PLAYER PERFORMANCE", "glyph": "ratings", "chip": "SOON"}


func _on_tile_pressed(id: String) -> void:
	if id == "advance":
		advance_requested.emit()
	elif id == "restart":
		restart_requested.emit()


# A LAN rematch must go back through the network lobby, and a career match
# cannot be restarted once kicked off, so the local restart is shown disabled.
func _apply_online() -> void:
	_apply_restart_state()


func _apply_restart_state() -> void:
	if _tiles.size() < 2:
		return
	var restart := _tiles[1]
	if _career:
		restart.set_page("RESTART MATCH", "resume", "CAREER")
		restart.set_tile_disabled(true)
	elif _online:
		restart.set_page("RESTART MATCH", "resume", "ONLINE LOBBY")
		restart.set_tile_disabled(true)
	else:
		restart.set_page("RESTART MATCH", "resume", "")
		restart.set_tile_disabled(false)
