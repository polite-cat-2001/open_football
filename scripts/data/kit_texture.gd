class_name KitTexture
extends RefCounted
# The model ships one neutral UV mask atlas (gpf_fullbody_gpf_kit.png) whose
# non-black islands cover shirt (UV.y < 419/1024), shorts (419/1024..583/1024)
# and socks (UV.y >= 583/1024), matching kit-generator / template_kit.png.
# The runtime path applies kit_uv.gdshader to gpf_kit surfaces with separate
# shirt/shorts/socks colours, shirt-only patterns, and the original cloth
# normal map. texture_for() is the CPU fallback used by tests/tools.

const BASE_PATH := "res://assets/models/gpf_fullbody_gpf_kit.png"
const NORMAL_PATH := "res://assets/models/gpf_fullbody_kit_UVWnormal.png"
const SHADER_PATH := "res://shaders/kit_uv.gdshader"
const SHIRT_Y_END := 419.0 / 1024.0
const SHORTS_Y_END := 583.0 / 1024.0
const SLEEVE_HALF_U := 0.145
const MAX_CUSTOM_TEXTURE_DIM := 2048
const MIN_RECOMMENDED_DIM := 256
const PATTERNS := ["plain", "stripes", "halves", "hoops", "sash"]
const PATTERN_IDS := {
	"plain": 0,
	"stripes": 1,
	"halves": 2,
	"hoops": 3,
	"sash": 4,
}

static var _cache := {}
static var _materials := {}
static var _inner_materials := {}
static var _custom_textures := {}
static var _base_image: Image = null
static var _base_loaded := false
static var _base_texture: Texture2D = null
static var _normal_texture: Texture2D = null
static var _normal_loaded := false
static var _shader: Shader = null
static var _shader_loaded := false


static func texture_for(kit: Dictionary) -> Texture2D:
	if kit.is_empty():
		return null
	var key := _key(kit)
	if _cache.has(key):
		return _cache[key]
	var base := _load_base()
	if base == null:
		_cache[key] = null
		return null
	var image := _generate(base, kit)
	var texture := ImageTexture.create_from_image(image)
	_cache[key] = texture
	return texture


static func material_for(kit: Dictionary, shade: float = 1.0) -> ShaderMaterial:
	if kit.is_empty():
		return null
	var is_inner := shade < 0.999
	var bucket := _inner_materials if is_inner else _materials
	var base_key := key_for(kit)
	var key := base_key if not is_inner else "%s|%.2f" % [base_key, shade]
	if bucket.has(key):
		return bucket[key]
	var shader := _load_shader()
	var base := _load_base_texture()
	if shader == null or base == null:
		bucket[key] = null
		return null
	var material := ShaderMaterial.new()
	material.shader = shader
	material.set_shader_parameter("base_mask", base)
	var normal_map := _load_normal_texture()
	if normal_map != null:
		material.set_shader_parameter("normal_map", normal_map)
		material.set_shader_parameter("has_normal_map", true)
	var shirt_color := _color(kit.get("shirt"), Color.WHITE)
	material.set_shader_parameter("shirt_color", shirt_color)
	material.set_shader_parameter("shorts_color",
		_color(kit.get("shorts"), Color(0.96, 0.97, 0.98)))
	material.set_shader_parameter("socks_color",
		_color(kit.get("socks"), shirt_color))
	var pattern := str(kit.get("pattern", "plain"))
	material.set_shader_parameter("pattern", int(PATTERN_IDS.get(pattern, 0)))
	material.set_shader_parameter("pattern_color",
		_color(kit.get("pattern_color"), shirt_color))
	var custom_tex := _resolve_custom_texture(kit)
	if custom_tex != null:
		material.set_shader_parameter("has_custom_texture", true)
		material.set_shader_parameter("custom_texture", custom_tex)
	else:
		material.set_shader_parameter("has_custom_texture", false)
	material.set_shader_parameter("shade_multiplier", shade)
	bucket[key] = material
	return material


static func apply_to_body(body: Node3D, kit: Dictionary) -> bool:
	var material := material_for(kit)
	if material == null:
		return apply_color_to_body(body, _color(kit.get("shirt"), Color.WHITE))
	var inner_material: ShaderMaterial = null
	var applied := false
	for mesh in body.find_children("*", "MeshInstance3D", true, false):
		var mesh_instance := mesh as MeshInstance3D
		if mesh_instance == null or mesh_instance.mesh == null:
			continue
		for surface in mesh_instance.mesh.get_surface_count():
			var source := mesh_instance.mesh.surface_get_material(surface)
			if source == null:
				continue
			if source.resource_name == "gpf_kit":
				mesh_instance.set_surface_override_material(surface, material)
				applied = true
			elif source.resource_name == "gpf_kit_inner":
				if inner_material == null:
					inner_material = material_for(kit, 0.38)
				mesh_instance.set_surface_override_material(surface, inner_material)
				applied = true
	return applied


static func apply_color_to_body(body: Node3D, color: Color) -> bool:
	var applied := false
	for mesh in body.find_children("*", "MeshInstance3D", true, false):
		var mesh_instance := mesh as MeshInstance3D
		if mesh_instance == null or mesh_instance.mesh == null:
			continue
		for surface in mesh_instance.mesh.get_surface_count():
			var material := mesh_instance.mesh.surface_get_material(surface)
			if material == null or material.resource_name != "gpf_kit":
				continue
			var tinted := material.duplicate() as StandardMaterial3D
			if tinted == null:
				continue
			tinted.albedo_texture = null
			tinted.albedo_color = color
			mesh_instance.set_surface_override_material(surface, tinted)
			applied = true
	return applied


static func clear_cache() -> void:
	_cache.clear()
	_materials.clear()
	_inner_materials.clear()
	_custom_textures.clear()


static func _resolve_custom_texture(kit: Dictionary) -> Texture2D:
	if NetworkMatchAssets.is_active():
		var net_tid := int(kit.get("team_id", kit.get("_team_id", 0)))
		var net_kid := str(kit.get("id", ""))
		if net_tid > 0 and not net_kid.is_empty():
			var net_tex := NetworkMatchAssets.kit_texture(net_tid, net_kid)
			if net_tex != null:
				return net_tex
	var tex_path := str(kit.get("texture_path", "")).strip_edges()
	if tex_path.is_empty():
		return null
	var mtime := int(kit.get("texture_mtime", 0))
	return _load_custom_texture(tex_path, mtime)


static func _load_custom_texture(path: String, mtime: int) -> Texture2D:
	var ckey := "%s|%d" % [path, mtime]
	if _custom_textures.has(ckey):
		return _custom_textures[ckey]
	if not FileAccess.file_exists(path):
		push_warning("KitTexture: custom kit PNG not found: %s" % path)
		_custom_textures[ckey] = null
		return null
	var image := Image.new()
	var err := image.load(path)
	if err != OK or image.is_empty():
		push_warning("KitTexture: failed to load custom kit PNG '%s' (err %d); falling back to procedural kit" % [path, err])
		_custom_textures[ckey] = null
		return null
	var w := image.get_width()
	var h := image.get_height()
	if w > MAX_CUSTOM_TEXTURE_DIM or h > MAX_CUSTOM_TEXTURE_DIM:
		var scale := minf(float(MAX_CUSTOM_TEXTURE_DIM) / float(w), float(MAX_CUSTOM_TEXTURE_DIM) / float(h))
		var nw := maxi(1, int(round(float(w) * scale)))
		var nh := maxi(1, int(round(float(h) * scale)))
		push_warning("KitTexture: custom kit PNG '%s' (%dx%d) exceeds %dpx; downscaling to %dx%d" % [
			path, w, h, MAX_CUSTOM_TEXTURE_DIM, nw, nh,
		])
		image.resize(nw, nh, Image.INTERPOLATE_LANCZOS)
	elif w < MIN_RECOMMENDED_DIM or h < MIN_RECOMMENDED_DIM or w != h:
		push_warning("KitTexture: custom kit PNG '%s' has non-standard dimensions (%dx%d; recommended square >= %dpx)" % [
			path, w, h, MIN_RECOMMENDED_DIM,
		])
	image.convert(Image.FORMAT_RGBA8)
	image.generate_mipmaps()
	var tex := ImageTexture.create_from_image(image)
	_custom_textures[ckey] = tex
	return tex


static func _load_shader() -> Shader:
	if _shader_loaded:
		return _shader
	_shader_loaded = true
	_shader = load(SHADER_PATH) as Shader
	if _shader == null:
		push_warning("KitTexture: could not load " + SHADER_PATH)
	return _shader


static func _load_base_texture() -> Texture2D:
	if _base_texture != null:
		return _base_texture
	_base_texture = load(BASE_PATH) as Texture2D
	if _base_texture == null:
		push_warning("KitTexture: could not load " + BASE_PATH)
	return _base_texture


static func _load_normal_texture() -> Texture2D:
	if _normal_loaded:
		return _normal_texture
	_normal_loaded = true
	if ResourceLoader.exists(NORMAL_PATH):
		_normal_texture = load(NORMAL_PATH) as Texture2D
	return _normal_texture


static func _load_base() -> Image:
	if _base_loaded:
		return _base_image
	_base_loaded = true
	var texture := load(BASE_PATH) as Texture2D
	if texture == null:
		push_warning("KitTexture: could not load " + BASE_PATH)
		return null
	var image := texture.get_image()
	if image == null:
		return null
	image.convert(Image.FORMAT_RGBA8)
	_base_image = image
	return _base_image


static func _generate(base: Image, kit: Dictionary) -> Image:
	var width := base.get_width()
	var height := base.get_height()
	var shirt := _color(kit.get("shirt"), Color.WHITE)
	var shorts := _color(kit.get("shorts"), Color(0.96, 0.97, 0.98))
	var socks := _color(kit.get("socks"), shirt)
	var pattern := str(kit.get("pattern", "plain"))
	if not PATTERNS.has(pattern):
		pattern = "plain"
	var pattern_color := _color(kit.get("pattern_color"), shirt)
	var image := Image.create(width, height, false, Image.FORMAT_RGBA8)
	var inv_w := 1.0 / maxf(1.0, float(width))
	var inv_h := 1.0 / maxf(1.0, float(height))
	for y in height:
		var v := (float(y) + 0.5) * inv_h
		for x in width:
			var source := base.get_pixel(x, y)
			if not _is_inside(source):
				image.set_pixel(x, y, Color(0.0, 0.0, 0.0, 1.0))
				continue
			if v < SHIRT_Y_END:
				var u := (float(x) + 0.5) * inv_w
				var color := shirt
				if pattern != "plain" and _pattern_on(u, v, pattern):
					color = pattern_color
				image.set_pixel(x, y, color)
			elif v < SHORTS_Y_END:
				image.set_pixel(x, y, shorts)
			else:
				image.set_pixel(x, y, socks)
	image.generate_mipmaps()
	return image


static func _is_inside(color: Color) -> bool:
	return maxf(color.r, maxf(color.g, color.b)) > 0.15


static func _pattern_on(u: float, v: float, pattern: String) -> bool:
	match pattern:
		"stripes":
			var d := absf(fposmod(u, 0.5) - 0.25)
			return d < SLEEVE_HALF_U and int(floor(d * 28.0 + 0.5)) % 2 == 1
		"halves":
			return fposmod(u, 0.5) >= 0.25
		"hoops":
			return int(floor(v * (1024.0 / 48.0))) % 2 == 0
		"sash":
			return fposmod((u - v) * (1024.0 / 80.0), 1.0) < 0.5
	return false


static func _color(value, fallback: Color) -> Color:
	if value is Color:
		return value
	var text := str(value).strip_edges()
	if text.is_empty():
		return fallback
	if not text.begins_with("#"):
		text = "#" + text
	return Color.from_string(text, fallback)


static func key_for(kit: Dictionary) -> String:
	var tex_path := str(kit.get("texture_path", ""))
	var tex_mtime := int(kit.get("texture_mtime", 0))
	var net_flag := "net1:%s:%s" % [str(kit.get("team_id", kit.get("_team_id", ""))), str(kit.get("id", ""))] \
		if NetworkMatchAssets.is_active() else "net0"
	return "%s|%s|%s|%s|%s|%s|%d|%s" % [
		str(kit.get("shirt", "")),
		str(kit.get("shorts", "")),
		str(kit.get("socks", "")),
		str(kit.get("pattern", "plain")),
		str(kit.get("pattern_color", "")),
		tex_path,
		tex_mtime,
		net_flag,
	]


static func _key(kit: Dictionary) -> String:
	return key_for(kit)
