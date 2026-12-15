# Оригинальная модель игрока GameplayFootball (fullbody.ase, Apache 2.0) на нашем
# 14-костном GPF-скелете — ВРЕМЕННАЯ ЗАГЛУШКА для лаб-сцен.
#
# Зачем. Палочник не даёт судить о смагглах, точках касания и зазоре нога-мяч:
# нечему касаться. Оригинальный меш слеплен ровно на эти кости, уже одет
# (гетры, бутсы отдельными объектами) и весами не протекает по построению —
# значит даёт честную картинку за часы, а не за дни. Своя модель (MPFB2,
# assets/models/gpf_makehuman.glb) остаётся принятой базой на будущее; сюда она
# не подключается — решение 2026-08-04.
#
# Ключевое место — БИНД-ПОЗА. Меш слеплен НЕ в нашем ресте: humanoidbase.cpp:208
# грузит media/animations/base.anim.util и вычитает её из всех клипов, «чтобы
# fullbody-мешу не нужны были нулевые углы». Наш AnimationApplier так не делает —
# он пишет кватернионы клипа в кости как есть, то есть рест у нас Identity (руки
# вниз, ноги вертикально). Поэтому вершины прогоняются через ОБРАТНУЮ LBS-матрицу
# базовой позы (unpose) и садятся в наш рест; после этого клипы играются как на
# любой другой нашей модели.
#
# Джойнты оригинала → наши кости: player в список узлов не входит, поэтому
# jointID = индекс в BONES минус один (см. JOINT_BONES). Сверка: объект `body`
# весится на 0,1,2,3,5,7,10 = таз, середина, шея, оба плеча, оба бедра.
#
# Кит своей заливкой: клубные формы оригинала (databases/default/images_teams/) —
# трейдмарки, не берём. Раскладку документирует databases/default/template_kit.png
# (shirt front/back, shorts front/back, right/left sock), по ней и растеризуем.
#
# Запуск:
#   & "<blender>" --background --python tools/build_gpf_fullbody.py -- \
#       "<GameplayFootball>/data" "<repo>/assets/models/gpf_fullbody.glb" ["<preview>.png"]

import os
import sys
import importlib.util

import bpy
import numpy as np
from mathutils import Matrix, Vector

TOOLS = os.path.dirname(os.path.abspath(__file__))


def _load(name):
    spec = importlib.util.spec_from_file_location(name, os.path.join(TOOLS, name + ".py"))
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


rig_mod = _load("build_gpf_rig")
blockout = _load("build_gpf_blockout")
gpf_anim = _load("gpf_anim")
ase = _load("import_gpf_fullbody")

# jointID в vertex colors → имя кости. `player` узлом-джойнтом не считается
# (humanoidbase.cpp: humanoidNode->GetNodes собирает потомков), отсюда сдвиг.
JOINT_BONES = [name for name, _parent, _off in rig_mod.BONES if name != "player"]

# Материал ASE (*MATERIAL_REF) → (имя, диффузная текстура, карта нормалей).
# Имена материалов внутри файла: 0 front, 1 side — подложки моделлера (не
# используются), дальше настоящие. Карты нормалей соответствуют *MAP_BUMP в
# fullbody.ase (aseloader.cpp:67,356-359).
MATERIALS = {
    2: ("shoe",      "objects/players/textures/shoe.jpg",      None),
    3: ("knee",      "objects/players/textures/skin.jpg",      "objects/players/textures/knee_normal.png"),
    4: ("shoe_sole", "objects/players/textures/shoe_sole.jpg", None),
    5: ("arm",       "objects/players/textures/skin.jpg",      "objects/players/textures/arm_normal.png"),
    6: ("skin",      "objects/players/textures/skin.jpg",      None),
    7: ("kit",       None,                                     "objects/players/textures/kit_UVWnormal.png"),
}

# Причёски оригинала — отдельные объекты, которые original вешает на узел neck
# (humanoidbase.cpp:145-167,425-427). Текстуру цвета волос рантайм подменяет.
HAIR_STYLES = ("bald", "short01", "short02", "medium01", "medium02", "long01")
HAIR_TEXTURE = "objects/players/textures/hair/darkblonde.png"
# В масштабе 1:1 (базовый рост 1.92 м) тесные причёски пересекают череп
# (лоб до +6.9 мм, затылок за ушами до +4.6 мм): в оригинале это маскировалось
# тем, что fullbody сжимался zMultiplier = height/1.92 (~0.94), а причёска не
# масштабировалась (humanoidbase.cpp:312-314,425-427). Поскольку у нас тело и
# волосы масштабируются вместе, равномерно разводим тесные стили от их пивота
# сферы (*TM_ROW3 в .ase): ≥2.2 мм зазора везде без искажения нормалей.
HAIR_FIT_STYLES = ("short01", "short02", "medium01", "medium02")
HAIR_FIT_PIVOT = Vector((0.0, -0.009, 0.176))
HAIR_FIT_SCALE = 1.08

# Плоский двухцветный кит. Цвета нейтральные: ничей клуб не угадывается.
KIT_SIZE = 512
KIT_SHIRT = (0.16, 0.28, 0.62)      # рубашка и гетры
KIT_SHORTS = (0.88, 0.88, 0.90)     # шорты
# Границы зон по вертикали текстуры, совпадающие с kit-generator/kits/regions.py
# (SHIRT_Y_END=419, SHORTS_Y_END=583 в 1024px сверху вниз): в Blender V идёт снизу.
KIT_SHIRT_BOTTOM_V = 1.0 - 419.0 / 1024.0
KIT_SHORTS_BOTTOM_V = 1.0 - 583.0 / 1024.0


def unpose_matrices(arm_obj):
    """{кость: матрица base-позы} — ею меш переводится из базовой позы в рест.

    M = pose · rest⁻¹ в armature space: именно её Blender применяет к вершине
    при скиннинге. Значит обратная к смешанной по весам M возвращает вершину,
    слепленную в базовой позе, в рест.
    """
    tracks = gpf_anim.load(os.path.join(REPO, "assets/gpf/animations/base.anim.util"))
    gpf_anim.apply_pose(arm_obj, tracks, 0, rig_mod.BONES)

    mats = {}
    for name, _parent, _off in rig_mod.BONES:
        rest = arm_obj.data.bones[name].matrix_local
        mats[name] = arm_obj.pose.bones[name].matrix @ rest.inverted()

    # Поза больше не нужна: меш уедет в рест, арматура обязана остаться в ресте.
    for pb in arm_obj.pose.bones:
        pb.matrix_basis = Matrix()
    bpy.context.view_layer.update()
    return mats


def unpose_vertex(co, bones, mats):
    """Вершина из базовой позы в рест: Σ wᵢ·(Mᵢ⁻¹ · v).

    Обратное к LBS смешивает уже обратные матрицы по-костно. Обратная к
    смешанной матрице (Σ wᵢ·Mᵢ)⁻¹ — другая операция и даёт до 3 см ошибки
    на многосуставных вершинах; именно это ломало стык с оригинальным
    CPU-скиннингом.
    """
    if not bones:
        return Vector(co)
    total = sum(weight for _joint, weight in bones)
    if total <= 0.0:
        return Vector(co)
    result = Vector((0.0, 0.0, 0.0))
    for joint, weight in bones:
        m = mats[JOINT_BONES[joint]].inverted()
        result += (m @ Vector(co)) * (weight / total)
    return result


def normalized_rows(tm):
    """Три строки *TM_ROW0..2, нормированные (aseloader.cpp:225-239)."""
    rows = []
    for row in tm[:3]:
        v = Vector(row)
        rows.append(v.normalized() if v.length > 1e-9 else Vector((0.0, 0.0, 0.0)))
    return rows if len(rows) == 3 else []


def rotate_normal(n, rows):
    """Нормаль из пространства узла в мировые (aseloader.cpp:253)."""
    if not rows:
        v = Vector(n)
    else:
        v = Vector((0.0, 0.0, 0.0))
        for k in range(3):
            v += rows[k] * n[k]
    return v.normalized() if v.length > 1e-9 else Vector((0.0, 0.0, 1.0))


def unpose_normal(n, bones, mats):
    """Нормаль из базовой позы в рест: нормированная Σ wᵢ·(Mᵢ⁻¹_3x3 · n)."""
    vec = Vector(n)
    if not bones:
        return vec.normalized() if vec.length > 1e-9 else Vector((0.0, 0.0, 1.0))
    total = sum(weight for _joint, weight in bones)
    if total <= 0.0:
        return vec.normalized() if vec.length > 1e-9 else Vector((0.0, 0.0, 1.0))
    result = Vector((0.0, 0.0, 0.0))
    for joint, weight in bones:
        m3 = mats[JOINT_BONES[joint]].inverted().to_3x3()
        result += (m3 @ vec) * (weight / total)
    return result.normalized() if result.length > 1e-9 else vec.normalized()


def build_kit_image(objects):
    """Плоский кит: заливка по зонам шаблона, обрезанная UV-треугольниками.

    Заливать одни прямоугольники нельзя — вне островов текселей быть не должно,
    иначе по краям рубашки лезет фон; поэтому цвет кладётся только туда, куда
    смотрит хоть один треугольник кит-материала.
    """
    px = np.zeros((KIT_SIZE, KIT_SIZE, 4), dtype=np.float32)
    px[:, :, 3] = 1.0

    ys, xs = np.mgrid[0:KIT_SIZE, 0:KIT_SIZE]
    zone = np.where(ys >= KIT_SHIRT_BOTTOM_V * (KIT_SIZE - 1), 0,
                    np.where(ys >= KIT_SHORTS_BOTTOM_V * (KIT_SIZE - 1), 1, 0))
    palette = np.array([KIT_SHIRT, KIT_SHORTS], dtype=np.float32)

    for obj in objects:
        if obj["material"] != 7 or not obj["tfaces"]:
            continue
        for tface in obj["tfaces"]:
            uv = [obj["uvs"][i] for i in tface]
            tri = np.array([[u * (KIT_SIZE - 1), v * (KIT_SIZE - 1)] for u, v in uv])
            x0, y0 = np.floor(tri.min(axis=0)).astype(int) - 1
            x1, y1 = np.ceil(tri.max(axis=0)).astype(int) + 1
            x0, y0 = max(x0, 0), max(y0, 0)
            x1, y1 = min(x1, KIT_SIZE - 1), min(y1, KIT_SIZE - 1)
            if x1 <= x0 or y1 <= y0:
                continue

            sub_x = xs[y0:y1 + 1, x0:x1 + 1]
            sub_y = ys[y0:y1 + 1, x0:x1 + 1]
            (ax, ay), (bx, by), (cx, cy) = tri
            den = (by - cy) * (ax - cx) + (cx - bx) * (ay - cy)
            if abs(den) < 1e-9:
                continue
            w0 = ((by - cy) * (sub_x - cx) + (cx - bx) * (sub_y - cy)) / den
            w1 = ((cy - ay) * (sub_x - cx) + (ax - cx) * (sub_y - cy)) / den
            # Допуск: без него по швам между треугольниками остаются чёрные
            # пиксели — при билинейной выборке они лезут на модель полосами.
            inside = (w0 > -0.02) & (w1 > -0.02) & (w0 + w1 < 1.02)
            block = px[y0:y1 + 1, x0:x1 + 1]
            block[inside, :3] = palette[zone[y0:y1 + 1, x0:x1 + 1][inside]]

    image = bpy.data.images.new("gpf_kit", width=KIT_SIZE, height=KIT_SIZE)
    image.pixels = px.ravel()
    return image


def make_material(name, image, normal_image=None):
    mat = bpy.data.materials.new(name)
    mat.use_nodes = True
    nodes = mat.node_tree.nodes
    links = mat.node_tree.links
    bsdf = nodes["Principled BSDF"]
    bsdf.inputs["Roughness"].default_value = 0.7
    bsdf.inputs["Specular IOR Level"].default_value = 0.25
    tex = nodes.new("ShaderNodeTexImage")
    tex.image = image
    links.new(tex.outputs["Color"], bsdf.inputs["Base Color"])
    if normal_image is not None:
        normal_image.colorspace_settings.name = "Non-Color"
        ntex = nodes.new("ShaderNodeTexImage")
        ntex.image = normal_image
        nmap = nodes.new("ShaderNodeNormalMap")
        links.new(ntex.outputs["Color"], nmap.inputs["Color"])
        links.new(nmap.outputs["Normal"], bsdf.inputs["Normal"])
    return mat


def _load_image(data_dir, rel):
    if not rel:
        return None
    path = os.path.join(data_dir, "media", rel.replace("/", os.sep))
    if not os.path.exists(path):
        print("!! нет текстуры %s" % path)
        return None
    return bpy.data.images.load(path, check_existing=True)


def load_materials(data_dir, objects):
    """{MATERIAL_REF: bpy.Material}. Текстуры кожи, бутс и normal maps — родные из оригинала."""
    kit_image = build_kit_image(objects)
    out = {}
    for ref, (name, rel, normal_rel) in MATERIALS.items():
        normal_image = _load_image(data_dir, normal_rel)
        if rel is None:
            out[ref] = make_material("gpf_" + name, kit_image, normal_image)
            continue
        diffuse_image = _load_image(data_dir, rel)
        if diffuse_image is None:
            print("!! нет текстуры %s — материал %s останется серым" % (rel, name))
            out[ref] = bpy.data.materials.new("gpf_" + name)
            continue
        out[ref] = make_material("gpf_" + name, diffuse_image, normal_image)
    return out


def make_part_object(name, verts, obj, material, loop_normals=None):
    """Меш из вершин/граней/UV/нормалей одного объекта .ase — без весов."""
    mesh = bpy.data.meshes.new(name)
    mesh.from_pydata([tuple(v) for v in verts], [], obj["faces"])
    mesh.validate()

    if len(mesh.polygons) != len(obj["faces"]):
        raise SystemExit("%s: validate() оставил %d граней из %d — поугловые данные разъехались"
                         % (name, len(mesh.polygons), len(obj["faces"])))

    if obj["tfaces"] and obj["uvs"]:
        layer = mesh.uv_layers.new(name="UVMap")
        for face_i, poly in enumerate(mesh.polygons):
            tface = obj["tfaces"][face_i]
            for corner, loop_i in enumerate(poly.loop_indices):
                layer.data[loop_i].uv = obj["uvs"][tface[corner]]

    for poly in mesh.polygons:
        poly.use_smooth = True

    if loop_normals is not None:
        mesh.normals_split_custom_set([tuple(n) for n in loop_normals])

    mesh.update()
    ob = bpy.data.objects.new(name, mesh)
    bpy.context.collection.objects.link(ob)
    if material is not None:
        ob.data.materials.append(material)
    return ob


def build_part(obj, weights, mats, materials):
    """Один объект оригинала → меш в нашем ресте, с UV, сглаженными нормалями, весами и материалом."""
    verts = [unpose_vertex(co, weights.get(i, []), mats)
             for i, co in enumerate(obj["verts"])]

    rows = normalized_rows(obj["tm"])
    loop_normals = None
    if obj["normals"]:
        loop_normals = []
        for face_i, face in enumerate(obj["faces"]):
            normals = obj["normals"].get(face_i)
            for corner in range(3):
                if normals and len(normals) == 3:
                    n_rot = rotate_normal(normals[corner], rows)
                    loop_normals.append(unpose_normal(n_rot, weights.get(face[corner], []), mats))
                else:
                    loop_normals.append(Vector((0.0, 0.0, 1.0)))

    # Префикс обязателен: объект оригинала `body` называется как кость `body`,
    # и glTF в таком случае переименовывает КОСТЬ (в body_2) — контракт скелета
    # падает на ровном месте.
    ob = make_part_object("part_" + obj["name"], verts, obj, materials.get(obj["material"]),
                          loop_normals=loop_normals)

    groups = {}
    for vi, bones in weights.items():
        for joint, weight in bones:
            name = JOINT_BONES[joint]
            if name not in groups:
                groups[name] = ob.vertex_groups.new(name=name)
            groups[name].add([vi], weight, "REPLACE")

    return ob


def build_hair(data_dir, arm_obj):
    """[объект] — шесть причёсок, жёстко посаженных на кость neck.

    Оригинал вешает причёску отдельным узлом и каждый кадр копирует ему
    ориентацию и позицию шеи (humanoidbase.cpp:425-427), то есть вершины
    причёски живут в системе шеи. Наш аналог: v_rest = rest_neck · v_local и
    вес 1.0 на neck, тогда LBS даёт pose · rest⁻¹ · (rest · v) = pose · v —
    ровно та же жёсткая посадка.
    """
    rest = arm_obj.data.bones["neck"].matrix_local
    rest3 = rest.to_3x3()
    path = os.path.join(data_dir, "media", HAIR_TEXTURE.replace("/", os.sep))
    if os.path.exists(path):
        material = make_material("gpf_hair", bpy.data.images.load(path))
    else:
        print("!! нет текстуры %s — причёски останутся серыми" % path)
        material = bpy.data.materials.new("gpf_hair")

    parts = []
    for style in HAIR_STYLES:
        src = os.path.join(data_dir, "media", "objects", "players", "hairstyles",
                           style + ".ase")
        if not os.path.exists(src):
            print("!! нет причёски %s" % src)
            continue
        for obj in (o for o in ase.parse_ase(src) if o["verts"]):
            if style in HAIR_FIT_STYLES:
                local_verts = [
                    HAIR_FIT_PIVOT + (Vector(co) - HAIR_FIT_PIVOT) * HAIR_FIT_SCALE
                    for co in obj["verts"]
                ]
            else:
                local_verts = [Vector(co) for co in obj["verts"]]
            verts = [rest @ v for v in local_verts]
            rows = normalized_rows(obj["tm"])
            loop_normals = None
            if obj["normals"]:
                loop_normals = []
                for face_i in range(len(obj["faces"])):
                    normals = obj["normals"].get(face_i)
                    for corner in range(3):
                        if normals and len(normals) == 3:
                            n_rot = rotate_normal(normals[corner], rows)
                            n_rest = rest3 @ n_rot
                            loop_normals.append(
                                n_rest.normalized() if n_rest.length > 1e-9 else Vector((0.0, 0.0, 1.0))
                            )
                        else:
                            loop_normals.append(Vector((0.0, 0.0, 1.0)))
            ob = make_part_object("part_hair_" + style, verts, obj, material,
                                  loop_normals=loop_normals)
            ob.parent = arm_obj
            ob.modifiers.new("Armature", "ARMATURE").object = arm_obj
            ob.vertex_groups.new(name="neck").add(
                list(range(len(verts))), 1.0, "REPLACE")
            parts.append(ob)
    return parts


def report_hair(parts):
    """Причёска обязана сесть на голову; числами это видно сразу."""
    by_name = {p.name: p for p in parts}
    head = by_name.get("part_head")
    if head is None:
        return
    co = [v.co for v in head.data.vertices]
    lo = Vector((min(c.x for c in co), min(c.y for c in co), min(c.z for c in co)))
    hi = Vector((max(c.x for c in co), max(c.y for c in co), max(c.z for c in co)))
    print("\nголова в ресте: Z %.3f..%.3f, глубина Y %.3f..%.3f" % (lo.z, hi.z, lo.y, hi.y))
    for name in sorted(n for n in by_name if n.startswith("part_hair_")):
        co = [v.co for v in by_name[name].data.vertices]
        hlo = min(c.z for c in co)
        hhi = max(c.z for c in co)
        if name == "part_hair_bald":
            # 2-см заглушка «лысый» на самой шее — в кадре её не видно, так и надо.
            print("  %-24s Z %.3f..%.3f  заглушка «без волос»" % (name, hlo, hhi))
            continue
        ok = hlo >= lo.z - 0.02 and hi.z - 0.02 <= hhi <= hi.z + 0.06
        print("  %-24s Z %.3f..%.3f  %s" % (name, hlo, hhi, "OK" if ok else "!! МИМО ГОЛОВЫ"))


def report_fit(parts):
    """Ловушка на неправильную бинд-позу: сустав обязан лежать ВНУТРИ своей части.

    Меш, распозированный с ошибкой, выглядит правдоподобно, но стоит не там, где
    кость, — и тогда зазор нога-мяч в лабе врёт. Числами это видно сразу.
    """
    heads = rig_mod.world_heads()
    by_name = {p.name: p for p in parts}
    print("\nсустав внутри своей части (бинд-поза):")
    for part_name, joint in (("part_shoe_left", "left_ankle"),
                             ("part_shoe_right", "right_ankle"),
                             ("part_knee_left", "left_knee"),
                             ("part_knee_right", "right_knee"),
                             ("part_head", "neck")):
        p = by_name.get(part_name)
        if p is None:
            continue
        co = [v.co for v in p.data.vertices]
        lo = Vector((min(c.x for c in co), min(c.y for c in co), min(c.z for c in co)))
        hi = Vector((max(c.x for c in co), max(c.y for c in co), max(c.z for c in co)))
        j = heads[joint]
        inside = all(lo[k] - 0.02 <= j[k] <= hi[k] + 0.02 for k in range(3))
        print("  %-16s %-12s сустав (%.3f %.3f %.3f) в бокс X %.3f..%.3f Z %.3f..%.3f  %s"
              % (part_name, joint, j.x, j.y, j.z, lo.x, hi.x, lo.z, hi.z,
                 "OK" if inside else "!! СНАРУЖИ"))


def assemble(data_dir, verbose=True):
    """(арматура, части) — модель в нашем ресте. Сцена уже должна быть пустой."""
    src = os.path.join(data_dir, "media", "objects", "players", "models", "fullbody.ase")
    objects = [o for o in ase.parse_ase(src) if o["verts"]]

    heads = rig_mod.world_heads()
    arm_obj = rig_mod.build(heads)
    arm_obj.data.bones["player"].use_deform = False
    # Выпрямление ДО позирования: apply_pose строит глобальные матрицы из одних
    # кватернионов клипа, то есть считает базисы костей единичными. Спозируй
    # раньше — и в дельту базовой позы уедет ещё и смена базиса (меш разлетается
    # до 5 м роста, проверено).
    blockout.straighten(arm_obj)
    mats = unpose_matrices(arm_obj)

    weights_by_obj = {o["name"]: ase.decode_weights(o) for o in objects}
    materials = load_materials(data_dir, objects)

    if verbose:
        print("\n%-13s %6s %6s  %s" % ("объект", "верш", "граней", "кости"))
    parts = []
    for obj in objects:
        weights = weights_by_obj[obj["name"]]
        ob = build_part(obj, weights, mats, materials)
        ob.parent = arm_obj
        ob.modifiers.new("Armature", "ARMATURE").object = arm_obj
        parts.append(ob)
        if verbose:
            used = sorted({JOINT_BONES[j] for b in weights.values() for j, _ in b})
            print("%-13s %6d %6d  %s" % (obj["name"], len(obj["verts"]),
                                         len(obj["faces"]), ", ".join(used)))
    parts += build_hair(data_dir, arm_obj)
    return arm_obj, parts


def main():
    global REPO
    argv = sys.argv[sys.argv.index("--") + 1:] if "--" in sys.argv else []
    data_dir = argv[0]
    out_path = argv[1] if len(argv) > 1 else "gpf_fullbody.glb"
    png_path = argv[2] if len(argv) > 2 else ""
    REPO = os.path.dirname(TOOLS)

    bpy.ops.wm.read_factory_settings(use_empty=True)
    arm_obj, parts = assemble(data_dir)

    ok = blockout.check_rest(arm_obj)

    body_parts = [p for p in parts if not p.name.startswith("part_hair_")]
    lo = min(min(v.co.z for v in p.data.vertices) for p in body_parts)
    hi = max(max(v.co.z for v in p.data.vertices) for p in body_parts)
    width = max(max(abs(v.co.x) for v in p.data.vertices) for p in body_parts) * 2
    print("\nгабарит в ресте: низ %.3f / верх %.3f / рост %.3f м, ширина %.3f м"
          % (lo, hi, hi - lo, width))
    print("полигонов: %d, вершин: %d"
          % (sum(len(p.data.polygons) for p in parts),
             sum(len(p.data.vertices) for p in parts)))
    report_fit(parts)
    report_hair(parts)

    bpy.ops.object.select_all(action="DESELECT")
    for p in parts:
        p.select_set(True)
    arm_obj.select_set(True)
    bpy.ops.export_scene.gltf(
        filepath=out_path, export_format="GLB", export_yup=False,
        use_selection=True, export_skins=True, export_animations=False,
    )
    print("\nсохранено: %s" % out_path)
    print("рест-контракт:", "OK" if ok else "НАРУШЕН")

    if png_path:
        ase.render_preview(png_path, lo, hi)


if __name__ == "__main__":
    main()
