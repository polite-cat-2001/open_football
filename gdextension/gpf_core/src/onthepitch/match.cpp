// written by bastiaan konings schuiling 2008 - 2015
// this work is public domain. the code is undocumented, scruffy, untested, and should generally not be used for anything important.
// i do not offer support, so don't ask. to be used for inspiration :)

#include "match.hpp"
#include "player/keeper_v2/keeper_v2_controller.hpp"

#include "../main.hpp"

#include "setpiece/setpiecepresentation.hpp"

#include "scene/objectfactory.hpp"
#include "utils/splitgeometry.hpp"
#include "utils/directoryparser.hpp"
#include "AIsupport/AIfunctions.hpp"
#include "scene/objects/light.hpp"

#include "managers/resourcemanagerpool.hpp"
#include "managers/usereventmanager.hpp"
#include "scene/resources/soundbuffer.hpp"

#include "base/geometry/triangle.hpp"

#include "player/playerofficial.hpp"

#include "base/log.hpp"

#include <cmath>
#include <algorithm>
#include <chrono>

#include "../net/matchsnapshot.hpp"
#include "../net/netclient.hpp"
#include "../net/delayedhiddevice.hpp"
#include "../net/netmessages.hpp"
#include "../net/netserver.hpp"

const unsigned int replaySize_ms = 10000;
const unsigned int camPosSize = 150;//180; //130

namespace {

// Right-handed (det = +1) transforms between raw C++ match space and goal-local BoxNetSim space.
//   goal = 0: raw -X (scene +X) -> local = (-raw.y, raw.z, -raw.x - pitchHalfW)
//   goal = 1: raw +X (scene -X) -> local = ( raw.y, raw.z,  raw.x - pitchHalfW)
inline Vector3 GoalRawToLocal(int goal, const Vector3 &raw) {
  return (goal == 0)
      ? Vector3(-raw.coords[1], raw.coords[2], -raw.coords[0] - pitchHalfW)
      : Vector3( raw.coords[1], raw.coords[2],  raw.coords[0] - pitchHalfW);
}

inline Vector3 GoalRawDirToLocal(int goal, const Vector3 &dir) {
  return (goal == 0)
      ? Vector3(-dir.coords[1], dir.coords[2], -dir.coords[0])
      : Vector3( dir.coords[1], dir.coords[2],  dir.coords[0]);
}

inline Vector3 GoalLocalToRaw(int goal, const Vector3 &loc) {
  return (goal == 0)
      ? Vector3(-pitchHalfW - loc.coords[2], -loc.coords[0], loc.coords[1])
      : Vector3( pitchHalfW + loc.coords[2],  loc.coords[0], loc.coords[1]);
}

inline Vector3 GoalLocalDirToRaw(int goal, const Vector3 &dir) {
  return (goal == 0)
      ? Vector3(-dir.coords[2], -dir.coords[0], dir.coords[1])
      : Vector3( dir.coords[2],  dir.coords[0], dir.coords[1]);
}

} // namespace

Match::Match(MatchData *matchData, const std::vector<IHIDevice*> &controllers) : matchData(matchData), controllers(controllers) {

  Log(e_Notice, "Match", "Match", "Starting Match");

  // shared ptr to sessionState, because sessionState shouldn't die before match does
  sessionState = GetSessionState();

  iterations.SetData(0);
  actualTime_ms = 0;
  buf_matchTime_ms = 0;
  buf_actualTime_ms = 0;
  goalScoredTimer = 0;

  replayState->dirty = false;

  nettingHasChanged = false;
  goalBoxNetSleeping[0] = true;
  goalBoxNetSleeping[1] = true;
  remoteNetPrevBallPos = Vector3(0);
  remoteNetHasPrevBall = false;
  remoteNetPrevTime_ms = 0;

  remotePresentation = false;
  remoteAnimTableReady = false;
  pauseMenuRequested = false;
  setPieceTakerMenuRequested = false;
  setPieceTakerMenuOpen = false;
  setPieceTakerMenuSwallow = false;
  pendingSetPieceTaker = 0;
  remoteSetPieceTakerSlot = -1;
  extendedReplayFired = false;
  shootoutActive = false;
  shootoutPhase = e_ShootoutPhase_None;
  shootoutPhaseStart_ms = 0;
  shootoutOutcomeHold_ms = 0;
  shootoutAttackSide = 1;
  shootoutTeamSide[0] = -1;
  shootoutTeamSide[1] = 1;
  shootoutScore[0] = 0;
  shootoutScore[1] = 0;
  shootoutKickCount[0] = 0;
  shootoutKickCount[1] = 0;
  shootoutNext[0] = 0;
  shootoutNext[1] = 0;
  shootoutOrderPrepared[0] = false;
  shootoutOrderPrepared[1] = false;
  shootoutOrderPending = false;
  shootoutTakerTeam = 0;
  shootoutTaker = 0;
  shootoutEmotionPlayer = 0;
  shootoutLastOutcome = e_ShootoutOutcome_None;
  shootoutLastOutcomeKickerID = -1;
  shootoutOutcomeCounter = 0;
  shootoutLastDecisive = false;
  shootoutWinner = -1;
  shootoutKeeperTouched = false;
  shootoutStrikeTime_ms = 0;
  remoteCameraOverride = false;
  localPeerId = 0;
  remoteMaxRtt_ms = 0;
  remoteChargeRatio[0] = 0.0f;
  remoteChargeRatio[1] = 0.0f;
  remoteChargeSlot[0] = -1;
  remoteChargeSlot[1] = -1;
  remoteRefereeStateReady = false;
  remoteRefereeActive = false;
  remoteRefereeSetPiece = 0;
  remoteRefereeTeam = -1;
  remoteRefereePrepareTime_ms = 0;
  substitutionNoticeCounter = 0;
  remoteSubstitutionCounter = 0;
  remoteAppliedSubstitutions = 0;

  matchDurationFactor = GetConfiguration()->GetReal("match_duration", 1.0) * 0.2f + 0.05f;
  matchDifficulty = GetConfiguration()->GetReal("match_difficulty", 0.8f);

  Log(e_Notice, "Match", "Match", "Creating dynamicNode");

  dynamicNode = blunted::IntrusivePtr<Node>(new Node("dynamicNode"));
  GetScene3D()->AddNode(dynamicNode);

  Log(e_Notice, "Match", "Match", "Adding debugpilons");

  dynamicNode->AddObject(GetGreenDebugPilon());
  dynamicNode->AddObject(GetBlueDebugPilon());
  dynamicNode->AddObject(GetYellowDebugPilon());
  dynamicNode->AddObject(GetRedDebugPilon());
  dynamicNode->AddObject(GetSmallDebugCircle1());
  dynamicNode->AddObject(GetSmallDebugCircle2());
  dynamicNode->AddObject(GetLargeDebugCircle());


  // ball

  Log(e_Notice, "Match", "Match", "Creating a ball");

  ball = new Ball(this);


  // animation database

  Log(e_Notice, "Match", "Match", "Loading player animations");

  anims = std::shared_ptr<AnimCollection>(new AnimCollection(GetScene3D()));
  anims->Load("media/animations");


  // cache animation positions

  Log(e_Notice, "Match", "Match", "Caching animation positions");

  const std::vector < Animation* > &animationsTmp = anims->GetAnimations();
  for (unsigned int i = 0; i < animationsTmp.size(); i++) {
    std::vector<Vector3> positions;
    Animation *someAnim = animationsTmp.at(i);
    Quaternion dud;
    Vector3 position;
    //printf("name: %s\n", someAnim->GetName().c_str());
    for (int frame = 0; frame < someAnim->GetFrameCount(); frame++) {
      someAnim->GetKeyFrame("player", frame, dud, position, false, true);
      position.coords[2] = 0.0f;
      positions.push_back(position);
      //position.Print();
    }
    //printf("\n");
    animPositionCache.insert(std::pair < Animation*, std::vector<Vector3> >(someAnim, positions));
  }


  // full body model template

  Log(e_Notice, "Match", "Match", "Loading fullbody object");

  ObjectLoader loader;
  fullbodyNode = loader.LoadObject(GetScene3D(), "media/objects/players/fullbody.object");

  Log(e_Notice, "Match", "Match", "Fullbody object: getting vertex colors");

  GetVertexColors(colorCoords);

  designatedPossessionPlayer = 0;

  keeperStates[0] = e_KeeperState_None;
  keeperStates[1] = e_KeeperState_None;
  keeperHandsStart_ms[0] = 0;
  keeperHandsStart_ms[1] = 0;
  keeperDropStart_ms[0] = 0;
  keeperDropStart_ms[1] = 0;
  keeperCleanFootStart_ms[0] = 0;
  keeperCleanFootStart_ms[1] = 0;


  // teams

  Log(e_Notice, "Match", "Match", "Creating teams/players");

  assert(matchData != 0);

  teams[0] = 0;
  teams[1] = 0;
  teams[0] = new Team(0, this, matchData->GetTeamData(0));
  teams[1] = new Team(1, this, matchData->GetTeamData(1));
  teams[0]->InitPlayers(fullbodyNode, colorCoords);
  teams[1]->InitPlayers(fullbodyNode, colorCoords);

  for (int t = 0; t < 2; t++) {
    startingDbIds[t].clear();
    std::vector<Player*> starters;
    teams[t]->GetActivePlayers(starters);
    for (unsigned int i = 0; i < starters.size(); i++) {
      if (starters.at(i) && starters.at(i)->GetPlayerData()) {
        startingDbIds[t].push_back(starters.at(i)->GetPlayerData()->GetDatabaseID());
      }
    }
  }

  std::vector<Player*> activePlayers;
  teams[0]->GetActivePlayers(activePlayers);
  designatedPossessionPlayer = activePlayers.at(0);
  ballRetainer = 0;


  // officials

  Log(e_Notice, "Match", "Match", "Creating referee/linesmen models");

  blunted::IntrusivePtr < Resource<Surface> > kit;
  officials = new Officials(this, fullbodyNode, colorCoords, kit, anims);

  dynamicNode->AddObject(officials->GetYellowCardGeom());
  dynamicNode->AddObject(officials->GetRedCardGeom());


  // camera

  Log(e_Notice, "Match", "Match", "Creating camera objects");

  camera = static_pointer_cast<Camera>(ObjectFactory::GetInstance().CreateObject("camera", e_ObjectType_Camera));
  GetScene3D()->CreateSystemObjects(camera);
  camera->Init();

  camera->SetFOV(25);
  cameraNode = blunted::IntrusivePtr<Node>(new Node("cameraNode"));
  cameraNode->AddObject(camera);
  cameraNode->SetPosition(Vector3(40, 0, 100));
  GetDynamicNode()->AddNode(cameraNode);

  cameraUserZoom = GetConfiguration()->GetReal("camera_zoom", _default_CameraZoom);
  cameraUserHeight = GetConfiguration()->GetReal("camera_height", _default_CameraHeight);
  cameraUserFOV = GetConfiguration()->GetReal("camera_fov", _default_CameraFOV);
  cameraUserAngleFactor = GetConfiguration()->GetReal("camera_anglefactor", _default_CameraAngleFactor);

  autoUpdateIngameCamera = true;

  setPieceCameraActive = false;
  setPieceCameraOrientation = QUATERNION_IDENTITY;
  setPieceCameraNodeOrientation = QUATERNION_IDENTITY;
  setPieceCameraNodePosition = Vector3(0);
  setPieceCameraFOV = 60.0f;
  setPieceCameraNearCap = 1.0f;
  setPieceCameraFarCap = 220.0f;


  // stadium, goals, and procedural pitch are rendered by Godot (not gpf_core)

  // sun

  Log(e_Notice, "Match", "Match", "Loading sun object");

  sunNode = loader.LoadObject(GetScene3D(), "media/objects/lighting/generic.object");
  GetDynamicNode()->AddNode(sunNode);
  SetRandomSunParams();


  // set-piece presentation (spec В§2): roles/HUD for the local players, owned by the match
  setPiecePresentation = new SetPiecePresentation(this);


  // human gamers

  Log(e_Notice, "Match", "Match", "Human gamer controller init");

  UpdateControllerSetup();


  // 12th man sound

  Log(e_Notice, "Match", "Match", "Loading crowd sounds");

  blunted::IntrusivePtr < Resource<SoundBuffer> > soundBufferRes = ResourceManagerPool::GetInstance().GetManager<SoundBuffer>(e_ResourceType_SoundBuffer)->Fetch("media/sounds/crowd01.wav", true, true);
  crowd01 = blunted::static_pointer_cast<Sound>(ObjectFactory::GetInstance().CreateObject("crowd01sound", e_ObjectType_Sound));
  GetScene3D()->CreateSystemObjects(crowd01);
  crowd01->SetSoundBuffer(soundBufferRes);
  crowd01->SetGain(0.0f);
  crowd01->SetLoop(true);
  crowd01->Poke(e_SystemType_Audio);
  GetScene3D()->AddObject(crowd01);

  soundBufferRes = ResourceManagerPool::GetInstance().GetManager<SoundBuffer>(e_ResourceType_SoundBuffer)->Fetch("media/sounds/crowd02.wav", true, true);
  crowd02 = blunted::static_pointer_cast<Sound>(ObjectFactory::GetInstance().CreateObject("crowd02sound", e_ObjectType_Sound));
  GetScene3D()->CreateSystemObjects(crowd02);
  crowd02->SetSoundBuffer(soundBufferRes);
  crowd02->SetGain(0.0f);
  crowd02->SetLoop(true);
  crowd02->Poke(e_SystemType_Audio);
  GetScene3D()->AddObject(crowd02);


  // match params

  matchTime_ms = 0;
  pause = false;
  phaseBreak = false;
  inPlay = false;
  setPieceType = e_SetPiece_None;
  goalScored = false;
  ballIsInGoal = false;
  lastGoalTeamID = 0;
  for (unsigned int i = 0; i < e_TouchType_SIZE; i++) {
    lastTouchTeamIDs[i] = -1;
  }
  lastTouchTeamID = -1;
  lastGoalScorer = 0;
  bestPossessionTeamID = -1;
  lastIntentionalTouchPlayer = nullptr;
  lastIntentionalTouchTeamID = -1;
  lastIntentionalTouchActualTime_ms = 0;
  prevIntentionalTouchPlayer = nullptr;
  prevIntentionalTouchTeamID = -1;
  prevIntentionalTouchActualTime_ms = 0;
  lastRestartSetPiece = e_SetPiece_None;
  touchesSinceRestart = 0;
  SetMatchPhase(e_MatchPhase_PreMatch);

  gameSequenceInfo = GetScheduler()->GetTaskSequenceInfo("game");

  previousProcessTime_ms = EnvironmentManager::GetInstance().GetTime_ms() - gameSequenceInfo.startTime_ms;
  previousPutTime_ms = EnvironmentManager::GetInstance().GetTime_ms() - gameSequenceInfo.startTime_ms;
  timeSincePreviousProcess_ms = 0;
  timeSincePreviousPut_ms = 0;


  // everybody hates him, this poor bloke

  Log(e_Notice, "Match", "Match", "Creating referee functionality");

  referee = new Referee(this);


  // HUD state (rendered by Godot shell; no legacy Gui2 widgets)
  messageCaptionRemoveTime_ms = actualTime_ms + 5000;
  setPieceTakerHintVisible = false;
  setPieceTakerHintText = "";
  substitutionCaptionRemoveTime_ms = actualTime_ms;
  lastSpamMessage = "";
  lastSpamMessageTime_ms = 0;
  spamMessageCounter = 0;
  remoteSpamMessageCounter = 0;

  // for usage in destructor
  scene3D = GetScene3D();


  // replays

  Log(e_Notice, "Match", "Match", "Initialising replay data array");

  std::list < blunted::IntrusivePtr<Spatial> > spatials;
  GetReplaySpatials(spatials);

  std::list < blunted::IntrusivePtr<Spatial> >::iterator spatialIter = spatials.begin();
  while (spatialIter != spatials.end()) {
    ReplaySpatial *spatial = new ReplaySpatial(GetReplaySize_ms() / 10);
    spatial->spatial = *spatialIter;
    replay.push_back(spatial);
    spatialIter++;
  }

  excitement = 0.0f;

  lastBodyBallCollisionTime_ms = 0;

  gameOver = false;

  debugRemoveOpponents = false;

  possessionSideHistory = new ValueHistory<float>(6000);

  BuildGoalNets();
  InitKeeperV2Controllers();

  Log(e_Notice, "Match", "Match", "Done creating match!");


  // light test

  int maxTestLights = 0;
  if (maxTestLights > 0) {
    std::vector<blunted::IntrusivePtr<Light>> lightTest(maxTestLights);
    for (int li = 0; li < maxTestLights; li++) {
      lightTest[li] = static_pointer_cast<Light>(ObjectFactory::GetInstance().CreateObject("testLight #" + int_to_str(li), e_ObjectType_Light));
      scene3D->CreateSystemObjects(lightTest[li]);
      lightTest[li]->SetShadow(false);
      lightTest[li]->SetType(e_LightType_Point);
      lightTest[li]->SetColor(Vector3(sin(li) * 0.5f + 0.5f, sin(li + 0.66f * pi) * 0.5f + 0.5f, sin(li * 1.33f * pi) * 0.5f + 0.5f));
      lightTest[li]->SetPosition(Vector3(sin(li / (float)maxTestLights * 2 * pi) * 40, cos(li / (float)maxTestLights * 2 * pi) * 30, 0.5f));
      lightTest[li]->SetRadius(8.0f);
      scene3D->AddObject(lightTest[li]);
    }
  }


  if (Verbose()) printf("ready..\n");
  sig_OnCreatedMatch(this);
  if (Verbose()) printf("set..\n");
}

Match::~Match() {
}

void Match::Exit() {
  if (Verbose()) printf("exiting match.. ");

  if (Verbose()) printf("\nscene3D tree before match Exit():\n");
  if (Verbose()) scene3D->PrintTree();


  delete possessionSideHistory;

  anims.reset();
  teams[0]->Exit();
  teams[1]->Exit();
  delete teams[0];
  delete teams[1];
  delete officials;
  delete ball;
  delete referee;
  delete setPiecePresentation;
  delete matchData;
  sessionState->SetMatchData(0);

  for (unsigned int i = 0; i < mentalImages.size(); i++) {
    delete mentalImages.at(i);
  }
  mentalImages.clear();

  for (unsigned int i = 0; i < replay.size(); i++) {
    delete replay.at(i);
  }

  fullbodyNode->Exit();
  fullbodyNode.reset();

  // remove, don't delete, because main.cpp is owner
  GetDynamicNode()->RemoveObject(GetGreenDebugPilon());
  GetDynamicNode()->RemoveObject(GetBlueDebugPilon());
  GetDynamicNode()->RemoveObject(GetYellowDebugPilon());
  GetDynamicNode()->RemoveObject(GetRedDebugPilon());
  GetDynamicNode()->RemoveObject(GetSmallDebugCircle1());
  GetDynamicNode()->RemoveObject(GetSmallDebugCircle2());
  GetDynamicNode()->RemoveObject(GetLargeDebugCircle());

  scene3D->DeleteNode(GetDynamicNode());
  if (stadiumNode) scene3D->DeleteNode(stadiumNode);
  if (goalsNode) scene3D->DeleteNode(goalsNode);

  scene3D->DeleteObject(crowd01);
  scene3D->DeleteObject(crowd02);

  animPositionCache.clear();

  sessionState.reset();
  if (Verbose()) printf("remaining tree (should be none):\n");
  if (Verbose()) scene3D->PrintTree();
  if (Verbose()) printf("done printing\n");

  if (Verbose()) printf("done\n");

/*
  if (missingAnims.size() > 0) {
    printf("*** MISSING ANIMS ***\n");
    std::sort(missingAnims.begin(), missingAnims.end());
    for (unsigned int i = 0; i < missingAnims.size(); i++) {
      //printf("[%i times] dir %f, %f, %f; velo %i; bodydir(abs) %f, %f, %f\n", missingAnims.at(i).timesMissed, missingAnims.at(i).outgoingDirection.coords[0], missingAnims.at(i).outgoingDirection.coords[1], missingAnims.at(i).outgoingDirection.coords[2], missingAnims.at(i).outgoingVelocity, missingAnims.at(i).outgoingBodyDirectionAbs.coords[0], missingAnims.at(i).outgoingBodyDirectionAbs.coords[1], missingAnims.at(i).outgoingBodyDirectionAbs.coords[2]);
      printf("[%i times] dir %i; velo %i; bodydir(rel) %i; average difference: %i\n", missingAnims.at(i).timesMissed, int(round(missingAnims.at(i).outgoingDirection.GetAngle2D(Vector3(0, -1, 0)) / pi * 180.0f)), missingAnims.at(i).outgoingVelocity, int(round(missingAnims.at(i).outgoingBodyDirection.GetAngle2D(Vector3(0, -1, 0)) / pi * 180.0f)), int(round(missingAnims.at(i).angleDifference / pi * 180.0f)));
    }
    printf("*********************\n");
    missingAnims.clear();
  }
*/

  sig_OnExitedMatch(this);
}

void Match::Pause(bool doPause) {
  if (remotePresentation) {
    // Thin client: the host arbitrates pause. Apply locally for UI feedback and
    // request it from the host; the PauseState broadcast confirms/corrects us.
    std::shared_ptr<NetClient> client = sessionState->GetNetClient();
    if (client) client->SendPauseRequest(doPause);
    pause = doPause;
    pauseMenuRequested = doPause;
    if (!doPause) phaseBreak = false;
    return;
  }

  pause = doPause;
  pauseMenuRequested = doPause;
  if (!doPause) phaseBreak = false;
  std::shared_ptr<NetServer> server = sessionState->GetNetServer();
  if (server) {
    // Resume votes only matter while paused; clear them on any pause change.
    server->ResetResumeVotes();
    server->BroadcastPause(doPause, phaseBreak);
  }
}

void Match::SetSetPieceTaker(Player *newTaker) {
  // Change the actual taker of the current set piece (#30). Host-authoritative: the same human gamer
  // that controlled the old taker keeps control, now of the new one. Designated players are re-pointed
  // and the new taker is walked to the ball spot by the team controller.
  if (!IsInSetPiece()) return;
  Player *oldTaker = referee->GetBuffer().taker;
  if (!oldTaker || !newTaker || newTaker == oldTaker) return;
  if (!newTaker->IsActive() || newTaker->GetTeamID() != oldTaker->GetTeamID()) return;

  Team *team = teams[newTaker->GetTeamID()];
  referee->SetTaker(newTaker);
  // Recompute the taking team's set-piece layout with the chosen taker: the new taker walks to the
  // ball, the old one returns to its slot (otherwise every change left another body behind the ball).
  team->GetController()->PrepareSetPiece(team->GetController()->GetSetPieceType(), newTaker->GetTeamID(), newTaker);
  referee->ClearFreeKickLane();
  team->SelectPlayerForTakerChange(oldTaker, newTaker);
  designatedPossessionPlayer = newTaker;
  SyncKeeperV2OwnershipForTick();
}

bool Match::ConsumeReplayStop() {
  if (remotePresentation) {
    std::shared_ptr<NetClient> client = sessionState->GetNetClient();
    return client && client->ConsumeReplayStop();
  }
  std::shared_ptr<NetServer> server = sessionState->GetNetServer();
  return server && server->ConsumeReplayStop();
}

void Match::BroadcastReplayStop() {
  if (remotePresentation) {
    std::shared_ptr<NetClient> client = sessionState->GetNetClient();
    if (client) client->SendReplayStop();
  } else {
    std::shared_ptr<NetServer> server = sessionState->GetNetServer();
    if (server) server->BroadcastReplayStop();
  }
}

void Match::SetRandomSunParams() {

  if (Verbose()) printf("setting random sun params\n");

  float brightness = 1.0f;

  Vector3 sunPos = Vector3(-1.2f, 0.4f, 1.0f); // sane default
  float averageHeightMultiplier = 1.3f;
  sunPos = Vector3(clamp(random(-1.7f, 1.7f), -1.0, 1.0), clamp(random(-1.7f, 1.7f), -1.0, 1.0), averageHeightMultiplier);
  sunPos.Normalize();
  if (random(0, 1) > 0.5f && sunPos.coords[1] > 0.25f) sunPos.coords[1] = -sunPos.coords[1]; // sun more often on (default) camera side (coming from front == clearer lighting on players)
  sunNode->GetObject("sun")->SetPosition(sunPos * 10000.0f);

  float defaultRadius = 1000000.0f;
  float sunRadius = defaultRadius;
  static_pointer_cast<Light>(sunNode->GetObject("sun"))->SetRadius(sunRadius);

  Vector3 sunColorNoon(0.9, 0.8, 1.0); sunColorNoon *= 1.4f;
  Vector3 sunColorDusk(1.4, 0.9, 0.7); sunColorDusk *= 1.2f;

  float noonBias = pow(NormalizedClamp(sunPos.coords[2], 0.5f, 1.0f), 1.2f);
  Vector3 sunColor = sunColorNoon * noonBias + sunColorDusk * (1.0f - noonBias);

  Vector3 randomAddition(random(-0.1, 0.1), random(-0.1, 0.1), random(-0.1, 0.1));
  randomAddition *= 1.2f;
  sunColor += randomAddition;

  if (Verbose()) printf("sunlight noonbias: %f, random addition: ", noonBias);
  if (Verbose()) randomAddition.Print();

  static_pointer_cast<Light>(sunNode->GetObject("sun"))->SetColor(sunColor * brightness);
}

void Match::GetCameraState(Quaternion &outCameraOrientation, Quaternion &outNodeOrientation, Vector3 &outNodePosition, float &outFov, float &outNearCap, float &outFarCap) {
  outCameraOrientation = cameraOrientation;
  outNodeOrientation = cameraNodeOrientation;
  outNodePosition = cameraNodePosition;
  outFov = cameraFOV;
  outNearCap = cameraNearCap;
  outFarCap = cameraFarCap;
}

void Match::GetSunParams(Vector3 &position, Vector3 &color) {
  position = sunNode->GetObject("sun")->GetPosition();
  color = static_pointer_cast<Light>(sunNode->GetObject("sun"))->GetColor();
}

void Match::SetSunParams(const Vector3 &position, const Vector3 &color) {
  sunNode->GetObject("sun")->SetPosition(position);
  static_pointer_cast<Light>(sunNode->GetObject("sun"))->SetColor(color);
}

void Match::DebugParkOpponents(bool park) {
  if (shootoutActive) return; // shootout owns player parking via ParkShootoutPlayers()
  for (int t = 0; t < 2; t++) {
    if (teams[t]->GetHumanGamerCount() > 0) continue; // never touch a team with a live human
    Player *goalie = teams[t]->GetGoalie();
    const std::vector<Player*> &players = teams[t]->GetAllPlayers();
    for (unsigned int p = 0; p < players.size(); p++) {
      Player *player = players.at(p);
      if (!player->IsActive() || player == goalie) continue; // keeper stays in goal
      if (park) {
        player->ResetPosition(Vector3(60.0f, -35.0f + p * 6.0f, 0.0f), Vector3(0, 0, 0));
      } else {
        Vector3 basePos = player->GetFormationEntry().position * Vector3(-teams[t]->GetSide() * pitchHalfW * 0.7f, -teams[t]->GetSide() * pitchHalfH * 0.7f, 0.0f);
        player->ResetPosition(basePos, Vector3(0, 0, 0));
      }
    }
  }
}

bool Match::LoadArenaExtraAnim(const std::string &filepath) {
  if (!anims || filepath.empty()) return false;
  std::vector<Animation*> added = anims->LoadExtraAnimFile(filepath);
  for (unsigned int i = 0; i < added.size(); i++) {
    Animation *someAnim = added.at(i);
    std::vector<Vector3> positions;
    Quaternion dud;
    Vector3 position;
    for (int frame = 0; frame < someAnim->GetFrameCount(); frame++) {
      someAnim->GetKeyFrame("player", frame, dud, position, false, true);
      position.coords[2] = 0.0f;
      positions.push_back(position);
    }
    animPositionCache[someAnim] = positions;
  }
  return !added.empty();
}

void Match::DebugParkAllExceptHuman(bool park, int keepPlayerId) {
  Player *keep = nullptr;
  Team *keepTeam = nullptr;
  Player *keepOpp = nullptr;
  const int oppId = (soloArenaMode && soloArenaOpponentId >= 0) ? soloArenaOpponentId : -1;
  for (int t = 0; t < 2; t++) {
    const std::vector<Player*> &players = teams[t]->GetAllPlayers();
    for (unsigned int p = 0; p < players.size(); p++) {
      Player *player = players.at(p);
      if (!player->IsActive()) continue;
      if (keepPlayerId >= 0) {
        if (player->GetID() == keepPlayerId) {
          keep = player;
          keepTeam = teams[t];
        }
      } else if (player->GetExternalController() != nullptr) {
        keep = player;
        keepTeam = teams[t];
      }
      if (oppId >= 0 && player->GetID() == oppId) {
        keepOpp = player;
      }
    }
  }
  if (park && soloArenaMode && keep && keepTeam &&
      keepTeam->GetHumanGamerCount() > 0 && !keepTeam->IsHumanControlled(keep->GetID())) {
    keepTeam->SelectPlayer(keep);
  }
  const bool duelMode = (park && soloArenaMode && keepOpp != nullptr);
  int slot = 0;
  for (int t = 0; t < 2; t++) {
    const std::vector<Player*> &players = teams[t]->GetAllPlayers();
    TeamAIController *teamCtrl = teams[t]->GetController();
    for (unsigned int p = 0; p < players.size(); p++) {
      Player *player = players.at(p);
      if (!player->IsActive() || player == keep || player == keepOpp) continue;
      if (park && soloArenaMode && teamCtrl && teamCtrl->IsFreeKickWallPlayer(player)) continue;
      if (park) {
        // In Defender Duel mode or non-arena solo shot drills, park non-active players far behind
        // the opposite goal (-X) so parked teammates are never ahead of an AI striker toward +X goal.
        const float parkX = (duelMode || !soloArenaMode) ? (-95.0f - t * 5.0f) : (85.0f + t * 5.0f);
        player->ResetPosition(Vector3(parkX, -45.0f + slot * 3.5f, 0.0f), Vector3(parkX, 0.0f, 0.0f));
      } else {
        Vector3 basePos = player->GetFormationEntry().position * Vector3(-teams[t]->GetSide() * pitchHalfW * 0.7f, -teams[t]->GetSide() * pitchHalfH * 0.7f, 0.0f);
        player->ResetPosition(basePos, Vector3(0, 0, 0));
      }
      slot++;
    }
  }
}

void Match::DebugResetSoloDribble(int playerId, const Vector3 &playerPos, const Vector3 &ballOffset) {
  soloArenaOpponentId = -1;
  Player *target = nullptr;
  int targetTeam = -1;
  for (int t = 0; t < 2 && !target; t++) {
    const std::vector<Player*> &players = teams[t]->GetAllPlayers();
    for (unsigned int p = 0; p < players.size(); p++) {
      Player *player = players.at(p);
      if (!player->IsActive()) continue;
      if (playerId >= 0 ? (player->GetID() == playerId) : (player->GetExternalController() != nullptr)) {
        target = player;
        targetTeam = t;
        break;
      }
    }
  }
  if (!target) return;

  SetMatchPhase(e_MatchPhase_1stHalf);
  StopSetPiece();
  for (int t = 0; t < 2; t++) {
    if (teams[t] && teams[t]->GetController()) {
      teams[t]->GetController()->ClearFreeKickWall();
    }
  }
  soloArenaForcedTaker = nullptr;
  if (setPiecePresentation) setPiecePresentation->ResetCameraForShootout();
  SetGoalScored(false);
  SetBallRetainer(nullptr);
  StartPlay();

  Vector3 lookAt = playerPos + Vector3(5.0f, 0.0f, 0.0f);
  target->ResetPosition(playerPos, lookAt);
  if (targetTeam >= 0) {
    teams[targetTeam]->SelectPlayer(target);
  }
  DebugParkAllExceptHuman(true, target->GetID());

  Vector3 ballPos = playerPos + ballOffset;
  if (ballPos.coords[2] < 0.11f) ballPos.coords[2] = 0.11f;
  ball->ResetSituation(Vector3(ballPos.coords[0], ballPos.coords[1], 0.0f));
  ball->SetPosition(ballPos);
  ball->SetMomentum(Vector3(0.0f, 0.0f, 0.0f));
  ball->SetRotation(0.0f, 0.0f, 0.0f, 1.0f);
}

bool Match::IsSoloArenaDefenderDuel() const {
  if (!soloArenaMode || soloArenaOpponentId < 0) return false;
  for (int t = 0; t < 2; ++t) {
    if (!teams[t]) continue;
    Player *gk = teams[t]->GetGoalie();
    if (gk && gk->GetID() == soloArenaOpponentId) {
      return false;
    }
  }
  return true;
}

void Match::DebugResetArenaDuel(int humanPlayerId, const Vector3 &humanPos, int aiPlayerId, const Vector3 &aiPos, const Vector3 &ballOffsetFromAi) {
  Player *human = nullptr;
  Player *ai = nullptr;
  int humanTeam = -1;
  int aiTeam = -1;
  for (int t = 0; t < 2; t++) {
    const std::vector<Player*> &players = teams[t]->GetAllPlayers();
    for (unsigned int p = 0; p < players.size(); p++) {
      Player *player = players.at(p);
      if (!player->IsActive()) continue;
      if (player->GetID() == humanPlayerId) {
        human = player;
        humanTeam = t;
      }
      if (player->GetID() == aiPlayerId) {
        ai = player;
        aiTeam = t;
      }
    }
  }
  if (!human || !ai) return;

  SetMatchPhase(e_MatchPhase_1stHalf);
  StopSetPiece();
  for (int t = 0; t < 2; t++) {
    if (teams[t] && teams[t]->GetController()) {
      teams[t]->GetController()->ClearFreeKickWall();
    }
  }
  soloArenaForcedTaker = nullptr;
  soloArenaHoldTaker = false;
  soloArenaOpponentId = ai->GetID();
  if (setPiecePresentation) setPiecePresentation->ResetCameraForShootout();
  SetGoalScored(false);
  SetBallRetainer(nullptr);
  StartPlay();

  Vector3 aiLookAt = Vector3(-teams[aiTeam]->GetSide() * pitchHalfW, aiPos.coords[1] * 0.4f, 0.0f);
  human->ResetPosition(humanPos, aiPos);
  ai->ResetPosition(aiPos, aiLookAt);
  if (human->GetController()) human->GetController()->Reset();
  if (ai->GetController()) ai->GetController()->Reset();
  if (humanTeam >= 0) {
    teams[humanTeam]->SelectPlayer(human);
  }
  DebugParkAllExceptHuman(true, human->GetID());

  Vector3 ballPos = aiPos + ballOffsetFromAi;
  if (ballPos.coords[2] < 0.11f) ballPos.coords[2] = 0.11f;
  ball->ResetSituation(Vector3(ballPos.coords[0], ballPos.coords[1], 0.0f));
  ball->SetPosition(ballPos);
  ball->SetMomentum(Vector3(0.0f, 0.0f, 0.0f));
  ball->SetRotation(0.0f, 0.0f, 0.0f, 1.0f);
  if (aiTeam >= 0) {
    teams[aiTeam]->SetLastTouchPlayer(ai, e_TouchType_Intentional_Nonkicked);
  }
  if (IsCppKeeperV2Active()) {
    ResetKeeperV2Controllers();
  }
}

void Match::DebugStartArenaSetPiece(int playerId, e_SetPiece setPiece, const Vector3 &ballPos) {
  if (!soloArenaMode || setPiece == e_SetPiece_None) return;
  soloArenaOpponentId = -1;
  Player *target = nullptr;
  int targetTeam = -1;
  for (int t = 0; t < 2 && !target; t++) {
    const std::vector<Player*> &players = teams[t]->GetAllPlayers();
    for (unsigned int p = 0; p < players.size(); p++) {
      Player *player = players.at(p);
      if (!player->IsActive()) continue;
      if (playerId >= 0 ? (player->GetID() == playerId) : (player->GetExternalController() != nullptr)) {
        target = player;
        targetTeam = t;
        break;
      }
    }
  }
  if (!target || targetTeam < 0) return;

  SetMatchPhase(e_MatchPhase_1stHalf);
  StopSetPiece();
  if (setPiecePresentation) setPiecePresentation->ResetCameraForShootout();
  SetGoalScored(false);
  SetBallRetainer(nullptr);

  soloArenaForcedTaker = target;
  teams[targetTeam]->SelectPlayer(target);
  referee->StartImmediateArenaSetPiece(setPiece, targetTeam, Vector3(ballPos.coords[0], ballPos.coords[1], 0.0f));
  if (setPiecePresentation) {
    setPiecePresentation->Process();
    setPiecePresentation->UpdateCamera();
  }
}

void Match::DebugSetPlayerLeftFooted(int playerId, bool leftFooted) {
  for (int t = 0; t < 2; t++) {
    const std::vector<Player*> &players = teams[t]->GetAllPlayers();
    for (unsigned int p = 0; p < players.size(); p++) {
      Player *player = players.at(p);
      if (!player->IsActive()) continue;
      if (playerId >= 0 ? (player->GetID() == playerId) : (player->GetExternalController() != nullptr)) {
        if (player->GetPlayerData()) {
          player->GetPlayerData()->SetLeftFooted(leftFooted);
        }
        return;
      }
    }
  }
}

bool Match::DebugIsPlayerLeftFooted(int playerId) const {
  for (int t = 0; t < 2; t++) {
    const std::vector<Player*> &players = teams[t]->GetAllPlayers();
    for (unsigned int p = 0; p < players.size(); p++) {
      Player *player = players.at(p);
      if (!player->IsActive()) continue;
      if (playerId >= 0 ? (player->GetID() == playerId) : (player->GetExternalController() != nullptr)) {
        return player->IsLeftFooted();
      }
    }
  }
  return false;
}

void Match::GetMatchEnvironment(NetMatchEnvironment &environment) {
  GetSunParams(environment.sunPosition, environment.sunColor);
}

void Match::BroadcastMatchOptions() {
  std::shared_ptr<NetServer> server = sessionState->GetNetServer();
  if (!server) return;
  NetMatchEnvironment environment;
  GetMatchEnvironment(environment);
  NetBuffer buffer;
  WriteMatchEnvironment(buffer, environment);
  server->BroadcastMessage(e_NetMessage_MatchEnvironment, buffer);
}

void Match::RandomizeAdboards(blunted::IntrusivePtr<Node> /*stadiumNode*/) {
}

void Match::UpdateControllerSetup() {

  // remove current gamers
  teams[0]->DeleteHumanGamers();
  teams[1]->DeleteHumanGamers();

  // add new
  const std::vector<SideSelection> sides = sessionState->GetControllerSetup();
  const std::vector<IHIDevice*> &controllers = GetControllers();
  for (unsigned int i = 0; i < sides.size(); i++) {
    if (sides.at(i).side != 0) {
      int teamID = int(round(sides.at(i).side * 0.5 + 0.5));
      IHIDevice *device = 0;
      if (sides.at(i).joystickID != 0) {
        for (unsigned int c = 1; c < controllers.size(); c++) {
          HIDGamepad *pad = static_cast<HIDGamepad*>(controllers.at(c));
          if (pad->GetJoystickID() == sides.at(i).joystickID) { device = controllers.at(c); break; }
        }
      } else {
        for (unsigned int c = 0; c < controllers.size(); c++) {
          if (controllers.at(c)->GetDeviceType() == e_HIDeviceType_Keyboard) { device = controllers.at(c); break; }
        }
      }
      if (device) teams[teamID]->AddHumanGamer(device, (e_PlayerColor)i); // todo: proper color
    }
  }
}

void Match::UpdateSetPieceTakerMenuRelease() {
  if (!setPieceTakerMenuSwallow) return;
  IHIDevice *device = setPiecePresentation->LocalKickerDevice();
  if (!device) { setPieceTakerMenuSwallow = false; return; }

  // On a network host this is a DelayedHIDDevice: the GUI sees its source immediately, but gameplay
  // sees it later. Keep the latch until both the source and every buffered/current sample are idle.
  DelayedHIDDevice *delayedDevice = dynamic_cast<DelayedHIDDevice*>(device);
  if (delayedDevice) {
    if (!delayedDevice->IsInputDrained()) return;
  } else if (SetPiecePresentation::IsKickButtonPressed(device) ||
             device->GetButton(e_ButtonFunction_Select) ||
             device->GetButton(e_ButtonFunction_Start)) {
    return;
  }

  setPieceTakerMenuSwallow = false;
}

void Match::UpdateSetPieceTakerHint() {
  // Plain-text prompt while a local human takes a set piece and has not started the kick (#30).
  bool visible = false;
  std::string text;
  if (!pause && setPiecePresentation->IsLocalTaker() && !IsSetPieceTakerMenuInputBlocked()) {
    IHIDevice *device = setPiecePresentation->LocalKickerDevice();
    if (device && !SetPiecePresentation::IsKickButtonPressed(device)) {
      visible = true;
      text = (device->GetDeviceType() == e_HIDeviceType_Keyboard) ? "Tab: change taker"
                                                                  : "Share: change taker";
    }
  }
  if (visible == setPieceTakerHintVisible && (!visible || text == setPieceTakerHintText)) return;

  setPieceTakerHintVisible = visible;
  setPieceTakerHintText = text;
}

void Match::SpamMessage(const std::string &msg, int time_ms) {
  messageCaptionRemoveTime_ms = actualTime_ms + time_ms;
  lastSpamMessage = msg;
  lastSpamMessageTime_ms = time_ms;
  spamMessageCounter++;
}

void Match::ShowSubstitutionNotices(const std::vector<std::string> &msgs, int time_ms) {
  (void)msgs;
  substitutionCaptionRemoveTime_ms = actualTime_ms + time_ms;
}

Player *Match::GetPlayer(int playerID) {
  for (int t = 0; t < 2; t++) {
    for (unsigned int p = 0; p < teams[t]->GetAllPlayers().size(); p++) {
      if (teams[t]->GetAllPlayers().at(p)->GetID() == playerID) {
        return teams[t]->GetAllPlayers().at(p);
      }
    }
  }

  assert(1 == 2); // shouldn't be here ;)
  return 0;
}

void Match::OnPlayerLeftPitch(Player *player) {
  if (!player) return;
  if (ballRetainer == player) ballRetainer = 0;
  if (lastGoalScorer == player) lastGoalScorer = 0;
  if (lastIntentionalTouchPlayer == player) {
    lastIntentionalTouchPlayer = nullptr;
    lastIntentionalTouchTeamID = -1;
    lastIntentionalTouchActualTime_ms = 0;
  }
  if (prevIntentionalTouchPlayer == player) {
    prevIntentionalTouchPlayer = nullptr;
    prevIntentionalTouchTeamID = -1;
    prevIntentionalTouchActualTime_ms = 0;
  }
}

void Match::OnPlayerTouch(Player *player, e_TouchType touchType) {
  if (!player || !player->GetTeam()) return;
  if (touchType != e_TouchType_Intentional_Kicked && touchType != e_TouchType_Intentional_Nonkicked) {
    return;
  }
  touchesSinceRestart++;
  const int teamID = player->GetTeam()->GetID();
  if (lastIntentionalTouchPlayer == nullptr || teamID != lastIntentionalTouchTeamID) {
    prevIntentionalTouchPlayer = nullptr;
    prevIntentionalTouchTeamID = -1;
    prevIntentionalTouchActualTime_ms = 0;
    lastIntentionalTouchPlayer = player;
    lastIntentionalTouchTeamID = teamID;
    lastIntentionalTouchActualTime_ms = actualTime_ms;
  } else if (player != lastIntentionalTouchPlayer) {
    prevIntentionalTouchPlayer = lastIntentionalTouchPlayer;
    prevIntentionalTouchTeamID = lastIntentionalTouchTeamID;
    prevIntentionalTouchActualTime_ms = lastIntentionalTouchActualTime_ms;
    lastIntentionalTouchPlayer = player;
    lastIntentionalTouchTeamID = teamID;
    lastIntentionalTouchActualTime_ms = actualTime_ms;
  } else {
    lastIntentionalTouchActualTime_ms = actualTime_ms;
  }
}

void Match::RecordCard(int teamID, int playerDbId, const std::string &kind) {
  if (teamID < 0 || teamID > 1 || playerDbId <= 0) return;
  CardRecord rec;
  rec.teamId = teamID;
  rec.playerDbId = playerDbId;
  rec.minute = std::clamp((int)(matchTime_ms / 60000) + 1, 1, 120);
  rec.kind = kind;
  cardRecords.push_back(rec);
}

void Match::RecordScoreAt90() {
  if (scoreAt90Recorded) return;
  scoreAt90[0] = matchData->GetGoalCount(0);
  scoreAt90[1] = matchData->GetGoalCount(1);
  scoreAt90Recorded = true;
}

bool Match::IsTieLevel(bool afterExtraTime) const {
  const MatchRules &rules = matchData->GetMatchRules();
  const int s0 = matchData->GetGoalCount(0);
  const int s1 = matchData->GetGoalCount(1);
  if (!rules.isSecondLeg) {
    return s0 == s1;
  }
  const int agg0 = rules.leg1Home + s0;
  const int agg1 = rules.leg1Away + s1;
  if (agg0 != agg1) return false;
  if (rules.awayGoals) {
    const int away0 = rules.leg1Home;
    const int away1 = (!afterExtraTime || rules.awayGoalsExtraTime)
        ? s1
        : (scoreAt90Recorded ? scoreAt90[1] : s1);
    if (away0 != away1) return false;
  }
  return true;
}

void Match::GetAllTeamPlayers(int teamID, std::vector<Player*> &players) {
  teams[teamID]->GetAllPlayers(players);
}

void Match::GetActiveTeamPlayers(int teamID, std::vector<Player*> &players) {
  teams[teamID]->GetActivePlayers(players);
}

void Match::GetOfficialPlayers(std::vector<PlayerBase*> &players) {
  officials->GetPlayers(players);
}

bool Match::QueueSubstitution(int teamID, int outPlayerID, int inPlayerID) {
  if (teamID < 0 || teamID > 1) return false;
  Team *team = teams[teamID];
  if (!team) return false;

  Player *out = team->GetPlayer(outPlayerID);
  Player *in = team->GetPlayer(inPlayerID);
  if (!out || !in || outPlayerID == inPlayerID) return false;
  if (out->GetPlayerData()->IsBlocked() || in->GetPlayerData()->IsBlocked()) return false;
  if (team->HasLeftPitch(inPlayerID)) return false; // already went off; no return

  // The outgoing player must be on the pitch now, or already queued to come on
  // (a chain: X->Z, then Z->W). The incoming player must be off the pitch and
  // not already queued to come on.
  bool outAvailable = out->IsActive();
  for (unsigned int i = 0; i < pendingSubstitutions.size(); i++) {
    const Substitution &s = pendingSubstitutions.at(i);
    if (s.teamID != teamID) continue;
    if (s.inPlayerID == outPlayerID) outAvailable = true;
    if (s.inPlayerID == inPlayerID) return false;
  }
  if (!outAvailable || in->IsActive()) return false;

  std::vector<Substitution> before = pendingSubstitutions;

  // Retarget an existing queued sub for this outgoing player.
  bool retargeted = false;
  for (unsigned int i = 0; i < pendingSubstitutions.size(); i++) {
    Substitution &s = pendingSubstitutions.at(i);
    if (s.teamID == teamID && s.outPlayerID == outPlayerID) {
      s.inPlayerID = inPlayerID;
      s.inSlot = team->GetPlayerSlot(inPlayerID);
      retargeted = true;
      break;
    }
  }
  if (!retargeted) {
    Substitution sub;
    sub.teamID = teamID;
    sub.outPlayerID = outPlayerID;
    sub.inPlayerID = inPlayerID;
    sub.outSlot = team->GetPlayerSlot(outPlayerID);
    sub.inSlot = team->GetPlayerSlot(inPlayerID);
    pendingSubstitutions.push_back(sub);
  }

  NormalizePendingSubstitutions();

  int pendingForTeam = 0;
  for (unsigned int i = 0; i < pendingSubstitutions.size(); i++) {
    if (pendingSubstitutions.at(i).teamID == teamID) pendingForTeam++;
  }
  if (team->GetSubstitutionCount() + pendingForTeam > maxSubstitutions) {
    pendingSubstitutions = before;
    return false;
  }
  return true;
}

void Match::NormalizePendingSubstitutions() {
  bool changed = true;
  while (changed) {
    changed = false;

    for (unsigned int i = 0; i < pendingSubstitutions.size(); i++) {
      if (pendingSubstitutions.at(i).outPlayerID == pendingSubstitutions.at(i).inPlayerID) {
        pendingSubstitutions.erase(pendingSubstitutions.begin() + i);
        changed = true;
        break;
      }
    }
    if (changed) continue;

    for (unsigned int i = 0; i < pendingSubstitutions.size() && !changed; i++) {
      for (unsigned int j = 0; j < pendingSubstitutions.size(); j++) {
        if (i == j) continue;
        if (pendingSubstitutions.at(i).inPlayerID == pendingSubstitutions.at(j).outPlayerID) {
          pendingSubstitutions.at(i).inPlayerID = pendingSubstitutions.at(j).inPlayerID;
          pendingSubstitutions.at(i).inSlot = pendingSubstitutions.at(j).inSlot;
          pendingSubstitutions.erase(pendingSubstitutions.begin() + j);
          changed = true;
          break;
        }
      }
    }
    if (changed) continue;

    for (unsigned int i = 0; i < pendingSubstitutions.size() && !changed; i++) {
      for (unsigned int j = i + 1; j < pendingSubstitutions.size(); j++) {
        if (pendingSubstitutions.at(i).teamID != pendingSubstitutions.at(j).teamID) continue;
        if (pendingSubstitutions.at(i).outPlayerID == pendingSubstitutions.at(j).outPlayerID ||
            pendingSubstitutions.at(i).inPlayerID == pendingSubstitutions.at(j).inPlayerID) {
          pendingSubstitutions.erase(pendingSubstitutions.begin() + j);
          changed = true;
          break;
        }
      }
    }
  }
}

bool Match::CancelSubstitution(int teamID, int outSlot) {
  for (std::vector<Substitution>::iterator it = pendingSubstitutions.begin(); it != pendingSubstitutions.end(); ++it) {
    if (it->teamID == teamID && it->outSlot == outSlot) {
      pendingSubstitutions.erase(it);
      return true;
    }
  }
  return false;
}

int Match::ApplyPendingSubstitutions() {
  if (pendingSubstitutions.empty()) return 0;

  // Team::Substitute creates/destroys a humanoid and GUI captions вЂ” structural
  // scene changes that must not run while the graphics thread is traversing the
  // scene. getPhaseMutex is the same lock GameTask uses to create/destroy the
  // match for exactly this reason.
  GetGraphicsSystem()->getPhaseMutex.lock();

  int applied = 0;
  std::vector<Substitution> remaining;
  std::vector<std::string> messages;
  for (unsigned int i = 0; i < pendingSubstitutions.size(); i++) {
    const Substitution &sub = pendingSubstitutions.at(i);
    Team *team = teams[sub.teamID];
    Player *out = team ? team->GetPlayer(sub.outPlayerID) : 0;
    if (!out || !out->IsActive()) continue; // dropped: can never be applied
    // Don't pull the ball retainer off the pitch mid-action; try next restart.
    if (out == ballRetainer) { remaining.push_back(sub); continue; }

    if (team->Substitute(sub.outPlayerID, sub.inPlayerID)) {
      Player *inPlayer = team->GetPlayer(sub.inPlayerID);
      messages.push_back(out->GetPlayerData()->GetLastName() + " off, " +
                         (inPlayer ? inPlayer->GetPlayerData()->GetLastName() : std::string("?")) + " on");

      SubstitutionNotice notice;
      notice.teamID = sub.teamID;
      notice.outPlayerID = sub.outPlayerID;
      notice.inPlayerID = sub.inPlayerID;
      notice.outSlot = sub.outSlot;
      notice.inSlot = sub.inSlot;
      notice.time_ms = actualTime_ms;
      substitutionNotices.push_back(notice);
      substitutionNoticeCounter++;

      SubRecord srec;
      srec.teamId = sub.teamID;
      srec.outDbId = out->GetPlayerData() ? out->GetPlayerData()->GetDatabaseID() : -1;
      srec.inDbId = (inPlayer && inPlayer->GetPlayerData()) ? inPlayer->GetPlayerData()->GetDatabaseID() : -1;
      srec.minute = std::clamp((int)(matchTime_ms / 60000) + 1, 1, 120);
      subRecords.push_back(srec);

      applied++;
    } else {
      remaining.push_back(sub);
    }
  }
  pendingSubstitutions.swap(remaining);

  if (!messages.empty()) ShowSubstitutionNotices(messages);

  GetGraphicsSystem()->getPhaseMutex.unlock();
  return applied;
}

const MentalImage *Match::GetMentalImage(int history_ms) {
  int index = int(round((float)history_ms / 10.0));
  if (index >= (signed int)mentalImages.size()) index = mentalImages.size() - 1;
  if (index < 0) index = 0;

  mentalImages.at(index)->SetTimeStampNeg_ms(index * 10.0f);

  return mentalImages.at(index);
}

void Match::UpdateLatestMentalImageBallPredictions() {
  if (mentalImages.size() > 0) mentalImages.at(0)->UpdateBallPredictions();
}

void Match::ResetSituation(const Vector3 &focusPos) {
  camPos.clear();
  SetBallRetainer(0);
  keeperStates[0] = e_KeeperState_None;
  keeperStates[1] = e_KeeperState_None;
  keeperHandsStart_ms[0] = 0;
  keeperHandsStart_ms[1] = 0;
  keeperDropStart_ms[0] = 0;
  keeperDropStart_ms[1] = 0;
  keeperCleanFootStart_ms[0] = 0;
  keeperCleanFootStart_ms[1] = 0;
  penaltyDefense[0] = PenaltyDefense();
  penaltyDefense[1] = PenaltyDefense();
  SetGoalScored(false);
  for (unsigned int i = 0; i < mentalImages.size(); i++) {
    delete mentalImages[i];
  }
  mentalImages.clear();
  goalScored = false;
  ballIsInGoal = false;
  for (unsigned int i = 0; i < e_TouchType_SIZE; i++) {
    lastTouchTeamIDs[i] = -1;
  }
  lastTouchTeamID = -1;
  lastGoalScorer = 0;
  bestPossessionTeamID = -1;
  lastIntentionalTouchPlayer = nullptr;
  lastIntentionalTouchTeamID = -1;
  lastIntentionalTouchActualTime_ms = 0;
  prevIntentionalTouchPlayer = nullptr;
  prevIntentionalTouchTeamID = -1;
  prevIntentionalTouchActualTime_ms = 0;
  lastRestartSetPiece = e_SetPiece_None;
  touchesSinceRestart = 0;

  mentalImages.clear();
  possessionSideHistory->Clear();

  lastBodyBallCollisionTime_ms = 0;

  ball->ResetSituation(focusPos);
  teams[0]->ResetSituation(focusPos);
  teams[1]->ResetSituation(focusPos);
  ResetGoalNets();
  ResetKeeperV2Controllers();

  // reset temporalsmoother vars
  // todo: not sure if we may access buf_ vars here
/*
  buf_cameraOrientation.Clear();
  buf_cameraNodeOrientation.Clear();
  buf_cameraNodePosition.Clear();
  buf_cameraFOV.Clear();
*/
}

void Match::SetMatchPhase(e_MatchPhase newMatchPhase) {
  matchPhase = newMatchPhase;
  if (matchPhase == e_MatchPhase_1stHalf)           matchTime_ms = 0;
  else if (matchPhase == e_MatchPhase_2ndHalf)      matchTime_ms = 2700000;
  else if (matchPhase == e_MatchPhase_1stExtraTime) matchTime_ms = 5400000;
  else if (matchPhase == e_MatchPhase_2ndExtraTime) matchTime_ms = 6300000;
  else if (matchPhase == e_MatchPhase_Penalties)    matchTime_ms = extraTimePlayed ? 7200000 : 5400000;

  if (matchPhase == e_MatchPhase_2ndHalf) {
    teams[0]->RelaxFatigue(0.05f);
    teams[1]->RelaxFatigue(0.05f);
    ResetKeeperV2Controllers();
  }
}

signed int Match::GetBestPossessionTeamID() {
  return bestPossessionTeamID;
}

void Match::GameOver() {
  gameOver = true;
}

// ── Penalty shootout (series) ────────────────────────────────────────────────────────────────────

namespace {
// The designated penalty taker's suitability (TeamRoleSuitability for e_TeamRole_PenaltyTaker):
// used to sort each team's kick queue, keeper included.
float ShootoutPenaltySkill(Player *player) {
  return player->GetStat("technical_shot") * 0.6f + player->GetStat("mental_calmness") * 0.4f;
}
} // namespace

void Match::BuildShootoutOrder(int teamID) {
  if (teamID < 0 || teamID > 1) return;
  shootoutOrder[teamID].clear();
  teams[teamID]->GetActivePlayers(shootoutOrder[teamID]);
  std::sort(shootoutOrder[teamID].begin(), shootoutOrder[teamID].end(),
            [](Player *a, Player *b) {
              return ShootoutPenaltySkill(a) > ShootoutPenaltySkill(b);
            });
}

void Match::PrepareShootoutOrder(int teamID) {
  if (teamID < 0 || teamID > 1 || shootoutActive) return;
  // Build a preview for the UI, but do not mark it prepared: only
  // SetShootoutOrder does that, so a cancelled screen cannot feed a stale
  // squad into an automatic StartShootout at 120'.
  if (!shootoutOrderPrepared[teamID]) {
    BuildShootoutOrder(teamID);
  }
}

bool Match::SetShootoutOrder(int teamID, const std::vector<int> &playerIDs) {
  if (teamID < 0 || teamID > 1 || shootoutActive) return false;
  if (playerIDs.empty()) return false;
  PrepareShootoutOrder(teamID);
  std::vector<Player*> &order = shootoutOrder[teamID];
  if (playerIDs.size() > order.size()) return false;
  std::vector<Player*> picked;
  for (unsigned int i = 0; i < playerIDs.size(); i++) {
    Player *found = 0;
    for (unsigned int j = 0; j < order.size(); j++) {
      if (order[j]->GetID() == playerIDs[i]) {
        found = order[j];
        break;
      }
    }
    if (!found) return false;
    for (unsigned int j = 0; j < picked.size(); j++) {
      if (picked[j] == found) return false;
    }
    picked.push_back(found);
  }
  std::vector<Player*> next = picked;
  for (unsigned int i = 0; i < order.size(); i++) {
    bool already = false;
    for (unsigned int j = 0; j < picked.size(); j++) {
      if (picked[j] == order[i]) {
        already = true;
        break;
      }
    }
    if (!already) next.push_back(order[i]);
  }
  order.swap(next);
  shootoutOrderPrepared[teamID] = true;
  return true;
}

const std::vector<Player*>& Match::GetShootoutOrder(int teamID) const {
  static const std::vector<Player*> empty;
  if (teamID < 0 || teamID > 1) return empty;
  return shootoutOrder[teamID];
}

float Match::GetShootoutPenaltySkill(Player *player) const {
  return ShootoutPenaltySkill(player);
}

void Match::StartShootout(bool allowFromStoppedPlay) {
  if (shootoutActive) return;
  if (IsInSetPiece()) return;
  if (!allowFromStoppedPlay && (!IsInPlay() || IsGoalScored())) return;
  shootoutOrderPending = false;
  debugRemoveOpponents = false;

  shootoutActive = true;
  shootoutPhase = e_ShootoutPhase_KickSetup;
  shootoutPhaseStart_ms = actualTime_ms;
  shootoutOutcomeHold_ms = 0;
  shootoutScore[0] = 0;
  shootoutScore[1] = 0;
  shootoutKickCount[0] = 0;
  shootoutKickCount[1] = 0;
  shootoutNext[0] = 0;
  shootoutNext[1] = 0;
  shootoutKickResults[0].clear();
  shootoutKickResults[1].clear();
  shootoutLastOutcome = e_ShootoutOutcome_None;
  shootoutLastOutcomeKickerID = -1;
  shootoutOutcomeCounter = 0;
  shootoutLastDecisive = false;
  shootoutWinner = -1;
  shootoutKeeperTouched = false;
  shootoutStrikeTime_ms = 0;
  shootoutEmotionPlayer = 0;

  // Freeze the match clock/score: the phase display reads PENALTIES, the series keeps its own score.
  SetMatchPhase(e_MatchPhase_Penalties);
  StopPlay();
  referee->ResetBufferForShootout();

  // One goal for the whole series; the attacking side faces it (-attackSide * pitchHalfW).
  shootoutAttackSide = random(0.0f, 1.0f) < 0.5f ? 1 : -1;

  // Queue: every active player (keeper included), best penalty takers first.
  // A host/P1 order prepared before the series wins; otherwise build the default.
  for (int t = 0; t < 2; t++) {
    if (!shootoutOrderPrepared[t]) {
      BuildShootoutOrder(t);
    } else {
      // A dismissal between preparing and starting must not leave an inactive
      // player in the queue.
      std::vector<Player*> active;
      for (unsigned int i = 0; i < shootoutOrder[t].size(); i++) {
        if (shootoutOrder[t][i] && shootoutOrder[t][i]->IsActive()) {
          active.push_back(shootoutOrder[t][i]);
        }
      }
      shootoutOrder[t].swap(active);
      if (shootoutOrder[t].empty()) BuildShootoutOrder(t);
    }
    shootoutOrderPrepared[t] = false;
  }

  // Coin toss for the first kicker. Fade to black first: the first setup teleports the whole field.
  shootoutTakerTeam = random(0.0f, 1.0f) < 0.5f ? 0 : 1;
  shootoutPhase = e_ShootoutPhase_Transition;
  shootoutPhaseStart_ms = actualTime_ms;
  ResetGoalNets();
}

void Match::SetupShootoutKick() {
  if (!shootoutActive) return;
  shootoutPhase = e_ShootoutPhase_KickSetup;
  shootoutPhaseStart_ms = actualTime_ms;
  shootoutLastOutcome = e_ShootoutOutcome_None;
  shootoutEmotionPlayer = 0;
  shootoutKeeperTouched = false;
  shootoutStrikeTime_ms = 0;

  // Effective sides for this kick: the taker attacks the series goal, the defender owns it.
  shootoutTeamSide[shootoutTakerTeam] = shootoutAttackSide;
  shootoutTeamSide[abs(shootoutTakerTeam - 1)] = -shootoutAttackSide;

  if (!shootoutOrder[shootoutTakerTeam].empty()) {
    const int n = (int)shootoutOrder[shootoutTakerTeam].size();
    shootoutTaker = shootoutOrder[shootoutTakerTeam][shootoutNext[shootoutTakerTeam] % n];
  } else {
    shootoutTaker = 0;
  }

  // Our kick: hand the taker to the human so he aims and shoots himself.
  if (shootoutTaker && teams[shootoutTakerTeam]->GetHumanGamerCount() > 0) {
    teams[shootoutTakerTeam]->SelectPlayer(shootoutTaker);
  }

  // The defending human holds an outfield selection for the whole kick: the keeper must stay under
  // AI on a penalty (dive clip + the human's stick side channel live in the AI controller), so the
  // human can never end up driving the keeper along the line.
  const int defendingTeam = abs(shootoutTakerTeam - 1);
  if (teams[defendingTeam]->GetHumanGamerCount() > 0) {
    for (unsigned int i = 0; i < shootoutOrder[defendingTeam].size(); i++) {
      Player *selection = shootoutOrder[defendingTeam][i];
      if (selection != teams[defendingTeam]->GetGoalie()) {
        teams[defendingTeam]->SelectPlayer(selection);
        break;
      }
    }
  }

  // Let the penalty camera re-engage for this kick (the series holds one fixed view throughout).
  if (setPiecePresentation) setPiecePresentation->ResetCameraForShootout();

  // Drop what the previous kick left behind (ball in the net, ball in the keeper's hands).
  SetBallRetainer(0);
  SetGoalScored(false);
  ballIsInGoal = false;
  ResetGoalNets();
  ResetKeeperV2Controllers();

  referee->SetShootoutForcedTaker(shootoutTaker);
  referee->DebugForceSetPiece(e_SetPiece_Penalty, shootoutTakerTeam,
                              Vector3(-shootoutAttackSide * (pitchHalfW - 11.0f), 0, 0),
                              shootoutKickPrepareDelay_ms, shootoutKickWhistleDelay_ms, true);

  // Park everyone who is not part of this kick right away (the whistle is still pending).
  ParkShootoutPlayers();
}

void Match::ProcessShootout() {
  if (!shootoutActive) return;

  switch (shootoutPhase) {
    case e_ShootoutPhase_KickSetup: {
      const RefereeBuffer &buffer = referee->GetBuffer();
      if (IsInSetPiece() && actualTime_ms >= buffer.startTime) {
        shootoutPhase = e_ShootoutPhase_KickAim;
        shootoutPhaseStart_ms = actualTime_ms;
      } else if (actualTime_ms - shootoutPhaseStart_ms > 5000) {
        // Safety net: the buffer never reached its whistle (should not happen) — rebuild the kick
        // instead of hanging the series.
        SetupShootoutKick();
      }
      break;
    }

    case e_ShootoutPhase_KickAim: {
      // The strike is the taker's touch: the referee stops the set piece at that moment and the ball
      // is already launched. The ball-speed fallback covers a touch the referee misses.
      if (!IsInSetPiece() || ball->GetMovement().GetLength() > 3.0f) {
        shootoutPhase = e_ShootoutPhase_KickOutcome;
        shootoutPhaseStart_ms = actualTime_ms;
        shootoutStrikeTime_ms = actualTime_ms;
        shootoutKeeperTouched = false;
      }
      break;
    }

    case e_ShootoutPhase_KickOutcome: {
      Player *keeper = GetShootoutDefendingKeeper();
      const Vector3 ballPos = ball->Predict(0);
      const bool inGoalMouth = fabs(ballPos.coords[1]) < goalHalfWidth && ballPos.coords[2] < goalHeight;
      if (inGoalMouth && ballPos.coords[0] * shootoutAttackSide < -(pitchHalfW + lineHalfW + 0.11f)) {
        ResolveShootoutOutcome(e_ShootoutOutcome_Goal);
        break;
      }
      if (keeper && GetBallRetainer() == keeper) {
        ResolveShootoutOutcome(e_ShootoutOutcome_Save);
        break;
      }
      if (keeper && GetLastTouchPlayer() == keeper) shootoutKeeperTouched = true;
      const bool outOfBounds = fabs(ballPos.coords[0]) > pitchHalfW + 1.0f ||
                               fabs(ballPos.coords[1]) > pitchHalfH + 1.0f;
      const bool ballDead = ball->GetMovement().GetLength() < 0.6f &&
                            actualTime_ms - shootoutStrikeTime_ms > 800;
      // A parried shot is already stopped: don't wait the full timeout for the loose ball.
      const unsigned long outcomeTimeout_ms =
          shootoutKeeperTouched ? 2000 : (unsigned long)shootoutStrikeTimeout_ms;
      const bool timedOut = actualTime_ms - shootoutStrikeTime_ms >= outcomeTimeout_ms;
      if (outOfBounds || ballDead || timedOut) {
        ResolveShootoutOutcome(shootoutKeeperTouched ? e_ShootoutOutcome_Save : e_ShootoutOutcome_Miss);
      }
      break;
    }

    case e_ShootoutPhase_OutcomeHold: {
      if (actualTime_ms - shootoutPhaseStart_ms >= shootoutOutcomeHold_ms) {
        // Fade to black first; SetupShootoutKick runs once the screen is fully black.
        shootoutTakerTeam = abs(shootoutTakerTeam - 1);
        shootoutPhase = e_ShootoutPhase_Transition;
        shootoutPhaseStart_ms = actualTime_ms;
      }
      break;
    }

    case e_ShootoutPhase_Transition: {
      if (actualTime_ms - shootoutPhaseStart_ms >= (unsigned long)shootoutTransitionDelay_ms) {
        SetupShootoutKick();
      }
      break;
    }

    case e_ShootoutPhase_DecisiveCelebration: {
      if (actualTime_ms - shootoutPhaseStart_ms >= (unsigned long)shootoutDecisiveCelebration_ms) {
        shootoutPhase = e_ShootoutPhase_Finished;
        shootoutPhaseStart_ms = actualTime_ms;
        SetGoalScored(false);
        ballIsInGoal = false;
        // Frame the pitch for the end-of-match menu: the scorer cam freezes wherever it is (often
        // inside the stand wall), so hand the presentation a clean broadcast-like pose instead.
        SetFixedPresentationCamera(Vector3(0.0f, -74.0f, 30.0f), 0.42f * pi, 30.0f);
        // The series decides the match: the original game-over path pauses the presentation; the
        // Godot slice shows its end-of-match menu over the paused frame.
        GameOver();
      }
      break;
    }

    default:
      break;
  }

  ParkShootoutPlayers();
}

void Match::ResolveShootoutOutcome(e_ShootoutOutcome outcome) {
  if (!shootoutActive || shootoutPhase != e_ShootoutPhase_KickOutcome) return;

  shootoutLastOutcome = outcome;
  shootoutLastOutcomeKickerID = shootoutTaker ? shootoutTaker->GetID() : -1;
  shootoutOutcomeCounter++;

  const bool scored = (outcome == e_ShootoutOutcome_Goal);
  if (scored) shootoutScore[shootoutTakerTeam]++;
  shootoutKickResults[shootoutTakerTeam].push_back(scored ? 1 : 2);
  shootoutKickCount[shootoutTakerTeam]++;
  shootoutNext[shootoutTakerTeam]++;

  shootoutWinner = EvaluateShootoutWinner();
  shootoutLastDecisive = (shootoutWinner >= 0);

  StopPlay();

  if (shootoutLastDecisive) {
    shootoutPhase = e_ShootoutPhase_DecisiveCelebration;
    shootoutPhaseStart_ms = actualTime_ms;
    if (scored) {
      // A natural goal: keep it so the original scorer cam + eliza celebration run unchanged.
      goalScored = true;
      ballIsInGoal = true;
      lastGoalTeamID = shootoutTakerTeam;
      lastGoalScorer = shootoutTaker;
    } else {
      // No goal on the pitch, but the winning side celebrates: reuse the original celebration
      // machinery by flagging the win as the goal moment. eliza then plays happy for the winner and
      // sad for the loser; the scorer cam focuses the winning keeper.
      goalScored = true;
      ballIsInGoal = false;
      lastGoalTeamID = shootoutWinner;
      lastGoalScorer = teams[shootoutWinner]->GetGoalie();
      if (shootoutTaker) {
        // The losing kicker stands and plays the sadness on the spot (a human still holding the
        // aim stick must not run around while his team has just lost).
        shootoutEmotionPlayer = shootoutTaker;
        TriggerPlayerEmotion(shootoutTaker, shootoutEmotionSad, shootoutEmotionMadeGoalNormal);
      }
    }
    for (int t = 0; t < 2; ++t) {
      if (teamKeepers[t]) teamKeepers[t]->DisableIkTelemetry();
    }
  } else {
    shootoutPhase = e_ShootoutPhase_OutcomeHold;
    shootoutPhaseStart_ms = actualTime_ms;
    shootoutOutcomeHold_ms = scored ? shootoutOutcomeHoldGoal_ms : shootoutOutcomeHoldMiss_ms;
    // Ordinary goals do not celebrate in a series.
    goalScored = false;
    ballIsInGoal = false;
    if (!scored && shootoutTaker) {
      shootoutEmotionPlayer = shootoutTaker;
      TriggerPlayerEmotion(shootoutTaker, shootoutEmotionSad, shootoutEmotionMadeGoalNormal);
    }
  }
}

int Match::EvaluateShootoutWinner() const {
  const int rem0 = std::max(0, shootoutRegulationKicks - shootoutKickCount[0]);
  const int rem1 = std::max(0, shootoutRegulationKicks - shootoutKickCount[1]);
  const bool regulationDone = shootoutKickCount[0] >= shootoutRegulationKicks &&
                              shootoutKickCount[1] >= shootoutRegulationKicks;
  if (!regulationDone) {
    // Early stop: the chasing side cannot reach the current score even with all its kicks left.
    if (shootoutScore[0] > shootoutScore[1] + rem1) return 0;
    if (shootoutScore[1] > shootoutScore[0] + rem0) return 1;
    return -1;
  }
  // Sudden death: after a completed pair, the first different score decides.
  if (shootoutKickCount[0] == shootoutKickCount[1] && shootoutScore[0] != shootoutScore[1]) {
    return shootoutScore[0] > shootoutScore[1] ? 0 : 1;
  }
  return -1;
}

void Match::ParkShootoutPlayers() {
  if (!shootoutActive) return;
  if (shootoutPhase == e_ShootoutPhase_DecisiveCelebration ||
      shootoutPhase == e_ShootoutPhase_Finished ||
      shootoutPhase == e_ShootoutPhase_Transition) return;

  Player *keeper = GetShootoutDefendingKeeper();
  for (int t = 0; t < 2; t++) {
    std::vector<Player*> players;
    teams[t]->GetActivePlayers(players);
    const int n = (int)players.size();
    for (int i = 0; i < n; i++) {
      Player *p = players[i];
      if (p == shootoutTaker || p == keeper) continue;
      // Centre line, spread across the pitch; the two teams are offset so bodies do not stack.
      const float y = ((float)i - (float)(n - 1) * 0.5f) * 3.2f;
      const float x = (t == 0) ? -1.2f : 1.2f;
      p->ResetPosition(Vector3(x, y, 0.0f), Vector3(0, 0, 0));
    }
  }
}

Player *Match::GetShootoutDefendingKeeper() const {
  if (!shootoutActive) return 0;
  return teams[abs(shootoutTakerTeam - 1)]->GetGoalie();
}

bool Match::IsShootoutParticipant(Player *player) const {
  if (!shootoutActive || !player) return false;
  if (shootoutPhase != e_ShootoutPhase_KickSetup &&
      shootoutPhase != e_ShootoutPhase_KickAim &&
      shootoutPhase != e_ShootoutPhase_KickOutcome) {
    return false;
  }
  // There are no rebounds in a series: once the ball is struck the kicker is done and must not
  // chase the loose ball (a parried save would otherwise look like him running off to celebrate).
  if (player == shootoutTaker) return shootoutPhase != e_ShootoutPhase_KickOutcome;
  return player == GetShootoutDefendingKeeper();
}

int Match::GetShootoutKickResult(int teamID, int index) const {
  if (teamID < 0 || teamID >= 2 || index < 0) return 0;
  const std::vector<int> &results = shootoutKickResults[teamID];
  if (index >= (int)results.size()) return 0;
  return results[index];
}

void Match::TriggerPlayerEmotion(Player *player, int emotionType, int madeGoal) {
  if (!player) return;
  player->TriggerEmotion(emotionType, madeGoal);
}

void Match::GetCameraParams(float &zoom, float &height, float &fov, float &angleFactor) {
  zoom = cameraUserZoom;
  height = cameraUserHeight;
  fov = cameraUserFOV;
  angleFactor = cameraUserAngleFactor;
}

void Match::SetCameraParams(float zoom, float height, float fov, float angleFactor) {
  cameraUserZoom = zoom;
  cameraUserHeight = height;
  cameraUserFOV = fov;
  cameraUserAngleFactor = angleFactor;
}

void Match::SetFixedPresentationCamera(const Vector3 &position, float pitch, float fov) {
  SetAutoUpdateIngameCamera(false);
  cameraNodePosition = position;
  cameraNodeOrientation = QUATERNION_IDENTITY;
  cameraOrientation.SetAngleAxis(pitch, Vector3(1, 0, 0));
  cameraFOV = fov;
  cameraNearCap = 1.0f;
  cameraFarCap = 300.0f;
}

void Match::UpdateIngameCamera() {
  // camera

  if (!IsGoalScored()) extendedReplayFired = false;

  float fov;
  float zoom;
  float height;

  fov = 0.5f + cameraUserFOV * 0.5f;
  zoom = cameraUserZoom;
  height = cameraUserHeight * 1.5f;

  float playerBias = 0.6f;//0.7f;
  Vector3 ballPos = ball->Predict(0) * (1.0f - playerBias) + GetDesignatedPossessionPlayer()->GetPosition() * playerBias;
  // look in possession player's direction
  ballPos += GetDesignatedPossessionPlayer()->GetDirectionVec() * 1.0f;
  // look in possession team's attacking direction
  ballPos += Vector3(((teams[0]->GetFadingTeamPossessionAmount() - 1.0f) * -teams[0]->GetSide() + (teams[1]->GetFadingTeamPossessionAmount() - 1.0f) * -teams[1]->GetSide()) * 4.0f, 0, 0);

  ballPos.coords[2] *= 0.1f;

  float maxW = pitchHalfW * 0.84f * (1.0 / (zoom + 0.01f));// * (height * 0.75f + 0.25f);
  float maxH = pitchHalfH * 0.60f * (1.0 / (zoom + 0.01f)) * (height * 0.75f + 0.25f); // 0.52f
  if (fabs(ballPos.coords[0]) > maxW) ballPos.coords[0] = maxW * signSide(ballPos.coords[0]);
  if (fabs(ballPos.coords[1]) > maxH) ballPos.coords[1] = maxH * signSide(ballPos.coords[1]);

  Vector3 shudder = Vector3(random(-0.1f, 0.1f), random(-0.1f, 0.1f), 0) * (ball->GetMovement().GetLength() * 0.8f + 6.0f);
  shudder *= 0.2f;
  camPos.push_back(ballPos + shudder * ((float)camPos.size() / (float)camPosSize));
  if (camPos.size() > camPosSize) camPos.pop_front();

  Vector3 average;
  std::deque<Vector3>::iterator camIter = camPos.begin();
  float count = 0;
  float indexSize = camPos.size();
  int index = 0;
  while (camIter != camPos.end()) {
    float weight = sin((index / indexSize - 0.3f) * 1.4f * pi) * 0.5f + 0.5f; // healthy mix of latest & middle | wa: sin((x / 100 - 0.3) * 1.4 * pi) * 0.5 + 0.5 | from x = 0 to 100
    weight *= pow(1.0f - index / indexSize, 0.3f); // sharp cutoff @ latest (because cameraperson can't 'foresee' the current moment that fast) | wa: (1.0 - x / 100) ^ 0.3 * (<prev formula>) | from x = 0 to 100
    average += (*camIter) * weight;
    count += weight;
    camIter++;
    index++;
  }

  average /= count;

  radian angleFac = 1.0f - cameraUserAngleFactor * 0.4f; // 0.0 == 90 degrees max, 1.0 == sideline view

  // normal cam

  int camMethod = 1; // 1 == wide, 2 == birds-eye, 3 == tele

  if (!IsGoalScored() || (IsGoalScored() && goalScoredTimer < 1000)) {

    if (camMethod == 1) {

      // wide cam

      zoom = (0.6f + zoom * 1.0f) * (1.0f / fov);
      height = 4.0f + height * 10;

      float distRot = average.coords[1] / 800.0f;

      cameraOrientation.SetAngleAxis(distRot + (0.42f - height * 0.01f) * pi, Vector3(1, 0, 0));
      cameraNodeOrientation.SetAngleAxis((-average.coords[0] / pitchHalfW) * (1.0f - angleFac) * 0.25f * pi * 1.24f, Vector3(0, 0, 1));
      cameraNodePosition = average * Vector3(1.0f * (1.0f - cameraUserAngleFactor * 0.2f) * (1.0f - cameraUserZoom * 0.3f), 0.9f - cameraUserZoom * 0.3f, 0.2f) + Vector3(0, -41.4f - (cameraUserFOV * 3.7f) + pow(height, 1.2f) * 0.46f, 10.0f + height) * zoom;
      cameraFOV = (fov * 28.0f) - (cameraNodePosition.coords[1] / 30.0f);
      cameraNearCap = cameraNodePosition.coords[2];
      cameraFarCap = 200;

    } else if (camMethod == 2) {

      // birds-eye cam

      cameraOrientation = QUATERNION_IDENTITY;
      cameraNodeOrientation = QUATERNION_IDENTITY;
      cameraNodePosition = average * Vector3(1, 1, 0) + Vector3(0, 0, 50 + zoom * 20.0);
      cameraFOV = 28;
      cameraNearCap = 40 + height - 5;
      cameraFarCap = 250;//65 + height * 1.2; doesn't work wtf?

    } else if (camMethod == 3) {

      // tele cam

      zoom = (0.6f + zoom * 1.0f) * (1.0f / fov);

      cameraOrientation.SetAngleAxis(0.3f * pi * height + 0.4f * pi * (1.0 - height), Vector3(1, 0, 0));
      cameraNodeOrientation = QUATERNION_IDENTITY;
      Vector3 offset = Vector3(0, -175.0f, 125.0f) * height + Vector3(0, -230.0f, 65.0f) * (1.0 - height);
      cameraNodePosition = average * Vector3(0.9f, 0.7f, 0.2f) + offset * zoom * 0.4f;
      cameraFOV = 15.0f;
      cameraNearCap = 50 + zoom * 10.0f;
      cameraFarCap = 300;

    }

  } else {

    // scorer cam

    Vector3 targetPos = ball->Predict(0).Get2D();
    if (lastGoalScorer) {
      targetPos = lastGoalScorer->GetPosition();
    }

    radian rot = (float)goalScoredTimer * 0.0005f;
    cameraOrientation.SetAngleAxis(0.45f * pi, Vector3(1, 0, 0));
    cameraNodeOrientation.SetAngleAxis(rot, Vector3(0, 0, 1));
    cameraNodePosition = targetPos + Vector3(0, -1, 0).GetRotated2D(rot) * 15.0f + Vector3(0, 0, 3);
    cameraFOV = 35.0f;

    cameraNearCap = 1;
    cameraFarCap = 220;

    // The penalty shootout never opens the extended replay: its celebrations are short and the
    // series must keep flowing.
    if (!shootoutActive && goalScoredTimer >= 6000 && !extendedReplayFired) {
      extendedReplayFired = true;
      pause = true;
      sig_OnExtendedReplayMoment(this);
    }
  }
}


void Match::UpdateIngameCameraStartEffect() {
  unsigned int zoomTime = 2000;
  unsigned int startTime = 0;
  if (actualTime_ms < zoomTime + startTime) { // nice effect at the start

    Quaternion initialOrientation = QUATERNION_IDENTITY;
    initialOrientation.SetAngleAxis(0.0f * pi, Vector3(1, 0, 0));
    Quaternion zOrientation = QUATERNION_IDENTITY;
    initialOrientation = zOrientation * initialOrientation;

    Vector3 initialPosition = Vector3(0.0f, 0.0f, 60.0);

    int subTime = clamp(actualTime_ms - startTime, 0, zoomTime);
    float bias = subTime / (float)(zoomTime);
    bias *= pi;
    bias = sin(bias - 0.5f * pi) * -0.5f + 0.5f;

    cameraOrientation = cameraOrientation.GetSlerped(bias, QUATERNION_IDENTITY);
    cameraNodeOrientation = cameraNodeOrientation.GetSlerped(bias, initialOrientation);
    cameraNodePosition = cameraNodePosition * (1.0f - bias) + initialPosition * bias;
    cameraFOV = cameraFOV * (1.0f - bias) + 40 * bias;
    cameraNearCap = cameraNearCap * (1.0f - bias) + 2.0f * bias;

  }
}

// THE SPICE

void Match::Get() {
}

void Match::BumpActualTime_ms(unsigned long time) {
  if (IsInPlay() && !IsInSetPiece()) matchTime_ms += time * (1.0f / matchDurationFactor);
  actualTime_ms += time;
}

void Match::ProcessState(EnvState *state) {
  // Players (both teams).
  std::vector<Player*> players;
  for (int t = 0; t < 2; t++) {
    teams[t]->GetAllPlayers(players);
  }
  for (auto &player : players) {
    player->ProcessState(state);
  }

  ball->ProcessState(state);
  state->process(matchTime_ms);
  state->process(actualTime_ms);
  state->process(goalScoredTimer);
  state->process(matchPhase);
  state->process(inPlay);
  state->process(setPieceType);
  state->process(goalScored);
  state->process(ballIsInGoal);
  state->process(lastGoalTeamID);

  // Pointer fields are serialized as player IDs (determinism snapshot only).
  int lastGoalScorerID = lastGoalScorer ? lastGoalScorer->GetID() : -1;
  state->process(lastGoalScorerID);

  for (int &v : lastTouchTeamIDs) state->process(v);
  state->process(lastTouchTeamID);
  state->process(bestPossessionTeamID);

  int designatedPossessionPlayerID = designatedPossessionPlayer ? designatedPossessionPlayer->GetID() : -1;
  state->process(designatedPossessionPlayerID);
  int ballRetainerID = ballRetainer ? ballRetainer->GetID() : -1;
  state->process(ballRetainerID);

  state->process(autoUpdateIngameCamera);

  // Keeper layer state (spec В§8, #31/#32): part of the deterministic simulation.
  for (int t = 0; t < 2; t++) state->process(keeperStates[t]);
  for (int t = 0; t < 2; t++) state->process(keeperHandsStart_ms[t]);
  for (int t = 0; t < 2; t++) state->process(keeperDropStart_ms[t]);
  for (int t = 0; t < 2; t++) state->process(keeperCleanFootStart_ms[t]);

  // Penalty defense (spec В§9, #33): host-sim gameplay state.
  for (int t = 0; t < 2; t++) {
    state->process(penaltyDefense[t].divePending);
    state->process(penaltyDefense[t].diveUntil_ms);
    state->process(penaltyDefense[t].diveTarget);
    state->process(penaltyDefense[t].diveClipTarget);
  }
}

void Match::Process() {

  // Thin LAN client: the host is authoritative, so never simulate locally.
  if (remotePresentation) return;

  const auto processStartTime = std::chrono::steady_clock::now();

  // Simulation time is advanced internally (10 ms per Process call); it is not
  // tied to the real-time clock, which makes headless runs deterministic.

  if (UserEventManager::GetInstance().GetKeyboardState(GPF_KEY_F1)) {
    SetRandomSunParams();
    UserEventManager::GetInstance().SetKeyboardState(GPF_KEY_F1, false);
  }

  // debug: F2 toggles parking the non-human outfield team off the pitch so shots can be tested unobstructed
  if (UserEventManager::GetInstance().GetKeyboardState(GPF_KEY_F2)) {
    debugRemoveOpponents = !debugRemoveOpponents;
    DebugParkOpponents(debugRemoveOpponents);
    Log(e_Notice, "Match", "Match", std::string("debugRemoveOpponents = ") + (debugRemoveOpponents ? "true" : "false"));
    UserEventManager::GetInstance().SetKeyboardState(GPF_KEY_F2, false);
  }

  // debug set-piece activation (spec В§11): P/F/Y force an attacking penalty / free kick / corner
  // for the human's team (human takes), Alt+P/F/Y force one against it (AI opponent takes, the human
  // defends). Only from a clean play state: never during a set piece or the goal celebration
  // (StopPlay is active until the kickoff).
  {
    bool alt = (UserEventManager::GetInstance().GetKeyModifiers() & GPF_KMOD_ALT) != 0;
    bool debugPenalty = UserEventManager::GetInstance().GetKeyboardState(GPF_KEY_P);
    bool debugFreeKick = UserEventManager::GetInstance().GetKeyboardState(GPF_KEY_F);
    bool debugCorner = UserEventManager::GetInstance().GetKeyboardState(GPF_KEY_Y);
    if (debugPenalty) UserEventManager::GetInstance().SetKeyboardState(GPF_KEY_P, false);
    if (debugFreeKick) UserEventManager::GetInstance().SetKeyboardState(GPF_KEY_F, false);
    if (debugCorner) UserEventManager::GetInstance().SetKeyboardState(GPF_KEY_Y, false);

    if ((debugPenalty || debugFreeKick || debugCorner) && IsInPlay() && !IsInSetPiece()) {
      // The pressing peer's own team, not just "some team with a human": in a network
      // match both teams are human, so IsHumanControlled alone would always pick team 0.
      int humanTeamID = -1;
      for (int t = 0; t < 2 && humanTeamID == -1; t++) {
        std::vector<Player*> players;
        teams[t]->GetActivePlayers(players);
        for (unsigned int i = 0; i < players.size(); i++) {
          if (teams[t]->GetControllingPeerId(players.at(i)->GetID()) == GetLocalPeerId()) { humanTeamID = t; break; }
        }
      }
      if (humanTeamID != -1) {
        // attacking variants give the set piece to the human's team: the normal flow picks a taker
        // and Team::UpdateSwitch hands control to it. Alt gives it to the opponent AI instead.
        int takerTeamID = alt ? abs(humanTeamID - 1) : humanTeamID;
        Team *takerTeam = teams[takerTeamID];
        if (debugPenalty) {
          // penalty spot: 11 m from the goal the taker team attacks
          referee->DebugForceSetPiece(e_SetPiece_Penalty, takerTeamID,
                                      Vector3(-takerTeam->GetSide() * (pitchHalfW - 11.0f), 0, 0));
        } else if (debugFreeKick) {
          // at the ball's current spot (x/y), so the wall/lane can be tested from any position
          Vector3 ballPos = ball->Predict(0).Get2D();
          referee->DebugForceSetPiece(e_SetPiece_FreeKick, takerTeamID, ballPos);
        } else {
          // corner flag of the goal the taker team attacks
          referee->DebugForceSetPiece(e_SetPiece_Corner, takerTeamID,
                                      Vector3(-takerTeam->GetSide() * pitchHalfW, pitchHalfH, 0));
        }
      }
    }
  }

  if (gameOver) {
    // todonow: just once ^
    sig_OnGameOver(this);
  }

  if (!pause) {

    if (IsInPlay()) {
      CheckBallCollisions(); // todo: should not read geoms during process
    }


    // HIJ IS EEN HONDELUUUL

    // Release the taker-menu input latch once the closing button is up (#30), before any controller
    // reads input this tick.
    UpdateSetPieceTakerMenuRelease();

    // Set-piece taker change requested from the local menu (#30): apply it before the referee and
    // the presentation refresh so both read the new taker this tick.
    if (pendingSetPieceTaker) {
      SetSetPieceTaker(pendingSetPieceTaker);
      pendingSetPieceTaker = 0;
    }

    // Penalty defense (#33): remember whether a penalty is live so the dive can be committed on
    // the touch transition detected by the referee below.
    const e_SetPiece penaltyBefore = (setPieceType == e_SetPiece_Penalty) ? e_SetPiece_Penalty : e_SetPiece_None;
    const int penaltyTakerTeam = (setPieceType == e_SetPiece_Penalty) ? referee->GetBuffer().teamID : -1;

    referee->Process();

    // refresh set-piece presentation identity from RefereeBuffer (spec В§2); the local taker's
    // controller then advances the reticle in its own Process
    setPiecePresentation->Process();


    // ball

    previousBallPos = ball->Predict(0);
    ball->Process();

    // Penalty defense (#33): drift the defending keeper along the line while the kick is live,
    // then latch the dive the moment the taker's touch ends the set piece (fresh ball predictions).
    // Penalty defense (#33): legacy override runs only when C++ KeeperV2 is inactive.
    if (!IsCppKeeperV2Active()) {
      UpdatePenaltyDefense();
      if (penaltyBefore == e_SetPiece_Penalty && setPieceType == e_SetPiece_None && penaltyTakerTeam >= 0) {
        CommitPenaltyDive(penaltyTakerTeam);
      }
    }


    // create mental images for the AI to use

    MentalImage *mentalImage = new MentalImage(this);
    mentalImage->TakeSnapshot();
    mentalImages.insert(mentalImages.begin(), mentalImage);
    if (mentalImages.size() > 60) {
      MentalImage *mentalImageToDelete = mentalImages.back();
      mentalImages.pop_back();
      delete mentalImageToDelete;
    }


    // obvious

    teams[0]->UpdateSwitch();
    teams[1]->UpdateSwitch();
    SyncKeeperV2OwnershipForTick();
    teams[0]->Process();
    teams[1]->Process();
    ProcessKeeperV2Controllers((int)penaltyBefore, penaltyTakerTeam);
    officials->Process();

    // Penalty dive (#33): legacy drive/save runs only when C++ KeeperV2 is inactive.
    if (!IsCppKeeperV2Active()) {
      DrivePenaltyDive();
      TryPenaltyDiveSave();
    }

    // debug (F2): keep the parked team off the pitch while the toggle is on
    if (debugRemoveOpponents && !shootoutActive) DebugParkOpponents(true);

    teams[0]->UpdatePossessionStats();
    teams[1]->UpdatePossessionStats();
    CalculateBestPossessionTeamID();

    if (IsInSetPiece() && GetRefereeBuffer().taker) {
      // On a set piece the taker is the designated player of the taking team (spec В§3, #29); the
      // proximity block below is skipped, otherwise it can keep control off the taker and the AI
      // ends up taking the kick (and, on a penalty, ignoring the human's aim).
      Player *taker = GetRefereeBuffer().taker;
      designatedPossessionPlayer = taker;
      teams[taker->GetTeamID()]->SetDesignatedTeamPossessionPlayer(taker);
    } else if (GetBallRetainer() == 0) {
      signed int bestTeamID = GetBestPossessionTeamID();
      if (bestTeamID != -1) {
        Player *candidate = teams[GetBestPossessionTeamID()]->GetDesignatedTeamPossessionPlayer();
        Player *currentDesignated = GetDesignatedPossessionPlayer();
        if (candidate != currentDesignated) {
          bool allowSwitch = true;
          if (currentDesignated && currentDesignated->IsMidSprintDribble()) {
            // Sprint dribble pushes the ball ~1.2-1.6m ahead (sprintDribblePowerScale=1.32),
            // spiking the dribbler's timeNeededToGetToBall_ms mid-stride. Keep ownership on
            // the dribbler until an opponent genuinely contests the ball or takes possession.
            if (candidate->GetTeamID() == currentDesignated->GetTeamID()) {
              allowSwitch = candidate->HasPossession();
            } else {
              const Vector3 ballPos2D = ball->Predict(0).Get2D();
              const float candDist = (ballPos2D - candidate->GetPosition()).GetLength();
              const float desigDist = (ballPos2D - currentDesignated->GetPosition()).GetLength();
              allowSwitch = candidate->HasPossession() ||
                            (candidate->GetTimeNeededToGetToBall_ms() < 200 &&
                             candDist < desigDist + 0.10f && candDist < 1.35f);
            }
          }
          if (allowSwitch) {
            unsigned int designatedTime = currentDesignated->GetTimeNeededToGetToBall_ms();
            unsigned int candidateTime = candidate->GetTimeNeededToGetToBall_ms();
            float timeRating = (float)(candidateTime + 10) / (float)(designatedTime + 10);
            if (timeRating < 0.85f) designatedPossessionPlayer = candidate;
          }
        }
      } else {
        // just stick with current team
        designatedPossessionPlayer = teams[GetDesignatedPossessionPlayer()->GetTeamID()]->GetDesignatedTeamPossessionPlayer();
      }
    } else {
      designatedPossessionPlayer = GetBallRetainer();
    }

    // Keeper layer (spec В§8, #31): advance the per-team keeper state from this tick's possession.
    UpdateKeeperState();

    //if (GetDebugMode() == e_DebugMode_Tactical)
    //GetLargeDebugCircle()->SetPosition(designatedPossessionPlayer->GetPosition());

    CheckHumanoidCollisions(); // todo: should not read geoms during process


    // crowd excitement

    if (GetBestPossessionTeamID() != -1) {
      float cur_excitement;
      if (!IsGoalScored()) {
        if (IsInPlay()) {
          float distance = (Vector3(pitchHalfW * -teams[GetBestPossessionTeamID()]->GetSide(), 0, 0) - GetPlayer(teams[GetBestPossessionTeamID()]->GetBestPossessionPlayerID())->GetPosition()).GetLength();
          distance = clamp(distance / 80.0f, 0.3f, 0.7f);
          cur_excitement = 1.0f - distance;
          cur_excitement = pow(cur_excitement, 1.2f);
        } else {
          cur_excitement = 0.2f;
        }
      } else {
        cur_excitement = 1.0f;
      }
      if (cur_excitement > excitement) {
        // fast rise
        excitement = clamp(excitement * 0.98f + cur_excitement * 0.02f, 0.0f, 1.0f);
      } else {
        // slow decay
        excitement = clamp(excitement * 0.998f + cur_excitement * 0.002f, 0.0f, 1.0f);
      }
      crowd01->SetGain((excitement) * 0.5f * GetConfiguration()->GetReal("audio_volume", 0.5f));
      crowd02->SetGain(clamp((excitement - 0.3f) * 1.43f, 0.0f, 1.0f) * 0.5f * GetConfiguration()->GetReal("audio_volume", 0.5f));
    }


    // time

    // The shootout freezes the match clock (the series has no clock of its own).
    if (IsInPlay() && !IsInSetPiece() && !shootoutActive) matchTime_ms += 10 * (1.0f / matchDurationFactor);
    actualTime_ms += 10;
    if (IsGoalScored()) goalScoredTimer += 10; else goalScoredTimer = 0;

    if (IsInPlay() && !IsInSetPiece()) GetMatchData()->AddPossessionTime_10ms(designatedPossessionPlayer->GetTeamID());


    // check for goals

    bool t1goal = CheckForGoal(teams[0]->GetSide());
    bool t2goal = CheckForGoal(teams[1]->GetSide());
    if (t1goal) ballIsInGoal = true;
    if (t2goal) ballIsInGoal = true;
    if (IsInPlay()) {
      if (t1goal) {
        // Shootout goals never touch the match score; the series keeps its own.
        if (!shootoutActive) {
          matchData->SetGoalCount(teams[1]->GetID(), matchData->GetGoalCount(1) + 1);
        }
        goalScored = true;
        lastGoalTeamID = teams[1]->GetID();
        teams[1]->GetController()->UpdateTactics();
      }
      if (t2goal) {
        if (!shootoutActive) {
          matchData->SetGoalCount(teams[0]->GetID(), matchData->GetGoalCount(0) + 1);
        }
        goalScored = true;
        lastGoalTeamID = teams[0]->GetID();
        teams[0]->GetController()->UpdateTactics();
      }
      if (t1goal || t2goal) {
        for (int t = 0; t < 2; ++t) {
          if (teamKeepers[t]) teamKeepers[t]->DisableIkTelemetry();
        }

        // find out who scored
        bool ownGoal = true;
        if (GetLastTouchTeamID(e_TouchType_Intentional_Kicked) == GetLastGoalTeamID() || GetLastTouchTeamID(e_TouchType_Intentional_Nonkicked) == GetLastGoalTeamID()) ownGoal = false;

        if (!ownGoal) {
          lastGoalScorer = teams[GetLastGoalTeamID()]->GetLastTouchPlayer();
          if (lastGoalScorer) {
            SpamMessage("GOAL for " + matchData->GetTeamData(GetLastGoalTeamID())->GetName() + "! " + lastGoalScorer->GetPlayerData()->GetLastName() + " scores!", 4000);
          } else {
            SpamMessage("GOAL!!!", 4000);
          }
        }

        else { // own goal
          lastGoalScorer = teams[abs(GetLastGoalTeamID() - 1)]->GetLastTouchPlayer();
          if (lastGoalScorer) {
            SpamMessage("OWN GOAL! " + lastGoalScorer->GetPlayerData()->GetLastName() + " is so unlucky!", 4000);
          } else {
            SpamMessage("It's an OWN GOAL! oh noes!", 4000);
          }
        }

        if (!shootoutActive) {
          const int goalTeamID = GetLastGoalTeamID();
          const bool isDirectPenalty = (lastRestartSetPiece == e_SetPiece_Penalty && touchesSinceRestart == 1);
          const int scorerDbId = (lastGoalScorer && lastGoalScorer->GetPlayerData())
              ? lastGoalScorer->GetPlayerData()->GetDatabaseID() : -1;
          int assistDbId = -1;
          if (!ownGoal && !isDirectPenalty &&
              prevIntentionalTouchPlayer != nullptr &&
              prevIntentionalTouchPlayer != lastGoalScorer &&
              prevIntentionalTouchTeamID == goalTeamID &&
              prevIntentionalTouchPlayer->GetPlayerData() != nullptr &&
              actualTime_ms >= prevIntentionalTouchActualTime_ms &&
              (actualTime_ms - prevIntentionalTouchActualTime_ms) <= 10000) {
            assistDbId = prevIntentionalTouchPlayer->GetPlayerData()->GetDatabaseID();
          }
          GoalRecord grec;
          grec.teamId = goalTeamID;
          grec.scorerDbId = scorerDbId;
          grec.assistDbId = assistDbId;
          grec.minute = std::clamp((int)(matchTime_ms / 60000) + 1, 1, 120);
          grec.penalty = (!ownGoal && isDirectPenalty);
          grec.ownGoal = ownGoal;
          grec.extraTime = (matchPhase == e_MatchPhase_1stExtraTime || matchPhase == e_MatchPhase_2ndExtraTime);
          goalRecords.push_back(grec);
        }

      }
    }


    // average possession side

    if (IsInPlay()) {
      if (GetBestPossessionTeamID() >= 0) {
        float sideValue = 0;
        sideValue += (GetTeam(0)->GetFadingTeamPossessionAmount() - 0.5f) * GetTeam(0)->GetSide();
        sideValue += (GetTeam(1)->GetFadingTeamPossessionAmount() - 0.5f) * GetTeam(1)->GetSide();
        possessionSideHistory->Insert(sideValue);
      }
    }


    if (GetReferee()->GetBuffer().active == true &&
        (GetReferee()->GetCurrentFoulType() == 2 || GetReferee()->GetCurrentFoulType() == 3) &&
        GetReferee()->GetBuffer().stopTime < GetActualTime_ms() - 1000) {

      if (GetReferee()->GetBuffer().prepareTime > GetActualTime_ms()) { // FOUL, film referee
        SetAutoUpdateIngameCamera(false);
        FollowCamera(cameraOrientation, cameraNodeOrientation, cameraNodePosition, cameraFOV, officials->GetReferee()->GetPosition() + Vector3(0, 0, 0.8f), 1.5f);
        cameraNearCap = 1;
        cameraFarCap = 220;
        if (officials->GetReferee()->GetCurrentFunctionType() == e_FunctionType_Special) referee->AlterSetPiecePrepareTime(GetActualTime_ms() + 1000);
      } else { // back to normal
        SetAutoUpdateIngameCamera(true);
      }

    }

  } // end if !pause

  // Set-piece camera (spec В§4): a local role owner builds a display-only override while the normal
  // camera keeps running (and shipping). Runs after the film-referee camera, so it takes over at
  // prepareTime.
  setPiecePresentation->UpdateCamera();

  if (autoUpdateIngameCamera) UpdateIngameCamera();

  if (!pause && autoUpdateIngameCamera) UpdateIngameCameraStartEffect();

  // end if !pause


  iterations.Lock();
  iterations.data++;
  iterations.Unlock();
  const auto processEndTime = std::chrono::steady_clock::now();
  lastMatchProcessUs = std::chrono::duration<double, std::micro>(processEndTime - processStartTime).count();
}

void Match::ResolveRemoteAnimTable(const std::vector<std::string> &names) {
  std::map<std::string, std::vector<Animation*> > byName;
  const std::vector<Animation*> &animations = anims->GetAnimations();
  for (unsigned int i = 0; i < animations.size(); i++) {
    byName[animations.at(i)->GetName()].push_back(animations.at(i));
  }

  std::map<std::string, unsigned int> used;
  remoteAnimTable.assign(names.size(), 0);
  for (unsigned int i = 0; i < names.size(); i++) {
    std::vector<Animation*> &candidates = byName[names.at(i)];
    unsigned int &index = used[names.at(i)];
    if (index < candidates.size()) remoteAnimTable.at(i) = candidates.at(index++);
  }

  remoteAnimTableReady = true;
}

void Match::CaptureRemoteSnapshot(NetBuffer &buffer) {
  Snapshot snapshot = CaptureSnapshot(this);
  std::shared_ptr<NetServer> server = sessionState->GetNetServer();
  snapshot.maxRtt_ms = server ? server->GetMaxClientRtt_ms() : 0;
  WriteSnapshot(buffer, snapshot);
}

void Match::ApplyRemoteSnapshot(NetBuffer &buffer) {
  ApplyRemoteSnapshot(ReadSnapshot(buffer));
}

void Match::ApplyRemoteSnapshot(const Snapshot &snapshot) {
  remoteMaxRtt_ms = snapshot.maxRtt_ms;
  remoteChargeRatio[0] = snapshot.chargeRatio[0];
  remoteChargeRatio[1] = snapshot.chargeRatio[1];
  remoteChargeSlot[0] = snapshot.chargeSlot[0];
  remoteChargeSlot[1] = snapshot.chargeSlot[1];
  if (officials) officials->SetRemoteCardState(snapshot.refereeCardType, snapshot.refereeCardMirror);

  matchTime_ms = snapshot.matchTime_ms;
  actualTime_ms = snapshot.actualTime_ms;
  matchPhase = (e_MatchPhase)snapshot.matchPhase;
  inPlay = snapshot.inPlay;
  // `inSetPiece` is derived from the relayed type; the bool itself is not on the wire.
  setPieceType = (e_SetPiece)snapshot.setPieceType;
  // The host's referee ends the match (Process never runs here), so the result
  // comes from the wire.
  gameOver = snapshot.gameOver;

  // The penalty shootout series lives in the host's Match (ProcessShootout never
  // runs here), but Team::GetSide() and everything side-relative — the set-piece
  // camera in particular — read it. Without this the client's penalty camera
  // points at the opposite goal (the kicker's face instead of his back).
  shootoutActive = snapshot.shootoutActive;
  shootoutOrderPending = snapshot.shootoutOrderPending;
  shootoutOrderPrepared[0] = snapshot.shootoutOrderPrepared[0];
  shootoutOrderPrepared[1] = snapshot.shootoutOrderPrepared[1];
  if (shootoutActive) {
    shootoutPhase = (e_ShootoutPhase)snapshot.shootoutPhase;
    shootoutAttackSide = snapshot.shootoutAttackSide;
    shootoutTeamSide[0] = snapshot.shootoutTeamSide[0];
    shootoutTeamSide[1] = snapshot.shootoutTeamSide[1];
    shootoutTakerTeam = snapshot.shootoutTakerTeam;
    shootoutScore[0] = snapshot.shootoutScore[0];
    shootoutScore[1] = snapshot.shootoutScore[1];
    shootoutLastOutcome = (e_ShootoutOutcome)snapshot.shootoutLastOutcome;
    shootoutOutcomeCounter = snapshot.shootoutOutcomeCounter;
    shootoutLastOutcomeKickerID = snapshot.shootoutLastOutcomeKickerID;
    shootoutLastDecisive = snapshot.shootoutLastDecisive;
    shootoutWinner = snapshot.shootoutWinner;
    for (int t = 0; t < 2; t++) {
      shootoutKickResults[t].clear();
      shootoutKickResults[t].assign(snapshot.shootoutKickResults[t].begin(),
                                    snapshot.shootoutKickResults[t].end());
    }
  }
  // Thin client: build the presentation identity from the snapshot (type + actual taker team/slot).
  setPiecePresentation->SetRemoteIdentity(setPieceType, snapshot.setPieceTakerTeam, snapshot.setPieceTakerSlot);
  setPiecePresentation->SetRemoteFreeKickState(snapshot.setPieceLowShot, snapshot.setPieceCurl);
  // Sent-off players: the client's scoreboard and kickoff banner read this list.
  std::vector<std::pair<int, int>> remoteRedCards;
  for (unsigned int i = 0; i < snapshot.redCards.size(); i++) {
    const SnapshotRedCard &card = snapshot.redCards.at(i);
    if (card.team >= 0 && card.team <= 1) {
      remoteRedCards.push_back(std::make_pair(card.team, card.databaseId));
    }
  }
  SetRemoteRedCards(remoteRedCards);
  // The client never runs the referee; keep the host's prepare window for the HUD.
  SetRemoteRefereeState(snapshot.refereeActive, snapshot.refereeSetPiece,
                        snapshot.refereeTeam, snapshot.refereePrepareTime_ms);
  // Possession drives the camera's attacking-direction shift; Process() (which
  // normally maintains it) doesn't run on the client.
  bestPossessionTeamID = snapshot.bestPossessionTeamID;
  for (int t = 0; t < 2; t++) {
    teams[t]->SetFadingTeamPossessionAmount((snapshot.bestPossessionTeamID == t) ? 1.5f : 0.5f);
  }
  goalScored = snapshot.goalScored;
  goalScoredTimer = snapshot.goalScoredTimer;
  // Relay the host's on-screen message (goal scorer / referee call): Process(),
  // which normally creates it, does not run on a thin client.
  if (snapshot.messageCounter != remoteSpamMessageCounter) {
    remoteSpamMessageCounter = snapshot.messageCounter;
    if (!snapshot.message.empty()) SpamMessage(snapshot.message, snapshot.messageTime_ms);
  }
  // Replay trigger used to live in UpdateIngameCamera (host only); on a client
  // the camera is host-driven, so fire it from the synced goal state instead.
  if (!goalScored) extendedReplayFired = false;
  if (goalScored && goalScoredTimer >= 6000 && !extendedReplayFired) {
    extendedReplayFired = true;
    pause = true;
    sig_OnExtendedReplayMoment(this);
  }
  matchData->SetGoalCount(0, snapshot.score[0]);
  matchData->SetGoalCount(1, snapshot.score[1]);

  // Relay applied substitutions first: the incoming player's humanoid must be
  // activated before the snapshot poses below reference it (otherwise an
  // inactive, model-less player is posed -> crash).
  if (snapshot.substitutionCounter != remoteSubstitutionCounter) {
    // Structural scene change: block the graphics thread while swapping models.
    GetGraphicsSystem()->getPhaseMutex.lock();
    std::vector<std::string> messages;
    for (unsigned int i = remoteAppliedSubstitutions; i < snapshot.substitutions.size(); i++) {
      const SnapshotSubstitution &sub = snapshot.substitutions.at(i);
      if (sub.team < 0 || sub.team > 1) continue;
      Team *team = teams[sub.team];
      if (!team) continue;
      const std::vector<Player*> &all = team->GetAllPlayers();
      if (sub.outSlot < 0 || sub.outSlot >= (int)all.size() || sub.inSlot < 0 || sub.inSlot >= (int)all.size()) continue;
      Player *outPlayer = all.at(sub.outSlot);
      Player *inPlayer = all.at(sub.inSlot);
      if (team->Substitute(outPlayer->GetID(), inPlayer->GetID())) {
        messages.push_back(outPlayer->GetPlayerData()->GetLastName() + " off, " +
                           inPlayer->GetPlayerData()->GetLastName() + " on");
      }
    }
    if (!messages.empty()) ShowSubstitutionNotices(messages);
    GetGraphicsSystem()->getPhaseMutex.unlock();
    remoteAppliedSubstitutions = (int)snapshot.substitutions.size();
    remoteSubstitutionCounter = snapshot.substitutionCounter;
  }

  // The host removes a sent-off player from the active roster; the client never
  // runs Player::Process, so mirror the dismissal here (the host relays the
  // caption). Substitutions were applied above, so only dismissals remain.
  for (int t = 0; t < 2; t++) {
    Team *team = teams[t];
    if (!team) continue;
    std::vector<Player *> active;
    team->GetActivePlayers(active);
    for (unsigned int i = 0; i < active.size(); i++) {
      Player *player = active.at(i);
      if (!player) continue;
      const int slot = team->GetPlayerSlot(player->GetID());
      bool listed = false;
      for (unsigned int j = 0; j < snapshot.players.size(); j++) {
        const SnapshotPlayer &pose = snapshot.players.at(j);
        if (pose.team == t && pose.slot == slot) {
          listed = true;
          break;
        }
      }
      if (listed) continue;
      const bool wasGoalie = team->GetGoalie() == player;
      FormationEntry goalieEntry;
      if (wasGoalie) goalieEntry = player->GetFormationEntry();
      player->Deactivate();
      team->MarkPlayerLeftPitch(player->GetID());
      if (wasGoalie) {
        std::vector<Player *> remaining;
        team->GetActivePlayers(remaining);
        if (!remaining.empty()) {
          team->SetFormationEntry(remaining.at(0)->GetID(), goalieEntry);
          team->SetRuntimeFormationEntry(remaining.at(0)->GetID(), goalieEntry);
        }
      }
    }
  }

  // Queued substitutions live only in the host's Match; relay them so the
  // client's game plan shows the same pending pair (and its + / - suffixes).
  pendingSubstitutions.clear();
  for (unsigned int i = 0; i < snapshot.pendingSubstitutions.size(); i++) {
    const SnapshotSubstitution &sub = snapshot.pendingSubstitutions.at(i);
    if (sub.team < 0 || sub.team > 1) continue;
    Team *team = teams[sub.team];
    if (!team) continue;
    const std::vector<Player*> &all = team->GetAllPlayers();
    if (sub.outSlot < 0 || sub.outSlot >= (int)all.size() || sub.inSlot < 0 || sub.inSlot >= (int)all.size()) continue;
    Substitution pending;
    pending.teamID = sub.team;
    pending.outPlayerID = all.at(sub.outSlot)->GetID();
    pending.inPlayerID = all.at(sub.inSlot)->GetID();
    pending.outSlot = sub.outSlot;
    pending.inSlot = sub.inSlot;
    pendingSubstitutions.push_back(pending);
  }

  ApplySnapshot(this, snapshot, remoteAnimTable);

  // Store relayed Keeper v2 IK & FSM telemetry for thin-client GpfKeeperIk (v30).
  for (int t = 0; t < 2; ++t) {
    keeper_v2::KeeperIkTelemetry tel;
    const SnapshotKeeperIk &kik = snapshot.keeperIk[t];
    if (kik.playerSlot >= 0 && teams[t]) {
      const std::vector<Player*> &all = teams[t]->GetAllPlayers();
      if (kik.playerSlot < (int)all.size() && all.at(kik.playerSlot) && all.at(kik.playerSlot)->IsActive()) {
        Player *gk = all.at(kik.playerSlot);
        tel.active = true;
        tel.playerId = gk->GetID();
        tel.gkState = kik.gkState;
        tel.archetype = kik.archetype;
        tel.wantCatch = (kik.flags & 1u) != 0;
        tel.forceTwoHands = (kik.flags & 2u) != 0;
        tel.isPenalty = (kik.flags & 4u) != 0;
        tel.wrongPenaltyGuess = (kik.flags & 8u) != 0;
        tel.ballHeld = (kik.flags & 16u) != 0;
        tel.tToImpact = kik.tToImpact;
        tel.interceptPosWorld = kik.interceptPos;
        tel.commitTargetWorld = kik.commitTarget;
        tel.bodyPitchRad = gk->GetDirectBodyPitch();
      }
    }
    remoteKeeperIk[t] = tel;
  }

  // Possession players drive the name captions; without Process() those fields
  // are frozen on the client, so point them at the action.
  const Vector3 ballPos = ball->GetStatePosition();

  // Thin-client local presentation step for XPBD goal nets (with teleport guard).
  const float rawNetDt = (remoteNetHasPrevBall && snapshot.actualTime_ms > remoteNetPrevTime_ms)
      ? static_cast<float>(snapshot.actualTime_ms - remoteNetPrevTime_ms) * 0.001f
      : 0.01f;
  const float netDt = clamp(rawNetDt, 0.005f, 0.05f);
  const Vector3 ballDelta = remoteNetHasPrevBall ? (ballPos - remoteNetPrevBallPos) : Vector3(0.0f);
  const bool ballTeleported = !remoteNetHasPrevBall || (ballDelta.GetLength() > 2.5f);
  if (ballTeleported) {
    ResetGoalNetBallTracking();
  }
  const Vector3 inferredVel = ballTeleported ? Vector3(0.0f) : (ballDelta * (1.0f / netDt));
  for (int g = 0; g < 2; ++g) {
    Vector3 tmpPos = ballTeleported ? ballPos : remoteNetPrevBallPos;
    Vector3 tmpVel = inferredVel;
    bool dummyTouched = false;
    StepGoalBoxNet(g, tmpPos, tmpVel, !ballTeleported, netDt, false, dummyTouched);
  }
  remoteNetPrevBallPos = ballPos;
  remoteNetPrevTime_ms = snapshot.actualTime_ms;
  remoteNetHasPrevBall = true;
  Player *closestPlayer = 0;
  float closestDistance = 0.0f;
  Player *closestByTeam[2] = {0, 0};
  float distanceByTeam[2] = {0.0f, 0.0f};
  std::vector<Player*> players;
  GetAllTeamPlayers(0, players);
  GetAllTeamPlayers(1, players);
  for (unsigned int i = 0; i < players.size(); i++) {
    if (!players.at(i)->IsActive()) continue;
    float distance = (players.at(i)->GetPosition() - ballPos).GetLength();
    if (!closestPlayer || distance < closestDistance) {
      closestPlayer = players.at(i);
      closestDistance = distance;
    }
    int teamID = players.at(i)->GetTeamID();
    if (!closestByTeam[teamID] || distance < distanceByTeam[teamID]) {
      closestByTeam[teamID] = players.at(i);
      distanceByTeam[teamID] = distance;
    }
  }
  if (closestPlayer) designatedPossessionPlayer = closestPlayer;
  for (int t = 0; t < 2; t++) {
    if (closestByTeam[t]) teams[t]->SetDesignatedTeamPossessionPlayer(closestByTeam[t]);
  }

  // On a set piece, point the designated players at the snapshot taker (team+slot, v15) instead of
  // by proximity (spec В§3, #29), so the client's HUD and camera follow the actual taker.
  Player *remoteTaker = setPiecePresentation->GetTaker();
  if (setPiecePresentation->IsSetPiece() && remoteTaker) {
    designatedPossessionPlayer = remoteTaker;
    teams[remoteTaker->GetTeamID()]->SetDesignatedTeamPossessionPlayer(remoteTaker);
  }

  // A local role owner builds the set-piece camera itself (spec В§4); it is stored separately and fed
  // to the display in PreparePutBuffers, so the host-camera copy below still runs (non-owners keep
  // the normal host camera).
  setPiecePresentation->UpdateCamera();

  // The camera is computed on the host and shipped in the snapshot, so every
  // peer shows the exact same view (following the ball). A client that changed
  // its own camera settings overrides this and computes locally from the
  // snapshot positions. During a replay the local replay camera drives it
  // instead (autoUpdateIngameCamera is false).
  if (autoUpdateIngameCamera) {
    if (remoteCameraOverride && designatedPossessionPlayer) {
      UpdateIngameCamera();
    } else {
      cameraOrientation = snapshot.cameraOrientation;
      cameraNodeOrientation = snapshot.cameraNodeOrientation;
      cameraNodePosition = snapshot.cameraNodePosition;
      cameraFOV = snapshot.cameraFOV;
      cameraNearCap = snapshot.cameraNearCap;
      cameraFarCap = snapshot.cameraFarCap;
    }
  }

  // A remote match never runs Process(), so advance the iteration counter here:
  // FetchPutBuffers/Put use it to know that there is something worth drawing.
  iterations.Lock();
  iterations.data++;
  iterations.Unlock();
}

void Match::SetPresentationClock(bool enabled, unsigned long snapshotTime_ms, unsigned long putTime_ms) {
  externalPresentationClock = enabled;
  externalSnapshotTime_ms = snapshotTime_ms;
  externalPutTime_ms = putTime_ms;
}

void Match::PreparePutBuffers() {

  // snapshot time is the time that is 'represented' by the snapshot
  unsigned long snapshotTime_ms;
  if (externalPresentationClock) {
    snapshotTime_ms = externalSnapshotTime_ms;
    timeSincePreviousPreparePut_ms = 0;
    previousPreparePutTime_ms = snapshotTime_ms;
  } else {
    gameSequenceInfo = GetScheduler()->GetTaskSequenceInfo("game");
    unsigned long time_ms = EnvironmentManager::GetInstance().GetTime_ms() - gameSequenceInfo.startTime_ms;
    timeSincePreviousPreparePut_ms = time_ms - GetPreviousPreparePutTime_ms();
    previousPreparePutTime_ms = time_ms;
    snapshotTime_ms = gameSequenceInfo.timesRan * gameSequenceInfo.sequenceTime_ms;
  }
  //printf("%lu, %lu\n", (GetIterations() - 1) * 10, gameSequenceInfo.timesRan * gameSequenceInfo.sequenceTime_ms);
  //printf("PREP time: %lu, snapshot time: %lu, actual time: %lu\n", time_ms, snapshotTime_ms, actualTime_ms);

  if (!GetPause()) {
    ball->PreparePutBuffers(snapshotTime_ms);
    teams[0]->PreparePutBuffers(snapshotTime_ms);
    teams[1]->PreparePutBuffers(snapshotTime_ms);
    officials->PreparePutBuffers(snapshotTime_ms);
  }

  // The set-piece camera is local presentation: feed it to the display buffers, while the live
  // camera above stays the normal host camera that snapshots ship to non-owners.
  const Quaternion &putCameraOrientation = setPieceCameraActive ? setPieceCameraOrientation : cameraOrientation;
  const Quaternion &putCameraNodeOrientation = setPieceCameraActive ? setPieceCameraNodeOrientation : cameraNodeOrientation;
  const Vector3 &putCameraNodePosition = setPieceCameraActive ? setPieceCameraNodePosition : cameraNodePosition;
  const float putCameraFOV = setPieceCameraActive ? setPieceCameraFOV : cameraFOV;

  buf_cameraOrientation.SetValue(putCameraOrientation, snapshotTime_ms);
  buf_cameraNodeOrientation.SetValue(putCameraNodeOrientation, snapshotTime_ms);

  // test fun!
  //float xfun = sin((float)EnvironmentManager::GetInstance().GetTime_ms() * 0.001f) * 60;
  //float xfun = sin((float)(EnvironmentManager::GetInstance().GetTime_ms() + PredictFrameTimeToGo_ms(7)) * 0.001f) * 60;
  //float xfun = sin(snapshotTime_ms * 0.001f) * 60.0f;
  //buf_cameraNodePosition.SetValue(putCameraNodePosition + Vector3(xfun, 0, 0), snapshotTime_ms);
  buf_cameraNodePosition.SetValue(putCameraNodePosition, snapshotTime_ms);

  //printf("timetogo prediction: %i ms\n", PredictFrameTimeToGo_ms(7));

  buf_cameraFOV.SetValue(putCameraFOV, snapshotTime_ms);
  buf_cameraNearCap = setPieceCameraActive ? setPieceCameraNearCap : cameraNearCap;
  buf_cameraFarCap = setPieceCameraActive ? setPieceCameraFarCap : cameraFarCap;

  buf_matchTime_ms = matchTime_ms;
  buf_actualTime_ms = actualTime_ms;
}

void Match::FetchPutBuffers() {

  if (GetIterations() < 1) return; // no processes done yet

  unsigned long putTime_ms;
  if (externalPresentationClock) {
    putTime_ms = externalPutTime_ms;
    timeSincePreviousPut_ms = (int)putTime_ms - (int)previousPutTime_ms;
    previousPutTime_ms = putTime_ms;
    fetchedbuf_timeDelta = 0;
  } else {
    unsigned long time_ms = EnvironmentManager::GetInstance().GetTime_ms() - gameSequenceInfo.startTime_ms;
    timeSincePreviousPut_ms = time_ms - GetPreviousPutTime_ms();
    previousPutTime_ms = time_ms;
    putTime_ms = time_ms;// - gameSequenceInfo.startTime_ms; // test: + PredictFrameTimeToGo_ms(7) - 15;
    //printf("FETCH time: %lu - seqstarttime: %lu = put time: %lu, times ran * 10: %i\n", time_ms, gameSequenceInfo.startTime_ms, putTime_ms, (int)gameSequenceInfo.timesRan * gameSequenceInfo.sequenceTime_ms);
    fetchedbuf_timeDelta = (int)putTime_ms - (int)gameSequenceInfo.timesRan * gameSequenceInfo.sequenceTime_ms;
  }

  fetchedbuf_matchTime_ms = buf_matchTime_ms;
  fetchedbuf_actualTime_ms = buf_actualTime_ms;

  fetchedbuf_cameraOrientation = buf_cameraOrientation.GetValue(putTime_ms);
  fetchedbuf_cameraNodeOrientation = buf_cameraNodeOrientation.GetValue(putTime_ms);
  fetchedbuf_cameraNodePosition = buf_cameraNodePosition.GetValue(putTime_ms);
  fetchedbuf_cameraFOV = buf_cameraFOV.GetValue(putTime_ms);
  fetchedbuf_cameraNearCap = buf_cameraNearCap;
  fetchedbuf_cameraFarCap = buf_cameraFarCap;

  if (!GetPause()) {
    ball->FetchPutBuffers(putTime_ms);
    teams[0]->FetchPutBuffers(putTime_ms);
    teams[1]->FetchPutBuffers(putTime_ms);
    officials->FetchPutBuffers(putTime_ms);
  }
}

void Match::Put() {

  if (GetIterations() < 2) return; // no processes done yet (todo: this is not the correct way to measure that :p)

  // fun!
  //sunNode->SetPosition(Vector3(sin(buf_actualTime_ms * 0.001) * 3000, cos(buf_actualTime_ms * 0.001) * 3000, 1000.0));

/*
  unsigned long time_ms = EnvironmentManager::GetInstance().GetTime_ms();
  timeSincePreviousPut_ms = time_ms - GetPreviousPutTime_ms();
  previousPutTime_ms = time_ms;
  unsigned long putTime_ms = time_ms - gameSequenceInfo.startTime_ms; // test: + PredictFrameTimeToGo_ms(7) - 15;
  //printf("PUT time: %lu - seqstarttime: %lu = put time: %lu, times ran * 10: %i\n", time_ms, gameSequenceInfo.startTime_ms, putTime_ms, (int)gameSequenceInfo.timesRan * gameSequenceInfo.sequenceTime_ms);
  //printf("PUT put - snapshot time delta: %i\n", (int)putTime_ms - (int)gameSequenceInfo.timesRan * gameSequenceInfo.sequenceTime_ms);
*/

  camera->SetPosition(Vector3(0, 0, 0), false);
  camera->SetRotation(fetchedbuf_cameraOrientation, false);
  cameraNode->SetPosition(fetchedbuf_cameraNodePosition, false);
/*
  int targetTime = EnvironmentManager::GetInstance().GetTime_ms() - 10;
  float bias = NormalizedClamp(targetTime, buf_testTime[0], buf_testTime[1] + 1);
  //printf("%i (%i - %i)\n", targetTime, buf_testTime[0], buf_testTime[1]);

  unsigned long time_ms = EnvironmentManager::GetInstance().GetTime_ms();
  int diff = buf_testTime[1] - buf_testTime[0];
  printf("%i to %i (%i)\n", buf_testTime[0] - time_ms, buf_testTime[1] - time_ms, diff);

  //printf("%f\n", bias);
  Vector3 resultPos = buf_testPos[0] * (1.0f - bias) + buf_testPos[1] * bias;
  cameraNode->SetPosition(resultPos, false);
*/

  cameraNode->SetRotation(fetchedbuf_cameraNodeOrientation, false);
  camera->SetFOV(fetchedbuf_cameraFOV);
  camera->SetCapping(fetchedbuf_cameraNearCap, fetchedbuf_cameraFarCap);

  if (!GetPause()) {

    ball->Put();
    teams[0]->Put();
    teams[1]->Put();
    officials->Put();

  } else { // pause
    ProcessReplayMessages();
  }

  GetDynamicNode()->RecursiveUpdateSpatialData(e_SpatialDataType_Both);

  if (!pause) {

    teams[0]->Put2D();
    teams[1]->Put2D();

    // Record replay frames on every peer. A thin client records its own
    // snapshot-driven motion so it can play the (goal) replay locally; the
    // goals are triggered on all peers and skipping is synced separately.
    CaptureReplayFrame(fetchedbuf_actualTime_ms + fetchedbuf_timeDelta);

  } else {
    teams[0]->Hide2D();
    teams[1]->Hide2D();
  }

  UpdateSetPieceTakerHint();

}

blunted::IntrusivePtr<Node> Match::GetDynamicNode() {
  return dynamicNode;
}

void Match::ApplyReplayFrame(unsigned long replayTime_ms) {

  for (unsigned int i = 0; i < replay.size(); i++) {

    /* todo: smoothing
    std::map<unsigned long, ReplayFrame>::iterator iter1 = replay.at(i).frames.find(first_ms);
    if (iter1 == replay.at(i).frames.end()) printf("FRAME NOT FOUND, SHOULD NOT HAPPEN AAARGHH\n");
    std::map<unsigned long, ReplayFrame>::iterator iter2 = replay.at(i).frames.find(last_ms);
    if (iter2 == replay.at(i).frames.end()) printf("FRAME NOT FOUND, SHOULD NOT HAPPEN AAARGHH\n");
    */

    blunted::CircularBuffer<ReplaySpatialFrame>::iterator iter = replay.at(i)->frames.begin();
    while (iter != replay.at(i)->frames.end()) {
      if (iter->frameTime_ms >= replayTime_ms) {
        blunted::CircularBuffer<ReplaySpatialFrame>::iterator iterPrev = iter;
        if (iterPrev != replay.at(i)->frames.begin()) iterPrev--;
        const ReplaySpatialFrame &frame1 = *iterPrev;//->frames.at(frame - 1);
        const ReplaySpatialFrame &frame2 = *iter;//->frames.at(frame);
        int count = frame2.frameTime_ms - frame1.frameTime_ms;
        int offset = replayTime_ms - frame1.frameTime_ms;
        if (count == 0) count = 1; // never divide by zero, will implode universe
        float bias = (float)offset / (float)count;
        //printf("bias: %f\n", bias);

        replay.at(i)->spatial->SetPosition(frame1.position * (1.0f - bias) + frame2.position * bias, false);
        //frame1.orientation.MakeSameNeighborhood(frame2.orientation); only needed for Lerp
        replay.at(i)->spatial->SetRotation(frame1.orientation.GetSlerped(bias, frame2.orientation).GetNormalized(), false);
        replay.at(i)->spatial->RecursiveUpdateSpatialData(e_SpatialDataType_Both);
        break;
      }
      iter++;
    }

  }

  std::vector<Player*> players;
  GetActiveTeamPlayers(0, players);
  GetActiveTeamPlayers(1, players);
  for (unsigned int i = 0; i < players.size(); i++) {
    players.at(i)->UpdateFullbodyNodes();
  }
  std::vector<PlayerBase*> playerOfficials;
  GetOfficialPlayers(playerOfficials);
  for (unsigned int i = 0; i < playerOfficials.size(); i++) {
    playerOfficials.at(i)->UpdateFullbodyNodes();
  }
}

void Match::GetReplaySpatials(std::list < blunted::IntrusivePtr<Spatial> > &spatials) {

  spatials.push_back(teams[0]->GetSceneNode());
  teams[0]->GetSceneNode()->GetSpatials(spatials);
  spatials.push_back(teams[1]->GetSceneNode());
  teams[1]->GetSceneNode()->GetSpatials(spatials);
  spatials.push_back(ball->GetBallGeom());
  spatials.push_back(GetGreenDebugPilon());
  spatials.push_back(GetBlueDebugPilon());
  spatials.push_back(GetYellowDebugPilon());
  spatials.push_back(GetRedDebugPilon());
  spatials.push_back(GetSmallDebugCircle1());
  spatials.push_back(GetSmallDebugCircle2());
  spatials.push_back(GetLargeDebugCircle());
  spatials.push_back(officials->GetYellowCardGeom());
  spatials.push_back(officials->GetRedCardGeom());

  std::vector<Player*> players;
  GetActiveTeamPlayers(0, players);
  GetActiveTeamPlayers(1, players);
  for (unsigned int i = 0; i < players.size(); i++) {
    spatials.push_back(players.at(i)->GetHumanoidNode());
    players.at(i)->GetHumanoidNode()->GetSpatials(spatials);
  }
  std::vector<PlayerBase*> playerOfficials;
  GetOfficialPlayers(playerOfficials);
  for (unsigned int i = 0; i < playerOfficials.size(); i++) {
    spatials.push_back(playerOfficials.at(i)->GetHumanoidNode());
    playerOfficials.at(i)->GetHumanoidNode()->GetSpatials(spatials);
  }

}

void Match::CaptureReplayFrame(unsigned long replayTime_ms) {
  for (unsigned int i = 0; i < replay.size(); i++) {

    Vector3 pos = replay.at(i)->spatial->GetPosition();
    Quaternion orient = replay.at(i)->spatial->GetRotation();

    ReplaySpatialFrame frame;
    frame.frameTime_ms = replayTime_ms;
    frame.position = pos;
    frame.orientation = orient;
    replay.at(i)->frames.push_back(frame);

  }
}

bool Match::CheckForGoal(signed int side) {
  if (fabs(ball->Predict(10).coords[0]) < pitchHalfW - 1.0) return false;

  Line line;
  line.SetVertex(0, previousBallPos);
  line.SetVertex(1, ball->Predict(0));

  Triangle goal1;
  goal1.SetVertex(0, Vector3((pitchHalfW + lineHalfW + 0.11f) * side, 3.7f, 0));
  goal1.SetVertex(1, Vector3((pitchHalfW + lineHalfW + 0.11f) * side, -3.7f, 0));
  goal1.SetVertex(2, Vector3((pitchHalfW + lineHalfW + 0.11f) * side, 3.7f, 2.5f));
  goal1.SetNormals(Vector3(-side, 0, 0));
  Triangle goal2;
  goal2.SetVertex(0, Vector3((pitchHalfW + lineHalfW + 0.11f) * side, -3.7f, 0));
  goal2.SetVertex(1, Vector3((pitchHalfW + lineHalfW + 0.11f) * side, -3.7f, 2.5f));
  goal2.SetVertex(2, Vector3((pitchHalfW + lineHalfW + 0.11f) * side, 3.7f, 2.5f));
  goal2.SetNormals(Vector3(-side, 0, 0));

  //match->SetDebugPilon(Vector3(55 * side, 3.66, 2.44));
  //match->SetDebugPilon2(line.GetVertex(1));

  Vector3 intersectVec;
  bool intersect = goal1.IntersectsLine(line, intersectVec);
  if (!intersect) {
    intersect = goal2.IntersectsLine(line, intersectVec);
  }

  // extra check: ball could have gone 'in' via the side netting, if line begin == inside pitch, but outside of post, and line end == in goal. disallow!
  if (fabs(previousBallPos.coords[1]) > 3.7 && fabs(previousBallPos.coords[0]) > pitchHalfW - lineHalfW - 0.11) return false;

  if (intersect) return true; else return false;
}

void Match::CalculateBestPossessionTeamID() {
  if (GetBallRetainer() != 0) {
    int retainTeamID = GetBallRetainer()->GetTeamID();
    bestPossessionTeamID = retainTeamID;
  } else {
    if (designatedPossessionPlayer && designatedPossessionPlayer->IsActive() &&
        designatedPossessionPlayer->IsMidSprintDribble()) {
      const int dribblerTeamID = designatedPossessionPlayer->GetTeamID();
      const int oppTeamID = abs(dribblerTeamID - 1);
      Player *oppBest = teams[oppTeamID]->GetBestPossessionPlayer();
      const Vector3 ballPos2D = ball->Predict(0).Get2D();
      bool oppContesting = teams[oppTeamID]->HasPossession();
      if (!oppContesting && oppBest) {
        const float oppDist = (ballPos2D - oppBest->GetPosition()).GetLength();
        const float desigDist = (ballPos2D - designatedPossessionPlayer->GetPosition()).GetLength();
        oppContesting = oppBest->HasPossession() ||
                        (oppBest->GetTimeNeededToGetToBall_ms() < 200 &&
                         oppDist < desigDist + 0.10f && oppDist < 1.35f);
      }
      if (!oppContesting) {
        bestPossessionTeamID = dribblerTeamID;
        return;
      }
    }

    int bestTime_ms[2] = { 100000, 100000 };
    for (int teamID = 0; teamID < 2; teamID++) {
      bestTime_ms[teamID] = teams[teamID]->GetTimeNeededToGetToBall_ms();
    }

    if (bestTime_ms[0] < bestTime_ms[1]) bestPossessionTeamID = 0;
    else if (bestTime_ms[0] > bestTime_ms[1]) bestPossessionTeamID = 1;
    else if (bestTime_ms[0] == bestTime_ms[1]) bestPossessionTeamID = -1;
  }
}

bool Match::GetDefenderStick(int teamID, Vector3 &stick) {
  if (teamID < 0 || teamID >= 2) return false;
  IHIDevice *device = teams[teamID]->GetHumanGamerDevice(0);
  if (!device) return false; // AI team: no human intent, the keeper falls back to the AI zone
  stick = device->GetDirection();
  return true;
}

bool Match::IsTeamLocallyControlled(int teamID) {
  if (teamID < 0 || teamID >= 2) return false;
  std::vector<Player*> players;
  teams[teamID]->GetActivePlayers(players);
  for (unsigned int i = 0; i < players.size(); i++) {
    // Thin client has no human gamers: the snapshot carries the controlling peer per player.
    int owner = remotePresentation ? players.at(i)->GetRemoteOwnerId()
                                   : teams[teamID]->GetControllingPeerId(players.at(i)->GetID());
    if (owner >= 0 && owner == localPeerId) return true;
  }
  return false;
}

void Match::UpdatePenaltyDefense() {
  for (int t = 0; t < 2; t++) {
    // Stop driving a lunge once it has run its course.
    PenaltyDefense &p = penaltyDefense[t];
    if (p.divePending && actualTime_ms >= p.diveUntil_ms) p.divePending = false;
    if (penaltyDiveDebug.fixGetUpAfterDive && p.divePending) {
      Player *goalie = teams[t]->GetGoalie();
      if (goalie && goalie->GetCurrentFunctionType() == e_FunctionType_Deflect) {
        p.diveAnimStarted = true;
      }
    }
  }
}

void Match::CommitPenaltyDive(int takerTeamID) {
  const int defTeam = abs(takerTeamID - 1);
  const int takerSide = teams[takerTeamID]->GetSide();
  const float lineX = teams[defTeam]->GetSide() * pitchHalfW;
  PenaltyDefense &p = penaltyDefense[defTeam];

  // Zone: lab override if set, else the defending human's stick direction, or the AI's symmetric weighted draw.
  Vector3 stick;
  e_KeeperDiveZone zone =
      GetDefenderStick(defTeam, stick)
          ? keeperlogic::StickToDiveZone(stick.coords[0], stick.coords[1], penaltyKeeperStickDeadzone)
          : keeperlogic::RandomDiveZone();
  if (penaltyDiveDebug.forcedDiveZone >= 0 && penaltyDiveDebug.forcedDiveZone <= (int)e_KeeperDiveZone_Center) {
    zone = static_cast<e_KeeperDiveZone>(penaltyDiveDebug.forcedDiveZone);
  }

  // Where the struck ball actually crosses the defended goal line (fresh predictions).
  float worldLateral = 0.0f;
  float crossHeight = 0.0f;
  bool crossed = false;
  for (unsigned int t = 0; t + 10 < ballPredictionSize_ms; t += 10) {
    const Vector3 p0 = ball->Predict(t);
    const Vector3 p1 = ball->Predict(t + 10);
    if ((p0.coords[0] - lineX) * (p1.coords[0] - lineX) <= 0.0f && p0.coords[0] != p1.coords[0]) {
      const float u = (lineX - p0.coords[0]) / (p1.coords[0] - p0.coords[0]);
      worldLateral = p0.coords[1] + (p1.coords[1] - p0.coords[1]) * u;
      crossHeight = p0.coords[2] + (p1.coords[2] - p0.coords[2]) * u;
      crossed = true;
      break;
    }
  }
  const e_KeeperDiveZone realZone =
      crossed ? keeperlogic::BallFlightZone(worldLateral, crossHeight, takerSide, goalHalfWidth,
                                            goalHeight, penaltyKeeperCenterBand,
                                            penaltyKeeperMidThreshold, penaltyKeeperHighThreshold)
              : e_KeeperDiveZone_OffTarget;

  // The dive target sits on the keeper's own plane. On a correct guess it is the real crossing
  // lateral (clamped to the near post), so the body meets the ball; otherwise it is the near post
  // of the picked side (a committed lunge into that zone).
  const bool guessed = crossed && zone != e_KeeperDiveZone_OffTarget && zone == realZone;
  const float lateral = guessed ? clamp(std::fabs(worldLateral), 0.0f, penaltyKeeperDiveLateral) : penaltyKeeperDiveLateral;
  Player *goalie = teams[defTeam]->GetGoalie();
  const float targetX = goalie ? goalie->GetPosition().coords[0] : lineX;

  // Also sample the exact crossing at the keeper's own X plane for real Arm/Foot IK targeting.
  bool keeperCrossed = false;
  Vector3 keeperCrossPos(targetX, worldLateral, clamp(crossHeight, 0.11f, goalHeight));
  unsigned long keeperCrossOffset_ms = 0;
  for (unsigned int t = 0; t + 10 < ballPredictionSize_ms; t += 10) {
    const Vector3 p0 = ball->Predict(t);
    const Vector3 p1 = ball->Predict(t + 10);
    if ((p0.coords[0] - targetX) * (p1.coords[0] - targetX) <= 0.0f && p0.coords[0] != p1.coords[0]) {
      const float u = (targetX - p0.coords[0]) / (p1.coords[0] - p0.coords[0]);
      keeperCrossPos = Vector3(
          targetX,
          p0.coords[1] + (p1.coords[1] - p0.coords[1]) * u,
          clamp(p0.coords[2] + (p1.coords[2] - p0.coords[2]) * u, 0.11f, goalHeight));
      keeperCrossOffset_ms = t + (unsigned long)std::round(u * 10.0f);
      keeperCrossed = true;
      break;
    }
  }
  const float centerY = clamp(crossHeight, 0.0f, goalHeight);
  p.diveTarget = keeperlogic::DiveZoneTarget(zone, targetX, takerSide, lateral,
                                             penaltyKeeperDiveLowY, penaltyKeeperDiveMidY, penaltyKeeperDiveHighY, centerY);
  // Clip target tracks the body target's lateral so the chosen lunge's touch and the driven body
  // coincide, but stays biased outward by a margin so the animator still picks a far lunge (the
  // far-dive clips are the only deflect anims whose touch frame is late enough for a struck
  // penalty). On a correct guess this pulls the clip in from the far edge to the real crossing.
  const bool lowBand = (zone == e_KeeperDiveZone_LowL || zone == e_KeeperDiveZone_LowR);
  const bool highBand = (zone == e_KeeperDiveZone_HighL || zone == e_KeeperDiveZone_HighR);
  const float clipFarEdge = lowBand ? penaltyKeeperDiveClipLateralLow
                                    : (highBand ? penaltyKeeperDiveClipLateralHigh : penaltyKeeperDiveClipLateralMid);
  const float clipLateral = clamp(std::fabs(lateral) + penaltyKeeperDiveClipBias, 0.0f, clipFarEdge);
  p.diveClipTarget = keeperlogic::DiveZoneTarget(zone, targetX, takerSide, clipLateral,
                                                 penaltyKeeperDiveLowY, penaltyKeeperDiveMidY, penaltyKeeperDiveHighY, centerY);
  p.diveUntil_ms = actualTime_ms + penaltyKeeperDiveDuration_ms;
  p.divePending = true;
  p.diveZone = zone;
  p.diveGuessed = guessed;
  p.ballCrossValid = keeperCrossed || crossed;
  p.ballCrossPos = keeperCrossPos;
  p.ballCrossTime_ms = actualTime_ms + (keeperCrossed ? keeperCrossOffset_ms : 450);
  p.saveResolved = false;
  p.lastSavePart = 0;
  p.diveAnimStarted = false;
  p.lastDriveSpeed = 0.0f;
  p.lastAnimLatSpeed = 0.0f;
  p.driveOffsetTotal = 0.0f;

  // Fix: when keeper chooses Center, do NOT launch a fake air-catch clip if the ball flies wide into a corner.
  if (penaltyDiveDebug.fixCenterNoAirCatch && zone == e_KeeperDiveZone_Center) {
    const bool ballNearCenter = crossed && std::fabs(worldLateral) <= (penaltyKeeperCenterBand + 0.55f);
    if (!ballNearCenter) {
      p.divePending = false;
      p.diveTarget = goalie ? goalie->GetPosition() : Vector3(targetX, 0.0f, 0.0f);
      p.diveClipTarget = p.diveTarget;
    } else {
      p.diveTarget = p.ballCrossPos;
      p.diveClipTarget = p.ballCrossPos;
    }
  }
}

void Match::DebugNextShootoutKick() {
  if (!shootoutActive || gameOver || shootoutPhase == e_ShootoutPhase_Finished) {
    DebugRestartShootout();
    return;
  }
  Pause(false);
  SetAutoUpdateIngameCamera(true);
  penaltyDefense[0].divePending = false;
  penaltyDefense[1].divePending = false;
  StopPlay();
  setPieceType = e_SetPiece_None;
  referee->ResetBufferForShootout();
  shootoutTakerTeam = abs(shootoutTakerTeam - 1);
  shootoutNext[shootoutTakerTeam]++;
  SetupShootoutKick();
}

void Match::DebugRestartShootout() {
  Pause(false);
  SetAutoUpdateIngameCamera(true);
  gameOver = false;
  shootoutActive = false;
  penaltyDefense[0].divePending = false;
  penaltyDefense[1].divePending = false;
  StopPlay();
  setPieceType = e_SetPiece_None;
  referee->ResetBufferForShootout();
  StartShootout(true);
}

bool Match::GetPenaltyDiveClipTarget(int teamID, Vector3 &target) {
  if (teamID < 0 || teamID >= 2) return false;
  PenaltyDefense &p = penaltyDefense[teamID];
  if (!p.divePending) return false;
  target = p.diveClipTarget;
  return true;
}

void Match::DrivePenaltyDive() {
  // Applied after the players have moved this tick, so the humanoid's own position update cannot
  // overwrite it; the keeper's body is driven at the zone until it arrives (or the lunge expires).
  for (int t = 0; t < 2; t++) {
    PenaltyDefense &p = penaltyDefense[t];
    p.lastDriveSpeed = 0.0f;
    p.lastAnimLatSpeed = 0.0f;
    if (!p.divePending) continue;
    Player *goalie = teams[t]->GetGoalie();
    if (!goalie) continue;
    if (penaltyDiveDebug.fixGetUpAfterDive) {
      if (goalie->GetCurrentFunctionType() == e_FunctionType_Deflect) {
        p.diveAnimStarted = true;
      } else if (p.diveAnimStarted) {
        // Dive clip already finished and keeper is standing up / idle: do not slide while getting up.
        continue;
      }
    }
    Vector3 toTarget = (p.diveTarget - goalie->GetPosition()).Get2D();
    float dist = toTarget.GetLength();
    if (dist <= 0.01f) continue;
    Vector3 dir = toTarget.GetNormalized(Vector3(1, 0, 0));

    // Measure the animation's own authored lateral velocity toward diveTarget for telemetry & capping.
    float animLatSpeed = 0.0f;
    bool groundedOrDone = false;
    const Anim *curAnim = goalie->GetCurrentAnim();
    if (curAnim && curAnim->anim) {
      const int fn = curAnim->frameNum;
      if (fn > 0 && fn < (int)curAnim->positions.size()) {
        Vector3 animVel = (curAnim->positions.at(fn) - curAnim->positions.at(fn - 1)).Get2D() * 100.0f;
        animLatSpeed = animVel.GetDotProduct(dir);
      }
      if (curAnim->functionType == e_FunctionType_Deflect) {
        Quaternion dummyRot;
        Vector3 rootPos;
        curAnim->anim->GetKeyFrame("player", fn, dummyRot, rootPos, false, true);
        const bool pastTouch = (curAnim->touchFrame > 0 && fn > curAnim->touchFrame + 10);
        const bool onTurf = (rootPos.coords[2] < -0.55f);
        groundedOrDone = pastTouch || onTurf;
      }
    }
    p.lastAnimLatSpeed = animLatSpeed;

    if (penaltyDiveDebug.driveMode == 1) continue; // Pure anim root motion: no external slide
    if (penaltyDiveDebug.stopDriveOnGround && groundedOrDone) continue;

    float desiredSpeed = penaltyDiveDebug.driveSpeed;
    if (penaltyDiveDebug.driveMode == 2) {
      // Velocity-capped assist: top up only the deficit above the clip's own lateral dive speed.
      desiredSpeed = std::max(0.0f, desiredSpeed - std::max(0.0f, animLatSpeed));
    }
    if (desiredSpeed <= 0.001f) continue;

    float step = desiredSpeed * 0.01f;
    if (step > dist) step = dist;
    goalie->OffsetPosition(dir * step);
    p.lastDriveSpeed = step * 100.0f;
    p.driveOffsetTotal += step;
  }
}

namespace {
float SegmentPointDist(const Vector3 &segA, const Vector3 &segB, const Vector3 &pt, Vector3 &closestOut) {
  Vector3 ab = segB - segA;
  const float lenSq = ab.GetDotProduct(ab);
  float u = 0.0f;
  if (lenSq > 1e-8f) {
    u = clamp((pt - segA).GetDotProduct(ab) / lenSq, 0.0f, 1.0f);
  }
  closestOut = segA + ab * u;
  return (pt - closestOut).GetLength();
}

float SegmentSegmentDist(const Vector3 &a0, const Vector3 &a1, const Vector3 &b0, const Vector3 &b1) {
  // Sample 5 points along limb segment a0..a1 against swept ball segment b0..b1 (fast & exact enough for 0.35m limbs).
  float best = 1e9f;
  Vector3 tmp;
  for (int i = 0; i <= 4; i++) {
    const float t = (float)i * 0.25f;
    Vector3 p = a0 + (a1 - a0) * t;
    const float d = SegmentPointDist(b0, b1, p, tmp);
    if (d < best) best = d;
  }
  return best;
}

bool TryGetNodePosRot(const NodeMap &nm, const char *name, Vector3 &posOut, Quaternion &rotOut) {
  auto it = nm.find(name);
  if (it == nm.end() || !it->second) return false;
  posOut = it->second->GetDerivedPosition();
  rotOut = it->second->GetDerivedRotation();
  return true;
}
} // namespace

void Match::TryPenaltyDiveSave() {
  // The diving keeper's body was driven at the zone; when the ball reaches the hand, punch it clear.
  // Geometry alone is unreliable for a fast penalty, so the save is resolved here. The ball must
  // reach the clip's aim point in 3D: the vertical part matters, so a low dive cannot save a ball
  // over its head, nor a high dive a ball at its feet.
  for (int t = 0; t < 2; t++) {
    PenaltyDefense &p = penaltyDefense[t];
    Player *goalie = teams[t]->GetGoalie();
    if (!goalie) continue;
    Vector3 ballPos = ball->Predict(0);
    const float ballSpeed = ball->GetMovement().GetLength();
    if (ballSpeed < 2.0f) continue;

    if (!penaltyDiveDebug.realContactSave) {
      if (!p.divePending) continue;
      if ((ballPos - p.diveClipTarget).GetLength() > penaltyKeeperSaveRadius) continue;
      // Deflect away from the defended goal and up a little; mark it as an accidental keeper touch.
      Vector3 away = (ballPos.Get2D() - Vector3(teams[t]->GetSide() * pitchHalfW, 0.0f, 0.0f)).GetNormalized(Vector3(-teams[t]->GetSide(), 0.0f, 0.0f));
      Vector3 punch = away * std::max(ballSpeed * 0.5f, 8.0f) + Vector3(0.0f, 0.0f, 2.0f);
      ball->Touch(punch);
      goalie->GetTeam()->SetLastTouchPlayer(goalie, e_TouchType_Accidental);
      p.divePending = false;
      p.saveResolved = true;
      p.lastSavePart = 1;
      continue;
    }

    // Real swept hand / body / foot contact save (no invisible 0.8m air sphere at diveClipTarget).
    if (p.saveResolved) continue;
    const bool liveWindow = p.divePending ||
                            (p.ballCrossValid && actualTime_ms <= p.diveUntil_ms);
    if (!liveWindow) continue;
    // Only check when ball is heading toward this team's goal (don't re-deflect an already cleared ball).
    const int goalSide = teams[t]->GetSide();
    if (ball->GetMovement().coords[0] * goalSide <= 0.5f) continue;

    const Vector3 segA = previousBallPos;
    const Vector3 segB = ballPos;
    const float scale = goalie->GetPlayerData()->GetHeight() / defaultPlayerHeight;
    const NodeMap &nm = goalie->GetNodeMap();

    Vector3 bodyPos, midPos, neckPos;
    Vector3 lSh, lEl, rSh, rEl;
    Vector3 lTh, lKn, lAn, rTh, rKn, rAn;
    Quaternion dummyQ, lElQ, rElQ, lAnQ, rAnQ;
    if (!TryGetNodePosRot(nm, "body", bodyPos, dummyQ) ||
        !TryGetNodePosRot(nm, "middle", midPos, dummyQ) ||
        !TryGetNodePosRot(nm, "left_shoulder", lSh, dummyQ) ||
        !TryGetNodePosRot(nm, "left_elbow", lEl, lElQ) ||
        !TryGetNodePosRot(nm, "right_shoulder", rSh, dummyQ) ||
        !TryGetNodePosRot(nm, "right_elbow", rEl, rElQ) ||
        !TryGetNodePosRot(nm, "left_thigh", lTh, dummyQ) ||
        !TryGetNodePosRot(nm, "left_knee", lKn, dummyQ) ||
        !TryGetNodePosRot(nm, "left_ankle", lAn, lAnQ) ||
        !TryGetNodePosRot(nm, "right_thigh", rTh, dummyQ) ||
        !TryGetNodePosRot(nm, "right_knee", rKn, dummyQ) ||
        !TryGetNodePosRot(nm, "right_ankle", rAn, rAnQ)) {
      continue;
    }
    TryGetNodePosRot(nm, "neck", neckPos, dummyQ);

    const Vector3 lPalm = lEl + lElQ * (Vector3(0.012f, -0.003f, -0.350f) * scale);
    const Vector3 rPalm = rEl + rElQ * (Vector3(-0.012f, -0.003f, -0.350f) * scale);
    const Vector3 lBoot = lAn + lAnQ * (Vector3(0.0f, -0.06f, -0.06f) * scale);
    const Vector3 rBoot = rAn + rAnQ * (Vector3(0.0f, -0.06f, -0.06f) * scale);

    int hitPart = 0; // 1 = hand, 2 = body, 3 = foot

    // 1) Hands / forearms (direct contact, plus reachable Arm-IK glove envelope when enabled)
    const float dLeftArm = SegmentSegmentDist(lEl, lPalm, segA, segB);
    const float dRightArm = SegmentSegmentDist(rEl, rPalm, segA, segB);
    if (std::min(dLeftArm, dRightArm) <= 0.25f) {
      hitPart = 1;
    } else if (penaltyDiveDebug.penaltyRealIk) {
      // Check if either arm's anatomical reach covers the ball on this crossing tick (matching GpfKeeperIk).
      Vector3 cL, cR;
      const float dShL = SegmentPointDist(segA, segB, lSh, cL);
      const float dShR = SegmentPointDist(segA, segB, rSh, cR);
      const float armReach = 0.68f * scale + 0.14f; // arm + ball radius + slight torso lean
      const float rawGapL = (cL - lPalm).GetLength();
      const float rawGapR = (cR - rPalm).GetLength();
      if ((dShL <= armReach && rawGapL <= 0.62f) || (dShR <= armReach && rawGapR <= 0.62f)) {
        hitPart = 1;
      }
    }

    // 2) Torso / head
    if (hitPart == 0) {
      const float dTorso = SegmentSegmentDist(bodyPos, midPos + (midPos - bodyPos) * 0.6f, segA, segB);
      Vector3 cNeck;
      const float dHead = SegmentPointDist(segA, segB, neckPos, cNeck);
      if (dTorso <= 0.28f || dHead <= 0.22f) {
        hitPart = 2;
      }
    }

    // 3) Legs / boots + mid-air trailing-leg Foot Save IK
    if (hitPart == 0) {
      const float dLeftLeg = SegmentSegmentDist(lKn, lBoot, segA, segB);
      const float dRightLeg = SegmentSegmentDist(rKn, rBoot, segA, segB);
      if (std::min(dLeftLeg, dRightLeg) <= 0.23f) {
        hitPart = 3;
      } else if (penaltyDiveDebug.footSaveIk && ballPos.coords[2] <= 1.25f) {
        Vector3 cFL, cFR;
        const float dHipL = SegmentPointDist(segA, segB, lTh, cFL);
        const float dHipR = SegmentPointDist(segA, segB, rTh, cFR);
        const float legReach = 0.88f * scale + 0.14f;
        const float rawFootGapL = (cFL - lBoot).GetLength();
        const float rawFootGapR = (cFR - rBoot).GetLength();
        if ((dHipL <= legReach && rawFootGapL <= 0.58f && cFL.coords[2] <= 1.25f) ||
            (dHipR <= legReach && rawFootGapR <= 0.58f && cFR.coords[2] <= 1.25f)) {
          hitPart = 3;
        }
      }
    }

    if (hitPart == 0) continue;

    Vector3 away = (ballPos.Get2D() - Vector3(goalSide * pitchHalfW, 0.0f, 0.0f)).GetNormalized(Vector3(-goalSide, 0.0f, 0.0f));
    const float zPop = (hitPart == 3) ? 3.2f : 2.0f;
    const float speedScale = (hitPart == 2) ? 0.35f : 0.50f;
    Vector3 punch = away * std::max(ballSpeed * speedScale, 7.5f) + Vector3(0.0f, 0.0f, zPop);
    ball->Touch(punch);
    goalie->GetTeam()->SetLastTouchPlayer(goalie, e_TouchType_Accidental);
    p.divePending = false;
    p.saveResolved = true;
    p.lastSavePart = hitPart;
  }
}

void Match::UpdateKeeperState() {
  for (int t = 0; t < 2; t++) {
    Player *goalie = teams[t]->GetGoalie();
    if (IsCppKeeperV2Active() && teamKeepers[t] && teamKeepers[t]->IsControllingActiveGk()) {
      // C++ KeeperV2Controller owns HOLDING_BALL / DISTRIBUTE / timeouts for this keeper.
      const bool holdsBall = (goalie && GetBallRetainer() == goalie);
      keeperStates[t] = holdsBall ? e_KeeperState_Hands : e_KeeperState_None;
      keeperCleanFootStart_ms[t] = 0;
      if (holdsBall && !IsShootoutActive() && teams[t]->GetHumanGamerCount() > 0 &&
          !teams[t]->IsHumanControlled(goalie->GetID())) {
        teams[t]->SelectPlayer(goalie);
        designatedPossessionPlayer = goalie;
      }
      continue;
    }
    if (!goalie || !IsInPlay() || IsInSetPiece()) {
      // The keeper layer is open-play only; set pieces have their own roles (#30, #29).
      keeperStates[t] = e_KeeperState_None;
      keeperCleanFootStart_ms[t] = 0;
      continue;
    }

    const bool applyRushOut =
        teams[t]->GetController() &&
        (teams[t]->GetController()->GetEndApplyKeeperRush_ms() > actualTime_ms);
    const bool oppHasBall = teams[abs(t - 1)]->HasPossession();

    // Track sustained clean foot possession by the goalkeeper (no opponent contesting nearby).
    // If the keeper cleanly intercepts during a rush-out and holds the ball calmly for >= 220 ms,
    // transfer control to him as an outfield player just like after a backpass.
    float closestOppToBall = 999.0f;
    {
      const Vector3 bPos = ball->Predict(0).Get2D();
      std::vector<Player*> opps;
      teams[abs(t - 1)]->GetActivePlayers(opps);
      for (Player *op : opps) {
        if (!op) continue;
        const float d = (op->GetPosition().Get2D() - bPos).GetLength();
        if (d < closestOppToBall) closestOppToBall = d;
      }
    }
    const bool cleanFootPossessionNow =
        (GetBallRetainer() == 0) &&
        (GetLastTouchPlayer() == goalie) &&
        goalie->HasUniquePossession() &&
        !oppHasBall &&
        (closestOppToBall > 3.2f);
    if (cleanFootPossessionNow) {
      if (keeperCleanFootStart_ms[t] == 0) {
        keeperCleanFootStart_ms[t] = actualTime_ms;
      }
    } else {
      keeperCleanFootStart_ms[t] = 0;
    }
    const bool cleanFootHeldLongEnough =
        cleanFootPossessionNow &&
        (actualTime_ms - keeperCleanFootStart_ms[t] >= 220u);

    switch (keeperStates[t]) {
      case e_KeeperState_None:
        // Caught it (Hands), or cleanly won / received the ball at his feet (Outfield).
        // During an active KeeperRush we never steal human control on a 1v1 duel flicker;
        // only transfer to Outfield once the keeper holds clean possession with space (>= 220 ms)
        // or after rush is released.
        if (GetBallRetainer() == goalie) {
          keeperStates[t] = e_KeeperState_Hands;
          keeperHandsStart_ms[t] = actualTime_ms;
          if (!IsShootoutActive() && teams[t]->GetHumanGamerCount() > 0 &&
              !teams[t]->IsHumanControlled(goalie->GetID())) {
            teams[t]->SelectPlayer(goalie);
            designatedPossessionPlayer = goalie;
          }
        } else if ((!applyRushOut && goalie->HasUniquePossession() &&
                    (GetLastTouchPlayer() == goalie || GetLastTouchTeamID() == t)) ||
                   cleanFootHeldLongEnough) {
          if (teams[t]->GetController()) {
            teams[t]->GetController()->CancelKeeperRush();
          }
          keeperStates[t] = e_KeeperState_Outfield;
          keeperDropStart_ms[t] = actualTime_ms;
          if (!IsShootoutActive() && teams[t]->GetHumanGamerCount() > 0 &&
              !teams[t]->IsHumanControlled(goalie->GetID())) {
            teams[t]->SelectPlayer(goalie);
            designatedPossessionPlayer = goalie;
          }
        }
        break;

      case e_KeeperState_Hands:
        if (GetBallRetainer() != goalie) {
          // Lost the ball (or released it): the keeper returns to goal under AI while control
          // flows to a field player (spec В§8.5, #32).
          keeperStates[t] = e_KeeperState_Returning;
          ReleaseKeeperControl(t);
        } else if (actualTime_ms - keeperHandsStart_ms[t] >= (unsigned long)keeperSixSecond_ms &&
                   goalie->GetCurrentFunctionType() != e_FunctionType_ShortPass &&
                   goalie->GetCurrentFunctionType() != e_FunctionType_HighPass) {
          // Six seconds are up: the keeper puts the ball down at his feet and carries on as a
          // field player (Hands -> Outfield) instead of hoofing it away (spec В§8.6, #32).
          KeeperDropToFeet(t);
        }
        break;

      case e_KeeperState_Outfield:
        if (GetBallRetainer() == goalie) { // collected it
          keeperStates[t] = e_KeeperState_Hands;
          keeperHandsStart_ms[t] = actualTime_ms;
        } else if (applyRushOut || oppHasBall) {
          // Opponent won/contested the ball or user resumed KeeperRush: immediately release
          // human control off the keeper so he stays under AI sweeper control.
          keeperStates[t] = e_KeeperState_Returning;
          ReleaseKeeperControl(t);
        } else if (!goalie->HasPossession() &&
                   actualTime_ms - keeperDropStart_ms[t] > (unsigned long)keeperDropGrace_ms) {
          // Keep Outfield control if a lobbed backpass is still bouncing right at the keeper's feet.
          const float gkBallDist = (ball->Predict(0).Get2D() - goalie->GetPosition().Get2D()).GetLength();
          const bool bouncingAtFeet =
              (GetLastTouchTeamID() == t && gkBallDist < 2.2f && ball->GetMovement().GetLength() < 4.5f);
          if (!bouncingAtFeet) {
            // Passed, shot, cleared or lost the ball as a field player: run back to goal (spec В§8.5).
            // The grace lets a just-dropped ball fall from the hands to the feet first.
            keeperStates[t] = e_KeeperState_Returning;
            ReleaseKeeperControl(t);
          }
        } else if (goalie->HasUniquePossession() && !IsShootoutActive() && teams[t]->GetHumanGamerCount() > 0 &&
                   !teams[t]->IsHumanControlled(goalie->GetID())) {
          teams[t]->SelectPlayer(goalie);
          designatedPossessionPlayer = goalie;
        }
        break;

      case e_KeeperState_Returning:
        if (GetBallRetainer() == goalie) {
          keeperStates[t] = e_KeeperState_Hands;
          keeperHandsStart_ms[t] = actualTime_ms;
          if (!IsShootoutActive() && teams[t]->GetHumanGamerCount() > 0 &&
              !teams[t]->IsHumanControlled(goalie->GetID())) {
            teams[t]->SelectPlayer(goalie);
            designatedPossessionPlayer = goalie;
          }
          break;
        }
        if (cleanFootHeldLongEnough) {
          if (teams[t]->GetController()) {
            teams[t]->GetController()->CancelKeeperRush();
          }
          keeperStates[t] = e_KeeperState_Outfield;
          keeperDropStart_ms[t] = actualTime_ms;
          if (!IsShootoutActive() && teams[t]->GetHumanGamerCount() > 0 &&
              !teams[t]->IsHumanControlled(goalie->GetID())) {
            teams[t]->SelectPlayer(goalie);
            designatedPossessionPlayer = goalie;
          }
          break;
        }
        // Keep the returning keeper under AI: a manual Switch must not re-grab him (spec В§8.5).
        ReleaseKeeperControl(t);
        {
          Vector3 clamped = keeperlogic::ClampToBox(goalie->GetPosition(), teams[t]->GetSide(),
                                                    keeperBoxDepth, keeperBoxHalfWidth);
          // Back inside his own box and off the ball: hand him back to the AI.
          if ((goalie->GetPosition() - clamped).GetLength() < keeperBoxEpsilon && GetBallRetainer() != goalie)
            keeperStates[t] = e_KeeperState_None;
        }
        break;
    }
  }
}

Player *Match::GetNearestOutfieldPlayer(int teamID, const Vector3 &position) {
  Player *best = 0;
  float bestDistance = 1e9f;
  std::vector<Player*> players;
  teams[teamID]->GetActivePlayers(players);
  for (unsigned int i = 0; i < players.size(); i++) {
    if (players.at(i)->GetFormationEntry().role == e_PlayerRole_GK) continue;
    float distance = (players.at(i)->GetPosition().Get2D() - position.Get2D()).GetLength();
    if (distance < bestDistance) {
      bestDistance = distance;
      best = players.at(i);
    }
  }
  return best;
}

void Match::ReleaseKeeperControl(int teamID) {
  Player *goalie = teams[teamID]->GetGoalie();
  if (!goalie || !teams[teamID]->IsHumanControlled(goalie->GetID())) return;

  // Prefer the teammate with possession; otherwise the nearest outfield player to the ball. The
  // normal auto-switch does not fire on a loose ball, so without this the human would keep steering
  // the returning keeper instead of the field.
  Player *target = teams[teamID]->GetDesignatedTeamPossessionPlayer();
  if (!target || target == goalie || target->GetFormationEntry().role == e_PlayerRole_GK)
    target = GetNearestOutfieldPlayer(teamID, ball->Predict(0).Get2D());
  if (target) teams[teamID]->SelectPlayer(target);
}

void Match::KeeperDropToFeet(int teamID) {
  // Put the ball down: release the retain and let it drop from the hands to the keeper's feet under
  // gravity. Outfield carries him on as a field player; the grace keeps him there while it falls.
  SetBallRetainer(0);
  ball->Touch(Vector3(0));
  keeperStates[teamID] = e_KeeperState_Outfield;
  keeperDropStart_ms[teamID] = actualTime_ms;
}

void Match::CheckHumanoidCollisions() {
  std::vector<Player*> players;

  GetTeam(0)->GetActivePlayers(players);
  GetTeam(1)->GetActivePlayers(players);

  // outer vectors index == players[] index
  std::vector < std::vector<PlayerBounce> > playerBounces;

  // insert an empty entry for every player
  for (unsigned int i1 = 0; i1 < players.size(); i1++) {
    std::vector<PlayerBounce> bounce;
    playerBounces.push_back(bounce);
  }

  // check each combination of humanoids once
  for (unsigned int i1 = 0; i1 < players.size() - 1; i1++) {
    for (unsigned int i2 = i1 + 1; i2 < players.size(); i2++) {
      Vector3 tripVec1, tripVec2;
      CheckHumanoidCollision(players.at(i1), players.at(i2), playerBounces.at(i1), playerBounces.at(i2));
    }
  }

  // do bouncy magic
  for (unsigned int i1 = 0; i1 < players.size(); i1++) {

    float totalForce = 0.0f;

    //if (playerBounces.at(i1).size() > 0) printf("  player %i.. ", players.at(i1)->GetID());

    for (unsigned int i2 = 0; i2 < playerBounces.at(i1).size(); i2++) {

      const PlayerBounce &bounce = playerBounces.at(i1).at(i2);
      totalForce += bounce.force;

    }

    if (totalForce > 0.0f) {

      //if (playerBounces.at(i1).size() > 0) printf("%f, %f; ", totalBias, multiplier);

      Vector3 bounceVec;
      for (unsigned int i2 = 0; i2 < playerBounces.at(i1).size(); i2++) {

        const PlayerBounce &bounce = playerBounces.at(i1).at(i2);
        bounceVec += (bounce.opp->GetMovement() - players.at(i1)->GetMovement()) * bounce.force * (bounce.force / totalForce);

        // //SetGreenDebugPilon(bounce.opp->GetPosition() + bounce.opp->GetMovement());
        // if (players.at(i1)->GetTeamID() == 0) {
        //   SetRedDebugPilon(players.at(i1)->GetPosition() + players.at(i1)->GetMovement());
        // } else {
        //   SetGreenDebugPilon(players.at(i1)->GetPosition() + players.at(i1)->GetMovement());
        // }

      }

      //if (playerBounces.at(i1).size() > 0) printf("\n");
      // okay, accumulated all, now distribute them in normalized fashion
      bounceVec.coords[2] = 0.0f;
      players.at(i1)->OffsetPosition(bounceVec * 0.01f * 1.0f);
      //printf("moving player %i\n", i1);
    }

  }

}

void Match::CheckHumanoidCollision(Player *p1, Player *p2, std::vector<PlayerBounce> &p1Bounce, std::vector<PlayerBounce> &p2Bounce) {
  float distanceFactor = 0.72f;
  float bouncePlayerRadius = 0.5f * distanceFactor;
  float similarPlayerRadius = 0.8f * distanceFactor;
  float similarExp = 0.2f;//0.8f;
  float similarForceFactor = 0.25f; // 0.5f would be the full effect

  Vector3 p1pos = p1->GetPosition();
  Vector3 p2pos = p2->GetPosition();

  float distance = (p1pos - p2pos).GetLength();

  Vector3 p1movement = p1->GetMovement();
  Vector3 p2movement = p2->GetMovement();
  assert(p1movement.coords[2] == 0.0f);
  assert(p2movement.coords[2] == 0.0f);

  float bounceBias = 0.0f;
  Vector3 bounceVec;
  float p1backFacing = 0.5f;
  float p2backFacing = 0.5f;

  if (distance < bouncePlayerRadius * 2.0f ||
      distance < (bouncePlayerRadius + similarPlayerRadius) * 2.0f) {

    bounceVec = (p1pos - p2pos).GetNormalized(Vector3(0, -1, 0));

/*
    // skew a bit so the bounce is mostly sideways from possession player - this way, players are more likely to walk side by side in ball battles instead of behind each other
    if (p1 == GetDesignatedPossessionPlayer() || p2 == GetDesignatedPossessionPlayer()) {
      //radian angle = GetDesignatedPossessionPlayer()->GetDirectionVec().GetAngle2D();
      radian angle = GetBall()->GetMovement().Get2D().GetNormalized(GetDesignatedPossessionPlayer()->GetDirectionVec()).GetAngle2D();
      bounceVec.Rotate2D(-angle);
      bounceVec.coords[0] *= 0.5f;
      bounceVec.Rotate2D(angle);
      bounceVec.Normalize();
    }
*/

    // back facing
    Vector3 p1facing = p1->GetDirectionVec().GetRotated2D(p1->GetRelBodyAngle() * 0.7f);
    Vector3 p2facing = p2->GetDirectionVec().GetRotated2D(p2->GetRelBodyAngle() * 0.7f);
    p1backFacing = clamp(p1facing.GetDotProduct( bounceVec) * 0.5f + 0.5f, 0.0f, 1.0f); // 0 .. 1 == worst .. best
    p2backFacing = clamp(p2facing.GetDotProduct(-bounceVec) * 0.5f + 0.5f, 0.0f, 1.0f);

    if (distance < bouncePlayerRadius * 2.0f) {

      bounceBias += p1backFacing * 0.8f;
      bounceBias -= p2backFacing * 0.8f;

      // velocity, faster is worse
      float p1velocity = p1->GetFloatVelocity();
      float p2velocity = p2->GetFloatVelocity();
      bounceBias -= clamp(((p1velocity - p2velocity) / sprintVelocity) * 0.2f, -0.2f, 0.2f);

      if (p1->TouchPending() && p1->GetCurrentFunctionType() == e_FunctionType_Interfere) bounceBias += 0.1f + 0.4f * p1->GetStat("technical_standingtackle");
      if (p1->TouchPending() && p1->GetCurrentFunctionType() == e_FunctionType_Sliding)   bounceBias += 0.1f + 0.4f * p1->GetStat("technical_slidingtackle");
      if (p2->TouchPending() && p2->GetCurrentFunctionType() == e_FunctionType_Interfere) bounceBias -= 0.1f + 0.4f * p2->GetStat("technical_standingtackle");
      if (p2->TouchPending() && p2->GetCurrentFunctionType() == e_FunctionType_Sliding)   bounceBias -= 0.1f + 0.4f * p2->GetStat("technical_slidingtackle");

      // problem is, once possession is lost (usually directly after ball is touched), bias may turn around the other way. (well, maybe that's not a problem. dunno.)
      // if (p1->HasPossession() == true) bounceBias -= 0.3f;
      // if (p2->HasPossession() == true) bounceBias += 0.3f;

      if (p1 == GetDesignatedPossessionPlayer()) bounceBias += 0.4f;
      if (p2 == GetDesignatedPossessionPlayer()) bounceBias -= 0.4f;

      // closest to ball
      if (p1 == p1->GetTeam()->GetDesignatedTeamPossessionPlayer() &&
          p2 == p2->GetTeam()->GetDesignatedTeamPossessionPlayer()) {
        float p1BallDistance = (GetBall()->Predict(10).Get2D() - p1->GetPosition()).GetLength();
        float p2BallDistance = (GetBall()->Predict(10).Get2D() - p2->GetPosition()).GetLength();
        float ballDistanceDiffFactor = clamp(std::min(p2BallDistance, 1.2f) - std::min(p1BallDistance, 1.2f), -0.6f, 0.6f) * 1.0f; // std::min is cap so difference won't matter if ball is far away (so only used in battles about the ball)
        bounceBias += ballDistanceDiffFactor;
      }

      bounceBias += p1->GetStat("physical_balance") * 1.0f;
      bounceBias -= p2->GetStat("physical_balance") * 1.0f;

      bounceBias = clamp(bounceBias, -1.0f, 1.0f);
      bounceBias *= 0.5f;

      // convert bounceBias to 0 .. 1 instead of -1 .. 1
      float bounceBias0to1 = bounceBias * 0.5f + 0.5f;
      //bounceBias0to1 = curve(bounceBias0to1, 0.5f); // more binary

      Vector3 offset1 = (p1pos - p2pos).GetNormalized(0) * (bouncePlayerRadius - distance * 0.5f) * (1.0f - bounceBias0to1) * 2.0f;
      Vector3 offset2 = (p2pos - p1pos).GetNormalized(0) * (bouncePlayerRadius - distance * 0.5f) * bounceBias0to1 * 2.0f;

      // slow down on contact
      /*
      Vector3 averageMomentum = (p1movement + p2movement) * 0.5f;
      offset1 -= averageMomentum * 0.001f;
      offset2 -= averageMomentum * 0.001f;
      */

      // make players snap to the side of opponents (rather, just a bit in front of them too)
      // todo: make less binary, and more based on stats. maybe make this whole push/pull thing a separate system?

      if (GetDesignatedPossessionPlayer() == p2 && p2->HasPossession()) {
        Vector3 p2_leftside = p2pos + p2->GetDirectionVec().GetRotated2D(0.3f * pi) * bouncePlayerRadius * 2;
        Vector3 p2_rightside = p2pos + p2->GetDirectionVec().GetRotated2D(-0.3f * pi) * bouncePlayerRadius * 2;
        float p1_to_p2_left = (p1pos - p2_leftside).GetLength();
        float p1_to_p2_right = (p1pos - p2_rightside).GetLength();
        Vector3 p2side = p1_to_p2_left < p1_to_p2_right ? p2_leftside : p2_rightside;
        // SetYellowDebugPilon(p2side);
        offset1 += (p2side - p1pos).GetNormalizedMax(0.01f) * p1->GetStat("physical_balance") * 0.3f;
      }

      else if (GetDesignatedPossessionPlayer() == p1 && p1->HasPossession()) {
        Vector3 p1_leftside = p1pos + p1->GetDirectionVec().GetRotated2D(0.3f * pi) * bouncePlayerRadius * 2;
        Vector3 p1_rightside = p1pos + p1->GetDirectionVec().GetRotated2D(-0.3f * pi) * bouncePlayerRadius * 2;
        float p2_to_p1_left = (p2pos - p1_leftside).GetLength();
        float p2_to_p1_right = (p2pos - p1_rightside).GetLength();
        Vector3 p1side = p2_to_p1_left < p2_to_p1_right ? p1_leftside : p1_rightside;
        // SetRedDebugPilon(p1side);
        offset2 += (p1side - p2pos).GetNormalizedMax(0.01f) * p2->GetStat("physical_balance") * 0.3f;
      }

      // can not bump faster than sprint
      offset1.coords[2] = 0.0f;
      offset2.coords[2] = 0.0f;
      offset1.NormalizeMax(sprintVelocity * 0.01f);
      offset2.NormalizeMax(sprintVelocity * 0.01f);


      p1->OffsetPosition(offset1);
      p2->OffsetPosition(offset2);
    }


    // take over each others movement a bit (precalc phase)

    float similarBias = 0.0f;

    if (similarForceFactor > 0.0f && distance < (bouncePlayerRadius + similarPlayerRadius) * 2.0f) {
      float shellDistance = std::max(0.0f, distance - bouncePlayerRadius * 2.0f);

      bool verbose = false;
      if ((p1->GetDebug() || p2->GetDebug()) && verbose) printf("similarbias: ");

      similarBias += p1backFacing * 0.8f;
      similarBias -= p2backFacing * 0.8f;

      // velocity, faster is worse
      float p1velocity = p1->GetFloatVelocity();
      float p2velocity = p2->GetFloatVelocity();
      similarBias -= clamp(((p1velocity - p2velocity) / sprintVelocity) * 0.2f, -0.2f, 0.2f);

      if ((p1->GetDebug() || p2->GetDebug()) && verbose) printf("backfacing: %f; ", similarBias);

      if (p1 == GetDesignatedPossessionPlayer()) similarBias += 0.6f;
      if (p2 == GetDesignatedPossessionPlayer()) similarBias -= 0.6f;

      if ((p1->GetDebug() || p2->GetDebug()) && verbose) printf("designated: %f; ", similarBias);

      // closest to ball
      if (p1 == p1->GetTeam()->GetDesignatedTeamPossessionPlayer() &&
          p2 == p2->GetTeam()->GetDesignatedTeamPossessionPlayer()) {
        float p1BallDistance = (GetBall()->Predict(10).Get2D() - p1->GetPosition()).GetLength();
        float p2BallDistance = (GetBall()->Predict(10).Get2D() - p2->GetPosition()).GetLength();
        float ballDistanceDiffFactor = clamp(std::min(p2BallDistance, 1.2f) - std::min(p1BallDistance, 1.2f), -0.6f, 0.6f) * 1.0f; // std::min is cap so difference won't matter if ball is far away (so only used in battles about the ball)
        similarBias += ballDistanceDiffFactor;
      }

      if ((p1->GetDebug() || p2->GetDebug()) && verbose) printf("ball closeness: %f; ", similarBias);

      similarBias += p1->GetStat("physical_balance") * 1.0f;
      similarBias -= p2->GetStat("physical_balance") * 1.0f;

      if ((p1->GetDebug() || p2->GetDebug()) && verbose) printf("balance stat: %f; ", similarBias);

      similarBias = clamp(similarBias, -1.0f, 1.0f);
      similarBias *= 0.9f;

      if ((p1->GetDebug() || p2->GetDebug()) && verbose) printf("result: %f\n", similarBias);

      float similarForce = clamp(1.0f - (shellDistance / (similarPlayerRadius * 2.0f)), 0.0f, 1.0f);
      similarForce = pow(similarForce, similarExp);
      similarForce *= similarForceFactor;

      assert(similarForce >= 0.0f && similarForce <= 1.0f);

      float similarBias0to1 = similarBias * 0.5f + 0.5f;


      PlayerBounce player1Bounce;
      player1Bounce.opp = p2;
      player1Bounce.force = similarForce * (1.0f - similarBias0to1);
      p1Bounce.push_back(player1Bounce);

      PlayerBounce player2Bounce;
      player2Bounce.opp = p1;
      player2Bounce.force = similarForce * similarBias0to1;
      p2Bounce.push_back(player2Bounce);
    }


    // u b trippin?

    if (distance < bouncePlayerRadius * 2.0f) {

      bool verbose = false;
      if ((p1->GetDebug() || p2->GetDebug()) && verbose) printf("trip sensitivity: ");

      float p1sensitivity = 0.0f;
      float p2sensitivity = 0.0f;

      p1sensitivity += (1.0f - p1backFacing) * 1.0f;
      p2sensitivity += (1.0f - p2backFacing) * 1.0f;

      if ((p1->GetDebug() || p2->GetDebug()) && verbose) printf("backfacing: %f - %f; ", p1sensitivity, p2sensitivity);

      // velocity, faster is worse
      float p1velocity = p1->GetFloatVelocity();
      float p2velocity = p2->GetFloatVelocity();
      p1sensitivity += NormalizedClamp(p1velocity, idleVelocity, sprintVelocity) * 1.0f;
      p2sensitivity += NormalizedClamp(p2velocity, idleVelocity, sprintVelocity) * 1.0f;

      if ((p1->GetDebug() || p2->GetDebug()) && verbose) printf("velocity: %f - %f; ", p1sensitivity, p2sensitivity);

      if (p1->HasBestPossession() == true) p1sensitivity += 1.0f;
      if (p2->HasBestPossession() == true) p2sensitivity += 1.0f;

      if ((p1->GetDebug() || p2->GetDebug()) && verbose) printf("haspossession: %f - %f; ", p1sensitivity, p2sensitivity);

      float balanceWeight = 3.0f;
      p1sensitivity += (1.0f - p1->GetStat("physical_balance") * 1.0f) * balanceWeight;
      p2sensitivity += (1.0f - p2->GetStat("physical_balance") * 1.0f) * balanceWeight;

      if ((p1->GetDebug() || p2->GetDebug()) && verbose) printf("balance: %f - %f; ", p1sensitivity, p2sensitivity);

      p1sensitivity += clamp(p1->GetDecayingPositionOffsetLength() * 10.0f, 0.0f, 1.0f);
      p2sensitivity += clamp(p2->GetDecayingPositionOffsetLength() * 10.0f, 0.0f, 1.0f);

      if ((p1->GetDebug() || p2->GetDebug()) && verbose) printf("decposoffset: %f - %f", p1sensitivity, p2sensitivity);

      // penetration
      float penetrationWeight = 6.0f;
      float penetration = ( (p1->GetPosition() + p1->GetMovement() * 0.03f) - (p2->GetPosition() + p2->GetMovement() * 0.03f) ).GetLength();
      //if (p1->GetDebug() || p2->GetDebug()) printf("penetration: %f\n", pow(1.0f - NormalizedClamp(penetration, 0.0f, bouncePlayerRadius * 2.0f), 0.4f));
      p1sensitivity += pow(1.0f - NormalizedClamp(penetration, 0.0f, bouncePlayerRadius * 2.0f), 0.4f) * penetrationWeight;
      p2sensitivity += pow(1.0f - NormalizedClamp(penetration, 0.0f, bouncePlayerRadius * 2.0f), 0.4f) * penetrationWeight;

      if ((p1->GetDebug() || p2->GetDebug()) && verbose) printf("penetration: %f - %f\n", p1sensitivity, p2sensitivity);

      // ball proximity (usually means: stability is less because we sacrifice balance to control the ball)
      float p1BallDistance = (GetBall()->Predict(10).Get2D() - p1->GetPosition()).GetLength();
      float p2BallDistance = (GetBall()->Predict(10).Get2D() - p2->GetPosition()).GetLength();
      p1sensitivity += 1.0f - NormalizedClamp(p1BallDistance, 0.0f, 0.7f);
      p2sensitivity += 1.0f - NormalizedClamp(p2BallDistance, 0.0f, 0.7f);

      if ((p1->GetDebug() || p2->GetDebug()) && verbose) printf("ball proximity: %f - %f\n", p1sensitivity, p2sensitivity);

      // divided by elements active
      p1sensitivity /= 5.0f + balanceWeight + penetrationWeight;
      p2sensitivity /= 5.0f + balanceWeight + penetrationWeight;

      float trip0threshold = 0.38f;
      float trip1threshold = 0.48f;
      float trip2threshold = 0.58f;

      if (p1sensitivity > trip0threshold) {
        int tripType = 0;
        if (p1sensitivity > trip1threshold) tripType = 1;
        if (p1sensitivity > trip2threshold) tripType = 2;
        if (tripType > 0) {
          p1->TripMe((p1->GetMovement() * 0.1f + p2->GetMovement() * 0.06f + bounceVec * 1.0f).GetNormalized(bounceVec), tripType);
          referee->TripNotice(p1, p2, tripType);
        }
      }
      if (p2sensitivity > trip0threshold) {
        int tripType = 0;
        if (p2sensitivity > trip1threshold) tripType = 1;
        if (p2sensitivity > trip2threshold) tripType = 2;
        if (tripType > 0) {
          p2->TripMe((p2->GetMovement() * 0.1f + p1->GetMovement() * 0.06f - bounceVec * 1.0f).GetNormalized(-bounceVec), tripType);
          referee->TripNotice(p2, p1, tripType);
        }
      }

    } // within either bump, similar or trip range

  }


  // check for tackling collisions

  int tackle = 0;
  if ((p1->GetCurrentFunctionType() == e_FunctionType_Sliding || p1->GetCurrentFunctionType() == e_FunctionType_Interfere) && p1->GetFrameNum() > 5 && p1->GetFrameNum() < 28) tackle += 1;
  if ((p2->GetCurrentFunctionType() == e_FunctionType_Sliding || p2->GetCurrentFunctionType() == e_FunctionType_Interfere) && p2->GetFrameNum() > 5 && p2->GetFrameNum() < 28) tackle += 2;
  if (distance < 2.0f && tackle > 0 && tackle < 3) { // if tackle is 3, ignore both
    std::list < blunted::IntrusivePtr<Geometry> > tacklerObjectList;
    std::list < blunted::IntrusivePtr<Geometry> > victimObjectList;
    /*
    if (tackle == 0) { // todo: this way, p1 would have an advantage
      if (p1->GetCurrentFunctionType() == e_FunctionType_Trap ||
          p1->GetCurrentFunctionType() == e_FunctionType_ShortPass ||
          p1->GetCurrentFunctionType() == e_FunctionType_LongPass ||
          p1->GetCurrentFunctionType() == e_FunctionType_HighPass ||
          p1->GetCurrentFunctionType() == e_FunctionType_Shot ||
          p1->GetCurrentFunctionType() == e_FunctionType_Interfere) {
        p1->GetHumanoidNode()->GetObjects(e_ObjectType_Geometry, tacklerObjectList);
        p2->GetHumanoidNode()->GetObjects(e_ObjectType_Geometry, victimObjectList);
        p1action = true;
      }
      else if (p2->GetCurrentFunctionType() == e_FunctionType_Trap ||
               p2->GetCurrentFunctionType() == e_FunctionType_ShortPass ||
               p2->GetCurrentFunctionType() == e_FunctionType_LongPass ||
               p2->GetCurrentFunctionType() == e_FunctionType_HighPass ||
               p2->GetCurrentFunctionType() == e_FunctionType_Shot ||
               p2->GetCurrentFunctionType() == e_FunctionType_Interfere) {
        p2->GetHumanoidNode()->GetObjects(e_ObjectType_Geometry, tacklerObjectList);
        p1->GetHumanoidNode()->GetObjects(e_ObjectType_Geometry, victimObjectList);
        p2action = true;
      }
    }
    */
    if (tackle == 1) {
      p1->GetHumanoidNode()->GetObjects(e_ObjectType_Geometry, tacklerObjectList);
      p2->GetHumanoidNode()->GetObjects(e_ObjectType_Geometry, victimObjectList);
    }
    if (tackle == 2) {
      p2->GetHumanoidNode()->GetObjects(e_ObjectType_Geometry, tacklerObjectList);
      p1->GetHumanoidNode()->GetObjects(e_ObjectType_Geometry, victimObjectList);
    }

    // iterate through all body parts of tackler
    std::list < blunted::IntrusivePtr<Geometry> >::iterator objIter = tacklerObjectList.begin();
    while (objIter != tacklerObjectList.end()) {

      AABB objAABB = (*objIter)->GetAABB();

      // make a tad smaller: AABBs are usually too large.
      objAABB.minxyz += 0.1f;
      objAABB.maxxyz -= 0.1f;

      std::list < blunted::IntrusivePtr<Geometry> >::iterator victimIter = victimObjectList.begin();
      while (victimIter != victimObjectList.end()) {

        std::string bodyPartName = (*victimIter)->GetName();
        if (bodyPartName.compare("left_foot") == 0 || bodyPartName.compare("right_foot") == 0 ||
            bodyPartName.compare("left_lowerleg") == 0 || bodyPartName.compare("right_lowerleg") == 0
            /*bodyPartName == "left_upperleg" || bodyPartName == "right_upperleg"*/) {
          if (objAABB.Intersects((*victimIter)->GetAABB())) {
            //printf("HIT: %s hits %s\n", (*objIter)->GetName().c_str(), (*victimIter)->GetName().c_str());

            if (tackle == 1) {
              if (p1->GetFrameNum() > 10 && p1->GetFrameNum() < p1->GetFrameCount() - 6) {
                Vector3 tripVec = p2->GetDirectionVec();
                int tripType = 3; // sliding
                if (p1->GetCurrentFunctionType() == e_FunctionType_Interfere) tripType = 1; // was 2
                p2->TripMe(tripVec, tripType);
                referee->TripNotice(p2, p1, tripType);
              }
            }
            if (tackle == 2) {
              if (p2->GetFrameNum() > 10 && p2->GetFrameNum() < p2->GetFrameCount() - 6) {
                Vector3 tripVec = p1->GetDirectionVec();
                int tripType = 3; // sliding
                if (p2->GetCurrentFunctionType() == e_FunctionType_Interfere) tripType = 1; // was 2
                p1->TripMe(tripVec, tripType);
                referee->TripNotice(p1, p2, tripType);
              }
            }
            break;
          }
        }

        victimIter++;
      }

      objIter++;
    }
  }

}

void Match::CheckBallCollisions() {

  // todo: rewrite this function, this SHIT is UNREADABLE!!!111 olololololo

  //printf("%i - %i hihi\n", actualTime_ms, lastBodyBallCollisionTime_ms + 150);
  if (actualTime_ms <= lastBodyBallCollisionTime_ms + 150) return;

  std::vector<Player*> players;
  GetTeam(0)->GetActivePlayers(players);
  GetTeam(1)->GetActivePlayers(players);

  std::list < blunted::IntrusivePtr<Geometry> > objectList;
  Vector3 bounceVec;
  float bias = 0.0;
  int bounceCount = 0; // this shit is shit, average properly in combination with bias or something like that

  //printf("lasttouchbias: %f, isnul?: %s\n", GetLastTouchBias(200), GetLastTouchBias(200) == 0.0f ? "true" : "false");
  for (int i = 0; i < (signed int)players.size(); i++) {

    // C++ KeeperV2Controller owns swept 14-bone capsule contact — skip BallBodyCollider to prevent double bounce.
    if (IsPlayerControlledByKeeperV2(players[i])) {
      continue;
    }

    bool biggestRatio = false;
    int teamID = players[i]->GetTeam()->GetID();

    int touchTimeThreshold_ms = 200;//700;
    float oppLastTouchBias = GetTeam(abs(teamID - 1))->GetLastTouchBias(touchTimeThreshold_ms);
    float lastTouchBias = players[i]->GetLastTouchBias(touchTimeThreshold_ms);
    float oppLastTouchBiasLong = GetTeam(abs(teamID - 1))->GetLastTouchBias(1600);

    // The free-kick wall (#34) deliberately stands in the shot line: let it block even after the
    // shooter's short touch-bias window has expired (the ball flies ~9.15 m, often longer than the
    // 200 ms window), otherwise every shot sails through the wall.
    bool freeKickWallBlock = players[i]->GetTeam()->GetController()->IsFreeKickWallBlocking(players[i]);

    if (freeKickWallBlock || (lastTouchBias <= 0.01f && oppLastTouchBias > 0.01f/* && ballTowardsPlayer*/)) { // cannot collide if opp didn't recently touch ball (we would be able to predict ball by then), or if player itself already did (to overcome the 'perpetuum collision' problem, and to allow for 'controlled ball collisions' in humanoid class)

      bool collisionAnim = false;
      // Special is included so the free-kick wall still blocks while it plays the forced jump clip
      // (#34): the jump is a game-functiontype-Special command, and without this the ball would pass
      // through the wall exactly when it arrives.
      if (players[i]->GetCurrentFunctionType() == e_FunctionType_Movement || players[i]->GetCurrentFunctionType() == e_FunctionType_Trip || players[i]->GetCurrentFunctionType() == e_FunctionType_Sliding || players[i]->GetCurrentFunctionType() == e_FunctionType_Interfere || players[i]->GetCurrentFunctionType() == e_FunctionType_Deflect || players[i]->GetCurrentFunctionType() == e_FunctionType_Special) collisionAnim = true;
      bool onlyWhenDirectionChangedUnexpectedly = false;
      if (players[i]->GetCurrentFunctionType() == e_FunctionType_Interfere || players[i]->GetCurrentFunctionType() == e_FunctionType_Deflect) onlyWhenDirectionChangedUnexpectedly = true;

      bool directionChangedUnexpectedly = false;
      if (onlyWhenDirectionChangedUnexpectedly) {
        // For an active deflect/catch animation, compare against the mental image from when the
        // animation started (frameNum * 10), not before the shot (+ reactionTime_ms) — otherwise
        // close-range shots look "unexpected" and bounce off the keeper's shins before touchFrame.
        const int lookback_ms = (players[i]->GetCurrentFunctionType() == e_FunctionType_Deflect)
            ? (players[i]->GetFrameNum() * 10)
            : (players[i]->GetController()->GetReactionTime_ms() + players[i]->GetFrameNum() * 10);
        float unexpectedDistance = (GetMentalImage(lookback_ms)->GetBallPrediction(1000) - GetBall()->Predict(1000)).GetLength();
        if (unexpectedDistance > 0.5f) directionChangedUnexpectedly = true;
      }
      // todo: this is the temp workaround version
      //if (onlyWhenDirectionChangedUnexpectedly) directionChangedUnexpectedly = true;

      if (Verbose()) if (players[i]->GetCurrentFunctionType() == e_FunctionType_Deflect) {
        printf("onlyWhenDirectionChangedUnexpectedly: %i, directionChangedUnexpectedly: %i\n", onlyWhenDirectionChangedUnexpectedly, directionChangedUnexpectedly);
      }

      if (collisionAnim && (freeKickWallBlock || !players[i]->HasUniquePossession()) && (onlyWhenDirectionChangedUnexpectedly == directionChangedUnexpectedly)) {

        float boundingBoxSizeOffset = -0.1f; // fake a big AABB for more blocking fun, or a small one for less bouncy bounce
        if (!players[i]->HasPossession()) boundingBoxSizeOffset += 0.03f; else
                                          boundingBoxSizeOffset -= 0.03f;

        if (players[i]->GetCurrentFunctionType() == e_FunctionType_Sliding || players[i]->GetCurrentFunctionType() == e_FunctionType_Interfere) {
          boundingBoxSizeOffset += 0.1f;
        }
        if (players[i]->GetCurrentFunctionType() == e_FunctionType_Deflect) {
          boundingBoxSizeOffset += 0.2f * GetGoalkeeperSkill();
        }
        // On lower difficulties, don't inflate CPU defender shot-block hitboxes artificially.
        const bool isCpuDefender = !freeKickWallBlock && (players[i]->GetTeam()->GetHumanGamerCount() == 0);
        const float cpuDiff = clamp(matchDifficulty, 0.0f, 1.0f);
        if (isCpuDefender && cpuDiff < 0.75f && ball->GetMovement().GetLength() > 13.5f) {
          boundingBoxSizeOffset -= (0.75f - cpuDiff) * 0.08f;
        }

        if (((players[i]->GetPosition() + Vector3(0, 0, 0.8f)) - ball->Predict(0)).GetLength() < 2.5f) { // premature optimization is the root of all evil :D
          players[i]->GetHumanoidNode()->GetObjects(e_ObjectType_Geometry, objectList);

          std::list < blunted::IntrusivePtr<Geometry> >::iterator objIter = objectList.begin();
          while (objIter != objectList.end()) {

            AABB objAABB = (*objIter)->GetAABB();
            float ballRadius = 0.11f + boundingBoxSizeOffset;
            if (objAABB.Intersects(ball->Predict(0), ballRadius)) {
              if (Verbose()) printf("HIT: %s\n", (*objIter)->GetName().c_str());

              const bool allowControlledBlock = !(isCpuDefender && cpuDiff < 0.70f && ball->GetMovement().GetLength() > 13.5f);
              if (!freeKickWallBlock && allowControlledBlock && players[i] == players[i]->GetTeam()->GetDesignatedTeamPossessionPlayer() && GetLastTouchBias(200) < 0.01f) { // todo: use reaction time stat

                players[i]->TriggerControlledBallCollision();

              } else {

                // todonow: average bouncevec and bias together per hit
                float movementBias = oppLastTouchBias * 0.8f + 0.2f;
                bounceVec += (ball->Predict(0) - (*objIter)->GetDerivedPosition()).GetNormalized(Vector3(0)) * movementBias + players[i]->GetMovement() * (1.0f - movementBias);
                bounceCount++;
                players[i]->GetTeam()->SetLastTouchPlayer(players[i], e_TouchType_Accidental);
                Vector3 aabbCenter;
                objAABB.GetCenter(aabbCenter);
                bias += (1.0f - clamp(((ball->Predict(0) - aabbCenter).GetLength() - ballRadius) / objAABB.GetRadius(), 0.0f, 1.0f)) * 0.9f + 0.1f;

              }

            }

            objIter++;
          }

        }

      }
    }
  }

  if (bias > 0.0f) {
    bounceVec /= (bounceCount * 1.0f);
    bounceVec.coords[2] *= 0.6f;
    bounceVec.Normalize();
    Vector3 currentMovement = ball->GetMovement();
    Vector3 fullCollisionVec = (bounceVec * 6.0f) + (bounceVec * currentMovement.GetLength() * 0.6f) + (currentMovement * -0.2f);
    bias = clamp(bias, 0.0f, 1.0f);
    bias = bias * 0.5f + 0.5f;
    Vector3 resultVector = fullCollisionVec * bias + currentMovement * (1.0f - bias);
    if (resultVector.GetLength() > currentMovement.GetLength()) resultVector = resultVector.GetNormalized(0) * currentMovement.GetLength();
    //resultVector = resultVector.GetNormalized(0) * (currentMovement.GetLength() * 0.7f + resultVector.GetLength() * 0.3f); // EXPERIMENT!
    resultVector *= 0.7f;

    ball->Touch(resultVector);
    ball->SetRotation(random(-30, 30), random(-30, 30), random(-30, 30), 0.5f * bias);
    ball->TriggerBallTouchSound(pow(NormalizedClamp(resultVector.GetLength(), 4.0f, 40.0f), 0.7f));

    lastBodyBallCollisionTime_ms = actualTime_ms;
  }

}

void Match::FollowCamera(Quaternion &orientation, Quaternion &nodeOrientation, Vector3 &position, float &FOV, const Vector3 &targetPosition, float zoom) {
  orientation.SetAngleAxis(0.4f * pi, Vector3(1, 0, 0));
  nodeOrientation.SetAngleAxis(targetPosition.GetAngle2D() + 1.5 * pi, Vector3(0, 0, 1));
  position = targetPosition - targetPosition.Get2D().GetNormalized(Vector3(0, -1, 0)) * 10 * (1.0f / zoom) + Vector3(0, 0, 3);
  FOV = 60.0f;
}

void Match::SetSetPieceCamera(const Vector3 &eye, const Vector3 &lookAt, float fov, float nearCap, float farCap) {
  setPieceCameraActive = true;
  setPieceCameraNodePosition = eye;
  Vector3 dir = lookAt - eye;
  float horiz = std::max(dir.Get2D().GetLength(), 0.001f);
  float pitch = 0.5f * pi + std::atan2(dir.coords[2], horiz);
  setPieceCameraOrientation.SetAngleAxis(pitch, Vector3(1, 0, 0));
  setPieceCameraNodeOrientation.SetAngleAxis(dir.GetAngle2D() + 1.5f * pi, Vector3(0, 0, 1));
  setPieceCameraFOV = fov;
  setPieceCameraNearCap = nearCap;
  setPieceCameraFarCap = farCap;
}

void Match::SetReplayCamera(int camType, const Vector3 &target, float modifierValue) {

  switch (camType) {

    // default wide view
    case 0:
      {
      float zoom = 1.0f + modifierValue * 0.5f;
      cameraFOV = 30 * zoom;
      cameraNodePosition = Vector3(target.coords[0], target.coords[1] - 50.0f, 20.0f);
      cameraOrientation.SetAngleAxis(0.37f * pi, Vector3(1, 0, 0));
      cameraNodeOrientation = QUATERNION_IDENTITY;
      cameraNearCap = 20.0f;
      cameraFarCap = 250.0f;
      }
      break;

    // behind goal
    case 1:
      {
      signed int side = -1;
      if (target.coords[0] > 0) side = 1;
      float zoom = 1.0f + modifierValue * 0.5f;
      cameraNodePosition = Vector3(70 * side, -30, 20);
      float targetDist = clamp((cameraNodePosition - target).GetLength() / 100.0f, 0.2f, 1.0f);
      cameraFOV = (56 - targetDist * 50) * zoom;
      cameraOrientation.SetAngleAxis((0.3f + targetDist * 0.15f) * pi, Vector3(1, 0, 0));
      cameraNodeOrientation.SetAngleAxis((target - cameraNodePosition).GetAngle2D() + 1.5f * pi, Vector3(0, 0, 1));
      cameraNearCap = 20.0;
      cameraFarCap = 250.0;
      }
      break;

    // close, rotateable
    case 2:
      {
      radian rot = modifierValue * pi;
      cameraNodePosition = target + Vector3(sin(rot), cos(rot), 0.18f) * 10;
      cameraFOV = 30;
      cameraOrientation.SetAngleAxis(0.45f * pi, Vector3(1, 0, 0));
      cameraNodeOrientation.SetAngleAxis((target - cameraNodePosition).GetAngle2D() + 1.5f * pi, Vector3(0, 0, 1));
      cameraNearCap = 1.0;
      cameraFarCap = 250.0;
      }
      break;

    // birds-eye
    case 3:
      {
      cameraNodePosition = target + Vector3(0, 0, 40 + modifierValue * 20);
      cameraFOV = 30;
      cameraOrientation = QUATERNION_IDENTITY;
      cameraNodeOrientation = QUATERNION_IDENTITY;
      cameraNearCap = 10.0;
      cameraFarCap = 100.0;
      }
      break;

    default:
      break;

  }

}

int Match::GetReplaySize_ms() {
  return replaySize_ms;
}

int Match::GetReplayCamCount() {
  return 4;
}

void Match::ProcessReplayMessages() {

  replayState.Lock();
  if (replayState->dirty) {
    //printf("dirty replay state\n");
    ApplyReplayFrame(replayState->viewTime_ms);
    Vector3 replayTarget = GetBall()->GetBallGeom()->GetDerivedPosition();
    SetReplayCamera(replayState->cam, replayTarget, replayState->modifierValue);
    replayState->dirty = false;
  }
  replayState.Unlock();

}

void Match::BuildGoalNets() {
  boxnet::Params params;
  params.wDiv = 42;
  params.hDiv = 14;
  params.dDiv = 14;
  for (int g = 0; g < 2; ++g) {
    goalBoxNets[g].Build(goalHalfWidth * 2.0f, goalHeight, NET_DEPTH, params);
    goalBoxNetSleeping[g] = true;
  }
  remoteNetHasPrevBall = false;
  remoteNetPrevTime_ms = 0;
}

void Match::ResetGoalNets() {
  for (int g = 0; g < 2; ++g) {
    if (goalBoxNets[g].IsBuilt()) {
      goalBoxNets[g].Reset();
    }
    goalBoxNetSleeping[g] = true;
  }
  remoteNetHasPrevBall = false;
  remoteNetPrevTime_ms = 0;
}

void Match::ResetGoalNetBallTracking() {
  for (int g = 0; g < 2; ++g) {
    if (goalBoxNets[g].IsBuilt()) {
      goalBoxNets[g].ResetBallSideTracking();
    }
  }
}

void Match::CollectGoalNetCapsules(int goal, std::vector<boxnet::Capsule> &outCapsules) const {
  outCapsules.clear();
  if (goal < 0 || goal > 1) return;

  if (goal == 1 && !labNetCapsules.empty()) {
    for (const boxnet::Capsule &c : labNetCapsules) {
      if (std::max(c.a.coords[2], c.b.coords[2]) >= -0.85f &&
          std::min(c.a.coords[2], c.b.coords[2]) <= NET_DEPTH + 1.5f) {
        outCapsules.push_back(c);
      }
    }
  }

  const float goalX = (goal == 0) ? -pitchHalfW : pitchHalfW;
  struct Candidate {
    Player *player;
    float distSq;
  };
  Candidate candidates[24];
  int candCount = 0;

  for (int t = 0; t < 2; ++t) {
    if (!teams[t]) continue;
    const std::vector<Player*> &allPlayers = teams[t]->GetAllPlayers();
    for (Player *p : allPlayers) {
      if (!p || !p->IsActive()) continue;
      const Vector3 pos = p->GetPosition();
      if (std::fabs(pos.coords[0] - goalX) > NET_DEPTH + 1.5f ||
          std::fabs(pos.coords[1]) > goalHalfWidth + 1.5f) {
        continue;
      }
      const Vector3 locPos = GoalRawToLocal(goal, pos);
      if (locPos.coords[2] < -0.85f || locPos.coords[2] > NET_DEPTH + 1.5f) {
        continue;
      }
      const float dx = pos.coords[0] - goalX;
      const float dy = pos.coords[1];
      if (candCount < 24) {
        candidates[candCount++] = Candidate{p, dx * dx + dy * dy};
      }
    }
  }

  if (candCount == 0) return;

  std::sort(candidates, candidates + candCount, [](const Candidate &a, const Candidate &b) {
    return a.distSq < b.distSq;
  });

  const int maxPlayers = std::min(candCount, 3);
  for (int i = 0; i < maxPlayers; ++i) {
    Player *p = candidates[i].player;
    const Vector3 pPos = p->GetPosition();
    Vector3 bodyPos = pPos + Vector3(0.0f, 0.0f, 0.96f);
    Vector3 neckPos = pPos + Vector3(0.0f, 0.0f, 1.62f);
    Vector3 ankleMid = pPos + Vector3(0.0f, 0.0f, 0.10f);

    const NodeMap &nmap = p->GetNodeMap();
    auto itBody = nmap.find("body");
    auto itNeck = nmap.find("neck");
    auto itLA = nmap.find("left_ankle");
    auto itRA = nmap.find("right_ankle");
    if (itBody != nmap.end() && itNeck != nmap.end() &&
        itLA != nmap.end() && itRA != nmap.end() &&
        itBody->second && itNeck->second && itLA->second && itRA->second) {
      const Vector3 bDerived = itBody->second->GetDerivedPosition();
      if ((bDerived - pPos).Get2D().GetLength() < 2.5f) {
        bodyPos = bDerived;
        neckPos = itNeck->second->GetDerivedPosition();
        ankleMid = (itLA->second->GetDerivedPosition() + itRA->second->GetDerivedPosition()) * 0.5f;
      }
    }

    boxnet::Capsule torso;
    torso.a = GoalRawToLocal(goal, bodyPos);
    torso.b = GoalRawToLocal(goal, neckPos);
    torso.radius = 0.24f;
    outCapsules.push_back(torso);

    boxnet::Capsule legs;
    legs.a = GoalRawToLocal(goal, bodyPos);
    legs.b = GoalRawToLocal(goal, ankleMid);
    legs.radius = 0.20f;
    outCapsules.push_back(legs);
  }
}

bool Match::StepGoalBoxNet(int goal,
                           Vector3 &ballRawPos,
                           Vector3 &ballRawVel,
                           bool ballActive,
                           float dt,
                           bool applyBallFeedback,
                           bool &outTouchedNet) {
  outTouchedNet = false;
  if (goal < 0 || goal > 1 || !goalBoxNets[goal].IsBuilt()) return false;
  const auto tStart = std::chrono::steady_clock::now();

  const float goalX = (goal == 0) ? -pitchHalfW : pitchHalfW;
  auto inActivityBox = [goalX](const Vector3 &p) -> bool {
    return std::fabs(p.coords[0] - goalX) <= NET_DEPTH + 2.5f &&
           std::fabs(p.coords[1]) <= goalHalfWidth + 2.5f &&
           p.coords[2] <= goalHeight + 2.5f;
  };
  const Vector3 ballEndPos = ballRawPos + ballRawVel * dt;
  const bool nearBox = inActivityBox(ballRawPos) || inActivityBox(ballEndPos);
  const bool ballInBox = ballActive && nearBox;

  // Even on woodwork-hit ticks (ballActive == false), keep BoxNetSim's inside/outside
  // side tracking synchronized with the post-bounce ball position so a post/crossbar
  // ricochet into the goal never misses the goal-mouth crossing.
  if (!ballActive && nearBox) {
    goalBoxNets[goal].ObserveBallPosition(GoalRawToLocal(goal, ballRawPos));
  }

  std::vector<boxnet::Capsule> capsules;
  CollectGoalNetCapsules(goal, capsules);
  const bool hasPlayerCapsule = !capsules.empty();

  if (!ballInBox && !hasPlayerCapsule) {
    if (goalBoxNetSleeping[goal]) {
      const auto tEnd = std::chrono::steady_clock::now();
      goalBoxNetLastStepUsec[goal] = std::chrono::duration<double, std::micro>(tEnd - tStart).count();
      return false;
    }
    if (goalBoxNets[goal].MaxParticleSpeed() <= 0.015f &&
        goalBoxNets[goal].MaxDisplacementFromEquilibrium() <= 0.004f) {
      goalBoxNetSleeping[goal] = true;
      const auto tEnd = std::chrono::steady_clock::now();
      goalBoxNetLastStepUsec[goal] = std::chrono::duration<double, std::micro>(tEnd - tStart).count();
      return false;
    }
  }

  goalBoxNetSleeping[goal] = false;
  const Vector3 localPos = GoalRawToLocal(goal, ballRawPos);
  const Vector3 localVel = GoalRawDirToLocal(goal, ballRawVel);
  const boxnet::StepResult res =
      goalBoxNets[goal].StepCoupled(localPos, localVel, ballInBox, dt, capsules);

  if (ballInBox) {
    outTouchedNet = res.touchedNet;
    if (applyBallFeedback) {
      ballRawPos = GoalLocalToRaw(goal, res.ballPos);
      ballRawVel = GoalLocalDirToRaw(goal, res.ballVel);
    }
  }

  if (!ballInBox && !hasPlayerCapsule &&
      goalBoxNets[goal].MaxParticleSpeed() <= 0.015f &&
      goalBoxNets[goal].MaxDisplacementFromEquilibrium() <= 0.004f) {
    goalBoxNetSleeping[goal] = true;
  }

  const auto tEnd = std::chrono::steady_clock::now();
  goalBoxNetLastStepUsec[goal] = std::chrono::duration<double, std::micro>(tEnd - tStart).count();
  return ballInBox && applyBallFeedback;
}

void Match::PrepareGoalNetting() {
}

void Match::UpdateGoalNetting() {
}

void Match::UploadGoalNetting() {
}

void Match::InitKeeperV2Controllers() {
  if (!anims) return;
  if (!keeperV2Clips) {
    keeperV2Clips = std::make_shared<keeper_v2::KeeperV2Clips>();
    keeperV2Clips->BindAnimCollection(*anims);
  }
  for (int t = 0; t < 2; ++t) {
    teamKeepers[t] = std::make_unique<keeper_v2::KeeperV2Controller>(this, t, keeperV2Clips);
    teamKeepers[t]->ResetToStance();
  }
}

void Match::ResetKeeperV2Controllers() {
  for (int t = 0; t < 2; ++t) {
    if (teamKeepers[t]) {
      teamKeepers[t]->ResetToStance();
    }
  }
}

void Match::SetCppKeeperV2Enabled(bool enabled) {
  cppKeeperV2ExplicitOverride = true;
  if (cppKeeperV2Enabled == enabled) return;
  cppKeeperV2Enabled = enabled;
  if (enabled) {
    ResetKeeperV2Controllers();
  } else {
    for (int t = 0; t < 2; ++t) {
      Player *gk = teams[t] ? teams[t]->GetGoalie() : nullptr;
      if (gk && gk->CastHumanoid()) {
        gk->CastHumanoid()->ClearDirectPoseOverride();
      }
    }
  }
}

Match::e_KeeperMode Match::GetKeeperMode(int teamID) const {
  if (teamID < 0 || teamID > 1 || !teams[teamID] || !referee) {
    return e_KeeperMode_DeadBall;
  }
  Player *gk = teams[teamID]->GetGoalie();
  if (!IsCppKeeperV2Active() || !gk || !gk->IsActive()) {
    return e_KeeperMode_DeadBall;
  }

  const RefereeBuffer &rb = referee->GetBuffer();

  // Goal celebration, shootout celebration, match end, or phase-end whistle: dead ball.
  if (gameOver || goalScored || IsShootoutCelebrating() || (!inPlay && rb.active && rb.endPhase)) {
    return e_KeeperMode_DeadBall;
  }

  // Active set piece (post-whistle): taker GK stays under Humanoid, defending GK under KeeperV2.
  if (IsInSetPiece()) {
    if (rb.taker == gk || (setPieceType == e_SetPiece_GoalKick && rb.teamID == teamID)) {
      return e_KeeperMode_SetPieceTaker;
    }
    return e_KeeperMode_DefendGoal;
  }

  // Play stopped between whistle and restart:
  // - Before prepareTime: ball is dead out of bounds / foul pause -> DeadBall.
  // - From prepareTime..startTime (after PrepareSetPiece): taker GK -> SetPieceTaker;
  //   defending GK -> DefendGoal so penalty/FK/corner stance is already ready before the whistle.
  if (!inPlay) {
    if (!rb.active || actualTime_ms < rb.prepareTime) {
      return e_KeeperMode_DeadBall;
    }
    if (rb.taker == gk || (rb.desiredSetPiece == e_SetPiece_GoalKick && rb.teamID == teamID)) {
      return e_KeeperMode_SetPieceTaker;
    }
    return e_KeeperMode_DefendGoal;
  }

  return e_KeeperMode_DefendGoal;
}

bool Match::IsPlayerControlledByKeeperV2(const Player *player) const {
  if (!player || !IsCppKeeperV2Active()) return false;
  for (int t = 0; t < 2; ++t) {
    if (teamKeepers[t] && teamKeepers[t]->IsControlling(player)) {
      return true;
    }
  }
  return false;
}

void Match::SyncKeeperV2OwnershipForTick() {
  if (!IsCppKeeperV2Active()) {
    return;
  }
  for (int t = 0; t < 2; ++t) {
    if (teamKeepers[t]) {
      teamKeepers[t]->SyncOwnershipForTick();
    }
  }
}

void Match::ProcessKeeperV2Controllers(int penaltyBeforeSetPiece, int penaltyTakerTeam) {
  if (!IsCppKeeperV2Active()) {
    lastKeeperV2StepUs = 0.0;
    return;
  }
  const auto tStart = std::chrono::steady_clock::now();
  for (int t = 0; t < 2; ++t) {
    if (teamKeepers[t]) {
      teamKeepers[t]->StepForTick(penaltyBeforeSetPiece, penaltyTakerTeam);
    }
  }
  const auto tEnd = std::chrono::steady_clock::now();
  lastKeeperV2StepUs = std::chrono::duration<double, std::micro>(tEnd - tStart).count();
}

/*
void Match::AddMissingAnim(const MissingAnim &someAnim) {
  bool found = false;
  for (unsigned int i = 0; i < missingAnims.size(); i++) {
    if (someAnim == missingAnims.at(i)) {
      missingAnims.at(i).angleDifference = (missingAnims.at(i).angleDifference * missingAnims.at(i).timesMissed + someAnim.angleDifference) / (missingAnims.at(i).timesMissed + 1.0f);
      missingAnims.at(i).timesMissed++;
      found = true;
      break;
    }
  }
  if (!found) {
    missingAnims.push_back(someAnim);
  }
}
*/
