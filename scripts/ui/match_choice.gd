class_name MatchChoiceScreen
extends MatchOverScreen
# 90:00 draw: what happens next. The host (or P1 locally) picks classic extra
# time + penalties, the series (through the taker-order screen), or accepts the draw.

signal option_chosen(id: String)


func _tile_specs() -> Array:
	return [
		{"name": "ClassicTile", "id": "classic", "title": "CLASSIC",
			"glyph": "resume"},
		{"name": "GoldenGoalTile", "id": "golden_goal",
			"title": "GOLDEN GOAL", "glyph": "trophy", "chip": "SOON",
			"disabled": true},
		{"name": "PenaltiesTile", "id": "penalties", "title": "PENALTIES",
			"glyph": "pitch"},
		{"name": "DrawTile", "id": "draw", "title": "DRAW", "glyph": "sides"},
	]


func _info_spec() -> Dictionary:
	return {"title": "MATCH INFO", "glyph": "tactics", "chip": "SOON"}


func _on_tile_pressed(id: String) -> void:
	if _online:
		return
	option_chosen.emit(id)


func handle_nav(direction: Vector2i) -> bool:
	if _online:
		return true
	return super.handle_nav(direction)


# Thin client: the host decides, so every tile is dimmed and dead locally and
# carries the host-choosing chip (the slot the SOON placeholders use).
func _apply_online() -> void:
	for index in _tiles.size():
		var tile := _tiles[index]
		tile.set_tile_disabled(_online or index == 1)
		if _online:
			tile.set_page(tile.title, tile.glyph_name, "HOST CHOOSING")
	hints.set_status("")
