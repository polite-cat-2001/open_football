class_name NetworkMatchAssets
extends RefCounted
# Ephemeral RAM-only asset layer for host match assets (Stage 2 / Ticket 12-13).
# v1 stub: provides the full static contract so UiAssets / KitTexture can check
# this layer first with zero disk I/O and zero overhead.


static func is_active() -> bool:
	return false


static func install(_bundle: Dictionary) -> bool:
	return false


static func clear() -> void:
	pass


static func team_crest(_team_id: int) -> Texture2D:
	return null


static func tournament_logo(_comp_id: String) -> Texture2D:
	return null


static func player_face(_player_id: int) -> Texture2D:
	return null


static func kit_texture(_team_id: int, _kit_id: String) -> Texture2D:
	return null
