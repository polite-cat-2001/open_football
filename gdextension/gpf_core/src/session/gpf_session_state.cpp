#include "gpf_session_state.hpp"

#include "data/matchdata.hpp"
#include "data/tacticschemes.hpp"
#include "data/teamdata.hpp"
#include "gametask.hpp"
#include "main.hpp"
#include "net/netclient.hpp"
#include "net/netserver.hpp"
#include "onthepitch/match.hpp"
#include "onthepitch/player/player.hpp"
#include "onthepitch/team.hpp"

bool GpfSessionState::PlayerOwnsSide(uint32_t playerId, int side) {
  NetLobbyState state;
  if (netServer) state = netServer->GetLobbyState();
  else if (netClient) state = netClient->GetLobbyState();
  else return false;

  for (unsigned int i = 0; i < state.players.size(); i++) {
    if (state.players.at(i).id != playerId) continue;
    return (side == 0 && state.players.at(i).side == e_NetSide_Home) ||
           (side == 1 && state.players.at(i).side == e_NetSide_Away);
  }
  return false;
}

bool GpfSessionState::ApplyPlanSwap(int side, int dbA, int dbB) {
  if (side < 0 || side > 1 || dbA < 0 || dbB < 0 || dbA == dbB) return false;
  Match *match = GetGameTask() ? GetGameTask()->GetMatch() : 0;
  if (match) {
    Team *team = match->GetTeam(side);
    if (!team) return false;
    Player *first = 0;
    Player *second = 0;
    const std::vector<Player*> &all = team->GetAllPlayers();
    for (unsigned int i = 0; i < all.size(); i++) {
      Player *player = all.at(i);
      if (!player) continue;
      if (player->GetPlayerData()->GetDatabaseID() == dbA) first = player;
      if (player->GetPlayerData()->GetDatabaseID() == dbB) second = player;
    }
    if (!first || !second || !first->IsActive() || !second->IsActive()) return false;
    if (first->GetPlayerData()->IsBlocked() || second->GetPlayerData()->IsBlocked()) return false;
    const FormationEntry firstEntry = team->GetFormationEntry(first->GetID());
    const FormationEntry secondEntry = team->GetFormationEntry(second->GetID());
    team->SetRuntimeFormationEntry(first->GetID(), secondEntry);
    team->SetRuntimeFormationEntry(second->GetID(), firstEntry);
    BumpPlanRevision(side);
    return true;
  }
  MatchData *matchData = GetMatchData();
  if (!matchData) return false;
  TeamData *teamData = matchData->GetTeamData(side);
  if (!teamData) return false;
  if (!teamData->SwitchPlayers(dbA, dbB)) return false;
  BumpPlanRevision(side);
  return true;
}

void GpfSessionState::ApplyPlanScheme(int side, int scheme) {
  Match *match = GetGameTask() ? GetGameTask()->GetMatch() : 0;
  if (match) {
    Team *team = match->GetTeam(side);
    if (!team) return;
    ApplySchemeToTeam(team, scheme);
  } else {
    MatchData *matchData = GetMatchData();
    TeamData *teamData = matchData ? matchData->GetTeamData(side) : 0;
    if (!teamData) return;
    ApplySchemeToTeamData(teamData, scheme);
  }
  BumpPlanRevision(side);
}

void GpfSessionState::ApplyPlanRole(int side, int role, int slot) {
  if (side < 0 || side > 1) return;
  if (role < 0 || role >= e_TeamRole_SIZE) return;
  Match *match = GetGameTask() ? GetGameTask()->GetMatch() : 0;
  if (match) {
    Team *team = match->GetTeam(side);
    if (!team) return;
    team->SetRolePlayer((e_TeamRole)role, slot);
  } else {
    MatchData *matchData = GetMatchData();
    if (!matchData) return;
    matchData->SetRolePlayer(side, (e_TeamRole)role, slot);
  }
  BumpPlanRevision(side);
}

void GpfSessionState::ApplyPlanCommit(int side, const std::vector<NetPlanOp> &ops, bool broadcast) {
  if (side < 0 || side > 1) return;
  Match *match = GetGameTask() ? GetGameTask()->GetMatch() : 0;
  for (unsigned int i = 0; i < ops.size(); i++) {
    const NetPlanOp &op = ops.at(i);
    if (op.type == e_NetPlanOp_Swap) {
      if (ApplyPlanSwap(side, op.a, op.b) && broadcast && netServer) {
        NetPlanSwap swap;
        swap.side = side;
        swap.dbA = op.a;
        swap.dbB = op.b;
        netServer->BroadcastPlanSwap(swap);
      }
    } else if (op.type == e_NetPlanOp_Scheme) {
      ApplyPlanScheme(side, op.a);
      if (broadcast && netServer) {
        NetPlanScheme scheme;
        scheme.side = side;
        scheme.scheme = op.a;
        netServer->BroadcastPlanScheme(scheme);
      }
    } else if (op.type == e_NetPlanOp_Role) {
      if (op.b >= 0) {
        if (match) {
          Team *team = match->GetTeam(side);
          const std::vector<Player*> &all = team ? team->GetAllPlayers() : std::vector<Player*>{};
          if (op.b < (int)all.size() && all.at(op.b) && all.at(op.b)->GetPlayerData()->IsBlocked()) continue;
        } else {
          MatchData *md = GetMatchData();
          TeamData *td = md ? md->GetTeamData(side) : 0;
          if (td && op.b < td->GetPlayerNum() && td->GetPlayerData(op.b)->IsBlocked()) continue;
        }
      }
      ApplyPlanRole(side, op.a, op.b);
      if (broadcast && netServer) {
        NetPlanRole role;
        role.side = side;
        role.role = op.a;
        role.slot = op.b;
        netServer->BroadcastPlanRole(role);
      }
    } else if (op.type == e_NetPlanOp_Sub) {
      if (!match) continue;
      Team *team = match->GetTeam(side);
      if (!team) continue;
      const std::vector<Player*> &all = team->GetAllPlayers();
      if (op.a < 0 || op.a >= (int)all.size() || op.b < 0 || op.b >= (int)all.size()) continue;
      if (all.at(op.a)->GetPlayerData()->IsBlocked() || all.at(op.b)->GetPlayerData()->IsBlocked()) continue;
      match->QueueSubstitution(side, all.at(op.a)->GetID(), all.at(op.b)->GetID());
    } else if (op.type == e_NetPlanOp_CancelSub) {
      if (match) match->CancelSubstitution(side, op.a);
    }
  }
}

void GpfSessionState::CommitPlanFromHost(int side, const std::vector<NetPlanOp> &ops) {
  if (!PlayerOwnsSide(0, side)) return;
  ApplyPlanCommit(side, ops, true);
}

void GpfSessionState::CommitPlanLocal(int side, const std::vector<NetPlanOp> &ops) {
  ApplyPlanCommit(side, ops, false);
}

void GpfSessionState::ProcessNetworkPlanEdits() {
  if (netServer) {
    NetPlanSwapRequest request;
    while (netServer->ConsumePlanSwapRequest(request)) {
      if (!PlayerOwnsSide(request.playerId, request.side)) continue;
      if (!ApplyPlanSwap(request.side, request.dbA, request.dbB)) continue;
      NetPlanSwap swap;
      swap.side = request.side;
      swap.dbA = request.dbA;
      swap.dbB = request.dbB;
      netServer->BroadcastPlanSwap(swap);
    }
    NetPlanSchemeRequest schemeRequest;
    while (netServer->ConsumePlanSchemeRequest(schemeRequest)) {
      if (!PlayerOwnsSide(schemeRequest.playerId, schemeRequest.side)) continue;
      ApplyPlanScheme(schemeRequest.side, schemeRequest.scheme);
      NetPlanScheme scheme;
      scheme.side = schemeRequest.side;
      scheme.scheme = schemeRequest.scheme;
      netServer->BroadcastPlanScheme(scheme);
    }
    NetPlanRoleRequest roleRequest;
    while (netServer->ConsumePlanRoleRequest(roleRequest)) {
      if (!PlayerOwnsSide(roleRequest.playerId, roleRequest.side)) continue;
      ApplyPlanRole(roleRequest.side, roleRequest.role, roleRequest.slot);
      NetPlanRole role;
      role.side = roleRequest.side;
      role.role = roleRequest.role;
      role.slot = roleRequest.slot;
      netServer->BroadcastPlanRole(role);
    }
    NetPlanCommitRequest commitRequest;
    while (netServer->ConsumePlanCommit(commitRequest)) {
      if (!PlayerOwnsSide(commitRequest.playerId, commitRequest.commit.side)) continue;
      ApplyPlanCommit(commitRequest.commit.side, commitRequest.commit.ops, true);
    }
  } else if (netClient) {
    NetPlanSwap swap;
    while (netClient->ConsumePlanSwap(swap)) ApplyPlanSwap(swap.side, swap.dbA, swap.dbB);
    NetPlanScheme scheme;
    while (netClient->ConsumePlanScheme(scheme)) ApplyPlanScheme(scheme.side, scheme.scheme);
    NetPlanRole role;
    while (netClient->ConsumePlanRole(role)) ApplyPlanRole(role.side, role.role, role.slot);
  }
}
