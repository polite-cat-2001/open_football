#include "keeper_v2_ik.hpp"

#include <algorithm>
#include <array>
#include <cmath>

#include "base/math/matrix3.hpp"
#include "keeper_v2_brain.hpp"
#include "keeper_v2_motor.hpp"

namespace keeper_v2 {

namespace {

constexpr float kPi = 3.14159265358979323846f;
constexpr float kDegToRad = kPi / 180.0f;

constexpr float kPalmSurfaceOffset = 0.024f;
constexpr float kMinCatchPalmDist = 0.264f;
constexpr float kHoldPalmDist = 0.244f; // snug latex wrap on 0.22 m ball
constexpr float kMinPalmZ = 0.024f;
constexpr float kMinElbowZ = 0.022f;

constexpr float kUpperArmLen = 0.33015f;
constexpr float kForearmPalmLen = 0.35022f;
constexpr float kMaxArmReach = kUpperArmLen + kForearmPalmLen;

constexpr float kTorsoFollow = 0.35f;
constexpr float kMaxTorsoRad = 24.0f * kDegToRad;
constexpr float kMaxShoulderRad = 48.0f * kDegToRad;
constexpr float kMinElbowRad = 4.0f * kDegToRad;
constexpr float kMaxElbowRad = 118.0f * kDegToRad;
constexpr float kMinKneeRad = 4.0f * kDegToRad;
constexpr float kMaxKneeRad = 130.0f * kDegToRad;

inline float ClampF(float v, float lo, float hi) {
  return std::clamp(v, lo, hi);
}

inline float LerpF(float a, float b, float t) {
  return a + (b - a) * t;
}

inline float Dot3(const blunted::Vector3 &a, const blunted::Vector3 &b) {
  return a.coords[0] * b.coords[0] + a.coords[1] * b.coords[1] + a.coords[2] * b.coords[2];
}

inline blunted::Vector3 Cross3(const blunted::Vector3 &a, const blunted::Vector3 &b) {
  return blunted::Vector3(
      a.coords[1] * b.coords[2] - a.coords[2] * b.coords[1],
      a.coords[2] * b.coords[0] - a.coords[0] * b.coords[2],
      a.coords[0] * b.coords[1] - a.coords[1] * b.coords[0]);
}

inline float LenSq3(const blunted::Vector3 &v) {
  return Dot3(v, v);
}

inline blunted::Vector3 NormalizedOr(const blunted::Vector3 &v, const blunted::Vector3 &fallback) {
  const float lsq = LenSq3(v);
  if (lsq <= 1e-10f) return fallback;
  return v * (1.0f / std::sqrt(lsq));
}

inline blunted::Quaternion MakeAxisAngle(const blunted::Vector3 &axis, float angleRad) {
  blunted::Quaternion q;
  q.SetAngleAxis(angleRad, axis);
  q.Normalize();
  return q;
}

inline blunted::Quaternion SafeSlerp(const blunted::Quaternion &qa, const blunted::Quaternion &qb, float t) {
  blunted::Quaternion b = qb;
  if (qa.GetDotProduct(b) < 0.0f) {
    b = -b;
  }
  return qa.GetSlerped(ClampF(t, 0.0f, 1.0f), b).GetNormalized();
}

inline blunted::Quaternion ShortestArc(const blunted::Vector3 &fromDir, const blunted::Vector3 &toDir) {
  const float dot = ClampF(Dot3(fromDir, toDir), -1.0f, 1.0f);
  if (dot > 0.99999f) {
    return blunted::Quaternion(0.0f, 0.0f, 0.0f, 1.0f);
  }
  if (dot < -0.99999f) {
    const blunted::Vector3 ortho = (std::fabs(fromDir.coords[0]) < 0.8f)
                                       ? blunted::Vector3(1.0f, 0.0f, 0.0f)
                                       : blunted::Vector3(0.0f, 1.0f, 0.0f);
    return MakeAxisAngle(NormalizedOr(Cross3(fromDir, ortho), blunted::Vector3(0.0f, 0.0f, 1.0f)), kPi);
  }
  const blunted::Vector3 c = Cross3(fromDir, toDir);
  const float cSq = LenSq3(c);
  if (cSq < 1e-10f) {
    return blunted::Quaternion(0.0f, 0.0f, 0.0f, 1.0f);
  }
  return MakeAxisAngle(c * (1.0f / std::sqrt(cSq)), std::acos(dot));
}

struct FullFK {
  std::array<blunted::Vector3, kBoneCount> pos;
  std::array<blunted::Quaternion, kBoneCount> rot;
  blunted::Vector3 leftPalm;
  blunted::Vector3 rightPalm;
  blunted::Vector3 leftBoot;
  blunted::Vector3 rightBoot;
};

inline blunted::Vector3 PalmLocalOffset(bool isLeft, float zMult) {
  return blunted::Vector3((isLeft ? 0.012f : -0.012f) * zMult, -0.003f * zMult, -0.350f * zMult);
}

FullFK ComputeFullFK(const KeeperPose &pose, float zMult) {
  FullFK fk;
  for (int b = 0; b < kBoneCount; ++b) {
    const int parent = KeeperV2Clips::BoneParent(b);
    if (b == kBonePlayer) {
      blunted::Vector3 p = pose.bones[b].pos;
      p.coords[2] *= zMult;
      fk.pos[b] = p;
      fk.rot[b] = pose.bones[b].rot.GetNormalized();
    } else {
      const blunted::Vector3 localOff = KeeperV2Clips::BoneRestOffset(b) * zMult;
      fk.pos[b] = fk.pos[parent] + (fk.rot[parent] * localOff);
      fk.rot[b] = (fk.rot[parent] * pose.bones[b].rot).GetNormalized();
    }
  }
  fk.leftPalm = fk.pos[kBoneLeftElbow] + (fk.rot[kBoneLeftElbow] * PalmLocalOffset(true, zMult));
  fk.rightPalm = fk.pos[kBoneRightElbow] + (fk.rot[kBoneRightElbow] * PalmLocalOffset(false, zMult));
  const blunted::Vector3 bootOff(0.0f, -0.06f * zMult, -0.06f * zMult);
  fk.leftBoot = fk.pos[kBoneLeftAnkle] + (fk.rot[kBoneLeftAnkle] * bootOff);
  fk.rightBoot = fk.pos[kBoneRightAnkle] + (fk.rot[kBoneRightAnkle] * bootOff);
  return fk;
}

KeeperSkeletonFK ToContactFK(const FullFK &fk, float zMult) {
  KeeperSkeletonFK out;
  out.body = fk.pos[kBoneBody];
  out.middle = fk.pos[kBoneMiddle];
  out.neck = fk.pos[kBoneNeck];
  out.leftShoulder = fk.pos[kBoneLeftShoulder];
  out.rightShoulder = fk.pos[kBoneRightShoulder];
  out.leftElbow = fk.pos[kBoneLeftElbow];
  out.rightElbow = fk.pos[kBoneRightElbow];
  out.leftThigh = fk.pos[kBoneLeftThigh];
  out.rightThigh = fk.pos[kBoneRightThigh];
  out.leftKnee = fk.pos[kBoneLeftKnee];
  out.rightKnee = fk.pos[kBoneRightKnee];
  out.leftPalm = fk.leftPalm;
  out.rightPalm = fk.rightPalm;
  const blunted::Vector3 contactBootOff(0.0f, -0.10f * zMult, -0.07f * zMult);
  out.leftBoot = fk.pos[kBoneLeftAnkle] + (fk.rot[kBoneLeftAnkle] * contactBootOff);
  out.rightBoot = fk.pos[kBoneRightAnkle] + (fk.rot[kBoneRightAnkle] * contactBootOff);
  return out;
}

void ApplyStanceTorsoLook(KeeperPose &pose, const FullFK &fk, const blunted::Vector3 &ballLocal, float weight) {
  if (weight <= 0.01f) return;
  const blunted::Vector3 toBall = ballLocal - fk.pos[kBoneMiddle];
  if (LenSq3(toBall) < 0.25f) return;
  const blunted::Quaternion bodyInv = fk.rot[kBoneBody].GetInverse();
  const blunted::Vector3 dirInBody = NormalizedOr(
      bodyInv * NormalizedOr(toBall, blunted::Vector3(0.0f, -1.0f, 0.0f)),
      blunted::Vector3(0.0f, -1.0f, 0.0f));
  const float rawYaw = std::atan2(dirInBody.coords[0], -dirInBody.coords[1]);
  // Gentle anatomical upper-torso gaze turn (±22° max) so the keeper can watch a wide ball pass
  // without spinning his planted feet on the grass.
  const float twistYaw = ClampF(rawYaw * 0.36f, -22.0f * kDegToRad, 22.0f * kDegToRad) * weight;
  if (std::fabs(twistYaw) > 1e-4f) {
    const blunted::Quaternion qTwist = MakeAxisAngle(blunted::Vector3(0.0f, 0.0f, 1.0f), twistYaw);
    pose.bones[kBoneMiddle].rot = (qTwist * pose.bones[kBoneMiddle].rot.GetNormalized()).GetNormalized();
  }
}

void ApplyHeadLook(KeeperPose &pose, const FullFK &fk, const blunted::Vector3 &ballLocal, float weight) {
  if (weight <= 0.01f) return;
  const blunted::Vector3 toBall = ballLocal - fk.pos[kBoneNeck];
  if (LenSq3(toBall) < 0.09f) return;
  const blunted::Quaternion midInv = fk.rot[kBoneMiddle].GetInverse();
  const blunted::Vector3 dirInMid = NormalizedOr(midInv * NormalizedOr(toBall, blunted::Vector3(0.0f, -1.0f, 0.0f)),
                                                 blunted::Vector3(0.0f, -1.0f, 0.0f));
  const float yawA = ClampF(std::atan2(dirInMid.coords[0], -dirInMid.coords[1]),
                            -44.0f * kDegToRad, 44.0f * kDegToRad);
  const float horiz = std::max(0.05f, std::sqrt(dirInMid.coords[0] * dirInMid.coords[0] +
                                                dirInMid.coords[1] * dirInMid.coords[1]));
  const float pitchA = ClampF(-std::atan2(dirInMid.coords[2], horiz),
                              -30.0f * kDegToRad, 24.0f * kDegToRad);
  const blunted::Quaternion qYaw = MakeAxisAngle(blunted::Vector3(0.0f, 0.0f, 1.0f), yawA);
  const blunted::Quaternion qPitch = MakeAxisAngle(blunted::Vector3(1.0f, 0.0f, 0.0f), pitchA);
  const blunted::Quaternion lookQ = (qYaw * qPitch).GetNormalized();
  pose.bones[kBoneNeck].rot = SafeSlerp(pose.bones[kBoneNeck].rot.GetNormalized(), lookQ, weight);
}

inline blunted::Quaternion QuatFromBasis(const blunted::Vector3 &xAxis,
                                         const blunted::Vector3 &yAxis,
                                         const blunted::Vector3 &zAxis) {
  blunted::Matrix3 m(
      xAxis.coords[0], yAxis.coords[0], zAxis.coords[0],
      xAxis.coords[1], yAxis.coords[1], zAxis.coords[1],
      xAxis.coords[2], yAxis.coords[2], zAxis.coords[2]);
  blunted::Quaternion q;
  q.Set(m);
  q.Normalize();
  return q;
}

blunted::Vector3 ClampTargetInFrontOfChest(const FullFK &fk, const blunted::Vector3 &targetWorld, float zMult) {
  // When the keeper is bent steeply over facing the grass (e.g. catch_scoop), middle's -Y points
  // straight into the turf — smoothly disable chest-plane clamping in that posture so we never
  // push ground-scoop hands off the ball.
  const blunted::Vector3 midFwdWorld = fk.rot[kBoneMiddle] * blunted::Vector3(0.0f, -1.0f, 0.0f);
  const float uprightBlend = ClampF((midFwdWorld.coords[2] + 0.65f) / 0.25f, 0.0f, 1.0f);
  if (uprightBlend <= 1e-4f) return targetWorld;

  const blunted::Quaternion midInv = fk.rot[kBoneMiddle].GetInverse();
  blunted::Vector3 loc = midInv * (targetWorld - fk.pos[kBoneMiddle]);
  // In middle local space: -Y is chest-forward, +Y is behind the back, +Z is up toward head.
  // Keep chest/stomach palm targets strictly in front of the ribcage; relax smoothly above
  // shoulder height (0.44..0.72 m) so overhead tip-over reaches remain unrestricted.
  const float uHigh = ClampF((loc.coords[2] - 0.44f * zMult) / (0.28f * zMult), 0.0f, 1.0f);
  const float maxY = LerpF(-0.18f * zMult, 0.04f * zMult, uHigh);
  if (loc.coords[1] > maxY) {
    loc.coords[1] = LerpF(loc.coords[1], maxY, uprightBlend);
  }
  return fk.pos[kBoneMiddle] + (fk.rot[kBoneMiddle] * loc);
}

void ApplySmoothedReachBoost(KeeperPose &pose, const blunted::Vector3 &desiredBoost,
                             float dt, float zMult, KeeperIkState &ioState) {
  const float safeDt = std::max(0.0f, dt);
  if (safeDt > 1e-5f) {
    const float rate = (LenSq3(desiredBoost) > 1e-6f) ? 20.0f : 11.0f;
    const float alpha = 1.0f - std::exp(-safeDt * rate);
    ioState.smoothReachBoost = ioState.smoothReachBoost + (desiredBoost - ioState.smoothReachBoost) * alpha;
    if (LenSq3(ioState.smoothReachBoost) < 1e-7f) {
      ioState.smoothReachBoost = blunted::Vector3(0.0f, 0.0f, 0.0f);
    }
  }
  if (LenSq3(ioState.smoothReachBoost) > 1e-7f) {
    pose.bones[kBonePlayer].pos.coords[0] += ioState.smoothReachBoost.coords[0];
    pose.bones[kBonePlayer].pos.coords[1] += ioState.smoothReachBoost.coords[1];
    pose.bones[kBonePlayer].pos.coords[2] += ioState.smoothReachBoost.coords[2] / zMult;
  }
}

void FinalizeArmDamping(KeeperPose &pose, float dt, bool armIkActive, KeeperIkState &ioState) {
  static constexpr int kUpperBones[5] = {
      kBoneMiddle, kBoneLeftShoulder, kBoneLeftElbow, kBoneRightShoulder, kBoneRightElbow};
  if (dt <= 1e-5f) {
    // Zero-dt re-solve (e.g. catch-tick wrap): keep previous damping state intact without zero-step freeze
    return;
  }
  const float safeDt = std::max(0.001f, dt);
  if (armIkActive) {
    ioState.armDampCooldown = 0.22f;
  } else if (ioState.armDampCooldown > 0.0f) {
    ioState.armDampCooldown = std::max(0.0f, ioState.armDampCooldown - safeDt);
  }
  const bool dampNow = armIkActive || (ioState.armDampCooldown > 0.0f);
  if (dampNow && ioState.hasPrevArmPose) {
    const float armAlpha = 1.0f - std::exp(-safeDt * 26.0f);
    const float midAlpha = 1.0f - std::exp(-safeDt * 14.0f);
    const float maxArmStepRad = (11.0f * kDegToRad) * (safeDt / 0.01f);
    const float maxMidStepRad = (5.0f * kDegToRad) * (safeDt / 0.01f);
    for (int i = 0; i < 5; ++i) {
      const int b = kUpperBones[i];
      const blunted::Quaternion prevQ = ioState.prevArmLocalRot[i];
      const blunted::Quaternion rawQ = pose.bones[b].rot.GetNormalized();
      const float dot = ClampF(std::fabs(prevQ.GetDotProduct(rawQ)), 0.0f, 1.0f);
      const float ang = 2.0f * std::acos(dot);
      float effAlpha = (i == 0) ? midAlpha : armAlpha;
      const float maxStep = (i == 0) ? maxMidStepRad : maxArmStepRad;
      if (ang > 1e-4f && ang * effAlpha > maxStep) {
        effAlpha = maxStep / ang;
      }
      pose.bones[b].rot = SafeSlerp(prevQ, rawQ, effAlpha);
    }
  }
  for (int i = 0; i < 5; ++i) {
    ioState.prevArmLocalRot[i] = pose.bones[kUpperBones[i]].rot.GetNormalized();
  }
  ioState.hasPrevArmPose = true;
}

void SolveSingleArm(KeeperPose &pose, const FullFK &fk, bool isLeft,
                    const blunted::Vector3 &targetPalm, float weight, float zMult) {
  if (weight <= 1e-4f) return;
  const int shIdx = isLeft ? kBoneLeftShoulder : kBoneRightShoulder;
  const int elIdx = isLeft ? kBoneLeftElbow : kBoneRightElbow;
  const blunted::Vector3 elLocal = KeeperV2Clips::BoneRestOffset(elIdx) * zMult;
  const blunted::Vector3 palmLocal = PalmLocalOffset(isLeft, zMult);

  const blunted::Vector3 shPos = fk.pos[shIdx];
  const blunted::Vector3 elPos = fk.pos[elIdx];
  const blunted::Vector3 palmPos = isLeft ? fk.leftPalm : fk.rightPalm;

  const float l1 = elLocal.GetLength();
  const float l2 = palmLocal.GetLength();
  const blunted::Vector3 toTarget = targetPalm - shPos;
  const float rawDist = toTarget.GetLength();
  if (rawDist < 1e-4f) return;

  const blunted::Vector3 dirT = toTarget * (1.0f / rawDist);
  const float dMax = std::sqrt(l1 * l1 + l2 * l2 + 2.0f * l1 * l2 * std::cos(kMinElbowRad));
  const float dMin = std::sqrt(std::max(0.0025f, l1 * l1 + l2 * l2 + 2.0f * l1 * l2 * std::cos(kMaxElbowRad)));
  const float d = ClampF(rawDist, dMin, dMax);

  const float cosAlpha = ClampF((l1 * l1 + d * d - l2 * l2) / (2.0f * l1 * d), -1.0f, 1.0f);
  const float alpha = std::acos(cosAlpha);

  const blunted::Vector3 animUpper = NormalizedOr(elPos - shPos, blunted::Vector3(0.0f, 0.0f, -1.0f));
  const blunted::Vector3 animFore = NormalizedOr(palmPos - elPos, blunted::Vector3(0.0f, 0.0f, -1.0f));

  // Anatomical torso-anchored elbow pole in upper-torso (`middle`) local space:
  // Keeps BOTH elbows folding parallel along the ribcage (back & down toward hips when reaching
  // chest/stomach/low balls; smoothly shifting forward-down when reaching overhead) regardless of
  // dive roll angle or straight-arm clip noise.
  const blunted::Vector3 dirTInMid = NormalizedOr(
      fk.rot[kBoneMiddle].GetInverse() * dirT, blunted::Vector3(0.0f, -1.0f, 0.0f));
  const float poleY = LerpF(0.62f, -0.10f, ClampF(dirTInMid.coords[2], 0.0f, 1.0f));
  const blunted::Vector3 torsoPoleLocal = NormalizedOr(
      blunted::Vector3(isLeft ? 0.20f : -0.20f, poleY, -0.76f),
      blunted::Vector3(0.0f, 0.62f, -0.78f));
  const blunted::Vector3 torsoPoleWorld = fk.rot[kBoneMiddle] * torsoPoleLocal;
  blunted::Vector3 pole = torsoPoleWorld - dirT * Dot3(torsoPoleWorld, dirT);
  if (LenSq3(pole) < 1e-4f) {
    const blunted::Vector3 backWorld = fk.rot[kBoneMiddle] * blunted::Vector3(0.0f, 1.0f, 0.0f);
    pole = backWorld - dirT * Dot3(backWorld, dirT);
  }
  if (LenSq3(pole) < 1e-4f) {
    pole = blunted::Vector3(0.0f, 1.0f, 0.0f) - dirT * dirT.coords[1];
  }
  if (LenSq3(pole) < 1e-4f) {
    pole = blunted::Vector3(1.0f, 0.0f, 0.0f);
  }
  pole = NormalizedOr(pole, blunted::Vector3(0.0f, 1.0f, 0.0f));

  // Gently blend up to 25% of the clip's elbow plane ONLY when the clip itself has a clear bend
  // that agrees anatomically with the torso pole (prevents outward elbow splaying or random flips).
  const blunted::Vector3 elbowOut = animUpper - animFore;
  if (LenSq3(elbowOut) >= 0.04f) {
    const blunted::Vector3 animPoleRaw = elbowOut - dirT * Dot3(elbowOut, dirT);
    if (LenSq3(animPoleRaw) >= 0.04f) {
      const blunted::Vector3 animPole = NormalizedOr(animPoleRaw, pole);
      if (Dot3(animPole, pole) > 0.25f) {
        pole = NormalizedOr(pole * 0.75f + animPole * 0.25f, pole);
      }
    }
  }

  blunted::Vector3 desiredUpperDir = NormalizedOr(dirT * std::cos(alpha) + pole * std::sin(alpha), dirT);
  blunted::Vector3 desiredElbowPos = shPos + desiredUpperDir * l1;
  // Smooth continuous ramp instead of a binary step so the elbow pole never flips in 1 tick near the turf
  if (desiredElbowPos.coords[2] < kMinElbowZ + 0.12f) {
    const float uFloor = ClampF((kMinElbowZ + 0.12f - desiredElbowPos.coords[2]) / 0.12f, 0.0f, 1.0f);
    const float sFloor = uFloor * uFloor * (3.0f - 2.0f * uFloor) * 0.75f;
    const blunted::Vector3 upPole = blunted::Vector3(0.0f, 0.0f, 1.0f) - dirT * dirT.coords[2];
    if (LenSq3(upPole) > 1e-4f) {
      const blunted::Vector3 upNorm = NormalizedOr(upPole, blunted::Vector3(0.0f, 0.0f, 1.0f));
      pole = NormalizedOr(pole * (1.0f - sFloor) + upNorm * sFloor, upNorm);
      desiredUpperDir = NormalizedOr(dirT * std::cos(alpha) + pole * std::sin(alpha), dirT);
      desiredElbowPos = shPos + desiredUpperDir * l1;
    }
  }
  // Step 3a: Construct exact singularity-free orthonormal shoulder frame where:
  //   -Z = desiredUpperDir, +X = Cross(dirT, pole) (ALWAYS unit length even at straight arm!)
  // Move smoothly along the single shortest geodesic from clip shoulder to targetShWorld so
  // shoulder axial twist NEVER hits a +-180 deg ShortestArc flip.
  const blunted::Vector3 xAxis = NormalizedOr(Cross3(dirT, pole), blunted::Vector3(1.0f, 0.0f, 0.0f));
  const blunted::Vector3 zAxis = -desiredUpperDir;
  const blunted::Vector3 yAxis = NormalizedOr(Cross3(zAxis, xAxis), blunted::Vector3(0.0f, 1.0f, 0.0f));
  const blunted::Quaternion targetShWorld = QuatFromBasis(xAxis, yAxis, zAxis);

  const float shDot = ClampF(std::fabs(fk.rot[shIdx].GetDotProduct(targetShWorld)), 0.0f, 1.0f);
  const float fullShAng = 2.0f * std::acos(shDot);
  const float maxGeoRad = 68.0f * kDegToRad;
  const float shFrac = (fullShAng > 1e-4f) ? (std::min(fullShAng, maxGeoRad) / fullShAng) * weight : 0.0f;
  const blunted::Quaternion shRotWorld = SafeSlerp(fk.rot[shIdx], targetShWorld, shFrac);
  pose.bones[shIdx].rot = (fk.rot[kBoneMiddle].GetInverse() * shRotWorld).GetNormalized();

  // Step 3b: Exact Law-of-Cosines 1-DOF anatomical elbow hinge:
  // 100% monotonic in reach distance d — ZERO atan2 +-180 deg branch cuts, ZERO sideways bend!
  const float cosBeta = ClampF((d * d - l1 * l1 - l2 * l2) / (2.0f * l1 * l2), -1.0f, 1.0f);
  const float clampedHinge = ClampF(std::acos(cosBeta), kMinElbowRad, kMaxElbowRad);
  const blunted::Quaternion hingeQ = MakeAxisAngle(blunted::Vector3(1.0f, 0.0f, 0.0f), -clampedHinge);
  pose.bones[elIdx].rot = SafeSlerp(pose.bones[elIdx].rot.GetNormalized(), hingeQ, weight);
}

void SwingShoulderUpForPoint(KeeperPose &pose, const FullFK &fk, bool isLeft,
                             const blunted::Vector3 &pointWorld, float minZ, float weight = 1.0f) {
  if (pointWorld.coords[2] >= minZ || weight <= 1e-4f) return;
  const int shIdx = isLeft ? kBoneLeftShoulder : kBoneRightShoulder;
  const blunted::Vector3 v = pointWorld - fk.pos[shIdx];
  const float r = v.GetLength();
  if (r < 0.08f) return;

  const float dzTarget = ClampF(minZ - fk.pos[shIdx].coords[2], -r * 0.95f, r * 0.95f);
  const float hLen = std::sqrt(v.coords[0] * v.coords[0] + v.coords[1] * v.coords[1]);
  if (hLen < 0.06f) return;

  const float newH = std::sqrt(std::max(0.0f, r * r - dzTarget * dzTarget));
  const blunted::Vector3 vDes(v.coords[0] * (newH / hLen), v.coords[1] * (newH / hLen), dzTarget);
  const blunted::Quaternion swingQ = ShortestArc(
      NormalizedOr(v, blunted::Vector3(0.0f, 0.0f, -1.0f)),
      NormalizedOr(vDes, blunted::Vector3(0.0f, 0.0f, -1.0f)));
  blunted::radian ang = 0.0f;
  blunted::Vector3 axis(0.0f, 0.0f, 1.0f);
  swingQ.GetAngleAxis(ang, axis);
  if (ang > kPi) {
    ang = 2.0f * kPi - ang;
    axis = -axis;
  }
  const float applied = ClampF(std::fabs(ang), 0.0f, 38.0f * kDegToRad) * ClampF(weight, 0.0f, 1.0f);
  if (applied <= 1e-4f || LenSq3(axis) < 0.5f) return;

  const blunted::Quaternion rotWorld = MakeAxisAngle(NormalizedOr(axis, blunted::Vector3(0.0f, 0.0f, 1.0f)), applied);
  const blunted::Quaternion newShWorld = (rotWorld * fk.rot[shIdx]).GetNormalized();
  pose.bones[shIdx].rot = (fk.rot[kBoneMiddle].GetInverse() * newShWorld).GetNormalized();
}

void EnforceArmGroundFloor(KeeperPose &pose, float zMult) {
  for (int s = 0; s < 2; ++s) {
    const bool isLeft = (s == 0);
    const int shIdx = isLeft ? kBoneLeftShoulder : kBoneRightShoulder;
    const int elIdx = isLeft ? kBoneLeftElbow : kBoneRightElbow;
    FullFK fk = ComputeFullFK(pose, zMult);
    const blunted::Vector3 elbow = fk.pos[elIdx];
    if (elbow.coords[2] < kMinElbowZ) {
      SwingShoulderUpForPoint(pose, fk, isLeft, elbow, kMinElbowZ, 1.0f);
      fk = ComputeFullFK(pose, zMult);
    }
    blunted::Vector3 palm = isLeft ? fk.leftPalm : fk.rightPalm;
    if (palm.coords[2] < kMinPalmZ) {
      const blunted::Vector3 v = palm - fk.pos[shIdx];
      const float hLen = std::sqrt(v.coords[0] * v.coords[0] + v.coords[1] * v.coords[1]);
      const float swingW = ClampF((hLen - 0.07f) / 0.12f, 0.0f, 1.0f);
      if (swingW > 0.01f) {
        SwingShoulderUpForPoint(pose, fk, isLeft, palm, kMinPalmZ, swingW);
        fk = ComputeFullFK(pose, zMult);
        palm = isLeft ? fk.leftPalm : fk.rightPalm;
      }
      if (palm.coords[2] < kMinPalmZ) {
        const float deficit = kMinPalmZ - palm.coords[2];
        const float extraBend = ClampF(std::acos(ClampF(1.0f - deficit / (0.35f * zMult), -1.0f, 1.0f)),
                                       0.0f, 22.0f * kDegToRad);
        const blunted::Quaternion bendQ = MakeAxisAngle(blunted::Vector3(1.0f, 0.0f, 0.0f), -extraBend);
        pose.bones[elIdx].rot = (pose.bones[elIdx].rot * bendQ).GetNormalized();
      }
    }
  }
}

void ApplyLiveGripExact(KeeperPose &pose, float targetDist, float weight, float zMult) {
  if (weight <= 1e-4f) return;
  const FullFK fk = ComputeFullFK(pose, zMult);
  const float curDist = (fk.leftPalm - fk.rightPalm).GetLength();
  if (std::fabs(curDist - targetDist) < 0.004f) return;
  // Use the real 3D shoulder axis so side-lying dives (where shoulders stack vertically) never
  // degenerate to a random horizontal direction!
  const blunted::Vector3 shAxis3D = fk.pos[kBoneLeftShoulder] - fk.pos[kBoneRightShoulder];
  const blunted::Vector3 sepDir = NormalizedOr(shAxis3D, blunted::Vector3(1.0f, 0.0f, 0.0f));
  const blunted::Vector3 mid = (fk.leftPalm + fk.rightPalm) * 0.5f;
  const float halfSpan = targetDist * 0.5f;
  SolveSingleArm(pose, fk, true, mid + sepDir * halfSpan, weight, zMult);
  SolveSingleArm(pose, ComputeFullFK(pose, zMult), false, mid - sepDir * halfSpan, weight, zMult);
}

void ApplyLiveGripSpread(KeeperPose &pose, float rampWeight, float zMult) {
  if (rampWeight <= 1e-4f) return;
  const FullFK fk = ComputeFullFK(pose, zMult);
  const float curDist = (fk.leftPalm - fk.rightPalm).GetLength();
  const float minDist = kMinCatchPalmDist;
  if (curDist >= minDist + 0.055f) return;
  const float uClose = ClampF((minDist + 0.055f - curDist) / 0.055f, 0.0f, 1.0f);
  const float closeFade = uClose * uClose * (3.0f - 2.0f * uClose);
  const blunted::Vector3 shAxis3D = fk.pos[kBoneLeftShoulder] - fk.pos[kBoneRightShoulder];
  const blunted::Vector3 sepDir = NormalizedOr(shAxis3D, blunted::Vector3(1.0f, 0.0f, 0.0f));
  const blunted::Vector3 mid = (fk.leftPalm + fk.rightPalm) * 0.5f;
  const float halfSpan = std::max(curDist * 0.5f, minDist * 0.5f);
  const float effW = rampWeight * closeFade;
  SolveSingleArm(pose, fk, true, mid + sepDir * halfSpan, effW, zMult);
  SolveSingleArm(pose, ComputeFullFK(pose, zMult), false, mid - sepDir * halfSpan, effW, zMult);
}

void SolveSingleLeg(KeeperPose &pose, const FullFK &fk, bool isLeft,
                    const blunted::Vector3 &targetBall, float weight, float zMult) {
  if (weight <= 1e-4f) return;
  const int thIdx = isLeft ? kBoneLeftThigh : kBoneRightThigh;
  const int knIdx = isLeft ? kBoneLeftKnee : kBoneRightKnee;
  const int anIdx = isLeft ? kBoneLeftAnkle : kBoneRightAnkle;
  const blunted::Vector3 knLocal = KeeperV2Clips::BoneRestOffset(knIdx) * zMult;
  const blunted::Vector3 anLocal = KeeperV2Clips::BoneRestOffset(anIdx) * zMult;

  const blunted::Vector3 thPos = fk.pos[thIdx];
  const blunted::Vector3 knPos = fk.pos[knIdx];
  const blunted::Vector3 anPos = fk.pos[anIdx];

  const blunted::Vector3 toBall = targetBall - thPos;
  const float ballDist = toBall.GetLength();
  if (ballDist < 0.12f) return;
  blunted::Vector3 targetAnkle = targetBall - toBall * ((kBallRadius + 0.055f) / ballDist);
  targetAnkle.coords[2] = std::max(0.08f, targetAnkle.coords[2]);

  const float l1 = knLocal.GetLength();
  const float l2 = anLocal.GetLength();
  const blunted::Vector3 toTarget = targetAnkle - thPos;
  const float rawDist = toTarget.GetLength();
  if (rawDist < 1e-4f) return;

  const blunted::Vector3 dirT = toTarget * (1.0f / rawDist);
  const float dMax = std::sqrt(l1 * l1 + l2 * l2 + 2.0f * l1 * l2 * std::cos(kMinKneeRad));
  const float dMin = std::sqrt(std::max(0.01f, l1 * l1 + l2 * l2 + 2.0f * l1 * l2 * std::cos(kMaxKneeRad)));
  const float d = ClampF(rawDist, dMin, dMax);

  const float cosAlpha = ClampF((l1 * l1 + d * d - l2 * l2) / (2.0f * l1 * d), -1.0f, 1.0f);
  const float alpha = std::acos(cosAlpha);

  const blunted::Vector3 animUpper = NormalizedOr(knPos - thPos, blunted::Vector3(0.0f, 0.0f, -1.0f));
  const blunted::Vector3 animLower = NormalizedOr(anPos - knPos, blunted::Vector3(0.0f, 0.0f, -1.0f));
  const blunted::Vector3 kneeOut = animUpper - animLower;
  blunted::Vector3 pole = kneeOut - dirT * Dot3(kneeOut, dirT);
  if (LenSq3(kneeOut) < 0.02f || LenSq3(pole) < 1e-4f) {
    const blunted::Vector3 natPole = fk.rot[thIdx] * blunted::Vector3(0.0f, -1.0f, 0.0f);
    pole = natPole - dirT * Dot3(natPole, dirT);
  }
  if (LenSq3(pole) < 1e-4f) {
    pole = blunted::Vector3(0.0f, 0.0f, 1.0f) - dirT * dirT.coords[2];
  }
  if (LenSq3(pole) < 1e-4f) {
    pole = blunted::Vector3(1.0f, 0.0f, 0.0f);
  }
  pole = NormalizedOr(pole, blunted::Vector3(0.0f, -1.0f, 0.0f));

  blunted::Vector3 desiredUpper = NormalizedOr(dirT * std::cos(alpha) + pole * std::sin(alpha), dirT);
  blunted::Vector3 desiredKn = thPos + desiredUpper * l1;
  if (desiredKn.coords[2] < 0.06f) {
    const blunted::Vector3 upPole = blunted::Vector3(0.0f, 0.0f, 1.0f) - dirT * dirT.coords[2];
    if (LenSq3(upPole) > 1e-4f) {
      const blunted::Vector3 upNorm = NormalizedOr(upPole, blunted::Vector3(0.0f, 0.0f, 1.0f));
      pole = NormalizedOr(pole * 0.25f + upNorm * 0.75f, upNorm);
      desiredUpper = NormalizedOr(dirT * std::cos(alpha) + pole * std::sin(alpha), dirT);
      desiredKn = thPos + desiredUpper * l1;
    }
  }
  const blunted::Vector3 desiredLower = NormalizedOr(thPos + dirT * d - desiredKn, dirT);

  const blunted::Quaternion thDelta = ShortestArc(animUpper, desiredUpper);
  blunted::radian thAngle = 0.0f;
  blunted::Vector3 thAxis(0.0f, 0.0f, 1.0f);
  thDelta.GetAngleAxis(thAngle, thAxis);
  if (thAngle > kPi) {
    thAngle = 2.0f * kPi - thAngle;
    thAxis = -thAxis;
  }
  const float appliedTh = std::min(std::fabs(thAngle), 68.0f * kDegToRad) * weight;
  blunted::Quaternion thRotWorld = fk.rot[thIdx];
  if (appliedTh > 1e-4f && LenSq3(thAxis) > 0.5f) {
    thRotWorld = (MakeAxisAngle(NormalizedOr(thAxis, blunted::Vector3(0.0f, 0.0f, 1.0f)), appliedTh) * thRotWorld)
                     .GetNormalized();
  }

  const blunted::Vector3 bendNormalRaw = Cross3(desiredUpper, desiredLower);
  if (LenSq3(bendNormalRaw) > 1e-4f) {
    const blunted::Vector3 bendNormal = NormalizedOr(bendNormalRaw, blunted::Vector3(1.0f, 0.0f, 0.0f));
    const blunted::Vector3 curX = thRotWorld * blunted::Vector3(1.0f, 0.0f, 0.0f);
    const blunted::Vector3 projCur = curX - desiredUpper * Dot3(curX, desiredUpper);
    const blunted::Vector3 projDes = bendNormal - desiredUpper * Dot3(bendNormal, desiredUpper);
    if (LenSq3(projCur) > 1e-4f && LenSq3(projDes) > 1e-4f) {
      const blunted::Quaternion twQ = ShortestArc(
          NormalizedOr(projCur, blunted::Vector3(1.0f, 0.0f, 0.0f)),
          NormalizedOr(projDes, blunted::Vector3(1.0f, 0.0f, 0.0f)));
      blunted::radian twAng = 0.0f;
      blunted::Vector3 twAxis(0.0f, 0.0f, 1.0f);
      twQ.GetAngleAxis(twAng, twAxis);
      if (twAng > kPi) {
        twAng = 2.0f * kPi - twAng;
        twAxis = -twAxis;
      }
      const float appliedTw = ClampF(std::fabs(twAng), 0.0f, 40.0f * kDegToRad) * weight;
      if (appliedTw > 1e-4f && LenSq3(twAxis) > 0.5f) {
        thRotWorld = (MakeAxisAngle(NormalizedOr(twAxis, blunted::Vector3(0.0f, 0.0f, 1.0f)), appliedTw) * thRotWorld)
                         .GetNormalized();
      }
    }
  }

  pose.bones[thIdx].rot = (fk.rot[kBoneBody].GetInverse() * thRotWorld).GetNormalized();

  const blunted::Vector3 newKnPos = thPos + (thRotWorld * knLocal);
  const blunted::Vector3 toTargetKn = targetAnkle - newKnPos;
  if (LenSq3(toTargetKn) > 1e-5f) {
    const blunted::Vector3 targetInTh =
        NormalizedOr(thRotWorld.GetInverse() * NormalizedOr(toTargetKn, blunted::Vector3(0.0f, 0.0f, -1.0f)),
                     blunted::Vector3(0.0f, 0.0f, -1.0f));
    const float hinge = ClampF(std::atan2(targetInTh.coords[1], -targetInTh.coords[2]), kMinKneeRad, kMaxKneeRad);
    const blunted::Quaternion hingeQ = MakeAxisAngle(blunted::Vector3(1.0f, 0.0f, 0.0f), hinge);
    pose.bones[knIdx].rot = SafeSlerp(pose.bones[knIdx].rot.GetNormalized(), hingeQ, weight);
  }
}

float TemporalBell(float tToImpact, float leadSec, float trailSec, bool isCatch) {
  // tToImpact > 0 means before impact; tToImpact < 0 means after impact
  if (tToImpact > 0.0f) {
    if (tToImpact >= leadSec || leadSec <= 1e-4f) return 0.0f;
    const float u = 1.0f - (tToImpact / leadSec);
    return 0.5f - 0.5f * std::cos(kPi * u);
  }
  const float afterSec = -tToImpact;
  const float effTrail = isCatch ? (trailSec * 2.0f) : trailSec;
  if (afterSec >= effTrail || effTrail <= 1e-4f) return 0.0f;
  const float u = 1.0f - (afterSec / effTrail);
  return 0.5f - 0.5f * std::cos(kPi * u);
}

} // namespace

void KeeperV2Ik::NotifyCatch(const KeeperPose &worldPoseLocal,
                             const blunted::Vector3 &caughtPalmMidLocal,
                             float zMultiplier,
                             KeeperIkState &ioState) {
  const float zMult = std::max(0.5f, zMultiplier);
  const FullFK fk = ComputeFullFK(worldPoseLocal, zMult);
  // Store catch anchor in upright root-yaw space (kBonePlayer) so rapid torso pitch changes during
  // catch_scoop / dive recovery don't swing the latched catch point down into the ground.
  const blunted::Quaternion rootInv = fk.rot[kBonePlayer].GetInverse();
  ioState.catchOffsetInBody = rootInv * (caughtPalmMidLocal - fk.pos[kBonePlayer]);
  ioState.catchBlendActive = true;
  ioState.catchBlendT = 0.0f;
  ioState.catchBlendDur = 0.24f;
  ioState.deflectLatchActive = false;
  ioState.deflectFinished = false;
}

void KeeperV2Ik::NotifyDeflect(const KeeperIkSolveResult &lastIk, KeeperIkState &ioState) {
  ioState.catchBlendActive = false;
  ioState.deflectFinished = false;
  if (lastIk.armWeight > 0.05f) {
    ioState.deflectLatchActive = true;
    ioState.deflectLatchT = 0.0f;
    ioState.deflectLatchDur = 0.16f;
    ioState.deflectTargetLocal = lastIk.targetBallLocal;
    ioState.deflectTargetL = lastIk.targetLeftPalm;
    ioState.deflectTargetR = lastIk.targetRightPalm;
    ioState.deflectHasExactPalms = lastIk.hasExactPalmTargets;
    ioState.deflectStartW = lastIk.armWeight;
    ioState.deflectLeftW = (lastIk.armWeight > 1e-4f) ? ClampF(lastIk.leftArmWeight / lastIk.armWeight, 0.0f, 1.0f) : 1.0f;
    ioState.deflectRightW = (lastIk.armWeight > 1e-4f) ? ClampF(lastIk.rightArmWeight / lastIk.armWeight, 0.0f, 1.0f) : 1.0f;
  } else {
    ioState.deflectLatchActive = false;
    ioState.deflectFinished = true;
  }
}

KeeperIkSolveResult KeeperV2Ik::Solve(KeeperPose &worldPoseLocal,
                                      const KeeperV2Motor &motor,
                                      const blunted::Vector3 &ballLocal,
                                      const blunted::Vector3 &ballVelLocal,
                                      bool ballHeld,
                                      float zMultiplier,
                                      float dt,
                                      KeeperIkState &ioState) {
  const float zMult = std::max(0.5f, zMultiplier);
  KeeperIkSolveResult out;
  FullFK fk = ComputeFullFK(worldPoseLocal, zMult);

  // 1) Head gaze tracking (smooth state weight, zero snap on LANDING_SKID/RECOVER -> SET_STANCE)
  const bool isRelaxedIdle = (motor.activeClipId == "idle_relaxed");
  float headTargetW = isRelaxedIdle ? 0.65f : 0.85f;
  if (motor.state == MotorState::LANDING_SKID) {
    headTargetW = 0.35f;
  } else if (motor.state == MotorState::RECOVER) {
    headTargetW = 0.25f;
  }
  const float headAlpha = 1.0f - std::exp(-std::max(0.001f, dt) * 8.0f);
  ioState.headWeight = LerpF(ioState.headWeight, headTargetW, headAlpha);
  if (motor.state == MotorState::SET_STANCE && !ballHeld && !isRelaxedIdle) {
    ApplyStanceTorsoLook(worldPoseLocal, fk, ballLocal, ioState.headWeight);
    fk = ComputeFullFK(worldPoseLocal, zMult);
  }
  ApplyHeadLook(worldPoseLocal, fk, ballLocal, ioState.headWeight);
  fk = ComputeFullFK(worldPoseLocal, zMult);

  const bool isSaving = (motor.state == MotorState::PUSH_OFF ||
                         motor.state == MotorState::AIRBORNE ||
                         motor.state == MotorState::LANDING_SKID);
  const Archetype arch = motor.plan.valid ? motor.plan.archetype : Archetype::NONE;
  const bool isCatch = motor.plan.valid && motor.plan.wantCatch;
  const bool forceTwo = motor.plan.valid && motor.plan.forceTwoHands;
  const bool wrongPenGuess = motor.plan.valid && motor.plan.isPenalty &&
                             motor.plan.penaltyZone >= 0 && !motor.plan.penaltyGuessedRight;
  const blunted::Vector3 planTarget = motor.plan.valid
                                          ? (wrongPenGuess ? motor.plan.commitTarget : motor.plan.interceptPos)
                                          : ballLocal;
  blunted::Vector3 targetBall = (arch == Archetype::RUSH_SMOTHER) ? ballLocal : planTarget;
  float tToImpact = motor.GetTimeToImpact();

  // 2) Live mid-flight micro-correction with temporal target smoothing (prevents low-shot bounce
  //    jitter and stops targetBall from snapping back to stale planTarget right before contact)
  if (isSaving && !ballHeld) {
    bool liveUpdated = false;
    if (!wrongPenGuess && arch != Archetype::RUSH_SMOTHER && ballVelLocal.coords[1] > 1.5f) {
      const float dtLive = (planTarget.coords[1] - ballLocal.coords[1]) / ballVelLocal.coords[1];
      if (dtLive >= -0.04f && dtLive <= 0.32f) {
        const float dtC = ClampF(dtLive, 0.0f, 0.30f);
        blunted::Vector3 livePt = ballLocal + ballVelLocal * dtC;
        if (ballLocal.coords[2] > kBallRadius + 0.02f || ballVelLocal.coords[2] > 0.05f) {
          livePt.coords[2] -= 0.5f * kGravity * dtC * dtC;
        }
        livePt.coords[2] = std::max(kBallRadius, livePt.coords[2]);
        if ((livePt - planTarget).GetLength() <= 0.65f) {
          targetBall = livePt;
          liveUpdated = true;
          if (std::fabs(dtLive) <= 0.22f) {
            tToImpact = dtLive;
          }
        }
      } else if (dtLive < -0.04f && ioState.hasSmoothTarget) {
        // Ball has already passed planTarget.y — hold the last live target instead of jerking back
        targetBall = ioState.smoothTargetBall;
        liveUpdated = true;
      }
    }
    if (!ioState.hasSmoothTarget) {
      ioState.smoothTargetBall = targetBall;
      ioState.hasSmoothTarget = true;
    } else {
      const float tgtAlpha = 1.0f - std::exp(-std::max(0.001f, dt) * (liveUpdated ? 26.0f : 18.0f));
      ioState.smoothTargetBall = ioState.smoothTargetBall + (targetBall - ioState.smoothTargetBall) * tgtAlpha;
    }
    targetBall = ioState.smoothTargetBall;
  } else {
    ioState.hasSmoothTarget = false;
    ioState.hasPrimarySide = false;
    ioState.smoothLeftW = 0.0f;
    ioState.smoothRightW = 0.0f;
  }

  out.isCatch = isCatch;
  out.targetBallLocal = targetBall;

  // 3) Distribution / Two-Hand Hold / 3-Zone Analytical 2-Bone Arm IK
  if (motor.state == MotorState::DISTRIBUTE) {
    ioState.catchBlendActive = false;
    ioState.deflectLatchActive = false;
    ApplySmoothedReachBoost(worldPoseLocal, blunted::Vector3(0.0f, 0.0f, 0.0f), dt, zMult, ioState);
    fk = ComputeFullFK(worldPoseLocal, zMult);
    const bool preRelease = ballHeld && !motor.distributeReleased &&
                            (motor.IsDistributeWindup() || motor.activeClipId == "idle_ball" ||
                             motor.activeClipId == "run_fwd" || motor.activeClipId == "sprint_fwd");
    if (preRelease) {
      const float pd = (fk.leftPalm - fk.rightPalm).GetLength();
      const float uTwo = ClampF((kHoldPalmDist + 0.16f - pd) / 0.10f, 0.0f, 1.0f);
      const float wTwo = uTwo * uTwo * (3.0f - 2.0f * uTwo);
      if (wTwo > 0.01f) {
        ApplyLiveGripExact(worldPoseLocal, kHoldPalmDist, wTwo, zMult);
      }
    }
    EnforceArmGroundFloor(worldPoseLocal, zMult);
    FinalizeArmDamping(worldPoseLocal, dt, preRelease, ioState);
    fk = ComputeFullFK(worldPoseLocal, zMult);
    out.fk = ToContactFK(fk, zMult);
    out.armWeight = preRelease ? 1.0f : 0.0f;
    out.leftArmWeight = out.armWeight;
    out.rightArmWeight = out.armWeight;
    return out;
  }

  if (ballHeld) {
    ioState.deflectLatchActive = false;
    ApplySmoothedReachBoost(worldPoseLocal, blunted::Vector3(0.0f, 0.0f, 0.0f), dt, zMult, ioState);
    fk = ComputeFullFK(worldPoseLocal, zMult);
    // Smooth post-catch cushion: blend both palms from the exact catch point into the clip's
    // natural cradle over 240 ms so arms & ball never teleport on tick T+1!
    bool catchBlendApplied = false;
    if (ioState.catchBlendActive) {
      ioState.catchBlendT += std::max(0.0f, dt);
      const float u = ClampF(ioState.catchBlendT / std::max(0.04f, ioState.catchBlendDur), 0.0f, 1.0f);
      const float s = u * u * (3.0f - 2.0f * u);
      const float blendFromCatch = 1.0f - s;
      if (blendFromCatch > 0.01f) {
        const blunted::Vector3 latchedWorld = fk.pos[kBonePlayer] + (fk.rot[kBonePlayer] * ioState.catchOffsetInBody);
        const blunted::Vector3 clipMid = (fk.leftPalm + fk.rightPalm) * 0.5f;
        blunted::Vector3 targetMid = clipMid + (latchedWorld - clipMid) * blendFromCatch;
        targetMid.coords[2] = std::max(kBallRadius, targetMid.coords[2]);
        const blunted::Vector3 shAxis = NormalizedOr(
            fk.pos[kBoneLeftShoulder] - fk.pos[kBoneRightShoulder],
            blunted::Vector3(1.0f, 0.0f, 0.0f));
        const float halfSpan = kHoldPalmDist * 0.5f;
        SolveSingleArm(worldPoseLocal, fk, true, targetMid + shAxis * halfSpan, blendFromCatch, zMult);
        fk = ComputeFullFK(worldPoseLocal, zMult);
        SolveSingleArm(worldPoseLocal, fk, false, targetMid - shAxis * halfSpan, blendFromCatch, zMult);
        fk = ComputeFullFK(worldPoseLocal, zMult);
        catchBlendApplied = true;
      } else {
        ioState.catchBlendActive = false;
      }
    }
    // Skip redundant ApplyLiveGripExact while catchBlend already spaced both palms to kHoldPalmDist
    if (!catchBlendApplied) {
      const float pd = (fk.leftPalm - fk.rightPalm).GetLength();
      const float uTwo = ClampF((kHoldPalmDist + 0.16f - pd) / 0.10f, 0.0f, 1.0f);
      const float wTwo = uTwo * uTwo * (3.0f - 2.0f * uTwo);
      if (wTwo > 0.01f) {
        ApplyLiveGripExact(worldPoseLocal, kHoldPalmDist, wTwo, zMult);
      }
    }
    EnforceArmGroundFloor(worldPoseLocal, zMult);
    FinalizeArmDamping(worldPoseLocal, dt, true, ioState);
    fk = ComputeFullFK(worldPoseLocal, zMult);
    out.fk = ToContactFK(fk, zMult);
    out.armWeight = 1.0f;
    out.leftArmWeight = 1.0f;
    out.rightArmWeight = 1.0f;
    out.isCatch = true;
    return out;
  }
  ioState.catchBlendActive = false;

  if (isSaving && arch != Archetype::REFLEX_FOOT_BLOCK && arch != Archetype::STAND_WATCH && arch != Archetype::NONE) {
    // Post-deflection follow-through: smoothly decay arms from the real deflection point after
    // contact instead of snapping back to stale planTarget when ballVel.y flips negative.
    if (ioState.deflectLatchActive) {
      ApplySmoothedReachBoost(worldPoseLocal, blunted::Vector3(0.0f, 0.0f, 0.0f), dt, zMult, ioState);
      fk = ComputeFullFK(worldPoseLocal, zMult);
      ioState.deflectLatchT += std::max(0.0f, dt);
      const float u = ClampF(ioState.deflectLatchT / std::max(0.04f, ioState.deflectLatchDur), 0.0f, 1.0f);
      const float decay = 1.0f - (u * u * (3.0f - 2.0f * u));
      const float wDec = ioState.deflectStartW * decay;
      if (wDec > 0.015f) {
        const blunted::Vector3 safeBall(ioState.deflectTargetLocal.coords[0],
                                        ioState.deflectTargetLocal.coords[1],
                                        std::max(kBallRadius, ioState.deflectTargetLocal.coords[2]));
        blunted::Vector3 targetL = ioState.deflectTargetL;
        blunted::Vector3 targetR = ioState.deflectTargetR;
        if (!ioState.deflectHasExactPalms) {
          const blunted::Vector3 shL = fk.pos[kBoneLeftShoulder];
          const blunted::Vector3 shR = fk.pos[kBoneRightShoulder];
          const blunted::Vector3 surfL = NormalizedOr(shL - safeBall, blunted::Vector3(0.0f, 1.0f, 0.0f));
          const blunted::Vector3 surfR = NormalizedOr(shR - safeBall, blunted::Vector3(0.0f, 1.0f, 0.0f));
          const float off = kBallRadius + kPalmSurfaceOffset;
          targetL = ClampTargetInFrontOfChest(fk, safeBall + surfL * off, zMult);
          targetR = ClampTargetInFrontOfChest(fk, safeBall + surfR * off, zMult);
        }
        if (ioState.deflectLeftW > 0.04f) {
          SolveSingleArm(worldPoseLocal, fk, true, targetL, wDec * ioState.deflectLeftW, zMult);
          fk = ComputeFullFK(worldPoseLocal, zMult);
        }
        if (ioState.deflectRightW > 0.04f) {
          SolveSingleArm(worldPoseLocal, fk, false, targetR, wDec * ioState.deflectRightW, zMult);
          fk = ComputeFullFK(worldPoseLocal, zMult);
        }
        out.armWeight = wDec;
        out.leftArmWeight = wDec * ioState.deflectLeftW;
        out.rightArmWeight = wDec * ioState.deflectRightW;
        out.targetBallLocal = safeBall;
      } else {
        ioState.deflectLatchActive = false;
        ioState.deflectFinished = true;
      }
      EnforceArmGroundFloor(worldPoseLocal, zMult);
      FinalizeArmDamping(worldPoseLocal, dt, ioState.deflectLatchActive, ioState);
      fk = ComputeFullFK(worldPoseLocal, zMult);
      out.fk = ToContactFK(fk, zMult);
      return out;
    }
    if (ioState.deflectFinished) {
      ApplySmoothedReachBoost(worldPoseLocal, blunted::Vector3(0.0f, 0.0f, 0.0f), dt, zMult, ioState);
      EnforceArmGroundFloor(worldPoseLocal, zMult);
      FinalizeArmDamping(worldPoseLocal, dt, false, ioState);
      fk = ComputeFullFK(worldPoseLocal, zMult);
      out.fk = ToContactFK(fk, zMult);
      return out;
    }
    const blunted::Vector3 shL = fk.pos[kBoneLeftShoulder];
    const blunted::Vector3 shR = fk.pos[kBoneRightShoulder];
    const blunted::Vector3 plL = fk.leftPalm;
    const blunted::Vector3 plR = fk.rightPalm;
    const float shD = std::min((shL - targetBall).GetLength(), (shR - targetBall).GetLength());
    const float plD = std::min((plL - targetBall).GetLength(), (plR - targetBall).GetLength());
    const bool isWideIk = (arch == Archetype::POWER_DIVE_HIGH || arch == Archetype::POWER_DIVE_MID ||
                           arch == Archetype::POWER_DIVE_LOW || arch == Archetype::COLLAPSE_SAVE ||
                           arch == Archetype::PARRY_CLOSE || arch == Archetype::SET_CATCH_LOW ||
                           arch == Archetype::SET_CATCH_MID || arch == Archetype::SET_CATCH_HEAD ||
                           arch == Archetype::SET_CATCH_TOP || arch == Archetype::TIP_OVER ||
                           arch == Archetype::CROSS_CLAIM || arch == Archetype::RUSH_SMOTHER);
    const float shMax = ((arch == Archetype::TIP_OVER || arch == Archetype::POWER_DIVE_HIGH)
                             ? 1.50f
                             : (isWideIk ? 1.36f : 1.02f)) * zMult;
    const float plMax = ((arch == Archetype::TIP_OVER || arch == Archetype::POWER_DIVE_HIGH)
                             ? 1.35f
                             : (isWideIk ? 1.22f : 0.92f)) * zMult;
    const float gSh = ClampF((shMax - shD) / (0.36f * zMult), 0.0f, 1.0f);
    const float gPl = ClampF((plMax - plD) / (0.36f * zMult), 0.0f, 1.0f);
    const float reachGate = std::max(gSh * 0.95f, gPl);

    // Prevent non-catch parries from wrenching arms backward behind the ribs when a ball has
    // already slipped behind the chest plane below shoulder height.
    float chestFrontGate = 1.0f;
    if (!isCatch) {
      const blunted::Vector3 ballInMid = fk.rot[kBoneMiddle].GetInverse() * (targetBall - fk.pos[kBoneMiddle]);
      if (ballInMid.coords[2] <= 0.46f * zMult && ballInMid.coords[1] > -0.14f * zMult) {
        chestFrontGate = ClampF((-0.02f * zMult - ballInMid.coords[1]) / (0.12f * zMult), 0.0f, 1.0f);
      }
    }

    const float timeBell = TemporalBell(tToImpact, 0.22f, 0.14f, isCatch);
    const float w = timeBell * reachGate * chestFrontGate;

    if (w > 1e-4f) {
      blunted::Vector3 safeBall(targetBall.coords[0], targetBall.coords[1], std::max(kBallRadius, targetBall.coords[2]));
      // Only shift low/mid body-catch targets slightly forward for chest clearance — NEVER pull
      // overhead jump-catch targets (SET_CATCH_TOP / CROSS_CLAIM / z > 1.75 m) 16 cm forward away
      // from a steep 45-deg descending lob!
      const bool isOverheadCatch = (arch == Archetype::SET_CATCH_TOP ||
                                    arch == Archetype::CROSS_CLAIM ||
                                    safeBall.coords[2] > 1.75f);
      if (forceTwo && !isOverheadCatch) {
        safeBall.coords[1] -= 0.16f;
      }

      // 3-zone arm selection with hysteresis on primary arm so arms never flip-flop mid-dive
      float rawLeftW = 0.0f;
      float rawRightW = 0.0f;
      bool primaryIsLeft = ioState.prevPrimaryLeft;
      if (forceTwo || isCatch) {
        rawLeftW = 1.0f;
        rawRightW = 1.0f;
      } else {
        const float dShL = std::max(0.0f, (safeBall - shL).GetLength() - kBallRadius);
        const float dShR = std::max(0.0f, (safeBall - shR).GetLength() - kBallRadius);
        const float dPlL = (safeBall - plL).GetLength();
        const float dPlR = (safeBall - plR).GetLength();
        const float midShZ = 0.5f * (shL.coords[2] + shR.coords[2]);
        const float shTilt = std::fabs(shL.coords[2] - shR.coords[2]);
        const bool isHighDive = (safeBall.coords[2] >= 1.15f && shTilt > 0.12f && safeBall.coords[2] > midShZ + 0.14f);
        bool usedTopHand = false;
        if (isHighDive) {
          const bool topIsLeft = (shL.coords[2] > shR.coords[2]);
          const float topD = topIsLeft ? dShL : dShR;
          const float botD = topIsLeft ? dShR : dShL;
          if (topD <= botD + 0.32f) {
            primaryIsLeft = topIsLeft;
            usedTopHand = true;
          } else {
            primaryIsLeft = !topIsLeft;
          }
        } else {
          const float scoreL = dShL * 0.75f + dPlL * 0.25f;
          const float scoreR = dShR * 0.75f + dPlR * 0.25f;
          if (!ioState.hasPrimarySide) {
            primaryIsLeft = (scoreL <= scoreR);
          } else if (ioState.prevPrimaryLeft) {
            if (scoreR + 0.06f < scoreL) primaryIsLeft = false;
          } else {
            if (scoreL + 0.06f < scoreR) primaryIsLeft = true;
          }
        }
        ioState.hasPrimarySide = true;
        ioState.prevPrimaryLeft = primaryIsLeft;

        const float maxReachScaled = kMaxArmReach * zMult;
        const float dPrim = primaryIsLeft ? dShL : dShR;
        const float dSec = primaryIsLeft ? dShR : dShL;
        const float upperShZ = std::max(shL.coords[2], shR.coords[2]);
        const float highPenalty = usedTopHand ? ClampF((safeBall.coords[2] - upperShZ) * 0.45f, 0.0f, 0.22f) : 0.0f;
        const float effDSec = dSec + highPenalty;
        const bool rawPalmClose = ((plL - plR).GetLength() <= 0.45f * zMult);
        const float zone1Lim = usedTopHand ? (maxReachScaled - 0.04f)
                                           : (maxReachScaled + (rawPalmClose ? 0.10f : 0.05f));
        const float zone2Lim = usedTopHand ? (maxReachScaled + 0.14f) : (zone1Lim + 0.18f);
        const bool extremeTopStretch = usedTopHand && (dPrim >= maxReachScaled * 0.95f);

        float secW = 0.0f;
        if (!extremeTopStretch && effDSec <= zone1Lim) {
          secW = 1.0f;
        } else if (!extremeTopStretch && effDSec <= zone2Lim) {
          const float u = (effDSec - zone1Lim) / std::max(0.01f, zone2Lim - zone1Lim);
          secW = (1.0f - u) * (1.0f - u) * 0.65f;
        }
        if (primaryIsLeft) {
          rawLeftW = 1.0f;
          rawRightW = (secW > 0.04f) ? secW : 0.0f;
        } else {
          rawRightW = 1.0f;
          rawLeftW = (secW > 0.04f) ? secW : 0.0f;
        }
      }

      // Smooth per-arm activation weights so arms fold in/out in one fluid motion
      const float wAlpha = 1.0f - std::exp(-std::max(0.001f, dt) * 22.0f);
      ioState.smoothLeftW = LerpF(ioState.smoothLeftW, rawLeftW, wAlpha);
      ioState.smoothRightW = LerpF(ioState.smoothRightW, rawRightW, wAlpha);
      const float leftW = ioState.smoothLeftW;
      const float rightW = ioState.smoothRightW;

      // Compute per-arm surface target points with a continuous two-hand blend (no binary jump at 0.95)
      const blunted::Vector3 shMid = (shL + shR) * 0.5f;
      const blunted::Vector3 bodyDir = NormalizedOr(shMid - safeBall, blunted::Vector3(0.0f, 1.0f, 0.0f));
      const blunted::Vector3 shAxis = NormalizedOr(shL - shR, blunted::Vector3(1.0f, 0.0f, 0.0f));
      const float twoHandBlend = ClampF((std::min(leftW, rightW) - 0.55f) / 0.40f, 0.0f, 1.0f);

      const blunted::Vector3 surfL = NormalizedOr(shL - safeBall, blunted::Vector3(0.0f, 1.0f, 0.0f));
      const blunted::Vector3 surfR = NormalizedOr(shR - safeBall, blunted::Vector3(0.0f, 1.0f, 0.0f));
      const float offL = kBallRadius + kPalmSurfaceOffset + (primaryIsLeft ? 0.0f : 0.032f);
      const float offR = kBallRadius + kPalmSurfaceOffset + (primaryIsLeft ? 0.032f : 0.0f);
      const blunted::Vector3 singleL = safeBall + surfL * offL;
      const blunted::Vector3 singleR = safeBall + surfR * offR;

      blunted::Vector3 pairL = singleL;
      blunted::Vector3 pairR = singleR;
      if (isCatch) {
        const float spread = kBallRadius + kPalmSurfaceOffset;
        pairL = safeBall + shAxis * spread;
        pairR = safeBall - shAxis * spread;
      } else {
        // Scale backOff down to 0 when the ball is already close to the chest plane so we never
        // shove both palms inside the ribcage on low chest/stomach dives!
        const blunted::Vector3 sbInMid = fk.rot[kBoneMiddle].GetInverse() * (safeBall - fk.pos[kBoneMiddle]);
        const float chestFrontDist = std::max(0.0f, -sbInMid.coords[1]);
        const float backOffScale = ClampF((chestFrontDist - 0.24f * zMult) / (0.24f * zMult), 0.0f, 1.0f);
        const float spread = kBallRadius * 0.85f;
        const blunted::Vector3 backOff = bodyDir * ((kBallRadius + kPalmSurfaceOffset) * backOffScale);
        pairL = safeBall + backOff + shAxis * spread;
        pairR = safeBall + backOff - shAxis * spread;
      }

      blunted::Vector3 targetL = singleL + (pairL - singleL) * twoHandBlend;
      blunted::Vector3 targetR = singleR + (pairR - singleR) * twoHandBlend;
      targetL.coords[2] = std::max(kMinPalmZ, targetL.coords[2]);
      targetR.coords[2] = std::max(kMinPalmZ, targetR.coords[2]);
      targetL = ClampTargetInFrontOfChest(fk, targetL, zMult);
      targetR = ClampTargetInFrontOfChest(fk, targetR, zMult);
      targetL.coords[2] = std::max(kMinPalmZ, targetL.coords[2]);
      targetR.coords[2] = std::max(kMinPalmZ, targetR.coords[2]);

      // Step 1: Subtle athletic body reach boost (0..12 cm, mirrors keeper_arm_ik.gd:391-408)
      // smoothly filtered so post-catch / post-deflect exit never snaps root pos in 1 tick!
      blunted::Vector3 desiredBoost(0.0f, 0.0f, 0.0f);
      {
        const bool useLeftBoost = (leftW >= rightW);
        const blunted::Vector3 &primSh = useLeftBoost ? shL : shR;
        const blunted::Vector3 &primTgt = useLeftBoost ? targetL : targetR;
        const blunted::Vector3 toPrim = primTgt - primSh;
        const float primDist = toPrim.GetLength();
        const float maxReachScaled = kMaxArmReach * zMult;
        if (primDist > maxReachScaled + 0.01f && primDist > 1e-4f) {
          const float excessMag = primDist - maxReachScaled;
          const float boostMag = std::min(excessMag, 0.12f * zMult) * w;
          blunted::Vector3 boost = toPrim * (boostMag / primDist);
          if (boost.coords[2] < 0.0f) {
            const float minSoleZ = std::min(fk.leftBoot.coords[2], fk.rightBoot.coords[2]);
            const float bodyZ = fk.pos[kBoneBody].coords[2];
            if (minSoleZ <= 0.06f && bodyZ > 0.62f * zMult) {
              boost.coords[2] = 0.0f;
            } else {
              boost.coords[2] = std::max(boost.coords[2], -std::max(0.0f, minSoleZ));
            }
          }
          desiredBoost = boost;
        }
      }
      ApplySmoothedReachBoost(worldPoseLocal, desiredBoost, dt, zMult, ioState);
      fk = ComputeFullFK(worldPoseLocal, zMult);

      // Subtle torso (`middle`) follow toward weighted reach center
      const float wSum = leftW + rightW;
      if (wSum > 1e-4f) {
        const blunted::Vector3 rawCenter = (plL * leftW + plR * rightW) * (1.0f / wSum);
        const blunted::Vector3 desCenter = (targetL * leftW + targetR * rightW) * (1.0f / wSum);
        const blunted::Vector3 vFrom = rawCenter - fk.pos[kBoneMiddle];
        const blunted::Vector3 vTo = desCenter - fk.pos[kBoneMiddle];
        if (vFrom.GetLength() > 0.15f && vTo.GetLength() > 0.15f) {
          const blunted::Quaternion worldDelta = ShortestArc(
              NormalizedOr(vFrom, blunted::Vector3(0.0f, -1.0f, 0.0f)),
              NormalizedOr(vTo, blunted::Vector3(0.0f, -1.0f, 0.0f)));
          blunted::radian angle = 0.0f;
          blunted::Vector3 axis(0.0f, 0.0f, 1.0f);
          worldDelta.GetAngleAxis(angle, axis);
          if (angle > kPi) {
            angle = 2.0f * kPi - angle;
            axis = -axis;
          }
          const float clampedAngle = std::min(std::fabs(angle) * kTorsoFollow * w, kMaxTorsoRad);
          if (clampedAngle > 1e-4f && LenSq3(axis) > 0.5f) {
            const blunted::Quaternion worldRot = MakeAxisAngle(NormalizedOr(axis, blunted::Vector3(0.0f, 0.0f, 1.0f)), clampedAngle);
            const blunted::Quaternion newMidWorld = (worldRot * fk.rot[kBoneMiddle]).GetNormalized();
            worldPoseLocal.bones[kBoneMiddle].rot = (fk.rot[kBoneBody].GetInverse() * newMidWorld).GetNormalized();
            fk = ComputeFullFK(worldPoseLocal, zMult);
          }
        }
      }

      // Analytical 2-bone arm IK for each active arm
      if (leftW > 0.04f) {
        SolveSingleArm(worldPoseLocal, fk, true, targetL, w * leftW, zMult);
        fk = ComputeFullFK(worldPoseLocal, zMult);
      }
      if (rightW > 0.04f) {
        SolveSingleArm(worldPoseLocal, fk, false, targetR, w * rightW, zMult);
        fk = ComputeFullFK(worldPoseLocal, zMult);
      }

      out.armWeight = w;
      out.leftArmWeight = w * leftW;
      out.rightArmWeight = w * rightW;
      out.targetLeftPalm = targetL;
      out.targetRightPalm = targetR;
      out.hasExactPalmTargets = true;
    } else {
      ApplySmoothedReachBoost(worldPoseLocal, blunted::Vector3(0.0f, 0.0f, 0.0f), dt, zMult, ioState);
      fk = ComputeFullFK(worldPoseLocal, zMult);
    }

    if (isCatch && tToImpact <= 0.0f && tToImpact >= -0.06f && w < 0.85f) {
      ApplyLiveGripSpread(worldPoseLocal, 1.0f, zMult);
    }
    EnforceArmGroundFloor(worldPoseLocal, zMult);
    FinalizeArmDamping(worldPoseLocal, dt, out.armWeight > 0.01f, ioState);
    fk = ComputeFullFK(worldPoseLocal, zMult);
  } else {
    ioState.deflectLatchActive = false;
    ioState.deflectFinished = false;
    ApplySmoothedReachBoost(worldPoseLocal, blunted::Vector3(0.0f, 0.0f, 0.0f), dt, zMult, ioState);
    EnforceArmGroundFloor(worldPoseLocal, zMult);
    FinalizeArmDamping(worldPoseLocal, dt, false, ioState);
    fk = ComputeFullFK(worldPoseLocal, zMult);
  }

  // 4) Trailing-leg & Standing Reflex Foot Save 2-Bone IK
  if (isSaving && !ballHeld) {
    blunted::Vector3 footTarget = motor.plan.valid ? motor.plan.interceptPos : ballLocal;
    float footT = tToImpact;
    if (ballVelLocal.coords[1] > 1.5f) {
      const float dtF = (motor.pos.coords[1] - ballLocal.coords[1]) / ballVelLocal.coords[1];
      if (dtF >= -0.04f && dtF <= 0.30f) {
        const float dtFc = ClampF(dtF, 0.0f, 0.28f);
        blunted::Vector3 liveF = ballLocal + ballVelLocal * dtFc;
        if (ballLocal.coords[2] > kBallRadius + 0.02f || ballVelLocal.coords[2] > 0.05f) {
          liveF.coords[2] -= 0.5f * kGravity * dtFc * dtFc;
        }
        liveF.coords[2] = std::max(kBallRadius, liveF.coords[2]);
        footTarget = liveF;
        footT = dtF;
      }
    }
    const bool tryFoot = (arch == Archetype::REFLEX_FOOT_BLOCK) ||
                         ((wrongPenGuess || out.armWeight < 0.28f) && footTarget.coords[2] <= 1.25f);
    if (tryFoot && footT >= -0.22f && footT <= 0.14f) {
      // Smooth temporal bell: 140 ms lead-in, 50 ms hold, 170 ms return
      float tw = 0.0f;
      const float dtF = -footT; // negative before impact, positive after
      if (dtF < 0.0f) {
        const float u = ClampF((dtF + 0.14f) / 0.14f, 0.0f, 1.0f);
        tw = u * u * (3.0f - 2.0f * u);
      } else if (dtF <= 0.05f) {
        tw = 1.0f;
      } else {
        const float u = ClampF(1.0f - (dtF - 0.05f) / 0.17f, 0.0f, 1.0f);
        tw = u * u * (3.0f - 2.0f * u);
      }

      if (tw > 0.01f) {
        const blunted::Vector3 safeFoot(footTarget.coords[0], footTarget.coords[1],
                                        std::max(kBallRadius, footTarget.coords[2]));
        int bestSide = -1;
        float bestDist = 999.0f;
        float bestGate = 0.0f;
        for (int s = 0; s < 2; ++s) {
          const bool isLeft = (s == 0);
          const blunted::Vector3 thPos = fk.pos[isLeft ? kBoneLeftThigh : kBoneRightThigh];
          const blunted::Vector3 bootPos = isLeft ? fk.leftBoot : fk.rightBoot;
          const float hipD = (safeFoot - thPos).GetLength();
          const float bootD = (safeFoot - bootPos).GetLength();
          if (hipD <= 1.18f * zMult && bootD <= 0.92f * zMult && bootD < bestDist) {
            const float gBoot = ClampF((0.92f * zMult - bootD) / (0.28f * zMult), 0.0f, 1.0f);
            const float gHip = ClampF((1.18f * zMult - hipD) / (0.22f * zMult), 0.0f, 1.0f);
            bestDist = bootD;
            bestSide = s;
            bestGate = gBoot * gHip;
          }
        }
        const float fw = tw * bestGate;
        if (bestSide >= 0 && fw > 0.02f) {
          SolveSingleLeg(worldPoseLocal, fk, bestSide == 0, safeFoot, fw, zMult);
          fk = ComputeFullFK(worldPoseLocal, zMult);
          out.footActive = true;
        }
      }
    }
  }

  out.fk = ToContactFK(fk, zMult);
  return out;
}

} // namespace keeper_v2
