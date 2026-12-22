// written by bastiaan konings schuiling 2008 - 2015
// this work is public domain. the code is undocumented, scruffy, untested, and should generally not be used for anything important.
// i do not offer support, so don't ask. to be used for inspiration :)

#include "team.hpp"

#include "match.hpp"

#include "../gamedefines.hpp"
#include "../utils.hpp"
#include "../main.hpp"

#include "AIsupport/AIfunctions.hpp"

#include "managers/resourcemanagerpool.hpp"

Team::Team(int id, Match *match, TeamData *teamData) : id(id), match(match), teamData(teamData) {
  assert(id == 0 || id == 1);
  assert(teamData->GetPlayerNum() >= playerNum); // does team have enough players?

  teamNode = boost::intrusive_ptr<Node>(new Node("team node #" + int_to_str(id)));
  teamNode->SetLocalMode(e_LocalMode_Absolute);
  match->GetDynamicNode()->AddNode(teamNode);

  teamController = new TeamAIController(this);

  timeNeededToGetToBall_ms = 100;
  hasPossession = false;

  teamPossessionAmount = 1.0;
  fadingTeamPossessionAmount = 1.0;

  for (unsigned int i = 0; i < e_TouchType_SIZE; i++) {
    lastTouchPlayers[i] = 0;
  }
  lastTouchPlayer = 0;
  lastTouchType = e_TouchType_None;

  substitutionCount = 0;
  colorCoords = 0;
}

Team::~Team() {
}

void Team::Exit() {

  Hide2D();

  for (unsigned int i = 0; i < humanGamers.size(); i++) {
    delete humanGamers.at(i);
  }
  for (unsigned int i = 0; i < players.size(); i++) {
    delete players.at(i);
  }

  delete teamController;

  playerNode->Exit();
  playerNode.reset();

  match->GetDynamicNode()->DeleteNode(teamNode);
}

void Team::InitPlayers(boost::intrusive_ptr<Node> fullbodyNode, std::map<Vector3, Vector3> &colorCoords) {

  this->fullbodyNode = fullbodyNode;
  this->colorCoords = &colorCoords;

  // first, load 1 instance of a player

  Log(e_Notice, "Team", "InitPlayers", "Loading player template instance");

  ObjectLoader loader;
  playerNode = loader.LoadObject(GetScene3D(), "media/objects/players/player.object");
  playerNode->SetName("player");
  playerNode->SetLocalMode(e_LocalMode_Absolute);

  activePlayerCount = playerNum;
  kitNumber = GetSessionState()->GetTeamKitNum(GetID());

  Log(e_Notice, "Team", "Team", "Creating players");

  // load all players in the team, even the players who sit on the bench. aww.
  for (int i = 0; i < (signed int)teamData->GetPlayerNum(); i++) {
    PlayerData *playerData = teamData->GetPlayerData(i);
    Player *player = new Player(this, playerData);
    players.push_back(player);

    if (i < activePlayerCount) {
      // activate playerCount players (the starting eleven, usually)
      ActivatePlayer(player);
    }
  }

  designatedTeamPossessionPlayer = players.at(0);
  if (!designatedTeamPossessionPlayer->IsActive()) {
    for (unsigned int i = 0; i < players.size(); i++) {
      if (players.at(i)->IsActive()) {
        designatedTeamPossessionPlayer = players.at(i);
        break;
      }
    }
  }

}

void Team::ActivatePlayer(Player *player) {
  std::string kitFilename;
  if (GetFormationEntry(player->GetID()).role != e_PlayerRole_GK) {
    // Use the live kit number: SetKitNumber may have changed it mid-match, and a
    // substituted-in player must wear the same kit as the rest of the team.
    std::string kitNumberString = int_to_str(kitNumber);
    if (kitNumberString.size() < 2) kitNumberString = "0" + kitNumberString;
    kitFilename = GetTeamData()->GetKitUrl() + "_kit_" + kitNumberString + ".png";
    if (!boost::filesystem::exists(kitFilename)) kitFilename = (GetID() == 0) ? "media/textures/almost_white.png" : "media/textures/almost_black.png";
  } else {
    kitFilename = "media/objects/players/textures/goalie_kit.png";
  }
  kit = ResourceManagerPool::GetInstance().GetManager<Surface>(e_ResourceType_Surface)->Fetch(kitFilename);
  player->Activate(playerNode, fullbodyNode, *colorCoords, kit, match->GetAnimCollection());
}

signed int Team::GetSide() {
  // Penalty shootout: all kicks are taken at one goal, so the series reassigns each team a side
  // whose defended goal is the series goal (the defending keeper must stand there). Everything
  // side-relative — penalty aim/target, set-piece camera, keeper AI/box clamp, dive zones, goal
  // detection — then lines up with that goal without any local mirroring.
  if (match != 0 && match->IsShootoutActive()) return match->GetShootoutSideForTeam(id);

  signed int side;
  if (id == 0) side = -1;
  if (id == 1) side = 1;

  // -1 == left, 1 == right
  e_MatchPhase phase = match->GetMatchPhase();
  if (phase == e_MatchPhase_2ndHalf || phase == e_MatchPhase_2ndExtraTime) side *= -1;

  return side;
}

Player *Team::GetPlayer(int player_id) {
  for (int i = 0; i < (signed int)players.size(); i++) {
    if (players.at(i)->GetID() == player_id) {
      return players.at(i);
    }
  }

  // id not found
  return 0;
}

int Team::GetPlayerSlot(int playerID) {
  for (int i = 0; i < (signed int)players.size(); i++) {
    if (players.at(i)->GetID() == playerID) return i;
  }
  return -1;
}

PlayerData *Team::GetPlayerData(int playerID) {
  for (int i = 0; i < (signed int)players.size(); i++) {
    if (players.at(i)->GetID() == playerID) {
      return teamData->GetPlayerData(i);
    }
  }

  assert(1 == 2);
  return 0;
}

FormationEntry Team::GetFormationEntry(int playerID) {
  // Substituted-in players have no slot in teamData's starting formation; they
  // inherit the outgoing player's role/position (see Substitute()).
  std::map<int, FormationEntry>::iterator overrideIter = runtimeFormation.find(playerID);
  if (overrideIter != runtimeFormation.end()) return overrideIter->second;

  for (int i = 0; i < (signed int)players.size(); i++) {
    if (players.at(i)->GetID() == playerID) {
      return teamData->GetFormationEntry(i);
    }
  }

  assert(1 == 2);
  FormationEntry fail;
  return fail;
}

bool Team::Substitute(int outPlayerID, int inPlayerID) {
  if (!CanSubstitute()) return false;
  if (outPlayerID == inPlayerID) return false;

  Player *out = GetPlayer(outPlayerID);
  Player *in = GetPlayer(inPlayerID);
  if (!out || !in) return false;
  if (!out->IsActive() || in->IsActive()) return false;
  if (leftPitch.count(inPlayerID)) return false; // already went off

  // The incoming player takes over the outgoing player's role and position.
  runtimeFormation[inPlayerID] = GetFormationEntry(outPlayerID);

  ActivatePlayer(in);
  out->Deactivate();
  leftPitch.insert(outPlayerID); // can never return

  // Drop references to the player that just left the pitch so nothing acts on
  // an inactive (controller-less) player.
  if (designatedTeamPossessionPlayer == out) {
    std::vector<Player*> active;
    GetActivePlayers(active);
    designatedTeamPossessionPlayer = active.empty() ? 0 : active.front();
  }
  for (int i = 0; i < e_TouchType_SIZE; i++) if (lastTouchPlayers[i] == out) lastTouchPlayers[i] = 0;
  if (lastTouchPlayer == out) lastTouchPlayer = 0;
  match->OnPlayerLeftPitch(out);

  substitutionCount++;
  return true;
}

bool Team::HasLeftPitch(int playerID) const {
  return leftPitch.count(playerID) > 0;
}

void Team::MarkPlayerLeftPitch(int playerID) {
  leftPitch.insert(playerID);
}

void Team::SetRolePlayer(e_TeamRole role, int slot) {
  if (role < 0 || role >= e_TeamRole_SIZE) return;
  match->GetMatchData()->SetRolePlayer(GetID(), role, slot);
}

int Team::SuggestRoleSlot(e_TeamRole role) {
  int best = -1;
  float bestScore = -1e9f;
  for (unsigned int i = 0; i < players.size(); i++) {
    if (!players.at(i)->IsActive()) continue;
    if (GetFormationEntry(players.at(i)->GetID()).role == e_PlayerRole_GK) continue;
    float score = TeamRoleSuitability(role, teamData->GetPlayerData(i));
    if (score > bestScore) { bestScore = score; best = (int)i; }
  }
  return best;
}

int Team::GetRoleSlot(e_TeamRole role) {
  if (role < 0 || role >= e_TeamRole_SIZE) return -1;
  int slot = match->GetMatchData()->GetRolePlayer(GetID(), role);
  if (slot >= 0 && slot < (signed int)players.size() && players.at(slot)->IsActive()) return slot;
  return SuggestRoleSlot(role);
}

Player *Team::GetRolePlayer(e_TeamRole role) {
  int slot = GetRoleSlot(role);
  if (slot < 0 || slot >= (signed int)players.size()) return 0;
  return players.at(slot);
}

void Team::SetFormationEntry(int playerID, FormationEntry entry) {
  for (int i = 0; i < (signed int)players.size(); i++) {
    if (players.at(i)->GetID() == playerID) {
      teamData->SetFormationEntry(i, entry);
    }
  }
}

void Team::SetRuntimeFormationEntry(int playerID, FormationEntry entry) {
  runtimeFormation[playerID] = entry;
}

void Team::GetActivePlayers(std::vector<Player*> &activePlayers) {
  for (auto player : players) {
    if (player->IsActive()) activePlayers.push_back(player);
  }
}

IHIDevice *Team::GetHumanGamerDevice(int index) const {
  if (index < 0 || index >= (signed int)humanGamers.size()) return 0;
  return humanGamers.at(index)->GetHIDevice();
}

e_PlayerColor Team::GetHumanGamerColor(int index) const {
  if (index < 0 || index >= (signed int)humanGamers.size()) return e_PlayerColor_Default;
  return humanGamers.at(index)->GetPlayerColor();
}

void Team::AddHumanGamer(IHIDevice *hid, e_PlayerColor color) {
  HumanGamer *humanGamer = new HumanGamer(this, hid, color);

  humanGamers.push_back(humanGamer);

  humanGamer->SetSelectedPlayerID(AI_GetClosestPlayer(this, match->GetBall()->Predict(0).Get2D(), true)->GetID());

  switchPriority.push_back(humanGamers.size() - 1);
  designatedTeamPossessionPlayer = AI_GetClosestPlayer(this, match->GetBall()->Predict(0).Get2D(), false);
}

void Team::DeleteHumanGamers() {
  for (unsigned int i = 0; i < humanGamers.size(); i++) {
    delete humanGamers.at(i);
  }
  humanGamers.clear();
  switchPriority.clear();
}

e_PlayerColor Team::GetPlayerColor(int playerID) {
  for (unsigned int h = 0; h < humanGamers.size(); h++) {
    if (humanGamers.at(h)->GetSelectedPlayerID() == playerID) return humanGamers.at(h)->GetPlayerColor();
  }
  return e_PlayerColor_Default;
}

bool Team::IsHumanControlled(int playerID) {
  for (unsigned int h = 0; h < humanGamers.size(); h++) {
    if (humanGamers.at(h)->GetSelectedPlayerID() == playerID) return true;
  }
  return false;
}

int Team::GetControllingPeerId(int playerID) {
  for (unsigned int h = 0; h < humanGamers.size(); h++) {
    if (humanGamers.at(h)->GetSelectedPlayerID() == playerID) return (int)humanGamers.at(h)->GetOwnerId();
  }
  return -1;
}

bool Team::HasPossession() const {
  return hasPossession;
}

bool Team::HasUniquePossession() const {
  return HasPossession() && !match->GetTeam(abs(id - 1))->HasPossession();
}

int Team::GetTimeNeededToGetToBall_ms() const {
  return timeNeededToGetToBall_ms;
}

signed int Team::GetBestPossessionPlayerID() {
  return GetBestPossessionPlayer()->GetID();
}

Player *Team::GetBestPossessionPlayer() {
  int bestTime_ms = 10000000;
  Player *bestPlayer = 0;
  for (unsigned int i = 0; i < players.size(); i++) {
    if (players.at(i)->IsActive()) {
      int time_ms = players.at(i)->GetTimeNeededToGetToBall_ms();
      if (time_ms < bestTime_ms) {
        bestTime_ms = time_ms;
        bestPlayer = players.at(i);
      }
    }
  }

  assert(bestPlayer);

  return bestPlayer;
}

float Team::GetTeamPossessionAmount() const {
  return teamPossessionAmount;
}

float Team::GetFadingTeamPossessionAmount() const {
  return fadingTeamPossessionAmount;
}

void Team::SetFadingTeamPossessionAmount(float value) {
  fadingTeamPossessionAmount = clamp(value, 0.5, 1.5);
}

void Team::SetLastTouchPlayer(Player *player, e_TouchType touchType) {
  lastTouchPlayers[touchType] = player;
  lastTouchPlayer = player;
  lastTouchType = touchType;
  player->SetLastTouchTime_ms(match->GetActualTime_ms());
  player->SetLastTouchType(lastTouchType);
  match->SetLastTouchTeamID(GetID(), touchType);
}

void Team::ResetSituation(const Vector3 &focusPos) {
  timeNeededToGetToBall_ms = 100;
  hasPossession = false;

  teamPossessionAmount = 1.0f;
  fadingTeamPossessionAmount = 1.0f;

  for (unsigned int i = 0; i < e_TouchType_SIZE; i++) {
    lastTouchPlayers[i] = 0;
  }
  lastTouchPlayer = 0;
  lastTouchType = e_TouchType_None;

  designatedTeamPossessionPlayer = players.at(0);
  if (!designatedTeamPossessionPlayer->IsActive()) {
    for (unsigned int i = 0; i < players.size(); i++) {
      if (players.at(i)->IsActive()) {
        designatedTeamPossessionPlayer = players.at(i);
        break;
      }
    }
  }

  for (unsigned int i = 0; i < players.size(); i++) {
    if (players.at(i)->IsActive()) {
      players.at(i)->ResetSituation(focusPos);
    }
  }

  GetController()->Reset();
}

void Team::HumanGamersSelectAnyone() {
  // make sure all human gamers have a player selected

  if (match->IsInPlay()) {
    for (unsigned int i = 0; i < humanGamers.size(); i++) {
      if (humanGamers.at(i)->GetSelectedPlayerID() == -1) {
        // Penalty shootout: never auto-select the keeper. On a defended penalty he is the closest
        // body to the ball, but his dive clip and the human's stick side channel live in the AI
        // controller, so the human gets the closest outfielder instead.
        Player *except = match->IsShootoutActive() ? GetGoalie() : 0;
        Player *closest = AI_GetClosestPlayer(this, match->GetBall()->Predict(0).Get2D(), true, except);
        if (closest != 0) {
          humanGamers.at(i)->SetSelectedPlayerID(closest->GetID());
        }
      }
    }
  }
}

void Team::SelectPlayer(Player *player) {
  //printf("trying to switch to %s\n", player->GetPlayerData()->GetLastName().c_str());
  if (!IsHumanControlled(player->GetID()) && humanGamers.size() != 0) { // already selected
    humanGamers.at(*switchPriority.begin())->SetSelectedPlayerID(player->GetID());
    switchPriority.push_back(*switchPriority.begin());
    switchPriority.pop_front();
    if (Verbose()) printf("switched player to %s\n", player->GetPlayerData()->GetLastName().c_str());
  }
  designatedTeamPossessionPlayer = player;
}

HumanGamer *Team::GetHumanGamerControllingPlayer(Player *player) {
  if (!player) return 0;
  for (unsigned int i = 0; i < humanGamers.size(); i++) {
    if (humanGamers.at(i)->GetSelectedPlayerID() == player->GetID()) return humanGamers.at(i);
  }
  return 0;
}

void Team::SelectPlayerForTakerChange(Player *oldTaker, Player *newTaker) {
  if (!newTaker) return;
  HumanGamer *gamer = GetHumanGamerControllingPlayer(oldTaker);
  if (gamer) {
    gamer->SetSelectedPlayerID(newTaker->GetID());
    designatedTeamPossessionPlayer = newTaker;
    return;
  }
  SelectPlayer(newTaker);
}

void Team::DeselectPlayer(Player *player) {
  for (unsigned int i = 0; i < humanGamers.size(); i++) {
    int selectedPlayerID = humanGamers.at(i)->GetSelectedPlayerID();
    if (selectedPlayerID == player->GetID()) {
      Player *somePlayer = AI_GetClosestPlayer(this, player->GetPosition(), true, player);
      if (somePlayer) {
        humanGamers.at(i)->SetSelectedPlayerID(somePlayer->GetID());
      } else {
        humanGamers.at(i)->SetSelectedPlayerID(-1);
      }
    }
  }
}

void Team::RelaxFatigue(float howMuch) {
  for (unsigned int i = 0; i < players.size(); i++) {
    if (players.at(i)->IsActive()) {
      players.at(i)->RelaxFatigue(howMuch);
    }
  }
}

void Team::Process() {

  if (!match->GetPause()) {

    teamPossessionAmount = (float)(match->GetTeam(abs(GetID() - 1))->GetTimeNeededToGetToBall_ms() + 1500) / (float)(GetTimeNeededToGetToBall_ms() + 1500);
    float tmpFadingTeamPossessionAmount = fadingTeamPossessionAmount * 0.995f + clamp(teamPossessionAmount, 0.5f, 1.5f) * 0.005f;
    fadingTeamPossessionAmount += clamp(tmpFadingTeamPossessionAmount - fadingTeamPossessionAmount, -0.005f, 0.005f); // maximum change per 10ms

    if (!match->IsInPlay() || match->IsInSetPiece() || match->GetBallRetainer() != 0) {
      if (match->GetBallRetainer() != 0) {
        fadingTeamPossessionAmount = teamPossessionAmount = (match->GetBallRetainer()->GetTeamID() == GetID()) ? 1.5f : 0.5f;
      } else {
        fadingTeamPossessionAmount = teamPossessionAmount = (match->GetBestPossessionTeamID() == GetID()) ? 1.5f : 0.5f;
      }
    }

    HumanGamersSelectAnyone();

    if (match->IsInPlay() && !match->IsInSetPiece()) {
      teamController->Process();

      if ((match->GetActualTime_ms() + 200 * id) % 400 == 0) {
        teamController->CalculateDynamicRoles();
        //printf("dynamic roles calc team %i\n", id);
      }

      if ((match->GetActualTime_ms() + 200 * id + 100) % 400 == 0) {
        teamController->CalculateManMarking();
        //printf("man marking calc team %i\n", id);
      }
    }

    for (unsigned int i = 0; i < players.size(); i++) {
      if (players.at(i)->IsActive()) {
        players.at(i)->Process();
      }
    }

    if (match->IsInPlay()) {

      for (unsigned int i = 0; i < humanGamers.size(); i++) {

        // switch button
        int selectedPlayerID = humanGamers.at(i)->GetSelectedPlayerID();
        Player *selectedPlayer = 0;
        selectedPlayer = GetPlayer(selectedPlayerID);
        assert(selectedPlayer);

        if (humanGamers.at(i)->GetHIDevice()->GetButton(e_ButtonFunction_Switch) &&
            !humanGamers.at(i)->GetHIDevice()->GetPreviousButtonState(e_ButtonFunction_Switch) &&
            // Switch is reserved on a set piece (chip combo, taker menu #30); it must not steal the taker
            !match->IsInSetPiece() &&
            // While the keeper holds the ball (Hands), player switching is locked (spec §8.3, #31)
            match->GetKeeperState(GetID()) != e_KeeperState_Hands &&
            // Switch also charges a chip shot; don't steal the taker while charging
            !humanGamers.at(i)->GetHumanController()->IsChargingChip() &&
            // don't switch if we are both best AND designated possession player. unless opponent team has ball.
            (!(selectedPlayerID == GetBestPossessionPlayerID() && selectedPlayerID == designatedTeamPossessionPlayer->GetID()) || GetTeamPossessionAmount() < 1.0f) &&
            !selectedPlayer->HasUniquePossession()) {

          int targetPlayerID = -1;
          Player *targetPlayer = 0;

          if (!IsHumanControlled(designatedTeamPossessionPlayer->GetID()) && match->GetBestPossessionTeamID() == GetID()) {
            targetPlayer = designatedTeamPossessionPlayer;
          } else if (!IsHumanControlled(GetBestPossessionPlayer()->GetID()) && match->GetBestPossessionTeamID() == GetID()) {
            targetPlayer = GetBestPossessionPlayer();
          } else {
            targetPlayer = AI_GetBestSwitchTargetPlayer(match, this, humanGamers.at(i)->GetHIDevice()->GetDirection());
            if (targetPlayer)
              if (IsHumanControlled(targetPlayer->GetID())) targetPlayer = 0;
          }
          if (targetPlayer == GetGoalie()) targetPlayer = 0; // can not be goalie in current version, at least not during play, unless being directly passed to by teammate

          if (targetPlayer) {
            targetPlayerID = targetPlayer->GetID();
          }
          if (targetPlayerID != -1) humanGamers.at(i)->SetSelectedPlayerID(targetPlayerID);
        }

      }

    } else {

      // make sure all human gamers don't have a player selected

      for (unsigned int i = 0; i < humanGamers.size(); i++) {
        if (humanGamers.at(i)->GetSelectedPlayerID() != -1) {
          humanGamers.at(i)->SetSelectedPlayerID(-1);
        }
      }

    }

    int designatedPlayerTime_ms = designatedTeamPossessionPlayer->GetTimeNeededToGetToBall_ms();
    Player *bestPlayer = GetBestPossessionPlayer();
    int oppTime_ms = match->GetTeam(abs(GetID() - 1))->GetTimeNeededToGetToBall_ms();
    if (designatedTeamPossessionPlayer != bestPlayer) {
      // switch only if other player is somewhat better, to overcome possession-chaos
      int bestPlayerTime_ms = bestPlayer->GetTimeNeededToGetToBall_ms();
      float timeRating = (float)(bestPlayerTime_ms + 500) / (float)(designatedPlayerTime_ms + 500);

      if (bestPlayer->HasPossession()) timeRating *= 0.5f;
      if (designatedTeamPossessionPlayer->HasPossession()) timeRating /= 0.5f;

      if (IsHumanControlled(bestPlayer->GetID())) timeRating *= 0.8f;
      if (IsHumanControlled(designatedTeamPossessionPlayer->GetID())) timeRating /= 0.8f;

      // current player can get to the ball before the closest opponent: less need to switch
      //if (GetID() == 0) printf("opptime: %i, designated time: %i\n", oppTime_ms, designatedPlayerTime_ms);
      if (IsHumanControlled(bestPlayer->GetID()) == false && designatedPlayerTime_ms < oppTime_ms - 100) {
        timeRating += 0.2f;
        timeRating *= 1.2f;
      }

      if (timeRating < 0.8f) {
        designatedTeamPossessionPlayer = bestPlayer;
      }
    }

    //printf("team id: %i, time: %i, other team id: %i, time: %i\n", GetID(), GetTimeNeededToGetToBall_ms(), match->GetTeam(abs(GetID() - 1))->GetID(), match->GetTeam(abs(GetID() - 1))->GetTimeNeededToGetToBall_ms());

  /*
    if (id == 0) {
      GetSmallDebugCircle1()->SetPosition(designatedTeamPossessionPlayer->GetPosition());
    } else {
      GetSmallDebugCircle2()->SetPosition(designatedTeamPossessionPlayer->GetPosition());
    }
  */

  }

}

void Team::PreparePutBuffers(unsigned long snapshotTime_ms) {
  for (unsigned int i = 0; i < players.size(); i++) {
    if (players.at(i)->IsActive()) {
      players.at(i)->PreparePutBuffers(snapshotTime_ms);
    }
  }
}

void Team::FetchPutBuffers(unsigned long putTime_ms) {
  for (unsigned int i = 0; i < players.size(); i++) {
    if (players.at(i)->IsActive()) {
      players.at(i)->FetchPutBuffers(putTime_ms);
    }
  }
}

void Team::Put() {
  for (unsigned int i = 0; i < players.size(); i++) {
    if (players.at(i)->IsActive()) {
      players.at(i)->Put();
    }
  }
}

void Team::Put2D() {
  for (unsigned int i = 0; i < players.size(); i++) {
    if (players.at(i)->IsActive()) {
      players.at(i)->Put2D();
    }
  }
}

void Team::Hide2D() {
  for (unsigned int i = 0; i < players.size(); i++) {
    if (players.at(i)->IsActive()) {
      players.at(i)->Hide2D();
    }
  }
}

void Team::UpdatePossessionStats() {
  for (unsigned int i = 0; i < players.size(); i++) {
    if (players.at(i)->IsActive()) {
      players.at(i)->UpdatePossessionStats();
    }
  }


  // possession?

  hasPossession = false;
  timeNeededToGetToBall_ms = 100000;
  for (int i = 0; i < (signed int)players.size(); i++) {
    if (players.at(i)->IsActive()) {
      if (players.at(i)->HasPossession()) hasPossession = true;
      if (players.at(i)->GetTimeNeededToGetToBall_ms() < timeNeededToGetToBall_ms) timeNeededToGetToBall_ms = players.at(i)->GetTimeNeededToGetToBall_ms();
    }
  }
}

void Team::UpdateSwitch() {

  // lose turn on ball possession

  if (match->IsInPlay() && humanGamers.size() > 1) {
    int myTurn = *switchPriority.begin();
    if (humanGamers.at(myTurn)->GetSelectedPlayerID() == match->GetDesignatedPossessionPlayer()->GetID()) {
      switchPriority.pop_front();
      switchPriority.push_back(myTurn);
    }
  }


  // autoswitch on proximity

/* recently disabled
  if (match->IsInPlay() && humanGamers.size() > 0) {
    if (!IsHumanControlled(designatedTeamPossessionPlayer->GetID()) &&
        designatedTeamPossessionPlayer->GetTimeNeededToGetToBall_ms() < 2000 && // proximity
        designatedTeamPossessionPlayer->GetTimeNeededToGetToBall_ms() <= this->GetTimeNeededToGetToBall_ms() && // sometimes, the designated team possession player is not the player quickest to ball. don't autoswitch then
        GetTeamPossessionAmount() > 1.3f) SelectPlayer(designatedTeamPossessionPlayer);
  }
*/

  //if (GetID() == 0) printf("teamposs %f\n", GetTeamPossessionAmount());


  // team player in possession is not human selected

  if (match->IsInPlay() && humanGamers.size() > 0) {
    // Normally the keeper is skipped here (he stays under AI), but on a catch (Hands) or a backpass
    // (Outfield) he becomes selectable for the local human team (spec §8.3, #31). Outside those two
    // cases the skip stands, so the keeper is not pulled into open play.
    // Penalty shootout: the defending keeper must stay under AI for the whole series (the dive clip
    // and the human's stick side channel live in the AI controller), so he is never auto-selected.
    bool keeperControllable = match->IsKeeperControllable(GetID()) && !match->IsShootoutActive();
    bool keeperIsDesignated = designatedTeamPossessionPlayer == GetGoalie();
    if (!IsHumanControlled(designatedTeamPossessionPlayer->GetID()) &&
        (designatedTeamPossessionPlayer->HasUniquePossession() || match->IsInSetPiece() ||
         (keeperControllable && keeperIsDesignated))) {
      if (designatedTeamPossessionPlayer != GetGoalie() || keeperControllable) {
        SelectPlayer(designatedTeamPossessionPlayer);
      }
    }
  }

}

Player *Team::GetGoalie() {
  for (unsigned int i = 0; i < players.size(); i++) {
    if (players.at(i)->IsActive()) {
      if (players.at(i)->GetFormationEntry().role == e_PlayerRole_GK) return players.at(i);
    }
  }

  return 0;
}

void Team::SetKitNumber(int num) {
  kitNumber = num;
  std::string kitNumberString = int_to_str(num);
  if (kitNumberString.size() < 2) kitNumberString = "0" + kitNumberString;
  std::string kitFilename = GetTeamData()->GetKitUrl() + "_kit_" + kitNumberString + ".png";
  if (!boost::filesystem::exists(kitFilename)) kitFilename = GetID() == 0 ? "media/textures/white.png" : "media/textures/black.png";

  // new kits on the block!
  boost::intrusive_ptr < Resource<Surface> > newKit = ResourceManagerPool::GetInstance().GetManager<Surface>(e_ResourceType_Surface)->Fetch(kitFilename);

  // HumanoidBase::SetKit edits the shared fullbody geometry, so it must not run
  // while the graphics task traverses the scene (same lock as substitutions).
  GetGraphicsSystem()->getPhaseMutex.lock();
  for (unsigned int i = 0; i < players.size(); i++) {
    if (players.at(i)->IsActive()) {
      if (players.at(i)->GetFormationEntry().role != e_PlayerRole_GK) players.at(i)->SetKit(newKit);
    }
  }
  GetGraphicsSystem()->getPhaseMutex.unlock();

  kit = newKit;
}
