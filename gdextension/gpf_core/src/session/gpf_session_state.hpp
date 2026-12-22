#ifndef _HPP_GPF_SESSION_STATE
#define _HPP_GPF_SESSION_STATE

#include "defines.hpp"
#include "gamedefines.hpp"
#include "net/netmessages.hpp"
#include "types/lockable.hpp"

#include <cstdlib>
#include <string>
#include <vector>

class Match;
class MatchData;
class NetServer;
class NetClient;

struct SideSelection {
  int controllerID = 0;
  SDL_JoystickID joystickID = 0; // stable device key, 0 for keyboard
  int side = 0; // -1, 0, 1
  bool confirmed = false;
};

struct QueuedFixture {
  std::vector<SideSelection> sides;
  std::string teamID1;
  std::string teamID2;
  int team1KitNum = 1;
  int team2KitNum = 2;
  MatchData *matchData = nullptr;
};

class GpfSessionState {
  public:
    GpfSessionState() = default;
    ~GpfSessionState() = default;

    void SetControllerSetup(const std::vector<SideSelection> &sides) {
      queuedFixture.Lock();
      queuedFixture->sides = sides;
      queuedFixture.Unlock();
    }
    std::vector<SideSelection> GetControllerSetup() {
      return queuedFixture.GetData().sides;
    }
    void ClearControllerSetup() {
      queuedFixture.Lock();
      queuedFixture->sides.clear();
      queuedFixture.Unlock();
    }

    void SetTeamIDs(const std::string &id1, const std::string &id2) {
      queuedFixture.Lock();
      queuedFixture->teamID1 = id1;
      queuedFixture->teamID2 = id2;
      queuedFixture.Unlock();
    }
    int GetTeamID(int whichOne) {
      if (whichOne == 0) return atoi(queuedFixture.GetData().teamID1.c_str());
      return atoi(queuedFixture.GetData().teamID2.c_str());
    }

    int GetTeamKitNum(int teamID) {
      if (teamID == 0) return queuedFixture.GetData().team1KitNum;
      return queuedFixture.GetData().team2KitNum;
    }
    void SetTeamKitNum(int teamID, int num) {
      queuedFixture.Lock();
      if (teamID == 0) queuedFixture->team1KitNum = num;
      else queuedFixture->team2KitNum = num;
      queuedFixture.Unlock();
    }

    void SetMatchData(MatchData *matchData) {
      queuedFixture.Lock();
      queuedFixture->matchData = matchData;
      queuedFixture.Unlock();
    }
    MatchData *GetMatchData() {
      return queuedFixture.GetData().matchData;
    }

    void SetNetServer(boost::shared_ptr<NetServer> server) { netServer = server; }
    boost::shared_ptr<NetServer> GetNetServer() { return netServer; }
    void SetNetClient(boost::shared_ptr<NetClient> client) { netClient = client; }
    boost::shared_ptr<NetClient> GetNetClient() { return netClient; }

    unsigned int GetPlanRevision(int side) const {
      return (side == 0 || side == 1) ? planRevision[side] : 0;
    }
    void BumpPlanRevision(int side) {
      if (side == 0 || side == 1) planRevision[side]++;
    }

    void CommitPlanFromHost(int side, const std::vector<NetPlanOp> &ops);
    void CommitPlanLocal(int side, const std::vector<NetPlanOp> &ops);
    void ProcessNetworkPlanEditsNow() { ProcessNetworkPlanEdits(); }

  protected:
    void ProcessNetworkPlanEdits();
    void ApplyPlanSwap(int side, int dbA, int dbB);
    void ApplyPlanScheme(int side, int scheme);
    void ApplyPlanRole(int side, int role, int slot);
    void ApplyPlanCommit(int side, const std::vector<NetPlanOp> &ops, bool broadcast);
    bool PlayerOwnsSide(uint32_t playerId, int side);

    unsigned int planRevision[2] = {0, 0};
    blunted::Lockable<QueuedFixture> queuedFixture;
    boost::shared_ptr<NetServer> netServer;
    boost::shared_ptr<NetClient> netClient;
};

#endif
