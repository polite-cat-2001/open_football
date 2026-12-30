#ifndef _HPP_NETCLIENT
#define _HPP_NETCLIENT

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
#include <deque>
#include <map>
#include <vector>

#include "netmessages.hpp"
#include "nettypes.hpp"

class NetClient {

  public:
    NetClient();
    ~NetClient();

    bool Connect(const NetAddress &address);
    void Disconnect();
    bool IsRunning() const { return running.load(); }
    e_NetConnectionState GetState() const { return state.load(); }
    // Copies on purpose: these are written by the io thread, read by the game /
    // menu thread. Returning references would race (netclient.cpp used to do so).
    NetServerHello GetServerHello() const;
    NetLobbyState GetLobbyState() const;
    std::vector<NetCatalogEntry> GetCatalog() const;
    std::string GetCareerPayload() const;
    uint32_t GetPlayerId() const { return playerId.load(); }

    // Round-trip time to the host (-1 until the first ping is echoed).
    int GetRtt_ms() const { return rtt_ms.load(); }

    void SetPlayerName(const std::string &name) { playerName = name; }

    void SendLobbyAction(const NetLobbyAction &action);
    void SendPlanCommit(const NetPlanCommit &commit);
  // The client's own penalty order for the pre-series screen.
  void SendShootoutOrder(const NetShootoutOrder &order);
    void SendInputFrame(const NetInputFrame &frame);
    void SendPauseRequest(bool paused);
    void SendReplayStop();

    // Match startup and realtime snapshot intake. All of these are one-shot
    // "consume" reads so the game thread can never lose an event by polling twice.
    bool ConsumeMatchSetup(NetMatchSetup &setup);
    bool ConsumeAnimationTable(std::vector<std::string> &names);
    // Moves every snapshot received since the last call (UDP, with a TCP
    // fallback until the host learns our UDP endpoint) to the caller. Each entry
    // carries the local steady-clock arrival time for interpolation.
    void DrainSnapshots(std::deque<NetRawSnapshot> &out);
    bool ConsumeEnvironment(NetMatchEnvironment &environment);
    bool ConsumePauseState(bool &paused, bool &phaseBreak);
    bool ConsumeReplayStop();
    // Authoritative pre-match lineup swaps relayed by the host (host-applied
    // client edits). One-shot reads, applied to the local MatchData.
    bool ConsumePlanSwap(NetPlanSwap &swap);
    // Authoritative tactical scheme picks relayed by the host. One-shot reads.
    bool ConsumePlanScheme(NetPlanScheme &scheme);
    // Authoritative designated-role picks relayed by the host. One-shot reads.
    bool ConsumePlanRole(NetPlanRole &role);

    // Chunked binary blob intake (MatchBundle / CatalogIndex).
    // state: 0=idle, 1=receiving, 2=ready, 3=timeout, 4=error.
    void GetBlobProgress(uint8_t kind, int &outState, uint32_t &outReceived, uint32_t &outTotal);
    bool ConsumeBlob(uint8_t kind, std::vector<uint8_t> &out);

  private:
    void Run();
    void StartPingTimer();
    void SchedulePingTimer();
    void HandlePingTimer(const asio::error_code &error);
    void SendPing();
    void SendPong(uint32_t echoSeq);
    void HandleKeepalive(const NetKeepalive &keepalive);
    void StartUdp();
    void StartUdpReceive();
    void HandleUdpReceive(const asio::error_code &error, std::size_t bytesTransferred);
    void SendUdpHello();
    void DoSendUdp(std::shared_ptr<std::vector<uint8_t> > packet);
    void DoConnect(const std::string &ip, uint16_t port);
    void HandleConnect(const asio::error_code &error);
    void SendClientHello();
    void SendMessage(e_NetMessageType type, NetBuffer &body);
    void Enqueue(std::shared_ptr<std::vector<uint8_t> > packet);
    void ReadHeader();
    void HandleHeader(const asio::error_code &error);
    void HandleBody(const asio::error_code &error);
    void Dispatch(e_NetMessageType type, NetBuffer &buffer);
    void HandleBlobChunk(const NetBlobChunk &chunk);
    void Fail(const e_NetRejectReason reason, const std::string &reasonText);
    void DoWrite();
    void HandleWrite(const asio::error_code &error);

    NetAddress address;
    std::atomic<bool> running;
    std::atomic<e_NetConnectionState> state;
    asio::io_context ioContext;
    asio::ip::tcp::socket socket;
    asio::ip::tcp::resolver resolver;
    std::shared_ptr<asio::ip::udp::socket> udpSocket;
    asio::ip::udp::endpoint hostUdpEndpoint;
    bool hostUdpResolved = false;
    std::vector<uint8_t> udpRecvBuffer;
    asio::ip::udp::endpoint udpSenderEndpoint;
    std::atomic<bool> udpReady{false}; // received at least one snapshot over UDP
    uint32_t inputSeq = 0;
    std::shared_ptr<asio::executor_work_guard<asio::io_context::executor_type> > workGuard;
    std::thread ioThread;
    std::shared_ptr<asio::steady_timer> pingTimer;

    std::atomic<int> rtt_ms{-1};
    std::atomic<unsigned long> lastPacketTime_ms{0};
    uint32_t pingSeq = 0;
    uint32_t lastReceivedSeq = 0;
    std::map<uint32_t, unsigned long> pingSent;

    uint8_t header[4];
    std::vector<uint8_t> body;
    std::deque<std::shared_ptr<std::vector<uint8_t> > > writeQueue;

    // serverHello/lobbyState/catalog are written on the io thread; stateMutex
    // serializes access with the game/menu thread (getters return copies).
    mutable std::mutex stateMutex;
    NetServerHello serverHello;
    NetLobbyState lobbyState;
    std::vector<NetCatalogEntry> catalog;
    std::string careerPayload;
    std::string playerName;
    std::atomic<uint32_t> playerId;

    std::mutex pendingMutex;
    bool matchStartPending;
    NetMatchSetup matchSetup;
    bool animationTablePending;
    std::vector<std::string> animationTable;
    std::deque<NetRawSnapshot> snapshotBuffer; // guarded by pendingMutex
    bool environmentPending;
    NetMatchEnvironment environment;
    bool pauseStatePending;
    bool pauseState;
    bool pauseStatePhaseBreak;
    bool replayStopPending;
    std::deque<NetPlanSwap> planSwaps; // guarded by pendingMutex
    std::deque<NetPlanScheme> planSchemes; // guarded by pendingMutex
    std::deque<NetPlanRole> planRoles; // guarded by pendingMutex

    struct BlobReceiver {
      uint32_t transferId = 0;
      uint32_t totalBytes = 0;
      uint32_t receivedBytes = 0;
      unsigned long lastChunkTime_ms = 0;
      int state = 0; // 0=idle, 1=receiving, 2=ready, 3=timeout, 4=error
      std::vector<uint8_t> buffer;
      std::vector<uint8_t> completed;
      bool hasCompleted = false;
    };
    BlobReceiver *SelectBlobReceiver(uint8_t kind);
    BlobReceiver matchBundleRecv;  // guarded by pendingMutex
    BlobReceiver catalogIndexRecv; // guarded by pendingMutex
};

#endif
