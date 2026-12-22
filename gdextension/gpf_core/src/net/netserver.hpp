#ifndef _HPP_NETSERVER
#define _HPP_NETSERVER

#include <boost/asio.hpp>
#include <boost/shared_ptr.hpp>
#include <boost/thread.hpp>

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

    void SetCatalog(const std::vector<NetCatalogEntry> &catalog);
    std::vector<NetCatalogEntry> GetCatalog();
    void SetHostName(const std::string &name);

    // Reliable broadcast on the control channel. Safe to call from any thread.
    void BroadcastMessage(e_NetMessageType type, NetBuffer &body);

    // Realtime snapshot on the UDP channel; peers whose UDP endpoint is not yet
    // known get it on the reliable TCP channel instead. Any thread.
    void BroadcastSnapshot(NetBuffer &body);

    // True once a UDP datagram (Hello / input) from that peer has been seen, so
    // snapshots go over UDP. Diagnostics/tests.
    bool HasUdpEndpoint(uint32_t sessionId);

    // One virtual input device per connected client, created on handshake.
    boost::shared_ptr<NetHIDDevice> GetHIDevice(uint32_t sessionId);
    std::vector<boost::shared_ptr<NetHIDDevice> > GetHIDevices();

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
    void HandlePingTimer(const boost::system::error_code &error);
    void StartUdp();
    void StartUdpReceive();
    void HandleUdpReceive(const boost::system::error_code &error, std::size_t bytesTransferred);
    void DoSendUdp(boost::shared_ptr<std::vector<uint8_t> > packet, const boost::asio::ip::udp::endpoint &endpoint);
    void DoAccept();
    void HandleAccept(boost::shared_ptr<NetServerConnection> connection, const boost::system::error_code &error);
    void HandleClientHello(boost::shared_ptr<NetServerConnection> connection, const NetClientHello &hello);
    void HandleLobbyAction(boost::shared_ptr<NetServerConnection> connection, const NetLobbyAction &action);
    void HandlePlanCommit(boost::shared_ptr<NetServerConnection> connection, const NetPlanCommit &commit);
  void HandleShootoutOrder(boost::shared_ptr<NetServerConnection> connection, const NetShootoutOrder &order);
    void HandleInputFrame(boost::shared_ptr<NetServerConnection> connection, const NetInputFrame &frame);
    void HandlePauseRequest(bool paused);
    void HandleReplayStop();
    void RemoveConnection(boost::shared_ptr<NetServerConnection> connection);
    void RemovePlayer(uint32_t playerId);
    void BroadcastLobbyState();
    void RecomputeChoppers();
    void RecomputeResumeReady(); // caller holds lobbyMutex

    uint16_t port;
    std::atomic<bool> running;
    boost::asio::io_context ioContext;
    boost::shared_ptr<boost::asio::ip::tcp::acceptor> acceptor;
    boost::shared_ptr<boost::asio::ip::udp::socket> udpSocket;
    std::vector<uint8_t> udpRecvBuffer;
    boost::asio::ip::udp::endpoint udpSenderEndpoint;
    boost::shared_ptr<boost::asio::executor_work_guard<boost::asio::io_context::executor_type> > workGuard;
    boost::thread ioThread;
    boost::shared_ptr<boost::asio::steady_timer> pingTimer;

    boost::mutex udpMutex;
    std::map<uint32_t, boost::asio::ip::udp::endpoint> udpEndpoints; // session -> client UDP address
    std::map<uint32_t, uint32_t> udpLastInputSeq;                    // session -> last applied input seq
    uint32_t snapshotSeq = 0;

    boost::mutex connectionsMutex;
    std::vector<boost::shared_ptr<NetServerConnection> > connections;
    uint32_t nextSessionId;

    boost::mutex lobbyMutex;
    NetLobbyState lobbyState;
    std::vector<NetCatalogEntry> catalog;

    boost::mutex pauseMutex;
    bool pauseRequestPending;
    bool pauseRequestState;

    boost::mutex replayMutex;
    bool replayStopPending;

    boost::mutex resumeMutex;
    bool allResumeReadyPending;
    bool sideSelectCancelPending;

    boost::mutex subRequestMutex;
    std::vector<NetSubRequest> subRequests;

    boost::mutex planSwapMutex;
    std::vector<NetPlanSwapRequest> planSwapRequests;

    boost::mutex planSchemeMutex;
    std::vector<NetPlanSchemeRequest> planSchemeRequests;

    boost::mutex planRoleMutex;
    std::vector<NetPlanRoleRequest> planRoleRequests;

    boost::mutex planCommitMutex;
    std::vector<NetPlanCommitRequest> planCommitRequests;

    boost::mutex shootoutOrderMutex;
    std::vector<NetShootoutOrderRequest> shootoutOrderRequests;

    boost::mutex hubVoteMutex;
    bool hubVoteResultPending;
    int hubVoteResult;

    boost::mutex disconnectMutex;
    std::vector<uint32_t> disconnectedPlayers;
    std::vector<uint32_t> joinedPlayers;

    boost::mutex retiredMutex;
    std::vector<boost::shared_ptr<NetHIDDevice> > retiredDevices;
};

#endif
