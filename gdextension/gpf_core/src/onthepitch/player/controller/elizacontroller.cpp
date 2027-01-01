// Copyright 2019 Google LLC & Bastiaan Konings
// Licensed under the Apache License, Version 2.0 (the "License");
// you may not use this file except in compliance with the License.
// You may obtain a copy of the License at
//
//     http://www.apache.org/licenses/LICENSE-2.0
//
// Unless required by applicable law or agreed to in writing, software
// distributed under the License is distributed on an "AS IS" BASIS,
// WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
// See the License for the specific language governing permissions and
// limitations under the License.

// written by bastiaan konings schuiling 2008 - 2015
// this work is public domain. the code is undocumented, scruffy, untested, and should generally not be used for anything important.
// i do not offer support, so don't ask. to be used for inspiration :)

#include "../../../main.hpp"

#include "elizacontroller.hpp"

#include <cmath>

#include "../../AIsupport/mentalimage.hpp"
#include "../../AIsupport/AIfunctions.hpp"

#include "../../setpiece/setpiecelogic.hpp"
#include "../../setpiece/setpiecepresentation.hpp"

#include "../humanoid/humanoid_utils.hpp"

#include "strategies/strategy.hpp"

#include "strategies/offtheball/default_def.hpp"
#include "strategies/offtheball/default_mid.hpp"
#include "strategies/offtheball/default_off.hpp"
#include "strategies/offtheball/goalie_default.hpp"
#include "../playerofficial.hpp"

ElizaController::ElizaController(Match *match) : PlayerController(match) {
  lastDesiredDirection = Vector3(0);
  lastDesiredVelocity = 0;
  onBallSince_ms = 0;
  penaltyPlanStartTime_ms = 0;
  penaltyPlanReady = false;
  penaltyShotType = e_ShotType_Normal;
  penaltyCharge = 0.0f;
  penaltyLateral = 0.0f;
  penaltyHeight = 0.0f;
  penaltySpeed = 0.0f;
  freeKickPlanStartTime_ms = 0;
  freeKickThinkDelay_ms = 900;
  freeKickPlanReady = false;
  freeKickMode = e_AIFK_None;
  freeKickHeading = Vector3(1.0f, 0.0f, 0.0f);
  freeKickCurl = 0.0f;
  freeKickCharge = 0.45f;
  freeKickStickY = 0.0f;
  freeKickTargetPlayerID = -1;
}

ElizaController::~ElizaController() {
  if (Verbose()) printf("exiting elizacontroller.. ");
  if (defenseStrategy) delete defenseStrategy;
  if (midfieldStrategy) delete midfieldStrategy;
  if (offenseStrategy) delete offenseStrategy;
  if (goalieStrategy) delete goalieStrategy;
  if (Verbose()) printf("done\n");
}

void ElizaController::RequestCommand(PlayerCommandQueue &commandQueue) {

  lastSwitchTimeDuration_ms = 0;
  lastSwitchTime_ms = 0;

  CastPlayer()->SetDesiredTimeToBall_ms(0);

  _CalculateSituation();

  _Preprocess(); // calculate some variables

  if (match->IsInPlay() && !match->IsInSetPiece() &&
      match->GetDesignatedPossessionPlayer() == player &&
      (hasPossession || CastPlayer()->GetLastTouchBias(1500) > 0.01f)) {
    if (onBallSince_ms == 0) {
      onBallSince_ms = match->GetActualTime_ms();
    }
  } else {
    onBallSince_ms = 0;
  }


  // Penalty shootout: only the taker and the defending keeper act. Everyone else waits frozen where
  // the series parked them (centre line) — not during the winner celebration.
  if (match->IsShootoutActive() && !match->IsShootoutCelebrating() &&
      !match->IsShootoutParticipant(CastPlayer())) {
    PlayerCommand waitCommand;
    waitCommand.desiredFunctionType = e_FunctionType_Movement;
    waitCommand.useDesiredMovement = true;
    waitCommand.desiredDirection = player->GetDirectionVec();
    waitCommand.desiredVelocityFloat = idleVelocity;
    waitCommand.useDesiredLookAt = true;
    waitCommand.desiredLookAt = match->GetBall()->Predict(0).Get2D();
    commandQueue.push_back(waitCommand);
    return;
  }


  FormationEntry entry = CastPlayer()->GetDynamicFormationEntry();
  float mindSet = AI_GetMindSet(entry.role);


  // input

  Vector3 rawInputDirection = player->GetDirectionVec();
  float rawInputVelocityFloat = idleVelocity;
  Vector3 manualMovementDirection = player->GetDirectionVec();
  float manualMovementVelocityFloat = idleVelocity;

  bool manualMovement = false;
  bool extraHaste = false;


  // celebrate good times come on! (a penalty shootout only celebrates the decisive outcome)

  if (!match->IsInPlay() && match->IsGoalScored() &&
      (!match->IsShootoutActive() || match->IsShootoutCelebrating())) {
    if (match->IsShootoutActive() && match->GetLastGoalTeamID() != team->GetID()) {
      // Series: the losing side stands still during the winner's celebration (the kicker plays his
      // forced sadness on the spot). The original conceding-team walk would read as celebrating.
      PlayerCommand standCommand;
      standCommand.desiredFunctionType = e_FunctionType_Movement;
      standCommand.useDesiredMovement = true;
      standCommand.desiredDirection = player->GetDirectionVec();
      standCommand.desiredVelocityFloat = idleVelocity;
      standCommand.useDesiredLookAt = true;
      standCommand.desiredLookAt = match->GetBall()->Predict(0).Get2D();
      commandQueue.push_back(standCommand);
      return;
    }
    _AddCelebration(commandQueue);
    return;
  }


  // look at referee

  else if (!match->IsInPlay() && match->GetReferee()->GetBuffer().active == true &&
           (match->GetReferee()->GetCurrentFoulType() == 2 || match->GetReferee()->GetCurrentFoulType() == 3) &&
           match->GetReferee()->GetBuffer().stopTime < match->GetActualTime_ms() - 1000 &&
           match->GetReferee()->GetBuffer().prepareTime > match->GetActualTime_ms()) {

    // look at referee
    PlayerCommand command;
    command.desiredFunctionType = e_FunctionType_Movement;
    command.useDesiredMovement = true;
    command.useDesiredLookAt = true;
    command.desiredDirection = CastPlayer()->GetDirectionVec();
    assert(command.desiredDirection.coords[2] == 0.0f);
    command.desiredVelocityFloat = idleVelocity;
    command.desiredLookAt = match->GetOfficials()->GetReferee()->GetPosition();
    commandQueue.push_back(command);

    return;
  }


  // stand still

  else if (!match->IsInPlay()) { // this whole if/then/else structure is ugly and unclear

    PlayerCommand command;
    command.desiredFunctionType = e_FunctionType_Movement;
    command.useDesiredMovement = true;
    if (match->GetBallRetainer() == player) {
      command.desiredDirection = (Vector3(0) - player->GetPosition()).GetNormalized(player->GetDirectionVec());
    } else {
      command.desiredDirection = player->GetDirectionVec();
    }
    command.desiredVelocityFloat = idleVelocity;
    if (!match->IsInSetPiece()) {
      command.desiredDirection = (player->GetDirectionVec() * 0.6f + (Vector3(0) - player->GetPosition()).GetNormalized(player->GetDirectionVec()) * 0.4f).GetNormalized(player->GetDirectionVec());
      command.desiredVelocityFloat = ClampVelocity(player->GetFloatVelocity() * 0.95f - random(0.0f, 3.2f));
    }
    command.useDesiredLookAt = true;
    command.desiredLookAt = player->GetPosition() + (match->GetBall()->Predict(0).Get2D() - player->GetPosition()).GetNormalized(command.desiredDirection) * 10.0f;
    commandQueue.push_back(command);

    return;
  }


  // Arena 1v1 sandbox: free-kick wall defenders hold their wall spot facing the ball (Humanoid
  // still prepends the forced wall jump when UpdateFreeKickWallJump fires as the ball arrives).
  if (match->IsSoloArenaMode() && team->GetController()->IsFreeKickWallPlayer(CastPlayer())) {
    PlayerCommand wallStand;
    wallStand.desiredFunctionType = e_FunctionType_Movement;
    wallStand.useDesiredMovement = true;
    wallStand.desiredDirection = player->GetDirectionVec();
    wallStand.desiredVelocityFloat = idleVelocity;
    wallStand.useDesiredLookAt = true;
    wallStand.desiredLookAt = match->GetBall()->Predict(0).Get2D();
    commandQueue.push_back(wallStand);
    return;
  }


  // set piece taking

  else if ((match->IsInSetPiece() && team->GetController()->GetPieceTaker() == player) || match->GetBallRetainer() == player) {

    const e_SetPiece setPieceType = team->GetController()->GetSetPieceType();
    if (match->IsInSetPiece() && setPieceType == e_SetPiece_Penalty &&
        team->GetController()->GetPieceTaker() == player) {
      const unsigned long thinkUntil_ms = match->GetRefereeBuffer().startTime + _default_AI_PenaltyThinkDelay_ms;
      if (match->GetActualTime_ms() < thinkUntil_ms) {
        PlayerCommand waitCommand;
        waitCommand.desiredFunctionType = e_FunctionType_Movement;
        waitCommand.useDesiredMovement = true;
        waitCommand.desiredDirection = player->GetDirectionVec();
        waitCommand.desiredVelocityFloat = idleVelocity;
        waitCommand.useDesiredLookAt = false;
        commandQueue.push_back(waitCommand);
        return;
      }
    }

    PlayerCommand actionCommand;

    if (setPieceType == e_SetPiece_Penalty) {

      actionCommand.desiredFunctionType = e_FunctionType_Shot;
      actionCommand.useDesiredMovement = false;
      actionCommand.useDesiredLookAt = false;
      int side = team->GetSide();
      unsigned long penaltyStartTime_ms = match->GetRefereeBuffer().startTime;
      if (!penaltyPlanReady || penaltyPlanStartTime_ms != penaltyStartTime_ms) {
        const float techShot = clamp(CastPlayer()->GetStat("technical_shot"), 0.01f, 1.0f);
        const float calmness = clamp(CastPlayer()->GetStat("mental_calmness"), 0.01f, 1.0f);
        if (techShot >= 0.72f && calmness >= 0.65f && random(0.0f, 1.0f) < 0.07f) {
          // Rare Panenka chip (~7%) from composed, technical penalty takers.
          penaltyShotType = e_ShotType_Chip;
          penaltyCharge = random(0.28f, 0.42f);
          penaltyLateral = random(-0.9f, 0.9f);
          penaltyHeight = random(1.15f, 1.75f);
          penaltySpeed = 16.0f;
        } else {
          penaltyShotType = e_ShotType_Normal;
          float powerRoll = random(0.0f, 1.0f);
          float sideRoll = random(0.0f, 1.0f);
          float heightRoll = random(0.0f, 1.0f);
          float spreadAngleRoll = random(0.0f, 1.0f);
          float spreadRadiusRoll = random(0.0f, 1.0f);
          penaltyCharge = setpiecelogic::PlanAIPenaltyPower(powerRoll);
          setpiecelogic::PenaltyAim aim = setpiecelogic::PlanAIPenaltyAim(
              CastPlayer()->IsLeftFooted(), side, sideRoll, heightRoll);
          setpiecelogic::PenaltyShotPlan plan = setpiecelogic::PlanAIPenaltyShot(
              aim, penaltyCharge, spreadAngleRoll, spreadRadiusRoll);
          penaltyLateral = plan.lateral;
          penaltyHeight = plan.height;
          penaltySpeed = plan.speed;
        }
        penaltyPlanStartTime_ms = penaltyStartTime_ms;
        penaltyPlanReady = true;
      }
      Vector3 target(-side * pitchHalfW, penaltyLateral, penaltyHeight);
      actionCommand.touchInfo.desiredPower = penaltyCharge;
      actionCommand.touchInfo.shotType = penaltyShotType;
      actionCommand.touchInfo.desiredDirection =
          (target - CastPlayer()->GetPosition()).GetNormalized(CastPlayer()->GetDirectionVec());
      actionCommand.touchInfo.inputDirection = actionCommand.touchInfo.desiredDirection;
      actionCommand.touchInfo.useAimTarget = true;
      actionCommand.touchInfo.aimLateral = penaltyLateral;
      actionCommand.touchInfo.aimHeight = penaltyHeight;
      actionCommand.touchInfo.useAimHeight = true;
      actionCommand.touchInfo.aimSpeed = penaltySpeed;

      commandQueue.push_back(actionCommand);

    } else {

      actionCommand.desiredFunctionType = e_FunctionType_ShortPass;
      actionCommand.useDesiredMovement = false;
      actionCommand.useDesiredLookAt = false;
      actionCommand.touchInfo.inputDirection = player->GetDirectionVec();
      actionCommand.touchInfo.inputPower = 0.5f;
      actionCommand.touchInfo.autoDirectionBias = 1.0f;
      actionCommand.touchInfo.autoPowerBias = 1.0f;

      actionCommand.touchInfo.forcedTargetPlayer = 0;

      Vector3 desiredTargetPosition;
      bool doCommand = true;

      if (team->GetController()->GetSetPieceType() == e_SetPiece_GoalKick) {
        if (random(0.0f, 1.0f) > 0.4f && team->GetHumanGamerCount() == 0) {
          actionCommand.desiredFunctionType = e_FunctionType_HighPass;
          desiredTargetPosition = Vector3((pitchHalfW * -team->GetSide()) * 0.2f, random(-pitchHalfH, pitchHalfH), 0.0f);
        } else {
          actionCommand.desiredFunctionType = e_FunctionType_ShortPass;
          desiredTargetPosition = Vector3(player->GetPosition().coords[0] * 0.9f, random(-pitchHalfH, pitchHalfH), 0.0f);
        }

      } else if (team->GetController()->GetSetPieceType() == e_SetPiece_KickOff) {
        // One-player restart: a low pass back to the nearest teammate in our half.
        actionCommand.desiredFunctionType = e_FunctionType_ShortPass;
        desiredTargetPosition = Vector3(player->GetPosition().coords[0] + team->GetSide() * 8.0f,
                                        player->GetPosition().coords[1] * 0.5f, 0.0f);

      } else if (setPieceType == e_SetPiece_FreeKick) {
        const Vector3 spot = match->GetBall()->Predict(0).Get2D();
        const float attackX = (float)(-team->GetSide());
        const Vector3 goalPos(attackX * pitchHalfW, 0.0f, 0.0f);
        const float distToGoal = (goalPos - spot).GetLength();
        const float spotAttX = spot.coords[0] * attackX;
        const float absSpotY = std::fabs(spot.coords[1]);
        const unsigned long fkStartTime_ms = match->GetRefereeBuffer().startTime;

        if (!freeKickPlanReady || freeKickPlanStartTime_ms != fkStartTime_ms) {
          freeKickPlanStartTime_ms = fkStartTime_ms;
          freeKickThinkDelay_ms = (unsigned int)std::round(random(800.0f, 1300.0f));
          freeKickPlanReady = true;
          freeKickMode = e_AIFK_ShortPass;
          freeKickCurl = 0.0f;
          freeKickCharge = 0.45f;
          freeKickStickY = 0.0f;
          freeKickTargetPlayerID = -1;
          freeKickHeading = (goalPos - spot).Get2D().GetNormalized(Vector3(attackX, 0.0f, 0.0f));

          const float techShot = clamp(player->GetStat("technical_shot"), 0.01f, 1.0f);
          const float shotPower = clamp(player->GetStat("physical_shotpower"), 0.01f, 1.0f);

          // Collect opponent images and active teammates once when planning the free kick.
          std::vector<PlayerImage> fkOppImages;
          _mentalImage->GetTeamPlayerImages(abs(team->GetID() - 1), -1, fkOppImages);
          std::vector<Player*> fkMates;
          team->GetActivePlayers(fkMates);
          const float offsideLineX = AI_GetOffsideLine(match, _mentalImage, abs(team->GetID() - 1), 120);

          auto findBestMate = [&](float minDist, float maxDist, bool preferForward, bool inBoxOnly, e_FunctionType passType) -> Player* {
            Player *best = 0;
            float bestScore = -1e9f;
            for (unsigned int i = 0; i < fkMates.size(); i++) {
              Player *m = fkMates.at(i);
              if (!m || m == CastPlayer()) continue;
              const bool isGk = (m->GetFormationEntry().role == e_PlayerRole_GK);
              if (inBoxOnly && isGk) continue;
              const Vector3 mp = m->GetPosition().Get2D();
              const float d = (mp - spot).GetLength();
              if (d < minDist || d > maxDist) continue;
              const float mAttX = mp.coords[0] * attackX;
              if (mAttX > 0.0f && mAttX > spotAttX + 0.1f && mAttX > offsideLineX * attackX + 0.15f) continue;
              if (inBoxOnly && (mAttX < 33.0f || std::fabs(mp.coords[1]) > 17.0f)) continue;
              const float odds = _GetPassingOdds(m, passType, fkOppImages);
              float score = odds * 1.4f + m->GetTacticalSituation().spaceRating * 0.55f;
              if (preferForward) {
                score += clamp((mAttX - spotAttX) / 28.0f, -0.5f, 1.0f) * 0.65f;
              }
              if (isGk) score -= 0.8f;
              if (score > bestScore) {
                bestScore = score;
                best = m;
              }
            }
            return best;
          };

          // Determine which side of the ball->goalCenter line the defending wall sits on.
          // Using the 2D cross product (toCenter x toWall) * attackX avoids sign inversion
          // whenever |spot.y| > goalHalfWidth (wall covers near post = same sign as spot.y).
          TeamAIController *defCtrl = match->GetTeam(abs(team->GetID() - 1))->GetController();
          const bool hasWall = (defCtrl && !defCtrl->GetFreeKickWallPlayers().empty());
          float wallSideSign = (spot.coords[1] < 0.0f) ? -1.0f : 1.0f;
          if (hasWall) {
            const Vector3 wallC = defCtrl->GetFreeKickWallCenter();
            const Vector3 toCenter = (goalPos - spot).Get2D();
            const Vector3 toWall = (wallC - spot).Get2D();
            const float cross = (toCenter.coords[0] * toWall.coords[1] - toCenter.coords[1] * toWall.coords[0]) * attackX;
            if (std::fabs(cross) > 0.25f) {
              wallSideSign = (cross > 0.0f) ? 1.0f : -1.0f;
            }
          }

          auto planDirectShot = [&](bool longRange) {
            if (!longRange && hasWall && distToGoal <= 24.0f && techShot >= 0.60f && random(0.0f, 1.0f) < 0.16f) {
              // ~16%: sneaky low driven shot under the jumping wall (inside-foot clip).
              freeKickMode = e_AIFK_DirectLow;
              const float targetY = wallSideSign * random(1.3f, 2.7f);
              freeKickHeading = (Vector3(attackX * pitchHalfW, targetY, 0.0f) - spot).Get2D().GetNormalized(Vector3(attackX, 0.0f, 0.0f));
              freeKickCurl = random(-0.18f, 0.18f);
              freeKickCharge = random(0.48f, 0.72f);
              return;
            }

            // From 25.5..32 m, only hard power instep thunderbolts make sense (no weak floaty
            // long-range curlers); allow a rare driven curler only <= 28.5 m for elite curlers.
            const bool forceLongPower = longRange && (distToGoal > 28.5f || techShot < 0.72f || random(0.0f, 1.0f) < 0.82f);
            const float shortPowerChance =
                (distToGoal >= 21.0f && shotPower >= 0.58f) ? ((shotPower > techShot) ? 0.28f : 0.18f) : 0.0f;
            if (forceLongPower || (shortPowerChance > 0.0f && random(0.0f, 1.0f) < shortPowerChance)) {
              // Power instep drive (specialvar2=4): fast, flatter dipping strike into keeper's corner or past wall edge.
              freeKickMode = e_AIFK_DirectPower;
              const float cornerSign = (random(0.0f, 1.0f) < 0.72f) ? -wallSideSign : wallSideSign;
              const float aimY = cornerSign * random(2.1f, 3.05f);
              freeKickHeading = (Vector3(attackX * pitchHalfW, aimY, 0.0f) - spot).Get2D().GetNormalized(Vector3(attackX, 0.0f, 0.0f));
              freeKickCurl = random(-0.14f, 0.14f);
              if (longRange) {
                freeKickCharge = clamp(0.68f + NormalizedClamp(distToGoal, 25.5f, 32.0f) * 0.22f + random(-0.04f, 0.05f),
                                       0.65f, 0.92f);
              } else {
                freeKickCharge = clamp((distToGoal - 18.0f) / 18.0f + random(-0.04f, 0.05f), 0.50f, 0.78f);
              }
              return;
            }

            // Default prime-zone direct FK: curling strike over the wall into near top corner (68%) or far corner (32%).
            freeKickMode = e_AIFK_DirectCurl;
            const float cornerSign = (random(0.0f, 1.0f) < 0.68f) ? wallSideSign : -wallSideSign;
            const float aimY = cornerSign * random(3.75f, 4.70f);
            freeKickHeading = (Vector3(attackX * pitchHalfW, aimY, 0.0f) - spot).Get2D().GetNormalized(Vector3(attackX, 0.0f, 0.0f));
            freeKickCurl = (cornerSign * attackX) * random(0.50f, 0.92f);
            freeKickCharge = clamp((distToGoal - 14.0f) / 24.0f, 0.28f, 0.74f) + random(-0.05f, 0.05f);
            freeKickCharge = clamp(freeKickCharge, 0.24f, 0.78f);
          };

          auto planBoxCross = [&]() {
            freeKickMode = e_AIFK_CrossBox;
            Player *boxMate = findBestMate(10.0f, 46.0f, true, true, e_FunctionType_HighPass);
            Vector3 targetPos(attackX * (pitchHalfW - random(8.5f, 13.0f)),
                              (spot.coords[1] >= 0.0f ? -1.0f : 1.0f) * random(0.5f, 5.5f),
                              0.0f);
            if (boxMate) {
              freeKickTargetPlayerID = boxMate->GetID();
              targetPos = boxMate->GetPosition().Get2D() + Vector3(attackX * 2.0f, 0.0f, 0.0f);
            }
            const float crossDist = (targetPos - spot).GetLength();
            // Natural strong-foot curl (right foot -> negative spCurl -> CCW bend; left foot -> positive).
            const float footCurlSign = CastPlayer()->IsLeftFooted() ? 1.0f : -1.0f;
            freeKickCurl = footCurlSign * random(0.52f, 0.85f);
            // Slight aim compensation so Magnus bends the cross into the target corridor.
            Vector3 toTarget = (targetPos - spot).Get2D().GetNormalized(Vector3(attackX, 0.0f, 0.0f));
            freeKickHeading = toTarget.GetRotated2D(footCurlSign * 0.08f).GetNormalized(toTarget);
            freeKickCharge = clamp((crossDist - 12.0f) / 34.0f, 0.30f, 0.76f);
            freeKickStickY = random(-0.45f, -0.10f); // stick down slightly -> ~2.8-3.8 m peak arc
          };

          auto planShortOutlet = [&](float maxDist) -> bool {
            Player *mate = findBestMate(5.5f, maxDist, true, false, e_FunctionType_ShortPass);
            if (!mate) return false;
            freeKickMode = e_AIFK_ShortPass;
            freeKickTargetPlayerID = mate->GetID();
            return true;
          };

          if (distToGoal <= 25.5f && absSpotY <= 16.0f) {
            // Zone 1: Prime shooting range — ~70% direct shot, ~30% short combination play.
            if (random(0.0f, 1.0f) < 0.70f || !planShortOutlet(20.0f)) {
              planDirectShot(false);
            }
          } else if (distToGoal <= 32.0f && absSpotY <= 13.0f) {
            // Zone 2: Long central shooting range — mostly box cross / short pass (~70-75%),
            // rare power instep thunderbolt (~22-32%) only for strong shooters.
            const float distFade = 1.0f - NormalizedClamp(distToGoal, 25.5f, 32.0f);
            const float powerBonus = NormalizedClamp(shotPower, 0.55f, 1.0f);
            const float shotProb = (shotPower >= 0.55f) ? clamp(0.16f + 0.12f * distFade + 0.08f * powerBonus, 0.16f, 0.34f) : 0.0f;
            if (shotProb > 0.0f && random(0.0f, 1.0f) < shotProb) {
              planDirectShot(true);
            } else if (random(0.0f, 1.0f) < 0.72f) {
              planBoxCross();
            } else if (!planShortOutlet(22.0f)) {
              planBoxCross();
            }
          } else if (spotAttX >= 14.0f) {
            // Zone 3: Attacking flanks / wide or >32 m final third — 0% direct shots,
            // curled cross into box (~78%) or short pass (~22%).
            if (random(0.0f, 1.0f) < 0.78f || !planShortOutlet(22.0f)) {
              planBoxCross();
            }
          } else {
            // Zone 4: Own half / midfield — pick best open onside teammate (short or long distribution).
            Player *shortMate = findBestMate(6.0f, 24.0f, true, false, e_FunctionType_ShortPass);
            Player *longMate = findBestMate(22.0f, 44.0f, true, false, e_FunctionType_HighPass);
            if (shortMate && (!longMate || random(0.0f, 1.0f) < 0.68f)) {
              freeKickMode = e_AIFK_ShortPass;
              freeKickTargetPlayerID = shortMate->GetID();
            } else if (longMate) {
              freeKickMode = e_AIFK_LongPass;
              freeKickTargetPlayerID = longMate->GetID();
            } else {
              freeKickMode = e_AIFK_ShortPass;
            }
          }
        }

        // Brief pre-run-up pause (~0.8-1.3 s) so the defending player can read the set piece.
        if (match->GetActualTime_ms() < fkStartTime_ms + freeKickThinkDelay_ms) {
          PlayerCommand waitCommand;
          waitCommand.desiredFunctionType = e_FunctionType_Movement;
          waitCommand.useDesiredMovement = true;
          waitCommand.desiredDirection = player->GetDirectionVec();
          waitCommand.desiredVelocityFloat = idleVelocity;
          waitCommand.useDesiredLookAt = true;
          waitCommand.desiredLookAt = match->GetBall()->Predict(0).Get2D();
          commandQueue.push_back(waitCommand);
          return;
        }

        const bool isDirectFk = (freeKickMode == e_AIFK_DirectCurl ||
                                 freeKickMode == e_AIFK_DirectLow ||
                                 freeKickMode == e_AIFK_DirectPower);
        if (isDirectFk && match->GetSetPiecePresentation()) {
          SetPiecePresentation *pres = match->GetSetPiecePresentation();
          pres->SetAIFreeKickPlan(freeKickHeading, freeKickMode == e_AIFK_DirectLow,
                                  freeKickCurl, freeKickMode == e_AIFK_DirectPower);
          setpiecelogic::SetPieceKickPlan plan;
          if (pres->PlanSetPieceKick(e_FunctionType_Shot, freeKickCharge, 0.0f, plan)) {
            actionCommand.desiredFunctionType = e_FunctionType_Shot;
            actionCommand.touchInfo.inputDirection = plan.desiredDirection;
            actionCommand.touchInfo.desiredDirection = plan.desiredDirection;
            actionCommand.touchInfo.desiredPower = plan.desiredPower;
            actionCommand.touchInfo.shotType = e_ShotType_Normal;
            actionCommand.touchInfo.curl = plan.curl;
            actionCommand.touchInfo.useSetPieceLaunch = plan.useLaunch;
            actionCommand.touchInfo.setPieceLaunch = plan.launch;
            actionCommand.touchInfo.autoDirectionBias = 0.0f;
            commandQueue.push_back(actionCommand);
            doCommand = false;
          }
        } else if (freeKickMode == e_AIFK_CrossBox && match->GetSetPiecePresentation()) {
          SetPiecePresentation *pres = match->GetSetPiecePresentation();
          pres->SetAIFreeKickPlan(freeKickHeading, false, freeKickCurl, false);
          setpiecelogic::SetPieceKickPlan plan;
          if (pres->PlanSetPieceKick(e_FunctionType_HighPass, freeKickCharge, freeKickStickY, plan)) {
            actionCommand.desiredFunctionType = e_FunctionType_HighPass;
            actionCommand.touchInfo.inputDirection = plan.desiredDirection;
            actionCommand.touchInfo.inputPower = plan.desiredPower;
            actionCommand.touchInfo.desiredDirection = plan.desiredDirection;
            actionCommand.touchInfo.desiredPower = plan.desiredPower;
            actionCommand.touchInfo.autoDirectionBias = 0.0f;
            actionCommand.touchInfo.autoPowerBias = 0.0f;
            actionCommand.touchInfo.aimHeight = plan.aimHeight;
            actionCommand.touchInfo.useAimHeight = plan.useAimHeight;
            actionCommand.touchInfo.curl = plan.curl;
            Vector3 ignoredDir;
            float ignoredPower = 0.0f;
            AI_GetPass(CastPlayer(), e_FunctionType_HighPass, plan.desiredDirection, plan.desiredPower,
                       0.0f, 0.0f, ignoredDir, ignoredPower, actionCommand.touchInfo.targetPlayer);
            commandQueue.push_back(actionCommand);
            doCommand = false;
          }
        }

        if (doCommand) {
          Player *plannedTarget = 0;
          if (freeKickTargetPlayerID >= 0) {
            std::vector<Player*> activeMates;
            team->GetActivePlayers(activeMates);
            for (unsigned int i = 0; i < activeMates.size(); i++) {
              if (activeMates.at(i)->GetID() == freeKickTargetPlayerID) {
                plannedTarget = activeMates.at(i);
                break;
              }
            }
          }
          actionCommand.desiredFunctionType =
              (freeKickMode == e_AIFK_LongPass) ? e_FunctionType_HighPass : e_FunctionType_ShortPass;
          if (plannedTarget) {
            actionCommand.touchInfo.forcedTargetPlayer = plannedTarget;
            desiredTargetPosition = plannedTarget->GetPosition().Get2D();
          } else if (freeKickMode == e_AIFK_LongPass) {
            desiredTargetPosition = Vector3(pitchHalfW * attackX * 0.55f, random(-14.0f, 14.0f), 0.0f);
          } else {
            desiredTargetPosition = player->GetPosition() + Vector3(attackX * 12.0f, random(-8.0f, 8.0f), 0.0f);
          }
        }

      } else if (team->GetController()->GetSetPieceType() == e_SetPiece_Corner) {
        if (random(0.0f, 1.0f) > 0.3f) {
          actionCommand.desiredFunctionType = e_FunctionType_HighPass;
          desiredTargetPosition = Vector3((pitchHalfW * -team->GetSide()) * (0.99f - random(0.0f, 0.12f)), random(-10.0f, 10.0f), 0.0f);
        } else {
          actionCommand.desiredFunctionType = e_FunctionType_ShortPass;
          desiredTargetPosition = Vector3((pitchHalfW * -team->GetSide()) * 0.8f, player->GetPosition().coords[1] * 0.8f, 0.0f);
        }

      } else if (team->GetController()->GetSetPieceType() == e_SetPiece_ThrowIn) {
        actionCommand.desiredFunctionType = e_FunctionType_ShortPass;
        desiredTargetPosition = player->GetPosition(); // closest to player

      } else if (match->GetBallRetainer() == player) { // keeper fetched ball, probably
        actionCommand.desiredFunctionType = e_FunctionType_HighPass;
        actionCommand.forceIncomingVelocityIdle = true;
        desiredTargetPosition = Vector3(pitchHalfW * team->GetSide(), random(-pitchHalfH, pitchHalfH), 0.0f);
        Player *targetPlayer = AI_GetClosestPlayer(team, desiredTargetPosition, false, CastPlayer());

        if (targetPlayer) {
          // check if this player is away from opponents, before throwing ball to him
          Player *closestOpp = AI_GetClosestPlayer(match->GetTeam(abs(team->GetID() - 1)), targetPlayer->GetPosition(), false, 0);
          if (closestOpp) {
            if (((closestOpp->GetPosition() + closestOpp->GetMovement() * 0.1f) - targetPlayer->GetPosition()).GetLength() > 10.0f || CastPlayer()->GetPossessionDuration_ms() > 4000) { // last touch bias is maximum so he won't hold forever
              actionCommand.touchInfo.forcedTargetPlayer = targetPlayer;
            } else {
              doCommand = false;
            }
          }
        }
        if (doCommand) {
          const Vector3 aimPos = targetPlayer ? targetPlayer->GetPosition() : desiredTargetPosition;
          const float dist = (aimPos - player->GetPosition()).Get2D().GetLength();
          actionCommand.useDesiredLookAt = true;
          actionCommand.desiredLookAt = aimPos.Get2D();
          actionCommand.useSpecialVar1 = true;
          if (dist < 18.0f) {
            actionCommand.desiredFunctionType = e_FunctionType_ShortPass;
            actionCommand.specialVar1 = 1; // mixamo_gk_pass_roll
          } else if (dist <= 34.0f) {
            actionCommand.desiredFunctionType = e_FunctionType_HighPass;
            actionCommand.specialVar1 = 1; // mixamo_gk_throw_overhand
          } else {
            actionCommand.desiredFunctionType = e_FunctionType_HighPass;
            actionCommand.specialVar1 = 2; // mixamo_gk_drop_kick
            actionCommand.touchInfo.forceTouch = true;
          }
        }
      }

      if (doCommand) {
        if (actionCommand.touchInfo.forcedTargetPlayer == 0) actionCommand.touchInfo.forcedTargetPlayer = AI_GetClosestPlayer(team, desiredTargetPosition, false, CastPlayer());
        AI_GetPass(CastPlayer(), actionCommand.desiredFunctionType, actionCommand.touchInfo.inputDirection, actionCommand.touchInfo.inputPower, actionCommand.touchInfo.autoDirectionBias, actionCommand.touchInfo.autoPowerBias, actionCommand.touchInfo.desiredDirection, actionCommand.touchInfo.desiredPower, actionCommand.touchInfo.targetPlayer, actionCommand.touchInfo.forcedTargetPlayer);
        commandQueue.push_back(actionCommand);
      }
    }

    // remember, we are still in the 'set piece / ballretainer' if{}

    if (match->GetBallRetainer() != player) { // must be set piece taker, then
      PlayerCommand command;
      command.desiredFunctionType = e_FunctionType_Movement;
      command.useDesiredMovement = true;
      command.useDesiredLookAt = true;

      AI_GetBallControlMovement(_mentalImage, CastPlayer(), player->GetDirectionVec(), walkVelocity, command.desiredDirection, command.desiredVelocityFloat, command.desiredLookAt);
      assert(command.desiredDirection.coords[2] == 0.0f);

      commandQueue.push_back(command);
      return;
    } else { // must be ball retainer
      PlayerCommand command;
      command.desiredFunctionType = e_FunctionType_Movement;
      command.useDesiredMovement = true;
      command.desiredDirection = (actionCommand.touchInfo.desiredDirection.GetLength() > 0.0f) ? actionCommand.touchInfo.desiredDirection.Get2D().GetNormalized(player->GetDirectionVec()) : (Vector3(0) - player->GetPosition()).GetNormalized(player->GetDirectionVec());
      command.desiredVelocityFloat = idleVelocity;
      command.useDesiredLookAt = true;
      command.desiredLookAt = player->GetPosition() + command.desiredDirection * 10.0f;
      commandQueue.push_back(command);
      if (team->GetController()->GetSetPieceType() == e_SetPiece_ThrowIn) {
        //printf("elizacontroller throw in doCommand (green pilon == target)\n");
        //SetGreenDebugPilon(command.desiredLookAt);
      }
      return;
    }

  }


  // default strategies for defensively, midfielders and offensively positioned players

  else if (match->IsInPlay() && !match->IsInSetPiece() && match->GetBallRetainer() != player && match->GetDesignatedPossessionPlayer() != player && CastPlayer()->GetFormationEntry().role != e_PlayerRole_GK) { //(match->GetDesignatedPossessionPlayer() != player || (CastPlayer()->GetFormationEntry().role == e_PlayerRole_GK && !CastPlayer()->HasPossession()))) {
    if (match->IsSoloArenaDefenderDuel()) {
      Vector3 ballTarget = _mentalImage->GetBallPrediction(120).Get2D();
      rawInputDirection = (ballTarget - player->GetPosition()).GetNormalized(Vector3(-team->GetSide(), 0.0f, 0.0f));
      rawInputVelocityFloat = sprintVelocity;
    }
    else if (CastPlayer()->GetFormationEntry().role == e_PlayerRole_LB ||
             CastPlayer()->GetFormationEntry().role == e_PlayerRole_CB ||
             CastPlayer()->GetFormationEntry().role == e_PlayerRole_RB) {
      defenseStrategy->RequestInput(_mentalImage, rawInputDirection, rawInputVelocityFloat);
    }
    else if (CastPlayer()->GetFormationEntry().role == e_PlayerRole_DM ||
             CastPlayer()->GetFormationEntry().role == e_PlayerRole_LM ||
             CastPlayer()->GetFormationEntry().role == e_PlayerRole_CM ||
             CastPlayer()->GetFormationEntry().role == e_PlayerRole_RM ||
             CastPlayer()->GetFormationEntry().role == e_PlayerRole_AM) {
      midfieldStrategy->RequestInput(_mentalImage, rawInputDirection, rawInputVelocityFloat);
    }
    else if (CastPlayer()->GetFormationEntry().role == e_PlayerRole_CF ||
             CastPlayer()->GetFormationEntry().role == e_PlayerRole_ST ||
             CastPlayer()->GetFormationEntry().role == e_PlayerRole_LW ||
             CastPlayer()->GetFormationEntry().role == e_PlayerRole_RW) {
      offenseStrategy->RequestInput(_mentalImage, rawInputDirection, rawInputVelocityFloat);
    }

  }

  // dribble, pass, etcetera
  else if (match->IsInPlay() && !match->IsInSetPiece() && match->GetDesignatedPossessionPlayer() == player && team->GetHumanGamerCount() == 0 && CastPlayer()->GetFormationEntry().role != e_PlayerRole_GK) {
    if (CastPlayer()->GetTimeNeededToGetToBall_ms() < 1000 || match->IsSoloArenaDefenderDuel()) {
      GetOnTheBallCommands(commandQueue, rawInputDirection, rawInputVelocityFloat);
    }
    extraHaste = false; // todo: extra haste when touch anim is queued?
  }

  else if (match->IsInPlay() && !match->IsInSetPiece() && CastPlayer()->GetFormationEntry().role == e_PlayerRole_GK) {
    // Penalty dive (#33): play the far dive clip picked from the zone point; the body slide
    // (Match::DrivePenaltyDive) carries it to the zone and Match::TryPenaltyDiveSave resolves the save.
    Vector3 penaltyDiveTarget, diveClipTarget;
    if (match->GetPenaltyDiveClipTarget(team->GetID(), diveClipTarget)) {
      if (!match->GetPenaltyDiveDebug().fixGetUpAfterDive) {
        _KeeperDeflectCommand(commandQueue, false, true, diveClipTarget);
        return;
      }
      // Only queue Deflect once per penalty kick, and NEVER return without a Movement fallback:
      // short 090_* dive clips end in lay_front before diveUntil_ms expires; returning Deflect-only
      // forced Humanoid::Process into RED ALERT -> ResetPosition() (instant upright teleport).
      if (!match->HasPenaltyDiveAnimStarted(team->GetID())) {
        _KeeperDeflectCommand(commandQueue, false, true, diveClipTarget);
      }
      if (!match->IsShootoutActive()) {
        PlayerCommand holdCommand;
        holdCommand.desiredFunctionType = e_FunctionType_Movement;
        holdCommand.useDesiredMovement = true;
        holdCommand.desiredDirection = player->GetDirectionVec();
        holdCommand.desiredVelocityFloat = idleVelocity;
        holdCommand.useDesiredLookAt = true;
        holdCommand.desiredLookAt = match->GetBall()->Predict(0).Get2D();
        commandQueue.push_back(holdCommand);
        return;
      }
      // In a shootout, fall through into the shootout holdCommand below so stand_up_from_front runs cleanly.
    }

    // Penalty shootout: no rebounds — once the dive has run its course the keeper holds his spot
    // instead of chasing the parried ball (which read as him running off to celebrate).
    if (match->IsShootoutActive() && match->GetShootoutPhase() >= 1) {
      PlayerCommand holdCommand;
      holdCommand.desiredFunctionType = e_FunctionType_Movement;
      holdCommand.useDesiredMovement = true;
      holdCommand.desiredDirection = player->GetDirectionVec();
      holdCommand.desiredVelocityFloat = idleVelocity;
      holdCommand.useDesiredLookAt = true;
      holdCommand.desiredLookAt = match->GetBall()->Predict(0).Get2D();
      commandQueue.push_back(holdCommand);
      return;
    }

    // keeper's mental image for deflections is near-instant; let's just call it premonition ;)
    const MentalImage *keeperMentalImage = _mentalImage;
    static_cast<GoalieDefaultStrategy*>(goalieStrategy)->CalculateIfBallIsBoundForGoal(keeperMentalImage);
    bool boundForGoal = static_cast<GoalieDefaultStrategy*>(goalieStrategy)->IsBallBoundForGoal();
    const bool gkApplyRush =
        team->GetController()->GetEndApplyKeeperRush_ms() > match->GetActualTime_ms();
    if (boundForGoal || gkApplyRush) manualMovement = true;
    if (CastPlayer() != match->GetDesignatedPossessionPlayer()) manualMovement = true;
    goalieStrategy->RequestInput(keeperMentalImage, manualMovementDirection, manualMovementVelocityFloat);

    if (gkApplyRush) {
      // Feed live rush direction/speed into rawInput so Interfere/BallControl/Clearance commands
      // work at full sprint instead of seeing (0,0,0)/idle!
      rawInputDirection = manualMovementDirection;
      rawInputVelocityFloat = manualMovementVelocityFloat;

      // Active sweeper-keeper decision outside own penalty box during manual KeeperRush:
      // No slide tackles (looks silly and leaves goal wide open). Instead:
      // - If the keeper barely arrives in time or an attacker is right on top of the ball ->
      //   decisive first-time clearance forward or into touch (out).
      // - If the keeper wins/reaches the ball cleanly with space -> keep it at his feet via
      //   BallControl/Trap so possession transfers cleanly to the keeper (like a backpass).
      const Vector3 gkPos = player->GetPosition();
      const int side = team->GetSide();
      const float depthFromGoal = pitchHalfW - gkPos.coords[0] * side;
      const bool outsideBox = (depthFromGoal > 16.0f) || (fabs(gkPos.coords[1]) > 19.8f);
      const Vector3 ballNow = match->GetBall()->Predict(0);
      const float distBallNow = (ballNow.Get2D() - gkPos.Get2D()).GetLength();

      if (outsideBox && match->GetBallRetainer() == 0) {
        Team *oppTeam = match->GetTeam(abs(team->GetID() - 1));
        const bool oppControlling = oppTeam && oppTeam->HasPossession();
        Player *closestOpp = oppTeam ? AI_GetClosestPlayer(oppTeam, ballNow.Get2D(), false, 0) : nullptr;
        float oppDistToBall = 999.0f;
        float oppClosingSpeed = 0.0f;
        unsigned int oppTime_ms = 9999u;
        bool oppBlocksForward = false;
        if (closestOpp) {
          const Vector3 oppPos = closestOpp->GetPosition().Get2D();
          const Vector3 toBall = ballNow.Get2D() - oppPos;
          oppDistToBall = toBall.GetLength();
          if (oppDistToBall > 0.05f) {
            oppClosingSpeed = closestOpp->GetMovement().Get2D().GetDotProduct(toBall / oppDistToBall);
          }
          oppTime_ms = closestOpp->GetTimeNeededToGetToBall_ms();
          const float oppForwardDelta = (oppPos.coords[0] - gkPos.coords[0]) * (-side);
          const float oppLatDelta = fabs(oppPos.coords[1] - gkPos.coords[1]);
          oppBlocksForward = (oppForwardDelta > 0.3f && oppForwardDelta < 7.0f && oppLatDelta < 3.5f);
        }
        const unsigned int gkTime_ms = CastPlayer()->GetTimeNeededToGetToBall_ms();
        const Vector3 ballVel = match->GetBall()->GetMovement();
        const bool ballFastTowardOwnGoal = (ballVel.coords[0] * side > 3.5f && oppDistToBall < 7.5f);
        const bool barelyMakesIt = (oppTime_ms < gkTime_ms + 420u);
        const bool oppRightOnBall = (oppDistToBall < 3.8f) || (oppDistToBall < 5.5f && oppClosingSpeed > 2.0f);
        const bool dangerousSituation = oppControlling || oppRightOnBall || barelyMakesIt || ballFastTowardOwnGoal;

        if (dangerousSituation && distBallNow < 1.65f && ballNow.coords[2] < 1.4f &&
            (!oppControlling || CastPlayer()->HasPossession())) {
          const float ySign = (gkPos.coords[1] >= 0.0f) ? 1.0f : -1.0f;
          const bool preferTouchline = (fabs(gkPos.coords[1]) > 14.0f) || oppBlocksForward;
          Vector3 clearDir = preferTouchline
              ? Vector3(-side * 0.62f, ySign * 0.78f, 0.0f)
              : Vector3(-side * 0.92f, ySign * 0.39f, 0.0f);
          clearDir.Normalize(Vector3(-side, 0.0f, 0.0f));
          PlayerCommand clearCmd;
          clearCmd.desiredFunctionType = e_FunctionType_HighPass;
          clearCmd.useDesiredMovement = false;
          clearCmd.useDesiredLookAt = true;
          clearCmd.desiredLookAt = gkPos.Get2D() + clearDir * 20.0f;
          clearCmd.touchInfo.inputDirection = clearDir;
          clearCmd.touchInfo.desiredDirection = clearDir;
          clearCmd.touchInfo.inputPower = preferTouchline ? 0.72f : 0.80f;
          clearCmd.touchInfo.desiredPower = clearCmd.touchInfo.inputPower;
          clearCmd.touchInfo.autoDirectionBias = 0.0f;
          clearCmd.touchInfo.autoPowerBias = 0.0f;
          commandQueue.push_back(clearCmd);
        } else if (!dangerousSituation && CastPlayer()->HasUniquePossession() &&
                   match->GetLastTouchPlayer() == CastPlayer()) {
          // Cleanly intercepted with room: settle/carry gently upfield while possession hands over.
          rawInputDirection = Vector3(-side, 0.0f, 0.0f);
          rawInputVelocityFloat = dribbleVelocity;
        }
      }
    }

    // Only a keeper already carrying the ball at his feet (Outfield) plays the ball with his feet.
    // Otherwise he must go for the catch: a slow ball rolling in from an opponent used to read as
    // "unique possession", which skipped the deflect/catch and made the AI volley it away (#32).
    if (match->GetKeeperState(team->GetID()) != e_KeeperState_Outfield) {
      bool onlyPickupAnims = false;
      if (!boundForGoal && possessionAmount > 1.3f) onlyPickupAnims = true;
      _KeeperDeflectCommand(commandQueue, onlyPickupAnims);
    } else if (!gkApplyRush && CastPlayer()->GetTimeNeededToGetToBall_ms() < 1000 && match->GetDesignatedPossessionPlayer() == player) {
      GetOnTheBallCommands(commandQueue, rawInputDirection, rawInputVelocityFloat);
    }
  }

  bool forceMagnet = false;

  // team pressure
  float ballDistance = _mentalImage->GetBallPrediction(0).Get2D().GetDistance(player->GetPosition());
  if (match->IsInPlay() && !match->IsInSetPiece() &&
      ((team->GetController()->GetEndApplyTeamPressure_ms() > match->GetActualTime_ms() && team->GetController()->GetTeamPressurePlayer() == player) /*|| (player == team->GetDesignatedTeamPossessionPlayer() && ballDistance < 8.0f && CastPlayer()->GetManMarkingID() == -1) */) &&
      !teamHasBestPossession && match->GetDesignatedPossessionPlayer() != player && CastPlayer()->GetFormationEntry().role != e_PlayerRole_GK) {
    forceMagnet = true;
  }

  if (match->IsSoloArenaDefenderDuel() && match->IsInPlay() && !match->IsInSetPiece() &&
      match->GetDesignatedPossessionPlayer() != player && CastPlayer()->GetFormationEntry().role != e_PlayerRole_GK) {
    forceMagnet = true;
    extraHaste = true;
  }

  _SetInput(rawInputDirection, rawInputVelocityFloat);
  if (rawInputDirection.GetLength() != 0) lastDesiredDirection = rawInputDirection; else
                                          lastDesiredDirection = player->GetDirectionVec();
  lastDesiredVelocity = rawInputVelocityFloat;

  if (match->IsInPlay() && !match->IsInSetPiece()) {

    // ball control?
    _BallControlCommand(commandQueue, false, false, false); // last param true == enable sticky run direction.

    // trap?
    _TrapCommand(commandQueue);

    // interfere? (sweeper-keeper rushing out under manual KeeperRush lunges aggressively by any means!)
    bool byAnyMeans = (CastPlayer()->GetFormationEntry().role == e_PlayerRole_GK) &&
                      (team->GetController()->GetEndApplyKeeperRush_ms() > match->GetActualTime_ms());
    _InterfereCommand(commandQueue, byAnyMeans);

    // sliding?
    _SlidingCommand(commandQueue);
  }

  // movement
  if (!manualMovement && match->IsInPlay() && !match->IsInSetPiece()) {

    Player *opp = match->GetTeam(abs(team->GetID() - 1))->GetDesignatedTeamPossessionPlayer();

    if (CastPlayer() != match->GetDesignatedPossessionPlayer()) {

      const bool isCpuTeam = (team->GetHumanGamerCount() == 0);
      const float diff = clamp(GetMatch()->GetMatchDifficulty(), 0.0f, 1.0f);
      float mindSet = AI_GetMindSet(CastPlayer()->GetDynamicFormationEntry().role);
      float huntDistanceThreshold = 10.0f + (1.0f - mindSet) * 10.0f; // 10 + .. * 10
      huntDistanceThreshold *= 0.5f * CastPlayer()->GetFatigueFactorInv() +
                               0.5f * (1.0f - NormalizedClamp(CastPlayer()->GetAverageVelocity(10), idleVelocity, sprintVelocity));
      if (isCpuTeam) {
        // Apply difficulty scaling strictly to CPU teams (human AI teammates stay sharp).
        // Novice (~0.31x), Amateur (~0.51x: gives time to look up), Pro (~0.75x: presses immediately), Legend (1.0x).
        huntDistanceThreshold *= 0.16f + 0.84f * std::pow(diff, 1.25f);
        if (IsRealisticPace()) {
          huntDistanceThreshold *= 0.85f; // calmer midfield shape in Realistic pace
        }
      }

      PlayerImage oppImg = _mentalImage->GetPlayerImage(opp->GetID());
      Vector3 oppHuntPos = isCpuTeam
          ? (oppImg.position + oppImg.movement * 0.12f)
          : (opp->GetPosition() + opp->GetMovement() * 0.12f);

      if (forceMagnet) {

        // make sure the movement command magnets get the best input (which is then used as 'hint' for the 'toball' functions)

        inputDirection = Vector3(team->GetSide() * pitchHalfW, 0, 0) - CastPlayer()->GetPosition();
        inputVelocityFloat = idleVelocity;
        inputDirection.Normalize(CastPlayer()->GetDirectionVec());

      } else if (!teamHasBestPossession && CastPlayer()->GetManMarkingID() == -1 && (oppHuntPos - (CastPlayer()->GetPosition() + CastPlayer()->GetMovement() * 0.04f)).GetLength() < huntDistanceThreshold) { // defend player

          if (player == team->GetDesignatedTeamPossessionPlayer() && possessionAmount > (isCpuTeam ? (0.80f + (1.0f - diff) * 0.20f) : 0.8f)) {
            bool allowSprintMagnet = true;
            if (opp && opp->IsMidSprintDribble()) {
              const Vector3 ballPos2D = match->GetBall()->Predict(0).Get2D();
              const float myBallDist = (ballPos2D - player->GetPosition()).GetLength();
              const float oppBallDist = (ballPos2D - opp->GetPosition()).GetLength();
              allowSprintMagnet = (myBallDist < oppBallDist + 0.30f);
            }
            if (allowSprintMagnet) {
              forceMagnet = true; // don't give up battles too easily
              extraHaste = true;
            }
          }

          // or, defend an opponent, if we don't have anything better to do anyway

          int huntingPlayersNum = (isCpuTeam && diff < 0.65f) ? 1 : 2; // remember, this includes players with man marking id that are not controlled by this hunting code
          if (isCpuTeam && IsRealisticPace() && oppHuntPos.coords[0] * team->GetSide() < -10.0f) {
            huntingPlayersNum = 1; // avoid two-man swarm pressing deep in opponent half in Realistic pace
          }
          std::vector<Player*> closestPlayers;
          AI_GetClosestPlayers(team, oppHuntPos, false, closestPlayers, huntingPlayersNum);
          bool close = false;
          for (unsigned int i = 0; i < closestPlayers.size(); i++) {
            if (closestPlayers.at(i) == player) {
              close = true;
              break;
            }
          }

          if (close) {

            // more 'hunting' method: on Novice/Amateur contain first so the human has time to look up,
            // but step in and challenge if the opponent lingers on the ball instead of staring forever.
            const unsigned int containBudget_ms =
                (isCpuTeam && diff < 0.60f) ? (1400u + (unsigned int)std::round((0.60f - diff) * 2400.0f)) : 0u;
            const bool oppLingering = (opp && opp->GetPossessionDuration_ms() >= containBudget_ms);
            const float standoff = (isCpuTeam && !oppLingering) ? ((1.0f - diff) * 1.1f) : 0.0f;
            Vector3 defendPosition = GetDefendPosition(opp, standoff);
            if (NeedDefendingMovement(team->GetSide(), player->GetPosition(), defendPosition)) {
              inputDirection = (defendPosition - CastPlayer()->GetPosition()).GetNormalized(inputDirection);
              inputVelocityFloat = clamp((defendPosition - CastPlayer()->GetPosition()).GetLength() * distanceToVelocityMultiplier, 0.0f, sprintVelocity);
              if (!isCpuTeam || diff >= 0.60f || oppLingering) {
                forceMagnet = true; // aggressive magnet press on Pro/Legend, or once Amateur/Novice contain window expires
              }
            }

          } // close

      } // else (!forceMagnet)

    } // !designated

    inputVelocityFloat = RangeVelocity(inputVelocityFloat); // emulate controller quantization

    _MovementCommand(commandQueue, forceMagnet, extraHaste);

  } else { // keeper?

    PlayerCommand command;
    command.desiredFunctionType = e_FunctionType_Movement;
    command.useDesiredMovement = true;
    command.desiredDirection = manualMovementDirection;
    assert(command.desiredDirection.coords[2] == 0.0f);
    command.desiredVelocityFloat = manualMovementVelocityFloat;
    command.useDesiredLookAt = true;
    command.desiredLookAt = player->GetPosition() + (_mentalImage->GetBallPrediction(40).Get2D() - player->GetPosition()).GetNormalized(0) * 10.0f;
    commandQueue.push_back(command);

  }
}

void ElizaController::Process() {
  PlayerController::Process();
}

Vector3 ElizaController::GetDirection() {
  return lastDesiredDirection;
}

float ElizaController::GetFloatVelocity() {
  return lastDesiredVelocity;
}

void ElizaController::LoadStrategies() {
  defenseStrategy = new DefaultDefenseStrategy(this);
  midfieldStrategy = new DefaultMidfieldStrategy(this);
  offenseStrategy = new DefaultOffenseStrategy(this);
  goalieStrategy = new GoalieDefaultStrategy(this);
}

bool PreRatingSortFunc(const PreRating &a, const PreRating &b) {
  return a.totalRating > b.totalRating;
}

bool SortPlayersDeepestFirst(Player *a, Player *b) {
  return a->GetPosition().coords[0] * a->GetTeam()->GetSide() < b->GetPosition().coords[0] * b->GetTeam()->GetSide();
}

float ElizaController::GetLazyVelocity(float desiredVelocityFloat) {

  // input is unclamped! use large values (less lazy, apparently we are more off-position)
  float adaptedDesiredVelocityFloat = desiredVelocityFloat;
  // don't use full overflow though
  if (adaptedDesiredVelocityFloat > sprintVelocity) adaptedDesiredVelocityFloat = sprintVelocity + (adaptedDesiredVelocityFloat - sprintVelocity) * 0.1f;

  float startLazinessDistance = 20.0f * (CastPlayer()->GetFatigueFactorInv() * 0.8f + 0.2f);
  float endLazinessDistance = 65.0f * (CastPlayer()->GetFatigueFactorInv() * 0.5f + 0.5f);

  Vector3 oppPos = match->GetTeam(abs(team->GetID() - 1))->GetDesignatedTeamPossessionPlayer()->GetPosition();
  float actionDistance = (player->GetPosition() - oppPos).GetLength();
  float teamPossession = clamp(GetFadingTeamPossessionAmount() - 0.5f, 0.0f, 1.0f);
  float mindSet = AI_GetMindSet(CastPlayer()->GetDynamicFormationEntry().role);

  // if mindSet is high (offensive), be lazy when teamPossession is low. and the other way round for defenders.
  // (midfielders are always half-lazy by role this way; pow() them a bit if this is undesired; this will of course wear them out more than backs and strikers)
  float lazinessByRole = mindSet + teamPossession * (1.0f - mindSet * 2.0f);
  float lazinessByPosition = NormalizedClamp(actionDistance, startLazinessDistance, endLazinessDistance);

  float lazyFactor = lazinessByPosition * (0.5f + lazinessByRole * 0.5f);
  float resultingVelocityFloat = adaptedDesiredVelocityFloat * (1.0f - lazyFactor);

  bool clampToDribble = false;
  if (desiredVelocityFloat >= dribbleVelocity) clampToDribble = true; // no standing still when initially undesired; it would get us further and further away from our desired position *edit: no longer true with the unclamped input
  if (clampToDribble && resultingVelocityFloat < dribbleVelocity) resultingVelocityFloat = dribbleVelocity;

  // short term fatigue/work rate shortage ;)
  // does not heed dribble clamp above, as to simulate players having to stop to catch their breath
  float breathLeftFactor = 1.0f - NormalizedClamp(CastPlayer()->GetAverageVelocity(10), idleVelocity, sprintVelocity);
  float workRate = CastPlayer()->GetStat("mental_workrate");
  breathLeftFactor = std::pow(breathLeftFactor, 0.8f - workRate * 0.2f);
  breathLeftFactor = clamp(breathLeftFactor * 1.2f, 0.0f, 1.0f); // make sure beginning of sprint is full speed
  breathLeftFactor = breathLeftFactor * lazyFactor + 1.0f * (1.0f - lazyFactor); // sometimes, we really need to force it
  resultingVelocityFloat = std::min(resultingVelocityFloat, sprintVelocity * breathLeftFactor);

  return resultingVelocityFloat;
}

Vector3 ElizaController::GetSupportPosition(const MentalImage *mentalImage, const Vector3 &basePosition) {

  float offenseWeight = 0.8f + (AI_GetMindSet(CastPlayer()->GetDynamicFormationEntry().role)) * clamp((GetFadingTeamPossessionAmount() - 0.5f) * 2.0f, 0.0f, 1.0f);
  float distanceWeight = 1.0f;
  float passWeight = 0.8f;
  float movementWeight = 1.5f;
  float formationWeight = 1.6f + clamp((CastPlayer()->GetPosition() - mentalImage->GetBallPrediction(100).Get2D()).GetLength() / 30.0f, 0.0, 1.0f);
  float offsideWeight = 10.0f;

  Vector3 playerPos = player->GetPosition() + player->GetMovement() * 0.1f; // + physics slowness


  // get closest opponents

  std::vector<Player*> opponents;
  std::vector<PlayerImage> opponentImages;
  AI_GetClosestPlayers(match->GetTeam(abs(team->GetID() - 1)), playerPos, false, opponents, 4);
  for (unsigned int i = 0; i < opponents.size(); i++) {
    PlayerImage oppImage = mentalImage->GetPlayerImage(opponents.at(i)->GetID());
    oppImage.position += oppImage.movement * 0.15f;
    opponentImages.push_back(oppImage);
  }


  // add candidate positions

  std::vector<Vector3> candidatePositions;
  candidatePositions.push_back(playerPos);
  float step = (2 * pi) / 12.0f;
  Vector3 pos;
  for (float rad = 0; rad < 2 * pi; rad += step) {
    pos.coords[0] = cos(rad);
    pos.coords[1] = sin(rad);
    candidatePositions.push_back(playerPos + pos * dribbleVelocity);
    candidatePositions.push_back(playerPos + pos * walkVelocity);
    candidatePositions.push_back(playerPos + pos * sprintVelocity);
  }


  // rate candidates

  Vector3 goalPos = Vector3(-team->GetSide() * pitchHalfW, playerPos.coords[1] * 0.8f, 0); // y element is because goal is wider than 0
  float goalDistance = fabs((goalPos - playerPos).GetLength() - 5.0f); // and not all too close
  float ballDistance = (playerPos - mentalImage->GetBallPrediction(100).Get2D()).GetLength();
  float formationDistance = (basePosition - playerPos).GetLength();
  float offside = AI_GetOffsideLine(match, mentalImage, abs(team->GetID() - 1));

  float passRating; // are opponents blocking pass space to this position?

  float bestRating = 0;
  int bestCandidate = 0;

  std::vector<PreRating> preRatings;

  for (unsigned int i = 0; i < candidatePositions.size(); i++) {

    if (fabs(candidatePositions.at(i).coords[0]) < pitchHalfW && fabs(candidatePositions.at(i).coords[1]) < pitchHalfH) {
      PreRating preRating;
      preRating.candidateID = i;

      // offense rating
      preRating.offenseRating = clamp((goalDistance - fabs((goalPos - candidatePositions.at(i)).GetLength() - 5.0)) / sprintVelocity * 0.5 + 0.5, 0.0, 1.0);

      // distance rating
      float candidateBallDistance = (candidatePositions.at(i) - mentalImage->GetBallPrediction(100).Get2D()).GetLength();
      float desiredBallDistance = 10.0f;
      // too close is bad as well..
      if (candidateBallDistance < desiredBallDistance) candidateBallDistance = desiredBallDistance + fabs(candidateBallDistance - desiredBallDistance);
      float candidateBallVsBallDistance = (ballDistance - candidateBallDistance);

      preRating.distanceRating = clamp((candidateBallVsBallDistance / sprintVelocity) * 0.5f + 0.5f, 0.0f, 1.0f);

      // movement rating
      preRating.movementRating = 1.0 - clamp((player->GetMovement() - (candidatePositions.at(i) - playerPos)).GetLength() / (2 * sprintVelocity), 0.0, 1.0);

      // formation rating
      preRating.formationRating = clamp(((formationDistance - (basePosition - candidatePositions.at(i)).GetLength()) / sprintVelocity) * 0.5 + 0.5, 0.0, 1.0);

      // offside rating
      bool isOffside = false;
      if (candidatePositions.at(i).coords[0] * -team->GetSide() >= offside * -team->GetSide()) isOffside = true;
      preRating.offsideRating = isOffside ? 0.0 : 1.0;

      preRating.totalRating = preRating.offenseRating * offenseWeight + preRating.distanceRating * distanceWeight + preRating.movementRating * movementWeight + preRating.formationRating * formationWeight + preRating.offsideRating * offsideWeight;

      // small bonus for 'current position'
      if (i == 0) preRating.totalRating += 0.1f;

      preRatings.push_back(preRating);
    }
  }

  std::sort(preRatings.begin(), preRatings.end(), PreRatingSortFunc);

  for (unsigned int i = 0; i < preRatings.size() / 3; i++) {

    const PreRating &preRating = preRatings.at(i);
    int candidateID = preRating.candidateID;

    // pass rating
    passRating = 1.0;
    Vector3 checkPosition = candidatePositions.at(candidateID) + (mentalImage->GetBallPrediction(240).Get2D() - candidatePositions.at(candidateID)).GetNormalized(0) * 2.0f;
    for (unsigned int o = 0; o < opponentImages.size(); o++) {
      float oppDist = pow(clamp((opponentImages.at(o).position - checkPosition).GetLength() / 8.0f, 0.0f, 1.0f), 1.2f); // 0 .. 1 == worst, best
      if (oppDist < passRating) passRating = oppDist;
    }

    // total rating
    float totalRating = preRating.totalRating + passRating * passWeight;
    if (totalRating > bestRating) {
      bestRating = totalRating;
      bestCandidate = candidateID;
    }

  }

  Vector3 result = candidatePositions.at(bestCandidate);

  return result;
}

Vector3 ElizaController::GetSupportPosition_ForceField(const MentalImage *mentalImage, const Vector3 &basePosition, bool makeRun) {

  Player *designatedPlayer = team->GetDesignatedTeamPossessionPlayer();

  Vector3 currentPos = player->GetPosition() + CastPlayer()->GetMovement() * 0.1f; //basePosition;
  Vector3 mainManPos = designatedPlayer->GetPosition() + designatedPlayer->GetMovement() * 0.1f;

  std::vector<ForceSpot> forceField;


  // support position

  float dynamicMindSet = AI_GetMindSet(CastPlayer()->GetDynamicFormationEntry().role);
  float ballDistance = (match->GetBall()->Predict(250).Get2D() - player->GetPosition()).GetLength();
  float ballDistanceX = fabs(match->GetBall()->Predict(250).coords[0] - player->GetPosition().coords[0]);

  bool forceNoOffside = true;

  float basePositionWeight = 0.7f;
  float overallWeight = 1.0f;
  float opponentRepelWeight = 0.3f * overallWeight;
  float teammateRepelWeight = 0.4f * overallWeight;
  float ballRepelWeight = 1.0f * overallWeight;
  float runWeight = 1.0f * overallWeight;
  float flockToPossessionPlayerWeight = 0.45f * overallWeight;

  float webScale = 0.75f;

  switch (CastPlayer()->GetDynamicFormationEntry().role) {
    case e_PlayerRole_CB:
    case e_PlayerRole_LB:
    case e_PlayerRole_RB:
      opponentRepelWeight *= 2.2f;
      break;
    case e_PlayerRole_DM:
      opponentRepelWeight *= 2.0f;
      break;
    case e_PlayerRole_CM:
    case e_PlayerRole_LM:
    case e_PlayerRole_RM:
      opponentRepelWeight *= 1.6f;
      break;
    case e_PlayerRole_AM:
    case e_PlayerRole_LW:
    case e_PlayerRole_RW:
      opponentRepelWeight *= 1.2f;
      break;
    case e_PlayerRole_CF:
    case e_PlayerRole_ST:
      opponentRepelWeight *= 1.0f;
      break;
    default:
      break;
  }

  float offsideX = AI_GetOffsideLine(match, _mentalImage, abs(team->GetID() - 1), 240);
  float adaptedMakeRun = makeRun;

  // actual base position
  {
    ForceSpot spot;
    spot.origin = basePosition;

    // let left and right flank flow forwards and backwards every period_sec seconds, for some dynamics
    // except for one close player, who should always run forward for support
    Player *forwardSupportPlayer = team->GetController()->GetForwardSupportPlayer();
    if (player == forwardSupportPlayer) {
      spot.origin.coords[0] += -team->GetSide() * (0.3f + 0.7f * dynamicMindSet) * 12.0f;
    } else {
      /* sine version
      float amount = 8.0f;//14.0f;//8.0f;
      float period_sec = 7.0f;
      float phase_offset = NormalizedClamp(currentPos.coords[1], -pitchHalfH, pitchHalfH);
      amount *= sin(match->GetActualTime_ms() * 0.001f * ((1.0f / period_sec) * 2.0f * pi) + (phase_offset * 2.0f * pi)) * 0.5f + 0.5f;
      float delta = -team->GetSide() * curve(dynamicMindSet, 0.5f) * (1.0f - pow(NormalizedClamp(ballDistanceX, 1.0f, 30.0f), 1.5f)) * amount; // offensive crew
      spot.origin.coords[0] += delta;
      */
      // lane version
      float amount = 22.0f;
      float laneY = -signSide(mainManPos.coords[1]) * 8.0f;
      amount *= curve(1.0f - NormalizedClamp(fabs(laneY - currentPos.coords[1]), 0.0f, 30.0f), 1.0f);
      float delta = -team->GetSide() * std::pow(dynamicMindSet, 1.5f) * amount;
      spot.origin.coords[0] += delta;
    }

    spot.magnetType = e_MagnetType_Attract;
    spot.decayType = e_DecayType_Constant;
    spot.power = 1.0f * basePositionWeight;
    // the farther away from this position, the more we are attracted to it
    spot.power *= 0.3f + 0.7f * NormalizedClamp((spot.origin - currentPos).GetLength(), 0.0f, 20.0f);
    forceField.push_back(spot);
  }

  if (adaptedMakeRun) {
    ForceSpot spot;
    spot.origin = Vector3(-team->GetSide() * pitchHalfW, currentPos.coords[1] * 0.5f, 0.0f);//player->GetDirectionVec() * 100.0f;// / distanceToVelocityMultiplier;
    spot.magnetType = e_MagnetType_Attract;
    spot.decayType = e_DecayType_Constant;
    spot.power = 2.0f * runWeight;
    forceField.push_back(spot);
  }

  // stay away from opponents
  std::vector<Player*> opponents;
  AI_GetClosestPlayers(match->GetTeam(abs(team->GetID() - 1)), mainManPos * 0.3f + currentPos + 0.7f, false, opponents, 3);
  for (unsigned int i = 0; i < opponents.size(); i++) {
    const PlayerImage &oppImg = mentalImage->GetPlayerImage(opponents.at(i)->GetID());
    ForceSpot spot;
    Vector3 oppPos = oppImg.position + oppImg.movement * 0.1f;
    spot.origin = oppPos + (oppPos - mainManPos).GetNormalized(0) * 2.0f; // anti-magnet behind opponent, because the pass-way must be cleared
    spot.magnetType = e_MagnetType_Repel;
    spot.decayType = e_DecayType_Variable;
    spot.power = 1.0f * opponentRepelWeight;
    spot.scale = 5.0f;
    if (adaptedMakeRun) {
      spot.scale = 2.0f;
      spot.power *= 0.5f;
    }
    spot.exp = 0.7f;
    forceField.push_back(spot);
  }

  // stay away from teammates
  if (team->GetFadingTeamPossessionAmount() >= 1.02f) {
    std::vector<Player*> players;
    AI_GetClosestPlayers(team, currentPos, false, players, 6);
    for (unsigned int i = 0; i < players.size(); i++) {
      if (players.at(i) != CastPlayer()) {
        const PlayerImage &mateImg = mentalImage->GetPlayerImage(players.at(i)->GetID());
        ForceSpot spot;
        spot.origin = mateImg.position + mateImg.movement * 0.1f;
        spot.magnetType = e_MagnetType_Repel;
        spot.decayType = e_DecayType_Variable;
        spot.power = 1.0f * teammateRepelWeight;
        spot.scale = 14.0f * webScale;
        spot.exp = 1.0f;
        forceField.push_back(spot);
      }
    }
  }

  // stay away from ball (to not get in the way of passes and possessionplayer)
  if (CastPlayer() != designatedPlayer && team->GetFadingTeamPossessionAmount() >= 1.06f) {
    ForceSpot spot;
    spot.magnetType = e_MagnetType_Repel;
    spot.decayType = e_DecayType_Variable;
    spot.power = 1.0f * ballRepelWeight;
    spot.scale = 2.0f;
    spot.exp = 0.5f;
    spot.origin = mentalImage->GetBallPrediction(200).Get2D();
    forceField.push_back(spot);
    spot.origin = mentalImage->GetBallPrediction(350).Get2D();
    forceField.push_back(spot);
    spot.origin = mentalImage->GetBallPrediction(500).Get2D();
    forceField.push_back(spot);
    spot.origin = mentalImage->GetBallPrediction(650).Get2D();
    forceField.push_back(spot);
  }

  if (CastPlayer() != designatedPlayer) {

    // attract to teammate in possession
    {
      ForceSpot spot;
      spot.origin = mainManPos;
      spot.magnetType = e_MagnetType_Attract;
      spot.decayType = e_DecayType_Variable;
      spot.power = 1.0f * flockToPossessionPlayerWeight;
      spot.scale = 28.0f * webScale;
      spot.exp = 1.0f;
      forceField.push_back(spot);
    }

    // ..yet not too close
    {
      ForceSpot spot;
      spot.origin = mainManPos;
      spot.magnetType = e_MagnetType_Repel;
      spot.decayType = e_DecayType_Variable;
      spot.power = 1.0f * flockToPossessionPlayerWeight;
      spot.scale = 16.0f * webScale;
      spot.exp = 1.0f;
      forceField.push_back(spot);
    }
  }

  Vector3 forceFieldPosition = currentPos + AI_GetForceFieldMovement(forceField, currentPos, 7);//8);

  float margin = 0.08f;
  if (forceNoOffside) if (forceFieldPosition.coords[0] * -team->GetSide() > (offsideX * -team->GetSide()) - margin) forceFieldPosition.coords[0] = offsideX - (margin * -team->GetSide());

  forceFieldPosition.coords[0] = clamp(forceFieldPosition.coords[0], -pitchHalfW, pitchHalfW);
  forceFieldPosition.coords[1] = clamp(forceFieldPosition.coords[1], -pitchHalfH, pitchHalfH);

  return forceFieldPosition;
}

void ElizaController::Reset() {
  lastDesiredDirection = Vector3(0);
  lastDesiredVelocity = 0;
  onBallSince_ms = 0;
  penaltyPlanStartTime_ms = 0;
  penaltyPlanReady = false;
  penaltyShotType = e_ShotType_Normal;
  freeKickPlanStartTime_ms = 0;
  freeKickThinkDelay_ms = 900;
  freeKickPlanReady = false;
  freeKickMode = e_AIFK_None;
  freeKickStickY = 0.0f;
  freeKickTargetPlayerID = -1;
}

void ElizaController::GetOnTheBallCommands(std::vector<PlayerCommand> &commandQueue, Vector3 &rawInputDirection, float &rawInputVelocityFloat) {

  float oneTouchIsHard = 0.0f;
  float movementDiff = NormalizedClamp((match->GetBall()->GetMovement() - CastPlayer()->GetMovement()).GetLength(), 0.0f, 10.0f);
  oneTouchIsHard = movementDiff - CastPlayer()->GetStat("technical_shortpass") * movementDiff * 0.8f;

  std::vector<PlayerImage> opponentPlayerImages;
  _mentalImage->GetTeamPlayerImages(abs(team->GetID() - 1), -1, opponentPlayerImages);
  if (match->IsSoloArenaDefenderDuel()) {
    std::vector<PlayerImage> activeOpps;
    for (unsigned int i = 0; i < opponentPlayerImages.size(); i++) {
      if (fabs(opponentPlayerImages.at(i).position.coords[0]) <= pitchHalfW + 8.0f) {
        activeOpps.push_back(opponentPlayerImages.at(i));
      }
    }
    opponentPlayerImages = activeOpps;
  }


  // Compute dribble movement first so shot/pass/cross commands can see the intended dribble pace/direction.
  if (match->IsSoloArenaDefenderDuel()) {
    // Arena 1v1 Defender Duel: drive forward toward goal, juking laterally around the human defender
    // instead of retreating backward.
    const Vector3 myPos = player->GetPosition();
    const float attackDirX = -float(team->GetSide());
    const Vector3 goalPos(attackDirX * pitchHalfW, clamp(myPos.coords[1] * 0.45f, -6.5f, 6.5f), 0.0f);
    Vector3 toGoal = (goalPos - myPos).GetNormalized(Vector3(attackDirX, 0.0f, 0.0f));
    Vector3 dir = toGoal;
    float vel = sprintVelocity;

    if (!opponentPlayerImages.empty()) {
      const PlayerImage &defImg = opponentPlayerImages.at(0);
      const Vector3 defPos = defImg.position + defImg.movement * 0.18f;
      const Vector3 toDef = defPos - myPos;
      const float defDist = toDef.GetLength();
      const float fwdDot = (defDist > 0.05f) ? (toDef / defDist).GetDotProduct(toGoal) : 1.0f;

      if (defDist < 9.5f && fwdDot > -0.15f) {
        const float dy = myPos.coords[1] - defPos.coords[1];
        float evadeY = 1.0f;
        if (myPos.coords[1] > 18.0f) {
          evadeY = -1.0f;
        } else if (myPos.coords[1] < -18.0f) {
          evadeY = 1.0f;
        } else if (fabs(dy) > 0.35f) {
          evadeY = (dy > 0.0f) ? 1.0f : -1.0f;
        } else {
          evadeY = (myPos.coords[1] >= 0.0f) ? -1.0f : 1.0f;
        }
        const float evadeWeight = clamp(1.0f - defDist / 9.5f, 0.0f, 1.0f) * 0.85f;
        dir = (toGoal + Vector3(0.0f, evadeY * evadeWeight, 0.0f)).GetNormalized(toGoal);
        if (dir.coords[0] * attackDirX < 0.35f) {
          dir.coords[0] = attackDirX * 0.35f;
          dir.Normalize(toGoal);
        }
        if (defDist < 5.5f && fwdDot > 0.2f) {
          vel = walkVelocity + (sprintVelocity - walkVelocity) * 0.45f;
        }
      }
    }
    rawInputDirection = dir;
    rawInputVelocityFloat = RangeVelocity(vel);
  } else {
    AI_GetBestDribbleMovement(match, player->GetID(), _mentalImage, rawInputDirection, rawInputVelocityFloat, team->GetTeamData()->GetTactics());
  }

  // DECIDE WHAT TO DO

  const float attackDirX = -float(team->GetSide());
  const Vector3 carrierPos = player->GetPosition().Get2D();
  const float carrierAttX = carrierPos.coords[0] * attackDirX;

  float closestAheadOppDist = 999.0f;
  for (unsigned int i = 0; i < opponentPlayerImages.size(); i++) {
    const Vector3 toOpp = opponentPlayerImages.at(i).position.Get2D() - carrierPos;
    const float d = toOpp.GetLength();
    if (toOpp.coords[0] * attackDirX > -1.0f && d < closestAheadOppDist) {
      closestAheadOppDist = d;
    }
  }
  const bool underPressure = (closestAheadOppDist < 4.2f);

  float longPossessionFactor = std::pow(NormalizedClamp(CastPlayer()->GetPossessionDuration_ms(), 0, 5000), 2.0f);

  // 1. Evaluate shooting FIRST (Humanoid picks the first applicable command in commandQueue).
  //    Inspect opposing goalkeeper position so the AI exploits empty goals, chips rushing
  //    keepers, curls from half-spaces, and blasts power drives when given space.
  const Vector3 goalCenter(pitchHalfW * attackDirX, 0.0f, 0.0f);
  const float rawGoalDist = (goalCenter - carrierPos).GetLength();
  const float goalDist = NormalizedClamp(rawGoalDist, 0.0f, 32.0f);
  float idealShotPosFactor = 1.0f - NormalizedClamp((Vector3((pitchHalfW - 6.0f) * attackDirX, 0, 0) - carrierPos).GetLength(), 0.0f, 22.0f);
  idealShotPosFactor = curve(idealShotPosFactor, 1.0f);

  Team *oppTeamPtr = match->GetTeam(abs(team->GetID() - 1));
  Player *oppGoalie = oppTeamPtr ? oppTeamPtr->GetGoalie() : nullptr;
  bool hasActiveOnPitchGk = false;
  Vector3 gkPos(pitchHalfW * attackDirX, 0.0f, 0.0f);
  float gkDepthFromLine = 0.0f;
  float gkLateral = 0.0f;
  float distCarrierToGk = 999.0f;
  bool keeperBehindCarrier = false;
  bool goalEmpty = false;
  bool keeperRushingOut = false;

  if (oppGoalie && oppGoalie->IsActive()) {
    const Vector3 gPos = oppGoalie->GetPosition().Get2D();
    if (std::fabs(gPos.coords[0]) <= pitchHalfW + 4.0f) {
      hasActiveOnPitchGk = true;
      gkPos = gPos;
      gkDepthFromLine = (pitchHalfW * attackDirX - gkPos.coords[0]) * attackDirX;
      gkLateral = gkPos.coords[1];
      distCarrierToGk = (gkPos - carrierPos).GetLength();
      keeperBehindCarrier = ((gkPos.coords[0] - carrierPos.coords[0]) * attackDirX < -0.5f);
    }
  }

  // Declare goalEmpty only when an active on-pitch goalkeeper has actually left the goal
  // (beaten behind the carrier, rushed far out, or dragged wide). When the GK is parked off-pitch
  // by solo debug drills (|x| > pitchHalfW + 4), keep normal defended-goal shot variety/calibration.
  if (hasActiveOnPitchGk &&
      (keeperBehindCarrier || gkDepthFromLine > 11.5f ||
       std::fabs(gkLateral) > goalHalfWidth + 1.5f)) {
    goalEmpty = true;
  }

  if (hasActiveOnPitchGk && !keeperBehindCarrier && gkDepthFromLine >= 4.2f &&
      rawGoalDist >= 7.0f && rawGoalDist <= 24.5f && distCarrierToGk >= 2.2f &&
      match->GetBall()->Predict(0).coords[2] <= 0.45f) {
    const Vector3 toGoalDir = (goalCenter - carrierPos).GetNormalized(Vector3(attackDirX, 0.0f, 0.0f));
    const Vector3 toGk = gkPos - carrierPos;
    const float proj = toGk.GetDotProduct(toGoalDir);
    if (proj > 1.2f && proj < rawGoalDist - 1.5f) {
      const float perpDist = (toGk - toGoalDir * proj).GetLength();
      if (perpDist < 4.5f) {
        keeperRushingOut = true;
      }
    }
  }

  bool queuedPrimeShot = false;
  PlayerCommand pendingShotCommand;
  bool hasPendingShot = false;

  const bool inNormalShotZone = (idealShotPosFactor > 0.08f && carrierAttX > 25.0f && rawGoalDist < 28.0f);
  const bool inEmptyGoalShotZone = (goalEmpty && carrierAttX > 12.0f && rawGoalDist < 42.0f);

  if (inNormalShotZone || inEmptyGoalShotZone) {
    const float cornerAimMag = goalEmpty ? 1.85f : 3.25f;
    float odds1 = _GetPassingOdds(Vector3((pitchHalfW + 1.0f) * attackDirX, -cornerAimMag, 0), e_FunctionType_Shot, opponentPlayerImages, 3.0f);
    float odds2 = _GetPassingOdds(Vector3((pitchHalfW + 1.0f) * attackDirX,  0.0f, 0), e_FunctionType_Shot, opponentPlayerImages, 3.0f);
    float odds3 = _GetPassingOdds(Vector3((pitchHalfW + 1.0f) * attackDirX,  cornerAimMag, 0), e_FunctionType_Shot, opponentPlayerImages, 3.0f);

    // When keeper rushes out, also evaluate outfield-only lane odds so a chip over the keeper isn't suppressed.
    float chipLaneOdds = 0.0f;
    if (keeperRushingOut) {
      std::vector<PlayerImage> outfieldOpps;
      outfieldOpps.reserve(opponentPlayerImages.size());
      const int gkId = oppGoalie ? oppGoalie->GetID() : -1;
      for (unsigned int oi = 0; oi < opponentPlayerImages.size(); oi++) {
        if (opponentPlayerImages.at(oi).playerID != gkId) {
          outfieldOpps.push_back(opponentPlayerImages.at(oi));
        }
      }
      chipLaneOdds = std::pow(_GetPassingOdds(Vector3((pitchHalfW + 1.0f) * attackDirX, 0.0f, 0), e_FunctionType_Shot, outfieldOpps, 3.0f), 0.5f);
    }

    float odds = odds2;
    float y = 0.0f;
    if (goalEmpty) {
      // Empty goal: aim safely inside the center / widest open corridor rather than hugging the post.
      if (odds2 >= 0.45f) {
        odds = odds2;
        y = random(-0.55f, 0.55f);
      } else if (odds1 >= odds3) {
        odds = odds1;
        y = -1.65f;
      } else {
        odds = odds3;
        y = 1.65f;
      }
    } else {
      // Contested goal: prefer open corner away from the keeper instead of shooting straight at him.
      const float gkBias1 = (gkLateral >  0.55f) ? 0.10f : ((gkLateral < -0.55f) ? -0.06f : 0.0f);
      const float gkBias3 = (gkLateral < -0.55f) ? 0.10f : ((gkLateral >  0.55f) ? -0.06f : 0.0f);
      const float score1 = odds1 + gkBias1;
      const float score3 = odds3 + gkBias3;
      const float farCornerY = (carrierPos.coords[1] >= 0.0f) ? -cornerAimMag : cornerAimMag;
      if (score1 >= odds - 0.05f && score3 >= odds - 0.05f) {
        if (score1 > score3 + 0.06f) { odds = odds1; y = -cornerAimMag; }
        else if (score3 > score1 + 0.06f) { odds = odds3; y = cornerAimMag; }
        else {
          odds = std::max(odds1, odds3);
          // Slight natural preference for the far corner when both corners are equally open.
          y = (random(0.0f, 1.0f) < 0.62f) ? farCornerY : -farCornerY;
        }
      } else if (score1 >= odds - 0.05f) {
        odds = odds1; y = -cornerAimMag;
      } else if (score3 >= odds - 0.05f) {
        odds = odds3; y = cornerAimMag;
      }
    }

    odds = std::pow(odds, 0.5f);
    const float effectiveOdds = keeperRushingOut ? std::max(odds, chipLaneOdds) : odds;
    if (Verbose()) printf("ODDS: %f\n", effectiveOdds);

    // Require cleaner shooting lane from outside the box; be decisive inside 19 m or on an empty net.
    float shotNeed = (rawGoalDist <= 19.0f) ? 0.45f : (0.62f + NormalizedClamp(rawGoalDist, 19.0f, 28.0f) * 0.28f);
    if (goalEmpty) {
      shotNeed = (rawGoalDist <= 26.0f) ? 0.30f : (0.42f + NormalizedClamp(rawGoalDist, 26.0f, 42.0f) * 0.25f);
    }

    if (effectiveOdds + random(0.0f, 0.35f) > shotNeed) {
      const float techShot = clamp(player->GetStat("technical_shot"), 0.01f, 1.0f);
      const float shotPower = clamp(player->GetStat("physical_shotpower"), 0.01f, 1.0f);
      const float calmness = clamp(player->GetStat("mental_calmness"), 0.01f, 1.0f);
      const bool isLeftFooted = CastPlayer()->IsLeftFooted();
      // Player-relative flank sign when facing goal: >0 = left half-space, <0 = right half-space.
      const float flankY = carrierPos.coords[1] * attackDirX;
      const float absFlankY = std::fabs(flankY);
      const bool onCutInFlank = (!isLeftFooted && flankY > 2.2f) || (isLeftFooted && flankY < -2.2f);
      const bool ballLowEnoughForStyle = (match->GetBall()->Predict(0).coords[2] <= 0.45f);

      e_ShotType chosenType = e_ShotType_Normal;
      float targetGauge = 0.42f;
      float aimY = y;

      if (goalEmpty) {
        // Empty goal: calm placed finish into the open frame (or lob if keeper is stranded far ahead).
        if (keeperRushingOut && rawGoalDist >= 13.0f && rawGoalDist <= 24.5f &&
            random(0.0f, 1.0f) < (0.30f + 0.25f * techShot)) {
          chosenType = e_ShotType_Chip;
          aimY = clamp(y, -1.6f, 1.6f);
          targetGauge = random(0.26f, 0.44f);
        } else {
          chosenType = e_ShotType_Normal;
          aimY = clamp(y, -1.9f, 1.9f);
          // Safe driven finish (never skying over the crossbar on an open net).
          targetGauge = clamp(0.16f + NormalizedClamp(rawGoalDist, 6.0f, 38.0f) * 0.34f + random(-0.04f, 0.06f),
                              0.14f, 0.54f);
        }
      } else {
        // 1) Chip over a rushing goalkeeper (1v1 or keeper caught well off his line).
        bool picked = false;
        if (keeperRushingOut && chipLaneOdds >= 0.45f) {
          const float rushFactor = NormalizedClamp(gkDepthFromLine, 4.2f, 11.0f);
          const float chipProb = clamp(0.28f + 0.40f * rushFactor + 0.18f * (0.5f * techShot + 0.5f * calmness),
                                       0.22f, 0.80f);
          if (random(0.0f, 1.0f) < chipProb) {
            chosenType = e_ShotType_Chip;
            aimY = clamp((std::fabs(gkLateral) > 1.0f) ? (-signSide(gkLateral) * 1.4f) : random(-1.4f, 1.4f), -2.0f, 2.0f);
            targetGauge = clamp(0.26f + NormalizedClamp(rawGoalDist, 8.0f, 24.0f) * 0.18f + random(-0.04f, 0.05f),
                                0.22f, 0.48f);
            picked = true;
          }
        }

        // 2) Curled finesse shot (half-spaces / edge of box / technical placement around keeper).
        if (!picked && ballLowEnoughForStyle && rawGoalDist >= 10.0f && rawGoalDist <= 26.0f) {
          float curlProb = 0.0f;
          if (absFlankY >= 2.8f) {
            curlProb = onCutInFlank
                ? (0.48f + 0.28f * techShot)
                : (0.20f + 0.22f * techShot);
          } else if (rawGoalDist >= 11.0f && rawGoalDist <= 21.0f && techShot >= 0.52f) {
            curlProb = 0.18f + 0.24f * techShot;
          }
          if (curlProb > 0.0f && random(0.0f, 1.0f) < curlProb) {
            chosenType = e_ShotType_Curl;
            // Curled shots naturally target the far corner when cutting in from a half-space.
            if (absFlankY >= 2.8f) {
              aimY = (carrierPos.coords[1] >= 0.0f) ? -3.15f : 3.15f;
            } else if (std::fabs(aimY) < 0.5f) {
              aimY = (gkLateral >= 0.0f) ? -3.10f : 3.10f;
            }
            if (rawGoalDist < 14.5f) {
              targetGauge = random(0.24f, 0.50f);
            } else {
              targetGauge = clamp(0.38f + NormalizedClamp(rawGoalDist, 14.5f, 26.0f) * 0.22f + random(-0.06f, 0.06f),
                                  0.32f, 0.62f);
            }
            picked = true;
          }
        }

        // 3) Power instep drive vs low placed finish (Normal shot).
        if (!picked) {
          chosenType = e_ShotType_Normal;
          const bool wantPowerDrive =
              (rawGoalDist >= 15.0f) ||
              (rawGoalDist >= 11.5f && shotPower >= 0.55f && random(0.0f, 1.0f) < (0.35f + 0.35f * shotPower));
          if (wantPowerDrive) {
            // Powerful laces drive: upper-mid to top corner, staying mostly under the 73% overcharge knee.
            targetGauge = clamp(
                0.50f + NormalizedClamp(rawGoalDist, 13.0f, 28.0f) * 0.18f +
                    (shotPower - 0.5f) * 0.08f + random(-0.06f, 0.08f) +
                    (1.0f - techShot) * random(0.0f, 0.08f),
                0.44f, 0.78f);
          } else {
            // Close-range crisp low/low-mid placed finish into the corner.
            targetGauge = clamp(
                0.14f + NormalizedClamp(rawGoalDist, 6.0f, 16.0f) * 0.24f + random(-0.05f, 0.09f),
                0.12f, 0.44f);
          }
        }
      }

      // Aim scatter: tight on an empty goal; realistic on a defended goal (trying to beat a
      // keeper in the corners naturally risks pulling wide, while an open net is a composed tap-in).
      float aimJitter = 0.0f;
      if (goalEmpty) {
        aimJitter = (0.35f + 0.55f * (1.0f - techShot)) * (0.25f + 0.75f * goalDist);
      } else if (chosenType == e_ShotType_Chip) {
        aimJitter = (1.15f + 1.10f * (1.0f - techShot)) * (0.50f + 0.50f * goalDist);
      } else if (chosenType == e_ShotType_Curl) {
        aimJitter = (2.05f + 1.55f * (1.0f - techShot)) * (0.62f + 0.38f * goalDist);
      } else {
        aimJitter = (2.35f + 1.70f * (1.0f - techShot)) * (0.65f + 0.35f * goalDist);
      }

      const Vector3 shotOrigin = CastPlayer()->GetPosition() + CastPlayer()->GetMovement() * 0.15f;
      const Vector3 aimedDir =
          (Vector3((pitchHalfW + 1.0f) * attackDirX, aimY + random(-aimJitter, aimJitter), 0.0f) - shotOrigin)
              .GetNormalized(Vector3(attackDirX, 0.0f, 0.0f));
      const float desiredPower = clamp(std::pow(targetGauge, 0.6f), 0.01f, 1.0f);

      pendingShotCommand.desiredFunctionType = e_FunctionType_Shot;
      pendingShotCommand.useDesiredMovement = false;
      pendingShotCommand.useDesiredLookAt = false;
      pendingShotCommand.desiredVelocityFloat = rawInputVelocityFloat;
      pendingShotCommand.touchInfo.inputDirection = aimedDir;
      pendingShotCommand.touchInfo.autoDirectionBias = 0.0f;

      const setpiecelogic::ShotPlan shotPlan = setpiecelogic::PlanShot(
          match->GetBall()->Predict(0), team->GetSide(), aimedDir, desiredPower, chosenType);
      setpiecelogic::ApplyShotPlan(pendingShotCommand.touchInfo, shotPlan);

      hasPendingShot = true;
      if ((rawGoalDist <= 19.5f && effectiveOdds >= 0.48f) || (goalEmpty && effectiveOdds >= 0.42f)) {
        commandQueue.push_back(pendingShotCommand);
        queuedPrimeShot = true;
      }
    }
  }

  // 2. Pass selection
  const float roleMindSet = AI_GetMindSet(CastPlayer()->GetDynamicFormationEntry().role);
  float forwardSpaceWeight = 0.45f + (underPressure ? 0.55f : 0.0f);
  float spaceWeight = 0.35f + (underPressure ? 0.50f : 0.0f);
  float forwardWeight = 2.0f + roleMindSet * 5.0f;

  const float cpuDiff = clamp(match->GetMatchDifficulty(), 0.0f, 1.0f);
  const float holdFactor = clamp((0.95f - cpuDiff) / 0.95f, 0.0f, 1.0f);
  const int passJitter_ms = int((player->GetID() * 37 + (match->GetActualTime_ms() / 2000) * 13) % 17) * 10;
  int minPassHold_ms = (holdFactor > 0.0f)
      ? int(std::round(std::pow(holdFactor, 1.15f) * 1050.0f)) + int(std::round(passJitter_ms * holdFactor))
      : 0;
  if (IsRealisticPace() && !underPressure) {
    minPassHold_ms += 280; // composed build-up beat instead of one-touch ping-pong
  }
  if (underPressure) {
    minPassHold_ms = int(std::round(minPassHold_ms * 0.45f));
  }
  const unsigned long held_ms = (onBallSince_ms > 0 && match->GetActualTime_ms() >= onBallSince_ms)
      ? (match->GetActualTime_ms() - onBallSince_ms)
      : 0;
  const bool allowNormalPass = (minPassHold_ms == 0) || (onBallSince_ms > 0 && (int)held_ms >= minPassHold_ms);

  float totalWeight1 = forwardSpaceWeight + spaceWeight + forwardWeight;
  float tacticalImprovementThreshold = 0.055f * (1.0f - roleMindSet) + (1.0f - cpuDiff) * 0.06f;
  if (underPressure) tacticalImprovementThreshold *= 0.45f; // when pressed, accept lateral/support outlets too

  // second selection
  float tacticalDiffWeight =
      1.0f +
      std::pow(roleMindSet, 2.0f) * 8.0f;
  float passWeight = 1.0f;
  float passMinimum = 0.2f * (1.0f - roleMindSet) - longPossessionFactor * 0.1f;

  float totalWeight2 = tacticalDiffWeight + passWeight;

  // name says it all
  float passThreshold = 0.1f - longPossessionFactor * 0.05f - (underPressure ? 0.03f : 0.0f);

  // self rating
  const TacticalPlayerSituation &sit = CastPlayer()->GetTacticalSituation();
  float tacticalRating = sit.forwardSpaceRating * forwardSpaceWeight +
                         sit.spaceRating * spaceWeight +
                         sit.forwardRating * forwardWeight;

  tacticalRating /= totalWeight1;

  // collect pass target candidates
  std::vector<Player*> mates;
  team->GetActivePlayers(mates);

  const float offsideLineX = AI_GetOffsideLine(match, _mentalImage, abs(team->GetID() - 1), 120);
  const float ballAttX = match->GetBall()->Predict(0).coords[0] * attackDirX;

  struct MateRating {
    Player *player;
    float tacticalRating;
    float tacticalDiffRating;
    float passRating;
    float proximityRating;
    e_FunctionType passType;
  };

  float bestTotalRating = 0.0f;
  MateRating bestMateRating;
  TacticalPlayerSituation bestMateSit;
  bestMateRating.player = 0;
  bestMateRating.passRating = 0.0f;
  bestMateRating.passType = e_FunctionType_ShortPass;
  if (!match->IsSoloArenaDefenderDuel()) {
  for (unsigned int i = 0; i < mates.size(); i++) {

    if (mates.at(i) != CastPlayer()) {
      const Vector3 matePos = mates.at(i)->GetPosition().Get2D();
      const float mateAttX = matePos.coords[0] * attackDirX;
      // Don't pass to an offside teammate.
      if (mateAttX > 0.0f && mateAttX > ballAttX + 0.1f && mateAttX > offsideLineX * attackDirX + 0.15f) {
        continue;
      }

      const TacticalPlayerSituation &mateSit = mates.at(i)->GetTacticalSituation();

      float mateTacticalRating = mateSit.forwardSpaceRating * forwardSpaceWeight +
                                 mateSit.spaceRating * spaceWeight +
                                 mateSit.forwardRating * forwardWeight;

      mateTacticalRating /= totalWeight1;
      if (mates.at(i)->GetFormationEntry().role == e_PlayerRole_GK) mateTacticalRating *= 0.6f; // don't like playing back to goalie

      MateRating mateRating;
      mateRating.player = mates.at(i);
      mateRating.tacticalRating = mateTacticalRating;

      if (mateTacticalRating > tacticalRating + tacticalImprovementThreshold) {

        float tacticalDiffRating = mateRating.tacticalRating - tacticalRating;

        mateRating.tacticalDiffRating = tacticalDiffRating;
        float passingOddsShort = _GetPassingOdds(mates.at(i), e_FunctionType_ShortPass, opponentPlayerImages);
        float passingOddsLong  = _GetPassingOdds(mates.at(i), e_FunctionType_LongPass,  opponentPlayerImages);
        float passingOddsHigh  = _GetPassingOdds(mates.at(i), e_FunctionType_HighPass,  opponentPlayerImages);
        // Favor through balls into open forward space when a teammate is ahead with room to run.
        if (mateAttX > carrierAttX + 4.0f && mateSit.forwardSpaceRating > 0.65f) {
          passingOddsLong = std::min(1.0f, passingOddsLong + 0.12f);
        }
        if (passingOddsShort >= passingOddsLong && passingOddsShort >= passingOddsHigh) {
          mateRating.passRating = passingOddsShort;
          mateRating.passType = e_FunctionType_ShortPass;
        } else if (passingOddsLong >= passingOddsHigh) {
          mateRating.passRating = passingOddsLong;
          mateRating.passType = e_FunctionType_LongPass;
        } else {
          mateRating.passRating = passingOddsHigh;
          mateRating.passType = e_FunctionType_HighPass;
        }

        float totalRating = mateRating.tacticalDiffRating * tacticalDiffWeight +
                            mateRating.passRating * passWeight -
                            oneTouchIsHard;

        totalRating /= totalWeight2;

        if (totalRating > bestTotalRating && totalRating > passThreshold && mateRating.passRating > passMinimum) {
          bestTotalRating = totalRating;
          bestMateRating = mateRating;
          bestMateSit = mateSit;
        }
      }

    } // !self
  }
  } // !IsSoloArenaDefenderDuel

  // 3. Attacking flank cross when on the wing near the box with an onside attacker ready in the box.
  if (!queuedPrimeShot && allowNormalPass && !match->IsSoloArenaDefenderDuel() &&
      carrierAttX > 28.0f && AI_IsFlankCrossContext(CastPlayer(), Vector3(attackDirX, 0.0f, 0.0f))) {
    Player *boxTarget = 0;
    float bestBoxScore = -1.0f;
    for (unsigned int i = 0; i < mates.size(); i++) {
      Player *m = mates.at(i);
      if (m == CastPlayer() || m->GetFormationEntry().role == e_PlayerRole_GK) continue;
      const Vector3 mp = m->GetPosition().Get2D();
      const float mAttX = mp.coords[0] * attackDirX;
      if (mAttX < 33.0f || fabs(mp.coords[1]) > 17.0f) continue;
      if (mAttX > ballAttX + 0.1f && mAttX > offsideLineX * attackDirX + 0.15f) continue;
      const float score = m->GetTacticalSituation().spaceRating + (mAttX - 33.0f) * 0.04f;
      if (score > bestBoxScore) {
        bestBoxScore = score;
        boxTarget = m;
      }
    }
    if (boxTarget && (carrierAttX > 37.0f || underPressure || bestBoxScore > 0.75f)) {
      const float flankSign = (carrierPos.coords[1] >= 0.0f) ? 1.0f : -1.0f;
      const float targetLatFromFlank = (5.0f - boxTarget->GetPosition().coords[1] * flankSign) / 11.5f;
      const float crossCharge = clamp(targetLatFromFlank, 0.15f, 0.90f);
      PlayerCommand crossCmd;
      crossCmd.desiredFunctionType = e_FunctionType_HighPass;
      crossCmd.useDesiredMovement = false;
      crossCmd.useDesiredLookAt = false;
      crossCmd.touchInfo.isFlankCross = true;
      crossCmd.touchInfo.inputDirection = Vector3(attackDirX, -flankSign * 0.5f, 0.0f).GetNormalized();
      crossCmd.touchInfo.inputPower = crossCharge;
      crossCmd.touchInfo.autoDirectionBias = 1.0f;
      crossCmd.touchInfo.autoPowerBias = 1.0f;
      AI_GetFlankCross(CastPlayer(), crossCmd.touchInfo.inputDirection, crossCharge,
                       crossCmd.touchInfo.desiredDirection, crossCmd.touchInfo.desiredPower,
                       crossCmd.touchInfo.targetPlayer);
      commandQueue.push_back(crossCmd);
    }
  }

  // panic
  float mindSet = roleMindSet;
  if (!match->IsSoloArenaDefenderDuel() && mindSet < 0.25f) {
    float panicProneness = 1.0f - mindSet * 2.0f;
    float goalCloseness = 1.0f - NormalizedClamp((CastPlayer()->GetPosition() - Vector3(pitchHalfW * CastPlayer()->GetTeam()->GetSide(), 0, 0)).GetLength(), 2.0f, 16.0f);//8.0f, 32.0f);
    if (CastPlayer()->GetDynamicFormationEntry().role != e_PlayerRole_GK) {
      if ((bestMateRating.player == 0 || bestMateRating.passRating < panicProneness * goalCloseness) && possessionAmount < 0.9f + panicProneness * goalCloseness * 0.8f) {
        _AddPanicPass(commandQueue);
        if (Verbose()) printf("panic! %f, %f, %f\n", possessionAmount, panicProneness, goalCloseness);
      }
    } else { // keeper
      if (possessionAmount < 3.0f) {
        _AddPanicPass(commandQueue);
      }
    }
  }

  if (bestMateRating.player != 0 && allowNormalPass) {
    _AddPass(commandQueue, bestMateRating.player, bestMateRating.passType);
  }

  // Fallback shot (outside-the-box strike when no better pass won the queue).
  if (hasPendingShot && !queuedPrimeShot) {
    commandQueue.push_back(pendingShotCommand);
  }
}

void ElizaController::_AddPass(std::vector<PlayerCommand> &commandQueue, Player *target, e_FunctionType passType) {
  PlayerCommand command;
  command.desiredFunctionType = passType;
  command.useDesiredMovement = false;
  command.useDesiredLookAt = false;
  command.touchInfo.targetPlayer = 0;
  command.touchInfo.forcedTargetPlayer = target;
  command.touchInfo.inputDirection = Vector3(0);
  command.touchInfo.inputPower = 0;
  command.touchInfo.autoDirectionBias = 1.0f;
  command.touchInfo.autoPowerBias = 1.0f;
  AI_GetPass(CastPlayer(), passType, command.touchInfo.inputDirection, command.touchInfo.inputPower, command.touchInfo.autoDirectionBias, command.touchInfo.autoPowerBias, command.touchInfo.desiredDirection, command.touchInfo.desiredPower, command.touchInfo.targetPlayer, command.touchInfo.forcedTargetPlayer);
  commandQueue.push_back(command);
}

void ElizaController::_AddPanicPass(std::vector<PlayerCommand> &commandQueue) {

  int yside = signSide(player->GetDirectionVec().coords[1]); // > 0 ? 1 : -1;
  Vector3 sensibleAwayDir = ((player->GetDirectionVec() * Vector3(0.8f, 1.0f, 0.0f)).GetNormalized() + Vector3(-team->GetSide() * 0.7f, yside * 0.5f, 0)).GetNormalized(0) + Vector3(0, 0, 0.3f);
  sensibleAwayDir.Normalize(player->GetDirectionVec());

  PlayerCommand command;
  command.useDesiredMovement = false;
  command.useDesiredLookAt = false;

  command.touchInfo.inputDirection = sensibleAwayDir;
  command.touchInfo.desiredDirection = sensibleAwayDir;
  command.touchInfo.autoDirectionBias = 0.0f;
  command.touchInfo.autoPowerBias = 0.0f;

  command.desiredFunctionType = e_FunctionType_HighPass;
  command.touchInfo.inputPower = 0.7f;
  command.touchInfo.desiredPower = 0.7f;
  commandQueue.push_back(command);

  command.desiredFunctionType = e_FunctionType_Shot;
  command.touchInfo.inputPower = 0.6f;
  command.touchInfo.desiredPower = 0.6f;
  commandQueue.push_back(command);

  command.desiredFunctionType = e_FunctionType_LongPass;
  command.touchInfo.inputPower = 0.8f;
  command.touchInfo.desiredPower = 0.8f;
  commandQueue.push_back(command);
}

float ElizaController::_GetPassingOdds(Player *targetPlayer, e_FunctionType passType, const std::vector<PlayerImage> &opponentPlayerImages, float ballVelocityMultiplier) {

  float initialTargetDistance = (targetPlayer->GetPosition() - player->GetPosition()).GetLength();
  if (passType == e_FunctionType_HighPass && initialTargetDistance < 10.0f) return 0.0f;
  float estimatedTime_sec = 0.7f + initialTargetDistance * 0.03f;

  Vector3 target = targetPlayer->GetPosition() + targetPlayer->GetMovement() * clamp(estimatedTime_sec, 0.0f, 0.5f); // time needed to brake
  if (passType == e_FunctionType_LongPass) target += Vector3(-team->GetSide() * initialTargetDistance * 0.2f, 0, 0);

  return _GetPassingOdds(target, passType, opponentPlayerImages, ballVelocityMultiplier);
}

float ElizaController::_GetPassingOdds(const Vector3 &target, e_FunctionType passType, const std::vector<PlayerImage> &opponentPlayerImages, float ballVelocityMultiplier) {

  const float secondScale = 1.0f; // how many seconds of range to measure danger in
  const float safetyMargin = (passType == e_FunctionType_Shot) ? 0.35f : 0.28f;
  const float passSpeed = (passType == e_FunctionType_LongPass) ? 24.0f
                        : (passType == e_FunctionType_HighPass) ? 17.5f
                        : (passType == e_FunctionType_Shot)     ? 24.0f
                                                                : 20.0f;

  Vector3 origin = player->GetPosition() + player->GetMovement() * 0.12f;

  // draw imaginary line between this and target player
  Line line(origin, target);

  float danger = 0.0f;
  for (unsigned int opp = 0; opp < opponentPlayerImages.size(); opp++) {
    Vector3 oppPos = opponentPlayerImages.at(opp).position + opponentPlayerImages.at(opp).movement * 0.18f;
    float u; // % of line opp is closest to (0 .. 1)
    float oppDistance = line.GetDistanceToPoint(oppPos, u);

    if (u >= 0.0f && u <= 1.15f) {
      // A defender right beside/behind the passer's launch point cannot intercept a clean pass away from them.
      if (passType != e_FunctionType_Shot && u < 0.04f && oppDistance > 1.5f) {
        continue;
      }
      if ((passType == e_FunctionType_HighPass && (u < 0.18f || u > 0.68f)) ||
           passType != e_FunctionType_HighPass) {
        float clampedU = clamp(u, 0.0f, 1.0f);
        Vector3 intersect = origin * (1.0f - clampedU) + target * clampedU;

        float oppToIntersect_sec = (oppDistance + 0.9f) / sprintVelocity;

        float distToIntersect = (intersect - origin).GetLength();
        float penaltyTime = (passType == e_FunctionType_HighPass && u > 0.5f) ? 1.4f : 0.0f;
        float ballToIntersect_sec = 0.28f + distToIntersect / passSpeed + penaltyTime;
        ballToIntersect_sec *= 1.0f / ballVelocityMultiplier;

        danger += clamp(ballToIntersect_sec - oppToIntersect_sec + safetyMargin, 0.0f, secondScale);
      }
    }
  }

  if (passType == e_FunctionType_HighPass) danger += 0.22f; // slight preference for crisp ground passing

  danger = NormalizedClamp(danger, 0.0f, secondScale);
  float odds = 1.0f - danger;

  return odds;
}

void ElizaController::_AddCelebration(std::vector<PlayerCommand> &commandQueue) {

  signed int xSide = (match->GetBall()->Predict(0).Get2D().coords[0] > 0) ? 1 : -1;
  signed int ySide = team->GetSide();
  if (team->GetLastTouchPlayer()) ySide = (team->GetLastTouchPlayer()->GetPosition().coords[1] > 0) ? 1 : -1;
  Vector3 celebrationPosition = Vector3(pitchHalfW * xSide, pitchHalfH * ySide, 0);

  Vector3 desiredDirection = (celebrationPosition - player->GetPosition()).GetNormalized();
  float desiredVelocityFloat = ClampVelocity((celebrationPosition - player->GetPosition()).GetLength() / 4.0f);
  Vector3 desiredLookAt = player->GetPosition() + player->GetDirectionVec() * 1000;

  int celebrationType = 1;
  if (match->GetLastGoalTeamID() != team->GetID()) {
    celebrationType = 2;
    desiredVelocityFloat = idleVelocity;
  } else {
    celebrationType = 1;
  }

  int madeGoal = 1;
  if (celebrationType == 1) {
    if (team->GetLastTouchPlayer() == player) {
      madeGoal = 2;
      desiredVelocityFloat = sprintVelocity;
    } else {
      madeGoal = 1;
      if (team->GetLastTouchPlayer() != 0) {
        if ((team->GetLastTouchPlayer()->GetPosition() - player->GetPosition()).GetLength() < 20) {
          celebrationPosition = team->GetLastTouchPlayer()->GetPosition();
          desiredDirection = ((team->GetLastTouchPlayer()->GetPosition() * 0.5 + celebrationPosition * 0.5) - player->GetPosition()).GetNormalized();
          desiredVelocityFloat = ClampVelocity((team->GetLastTouchPlayer()->GetPosition() - player->GetPosition()).GetLength() / 2.0);
        } else {
          desiredVelocityFloat = idleVelocity;
        }
        desiredLookAt = player->GetPosition() + team->GetLastTouchPlayer()->GetDirectionVec() * 100;
      }
    }
  }


  // celebration

  bool celebrationWindow;
  if (match->IsShootoutActive()) {
    // The series has no kickoff buffer to anchor the window on: celebrate the first 4 seconds of
    // the 5-second decisive hold.
    celebrationWindow = match->IsShootoutCelebrating() &&
        (match->GetActualTime_ms() - match->GetShootoutCelebrationStart_ms() < 4000);
  } else {
    celebrationWindow = match->GetActualTime_ms() - match->GetReferee()->GetBuffer().stopTime > 2000 &&
                        match->GetActualTime_ms() - match->GetReferee()->GetBuffer().stopTime < 4000;
  }

  if (celebrationWindow) {
    PlayerCommand command;
    command.desiredFunctionType = e_FunctionType_Special;
    command.useSpecialVar1 = true;
    command.specialVar1 = celebrationType;
    command.useSpecialVar2 = true;
    command.specialVar2 = madeGoal;
    command.useDesiredMovement = false;
    command.useDesiredLookAt = false;
    commandQueue.push_back(command);
  }


  // movement

  {
    PlayerCommand command;
    command.desiredFunctionType = e_FunctionType_Movement;
    command.useDesiredMovement = true;
    command.desiredDirection = desiredDirection;
    command.desiredVelocityFloat = desiredVelocityFloat;
    command.useDesiredLookAt = true;
    command.desiredLookAt = desiredLookAt;
    commandQueue.push_back(command);
  }

}
