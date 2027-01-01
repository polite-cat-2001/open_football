class_name NetworkMatchAssets
extends RefCounted
# Ephemeral RAM-only asset layer for host match assets (Stage 2 / Tickets 12-13).
# Holds decoded Texture2D objects and the wire-transferred MatchPackage strictly
# in RAM for a single network match. Zero files are ever written to disk.

const BUNDLE_VERSION := 1
const WIRE_MAGIC := "OFMB"
const MAX_COMPRESSED_BYTES := 4 * 1024 * 1024      # 4 MB
const MAX_UNCOMPRESSED_BYTES := 8 * 1024 * 1024    # 8 MB
const MAX_IMAGES := 45
const MAX_IMAGE_DIM := 1024
const MAX_CREST_DIM := 256
const MAX_LEAGUE_W := 139
const MAX_LEAGUE_H := 181
const MAX_KIT_DIM := 1024
const MAX_FACE_DIM := 128
const MAX_FACES_PER_TEAM := 18

static var _active := false
static var _match_package: Dictionary = {}
static var _team_crests: Dictionary = {}      # int(team_id) -> Texture2D
static var _tournament_logos: Dictionary = {} # String(comp_id) -> Texture2D
static var _player_faces: Dictionary = {}     # int(player_id) -> Texture2D
static var _kit_textures: Dictionary = {}     # String("<team_id>:<kit_id>") -> Texture2D
static var _last_error := ""


static func is_active() -> bool:
	return _active


static func last_error() -> String:
	return _last_error


static func match_package() -> Dictionary:
	return _match_package


static func team_crest(team_id: int) -> Texture2D:
	if not _active or team_id <= 0:
		return null
	return _team_crests.get(team_id, null) as Texture2D


static func tournament_logo(comp_id: String) -> Texture2D:
	if not _active or comp_id.is_empty():
		return null
	var direct := _tournament_logos.get(comp_id, null) as Texture2D
	if direct != null:
		return direct
	var canon := TournamentNames.canonical_id(comp_id)
	return _tournament_logos.get(canon, null) as Texture2D


static func player_face(player_id: int) -> Texture2D:
	if not _active or player_id <= 0:
		return null
	return _player_faces.get(player_id, null) as Texture2D


static func kit_texture(team_id: int, kit_id: String) -> Texture2D:
	if not _active or team_id <= 0 or kit_id.is_empty():
		return null
	var key := "%d:%s" % [team_id, kit_id.strip_edges().to_lower()]
	return _kit_textures.get(key, null) as Texture2D


static func clear() -> void:
	var was_active := _active
	_active = false
	_match_package = {}
	_team_crests.clear()
	_tournament_logos.clear()
	_player_faces.clear()
	_kit_textures.clear()
	_last_error = ""
	if was_active:
		_invalidate_render_caches()


# Host-side builder: collects the wire MatchPackage plus optional resized PNG
# assets strictly for the two match teams (<= 2 crests, <= 2 league logos,
# <= 2 PNG kits, <= 36 squad faces), respecting the 4 MB / 45 image budgets.
static func build_bundle(package: Dictionary, catalog: TeamCatalog,
		include_visuals: bool = true) -> Dictionary:
	_last_error = ""
	var wire_pkg := MatchPackage.to_wire_dict(package)
	if wire_pkg.is_empty():
		_last_error = "invalid match package"
		return {}
	var emblems := {}
	var league_logos := {}
	var kits := {}
	var faces := {}
	var face_order: Array[String] = []

	if include_visuals:
		var data_root := catalog.resolve_data_root() if catalog != null else TeamCatalog.new().resolve_data_root()
		var faces_dir := ProjectSettings.globalize_path("res://assets/faces").simplify_path()
		for side_key in ["home", "away"]:
			var team: Dictionary = package.get(side_key, {})
			if team.is_empty():
				continue
			var tid := int(team.get("database_id", 0))
			var lid := str(team.get("league_id", "")).strip_edges()
			if tid > 0 and not emblems.has(str(tid)):
				var emb_bytes := _load_and_fit_png(_find_emblem_path(tid, data_root), MAX_CREST_DIM, MAX_CREST_DIM)
				if not emb_bytes.is_empty():
					emblems[str(tid)] = emb_bytes
			if not lid.is_empty() and lid != "NAT" and not league_logos.has(lid):
				var lg_bytes := _load_and_fit_png(_find_tournament_logo_path(lid, data_root), MAX_LEAGUE_W, MAX_LEAGUE_H)
				if not lg_bytes.is_empty():
					league_logos[lid] = lg_bytes
			var kit_raw = team.get("kit", {})
			if tid > 0 and kit_raw is Dictionary:
				var kit_id := str((kit_raw as Dictionary).get("id", "main")).strip_edges().to_lower()
				if not kit_id.is_empty():
					var kit_path := str((kit_raw as Dictionary).get("texture_path", ""))
					if kit_path.is_empty():
						var kt_res := PatchRegistry.resolve_kit_texture(tid, kit_id)
						kit_path = str(kt_res.get("path", ""))
					if not kit_path.is_empty():
						var kit_bytes := _load_and_fit_png(kit_path, MAX_KIT_DIM, MAX_KIT_DIM)
						if not kit_bytes.is_empty():
							kits["%d:%s" % [tid, kit_id]] = kit_bytes
			var players: Array = team.get("players", [])
			var added_faces := 0
			for p_raw in players:
				if added_faces >= MAX_FACES_PER_TEAM:
					break
				if not (p_raw is Dictionary):
					continue
				var pid := int((p_raw as Dictionary).get("database_id", 0))
				if pid <= 0 or faces.has(str(pid)):
					continue
				var fpath := _find_face_path(pid, faces_dir)
				if fpath.is_empty():
					continue
				var fbytes := _load_and_fit_png(fpath, MAX_FACE_DIM, MAX_FACE_DIM)
				if not fbytes.is_empty():
					faces[str(pid)] = fbytes
					face_order.append(str(pid))
					added_faces += 1

	var bundle := {
		"version": BUNDLE_VERSION,
		"match_package": wire_pkg,
		"emblems": emblems,
		"league_logos": league_logos,
		"kits": kits,
		"faces": faces,
	}
	# Enforce MAX_IMAGES and MAX_COMPRESSED_BYTES by trimming trailing faces first.
	while _count_bundle_images(bundle) > MAX_IMAGES and not face_order.is_empty():
		var drop_id: String = face_order.pop_back()
		faces.erase(drop_id)
	var encoded := encode_bundle_bytes(bundle)
	while (encoded.is_empty() or encoded.size() > MAX_COMPRESSED_BYTES) and not face_order.is_empty():
		var drop_id: String = face_order.pop_back()
		faces.erase(drop_id)
		encoded = encode_bundle_bytes(bundle)
	return bundle


# Binary wire container: "OFMB" + uint32 header_len + JSON header + concatenated raw image bytes,
# then GZIP compressed. Much smaller than base64 JSON and strictly bounded on decode.
static func encode_bundle_bytes(bundle: Dictionary) -> PackedByteArray:
	if bundle.is_empty():
		return PackedByteArray()
	var header_images: Array = []
	var blobs: Array[PackedByteArray] = []
	var sections := [
		["emblem", bundle.get("emblems", {})],
		["tournament", bundle.get("league_logos", {})],
		["kit", bundle.get("kits", {})],
		["face", bundle.get("faces", {})],
	]
	for sec in sections:
		var kind: String = str(sec[0])
		var dict_raw = sec[1]
		if not (dict_raw is Dictionary):
			continue
		var d: Dictionary = dict_raw
		var keys: Array = d.keys()
		keys.sort()
		for k in keys:
			var raw_bytes = d[k]
			if raw_bytes is PackedByteArray and not (raw_bytes as PackedByteArray).is_empty():
				var buf: PackedByteArray = raw_bytes
				header_images.append({
					"kind": kind,
					"key": str(k),
					"size": buf.size(),
				})
				blobs.append(buf)

	var header := {
		"version": int(bundle.get("version", BUNDLE_VERSION)),
		"match_package": bundle.get("match_package", {}),
		"images": header_images,
	}
	var header_bytes := JSON.stringify(header).to_utf8_buffer()
	var total_uncompressed := 8 + header_bytes.size()
	for b in blobs:
		total_uncompressed += b.size()
	if total_uncompressed > MAX_UNCOMPRESSED_BYTES:
		return PackedByteArray()

	var raw := PackedByteArray()
	raw.resize(total_uncompressed)
	var magic := WIRE_MAGIC.to_ascii_buffer()
	for i in range(4):
		raw[i] = magic[i]
	raw.encode_u32(4, header_bytes.size())
	var offset := 8
	for i in range(header_bytes.size()):
		raw[offset + i] = header_bytes[i]
	offset += header_bytes.size()
	for b in blobs:
		for i in range(b.size()):
			raw[offset + i] = b[i]
		offset += b.size()
	return raw.compress(FileAccess.COMPRESSION_GZIP)


static func decode_bundle_bytes(compressed: PackedByteArray) -> Dictionary:
	_last_error = ""
	if compressed.is_empty():
		_last_error = "empty bundle buffer"
		return {}
	if compressed.size() > MAX_COMPRESSED_BYTES:
		_last_error = "compressed bundle exceeds %d bytes (%d)" % [MAX_COMPRESSED_BYTES, compressed.size()]
		return {}
	var raw := compressed.decompress_dynamic(MAX_UNCOMPRESSED_BYTES + 1, FileAccess.COMPRESSION_GZIP)
	if raw.is_empty():
		_last_error = "gzip decompression failed"
		return {}
	if raw.size() > MAX_UNCOMPRESSED_BYTES:
		_last_error = "uncompressed bundle exceeds %d bytes (%d)" % [MAX_UNCOMPRESSED_BYTES, raw.size()]
		return {}
	if raw.size() < 8:
		_last_error = "truncated bundle header"
		return {}
	var magic := raw.slice(0, 4).get_string_from_ascii()
	if magic != WIRE_MAGIC:
		_last_error = "invalid bundle magic: " + magic
		return {}
	var header_len := raw.decode_u32(4)
	if header_len <= 0 or 8 + header_len > raw.size():
		_last_error = "invalid header length"
		return {}
	var header_str := raw.slice(8, 8 + header_len).get_string_from_utf8()
	var parsed = JSON.parse_string(header_str)
	if typeof(parsed) != TYPE_DICTIONARY:
		_last_error = "invalid bundle JSON header"
		return {}
	var header: Dictionary = parsed
	var images_meta = header.get("images", [])
	if not (images_meta is Array):
		_last_error = "invalid images header"
		return {}
	if (images_meta as Array).size() > MAX_IMAGES:
		_last_error = "too many images in bundle (%d > %d)" % [(images_meta as Array).size(), MAX_IMAGES]
		return {}

	var emblems := {}
	var league_logos := {}
	var kits := {}
	var faces := {}
	var offset := 8 + header_len
	for item_raw in images_meta:
		if not (item_raw is Dictionary):
			_last_error = "invalid image entry"
			return {}
		var item: Dictionary = item_raw
		var sz := int(item.get("size", -1))
		if sz <= 0 or offset + sz > raw.size():
			_last_error = "truncated image payload"
			return {}
		var blob := raw.slice(offset, offset + sz)
		offset += sz
		var kind := str(item.get("kind", ""))
		var key := str(item.get("key", ""))
		match kind:
			"emblem":
				emblems[key] = blob
			"tournament":
				league_logos[key] = blob
			"kit":
				kits[key] = blob
			"face":
				faces[key] = blob
			_:
				_last_error = "unknown image kind: " + kind
				return {}
	return {
		"version": int(header.get("version", BUNDLE_VERSION)),
		"match_package": header.get("match_package", {}),
		"emblems": emblems,
		"league_logos": league_logos,
		"kits": kits,
		"faces": faces,
	}


static func install_bytes(compressed: PackedByteArray) -> bool:
	var bundle := decode_bundle_bytes(compressed)
	if bundle.is_empty():
		return false
	return install(bundle)


# Client-side RAM installer: validates all size/count/dimension limits into
# staging dictionaries first; on any violation returns false with ZERO partial
# state mutations and ZERO disk writes.
static func install(bundle: Dictionary) -> bool:
	_last_error = ""
	if bundle.is_empty():
		_last_error = "empty bundle"
		return false
	if bundle.has("compressed_bytes"):
		var cbytes = bundle.get("compressed_bytes")
		if not (cbytes is PackedByteArray):
			_last_error = "invalid compressed_bytes"
			return false
		return install_bytes(cbytes as PackedByteArray)

	var total_images := _count_bundle_images(bundle)
	if total_images > MAX_IMAGES:
		_last_error = "image count %d exceeds limit %d" % [total_images, MAX_IMAGES]
		return false

	var total_bytes := 0
	var pkg_raw = bundle.get("match_package", {})
	var staged_pkg := {}
	if pkg_raw is Dictionary and not (pkg_raw as Dictionary).is_empty():
		var pkg_json_size := JSON.stringify(pkg_raw).to_utf8_buffer().size()
		total_bytes += pkg_json_size
		if total_bytes > MAX_UNCOMPRESSED_BYTES:
			_last_error = "bundle payload exceeds %d bytes" % MAX_UNCOMPRESSED_BYTES
			return false
		staged_pkg = MatchPackage.from_wire_dict(pkg_raw as Dictionary)
		if staged_pkg.is_empty():
			_last_error = "failed to decode wire match_package"
			return false

	var staged_crests := {}
	var staged_logos := {}
	var staged_kits := {}
	var staged_faces := {}

	var decode_jobs := [
		["emblem", bundle.get("emblems", {}), staged_crests],
		["tournament", bundle.get("league_logos", {}), staged_logos],
		["kit", bundle.get("kits", {}), staged_kits],
		["face", bundle.get("faces", {}), staged_faces],
	]
	for job in decode_jobs:
		var kind: String = str(job[0])
		var src_raw = job[1]
		var dst: Dictionary = job[2]
		if not (src_raw is Dictionary):
			continue
		var src: Dictionary = src_raw
		for k in src:
			var raw_bytes = src[k]
			if not (raw_bytes is PackedByteArray):
				_last_error = "non-binary image entry for %s:%s" % [kind, str(k)]
				return false
			var buf: PackedByteArray = raw_bytes
			total_bytes += buf.size()
			if total_bytes > MAX_UNCOMPRESSED_BYTES:
				_last_error = "bundle uncompressed size exceeds %d bytes" % MAX_UNCOMPRESSED_BYTES
				return false
			var tex := _decode_texture_strict(buf)
			if tex == null:
				return false
			match kind:
				"emblem":
					var tid := int(str(k))
					if tid > 0:
						dst[tid] = tex
				"tournament":
					var cid := str(k).strip_edges()
					if not cid.is_empty():
						dst[cid] = tex
				"kit":
					var kkey := str(k).strip_edges().to_lower()
					if not kkey.is_empty():
						dst[kkey] = tex
				"face":
					var pid := int(str(k))
					if pid > 0:
						dst[pid] = tex

	# Atomic commit to RAM layer
	_active = true
	_match_package = staged_pkg
	_team_crests = staged_crests
	_tournament_logos = staged_logos
	_kit_textures = staged_kits
	_player_faces = staged_faces
	_invalidate_render_caches()
	return true


static func _count_bundle_images(bundle: Dictionary) -> int:
	var n := 0
	for k in ["emblems", "league_logos", "kits", "faces"]:
		var d = bundle.get(k, {})
		if d is Dictionary:
			n += (d as Dictionary).size()
	return n


static func _decode_texture_strict(buf: PackedByteArray) -> Texture2D:
	if buf.size() < 12:
		_last_error = "image buffer too small"
		return null
	var img := Image.new()
	var err := ERR_INVALID_DATA
	# PNG signature: 89 50 4E 47 0D 0A 1A 0A
	if buf[0] == 0x89 and buf[1] == 0x50 and buf[2] == 0x4E and buf[3] == 0x47:
		err = img.load_png_from_buffer(buf)
	# WebP signature: RIFF....WEBP
	elif buf[0] == 0x52 and buf[1] == 0x49 and buf[2] == 0x46 and buf[3] == 0x46 \
			and buf[8] == 0x57 and buf[9] == 0x45 and buf[10] == 0x42 and buf[11] == 0x50:
		err = img.load_webp_from_buffer(buf)
	else:
		_last_error = "unsupported image format (expected PNG or WebP)"
		return null
	if err != OK or img.is_empty():
		_last_error = "corrupt image payload (err=%d)" % err
		return null
	if img.get_width() <= 0 or img.get_height() <= 0 \
			or img.get_width() > MAX_IMAGE_DIM or img.get_height() > MAX_IMAGE_DIM:
		_last_error = "image dimensions %dx%d exceed %d limit" % [
			img.get_width(), img.get_height(), MAX_IMAGE_DIM]
		return null
	return ImageTexture.create_from_image(img)


static func _load_and_fit_png(abs_path: String, max_w: int, max_h: int) -> PackedByteArray:
	if abs_path.is_empty() or not FileAccess.file_exists(abs_path):
		return PackedByteArray()
	var img := Image.load_from_file(abs_path)
	if img == null or img.is_empty():
		return PackedByteArray()
	var w := img.get_width()
	var h := img.get_height()
	if w > max_w or h > max_h:
		var scale := minf(float(max_w) / float(w), float(max_h) / float(h))
		var nw := maxi(1, int(round(float(w) * scale)))
		var nh := maxi(1, int(round(float(h) * scale)))
		img.resize(nw, nh, Image.INTERPOLATE_LANCZOS)
	return img.save_png_to_buffer()


static func _find_emblem_path(team_id: int, data_root: String) -> String:
	var from_patch := PatchRegistry.resolve_media("emblems", str(team_id))
	if not from_patch.is_empty() and FileAccess.file_exists(from_patch):
		return from_patch
	var base := data_root.path_join("raster/teams_emblems/%d.png" % team_id)
	return base if FileAccess.file_exists(base) else ""


static func _find_tournament_logo_path(comp_id: String, data_root: String) -> String:
	var from_patch := PatchRegistry.resolve_media("tournament_logos", comp_id)
	if not from_patch.is_empty() and FileAccess.file_exists(from_patch):
		return from_patch
	var outline := data_root.path_join("raster/tournaments_outline/%s.png" % comp_id)
	if FileAccess.file_exists(outline):
		return outline
	var normal := data_root.path_join("raster/tournaments/%s.png" % comp_id)
	return normal if FileAccess.file_exists(normal) else ""


static func _find_face_path(player_id: int, faces_dir: String) -> String:
	var from_patch := PatchRegistry.resolve_media("faces", str(player_id))
	if not from_patch.is_empty() and FileAccess.file_exists(from_patch):
		return from_patch
	var base := faces_dir.path_join("%d.png" % player_id)
	return base if FileAccess.file_exists(base) else ""


static func _invalidate_render_caches() -> void:
	_call_script_static("res://scripts/data/ui_assets.gd", "clear_cache")
	_call_script_static("res://scripts/data/kit_texture.gd", "clear_cache")
	_call_script_static("res://scripts/ui/kit_thumbnail_3d.gd", "clear_cache")


static func _call_script_static(script_path: String, method: String) -> void:
	if not ResourceLoader.exists(script_path):
		return
	var scr = load(script_path)
	if scr != null and scr.has_method(method):
		scr.call(method)
