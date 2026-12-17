"""Install verified Mixamo goalkeeper .anim clips from assets/lab_anims/mixamo/
into GameplayFootball-of_port/data/media/animations/ alongside existing clips.

Metadata & timing adjustments for the real C++ match engine (lab .anim files
stay untouched):
- Dives/blocks: strip <outgoing_special_state> (Mixamo clips end standing
  upright, whereas lay_left/lay_right have no stand-up clip in GPF).
- Trim dead pre-takeoff standing windup frames so touchFrame matches real
  in-box shot flight times (18..48 frames) while keeping v_in in Idle range.
- Add <keeper_priority>1</keeper_priority> so Mixamo clips win overlaps and
  penalty dives ahead of alphabetical 000_*/090_* legacy clips (legacy clips
  still cover point-blank <0.25s reflexes, running saves, and overhead tips).
- Add <ik_up_reach> on diving saves so C++ accounts for live Top-Hand IK reach
  when matching high top-corner ("9") shots.
- Distribution (roll / overhand / drop_kick): add <specialvar1>,
  <touch_maxpowerfactor>, <touch_difficultyfactor>, and
  <outgoingballdirection_maxdeviation>1.0</outgoingballdirection_maxdeviation>.
"""
from __future__ import annotations

import math
import re
import sys
from pathlib import Path

SRC_DIR = Path(r"c:\Users\Egor\Desktop\projects\open_football\assets\lab_anims\mixamo")
TARGET_ANIM_ROOTS = [
    Path(r"c:\Users\Egor\Desktop\projects\open_football\data\media\animations"),
    Path(r"C:\Users\Egor\Desktop\projects\GameplayFootball-of_port\data\media\animations"),
]


def strip_xml_tag(text: str, tag: str) -> str:
    pattern = re.compile(rf"<{tag}>.*?</{tag}>\s*", re.DOTALL)
    return pattern.sub("", text)


def set_xml_tag(text: str, tag: str, value: str) -> str:
    text = strip_xml_tag(text, tag)
    if not text.endswith("\n"):
        text += "\n"
    return text + f"<{tag}>\n\t{value}\n</{tag}>\n"


def _sample_player(pts: list[tuple[int, float, float, float]], frame: float) -> tuple[float, float, float]:
    if frame <= pts[0][0]:
        return pts[0][1], pts[0][2], pts[0][3]
    if frame >= pts[-1][0]:
        return pts[-1][1], pts[-1][2], pts[-1][3]
    for i in range(len(pts) - 1):
        f0, x0, y0, z0 = pts[i]
        f1, x1, y1, z1 = pts[i + 1]
        if f0 <= frame <= f1:
            t = (frame - f0) / max(1e-6, float(f1 - f0))
            return x0 + (x1 - x0) * t, y0 + (y1 - y0) * t, z0 + (z1 - z0) * t
    return pts[-1][1], pts[-1][2], pts[-1][3]


def _slerp_quat(q0: tuple[float, float, float, float], q1: tuple[float, float, float, float], t: float) -> tuple[float, float, float, float]:
    x0, y0, z0, w0 = q0
    x1, y1, z1, w1 = q1
    dot = x0 * x1 + y0 * y1 + z0 * z1 + w0 * w1
    if dot < 0.0:
        x1, y1, z1, w1 = -x1, -y1, -z1, -w1
        dot = -dot
    x = x0 + (x1 - x0) * t
    y = y0 + (y1 - y0) * t
    z = z0 + (z1 - z0) * t
    w = w0 + (w1 - w0) * t
    n = math.sqrt(x * x + y * y + z * z + w * w)
    if n > 1e-8:
        return x / n, y / n, z / n, w / n
    return 0.0, 0.0, 0.0, 1.0


def _sample_quat(pts: list[tuple[int, float, float, float, float]], frame: float) -> tuple[float, float, float, float]:
    if frame <= pts[0][0]:
        return pts[0][1:]
    if frame >= pts[-1][0]:
        return pts[-1][1:]
    for i in range(len(pts) - 1):
        if pts[i][0] <= frame <= pts[i + 1][0]:
            t = (frame - pts[i][0]) / max(1e-6, float(pts[i + 1][0] - pts[i][0]))
            return _slerp_quat(pts[i][1:], pts[i + 1][1:], t)
    return pts[-1][1:]


def trim_start_frames(text: str, trim_f: int) -> str:
    if trim_f <= 0:
        return text
    lines = text.splitlines()
    out_lines: list[str] = []
    shift_x, shift_y = 0.0, 0.0

    # First pass: locate player bone to get exact root XY shift at trim_f.
    for line in lines:
        if line.startswith("player,"):
            toks = line.split(",")[1:]
            pts = [
                (int(toks[i]), float(toks[i + 1]), float(toks[i + 2]), float(toks[i + 3]))
                for i in range(0, len(toks), 4)
            ]
            shift_x, shift_y, _ = _sample_player(pts, float(trim_f))
            break

    in_drop_tag = False
    for line in lines:
        if in_drop_tag:
            in_drop_tag = False
            try:
                df = int(line.strip())
                out_lines.append(f"\t{max(1, df - trim_f)}")
                continue
            except ValueError:
                pass
        if line.strip() == "<drop_frame>":
            in_drop_tag = True
            out_lines.append(line)
            continue

        if line.startswith("player,"):
            toks = line.split(",")[1:]
            pts = [
                (int(toks[i]), float(toks[i + 1]), float(toks[i + 2]), float(toks[i + 3]))
                for i in range(0, len(toks), 4)
            ]
            new_pts: list[tuple[int, float, float, float]] = []
            x0, y0, z0 = _sample_player(pts, float(trim_f))
            new_pts.append((0, 0.0, 0.0, z0))
            for f, x, y, z in pts:
                if f > trim_f:
                    new_pts.append((f - trim_f, x - shift_x, y - shift_y, z))
            out_lines.append("player," + ",".join(f"{f},{x:.6f},{y:.6f},{z:.6f}" for f, x, y, z in new_pts))
        elif line.startswith("extension,football,"):
            toks = line.split(",")
            tf = int(toks[2]) - trim_f
            tx = float(toks[3]) - shift_x
            ty = float(toks[4]) - shift_y
            tz = float(toks[5])
            out_lines.append(f"extension,football,{max(1, tf)},{tx:.6f},{ty:.6f},{tz:.6f}")
        elif "," in line and not line.startswith("<") and not line.startswith("\t"):
            parts = line.split(",")
            bname = parts[0]
            toks = parts[1:]
            if len(toks) >= 5 and len(toks) % 5 == 0:
                pts_q = [
                    (int(toks[i]), float(toks[i + 1]), float(toks[i + 2]), float(toks[i + 3]), float(toks[i + 4]))
                    for i in range(0, len(toks), 5)
                ]
                q0 = _sample_quat(pts_q, float(trim_f))
                new_q = [(0, q0[0], q0[1], q0[2], q0[3])]
                for f, qx, qy, qz, qw in pts_q:
                    if f > trim_f:
                        new_q.append((f - trim_f, qx, qy, qz, qw))
                out_lines.append(
                    bname + "," + ",".join(f"{f},{qx:.6f},{qy:.6f},{qz:.6f},{qw:.6f}" for f, qx, qy, qz, qw in new_q)
                )
            else:
                out_lines.append(line)
        else:
            out_lines.append(line)

    return "\n".join(out_lines) + "\n"


def time_warp_anim(
    text: str,
    pre_speed: float = 1.0,
    post_speed: float = 1.0,
    max_post_frames: int = -1,
    keep_idle_entry: bool = True,
) -> str:
    """Resample clip speed (optionally faster pre/post touch) and optionally trim standing tail.

    Keeps touchFrame exact, scales <drop_frame> proportionally, preserves quaternion hemisphere
    continuity, and caps the first 20ms root step below GPF's 1.8 m/s Idle velocity threshold
    so Animation::GetIncomingVelocity() continues to classify idle clips as e_Velocity_Idle.
    """
    if abs(pre_speed - 1.0) < 1e-4 and abs(post_speed - 1.0) < 1e-4 and max_post_frames < 0 and not keep_idle_entry:
        return text

    lines = text.splitlines()
    src_end = 0
    src_tf = -1
    for line in lines:
        if line.startswith("player,"):
            toks = line.split(",")[1:]
            if len(toks) >= 4:
                src_end = int(toks[-4])
        elif line.startswith("extension,football,"):
            src_tf = int(line.split(",")[2])

    if src_end <= 2:
        return text
    if src_tf <= 0 or src_tf >= src_end:
        src_tf = src_end
    if max_post_frames > 0:
        src_end = min(src_end, max(src_tf + 20, src_tf + max_post_frames))

    out_tf = max(1, int(round(src_tf / max(0.2, pre_speed))))
    src_post = max(0, src_end - src_tf)
    out_post = max(1, int(round(src_post / max(0.2, post_speed)))) if src_post > 0 else 0
    out_end = out_tf + out_post

    # Sample every 2 frames (50 Hz) plus exact 0, out_tf, and out_end.
    out_frames = sorted(set(list(range(0, out_end + 1, 2)) + [0, out_tf, out_end]))

    def map_out_to_src(of: int) -> float:
        if of <= 0:
            return 0.0
        if of <= out_tf:
            return src_tf * (float(of) / float(out_tf))
        if out_post <= 0:
            return float(src_end)
        return src_tf + (src_end - src_tf) * (float(of - out_tf) / float(out_post))

    out_lines: list[str] = []
    in_drop_tag = False
    for line in lines:
        if in_drop_tag:
            in_drop_tag = False
            try:
                src_df = int(line.strip())
                out_df = max(1, min(out_tf - 1, int(round(src_df * (float(out_tf) / max(1.0, float(src_tf)))))))
                out_lines.append(f"\t{out_df}")
                continue
            except ValueError:
                pass
        if line.strip() == "<drop_frame>":
            in_drop_tag = True
            out_lines.append(line)
            continue

        if line.startswith("player,"):
            toks = line.split(",")[1:]
            pts = [
                (int(toks[i]), float(toks[i + 1]), float(toks[i + 2]), float(toks[i + 3]))
                for i in range(0, len(toks), 4)
            ]
            new_pts: list[tuple[int, float, float, float]] = []
            for of in out_frames:
                x, y, z = _sample_player(pts, map_out_to_src(of))
                new_pts.append((of, x, y, z))
            # GPF Animation::GetIncomingVelocity() classifies kf0->kf1 >= 1.8 m/s as Dribble.
            # Keep the initial 20ms step gently under 1.65 m/s so Idle clips stay Idle.
            if keep_idle_entry and len(new_pts) >= 2:
                f0, x0, y0, z0 = new_pts[0]
                f1, x1, y1, z1 = new_pts[1]
                dt = max(1, f1 - f0) * 0.01
                dist01 = math.hypot(x1 - x0, y1 - y0)
                max_d = 1.55 * dt
                if dist01 > max_d and dist01 > 1e-6:
                    s = max_d / dist01
                    new_pts[1] = (f1, x0 + (x1 - x0) * s, y0 + (y1 - y0) * s, z1)
            out_lines.append("player," + ",".join(f"{f},{x:.6f},{y:.6f},{z:.6f}" for f, x, y, z in new_pts))
        elif line.startswith("extension,football,"):
            toks = line.split(",")
            tx = float(toks[3])
            ty = float(toks[4])
            tz = float(toks[5])
            out_lines.append(f"extension,football,{out_tf},{tx:.6f},{ty:.6f},{tz:.6f}")
        elif "," in line and not line.startswith("<") and not line.startswith("\t"):
            parts = line.split(",")
            bname = parts[0]
            toks = parts[1:]
            if len(toks) >= 5 and len(toks) % 5 == 0:
                pts_q = [
                    (int(toks[i]), float(toks[i + 1]), float(toks[i + 2]), float(toks[i + 3]), float(toks[i + 4]))
                    for i in range(0, len(toks), 5)
                ]
                new_q: list[tuple[int, float, float, float, float]] = []
                prev_q = None
                for of in out_frames:
                    qx, qy, qz, qw = _sample_quat(pts_q, map_out_to_src(of))
                    if prev_q is not None:
                        dot = prev_q[0] * qx + prev_q[1] * qy + prev_q[2] * qz + prev_q[3] * qw
                        if dot < 0.0:
                            qx, qy, qz, qw = -qx, -qy, -qz, -qw
                    prev_q = (qx, qy, qz, qw)
                    new_q.append((of, qx, qy, qz, qw))
                out_lines.append(
                    bname + "," + ",".join(f"{f},{qx:.6f},{qy:.6f},{qz:.6f},{qw:.6f}" for f, qx, qy, qz, qw in new_q)
                )
            else:
                out_lines.append(line)
        else:
            out_lines.append(line)

    return "\n".join(out_lines) + "\n"


INSTALL_MAP: list[tuple[str, str, dict]] = [
    # 6 saves / blocks (strip lay_left/lay_right — clips end standing upright).
    # Sped up (1.35x pre-touch, 1.55x stand-up) to match native GPF arcade-athletic tempo (~4.5 m/s peak dive).
    (
        "diving_save_9.anim",
        "deflect/idle/mixamo_diving_save_9.anim",
        {
            "trim": 0, "pre_speed": 1.35, "post_speed": 1.55,
            "strip": ["outgoing_special_state"],
            "set": {"keeper_priority": "1", "ik_up_reach": "0.85"},
        },
    ),
    (
        "diving_save_9.anim",
        "deflect/walk/mixamo_diving_save_9_fast.anim",
        {
            "trim": 20, "pre_speed": 1.35, "post_speed": 1.55,
            "strip": ["outgoing_special_state"],
            "set": {"keeper_priority": "1", "ik_up_reach": "0.85"},
        },
    ),
    (
        "diving_save_2.anim",
        "deflect/idle/mixamo_diving_save_2.anim",
        {
            "trim": 12, "pre_speed": 1.35, "post_speed": 1.55, "max_post": 215,
            "strip": ["outgoing_special_state"],
            "set": {"keeper_priority": "1", "ik_up_reach": "0.60", "no_penalty": "1"},
        },
    ),
    (
        "body_block_far.anim",
        "deflect/idle/mixamo_body_block_far.anim",
        {
            "trim": 28, "pre_speed": 1.35, "post_speed": 1.55,
            "strip": ["outgoing_special_state"],
            "set": {"keeper_priority": "1", "ik_up_reach": "0.35"},
        },
    ),
    (
        "body_block_compact_l.anim",
        "deflect/idle/mixamo_body_block_compact_l.anim",
        {
            "trim": 28, "pre_speed": 1.35, "post_speed": 1.55,
            "strip": ["outgoing_special_state"],
            "set": {"keeper_priority": "1", "ik_up_reach": "0.35"},
        },
    ),
    (
        "body_block_compact_r.anim",
        "deflect/idle/mixamo_body_block_compact_r.anim",
        {
            "trim": 28, "pre_speed": 1.35, "post_speed": 1.55,
            "strip": ["outgoing_special_state"],
            "set": {"keeper_priority": "1", "ik_up_reach": "0.35"},
        },
    ),
    # 5 catches (outgoing_retain_state = right_elbow)
    (
        "catch_scoop.anim",
        "deflect/idle/mixamo_catch_scoop.anim",
        {
            "trim": 20, "pre_speed": 1.35, "post_speed": 1.50, "max_post": 155,
            "set": {"keeper_priority": "1", "ik_up_reach": "0.25", "no_penalty": "1"},
        },
    ),
    (
        "catch_middle.anim",
        "deflect/idle/mixamo_catch_middle.anim",
        {
            "trim": 10, "pre_speed": 1.30, "post_speed": 1.50, "max_post": 135,
            "set": {"keeper_priority": "1", "ik_up_reach": "0.30"},
        },
    ),
    (
        "catch_head.anim",
        "deflect/idle/mixamo_catch_head.anim",
        {
            "trim": 12, "pre_speed": 1.30, "post_speed": 1.45,
            "set": {"keeper_priority": "1", "ik_up_reach": "0.30"},
        },
    ),
    (
        "catch_top_jump.anim",
        "deflect/idle/mixamo_catch_top_jump.anim",
        {
            "trim": 36, "pre_speed": 1.35, "post_speed": 1.50, "max_post": 145,
            "set": {"keeper_priority": "1", "ik_up_reach": "0.30"},
        },
    ),
    (
        "catch_out_jump.anim",
        "deflect/idle/mixamo_catch_out_jump.anim",
        {
            "trim": 32, "pre_speed": 1.42, "post_speed": 1.50,
            "set": {"keeper_priority": "1", "ik_up_reach": "0.35", "no_penalty": "1"},
        },
    ),
    # 3 distribution clips (snappier windup + follow-through so passes feel responsive)
    (
        "gk_pass_roll.anim",
        "pass/idle/special/mixamo_gk_pass_roll.anim",
        {
            "trim": 12, "pre_speed": 1.40, "post_speed": 1.55,
            "set": {
                "specialvar1": "1",
                "touch_maxpowerfactor": "0.45",
                "touch_difficultyfactor": "0.0",
                "outgoingballdirection_maxdeviation": "1.0",
            },
        },
    ),
    (
        "gk_throw_overhand.anim",
        "highpass/idle/special/mixamo_gk_throw_overhand.anim",
        {
            "trim": 15, "pre_speed": 1.45, "post_speed": 1.55,
            "set": {
                "specialvar1": "1",
                "touch_maxpowerfactor": "0.75",
                "touch_difficultyfactor": "0.0",
                "outgoingballdirection_maxdeviation": "1.0",
            },
        },
    ),
    (
        "gk_drop_kick.anim",
        "highpass/idle/special/mixamo_gk_drop_kick.anim",
        {
            "trim": 24, "pre_speed": 1.40, "post_speed": 1.60, "max_post": 115,
            "set": {
                "specialvar1": "2",
                "touch_maxpowerfactor": "1.0",
                "touch_difficultyfactor": "0.0",
                "outgoingballdirection_maxdeviation": "1.0",
            },
        },
    ),
]


def main() -> int:
    roots = [r for r in TARGET_ANIM_ROOTS if r.is_dir()]
    if not roots:
        print("ERROR: no animation target roots found", file=sys.stderr)
        return 1

    installed = 0
    for src_name, dst_rel, ops in INSTALL_MAP:
        src = SRC_DIR / src_name
        if not src.is_file():
            print(f"ERROR: missing source clip {src}", file=sys.stderr)
            return 1
        text = src.read_text(encoding="utf-8")
        trim_f = int(ops.get("trim", 0))
        if trim_f > 0:
            text = trim_start_frames(text, trim_f)
        pre_speed = float(ops.get("pre_speed", 1.0))
        post_speed = float(ops.get("post_speed", pre_speed))
        max_post = int(ops.get("max_post", -1))
        text = time_warp_anim(
            text,
            pre_speed=pre_speed,
            post_speed=post_speed,
            max_post_frames=max_post,
            keep_idle_entry=True,
        )
        for tag in ops.get("strip", []):
            text = strip_xml_tag(text, tag)
        for tag, val in ops.get("set", {}).items():
            text = set_xml_tag(text, tag, val)
        for root in roots:
            dst = root / dst_rel
            dst.parent.mkdir(parents=True, exist_ok=True)
            dst.write_text(text, encoding="utf-8", newline="\n")
        installed += 1
        m = re.search(r"extension,football,(\d+),([-\d.]+),([-\d.]+),([-\d.]+)", text)
        mp = re.search(r"^player,(.+)$", text, re.MULTILINE)
        tot_f = 0
        vin = 0.0
        vout = 0.0
        if mp:
            toks = mp.group(1).split(",")
            pts = [(int(toks[i]), float(toks[i + 1]), float(toks[i + 2]), float(toks[i + 3])) for i in range(0, len(toks), 4)]
            tot_f = pts[-1][0]
            if len(pts) >= 2:
                vin = math.hypot(pts[1][1] - pts[0][1], pts[1][2] - pts[0][2]) / max(1, pts[1][0] - pts[0][0]) * 100.0
                vout = math.hypot(pts[-1][1] - pts[-2][1], pts[-1][2] - pts[-2][2]) / max(1, pts[-1][0] - pts[-2][0]) * 100.0
        md = re.search(r"<drop_frame>\s*(\d+)\s*</drop_frame>", text)
        drop_info = f" drop={md.group(1)}" if md else ""
        tf_info = f"tf={m.group(1):>3s}/{tot_f:3d} pos=({float(m.group(2)):+.2f},{float(m.group(3)):+.2f},{float(m.group(4)):.2f})" if m else f"tot={tot_f}"
        print(f"Installed {src_name:26s} -> {dst_rel:46s} {tf_info}{drop_info} v_in={vin:.2f} v_out={vout:.2f}")

    print(f"Done: {installed} Mixamo keeper animations installed into {len(roots)} data roots:")
    for root in roots:
        print(f"  - {root}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
