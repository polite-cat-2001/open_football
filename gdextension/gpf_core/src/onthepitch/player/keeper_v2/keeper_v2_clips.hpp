#ifndef _HPP_KEEPER_V2_CLIPS
#define _HPP_KEEPER_V2_CLIPS

#include <array>
#include <string>
#include <unordered_map>
#include <vector>

#include "base/math/quaternion.hpp"
#include "base/math/vector3.hpp"
#include "utils/animation.hpp"

class AnimCollection;

namespace keeper_v2 {

enum KeeperBone : int {
  kBonePlayer = 0,
  kBoneBody = 1,
  kBoneMiddle = 2,
  kBoneNeck = 3,
  kBoneLeftShoulder = 4,
  kBoneLeftElbow = 5,
  kBoneRightShoulder = 6,
  kBoneRightElbow = 7,
  kBoneLeftThigh = 8,
  kBoneLeftKnee = 9,
  kBoneLeftAnkle = 10,
  kBoneRightThigh = 11,
  kBoneRightKnee = 12,
  kBoneRightAnkle = 13,
  kBoneCount = 14
};

struct KeeperBoneTransform {
  blunted::Vector3 pos;
  blunted::Quaternion rot;
};

struct KeeperPose {
  std::array<KeeperBoneTransform, kBoneCount> bones;
};

struct KeeperClipEntry {
  std::string id;
  std::string matchPattern;
  std::string category;
  bool mirror = false;
  int diveSign = 0;
  bool loop = false;
  bool halfCycle = false;
  int pushoff = 0;
  int takeoff = 0;
  int touch = -1;
  int landing = 0;
  int getup = 0;
  int endFrame = 0; // 0 = play through frameCount - 1; >0 = stop clip cleanly here before blending to idle/idle_ball
  bool isCatch = false;
  bool needsGetup = false;
  float bodyPitchBiasDeg = 0.0f;
  float naturalSpeed = 0.0f;

  // Bound AnimCollection runtime state
  int animId = -1;
  int animIdMirror = -1;
  const blunted::Animation *anim = nullptr;
  const blunted::Animation *animMirror = nullptr;
  int halfLen = 1;
  int frameCount = 1;
  blunted::Vector3 root0;
  blunted::Vector3 rootTakeoff;
  blunted::Vector3 rootLanding;
  blunted::Vector3 rootEnd;
  std::array<const blunted::NodeAnimation *, kBoneCount> boneTracks{};
  std::array<const blunted::NodeAnimation *, kBoneCount> boneTracksMirror{};
};

class KeeperV2Clips {
public:
  KeeperV2Clips();

  bool BindAnimCollection(const AnimCollection &collection);

  bool IsBound() const { return bound_; }
  int GetClipCount() const { return static_cast<int>(orderedIds_.size()); }
  int GetResolvedCount() const { return resolvedCount_; }
  std::vector<std::string> GetUnresolvedIds() const;
  const std::vector<std::string> &GetOrderedIds() const { return orderedIds_; }

  const KeeperClipEntry *FindEntry(const std::string &clipId) const;
  const KeeperClipEntry &GetEntry(const std::string &clipId) const;

  // Samples a clip with linear XY drift stripped (matching scripts/keeper_v2/keeper_v2_clips.gd).
  KeeperPose SamplePoseLocal(const std::string &clipId, float frameF) const;

  // Samples the authored root (player bone) position at frameF.
  blunted::Vector3 SampleAuthoredRoot(const std::string &clipId, float frameF) const;

  static KeeperPose BlendPoses(const KeeperPose &poseA, const KeeperPose &poseB, float alpha);
  static KeeperPose NeutralPose();

  static const char *BoneName(int boneIdx);
  static blunted::Vector3 BoneRestOffset(int boneIdx);
  static int BoneParent(int boneIdx);

private:
  void BuildDefaultRegistry();

  bool bound_ = false;
  int resolvedCount_ = 0;
  std::vector<std::string> orderedIds_;
  std::unordered_map<std::string, KeeperClipEntry> entries_;
  KeeperClipEntry fallbackEntry_;
};

} // namespace keeper_v2

#endif
