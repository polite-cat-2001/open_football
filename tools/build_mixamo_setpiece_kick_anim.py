# Builds GameplayFootball Arena set-piece kick .anim clips from Mixamo
# assets/mixamo_raw/Soccer Penalty Kick.fbx into assets/lab_anims/mixamo/:
#   1) setpiece_penalty_kick.anim (specialvar2=3) — placed inside-foot ("щёчка") strike
#   2) setpiece_power_kick.anim   (specialvar2=4) — power instep / laces ("подъём") drive
# (Arena-only experimental clips; gpf_data & NetGetAnimationHash stay 100% untouched).
#
# AnimCollection::LoadExtraAnimFile automatically mirrors each clip into a matching
# left-footed variant (<touchfoot>left</touchfoot>, opposite approach arc & plant foot).
#
# Run with Blender:
#   & "C:\Program Files\Blender Foundation\Blender 5.2\blender.exe" --background --python tools/build_mixamo_setpiece_kick_anim.py

import math
import os
import sys

SCRIPT_DIR = os.path.dirname(os.path.abspath(__file__))
if SCRIPT_DIR not in sys.path:
    sys.path.insert(0, SCRIPT_DIR)

import bpy
from mathutils import Euler, Matrix, Quaternion, Vector

import mixamo_to_gpf_anim as m2g

PROJECT_ROOT = os.path.dirname(SCRIPT_DIR)
SRC_FBX = os.path.join(PROJECT_ROOT, "assets", "mixamo_raw", "Soccer Penalty Kick.fbx")
OUT_SIDEFOOT = os.path.join(PROJECT_ROOT, "gpf_data", "media", "animations", "shot", "mixamo_setpiece_penalty_kick.anim")
OUT_POWER = os.path.join(PROJECT_ROOT, "gpf_data", "media", "animations", "shot", "mixamo_setpiece_power_kick.anim")

# Measured directly on assets/models/gpf_fullbody.glb part_shoe_right in right_ankle local space:
#   X: [-0.0527, +0.0531] (medial / inside face "щёчка" is +0.0531)
#   Y: [-0.1603, +0.0997] (toe = -0.160, arch = -0.045, heel = +0.100)
#   Z: [-0.0904, +0.0278] (sole = -0.090, top of laces = +0.015..-0.020)
R_MEDIAL_LOCAL = Vector((0.053, -0.045, -0.055))   # "щёчка" (inside arch)
R_LACES_LOCAL = Vector((0.012, -0.095, -0.022))    # "подъём" (medial-dorsal instep / laces)
R_TOE_LOCAL = Vector((0.000, -0.155, -0.090))
R_HEEL_LOCAL = Vector((0.000,  0.085, -0.090))
L_ARCH_LOCAL = Vector((0.000, -0.040, -0.090))

THIGH_LEN = 0.42
SHIN_VEC = Vector((0.0, -0.04, -0.44))
SHIN_LEN = SHIN_VEC.length

BALL_RADIUS = 0.11
# Must match _default_SetPiece_RunupDist (2.2f) and _default_SetPiece_RunupFootLateral (0.8f) in gamedefines.hpp
SETPIECE_RUNUP_DIST = 2.20
SETPIECE_RUNUP_LATERAL = 0.80
TARGET_BALL_DIST = math.hypot(SETPIECE_RUNUP_DIST, SETPIECE_RUNUP_LATERAL)  # 2.34094 m
SETPIECE_APPROACH_ANGLE = math.atan2(SETPIECE_RUNUP_LATERAL, SETPIECE_RUNUP_DIST)  # 19.983 deg


def clamp(v, lo, hi):
    return max(lo, min(hi, v))


def smoothstep(edge0, edge1, x):
    t = clamp((x - edge0) / max(edge1 - edge0, 1e-6), 0.0, 1.0)
    return t * t * (3.0 - 2.0 * t)


def bell(x, a, b, c, d):
    """Smooth plateau bell: 0 for x<=a, ramps a->b, 1 on [b,c], ramps down c->d, 0 for x>=d."""
    return smoothstep(a, b, x) * (1.0 - smoothstep(c, d, x))


def get_body_yaw(q):
    v = q @ Vector((0.0, -1.0, 0.0))
    return math.atan2(v.x, -v.y)


def ground_sample(root_pos, quats):
    """Prevent either boot sole from clipping below Z=0."""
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


def solve_leg_ik_world(side, body_tf, ankle_world_target, knee_pole_world_fwd, ankle_world_rot):
    """
    Exact analytical 2-bone IK for either leg ("left" or "right") in GPF space
    (+X left, -Y forward, +Z up).
    Aligns thigh & shin so the ankle lands on ankle_world_target, the kneecap points
    cleanly toward knee_pole_world_fwd, and the boot adopts ankle_world_rot.
    """
    hip_off = m2g.GPF_OFFSETS[f"{side}_thigh"]
    hip_world = (body_tf @ Matrix.Translation(hip_off)).to_translation()
    body_rot = body_tf.to_quaternion().normalized()
    body_inv = body_rot.inverted()

    rel_w = ankle_world_target - hip_world
    dist = rel_w.length
    min_d = abs(SHIN_LEN - THIGH_LEN) + 0.08
    max_d = THIGH_LEN + SHIN_LEN - 0.008
    if dist < 1e-5:
        rel_w = Vector((0.0, 0.0, -min_d))
        dist = min_d
    elif dist > max_d:
        rel_w = rel_w.normalized() * max_d
        dist = max_d
    elif dist < min_d:
        rel_w = rel_w.normalized() * min_d
        dist = min_d

    # Interior knee bend (+X bends shin backward toward +Y in GPF)
    shin_rest_ang = math.atan2(-SHIN_VEC.y, -SHIN_VEC.z)
    cos_knee_ext = clamp(
        (THIGH_LEN * THIGH_LEN + SHIN_LEN * SHIN_LEN - dist * dist) / (2.0 * THIGH_LEN * SHIN_LEN),
        -1.0,
        1.0,
    )
    interior_knee = math.acos(cos_knee_ext)
    knee_bend = max(0.05, (math.pi - interior_knee) + shin_rest_ang)
    q_knee = Quaternion((1.0, 0.0, 0.0), knee_bend)

    # With q_knee applied, ankle offset in thigh-local space:
    ankle_in_thigh = Vector((0.0, 0.0, -THIGH_LEN)) + (q_knee @ SHIN_VEC)
    u = ankle_in_thigh.normalized()
    v_w = rel_w.normalized()

    # World orientation of thigh mapping u -> v_w, then twist around v_w so kneecap (-Y local)
    # points directly toward knee_pole_world_fwd.
    q_align_w = u.rotation_difference(v_w)
    cur_fwd = q_align_w @ Vector((0.0, -1.0, 0.0))
    des_fwd = knee_pole_world_fwd.normalized()
    proj_cur = cur_fwd - v_w * cur_fwd.dot(v_w)
    proj_des = des_fwd - v_w * des_fwd.dot(v_w)
    if proj_cur.length > 1e-4 and proj_des.length > 1e-4:
        proj_cur.normalize()
        proj_des.normalize()
        cos_tw = clamp(proj_cur.dot(proj_des), -1.0, 1.0)
        sin_tw = v_w.dot(proj_cur.cross(proj_des))
        twist_ang = math.atan2(sin_tw, cos_tw)
        q_thigh_w = (Quaternion(v_w, twist_ang) @ q_align_w).normalized()
    else:
        q_thigh_w = q_align_w.normalized()

    q_thigh = (body_inv @ q_thigh_w).normalized()
    parent_ankle_w = (body_rot @ q_thigh @ q_knee).normalized()
    q_ankle = (parent_ankle_w.inverted() @ ankle_world_rot).normalized()
    return q_thigh, q_knee, q_ankle


def find_instep_contact_frame(samples):
    """
    Locate the exact 100 Hz frame where the inside of the right foot ("щёчка")
    makes initial contact with the back surface of the ball while swinging at
    peak speed alongside the planted left foot.
    """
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
    if v_dir.length < 1e-5:
        v_dir = Vector((0.0, -1.0))
    else:
        v_dir.normalize()

    ball_xy = Vector((r_med[best_f].x + v_dir.x * BALL_RADIUS, r_med[best_f].y + v_dir.y * BALL_RADIUS))
    ball_pos = Vector((ball_xy.x, ball_xy.y, BALL_RADIUS))
    return best_f, ball_pos


def apply_power_instep_pose(frame_i, root_pos, qmap):
    """
    Transforms the strike window (f52..108) from side-foot ("щёчка") into a grounded
    power instep ("подъём под мяч") drive using analytical 2-bone leg IK on both legs:
      - Subtle athletic crouch (-5.8 cm hip drop across f54..98) with 2-bone IK on the
        planted left leg so the left boot stays glued to the turf while both knees flex
        naturally instead of kicking stiff-legged.
      - Low sweeping right-foot arc skimming close to the grass (ankle ~0.13 m, laces
        ~0.075-0.085 m — clearly UNDER the ball's 0.11 m center) with a natural ~22 deg
        plantarflexion and +18 deg medial-downward instep tilt ("залезть под мяч").
      - Subtle cohesive torso lean toward the planted leg and arm counterbalance.
    """
    f = float(frame_i)
    w_crouch = bell(f, 54.0, 66.0, 79.0, 98.0)
    w_leg = bell(f, 52.0, 64.0, 84.0, 108.0)
    if w_crouch <= 1e-5 and w_leg <= 1e-5:
        return

    # 1. Measure baseline ankle poses & left knee pole BEFORE dropping pelvis or editing joints
    gtf_base, _, _ = m2g.compute_gpf_fk(root_pos, qmap)
    base_r_ankle = gtf_base["right_ankle"].to_translation()
    base_l_ankle = gtf_base["left_ankle"].to_translation()
    base_l_ankle_rot = gtf_base["left_ankle"].to_quaternion().normalized()
    base_l_knee_pole = (gtf_base["left_thigh"].to_quaternion() @ Vector((0.0, -1.0, 0.0))).normalized()

    # 2. Subtle knee-bend crouch: lower pelvis slightly so both plant & kicking knees bend naturally
    root_pos.z -= 0.058 * w_crouch

    # 3. Subtle cohesive upper-body lean toward planted left leg & forward over the ball
    w_lean = bell(f, 56.0, 67.0, 82.0, 102.0)
    w_chest = bell(f, 62.0, 70.0, 77.0, 94.0)
    mid_delta = Euler(
        (math.radians(6.0) * w_chest, math.radians(10.0) * w_lean, math.radians(4.0) * w_lean),
        "XYZ",
    ).to_quaternion()
    qmap["middle"] = (mid_delta @ qmap["middle"]).normalized()
    l_sh_delta = Euler((math.radians(-6.0) * w_lean, math.radians(14.0) * w_lean, 0.0), "XYZ").to_quaternion()
    qmap["left_shoulder"] = (l_sh_delta @ qmap["left_shoulder"]).normalized()
    r_sh_delta = Euler((math.radians(8.0) * w_lean, -math.radians(6.0) * w_lean, 0.0), "XYZ").to_quaternion()
    qmap["right_shoulder"] = (r_sh_delta @ qmap["right_shoulder"]).normalized()

    # Recompute FK with lowered pelvis so both leg IK solvers use the crouched hip positions
    gtf_cur, _, _ = m2g.compute_gpf_fk(root_pos, qmap)

    # 4. Left (plant) leg 2-bone IK: keep planted foot locked on the turf while left knee bends
    if w_crouch > 1e-5:
        w_l_ik = bell(f, 54.0, 62.0, 85.0, 98.0)
        q_lth, q_lkn, q_lan = solve_leg_ik_world(
            "left", gtf_cur["body"], base_l_ankle, base_l_knee_pole, base_l_ankle_rot
        )
        for bname, q_ik in (("left_thigh", q_lth), ("left_knee", q_lkn), ("left_ankle", q_lan)):
            q_orig = qmap[bname]
            if q_orig.dot(q_ik) < 0.0:
                q_ik = -q_ik
            qmap[bname] = q_orig.slerp(q_ik, w_l_ik).normalized()

    if w_leg <= 1e-5:
        return

    # 5. Shape right-ankle trajectory for a low, under-the-ball instep sweep:
    #    - Natural cocked backswing (f54..71)
    #    - Low sweep UNDER the ball at impact (f70..75: ankle ~0.13 m, laces ~0.075-0.085 m)
    #    - Smooth rising follow-through driving through & under the ball (f76..106)
    w_back = bell(f, 54.0, 62.0, 66.5, 71.5)
    w_strike = bell(f, 67.0, 71.5, 74.5, 79.5)
    w_follow = bell(f, 75.0, 83.0, 92.0, 108.0)

    ankle_target = base_r_ankle.copy()
    ankle_target.y += 0.10 * w_back
    ankle_target.z += 0.05 * w_back
    # Drop the kicking ankle slightly below baseline through impact so the instep gets UNDER the ball
    ankle_target.z -= 0.014 * w_strike
    # Smooth rising follow-through across toward goal
    ankle_target.x += 0.07 * w_follow
    ankle_target.y -= 0.06 * w_follow
    ankle_target.z += 0.10 * w_follow

    # 6. Kick plane & natural instep boot orientation:
    #    - Moderate plantarflexion (+19 deg around X) keeps the boot sleek along the turf
    #      instead of jammed steeply toe-down.
    #    - Positive Y roll (+18 deg) lowers the medial/big-toe edge so the broad dorsal-medial
    #      instep wedges cleanly UNDER the lower-back curve of the ball!
    kick_yaw = math.radians(8.0 + 6.0 * smoothstep(64.0, 74.0, f) + 10.0 * smoothstep(74.0, 88.0, f))
    knee_yaw = kick_yaw - math.radians(5.0) * bell(f, 64.0, 71.0, 76.0, 86.0)
    kick_knee_pole = Vector((math.sin(knee_yaw), -math.cos(knee_yaw), 0.0)).normalized()

    boot_plantar_deg = 19.0 * bell(f, 56.0, 66.0, 75.5, 90.0) - 14.0 * bell(f, 75.5, 83.5, 92.0, 106.0)
    boot_roll_deg = 18.0 * bell(f, 58.0, 67.0, 80.0, 96.0)
    ankle_world_rot = (
        Quaternion((0.0, 0.0, 1.0), kick_yaw)
        @ Quaternion((1.0, 0.0, 0.0), math.radians(boot_plantar_deg))
        @ Quaternion((0.0, 1.0, 0.0), math.radians(boot_roll_deg))
    ).normalized()

    # 7. Analytical 2-bone IK for right kicking leg -> smooth slerp with original Mixamo leg
    q_th_ik, q_kn_ik, q_an_ik = solve_leg_ik_world(
        "right", gtf_cur["body"], ankle_target, kick_knee_pole, ankle_world_rot
    )
    for bname, q_ik in (("right_thigh", q_th_ik), ("right_knee", q_kn_ik), ("right_ankle", q_an_ik)):
        q_orig = qmap[bname]
        if q_orig.dot(q_ik) < 0.0:
            q_ik = -q_ik
        qmap[bname] = q_orig.slerp(q_ik, w_leg).normalized()


def calibrate_and_export(
    rotated_samples,
    raw_tf,
    contact_local,
    out_path,
    specialvar2,
    label,
    pose_modifier=None,
):
    yaw_0 = get_body_yaw(rotated_samples[0]["quats"]["body"])
    eased_roots = [Vector((0.0, 0.0, rotated_samples[0]["root"].z))]
    for i in range(1, len(rotated_samples)):
        dr = rotated_samples[i]["root"] - rotated_samples[i - 1]["root"]
        w_vel = smoothstep(0.0, 6.0, float(i))
        eased_roots.append(Vector((
            eased_roots[-1].x + dr.x * w_vel,
            eased_roots[-1].y + dr.y * w_vel,
            rotated_samples[i]["root"].z,
        )))

    mod_quats_list = []
    for i, s in enumerate(rotated_samples):
        w_yaw = 1.0 - smoothstep(0.0, 8.0, float(i))
        yaw_corr = -yaw_0 * w_yaw
        qmap = {}
        for bname, q in s["quats"].items():
            qn = (Quaternion((0.0, 0.0, 1.0), yaw_corr) @ q).normalized() if (bname == "body" and abs(yaw_corr) > 1e-6) else q.copy()
            qmap[bname] = qn
        if pose_modifier is not None:
            pose_modifier(i, eased_roots[i], qmap)
        if mod_quats_list:
            for bname, qn in qmap.items():
                if mod_quats_list[-1][bname].dot(qn) < 0.0:
                    qn.negate()
        mod_quats_list.append(qmap)

    # Measure contact point at raw_tf before stride calibration
    gtf_pre, _, _ = m2g.compute_gpf_fk(eased_roots[raw_tf], mod_quats_list[raw_tf])
    gtf_pre_next, _, _ = m2g.compute_gpf_fk(eased_roots[raw_tf + 1], mod_quats_list[raw_tf + 1])
    c_pre = (gtf_pre["right_ankle"] @ Matrix.Translation(contact_local)).to_translation()
    c_pre_next = (gtf_pre_next["right_ankle"] @ Matrix.Translation(contact_local)).to_translation()
    v_pre = (c_pre_next - c_pre).xy.normalized()
    dz_pre = clamp(BALL_RADIUS - c_pre.z, -BALL_RADIUS * 0.85, BALL_RADIUS * 0.85)
    r_horiz_pre = math.sqrt(max(0.0, BALL_RADIUS * BALL_RADIUS - dz_pre * dz_pre))
    ball_pre_xy = Vector((c_pre.x + v_pre.x * r_horiz_pre, c_pre.y + v_pre.y * r_horiz_pre))

    # Calibrate pre-plant strides (frames 6..62) so ball center lands dead on (0, -TARGET_BALL_DIST)
    corr_x = 0.0 - ball_pre_xy.x
    corr_y = -TARGET_BALL_DIST - ball_pre_xy.y

    out_samples = []
    for i in range(len(rotated_samples)):
        w_corr = smoothstep(6.0, 62.0, float(i))
        rp = Vector((
            eased_roots[i].x + corr_x * w_corr,
            eased_roots[i].y + corr_y * w_corr,
            eased_roots[i].z,
        ))
        rp = ground_sample(rp, mod_quats_list[i])
        out_samples.append({"frame": i, "root": rp, "quats": mod_quats_list[i]})

    # Final FK diagnostics
    gtf_tf, _, _ = m2g.compute_gpf_fk(out_samples[raw_tf]["root"], out_samples[raw_tf]["quats"])
    gtf_tf1, _, _ = m2g.compute_gpf_fk(out_samples[raw_tf + 1]["root"], out_samples[raw_tf + 1]["quats"])
    c_final = (gtf_tf["right_ankle"] @ Matrix.Translation(contact_local)).to_translation()
    c_final_next = (gtf_tf1["right_ankle"] @ Matrix.Translation(contact_local)).to_translation()
    lp_final = (gtf_tf["left_ankle"] @ Matrix.Translation(L_ARCH_LOCAL)).to_translation()
    r_toe_tf = (gtf_tf["right_ankle"] @ Matrix.Translation(R_TOE_LOCAL)).to_translation()
    r_heel_tf = (gtf_tf["right_ankle"] @ Matrix.Translation(R_HEEL_LOCAL)).to_translation()
    foot_fwd = (r_toe_tf - r_heel_tf).normalized()
    foot_yaw = math.degrees(math.atan2(foot_fwd.x, -foot_fwd.y))
    foot_pitch = math.degrees(math.asin(clamp(foot_fwd.z, -1.0, 1.0)))
    laces_n = (gtf_tf["right_ankle"].to_3x3() @ Vector((0.0, 0.0, 1.0))).normalized()
    v_final = (c_final_next - c_final).xy.normalized()
    v_spd = (c_final_next - c_final).length / 0.01
    dz_final = clamp(BALL_RADIUS - c_final.z, -BALL_RADIUS * 0.85, BALL_RADIUS * 0.85)
    r_horiz_final = math.sqrt(max(0.0, BALL_RADIUS * BALL_RADIUS - dz_final * dz_final))
    touch_pos = Vector((c_final.x + v_final.x * r_horiz_final, c_final.y + v_final.y * r_horiz_final, BALL_RADIUS))

    lh = gtf_tf["left_thigh"].to_translation()
    lk = gtf_tf["left_knee"].to_translation()
    la = gtf_tf["left_ankle"].to_translation()
    rh = gtf_tf["right_thigh"].to_translation()
    rk = gtf_tf["right_knee"].to_translation()
    ra = gtf_tf["right_ankle"].to_translation()
    l_bend_deg = math.degrees((lk - lh).angle(la - lk))
    r_bend_deg = math.degrees((rk - rh).angle(ra - rk))
    hip_z_tf = 0.5 * (lh.z + rh.z)

    lp_66 = (m2g.compute_gpf_fk(out_samples[66]["root"], out_samples[66]["quats"])[0]["left_ankle"] @ Matrix.Translation(L_ARCH_LOCAL)).to_translation()
    lp_76 = (m2g.compute_gpf_fk(out_samples[76]["root"], out_samples[76]["quats"])[0]["left_ankle"] @ Matrix.Translation(L_ARCH_LOCAL)).to_translation()
    plant_drift = (lp_76 - lp_66).xy.length

    min_toe_z_strike = min(
        (m2g.compute_gpf_fk(out_samples[f]["root"], out_samples[f]["quats"])[0]["right_ankle"] @ Matrix.Translation(R_TOE_LOCAL)).to_translation().z
        for f in range(66, 80)
    )

    v_in = (out_samples[2]["root"] - out_samples[0]["root"]).xy.length / 0.02
    v_out = (out_samples[-1]["root"] - out_samples[-3]["root"]).xy.length / 0.02
    yaw_start_final = math.degrees(get_body_yaw(out_samples[0]["quats"]["body"]))

    ball_dir = Vector((math.sin(SETPIECE_APPROACH_ANGLE), -math.cos(SETPIECE_APPROACH_ANGLE), 0.0)).normalized()

    os.makedirs(os.path.dirname(out_path), exist_ok=True)
    m2g.write_gpf_anim(
        out_path,
        out_samples,
        anim_type="shot",
        touch_frame=raw_tf,
        touch_pos=touch_pos,
        is_holdball=False,
        lay_state="",
        key_step=1,
        ball_direction=ball_dir,
        extra_meta={
            "specialvar2": str(specialvar2),
            "touchfoot": "right",
            "forcedfoot": "strong",
            "outgoingballdirection_maxdeviation": "1.0",
            "touch_maxpowerfactor": "1.0",
            "touch_difficultyfactor": "0.0",
        },
    )

    print(f"[OK] {label} -> {out_path} (specialvar2={specialvar2})")
    print(f"     touch_f={raw_tf} | touch_pos=({touch_pos.x:+.4f}, {touch_pos.y:+.4f}, {touch_pos.z:+.4f}) | stride_corr=({corr_x:+.3f},{corr_y:+.3f})m")
    print(f"     hip_z={hip_z_tf:.3f}m | L_knee={l_bend_deg:.1f}deg R_knee={r_bend_deg:.1f}deg | R_ank_z={ra.z:.3f}m | min_toe_z={min_toe_z_strike:+.3f}m")
    print(f"     foot_yaw={foot_yaw:+.1f} deg | foot_pitch={foot_pitch:+.1f} deg | laces_n=({laces_n.x:+.2f},{laces_n.y:+.2f},{laces_n.z:+.2f}) | spd={v_spd:.2f} m/s")
    print(f"     L_plant=({lp_final.x:+.3f},{lp_final.y:+.3f},{lp_final.z:+.3f}) drift={plant_drift*100:.1f}cm | contact[tf]=({c_final.x:+.3f},{c_final.y:+.3f},{c_final.z:+.3f}) -> [tf+1]=({c_final_next.x:+.3f},{c_final_next.y:+.3f},{c_final_next.z:+.3f})")
    print(f"     v_in={v_in:.3f} m/s | v_out={v_out:.3f} m/s | yaw0={yaw_start_final:+.2f} deg")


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
    raw_tf, raw_ball = find_instep_contact_frame(raw_samples)
    raw_ball_angle = math.atan2(raw_ball.x, -raw_ball.y)
    rot_z = -raw_ball_angle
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

    # 1. Placed inside-foot ("щёчка") — specialvar2=3
    calibrate_and_export(
        rotated, raw_tf, R_MEDIAL_LOCAL, OUT_SIDEFOOT,
        specialvar2=3, label="Side-Foot (щёчка)", pose_modifier=None,
    )

    # 2. Power instep / laces ("подъём") — specialvar2=4
    calibrate_and_export(
        rotated, raw_tf, R_LACES_LOCAL, OUT_POWER,
        specialvar2=4, label="Power Instep (подъём)", pose_modifier=apply_power_instep_pose,
    )


if __name__ == "__main__":
    build_all()
