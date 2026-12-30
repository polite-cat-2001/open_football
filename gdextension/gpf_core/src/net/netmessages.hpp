#ifndef _HPP_NETMESSAGES
#define _HPP_NETMESSAGES

#include <cstdint>
#include <string>
#include <vector>

#include "netbuffer.hpp"
#include "nettypes.hpp"

enum e_NetRejectReason {
  e_NetReject_None = 0,
  e_NetReject_ProtocolMismatch,
  e_NetReject_BuildMismatch,
  e_NetReject_DataVersionMismatch,
  e_NetReject_DataHashMismatch,
  e_NetReject_AnimationMismatch,
  e_NetReject_LobbyFull,
  e_NetReject_Unknown
};

struct NetClientHello {
  NetClientHello() : protocolVersion(0), sessionId(0) {}

  int protocolVersion;
  std::string buildHash;
  std::string dataVersion;
  std::string dataHash;
  std::string animationHash;
  std::string playerName;
  uint32_t sessionId;
};

struct NetServerHello {
  NetServerHello() : accepted(false), reason(e_NetReject_None), sessionId(0) {}

  bool accepted;
  e_NetRejectReason reason;
  std::string reasonText;
  uint32_t sessionId;
};

void WriteClientHello(NetBuffer &buffer, const NetClientHello &hello);
NetClientHello ReadClientHello(NetBuffer &buffer);
void WriteServerHello(NetBuffer &buffer, const NetServerHello &hello);
NetServerHello ReadServerHello(NetBuffer &buffer);

enum e_NetLobbyPhase {
  e_NetLobbyPhase_Sides = 0,
  e_NetLobbyPhase_Teams,
  e_NetLobbyPhase_Options // teams chosen: host sets difficulty/duration before kickoff
};

enum e_NetSide {
  e_NetSide_Home = 0,
  e_NetSide_Away = 1,
  e_NetSide_Spectator = 2
};

enum e_NetLobbyActionType {
  e_NetLobbyAction_SetSide = 0,
  e_NetLobbyAction_SetReady,
  e_NetLobbyAction_MoveCursor,
  e_NetLobbyAction_CommitTeam,
  e_NetLobbyAction_SetSelection,
  e_NetLobbyAction_SetTeamReady,
  e_NetLobbyAction_SetDevice,
  e_NetLobbyAction_DeviceLost,
  e_NetLobbyAction_RequestSideSelect,
  e_NetLobbyAction_SetResumeReady,
  e_NetLobbyAction_SetMatchOptions, // value: 0 = difficulty, 1 = duration; value2 = value * 1000
  e_NetLobbyAction_BackToTeams,    // host: leave the options screen back to team selection
  // In-match substitution request (client -> host). side = teamID, value = out
  // slot, value2 = in slot; the host validates the peer owns that team.
  e_NetLobbyAction_RequestSubstitution,
  // Cancel a queued (not yet applied) substitution: side = teamID, value = out slot.
  e_NetLobbyAction_CancelSubstitution,
  // Client lineup edit in the pre-match plan: side = teamID, value/value2 = db ids
  // of the two players to swap; the host validates side ownership and applies it.
  e_NetLobbyAction_PlanSwap,
  // Hub vote: value = e_NetHubVote (0 withdraws). All peers must agree before the
  // host executes the action (back through the lobby, leave the session, start).
  e_NetLobbyAction_HubVote,
  // Tactical scheme pick from the game plan's Tactics section: side = teamID,
  // value = scheme index. The host validates side ownership, applies the
  // deterministic assignment (pre-match TeamData or live Team) and relays it.
  e_NetLobbyAction_PlanScheme,
  // Designated-role pick from the game plan's Roles section: side = teamID,
  // value = e_TeamRole, value2 = squad slot. Host validates ownership, applies
  // it to the shared MatchData and relays it.
  e_NetLobbyAction_PlanRole
};

// Shared pre-match action requiring confirmation from every peer. The Godot
// shell uses these for the lobby's Back chain as well as the kickoff hub.
enum e_NetHubVote {
  e_NetHubVote_None = 0,
  e_NetHubVote_BackToTeams,
  e_NetHubVote_StartMatch,
  e_NetHubVote_BackToSides,
  e_NetHubVote_LeaveSession
};

struct NetLobbyPlayer {
  NetLobbyPlayer() : id(0), side(e_NetSide_Spectator), ready(false), isHost(false), ping_ms(0), device(0), resumeReady(false), hubVote(0) {}

  uint32_t id;
  std::string name;
  int side;
  bool ready;
  bool isHost;
  int ping_ms;
  int device; // 0 = keyboard, 1 = gamepad (last device used by this peer)
  bool resumeReady; // voted to leave the in-match pause menu
  int hubVote;      // e_NetHubVote this peer agrees to (0 = none)
};

// Canonical, host-authoritative lobby state. Mirrored to every peer so that side
// changes and the team cursor are visible live on all devices.
struct NetLobbyState {
  NetLobbyState() : revision(0), phase(e_NetLobbyPhase_Sides), sideSelect(false), hubVote(0), careerMode(false) {
    teamId[0] = -1;
    teamId[1] = -1;
    countryId[0] = -1;
    countryId[1] = -1;
    leagueId[0] = -1;
    leagueId[1] = -1;
    teamReady[0] = false;
    teamReady[1] = false;
    chooser[0] = 0;
    chooser[1] = 0;
    teamCursor[0] = 0;
    teamCursor[1] = 0;
    listScroll[0] = 0;
    listScroll[1] = 0;
    matchDifficulty = 0.8f;
    matchDuration = 1.0f;
    hostHasCustomVisuals = false;
  }

  uint32_t revision;
  int phase;
  // In-match side selection: while true the lobby stays in the Sides phase and
  // never advances to team selection; all-ready means "resume the match".
  bool sideSelect;
  // Hub action the peers currently agree on (e_NetHubVote); None when idle.
  int hubVote;
  std::vector<NetLobbyPlayer> players;
  int teamId[2];
  int countryId[2];
  int leagueId[2];
  bool teamReady[2];
  uint32_t chooser[2];
  int teamCursor[2];
  int listScroll[2];
  // Host-chosen kickoff options, mirrored so clients can display them.
  float matchDifficulty;
  float matchDuration;
  // True when hosting a Career 3D Match: Team Select is skipped and teamId/teamReady stay locked.
  bool careerMode;
  // Host's active DB datapack identity for pre-match compatibility checks.
  std::string datapackId;
  std::string datapackHash;
  // True when host uses a custom DB datapack or >= 1 active cosmetic overlay.
  bool hostHasCustomVisuals;
};

// Client intent. The server attributes it to the connection (playerId is filled in
// by the server) and applies it to the canonical state.
struct NetLobbyAction {
  NetLobbyAction() : type(0), playerId(0), side(0), value(0), value2(0) {}

  int type;
  uint32_t playerId;
  int side;
  int value;
  int value2;
};

void WriteLobbyState(NetBuffer &buffer, const NetLobbyState &state);
NetLobbyState ReadLobbyState(NetBuffer &buffer);
void WriteLobbyAction(NetBuffer &buffer, const NetLobbyAction &action);
NetLobbyAction ReadLobbyAction(NetBuffer &buffer);

struct NetCatalogEntry {
  int id = 0;
  std::string name;
  std::string shortName;
};

void WriteCatalog(NetBuffer &buffer, const std::vector<NetCatalogEntry> &catalog);
std::vector<NetCatalogEntry> ReadCatalog(NetBuffer &buffer);

// Sent by the host when the lobby is done: the client builds the same Match from
// these team ids (v1 relies on the identical database enforced by the handshake).
struct NetMatchSetup {
  NetMatchSetup() { teamId[0] = -1; teamId[1] = -1; }

  int teamId[2];
};

void WriteMatchSetup(NetBuffer &buffer, const NetMatchSetup &setup);
NetMatchSetup ReadMatchSetup(NetBuffer &buffer);

// Authoritative pre-match lineup swap, broadcast by the host after validating a
// client's PlanSwap request (or applying its own edit). Sides ship db ids.
struct NetPlanSwap {
  NetPlanSwap() : side(0), dbA(-1), dbB(-1) {}

  int side;
  int dbA;
  int dbB;
};

void WritePlanSwap(NetBuffer &buffer, const NetPlanSwap &swap);
NetPlanSwap ReadPlanSwap(NetBuffer &buffer);

// Authoritative tactical scheme pick, broadcast by the host after validating a
// client's PlanScheme request (or applying its own edit). Peers apply the same
// deterministic assignment locally.
struct NetPlanScheme {
  NetPlanScheme() : side(0), scheme(-1) {}

  int side;
  int scheme;
};

void WritePlanScheme(NetBuffer &buffer, const NetPlanScheme &scheme);
NetPlanScheme ReadPlanScheme(NetBuffer &buffer);

// Authoritative designated-role pick, broadcast by the host after validating a
// client's PlanRole request (or applying its own edit). Slots are used so both
// peers resolve the same player without sharing process-global player ids.
struct NetPlanRole {
  NetPlanRole() : side(0), role(-1), slot(-1) {}

  int side;
  int role; // e_TeamRole
  int slot;
};

void WritePlanRole(NetBuffer &buffer, const NetPlanRole &role);
NetPlanRole ReadPlanRole(NetBuffer &buffer);

// In-match game-plan commit: the ordered list of edits the peer made in its
// local plan while the match was paused, applied by the host on READY. Ints are
// peer-stable (database ids / squad slots / scheme and role indices).
enum e_NetPlanOpType {
  e_NetPlanOp_Swap = 0,   // a,b = database ids of two active players
  e_NetPlanOp_Scheme = 1, // a = tactical scheme index
  e_NetPlanOp_Role = 2,   // a = e_TeamRole, b = squad slot
  e_NetPlanOp_Sub = 3,    // a = out slot, b = in slot
  e_NetPlanOp_CancelSub = 4 // a = out slot
};

struct NetPlanOp {
  NetPlanOp() : type(e_NetPlanOp_Swap), a(-1), b(-1) {}

  int type;
  int a;
  int b;
};

struct NetPlanCommit {
  NetPlanCommit() : side(0) {}

  int side;
  std::vector<NetPlanOp> ops;
};

// Client -> host: the client's confirmed penalty order for its own team. The
// host applies it before the series; both sides configure in parallel.
struct NetShootoutOrder {
  NetShootoutOrder() : team(-1), ready(true) {}

  int team;
  bool ready; // false = the sender un-readied its half
  std::vector<int> ids;
};

void WritePlanCommit(NetBuffer &buffer, const NetPlanCommit &commit);
NetPlanCommit ReadPlanCommit(NetBuffer &buffer);
void WriteShootoutOrder(NetBuffer &buffer, const NetShootoutOrder &order);
NetShootoutOrder ReadShootoutOrder(NetBuffer &buffer);

// Host animation collection listing, in host index order. The client resolves
// each name to its own Animation* so snapshots can carry a compact animID.
void WriteAnimationTable(NetBuffer &buffer, const std::vector<std::string> &names);
std::vector<std::string> ReadAnimationTable(NetBuffer &buffer);

// Client -> host per-tick input: button bitmask (e_ButtonFunction) + direction.
void WriteInputFrame(NetBuffer &buffer, const NetInputFrame &frame);
NetInputFrame ReadInputFrame(NetBuffer &buffer);

// Visual match environment (sun light) so lighting matches on the thin client.
struct NetMatchEnvironment {
  blunted::Vector3 sunPosition;
  blunted::Vector3 sunColor;
};

void WriteMatchEnvironment(NetBuffer &buffer, const NetMatchEnvironment &environment);
NetMatchEnvironment ReadMatchEnvironment(NetBuffer &buffer);

// Keepalive / ping. `echo` carries the last received sequence so the peer can
// measure round-trip time; all input-delay (fairness) timing is derived from it.
struct NetKeepalive {
  NetKeepalive() : seq(0), echo(0) {}

  uint32_t seq;
  uint32_t echo;
};

void WriteKeepalive(NetBuffer &buffer, const NetKeepalive &keepalive);
NetKeepalive ReadKeepalive(NetBuffer &buffer);

const uint32_t net_maxCareerPayloadBytes = 524288;
void WriteCareerPayload(NetBuffer &buffer, const std::string &payloadJson);
std::string ReadCareerPayload(NetBuffer &buffer);

// Chunked binary blob transfer (host -> clients) for MatchBundle / CatalogIndex.
struct NetBlobChunk {
  NetBlobChunk() : kind(0), transferId(0), totalBytes(0), offset(0) {}

  uint8_t kind;
  uint32_t transferId;
  uint32_t totalBytes;
  uint32_t offset;
  std::vector<uint8_t> data;
};

void WriteBlobChunk(NetBuffer &buffer, const NetBlobChunk &chunk);
NetBlobChunk ReadBlobChunk(NetBuffer &buffer);

#endif


