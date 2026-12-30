// written by bastiaan konings schuiling 2008 - 2015
// this work is public domain. the code is undocumented, scruffy, untested, and should generally not be used for anything important.
// i do not offer support, so don't ask. to be used for inspiration :)

#ifndef _HPP_REFEREE
#define _HPP_REFEREE

#include "defines.hpp"
#include "../gamedefines.hpp"

#include "scene/scene3d/scene3d.hpp"
#include "scene/objects/sound.hpp"

using namespace blunted;

class Match;

struct RefereeBuffer {
  bool active;
  e_SetPiece desiredSetPiece;
  signed int teamID;
  unsigned long stopTime;
  unsigned long prepareTime;
  unsigned long startTime;
  Vector3 restartPos;
  Player *taker;
  bool endPhase;
};

struct Foul {
  Player *foulPlayer;
  Player *foulVictim;
  int foulType; // 0: nothing, 1: foul, 2: yellow, 3: red
  bool advantage;
  unsigned long foulTime;
  Vector3 foulPosition;
  bool hasBeenProcessed;
};

class Referee {

  public:
    Referee(Match *match);
    virtual ~Referee();

    void Process();

    void PrepareSetPiece(e_SetPiece setPiece);
    void ClearFreeKickLane();

    // Debug activation for manual testing (spec §11). Forces a set piece for the given team using
    // the normal timing (stop play, prepareTime, then the whistle at startTime); the taker, and the
    // human's control of it, come from the normal set-piece flow (TeamAIController::PrepareSetPiece
    // + Team::UpdateSwitch). Caller must ensure a clean play state.
    // The shootout passes its own (shorter) delays and allowInShootout=true; the series also forces
    // the queue taker through SetShootoutForcedTaker().
    void DebugForceSetPiece(e_SetPiece setPiece, int teamID, const Vector3 &restartPos,
                            unsigned long prepareDelay_ms = 2000, unsigned long whistleDelay_ms = 2000,
                            bool allowInShootout = false);
    // Arena 1v1 sandbox: immediately lay out & activate a Penalty or Free Kick with zero referee delay.
    void StartImmediateArenaSetPiece(e_SetPiece setPiece, int teamID, const Vector3 &restartPos);

    // Shootout support: the taker the series wants for the next kick (handed to the team controller
    // as a forced taker at prepare time), and a way to drop a pending phase-end kickoff buffer when
    // the series takes over at the 120' draw.
    void SetShootoutForcedTaker(Player *taker) { shootoutForcedTaker = taker; }
    void ResetBufferForShootout() { buffer.active = false; buffer.endPhase = false; buffer.taker = 0; }

    const RefereeBuffer &GetBuffer() const { return buffer; };

    // Change the actual taker of the live set piece (#30); the referee only reads it for the end
    // condition (taker->TouchAnim()), so the menu can hand the set piece to another player.
    void SetTaker(Player *taker) { buffer.taker = taker; }

    void AlterSetPiecePrepareTime(unsigned long newTime_ms);

    void BallTouched();
    void TripNotice(Player *tripee, Player *tripper, int tackleType); // 1 == standing tackle resulting in little trip, 2 == standing tackle resulting in fall, 3 == sliding tackle
    bool CheckFoul();

    Player *GetCurrentFoulPlayer() { return foul.foulPlayer; }
    int GetCurrentFoulType() { return foul.foulType; }

  protected:
    Match *match;

    std::shared_ptr<Scene3D> scene3D;

    RefereeBuffer buffer;

    // Penalty shootout: the taker forced into the next set-piece layout (see Match::StartShootout).
    Player *shootoutForcedTaker;

    int afterSetPieceRelaxTime_ms; // throw-ins cause immediate new throw-ins, because ball is still outside the lines at the moment of throwing ;)

    std::map<Player*, Vector3> offsidePlayers; // player, position at time of touch

    Foul foul;

    blunted::IntrusivePtr<Sound> whistle[4]; // 0: short, 1: long, 2: half time, 3: full time

};

#endif
