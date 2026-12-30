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

#include "humanoid_utils.hpp"
#include <cmath>
#include <limits>

#include "../../../main.hpp"

#include "../../match.hpp"
#include "../../setpiece/setpiecelogic.hpp"

#include "humanoid.hpp"

#include "animcollection.hpp"
#include "utils/animationextensions/footballanimationextension.hpp"
#include "../../AIsupport/AIfunctions.hpp"
#include "../playerbase.hpp"

e_TouchType GetTouchTypeForBodyPart(const std::string &bodypartname) {
  if (bodypartname.find("foot") != std::string::npos ||
      bodypartname.find("lowerleg") != std::string::npos)
    return e_TouchType_Intentional_Kicked;
  else
    return e_TouchType_Intentional_Nonkicked;
}

unsigned int CalculateTimeNeededToChangeMovement_ms(const Vector3 &currentMovement, const Vector3 &desiredMovement) {

  // this function is quick 'n dirty, just how i like it
  // just don't expect exact results

  int time_ms = NormalizedClamp((desiredMovement - currentMovement).GetLength(), idleVelocity, sprintVelocity * 2.0f) * 1000;

  float currentVeloFactor = 1.0f - NormalizedClamp(currentMovement.GetLength(), idleVelocity, sprintVelocity);
  time_ms *= 1.0f + currentVeloFactor;

  return time_ms;
}

float CalculateBiasForFastCornering(const Vector3 &currentMovement, const Vector3 &desiredMovement, float veloPow, float bias) {

  radian angle = desiredMovement.GetNormalized(currentMovement).GetAngle2D(currentMovement);
  // wolfram alpha: sin(x - 0.5 * pi) * 0.5 + 0.5 | from x = 0.0 to pi
  float currentMovementBias = sin(fabs(angle) - 0.5f * pi) * 0.5f + 0.5f; // this one is better for anim selection, else 135 anim is never used (since 135 @ idle is worse than 90 @ dribble then - with this one, 90 @ idle will be preferred (which will allow 135 @ idle as well))
  //float currentMovementBias = sin(2.0f * fabs(angle) - 0.5f * pi) * 0.5f + 0.5f; // this one seems more correct puristically though.. hmm. maybe make a 135 anim that ends in dribble? or would that effectively disable the 180 @ idle?

  // effect is less pronounced at low velocities
  float velocityBias = pow(clamp(currentMovement.GetLength() / (sprintVelocity - 0.5f), 0.0f, 1.0f), veloPow);

  float totalBrakeBias = velocityBias * currentMovementBias * bias;

  return totalBrakeBias;
}

Vector3 CalculateMovementAtFrame(const std::vector<Vector3> &positions, unsigned int frameNum, unsigned int smoothFrames) {

/*
  // simple version for debugging purposes
  unsigned int adaptedFrameNum = std::min(std::max(frameNum, (unsigned int)1), (unsigned int)positions.size() - 1);
  return (positions.at(adaptedFrameNum) - positions.at(adaptedFrameNum - 1)).Get2D() * 100.0f;
*/

  assert(frameNum < positions.size());

  // special case: want the exit movement to be unsmoothed, for we don't want the wrong quantized velocity and such
  if (frameNum == positions.size() - 1) {
    return (positions.at(positions.size() - 1) - positions.at(positions.size() - 2)).Get2D() * 100.0f;
  }
  // special case: if we want the movement at frame 0, we can't get -1 to 0, we need to get 0 to 1 instead
  if (frameNum == 0) {
    return (positions.at(1) - positions.at(0)).Get2D() * 100.0f;
  }

  Vector3 totalMovement;
  unsigned int count = 0;
  for (int frame = (signed int)(frameNum - smoothFrames); frame <= (signed int)(frameNum + smoothFrames); frame++) {
    if (frame > 0 && frame < (signed int)positions.size()) { // was: frame > 1 (i think that was a bug)
      totalMovement += (positions.at(frame) - positions.at(frame - 1)).Get2D() * 100.0f;
      count++;
    }
  }
  if (count > 0) {
    totalMovement /= (float)count;
  }

  return totalMovement;
}

// offset where ball should usually be touched
Vector3 GetFrontOfFootOffsetRel(float velocity, radian bodyAngleRel, float height) {

  float fullDistanceFactor = 1.0f;
  float distance = 0.34f + velocity * defaultTouchOffset_ms * 0.001f * fullDistanceFactor; // must be > 0 (for upcoming dotproduct)

  Vector3 ffo = Vector3(0, -distance * 0.8f, 0);

  radian bodyAngle = bodyAngleRel;
  if (velocity < idleDribbleSwitch) bodyAngle = 0;
  Vector3 angled = Vector3(0, -distance * 0.2f, 0).GetRotated2D(bodyAngle);

  return (ffo + angled) * (1.0f - clamp((height - 0.11f) / 4.0f, 0.0f, 0.5f));
}

bool NeedDefendingMovement(int mySide, const Vector3 &position, const Vector3 &target) {
  // only move if absolutely necessary
  float howDeepIsTarget = std::max((target.coords[0] - position.coords[0]) * -mySide, 0.0f);
  float howWideIsTarget = fabs(target.coords[1] - position.coords[1]);
  howDeepIsTarget -= 0.5f; // some buffer to account for reaction time
  if (howWideIsTarget > howDeepIsTarget * 0.8f) {
    return true;
  } else {
    return false;
  }
}

float StretchSprintTo(const float &inputVelocity, float inputSpaceMaxVelocity, float targetMaxVelocity) {
  assert(targetMaxVelocity > walkSprintSwitch);

  if (inputVelocity < walkSprintSwitch) return inputVelocity;

  float howMuchSprintage = inputVelocity - walkSprintSwitch;

  float oldLength = inputSpaceMaxVelocity - walkSprintSwitch;
  float newLength = targetMaxVelocity - walkSprintSwitch;

  float toNewFactor = newLength / oldLength;

  float resultSprintage = howMuchSprintage * toNewFactor;

  return walkSprintSwitch + resultSprintage;
}

void GetDifficultyFactors(Match *match, Player *player, const Vector3 &positionOffset, float &distanceFactor, float &heightFactor, float &ballMovementFactor) {

  Ball *ball = match->GetBall();

  distanceFactor = 0.0f; // how far ball bounces off feet
  heightFactor = 0.0f; // how high ball bounces off feet
  ballMovementFactor = 0.0f; // how much of the current ball movement is maintained
  // being pushed is tough
  float positionOffsetPenalty = NormalizedClamp(positionOffset.GetLength(), 0.0f, 0.1f) * 2.0f; // was: 7.0f
  // fast balls are harder
  float ballBodyVeloPenalty =
      std::pow(NormalizedClamp(
                   (player->GetMovement() - ball->GetMovement()).GetLength(),
                   10.0f, 50.0f),
               1.5f) *
      5.0f;
  // balls farther away from body are harder
  float fartherAwayPenalty =
      std::pow(NormalizedClamp(
                   ((player->GetPosition() + player->GetDirectionVec() * 0.2f) -
                    ball->Predict(0).Get2D())
                       .GetLength(),
                   0.7f, 1.3f),
               2.0f) *
      2.0f;

  if (Verbose()) printf("distanceFactor: positionoffset: %f, ballbodyvelodiff: %f, fartheraway: %f, ", positionOffsetPenalty, ballBodyVeloPenalty, fartherAwayPenalty);
  distanceFactor += positionOffsetPenalty * 2.0f;
  distanceFactor += ballBodyVeloPenalty;
  distanceFactor += fartherAwayPenalty * 4.0f;

  heightFactor += positionOffsetPenalty * 0.5f;
  heightFactor += ballBodyVeloPenalty * 2.0f;
  heightFactor += fartherAwayPenalty;

  // make intercepting passes harder
  if (match->GetLastTouchTeamID() != player->GetTeam()->GetID()) {
    Player *lastTouchPlayer = match->GetTeam(abs(player->GetTeam()->GetID() - 1))->GetLastTouchPlayer();
    if (lastTouchPlayer) {
      float lastTouchBiasPenalty =
          std::pow(lastTouchPlayer->GetLastTouchBias(
                       1000 - player->GetStat("physical_reaction") * 500),
                   0.6f) *
          5.0f;
      if (Verbose()) printf("lastTouchBiasPenalty: %f, ", lastTouchBiasPenalty);
      distanceFactor += lastTouchBiasPenalty;
      heightFactor += lastTouchBiasPenalty;
      ballMovementFactor += lastTouchBiasPenalty * 0.1f;
    }
  }
  ballMovementFactor = clamp(ballMovementFactor, 0.0f, 0.9f);

  float skillPenaltyMultiplier = (1.0f - player->GetStat("technical_ballcontrol") * 0.5f) * random(0.5f, 1.0f);
  distanceFactor *= skillPenaltyMultiplier;
  heightFactor *= skillPenaltyMultiplier;
  ballMovementFactor *= skillPenaltyMultiplier;
  distanceFactor = clamp(distanceFactor, 0.0f, 1.0f);
  heightFactor = clamp(heightFactor, 0.0f, 1.0f);
  ballMovementFactor = clamp(ballMovementFactor, 0.0f, 1.0f);
  if (Verbose()) printf("skill multiplier: %f.. makes for result: distancefactor: %f; heightfactor: %f; ballmovementfactor: %f\n", skillPenaltyMultiplier, distanceFactor, heightFactor, ballMovementFactor);
}

Vector3 GetBallControlVector(Ball *ball, Player *player, const Vector3 &nextStartPos, radian nextStartAngle, radian nextBodyAngle, const Vector3 &outgoingMovement, const Anim *currentAnim, int frameNum, const SpatialState &spatialState, const Vector3 &positionOffset, radian &xRot, radian &yRot, float ffoOffset, bool isTrap) {

  // part of the resulting direction is physics, the other part is anim/controller. so originatingBias is only applied on the (1.0 - physicsBias) part of the result
  float physicsBias = 0.7f;
  if (Verbose()) printf("ballctrl: ");
  if (!player->HasPossession()) {
    if (Verbose()) printf("noposs");
    physicsBias = 0.9f;
  }

  if (Verbose()) printf("\n");
  if (FloatToEnumVelocity(currentAnim->anim->GetOutgoingVelocity()) == e_Velocity_Idle) physicsBias = 1.0f;

  float explosivenessFactor = 0.6f;
  float maximumOverdrive_mps = 1.0f * explosivenessFactor;
  if (currentAnim->originatingCommand.desiredVelocityFloat < dribbleWalkSwitch) maximumOverdrive_mps = 0.0f;
  if (currentAnim->originatingCommand.desiredVelocityFloat > walkSprintSwitch) maximumOverdrive_mps = 2.0f * explosivenessFactor;
  float dotFactor1 = spatialState.directionVec.GetDotProduct(currentAnim->originatingCommand.desiredDirection) * 0.5f + 0.5f; // inv deviation from the current direction
  float dotFactor2 = Vector3(0, -1, 0).GetRotated2D(nextStartAngle).GetDotProduct(currentAnim->originatingCommand.desiredDirection) * 0.5f + 0.5f; // inv deviation from the direction we wanted
  float dotFactor = std::min(dotFactor1, dotFactor2);
  maximumOverdrive_mps *= dotFactor;

  if (FloatToEnumVelocity(currentAnim->anim->GetOutgoingVelocity()) == e_Velocity_Idle) maximumOverdrive_mps = 0.0f;

  float originatingBias = 0.7f;

  // using just controller velo
  Vector3 desiredMovement = currentAnim->originatingCommand.desiredDirection * (currentAnim->originatingCommand.desiredVelocityFloat * originatingBias + player->GetController()->GetFloatVelocity() * (1.0f - originatingBias));

  // range velocity, pes6 style
  //desiredMovement = desiredMovement.GetNormalized(0) * RangeVelocity(desiredMovement.GetLength());

  // hold velo to max player velo - else slow players will kick the ball too far away, which is sad
  if (desiredMovement.GetLength() > walkSprintSwitch) desiredMovement = desiredMovement.GetNormalized(0) * StretchSprintTo(desiredMovement.GetLength(), sprintVelocity, player->GetMaxVelocity());

  // don't want to go below physics velo, else we will run over ball and stuff like that
  // don't want to go over physics velo too much either, else ball will be so far away!
  float velocity = clamp(desiredMovement.GetLength(), outgoingMovement.GetLength(), outgoingMovement.GetLength() + maximumOverdrive_mps);
  desiredMovement = desiredMovement.GetNormalized(Vector3(0, -1, 0).GetRotated2D(nextStartAngle)) * velocity;
  Vector3 physicsMovement = Vector3(0, -1, 0).GetRotated2D(nextStartAngle) * velocity;

  float desiredVelocity = desiredMovement.GetLength();
  float physicsVelocity = physicsMovement.GetLength();

  Vector3 FFOsrc = GetFrontOfFootOffsetRel(physicsVelocity, nextBodyAngle - spatialState.angle, ball->Predict(0).coords[2]);
  float annoyanceVeloFactor = curve(NormalizedClamp(currentAnim->anim->GetOutgoingVelocity(), idleVelocity, sprintVelocity), 0.7f); // do not apply effect to low velo's; makes it too chaotic
  float opponentAnnoyanceFactor = (1.0f - NormalizedClamp(player->GetClosestOpponentDistance(), 0.5f, 1.5f)) * (1.0f - (player->GetStat("mental_calmness") * 0.5f + player->GetStat("physical_balance") * 0.3f)) * annoyanceVeloFactor;
  Vector3 FFO = Vector3(0, -1, 0).GetRotated2D(nextBodyAngle) * (FFOsrc.GetLength() + ffoOffset + opponentAnnoyanceFactor * 3.0f); // positionOffset is already in ffoOffset (though only for trap atm)
  float heightFFOOffset = NormalizedClamp(ball->Predict(0).coords[2], 0.5f, 1.0f) * 0.5f; // bounce high balls off body - else they keep colliding inside body and stuff like that
  FFO += FFOsrc * heightFFOOffset * 0.5f +
         player->GetBodyDirectionVec() * heightFFOOffset * 0.5f;

  Vector3 desiredPlannedBallPos = nextStartPos;
  Vector3 physicsPlannedBallPos = nextStartPos;

  // we actually want the ball to be further away than our next position - after all, we want to hit it again a few steps later
  float desiredDelayTime =
      std::pow(NormalizedClamp(desiredVelocity, 0.0f, sprintVelocity), 2.0f) *
          0.60f +
      0.25f;  // how many seconds later do we want to be able to hit it again?
              // (remember: this is minus ffo time and current anim time)
  float physicsDelayTime =
      std::pow(NormalizedClamp(physicsVelocity, 0.0f, sprintVelocity), 2.0f) *
          0.60f +
      0.25f;  // how many seconds later do we want to be able to hit it again?
              // (remember: this is minus ffo time and current anim time)
  // printf("PHYSICS VELO: %f (desiredDelayTime: %f, physicsDelayTime: %f)\n",
  // physicsVelocity, desiredDelayTime, physicsDelayTime);
  desiredPlannedBallPos += desiredMovement * desiredDelayTime + FFO;
  physicsPlannedBallPos += physicsMovement * physicsDelayTime + FFO;

  /*
  if (player->GetDebug()) {
     SetGreenDebugPilon(nextStartPos);
     SetRedDebugPilon(nextStartPos + FFO);
     //SetGreenDebugPilon(desiredPlannedBallPos);
     SetYellowDebugPilon(physicsPlannedBallPos);
  }*/

  Vector3 plannedBallPos = physicsPlannedBallPos * physicsBias + desiredPlannedBallPos * (1.0f - physicsBias);
  Vector3 toPlannedBall = plannedBallPos - ball->Predict(0).Get2D();

  float timeToGo = ((currentAnim->anim->GetEffectiveFrameCount() - frameNum) * 10) * 0.001f;
  timeToGo += physicsDelayTime * physicsBias + desiredDelayTime * (1.0f - physicsBias);
  timeToGo += defaultTouchOffset_ms * 0.001f;//0.08f; // time into next anim where we want to hit the ball

  const Match::BallTouchDebugConfig &touchDbg = player->GetMatch()->GetBallTouchDebug();
  float veloBias = NormalizedClamp(velocity, walkVelocity, sprintVelocity - 0.8f); // this multiplier only applies to high velocities

  float divisor = timeToGo * (0.38f + 0.02f * player->GetStat("technical_dribble")); // higher == closer
  if (touchDbg.fixLowSpeedDribbleSpacing) {
    // Only apply the extra 1.10x divisor drag where high-speed powerMultiplier compensates for it.
    divisor *= 1.1f * (1.0f + 0.10f * veloBias);
  } else {
    divisor *= 1.1f * 1.10f; // rescaled for balanced grass rolling friction (0.013 / 1.65)
  }

  // to get the ball to the planned position in timeToGo seconds, we need to do some pow() magic, since the ball also slows down faster at higher ball velos
  float power = std::pow((toPlannedBall.GetLength() / divisor), 0.7f);
  Vector3 direction = toPlannedBall.GetNormalized(Vector3(0, -1, 0).GetRotated2D(nextBodyAngle));

  // SetYellowDebugPilon(nextStartPos);
  // SetGreenDebugPilon(nextStartPos + FFO);

  //if (player->GetDebug()) printf("power: %f\n", power);
  float height = clamp(0.05f + 0.6f * std::pow(power / 10.0f, 1.6f), 0.0f,
                       0.8f);  // subtle realistic turf skim when dribbling

  //if (player->GetDebug()) printf("tech ballctrl: %f\n", player->GetStat("technical_ballcontrol"));
  float powerMultiplier = 1.16f - (player->GetStat("technical_ballcontrol") * 0.03f);
  powerMultiplier = 1.0f * (1.0f - veloBias) + powerMultiplier * veloBias;

  // Step 5a/5b: live-tunable walk tap impulse (skipping Close Dribble) & sprint push.
  // Scoped strictly to dribbling (!isTrap) so receiving passes/crosses/GK throws stays cushioned.
  if (!isTrap) {
    if (touchDbg.walkDribblePowerScale != 1.0f &&
        currentAnim->originatingCommand.desiredVelocityFloat >= dribbleWalkSwitch &&
        outgoingMovement.GetLength() > 0.5f) {
      const float walkBias = 1.0f - veloBias;
      powerMultiplier *= 1.0f + (touchDbg.walkDribblePowerScale - 1.0f) * walkBias;
    }
    if (touchDbg.sprintDribblePowerScale != 1.0f && veloBias > 0.0f) {
      powerMultiplier *= 1.0f + (touchDbg.sprintDribblePowerScale - 1.0f) * veloBias;
    }
  }

  if (!isTrap && (touchDbg.fixTurnBallRollout || touchDbg.fixLowSpeedDribbleSpacing)) {
    const Vector3 outDir = Vector3(0, -1, 0).GetRotated2D(nextBodyAngle);
    const Vector3 ballPos2D = ball->Predict(0).Get2D();
    const float remTime = std::max(0.12f, (currentAnim->anim->GetEffectiveFrameCount() - frameNum) * 0.01f);
    const float turnDot = spatialState.directionVec.GetDotProduct(outDir);
    const float ballAheadNow = (ballPos2D - spatialState.position).GetDotProduct(outDir);
    const bool isTurn = (turnDot < 0.7f) || (ballAheadNow < 0.10f);
    const bool applyTurn = touchDbg.fixTurnBallRollout && isTurn;
    const bool applyWalkLead = touchDbg.fixLowSpeedDribbleSpacing && !isTurn &&
                               (outgoingMovement.GetLength() > 0.5f) && (velocity < walkVelocity + 0.5f);
    if (applyTurn || applyWalkLead) {
      const float desiredLead = applyTurn ? 0.36f : 0.38f;
      const Vector3 targetEnd = nextStartPos + outDir * desiredLead;
      const Vector3 toEnd = targetEnd - ballPos2D;
      if (toEnd.GetDotProduct(outDir) > 0.05f) {
        // Account for rolling friction (~1.8 m/s^2 effective) + 1-tick launch latency over remTime.
        const float effTime = std::max(0.10f, remTime - 0.01f);
        const float minLaunchSpeed = std::min(7.2f, toEnd.GetLength() / effTime + 0.5f * 2.1f * effTime);
        if (power * powerMultiplier < minLaunchSpeed) {
          power = minLaunchSpeed / std::max(0.5f, powerMultiplier);
          if (applyTurn) {
            direction = toEnd.GetNormalized(outDir);
          }
        }
      }
    }
  }

  Vector3 touchVec = direction * power * powerMultiplier + Vector3(0, 0, height);
/*
  if (player->GetDebug()) {
    SetRedDebugPilon(ball->Predict(0).Get2D());
    SetGreenDebugPilon(plannedBallPos);
  }
*/

  float backspinFactor = 30.0f;
  float velo = touchVec.GetLength();
  float veloFactor =
      std::pow(NormalizedClamp(touchVec.GetLength(), 0.0f, 10.0f),
               0.7f);  // extra around walk velocity
  xRot = (FFO.GetNormalized(0) * 0.6f + touchVec.GetNormalized(0) * 0.4f).GetNormalized(0).coords[1] * ((2 * pi * velo) - (backspinFactor * veloFactor));
  yRot = (FFO.GetNormalized(0) * 0.6f + touchVec.GetNormalized(0) * 0.4f).GetNormalized(0).coords[0] * ((2 * pi * velo) - (backspinFactor * veloFactor));

  //if (player->GetDebug()) printf("x: %f, y: %f\n", xRot, yRot);

  return touchVec;
}

Vector3 GetTrapVector(Match *match, Player *player, const Vector3 &nextStartPos, radian nextStartAngle, radian nextBodyAngle, const Vector3 &outgoingMovement, const Anim *currentAnim, int frameNum, const SpatialState &spatialState, const Vector3 &positionOffset, radian &xRot, radian &yRot) {

  Ball *ball = match->GetBall();

  float distanceFactor = 0.0f; // how far ball bounces off feet
  float heightFactor = 0.0f; // how high ball bounces off feet
  float ballMovementFactor = 0.0f; // how much of the current ball movement is maintained
  GetDifficultyFactors(match, player, positionOffset, distanceFactor, heightFactor, ballMovementFactor);

  // base vector to start with (isTrap = true keeps reception soft, skipping dribble push/turn rollout boosts)
  Vector3 ballControl = GetBallControlVector(ball, player, nextStartPos, nextStartAngle, nextBodyAngle, outgoingMovement, currentAnim, frameNum, spatialState, positionOffset, xRot, yRot, distanceFactor, true);

  ballControl.coords[2] += ball->GetMovement().coords[2] * heightFactor * 1.0f +
                           heightFactor * 4.0f;

  return ballControl * (1.0f - ballMovementFactor) +
         ball->GetMovement() * ballMovementFactor;

}

Vector3 GetShotVector(Match *match, Player *player, const Vector3 &nextStartPos, radian nextStartAngle, radian nextBodyAngle, const Vector3 &outgoingMovement, const Anim *currentAnim, int frameNum, const SpatialState &spatialState, const Vector3 &positionOffset, radian &xRot, radian &yRot, radian &zRot, float autoDirectionBias) {

  Ball *ball = match->GetBall();

  const std::vector<Vector3> &origPositionCache = match->GetAnimPositionCache(currentAnim->anim);
  Vector3 touchMovement = CalculateMovementAtFrame(origPositionCache, currentAnim->frameNum).GetRotated2D(spatialState.angle); // spatialState.movement isn't reliable because of smuggles and such
  //SetRedDebugPilon(player->GetPosition() + touchMovement);
  Vector3 touchDirection = touchMovement.GetNormalized(spatialState.directionVec);
  float touchVelocity = touchMovement.GetLength();
  if (FloatToEnumVelocity(touchVelocity) == e_Velocity_Idle) touchDirection = spatialState.directionVec;
  //SetBlueDebugPilon(player->GetPosition() + touchDirection * 8.0f);

  float expressionModifierFactor = NormalizedClamp(currentAnim->originatingCommand.desiredVelocityFloat, idleVelocity, sprintVelocity);

  // previous: float directionFactor = touchDirection.GetDotProduct(currentAnim->originatingCommand.touchInfo.desiredDirection) * 0.5f + 0.5f;
  // ideal angle is ~36 degrees == 0.2 * pi
  radian idealAngle = 0.2f * pi;
  radian angle1 = fabs(touchDirection.GetAngle2D(currentAnim->originatingCommand.touchInfo.desiredDirection.GetRotated2D(-idealAngle)));
  radian angle2 = fabs(touchDirection.GetAngle2D(currentAnim->originatingCommand.touchInfo.desiredDirection.GetRotated2D( idealAngle)));
  radian angle = std::min(angle1, angle2);
  float directionFactor = clamp(angle / pi, 0.0f, 1.0f);
  directionFactor = curve(1.0f - directionFactor, 0.8f);
  //printf("directionfactor: %f\n", directionFactor);


  // calculate power with FIFA-realistic dynamic range, real body-turn penalty, and
  // pose/header caps that are never bypassed by groundShot.

  Vector3 from = ball->Predict(0);
  Vector3 desiredDirection2D = currentAnim->originatingCommand.touchInfo.desiredDirection.Get2D();
  Vector3 desiredDir2DNorm = desiredDirection2D.GetNormalized(touchDirection.Get2D());
  float charge = clamp(currentAnim->originatingCommand.touchInfo.desiredPower, 0.0f, 1.0f);
  e_ShotType shotType = currentAnim->originatingCommand.touchInfo.shotType;
  bool useAimTarget = currentAnim->originatingCommand.touchInfo.useAimTarget;
  bool useSetPieceLaunch = currentAnim->originatingCommand.touchInfo.useSetPieceLaunch;

  std::string bodyPart = currentAnim->anim->GetVariable("touch_bodypart");
  bool isHeader = (bodyPart.find("neck") != std::string::npos) ||
                  (bodyPart.find("head") != std::string::npos) ||
                  (GetTouchTypeForBodyPart(bodyPart) == e_TouchType_Intentional_Nonkicked);

  float turnExcess = clamp((angle - idealAngle) / (0.8f * pi), 0.0f, 1.0f);
  float dirPenalty = 1.0f - (1.0f - 0.58f) * std::pow(turnExcess, 1.1f); // 0..36 deg = 1.0, 180 deg ~= 0.58
  float velFactor = 0.88f + 0.12f * NormalizedClamp(touchVelocity, 0.0f, 7.0f);
  float positionOffsetPowerFactor = 1.0f - NormalizedClamp(positionOffset.GetLength(), 0.0f, 0.1f);
  float posFactor = 0.78f + 0.22f * positionOffsetPowerFactor;

  float shotStat = player->GetStat("physical_shotpower");
  // Modern open-play shot tuning (active across both main match and Arena 1v1).
  const bool inArena = !useAimTarget && !useSetPieceLaunch && !isHeader;
  const bool arenaNormalShot = inArena && (shotType == e_ShotType_Normal);
  const bool arenaCurlShot = inArena && (shotType == e_ShotType_Curl);
  const bool arenaChipShot = inArena && (shotType == e_ShotType_Chip);
  const bool arenaPenaltyChip = useAimTarget && (shotType == e_ShotType_Chip);
  // Recover exact visible charge-bar fill (humancontroller stores desiredPower = pow(gauge, 0.6f)).
  const float visibleGauge = inArena ? std::pow(charge, 1.0f / 0.6f) : charge;
  const float arenaGauge = (arenaNormalShot || arenaChipShot) ? visibleGauge : charge;

  float baseMin = (shotType == e_ShotType_Curl) ? 23.0f : 20.0f;
  float baseMax = 30.0f + shotStat * 6.0f; // 30.0..36.0 m/s (~108..130 km/h clean strike)
  float rawPower = baseMin + (baseMax - baseMin) * std::pow(charge, 0.85f);
  if (arenaNormalShot) {
    // Crisp, heavy normal drives across the whole charge bar (no power drop after 20% bar):
    // tap (~0..18% bar) -> ~30-32 m/s daisy-cutter; 40-50% -> ~32-34.5 m/s laser; 75%+ -> ~35-37 m/s thunderbolt.
    float arenaBaseMin = 30.0f + shotStat * 2.5f;
    float arenaBaseMax = 35.0f + shotStat * 4.0f;
    rawPower = arenaBaseMin + (arenaBaseMax - arenaBaseMin) * std::pow(arenaGauge, 0.75f);
    baseMax = arenaBaseMax;
  }

  // a chip always arcs, so it is never treated as a driven ground shot; a penalty aims at the
  // reticle height regardless of charge; a set-piece shot carries its own velocity.
  bool groundShot = !useAimTarget && !useSetPieceLaunch && setpiecelogic::IsGroundShot(charge) && shotType != e_ShotType_Chip;
  bool lowCurlTap = !useAimTarget && !useSetPieceLaunch && !isHeader && (from.coords[2] <= 0.25f) && (shotType == e_ShotType_Curl) && (charge <= 0.42f);
  if (groundShot && !isHeader && shotType != e_ShotType_Curl && !arenaNormalShot) {
    // Crisp low-driven foot tap BEFORE dirPenalty and poseCap, so 180-deg turns & headers stay physically bounded.
    float drivenFloor = _default_Shot_GroundPower + shotStat * 3.5f;
    rawPower = std::max(rawPower, drivenFloor);
  } else if (lowCurlTap) {
    // Low grass-skimming curlers face turf friction all the way to goal; give them a crisp driven floor
    // (~26.5..29.5 m/s off the boot after Curl_SpeedFactor) so they zip into the bottom corner instead of crawling.
    float curlDrivenFloor = 29.0f + shotStat * 3.5f;
    rawPower = std::max(rawPower, curlDrivenFloor);
  }

  float animMaxPowerFactor = atof(currentAnim->anim->GetVariable("touch_maxpowerfactor").c_str());
  if (animMaxPowerFactor == 0.0f) animMaxPowerFactor = 1.0f;

  float poseCap = baseMax * (arenaNormalShot ? (0.45f + 0.55f * clamp(animMaxPowerFactor, 0.0f, 1.0f))
                                             : (0.35f + 0.65f * clamp(animMaxPowerFactor, 0.0f, 1.0f)));
  if (isHeader) {
    // Real headers: ~15-18 m/s standing, ~18-21 m/s diving (54-75 km/h)
    float headerMax = (18.0f + shotStat * 3.0f) * ((animMaxPowerFactor >= 0.28f) ? 1.0f : 0.86f);
    rawPower = headerMax * (0.80f + 0.20f * charge);
    poseCap = headerMax;
  }

  float effVelFactor = arenaNormalShot ? (0.92f + 0.08f * NormalizedClamp(touchVelocity, 0.0f, 7.0f)) : velFactor;
  float effPosFactor = arenaNormalShot ? (0.88f + 0.12f * positionOffsetPowerFactor) : posFactor;
  float power = std::min(rawPower * dirPenalty * effVelFactor * effPosFactor, poseCap);

  // Arena-only standing-still & turnaround shot penalties (both Normal & Curl):
  // 1) Standing still (touchVelocity ~ 0 m/s) has less leg momentum (~-22% speed).
  // 2) Turnaround / spin shots (> 55 deg from incoming body heading or clip authored balldirection,
  //    e.g. walk/180_turn.anim or idle/090.anim) lose both power (up to -34%) and accuracy/assist
  //    so 180-deg back-to-goal snapshots are never laser-guided cannonballs!
  float arenaSpinTurn = 0.0f;
  float arenaRawTurnAngle = 0.0f;
  if (arenaNormalShot || arenaCurlShot || arenaChipShot) {
    float strideRatio = NormalizedClamp(touchVelocity, 0.0f, 2.8f);
    // Chips rely on a quick instep scoop rather than a full run-up, so standstill penalty is milder (-10% vs -22%).
    float standingFloor = arenaChipShot ? 0.90f : 0.78f;
    float standingScale = standingFloor + (1.0f - standingFloor) * std::pow(strideRatio, 0.70f);
    power *= standingScale;

    Vector3 animBallDir = GetVectorFromString(currentAnim->anim->GetVariable("balldirection")).Get2D();
    float animTurnAngle = (animBallDir.GetLength() > 0.05f)
                              ? fabs(Vector3(0.0f, -1.0f, 0.0f).GetAngle2D(animBallDir.GetNormalized()))
                              : 0.0f;
    float incomingFacingAngle = fabs(spatialState.directionVec.Get2D().GetNormalized(desiredDir2DNorm).GetAngle2D(desiredDir2DNorm));
    float rawTurnAngle = std::max(animTurnAngle, incomingFacingAngle);
    arenaRawTurnAngle = rawTurnAngle;
    const float turnFreeRad = arenaNormalShot ? (65.0f * pi / 180.0f) : (55.0f * pi / 180.0f);
    arenaSpinTurn = clamp((rawTurnAngle - turnFreeRad) / (pi - turnFreeRad), 0.0f, 1.0f);
    if (arenaSpinTurn > 0.001f) {
      float spinDrop = arenaChipShot ? 0.25f : 0.34f;
      float spinPowerScale = 1.0f - spinDrop * std::pow(arenaSpinTurn, 0.90f);
      power *= spinPowerScale;
    }
  }

  // Directed momentum transfer from incoming ball (opposing head-on shots/volleys only; lateral crosses don't add 20%).
  float incomingToward = -ball->GetMovement().GetDotProduct(desiredDir2DNorm);
  float transferCoeff = isHeader ? 0.14f : 0.18f;
  if (incomingToward > 0.0f) {
    power += clamp(incomingToward * transferCoeff, 0.0f, isHeader ? 2.5f : 4.0f);
  }

  float playerMovBallMovPowerFactor = NormalizedClamp((touchMovement - ball->GetMovement()).GetLength(), 0.0f, 10.0f);

  if (Verbose()) printf("(power) RESULTING power: %f (stat: %f, header: %d)\n", power, shotStat, isHeader ? 1 : 0);


  // calculate difficulty, based on factors like desired power, player/ball movement, skill, positionoffset etcetera

  float playerDirDesiredDirEasinessFactor = std::pow(
      directionFactor, 0.8f);  // shooting sideways is still pretty easy to aim
  if (Verbose()) printf("(ease) playerDirDesiredDirEasinessFactor: %f\n", playerDirDesiredDirEasinessFactor);

  float playerVelocityEasinessFactor = 1.0f - NormalizedClamp(fabs(touchVelocity - dribbleVelocity), 0.0f, 4.0f); // dribble velo is optimum
  if (Verbose()) printf("(ease) playerVelocityEasinessFactor: %f\n", playerVelocityEasinessFactor);

  float positionOffsetEasinessFactor = 1.0f - NormalizedClamp(positionOffset.GetLength(), 0.0f, 0.1f);
  if (Verbose()) printf("(ease) positionOffsetEasinessFactor: %f\n", positionOffsetEasinessFactor);

  float playerMovBallMovEasinessFactor = 1.0f - playerMovBallMovPowerFactor * (0.5f - player->GetStat("technical_volley") * 0.3f);
  if (Verbose()) printf("(ease) playerMovBallMovEasinessFactor: %f\n", playerMovBallMovEasinessFactor);

  float powerEasinessFactor = 1.0f - NormalizedClamp(power, 20.0f, 38.0f);
  powerEasinessFactor = curve(powerEasinessFactor, 1.0f);
  if (Verbose()) printf("(ease) powerEasinessFactor: %f\n", powerEasinessFactor);

  float easinessFactor = 1.0f *
                         (0.4f + playerDirDesiredDirEasinessFactor * 0.6f) *
                         (0.7f + playerVelocityEasinessFactor * 0.3f) *
                         (0.3f + positionOffsetEasinessFactor * 0.7f) *
                         (0.6f + playerMovBallMovEasinessFactor * 0.4f) *
                         (0.6f + powerEasinessFactor * 0.4f);
  float difficultyFactor = clamp(1.0f - easinessFactor, 0.0f, 1.0f);

  if (Verbose()) printf("(ease) RESULTING difficultyFactor: %f\n", difficultyFactor);


  // best case result

  float aimHeight = currentAnim->originatingCommand.touchInfo.useAimHeight
                        ? currentAnim->originatingCommand.touchInfo.aimHeight
                        : setpiecelogic::CalculateAimHeight(charge);
  if (isHeader && !useAimTarget && !useSetPieceLaunch) {
    // Headers aim down toward corners/bottom half on a tap, rising smoothly with charge.
    aimHeight = 0.40f + (goalHeight + 0.5f - 0.40f) * charge;
  } else if (shotType == e_ShotType_Curl && !useAimTarget && !useSetPieceLaunch) {
    // Low tap (charge <= 0.42, i.e. ~0..120ms press) -> true grass-skimming bottom-corner curler (0.12..0.24m);
    // medium hold (~0.65) -> waist/mid (~1.0m); strong hold (~0.75) -> top corner.
    if (charge <= 0.42f) {
      aimHeight = 0.12f + 0.12f * (charge / 0.42f);
    } else {
      float u = clamp((charge - 0.42f) / 0.58f, 0.0f, 1.0f);
      aimHeight = 0.24f + 2.45f * std::pow(u, 1.35f);
    }
    // Arena-only over-charge ramp above 65% visible bar: 0..65% stays identical, ~80% clears the bar
    // (~2.6-2.7m), and 100% rockets sky-high into the stands (~5.4m).
    if (arenaCurlShot && visibleGauge > 0.65f) {
      float ov = clamp((visibleGauge - 0.65f) / 0.35f, 0.0f, 1.0f);
      aimHeight += 2.75f * std::pow(ov, 1.55f);
    }
  } else if (arenaNormalShot) {
    // Open-play normal shot height curve in visible gauge-bar space (0..100%):
    // 0..18% tap -> grass-skimming driven shot (0.12m); 40% -> low-mid (0.60m);
    // 55% -> waist laser (1.02m); 65% -> mid-high (1.36m); 73% -> upper corner (1.65m);
    // 78% -> top-90 under bar (~2.07m); over-charge above 73% clears bar cleanly at 85% (~2.92m).
    if (arenaGauge <= 0.18f) {
      aimHeight = 0.12f;
    } else {
      float u = clamp((arenaGauge - 0.18f) / 0.82f, 0.0f, 1.0f);
      aimHeight = 0.22f + 2.55f * std::pow(u, 1.45f);
      if (arenaGauge > 0.73f) {
        float ov = clamp((arenaGauge - 0.73f) / 0.27f, 0.0f, 1.0f);
        aimHeight += 2.60f * std::pow(ov, 1.45f);
      }
    }
  }
  float aimLateral = useAimTarget
                         ? currentAnim->originatingCommand.touchInfo.aimLateral
                         : setpiecelogic::CalculateAimLateral(from.coords[0], from.coords[1], desiredDirection2D.coords[0], desiredDirection2D.coords[1], player->GetTeam()->GetSide());
  if (shotType == e_ShotType_Curl && !useAimTarget && !useSetPieceLaunch && autoDirectionBias > 0.0f) {
    // Balanced finesse curl placement assist: requires deliberate stick aim to tuck into the
    // far top corner instead of auto-magnetizing every shot to 92% of the post.
    float innerPost = goalHalfWidth * 0.86f;
    float normLat = clamp(aimLateral / innerPost, -1.0f, 1.0f);
    float cornerPull = std::pow(fabs(normLat), 0.62f) * signSide(normLat);
    float assistedLat = cornerPull * innerPost;
    float curlAssist = clamp(autoDirectionBias + (1.0f - autoDirectionBias) * 0.35f, 0.0f, 1.0f);
    if (arenaSpinTurn > 0.001f) curlAssist *= (1.0f - 0.85f * arenaSpinTurn);
    aimLateral = aimLateral * (1.0f - curlAssist) + assistedLat * curlAssist;
  } else if (arenaNormalShot && autoDirectionBias > 0.0f) {
    // Open-play normal shot placement assist: keep aimed drives reliably inside the frame
    // (~86% of goal half-width = 3.18m so natural scatter doesn't push aimed shots wide of the post).
    float innerPost = goalHalfWidth * 0.86f;
    float normLat = clamp(aimLateral / innerPost, -1.0f, 1.0f);
    float cornerPull = std::pow(fabs(normLat), 0.55f) * signSide(normLat);
    float assistedLat = cornerPull * innerPost;
    float normalAssist = clamp(autoDirectionBias + (1.0f - autoDirectionBias) * 0.68f, 0.0f, 1.0f);
    if (arenaSpinTurn > 0.001f) normalAssist *= (1.0f - 0.65f * arenaSpinTurn);
    aimLateral = aimLateral * (1.0f - normalAssist) + assistedLat * normalAssist;
  } else if (arenaChipShot && autoDirectionBias > 0.0f) {
    // Arena-only chip shot placement assist: guide lobbed chips reliably inside the frame
    // (~82% of goal half-width = 3.03m) while still responding cleanly to left/right stick aim.
    float innerPost = goalHalfWidth * 0.82f;
    float normLat = clamp(aimLateral / innerPost, -1.0f, 1.0f);
    float cornerPull = std::pow(fabs(normLat), 0.68f) * signSide(normLat);
    float assistedLat = cornerPull * innerPost;
    float chipAssist = clamp(autoDirectionBias + (1.0f - autoDirectionBias) * 0.55f, 0.0f, 1.0f);
    if (arenaSpinTurn > 0.001f) chipAssist *= (1.0f - 0.85f * arenaSpinTurn);
    aimLateral = aimLateral * (1.0f - chipAssist) + assistedLat * chipAssist;
  }
  Vector3 aim(player->GetTeam()->GetSide() * -pitchHalfW, aimLateral, aimHeight);

  // finesse trades some power for placement and curl
  if (shotType == e_ShotType_Curl) power *= _default_Shot_Curl_SpeedFactor;
  // a penalty launches at the reticle's planned speed, with its ballistic vertical uncapped
  float launchSpeed = useAimTarget ? std::max(currentAnim->originatingCommand.touchInfo.aimSpeed, 0.001f) : power;
  float maxLift = useAimTarget ? std::numeric_limits<float>::max()
                               : (((arenaNormalShot || arenaCurlShot) && visibleGauge > 0.72f) ? 16.5f : _default_Shot_MaxLift);

  // Drag-compensated ballistic launch toward the aim point so long shots & penalties hit the
  // aimed height (including top corners) at realistic speeds.
  Vector3 aimHoriz(aim.coords[0] - from.coords[0], aim.coords[1] - from.coords[1], 0.0f);
  float horizDist = std::max(aimHoriz.GetLength(), 1.0f);
  Vector3 aimDir = aimHoriz.GetNormalized(desiredDir2DNorm);
  float vHoriz = std::max(launchSpeed, 6.0f);
  const float dragK = 0.015f;
  float estFlightTime = (std::exp(std::min(dragK * horizDist, 1.5f)) - 1.0f) / std::max(dragK * vHoriz, 0.001f);

  bool flatTurfShot = !arenaNormalShot && groundShot && !isHeader && (from.coords[2] <= 0.25f) && (shotType != e_ShotType_Curl);
  bool flatTurfNormal = arenaNormalShot && (from.coords[2] <= 0.25f) && (arenaGauge <= 0.18f);
  bool flatTurfCurl = (shotType == e_ShotType_Curl) && !useAimTarget && !useSetPieceLaunch &&
                      !isHeader && (from.coords[2] <= 0.25f) && (charge <= 0.42f);

  Vector3 desiredShot;
  if (useSetPieceLaunch) {
    desiredShot = currentAnim->originatingCommand.touchInfo.setPieceLaunch;
  } else if (flatTurfShot || flatTurfCurl || flatTurfNormal) {
    desiredShot = aimDir * vHoriz;
  } else {
    float vz;
    if (shotType == e_ShotType_Curl || arenaNormalShot || useAimTarget) {
      // Compensate vertical air drag so edge-of-box (16m) and long-range (27m) strikes reach
      // consistent heights for the same charge without needing artificial sky-boosts.
      float a = dragK * horizDist;
      float climbFactor = (a > 0.001f) ? ((1.0f - std::exp(-a)) / a) : 1.0f;
      float gravFactor = 1.0f - 0.22f * std::min(a, 1.2f);
      vz = ((aim.coords[2] - from.coords[2]) + 0.5f * _default_Shot_Gravity * gravFactor * estFlightTime * estFlightTime) /
           std::max(estFlightTime * climbFactor, 0.05f);
    } else {
      vz = (aim.coords[2] - from.coords[2]) / std::max(estFlightTime, 0.05f) + 0.5f * _default_Shot_Gravity * estFlightTime;
    }
    float minVz = useAimTarget ? -std::numeric_limits<float>::max() : (isHeader ? -6.0f : -1.5f);
    vz = clamp(vz, minVz, maxLift);
    desiredShot = aimDir * vHoriz + Vector3(0.0f, 0.0f, vz);
    if (!useAimTarget && !arenaNormalShot && desiredShot.GetLength() > std::max(power * 1.06f, 8.0f)) {
      desiredShot = desiredShot.GetNormalized(aimDir) * (power * 1.06f);
    }
  }
  if (Verbose()) {
    desiredShot.Print();
    printf("^ shot: desired\n");
  }


  // worst case result

  Vector3 worstCaseDirection = currentAnim->originatingCommand.touchInfo.desiredDirection.Get2D();

  // direction lag (normal drives & chips stay crisp; curlers keep moderate difficulty lag)
  float laggyDirectionBias = (shotType == e_ShotType_Curl)
                                 ? (difficultyFactor * 0.22f)
                                 : (arenaNormalShot ? (difficultyFactor * 0.10f) : (arenaChipShot ? (difficultyFactor * 0.18f) : (difficultyFactor * 0.8f)));
  worstCaseDirection = (touchDirection * laggyDirectionBias + worstCaseDirection * (1.0f - laggyDirectionBias)).GetNormalized(0);

  // random dir (tighter normal shots on clean footing; realistic long-range/high-charge curl variance)
  float effDiff = (arenaSpinTurn > 0.001f) ? std::max(difficultyFactor, arenaSpinTurn * 0.85f) : difficultyFactor;
  float curlLongExtra = (shotType == e_ShotType_Curl) ? clamp((horizDist - 15.0f) / 15.0f, 0.0f, 1.0f) * 0.06f : 0.0f;
  float randSpread = (shotType == e_ShotType_Curl)
                         ? ((0.16f + curlLongExtra + 0.32f * arenaSpinTurn) * effDiff)
                         : (arenaNormalShot ? ((0.09f + 0.28f * arenaSpinTurn) * effDiff) : (arenaChipShot ? ((0.14f + 0.30f * arenaSpinTurn) * effDiff) : (0.5f * difficultyFactor)));
  worstCaseDirection = worstCaseDirection + (Vector3(random(-1, 1), random(-1, 1), random(-1, 1)) * randSpread);
  worstCaseDirection.Normalize();

  float worstCaseHeight = curve(std::pow(difficultyFactor, 0.7f), 0.7f) * 0.7f;

  float worstCasePower =
      power * (1.0f - effDiff * ((shotType == e_ShotType_Curl) ? (0.12f + 0.14f * arenaSpinTurn) : ((arenaNormalShot || arenaChipShot) ? (0.10f + 0.14f * arenaSpinTurn) : 0.22f)));

  Vector3 worstCaseShot;
  if (shotType == e_ShotType_Curl || arenaNormalShot || arenaChipShot) {
    // Keep miss elevation relative to the planned arc instead of yanking shots up into a ~20-deg parachute!
    // On steep turnaround spins, allow realistic off-balance lift/scatter.
    float desiredSlope = desiredShot.coords[2] / std::max(desiredShot.Get2D().GetLength(), 1.0f);
    float missSlopeAdd = arenaNormalShot ? (std::pow(effDiff, 0.85f) * (0.03f + 0.14f * arenaSpinTurn))
                                         : (arenaChipShot ? (std::pow(effDiff, 0.85f) * (0.05f + 0.14f * arenaSpinTurn))
                                                          : (std::pow(effDiff, 0.8f) * (0.10f + 0.14f * arenaSpinTurn)));
    float missSlope = desiredSlope + missSlopeAdd;
    Vector3 wcDir2D = worstCaseDirection.Get2D().GetNormalized(aimDir);
    worstCaseShot = (wcDir2D + Vector3(0.0f, 0.0f, missSlope)).GetNormalized() * worstCasePower;
  } else {
    worstCaseShot = (worstCaseDirection + Vector3(0, 0, worstCaseHeight)).GetNormalized() * worstCasePower;
  }
  if (Verbose()) {
    worstCaseShot.Print();
    printf("^ shot: worstcase\n");
  }


  // actual result

  float worstCaseFactor = random(0.0f, 1.0f);
  worstCaseFactor =
      std::pow(worstCaseFactor, player->GetStat("technical_shot") * 0.7f);
  // Controlled placement: normal drives are crisp on-frame, curlers have realistic high-angle variance, turnaround spins widen spread.
  if (arenaNormalShot) {
    worstCaseFactor *= (0.20f + 0.55f * arenaSpinTurn);
  } else if (shotType == e_ShotType_Curl) {
    float highCurlVar = (visibleGauge > 0.58f) ? clamp((visibleGauge - 0.58f) / 0.30f, 0.0f, 1.0f) * 0.10f : 0.0f;
    worstCaseFactor *= (0.36f + highCurlVar + 0.55f * arenaSpinTurn);
  } else if (arenaChipShot) {
    worstCaseFactor *= (0.28f + 0.55f * arenaSpinTurn);
  }
  // a penalty goes exactly to the sampled reticle point (the spread is applied there), so the
  // skill-based worst-case deviation is skipped. Free kicks use dedicated soft skill spread below.
  const bool arenaFreeKick = useSetPieceLaunch;
  const bool arenaFreeKickLow = arenaFreeKick && (fabs(desiredShot.coords[2]) < 0.05f);
  if (useAimTarget || arenaFreeKick) worstCaseFactor = 0.0f;

  Vector3 shot = desiredShot * (1.0f - worstCaseFactor) +
                 worstCaseShot * worstCaseFactor;


  // add realistic spin & curve

  float randomCurveFactor = 0.3f + worstCaseFactor * 0.7f;
  float plannedCurveFactor = 0.7f;
  float plannedCurl = currentAnim->originatingCommand.touchInfo.curl;

  if (flatTurfCurl || flatTurfNormal || arenaFreeKickLow) {
    // Keep xRot/yRot = 0 at launch so Euler->Quaternion conversion never corrupts omega;
    // ball.cpp spins up clean natural grass roll on tick 1.
    xRot = 0.0f;
    yRot = 0.0f;
  } else if (arenaFreeKick) {
    // Driven / curled free kick over the wall: authentic topspin dip (28..40 rad/s) so the steeper
    // over-wall launch clears the jumping wall cleanly and dips sharply back down under the bar.
    float fkTopspin = 28.0f + 12.0f * fabs(plannedCurl);
    xRot = -desiredDir2DNorm.coords[1] * fkTopspin;
    yRot =  desiredDir2DNorm.coords[0] * fkTopspin;
  } else if (flatTurfShot) {
    // Clean rolling forward spin along the turf
    Vector3 dir2 = shot.Get2D().GetNormalized(desiredDir2DNorm);
    float rollRate = shot.Get2D().GetLength() / 0.11f;
    xRot = dir2.coords[1] * rollRate;
    yRot = dir2.coords[0] * rollRate;
  } else if (arenaChipShot || arenaPenaltyChip) {
    // Authentic instep scoop backspin (~8.5..11.5 rad/s): gives the ball a floaty parachute arc
    // over a rushing/diving goalkeeper and a soft braking bounce on the turf behind him.
    float chipBackspin = arenaPenaltyChip ? 11.5f : (8.5f + 3.0f * (1.0f - visibleGauge));
    xRot = -desiredDir2DNorm.coords[1] * chipBackspin + (random(-1.5f, 1.5f) * randomCurveFactor);
    yRot = -desiredDir2DNorm.coords[0] * chipBackspin + (random(-1.5f, 1.5f) * randomCurveFactor);
  } else if (arenaNormalShot) {
    // Driven laces strike: near-zero neutral/subtle topspin (~1.5 rad/s) so the ball rockets flat
    // and dips naturally instead of floating on backspin.
    xRot = desiredDir2DNorm.coords[1] * 1.5f + (random(-2.0f, 2.0f) * randomCurveFactor);
    yRot = desiredDir2DNorm.coords[0] * 1.5f + (random(-2.0f, 2.0f) * randomCurveFactor);
  } else if (!isHeader) {
    // Subtle realistic backspin (~6 rad/s) instead of -20 rad/s gravity-cancelling float
    xRot = -desiredDir2DNorm.coords[1] * 6.0f + (random(-4.0f, 4.0f) * randomCurveFactor);
    yRot = -desiredDir2DNorm.coords[0] * 6.0f + (random(-4.0f, 4.0f) * randomCurveFactor);
  } else {
    xRot = random(-3.0f, 3.0f) * randomCurveFactor;
    yRot = random(-3.0f, 3.0f) * randomCurveFactor;
  }

  // Natural subtle lateral curve on normal shots ONLY (skip on penalty reticle, free kicks,
  // and planned curl so free kicks launch strictly along heading + soft skill spread).
  zRot = 0.0f;
  if (!useAimTarget && !arenaFreeKick && plannedCurl == 0.0f) {
    radian bodyTouchAngle = spatialState.bodyDirectionVec.GetAngle2D(shot) / pi;
    if (fabs(bodyTouchAngle) > 0.5f) bodyTouchAngle = (1.0f - fabs(bodyTouchAngle)) * signSide(bodyTouchAngle);
    bodyTouchAngle *= 2.0f;
    radian amount = bodyTouchAngle * 0.15f;
    if (arenaNormalShot || arenaChipShot) {
      // Tame parasitic outside-foot slice on flank cuts while keeping subtle organic variation.
      float sliceScale = arenaChipShot ? 0.02f : 0.05f;
      shot.Rotate2D(amount * sliceScale);
      zRot = arenaChipShot ? (random(-1.5f, 1.5f) * plannedCurveFactor)
                           : (clamp(amount * -12.0f, -6.0f, 6.0f) + (random(-2.5f, 2.5f) * plannedCurveFactor));
    } else {
      shot.Rotate2D(amount * 0.25f);
      zRot = clamp(amount * -45.0f, -18.0f, 18.0f) + (random(-6.0f, 6.0f) * plannedCurveFactor);
    }
  }

  // shot variants: curl bends the ball with planned lateral spin, chip launches at a fixed
  // steep angle with charge scaling the whole kick
  if (plannedCurl != 0.0f) {
    if (arenaFreeKick) {
      // Lab Arena free kick: launch along the player's exact aimed heading (NO aim-out kick
      // rotation in the opposite direction!), then let pure Magnus bend the ball away from the
      // aim line in the direction the stick was held during charge & run-up.
      float fkCurlSpin = arenaFreeKickLow ? 72.0f : 96.0f;
      zRot = -plannedCurl * fkCurlSpin;
    } else {
      // Physics-matched aim-out: match real airborne vs turf Magnus bend (flatTurfCurl rolls on grass
      // with turfZSpinDecay=1.2 and 0.85x lift; lofted curlers fly airborne with airSpinDecay=0.22).
      float curlSpin = GetConfiguration()->GetReal("gameplay_shot_curlspin", _default_Shot_Curl_ZRot);
      float curlAimSetting = GetConfiguration()->GetReal("gameplay_shot_curlaimout", _default_Shot_Curl_AimOut);
      float aimScale = clamp(curlAimSetting / std::max(_default_Shot_Curl_AimOut, 0.01f), 0.0f, 2.5f);
      bool onTurf = flatTurfShot || flatTurfCurl;
      float spinDecay = onTurf ? 1.2f : 0.22f;
      float liftScale = onTurf ? 0.85f : 1.0f;
      float actualV2D = std::max(shot.Get2D().GetLength(), 6.0f);
      float effDrag = onTurf ? (dragK + 0.024f) : dragK;
      float actualT = (std::exp(std::min(effDrag * horizDist, 1.5f)) - 1.0f) / std::max(effDrag * actualV2D, 0.001f);
      float vAvg = horizDist / std::max(actualT, 0.1f);
      float wAvg = curlSpin * 0.94f * fabs(plannedCurl) * std::exp(-0.5f * spinDecay * actualT);
      float sr = (wAvg * 0.11f) / std::max(vAvg, 1.0f);
      float cl = 0.30f * (sr / (sr + 0.25f));
      float aM = 0.0542f * cl * vAvg * vAvg * liftScale;
      float bendEst = 0.5f * aM * actualT * actualT;
      float aimOut = clamp(std::atan2(bendEst, std::max(horizDist, 1.0f)) * 1.05f * aimScale, 0.0f, 0.32f);

      shot.Rotate2D(signSide(plannedCurl) * aimOut);
      zRot = -plannedCurl * curlSpin;
    }
  } else if (shotType == e_ShotType_Chip) {
    if (arenaChipShot || arenaPenaltyChip) {
      // Arena-only distance-aware chip/lob solver using exact ball.cpp 2D drag + backspin Magnus
      // bisection so the ball ALWAYS clears the goalkeeper and hits the intended goal-line height:
      // - Open play (6m..25m): charge bar maps to soft lob -> parachute -> over-bar.
      // - Penalty Panenka / Chip (Q+D): floats softly right to the aimed reticle (center, corner, or top-90!).
      float g = clamp(visibleGauge, 0.0f, 1.0f);
      float effDist = arenaPenaltyChip ? clamp(horizDist, 5.5f, 20.0f) : clamp(horizDist, 5.5f, 25.0f);

      float targetGoalZ;
      float chipAngle;
      float maxChipSpeed;
      float chipBackspin;
      if (arenaPenaltyChip) {
        targetGoalZ = clamp(aim.coords[2], 0.50f, 3.25f);
        float zU = clamp((targetGoalZ - 0.50f) / 1.94f, 0.0f, 1.0f);
        float chipAngleDeg = 34.5f + 7.5f * zU;
        chipAngle = chipAngleDeg * pi / 180.0f;
        maxChipSpeed = 20.5f;
        chipBackspin = 11.5f;
      } else {
        targetGoalZ = 0.25f + 2.35f * std::pow(g, 1.15f);
        if (g > 0.65f) {
          float ov = clamp((g - 0.65f) / 0.35f, 0.0f, 1.0f);
          targetGoalZ += 1.95f * std::pow(ov, 1.45f);
        }

        // Launch angle: steep 45-47 deg up close (clears a rushing/diving 1v1 GK immediately!),
        // smoothly flattening to 36-38 deg for 20-25m stranded-keeper lobs.
        float distU = clamp((effDist - 8.0f) / 17.0f, 0.0f, 1.0f);
        float chipAngleDeg = (46.0f - 10.0f * distU) + 2.5f * g;
        chipAngle = clamp(chipAngleDeg, 33.0f, 50.0f) * pi / 180.0f;

        float strideRatio = NormalizedClamp(touchVelocity, 0.0f, 2.8f);
        float chipStand = 0.93f + 0.07f * std::pow(strideRatio, 0.70f);
        float chipSpinPen = 1.0f - 0.25f * std::pow(arenaSpinTurn, 0.90f);
        // Physical instep-chip speed ceiling (~21.4 m/s -> reaches ~25m max, falls short at 28m+)
        maxChipSpeed = (20.8f + shotStat * 0.8f) * chipStand * chipSpinPen;
        chipBackspin = 8.5f + 3.0f * (1.0f - g);
      }
      float z0 = std::max(from.coords[2], 0.11f);
      float cosA = std::cos(chipAngle);
      float sinA = std::sin(chipAngle);

      // Simulate exact ball.cpp airborne drag (0.023->0.015) + backspin Magnus (omega x v)
      // to find the exact launch speed v0 that crosses x = effDist at z = targetGoalZ.
      auto evalGoalZ = [&](float vTest) -> float {
        float px = 0.0f;
        float pz = z0;
        float vx = vTest * cosA;
        float vz = vTest * sinA;
        float wBack = chipBackspin; // backspin around -Y (omega x v = (-w*vz, 0, +w*vx))
        const float dtSim = 0.02f;
        for (int s = 0; s < 160; ++s) {
          float prevX = px;
          float prevZ = pz;
          vz -= 9.81f * dtSim;
          float spd = std::sqrt(vx * vx + vz * vz);
          if (spd > 1e-4f) {
            float re = NormalizedClamp(spd, 10.0f, 15.0f);
            float kD = 0.023f * (1.0f - re) + 0.015f * re;
            float nextSpd = std::max(0.0f, spd - kD * spd * spd * dtSim);
            vx *= nextSpd / spd;
            vz *= nextSpd / spd;
          }
          wBack *= std::exp(-0.22f * dtSim);
          spd = std::sqrt(vx * vx + vz * vz);
          if (spd > 0.5f && wBack > 0.1f) {
            float sr = (wBack * 0.11f) / spd;
            float cl = 0.30f * (sr / (sr + 0.25f));
            float aM = 0.0542f * cl * spd * spd;
            // Unit direction of (-vz, +vx)
            vx += (-vz / spd) * (aM * dtSim);
            vz += ( vx / spd) * (aM * dtSim);
          }
          px += vx * dtSim;
          pz += vz * dtSim;
          if (px >= effDist) {
            float frac = (effDist - prevX) / std::max(px - prevX, 1e-4f);
            return prevZ + (pz - prevZ) * clamp(frac, 0.0f, 1.0f);
          }
          if (pz < 0.11f && vz < 0.0f) {
            // Landed short before reaching effDist: return negative shortfall proportional to remaining distance
            return -(effDist - px);
          }
        }
        return -effDist;
      };

      float lo = 6.5f;
      float hi = maxChipSpeed;
      for (int it = 0; it < 10; ++it) {
        float mid = 0.5f * (lo + hi);
        if (evalGoalZ(mid) < targetGoalZ) {
          lo = mid;
        } else {
          hi = mid;
        }
      }
      float finalSpeed = 0.5f * (lo + hi);
      finalSpeed *= (1.0f - worstCaseFactor * (0.04f + 0.12f * arenaSpinTurn));
      chipAngle = clamp(chipAngle + worstCaseFactor * (0.018f + 0.06f * arenaSpinTurn), 30.0f * pi / 180.0f, 54.0f * pi / 180.0f);

      Vector3 chipDir = shot.Get2D().GetNormalized(aimDir);
      shot = chipDir * (finalSpeed * std::cos(chipAngle)) +
             Vector3(0.0f, 0.0f, finalSpeed * std::sin(chipAngle));
    } else {
      Vector3 chipHorizontal(shot.coords[0], shot.coords[1], 0.0f);
      float chipSpeed = chipHorizontal.GetLength() * _default_Shot_Chip_SpeedFactor;
      Vector3 chipDirection = chipHorizontal.GetNormalized(desiredDirection2D);
      shot = chipDirection * (chipSpeed * std::cos(_default_Shot_Chip_Angle)) +
             Vector3(0.0f, 0.0f, chipSpeed * std::sin(_default_Shot_Chip_Angle));
    }
  }

  // Arena-only contextual shot spread (main match stays 100% untouched!):
  // Composed strikes on a walk/dribble facing goal stay crisp & on-target (~90-95%),
  // while genuine football risk factors widen the spread cone naturally:
  //  1) Full sprint instability (approach speed > 4.9 m/s or sprint held into the kick)
  //  2) Awkward body twist / off-balance turn (arenaRawTurnAngle > 35 deg -> 180 deg) or bouncing/offset ball
  //  3) Over-forcing power (> 50% gauge) magnified by distance (14..26 m)
  if (inArena) {
    const float approachSpeed = std::max(touchVelocity, std::max(spatialState.floatVelocity, player->GetFloatVelocity()));
    const float sprintCmdRisk = NormalizedClamp(currentAnim->originatingCommand.desiredVelocityFloat, 5.5f, 7.5f) * 0.90f;
    const float sprintRisk = std::max(NormalizedClamp(approachSpeed, 4.9f, 6.8f), sprintCmdRisk);

    // Opening the hips up to ~48 deg is normal inside-of-foot technique on a finesse curler;
    // normal drives & chips start losing balance past ~35 deg.
    const float turnFreeRad = (arenaCurlShot ? 48.0f : 35.0f) * pi / 180.0f;
    const float turnRisk = clamp((arenaRawTurnAngle - turnFreeRad) / (pi - turnFreeRad), 0.0f, 1.0f);
    const float offsetRisk = NormalizedClamp(positionOffset.GetLength(), 0.040f, 0.13f);
    const float bounceRisk = NormalizedClamp(from.coords[2], 0.28f, 1.00f) * 0.55f +
                             NormalizedClamp(playerMovBallMovPowerFactor, 0.40f, 1.0f) * 0.45f;
    const float balanceRisk = clamp(std::max(turnRisk, std::max(offsetRisk * 0.70f, bounceRisk * 0.60f)), 0.0f, 1.0f);

    const float powerRisk = NormalizedClamp(visibleGauge, 0.50f, 0.90f);
    const float distRisk = NormalizedClamp(horizDist, 14.0f, 26.0f);
    const float powerDistRisk = clamp(powerRisk * (0.45f + 0.55f * distRisk) + distRisk * 0.26f, 0.0f, 1.0f);

    const float techShot = clamp(player->GetStat("technical_shot"), 0.0f, 1.0f);
    const float skillScale = 1.18f - 0.26f * techShot;
    // Finesse curlers trade raw power for cleaner placement; full-laces drives carry the widest cone.
    const float typeScale = arenaCurlShot ? 0.78f : (arenaChipShot ? 0.84f : 1.0f);
    // Compensate goal-mouth geometric foreshortening (1 / cos(angle)) at sharp flank angles so angular
    // spread doesn't blow up 2x along the goal line and make sharp-angle curlers chronically under-bend.
    const float goalNormalCos = clamp(fabs(aimDir.coords[0]), 0.42f, 1.0f);
    const float angleForeshortenScale = 0.35f + 0.65f * goalNormalCos;

    float maxLatRad = (0.036f +
                       sprintRisk * 0.098f +
                       balanceRisk * 0.115f +
                       powerDistRisk * 0.098f) *
                      skillScale * typeScale * angleForeshortenScale;
    maxLatRad = std::min(maxLatRad, 0.215f);

    // Triangular bell-curved sample in [-1, +1]: clusters near aimed spot with smooth, bounded tails.
    float rLat = 0.5f * (random(-1.0f, 1.0f) + random(-1.0f, 1.0f));
    shot.Rotate2D(rLat * maxLatRad);

    const bool isFlatGround = flatTurfShot || flatTurfCurl || flatTurfNormal;
    if (!isFlatGround) {
      float vertRisk = sprintRisk * 0.48f + balanceRisk * 0.65f + powerDistRisk * 0.80f;
      if (vertRisk > 0.01f) {
        float maxVertRad = std::min((0.014f + vertRisk * 0.056f) * skillScale * typeScale, 0.100f);
        float rVert = 0.5f * (random(-1.0f, 1.0f) + random(-1.0f, 1.0f));
        float highBias = NormalizedClamp(visibleGauge, 0.64f, 0.92f) * (0.35f + 0.42f * distRisk);
        float dPitch = (rVert + highBias) * maxVertRad;
        float horizLen = shot.Get2D().GetLength();
        float totalSpd = shot.GetLength();
        if (horizLen > 1.0f && totalSpd > 1.0f) {
          float curPitch = std::atan2(shot.coords[2], horizLen);
          float newPitch = clamp(curPitch + dPitch, -0.05f, 56.0f * pi / 180.0f);
          Vector3 hDir = shot.Get2D().GetNormalized(aimDir);
          shot = hDir * (totalSpd * std::cos(newPitch)) + Vector3(0.0f, 0.0f, totalSpd * std::sin(newPitch));
        }
      }
    }
  }

  // Soft skill-based free-kick spread in main match (!IsSoloArenaMode):
  // replaces old coarse worstCaseShot while preserving 0.0f determinism in Lab Arena.
  if (arenaFreeKick && match && !match->IsSoloArenaMode()) {
    const float fkSkill = clamp(player->GetStat("technical_shot"), 0.0f, 1.0f);
    const float inacc = 1.0f - fkSkill;
    const float yawJitter = random(-1.0f, 1.0f) * (0.005f + 0.015f * inacc);
    const float speedScale = 1.0f + random(-1.0f, 1.0f) * (0.005f + 0.015f * inacc);
    shot.Rotate2D(yawJitter);
    if (!arenaFreeKickLow) {
      const float elevJitter = random(-1.0f, 1.0f) * (0.004f + 0.010f * inacc);
      float horizLen = shot.Get2D().GetLength();
      float totalSpd = shot.GetLength();
      if (horizLen > 1.0f && totalSpd > 1.0f) {
        float curPitch = std::atan2(shot.coords[2], horizLen);
        float newPitch = clamp(curPitch + elevJitter, 0.02f, 50.0f * pi / 180.0f);
        Vector3 hDir = shot.Get2D().GetNormalized(aimDir);
        shot = hDir * (totalSpd * std::cos(newPitch)) + Vector3(0.0f, 0.0f, totalSpd * std::sin(newPitch));
      }
    }
    shot *= speedScale;
    if (arenaFreeKickLow) shot.coords[2] = 0.0f;
  }

  // Flat turf foot drives & low ground curlers stay hugging the grass.
  if (flatTurfShot || flatTurfCurl || flatTurfNormal || arenaFreeKickLow) shot.coords[2] = 0.0f;

  //SetRedDebugPilon(match->GetBall()->Predict(0).Get2D() + touchVec.Get2D() * 0.4f);

  return shot;
}
