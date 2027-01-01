#include "keeper_v2_controller.hpp"
#include "keeper_v2_ik.hpp"

#include <algorithm>
#include <array>
#include <cmath>
#include <vector>

#include "../../../gamedefines.hpp"
#include "../../../hid/ihidevice.hpp"
#include "../../../utils.hpp"
#include "../../ball.hpp"
#include "../../humangamer.hpp"
#include "../../keeper/keeperlogic.hpp"
#include "../../match.hpp"
#include "../../referee.hpp"
#include "../../team.hpp"
#include "../../teamAIcontroller.hpp"
#include "../controller/humancontroller.hpp"
#include "../humanoid/humanoid.hpp"
#include "../player.hpp"

namespace keeper_v2 {

namespace {

static constexpr float kPi = 3.14159265358979323846f;
static constexpr float kHalfPi = 0.5f * kPi;
static constexpr float kTwoPi = 2.0f * kPi;
static constexpr float kDt = 0.01f;

inline float ClampF(float v, float lo, float hi) {
  return std::clamp(v, lo, hi);
}

inline float WrapAngle(float a) {
  float r = std::fmod(a + kPi, kTwoPi);
  if (r < 0.0f) r += kTwoPi;
  return r - kPi;
}

inline float Len2D(float x, float y) {
  return std::sqrt(x * x + y * y);
}

} // namespace

KeeperV2Controller::KeeperV2Controller(Match *match, int teamID, const std::shared_ptr<KeeperV2Clips> &sharedClips)
    : match_(match), teamID_(teamID), clips_(sharedClips) {
  motor_.Setup(clips_.get());
}

blunted::Vector3 KeeperV2Controller::WorldToLocalPos(const blunted::Vector3 &w, int side) const {
  const float s = static_cast<float>(side);
  return blunted::Vector3(-s * w.coords[1],
                          s * w.coords[0] - (pitchHalfW - kGoalLineY),
                          w.coords[2]);
}

blunted::Vector3 KeeperV2Controller::LocalToWorldPos(const blunted::Vector3 &l, int side) const {
  const float s = static_cast<float>(side);
  return blunted::Vector3(s * (l.coords[1] + (pitchHalfW - kGoalLineY)),
                          -s * l.coords[0],
                          l.coords[2]);
}

blunted::Vector3 KeeperV2Controller::WorldToLocalVec(const blunted::Vector3 &v, int side) const {
  const float s = static_cast<float>(side);
  return blunted::Vector3(-s * v.coords[1], s * v.coords[0], v.coords[2]);
}

blunted::Vector3 KeeperV2Controller::LocalToWorldVec(const blunted::Vector3 &v, int side) const {
  const float s = static_cast<float>(side);
  return blunted::Vector3(s * v.coords[1], -s * v.coords[0], v.coords[2]);
}

float KeeperV2Controller::WorldToLocalYaw(float worldYaw, int side) const {
  const float baseYaw = -static_cast<float>(side) * kHalfPi;
  return WrapAngle(worldYaw - baseYaw);
}

float KeeperV2Controller::LocalToWorldYaw(float localYaw, int side) const {
  const float baseYaw = -static_cast<float>(side) * kHalfPi;
  return WrapAngle(baseYaw + localYaw);
}

bool KeeperV2Controller::IsInsideOwnPenaltyBox(const blunted::Vector3 &worldPos, int side, float margin) const {
  const float s = static_cast<float>(side);
  const float depthFromGoal = pitchHalfW - (worldPos.coords[0] * s);
  const bool inX = (depthFromGoal >= -2.5f - margin) && (depthFromGoal <= 16.5f + margin);
  const bool inY = (std::fabs(worldPos.coords[1]) <= 20.16f + margin);
  return inX && inY;
}

bool KeeperV2Controller::IsIntentionalFootBackpass(Player *gk) const {
  if (!match_ || !gk) return false;
  Team *team = match_->GetTeam(teamID_);
  if (!team) return false;
  if (match_->GetBallRetainer() == gk) return false;

  if (match_->GetLastTouchTeamID() != teamID_) return false;
  Player *lastP = team->GetLastTouchPlayer();
  if (!lastP || lastP == gk) return false;
  // Strictly intentional kicked pass from teammate (excludes headers = Intentional_Nonkicked and ricochets = Accidental).
  if (team->GetLastTouchType() != e_TouchType_Intentional_Kicked) return false;

  const blunted::Vector3 ballPos = match_->GetBall()->Predict(0);
  const blunted::Vector3 ballVel = match_->GetBall()->GetMovement();
  const int side = team->GetSide();
  const blunted::Vector3 ballLocal = WorldToLocalPos(ballPos, side);
  const blunted::Vector3 velLocal = WorldToLocalVec(ballVel, side);
  const float distToGk = (ballPos.Get2D() - gk->GetPosition().Get2D()).GetLength();

  // Active backpass when ball is heading toward our box (including long lobbed backpasses from
  // midfield) or already close to our keeper inside our defensive zone.
  if ((distToGk < 48.0f && velLocal.coords[1] > 0.5f) ||
      (distToGk < 24.0f && ballLocal.coords[1] > kGoalLineY - 22.0f)) {
    return true;
  }
  return false;
}

bool KeeperV2Controller::IsInDiveChain() const {
  return motor_.state == MotorState::PUSH_OFF ||
         motor_.state == MotorState::AIRBORNE ||
         motor_.state == MotorState::LANDING_SKID ||
         motor_.state == MotorState::RECOVER;
}

bool KeeperV2Controller::ShouldControlKeeper(Player *gk, int side) const {
  if (!match_ || !match_->IsCppKeeperV2Active()) return false;
  if (!gk || !gk->IsActive()) return false;

  const bool inDiveChain = IsInDiveChain();
  const Match::e_KeeperMode mode = match_->GetKeeperMode(teamID_);

  // Dead ball:
  // - On a normal out-of-bounds dead ball (corner, throw-in, FK setup before prepareTime) where
  //   this keeper is NOT taking the set piece and no goal/halftime/gameover happened, KEEP KeeperV2
  //   owning the keeper! Otherwise he finishes getting up into mixamo_gk_idle and then hard-snaps
  //   to GPF 000_idlelevel1.anim for 1 second before snapping back to KeeperV2.
  // - On goal celebration, phase break / game over, or when keeper becomes set-piece taker: finish
  //   any in-progress dive/get-up AND its crossfade back into idle before yielding to Humanoid.
  if (mode == Match::e_KeeperMode_DeadBall) {
    if (inDiveChain || (controllingNow_ && motor_.IsBlending())) {
      return true;
    }
    if (match_->IsShootoutActive() && !match_->IsShootoutCelebrating() && !match_->IsGameOver() &&
        teamID_ != match_->GetShootoutTakerTeam()) {
      return true;
    }
    // Keep KeeperV2 owning the keeper through the entire pre-prepareTime dead-ball watch window
    // (including when the keeper will later take a Goal Kick at prepareTime, at which point
    // GetKeeperMode() switches to e_KeeperMode_SetPieceTaker). Yielding early while the ball is
    // still flying wide behind the goal handed off to Humanoid, whose autogen idle-turn clips
    // (templates/idleD000.anim, z=-0.16 vs 000_idlelevel1 z=-0.04) made him visibly squat up and down!
    if ((!match_->IsGoalScored() || match_->IsSoloArenaMode()) && !match_->IsGameOver() && !match_->GetPause() &&
        !match_->IsShootoutActive() &&
        IsInsideOwnPenaltyBox(gk->GetPosition(), side, 0.5f)) {
      return true;
    }
    return false;
  }

  // Keeper is taking a set piece (GoalKick, FK, PK, taker menu) from prepareTime through kick:
  // always yield to Humanoid so he never enters defensive stance at the ball spot.
  if (mode == Match::e_KeeperMode_SetPieceTaker) {
    return false;
  }

  // If Humanoid currently owns the GK and is mid-action (goal-kick follow-through, backpass
  // clearance kick, trip, etc.), never interrupt the animation until it returns to Movement.
  if (!controllingNow_ && gk->GetCurrentFunctionType() != e_FunctionType_Movement) {
    return false;
  }

  // Never control sweeper-keeper outside own penalty box (unless finishing an airborne/skid/recover dive).
  // Use a 0.60 m hysteresis band (exit > 16.75 m, re-enter < 16.15 m) so manual KeeperRush handoff never chatters.
  if (!inDiveChain && motor_.state != MotorState::HOLDING_BALL && motor_.state != MotorState::DISTRIBUTE) {
    const float boxMargin = controllingNow_ ? 0.25f : -0.35f;
    if (!IsInsideOwnPenaltyBox(gk->GetPosition(), side, boxMargin)) {
      return false;
    }
  }

  // Delegate on intentional foot backpass so GK handles with feet and never picks it up
  if (backpassDelegated_) {
    return false;
  }

  return true;
}

void KeeperV2Controller::LatchFreeKickWall(Team *team, int side) {
  if (!team || !team->GetController() || !team->GetController()->IsFreeKickWallActive()) {
    return;
  }
  const auto &wallPlayers = team->GetController()->GetFreeKickWallPlayers();
  if (wallPlayers.empty()) {
    return;
  }
  float minX = 1e9f, maxX = -1e9f;
  blunted::Vector3 sumLocal(0.0f);
  for (Player *wp : wallPlayers) {
    if (!wp) continue;
    const blunted::Vector3 wl = WorldToLocalPos(wp->GetPosition(), side);
    sumLocal += wl;
    minX = std::min(minX, wl.coords[0]);
    maxX = std::max(maxX, wl.coords[0]);
  }
  fkWallCount_ = static_cast<int>(wallPlayers.size());
  fkWallCenterLocal_ = sumLocal * (1.0f / static_cast<float>(fkWallCount_));
  fkWallHalfWidth_ = std::max(0.45f, 0.5f * (maxX - minX) + 0.28f);
  fkWallLatched_ = true;
  fkLatchTimer_ = 2.6f;
}

bool KeeperV2Controller::IsControlling(const Player *player) const {
  return controllingNow_ && boundGk_ != nullptr && boundGk_ == player;
}

float KeeperV2Controller::GetDistributionChargeRatio() const {
  if (!controllingNow_ || !distChargeActive_ || motor_.state != MotorState::HOLDING_BALL) {
    return 0.0f;
  }
  const float maxSec = std::max(0.05f, static_cast<float>(keeperDistChargeMax_ms) * 0.001f);
  return ClampF(distChargeTime_ / maxSec, 0.0f, 1.0f);
}

void KeeperV2Controller::ResetToStance() {
  if (!match_) return;
  Team *team = match_->GetTeam(teamID_);
  Player *gk = team ? team->GetGoalie() : nullptr;
  boundGk_ = gk;
  const int side = team ? team->GetSide() : ((teamID_ == 0) ? -1 : 1);
  lastSide_ = side;
  hasPrevBall_ = false;
  lastPlanBallVelLocal_ = blunted::Vector3(0.0f, 0.0f, 0.0f);
  contactCooldown_ = 0.0f;
  holdTimer_ = 0.0f;
  recheckTimer_ = 0.0f;
  fkWallLatched_ = false;
  fkLatchTimer_ = 0.0f;
  latchedPenaltyZone_ = -1;
  dropKickDropped_ = false;
  distChargeActive_ = false;
  distChargeButton_ = e_ButtonFunction_ShortPass;
  distChargeTime_ = 0.0f;
  distPrevBtnShort_ = true;
  distPrevBtnHigh_ = true;
  distPrevBtnShot_ = true;
  distPrevBtnLong_ = true;
  distTargetMate_ = nullptr;
  backpassDelegated_ = false;
  ikState_.Reset();

  const RefereeBuffer &rb = match_->GetRefereeBuffer();
  const bool spPreparedOrLive = match_->IsInSetPiece() ||
                                (rb.active && !rb.endPhase && match_->GetActualTime_ms() >= rb.prepareTime);
  const e_SetPiece activeSp = match_->IsInSetPiece()
                                  ? match_->GetSetPieceType()
                                  : (spPreparedOrLive ? rb.desiredSetPiece : e_SetPiece_None);
  const bool isPenDef = spPreparedOrLive && activeSp == e_SetPiece_Penalty && rb.teamID != teamID_;
  const bool isFkDef = spPreparedOrLive && activeSp == e_SetPiece_FreeKick && rb.teamID != teamID_;

  blunted::Vector3 startLocal = isPenDef
      ? blunted::Vector3(0.0f, kGoalLineY - 0.14f, 0.0f)
      : blunted::Vector3(0.0f, kGoalLineY - 1.10f, 0.0f);
  float startYaw = 0.0f;

  if (isFkDef && team && match_->GetBall()) {
    LatchFreeKickWall(team, side);
    if (fkWallLatched_ && fkWallCount_ >= 2) {
      const blunted::Vector3 ballLocal = WorldToLocalPos(match_->GetBall()->Predict(0), side);
      StanceTarget fkTarget = KeeperV2Brain::ComputeFreeKickStanceTarget(ballLocal, fkWallCenterLocal_, fkWallCount_);
      if (std::fabs(fkTarget.pos.coords[0]) < 0.92f) {
        const float signOpen = (fkTarget.pos.coords[0] >= 0.0f) ? 1.0f : -1.0f;
        fkTarget.pos.coords[0] = signOpen * ClampF(0.92f + static_cast<float>(fkWallCount_ - 2) * 0.12f, 0.92f, 1.32f);
        const float lx = ballLocal.coords[0] - fkTarget.pos.coords[0];
        const float ly = ballLocal.coords[1] - fkTarget.pos.coords[1];
        fkTarget.yaw = ClampF((lx * lx + ly * ly > 0.01f) ? std::atan2(lx, -ly) : 0.0f, -1.15f, 1.15f);
      }
      startLocal = fkTarget.pos;
      startYaw = fkTarget.yaw;
    }
  }

  motor_.ResetAt(startLocal, startYaw);
  deferredPlanPending_ = false;
  shotAlreadyAttempted_ = false;
  attemptTrackVelLocal_ = blunted::Vector3(0.0f, 0.0f, 0.0f);

  if (gk && match_->GetKeeperMode(teamID_) == Match::e_KeeperMode_DefendGoal) {
    controllingNow_ = true;
    SyncPoseToHumanoid(gk, side, motor_.GetLastPoseWorld());
    UpdateIkTelemetry(gk, side);
  } else {
    controllingNow_ = false;
    ikTelemetry_ = KeeperIkTelemetry();
    ikTelemetry_.playerId = gk ? gk->GetID() : -1;
    if (gk && gk->CastHumanoid()) {
      gk->CastHumanoid()->ClearDirectPoseOverride();
    }
  }
}

void KeeperV2Controller::ExtractBallSpin(float &outSpinZ, float &outTopspin) const {
  outSpinZ = 0.0f;
  outTopspin = 0.0f;
  if (!match_ || !match_->GetBall()) return;
  blunted::Vector3 omega;
  match_->GetBall()->GetRotation_ms().GetAngles(omega.coords[0], omega.coords[1], omega.coords[2]);
  omega *= 1000.0f;
  outSpinZ = omega.coords[2];
  const blunted::Vector3 v = match_->GetBall()->GetMovement();
  const float vh = Len2D(v.coords[0], v.coords[1]);
  if (vh > 0.5f) {
    // Positive topspin pushes ball downward (-Z): (omega x v).z = ox*vy - oy*vx -> topspin = -(ox*vy - oy*vx)/vh
    outTopspin = (omega.coords[1] * v.coords[0] - omega.coords[0] * v.coords[1]) / vh;
  }
}

int KeeperV2Controller::MapScreenZoneToKeeperZone(int screenZone) const {
  // e_KeeperDiveZone (screen-relative behind taker) -> KeeperV2Brain (keeper-relative: 0..2=Left, 3..5=Right, 6=Center)
  switch (screenZone) {
    case e_KeeperDiveZone_LowL:   return 3;
    case e_KeeperDiveZone_MidL:   return 4;
    case e_KeeperDiveZone_HighL:  return 5;
    case e_KeeperDiveZone_LowR:   return 0;
    case e_KeeperDiveZone_MidR:   return 1;
    case e_KeeperDiveZone_HighR:  return 2;
    case e_KeeperDiveZone_Center: return kPenaltyGuessCenter;
    default: return -1;
  }
}

void KeeperV2Controller::SyncOwnershipForTick() {
  if (!match_ || !clips_ || !clips_->IsBound()) {
    controllingNow_ = false;
    ikTelemetry_.active = false;
    return;
  }

  Team *team = match_->GetTeam(teamID_);
  if (!team) {
    controllingNow_ = false;
    ikTelemetry_.active = false;
    return;
  }

  Player *activeGk = team->GetGoalie();
  const int side = team->GetSide();

  // Dynamic rebinding on substitution, red card, or side swap (halftime / shootout kick swap)
  if (activeGk != boundGk_ || side != lastSide_) {
    if (boundGk_ && boundGk_ != activeGk && boundGk_->CastHumanoid()) {
      boundGk_->CastHumanoid()->ClearDirectPoseOverride();
    }
    ResetToStance();
    activeGk = boundGk_;
  }

  if (!activeGk || !activeGk->IsActive()) {
    controllingNow_ = false;
    ikTelemetry_.active = false;
    return;
  }

  // Update backpass delegation hysteresis (only during live play)
  if (match_->IsInPlay() && !match_->IsInSetPiece()) {
    const blunted::Vector3 bpNow = match_->GetBall()->Predict(0);
    const float ballDist = (bpNow.Get2D() - activeGk->GetPosition().Get2D()).GetLength();
    const float ballSpd = match_->GetBall()->GetMovement().GetLength();
    const bool backpassNow = IsIntentionalFootBackpass(activeGk);
    const bool outfieldMode = (match_->GetKeeperState(teamID_) == e_KeeperState_Outfield);
    const bool gkHasOwnBallAtFeet =
        !controllingNow_ &&
        (match_->GetBallRetainer() == nullptr) &&
        (match_->GetLastTouchTeamID() == teamID_) &&
        (activeGk->HasPossession() || (match_->GetLastTouchPlayer() == activeGk && ballDist < 3.0f && ballSpd < 3.5f));
    if (backpassNow || gkHasOwnBallAtFeet || outfieldMode) {
      backpassDelegated_ = true;
    } else if (backpassDelegated_) {
      const bool stillPlayingAtFeet =
          activeGk->HasPossession() ||
          (match_->GetKeeperState(teamID_) == e_KeeperState_Outfield) ||
          (match_->GetLastTouchPlayer() == activeGk && ballDist < 3.5f) ||
          (match_->GetLastTouchTeamID() == teamID_ && ballDist < 4.5f && ballSpd < 4.0f);
      if (!stillPlayingAtFeet && IsInsideOwnPenaltyBox(activeGk->GetPosition(), side)) {
        backpassDelegated_ = false;
      }
    }
  } else {
    backpassDelegated_ = false;
  }

  const bool wantControl = ShouldControlKeeper(activeGk, side);
  if (!wantControl) {
    if (controllingNow_) {
      controllingNow_ = false;
      if (activeGk->CastHumanoid() && activeGk->CastHumanoid()->HasDirectPoseOverride()) {
        activeGk->CastHumanoid()->ClearDirectPoseOverride();
        blunted::Vector3 groundPos = activeGk->GetPosition();
        groundPos.coords[2] = 0.0f;
        activeGk->CastHumanoid()->ResetPosition(groundPos, match_->GetBall()->Predict(0));
        // Keep Animation::Apply angular smoothing active across the KeeperV2 -> Humanoid handoff
        // so the keeper never hard-snaps from his Mixamo pose into GPF idle/run!
        activeGk->CastHumanoid()->EnableTransitionSmoothing(1.0f);
      }
    }
    ikTelemetry_.active = false;
    ikTelemetry_.playerId = activeGk->GetID();
    return;
  }

  // Smooth handoff back from delegated Humanoid into KeeperV2Controller: capture the Humanoid's
  // actual live 14 bone rotations and crossfade over 0.28 s into mixamo_gk_idle (zero snap!).
  if (!controllingNow_) {
    controllingNow_ = true;
    const blunted::Vector3 curLocal = WorldToLocalPos(activeGk->GetPosition(), side);
    const float curYaw = WorldToLocalYaw(activeGk->GetAngle(), side);
    bool capturedLive = false;
    KeeperPose liveLocal = KeeperV2Clips::NeutralPose();
    if (activeGk->CastHumanoid()) {
      const auto &nmap = activeGk->CastHumanoid()->GetNodeMap();
      const float worldYaw = LocalToWorldYaw(curYaw, side);
      blunted::Quaternion qWorldYaw;
      qWorldYaw.SetAngleAxis(worldYaw, blunted::Vector3(0.0f, 0.0f, 1.0f));
      const blunted::Quaternion qInvWorldYaw = qWorldYaw.GetNormalized().GetInverse();
      auto itPl = nmap.find("player");
      if (itPl != nmap.end() && itPl->second) {
        const float zMult = std::max(0.5f, activeGk->GetPlayerData()->GetHeight() / defaultPlayerHeight);
        liveLocal.bones[kBonePlayer].pos = blunted::Vector3(0.0f, 0.0f, itPl->second->GetPosition().coords[2] / zMult);
      }
      int matched = 0;
      for (int b = kBoneBody; b < kBoneCount; ++b) {
        auto it = nmap.find(KeeperV2Clips::BoneName(b));
        if (it != nmap.end() && it->second) {
          blunted::Quaternion q = it->second->GetRotation().GetNormalized();
          if (b == kBoneBody) {
            q = (qInvWorldYaw * q).GetNormalized();
          }
          liveLocal.bones[b].rot = q;
          matched++;
        }
      }
      capturedLive = (matched >= kBoneCount - 1);
    }
    if (capturedLive) {
      motor_.ResetAtBlendingFrom(curLocal, curYaw, liveLocal, 0.28f);
    } else {
      motor_.ResetAt(curLocal, curYaw);
    }
    hasPrevBall_ = false;
    contactCooldown_ = 0.0f;
    holdTimer_ = 0.0f;
  }
}

void KeeperV2Controller::StepForTick(int penaltyBeforeSetPiece, int penaltyTakerTeam) {
  if (!controllingNow_ || !match_ || !clips_ || !clips_->IsBound()) {
    return;
  }

  Team *team = match_->GetTeam(teamID_);
  Player *activeGk = team ? team->GetGoalie() : nullptr;
  if (!team || !activeGk || !activeGk->IsActive()) {
    controllingNow_ = false;
    ikTelemetry_.active = false;
    return;
  }

  const int side = team->GetSide();
  const bool backpassNow = match_->IsInPlay() && !match_->IsInSetPiece() && IsIntentionalFootBackpass(activeGk);

  contactCooldown_ = std::max(0.0f, contactCooldown_ - kDt);
  recheckTimer_ = std::max(0.0f, recheckTimer_ - kDt);
  if (fkLatchTimer_ > 0.0f) {
    fkLatchTimer_ = std::max(0.0f, fkLatchTimer_ - kDt);
    if (fkLatchTimer_ <= 0.0f) fkWallLatched_ = false;
  }

  Ball *ball = match_->GetBall();
  const blunted::Vector3 ballWorld = ball->Predict(0);
  const blunted::Vector3 prevBallWorld = match_->GetPreviousBallPos();
  const blunted::Vector3 ballVelWorld = ball->GetMovement();
  const blunted::Vector3 ballLocal = WorldToLocalPos(ballWorld, side);
  const blunted::Vector3 prevBallLocal = hasPrevBall_ ? WorldToLocalPos(prevBallWorld, side) : ballLocal;
  const blunted::Vector3 ballVelLocal = WorldToLocalVec(ballVelWorld, side);
  hasPrevBall_ = true;

  float ballSpinZ = 0.0f;
  float ballTopspin = 0.0f;
  ExtractBallSpin(ballSpinZ, ballTopspin);

  const Match::e_KeeperMode mode = match_->GetKeeperMode(teamID_);
  const bool deadBall = (mode == Match::e_KeeperMode_DeadBall) ||
                        match_->IsGoalScored() ||
                        match_->IsBallInGoal() ||
                        !match_->IsInPlay();
  if (deadBall) {
    motor_.urgentRecover = false;
  }

  float gkSkill = KeeperV2Brain::ComputeGkSkill(activeGk, GetGoalkeeperSkill());
  float gkReactionScale = 1.0f;
  if (team->GetHumanGamerCount() == 0) {
    const float d = ClampF(match_->GetMatchDifficulty(), 0.0f, 1.0f);
    // ComputeGkSkill() already scales stats by 0.3 + 0.7*d, so keep reactionScale gentle on Novice/Amateur
    // (0.25 -> 1.18x, 0.50 -> 1.08x, 0.75 -> 1.00x, 1.00 -> 0.85x + modest +0.08 skill boost on Legend).
    if (d <= 0.75f) {
      const float t = (0.75f - d) / 0.75f;
      gkReactionScale = 1.0f + 0.27f * t;
    } else if (d > 0.80f) {
      const float t = (d - 0.80f) / 0.20f;
      gkReactionScale = 1.0f - 0.15f * t;
      gkSkill = ClampF(gkSkill + 0.08f * t, 0.15f, 1.0f);
    }
  }
  const bool inSetPiece = match_->IsInSetPiece();
  const RefereeBuffer &rb = match_->GetRefereeBuffer();
  const bool spPreparedOrLive = inSetPiece ||
                                (rb.active && !rb.endPhase && match_->GetActualTime_ms() >= rb.prepareTime);
  const e_SetPiece spType = inSetPiece ? match_->GetSetPieceType() : e_SetPiece_None;
  const e_SetPiece activeSp = inSetPiece ? spType : (spPreparedOrLive ? rb.desiredSetPiece : e_SetPiece_None);
  const int spTeam = rb.teamID;
  const bool isDefendingPenalty = spPreparedOrLive && activeSp == e_SetPiece_Penalty && spTeam != teamID_;
  const bool isDefendingFk = spPreparedOrLive && activeSp == e_SetPiece_FreeKick && spTeam != teamID_;
  const bool penaltyJustStruck = (penaltyBeforeSetPiece == e_SetPiece_Penalty) &&
                                 (spType == e_SetPiece_None) &&
                                 (penaltyTakerTeam >= 0 && penaltyTakerTeam != teamID_);

  // 1) Latch human defender stick during penalty run-up
  if (isDefendingPenalty) {
    blunted::Vector3 stick;
    if (match_->GetDefenderStick(teamID_, stick)) {
      const e_KeeperDiveZone screenZone =
          keeperlogic::StickToDiveZone(stick.coords[0], stick.coords[1], penaltyKeeperStickDeadzone);
      latchedPenaltyZone_ = MapScreenZoneToKeeperZone(static_cast<int>(screenZone));
    } else {
      latchedPenaltyZone_ = -1;
    }
    const Match::PenaltyDiveDebugConfig &pdc = match_->GetPenaltyDiveDebug();
    if (pdc.forcedDiveZone >= 0 && pdc.forcedDiveZone <= static_cast<int>(e_KeeperDiveZone_Center)) {
      latchedPenaltyZone_ = MapScreenZoneToKeeperZone(pdc.forcedDiveZone);
    }
  }

  // 2) Latch free-kick wall geometry while FK is set up (prepareTime..startTime and live FK)
  if (isDefendingFk) {
    LatchFreeKickWall(team, side);
  }

  // 3) Compute stance target
  const bool manualKeeperRush =
      !deadBall && match_->IsInPlay() && !inSetPiece &&
      match_->GetBallRetainer() == nullptr &&
      !backpassNow &&
      team->GetController() &&
      (team->GetController()->GetEndApplyKeeperRush_ms() > match_->GetActualTime_ms());

  StanceTarget stanceTarget;
  bool looseBoxClaim = false;
  const bool ballOutOfPitch = (std::fabs(ballWorld.coords[0]) > 55.2f) || (std::fabs(ballWorld.coords[1]) > 36.2f);
  if (deadBall || ballOutOfPitch) {
    // Ball has left the pitch (wide/over shot or dead ball): stand up straight and relaxed
    // (000_idlelevel1.anim) instead of holding a crouched ready-to-dive stance while watching
    // an out-of-play ball behind the goal line!
    stanceTarget.pos = motor_.pos;
    stanceTarget.yaw = ClampF(motor_.yaw, -0.55f, 0.55f);
    stanceTarget.rushing = false;
    stanceTarget.relaxed = true;
  } else if (isDefendingPenalty) {
    stanceTarget = KeeperV2Brain::ComputeStanceTarget(ballLocal, true);
  } else if (isDefendingFk && fkWallLatched_ && fkWallCount_ >= 2) {
    stanceTarget = KeeperV2Brain::ComputeFreeKickStanceTarget(ballLocal, fkWallCenterLocal_, fkWallCount_);
    // Ensure clear open-corner shift (>= 0.90 m opposite the wall, spec §6 Test #4)
    if (std::fabs(stanceTarget.pos.coords[0]) < 0.92f) {
      const float signOpen = (stanceTarget.pos.coords[0] >= 0.0f) ? 1.0f : -1.0f;
      stanceTarget.pos.coords[0] = signOpen * ClampF(0.92f + static_cast<float>(fkWallCount_ - 2) * 0.12f, 0.92f, 1.32f);
      const float lx = ballLocal.coords[0] - stanceTarget.pos.coords[0];
      const float ly = ballLocal.coords[1] - stanceTarget.pos.coords[1];
      stanceTarget.yaw = ClampF((lx * lx + ly * ly > 0.01f) ? std::atan2(lx, -ly) : 0.0f, -1.15f, 1.15f);
    }
  } else {
    // Check 1v1 rush-out condition in open play (or explicit human KeeperRush hold: Y / W)
    bool is1v1 = false;
    blunted::Vector3 attVelLocal(0.0f, 0.0f, 0.0f);
    bool shooterWindingUp = false;
    if (match_->IsInPlay() && !inSetPiece && match_->GetBallRetainer() == nullptr) {
      Team *oppTeam = match_->GetTeam(abs(teamID_ - 1));
      Player *carrier = match_->GetDesignatedPossessionPlayer();
      if (oppTeam && carrier && carrier->GetTeamID() == oppTeam->GetID()) {
        const blunted::Vector3 cLocal = WorldToLocalPos(carrier->GetPosition(), side);
        const float cDist = Len2D(cLocal.coords[0], cLocal.coords[1] - kGoalLineY);
        if (cDist <= 14.5f && std::fabs(cLocal.coords[0]) < 12.5f && cLocal.coords[1] < kGoalLineY - 0.8f) {
          // Verify no own outfield defender is clearly goal-side of carrier
          bool defenderBetween = false;
          std::vector<Player *> mates;
          team->GetActivePlayers(mates);
          for (Player *m : mates) {
            if (!m || m == activeGk) continue;
            const blunted::Vector3 mLocal = WorldToLocalPos(m->GetPosition(), side);
            if (mLocal.coords[1] > cLocal.coords[1] - 0.8f &&
                std::fabs(mLocal.coords[0] - cLocal.coords[0]) < 4.5f) {
              defenderBetween = true;
              break;
            }
          }
          if (!defenderBetween) {
            is1v1 = true;
            attVelLocal = WorldToLocalVec(carrier->GetMovement(), side);
            shooterWindingUp = (carrier->GetCurrentFunctionType() == e_FunctionType_Shot);
          }
        }
        // When user explicitly holds KeeperRush while opponent carries the ball, lead by carrier velocity
        if (!is1v1 && manualKeeperRush) {
          const float carrierToBall = (carrier->GetPosition().Get2D() - ballWorld.Get2D()).GetLength();
          if (carrierToBall < 2.5f) {
            attVelLocal = WorldToLocalVec(carrier->GetMovement(), side);
          }
        }
      }
      if (!is1v1 && manualKeeperRush && attVelLocal.GetLength() < 0.05f) {
        // Loose/through ball under manual KeeperRush: lead by clamped horizontal ball velocity
        const float bvh = Len2D(ballVelLocal.coords[0], ballVelLocal.coords[1]);
        if (bvh > 0.2f) {
          const float scale = std::min(bvh, 7.5f) / bvh;
          attVelLocal = blunted::Vector3(ballVelLocal.coords[0] * scale, ballVelLocal.coords[1] * scale, 0.0f);
        }
      }
    }

    if (is1v1 || manualKeeperRush) {
      stanceTarget = KeeperV2Brain::Compute1v1StanceTarget(
          motor_.pos, ballLocal, attVelLocal, is1v1, manualKeeperRush, gkSkill, 14.5f,
          is1v1 ? shooterWindingUp : false);
      // Close-range 1v1 / manual-rush smother dive at the striker's feet inside the penalty box:
      // account for closing velocity so the keeper launches early enough to wrap the ball cleanly.
      const float toBallX = ballLocal.coords[0] - motor_.pos.coords[0];
      const float toBallY = ballLocal.coords[1] - motor_.pos.coords[1];
      const float dKb = Len2D(toBallX, toBallY);
      const float closingSpd = (dKb > 0.05f)
          ? (((motor_.vel.coords[0] - attVelLocal.coords[0]) * toBallX +
              (motor_.vel.coords[1] - attVelLocal.coords[1]) * toBallY) / dKb)
          : 0.0f;
      const float smotherRadius = ClampF(2.15f + std::max(0.0f, closingSpd) * 0.08f, 2.15f, 2.85f);
      if ((motor_.isRushing1v1 || manualKeeperRush) && !backpassNow &&
          dKb <= smotherRadius && ballLocal.coords[2] <= 0.85f && motor_.CanCommitNow() &&
          IsInsideOwnPenaltyBox(ballWorld, side)) {
        const SavePlan smother = KeeperV2Brain::Plan1v1Smother(motor_.pos, motor_.yaw, ballLocal, attVelLocal, gkSkill);
        if (smother.valid) {
          motor_.CommitPlan(smother);
          lastPlanBallVelLocal_ = ballVelLocal;
        }
      }
    } else {
      // Auto-claim uncontested loose balls bouncing/rolling toward our own penalty box (e.g. long
      // clearances or overhit through balls from midfield) instead of waiting on the goal line!
      const float bSpdNow = ballVelLocal.GetLength();
      Team *oppTeam = match_->GetTeam(abs(teamID_ - 1));
      bool outfieldHasBall = false;
      {
        std::vector<Player *> allMates;
        team->GetActivePlayers(allMates);
        for (Player *m : allMates) {
          if (!m || m == activeGk || !m->IsActive()) continue;
          const float dM = (m->GetPosition().Get2D() - ballWorld.Get2D()).GetLength();
          if (dM < 1.35f && m->HasPossession() && match_->GetLastTouchPlayer() == m) {
            outfieldHasBall = true;
            break;
          }
        }
        if (!outfieldHasBall && oppTeam) {
          std::vector<Player *> allOpps;
          oppTeam->GetActivePlayers(allOpps);
          for (Player *o : allOpps) {
            if (!o || !o->IsActive()) continue;
            const float dO = (o->GetPosition().Get2D() - ballWorld.Get2D()).GetLength();
            if ((dO < 2.2f && o->HasPossession()) || dO < 2.65f) {
              outfieldHasBall = true;
              break;
            }
          }
        }
      }
      const bool hasActiveShotPlan =
          (motor_.state == MotorState::REACT_WAIT || motor_.state == MotorState::APPROACH) &&
          !motor_.plan.isPenalty &&
          motor_.plan.valid &&
          motor_.plan.archetype != Archetype::NONE &&
          motor_.plan.archetype != Archetype::STAND_WATCH;
      const bool looseBall =
          !deadBall && match_->IsInPlay() && !inSetPiece &&
          match_->GetBallRetainer() == nullptr && !backpassNow &&
          !outfieldHasBall &&
          (!hasActiveShotPlan || bSpdNow < 7.0f);
      // Only treat genuinely loose balls as calm box claims — never hijack a fast flat ground shot
      // rolling across the box toward a corner (bouncing clearances have |vz| > 0.5 and keep claiming!).
      const bool flatGroundShot = (ballLocal.coords[2] < 0.25f &&
                                   std::fabs(ballVelLocal.coords[2]) < 0.5f &&
                                   bSpdNow >= 11.5f);
      if (looseBall && !flatGroundShot &&
          bSpdNow < 15.5f && ballVelLocal.coords[1] < 11.2f && ballVelLocal.coords[2] < 5.5f &&
          ballLocal.coords[1] > kGoalLineY - 34.0f && ballLocal.coords[1] < kGoalLineY - 0.25f &&
          std::fabs(ballLocal.coords[0]) < 24.0f) {
        const float gkRunSpd = 4.85f + 0.85f * ClampF(gkSkill, 0.15f, 1.0f);
        blunted::Vector3 claimLocal(0.0f);
        float claimTimeSec = 0.0f;
        for (int tMs = 0; tMs <= 2800; tMs += 100) {
          const blunted::Vector3 pW = ball->Predict(tMs);
          if (!IsInsideOwnPenaltyBox(pW, side, -0.35f)) continue;
          const blunted::Vector3 pL = WorldToLocalPos(pW, side);
          if (pL.coords[1] >= kGoalLineY - 0.35f || pL.coords[2] > 1.85f) continue;
          const float dGk = Len2D(pL.coords[0] - motor_.pos.coords[0], pL.coords[1] - motor_.pos.coords[1]);
          const float tSec = static_cast<float>(tMs) * 0.001f;
          if (dGk / gkRunSpd > tSec + 0.20f) continue;

          // Ensure GK arrives clearly before any opponent and isn't poaching from an adjacent teammate
          bool oppCloser = false;
          if (oppTeam) {
            std::vector<Player *> opps;
            oppTeam->GetActivePlayers(opps);
            for (Player *o : opps) {
              if (!o || !o->IsActive()) continue;
              const float dOpp = (o->GetPosition().Get2D() - pW.Get2D()).GetLength();
              if (dOpp / 6.4f + 0.18f < dGk / gkRunSpd) {
                oppCloser = true;
                break;
              }
            }
          }
          if (oppCloser) continue;

          bool mateRightOnBall = false;
          if (team->GetBestPossessionPlayer() != activeGk) {
            std::vector<Player *> mates;
            team->GetActivePlayers(mates);
            for (Player *m : mates) {
              if (!m || m == activeGk || !m->IsActive()) continue;
              const float dMate = (m->GetPosition().Get2D() - pW.Get2D()).GetLength();
              if (dMate < dGk * 0.72f && dMate < 4.5f) {
                mateRightOnBall = true;
                break;
              }
            }
          }
          if (mateRightOnBall) continue;

          claimLocal = pL;
          claimTimeSec = tSec;
          looseBoxClaim = true;
          break;
        }

        if (looseBoxClaim) {
          const float tx = ClampF(claimLocal.coords[0], -19.2f, 19.2f);
          const float ty = ClampF(claimLocal.coords[1], kGoalLineY - 15.9f, kGoalLineY - 0.45f);
          const float lookX = ballLocal.coords[0] - motor_.pos.coords[0];
          const float lookY = ballLocal.coords[1] - motor_.pos.coords[1];
          const float yaw = (lookX * lookX + lookY * lookY > 0.04f) ? std::atan2(lookX, -lookY) : 0.0f;
          stanceTarget.pos = blunted::Vector3(tx, ty, 0.0f);
          stanceTarget.yaw = ClampF(yaw, -2.4f, 2.4f);
          stanceTarget.rushing = true;
          stanceTarget.maxSpeed = gkRunSpd;

          // Time-to-Contact scheduling (exact same philosophy as PlanSave):
          // Only commit to a stationary calm scoop/catch when the keeper is ALREADY squarely on
          // top of an uncontested intercept point (guaranteed clean catch!) — never stop and scoop
          // from 1.5m+ away or when an opponent can round the keeper!
          const float catchZ = std::max(0.11f, claimLocal.coords[2]);
          const float leadTime = (catchZ <= 0.62f) ? 0.44f : ((catchZ <= 1.40f) ? 0.28f : 0.34f);
          const float pushDur = (catchZ <= 0.62f) ? 0.08f : ((catchZ <= 1.40f) ? 0.04f : 0.06f);
          const float dToClaim = Len2D(claimLocal.coords[0] - motor_.pos.coords[0],
                                       claimLocal.coords[1] - motor_.pos.coords[1]);
          const float latToClaim = std::fabs(claimLocal.coords[0] - motor_.pos.coords[0]);
          const float dKbNow = Len2D(ballLocal.coords[0] - motor_.pos.coords[0],
                                     ballLocal.coords[1] - motor_.pos.coords[1]);
          const blunted::Vector3 claimWorld = LocalToWorldPos(claimLocal, side);
          bool oppNearClaim = false;
          if (oppTeam) {
            std::vector<Player *> opps;
            oppTeam->GetActivePlayers(opps);
            for (Player *o : opps) {
              if (!o || !o->IsActive()) continue;
              if ((o->GetPosition().Get2D() - claimWorld.Get2D()).GetLength() < 3.1f) {
                oppNearClaim = true;
                break;
              }
            }
          }
          const bool readyForTimedCatch =
              !hasActiveShotPlan &&
              !oppNearClaim &&
              bSpdNow <= 9.5f &&
              latToClaim <= 0.45f &&
              ((claimTimeSec <= leadTime + 0.04f && dToClaim <= 0.72f) ||
               (dKbNow <= 0.68f && bSpdNow <= 4.5f));
          if (readyForTimedCatch && catchZ <= 1.85f &&
              motor_.CanCommitNow() && IsInsideOwnPenaltyBox(claimWorld, side)) {
            const float effArrival = ClampF(std::max(claimTimeSec, dKbNow / std::max(2.5f, bSpdNow + gkRunSpd * 0.4f)),
                                            0.22f, leadTime + 0.06f);
            // Predict ball at exact effArrival so catchZ and interceptPos match the real bounce phase!
            const blunted::Vector3 meetLocal = WorldToLocalPos(ball->Predict(static_cast<int>(std::round(effArrival * 1000.0f))), side);
            const float meetZ = std::max(0.11f, meetLocal.coords[2]);
            SavePlan calmCatch;
            calmCatch.valid = true;
            calmCatch.wantCatch = true;
            calmCatch.forceTwoHands = true;
            calmCatch.isBallistic = false;
            calmCatch.reactionS = 0.0f;
            calmCatch.approachDur = 0.0f;
            calmCatch.approachTarget = motor_.pos;
            calmCatch.interceptPos = meetLocal;
            calmCatch.commitTarget = meetLocal;
            calmCatch.diveYaw = stanceTarget.yaw;
            // Glide smoothly forward so his hands meet meetLocal on frame rec.touch (remember StepPushoff/Skid uses 0.35x launchVel)
            const float vxNeed = ClampF((meetLocal.coords[0] - motor_.pos.coords[0]) / (effArrival * 0.38f), -gkRunSpd, gkRunSpd);
            const float vyNeed = ClampF((meetLocal.coords[1] - motor_.pos.coords[1]) / (effArrival * 0.38f), -gkRunSpd, gkRunSpd);
            calmCatch.launchVel = blunted::Vector3(vxNeed, vyNeed, 0.0f);
            calmCatch.ballSpeed = bSpdNow;
            calmCatch.pushoffDur = pushDur;
            calmCatch.tArrival = effArrival;
            calmCatch.tToPeak = std::max(0.14f, effArrival - pushDur);
            if (meetZ <= 0.62f) {
              calmCatch.archetype = Archetype::SET_CATCH_LOW;
              calmCatch.clipId = "catch_scoop";
            } else if (meetZ <= 1.40f) {
              calmCatch.archetype = Archetype::SET_CATCH_MID;
              calmCatch.clipId = "catch_middle";
            } else {
              calmCatch.archetype = Archetype::SET_CATCH_HEAD;
              calmCatch.clipId = "catch_head";
            }
            motor_.CommitPlan(calmCatch);
            lastPlanBallVelLocal_ = ballVelLocal;
          }
        }
      }

      if (!looseBoxClaim) {
        stanceTarget = KeeperV2Brain::ComputeStanceTarget(ballLocal, false);
      }
    }
  }

  // 4) Penalty strike instant commit (zero lag!)
  if (penaltyJustStruck && !deadBall) {
    PlanConfig pcfg;
    pcfg.gkSkill = gkSkill;
    pcfg.reactionScale = gkReactionScale;
    pcfg.isPenalty = true;
    pcfg.ballSpinZ = ballSpinZ;
    pcfg.ballTopspin = ballTopspin;
    pcfg.keeperVel = motor_.vel;

    int chosenZone = latchedPenaltyZone_;
    if (chosenZone < 0) {
      // AI penalty guess: symmetric Left / Right / Center (realistic ~20-30% save rate)
      const float r = random(0.0f, 1.0f);
      if (r < 0.42f) {
        chosenZone = kPenaltyGuessLeft;
      } else if (r < 0.84f) {
        chosenZone = kPenaltyGuessRight;
      } else {
        chosenZone = kPenaltyGuessCenter;
      }
    }
    pcfg.penaltyZone = chosenZone;

    const SavePlan penPlan = KeeperV2Brain::PlanSave(motor_.pos, motor_.yaw, ballLocal, ballVelLocal, pcfg);
    if (penPlan.valid) {
      motor_.CommitPlan(penPlan);
      lastPlanBallVelLocal_ = ballVelLocal;
    }
    latchedPenaltyZone_ = -1;
  }

  // 5) Open-play & free-kick shot/cross threat planning
  const bool ballRetainedByUs = (match_->GetBallRetainer() == activeGk);
  const bool ballRetainedByOther = (match_->GetBallRetainer() != nullptr && !ballRetainedByUs);

  // Live guard for grounded standing catch clips (catch_scoop / catch_middle / catch_head):
  // if the ball is suddenly deflected, redirected sideways, passed behind the keeper, or taken by
  // a striker rounding the keeper before contact, abort the standing catch immediately so the GK
  // never finishes an empty-handed ball-cradle and can immediately dive or track on this same tick!
  if (motor_.IsInStandingCatch() && !motor_.IsHoldingAfterRecover() && !ballRetainedByUs &&
      !motor_.plan.isBallistic &&
      (motor_.state == MotorState::PUSH_OFF || motor_.state == MotorState::LANDING_SKID)) {
    bool abortCatch = deadBall || !match_->IsInPlay() || inSetPiece || ballRetainedByOther;
    if (!abortCatch) {
      if (ballLocal.coords[1] > motor_.pos.coords[1] + 0.35f) {
        abortCatch = true;
      } else if (ballVelLocal.coords[1] < -0.65f &&
                 Len2D(ballLocal.coords[0] - motor_.pos.coords[0], ballLocal.coords[1] - motor_.pos.coords[1]) > 0.75f) {
        abortCatch = true;
      } else if (!motor_.plan.isPenaltyChip) {
        float latMiss = std::fabs(ballLocal.coords[0] - motor_.pos.coords[0]);
        float predZ = ballLocal.coords[2];
        if (ballVelLocal.coords[1] > 1.0f && ballLocal.coords[1] <= motor_.pos.coords[1] + 0.25f) {
          const float dtCross = ClampF((motor_.pos.coords[1] - ballLocal.coords[1]) / ballVelLocal.coords[1], 0.0f, 0.85f);
          const float predX = ballLocal.coords[0] + ballVelLocal.coords[0] * dtCross;
          latMiss = std::fabs(predX - motor_.pos.coords[0]);
          predZ = std::max(kBallRadius, ballLocal.coords[2] + ballVelLocal.coords[2] * dtCross - 0.5f * kGravity * dtCross * dtCross);
        }
        if (latMiss > 0.72f || predZ > 2.38f) {
          abortCatch = true;
        }
      }
    }
    if (abortCatch) {
      motor_.AbortMissedCatch(0.16f);
      recheckTimer_ = 0.0f;
      shotAlreadyAttempted_ = false;
      lastPlanBallVelLocal_ = blunted::Vector3(0.0f, 0.0f, 0.0f);
    }
  }

  // Track whether the keeper has already executed a dive/jump attempt for the current unbroken
  // ball flight (e.g., missed a high chip/lob). Never launch a second dive into empty air for
  // the exact same untouched trajectory; immediately re-arm on any real kick, deflection,
  // post/crossbar rebound, or when the ball stops heading toward our goal.
  if (deadBall || !match_->IsInPlay() || inSetPiece || ballRetainedByUs || ballRetainedByOther) {
    shotAlreadyAttempted_ = false;
  } else if (shotAlreadyAttempted_) {
    if (ballVelLocal.coords[1] <= 0.8f) {
      shotAlreadyAttempted_ = false;
    } else {
      const float prevHSpd = Len2D(attemptTrackVelLocal_.coords[0], attemptTrackVelLocal_.coords[1]);
      const float dvxT = ballVelLocal.coords[0] - attemptTrackVelLocal_.coords[0];
      const float dvyT = ballVelLocal.coords[1] - attemptTrackVelLocal_.coords[1];
      float dvPerpT = Len2D(dvxT, dvyT);
      float dvFwdT = 0.0f;
      if (prevHSpd > 0.8f) {
        const float ux = attemptTrackVelLocal_.coords[0] / prevHSpd;
        const float uy = attemptTrackVelLocal_.coords[1] / prevHSpd;
        dvFwdT = dvxT * ux + dvyT * uy;
        dvPerpT = std::fabs(dvxT * (-uy) + dvyT * ux);
      }
      const bool midAirReboundZ = (ballLocal.coords[2] > 0.30f &&
                                   std::fabs(ballVelLocal.coords[2] - attemptTrackVelLocal_.coords[2]) > 2.5f);
      const bool newImpulse = (dvPerpT > 1.8f) || (dvFwdT > 1.5f) || (dvFwdT < -3.8f) || midAirReboundZ;
      if (newImpulse) {
        shotAlreadyAttempted_ = false;
      } else {
        attemptTrackVelLocal_ = ballVelLocal;
      }
    }
  }
  if (!shotAlreadyAttempted_ && !deadBall && match_->IsInPlay() && !inSetPiece &&
      !ballRetainedByUs && !ballRetainedByOther &&
      (motor_.state == MotorState::PUSH_OFF || motor_.state == MotorState::AIRBORNE) &&
      motor_.plan.valid &&
      motor_.plan.archetype != Archetype::NONE &&
      motor_.plan.archetype != Archetype::STAND_WATCH &&
      !motor_.IsInStandingCatch()) {
    shotAlreadyAttempted_ = true;
    attemptTrackVelLocal_ = ballVelLocal;
  }

  const bool pendingOpenPlayPlan =
      (motor_.state == MotorState::REACT_WAIT || motor_.state == MotorState::APPROACH) &&
      !motor_.plan.isPenalty;
  if (pendingOpenPlayPlan && (deadBall || !match_->IsInPlay() || inSetPiece || ballRetainedByUs || ballRetainedByOther)) {
    motor_.CancelPendingPlan();
  }
  if (!deadBall && match_->IsInPlay() && !inSetPiece && !ballRetainedByUs && !ballRetainedByOther &&
      motor_.state != MotorState::HOLDING_BALL && motor_.state != MotorState::DISTRIBUTE) {
    const float bSpeed = ballVelLocal.GetLength();
    // Distinguish genuine shots/passes/headers from calm 1v1 dribbling (mirrors keeper_v2_lab.gd:2335-2337):
    // never falsely commit a save dive or standing catch on a striker's dribble/knock-on rounding the GK!
    Player *desigCarrier = match_->GetDesignatedPossessionPlayer();
    const bool carrierIsOpp = (desigCarrier && desigCarrier->GetTeamID() != teamID_);
    const float dCarrierBall = carrierIsOpp
        ? (desigCarrier->GetPosition().Get2D() - ballWorld.Get2D()).GetLength()
        : 99.0f;
    const e_FunctionType carrierFunc = carrierIsOpp ? desigCarrier->GetCurrentFunctionType() : e_FunctionType_None;
    const bool carrierKicking = (carrierFunc == e_FunctionType_Shot ||
                                 carrierFunc == e_FunctionType_ShortPass ||
                                 carrierFunc == e_FunctionType_LongPass ||
                                 carrierFunc == e_FunctionType_HighPass ||
                                 carrierFunc == e_FunctionType_Header ||
                                 carrierFunc == e_FunctionType_Sliding);
    Player *lastP = match_->GetLastTouchPlayer();
    const e_FunctionType lastFunc = lastP ? lastP->GetCurrentFunctionType() : e_FunctionType_None;
    const bool lastKick = (lastFunc == e_FunctionType_Shot ||
                           lastFunc == e_FunctionType_ShortPass ||
                           lastFunc == e_FunctionType_LongPass ||
                           lastFunc == e_FunctionType_HighPass ||
                           lastFunc == e_FunctionType_Header);
    const bool oppDribblingCalm =
        carrierIsOpp && !carrierKicking && !lastKick &&
        ballLocal.coords[2] < 0.90f &&
        ((dCarrierBall < 2.65f && ballVelLocal.coords[1] < 9.5f && bSpeed < 10.5f) ||
         (dCarrierBall < 3.45f && bSpeed < 12.2f && std::fabs(ballVelLocal.coords[0]) > 2.2f));
    const bool oppDribblingDuringRush =
        manualKeeperRush && carrierIsOpp && dCarrierBall < 1.8f &&
        bSpeed < 10.5f && ballLocal.coords[2] < 0.75f;
    const bool slowLooseClaimActive =
        looseBoxClaim && !pendingOpenPlayPlan &&
        bSpeed < 10.5f && ballVelLocal.coords[1] < 9.2f && ballLocal.coords[2] < 2.4f;
    const bool headingToGoal = (ballVelLocal.coords[1] > 1.8f && ballLocal.coords[1] < kGoalLineY - 0.05f &&
                                ballLocal.coords[1] > -42.0f && bSpeed > 3.2f);
    const bool highCrossThreat = (ballLocal.coords[2] > 1.4f && bSpeed > 5.0f &&
                                  ballLocal.coords[1] > -22.0f && ballLocal.coords[1] < kGoalLineY - 0.5f &&
                                  std::fabs(ballLocal.coords[0]) < 22.0f);

    // Rebound urgency (mirrors keeper_v2_lab.gd:2359-2364 & 2471-2478): if a genuine second shot
    // heads toward goal while recovering from a prior dive, accelerate get-up (1.38x) and plan immediately!
    if (!motor_.CanCommitNow()) {
      if (!shotAlreadyAttempted_ && (headingToGoal || highCrossThreat) && !oppDribblingCalm && !slowLooseClaimActive && contactCooldown_ <= 0.0f) {
        deferredPlanPending_ = true;
        motor_.urgentRecover = true;
      }
    } else if (shotAlreadyAttempted_ || oppDribblingCalm || oppDribblingDuringRush || slowLooseClaimActive) {
      deferredPlanPending_ = false;
      motor_.urgentRecover = false;
      if (pendingOpenPlayPlan) {
        motor_.CancelPendingPlan();
      }
    } else {
      if (deferredPlanPending_) {
        recheckTimer_ = 0.0f;
        deferredPlanPending_ = false;
        motor_.urgentRecover = false;
      }
      if (headingToGoal || highCrossThreat) {
      // Detect true deflections/re-strikes (direction change, speed-up, or sudden impact block),
      // ignoring smooth straight-line turf friction deceleration so ground shots never flip-flop
      // or reset REACT_WAIT/APPROACH mid-flight!
      const float lastHSpd = Len2D(lastPlanBallVelLocal_.coords[0], lastPlanBallVelLocal_.coords[1]);
      const float dvx = ballVelLocal.coords[0] - lastPlanBallVelLocal_.coords[0];
      const float dvy = ballVelLocal.coords[1] - lastPlanBallVelLocal_.coords[1];
      float dvPerp = Len2D(dvx, dvy);
      float dvFwd = 0.0f;
      if (lastHSpd > 1.0f) {
        const float ux = lastPlanBallVelLocal_.coords[0] / lastHSpd;
        const float uy = lastPlanBallVelLocal_.coords[1] / lastHSpd;
        dvFwd = dvx * ux + dvy * uy;
        dvPerp = std::fabs(dvx * (-uy) + dvy * ux);
      }
      const bool midAirDeflectZ = (ballLocal.coords[2] > 0.32f &&
                                   std::fabs(ballVelLocal.coords[2] - lastPlanBallVelLocal_.coords[2]) > 5.5f);
      const bool trueDeflection = (dvPerp > 2.4f) || (dvFwd > 2.2f) || (dvFwd < -6.5f) || midAirDeflectZ;
      const bool noActivePlan = (!motor_.plan.valid ||
                                 motor_.plan.archetype == Archetype::NONE ||
                                 motor_.plan.archetype == Archetype::STAND_WATCH);
      const bool shouldEvaluate = (noActivePlan && recheckTimer_ <= 0.0f) || trueDeflection;
      if (shouldEvaluate) {
        const bool hadPendingPlan =
            (motor_.state == MotorState::REACT_WAIT || motor_.state == MotorState::APPROACH);
        const float elapsedReact = hadPendingPlan ? motor_.timeSincePlan : 0.0f;

        PlanConfig cfg;
        cfg.gkSkill = gkSkill;
        cfg.reactionScale = gkReactionScale;
        cfg.isPenalty = false;
        cfg.penaltyZone = -1;
        cfg.ballSpinZ = ballSpinZ;
        cfg.ballTopspin = ballTopspin;
        cfg.keeperVel = motor_.vel;
        cfg.isFreeKick = fkWallLatched_;
        if (fkWallLatched_) {
          cfg.wallCenter = fkWallCenterLocal_;
          cfg.wallHalfWidth = fkWallHalfWidth_;
        }
        cfg.inFlightRecheck = (!noActivePlan && (motor_.state == MotorState::SET_STANCE || hadPendingPlan));

        // Disallow calm standing catch-and-cradle animations when an opponent is right in the
        // keeper's face (tight 1v1 scramble / striker rounding GK / close poke past body).
        float minOppToGk = 99.0f;
        Team *oppT = match_->GetTeam(abs(teamID_ - 1));
        if (oppT) {
          std::vector<Player *> opps;
          oppT->GetActivePlayers(opps);
          const blunted::Vector3 gkW = LocalToWorldPos(motor_.pos, side);
          for (Player *o : opps) {
            if (!o || !o->IsActive()) continue;
            const float dOg = (o->GetPosition().Get2D() - gkW.Get2D()).GetLength();
            if (dOg < minOppToGk) minOppToGk = dOg;
          }
        }
        cfg.allowStandingCatch = (minOppToGk >= 2.55f) &&
                                 !(carrierIsOpp && dCarrierBall < 2.65f && bSpeed < 14.5f);

        SavePlan candidate = KeeperV2Brain::PlanSave(motor_.pos, motor_.yaw, ballLocal, ballVelLocal, cfg);
        if (candidate.valid && candidate.archetype != Archetype::NONE &&
            candidate.archetype != Archetype::STAND_WATCH) {
          if (hadPendingPlan && !trueDeflection) {
            candidate.reactionS = std::max(0.0f, candidate.reactionS - elapsedReact);
          } else if (hadPendingPlan) {
            // Preserve at least half of already-elapsed reaction on true deflection so keeper never freezes forever
            candidate.reactionS = std::max(0.0f, candidate.reactionS - elapsedReact * 0.5f);
          }
          motor_.CommitPlan(candidate);
          lastPlanBallVelLocal_ = ballVelLocal;
          recheckTimer_ = 0.14f;
        } else {
          if (pendingOpenPlayPlan) {
            motor_.CancelPendingPlan();
          }
          lastPlanBallVelLocal_ = ballVelLocal;
          recheckTimer_ = 0.08f;
        }
      }
    } else if (pendingOpenPlayPlan) {
      // Shot was blocked or deflected away from goal during REACT_WAIT/APPROACH: abort dive cleanly!
      motor_.CancelPendingPlan();
      lastPlanBallVelLocal_ = ballVelLocal;
    }
    }
  } else {
    deferredPlanPending_ = false;
    motor_.urgentRecover = false;
  }

  // 6) Feed human movement stick while holding the ball in hands, then advance KeeperV2Motor FSM + pose blending
  if (motor_.state == MotorState::HOLDING_BALL && !match_->IsShootoutActive() &&
      team && team->GetHumanGamerCount() > 0 && match_->GetBallRetainer() == activeGk) {
    HumanGamer *gamer = team->GetHumanGamerControllingPlayer(activeGk);
    IHIDevice *hid = gamer ? gamer->GetHIDevice() : team->GetHumanGamerDevice(0);
    if (hid) {
      const blunted::Vector3 stickWorld = hid->GetDirection();
      const bool sprinting = hid->GetButton(e_ButtonFunction_Sprint);
      motor_.SetHoldMoveInput(WorldToLocalVec(stickWorld, side), sprinting);
    } else {
      motor_.SetHoldMoveInput(blunted::Vector3(0.0f, 0.0f, 0.0f), false);
    }
  } else {
    motor_.SetHoldMoveInput(blunted::Vector3(0.0f, 0.0f, 0.0f), false);
  }
  KeeperPose worldPoseLocal = motor_.Step(kDt, stanceTarget, ballLocal, ballVelLocal, ballSpinZ);

  // Clamp keeper root inside pitch / goal mouth bounds; allow stepping past the 16.5 m box line
  // during manual KeeperRush whenever the ball is outside the box so ShouldControlKeeper hands off
  // cleanly to sweeper Humanoid regardless of how far up the pitch the opponent is.
  const bool allowSweeperStepOut =
      manualKeeperRush &&
      !IsInsideOwnPenaltyBox(ballWorld, side, 0.0f);
  const float clampHalfX = allowSweeperStepOut ? 21.5f : 19.5f;
  const float clampDepthY = allowSweeperStepOut ? 17.5f : 16.2f;
  const float zMult = activeGk->CastHumanoid() ? (activeGk->GetPlayerData()->GetHeight() / defaultPlayerHeight) : 1.0f;
  const float swayX = (worldPoseLocal.bones[kBonePlayer].pos.coords[0] - motor_.pos.coords[0]) * zMult;
  const float swayY = (worldPoseLocal.bones[kBonePlayer].pos.coords[1] - motor_.pos.coords[1]) * zMult;
  motor_.pos.coords[0] = ClampF(motor_.pos.coords[0], -clampHalfX, clampHalfX);
  motor_.pos.coords[1] = ClampF(motor_.pos.coords[1], kGoalLineY - clampDepthY, kGoalLineY + 1.8f);
  // Preserve authentic pelvis weight-shift sway from BuildWorldPose (scaled by height zMult) so
  // planted feet in idle / idle_ball / strafe stay glued to the grass instead of moonwalking!
  worldPoseLocal.bones[kBonePlayer].pos.coords[0] = motor_.pos.coords[0] + swayX;
  worldPoseLocal.bones[kBonePlayer].pos.coords[1] = motor_.pos.coords[1] + swayY;

  // 7) Full-body analytical 2-bone C++ IK (head gaze, live micro-correction, 3-zone arms + top-hand
  // rule, torso follow, two-hand hold grip, trailing-leg foot save, ground floor clamp).
  // Runs BEFORE contact and SyncPoseToHumanoid so collision and rendered gloves are 100% identical!
  KeeperIkSolveResult ikRes = KeeperV2Ik::Solve(
      worldPoseLocal, motor_, ballLocal, ballVelLocal, ballRetainedByUs, zMult, kDt, ikState_);
  KeeperSkeletonFK fk = ikRes.fk;
  const blunted::Vector3 palmMidLocal = (fk.leftPalm + fk.rightPalm) * 0.5f;
  const blunted::Vector3 palmMidWorld = LocalToWorldPos(palmMidLocal, side);

  // 8) Contact resolution (single source of truth — BallBodyCollider skips active KeeperV2 GK!)
  if (!deadBall && match_->IsInPlay() && !inSetPiece && !ballRetainedByUs && !ballRetainedByOther &&
      contactCooldown_ <= 0.0f && motor_.state != MotorState::DISTRIBUTE) {
    const float quickDist = Len2D(ballLocal.coords[0] - motor_.pos.coords[0],
                                  ballLocal.coords[1] - motor_.pos.coords[1]);
    if (quickDist < 2.8f) {
      const bool isSmotherDive =
          motor_.plan.valid && motor_.plan.archetype == Archetype::RUSH_SMOTHER && IsInDiveChain();
      const bool isCalmStandingCatch =
          motor_.plan.valid && motor_.plan.wantCatch && !motor_.plan.isBallistic && IsInDiveChain();
      ContactContext cctx;
      cctx.isCatch = (motor_.plan.valid && motor_.plan.wantCatch) ||
                     isSmotherDive || isCalmStandingCatch ||
                     ((manualKeeperRush || looseBoxClaim) && ballVelLocal.GetLength() < 10.5f);
      cctx.isLob = motor_.plan.valid && motor_.plan.isLob;
      cctx.isTipOver = motor_.plan.valid && (motor_.plan.archetype == Archetype::TIP_OVER);
      cctx.allowCatch = IsInsideOwnPenaltyBox(ballWorld, side) && !backpassNow;

      ContactResult res = KeeperV2Contact::CheckAndResolve(
          prevBallLocal, ballLocal, ballVelLocal, fk, cctx, gkSkill);

      // During an active smother dive at a dribbler's feet or non-animated loose-ball pickup,
      // grant a tight physical wrap catch ONLY when the gloves/chest actually reach the ball
      // (<= 18.5 cm center-to-center = 11 cm ball + 7.5 cm glove/chest). Standing catch clips
      // (catch_scoop/middle/head) rely strictly on KeeperV2Contact so the ball never magnets early!
      if ((isSmotherDive || (looseBoxClaim && !isCalmStandingCatch)) && cctx.allowCatch &&
          ballLocal.coords[2] <= (looseBoxClaim ? 1.55f : 0.65f) &&
          ballVelLocal.GetLength() < 10.5f &&
          (!res.hit || !res.caught)) {
        const float dPalms = (ballLocal - palmMidLocal).GetLength();
        const float dLPalm = (ballLocal - fk.leftPalm).GetLength();
        const float dRPalm = (ballLocal - fk.rightPalm).GetLength();
        const float dChest = (ballLocal - fk.middle).GetLength();
        const float dWrap = std::min(std::min(dPalms, dChest), std::min(dLPalm, dRPalm));
        if (dWrap <= 0.185f || (res.hit && dWrap <= 0.21f)) {
          res.hit = true;
          res.caught = true;
          res.part = ContactPart::HAND;
          res.hitPos = palmMidLocal;
          res.newVel = blunted::Vector3(0.0f, 0.0f, 0.0f);
        }
      }

      if (res.hit) {
        contactCount_++;
        if (res.caught) {
          match_->SetBallRetainer(activeGk);
          team->SetLastTouchPlayer(activeGk, e_TouchType_Intentional_Nonkicked);
          // Latch the exact post-IK palm midpoint already computed on tick T (0 mm jump on tick T
          // and 0 mm jump on tick T+1, avoiding a double IK solve / double reach-boost on the
          // catch frame!), then cushion smoothly from here into the clip's cradle over 240 ms.
          blunted::Vector3 catchPosLocal = palmMidLocal;
          catchPosLocal.coords[2] = std::max(kBallRadius, catchPosLocal.coords[2]);
          KeeperV2Ik::NotifyCatch(worldPoseLocal, catchPosLocal, zMult, ikState_);
          const blunted::Vector3 caughtMidWorld = LocalToWorldPos(catchPosLocal, side);
          ball->SetPosition(caughtMidWorld);
          ball->SetMomentum(blunted::Vector3(0.0f, 0.0f, 0.0f));
          ball->SetRotation(0.0f, 0.0f, 0.0f, 1.0f);
          ball->TriggerBallTouchSound(0.45f);
          motor_.EnterHoldingBall();
          holdTimer_ = 0.0f;
          contactCooldown_ = 0.25f;
          if (team->GetHumanGamerCount() > 0 && !match_->IsShootoutActive()) {
            team->SelectPlayer(activeGk);
          }
        } else {
          KeeperV2Ik::NotifyDeflect(ikRes, ikState_);
          const blunted::Vector3 newVelWorld = LocalToWorldVec(res.newVel, side);
          // Crisp immediate glove separation (mirrors keeper_v2_lab.gd:2515) so deflected ball
          // cleanly leaves the palm without lingering inside the hand capsule on tick T+1.
          const float nvLen = res.newVel.GetLength();
          if (nvLen > 0.5f) {
            blunted::Vector3 sepLocal = ballLocal + res.newVel * (0.16f / nvLen);
            sepLocal.coords[2] = std::max(kBallRadius, sepLocal.coords[2]);
            ball->SetPosition(LocalToWorldPos(sepLocal, side));
          }
          ball->Touch(newVelWorld);
          ball->SetRotation(0.0f, 0.0f, 0.0f, 0.45f);
          ball->TriggerBallTouchSound(0.75f);
          team->SetLastTouchPlayer(activeGk, e_TouchType_Accidental);
          contactCooldown_ = 0.18f;
          lastPlanBallVelLocal_ = res.newVel;
          attemptTrackVelLocal_ = res.newVel;
          if (res.newVel.coords[1] <= 0.8f) {
            shotAlreadyAttempted_ = false;
          }
        }
      }
    }
  }

  // 9) Ball pinning & distribution during HOLDING_BALL / DISTRIBUTE
  HandleHoldingAndDistribution(activeGk, side, kDt, fk);

  // 10) Sync post-IK pose, spatialState, currentAnim, functionType, and 14 bones into HumanoidBase & TemporalSmoother
  SyncPoseToHumanoid(activeGk, side, worldPoseLocal);
  UpdateIkTelemetry(activeGk, side);
  if (ikTelemetry_.active) {
    ikTelemetry_.cppIkBaked = true;
    ikTelemetry_.ikArmWeight = ikRes.armWeight;
    ikTelemetry_.ikLeftWeight = ikRes.leftArmWeight;
    ikTelemetry_.ikRightWeight = ikRes.rightArmWeight;
    ikTelemetry_.ikTargetWorld = LocalToWorldPos(ikRes.targetBallLocal, side);
  }
}

void KeeperV2Controller::HandleHoldingAndDistribution(Player *gk, int side, float dt,
                                                      const KeeperSkeletonFK &fk) {
  if (!match_ || !gk) return;
  Ball *ball = match_->GetBall();
  Team *team = match_->GetTeam(teamID_);
  const bool retained = (match_->GetBallRetainer() == gk);

  if (!retained) {
    if (motor_.state == MotorState::HOLDING_BALL) {
      // Ball was externally released (e.g. referee reset): smoothly return to stance
      motor_.ReturnToStanceSmooth(0.26f);
    }
    holdTimer_ = 0.0f;
    dropKickDropped_ = false;
    distChargeActive_ = false;
    distChargeTime_ = 0.0f;
    distPrevBtnShort_ = true;
    distPrevBtnHigh_ = true;
    distPrevBtnShot_ = true;
    distPrevBtnLong_ = true;
    distTargetMate_ = nullptr;
    return;
  }

  // Keep ball pinned accurately to the gloves (two-hand midpoint during hold/step-out, blending
  // cleanly onto the throwing palm during DISTRIBUTE windup, and dropping from left hand onto
  // the kicking instep between drop_frame=58 and touch=103 during drop_kick!).
  if (!(motor_.state == MotorState::DISTRIBUTE && motor_.distributeReleased)) {
    const blunted::Vector3 palmMidLocal = (fk.leftPalm + fk.rightPalm) * 0.5f;
    blunted::Vector3 pinLocal = palmMidLocal;
    if (motor_.IsDistributeWindup()) {
      const float pdist = (fk.leftPalm - fk.rightPalm).GetLength();
      const float uBall = ClampF((0.54f - pdist) / 0.24f, 0.0f, 1.0f);
      const float twoW = uBall * uBall * (3.0f - 2.0f * uBall);
      if (motor_.distributeKind == DistributeKind::kDropKick) {
        constexpr float kDropFrame = 58.0f;
        constexpr float kKickFrame = 103.0f;
        if (motor_.activeFrame < kDropFrame) {
          dropKickDropped_ = false;
          pinLocal = fk.leftPalm * (1.0f - twoW) + palmMidLocal * twoW;
        } else {
          if (!dropKickDropped_) {
            dropKickDropped_ = true;
            dropKickStartFrame_ = motor_.activeFrame;
            dropKickStartLocal_ = fk.leftPalm;
            // Pre-compute the FIXED strike point on frame kKickFrame (103) using authored root motion
            // + FK of the kick pose, so the ball is tossed forward-and-down ahead of the stepping keeper
            // instead of being dragged backward by the live right-leg backswing!
            const blunted::Vector3 fwdLocal(std::sin(motor_.yaw), -std::cos(motor_.yaw), 0.0f);
            if (clips_) {
              const blunted::Vector3 rNow = clips_->SampleAuthoredRoot("drop_kick", motor_.activeFrame);
              const blunted::Vector3 rKick = clips_->SampleAuthoredRoot("drop_kick", kKickFrame);
              blunted::Quaternion qYaw;
              qYaw.SetAngleAxis(motor_.yaw, blunted::Vector3(0.0f, 0.0f, 1.0f));
              qYaw.Normalize();
              const blunted::Vector3 deltaW = qYaw * blunted::Vector3(
                  rKick.coords[0] - rNow.coords[0], rKick.coords[1] - rNow.coords[1], 0.0f);
              const blunted::Vector3 futureRoot(
                  ClampF(motor_.pos.coords[0] + deltaW.coords[0], -19.5f, 19.5f),
                  ClampF(motor_.pos.coords[1] + deltaW.coords[1], kGoalLineY - 16.2f, kGoalLineY + 1.8f),
                  0.0f);
              KeeperPose strikePose = clips_->SamplePoseLocal("drop_kick", kKickFrame);
              strikePose.bones[kBonePlayer].pos = blunted::Vector3(
                  futureRoot.coords[0], futureRoot.coords[1], strikePose.bones[kBonePlayer].pos.coords[2]);
              strikePose.bones[kBonePlayer].rot = qYaw;
              const float zMult = (gk && gk->CastHumanoid())
                  ? (gk->GetPlayerData()->GetHeight() / defaultPlayerHeight)
                  : 1.0f;
              const KeeperSkeletonFK strikeFk = KeeperV2Contact::ComputeSkeletonFK(strikePose, zMult);
              dropKickStrikeLocal_ = blunted::Vector3(
                  strikeFk.rightBoot.coords[0] + fwdLocal.coords[0] * 0.16f,
                  strikeFk.rightBoot.coords[1] + fwdLocal.coords[1] * 0.16f,
                  ClampF(strikeFk.rightBoot.coords[2] + 0.12f, kBallRadius + 0.05f, 0.65f));
            } else {
              dropKickStrikeLocal_ = blunted::Vector3(
                  dropKickStartLocal_.coords[0] + fwdLocal.coords[0] * 1.45f,
                  dropKickStartLocal_.coords[1] + fwdLocal.coords[1] * 1.45f,
                  0.35f);
            }
          }
          const float dropDur = std::max(0.05f, (kKickFrame - dropKickStartFrame_) * 0.01f);
          const float tSec = ClampF((motor_.activeFrame - dropKickStartFrame_) * 0.01f, 0.0f, dropDur);
          const float uDrop = tSec / dropDur;
          const float z0 = std::max(kBallRadius + 0.05f, dropKickStartLocal_.coords[2]);
          const float zEnd = std::max(kBallRadius, dropKickStrikeLocal_.coords[2]);
          // Exact ballistic forward-down toss from left hand straight onto the swinging right instep
          const float vz0 = (zEnd - z0 + 0.5f * kGravity * dropDur * dropDur) / dropDur;
          const float zBall = z0 + vz0 * tSec - 0.5f * kGravity * tSec * tSec;
          pinLocal = blunted::Vector3(
              dropKickStartLocal_.coords[0] * (1.0f - uDrop) + dropKickStrikeLocal_.coords[0] * uDrop,
              dropKickStartLocal_.coords[1] * (1.0f - uDrop) + dropKickStrikeLocal_.coords[1] * uDrop,
              std::max(kBallRadius, zBall));
        }
      } else {
        // throw_roll & throw_overhand: ball sits on right throwing palm as soon as left hand opens
        pinLocal = fk.rightPalm * (1.0f - twoW) + palmMidLocal * twoW;
      }
    } else {
      dropKickDropped_ = false;
    }
    pinLocal.coords[2] = std::max(kBallRadius, pinLocal.coords[2]);
    ball->SetPosition(LocalToWorldPos(pinLocal, side));
    ball->SetMomentum(blunted::Vector3(0.0f, 0.0f, 0.0f));
    ball->SetRotation(0.0f, 0.0f, 0.0f, 1.0f);
  }

  // Shootout rule (spec §5.4.3 #5): NEVER distribute after catching a penalty in shootout!
  if (match_->IsShootoutActive()) {
    return;
  }

  if (motor_.state == MotorState::HOLDING_BALL) {
    holdTimer_ += dt;

    bool triggerDistribute = false;
    DistributeKind chosenKind = DistributeKind::kRoll;
    blunted::Vector3 chosenTargetLocal(0.0f, motor_.pos.coords[1] - 18.0f, 0.0f);
    Player *chosenMate = nullptr;

    // Check human input if this team has a human gamer
    HumanGamer *gamer = (team && team->GetHumanGamerCount() > 0)
        ? team->GetHumanGamerControllingPlayer(gk)
        : nullptr;
    IHIDevice *hid = gamer ? gamer->GetHIDevice()
                           : ((team && team->GetHumanGamerCount() > 0) ? team->GetHumanGamerDevice(0) : nullptr);

    if (hid) {
      const bool btnShort = hid->GetButton(e_ButtonFunction_ShortPass); // A: tap=roll, hold=overhand throw
      const bool btnHigh = hid->GetButton(e_ButtonFunction_HighPass);   // B: charged punt / drop-kick
      const bool btnShot = hid->GetButton(e_ButtonFunction_Shot);       // X: instant full-power punt to center
      const bool btnLong = hid->GetButton(e_ButtonFunction_LongPass);   // Y: drop ball to feet & dribble

      const bool shortPressed = btnShort && !distPrevBtnShort_;
      const bool highPressed = btnHigh && !distPrevBtnHigh_;
      const bool shotPressed = btnShot && !distPrevBtnShot_;
      const bool longPressed = btnLong && !distPrevBtnLong_;

      distPrevBtnShort_ = btnShort;
      distPrevBtnHigh_ = btnHigh;
      distPrevBtnShot_ = btnShot;
      distPrevBtnLong_ = btnLong;

      const float maxChargeSec = std::max(0.05f, static_cast<float>(keeperDistChargeMax_ms) * 0.001f);
      const float throwThresholdSec = static_cast<float>(keeperHandThrowCharge_ms) * 0.001f;

      auto pickTeammate = [&](const blunted::Vector3 &aimWorld, float nearDist, float farDist, float charge) -> Player * {
        if (!team) return nullptr;
        std::vector<blunted::Vector3> candidates;
        std::vector<Player *> candidatePlayers;
        std::vector<Player *> allMates;
        team->GetActivePlayers(allMates);
        for (Player *mate : allMates) {
          if (!mate || mate == gk || !mate->IsActive()) continue;
          if (mate->GetFormationEntry().role == e_PlayerRole_GK) continue;
          const blunted::Vector3 mLoc = WorldToLocalPos(mate->GetPosition(), side);
          if (mLoc.coords[1] > motor_.pos.coords[1] - 2.0f) continue; // only teammates ahead toward pitch
          candidates.push_back(mate->GetPosition());
          candidatePlayers.push_back(mate);
        }
        const int idx = keeperlogic::SelectDistributionTarget(
            candidates, gk->GetPosition(), aimWorld, nearDist, farDist, charge);
        return (idx >= 0) ? candidatePlayers[static_cast<size_t>(idx)] : nullptr;
      };

      auto resolveAimDirs = [&](blunted::Vector3 &outDirWorld, blunted::Vector3 &outDirLocal) {
        blunted::Vector3 stickWorld = hid->GetDirection();
        if (stickWorld.GetLength() >= 0.25f) {
          stickWorld.Normalize();
          outDirWorld = stickWorld;
          outDirLocal = WorldToLocalVec(stickWorld, side);
        } else {
          outDirLocal = blunted::Vector3(std::sin(motor_.yaw), -std::cos(motor_.yaw), 0.0f);
          outDirWorld = LocalToWorldVec(outDirLocal, side).GetNormalized(blunted::Vector3(-static_cast<float>(side), 0.0f, 0.0f));
        }
      };

      if (distChargeActive_) {
        const bool held = hid->GetButton(distChargeButton_);
        bool fireNow = false;
        if (held) {
          distChargeTime_ += dt;
          if (distChargeTime_ >= maxChargeSec) {
            distChargeTime_ = maxChargeSec;
            fireNow = true;
          }
        } else {
          fireNow = true;
        }

        if (fireNow) {
          const float chargeRatio = ClampF(distChargeTime_ / maxChargeSec, 0.0f, 1.0f);
          blunted::Vector3 dirWorld, dirLocal;
          resolveAimDirs(dirWorld, dirLocal);

          if (distChargeButton_ == e_ButtonFunction_ShortPass) {
            if (distChargeTime_ >= throwThresholdSec) {
              chosenKind = DistributeKind::kOverhand;
              const float throwCharge = ClampF(
                  (distChargeTime_ - throwThresholdSec) / std::max(0.05f, maxChargeSec - throwThresholdSec),
                  0.0f, 1.0f);
              const float distM = 20.0f + throwCharge * 18.0f; // 20..38 m
              chosenMate = pickTeammate(dirWorld, 16.0f, 40.0f, throwCharge);
              if (chosenMate) {
                chosenTargetLocal = WorldToLocalPos(chosenMate->GetPosition(), side);
              } else {
                chosenTargetLocal = blunted::Vector3(
                    motor_.pos.coords[0] + dirLocal.coords[0] * distM,
                    motor_.pos.coords[1] + dirLocal.coords[1] * distM,
                    0.0f);
              }
            } else {
              chosenKind = DistributeKind::kRoll;
              const float rollCharge = ClampF(distChargeTime_ / std::max(0.05f, throwThresholdSec), 0.0f, 1.0f);
              const float distM = 11.0f + rollCharge * 6.0f; // 11..17 m
              chosenMate = pickTeammate(dirWorld, 6.0f, 22.0f, rollCharge);
              if (chosenMate) {
                chosenTargetLocal = WorldToLocalPos(chosenMate->GetPosition(), side);
              } else {
                chosenTargetLocal = blunted::Vector3(
                    motor_.pos.coords[0] + dirLocal.coords[0] * distM,
                    motor_.pos.coords[1] + dirLocal.coords[1] * distM,
                    0.0f);
              }
            }
          } else {
            // e_ButtonFunction_HighPass (B): charged directed drop-kick / punt
            chosenKind = DistributeKind::kDropKick;
            const float distM = 24.0f + chargeRatio * 34.0f; // 24..58 m
            chosenMate = pickTeammate(dirWorld, 22.0f, 58.0f, chargeRatio);
            if (chosenMate) {
              chosenTargetLocal = WorldToLocalPos(chosenMate->GetPosition(), side);
            } else {
              chosenTargetLocal = blunted::Vector3(
                  motor_.pos.coords[0] + dirLocal.coords[0] * distM,
                  motor_.pos.coords[1] + dirLocal.coords[1] * distM,
                  0.0f);
            }
          }

          triggerDistribute = true;
          distChargeActive_ = false;
          distChargeTime_ = 0.0f;
        }
      } else {
        // Fresh button presses while holding the ball in hands
        if (longPressed) {
          // Y (LongPass): put the ball down at feet and continue dribbling as an outfield player.
          const blunted::Vector3 palmMidLocal = (fk.leftPalm + fk.rightPalm) * 0.5f;
          blunted::Vector3 facingLocal(std::sin(motor_.yaw), -std::cos(motor_.yaw), 0.0f);
          if (facingLocal.coords[1] > -0.2f) {
            // Ensure we never drop the ball backward toward our own goal line
            facingLocal = blunted::Vector3(facingLocal.coords[0] * 0.5f, -1.0f, 0.0f).GetNormalized(blunted::Vector3(0.0f, -1.0f, 0.0f));
          }
          blunted::Vector3 dropLocal(
              motor_.pos.coords[0] + facingLocal.coords[0] * 0.48f,
              std::min(motor_.pos.coords[1] + facingLocal.coords[1] * 0.48f, kGoalLineY - 0.35f),
              ClampF(palmMidLocal.coords[2], 0.45f, 0.78f));
          ball->SetPosition(LocalToWorldPos(dropLocal, side));
          match_->KeeperDropToFeet(teamID_);
          const blunted::Vector3 dropVelLocal(facingLocal.coords[0] * 0.65f, facingLocal.coords[1] * 0.65f, -0.35f);
          ball->Touch(LocalToWorldVec(dropVelLocal, side));
          ball->TriggerBallTouchSound(0.30f);
          if (team) {
            team->SetLastTouchPlayer(gk, e_TouchType_Intentional_Nonkicked);
            team->SelectPlayer(gk);
          }
          if (gamer && gamer->GetHumanController()) {
            gamer->GetHumanController()->Reset();
          }
          backpassDelegated_ = true;
          contactCooldown_ = 0.65f;
          holdTimer_ = 0.0f;
          dropKickDropped_ = false;
          distChargeActive_ = false;
          distChargeTime_ = 0.0f;
          distTargetMate_ = nullptr;
          motor_.ReturnToStanceSmooth(0.20f);
          return;
        } else if (shotPressed) {
          // X (Shot): instant full-power drop-kick / punt straight toward center of pitch.
          chosenKind = DistributeKind::kDropKick;
          chosenMate = nullptr;
          chosenTargetLocal = blunted::Vector3(motor_.pos.coords[0], motor_.pos.coords[1] - 56.0f, 0.0f);
          triggerDistribute = true;
        } else if (shortPressed) {
          // A (ShortPass): start charging (short tap < 200ms = low roll, hold >= 200ms = overhand throw)
          distChargeActive_ = true;
          distChargeButton_ = e_ButtonFunction_ShortPass;
          distChargeTime_ = dt;
        } else if (highPressed) {
          // B (HighPass): start charging directed drop-kick / punt
          distChargeActive_ = true;
          distChargeButton_ = e_ButtonFunction_HighPass;
          distChargeTime_ = dt;
        }
      }
    } else {
      distChargeActive_ = false;
      distChargeTime_ = 0.0f;
      distPrevBtnShort_ = true;
      distPrevBtnHigh_ = true;
      distPrevBtnShot_ = true;
      distPrevBtnLong_ = true;
    }

    // AI auto-distribute (after 0.65 s calm pause) OR human timeout safety (5.5 s, or 7.2 s if actively charging)
    const float autoThreshold = hid ? (distChargeActive_ ? 7.2f : 5.5f) : 0.65f;
    if (!triggerDistribute && holdTimer_ >= autoThreshold) {
      distChargeActive_ = false;
      distChargeTime_ = 0.0f;
      triggerDistribute = true;
      if (match_->IsSoloArenaMode()) {
        // In 1v1 arena mode, pass/throw the ball right back to the human striker so the player
        // can immediately resume attacking without chasing the ball out to the flanks.
        blunted::Vector3 targetLocal(0.0f, kGoalLineY - 18.0f, 0.0f);
        Team *oppTeam = match_->GetTeam(1 - teamID_);
        if (oppTeam) {
          Player *striker = nullptr;
          float bestDist = 1e9f;
          std::vector<Player *> opps;
          oppTeam->GetActivePlayers(opps);
          for (Player *o : opps) {
            if (!o || !o->IsActive()) continue;
            if (o->GetExternalController() != nullptr) {
              striker = o;
              break;
            }
            const blunted::Vector3 oLoc = WorldToLocalPos(o->GetPosition(), side);
            const float d = Len2D(oLoc.coords[0] - motor_.pos.coords[0], oLoc.coords[1] - motor_.pos.coords[1]);
            if (d < bestDist) {
              bestDist = d;
              striker = o;
            }
          }
          if (striker) {
            const blunted::Vector3 oLoc = WorldToLocalPos(striker->GetPosition(), side);
            targetLocal = blunted::Vector3(
                oLoc.coords[0],
                std::min(oLoc.coords[1], motor_.pos.coords[1] - 8.5f),
                0.0f);
          }
        }
        const float distToStriker = Len2D(targetLocal.coords[0] - motor_.pos.coords[0],
                                          targetLocal.coords[1] - motor_.pos.coords[1]);
        chosenKind = (distToStriker > 19.0f) ? DistributeKind::kOverhand : DistributeKind::kRoll;
        chosenTargetLocal = targetLocal;
      } else {
        // Pick best open forward teammate
        Player *bestMate = nullptr;
        float bestScore = -1e9f;
        std::vector<Player *> mates;
        if (team) team->GetActivePlayers(mates);
        for (Player *m : mates) {
          if (!m || m == gk || !m->IsActive()) continue;
          const blunted::Vector3 mLoc = WorldToLocalPos(m->GetPosition(), side);
          const float dx = mLoc.coords[0] - motor_.pos.coords[0];
          const float dy = mLoc.coords[1] - motor_.pos.coords[1];
          if (dy > -5.0f) continue; // must be clearly ahead toward pitch (-Y)
          const float dist = Len2D(dx, dy);
          if (dist < 6.0f || dist > 52.0f) continue;
          const float yawAbs = std::fabs(std::atan2(dx, -dy));
          if (yawAbs > 1.25f) continue;
          const float oppSpace = m->GetClosestOpponentDistance();
          const float sc = std::min(oppSpace, 12.0f) * 2.0f - std::fabs(dist - 20.0f) * 0.25f - yawAbs * 3.0f;
          if (sc > bestScore) {
            bestScore = sc;
            bestMate = m;
          }
        }

        if (bestMate) {
          chosenMate = bestMate;
          chosenTargetLocal = WorldToLocalPos(bestMate->GetPosition(), side);
          const float dist = Len2D(chosenTargetLocal.coords[0] - motor_.pos.coords[0],
                                   chosenTargetLocal.coords[1] - motor_.pos.coords[1]);
          if (dist > 34.0f) chosenKind = DistributeKind::kDropKick;
          else if (dist > 18.0f) chosenKind = DistributeKind::kOverhand;
          else chosenKind = DistributeKind::kRoll;
        } else {
          chosenKind = DistributeKind::kOverhand;
          chosenTargetLocal = blunted::Vector3(0.0f, motor_.pos.coords[1] - 24.0f, 0.0f);
        }
      }
    }

    if (triggerDistribute) {
      dropKickDropped_ = false;
      distTargetMate_ = chosenMate;
      motor_.StartDistribute(chosenTargetLocal, chosenKind);
      holdTimer_ = 0.0f;
    }
  } else if (motor_.state == MotorState::DISTRIBUTE) {
    distChargeActive_ = false;
    distChargeTime_ = 0.0f;
    distPrevBtnShort_ = true;
    distPrevBtnHigh_ = true;
    distPrevBtnShot_ = true;
    distPrevBtnLong_ = true;
    if (motor_.distributeJustReleased) {
      match_->SetBallRetainer(nullptr);
      if (distTargetMate_ && distTargetMate_->IsActive() && team && team->GetHumanGamerCount() > 0) {
        team->SelectPlayer(distTargetMate_);
      }
      distTargetMate_ = nullptr;
      match_->ReleaseKeeperControl(teamID_);
      const float dx = motor_.distributeTarget.coords[0] - motor_.pos.coords[0];
      const float dy = motor_.distributeTarget.coords[1] - motor_.pos.coords[1];
      const float dist = std::max(8.0f, Len2D(dx, dy));
      const float dirX = dx / dist;
      const float dirY = dy / dist;

      float hSpd = 16.0f;
      float vz = 0.8f;
      blunted::Vector3 releaseLocal;
      if (motor_.distributeKind == DistributeKind::kDropKick) {
        hSpd = ClampF(dist * 0.52f + 6.0f, 18.0f, 32.0f);
        vz = ClampF(dist * 0.19f + 2.8f, 6.8f, 13.0f);
        releaseLocal = blunted::Vector3(
            fk.rightBoot.coords[0] + dirX * 0.16f,
            fk.rightBoot.coords[1] + dirY * 0.16f,
            ClampF(fk.rightBoot.coords[2] + 0.12f, kBallRadius + 0.05f, 0.65f));
      } else if (motor_.distributeKind == DistributeKind::kOverhand) {
        hSpd = ClampF(dist * 0.62f + 5.5f, 15.0f, 25.5f);
        vz = ClampF(dist * 0.17f + 2.0f, 4.2f, 8.0f);
        releaseLocal = blunted::Vector3(
            fk.rightPalm.coords[0] + dirX * 0.14f,
            fk.rightPalm.coords[1] + dirY * 0.14f,
            ClampF(fk.rightPalm.coords[2], 0.45f, 2.25f));
      } else {
        hSpd = ClampF(dist * 0.85f + 4.0f, 12.0f, 19.0f);
        vz = 0.25f;
        releaseLocal = blunted::Vector3(
            fk.rightPalm.coords[0] + dirX * 0.14f,
            fk.rightPalm.coords[1] + dirY * 0.14f,
            ClampF(fk.rightPalm.coords[2], kBallRadius, 0.24f));
      }
      const blunted::Vector3 launchLocal(dirX * hSpd, dirY * hSpd, vz);
      ball->SetPosition(LocalToWorldPos(releaseLocal, side));
      ball->Touch(LocalToWorldVec(launchLocal, side));
      ball->TriggerBallTouchSound(0.65f);
      if (team) {
        team->SetLastTouchPlayer(gk, e_TouchType_Intentional_Kicked);
      }
      contactCooldown_ = 0.45f;
      holdTimer_ = 0.0f;
      dropKickDropped_ = false;
    }
  } else {
    distChargeActive_ = false;
    distChargeTime_ = 0.0f;
    distPrevBtnShort_ = true;
    distPrevBtnHigh_ = true;
    distPrevBtnShot_ = true;
    distPrevBtnLong_ = true;
    distTargetMate_ = nullptr;
    // Safety guard: while still finishing AIRBORNE/LANDING_SKID/RECOVER with retained ball, track hold timer
    holdTimer_ += dt;
    if (holdTimer_ > 6.5f) {
      match_->SetBallRetainer(nullptr);
      const blunted::Vector3 clearWorld = LocalToWorldVec(blunted::Vector3(0.0f, -20.0f, 6.0f), side);
      ball->Touch(clearWorld);
      if (team) team->SetLastTouchPlayer(gk, e_TouchType_Intentional_Kicked);
      contactCooldown_ = 0.45f;
      holdTimer_ = 0.0f;
      motor_.ResetAt(motor_.pos, motor_.yaw);
    }
  }
}

void KeeperV2Controller::SyncPoseToHumanoid(Player *gk, int side, const KeeperPose &worldPoseLocal) {
  if (!gk || !gk->CastHumanoid() || !clips_) return;

  const KeeperClipEntry &clipEntry = clips_->GetEntry(motor_.activeClipId);
  blunted::Animation *animPtr = const_cast<blunted::Animation *>(clipEntry.anim);
  int animId = clipEntry.animId;
  int frameNum = static_cast<int>(std::round(motor_.activeFrame));
  if (clipEntry.halfCycle && clipEntry.animMirror) {
    const int halfLen = std::max(1, clipEntry.halfLen);
    const int wrapped = ((frameNum % (halfLen * 2)) + (halfLen * 2)) % (halfLen * 2);
    if (wrapped >= halfLen) {
      animPtr = const_cast<blunted::Animation *>(clipEntry.animMirror);
      animId = clipEntry.animIdMirror;
      frameNum = wrapped - halfLen;
    } else {
      frameNum = wrapped;
    }
  } else if (animPtr) {
    const int fc = std::max(1, animPtr->GetFrameCount());
    frameNum = clipEntry.loop ? (((frameNum % fc) + fc) % fc) : std::clamp(frameNum, 0, fc - 1);
  }

  // Map MotorState -> e_FunctionType (spec §5.4.3 #4: e_FunctionType_Deflect = 9 in PUSH_OFF/AIRBORNE/LANDING_SKID/HOLDING_BALL)
  e_FunctionType funcType = e_FunctionType_Movement;
  switch (motor_.state) {
    case MotorState::PUSH_OFF:
    case MotorState::AIRBORNE:
    case MotorState::LANDING_SKID:
    case MotorState::HOLDING_BALL:
      funcType = e_FunctionType_Deflect;
      break;
    case MotorState::DISTRIBUTE:
      funcType = (motor_.distributeKind == DistributeKind::kRoll)
                     ? e_FunctionType_ShortPass
                     : e_FunctionType_HighPass;
      break;
    default:
      funcType = e_FunctionType_Movement;
      break;
  }

  const blunted::Vector3 worldRootPos = LocalToWorldPos(worldPoseLocal.bones[kBonePlayer].pos, side);
  const blunted::Vector3 worldVel = LocalToWorldVec(motor_.vel, side);
  const float worldYaw = LocalToWorldYaw(motor_.yaw, side);

  // Build 14 bone local transforms in Match world frame (matching Animation::Apply exact contract:
  // nodeMap["player"] has position=worldRootPos & identity rot; nodeMap["body"] has R_z(worldYaw)*bodyRot;
  // child bones keep their rest offset and local animation rot).
  blunted::Quaternion qWorldYaw;
  qWorldYaw.SetAngleAxis(worldYaw, blunted::Vector3(0.0f, 0.0f, 1.0f));
  qWorldYaw.Normalize();

  std::array<blunted::Quaternion, kBoneCount> boneRots;
  boneRots[kBonePlayer] = blunted::Quaternion(0.0f, 0.0f, 0.0f, 1.0f);
  boneRots[kBoneBody] = (qWorldYaw * worldPoseLocal.bones[kBoneBody].rot).GetNormalized();
  for (int b = kBoneMiddle; b < kBoneCount; ++b) {
    boneRots[b] = worldPoseLocal.bones[b].rot.GetNormalized();
  }

  const blunted::Vector3 worldTouchPos = motor_.plan.valid
      ? LocalToWorldPos(motor_.plan.interceptPos, side)
      : blunted::Vector3(0.0f, 0.0f, 0.0f);

  const bool deadBall = !match_ || match_->GetKeeperMode(teamID_) == Match::e_KeeperMode_DeadBall;
  const int touchFrameOut = deadBall ? -1 : clipEntry.touch;

  gk->CastHumanoid()->SetDirectWorldPose(
      animPtr, animId, frameNum, funcType,
      worldRootPos, worldVel, worldYaw, motor_.currentBodyPitchRad,
      boneRots, touchFrameOut, worldTouchPos);
}

void KeeperV2Controller::UpdateIkTelemetry(Player *gk, int side) {
  const bool deadBall = !match_ || match_->GetKeeperMode(teamID_) == Match::e_KeeperMode_DeadBall;
  ikTelemetry_.active = !deadBall;
  ikTelemetry_.playerId = gk ? gk->GetID() : -1;
  if (deadBall) {
    return;
  }
  ikTelemetry_.gkState = static_cast<uint8_t>(motor_.state);
  ikTelemetry_.archetype = motor_.plan.valid ? static_cast<uint8_t>(motor_.plan.archetype) : 0;
  ikTelemetry_.wantCatch = motor_.plan.valid && motor_.plan.wantCatch;
  ikTelemetry_.forceTwoHands = motor_.plan.valid && motor_.plan.forceTwoHands;
  ikTelemetry_.isPenalty = motor_.plan.valid && motor_.plan.isPenalty;
  ikTelemetry_.wrongPenaltyGuess = motor_.plan.valid && motor_.plan.isPenalty &&
                                   motor_.plan.penaltyZone >= 0 && !motor_.plan.penaltyGuessedRight;
  ikTelemetry_.ballHeld = (match_ && gk && match_->GetBallRetainer() == gk);
  ikTelemetry_.tToImpact = motor_.GetTimeToImpact();
  ikTelemetry_.bodyPitchRad = motor_.currentBodyPitchRad;
  ikTelemetry_.cppIkBaked = true;
  ikTelemetry_.interceptPosWorld = motor_.plan.valid
      ? LocalToWorldPos(motor_.plan.interceptPos, side)
      : blunted::Vector3(0.0f, 0.0f, 0.0f);
  ikTelemetry_.commitTargetWorld = motor_.plan.valid
      ? LocalToWorldPos(motor_.plan.commitTarget, side)
      : blunted::Vector3(0.0f, 0.0f, 0.0f);
}

} // namespace keeper_v2
