#ifndef _HPP_MATCHSNAPSHOT
#define _HPP_MATCHSNAPSHOT

#include <vector>

#include "base/math/vector3.hpp"
#include "base/math/quaternion.hpp"

#include "netbuffer.hpp"

#include "../gamedefines.hpp"

class Match;

namespace blunted { class Animation; }

// Compact per-frame render state of a single humanoid. The client only needs to
// reproduce the visual pose, so an animation id (index into the host table) plus
// the current frame and world transform is enough.
// Identified by team + slot rather than a global PlayerBase id: both processes
// build the same squads in the same order, while the id counter is process-global
// and may be offset (e.g. after a local match). team 0/1 = Home/Away squad slot;
// team 2 = officials (referee, linesman north, linesman south).
struct SnapshotPlayer {
  SnapshotPlayer() : team(-1), slot(-1), ownerId(-1), animID(-1), frameNum(0), noPos(false), smooth(true), smoothFactor(1.0f), position(), orientation(0), fatigue(1.0f), bodyPitch(0.0f) {}

  int team;
  int slot;
  int ownerId; // peer controlling this player (-1 = AI)
  int animID;
  int frameNum;
  bool noPos;
  // Animation blend state, so the client reproduces the host's transitions
  // (e.g. smoothFactor 0.6 on an animation switch) instead of always 1.0.
  bool smooth;
  float smoothFactor;
  blunted::Vector3 position;
  float orientation;
  // 1.0 = fully rested, down to 0.01 = exhausted. The client never runs the
  // simulation, so without this the game plan would show everyone as fresh.
  float fatigue;
  // Keeper v2 airborne torso pitch (radians, 0.0f for outfielders) (v30).
  float bodyPitch;
};

// Compact Keeper v2 IK & FSM state per team (v30), relayed in raw C++ match
// coordinates so thin clients run identical 5-layer GpfKeeperIk without running
// KeeperV2Controller. Flags: bit0=wantCatch, bit1=forceTwoHands, bit2=isPenalty,
// bit3=wrongPenaltyGuess, bit4=ballHeld.
struct SnapshotKeeperIk {
  SnapshotKeeperIk()
      : playerSlot(-1), gkState(0), archetype(0), flags(0), tToImpact(0.0f),
        interceptPos(0.0f, 0.0f, 0.0f), commitTarget(0.0f, 0.0f, 0.0f) {}

  int32_t playerSlot;
  uint8_t gkState;
  uint8_t archetype;
  uint8_t flags;
  float tToImpact;
  blunted::Vector3 interceptPos;
  blunted::Vector3 commitTarget;
};

// Substitution applied on the host, relayed so the thin client can run the same
// Team::Substitute (activate the incoming player and inherit the outgoing role).
// Identified by squad slot, the peer-stable index used by snapshot poses.
struct SnapshotSubstitution {
  SnapshotSubstitution() : team(-1), outSlot(-1), inSlot(-1) {}

  int team;
  int outSlot;
  int inSlot;
};

// A sent-off player, identified by the process-stable database id (the same id
// both peers carry in the match package).
struct SnapshotRedCard {
  SnapshotRedCard() : team(-1), databaseId(0) {}

  int team;
  int databaseId;
};

// Host -> client snapshot: everything the thin client needs to present a frame
// without running the simulation. Scores/time/phase form a small header.
struct Snapshot {
  Snapshot() {
    matchTime_ms = 0;
    actualTime_ms = 0;
    score[0] = 0;
    score[1] = 0;
    matchPhase = 0;
    inPlay = false;
    setPieceType = e_SetPiece_None;
    setPieceTakerTeam = -1;
    setPieceTakerSlot = -1;
    setPieceLowShot = false;
    setPieceCurl = 0.0f;
    pause = false;
    bestPossessionTeamID = -1;
    goalScored = false;
    goalScoredTimer = 0;
    maxRtt_ms = 0;
    messageTime_ms = 0;
    messageCounter = 0;
    substitutionCounter = 0;
    refereeCardType = 0;
    refereeCardMirror = false;
    refereeActive = false;
    refereeSetPiece = 0;
    refereeTeam = -1;
    refereePrepareTime_ms = 0;
    gameOver = false;
    shootoutActive = false;
    shootoutPhase = 0;
    shootoutAttackSide = 1;
    shootoutTeamSide[0] = -1;
    shootoutTeamSide[1] = 1;
    shootoutTakerTeam = 0;
    shootoutScore[0] = 0;
    shootoutScore[1] = 0;
    shootoutLastOutcome = 0;
    shootoutOutcomeCounter = 0;
    shootoutLastOutcomeKickerID = -1;
    shootoutLastDecisive = false;
    shootoutWinner = -1;
    shootoutOrderPending = false;
    shootoutOrderPrepared[0] = false;
    shootoutOrderPrepared[1] = false;
    cameraFOV = 0.0f;
    cameraNearCap = 0.0f;
    cameraFarCap = 0.0f;
    chargeRatio[0] = 0.0f;
    chargeRatio[1] = 0.0f;
    chargeSlot[0] = -1;
    chargeSlot[1] = -1;
    for (int t = 0; t < 2; t++) {
      for (int r = 0; r < e_TeamRole_SIZE; r++) roles[t][r] = -1;
    }
  }

  unsigned long matchTime_ms;
  unsigned long actualTime_ms;
  int score[2];
  int matchPhase;
  bool inPlay;
  // Set-piece identity (basket B): the type (e_SetPiece_None when none) and the
  // actual taker (team + squad slot). The client derives IsInSetPiece() from the
  // type; the bool itself is not on the wire. Plan roles[] are unrelated to the
  // taker and do not replace it.
  int setPieceType;
  int setPieceTakerTeam;
  int setPieceTakerSlot;
  bool setPieceLowShot;
  float setPieceCurl;
  bool pause;
  int bestPossessionTeamID; // lets the client's camera pan like the host's
  bool goalScored; // synced so the goal replay triggers on every peer
  unsigned long goalScoredTimer;
  int maxRtt_ms; // host's max client RTT, so clients mirror the input delay

  // On-screen message (goal scorer, referee calls): the host creates these in
  // Process(), which a thin client never runs, so relay the text.
  std::string message;
  int messageTime_ms;
  unsigned long messageCounter;

  // Full applied-substitution list (<= 2 * 5 entries) so a late/reconnecting
  // client can reconcile without a delta protocol.
  unsigned long substitutionCounter;
  std::vector<SnapshotSubstitution> substitutions;

  // Sent-off players (team + database id), so the client's scoreboard and
  // kickoff banner can show red cards.
  std::vector<SnapshotRedCard> redCards;

  // Queued substitutions (not applied yet). The queue only exists in the host's
  // Match, so without this the client's game plan cannot show the pending pair.
  std::vector<SnapshotSubstitution> pendingSubstitutions;

  // Designated roles (captain / set-piece takers) per squad slot, so a client
  // joining or reconnecting mid-match reconciles the host's assignments instead
  // of showing the auto-suggested fallback. -1 = unassigned.
  int roles[2][e_TeamRole_SIZE];

  // Referee card presentation: 0 = none, 2 = yellow, 3 = red. The host's card
  // geometry follows the simulated Special animation, which a thin client never
  // runs, so relay the decision (including the mirrored arm choice).
  int refereeCardType;
  bool refereeCardMirror;

  // Host referee prepare state: the client never runs the referee, but the HUD
  // opens the pre-kickoff board at the prepare phase (before the whistle).
  bool refereeActive;
  int refereeSetPiece;
  int refereeTeam;
  unsigned long refereePrepareTime_ms;

  // Host-determined end of match: the referee runs on the host only.
  bool gameOver;

  // Open-play action charge per team (v28). The host ticks the human controllers;
  // the thin client does not, so its HUD needs the host's charge. `chargeSlot`
  // is an index into Team::GetAllPlayers().
  float chargeRatio[2];
  int chargeSlot[2];

  // Penalty shootout series. The series lives in the host's Match (ProcessShootout
  // never runs on a thin client), yet everything side-relative — Team::GetSide(),
  // the set-piece camera, the penalty aim — depends on it, so relay the state and
  // apply it in ApplyRemoteSnapshot.
  bool shootoutActive;
  int shootoutPhase;
  int shootoutAttackSide; // +-1: the attacked goal sits at -shootoutAttackSide * pitchHalfW
  int shootoutTeamSide[2]; // effective side per team for the current kick
  int shootoutTakerTeam;
  int shootoutScore[2];
  int shootoutLastOutcome;
  unsigned long shootoutOutcomeCounter;
  int shootoutLastOutcomeKickerID;
  bool shootoutLastDecisive;
  int shootoutWinner;
  std::vector<int> shootoutKickResults[2]; // 1 = scored, 2 = not scored
  // 120' draw: the host parked the series for the order screen; the client
  // shows a read-only waiting panel until the host starts it.
  bool shootoutOrderPending;
  // Each team's order was confirmed (v26): drives the opponent plate before
  // the series starts.
  bool shootoutOrderPrepared[2];

  std::vector<SnapshotPlayer> players;
  std::vector<SnapshotPlayer> officials;
  SnapshotKeeperIk keeperIk[2];

  blunted::Vector3 ballPosition;
  blunted::Quaternion ballOrientation;

  // Host-computed camera, so every peer shows the exact same view.
  blunted::Quaternion cameraOrientation;
  blunted::Quaternion cameraNodeOrientation;
  blunted::Vector3 cameraNodePosition;
  float cameraFOV;
  float cameraNearCap;
  float cameraFarCap;
};

Snapshot CaptureSnapshot(Match *match);
void WriteSnapshot(NetBuffer &buffer, const Snapshot &snapshot);
Snapshot ReadSnapshot(NetBuffer &buffer);

// Applies poses to the client's Match. Missing ids / unresolved animations are
// skipped rather than fatal, so a partial snapshot still presents something.
// Returns the number of poses actually applied (diagnostics).
int ApplySnapshot(Match *match, const Snapshot &snapshot, const std::vector<blunted::Animation*> &animTable);

// Blends two decoded snapshots for client-side interpolation: `a` is the older,
// `b` the newer, `t` in [0,1]. Discrete state (score, phase, message, animation
// ids, pause) comes from `b` so it never lags; continuous transforms (position,
// orientation, animation frame, ball, camera) are interpolated when both
// snapshots carry the entity (frameNum only when the animation id matches).
// `animTable` (optional, host index order) lets frameNum interpolate across an
// animation loop using its frame count; without it a looped frame snaps.
Snapshot BlendSnapshots(const Snapshot &a, const Snapshot &b, float t, const std::vector<blunted::Animation*> *animTable = 0);

#endif
