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

#include "humanoid.hpp"

#include <cmath>

#include "humanoid_utils.hpp"

#include "../player.hpp"
#include "../../team.hpp"
#include "../../match.hpp"
#include "../../setpiece/setpiecepresentation.hpp"

#include "../../../main.hpp"

#include "../../AIsupport/AIfunctions.hpp"
#include "../../setpiece/setpiecelogic.hpp"

#include "utils/animationextensions/footballanimationextension.hpp"

#include "systems/graphics/objects/graphics_geometry.hpp"
#include "systems/graphics/graphics_scene.hpp"
#include "systems/graphics/graphics_system.hpp"

#include "managers/resourcemanagerpool.hpp"

const bool spatialDebugPilons = false;
const bool movementSmuggleDebugPilons = false;
const bool animSmoothing = true;
const float cheatFactor = 0.5f;
const bool useContinuousBallCheck = true;
const bool enableMovementSmuggle = true;
const float cheatDiscardDistance = 0.02f; // don't 'display' this distance of cheat (looks better for small distances, but will look funny when too large, players 'missing' the ball and all. also has big influence on gameplay, since this influences player collisions etc)
const float cheatDistanceBonus = 0.02f; // add extra allowed cheat distance (in meters). don't 'display' this distance of cheat (looks better for small distances, but will look funny when too large, players 'missing' the ball and all. also has big influence on gameplay, since this influences player collisions etc)
const float cheatDiscardDistanceMultiplier = 0.4f; // lower == more snappy
const float maxSmuggleDiscardDistance = 0.2f;
const bool enableActionSmuggleDiscard = true;
const bool forceFullActionSmuggleDiscard = false;
const bool discardForwardSmuggle = true;
const bool discardSidewaysSmuggle = false;
const float bodyRotationSmoothingFactor = 1.0f;
const float bodyRotationSmoothingMaxAngle = animSmoothing ? 0.25f * pi : 0.0f;
const int initialReQueueDelayFrames = 22;
const int minRemainingMovementReQueueFrames = 6; // after this # of frames remaining, just let anim finish; we're almost there anyway
const int minRemainingTrapReQueueFrames = 6; // after this # of frames remaining to touchframe, just let anim finish; we're almost there anyway
const int maxBallControlReQueueFrame = 8;
const bool allowReQueue = true;
const bool allowMovementReQueue = true;
const bool allowBallControlReQueue = true;
const bool allowTrapReQueue = true;
const bool allowPreTouchRotationSmuggle = false;
const bool enableControlledBallCollisions = true;

Humanoid::Humanoid(Player *player, blunted::IntrusivePtr<Node> humanoidSourceNode, blunted::IntrusivePtr<Node> fullbodySourceNode, std::map<Vector3, Vector3> &colorCoords, std::shared_ptr<AnimCollection> animCollection, blunted::IntrusivePtr<Node> fullbodyTargetNode, blunted::IntrusivePtr < Resource<Surface> > kit, int bodyUpdatePhaseOffset) :
                  HumanoidBase(player, player->GetTeam()->GetMatch(), humanoidSourceNode, fullbodySourceNode, colorCoords, animCollection, fullbodyTargetNode, kit, bodyUpdatePhaseOffset) {

  team = CastPlayer()->GetTeam();

  freeKickWallJumpPending = false;
  forcedEmotionPending = false;
  forcedEmotionType = 0;
  forcedEmotionMadeGoal = 0;

  stat_GetBodyBallDistanceAdvantage_RadiusDeny = 0;
  stat_GetBodyBallDistanceAdvantage_DistanceDeny = 0;
}

Humanoid::~Humanoid() {
  if (Verbose()) {
    printf("exiting humanoid.. ");
    printf("humanoid stats:\n");
    printf("radius denials:   %i\n", stat_GetBodyBallDistanceAdvantage_RadiusDeny);
    printf("distance denials: %i\n", stat_GetBodyBallDistanceAdvantage_DistanceDeny);
    printf("done\n");
  }
}

Player *Humanoid::CastPlayer() const { return static_cast<Player*>(player); }

bool _PassFiddlingEnabled() {
  return true;
}

void Humanoid::Process() {

  ClearDirectPoseOverride();
  _cache_AgilityFactor = GetConfiguration()->GetReal("gameplay_agilityfactor", _default_AgilityFactor);
  _cache_AccelerationFactor = GetConfiguration()->GetReal("gameplay_accelerationfactor", _default_AccelerationFactor);
  if (IsRealisticPace() && CastPlayer()->GetFormationEntry().role != e_PlayerRole_GK) {
    _cache_AgilityFactor *= 0.74f;
    _cache_AccelerationFactor *= 0.72f;
  }

  // this might be the solution to long-term inbalance
  decayingPositionOffset *= 0.95f;
  if (decayingPositionOffset.GetLength() < 0.005) decayingPositionOffset.Set(0);
  //if (CastPlayer()->GetDebug()) if (decayingPositionOffset.GetLength() > 0.0f) printf("large positionoffset: %f\n", decayingPositionOffset.GetLength());
  decayingDifficultyFactor = clamp(decayingDifficultyFactor - 0.002f, 0.0f, 1.0f);

  if (CastPlayer()->GetDebug() && spatialDebugPilons) SetGreenDebugPilon(spatialState.position + spatialState.directionVec * 0.5f + spatialState.movement * 0.5f);

  if (CastPlayer()->GetDebug() && match->GetActualTime_ms() % 250 == 0) {
    printf("velo: %f (max: %f)\n", spatialState.movement.GetLength(), player->GetMaxVelocity()); // todo: second frame seems to be half speed? (update: not sure if stil the case)
    //printf("angle: %f, rel body angle: %f, anim outgoing angle: %f, anim rel outgoing body angle: %f\n", spatialState.angle, spatialState.relBodyAngle, currentAnim->anim->GetOutgoingAngle(), currentAnim->anim->GetOutgoingBodyAngle());
  }

  assert(match);

  if (!currentMentalImage) {
    currentMentalImage = match->GetMentalImage(0); // first-time run (todo: ehh, why this specific branch?)
  } else {
    bool instaDoorheb = false;
    if (match->GetLastTouchTeamID() == team->GetID()) instaDoorheb = true;
    currentMentalImage = match->GetMentalImage(instaDoorheb ? 0 : CastPlayer()->GetController()->GetReactionTime_ms());
  }

  CalculateSpatialState();
  spatialState.positionOffsetMovement = Vector3(0);
  ClampKeeperToBox();

  currentAnim->frameNum++;
  previousAnim->frameNum++;

  assert(team);
  int teamID = team->GetID();

/*
  // todo: work in progress. still need to change 'desired' direction based on bump
  if (currentAnim->positionOffset.GetLength() > 0.1f && interruptAnim == e_InterruptAnim_None) {
    interruptAnim = e_InterruptAnim_Bump;
  }
*/

  if (currentAnim->frameNum == currentAnim->anim->GetFrameCount() - 1 && interruptAnim == e_InterruptAnim_None) {
    interruptAnim = e_InterruptAnim_Switch;
  }

  bool mayReQueue = allowReQueue;


  // already some anim interrupt waiting?

  if (mayReQueue) {
    if (interruptAnim != e_InterruptAnim_None) {
      mayReQueue = false;
    }
  }


  // may requeue on this frame?

/* can't do this: requeued movement anims should be requeueable into touch anims
  if (mayReQueue) { // never requeue a requeued anim
    if (currentAnim->originatingInterrupt != e_Interrupt_None &&
        currentAnim->originatingInterrupt != e_Interrupt_Switch) {
    mayRequeue = false;
  }*/

  if (mayReQueue) {
    bool frameNumPredicate = false;
    float actionDistance = ((spatialState.position + spatialState.movement * 0.1f) - match->GetBall()->Predict(100).Get2D()).GetLength();//(spatialState.position - match->GetDesignatedPossessionPlayer()->GetPosition()).GetLength();

    if (match->GetDesignatedPossessionPlayer() == player && actionDistance < 3.0f) {
      frameNumPredicate = ((match->GetActualTime_ms() + team->GetID() * 10) % 20) == 0; // .. 1 .. 2 .. 1 .. 2 ..

    } else if (match->GetDesignatedPossessionPlayer() == player) {
      frameNumPredicate = ((match->GetActualTime_ms() + team->GetID() * 10) % 30) == 0; // .. 1 .. 2 .. x .. 1 .. 2 .. x ..

    } else if (team->GetDesignatedTeamPossessionPlayer() == player) {
      frameNumPredicate = ((match->GetActualTime_ms() + team->GetID() * 20) % 40) == 0; // .. 1 .. x .. 2 .. x .. 1 .. x .. 2 ..

    } else if (actionDistance < 5.0f) {
      frameNumPredicate = ((match->GetActualTime_ms() + team->GetID() * 20) % 50) == 0; // .. 1 .. x .. 2 .. x .. x ..

    } else if (actionDistance < 10.0f) {
      frameNumPredicate = ((match->GetActualTime_ms() + team->GetID() * 40) % 80) == 0; // .. 1 .. x .. x .. x .. 2 .. x .. x .. x ..

    }

    if (!frameNumPredicate) mayReQueue = false;
    //if (CastPlayer()->GetDebug()) printf("frameNumPredicate: %s\n", frameNumPredicate ? "true" : "false");
  }


  // right anim to requeue?

  if (mayReQueue) {

    float ballDistance = (currentMentalImage->GetBallPrediction(500).Get2D() - spatialState.position).GetLength();
    if (( (currentAnim->functionType == e_FunctionType_Movement && !CastPlayer()->HasPossession() && ballDistance < 16.0f) ||
          (currentAnim->functionType == e_FunctionType_Movement && CastPlayer()->HasPossession()) || // passes / shot
          (currentAnim->functionType == e_FunctionType_Trap && TouchPending()) ||
          (currentAnim->functionType == e_FunctionType_BallControl && TouchPending()) ) &&
          /* now done later on, else we can't requeue to pass/shot during trap/ballcontrol
          (currentAnim->functionType == e_FunctionType_Trap && TouchPending() && allowTrapReQueue && currentAnim->frameNum <= maxTrapReQueueFrame) ||
          (currentAnim->functionType == e_FunctionType_BallControl && TouchPending() && allowBallControlReQueue && currentAnim->frameNum <= maxBallControlReQueueFrame) ) &&
          */
        currentAnim->anim->GetVariable("incoming_special_state").compare("") == 0 && currentAnim->anim->GetVariable("outgoing_special_state").compare("") == 0) {
      mayReQueue = true;
    } else {
      mayReQueue = false;
    }
  }


  // okay, see if we need to requeue

  if (mayReQueue) {
    interruptAnim = e_InterruptAnim_ReQueue;
  }

  // Penalty dive: interrupt idle/movement on the exact tick CommitPenaltyDive latches,
  // instead of waiting up to 250 ms for the current idle cycle to finish while the ball is in flight.
  if (interruptAnim == e_InterruptAnim_None &&
      CastPlayer()->GetFormationEntry().role == e_PlayerRole_GK &&
      currentAnim->functionType == e_FunctionType_Movement) {
    Vector3 dummyDiveTarget;
    if (match->GetPenaltyDiveClipTarget(team->GetID(), dummyDiveTarget)) {
      interruptAnim = e_InterruptAnim_ReQueue;
    }
  }

  // Fire the wall jump immediately on the exact trigger tick so all wall players
  // leap synchronously and peak right as a fast free-kick arrives (no 80ms/end-of-idle lag).
  if (freeKickWallJumpPending && interruptAnim == e_InterruptAnim_None) {
    interruptAnim = e_InterruptAnim_ReQueue;
  }

  if (interruptAnim != e_InterruptAnim_None) {

    //if (CastPlayer()->GetDebug()) SetGreenDebugPilon(GetPosition() + GetMovement());

    PlayerCommandQueue commandQueue;

    if (interruptAnim == e_InterruptAnim_Trip && tripType != 0) {
      AddTripCommandToQueue(commandQueue, tripDirection, tripType);
      tripType = 0;
      commandQueue.push_back(GetBasicMovementCommand(tripDirection, spatialState.floatVelocity)); // backup, if there's no applicable trip anim
    } else {
      CastPlayer()->RequestCommand(commandQueue);
    }

    // Forced free-kick wall jump (spec section 10, #34): play the jump clip off the ball. It is
    // prepended so SelectAnim picks it over the controller's commands. `forceIncomingVelocityIdle`
    // makes the clip selectable however fast the wall player is currently moving (the jump clip is
    // authored idle-incoming).
    if (freeKickWallJumpPending) {
      freeKickWallJumpPending = false;
      PlayerCommand jumpCommand;
      jumpCommand.desiredFunctionType = e_FunctionType_Special;
      jumpCommand.useSpecialVar1 = true;
      jumpCommand.specialVar1 = freeKickWallJumpSpecialVar1;
      jumpCommand.useDesiredMovement = false;
      jumpCommand.useDesiredLookAt = false;
      jumpCommand.forceIncomingVelocityIdle = true;
      commandQueue.insert(commandQueue.begin(), jumpCommand);
    }

    // Forced emotion clip (penalty shootout). Prepended for the same reason as the wall jump.
    if (forcedEmotionPending) {
      forcedEmotionPending = false;
      PlayerCommand emotionCommand;
      emotionCommand.desiredFunctionType = e_FunctionType_Special;
      emotionCommand.useSpecialVar1 = true;
      emotionCommand.specialVar1 = forcedEmotionType;
      emotionCommand.useSpecialVar2 = true;
      emotionCommand.specialVar2 = forcedEmotionMadeGoal;
      emotionCommand.useDesiredMovement = false;
      emotionCommand.useDesiredLookAt = false;
      emotionCommand.forceIncomingVelocityIdle = true;
      commandQueue.insert(commandQueue.begin(), emotionCommand);
    }


    // iterate through the command queue and pick the first that is applicable

    bool found = false;
    bool preferPassAndShot = false; // pass/shot and such; in that case we want trap/ballcontrol anims to be less prefered
    for (unsigned int i = 0; i < commandQueue.size(); i++) {

      const PlayerCommand &command = commandQueue.at(i);

      if (command.desiredFunctionType == e_FunctionType_ShortPass ||
          command.desiredFunctionType == e_FunctionType_LongPass ||
          command.desiredFunctionType == e_FunctionType_HighPass ||
          command.desiredFunctionType == e_FunctionType_Shot) {
        preferPassAndShot = true;
      }
      //if (CastPlayer()->GetTeam()->GetAllPlayers().at(0) == player && CastPlayer()->GetTeam()->GetID() == 1) printf("queue at %i has type %i\n", i, command.desiredFunctionType);

      if (command.desiredFunctionType == e_FunctionType_Deflect) {
        // First try a body-aligned Idle launch so Mixamo dives/catches work seamlessly whether
        // the keeper is standing, sidestepping, walking, or sprinting across the goal line.
        PlayerCommand bodyCmd = command;
        bodyCmd.forceIncomingVelocityIdle = true;
        found = SelectAnim(bodyCmd, interruptAnim, preferPassAndShot);
        if (!found) {
          found = SelectAnim(command, interruptAnim, preferPassAndShot);
        }
      } else {
        found = SelectAnim(command, interruptAnim, preferPassAndShot);
      }
      if (found) break;
    }

    if (interruptAnim == e_InterruptAnim_Switch && !found) {
      Log(e_Warning, "Humanoid", "Process", "RED ALERT! NO APPLICABLE ANIM FOUND! NOOOO!");
      Log(e_Warning, "Humanoid", "Process", "currentanimtype: " + currentAnim->anim->GetVariable("type"));
      for (unsigned int i = 0; i < commandQueue.size(); i++) {
        Log(e_Warning, "Humanoid", "Process", "desiredanimtype:" + int_to_str(commandQueue.at(i).desiredFunctionType));
        Log(e_Warning, "Humanoid", "Process", "desired velo: " + real_to_str(commandQueue.at(i).desiredVelocityFloat));
        Log(e_Warning, "Humanoid", "Process", "desired direction: " + real_to_str(commandQueue.at(i).desiredDirection.coords[0]) + ", " + real_to_str(commandQueue.at(i).desiredDirection.coords[1]) + ", " + real_to_str(commandQueue.at(i).desiredDirection.coords[2]));
      }
      Log(e_Warning, "Humanoid", "Process", "current velo: " + real_to_str(spatialState.floatVelocity));
      Log(e_Warning, "Humanoid", "Process", "current body angle: abs: " + real_to_str(spatialState.bodyAngle) + ", rel: " + real_to_str(spatialState.relBodyAngle));
      Log(e_Warning, "Humanoid", "Process", "current position: " + real_to_str(spatialState.position.coords[0]) + ", " + real_to_str(spatialState.position.coords[1]) + ", " + real_to_str(spatialState.position.coords[2]));
      Log(e_Warning, "Humanoid", "Process", "special state: " + currentAnim->anim->GetVariable("outgoing_special_state"));

      if (!IsReleaseVersion()) {
        exit(1);
      } else {
        ResetPosition(spatialState.position, match->GetBall()->Predict(0).Get2D()); // NOT supposed to happen!
      }
    }

    if (found) {
      startPos = spatialState.position;
      startAngle = spatialState.angle;

      CalculatePredictedSituation(nextStartPos, nextStartAngle);

      animApplyBuffer.anim = currentAnim->anim;
      animApplyBuffer.smooth = animSmoothing;
      animApplyBuffer.smoothFactor = (interruptAnim == e_InterruptAnim_Switch && previousAnim->functionType == e_FunctionType_Movement && currentAnim->functionType == e_FunctionType_Movement) ? 0.0f : 1.0f; // more smoothing for mid-anim requeues
      if (currentAnim->functionType == e_FunctionType_Shot) animApplyBuffer.smoothFactor = 0.8f;
      if (currentAnim->functionType == e_FunctionType_ShortPass ||
          currentAnim->functionType == e_FunctionType_HighPass) animApplyBuffer.smoothFactor = 0.8f;
      if (currentAnim->functionType == e_FunctionType_Deflect ||
          currentAnim->functionType == e_FunctionType_Sliding) animApplyBuffer.smoothFactor = 0.8f;
      if (currentAnim->functionType == e_FunctionType_BallControl ||
          currentAnim->functionType == e_FunctionType_Trap) animApplyBuffer.smoothFactor = 0.8f;
      //printf("smoothfac: %f, interrupt: %i\n", animApplyBuffer.smoothFactor, interruptAnim);
      //animApplyBuffer.offsets.clear();

      if (player->GetDebug() && Verbose() && fabs(currentAnim->rotationSmuggle.end) > 0.05f * pi) {
        printf("bodyrotationsmuggle: %f to %f * pi radians\n", currentAnim->rotationSmuggle.begin / pi, currentAnim->rotationSmuggle.end / pi);
      }

      // if (player->GetDebug()) {
      //   SetRedDebugPilon(spatialState.position + currentAnim->originatingCommand.desiredDirection * 3.0f);
      //   SetYellowDebugPilon(currentAnim->originatingCommand.desiredLookAt);
      // }

      if (CastPlayer()->GetDebug() && Verbose()) {
        printf("|__");
        if (interruptAnim == e_InterruptAnim_ReQueue) {
          printf("[R]");
        } else if (interruptAnim == e_InterruptAnim_Bump) {
          printf("[B]");
        } else if (interruptAnim != e_InterruptAnim_None && interruptAnim != e_InterruptAnim_Switch) {
          printf("[I]");
        } else {
          printf("___");
        }
        printf("__ ");
        printf("%s\n", currentAnim->anim->GetName().c_str());
      }

      // decaying difficulty
      float animDiff = atof(currentAnim->anim->GetVariable("animdifficultyfactor").c_str());
      if (animDiff > decayingDifficultyFactor) decayingDifficultyFactor = animDiff;
      //if (player->GetDebug()) printf("difficulty: %f\n", decayingDifficultyFactor);

      // if we just requeued, for example, from movement to ballcontrol, there's no reason we can not immediately requeue to another ballcontrol again (next time). only apply the initial requeue delay on subsequent anims of the same type
      // (so we can have a fast ballcontrol -> ballcontrol requeue, but after that, use the initial delay)
      if (interruptAnim == e_InterruptAnim_ReQueue && previousAnim->functionType == currentAnim->functionType) {
        reQueueDelayFrames = initialReQueueDelayFrames; // don't try requeueing (some types of anims, see selectanim()) too often
      }

    }

  }
  reQueueDelayFrames = std::max(reQueueDelayFrames - 1, 0);

  if (CastPlayer()->GetDebug()) {
    //SetYellowDebugPilon(spatialState.position + spatialState.directionVec * spatialState.floatVelocity * 0.5);//Vector3(0, -2, 0).GetRotated2D(startAngle + spatialState.relBodyAngle));
    //SetGreenDebugPilon(spatialState.position + spatialState.directionVec * 2.0);//Vector3(0, -2, 0).GetRotated2D(startAngle + spatialState.relBodyAngle));
    //SetRedDebugPilon(spatialState.position + spatialState.movement);
    //SetBlueDebugPilon(spatialState.position + Vector3(0, -2, 0).GetRotated2D(spatialState.bodyAngle));
    //printf("%f\n", spatialState.floatVelocity);
  }

  interruptAnim = e_InterruptAnim_None;

  if (startPos.coords[2] != 0.f) {
    Log(e_FatalError, "Humanoid", "Process", "BWAAAAAH FLYING PLAYERS!! height: " + real_to_str(startPos.coords[2]));
  }

  float ballDistanceNow = (match->GetBall()->Predict(0).Get2D() - spatialState.position).GetLength();
  float ballDistanceFuture = (match->GetBall()->Predict(200).Get2D() - (spatialState.position + spatialState.movement * 0.2f)).GetLength();
  float lastTouchBias = CastPlayer()->GetLastTouchBias(1500);
  float oppLastTouchBias = match->GetTeam(abs(team->GetID() - 1))->GetLastTouchBias(240);

  const bool wallBlocking = team->GetController()->IsFreeKickWallBlocking(CastPlayer());
  if (!wallBlocking && CastPlayer() == match->GetDesignatedPossessionPlayer() &&
    (
      (lastTouchBias <= 0.01f && oppLastTouchBias <= 0.01f && currentAnim->functionType == e_FunctionType_Movement &&
       ballDistanceNow < 0.6f && ballDistanceFuture > 0.65f && ballDistanceFuture > ballDistanceNow) // 0.5 / 0.6

      ||

      (lastTouchBias <= 0.7f && CastPlayer()->HasPossession() && currentAnim->functionType == e_FunctionType_Trip && ballDistanceNow < 0.4f) // todo: only when triptype is 1 ?

    ) && match->GetBall()->Predict(0).coords[2] < 1.6f) {

    CastPlayer()->TriggerControlledBallCollision();
    //SetGreenDebugPilon(spatialState.position);
  }

  // ------------------------ EXPERIMENTAL ------------------------------------------------
  bool controlledBallCollision = CastPlayer()->IsControlledBallCollisionTriggered();
  if (controlledBallCollision) CastPlayer()->ResetControlledBallCollisionTrigger();
  if (enableControlledBallCollisions && !match->GetBallTouchDebug().disableControlledBallCollisions && controlledBallCollision && currentAnim->touchFrame == -1) {
    if (player->GetDebug()) printf("HIT: controlledcollision\n");
    Vector3 currentBallVec = match->GetBall()->GetMovement();
    radian nextBodyAngle = startAngle + currentAnim->anim->GetOutgoingAngle() + currentAnim->anim->GetOutgoingBodyAngle() + currentAnim->rotationSmuggle.end;

    radian xRot = 0;
    radian yRot = 0;
    Vector3 touchVec = GetTrapVector(match, CastPlayer(), nextStartPos, nextStartAngle, nextBodyAngle, CalculateOutgoingMovement(currentAnim->positions), currentAnim, currentAnim->frameNum, spatialState, decayingPositionOffset, xRot, yRot);
    if (currentAnim->originatingCommand.modifier & e_PlayerCommandModifier_KnockOn) {
      const float knockMult = match->GetBallTouchDebug().knockOnMultiplier;
      touchVec *= knockMult;
      if (knockMult > 1.35f) touchVec.coords[2] = std::min(touchVec.coords[2], 1.1f);
    }

    float bumpyRideBias = 0.0f;
    touchVec = touchVec * (1.0f - bumpyRideBias) + currentBallVec * bumpyRideBias;
    if (player->GetDebug() && bumpyRideBias > 0.01f) printf("bumpyridebias (controlledcollision): %f\n", bumpyRideBias);

    Match::LastTouchDebugInfo dbg;
    dbg.tick = match->GetIterations();
    dbg.playerId = player->GetID();
    dbg.wasControlledCollision = true;
    dbg.animName = currentAnim->anim ? currentAnim->anim->GetName() : "";
    dbg.functionType = (int)currentAnim->functionType;
    dbg.frameNum = currentAnim->frameNum;
    dbg.touchFrame = currentAnim->touchFrame;
    dbg.ballDistAtTouch = ballDistanceNow;
    dbg.actionSmuggleLength = currentAnim->actionSmuggle.GetLength();
    dbg.actionSmuggleOffsetLength = currentAnim->actionSmuggleOffset.GetLength();
    dbg.playerSpeed = spatialState.movement.GetLength();
    dbg.ballPos = match->GetBall()->Predict(0);
    dbg.touchPos = spatialState.position;
    match->RecordLastTouchDebug(dbg);

    match->GetBall()->Touch(touchVec);
    match->GetBall()->SetRotation(xRot, yRot, 0, 0.2f * (1.0f - bumpyRideBias)); // 0.9
    match->GetBall()->TriggerBallTouchSound(pow(NormalizedClamp(touchVec.GetLength(), 4.0f, 40.0f), 0.7f));

    team->SetLastTouchPlayer(CastPlayer(), GetTouchTypeForBodyPart(currentAnim->anim->GetVariable("touch_bodypart")));//, e_TouchType_Accidental);
    CastPlayer()->UpdatePossessionStats(false);
  }
  // ---------------------- / EXPERIMENTAL ------------------------------------------------

  if (currentAnim->touchFrame == currentAnim->frameNum) {

    Vector3 desiredBallPosition;
    blunted::static_pointer_cast<FootballAnimationExtension>(currentAnim->anim->GetExtension("football"))->GetTouchPos(currentAnim->touchFrame, desiredBallPosition);
    float desiredBallHeight = desiredBallPosition.coords[2];

    float touchableDistance = 0.4f;
    Vector3 ballDelta = match->GetBall()->Predict(0) - (currentAnim->touchPos + currentAnim->positionOffset);
    if (currentAnim->functionType == e_FunctionType_Deflect) {
      const bool isCatchAnim = !currentAnim->anim->GetVariable("outgoing_retain_state").empty();
      touchableDistance = isCatchAnim ? (0.34f + 0.22f * GetGoalkeeperSkill()) : (0.28f + 0.20f * GetGoalkeeperSkill());
      // Mirror GetBestCheatableAnimID: live Godot Arm IK covers upward reach up to ik_up_reach,
      // so don't drop the contact at touchFrame when the ball is within the clip's IK envelope.
      const float ikUpReach = (float)atof(currentAnim->anim->GetVariable("ik_up_reach").c_str());
      if (ikUpReach > 0.0f && ballDelta.coords[2] > 0.0f) {
        ballDelta.coords[2] = std::max(0.0f, ballDelta.coords[2] - ikUpReach);
      }
    }

    float fullBallDistance = ballDelta.GetLength();

    if (Verbose()) {
      // may not be 0 anymore because of variable ball timestep *update: no more var ball timestep
      if (fullBallDistance > 0.01f) printf("ballDistance: %f, touchableDistance: %f\n", fullBallDistance, touchableDistance);
      //match->GetBall()->Predict(1).Print();
      //match->GetBall()->Predict(10).Print();
      //currentAnim->touchPos.Print();
      // SetYellowDebugPilon((currentAnim->touchPos).Get2D());
      // SetGreenDebugPilon((currentAnim->touchPos + currentAnim->positionOffset).Get2D());
      // SetRedDebugPilon(match->GetBall()->Predict(0).Get2D());
    }

    if (currentAnim->anim->GetVariable("incoming_retain_state") != "") {
      fullBallDistance = 0.0f;
      touchableDistance = 1.0f;
    }

    float bumpyRideBias = fullBallDistance / touchableDistance;
    bumpyRideBias = clamp(bumpyRideBias - 0.001f, 0.0f, 1.0f);
    bumpyRideBias = curve(bumpyRideBias, 1.0f);
    bumpyRideBias = curve(bumpyRideBias, 0.5f);
    Vector3 currentBallVec = match->GetBall()->GetMovement();

    // Keeper foot distribution (#32): force the contact on the animation's touch frame even if the
    // falling ball is off the animation's ideal spot / height, so the existing kick clip still
    // strikes it.
    bool forceTouch = currentAnim->originatingCommand.touchInfo.forceTouch;
    if (forceTouch ||
        (fullBallDistance < touchableDistance &&
         fabs(desiredBallHeight - match->GetBall()->Predict(0).coords[2]) < 1.0f)) {

      Match::LastTouchDebugInfo dbg;
      dbg.tick = match->GetIterations();
      dbg.playerId = player->GetID();
      dbg.wasControlledCollision = false;
      dbg.animName = currentAnim->anim ? currentAnim->anim->GetName() : "";
      dbg.functionType = (int)currentAnim->functionType;
      dbg.frameNum = currentAnim->frameNum;
      dbg.touchFrame = currentAnim->touchFrame;
      dbg.ballDistAtTouch = fullBallDistance;
      dbg.actionSmuggleLength = currentAnim->actionSmuggle.GetLength();
      dbg.actionSmuggleOffsetLength = currentAnim->actionSmuggleOffset.GetLength();
      dbg.playerSpeed = spatialState.movement.GetLength();
      dbg.ballPos = match->GetBall()->Predict(0);
      dbg.touchPos = currentAnim->touchPos + currentAnim->positionOffset;
      match->RecordLastTouchDebug(dbg);

      radian nextBodyAngle = startAngle + currentAnim->anim->GetOutgoingAngle() + currentAnim->anim->GetOutgoingBodyAngle() + currentAnim->rotationSmuggle.end;

      if (currentAnim->functionType == e_FunctionType_Trap || (currentAnim->functionType == e_FunctionType_BallControl && CastPlayer()->HasPossession() == false)) {
        //printf("trap!\n");
        radian xRot = 0;
        radian yRot = 0;
        Vector3 touchVec = GetTrapVector(match, CastPlayer(), nextStartPos, nextStartAngle, nextBodyAngle, CalculateOutgoingMovement(currentAnim->positions), currentAnim, currentAnim->frameNum, spatialState, decayingPositionOffset, xRot, yRot);
        if (currentAnim->originatingCommand.modifier & e_PlayerCommandModifier_KnockOn) {
          const float knockMult = match->GetBallTouchDebug().knockOnMultiplier;
          touchVec *= knockMult;
          if (knockMult > 1.35f) touchVec.coords[2] = std::min(touchVec.coords[2], 1.1f);
        }

        touchVec = touchVec * (1.0f - bumpyRideBias) + currentBallVec * bumpyRideBias;
        if (player->GetDebug() && bumpyRideBias > 0.01f) printf("bumpyridebias (trap): %f\n", bumpyRideBias);

        match->GetBall()->Touch(touchVec);
        match->GetBall()->SetRotation(xRot, yRot, 0, 0.5f * (1.0f - bumpyRideBias));

        team->SetLastTouchPlayer(CastPlayer(), GetTouchTypeForBodyPart(currentAnim->anim->GetVariable("touch_bodypart")));
        CastPlayer()->UpdatePossessionStats(false);
      }

      else if (currentAnim->functionType == e_FunctionType_BallControl) {
        radian xRot = 0;
        radian yRot = 0;
        Vector3 touchVec = GetBallControlVector(match->GetBall(), CastPlayer(), nextStartPos, nextStartAngle, nextBodyAngle, CalculateOutgoingMovement(currentAnim->positions), currentAnim, currentAnim->frameNum, spatialState, decayingPositionOffset, xRot, yRot);
        if (currentAnim->originatingCommand.modifier & e_PlayerCommandModifier_KnockOn) {
          const float knockMult = match->GetBallTouchDebug().knockOnMultiplier;
          touchVec *= knockMult;
          if (knockMult > 1.35f) touchVec.coords[2] = std::min(touchVec.coords[2], 1.1f);
        }

        touchVec = touchVec * (1.0f - bumpyRideBias) + currentBallVec * bumpyRideBias;
        if (player->GetDebug() && bumpyRideBias > 0.01f) printf("bumpyridebias (ballcontrol): %f\n", bumpyRideBias);

        match->GetBall()->Touch(touchVec);
        match->GetBall()->SetRotation(xRot, yRot, 0, 0.6f * (1.0f - bumpyRideBias)); // 1.0

        team->SetLastTouchPlayer(CastPlayer(), GetTouchTypeForBodyPart(currentAnim->anim->GetVariable("touch_bodypart")));
        CastPlayer()->UpdatePossessionStats(false);
      }

      else if (currentAnim->functionType == e_FunctionType_ShortPass ||
               currentAnim->functionType == e_FunctionType_LongPass ||
               currentAnim->functionType == e_FunctionType_HighPass) {

        Vector3 ballDirection = currentAnim->originatingCommand.touchInfo.desiredDirection;
        float ballPower = currentAnim->originatingCommand.touchInfo.desiredPower;
        Player *targetPlayer = currentAnim->originatingCommand.touchInfo.targetPlayer;
        Vector3 inputDirection = currentAnim->originatingCommand.touchInfo.inputDirection;
        if (CastPlayer()->GetExternalController()) inputDirection = CastPlayer()->GetExternalController()->GetDirection();

        // A set-piece pass/cross (spec §6) is aimed by the taker: keep the planned direction and
        // power instead of the auto-assist refinement. In this pass branch only a set-piece pass
        // sets `useAimHeight` (a shot's plan never reaches a pass animation).
        bool setPiecePass = currentAnim->originatingCommand.touchInfo.useAimHeight;


        // refine/change target, if new target is close enough to old target

        if (!setPiecePass) {
          //targetPlayer = 0;//currentAnim->originatingCommand.touchInfo.targetPlayer;
          Vector3 tmpBallDirection = ballDirection;
          float tmpBallPower = ballPower;
          Player *tmpTargetPlayer = 0;
          if (currentAnim->originatingCommand.touchInfo.isLoftedThrough) {
            float ignoredDist = 0.0f;
            AI_GetLoftedThroughPass(CastPlayer(), inputDirection, currentAnim->originatingCommand.touchInfo.inputPower, currentAnim->originatingCommand.touchInfo.autoDirectionBias, currentAnim->originatingCommand.touchInfo.autoPowerBias, tmpBallDirection, tmpBallPower, tmpTargetPlayer, ignoredDist, currentAnim->originatingCommand.touchInfo.forcedTargetPlayer);
          } else if (currentAnim->originatingCommand.touchInfo.isFlankCross) {
            AI_GetFlankCross(CastPlayer(), inputDirection, currentAnim->originatingCommand.touchInfo.inputPower, tmpBallDirection, tmpBallPower, tmpTargetPlayer);
          } else {
            AI_GetPass(CastPlayer(), currentAnim->originatingCommand.desiredFunctionType, inputDirection, currentAnim->originatingCommand.touchInfo.inputPower, currentAnim->originatingCommand.touchInfo.autoDirectionBias, currentAnim->originatingCommand.touchInfo.autoPowerBias, tmpBallDirection, tmpBallPower, tmpTargetPlayer, currentAnim->originatingCommand.touchInfo.forcedTargetPlayer);
          }
          float maxDeviationAngle = 0.15f * pi;
          radian angleDiff = tmpBallDirection.Get2D().GetAngle2D(ballDirection.Get2D());
          if (fabs(angleDiff) <= maxDeviationAngle) {
            ballDirection = tmpBallDirection;
            ballPower = tmpBallPower;
            targetPlayer = tmpTargetPlayer;
          } else if (fabs(angleDiff) < 2.0f * maxDeviationAngle) {
            // get as close as possible
            float clampedAngleDiff = clamp(angleDiff, -maxDeviationAngle, maxDeviationAngle);
            //SetYellowDebugPilon(GetTouchPos() + ballDirection * 3);
            ballDirection = ballDirection.GetRotated2D(clampedAngleDiff);
            //SetGreenDebugPilon(GetTouchPos() + ballDirection * 3);

            if (tmpTargetPlayer != targetPlayer) {
              // if we can't make it to our refined target at all, just stick with original ballpower (think about refined target at ~180 deg, would be weird to pass forward with the power of that (unreachable) target)
              float refinedBias = NormalizedClamp(fabs(clampedAngleDiff), 0.0f, fabs(angleDiff));
              ballPower = ballPower * (1.0f - refinedBias) + tmpBallPower * refinedBias;
              targetPlayer = tmpTargetPlayer; // new, and removed line below
            } else {
              ballPower = tmpBallPower;
            }

          } // else: just stick to original
        }


        if (targetPlayer) team->SelectPlayer(targetPlayer);
        //if (targetPlayer) SetGreenDebugPilon(targetPlayer->GetPosition());

        // Pull live set-piece curl BEFORE pass fiddling so run-up curl never gets polluted by
        // random bodyTouchAngle curve.
        if (setPiecePass && match->GetSetPiecePresentation()) {
          currentAnim->originatingCommand.touchInfo.curl = clamp(
              match->GetSetPiecePresentation()->GetSetPieceCurl() * _default_SetPiece_CurlScale,
              -_default_SetPiece_CurlMax, _default_SetPiece_CurlMax);
        }

        const bool isFlankCross = !setPiecePass && currentAnim->originatingCommand.touchInfo.isFlankCross;
        const bool isChipPass = !setPiecePass && currentAnim->originatingCommand.touchInfo.useChipPassAnim;

        float zcurve = 0.0f;
        float passSpeedScale = (currentAnim->functionType == e_FunctionType_HighPass)
                                   ? 28.0f
                                   : ((currentAnim->functionType == e_FunctionType_LongPass) ? 28.0f : 26.0f);
        float passPowerFloor = (currentAnim->functionType == e_FunctionType_HighPass)
                                   ? 0.32f
                                   : ((currentAnim->functionType == e_FunctionType_LongPass) ? 0.28f : 0.38f);
        Vector3 touchVec = ballDirection * passSpeedScale * (ballPower + passPowerFloor);

        if (_PassFiddlingEnabled()) {
          //SetGreenDebugPilon(match->GetBall()->Predict(0).Get2D() + touchVec.Get2D() * 0.4f);

          touchVec = GetBestPossibleTouch(touchVec, currentAnim->functionType);

          // add subtle natural curve for realism (skip on set pieces, flank crosses, and chip lobs
          // which apply their own intentional spin)
          if (!setPiecePass && !isFlankCross && !isChipPass && currentAnim->originatingCommand.touchInfo.curl == 0.0f) {
            radian bodyTouchAngle = spatialState.bodyDirectionVec.GetAngle2D(touchVec) / pi;
            if (fabs(bodyTouchAngle) > 0.5f) bodyTouchAngle = (1.0f - fabs(bodyTouchAngle)) * signSide(bodyTouchAngle);
            bodyTouchAngle *= 2.0f;
            radian amount = bodyTouchAngle * 0.12f;
            if (currentAnim->functionType == e_FunctionType_HighPass) amount *= 0.35f;
            touchVec.Rotate2D(amount * 0.25f);
            zcurve = clamp(amount * -120.0f, -24.0f, 24.0f);
          }

          //SetRedDebugPilon(match->GetBall()->Predict(0).Get2D() + touchVec.Get2D() * 0.4f);
        }

        // set-piece pass/cross (spec §6): stick-Y planned a peak height (vertical launch from the
        // ballistics), and the accumulated stick curl bends the ball
        if (setPiecePass && currentAnim->originatingCommand.touchInfo.aimHeight > 0.0f) {
          float extraChargeLift = (currentAnim->functionType == e_FunctionType_HighPass) ? (clamp(ballPower, 0.0f, 1.0f) * 5.0f) : 0.0f;
          touchVec.coords[2] += std::sqrt(2.0f * _default_Shot_Gravity * currentAnim->originatingCommand.touchInfo.aimHeight) + extraChargeLift;
        }
        if (currentAnim->originatingCommand.touchInfo.curl != 0.0f) {
          float spCurl = currentAnim->originatingCommand.touchInfo.curl;
          if (setPiecePass) {
            // Free-kick / corner cross curl matches free-kick shot: launch along exact aimed
            // heading (no opposite aim-out kick rotation) and apply strong Magnus bend.
            float curlSpin = (currentAnim->functionType == e_FunctionType_HighPass)
                                 ? _default_SetPiece_CrossCurlSpin
                                 : _default_SetPiece_CurlSpin;
            zcurve = -spCurl * curlSpin;
          } else {
            if (currentAnim->functionType == e_FunctionType_HighPass) {
              touchVec.Rotate2D(spCurl * 0.12f);
            }
            zcurve = -spCurl * _default_SetPiece_CurlSpin;
          }
        } else if (isFlankCross) {
          // Natural foot-driven cross whip (right foot -> CCW / left bend -> inswinger from left
          // wing, outswinger from right wing; left foot mirrors). Mild aim-out keeps arrival on target.
          e_Foot kickFoot = currentAnim->anim->GetCurrentFoot();
          const std::string touchFootTag = currentAnim->anim->GetVariable("touchfoot");
          if (touchFootTag == "right") kickFoot = e_Foot_Right;
          else if (touchFootTag == "left") kickFoot = e_Foot_Left;
          const float crossCurlSign = (kickFoot == e_Foot_Left) ? 1.0f : -1.0f;
          touchVec.Rotate2D(crossCurlSign * 0.045f);
          zcurve = -crossCurlSign * _default_FlankCross_CurlSpin;
        }

        touchVec = touchVec * (1.0f - bumpyRideBias) + currentBallVec * bumpyRideBias;
        if (player->GetDebug() && bumpyRideBias > 0.01f) printf("bumpyridebias (pass): %f\n", bumpyRideBias);

        match->GetBall()->Touch(touchVec);
        match->GetBall()->TriggerBallTouchSound(std::pow(NormalizedClamp(touchVec.GetLength(), 4.0f, 35.0f), 0.7f));

        radian xRot = 0.0f;
        radian yRot = 0.0f;
        if (isChipPass) {
          // Authentic instep scoop backspin (~10 rad/s): floaty parachute arc over defenders
          // and soft braking bounce into the runner's stride.
          Vector3 dir2D = touchVec.Get2D().GetNormalized(ballDirection.Get2D().GetNormalized(Vector3(1.0f, 0.0f, 0.0f)));
          const float chipBackspin = 10.0f;
          xRot = -dir2D.coords[1] * chipBackspin;
          yRot = -dir2D.coords[0] * chipBackspin;
        } else {
          float forwardness = 4.5f;
          if (currentAnim->functionType == e_FunctionType_HighPass) {
            forwardness = -0.8f;
          } else if (touchVec.coords[2] > 1.8f) {
            // A popped-up one-touch ground pass is struck slightly underneath, not with heavy topspin
            // (heavy +67 rad/s topspin Magnus was pushing popped passes straight back down to the grass).
            float popBlend = NormalizedClamp(touchVec.coords[2], 1.8f, 3.2f);
            forwardness = 4.5f * (1.0f - popBlend) + (-0.4f) * popBlend;
          }
          xRot = touchVec.GetNormalized(0).coords[1] * (clamp(touchVec.GetLength(), 0.0f, 15.0f) * forwardness);
          yRot = touchVec.GetNormalized(0).coords[0] * (clamp(touchVec.GetLength(), 0.0f, 15.0f) * forwardness);
        }
        float passRotBias = (setPiecePass && currentAnim->originatingCommand.touchInfo.curl != 0.0f) ? 0.95f : 0.9f;
        match->GetBall()->SetRotation(xRot, yRot, zcurve, passRotBias * (1.0f - bumpyRideBias));

        team->SetLastTouchPlayer(CastPlayer(), GetTouchTypeForBodyPart(currentAnim->anim->GetVariable("touch_bodypart")));
        CastPlayer()->UpdatePossessionStats(false);
        if (targetPlayer) targetPlayer->UpdatePossessionStats(false);
      }

      else if (currentAnim->functionType == e_FunctionType_Shot) {

        // alter direction, if neeeded
        Vector3 ballDirection = currentAnim->originatingCommand.touchInfo.desiredDirection;
        Vector3 inputDirection = currentAnim->originatingCommand.touchInfo.inputDirection;
        if (CastPlayer()->GetExternalController()) inputDirection = CastPlayer()->GetExternalController()->GetDirection();
        Vector3 ballDirectionAltered = AI_GetShotDirection(CastPlayer(), inputDirection, currentAnim->originatingCommand.touchInfo.autoDirectionBias);

        float maxDeviationAngle = 0.1f * pi;
        radian angleDiff = ballDirectionAltered.Get2D().GetAngle2D(ballDirection.Get2D());
        if (fabs(angleDiff) > maxDeviationAngle) {
          // get as close as possible
          float clampedAngleDiff = clamp(angleDiff, -maxDeviationAngle, maxDeviationAngle);
          //SetYellowDebugPilon(GetTouchPos() + ballDirection * 3);
          ballDirection = ballDirection.GetRotated2D(clampedAngleDiff);
          //SetGreenDebugPilon(GetTouchPos() + ballDirection * 3);
        } else {
          ballDirection = ballDirectionAltered;
        }

        if (currentAnim->originatingCommand.touchInfo.shotType == e_ShotType_Curl) {
          const int touchedSpv = atoi(currentAnim->anim->GetVariable("specialvar2").c_str());
          lastCurlWasMixamo = (touchedSpv == 5);
          // Apply the live kick-frame assisted direction for human players so late stick/key
          // adjustments steer curled finesse shots cleanly into the aimed corner, while keeping
          // the spin sign physically consistent with the kicking foot's inside-of-foot animation
          // (right foot -> CCW / bend left -> curl = -1; left foot -> CW / bend right -> curl = +1).
          if (CastPlayer()->GetExternalController()) {
            currentAnim->originatingCommand.touchInfo.desiredDirection = ballDirection;
          }
          const std::string touchFootTag = currentAnim->anim->GetVariable("touchfoot");
          if (touchFootTag == "right") {
            currentAnim->originatingCommand.touchInfo.curl = -1.0f;
          } else if (touchFootTag == "left") {
            currentAnim->originatingCommand.touchInfo.curl = 1.0f;
          } else {
            Vector3 curFrom = match->GetBall()->Predict(0);
            int teamSide = team->GetSide();
            float curLat = setpiecelogic::CalculateAimLateral(curFrom.coords[0], curFrom.coords[1], ballDirection.coords[0], ballDirection.coords[1], teamSide);
            float latRef = (fabs(curLat) > 0.05f) ? curLat : curFrom.coords[1];
            currentAnim->originatingCommand.touchInfo.curl = (float)(-teamSide * signSide(latRef));
          }
        } else if (CastPlayer()->GetExternalController() &&
                   !currentAnim->originatingCommand.touchInfo.useAimTarget &&
                   !currentAnim->originatingCommand.touchInfo.useSetPieceLaunch &&
                   (currentAnim->originatingCommand.touchInfo.shotType == e_ShotType_Normal ||
                    currentAnim->originatingCommand.touchInfo.shotType == e_ShotType_Chip)) {
          // Normal & chip shot tuning: apply live kick-frame assisted direction for human players,
          // matching the responsiveness of curled shots.
          currentAnim->originatingCommand.touchInfo.desiredDirection = ballDirection;
        } else if (currentAnim->originatingCommand.touchInfo.useSetPieceLaunch &&
                   match->GetSetPiecePresentation()) {
          // Free-kick curl: pull the live stick curl accumulated during the run-up
          // right up to the exact boot-to-ball contact frame!
          currentAnim->originatingCommand.touchInfo.curl = clamp(
              match->GetSetPiecePresentation()->GetSetPieceCurl() * _default_SetPiece_CurlScale,
              -_default_SetPiece_CurlMax, _default_SetPiece_CurlMax);
        }

        radian xRot = 0;
        radian yRot = 0;
        radian zRot = 0;
        Vector3 touchVec = GetShotVector(match, CastPlayer(), nextStartPos, nextStartAngle, nextBodyAngle, CalculateOutgoingMovement(currentAnim->positions), currentAnim, currentAnim->frameNum, spatialState, decayingPositionOffset, xRot, yRot, zRot, currentAnim->originatingCommand.touchInfo.autoDirectionBias);

        touchVec = touchVec * (1.0f - bumpyRideBias) + currentBallVec * bumpyRideBias;
        if (player->GetDebug() && bumpyRideBias > 0.01f) printf("bumpyridebias (shot): %f\n", bumpyRideBias);

        match->GetBall()->Touch(touchVec);
        float shotRotBias = (currentAnim->originatingCommand.touchInfo.curl != 0.0f) ? 0.95f : 0.80f;
        match->GetBall()->SetRotation(xRot, yRot, zRot, shotRotBias * (1.0f - bumpyRideBias));
        match->GetBall()->TriggerBallTouchSound(pow(NormalizedClamp(touchVec.GetLength(), 4.0f, 35.0f), 0.7f));

        team->SetLastTouchPlayer(CastPlayer(), GetTouchTypeForBodyPart(currentAnim->anim->GetVariable("touch_bodypart")));
        match->GetMatchData()->AddShot(team->GetID());
      }

      else if (currentAnim->functionType == e_FunctionType_Interfere) {
        radian xRot = 0;
        radian yRot = 0;
        Vector3 touchVec = GetTrapVector(match, CastPlayer(), nextStartPos, nextStartAngle, nextBodyAngle, CalculateOutgoingMovement(currentAnim->positions), currentAnim, currentAnim->frameNum, spatialState, decayingPositionOffset, xRot, yRot);
        touchVec = touchVec * 0.5f + (match->GetBall()->Predict(0).Get2D() - spatialState.position).GetNormalized() * 4.0f + Vector3(0, 0, random(0.5f, 1.5f)); // was 1 .. 6

        touchVec = touchVec * (1.0f - bumpyRideBias) + currentBallVec * bumpyRideBias;
        if (player->GetDebug() && bumpyRideBias > 0.01f) printf("bumpyridebias (interfere): %f\n", bumpyRideBias);

        match->GetBall()->Touch(touchVec);
        match->GetBall()->SetRotation(xRot, yRot, 0.0f, 0.3f * (1.0f - bumpyRideBias));
        team->SetLastTouchPlayer(CastPlayer(), e_TouchType_Accidental); // it's not truly accidental, but the resulting direction somewhat is, so goalies may fetch these balls
      }

      else if (currentAnim->functionType == e_FunctionType_Deflect) {
        bool canRetain = true; // can we grab hold of the ball?
        if (currentAnim->anim->GetVariable("outgoing_retain_state").compare("") == 0) canRetain = false; // not the right anim, hopeless!
        if (match->GetBallRetainer() != 0) canRetain = false; // somebody is already holding the ball :( (dafuq, this should not happen, right?)

        const Vector3 ballPos = match->GetBall()->Predict(0);
        // Hard football rule: goalkeeper may NEVER play the ball with hands (neither catch nor parry)
        // outside his own penalty area.
        const bool ballInBox =
            (fabs(ballPos.coords[1]) <= keeperBoxHalfWidth) &&
            (ballPos.coords[0] * -team->GetSide() <= -pitchHalfW + keeperBoxDepth);
        if (!ballInBox) {
          canRetain = false;
        } else {
        const Vector3 vIn = match->GetBall()->GetMovement();
        const float shotSpeed = vIn.GetLength();
        const float gkSkill = clamp(GetGoalkeeperSkill(), 0.15f, 1.0f);

        // --- 1. Physical contact firmness & impulse budget (KeeperDeflection model) ---
        int ikZone = 3;
        float primaryStretch = 0.90f;
        bool usedTopHand = false;
        auto itLS = nodeMap.find("left_shoulder");
        auto itRS = nodeMap.find("right_shoulder");
        auto itLE = nodeMap.find("left_elbow");
        auto itRE = nodeMap.find("right_elbow");
        if (itLS != nodeMap.end() && itRS != nodeMap.end() && itLE != nodeMap.end() && itRE != nodeMap.end()) {
          const Vector3 shL = itLS->second->GetDerivedPosition();
          const Vector3 shR = itRS->second->GetDerivedPosition();
          const Vector3 palmL = itLE->second->GetDerivedPosition() + itLE->second->GetDerivedRotation() * Vector3(0.0f, 0.0f, -0.35f);
          const Vector3 palmR = itRE->second->GetDerivedPosition() + itRE->second->GetDerivedRotation() * Vector3(0.0f, 0.0f, -0.35f);
          const float dL = (ballPos - palmL).GetLength();
          const float dR = (ballPos - palmR).GetLength();
          const float shDistL = (ballPos - shL).GetLength();
          const float shDistR = (ballPos - shR).GetLength();
          const float armLen = 0.57f;
          const float stretchL = shDistL / armLen;
          const float stretchR = shDistR / armLen;
          const float maxStretch = std::max(stretchL, stretchR);
          const float minStretch = std::min(stretchL, stretchR);
          const float palmSpread = std::fabs(dL - dR);
          if (currentAnim->anim->GetVariable("outgoing_retain_state") != "" ||
              (maxStretch <= 1.02f && palmSpread < 0.28f)) {
            ikZone = 1;
            primaryStretch = maxStretch;
          } else if (maxStretch <= 1.16f && palmSpread < 0.45f) {
            ikZone = 2;
            primaryStretch = minStretch;
          } else {
            ikZone = 3;
            const bool upperIsLeft = shL.coords[2] >= shR.coords[2];
            usedTopHand = (ballPos.coords[2] >= 1.15f);
            primaryStretch = usedTopHand ? (upperIsLeft ? stretchL : stretchR) : minStretch;
          }
        }

        const float handSupport = (ikZone == 1) ? 1.00f : ((ikZone == 2) ? 0.76f : 0.56f);
        // Full palm firmness across the normal C++ animation-smuggle window (IK closes the visual gap);
        // only lose firmness on extreme fingertip stretches (> 45% of touchableDistance).
        const float gapFrac = clamp(fullBallDistance / std::max(0.05f, touchableDistance), 0.0f, 1.0f);
        const float contactQ = 1.0f - clamp((gapFrac - 0.45f) / 0.55f, 0.0f, 1.0f) * 0.52f;
        const float leverage = 1.0f - clamp((primaryStretch - 0.88f) / 0.28f, 0.0f, 1.0f) * 0.34f;
        const float skillScale = 0.56f + 0.64f * gkSkill;
        const float impulseBudget = 39.0f * handSupport * contactQ * leverage * skillScale;

        float veloDifficulty = NormalizedClamp((vIn - player->GetMovement()).GetLength(), 0.0f, 40.0f);
        float reactionDifficulty = 0.0f;
        Player *lastTouchPlayer = match->GetTeam(abs(team->GetID() - 1))->GetLastTouchPlayer();
        if (lastTouchPlayer) {
          reactionDifficulty =
              std::pow(lastTouchPlayer->GetLastTouchBias(
                           1200 - player->GetStat("physical_reaction") * 400),
                       0.6f);
        }
        float retainThreshold = 0.7f - gkSkill * 0.4f;
        // Strict visual invariant: SelectAnim already routes hard/corner shots to parry/dive/block clips
        // (outgoing_retain_state == ""). Whenever a catch clip IS playing inside the box, always retain
        // the ball cleanly so the keeper never finishes hugging thin air while the ball bounces away.
        (void)veloDifficulty;
        (void)reactionDifficulty;
        (void)retainThreshold;
        if (Verbose()) printf("deflect: impulseBudget: %f, shotSpeed: %f, canRetain: %i\n", impulseBudget, shotSpeed, canRetain ? 1 : 0);

        if (canRetain) {
          match->SetBallRetainer(CastPlayer());
        } else {
          // --- 2. Hybrid Tactical Deflection + Glove Power-Through ---
          // Goal-frame coordinates: intoGoal = +side along pitch X, lat = pitch Y (+-3.7m posts), z = height (2.5m bar).
          const float side = (float)team->GetSide(); // -1 for left goal, +1 for right goal
          const float goalLineCoord = pitchHalfW;
          const float goalHalfW = 3.7f;
          const float goalHeight = 2.5f;
          const float gravity = 9.81f;

          const float posInto = ballPos.coords[0] * side;
          const float posLat = ballPos.coords[1];
          const float posZ = ballPos.coords[2];
          const float vInInto = vIn.coords[0] * side;
          const float vInLat = vIn.coords[1];
          const float vInZ = vIn.coords[2];
          const Vector3 vInLocal(posLat, vInInto, vInZ); // only for magnitude helpers below
          (void)vInLocal;
          const Vector3 vInG(vInLat, vInInto, vInZ);

          const float distToLine = std::max(0.18f, goalLineCoord - posInto);
          const float tPredict = (vInInto > 3.0f) ? clamp(distToLine / vInInto, 0.0f, 0.45f) : 0.0f;
          const int tPredict_ms = (int)std::round(tPredict * 100.0f) * 10;
          const Vector3 curvedFuturePos = (tPredict_ms >= 20) ? match->GetBall()->Predict(tPredict_ms) : ballPos;
          const float goalCrossLat = curvedFuturePos.coords[1];

          // Physically consistent deflection flank:
          // On angled / curled shots across goal (|vInLat| >= 2.8 m/s), lateral momentum carries the ball
          // ONWARD in the direction of vInLat (into the far flank / past the far post), never reversing back
          // toward the flank the shot came from — except on a true near-post shot aimed at the opposite post.
          float sideSign = (goalCrossLat >= 0.0f) ? 1.0f : -1.0f;
          if (std::fabs(vInLat) >= 2.8f) {
            const float travelSign = (vInLat >= 0.0f) ? 1.0f : -1.0f;
            const bool trueNearPostShot = (goalCrossLat * travelSign < -1.6f) && (posLat * travelSign < -1.1f);
            sideSign = trueNearPostShot ? -travelSign : travelSign;
          } else if (std::fabs(goalCrossLat) < 0.25f) {
            sideSign = (std::fabs(vInLat) >= 0.25f) ? ((vInLat >= 0.0f) ? 1.0f : -1.0f)
                                                    : ((posLat >= 0.0f) ? 1.0f : -1.0f);
          }
          const float carryLat = std::max(0.0f, vInLat * sideSign);

          // Candidate A: Safe Parry Wide (out of goal & onward into the wide flank, preserving lateral carry)
          const Vector3 vParryWide(
              sideSign * clamp(std::max(5.5f + shotSpeed * 0.14f, carryLat * 0.85f + 3.0f), 5.5f, 14.0f),
              -clamp(3.2f + shotSpeed * 0.12f - carryLat * 0.35f, 1.0f, 6.2f),
              clamp(2.3f + shotSpeed * 0.08f, 2.2f, 5.0f));
          const float costParry = (vParryWide - vInG).GetLength();

          // Candidate B: Tip Over Crossbar (corner) — ONLY for genuinely high shots near/under the bar!
          const bool canTipPastLine = (vInInto > 2.5f && posInto < goalLineCoord - 0.08f);
          const bool highEnoughForBar = (posZ >= 1.65f) || (posZ >= 1.35f && vInZ > 2.5f);
          const float vyTipOver = std::max(6.5f, vInInto * 0.62f);
          const float tGlOver = distToLine / vyTipOver;
          const float vzTipOver = clamp((goalHeight + 0.30f - posZ + 0.5f * gravity * tGlOver * tGlOver) / tGlOver, 3.8f, 18.0f);
          const Vector3 vTipOver(vInLat * 0.78f + sideSign * 1.6f, vyTipOver, vzTipOver);
          const float costTipOver = (canTipPastLine && highEnoughForBar) ? (vTipOver - vInG).GetLength() : 999.0f;

          // Candidate C: Tip Wide Past Post (corner) — when ball is wide or headed wide toward a post!
          const float vyTipWide = std::max(6.0f, vInInto * 0.54f);
          const float tGlWide = distToLine / vyTipWide;
          const float xClear = sideSign * (goalHalfW + 0.38f);
          const float vxTipWide = clamp((xClear - posLat) / tGlWide, -18.5f, 18.5f);
          const Vector3 vTipWide(vxTipWide, vyTipWide, clamp(std::max(1.8f, vInZ * 0.45f + 1.5f), 1.5f, 6.2f));
          const bool wideTarget = (std::fabs(goalCrossLat) >= 1.35f || std::fabs(posLat) >= 1.35f);
          const float costTipWide = (canTipPastLine && wideTarget) ? (vTipWide - vInG).GetLength() : 999.0f;

          // Candidate D: Hard Rebound (emergency stop back out into box, keeping lateral carry)
          const Vector3 vRebound(
              vInLat * 0.48f + sideSign * 2.4f,
              -clamp(2.2f + shotSpeed * 0.08f - carryLat * 0.18f, 1.0f, 4.8f),
              clamp(2.4f + shotSpeed * 0.07f, 2.2f, 4.8f));
          const float costRebound = (vRebound - vInG).GetLength();

          const bool preferTipOver = (posZ >= 1.60f) || (usedTopHand && posZ >= 1.55f);
          const float overScore = costTipOver - (preferTipOver ? 4.8f : 0.0f);
          const float wideScore = costTipWide - (((std::fabs(goalCrossLat) >= 1.85f || std::fabs(posLat) >= 1.95f) && posZ < 1.55f) ? 2.6f : 0.0f);
          const Vector3 bestTipV = (overScore <= wideScore) ? vTipOver : vTipWide;
          const float bestTipCost = (overScore <= wideScore) ? costTipOver : costTipWide;

          Vector3 vOutG = vParryWide;
          if (ikZone <= 2 && !(posZ >= 1.95f && ikZone >= 2) && impulseBudget >= costParry * 0.96f) {
            vOutG = vParryWide;
          } else if (bestTipCost <= impulseBudget * 1.04f) {
            vOutG = bestTipV;
          } else if (costRebound <= impulseBudget * 1.04f) {
            vOutG = vRebound;
          } else {
            // Glove power-through: apply exact partial impulse budget so rocket shots bend off fingertips
            const Vector3 attemptV = (bestTipCost <= costRebound) ? bestTipV : vRebound;
            Vector3 dv = attemptV - vInG;
            const float dvLen = dv.GetLength();
            if (dvLen > impulseBudget && dvLen > 1e-4f) {
              dv *= (impulseBudget / dvLen);
            }
            vOutG = vInG + dv;
          }

          // Convert back to world coordinates (world X = intoGoal * side, world Y = lat, world Z = z)
          Vector3 touchVec(vOutG.coords[1] * side, vOutG.coords[0], vOutG.coords[2]);
          if (Verbose() && bumpyRideBias > 0.01f) printf("bumpyridebias (deflect): %f\n", bumpyRideBias);

          match->GetBall()->Touch(touchVec);
          match->GetBall()->TriggerBallTouchSound(std::pow(NormalizedClamp((touchVec - vIn).GetLength(), 4.0f, 36.0f), 0.7f));
          // Latex glove contact damps most of the incoming curl spin so the parry doesn't boomerang back.
          match->GetBall()->SetRotation(0, 0, 0, 0.72f);
        }
        team->SetLastTouchPlayer(CastPlayer(), e_TouchType_Accidental);
        } // end if (ballInBox)
      }

      else if (currentAnim->functionType == e_FunctionType_Sliding) {
        Vector3 touchVec = GetVectorFromString(currentAnim->anim->GetVariable("balldirection")).GetRotated2D(spatialState.angle);
        touchVec = touchVec * 6.0f + match->GetBall()->GetMovement() * -0.28f;
        touchVec += Vector3(0, 0, 6);

        touchVec = touchVec * (1.0f - bumpyRideBias) + currentBallVec * bumpyRideBias;
        if (player->GetDebug() && bumpyRideBias > 0.01f) printf("bumpyridebias (sliding): %f\n", bumpyRideBias);

        match->GetBall()->Touch(touchVec);

        team->SetLastTouchPlayer(CastPlayer(), e_TouchType_Accidental);
      }

    }
  }

  if (match->GetBallRetainer() == player) {
    const int dropFrame = atoi(currentAnim->anim->GetVariable("drop_frame").c_str());
    const bool pastDropFrame = (dropFrame > 0 && currentAnim->frameNum >= dropFrame);
    if (!pastDropFrame &&
        ((currentAnim->touchFrame <= currentAnim->frameNum && currentAnim->anim->GetVariable("outgoing_retain_state") != "") ||
         (currentAnim->touchFrame >  currentAnim->frameNum && currentAnim->anim->GetVariable("incoming_retain_state") != "") ||
         (currentAnim->anim->GetVariable("incoming_retain_state") != "" && currentAnim->anim->GetVariable("outgoing_retain_state") != ""))) {
      // find body part the ball is stuck to (superglue powers)
      NodeMap::iterator iter = nodeMap.find(currentAnim->anim->GetVariable("outgoing_retain_state"));
      if (iter == nodeMap.end()) iter = nodeMap.find(currentAnim->anim->GetVariable("incoming_retain_state"));
      assert(iter != nodeMap.end());
      blunted::IntrusivePtr<Node> bodyPart = iter->second;
      match->GetBall()->Touch(Vector3(0));
      match->GetBall()->SetRotation(0, 0, 0, 1.0);
      match->GetBall()->SetPosition(bodyPart->GetDerivedPosition() + bodyPart->GetDerivedRotation() * Vector3(0, 0, -0.36f));
      team->SetLastTouchPlayer(CastPlayer(), e_TouchType_Intentional_Nonkicked);
    } else {
      // no longer retaining
      if (pastDropFrame && currentAnim->touchFrame > dropFrame) {
        // Drop-kick hand release: drop the ball gently forward so it bounces off the turf onto the kicking instep at touchFrame.
        const float dt = std::max(0.15f, (float)(currentAnim->touchFrame - dropFrame) * 0.01f);
        const Vector3 curBallPos = match->GetBall()->Predict(0);
        Vector3 animTouchPos;
        blunted::static_pointer_cast<FootballAnimationExtension>(currentAnim->anim->GetExtension("football"))->GetTouchPos(currentAnim->touchFrame, animTouchPos);
        const Vector3 kickTarget = startPos + animTouchPos.GetRotated2D(startAngle + currentAnim->rotationSmuggle.end) + currentAnim->positionOffset;
        Vector3 dropVel = (kickTarget - curBallPos).Get2D() / dt;
        const float hSpeed = dropVel.GetLength();
        if (hSpeed > 3.5f) dropVel *= (3.5f / hSpeed);
        dropVel.coords[2] = -0.35f;
        match->SetBallRetainer(0);
        match->GetBall()->Touch(dropVel);
        match->GetBall()->SetRotation(0, 0, 0, 0.8f);
      } else {
        match->SetBallRetainer(0);
      }
    }
  }


  // action smuggle

  // start with +1, because we want to influence the first frame as well
  // as for finishing, finish with frameBias = 1.0, even if the last frame is 'spiritually' the one-to-last, since the first frame of the next anim is actually 'same-tempered' as the current anim's last frame.
  // however, it works best to have all values 'done' at this one-to-last frame, so the next anim can read out these correct (new starting) values.
  float frameBias = (currentAnim->frameNum + 1) / (float)(currentAnim->anim->GetEffectiveFrameCount() + 1);

  if (currentAnim->touchFrame != -1 && currentAnim->frameNum <= currentAnim->touchFrame) {
    // linear version *outdated*
    // spatialState.actionSmuggleMovement = currentAnim->actionSmuggle / (float)(currentAnim->touchFrame - 1.0f);
    // currentAnim->actionSmuggleOffset += spatialState.actionSmuggleMovement;

    // smooth version
    assert(currentAnim->touchFrame > 0.0f);
    float value =
        std::cos((currentAnim->frameNum / (float)(currentAnim->touchFrame + 1) -
                  0.5f) *
                 pi * 2.0f) +
        1.0f;
    //if (player->GetDebug()) printf("cos: %f\n", value);
    // add some linearity
    value = value * 0.1f + 0.9f;
    spatialState.actionSmuggleMovement = (currentAnim->actionSmuggle / (float)(currentAnim->touchFrame + 1)) * value * 100.0f;
    currentAnim->actionSmuggleOffset += spatialState.actionSmuggleMovement / 100.0f;

  } else {
    spatialState.actionSmuggleMovement = Vector3(0);
  }


  // movement smuggle

  if (currentAnim->touchFrame == -1 && currentAnim->frameNum <= currentAnim->anim->GetEffectiveFrameCount()) { // omit one frame, or balltouch will be influenced because of velo
    // linear version *outdated*
    // spatialState.movementSmuggleMovement = currentAnim->movementSmuggle / (float)(currentAnim->anim->GetEffectiveFrameCount());
    // currentAnim->movementSmuggleOffset += spatialState.movementSmuggleMovement;

    // smooth version
    float value =
        std::cos((currentAnim->frameNum /
                      (float)(currentAnim->anim->GetEffectiveFrameCount() + 1) -
                  0.5f) *
                 pi * 2.0f) +
        1.0f;
    //if (player->GetDebug()) printf("cos: %f\n", value);
    // add some linearity
    value = value * 0.1f + 0.9f;
    spatialState.movementSmuggleMovement = (currentAnim->movementSmuggle / (float)(currentAnim->anim->GetEffectiveFrameCount() + 1)) * value * 100.0f;
    currentAnim->movementSmuggleOffset += spatialState.movementSmuggleMovement / 100.0f;
  } else {
    spatialState.movementSmuggleMovement = Vector3(0);
  }


  // rotation smuggle

  int beginRotationFrameCount = 16; // after this amount of frames, be ready with 'ease-in' rotation smuggle
  const bool smoothKeeperDistTurn =
      !currentAnim->anim->GetVariable("incoming_retain_state").empty() &&
      (currentAnim->functionType == e_FunctionType_ShortPass ||
       currentAnim->functionType == e_FunctionType_HighPass) &&
      fabs(currentAnim->rotationSmuggle.begin) > 0.15f * pi;
  if (smoothKeeperDistTurn) {
    // Give larger keeper distribution pivots (up to 180 deg) a smooth athletic turn window
    // during early windup, finishing well before ball drop or release swing.
    const int dropFrame = atoi(currentAnim->anim->GetVariable("drop_frame").c_str());
    const int maxTurnWindow = (dropFrame > 16) ? (dropFrame - 8) : std::max(16, currentAnim->touchFrame - 14);
    const int desiredTurnFrames = (int)std::round((fabs(currentAnim->rotationSmuggle.begin) / (0.5f * pi)) * 28.0f);
    beginRotationFrameCount = clamp(desiredTurnFrames, 16, std::max(16, std::min(46, maxTurnWindow)));
  }
  float cappedFrameBias = std::min(1.0f, (currentAnim->frameNum + 1) / (float)std::min(beginRotationFrameCount, currentAnim->anim->GetEffectiveFrameCount() + 1));
  float beginFrameBias = cappedFrameBias;
  float endFrameBias = cappedFrameBias;
  if (currentAnim->touchFrame != -1) {
    // beginFrameBias ranges from 0 to 1 during frame 0 to (touchframe OR beginRotationFrameCount) (depending on which comes first)
    beginFrameBias = std::min(1.0f, (currentAnim->frameNum + 1) / (float)std::min(beginRotationFrameCount, currentAnim->touchFrame + 1));
    if (smoothKeeperDistTurn) {
      beginFrameBias = beginFrameBias * beginFrameBias * (3.0f - 2.0f * beginFrameBias);
    }
    if (!allowPreTouchRotationSmuggle) {
      if (currentAnim->frameNum > currentAnim->touchFrame) {
        // end rotation smuggle starts after touch
        endFrameBias = (currentAnim->frameNum - currentAnim->touchFrame) / (float)(currentAnim->anim->GetEffectiveFrameCount() - currentAnim->touchFrame);
      } else {
        // no smuggle before touch
        endFrameBias = 0.0f;
      }
    }
  }
  currentAnim->rotationSmuggleOffset = currentAnim->rotationSmuggle.begin * (1.0f - beginFrameBias) +
                                       currentAnim->rotationSmuggle.end   * endFrameBias;


  // ballretainer should not get out of 16 meter box

  if (match->GetBallRetainer() == player && CastPlayer()->GetFormationEntry().role == e_PlayerRole_GK && (match->IsInSetPiece() == false && match->IsInPlay() == true)) {
    if (match->GetBall()->Predict(0).coords[1] > keeperBoxHalfWidth) {
      OffsetPosition(Vector3(0, clamp(keeperBoxHalfWidth - match->GetBall()->Predict(0).coords[1], -0.5f, 0.5f), 0) * 0.3f);
    }
    if (match->GetBall()->Predict(0).coords[1] < -keeperBoxHalfWidth) {
      OffsetPosition(Vector3(0, clamp(-keeperBoxHalfWidth - match->GetBall()->Predict(0).coords[1], -0.5f, 0.5f), 0) * 0.3f);
    }
    if (match->GetBall()->Predict(0).coords[0] * -team->GetSide() > -pitchHalfW + keeperBoxDepth) {
      OffsetPosition(Vector3(clamp((-pitchHalfW + keeperBoxDepth) - match->GetBall()->Predict(0).coords[0] * -team->GetSide(), -0.5f, 0.5f), 0, 0) * -team->GetSide() * 0.3f);
    }
    if (match->GetBall()->Predict(0).coords[0] * -team->GetSide() < -pitchHalfW + 0.1f) {
      OffsetPosition(Vector3(clamp((-pitchHalfW + 0.1f) - match->GetBall()->Predict(0).coords[0] * -team->GetSide(), -0.5f, 0.5f), 0, 0) * -team->GetSide() * 0.4f);
    }
  }


  // next frame

  animApplyBuffer.frameNum = currentAnim->frameNum;

  if (currentAnim->positions.size() > (unsigned int)currentAnim->frameNum) {
    //printf("size: %i\n", currentAnim->positions.size());
    animApplyBuffer.position = startPos + currentAnim->positions.at(currentAnim->frameNum) + currentAnim->actionSmuggleOffset + currentAnim->actionSmuggleSustainOffset + currentAnim->movementSmuggleOffset;
    animApplyBuffer.orientation = startAngle + currentAnim->rotationSmuggleOffset;
    //if (player->GetDebug()) printf("orient: %f, forced: %f, previousOrient: %f, timeDiff: %i\n", desiredOrientation, enforcedOrientation, previousAnimApplyBuffer.orientation, match->GetTimeSincePreviousProcess_ms());
    animApplyBuffer.noPos = true;
  } else {
    if (CastPlayer()->GetDebug()) printf("ERROR: %u, %u (%s)\n", (unsigned int)currentAnim->positions.size(), (unsigned int)currentAnim->frameNum, currentAnim->anim->GetName().c_str());
    animApplyBuffer.position = startPos + currentAnim->actionSmuggleOffset + currentAnim->actionSmuggleSustainOffset + currentAnim->movementSmuggleOffset;
    animApplyBuffer.orientation = startAngle;
    animApplyBuffer.noPos = false;
  }

  if (currentAnim->functionType == e_FunctionType_Special &&
      currentAnim->originatingCommand.useSpecialVar1 &&
      currentAnim->originatingCommand.specialVar1 == freeKickWallJumpSpecialVar1 &&
      currentAnim->frameNum >= 26 && currentAnim->frameNum <= 68) {
    // Authentic athletic wall jump arc (~48cm total pelvic rise, ~38cm boot clearance above turf)
    // so driven under-wall shots zip cleanly beneath the jumping wall's boots on real 3D AABBs.
    float u = clamp((currentAnim->frameNum - 26.0f) / 42.0f, 0.0f, 1.0f);
    animApplyBuffer.position.coords[2] += 0.24f * std::sin(u * pi);
  }

  animApplyBuffer.offsets = offsets;
}

void Humanoid::CalculateGeomOffsets() {
  SetOffset("middle", 0.0, QUATERNION_IDENTITY);
  SetOffset("neck", 0.0, QUATERNION_IDENTITY);
  SetOffset("left_thigh", 0.0, QUATERNION_IDENTITY);
  SetOffset("right_thigh", 0.0, QUATERNION_IDENTITY);
  SetOffset("left_knee", 0.0, QUATERNION_IDENTITY);
  SetOffset("right_knee", 0.0, QUATERNION_IDENTITY);
  SetOffset("left_ankle", 0.0, QUATERNION_IDENTITY);
  SetOffset("right_ankle", 0.0, QUATERNION_IDENTITY);
  SetOffset("left_shoulder", 0.0, QUATERNION_IDENTITY);
  SetOffset("right_shoulder", 0.0, QUATERNION_IDENTITY);
  SetOffset("left_elbow", 0.0, QUATERNION_IDENTITY);
  SetOffset("right_elbow", 0.0, QUATERNION_IDENTITY);
  SetOffset("body", 0.0, QUATERNION_IDENTITY);

  if (!currentMentalImage) return;

  bool adaptLegsToTrueVelocity = true;
  float adaptLegsToTrueVelocity_influence = 0.7f;
  bool adaptBodyToBallPosition = true;
  float adaptBodyToBallPosition_influence = 0.5f;
  bool adaptLegToTouchPos = false;
  float adaptLegToTouchPos_influence = 0.5f;
  bool adaptArmsToOpp = true;
  float adaptArmsToOpp_influence = 0.9f;

  if (match->IsInPlay() && match->GetBallRetainer() != player) {

    if (currentAnim->functionType == e_FunctionType_Movement) {


      // slow down legs when we're going slower than the anim (or speed up if we're going faster)

      if (adaptLegsToTrueVelocity) {
        float actualVelo = spatialState.actualMovement.GetLength();
        float animVelo = spatialState.animMovement.GetLength();
        float veloFactor = (actualVelo + 0.2f) / (animVelo + 0.2f); // avoid div by zero

        float allowFasterFactor = 0.0f;
        if (spatialState.actualMovement.GetLength() > 7.0f) allowFasterFactor += 0.1;
        veloFactor = clamp(veloFactor, 0.1f, 1.0f + allowFasterFactor);

/*
        if (player->GetDebug()) {
          printf("vf: %f\n", veloFactor);
          SetBlueDebugPilon(spatialState.position + spatialState.actualMovement * 0.5f);
          SetYellowDebugPilon(spatialState.position + spatialState.animMovement * 0.5f);
        }
*/

        float bendFactor = 0.8f;

        Quaternion defaultLeftHipOrientation = Quaternion(QUATERNION_IDENTITY);
        defaultLeftHipOrientation.SetAngleAxis(-0.15f * pi * bendFactor, Vector3(1, 0.06, -0.12).GetNormalized());
        Quaternion defaultRightHipOrientation = Quaternion(QUATERNION_IDENTITY);
        defaultRightHipOrientation.SetAngleAxis(-0.15f * pi * bendFactor, Vector3(1, -0.06, 0.12).GetNormalized());
        Quaternion defaultKneeOrientation = Quaternion(QUATERNION_IDENTITY);
        defaultKneeOrientation.SetAngleAxis(0.3f * pi * bendFactor, Vector3(1, 0, 0));
        Quaternion defaultAnkleOrientation = Quaternion(QUATERNION_IDENTITY);
        defaultAnkleOrientation.SetAngleAxis(-0.1f * pi * bendFactor, Vector3(1, 0, 0));

        SetOffset("left_thigh",  (1.0f - veloFactor) * adaptLegsToTrueVelocity_influence, defaultLeftHipOrientation);
        SetOffset("right_thigh", (1.0f - veloFactor) * adaptLegsToTrueVelocity_influence, defaultRightHipOrientation);
        SetOffset("left_knee",   (1.0f - veloFactor) * adaptLegsToTrueVelocity_influence, defaultKneeOrientation);
        SetOffset("right_knee",  (1.0f - veloFactor) * adaptLegsToTrueVelocity_influence, defaultKneeOrientation);
        SetOffset("left_ankle",  (1.0f - veloFactor) * adaptLegsToTrueVelocity_influence, defaultAnkleOrientation);
        SetOffset("right_ankle", (1.0f - veloFactor) * adaptLegsToTrueVelocity_influence, defaultAnkleOrientation);

      }


      // aim a bit towards ball

      if (adaptBodyToBallPosition && !CastPlayer()->HasPossession()) {
        Vector3 toBall = (currentMentalImage->GetBallPrediction(10).Get2D() - spatialState.position).GetNormalized(spatialState.directionVec);

        radian angle = toBall.GetAngle2D(spatialState.relBodyDirectionVecNonquantized.GetRotated2D(spatialState.angle));//FixAngle(toBall.GetAngle2D() - spatialState.bodyAngle);
        angle = clamp(fabs(angle) - 0.05f * pi, 0.0f, pi) * signSide(angle); // less influence
        float lookAtBallBias = std::pow(1.0f - fabs(angle / pi), 0.3f);
        lookAtBallBias = clamp(lookAtBallBias * adaptBodyToBallPosition_influence, 0.0f, 1.0f);
        float ballDistance = match->GetBall()->Predict(100).Get2D().GetDistance(spatialState.position);
        float ballProximityFalloff = 1.6f;
        if (ballDistance < ballProximityFalloff) { // close ball can be a problem
          lookAtBallBias *= NormalizedClamp(ballDistance, ballProximityFalloff * 0.4f, ballProximityFalloff);
        }
        //if (player->GetDebug()) SetYellowDebugPilon(spatialState.position + Vector3(0, -1, 0).GetRotated2D(spatialState.angle + spatialState.relBodyAngleNonquantized) * 5.0f);
        lookAtBallBias *=
            1.0f -
            std::pow(NormalizedClamp(spatialState.floatVelocity, idleVelocity,
                                     sprintVelocity - 0.5f),
                     2.0f) *
                0.3f;  // less effect on high velo

        //Quaternion middleOrientation; middleOrientation.SetAngleAxis(FixAngle(toBall.GetAngle2D()), Vector3(0, 0, 1));
        Quaternion middleOrientation; middleOrientation.SetAngleAxis(angle, Vector3(0, 0, 1));

/*        // look up (does not work since the changes in amount of (main) effect breaks it)
        float heightFactor = clamp(toBall3D.coords[2] * 1.1f - 0.1f, 0.0f, 1.0f);
        Quaternion rotX; rotX.SetAngleAxis(heightFactor * 3.5f * pi, Vector3(1, 0, 0));
        middleOrientation = middleOrientation * rotX;
*/

        middleOrientation.Normalize();

        // correct for body orientation
        SetOffset("middle", lookAtBallBias * 0.3f, middleOrientation, true);

        // this is an incorrect guesstimation
        Quaternion headOrientation; headOrientation.SetAngleAxis(angle, Vector3(0, 0, 1));
        // correct for body orientation
        headOrientation.Normalize();
        SetOffset("neck", lookAtBallBias * 0.7f, headOrientation, true);
      }


      // use arms to keep opponents away

      if (adaptArmsToOpp) {
        Player *opp = match->GetPlayer( match->GetTeam(abs(team->GetID() - 1))->GetBestPossessionPlayerID() );
        if ((opp->GetPosition() - spatialState.position).GetLength() < 1.4 && opp->GetDirectionVec().GetDotProduct(spatialState.directionVec) > 0.0) {

          Vector3 baseRotVec = Vector3(0, -1, 0).GetRotated2D(spatialState.angle).GetRotated2D(spatialState.relBodyAngle);
          Vector3 oppVec = opp->GetPosition() - spatialState.position;
          radian angle = baseRotVec.GetAngle2D(oppVec.GetNormalized(baseRotVec));

          Quaternion shoulder;
          Quaternion elbow;

          // player is behind us, somewhat to the left or right. hold up arm to keep him back
          if (fabs(angle) > 0.6 * pi && fabs(angle) < 0.85 * pi) {
            if (angle > 0) {

              shoulder.SetAngleAxis(0.4 * pi, Vector3(0, 1, 0));
              elbow.SetAngleAxis(0, Vector3(0, 1, 0));
              SetOffset("right_shoulder", 0.8f * adaptArmsToOpp_influence, shoulder.GetNormalized());
              SetOffset("right_elbow", 0.7f * adaptArmsToOpp_influence, elbow.GetNormalized());

            } else {

              shoulder.SetAngleAxis(-0.4 * pi, Vector3(0, 1, 0));
              elbow.SetAngleAxis(0, Vector3(0, 1, 0));
              SetOffset("left_shoulder", 0.8f * adaptArmsToOpp_influence, shoulder.GetNormalized());
              SetOffset("left_elbow", 0.7f * adaptArmsToOpp_influence, elbow.GetNormalized());

            }

            // bend forwards
            Quaternion middle;
            middle.SetAngleAxis(0.2f * pi, Vector3(1, 0, 0));
            SetOffset("middle", 0.3f * adaptArmsToOpp_influence, middle.GetNormalized());
          }

          // player is next to us, use arm to protect our position
          if (fabs(angle) > 0.2 * pi && fabs(angle) <= 0.6 * pi) {
            if (angle > 0) {

              shoulder.SetAngleAxis(0.4 * pi, Vector3(0, 1, 0));
              elbow.SetAngleAxis(-0.5 * pi, Vector3(1, 0, 0));
              SetOffset("right_shoulder", 0.7f * adaptArmsToOpp_influence, shoulder.GetNormalized());
              SetOffset("right_elbow", 0.8f * adaptArmsToOpp_influence, elbow.GetNormalized());

              /* todo: fix relative body rotation
              Quaternion body; body.SetAngleAxis(-0.3 * pi, Vector3(0, 1, 0));
              Quaternion middle; middle.SetAngleAxis(0.3 * pi, Vector3(0, 1, 0));
              SetOffset("body", 0.8, body);
              SetOffset("middle", 0.8, middle);
              */

            } else {

              shoulder.SetAngleAxis(-0.4 * pi, Vector3(0, 1, 0));
              elbow.SetAngleAxis(-0.5 * pi, Vector3(1, 0, 0));
              SetOffset("left_shoulder", 0.7f * adaptArmsToOpp_influence, shoulder.GetNormalized());
              SetOffset("left_elbow", 0.8f * adaptArmsToOpp_influence, elbow.GetNormalized());

              /*
              Quaternion body; body.SetAngleAxis(0.3 * pi, Vector3(0, 1, 0));
              Quaternion middle; middle.SetAngleAxis(-0.3 * pi, Vector3(0, 1, 0));
              SetOffset("body", 0.8, body);
              SetOffset("middle", 0.8, middle);
              */

            }
          }

          // player is in front of us, pull shirt :p
          if (fabs(angle) < 0.2) {
            if (angle > 0) {

              shoulder.SetAngleAxis(-0.4 * pi, Vector3(1, 0, 0));
              elbow.SetAngleAxis(-0.2 * pi, Vector3(1, 0, 0));
              SetOffset("right_shoulder", 0.6f * adaptArmsToOpp_influence, shoulder.GetNormalized());
              SetOffset("right_elbow", 0.8f * adaptArmsToOpp_influence, elbow.GetNormalized());

            } else {

              shoulder.SetAngleAxis(-0.4 * pi, Vector3(1, 0, 0));
              elbow.SetAngleAxis(-0.2 * pi, Vector3(1, 0, 0));
              SetOffset("left_shoulder", 0.6f * adaptArmsToOpp_influence, shoulder.GetNormalized());
              SetOffset("left_elbow", 0.8f * adaptArmsToOpp_influence, elbow.GetNormalized());

            }
          }
        }

      }

    }

    else if (currentAnim->touchFrame != -1) {

      if (adaptLegToTouchPos) {

        // dynamic legs so we can reach the ball

        int smoothFrames = 0;

        std::string bodypart = currentAnim->anim->GetVariable("touch_bodypart");
        int leftOrRightLeg = 0; // -1 == left, 1 == right
        if (bodypart.find("left_foot") != std::string::npos || bodypart.find("left_leg") != std::string::npos) leftOrRightLeg = -1;
        if (bodypart.find("right_foot") != std::string::npos || bodypart.find("right_leg") != std::string::npos) leftOrRightLeg = 1;

        if (leftOrRightLeg != 0) { // wrong bodypart? don't do anything

          int influenceFrames = 8;
          float frameFactor = curve(NormalizedClamp(influenceFrames - fabs(currentAnim->frameNum - (currentAnim->touchFrame - smoothFrames)), 0.0f, (float)influenceFrames), 0.5f);
          float ignoreDistance = 0.0f; // only start using this effect after this amount of desired- vs. actual ball pos offset
          float neededFactor = 1.0f;

          Vector3 hipJointPos;
          if (leftOrRightLeg == -1) hipJointPos = nodeMap.find("left_thigh")->second->GetDerivedPosition();
          else                     hipJointPos = nodeMap.find("right_thigh")->second->GetDerivedPosition();

          Quaternion bodyOrientationRel = nodeMap.find("body")->second->GetRotation();

          //SetRedDebugPilon(currentAnim->touchPos);
          //SetBlueDebugPilon(hipJointPos);

          Vector3 autoTouchOffsetRel = currentAnim->touchPos - hipJointPos;
          autoTouchOffsetRel.Rotate2D(-spatialState.angle - spatialState.relBodyAngleNonquantized);

          // make this position shift dynamically, making it relative to the body instead of it being a static world position
          Vector3 bodyPosTouch = currentAnim->positions.at(currentAnim->touchFrame - smoothFrames);
          Vector3 bodyPosNow = currentAnim->positions.at(currentAnim->frameNum);
          autoTouchOffsetRel -= (bodyPosTouch - bodyPosNow).GetRotated2D(-spatialState.angle - spatialState.relBodyAngleNonquantized);

          // if ball is further away, stretch more. if close, bend knee and such
          radian bendAngle = (1.0f - NormalizedClamp(autoTouchOffsetRel.GetLength(), 0.5f, 1.0f)) * 0.34f * pi;

          float insideFactor = 0.4f; // todo: make var in anim? or autodetect, maybe?
          Quaternion hipTwist; hipTwist.SetAngleAxis(0.5f * pi, Vector3(0, 0, -leftOrRightLeg * insideFactor));
          Quaternion defaultHipOrientation; defaultHipOrientation.SetAngleAxis(-0.03f * pi - bendAngle, Vector3(1, 0, 0)); defaultHipOrientation = hipTwist * defaultHipOrientation;
          Quaternion defaultKneeOrientation; defaultKneeOrientation.SetAngleAxis(0.1f * pi + bendAngle * 2.2f, Vector3(1, 0, 0));
          Quaternion defaultAnkleOrientation; defaultAnkleOrientation.SetAngleAxis(0.4f * pi - bendAngle * 1.2f, Vector3(1, 0, 0));

          // calculate the desired forward/backward swing angle of the leg
          // first, convert z, y into y, x coords, so we can use Vector3's 2D functions
          Vector3 zy = Vector3(autoTouchOffsetRel.coords[2], autoTouchOffsetRel.coords[1], 0.0f);
          radian angle_X = zy.GetAngle2D(Vector3(-1, 0, 0));

          // now decide on the sideways sway angle
          Vector3 zx = Vector3(autoTouchOffsetRel.coords[2], autoTouchOffsetRel.coords[0], 0.0f);
          radian angle_Y = zx.GetAngle2D(Vector3(-1, 0, 0));

          // create rotation quaternions
          Quaternion sway_X; sway_X.SetAngleAxis(angle_X, Vector3(-1,  0, 0));
          Quaternion sway_Y; sway_Y.SetAngleAxis(angle_Y, Vector3( 0,  1, 0));

          // use em!
          defaultHipOrientation = sway_X * defaultHipOrientation;
          defaultHipOrientation.Normalize();
          defaultHipOrientation = sway_Y * defaultHipOrientation;
          defaultHipOrientation.Normalize();

          // overcorrect Z so we can rotate with the inverse of the body quaternion afterwards
          Quaternion quatZ; quatZ.SetAngleAxis(-spatialState.angle - spatialState.relBodyAngleNonquantized, Vector3(0, 0, -1));
          defaultHipOrientation = quatZ * defaultHipOrientation;
          defaultHipOrientation.Normalize();

          // finally, correct for body movements
          defaultHipOrientation = bodyOrientationRel.GetInverse() * defaultHipOrientation;
          defaultHipOrientation.Normalize();

          // todo: if too far out of range, don't use (for 180 degree bugs and such)


          if (leftOrRightLeg == -1) {
            SetOffset("left_thigh",  frameFactor * neededFactor * adaptLegToTouchPos_influence, defaultHipOrientation);
            SetOffset("left_knee",   frameFactor * neededFactor * adaptLegToTouchPos_influence, defaultKneeOrientation);
            SetOffset("left_ankle",  frameFactor * neededFactor * adaptLegToTouchPos_influence, defaultAnkleOrientation);
          } else {
            SetOffset("right_thigh", frameFactor * neededFactor * adaptLegToTouchPos_influence, defaultHipOrientation);
            SetOffset("right_knee",  frameFactor * neededFactor * adaptLegToTouchPos_influence, defaultKneeOrientation);
            SetOffset("right_ankle", frameFactor * neededFactor * adaptLegToTouchPos_influence, defaultAnkleOrientation);
          }

        }

      }

    }

  }

}

void Humanoid::SelectRetainAnim() {
  CrudeSelectionQuery query;
  query.byFunctionType = true;
  query.functionType = e_FunctionType_Movement;
  query.byIncomingVelocity = true;
  query.incomingVelocity = e_Velocity_Idle;
  query.byOutgoingVelocity = true;
  query.outgoingVelocity = e_Velocity_Idle;
  query.properties.Set("incoming_retain_state", "right_elbow");
  query.properties.Set("outgoing_retain_state", "right_elbow");

  DataSet dataSet;
  anims->CrudeSelection(dataSet, query);

  assert(dataSet.size() != 0);

  #ifdef dataSetSortable
  dataSet.sort([this](auto a, auto b) { return this->CompareMovementSimilarity(a, b); });
  #else
  std::stable_sort(dataSet.begin(), dataSet.end(), [this](auto a, auto b) { return this->CompareMovementSimilarity(a, b); });
  #endif

  startAngle = FixAngle((Vector3(0) - startPos).GetAngle2D());//0.5 * pi; (facing right)

  currentAnim->positions.clear();
  currentAnim->anim = anims->GetAnim(*dataSet.begin());
  currentAnim->id = *dataSet.begin();
  currentAnim->frameNum = 0;
  currentAnim->touchFrame = -1;
  currentAnim->fullActionSmuggle = Vector3(0);
  currentAnim->actionSmuggle = Vector3(0);
  currentAnim->actionSmuggleOffset = Vector3(0);
  currentAnim->actionSmuggleSustain = Vector3(0);
  currentAnim->actionSmuggleSustainOffset = Vector3(0);
  currentAnim->movementSmuggle = Vector3(0);
  currentAnim->movementSmuggleOffset = Vector3(0);
  currentAnim->rotationSmuggle.begin = 0;
  currentAnim->rotationSmuggle.end = 0;
  currentAnim->rotationSmuggleOffset = 0;
  currentAnim->functionType = e_FunctionType_Movement;

  animApplyBuffer.anim = currentAnim->anim;
  animApplyBuffer.smooth = false;
  animApplyBuffer.position = startPos;
  animApplyBuffer.orientation = startAngle;
  animApplyBuffer.offsets.clear();
  buf_animApplyBuffer = animApplyBuffer;

  match->SetBallRetainer(CastPlayer());
}

void Humanoid::ForceFreeKickWallJump() {
  freeKickWallJumpPending = true;
  if (interruptAnim == e_InterruptAnim_None) interruptAnim = e_InterruptAnim_Switch;
}

void Humanoid::ForceEmotion(int emotionType, int madeGoal) {
  forcedEmotionPending = true;
  forcedEmotionType = emotionType;
  forcedEmotionMadeGoal = madeGoal;
  // Play it now rather than waiting for the current clip to end (the shootout holds are short).
  if (interruptAnim == e_InterruptAnim_None) interruptAnim = e_InterruptAnim_Switch;
}

void Humanoid::ClampKeeperToBox() {
  if (CastPlayer()->GetFormationEntry().role != e_PlayerRole_GK) return;
  if (match->GetKeeperState(team->GetID()) != e_KeeperState_Hands) return;

  Vector3 clamped = keeperlogic::ClampToBox(spatialState.position, team->GetSide(),
                                            keeperBoxDepth, keeperBoxHalfWidth);
  Vector3 delta = clamped - spatialState.position;
  delta.coords[2] = 0.0f;
  if (delta.GetLength() < keeperBoxEpsilon) return;

  // Shift the animation origin (and the positions movement is measured from) so the clamp sticks
  // across frames instead of fighting the animation or injecting a spurious movement spike.
  startPos += delta;
  nextStartPos += delta;
  previousPosition2D += delta;
  spatialState.position = clamped;
}

void Humanoid::ResetSituation(const Vector3 &focusPos) {
  HumanoidBase::ResetSituation(focusPos);
  //printf("humanoid reset\n");
}

float Humanoid::GetHasteFactor(bool considerOpponentProximity) const {
  float haste = 0.0f;

  float playerMovementInfluence = 0.5f; // because a player is quite moveable, take it less seriously
  float playerBallDistanceNow = (currentMentalImage->GetBallPrediction(50).Get2D() - (spatialState.position + spatialState.movement * 0.05f * playerMovementInfluence)).GetLength();
  float playerBallDistanceFuture = (currentMentalImage->GetBallPrediction(500).Get2D() - (spatialState.position + spatialState.movement * 0.5f * playerMovementInfluence)).GetLength();

  haste = NormalizedClamp((playerBallDistanceFuture - playerBallDistanceNow), 0.0f, 1.0f);

  if (haste <= 1.0 && considerOpponentProximity) {
    if (team->GetTeamPossessionAmount() < 2.0f) haste += 1.0f - team->GetTeamPossessionAmount() * 0.5f;
  }

  return clamp(haste, 0.0f, 1.0f);
}

bool Humanoid::SelectAnim(const PlayerCommand &command, e_InterruptAnim localInterruptAnim, bool preferPassAndShot) { // returns false on no applicable anim found
  assert(command.desiredDirection.coords[2] == 0.0f);


  // optimizations

  if (command.desiredFunctionType != e_FunctionType_Movement &&
      command.desiredFunctionType != e_FunctionType_Trip &&
      command.desiredFunctionType != e_FunctionType_Special &&
      command.desiredFunctionType != e_FunctionType_Sliding) {
    const float optDist = (command.desiredFunctionType == e_FunctionType_Deflect) ? 24.0f : ballDistanceOptimizeThreshold;
    if (!command.touchInfo.useSyntheticBallTarget &&
        (currentMentalImage->GetBallPrediction(200).Get2D() - spatialState.position).GetLength() > optDist) {
      return false;
    }
    if (!command.touchInfo.useSyntheticBallTarget &&
        command.desiredFunctionType != e_FunctionType_Deflect &&
        (currentMentalImage->GetBallPrediction(defaultTouchOffset_ms).Get2D() - spatialState.position).GetLength() > 2.0f &&
    //    match->GetBall()->GetMovement().GetNormalized(0).GetDotProduct(player->GetMovement().GetNormalizedMax(1.0f)) < 0) { // ball and player going the other way
        (currentMentalImage->GetBallPrediction(defaultTouchOffset_ms).Get2D() - (player->GetPosition() + player->GetMovement() * defaultTouchOffset_ms * 0.001)).GetLength() >
        (currentMentalImage->GetBallPrediction(0).Get2D()                     - (player->GetPosition())).GetLength()) { // ball moving away from player
      return false;
    }
  }

  // this stops these anims from happening when opp has touched the ball, deflecting the ball too far away
  if (command.desiredFunctionType != e_FunctionType_Movement &&
      command.desiredFunctionType != e_FunctionType_Trip &&
      command.desiredFunctionType != e_FunctionType_Special &&
      command.desiredFunctionType != e_FunctionType_Sliding &&
      command.desiredFunctionType != e_FunctionType_Deflect && match->GetBallRetainer() != player) {
    if ((currentMentalImage->GetBallPrediction(1000) - match->GetBall()->Predict(1000)).GetLength() > 2.0f) return false;
  }

  // /optimizations


  if (localInterruptAnim == e_InterruptAnim_ReQueue) {

    float focusDistance = (match->GetDesignatedPossessionPlayer()->GetPosition() - spatialState.position).GetLength();

    if (currentAnim->functionType != e_FunctionType_Movement && command.desiredFunctionType == e_FunctionType_Movement) return false;
    if (currentAnim->functionType == e_FunctionType_Movement && command.desiredFunctionType == e_FunctionType_Movement && (CastPlayer()->HasPossession()/* || team->GetTeamPossessionAmount() >= 1.0f*/ || focusDistance > 12.0f)) return false;
    if (currentAnim->functionType == e_FunctionType_Movement && command.desiredFunctionType == e_FunctionType_Movement && currentAnim->frameNum + minRemainingMovementReQueueFrames > currentAnim->anim->GetEffectiveFrameCount()) return false;
    if (currentAnim->functionType == e_FunctionType_Movement && command.desiredFunctionType == e_FunctionType_Movement && (!allowMovementReQueue || reQueueDelayFrames > 0)) return false;
    if (currentAnim->functionType == e_FunctionType_BallControl && command.desiredFunctionType == e_FunctionType_BallControl && (!allowBallControlReQueue || currentAnim->frameNum > maxBallControlReQueueFrame || reQueueDelayFrames > 0)) return false;
    if (currentAnim->functionType == e_FunctionType_BallControl && command.desiredFunctionType == e_FunctionType_Trap) return false;
    if (currentAnim->functionType == e_FunctionType_Trap && command.desiredFunctionType == e_FunctionType_Trap && (!allowTrapReQueue || currentAnim->frameNum + minRemainingTrapReQueueFrames > currentAnim->touchFrame || reQueueDelayFrames > 0)) return false;
    if (currentAnim->functionType == e_FunctionType_Trap && command.desiredFunctionType == e_FunctionType_BallControl && (!allowTrapReQueue || currentAnim->frameNum + minRemainingTrapReQueueFrames > currentAnim->touchFrame || reQueueDelayFrames > 0)) return false;

    // too similar to what we are already trying to accomplish
    if (currentAnim->originatingCommand.desiredFunctionType == command.desiredFunctionType &&
        ((currentAnim->originatingCommand.desiredDirection * currentAnim->originatingCommand.desiredVelocityFloat) - (command.desiredDirection * command.desiredVelocityFloat)).GetLength() < 1.5f) {
      return false;
    }

    // requeue not needed?
    if ((currentAnim->functionType == e_FunctionType_Movement && command.desiredFunctionType == e_FunctionType_Movement) ||
        (currentAnim->functionType == e_FunctionType_BallControl && command.desiredFunctionType == e_FunctionType_BallControl) ||
        (currentAnim->functionType == e_FunctionType_Trap && command.desiredFunctionType == e_FunctionType_BallControl) ||
        (currentAnim->functionType == e_FunctionType_Trap && command.desiredFunctionType == e_FunctionType_Trap)) {

      // current change in momentum
      Vector3 plannedMomentumChange = currentAnim->outgoingMovement - currentAnim->incomingMovement;
      Vector3 desiredMomentumChange = (command.desiredDirection * command.desiredVelocityFloat) - spatialState.movement;

      if ((desiredMomentumChange.GetDotProduct(plannedMomentumChange) > 0.0f && desiredMomentumChange.GetDistance(plannedMomentumChange) < 4.0f) ||
          desiredMomentumChange.GetDotProduct(plannedMomentumChange) > 0.8f || desiredMomentumChange.GetDistance(plannedMomentumChange) < 2.0f) {
        return false;
      }

    }

    // don't requeue movement to ballcontrol halfway movement anims, unless there's a serious change of movement desired
    if ((currentAnim->functionType == e_FunctionType_Movement) && command.desiredFunctionType == e_FunctionType_BallControl && (match->GetActualTime_ms() - CastPlayer()->GetLastTouchTime_ms() < 600 && CastPlayer()->GetLastTouchType() == e_TouchType_Intentional_Kicked) && CastPlayer()->HasPossession()) {// && !CastPlayer()->AllowLastDitch()) {
      float desiredMovementChange = (spatialState.movement - (command.desiredDirection * command.desiredVelocityFloat)).GetLength();
      if (desiredMovementChange < 1.0f) return false;
    }

  }

  if (localInterruptAnim != e_InterruptAnim_ReQueue || currentAnim->frameNum > 12) CalculateFactualSpatialState();
  //if (player->GetDebug()) printf("time: %lu\n", match->GetActualTime_ms());

  assert(command.desiredLookAt.coords[2] == 0.0f);

  // Body-aligned deflect launch & aim-aligned keeper distribution:
  // 1) Deflects: align spatialState to chest/ball-facing angle as Idle so Mixamo/idle deflects fire while strafing.
  // 2) Keeper distribution (roll / overhand throw / drop-kick): align spatialState to the planned throw/kick
  //    direction so the run-up, drop, arm swing, and release all travel straight toward the target, while
  //    rotationSmuggle.begin smoothly pivots from the keeper's previous facing over the early windup frames.
  const SpatialState savedSpatialState = spatialState;
  const bool useBodyAlignedDeflect =
      (command.desiredFunctionType == e_FunctionType_Deflect) &&
      command.forceIncomingVelocityIdle &&
      currentAnim->anim->GetVariable("outgoing_special_state").empty();
  const bool useAlignedKeeperDistribution =
      (match->GetBallRetainer() == player) &&
      (command.desiredFunctionType == e_FunctionType_ShortPass ||
       command.desiredFunctionType == e_FunctionType_HighPass) &&
      command.forceIncomingVelocityIdle &&
      currentAnim->anim->GetVariable("outgoing_special_state").empty();
  if (useBodyAlignedDeflect || useAlignedKeeperDistribution) {
    radian launchAngle = spatialState.bodyAngle;
    if (useAlignedKeeperDistribution) {
      Vector3 distDir = command.touchInfo.desiredDirection.Get2D();
      if (distDir.GetLength() < 0.05f && command.useDesiredLookAt) {
        distDir = (command.desiredLookAt - spatialState.position).Get2D();
      }
      if (distDir.GetLength() > 0.05f) {
        launchAngle = FixAngle(distDir.GetNormalized().GetAngle2D());
      }
    } else if (!command.touchInfo.useSyntheticBallTarget) {
      Vector3 toBall = (currentMentalImage->GetBallPrediction(0).Get2D() - spatialState.position).Get2D();
      if (toBall.GetLength() > 0.35f) {
        toBall.Normalize();
        const radian bodyToBall = fabs(spatialState.bodyDirectionVec.GetAngle2D(toBall));
        if (bodyToBall > 0.36f * pi) {
          // Keeper turned sideways while sprinting across goal: square him toward the shot so
          // incomingballdirection (0,1,0) matches and the dive launches across the goal line.
          launchAngle = FixAngle(toBall.GetAngle2D());
        }
      }
    }
    spatialState.angle = launchAngle;
    spatialState.directionVec = Vector3(0, -1, 0).GetRotated2D(launchAngle);
    spatialState.bodyAngle = launchAngle;
    spatialState.bodyDirectionVec = spatialState.directionVec;
    spatialState.relBodyAngle = 0.0f;
    spatialState.relBodyAngleNonquantized = 0.0f;
    spatialState.relBodyDirectionVec = Vector3(0, -1, 0);
    spatialState.enumVelocity = e_Velocity_Idle;
    spatialState.floatVelocity = idleVelocity;
    spatialState.movement = Vector3(0);
  }
  struct SpatialRestoreGuard {
    SpatialState &target;
    SpatialState saved;
    bool active;
    ~SpatialRestoreGuard() {
      if (active) target = saved;
    }
  };
  SpatialRestoreGuard spatialGuard{spatialState, savedSpatialState, useBodyAlignedDeflect || useAlignedKeeperDistribution};


  // CREATE A CRUDE SET OF POTENTIAL ANIMATIONS

  CrudeSelectionQuery query;

  query.byFunctionType = true;
  query.functionType = command.desiredFunctionType;

  query.byFoot = false;
  query.foot = spatialState.foot == e_Foot_Left ? e_Foot_Right : e_Foot_Left;

  bool isKickingAction = command.desiredFunctionType == e_FunctionType_ShortPass ||
                         command.desiredFunctionType == e_FunctionType_LongPass ||
                         command.desiredFunctionType == e_FunctionType_HighPass ||
                         command.desiredFunctionType == e_FunctionType_Shot;
  e_SetPiece setPieceType = match->GetSetPieceType();
  bool isFootedSetPiece = setPieceType == e_SetPiece_FreeKick || setPieceType == e_SetPiece_Penalty ||
                          setPieceType == e_SetPiece_Corner || setPieceType == e_SetPiece_GoalKick;
  bool forceStrongFoot = isKickingAction && isFootedSetPiece && match->IsInSetPiece() &&
                         match->GetRefereeBuffer().taker == CastPlayer();

  query.heedForcedFoot = forceStrongFoot;
  query.strongFoot = CastPlayer()->IsLeftFooted() ? e_Foot_Left : e_Foot_Right;
  const bool wantCurlFoot = (command.desiredFunctionType == e_FunctionType_Shot) &&
                            (command.touchInfo.shotType == e_ShotType_Curl) &&
                            (command.touchInfo.curl != 0.0f) && !forceStrongFoot;
  const e_Foot desiredCurlFoot = (command.touchInfo.curl < 0.0f) ? e_Foot_Right : e_Foot_Left;
  if (wantCurlFoot) {
    query.strongFoot = desiredCurlFoot;
  }

  // hax: long pass uses same anims as short pass
  if (query.functionType == e_FunctionType_LongPass) query.functionType = e_FunctionType_ShortPass;

  // A set-piece kick's direction is planned by the taker (TouchInfo::desiredDirection is used
  // directly by the touch branch), not authored by the clip, so do not filter clips by their own
  // recorded ball direction: the taker's body angle relative to the planned heading would otherwise
  // drop every foot clip (a corner low pass was left with header-only candidates, so no touch fired
  // and the set piece could not be taken).
  if (command.touchInfo.desiredPower != 0.0f && !forceStrongFoot) {
    query.byOutgoingBallDirection = true;
    query.outgoingBallDirection = command.touchInfo.desiredDirection.GetRotated2D(-spatialState.angle);
  }

  query.byIncomingVelocity = true;
  query.incomingVelocity = spatialState.enumVelocity;

  if (command.forceIncomingVelocityIdle) query.incomingVelocity = e_Velocity_Idle;

  if (query.functionType != e_FunctionType_Movement && query.incomingVelocity == e_Velocity_Dribble) query.incomingVelocity = e_Velocity_Walk;

  query.incomingVelocity_Strict = false;
  if (query.functionType != e_FunctionType_Movement && query.functionType != e_FunctionType_BallControl) {
    query.incomingVelocity_ForceLinearity = false;
    if (query.functionType != e_FunctionType_Deflect) {
      query.incomingVelocity_NoDribbleToSprint = true;
      if (query.functionType != e_FunctionType_ShortPass && query.functionType != e_FunctionType_LongPass && query.functionType != e_FunctionType_HighPass && query.functionType != e_FunctionType_Shot) {
        query.incomingVelocity_ForceLinearity = true;
        query.incomingVelocity_NoDribbleToIdle = true;
      } else { // passes and such
        query.incomingVelocity_ForceLinearity = false;
        query.incomingVelocity_NoDribbleToIdle = false;
      }
    } else { // deflect
      query.incomingVelocity_NoDribbleToSprint = false;
      query.incomingVelocity_NoDribbleToIdle = false;
    }
  } else {
    query.incomingVelocity_Strict = true;
  }

  query.byIncomingBodyDirection = true;

  query.incomingBodyDirection = spatialState.relBodyDirectionVec;
  if (query.functionType != e_FunctionType_Movement) {
    query.incomingBodyDirection_Strict = false;
    if (query.functionType != e_FunctionType_Deflect) {
      if (query.functionType != e_FunctionType_BallControl) {
        query.incomingBodyDirection_ForceLinearity = true;
      } else {
        query.incomingBodyDirection_ForceLinearity = false; // new, we want to be able to use ballcontrol anims as trap more often to stop ball from rolling past us
      }
    } else { // deflect
      query.incomingBodyDirection_ForceLinearity = false;
    }
  } else {
    query.incomingBodyDirection_Strict = true;
  }

  query.bySide = false;
  if (command.useDesiredLookAt && currentAnim->anim->GetVariable("outgoing_special_state").compare("") == 0 && match->GetBallRetainer() != CastPlayer()) {
    Vector3 playerLookAtVec = (command.desiredLookAt - spatialState.position).GetNormalized(spatialState.directionVec);
    query.lookAtVecRel = playerLookAtVec.GetRotated2D(-spatialState.angle);
    query.bySide = true;
  }

  if (command.onlyDeflectAnimsThatPickupBall == true) {
    query.byPickupBall = true;
    query.pickupBall = true;
  }

  if (command.desiredFunctionType == e_FunctionType_Trap ||
      command.desiredFunctionType == e_FunctionType_Interfere ||
      command.desiredFunctionType == e_FunctionType_Deflect) {
    query.byIncomingBallDirection = true;
    query.incomingBallDirection = (currentMentalImage->GetBallPrediction(180) - currentMentalImage->GetBallPrediction(120)).GetRotated2D(-spatialState.angle).GetNormalized(Vector3(0)); // todo: proper prediction time
  }

  /*
  if (player->GetDebug()) {
    SetYellowDebugPilon(match->GetBall()->Predict(CastPlayer()->GetTimeNeededToGetToBall_ms()).Get2D());
    if (CastPlayer()->AllowLastDitch()) {
      SetGreenDebugPilon(match->GetBall()->Predict(CastPlayer()->GetTimeNeededToGetToBall_optimistic_ms()).Get2D());
      SetRedDebugPilon(Vector3(0, 0, -1));
    } else {
      SetRedDebugPilon(match->GetBall()->Predict(CastPlayer()->GetTimeNeededToGetToBall_optimistic_ms()).Get2D());
      SetGreenDebugPilon(Vector3(0, 0, -1));
    }
  }
  */

  if (CastPlayer()->AllowLastDitch()) {
    query.allowLastDitchAnims = true;
  } else {
    query.allowLastDitchAnims = false;
  }

  if (command.desiredFunctionType == e_FunctionType_Trip) {
    query.byTripType = true;
    query.tripType = command.tripType;
  }

  query.properties.Set("incoming_special_state", currentAnim->anim->GetVariable("outgoing_special_state"));
  if (match->GetBallRetainer() == player) query.properties.Set("incoming_retain_state", currentAnim->anim->GetVariable("outgoing_retain_state"));
  if (command.useSpecialVar1) query.properties.Set("specialvar1", command.specialVar1);
  if (command.useSpecialVar2) query.properties.Set("specialvar2", command.specialVar2);

  if (currentAnim->anim->GetVariable("outgoing_special_state").compare("") != 0) query.incomingVelocity = e_Velocity_Idle; // standing up anims always start out idle

  const bool isArenaPenaltyChip =
      command.desiredFunctionType == e_FunctionType_Shot &&
      command.touchInfo.shotType == e_ShotType_Chip &&
      match->IsInSetPiece() &&
      setPieceType == e_SetPiece_Penalty &&
      match->GetRefereeBuffer().taker == CastPlayer() &&
      !command.useSpecialVar2;

  const bool arenaSetPieceKickAnim =
      !isArenaPenaltyChip &&
      isKickingAction &&
      match->IsInSetPiece() &&
      match->GetRefereeBuffer().taker == CastPlayer() &&
      (setPieceType == e_SetPiece_Penalty ||
       setPieceType == e_SetPiece_FreeKick ||
       setPieceType == e_SetPiece_Corner) &&
      spatialState.enumVelocity == e_Velocity_Idle &&
      !command.useSpecialVar2;

  const bool isChipPassAnim = !arenaSetPieceKickAnim &&
                              command.desiredFunctionType == e_FunctionType_HighPass &&
                              command.touchInfo.useChipPassAnim &&
                              !command.useSpecialVar2;

  const bool arenaChipAnim = (!arenaSetPieceKickAnim &&
                              command.desiredFunctionType == e_FunctionType_Shot &&
                              command.touchInfo.shotType == e_ShotType_Chip &&
                              !command.useSpecialVar2) || isChipPassAnim;

  const bool arenaCurlAnim = !arenaSetPieceKickAnim &&
                             command.desiredFunctionType == e_FunctionType_Shot &&
                             command.touchInfo.shotType == e_ShotType_Curl &&
                             !command.useSpecialVar2;

  DataSet dataSet;
  DataSet chipFallbackDataSet;
  if (arenaSetPieceKickAnim) {
    // Arena 1v1 dedicated root-motion set-piece run-up kick for Penalty, Free Kick, and Corner:
    //   specialvar2=3 -> Placed inside-foot ("щёчка") for softer / placed kicks & short passes
    //   specialvar2=4 -> Power instep / laces ("подъём") for strong shots & hard whipped crosses
    // Automatically mirrors for left-footed takers via AnimCollection::LoadExtraAnimFile.
    const float spPower = command.touchInfo.desiredPower;
    const float spCurlAbs = fabs(command.touchInfo.curl);
    bool wantPowerInstep = false;
    if (setPieceType == e_SetPiece_Penalty) {
      // Penalty desiredPower = pow(charge, 0.6f); 0.62f corresponds to ~45% charge bar.
      wantPowerInstep = (spPower >= 0.62f);
    } else if (command.desiredFunctionType == e_FunctionType_Shot) {
      // Free kick: curled strikes (|curl| >= 0.30) and low under-wall shots use the placed
      // inside-foot clip (specialvar2=3), while straight power drives (>= 45% charge with small
      // curl) use the power instep clip (specialvar2=4).
      const bool isLowUnderWall = command.touchInfo.useSetPieceLaunch &&
                                  (fabs(command.touchInfo.setPieceLaunch.coords[2]) < 0.05f);
      const bool isCurledStrike = (spCurlAbs >= 0.30f);
      wantPowerInstep = !isLowUnderWall && !isCurledStrike && (spPower >= 0.45f);
    } else if (command.desiredFunctionType == e_FunctionType_HighPass ||
               command.desiredFunctionType == e_FunctionType_LongPass) {
      // Driven long free kick / hard cross (>= 55% bar without heavy inside-foot curl) uses instep;
      // softer or heavily curled deliveries use side-foot.
      wantPowerInstep = (spPower >= 0.55f) && (spCurlAbs < 0.45f);
    }
    const int primarySpVar = wantPowerInstep ? 4 : 3;
    const int secondarySpVar = wantPowerInstep ? 3 : 4;

    auto spQuery = query;
    spQuery.functionType = e_FunctionType_Shot;
    spQuery.byFoot = false;
    spQuery.byOutgoingBallDirection = false;
    spQuery.heedForcedFoot = true;
    spQuery.strongFoot = CastPlayer()->IsLeftFooted() ? e_Foot_Left : e_Foot_Right;
    spQuery.incomingVelocity = e_Velocity_Idle;
    spQuery.incomingVelocity_Strict = true;
    spQuery.incomingBodyDirection_ForceLinearity = false;
    spQuery.properties.Set("specialvar2", primarySpVar);
    anims->CrudeSelection(dataSet, spQuery);

    if (dataSet.empty()) {
      spQuery.properties.Set("specialvar2", secondarySpVar);
      anims->CrudeSelection(dataSet, spQuery);
    }

    if (dataSet.empty()) {
      query.properties.Set("specialvar2", 0);
      anims->CrudeSelection(dataSet, query);
    } else if (!isArenaPenaltyChip) {
      query.properties.Set("specialvar2", 0);
      anims->CrudeSelection(chipFallbackDataSet, query);
    }
  } else if (arenaChipAnim) {
    // Arena 1v1 dedicated chip-kick routing:
    //   specialvar2=1 -> Straight sagittal chip (zero sideways heel swing, dead turf stop)
    //   specialvar2=2 -> Sideways / flank Mixamo chip (inside-foot diagonal scoop)
    const float attackSide = (float)(-team->GetSide()); // +1 attacking +X goal, -1 attacking -X goal
    e_Foot chipFoot = query.strongFoot;
    bool useSidewaysChip = false;

    auto findLateralPressureSign = [this]() -> float {
      Team *oppTeam = match ? match->GetTeam(abs(team->GetID() - 1)) : 0;
      if (!oppTeam) return 0.0f;
      std::vector<Player *> opponents;
      oppTeam->GetActivePlayers(opponents);
      const Vector3 myPos = spatialState.position.Get2D();
      float bestDist = 3.0f;
      float bestLat = 0.0f;
      for (size_t i = 0; i < opponents.size(); ++i) {
        Player *opp = opponents[i];
        if (!opp || !opp->IsActive()) continue;
        const Vector3 relWorld = (opp->GetPosition().Get2D() - myPos);
        const float dist = relWorld.GetLength();
        if (dist >= bestDist || dist < 0.05f) continue;
        // Player-local space: forward=(0,-1,0), left=(+1,0,0), right=(-1,0,0).
        const Vector3 relLocal = relWorld.GetRotated2D(-spatialState.angle);
        if (relLocal.coords[1] > 1.4f) continue; // ignore opponents well behind us
        if (fabsf(relLocal.coords[0]) < 0.45f) continue; // ignore dead-centre opponents
        bestDist = dist;
        bestLat = relLocal.coords[0];
      }
      if (bestLat > 0.0f) return 1.0f;  // closest lateral opponent is on our LEFT
      if (bestLat < 0.0f) return -1.0f; // closest lateral opponent is on our RIGHT
      return 0.0f;
    };

    if (isArenaPenaltyChip) {
      // Penalty Panenka / Chip: taker ALWAYS uses his strong foot (Right for right-footed, Left for left-footed).
      // - Right-footed: aiming LEFT (natural inside-foot scoop) -> sideways right-foot chip (var2=2);
      //                 aiming CENTER or RIGHT -> straight right-foot chip (var2=1).
      // - Left-footed:  aiming RIGHT (natural inside-foot scoop) -> sideways left-foot chip (var2=2);
      //                 aiming CENTER or LEFT -> straight left-foot chip (var2=1).
      const bool leftFooted = CastPlayer()->IsLeftFooted();
      chipFoot = leftFooted ? e_Foot_Left : e_Foot_Right;
      const float aimLeft = command.touchInfo.aimLateral * attackSide; // >0 shooter's LEFT, <0 shooter's RIGHT
      const float scoopAim = leftFooted ? -aimLeft : aimLeft;
      useSidewaysChip = (scoopAim >= 1.05f);
    } else if (isChipPassAnim) {
      // Short lofted through pass (L1+Y / Q+W):
      // - Forward cone (|angle| <= 28 deg) under close lateral pressure (< 3 m): shield with the
      //   far foot away from the pressing opponent (opp on left -> right foot, opp on right -> left).
      // - Otherwise: strong foot straight ahead, or natural inside foot for angled chips (> 18 deg).
      Vector3 relOut = query.byOutgoingBallDirection
                           ? query.outgoingBallDirection.Get2D().GetNormalized(Vector3(0.0f, -1.0f, 0.0f))
                           : Vector3(0.0f, -1.0f, 0.0f);
      const float passLeftDeg = atan2f(relOut.coords[0], -relOut.coords[1]) * (180.0f / pi);
      const float pressureLeftSign = (fabsf(passLeftDeg) <= 28.0f) ? findLateralPressureSign() : 0.0f;
      if (pressureLeftSign != 0.0f) {
        chipFoot = (pressureLeftSign > 0.0f) ? e_Foot_Right : e_Foot_Left;
      } else if (fabsf(passLeftDeg) > 18.0f) {
        chipFoot = (passLeftDeg > 0.0f) ? e_Foot_Right : e_Foot_Left;
      }
      const float scoopAlignDeg = (chipFoot == e_Foot_Right) ? passLeftDeg : -passLeftDeg;
      useSidewaysChip = (scoopAlignDeg >= 16.0f);
    } else {
      // Open-play foot selection rule:
      //   - Right flank (flankY < -4.0m) -> ALWAYS Right foot, regardless of aimed corner
      //   - Left flank  (flankY > +4.0m) -> ALWAYS Left foot, regardless of aimed corner
      //   - Center (|flankY| <= 4.0m)    -> Under close lateral pressure in the forward cone
      //     (|shotLeftDeg| <= 28 deg) use the far foot from the defender; otherwise strong foot
      //     straight ahead or natural inside foot for angled sideways chips.
      const float flankY = spatialState.position.coords[1] * attackSide; // >0 = left flank, <0 = right flank
      Vector3 relOut = query.byOutgoingBallDirection
                           ? query.outgoingBallDirection.Get2D().GetNormalized(Vector3(0.0f, -1.0f, 0.0f))
                           : Vector3(0.0f, -1.0f, 0.0f);
      // In player-local anim space: forward=(0,-1,0), left=(+1,0,0), right=(-1,0,0).
      const float shotLeftDeg = atan2f(relOut.coords[0], -relOut.coords[1]) * (180.0f / pi);

      if (flankY < -4.0f) {
        chipFoot = e_Foot_Right;
      } else if (flankY > 4.0f) {
        chipFoot = e_Foot_Left;
      } else {
        const float pressureLeftSign = (fabsf(shotLeftDeg) <= 28.0f) ? findLateralPressureSign() : 0.0f;
        if (pressureLeftSign != 0.0f) {
          chipFoot = (pressureLeftSign > 0.0f) ? e_Foot_Right : e_Foot_Left;
        } else if (fabsf(shotLeftDeg) > 18.0f) {
          chipFoot = (shotLeftDeg > 0.0f) ? e_Foot_Right : e_Foot_Left;
        }
      }

      // How strongly the shot bends in this foot's natural sideways-scoop direction
      // (right foot scoops left +X; left foot scoops right -X).
      const float scoopAlignDeg = (chipFoot == e_Foot_Right) ? shotLeftDeg : -shotLeftDeg;
      useSidewaysChip =
          (scoopAlignDeg >= 16.0f) ||
          (fabsf(flankY) > 6.5f && scoopAlignDeg >= 10.0f);
    }
    const int primaryChipVar = useSidewaysChip ? 2 : 1;
    const int secondaryChipVar = useSidewaysChip ? 1 : 2;

    auto chipQuery = query;
    chipQuery.functionType = e_FunctionType_Shot;
    chipQuery.incomingBodyDirection_ForceLinearity = false;
    chipQuery.byFoot = false;
    if (isArenaPenaltyChip) chipQuery.byOutgoingBallDirection = false;
    chipQuery.heedForcedFoot = true;
    chipQuery.strongFoot = chipFoot;
    chipQuery.incomingVelocity_Strict = true;
    chipQuery.properties.Set("specialvar2", primaryChipVar);
    anims->CrudeSelection(dataSet, chipQuery);

    if (dataSet.empty()) {
      chipQuery.incomingVelocity_Strict = false;
      anims->CrudeSelection(dataSet, chipQuery);
    }

    if (dataSet.empty()) {
      chipQuery.incomingVelocity_Strict = true;
      chipQuery.properties.Set("specialvar2", secondaryChipVar);
      anims->CrudeSelection(dataSet, chipQuery);
      if (dataSet.empty()) {
        chipQuery.incomingVelocity_Strict = false;
        anims->CrudeSelection(dataSet, chipQuery);
      }
    }

    if (dataSet.empty()) {
      query.properties.Set("specialvar2", 0);
      anims->CrudeSelection(dataSet, query);
    } else if (!isArenaPenaltyChip) {
      query.properties.Set("specialvar2", 0);
      anims->CrudeSelection(chipFallbackDataSet, query);
    }
  } else if (arenaCurlAnim) {
    // Arena 1v1 open-play curl ("щёчка с закруткой"): alternate cleanly between our
    // Mixamo wide-arm inside-foot clips (specialvar2=5) and native GPF curl shots
    // (specialvar2=0), keeping the other pool as fallback so every shot stays snappy!
    const float predBallZ = currentMentalImage->GetBallPrediction(220).coords[2];
    DataSet mixamoCurlSet;
    if (predBallZ <= 0.35f) {
      const e_Foot curlFoot = wantCurlFoot ? desiredCurlFoot : query.strongFoot;
      auto curlQuery = query;
      curlQuery.incomingBodyDirection_ForceLinearity = false;
      curlQuery.byFoot = false;
      curlQuery.heedForcedFoot = true;
      curlQuery.strongFoot = curlFoot;
      curlQuery.incomingVelocity_Strict = true;
      curlQuery.properties.Set("specialvar2", 5);
      anims->CrudeSelection(mixamoCurlSet, curlQuery);

      if (mixamoCurlSet.empty()) {
        curlQuery.incomingVelocity_Strict = false;
        anims->CrudeSelection(mixamoCurlSet, curlQuery);
      }
    }

    DataSet nativeCurlSet;
    auto nativeQuery = query;
    nativeQuery.properties.Set("specialvar2", 0);
    anims->CrudeSelection(nativeCurlSet, nativeQuery);
    if (nativeCurlSet.empty()) {
      nativeQuery.incomingBodyDirection_ForceLinearity = false;
      anims->CrudeSelection(nativeCurlSet, nativeQuery);
    }

    if (!lastCurlWasMixamo && !mixamoCurlSet.empty()) {
      dataSet = mixamoCurlSet;
    } else if (!nativeCurlSet.empty()) {
      dataSet = nativeCurlSet;
    } else {
      dataSet = mixamoCurlSet;
    }
  } else {
    anims->CrudeSelection(dataSet, query);
  }
  // shot/idle has no ground 180-deg turnaround clip (only 020, 090, and airborne 180_bicycle),
  // so allow walk/180_turn.anim directly from Idle when shooting back-to-goal for an instant first-touch
  // turnaround strike on button release (zero pre-turning during charge, zero stuck charge bar!).
  if (command.desiredFunctionType == e_FunctionType_Shot &&
      query.incomingVelocity == e_Velocity_Idle && query.byOutgoingBallDirection) {
    Vector3 relOut2D = query.outgoingBallDirection.Get2D();
    if (relOut2D.GetLength() > 0.05f &&
        fabs(Vector3(0.0f, -1.0f, 0.0f).GetAngle2D(relOut2D.GetNormalized())) > 105.0f * pi / 180.0f) {
      DataSet turnSet;
      auto turnQuery = query;
      turnQuery.incomingVelocity = e_Velocity_Walk;
      anims->CrudeSelection(turnSet, turnQuery);
      for (int id : turnSet) {
        dataSet.push_back(id);
      }
    }
  }
  if (dataSet.size() == 0 && command.useSpecialVar1 && match->GetBallRetainer() == player) {
    query.properties.Set("specialvar1", 0);
    anims->CrudeSelection(dataSet, query);
  }

  const e_Foot strongFoot = query.strongFoot;
  auto compareStrongFoot = [this, strongFoot](int a, int b) {
    auto usesStrongFoot = [this, strongFoot](int id) {
      Animation *anim = anims->GetAnim(id);
      e_Foot touchFoot = anim->GetCurrentFoot();
      const std::string taggedFoot = anim->GetVariable("touchfoot");
      if (taggedFoot == "left") touchFoot = e_Foot_Left;
      else if (taggedFoot == "right") touchFoot = e_Foot_Right;
      return touchFoot == strongFoot;
    };
    return usesStrongFoot(a) && !usesStrongFoot(b);
  };

  //if (command.desiredFunctionType == e_FunctionType_Special) printf("size: %i\n", dataSet.size());
  if (dataSet.size() == 0) {
    if (command.desiredFunctionType == e_FunctionType_Movement) {
      //if (player->GetDebug()) printf("selected player: ");
      if (Verbose()) printf("no movement animations to begin with (humanoid)\n");
      dataSet.push_back(GetIdleMovementAnimID()); // do with idle anim (should not happen too often, only after weird bumps when there's for example a need for a sprint anim at an impossible body angle, after a trip of whatever)
    } else return false;
  }

  //printf("dataset size after crude selection: %i\n", dataSet.size());

  if (command.useDesiredMovement) {

    Vector3 relDesiredDirection = command.desiredDirection.GetRotated2D(-spatialState.angle);
    float desiredAnimationVelocityFloat = command.desiredVelocityFloat;

    // // special case: 90 degrees cornering is tough with weak foot [hax version]
    // radian angle = command.desiredDirection.GetAngle2D(spatialState.directionVec);
    // if (command.desiredFunctionType == e_FunctionType_BallControl && adaptedDesiredVelocityFloat > dribbleVelocity && spatialState.floatVelocity > dribbleVelocity &&
    //     fabs(angle) > 0.3 * pi && fabs(angle) < 0.8 * pi && angle > 0) adaptedDesiredVelocityFloat = idleVelocity;

    SetMovementSimilarityPredicate(relDesiredDirection, FloatToEnumVelocity(desiredAnimationVelocityFloat));
    SetBodyDirectionSimilarityPredicate(command.desiredLookAt);
    //if (player->GetDebug()) printf("%f\n", command.desiredVelocityFloat);

    /*
    // see what anims are missing for optimum play (for debug)
    if (1 == 2) {// && player->GetDebug()) {
      if (command.desiredFunctionType == e_FunctionType_Movement && command.useDesiredLookAt) {

        DataSet lenientDataSet = dataSet;
        _KeepBestMovementAnims(lenientDataSet, command);
        _KeepBestBodyDirectionAnims(lenientDataSet, command);

        DataSet strictDataSet = dataSet;
        _KeepBestBodyDirectionAnims(strictDataSet, command, false); // removes anims with too much deviation
        _KeepBestMovementAnims(strictDataSet, command); // now can only select best movement anim from this stricter selection
        _KeepBestBodyDirectionAnims(strictDataSet, command);

        SetFootSimilarityPredicate(spatialState.foot);
        std::stable_sort(lenientDataSet.begin(), lenientDataSet.end(), [this](auto a, auto b) { return this->CompareFootSimilarity(a, b); });
        std::stable_sort(strictDataSet.begin(), strictDataSet.end(), [this](auto a, auto b) { return this->CompareFootSimilarity(a, b); });
        SetIncomingVelocitySimilarityPredicate(spatialState.enumVelocity);
        std::stable_sort(lenientDataSet.begin(), lenientDataSet.end(), [this](auto a, auto b) { return this->CompareIncomingVelocitySimilarity(a, b); });
        std::stable_sort(strictDataSet.begin(), strictDataSet.end(), [this](auto a, auto b) { return this->CompareIncomingVelocitySimilarity(a, b); });
        SetIncomingBodyDirectionSimilarityPredicate(spatialState.relBodyDirectionVec);
        std::stable_sort(lenientDataSet.begin(), lenientDataSet.end(), [this](auto a, auto b) { return this->CompareIncomingBodyDirectionSimilarity(a, b); });
        std::stable_sort(strictDataSet.begin(), strictDataSet.end(), [this](auto a, auto b) { return this->CompareIncomingBodyDirectionSimilarity(a, b); });

        // this would mean there's a missing anim: the movement from the strict set with the body dir of the lenient one. check it out
        if (lenientDataSet.at(0) != strictDataSet.at(0)) {
          MissingAnim missingAnim;
          missingAnim.outgoingDirection = ForceIntoPreferredDirectionVec(anims->GetAnim(*lenientDataSet.begin())->GetOutgoingDirection());
          missingAnim.outgoingVelocity = FloatToEnumVelocity(anims->GetAnim(*lenientDataSet.begin())->GetOutgoingVelocity());
          // missingAnim.outgoingBodyDirection = ForceIntoAllowedBodyDirectionVec(anims->GetAnim(*strictDataSet.begin())->GetOutgoingBodyDirection()). // relative to strict
          //                                     GetRotated2D(ForceIntoPreferredDirectionAngle(anims->GetAnim(*strictDataSet.begin())->GetOutgoingAngle())). // make absolute to strict
          //                                     GetRotated2D(-ForceIntoPreferredDirectionAngle(anims->GetAnim(*lenientDataSet.begin())->GetOutgoingAngle())); // make relative to lenient outgoing
          missingAnim.outgoingBodyDirection = ForceIntoAllowedBodyDirectionVec(anims->GetAnim(*strictDataSet.begin())->GetOutgoingBodyDirection(). // relative to strict
                                                                               GetRotated2D(ForceIntoPreferredDirectionAngle(anims->GetAnim(*strictDataSet.begin())->GetOutgoingAngle())). // make absolute to strict
                                                                               GetRotated2D(-ForceIntoPreferredDirectionAngle(anims->GetAnim(*lenientDataSet.begin())->GetOutgoingAngle()))); // make relative to lenient outgoing

          missingAnim.angleDifference = fabs(missingAnim.outgoingBodyDirection.GetAngle2D(anims->GetAnim(*lenientDataSet.begin())->GetOutgoingBodyDirection()));

          if (missingAnim.outgoingVelocity == e_Velocity_Dribble && missingAnim.outgoingBodyDirection.GetDotProduct(Vector3(0, -1, 0)) > 0.96f) {
            printf("*** missing anim detected ***\n");
            printf("* set sizes: lenient: %i, strict %i\n", lenientDataSet.size(), strictDataSet.size());
            printf("* best lenient anim: %s\n", anims->GetAnim(*lenientDataSet.begin())->GetName().c_str());
            printf("* best strict  anim: %s\n", anims->GetAnim(*strictDataSet.begin())->GetName().c_str());
            printf("desired anim: dir %f, %f, %f; velo %i; bodydir(abs) %f, %f, %f\n", missingAnim.outgoingDirection.coords[0], missingAnim.outgoingDirection.coords[1], missingAnim.outgoingDirection.coords[2], missingAnim.outgoingVelocity, missingAnim.outgoingBodyDirection.coords[0], missingAnim.outgoingBodyDirection.coords[1], missingAnim.outgoingBodyDirection.coords[2]);
            printf("*****************************\n");
          }

          match->AddMissingAnim(missingAnim);
        }

      }
    }
    */

    if (player->GetDebug() && spatialDebugPilons && command.desiredFunctionType != e_FunctionType_Movement) {
      SetRedDebugPilon(spatialState.position + command.desiredDirection * (0.55f + command.desiredVelocityFloat * 0.5f));
    }

    if (command.desiredFunctionType == e_FunctionType_Movement) {
      // this makes body dirs lots better, at the cost of less correct movement anims. todo: maybe it's an idea to actually use this, and then allow more deviation in the physics code to fix the incorrect movement.
      //if (command.useDesiredLookAt) _KeepBestBodyDirectionAnims(dataSet, command, false, 0.5f * pi);

      // now strict-select from the remainder
      _KeepBestDirectionAnims(dataSet, command, true);
      if (command.useDesiredLookAt) _KeepBestBodyDirectionAnims(dataSet, command, true);

      if (player->GetDebug() && spatialDebugPilons) {
        if (command.useDesiredLookAt) SetYellowDebugPilon(command.desiredLookAt); else SetYellowDebugPilon(Vector3(0, 0, -10));
        SetBlueDebugPilon(spatialState.position + command.desiredDirection * (0.6f + command.desiredVelocityFloat * 0.5f));
        //printf("%i anims left\n", dataSet.size());
      }

    }

    else if (command.desiredFunctionType == e_FunctionType_BallControl) {
      bool strict = true;
      if (CastPlayer()->AllowLastDitch()) {
        strict = false;
      }
      float allowedBaseAngle = 0.0f * pi;
      int allowedVelocitySteps = 0; // last ditch anims are always allowed > 0 velocity steps, as long as strict is false
      if (command.useDesiredLookAt) _KeepBestBodyDirectionAnims(dataSet, command, strict, allowedBaseAngle); // needed for idle outgoing velo, probably
      _KeepBestDirectionAnims(dataSet, command, strict, allowedBaseAngle, allowedVelocitySteps);

      /*
      if (player->GetDebug()) {
      //  if (command.useDesiredLookAt) SetYellowDebugPilon(command.desiredLookAt);
        SetYellowDebugPilon(spatialState.position + command.desiredDirection * (0.25f + command.desiredVelocityFloat * 0.5f));
      }
      */
    }

    else if (command.desiredFunctionType == e_FunctionType_Trap) {

      /*
      bool haste = false;
      // doesn't work well for long anims: they may be disregarded early on as panicky, yet then missed when we are starting to panic because they have a long 'fadein'
      if (currentAnim->functionType != e_FunctionType_Trap) {
        float hasteFactor = GetHasteFactor(false);
        if (hasteFactor > 0.5f) hasteFactor = true;
        std::string hasteString = hasteFactor ? "YES! PANIC!" : "nah relax bro";
        if (player->GetDebug()) printf("haste: %s: %f\n", hasteString.c_str(), hasteFactor);
      }*/

      //if (player->GetDebug()) relDesiredDirection.Print();

      bool strict = true;
      if (CastPlayer()->AllowLastDitch(false) || _HighOrBouncyBall()) strict = false;
      float allowedBaseAngle = 0.3f * pi;
      int allowedVelocitySteps = 2;
      int bestBallControlQuadrantID = -1;
      _KeepBestDirectionAnims(dataSet, command, strict, allowedBaseAngle, allowedVelocitySteps, bestBallControlQuadrantID);
      if (command.useDesiredLookAt) _KeepBestBodyDirectionAnims(dataSet, command, strict, allowedBaseAngle);
      /*
      if (player->GetDebug()) {
        if (CastPlayer()->AllowLastDitch()) printf("  * lastditch allowed\n");
        if (!strict) printf("  * nonstrict!\n");
        DataSet::iterator iter = dataSet.begin();
        while (iter != dataSet.end()) {
          printf("  candidate: %s\n", anims->GetAnim(*iter)->GetName().c_str());
          iter++;
        }
      }
      */

      if (Verbose()) if (query.allowLastDitchAnims) printf("trap: last ditch allowed\n");

      // when too unlike command's desired movement, just don't go for it (and hope for another ballcontrol/trap anim to save us later on)
      if (!_HighOrBouncyBall() && query.allowLastDitchAnims == false) {
        assert(!dataSet.empty());
        Vector3 desiredMovement = command.desiredDirection * command.desiredVelocityFloat;
        Animation *bestWeGot = anims->GetAnim(*dataSet.begin());
        Vector3 bestWeGotMovement = bestWeGot->GetOutgoingMovement().GetRotated2D(spatialState.angle);
        float currentDesiredDot = command.desiredDirection.GetDotProduct(spatialState.directionVec);

        bool allowAnim = true;

        radian angleDiff = fabs(bestWeGot->GetOutgoingDirection().GetRotated2D(spatialState.angle).GetAngle2D(command.desiredDirection));
        if (angleDiff > 0.375f * pi) { // so we accept at least either 000 or 135 deg anims, which are two common anim types that are often available
          allowAnim = false;
          if (player->GetDebug()) printf(" _1_ ");
        }

        Vector3 desiredBestDiff = bestWeGotMovement - desiredMovement;
        if ( (desiredBestDiff.GetLength() > walkVelocity + 0.5f && currentDesiredDot > 0.0f) ||
             (desiredBestDiff.GetLength() > sprintVelocity + 0.5f && currentDesiredDot <= 0.0f)    ) { // + margin
          allowAnim = false;
          if (player->GetDebug()) printf(" _2_ ");
        }

        if (!allowAnim) {
          if (player->GetDebug()) printf("nope, too wrong! (%s) (%f to %f)\n", bestWeGot->GetName().c_str(), FixAngle(bestWeGot->GetOutgoingDirection().GetAngle2D()), FixAngle(command.desiredDirection.GetRotated2D(-spatialState.angle).GetAngle2D()));
          return false;
        }

      }

    }

    else if (command.desiredFunctionType == e_FunctionType_Interfere) {

      bool strict = false;
      float allowedAngle = 0.3f * pi;
      int allowedVelocitySteps = 1;
      if (command.strictMovement == e_StrictMovement_True) strict = true;

      _KeepBestDirectionAnims(dataSet, command, strict, allowedAngle, allowedVelocitySteps);
      if (command.useDesiredLookAt) _KeepBestBodyDirectionAnims(dataSet, command, strict, allowedAngle);
    }

  }
  //if (CastPlayer()->GetDebug()) printf("dataset size: %i\n", dataSet.size());

  SetNumericVariableSimilarityPredicate("priority", 0);
  #ifdef dataSetSortable
  dataSet.sort([this](auto a, auto b) { return this->CompareNumericVariable(a, b); });
  #else
  std::stable_sort(dataSet.begin(), dataSet.end(), [this](auto a, auto b) { return this->CompareNumericVariable(a, b); });
  #endif

  int desiredIdleLevel = 0;
  if (!match->IsInPlay()) desiredIdleLevel = 2;
  if (match->IsInSetPiece()) desiredIdleLevel = 1;
  else if ((match->GetBall()->Predict(200) - spatialState.position).GetLength() > 16.0f) desiredIdleLevel = 1;
  SetNumericVariableSimilarityPredicate("idlelevel", desiredIdleLevel);
  #ifdef dataSetSortable
  dataSet.sort([this](auto a, auto b) { return this->CompareNumericVariable(a, b); });
  #else
  std::stable_sort(dataSet.begin(), dataSet.end(), [this](auto a, auto b) { return this->CompareNumericVariable(a, b); });
  #endif

  if (isKickingAction && !forceStrongFoot) {
    // Stable tie-break: the following locomotion-foot sort remains primary, so the strong foot
    // never displaces a variant that better fits the current stride.
    #ifdef dataSetSortable
    dataSet.sort(compareStrongFoot);
    #else
    std::stable_sort(dataSet.begin(), dataSet.end(), compareStrongFoot);
    #endif
  }
  SetFootSimilarityPredicate(spatialState.foot);
  #ifdef dataSetSortable
  dataSet.sort([this](auto a, auto b) { return this->CompareFootSimilarity(a, b); });
  #else
  std::stable_sort(dataSet.begin(), dataSet.end(), [this](auto a, auto b) { return this->CompareFootSimilarity(a, b); });
  #endif

  if (command.desiredFunctionType != e_FunctionType_BallControl) {
    SetIncomingBodyDirectionSimilarityPredicate(spatialState.relBodyDirectionVec);
    #ifdef dataSetSortable
    dataSet.sort([this](auto a, auto b) { return this->CompareIncomingBodyDirectionSimilarity(a, b); });
    #else
    std::stable_sort(dataSet.begin(), dataSet.end(), [this](auto a, auto b) { return this->CompareIncomingBodyDirectionSimilarity(a, b); });
    #endif
  }

  // moved down
  SetIncomingVelocitySimilarityPredicate(spatialState.enumVelocity);
  #ifdef dataSetSortable
  dataSet.sort([this](auto a, auto b) { return this->CompareIncomingVelocitySimilarity(a, b); });
  #else
  std::stable_sort(dataSet.begin(), dataSet.end(), [this](auto a, auto b) { return this->CompareIncomingVelocitySimilarity(a, b); });
  #endif

// disabled, are deleted earlier on anyways (not for all types yet! todo!)
/*
  if (command.useDesiredLookAt) {
    SetBodyDirectionSimilarityPredicate(command.desiredLookAt, command.desiredDirection);
    #ifdef dataSetSortable
    dataSet.sort([this](auto a, auto b) { return this->CompareBodyDirectionSimilarity(a, b); });
    #else
    std::stable_sort(dataSet.begin(), dataSet.end(), [this](auto a, auto b) { return this->CompareBodyDirectionSimilarity(a, b); });
    #endif
  }
*/

  // OLD METHOD
  if (command.useDesiredTripDirection) {
    Vector3 relDesiredTripDirection = command.desiredTripDirection.GetRotated2D(-spatialState.angle);
    SetTripDirectionSimilarityPredicate(relDesiredTripDirection);
    #ifdef dataSetSortable
    dataSet.sort([this](auto a, auto b) { return this->CompareTripDirectionSimilarity(a, b); });
    #else
    std::stable_sort(dataSet.begin(), dataSet.end(), [this](auto a, auto b) { return this->CompareTripDirectionSimilarity(a, b); });
    #endif
    //if (player->GetDebug() && command.desiredFunctionType == e_FunctionType_Trip) SetRedDebugPilon(player->GetPosition() + command.desiredTripDirection * 5);
  }

  // OLD METHOD
  if (command.desiredFunctionType != e_FunctionType_Movement) {
    #ifdef dataSetSortable
    dataSet.sort([this](auto a, auto b) { return this->CompareBaseanimSimilarity(a, b); });
    #else
    std::stable_sort(dataSet.begin(), dataSet.end(), [this](auto a, auto b) { return this->CompareBaseanimSimilarity(a, b); });
    #endif
  }

  if (command.desiredFunctionType == e_FunctionType_Deflect) {
    // Route catchable shots to catch clips and hard/fast shots to parry/block/dive clips BEFORE
    // starting the animation, so a catch animation never plays while the ball parries away!
    bool preferCatch = !command.touchInfo.useSyntheticBallTarget;
    if (!command.onlyDeflectAnimsThatPickupBall && !command.touchInfo.useSyntheticBallTarget) {
      const Vector3 predV = match->GetBall()->GetMovement();
      const float gkSkill = clamp(GetGoalkeeperSkill(), 0.15f, 1.0f);
      const float veloDiff = NormalizedClamp((predV - player->GetMovement()).GetLength(), 0.0f, 40.0f);
      float reactDiff = 0.0f;
      Player *oppLast = match->GetTeam(abs(team->GetID() - 1))->GetLastTouchPlayer();
      if (oppLast) {
        reactDiff = std::pow(oppLast->GetLastTouchBias(1200 - player->GetStat("physical_reaction") * 400), 0.6f);
      }
      const float retainThresh = 0.7f - gkSkill * 0.4f;
      if ((1.0f - veloDiff) * (1.0f - reactDiff) < retainThresh * 1.05f || predV.GetLength() > 21.0f + gkSkill * 6.0f) {
        preferCatch = false;
      }
    }
    auto compareDeflectOrder = [this, preferCatch](int a, int b) {
      const bool catchA = (anims->GetAnim(a)->GetVariable("outgoing_retain_state").compare("") != 0);
      const bool catchB = (anims->GetAnim(b)->GetVariable("outgoing_retain_state").compare("") != 0);
      if (catchA != catchB) {
        return preferCatch ? catchA : !catchA;
      }
      const float prioA = (float)atof(anims->GetAnim(a)->GetVariable("keeper_priority").c_str());
      const float prioB = (float)atof(anims->GetAnim(b)->GetVariable("keeper_priority").c_str());
      if (prioA != prioB) return prioA > prioB;
      return false;
    };
    #ifdef dataSetSortable
    dataSet.sort(compareDeflectOrder);
    #else
    std::stable_sort(dataSet.begin(), dataSet.end(), compareDeflectOrder);
    #endif
  }

  if (wantCurlFoot) {
    // Prioritize clips whose kicking foot (touchfoot) matches the planned inside-of-foot curl
    // direction (curl < 0 -> CCW / bend left -> right foot; curl > 0 -> CW / bend right -> left foot)
    // so an inside-of-foot animation never plays with an outside-of-foot (trivela) trajectory.
    auto compareCurlFoot = [this, desiredCurlFoot](int a, int b) {
      auto matchesCurlFoot = [this, desiredCurlFoot](int id) {
        Animation *anim = anims->GetAnim(id);
        const std::string taggedFoot = anim->GetVariable("touchfoot");
        if (taggedFoot == "left") return desiredCurlFoot == e_Foot_Left;
        if (taggedFoot == "right") return desiredCurlFoot == e_Foot_Right;
        return anim->GetCurrentFoot() == desiredCurlFoot;
      };
      return matchesCurlFoot(a) && !matchesCurlFoot(b);
    };
    #ifdef dataSetSortable
    dataSet.sort(compareCurlFoot);
    #else
    std::stable_sort(dataSet.begin(), dataSet.end(), compareCurlFoot);
    #endif
  }

  /*
  DataSet::iterator iter = dataSet.begin();
  while (iter != dataSet.end()) {
    Animation *anim = anims->GetAnim(*iter);
    if (player->GetDebug()) printf("animname: %s\n", anim->GetName().c_str());
    iter++;
  }
  */

  int selectedAnimID = -1;
  std::vector<Vector3> positions_tmp;
  int touchFrame_tmp = -1;
  float radiusOffset_tmp = 0.0f;
  Vector3 touchPos_tmp;
  Vector3 fullActionSmuggle_tmp;
  Vector3 actionSmuggle_tmp;
  radian rotationSmuggle_tmp = 0;

  if (dataSet.size() == 0 && command.desiredFunctionType == e_FunctionType_Movement) {
    if (Verbose()) printf("no movement animations left (humanoid)\n");
    dataSet.push_back(GetIdleMovementAnimID()); // do with idle anim (should not happen too often, only after weird bumps when there's for example a need for a sprint anim at an impossible body angle, after a trip of whatever)
  }

  //if (player->GetDebug()) printf("chosen: %s\n", anims->GetAnim(*dataSet.begin())->GetName().c_str());

  Vector3 desiredBodyDirectionRel = Vector3(0, -1, 0);
  if (command.useDesiredLookAt) desiredBodyDirectionRel = (command.desiredLookAt - (spatialState.position + spatialState.movement * 0.1f)).GetNormalized(Vector3(0, -1, 0)).GetRotated2D(-spatialState.angle); // todo: this is a hax, fix that

  if (command.desiredFunctionType == e_FunctionType_Movement ||
      command.desiredFunctionType == e_FunctionType_Trip ||
      command.desiredFunctionType == e_FunctionType_Special) {

    selectedAnimID = *dataSet.begin();
    Animation *nextAnim = anims->GetAnim(selectedAnimID);
    Vector3 desiredMovement = command.desiredDirection * command.desiredVelocityFloat;
    if (command.desiredDirection.coords[2] != 0.0f) {
      command.desiredDirection.Print();
      printf("functiontype %i\n", command.desiredFunctionType);
    }
    assert(desiredMovement.coords[2] == 0.0f);
    Vector3 physicsVector = CalculatePhysicsVector(nextAnim, command.useDesiredMovement, desiredMovement, command.useDesiredLookAt, desiredBodyDirectionRel, positions_tmp, rotationSmuggle_tmp);
  }
  else if (command.desiredFunctionType == e_FunctionType_BallControl) {
    if (NeedTouch(*dataSet.begin(), command)) {
      float hasteFactor = GetHasteFactor(false);
      selectedAnimID = GetBestCheatableAnimID(dataSet, command.useDesiredMovement, command.desiredDirection, command.desiredVelocityFloat, command.useDesiredLookAt, desiredBodyDirectionRel, positions_tmp, touchFrame_tmp, radiusOffset_tmp, touchPos_tmp, fullActionSmuggle_tmp, actionSmuggle_tmp, rotationSmuggle_tmp, hasteFactor, localInterruptAnim, command.touchInfo, preferPassAndShot);
    }
  }
  else if (command.desiredFunctionType == e_FunctionType_Trap ||
           command.desiredFunctionType == e_FunctionType_Interfere ||
           command.desiredFunctionType == e_FunctionType_Deflect) {
    float hasteFactor = GetHasteFactor(false);
    selectedAnimID = GetBestCheatableAnimID(dataSet, command.useDesiredMovement, command.desiredDirection, command.desiredVelocityFloat, command.useDesiredLookAt, desiredBodyDirectionRel, positions_tmp, touchFrame_tmp, radiusOffset_tmp, touchPos_tmp, fullActionSmuggle_tmp, actionSmuggle_tmp, rotationSmuggle_tmp, hasteFactor, localInterruptAnim, command.touchInfo, preferPassAndShot);
  }
  else if (command.desiredFunctionType == e_FunctionType_ShortPass ||
           command.desiredFunctionType == e_FunctionType_LongPass ||
           command.desiredFunctionType == e_FunctionType_HighPass ||
           command.desiredFunctionType == e_FunctionType_Shot) {
    float hasteFactor = GetHasteFactor(false);
    selectedAnimID = GetBestCheatableAnimID(dataSet, command.useDesiredMovement, command.desiredDirection, command.desiredVelocityFloat, command.useDesiredLookAt, desiredBodyDirectionRel, positions_tmp, touchFrame_tmp, radiusOffset_tmp, touchPos_tmp, fullActionSmuggle_tmp, actionSmuggle_tmp, rotationSmuggle_tmp, hasteFactor, localInterruptAnim, command.touchInfo, preferPassAndShot);
    if (selectedAnimID == -1 && !chipFallbackDataSet.empty()) {
      selectedAnimID = GetBestCheatableAnimID(chipFallbackDataSet, command.useDesiredMovement, command.desiredDirection, command.desiredVelocityFloat, command.useDesiredLookAt, desiredBodyDirectionRel, positions_tmp, touchFrame_tmp, radiusOffset_tmp, touchPos_tmp, fullActionSmuggle_tmp, actionSmuggle_tmp, rotationSmuggle_tmp, hasteFactor, localInterruptAnim, command.touchInfo, preferPassAndShot);
    }
/*
    if (player->GetDebug()) {
      if (CastPlayer()->AllowLastDitch()) printf("  * lastditch allowed\n");
      DataSet::iterator iter = dataSet.begin();
      while (iter != dataSet.end()) {
        printf("  candidate: %s\n", anims->GetAnim(*iter)->GetName().c_str());
        iter++;
      }
    }
*/
  }
  else if (command.desiredFunctionType == e_FunctionType_Sliding) {
    float hasteFactor = GetHasteFactor(false);
    selectedAnimID = GetBestCheatableAnimID(dataSet, command.useDesiredMovement, command.desiredDirection, command.desiredVelocityFloat, command.useDesiredLookAt, desiredBodyDirectionRel, positions_tmp, touchFrame_tmp, radiusOffset_tmp, touchPos_tmp, fullActionSmuggle_tmp, actionSmuggle_tmp, rotationSmuggle_tmp, hasteFactor, localInterruptAnim, command.touchInfo);
    if (selectedAnimID == -1) {
      if (dataSet.size() > 0) {
        selectedAnimID = *dataSet.begin();
        Animation *nextAnim = anims->GetAnim(selectedAnimID);
        Vector3 desiredMovement = command.desiredDirection * command.desiredVelocityFloat;
        assert(desiredMovement.coords[2] == 0.0f);
        Vector3 physicsVector = CalculatePhysicsVector(nextAnim, command.useDesiredMovement, desiredMovement, command.useDesiredLookAt, desiredBodyDirectionRel, positions_tmp, rotationSmuggle_tmp);
      }
    }
  }

  // check if we really want to requeue; if the anim we dug up is actually better than the current

  if (localInterruptAnim == e_InterruptAnim_ReQueue && selectedAnimID != -1 && currentAnim->positions.size() > 1 && positions_tmp.size() > 1) {

    // don't requeue to same quadrant
    if (currentAnim->functionType == command.desiredFunctionType &&

        ((FloatToEnumVelocity(currentAnim->anim->GetOutgoingVelocity()) != e_Velocity_Idle &&
          currentAnim->anim->GetVariable("quadrant_id").compare(anims->GetAnim(selectedAnimID)->GetVariable("quadrant_id")) == 0)
          ||
         ((FloatToEnumVelocity(currentAnim->anim->GetOutgoingVelocity()) == e_Velocity_Idle && FloatToEnumVelocity(anims->GetAnim(selectedAnimID)->GetOutgoingVelocity()) == e_Velocity_Idle) &&
          fabs((ForceIntoPreferredDirectionAngle(currentAnim->anim->GetOutgoingAngle()) - ForceIntoPreferredDirectionAngle(anims->GetAnim(selectedAnimID)->GetOutgoingAngle()))) < 0.06f * pi))
       ) {

      selectedAnimID = -1;
      if (player->GetDebug() && !IsReleaseVersion()) printf("rejecting requeue anim for leading into the same quadrant (type: %i)\n", command.desiredFunctionType);
    }
  }


  // make it so

  if (selectedAnimID != -1) {

    /*
    if (command.desiredFunctionType != e_FunctionType_Movement) {
      if (player->GetDebug()) {
        SetGreenDebugPilon(Vector3(0, 0, -1));
        SetYellowDebugPilon(Vector3(0, 0, -1));
        SetRedDebugPilon(Vector3(0, 0, -1));
      }
    }
    */

    *previousAnim = *currentAnim;

    currentAnim->anim = anims->GetAnim(selectedAnimID);
    currentAnim->id = selectedAnimID;
    currentAnim->functionType = command.desiredFunctionType;//StringToFunctionType(currentAnim->anim->GetVariable("type"));
    currentAnim->frameNum = 0;
    currentAnim->touchFrame = touchFrame_tmp;
    currentAnim->originatingInterrupt = localInterruptAnim;
    currentAnim->radiusOffset = radiusOffset_tmp;
    currentAnim->touchPos = touchPos_tmp;
    if (useAlignedKeeperDistribution) {
      // Pivot smoothly from the keeper's previous facing into the throw/kick run-up angle
      // so frame 0 has zero snap and the windup, drop, and release point straight at the target.
      currentAnim->rotationSmuggle.begin = ModulateIntoRange(-pi, pi, savedSpatialState.bodyAngle - spatialState.angle);
      currentAnim->rotationSmuggle.end = 0.0f;
    } else {
      currentAnim->rotationSmuggle.begin = clamp(ModulateIntoRange(-pi, pi, spatialState.relBodyAngleNonquantized - currentAnim->anim->GetIncomingBodyAngle()) * bodyRotationSmoothingFactor, -bodyRotationSmoothingMaxAngle * (currentAnim->functionType == e_FunctionType_Movement ? 1.0f : 0.5f), bodyRotationSmoothingMaxAngle * (currentAnim->functionType == e_FunctionType_Movement ? 1.0f : 0.5f));
      currentAnim->rotationSmuggle.end = rotationSmuggle_tmp;
    }
    currentAnim->rotationSmuggleOffset = 0;
    currentAnim->fullActionSmuggle = fullActionSmuggle_tmp;
    currentAnim->actionSmuggle = actionSmuggle_tmp;
    currentAnim->actionSmuggleOffset = Vector3(0);
    currentAnim->actionSmuggleSustain = Vector3(0); // calculated below
    currentAnim->actionSmuggleSustainOffset = Vector3(0);
    currentAnim->movementSmuggle = Vector3(0); // needs to be reset here, else the previous calc is used in upcoming 'calculatemovementsmuggle'
    currentAnim->movementSmuggleOffset = Vector3(0);
    currentAnim->incomingMovement = spatialState.movement;
    currentAnim->outgoingMovement = CalculateOutgoingMovement(positions_tmp);
    currentAnim->positions.clear();
    currentAnim->positions.assign(positions_tmp.begin(), positions_tmp.end());
    currentAnim->positionOffset = Vector3(0);
    currentAnim->originatingCommand = command;
    currentAnim->movementSmuggle = CalculateMovementSmuggle(command.desiredDirection, command.desiredVelocityFloat);
    currentAnim->movementSmuggleOffset = Vector3(0);

/*
    // visualise difference between what we wanted and what we got
    if (player->GetDebug()) {
      if (command.desiredFunctionType == e_FunctionType_Movement) {
        SetBlueDebugPilon(spatialState.position + currentAnim->outgoingMovement);
        SetRedDebugPilon(spatialState.position + currentAnim->originatingCommand.desiredDirection * currentAnim->originatingCommand.desiredVelocityFloat);
        SetYellowDebugPilon(spatialState.position + currentAnim->originatingCommand.desiredDirection * command.desiredVelocityFloat);
      }
    }
*/

/*
    // calculate actionsmugglesustain ** todo: broken!
    if (currentAnim->touchFrame != -1) {
      //int sustainFrames = currentAnim->anim->GetEffectiveFrameCount() - currentAnim->touchFrame - 1;
      currentAnim->actionSmuggleSustain = currentAnim->actionSmuggle * actionSmuggleSustainFactor;

      // only have a sustain when it makes the player brake
      // todo: make more precise, based on mps
      if (spatialState.movement.GetLength() < (spatialState.movement + currentAnim->actionSmuggleSustain).GetLength()) currentAnim->actionSmuggleSustain = Vector3(0);

      //if (currentAnim->functionType == e_FunctionType_Deflect || currentAnim->functionType == e_FunctionType_Sliding) {
      //  currentAnim->actionSmuggleSustain *= 0.2f;
      //}
      assert(currentAnim->actionSmuggleSustain.coords[2] == 0.0f);
    }
*/

    spatialGuard.active = false;
    return true;
  }

  return false;
}

bool Humanoid::NeedTouch(int animID, const PlayerCommand &command) {

  // when idle (and desiredvelo is idle as well), don't want to touch the ball every frame

  Animation *anim = anims->GetAnim(animID);

  if (FloatToEnumVelocity(anim->GetOutgoingVelocity() != e_Velocity_Idle)) return true;
  if (command.desiredVelocityFloat > idleDribbleSwitch) return true;
  if (fabs(match->GetBall()->GetMovement().GetLength()) > 2.0f) return true;

  Vector3 animMovement = anim->GetOutgoingMovement().GetRotated2D(spatialState.angle) * 0.3f + spatialState.movement * 0.7f;
  // todo: fix this ugly and averagely functioning code :p
  //if (FloatToEnumVelocity(anim->GetOutgoingVelocity()) == e_Velocity_Idle) {
  //  animMovement += anim->GetOutgoingBodyDirection().GetRotated2D(spatialState.angle) * 0.2;
  //}
  float animVelo = animMovement.GetLength();
  animMovement.Normalize(spatialState.directionVec);
  animMovement *= spatialState.movement.GetLength() * 0.8f + animVelo * 0.2f;

  Vector3 ballMovement = (currentMentalImage->GetBallPrediction(250).Get2D() - currentMentalImage->GetBallPrediction(240).Get2D()) * 100;

  if (fabs(anim->GetOutgoingAngle()) > 0.125f * pi) return true;

  float distanceDeviation = (animMovement - ballMovement).GetLength();
  if (distanceDeviation >= 2.0) return true;

  float velocityDeviation = animMovement.GetLength() - ballMovement.GetLength(); // negative == ball is faster
  if (velocityDeviation < -1.4 || velocityDeviation >= 0.7) return true;

  if (FloatToEnumVelocity(anim->GetOutgoingVelocity()) != e_Velocity_Idle) {
    float angleDeviation = animMovement.GetNormalized(spatialState.directionVec).GetDotProduct(ballMovement.GetNormalized(spatialState.directionVec));
    if (angleDeviation < 0.975) return true;
  }

  return false;
}

float Humanoid::GetBodyBallDistanceAdvantage(const Animation *anim, e_FunctionType functionType, const Vector3 &animTouchMovement, const Vector3 &touchMovement, const Vector3 &incomingMovement, const Vector3 &outgoingMovement, radian outgoingAngle, /*const Vector3 &animBallToBall2D, */const Vector3 &bodyPos, const Vector3 &FFO, const Vector3 &animBallPos2D, const Vector3 &actualBallPos2D, const Vector3 &ballMovement2D, float radiusFactor, float radiusCheatDistance, float decayPow, bool debug) const {

  assert(touchMovement.coords[2] == 0.0f);
  assert(bodyPos.coords[2] == 0.0f);

  // super simplistic debug version
  //if (animBallPos2D.GetDistance(actualBallPos2D) < radiusFactor * 1.0) return 1.0f; else return 0.0f;

  float touchVelocity = touchMovement.GetLength();
  float animTouchVelocity = animTouchMovement.GetLength();
  float highestTouchVelocity = (animTouchVelocity > touchVelocity) ? animTouchVelocity : touchVelocity;

  float incomingVelocity = incomingMovement.GetLength();
  float outgoingVelocity = outgoingMovement.GetLength();
  float averageInOutVelocity = (incomingMovement + outgoingMovement).GetLength() * 0.5f;
  float highestInOutVelocity = (incomingVelocity > outgoingVelocity) ? incomingVelocity : outgoingVelocity;

  float highestVelocity = (highestTouchVelocity > highestInOutVelocity) ? highestTouchVelocity : highestInOutVelocity;

  float velocityChange = outgoingVelocity - incomingVelocity;
  float velocityChange_mps = velocityChange / (anim->GetFrameCount() * 0.01f);


  float bodyAnimBallBonus = 1.0f - curve(NormalizedClamp(((bodyPos + FFO.GetNormalized(0) * 0.1f) - animBallPos2D).GetLength(), 0.0f, 0.7f), 0.7f); // less FFO feels better
  float bodyActualBallBonus = 1.0f - curve(NormalizedClamp(((bodyPos + FFO.GetNormalized(0) * 0.1f) - actualBallPos2D).GetLength(), 0.0f, 0.7f), 0.4f);
  float velocityBonus = 1.0f - NormalizedClamp(averageInOutVelocity, idleVelocity, sprintVelocity);
  float velocityChangeBonus = 1.0f - NormalizedClamp(velocityChange_mps / 20.0f, -1.0f, 1.0f);


  float radius = radiusFactor;
  radius *= 1.0f +
            1.0f * bodyAnimBallBonus +
            0.6f * bodyActualBallBonus +
            0.8f * bodyAnimBallBonus * bodyActualBallBonus +
            0.0f * velocityChangeBonus +
            1.0f * velocityBonus;

  // more cheat for faster balls. rationale: with the current system, points in time are used as 'check if legal ball touch', while in reality, this is a continuum.
  // in other words, faster balls have an unrealistic disadvantage in this system. this tries to restore this balance. however; this widens the ball touch area, while
  // a better solution would be to actually somehow increase the number of checked points (or rather, to just check against the continuum instead of against points)
  //radius *= 0.5f + clamp((ballMovement2D - touchMovement).GetLength() * 0.1f, 0.0f, 1.5f);

  float effectiveRadiusCheatDistance = radiusCheatDistance;

  Vector3 outgoingDirection;
  if (FloatToEnumVelocity(outgoingMovement.GetLength()) == e_Velocity_Idle) {
    outgoingDirection = Vector3(0, -1, 0).GetRotated2D(outgoingAngle);
  } else {
    outgoingDirection = outgoingMovement.GetNormalized();
  }


  Vector3 behindVectorUnscaled = -(incomingMovement * 0.1f + touchMovement * 0.2f + outgoingMovement * 0.7f);
  Vector3 behindVector =
      behindVectorUnscaled.GetNormalized(0) *
      std::pow(
          NormalizedClamp(behindVectorUnscaled.GetLength(), 0, sprintVelocity),
          0.5f);

  // cornering with a more centered behindvector for 'richer' range
  float dot = Vector3(0, -1, 0).GetDotProduct(outgoingDirection);
  dot = 0.5f + clamp(dot * 0.5f + 0.5f, 0.0f, 1.0f) * 0.5f;
  behindVector *= dot;

  Vector3 animToActualBall = actualBallPos2D - animBallPos2D;

  bool deformArea = true;
  if (deformArea) {
    Vector3 straightAngleVectorUnscaled = incomingMovement;
    Vector3 straightAngleVector = straightAngleVectorUnscaled.GetNormalized(outgoingDirection);
    radian toStraightAngle = Vector3(0, -1, 0).GetAngle2D(straightAngleVector);

    // rotate animball to actualball vec into outgoing direction so we can do funky stuff with it
    animToActualBall.Rotate2D(toStraightAngle);

    // cheating to the side (lateral) (as seen from the outgoing direction vector) is harder at high velos (effectively changes cheat circle into ellipse)
    float lateralRadiusFactor =
        0.6f -
        0.3f * std::pow(NormalizedClamp(straightAngleVectorUnscaled.GetLength(),
                                        idleVelocity, sprintVelocity),
                        0.7f);
    animToActualBall.coords[0] /= lateralRadiusFactor; // coords[0] is now the lateral component
    radius *= std::pow(
        1.0f / lateralRadiusFactor,
        0.5f);  // make sure we stick with the same surface area (= pi * r ^ 2,
                // so just take the sqrt of lateralradiusfactor, which is
                // effectively a surface area multiplier)
    /*
    // brick wall: if balls are beyond animtouchpos in outgoingDirection territory, cut off at higher speeds and such
    if (animToActualBall.coords[1] < 0.0f) {
      //float brickWallDistanceFactor = 1.0f - NormalizedClamp(averageInOutVelocity, 0.0f, sprintVelocity);
      //float brickWallDistance = radiusFactor * brickWallDistanceFactor * 2.0f;
      //animToActualBall.coords[1] *= 1.0f + pow(averageInOutVelocity, 1.5f)
    * radiusFactor * 5.0f; animToActualBall.coords[1] *= 1.0f +
    pow(averageInOutVelocity, 1.5f) * radiusFactor * 0.4f;
    }
    */
    // rotate back and act like nothing happened
    animToActualBall.Rotate2D(-toStraightAngle);
  }


  // do some magic

  Vector3 adaptedActualBallPos2D = animBallPos2D + animToActualBall;

  float radiusCheatBehindBias = 0.6f; // how much the radiuscheat heeds behindvec
  Vector3 behindCenter = animBallPos2D + behindVector * (radius + (effectiveRadiusCheatDistance * radiusCheatBehindBias)) * cheatFactor;

  float result = 1.0f;
  float allowedRadius = (radius + effectiveRadiusCheatDistance) * cheatFactor + cheatDistanceBonus;
  if (adaptedActualBallPos2D.GetDistance(behindCenter) > allowedRadius) { result = 0.0f; stat_GetBodyBallDistanceAdvantage_RadiusDeny++; }

  if (debug && player->GetDebug() && anim->GetName().find("180_decel.anim") != std::string::npos) {
    //SetRedDebugPilon(spatialState.position + adaptedAnimBallPos2D.GetRotated2D(spatialState.angle));
    // printf("spatialstate.position, animball, behindcenter, behindvec, test\n");
    // spatialState.position.Print();
    // adaptedAnimBallPos2D.Print();
    // behindCenter.Print();
    // behindVector.Print();
    //(spatialState.position + (behindCenter - behindVector * radius * cheatFactor * 0.5f).GetRotated2D(spatialState.angle)).Print();

    // SetRedDebugPilon(spatialState.position + (behindCenter - behindVector * (radius + (effectiveRadiusCheatDistance * radiusCheatBehindBias)) * cheatFactor).GetRotated2D(spatialState.angle));
    // SetYellowDebugPilon(spatialState.position + (behindCenter + behindVector * (radius + (effectiveRadiusCheatDistance * radiusCheatBehindBias)) * cheatFactor).GetRotated2D(spatialState.angle));
    SetRedDebugPilon(spatialState.position + (behindCenter - (incomingMovement.GetNormalized(outgoingDirection) * ((radius + effectiveRadiusCheatDistance) * cheatFactor + cheatDistanceBonus))).GetRotated2D(spatialState.angle));
    SetYellowDebugPilon(spatialState.position + (behindCenter + (incomingMovement.GetNormalized(outgoingDirection) * ((radius + effectiveRadiusCheatDistance) * cheatFactor + cheatDistanceBonus))).GetRotated2D(spatialState.angle));
    SetGreenDebugPilon(spatialState.position + adaptedActualBallPos2D.GetRotated2D(spatialState.angle));
    // SetGreenDebugPilon(spatialState.position + behindVector.GetRotated2D(spatialState.angle));

    //SetRedDebugPilon(spatialState.position + ((bodyPos + FFO.GetNormalized(0) * 0.15f + test) - actualBallPos2D).GetRotated2D(spatialState.angle));
    //SetGreenDebugPilon(spatialState.position + (center + Vector3(0, -allowedRadius, 0)).GetRotated2D(spatialState.angle));
    //SetYellowDebugPilon(spatialState.position + (center + Vector3(0, allowedRadius, 0)).GetRotated2D(spatialState.angle));
    //SetYellowDebugPilon(spatialState.position + adaptedAnimBallPos2D.GetRotated2D(spatialState.angle) + behindVector.GetRotated2D(spatialState.angle) * 4.0f);
  }

  //if (behindVector.GetDotProduct((actualBallPos2D - adaptedAnimBallPos2D).GetNormalized(0)) < 0) result = 0.0f;

  return result;
}

signed int Humanoid::GetBestCheatableAnimID(const DataSet &sortedDataSet, bool useDesiredMovement, const Vector3 &desiredDirection, float desiredVelocityFloat, bool useDesiredBodyDirection, const Vector3 &desiredBodyDirectionRel, std::vector<Vector3> &positions_ret, int &animTouchFrame_ret, float &radiusOffset_ret, Vector3 &touchPos_ret, Vector3 &fullActionSmuggle_ret, Vector3 &actionSmuggle_ret, radian &rotationSmuggle_ret, float hasteFactor, e_InterruptAnim localInterruptAnim, const TouchInfo &touchInfo, bool preferPassAndShot) const {

  // never allow touchanims when someone else is holding the ball in his/her hands
  if (match->GetBallRetainer() != 0 && match->GetBallRetainer() != player) return -1;

  Vector3 incomingMovement = spatialState.movement.GetRotated2D(-spatialState.angle);

  signed int bestAnimID = -1;
  Vector3 bestActionSmuggleVec2D;
  Vector3 bestTouchMovementAbs;

  DataSet::const_iterator iter = sortedDataSet.begin();

  Vector3 desiredMovement = desiredDirection * desiredVelocityFloat;

  float playerHeight = player->GetPlayerData()->GetHeight();

  e_FunctionType functionType = StringToFunctionType(anims->GetAnim(*iter)->GetAnimType());

  radian rotationSmuggle_ret_tmp = 0;
  radian predictedAngle = 0;
  Vector3 adaptedOutgoingMovement;

  Vector3 dud;

  bool found = false;
  const Match::PenaltyDiveDebugConfig &penDbg = match->GetPenaltyDiveDebug();
  const bool usePenaltyBestFit =
      (functionType == e_FunctionType_Deflect) && touchInfo.useSyntheticBallTarget && penDbg.bestFitClip;
  const bool useArenaCurlBestFit =
      functionType == e_FunctionType_Shot &&
      touchInfo.shotType == e_ShotType_Curl &&
      !sortedDataSet.empty() &&
      atoi(anims->GetAnim(*sortedDataSet.begin())->GetVariable("specialvar2").c_str()) == 5;
  const bool useBestFit = usePenaltyBestFit || useArenaCurlBestFit;
  float bestPenaltyScore = 1e9f;
  std::vector<Vector3> bestPositions;
  radian bestRotationSmuggle = 0;
  radian bestPredictedAngle = 0;
  Vector3 bestAdaptedOutgoingMovement;

  while (iter != sortedDataSet.end() && (found == false || useBestFit)) {

    Animation *anim = anims->GetAnim(*iter);
    if (touchInfo.useSyntheticBallTarget) {
      if (atof(anim->GetVariable("no_penalty").c_str()) > 0.0) {
        iter++;
        continue;
      }
      if (!penDbg.allowMixamo && atof(anim->GetVariable("keeper_priority").c_str()) > 0.0) {
        iter++;
        continue;
      }
      if (penDbg.skipCompactBlocks) {
        const std::string &aname = anim->GetName();
        const float targetLat = fabs((touchInfo.syntheticBallTarget - spatialState.position).GetRotated2D(-spatialState.angle).coords[0]);
        if (targetLat > 0.5f) {
          if (aname.find("body_block_compact") != std::string::npos ||
              aname.find("000_high_deflect_sideclose") != std::string::npos ||
              aname.find("000_high_deflect_close") != std::string::npos) {
            iter++;
            continue;
          }
        }
      }
    }
    bool isBase = (anim->GetVariable("baseanim").compare("true") == 0);

    const std::vector<Vector3> &origPositionCache = match->GetAnimPositionCache(anim);

    assert(desiredMovement.coords[2] == 0.0f);

    Vector3 physicsVector = CalculatePhysicsVector(anim, useDesiredMovement, desiredMovement, useDesiredBodyDirection, desiredBodyDirectionRel, positions_ret, rotationSmuggle_ret_tmp);

    // anim space!
    predictedAngle = anim->GetOutgoingAngle() + rotationSmuggle_ret_tmp;
    predictedAngle = ModulateIntoRange(-pi, pi, predictedAngle);

    // iterate all possible touches of this anim
    int touchNum = 0;
    Vector3 animBallPos;
    int animTouchFrame;

    Quaternion animBodyRot;
    Vector3 animBodyPos;
    Vector3 bodyPos;
    Vector3 prevBodyPos;

    Vector3 outgoingMovement = CalculateOutgoingMovement(positions_ret).GetRotated2D(-spatialState.angle);
    adaptedOutgoingMovement = outgoingMovement; // may be changed into touchMovement later on, when an anim is found

    int frameCount = anim->GetEffectiveFrameCount();

    std::shared_ptr<FootballAnimationExtension> footballExtension = blunted::static_pointer_cast<FootballAnimationExtension>(anim->GetExtension("football"));

    int totalTouches = footballExtension->GetTouchCount();
    std::vector<int> touchIDs(totalTouches);
    int count = 0;

    int defaultTouchFrame = atoi(anim->GetVariable("touchframe").c_str());
    assert(defaultTouchFrame >= 0 && defaultTouchFrame < frameCount);

    // first the middle one down to the first
    for (int i = totalTouches / 2; i > -1; i--) {
      touchIDs[count] = i;
      count++;
    }
    // then the 1-after-middle one and upwards
    for (int i = totalTouches / 2 + 1; i < totalTouches; i++) {
      touchIDs[count] = i;
      count++;
    }

    while (touchNum < totalTouches && (found == false || usePenaltyBestFit)) {

      bool exists = footballExtension->GetTouch(touchIDs[touchNum], animBallPos, animTouchFrame);
      assert(exists);

      //if (player->GetDebug()) printf("anim: %s, animTouchFrame: %i, touchIDs[touchNum]: %i, touchNum: %i, totalTouches: %i, defaultTouchFrame: %i\n", anim->GetName().c_str(), animTouchFrame, touchIDs[touchNum], touchNum, totalTouches, defaultTouchFrame);

      // out of bounds or outside keeper's penalty box? (skipped for a synthetic penalty-dive target:
      // the real ball may already be past the line at a far dive's late touch frame)
      if (match->GetBallRetainer() != player && !touchInfo.useSyntheticBallTarget) {
        Vector3 absBallPos = match->GetBall()->Predict(animTouchFrame * 10);
        if (fabs(absBallPos.coords[0]) > pitchHalfW + lineHalfW + 0.11f ||
            fabs(absBallPos.coords[1]) > pitchHalfH + lineHalfW + 0.11f) {
          touchNum++;
          continue;
        }
        if (functionType == e_FunctionType_Deflect) {
          if (fabs(absBallPos.coords[1]) > keeperBoxHalfWidth - 0.15f ||
              absBallPos.coords[0] * -team->GetSide() > -pitchHalfW + keeperBoxDepth - 0.15f) {
            touchNum++;
            continue;
          }
        }
      }


      //if (player->GetDebug()) printf("touchNum: %i, touchID: %i, animTouchFrame: %i, defaultTouchFrame: %i, touchFrameAwkwardness: %f\n", touchNum, touchIDs[touchNum], animTouchFrame, defaultTouchFrame, touchFrameAwkwardness);

      Vector3 touchMovement = CalculateMovementAtFrame(positions_ret, animTouchFrame).GetRotated2D(-spatialState.angle);
      Vector3 animTouchMovement = CalculateMovementAtFrame(origPositionCache, animTouchFrame);// already anim space so no: .GetRotated2D(-spatialState.angle);

      Vector3 ballPos, ballMovement;
      if (touchInfo.useSyntheticBallTarget) {
        // Penalty dive (spec §9, #33): pick the dive clip at the zone's far edge instead of the
        // real ball, so the far lunge clip is chosen even though the real ball is elsewhere.
        ballPos = touchInfo.syntheticBallTarget;
        ballMovement = Vector3(0);
      } else {
        ballPos = currentMentalImage->GetBallPrediction(animTouchFrame * 10);
        ballMovement = (currentMentalImage->GetBallPrediction(animTouchFrame * 10 + 10) - currentMentalImage->GetBallPrediction(animTouchFrame * 10)) * 100.0f;
      }
      ballPos = (ballPos - spatialState.position).GetRotated2D(-spatialState.angle);
      ballMovement = ballMovement.GetRotated2D(-spatialState.angle);

      bodyPos = positions_ret.at(animTouchFrame).GetRotated2D(-spatialState.angle);
      bodyPos.coords[2] = 0;

      anim->GetKeyFrame("player", animTouchFrame, animBodyRot, animBodyPos);

      radian x, y, z;
      animBodyRot.GetAngles(x, y, z);

      float animBallHeight = animBallPos.coords[2];
      if (allowPreTouchRotationSmuggle) {
        animBallPos = (animBallPos - animBodyPos).GetRotated2D(rotationSmuggle_ret_tmp * ((float)animTouchFrame / (float)frameCount)) + positions_ret.at(animTouchFrame).GetRotated2D(-spatialState.angle);
      } else {
        animBallPos = (animBallPos - animBodyPos) + positions_ret.at(animTouchFrame).GetRotated2D(-spatialState.angle);
      }
      animBallPos.coords[2] = animBallHeight * (playerHeight / defaultPlayerHeight);


      // now pick the ballPos from the previous 9ms that is closest to animBallPos. this is to emulate a continuous 'close enough?'-check instead of a 'single moment' check.
      if (useContinuousBallCheck && !touchInfo.useSyntheticBallTarget) {
        Line ballLine(ballPos - ballMovement * 0.006f, ballPos + ballMovement * 0.003f);
        float u = clamp(ballLine.GetClosestToPoint(animBallPos), 0.0f, 1.0f);
        ballPos = ballLine.GetVertex(0) + (ballLine.GetVertex(1) - ballLine.GetVertex(0)) * u;
      }

      //if (CastPlayer()->GetDebug()) printf("ball height / anim ball height: %f / %f\n", ballPos.coords[2], animBallPos.coords[2]);
      Vector3 actionSmuggleVec3D = ballPos - animBallPos;
      Vector3 actionSmuggleVec2D = actionSmuggleVec3D.Get2D();


      // ball height

      float rawDeltaZ = actionSmuggleVec3D.coords[2];
      if (functionType == e_FunctionType_Deflect && rawDeltaZ > 0.0f && ballPos.coords[2] <= 2.48f) {
        const float ikUpReach = (float)atof(anim->GetVariable("ik_up_reach").c_str());
        if (ikUpReach > 0.0f) {
          rawDeltaZ = std::max(0.0f, rawDeltaZ - ikUpReach);
        }
      }
      float ballDistanceZ = fabs(rawDeltaZ);
      //if (CastPlayer()->GetDebug()) printf("%f\n", actionSmuggleVec3D.coords[2]);
      //if (CastPlayer()->GetDebug() && anim->GetName().find("jump_180") != std::string::npos) printf("ballDistanceZ: %f\n", actionSmuggleVec3D.coords[2]);

      ballDistanceZ *= 1.0f - clamp((animBallPos.coords[2] - 0.11) * 0.3f, 0.0f, 0.2f); // higher balls == cheat more Z (else we would have to make 100000000 anims for high balls on different heights)
      ballDistanceZ *= 1.0f - clamp((ballPos.coords[2] - 0.11) * 0.4f, 0.0f, 0.3f);
      // enforce maximum height though (respecting ik_up_reach for diving saves)
      const float effectiveAnimZ = animBallPos.coords[2] + (functionType == e_FunctionType_Deflect ? (float)atof(anim->GetVariable("ik_up_reach").c_str()) : 0.0f);
      if (ballPos.coords[2] > 1.8f && ballPos.coords[2] > effectiveAnimZ + 0.12f) ballDistanceZ *= 2.0f;
      if (ballPos.coords[2] > 2.6f && ballPos.coords[2] > animBallPos.coords[2] + 0.08f) ballDistanceZ *= 20.0f;
      if (functionType == e_FunctionType_Deflect) {
        if (touchInfo.useSyntheticBallTarget) {
          ballDistanceZ *= 0.8f;
        } else {
          float gkSkill = GetGoalkeeperSkill();
          float shotSpeedFactor = NormalizedClamp(ballMovement.GetLength(), 12.0f, 32.0f);
          ballDistanceZ *= (1.4f - gkSkill * 0.6f) * (1.0f + (1.0f - gkSkill) * shotSpeedFactor * 0.4f);
        }
      }
      if (match->GetBallRetainer() == player) ballDistanceZ = 0.0f;

      if (ballPos.coords[2] < 0.5f && isBase) ballDistanceZ = std::max(ballDistanceZ - 0.15f, 0.0f); // low balls should be doable with ground level anims, doesn't look that bad :P

      if (ballDistanceZ < 0.22f) {

        // default touch can be 'cheated' towards best, has biggest 'radius'
        float touchFrameAwkwardness = NormalizedClamp(abs(defaultTouchFrame - animTouchFrame), 0.0f, 4.0f);
        touchFrameAwkwardness = std::pow(touchFrameAwkwardness, 2.0f) * 0.5f;

        /* todo: check if this is a possibility in some form
              // add this to desired cheatvec to get more of a flowing feeling to it
              Vector3 flowVector = spatialState.movement - match->GetBall()->GetMovement().Get2D();// - anims->GetAnim(*iter)->GetOutgoingMovement().GetRotated2D(spatialState.angle) * 2.0;
              flowVector.Rotate2D(-spatialState.angle);
              actionSmuggleVec2D += (flowVector).GetNormalized(0) * 0.3f;
        */

        float touchFrameFactor = animTouchFrame / 24.0f; // makes it 0.5 around the 'average touchframe' (educated guess average)
        touchFrameFactor = std::pow(
            touchFrameFactor,
            0.7f);  // advantage for anims that touch the ball earlier.
                    // rationale: more cheating, sure, but for a shorter period
        // even steeper falloff after 1.0
        if (touchFrameFactor > 1.0f) touchFrameFactor = 1.0f + ((touchFrameFactor - 1.0f) * 0.5f);

        float decayPow = 1.0f;
        float radiusCheatOffset = 0.0f;
        float radiusFactor = 0.3f * (1.0f - touchFrameAwkwardness);

        if (functionType == e_FunctionType_Deflect) {
          const bool isMixamoKeeper = (atof(anim->GetVariable("keeper_priority").c_str()) > 0.0);
          const bool isCatchClip = !anim->GetVariable("outgoing_retain_state").empty();
          if (touchInfo.useSyntheticBallTarget) {
            radiusFactor *= 1.8f;
            radiusCheatOffset += isMixamoKeeper ? 0.55f : 0.4f;
          } else {
            float gkSkill = GetGoalkeeperSkill();
            float shotSpeedFactor = NormalizedClamp(ballMovement.GetLength(), 12.0f, 32.0f);
            float speedPenalty = 1.0f - (1.0f - gkSkill) * shotSpeedFactor * 0.6f;
            radiusFactor *= (0.65f + gkSkill * 1.15f) * speedPenalty;
            // Give full +0.32m reach boost to diving/blocking clips; keep standing catch clips
            // grounded (+0.08m) so actionSmuggle doesn't skate the keeper sideways while Arm IK reaches.
            radiusCheatOffset += gkSkill * 0.4f * speedPenalty + (isMixamoKeeper ? (isCatchClip ? 0.08f : 0.32f) : 0.0f);
          }
        }

        if (functionType == e_FunctionType_Sliding) { radiusFactor *= 0.2f; radiusCheatOffset = 0.0f; } // prefer sliding without ball touch
        if (functionType == e_FunctionType_Interfere) { radiusFactor *= 1.4f; radiusCheatOffset += 0.2f; }

        if (functionType == e_FunctionType_ShortPass) { radiusFactor *= 1.3f; radiusCheatOffset += 0.15f; }
        if (functionType == e_FunctionType_LongPass) { radiusFactor *= 1.3f; radiusCheatOffset += 0.15f; }
        if (functionType == e_FunctionType_HighPass) { radiusFactor *= 1.3f; radiusCheatOffset += 0.15f; }
        if (functionType == e_FunctionType_Shot) {
          radiusFactor *= 1.3f;
          radiusCheatOffset += 0.15f;
          // Allow walk/180_turn.anim (authored with a 1.21m walking stride) to trigger
          // immediately as a first-touch turnaround shot from a dead-stop back-to-goal stance
          // (where the stationary ball sits ~0.25-0.75m ahead), instead of hanging or pre-turning!
          if (spatialState.enumVelocity == e_Velocity_Idle) {
            Vector3 abDir = GetVectorFromString(anim->GetVariable("balldirection")).Get2D();
            if (abDir.GetLength() > 0.05f &&
                fabs(Vector3(0.0f, -1.0f, 0.0f).GetAngle2D(abDir.GetNormalized())) > 105.0f * pi / 180.0f) {
              radiusCheatOffset += 0.75f;
            }
          }
        }
        // Grant natural stride-adjustment reach for Mixamo chip (specialvar2=1/2),
        // set-piece run-up kick (specialvar2=3/4), and open-play curl (specialvar2=5) clips.
        if (functionType == e_FunctionType_Shot ||
            functionType == e_FunctionType_ShortPass ||
            functionType == e_FunctionType_LongPass ||
            functionType == e_FunctionType_HighPass) {
          const int spv = atoi(anim->GetVariable("specialvar2").c_str());
          if (spv == 5) {
            radiusCheatOffset += 0.36f;
          } else if (spv > 0) {
            radiusCheatOffset += 0.55f;
          }
        }

        if ((functionType == e_FunctionType_Trap || functionType == e_FunctionType_BallControl) && preferPassAndShot == true) {
          radiusFactor *= 0.3f;
        }

        radiusCheatOffset *= (1.0f - touchFrameAwkwardness);

        float touchVelo = touchMovement.GetLength();

        Vector3 FFO = GetFrontOfFootOffsetRel(touchVelo, z, ballPos.coords[2]);
        if (FloatToEnumVelocity(touchVelo) == e_Velocity_Idle) {
          //FFO.Rotate2D(z); // always towards y = -1, right? (hmmm not really)
        } else {
          FFO.Rotate2D(FixAngle(touchMovement.GetNormalized(Vector3(0, -1, 0)).GetAngle2D()));
        }
        // if (player->GetDebug() && animType.compare("ballcontrol") == 0) {
        //   SetGreenDebugPilon(spatialState.position);
        //   SetYellowDebugPilon(spatialState.position + FFO.GetRotated2D(spatialState.angle) * 10.0f);
        // }

        // just touched ball
        float lastTouchBias = curve(player->GetLastTouchBias(600, match->GetActualTime_ms() + animTouchFrame * 10), 1.0f);
        if (lastTouchBias > 0.0f) {
          float factor = 1.0f - lastTouchBias * 0.97f * (1.0f - player->GetStat("technical_ballcontrol") * 0.1f);
          radiusFactor *= factor;
          radiusCheatOffset *= factor;
        }
        // Keep Mixamo chip clips responsive right after a dribble touch (only 6 base clips vs 15+ standard shots).
        if (functionType == e_FunctionType_Shot &&
            atof(anim->GetVariable("specialvar2").c_str()) > 0.5) {
          radiusCheatOffset = std::max(radiusCheatOffset, 0.38f);
        }


        bool debug = false;

        float touchFramedRadiusFactor = radiusFactor * touchFrameFactor;
        Vector3 matchBallPos2D = ballPos.Get2D();
        if (functionType == e_FunctionType_Deflect && touchInfo.useSyntheticBallTarget && penDbg.ignoreForwardPenaltyOffset) {
          // Synthetic diveClipTarget sits on the goal-line plane (y = 0); allow forward-leaping dives
          // (like mixamo_diving_save_9 at y = -1.11m) by matching their lateral reach without forward penalty.
          matchBallPos2D.coords[1] = animBallPos.coords[1];
        }
        float bodyBallDistanceAdvantage = GetBodyBallDistanceAdvantage(anim, functionType, animTouchMovement, touchMovement, incomingMovement, adaptedOutgoingMovement, predictedAngle, bodyPos, FFO, animBallPos.Get2D(), matchBallPos2D, ballMovement.Get2D(), touchFramedRadiusFactor, radiusCheatOffset, 1.0f, debug);

        if (bodyBallDistanceAdvantage >= 1.0f || match->GetBallRetainer() == player || touchInfo.forceTouch) {

          //SetGreenDebugPilon(spatialState.position + animBallPos.GetRotated2D(spatialState.angle));
          bool accept = true;
          if (usePenaltyBestFit) {
            const float latErr = fabs(ballPos.coords[0] - animBallPos.coords[0]);
            const float fwdErr = penDbg.ignoreForwardPenaltyOffset ? 0.0f : fabs(ballPos.coords[1] - animBallPos.coords[1]);
            const bool isMixamo = (atof(anim->GetVariable("keeper_priority").c_str()) > 0.0);
            const bool isCatch = !anim->GetVariable("outgoing_retain_state").empty();
            float score = std::sqrt(latErr * latErr + fwdErr * fwdErr) + ballDistanceZ * 2.2f;
            if (isCatch) score += 1.5f;
            if (penDbg.allowMixamo && isMixamo) score -= 0.35f;
            if (score >= bestPenaltyScore) {
              accept = false;
            } else {
              bestPenaltyScore = score;
            }
          } else if (useArenaCurlBestFit) {
            // Pick the Mixamo curl stride length (short vs long) & speed clip whose natural foot
            // placement lands closest to the live dribbling ball with minimal foot skating.
            const float smuggleLen = actionSmuggleVec2D.GetLength();
            const float velDiff = fabs(anim->GetIncomingVelocity() - spatialState.floatVelocity);
            float score = smuggleLen + velDiff * 0.08f + (float)animTouchFrame * 0.004f;
            if (score >= bestPenaltyScore) {
              accept = false;
            } else {
              bestPenaltyScore = score;
            }
          }

          if (accept) {
            found = true;

            bestAnimID = (signed int)*iter;
            bestActionSmuggleVec2D = actionSmuggleVec2D;
            bestTouchMovementAbs = touchMovement.GetRotated2D(spatialState.angle);
            animTouchFrame_ret = animTouchFrame;
            radiusOffset_ret = 1000.0f;//radiusOffset; todo? is this still in use?
            if (useBestFit) {
              bestPositions = positions_ret;
              bestRotationSmuggle = rotationSmuggle_ret_tmp;
              bestPredictedAngle = predictedAngle;
              bestAdaptedOutgoingMovement = adaptedOutgoingMovement;
            }
          }
        }

      }
      touchNum++;
    }
    iter++;
  }

  if (found) {
    if (useBestFit) {
      positions_ret = bestPositions;
      rotationSmuggle_ret_tmp = bestRotationSmuggle;
      predictedAngle = bestPredictedAngle;
      adaptedOutgoingMovement = bestAdaptedOutgoingMovement;
    }

    touchPos_ret = touchInfo.useSyntheticBallTarget
                       ? touchInfo.syntheticBallTarget
                       : currentMentalImage->GetBallPrediction(animTouchFrame_ret * 10);

    fullActionSmuggle_ret = bestActionSmuggleVec2D.GetRotated2D(spatialState.angle);
    actionSmuggle_ret = fullActionSmuggle_ret;

    const int spVar = (bestAnimID >= 0 && anims->GetAnim(bestAnimID))
                          ? atoi(anims->GetAnim(bestAnimID)->GetVariable("specialvar2").c_str())
                          : 0;
    const bool isArenaSetPieceAnim = (spVar == 3 || spVar == 4);

    if (forceFullActionSmuggleDiscard ||
        (functionType == e_FunctionType_Deflect && touchInfo.useSyntheticBallTarget && penDbg.disableSyntheticSmuggle)) {

      actionSmuggle_ret = 0;

    } else if (enableActionSmuggleDiscard && !isArenaSetPieceAnim) {

      // cheat discard distance (don't show some amount of cheat, like, a cheat-cheat :D CHEATCEPTION)
      float smuggleDistance = actionSmuggle_ret.GetLength();
      float adaptedCheatDiscardDistanceMultiplier = cheatDiscardDistanceMultiplier;
      if (functionType != e_FunctionType_BallControl) adaptedCheatDiscardDistanceMultiplier *= 0.8f;
      if (touchPos_ret.coords[2] > 0.5f) adaptedCheatDiscardDistanceMultiplier *= 0.7f;
      if (touchPos_ret.coords[2] > 1.0f) adaptedCheatDiscardDistanceMultiplier *= 0.7f;
      float cheatDiscardDistanceBonus = 0.0f;
      if (functionType == e_FunctionType_Interfere) cheatDiscardDistanceBonus += 0.1f; // don't break flow


      // smuggle, in this context, is how much we will move to the ball after the physics have been accounted for.
      // this is so it seems like we actually touch the ball. we can discard this smuggle somewhat though to make the physics look better.
      // it always is a trade-off between visually touching the ball and visually moving 'correctly', physics-wise.

      // method 1: always discard a part of the smuggle distance
      smuggleDistance = clamp(smuggleDistance - (cheatDiscardDistance + cheatDiscardDistanceBonus), 0.0f, 100.0);
      smuggleDistance *= 1.0f - adaptedCheatDiscardDistanceMultiplier;

      if (match->GetBallTouchDebug().fixSmuggleDiscard) {
        smuggleDistance = std::max(smuggleDistance, std::max(0.0f, actionSmuggle_ret.GetLength() - maxSmuggleDiscardDistance));
      } else {
        smuggleDistance = std::min(smuggleDistance, actionSmuggle_ret.GetLength() - maxSmuggleDiscardDistance);
      }

/* deprecated
      // method 2: force maximum smuggle - discard the rest
      float smuggleDistanceMPS = smuggleDistance / (animTouchFrame_ret / 100.0f);
      float maximumSmuggleMPSFactor = 1.0;
      if (functionType == e_FunctionType_Sliding) maximumSmuggleMPSFactor *= 4.0f;
      if (functionType == e_FunctionType_Deflect) maximumSmuggleMPSFactor *= 3.0f;
      //smuggleDistanceMPS = clamp(smuggleDistanceMPS, 0.0f, maximumSmuggleMPS * (1.0f / adaptedCheatDiscardDistanceMultiplier) * maximumSmuggleMPSFactor);
      smuggleDistanceMPS = clamp(smuggleDistanceMPS, 0.0f, maximumSmuggleMPS * maximumSmuggleMPSFactor);
      smuggleDistance = smuggleDistanceMPS * (animTouchFrame_ret / 100.0f);
*/

      if (match->GetBallRetainer() == player) smuggleDistance = 0.0f;
      actionSmuggle_ret = actionSmuggle_ret.GetNormalized(0) * smuggleDistance;


      // lose forward-facing part of smuggle

      if (discardForwardSmuggle || discardSidewaysSmuggle) {

        radian toStraightAngle = spatialState.angle + predictedAngle;
        actionSmuggle_ret.Rotate2D(-toStraightAngle);

        if (discardForwardSmuggle) {
          //if (player->GetDebug()) SetGreenDebugPilon(spatialState.position + actionSmuggle_ret * 1.0f);
          float shortenForwardDistance = 0.02f;
          float allowForwardDistance =
              0.25f *
              (1.0f -
               std::pow(NormalizedClamp(adaptedOutgoingMovement.GetLength(),
                                        idleVelocity, sprintVelocity - 2.0f),
                        0.6f)) *
              (animTouchFrame_ret * 0.1f);
          if (functionType != e_FunctionType_BallControl && functionType != e_FunctionType_Trap) {
            allowForwardDistance += 0.1f; // allow pass/shot/intefere anims and such to smuggle forwards more, since their follow-up-movement doesn't matter that much
          } else if (match->GetBallTouchDebug().dribbleForwardSmuggleFloor > 0.0f) {
            allowForwardDistance = std::max(allowForwardDistance, match->GetBallTouchDebug().dribbleForwardSmuggleFloor);
          }
          if (actionSmuggle_ret.coords[1] < 0.0f) actionSmuggle_ret.coords[1] = clamp(actionSmuggle_ret.coords[1] + shortenForwardDistance, -allowForwardDistance, 0.0f);
        }
        if (discardSidewaysSmuggle) {
          actionSmuggle_ret.coords[0] *= 0.7f;
        }

        actionSmuggle_ret.Rotate2D(toStraightAngle);

        //if (player->GetDebug()) SetBlueDebugPilon(spatialState.position + actionSmuggle_ret * 1.0f);
      }

      // less chaos in micro battles
      actionSmuggle_ret *= 0.7f + 0.3f * NormalizedClamp(CastPlayer()->GetClosestOpponentDistance(), 0.6f, 1.2f);
    }

    assert(actionSmuggle_ret.coords[2] == 0.0f);
  }

  rotationSmuggle_ret = rotationSmuggle_ret_tmp;

  return bestAnimID;
}


Vector3 Humanoid::CalculateMovementSmuggle(const Vector3 &desiredDirection, float desiredVelocityFloat) {

  if (!enableMovementSmuggle) return Vector3(0);

  if (team->GetDesignatedTeamPossessionPlayer() != player || match->GetDesignatedPossessionPlayer() != player ||
      currentAnim->touchFrame != -1 || (currentAnim->functionType == e_FunctionType_Trip && currentAnim->anim->GetVariable("triptype").compare("1") != 0) || currentAnim->anim->GetVariable("incoming_special_state").compare("") != 0 || currentAnim->anim->GetVariable("outgoing_special_state").compare("") != 0 ||
      !match->IsInPlay() || match->IsInSetPiece() || match->GetBallRetainer() != 0) return Vector3(0);


  Vector3 toDesired;


  // various stuff needed by all

  unsigned int timeToBall_ms = CastPlayer()->GetTimeNeededToGetToBall_ms();
  if (CastPlayer()->GetDesiredTimeToBall_ms() > (signed int)timeToBall_ms) {
    timeToBall_ms = CastPlayer()->GetDesiredTimeToBall_ms();
  }
  unsigned int animTime_ms = currentAnim->anim->GetFrameCount() * 10;
  unsigned int futureTime_ms = std::max(animTime_ms + defaultTouchOffset_ms, timeToBall_ms);


  Vector3 predictedOutgoingMovement = CalculateOutgoingMovement(currentAnim->positions);
  Vector3 predictedPos;
  radian predictedAngle;
  CalculatePredictedSituation(predictedPos, predictedAngle);
  Vector3 ballPos = currentMentalImage->GetBallPrediction(futureTime_ms);
  float ballHeight = ballPos.coords[2];
  Vector3 ffo = GetFrontOfFootOffsetRel(predictedOutgoingMovement.GetLength(), currentAnim->anim->GetOutgoingBodyAngle(), ballHeight).GetRotated2D(predictedAngle);
  Vector3 desiredBallPos = predictedPos + ffo;


  if (!CastPlayer()->HasPossession()) {

    // macro effect: consider a line going in the ball movement direction. consider the spot we want the ball at (in front of us) after this movement anim.
    // now calculate the shortest line between that line and that point. now move over that line from the point towards the line somewhat

    Line ballMovementLine;
    ballMovementLine.SetVertex(0, currentMentalImage->GetBallPrediction(0).Get2D());
    ballMovementLine.SetVertex(1, currentMentalImage->GetBallPrediction(futureTime_ms).Get2D());
    if (ballMovementLine.GetLength() < 0.5f) return Vector3(0); // ball is slow or very close


    float u = ballMovementLine.GetClosestToPoint(desiredBallPos);
    Vector3 closestBallPos = ballMovementLine.GetVertex(0) + (ballMovementLine.GetVertex(1) - ballMovementLine.GetVertex(0)) * u;

    toDesired = closestBallPos - desiredBallPos;

  } else { // if HasPossession

    toDesired = ballPos.Get2D() - desiredBallPos;

  }


  unsigned int maxEffectTimeTreshold_ms = 250 + defaultTouchOffset_ms; // if the ball is this much longer 'farther away' than feasible, rather postpone effect until next anim (else we may overrun)
  if (FloatToEnumVelocity(currentAnim->anim->GetOutgoingVelocity()) == e_Velocity_Idle) maxEffectTimeTreshold_ms = 2000; // no danger of overrunning
  float maxEffectVelocity = dribbleWalkSwitch;
  float maxSmuggleMPS = 1.6f;

  if (futureTime_ms - (animTime_ms + defaultTouchOffset_ms) > maxEffectTimeTreshold_ms) return Vector3(0);

  Vector3 toDesiredMovement = toDesired / (animTime_ms * 0.001f);
  Vector3 resultingMovement = predictedOutgoingMovement + toDesiredMovement;
  float predictedVelocity = predictedOutgoingMovement.GetLength();
  float resultingVelocity = resultingMovement.GetLength();
  if (resultingVelocity > predictedVelocity && resultingVelocity > maxEffectVelocity) return Vector3(0);

  toDesired.NormalizeMax(maxSmuggleMPS * (currentAnim->anim->GetEffectiveFrameCount() * 0.01f));

  //SetGreenDebugPilon(predictedPos);

  float removeDistance = 0.06f; // remove part of the smuggle (allow staying this far away from ideal spot)
  toDesired = toDesired.GetNormalized(0) * std::max(0.0f, toDesired.GetLength() - removeDistance);

  if (movementSmuggleDebugPilons && CastPlayer()->GetDebug()) {
    if (CastPlayer()->GetDebug()) {
      SetYellowDebugPilon(desiredBallPos);
      SetRedDebugPilon(ballPos.Get2D());
    }
  }
  return toDesired;
}

Vector3 Humanoid::GetBestPossibleTouch(const Vector3 &desiredTouch, e_FunctionType functionType) {

  float maxPowerShortPass = 28.0f;
  float maxPowerLongPass  = 32.0f;
  float maxPowerHighPass  = 33.5f;
  float maxPowerBase = maxPowerShortPass;
  if (functionType == e_FunctionType_LongPass) maxPowerBase = maxPowerLongPass;
  else if (functionType == e_FunctionType_HighPass) maxPowerBase = maxPowerHighPass;

  Vector3 resultTouch = desiredTouch;

  if (Verbose()) printf("powers: %f\n", desiredTouch.GetLength());


  // fetch vars

  float maxPowerFactor = atof(currentAnim->anim->GetVariable("touch_maxpowerfactor").c_str());
  if (maxPowerFactor == 0.0f) maxPowerFactor = 1.0f;
  maxPowerFactor = maxPowerFactor * 0.7f + 0.3f;


  // clamp to maximum possible power (from anim vars)

  float maxPower = maxPowerBase * maxPowerFactor * (1.0f - clamp(decayingPositionOffset.GetLength() * 1.5f, 0.0f, 0.15f));
  // Directed incoming ball momentum transfer only (opposing velocity along kick direction, capped).
  Vector3 touchDir2D = resultTouch.Get2D().GetNormalized(Vector3(1, 0, 0));
  float incomingToward = -match->GetBall()->GetMovement().GetDotProduct(touchDir2D);
  if (incomingToward > 0.0f) {
    maxPower += clamp(incomingToward * 0.18f, 0.0f, 3.0f);
  }
  if (resultTouch.GetLength() > maxPower) {
    float missingPower = resultTouch.GetLength() - maxPower;
    resultTouch = resultTouch.GetNormalized(0) * maxPower;
    resultTouch.coords[2] += clamp(missingPower, 0.0f, 10.0f) * 0.25f;
  }


  // difficulty

  float difficultyFactor = atof(currentAnim->anim->GetVariable("touch_difficultyfactor").c_str());

  // apply stats
  if (functionType == e_FunctionType_ShortPass ||
      functionType == e_FunctionType_LongPass) difficultyFactor *= (1.0f - CastPlayer()->GetStat("technical_shortpass") * 0.5f);
  if (functionType == e_FunctionType_HighPass) difficultyFactor *= (1.0f - CastPlayer()->GetStat("technical_highpass")  * 0.5f);
  if (Verbose()) printf("short pass stat: %f\n", CastPlayer()->GetStat("technical_shortpass"));

  float distanceFactor = 0.0f;
  float heightFactor = 0.0f;
  float ballMovementFactor = 0.0f;
  GetDifficultyFactors(match, CastPlayer(), decayingPositionOffset, distanceFactor, heightFactor, ballMovementFactor);

  // difficult balls may go into a more random orientation, or, if the anim has a default outgoing direction, it may converge towards that (since it is the easiest direction for that anim)
  radian randomRotation = 0.0f;
  randomRotation = distanceFactor * 0.15f + heightFactor * 0.15f + ballMovementFactor * 0.3f + difficultyFactor * 0.5f;
  if (Verbose()) printf("randomrotation base: %f\n", randomRotation);
  Vector3 animBallDirection = GetVectorFromString(currentAnim->anim->GetVariable("balldirection")).GetRotated2D(startAngle + currentAnim->rotationSmuggleOffset);
  if (animBallDirection.GetLength() > 0.01f) {
    float bias = clamp(randomRotation * 1.5f, 0.0f, 1.0f);
    Vector3 nativeTouch = animBallDirection.GetNormalized(resultTouch).Get2D() * resultTouch.GetLength() + resultTouch * Vector3(0, 0, 1);
    resultTouch = resultTouch * (1.0f - bias) + nativeTouch * bias;
  } else {
    radian rotation = random(-0.5f * pi, 0.5f * pi) * std::min(randomRotation, 0.5f);
    if (Verbose()) printf("randomrotation: %f\n", rotation);
    resultTouch.Rotate2D(rotation);
  }

  // ball far away == less power
  resultTouch *= 1.0f - distanceFactor * 0.3f;
  resultTouch.coords[2] += distanceFactor * 1.5f; // try to correct (add power) by playing higher ball (== less ground friction)

  resultTouch.coords[2] += match->GetBall()->GetMovement().coords[2] * heightFactor * 0.5f +
                           heightFactor * 1.0f;

  resultTouch = resultTouch * (1.0f - ballMovementFactor) +
                match->GetBall()->GetMovement() * ballMovementFactor;

  resultTouch.coords[2] += difficultyFactor * 5.0f * random(0.2f, 1.0f);

  // Contextual vertical pop-up for ground passes: calm controlled passes stay flat along the turf,
  // while strong first-time passes on incoming/bouncing balls visibly pop up to knee or waist height
  // (hard-capped at vz <= 4.2 m/s -> ~1.0 m peak so ground passes never turn into lobs).
  if (functionType == e_FunctionType_ShortPass || functionType == e_FunctionType_LongPass) {
    const Vector3 ballVel = match->GetBall()->GetMovement();
    const float incomingRelSpeed = (CastPlayer()->GetMovement() - ballVel).GetLength();
    const float oneTouchFactor = NormalizedClamp(incomingRelSpeed, 4.0f, 14.0f);
    const float bouncingFactor = NormalizedClamp(match->GetBall()->Predict(0).coords[2] - 0.12f, 0.0f, 0.25f);
    const float drivenFactor = NormalizedClamp(resultTouch.Get2D().GetLength(), 13.0f, 24.0f);
    const float skillDamp = 1.0f - CastPlayer()->GetStat("technical_shortpass") * 0.25f;
    const float popStrength = clamp((oneTouchFactor * (0.60f + 0.40f * drivenFactor) +
                                     bouncingFactor * 0.65f +
                                     drivenFactor * 0.15f) * skillDamp, 0.0f, 1.15f);
    if (oneTouchFactor > 0.20f || bouncingFactor > 0.10f) {
      const float roll = random(0.0f, 1.0f);
      resultTouch.coords[2] += popStrength * (1.8f + 2.4f * roll);
    } else if (popStrength > 0.10f) {
      resultTouch.coords[2] += popStrength * 0.8f * random(0.0f, 1.0f);
    }
    resultTouch.coords[2] = clamp(resultTouch.coords[2], -1.0f, 4.2f);
  }

  //printf("difficulty: %f\n", difficultyFactor);
  if (Verbose()) printf("resultpowers: %f\n", resultTouch.GetLength());

  return resultTouch;
}
