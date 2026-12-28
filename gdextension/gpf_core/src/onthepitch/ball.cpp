// written by bastiaan konings schuiling 2008 - 2015
// this work is public domain. the code is undocumented, scruffy, untested, and should generally not be used for anything important.
// i do not offer support, so don't ask. to be used for inspiration :)

#include "ball.hpp"

#include <cmath>

#include "utils/objectloader.hpp"
#include "scene/objectfactory.hpp"

#include "managers/usereventmanager.hpp"
#include "managers/resourcemanagerpool.hpp"

#include "scene/resources/soundbuffer.hpp"

#include "match.hpp"

#include "../main.hpp"

Ball::Ball(Match *match) : match(match) {

  bounce = 0.60f; // 1 = full bounce, 0 = no bounce
  linearBounce = 0.06f; // bigger = more brake force
  drag = 0.015f; // supercritical air drag k_D (m^-1) above ~15 m/s
  friction = 0.013f; // balanced grass rolling drag (3x less than original 0.04f, slows flank passes cleanly)
  linearFriction = 2.05f; // tuned grass rolling resistance m/s^2 for rhythmic dribble braking without bogging passes
  gravity = -9.81f;
  grassHeight = 0.025f;

  ballTouchesNet = false;

  scene3D = GetScene3D();

  Log(e_Notice, "Ball", "Ball", "Loading ball object");

  ObjectLoader loader;
  ballNode = loader.LoadObject(scene3D, "media/objects/balls/generic.object");
  match->GetDynamicNode()->AddNode(ballNode);

  std::list < blunted::IntrusivePtr<Geometry> > children;
  ballNode->GetObjects<Geometry>(e_ObjectType_Geometry, children);
  ball = (*children.begin());


  Log(e_Notice, "Ball", "Ball", "Loading ball sounds");


  // ball sound

  blunted::IntrusivePtr < Resource<SoundBuffer> > soundBufferRes = ResourceManagerPool::GetInstance().GetManager<SoundBuffer>(e_ResourceType_SoundBuffer)->Fetch("media/sounds/ballsound.wav", true, true);
  sound = blunted::static_pointer_cast<Sound>(ObjectFactory::GetInstance().CreateObject("ballsound", e_ObjectType_Sound));
  scene3D->CreateSystemObjects(sound);
  sound->SetSoundBuffer(soundBufferRes);
  sound->SetGain(0.7f * GetConfiguration()->GetReal("audio_volume", 0.5f));
  sound->SetLoop(false);
  scene3D->AddObject(sound);


  // goal post sound

  soundBufferRes = ResourceManagerPool::GetInstance().GetManager<SoundBuffer>(e_ResourceType_SoundBuffer)->Fetch("media/sounds/goalpost.wav", true, true);
  goalpostsound = blunted::static_pointer_cast<Sound>(ObjectFactory::GetInstance().CreateObject("goalpostsound", e_ObjectType_Sound));
  scene3D->CreateSystemObjects(goalpostsound);
  goalpostsound->SetSoundBuffer(soundBufferRes);
  goalpostsound->SetGain(0.7f * GetConfiguration()->GetReal("audio_volume", 0.5f));
  goalpostsound->SetLoop(false);
  scene3D->AddObject(goalpostsound);


  CalculatePrediction();
}

Ball::~Ball() {
  match->GetDynamicNode()->DeleteNode(ballNode);
  scene3D->DeleteObject(sound);
  scene3D->DeleteObject(goalpostsound);
  sound.reset();
  goalpostsound.reset();
}

void Ball::GetPredictionArray(Vector3 *target) {
  memcpy(target, predictions, sizeof(Vector3) * ballPredictionSize_ms / 10);
}

Vector3 Ball::GetMovement() {
  // meters / sec
  return momentum;
}

void Ball::Touch(const Vector3 &target) {

  if (positionBuffer.coords[2] < 0.11f) positionBuffer.coords[2] = 0.11f;

  SetMomentum(target);

  // recalculate prediction
  CalculatePrediction();
  match->UpdateLatestMentalImageBallPredictions();

  match->GetTeam(0)->UpdatePossessionStats();
  match->GetTeam(1)->UpdatePossessionStats();
}

void Ball::SetPosition(const Vector3 &target) {
  positionBuffer.Set(target);
  momentum.Set(0);
  SetRotation(0, 0, 0, 1.0);
  ballPosHistory.clear();
  previousMomentum = momentum;
  previousPosition = positionBuffer;
  if (match && match->IsLabNetEnabled()) {
    match->GetLabBoxNet().ResetBallSideTracking();
  }
}

void Ball::SetMomentum(const Vector3 &target) {
  momentum.Set(target);
  CalculatePrediction();
}

void Ball::SetRotation(radian x, radian y, radian z, float bias) { // radians per second for each axis
  Quaternion rotX;
  rotX.SetAngleAxis(clamp(x * 0.001f, -pi * 0.49f, pi * 0.49f), Vector3(-1, 0, 0));
  Quaternion rotY;
  rotY.SetAngleAxis(clamp(y * 0.001f, -pi * 0.49f, pi * 0.49f), Vector3(0, 1, 0));
  Quaternion rotZ;
  rotZ.SetAngleAxis(clamp(z * 0.001f, -pi * 0.49f, pi * 0.49f), Vector3(0, 0, 1));

  Quaternion tmpRotation_ms = rotX * rotY * rotZ;
  rotation_ms = rotation_ms.GetSlerped(bias, tmpRotation_ms);

  CalculatePrediction();
}

void Ball::SetRotation(const Vector3 &rot, float bias) { // radians per second for each axis
  SetRotation(rot.coords[0], rot.coords[1], rot.coords[2], bias);
}

BallSpatialInfo Ball::CalculatePrediction(bool stepCoupledNet) {

  Vector3 newMomentum;
  Quaternion newRotation_ms;


  // fill predictions

  Vector3 nextPos = positionBuffer;
  Quaternion nextOrientation = orientationBuffer;
  Vector3 momentumPredict = momentum;
  Quaternion rotationPredict_ms = rotation_ms;

  predictions[0] = nextPos;

  bool drag_enabled = true;
  bool groundFriction_enabled = true;
  bool woodwork_enabled = true;
  bool netting_enabled = true;
  bool groundRotationEffects_enabled = true;
  bool swerve_enabled = true;

  float timeStep = 0.01f;//0.001f; // seconds
  bool autoDegrade_timeStep = false;

  //printf("timestep: %i\n", int(timeStep * 1000.0f));
  bool firstTime = true;

  ballTouchesNet = false;

  // Extract world-space angular velocity (rad/s) once; track directly across steps
  // to avoid per-step Euler/Quaternion drift and missing-dt spin-snap bugs.
  Vector3 omega;
  rotationPredict_ms.GetAngles(omega.coords[0], omega.coords[1], omega.coords[2]);
  omega *= 1000.0f;

  const float ballRadius = 0.11f;
  const float postRadius = 0.07f;
  const float dragLow = 0.023f;       // subcritical drag below ~10 m/s
  const float aeroFactor = 0.0542f;   // rho * pi * R^2 / (2 * m) for FIFA size-5 ball
  const float magnusClMax = 0.30f;    // aerodynamic lift saturation C_L max
  const float magnusS0 = 0.25f;       // spin-ratio half-saturation S_0
  const float airSpinDecay = 0.22f;   // fractional spin decay in air (1/s)
  const float turfZSpinDecay = 1.2f;  // torsional omega.z decay on grass (1/s)

  for (unsigned int predictTime_ms = int(timeStep * 1000.0f); predictTime_ms < ballPredictionSize_ms; predictTime_ms += int(timeStep * 1000.0f)) {

    float impactFactor = 0.0f;


    // gravity

    // vz = vz0 + g * t
    momentumPredict.coords[2] = momentumPredict.coords[2] + gravity * timeStep;


    // Reynolds-dependent air resistance (subcritical dragLow below 10 m/s -> drag above 15 m/s)

    float momentumVelo = momentumPredict.GetLength();
    if (drag_enabled && momentumVelo > 1e-4f) {
      float reBlend = NormalizedClamp(momentumVelo, 10.0f, 15.0f);
      float kD = dragLow * (1.0f - reBlend) + drag * reBlend;
      float momentumVeloDragged = std::max(0.0f, momentumVelo - kD * momentumVelo * momentumVelo * timeStep);
      momentumPredict = momentumPredict * (momentumVeloDragged / momentumVelo);
    }


    // bounce

    if (nextPos.coords[2] < ballRadius) {
      if (momentumPredict.coords[2] < 0.0f) {
        impactFactor = NormalizedClamp(-momentumPredict.coords[2] - 0.5f, 0.0f, 12.0f);
        momentumPredict.coords[2] = -momentumPredict.coords[2] * bounce;
        momentumPredict.coords[2] = std::max(momentumPredict.coords[2] - linearBounce, 0.0f);
      }

      nextPos.coords[2] = ballRadius;
    }

    // Grass contact only when skimming/rolling (vel.z <= 0.5 prevents Tick-1 takeoff from
    // flipping backspin into downward topspin).
    float ballBottom = nextPos.coords[2] - ballRadius;
    float grassInfluenceBias = clamp(1.0f - (ballBottom / grassHeight), 0.0f, 1.0f);
    grassInfluenceBias = std::pow(grassInfluenceBias, 0.7f);
    bool onGrass = (nextPos.coords[2] <= ballRadius + grassHeight) && (momentumPredict.coords[2] <= 0.5f);


    // ground friction

    if (onGrass && groundFriction_enabled) {
      float adaptedFriction = friction * grassInfluenceBias;
      const float effectiveLinearFriction =
          (match && match->GetBallTouchDebug().linearFrictionOverride > 0.0f)
              ? match->GetBallTouchDebug().linearFrictionOverride
              : linearFriction;

      Vector3 xy = momentumPredict.Get2D();
      float velo = xy.GetLength();

      if (velo > 1e-4f) {
        float newVelo = velo - adaptedFriction * velo * velo * timeStep;
        newVelo = std::max(newVelo - (effectiveLinearFriction * grassInfluenceBias * timeStep), 0.0f);
        xy = xy * (newVelo / velo);
        momentumPredict.coords[0] = xy.coords[0];
        momentumPredict.coords[1] = xy.coords[1];
      }
    }


    // ground rotation coupling & aerodynamic spin decay

    if (onGrass && groundRotationEffects_enabled) {
      // Natural rolling angular velocity: +X motion rolls around +Y; +Y motion rolls around -X.
      float targetOmegaX = -momentumPredict.coords[1] / ballRadius;
      float targetOmegaY =  momentumPredict.coords[0] / ballRadius;

      // Gentle spin-to-velocity transfer on grass / impact (avoids 27-45% dead-drop bounce).
      float rotVelX =  omega.coords[1] * ballRadius;
      float rotVelY = -omega.coords[0] * ballRadius;
      float rotBias = clamp(0.015f * grassInfluenceBias + 0.06f * impactFactor, 0.0f, 0.25f);
      momentumPredict.coords[0] = momentumPredict.coords[0] * (1.0f - rotBias) + rotVelX * rotBias;
      momentumPredict.coords[1] = momentumPredict.coords[1] * (1.0f - rotBias) + rotVelY * rotBias;

      // Converge X/Y roll toward turf speed (properly scaled by timeStep).
      float rollRate = clamp((6.0f + impactFactor * 14.0f) * grassInfluenceBias * timeStep, 0.0f, 1.0f);
      omega.coords[0] += (targetOmegaX - omega.coords[0]) * rollRate;
      omega.coords[1] += (targetOmegaY - omega.coords[1]) * rollRate;

      // Torsional omega.z decays gradually on turf, allowing curled ground shots & passes.
      omega.coords[2] *= std::exp(-turfZSpinDecay * grassInfluenceBias * timeStep);
    } else if (groundRotationEffects_enabled) {
      omega *= std::exp(-airSpinDecay * timeStep);
    }


    // saturating aerodynamic magnus effect (swerve)

    if (swerve_enabled) {
      if (!onGrass) {
        // Airborne: full 3D saturating Magnus (omega x v).
        float vMag = momentumPredict.GetLength();
        if (vMag > 0.5f) {
          Vector3 cross = omega.GetCrossProduct(momentumPredict);
          float crossMag = cross.GetLength();
          if (crossMag > 1e-4f) {
            float omegaPerp = crossMag / vMag;
            float spinRatio = (omegaPerp * ballRadius) / vMag;
            float cl = magnusClMax * (spinRatio / (spinRatio + magnusS0));
            float aMag = aeroFactor * cl * vMag * vMag;
            momentumPredict += (cross / crossMag) * (aMag * timeStep);
          }
        }
      } else {
        // On grass: horizontal lateral Magnus from omega.z only (zero vertical push -> zero micro-hops).
        float vHoriz = momentumPredict.Get2D().GetLength();
        float wz = fabs(omega.coords[2]);
        if (vHoriz > 1.0f && wz > 0.5f) {
          Vector3 spinZ(0.0f, 0.0f, omega.coords[2]);
          Vector3 v2d(momentumPredict.coords[0], momentumPredict.coords[1], 0.0f);
          Vector3 cross = spinZ.GetCrossProduct(v2d);
          float crossMag = cross.GetLength();
          if (crossMag > 1e-4f) {
            float spinRatio = (wz * ballRadius) / vHoriz;
            float cl = magnusClMax * (spinRatio / (spinRatio + magnusS0));
            float aMag = aeroFactor * cl * vHoriz * vHoriz * 0.85f;
            momentumPredict += (cross / crossMag) * (aMag * timeStep);
          }
        }
      }
    }


    // swept rigid-body woodwork collision (posts + crossbar) on first step

    bool woodworkHit = false;
    if (firstTime && woodwork_enabled) {
      const float hitR = ballRadius + postRadius;
      const float hitR2 = hitR * hitR;
      const float woodRestit = 0.78f;
      const float woodTangential = 0.96f;
      const Vector3 stepStart = nextPos;
      const Vector3 stepEnd = nextPos + momentumPredict * timeStep;
      const float side = (stepStart.coords[0] < 0.0f) ? -1.0f : 1.0f;

      // Posts (vertical cylinders at x = side * pitchHalfW, y = +-goalHalfWidth)
      if (std::min(stepStart.coords[2], stepEnd.coords[2]) < goalHeight + hitR) {
        const float px = side * pitchHalfW;
        for (int sy = -1; sy <= 1; sy += 2) {
          const float py = sy * goalHalfWidth;
          const float sx0 = stepStart.coords[0] - px;
          const float sy0 = stepStart.coords[1] - py;
          const float dx = stepEnd.coords[0] - stepStart.coords[0];
          const float dy = stepEnd.coords[1] - stepStart.coords[1];
          const float segLen2 = dx * dx + dy * dy;
          float t = 0.0f;
          if (segLen2 > 1e-8f) {
            t = clamp(-(sx0 * dx + sy0 * dy) / segLen2, 0.0f, 1.0f);
          }
          const float cx = sx0 + dx * t;
          const float cy = sy0 + dy * t;
          const float dist2 = cx * cx + cy * cy;
          if (dist2 < hitR2) {
            const float dist = std::sqrt(dist2);
            Vector3 normal = (dist > 1e-5f) ? Vector3(cx / dist, cy / dist, 0.0f) : Vector3(-side, 0.0f, 0.0f);
            const float vn = momentumPredict.coords[0] * normal.coords[0] + momentumPredict.coords[1] * normal.coords[1];
            const float zAtHit = stepStart.coords[2] + (stepEnd.coords[2] - stepStart.coords[2]) * t;
            nextPos.coords[0] = px + normal.coords[0] * (hitR + 0.002f);
            nextPos.coords[1] = py + normal.coords[1] * (hitR + 0.002f);
            nextPos.coords[2] = zAtHit;
            if (vn < 0.0f) {
              const float vtX = (momentumPredict.coords[0] - vn * normal.coords[0]) * woodTangential;
              const float vtY = (momentumPredict.coords[1] - vn * normal.coords[1]) * woodTangential;
              momentumPredict.coords[0] = vtX - woodRestit * vn * normal.coords[0];
              momentumPredict.coords[1] = vtY - woodRestit * vn * normal.coords[1];
            }
            nextPos += momentumPredict * ((1.0f - t) * timeStep);
            woodworkHit = true;
            break;
          }
        }
      }

      // Crossbar (horizontal cylinder along Y at x = side * pitchHalfW, z = goalHeight)
      if (!woodworkHit && std::min(fabs(stepStart.coords[1]), fabs(stepEnd.coords[1])) < goalHalfWidth + hitR) {
        const float cx0 = side * pitchHalfW;
        const float cz0 = goalHeight;
        const float sx0 = stepStart.coords[0] - cx0;
        const float sz0 = stepStart.coords[2] - cz0;
        const float dx = stepEnd.coords[0] - stepStart.coords[0];
        const float dz = stepEnd.coords[2] - stepStart.coords[2];
        const float segLen2 = dx * dx + dz * dz;
        float t = 0.0f;
        if (segLen2 > 1e-8f) {
          t = clamp(-(sx0 * dx + sz0 * dz) / segLen2, 0.0f, 1.0f);
        }
        const float rx = sx0 + dx * t;
        const float rz = sz0 + dz * t;
        const float dist2 = rx * rx + rz * rz;
        if (dist2 < hitR2) {
          const float dist = std::sqrt(dist2);
          Vector3 normal = (dist > 1e-5f) ? Vector3(rx / dist, 0.0f, rz / dist) : Vector3(-side, 0.0f, 0.0f);
          const float vn = momentumPredict.coords[0] * normal.coords[0] + momentumPredict.coords[2] * normal.coords[2];
          const float yAtHit = stepStart.coords[1] + (stepEnd.coords[1] - stepStart.coords[1]) * t;
          nextPos.coords[0] = cx0 + normal.coords[0] * (hitR + 0.002f);
          nextPos.coords[1] = yAtHit;
          nextPos.coords[2] = cz0 + normal.coords[2] * (hitR + 0.002f);
          if (vn < 0.0f) {
            const float vtX = (momentumPredict.coords[0] - vn * normal.coords[0]) * woodTangential;
            const float vtZ = (momentumPredict.coords[2] - vn * normal.coords[2]) * woodTangential;
            momentumPredict.coords[0] = vtX - woodRestit * vn * normal.coords[0];
            momentumPredict.coords[2] = vtZ - woodRestit * vn * normal.coords[2];
          }
          nextPos += momentumPredict * ((1.0f - t) * timeStep);
          woodworkHit = true;
        }
      }

      if (woodworkHit) {
        goalpostsound->SetGain(clamp(momentumPredict.GetLength() * 0.05f, 0.01f, 1.0f) * 0.5f * GetConfiguration()->GetReal("audio_volume", 0.5f));
        goalpostsound->Poke(e_SystemType_Audio);
      }
    }


    // netting (two-sided, swept): the ball cannot cross a goal-net plane within a step - it is
    // placed on the surface and its normal velocity is absorbed (NET_BOUNCE). Works from inside
    // the goal and from outside, so the ball never tunnels through or renders past the net
    // (spec §13 findings, #38). Runs on the first prediction step only.

    bool handledByLabNet = false;
    if (predictTime_ms <= 10 && netting_enabled && match && match->IsLabNetEnabled()) {
      if (stepCoupledNet) {
        // Goal 1 (+X goal used by keeper_v2_lab): local (x, y, z) = (match.y, match.z, match.x - pitchHalfW)
        const Vector3 localPos(nextPos.coords[1], nextPos.coords[2], nextPos.coords[0] - pitchHalfW);
        const Vector3 localVel(momentumPredict.coords[1], momentumPredict.coords[2], momentumPredict.coords[0]);
        const boxnet::StepResult res = match->GetLabBoxNet().StepCoupled(
            localPos, localVel, !woodworkHit, timeStep, match->GetLabNetCapsules());
        if (!woodworkHit) {
          nextPos.Set(pitchHalfW + res.ballPos.coords[2], res.ballPos.coords[0], res.ballPos.coords[1]);
          momentumPredict.Set(res.ballVel.coords[2], res.ballVel.coords[0], res.ballVel.coords[1]);
          handledByLabNet = true;
          if (res.touchedNet) {
            ballTouchesNet = true;
            // Gentle twine-leather spin damping on contact.
            omega *= 0.90f;
          }
        }
      }
    } else if (predictTime_ms <= 10 && netting_enabled && !woodworkHit) {

      const float r = ballRadius;
      const signed int side = signSide(nextPos.coords[0]);
      const float hw = goalHalfWidth;
      const float gh = goalHeight;
      const float line = pitchHalfW;
      const float back = line + goalDepth;
      const float ax0 = side * nextPos.coords[0];
      const float ay0 = nextPos.coords[1];
      const float az0 = nextPos.coords[2];
      const bool netZoneX = ax0 > line - r && ax0 < back + r; // behind the goal line, up to the net
      const bool frameYZ = fabs(ay0) < hw + r && az0 < gh + r;
      bool hit = false;

      // rear net (x = back): keep the ball on whichever side it is on
      if (frameYZ) {
        const float vOut = momentumPredict.coords[0] * side;
        const float axEnd = ax0 + vOut * timeStep;
        if (ax0 < back && axEnd > back - r) {
          nextPos.coords[0] = side * (back - r);
          momentumPredict.coords[0] = -momentumPredict.coords[0] * NET_BOUNCE;
          hit = true;
        } else if (ax0 >= back && axEnd < back + r) {
          nextPos.coords[0] = side * (back + r);
          momentumPredict.coords[0] = -momentumPredict.coords[0] * NET_BOUNCE;
          hit = true;
        }
      }

      // side nets (y = +-hw)
      if (netZoneX && az0 < gh + r) {
        for (int s = -1; s <= 1; s += 2) {
          const float ays = ay0 * s;
          const float vOut = momentumPredict.coords[1] * s;
          const float ayEnd = ays + vOut * timeStep;
          if (ays < hw && ayEnd > hw - r) {
            nextPos.coords[1] = s * (hw - r);
            momentumPredict.coords[1] = -momentumPredict.coords[1] * NET_BOUNCE;
            hit = true;
          } else if (ays >= hw && ayEnd < hw + r) {
            nextPos.coords[1] = s * (hw + r);
            momentumPredict.coords[1] = -momentumPredict.coords[1] * NET_BOUNCE;
            hit = true;
          }
        }
      }

      // top net (z = gh)
      if (netZoneX && fabs(ay0) < hw + r) {
        const float vz = momentumPredict.coords[2];
        const float azEnd = az0 + vz * timeStep;
        if (az0 < gh && azEnd > gh - r) {
          nextPos.coords[2] = gh - r;
          momentumPredict.coords[2] = -momentumPredict.coords[2] * NET_BOUNCE;
          hit = true;
        } else if (az0 >= gh && azEnd < gh + r) {
          nextPos.coords[2] = gh + r;
          momentumPredict.coords[2] = -momentumPredict.coords[2] * NET_BOUNCE;
          hit = true;
        }
      }

      if (hit) ballTouchesNet = true;

    } // </goal collisions>


    // predict next ms

    if (!woodworkHit && !handledByLabNet) {
      nextPos += momentumPredict * timeStep;
    }

    if (predictTime_ms == 10) {
      float spinMag = omega.GetLength();
      if (spinMag > 1e-4f) {
        Quaternion dq;
        dq.SetAngleAxis(spinMag * timeStep, omega / spinMag);
        nextOrientation = (dq * nextOrientation).GetNormalized();
      }
      Quaternion qx, qy, qz;
      qx.SetAngleAxis(clamp(omega.coords[0] * 0.001f, -pi * 0.49f, pi * 0.49f), Vector3(1, 0, 0));
      qy.SetAngleAxis(clamp(omega.coords[1] * 0.001f, -pi * 0.49f, pi * 0.49f), Vector3(0, 1, 0));
      qz.SetAngleAxis(clamp(omega.coords[2] * 0.001f, -pi * 0.49f, pi * 0.49f), Vector3(0, 0, 1));
      newRotation_ms = qx * qy * qz;
      newMomentum = momentumPredict;
      orientPrediction = nextOrientation;
    }

    if (predictTime_ms % 10 == 0) {

      if (autoDegrade_timeStep) {
        if (predictTime_ms == 100) timeStep = 0.005f;
        if (predictTime_ms == 200) timeStep = 0.01f;
        //if (predictTime_ms == 2000) timeStep = 0.04f; can't go above 0.01f, would leave open spaces in array
      }

      predictions[predictTime_ms / 10] = nextPos;
    }

    firstTime = false;
  }

  return BallSpatialInfo(newMomentum, newRotation_ms);
}

Vector3 Ball::GetAveragePosition(unsigned int duration_ms) const {
  std::list<Vector3>::const_reverse_iterator iter = ballPosHistory.rbegin();
  unsigned int total = 0;
  Vector3 averageVec;
  while (iter != ballPosHistory.rend()) {
    averageVec += *iter;
    total++;
    if (total * 10 > duration_ms) break;
    iter++;
  }
  if (total > 0) averageVec /= total; else averageVec = Predict(0);
  return averageVec;
}

void Ball::TriggerBallTouchSound(float gain) {
  float finalGain = gain * 0.6f * GetConfiguration()->GetReal("audio_volume", 0.5f);
  if (finalGain > 0.01f) {
    sound->SetPitch(0.9f + random(0.0f, 0.2f));
    sound->SetGain(finalGain);
    sound->Poke(e_SystemType_Audio);
  }
}

void Ball::Process() {

  if (!IsReleaseVersion() && UserEventManager::GetInstance().GetKeyboardState(GPF_KEY_F9)) {
    Player *player = match->GetTeam(0)->GetDesignatedTeamPossessionPlayer();
    positionBuffer.Set(player->GetPosition() + player->GetDirectionVec() * 0.25f + player->GetMovement() * 0.06f + Vector3(0, 0, 0.2f));
    SetMomentum(player->GetMovement() * 1.2f);
    SetRotation(0, 0, 0);
  }

  BallSpatialInfo spatialInfo = CalculatePrediction(true);
  momentum = spatialInfo.momentum;
  rotation_ms = spatialInfo.rotation_ms;

  positionBuffer = Predict(10);
  orientationBuffer = orientPrediction;

  ballPosHistory.push_back(positionBuffer);
  if (ballPosHistory.size() > ballHistorySize_ms) ballPosHistory.pop_front();

  Vector3 changedMomentum = momentum - previousMomentum;

  previousMomentum = momentum;
  previousPosition = positionBuffer;
}

void Ball::PreparePutBuffers(unsigned long snapshotTime_ms) {
  buf_positionBuffer.SetValue(positionBuffer, snapshotTime_ms);//Predict(0);//positionBuffer;
  buf_orientationBuffer.SetValue(orientationBuffer, snapshotTime_ms);
}

void Ball::FetchPutBuffers(unsigned long putTime_ms) {
  fetchedbuf_positionBuffer = buf_positionBuffer.GetValue(putTime_ms);
  fetchedbuf_orientationBuffer = buf_orientationBuffer.GetValue(putTime_ms);
}

void Ball::Put() {
  ball->SetPosition(fetchedbuf_positionBuffer, false);
  ball->SetRotation(fetchedbuf_orientationBuffer, false);
}

void Ball::ResetSituation(const Vector3 &focusPos) {
  momentum = Vector3(0);
  rotation_ms = QUATERNION_IDENTITY;
  for (unsigned int i = 0; i < ballPredictionSize_ms / 10; i++) {
    predictions[i] = Vector3(focusPos + Vector3(0, 0, 0.11));
  }
  orientPrediction = QUATERNION_IDENTITY;
  ballPosHistory.clear();
  previousMomentum = Vector3(0);
  previousPosition = Vector3(focusPos + Vector3(0, 0, 0.11));
  positionBuffer = Vector3(focusPos + Vector3(0, 0, 0.11));
  orientationBuffer = QUATERNION_IDENTITY;
  ballTouchesNet = false;
  if (match && match->IsLabNetEnabled()) {
    match->GetLabBoxNet().ResetBallSideTracking();
  }
}

void Ball::ProcessState(EnvState *state) {
  state->process(momentum);
  state->process(rotation_ms);
  for (int x = 0; x < sizeof(predictions) / sizeof(predictions[0]); x++) {
    state->process(predictions[x]);
  }
  state->process(orientPrediction);
  int size = ballPosHistory.size();
  state->process(size);
  ballPosHistory.resize(size);
  for (auto &i : ballPosHistory) state->process(i);
  state->process(positionBuffer);
  state->process(orientationBuffer);
  state->process(ballTouchesNet);
}
