#ifndef _HPP_KEEPER_V2_MOTOR
#define _HPP_KEEPER_V2_MOTOR

#include <cstdint>
#include <string>

#include "base/math/vector3.hpp"
#include "keeper_v2_brain.hpp"
#include "keeper_v2_clips.hpp"

namespace keeper_v2 {

enum class MotorState : uint8_t {
  SET_STANCE = 0,
  SHUFFLE = 1,
  REACT_WAIT = 2,
  PUSH_OFF = 3,
  AIRBORNE = 4,
  LANDING_SKID = 5,
  RECOVER = 6,
  HOLDING_BALL = 7,
  JOG = 8,
  APPROACH = 9,
  DISTRIBUTE = 10
};

enum class DistributeKind : uint8_t {
  kRoll = 0,
  kOverhand = 1,
  kDropKick = 2
};

class KeeperV2Motor {
public:
  static constexpr float kGrassSkidFriction = 11.5f;
  static constexpr float kRestPelvisZ = 0.96f;
  static constexpr float kShuffleMaxSpeed = 2.90f;
  static constexpr float kJogMaxSpeed = 4.85f;
  static constexpr float kDistributeSafeLineMargin = 0.95f;
  static constexpr float kDistributeMaxYaw = 1.396f;
  static constexpr float kDistributeStepOutSpeed = 2.45f;

  KeeperV2Motor() = default;

  void Setup(const KeeperV2Clips *clipLib);
  void ResetAt(const blunted::Vector3 &startPos, float startYaw = 0.0f);
  void ResetAtBlendingFrom(const blunted::Vector3 &startPos, float startYaw,
                           const KeeperPose &fromLocalPose, float blendDur = 0.28f);
  void ReturnToStanceSmooth(float blendDur = 0.26f);

  bool CanCommitNow() const;
  void CommitPlan(const SavePlan &newPlan);
  void CancelPendingPlan();
  void AbortMissedCatch(float blendDur = 0.20f);
  void EnterHoldingBall();
  void SetHoldMoveInput(const blunted::Vector3 &moveLocal, bool sprinting);

  static bool IsStandingCatchClip(const std::string &clipId);
  bool IsInStandingCatch() const;
  bool IsActionActive() const;
  bool IsDistributeWindup() const;
  void StartDistribute(const blunted::Vector3 &targetPos, DistributeKind kind);

  float GetTimeToImpact() const;

  // Advances FSM + physics by dt (0.01s) and returns the blended goal-local pose (root XY in pos, sway in bones[0].pos).
  KeeperPose Step(float dt,
                  const StanceTarget &stanceTarget,
                  const blunted::Vector3 &ballPos,
                  const blunted::Vector3 &ballVel = blunted::Vector3(0.0f, 0.0f, 0.0f),
                  float ballSpinZ = 0.0f);

  // Public live state (goal-local coordinates: +X left, -Y forward toward pitch, +Z up)
  blunted::Vector3 pos{0.0f, kGoalLineY - 0.14f, 0.0f};
  blunted::Vector3 vel{0.0f, 0.0f, 0.0f};
  float yaw = 0.0f;
  MotorState state = MotorState::SET_STANCE;
  float stateTime = 0.0f;

  std::string activeClipId = "idle";
  float activeFrame = 0.0f;
  float playbackRate = 1.0f;
  float currentBodyPitchRad = 0.0f;

  SavePlan plan;
  float timeSincePlan = 0.0f;
  float airTime = 0.0f;
  float airZStart = 0.84f;
  float airPelvisZ = 0.84f;
  float peakHorizSpeed = 0.0f;
  float totalDiveDist = 0.0f;
  blunted::Vector3 diveStartPos{0.0f, 0.0f, 0.0f};

  bool urgentRecover = false;
  bool isRushing1v1 = false;
  blunted::Vector3 distributeTarget{0.0f, 0.0f, 0.0f};
  bool distributeReleased = false;
  bool distributeJustReleased = false;
  DistributeKind distributeKind = DistributeKind::kRoll;

  // Tunables
  float grassFriction = kGrassSkidFriction;
  bool motionWarpEnabled = true;
  bool timeWarpEnabled = true;
  bool bodyPitchAdaptEnabled = true;

  const KeeperPose &GetLastPoseLocal() const { return lastPoseLocal_; }
  const KeeperPose &GetLastPoseWorld() const { return lastPoseWorld_; }
  bool IsHoldingAfterRecover() const { return holdBallAfterRecover_; }
  bool IsBlending() const { return blendT_ < 0.999f; }

private:
  blunted::Vector3 SanitizeDistributeTarget(const blunted::Vector3 &targetPos) const;
  void BeginDistributeThrow();
  void ReplanForApexTakeoff(const blunted::Vector3 &ballPos, const blunted::Vector3 &ballVel, float ballSpinZ);
  void BeginActionFromPlan();
  void StepLocomotion(float dt, const StanceTarget &stanceTarget, bool preserveState, float speedCap = 99.0f);
  std::string PickLocomotionClip(float localLat, float localFwd, bool isJog, float speed) const;
  void StepPushoff(float dt);
  void StepAirborne(float dt);
  void StepLandingSkid(float dt);
  void StepRecover(float dt, const blunted::Vector3 &ballPos);
  void StepDistribute(float dt);
  void TransitionClip(const std::string &nextId, float startFrame, float blendDur);
  KeeperPose BuildWorldPose(const KeeperPose &localPose) const;

  const KeeperV2Clips *clips_ = nullptr;
  KeeperPose prevPose_;
  KeeperPose lastPoseLocal_;
  KeeperPose lastPoseWorld_;
  bool hasLastPoseLocal_ = false;
  float blendT_ = 1.0f;
  float blendDur_ = 0.14f;
  float skidZOffset_ = 0.0f;
  bool holdBallAfterRecover_ = false;
  bool locoModeIsJog_ = false;
  float locoClipLockT_ = 0.0f;
  int lastLatSign_ = 1;
  float distributePrevRootX_ = 0.0f;
  float distributePrevRootY_ = 0.0f;
  bool distributeStepOut_ = false;
  std::string distributeClipId_ = "throw_roll";
  blunted::Vector3 holdMoveInputLocal_{0.0f, 0.0f, 0.0f};
  bool holdSprint_ = false;
};

} // namespace keeper_v2

#endif
