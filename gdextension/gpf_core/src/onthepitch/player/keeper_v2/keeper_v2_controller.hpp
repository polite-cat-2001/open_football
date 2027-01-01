#ifndef _HPP_KEEPER_V2_CONTROLLER
#define _HPP_KEEPER_V2_CONTROLLER

#include <cstdint>
#include <memory>

#include "../../../hid/ihidevice.hpp"
#include "base/math/vector3.hpp"
#include "keeper_v2_brain.hpp"
#include "keeper_v2_clips.hpp"
#include "keeper_v2_contact.hpp"
#include "keeper_v2_ik.hpp"
#include "keeper_v2_motor.hpp"
#include "keeper_v2_telemetry.hpp"

class Match;
class Player;
class Team;

namespace keeper_v2 {

class KeeperV2Controller {
public:
  KeeperV2Controller(Match *match, int teamID, const std::shared_ptr<KeeperV2Clips> &sharedClips);

  // Two-phase per-tick entry from Match::Process():
  // 1) SyncOwnershipForTick() runs BEFORE Team::Process() so Player::Process() sees this tick's
  //    authoritative owner (single owner per tick, zero 1-tick handoff lag).
  // 2) StepForTick() runs AFTER Team::Process() to advance KeeperV2 physics/contact/pose when active.
  void SyncOwnershipForTick();
  void StepForTick(int penaltyBeforeSetPiece, int penaltyTakerTeam);

  // Resets FSM and stance cleanly (kickoff, half-time side swap, shootout kick, GK change, rematch).
  void ResetToStance();

  // True when this controller currently owns the team's active GK (false when delegated to Humanoid).
  bool IsControlling(const Player *player) const;
  bool IsControllingActiveGk() const { return controllingNow_ && boundGk_ != nullptr; }

  Player *GetBoundKeeper() const { return boundGk_; }
  const KeeperV2Motor &GetMotor() const { return motor_; }
  const KeeperIkTelemetry &GetIkTelemetry() const { return ikTelemetry_; }
  void DisableIkTelemetry() { ikTelemetry_.active = false; }
  float GetDistributionChargeRatio() const;

  // Debug / test telemetry
  int GetDoubleCollisionGuardHits() const { return contactCount_; }

private:
  bool IsInDiveChain() const;
  bool ShouldControlKeeper(Player *gk, int side) const;
  bool IsInsideOwnPenaltyBox(const blunted::Vector3 &worldPos, int side, float margin = 0.0f) const;
  bool IsIntentionalFootBackpass(Player *gk) const;
  void LatchFreeKickWall(Team *team, int side);

  blunted::Vector3 WorldToLocalPos(const blunted::Vector3 &w, int side) const;
  blunted::Vector3 LocalToWorldPos(const blunted::Vector3 &l, int side) const;
  blunted::Vector3 WorldToLocalVec(const blunted::Vector3 &v, int side) const;
  blunted::Vector3 LocalToWorldVec(const blunted::Vector3 &v, int side) const;
  float WorldToLocalYaw(float worldYaw, int side) const;
  float LocalToWorldYaw(float localYaw, int side) const;

  void ExtractBallSpin(float &outSpinZ, float &outTopspin) const;
  void HandleHoldingAndDistribution(Player *gk, int side, float dt,
                                    const KeeperSkeletonFK &fk);
  void SyncPoseToHumanoid(Player *gk, int side, const KeeperPose &worldPoseLocal);
  void UpdateIkTelemetry(Player *gk, int side);
  int MapScreenZoneToKeeperZone(int screenZone) const;

  Match *match_ = nullptr;
  int teamID_ = 0;
  std::shared_ptr<KeeperV2Clips> clips_;
  KeeperV2Motor motor_;

  Player *boundGk_ = nullptr;
  int lastSide_ = 0;
  bool controllingNow_ = false;
  bool backpassDelegated_ = false;

  // Ball tracking in goal-local coordinates
  bool hasPrevBall_ = false;
  blunted::Vector3 prevBallLocal_{0.0f, -15.0f, 0.11f};
  blunted::Vector3 lastPlanBallVelLocal_{0.0f, 0.0f, 0.0f};
  float contactCooldown_ = 0.0f;
  float holdTimer_ = 0.0f;
  float recheckTimer_ = 0.0f;
  int contactCount_ = 0;
  bool deferredPlanPending_ = false;
  bool shotAlreadyAttempted_ = false;
  blunted::Vector3 attemptTrackVelLocal_{0.0f, 0.0f, 0.0f};

  // Latched free-kick wall metadata (survives into ball flight right after kick)
  bool fkWallLatched_ = false;
  float fkLatchTimer_ = 0.0f;
  blunted::Vector3 fkWallCenterLocal_{0.0f, -12.0f, 0.0f};
  float fkWallHalfWidth_ = 0.0f;
  int fkWallCount_ = 0;

  // Latched penalty human stick input during run-up
  int latchedPenaltyZone_ = -1;

  // Persistent C++ KeeperV2Ik state (head gaze + post-catch cushion & post-deflect continuity latches)
  KeeperIkState ikState_;

  // Drop-kick mid-air release trajectory (between drop_frame and kick touch frame)
  bool dropKickDropped_ = false;
  float dropKickStartFrame_ = 58.0f;
  blunted::Vector3 dropKickStartLocal_{0.0f, 0.0f, 0.8f};
  blunted::Vector3 dropKickStrikeLocal_{0.0f, -1.5f, 0.35f};

  // Human distribution charge & edge-detection state (while motor_.state == HOLDING_BALL)
  bool distChargeActive_ = false;
  e_ButtonFunction distChargeButton_ = e_ButtonFunction_ShortPass;
  float distChargeTime_ = 0.0f;
  bool distPrevBtnShort_ = true;
  bool distPrevBtnHigh_ = true;
  bool distPrevBtnShot_ = true;
  bool distPrevBtnLong_ = true;
  Player *distTargetMate_ = nullptr;

  KeeperIkTelemetry ikTelemetry_;
};

} // namespace keeper_v2

#endif
