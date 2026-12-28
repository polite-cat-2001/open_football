# Builds GameplayFootball Arena open-play curl ("щёчка с закруткой") .anim clips from
# assets/mixamo_raw/Soccer Penalty Kick.fbx into assets/lab_anims/mixamo/:
#   - curl_walk_short.anim   (specialvar2=5, Walk/Dribble 1-step close ball, touch=22)
#   - curl_walk_long.anim    (specialvar2=5, Walk/Dribble 2-step stride-in,  touch=33)
#   - curl_sprint_short.anim (specialvar2=5, Sprint 1-step close ball,       touch=22)
#   - curl_sprint_long.anim  (specialvar2=5, Sprint 2-step stride-in,        touch=33)
#   - curl_idle.anim         (specialvar2=5, Idle compact 1-step,            touch=25)
# (Arena-only experimental clips; gpf_data & NetGetAnimationHash stay 100% untouched).
#
# AnimCollection::LoadExtraAnimFile automatically mirrors each clip into a matching
# left-footed variant (<touchfoot>left</touchfoot>, bending ball right / CW).
#
# Run with Blender:
#   & "C:\Program Files\Blender Foundation\Blender 5.2\blender.exe" --background --python tools/build_mixamo_curl_anims.py

import math
import os
import sys

SCRIPT_DIR = os.path.dirname(os.path.abspath(__file__))
if SCRIPT_DIR not in sys.path:
    sys.path.insert(0, SCRIPT_DIR)

import bpy
from mathutils import Matrix, Quaternion, Vector

import mixamo_to_gpf_anim as m2g

PROJECT_ROOT = os.path.dirname(SCRIPT_DIR)
SRC_FBX = os.path.join(PROJECT_ROOT, "assets", "mixamo_raw", "Soccer Penalty Kick.fbx")
OUT_DIR = os.path.join(PROJECT_ROOT, "gpf_data", "media", "animations", "shot")

# Measured on assets/models/gpf_fullbody.glb part_shoe_right in right_ankle local space:
R_MEDIAL_LOCAL = Vector((0.053, -0.045, -0.055))   # inside arch ("щёчка")
R_TOE_LOCAL = Vector((0.000, -0.155, -0.090))
R_HEEL_LOCAL = Vector((0.000,  0.085, -0.090))
L_ARCH_LOCAL = Vector((0.000, -0.040, -0.090))
BALL_RADIUS = 0.11


def clamp(v, lo, hi):
    return max(lo, min(hi, v))


def smoothstep(edge0, edge1, x):
    t = clamp((x - edge0) / max(edge1 - edge0, 1e-6), 0.0, 1.0)
    return t * t * (3.0 - 2.0 * t)


def bell(x, a, b, c, d):
    return smoothstep(a, b, x) * (1.0 - smoothstep(c, d, x))


def get_body_yaw(q):
    v = q @ Vector((0.0, -1.0, 0.0))
    return math.atan2(v.x, -v.y)


def ground_sample(root_pos, quats):
    gtf, _, _ = m2g.compute_gpf_fk(root_pos, quats)
    sole_zs = []
    for ankle_name in ("left_ankle", "right_ankle"):
        atf = gtf[ankle_name]
        for pt in m2g.BOOT_SOLE_LOCAL:
            sole_zs.append((atf @ Matrix.Translation(pt)).to_translation().z)
    min_z = min(sole_zs)
    if min_z < 0.0:
        root_pos = root_pos.copy()
        root_pos.z -= min_z
    return root_pos


def find_inside_foot_contact(samples):
    """Locate the exact 100 Hz inside-foot strike frame in the raw clip."""
    n = len(samples)
    r_med = []
    l_arch = []
    for s in samples:
        gtf, _, _ = m2g.compute_gpf_fk(s["root"], s["quats"])
        r_med.append((gtf["right_ankle"] @ Matrix.Translation(R_MEDIAL_LOCAL)).to_translation())
        l_arch.append((gtf["left_ankle"] @ Matrix.Translation(L_ARCH_LOCAL)).to_translation())

    best_f = -1
    best_score = -1e9
    for i in range(40, min(n - 20, 100)):
        if l_arch[i].z > 0.045:
            continue
        v_fwd = (r_med[i + 1] - r_med[i - 1]) / 0.02
        spd_xy = math.hypot(v_fwd.x, v_fwd.y)
        if spd_xy < 9.0 or v_fwd.y > -8.0:
            continue
        dy_rel_plant = r_med[i].y - l_arch[i].y
        z_next = r_med[i + 1].z
        score = spd_xy * 2.0 - abs(dy_rel_plant - 0.04) * 35.0 - abs(z_next - BALL_RADIUS) * 40.0
        if score > best_score:
            best_score = score
            best_f = i

    if best_f < 0:
        raise RuntimeError("Could not detect right-foot strike frame in Soccer Penalty Kick.fbx")

    v_dir = (r_med[best_f + 1] - r_med[best_f]).xy
    v_dir = v_dir.normalized() if v_dir.length > 1e-5 else Vector((0.0, -1.0))
    ball_pos = Vector((r_med[best_f].x + v_dir.x * BALL_RADIUS, r_med[best_f].y + v_dir.y * BALL_RADIUS, BALL_RADIUS))
    return best_f, ball_pos


def build_curl_variant(
    rotated_samples,
    raw_tf,
    trim_start,
    trim_end,
    out_name,
    scale_entry,
    scale_plant,
    scale_exit,
    idle_entry=False,
    exit_yaw_target_deg=18.0,
    max_dev="0.48",
):
    """
    Slice Soccer Penalty Kick.fbx around the plant + wide-arm inside-foot ("щёчка") whip
    so it blends cleanly into open-play GPF dribbling across Idle / Walk / Sprint.
    """
    trimmed = m2g.trim_samples(rotated_samples, trim_start=trim_start, trim_end=trim_end)
    n = len(trimmed)
    touch_f = raw_tf - trim_start
    if touch_f <= 4 or touch_f >= n - 10:
        raise RuntimeError(f"Invalid touch_f={touch_f} for trim [{trim_start}..{trim_end}]")

    yaw_start = get_body_yaw(trimmed[0]["quats"]["body"])
    yaw_end = get_body_yaw(trimmed[-1]["quats"]["body"])
    exit_yaw_corr = math.radians(exit_yaw_target_deg) - yaw_end

    v0_raw = (trimmed[3]["root"] - trimmed[0]["root"]).xy
    entry_dir_ang = math.atan2(v0_raw.x, -v0_raw.y) if v0_raw.length > 1e-4 else 0.0

    out_samples = []
    cur_x = 0.0
    cur_y = 0.0
    prev_r = trimmed[0]["root"].copy()

    for i, s in enumerate(trimmed):
        fi = float(i)
        r = s["root"]
        dx_raw = r.x - prev_r.x
        dy_raw = r.y - prev_r.y
        prev_r = r.copy()

        w_to_plant = smoothstep(float(max(2, touch_f - 14)), float(max(4, touch_f - 5)), fi)
        w_to_exit = smoothstep(float(touch_f + 4), float(min(n - 4, touch_f + 22)), fi)
        s_pre = scale_entry * (1.0 - w_to_plant) + scale_plant * w_to_plant
        xy_scale = s_pre * (1.0 - w_to_exit) + scale_exit * w_to_exit

        if idle_entry:
            w_idle_in = 0.14 + 0.86 * smoothstep(0.0, 9.0, fi)
            w_idle_out = 1.0 - 0.55 * smoothstep(float(n - 18), float(n - 1), fi)
            xy_scale *= w_idle_in * w_idle_out

        w_rot_entry = 1.0 - smoothstep(1.0, 9.0, fi)
        step_v = Vector((dx_raw, dy_raw, 0.0))
        if abs(entry_dir_ang) > 1e-4 and w_rot_entry > 1e-4:
            step_v = Quaternion((0.0, 0.0, 1.0), -entry_dir_ang * w_rot_entry) @ step_v

        dx = step_v.x * xy_scale
        dy = step_v.y * xy_scale

        w_lat = smoothstep(1.0, 6.0, fi) * (1.0 - 0.7 * smoothstep(float(n - 10), float(n - 2), fi))
        dx *= w_lat

        if i > 0:
            cur_x += dx
            cur_y += dy

        w_in_yaw = 1.0 - smoothstep(0.0, 9.0, fi)
        w_out_yaw = smoothstep(float(n - 20), float(n - 1), fi)
        yaw_corr = -yaw_start * w_in_yaw + exit_yaw_corr * w_out_yaw

        new_quats = {}
        for bname, q in s["quats"].items():
            qn = (Quaternion((0.0, 0.0, 1.0), yaw_corr) @ q).normalized() if (bname == "body" and abs(yaw_corr) > 1e-6) else q.copy()
            if out_samples and out_samples[-1]["quats"][bname].dot(qn) < 0.0:
                qn.negate()
            new_quats[bname] = qn

        rp = ground_sample(Vector((cur_x, cur_y, r.z)), new_quats)
        out_samples.append({"frame": i, "root": rp, "quats": new_quats})

    gtf_tf, _, _ = m2g.compute_gpf_fk(out_samples[touch_f]["root"], out_samples[touch_f]["quats"])
    gtf_tf1, _, _ = m2g.compute_gpf_fk(out_samples[touch_f + 1]["root"], out_samples[touch_f + 1]["quats"])
    c0 = (gtf_tf["right_ankle"] @ Matrix.Translation(R_MEDIAL_LOCAL)).to_translation()
    c1 = (gtf_tf1["right_ankle"] @ Matrix.Translation(R_MEDIAL_LOCAL)).to_translation()
    v_kick = (c1 - c0).xy.normalized()
    v_spd = (c1 - c0).length / 0.01
    touch_pos = Vector((c0.x + v_kick.x * BALL_RADIUS, c0.y + v_kick.y * BALL_RADIUS, BALL_RADIUS))

    pf_a = max(0, touch_f - 6)
    pf_b = min(n - 1, touch_f + 4)
    lp_a = (m2g.compute_gpf_fk(out_samples[pf_a]["root"], out_samples[pf_a]["quats"])[0]["left_ankle"] @ Matrix.Translation(L_ARCH_LOCAL)).to_translation()
    lp_b = (m2g.compute_gpf_fk(out_samples[pf_b]["root"], out_samples[pf_b]["quats"])[0]["left_ankle"] @ Matrix.Translation(L_ARCH_LOCAL)).to_translation()
    plant_drift = (lp_b - lp_a).xy.length

    r_toe = (gtf_tf["right_ankle"] @ Matrix.Translation(R_TOE_LOCAL)).to_translation()
    r_heel = (gtf_tf["right_ankle"] @ Matrix.Translation(R_HEEL_LOCAL)).to_translation()
    foot_fwd = (r_toe - r_heel).normalized()
    foot_yaw = math.degrees(math.atan2(foot_fwd.x, -foot_fwd.y))

    v_in = (out_samples[4]["root"] - out_samples[0]["root"]).xy.length / 0.04
    v_out = (out_samples[-1]["root"] - out_samples[-5]["root"]).xy.length / 0.04
    yaw0_f = math.degrees(get_body_yaw(out_samples[0]["quats"]["body"]))
    yaw_end_f = math.degrees(get_body_yaw(out_samples[-1]["quats"]["body"]))

    ball_dir = Vector((math.sin(math.radians(15.0)), -math.cos(math.radians(15.0)), 0.0)).normalized()

    out_path = os.path.join(OUT_DIR, out_name)
    os.makedirs(OUT_DIR, exist_ok=True)
    m2g.write_gpf_anim(
        out_path,
        out_samples,
        anim_type="shot",
        touch_frame=touch_f,
        touch_pos=touch_pos,
        is_holdball=False,
        lay_state="",
        key_step=1,
        ball_direction=ball_dir,
        extra_meta={
            "specialvar2": "5",
            "touchfoot": "right",
            "forcedfoot": "strong",
            "outgoingballdirection_maxdeviation": max_dev,
            "touch_maxpowerfactor": "1.0",
            "touch_difficultyfactor": "0.15",
        },
    )

    print(
        f"[CURL] {out_name:24s} | len={n-1:2d} tf={touch_f:2d} | "
        f"v_in={v_in:4.2f} v_out={v_out:4.2f} m/s | "
        f"tp=({touch_pos.x:+.2f},{touch_pos.y:+.2f}) | "
        f"plant_drift={plant_drift*100:4.1f}cm | foot_yaw={foot_yaw:+5.1f} | "
        f"yaw={yaw0_f:+.1f}->{yaw_end_f:+.1f} | kick_v={v_spd:.1f}"
    )


def build_all():
    if not os.path.isfile(SRC_FBX):
        raise FileNotFoundError(f"Missing source FBX: {SRC_FBX}")

    arm = m2g.import_source(SRC_FBX)
    mapping = m2g.resolve_bone_map(arm)
    yaw_fix = m2g.detect_facing_yaw(arm, mapping)
    action = arm.animation_data.action if arm.animation_data else None
    if action is None and bpy.data.actions:
        action = bpy.data.actions[0]
    if action is None:
        raise RuntimeError("No action found in Soccer Penalty Kick.fbx")

    raw_samples = m2g.sample_action_to_gpf(arm, action, mapping, yaw_fix)
    raw_tf, raw_ball = find_inside_foot_contact(raw_samples)
    rot_z = -math.atan2(raw_ball.x, -raw_ball.y)
    q_rot = Quaternion((0.0, 0.0, 1.0), rot_z)
    rot_m = q_rot.to_matrix()

    rotated = []
    for i, s in enumerate(raw_samples):
        r_new = rot_m @ s["root"]
        new_quats = {}
        for bname, q in s["quats"].items():
            qn = (q_rot @ q).normalized() if bname == "body" else q.copy()
            if rotated and rotated[-1]["quats"][bname].dot(qn) < 0.0:
                qn.negate()
            new_quats[bname] = qn
        rotated.append({"frame": i, "root": r_new, "quats": new_quats})

    build_curl_variant(
        rotated, raw_tf, trim_start=51, trim_end=113,
        out_name="mixamo_curl_walk_short.anim",
        scale_entry=1.45, scale_plant=1.05, scale_exit=2.60,
        idle_entry=False, exit_yaw_target_deg=18.0, max_dev="0.48",
    )
    build_curl_variant(
        rotated, raw_tf, trim_start=40, trim_end=113,
        out_name="mixamo_curl_walk_long.anim",
        scale_entry=1.78, scale_plant=1.05, scale_exit=2.60,
        idle_entry=False, exit_yaw_target_deg=18.0, max_dev="0.48",
    )
    build_curl_variant(
        rotated, raw_tf, trim_start=51, trim_end=113,
        out_name="mixamo_curl_sprint_short.anim",
        scale_entry=2.12, scale_plant=1.22, scale_exit=3.20,
        idle_entry=False, exit_yaw_target_deg=15.0, max_dev="0.48",
    )
    build_curl_variant(
        rotated, raw_tf, trim_start=40, trim_end=113,
        out_name="mixamo_curl_sprint_long.anim",
        scale_entry=2.55, scale_plant=1.22, scale_exit=3.20,
        idle_entry=False, exit_yaw_target_deg=15.0, max_dev="0.48",
    )
    build_curl_variant(
        rotated, raw_tf, trim_start=48, trim_end=115,
        out_name="mixamo_curl_idle.anim",
        scale_entry=0.82, scale_plant=0.82, scale_exit=1.00,
        idle_entry=True, exit_yaw_target_deg=18.0, max_dev="0.52",
    )


if __name__ == "__main__":
    build_all()
