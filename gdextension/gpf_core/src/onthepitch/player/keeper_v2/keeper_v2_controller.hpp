#ifndef _HPP_KEEPER_V2_CONTROLLER
#define _HPP_KEEPER_V2_CONTROLLER

#include <cstdint>
#include <memory>

#include "base/math/vector3.hpp"
#include "keeper_v2_brain.hpp"
#include "keeper_v2_clips.hpp"
#include "keeper_v2_contact.hpp"
#include "keeper_v2_motor.hpp"

class Match;
class Player;
class Team;

namespace keeper_v2 {

struct KeeperIkTelemetry {
  bool active = false;
  int playerId = -1;
  uint8_t gkState = 0;        // MotorState (0..10)
  uint8_t archetype = 0;      // Archetype (0..14)
  bool wantCatch = false;
  bool forceTwoHands = false;
  bool isPenalty = false;
  bool wrongPenaltyGuess = false;
  bool ballHeld = false;
  float tToImpact = 99.0f;
  float bodyPitchRad = 0.0f;
  blunted::Vector3 interceptPosWorld{0.0f, 0.0f, 0.0f};
  blunted::Vector3 commitTargetWorld{0.0f, 0.0f, 0.0f};
};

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
                                    const blunted::Vector3 &worldPalmMid);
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

  // Latched free-kick wall metadata (survives into ball flight right after kick)
  bool fkWallLatched_ = false;
  float fkLatchTimer_ = 0.0f;
  blunted::Vector3 fkWallCenterLocal_{0.0f, -12.0f, 0.0f};
  float fkWallHalfWidth_ = 0.0f;
  int fkWallCount_ = 0;

  // Latched penalty human stick input during run-up
  int latchedPenaltyZone_ = -1;

  KeeperIkTelemetry ikTelemetry_;
};

} // namespace keeper_v2

#endif
