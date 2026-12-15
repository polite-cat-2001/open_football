extends SceneTree
# Headless check for the kit data path: imported specs resolve through tm_id,
# the fallback builds four kits, and the UV atlas is actually applied to the
# gpf_kit surface of a real body.

const BODY_SCENE := "res://assets/models/gpf_fullbody.glb"

var failures: Array[String] = []


func _init() -> void:
	call_deferred("_run")


func _check(condition: bool, message: String) -> void:
	if condition:
		print("  ok: ", message)
	else:
		failures.append(message)
		print("  FAIL: ", message)


func _frames(count: int) -> void:
	for i in count:
		await process_frame


func _run() -> void:
	var teams := TeamCatalog.new()
	_check(teams.load_data_root(""), "the team catalog loads")
	var barca := teams.team_by_id(131)
	_check(str(barca.get("tm_id", "")) == "131", "TeamCatalog carries tm_id")
	var kits_catalog := KitCatalog.new()
	_check(kits_catalog.load_data_root(""), "the kit catalog loads")
	_check(kits_catalog.available, "the imported kits.json is present")
	var kits := kits_catalog.kits_for(barca)
	_check(kits.size() == 4, "four kits are exposed")
	_check(str(kits[0].get("id", "")) == "main", "the first kit is main")
	_check(str(kits[0].get("pattern", "")) == "stripes", "the imported pattern survives")
	_check(str(kits[0].get("shirt", "")).to_upper() == "004C99", "the imported shirt colour survives")
	_check(str(kits[0].get("socks", "")).to_upper() == "004C99", "the imported socks colour survives")
	_check(str(kits[1].get("id", "")) == "white", "the away kit is white")

	var espanyol := teams.team_by_id(714)
	if not espanyol.is_empty():
		var esp_kits := kits_catalog.kits_for(espanyol)
		_check(str(esp_kits[0].get("shirt", "")).to_upper() == "0000FF"
			and str(esp_kits[0].get("socks", "")).to_upper() == "FFFFFF",
			"separate socks colour is preserved when it differs from shirt")

	var fallback_team := {"name": "Test FC", "color1": "#112233", "color2": "#445566"}
	var fallback := kits_catalog.kits_for(fallback_team)
	_check(fallback.size() == 4, "an unknown team gets four fallback kits")
	_check(str(fallback[0].get("shirt", "")).to_upper() == "112233",
		"fallback main uses color1")

	var texture := KitTexture.texture_for(kits[0])
	_check(texture != null, "the kit atlas is generated")
	_check(texture != null and texture.get_width() == 512 and texture.get_height() == 512,
		"the atlas keeps the body UV size")
	_check(KitTexture.texture_for(kits[0]) == texture, "the atlas is cached")

	if texture != null:
		var img := texture.get_image()
		var blue := Color.from_string("#004C99", Color.BLUE)
		var garnet := Color.from_string("#A60042", Color.RED)
		var shirt_blue := 0
		var shirt_garnet := 0
		var socks_blue := 0
		var socks_garnet := 0
		var socks_other := 0
		for y in range(60, 180, 4):
			for x in range(80, 180, 4):
				var c := img.get_pixel(x, y)
				if _color_close(c, blue):
					shirt_blue += 1
				elif _color_close(c, garnet):
					shirt_garnet += 1
		for y in range(310, 370, 4):
			for x in range(20, 120, 4):
				var c := img.get_pixel(x, y)
				if _color_close(c, blue):
					socks_blue += 1
				elif _color_close(c, garnet):
					socks_garnet += 1
				elif maxf(c.r, maxf(c.g, c.b)) > 0.05:
					socks_other += 1
		var sleeve_blue := 0
		var sleeve_garnet := 0
		for y in range(20, 65, 4):
			for x in range(8, 52, 4):
				var c := img.get_pixel(x, y)
				if _color_close(c, blue):
					sleeve_blue += 1
				elif _color_close(c, garnet):
					sleeve_garnet += 1
		_check(shirt_blue > 0 and shirt_garnet > 0,
			"Barcelona shirt has both blue and garnet stripes")
		_check(sleeve_blue > 0 and sleeve_garnet == 0,
			"Barcelona striped kit keeps solid blue sleeves with no checkerboard")
		_check(socks_blue > 0 and socks_garnet == 0 and socks_other == 0,
			"Barcelona socks stay solid blue without shirt stripes")

	var mat := KitTexture.material_for(kits[0])
	_check(mat != null and bool(mat.get_shader_parameter("has_normal_map")),
		"kit shader binds the cloth normal map")
	_check(mat != null and mat.get_shader_parameter("normal_map") != null,
		"kit normal map texture is loaded")

	var body := (load(BODY_SCENE) as PackedScene).instantiate()
	root.add_child(body)
	await _frames(1)
	var applied := KitTexture.apply_to_body(body, kits[0])
	_check(applied, "the kit is applied to a real gpf_fullbody")
	var textured := 0
	for mesh in body.find_children("*", "MeshInstance3D", true, false):
		var mesh_instance := mesh as MeshInstance3D
		if mesh_instance.mesh == null:
			continue
		for surface in mesh_instance.mesh.get_surface_count():
			var material := mesh_instance.get_surface_override_material(surface)
			if material is ShaderMaterial and (material as ShaderMaterial).shader != null:
				textured += 1
	_check(textured > 0, "at least one gpf_kit surface got the kit shader")
	body.queue_free()

	var showcase := (load(KitShirt3D.SHIRT_SCENE) as PackedScene).instantiate()
	root.add_child(showcase)
	await _frames(1)
	_check(KitTexture.apply_to_body(showcase, kits[0]), "the kit applies to gpf_kit_showcase.glb")
	var showcase_surfaces := 0
	for mesh in showcase.find_children("*", "MeshInstance3D", true, false):
		var mi := mesh as MeshInstance3D
		if mi.mesh == null:
			continue
		for surface in mi.mesh.get_surface_count():
			if mi.get_surface_override_material(surface) is ShaderMaterial:
				showcase_surfaces += 1
	_check(showcase_surfaces == 2,
		"showcase shirt binds both outer gpf_kit and inner gpf_kit_inner surfaces (%d)" % showcase_surfaces)
	showcase.queue_free()

	_finish()


func _color_close(a: Color, b: Color) -> bool:
	return Vector3(a.r - b.r, a.g - b.g, a.b - b.b).length() < 0.05


func _finish() -> void:
	if failures.is_empty():
		print("CHECK PASS: kit texture")
		quit(0)
	else:
		for failure in failures:
			print("CHECK FAIL: ", failure)
		quit(1)
