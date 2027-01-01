#include "matchsnapshot.hpp"

#include <cmath>
#include <map>

#include "onthepitch/match.hpp"
#include "onthepitch/ball.hpp"
#include "onthepitch/humangamer.hpp"
#include "onthepitch/player/player.hpp"
#include "onthepitch/player/playerbase.hpp"
#include "onthepitch/player/controller/humancontroller.hpp"
#include "onthepitch/player/keeper_v2/keeper_v2_controller.hpp"
#include "onthepitch/setpiece/setpiecepresentation.hpp"

#include "utils/animation.hpp"

void CapturePlayerPose(PlayerBase *player, int team, int slot, int ownerId, const std::map<Animation*, int> &animIDs, SnapshotPlayer &out) {
  const AnimApplyBuffer &applyBuffer = player->GetAnimApplyBuffer();

  out.team = team;
  out.slot = slot;
  out.ownerId = ownerId;
  std::map<Animation*, int>::const_iterator iter = animIDs.find(applyBuffer.anim);
  out.animID = (iter != animIDs.end()) ? iter->second : -1;
  out.frameNum = applyBuffer.frameNum;
  out.noPos = applyBuffer.noPos;
  out.smooth = applyBuffer.smooth;
  out.smoothFactor = applyBuffer.smoothFactor;
  out.position = applyBuffer.position;
  out.orientation = applyBuffer.orientation;
  out.fatigue = player->GetFatigueFactorInv();
  out.bodyPitch = player->GetDirectBodyPitch();
}

Snapshot CaptureSnapshot(Match *match) {
  Snapshot snapshot;

  snapshot.matchTime_ms = match->GetMatchTime_ms();
  snapshot.actualTime_ms = match->GetActualTime_ms();
  snapshot.score[0] = match->GetMatchData()->GetGoalCount(0);
  snapshot.score[1] = match->GetMatchData()->GetGoalCount(1);
  snapshot.matchPhase = (int)match->GetMatchPhase();
  snapshot.inPlay = match->IsInPlay();
  snapshot.setPieceType = (int)match->GetSetPieceType();
  snapshot.setPieceTakerTeam = -1;
  snapshot.setPieceTakerSlot = -1;
  snapshot.setPieceLowShot = match->GetSetPiecePresentation() ? match->GetSetPiecePresentation()->IsSetPieceLowShot() : false;
  snapshot.setPieceCurl = match->GetSetPiecePresentation() ? match->GetSetPiecePresentation()->GetSetPieceCurl() : 0.0f;
  if (match->IsInSetPiece()) {
    const RefereeBuffer &refBuffer = match->GetRefereeBuffer();
    if (refBuffer.taker && refBuffer.teamID >= 0 && refBuffer.teamID <= 1) {
      int slot = match->GetTeam(refBuffer.teamID)->GetPlayerSlot(refBuffer.taker->GetID());
      if (slot >= 0) {
        snapshot.setPieceTakerTeam = refBuffer.teamID;
        snapshot.setPieceTakerSlot = slot;
      }
    }
  }
  snapshot.pause = match->GetPause();
  snapshot.bestPossessionTeamID = match->GetBestPossessionTeamID();
  snapshot.goalScored = match->IsGoalScored();
  snapshot.goalScoredTimer = match->GetGoalScoredTimer();
  snapshot.message = match->GetSpamMessage();
  snapshot.messageTime_ms = match->GetSpamMessageTime_ms();
  snapshot.messageCounter = match->GetSpamMessageCounter();

  snapshot.refereeCardType = 0;
  snapshot.refereeCardMirror = false;
  if (!match->IsRemotePresentation() && match->GetOfficials()) {
    match->GetOfficials()->GetCurrentCardState(snapshot.refereeCardType, snapshot.refereeCardMirror);
  }
  // The client never runs the referee; relay its prepare window so the HUD can
  // open the pre-kickoff board before the whistle.
  const RefereeBuffer &refereeBuffer = match->GetRefereeBuffer();
  snapshot.refereeActive = refereeBuffer.active;
  snapshot.refereeSetPiece = (int)refereeBuffer.desiredSetPiece;
  snapshot.refereeTeam = refereeBuffer.teamID;
  snapshot.refereePrepareTime_ms = refereeBuffer.prepareTime;
  snapshot.gameOver = match->IsGameOver();

  // Penalty shootout: the host owns the series, the client replays it from here.
  // Only the taken kicks ride the wire (the HUD grows its circle rows from that),
  // because the snapshot has to stay inside one UDP datagram.
  snapshot.shootoutActive = match->IsShootoutActive();
  snapshot.shootoutPhase = match->GetShootoutPhase();
  snapshot.shootoutAttackSide = match->GetShootoutGoalX() > 0.0f ? -1 : 1;
  snapshot.shootoutTeamSide[0] = match->GetShootoutSideForTeam(0);
  snapshot.shootoutTeamSide[1] = match->GetShootoutSideForTeam(1);
  snapshot.shootoutTakerTeam = match->GetShootoutTakerTeam();
  snapshot.shootoutScore[0] = match->GetShootoutScore(0);
  snapshot.shootoutScore[1] = match->GetShootoutScore(1);
  snapshot.shootoutLastOutcome = match->GetShootoutLastOutcome();
  snapshot.shootoutOutcomeCounter = match->GetShootoutOutcomeCounter();
  snapshot.shootoutLastOutcomeKickerID = match->GetShootoutLastOutcomeKickerID();
  snapshot.shootoutLastDecisive = match->IsShootoutDecisive();
  snapshot.shootoutWinner = match->GetShootoutWinner();
  snapshot.shootoutOrderPending = match->IsShootoutOrderPending();
  for (int t = 0; t < 2; t++) {
    snapshot.shootoutOrderPrepared[t] = match->IsShootoutOrderPrepared(t);
  }
  for (int t = 0; t < 2; t++) {
    int kickCount = match->GetShootoutKickCount(t);
    for (int i = 0; i < kickCount; i++) {
      snapshot.shootoutKickResults[t].push_back(match->GetShootoutKickResult(t, i));
    }
  }
  snapshot.substitutionCounter = match->GetSubstitutionNoticeCounter();
  const std::vector<SubstitutionNotice> &notices = match->GetSubstitutionNotices();
  for (unsigned int i = 0; i < notices.size(); i++) {
    SnapshotSubstitution sub;
    sub.team = notices.at(i).teamID;
    sub.outSlot = notices.at(i).outSlot;
    sub.inSlot = notices.at(i).inSlot;
    snapshot.substitutions.push_back(sub);
  }

  const std::vector<Substitution> &pending = match->GetPendingSubstitutions();
  for (unsigned int i = 0; i < pending.size(); i++) {
    SnapshotSubstitution sub;
    sub.team = pending.at(i).teamID;
    sub.outSlot = pending.at(i).outSlot;
    sub.inSlot = pending.at(i).inSlot;
    snapshot.pendingSubstitutions.push_back(sub);
  }

  for (int t = 0; t < 2; t++) {
    for (int r = 0; r < e_TeamRole_SIZE; r++) {
      snapshot.roles[t][r] = match->GetMatchData()->GetRolePlayer(t, (e_TeamRole)r);
    }
  }

  // Red cards by database id (the host's snapshot); the client rebuilds its
  // scoreboard and kickoff banner from this list.
  for (int team = 0; team < 2; team++) {
    std::vector<Player*> all;
    match->GetAllTeamPlayers(team, all);
    for (unsigned int i = 0; i < all.size(); i++) {
      if (all.at(i)->GetCards() < 2) continue;
      SnapshotRedCard card;
      card.team = team;
      card.databaseId = all.at(i)->GetPlayerData()->GetDatabaseID();
      snapshot.redCards.push_back(card);
    }
  }

  // Open-play charge per team (v28): the host ticks the human controllers, the
  // thin client does not; its HUD reads this from the snapshot.
  for (int team = 0; team < 2; team++) {
    std::vector<Player*> all;
    match->GetAllTeamPlayers(team, all);
    for (unsigned int i = 0; i < all.size(); i++) {
      if (!all.at(i)->IsActive()) continue;
      HumanGamer *gamer = match->GetTeam(team)->GetHumanGamerControllingPlayer(all.at(i));
      HumanController *controller = gamer ? gamer->GetHumanController() : 0;
      if (!controller) continue;
      const float ratio = controller->GetChargeRatio();
      if (ratio > snapshot.chargeRatio[team]) {
        snapshot.chargeRatio[team] = ratio;
        snapshot.chargeSlot[team] = (int)i;
      }
    }
    if (match->IsCppKeeperV2Active()) {
      const keeper_v2::KeeperV2Controller *kv2 = match->GetKeeperV2Controller(team);
      Player *gk = (kv2 && kv2->IsControllingActiveGk()) ? kv2->GetBoundKeeper() : 0;
      const float ratio = gk ? kv2->GetDistributionChargeRatio() : 0.0f;
      if (ratio > snapshot.chargeRatio[team]) {
        for (unsigned int i = 0; i < all.size(); i++) {
          if (all.at(i) == gk) {
            snapshot.chargeRatio[team] = ratio;
            snapshot.chargeSlot[team] = (int)i;
            break;
          }
        }
      }
    }
  }

  const std::vector<Animation*> &animations = match->GetAnims()->GetAnimations();
  std::map<Animation*, int> animIDs;
  for (unsigned int i = 0; i < animations.size(); i++) {
    animIDs.insert(std::pair<Animation*, int>(animations.at(i), (int)i));
  }

  for (int team = 0; team < 2; team++) {
    std::vector<Player*> all;
    match->GetAllTeamPlayers(team, all);
    for (unsigned int i = 0; i < all.size(); i++) {
      if (!all.at(i)->IsActive()) continue;
      SnapshotPlayer pose;
      int ownerId = match->GetTeam(team)->GetControllingPeerId(all.at(i)->GetID());
      CapturePlayerPose(all.at(i), team, (int)i, ownerId, animIDs, pose);
      snapshot.players.push_back(pose);
    }

    // Keeper v2 IK & FSM state per team (v30)
    const keeper_v2::KeeperV2Controller *kv2 = match->GetKeeperV2Controller(team);
    Player *gk = match->GetTeam(team) ? match->GetTeam(team)->GetGoalie() : 0;
    if (kv2 && gk && kv2->IsControlling(gk)) {
      const int gkSlot = match->GetTeam(team)->GetPlayerSlot(gk->GetID());
      if (gkSlot >= 0) {
        const keeper_v2::KeeperIkTelemetry &tel = kv2->GetIkTelemetry();
        SnapshotKeeperIk &kik = snapshot.keeperIk[team];
        kik.playerSlot = gkSlot;
        kik.gkState = tel.gkState;
        kik.archetype = tel.archetype;
        kik.flags = (tel.wantCatch ? 1u : 0u) |
                    (tel.forceTwoHands ? 2u : 0u) |
                    (tel.isPenalty ? 4u : 0u) |
                    (tel.wrongPenaltyGuess ? 8u : 0u) |
                    (tel.ballHeld ? 16u : 0u);
        kik.tToImpact = tel.tToImpact;
        kik.interceptPos = tel.interceptPosWorld;
        kik.commitTarget = tel.commitTargetWorld;
      }
    }
  }

  std::vector<PlayerBase*> officials;
  match->GetOfficialPlayers(officials);
  for (unsigned int i = 0; i < officials.size(); i++) {
    SnapshotPlayer pose;
    CapturePlayerPose(officials.at(i), 2, (int)i, -1, animIDs, pose);
    snapshot.officials.push_back(pose);
  }

  snapshot.ballPosition = match->GetBall()->GetStatePosition();
  snapshot.ballOrientation = match->GetBall()->GetStateOrientation();

  match->GetCameraState(snapshot.cameraOrientation, snapshot.cameraNodeOrientation, snapshot.cameraNodePosition,
                        snapshot.cameraFOV, snapshot.cameraNearCap, snapshot.cameraFarCap);

  return snapshot;
}

void WriteSnapshotPlayer(NetBuffer &buffer, const SnapshotPlayer &player) {
  buffer.PutU32((uint32_t)player.team);
  buffer.PutU32((uint32_t)player.slot);
  buffer.PutU32((uint32_t)player.ownerId);
  buffer.PutU32((uint32_t)player.animID);
  buffer.PutU32((uint32_t)player.frameNum);
  buffer.PutBool(player.noPos);
  buffer.PutBool(player.smooth);
  buffer.PutFloat(player.smoothFactor);
  buffer.PutVector3(player.position);
  buffer.PutFloat(player.orientation);
  buffer.PutFloat(player.fatigue);
  buffer.PutFloat(player.bodyPitch);
}

SnapshotPlayer ReadSnapshotPlayer(NetBuffer &buffer) {
  SnapshotPlayer player;
  player.team = (int)buffer.GetU32();
  player.slot = (int)buffer.GetU32();
  player.ownerId = (int)buffer.GetU32();
  player.animID = (int)buffer.GetU32();
  player.frameNum = (int)buffer.GetU32();
  player.noPos = buffer.GetBool();
  player.smooth = buffer.GetBool();
  player.smoothFactor = buffer.GetFloat();
  player.position = buffer.GetVector3();
  player.orientation = buffer.GetFloat();
  player.fatigue = buffer.GetFloat();
  player.bodyPitch = buffer.GetFloat();
  return player;
}

// The realtime snapshot has to fit one UDP datagram, so the shootout state uses
// a signed byte for its small values (0..7 phases, +-1 sides, small scores).
void PutCompactInt(NetBuffer &buffer, int value) { buffer.PutU8((uint8_t)(value & 0xFF)); }

int GetCompactInt(NetBuffer &buffer) {
  uint8_t raw = buffer.GetU8();
  return raw > 127 ? (int)raw - 256 : (int)raw;
}

void WriteSnapshot(NetBuffer &buffer, const Snapshot &snapshot) {
  buffer.PutU32((uint32_t)snapshot.matchTime_ms);
  buffer.PutU32((uint32_t)snapshot.actualTime_ms);
  buffer.PutU32((uint32_t)snapshot.score[0]);
  buffer.PutU32((uint32_t)snapshot.score[1]);
  buffer.PutU32((uint32_t)snapshot.matchPhase);
  buffer.PutBool(snapshot.inPlay);
  buffer.PutU32((uint32_t)snapshot.setPieceType);
  buffer.PutU32((uint32_t)snapshot.setPieceTakerTeam);
  buffer.PutU32((uint32_t)snapshot.setPieceTakerSlot);
  buffer.PutBool(snapshot.setPieceLowShot);
  buffer.PutFloat(snapshot.setPieceCurl);
  buffer.PutBool(snapshot.pause);
  buffer.PutU32((uint32_t)snapshot.bestPossessionTeamID);
  buffer.PutBool(snapshot.goalScored);
  buffer.PutU32((uint32_t)snapshot.goalScoredTimer);
  buffer.PutU32((uint32_t)snapshot.maxRtt_ms);
  buffer.PutString(snapshot.message);
  buffer.PutU32((uint32_t)snapshot.messageTime_ms);
  buffer.PutU32((uint32_t)snapshot.messageCounter);

  buffer.PutU32((uint32_t)snapshot.refereeCardType);
  buffer.PutBool(snapshot.refereeCardMirror);
  buffer.PutBool(snapshot.refereeActive);
  buffer.PutU32((uint32_t)snapshot.refereeSetPiece);
  buffer.PutU32((uint32_t)snapshot.refereeTeam);
  buffer.PutU32((uint32_t)snapshot.refereePrepareTime_ms);
  buffer.PutBool(snapshot.gameOver);

  buffer.PutFloat(snapshot.chargeRatio[0]);
  buffer.PutFloat(snapshot.chargeRatio[1]);
  PutCompactInt(buffer, snapshot.chargeSlot[0]);
  PutCompactInt(buffer, snapshot.chargeSlot[1]);

  buffer.PutU32((uint32_t)snapshot.substitutionCounter);
  buffer.PutU32((uint32_t)snapshot.substitutions.size());
  for (unsigned int i = 0; i < snapshot.substitutions.size(); i++) {
    buffer.PutU32((uint32_t)snapshot.substitutions.at(i).team);
    buffer.PutU32((uint32_t)snapshot.substitutions.at(i).outSlot);
    buffer.PutU32((uint32_t)snapshot.substitutions.at(i).inSlot);
  }

  buffer.PutU32((uint32_t)snapshot.pendingSubstitutions.size());
  for (unsigned int i = 0; i < snapshot.pendingSubstitutions.size(); i++) {
    buffer.PutU32((uint32_t)snapshot.pendingSubstitutions.at(i).team);
    buffer.PutU32((uint32_t)snapshot.pendingSubstitutions.at(i).outSlot);
    buffer.PutU32((uint32_t)snapshot.pendingSubstitutions.at(i).inSlot);
  }

  buffer.PutU32((uint32_t)snapshot.redCards.size());
  for (unsigned int i = 0; i < snapshot.redCards.size(); i++) {
    buffer.PutU32((uint32_t)snapshot.redCards.at(i).team);
    buffer.PutU32((uint32_t)snapshot.redCards.at(i).databaseId);
  }

  for (int t = 0; t < 2; t++) {
    for (int r = 0; r < e_TeamRole_SIZE; r++) buffer.PutU32((uint32_t)snapshot.roles[t][r]);
  }

  buffer.PutBool(snapshot.shootoutActive);
  PutCompactInt(buffer, snapshot.shootoutPhase);
  PutCompactInt(buffer, snapshot.shootoutAttackSide);
  PutCompactInt(buffer, snapshot.shootoutTeamSide[0]);
  PutCompactInt(buffer, snapshot.shootoutTeamSide[1]);
  PutCompactInt(buffer, snapshot.shootoutTakerTeam);
  PutCompactInt(buffer, snapshot.shootoutScore[0]);
  PutCompactInt(buffer, snapshot.shootoutScore[1]);
  PutCompactInt(buffer, snapshot.shootoutLastOutcome);
  buffer.PutU32((uint32_t)snapshot.shootoutOutcomeCounter);
  buffer.PutU32((uint32_t)snapshot.shootoutLastOutcomeKickerID);
  buffer.PutBool(snapshot.shootoutLastDecisive);
  PutCompactInt(buffer, snapshot.shootoutWinner);
  buffer.PutBool(snapshot.shootoutOrderPending);
  buffer.PutBool(snapshot.shootoutOrderPrepared[0]);
  buffer.PutBool(snapshot.shootoutOrderPrepared[1]);
  for (int t = 0; t < 2; t++) {
    buffer.PutU8((uint8_t)snapshot.shootoutKickResults[t].size());
    for (unsigned int i = 0; i < snapshot.shootoutKickResults[t].size(); i++) {
      buffer.PutU8((uint8_t)snapshot.shootoutKickResults[t].at(i));
    }
  }

  buffer.PutU32((uint32_t)snapshot.players.size());
  for (unsigned int i = 0; i < snapshot.players.size(); i++) {
    WriteSnapshotPlayer(buffer, snapshot.players.at(i));
  }

  buffer.PutU32((uint32_t)snapshot.officials.size());
  for (unsigned int i = 0; i < snapshot.officials.size(); i++) {
    WriteSnapshotPlayer(buffer, snapshot.officials.at(i));
  }

  for (int t = 0; t < 2; t++) {
    const SnapshotKeeperIk &kik = snapshot.keeperIk[t];
    buffer.PutU32((uint32_t)kik.playerSlot);
    buffer.PutU8(kik.gkState);
    buffer.PutU8(kik.archetype);
    buffer.PutU8(kik.flags);
    buffer.PutFloat(kik.tToImpact);
    buffer.PutVector3(kik.interceptPos);
    buffer.PutVector3(kik.commitTarget);
  }

  buffer.PutVector3(snapshot.ballPosition);
  buffer.PutQuaternion(snapshot.ballOrientation);

  buffer.PutQuaternion(snapshot.cameraOrientation);
  buffer.PutQuaternion(snapshot.cameraNodeOrientation);
  buffer.PutVector3(snapshot.cameraNodePosition);
  buffer.PutFloat(snapshot.cameraFOV);
  buffer.PutFloat(snapshot.cameraNearCap);
  buffer.PutFloat(snapshot.cameraFarCap);
}

Snapshot ReadSnapshot(NetBuffer &buffer) {
  Snapshot snapshot;
  snapshot.matchTime_ms = buffer.GetU32();
  snapshot.actualTime_ms = buffer.GetU32();
  snapshot.score[0] = (int)buffer.GetU32();
  snapshot.score[1] = (int)buffer.GetU32();
  snapshot.matchPhase = (int)buffer.GetU32();
  snapshot.inPlay = buffer.GetBool();
  snapshot.setPieceType = (int)buffer.GetU32();
  snapshot.setPieceTakerTeam = (int)buffer.GetU32();
  snapshot.setPieceTakerSlot = (int)buffer.GetU32();
  snapshot.setPieceLowShot = buffer.GetBool();
  snapshot.setPieceCurl = buffer.GetFloat();
  snapshot.pause = buffer.GetBool();
  snapshot.bestPossessionTeamID = (int)buffer.GetU32();
  snapshot.goalScored = buffer.GetBool();
  snapshot.goalScoredTimer = buffer.GetU32();
  snapshot.maxRtt_ms = (int)buffer.GetU32();
  snapshot.message = buffer.GetString();
  snapshot.messageTime_ms = (int)buffer.GetU32();
  snapshot.messageCounter = buffer.GetU32();

  snapshot.refereeCardType = (int)buffer.GetU32();
  snapshot.refereeCardMirror = buffer.GetBool();
  snapshot.refereeActive = buffer.GetBool();
  snapshot.refereeSetPiece = (int)buffer.GetU32();
  snapshot.refereeTeam = (int)buffer.GetU32();
  snapshot.refereePrepareTime_ms = buffer.GetU32();
  snapshot.gameOver = buffer.GetBool();

  snapshot.chargeRatio[0] = buffer.GetFloat();
  snapshot.chargeRatio[1] = buffer.GetFloat();
  snapshot.chargeSlot[0] = GetCompactInt(buffer);
  snapshot.chargeSlot[1] = GetCompactInt(buffer);

  snapshot.substitutionCounter = buffer.GetU32();
  uint32_t substitutionCount = buffer.GetU32();
  snapshot.substitutions.resize(substitutionCount);
  for (unsigned int i = 0; i < substitutionCount; i++) {
    snapshot.substitutions.at(i).team = (int)buffer.GetU32();
    snapshot.substitutions.at(i).outSlot = (int)buffer.GetU32();
    snapshot.substitutions.at(i).inSlot = (int)buffer.GetU32();
  }

  uint32_t pendingCount = buffer.GetU32();
  snapshot.pendingSubstitutions.resize(pendingCount);
  for (unsigned int i = 0; i < pendingCount; i++) {
    snapshot.pendingSubstitutions.at(i).team = (int)buffer.GetU32();
    snapshot.pendingSubstitutions.at(i).outSlot = (int)buffer.GetU32();
    snapshot.pendingSubstitutions.at(i).inSlot = (int)buffer.GetU32();
  }

  uint32_t redCardCount = buffer.GetU32();
  snapshot.redCards.resize(redCardCount);
  for (unsigned int i = 0; i < redCardCount; i++) {
    snapshot.redCards.at(i).team = (int)buffer.GetU32();
    snapshot.redCards.at(i).databaseId = (int)buffer.GetU32();
  }

  for (int t = 0; t < 2; t++) {
    for (int r = 0; r < e_TeamRole_SIZE; r++) snapshot.roles[t][r] = (int)buffer.GetU32();
  }

  snapshot.shootoutActive = buffer.GetBool();
  snapshot.shootoutPhase = GetCompactInt(buffer);
  snapshot.shootoutAttackSide = GetCompactInt(buffer);
  snapshot.shootoutTeamSide[0] = GetCompactInt(buffer);
  snapshot.shootoutTeamSide[1] = GetCompactInt(buffer);
  snapshot.shootoutTakerTeam = GetCompactInt(buffer);
  snapshot.shootoutScore[0] = GetCompactInt(buffer);
  snapshot.shootoutScore[1] = GetCompactInt(buffer);
  snapshot.shootoutLastOutcome = GetCompactInt(buffer);
  snapshot.shootoutOutcomeCounter = buffer.GetU32();
  snapshot.shootoutLastOutcomeKickerID = (int)buffer.GetU32();
  snapshot.shootoutLastDecisive = buffer.GetBool();
  snapshot.shootoutWinner = GetCompactInt(buffer);
  snapshot.shootoutOrderPending = buffer.GetBool();
  snapshot.shootoutOrderPrepared[0] = buffer.GetBool();
  snapshot.shootoutOrderPrepared[1] = buffer.GetBool();
  for (int t = 0; t < 2; t++) {
    uint8_t kickCount = buffer.GetU8();
    snapshot.shootoutKickResults[t].resize(kickCount);
    for (unsigned int i = 0; i < kickCount; i++) {
      snapshot.shootoutKickResults[t].at(i) = (int)buffer.GetU8();
    }
  }

  uint32_t playerCount = buffer.GetU32();
  snapshot.players.resize(playerCount);
  for (unsigned int i = 0; i < playerCount; i++) {
    snapshot.players.at(i) = ReadSnapshotPlayer(buffer);
  }

  uint32_t officialCount = buffer.GetU32();
  snapshot.officials.resize(officialCount);
  for (unsigned int i = 0; i < officialCount; i++) {
    snapshot.officials.at(i) = ReadSnapshotPlayer(buffer);
  }

  for (int t = 0; t < 2; t++) {
    SnapshotKeeperIk &kik = snapshot.keeperIk[t];
    kik.playerSlot = (int32_t)buffer.GetU32();
    kik.gkState = buffer.GetU8();
    kik.archetype = buffer.GetU8();
    kik.flags = buffer.GetU8();
    kik.tToImpact = buffer.GetFloat();
    kik.interceptPos = buffer.GetVector3();
    kik.commitTarget = buffer.GetVector3();
  }

  snapshot.ballPosition = buffer.GetVector3();
  snapshot.ballOrientation = buffer.GetQuaternion();

  snapshot.cameraOrientation = buffer.GetQuaternion();
  snapshot.cameraNodeOrientation = buffer.GetQuaternion();
  snapshot.cameraNodePosition = buffer.GetVector3();
  snapshot.cameraFOV = buffer.GetFloat();
  snapshot.cameraNearCap = buffer.GetFloat();
  snapshot.cameraFarCap = buffer.GetFloat();
  return snapshot;
}

void ApplySnapshotPose(PlayerBase *player, const SnapshotPlayer &pose, const std::vector<Animation*> &animTable, bool exactRootZ = false) {
  player->SetRemoteOwnerId(pose.ownerId);
  player->SetFatigueFactorInv(pose.fatigue);
  if (pose.animID < 0 || pose.animID >= (int)animTable.size()) return;
  Animation *animation = animTable.at(pose.animID);
  if (!animation) return;
  player->SetRemotePose(animation, pose.frameNum, pose.position, (radian)pose.orientation, pose.noPos,
                        pose.smooth, pose.smoothFactor, pose.bodyPitch, exactRootZ);
}

int ApplySnapshot(Match *match, const Snapshot &snapshot, const std::vector<Animation*> &animTable) {
  // Reconcile designated roles: a client joining/reconnecting mid-match gets the
  // host's assignments here, not just the live PlanRole relay.
  MatchData *matchData = match->GetMatchData();
  if (matchData) {
    for (int t = 0; t < 2; t++) {
      for (int r = 0; r < e_TeamRole_SIZE; r++) matchData->SetRolePlayer(t, (e_TeamRole)r, snapshot.roles[t][r]);
    }
  }

  std::vector<Player*> teamPlayers[2];
  match->GetAllTeamPlayers(0, teamPlayers[0]);
  match->GetAllTeamPlayers(1, teamPlayers[1]);
  std::vector<PlayerBase*> officials;
  match->GetOfficialPlayers(officials);

  int applied = 0;
  for (unsigned int i = 0; i < snapshot.players.size(); i++) {
    const SnapshotPlayer &pose = snapshot.players.at(i);
    if (pose.team < 0 || pose.team > 1) continue;
    std::vector<Player*> &all = teamPlayers[pose.team];
    if (pose.slot < 0 || pose.slot >= (int)all.size()) continue;
    // The client may not have relayed a substitution yet, so a player the host
    // has on the pitch can still be inactive here (and pose-less).
    if (!all.at(pose.slot)->IsActive()) continue;
    if (pose.animID >= 0 && pose.animID < (int)animTable.size() && animTable.at(pose.animID)) {
      const bool isKeeperV2 = (snapshot.keeperIk[pose.team].playerSlot == pose.slot);
      ApplySnapshotPose(all.at(pose.slot), pose, animTable, isKeeperV2);
      applied++;
    }
  }
  for (unsigned int i = 0; i < snapshot.officials.size(); i++) {
    const SnapshotPlayer &pose = snapshot.officials.at(i);
    if (pose.slot < 0 || pose.slot >= (int)officials.size()) continue;
    if (pose.animID >= 0 && pose.animID < (int)animTable.size() && animTable.at(pose.animID)) {
      ApplySnapshotPose(officials.at(pose.slot), pose, animTable);
      applied++;
    }
  }

  match->GetBall()->SetRemoteState(snapshot.ballPosition, snapshot.ballOrientation);
  return applied;
}

namespace {
const SnapshotPlayer *FindPose(const std::vector<SnapshotPlayer> &poses, int team, int slot) {
  for (unsigned int i = 0; i < poses.size(); i++) {
    if (poses.at(i).team == team && poses.at(i).slot == slot) return &poses.at(i);
  }
  return 0;
}

float LerpAngle(float from, float to, float t) {
  const float kPi = 3.14159265358979f;
  float delta = to - from;
  while (delta > kPi) delta -= 2.0f * kPi;
  while (delta < -kPi) delta += 2.0f * kPi;
  return from + delta * t;
}

void BlendPoses(std::vector<SnapshotPlayer> &newer, const std::vector<SnapshotPlayer> &older, float t,
                const std::vector<Animation*> *animTable) {
  for (unsigned int i = 0; i < newer.size(); i++) {
    SnapshotPlayer &pb = newer.at(i);
    const SnapshotPlayer *pa = FindPose(older, pb.team, pb.slot);
    if (!pa) continue;
    // Frame numbers only make sense within one animation; a different animation
    // snaps to the newer pose (the base), position/orientation still blend.
    if (pa->animID == pb.animID && pb.animID >= 0) {
      Animation *animation = 0;
      if (animTable && pb.animID < (int)animTable->size()) animation = animTable->at(pb.animID);
      const int frameCount = animation ? animation->GetFrameCount() : 0;
      if (frameCount > 0 && pb.frameNum < pa->frameNum) {
        // The animation looped: interpolate forward through the wrap so the
        // cycle keeps playing in the right direction.
        int delta = pb.frameNum - pa->frameNum + frameCount;
        int frame = (pa->frameNum + (int)std::lround(delta * t)) % frameCount;
        if (frame < 0) frame += frameCount;
        pb.frameNum = frame;
      } else if (pb.frameNum >= pa->frameNum) {
        pb.frameNum = (int)std::lround(pa->frameNum + (pb.frameNum - pa->frameNum) * t);
      }
      // else: no table / unknown count and a smaller frame -> snap to newer.
    }
    // Position is only comparable when both snapshots use it the same way
    // (noPos toggles between "animation carries position" and "basePos does").
    if (pa->noPos == pb.noPos) {
      pb.position = pa->position + (pb.position - pa->position) * t;
    }
    pb.orientation = LerpAngle(pa->orientation, pb.orientation, t);
    pb.fatigue = pa->fatigue + (pb.fatigue - pa->fatigue) * t;
    pb.bodyPitch = pa->bodyPitch + (pb.bodyPitch - pa->bodyPitch) * t;
  }
}
}

Snapshot BlendSnapshots(const Snapshot &a, const Snapshot &b, float t, const std::vector<Animation*> *animTable) {
  Snapshot out = b; // discrete state (score, phase, message, pause) from the newer
  BlendPoses(out.players, a.players, t, animTable);
  BlendPoses(out.officials, a.officials, t, animTable);
  for (int k = 0; k < 2; k++) {
    if (a.keeperIk[k].playerSlot == b.keeperIk[k].playerSlot && b.keeperIk[k].playerSlot >= 0) {
      out.keeperIk[k].tToImpact = a.keeperIk[k].tToImpact + (b.keeperIk[k].tToImpact - a.keeperIk[k].tToImpact) * t;
      out.keeperIk[k].interceptPos = a.keeperIk[k].interceptPos + (b.keeperIk[k].interceptPos - a.keeperIk[k].interceptPos) * t;
      out.keeperIk[k].commitTarget = a.keeperIk[k].commitTarget + (b.keeperIk[k].commitTarget - a.keeperIk[k].commitTarget) * t;
    }
  }
  out.ballPosition = a.ballPosition + (b.ballPosition - a.ballPosition) * t;
  out.ballOrientation = a.ballOrientation.GetSlerped(t, b.ballOrientation);
  out.cameraNodePosition = a.cameraNodePosition + (b.cameraNodePosition - a.cameraNodePosition) * t;
  out.cameraOrientation = a.cameraOrientation.GetSlerped(t, b.cameraOrientation);
  out.cameraNodeOrientation = a.cameraNodeOrientation.GetSlerped(t, b.cameraNodeOrientation);
  return out;
}
