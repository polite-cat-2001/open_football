#include "keeper_v2_motor.hpp"

#include <algorithm>
#include <cmath>

namespace keeper_v2 {

namespace {

static constexpr float kPi = 3.14159265358979323846f;
static constexpr float kTwoPi = 2.0f * kPi;

inline float ClampF(float v, float lo, float hi) {
  return std::clamp(v, lo, hi);
}

inline float LerpF(float a, float b, float t) {
  return a + (b - a) * t;
}

inline float FPosMod(float x, float y) {
  if (y <= 0.0f) return 0.0f;
  float r = std::fmod(x, y);
  if (r < 0.0f) r += y;
  return r;
}

inline float LerpAngle(float from, float to, float weight) {
  float diff = std::fmod(to - from, kTwoPi);
  if (diff < -kPi) diff += kTwoPi;
  else if (diff > kPi) diff -= kTwoPi;
  return from + diff * weight;
}

inline float Len2D(float x, float y) {
  return std::sqrt(x * x + y * y);
}

inline blunted::Vector3 LerpVec3(const blunted::Vector3 &a, const blunted::Vector3 &b, float t) {
  return a * (1.0f - t) + b * t;
}

inline blunted::Quaternion SafeSlerp(const blunted::Quaternion &qa, const blunted::Quaternion &qb, float t) {
  blunted::Quaternion b = qb;
  if (qa.GetDotProduct(b) < 0.0f) b = -b;
  blunted::Quaternion out = qa.GetSlerped(t, b);
  out.Normalize();
  return out;
}

inline blunted::Quaternion QuatFromAxisAngle(const blunted::Vector3 &axis, float angleRad) {
  blunted::Quaternion q;
  q.SetAngleAxis(angleRad, axis);
  q.Normalize();
  return q;
}

} // namespace

void KeeperV2Motor::Setup(const KeeperV2Clips *clipLib) {
  clips_ = clipLib;
  ResetAt(blunted::Vector3(0.0f, kGoalLineY - 0.14f, 0.0f), 0.0f);
}

void KeeperV2Motor::ResetAt(const blunted::Vector3 &startPos, float startYaw) {
  pos = blunted::Vector3(startPos.coords[0], startPos.coords[1], 0.0f);
  vel = blunted::Vector3(0.0f, 0.0f, 0.0f);
  yaw = startYaw;
  state = MotorState::SET_STANCE;
  stateTime = 0.0f;
  plan = SavePlan();
  timeSincePlan = 0.0f;
  airTime = 0.0f;
  skidZOffset_ = 0.0f;
  peakHorizSpeed = 0.0f;
  totalDiveDist = 0.0f;
  diveStartPos = pos;
  activeClipId = "idle";
  activeFrame = 0.0f;
  playbackRate = 1.0f;
  currentBodyPitchRad = 0.0f;
  blendT_ = 1.0f;
  holdBallAfterRecover_ = false;
  urgentRecover = false;
  locoModeIsJog_ = false;
  locoClipLockT_ = 0.0f;
  lastLatSign_ = 1;
  isRushing1v1 = false;
  distributeReleased = false;
  distributeJustReleased = false;
  distributePrevRootX_ = 0.0f;
  distributePrevRootY_ = 0.0f;
  distributeStepOut_ = false;
  distributeClipId_ = "throw_roll";
  distributeKind = DistributeKind::kRoll;
  holdMoveInputLocal_ = blunted::Vector3(0.0f, 0.0f, 0.0f);
  holdSprint_ = false;
  if (clips_) {
    prevPose_ = clips_->SamplePoseLocal("idle", 0.0f);
  } else {
    prevPose_ = KeeperV2Clips::NeutralPose();
  }
  lastPoseLocal_ = prevPose_;
  hasLastPoseLocal_ = true;
  lastPoseWorld_ = BuildWorldPose(prevPose_);
}

void KeeperV2Motor::ResetAtBlendingFrom(const blunted::Vector3 &startPos, float startYaw,
                                        const KeeperPose &fromLocalPose, float blendDur) {
  ResetAt(startPos, startYaw);
  prevPose_ = fromLocalPose;
  lastPoseLocal_ = fromLocalPose;
  hasLastPoseLocal_ = true;
  blendDur_ = std::max(0.05f, blendDur);
  blendT_ = 0.0f;
  locoClipLockT_ = std::min(0.24f, blendDur_);
  lastPoseWorld_ = BuildWorldPose(fromLocalPose);
}

void KeeperV2Motor::ReturnToStanceSmooth(float blendDur) {
  plan = SavePlan();
  holdBallAfterRecover_ = false;
  distributeStepOut_ = false;
  urgentRecover = false;
  state = MotorState::SET_STANCE;
  stateTime = 0.0f;
  vel = blunted::Vector3(0.0f, 0.0f, 0.0f);
  locoClipLockT_ = std::min(0.22f, blendDur);
  TransitionClip("idle", 0.0f, blendDur);
}

bool KeeperV2Motor::CanCommitNow() const {
  return state == MotorState::SET_STANCE ||
         state == MotorState::SHUFFLE ||
         state == MotorState::JOG ||
         state == MotorState::HOLDING_BALL ||
         state == MotorState::REACT_WAIT ||
         state == MotorState::APPROACH;
}

void KeeperV2Motor::CommitPlan(const SavePlan &newPlan) {
  holdBallAfterRecover_ = false;
  distributeStepOut_ = false;
  urgentRecover = false;
  plan = newPlan;
  timeSincePlan = 0.0f;
  diveStartPos = pos;
  peakHorizSpeed = 0.0f;
  totalDiveDist = 0.0f;

  if (!plan.valid || plan.archetype == Archetype::NONE || plan.archetype == Archetype::STAND_WATCH) {
    state = MotorState::SET_STANCE;
    stateTime = 0.0f;
    TransitionClip("idle", 0.0f, 0.24f);
    return;
  }

  if (plan.reactionS > 0.015f) {
    state = MotorState::REACT_WAIT;
    stateTime = 0.0f;
  } else if (plan.approachDur > 0.045f) {
    state = MotorState::APPROACH;
    stateTime = 0.0f;
  } else {
    BeginActionFromPlan();
  }
}

void KeeperV2Motor::CancelPendingPlan() {
  if (state != MotorState::REACT_WAIT && state != MotorState::APPROACH) return;
  plan = SavePlan();
  state = MotorState::SET_STANCE;
  stateTime = 0.0f;
  timeSincePlan = 0.0f;
  urgentRecover = false;
}

bool KeeperV2Motor::IsStandingCatchClip(const std::string &clipId) {
  return clipId == "catch_scoop" ||
         clipId == "catch_middle" ||
         clipId == "catch_head" ||
         clipId == "catch_top_jump";
}

bool KeeperV2Motor::IsInStandingCatch() const {
  return IsStandingCatchClip(activeClipId) &&
         (state == MotorState::PUSH_OFF ||
          state == MotorState::AIRBORNE ||
          state == MotorState::LANDING_SKID ||
          state == MotorState::RECOVER);
}

void KeeperV2Motor::AbortMissedCatch(float blendDur) {
  plan = SavePlan();
  holdBallAfterRecover_ = false;
  urgentRecover = false;
  state = MotorState::SET_STANCE;
  stateTime = 0.0f;
  timeSincePlan = 0.0f;
  locoClipLockT_ = 0.0f;
  vel.coords[0] *= 0.35f;
  vel.coords[1] *= 0.35f;
  vel.coords[2] = 0.0f;
  TransitionClip("idle", 0.0f, blendDur);
}

void KeeperV2Motor::EnterHoldingBall() {
  if (state == MotorState::HOLDING_BALL) return;
  if (state == MotorState::PUSH_OFF ||
      state == MotorState::AIRBORNE ||
      state == MotorState::LANDING_SKID ||
      state == MotorState::RECOVER) {
    holdBallAfterRecover_ = true;
    return;
  }
  // If a hard point-blank shot hits the keeper's hands/body while still in REACT_WAIT/APPROACH
  // (before PUSH_OFF began), play the matching catch-absorb follow-through instead of snapping
  // abruptly from idle into idle_ball!
  if ((state == MotorState::REACT_WAIT || state == MotorState::APPROACH) && clips_) {
    std::string absorbClip = "catch_middle";
    Archetype absorbArch = Archetype::SET_CATCH_MID;
    float absorbStartF = 24.0f;
    if (plan.valid && plan.archetype == Archetype::SET_CATCH_LOW && clips_->FindEntry("catch_scoop")) {
      absorbClip = "catch_scoop";
      absorbArch = Archetype::SET_CATCH_LOW;
      absorbStartF = 62.0f;
    } else if (plan.valid && plan.archetype == Archetype::SET_CATCH_HEAD && clips_->FindEntry("catch_head")) {
      absorbClip = "catch_head";
      absorbArch = Archetype::SET_CATCH_HEAD;
      absorbStartF = 32.0f;
    }
    if (clips_->FindEntry(absorbClip)) {
      SavePlan absorbPlan;
      absorbPlan.valid = true;
      absorbPlan.archetype = absorbArch;
      absorbPlan.clipId = absorbClip;
      absorbPlan.wantCatch = true;
      absorbPlan.forceTwoHands = true;
      absorbPlan.isBallistic = false;
      absorbPlan.tArrival = 0.0f;
      plan = absorbPlan;
      state = MotorState::LANDING_SKID;
      stateTime = 0.0f;
      vel = blunted::Vector3(0.0f, 0.0f, 0.0f);
      holdBallAfterRecover_ = true;
      playbackRate = 1.0f;
      TransitionClip(absorbClip, absorbStartF, 0.14f);
      return;
    }
  }
  state = MotorState::HOLDING_BALL;
  stateTime = 0.0f;
  vel = blunted::Vector3(0.0f, 0.0f, 0.0f);
  plan = SavePlan();
  holdBallAfterRecover_ = false;
  holdMoveInputLocal_ = blunted::Vector3(0.0f, 0.0f, 0.0f);
  holdSprint_ = false;
  TransitionClip("idle_ball", 0.0f, 0.24f);
}

void KeeperV2Motor::SetHoldMoveInput(const blunted::Vector3 &moveLocal, bool sprinting) {
  holdMoveInputLocal_ = blunted::Vector3(moveLocal.coords[0], moveLocal.coords[1], 0.0f);
  holdSprint_ = sprinting;
}

bool KeeperV2Motor::IsActionActive() const {
  return state == MotorState::REACT_WAIT ||
         state == MotorState::APPROACH ||
         state == MotorState::PUSH_OFF ||
         state == MotorState::AIRBORNE ||
         state == MotorState::LANDING_SKID ||
         state == MotorState::RECOVER ||
         state == MotorState::DISTRIBUTE;
}

bool KeeperV2Motor::IsDistributeWindup() const {
  return state == MotorState::DISTRIBUTE && !distributeStepOut_;
}

void KeeperV2Motor::StartDistribute(const blunted::Vector3 &targetPos, DistributeKind kind) {
  distributeTarget = SanitizeDistributeTarget(targetPos);
  distributeKind = kind;
  distributeReleased = false;
  distributeJustReleased = false;
  holdBallAfterRecover_ = false;
  plan = SavePlan();
  vel = blunted::Vector3(0.0f, 0.0f, 0.0f);
  state = MotorState::DISTRIBUTE;
  stateTime = 0.0f;

  if (kind == DistributeKind::kDropKick && clips_ && clips_->FindEntry("drop_kick")) {
    distributeClipId_ = "drop_kick";
  } else if (kind == DistributeKind::kOverhand && clips_ && clips_->FindEntry("throw_overhand")) {
    distributeClipId_ = "throw_overhand";
  } else {
    distributeClipId_ = "throw_roll";
  }

  const float safeY = kGoalLineY - kDistributeSafeLineMargin;
  if (pos.coords[1] > safeY) {
    distributeStepOut_ = true;
    TransitionClip("run_fwd", 0.0f, 0.22f);
  } else {
    BeginDistributeThrow();
  }
}

blunted::Vector3 KeeperV2Motor::SanitizeDistributeTarget(const blunted::Vector3 &targetPos) const {
  const float dx = targetPos.coords[0] - pos.coords[0];
  const float dy = targetPos.coords[1] - pos.coords[1];
  const float dist = std::max(8.0f, Len2D(dx, dy));
  if (std::fabs(dx) < 0.25f && dy >= -0.35f) {
    return blunted::Vector3(pos.coords[0], pos.coords[1] - dist, 0.0f);
  }
  const float rawYaw = ((dx * dx + dy * dy) > 0.04f) ? std::atan2(dx, -dy) : 0.0f;
  if (dy > -0.35f || std::fabs(rawYaw) > kDistributeMaxYaw) {
    const float clampedYaw = ClampF(rawYaw, -kDistributeMaxYaw, kDistributeMaxYaw);
    return blunted::Vector3(pos.coords[0] + std::sin(clampedYaw) * dist,
                            pos.coords[1] - std::cos(clampedYaw) * dist, 0.0f);
  }
  return blunted::Vector3(targetPos.coords[0], targetPos.coords[1], 0.0f);
}

void KeeperV2Motor::BeginDistributeThrow() {
  distributeStepOut_ = false;
  distributeTarget = SanitizeDistributeTarget(distributeTarget);
  const float lx = distributeTarget.coords[0] - pos.coords[0];
  const float ly = distributeTarget.coords[1] - pos.coords[1];
  if (lx * lx + ly * ly > 0.04f) {
    yaw = ClampF(std::atan2(lx, -ly), -kDistributeMaxYaw, kDistributeMaxYaw);
  }
  std::string cid = distributeClipId_;
  if (!clips_ || !clips_->FindEntry(cid)) {
    cid = "idle_ball";
  }
  const blunted::Vector3 r0 = clips_ ? clips_->SampleAuthoredRoot(cid, 0.0f) : blunted::Vector3(0.0f);
  distributePrevRootX_ = r0.coords[0];
  distributePrevRootY_ = r0.coords[1];
  TransitionClip(cid, 0.0f, 0.16f);
}

float KeeperV2Motor::GetTimeToImpact() const {
  if (!plan.valid) return 99.0f;
  return plan.tArrival - timeSincePlan;
}

KeeperPose KeeperV2Motor::Step(float dt,
                               const StanceTarget &stanceTarget,
                               const blunted::Vector3 &ballPos,
                               const blunted::Vector3 &ballVel,
                               float ballSpinZ) {
  stateTime += dt;
  if (plan.valid) {
    timeSincePlan += dt;
  }
  distributeJustReleased = false;
  currentBodyPitchRad = 0.0f;

  switch (state) {
    case MotorState::SET_STANCE:
    case MotorState::SHUFFLE:
    case MotorState::JOG:
      if (holdBallAfterRecover_) {
        EnterHoldingBall();
      } else {
        StepLocomotion(dt, stanceTarget, false);
      }
      break;

    case MotorState::REACT_WAIT:
      StepLocomotion(dt, stanceTarget, true);
      if (stateTime >= plan.reactionS) {
        if (plan.approachDur > 0.045f) {
          state = MotorState::APPROACH;
          stateTime = 0.0f;
        } else {
          BeginActionFromPlan();
        }
      }
      break;

    case MotorState::APPROACH: {
      const blunted::Vector3 appPos = plan.valid ? plan.approachTarget : stanceTarget.pos;
      const bool isPenChipApp = plan.isPenaltyChip;
      float appYaw = stanceTarget.yaw;
      if (isPenChipApp) {
        const float lx = ballPos.coords[0] - pos.coords[0];
        const float ly = ballPos.coords[1] - pos.coords[1];
        appYaw = (lx * lx + ly * ly > 0.04f) ? ClampF(std::atan2(lx, -ly), -1.15f, 1.15f) : 0.0f;
      } else if (plan.isPenalty) {
        appYaw = 0.0f;
      }
      const Archetype appArch = plan.archetype;
      const float appCap = isPenChipApp ? 4.45f : (
          plan.isPenalty ? 1.85f : (
              appArch == Archetype::CROSS_CLAIM ? kJogMaxSpeed : (
                  appArch == Archetype::SET_CATCH_LOW ? 5.15f : (
                      (appArch == Archetype::TIP_OVER || appArch == Archetype::SET_CATCH_TOP) ? 3.05f : (
                          std::fabs(ballSpinZ) > 20.0f ? 1.30f : 1.85f
                      )
                  )
              )
          )
      );
      StanceTarget appTarget;
      appTarget.pos = appPos;
      appTarget.yaw = appYaw;
      appTarget.rushing = false;
      StepLocomotion(dt, appTarget, true, appCap);
      if (stateTime >= plan.approachDur) {
        ReplanForApexTakeoff(ballPos, ballVel, ballSpinZ);
        if (state == MotorState::APPROACH && plan.valid &&
            plan.archetype != Archetype::NONE && plan.archetype != Archetype::STAND_WATCH) {
          BeginActionFromPlan();
        }
      }
      break;
    }

    case MotorState::PUSH_OFF:
      StepPushoff(dt);
      break;

    case MotorState::AIRBORNE:
      StepAirborne(dt);
      break;

    case MotorState::LANDING_SKID:
      StepLandingSkid(dt);
      break;

    case MotorState::RECOVER:
      StepRecover(dt, ballPos);
      break;

    case MotorState::HOLDING_BALL: {
      const float moveLen = Len2D(holdMoveInputLocal_.coords[0], holdMoveInputLocal_.coords[1]);
      if (moveLen > 0.15f) {
        const float dirX = holdMoveInputLocal_.coords[0] / moveLen;
        const float dirY = holdMoveInputLocal_.coords[1] / moveLen;
        const float throttle = ClampF(moveLen, 0.25f, 1.0f);
        const float maxSpd = (holdSprint_ ? 4.25f : 2.75f) * throttle;
        const blunted::Vector3 targetV(dirX * maxSpd, dirY * maxSpd, 0.0f);
        vel = LerpVec3(vel, targetV, ClampF(dt * 12.0f, 0.0f, 1.0f));
        pos += vel * dt;
        // Strict football rule: keeper may carry the ball in hands anywhere inside own penalty box,
        // but never step outside the 16.5m box or carry the ball behind his own goal line.
        pos.coords[0] = ClampF(pos.coords[0], -19.5f, 19.5f);
        pos.coords[1] = ClampF(pos.coords[1], kGoalLineY - 15.9f, kGoalLineY - 0.15f);
        const float moveYaw = std::atan2(dirX, -dirY);
        yaw = LerpAngle(yaw, moveYaw, ClampF(dt * 10.0f, 0.0f, 1.0f));
        const float curSpd = Len2D(vel.coords[0], vel.coords[1]);
        if (activeClipId != "run_fwd") {
          TransitionClip("run_fwd", 0.0f, 0.22f);
        }
        const float rate = ClampF(curSpd / 2.85f, 0.60f, 1.45f);
        activeFrame += dt * 100.0f * rate;
      } else {
        vel = LerpVec3(vel, blunted::Vector3(0.0f, 0.0f, 0.0f), ClampF(dt * 14.0f, 0.0f, 1.0f));
        pos += vel * dt;
        pos.coords[0] = ClampF(pos.coords[0], -19.5f, 19.5f);
        pos.coords[1] = ClampF(pos.coords[1], kGoalLineY - 15.9f, kGoalLineY - 0.15f);
        if (activeClipId != "idle_ball") {
          TransitionClip("idle_ball", 0.0f, 0.22f);
        }
        activeFrame += dt * 100.0f;
        yaw = LerpAngle(yaw, ClampF(yaw, -1.25f, 1.25f), ClampF(dt * 4.5f, 0.0f, 1.0f));
      }
      break;
    }

    case MotorState::DISTRIBUTE:
      StepDistribute(dt);
      break;
  }

  // Telemetry
  const float hspeed = Len2D(vel.coords[0], vel.coords[1]);
  if (hspeed > peakHorizSpeed) peakHorizSpeed = hspeed;
  const float dFromStart = Len2D(pos.coords[0] - diveStartPos.coords[0], pos.coords[1] - diveStartPos.coords[1]);
  if (dFromStart > totalDiveDist) totalDiveDist = dFromStart;

  KeeperPose curLocal = clips_ ? clips_->SamplePoseLocal(activeClipId, activeFrame) : KeeperV2Clips::NeutralPose();

  // Pre-distribute step-out & human holding-ball run: run_fwd legs + idle_ball upper body cradling ball
  if (((state == MotorState::DISTRIBUTE && distributeStepOut_) ||
       (state == MotorState::HOLDING_BALL && activeClipId == "run_fwd")) && clips_) {
    const KeeperPose holdRef = clips_->SamplePoseLocal("idle_ball", stateTime * 100.0f);
    static const int kUpperBones[] = {
      kBoneMiddle, kBoneNeck, kBoneLeftShoulder, kBoneRightShoulder, kBoneLeftElbow, kBoneRightElbow
    };
    for (int ub : kUpperBones) {
      curLocal.bones[ub].rot = holdRef.bones[ub].rot;
    }
  }

  // Smooth coordinated upper-body blend during lateral strafe
  if ((activeClipId == "jog_strafe_l" || activeClipId == "jog_strafe_r") &&
      (state == MotorState::SHUFFLE || state == MotorState::JOG) && clips_) {
    const float latSpd = Len2D(vel.coords[0], vel.coords[1]);
    const KeeperPose idleRef = clips_->SamplePoseLocal("idle", activeFrame * 0.65f);
    const float legAmp = ClampF(latSpd / 1.65f, 0.72f, 1.0f);
    if (legAmp < 0.99f) {
      curLocal = KeeperV2Clips::BlendPoses(idleRef, curLocal, legAmp);
    }
    const float upperW = ClampF(latSpd / 3.80f, 0.24f, 0.42f);
    const float bodyW = ClampF(latSpd / 2.60f, 0.55f, 0.78f);
    curLocal.bones[kBoneBody].rot = SafeSlerp(idleRef.bones[kBoneBody].rot, curLocal.bones[kBoneBody].rot, bodyW);
    static const int kStrafeUpper[] = {
      kBoneMiddle, kBoneLeftShoulder, kBoneRightShoulder, kBoneLeftElbow, kBoneRightElbow
    };
    for (int ub : kStrafeUpper) {
      curLocal.bones[ub].rot = SafeSlerp(idleRef.bones[ub].rot, curLocal.bones[ub].rot, upperW);
    }
    curLocal.bones[kBonePlayer].pos.coords[2] = LerpF(idleRef.bones[kBonePlayer].pos.coords[2],
                                                      curLocal.bones[kBonePlayer].pos.coords[2], 0.50f);
  }

  // Ballistic AIRBORNE parabola Z & diagonal upward torso pitch arc
  if (state == MotorState::AIRBORNE && motionWarpEnabled) {
    const float clipZ = kRestPelvisZ + curLocal.bones[kBonePlayer].pos.coords[2];
    const float wPar = ClampF(airTime / 0.08f, 0.0f, 1.0f);
    const float blendedPelvisZ = LerpF(clipZ, airPelvisZ, wPar);
    curLocal.bones[kBonePlayer].pos = blunted::Vector3(0.0f, 0.0f, blendedPelvisZ - kRestPelvisZ);

    if (bodyPitchAdaptEnabled && clips_) {
      const KeeperClipEntry &rec = clips_->GetEntry(activeClipId);
      if (std::fabs(rec.bodyPitchBiasDeg) > 0.5f) {
        const float signD = static_cast<float>(rec.diveSign);
        const float takeoffF = static_cast<float>(rec.takeoff);
        const float landF = static_cast<float>(rec.landing);
        const float u = ClampF((activeFrame - takeoffF) / std::max(10.0f, landF - takeoffF), 0.0f, 1.0f);
        const float env = std::sin(u * kPi);
        const float rollRad = (rec.bodyPitchBiasDeg * env * -signD) * (kPi / 180.0f);
        currentBodyPitchRad = rollRad;
        const blunted::Quaternion qPitch = QuatFromAxisAngle(blunted::Vector3(0.0f, 1.0f, 0.0f), rollRad);
        curLocal.bones[kBoneBody].rot = (qPitch * curLocal.bones[kBoneBody].rot).GetNormalized();
      }
    }
  } else if (std::fabs(skidZOffset_) > 0.002f) {
    skidZOffset_ = LerpF(skidZOffset_, 0.0f, ClampF(dt * 14.0f, 0.0f, 1.0f));
    curLocal.bones[kBonePlayer].pos.coords[2] += skidZOffset_;
  }

  if (blendT_ < 1.0f) {
    blendT_ = std::min(1.0f, blendT_ + dt / std::max(0.01f, blendDur_));
    const float smooth = blendT_ * blendT_ * (3.0f - 2.0f * blendT_);
    curLocal = KeeperV2Clips::BlendPoses(prevPose_, curLocal, smooth);
  }

  lastPoseLocal_ = curLocal;
  hasLastPoseLocal_ = true;
  lastPoseWorld_ = BuildWorldPose(curLocal);
  return lastPoseWorld_;
}

void KeeperV2Motor::ReplanForApexTakeoff(const blunted::Vector3 &ballPos,
                                         const blunted::Vector3 &ballVel,
                                         float ballSpinZ) {
  if (!plan.valid) return;
  if (plan.archetype == Archetype::CROSS_CLAIM) {
    const blunted::Vector3 ip = plan.interceptPos;
    const float tRem = std::max(0.18f, plan.tArrival - timeSincePlan);
    const float pushD = plan.pushoffDur;
    const float airT = std::max(0.20f, tRem - pushD);
    const float dx = ip.coords[0] - pos.coords[0];
    const float dy = ip.coords[1] - pos.coords[1];
    const float d2Len = Len2D(dx, dy);
    const float vH = ClampF(d2Len / std::max(0.20f, airT), 0.0f, 4.2f);
    const float dnx = (d2Len * d2Len > 0.002f) ? (dx / d2Len) : 0.0f;
    const float dny = (d2Len * d2Len > 0.002f) ? (dy / d2Len) : 0.0f;
    const float vz = ClampF(plan.launchVel.coords[2], 2.35f, 3.80f);
    plan.launchVel = blunted::Vector3(dnx * vH, dny * vH, vz);
    plan.airTimeToTouch = airT;
    return;
  }

  if (!plan.isPenalty && (ballVel.GetLength() < 1.5f || ballVel.coords[1] <= 1.2f)) {
    CancelPendingPlan();
    return;
  }
  if (ballVel.GetLength() < 1.0f) return;
  PlanConfig cfgNow = plan.cfg;
  cfgNow.reactionScale = 0.0f;
  cfgNow.skipApproach = true;
  cfgNow.ballSpinZ = ballSpinZ;
  if (plan.isLob) cfgNow.wasLobPlan = true;
  if (plan.isPenaltyChip) cfgNow.wasPenaltyChip = true;
  if (plan.penaltyGuessedRight) cfgNow.wasPenaltyGuessedRight = true;

  const SavePlan fresh = KeeperV2Brain::PlanSave(pos, yaw, ballPos, ballVel, cfgNow);
  if (fresh.valid && fresh.archetype != Archetype::NONE && fresh.archetype != Archetype::STAND_WATCH) {
    plan = fresh;
    timeSincePlan = 0.0f;
    diveStartPos = pos;
  } else if (!plan.isPenalty) {
    CancelPendingPlan();
  }
}

void KeeperV2Motor::BeginActionFromPlan() {
  const Archetype arch = plan.archetype;
  const std::string cid = plan.clipId.empty() ? "idle" : plan.clipId;
  const KeeperClipEntry &rec = clips_->GetEntry(cid);
  const float pushF = static_cast<float>(rec.pushoff);
  const float takeoffF = static_cast<float>(rec.takeoff);

  if (arch == Archetype::REFLEX_FOOT_BLOCK || (arch == Archetype::PARRY_CLOSE && cid == "idle")) {
    state = MotorState::LANDING_SKID;
    stateTime = 0.0f;
    const float sc = (arch == Archetype::PARRY_CLOSE) ? 0.85f : 0.65f;
    vel = blunted::Vector3(plan.launchVel.coords[0] * sc, plan.launchVel.coords[1] * sc, 0.0f);
    if (activeClipId != "idle") {
      TransitionClip("idle", 0.0f, 0.18f);
    }
    return;
  }

  const float pushDur = std::max(0.04f, plan.pushoffDur);
  const float pushFrames = std::max(1.0f, takeoffF - pushF);
  playbackRate = timeWarpEnabled ? ClampF((pushFrames / 100.0f) / pushDur, 0.85f, 2.5f) : 1.0f;

  state = MotorState::PUSH_OFF;
  stateTime = 0.0f;
  const bool isPowerDive = (arch == Archetype::COLLAPSE_SAVE ||
                            arch == Archetype::POWER_DIVE_LOW ||
                            arch == Archetype::POWER_DIVE_MID ||
                            arch == Archetype::POWER_DIVE_HIGH);
  const float snapBlend = (!plan.isBallistic)
      ? 0.11f
      : ((isPowerDive || plan.isPenalty) ? 0.11f : 0.14f);
  TransitionClip(cid, pushF, snapBlend);
}

void KeeperV2Motor::StepLocomotion(float dt, const StanceTarget &stanceTarget, bool preserveState, float speedCap) {
  const blunted::Vector3 &targetPos = stanceTarget.pos;
  const float targetYaw = stanceTarget.yaw;
  const bool rushing = stanceTarget.rushing;
  isRushing1v1 = rushing && !preserveState;
  const float diffX = targetPos.coords[0] - pos.coords[0];
  const float diffY = targetPos.coords[1] - pos.coords[1];
  const float dist = Len2D(diffX, diffY);
  const bool isMoving = (state == MotorState::SHUFFLE || state == MotorState::JOG);

  const float moveDirX = (dist > 1e-4f) ? (diffX / dist) : 0.0f;
  const float moveDirY = (dist > 1e-4f) ? (diffY / dist) : 0.0f;
  const float cosY = std::cos(-yaw);
  const float sinY = std::sin(-yaw);
  const float localLat = moveDirX * cosY - moveDirY * sinY;
  const float localFwd = -moveDirX * sinY - moveDirY * cosY;
  const float absLat = std::fabs(localLat);
  const float absFwd = std::fabs(localFwd);
  const bool isPureLateral = (!rushing) && (absLat > absFwd * 2.35f);
  const float startThresh = rushing ? 0.14f : (isPureLateral ? 0.26f : 0.52f);
  const float moveThresh = isMoving ? 0.08f : startThresh;

  // Only spin root yaw quickly while feet are actually stepping/shuffling; when planted in stationary
  // idle, rotate very gently so cleats never visibly skate in a circle on the turf (torso + head IK track the ball).
  const float yawRate = rushing ? 12.0f : ((dist > moveThresh) ? 9.0f : 2.2f);
  yaw = LerpAngle(yaw, targetYaw, ClampF(dt * yawRate, 0.0f, 1.0f));
  locoClipLockT_ = std::max(0.0f, locoClipLockT_ - dt);

  if (dist > moveThresh) {
    if (absLat > 0.08f) {
      lastLatSign_ = (localLat >= 0.0f) ? 1 : -1;
    }
    locoModeIsJog_ = true;

    const float estSpd = Len2D(vel.coords[0], vel.coords[1]);
    const float rushMax = (rushing && stanceTarget.maxSpeed > 0.1f) ? stanceTarget.maxSpeed : kJogMaxSpeed;
    const bool useCrispSidestep = isPureLateral && (dist > 0.40f || estSpd > 1.75f);
    const std::string desiredClip = PickLocomotionClip(localLat, localFwd, !useCrispSidestep,
                                                       std::max(estSpd, rushing ? rushMax : dist * 4.5f));
    const float desiredNat = clips_ ? std::max(0.5f, clips_->GetEntry(desiredClip).naturalSpeed) : 2.05f;

    // Match pure lateral speed to sidestep's 2.90 m/s stride (max 3.15 m/s instead of 4.10 m/s)
    // so feet stay planted on the grass with crisp athletic sidesteps instead of snowboarding.
    const float maxSpd = std::min(speedCap, isPureLateral ? 3.15f : rushMax);
    float desiredSpeed = 0.0f;
    if (rushing) {
      desiredSpeed = maxSpd;
    } else if (isPureLateral) {
      desiredSpeed = ClampF(dist * 3.6f + 1.25f, std::min(maxSpd, 1.85f), maxSpd);
    } else {
      const float minCruise = std::min(maxSpd, desiredNat * 0.96f);
      desiredSpeed = ClampF(dist * 5.6f + 1.15f, minCruise, maxSpd);
    }

    // Switch locomotion clip BEFORE advancing position so we never slide sideways in static "idle"
    // after standing up from a dive (removes the old 250 ms settlingFromRecover snowboard lock!).
    if (activeClipId != desiredClip && clips_) {
      const KeeperClipEntry &curEntry = clips_->GetEntry(activeClipId);
      const bool fromLoco = (curEntry.category == "sidestep" || curEntry.category == "jog");
      const bool allowSwitch = (!fromLoco) || (locoClipLockT_ <= 0.0f);
      if (allowSwitch) {
        float startF = 0.0f;
        if (fromLoco) {
          const float curLen = static_cast<float>(std::max(1, curEntry.frameCount - 1));
          const float nextLen = static_cast<float>(std::max(1, clips_->GetEntry(desiredClip).frameCount - 1));
          startF = FPosMod(activeFrame / curLen, 1.0f) * nextLen;
        } else if (desiredClip == "sidestep_l" || desiredClip == "sidestep_r") {
          startF = 6.0f;
        }
        TransitionClip(desiredClip, startF, fromLoco ? 0.18f : 0.14f);
        locoClipLockT_ = 0.20f;
      }
    }

    // Ramp speed up in sync with the initial blend into stepping so feet are already moving
    if (blendT_ < 1.0f) {
      const KeeperClipEntry &curE = clips_ ? clips_->GetEntry(activeClipId) : KeeperClipEntry();
      const bool isLocoNow = (curE.category == "sidestep" || curE.category == "jog");
      desiredSpeed *= isLocoNow ? (0.40f + 0.60f * blendT_) : 0.25f;
    }

    desiredSpeed = std::min(desiredSpeed, dist / std::max(dt, 0.01f));
    const blunted::Vector3 desiredV(moveDirX * desiredSpeed, moveDirY * desiredSpeed, 0.0f);
    vel = LerpVec3(vel, desiredV, ClampF(dt * (rushing ? 18.0f : 15.0f), 0.0f, 1.0f));
    pos += vel * dt;

    const float curSpeed = Len2D(vel.coords[0], vel.coords[1]);
    const MotorState desiredState = isPureLateral ? MotorState::SHUFFLE : MotorState::JOG;
    if (!preserveState) {
      state = desiredState;
    }

    const float natSpd = clips_ ? std::max(0.8f, clips_->GetEntry(activeClipId).naturalSpeed) : 2.2f;
    const float minRate = (activeClipId == "jog_strafe_l" || activeClipId == "jog_strafe_r" ||
                           activeClipId == "sidestep_l" || activeClipId == "sidestep_r") ? 0.90f : 0.50f;
    const float speedRatio = ClampF(curSpeed / natSpd, minRate, 1.75f);
    activeFrame += dt * 100.0f * speedRatio;
  } else {
    locoModeIsJog_ = false;
    vel = LerpVec3(vel, blunted::Vector3(0.0f, 0.0f, 0.0f), ClampF(dt * 36.0f, 0.0f, 1.0f));
    if (vel.GetLength() < 0.2f) {
      vel = blunted::Vector3(0.0f, 0.0f, 0.0f);
    }
    pos += vel * dt;
    const std::string idleClip = (stanceTarget.relaxed && clips_ && clips_->FindEntry("idle_relaxed"))
                                     ? "idle_relaxed"
                                     : "idle";
    const float idleBlend = stanceTarget.relaxed ? 0.30f : 0.22f;
    if (!preserveState && (state != MotorState::SET_STANCE || activeClipId != idleClip)) {
      state = MotorState::SET_STANCE;
      TransitionClip(idleClip, 0.0f, idleBlend);
    } else if (preserveState && activeClipId != idleClip) {
      TransitionClip(idleClip, 0.0f, idleBlend);
    }
    activeFrame += dt * 100.0f;
  }
}

std::string KeeperV2Motor::PickLocomotionClip(float localLat, float localFwd, bool isJog, float speed) const {
  const bool sideL = (lastLatSign_ >= 0);
  if (!isJog) return sideL ? "sidestep_l" : "sidestep_r";
  const float absLat = std::fabs(localLat);
  const float absFwd = std::fabs(localFwd);
  if (localFwd < 0.0f) {
    if (absLat < absFwd * 0.48f) return "jog_back";
    if (absLat <= absFwd * 1.85f) return sideL ? "jog_back_diag_l" : "jog_back_diag_r";
    return sideL ? "jog_strafe_l" : "jog_strafe_r";
  } else {
    if (absLat < absFwd * 0.48f) return (speed > 4.25f) ? "sprint_fwd" : "run_fwd";
    if (absLat <= absFwd * 1.85f) return sideL ? "jog_fwd_diag_l" : "jog_fwd_diag_r";
    return sideL ? "jog_strafe_l" : "jog_strafe_r";
  }
}

void KeeperV2Motor::StepPushoff(float dt) {
  const KeeperClipEntry &rec = clips_->GetEntry(activeClipId);
  const float takeoffF = static_cast<float>(rec.takeoff);
  const float pushDur = std::max(0.03f, plan.pushoffDur);
  const blunted::Vector3 &lv = plan.launchVel;

  const float ramp = ClampF(stateTime / pushDur, 0.0f, 1.0f);
  const float easePush = 0.22f + 0.78f * std::sqrt(ramp);
  yaw = LerpAngle(yaw, plan.diveYaw, ClampF(dt * 14.0f, 0.0f, 1.0f));
  const float pushScale = (static_cast<int>(plan.archetype) >= static_cast<int>(Archetype::POWER_DIVE_LOW)) ? 0.70f : 0.36f;
  vel = blunted::Vector3(lv.coords[0] * pushScale * easePush, lv.coords[1] * pushScale * easePush, 0.0f);
  pos += vel * dt;
  activeFrame += dt * 100.0f * playbackRate;

  if (stateTime >= pushDur || activeFrame >= takeoffF) {
    const float touchF = (rec.touch >= 0) ? static_cast<float>(rec.touch) : 40.0f;
    const float remTime = std::max(0.14f, plan.tArrival - timeSincePlan);
    const float remFrames = std::max(4.0f, touchF - activeFrame);
    const bool fastWarp = (plan.archetype == Archetype::POWER_DIVE_LOW ||
                           plan.archetype == Archetype::COLLAPSE_SAVE ||
                           plan.archetype == Archetype::RUSH_SMOTHER);
    const float maxRate = (!plan.isBallistic) ? 1.55f : (fastWarp ? 2.35f : 2.15f);
    const float minRate = plan.isBallistic ? 0.90f : 0.65f;
    playbackRate = timeWarpEnabled ? ClampF((remFrames / 100.0f) / remTime, minRate, maxRate) : 1.0f;

    if (plan.isBallistic) {
      state = MotorState::AIRBORNE;
      stateTime = 0.0f;
      airTime = 0.0f;
      vel = lv;
      airZStart = plan.pelvisZ0;
      airPelvisZ = airZStart;
    } else {
      state = MotorState::LANDING_SKID;
      stateTime = 0.0f;
      vel = blunted::Vector3(lv.coords[0] * 0.35f, lv.coords[1] * 0.35f, 0.0f);
    }
  }
}

void KeeperV2Motor::StepAirborne(float dt) {
  const KeeperClipEntry &rec = clips_->GetEntry(activeClipId);
  const float landingF = static_cast<float>(rec.landing);
  const float touchF = (rec.touch >= 0) ? static_cast<float>(rec.touch) : 50.0f;
  const Archetype arch = plan.archetype;
  const float gUp = plan.diveGUp;
  const float gDown = plan.diveGDown;

  airTime += dt;
  float gEff = gUp;
  if (vel.coords[2] <= 0.0f) {
    gEff = (activeFrame >= touchF - 4.0f) ? gDown : LerpF(gUp, gDown, 0.35f);
  }
  vel.coords[2] -= gEff * dt;
  if (vel.coords[2] < 0.0f && arch == Archetype::POWER_DIVE_HIGH) {
    const float postApexDrag = std::max(0.0f, 1.0f - 0.55f * dt);
    vel.coords[0] *= postApexDrag;
    vel.coords[1] *= postApexDrag;
  }
  pos.coords[0] += vel.coords[0] * dt;
  pos.coords[1] += vel.coords[1] * dt;
  airPelvisZ += vel.coords[2] * dt;

  if (activeFrame >= touchF) {
    const float landRate = plan.isPenalty ? 1.28f : 1.18f;
    playbackRate = LerpF(playbackRate, landRate, ClampF(dt * 8.0f, 0.0f, 1.0f));
  }
  const float nextF = activeFrame + dt * 100.0f * playbackRate;
  activeFrame = std::min(nextF, landingF);

  const float landPelvisZ = (arch == Archetype::SET_CATCH_TOP ||
                             arch == Archetype::TIP_OVER ||
                             arch == Archetype::CROSS_CLAIM) ? 0.78f : 0.20f;

  const bool touchedTurf = (airPelvisZ <= landPelvisZ && vel.coords[2] <= 0.0f && airTime > 0.12f);
  if (touchedTurf || airTime > 1.15f) {
    const float curClipZ = kRestPelvisZ + clips_->SamplePoseLocal(activeClipId, activeFrame).bones[kBonePlayer].pos.coords[2];
    skidZOffset_ = airPelvisZ - curClipZ;
    airPelvisZ = landPelvisZ;
    const float impactVz = std::fabs(vel.coords[2]);
    const float impactKeep = ClampF(1.0f - impactVz * 0.055f, 0.62f, 0.88f);
    vel.coords[0] *= impactKeep;
    vel.coords[1] *= impactKeep;
    vel.coords[2] = 0.0f;
    state = MotorState::LANDING_SKID;
    stateTime = 0.0f;
    playbackRate = 1.0f;
  }
}

void KeeperV2Motor::StepLandingSkid(float dt) {
  const KeeperClipEntry &rec = clips_->GetEntry(activeClipId);
  const float getupF = static_cast<float>(rec.getup);
  const int rawEnd = std::max(1, rec.frameCount - 1);
  const float endF = static_cast<float>((rec.endFrame > 0 && rec.endFrame < rawEnd) ? rec.endFrame : rawEnd);

  const float hspeed = Len2D(vel.coords[0], vel.coords[1]);
  if (hspeed > 0.02f) {
    const float nextS = std::max(0.0f, hspeed - grassFriction * dt);
    const float sc = nextS / hspeed;
    vel.coords[0] *= sc;
    vel.coords[1] *= sc;
  } else {
    vel = blunted::Vector3(0.0f, 0.0f, 0.0f);
  }
  pos.coords[0] += vel.coords[0] * dt;
  pos.coords[1] += vel.coords[1] * dt;

  const float touchF = (rec.touch >= 0) ? static_cast<float>(rec.touch) : 0.0f;
  const bool isGroundedCatch = !plan.isBallistic;
  if (isGroundedCatch && touchF > 0.0f && activeFrame < touchF) {
    activeFrame = std::min(endF, activeFrame + dt * 100.0f * playbackRate);
  } else {
    playbackRate = LerpF(playbackRate, 1.0f, ClampF(dt * 8.0f, 0.0f, 1.0f));
    activeFrame = std::min(endF, activeFrame + dt * 100.0f * playbackRate);
  }

  const Archetype arch = plan.archetype;
  if (arch == Archetype::REFLEX_FOOT_BLOCK || (arch == Archetype::PARRY_CLOSE && activeClipId == "idle")) {
    if (stateTime >= 0.42f) {
      plan = SavePlan();
      if (holdBallAfterRecover_) {
        holdBallAfterRecover_ = false;
        state = MotorState::HOLDING_BALL;
        stateTime = 0.0f;
        vel = blunted::Vector3(0.0f, 0.0f, 0.0f);
        TransitionClip("idle_ball", 0.0f, 0.26f);
      } else {
        state = MotorState::SET_STANCE;
        stateTime = 0.0f;
      }
    }
    return;
  }

  if (IsStandingCatchClip(activeClipId) && !holdBallAfterRecover_) {
    const float missCutoffF = (touchF > 0.0f) ? (touchF + 8.0f) : 36.0f;
    if (activeFrame >= missCutoffF) {
      AbortMissedCatch(0.20f);
      return;
    }
  }

  if (activeFrame >= getupF || activeFrame >= endF - 0.5f) {
    state = MotorState::RECOVER;
    stateTime = 0.0f;
    vel = blunted::Vector3(0.0f, 0.0f, 0.0f);
    if (rec.needsGetup) {
      TransitionClip("getup_front", 0.0f, 0.22f);
    }
  }
}

void KeeperV2Motor::StepRecover(float dt, const blunted::Vector3 &ballPos) {
  if (IsStandingCatchClip(activeClipId) && !holdBallAfterRecover_) {
    AbortMissedCatch(0.20f);
    return;
  }
  const KeeperClipEntry &rec = clips_->GetEntry(activeClipId);
  const int rawEnd = std::max(1, rec.frameCount - 1);
  const float endF = static_cast<float>((rec.endFrame > 0 && rec.endFrame < rawEnd) ? rec.endFrame : rawEnd);
  vel = LerpVec3(vel, blunted::Vector3(0.0f, 0.0f, 0.0f), ClampF(dt * 12.0f, 0.0f, 1.0f));
  pos += vel * dt;
  const float recSpeed = urgentRecover ? 1.38f : 1.0f;
  activeFrame = std::min(endF, activeFrame + dt * 100.0f * recSpeed);

  if (holdBallAfterRecover_) {
    if (activeFrame > endF * 0.55f) {
      yaw = LerpAngle(yaw, ClampF(yaw, -0.45f, 0.45f), ClampF(dt * 5.0f, 0.0f, 1.0f));
    }
  } else {
    const float lx = ballPos.coords[0] - pos.coords[0];
    const float ly = ballPos.coords[1] - pos.coords[1];
    if (lx * lx + ly * ly > 0.04f && activeFrame > endF * 0.45f) {
      yaw = LerpAngle(yaw, ClampF(std::atan2(lx, -ly), -1.15f, 1.15f), ClampF(dt * 4.2f, 0.0f, 1.0f));
    }
  }

  if (activeFrame >= endF - 0.5f) {
    plan = SavePlan();
    if (holdBallAfterRecover_) {
      holdBallAfterRecover_ = false;
      state = MotorState::HOLDING_BALL;
      stateTime = 0.0f;
      vel = blunted::Vector3(0.0f, 0.0f, 0.0f);
      TransitionClip("idle_ball", 0.0f, 0.32f);
    } else {
      state = MotorState::SET_STANCE;
      stateTime = 0.0f;
      locoClipLockT_ = 0.0f;
      TransitionClip("idle", 0.0f, 0.22f);
    }
  }
}

void KeeperV2Motor::StepDistribute(float dt) {
  distributeJustReleased = false;
  if (distributeStepOut_) {
    const float safeY = kGoalLineY - kDistributeSafeLineMargin;
    const float lx = distributeTarget.coords[0] - pos.coords[0];
    const float ly = distributeTarget.coords[1] - pos.coords[1];
    const float stepYaw = (lx * lx + ly * ly > 0.04f) ? ClampF(std::atan2(lx, -ly), -0.42f, 0.42f) : 0.0f;
    yaw = LerpAngle(yaw, stepYaw, ClampF(dt * 10.0f, 0.0f, 1.0f));
    blunted::Vector3 stepDir(std::sin(yaw), -std::cos(yaw), 0.0f);
    if (stepDir.coords[1] > -0.75f) {
      stepDir = blunted::Vector3(stepDir.coords[0] * 0.4f, -1.0f, 0.0f);
      stepDir.Normalize(blunted::Vector3(0.0f, -1.0f, 0.0f));
    }
    vel = LerpVec3(vel, stepDir * kDistributeStepOutSpeed, ClampF(dt * 14.0f, 0.0f, 1.0f));
    pos.coords[0] += vel.coords[0] * dt;
    pos.coords[1] += vel.coords[1] * dt;
    const float natSpd = clips_ ? std::max(0.8f, clips_->GetEntry(activeClipId).naturalSpeed) : 3.95f;
    const float spdRatio = ClampF(Len2D(vel.coords[0], vel.coords[1]) / natSpd, 0.55f, 1.35f);
    activeFrame += dt * 100.0f * spdRatio;
    if (pos.coords[1] <= safeY || stateTime > 1.2f) {
      BeginDistributeThrow();
    }
    return;
  }

  const KeeperClipEntry &rec = clips_->GetEntry(activeClipId);
  const float touchF = (rec.touch >= 0) ? static_cast<float>(rec.touch) : 74.0f;
  const float endF = static_cast<float>(std::max(1, rec.frameCount - 1));

  const float lx = distributeTarget.coords[0] - pos.coords[0];
  const float ly = distributeTarget.coords[1] - pos.coords[1];
  if (!distributeReleased && lx * lx + ly * ly > 0.04f) {
    const float targetYaw = ClampF(std::atan2(lx, -ly), -kDistributeMaxYaw, kDistributeMaxYaw);
    yaw = LerpAngle(yaw, targetYaw, ClampF(dt * 8.0f, 0.0f, 1.0f));
  }

  // Match original 100 Hz clip pacing (1.0x) so release timing aligns exactly with extension,football.
  activeFrame = std::min(endF, activeFrame + dt * 100.0f);
  const blunted::Vector3 curR = clips_->SampleAuthoredRoot(activeClipId, activeFrame);
  const float dlx = curR.coords[0] - distributePrevRootX_;
  const float dly = curR.coords[1] - distributePrevRootY_;
  distributePrevRootX_ = curR.coords[0];
  distributePrevRootY_ = curR.coords[1];
  const blunted::Quaternion rotQ = QuatFromAxisAngle(blunted::Vector3(0.0f, 0.0f, 1.0f), yaw);
  const blunted::Vector3 deltaW = rotQ * blunted::Vector3(dlx, dly, 0.0f);
  pos.coords[0] += deltaW.coords[0];
  pos.coords[1] += deltaW.coords[1];
  vel = deltaW * (1.0f / std::max(dt, 0.01f));

  if (!distributeReleased && activeFrame >= touchF) {
    distributeReleased = true;
    distributeJustReleased = true;
  }

  if (activeFrame >= endF - 0.5f) {
    vel = blunted::Vector3(0.0f, 0.0f, 0.0f);
    state = MotorState::SET_STANCE;
    stateTime = 0.0f;
    locoClipLockT_ = 0.22f;
    TransitionClip("idle", 0.0f, 0.28f);
  }
}

void KeeperV2Motor::TransitionClip(const std::string &nextId, float startFrame, float blendDur) {
  if (!clips_) return;
  prevPose_ = hasLastPoseLocal_ ? lastPoseLocal_ : clips_->SamplePoseLocal(activeClipId, activeFrame);
  activeClipId = nextId;
  activeFrame = startFrame;
  blendDur_ = std::max(0.02f, blendDur);
  blendT_ = 0.0f;
}

KeeperPose KeeperV2Motor::BuildWorldPose(const KeeperPose &localPose) const {
  KeeperPose out = localPose;
  const blunted::Vector3 &lp = localPose.bones[kBonePlayer].pos;
  const blunted::Quaternion rotQ = QuatFromAxisAngle(blunted::Vector3(0.0f, 0.0f, 1.0f), yaw);
  const blunted::Vector3 worldSway = rotQ * blunted::Vector3(lp.coords[0], lp.coords[1], 0.0f);
  out.bones[kBonePlayer].pos = blunted::Vector3(pos.coords[0] + worldSway.coords[0],
                                                pos.coords[1] + worldSway.coords[1],
                                                lp.coords[2]);
  out.bones[kBonePlayer].rot = rotQ;
  return out;
}

} // namespace keeper_v2
