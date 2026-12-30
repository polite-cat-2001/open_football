#ifndef _HPP_NETSERVER
#define _HPP_NETSERVER

#include <asio.hpp>
#ifdef GetObject
#undef GetObject
#endif
#ifdef SendMessage
#undef SendMessage
#endif
#include <memory>
#include <mutex>
#include <thread>

#include <atomic>
#include <map>
#include <string>
#include <vector>

#include "netmessages.hpp"
#include "nettypes.hpp"

class NetServerConnection;
class NetHIDDevice;

// A client substitution intent, attributed to the requesting peer. The host
// validates team ownership and resolves slots to runtime player ids before
// queueing it on the Match.
struct NetSubRequest {
  NetSubRequest() : playerId(0), teamID(0), outSlot(-1), inSlot(-1), cancel(false) {}

  uint32_t playerId;
  int teamID;
  int outSlot;
  int inSlot;
  bool cancel;
};

// A client pre-match lineup swap, attributed to the requesting peer. The host
// menu layer validates side ownership, applies it to its MatchData and relays it.
struct NetPlanSwapRequest {
  NetPlanSwapRequest() : playerId(0), side(0), dbA(-1), dbB(-1) {}

  uint32_t playerId;
  int side;
  int dbA;
  int dbB;
};

// A client tactical scheme pick, attributed to the requesting peer. The host
// menu layer validates side ownership, applies it and relays it.
struct NetPlanSchemeRequest {
  NetPlanSchemeRequest() : playerId(0), side(0), scheme(-1) {}

  uint32_t playerId;
  int side;
  int scheme;
};

// A client designated-role pick, attributed to the requesting peer. The host
// menu layer validates side ownership, applies it and relays it.
struct NetPlanRoleRequest {
  NetPlanRoleRequest() : playerId(0), side(0), role(-1), slot(-1) {}

  uint32_t playerId;
  int side;
  int role;
  int slot;
};

// A client in-match game-plan commit, attributed to the requesting peer. The
// host menu layer validates side ownership and applies the ordered edit list.
struct NetPlanCommitRequest {
  NetPlanCommitRequest() : playerId(0) {}

  uint32_t playerId;
  NetPlanCommit commit;
};

// A client's confirmed shootout order, attributed to the requesting peer.
struct NetShootoutOrderRequest {
  NetShootoutOrderRequest() : playerId(0) {}

  uint32_t playerId;
  NetShootoutOrder order;
};

class NetServer {

  public:
    explicit NetServer(uint16_t port);
    ~NetServer();

    bool Start();
    void Stop();
    bool IsRunning() const { return running.load(); }
    uint16_t GetPort() const { return port; }

    NetLobbyState GetLobbyState();
    void ApplyLobbyAction(const NetLobbyAction &action);

    bool SetCareerPayload(const std::string &payloadJson, int homeTeamId, int awayTeamId, float difficulty, float duration);
    void ClearCareerPayload();
    bool IsCareerMode() const { return careerMode.load(); }
    std::string GetCareerPayload();

    void SetCatalog(const std::vector<NetCatalogEntry> &catalog);
    std::vector<NetCatalogEntry> GetCatalog();
    void SetHostName(const std::string &name);
    void SetLobbyDatapack(const std::string &id, const std::string &hash, bool hostHasCustomVisuals = false);
    // Reliable chunked blob transfer (host -> all connected clients, 24 KB chunks, <= 4 MB).
    bool BroadcastBlob(uint8_t kind, const std::vector<uint8_t> &payload);

    // Reliable broadcast on the control channel. Safe to call from any thread.
    void BroadcastMessage(e_NetMessageType type, NetBuffer &body);

    // Realtime snapshot on the UDP channel; peers whose UDP endpoint is not yet
    // known get it on the reliable TCP channel instead. Any thread.
    void BroadcastSnapshot(NetBuffer &body);

    // True once a UDP datagram (Hello / input) from that peer has been seen, so
    // snapshots go over UDP. Diagnostics/tests.
    bool HasUdpEndpoint(uint32_t sessionId);

    // One virtual input device per connected client, created on handshake.
    std::shared_ptr<NetHIDDevice> GetHIDevice(uint32_t sessionId);
    std::vector<std::shared_ptr<NetHIDDevice> > GetHIDevices();

    // Any peer may request pause; the host applies and broadcasts the state.
    void BroadcastPause(bool paused, bool phaseBreak);
    bool ConsumePauseRequest(bool &paused);

    // Any peer skipping a replay tells the host, which broadcasts it to all.
    void BroadcastReplayStop();
    bool ConsumeReplayStop();

    // Fairness: max one-way delay estimate (RTT/2) over all connected clients,
    // used to delay the host's own input so no peer gains a ping advantage.
    int GetMaxClientRtt_ms();

    // A client vanished (socket error or keepalive timeout). Consumed by the
    // game task so a match in progress can pause and re-open side selection.
    bool ConsumeDisconnectedPlayer(uint32_t &playerId);

    // A client finished the handshake. Consumed by the game task so a match in
    // progress can pause and hand the newcomer the current match state.
    bool ConsumeJoinedPlayer(uint32_t &playerId);

    // Drop pending join/disconnect events (called when a match starts, so lobby
    // churn never triggers a spurious mid-match pause).
    void ClearRosterEvents();

    // A disconnected client's HID device must outlive the connection until the
    // host has re-bound controllers (the team holds a raw IHIDevice*). These
    // kept-alive devices are dropped once rebinding is done.
    void ClearRetiredDevices();

    // In-match side selection mode: keeps the lobby in the Sides phase.
    void SetSideSelectMode(bool on);

    // Resume vote: while paused every peer votes to continue; the match resumes
    // once all of them have. Reset when a new pause begins.
    void ResetResumeVotes();
    bool ConsumeAllResumeReady();

    // A peer left side selection; the host applies sides and stays paused.
    bool ConsumeSideSelectCancel();

    // Substitution intents from clients, consumed by the host's game task.
    bool ConsumeSubRequest(NetSubRequest &request);

    // Pre-match hub. The host menu layer consumes client lineup swaps, validates
    // ownership, applies them and calls BroadcastPlanSwap so everyone mirrors it.
    bool ConsumePlanSwapRequest(NetPlanSwapRequest &request);
    void BroadcastPlanSwap(const NetPlanSwap &swap);

    // Client tactical scheme picks, consumed by the host menu layer, which
    // validates ownership, applies them and calls BroadcastPlanScheme.
    bool ConsumePlanSchemeRequest(NetPlanSchemeRequest &request);
    void BroadcastPlanScheme(const NetPlanScheme &scheme);

    // Client designated-role picks, consumed by the host menu layer, which
    // validates ownership, applies them and calls BroadcastPlanRole.
    bool ConsumePlanRoleRequest(NetPlanRoleRequest &request);
    void BroadcastPlanRole(const NetPlanRole &role);

    // In-match plan commits, consumed by the host menu layer on the game thread.
    bool ConsumePlanCommit(NetPlanCommitRequest &request);
  bool ConsumeShootoutOrder(NetShootoutOrderRequest &request);

    // All peers agreed on a hub action (e_NetHubVote); consumed once by the host.
    bool ConsumeHubVoteResult(int &vote);

    // Send one control message to a single peer (host -> one client).
    void SendToPlayer(uint32_t playerId, e_NetMessageType type, NetBuffer &body);

  private:
    friend class NetServerConnection;

    void Run();
    void StartPingTimer();
    void SchedulePingTimer();
    void HandlePingTimer(const asio::error_code &error);
    void StartUdp();
    void StartUdpReceive();
    void HandleUdpReceive(const asio::error_code &error, std::size_t bytesTransferred);
    void DoSendUdp(std::shared_ptr<std::vector<uint8_t> > packet, const asio::ip::udp::endpoint &endpoint);
    void DoAccept();
    void HandleAccept(std::shared_ptr<NetServerConnection> connection, const asio::error_code &error);
    void HandleClientHello(std::shared_ptr<NetServerConnection> connection, const NetClientHello &hello);
    void HandleLobbyAction(std::shared_ptr<NetServerConnection> connection, const NetLobbyAction &action);
    void HandlePlanCommit(std::shared_ptr<NetServerConnection> connection, const NetPlanCommit &commit);
  void HandleShootoutOrder(std::shared_ptr<NetServerConnection> connection, const NetShootoutOrder &order);
    void HandleInputFrame(std::shared_ptr<NetServerConnection> connection, const NetInputFrame &frame);
    void HandlePauseRequest(bool paused);
    void HandleReplayStop();
    void RemoveConnection(std::shared_ptr<NetServerConnection> connection);
    void RemovePlayer(uint32_t playerId);
    void BroadcastLobbyState();
    void SendBlobToConnection(std::shared_ptr<NetServerConnection> connection, uint8_t kind, uint32_t transferId, const std::vector<uint8_t> &payload);
    void RecomputeChoppers();
    void RecomputeResumeReady(); // caller holds lobbyMutex

    uint16_t port;
    std::atomic<bool> running;
    asio::io_context ioContext;
    std::shared_ptr<asio::ip::tcp::acceptor> acceptor;
    std::shared_ptr<asio::ip::udp::socket> udpSocket;
    std::vector<uint8_t> udpRecvBuffer;
    asio::ip::udp::endpoint udpSenderEndpoint;
    std::shared_ptr<asio::executor_work_guard<asio::io_context::executor_type> > workGuard;
    std::thread ioThread;
    std::shared_ptr<asio::steady_timer> pingTimer;

    std::mutex udpMutex;
    std::map<uint32_t, asio::ip::udp::endpoint> udpEndpoints; // session -> client UDP address
    std::map<uint32_t, uint32_t> udpLastInputSeq;                    // session -> last applied input seq
    uint32_t snapshotSeq = 0;

    std::mutex connectionsMutex;
    std::vector<std::shared_ptr<NetServerConnection> > connections;
    uint32_t nextSessionId;

    std::mutex lobbyMutex;
    NetLobbyState lobbyState;
    std::vector<NetCatalogEntry> catalog;
    std::atomic<bool> careerMode{false};
    std::string careerPayload; // guarded by lobbyMutex

    std::mutex pauseMutex;
    bool pauseRequestPending;
    bool pauseRequestState;

    std::mutex replayMutex;
    bool replayStopPending;

    std::mutex resumeMutex;
    bool allResumeReadyPending;
    bool sideSelectCancelPending;

    std::mutex subRequestMutex;
    std::vector<NetSubRequest> subRequests;

    std::mutex planSwapMutex;
    std::vector<NetPlanSwapRequest> planSwapRequests;

    std::mutex planSchemeMutex;
    std::vector<NetPlanSchemeRequest> planSchemeRequests;

    std::mutex planRoleMutex;
    std::vector<NetPlanRoleRequest> planRoleRequests;

    std::mutex planCommitMutex;
    std::vector<NetPlanCommitRequest> planCommitRequests;

    std::mutex shootoutOrderMutex;
    std::vector<NetShootoutOrderRequest> shootoutOrderRequests;

    std::mutex hubVoteMutex;
    bool hubVoteResultPending;
    int hubVoteResult;

    std::mutex disconnectMutex;
    std::vector<uint32_t> disconnectedPlayers;
    std::vector<uint32_t> joinedPlayers;

    std::mutex retiredMutex;
    std::vector<std::shared_ptr<NetHIDDevice> > retiredDevices;

    std::mutex blobMutex;
    uint32_t nextBlobTransferId = 1;
    std::vector<uint8_t> cachedCatalogIndexBlob;
    uint32_t cachedCatalogIndexTransferId = 0;
};

#endif
