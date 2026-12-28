#ifndef _HPP_KEEPER_V2_CONTACT
#define _HPP_KEEPER_V2_CONTACT

#include <cstdint>

#include "base/math/vector3.hpp"
#include "keeper_v2_clips.hpp"

namespace keeper_v2 {

class KeeperV2Motor;

enum class ContactPart : uint8_t {
  NONE = 0,
  HAND = 1,
  FINGERTIP = 2,
  BODY = 3,
  FOOT = 4
};

struct KeeperSkeletonFK {
  blunted::Vector3 leftShoulder;
  blunted::Vector3 rightShoulder;
  blunted::Vector3 leftElbow;
  blunted::Vector3 rightElbow;
  blunted::Vector3 leftPalm;
  blunted::Vector3 rightPalm;
  blunted::Vector3 body;
  blunted::Vector3 middle;
  blunted::Vector3 neck;
  blunted::Vector3 leftThigh;
  blunted::Vector3 rightThigh;
  blunted::Vector3 leftKnee;
  blunted::Vector3 rightKnee;
  blunted::Vector3 leftBoot;
  blunted::Vector3 rightBoot;
};

struct ContactContext {
  bool isCatch = false;
  bool isLob = false;
  bool isTipOver = false;
  bool allowCatch = true; // false outside penalty box or on intentional backpass
};

struct ContactResult {
  bool hit = false;
  bool caught = false;
  bool poweredThrough = false;
  bool lobDeflectIn = false;
  ContactPart part = ContactPart::NONE;
  blunted::Vector3 hitPos{0.0f, 0.0f, 0.0f};
  blunted::Vector3 newVel{0.0f, 0.0f, 0.0f};
};

class KeeperV2Contact {
public:
  // Computes the 15 anatomical FK positions from a goal-local world KeeperPose (with height scale zMult).
  static KeeperSkeletonFK ComputeSkeletonFK(const KeeperPose &worldPose, float zMultiplier = 1.0f);

  // Applies anatomical Arm IK & trailing-leg Foot Save reach (mirroring keeper_v2_ik.gd) onto FK joints
  // strictly bounded by real limb lengths and never cheating on wrong penalty guesses.
  static void ApplyAnatomicalIkReach(KeeperSkeletonFK &fk,
                                     const KeeperV2Motor &motor,
                                     const blunted::Vector3 &ballLocal,
                                     const blunted::Vector3 &ballVelLocal,
                                     bool ballHeld,
                                     float zMultiplier = 1.0f);

  // Tests swept ball segment [prevPos, curPos] against all 14-bone capsules & resolves catch/parry/tip/rebound.
  static ContactResult CheckAndResolve(const blunted::Vector3 &prevPos,
                                       const blunted::Vector3 &curPos,
                                       const blunted::Vector3 &ballVel,
                                       const KeeperSkeletonFK &fk,
                                       const ContactContext &ctx,
                                       float gkSkill);
};

} // namespace keeper_v2

#endif
