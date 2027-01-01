// written by bastiaan konings schuiling 2008 - 2015
// this work is public domain. the code is undocumented, scruffy, untested, and should generally not be used for anything important.
// i do not offer support, so don't ask. to be used for inspiration :)

#include "referee.hpp"

#include "scene/objectfactory.hpp"
#include "managers/resourcemanagerpool.hpp"

#include "match.hpp"
#include "AIsupport/AIfunctions.hpp"

#include "../main.hpp"

namespace {
  // Push a player out of the free-kick lane. `apex` is the ball, `axis` points from the ball to the
  // goal and `perp` is its left normal. The lane is a corridor of half width `runupHalfWidth`
  // behind the ball (the taker's run-up side) that opens into the wall cone ahead: at distance d>0
  // the half width is max(minHalfWidth, coneSlope * d), where `coneSlope` is the wall's own
  // half-width per metre on that side (0 when there is no wall). Players inside are pushed
  // perpendicular to the axis, never radially, so they leave the kick line; `extraPush` adds a
  // further sideways offset (half the ball->wall distance). The cone is asymmetric: each side uses
  // the wall edge on that side (`coneSlopePos` for +perp, `coneSlopeNeg` for -perp). Returns the
  // untouched position when already outside.
  Vector3 PushOutOfFreeKickLane(const Vector3 &pos, const Vector3 &apex,
                                const Vector3 &axis, const Vector3 &perp,
                                float coneSlopePos, float coneSlopeNeg, float extraPush,
                                float runupHalfWidth, float minHalfWidth, float margin,
                                float runupBack, float laneForward) {
    Vector3 rel = pos - apex; rel.coords[2] = 0.0f;
    float d = rel.GetDotProduct(axis);
    if (d < -runupBack || d > laneForward) return pos;
    float s = rel.GetDotProduct(perp);
    float coneSlope = (s >= 0.0f) ? coneSlopePos : coneSlopeNeg;
    float halfWidth = minHalfWidth;
    if (d <= 0.0f) {
      halfWidth = runupHalfWidth;
    } else {
      float cone = coneSlope * d;
      if (cone > halfWidth) halfWidth = cone;
    }
    if (s <= -(halfWidth + margin) || s >= (halfWidth + margin)) return pos; // already outside
    float newS = (s >= 0.0f ? 1.0f : -1.0f) * (halfWidth + margin + extraPush);
    return apex + axis * d + perp * newS;
  }
}

Referee::Referee(Match *match) : match(match) {
  buffer.desiredSetPiece = e_SetPiece_KickOff;
  buffer.teamID = 0;
  buffer.stopTime = 0;
  buffer.prepareTime = 0;
  buffer.startTime = buffer.prepareTime + 2000;
  buffer.restartPos = Vector3(0);
  buffer.taker = 0;
  shootoutForcedTaker = 0;
  buffer.endPhase = true;
  buffer.active = true;

  foul.foulPlayer = 0;
  foul.foulType = 0;
  foul.advantage = false;
  foul.foulTime = 0;
  foul.hasBeenProcessed = true;

  afterSetPieceRelaxTime_ms = 0;


  // whistle

  blunted::IntrusivePtr < Resource<SoundBuffer> > soundBufferRes = ResourceManagerPool::GetInstance().GetManager<SoundBuffer>(e_ResourceType_SoundBuffer)->Fetch("media/sounds/whistle2.wav", true, true);
  whistle[1] = blunted::static_pointer_cast<Sound>(ObjectFactory::GetInstance().CreateObject("whistle1", e_ObjectType_Sound));
  GetScene3D()->CreateSystemObjects(whistle[1]);
  whistle[1]->SetSoundBuffer(soundBufferRes);
  //whistle[1]->SetGain(0.3 * GetConfiguration()->GetReal("audio_volume", 0.5));
  whistle[1]->SetLoop(false);
  GetScene3D()->AddObject(whistle[1]);

  soundBufferRes = ResourceManagerPool::GetInstance().GetManager<SoundBuffer>(e_ResourceType_SoundBuffer)->Fetch("media/sounds/whistle3.wav", true, true);
  whistle[3] = blunted::static_pointer_cast<Sound>(ObjectFactory::GetInstance().CreateObject("whistle3", e_ObjectType_Sound));
  GetScene3D()->CreateSystemObjects(whistle[3]);
  whistle[3]->SetSoundBuffer(soundBufferRes);
  //whistle[3]->SetGain(0.3 * GetConfiguration()->GetReal("audio_volume", 0.5));
  whistle[3]->SetLoop(false);
  GetScene3D()->AddObject(whistle[3]);

  // for usage in destructor
  scene3D = GetScene3D();
}

Referee::~Referee() {
  if (Verbose()) printf("exiting referee.. ");

  scene3D->DeleteObject(whistle[1]);
  scene3D->DeleteObject(whistle[3]);
  whistle[1].reset();
  whistle[3].reset();

  if (Verbose()) printf("done\n");
}

void Referee::Process() {
  //printf("%i", match->GetMatchState());

  // Penalty shootout: the series owns the sequence (which kick is set up, the outcome and what comes
  // after it). The normal league rules below (out-of-bounds restarts, goal kickoffs, phase ends) are
  // skipped while it runs, but the set-piece buffer timing still drives every kick.
  const bool shootout = match && match->IsShootoutActive();
  if (shootout) match->ProcessShootout();

  if (!shootout && match->IsInPlay() && !match->IsInSetPiece()) {

    Vector3 ballPos = match->GetBall()->Predict(0);


    // some phase is over :[

    if (((match->GetMatchPhase() == e_MatchPhase_1stHalf && match->GetMatchTime_ms() > 2700000) ||
         (match->GetMatchPhase() == e_MatchPhase_2ndHalf && match->GetMatchTime_ms() > 5400000) ||
         (match->GetMatchPhase() == e_MatchPhase_1stExtraTime && match->GetMatchTime_ms() > 6300000) ||
         (match->GetMatchPhase() == e_MatchPhase_2ndExtraTime && match->GetMatchTime_ms() > 7200000)) &&
        ballPos.coords[0] < 10 && ballPos.coords[0] > -10) {

      foul.advantage = false;
      if (!CheckFoul()) {

        match->StopPlay();
        whistle[3]->SetGain(0.3 * GetConfiguration()->GetReal("audio_volume", 0.5));
        whistle[3]->Poke(e_SystemType_Audio);

        buffer.desiredSetPiece = e_SetPiece_KickOff;
        buffer.stopTime = match->GetActualTime_ms();
        buffer.prepareTime = match->GetActualTime_ms() + 3000;
        buffer.startTime = buffer.prepareTime + 2000;
        buffer.restartPos = Vector3(0);
        buffer.active = true;
        buffer.endPhase = true;
        if (match->GetMatchPhase() == e_MatchPhase_1stHalf || match->GetMatchPhase() == e_MatchPhase_1stExtraTime) {
          buffer.teamID = 1;
        } else {
          buffer.teamID = 0;
        }

        e_MatchPhase nextPhase;
        if (match->GetMatchPhase() == e_MatchPhase_1stHalf) nextPhase = e_MatchPhase_2ndHalf;
        if (match->GetMatchPhase() == e_MatchPhase_2ndHalf) nextPhase = e_MatchPhase_1stExtraTime;
        if (match->GetMatchPhase() == e_MatchPhase_1stExtraTime) nextPhase = e_MatchPhase_2ndExtraTime;
        if (match->GetMatchPhase() == e_MatchPhase_2ndExtraTime) nextPhase = e_MatchPhase_Penalties;
        match->SetMatchPhase(nextPhase);
      }
    }


    // goal kick / corner

    if (fabs(ballPos.coords[0]) > pitchHalfW + lineHalfW + 0.11) {

      foul.advantage = false;
      bool isFoul = false;
      if (!match->IsGoalScored()) isFoul = CheckFoul(); else foul.foulType = 0;
      if (isFoul == false) {

        match->StopPlay();

        // corner, goal kick or kick off?
        signed int lastSide = -1;
        Team *lastTouchTeam = match->GetLastTouchTeam();
        if (lastTouchTeam == 0) lastTouchTeam = match->GetTeam(0);
        lastSide = lastTouchTeam->GetSide();

        if (match->IsGoalScored()) {
          buffer.desiredSetPiece = e_SetPiece_KickOff;
          buffer.stopTime = match->GetActualTime_ms();
          buffer.prepareTime = match->GetActualTime_ms() + 6000;
          buffer.startTime = buffer.prepareTime + 2000;
          buffer.restartPos = Vector3(0, 0, 0);
          buffer.teamID = abs(match->GetLastGoalTeamID() - 1);

        } else if ((ballPos.coords[0] > 0 && lastSide > 0) || (ballPos.coords[0] < 0 && lastSide < 0)) {
          buffer.desiredSetPiece = e_SetPiece_Corner;
          buffer.stopTime = match->GetActualTime_ms();
          buffer.prepareTime = match->GetActualTime_ms() + 2000;
          buffer.startTime = buffer.prepareTime + 2000;
          float y = ballPos.coords[1];
          if (y > 0) y = pitchHalfH; else
                     y = -pitchHalfH;
          buffer.restartPos = Vector3(pitchHalfW * lastSide, y, 0);
          buffer.teamID = abs(lastTouchTeam->GetID() - 1);

        } else {
          buffer.desiredSetPiece = e_SetPiece_GoalKick;
          buffer.stopTime = match->GetActualTime_ms();
          buffer.prepareTime = match->GetActualTime_ms() + 2000;
          buffer.startTime = buffer.prepareTime + 2000;
          buffer.restartPos = Vector3(pitchHalfW * 0.92 * -lastSide, 0, 0);
          buffer.teamID = abs(lastTouchTeam->GetID() - 1);
        }

        buffer.active = true;
      }
    }


    // over sideline

    if (afterSetPieceRelaxTime_ms == 0) {
      if (fabs(ballPos.coords[1]) > pitchHalfH + lineHalfW + 0.11) {
        foul.advantage = false;
        if (!CheckFoul()) {
          match->StopPlay();
          Team *lastTouchTeam = match->GetLastTouchTeam();
          if (lastTouchTeam == 0) lastTouchTeam = match->GetTeam(0);
          buffer.teamID = abs(lastTouchTeam->GetID() - 1);
          buffer.desiredSetPiece = e_SetPiece_ThrowIn;
          buffer.stopTime = match->GetActualTime_ms();
          buffer.prepareTime = match->GetActualTime_ms() + 2000;
          buffer.startTime = buffer.prepareTime + 2000;
          buffer.restartPos.coords[0] = clamp(ballPos.coords[0], -pitchHalfW + 0.6f, pitchHalfW - 0.6f);
          if (ballPos.coords[1] >  0) buffer.restartPos.coords[1] = pitchHalfH;
          if (ballPos.coords[1] <= 0) buffer.restartPos.coords[1] = -pitchHalfH;
          buffer.restartPos.coords[2] = 0;
          buffer.active = true;
        }
      }
    }

    CheckFoul();

  } else { // not in play, maybe something needs to happen?

    if (!match->IsInPlay() && !match->IsInSetPiece() && buffer.active == true) {

      if (buffer.stopTime + 300 == match->GetActualTime_ms() && buffer.endPhase == false && buffer.desiredSetPiece != e_SetPiece_KickOff) {
        whistle[1]->SetGain(0.3 * GetConfiguration()->GetReal("audio_volume", 0.5));
        whistle[1]->Poke(e_SystemType_Audio);
      }

      if (buffer.prepareTime == match->GetActualTime_ms()) {

        if (buffer.endPhase == true) {
          if (match->GetMatchPhase() == e_MatchPhase_PreMatch) {
            match->SetMatchPhase(e_MatchPhase_1stHalf);
          } else {
            // game over conditions
            const MatchRules &rules = match->GetMatchRules();
            if (rules.strictRules) {
              if (match->GetMatchPhase() == e_MatchPhase_1stExtraTime) {
                match->RecordScoreAt90();
                if (rules.allowDraw || !match->IsTieLevel(false)) {
                  match->SetEndedInRegularTime(true);
                  match->GameOver();
                  return;
                }
                if (rules.tiebreakMethod == 2) {
                  match->SetMatchPhase(e_MatchPhase_Penalties);
                  match->SetShootoutOrderPending(true);
                  match->Pause(true);
                  return;
                }
              }
              if (match->GetMatchPhase() == e_MatchPhase_Penalties) {
                if (!match->IsShootoutActive() && match->IsTieLevel(true)) {
                  if (!match->IsShootoutOrderPending()) {
                    match->SetShootoutOrderPending(true);
                    match->Pause(true);
                    return;
                  }
                  match->StartShootout(true);
                  return;
                }
                match->GameOver();
                return;
              }
            } else {
              if (match->GetMatchPhase() == e_MatchPhase_1stExtraTime) {
                if (match->GetScore(0) != match->GetScore(1)) {
                  match->GameOver();
                  return;
                }
              }
              if (match->GetMatchPhase() == e_MatchPhase_Penalties) {
                // A draw after extra time goes to the shootout series instead of ending the match.
                // A decisive result (or an already running series) keeps the original game-over.
                if (!match->IsShootoutActive() && match->GetScore(0) == match->GetScore(1)) {
                  if (!match->IsShootoutOrderPending()) {
                    // Park the series once so the shell can show the host/P1 order
                    // screen; the confirm path clears this flag and starts it.
                    match->SetShootoutOrderPending(true);
                    match->Pause(true);
                    return;
                  }
                  match->StartShootout(true);
                  return;
                }
                match->GameOver();
                return;
              }
            }
            match->sig_OnMatchPhaseChange(match);
          }
          buffer.endPhase = false;
        }

        PrepareSetPiece(buffer.desiredSetPiece);
      }

      if (buffer.startTime == match->GetActualTime_ms()) {
        // Record extra time as actually played for ALL matches (Quick Match and career)
        // when the 1st extra time kickoff starts, so Penalties clocks stay accurate.
        if (match->GetMatchPhase() == e_MatchPhase_1stExtraTime) {
          match->MarkExtraTimePlayed();
        }
        // Pending substitutions take effect as play resumes: the new players
        // come on at the restart, then set-piece positions are recomputed for
        // the updated XI (including a possibly new taker).
        if (match->ApplyPendingSubstitutions() > 0) PrepareSetPiece(buffer.desiredSetPiece);

        // blow whistle and wait for set piece taker to touch the ball
        whistle[1]->SetGain(0.3 * GetConfiguration()->GetReal("audio_volume", 0.5));
        whistle[1]->Poke(e_SystemType_Audio);
        match->StartPlay();
        match->StartSetPiece(buffer.desiredSetPiece);
      }
    }
  }

  if (match->IsInSetPiece()) {
    // check if set piece has been taken
    if (buffer.taker->TouchAnim() && !buffer.taker->TouchPending()) {
      buffer.active = false;
      match->StopSetPiece();
      match->GetTeam(0)->GetController()->PrepareSetPiece(e_SetPiece_None);
      match->GetTeam(1)->GetController()->PrepareSetPiece(e_SetPiece_None);
      afterSetPieceRelaxTime_ms = 400;
      foul.foulPlayer = 0;
      foul.foulType = 0;

      if (match->GetMatchPhase() == e_MatchPhase_PreMatch) {
        match->SetMatchPhase(e_MatchPhase_1stHalf);
      }
    }
  }

  if (afterSetPieceRelaxTime_ms > 0) afterSetPieceRelaxTime_ms -= 10;
}

void Referee::PrepareSetPiece(e_SetPiece setPiece) {
  // position players for set piece situation

  match->ResetSituation(buffer.restartPos);

  // The shootout queues its takers; in Arena 1v1 sandbox we also force the single human striker
  // as the set-piece taker and keep all 21 other players (including the legacy C++ GK) parked off-pitch.
  Player *forcedTaker = shootoutForcedTaker;
  if (!forcedTaker && match->IsSoloArenaMode()) {
    forcedTaker = match->GetSoloArenaForcedTaker();
  }
  match->GetTeam(0)->GetController()->PrepareSetPiece(
      setPiece, buffer.teamID, buffer.teamID == 0 ? forcedTaker : 0);
  match->GetTeam(1)->GetController()->PrepareSetPiece(
      setPiece, buffer.teamID, buffer.teamID == 1 ? forcedTaker : 0);

  buffer.taker = match->GetTeam(buffer.teamID)->GetController()->GetPieceTaker();

  if (setPiece == e_SetPiece_FreeKick) ClearFreeKickLane();
  if (match->IsSoloArenaMode() && buffer.taker) {
    match->GetTeam(buffer.teamID)->SelectPlayer(buffer.taker);
    match->DebugParkAllExceptHuman(true, buffer.taker->GetID());
  }
  // Re-sync KeeperV2 controllers AFTER taker selection and free-kick wall setup so takers
  // stay under Humanoid (no defensive stance on GoalKick) and defenders take exact positions.
  match->ResetKeeperV2Controllers();
}

void Referee::ClearFreeKickLane() {
  if (buffer.desiredSetPiece != e_SetPiece_FreeKick || !buffer.taker) return;

  // Clear the run-up and the shot corridor from the ball through both wall extremes and on to the
  // goalposts. This is rerun after a taker change because that recomputes the taking team's layout.
  Vector3 apex = match->GetBall()->Predict(0).Get2D();
  Team *takerTeam = match->GetTeam(buffer.teamID);
  Vector3 goalCenter(-takerTeam->GetSide() * pitchHalfW, 0, 0);
  Vector3 axis = goalCenter - apex;
  axis.coords[2] = 0.0f;
  if (axis.GetLength() < 0.01f) return;
  axis.Normalize();
  Vector3 perp(-axis.coords[1], axis.coords[0], 0.0f);

  Team *defendingTeam = match->GetTeam(abs(buffer.teamID - 1));
  const std::vector<Player*> &wall = defendingTeam->GetController()->GetFreeKickWallPlayers();
  float slopePos = 0.0f;
  float slopeNeg = 0.0f;
  float wallDist = 0.0f;
  if (wall.size() >= 2) {
    Vector3 a = wall.front()->GetPosition() - apex; a.coords[2] = 0.0f;
    Vector3 b = wall.back()->GetPosition() - apex; b.coords[2] = 0.0f;
    float dist = (a.GetDotProduct(axis) + b.GetDotProduct(axis)) * 0.5f;
    if (dist < 0.01f) dist = 0.01f;
    Vector3 extremes[2] = { a, b };
    for (int e = 0; e < 2; e++) {
      float s = extremes[e].GetDotProduct(perp);
      float slope = fabs(s) / dist;
      if (s >= 0.0f) { if (slope > slopePos) slopePos = slope; }
                else { if (slope > slopeNeg) slopeNeg = slope; }
    }
    wallDist = dist;
  }

  // The wall cone alone does not protect a shot aimed outside a wall extreme. Extend each side
  // through its goalpost while retaining the wider wall-derived slope when it is larger.
  Vector3 goalPosts[2] = { goalCenter + Vector3(0, -goalHalfWidth, 0),
                           goalCenter + Vector3(0, goalHalfWidth, 0) };
  for (int i = 0; i < 2; i++) {
    Vector3 rel = goalPosts[i] - apex;
    rel.coords[2] = 0.0f;
    float d = rel.GetDotProduct(axis);
    if (d <= 0.01f) continue;
    float s = rel.GetDotProduct(perp);
    float slope = fabs(s) / d;
    if (s >= 0.0f) { if (slope > slopePos) slopePos = slope; }
              else { if (slope > slopeNeg) slopeNeg = slope; }
  }

  // On crossing free kicks (wide flanks or deep > 32 m), only clear the taker's run-up and
  // immediate launch corridor (~11 m ahead) so attackers & defenders stay packed inside the
  // penalty box waiting for the cross instead of being swept out of the box.
  const float distToGoal = (goalCenter - apex).GetLength();
  const bool isCrossFk = (distToGoal > 32.0f) || (fabs(apex.coords[1]) > 16.0f);
  const float laneForward = isCrossFk ? 11.0f : _default_FreeKick_LaneForward;
  float extraPush = isCrossFk ? 0.0f : (_default_FreeKick_LanePushFactor * wallDist);
  for (int t = 0; t < 2; t++) {
    std::vector<Player*> players;
    match->GetTeam(t)->GetActivePlayers(players);
    for (unsigned int i = 0; i < players.size(); i++) {
      Player *p = players.at(i);
      if (p == buffer.taker) continue;
      if (p->GetFormationEntry().role == e_PlayerRole_GK) continue;
      bool isWall = false;
      for (unsigned int w = 0; w < wall.size(); w++) { if (wall.at(w) == p) { isWall = true; break; } }
      if (isWall) continue;

      Vector3 pushed = PushOutOfFreeKickLane(p->GetPosition(), apex, axis, perp, slopePos, slopeNeg, extraPush,
                                             _default_FreeKick_LaneRunupHalfWidth,
                                             _default_FreeKick_LaneMinHalfWidth,
                                             _default_FreeKick_LaneMargin,
                                             _default_FreeKick_LaneRunupBack,
                                             laneForward);
      if ((pushed - p->GetPosition()).GetLength() > 0.001f) p->ResetPosition(pushed, apex);
    }
  }
}

void Referee::DebugForceSetPiece(e_SetPiece setPiece, int teamID, const Vector3 &restartPos,
                                 unsigned long prepareDelay_ms, unsigned long whistleDelay_ms,
                                 bool allowInShootout) {
  // Debug activation for manual testing (spec §11): force a set piece for the given team so it can
  // be tested without earning a foul. Uses the normal set-piece timing: stop play now, position the
  // teams at prepareTime and blow the whistle at startTime. This matches a real set piece (players
  // settle before the ball goes live, the taker is handed to the human by the normal flow), instead
  // of the old immediate drop-in that made players look like they slid on. Caller must ensure a
  // clean play state.
  if (match->IsShootoutActive() && !allowInShootout) return;
  if (match->IsInSetPiece()) return;
  // The shootout starts each kick from stopped play; everything else needs live football.
  if (!match->IsInPlay() && !match->IsShootoutActive()) return;
  if (setPiece == e_SetPiece_None) return;

  buffer.desiredSetPiece = setPiece;
  buffer.teamID = teamID;
  buffer.stopTime = match->GetActualTime_ms();
  buffer.prepareTime = buffer.stopTime + prepareDelay_ms;
  buffer.startTime = buffer.prepareTime + whistleDelay_ms;
  buffer.restartPos = restartPos;
  buffer.active = true;
  buffer.endPhase = false;

  match->StopPlay();
}

void Referee::StartImmediateArenaSetPiece(e_SetPiece setPiece, int teamID, const Vector3 &restartPos) {
  if (!match || !match->IsSoloArenaMode() || setPiece == e_SetPiece_None) return;

  buffer.desiredSetPiece = setPiece;
  buffer.teamID = teamID;
  buffer.stopTime = match->GetActualTime_ms();
  buffer.prepareTime = buffer.stopTime;
  buffer.startTime = buffer.stopTime;
  buffer.restartPos = restartPos;
  buffer.active = true;
  buffer.endPhase = false;

  match->StopSetPiece();
  match->StopPlay();
  PrepareSetPiece(setPiece);
  match->StartPlay();
  match->StartSetPiece(setPiece);
}

void Referee::AlterSetPiecePrepareTime(unsigned long newTime_ms) {
  if (buffer.active) {
    buffer.prepareTime = newTime_ms;
    buffer.startTime = buffer.prepareTime + 2000;
  }
}

void Referee::BallTouched() {

  // check for offside player receiving the ball

  int lastTouchTeamID = match->GetLastTouchTeamID();
  if (lastTouchTeamID == -1) return; // shouldn't happen really ;)
  if (match->IsInPlay() && !match->IsInSetPiece() && buffer.active == false && match->GetTeam(abs(lastTouchTeamID - 1))->GetActivePlayerCount() > 1) { // disable if only 1 player: that's debug mode with only keeper
    std::map<Player*, Vector3>::iterator playerIter = offsidePlayers.begin();
    while (playerIter != offsidePlayers.end()) {
      if (match->GetTeam(lastTouchTeamID)->GetLastTouchPlayer() == playerIter->first) {
        foul.advantage = false;
        if (!CheckFoul()) {
          // uooooga uooooga offside!
          match->StopPlay();
          buffer.desiredSetPiece = e_SetPiece_FreeKick;
          buffer.stopTime = match->GetActualTime_ms();
          buffer.prepareTime = match->GetActualTime_ms() + 2000;
          buffer.startTime = buffer.prepareTime + 2000;
          buffer.restartPos = playerIter->second;
          buffer.teamID = abs(lastTouchTeamID - 1);
          buffer.active = true;
          match->SpamMessage("offside!");
          break;
        } else break;
      }
      playerIter++;
    }
  }

  offsidePlayers.clear();

  if (match->IsInPlay() &&
      (buffer.active == false ||
       (buffer.active == true && buffer.desiredSetPiece != e_SetPiece_ThrowIn))) {
    // check for offside players at moment of touch
    float offside = AI_GetOffsideLine(match, match->GetMentalImage(0), abs(lastTouchTeamID - 1));
    std::vector<Player*> players;
    Team *team = match->GetTeam(lastTouchTeamID);
    match->GetTeam(lastTouchTeamID)->GetActivePlayers(players);
    for (unsigned int i = 0; i < players.size(); i++) {
      if (players.at(i) != team->GetLastTouchPlayer()) {
        if (players.at(i)->GetPosition().coords[0] * team->GetSide() < offside * team->GetSide() - 0.20/*relax*/) {
          offsidePlayers.insert(std::pair<Player*, Vector3>(players.at(i), players.at(i)->GetPosition()));
        }
      }
    }
  }

}

void Referee::TripNotice(Player *tripee, Player *tripper, int tackleType) {

  if (buffer.active) return;

  if (tackleType == 2) { // standing tackle
    if (tripee->GetTeam()->GetFadingTeamPossessionAmount() > 1.1 &&
        (tripper->GetCurrentFunctionType() == e_FunctionType_Interfere || tripper->GetCurrentFunctionType() == e_FunctionType_Sliding) &&
        (tripee->GetPosition() - match->GetBall()->Predict(0).Get2D()).GetLength() < 2.0 &&
        tripper->GetTeam()->GetID() != tripee->GetTeam()->GetID()) {
      // uooooga uooooga foul!
      foul.foulType = 1;
      foul.advantage = true;
      foul.foulPlayer = tripper;
      foul.foulVictim = tripee;
      foul.foulTime = match->GetActualTime_ms();
      foul.foulPosition = tripee->GetPosition();
      foul.hasBeenProcessed = false;
      if (!IsReleaseVersion()) match->SpamMessage("advantage", 2000);
    }

  } else if (tackleType == 3 && (tripper != foul.foulPlayer || foul.foulType == 0)) { // sliding tackle

    if (match->GetActualTime_ms() - tripper->GetLastTouchTime_ms() > 600 &&
        tripper->GetCurrentFunctionType() == e_FunctionType_Sliding &&
        tripper->GetTeam()->GetID() != tripee->GetTeam()->GetID() && (match->GetBall()->Predict(0) - tripee->GetPosition()).GetLength() < 8.0) {
      float severity = 1.0;
      if (tripper->TouchAnim()) {
        severity = std::pow(clamp(fabs(tripper->GetTouchFrame() -
                                       tripper->GetCurrentFrame()) /
                                      tripper->GetTouchFrame(),
                                  0.0, 1.0),
                            0.7) *
                   0.5;
        severity += NormalizedClamp((match->GetBall()->Predict(0) - tripper->GetTouchPos()).GetLength(), 0.0, 2.0) * 0.5;
      }
      // from behind?
      severity += (tripee->GetPosition() - tripper->GetPosition()).GetNormalized(0).GetDotProduct(tripee->GetDirectionVec()) * 0.5 + 0.5;

      if (severity > 1.0) {
        // uooooga uooooga foul!
        //printf("sliding! %lu ms ago\n", match->GetActualTime_ms() - tripper->GetLastTouchTime_ms());
        foul.foulType = 1;
        foul.advantage = true;
        foul.foulPlayer = tripper;
        foul.foulVictim = tripee;
        foul.foulTime = match->GetActualTime_ms();
        foul.foulPosition = tripee->GetPosition();
        foul.hasBeenProcessed = false;
        if (severity > 1.4) foul.foulType = 2;
        if (severity > 2.0) {
          foul.foulType = 3;
          foul.advantage = false;
        } else {
          if (!IsReleaseVersion()) match->SpamMessage("advantage", 3000);
        }
      }
    }

  }
}

bool Referee::CheckFoul() {

  bool penalty = false;
  if (foul.foulType != 0) {
    if (fabs(foul.foulPosition.coords[1]) < 20.15 - lineHalfW && foul.foulPosition.coords[0] * -foul.foulVictim->GetTeam()->GetSide() > pitchHalfW - 16.5 + lineHalfW) penalty = true;
  }

  if (foul.advantage) {
    if (penalty) {
      foul.advantage = false;
    } else {
      if (match->GetActualTime_ms() - 600 > foul.foulTime) {
        if (match->GetActualTime_ms() - 3000 > foul.foulTime) {
          // cancel foul, advantage took long enough
          // todo: yellow cards need to be remembered though ;)
          foul.foulPlayer = 0;
          foul.foulType = 0;
        } else {
          // calculate if there's advantage still
          if (foul.foulVictim->GetTeam()->GetFadingTeamPossessionAmount() < 1.0) {
            foul.advantage = false;
          }
        }
      }
    }
  }

  if (foul.foulType != 0 && foul.advantage == false && !foul.hasBeenProcessed) {

    match->StopPlay();
    if (!penalty) {
      buffer.desiredSetPiece = e_SetPiece_FreeKick;
      buffer.stopTime = match->GetActualTime_ms();
      buffer.prepareTime = match->GetActualTime_ms() + 2000;
      if (foul.foulType >= 2) buffer.prepareTime += 10000;
      buffer.startTime = buffer.prepareTime + 2000;
      buffer.restartPos = foul.foulPosition;
    } else {
      buffer.desiredSetPiece = e_SetPiece_Penalty;
      buffer.stopTime = match->GetActualTime_ms();
      buffer.prepareTime = match->GetActualTime_ms() + 2000;
      if (foul.foulType >= 2) buffer.prepareTime += 10000;
      buffer.startTime = buffer.prepareTime + 2000;
      buffer.restartPos = Vector3((pitchHalfW - 11.0) * foul.foulPlayer->GetTeam()->GetSide(), 0, 0);
    }
    buffer.teamID = foul.foulVictim->GetTeam()->GetID();
    buffer.active = true;
    std::string spamMessage = "foul!";
    if (foul.foulType == 2) {
      spamMessage.append(" yellow card");
      foul.foulPlayer->GiveYellowCard(match->GetActualTime_ms() + 6000); // need to find out proper moment
    }
    if (foul.foulType == 3) {
      spamMessage.append(" red card!!!");
      foul.foulPlayer->GiveRedCard(match->GetActualTime_ms() + 6000); // need to find out proper moment
    }
    match->SpamMessage(spamMessage);

    foul.hasBeenProcessed = true;

    return true;
  }

  return false;
}
