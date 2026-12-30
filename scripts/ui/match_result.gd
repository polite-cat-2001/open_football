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
		{"name": "AdvanceTile", "id": "advance", "title_key": "result.advance",
			"glyph": "exit"},
		{"name": "RestartTile", "id": "restart", "title_key": "result.restart_match",
			"glyph": "resume"},
		{"name": "HighlightsTile", "id": "highlights",
			"title_key": "result.match_highlights", "glyph": "replay",
			"chip_key": "common.soon", "disabled": true},
		{"name": "PerformanceTile", "id": "performance",
			"title_key": "result.performance", "glyph": "skills",
			"chip_key": "common.soon", "disabled": true},
	]


func _info_spec() -> Dictionary:
	return {"title_key": "result.player_performance", "glyph": "ratings",
		"chip_key": "common.soon"}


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
		restart.set_page(UiText.t("result.restart_match"), "resume",
			UiText.t("menu.career"))
		restart.set_tile_disabled(true)
	elif _online:
		restart.set_page(UiText.t("result.restart_match"), "resume",
			UiText.t("result.online_lobby"))
		restart.set_tile_disabled(true)
	else:
		restart.set_page(UiText.t("result.restart_match"), "resume", "")
		restart.set_tile_disabled(false)
