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

#include "player.hpp"

#include <cmath>

#include "../match.hpp"
#include "../team.hpp"
#include "../setpiece/setpiecepresentation.hpp"

#include "controller/elizacontroller.hpp"
#include "controller/strategies/strategy.hpp"

#include "../../main.hpp"
#include "../../utils.hpp"

#include "base/geometry/triangle.hpp"

Player::Player(Team *team, PlayerData *playerData) : PlayerBase(team->GetMatch(), playerData), team(team) {
  hasPossession = false;
  hasBestPossession = false;
  hasUniquePossession = false;
  possessionDuration_ms = 0;
  timeNeededToGetToBall_ms = 1000;
  timeNeededToGetToBall_optimistic_ms = 1000;
  timeNeededToGetToBall_previous_ms = 1000;
  SetDesiredTimeToBall_ms(0);
  manMarkingID = -1;
  buf_nameCaption = "...";
  buf_debugCaption = "debug";

  triggerControlledBallCollision = false;

  tacticalSituation.forwardSpaceRating = 0;
  tacticalSituation.toGoalSpaceRating = 0;
  tacticalSituation.spaceRating = 0;
  tacticalSituation.forwardRating = 0;

  dynamicFormationEntry.role = e_PlayerRole_GK;
  dynamicFormationEntry.databasePosition = Vector3(0);
  dynamicFormationEntry.position = Vector3(0);

  cards = 0;

  cardEffectiveTime_ms = 0;
}

Player::~Player() {
  if (Verbose()) printf("exiting player.. ");
  if (Verbose()) printf("done\n");
}

Humanoid *Player::CastHumanoid() { return static_cast<Humanoid*>(humanoid); }

ElizaController *Player::CastController() {
  return static_cast<ElizaController*>(controller);
}

int Player::GetTeamID() const {
  return team->GetID();
}

Team *Player::GetTeam() {
  return team;
}

void Player::Activate(blunted::IntrusivePtr<Node> humanoidSourceNode, blunted::IntrusivePtr<Node> fullbodySourceNode, std::map<Vector3, Vector3> &colorCoords, blunted::IntrusivePtr < Resource<Surface> > kit, std::shared_ptr<AnimCollection> animCollection) {

  assert(!isActive);

  // Build everything first and only then mark the player active: the Put worker
  // thread iterates active players and dereferences their humanoid/captions, so
  // it must never observe isActive == true before the humanoid exists.
  humanoid = new Humanoid(this, humanoidSourceNode, fullbodySourceNode, colorCoords, animCollection, GetTeam()->GetSceneNode(), kit, GetTeam()->GetID());

  controller = new ElizaController(match);
  CastController()->SetPlayer(this);
  CastController()->LoadStrategies();

  buf_nameCaptionShowCondition = false;
  buf_debugCaptionShowCondition = false;
  if (GetDebugMode() != e_DebugMode_Off) buf_nameCaptionShowCondition = true;
  if (GetDebugMode() != e_DebugMode_Off) buf_debugCaptionShowCondition = true;

  CastHumanoid()->ResetPosition(GetFormationEntry().position * 25 * Vector3(-team->GetSide(), -team->GetSide(), 0), Vector3(0));

  SetDynamicFormationEntry(GetFormationEntry());

  isActive = true; // last: the Put thread may now use this player
}

void Player::Deactivate() {
  // Mark inactive first: the Put worker stops touching the humanoid/captions as
  // soon as it observes this (it may already be mid-Put2D, hence the guards).
  isActive = false;

  ResetSituation(GetPosition());

  if (team->IsHumanControlled(this->GetID())) {
    team->DeselectPlayer(this); // don't want any humangamer to have control of this player anymore
  }

  PlayerBase::Deactivate();
}

FormationEntry Player::GetFormationEntry() {
  return team->GetFormationEntry(id);
}

bool Player::HasPossession() const {
  return hasPossession;
}

bool Player::HasBestPossession() const {
  return hasBestPossession;
}

bool Player::HasUniquePossession() const {
  return hasUniquePossession;
}

bool Player::IsMidSprintDribble() const {
  if (!match || !team) return false;
  if (!match->IsInPlay() || match->IsInSetPiece() || match->GetBallRetainer() != 0) return false;
  if (match->GetLastTouchPlayer() != this) return false;
  if (lastTouchFunctionType != e_FunctionType_BallControl) return false;

  const unsigned long now_ms = match->GetActualTime_ms();
  if (now_ms < lastTouchTime_ms || (now_ms - lastTouchTime_ms) > 1050) return false;

  const Vector3 playerMov = GetMovement().Get2D();
  const float playerSpeed = playerMov.GetLength();
  if (playerSpeed < dribbleWalkSwitch) return false;

  const Vector3 ballPos = match->GetBall()->Predict(0);
  if (fabs(ballPos.coords[2]) > 0.65f) return false;

  const Vector3 toBall = ballPos.Get2D() - GetPosition();
  const float dist = toBall.GetLength();
  if (dist > 2.15f) return false;

  const Vector3 moveDir = playerMov / playerSpeed;
  if (dist > 0.25f && (toBall / dist).GetDotProduct(moveDir) < 0.45f) return false;

  const Vector3 ballVel = match->GetBall()->GetMovement().Get2D();
  const float ballSpeed = ballVel.GetLength();
  if (ballSpeed > 1.0f && (ballVel / ballSpeed).GetDotProduct(moveDir) < 0.45f) return false;
  if ((ballVel - playerMov).GetLength() > 6.0f) return false;

  Team *oppTeam = match->GetTeam(abs(team->GetID() - 1));
  if (oppTeam) {
    Player *closestOpp = AI_GetClosestPlayer(oppTeam, ballPos.Get2D(), false);
    if (closestOpp) {
      const float oppBallDist = (ballPos.Get2D() - closestOpp->GetPosition()).GetLength();
      if (oppBallDist < 0.95f && oppBallDist < dist - 0.15f) return false;
    }
  }

  return true;
}

bool Player::AllowLastDitch(bool includingPossessionAmount) const {
  if (includingPossessionAmount && team->GetTeamPossessionAmount() < 1.0f) return true; // why team possession amount and not player's? answer: because we don't have that info here (todo: fix that)
  return (GetTimeNeededToGetToBall_optimistic_ms() * 1.7f + 800 < GetTimeNeededToGetToBall_ms());
}

float Player::GetAverageVelocity(float timePeriod_sec) {
  assert((int)timePeriod_sec > 0);
  unsigned int logSize = positionHistoryPerSecond.size();
  if (logSize == 0) return 0;
  Vector3 prevPos;
  float totalDistance = 0;
  unsigned int count = 0;
  while (count <= (unsigned int)timePeriod_sec) {
    Vector3 pos = positionHistoryPerSecond.at(logSize - 1 - count);
    if (count > 0) totalDistance += (pos - prevPos).GetLength();
    count++;
    if (logSize - count == 0) break;
    prevPos = pos;
  }
  return totalDistance / timePeriod_sec; // don't divide by count, since lack of entries should not influence average
}

void Player::UpdatePossessionStats(bool onInterval) {

  if (!onInterval) return;

  timeNeededToGetToBall_previous_ms = timeNeededToGetToBall_ms; // todo: this will fail to function as intended when this function is ran multiple times consecutively

  // default
  timeNeededToGetToBall_ms = std::max(ballPredictionSize_ms, (unsigned int)(round((match->GetBall()->Predict(ballPredictionSize_ms - 10).Get2D() - (GetPosition() + GetMovement() * 0.2f)).GetLength() / (GetMaxVelocity() * 0.75f) * 1000)));
  timeNeededToGetToBall_optimistic_ms = timeNeededToGetToBall_ms;

  unsigned int startTime_ms = 0;
  if ((CastHumanoid()->GetCurrentFunctionType() == e_FunctionType_ShortPass ||
       CastHumanoid()->GetCurrentFunctionType() == e_FunctionType_LongPass ||
       CastHumanoid()->GetCurrentFunctionType() == e_FunctionType_HighPass ||
       CastHumanoid()->GetCurrentFunctionType() == e_FunctionType_Shot) && !TouchPending()) {
    startTime_ms = 500;
  }

  bool refine = false;
  unsigned int timeStep_ms = 10;
  unsigned int previous_ms = 0;
  bool precise = (team->GetDesignatedTeamPossessionPlayer() == this) ? true : false;
  float previousDist = 0; // debug
  for (unsigned int ms = startTime_ms; ms < ballPredictionSize_ms; ms += timeStep_ms) {
    if (match->GetBall()->Predict(ms).coords[2] < 1.5f) {
      TimeNeeded result = AI_GetTimeNeededForDistance_ms(GetPosition(), GetMovement(), match->GetBall()->Predict(ms).Get2D(), GetMaxVelocity(), precise, ms, GetDebug());
      unsigned int timeNeeded = result.usual_ms;
      unsigned int timeNeeded_optimistic = result.optimistic_ms;

      // // debug
      // if (GetDebug()) {
      //   float dist = (match->GetBall()->Predict(ms).Get2D() - GetPosition()).GetLength();
      //   if (dist > previousDist) {
      //     SetGreenDebugPilon(dudVec);
      //     SetYellowDebugPilon(dudVec + (match->GetBall()->Predict(ms).Get2D() - GetPosition()).GetNormalized(0) * dud);
      //     previousDist = 1000000;
      //   } else {
      //     previousDist = dist;
      //   }
      // }

      if (timeNeeded_optimistic <= ms) {
        if (ms < timeNeededToGetToBall_optimistic_ms) timeNeededToGetToBall_optimistic_ms = ms;
        //foundOptimisticTime = true;
        if (GetDebug()) {
          //SetRedDebugPilon(GetPosition() + Vector3(timeNeededToGetToBall_optimistic_ms / 100.0f, 0.0f, 0.05f));
        }
      }

      if (timeNeeded <= ms) {

        // refinement round!
        if (!refine) {

          ms = previous_ms;
          timeStep_ms = 10;
          refine = true;
          //if (GetDebug()) printf("refining..\n");

        // found!
        } else {

          timeNeededToGetToBall_ms = ms;
          if (GetDebug()) {
            //printf("timestep: %i, resultRadius: %f, ballDistance: %f\n", timeStep_ms, dud, (match->GetBall()->Predict(0) - GetPosition()).GetLength());
            //printf("time needed: %u\n", timeNeededToGetToBall_ms);
            //SetGreenDebugPilon(GetPosition() + Vector3(timeNeededToGetToBall_ms / 100.0f, 0.0f, 0.0f));
            //printf("found!\n");
          }
          if (team->GetDesignatedTeamPossessionPlayer() == this && team->GetID() == 1) {
            //SetYellowDebugPilon(GetPosition() + Vector3(timeNeededToGetToBall_ms / 100.0f, 0.0f, 0.0f));
          }
          break;

        }
      }
    }

    // refine timestep (optimisation)
    if (!refine) {
      float balldist = (GetPosition() - match->GetBall()->Predict(ms).Get2D()).GetLength() + 0.2f; // add a little buffer
      float maxBallVelo = 50;
      // how long does it take for the ball at max velo to travel balldist?
      unsigned int timeToGo_ms =
          int(std::round((balldist / maxBallVelo) * 1000.0f));
      timeStep_ms = clamp(timeToGo_ms, 10, 500);
      // round to 10s
      timeStep_ms = int(std::floor(timeStep_ms / 10.0f)) * 10;
    } else timeStep_ms = 10;

    previous_ms = ms;
  }

  if (TouchAnim() && TouchPending()) {
    unsigned int animTimeToBall_ms = (CastHumanoid()->GetTouchFrame() - GetCurrentFrame()) * 10;
    timeNeededToGetToBall_ms = std::min(timeNeededToGetToBall_ms, animTimeToBall_ms);
    timeNeededToGetToBall_optimistic_ms = timeNeededToGetToBall_ms;
  }

  if (timeNeededToGetToBall_ms < defaultTouchOffset_ms) {
    // apply quantum mechanics on the scale of the very small ;)
    timeNeededToGetToBall_ms = NormalizedClamp(((GetPosition() + GetMovement() * (defaultTouchOffset_ms * 0.001)) - match->GetBall()->Predict(defaultTouchOffset_ms).Get2D()).GetLength(), 0.0f, 0.6f) * defaultTouchOffset_ms;
    timeNeededToGetToBall_optimistic_ms = timeNeededToGetToBall_ms;
  }

  if ((CastHumanoid()->GetCurrentFunctionType() == e_FunctionType_ShortPass ||
       CastHumanoid()->GetCurrentFunctionType() == e_FunctionType_LongPass ||
       CastHumanoid()->GetCurrentFunctionType() == e_FunctionType_HighPass ||
       CastHumanoid()->GetCurrentFunctionType() == e_FunctionType_Shot) && !TouchPending()) {
    hasPossession = false;
  } else { // todo: shouldn't this be somewhere else?
    hasPossession = AI_HasPossession(match->GetBall(), this);
  }

  this->hasBestPossession = hasPossession && match->GetTeam(abs(team->GetID() - 1))->GetTimeNeededToGetToBall_ms() > this->GetTimeNeededToGetToBall_ms();
  this->hasUniquePossession = hasPossession && !match->GetTeam(abs(team->GetID() - 1))->HasPossession(); // todo: this should be in a seperate function, to be called after the other team's timetoball function already ran.

  if (match->GetBallRetainer() == this) {
    timeNeededToGetToBall_ms = 1;
    timeNeededToGetToBall_optimistic_ms = 1;
    SetDesiredTimeToBall_ms(timeNeededToGetToBall_ms);
    hasPossession = true;
    hasBestPossession = true;
    hasUniquePossession = true;
  } else if (match->GetBallRetainer() != 0) {
    hasPossession = false;
    hasBestPossession = false;
    hasUniquePossession = false;
  }

}

float Player::GetClosestOpponentDistance() const {
  Player *opp = AI_GetClosestPlayer(match->GetTeam(abs(team->GetID() - 1)), GetPosition(), false);
  return opp->GetPosition().GetDistance(GetPosition());
}

void Player::Process() {

  //if (GetDebug()) SetGreenDebugPilon(GetPosition() + GetMovement());

  if (isActive) {

    desiredTimeToBall_ms = std::max(desiredTimeToBall_ms - 10, 0);

    const bool managedByKeeperV2 = match->IsPlayerControlledByKeeperV2(this);
    if (!managedByKeeperV2) {
      if (externalController) externalController->Process(); else CastController()->Process();
    } else if (controller) {
      static_cast<PlayerController*>(controller)->ClearMentalImage();
    }

    if (match->IsInPlay()) {
      if (match->GetActualTime_ms() % 1000 == 0) {
        positionHistoryPerSecond.push_back(GetPosition());
        //if (GetDebug()) printf("average velo (5): %f, (50): %f\n", GetAverageVelocity(5), GetAverageVelocity(50));
      }
      if (hasPossession) possessionDuration_ms += 10; else possessionDuration_ms = 0;
      if (!managedByKeeperV2 && (match->GetActualTime_ms() + GetID() * 10) % 100 == 0) {
        _CalculateTacticalSituation();
      }
    }

    Vector3 posBefore = CastHumanoid()->GetPosition();

    if (!managedByKeeperV2) {
      CastHumanoid()->Process();
    }

    Vector3 posAfter = CastHumanoid()->GetPosition();

    float distance = (posAfter - posBefore).GetLength();
    float fatigueMult = 1.0f;
    if (IsRealisticPace() && (!team || team->GetGoalie() != this) &&
        GetFloatVelocity() > walkSprintSwitch) {
      fatigueMult = 1.45f; // constant sprinting costs noticeably more stamina in Realistic pace
    }
    fatigueFactorInv -= distance * 0.00003f * fatigueMult * (2.0f - GetStaminaStat()) * (1.0f / match->GetMatchDurationFactor());
    fatigueFactorInv = clamp(fatigueFactorInv, 0.01f, 1.0f);
    //if (GetDebug() && match->GetActualTime_ms() % 1000 == 0) printf("fatigue: %f\n", GetFatigueFactorInv());

    if (cards > 1 && cardEffectiveTime_ms <= match->GetActualTime_ms()) {
      SendOff();
    }

/*
    if (HasPossession() && GetDebug()) {
      SetSmallDebugCircle1(GetPosition());
    } else if (GetDebug()) {
      SetSmallDebugCircle1(Vector3(0, 0, -100));
    }
*/

  }

}

void Player::PreparePutBuffers(unsigned long snapshotTime_ms) {

  PlayerBase::PreparePutBuffers(snapshotTime_ms);

  e_PlayerColor playerColor = team->GetPlayerColor(id);
  if (GetDebugMode() == e_DebugMode_Off) {
    // Blue/colored: players controlled by the local peer (host's own gamers
    // locally; on a client, players the snapshot tagged with its session id).
    // Grey: this team's designated possession player (the opponent's selected
    // player or whoever is on the ball) when it is not locally controlled.
    int controllingOwner = match->IsRemotePresentation() ? remoteOwnerId : team->GetControllingPeerId(id);
    bool locallyControlled = (controllingOwner >= 0 && controllingOwner == match->GetLocalPeerId());
    bool teamDesignated = (team->GetDesignatedTeamPossessionPlayer() == this);
    buf_nameCaptionShowCondition = locallyControlled || teamDesignated;
    if (locallyControlled) {
      if (match->IsRemotePresentation()) playerColor = e_PlayerColor_Blue;
    } else if (buf_nameCaptionShowCondition) {
      playerColor = e_PlayerColor_Default;
    }

    // Penalty defense (#33): the defending human controls the keeper's dive via the stick, but the
    // keeper stays under the AI controller, so it reads as unselected. Highlight it as the human's
    // selected player (same color) so the user sees he can steer it. Only the peer that actually
    // controls the defending team does this: on the host both teams may be human, and on a thin
    // client the defending team may be the other peer's.
    SetPiecePresentation *presentation = match->GetSetPiecePresentation();
    if (presentation && presentation->GetType() == e_SetPiece_Penalty &&
        presentation->GetTaker() && presentation->GetTaker()->GetTeamID() != team->GetID() &&
        team->GetGoalie() == this && match->IsTeamLocallyControlled(team->GetID())) {
      buf_nameCaptionShowCondition = true;
      playerColor = match->IsRemotePresentation() ? e_PlayerColor_Blue : team->GetHumanGamerColor(0);
    }
  }
  switch (playerColor) {
    case e_PlayerColor_Green:
      buf_playerColor = Vector3(100, 255, 140);
      break;
    case e_PlayerColor_Red:
      buf_playerColor = Vector3(255, 110, 110);
      break;
    case e_PlayerColor_Blue:
      buf_playerColor = Vector3(100, 140, 255);
      break;
    case e_PlayerColor_Yellow:
      buf_playerColor = Vector3(255, 255, 60);
      break;
    case e_PlayerColor_Purple:
      buf_playerColor = Vector3(200, 80, 200);
      break;
    case e_PlayerColor_Default:
      buf_playerColor = Vector3(200, 200, 200);
      break;
  };

  std::string name = playerData->GetLastName();
  if (buf_debugCaptionShowCondition) {
    //name.append(" " + GetRoleName(GetDynamicFormationEntry().role));
    buf_debugCaption = GetRoleName(GetDynamicFormationEntry().role);
  }

  buf_nameCaption = name;

  if (GetExternalController()) {
    if (static_cast<HumanController*>(GetExternalController())->GetActionMode() == 1) {
      //buf_nameCaption += " X";
    } else if (static_cast<HumanController*>(GetExternalController())->GetActionMode() == 2) {
      //buf_nameCaption += " !";
      buf_playerColor =
          buf_playerColor *
          (std::sin(match->GetActualTime_ms() * 0.02f) * 0.3f + 0.7f);
    }

    //if (hasPossession) buf_nameCaption.append(" P");
  }

}

void Player::FetchPutBuffers(unsigned long putTime_ms) {

  PlayerBase::FetchPutBuffers(putTime_ms);

  fetchedbuf_nameCaptionShowCondition = buf_nameCaptionShowCondition;
  fetchedbuf_debugCaptionShowCondition = buf_debugCaptionShowCondition;
  fetchedbuf_nameCaption = buf_nameCaption;
  fetchedbuf_debugCaption = buf_debugCaption;
  fetchedbuf_nameCaptionPos = buf_nameCaptionPos;
  fetchedbuf_debugCaptionPos = buf_debugCaptionPos;
  fetchedbuf_playerColor = buf_playerColor;
  fetchedbuf_debugCaptionColor = buf_debugCaptionColor;
}

void Player::Put2D() {
  if (!humanoid) return;
}

void Player::Hide2D() {
}

void Player::GiveYellowCard(unsigned long giveTime_ms) {
  cards++;
  cardEffectiveTime_ms = giveTime_ms;
  if (match && playerData) {
    match->RecordCard(team ? team->GetID() : 0, playerData->GetDatabaseID(),
                      cards == 1 ? "yellow" : "yellow_red");
  }
}

void Player::GiveRedCard(unsigned long giveTime_ms) {
  cards += 3;
  cardEffectiveTime_ms = giveTime_ms;
  if (match && playerData) {
    match->RecordCard(team ? team->GetID() : 0, playerData->GetDatabaseID(), "red");
  }
}

void Player::SendOff() {
  float x = random(0, 3);
  std::string message;
  if (x < 1.0) {
    message = "an early shower for " + playerData->GetLastName() + "!";
  } else if (x < 2.0) {
    message = playerData->GetLastName() + " is sent off!";
  } else {
    message = "it's all over for " + playerData->GetLastName() + "!";
  }
  match->SpamMessage(message);

  Deactivate();
  team->MarkPlayerLeftPitch(id); // sent off: cannot return

  if (GetFormationEntry().role == e_PlayerRole_GK) {
    FormationEntry entry = GetFormationEntry();
    std::vector<Player*> activePlayers;
    team->GetActivePlayers(activePlayers);
    assert(activePlayers.size() > 0);
    int newGoalieID = (*activePlayers.begin())->GetID();
    team->SetFormationEntry(newGoalieID, entry);
    // Substituted/swapped players carry a runtime formation; without this the
    // new keeper would keep its old role there and Team::GetGoalie() finds none.
    team->SetRuntimeFormationEntry(newGoalieID, entry);
  }

  std::vector<Player*> activePlayers;
  team->GetActivePlayers(activePlayers);
  int remainingPlayers = activePlayers.size();
  if (remainingPlayers <= 6) {
    // too many red cards - forfeit
    // todo: referee should do this. also, make sure the forfeiting team will actually lose :P
    match->GameOver();
  }
}

float Player::GetStaminaStat() const {
  return playerData->GetStat("physical_stamina");
}

float Player::GetStat(const char *name) const {

  //if (team->GetHumanGamerCount() != 0) return 1.0f;

  float multiplier = 1.0f;
  //if (team->GetID() == 0) multiplier = 0.5f; else multiplier = 1.0f;
  if (team->GetHumanGamerCount() == 0) multiplier = 0.3f + 0.7f * team->GetMatch()->GetMatchDifficulty();
  multiplier *= 0.7f + 0.3f * GetFatigueFactorInv(); // todo: some stats are more affected by fatigue than others
  //if (GetExternalController()) printf("stat %s: %f\n", name, playerData->GetStat(name));
  //if (GetDebug()) printf("stat %s == %f\n", name, playerData->GetStat(name) * multiplier);

  if (playerData->GetStat(name) == 0.0f) printf("NULLSTAT: name: %s\n", name);
  //printf("stat %s: %f * %f\n", name, playerData->GetStat(name), multiplier);
  return playerData->GetStat(name) * multiplier;
}

float Player::GetVelocityMultiplier() const {
  float base = PlayerBase::GetVelocityMultiplier();
  if (IsRealisticPace() && (!team || team->GetGoalie() != this)) {
    // Grounded top sprint speed (~6.5-7.2 m/s near authored 7.0 m/s mocap) without touching goalkeepers.
    base *= 0.90f;
  }
  if (team && team->GetHumanGamerCount() == 0) {
    const float d = clamp(team->GetMatch()->GetMatchDifficulty(), 0.0f, 1.0f);
    // Reduce top running speed ONLY on Novice (d < 0.45); Amateur..Legend (0.50..1.00) keep normal pace.
    if (d < 0.45f) {
      const float t = (0.45f - d) / 0.45f; // 0 at 0.45, ~0.44 at 0.25, 1.0 at 0.0
      base *= (1.0f - 0.14f * t);
    }
  }
  return base;
}

void Player::ResetSituation(const Vector3 &focusPos) {
  PlayerBase::ResetSituation(focusPos);

  hasPossession = false;
  hasBestPossession = false;
  hasUniquePossession = false;
  possessionDuration_ms = 0;
  timeNeededToGetToBall_ms = 1000;
  timeNeededToGetToBall_optimistic_ms = 1000;
  SetDesiredTimeToBall_ms(0);
  manMarkingID = -1;

  triggerControlledBallCollision = false;

  tacticalSituation.forwardSpaceRating = 0;
  tacticalSituation.toGoalSpaceRating = 0;
  tacticalSituation.spaceRating = 0;
  tacticalSituation.forwardRating = 0;
}

void Player::_CalculateTacticalSituation() {
  const MentalImage *mentalImage = static_cast<PlayerController*>(GetController())->GetMentalImage();
  if (!mentalImage) return;
  assert(IsActive());

  // calculate how free the path forward is
  float time_sec = 0.5f;
  Vector3 checkPos = GetPosition() + Vector3(-team->GetSide(), 0, 0) * sprintVelocity * time_sec;
  tacticalSituation.forwardSpaceRating = AI_CalculateFreeSpace(match, mentalImage, team->GetID(), checkPos, 5.0f, time_sec, true); // FREESPACE :D :D

  // calculate the amount of space this player has
  //tacticalSituation.spaceRating = AI_CalculatePersonalFreeSpace(match, mentalImage, this, 8.0f, 8.0f, 0.2f);
  time_sec = 0.1f;
  checkPos = GetPosition() + GetMovement() * time_sec;
  tacticalSituation.spaceRating = AI_CalculateFreeSpace(match, mentalImage, team->GetID(), checkPos, 5.0f, time_sec, true); // FREESPACE :D :D

  // distance to opponent goal 0 .. 1 == farthest .. closest
  tacticalSituation.forwardRating = 1.0f - clamp((Vector3(pitchHalfW * -team->GetSide(), 0, 0) - GetPosition()).GetLength() / (pitchHalfW * 2.0f), 0.0f, 1.0f);
  tacticalSituation.forwardRating =
      std::pow(tacticalSituation.forwardRating,
               1.5f);  // more important when close to goal
}

void Player::ProcessState(EnvState *state) {
  ProcessStateBase(state);
  state->process(dynamicFormationEntry.role);
  state->process(dynamicFormationEntry.databasePosition);
  state->process(dynamicFormationEntry.position);
  state->process(hasPossession);
  state->process(hasBestPossession);
  state->process(hasUniquePossession);
  state->process(possessionDuration_ms);
  state->process(triggerControlledBallCollision);
  state->process(tacticalSituation.forwardSpaceRating);
  state->process(tacticalSituation.toGoalSpaceRating);
  state->process(tacticalSituation.spaceRating);
  state->process(tacticalSituation.forwardRating);
  state->process(desiredTimeToBall_ms);
  state->process(cards);
  state->process(cardEffectiveTime_ms);
}
