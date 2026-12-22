#include "netmatchsession.hpp"

#include "main.hpp"

#include "blunted.hpp"

#include "delayedhiddevice.hpp"
#include "hid/gamepad.hpp"
#include "matchsnapshot.hpp"
#include "netclient.hpp"
#include "netmessages.hpp"
#include "nethiddevice.hpp"
#include "netserver.hpp"

#include "managers/environmentmanager.hpp"

#include "onthepitch/match.hpp"
#include "onthepitch/setpiece/setpiecepresentation.hpp"
#include "onthepitch/team.hpp"

#include "utils/animation.hpp"

#include <chrono>

namespace {
// Snapshots are timestamped on the io thread and rendered on the game thread;
// both use this same steady clock.
unsigned long SteadyNow_ms() {
  return (unsigned long)std::chrono::duration_cast<std::chrono::milliseconds>(
      std::chrono::steady_clock::now().time_since_epoch()).count();
}

// Delay after the last resume vote so both peers' READY screens can animate
// in and back out before the host unpauses (see NetMatchSession::ProcessHost).
const unsigned long resumeReadyDelay_ms = 1200;

// Lobby 'device' field: 0 = keyboard, 1 = gamepad. Returns the local HID device
// to bind (host) or to sample for InputFrame (client).
IHIDevice *FindLocalDevice(int deviceType) {
  const std::vector<IHIDevice*> &controllers = GetControllers();
  if (deviceType == 1) {
    for (unsigned int i = 1; i < controllers.size(); i++) {
      if (controllers.at(i)->GetDeviceType() == e_HIDeviceType_Gamepad) return controllers.at(i);
    }
    return 0;
  }
  for (unsigned int i = 0; i < controllers.size(); i++) {
    if (controllers.at(i)->GetDeviceType() == e_HIDeviceType_Keyboard) return controllers.at(i);
  }
  return 0;
}

int GetLocalDeviceType(std::shared_ptr<NetClient> client) {
  NetLobbyState lobby = client->GetLobbyState();
  uint32_t localId = client->GetPlayerId();
  for (unsigned int i = 0; i < lobby.players.size(); i++) {
    if (lobby.players.at(i).id == localId) return lobby.players.at(i).device;
  }
  return 0;
}

// The shell publishes the local SideSelection (side + virtual joystick id) and
// feeds that virtual pad from its focused window. A local match binds it the
// same way; both net peers must too, or a thin client samples the raw SDL pad
// and two instances on one PC both act on it.
IHIDevice *FindShellDevice(int teamID) {
  if (teamID < 0) return 0;
  const std::vector<SideSelection> sides = GetSessionState()->GetControllerSetup();
  int chosen = -1;
  for (unsigned int s = 0; s < sides.size(); ++s) {
    const int selectionTeam = (sides.at(s).side < 0) ? 0 : 1;
    if (selectionTeam == teamID) {
      chosen = (int)s;
      break;
    }
  }
  // A peer has one local player; if the lobby side lagged behind the shell
  // selection, the sole entry is still that player's device.
  if (chosen < 0 && sides.size() == 1) chosen = 0;
  if (chosen < 0) return 0;
  const SideSelection &selection = sides.at(chosen);
  const std::vector<IHIDevice*> &controllers = GetControllers();
  if (selection.joystickID != 0) {
    for (unsigned int c = 1; c < controllers.size(); ++c) {
      if (controllers.at(c)->GetDeviceType() != e_HIDeviceType_Gamepad) continue;
      HIDGamepad *pad = static_cast<HIDGamepad *>(controllers.at(c));
      if (pad->GetJoystickID() == selection.joystickID) return pad;
    }
  } else {
    for (unsigned int c = 0; c < controllers.size(); ++c) {
      if (controllers.at(c)->GetDeviceType() == e_HIDeviceType_Keyboard) {
        return controllers.at(c);
      }
    }
  }
  return 0;
}

int GetLocalTeamID(std::shared_ptr<NetClient> client) {
  NetLobbyState lobby = client->GetLobbyState();
  const uint32_t localId = client->GetPlayerId();
  for (unsigned int i = 0; i < lobby.players.size(); i++) {
    if (lobby.players.at(i).id != localId) continue;
    if (lobby.players.at(i).side == e_NetSide_Home) return 0;
    if (lobby.players.at(i).side == e_NetSide_Away) return 1;
  }
  return -1;
}
}

NetMatchSession::NetMatchSession() : match(0), renderHostTime(0), lastRenderClock_ms(0), renderClockInit(false), lastSnapshotTime_ms(0), resumeReadyAt_ms(0) {
}

NetMatchSession::~NetMatchSession() {
}

bool NetMatchSession::IsActive() const {
  return GetSessionState()->GetNetServer() != 0 || GetSessionState()->GetNetClient() != 0;
}

bool NetMatchSession::IsHost() const {
  return GetSessionState()->GetNetServer() != 0;
}

bool NetMatchSession::IsClient() const {
  return GetSessionState()->GetNetClient() != 0;
}

void NetMatchSession::StartMatch(Match *match) {
  this->match = match;
  lastSnapshotTime_ms = 0;
  clientInputQueue.clear();
  snapshotQueue.clear();
  renderHostTime = 0;
  lastRenderClock_ms = 0;
  renderClockInit = false;
  hostInputDelay.reset();
  resumeReadyAt_ms = 0;

  if (IsClient()) return; // the caller already put the Match in remote mode

  std::shared_ptr<NetServer> server = GetSessionState()->GetNetServer();
  if (!server) return;

  SetupControllers(match);
  // Lobby join/leave churn must not look like a mid-match roster change.
  server->ClearRosterEvents();

  // Publish the animation table so clients can resolve animIDs.
  std::vector<std::string> names;
  const std::vector<Animation*> &animations = match->GetAnims()->GetAnimations();
  names.reserve(animations.size());
  for (unsigned int i = 0; i < animations.size(); i++) names.push_back(animations.at(i)->GetName());
  NetBuffer buffer;
  WriteAnimationTable(buffer, names);
  server->BroadcastMessage(e_NetMessage_AnimationTable, buffer);

  // Match environment (sun + kits) is mirrored so clients match the host.
  match->BroadcastMatchOptions();
}

void NetMatchSession::StopMatch() {
  match = 0;
  clientInputQueue.clear();
  snapshotQueue.clear();
  renderClockInit = false;
  hostInputDelay.reset();
  resumeReadyAt_ms = 0;
}

e_NetMatchPhaseState NetMatchSession::GetState() const {
  if (!match) return e_NetMatchPhaseState_Playing;
  if (!match->GetPause()) return e_NetMatchPhaseState_Playing;
  if (SideSelectActive()) return e_NetMatchPhaseState_SideSelect;
  return e_NetMatchPhaseState_Paused;
}

bool NetMatchSession::SideSelectActive() const {
  std::shared_ptr<NetServer> server = GetSessionState()->GetNetServer();
  if (server) return server->GetLobbyState().sideSelect;
  std::shared_ptr<NetClient> client = GetSessionState()->GetNetClient();
  if (client) return client->GetLobbyState().sideSelect;
  return false;
}

void NetMatchSession::SetupControllers(Match *target) {
  std::shared_ptr<NetServer> server = GetSessionState()->GetNetServer();
  if (!server || !target) return;

  // Re-bindable: applied at match start and again from the pause side selection.
  target->GetTeam(0)->DeleteHumanGamers();
  target->GetTeam(1)->DeleteHumanGamers();
  hostInputDelay.reset();

  const NetLobbyState lobby = server->GetLobbyState();
  // Fairness delay only matters when at least one remote client is connected.
  const bool hasClients = !server->GetHIDevices().empty();

  int colorCounter[2] = {0, 0};
  for (unsigned int i = 0; i < lobby.players.size(); i++) {
    const NetLobbyPlayer &player = lobby.players.at(i);
    if (player.side != e_NetSide_Home && player.side != e_NetSide_Away) continue;

    int teamID = (player.side == e_NetSide_Home) ? 0 : 1;
    IHIDevice *device = 0;
    if (player.isHost) {
      IHIDevice *local = FindShellDevice(teamID);
      if (!local) local = FindLocalDevice(player.device);
      if (local && hasClients) hostInputDelay = std::make_shared<DelayedHIDDevice>(local);
      device = hostInputDelay ? hostInputDelay.get() : local;
    } else {
      device = server->GetHIDevice(player.id).get();
    }
    if (device) {
      target->GetTeam(teamID)->AddHumanGamer(device, (e_PlayerColor)(colorCounter[teamID] % 5));
      colorCounter[teamID]++;
    }
  }
}

void NetMatchSession::RebindControllers(Match *target) {
  if (!target || target->IsRemotePresentation()) return;
  SetupControllers(target);
  target->Pause(false);
}

void NetMatchSession::HandleRosterChanges(Match *match) {
  std::shared_ptr<NetServer> server = GetSessionState()->GetNetServer();
  if (!server) return;

  bool rosterChanged = false;
  std::vector<uint32_t> joinedIds;

  uint32_t joinedId = 0;
  while (server->ConsumeJoinedPlayer(joinedId)) {
    rosterChanged = true;
    joinedIds.push_back(joinedId);
    // Hand the newcomer the current match so it can build the scene and then
    // join the side selection like everyone else. In career mode, ship the
    // career payload strictly before MatchSetup so the client has the squad
    // snapshot before building the match.
    if (server->IsCareerMode()) {
      NetBuffer payloadBuffer;
      WriteCareerPayload(payloadBuffer, server->GetCareerPayload());
      server->SendToPlayer(joinedId, e_NetMessage_CareerPayload, payloadBuffer);
    }

    NetMatchSetup setup;
    setup.teamId[0] = GetSessionState()->GetTeamID(0);
    setup.teamId[1] = GetSessionState()->GetTeamID(1);
    NetBuffer setupBuffer;
    WriteMatchSetup(setupBuffer, setup);
    server->SendToPlayer(joinedId, e_NetMessage_MatchSetup, setupBuffer);

    std::vector<std::string> names;
    const std::vector<Animation*> &animations = match->GetAnims()->GetAnimations();
    names.reserve(animations.size());
    for (unsigned int i = 0; i < animations.size(); i++) names.push_back(animations.at(i)->GetName());
    NetBuffer animBuffer;
    WriteAnimationTable(animBuffer, names);
    server->SendToPlayer(joinedId, e_NetMessage_AnimationTable, animBuffer);

    NetMatchEnvironment environment;
    match->GetMatchEnvironment(environment);
    NetBuffer environmentBuffer;
    WriteMatchEnvironment(environmentBuffer, environment);
    server->SendToPlayer(joinedId, e_NetMessage_MatchEnvironment, environmentBuffer);

    NetBuffer snapshotBuffer;
    match->CaptureRemoteSnapshot(snapshotBuffer);
    server->SendToPlayer(joinedId, e_NetMessage_Snapshot, snapshotBuffer);
  }

  uint32_t goneId = 0;
  while (server->ConsumeDisconnectedPlayer(goneId)) rosterChanged = true;

  if (rosterChanged) {
    if (!match->GetPause()) match->Pause(true);
    // A peer that joins while the match is already paused never saw the
    // PauseState broadcast, so send it the current state explicitly.
    for (unsigned int i = 0; i < joinedIds.size(); i++) {
      NetBuffer pauseBuffer;
      pauseBuffer.PutBool(match->GetPause());
      pauseBuffer.PutBool(match->IsPhaseBreak());
      server->SendToPlayer(joinedIds.at(i), e_NetMessage_PauseState, pauseBuffer);
    }
    // Drop bindings to devices that no longer exist (a disconnected client) and
    // let AI take over the freed side until players re-confirm; only then can
    // the retired device be released.
    SetupControllers(match);
    server->ClearRetiredDevices();
    server->SetSideSelectMode(true);
  }
}

void NetMatchSession::ProcessHost(Match *match) {
  // Disconnect/join during a match pauses the game and re-opens side selection
  // for every peer (like a mid-match controller unplug).
  HandleRosterChanges(match);

  std::shared_ptr<NetServer> server = GetSessionState()->GetNetServer();
  if (!server) return;

  // Fairness: delay the host's own input by 2U + B, matching the slowest
  // client's round trip. The wrapped device samples the local one, which the
  // caller already Process()ed this tick.
  if (hostInputDelay) {
    // RefreshGamepads may have deleted the wrapped device; never sample a freed
    // pointer. The match is paused in that case anyway.
    const std::vector<IHIDevice*> &controllers = GetControllers();
    bool sourceAlive = false;
    for (unsigned int i = 0; i < controllers.size(); i++) {
      if (controllers.at(i) == hostInputDelay->GetSource()) { sourceAlive = true; break; }
    }
    if (sourceAlive) {
      int delay_ms = server->GetMaxClientRtt_ms() + net_interpolationBuffer_ms;
      hostInputDelay->SetDelayTicks((delay_ms + 5) / 10);
      hostInputDelay->Process();
    }
  }

  // Feed remote clients' input into their virtual devices before simulating.
  std::vector<std::shared_ptr<NetHIDDevice> > netDevices = server->GetHIDevices();
  for (unsigned int i = 0; i < netDevices.size(); i++) netDevices.at(i)->Process();

  // Set-piece taker menu (#30): a client's chosen taker slot arrives in its input frame. Apply it to
  // the live set piece only when that client actually controls the current taker (a second human on
  // the same team must not move the taker).
  if (match->IsInSetPiece()) {
    Player *taker = match->GetRefereeBuffer().taker;
    if (taker) {
      const NetLobbyState lobby = server->GetLobbyState();
      for (unsigned int i = 0; i < netDevices.size(); i++) {
        int slot = netDevices.at(i)->ConsumeSetPieceTakerSlot();
        if (slot < 0) continue;
        uint32_t ownerId = netDevices.at(i)->GetOwnerId();
        int teamID = -1;
        for (unsigned int p = 0; p < lobby.players.size(); p++) {
          if (lobby.players.at(p).id != ownerId) continue;
          if (lobby.players.at(p).side == e_NetSide_Home) teamID = 0;
          else if (lobby.players.at(p).side == e_NetSide_Away) teamID = 1;
          break;
        }
        if (teamID != taker->GetTeamID()) continue;
        if (match->GetTeam(teamID)->GetControllingPeerId(taker->GetID()) != (int)ownerId) continue;
        const std::vector<Player*> &all = match->GetTeam(teamID)->GetAllPlayers();
        if (slot >= (int)all.size()) continue;
        match->SetSetPieceTaker(all.at(slot));
      }
    }
  }

  // Shootout order: each peer configures its own team before the series. The
  // client sends its order; apply it only to the side that peer actually owns.
  {
    NetShootoutOrderRequest orderRequest;
    while (server->ConsumeShootoutOrder(orderRequest)) {
      const NetLobbyState lobby = server->GetLobbyState();
      int ownerTeam = -1;
      for (unsigned int p = 0; p < lobby.players.size(); p++) {
        if (lobby.players.at(p).id != orderRequest.playerId) continue;
        if (lobby.players.at(p).side == e_NetSide_Home) ownerTeam = 0;
        else if (lobby.players.at(p).side == e_NetSide_Away) ownerTeam = 1;
        break;
      }
      if (ownerTeam < 0 || orderRequest.order.team != ownerTeam) continue;
      if (!orderRequest.order.ready) {
        // Un-readying a side must also un-arm the host's start gate.
        match->SetShootoutOrderPrepared(ownerTeam, false);
        continue;
      }
      match->SetShootoutOrder(ownerTeam, orderRequest.order.ids);
    }
  }

  // Pause is peer-equal: apply any client request and rebroadcast.
  bool requestPaused = false;
  if (server->ConsumePauseRequest(requestPaused)) {
    if (requestPaused) resumeReadyAt_ms = 0;
    match->Pause(requestPaused);
  }

  // Resume is a vote: unpause only once every peer has agreed. Hold briefly so
  // both peers' READY screens can animate in and back out first.
  if (match->GetPause()) {
    if (server->ConsumeAllResumeReady()) resumeReadyAt_ms = SteadyNow_ms() + resumeReadyDelay_ms;
    if (resumeReadyAt_ms && SteadyNow_ms() >= resumeReadyAt_ms) {
      resumeReadyAt_ms = 0;
      match->Pause(false);
    }
  } else {
    resumeReadyAt_ms = 0;
  }

  // A peer left side selection: apply the chosen sides but stay paused (back to
  // the pause menu). Resuming is a separate action (Continue vote).
  if (server->ConsumeSideSelectCancel()) SetupControllers(match);

  // Client substitution intents: only the peer that owns the side may edit its
  // team; slots resolve to this process's runtime player ids before queueing.
  NetSubRequest subRequest;
  while (server->ConsumeSubRequest(subRequest)) {
    int teamID = -1;
    const NetLobbyState lobby = server->GetLobbyState();
    for (unsigned int i = 0; i < lobby.players.size(); i++) {
      if (lobby.players.at(i).id != subRequest.playerId) continue;
      if (lobby.players.at(i).side == e_NetSide_Home) teamID = 0;
      else if (lobby.players.at(i).side == e_NetSide_Away) teamID = 1;
      break;
    }
    if (teamID < 0 || teamID != subRequest.teamID) continue;
    Team *team = match->GetTeam(teamID);
    if (!team) continue;
    if (subRequest.cancel) {
      match->CancelSubstitution(teamID, subRequest.outSlot);
      continue;
    }
    const std::vector<Player*> &all = team->GetAllPlayers();
    if (subRequest.outSlot < 0 || subRequest.outSlot >= (int)all.size() ||
        subRequest.inSlot < 0 || subRequest.inSlot >= (int)all.size()) continue;
    match->QueueSubstitution(teamID, all.at(subRequest.outSlot)->GetID(), all.at(subRequest.inSlot)->GetID());
  }

  match->Process();
}

void NetMatchSession::ProcessClient(Match *match) {
  std::shared_ptr<NetClient> client = GetSessionState()->GetNetClient();
  if (!client) return;

  NetMatchEnvironment environment;
  if (client->ConsumeEnvironment(environment)) {
    // Only the visuals that must agree across peers (sun) are applied. Kits are
    // a local preference on each peer, so they are not overwritten here.
    match->SetSunParams(environment.sunPosition, environment.sunColor);
  }

  bool networkPaused = false;
  bool networkPhaseBreak = false;
  if (client->ConsumePauseState(networkPaused, networkPhaseBreak)) {
    match->SetPauseFromNetwork(networkPaused, networkPhaseBreak);
  }

  // Sample the local device, delay by (2U - own one-way delay + B) and ship it
  // to the host, so every peer's input reaches the simulation at the same moment
  // after the button press. maxRtt mirrors the host's value.
  // The shell publishes the chosen device and feeds it from the focused window;
  // re-resolve it every tick so a side-select change rebinds without a restart.
  IHIDevice *localDevice = FindShellDevice(GetLocalTeamID(client));
  if (!localDevice) localDevice = FindLocalDevice(GetLocalDeviceType(client));
  // GameTask::ProcessPhase() already Process()ed every controller this tick;
  // a second call would make previous == current and kill edge detection.
  // The set-piece presentation drives its own reticle from this device
  // (see SetPiecePresentation::UpdateRemotePenaltyAim).
  SetPiecePresentation *presentation = match->GetSetPiecePresentation();
  presentation->SetLocalHIDDevice(localDevice);
  // Release the taker-menu input latch once the closing button is up (#30).
  match->UpdateSetPieceTakerMenuRelease();

  // Set-piece taker menu (#30): no HumanController ticks on a thin client, so detect the Select
  // press here, for the peer whose human controls the snapshot taker and without an action held.
  if (localDevice && presentation->IsLocalTaker() && !match->IsSetPieceTakerMenuInputBlocked() &&
      SetPiecePresentation::IsTakerMenuSelect(localDevice)) {
    match->RequestSetPieceTakerMenu();
  }

  if (localDevice) {
    NetInputFrame frame;
    frame.buttons = 0;
    // While the taker menu is up (or its closing button is still held) the device drives the menu,
    // not the pitch: send neutral input so the host's HumanController for this player does not act.
    const bool menuOpen = match->IsSetPieceTakerMenuInputBlocked();
    if (!menuOpen) {
      for (int b = 0; b < e_ButtonFunction_Size; b++) {
        if (localDevice->GetButton((e_ButtonFunction)b)) frame.buttons |= (1u << b);
      }
    }
    frame.direction = menuOpen ? Vector3(0) : localDevice->GetDirection();
    // The taker-menu choice rides the input channel while the set piece lasts, so a lost datagram
    // cannot drop it. Cleared once the set piece is over.
    frame.takerSlot = match->GetRemoteSetPieceTakerSlot();
    if (!match->IsInSetPiece()) match->ClearRemoteSetPieceTakerSlot();
    clientInputQueue.push_back(frame);

    int rtt_ms = client->GetRtt_ms();
    if (rtt_ms < 0) rtt_ms = 0;
    // No interpolation buffer here: the client already renders B behind, so a
    // reaction to the same visible moment is inherently B late. The host carries
    // the +B instead, so both reactions land at the same sim time. Adding B here
    // too would pay it twice and make the client's own input feel 120 ms worse.
    int delay_ms = match->GetRemoteMaxRtt_ms() - rtt_ms / 2;
    if (delay_ms < 0) delay_ms = 0;
    int delayTicks = (delay_ms + 5) / 10;

    if ((int)clientInputQueue.size() > delayTicks) {
      client->SendInputFrame(clientInputQueue.front());
      clientInputQueue.pop_front();
    }
    // If the required delay shrank, drop stale frames instead of lagging behind
    // forever at one frame per tick.
    while ((int)clientInputQueue.size() > delayTicks + 1) clientInputQueue.pop_front();
  }

  if (!match->HasRemoteAnimTable()) {
    std::vector<std::string> names;
    if (client->ConsumeAnimationTable(names)) match->ResolveRemoteAnimTable(names);
  }
  if (match->HasRemoteAnimTable()) {
    std::deque<NetRawSnapshot> incoming;
    client->DrainSnapshots(incoming);
    for (unsigned int i = 0; i < incoming.size(); i++) snapshotQueue.push_back(incoming.at(i));
    while (snapshotQueue.size() > 128) snapshotQueue.pop_front();
    ApplyInterpolatedSnapshot(match);
  }
}

void NetMatchSession::ApplyInterpolatedSnapshot(Match *match) {
  if (snapshotQueue.empty()) return;

  // Fixed-rate playout clock. The host's actualTime_ms advances regularly, so
  // using it (instead of packet arrival times) removes network jitter from the
  // playback speed. renderHostTime advances with the real clock and is gently
  // pulled toward (newest host time - B).
  const unsigned long now = SteadyNow_ms();
  const double newestHost = (double)snapshotQueue.back().hostTime_ms;
  if (!renderClockInit) {
    renderClockInit = true;
    renderHostTime = newestHost - (double)net_interpolationBuffer_ms;
  } else {
    renderHostTime += (double)(now - lastRenderClock_ms);
  }
  lastRenderClock_ms = now;

  const double desired = newestHost - (double)net_interpolationBuffer_ms;
  if (renderHostTime > desired) {
    renderHostTime = desired; // never render past the newest received state
  } else if (renderHostTime < desired - 100.0) {
    renderHostTime += (desired - renderHostTime) * 0.10; // fell far behind: catch up
  } else {
    renderHostTime += (desired - renderHostTime) * 0.02; // gentle drift correction
  }

  // Keep the front just before renderHostTime, so front/at(1) bracket it.
  while (snapshotQueue.size() > 2 && (double)snapshotQueue.at(1).hostTime_ms <= renderHostTime) {
    snapshotQueue.pop_front();
  }

  // A paused host freezes actualTime_ms, so every snapshot in the queue then
  // carries the same time and the pop above can never run: the client would hold
  // the oldest pair and only see discrete changes (the end-of-match result, the
  // series state) once the queue overflowed — seconds late. With duplicate times
  // keep just the newest pair.
  while (snapshotQueue.size() > 2 &&
         snapshotQueue.at(1).hostTime_ms == snapshotQueue.back().hostTime_ms) {
    snapshotQueue.pop_front();
  }

  const double frontHost = (double)snapshotQueue.front().hostTime_ms;
  const double backHost = (double)snapshotQueue.back().hostTime_ms;

  NetBuffer bufferA;
  bufferA.Data() = snapshotQueue.front().bytes;
  bufferA.ResetRead();
  const Snapshot a = ReadSnapshot(bufferA);

  if (snapshotQueue.size() >= 2 && frontHost <= renderHostTime && backHost > renderHostTime) {
    NetBuffer bufferB;
    bufferB.Data() = snapshotQueue.at(1).bytes;
    bufferB.ResetRead();
    const Snapshot b = ReadSnapshot(bufferB);

    const double secondHost = (double)snapshotQueue.at(1).hostTime_ms;
    const double span = secondHost - frontHost;
    float t = span > 0.0 ? (float)((renderHostTime - frontHost) / span) : 0.0f;
    if (t < 0.0f) t = 0.0f;
    if (t > 1.0f) t = 1.0f;
    match->ApplyRemoteSnapshot(BlendSnapshots(a, b, t, &match->GetRemoteAnimTable()));
    return;
  }

  if (backHost <= renderHostTime || backHost <= frontHost) {
    // Behind all buffered data (gap / match start) or a paused host whose clock
    // is frozen: hold the NEWEST. A frozen clock otherwise left the client on an
    // old snapshot, so discrete changes (the end-of-match result, messages)
    // arrived seconds late.
    NetBuffer bufferB;
    bufferB.Data() = snapshotQueue.back().bytes;
    bufferB.ResetRead();
    match->ApplyRemoteSnapshot(ReadSnapshot(bufferB));
  } else {
    // Ahead of all buffered data: hold the oldest.
    match->ApplyRemoteSnapshot(a);
  }
}

void NetMatchSession::Process(Match *match) {
  this->match = match;
  if (match->IsRemotePresentation()) ProcessClient(match);
  else ProcessHost(match);
}

void NetMatchSession::BroadcastSnapshot(Match *match) {
  std::shared_ptr<NetServer> server = GetSessionState()->GetNetServer();
  if (!server || match->IsRemotePresentation()) return;

  unsigned long now_ms = EnvironmentManager::GetInstance().GetTime_ms();
  if (now_ms - lastSnapshotTime_ms >= (unsigned long)(1000 / net_snapshotRate_hz)) {
    lastSnapshotTime_ms = now_ms;
    NetBuffer buffer;
    match->CaptureRemoteSnapshot(buffer);
    server->BroadcastMessage(e_NetMessage_Snapshot, buffer);
  }
}
