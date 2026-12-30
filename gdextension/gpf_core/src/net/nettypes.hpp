#ifndef _HPP_NETTYPES
#define _HPP_NETTYPES

#include <cstdint>
#include <string>
#include <vector>

#include "base/math/vector3.hpp"

// Bump on any wire-format / message-semantics change. Both peers are already
// gated by the build hash, but this makes the protocol revision explicit.
// v2: LobbyState sideSelect/resumeReady, MatchEnvironment kits, Snapshot maxRtt,
//     NetKeepalive, NetMatchSession pause/side-select semantics.
// v3: UDP realtime channel (input/snapshot) + client snapshot interpolation.
// v4: per-player animation blend state (smooth/smoothFactor) in snapshots.
// v5: LobbyState match options (difficulty/duration) + Options lobby phase.
// v6: in-match substitutions (Request/CancelSubstitution, Snapshot.substitutions).
// v7: pre-match hub: LobbyState.hubVote, hub votes, PlanSwap relay.
// v8: game plan opens locally per peer (no shared open flag / close vote).
// v9: per-player fatigue in snapshots (game plan shows match condition).
// v10: tactical scheme relay (PlanScheme), pre-match and in-match.
// v11: designated-role relay (PlanRole), pre-match and in-match.
// v12: designated roles in the snapshot (late/reconnecting client reconciliation).
// v13: PlayerDataRaw.tmId (player photo key) in the team setup stream.
// v14: kits are a local-only preference per peer; removed the kit fields from
//      NetLobbyState, NetMatchSetup and NetMatchEnvironment.
// v15: snapshot carries the set-piece identity (e_SetPiece type + actual taker
//      team/slot) instead of the inSetPiece bool, which is now derived.
// v16: input frame carries the set-piece taker-menu choice (squad slot, -1 none)
//      so a thin client's taker change reaches the host over the input channel.
// v17: referee card state (type + mirror) in snapshots.
// v18: PauseState carries whether the pause is a between-periods break, so the
//      thin client shows the same break screen as the host.
// v19: TeamDataRaw carries the shell-computed formation and final player stats,
//      so a match can be built from the package without recalculation.
// v20: in-match game-plan commit (ordered edit list applied on READY) and
//      queued substitutions relayed in the snapshot.
// v21: penalty shootout state (sides, phase, score, kick log) in snapshots, so a
//      thin client's side-relative presentation (set-piece camera, aim) matches;
//      plus Snapshot.gameOver (the client never runs the ending referee) and
//      Snapshot.choiceCursor (the host's 90:00 draw-choice tile, mirrored).
// v22: red cards (team + database id) in snapshots for the client scoreboard and
//      kickoff banner.
// v23: referee prepare state (active, desired set piece, team, prepare time) in
//      snapshots, so a thin client opens the pre-kickoff board before the whistle
//      and knows which side defends a penalty.
// v24: shootout order pending flag for the 120' draw order screen (the host
//      keeps the queue; the client only waits and joins).
// v25: each peer configures its own shootout order in parallel; the client
//      sends it over e_NetMessage_ShootoutOrder instead of only waiting.
// v26: the host's per-team order-prepared flags in snapshots, so both peers
//      show the opponent plate as READY only after that side confirmed.
// v27: the order message carries ready=true/false, so un-readying a side also
//      clears its prepared flag instead of leaving the series startable.
// v28: open-play action charge ratio/slot per team in snapshots.
// v29: free-kick low-shot flag and curl accumulator in snapshots.
// v30: Keeper v2 bodyPitch on SnapshotPlayer + SnapshotKeeperIk[2] in Snapshot.
// v31: career 3D match LAN support: e_NetMessage_CareerPayload (flat JSON
//      payload for the current match), NetLobbyState.careerMode (skipping
//      Team Select and preserving locked career teams across Sides/Options
//      transitions), and skipping dataVersion/dataHash checks in career mode.
// v32: LobbyState carries active DB datapack id (<=64 UTF-8), 16-hex hash and
//      hostHasCustomVisuals flag + chunked binary blob transfer
//      (e_NetMessage_BlobChunk) for ephemeral MatchBundle and CatalogIndex.
const int net_protocolVersion = 32;
const uint8_t net_blobKind_MatchBundle = 1;
const uint8_t net_blobKind_CatalogIndex = 2;
const uint32_t net_blobChunkSize = 24576; // 24 KB per reliable chunk (16-32 KB range)
const uint32_t net_blobMaxBytes = 4 * 1024 * 1024; // 4 MB hard cap
const unsigned long net_blobTimeout_ms = 10000; // 10 s receive timeout
const uint16_t net_defaultPort = 27015;
const int net_maxPlayers = 4;
const int net_maxHumansPerTeam = 2;
const int net_keepaliveInterval_ms = 500;
const int net_disconnectTimeout_ms = 5000;
const int net_snapshotRate_hz = 100;
const int net_inputRate_hz = 100;
// Interpolation buffer B: the client renders this far behind the newest
// snapshot so a late/lost datagram can be smoothed over. 0 = off: the client
// holds the newest snapshot ("hold last", like the old TCP path) and packet
// loss costs at most one tick. >0 blends two snapshots at (now - B); host then
// carries +B in its input delay (client does not, it already renders B behind).
const int net_interpolationBuffer_ms = 40;

struct NetAddress {
  NetAddress() : port(0) {}
  NetAddress(const std::string &ip, uint16_t port) : ip(ip), port(port) {}

  std::string ip;
  uint16_t port;
};

enum e_NetMessageType {
  e_NetMessage_ClientHello = 1,
  e_NetMessage_ServerHello,
  e_NetMessage_Catalog,
  e_NetMessage_LobbyAction,
  e_NetMessage_LobbyState,
  e_NetMessage_MatchSetup,
  e_NetMessage_AnimationTable,
  e_NetMessage_MatchEnvironment,
  e_NetMessage_SetupAck,
  e_NetMessage_InputFrame,
  e_NetMessage_Snapshot,
  e_NetMessage_PlanSwap,
  e_NetMessage_ReliableEvent,
  e_NetMessage_PauseRequest,
  e_NetMessage_PauseState,
  e_NetMessage_ReplayStop,
  e_NetMessage_Keepalive,
  e_NetMessage_PlanScheme,
  e_NetMessage_PlanRole,
  e_NetMessage_PlanCommit,
  // Client -> host: its confirmed penalty-shootout order for its own team.
  e_NetMessage_ShootoutOrder,
  // Host -> client: flat UTF-8 JSON career match payload (<= 512 KiB).
  e_NetMessage_CareerPayload = 22,
  // Host -> clients: chunked binary blob transfer (MatchBundle / CatalogIndex).
  e_NetMessage_BlobChunk = 23
};

enum e_NetConnectionState {
  e_NetConnectionState_Disconnected,
  e_NetConnectionState_Connecting,
  e_NetConnectionState_Handshaking,
  e_NetConnectionState_Connected
};

struct NetInputFrame {
  NetInputFrame() : buttons(0), takerSlot(-1) {}

  uint32_t buttons;
  blunted::Vector3 direction;
  // Set-piece taker menu (#30): squad slot within the sender's team, or -1 for none. Persists while
  // the set piece lasts so a lost datagram cannot drop the choice.
  int takerSlot;
};

// A snapshot datagram as received by the client: raw payload bytes plus the
// host's own snapshot time (the fixed-rate timeline used for interpolation) and
// the client-steady-clock arrival time (diagnostics / buffer warm-up).
struct NetRawSnapshot {
  NetRawSnapshot() : recvTime_ms(0), hostTime_ms(0) {}
  NetRawSnapshot(unsigned long recvTime_ms, unsigned long hostTime_ms, const std::vector<uint8_t> &bytes)
      : recvTime_ms(recvTime_ms), hostTime_ms(hostTime_ms), bytes(bytes) {}

  unsigned long recvTime_ms;
  unsigned long hostTime_ms;
  std::vector<uint8_t> bytes;
};

#endif
