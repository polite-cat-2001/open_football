#include "netclient.hpp"

#include <memory>

#include <algorithm>
#include <chrono>

#include "netassets.hpp"
#include "netudp.hpp"

namespace {
const size_t kHeaderSize = 4;

unsigned long SteadyNow_ms() {
  return (unsigned long)std::chrono::duration_cast<std::chrono::milliseconds>(
      std::chrono::steady_clock::now().time_since_epoch()).count();
}
}

NetClient::NetClient()
    : running(false),
      state(e_NetConnectionState_Disconnected),
      socket(ioContext),
      resolver(ioContext),
      playerId(0),
      matchStartPending(false),
      animationTablePending(false),
      environmentPending(false),
      pauseStatePending(false),
      pauseState(false),
      pauseStatePhaseBreak(false),
      replayStopPending(false) {
}

NetClient::~NetClient() {
  Disconnect();
}

bool NetClient::Connect(const NetAddress &address) {
  if (running.load()) return true;

  {
    std::unique_lock<std::mutex> lock(stateMutex);
    careerPayload.clear();
  }
  this->address = address;
  running.store(true);
  state.store(e_NetConnectionState_Connecting);

  workGuard = std::shared_ptr<asio::executor_work_guard<asio::io_context::executor_type> >(
      new asio::executor_work_guard<asio::io_context::executor_type>(asio::make_work_guard(ioContext)));
  ioThread = std::thread([this]() { Run(); });
  asio::post(ioContext, [this, ip = address.ip, port = address.port]() { DoConnect(ip, port); });
  return true;
}

void NetClient::Disconnect() {
  if (!running.load()) {
    std::unique_lock<std::mutex> lock(stateMutex);
    careerPayload.clear();
    return;
  }

  running.store(false);
  if (pingTimer) {
    pingTimer->cancel();
  }
  asio::error_code error;
  socket.close(error);
  if (udpSocket) {
    // Close but keep the object alive: a posted DoSendUdp may still hold a copy.
    udpSocket->close(error);
  }
  hostUdpResolved = false;
  udpReady.store(false);
  if (workGuard) workGuard->reset();
  ioContext.stop();
  if (ioThread.joinable()) ioThread.join();
  ioContext.restart();
  {
    std::unique_lock<std::mutex> lock(stateMutex);
    careerPayload.clear();
  }
  state.store(e_NetConnectionState_Disconnected);
}

void NetClient::Run() {
  ioContext.run();
}

void NetClient::DoConnect(const std::string &ip, uint16_t port) {
  asio::error_code error;
  asio::ip::tcp::resolver::results_type endpoints = resolver.resolve(ip, std::to_string(port), error);
  if (error) { Fail(e_NetReject_Unknown, "could not resolve host"); return; }
  asio::async_connect(socket, endpoints,
      [this](const asio::error_code &err, const asio::ip::tcp::endpoint &) { HandleConnect(err); });
}

void NetClient::HandleConnect(const asio::error_code &error) {
  if (error) { Fail(e_NetReject_Unknown, "connection failed"); return; }
  lastPacketTime_ms.store(SteadyNow_ms());
  state.store(e_NetConnectionState_Handshaking);
  StartUdp();
  SendClientHello();
  StartPingTimer();
  ReadHeader();
}

void NetClient::StartUdp() {
  asio::error_code error;
  asio::ip::tcp::endpoint remote = socket.remote_endpoint(error);
  if (error) return; // still handshaking; snapshots fall back to TCP

  udpSocket = std::make_shared<asio::ip::udp::socket>(ioContext);
  udpSocket->open(asio::ip::udp::v4(), error);
  if (error) { udpSocket.reset(); return; }
  // Bind explicitly to an ephemeral port: async_receive_from on an unbound
  // socket is unreliable, and binding first also makes the endpoint stable
  // (learned by the host from our Hello).
  udpSocket->bind(asio::ip::udp::endpoint(asio::ip::udp::v4(), 0), error);
  if (error) { udpSocket->close(); udpSocket.reset(); return; }
  hostUdpEndpoint = asio::ip::udp::endpoint(remote.address(), remote.port());
  hostUdpResolved = true;
  StartUdpReceive();
  SendUdpHello();
}

void NetClient::StartUdpReceive() {
  if (!udpSocket) return;
  udpRecvBuffer.resize(2048);
  udpSocket->async_receive_from(asio::buffer(udpRecvBuffer), udpSenderEndpoint,
      [this](const asio::error_code &error, std::size_t bytesTransferred) {
        HandleUdpReceive(error, bytesTransferred);
      });
}

void NetClient::HandleUdpReceive(const asio::error_code &error, std::size_t bytesTransferred) {
  if (!running.load()) return;
  if (error) { StartUdpReceive(); return; }

  uint8_t type = 0;
  uint32_t sessionId = 0, seq = 0;
  if (bytesTransferred > net_udpHeaderSize &&
      NetReadUdpHeader(udpRecvBuffer.data(), bytesTransferred, type, sessionId, seq) &&
      type == e_NetUdpType_Snapshot) {
    std::vector<uint8_t> payload(udpRecvBuffer.begin() + net_udpHeaderSize, udpRecvBuffer.begin() + bytesTransferred);
    // Snapshot payload starts with matchTime_ms then actualTime_ms (host clock).
    unsigned long hostTime = payload.size() >= 8 ? (unsigned long)NetReadU32LE(payload.data() + 4) : 0;
    std::unique_lock<std::mutex> lock(pendingMutex);
    snapshotBuffer.push_back(NetRawSnapshot(SteadyNow_ms(), hostTime, payload));
    while (snapshotBuffer.size() > 64) snapshotBuffer.pop_front();
    udpReady.store(true);
  }

  StartUdpReceive();
}

void NetClient::SendUdpHello() {
  if (!udpSocket || !hostUdpResolved) return;
  std::shared_ptr<std::vector<uint8_t> > packet = std::make_shared<std::vector<uint8_t> >();
  NetWriteUdpHeader(*packet, e_NetUdpType_Hello, playerId.load(), 0);
  asio::post(socket.get_executor(), [this, packet]() { DoSendUdp(packet); });
}

void NetClient::DoSendUdp(std::shared_ptr<std::vector<uint8_t> > packet) {
  if (!udpSocket || !hostUdpResolved) return;
  udpSocket->async_send_to(asio::buffer(*packet), hostUdpEndpoint,
      [packet](const asio::error_code &, std::size_t) {
        (void)packet; // keeps the buffer alive until the async send completes
      });
}

void NetClient::StartPingTimer() {
  pingTimer = std::make_shared<asio::steady_timer>(ioContext);
  SchedulePingTimer();
}

void NetClient::SchedulePingTimer() {
  pingTimer->expires_after(std::chrono::milliseconds(net_keepaliveInterval_ms));
  pingTimer->async_wait([this](const asio::error_code &error) { HandlePingTimer(error); });
}

void NetClient::HandlePingTimer(const asio::error_code &error) {
  if (error || !running.load()) return;

  SendPing();
  if (!udpReady.load()) SendUdpHello(); // keep trying until a UDP snapshot arrives

  if (SteadyNow_ms() - lastPacketTime_ms.load() > (unsigned long)net_disconnectTimeout_ms) {
    Fail(e_NetReject_Unknown, "host timed out");
    return;
  }

  SchedulePingTimer();
}

void NetClient::SendPing() {
  NetKeepalive keepalive;
  keepalive.seq = ++pingSeq;
  keepalive.echo = lastReceivedSeq;
  pingSent[keepalive.seq] = SteadyNow_ms();
  if (pingSent.size() > 64) pingSent.erase(pingSent.begin());

  NetBuffer body;
  WriteKeepalive(body, keepalive);
  SendMessage(e_NetMessage_Keepalive, body);
}

// Reply immediately; seq 0 marks a pong and never triggers another reply.
void NetClient::SendPong(uint32_t echoSeq) {
  NetKeepalive keepalive;
  keepalive.seq = 0;
  keepalive.echo = echoSeq;
  NetBuffer body;
  WriteKeepalive(body, keepalive);
  SendMessage(e_NetMessage_Keepalive, body);
}

void NetClient::HandleKeepalive(const NetKeepalive &keepalive) {
  lastPacketTime_ms.store(SteadyNow_ms());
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

void NetClient::SendClientHello() {
  NetClientHello hello;
  hello.protocolVersion = net_protocolVersion;
  hello.buildHash = NetGetBuildHash();
  hello.dataVersion = NetGetDataVersion();
  hello.dataHash = NetGetDataHash();
  hello.animationHash = NetGetAnimationHash();
  hello.playerName = playerName.empty() ? "player" : playerName;
  hello.sessionId = 0;

  NetBuffer body;
  WriteClientHello(body, hello);
  SendMessage(e_NetMessage_ClientHello, body);
}

void NetClient::SendMessage(e_NetMessageType type, NetBuffer &body) {
  std::shared_ptr<std::vector<uint8_t> > payload = std::make_shared<std::vector<uint8_t> >();
  payload->push_back((uint8_t)type);
  payload->insert(payload->end(), body.Data().begin(), body.Data().end());

  std::shared_ptr<std::vector<uint8_t> > packet = std::make_shared<std::vector<uint8_t> >();
  packet->resize(kHeaderSize + payload->size());
  NetWriteU32LE(&packet->at(0), (uint32_t)payload->size());
  std::copy(payload->begin(), payload->end(), packet->begin() + kHeaderSize);

  asio::post(socket.get_executor(), [this, packet]() { Enqueue(packet); });
}

void NetClient::Enqueue(std::shared_ptr<std::vector<uint8_t> > packet) {
  bool writeInProgress = !writeQueue.empty();
  writeQueue.push_back(packet);
  if (!writeInProgress) DoWrite();
}

void NetClient::SendLobbyAction(const NetLobbyAction &action) {
  NetBuffer body;
  WriteLobbyAction(body, action);
  SendMessage(e_NetMessage_LobbyAction, body);
}

void NetClient::SendPlanCommit(const NetPlanCommit &commit) {
  NetBuffer body;
  WritePlanCommit(body, commit);
  SendMessage(e_NetMessage_PlanCommit, body);
}

void NetClient::SendShootoutOrder(const NetShootoutOrder &order) {
  NetBuffer body;
  WriteShootoutOrder(body, order);
  SendMessage(e_NetMessage_ShootoutOrder, body);
}

void NetClient::SendInputFrame(const NetInputFrame &frame) {
  NetBuffer body;
  WriteInputFrame(body, frame);

  if (udpSocket && hostUdpResolved) {
    std::shared_ptr<std::vector<uint8_t> > packet = std::make_shared<std::vector<uint8_t> >();
    NetWriteUdpHeader(*packet, e_NetUdpType_Input, playerId.load(), ++inputSeq);
    packet->insert(packet->end(), body.Data().begin(), body.Data().end());
    asio::post(socket.get_executor(), [this, packet]() { DoSendUdp(packet); });
  }
  // Until the first UDP snapshot confirms the channel, also feed the reliable
  // TCP path so input is never lost to a firewall dropping UDP.
  if (!udpReady.load()) SendMessage(e_NetMessage_InputFrame, body);
}

void NetClient::SendPauseRequest(bool paused) {
  NetBuffer body;
  body.PutBool(paused);
  SendMessage(e_NetMessage_PauseRequest, body);
}

void NetClient::SendReplayStop() {
  NetBuffer body;
  SendMessage(e_NetMessage_ReplayStop, body);
}

bool NetClient::ConsumeReplayStop() {
  std::unique_lock<std::mutex> lock(pendingMutex);
  if (!replayStopPending) return false;
  replayStopPending = false;
  return true;
}

void NetClient::ReadHeader() {
  asio::async_read(socket, asio::buffer(header, kHeaderSize),
      [this](const asio::error_code &error, std::size_t) { HandleHeader(error); });
}

void NetClient::HandleHeader(const asio::error_code &error) {
  if (error) { Fail(e_NetReject_Unknown, "connection lost"); return; }
  uint32_t length = NetReadU32LE(header);
  if (length == 0 || length > 1024 * 1024) { Fail(e_NetReject_Unknown, "invalid message"); return; }
  body.resize(length);
  asio::async_read(socket, asio::buffer(body),
      [this](const asio::error_code &error, std::size_t) { HandleBody(error); });
}

void NetClient::HandleBody(const asio::error_code &error) {
  if (error) { Fail(e_NetReject_Unknown, "connection lost"); return; }
  lastPacketTime_ms.store(SteadyNow_ms());
  if (!body.empty()) {
    e_NetMessageType type = (e_NetMessageType)body[0];
    NetBuffer buffer;
    buffer.Data().assign(body.begin() + 1, body.end());
    buffer.ResetRead();
    Dispatch(type, buffer);
  }
  if (state.load() != e_NetConnectionState_Disconnected) ReadHeader();
}

void NetClient::Dispatch(e_NetMessageType type, NetBuffer &buffer) {
  if (type == e_NetMessage_ServerHello) {
    NetServerHello hello = ReadServerHello(buffer);
    {
      std::unique_lock<std::mutex> lock(stateMutex);
      serverHello = hello;
    }
    playerId.store(hello.sessionId);
    state.store(hello.accepted ? e_NetConnectionState_Connected : e_NetConnectionState_Disconnected);
    if (!hello.accepted) {
      asio::error_code error;
      socket.close(error);
    }
  } else if (type == e_NetMessage_LobbyState) {
    std::unique_lock<std::mutex> lock(stateMutex);
    lobbyState = ReadLobbyState(buffer);
  } else if (type == e_NetMessage_Catalog) {
    std::unique_lock<std::mutex> lock(stateMutex);
    catalog = ReadCatalog(buffer);
  } else if (type == e_NetMessage_CareerPayload) {
    std::string payload = ReadCareerPayload(buffer);
    std::unique_lock<std::mutex> lock(stateMutex);
    careerPayload = std::move(payload);
  } else if (type == e_NetMessage_MatchSetup) {
    std::unique_lock<std::mutex> lock(pendingMutex);
    matchSetup = ReadMatchSetup(buffer);
    matchStartPending = true;
  } else if (type == e_NetMessage_AnimationTable) {
    std::unique_lock<std::mutex> lock(pendingMutex);
    animationTable = ReadAnimationTable(buffer);
    animationTablePending = true;
  } else if (type == e_NetMessage_Snapshot) {
    // TCP-fallback snapshots (before the host learned our UDP endpoint) share
    // the same queue as the UDP ones.
    const std::vector<uint8_t> &data = buffer.Data();
    unsigned long hostTime = data.size() >= 8 ? (unsigned long)NetReadU32LE(data.data() + 4) : 0;
    std::unique_lock<std::mutex> lock(pendingMutex);
    snapshotBuffer.push_back(NetRawSnapshot(SteadyNow_ms(), hostTime, std::vector<uint8_t>(data.begin(), data.end())));
    while (snapshotBuffer.size() > 64) snapshotBuffer.pop_front();
  } else if (type == e_NetMessage_MatchEnvironment) {
    std::unique_lock<std::mutex> lock(pendingMutex);
    environment = ReadMatchEnvironment(buffer);
    environmentPending = true;
  } else if (type == e_NetMessage_PauseState) {
    std::unique_lock<std::mutex> lock(pendingMutex);
    pauseState = buffer.GetBool();
    pauseStatePhaseBreak = buffer.GetBool();
    pauseStatePending = true;
  } else if (type == e_NetMessage_ReplayStop) {
    std::unique_lock<std::mutex> lock(pendingMutex);
    replayStopPending = true;
  } else if (type == e_NetMessage_PlanSwap) {
    std::unique_lock<std::mutex> lock(pendingMutex);
    planSwaps.push_back(ReadPlanSwap(buffer));
  } else if (type == e_NetMessage_PlanScheme) {
    std::unique_lock<std::mutex> lock(pendingMutex);
    planSchemes.push_back(ReadPlanScheme(buffer));
  } else if (type == e_NetMessage_PlanRole) {
    std::unique_lock<std::mutex> lock(pendingMutex);
    planRoles.push_back(ReadPlanRole(buffer));
  } else if (type == e_NetMessage_Keepalive) {
    HandleKeepalive(ReadKeepalive(buffer));
  } else if (type == e_NetMessage_BlobChunk) {
    HandleBlobChunk(ReadBlobChunk(buffer));
  }
}

NetClient::BlobReceiver *NetClient::SelectBlobReceiver(uint8_t kind) {
  if (kind == net_blobKind_MatchBundle) return &matchBundleRecv;
  if (kind == net_blobKind_CatalogIndex) return &catalogIndexRecv;
  return nullptr;
}

void NetClient::HandleBlobChunk(const NetBlobChunk &chunk) {
  std::unique_lock<std::mutex> lock(pendingMutex);
  BlobReceiver *r = SelectBlobReceiver(chunk.kind);
  if (!r) return;
  if (chunk.totalBytes == 0 || chunk.totalBytes > net_blobMaxBytes ||
      chunk.data.empty() || chunk.offset > chunk.totalBytes ||
      chunk.data.size() > chunk.totalBytes - chunk.offset) {
    r->buffer.clear();
    r->receivedBytes = 0;
    r->totalBytes = 0;
    r->state = 4; // error
    return;
  }
  if (chunk.transferId != r->transferId || r->state != 1) {
    r->transferId = chunk.transferId;
    r->totalBytes = chunk.totalBytes;
    r->receivedBytes = 0;
    r->buffer.assign(chunk.totalBytes, 0);
    r->state = 1; // receiving
  }
  if (chunk.totalBytes != r->totalBytes) {
    r->buffer.clear();
    r->receivedBytes = 0;
    r->totalBytes = 0;
    r->state = 4; // error
    return;
  }
  std::copy(chunk.data.begin(), chunk.data.end(), r->buffer.begin() + chunk.offset);
  uint32_t newEnd = chunk.offset + (uint32_t)chunk.data.size();
  if (newEnd > r->receivedBytes) {
    r->receivedBytes = newEnd;
  }
  r->lastChunkTime_ms = SteadyNow_ms();
  if (r->receivedBytes >= r->totalBytes) {
    r->completed.swap(r->buffer);
    r->buffer.clear();
    r->hasCompleted = true;
    r->state = 2; // ready
  }
}

void NetClient::GetBlobProgress(uint8_t kind, int &outState, uint32_t &outReceived, uint32_t &outTotal) {
  std::unique_lock<std::mutex> lock(pendingMutex);
  BlobReceiver *r = SelectBlobReceiver(kind);
  if (!r) {
    outState = 0;
    outReceived = 0;
    outTotal = 0;
    return;
  }
  if (r->state == 1 && (SteadyNow_ms() - r->lastChunkTime_ms) > net_blobTimeout_ms) {
    r->buffer.clear();
    r->state = 3; // timeout
  }
  outState = r->state;
  outReceived = r->receivedBytes;
  outTotal = r->totalBytes;
}

bool NetClient::ConsumeBlob(uint8_t kind, std::vector<uint8_t> &out) {
  std::unique_lock<std::mutex> lock(pendingMutex);
  BlobReceiver *r = SelectBlobReceiver(kind);
  if (!r || !r->hasCompleted) return false;
  out.swap(r->completed);
  r->completed.clear();
  r->hasCompleted = false;
  return true;
}

bool NetClient::ConsumeMatchSetup(NetMatchSetup &setup) {
  std::unique_lock<std::mutex> lock(pendingMutex);
  if (!matchStartPending) return false;
  setup = matchSetup;
  matchStartPending = false;
  return true;
}

bool NetClient::ConsumeAnimationTable(std::vector<std::string> &names) {
  std::unique_lock<std::mutex> lock(pendingMutex);
  if (!animationTablePending) return false;
  names = animationTable;
  animationTablePending = false;
  return true;
}

void NetClient::DrainSnapshots(std::deque<NetRawSnapshot> &out) {
  std::unique_lock<std::mutex> lock(pendingMutex);
  out.insert(out.end(), snapshotBuffer.begin(), snapshotBuffer.end());
  snapshotBuffer.clear();
}

bool NetClient::ConsumeEnvironment(NetMatchEnvironment &out) {
  std::unique_lock<std::mutex> lock(pendingMutex);
  if (!environmentPending) return false;
  out = environment;
  environmentPending = false;
  return true;
}

bool NetClient::ConsumePauseState(bool &out, bool &phaseBreak) {
  std::unique_lock<std::mutex> lock(pendingMutex);
  if (!pauseStatePending) return false;
  out = pauseState;
  phaseBreak = pauseStatePhaseBreak;
  pauseStatePending = false;
  return true;
}

bool NetClient::ConsumePlanSwap(NetPlanSwap &swap) {
  std::unique_lock<std::mutex> lock(pendingMutex);
  if (planSwaps.empty()) return false;
  swap = planSwaps.front();
  planSwaps.pop_front();
  return true;
}

bool NetClient::ConsumePlanScheme(NetPlanScheme &scheme) {
  std::unique_lock<std::mutex> lock(pendingMutex);
  if (planSchemes.empty()) return false;
  scheme = planSchemes.front();
  planSchemes.pop_front();
  return true;
}

bool NetClient::ConsumePlanRole(NetPlanRole &role) {
  std::unique_lock<std::mutex> lock(pendingMutex);
  if (planRoles.empty()) return false;
  role = planRoles.front();
  planRoles.pop_front();
  return true;
}

void NetClient::Fail(const e_NetRejectReason reason, const std::string &reasonText) {
  NetServerHello hello;
  hello.accepted = false;
  hello.reason = reason;
  hello.reasonText = reasonText;
  {
    std::unique_lock<std::mutex> lock(stateMutex);
    serverHello = hello;
  }
  state.store(e_NetConnectionState_Disconnected);
}

NetServerHello NetClient::GetServerHello() const {
  std::unique_lock<std::mutex> lock(stateMutex);
  return serverHello;
}

NetLobbyState NetClient::GetLobbyState() const {
  std::unique_lock<std::mutex> lock(stateMutex);
  return lobbyState;
}

std::vector<NetCatalogEntry> NetClient::GetCatalog() const {
  std::unique_lock<std::mutex> lock(stateMutex);
  return catalog;
}

std::string NetClient::GetCareerPayload() const {
  std::unique_lock<std::mutex> lock(stateMutex);
  return careerPayload;
}

void NetClient::DoWrite() {
  if (writeQueue.empty()) return;
  asio::async_write(socket, asio::buffer(*writeQueue.front()),
      [this](const asio::error_code &error, std::size_t) { HandleWrite(error); });
}

void NetClient::HandleWrite(const asio::error_code &error) {
  if (error) { Fail(e_NetReject_Unknown, "connection lost"); return; }
  writeQueue.pop_front();
  if (!writeQueue.empty()) DoWrite();
}
