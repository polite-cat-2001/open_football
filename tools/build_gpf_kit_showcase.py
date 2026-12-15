# Витринная 3D-футболка для экрана выбора форм (assets/models/gpf_kit_showcase.glb).
#
# Берёт оригинальный торс `part_body` из fullbody.ase, слегка разводит рукава в
# естественную стойку «невидимого манекена», отрезает шорты ровно по циклу рёбер
# талии (V >= 0.585), сглаживает Catmull-Clark (2 уровня) и добавляет тонкую
# внутреннюю подкладку (Solidify, материал `gpf_kit_inner`), чтобы в прямом
# ракурсе читались объём горловины, рукавов и нижнего края.
#
# Экспорт в стандартный Godot Y-up (+Z смотрит в камеру, центр модели в (0,0,0)).
#
# Запуск:
#   & "C:\Program Files\Blender Foundation\Blender 5.2\blender.exe" --background \
#       --python tools/build_gpf_kit_showcase.py -- \
#       "C:\Users\Egor\Desktop\projects\GameplayFootball-of_port\data" \
#       "c:\Users\Egor\Desktop\projects\open_football\assets\models\gpf_kit_showcase.glb"

import importlib.util
import math
import os
import sys

import bmesh
import bpy
from mathutils import Euler, Vector

TOOLS = os.path.dirname(os.path.abspath(__file__))


def _load(name):
    spec = importlib.util.spec_from_file_location(name, os.path.join(TOOLS, name + ".py"))
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


fullbody = _load("build_gpf_fullbody")

# Порог отсечения шорт по V-координате (в fullbody.ase цикл талии на V≈0.59..0.61,
# следующий цикл шорт — V≈0.55).
WAIST_V_MIN = 0.585
# Угол разведения плеч наружу, чтобы рукава держались бодро и спортивно (~46°).
SLEEVE_SPREAD_DEG = 46.0
# Небольшой поворот рукавов чуть вперёд для естественной анатомии плечевого пояса.
SLEEVE_FORWARD_DEG = 3.0


def build_showcase_shirt(data_dir):
    bpy.ops.wm.read_factory_settings(use_empty=True)
    fullbody.REPO = os.path.dirname(TOOLS)
    arm_obj, parts = fullbody.assemble(data_dir, verbose=False)

    body_obj = next((p for p in parts if p.name == "part_body"), None)
    if body_obj is None:
        raise SystemExit("part_body not found in fullbody assembly")

    # Удаляем все лишние части — витрине нужна только майка.
    for p in parts:
        if p is not body_obj:
            bpy.data.objects.remove(p, do_unlink=True)

    # Лёгкое разведение плеч наружу (в системе fullbody: +X лево, -Y перед, +Z верх).
    spread = math.radians(SLEEVE_SPREAD_DEG)
    fwd = math.radians(SLEEVE_FORWARD_DEG)
    pb_left = arm_obj.pose.bones.get("left_shoulder")
    pb_right = arm_obj.pose.bones.get("right_shoulder")
    if pb_left is not None:
        pb_left.rotation_mode = "XYZ"
        pb_left.rotation_euler = Euler((-fwd, -spread, 0.0), "XYZ")
    if pb_right is not None:
        pb_right.rotation_mode = "XYZ"
        pb_right.rotation_euler = Euler((-fwd, spread, 0.0), "XYZ")
    bpy.context.view_layer.update()

    # Запекаем позу арматуры в меш и удаляем арматуру.
    bpy.context.view_layer.objects.active = body_obj
    body_obj.select_set(True)
    for mod in list(body_obj.modifiers):
        if mod.type == "ARMATURE":
            bpy.ops.object.modifier_apply(modifier=mod.name)
    body_obj.parent = None
    bpy.data.objects.remove(arm_obj, do_unlink=True)

    # Сбрасываем кастомные сплит-нормали от сырого .ase перед сабдивом и пересчётом.
    mesh = body_obj.data
    try:
        bpy.ops.mesh.customdata_custom_splitnormals_clear()
    except Exception:
        pass

    # Вырезаем все грани шорт ниже цикла талии.
    bm = bmesh.new()
    bm.from_mesh(mesh)
    uv_layer = bm.loops.layers.uv.active
    if uv_layer is None:
        raise SystemExit("UV layer missing on part_body")
    to_delete = [
        f for f in bm.faces
        if min(loop[uv_layer].uv.y for loop in f.loops) < WAIST_V_MIN
    ]
    bmesh.ops.delete(bm, geom=to_delete, context="FACES")

    # Убираем осиротевшие вершины/рёбра.
    loose_verts = [v for v in bm.verts if not v.link_faces]
    if loose_verts:
        bmesh.ops.delete(bm, geom=loose_verts, context="VERTS")

    # Пересчитываем чистые внешние нормали и центрируем майку в (0, 0, 0).
    bmesh.ops.recalc_face_normals(bm, faces=bm.faces)
    xs = [v.co.x for v in bm.verts]
    ys = [v.co.y for v in bm.verts]
    zs = [v.co.z for v in bm.verts]
    center = Vector(((min(xs) + max(xs)) * 0.5, (min(ys) + max(ys)) * 0.5, (min(zs) + max(zs)) * 0.5))
    for v in bm.verts:
        v.co -= center

    bm.to_mesh(mesh)
    bm.free()
    mesh.update()

    # Очищаем старые материалы из fullbody.assemble(), чтобы Blender не дал
    # суффикс `.001` новому `gpf_kit`.
    mesh.materials.clear()
    for old_mat in list(bpy.data.materials):
        bpy.data.materials.remove(old_mat, do_unlink=True)

    # Два лёгких именованных материала без дублирующих текстур (рантайм
    # KitTexture.apply_to_body подставляет kit_uv.gdshader + gpf_fullbody_kit_UVWnormal.png).
    outer_mat = bpy.data.materials.new("gpf_kit")
    outer_mat.diffuse_color = (0.85, 0.85, 0.88, 1.0)
    inner_mat = bpy.data.materials.new("gpf_kit_inner")
    inner_mat.diffuse_color = (0.30, 0.30, 0.34, 1.0)
    assert outer_mat.name == "gpf_kit", "unexpected material name: " + outer_mat.name
    assert inner_mat.name == "gpf_kit_inner", "unexpected material name: " + inner_mat.name
    mesh.materials.append(outer_mat)
    mesh.materials.append(inner_mat)

    # Сглаживаем силуэт Catmull-Clark Subdivision (2 уровня) с сохранением границ UV.
    subsurf = body_obj.modifiers.new("Subsurf", "SUBSURF")
    subsurf.levels = 2
    subsurf.render_levels = 2
    subsurf.uv_smooth = "PRESERVE_BOUNDARIES"
    subsurf.boundary_smooth = "PRESERVE_CORNERS"
    bpy.ops.object.modifier_apply(modifier=subsurf.name)

    # Тонкая стенка внутрь с отдельным материалом изнанки (gpf_kit_inner) и
    # аккуратной кромкой снаружи (gpf_kit).
    solidify = body_obj.modifiers.new("Solidify", "SOLIDIFY")
    solidify.thickness = 0.0045
    solidify.offset = -1.0
    solidify.use_rim = True
    solidify.material_offset = 1
    solidify.material_offset_rim = 0
    bpy.ops.object.modifier_apply(modifier=solidify.name)

    for poly in body_obj.data.polygons:
        poly.use_smooth = True
    body_obj.data.update()

    body_obj.name = "showcase_shirt"
    body_obj.data.name = "showcase_shirt"

    verts_co = [v.co for v in body_obj.data.vertices]
    w = max(v.x for v in verts_co) - min(v.x for v in verts_co)
    d = max(v.y for v in verts_co) - min(v.y for v in verts_co)
    h = max(v.z for v in verts_co) - min(v.z for v in verts_co)
    print("showcase_shirt: verts=%d, polys=%d, size=(%.3f x %.3f x %.3f)"
          % (len(body_obj.data.vertices), len(body_obj.data.polygons), w, d, h))
    return body_obj


def main():
    argv = sys.argv[sys.argv.index("--") + 1:] if "--" in sys.argv else []
    data_dir = argv[0]
    out_path = argv[1] if len(argv) > 1 else "gpf_kit_showcase.glb"

    shirt = build_showcase_shirt(data_dir)
    bpy.ops.object.select_all(action="DESELECT")
    shirt.select_set(True)
    # export_yup=True: Blender (-Y front, +Z up) -> glTF (+Z front, +Y up).
    bpy.ops.export_scene.gltf(
        filepath=out_path,
        export_format="GLB",
        export_yup=True,
        use_selection=True,
        export_skins=False,
        export_animations=False,
        export_materials="EXPORT",
    )
    print("saved:", out_path)


if __name__ == "__main__":
    main()
