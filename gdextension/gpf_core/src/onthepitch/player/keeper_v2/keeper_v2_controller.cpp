#include "keeper_v2_controller.hpp"

#include <algorithm>
#include <array>
#include <cmath>
#include <vector>

#include "../../../gamedefines.hpp"
#include "../../../hid/ihidevice.hpp"
#include "../../../utils.hpp"
#include "../../ball.hpp"
#include "../../keeper/keeperlogic.hpp"
#include "../../match.hpp"
#include "../../referee.hpp"
#include "../../team.hpp"
#include "../../teamAIcontroller.hpp"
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

  // Active backpass when ball is heading toward our box or close to our keeper
  if (distToGk < 24.0f && (velLocal.coords[1] > 0.5f || ballLocal.coords[1] > kGoalLineY - 20.0f)) {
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

  // Dead ball (goal celebration, post-whistle pause before prepareTime, halftime, game over):
  // finish an in-progress dive/landing/get-up AND its 0.18s crossfade back into idle before
  // yielding to Humanoid; during non-decisive shootout OutcomeHold keep the defending keeper
  // in KeeperV2 until the fade-to-black round reset so he never snaps to 000_idlelevel1.anim.
  if (mode == Match::e_KeeperMode_DeadBall) {
    if (inDiveChain || (controllingNow_ && motor_.IsBlending())) {
      return true;
    }
    if (match_->IsShootoutActive() && !match_->IsShootoutCelebrating() && !match_->IsGameOver() &&
        teamID_ != match_->GetShootoutTakerTeam()) {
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

  // Never control sweeper-keeper outside own penalty box (unless finishing an airborne/skid/recover dive)
  if (!inDiveChain && motor_.state != MotorState::HOLDING_BALL && motor_.state != MotorState::DISTRIBUTE) {
    if (!IsInsideOwnPenaltyBox(gk->GetPosition(), side, 0.25f)) {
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
  backpassDelegated_ = false;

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
    const bool backpassNow = IsIntentionalFootBackpass(activeGk);
    if (backpassNow) {
      backpassDelegated_ = true;
    } else if (backpassDelegated_) {
      const float ballDist = (match_->GetBall()->Predict(0).Get2D() - activeGk->GetPosition().Get2D()).GetLength();
      const bool stillHoldingAtFeet = (match_->GetLastTouchPlayer() == activeGk && ballDist < 2.5f);
      if (!stillHoldingAtFeet && IsInsideOwnPenaltyBox(activeGk->GetPosition(), side)) {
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
      }
    }
    ikTelemetry_.active = false;
    ikTelemetry_.playerId = activeGk->GetID();
    return;
  }

  // Smooth handoff back from delegated Humanoid into KeeperV2Controller
  if (!controllingNow_) {
    controllingNow_ = true;
    const blunted::Vector3 curLocal = WorldToLocalPos(activeGk->GetPosition(), side);
    const float curYaw = WorldToLocalYaw(activeGk->GetAngle(), side);
    motor_.ResetAt(curLocal, curYaw);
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
  const bool deadBall = (mode == Match::e_KeeperMode_DeadBall);
  if (deadBall) {
    motor_.urgentRecover = false;
  }

  const float gkSkill = KeeperV2Brain::ComputeGkSkill(activeGk, GetGoalkeeperSkill());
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
  StanceTarget stanceTarget;
  if (isDefendingPenalty) {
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
    // Check 1v1 rush-out condition in open play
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
      }
    }

    if (is1v1) {
      stanceTarget = KeeperV2Brain::Compute1v1StanceTarget(
          motor_.pos, ballLocal, attVelLocal, true, false, gkSkill, 14.5f, shooterWindingUp);
      // Close-range 1v1 smother lunge when rushing keeper closes within 1.85 m of dribbler
      const float dKb = Len2D(ballLocal.coords[0] - motor_.pos.coords[0], ballLocal.coords[1] - motor_.pos.coords[1]);
      if (motor_.isRushing1v1 && dKb <= 1.85f && ballLocal.coords[2] <= 0.75f && motor_.CanCommitNow() &&
          IsInsideOwnPenaltyBox(ballWorld, side)) {
        const SavePlan smother = KeeperV2Brain::Plan1v1Smother(motor_.pos, motor_.yaw, ballLocal, attVelLocal, gkSkill);
        if (smother.valid) {
          motor_.CommitPlan(smother);
          lastPlanBallVelLocal_ = ballVelLocal;
        }
      }
    } else {
      stanceTarget = KeeperV2Brain::ComputeStanceTarget(ballLocal, false);
    }
  }

  // 4) Penalty strike instant commit (zero lag!)
  if (penaltyJustStruck && !deadBall) {
    PlanConfig pcfg;
    pcfg.gkSkill = gkSkill;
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
  if (!deadBall && match_->IsInPlay() && !inSetPiece && !ballRetainedByUs && !ballRetainedByOther &&
      motor_.CanCommitNow() && motor_.state != MotorState::HOLDING_BALL && motor_.state != MotorState::DISTRIBUTE) {
    const float bSpeed = ballVelLocal.GetLength();
    const bool headingToGoal = (ballVelLocal.coords[1] > 1.8f && ballLocal.coords[1] < kGoalLineY - 0.05f &&
                                ballLocal.coords[1] > -42.0f && bSpeed > 3.2f);
    const bool highCrossThreat = (ballLocal.coords[2] > 1.4f && bSpeed > 5.0f &&
                                  ballLocal.coords[1] > -22.0f && ballLocal.coords[1] < kGoalLineY - 0.5f &&
                                  std::fabs(ballLocal.coords[0]) < 22.0f);
    if (headingToGoal || highCrossThreat) {
      const float dv = (ballVelLocal - lastPlanBallVelLocal_).GetLength();
      const bool noActivePlan = (!motor_.plan.valid ||
                                 motor_.plan.archetype == Archetype::NONE ||
                                 motor_.plan.archetype == Archetype::STAND_WATCH);
      const bool shouldEvaluate = (noActivePlan && recheckTimer_ <= 0.0f) || (dv > 3.5f);
      if (shouldEvaluate) {
        PlanConfig cfg;
        cfg.gkSkill = gkSkill;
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
        cfg.inFlightRecheck = (!noActivePlan && motor_.state == MotorState::SET_STANCE);

        const SavePlan candidate = KeeperV2Brain::PlanSave(motor_.pos, motor_.yaw, ballLocal, ballVelLocal, cfg);
        if (candidate.valid && candidate.archetype != Archetype::NONE &&
            candidate.archetype != Archetype::STAND_WATCH) {
          motor_.CommitPlan(candidate);
          lastPlanBallVelLocal_ = ballVelLocal;
          recheckTimer_ = 0.14f;
        } else {
          lastPlanBallVelLocal_ = ballVelLocal;
          recheckTimer_ = 0.08f;
        }
      }
    }
  }

  // 6) Advance KeeperV2Motor FSM + pose blending
  const KeeperPose worldPoseLocal = motor_.Step(kDt, stanceTarget, ballLocal, ballVelLocal, ballSpinZ);

  // Clamp keeper root inside pitch / goal mouth bounds so he never drifts behind net or outside box
  motor_.pos.coords[0] = ClampF(motor_.pos.coords[0], -19.5f, 19.5f);
  motor_.pos.coords[1] = ClampF(motor_.pos.coords[1], kGoalLineY - 16.2f, kGoalLineY + 1.8f);

  // 7) Compute live 15-point anatomical FK (scaled by keeper height) + anatomical IK reach for exact contact parity
  const float zMult = activeGk->CastHumanoid() ? (activeGk->GetPlayerData()->GetHeight() / defaultPlayerHeight) : 1.0f;
  KeeperSkeletonFK fk = KeeperV2Contact::ComputeSkeletonFK(worldPoseLocal, zMult);
  KeeperV2Contact::ApplyAnatomicalIkReach(fk, motor_, ballLocal, ballVelLocal, ballRetainedByUs, zMult);
  const blunted::Vector3 palmMidLocal = (fk.leftPalm + fk.rightPalm) * 0.5f;
  const blunted::Vector3 palmMidWorld = LocalToWorldPos(palmMidLocal, side);

  // 8) Contact resolution (single source of truth — BallBodyCollider skips active KeeperV2 GK!)
  if (!deadBall && match_->IsInPlay() && !inSetPiece && !ballRetainedByUs && !ballRetainedByOther &&
      contactCooldown_ <= 0.0f && motor_.state != MotorState::DISTRIBUTE) {
    const float quickDist = Len2D(ballLocal.coords[0] - motor_.pos.coords[0],
                                  ballLocal.coords[1] - motor_.pos.coords[1]);
    if (quickDist < 2.8f) {
      ContactContext cctx;
      cctx.isCatch = motor_.plan.valid && motor_.plan.wantCatch;
      cctx.isLob = motor_.plan.valid && motor_.plan.isLob;
      cctx.isTipOver = motor_.plan.valid && (motor_.plan.archetype == Archetype::TIP_OVER);
      cctx.allowCatch = IsInsideOwnPenaltyBox(ballWorld, side) && !backpassNow;

      const ContactResult res = KeeperV2Contact::CheckAndResolve(
          prevBallLocal, ballLocal, ballVelLocal, fk, cctx, gkSkill);

      if (res.hit) {
        contactCount_++;
        if (res.caught) {
          match_->SetBallRetainer(activeGk);
          team->SetLastTouchPlayer(activeGk, e_TouchType_Intentional_Nonkicked);
          ball->SetPosition(palmMidWorld);
          ball->SetMomentum(blunted::Vector3(0.0f, 0.0f, 0.0f));
          ball->SetRotation(0.0f, 0.0f, 0.0f, 1.0f);
          ball->TriggerBallTouchSound(0.45f);
          motor_.EnterHoldingBall();
          holdTimer_ = 0.0f;
          contactCooldown_ = 0.25f;
        } else {
          const blunted::Vector3 newVelWorld = LocalToWorldVec(res.newVel, side);
          ball->Touch(newVelWorld);
          ball->SetRotation(0.0f, 0.0f, 0.0f, 0.45f);
          ball->TriggerBallTouchSound(0.75f);
          team->SetLastTouchPlayer(activeGk, e_TouchType_Accidental);
          contactCooldown_ = 0.18f;
          lastPlanBallVelLocal_ = res.newVel;
        }
      }
    }
  }

  // 9) Ball pinning & distribution during HOLDING_BALL / DISTRIBUTE
  HandleHoldingAndDistribution(activeGk, side, kDt, palmMidWorld);

  // 10) Sync pose, spatialState, currentAnim, functionType, and 14 bones into HumanoidBase & TemporalSmoother
  SyncPoseToHumanoid(activeGk, side, worldPoseLocal);
  UpdateIkTelemetry(activeGk, side);
}

void KeeperV2Controller::HandleHoldingAndDistribution(Player *gk, int side, float dt,
                                                      const blunted::Vector3 &worldPalmMid) {
  if (!match_ || !gk) return;
  Ball *ball = match_->GetBall();
  Team *team = match_->GetTeam(teamID_);
  const bool retained = (match_->GetBallRetainer() == gk);

  if (!retained) {
    if (motor_.state == MotorState::HOLDING_BALL) {
      // Ball was externally released (e.g. referee reset): return to stance
      motor_.ResetAt(motor_.pos, motor_.yaw);
    }
    holdTimer_ = 0.0f;
    return;
  }

  // Keep ball pinned in gloves until DISTRIBUTE release frame
  if (!(motor_.state == MotorState::DISTRIBUTE && motor_.distributeReleased)) {
    ball->SetPosition(worldPalmMid);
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

    // Check human input if this team has a human gamer
    IHIDevice *hid = (team && team->GetHumanGamerCount() > 0) ? team->GetHumanGamerDevice(0) : nullptr;
    if (hid && holdTimer_ >= 0.18f) {
      const bool btnShort = hid->GetButton(e_ButtonFunction_ShortPass);
      const bool btnHigh = hid->GetButton(e_ButtonFunction_HighPass) || hid->GetButton(e_ButtonFunction_LongPass);
      const bool btnShot = hid->GetButton(e_ButtonFunction_Shot);
      if (btnShort || btnHigh || btnShot) {
        triggerDistribute = true;
        float distM = 16.0f;
        if (btnShot) {
          chosenKind = DistributeKind::kDropKick;
          distM = 40.0f;
        } else if (btnHigh) {
          chosenKind = DistributeKind::kOverhand;
          distM = 26.0f;
        } else {
          chosenKind = DistributeKind::kRoll;
          distM = 15.0f;
        }
        blunted::Vector3 dirWorld = hid->GetDirection();
        if (dirWorld.GetLength() < 0.25f) {
          dirWorld = blunted::Vector3(-static_cast<float>(side), 0.0f, 0.0f);
        } else {
          dirWorld.Normalize();
        }
        const blunted::Vector3 dirLocal = WorldToLocalVec(dirWorld, side);
        chosenTargetLocal = blunted::Vector3(
            motor_.pos.coords[0] + dirLocal.coords[0] * distM,
            motor_.pos.coords[1] + dirLocal.coords[1] * distM,
            0.0f);
      }
    }

    // AI auto-distribute (after 0.65 s calm pause) OR human timeout safety (5.5 s, well under 8 s limit)
    const float autoThreshold = hid ? 5.5f : 0.65f;
    if (!triggerDistribute && holdTimer_ >= autoThreshold) {
      triggerDistribute = true;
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

    if (triggerDistribute) {
      motor_.StartDistribute(chosenTargetLocal, chosenKind);
      holdTimer_ = 0.0f;
    }
  } else if (motor_.state == MotorState::DISTRIBUTE) {
    if (motor_.distributeJustReleased) {
      match_->SetBallRetainer(nullptr);
      match_->ReleaseKeeperControl(teamID_);
      const float dx = motor_.distributeTarget.coords[0] - motor_.pos.coords[0];
      const float dy = motor_.distributeTarget.coords[1] - motor_.pos.coords[1];
      const float dist = std::max(8.0f, Len2D(dx, dy));
      const float dirX = dx / dist;
      const float dirY = dy / dist;

      float hSpd = 16.0f;
      float vz = 0.8f;
      if (motor_.distributeKind == DistributeKind::kDropKick) {
        hSpd = ClampF(dist * 0.62f + 6.0f, 22.0f, 30.0f);
        vz = ClampF(dist * 0.22f + 3.5f, 8.0f, 12.5f);
      } else if (motor_.distributeKind == DistributeKind::kOverhand) {
        hSpd = ClampF(dist * 0.65f + 4.5f, 15.0f, 22.0f);
        vz = ClampF(dist * 0.18f + 1.8f, 4.2f, 7.2f);
      } else {
        hSpd = ClampF(dist * 0.85f + 4.0f, 13.0f, 18.5f);
        vz = 0.45f;
      }

      const blunted::Vector3 releaseLocal(
          motor_.pos.coords[0] + dirX * 0.55f,
          motor_.pos.coords[1] + dirY * 0.55f,
          (motor_.distributeKind == DistributeKind::kRoll) ? 0.35f : 1.35f);
      const blunted::Vector3 launchLocal(dirX * hSpd, dirY * hSpd, vz);
      ball->SetPosition(LocalToWorldPos(releaseLocal, side));
      ball->Touch(LocalToWorldVec(launchLocal, side));
      ball->TriggerBallTouchSound(0.65f);
      if (team) {
        team->SetLastTouchPlayer(gk, e_TouchType_Intentional_Kicked);
      }
      contactCooldown_ = 0.45f;
      holdTimer_ = 0.0f;
    }
  } else {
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
  ikTelemetry_.interceptPosWorld = motor_.plan.valid
      ? LocalToWorldPos(motor_.plan.interceptPos, side)
      : blunted::Vector3(0.0f, 0.0f, 0.0f);
  ikTelemetry_.commitTargetWorld = motor_.plan.valid
      ? LocalToWorldPos(motor_.plan.commitTarget, side)
      : blunted::Vector3(0.0f, 0.0f, 0.0f);
}

} // namespace keeper_v2
