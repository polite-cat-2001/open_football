#ifndef _HPP_KEEPER_V2_IK
#define _HPP_KEEPER_V2_IK

#include <array>

#include "base/math/quaternion.hpp"
#include "base/math/vector3.hpp"
#include "keeper_v2_clips.hpp"
#include "keeper_v2_contact.hpp"

namespace keeper_v2 {

class KeeperV2Motor;

struct KeeperIkState {
  float headWeight = 0.85f;

  // Post-catch smooth cushion blend: avoids 1-frame teleport when IK hands at catch point
  // hand over to the clip's natural cradle pose on the very next tick (ballHeld=true).
  bool catchBlendActive = false;
  float catchBlendT = 0.0f;
  float catchBlendDur = 0.24f;
  blunted::Vector3 catchOffsetInBody{0.0f, 0.0f, 0.0f};

  // Post-deflection follow-through latch: when a parry flips ballVel.y negative, keep decaying
  // smoothly from the real contact point instead of snapping back to stale planTarget.
  bool deflectLatchActive = false;
  bool deflectFinished = false;
  float deflectLatchT = 0.0f;
  float deflectLatchDur = 0.16f;
  blunted::Vector3 deflectTargetLocal{0.0f, 0.0f, 0.0f};
  blunted::Vector3 deflectTargetL{0.0f, 0.0f, 0.0f};
  blunted::Vector3 deflectTargetR{0.0f, 0.0f, 0.0f};
  bool deflectHasExactPalms = false;
  float deflectStartW = 0.0f;
  float deflectLeftW = 0.0f;
  float deflectRightW = 0.0f;

  // Temporal stability state: prevents multi-bend flicker, primary-arm flip-flops, and 1-tick snaps.
  bool hasSmoothTarget = false;
  blunted::Vector3 smoothTargetBall{0.0f, 0.0f, 0.0f};
  bool hasPrimarySide = false;
  bool prevPrimaryLeft = false;
  float smoothLeftW = 0.0f;
  float smoothRightW = 0.0f;
  blunted::Vector3 smoothReachBoost{0.0f, 0.0f, 0.0f};
  bool hasPrevArmPose = false;
  float armDampCooldown = 0.0f;
  std::array<blunted::Quaternion, 5> prevArmLocalRot{};

  void Reset() {
    headWeight = 0.85f;
    catchBlendActive = false;
    catchBlendT = 0.0f;
    deflectLatchActive = false;
    deflectFinished = false;
    deflectLatchT = 0.0f;
    hasSmoothTarget = false;
    hasPrimarySide = false;
    prevPrimaryLeft = false;
    smoothLeftW = 0.0f;
    smoothRightW = 0.0f;
    smoothReachBoost = blunted::Vector3(0.0f, 0.0f, 0.0f);
    hasPrevArmPose = false;
    armDampCooldown = 0.0f;
  }
};

struct KeeperIkSolveResult {
  KeeperSkeletonFK fk;
  float armWeight = 0.0f;
  float leftArmWeight = 0.0f;
  float rightArmWeight = 0.0f;
  bool isCatch = false;
  bool footActive = false;
  blunted::Vector3 targetBallLocal{0.0f, 0.0f, 0.0f};
  blunted::Vector3 targetLeftPalm{0.0f, 0.0f, 0.0f};
  blunted::Vector3 targetRightPalm{0.0f, 0.0f, 0.0f};
  bool hasExactPalmTargets = false;
};

// Full-body analytical 2-bone Goalkeeper IK ported 1-to-1 from keeper_v2_ik.gd + keeper_arm_ik.gd.
// Modifies worldPoseLocal bone rotations in-place BEFORE KeeperV2Contact::CheckAndResolve and
// SyncPoseToHumanoid so physics collision and rendered gloves share the EXACT same skeleton (0 mm gap).
class KeeperV2Ik {
public:
  static KeeperIkSolveResult Solve(KeeperPose &worldPoseLocal,
                                   const KeeperV2Motor &motor,
                                   const blunted::Vector3 &ballLocal,
                                   const blunted::Vector3 &ballVelLocal,
                                   bool ballHeld,
                                   float zMultiplier,
                                   float dt,
                                   KeeperIkState &ioState);

  // Latch exact caught palm midpoint in body-local space at the moment of catch so the next ticks
  // cushion smoothly from the catch point into the animation's natural hold cradle (0 mm snap).
  static void NotifyCatch(const KeeperPose &worldPoseLocal,
                          const blunted::Vector3 &caughtPalmMidLocal,
                          float zMultiplier,
                          KeeperIkState &ioState);

  // Latch exact deflection target & weights at the moment of parry so the arms decay smoothly
  // instead of jerking when ballVel.y flips sign.
  static void NotifyDeflect(const KeeperIkSolveResult &lastIk, KeeperIkState &ioState);
};

} // namespace keeper_v2

#endif
