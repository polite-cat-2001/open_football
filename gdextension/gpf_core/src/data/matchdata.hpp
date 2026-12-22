// written by bastiaan konings schuiling 2008 - 2015
// this work is public domain. the code is undocumented, scruffy, untested, and should generally not be used for anything important.
// i do not offer support, so don't ask. to be used for inspiration :)

#ifndef _HPP_MATCHDATA
#define _HPP_MATCHDATA

#include "defines.hpp"

#include "../gamedefines.hpp"

#include "teamdata.hpp"

struct MatchRules {
  bool strictRules = false;          // false = legacy Quick Match (choice at 90')
  bool allowDraw = true;             // true = draw at 90' ends match
  int tiebreakMethod = 0;            // 0 = none, 1 = extra_time_pens, 2 = pens
  bool isSecondLeg = false;
  int leg1Home = 0;                  // team0 goals in leg 1 (away)
  int leg1Away = 0;                  // team1 goals in leg 1 (home)
  bool awayGoals = false;
  bool awayGoalsExtraTime = true;
};

class MatchData {

  public:
    // Build from a fully materialised match package (no database access).
    MatchData(const TeamDataRaw &team1, const TeamDataRaw &team2);
    virtual ~MatchData();

    TeamData *GetTeamData(int id) { return teamData[id]; }

    // Designated roles (captain / set-piece takers), stored by squad slot so the
    // same value is valid pre-match (TeamData slot) and in-match (Team slot) and
    // can be relayed over the network without depending on process-global player
    // ids. Lives with the match data so pre-match plan edits survive into the
    // Match; -1 means unset (fall back to the automatic / best-suited choice).
    void SetRolePlayer(int teamID, e_TeamRole role, int slot) { rolePlayers[teamID][role] = slot; }
    int GetRolePlayer(int teamID, e_TeamRole role) const { return rolePlayers[teamID][role]; }

    int GetGoalCount(int id) { return goalCount[id]; }
    void SetGoalCount(int id, int amount) { goalCount[id] = amount; }
    void AddPossessionTime_10ms(int teamID);
    unsigned long GetPossessionTime_ms(int teamID) { return possessionTime_ms[teamID]; }
    float GetPossessionFactor_60seconds() { return possession60seconds / 60.0f * 0.5f + 0.5f; } // REMEMBER THESE ARE IRL INGAME SECONDS (because, I guess the tactics should be based on irl possession time instead of gametime? not sure yet, think about this)
    void AddShot(int teamID) { shots[teamID] += 1; }
    int GetShots(int teamID) { return shots[teamID]; }

    void SetMatchRules(const MatchRules &value) { rules = value; }
    const MatchRules &GetMatchRules() const { return rules; }

  protected:
    void Init();

    TeamData *teamData[2];

    int rolePlayers[2][e_TeamRole_SIZE];

    int goalCount[2];

    unsigned long possessionTime_ms[2];
    float possession60seconds; // -600 to 600 for possession of team 1 / 2 respectively
    int shots[2];
    MatchRules rules;

};

#endif
