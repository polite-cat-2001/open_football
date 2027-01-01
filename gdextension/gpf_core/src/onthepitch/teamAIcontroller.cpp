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

#include "teamAIcontroller.hpp"

#include <cmath>

#include "AIsupport/AIfunctions.hpp"
#include "setpiece/setpiecelogic.hpp"
#include "setpiece/setpiecepresentation.hpp"

#include "team.hpp"
#include "match.hpp"

#include "../misc/hungarian.h"

#include "../main.hpp"

bool ReverseSortTacticalOpponentInfo(const TacticalOpponentInfo &a, const TacticalOpponentInfo &b) {
  return a.dangerFactor > b.dangerFactor;
}

TeamAIController::TeamAIController(Team *team) : team(team) {
  match = team->GetMatch();
  taker = 0;

  depth = 0.45f;
  width = 0.95f;

  setPieceType = e_SetPiece_None;

  freeKickWallCenter = Vector3(0);
  freeKickWallActive = false;
  freeKickWallBlockUntil_ms = 0;

  offsideTrapX = 0;

  endApplyAttackingRun_ms = 0;
  attackingRunPlayer = 0;
  endApplyTeamPressure_ms = 0;
  teamPressurePlayer = 0;
  endApplyKeeperRush_ms = 0;
  forwardSupportPlayer = 0;

  baseTeamTactics.Set("position_offense_depth_factor", 0.9f);
  baseTeamTactics.Set("position_defense_depth_factor", 0.75f);
  baseTeamTactics.Set("position_offense_width_factor", 0.9f);
  baseTeamTactics.Set("position_defense_width_factor", 0.8f);
  baseTeamTactics.Set("position_offense_ownhalf_factor", 0.52f);
  baseTeamTactics.Set("position_defense_ownhalf_factor", 0.54f);
  baseTeamTactics.Set("position_offense_midfieldfocus", 0.6f);
  baseTeamTactics.Set("position_defense_midfieldfocus", 0.5f);
  baseTeamTactics.Set("position_offense_midfieldfocus_strength", 0.35f);
  baseTeamTactics.Set("position_defense_midfieldfocus_strength", 0.35f);
  baseTeamTactics.Set("position_offense_sidefocus_strength", 0.1f); // take possession factor more seriously (high) or ball position (low)
  baseTeamTactics.Set("position_defense_sidefocus_strength", 0.4f);
  baseTeamTactics.Set("position_offense_microfocus_strength", 0.7f);
  baseTeamTactics.Set("position_defense_microfocus_strength", 0.8f);

  // how much [-1 * this value .. +1 * this value] offset we can add to the above tactics.
  teamTacticsModMultipliers.Set("position_offense_depth_factor", 0.1f);
  teamTacticsModMultipliers.Set("position_defense_depth_factor", 0.1f);
  teamTacticsModMultipliers.Set("position_offense_width_factor", 0.1f);
  teamTacticsModMultipliers.Set("position_defense_width_factor", 0.1f);
  teamTacticsModMultipliers.Set("position_offense_midfieldfocus", 0.3f);
  teamTacticsModMultipliers.Set("position_defense_midfieldfocus", 0.3f);
  teamTacticsModMultipliers.Set("position_offense_sidefocus_strength", 0.1f);
  teamTacticsModMultipliers.Set("position_defense_sidefocus_strength", 0.1f);
  teamTacticsModMultipliers.Set("position_offense_microfocus_strength", 0.15f);
  teamTacticsModMultipliers.Set("position_defense_microfocus_strength", 0.15f);

  offensivenessBias = 0.5f;

  UpdateTactics();
}

TeamAIController::~TeamAIController() {
  if (Verbose()) printf("exiting teamcontroller.. ");
  if (Verbose()) printf("done\n");
}

Player *SelectAttackingRunPlayer(Team *team) {
  Player *possessionPlayer = team->GetDesignatedTeamPossessionPlayer();

  Vector3 offenseFocusPos = possessionPlayer->GetPosition() + Vector3(-team->GetSide() * 26.0f, 0, 0);

  Player *attackingRunPlayer = AI_GetClosestPlayer(team, offenseFocusPos, true, possessionPlayer);
  return attackingRunPlayer;
}

void TeamAIController::Process() {

  if (match->GetActualTime_ms() % 1000 == 0) UpdateTactics();

  CalculateSituation();

  float startDistance = 30.0f + 20.0f * offensivenessBias; // distance from goal where we start holding the opponents (but are likely to fallback somewhat)
  float forceDistance = 6.0f; // minimum distance from goal - try to 'hold' the opp there

  float deepestDanger = (pitchHalfW - startDistance) * team->GetSide();

  // ball as max
  float adaptedBallX = match->GetBall()->Predict(0).coords[0];
  // when far away from our goal (startDistance), drop back more easily. closer to forceDistance, don't buckle.
  adaptedBallX *= team->GetSide(); // > 0 == on our half (easier to work with)
  float offsetX = 20.0f + 10.0f * (1.0f - offensivenessBias); // when ball is this distance away from startDistance, we start falling back more towards forceDistance.
  float startToForcedBias = NormalizedClamp(adaptedBallX, pitchHalfW - startDistance - offsetX, pitchHalfW - forceDistance); // where, between startDistance and forceDistance, is the ball? 0 .. 1
  adaptedBallX += offsetX * (1.0f - startToForcedBias); // the fall back intensity gradually diminishes when getting closer to forceDistance
  adaptedBallX *= team->GetSide(); // back to absolute space
  if (adaptedBallX * team->GetSide() > deepestDanger * team->GetSide()) deepestDanger = adaptedBallX;

  // ballfuture as max
  if (match->GetBall()->Predict(700).coords[0] * team->GetSide() > deepestDanger * team->GetSide()) deepestDanger = match->GetBall()->Predict(700).coords[0];

  // opp as max
  Player *opp = match->GetTeam(abs(team->GetID() - 1))->GetDesignatedTeamPossessionPlayer();
  float cautionDistance = 4.0f * team->GetSide();
  if ((opp->GetPosition().coords[0] + opp->GetMovement().coords[0] * 0.15f + cautionDistance) * team->GetSide() > deepestDanger * team->GetSide()) deepestDanger = opp->GetPosition().coords[0] + opp->GetMovement().coords[0] * 0.1f + cautionDistance;

  // slacking teammate as max
  float lineX = AI_GetOffsideLine(match, match->GetMentalImage(0), abs(team->GetID()));
  float allowSlackDistance = 4.0f; // despite teammates slacking behind line this much, just hold the line
  if (lineX * team->GetSide() - allowSlackDistance > deepestDanger * team->GetSide()) {
    //printf("previous: %f\n", deepestDanger);
    deepestDanger = lineX - allowSlackDistance * team->GetSide();
    //printf("now:      %f\n", deepestDanger);
  }

  /*
  if (team->GetID() == 0) SetRedDebugPilon(Vector3(deepestDanger, 0, 0));
  if (team->GetID() == 1) SetYellowDebugPilon(Vector3(deepestDanger, 0, 0));
  */

  offsideTrapX = deepestDanger;
  // disable
  //offsideTrapX = pitchHalfW * team->GetSide();


  // calculate who's dangerous

  std::vector<Player*> players;
  match->GetActiveTeamPlayers(abs(team->GetID() - 1), players);

  Vector3 mostDangerousPos = Vector3((pitchHalfW - 2.0) * team->GetSide(), 0, 0);
  mostDangerousPos = mostDangerousPos * 0.8f + match->GetBall()->Predict(100).Get2D() * 0.2f;

  tacticalOpponentInfo.clear();

  for (unsigned int i = 0; i < players.size(); i++) {
    TacticalOpponentInfo info;
    info.player = players.at(i);

    info.dangerFactor = 1.0 - NormalizedClamp((players.at(i)->GetPosition() - mostDangerousPos).GetLength(), 0, pitchHalfW * 2);

    // player on ball is most dangerous
    info.dangerFactor *= 0.95f;
    if (players.at(i) == match->GetTeam(abs(team->GetID() - 1))->GetDesignatedTeamPossessionPlayer()) info.dangerFactor += 0.05f;

    tacticalOpponentInfo.push_back(info);
  }

  // sort list
  std::sort(tacticalOpponentInfo.begin(), tacticalOpponentInfo.end(), ReverseSortTacticalOpponentInfo);


  // team pressure

/* DISABLED, interferes with other defense AI code for now
  if (team->GetHumanGamerCount() == 0) {
    if (match->GetBestPossessionTeamID() != team->GetID()) {

      bool opponentFreeRun = false;
      Player *opp = match->GetTeam(abs(team->GetID() - 1))->GetDesignatedTeamPossessionPlayer();
      Vector3 dangerPos = Vector3(pitchHalfW * team->GetSide(), opp->GetPosition().coords[1] * 0.5, 0);
      float oppDangerDistance = (opp->GetPosition() - dangerPos).GetLength();
      Vector3 adaptedGoalPos = Vector3(pitchHalfW * team->GetSide(), 0, 0) * 0.5 + opp->GetPosition() * 0.5;
      float oppGoalDistance = (opp->GetPosition() - adaptedGoalPos).GetLength();
      Player *p = AI_GetClosestPlayer(team, adaptedGoalPos, false);
      float usGoalDistance = (p->GetPosition() - adaptedGoalPos).GetLength();
      if (usGoalDistance > oppGoalDistance - 3.2) opponentFreeRun = true;

      bool closeEnemy = false;
      if (oppDangerDistance < 20) closeEnemy = true;

      if (opponentFreeRun || closeEnemy) {
        ApplyTeamPressure();
      }
    }
  }
*/


  // trigger attacking runs

  if (match->GetActualTime_ms() % 500 == 0 && endApplyAttackingRun_ms <= match->GetActualTime_ms()) {
    if (team->GetHumanGamerCount() < 2) { // with >= 2 human players, one can do the running manually
      if (match->GetBestPossessionTeamID() == team->GetID()) {

        float neededRating = 0.5f;

        // from a certain distance, running is not very useful (can't pass that far)
        Player *runner = SelectAttackingRunPlayer(team);
        if (runner) {
          float distance = (runner->GetPosition() - team->GetDesignatedTeamPossessionPlayer()->GetPosition()).GetLength();
          float distanceRating =
              std::pow(1.0f - NormalizedClamp(distance, 0, 40), 0.5f);

          // more likely to run when there's less defenders in front
          std::vector<Player*> opponents;
          Vector3 spot = runner->GetPosition() * Vector3(1.0f, 0.8f, 0.0f) + Vector3(team->GetSide() * 10.0f, 0, 0);
          AI_GetClosestPlayers(team->GetMatch()->GetTeam(abs(team->GetID() - 1)), spot, false, opponents, 4);
          float oppDensityRating = 1.0f;
          for (unsigned int i = 0; i < opponents.size(); i++) {
            float oppDistance = (opponents.at(i)->GetPosition() - spot).GetLength();
            float oppDistanceRatingInv = std::pow(
                curve(1.0f - NormalizedClamp(oppDistance, 0, 15), 1.0f), 0.5f);
            oppDensityRating -= oppDistanceRatingInv * 0.3f; // subtractive!
          }

          float runConditionsRating = distanceRating * oppDensityRating;

          if (runConditionsRating >= neededRating) {
            ApplyAttackingRun();
            if (Verbose()) printf("!!! tactics induced run !!!\n");
          }
        }

      }
    }
  }

  if (match->GetActualTime_ms() % 1500 == 0) {
    forwardSupportPlayer = AI_GetClosestPlayer(team, team->GetDesignatedTeamPossessionPlayer()->GetPosition() * Vector3(1.0f, 1.0f, 0.0f) + Vector3(-team->GetSide() * 1.5f, 0, 0), false, team->GetDesignatedTeamPossessionPlayer());
  }

  UpdateFreeKickWallJump();

}

float mixup(float base, const std::string &varname, e_PlayerRole role) {

  float value = -100.0f;

  if (role == e_PlayerRole_CB) {
    if (varname.compare("position_offense_width_factor") == 0) value = 0.2f; // wider defense
  }

  if (role == e_PlayerRole_LB || role == e_PlayerRole_RB) {
    if (varname.compare("position_defense_ownhalf_factor") == 0) value = -0.075f; // go forward
    if (varname.compare("position_offense_width_factor") == 0) value = 0.2f; // wider defense
    if (varname.compare("position_offense_ownhalf_factor") == 0) value = -0.1f; // go forward
  }

  if (role == e_PlayerRole_LM || role == e_PlayerRole_RM ||
      role == e_PlayerRole_LW || role == e_PlayerRole_RW) {
    // wingers stay high up to offer counter-attack support
    if (varname.compare("position_defense_ownhalf_factor") == 0) value = -0.05f;
    if (varname.compare("position_offense_ownhalf_factor") == 0) value = -0.1f; // go forward
  }

  if (role == e_PlayerRole_AM) {
    // attackers stay high up to offer counter-attack support
    if (varname.compare("position_defense_depth_factor") == 0) value = 0.125f;
  }

  if (role == e_PlayerRole_CF || role == e_PlayerRole_ST) {
    // strikers stay high up to offer counter-attack support
    if (varname.compare("position_defense_depth_factor") == 0) value = 0.125f;
  }

  if (value > -100.0f) {

    // bias version
    //float rolebias = 0.5f;
    //return clamp(value * rolebias + base * (1.0f - rolebias), 0.0f, 1.0f);

    // offset version
    return clamp(base + value, 0.0f, 1.0f);

  } else {

    return base;

  }

}

Vector3 TeamAIController::GetAdaptedFormationPosition(Player *player, bool useDynamicFormationPosition) {

  bool toggle_yFocus = true;
  bool toggle_microFocus = true;
  bool toggle_midfieldFocus = true;

  e_PlayerRole role;
  if (useDynamicFormationPosition) role = player->GetDynamicFormationEntry().role;
                              else role = player->GetFormationEntry().role;

  Vector3 focalPoint = match->GetDesignatedPossessionPlayer()->GetPosition();
  float urgencyBias = 1.0f - NormalizedClamp((focalPoint - player->GetPosition()).GetLength(), 2.0f, 30.0f);
  float ballX = match->GetBall()->GetAveragePosition(3500 * (1.0f - urgencyBias * 0.7f)).coords[0];
  float ballY = match->GetBall()->GetAveragePosition(4000 * (1.0f - urgencyBias * 0.5f)).coords[1];

  float offense_depthFactor           = mixup( liveTeamTactics.GetReal("position_offense_depth_factor"),        "position_offense_depth_factor", role);
  float defense_depthFactor           = mixup( liveTeamTactics.GetReal("position_defense_depth_factor"),        "position_defense_depth_factor", role);
  float offense_widthFactor           = mixup( liveTeamTactics.GetReal("position_offense_width_factor"),        "position_offense_width_factor", role);
  float defense_widthFactor           = mixup( liveTeamTactics.GetReal("position_defense_width_factor"),        "position_defense_width_factor", role);
  float offense_ownHalfFactor         = mixup( liveTeamTactics.GetReal("position_offense_ownhalf_factor"),      "position_offense_ownhalf_factor", role);
  float defense_ownHalfFactor         = mixup( liveTeamTactics.GetReal("position_defense_ownhalf_factor"),      "position_defense_ownhalf_factor", role);
  float offense_midfieldFocus         = mixup( liveTeamTactics.GetReal("position_offense_midfieldfocus"),       "position_offense_midfieldfocus", role);
  float defense_midfieldFocus         = mixup( liveTeamTactics.GetReal("position_defense_midfieldfocus"),       "position_defense_midfieldfocus", role);
  float offense_midfieldFocusStrength = mixup( liveTeamTactics.GetReal("position_offense_midfieldfocus_strength"), "position_offense_midfieldfocus_strength", role);
  float defense_midfieldFocusStrength = mixup( liveTeamTactics.GetReal("position_defense_midfieldfocus_strength"), "position_defense_midfieldfocus_strength", role);
  float offense_sideFocusStrength     = mixup( liveTeamTactics.GetReal("position_offense_sidefocus_strength"),  "position_offense_sidefocus_strength", role);
  float defense_sideFocusStrength     = mixup( liveTeamTactics.GetReal("position_defense_sidefocus_strength"),  "position_defense_sidefocus_strength", role);
  float offense_microFocusStrength    = mixup( liveTeamTactics.GetReal("position_offense_microfocus_strength"), "position_offense_microfocus_strength", role);
  float defense_microFocusStrength    = mixup( liveTeamTactics.GetReal("position_defense_microfocus_strength"), "position_defense_microfocus_strength", role);
  if (team->GetHumanGamerCount() == 0) {
    const float d = clamp(match->GetMatchDifficulty(), 0.0f, 1.0f);
    defense_microFocusStrength *= (0.52f + 0.48f * d);
  }

  offense_sideFocusStrength += (-0.5 + AI_GetMindSet(role)) * 0.2f;
  defense_sideFocusStrength += ( 0.5 - AI_GetMindSet(role)) * 0.2f;
  offense_sideFocusStrength = clamp(offense_sideFocusStrength + -0.3f + (       offensivenessBias) * 0.3f, 0.0f, 1.0f);
  defense_sideFocusStrength = clamp(defense_sideFocusStrength + -0.3f + (1.0f - offensivenessBias) * 0.3f, 0.0f, 1.0f);
  if (player->GetDebug()) printf("offense: %f, defense: %f\n", offense_sideFocusStrength, defense_sideFocusStrength);

  float possessionAmountBias = NormalizedClamp(fadingTeamPossessionAmount - 0.5f, 0.3f, 0.7f);
  // also take the ball's position as part of the possessionBias equation
  float ballBias = NormalizedClamp(((ballX / pitchHalfW) * -team->GetSide()), -0.7f, 0.7f); // 0 == own half, 1 == opponent half
  // if possessionBias is unclear (near 0.5), take ballBias more seriously as indicator of possession.
  float ballBiasBias = 1.0f - fabs(possessionAmountBias * 2.0f - 1.0f); // biasception
  ballBiasBias *= 0.6f; // don't take ballBias too serious - we need defenders to somewhat keep watch when possession team is unclear, even when the ball is forward
  float possessionBias = possessionAmountBias * (1.0f - ballBiasBias) +
                         ballBias * ballBiasBias;

  possessionBias = clamp(possessionBias + (offensivenessBias - 0.5f) * 0.3f, 0.0f, 1.0f);

  // offense can be a bit more relaxed
  focalPoint = (match->GetBall()->GetAveragePosition(3000).Get2D() * 1.0f + focalPoint * 0.0f) * possessionBias +
               (match->GetBall()->GetAveragePosition(2000).Get2D() * 0.5f + focalPoint * 0.5f) * (1.0f - possessionBias);

  float adaptedDepth = depth * (offense_depthFactor * possessionBias +
                                defense_depthFactor * (1.0f - possessionBias));
  float adaptedWidth = width * (offense_widthFactor * possessionBias +
                                defense_widthFactor * (1.0f - possessionBias));

  float offsetX = pitchHalfW * team->GetSide() * ((offense_ownHalfFactor * 2.0f - 1.0f) * possessionBias +
                                                  (defense_ownHalfFactor * 2.0f - 1.0f) * (1.0f - possessionBias));

  float sideFocusStrength = (offense_sideFocusStrength * possessionBias +
                             defense_sideFocusStrength * (1.0f - possessionBias));

  float sideFocus = possessionBias * 2.0f - 1.0f; // -1 == own side, 1 == opp side

  float sideX = 0.2f * sideFocus * -team->GetSide() * pitchHalfW +
                0.8f * -match->GetAveragePossessionSide(6000) * pitchHalfW;
  // exaggerate: sideX = clamp(sideX * 2.0f, -pitchHalfW, pitchHalfW);
  //if (player->GetDebug()) printf("sideX: %f\n", sideX);
  float centerX = clamp((ballX * (1.0f - sideFocusStrength) + sideX * sideFocusStrength) + offsetX, -pitchHalfW, pitchHalfW);

  // center of width
  float centerY = clamp(ballY, -pitchHalfH, pitchHalfH);

  // leave space for actual depth (50% depth on both sides of center)
  float adaptCenterToFitDepthBias = 0.95f; // the lower this value, the more players will move with the centerX, and be clamped to the edges of the pitch
  float adaptCenterToFitWidthBias = 0.9f; // the lower this value, the more players will move with the centerY, and be clamped to the edges of the pitch
  centerX *= ( (1.0f - adaptedDepth) / 1.0f ) * adaptCenterToFitDepthBias + (1.0f - adaptCenterToFitDepthBias);
  centerY *= ( (1.0f - adaptedWidth) / 1.0f ) * adaptCenterToFitWidthBias + (1.0f - adaptCenterToFitWidthBias);

  float backXBound = centerX - adaptedDepth * pitchHalfW * -team->GetSide();
  float frontXBound = centerX + adaptedDepth * pitchHalfW * -team->GetSide();
  float lowYBound = centerY - adaptedWidth * pitchHalfH;
  float highYBound = centerY + adaptedWidth * pitchHalfH;

  // if (player->GetTeam()->GetID() == 0) {
  //   SetGreenDebugPilon(Vector3(backXBound, 0, 0));
  //   SetBlueDebugPilon(Vector3(frontXBound, 0, 0));
  // }

  // maybe setting offside trap this way doesn't work too well: after all, defensive positioning stuff is done after this, thereby diminishing trap sometimes.
  // on the other hand, maybe this is a good basic trap setup, and we could apply the trap with the applyoffsidetrap function after the defensive positioning as well. (done from the def/mid strategies code)
  if (backXBound * team->GetSide() > GetOffsideTrapX() * team->GetSide()) backXBound = GetOffsideTrapX();

  float xFocus = 0.0f;
  float xFocusStrength = 0.0f;
  float yFocus = ballY * 1.0f;
  float yFocusStrength = 0.5f * possessionBias +
                         0.2f * (1.0f - possessionBias); // todo: make dynamic/configurable

  float defendFactor = (1.0f - AI_GetMindSet(role)) * (1.0f - possessionBias);
  Vector3 microFocus = focalPoint;// * Vector3(1.0f, 0.8f + (1.0f - defendFactor) * 0.2f, 0.0f); // defenders stay in the middle more
  Vector3 defensiveFocusPos = Vector3(clamp(microFocus.coords[0] + team->GetSide() * 2.0f, -pitchHalfW, backXBound * team->GetSide()), microFocus.coords[1] * 0.9f, 0);
  microFocus = (Vector3(clamp(microFocus.coords[0] - team->GetSide() * 1.0f, -pitchHalfW, pitchHalfW), microFocus.coords[1] * 0.9f, 0)) * possessionBias +
               (defensiveFocusPos) * (1.0f - possessionBias);
  float microFocusStrength = (offense_microFocusStrength * possessionBias +
                              defense_microFocusStrength * (1.0f - possessionBias));

  // on own half in possession: little microfocus strength. on own half not in possession: lots of microfocus. other half: the other way around.
  float microFocusSideBias = NormalizedClamp((ballX / pitchHalfW) * -team->GetSide(), -0.7f, 0.7f); // ball on own half == lower values
  microFocusSideBias = microFocusSideBias * 0.7f + 0.3f;
  float autoMicroFocusStrength =
      (std::pow(microFocusSideBias, 0.8f) * possessionBias +
       (std::pow(1.0f - microFocusSideBias, 0.6f)) * (1.0f - possessionBias));
  microFocusStrength = microFocusStrength * (0.2f + 0.8f * autoMicroFocusStrength);
  //if (team->GetID() == 0) printf("microfocusstrength: %f\n", microFocusStrength);

  // midfield focus. higher == more on opponent's half
  float manualMidfieldFocus = (offense_midfieldFocus * possessionBias +
                               defense_midfieldFocus * (1.0f - possessionBias));
  float autoMidfieldFocus = NormalizedClamp((ballX / pitchHalfW) * -team->GetSide(), -0.8f, 0.8f); // midfield follows ball
  //autoMidfieldFocus *= 0.5f + 0.5f * possessionBias; // auto defensive stance on no possession (deemed too defensive)
  float midfieldFocus = manualMidfieldFocus * 0.7f + autoMidfieldFocus * 0.3f;
  //if (player->GetDebug()) printf("midfieldfocus: %f\n", midfieldFocus);
  float midfieldFocusStrength = (offense_midfieldFocusStrength * possessionBias +
                                 defense_midfieldFocusStrength * (1.0f - possessionBias));
  if (!toggle_yFocus) yFocusStrength = 0.0f;
  if (!toggle_microFocus) microFocusStrength = 0.0f;
  if (!toggle_midfieldFocus) midfieldFocusStrength = 0.0f;

  Vector3 desiredPos = AI_GetAdaptedFormationPosition(team->GetMatch(), player, backXBound, frontXBound, lowYBound, highYBound, xFocus, xFocusStrength, yFocus, yFocusStrength, microFocus, microFocusStrength, midfieldFocus, midfieldFocusStrength, useDynamicFormationPosition);

  desiredPos.coords[0] = clamp(desiredPos.coords[0], -pitchHalfW, pitchHalfW);
  desiredPos.coords[1] = clamp(desiredPos.coords[1], -pitchHalfH, pitchHalfH);

  return desiredPos;
}

void TeamAIController::CalculateDynamicRoles() {

  std::vector<Player*> players;
  team->GetActivePlayers(players);

  std::vector<Player*>::iterator iter = players.begin();
  while (iter != players.end()) {
    if ((*iter)->GetFormationEntry().role == e_PlayerRole_GK) {
      players.erase(iter);
      break;
    }
    iter++;
  }

  unsigned int playerNum = players.size();

  // collect adapted formation positions
  std::vector<Vector3> adaptedFormationPositions;
  for (unsigned int y = 0; y < playerNum; y++) {
    adaptedFormationPositions.push_back(GetAdaptedFormationPosition(players.at(y), false));
  }

  // first make a sorted list on all possible distances between players and formation targets
  std::vector<int> distances;
  for (unsigned int x = 0; x < playerNum; x++) {
    for (unsigned int y = 0; y < playerNum; y++) {
      const Vector3 &playerPos = players.at(x)->GetPosition() + players.at(x)->GetMovement() * 0.5;
      const Vector3 &formationPos = adaptedFormationPositions.at(y);
      float distance = (playerPos - formationPos).GetLength();
      distances.push_back(int(std::round(distance * 10)));
    }
  }

  std::sort(distances.begin(), distances.end());

  for (unsigned int i = playerNum; i < distances.size(); i += 5) {

    // libhungarian by Cyrill Stachniss, 2004

    hungarian_problem_t p;

    std::vector<int> r(playerNum * playerNum);

    for (unsigned int x = 0; x < playerNum; x++) {
      for (unsigned int y = 0; y < playerNum; y++) {
        const Vector3 &playerPos = players.at(x)->GetPosition() + players.at(x)->GetMovement() * 0.5;
        const Vector3 &formationPos = adaptedFormationPositions.at(y);
        float cost = (playerPos - formationPos).GetLength();
        int intCost = int(std::round(cost * 10));
        if (intCost >= distances.at(i)) intCost = 50000;
        r[x + y * playerNum] = intCost;
      }
    }

    int** m = array_to_matrix(&r[0], playerNum, playerNum);

    /* initialize the hungarian_problem using the cost matrix*/
    int matrix_size = hungarian_init(&p, m, playerNum, playerNum, HUNGARIAN_MODE_MINIMIZE_COST);

    //fprintf(stderr, "assignment matrix has %d rows and %d columns.\n\n", matrix_size, matrix_size);

    /* some output */
    //fprintf(stderr, "cost-matrix:");
    //hungarian_print_costmatrix(&p);

    /* solve the assignement problem */
    int totalCost = hungarian_solve(&p);

    /* some output */
    //fprintf(stderr, "assignment:");
    //hungarian_print_assignment(&p);

    bool ready = false;
    if (totalCost != -1 && (totalCost < 50000 || i >= distances.size() - 5)) {
      //printf("total cost: %i\n", totalCost);
      // assign dynamic role with best cost
      for (unsigned int x = 0; x < playerNum; x++) {
        for (unsigned int y = 0; y < playerNum; y++) {
          if ((&p)->assignment[y][x] == 1) {
            FormationEntry formationEntry = players.at(y)->GetFormationEntry();
            players.at(x)->SetDynamicFormationEntry(formationEntry);
          }
        }
      }

      ready = true;
    }

    /* free used memory */
    hungarian_free(&p);
    for (unsigned int blah = 0; blah < playerNum; blah++) {
      free(m[blah]);
    }
    free(m);

    if (ready) break;
  }

}

float TeamAIController::CalculateMarkingQuality(Player *player, Player *opp) {

  // todo?: a better method than a virtual line would be a virtual circle, originating from the goalpos with playerpos - goalpos distance as radius. not sure how to calculate 'u' then though

  Vector3 oppPosition = opp->GetPosition() + opp->GetMovement() * 0.1f;
  Vector3 playerPosition = player->GetPosition() + player->GetMovement() * 0.1f;

  // draw virtual line from 'left' to 'right' of player, perpendicular to the goal. anything 'above' this line he can catch up with. well,
  // not if it's too much to the side of this line / closer to goal; there just isn't enough time then to catch up.

  Vector3 goalPos = Vector3(pitchHalfW * team->GetSide(), 0, 0);
  Vector3 toGoal = goalPos - playerPosition;
  float lineLength = clamp((toGoal).GetLength(), 4.0f, 14.0f);
  Line line;
  Vector3 toGoalNorm = toGoal.GetNormalized(Vector3(team->GetSide(), 0, 0));
  Vector3 safetyVec = -toGoalNorm * 0.5f;
  line.SetVertex(0, playerPosition + safetyVec + toGoalNorm.GetRotated2D(-0.5 * pi) * lineLength); // left of player (seen from goal)
  line.SetVertex(1, playerPosition + safetyVec + toGoalNorm.GetRotated2D( 0.5 * pi) * lineLength); // right of player (seen from goal)

  bool oppIsOnRightSideOfLine = line.WhatSide(oppPosition); // notice the descriptive variable name
  float u; // 'position' on line, v0 == 0 .. v1 == 1
  float oppFromLineDistance = line.GetDistanceToPoint(oppPosition, u);

  float adaptedOppFromLineDistance = oppFromLineDistance;
  if (oppIsOnRightSideOfLine) adaptedOppFromLineDistance = fabs(oppFromLineDistance - 2.0f); // we put the 'best spot' a bit further away from the line

  volatile float oppFromLineDistanceFactor = pow(NormalizedClamp(adaptedOppFromLineDistance, 0.0f, 60.0f), 0.5f);
  float oppOnLineDistanceFactor = pow(clamp( fabs(u * 2.0f - 1.0f) , 0.0f, 1.0f), 0.5f);

  float result = 1.0f;

  // opponent further away from the line == bad (well.. not bad.. but not very useful either. probably, another team mate is there, if not, can always catch up when opp gets closer)
  result -= oppFromLineDistanceFactor * 0.5f;
  // opponent further away on the line == bad
  result -= oppOnLineDistanceFactor * 0.5f;

  result = clamp(result, 0.0f, 1.0f);

  // argh, he's passed us already!
  if (!oppIsOnRightSideOfLine) result *= 0.6f;

  // now add a bit of good old fashioned distancerating so that there'll still be some definition if result is now 0.0f
  float oppDistance = 1.0 - NormalizedClamp((playerPosition - oppPosition).GetLength(), 0.0, pitchHalfW * 2.0f);
  result = result * 0.8f + oppDistance * 0.2f;

  /*
  if (player == match->GetDesignatedPossessionPlayer() && opp->GetTimeNeededToGetToBall_ms() < 2000) {
    printf("u: %f\n", u);
    SetRedDebugPilon(line.GetVertex(0));
    SetGreenDebugPilon(line.GetVertex(1));
    //if (line.WhatSide(opp->GetPosition()) == true) SetYellowDebugPilon(opp->GetPosition() + opp->GetMovement() * 0.1);
    //SetYellowDebugPilon(line.GetVertex(0) + (line.GetVertex(1) - line.GetVertex(0)) * u);
  }
  */

  return result;
}

void TeamAIController::CalculateManMarking() {

  // new method

  int numMarkedOpponents = 3;//std::min(match->GetTeam(0)->GetActivePlayerCount(), match->GetTeam(1)->GetActivePlayerCount());
  if (team->GetHumanGamerCount() == 0) {
    const float d = clamp(match->GetMatchDifficulty(), 0.0f, 1.0f);
    if (d < 0.35f) numMarkedOpponents = 1;
    else if (d < 0.85f) numMarkedOpponents = 2;
  }

  const std::vector<TacticalOpponentInfo> &oppInfo = GetTacticalOpponentInfo();

  std::vector<Player*> players;
  team->GetActivePlayers(players);

  // reset previous man marking
  for (unsigned int i = 0; i < players.size(); i++) {
    players.at(i)->SetManMarkingID(-1);
  }

  // most dangerous opponent gets closest player to cover him, and so on
  // (oppInfo is already sorted, most dangerous first. this is done in this->process() which is called earlier from team->process())
  for (unsigned int opp = 0; opp < (unsigned int)std::min((signed int)oppInfo.size(), numMarkedOpponents); opp++) {

    Player *closestPlayer = 0;
    float bestMarkingQuality = -1.0f;
    std::vector<Player*>::iterator closestPlayerIter;
    std::vector<Player*>::iterator iter = players.begin();

    Player *oppPlayer = oppInfo.at(opp).player;

    // find closest player for this opponent
    while (iter != players.end()) {

      if ((*iter)->GetFormationEntry().role != e_PlayerRole_GK) {

        float markingQuality = CalculateMarkingQuality((*iter), oppPlayer);

        if (markingQuality > bestMarkingQuality) {
          closestPlayer = *iter;
          bestMarkingQuality = markingQuality;
          closestPlayerIter = iter;
        }
      }

      iter++;
    }

    if (closestPlayer) {
      //printf("oppID: %i\n", oppPlayer->GetID());
      closestPlayer->SetManMarkingID(oppPlayer->GetID());
      players.erase(closestPlayerIter);
    }

    if (players.size() == 0) break;
  }
  //printf("\n");
}

void TeamAIController::ApplyOffsideTrap(Vector3 &position) const {

  // binary 'hard clamp' method
  //if (position.coords[0] * team->GetSide() > offsideTrapX * team->GetSide()) position.coords[0] = offsideTrapX;

  // smooth version

  // area, centered around offsideTrapX, that will be compressed.
  // so the area from [offsideTrapX - areaLength .. offsideTrapX + areaLength] will be compressed into [offsideTrapX .. offsideTrapX + areaLength]
  float areaHalfLength = 2.0f;//4.0f;
  float absPosX = position.coords[0] * team->GetSide();
  float absOffsideTrapX = offsideTrapX * team->GetSide();

  if (absPosX > absOffsideTrapX - areaHalfLength) {

    float areaFront = absOffsideTrapX - areaHalfLength;
    float posFromAreaFront = absPosX - areaFront;
    float posFactor = posFromAreaFront / (areaHalfLength * 2.0f);
    posFactor = clamp(posFactor, 0.0f, 1.0f); // 0.0f == most forward, 1.0f == deepest players
    //posFactor = pow(posFactor, 0.5f); // don't impact players on the non-offside side of the offsideline as much as the other way around

    float absResultPosX = areaFront + areaHalfLength * posFactor; // this compresses the 2 * areaHalfLength into 1 * areaHalfLength

    position.coords[0] = absResultPosX * team->GetSide();
  }

}

void TeamAIController::PrepareSetPiece(e_SetPiece setPiece, int takerTeamID, Player *forcedTaker) {
  setPieceType = setPiece;

  if (takerTeamID == -1) assert(setPieceType == e_SetPiece_None);
  if (setPieceType == e_SetPiece_None) {
    // The set piece has been taken: keep the free-kick wall state intact so the wall-jump trigger
    // can still fire this tick (the ball starts moving exactly when the set piece ends). A new set
    // piece rebuilds it below.
    return;
  }

  // A new set piece: drop any wall left over from the previous one.
  freeKickWallPlayers.clear();
  freeKickWallCenter = Vector3(0);
  freeKickWallActive = false;
  freeKickWallBlockUntil_ms = 0;

  std::vector<Player*> players;
  team->GetActivePlayers(players);
  std::vector<Player*>::iterator iter = players.begin();
  while (iter != players.end()) {
    if ((*iter)->GetFormationEntry().role == e_PlayerRole_GK) {
      (*iter)->ResetPosition(Vector3(pitchHalfW * team->GetSide() * 0.98, 0, 0), match->GetBall()->Predict(0).Get2D());
      iter = players.erase(iter);
    } else {
      iter++;
    }
  }

  Match *match = team->GetMatch();

  bool isTakerTeam = takerTeamID == team->GetID() ? true : false;
  Team *takerTeam = isTakerTeam ? team : match->GetTeam(abs(team->GetID() - 1));

  if (isTakerTeam) team->SetFadingTeamPossessionAmount(1.5);
              else team->SetFadingTeamPossessionAmount(0.5);

  switch (setPiece) {

    case e_SetPiece_KickOff:
      for (unsigned int i = 0; i < players.size(); i++) {
        Vector3 basePos = players.at(i)->GetFormationEntry().position * Vector3(-team->GetSide() * pitchHalfW * 0.6, -team->GetSide() * pitchHalfH * 0.6, 0);
        basePos.coords[1] += random(-2.0f, 2.0f); // to stop people from bumping into each other and such
        basePos.coords[0] *= 0.5;
        basePos.coords[0] += (pitchHalfW * 0.2) * team->GetSide();
        if (basePos.coords[0] * team->GetSide() < 0.5) basePos.coords[0] = 0.5 * team->GetSide(); // not allowed to stand on opp side
        if (basePos.GetLength() < 9.4) { // not allowed to stand in center spot
          basePos.Normalize(Vector3(team->GetSide(), 0, 0));
          basePos *= 9.4;
        }
        // One-player restart: no second kickoff player beside the ball. Everyone
        // stays in their own half; the taker is placed on the ball afterwards.
        players.at(i)->ResetPosition(basePos, match->GetBall()->Predict(0).Get2D());
      }
      break;

    case e_SetPiece_GoalKick:
      for (unsigned int i = 0; i < players.size(); i++) {
        float backXBound, frontXBound, lowYBound, highYBound;
        if (isTakerTeam) {
          backXBound = team->GetSide() * pitchHalfW * 0.5;
          frontXBound = -team->GetSide() * pitchHalfW * 0.2;
        } else {
          backXBound = team->GetSide() * pitchHalfW * 0.4;
          frontXBound = -team->GetSide() * pitchHalfW * 0.1;
        }
        lowYBound = -pitchHalfH * 0.7;
        highYBound = pitchHalfH * 0.7;
        Vector3 basePos = AI_GetAdaptedFormationPosition(match, players.at(i), backXBound, frontXBound, lowYBound, highYBound, 0, 0, 0, 0, 0, 0, 0, 0, false);
        players.at(i)->ResetPosition(basePos, match->GetBall()->Predict(0).Get2D());
      }
      break;

    case e_SetPiece_Corner:
      for (unsigned int i = 0; i < players.size(); i++) {
        float backXBound, frontXBound, lowYBound, highYBound, xFocus, xFocusStrength, yFocus, yFocusStrength, midfieldFocus, midfieldFocusStrength;
        Vector3 ballPos = match->GetBall()->Predict(0).Get2D();
        if (isTakerTeam) {
          backXBound = -team->GetSide() * pitchHalfW * 0.2;
          frontXBound = -team->GetSide() * pitchHalfW * 0.96;
          xFocus = frontXBound * 0.85;
          xFocusStrength = 0.7f;
          yFocus = ballPos.coords[1] * 0.1f;
          yFocusStrength = 0.7f;
          midfieldFocus = 0.9f;
          midfieldFocusStrength = 0.5f;
        } else {
          backXBound = team->GetSide() * pitchHalfW * 0.98;
          frontXBound = team->GetSide() * pitchHalfW * 0.5;
          xFocus = backXBound * 0.94;
          xFocusStrength = 0.8f;
          yFocus = ballPos.coords[1] * 0.1f;
          yFocusStrength = 0.9f;
          midfieldFocus = 0.1f;
          midfieldFocusStrength = 0.7f;
        }
        lowYBound = -pitchHalfH * 0.6;
        highYBound = pitchHalfH * 0.6;
        Vector3 basePos = AI_GetAdaptedFormationPosition(match, players.at(i), backXBound, frontXBound, lowYBound, highYBound, xFocus, xFocusStrength, yFocus, yFocusStrength, Vector3(ballPos.coords[0] * 0.95f, ballPos.coords[1] * 0.1f, 0), 0.9, midfieldFocus, midfieldFocusStrength, false);
        players.at(i)->ResetPosition(basePos, match->GetBall()->Predict(0).Get2D());
      }
      break;

    case e_SetPiece_ThrowIn:
      for (unsigned int i = 0; i < players.size(); i++) {
        float backXBound, frontXBound, lowYBound, highYBound, xFocus, xFocusStrength, yFocus, yFocusStrength;
        Vector3 ballPos = match->GetBall()->Predict(0).Get2D();
        if (isTakerTeam) {
          backXBound = clamp(ballPos.coords[0] + 30 * team->GetSide(), -pitchHalfW, pitchHalfW);
          frontXBound = clamp(ballPos.coords[0] + 20 * -team->GetSide(), -pitchHalfW, pitchHalfW);
          xFocus = clamp(ballPos.coords[0] + 4 * -team->GetSide(), -pitchHalfW, pitchHalfW);
          xFocusStrength = 0.4;
          yFocus = ballPos.coords[1] * 0.996;
          yFocusStrength = 0.6;
        } else {
          backXBound = clamp(ballPos.coords[0] + 30 * team->GetSide(), -pitchHalfW, pitchHalfW);
          frontXBound = clamp(ballPos.coords[0] + 15 * -team->GetSide(), -pitchHalfW, pitchHalfW);
          xFocus = clamp(ballPos.coords[0] + 16 * team->GetSide(), -pitchHalfW, pitchHalfW);
          xFocusStrength = 0.2;
          yFocus = ballPos.coords[1] * 0.95;
          yFocusStrength = 0.5;
        }
        lowYBound = -pitchHalfH * 0.75f + ballPos.coords[1] * 0.25f;
        highYBound = pitchHalfH * 0.75f + ballPos.coords[1] * 0.25f;
        Vector3 basePos = AI_GetAdaptedFormationPosition(match, players.at(i), backXBound, frontXBound, lowYBound, highYBound, xFocus, xFocusStrength, yFocus, yFocusStrength, ballPos, 0.7, 0, 0, false);
        players.at(i)->ResetPosition(basePos, match->GetBall()->Predict(0).Get2D());
      }
      break;

    case e_SetPiece_FreeKick:
      {
        Vector3 ballPos = match->GetBall()->Predict(0).Get2D();
        // Attacking direction of the taking team (+1 attacking +X, -1 attacking -X).
        const float attackX = isTakerTeam ? (float)(-team->GetSide()) : (float)(team->GetSide());
        const float ballAttX = ballPos.coords[0] * attackX;
        const float distToAttackedGoal = (Vector3(attackX * pitchHalfW, 0.0f, 0.0f) - ballPos).GetLength();
        const bool isBoxCrossFk = (ballAttX >= 10.0f) &&
                                  (distToAttackedGoal > 25.0f || std::fabs(ballPos.coords[1]) > 15.0f);

        if (isBoxCrossFk && !players.empty()) {
          // Attacking crossing free kick (flank or deep 25..45 m): pack the penalty box with
          // runners & defenders (attackers strictly onside behind the defending line) while
          // keeping a short-pass outlet and counter-attack cover.
          const float ballYSign = (ballPos.coords[1] >= 0.0f) ? 1.0f : -1.0f;

          if (isTakerTeam) {
            // Rank players by box-presence priority: forwards/AMs + 1-2 aerial CBs/CMs into box,
            // 1 midfielder near the ball as a short outlet, remaining defenders back for cover.
            auto boxPriority = [](e_PlayerRole r) -> int {
              switch (r) {
                case e_PlayerRole_ST:
                case e_PlayerRole_CF: return 100;
                case e_PlayerRole_LW:
                case e_PlayerRole_RW: return 85;
                case e_PlayerRole_AM: return 80;
                case e_PlayerRole_CB: return 72; // tall CBs come up for set-piece crosses
                case e_PlayerRole_CM: return 62;
                case e_PlayerRole_LM:
                case e_PlayerRole_RM: return 55;
                case e_PlayerRole_DM: return 30;
                case e_PlayerRole_LB:
                case e_PlayerRole_RB: return 20;
                default: return 40;
              }
            };
            std::vector<unsigned int> order(players.size());
            for (unsigned int i = 0; i < players.size(); i++) order[i] = i;
            std::stable_sort(order.begin(), order.end(), [&](unsigned int a, unsigned int b) {
              return boxPriority(players[a]->GetFormationEntry().role) >
                     boxPriority(players[b]->GetFormationEntry().role);
            });

            // 6 slots inside the penalty box (attX in 40.6..43.6 -> safely inside 38.5 box edge
            // and strictly ONSIDE behind the tight defending markers at 42.6..44.8; even after
            // taker is pulled out, 5 attackers remain in the box tightly marked by defenders).
            const float boxSlots[6][2] = {
              { 43.2f,  ballYSign * 4.6f },  // near-post runner
              { 43.6f,  ballYSign * 0.4f },  // penalty-spot target
              { 43.0f, -ballYSign * 4.5f },  // far-post target
              { 41.8f, -ballYSign * 7.8f },  // back-post / far-channel runner
              { 41.4f,  ballYSign * 2.2f },  // central second-ball runner
              { 40.6f,  ballYSign * 7.4f },  // near-channel edge of box
            };
            const int numBox = std::min((int)order.size(), 6);
            for (int k = 0; k < numBox; k++) {
              Vector3 pos(attackX * boxSlots[k][0], boxSlots[k][1], 0.0f);
              if ((pos - ballPos).GetLength() < 4.5f) {
                pos = ballPos + (pos - ballPos).GetNormalized(Vector3(attackX, -ballYSign, 0.0f)) * 4.5f;
              }
              pos.coords[0] = clamp(pos.coords[0], -pitchHalfW + 1.5f, pitchHalfW - 1.5f);
              pos.coords[1] = clamp(pos.coords[1], -pitchHalfH + 2.0f, pitchHalfH - 2.0f);
              players[order[k]]->ResetPosition(pos, ballPos);
            }

            // 1 short-pass outlet ~9.5 m inboard/slightly back from the ball.
            int nextIdx = numBox;
            if (nextIdx < (int)order.size()) {
              Vector3 inboard(-attackX * 2.5f, -ballYSign * 9.0f, 0.0f);
              if (std::fabs(ballPos.coords[1]) < 8.0f) {
                inboard = Vector3(-attackX * 3.5f, -ballYSign * 9.5f, 0.0f);
              }
              Vector3 shortPos = ballPos + inboard;
              shortPos.coords[0] = clamp(shortPos.coords[0], -pitchHalfW + 3.0f, pitchHalfW - 3.0f);
              shortPos.coords[1] = clamp(shortPos.coords[1], -pitchHalfH + 3.0f, pitchHalfH - 3.0f);
              players[order[nextIdx]]->ResetPosition(shortPos, ballPos);
              nextIdx++;
            }

            // Remaining 2-3 players stay back for counter-attack cover.
            const float coverAttX = clamp(std::min(ballAttX - 10.0f, 24.0f), -6.0f, 24.0f);
            const int rem = (int)order.size() - nextIdx;
            for (int r = 0; r < rem; r++) {
              float ySpan = (rem > 1) ? (-10.0f + 20.0f * ((float)r / (float)(rem - 1))) : 0.0f;
              Vector3 coverPos(attackX * coverAttX, ySpan, 0.0f);
              players[order[nextIdx + r]]->ResetPosition(coverPos, ballPos);
            }
          } else {
            // Defending team: place 5 defensive players across the penalty box (43.8..46.0 m ->
            // deep line around penalty spot / 9-11 m from goal line), and remaining 5 midfielders/
            // forwards nearer the ball / edge of box so the wall picker draws from them instead
            // of emptying the penalty area.
            auto defBoxPriority = [](e_PlayerRole r) -> int {
              switch (r) {
                case e_PlayerRole_CB: return 100;
                case e_PlayerRole_LB:
                case e_PlayerRole_RB: return 90;
                case e_PlayerRole_DM: return 80;
                case e_PlayerRole_CM: return 55;
                case e_PlayerRole_LM:
                case e_PlayerRole_RM: return 45;
                case e_PlayerRole_AM: return 30;
                case e_PlayerRole_LW:
                case e_PlayerRole_RW: return 20;
                case e_PlayerRole_ST:
                case e_PlayerRole_CF: return 10;
                default: return 40;
              }
            };
            std::vector<unsigned int> order(players.size());
            for (unsigned int i = 0; i < players.size(); i++) order[i] = i;
            std::stable_sort(order.begin(), order.end(), [&](unsigned int a, unsigned int b) {
              return defBoxPriority(players[a]->GetFormationEntry().role) >
                     defBoxPriority(players[b]->GetFormationEntry().role);
            });

            // 5 defenders tightly man-marking the 5 primary attacking box slots (~1.2 m goal-side
            // on each attacker's shoulder, keeping attackers cleanly onside at <= 43.6 vs 44.8).
            const float defSlots[5][2] = {
              { 44.3f,  ballYSign * 4.2f },  // tight goal-side on near-post runner
              { 44.8f,  ballYSign * 0.9f },  // tight goal-side on penalty-spot target
              { 44.2f, -ballYSign * 4.0f },  // tight goal-side on far-post target
              { 43.0f, -ballYSign * 7.2f },  // tight goal-side on back-post runner
              { 42.6f,  ballYSign * 1.8f },  // tight goal-side on central runner
            };
            const int numDefBox = std::min((int)order.size(), 5);
            for (int k = 0; k < numDefBox; k++) {
              Vector3 pos(attackX * defSlots[k][0], defSlots[k][1], 0.0f);
              if ((pos - ballPos).GetLength() < freeKickWallDistance) {
                pos = ballPos + (pos - ballPos).GetNormalized(Vector3(attackX, -ballYSign, 0.0f)) * freeKickWallDistance;
              }
              pos.coords[0] = clamp(pos.coords[0], -pitchHalfW + 1.5f, pitchHalfW - 1.5f);
              pos.coords[1] = clamp(pos.coords[1], -pitchHalfH + 2.0f, pitchHalfH - 2.0f);
              players[order[k]]->ResetPosition(pos, ballPos);
            }

            // Remaining 5 players (mids/forwards): 3 near the ball-side edge of box (ready to form
            // the wall or press a short pass), 2 higher upfield for counter-attacking.
            const int rem = (int)order.size() - numDefBox;
            for (int r = 0; r < rem; r++) {
              Vector3 pos;
              if (r < 3) {
                // Edge-of-box / wall-candidate band (closer to ball so wall picks from here).
                const float edgeAttX = clamp(ballAttX + 9.8f + (float)r * 1.2f, 20.0f, 39.5f);
                const float edgeY = clamp(ballPos.coords[1] * 0.65f + ((float)r - 1.0f) * 4.0f, -18.0f, 18.0f);
                pos = Vector3(attackX * edgeAttX, edgeY, 0.0f);
              } else {
                // Counter-attack outlets near halfway / opposing side of ball.
                const float outletAttX = clamp(ballAttX - 10.0f - (float)(r - 3) * 6.0f, -12.0f, 24.0f);
                const float outletY = ((r % 2 == 0) ? -1.0f : 1.0f) * 8.0f;
                pos = Vector3(attackX * outletAttX, outletY, 0.0f);
              }
              if ((pos - ballPos).GetLength() < freeKickWallDistance) {
                pos = ballPos + (pos - ballPos).GetNormalized(Vector3(attackX, -ballYSign, 0.0f)) * freeKickWallDistance;
              }
              pos.coords[0] = clamp(pos.coords[0], -pitchHalfW + 1.5f, pitchHalfW - 1.5f);
              pos.coords[1] = clamp(pos.coords[1], -pitchHalfH + 2.0f, pitchHalfH - 2.0f);
              players[order[numDefBox + r]]->ResetPosition(pos, ballPos);
            }
          }
        } else {
          for (unsigned int i = 0; i < players.size(); i++) {
            float backXBound, frontXBound, lowYBound, highYBound, xFocus, xFocusStrength, yFocus, yFocusStrength;
            if (isTakerTeam) {
              float xOffset = clamp((ballPos.coords[0] * -team->GetSide()) / pitchHalfW, -1.0, 1.0) * 0.5 + 0.5; // 0 == close to our goal, 1 == far from our goal
              backXBound = clamp(team->GetSide() * pitchHalfW * (0.7 - xOffset * 0.7), -pitchHalfW, pitchHalfW);
              frontXBound = clamp(team->GetSide() * pitchHalfW * (-0.3 - xOffset * 0.7), -pitchHalfW, pitchHalfW);
              xFocus = clamp(ballPos.coords[0] + 10 * -team->GetSide(), -pitchHalfW, pitchHalfW);
              xFocusStrength = 0.5 + xOffset * 0.2;
              yFocus = ballPos.coords[1] * 0.4;
              yFocusStrength = 0.6 + xOffset * 0.2;
            } else {
              float xOffset = clamp((ballPos.coords[0] * -team->GetSide()) / pitchHalfW, -1.0, 1.0) * 0.5 + 0.5; // 0 == close to our goal, 1 == far from our goal
              backXBound = clamp(team->GetSide() * pitchHalfW * (1.0 - xOffset * 0.6), -pitchHalfW, pitchHalfW);
              frontXBound = clamp(team->GetSide() * pitchHalfW * (0.5 - xOffset * 0.8), -pitchHalfW, pitchHalfW);
              xFocus = clamp(ballPos.coords[0] + 20 * team->GetSide(), -pitchHalfW, pitchHalfW);
              xFocusStrength = 0.6 - xOffset * 0.4;
              yFocus = ballPos.coords[1] * 0.2;
              yFocusStrength = 0.8 - xOffset * 0.4;
            }
            lowYBound = -pitchHalfH * 0.7;
            highYBound = pitchHalfH * 0.7;
            Vector3 basePos = AI_GetAdaptedFormationPosition(match, players.at(i), backXBound, frontXBound, lowYBound, highYBound, xFocus, xFocusStrength, yFocus, yFocusStrength, ballPos, 0.4, 0, 0, false);

            // keep distance (IFAB 9.15 m law: defenders stay this far from the ball)
            if (!isTakerTeam) {
              if ((basePos - match->GetBall()->Predict(0).Get2D()).GetLength() < freeKickWallDistance) {
                basePos = match->GetBall()->Predict(0).Get2D() + (basePos - match->GetBall()->Predict(0).Get2D()).GetNormalized() * freeKickWallDistance;
              }
            }

            players.at(i)->ResetPosition(basePos, match->GetBall()->Predict(0).Get2D());
          }
        }
      }

      // wall (spec §10, #34): a row of the N nearest AI field players on the ball->near-post line,
      // spaced shoulder-to-shoulder; the goalkeeper and any human-controlled player are left alone.
      if (!isTakerTeam) {
        Vector3 ballPos = match->GetBall()->Predict(0).Get2D();
        Vector3 ownGoal(team->GetSide() * pitchHalfW, 0, 0);
        float distToGoal = (ballPos - ownGoal).GetLength();
        int count = 0;
        if (distToGoal <= freeKickWallFarDist) {
          if (distToGoal <= freeKickWallNearDist) {
            count = freeKickWallMaxPlayers;
          } else {
            float t = (distToGoal - freeKickWallNearDist) / (freeKickWallFarDist - freeKickWallNearDist);
            count = (int)round(freeKickWallMaxPlayers + (freeKickWallMinPlayers - freeKickWallMaxPlayers) * t);
          }
        }
        if (count > 0) {
          // N nearest field players, excluding the human-controlled player (players already has the GK removed)
          std::vector<Player*> result;
          std::vector<bool> used(players.size(), false);
          for (int k = 0; k < count; k++) {
            float bestDistance = 1e9f;
            int best = -1;
            for (unsigned int i = 0; i < players.size(); i++) {
              if (used.at(i) || team->IsHumanControlled(players.at(i)->GetID())) continue;
              float distance = (players.at(i)->GetPosition().Get2D() - ballPos).GetLength();
              if (distance < bestDistance) { bestDistance = distance; best = (int)i; }
            }
            if (best == -1) break;
            used.at(best) = true;
            result.push_back(players.at(best));
          }

          // row: on the ball->near-post line, freeKickWallDistance from the ball; if the goal is
          // closer than that, sit on the goal line instead, centred on the goal mouth.
          Vector3 goalCenter(ownGoal.coords[0], 0, 0);
          Vector3 nearPost(ownGoal.coords[0], (ballPos.coords[1] < 0 ? -goalHalfWidth : goalHalfWidth), 0);
          Vector3 toNear = (nearPost - ballPos).Get2D();
          Vector3 center;
          Vector3 right;
          if (toNear.GetLength() <= freeKickWallDistance) {
            center = goalCenter;
            right = Vector3(0, 1, 0);
          } else {
            Vector3 dir = toNear.GetNormalized();
            center = ballPos + dir * freeKickWallDistance;
            right = Vector3(-dir.coords[1], dir.coords[0], 0);
          }

          int n = (int)result.size();
          for (int i = 0; i < n; i++) {
            float offset = (i - (n - 1) * 0.5f) * freeKickWallSpacing;
            result.at(i)->ResetPosition(center + right * offset, ballPos);
          }
          freeKickWallCenter = center;
          freeKickWallPlayers = result;
          freeKickWallActive = !result.empty();
        }
      }

      break;

    case e_SetPiece_Penalty:
      for (unsigned int i = 0; i < players.size(); i++) {
        float backXBound, frontXBound, lowYBound, highYBound, xFocus, xFocusStrength, yFocus, yFocusStrength;
        Vector3 ballPos = match->GetBall()->Predict(0).Get2D();
        if (isTakerTeam) {
          backXBound = clamp(ballPos.coords[0] + 50 * team->GetSide(), -pitchHalfW, pitchHalfW);
          frontXBound = clamp(ballPos.coords[0] + 10 * -team->GetSide(), -pitchHalfW, pitchHalfW);
          xFocus = ballPos.coords[0];
          xFocusStrength = 0.6;
          yFocus = 0.0;
          yFocusStrength = 0.8;
        } else {
          backXBound = clamp(ballPos.coords[0] + 11 * team->GetSide(), -pitchHalfW, pitchHalfW);
          frontXBound = clamp(ballPos.coords[0] + 20 * -team->GetSide(), -pitchHalfW, pitchHalfW);
          xFocus = ballPos.coords[0];
          xFocusStrength = 1.0;
          yFocus = 0.0;
          yFocusStrength = 1.0;
        }
        lowYBound = -pitchHalfH * 0.8;
        highYBound = pitchHalfH * 0.8;
        Vector3 basePos = AI_GetAdaptedFormationPosition(match, players.at(i), backXBound, frontXBound, lowYBound, highYBound, xFocus, xFocusStrength, yFocus, yFocusStrength, 0, 0, 0, 0, false);

        // outside the box
        signed int penaltySide = (match->GetBall()->Predict(0).coords[0] < 0) ? -1 : 1;
        if (basePos.coords[0] * penaltySide > pitchHalfW - 16.5 - 0.5) basePos.coords[0] = (pitchHalfW - 16.5 - 0.5) * penaltySide;

        // outside penalty arc as well
        if ((basePos - match->GetBall()->Predict(0).Get2D()).GetLength() < 9.15 + 0.5) {
          basePos = match->GetBall()->Predict(0).Get2D() + (basePos - match->GetBall()->Predict(0).Get2D()).GetNormalized() * (9.15 + 0.5);
        }

        players.at(i)->ResetPosition(basePos, match->GetBall()->Predict(0).Get2D());
      }
      break;

    default:
      for (unsigned int i = 0; i < players.size(); i++) {
        Vector3 basePos = players.at(i)->GetFormationEntry().position * Vector3(-team->GetSide() * pitchHalfW * 0.7, -team->GetSide() * pitchHalfH * 0.7, 0);

        players.at(i)->ResetPosition(basePos, match->GetBall()->Predict(0).Get2D());
      }
      break;

  }

  if (isTakerTeam) {
    // Designated taker (set in the game plan) if still on the pitch; otherwise
    // GetRolePlayer falls back to the best-suited active player. Corner side is
    // from the taker's view of the goal: left corner == negative y on the pitch.
    // A forced taker (taker menu #30) skips this selection.
    if (forcedTaker) {
      taker = forcedTaker;
    } else {
    taker = 0;
    if (setPiece == e_SetPiece_Penalty) {
      taker = team->GetRolePlayer(e_TeamRole_PenaltyTaker);
    } else if (setPiece == e_SetPiece_FreeKick) {
      // Own half: a free kick is a clearance, so the closest player takes it.
      // Opponent half: the designated near/far taker (near == within shooting
      // range of the goal, far == a crossing range free kick).
      Vector3 ballPos = match->GetBall()->Predict(0).Get2D();
      if (ballPos.coords[0] * team->GetSide() > 0) {
        taker = AI_GetClosestPlayer(team, ballPos, false);
      } else {
        Vector3 goalPos(-team->GetSide() * pitchHalfW, 0, 0);
        bool nearGoal = (ballPos - goalPos).GetLength() < freeKickNearDistance;
        taker = team->GetRolePlayer(nearGoal ? e_TeamRole_FreeKickTakerNear : e_TeamRole_FreeKickTakerFar);
      }
    } else if (setPiece == e_SetPiece_Corner) {
      bool left = match->GetBall()->Predict(0).coords[1] < 0;
      taker = team->GetRolePlayer(left ? e_TeamRole_CornerTakerLeft : e_TeamRole_CornerTakerRight);
    }
    if (!taker) taker = AI_GetClosestPlayer(team, match->GetBall()->Predict(0).Get2D(), false);
    }

    PositionSetPieceTaker();

  } else taker = 0;

  // keep distance from ball
  float minDistance = 2.0;
  if (!isTakerTeam) minDistance = 5.0;
  for (unsigned int i = 0; i < players.size(); i++) {
    if (players.at(i) != taker) {
      Vector3 toBall = players.at(i)->GetPosition() - match->GetBall()->Predict(0).Get2D();
      float ballDistance = (toBall).GetLength();
      if (ballDistance < minDistance) players.at(i)->ResetPosition(players.at(i)->GetPosition() + toBall.GetNormalized(0) * minDistance, match->GetBall()->Predict(0).Get2D());
    }
  }

}

void TeamAIController::PositionSetPieceTaker() {
  if (!taker) return;
  Vector3 ballPos = match->GetBall()->Predict(0).Get2D();
  if (setPieceType == e_SetPiece_ThrowIn) {
    taker->ResetPosition(ballPos + ballPos.GetNormalized(Vector3(0, -team->GetSide(), 0)) * 0.3f, ballPos);
  } else if (setPieceType == e_SetPiece_KickOff) {
    // One-player restart: stand on the opponent side of the ball facing our
    // own goal, so the back pass is a normal instep kick with the ball in front.
    Vector3 pos = ballPos + Vector3(-team->GetSide() * 0.3f, 0.0f, 0.0f);
    Vector3 lookAt = ballPos + Vector3(team->GetSide() * 10.0f, 0.0f, 0.0f);
    taker->ResetPosition(pos, lookAt);
  } else {
    // Free kick, corner, goal kick and penalty: stand behind the ball along the kick heading,
    // shifted laterally to the strong-foot side, so the taker's kicking foot swings into the ball
    // (open_football run-up idea). The heading is the ball->target direction for the set-piece type.
    e_SetPiece headingType = (setPieceType == e_SetPiece_Penalty) ? e_SetPiece_FreeKick : setPieceType;
    Vector3 heading = setpiecelogic::SetPieceBaseHeading(headingType, ballPos, team->GetSide());
    Vector3 pos = setpiecelogic::SetPieceTakerPosition(ballPos, heading, taker->IsLeftFooted(),
                                                       _default_SetPiece_RunupDist, _default_SetPiece_RunupFootLateral);
    // Keep set-piece run-ups inside the stadium ad-board corridor (gpf_stadium.glb) on all 4 corners.
    pos.coords[0] = clamp(pos.coords[0], -(pitchHalfW + 3.2f), pitchHalfW + 3.2f);
    pos.coords[1] = clamp(pos.coords[1], -(pitchHalfH + 3.2f), pitchHalfH + 3.2f);
    taker->ResetPosition(pos, ballPos);
  }
  if (setPieceType == e_SetPiece_ThrowIn) taker->SelectRetainAnim();
}

bool TeamAIController::IsFreeKickWallPlayer(Player *player) const {
  for (unsigned int i = 0; i < freeKickWallPlayers.size(); i++) {
    if (freeKickWallPlayers.at(i) == player) return true;
  }
  return false;
}

bool TeamAIController::IsFreeKickWallBlocking(Player *player) const {
  if (!IsFreeKickWallPlayer(player)) return false;
  if (match->IsSoloArenaMode()) return true;
  if (freeKickWallActive || match->IsInSetPiece()) return true;
  if (match->GetActualTime_ms() < freeKickWallBlockUntil_ms) return true;
  return player->GetCurrentFunctionType() == e_FunctionType_Special;
}

void TeamAIController::ClearFreeKickWall() {
  freeKickWallPlayers.clear();
  freeKickWallCenter = Vector3(0);
  freeKickWallActive = false;
  freeKickWallBlockUntil_ms = 0;
}

void TeamAIController::UpdateFreeKickWallJump() {
  // Predictive synchronized wall jump (spec §5.3.1): 000_jump_wall.anim crouches for ~250ms and
  // reaches peak height at ~500ms. Estimate flight time to the wall and trigger ONLY on direct
  // free-kick shots (e_FunctionType_Shot) when (timeToKick + estFlightToWall) <= 0.50s so the wall
  // peaks as the ball arrives (and never jumps on a ShortPass or HighPass).
  if (!freeKickWallActive) return;
  if (freeKickWallPlayers.empty()) { freeKickWallActive = false; return; }

  Player *fkTaker = match->GetSetPiecePresentation() ? match->GetSetPiecePresentation()->GetTaker() : 0;
  if (fkTaker) {
    const e_FunctionType takerFn = fkTaker->GetCurrentFunctionType();
    if (fkTaker->TouchPending()) {
      if (takerFn != e_FunctionType_Shot) {
        if (takerFn == e_FunctionType_ShortPass || takerFn == e_FunctionType_LongPass || takerFn == e_FunctionType_HighPass) {
          freeKickWallActive = false;
        }
        return;
      }
      const float wallPeak_s = 0.50f;
      int framesToTouch = fkTaker->GetTouchFrame() - fkTaker->GetCurrentFrame();
      if (framesToTouch >= 0) {
        float timeToKick_s = framesToTouch * 0.01f;
        float estFlight_s = 0.36f;
        if (fkTaker->HasSetPieceLaunch()) {
          Vector3 launch = fkTaker->GetSetPieceLaunch();
          float horizSpeed = std::max(launch.Get2D().GetLength(), 8.0f);
          float distToWall = (freeKickWallCenter - match->GetBall()->Predict(0).Get2D()).GetLength();
          bool lowTurf = (std::fabs(launch.coords[2]) < 0.05f);
          // Turf drag + linear friction slows ground drives (~1.34x), air drag slows lofted kicks (~1.12x)
          estFlight_s = (distToWall / horizSpeed) * (lowTurf ? 1.34f : 1.12f);
        }
        if (timeToKick_s + estFlight_s <= wallPeak_s) {
          freeKickWallActive = false;
          freeKickWallBlockUntil_ms = match->GetActualTime_ms() + 1500;
          for (unsigned int i = 0; i < freeKickWallPlayers.size(); i++) {
            freeKickWallPlayers.at(i)->TriggerFreeKickWallJump();
          }
          return;
        }
      }
    }
  }

  // Fallback after the strike: only jump on a direct shot, never on a pass.
  if (fkTaker && fkTaker->GetCurrentFunctionType() != e_FunctionType_Shot) {
    if (!match->IsInSetPiece()) freeKickWallActive = false;
    return;
  }

  Vector3 ballMovement = match->GetBall()->GetMovement().Get2D();
  float speed = ballMovement.GetLength();
  if (speed < freeKickWallJumpMinSpeed) return; // not kicked yet (or the ball has stopped)

  Vector3 ballPos = match->GetBall()->Predict(0).Get2D();
  Vector3 toWall = (freeKickWallCenter - ballPos).Get2D();
  float along = toWall.GetDotProduct(ballMovement.GetNormalized());
  if (along <= 0.0f) return; // ball not closing on the wall yet (curl may still turn it in)

  float timeToWall = along / speed;
  const float triggerWindow = 0.40f;
  if (timeToWall > triggerWindow) return;

  freeKickWallActive = false;
  freeKickWallBlockUntil_ms = match->GetActualTime_ms() + 1500;
  for (unsigned int i = 0; i < freeKickWallPlayers.size(); i++) {
    freeKickWallPlayers.at(i)->TriggerFreeKickWallJump();
  }
}

void TeamAIController::ApplyAttackingRun(Player *manualPlayer) {
  endApplyAttackingRun_ms = match->GetActualTime_ms() + 4000;//1500;

  attackingRunPlayer = manualPlayer ? manualPlayer : SelectAttackingRunPlayer(team);
}

void TeamAIController::ApplyTeamPressure() {
  endApplyTeamPressure_ms = match->GetActualTime_ms() + 500;

  Player *opp = match->GetTeam(abs(team->GetID() - 1))->GetBestPossessionPlayer();
  Vector3 opponentPos = opp->GetPosition() + opp->GetMovement() * 0.24f;

  teamPressurePlayer = AI_GetClosestPlayer(team, opponentPos + Vector3(team->GetSide() * 1.0f, 0, 0), true, team->GetGoalie());

  if (teamPressurePlayer) {
    // switch man marking
    int prevMarking = teamPressurePlayer->GetManMarkingID();
    teamPressurePlayer->SetManMarkingID(opp->GetID());

    //SetRedDebugPilon(teamPressurePlayer->GetPosition());
  }
}

void TeamAIController::ApplyKeeperRush() {
  // Refreshed every 10 ms tick from HumanController::Process() while held; short 60 ms tail keeps
  // rush continuous without overshooting ~2 m after the player releases Y / W.
  endApplyKeeperRush_ms = match->GetActualTime_ms() + 60;
}

void TeamAIController::CalculateSituation() {
  teamHasPossession = team->HasPossession();
  teamHasUniquePossession = team->HasUniquePossession();
  oppTeamHasPossession = match->GetTeam(abs(team->GetID() - 1))->HasPossession();
  oppTeamHasUniquePossession = match->GetTeam(abs(team->GetID() - 1))->HasUniquePossession();
  teamHasBestPossession = match->GetBestPossessionTeamID() == team->GetID();
  teamPossessionAmount = team->GetTeamPossessionAmount();
  fadingTeamPossessionAmount = team->GetFadingTeamPossessionAmount();
  timeNeededToGetToBall = team->GetTimeNeededToGetToBall_ms();
  oppTimeNeededToGetToBall = match->GetTeam(abs(team->GetID() - 1))->GetTimeNeededToGetToBall_ms();
}

void TeamAIController::UpdateTactics() {
  const TeamTactics &teamTactics = team->GetTeamData()->GetTactics();
  TeamTactics &teamTacticsWritable = team->GetTeamData()->GetTacticsWritable();

  const Properties &userTacticsModifiers = teamTactics.userProperties;

  int goals = match->GetMatchData()->GetGoalCount(team->GetID());
  int oppGoals = match->GetMatchData()->GetGoalCount(abs(team->GetID() - 1));

  liveTeamTactics = baseTeamTactics;

  // when trailing, we need goals. when leading, defend lead
  float goalFactor = clamp(0.5 + (oppGoals - goals) * 0.25f, 0.0f, 1.0f);
  // time still to play matters - get more desperate towards the end
  float timeFactor = 0.5f + 0.5f * clamp(match->GetMatchTime_ms() / 6300000.0f, 0.0f, 1.0f);
  //printf("timefactor: %f\n", timeFactor);

  float offenseBias = clamp(0.5f + (goalFactor - 0.5f) * (timeFactor * 1.0f), 0.0f, 1.0f);
  // todo: add skills/opp skills and difficulty as factors
  // todo: add off/def slider/tactics
  //if (team->GetHumanGamerCount() == 0) offenseBias = offenseBias * 0.8f + 0.2f; // let's assume human gamers want more offensive play
  //                                     offenseBias = offenseBias * 0.8f + 0.2f; // let's assume AI gamers want more defensive play

  float possessionFactor = match->GetMatchData()->GetPossessionFactor_60seconds();
  float recentPossessionBias = 1.0f - fabs(possessionFactor - team->GetID());
  // if (team->GetID() == 0) printf("team 0 recentPossessionBias: %f (possessionFactor: %f)\n", recentPossessionBias, possessionFactor);
  // if (team->GetID() == 1) printf("team 1 recentPossessionBias: %f (possessionFactor: %f)\n", recentPossessionBias, possessionFactor);

  offensivenessBias = offenseBias * 0.5f + recentPossessionBias * 0.5f;
  //if (team->GetID() == 0) printf("T1 offensivenessBias: %f\n", offensivenessBias);
  //if (team->GetID() == 1) printf("T2 offensivenessBias: %f\n", offensivenessBias);

  //autoBias = clamp(fabs(offenseBias - 0.5f) * 2.0f, 0.0f, 1.0f); // don't use too much autobias when things are calm (= offenseBias being around 0.5)

  const map_Properties *userMods = userTacticsModifiers.GetProperties();
  map_Properties::const_iterator iter = userMods->begin();
  while (iter != userMods->end()) {
    float multiplier = teamTacticsModMultipliers.GetReal(iter->first.c_str(), 0.0f);

    float userOffset = atof(iter->second.c_str());
    float offset = userOffset;

    // feed back to teamdata (todo: hasn't this system been effectively disabled? if so, delete it to avoid confusion)
    //teamTacticsWritable.liveProperties.Set(iter->first.c_str(), offset);

    offset = (offset - 0.5f) * 2.0f * multiplier;

    float baseValue = baseTeamTactics.GetReal(iter->first.c_str(), -1.0f);
    // printf("value: %s\n", iter->first.c_str());
    if (baseValue >= 0.0f) { // not all user mods from teamdata are used in this class (for example, individual settings like dribble stuff), ignore them
      liveTeamTactics.Set(iter->first.c_str(), clamp(baseValue + offset, 0.0f, 1.0f));
    }
    iter++;
  }

}

void TeamAIController::Reset() {
  taker = 0;

  setPieceType = e_SetPiece_None;

  freeKickWallPlayers.clear();
  freeKickWallCenter = Vector3(0);
  freeKickWallActive = false;
  freeKickWallBlockUntil_ms = 0;

  offsideTrapX = 0;

  endApplyAttackingRun_ms = 0;
  attackingRunPlayer = 0;
  endApplyTeamPressure_ms = 0;
  teamPressurePlayer = 0;
  endApplyKeeperRush_ms = 0;

  teamHasPossession = false;
  teamHasUniquePossession = false;
  oppTeamHasPossession = false;
  oppTeamHasUniquePossession = false;
  teamHasBestPossession = false;
  teamPossessionAmount = 1.0f;
  fadingTeamPossessionAmount = 1.0f;
  timeNeededToGetToBall = 100;
  oppTimeNeededToGetToBall = 100;
}
