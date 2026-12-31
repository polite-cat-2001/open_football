class_name UiAssets
extends RefCounted
# Data-driven images for the ported menu UI (team crests, league logos, country
# flags, kits). The original loads these straight from the GameplayFootball data
# tree; Godot is not asked to import thousands of tiny PNGs, so they are read at
# runtime and cached.

static var _textures := {}
static var _mipmapped_textures := {}
static var _faces := {}
static var _face_root := ""
static var _data_root := ""
static var _fallback: Texture2D = null
static var _fallback_loaded := false
static var _placeholder: Texture2D = null
static var _placeholder_loaded := false

# The silhouette sits 6% inside its portrait slot, like a real cut-out whose
# head does not touch the top of the frame.
const PLACEHOLDER_INSET := 0.06


static func data_root() -> String:
	if _data_root.is_empty():
		_data_root = TeamCatalog.new().resolve_data_root()
	return _data_root


static func clear_cache(reset_roots: bool = false) -> void:
	_textures.clear()
	_mipmapped_textures.clear()
	_faces.clear()
	if reset_roots:
		_data_root = ""
		_face_root = ""
		_fallback = null
		_fallback_loaded = false


static func _load_abs_image(abs_path: String, mipmapped: bool) -> Texture2D:
	if abs_path.is_empty():
		return null
	var cache := _mipmapped_textures if mipmapped else _textures
	if cache.has(abs_path):
		return cache[abs_path]
	if not FileAccess.file_exists(abs_path):
		cache[abs_path] = null
		return null
	var image := Image.new()
	if image.load(abs_path) != OK:
		cache[abs_path] = null
		return null
	if mipmapped:
		image.convert(Image.FORMAT_RGBA8)
		image.generate_mipmaps()
	var texture := ImageTexture.create_from_image(image)
	cache[abs_path] = texture
	return texture


static func load_texture(relative_path: String) -> Texture2D:
	if relative_path.is_empty():
		return null
	return _load_abs_image(data_root().path_join(relative_path), false)


static func load_texture_mipmapped(relative_path: String) -> Texture2D:
	if relative_path.is_empty():
		return null
	return _load_abs_image(data_root().path_join(relative_path), true)


static func orange_fallback() -> Texture2D:
	if _fallback_loaded:
		return _fallback
	_fallback_loaded = true
	_fallback = load_texture("media/textures/orange.jpg")
	return _fallback


static func national_icon() -> Texture2D:
	return load_texture("media/textures/nationalteams.png")


# A team dict from the match package: uses the exact same unified emblem lookup
# as the menu and career screens, loaded with mipmaps for small HUD sizes.
static func package_crest(team: Dictionary) -> Texture2D:
	return _resolve_team_crest(team, true, true)


static func usable_texture(texture: Texture2D) -> Texture2D:
	# When a specific image is missing the data tree returns the original orange
	# placeholder; the design-system cards prefer their glyph fallback
	# (globe/shirt), so treat that placeholder as "no image".
	if texture == null:
		return null
	var fallback := orange_fallback()
	if fallback != null and texture == fallback:
		return null
	return texture


static func country_flag(country: Dictionary) -> Texture2D:
	var tm_id := str(country.get("tm_id", ""))
	if tm_id.begins_with("iso:"):
		var iso_tex := load_texture("databases/default/images_countries/iso_%s.png" % tm_id.substr(4).to_lower())
		if iso_tex != null:
			return iso_tex
	elif not tm_id.is_empty():
		var texture := load_texture("databases/default/images_countries/%s.png" % tm_id)
		if texture != null:
			return texture
	var iso2 := str(country.get("iso2", "")).to_lower()
	if not iso2.is_empty():
		var iso_tex := load_texture("databases/default/images_countries/iso_%s.png" % iso2)
		if iso_tex != null:
			return iso_tex
	return orange_fallback()


static func league_logo(league: Dictionary) -> Texture2D:
	# Priority: NetworkMatchAssets -> PatchRegistry (overlay -> active DB cosmetics)
	# -> base data_root (raster/tournaments_outline -> raster/tournaments -> legacy).
	var public_id := str(league.get("id", ""))
	if not public_id.is_empty():
		var net_tex := NetworkMatchAssets.tournament_logo(public_id)
		if net_tex != null:
			return net_tex
		var patch_path := PatchRegistry.resolve_media("tournament_logos", public_id, true)
		if not patch_path.is_empty():
			var patch_tex := usable_texture(_load_abs_image(patch_path, true))
			if patch_tex != null:
				return patch_tex
		var current_outlined := load_texture_mipmapped(
			"raster/tournaments_outline/%s.png" % public_id)
		if current_outlined != null:
			return current_outlined
		var current := load_texture_mipmapped(
			"raster/tournaments/%s.png" % public_id)
		if current != null:
			return current
	# Legacy media names stay keyed by the old numeric league id; the league's
	# public id is its transfermarkt code.
	var legacy_id := int(league.get("legacy_id", 0))
	if legacy_id > 0:
		var outlined := load_texture_mipmapped(
			"databases/default/images_leagues_outline/%d.png" % legacy_id)
		if outlined != null:
			return outlined
	var url := str(league.get("logo_url", ""))
	if not url.is_empty():
		var texture := load_texture("databases/default/%s" % url)
		if texture != null:
			return texture
	if legacy_id > 0:
		var imported := load_texture_mipmapped(
			"databases/default/images_leagues/%d.png" % legacy_id)
		if imported != null:
			return imported
	return orange_fallback()


static func tournament_logo(competition_id: String) -> Texture2D:
	# Downloaded from Transfermarkt into the data root (gitignored); a missing
	# file is a monogram in the UI, not a placeholder picture.
	if competition_id.is_empty():
		return null
	var net_tex := NetworkMatchAssets.tournament_logo(competition_id)
	if net_tex != null:
		return net_tex
	var patch_path := PatchRegistry.resolve_media("tournament_logos", competition_id, false)
	if not patch_path.is_empty():
		var patch_tex := usable_texture(_load_abs_image(patch_path, true))
		if patch_tex != null:
			return patch_tex
	return load_texture_mipmapped("raster/tournaments/%s.png" % competition_id)


static func team_logo(team: Dictionary) -> Texture2D:
	var texture := _resolve_team_crest(team, false, true)
	if texture != null:
		return texture
	# No legacy images_teams/<id>.png fallback on purpose: those copies were made
	# in several runs and can hold another club's emblem (id 131 = Barcelona had
	# Tacoma's). A missing emblem shows the card's designed glyph instead.
	return orange_fallback()


# Unified club crest lookup for career/HUD/tables (mipmapped by default; returns
# null instead of the orange placeholder when no emblem exists).
static func club_crest(club: Dictionary, mipmapped: bool = true) -> Texture2D:
	return _resolve_team_crest(club, mipmapped, true)


# Unified club crest lookup when a caller holds a club id and/or a stored logo
# path string. Always checks NetworkMatchAssets and PatchRegistry before falling
# back to base data/raster/teams_emblems/<id>.png.
static func club_crest_from_ref(club_id = null, path: String = "",
		mipmapped: bool = true) -> Texture2D:
	var tid := _parse_team_id(club_id)
	if tid <= 0 and not path.is_empty():
		tid = _emblem_id_from_path(path)
	if tid > 0:
		return _resolve_team_crest({
			"id": tid,
			"career_logo": path,
		}, mipmapped, true)
	if not path.is_empty():
		return usable_texture(_load_image(path.trim_prefix("/"), mipmapped))
	return null


# Canonical club logo path reference for career models and snapshots.
static func club_logo_ref(club: Dictionary) -> String:
	var raw_career = club.get("career_logo")
	var career_url := (str(raw_career) if raw_career != null else "").strip_edges()
	if not career_url.is_empty():
		return career_url
	var raw_logo = club.get("logo", club.get("logo_url", ""))
	var logo_url := (str(raw_logo) if raw_logo != null else "").strip_edges()
	if not logo_url.is_empty():
		return logo_url
	var tid := _parse_team_id(
		club.get("id", club.get("club_id", club.get("database_id", 0))))
	if tid > 0 and str(club.get("league_id", "")) != TeamCatalog.NATIONAL_LEAGUE_ID:
		return "raster/teams_emblems/%d.png" % tid
	return ""


static func _parse_team_id(raw) -> int:
	if raw == null:
		return 0
	if raw is int:
		return raw
	if raw is float:
		return int(raw)
	var text := str(raw).strip_edges()
	return int(text) if text.is_valid_int() else 0


static func _emblem_id_from_path(path: String) -> int:
	var clean := path.trim_prefix("/").strip_edges()
	const PREFIX := "raster/teams_emblems/"
	if not clean.begins_with(PREFIX) or not clean.ends_with(".png"):
		return 0
	var stem := clean.substr(PREFIX.length(), clean.length() - PREFIX.length() - 4)
	return int(stem) if stem.is_valid_int() else 0


static func _load_image(relative_path: String, mipmapped: bool) -> Texture2D:
	return load_texture_mipmapped(relative_path) if mipmapped else load_texture(relative_path)


static func _resolve_team_crest(team: Dictionary, mipmapped: bool,
		allow_emblem_id_fallback: bool) -> Texture2D:
	# Single crest source of truth shared by career, shell menus, and match HUD:
	# 0. NetworkMatchAssets -> PatchRegistry (overlay -> active DB cosmetics).
	var raw_id = team.get("id", team.get("database_id", team.get("club_id", 0)))
	var team_id := _parse_team_id(raw_id)
	var raw_career = team.get("career_logo")
	var career_url := (str(raw_career) if raw_career != null else "").strip_edges()
	var raw_url = team.get("logo_url", team.get("logo", ""))
	var url := (str(raw_url) if raw_url != null else "").trim_prefix("/").strip_edges()
	if team_id <= 0:
		team_id = _emblem_id_from_path(career_url)
	if team_id <= 0:
		team_id = _emblem_id_from_path(url)
	if team_id > 0:
		var net_tex := NetworkMatchAssets.team_crest(team_id)
		if net_tex != null:
			return net_tex
		var patch_path := PatchRegistry.resolve_media("emblems", str(team_id), false)
		if not patch_path.is_empty():
			var patch_tex := usable_texture(_load_abs_image(patch_path, mipmapped))
			if patch_tex != null:
				return patch_tex
	# 1. National teams: country flag (by country_id), else their own logo_url.
	var raw_country = team.get("country_id")
	var country_id := _parse_team_id(raw_country)
	if str(team.get("league_id", "")) == TeamCatalog.NATIONAL_LEAGUE_ID and country_id > 0:
		var flag := usable_texture(_load_image(
			"databases/default/images_countries/%d.png" % country_id,
			mipmapped))
		if flag != null:
			return flag
	# 2. Club emblem from the unified career/game database (raster/teams_emblems/<id>.png).
	if not career_url.is_empty():
		var career_texture := usable_texture(
			_load_image(career_url.trim_prefix("/"), mipmapped))
		if career_texture != null:
			return career_texture
	# 3. Explicit logo_url (national team logos or test fixtures); accept both
	#    already-prefixed MatchPackage paths and bare database-relative paths.
	if not url.is_empty():
		var rel := url if (url.begins_with("databases/") or url.begins_with("raster/")
			or url.begins_with("media/")) else "databases/default/%s" % url
		var texture := usable_texture(_load_image(rel, mipmapped))
		if texture != null:
			return texture
	# 4. Clubs without an explicit career_logo/logo_url (clean base, ui_lab stubs,
	#    or custom datapacks): look up the unified raster/teams_emblems/<id>.png,
	#    never the stale images_teams/<id>.png and never for NAT teams.
	if allow_emblem_id_fallback and team_id > 0 \
			and str(team.get("league_id", "")) != TeamCatalog.NATIONAL_LEAGUE_ID:
		var emblem := usable_texture(
			_load_image("raster/teams_emblems/%d.png" % team_id, mipmapped))
		if emblem != null:
			return emblem
	return null


static func player_face(tm_id: int) -> Texture2D:
	# Player portraits live in active patches (faces/<id>.png) or res://assets/faces.
	if tm_id <= 0:
		return null
	var patch_path := PatchRegistry.resolve_media("faces", str(tm_id), false)
	if not patch_path.is_empty():
		if _faces.has(patch_path):
			var cached_patch: Texture2D = _faces[patch_path]
			if cached_patch != null:
				return cached_patch
		elif FileAccess.file_exists(patch_path):
			var p_img := Image.new()
			if p_img.load(patch_path) == OK:
				var p_tex := ImageTexture.create_from_image(p_img)
				_faces[patch_path] = p_tex
				return p_tex
			_faces[patch_path] = null
	if _face_root.is_empty():
		if OS.has_feature("standalone"):
			_face_root = OS.get_executable_path().get_base_dir().path_join("assets/faces")
		else:
			_face_root = ProjectSettings.globalize_path("res://assets/faces")
	var path := _face_root.path_join("%d.png" % tm_id)
	if _faces.has(path):
		return _faces[path]
	if not FileAccess.file_exists(path):
		_faces[path] = null
		return null
	var image := Image.new()
	if image.load(path) != OK:
		_faces[path] = null
		return null
	var texture := ImageTexture.create_from_image(image)
	_faces[path] = texture
	return texture


static func player_placeholder() -> Texture2D:
	# Portrait fallback, ported from the prototype's PlayerPhoto.svelte: a white
	# bust mask (assets/faces is gitignored, so a missing face is normal).
	if not _placeholder_loaded:
		_placeholder_loaded = true
		_placeholder = load("res://assets/ui/portraits/player_placeholder.png")
	return _placeholder


static func draw_player_placeholder(target: CanvasItem, rect: Rect2, ink: Color) -> void:
	if rect.size.x <= 2.0 or rect.size.y <= 2.0:
		return
	var texture := player_placeholder()
	if texture == null:
		return
	# Fit the bust mask inside the portrait box (contain, bottom-aligned) so wide
	# slots never crop the top of the head while keeping subtle headroom.
	var shrink := rect.size * PLACEHOLDER_INSET
	var inner := Rect2(rect.position + Vector2(shrink.x * 0.5, shrink.y), rect.size - shrink)
	var texture_size := Vector2(texture.get_size())
	if texture_size.x <= 0.0 or texture_size.y <= 0.0:
		return
	var scale := minf(inner.size.x / texture_size.x, inner.size.y / texture_size.y)
	var draw_size := texture_size * scale
	var dest := Rect2(
		Vector2(inner.position.x + (inner.size.x - draw_size.x) * 0.5,
			inner.end.y - draw_size.y),
		draw_size)
	target.draw_texture_rect(texture, dest, false, ink.lerp(Color.WHITE, 0.7))


static func kit_texture(team: Dictionary, kit: int) -> Texture2D:
	var url := str(team.get("kit_url", ""))
	if url.is_empty():
		return null
	var suffix := "%02d" % kit
	var texture := load_texture("databases/default/%s_kit_%s.png" % [url, suffix])
	return texture
