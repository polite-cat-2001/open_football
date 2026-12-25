# Builds GameplayFootball Arena chip-kick .anim clips into assets/lab_anims/mixamo/
# (Arena-only experimental clips; gpf_data & NetGetAnimationHash stay 100% untouched).
#
# Produces TWO distinct chip families (each auto-mirrored left/right by GPF AnimCollection):
#   1) Straight chip (specialvar2=1) - pure sagittal straight-ahead scoop with ZERO sideways
#      heel swing: quick straight wind-up -> boot digs straight into the turf directly under
#      the ball at touchFrame -> dead turf-stop (no high follow-through) -> smooth run exit.
#        - chip_straight_walk.anim
#        - chip_straight_sprint.anim
#        - chip_straight_idle.anim
#   2) Sideways / flank chip (specialvar2=2) - raw Mixamo Chip.fbx diagonal/sideways scoop
#      with touchFrame synced to the exact lowest turf-dig frame (frame 20):
#        - chip_side_walk.anim
#        - chip_side_sprint.anim
#        - chip_side_idle.anim
#
# Run with Blender:
#   & "C:\Program Files\Blender Foundation\Blender 5.2\blender.exe" --background --python tools/build_mixamo_chip_anims.py

import math
import os
import sys

SCRIPT_DIR = os.path.dirname(os.path.abspath(__file__))
if SCRIPT_DIR not in sys.path:
    sys.path.insert(0, SCRIPT_DIR)

import bpy
from mathutils import Euler, Matrix, Quaternion, Vector

import mixamo_to_gpf_anim as m2g

BOOT_TOE_LOCAL = Vector((0.0, -0.155, -0.090))
BOOT_HEEL_LOCAL = Vector((0.0, 0.085, -0.090))
THIGH_LEN = 0.42
SHIN_VEC = Vector((0.0, -0.04, -0.44))
SHIN_LEN = SHIN_VEC.length


def smoothstep(edge0, edge1, x):
    t = max(0.0, min(1.0, (x - edge0) / max(edge1 - edge0, 1e-6)))
    return t * t * (3.0 - 2.0 * t)


def clamp(v, lo, hi):
    return max(lo, min(hi, v))


def parse_gpf_anim(path):
    """Load an existing native GPF .anim file into dense 100 Hz samples."""
    tracks = {}
    with open(path, "r", encoding="utf-8") as f:
        for line in f:
            line = line.strip()
            if not line or line.startswith("<") or line.startswith("\t"):
                continue
            parts = line.split(",")
            if parts[0] == "player":
                pts = {}
                for k in range(1, len(parts), 4):
                    pts[int(parts[k])] = Vector((float(parts[k + 1]), float(parts[k + 2]), float(parts[k + 3])))
                tracks["player"] = pts
            elif len(parts) > 5 and parts[0] in (
                "body", "middle", "neck",
                "left_shoulder", "left_elbow", "right_shoulder", "right_elbow",
                "left_thigh", "left_knee", "left_ankle",
                "right_thigh", "right_knee", "right_ankle",
            ):
                pts = {}
                for k in range(1, len(parts), 5):
                    pts[int(parts[k])] = Quaternion((
                        float(parts[k + 4]), float(parts[k + 1]), float(parts[k + 2]), float(parts[k + 3])
                    )).normalized()
                tracks[parts[0]] = pts
    max_f = max(tracks["player"].keys())

    def sample_vec(pts, fr):
        ks = sorted(pts.keys())
        if fr <= ks[0]:
            return pts[ks[0]].copy()
        if fr >= ks[-1]:
            return pts[ks[-1]].copy()
        for a, b in zip(ks, ks[1:]):
            if a <= fr <= b:
                t = (fr - a) / float(b - a)
                return pts[a].lerp(pts[b], t)
        return pts[ks[-1]].copy()

    def sample_q(pts, fr):
        ks = sorted(pts.keys())
        if fr <= ks[0]:
            return pts[ks[0]].copy()
        if fr >= ks[-1]:
            return pts[ks[-1]].copy()
        for a, b in zip(ks, ks[1:]):
            if a <= fr <= b:
                t = (fr - a) / float(b - a)
                return pts[a].slerp(pts[b], t)
        return pts[ks[-1]].copy()

    return tracks, max_f, sample_vec, sample_q


def solve_leg_ik_local(body_tf, side, ankle_world_target, ankle_world_rot=None):
    """
    Analytical 2-bone leg IK in GPF space (+X left, -Y forward, +Z up).
    Returns (q_thigh, q_knee, q_ankle) local quaternions so the ankle joint hits ankle_world_target
    with natural forward-bending knee (+X rotation in GPF).
    """
    hip_off = m2g.GPF_OFFSETS[f"{side}_thigh"]
    hip_world = (body_tf @ Matrix.Translation(hip_off)).to_translation()
    body_rot = body_tf.to_quaternion().normalized()
    body_inv = body_rot.inverted()

    # Target vector in body-local space (body I-pose: -Y forward, -Z down, +X left).
    rel = body_inv @ (ankle_world_target - hip_world)
    dist = rel.length
    min_d = abs(SHIN_LEN - THIGH_LEN) + 0.08
    max_d = THIGH_LEN + SHIN_LEN - 0.008
    if dist < 1e-5:
        rel = Vector((0.0, 0.0, -min_d))
        dist = min_d
    elif dist > max_d:
        rel = rel.normalized() * max_d
        dist = max_d
    elif dist < min_d:
        rel = rel.normalized() * min_d
        dist = min_d

    # Law of cosines for interior knee bend (in GPF, +X rotation bends lower leg backward toward +Y).
    # Account for slight built-in shin forward offset (0, -0.04, -0.44) -> ~5.2 deg rest angle.
    shin_rest_ang = math.atan2(-SHIN_VEC.y, -SHIN_VEC.z)  # ~0.0906 rad forward
    cos_knee_ext = clamp((THIGH_LEN * THIGH_LEN + SHIN_LEN * SHIN_LEN - dist * dist) / (2.0 * THIGH_LEN * SHIN_LEN), -1.0, 1.0)
    interior_knee = math.acos(cos_knee_ext)  # pi = straight, smaller = bent
    knee_bend = max(0.04, (math.pi - interior_knee) + shin_rest_ang)
    q_knee = Quaternion((1.0, 0.0, 0.0), knee_bend)

    # With q_knee applied, the ankle offset in thigh-local space is:
    ankle_in_thigh = Vector((0.0, 0.0, -THIGH_LEN)) + (q_knee @ SHIN_VEC)
    # Build thigh orientation that maps ankle_in_thigh -> rel with knee pointing straight forward (-Y).
    u = ankle_in_thigh.normalized()
    v = rel.normalized()
    # Lateral (X) roll keeps leg cleanly in sagittal plane (zero sideways twist!).
    # First rotate around Y (abduction/adduction) to align X component, then around X (flexion) for Y/Z.
    q_align = u.rotation_difference(v)
    # Remove any parasitic twist around the leg axis so the kneecap points straight forward (-Y).
    knee_fwd_world = q_align @ Vector((0.0, -1.0, 0.0))
    # Desired knee plane normal = cross(v, desired_fwd) projected orthogonal to v
    desired_fwd = Vector((0.0, -1.0, 0.0))
    proj_cur = knee_fwd_world - v * knee_fwd_world.dot(v)
    proj_des = desired_fwd - v * desired_fwd.dot(v)
    if proj_cur.length > 1e-4 and proj_des.length > 1e-4:
        proj_cur.normalize()
        proj_des.normalize()
        cos_tw = clamp(proj_cur.dot(proj_des), -1.0, 1.0)
        sin_tw = v.dot(proj_cur.cross(proj_des))
        twist_ang = math.atan2(sin_tw, cos_tw)
        q_thigh = (Quaternion(v, twist_ang) @ q_align).normalized()
    else:
        q_thigh = q_align.normalized()

    if ankle_world_rot is not None:
        parent_world_q = (body_rot @ q_thigh @ q_knee).normalized()
        q_ankle = (parent_world_q.inverted() @ ankle_world_rot).normalized()
    else:
        q_ankle = Quaternion()
    return q_thigh, q_knee, q_ankle


def find_turf_dig_touch(samples, search_start=12, search_end=30):
    """
    Find the EXACT 100 Hz frame where the right boot toe digs into the turf under the ball:
    minimum Z of the boot toe right as downward velocity turns into turf-braking / upward scoop.
    """
    best_f = search_start
    best_score = -1e9
    best_toe = Vector((0.0, -1.0, 0.02))
    toes = []
    for s in samples:
        gtf, _, _ = m2g.compute_gpf_fk(s["root"], s["quats"])
        toe = (gtf["right_ankle"] @ Matrix.Translation(BOOT_TOE_LOCAL)).to_translation()
        toes.append(toe)

    for i in range(max(1, search_start), min(len(samples) - 1, search_end + 1)):
        toe = toes[i]
        v_in = (toe - toes[i - 1]) / 0.01
        v_out = (toes[i + 1] - toe) / 0.01
        horiz_spd = math.hypot(v_in.x, v_in.y)
        # Reward: lowest toe height (actually digging into the turf), still carrying real kick speed (>5 m/s),
        # and right at the inflection where vz flips from downward (<=0) to flat/upward (>=0)!
        if horiz_spd < 4.5:
            continue
        inflection_bonus = 2.5 if (v_in.z <= 0.3 and v_out.z >= -0.3) else 0.0
        score = -toe.z * 80.0 + min(horiz_spd, 11.0) * 0.45 + inflection_bonus
        if score > best_score:
            best_score = score
            best_f = i
            best_toe = toe.copy()
    return best_f, best_toe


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


def build_sideways_variant(
    raw_samples,
    out_path,
    trim_start_100hz,
    trim_end_100hz,
    xy_scale=1.0,
    idle_entry=False,
    max_dev="0.55",
):
    """
    Sideways / flank chip (specialvar2=2) directly from raw Mixamo Chip.fbx.
    Zero artificial yaw warp; touchFrame & touchPos locked to the exact turf-dig impact frame!
    """
    trimmed = m2g.trim_samples(raw_samples, trim_start=trim_start_100hz, trim_end=trim_end_100hz)
    n = len(trimmed)

    def get_quat_z_yaw(q):
        v = q @ Vector((0.0, -1.0, 0.0))
        return math.atan2(v.x, -v.y)

    yaw_start = get_quat_z_yaw(trimmed[0]["quats"]["body"])
    yaw_end = get_quat_z_yaw(trimmed[-1]["quats"]["body"])

    out_samples = []
    cur_x = 0.0
    cur_y = 0.0
    prev_root = trimmed[0]["root"].copy()

    for i, s in enumerate(trimmed):
        r = s["root"]
        dx = (r.x - prev_root.x) * xy_scale
        dy = (r.y - prev_root.y) * xy_scale
        prev_root = r.copy()

        # Straight entry/exit root heading along -Y for clean GPF movement blends
        w_straight_x = smoothstep(2.0, 8.0, float(i)) * (1.0 - smoothstep(float(n - 9), float(n - 3), float(i)))
        dx *= w_straight_x

        if idle_entry:
            w_in = smoothstep(0.0, 12.0, float(i))
            w_out = 1.0 - 0.65 * smoothstep(float(n - 14), float(n - 1), float(i))
            dx *= w_in * w_out
            dy *= w_in * w_out

        if i > 0:
            cur_x += dx
            cur_y += dy

        w_in_yaw = 1.0 - smoothstep(0.0, 9.0, float(i))
        w_out_yaw = smoothstep(float(n - 16), float(n - 1), float(i))
        yaw_rad = -yaw_start * w_in_yaw - yaw_end * w_out_yaw

        new_quats = {}
        for bname, q in s["quats"].items():
            if bname == "body" and abs(yaw_rad) > 1e-6:
                q_new = (Quaternion((0.0, 0.0, 1.0), yaw_rad) @ q).normalized()
            else:
                q_new = q.copy()
            if out_samples and out_samples[-1]["quats"][bname].dot(q_new) < 0.0:
                q_new.negate()
            new_quats[bname] = q_new

        root_pos = ground_sample(Vector((cur_x, cur_y, r.z)), new_quats)
        out_samples.append({"frame": i, "root": root_pos, "quats": new_quats})

    # Exact turf-dig frame & toe contact point!
    tf, toe_pos = find_turf_dig_touch(out_samples, search_start=max(14, 52 - trim_start_100hz - 5), search_end=min(n - 10, 52 - trim_start_100hz + 5))
    # Place the ball right on the front-inside edge of the digging toe (in the (+0.64, -0.77) scoop direction)
    # so at touchFrame the toe literally slides under the bottom of the ball (z = 0.00..0.02) as it launches!
    touch_pos = Vector((toe_pos.x + 0.03, toe_pos.y - 0.03, 0.11))

    v_in = (out_samples[4]["root"] - out_samples[0]["root"]).xy.length / 0.04
    v_out = (out_samples[-1]["root"] - out_samples[-5]["root"]).xy.length / 0.04

    m2g.write_gpf_anim(
        out_path,
        out_samples,
        anim_type="shot",
        touch_frame=tf,
        touch_pos=touch_pos,
        is_holdball=False,
        lay_state="",
        key_step=2,
        ball_direction=Vector((0.64, -0.77, 0.0)).normalized(),
        extra_meta={
            "touchfoot": "right",
            "forcedfoot": "strong",
            "specialvar2": "2",
            "outgoingballdirection_maxdeviation": max_dev,
        },
    )
    print(
        f"[SIDE CHIP]     {os.path.basename(out_path):24s} | len={n-1:2d} touch={tf:2d} "
        f"toe=({toe_pos.x:+.2f},{toe_pos.y:+.2f},{toe_pos.z:.3f}) tp=({touch_pos.x:+.2f},{touch_pos.y:+.2f},{touch_pos.z:.2f}) "
        f"v_in={v_in:.2f} v_out={v_out:.2f} m/s"
    )
    return out_samples, tf, touch_pos


def solve_sagittal_leg_ik(body_tf, side, ankle_world_target, local_ankle_x_deg):
    """
    Pure 2D sagittal-plane (YZ) 2-bone leg IK around the X axis ONLY.
    Zero Y/Z twist is mathematically possible -> knee & thigh can NEVER flip or twist!
    Returns (q_thigh, q_knee, q_ankle), all strictly pure X-axis rotations.
    """
    hip_off = m2g.GPF_OFFSETS[f"{side}_thigh"]
    hip_world = (body_tf @ Matrix.Translation(hip_off)).to_translation()
    body_eul = body_tf.to_euler("XYZ")
    body_pitch_x = body_eul.x

    # Vector from hip to target ankle in world YZ plane (-Y forward, +Z up)
    dy = ankle_world_target.y - hip_world.y
    dz = ankle_world_target.z - hip_world.z
    dist = math.hypot(dy, dz)
    min_d = 0.34
    max_d = THIGH_LEN + SHIN_LEN - 0.010
    if dist < min_d:
        scale = min_d / max(dist, 1e-5)
        dy *= scale
        dz *= scale
        dist = min_d
    elif dist > max_d:
        scale = max_d / dist
        dy *= scale
        dz *= scale
        dist = max_d

    # Account for GPF shin's slight forward rest offset (0, -0.04, -0.44)
    shin_rest_ang = math.atan2(-SHIN_VEC.y, -SHIN_VEC.z)  # +0.0906 rad forward
    cos_int = clamp((THIGH_LEN * THIGH_LEN + SHIN_LEN * SHIN_LEN - dist * dist) / (2.0 * THIGH_LEN * SHIN_LEN), -1.0, 1.0)
    interior = math.acos(cos_int)
    # In GPF, +X rotation on knee bends lower leg backward (+Y). Keep strictly anatomical [14 deg .. 115 deg].
    knee_x = clamp((math.pi - interior) + shin_rest_ang, math.radians(14.0), math.radians(115.0))
    q_knee = Quaternion((1.0, 0.0, 0.0), knee_x)

    # Resulting ankle offset in thigh-local YZ plane
    a_loc = Vector((0.0, 0.0, -THIGH_LEN)) + (q_knee @ SHIN_VEC)
    # Angle of vector (y, z) measured from straight down (0, -1), where +X rotation moves (0,-1) -> (+Y, 0):
    # Rot_x(theta) * (0, 0, -1) = (0, +sin(theta), -cos(theta)) => theta = atan2(y, -z)
    ang_loc = math.atan2(a_loc.y, -a_loc.z)
    ang_tgt = math.atan2(dy, -dz)
    thigh_world_x = ang_tgt - ang_loc
    thigh_x = clamp(thigh_world_x - body_pitch_x, math.radians(-62.0), math.radians(48.0))

    q_thigh = Quaternion((1.0, 0.0, 0.0), thigh_x)
    # Keep ankle strictly locked in natural anatomical pitch range [-24 deg .. +28 deg]
    q_ankle = Quaternion((1.0, 0.0, 0.0), math.radians(clamp(local_ankle_x_deg, -24.0, 28.0)))
    return q_thigh, q_knee, q_ankle


def build_straight_variant(
    hp_path,
    out_path,
    xy_scale=1.0,
    idle_entry=False,
    max_dev="0.55",
):
    """
    Brand-new STRAIGHT chip (specialvar2=1):
      - Pure anatomical 1-axis (X-only) sagittal leg motion: ZERO thigh/knee twist, ZERO broken ankle!
      - Deep, crisp straight backswing (f=0..15): thigh +35 deg back, knee bends cleanly to 108 deg,
        ankle LOCKED FIRM & STRAIGHT (+16 deg -> +20 deg, never flopping!).
      - Snappy straight downward whip into the turf directly under the ball at touchFrame=27
        (Rthigh -> -44 deg, Rknee -> +20 deg, locked flat boot digging right at grass level!).
      - Iconic DEAD TURF STOP (f=27..46): pure 2D sagittal leg IK pins the right boot on the turf
        while the hips glide smoothly forward over it (zero high follow-through, ankle clamped within
        [-18..+22 deg]!), then transitions cleanly into the next running stride!
    """
    tracks, hp_max, s_vec, s_q = parse_gpf_anim(hp_path)
    n_frames = 65  # frames 0..64 (0.64s)
    touch_f = 27

    def map_hp_frame(i):
        if i <= touch_f:
            return (i / float(touch_f)) * 11.8
        elif i <= 45:
            return 11.8 + ((i - touch_f) / 18.0) * (28.0 - 11.8)
        else:
            return 28.0 + ((i - 45) / float(n_frames - 1 - 45)) * (float(hp_max) - 28.0)

    # Pass 1: smooth root trajectory + straight upper body + grounded left plant leg
    base_samples = []
    cur_y = 0.0
    prev_hp_y = s_vec(tracks["player"], 0.0).y

    for i in range(n_frames):
        hf = map_hp_frame(i)
        hp_root = s_vec(tracks["player"], hf)
        dy = (hp_root.y - prev_hp_y) * xy_scale
        prev_hp_y = hp_root.y

        brake = 1.0 - 0.28 * smoothstep(23.0, 29.0, float(i)) * (1.0 - smoothstep(39.0, 52.0, float(i)))
        dy *= brake

        if idle_entry:
            w_in = smoothstep(0.0, 14.0, float(i))
            w_out = 1.0 - 0.65 * smoothstep(48.0, float(n_frames - 1), float(i))
            dy *= w_in * w_out

        if i > 0:
            cur_y += dy

        # Gentle athletic hip dip into the turf stab so the kicking boot reaches the grass cleanly
        stab_dip = -0.055 * smoothstep(16.0, 27.0, float(i)) * (1.0 - smoothstep(36.0, 52.0, float(i)))
        root_pos = Vector((0.0, cur_y, hp_root.z + stab_dip))

        quats = {}
        for bname in (
            "body", "middle", "neck",
            "left_shoulder", "left_elbow", "right_shoulder", "right_elbow",
            "left_thigh", "left_knee", "left_ankle",
            "right_thigh", "right_knee", "right_ankle",
        ):
            quats[bname] = s_q(tracks[bname], hf)

        # Keep body square to goal (strip highpass twist!) with subtle lean forward on backswing -> lean back on scoop
        b_eul = quats["body"].to_euler("XYZ")
        w_straight = smoothstep(2.0, 12.0, float(i)) * (1.0 - smoothstep(50.0, float(n_frames - 1), float(i)))
        b_eul.z *= (1.0 - 0.82 * w_straight)
        b_eul.y *= (1.0 - 0.75 * w_straight)
        wind_fwd = -0.06 * smoothstep(4.0, 14.0, float(i)) * (1.0 - smoothstep(17.0, 25.0, float(i)))
        lean_back = 0.11 * smoothstep(20.0, 27.0, float(i)) * (1.0 - smoothstep(34.0, 48.0, float(i)))
        b_eul.x += wind_fwd + lean_back
        quats["body"] = b_eul.to_quaternion().normalized()

        m_eul = quats["middle"].to_euler("XYZ")
        m_eul.z *= (1.0 - 0.80 * w_straight)
        m_eul.x *= (1.0 - 0.35 * w_straight)
        quats["middle"] = m_eul.to_quaternion().normalized()

        ls_eul = quats["left_shoulder"].to_euler("XYZ")
        ls_eul.z *= (1.0 - 0.55 * w_straight)
        ls_eul.x *= (1.0 - 0.40 * w_straight)
        quats["left_shoulder"] = ls_eul.to_quaternion().normalized()

        # Ground root on LEFT plant foot FIRST
        gtf_l, _, _ = m2g.compute_gpf_fk(root_pos, quats)
        l_zs = [(gtf_l["left_ankle"] @ Matrix.Translation(pt)).to_translation().z for pt in m2g.BOOT_SOLE_LOCAL]
        if min(l_zs) < 0.0:
            root_pos.z -= min(l_zs)

        base_samples.append({"frame": i, "root": root_pos, "quats": quats})

    # Compute exact touchFrame turf-dig pose via pure sagittal 2D IK so the locked straight boot hits Z = 0.010m!
    gtf_touch_body, _, _ = m2g.compute_gpf_fk(base_samples[touch_f]["root"], base_samples[touch_f]["quats"])
    root_t = base_samples[touch_f]["root"]
    # Target boot toe straight ahead on grass at touchFrame (x=-0.09, y=root_t.y - 0.52, z=0.010)
    # With locked flat-firm ankle (local +18 deg), compute corresponding ankle target height (~0.10m above turf)
    dig_toe_y = root_t.y - 0.52
    dig_ankle_y = dig_toe_y + 0.155
    dig_ankle_z = 0.102
    t_th_q, t_kn_q, t_an_q = solve_sagittal_leg_ik(
        gtf_touch_body["body"], "right", Vector((-0.09, dig_ankle_y, dig_ankle_z)), 18.0
    )
    touch_thigh_deg = math.degrees(t_th_q.to_euler("XYZ").x)
    touch_knee_deg = math.degrees(t_kn_q.to_euler("XYZ").x)
    touch_ankle_deg = 18.0

    # Pass 2: pure 1-axis sagittal leg FK on wind-up & strike (f=0..27) + pure 2D sagittal IK on dead turf stop (f=27..46)!
    out_samples = []
    peak_f = 14.0
    for i in range(n_frames):
        s = base_samples[i]
        root_pos = s["root"].copy()
        quats = {k: v.copy() for k, v in s["quats"].items()}

        gtf_now, _, _ = m2g.compute_gpf_fk(root_pos, quats)
        body_tf = gtf_now["body"]

        # Smoothly blend out to native planted right leg on f=46..58
        w_ctrl = 1.0 - smoothstep(46.0, 58.0, float(i))

        if w_ctrl > 1e-4:
            if i <= int(peak_f):
                # Frames 0..14: CLEAN STRAIGHT BACKSWING (pure X-axis, zero twist, locked straight foot!)
                # Thigh swings back smoothly (+22 -> +36 deg), knee bends deep (+64 -> +108 deg), ankle LOCKED straight (+14 -> +18 deg)!
                t_up = smoothstep(0.0, peak_f, float(i))
                th_deg = 22.0 * (1.0 - t_up) + 36.0 * t_up
                kn_deg = 64.0 * (1.0 - t_up) + 108.0 * t_up
                an_deg = 14.0 * (1.0 - t_up) + 18.0 * t_up
                r_thigh = Quaternion((1.0, 0.0, 0.0), math.radians(th_deg))
                r_knee = Quaternion((1.0, 0.0, 0.0), math.radians(kn_deg))
                r_ankle = Quaternion((1.0, 0.0, 0.0), math.radians(an_deg))
            elif i <= touch_f:
                # Frames 14..27 (130 ms): SNAPPY STRAIGHT DOWNWARD WHIP into turf!
                # Thigh drives through while knee stays tucked above grass, then snaps down into turf at f=27!
                t_w = (float(i) - peak_f) / float(touch_f - peak_f)
                t_th = smoothstep(0.0, 0.88, t_w)                  # thigh drives forward first
                t_kn = smoothstep(0.34, 1.0, t_w)                  # knee stays tucked over grass, snaps at impact!
                th_deg = 36.0 * (1.0 - t_th) + touch_thigh_deg * t_th
                kn_deg = 108.0 * (1.0 - t_kn) + touch_knee_deg * t_kn
                an_deg = 18.0                                      # LOCKED FIRM & STRAIGHT the entire swing!
                r_thigh = Quaternion((1.0, 0.0, 0.0), math.radians(th_deg))
                r_knee = Quaternion((1.0, 0.0, 0.0), math.radians(kn_deg))
                r_ankle = Quaternion((1.0, 0.0, 0.0), math.radians(an_deg))
            else:
                # Frames 27..58: DEAD TURF STOP!
                # Boot digs 4cm into turf (f=27..31) and stays firmly planted on grass (f=31..46) via pure 2D sagittal IK
                # while hips glide smoothly forward over it; ankle stays strictly straight/natural (+18 -> 0 -> -14 deg)!
                if i <= touch_f + 4:
                    t_dig = smoothstep(float(touch_f), float(touch_f + 4), float(i))
                    ay = dig_ankle_y - 0.04 * t_dig
                    az = dig_ankle_z - 0.008 * t_dig
                    an_deg = 18.0 * (1.0 - t_dig) + 6.0 * t_dig
                elif i <= 46:
                    t_gl = smoothstep(float(touch_f + 4), 46.0, float(i))
                    ay = dig_ankle_y - 0.04
                    az = dig_ankle_z - 0.008
                    an_deg = 6.0 * (1.0 - t_gl) - 14.0 * t_gl
                else:
                    t_ex = smoothstep(46.0, 58.0, float(i))
                    ay = (dig_ankle_y - 0.04) - 0.14 * t_ex
                    az = (dig_ankle_z - 0.008) + 0.03 * t_ex
                    an_deg = -14.0 * (1.0 - t_ex)
                r_thigh, r_knee, r_ankle = solve_sagittal_leg_ik(
                    body_tf, "right", Vector((-0.09, ay, az)), an_deg
                )

            # Blend smoothly at entry (f=0..3) and exit (f=46..58)
            w_eff = smoothstep(0.0, 3.0, float(i)) * w_ctrl if i < 4 else w_ctrl
            # At f=0 keep sagittal clean right away so there is zero frame-0 hip jump
            if i == 0:
                w_eff = 0.85
            quats["right_thigh"] = quats["right_thigh"].slerp(r_thigh, w_eff).normalized()
            quats["right_knee"] = quats["right_knee"].slerp(r_knee, w_eff).normalized()
            quats["right_ankle"] = quats["right_ankle"].slerp(r_ankle, w_eff).normalized()

        if out_samples:
            for bname, q in quats.items():
                if out_samples[-1]["quats"][bname].dot(q) < 0.0:
                    q.negate()

        root_pos = ground_sample(root_pos, quats)
        out_samples.append({"frame": i, "root": root_pos, "quats": quats})

    # Measure EXACT toe position at touchFrame after grounding so ball sits dead on the digging toe!
    gtf_final, _, _ = m2g.compute_gpf_fk(out_samples[touch_f]["root"], out_samples[touch_f]["quats"])
    toe_final = (gtf_final["right_ankle"] @ Matrix.Translation(BOOT_TOE_LOCAL)).to_translation()
    touch_pos = Vector((toe_final.x, toe_final.y - 0.03, 0.11))

    v_in = (out_samples[4]["root"] - out_samples[0]["root"]).xy.length / 0.04
    v_out = (out_samples[-1]["root"] - out_samples[-5]["root"]).xy.length / 0.04

    m2g.write_gpf_anim(
        out_path,
        out_samples,
        anim_type="shot",
        touch_frame=touch_f,
        touch_pos=touch_pos,
        is_holdball=False,
        lay_state="",
        key_step=2,
        ball_direction=Vector((0.0, -1.0, 0.0)),
        extra_meta={
            "touchfoot": "right",
            "forcedfoot": "strong",
            "specialvar2": "1",
            "outgoingballdirection_maxdeviation": max_dev,
        },
    )
    print(
        f"[STRAIGHT CHIP] {os.path.basename(out_path):24s} | len={n_frames-1:2d} touch={touch_f:2d} "
        f"toe=({toe_final.x:+.2f},{toe_final.y:+.2f},{toe_final.z:.3f}) tp=({touch_pos.x:+.2f},{touch_pos.y:+.2f},{touch_pos.z:.2f}) "
        f"v_in={v_in:.2f} v_out={v_out:.2f} m/s"
    )
    return out_samples, touch_f, touch_pos


def dump_fk_summary(label, samples, tf, tp):
    print(f"--- FK verify: {label} (touch={tf}, tp=({tp.x:+.2f},{tp.y:+.2f},{tp.z:.2f})) ---")
    for i in range(0, min(len(samples), 40), 2):
        s = samples[i]
        gtf, _, _ = m2g.compute_gpf_fk(s["root"], s["quats"])
        rt = (gtf["right_ankle"] @ Matrix.Translation(BOOT_TOE_LOCAL)).to_translation()
        lt = (gtf["left_ankle"] @ Matrix.Translation(BOOT_TOE_LOCAL)).to_translation()
        rx, ry = s["root"].x, s["root"].y
        mark = " <-- TOUCH" if i == tf else ""
        print(
            f"  f={i:2d} rootY={ry:+.2f} Rtoe_w=({rt.x:+.2f},{rt.y:+.2f},{rt.z:.3f}) "
            f"Rtoe_rel=({rt.x-rx:+.2f},{rt.y-ry:+.2f}) Ltoe_z={lt.z:.3f}{mark}"
        )


def main():
    repo_root = os.path.dirname(SCRIPT_DIR)
    fbx_path = os.path.join(repo_root, "assets", "mixamo_raw", "Chip.fbx")
    hp_path = os.path.join(repo_root, "gpf_data", "media", "animations", "highpass", "walk", "000.anim")
    out_dir = os.path.join(repo_root, "assets", "lab_anims", "mixamo")
    os.makedirs(out_dir, exist_ok=True)

    # Remove legacy names if present so only the clean 6 clips live in assets/lab_anims/mixamo/
    for old_name in ("chip_walk_000.anim", "chip_sprint_000.anim", "chip_walk_045.anim", "chip_idle_000.anim"):
        old_p = os.path.join(out_dir, old_name)
        if os.path.exists(old_p):
            os.remove(old_p)

    # === 1) STRAIGHT CHIPS (specialvar2 = 1) ===
    # GPF velocity buckets: Idle (<1.8), Walk (4.2..6.5, target 5.0), Sprint (>=6.5, target 7.2)
    sw, sw_tf, sw_tp = build_straight_variant(hp_path, os.path.join(out_dir, "chip_straight_walk.anim"), xy_scale=2.25, idle_entry=False, max_dev="0.55")
    build_straight_variant(hp_path, os.path.join(out_dir, "chip_straight_sprint.anim"), xy_scale=3.20, idle_entry=False, max_dev="0.55")
    build_straight_variant(hp_path, os.path.join(out_dir, "chip_straight_idle.anim"), xy_scale=1.10, idle_entry=True, max_dev="0.60")

    # === 2) SIDEWAYS / FLANK CHIPS (specialvar2 = 2, raw Mixamo Chip.fbx) ===
    # Start at raw f=20 (right foot lifting off grass -> FULL 0.32s backswing up to z=0.72m -> turf dig at f=32!)
    arm = m2g.import_source(fbx_path)
    mapping = m2g.resolve_bone_map(arm)
    yaw_fix = m2g.detect_facing_yaw(arm, mapping)
    act = arm.animation_data.action if arm.animation_data else bpy.data.actions[0]
    raw_samples = m2g.sample_action_to_gpf(arm, act, mapping, yaw_fix)
    print(f"[SRC] Chip.fbx -> {len(raw_samples)-1} frames at 100 Hz (yaw_fix={math.degrees(yaw_fix):.1f} deg)")

    mw, mw_tf, mw_tp = build_sideways_variant(raw_samples, os.path.join(out_dir, "chip_side_walk.anim"), 20, 98, xy_scale=1.35, idle_entry=False, max_dev="0.55")
    build_sideways_variant(raw_samples, os.path.join(out_dir, "chip_side_sprint.anim"), 20, 96, xy_scale=1.92, idle_entry=False, max_dev="0.55")
    build_sideways_variant(raw_samples, os.path.join(out_dir, "chip_side_idle.anim"), 20, 94, xy_scale=0.75, idle_entry=True, max_dev="0.60")

    dump_fk_summary("chip_straight_walk", sw, sw_tf, sw_tp)
    dump_fk_summary("chip_side_walk", mw, mw_tf, mw_tp)


if __name__ == "__main__":
    main()
