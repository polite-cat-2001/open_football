// written by bastiaan konings schuiling 2008 - 2015
// this work is public domain. the code is undocumented, scruffy, untested, and should generally not be used for anything important.
// i do not offer support, so don't ask. to be used for inspiration :)

#ifndef _HPP_PLAYERDATA
#define _HPP_PLAYERDATA

#include "defines.hpp"

#include "../gamedefines.hpp"
#include "../utils.hpp"

#include "base/properties.hpp"

#include <map>

// Raw database fields of a player. This is the serializable representation used
// to stream a match setup from the host to clients (no database needed client-side).
struct PlayerDataRaw {
  int databaseID = 0;
  int tmId = 0; // Transfermarkt id; keys the player photo (databases/default/faces)
  std::string firstName;
  std::string lastName;
  std::string roleString;
  std::string profileXml;
  float baseStat = 0.0f;
  int age = 15;
  int skinColor = 1;
  std::string hairStyle = "short01";
  std::string hairColor = "darkblonde";
  float height = 1.8f;
  // Preferred kicking foot: 0 = right (default when the DB has no data), 1 = left.
  int strongFoot = 0;
  // Final (age-adjusted) stats computed by the shell. When non-empty the
  // receiving side uses them instead of recalculating from profileXml/baseStat/
  // age, so the match package is authoritative. Empty = derive from the profile
  // (database path).
  std::map<std::string, float> stats;
  // Starting match condition (0.05..1.0; default 1.0 preserves Quick Match).
  float initialFatigue = 1.0f;
  // Unavailable in career (injured/suspended): kept in reserve tail, blocked from swaps/subs.
  bool blocked = false;
};

class PlayerData {

  public:
    PlayerData(const PlayerDataRaw &raw);
    PlayerData();
    virtual ~PlayerData();

    std::string GetFirstName() const { return raw.firstName; }
    // Some players (Transfermarkt data) have no surname and are known by a single
    // name; fall back to it so captions/menus never show an empty string.
    std::string GetLastName() const { return raw.lastName.empty() ? raw.firstName : raw.lastName; }
    int GetDatabaseID() const { return databaseID; }
    const std::vector<e_PlayerRole> &GetRoles() const;

    float GetStat(const char *name);
    void SetStat(const char *name, float value) { stats.Set(name, value); }

    int GetSkinColor() { return raw.skinColor; }
    std::string GetHairStyle() { return raw.hairStyle; }
    std::string GetHairColor() { return raw.hairColor; }
    float GetHeight() { return raw.height; }
    // Preferred kicking foot: true == left-footed. Players without data (strong_foot absent or
    // empty in the DB) are treated as right-footed.
    bool IsLeftFooted() const { return raw.strongFoot == 1; }
    void SetLeftFooted(bool leftFooted) { raw.strongFoot = leftFooted ? 1 : 0; }

    const PlayerDataRaw &GetRaw() const { return raw; }
    bool IsBlocked() const { return raw.blocked; }

  protected:
    void Init();

    int databaseID;
    PlayerDataRaw raw;
    std::vector<e_PlayerRole> roles;

    Properties stats;

};

#endif
