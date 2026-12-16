# Converts Mixamo animations (.fbx or .glb) to GameplayFootball .anim format (100 Hz, 14 bones).
#
# Uses world-space delta retargeting from Mixamo's T-pose onto GPF's 14-bone I-pose skeleton
# (+X left, -Y forward, +Z up), automatically collapsing Spine/Spine1/Spine2 -> middle,
# Neck/Head -> neck, and LeftShoulder+LeftArm -> left_shoulder.
#
# Usage (single FBX):
#   & "C:\Program Files\Blender Foundation\Blender 5.2\blender.exe" --background \
#       --python tools/mixamo_to_gpf_anim.py -- \
#       --input path/to/diving_save.fbx --output assets/lab_anims/mixamo/diving_save.anim \
#       --type deflect --auto-touch
#
# Usage (batch folder of FBXs):
#   & "C:\Program Files\Blender Foundation\Blender 5.2\blender.exe" --background \
#       --python tools/mixamo_to_gpf_anim.py -- \
#       --input-dir assets/mixamo_raw --output-dir assets/lab_anims/mixamo \
#       --type deflect --auto-touch
#
# Usage (extract named actions from a Mixamo .glb pack like assets/models/footballer.glb):
#   & "C:\Program Files\Blender Foundation\Blender 5.2\blender.exe" --background \
#       --python tools/mixamo_to_gpf_anim.py -- \
#       --input assets/models/footballer.glb --output-dir assets/lab_anims/mixamo \
#       --actions keeper_diving_save_l,keeper_diving_save_r,keeper_body_block_l,keeper_catch_top \
#       --type deflect --auto-touch

import argparse
import math
import os
import sys

import bpy
from mathutils import Euler, Matrix, Quaternion, Vector

GPF_BONES = [
    ("player",         "",               Vector((0.0, 0.0, 0.0))),
    ("body",           "player",         Vector((0.0, 0.0, 0.96))),
    ("middle",         "body",           Vector((0.0, 0.0, 0.15))),
    ("neck",           "middle",         Vector((0.0, -0.03, 0.50))),
    ("left_shoulder",  "middle",         Vector((0.16, -0.01, 0.48))),
    ("left_elbow",     "left_shoulder",  Vector((-0.01, 0.0, -0.33))),
    ("right_shoulder", "middle",         Vector((-0.16, -0.01, 0.48))),
    ("right_elbow",    "right_shoulder", Vector((0.01, 0.0, -0.33))),
    ("left_thigh",     "body",           Vector((0.087, 0.0, -0.01))),
    ("left_knee",      "left_thigh",     Vector((0.0, 0.0, -0.42))),
    ("left_ankle",     "left_knee",      Vector((0.0, -0.04, -0.44))),
    ("right_thigh",    "body",           Vector((-0.087, 0.0, -0.01))),
    ("right_knee",     "right_thigh",    Vector((0.0, 0.0, -0.42))),
    ("right_ankle",    "right_knee",     Vector((0.0, -0.04, -0.44))),
]

GPF_PARENTS = {name: parent for name, parent, _ in GPF_BONES}
GPF_OFFSETS = {name: off for name, _, off in GPF_BONES}

LEFT_PALM_LOCAL = Vector((0.012, -0.003, -0.350))
RIGHT_PALM_LOCAL = Vector((-0.012, -0.003, -0.350))

# Boot sole sample points in local left/right_ankle space (measured from gpf_fullbody.glb part_sole_*).
BOOT_SOLE_LOCAL = [
    Vector((0.0,  0.085, -0.090)),  # heel
    Vector((0.0, -0.040, -0.090)),  # arch / mid sole
    Vector((0.0, -0.155, -0.090)),  # toe
]

# GPF bone -> candidate Mixamo bone suffixes (first match wins).
MIXAMO_MAP = {
    "body":           ["Hips"],
    "middle":         ["Spine2", "Spine1", "Spine"],
    "neck":           ["Head", "Neck"],
    "left_shoulder":  ["LeftArm"],
    "left_elbow":     ["LeftForeArm"],
    "right_shoulder": ["RightArm"],
    "right_elbow":    ["RightForeArm"],
    "left_thigh":     ["LeftUpLeg"],
    "left_knee":      ["LeftLeg"],
    "left_ankle":     ["LeftFoot"],
    "right_thigh":    ["RightUpLeg"],
    "right_knee":     ["RightLeg"],
    "right_ankle":    ["RightFoot"],
}

# Fixed rotation taking each GPF I-pose bone (arms straight down -Z) into Mixamo's T-pose
# (left arm +X, right arm -X, both elbows bending forward toward -Y).
T_POSE_OFFSET = {
    "left_shoulder":  Euler((0.0, -math.pi * 0.5, 0.0), "XYZ").to_matrix(),
    "left_elbow":     Euler((0.0, -math.pi * 0.5, 0.0), "XYZ").to_matrix(),
    "right_shoulder": Euler((0.0,  math.pi * 0.5, 0.0), "XYZ").to_matrix(),
    "right_elbow":    Euler((0.0,  math.pi * 0.5, 0.0), "XYZ").to_matrix(),
}


def install_fbx_light_shim():
    # Blender 5.x Cycles light API removed cast_shadow, which older io_scene_fbx exports reference.
    tmp = bpy.data.lights.new("tmp_shim_light", type="POINT")
    cls = type(tmp.cycles)
    if not hasattr(cls, "cast_shadow"):
        cls.cast_shadow = bpy.props.BoolProperty(default=True)
    bpy.data.lights.remove(tmp)


def find_mixamo_bone(arm_obj, suffixes):
    names = [b.name for b in arm_obj.data.bones]
    for suf in suffixes:
        for n in names:
            if n == suf or n.endswith(":" + suf) or n.endswith("_" + suf) or n.lower() == suf.lower():
                return n
    return None


def resolve_bone_map(arm_obj):
    mapping = {}
    for gpf_name, suffixes in MIXAMO_MAP.items():
        found = find_mixamo_bone(arm_obj, suffixes)
        if found:
            mapping[gpf_name] = found
    return mapping


def detect_facing_yaw(arm_obj, mapping):
    """Detect whether the imported rig faces -Y (GPF standard) or +Y, returning Z rotation needed."""
    arm_world = arm_obj.matrix_world
    left_foot = mapping.get("left_ankle")
    toe = find_mixamo_bone(arm_obj, ["LeftToeBase", "LeftToe"])
    if left_foot and toe:
        p_foot = arm_world @ arm_obj.data.bones[left_foot].head_local
        p_toe = arm_world @ arm_obj.data.bones[toe].head_local
        fwd = Vector((p_toe.x - p_foot.x, p_toe.y - p_foot.y, 0.0))
        if fwd.length > 0.01:
            fwd.normalize()
            # GPF forward is (0, -1, 0).
            if fwd.y > 0.5:
                return math.pi
    # Fallback: check LeftShoulder - RightShoulder axis (+X is left in GPF).
    l_sh = mapping.get("left_shoulder")
    r_sh = mapping.get("right_shoulder")
    if l_sh and r_sh:
        pl = arm_world @ arm_obj.data.bones[l_sh].head_local
        pr = arm_world @ arm_obj.data.bones[r_sh].head_local
        if (pl.x - pr.x) < -0.05:
            return math.pi
    return 0.0


def compute_gpf_fk(root_pos, local_quats):
    globals_tf = {}
    for name, parent, offset in GPF_BONES:
        pos = root_pos if name == "player" else offset
        rot = Quaternion() if name == "player" else local_quats.get(name, Quaternion())
        local_m = Matrix.Translation(pos) @ rot.to_matrix().to_4x4()
        globals_tf[name] = (globals_tf[parent] @ local_m) if parent else local_m
    left_palm = (globals_tf["left_elbow"] @ Matrix.Translation(LEFT_PALM_LOCAL)).to_translation()
    right_palm = (globals_tf["right_elbow"] @ Matrix.Translation(RIGHT_PALM_LOCAL)).to_translation()
    return globals_tf, left_palm, right_palm


def sample_action_to_gpf(arm_obj, action, mapping, yaw_fix, fps_override=0.0):
    if arm_obj.animation_data is None:
        arm_obj.animation_data_create()
    arm_obj.animation_data.action = action
    # Blender 5.0+ layered actions: bind the first compatible slot if unset.
    if hasattr(action, "slots") and len(action.slots) > 0:
        try:
            arm_obj.animation_data.action_slot = action.slots[0]
        except Exception:
            pass

    start_f, end_f = action.frame_range
    if end_f <= start_f:
        start_f, end_f = 1.0, 2.0

    src_fps = fps_override if fps_override > 0.0 else float(bpy.context.scene.render.fps) / float(bpy.context.scene.render.fps_base)
    if src_fps <= 1.0:
        src_fps = 30.0

    duration_sec = (end_f - start_f) / src_fps
    gpf_frame_count = max(1, int(round(duration_sec * 100.0)))

    yaw_mat = Euler((0.0, 0.0, yaw_fix), "XYZ").to_matrix()
    yaw_mat4 = yaw_mat.to_4x4()

    arm_world = arm_obj.matrix_world
    arm_rot = arm_world.to_3x3().normalized()

    # Rest world orientations of mapped Mixamo bones (after yaw_fix).
    rest_world_rot = {}
    for gpf_name, mix_name in mapping.items():
        b_rest = arm_obj.data.bones[mix_name]
        w_rest = (yaw_mat @ arm_rot @ b_rest.matrix_local.to_3x3().normalized()).normalized()
        rest_world_rot[gpf_name] = w_rest

    hips_name = mapping["body"]
    hips_rest_pos = yaw_mat4 @ (arm_world @ arm_obj.data.bones[hips_name].head_local)
    height_scale = 0.96 / max(0.3, hips_rest_pos.z)

    # Identify Mixamo foot & toe bones to measure genuine ground clearance on every frame.
    foot_bone_names = []
    for cand in [
        ["LeftFoot"], ["RightFoot"],
        ["LeftToeBase", "LeftToe"], ["RightToeBase", "RightToe"],
        ["LeftToe_End"], ["RightToe_End"],
    ]:
        bn = find_mixamo_bone(arm_obj, cand)
        if bn and bn not in foot_bone_names:
            foot_bone_names.append(bn)

    # Rest-pose lowest foot/toe Z in Mixamo world space (floor reference).
    mixamo_rest_floor_z = 0.0
    if foot_bone_names:
        rest_zs = []
        for bn in foot_bone_names:
            b = arm_obj.data.bones[bn]
            rest_zs.append((yaw_mat4 @ (arm_world @ b.head_local)).z)
            rest_zs.append((yaw_mat4 @ (arm_world @ b.tail_local)).z)
        mixamo_rest_floor_z = min(rest_zs)

    # First pass: evaluate raw hips at frame 0 so horizontal root starts at (0, 0).
    bpy.context.scene.frame_set(int(round(start_f)))
    bpy.context.view_layer.update()
    hips_0 = yaw_mat4 @ (arm_world @ arm_obj.pose.bones[hips_name].head)

    samples = []
    for gf in range(gpf_frame_count + 1):
        t_sec = gf * 0.01
        sf = start_f + t_sec * src_fps
        sf_int = int(math.floor(sf))
        sf_sub = sf - sf_int
        bpy.context.scene.frame_set(sf_int, subframe=sf_sub)
        bpy.context.view_layer.update()

        hips_now = yaw_mat4 @ (arm_world @ arm_obj.pose.bones[hips_name].head)
        root_pos = Vector((
            (hips_now.x - hips_0.x) * height_scale,
            (hips_now.y - hips_0.y) * height_scale,
            hips_now.z * height_scale - 0.96,
        ))

        world_rots = {}
        for gpf_name, mix_name in mapping.items():
            pb = arm_obj.pose.bones[mix_name]
            w_pose = (yaw_mat @ arm_rot @ pb.matrix.to_3x3().normalized()).normalized()
            delta_w = w_pose @ rest_world_rot[gpf_name].inverted()
            t_off = T_POSE_OFFSET.get(gpf_name, Matrix.Identity(3))
            world_rots[gpf_name] = (delta_w @ t_off).normalized()

        local_quats = {}
        for gpf_name, parent, _ in GPF_BONES:
            if gpf_name == "player":
                continue
            r_world = world_rots.get(gpf_name, Matrix.Identity(3))
            if parent and parent != "player":
                r_parent = world_rots.get(parent, Matrix.Identity(3))
                r_local = r_parent.inverted() @ r_world
            else:
                r_local = r_world
            q = r_local.to_quaternion().normalized()
            # Keep quaternion continuity with previous frame.
            if samples:
                prev_q = samples[-1]["quats"][gpf_name]
                if prev_q.dot(q) < 0.0:
                    q.negate()
            local_quats[gpf_name] = q

        # --- Continuous Foot Grounding + Body Ground Floor ---
        # Match GPF's lowest boot sole to Mixamo's true foot ground clearance:
        #   - when standing/crouching/stepping (clearance ~0) -> boot sole sits flush at Z = 0.00
        #   - when genuinely jumping/diving airborne (clearance > 0) -> preserves exact airtime!
        # Then enforce a hard Z >= 0 floor for boots, knees, and pelvis so nothing sinks underground.
        gtf, _, _ = compute_gpf_fk(root_pos, local_quats)
        sole_zs = []
        for ankle_name in ("left_ankle", "right_ankle"):
            atf = gtf[ankle_name]
            for pt in BOOT_SOLE_LOCAL:
                sole_zs.append((atf @ Matrix.Translation(pt)).to_translation().z)
        gpf_min_sole_z = min(sole_zs)

        if foot_bone_names:
            mix_zs = []
            for bn in foot_bone_names:
                pb = arm_obj.pose.bones[bn]
                mix_zs.append((yaw_mat4 @ (arm_world @ pb.head)).z)
                mix_zs.append((yaw_mat4 @ (arm_world @ pb.tail)).z)
            mixamo_clearance_z = max(0.0, (min(mix_zs) - mixamo_rest_floor_z) * height_scale)
            # Only apply foot grounding when pelvis is upright enough (not lying sideways/rolling on ground),
            # smoothly fading out as body.z drops below 0.50 m so diving/sliding keeps natural hip height.
            body_z = gtf["body"].to_translation().z
            upright_w = max(0.0, min(1.0, (body_z - 0.35) / 0.25))
            dz_foot = (mixamo_clearance_z - gpf_min_sole_z) * upright_w
            root_pos.z += dz_foot
            gpf_min_sole_z += dz_foot
        else:
            dz_foot = 0.0

        # Hard floor: never let boots, knees, or pelvis sink below Z = 0.
        body_floor_z = gtf["body"].to_translation().z + dz_foot - 0.14
        lknee_floor_z = gtf["left_knee"].to_translation().z + dz_foot - 0.06
        rknee_floor_z = gtf["right_knee"].to_translation().z + dz_foot - 0.06
        min_body_z = min(gpf_min_sole_z, body_floor_z, lknee_floor_z, rknee_floor_z)
        if min_body_z < 0.0:
            root_pos.z += -min_body_z

        samples.append({
            "frame": gf,
            "root": root_pos,
            "quats": local_quats,
        })

    return samples


def detect_touch_point(samples, is_holdball=False, forced_frame=-1):
    """Find the peak-dive contact frame (before late ground sliding) and palm position."""
    if not samples:
        return -1, Vector((0.0, 0.0, 1.0))

    n = len(samples)
    if 0 <= forced_frame < n:
        best_idx = forced_frame
    else:
        # Search inside 15%..70% of clip for peak hand reach.
        lo = max(1, int(n * 0.15))
        hi = max(lo + 1, int(n * 0.72))
        scores = []
        for i in range(lo, hi):
            s = samples[i]
            _, lp, rp = compute_gpf_fk(s["root"], s["quats"])
            if is_holdball:
                mid = (lp + rp) * 0.5
                closeness = max(0.0, 0.6 - (lp - rp).length)
                score = abs(mid.x) * 1.4 + max(0.0, -mid.y) * 1.2 + max(0.0, mid.z - 0.8) * 1.1 + closeness * 0.8
            else:
                dl = Vector((lp.x * 1.3, min(0.0, lp.y) * 0.8, max(0.0, lp.z - 0.5) * 0.9)).length
                dr = Vector((rp.x * 1.3, min(0.0, rp.y) * 0.8, max(0.0, rp.z - 0.5) * 0.9)).length
                score = max(dl, dr)
            scores.append((i, score))

        max_score = max(sc for _, sc in scores) if scores else 0.0
        best_idx = lo
        if not is_holdball and max_score > 0.4:
            # Pick the FIRST frame reaching >= 88% of max extension (peak of the dive,
            # before the keeper slides/rolls further along the grass).
            threshold = max_score * 0.88
            for i, sc in scores:
                if sc >= threshold:
                    best_idx = i
                    break
        else:
            best_idx = max(scores, key=lambda pair: pair[1])[0] if scores else lo

    s = samples[best_idx]
    _, lp, rp = compute_gpf_fk(s["root"], s["quats"])
    if is_holdball or (lp - rp).length < 0.35:
        touch_pos = (lp + rp) * 0.5
    else:
        # Pick the palm that reached furthest from keeper centerline (0, 0, 1.0).
        c = Vector((0.0, 0.0, 1.0))
        palm = lp if (lp - c).length >= (rp - c).length else rp
        # Offset slightly forward (-Y) by ball radius so ball sits cleanly against glove surface.
        touch_pos = palm + Vector((0.0, -0.10, 0.0))
    touch_pos.z = max(0.11, touch_pos.z)
    return s["frame"], touch_pos


def decimate_keys(samples, bone_name, step=2):
    """Keep every `step` frames plus exact first/last frame to keep .anim files compact."""
    out = []
    last = len(samples) - 1
    for i, s in enumerate(samples):
        if i == 0 or i == last or (i % step == 0):
            out.append(s)
    return out


def write_gpf_anim(out_path, samples, anim_type="deflect", touch_frame=-1, touch_pos=None,
                   is_holdball=False, lay_state="", key_step=2,
                   incoming_retain_state="", ball_direction=None, extra_meta=None):
    os.makedirs(os.path.dirname(os.path.abspath(out_path)), exist_ok=True)
    lines = []

    for bone_name, _, _ in GPF_BONES:
        keys = decimate_keys(samples, bone_name, step=key_step)
        parts = [bone_name]
        if bone_name == "player":
            for s in keys:
                v = s["root"]
                parts.append(str(s["frame"]))
                parts.append(f"{v.x:.6f}")
                parts.append(f"{v.y:.6f}")
                parts.append(f"{v.z:.6f}")
        else:
            for s in keys:
                q = s["quats"][bone_name]
                # GPF .anim stores quaternion as x,y,z,w!
                parts.append(str(s["frame"]))
                parts.append(f"{q.x:.6f}")
                parts.append(f"{q.y:.6f}")
                parts.append(f"{q.z:.6f}")
                parts.append(f"{q.w:.6f}")
        lines.append(",".join(parts))

    if touch_frame >= 0 and touch_pos is not None:
        lines.append(
            f"extension,football,{touch_frame},{touch_pos.x:.6f},{touch_pos.y:.6f},{touch_pos.z:.6f}"
        )

    if anim_type == "deflect":
        lines.append("<incomingballdirection>")
        lines.append("\t0.000000,1.000000,0.000000")
        lines.append("</incomingballdirection>")
    if ball_direction is not None:
        lines.append("<balldirection>")
        lines.append(f"\t{ball_direction.x:.6f},{ball_direction.y:.6f},{ball_direction.z:.6f}")
        lines.append("</balldirection>")
    if incoming_retain_state:
        lines.append("<incoming_retain_state>")
        lines.append(f"\t{incoming_retain_state}")
        lines.append("</incoming_retain_state>")
    if is_holdball:
        lines.append("<outgoing_retain_state>")
        lines.append("\tright_elbow")
        lines.append("</outgoing_retain_state>")
    if lay_state:
        lines.append("<outgoing_special_state>")
        lines.append(f"\t{lay_state}")
        lines.append("</outgoing_special_state>")
    lines.append("<type>")
    lines.append(f"\t{anim_type}")
    lines.append("</type>")
    if extra_meta:
        for k, v in extra_meta.items():
            lines.append(f"<{k}>")
            lines.append(f"\t{v}")
            lines.append(f"</{k}>")

    with open(out_path, "w", encoding="utf-8", newline="\n") as fh:
        fh.write("\n".join(lines) + "\n")


def import_source(path):
    bpy.ops.wm.read_factory_settings(use_empty=True)
    install_fbx_light_shim()
    low = path.lower()
    if low.endswith(".fbx"):
        bpy.ops.import_scene.fbx(filepath=path, automatic_bone_orientation=True)
    elif low.endswith(".glb") or low.endswith(".gltf"):
        bpy.ops.import_scene.gltf(filepath=path)
    else:
        raise ValueError(f"Unsupported input format: {path}")

    arms = [o for o in bpy.data.objects if o.type == "ARMATURE"]
    if not arms:
        raise RuntimeError(f"No armature found in {path}")
    return arms[0]


def infer_meta_from_name(name, default_type):
    low = name.lower()
    is_holdball = any(k in low for k in ["catch", "scoop", "hold"])
    anim_type = default_type
    if "wall" in low or "celebr" in low:
        anim_type = "special"
    elif "trip" in low:
        anim_type = "trip"
    elif "throw" in low or "drop_kick" in low or "pass" in low:
        anim_type = "highpass"
    elif "kick" in low or "strike" in low or "shot" in low:
        anim_type = "shot"
    return anim_type, is_holdball


def trim_samples(samples, trim_start=0, trim_end=-1):
    if not samples:
        return samples
    s_idx = max(0, min(trim_start, len(samples) - 2))
    e_idx = len(samples) if trim_end < 0 else max(s_idx + 2, min(trim_end + 1, len(samples)))
    sliced = samples[s_idx:e_idx]
    origin_x = sliced[0]["root"].x
    origin_y = sliced[0]["root"].y
    rebased = []
    for new_f, item in enumerate(sliced):
        r = item["root"]
        rebased.append({
            "frame": new_f,
            "root": Vector((r.x - origin_x, r.y - origin_y, r.z)),
            "quats": item["quats"],
        })
    return rebased


def convert_file(in_path, out_path, output_dir, actions_filter, anim_type, auto_touch,
                 touch_frame_arg, force_holdball, lay_state, key_step, fps_override,
                 trim_start=0, trim_end=-1):
    arm = import_source(in_path)
    mapping = resolve_bone_map(arm)
    missing = [k for k in MIXAMO_MAP.keys() if k not in mapping]
    if missing:
        print(f"[WARN] {in_path}: missing mapped bones {missing}")
    if "body" not in mapping:
        raise RuntimeError(f"{in_path}: could not find Hips bone")

    yaw_fix = detect_facing_yaw(arm, mapping)

    actions = list(bpy.data.actions)
    if not actions and arm.animation_data and arm.animation_data.action:
        actions = [arm.animation_data.action]
    if actions_filter:
        wanted = set(actions_filter)
        actions = [a for a in actions if a.name in wanted]

    if not actions:
        raise RuntimeError(f"No matching actions found in {in_path}")

    stem = os.path.splitext(os.path.basename(in_path))[0]
    for act in actions:
        samples = sample_action_to_gpf(arm, act, mapping, yaw_fix, fps_override=fps_override)
        if trim_start > 0 or trim_end >= 0:
            samples = trim_samples(samples, trim_start=trim_start, trim_end=trim_end)
        clip_name = act.name if (len(actions) > 1 or actions_filter) else stem
        resolved_type, inferred_hold = infer_meta_from_name(clip_name, anim_type)
        hold = force_holdball or inferred_hold

        tf = -1
        tp = None
        if touch_frame_arg >= 0:
            tf, tp = detect_touch_point(samples, is_holdball=hold, forced_frame=touch_frame_arg)
        elif auto_touch and resolved_type in ("deflect", "shot", "highpass", "pass", "trap"):
            tf, tp = detect_touch_point(samples, is_holdball=hold, forced_frame=-1)

        if out_path and len(actions) == 1 and not actions_filter:
            dst = out_path
        else:
            dst = os.path.join(output_dir or os.path.dirname(in_path), f"{clip_name}.anim")

        write_gpf_anim(
            dst,
            samples,
            anim_type=resolved_type,
            touch_frame=tf,
            touch_pos=tp,
            is_holdball=hold,
            lay_state=lay_state,
            key_step=key_step,
        )
        tp_str = f"({tp.x:+.2f},{tp.y:+.2f},{tp.z:+.2f})" if tp else "none"
        print(f"[OK] {clip_name} -> {dst} | frames={len(samples)-1} type={resolved_type} hold={hold} touch={tf} {tp_str}")


def parse_args():
    argv = sys.argv[sys.argv.index("--") + 1:] if "--" in sys.argv else []
    p = argparse.ArgumentParser(description="Convert Mixamo FBX/GLB to GameplayFootball .anim")
    p.add_argument("--input", default="", help="Single .fbx or .glb file")
    p.add_argument("--input-dir", default="", help="Directory of .fbx/.glb files to batch-convert")
    p.add_argument("--output", default="", help="Output .anim file (single-file mode)")
    p.add_argument("--output-dir", default="", help="Output directory for converted .anim files")
    p.add_argument("--actions", default="", help="Comma-separated action names (for multi-action .glb)")
    p.add_argument("--type", default="deflect", help="Default GPF animation type (deflect, special, shot, ...)")
    p.add_argument("--auto-touch", action="store_true", help="Auto-detect peak hand reach frame for extension,football")
    p.add_argument("--touch-frame", type=int, default=-1, help="Explicit touch frame (100 Hz)")
    p.add_argument("--holdball", action="store_true", help="Force outgoing_retain_state=right_elbow")
    p.add_argument("--lay-state", default="", help="Optional outgoing_special_state (lay_front / lay_back)")
    p.add_argument("--key-step", type=int, default=2, help="Keyframe decimation step in 100 Hz frames (default 2 = 50 Hz)")
    p.add_argument("--fps", type=float, default=0.0, help="Override source FPS (0 = use scene FPS)")
    p.add_argument("--trim-start", type=int, default=0, help="Trim N frames (100 Hz) from clip start and rebase X/Y")
    p.add_argument("--trim-end", type=int, default=-1, help="Trim clip at frame N (100 Hz, -1 = keep full tail)")
    return p.parse_args(argv)


def main():
    args = parse_args()
    actions_filter = [a.strip() for a in args.actions.split(",") if a.strip()]

    if args.input:
        convert_file(
            args.input, args.output, args.output_dir, actions_filter,
            args.type, args.auto_touch, args.touch_frame, args.holdball,
            args.lay_state, args.key_step, args.fps,
            trim_start=args.trim_start, trim_end=args.trim_end
        )
    elif args.input_dir:
        for fname in sorted(os.listdir(args.input_dir)):
            if fname.lower().endswith((".fbx", ".glb", ".gltf")):
                full = os.path.join(args.input_dir, fname)
                convert_file(
                    full, "", args.output_dir or args.input_dir, actions_filter,
                    args.type, args.auto_touch, args.touch_frame, args.holdball,
                    args.lay_state, args.key_step, args.fps,
                    trim_start=args.trim_start, trim_end=args.trim_end
                )
    else:
        raise SystemExit("Provide --input or --input-dir")


if __name__ == "__main__":
    main()
