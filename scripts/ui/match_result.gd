class_name MatchResultScreen
extends MatchOverScreen
# Match result: ADVANCE (main menu) and RESTART MATCH are live; highlights and
# performance are SOON placeholders, as is the right-hand info panel.

signal advance_requested
signal restart_requested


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


# A LAN rematch must go back through the network lobby, so the local restart is
# shown but dead instead of desyncing the peers.
func _apply_online() -> void:
	if _tiles.size() < 2:
		return
	var restart := _tiles[1]
	restart.set_page(UiText.t("result.restart_match"), "resume",
		UiText.t("result.online_lobby") if _online else "")
	restart.set_tile_disabled(_online)
