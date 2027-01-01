#include "netserver.hpp"

#include <memory>

#include <algorithm>
#include <chrono>
#include <deque>
#include <map>

#include "netassets.hpp"
#include "nethiddevice.hpp"
#include "netudp.hpp"

#include "base/utils.hpp"

namespace {
const size_t kHeaderSize = 4;

unsigned long SteadyNow_ms() {
  return (unsigned long)std::chrono::duration_cast<std::chrono::milliseconds>(
      std::chrono::steady_clock::now().time_since_epoch()).count();
}
}

class NetServerConnection : public std::enable_shared_from_this<NetServerConnection> {

  public:
    NetServerConnection(asio::io_context &ioContext, NetServer *server)
        : socket(ioContext), server(server), sessionId(0) {}

    asio::ip::tcp::socket &GetSocket() { return socket; }

    uint32_t GetSessionId() const { return sessionId; }
    void SetSessionId(uint32_t id) { sessionId = id; }

    std::shared_ptr<NetHIDDevice> GetHIDevice() const { return hidDevice; }
    void SetHIDevice(std::shared_ptr<NetHIDDevice> device) { hidDevice = device; }

    int GetRtt_ms() const { return rtt_ms.load(); }
    unsigned long GetLastPacketTime_ms() const { return lastPacketTime_ms.load(); }
    void Touch() { lastPacketTime_ms.store(SteadyNow_ms()); }

    void SendPing() {
      NetKeepalive keepalive;
      keepalive.seq = ++pingSeq;
      keepalive.echo = lastReceivedSeq;
      pingSent[keepalive.seq] = SteadyNow_ms();
      if (pingSent.size() > 64) pingSent.erase(pingSent.begin());

      NetBuffer buffer;
      WriteKeepalive(buffer, keepalive);
      SendMessage(e_NetMessage_Keepalive, buffer);
    }

    // Reply to a ping immediately (seq 0 marks it as a pong, so it never
    // triggers another reply). Waiting for the next periodic keepalive would
    // inflate the measured RTT by up to a whole keepalive interval.
    void SendPong(uint32_t echoSeq) {
      NetKeepalive keepalive;
      keepalive.seq = 0;
      keepalive.echo = echoSeq;
      NetBuffer buffer;
      WriteKeepalive(buffer, keepalive);
      SendMessage(e_NetMessage_Keepalive, buffer);
    }

    void HandleKeepalive(const NetKeepalive &keepalive) {
      Touch();
      if (keepalive.seq != 0) {
        lastReceivedSeq = keepalive.seq;
        SendPong(keepalive.seq);
      }
      if (keepalive.echo != 0) {
        std::map<uint32_t, unsigned long>::iterator iter = pingSent.find(keepalive.echo);
        if (iter != pingSent.end()) {
          rtt_ms.store((int)(SteadyNow_ms() - iter->second));
          pingSent.erase(iter);
        }
      }
    }

    void Start() {
      Touch();
      ReadHeader();
    }

    void SendMessage(e_NetMessageType type, NetBuffer &body) {
      std::shared_ptr<std::vector<uint8_t> > payload = std::make_shared<std::vector<uint8_t> >();
      payload->push_back((uint8_t)type);
      const std::vector<uint8_t> &bodyData = body.Data();
      payload->insert(payload->end(), bodyData.begin(), bodyData.end());

      std::shared_ptr<std::vector<uint8_t> > packet = std::make_shared<std::vector<uint8_t> >();
      packet->resize(kHeaderSize + payload->size());
      NetWriteU32LE(&packet->at(0), (uint32_t)payload->size());
      std::copy(payload->begin(), payload->end(), packet->begin() + kHeaderSize);

      asio::post(socket.get_executor(),
          [self = shared_from_this(), packet]() { self->Enqueue(packet); });
    }

  private:
    void Enqueue(std::shared_ptr<std::vector<uint8_t> > packet) {
      bool writeInProgress = !writeQueue.empty();
      writeQueue.push_back(packet);
      if (!writeInProgress) DoWrite();
    }

    void ReadHeader() {
      asio::async_read(socket, asio::buffer(header, kHeaderSize),
          [self = shared_from_this()](const asio::error_code &error, std::size_t) {
            self->HandleHeader(error);
          });
    }

    void HandleHeader(const asio::error_code &error) {
      if (error) { server->RemoveConnection(shared_from_this()); return; }
      uint32_t length = NetReadU32LE(header);
      if (length == 0 || length > 1024 * 1024) { server->RemoveConnection(shared_from_this()); return; }
      body.resize(length);
      asio::async_read(socket, asio::buffer(body),
          [self = shared_from_this()](const asio::error_code &error, std::size_t) {
            self->HandleBody(error);
          });
    }

    void HandleBody(const asio::error_code &error) {
      if (error) { server->RemoveConnection(shared_from_this()); return; }
      if (!body.empty()) {
        Touch();
        e_NetMessageType type = (e_NetMessageType)body[0];
        NetBuffer buffer;
        buffer.Data().assign(body.begin() + 1, body.end());
        buffer.ResetRead();
        Dispatch(type, buffer);
      }
      ReadHeader();
    }

    void Dispatch(e_NetMessageType type, NetBuffer &buffer) {
      if (type == e_NetMessage_ClientHello) {
        NetClientHello hello = ReadClientHello(buffer);
        server->HandleClientHello(shared_from_this(), hello);
      } else if (type == e_NetMessage_LobbyAction) {
        NetLobbyAction action = ReadLobbyAction(buffer);
        server->HandleLobbyAction(shared_from_this(), action);
      } else if (type == e_NetMessage_PlanCommit) {
        NetPlanCommit commit = ReadPlanCommit(buffer);
        server->HandlePlanCommit(shared_from_this(), commit);
      } else if (type == e_NetMessage_ShootoutOrder) {
        NetShootoutOrder order = ReadShootoutOrder(buffer);
        server->HandleShootoutOrder(shared_from_this(), order);
      } else if (type == e_NetMessage_InputFrame) {
        NetInputFrame frame = ReadInputFrame(buffer);
        server->HandleInputFrame(shared_from_this(), frame);
      } else if (type == e_NetMessage_PauseRequest) {
        server->HandlePauseRequest(buffer.GetBool());
      } else if (type == e_NetMessage_ReplayStop) {
        server->HandleReplayStop();
      } else if (type == e_NetMessage_Keepalive) {
        HandleKeepalive(ReadKeepalive(buffer));
      }
    }

    void DoWrite() {
      if (writeQueue.empty()) return;
      asio::async_write(socket, asio::buffer(*writeQueue.front()),
          [self = shared_from_this()](const asio::error_code &error, std::size_t) {
            self->HandleWrite(error);
          });
    }

    void HandleWrite(const asio::error_code &error) {
      if (error) { server->RemoveConnection(shared_from_this()); return; }
      writeQueue.pop_front();
      if (!writeQueue.empty()) DoWrite();
    }

    asio::ip::tcp::socket socket;
    NetServer *server;
    uint32_t sessionId;
    std::shared_ptr<NetHIDDevice> hidDevice;
    uint8_t header[kHeaderSize];
    std::vector<uint8_t> body;
    std::deque<std::shared_ptr<std::vector<uint8_t> > > writeQueue;

    uint32_t pingSeq = 0;
    uint32_t lastReceivedSeq = 0;
    std::map<uint32_t, unsigned long> pingSent;
    std::atomic<int> rtt_ms{-1};
    std::atomic<unsigned long> lastPacketTime_ms{0};
};

NetServer::NetServer(uint16_t port) : port(port), running(false), nextSessionId(1), pauseRequestPending(false), pauseRequestState(false), replayStopPending(false), allResumeReadyPending(false), sideSelectCancelPending(false), hubVoteResultPending(false), hubVoteResult(0) {
}

NetServer::~NetServer() {
  Stop();
}

bool NetServer::Start() {
  if (running.load()) return true;

  asio::error_code error;
  acceptor = std::make_shared<asio::ip::tcp::acceptor>(ioContext);
  asio::ip::tcp::endpoint endpoint(asio::ip::tcp::v4(), port);
  acceptor->open(endpoint.protocol(), error);
  if (error) { acceptor.reset(); return false; }
  acceptor->set_option(asio::ip::tcp::acceptor::reuse_address(true), error);
  acceptor->bind(endpoint, error);
  if (error) { acceptor->close(); acceptor.reset(); return false; }
  acceptor->listen(asio::socket_base::max_listen_connections, error);
  if (error) { acceptor->close(); acceptor.reset(); return false; }

  {
    std::unique_lock<std::mutex> lock(lobbyMutex);
    careerMode.store(false);
    careerPayload.clear();
    lobbyState = NetLobbyState();
    NetLobbyPlayer host;
    host.id = 0;
    host.name = "Host";
    host.side = e_NetSide_Home;
    host.isHost = true;
    lobbyState.players.push_back(host);
    RecomputeChoppers();
  }

  workGuard = std::shared_ptr<asio::executor_work_guard<asio::io_context::executor_type> >(
      new asio::executor_work_guard<asio::io_context::executor_type>(asio::make_work_guard(ioContext)));
  running.store(true);
  StartUdp();
  DoAccept();
  StartPingTimer();
  ioThread = std::thread([this]() { Run(); });
  return true;
}

void NetServer::Stop() {
  if (!running.load()) return;

  running.store(false);

  if (pingTimer) {
    pingTimer->cancel();
  }

  if (acceptor) {
    asio::error_code error;
    acceptor->close(error);
  }

  if (udpSocket) {
    // Close but keep the object alive: a posted DoSendUdp on the io thread may
    // still hold a copy. The socket is freed with the server.
    asio::error_code error;
    udpSocket->close(error);
  }
  {
    std::unique_lock<std::mutex> lock(udpMutex);
    udpEndpoints.clear();
    udpLastInputSeq.clear();
  }

  {
    std::unique_lock<std::mutex> lock(connectionsMutex);
    for (unsigned int i = 0; i < connections.size(); i++) {
      asio::error_code error;
      connections.at(i)->GetSocket().close(error);
    }
    connections.clear();
  }

  {
    std::unique_lock<std::mutex> lock(retiredMutex);
    retiredDevices.clear();
  }

  if (workGuard) workGuard->reset();
  ioContext.stop();
  if (ioThread.joinable()) ioThread.join();
  ioContext.restart();
}

void NetServer::Run() {
  ioContext.run();
}

void NetServer::StartUdp() {
  asio::error_code error;
  udpSocket = std::make_shared<asio::ip::udp::socket>(ioContext);
  udpSocket->open(asio::ip::udp::v4(), error);
  if (error) { udpSocket.reset(); return; }
  udpSocket->set_option(asio::socket_base::reuse_address(true), error);
  udpSocket->bind(asio::ip::udp::endpoint(asio::ip::udp::v4(), port), error);
  if (error) { udpSocket->close(); udpSocket.reset(); return; }
  StartUdpReceive();
}

void NetServer::StartUdpReceive() {
  if (!udpSocket) return;
  udpRecvBuffer.resize(2048);
  udpSocket->async_receive_from(asio::buffer(udpRecvBuffer), udpSenderEndpoint,
      [this](const asio::error_code &error, std::size_t bytesTransferred) {
        HandleUdpReceive(error, bytesTransferred);
      });
}

void NetServer::HandleUdpReceive(const asio::error_code &error, std::size_t bytesTransferred) {
  if (!running.load()) return;
  if (error) { StartUdpReceive(); return; } // e.g. WSAECONNRESET from a peers' ICMP

  uint8_t type = 0;
  uint32_t sessionId = 0, seq = 0;
  if (bytesTransferred >= net_udpHeaderSize &&
      NetReadUdpHeader(udpRecvBuffer.data(), bytesTransferred, type, sessionId, seq)) {
    if (type == e_NetUdpType_Hello || type == e_NetUdpType_Input) {
      // Learn the client's UDP endpoint from the datagram itself (no NAT here:
      // direct LAN / Hamachi). Even a retransmitted Hello just refreshes it.
      {
        std::unique_lock<std::mutex> lock(udpMutex);
        udpEndpoints[sessionId] = udpSenderEndpoint;
      }
      if (type == e_NetUdpType_Input) {
        bool fresh = false;
        {
          std::unique_lock<std::mutex> lock(udpMutex);
          std::map<uint32_t, uint32_t>::iterator iter = udpLastInputSeq.find(sessionId);
          if (iter == udpLastInputSeq.end() || seq >= iter->second) {
            udpLastInputSeq[sessionId] = seq;
            fresh = true;
          }
        }
        if (fresh) {
          NetBuffer buffer;
          buffer.Data().assign(udpRecvBuffer.begin() + net_udpHeaderSize, udpRecvBuffer.begin() + bytesTransferred);
          buffer.ResetRead();
          NetInputFrame frame = ReadInputFrame(buffer);
          std::shared_ptr<NetHIDDevice> device = GetHIDevice(sessionId);
          if (device) device->SetInput(frame);
        }
      }
    }
  }

  StartUdpReceive();
}

void NetServer::DoSendUdp(std::shared_ptr<std::vector<uint8_t> > packet, const asio::ip::udp::endpoint &endpoint) {
  if (!udpSocket) return;
  udpSocket->async_send_to(asio::buffer(*packet), endpoint,
      [packet](const asio::error_code &, std::size_t) {
        (void)packet; // keeps the buffer alive until the async send completes
      });
}

bool NetServer::HasUdpEndpoint(uint32_t sessionId) {
  std::unique_lock<std::mutex> lock(udpMutex);
  return udpEndpoints.find(sessionId) != udpEndpoints.end();
}

void NetServer::BroadcastSnapshot(NetBuffer &body) {
  std::vector<std::shared_ptr<NetServerConnection> > current;
  {
    std::unique_lock<std::mutex> lock(connectionsMutex);
    current = connections;
  }
  if (current.empty()) return;

  const uint32_t seq = ++snapshotSeq;
  const std::vector<uint8_t> &payload = body.Data();

  for (unsigned int i = 0; i < current.size(); i++) {
    uint32_t sessionId = current.at(i)->GetSessionId();
    asio::ip::udp::endpoint endpoint;
    bool hasEndpoint = false;
    {
      std::unique_lock<std::mutex> lock(udpMutex);
      std::map<uint32_t, asio::ip::udp::endpoint>::iterator iter = udpEndpoints.find(sessionId);
      if (iter != udpEndpoints.end()) { endpoint = iter->second; hasEndpoint = true; }
    }
    if (hasEndpoint) {
      std::shared_ptr<std::vector<uint8_t> > packet = std::make_shared<std::vector<uint8_t> >();
      NetWriteUdpHeader(*packet, e_NetUdpType_Snapshot, sessionId, seq);
      packet->insert(packet->end(), payload.begin(), payload.end());
      asio::post(ioContext, [this, packet, endpoint]() { DoSendUdp(packet, endpoint); });
    } else {
      // No UDP datagram from this peer yet: keep it fed over reliable TCP.
      current.at(i)->SendMessage(e_NetMessage_Snapshot, body);
    }
  }
}

void NetServer::StartPingTimer() {
  pingTimer = std::make_shared<asio::steady_timer>(ioContext);
  SchedulePingTimer();
}

void NetServer::SchedulePingTimer() {
  pingTimer->expires_after(std::chrono::milliseconds(net_keepaliveInterval_ms));
  pingTimer->async_wait([this](const asio::error_code &error) { HandlePingTimer(error); });
}

void NetServer::HandlePingTimer(const asio::error_code &error) {
  if (error || !running.load()) return;

  std::vector<std::shared_ptr<NetServerConnection> > current;
  {
    std::unique_lock<std::mutex> lock(connectionsMutex);
    current = connections;
  }

  const unsigned long now_ms = SteadyNow_ms();
  for (unsigned int i = 0; i < current.size(); i++) {
    current.at(i)->SendPing();
    if (now_ms - current.at(i)->GetLastPacketTime_ms() > (unsigned long)net_disconnectTimeout_ms) {
      RemoveConnection(current.at(i));
    }
  }

  SchedulePingTimer();
}

int NetServer::GetMaxClientRtt_ms() {
  int maxRtt = 0;
  std::unique_lock<std::mutex> lock(connectionsMutex);
  for (unsigned int i = 0; i < connections.size(); i++) {
    int rtt = connections.at(i)->GetRtt_ms();
    if (rtt > maxRtt) maxRtt = rtt;
  }
  return maxRtt;
}

bool NetServer::ConsumeDisconnectedPlayer(uint32_t &playerId) {
  std::unique_lock<std::mutex> lock(disconnectMutex);
  if (disconnectedPlayers.empty()) return false;
  playerId = disconnectedPlayers.front();
  disconnectedPlayers.erase(disconnectedPlayers.begin());
  return true;
}

bool NetServer::ConsumeJoinedPlayer(uint32_t &playerId) {
  std::unique_lock<std::mutex> lock(disconnectMutex);
  if (joinedPlayers.empty()) return false;
  playerId = joinedPlayers.front();
  joinedPlayers.erase(joinedPlayers.begin());
  return true;
}

void NetServer::ClearRosterEvents() {
  std::unique_lock<std::mutex> lock(disconnectMutex);
  disconnectedPlayers.clear();
  joinedPlayers.clear();
}

void NetServer::ClearRetiredDevices() {
  std::unique_lock<std::mutex> lock(retiredMutex);
  retiredDevices.clear();
}

void NetServer::SetSideSelectMode(bool on) {
  {
    std::unique_lock<std::mutex> lock(lobbyMutex);
    if (lobbyState.sideSelect == on) return;
    lobbyState.sideSelect = on;
    lobbyState.phase = e_NetLobbyPhase_Sides;
    for (unsigned int i = 0; i < lobbyState.players.size(); i++) {
      lobbyState.players.at(i).ready = false;
      lobbyState.players.at(i).resumeReady = false;
    }
    if (!lobbyState.careerMode) {
      lobbyState.teamReady[0] = false;
      lobbyState.teamReady[1] = false;
    } else {
      lobbyState.teamReady[0] = true;
      lobbyState.teamReady[1] = true;
    }
    lobbyState.revision++;
    RecomputeChoppers();
  }
  {
    std::unique_lock<std::mutex> lock(resumeMutex);
    allResumeReadyPending = false;
    sideSelectCancelPending = false;
  }
  BroadcastLobbyState();
}

bool NetServer::SetCareerPayload(const std::string &payloadJson, int homeTeamId, int awayTeamId, float difficulty, float duration) {
  if (payloadJson.size() > (size_t)net_maxCareerPayloadBytes) {
    return false;
  }
  {
    std::unique_lock<std::mutex> lock(lobbyMutex);
    careerMode.store(true);
    careerPayload = payloadJson;
    lobbyState.careerMode = true;
    lobbyState.teamId[0] = homeTeamId;
    lobbyState.teamId[1] = awayTeamId;
    lobbyState.teamReady[0] = true;
    lobbyState.teamReady[1] = true;
    lobbyState.matchDifficulty = std::clamp(difficulty, 0.0f, 1.0f);
    lobbyState.matchDuration = std::clamp(duration, 0.0f, 1.0f);
    lobbyState.revision++;
  }
  if (running.load()) {
    NetBuffer payloadBuffer;
    WriteCareerPayload(payloadBuffer, payloadJson);
    BroadcastMessage(e_NetMessage_CareerPayload, payloadBuffer);
    BroadcastLobbyState();
  }
  return true;
}

void NetServer::ClearCareerPayload() {
  {
    std::unique_lock<std::mutex> lock(lobbyMutex);
    careerMode.store(false);
    careerPayload.clear();
    lobbyState.careerMode = false;
    lobbyState.revision++;
  }
  if (running.load()) {
    BroadcastLobbyState();
  }
}

std::string NetServer::GetCareerPayload() {
  std::unique_lock<std::mutex> lock(lobbyMutex);
  return careerPayload;
}

void NetServer::RecomputeResumeReady() {
  // caller holds lobbyMutex
  bool allReady = !lobbyState.players.empty() && !lobbyState.sideSelect;
  for (unsigned int i = 0; i < lobbyState.players.size(); i++) {
    if (!lobbyState.players.at(i).resumeReady) { allReady = false; break; }
  }
  std::unique_lock<std::mutex> lock(resumeMutex);
  if (allReady) allResumeReadyPending = true;
}

void NetServer::ResetResumeVotes() {
  {
    std::unique_lock<std::mutex> lock(lobbyMutex);
    for (unsigned int i = 0; i < lobbyState.players.size(); i++) lobbyState.players.at(i).resumeReady = false;
    lobbyState.revision++;
  }
  {
    std::unique_lock<std::mutex> lock(resumeMutex);
    allResumeReadyPending = false;
    sideSelectCancelPending = false;
  }
  BroadcastLobbyState();
}

bool NetServer::ConsumeAllResumeReady() {
  std::unique_lock<std::mutex> lock(resumeMutex);
  if (!allResumeReadyPending) return false;
  allResumeReadyPending = false;
  return true;
}

bool NetServer::ConsumeSideSelectCancel() {
  std::unique_lock<std::mutex> lock(resumeMutex);
  if (!sideSelectCancelPending) return false;
  sideSelectCancelPending = false;
  return true;
}

bool NetServer::ConsumeSubRequest(NetSubRequest &request) {
  std::unique_lock<std::mutex> lock(subRequestMutex);
  if (subRequests.empty()) return false;
  request = subRequests.front();
  subRequests.erase(subRequests.begin());
  return true;
}

bool NetServer::ConsumePlanSwapRequest(NetPlanSwapRequest &request) {
  std::unique_lock<std::mutex> lock(planSwapMutex);
  if (planSwapRequests.empty()) return false;
  request = planSwapRequests.front();
  planSwapRequests.erase(planSwapRequests.begin());
  return true;
}

void NetServer::BroadcastPlanSwap(const NetPlanSwap &swap) {
  NetBuffer buffer;
  WritePlanSwap(buffer, swap);
  BroadcastMessage(e_NetMessage_PlanSwap, buffer);
}

bool NetServer::ConsumePlanSchemeRequest(NetPlanSchemeRequest &request) {
  std::unique_lock<std::mutex> lock(planSchemeMutex);
  if (planSchemeRequests.empty()) return false;
  request = planSchemeRequests.front();
  planSchemeRequests.erase(planSchemeRequests.begin());
  return true;
}

void NetServer::BroadcastPlanScheme(const NetPlanScheme &scheme) {
  NetBuffer buffer;
  WritePlanScheme(buffer, scheme);
  BroadcastMessage(e_NetMessage_PlanScheme, buffer);
}

bool NetServer::ConsumePlanRoleRequest(NetPlanRoleRequest &request) {
  std::unique_lock<std::mutex> lock(planRoleMutex);
  if (planRoleRequests.empty()) return false;
  request = planRoleRequests.front();
  planRoleRequests.erase(planRoleRequests.begin());
  return true;
}

void NetServer::BroadcastPlanRole(const NetPlanRole &role) {
  NetBuffer buffer;
  WritePlanRole(buffer, role);
  BroadcastMessage(e_NetMessage_PlanRole, buffer);
}

bool NetServer::ConsumePlanCommit(NetPlanCommitRequest &request) {
  std::unique_lock<std::mutex> lock(planCommitMutex);
  if (planCommitRequests.empty()) return false;
  request = planCommitRequests.front();
  planCommitRequests.erase(planCommitRequests.begin());
  return true;
}

bool NetServer::ConsumeShootoutOrder(NetShootoutOrderRequest &request) {
  std::unique_lock<std::mutex> lock(shootoutOrderMutex);
  if (shootoutOrderRequests.empty()) return false;
  request = shootoutOrderRequests.front();
  shootoutOrderRequests.erase(shootoutOrderRequests.begin());
  return true;
}

bool NetServer::ConsumeHubVoteResult(int &vote) {
  std::unique_lock<std::mutex> lock(hubVoteMutex);
  if (!hubVoteResultPending) return false;
  hubVoteResultPending = false;
  vote = hubVoteResult;
  return true;
}

void NetServer::SendToPlayer(uint32_t playerId, e_NetMessageType type, NetBuffer &body) {
  std::shared_ptr<NetServerConnection> target;
  {
    std::unique_lock<std::mutex> lock(connectionsMutex);
    for (unsigned int i = 0; i < connections.size(); i++) {
      if (connections.at(i)->GetSessionId() == playerId) { target = connections.at(i); break; }
    }
  }
  if (target) target->SendMessage(type, body);
}

void NetServer::DoAccept() {
  std::shared_ptr<NetServerConnection> connection = std::make_shared<NetServerConnection>(ioContext, this);
  acceptor->async_accept(connection->GetSocket(),
      [this, connection](const asio::error_code &error) { HandleAccept(connection, error); });
}

void NetServer::HandleAccept(std::shared_ptr<NetServerConnection> connection, const asio::error_code &error) {
  if (!error) {
    {
      std::unique_lock<std::mutex> lock(connectionsMutex);
      connections.push_back(connection);
    }
    connection->Start();
  }

  if (running.load()) DoAccept();
}

void NetServer::HandleClientHello(std::shared_ptr<NetServerConnection> connection, const NetClientHello &hello) {
  NetServerHello response;
  response.sessionId = nextSessionId++;

  const std::string localBuild = NetGetBuildHash();
  const std::string localDataVersion = NetGetDataVersion();
  const std::string localDataHash = NetGetDataHash();
  const std::string localAnimationHash = NetGetAnimationHash();

  const bool isCareer = careerMode.load();
  if (hello.protocolVersion != net_protocolVersion) {
    response.reason = e_NetReject_ProtocolMismatch;
    response.reasonText = "protocol version mismatch";
  } else if (hello.buildHash != localBuild) {
    response.reason = e_NetReject_BuildMismatch;
    response.reasonText = "build mismatch";
  } else if (!isCareer && hello.dataVersion != localDataVersion) {
    response.reason = e_NetReject_DataVersionMismatch;
    response.reasonText = "data version mismatch";
  } else if (!isCareer && hello.dataHash != localDataHash) {
    response.reason = e_NetReject_DataHashMismatch;
    response.reasonText = "data hash mismatch";
  } else if (hello.animationHash != localAnimationHash) {
    response.reason = e_NetReject_AnimationMismatch;
    response.reasonText = "animation set mismatch";
  } else {
    std::unique_lock<std::mutex> lock(lobbyMutex);
    if (lobbyState.players.size() >= (unsigned int)net_maxPlayers) {
      response.reason = e_NetReject_LobbyFull;
      response.reasonText = "lobby is full";
    }
  }

  response.accepted = (response.reason == e_NetReject_None);

  if (response.accepted) {
    connection->SetSessionId(response.sessionId);
    connection->SetHIDevice(std::make_shared<NetHIDDevice>("net_client_" + blunted::int_to_str(response.sessionId), e_HIDeviceType_Keyboard, response.sessionId));

    std::unique_lock<std::mutex> lock(lobbyMutex);
    NetLobbyPlayer player;
    player.id = response.sessionId;
    player.name = hello.playerName.empty() ? ("Player " + blunted::int_to_str(response.sessionId)) : hello.playerName;
    player.side = e_NetSide_Spectator;
    player.isHost = false;
    lobbyState.players.push_back(player);
    // A new peer must pick a side: send everyone back to the side phase.
    lobbyState.phase = e_NetLobbyPhase_Sides;
    for (unsigned int i = 0; i < lobbyState.players.size(); i++) lobbyState.players.at(i).ready = false;
    lobbyState.revision++;
    RecomputeChoppers();
    {
      std::unique_lock<std::mutex> lock(disconnectMutex);
      joinedPlayers.push_back(response.sessionId);
    }
  }

  NetBuffer buffer;
  WriteServerHello(buffer, response);
  connection->SendMessage(e_NetMessage_ServerHello, buffer);

  if (response.accepted) {
    if (isCareer) {
      std::string payloadCopy;
      {
        std::unique_lock<std::mutex> lock(lobbyMutex);
        payloadCopy = careerPayload;
      }
      NetBuffer payloadBuffer;
      WriteCareerPayload(payloadBuffer, payloadCopy);
      connection->SendMessage(e_NetMessage_CareerPayload, payloadBuffer);
    }
    NetBuffer catalogBuffer;
    {
      std::unique_lock<std::mutex> lock(lobbyMutex);
      WriteCatalog(catalogBuffer, catalog);
    }
    connection->SendMessage(e_NetMessage_Catalog, catalogBuffer);
    BroadcastLobbyState();

    // Send cached catalog index blob (if any) to the newly joined client.
    std::vector<uint8_t> cachedBlob;
    uint32_t cachedId = 0;
    {
      std::unique_lock<std::mutex> lock(blobMutex);
      cachedBlob = cachedCatalogIndexBlob;
      cachedId = cachedCatalogIndexTransferId;
    }
    if (!cachedBlob.empty()) {
      SendBlobToConnection(connection, net_blobKind_CatalogIndex, cachedId, cachedBlob);
    }
  }
}

void NetServer::HandleLobbyAction(std::shared_ptr<NetServerConnection> connection, const NetLobbyAction &action) {
  NetLobbyAction attributed = action;
  attributed.playerId = connection->GetSessionId();
  ApplyLobbyAction(attributed);
}

void NetServer::HandlePlanCommit(std::shared_ptr<NetServerConnection> connection, const NetPlanCommit &commit) {
  NetPlanCommitRequest request;
  request.playerId = connection->GetSessionId();
  request.commit = commit;
  std::unique_lock<std::mutex> lock(planCommitMutex);
  planCommitRequests.push_back(request);
}

void NetServer::HandleShootoutOrder(std::shared_ptr<NetServerConnection> connection, const NetShootoutOrder &order) {
  NetShootoutOrderRequest request;
  request.playerId = connection->GetSessionId();
  request.order = order;
  std::unique_lock<std::mutex> lock(shootoutOrderMutex);
  shootoutOrderRequests.push_back(request);
}

void NetServer::HandleInputFrame(std::shared_ptr<NetServerConnection> connection, const NetInputFrame &frame) {
  std::shared_ptr<NetHIDDevice> device = connection->GetHIDevice();
  if (device) device->SetInput(frame);
}

std::shared_ptr<NetHIDDevice> NetServer::GetHIDevice(uint32_t sessionId) {
  std::unique_lock<std::mutex> lock(connectionsMutex);
  for (unsigned int i = 0; i < connections.size(); i++) {
    if (connections.at(i)->GetSessionId() == sessionId) return connections.at(i)->GetHIDevice();
  }
  return std::shared_ptr<NetHIDDevice>();
}

void NetServer::HandlePauseRequest(bool paused) {
  std::unique_lock<std::mutex> lock(pauseMutex);
  pauseRequestPending = true;
  pauseRequestState = paused;
}

bool NetServer::ConsumePauseRequest(bool &paused) {
  std::unique_lock<std::mutex> lock(pauseMutex);
  if (!pauseRequestPending) return false;
  paused = pauseRequestState;
  pauseRequestPending = false;
  return true;
}

void NetServer::BroadcastPause(bool paused, bool phaseBreak) {
  NetBuffer buffer;
  buffer.PutBool(paused);
  buffer.PutBool(phaseBreak);
  BroadcastMessage(e_NetMessage_PauseState, buffer);
}

void NetServer::HandleReplayStop() {
  {
    std::unique_lock<std::mutex> lock(replayMutex);
    replayStopPending = true;
  }
  BroadcastReplayStop();
}

void NetServer::BroadcastReplayStop() {
  NetBuffer buffer;
  BroadcastMessage(e_NetMessage_ReplayStop, buffer);
}

bool NetServer::ConsumeReplayStop() {
  std::unique_lock<std::mutex> lock(replayMutex);
  if (!replayStopPending) return false;
  replayStopPending = false;
  return true;
}

std::vector<std::shared_ptr<NetHIDDevice> > NetServer::GetHIDevices() {
  std::vector<std::shared_ptr<NetHIDDevice> > devices;
  std::unique_lock<std::mutex> lock(connectionsMutex);
  for (unsigned int i = 0; i < connections.size(); i++) {
    std::shared_ptr<NetHIDDevice> device = connections.at(i)->GetHIDevice();
    if (device) devices.push_back(device);
  }
  return devices;
}

void NetServer::ApplyLobbyAction(const NetLobbyAction &action) {
  bool changed = false;

  {
    std::unique_lock<std::mutex> lock(lobbyMutex);

    NetLobbyPlayer *player = 0;
    for (unsigned int i = 0; i < lobbyState.players.size(); i++) {
      if (lobbyState.players.at(i).id == action.playerId) { player = &lobbyState.players.at(i); break; }
    }

    if (player) {
      // Votes are shared by the pre-match screens (sides, teams, kits, hub);
      // clear them whenever a phase actually moves so a stale Back request
      // cannot fire again on the next screen.
      auto clearHubVotes = [&]() {
        lobbyState.hubVote = e_NetHubVote_None;
        for (unsigned int i = 0; i < lobbyState.players.size(); i++) {
          lobbyState.players.at(i).hubVote = e_NetHubVote_None;
        }
      };
      if (action.type == e_NetLobbyAction_RequestSubstitution || action.type == e_NetLobbyAction_CancelSubstitution) {
        // Not a lobby-state change: queue it for the host's game task, which
        // validates team ownership and resolves slots before touching the Match.
        NetSubRequest request;
        request.playerId = action.playerId;
        request.teamID = action.side;
        request.outSlot = action.value;
        request.inSlot = action.value2;
        request.cancel = (action.type == e_NetLobbyAction_CancelSubstitution);
        std::unique_lock<std::mutex> lock(subRequestMutex);
        subRequests.push_back(request);
        return;
      }
      if (action.type == e_NetLobbyAction_SetSide && lobbyState.phase == e_NetLobbyPhase_Sides) {
        int side = action.side;
        if (side < 0) side = 0;
        if (side > 2) side = 2;
        player->side = side;
        player->ready = false;
        changed = true;
      } else if (action.type == e_NetLobbyAction_SetReady) {
        player->ready = (action.value != 0);
        changed = true;
      } else if (action.type == e_NetLobbyAction_MoveCursor) {
        if (action.side >= 0 && action.side < 2 && lobbyState.chooser[action.side] == player->id) {
          lobbyState.teamCursor[action.side] = action.value;
          changed = true;
        }
      } else if (action.type == e_NetLobbyAction_CommitTeam) {
        if (action.side >= 0 && action.side < 2 && lobbyState.chooser[action.side] == player->id) {
          lobbyState.teamId[action.side] = action.value;
          changed = true;
        }
      } else if (action.type == e_NetLobbyAction_SetSelection) {
        if (action.side >= 0 && action.side < 2 && lobbyState.chooser[action.side] == player->id) {
          if (action.value == 0) {
            lobbyState.countryId[action.side] = action.value2;
            lobbyState.leagueId[action.side] = -1;
            lobbyState.teamId[action.side] = -1;
            lobbyState.teamReady[action.side] = false;
            changed = true;
          } else if (action.value == 1) {
            lobbyState.leagueId[action.side] = action.value2;
            lobbyState.teamId[action.side] = -1;
            lobbyState.teamReady[action.side] = false;
            changed = true;
          } else if (action.value == 2) {
            lobbyState.teamId[action.side] = action.value2;
            lobbyState.teamReady[action.side] = false;
            changed = true;
          }
        }
      } else if (action.type == e_NetLobbyAction_SetTeamReady) {
        if (action.side >= 0 && action.side < 2 && lobbyState.chooser[action.side] == player->id) {
          lobbyState.teamReady[action.side] = (action.value != 0);
          changed = true;
        }
      } else if (action.type == e_NetLobbyAction_SetDevice) {
        player->device = action.value;
        changed = true;
      } else if (action.type == e_NetLobbyAction_DeviceLost) {
        lobbyState.phase = e_NetLobbyPhase_Sides;
        for (unsigned int i = 0; i < lobbyState.players.size(); i++) lobbyState.players.at(i).ready = false;
        if (!lobbyState.careerMode) {
          lobbyState.teamReady[0] = false;
          lobbyState.teamReady[1] = false;
        } else {
          lobbyState.teamReady[0] = true;
          lobbyState.teamReady[1] = true;
        }
        clearHubVotes();
        RecomputeChoppers();
        changed = true;
      } else if (action.type == e_NetLobbyAction_SetResumeReady) {
        player->resumeReady = (action.value != 0);
        changed = true;
      } else if (action.type == e_NetLobbyAction_SetMatchOptions) {
        // Host-only kickoff options; value selects the field, value2 is *1000.
        if (player->isHost) {
          float value = (float)action.value2 / 1000.0f;
          if (value < 0.0f) value = 0.0f;
          if (value > 1.0f) value = 1.0f;
          if (action.value == 0) lobbyState.matchDifficulty = value;
          else if (action.value == 1) lobbyState.matchDuration = value;
          changed = true;
        }
      } else if (action.type == e_NetLobbyAction_BackToTeams) {
        // Any peer may back out of the options screen: return to team selection
        // (or directly to Sides in careerMode, where teams stay locked).
        if (lobbyState.phase == e_NetLobbyPhase_Options) {
          if (lobbyState.careerMode) {
            lobbyState.phase = e_NetLobbyPhase_Sides;
            for (unsigned int i = 0; i < lobbyState.players.size(); i++) {
              lobbyState.players.at(i).ready = false;
              lobbyState.players.at(i).resumeReady = false;
            }
            lobbyState.teamReady[0] = true;
            lobbyState.teamReady[1] = true;
            RecomputeChoppers();
          } else {
            lobbyState.phase = e_NetLobbyPhase_Teams;
            lobbyState.teamReady[0] = false;
            lobbyState.teamReady[1] = false;
          }
          clearHubVotes();
          changed = true;
        }
      } else if (action.type == e_NetLobbyAction_RequestSideSelect) {
        // Any peer may ask for (value != 0) or cancel (value == 0) in-match side
        // selection; the host mirrors it. Cancel resumes the match as-is.
        if (action.value != 0) {
          if (!lobbyState.sideSelect) {
            lobbyState.sideSelect = true;
            lobbyState.phase = e_NetLobbyPhase_Sides;
            for (unsigned int i = 0; i < lobbyState.players.size(); i++) {
              lobbyState.players.at(i).ready = false;
              lobbyState.players.at(i).resumeReady = false;
            }
            if (!lobbyState.careerMode) {
              lobbyState.teamReady[0] = false;
              lobbyState.teamReady[1] = false;
            } else {
              lobbyState.teamReady[0] = true;
              lobbyState.teamReady[1] = true;
            }
            clearHubVotes();
            RecomputeChoppers();
            changed = true;
          }
        } else {
          if (lobbyState.sideSelect) {
            lobbyState.sideSelect = false;
            lobbyState.phase = e_NetLobbyPhase_Sides;
            for (unsigned int i = 0; i < lobbyState.players.size(); i++) {
              lobbyState.players.at(i).ready = false;
              lobbyState.players.at(i).resumeReady = false;
            }
            if (!lobbyState.careerMode) {
              lobbyState.teamReady[0] = false;
              lobbyState.teamReady[1] = false;
            } else {
              lobbyState.teamReady[0] = true;
              lobbyState.teamReady[1] = true;
            }
            clearHubVotes();
            RecomputeChoppers();
            changed = true;
            std::unique_lock<std::mutex> lock(resumeMutex);
            sideSelectCancelPending = true;
          }
        }
      } else if (action.type == e_NetLobbyAction_PlanSwap) {
        // Client lineup edit: queue it for the host menu layer, which validates
        // side ownership, applies it to its MatchData and relays the swap.
        NetPlanSwapRequest request;
        request.playerId = action.playerId;
        request.side = action.side;
        request.dbA = action.value;
        request.dbB = action.value2;
        {
          std::unique_lock<std::mutex> lock(planSwapMutex);
          planSwapRequests.push_back(request);
        }
        return;
      } else if (action.type == e_NetLobbyAction_PlanScheme) {
        // Client tactical scheme pick: queue it for the host menu layer, which
        // validates side ownership, applies it and relays the scheme.
        NetPlanSchemeRequest request;
        request.playerId = action.playerId;
        request.side = action.side;
        request.scheme = action.value;
        {
          std::unique_lock<std::mutex> lock(planSchemeMutex);
          planSchemeRequests.push_back(request);
        }
        return;
      } else if (action.type == e_NetLobbyAction_PlanRole) {
        // Client designated-role pick: queue it for the host menu layer, which
        // validates side ownership, applies it and relays the role.
        NetPlanRoleRequest request;
        request.playerId = action.playerId;
        request.side = action.side;
        request.role = action.value;
        request.slot = action.value2;
        {
          std::unique_lock<std::mutex> lock(planRoleMutex);
          planRoleRequests.push_back(request);
        }
        return;
      } else if (action.type == e_NetLobbyAction_HubVote) {
        // Every peer must agree on the same action before the host executes it.
        int vote = action.value;
        if (vote < e_NetHubVote_None || vote > e_NetHubVote_LeaveSession) vote = e_NetHubVote_None;
        player->hubVote = vote;
        int agreed = e_NetHubVote_None;
        bool all = !lobbyState.players.empty();
        for (unsigned int i = 0; i < lobbyState.players.size(); i++) {
          int v = lobbyState.players.at(i).hubVote;
          if (v <= e_NetHubVote_None) { all = false; break; }
          if (agreed == e_NetHubVote_None) agreed = v;
          else if (agreed != v) { all = false; break; }
        }
        lobbyState.hubVote = all ? agreed : e_NetHubVote_None;
        if (all) {
          if (lobbyState.careerMode && lobbyState.phase == e_NetLobbyPhase_Options &&
              (agreed == e_NetHubVote_BackToSides || agreed == e_NetHubVote_BackToTeams)) {
            // Career hub/kits -> side select: keep locked career teams/ready and
            // move immediately to Sides without setting hubVoteResultPending.
            lobbyState.phase = e_NetLobbyPhase_Sides;
            for (unsigned int i = 0; i < lobbyState.players.size(); i++) {
              lobbyState.players.at(i).ready = false;
              lobbyState.players.at(i).resumeReady = false;
            }
            lobbyState.teamReady[0] = true;
            lobbyState.teamReady[1] = true;
            RecomputeChoppers();
            clearHubVotes();
          } else if (agreed == e_NetHubVote_BackToSides && lobbyState.phase == e_NetLobbyPhase_Teams) {
            // Team select -> side select: reset the confirmations and move the
            // canonical phase back; both peers route from the mirrored phase.
            lobbyState.phase = e_NetLobbyPhase_Sides;
            for (unsigned int i = 0; i < lobbyState.players.size(); i++) {
              lobbyState.players.at(i).ready = false;
              lobbyState.players.at(i).resumeReady = false;
            }
            lobbyState.teamReady[0] = false;
            lobbyState.teamReady[1] = false;
            RecomputeChoppers();
            clearHubVotes();
          } else {
            std::unique_lock<std::mutex> lock(hubVoteMutex);
            hubVoteResultPending = true;
            hubVoteResult = agreed;
          }
        }
        changed = true;
      }

      if (lobbyState.phase == e_NetLobbyPhase_Sides) {
        bool allReady = true;
        for (unsigned int i = 0; i < lobbyState.players.size(); i++) {
          if (!lobbyState.players.at(i).ready) { allReady = false; break; }
        }
        if (allReady && !lobbyState.sideSelect) {
          lobbyState.phase = lobbyState.careerMode ? e_NetLobbyPhase_Options : e_NetLobbyPhase_Teams;
          clearHubVotes();
          RecomputeChoppers();
          changed = true;
        }
      }

      // Both sides picked and confirmed their teams: move to the kickoff
      // options screen (host sets AI difficulty / match duration).
      if (lobbyState.phase == e_NetLobbyPhase_Teams) {
        if (lobbyState.teamReady[0] && lobbyState.teamReady[1] &&
            lobbyState.teamId[0] > 0 && lobbyState.teamId[1] > 0) {
          lobbyState.phase = e_NetLobbyPhase_Options;
          clearHubVotes();
          changed = true;
        }
      }
    }

    if (player) RecomputeResumeReady();
    if (changed) lobbyState.revision++;
  }

  if (changed) {
    BroadcastLobbyState();
  }
}

void NetServer::RemoveConnection(std::shared_ptr<NetServerConnection> connection) {
  asio::error_code error;
  connection->GetSocket().close(error);

  uint32_t playerId = connection->GetSessionId();

  // The team may still hold a raw pointer to this device and the game thread
  // keeps running until it detects the disconnect. Keep the device alive (with
  // all buttons released) until the host rebinds controllers, otherwise
  // Match::Process dereferences freed memory.
  std::shared_ptr<NetHIDDevice> device = connection->GetHIDevice();
  if (device) device->Clear();

  {
    std::unique_lock<std::mutex> lock(connectionsMutex);
    for (unsigned int i = 0; i < connections.size(); i++) {
      if (connections.at(i) == connection) {
        connections.erase(connections.begin() + i);
        break;
      }
    }
  }

  if (device) {
    std::unique_lock<std::mutex> lock(retiredMutex);
    retiredDevices.push_back(device);
  }

  {
    std::unique_lock<std::mutex> lock(udpMutex);
    udpEndpoints.erase(playerId);
    udpLastInputSeq.erase(playerId);
  }

  if (running.load() && playerId != 0) {
    {
      std::unique_lock<std::mutex> lock(disconnectMutex);
      disconnectedPlayers.push_back(playerId);
    }
    RemovePlayer(playerId);
  }
}

void NetServer::RemovePlayer(uint32_t playerId) {
  {
    std::unique_lock<std::mutex> lock(lobbyMutex);
    for (unsigned int i = 0; i < lobbyState.players.size(); i++) {
      if (lobbyState.players.at(i).id == playerId) {
        lobbyState.players.erase(lobbyState.players.begin() + i);
        break;
      }
    }
    // Sides/choosers may have shifted; everyone re-confirms.
    lobbyState.phase = e_NetLobbyPhase_Sides;
    for (unsigned int i = 0; i < lobbyState.players.size(); i++) lobbyState.players.at(i).ready = false;
    if (lobbyState.careerMode) {
      lobbyState.teamReady[0] = true;
      lobbyState.teamReady[1] = true;
    }
    lobbyState.revision++;
    RecomputeChoppers();
    // If the player who left was the only one still refusing to resume, the
    // rest can continue now.
    RecomputeResumeReady();
  }

  BroadcastLobbyState();
}

void NetServer::BroadcastLobbyState() {
  NetBuffer buffer;
  {
    std::unique_lock<std::mutex> lock(lobbyMutex);
    WriteLobbyState(buffer, lobbyState);
  }

  std::vector<std::shared_ptr<NetServerConnection> > current;
  {
    std::unique_lock<std::mutex> lock(connectionsMutex);
    current = connections;
  }

  for (unsigned int i = 0; i < current.size(); i++) {
    current.at(i)->SendMessage(e_NetMessage_LobbyState, buffer);
  }
}

void NetServer::RecomputeChoppers() {
  int hostSide = e_NetSide_Home;
  uint32_t hostId = 0;
  for (unsigned int i = 0; i < lobbyState.players.size(); i++) {
    const NetLobbyPlayer &player = lobbyState.players.at(i);
    if (player.isHost) {
      hostId = player.id;
      if (player.side == e_NetSide_Home || player.side == e_NetSide_Away) hostSide = player.side;
    }
  }

  lobbyState.chooser[hostSide] = hostId;

  int otherSide = 1 - hostSide;
  uint32_t otherChooser = hostId;
  for (unsigned int i = 0; i < lobbyState.players.size(); i++) {
    const NetLobbyPlayer &player = lobbyState.players.at(i);
    if (!player.isHost && player.side == otherSide) { otherChooser = player.id; break; }
  }
  lobbyState.chooser[otherSide] = otherChooser;
}

NetLobbyState NetServer::GetLobbyState() {
  std::unique_lock<std::mutex> lock(lobbyMutex);
  return lobbyState;
}

void NetServer::SetCatalog(const std::vector<NetCatalogEntry> &catalog) {
  std::unique_lock<std::mutex> lock(lobbyMutex);
  this->catalog = catalog;
}

std::vector<NetCatalogEntry> NetServer::GetCatalog() {
  std::unique_lock<std::mutex> lock(lobbyMutex);
  return catalog;
}

void NetServer::BroadcastMessage(e_NetMessageType type, NetBuffer &body) {
  std::vector<std::shared_ptr<NetServerConnection> > current;
  {
    std::unique_lock<std::mutex> lock(connectionsMutex);
    current = connections;
  }

  for (unsigned int i = 0; i < current.size(); i++) {
    current.at(i)->SendMessage(type, body);
  }
}

void NetServer::SetHostName(const std::string &name) {
  {
    std::unique_lock<std::mutex> lock(lobbyMutex);
    for (unsigned int i = 0; i < lobbyState.players.size(); i++) {
      if (lobbyState.players.at(i).isHost) { lobbyState.players.at(i).name = name; break; }
    }
    lobbyState.revision++;
  }
  BroadcastLobbyState();
}

void NetServer::SetLobbyDatapack(const std::string &id, const std::string &hash, bool hostHasCustomVisuals) {
  {
    std::unique_lock<std::mutex> lock(lobbyMutex);
    lobbyState.datapackId = id.size() > 64 ? id.substr(0, 64) : id;
    lobbyState.datapackHash = hash.size() > 16 ? hash.substr(0, 16) : hash;
    lobbyState.hostHasCustomVisuals = hostHasCustomVisuals;
    lobbyState.revision++;
  }
  BroadcastLobbyState();
}

void NetServer::SendBlobToConnection(std::shared_ptr<NetServerConnection> connection,
                                     uint8_t kind, uint32_t transferId,
                                     const std::vector<uint8_t> &payload) {
  if (!connection || payload.empty() || payload.size() > net_blobMaxBytes) return;
  const uint32_t total = (uint32_t)payload.size();
  for (uint32_t offset = 0; offset < total; offset += net_blobChunkSize) {
    const uint32_t len = (std::min)(net_blobChunkSize, total - offset);
    NetBlobChunk chunk;
    chunk.kind = kind;
    chunk.transferId = transferId;
    chunk.totalBytes = total;
    chunk.offset = offset;
    chunk.data.assign(payload.begin() + offset, payload.begin() + offset + len);
    NetBuffer buf;
    WriteBlobChunk(buf, chunk);
    connection->SendMessage(e_NetMessage_BlobChunk, buf);
  }
}

bool NetServer::BroadcastBlob(uint8_t kind, const std::vector<uint8_t> &payload) {
  if (payload.empty() || payload.size() > net_blobMaxBytes) return false;
  uint32_t transferId = 0;
  {
    std::unique_lock<std::mutex> lock(blobMutex);
    transferId = nextBlobTransferId++;
    if (kind == net_blobKind_CatalogIndex) {
      cachedCatalogIndexBlob = payload;
      cachedCatalogIndexTransferId = transferId;
    }
  }
  std::vector<std::shared_ptr<NetServerConnection> > current;
  {
    std::unique_lock<std::mutex> lock(connectionsMutex);
    current = connections;
  }
  for (unsigned int i = 0; i < current.size(); i++) {
    SendBlobToConnection(current.at(i), kind, transferId, payload);
  }
  return true;
}
