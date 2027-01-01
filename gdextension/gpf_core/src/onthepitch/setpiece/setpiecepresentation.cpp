#include "setpiecepresentation.hpp"

#include "../match.hpp"
#include "../team.hpp"
#include "../player/player.hpp"

#include "../../main.hpp" // SetYellowDebugPilon
#include "../../hid/ihidevice.hpp"

#include <cmath>
#include <vector>

using namespace blunted;

SetPiecePresentation::SetPiecePresentation(Match *match) : match(match) {
  type = e_SetPiece_None;
  taker = 0;
  penaltyAimActive = false;
  penaltyAimFrozen = false;
  penaltyAim = setpiecelogic::DefaultPenaltyAim();
  chargeRatio = 0.0f;
  lastPenaltyAimTime_ms = 0;
  localDevice = 0;
  remoteShotHeld = false;
  remoteKickHeld = false;
  remoteKickWasShot = false;

  setPieceAimType = e_SetPiece_None;
  setPieceAim.angle = 0.0f;
  setPieceAimInitialized = false;
  setPieceCurl = 0.0f;
  setPiecePassStickY = 0.0f;
  setPieceLowShot = false;
  setPiecePowerShot = false;
  setPieceKickCommitted = false;
  setPieceWasButtonHeld = false;
  lastSetPieceAimTime_ms = 0;

  camActive = false;
  camFrozen = false;
  camWaitingForStrike = false;
  camSuppressed = false;
  camType = e_SetPiece_None;
  camSpot = Vector3(0);
  camForward = Vector3(0, -1, 0);
  camSide = 1.0f;
  camHoldAfterStrike_ms = 0;
  camReleaseTime_ms = 0;
}

void SetPiecePresentation::Process() {
  // Match::setPieceType is set by Referee from RefereeBuffer.desiredSetPiece when the whistle
  // blows (StartSetPiece); the taker is resolved by PrepareSetPiece. Both are read here, not owned.
  type = match->GetSetPieceType();
  taker = 0;
  if (type != e_SetPiece_None) taker = match->GetRefereeBuffer().taker;

  // Reset the aim only when the penalty is over. Do NOT gate this on the local Kicker role: on the
  // host the taker can be the remote client's player, and GetRole() is local-only, so it would
  // return None and reset penaltyAim every tick — the host would then plan every remote penalty
  // shot from the centre. Drawing is gated separately (DrawPenaltyReticle is team-based).
  if (!IsPenalty()) EndPenaltyAim();

  // The kick aim lives for one set piece: a new type (or leaving the set piece) starts it over.
  RefreshSetPieceAimIdentity();
}

void SetPiecePresentation::SetRemoteIdentity(e_SetPiece newType, int takerTeam, int takerSlot) {
  type = newType;
  taker = 0;
  if (type != e_SetPiece_None && takerTeam >= 0 && takerTeam < 2 && takerSlot >= 0) {
    const std::vector<Player*> &all = match->GetTeam(takerTeam)->GetAllPlayers();
    if (takerSlot < (int)all.size()) taker = all.at(takerSlot);
  }
  // Role-based cleanup is host-only (it needs the live ownership); the client only knows the type.
  if (!IsPenalty()) EndPenaltyAim();
  // The client gets a fresh kick aim per set piece too (Process never runs on a thin client).
  RefreshSetPieceAimIdentity();
}

void SetPiecePresentation::RefreshSetPieceAimIdentity() {
  if (!setpiecelogic::SetPieceAimingUsed(type)) {
    if (setPieceAimType != e_SetPiece_None) ResetSetPieceAim();
  } else if (type != setPieceAimType) {
    ResetSetPieceAim();
    setPieceAimType = type;
  }
}

e_SetPiecePhase SetPiecePresentation::GetPhase() const {
  if (IsSetPiece()) return e_SetPiecePhase_Active; // StartSetPiece fired at startTime: ball live
  if (match->IsRemotePresentation()) return e_SetPiecePhase_None; // client only syncs the type
  const RefereeBuffer &buffer = match->GetRefereeBuffer();
  if (!buffer.active) return e_SetPiecePhase_None; // buffer.active is raised at stopTime
  if (match->GetActualTime_ms() < buffer.prepareTime) return e_SetPiecePhase_Waiting;
  // prepareTime..startTime: players positioned, before the whistle flips the type to Active
  return e_SetPiecePhase_Preparing;
}

bool SetPiecePresentation::IsLocalPlayer(Player *player) const {
  if (!player) return false;
  int owner = match->IsRemotePresentation() ? player->GetRemoteOwnerId()
                                            : player->GetTeam()->GetControllingPeerId(player->GetID());
  return owner >= 0 && owner == match->GetLocalPeerId();
}

bool SetPiecePresentation::AllowsKeeper() const {
  // The role set differs by type: a penalty can hand the defending keeper a role, every other set
  // piece only ever offers the Kicker role (spec §2.2). Type dispatch stays a plain switch here;
  // there is no class-per-standard.
  switch (type) {
    case e_SetPiece_Penalty: return true;
    case e_SetPiece_None:
    case e_SetPiece_KickOff:
    case e_SetPiece_GoalKick:
    case e_SetPiece_FreeKick:
    case e_SetPiece_Corner:
    case e_SetPiece_ThrowIn: return false;
  }
  return false;
}

e_SetPieceRole SetPiecePresentation::GetRole(Player *player) const {
  if (!player || !IsSetPiece() || !IsLocalPlayer(player)) return e_SetPieceRole_None;
  if (player == taker) return e_SetPieceRole_Kicker;
  // Keeper only exists on a penalty, and only for the defending team's goalie.
  if (AllowsKeeper() && taker && player->GetTeamID() != taker->GetTeamID() &&
      player == player->GetTeam()->GetGoalie()) {
    return e_SetPieceRole_Keeper;
  }
  return e_SetPieceRole_None;
}

bool SetPiecePresentation::IsLocalTaker() const {
  return IsSetPiece() && taker && IsLocalPlayer(taker);
}

IHIDevice *SetPiecePresentation::LocalKickerDevice() const {
  if (match->IsRemotePresentation()) return localDevice;
  if (!taker) return 0;
  // Host: the taker's HumanGamer owns its input device (a remote taker's gamer holds a
  // NetHIDDevice; IsLocalTaker() already filtered those out before this is used).
  HumanGamer *gamer = taker->GetTeam()->GetHumanGamerControllingPlayer(taker);
  return gamer ? gamer->GetHIDevice() : 0;
}

bool SetPiecePresentation::IsKickButtonPressed(IHIDevice *device) {
  if (!device) return false;
  return device->GetButton(e_ButtonFunction_Shot) ||
         device->GetButton(e_ButtonFunction_ShortPass) ||
         device->GetButton(e_ButtonFunction_LongPass) ||
         device->GetButton(e_ButtonFunction_HighPass);
}

bool SetPiecePresentation::IsTakerMenuSelect(IHIDevice *device) {
  // Not mid-action: the kick buttons take priority over opening the menu.
  if (!device || IsKickButtonPressed(device)) return false;
  return device->GetButton(e_ButtonFunction_Select) &&
         !device->GetPreviousButtonState(e_ButtonFunction_Select);
}

SetPieceHudState SetPiecePresentation::GetHudState(Player *player) const {
  SetPieceHudState state;
  state.role = GetRole(player);
  state.type = type;
  if (state.role == e_SetPieceRole_Kicker) {
    if (IsPenalty()) state.aimPoint = PenaltyAimWorldPoint();
    state.chargeRatio = chargeRatio;
  }
  return state;
}

Vector3 SetPiecePresentation::PenaltyAimWorldPoint() const {
  if (!taker) return Vector3(0, 0, 0);
  float side = taker->GetTeam()->GetSide();
  return Vector3(-side * pitchHalfW, penaltyAim.lateral, penaltyAim.height);
}

void SetPiecePresentation::UpdatePenaltyAim(float stickLateral, float stickHeight, bool hasInput, bool shotPressed, float chargeRatio, unsigned long now) {
  if (!penaltyAimActive) {
    penaltyAim = setpiecelogic::DefaultPenaltyAim();
    penaltyAimFrozen = false;
    penaltyAimActive = true;
    lastPenaltyAimTime_ms = now;
  }

  // commit the aim the moment the shot button is pressed
  if (!penaltyAimFrozen && shotPressed) penaltyAimFrozen = true;

  float dt = (now - lastPenaltyAimTime_ms) / 1000.0f;
  lastPenaltyAimTime_ms = now;
  if (dt <= 0.0f || dt > 0.2f) dt = 0.01f;

  int side = taker ? taker->GetTeam()->GetSide() : 1;
  if (!penaltyAimFrozen) penaltyAim = setpiecelogic::UpdatePenaltyAim(penaltyAim, stickLateral, stickHeight, hasInput, dt, side);
  this->chargeRatio = chargeRatio;

  DrawPenaltyReticle();
}

void SetPiecePresentation::UpdateSetPieceAim(float stickX, float stickY, bool hasInput, bool buttonHeld, bool actionActive, unsigned long now) {
  if (!setpiecelogic::SetPieceAimingUsed(type) || !CameraTaker()) return;

  if (!setPieceAimInitialized) {
    setPieceAim.angle = 0.0f;
    setPieceCurl = 0.0f;
    setPiecePassStickY = 0.0f;
    setPieceAimInitialized = true;
    lastSetPieceAimTime_ms = now;
  }

  float dt = (now - lastSetPieceAimTime_ms) / 1000.0f;
  lastSetPieceAimTime_ms = now;
  if (dt <= 0.0f || dt > 0.2f) dt = 0.01f;

  if (buttonHeld) {
    // While holding the kick button: heading is locked, stick-Y latches pass/cross loft height,
    // and lateral stick curls the ball at the same responsive rate as free-kick shots.
    if (std::fabs(stickY) >= _default_SetPiece_AimDeadzone) {
      setPiecePassStickY = clamp(stickY, -1.0f, 1.0f);
    } else {
      setPiecePassStickY = 0.0f;
    }
    if (std::fabs(stickX) >= _default_SetPiece_AimDeadzone) {
      setPieceCurl = clamp(setPieceCurl + stickX * _default_SetPiece_CurlAccumRate * dt,
                           -_default_SetPiece_CurlMax, _default_SetPiece_CurlMax);
    }
  } else if (actionActive || setPieceKickCommitted) {
    // During run-up after release: keep heading & pass height locked while lateral stick curls.
    if (std::fabs(stickX) >= _default_SetPiece_AimDeadzone) {
      setPieceCurl = clamp(setPieceCurl + stickX * _default_SetPiece_CurlAccumRate * dt,
                           -_default_SetPiece_CurlMax, _default_SetPiece_CurlMax);
    }
  } else {
    setPieceCurl = 0.0f;
    setPiecePassStickY = 0.0f;
    if (hasInput) {
      setPieceAim = setpiecelogic::RotateSetPieceAim(setPieceAim, stickX, dt, type);
    }
  }
}

void SetPiecePresentation::UpdateFreeKickInput(float stickX, float stickY, bool buttonHeld, bool actionActive, unsigned long now) {
  if (!setpiecelogic::SetPieceAimingUsed(type) || !CameraTaker()) return;

  if (!setPieceAimInitialized) {
    setPieceAim.angle = 0.0f;
    setPieceCurl = 0.0f;
    setPiecePassStickY = 0.0f;
    setPieceLowShot = false;
    setPiecePowerShot = false;
    setPieceKickCommitted = false;
    setPieceWasButtonHeld = false;
    setPieceAimInitialized = true;
    lastSetPieceAimTime_ms = now;
  }

  float dt = (now - lastSetPieceAimTime_ms) / 1000.0f;
  lastSetPieceAimTime_ms = now;
  if (dt <= 0.0f || dt > 0.2f) dt = 0.01f;

  const float absX = std::fabs(stickX);
  const float absY = std::fabs(stickY);
  // Under-wall low drive requires a deliberate straight-DOWN stick input (narrow bottom cone:
  // stickY <= -0.60 and |stickX| < |stickY| * 0.60, i.e. within ~31 deg of pure down).
  // Pushing sideways for aim or curl (even slightly below horizontal like (0.9, -0.4)) MUST NEVER
  // accidentally trigger a low under-wall shot!
  const bool stickStrictlyDown = (stickY <= -0.60f) && (absX < absY * 0.60f);
  const bool hasX = (absX >= _default_SetPiece_AimDeadzone) && !stickStrictlyDown;

  if (buttonHeld) {
    // While holding the kick button: heading is locked.
    // Latch stick-Y for pass/cross loft height so releasing stick-Y at the same instant as the
    // button (or sweeping sideways for run-up curl) still honours the charged loft.
    setPiecePassStickY = (absY >= _default_SetPiece_AimDeadzone) ? clamp(stickY, -1.0f, 1.0f) : 0.0f;
    // Low under-wall shot is active ONLY while holding strictly down; pushing sideways for curl
    // immediately cancels it back to the default over-wall lofted shot.
    if (stickStrictlyDown) {
      setPieceLowShot = true;
    } else if (absX >= 0.30f || stickY > -0.35f) {
      setPieceLowShot = false;
    }
    if (hasX) {
      setPieceCurl = clamp(setPieceCurl + stickX * _default_SetPiece_CurlAccumRate * dt, -_default_SetPiece_CurlMax, _default_SetPiece_CurlMax);
    }
  } else if (actionActive || setPieceKickCommitted) {
    // After releasing the kick button (on the release tick and during run-up until touchFrame):
    // heading & low-shot mode stay locked, while lateral stick freely sets/adjusts curl!
    if (absX >= _default_SetPiece_AimDeadzone) {
      setPieceCurl = clamp(setPieceCurl + stickX * _default_SetPiece_CurlAccumRate * dt, -_default_SetPiece_CurlMax, _default_SetPiece_CurlMax);
    }
  } else {
    // Pre-kick aiming: pure down previews under-wall low shot (without rotating camera);
    // sideways stick turns camera/heading cleanly.
    setPieceLowShot = stickStrictlyDown;
    setPieceCurl = 0.0f;
    setPiecePassStickY = 0.0f;
    if (hasX) {
      setPieceAim = setpiecelogic::RotateSetPieceAim(setPieceAim, stickX, dt, type);
    }
  }

  setPieceWasButtonHeld = buttonHeld;
}

void SetPiecePresentation::SetAIFreeKickPlan(const Vector3 &heading, bool lowShot, float curl, bool powerShot) {
  if (type != e_SetPiece_FreeKick) return;
  Player *kickTaker = match->IsRemotePresentation() ? taker : match->GetRefereeBuffer().taker;
  if (!kickTaker) return;
  const int side = kickTaker->GetTeam()->GetSide();
  const Vector3 spot = CameraSpot();
  const Vector3 base = setpiecelogic::SetPieceBaseHeading(e_SetPiece_FreeKick, spot, side).Get2D().GetNormalized(Vector3(-side, 0.0f, 0.0f));
  const Vector3 h = heading.Get2D().GetNormalized(base);
  const float angle = std::atan2(base.coords[0] * h.coords[1] - base.coords[1] * h.coords[0],
                                 base.coords[0] * h.coords[0] + base.coords[1] * h.coords[1]);
  setPieceAimType = e_SetPiece_FreeKick;
  setPieceAim.angle = clamp(angle, -setpiecelogic::SetPieceAimArc(e_SetPiece_FreeKick),
                            setpiecelogic::SetPieceAimArc(e_SetPiece_FreeKick));
  setPieceLowShot = lowShot;
  setPiecePowerShot = !lowShot && powerShot;
  setPieceCurl = clamp(curl, -_default_SetPiece_CurlMax, _default_SetPiece_CurlMax);
  setPieceAimInitialized = true;
}

void SetPiecePresentation::SetRemoteFreeKickState(bool lowShot, float curl) {
  setPieceLowShot = lowShot;
  setPieceCurl = clamp(curl, -_default_SetPiece_CurlMax, _default_SetPiece_CurlMax);
}

bool SetPiecePresentation::PlanSetPieceKick(e_FunctionType functionType, float charge, float stickY, setpiecelogic::SetPieceKickPlan &plan) const {
  if (!setpiecelogic::SetPieceAimingUsed(type)) return false;
  Player *kickTaker = match->IsRemotePresentation() ? taker : match->GetRefereeBuffer().taker;
  if (!kickTaker) return false;
  int side = kickTaker->GetTeam()->GetSide();
  Vector3 spot = CameraSpot();
  Vector3 base = setpiecelogic::SetPieceBaseHeading(type, spot, side);
  Vector3 heading = setpiecelogic::SetPieceAimHeading(base, setPieceAim);
  float effectiveStickY = (std::fabs(stickY) >= _default_SetPiece_AimDeadzone) ? stickY : setPiecePassStickY;
  plan = setpiecelogic::PlanSetPieceKick(type, heading, spot, side, functionType, charge, effectiveStickY, setPieceCurl);

  // Free-kick shot tuning (all matches):
  // - Pure aimed heading (no goal-centre magnet pulling shots back into the wall).
  // - Stick-down under-wall driven shot: flat along the grass (vz = 0) with charge-scaled speed
  //   from 21 m/s (tap) up to 42 m/s (full gauge) passing cleanly under the jumping wall.
  if (type == e_SetPiece_FreeKick && functionType == e_FunctionType_Shot) {
    float hold = clamp(charge, 0.0f, 1.0f);
    Vector3 dir = heading.Get2D().GetNormalized(heading.Get2D());
    plan.desiredDirection = dir;
    plan.useLaunch = true;
    if (setPieceLowShot) {
      float lowSpeed = 21.0f + 21.0f * hold;
      plan.launch = dir * lowSpeed;
    } else if (setPiecePowerShot) {
      // Power instep free kick: faster, flatter dipping drive (11.5..18.5 deg, 29.0..36.5 m/s)
      // suited for 22..35 m strikes over the wall or into the keeper's side.
      const float fkPowElevMin = 11.5f * pi / 180.0f;
      const float fkPowElevMax = 18.5f * pi / 180.0f;
      const float fkPowSpeedMin = 29.0f;
      const float fkPowSpeedMax = 36.5f;
      float speed = fkPowSpeedMin + (fkPowSpeedMax - fkPowSpeedMin) * hold;
      float elevation = fkPowElevMin + (fkPowElevMax - fkPowElevMin) * hold;
      plan.launch = dir * (speed * std::cos(elevation)) + Vector3(0.0f, 0.0f, speed * std::sin(elevation));
    } else {
      // Default Arena free-kick: lofted over-wall arc with topspin dip (13..26 deg, 23.5..33.0 m/s)
      // so normal 40-55% strikes reliably clear the jumping wall and dip under the crossbar.
      const float fkElevMin = 13.0f * pi / 180.0f;
      const float fkElevMax = 26.0f * pi / 180.0f;
      const float fkSpeedMin = 23.5f;
      const float fkSpeedMax = 33.0f;
      float speed = fkSpeedMin + (fkSpeedMax - fkSpeedMin) * hold;
      float elevation = fkElevMin + (fkElevMax - fkElevMin) * hold;
      plan.launch = dir * (speed * std::cos(elevation)) + Vector3(0.0f, 0.0f, speed * std::sin(elevation));
    }
  }
  return true;
}

void SetPiecePresentation::ResetSetPieceAim() {
  setPieceAimType = e_SetPiece_None;
  setPieceAim.angle = 0.0f;
  setPieceAimInitialized = false;
  setPieceCurl = 0.0f;
  setPiecePassStickY = 0.0f;
  setPieceLowShot = false;
  setPiecePowerShot = false;
  setPieceKickCommitted = false;
  setPieceWasButtonHeld = false;
  lastSetPieceAimTime_ms = 0;
}

bool SetPiecePresentation::HasSetPieceCamera(e_SetPiece type) {
  // Only these four get a camera; throw-in and kickoff keep the normal camera (spec §4).
  switch (type) {
    case e_SetPiece_Penalty:
    case e_SetPiece_FreeKick:
    case e_SetPiece_Corner:
    case e_SetPiece_GoalKick: return true;
    case e_SetPiece_None:
    case e_SetPiece_KickOff:
    case e_SetPiece_ThrowIn: return false;
  }
  return false;
}

Player *SetPiecePresentation::CameraTaker() const {
  // Host: the referee buffer knows the taker from prepareTime on (before the whistle flips
  // Match::setPieceType, which is why the camera reads the buffer itself). Client: the snapshot
  // taker, resolved in SetRemoteIdentity.
  if (match->IsRemotePresentation()) return taker;
  return match->GetRefereeBuffer().taker;
}

bool SetPiecePresentation::TeamHasLocalHuman(Team *team) const {
  if (!team) return false;
  const std::vector<Player*> &players = team->GetAllPlayers();
  for (unsigned int i = 0; i < players.size(); i++) {
    if (players.at(i)->IsActive() && IsLocalPlayer(players.at(i))) return true;
  }
  return false;
}

bool SetPiecePresentation::LocalRoleOwnsCamera(e_SetPiece camTypeNow, Player *camTaker) const {
  if (!camTaker) return false;
  // A local human on the taking side owns the camera. Checking the whole team (not just the taker)
  // matters on a thin client: only the currently selected player carries a remote owner id, so the
  // taker can read as AI there until selection catches up (control handoff is #29).
  if (TeamHasLocalHuman(camTaker->GetTeam())) return true;
  // On a penalty the defending human follows the taker automatically, without having to select the
  // keeper: they see the same camera behind the kicker (spec §4). Picking the keeper for control is
  // a separate effort, so it must not gate the camera.
  if (camTypeNow == e_SetPiece_Penalty) {
    if (TeamHasLocalHuman(match->GetTeam(abs(camTaker->GetTeamID() - 1)))) return true;
  }
  return false;
}

Vector3 SetPiecePresentation::CameraSpot() const {
  Vector3 spot = match->IsRemotePresentation() ? match->GetBall()->GetStatePosition()
                                               : match->GetRefereeBuffer().restartPos;
  spot.coords[2] = 0.0f;
  return spot;
}

Vector3 SetPiecePresentation::CameraBaseForward(const Vector3 &spot, float side) const {
  // Base heading is from the spot to the centre of the goal the taker attacks; the aim (spec §6)
  // will rotate it for free kicks, corners and goal kicks. Penalty keeps this fixed.
  Vector3 forward(-side * pitchHalfW - spot.coords[0], -spot.coords[1], 0.0f);
  if (forward.GetLength() < 0.001f) forward = Vector3(-side, 0, 0);
  else forward.Normalize();
  return forward;
}

Vector3 SetPiecePresentation::CameraForwardForType(e_SetPiece type, const Vector3 &spot, float side) const {
  // The view turns with the aim for the aiming set pieces (spec §4/§6) and shares its base heading
  // with the kick, so the camera looks exactly where the ball will go; the penalty keeps its fixed
  // look at the goal centre (ApplyCamera overrides the look regardless).
  if (type != e_SetPiece_Penalty && setpiecelogic::SetPieceAimingUsed(type)) {
    Vector3 base = setpiecelogic::SetPieceBaseHeading(type, spot, side);
    return setpiecelogic::SetPieceAimHeading(base, setPieceAim);
  }
  return CameraBaseForward(spot, side);
}

void SetPiecePresentation::ApplyCamera() {
  float back = 0.0f, height = 0.0f, lookY = 0.0f;
  switch (camType) {
    case e_SetPiece_Penalty:
      back = _default_SetPiece_CamPenaltyBack;
      height = _default_SetPiece_CamPenaltyHeight;
      lookY = _default_SetPiece_CamPenaltyLookY;
      break;
    case e_SetPiece_FreeKick:
      back = _default_SetPiece_CamFreeKickBack;
      height = _default_SetPiece_CamFreeKickHeight;
      lookY = _default_SetPiece_CamFreeKickLookY;
      break;
    case e_SetPiece_Corner:
      back = _default_SetPiece_CamCornerBack;
      height = _default_SetPiece_CamCornerHeight;
      lookY = _default_SetPiece_CamCornerLookY;
      break;
    case e_SetPiece_GoalKick:
      back = _default_SetPiece_CamGoalKickBack;
      height = _default_SetPiece_CamGoalKickHeight;
      lookY = _default_SetPiece_CamGoalKickLookY;
      break;
    default: return;
  }

  Vector3 eye = camSpot - camForward * back + Vector3(0, 0, height);
  // The penalty looks at the fixed goal centre; the other set pieces look ahead along the heading.
  Vector3 look = (camType == e_SetPiece_Penalty)
                     ? Vector3(-camSide * pitchHalfW, 0, lookY)
                     : camSpot + camForward * _default_SetPiece_CamAhead + Vector3(0, 0, lookY);
  match->SetSetPieceCamera(eye, look, _default_SetPiece_CamFov, _default_SetPiece_CamNear, _default_SetPiece_CamFar);
}

void SetPiecePresentation::ReleaseCamera() {
  if (!camActive) return;
  camActive = false;
  camFrozen = false;
  camWaitingForStrike = false;
  camSuppressed = true;
  camHoldAfterStrike_ms = 0;
  camReleaseTime_ms = 0;
  match->ClearSetPieceCamera();
}

void SetPiecePresentation::NotifyKickerCommitted(bool isShot) {
  setPieceKickCommitted = true;
  // The kick is committed the moment the action button is released (spec §4): freeze the view
  // immediately so aim stops turning, keep watching the taker's run-up, and release (or start the
  // post-strike hold timer) once the ball is actually struck.
  if (!camActive || camFrozen) return;
  camFrozen = true;
  camWaitingForStrike = true;
  if (camType == e_SetPiece_Penalty) {
    camHoldAfterStrike_ms = _default_SetPiece_CamHold_ms; // always watch the flight
  } else if (camType == e_SetPiece_FreeKick) {
    camHoldAfterStrike_ms = isShot ? _default_SetPiece_CamHold_ms : 0; // strike vs pass/cross
  } else {
    camHoldAfterStrike_ms = 0; // corner and goal kick hand back once the ball is struck
  }
  camReleaseTime_ms = 0;
}

void SetPiecePresentation::UpdateRemotePenaltyAim() {
  // Thin client: HumanController never ticks, so feed the penalty reticle here from the local
  // device. Only the taking side aims; the defending side has no reticle.
  if (!match->IsRemotePresentation() || !localDevice) return;
  if (type != e_SetPiece_Penalty || !taker) return;
  if (!TeamHasLocalHuman(taker->GetTeam())) return;

  Vector3 stick = localDevice->GetDirection();
  bool hasInput = stick.GetLength() >= analogStickDeadzone;
  bool shotHeld = localDevice->GetButton(e_ButtonFunction_Shot);
  bool shotPressed = shotHeld && !remoteShotHeld;
  // the client's HumanController never calls NotifyKickerCommitted, so freeze the view here on the
  // shot release (same commit the host sees), otherwise the camera would keep following the aim
  if (!shotHeld && remoteShotHeld) NotifyKickerCommitted(true);
  remoteShotHeld = shotHeld;
  UpdatePenaltyAim(stick.coords[0], stick.coords[1], hasInput, shotPressed, 0.0f, match->GetActualTime_ms());
}

void SetPiecePresentation::UpdateRemoteSetPieceAim() {
  // Thin client: HumanController never ticks, so drive the kick aim here from the local device,
  // like the penalty reticle. Only the taking side aims.
  if (!match->IsRemotePresentation() || !localDevice) return;
  if (!setpiecelogic::SetPieceAimingUsed(type) || !taker) return;
  if (!TeamHasLocalHuman(taker->GetTeam())) return;

  float rawX = localDevice->GetButtonValue(e_ButtonFunction_Right) - localDevice->GetButtonValue(e_ButtonFunction_Left);
  bool allowAllKicks = (type == e_SetPiece_FreeKick);
  bool shotHeld = allowAllKicks && localDevice->GetButton(e_ButtonFunction_Shot);
  bool charging = shotHeld ||
                  localDevice->GetButton(e_ButtonFunction_ShortPass) ||
                  (allowAllKicks && localDevice->GetButton(e_ButtonFunction_LongPass)) ||
                  localDevice->GetButton(e_ButtonFunction_HighPass);
  // The client's HumanController never calls NotifyKickerCommitted: detect the kick commit here on
  // release, otherwise the aim would keep turning the camera after the ball was struck.
  if (remoteKickHeld && !charging) NotifyKickerCommitted(remoteKickWasShot);
  remoteKickHeld = charging;
  remoteKickWasShot = charging && shotHeld;

  float rawY = localDevice->GetButtonValue(e_ButtonFunction_Up) - localDevice->GetButtonValue(e_ButtonFunction_Down);
  if (type == e_SetPiece_FreeKick) {
    UpdateFreeKickInput(rawX, rawY, charging, charging || setPieceKickCommitted, match->GetActualTime_ms());
  } else {
    bool hasInput = fabs(rawX) >= _default_SetPiece_AimDeadzone;
    UpdateSetPieceAim(rawX, rawY, hasInput, charging, charging || setPieceKickCommitted, match->GetActualTime_ms());
  }
}

void SetPiecePresentation::ResetCameraForShootout() {
  // Drop the frozen post-strike view; the activation block below re-engages the penalty camera at
  // the next kick's prepareTime.
  camActive = false;
  camFrozen = false;
  camWaitingForStrike = false;
  camSuppressed = false;
  camHoldAfterStrike_ms = 0;
  camReleaseTime_ms = 0;
}

void SetPiecePresentation::UpdateCamera() {
  UpdateRemotePenaltyAim();
  UpdateRemoteSetPieceAim();

  // Scorer cam wins unconditionally (spec §4); kickoff, which shares the scorer moment, has no
  // set-piece camera anyway. A shootout keeps the penalty view for ordinary outcomes and only hands
  // over to the scorer cam for the decisive celebration.
  if (camActive && match->IsGoalScored() &&
      (!match->IsShootoutActive() || match->IsShootoutCelebrating())) {
    ReleaseCamera();
    return;
  }

  const RefereeBuffer &buffer = match->GetRefereeBuffer();
  e_SetPiece camTypeNow;
  if (match->IsRemotePresentation()) {
    camTypeNow = GetType(); // the client only learns the type once the ball is live
  } else {
    camTypeNow = (buffer.active && match->GetActualTime_ms() >= buffer.prepareTime)
                     ? buffer.desiredSetPiece : match->GetSetPieceType();
  }
  Player *camTaker = CameraTaker();

  if (camActive) {
    unsigned long now = match->GetActualTime_ms();
    if (camFrozen) {
      if (camWaitingForStrike && (!HasSetPieceCamera(camTypeNow) || camTypeNow != camType)) {
        // Ball was struck (or set piece ended/changed): release now or start the flight hold.
        camWaitingForStrike = false;
        camReleaseTime_ms = now + camHoldAfterStrike_ms;
      }
      // The shootout holds the penalty view through the outcome hold; only the decisive celebration
      // (which releases above) and the next kick's ResetCameraForShootout change it.
      if (!camWaitingForStrike && now >= camReleaseTime_ms &&
          (!match->IsShootoutActive() || match->IsShootoutCelebrating())) {
        ReleaseCamera();
        return;
      }
    } else if (!HasSetPieceCamera(camTypeNow) || !LocalRoleOwnsCamera(camTypeNow, camTaker)) {
      // The set piece ended without a local commit: the local peer is the defending keeper on a
      // penalty and the taker is the opponent. Watch the flight as if the strike had been committed.
      if (camType == e_SetPiece_Penalty) {
        camFrozen = true;
        camWaitingForStrike = false;
        camReleaseTime_ms = now + _default_SetPiece_CamHold_ms;
      } else {
        ReleaseCamera();
        return;
      }
    }
    if (!camFrozen) {
      // Until the kick is committed, keep re-reading the spot. On a thin client the ball position is
      // interpolated, so at activation it can still be en route to the restart position (e.g. right
      // after a debug-forced set piece teleports the ball); freezing it there would leave the camera
      // at the old ball spot. Once committed (or on the host, where the spot is fixed) this is a no-op.
      camSpot = CameraSpot();
      camForward = CameraForwardForType(camType, camSpot, camSide);
    }
    ApplyCamera();
    return;
  }

  // A camera released for this set piece stays released: otherwise the commit release and the still
  // live set piece (ball not touched yet) would flip the camera on and off every couple of ticks.
  // Cleared once the set piece is over, so the next one can engage.
  if (camSuppressed) {
    if (!HasSetPieceCamera(camTypeNow)) camSuppressed = false;
    return;
  }

  // Activate at prepareTime (taker known, restartPos fixed) and only when a local role owns it.
  if (!HasSetPieceCamera(camTypeNow)) return;
  e_SetPiecePhase phase = GetPhase();
  if (phase != e_SetPiecePhase_Preparing && phase != e_SetPiecePhase_Active) return;
  if (!LocalRoleOwnsCamera(camTypeNow, camTaker)) return;

  camActive = true;
  camFrozen = false;
  camWaitingForStrike = false;
  camType = camTypeNow;
  camSpot = CameraSpot();
  camSide = camTaker->GetTeam()->GetSide();
  camForward = CameraForwardForType(camTypeNow, camSpot, camSide);
  camHoldAfterStrike_ms = 0;
  camReleaseTime_ms = 0;
  ApplyCamera();
}

void SetPiecePresentation::EndPenaltyAim() {
  if (penaltyAimActive) HidePenaltyMarker();
  penaltyAimActive = false;
  penaltyAimFrozen = false;
  penaltyAim = setpiecelogic::DefaultPenaltyAim();
  chargeRatio = 0.0f;
  lastPenaltyAimTime_ms = 0;
}

void SetPiecePresentation::DrawPenaltyReticle() {
  // Only the local taking side draws the reticle. Team-based (not the specific taker): on a thin
  // client only the selected player carries a remote owner id, so the taker can read as AI there.
  if (!IsPenalty() || !taker || !TeamHasLocalHuman(taker->GetTeam())) {
    HidePenaltyMarker();
    return;
  }
  SetYellowDebugPilon(PenaltyAimWorldPoint());
}

void SetPiecePresentation::HidePenaltyMarker() {
  SetYellowDebugPilon(Vector3(0, 0, -100));
}
