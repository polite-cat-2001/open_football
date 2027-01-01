extends SceneTree
# Verifies localized stadium perimeter ad boards:
# 1. All 18 locales define match.adboard.1..4 and resolve non-empty text for all 6 variants.
# 2. Email contact boards expose OPENFOOTBALL.GAME@GMAIL.COM cleanly across every locale.
# 3. Perimeter board variant mapping covers all 23 boards with zero adjacent duplicates.
# 4. GpfEnvironment replaces every mat03..mat25 surface with a 2048x128 mipmapped
#    colored banner + LED emission texture, and live locale switching refreshes them.

const AdBoards := preload("res://scripts/match/gpf_ad_boards.gd")

var _fails: Array[String] = []


func _init() -> void:
	call_deferred("_run")


func _check(cond: bool, msg: String) -> void:
	if cond:
		print("  ok: ", msg)
	else:
		_fails.append(msg)
		print("  FAIL: ", msg)


func _run() -> void:
	print("== check_gpf_ad_boards ==")

	# 1. All 18 locales define all 4 localized adboard callouts + email & website variants
	var keys_ok := true
	var literals_ok := true
	for lang_id in LocaleRegistry.ids():
		for i in AdBoards.VARIANT_COUNT:
			var txt := AdBoards.text_for_variant(lang_id, i)
			if txt.is_empty() or txt.begins_with("match.adboard."):
				keys_ok = false
				_check(false, "empty/untranslated variant %d for %s" % [i, lang_id])
			var lit := str(AdBoards.VARIANTS[i].get("literal", ""))
			if not lit.is_empty() and txt != lit:
				literals_ok = false
				_check(false, "literal variant %d mismatch for %s: %s" % [i, lang_id, txt])
	_check(keys_ok, "all 18 locales resolve all 6 banner variants")
	_check(literals_ok, "contact email and website URL variants render identically across all locales")

	# 2. Perimeter mapping covers all 23 boards with no adjacent duplicate variant
	var order: Array = AdBoards.PERIMETER_ORDER
	_check(order.size() == 23, "PERIMETER_ORDER covers all 23 boards")
	var no_adj_dup := true
	var seen_mats := {}
	for pos in order.size():
		var m := int(order[pos])
		var next_m := int(order[(pos + 1) % order.size()])
		seen_mats[m] = true
		if AdBoards.variant_for_material(m) == AdBoards.variant_for_material(next_m):
			no_adj_dup = false
			_check(false, "adjacent boards mat%02d and mat%02d share variant" % [m, next_m])
	_check(seen_mats.size() == 23 and no_adj_dup, "23 unique boards with zero adjacent duplicate colors")

	# 3. GpfEnvironment replaces all 23 ad board materials and updates on locale switch
	var ui_locale := get_root().get_node_or_null("UiLocale")
	if ui_locale != null:
		ui_locale.call("reset_for_tests", "en")

	var host := Node3D.new()
	get_root().add_child(host)
	var env := GpfEnvironment.new()
	host.add_child(env)
	env.setup(null, null, null)
	env.setup_stadium()
	env.setup_stadium_materials()

	var stadium := env.get_node_or_null("Stadium") as Node3D
	_check(stadium != null, "stadium instantiated")
	var en_textures: Dictionary = {}
	var replaced_count := 0
	var dims_ok := true
	var emission_ok := true
	for node in stadium.find_children("*", "MeshInstance3D", true, false):
		var mi := node as MeshInstance3D
		if mi.mesh == null:
			continue
		for s in mi.mesh.get_surface_count():
			var src := mi.mesh.surface_get_material(s)
			if src == null:
				continue
			var idx := GpfAssets.material_index(src.resource_name)
			if idx < 3 or idx > 25:
				continue
			var ov := mi.get_surface_override_material(s) as StandardMaterial3D
			if ov == null or ov.albedo_texture == null:
				dims_ok = false
				continue
			replaced_count += 1
			en_textures[idx] = ov.albedo_texture
			var tex_img := ov.albedo_texture.get_image()
			if tex_img == null or tex_img.get_width() != AdBoards.BOARD_WIDTH \
					or tex_img.get_height() != AdBoards.BOARD_HEIGHT or not tex_img.has_mipmaps():
				dims_ok = false
			if not ov.emission_enabled or ov.emission_texture != ov.albedo_texture \
					or ov.emission_operator != BaseMaterial3D.EMISSION_OP_MULTIPLY:
				emission_ok = false
			if src is StandardMaterial3D and ov.albedo_texture == (src as StandardMaterial3D).albedo_texture:
				_check(false, "mat%02d still uses original shipped ad texture" % idx)
	_check(replaced_count == 23, "all 23 ad board surfaces overridden (%d/23)" % replaced_count)
	_check(dims_ok, "all 23 ad board textures are %dx%d with mipmaps" % [AdBoards.BOARD_WIDTH, AdBoards.BOARD_HEIGHT])
	_check(emission_ok, "all 23 ad boards have multiply LED emission wired")

	# Switch locale to Russian and verify textures update
	if ui_locale != null:
		ui_locale.call("reset_for_tests", "ru")
	env.refresh_ad_boards()
	var updated_count := 0
	for node in stadium.find_children("*", "MeshInstance3D", true, false):
		var mi := node as MeshInstance3D
		if mi.mesh == null:
			continue
		for s in mi.mesh.get_surface_count():
			var src := mi.mesh.surface_get_material(s)
			if src == null:
				continue
			var idx := GpfAssets.material_index(src.resource_name)
			if idx < 3 or idx > 25:
				continue
			var ov := mi.get_surface_override_material(s) as StandardMaterial3D
			if ov != null and ov.albedo_texture != en_textures.get(idx):
				updated_count += 1
	_check(updated_count == 23, "locale switch en -> ru updated all 23 board textures (%d/23)" % updated_count)

	if ui_locale != null:
		ui_locale.call("reset_for_tests", "en")
	host.queue_free()
	await process_frame

	if _fails.is_empty():
		print("PASS: check_gpf_ad_boards")
		quit(0)
	else:
		print("FAIL (%d): %s" % [_fails.size(), ", ".join(_fails)])
		quit(1)
