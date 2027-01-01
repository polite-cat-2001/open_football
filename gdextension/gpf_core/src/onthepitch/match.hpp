// written by bastiaan konings schuiling 2008 - 2015
// this work is public domain. the code is undocumented, scruffy, untested, and should generally not be used for anything important.
// i do not offer support, so don't ask. to be used for inspiration :)

#ifndef _HPP_MATCH
#define _HPP_MATCH

#include "framework/scheduler.hpp"

#include "team.hpp"
#include "ball.hpp"
#include "referee.hpp"
#include "officials.hpp"

#include "../data/matchdata.hpp"
#include "player/humanoid/animcollection.hpp"
#include "AIsupport/mentalimage.hpp"
#include "keeper/keeperlogic.hpp"
#include "net/box_net_sim.hpp"
#include "player/keeper_v2/keeper_v2_telemetry.hpp"

#include "../session/gpf_session_state.hpp"

#include "scene/objects/camera.hpp"
#include "scene/objects/sound.hpp"
#include "scene/objects/light.hpp"

#include "types/messagequeue.hpp"
#include "types/command.hpp"
#include "types/lockable.hpp"

#include "base/circular_buffer.hpp"

#include <fstream>
#include <iostream>
#include <utility>

struct ReplaySpatialFrame {
  unsigned long frameTime_ms;
  Vector3 position;
  Quaternion orientation;
};

class NetBuffer;
class SetPiecePresentation;
struct NetMatchEnvironment;
struct Snapshot;

struct ReplaySpatial {
  ReplaySpatial(int frameCount) {
    frames = blunted::CircularBuffer<ReplaySpatialFrame>(frameCount);
  }
  blunted::IntrusivePtr<Spatial> spatial;
  blunted::CircularBuffer<ReplaySpatialFrame> frames;
};

// Requested substitution, applied at the next restart (see ApplyPendingSubstitutions).
// Slot = index into Team::GetAllPlayers() (== TeamData::playerData index); it is
// the peer-stable identifier used to sync substitutions over the network.
struct Substitution {
  int teamID;
  int outPlayerID;
  int inPlayerID;
  int outSlot;
  int inSlot;
};

// Applied substitution, kept for the on-screen notification.
struct SubstitutionNotice {
  int teamID;
  int outPlayerID;
  int inPlayerID;
  int outSlot;
  int inSlot;
  unsigned long time_ms;
};

struct GoalRecord {
  int teamId = 0;
  int scorerDbId = -1;
  int assistDbId = -1;
  int minute = 1;
  bool penalty = false;
  bool ownGoal = false;
  bool extraTime = false;
};

struct CardRecord {
  int teamId = 0;
  int playerDbId = -1;
  int minute = 1;
  std::string kind; // "yellow" | "yellow_red" | "red"
};

struct SubRecord {
  int teamId = 0;
  int outDbId = -1;
  int inDbId = -1;
  int minute = 1;
};

struct PlayerBounce {
  Player *opp;
  float force;
};

// Penalty defense (spec 2026-09-29 §9, #33), per defending team. The keeper is still AI; this is
// the side channel his single path consumes: the human's raw stick while the taker prepares, and
// the zone latched at the moment of the touch. `diveTarget` is the synthetic ball prediction fed
// to the deflect path, carrying the keeper's body into the latched zone (into empty space when the
// guess is wrong; at the real crossing lateral when it is right).
struct PenaltyDefense {
  PenaltyDefense()
      : divePending(false), diveUntil_ms(0), diveTarget(), diveClipTarget(),
        diveZone(e_KeeperDiveZone_Center), diveGuessed(false),
        ballCrossValid(false), ballCrossPos(), ballCrossTime_ms(0),
        saveResolved(false), lastSavePart(0), diveAnimStarted(false),
        lastDriveSpeed(0.0f), lastAnimLatSpeed(0.0f), driveOffsetTotal(0.0f) {}
  bool divePending;    // the committed lunge is still running
  unsigned long diveUntil_ms; // when the lunge stops driving (host sim time)
  Vector3 diveTarget;      // positional target (body slide + save)
  Vector3 diveClipTarget;  // synthetic ball point that makes the animator pick the far dive clip
  e_KeeperDiveZone diveZone;
  bool diveGuessed;
  bool ballCrossValid;
  Vector3 ballCrossPos;
  unsigned long ballCrossTime_ms;
  bool saveResolved;
  int lastSavePart; // 0 = none, 1 = hand, 2 = body, 3 = foot
  bool diveAnimStarted; // true once the Deflect clip for this kick has started (prevents 2nd dive / lay_front RED ALERT snap)
  float lastDriveSpeed;
  float lastAnimLatSpeed;
  float driveOffsetTotal;
};

struct ReplayState {
  ReplayState() {
    dirty = false;
  }
  bool dirty;
  unsigned long viewTime_ms;
  int cam;
  float modifierValue;
};

/*
struct MissingAnim {

  MissingAnim() {
    timesMissed = 1;
    angleDifference = 0.0f;
  }

  bool operator == (const MissingAnim &comp) const {
    if (this->outgoingVelocity == comp.outgoingVelocity &&
        this->outgoingDirection.GetDistance(comp.outgoingDirection) < 0.001f &&
        this->outgoingBodyDirection.GetDistance(comp.outgoingBodyDirection) <  0.001f) {
      return true;
    } else {
      return false;
    }
  }

  bool operator < (const MissingAnim &comp) const {
    if (this->timesMissed < comp.timesMissed) return true; else return false;
  }

  Vector3 outgoingDirection;
  e_Velocity outgoingVelocity;
  Vector3 outgoingBodyDirection;
  mutable int timesMissed;
  mutable radian angleDifference;
};
*/

class Match {

  public:
    Match(MatchData *matchData, const std::vector<IHIDevice*> &controllers);
    virtual ~Match();

    void Exit();

    void SetRandomSunParams();
    void GetSunParams(Vector3 &position, Vector3 &color);
    void GetCameraState(Quaternion &cameraOrientation, Quaternion &nodeOrientation, Vector3 &nodePosition, float &fov, float &nearCap, float &farCap);
    void SetSunParams(const Vector3 &position, const Vector3 &color);
    // Debug (F2): park a non-human team's outfield players off the pitch, or restore them (keeper stays).
    void DebugParkOpponents(bool park);
    // Dribble Lab: park every active player except one (teammates, keepers, opponents) off the pitch.
    void DebugParkAllExceptHuman(bool park, int keepPlayerId = -1);
    // Dribble Lab: reset one player + ball in open play at the given position.
    void DebugResetSoloDribble(int playerId, const Vector3 &playerPos, const Vector3 &ballOffset);
    // Arena 1v1 Defender Duel: reset human defender + AI attacker + ball in open play.
    void DebugResetArenaDuel(int humanPlayerId, const Vector3 &humanPos, int aiPlayerId, const Vector3 &aiPos, const Vector3 &ballOffsetFromAi);

    struct BallTouchDebugConfig {
      bool syncHumanoidSmoother = true;             // Step 1: feed TemporalSmoother every 10ms tick
      bool fixSmuggleDiscard = true;                // Step 2: std::max(smuggle, max(0, L - maxDiscard))
      float dribbleForwardSmuggleFloor = 0.12f;     // Step 3a: min allowForwardDistance for BallControl/Trap (m)
      bool disableControlledBallCollisions = false; // Step 3b: keep false so pass/cross/GK-throw reception safety net stays active
      bool fixTurnBallRollout = true;               // Step 4a: ensure ball clears player ahead after turns (180/135/90)
      bool fixLowSpeedDribbleSpacing = false;       // Step 4b: kept off (preserves tight Close Dribble)
      float walkDribblePowerScale = 1.06f;          // Step 5a: normal walk/dribble tap punch multiplier (skips Close Dribble)
      float sprintDribblePowerScale = 1.32f;        // Step 5b: sprint ball push multiplier
      float knockOnMultiplier = 1.35f;              // Step 5c: double-tap sprint Knock-On multiplier
      float linearFrictionOverride = 0.0f;          // Step 5d: <=0 uses Ball::linearFriction (2.05 m/s^2)
    };

    struct LastTouchDebugInfo {
      unsigned long tick = 0;
      int playerId = -1;
      bool wasControlledCollision = false;
      std::string animName;
      int functionType = 0;
      int frameNum = -1;
      int touchFrame = -1;
      float ballDistAtTouch = 0.0f;
      float actionSmuggleLength = 0.0f;
      float actionSmuggleOffsetLength = 0.0f;
      float playerSpeed = 0.0f;
      Vector3 ballPos;
      Vector3 touchPos;
    };

    const BallTouchDebugConfig &GetBallTouchDebug() const { return ballTouchDebug; }
    void SetBallTouchDebug(const BallTouchDebugConfig &cfg) { ballTouchDebug = cfg; }
    const LastTouchDebugInfo &GetLastTouchDebug() const { return lastTouchDebug; }
    void RecordLastTouchDebug(const LastTouchDebugInfo &info) { lastTouchDebug = info; }

    // Penalty Lab opt-in A/B config (all defaults preserve current live match behavior bit-for-bit).
    struct PenaltyDiveDebugConfig {
      bool allowMixamo = true;                  // false -> Legacy 090_* only on synthetic penalty dives
      bool skipCompactBlocks = false;           // skip body_block_compact_* and standing 000_high_* on side dives
      bool bestFitClip = false;                 // pick lowest-error candidate instead of first alphabetical match
      bool ignoreForwardPenaltyOffset = false;  // match penalty clips on lateral + Z (allow forward-leaping dives like diving_save_9)
      bool disableSyntheticSmuggle = false;     // zero out actionSmuggle toward fake diveClipTarget
      int driveMode = 0;                        // 0 = current additive, 1 = off (pure anim), 2 = velocity-capped assist
      float driveSpeed = penaltyKeeperDiveSpeed;// m/s cap/speed for DrivePenaltyDive
      bool stopDriveOnGround = false;           // stop DrivePenaltyDive once keeper is grounded or past touch window
      int forcedDiveZone = -1;                  // -1 = normal human/AI, 0..6 = LowL/MidL/HighL/LowR/MidR/HighR/Center
      bool fixCenterNoAirCatch = false;         // when Center is chosen and shot goes wide, stand still instead of catching air
      bool realContactSave = false;             // resolve saves against real swept hand/body/foot capsules instead of 0.8m air sphere
      bool penaltyRealIk = false;               // feed real goal-plane ball crossing pos & timing to Godot Arm IK
      bool footSaveIk = false;                  // enable mid-air trailing-leg 2-bone Foot Save IK + foot capsule reach
      bool fixGetUpAfterDive = false;           // prevent lay_front RED ALERT -> ResetPosition upright snap after short dive clips
    };
    const PenaltyDiveDebugConfig &GetPenaltyDiveDebug() const { return penaltyDiveDebug; }
    void SetPenaltyDiveDebug(const PenaltyDiveDebugConfig &cfg) { penaltyDiveDebug = cfg; }
    // Lab-only Arena 1v1 flag (always false in real matches; gates experimental Arena shot tuning).
    bool IsSoloArenaMode() const { return soloArenaMode; }
    void SetSoloArenaMode(bool enabled) {
      soloArenaMode = enabled;
      if (!cppKeeperV2ExplicitOverride) {
        cppKeeperV2Enabled = !enabled;
      }
      if (!enabled) {
        soloArenaForcedTaker = nullptr;
        soloArenaHoldTaker = false;
        soloArenaOpponentId = -1;
      }
    }
    enum e_KeeperMode {
      e_KeeperMode_DefendGoal = 0,
      e_KeeperMode_SetPieceTaker = 1,
      e_KeeperMode_OutfieldPlay = 2,
      e_KeeperMode_DeadBall = 3
    };

    bool IsCppKeeperV2Active() const { return cppKeeperV2Enabled && !remotePresentation; }
    bool IsCppKeeperV2Enabled() const { return cppKeeperV2Enabled; }
    void SetCppKeeperV2Enabled(bool enabled);
    e_KeeperMode GetKeeperMode(int teamID) const;
    bool IsPlayerControlledByKeeperV2(const Player *player) const;
    const keeper_v2::KeeperV2Controller *GetKeeperV2Controller(int teamID) const {
      if (teamID < 0 || teamID > 1) return nullptr;
      return teamKeepers[teamID].get();
    }
    const Vector3 &GetPreviousBallPos() const { return previousBallPos; }
    double GetLastKeeperV2StepUs() const { return lastKeeperV2StepUs; }
    double GetLastMatchProcessUs() const { return lastMatchProcessUs; }
    void InitKeeperV2Controllers();
    void ResetKeeperV2Controllers();
    void SyncKeeperV2OwnershipForTick();
    void ProcessKeeperV2Controllers(int penaltyBeforeSetPiece, int penaltyTakerTeam);
    void ReleaseKeeperControl(int teamID);
    bool GetDefenderStick(int teamID, Vector3 &stick);
    bool IsSoloArenaDefenderDuel() const;
    int GetSoloArenaOpponentId() const { return soloArenaOpponentId; }
    void SetSoloArenaOpponentId(int playerId) { soloArenaOpponentId = playerId; }
    bool IsSoloArenaHoldTaker() const { return soloArenaMode && soloArenaHoldTaker; }
    void SetSoloArenaHoldTaker(bool hold) { soloArenaHoldTaker = hold; }
    Player *GetSoloArenaForcedTaker() const { return soloArenaForcedTaker; }

    // Two-way coupled XPBD European-box goal nets (goal 0 = raw -X, goal 1 = raw +X).
    void BuildGoalNets();
    void ResetGoalNets();
    void ResetGoalNetBallTracking();
    boxnet::BoxNetSim &GetGoalBoxNet(int goal) { return goalBoxNets[goal == 0 ? 0 : 1]; }
    const boxnet::BoxNetSim &GetGoalBoxNet(int goal) const { return goalBoxNets[goal == 0 ? 0 : 1]; }
    bool IsGoalBoxNetSleeping(int goal) const { return goalBoxNetSleeping[goal == 0 ? 0 : 1]; }
    void SetGoalBoxNetSleeping(int goal, bool sleeping) { goalBoxNetSleeping[goal == 0 ? 0 : 1] = sleeping; }
    double GetLastGoalBoxNetStepUsec(int goal) const { return goalBoxNetLastStepUsec[goal == 0 ? 0 : 1]; }
    bool StepGoalBoxNet(int goal, Vector3 &ballRawPos, Vector3 &ballRawVel,
                        bool ballActive, float dt, bool applyBallFeedback, bool &outTouchedNet);
    void CollectGoalNetCapsules(int goal, std::vector<boxnet::Capsule> &outCapsules) const;

    // Backwards-compatible lab aliases delegating to goalBoxNets[1] (+X goal).
    void SetLabNetEnabled(bool enabled) {
      if (enabled && !goalBoxNets[1].IsBuilt()) {
        BuildGoalNets();
      }
    }
    bool IsLabNetEnabled() const { return goalBoxNets[1].IsBuilt(); }
    void ResetLabNet() {
      if (goalBoxNets[1].IsBuilt()) {
        goalBoxNets[1].Reset();
        goalBoxNetSleeping[1] = true;
      }
    }
    boxnet::BoxNetSim &GetLabBoxNet() { return goalBoxNets[1]; }
    const boxnet::BoxNetSim &GetLabBoxNet() const { return goalBoxNets[1]; }
    void SetLabNetCapsules(const std::vector<boxnet::Capsule> &caps) { labNetCapsules = caps; }
    const std::vector<boxnet::Capsule> &GetLabNetCapsules() const { return labNetCapsules; }
    bool LoadArenaExtraAnim(const std::string &filepath);
    void DebugStartArenaSetPiece(int playerId, e_SetPiece setPiece, const Vector3 &ballPos);
    void DebugSetPlayerLeftFooted(int playerId, bool leftFooted);
    bool DebugIsPlayerLeftFooted(int playerId) const;
    unsigned int GetLastBodyBallCollisionTime_ms() const { return lastBodyBallCollisionTime_ms; }
    const PenaltyDefense &GetPenaltyDefense(int teamID) const { return penaltyDefense[teamID == 1 ? 1 : 0]; }
    bool HasPenaltyDiveAnimStarted(int teamID) const { return penaltyDefense[teamID == 1 ? 1 : 0].diveAnimStarted; }
    void DebugNextShootoutKick();
    void DebugRestartShootout();
    // Host pause options: sun (weather) + kit numbers, mirrored to clients.
    void GetMatchEnvironment(NetMatchEnvironment &environment);
    void BroadcastMatchOptions();
    void RandomizeAdboards(blunted::IntrusivePtr<Node> stadiumNode);
    void UpdateControllerSetup();
    void SpamMessage(const std::string &msg, int time_ms = 3000);
    // Corner notice listing who came off / on. A batch of substitutions applied
    // in one go is shown as a stack of lines (all at once).
    void ShowSubstitutionNotices(const std::vector<std::string> &msgs, int time_ms = 5000);
    int GetScore(int teamID) { return matchData->GetGoalCount(teamID); }
    Ball *GetBall() { return ball; }
    Team *GetTeam(int teamID) { return teams[teamID]; }

    // Runtime substitutions: queue them during play; they take effect at the
    // next restart. Returns false when the team cannot substitute (limit reached
    // or the players are not in a subbable state).
    bool QueueSubstitution(int teamID, int outPlayerID, int inPlayerID);
    // Drop a queued (not yet applied) substitution by the outgoing slot.
    bool CancelSubstitution(int teamID, int outSlot);
    int ApplyPendingSubstitutions();
    const std::vector<Substitution> &GetPendingSubstitutions() const { return pendingSubstitutions; }
    const std::vector<SubstitutionNotice> &GetSubstitutionNotices() const { return substitutionNotices; }
    unsigned long GetSubstitutionNoticeCounter() const { return substitutionNoticeCounter; }
    Player *GetPlayer(int playerID);
    // A player left the pitch (substitution); drop match-level references.
    void OnPlayerLeftPitch(Player *player);
    void GetAllTeamPlayers(int teamID, std::vector<Player*> &players);
    void GetActiveTeamPlayers(int teamID, std::vector<Player*> &players);
    void GetOfficialPlayers(std::vector<PlayerBase*> &players);

    std::shared_ptr<AnimCollection> GetAnimCollection() { return anims; }

    // Remote presentation (thin LAN client): no simulation, poses arrive as
    // snapshots and are replayed through the normal Put pipeline.
    void SetRemotePresentation(bool on) { remotePresentation = on; }
    bool IsRemotePresentation() const { return remotePresentation; }
    void SetLocalPeerId(int id) { localPeerId = id; }
    int GetLocalPeerId() const { return localPeerId; }
    void ResolveRemoteAnimTable(const std::vector<std::string> &names);
    bool HasRemoteAnimTable() const { return remoteAnimTableReady; }
    // Host index order; used by client interpolation for animation loop lengths.
    const std::vector<Animation*> &GetRemoteAnimTable() const { return remoteAnimTable; }
    void CaptureRemoteSnapshot(NetBuffer &buffer);
    void ApplyRemoteSnapshot(NetBuffer &buffer);
    // Same, for a snapshot already decoded by the client's interpolation buffer.
    void ApplyRemoteSnapshot(const Snapshot &snapshot);
    // Host's max client RTT, mirrored in snapshots. The client uses it to delay
    // its input by the same amount the host delays its own.
    int GetRemoteMaxRtt_ms() const { return remoteMaxRtt_ms; }
    // Open-play action charge relayed per team (v28). `slot` indexes
    // Team::GetAllPlayers(); -1 = nobody charging.
    float GetRemoteChargeRatio(int team) const {
        return (team >= 0 && team < 2) ? remoteChargeRatio[team] : 0.0f;
    }
    int GetRemoteChargeSlot(int team) const {
        return (team >= 0 && team < 2) ? remoteChargeSlot[team] : -1;
    }
    // Thin-client relayed Keeper v2 IK & FSM telemetry (v30).
    const keeper_v2::KeeperIkTelemetry *GetRemoteKeeperIk(int teamID) const {
        return (teamID >= 0 && teamID < 2) ? &remoteKeeperIk[teamID] : nullptr;
    }

    // The host's sent-off players (team, database id), relayed in snapshots.
    void SetRemoteRedCards(const std::vector<std::pair<int, int>> &cards) {
        remoteRedCards = cards;
    }
    const std::vector<std::pair<int, int>> &GetRemoteRedCards() const {
        return remoteRedCards;
    }
    // The host's referee prepare state (client never runs the referee).
    void SetRemoteRefereeState(bool active, int setPiece, int team, unsigned long prepareTime_ms) {
        remoteRefereeActive = active;
        remoteRefereeSetPiece = setPiece;
        remoteRefereeTeam = team;
        remoteRefereePrepareTime_ms = prepareTime_ms;
        remoteRefereeStateReady = true;
    }
    bool HasRemoteRefereeState() const { return remoteRefereeStateReady; }
    bool GetRemoteRefereeActive() const { return remoteRefereeActive; }
    int GetRemoteRefereeSetPiece() const { return remoteRefereeSetPiece; }
    int GetRemoteRefereeTeam() const { return remoteRefereeTeam; }
    unsigned long GetRemoteRefereePrepareTime_ms() const { return remoteRefereePrepareTime_ms; }

    const MentalImage *GetMentalImage(int history_ms);
    void UpdateLatestMentalImageBallPredictions();

    void ResetSituation(const Vector3 &focusPos);

    void Pause(bool doPause);
    void SetPauseFromNetwork(bool doPause, bool phaseBreakState) {
      pause = doPause;
      pauseMenuRequested = doPause;
      phaseBreak = doPause && phaseBreakState;
    }
    bool GetPause() { return pause; }
    // True when the game should show the in-game pause menu on this peer (manual
    // or peer-requested pause; not set by automatic goal replays).
    bool GetPauseMenuRequested() const { return pauseMenuRequested; }
    // True from the end of a half until the next resume: both peers show the
    // between-halves screen (not the regular pause menu) while this is set.
    bool IsPhaseBreak() const { return phaseBreak; }
    void SetPhaseBreak(bool value) { phaseBreak = value; }

    // Set-piece taker menu (#30). `...Requested` is a one-shot the menu layer consumes to open the
    // overlay; `...Open` makes HumanController suppress the taker's own input while it is up. Raised
    // locally by the peer whose human controls the taker (host via HumanController, thin client via
    // the snapshot-driven presentation).
    bool GetSetPieceTakerMenuRequested() const { return setPieceTakerMenuRequested; }
    void RequestSetPieceTakerMenu() { if (!IsSetPieceTakerMenuInputBlocked()) setPieceTakerMenuRequested = true; }
    bool IsSetPieceTakerMenuOpen() const { return setPieceTakerMenuOpen; }
    // Gameplay input for the taker is frozen while the overlay is up and until its closing input is
    // released (and drained through any host-side input delay), so it cannot leak into a kick.
    bool IsSetPieceTakerMenuInputBlocked() const { return setPieceTakerMenuOpen || setPieceTakerMenuSwallow; }
    void SetSetPieceTakerMenuOpen(bool open) {
      setPieceTakerMenuOpen = open;
      if (!open) {
        setPieceTakerMenuRequested = false;
        setPieceTakerMenuSwallow = true;
      }
    }
    // Clears the post-close input latch once the local taker's device has released its buttons.
    void UpdateSetPieceTakerMenuRelease();

    // Actual set-piece taker change (#30), host-authoritative. The local menu queues it and Process
    // applies it, so the switch lands inside the simulation phase; a thin client instead ships the
    // chosen squad slot over the input channel (see the remote slot below).
    void RequestSetPieceTaker(Player *player) { pendingSetPieceTaker = player; }
    void SetSetPieceTaker(Player *newTaker);
    void RequestRemoteSetPieceTaker(int slot) { remoteSetPieceTakerSlot = slot; }
    int GetRemoteSetPieceTakerSlot() const { return remoteSetPieceTakerSlot; }
    void ClearRemoteSetPieceTakerSlot() { remoteSetPieceTakerSlot = -1; }

    // Replay skip sync (host broadcasts; clients route through the host).
    bool ConsumeReplayStop();
    void BroadcastReplayStop();
    void SetMatchPhase(e_MatchPhase newMatchPhase);
    e_MatchPhase GetMatchPhase() const { return matchPhase; }

    void StartPlay() { inPlay = true; }
    void StopPlay() { inPlay = false; }
    bool IsInPlay() const { return inPlay; }

    // The set-piece type is the single source of truth: `inSetPiece` is derived
    // (type != None) and is never serialized on its own. Taker identity stays in
    // the RefereeBuffer on the host and arrives via the snapshot on a thin client.
    void StartSetPiece(e_SetPiece setPiece) {
      setPieceType = setPiece;
      lastRestartSetPiece = setPiece;
      touchesSinceRestart = 0;
    }
    void StopSetPiece() {
      setPieceType = e_SetPiece_None;
      // The taker menu is only valid for the live set piece (#30).
      setPieceTakerMenuRequested = false;
      setPieceTakerMenuOpen = false;
      setPieceTakerMenuSwallow = false;
    }
    bool IsInSetPiece() const { return setPieceType != e_SetPiece_None; }
    e_SetPiece GetSetPieceType() const { return setPieceType; }
    Referee *GetReferee() { return referee; }
    Officials *GetOfficials() { return officials; }
    const RefereeBuffer &GetRefereeBuffer() const { return referee->GetBuffer(); };
    // Set-piece presentation carrier (spec §2): roles, phase and HUD state for the local players.
    SetPiecePresentation *GetSetPiecePresentation() { return setPiecePresentation; }

    void SetGoalScored(bool onOff) { if (onOff == false) ballIsInGoal = false; goalScored = onOff; }
    bool IsGoalScored() const { return goalScored; }
    int GetLastGoalTeamID() const { return lastGoalTeamID; }
    Player *GetLastGoalScorer() const { return lastGoalScorer; }
    void SetLastTouchTeamID(int id, e_TouchType touchType = e_TouchType_Intentional_Kicked) { lastTouchTeamIDs[touchType] = id; lastTouchTeamID = id; referee->BallTouched(); }
    void OnPlayerTouch(Player *player, e_TouchType touchType);
    void RecordCard(int teamID, int playerDbId, const std::string &kind);
    const MatchRules &GetMatchRules() const { return matchData->GetMatchRules(); }
    void SetEndedInRegularTime(bool value) { endedInRegularTime = value; }
    bool HasEndedInRegularTime() const { return endedInRegularTime; }
    void MarkExtraTimePlayed() { extraTimePlayed = true; }
    bool WasExtraTimePlayed() const { return extraTimePlayed; }
    void RecordScoreAt90();
    bool HasScoreAt90Recorded() const { return scoreAt90Recorded; }
    int GetScoreAt90(int teamID) const { return (teamID >= 0 && teamID < 2) ? scoreAt90[teamID] : 0; }
    bool IsTieLevel(bool afterExtraTime) const;
    const std::vector<int> &GetStartingDbIds(int teamID) const { return startingDbIds[teamID]; }
    const std::vector<GoalRecord> &GetGoalRecords() const { return goalRecords; }
    const std::vector<CardRecord> &GetCardRecords() const { return cardRecords; }
    const std::vector<SubRecord> &GetSubRecords() const { return subRecords; }
    int GetLastTouchTeamID(e_TouchType touchType) const { return lastTouchTeamIDs[touchType]; }
    int GetLastTouchTeamID() const { return lastTouchTeamID; }
    Team *GetLastTouchTeam(e_TouchType touchType) { if (lastTouchTeamIDs[touchType] != -1) return teams[lastTouchTeamIDs[touchType]]; else return 0; }
    Team *GetLastTouchTeam() { if (lastTouchTeamID != -1) return teams[lastTouchTeamID]; else return teams[0]; }
    Player *GetLastTouchPlayer(e_TouchType touchType) { if (GetLastTouchTeam(touchType)) return GetLastTouchTeam(touchType)->GetLastTouchPlayer(touchType); else return 0; }
    Player *GetLastTouchPlayer() { if (GetLastTouchTeam()) return GetLastTouchTeam()->GetLastTouchPlayer(); else return 0; }
    float GetLastTouchBias(int decay_ms, unsigned long time_ms = 0) { if (GetLastTouchTeam()) return GetLastTouchTeam()->GetLastTouchBias(decay_ms, time_ms); else return 0; }
    bool IsBallInGoal() const { return ballIsInGoal; }

    signed int GetBestPossessionTeamID();
    Player *GetDesignatedPossessionPlayer() { return designatedPossessionPlayer; }
    Player *GetBallRetainer() { return ballRetainer; }
    void SetBallRetainer(Player *retainer) { ballRetainer = retainer; }

    // Goalkeeper layer (spec 2026-09-29 §8, #31). Host-sim state, one per team, next to
    // ballRetainer; possession itself still flows only through SetBallRetainer.
    e_KeeperState GetKeeperState(int teamID) const { return keeperStates[teamID]; }
    // True while the keeper is selectable by the human: holding the ball (Hands) or playing as a
    // field player after a backpass (Outfield). Outside these two cases he stays under AI.
    bool IsKeeperControllable(int teamID) const {
      e_KeeperState state = keeperStates[teamID];
      return state == e_KeeperState_Hands || state == e_KeeperState_Outfield;
    }

    // Keeper distribution (spec 2026-09-29 §8, #32). Host-side: release the ball from the hands so
    // it drops to the keeper's feet under gravity and hand him to the Outfield mode. Used by the
    // "to feet" action, the six-second timeout, and as the drop before a foot clear (the kick then
    // goes through the normal on-ball logic once the ball has settled).
    void KeeperDropToFeet(int teamID);

    // Penalty defense (spec 2026-09-29 §9, #33). Host-sim, per defending team.
    // The synthetic ball point that steers the dive-clip choice (far lunge) for the active lunge.
    bool GetPenaltyDiveClipTarget(int teamID, Vector3 &target);
    // True when the local peer controls `teamID` (host: a human gamer owns one of its players;
    // thin client: the snapshot tagged one of its players with the local peer id). Used for the
    // penalty-keeper highlight (#33).
    bool IsTeamLocallyControlled(int teamID);

    float GetAveragePossessionSide(int time_ms) const { return possessionSideHistory->GetAverage(time_ms); }

    unsigned long GetIterations() const { return iterations.GetData(); }
    unsigned long GetGoalScoredTimer() const { return goalScoredTimer; }

    // On-screen message (goal scorer / referee). Thin clients get it via the
    // snapshot so they can show the same caption as the host.
    const std::string &GetSpamMessage() const { return lastSpamMessage; }
    int GetSpamMessageTime_ms() const { return lastSpamMessageTime_ms; }
    unsigned long GetSpamMessageCounter() const { return spamMessageCounter; }
    unsigned long GetMatchTime_ms() const { return matchTime_ms; }
    // Debug time skip: the bridge pushes the clock to a period boundary so the
    // referee blows the end-of-period whistle on the next processed tick.
    void SetMatchTime_ms(unsigned long time) { matchTime_ms = time; }
    bool IsGameOver() const { return gameOver; }
    unsigned long GetActualTime_ms() const { return actualTime_ms; }

    void BumpActualTime_ms(unsigned long time);

    void ProcessState(EnvState *state);

    void GameOver();

    // ── Penalty shootout (series) ────────────────────────────────────────────────────────────────
    // The referee drives a sequence of penalty set pieces inside e_MatchPhase_Penalties: all kicks at
    // one goal (chosen at series start, random), alternating teams, 5 each then sudden death. The
    // teams' effective sides are reassigned per kick (see Team::GetSide) so the engine's
    // side-relative penalty/keeper geometry faces the series goal. Match clock and match score are
    // frozen; the series keeps its own score. Entry: F3 (debug_force_shootout) or the 120' draw.
    void StartShootout(bool allowFromStoppedPlay = false);
    void ProcessShootout();
    bool IsShootoutActive() const { return shootoutActive; }
    int GetShootoutPhase() const { return (int)shootoutPhase; }
    int GetShootoutScore(int teamID) const { return (teamID >= 0 && teamID < 2) ? shootoutScore[teamID] : 0; }
    // 0 = not taken yet, 1 = scored, 2 = missed (the HUD circles; grows with sudden death).
    int GetShootoutKickResult(int teamID, int index) const;
    int GetShootoutKickCount(int teamID) const {
      return (teamID >= 0 && teamID < 2) ? (int)shootoutKickResults[teamID].size() : 0;
    }
    int GetShootoutLastOutcome() const { return (int)shootoutLastOutcome; }
    int GetShootoutLastOutcomeKickerID() const { return shootoutLastOutcomeKickerID; }
    unsigned long GetShootoutOutcomeCounter() const { return shootoutOutcomeCounter; }
    bool IsShootoutDecisive() const { return shootoutLastDecisive; }
    int GetShootoutWinner() const { return shootoutWinner; }
    bool IsShootoutCelebrating() const { return shootoutPhase == e_ShootoutPhase_DecisiveCelebration; }
    unsigned long GetShootoutCelebrationStart_ms() const { return shootoutPhaseStart_ms; }
    bool IsShootoutEmotionActive() const {
      return shootoutPhase == e_ShootoutPhase_OutcomeHold && shootoutLastOutcome != e_ShootoutOutcome_Goal;
    }
    // The kicker playing the non-decisive save/miss sadness (null otherwise).
    Player *GetShootoutEmotionPlayer() const { return shootoutEmotionPlayer; }
    // Taker or defending keeper while the kick is live; everyone else waits parked for the series.
    bool IsShootoutParticipant(Player *player) const;
    int GetShootoutSideForTeam(int teamID) const {
      return (teamID >= 0 && teamID < 2) ? shootoutTeamSide[teamID] : 1;
    }
    // The series goal in raw C++ space (X = +-pitchHalfW).
    float GetShootoutGoalX() const { return -shootoutAttackSide * pitchHalfW; }
    int GetShootoutTakerTeam() const { return shootoutTakerTeam; }
    // Host/P1 penalty order (our extension, not in the original): the whole
    // active squad can be reordered before StartShootout; the series follows it.
    void PrepareShootoutOrder(int teamID);
    bool SetShootoutOrder(int teamID, const std::vector<int> &playerIDs);
    const std::vector<Player*>& GetShootoutOrder(int teamID) const;
    float GetShootoutPenaltySkill(Player *player) const;
    // True once this team's order was confirmed (SetShootoutOrder), false for
    // a preview built by PrepareShootoutOrder.
    bool IsShootoutOrderPrepared(int teamID) const {
      return teamID >= 0 && teamID <= 1 && shootoutOrderPrepared[teamID];
    }
    // Thin client: mirror the host's confirmed-order flags for the plates.
    void SetShootoutOrderPrepared(int teamID, bool prepared) {
      if (teamID >= 0 && teamID <= 1) shootoutOrderPrepared[teamID] = prepared;
    }
    // 120' draw: the referee parks the series here so the shell can show the
    // order screen; StartShootout (or a P1 confirm) clears it.
    void SetShootoutOrderPending(bool pending) { shootoutOrderPending = pending; }
    bool IsShootoutOrderPending() const { return shootoutOrderPending; }
    // Play a one-off emotion clip on one player (the non-decisive save/miss sadness).
    void TriggerPlayerEmotion(Player *player, int emotionType, int madeGoal);

    void GetCameraParams(float &zoom, float &height, float &fov, float &angleFactor);
    void SetCameraParams(float zoom, float height, float fov, float angleFactor);
    void SetFixedPresentationCamera(const Vector3 &position, float pitch, float fov);

    void UpdateIngameCamera();

    blunted::IntrusivePtr<Camera> GetCamera() { return camera; }
    Vector3 GetPresentationCameraPosition() { return cameraNode->GetDerivedPosition(); }
    Quaternion GetPresentationCameraRotation() { return cameraNode->GetDerivedRotation() * camera->GetRotation(); }
    float GetPresentationCameraFOV() { return camera->GetFOV(); }
    void GetPresentationCameraCapping(float &nearCap, float &farCap) { camera->GetCapping(nearCap, farCap); }
    std::shared_ptr<AnimCollection> GetAnims() { return anims; }

    void Get();
    void Process();
    void SetPresentationClock(bool enabled, unsigned long snapshotTime_ms, unsigned long putTime_ms);
    void PreparePutBuffers();
    void FetchPutBuffers();
    void Put();

    blunted::IntrusivePtr<Node> GetDynamicNode();

    void ApplyReplayFrame(unsigned long replayTime_ms);

    void FollowCamera(Quaternion &orientation, Quaternion &nodeOrientation, Vector3 &position, float &FOV, const Vector3 &targetPosition, float zoom);
    void SetReplayCamera(int camType, const Vector3 &target, float modifierValue);

    // Set-piece camera (spec §4). Stored separately from the live camera so it is a local-only
    // presentation: PreparePutBuffers feeds it to the display, while the live fields keep the normal
    // host camera that is shipped in snapshots (non-owners must not inherit the set-piece view).
    // Writes yaw -> node orientation, pitch -> orientation, position.
    void SetSetPieceCamera(const Vector3 &eye, const Vector3 &lookAt, float fov, float nearCap, float farCap);
    void ClearSetPieceCamera() { setPieceCameraActive = false; }

    void SetAutoUpdateIngameCamera(bool autoUpdate = true) { if (autoUpdate != autoUpdateIngameCamera) { camPos.clear(); autoUpdateIngameCamera = autoUpdate; } }

    // Thin client: use this peer's own camera params instead of the host camera
    // shipped in snapshots (each client may pick its own view).
    void SetRemoteCameraOverride(bool on) { if (on != remoteCameraOverride) { camPos.clear(); remoteCameraOverride = on; } }
    bool GetRemoteCameraOverride() const { return remoteCameraOverride; }

    int GetReplaySize_ms();
    int GetReplayCamCount();

    void ProcessReplayMessages();
    Lockable<ReplayState> replayState;

    MatchData* GetMatchData() { return matchData; }

    float GetMatchDurationFactor() const { return matchDurationFactor; }
    float GetMatchDifficulty() const { return matchDifficulty; }
    void SetMatchDifficulty(float difficulty) { matchDifficulty = difficulty; }

    std::vector<Vector3> &GetAnimPositionCache(Animation *anim) { return animPositionCache.find(anim)->second; }

    void UploadGoalNetting();

    unsigned long GetPreviousProcessTime_ms() { return previousProcessTime_ms; } // always around 10ms, not a very useful function, probably
    unsigned long GetPreviousPreparePutTime_ms() { return previousPreparePutTime_ms; }
    unsigned long GetPreviousPutTime_ms() { return previousPutTime_ms; }
    int GetTimeSincePreviousProcess_ms() { return timeSincePreviousProcess_ms; }
    int GetTimeSincePreviousPreparePut_ms() { return timeSincePreviousPreparePut_ms; }
    int GetTimeSincePreviousPut_ms() { return timeSincePreviousPut_ms; }

    //void AddMissingAnim(const MissingAnim &someAnim);

    // not sure about how signals work in this game at the moment. whole menu/game thing needs a rethink, i guess
    blunted::Signal<void(Match*)> sig_OnMatchPhaseChange;
    blunted::Signal<void(Match*)> sig_OnShortReplayMoment;
    blunted::Signal<void(Match*)> sig_OnExtendedReplayMoment;
    blunted::Signal<void(Match*)> sig_OnGameOver;
    blunted::Signal<void(Match*)> sig_OnCreatedMatch;
    blunted::Signal<void(Match*)> sig_OnExitedMatch;

  protected:
    void UpdateIngameCameraStartEffect();
    void UpdateSetPieceTakerHint();
    void GetReplaySpatials(std::list < blunted::IntrusivePtr<Spatial> > &spatials);
    void CaptureReplayFrame(unsigned long replayTime_ms);
    bool CheckForGoal(signed int side);

    void CalculateBestPossessionTeamID();
    // Advance the per-team keeper state machine (open play only); called once per Process tick.
    void UpdateKeeperState();
    // Penalty defense (spec §9, #33): refresh the defending keepers' active flag and lateral
    // drift each tick; commit the latched dive when the taker touches the ball.
    void UpdatePenaltyDefense();
    void CommitPenaltyDive(int takerTeamID);
    // After the players moved: slide the diving keeper's body at the zone (called post-Process).
    void DrivePenaltyDive();
    // After the slide: resolve the save when the ball reaches the diving keeper.
    void TryPenaltyDiveSave();
    // Nearest active outfield teammate (keeper excluded) to a position; null when there is none.
    Player *GetNearestOutfieldPlayer(int teamID, const Vector3 &position);
    // Collapse queued substitution chains (X->Z + Z->W == X->W, X<->Z cancels).
    void NormalizePendingSubstitutions();
    void CheckHumanoidCollisions();
    void CheckHumanoidCollision(Player *p1, Player *p2, std::vector<PlayerBounce> &p1Bounce, std::vector<PlayerBounce> &p2Bounce);
    void CheckBallCollisions();

    // Procedural goal net (spec §13, #38): build the NetSim soft bodies + their dynamic meshes
    // (once), advance them from the ball pose each tick, and re-upload the vertices.
    void PrepareGoalNetting();
    // Advance the net from the ball's motion over the frame (position delta), so a fast shot that
    // is stopped by the net in one tick still presses it.
    void UpdateGoalNetting();

    // for stuff like animation smoothing, we could need the time elapsed since last Put() and such
    bool externalPresentationClock = false;
    unsigned long externalSnapshotTime_ms = 0;
    unsigned long externalPutTime_ms = 0;
    unsigned long previousProcessTime_ms;
    unsigned long previousPreparePutTime_ms;
    unsigned long previousPutTime_ms;
    int timeSincePreviousProcess_ms;
    int timeSincePreviousPreparePut_ms;
    int timeSincePreviousPut_ms;

    MatchData *matchData;
    Team *teams[2];

    Officials *officials;

    blunted::IntrusivePtr<Node> dynamicNode;

    blunted::IntrusivePtr<Node> cameraNode;
    blunted::IntrusivePtr<Camera> camera;
    blunted::IntrusivePtr<Node> sunNode;

    blunted::IntrusivePtr<Node> stadiumNode;
    blunted::IntrusivePtr<Node> goalsNode;

    // camera user settings
    float cameraUserZoom;
    float cameraUserHeight;
    float cameraUserFOV;
    float cameraUserAngleFactor;

    std::shared_ptr<AnimCollection> anims;

    const std::vector<IHIDevice*> &controllers;

    Ball *ball;

    std::vector<MentalImage*> mentalImages; // [index] == index * 10 ms ago ([0] == now)

    unsigned long messageCaptionRemoveTime_ms;
    bool setPieceTakerHintVisible;
    std::string setPieceTakerHintText;
    static const int substitutionCaptionCount = 6;
    unsigned long substitutionCaptionRemoveTime_ms;
    std::string lastSpamMessage;      // host: last SpamMessage, relayed in snapshots
    int lastSpamMessageTime_ms;
    unsigned long spamMessageCounter;
    unsigned long remoteSpamMessageCounter; // client: last relayed message id

    mutable Lockable<unsigned long> iterations;
    TaskSequenceInfo gameSequenceInfo;
    unsigned long matchTime_ms;
    unsigned long actualTime_ms;
    unsigned long buf_matchTime_ms;
    unsigned long buf_actualTime_ms;
    unsigned long fetchedbuf_matchTime_ms;
    unsigned long fetchedbuf_actualTime_ms;
    unsigned long goalScoredTimer;

    bool pause;
    bool phaseBreak; // between halves/periods until the next resume
    e_MatchPhase matchPhase; // 0 - first half; 1 - second half; 2 - 1st extra time; 3 - 2nd extra time; 4 - penalties
    bool inPlay;
    bool debugRemoveOpponents; // F2 debug: non-human outfield players parked off the pitch
    BallTouchDebugConfig ballTouchDebug;
    LastTouchDebugInfo lastTouchDebug;
    PenaltyDiveDebugConfig penaltyDiveDebug;
    e_SetPiece setPieceType;
    bool goalScored; // true after goal scored, false again after next match state change
    bool ballIsInGoal;
    int lastGoalTeamID;
    Player *lastGoalScorer;
    int lastTouchTeamIDs[e_TouchType_SIZE];
    int lastTouchTeamID;
    signed int bestPossessionTeamID;
    Player *designatedPossessionPlayer;
    Player *ballRetainer;
    e_KeeperState keeperStates[2];
    // Time the keeper caught the ball (start of the Hands state) for the 6-second rule.
    unsigned long keeperHandsStart_ms[2];
    // Time the keeper last put the ball down to his feet (Outfield); a short grace keeps him in
    // Outfield while the ball is still falling (HasPossession flickers false).
    unsigned long keeperDropStart_ms[2];
    // Time the keeper began holding clean unique possession at his feet (used to transfer
    // outfield control smoothly after a clean rush-out interception without stealing 1v1 duels).
    unsigned long keeperCleanFootStart_ms[2];

    // Penalty defense (spec §9, #33), one entry per defending team.
    PenaltyDefense penaltyDefense[2];

    std::vector<Substitution> pendingSubstitutions;
    std::vector<SubstitutionNotice> substitutionNotices;
    unsigned long substitutionNoticeCounter;

    // Thin client: applied substitutions relayed in snapshots. The client runs
    // Team::Substitute for entries it has not applied yet.
    unsigned long remoteSubstitutionCounter;
    int remoteAppliedSubstitutions;

    bool gameOver;
    bool endedInRegularTime = false;
    bool extraTimePlayed = false;
    int scoreAt90[2] = {0, 0};
    bool scoreAt90Recorded = false;

    // Assist & restart touch tracking (host-authoritative).
    Player *lastIntentionalTouchPlayer = nullptr;
    int lastIntentionalTouchTeamID = -1;
    unsigned long lastIntentionalTouchActualTime_ms = 0;
    Player *prevIntentionalTouchPlayer = nullptr;
    int prevIntentionalTouchTeamID = -1;
    unsigned long prevIntentionalTouchActualTime_ms = 0;
    e_SetPiece lastRestartSetPiece = e_SetPiece_None;
    int touchesSinceRestart = 0;

    // Match report telemetry journals.
    std::vector<int> startingDbIds[2];
    std::vector<GoalRecord> goalRecords;
    std::vector<CardRecord> cardRecords;
    std::vector<SubRecord> subRecords;

    blunted::IntrusivePtr<Node> fullbodyNode;
    std::map<Vector3, Vector3> colorCoords;

    ValueHistory<float> *possessionSideHistory;

    bool autoUpdateIngameCamera;

    // camera
    Quaternion cameraOrientation;
    Quaternion cameraNodeOrientation;
    Vector3 cameraNodePosition;
    float cameraFOV;
    float cameraNearCap;
    float cameraFarCap;

    // Local-only set-piece camera (spec §4). Kept apart from the live camera above so snapshots keep
    // carrying the normal host camera; PreparePutBuffers swaps this in for the local display.
    bool setPieceCameraActive;
    Quaternion setPieceCameraOrientation;
    Quaternion setPieceCameraNodeOrientation;
    Vector3 setPieceCameraNodePosition;
    float setPieceCameraFOV;
    float setPieceCameraNearCap;
    float setPieceCameraFarCap;

    TemporalSmoother<Quaternion> buf_cameraOrientation;
    TemporalSmoother<Quaternion> buf_cameraNodeOrientation;
    TemporalSmoother<Vector3> buf_cameraNodePosition;
    TemporalSmoother<float> buf_cameraFOV;
    float buf_cameraNearCap;
    float buf_cameraFarCap;
    Quaternion fetchedbuf_cameraOrientation;
    Quaternion fetchedbuf_cameraNodeOrientation;
    Vector3 fetchedbuf_cameraNodePosition;
    float fetchedbuf_cameraFOV;
    float fetchedbuf_cameraNearCap;
    float fetchedbuf_cameraFarCap;

    int fetchedbuf_timeDelta;

    unsigned int lastBodyBallCollisionTime_ms;

    std::deque<Vector3> camPos; // todo: circular buffer?

    Referee *referee;

    SetPiecePresentation *setPiecePresentation;

    std::shared_ptr<GpfSessionState> sessionState;

    std::shared_ptr<Scene3D> scene3D;

    blunted::IntrusivePtr<Sound> crowd01;
    blunted::IntrusivePtr<Sound> crowd02;

    std::vector<ReplaySpatial*> replay;
    bool nettingHasChanged;

    float excitement;

    Vector3 previousBallPos;

    float matchDurationFactor;

    std::map < Animation*, std::vector<Vector3> > animPositionCache;

    float matchDifficulty;
    bool soloArenaMode = false;
    bool soloArenaHoldTaker = false;
    int soloArenaOpponentId = -1;
    Player *soloArenaForcedTaker = nullptr;

    // C++ Keeper v2 (11v11 default ON when !soloArenaMode, OFF in SoloArenaMode lab)
    bool cppKeeperV2Enabled = true;
    bool cppKeeperV2ExplicitOverride = false;
    std::shared_ptr<keeper_v2::KeeperV2Clips> keeperV2Clips;
    std::unique_ptr<keeper_v2::KeeperV2Controller> teamKeepers[2];
    double lastKeeperV2StepUs = 0.0;
    double lastMatchProcessUs = 0.0;

    // Two-way coupled XPBD goal nets (0 = raw -X / scene +X, 1 = raw +X / scene -X).
    boxnet::BoxNetSim goalBoxNets[2];
    bool goalBoxNetSleeping[2] = {true, true};
    double goalBoxNetLastStepUsec[2] = {0.0, 0.0};
    std::vector<boxnet::Capsule> labNetCapsules;
    // Thin-client presentation ball tracking for teleport-safe local net stepping.
    Vector3 remoteNetPrevBallPos;
    bool remoteNetHasPrevBall = false;
    unsigned long remoteNetPrevTime_ms = 0;

    // ── Penalty shootout state ───────────────────────────────────────────────────────────────────
    void BuildShootoutOrder(int teamID);
    void SetupShootoutKick();
    void ResolveShootoutOutcome(e_ShootoutOutcome outcome);
    int EvaluateShootoutWinner() const;
    void ParkShootoutPlayers();
    Player *GetShootoutDefendingKeeper() const;

    bool shootoutActive;
    e_ShootoutPhase shootoutPhase;
    unsigned long shootoutPhaseStart_ms;
    unsigned long shootoutOutcomeHold_ms;
    int shootoutAttackSide;        // +-1: the attacked goal sits at -shootoutAttackSide * pitchHalfW
    int shootoutTeamSide[2];       // effective side per team for the current kick
    int shootoutScore[2];
    std::vector<int> shootoutKickResults[2]; // appended 1 = scored, 2 = not scored
    int shootoutKickCount[2];
    std::vector<Player*> shootoutOrder[2];   // queue sorted by penalty-taking suitability
    bool shootoutOrderPrepared[2];           // host/P1 reordered the queue before the series
    bool shootoutOrderPending;               // 120' draw parked before the order screen
    int shootoutNext[2];
    int shootoutTakerTeam;
    Player *shootoutTaker;
    Player *shootoutEmotionPlayer;
    e_ShootoutOutcome shootoutLastOutcome;
    int shootoutLastOutcomeKickerID;
    unsigned long shootoutOutcomeCounter;
    bool shootoutLastDecisive;
    int shootoutWinner;
    bool shootoutKeeperTouched;
    unsigned long shootoutStrikeTime_ms;

    // set-piece taker menu (#30)
    bool setPieceTakerMenuRequested;
    bool setPieceTakerMenuOpen;
    bool setPieceTakerMenuSwallow; // input latch: ignore the button that closed the menu until released
    Player *pendingSetPieceTaker;
    int remoteSetPieceTakerSlot; // thin client: chosen taker squad slot, sent via the input channel

    // remote presentation
    bool remotePresentation;
    bool remoteAnimTableReady;
    bool pauseMenuRequested;
    bool extendedReplayFired;
    bool remoteCameraOverride;
    int localPeerId;
    int remoteMaxRtt_ms;
    float remoteChargeRatio[2];
    int remoteChargeSlot[2];
    std::vector<std::pair<int, int>> remoteRedCards;
    bool remoteRefereeStateReady;
    bool remoteRefereeActive;
    int remoteRefereeSetPiece;
    int remoteRefereeTeam;
    unsigned long remoteRefereePrepareTime_ms;
    std::vector<Animation*> remoteAnimTable;
    keeper_v2::KeeperIkTelemetry remoteKeeperIk[2];
};

#endif
