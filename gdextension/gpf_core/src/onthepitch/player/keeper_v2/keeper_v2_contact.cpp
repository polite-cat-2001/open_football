#include "keeper_v2_contact.hpp"

#include <algorithm>
#include <array>
#include <cmath>

#include "keeper_v2_brain.hpp"
#include "keeper_v2_motor.hpp"

namespace keeper_v2 {

namespace {

inline float ClampF(float v, float lo, float hi) {
  return std::clamp(v, lo, hi);
}

inline float LerpF(float a, float b, float t) {
  return a + (b - a) * t;
}

inline float Dot3(const blunted::Vector3 &a, const blunted::Vector3 &b) {
  return a.coords[0] * b.coords[0] + a.coords[1] * b.coords[1] + a.coords[2] * b.coords[2];
}

inline float SegPointDist(const blunted::Vector3 &a, const blunted::Vector3 &b, const blunted::Vector3 &pt) {
  const blunted::Vector3 ab = b - a;
  const float lsq = Dot3(ab, ab);
  const float u = (lsq > 1e-8f) ? ClampF(Dot3(pt - a, ab) / lsq, 0.0f, 1.0f) : 0.0f;
  return (pt - (a + ab * u)).GetLength();
}

inline float SegSegDist(const blunted::Vector3 &p1, const blunted::Vector3 &q1,
                        const blunted::Vector3 &p2, const blunted::Vector3 &q2) {
  const blunted::Vector3 d1 = q1 - p1;
  const blunted::Vector3 d2 = q2 - p2;
  const blunted::Vector3 r = p1 - p2;
  const float a = Dot3(d1, d1);
  const float e = Dot3(d2, d2);
  const float f = Dot3(d2, r);
  float s = 0.0f;
  float t = 0.0f;
  if (a <= 1e-8f && e <= 1e-8f) {
    return r.GetLength();
  }
  if (a <= 1e-8f) {
    t = ClampF(f / e, 0.0f, 1.0f);
  } else {
    const float c = Dot3(d1, r);
    if (e <= 1e-8f) {
      s = ClampF(-c / a, 0.0f, 1.0f);
    } else {
      const float b = Dot3(d1, d2);
      const float denom = a * e - b * b;
      if (denom > 1e-8f) {
        s = ClampF((b * f - c * e) / denom, 0.0f, 1.0f);
      }
      t = (b * s + f) / e;
      if (t < 0.0f) {
        t = 0.0f;
        s = ClampF(-c / a, 0.0f, 1.0f);
      } else if (t > 1.0f) {
        t = 1.0f;
        s = ClampF((b - c) / a, 0.0f, 1.0f);
      }
    }
  }
  return ((p1 + d1 * s) - (p2 + d2 * t)).GetLength();
}

inline blunted::Vector3 NormalizedOr(const blunted::Vector3 &v, const blunted::Vector3 &fallback) {
  const float l = v.GetLength();
  if (l <= 1e-5f) return fallback;
  return v * (1.0f / l);
}

} // namespace

KeeperSkeletonFK KeeperV2Contact::ComputeSkeletonFK(const KeeperPose &worldPose, float zMultiplier) {
  std::array<blunted::Vector3, kBoneCount> worldPos;
  std::array<blunted::Quaternion, kBoneCount> worldRot;

  for (int b = 0; b < kBoneCount; ++b) {
    const int parent = KeeperV2Clips::BoneParent(b);
    blunted::Vector3 localP = worldPose.bones[b].pos;
    if (b == kBonePlayer) {
      localP.coords[2] *= zMultiplier;
      worldPos[b] = localP;
      worldRot[b] = worldPose.bones[b].rot.GetNormalized();
    } else {
      localP = KeeperV2Clips::BoneRestOffset(b) * zMultiplier;
      worldPos[b] = worldPos[parent] + (worldRot[parent] * localP);
      worldRot[b] = (worldRot[parent] * worldPose.bones[b].rot).GetNormalized();
    }
  }

  KeeperSkeletonFK fk;
  fk.body = worldPos[kBoneBody];
  fk.middle = worldPos[kBoneMiddle];
  fk.neck = worldPos[kBoneNeck];
  fk.leftShoulder = worldPos[kBoneLeftShoulder];
  fk.rightShoulder = worldPos[kBoneRightShoulder];
  fk.leftElbow = worldPos[kBoneLeftElbow];
  fk.rightElbow = worldPos[kBoneRightElbow];
  fk.leftThigh = worldPos[kBoneLeftThigh];
  fk.rightThigh = worldPos[kBoneRightThigh];
  fk.leftKnee = worldPos[kBoneLeftKnee];
  fk.rightKnee = worldPos[kBoneRightKnee];

  // Exact forearm->palm (+-0.012, -0.003, -0.350) matching GpfHands latex palm center & KeeperArmIk,
  // and ankle->boot (0, -0.10, -0.07) offsets matching keeper_v2_ik.gd.
  const blunted::Vector3 leftPalmOff(0.012f * zMultiplier, -0.003f * zMultiplier, -0.350f * zMultiplier);
  const blunted::Vector3 rightPalmOff(-0.012f * zMultiplier, -0.003f * zMultiplier, -0.350f * zMultiplier);
  const blunted::Vector3 bootOff(0.0f, -0.10f * zMultiplier, -0.07f * zMultiplier);
  fk.leftPalm = fk.leftElbow + (worldRot[kBoneLeftElbow] * leftPalmOff);
  fk.rightPalm = fk.rightElbow + (worldRot[kBoneRightElbow] * rightPalmOff);
  fk.leftBoot = worldPos[kBoneLeftAnkle] + (worldRot[kBoneLeftAnkle] * bootOff);
  fk.rightBoot = worldPos[kBoneRightAnkle] + (worldRot[kBoneRightAnkle] * bootOff);
  return fk;
}

void KeeperV2Contact::ApplyAnatomicalIkReach(KeeperSkeletonFK &fk,
                                            const KeeperV2Motor &motor,
                                            const blunted::Vector3 &ballLocal,
                                            const blunted::Vector3 &ballVelLocal,
                                            bool ballHeld,
                                            float zMultiplier) {
  if (ballHeld || !motor.plan.valid) return;
  const bool isSaving = (motor.state == MotorState::PUSH_OFF ||
                         motor.state == MotorState::AIRBORNE ||
                         motor.state == MotorState::LANDING_SKID);
  if (!isSaving) return;

  const Archetype arch = motor.plan.archetype;
  if (arch == Archetype::NONE || arch == Archetype::STAND_WATCH) return;

  const bool wrongPenGuess = motor.plan.isPenalty && motor.plan.penaltyZone >= 0 && !motor.plan.penaltyGuessedRight;
  const blunted::Vector3 planTarget = wrongPenGuess ? motor.plan.commitTarget : motor.plan.interceptPos;
  blunted::Vector3 targetBall = (arch == Archetype::RUSH_SMOTHER) ? ballLocal : planTarget;
  float tToImpact = motor.GetTimeToImpact();

  // Live mid-flight micro-correction (<= 0.65m of committed plan, strictly disabled on wrong penalty guess)
  if (!wrongPenGuess && arch != Archetype::RUSH_SMOTHER && ballVelLocal.coords[1] > 1.5f) {
    const float yPlane = planTarget.coords[1];
    const float dtLive = (yPlane - ballLocal.coords[1]) / ballVelLocal.coords[1];
    if (dtLive >= -0.04f && dtLive <= 0.32f) {
      const float dtC = ClampF(dtLive, 0.0f, 0.30f);
      blunted::Vector3 livePt = ballLocal + ballVelLocal * dtC;
      if (ballLocal.coords[2] > kBallRadius + 0.02f || ballVelLocal.coords[2] > 0.05f) {
        livePt.coords[2] -= 0.5f * kGravity * dtC * dtC;
      }
      livePt.coords[2] = std::max(kBallRadius, livePt.coords[2]);
      if ((livePt - planTarget).GetLength() <= 0.65f) {
        targetBall = livePt;
        if (std::fabs(dtLive) <= 0.22f) {
          tToImpact = dtLive;
        }
      }
    }
  }

  // Smooth temporal bell centered on tToImpact == 0 (-0.18s .. +0.24s)
  float armTimeW = 0.0f;
  if (tToImpact >= -0.18f && tToImpact <= 0.24f) {
    if (std::fabs(tToImpact) <= 0.10f) {
      armTimeW = 1.0f;
    } else if (tToImpact > 0.10f) {
      armTimeW = ClampF(1.0f - (tToImpact - 0.10f) / 0.14f, 0.0f, 1.0f);
    } else {
      armTimeW = ClampF(1.0f + (tToImpact + 0.10f) / 0.08f, 0.0f, 1.0f);
    }
  }

  float armWeight = 0.0f;
  // 1) Anatomical Arm IK reach (matches keeper_v2_ik.gd reach gates and bone lengths: 0.33 + 0.28 + 0.04 protraction = 0.65m * zMult)
  if (arch != Archetype::REFLEX_FOOT_BLOCK && armTimeW > 0.01f) {
    const float dShL = (fk.leftShoulder - targetBall).GetLength();
    const float dShR = (fk.rightShoulder - targetBall).GetLength();
    const float shD = std::min(dShL, dShR);
    const float plD = std::min((fk.leftPalm - targetBall).GetLength(), (fk.rightPalm - targetBall).GetLength());
    const bool isWideIk = (arch == Archetype::POWER_DIVE_HIGH || arch == Archetype::POWER_DIVE_LOW ||
                           arch == Archetype::PARRY_CLOSE || arch == Archetype::SET_CATCH_LOW ||
                           arch == Archetype::SET_CATCH_MID || arch == Archetype::SET_CATCH_TOP ||
                           arch == Archetype::TIP_OVER || arch == Archetype::RUSH_SMOTHER);
    const float shMax = (arch == Archetype::TIP_OVER || arch == Archetype::POWER_DIVE_HIGH)
                            ? 1.48f
                            : (isWideIk ? 1.32f : 0.98f);
    const float plMax = (arch == Archetype::TIP_OVER || arch == Archetype::POWER_DIVE_HIGH)
                            ? 1.32f
                            : (isWideIk ? 1.18f : 0.90f);
    const float gSh = ClampF((shMax - shD) / 0.36f, 0.0f, 1.0f);
    const float gPl = ClampF((plMax - plD) / 0.36f, 0.0f, 1.0f);
    const float reachGate = std::max(gSh * 0.95f, gPl);
    armWeight = reachGate * armTimeW;

    if (armWeight > 0.02f) {
      const float armMaxLen = 0.68f * zMultiplier;
      const bool useBoth = motor.plan.wantCatch || motor.plan.forceTwoHands ||
                           (std::max(dShL, dShR) <= armMaxLen + 0.24f);
      const bool useLeft = useBoth || (dShL <= dShR);
      const bool useRight = useBoth || (dShR < dShL);

      auto reachArm = [&](const blunted::Vector3 &shoulder, blunted::Vector3 &elbow,
                          blunted::Vector3 &palm, const blunted::Vector3 &tgt, float w) {
        const blunted::Vector3 diff = tgt - shoulder;
        const float dist = diff.GetLength();
        blunted::Vector3 clampedTgt = tgt;
        if (dist > armMaxLen && dist > 1e-4f) {
          clampedTgt = shoulder + diff * (armMaxLen / dist);
        }
        palm = palm + (clampedTgt - palm) * w;
        palm.coords[2] = std::max(0.06f, palm.coords[2]);
        elbow = (shoulder + palm) * 0.5f;
        elbow.coords[2] = std::max(0.08f, elbow.coords[2]);
      };

      if (useBoth) {
        const blunted::Vector3 leftTgt = targetBall + blunted::Vector3(0.085f, -0.04f, 0.0f);
        const blunted::Vector3 rightTgt = targetBall + blunted::Vector3(-0.085f, -0.04f, 0.0f);
        reachArm(fk.leftShoulder, fk.leftElbow, fk.leftPalm, leftTgt, armWeight);
        reachArm(fk.rightShoulder, fk.rightElbow, fk.rightPalm, rightTgt, armWeight);
      } else if (useLeft) {
        reachArm(fk.leftShoulder, fk.leftElbow, fk.leftPalm, targetBall, armWeight);
      } else if (useRight) {
        reachArm(fk.rightShoulder, fk.rightElbow, fk.rightPalm, targetBall, armWeight);
      }
    }
  }

  // 2) Trailing-leg / Standing Reflex Foot Save IK (strictly gated by <= 0.76m boot distance & real leg length 0.94m * zMult)
  blunted::Vector3 footTarget = motor.plan.interceptPos;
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
                       ((wrongPenGuess || armWeight < 0.28f) && footTarget.coords[2] <= 1.25f);
  if (tryFoot && footT >= -0.14f && footT <= 0.22f) {
    const float dLB = (fk.leftBoot - footTarget).GetLength();
    const float dRB = (fk.rightBoot - footTarget).GetLength();
    const bool pickLeft = (dLB <= dRB);
    const float minBootD = pickLeft ? dLB : dRB;
    if (minBootD <= 0.76f) {
      const float footW = ClampF((0.76f - minBootD) / 0.30f, 0.0f, 1.0f);
      const float legMaxLen = 0.94f * zMultiplier;
      const blunted::Vector3 &hip = pickLeft ? fk.leftThigh : fk.rightThigh;
      blunted::Vector3 &knee = pickLeft ? fk.leftKnee : fk.rightKnee;
      blunted::Vector3 &boot = pickLeft ? fk.leftBoot : fk.rightBoot;
      const blunted::Vector3 diff = footTarget - hip;
      const float dist = diff.GetLength();
      blunted::Vector3 clampedTgt = footTarget;
      if (dist > legMaxLen && dist > 1e-4f) {
        clampedTgt = hip + diff * (legMaxLen / dist);
      }
      boot = boot + (clampedTgt - boot) * footW;
      boot.coords[2] = std::max(0.06f, boot.coords[2]);
      knee = (hip + boot) * 0.5f;
      knee.coords[2] = std::max(0.10f, knee.coords[2]);
    }
  }
}

ContactResult KeeperV2Contact::CheckAndResolve(const blunted::Vector3 &prevPos,
                                               const blunted::Vector3 &curPos,
                                               const blunted::Vector3 &ballVel,
                                               const KeeperSkeletonFK &fk,
                                               const ContactContext &ctx,
                                               float gkSkill) {
  ContactResult out;

  // 1. Gloves / Forearms + two-hand W-shield bridge
  const float dLHand = SegSegDist(fk.leftElbow, fk.leftPalm, prevPos, curPos);
  const float dRHand = SegSegDist(fk.rightElbow, fk.rightPalm, prevPos, curPos);
  const float dHand = std::min(dLHand, dRHand);
  const bool palmsTogether = ((fk.leftPalm - fk.rightPalm).GetLength() <= 0.38f);
  const float dHandBridge = palmsTogether ? SegSegDist(fk.leftPalm, fk.rightPalm, prevPos, curPos) : 999.0f;
  const bool twoHands = (dLHand <= 0.22f && dRHand <= 0.22f) || (palmsTogether && dHandBridge <= 0.155f);

  ContactPart hitPart = ContactPart::NONE;
  blunted::Vector3 hitPt = curPos;
  if (dHand <= 0.175f || (palmsTogether && dHandBridge <= 0.155f)) {
    hitPart = ContactPart::HAND;
    hitPt = (dHandBridge < dHand) ? ((fk.leftPalm + fk.rightPalm) * 0.5f)
                                  : ((dLHand <= dRHand) ? fk.leftPalm : fk.rightPalm);
  } else if (dHand <= 0.215f) {
    hitPart = ContactPart::FINGERTIP;
    hitPt = (dLHand <= dRHand) ? fk.leftPalm : fk.rightPalm;
  }

  // 2. Torso / Head / Shoulders & Upper Arms
  if (hitPart == ContactPart::NONE) {
    const blunted::Vector3 torsoTop = fk.middle + (fk.neck - fk.middle) * 0.85f;
    const float dTorso = SegSegDist(fk.body, torsoTop, prevPos, curPos);
    const float dHead = SegPointDist(prevPos, curPos, fk.neck + blunted::Vector3(0.0f, 0.0f, 0.14f));
    const float dLUarm = SegSegDist(fk.leftShoulder, fk.leftElbow, prevPos, curPos);
    const float dRUarm = SegSegDist(fk.rightShoulder, fk.rightElbow, prevPos, curPos);
    const float dUarm = std::min(dLUarm, dRUarm);
    if (dTorso <= 0.25f || dHead <= 0.195f || dUarm <= 0.175f) {
      hitPart = ContactPart::BODY;
      hitPt = fk.middle;
    }
  }

  // 3. Thighs / Shins / Boots
  if (hitPart == ContactPart::NONE) {
    const float dLShin = SegSegDist(fk.leftKnee, fk.leftBoot, prevPos, curPos);
    const float dRShin = SegSegDist(fk.rightKnee, fk.rightBoot, prevPos, curPos);
    const float dLThigh = SegSegDist(fk.leftThigh, fk.leftKnee, prevPos, curPos);
    const float dRThigh = SegSegDist(fk.rightThigh, fk.rightKnee, prevPos, curPos);
    const float dShin = std::min(dLShin, dRShin);
    const float dThigh = std::min(dLThigh, dRThigh);
    if (dShin <= 0.205f || dThigh <= 0.195f) {
      hitPart = ContactPart::FOOT;
      hitPt = (dShin <= dThigh)
                  ? ((dLShin <= dRShin) ? fk.leftBoot : fk.rightBoot)
                  : ((dLThigh <= dRThigh) ? fk.leftKnee : fk.rightKnee);
    }
  }

  if (hitPart == ContactPart::NONE) {
    return out;
  }

  const float speed = ballVel.GetLength();
  const float skill = ClampF(gkSkill, 0.15f, 1.0f);
  const float maxCatchSpeed = ctx.isCatch
      ? (KeeperV2Brain::GetMaxCatchSpeed(skill, false, 0.55f) + 3.0f)
      : LerpF(14.5f, 20.5f, skill);

  const blunted::Vector3 palmMid = (fk.leftPalm + fk.rightPalm) * 0.5f;
  const float dMid = SegPointDist(prevPos, curPos, palmMid);
  const float dLPalmExact = SegPointDist(prevPos, curPos, fk.leftPalm);
  const float dRPalmExact = SegPointDist(prevPos, curPos, fk.rightPalm);
  const float dPalmExact = std::min(dLPalmExact, dRPalmExact);

  // During a calm intentional LOW ground pickup (e.g. catch_scoop of a rolling grass ball),
  // never trigger an early 21.5 cm fingertip/forearm air-grab before the ball physically reaches
  // the actual palms. Never apply this rejection to bouncing/rising balls (|vz| >= 0.8 m/s or
  // z >= 0.26 m) where rejecting fingertips/shins lets a bouncing Panenka or half-volley ghost
  // straight through the keeper into the net!
  const bool isLowGroundPickup = (curPos.coords[2] < 0.26f && std::fabs(ballVel.coords[2]) < 0.8f);
  const bool tightPalmContact = (dPalmExact <= 0.165f || dMid <= 0.175f || (palmsTogether && dHandBridge <= 0.145f));
  if (ctx.isCatch && isLowGroundPickup && speed < 14.0f && !tightPalmContact &&
      (hitPart == ContactPart::FINGERTIP ||
       (hitPart == ContactPart::HAND && curPos.coords[1] < palmMid.coords[1] - 0.02f))) {
    return out;
  }
  // During an intentional standing/scoop catch of a rolling ground ball, if it grazes the keeper's
  // bent-over shin/knee/upper-arm slightly in front of his cupped gloves, let it travel the last
  // ~15-25 cm straight into his actual palms instead of bouncing off or magnet-snapping early!
  if (ctx.isCatch && isLowGroundPickup && (hitPart == ContactPart::FOOT || hitPart == ContactPart::BODY) &&
      dMid > 0.19f && dMid <= 0.65f &&
      ballVel.coords[1] > -0.5f && curPos.coords[1] < palmMid.coords[1] - 0.03f) {
    return out;
  }
  const float bodyCatchPocket = (speed <= maxCatchSpeed * 0.82f) ? 0.42f : 0.26f;
  const bool cleanCatchHit =
      (hitPart == ContactPart::HAND && (twoHands || ctx.isCatch)) ||
      (ctx.isCatch && hitPart == ContactPart::FINGERTIP &&
       ((!isLowGroundPickup || speed >= 14.0f) ? (twoHands || dMid <= 0.24f || speed <= 19.0f) : tightPalmContact)) ||
      (ctx.isCatch && hitPart == ContactPart::BODY && dMid <= bodyCatchPocket && speed <= maxCatchSpeed) ||
      (ctx.isCatch && hitPart == ContactPart::FOOT && dMid <= 0.20f && speed <= maxCatchSpeed);

  if (ctx.allowCatch && cleanCatchHit && speed <= maxCatchSpeed && !ctx.isTipOver) {
    out.hit = true;
    out.caught = true;
    out.part = ContactPart::HAND;
    out.hitPos = (dMid <= 0.35f) ? palmMid : hitPt;
    out.newVel = blunted::Vector3(0.0f, 0.0f, 0.0f);
    return out;
  }

  const float sideSign = (curPos.coords[0] >= 0.0f) ? 1.0f : -1.0f;

  // Dedicated lob / chip-shot deflection outcomes
  if (ctx.isLob && (hitPart == ContactPart::HAND || hitPart == ContactPart::FINGERTIP)) {
    const bool nearGoal = curPos.coords[1] > (kGoalLineY - 3.8f);
    const bool grazingBack = (hitPart == ContactPart::FINGERTIP) && nearGoal &&
                             curPos.coords[2] < 2.28f && ballVel.coords[1] > 2.0f;
    if (grazingBack) {
      const blunted::Vector3 inNL = NormalizedOr(ballVel, blunted::Vector3(0.0f, 1.0f, -0.3f));
      const blunted::Vector3 grazeDir = NormalizedOr(
          blunted::Vector3(inNL.coords[0] * 0.65f + sideSign * 0.18f,
                           std::max(0.45f, inNL.coords[1] * 0.80f),
                           std::min(0.18f, inNL.coords[2] * 0.55f + 0.18f)),
          blunted::Vector3(0.0f, 1.0f, 0.0f));
      out.hit = true;
      out.caught = false;
      out.poweredThrough = true;
      out.lobDeflectIn = true;
      out.part = ContactPart::FINGERTIP;
      out.hitPos = hitPt;
      out.newVel = grazeDir * ClampF(speed * 0.68f, 4.5f, 9.5f);
      return out;
    } else if (hitPart == ContactPart::HAND && curPos.coords[2] < 1.85f && ballVel.coords[2] < 1.5f) {
      const blunted::Vector3 swatLow = NormalizedOr(blunted::Vector3(sideSign * 0.55f, -0.72f, 0.42f),
                                                    blunted::Vector3(0.0f, -1.0f, 0.4f));
      out.hit = true;
      out.part = hitPart;
      out.hitPos = hitPt;
      out.newVel = swatLow * ClampF(speed * 0.58f, 5.5f, 11.0f);
      return out;
    } else if (nearGoal || curPos.coords[2] >= 2.05f) {
      const float distToLine = std::max(0.18f, kGoalLineY - curPos.coords[1]);
      const float vyOut = ClampF(std::max(ballVel.coords[1] * 0.62f, 4.5f), 4.5f, 8.0f);
      const float tLine = distToLine / vyOut;
      const float vzNeeded = (kGoalHeight + 0.30f - curPos.coords[2] + 0.5f * kGravity * tLine * tLine) / tLine;
      const float maxTipVz = (hitPart == ContactPart::HAND) ? LerpF(7.8f, 10.6f, skill) : LerpF(5.8f, 8.2f, skill);
      const float vzOut = ClampF(vzNeeded, 5.2f, maxTipVz);
      const float vxOut = ballVel.coords[0] * 0.55f + sideSign * ClampF(2.4f + speed * 0.08f, 2.2f, 4.2f);
      const bool shortOfBar = vzOut < (vzNeeded - 0.35f);
      out.hit = true;
      out.poweredThrough = true;
      out.lobDeflectIn = shortOfBar;
      out.part = hitPart;
      out.hitPos = hitPt;
      out.newVel = blunted::Vector3(vxOut, vyOut, vzOut);
      return out;
    } else {
      const blunted::Vector3 swatDir = NormalizedOr(blunted::Vector3(sideSign * 0.55f, -0.72f, 0.42f),
                                                    blunted::Vector3(0.0f, -1.0f, 0.4f));
      out.hit = true;
      out.part = hitPart;
      out.hitPos = hitPt;
      out.newVel = swatDir * ClampF(speed * 0.58f, 5.5f, 11.0f);
      return out;
    }
  }

  // Standard parry / fingertip / body / foot deflection
  blunted::Vector3 newVel(0.0f, 0.0f, 0.0f);
  bool poweredThrough = false;
  switch (hitPart) {
    case ContactPart::HAND: {
      const float handBudget = LerpF(19.5f, 25.5f, skill) * (twoHands ? 1.28f : 0.94f);
      const float latFromKeeper = std::fabs(curPos.coords[0] - fk.middle.coords[0]);
      if (!ctx.isLob && speed > handBudget && !twoHands &&
          (latFromKeeper > 0.52f || curPos.coords[2] > 1.65f)) {
        poweredThrough = true;
        const blunted::Vector3 inNH = NormalizedOr(ballVel, blunted::Vector3(0.0f, 1.0f, 0.0f));
        const blunted::Vector3 nudgeH = NormalizedOr(
            blunted::Vector3(sideSign * 0.42f, -0.14f, (curPos.coords[2] > 1.4f) ? 0.22f : 0.08f),
            blunted::Vector3(0.0f, 1.0f, 0.0f));
        newVel = NormalizedOr(inNH * 0.72f + nudgeH * 0.42f, inNH) * (speed * 0.72f);
      } else {
        const blunted::Vector3 outDir = NormalizedOr(
            blunted::Vector3(sideSign * 0.62f, -0.78f, (curPos.coords[2] < 1.8f) ? 0.24f : 0.45f),
            blunted::Vector3(0.0f, -1.0f, 0.25f));
        newVel = outDir * ClampF(speed * 0.54f, 7.5f, 15.5f);
      }
      break;
    }
    case ContactPart::FINGERTIP: {
      const float tipBudget = LerpF(14.5f, 20.5f, skill);
      const blunted::Vector3 inN = NormalizedOr(ballVel, blunted::Vector3(0.0f, 1.0f, 0.0f));
      const float latFromKeeper = std::fabs(curPos.coords[0] - fk.middle.coords[0]);
      if (!ctx.isLob && speed > tipBudget &&
          (latFromKeeper > 0.52f || curPos.coords[2] > 1.50f)) {
        poweredThrough = true;
        const blunted::Vector3 graze = NormalizedOr(
            blunted::Vector3(sideSign * 0.34f, -0.06f, (curPos.coords[2] > 1.55f) ? 0.22f : 0.06f),
            inN);
        newVel = NormalizedOr(inN * 0.85f + graze * 0.30f, inN) * (speed * 0.80f);
      } else {
        const blunted::Vector3 bend = NormalizedOr(
            blunted::Vector3(sideSign * 0.68f, -0.55f, (curPos.coords[2] > 1.55f) ? 0.36f : 0.14f),
            blunted::Vector3(0.0f, -1.0f, 0.2f));
        newVel = NormalizedOr(inN * 0.22f + bend * 0.88f, bend) * ClampF(speed * 0.62f, 6.5f, 16.5f);
      }
      break;
    }
    case ContactPart::BODY: {
      const blunted::Vector3 reboundDir = NormalizedOr(
          blunted::Vector3(sideSign * 0.28f, -0.92f, 0.24f),
          blunted::Vector3(0.0f, -1.0f, 0.24f));
      newVel = reboundDir * ClampF(speed * 0.36f, 4.5f, 10.5f);
      break;
    }
    case ContactPart::FOOT: {
      const blunted::Vector3 kickDir = NormalizedOr(
          blunted::Vector3(sideSign * 0.52f, -0.78f, 0.34f),
          blunted::Vector3(0.0f, -1.0f, 0.34f));
      newVel = kickDir * ClampF(speed * 0.54f, 7.0f, 14.5f);
      break;
    }
    default:
      break;
  }

  out.hit = true;
  out.caught = false;
  out.poweredThrough = poweredThrough;
  out.part = hitPart;
  out.hitPos = hitPt;
  out.newVel = newVel;
  return out;
}

} // namespace keeper_v2
