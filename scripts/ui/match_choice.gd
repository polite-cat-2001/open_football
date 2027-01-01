class_name MatchChoiceScreen
extends MatchOverScreen
# 90:00 draw: what happens next. The host (or P1 locally) picks classic extra
# time + penalties, the series (through the taker-order screen), or accepts the draw.

signal option_chosen(id: String)


func _tile_specs() -> Array:
	return [
		{"name": "ClassicTile", "id": "classic", "title_key": "result.choice.classic",
			"glyph": "resume"},
		{"name": "GoldenGoalTile", "id": "golden_goal",
			"title_key": "result.choice.golden_goal", "glyph": "trophy",
			"chip_key": "common.soon", "disabled": true},
		{"name": "PenaltiesTile", "id": "penalties",
			"title_key": "result.choice.penalties", "glyph": "pitch"},
		{"name": "DrawTile", "id": "draw", "title_key": "result.choice.draw",
			"glyph": "sides"},
	]


func _info_spec() -> Dictionary:
	return {"title_key": "result.match_info", "glyph": "tactics",
		"chip_key": "common.soon"}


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
	var specs := _tile_specs()
	for index in _tiles.size():
		var tile := _tiles[index]
		tile.set_tile_disabled(_online or index == 1)
		if _online:
			tile.set_page(tile.title, tile.glyph_name, UiText.t("result.choice.host_choosing"))
		elif index < specs.size():
			tile.set_page(_spec_title(specs[index]), String(specs[index].get("glyph", "")),
				_spec_chip(specs[index]))
	hints.set_status("")
