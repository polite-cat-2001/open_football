#include "keeper_v2_brain.hpp"

#include <algorithm>
#include <cmath>

#include "../player.hpp"

namespace keeper_v2 {

namespace {

static constexpr float kPi = 3.14159265358979323846f;

inline float ClampF(float v, float lo, float hi) {
  return std::clamp(v, lo, hi);
}

inline float LerpF(float a, float b, float t) {
  return a + (b - a) * t;
}

inline float WrapF(float value, float minVal, float maxVal) {
  const float range = maxVal - minVal;
  if (range <= 0.0f) return minVal;
  float r = std::fmod(value - minVal, range);
  if (r < 0.0f) r += range;
  return r + minVal;
}

inline float Len2D(float x, float y) {
  return std::sqrt(x * x + y * y);
}

inline float LenSq2D(float x, float y) {
  return x * x + y * y;
}

inline blunted::Vector3 LerpVec3(const blunted::Vector3 &a, const blunted::Vector3 &b, float u) {
  return a * (1.0f - u) + b * u;
}

struct PlaneCrossing {
  bool valid = false;
  float t = 0.0f;
  blunted::Vector3 pos{0.0f, 0.0f, 0.0f};
  blunted::Vector3 vel{0.0f, 0.0f, 0.0f};
};

static PlaneCrossing FindPlaneCrossing(const std::vector<TrajPoint> &traj, float planeY) {
  PlaneCrossing out;
  if (traj.size() < 2) return out;
  for (size_t i = 0; i + 1 < traj.size(); ++i) {
    const blunted::Vector3 &p0 = traj[i].pos;
    const blunted::Vector3 &p1 = traj[i + 1].pos;
    const float y0 = p0.coords[1];
    const float y1 = p1.coords[1];
    if ((y0 <= planeY && y1 >= planeY) || (y0 >= planeY && y1 <= planeY)) {
      if (std::fabs(y1 - y0) < 1e-5f) continue;
      const float u = (planeY - y0) / (y1 - y0);
      out.valid = true;
      out.t = LerpF(traj[i].t, traj[i + 1].t, u);
      out.pos = LerpVec3(p0, p1, u);
      out.vel = LerpVec3(traj[i].vel, traj[i + 1].vel, u);
      return out;
    }
  }
  return out;
}

static SavePlan MakeStandWatchPlan(const blunted::Vector3 &interceptPos, float tArrival) {
  SavePlan plan;
  plan.valid = true;
  plan.archetype = Archetype::STAND_WATCH;
  plan.clipId = "idle";
  plan.diveSign = 0;
  plan.wantCatch = false;
  plan.isBallistic = false;
  plan.interceptPos = interceptPos;
  plan.commitTarget = interceptPos;
  plan.tArrival = tArrival;
  plan.reactionS = 0.0f;
  plan.pushoffDur = 0.0f;
  plan.airTimeToTouch = 0.0f;
  plan.launchVel = blunted::Vector3(0.0f, 0.0f, 0.0f);
  plan.pelvisZ0 = 0.90f;
  plan.targetPelvisZ = 0.90f;
  plan.ballSpeed = 0.0f;
  return plan;
}

static SavePlan EvaluateCrossClaim(const blunted::Vector3 &keeperPos,
                                   const std::vector<TrajPoint> &traj,
                                   float gkSkill) {
  SavePlan invalid;
  if (traj.empty()) return invalid;
  const float v0Horiz = Len2D(traj[0].vel.coords[0], traj[0].vel.coords[1]);
  if (v0Horiz > 18.5f) return invalid;

  const PlaneCrossing cg = FindPlaneCrossing(traj, kGoalLineY);
  if (cg.valid) {
    if (std::fabs(cg.pos.coords[0]) <= kGoalHalfW + 0.35f &&
        cg.pos.coords[2] >= 0.0f && cg.pos.coords[2] <= kGoalHeight + 0.45f) {
      return invalid;
    }
  }

  float maxZ = 0.0f;
  for (const TrajPoint &pt : traj) {
    maxZ = std::max(maxZ, pt.pos.coords[2]);
  }
  if (maxZ < 2.45f) return invalid;

  const float claimDepth = LerpF(4.8f, 8.2f, gkSkill);
  const float runSpeed = LerpF(5.2f, 6.8f, gkSkill);

  for (const TrajPoint &pt : traj) {
    const float t = pt.t;
    if (t < 0.42f || t > 1.75f) continue;
    const blunted::Vector3 &p = pt.pos;
    const blunted::Vector3 &v = pt.vel;
    if (v.coords[2] > 1.5f) continue;
    const float depthOffLine = kGoalLineY - p.coords[1];
    if (depthOffLine < 0.8f || depthOffLine > claimDepth) continue;
    if (std::fabs(p.coords[0]) > 5.8f) continue;
    if (p.coords[2] < 1.85f || p.coords[2] > 2.48f) continue;
    const float dx = p.coords[0] - keeperPos.coords[0];
    const float dy = p.coords[1] - keeperPos.coords[1];
    const float horizDist = Len2D(dx, dy);
    if (horizDist > runSpeed * (t - 0.14f)) continue;

    float dirNx = 0.0f;
    float dirNy = -1.0f;
    const float lenSq = dx * dx + dy * dy;
    if (lenSq > 0.01f) {
      const float inv = 1.0f / std::sqrt(lenSq);
      dirNx = dx * inv;
      dirNy = dy * inv;
    }
    const float pushDur = 0.14f;
    const float pelvisZ0 = 0.88f;
    const float targetPelvisZ = ClampF(p.coords[2] - 0.88f, 1.12f, 1.56f);
    const float hUp = std::max(0.24f, targetPelvisZ - pelvisZ0);
    const float vz = ClampF(std::sqrt(2.0f * kGravity * hUp), 2.35f, 3.80f);
    const float tToPeak = vz / kGravity;
    const float reactS = 0.12f;
    const float approachDur = std::max(0.0f, (t - reactS) - (pushDur + tToPeak));
    const float airT = (approachDur > 0.01f) ? tToPeak : ClampF(t - reactS - pushDur, 0.24f, 0.55f);
    const float remDistForAir = std::max(0.0f, horizDist - approachDur * 3.8f);
    const float vHoriz = ClampF(remDistForAir / std::max(0.22f, airT), 0.0f, std::min(runSpeed, 3.6f));

    SavePlan plan;
    plan.valid = true;
    plan.archetype = Archetype::CROSS_CLAIM;
    plan.clipId = (horizDist > 1.2f) ? "catch_out_jump" : "catch_top_jump";
    plan.diveSign = 0;
    plan.wantCatch = true;
    plan.isBallistic = true;
    plan.interceptPos = p;
    plan.commitTarget = p;
    plan.tArrival = t;
    plan.reactionS = reactS;
    plan.approachDur = approachDur;
    plan.approachTarget = blunted::Vector3(p.coords[0], p.coords[1], 0.0f);
    plan.tToPeak = tToPeak;
    plan.pushoffDur = pushDur;
    plan.airTimeToTouch = airT;
    plan.launchVel = blunted::Vector3(dirNx * vHoriz, dirNy * vHoriz, vz);
    plan.pelvisZ0 = pelvisZ0;
    plan.targetPelvisZ = targetPelvisZ;
    plan.ballSpeed = v.GetLength();
    return plan;
  }
  return invalid;
}

static SavePlan PlanLobSave(const blunted::Vector3 &keeperPos,
                            float keeperYaw,
                            const std::vector<TrajPoint> &traj,
                            const PlaneCrossing &crossG,
                            float gkSkill,
                            float reactionS,
                            const PlanConfig &cfg) {
  const bool skipApp = cfg.skipApproach;
  const float backSpd = LerpF(2.45f, 3.05f, gkSkill);
  const float sideSpd = LerpF(3.35f, 3.95f, gkSkill);
  const float maxReachZ = LerpF(2.58f, 2.74f, gkSkill);
  const float pushDur = 0.12f;
  const float nomJumpT = 0.34f;

  PlaneCrossing bestPt;
  float bestScore = 9999.0f;
  float bestRemD = 99.0f;
  PlaneCrossing fallbackPt = crossG;
  float fallbackScore = 9999.0f;

  for (const TrajPoint &pt : traj) {
    const float t = pt.t;
    const blunted::Vector3 &p = pt.pos;
    const blunted::Vector3 &v = pt.vel;
    if (p.coords[1] > kGoalLineY + 0.04f) break;
    if (t < reactionS + 0.14f) continue;

    const float dx = p.coords[0] - keeperPos.coords[0];
    const float dy = p.coords[1] - keeperPos.coords[1];
    const float dXY = Len2D(dx, dy);
    const bool goingBack = (p.coords[1] > keeperPos.coords[1] + 0.25f);
    const float moveSpd = goingBack ? backSpd : sideSpd;
    const float tRun = skipApp ? 0.0f : std::max(0.0f, (t - reactionS) - (pushDur + nomJumpT));
    const float remD = std::max(0.0f, dXY - tRun * moveSpd);

    const float fbSc = remD * 1.4f + std::fabs(p.coords[2] - 2.45f) * 1.6f + (v.coords[2] > 0.5f ? 0.6f : 0.0f);
    if (fbSc < fallbackScore && p.coords[2] >= 1.45f && p.coords[2] <= 3.65f &&
        p.coords[1] >= keeperPos.coords[1] - 2.0f) {
      fallbackScore = fbSc;
      fallbackPt.valid = true;
      fallbackPt.t = t;
      fallbackPt.pos = p;
      fallbackPt.vel = v;
    }

    if (p.coords[2] > maxReachZ || p.coords[2] < 1.35f) continue;
    if (v.coords[2] > 2.2f) continue;
    const float zPref = std::fabs(p.coords[2] - 2.05f) * 0.55f + std::max(0.0f, p.coords[2] - 2.38f) * 2.2f;
    const float sc = remD * 1.6f + zPref;
    if (sc < bestScore) {
      bestScore = sc;
      bestRemD = remD;
      bestPt.valid = true;
      bestPt.t = t;
      bestPt.pos = p;
      bestPt.vel = v;
    }
  }

  const PlaneCrossing &chosen = (bestPt.valid && bestRemD <= 1.35f) ? bestPt : fallbackPt;
  const blunted::Vector3 ip = chosen.pos;
  // Never force a high TIP_OVER / SET_CATCH_TOP leap if the looping shot actually drops below
  // chest/shoulder height by the time it reaches the keeper — fall back to normal height classifier!
  if (!chosen.valid || ip.coords[2] < 1.45f) {
    return SavePlan();
  }
  const float tArr = chosen.t;
  const blunted::Vector3 vArr = chosen.vel;
  const float speedArr = vArr.GetLength();
  const float d2x = ip.coords[0] - keeperPos.coords[0];
  const float d2y = ip.coords[1] - keeperPos.coords[1];
  const float dXYChosen = Len2D(d2x, d2y);
  const float leftX = std::cos(keeperYaw);
  const float leftY = std::sin(keeperYaw);
  const float latProj = d2x * leftX + d2y * leftY;
  const int diveSign = (latProj >= 0.0f) ? 1 : -1;

  const bool canCleanCatch = cfg.allowStandingCatch && bestPt.valid && bestRemD <= 0.44f &&
                             ip.coords[2] >= 1.15f && ip.coords[2] <= 2.28f &&
                             speedArr <= 14.5f && ip.coords[1] <= kGoalLineY - 0.22f;
  const Archetype arch = canCleanCatch ? Archetype::SET_CATCH_TOP : Archetype::TIP_OVER;
  const bool wantCatch = canCleanCatch;
  // mixamo_catch_top_jump holds hands ~24 cm in front of pelvis; offset the keeper's pelvis
  // 24 cm deeper toward the goal line so his raised gloves meet steep descending lobs dead-on!
  const float bodyTargetY = canCleanCatch
      ? ClampF(ip.coords[1] + 0.24f, kGoalLineY - 12.5f, kGoalLineY - 0.14f)
      : ClampF(ip.coords[1], kGoalLineY - 12.5f, kGoalLineY - 0.18f);
  const float d2xBody = ClampF(ip.coords[0], -kGoalHalfW + 0.30f, kGoalHalfW - 0.30f) - keeperPos.coords[0];
  const float d2yBody = bodyTargetY - keeperPos.coords[1];
  const float dXYBody = Len2D(d2xBody, d2yBody);
  std::string clipId = (diveSign >= 0) ? "tip_over" : "tip_over_r";
  if (canCleanCatch) {
    clipId = (dXYChosen > 1.25f && !skipApp) ? "catch_out_jump" : "catch_top_jump";
  }

  const float pelvisZ0 = 0.86f;
  const float targetPelvisZ = ClampF(ip.coords[2] - 0.96f, 1.05f, 1.46f);
  const float hUp = std::max(0.24f, targetPelvisZ - pelvisZ0);
  const float launchVz = ClampF(std::sqrt(2.0f * kGravity * hUp), 2.35f, 3.65f);
  const float tToPeak = launchVz / kGravity;
  const float tAvail = std::max(0.16f, tArr - reactionS);
  float approachDur = 0.0f;
  if (!skipApp) {
    const float surplus = tAvail - (pushDur + tToPeak);
    if (surplus > 0.045f) approachDur = surplus;
  }
  const float airT = (approachDur > 0.01f) ? tToPeak : ClampF(tAvail - pushDur, 0.18f, 0.48f);

  const float maxAirStep = canCleanCatch ? 0.88f : 1.02f;
  const float remForAir = std::max(0.0f, dXYBody - approachDur * backSpd * 0.85f);
  const float vHoriz = ClampF(remForAir / std::max(0.18f, airT), 0.0f,
                              std::min(2.95f, maxAirStep / std::max(0.25f, airT * 1.75f)));
  float dirNx = 0.0f;
  float dirNy = 1.0f;
  if (dXYBody > 0.05f) {
    dirNx = d2xBody / dXYBody;
    dirNy = d2yBody / dXYBody;
  }

  SavePlan plan;
  plan.valid = true;
  plan.isLob = true;
  plan.archetype = arch;
  plan.clipId = clipId;
  plan.diveSign = diveSign;
  plan.wantCatch = wantCatch;
  plan.forceTwoHands = wantCatch;
  plan.isBallistic = true;
  plan.interceptPos = ip;
  plan.commitTarget = ip;
  plan.tArrival = tArr;
  plan.reactionS = reactionS;
  plan.approachDur = approachDur;
  plan.approachTarget = blunted::Vector3(
      ClampF(ip.coords[0], -kGoalHalfW + 0.30f, kGoalHalfW - 0.30f),
      bodyTargetY,
      0.0f);
  plan.tToPeak = tToPeak;
  plan.pushoffDur = pushDur;
  plan.airTimeToTouch = airT;
  plan.launchVel = blunted::Vector3(dirNx * vHoriz, dirNy * vHoriz, launchVz);
  plan.diveYaw = keeperYaw;
  plan.pelvisZ0 = pelvisZ0;
  plan.targetPelvisZ = targetPelvisZ;
  plan.ballSpeed = speedArr;
  plan.cfg = cfg;
  plan.cfg.wasLobPlan = true;
  return plan;
}

static PlaneCrossing FindPenaltyChipRunoutIntercept(const blunted::Vector3 &keeperPos,
                                                    const std::vector<TrajPoint> &traj,
                                                    float reactionS,
                                                    float gkSkill) {
  const float runSpd = LerpF(3.45f, 4.35f, gkSkill);
  PlaneCrossing best;
  float bestScore = -999.0f;
  for (const TrajPoint &pt : traj) {
    const blunted::Vector3 &p = pt.pos;
    const float t = pt.t;
    const blunted::Vector3 &v = pt.vel;
    if (p.coords[1] > kGoalLineY - 0.18f) break;
    if (p.coords[1] < kGoalLineY - 3.20f) continue;
    if (p.coords[2] < 0.30f || p.coords[2] > 2.38f) continue;
    if (std::fabs(p.coords[0]) > kGoalHalfW + 0.15f) continue;
    const float prepT = (p.coords[2] > 1.88f) ? 0.30f : ((p.coords[2] > 1.30f) ? 0.28f : 0.24f);
    const float availRunT = t - reactionS - prepT;
    if (availRunT < 0.05f) continue;
    const float d2 = Len2D(p.coords[0] - keeperPos.coords[0], p.coords[1] - keeperPos.coords[1]);
    const float reqRunT = std::max(0.0f, d2 - 0.22f) / runSpd;
    if (reqRunT > availRunT) continue;
    const float marginS = availRunT - reqRunT;
    const float offLine = kGoalLineY - p.coords[1];
    const float heightBonus = (p.coords[2] >= 0.65f && p.coords[2] <= 1.85f) ? 1.4f
                            : ((p.coords[2] <= 2.25f) ? 0.55f : 0.15f);
    const float lineBonus = ClampF(offLine / 1.4f, 0.0f, 1.0f) * 0.90f;
    const float score = heightBonus + lineBonus + std::min(marginS, 0.35f) * 1.2f - std::max(0.0f, offLine - 2.1f) * 0.6f;
    if (score > bestScore) {
      bestScore = score;
      best.valid = true;
      best.pos = p;
      best.vel = v;
      best.t = t;
    }
  }
  return best;
}

static PlaneCrossing FindBestOpenPlayIntercept(const std::vector<TrajPoint> &traj,
                                               const blunted::Vector3 &keeperPos,
                                               float reactionS,
                                               const PlaneCrossing &crossG) {
  const float minT = reactionS + 0.14f;
  const float maxT = crossG.valid ? crossG.t : 2.0f;
  PlaneCrossing best;
  float bestScore = 9999.0f;
  for (const TrajPoint &pt : traj) {
    const float t = pt.t;
    if (t > maxT + 0.01f) break;
    const blunted::Vector3 &p = pt.pos;
    if (p.coords[1] > kGoalLineY + 0.02f) break;
    if (p.coords[1] < keeperPos.coords[1] - 0.30f) continue;
    if (p.coords[2] > 2.55f) continue;
    const float d2 = Len2D(p.coords[0] - keeperPos.coords[0], p.coords[1] - keeperPos.coords[1]);
    const float timePen = std::max(0.0f, minT - t) * 7.5f;
    const float heightPen = std::max(0.0f, p.coords[2] - 2.22f) * 8.0f;
    const float score = d2 + timePen + heightPen;
    if (score < bestScore) {
      bestScore = score;
      best.valid = true;
      best.t = t;
      best.pos = p;
      best.vel = pt.vel;
    }
  }
  if (best.valid) return best;
  return crossG;
}

} // namespace

const char *KeeperV2Brain::ArchetypeName(Archetype arch) {
  switch (arch) {
    case Archetype::NONE:              return "NONE";
    case Archetype::STAND_WATCH:       return "STAND_WATCH";
    case Archetype::SET_CATCH_LOW:     return "SET_CATCH_LOW";
    case Archetype::SET_CATCH_MID:     return "SET_CATCH_MID";
    case Archetype::SET_CATCH_HEAD:    return "SET_CATCH_HEAD";
    case Archetype::SET_CATCH_TOP:     return "SET_CATCH_TOP";
    case Archetype::REFLEX_FOOT_BLOCK: return "REFLEX_FOOT_BLOCK";
    case Archetype::COLLAPSE_SAVE:     return "COLLAPSE_SAVE";
    case Archetype::POWER_DIVE_LOW:    return "POWER_DIVE_LOW";
    case Archetype::POWER_DIVE_MID:    return "POWER_DIVE_MID";
    case Archetype::POWER_DIVE_HIGH:   return "POWER_DIVE_HIGH";
    case Archetype::TIP_OVER:          return "TIP_OVER";
    case Archetype::CROSS_CLAIM:       return "CROSS_CLAIM";
    case Archetype::PARRY_CLOSE:       return "PARRY_CLOSE";
    case Archetype::RUSH_SMOTHER:      return "RUSH_SMOTHER";
  }
  return "?";
}

float KeeperV2Brain::ComputeGkSkill(const Player *gk, float cfgGoalkeeperSkill) {
  float baseGk = 0.78f;
  if (gk) {
    baseGk = 0.35f * gk->GetStat("physical_reaction")
           + 0.25f * gk->GetStat("physical_agility")
           + 0.20f * gk->GetStat("mental_defensivepositioning")
           + 0.20f * gk->GetStat("technical_ballcontrol");
  }
  const float cfgSkill = ClampF(cfgGoalkeeperSkill, 0.0f, 1.0f);
  return ClampF(baseGk * (0.65f + 0.70f * cfgSkill), 0.15f, 1.0f);
}

float KeeperV2Brain::GetMaxCatchSpeed(float gkSkill, bool isLowScoop, float tAvail) {
  const float s = ClampF(gkSkill, 0.15f, 1.0f);
  const float prepBonus = ClampF((tAvail - 0.22f) / 0.09f, 0.0f, 1.0f) * (isLowScoop ? 6.0f : 7.8f);
  return (isLowScoop ? LerpF(16.0f, 22.0f, s) : LerpF(20.0f, 26.5f, s)) + prepBonus;
}

BallStepResult KeeperV2Brain::StepBall(const blunted::Vector3 &pos, const blunted::Vector3 &vel,
                                       float dt, float spinZ, float topspin) {
  blunted::Vector3 p = pos;
  blunted::Vector3 v = vel;
  float sz = spinZ;
  float ts = topspin;

  if (p.coords[2] > kBallRadius + 0.005f || v.coords[2] > 0.05f) {
    const float speed = v.GetLength();
    if (speed > 0.01f) {
      const float reBlend = ClampF((speed - 10.0f) / 5.0f, 0.0f, 1.0f);
      const float kD = LerpF(kBallAirDragLow, kBallAirDragHigh, reBlend);
      const float nextSpd = std::max(0.0f, speed - kD * speed * speed * dt);
      v *= (nextSpd / speed);
    }
    const float omegaPerp = std::sqrt(sz * sz + ts * ts);
    if (omegaPerp > 0.1f && speed > 1.5f) {
      const float spinRatio = (omegaPerp * kBallRadius) / speed;
      const float cl = kBallMagnusClMax * (spinRatio / (spinRatio + kBallMagnusS0));
      const float aMag = kBallAeroFactor * cl * speed * speed;
      if (std::fabs(sz) > 0.05f) {
        const float signS = (sz >= 0.0f) ? 1.0f : -1.0f;
        blunted::Vector3 latDir(-v.coords[1] * signS, v.coords[0] * signS, 0.0f);
        const float latSq = latDir.coords[0] * latDir.coords[0] + latDir.coords[1] * latDir.coords[1];
        if (latSq > 1e-4f) {
          latDir *= (1.0f / std::sqrt(latSq));
          v += latDir * (aMag * (std::fabs(sz) / omegaPerp) * dt);
        }
      }
      if (std::fabs(ts) > 0.05f) {
        v.coords[2] -= (aMag * (ts / omegaPerp)) * dt;
      }
      const float spinDecay = std::max(0.0f, 1.0f - kBallAirSpinDecay * dt);
      sz *= spinDecay;
      ts *= spinDecay;
    }
    v.coords[2] -= kGravity * dt;
  } else {
    p.coords[2] = kBallRadius;
    v.coords[2] = 0.0f;
    float hspeed = Len2D(v.coords[0], v.coords[1]);
    if (std::fabs(sz) > 0.5f && hspeed > 1.0f) {
      const float spinRatioG = (std::fabs(sz) * kBallRadius) / hspeed;
      const float clG = kBallMagnusClMax * (spinRatioG / (spinRatioG + kBallMagnusS0));
      const float signSg = (sz >= 0.0f) ? 1.0f : -1.0f;
      blunted::Vector3 latG(-v.coords[1] * signSg, v.coords[0] * signSg, 0.0f);
      const float latSq = latG.coords[0] * latG.coords[0] + latG.coords[1] * latG.coords[1];
      if (latSq > 1e-4f) {
        latG *= (1.0f / std::sqrt(latSq));
        v += latG * (kBallAeroFactor * clG * hspeed * hspeed * 0.85f * dt);
      }
    }
    sz *= std::exp(-1.2f * dt);
    hspeed = Len2D(v.coords[0], v.coords[1]);
    if (hspeed > 0.01f) {
      const float decel = (kBallTurfQuadDrag * hspeed * hspeed + kBallGroundFriction) * dt;
      const float nextH = std::max(0.0f, hspeed - decel);
      const float scale = nextH / hspeed;
      v.coords[0] *= scale;
      v.coords[1] *= scale;
    } else {
      v = blunted::Vector3(0.0f, 0.0f, 0.0f);
    }
  }

  p += v * dt;
  if (p.coords[2] < kBallRadius) {
    p.coords[2] = kBallRadius;
    if (v.coords[2] < -0.65f) {
      v.coords[2] = -v.coords[2] * kBallBounceRestitution;
      v.coords[0] *= 0.88f;
      v.coords[1] *= 0.88f;
      sz *= 0.72f;
      ts *= 0.40f;
    } else {
      v.coords[2] = 0.0f;
      ts = 0.0f;
    }
  }

  BallStepResult out;
  out.pos = p;
  out.vel = v;
  out.spinZ = sz;
  out.topspin = ts;
  return out;
}

std::vector<TrajPoint> KeeperV2Brain::PredictBall(const blunted::Vector3 &ballPos,
                                                  const blunted::Vector3 &ballVel,
                                                  float maxTimeS,
                                                  float spinZ,
                                                  float topspin) {
  std::vector<TrajPoint> out;
  const float dt = 0.01f;
  const int steps = static_cast<int>(std::round(maxTimeS / dt));
  out.reserve(static_cast<size_t>(std::max(1, steps + 1)));

  blunted::Vector3 p = ballPos;
  blunted::Vector3 v = ballVel;
  float sz = spinZ;
  float ts = topspin;

  out.push_back({0.0f, p, v});
  for (int i = 1; i <= steps; ++i) {
    const BallStepResult st = StepBall(p, v, dt, sz, ts);
    p = st.pos;
    v = st.vel;
    sz = st.spinZ;
    ts = st.topspin;
    out.push_back({static_cast<float>(i) * dt, p, v});
    if (p.coords[1] > kGoalLineY + 3.0f) break;
  }
  return out;
}

StanceTarget KeeperV2Brain::ComputeStanceTarget(const blunted::Vector3 &ballPos, bool isPenalty) {
  StanceTarget out;
  if (isPenalty) {
    out.pos = blunted::Vector3(0.0f, kGoalLineY - 0.14f, 0.0f);
    out.yaw = 0.0f;
    out.rushing = false;
    return out;
  }
  const float toBallX = ballPos.coords[0];
  const float toBallY = ballPos.coords[1] - kGoalLineY;
  const float dist = Len2D(toBallX, toBallY);
  if (dist < 0.2f) {
    out.pos = blunted::Vector3(0.0f, kGoalLineY - 1.0f, 0.0f);
    out.yaw = 0.0f;
    out.rushing = false;
    return out;
  }
  const float dirX = toBallX / dist;
  const float dirY = toBallY / dist;
  float depth = ClampF(0.95f + dist * 0.052f, 0.95f, 2.35f);
  if (dist < 10.0f) {
    depth = ClampF(dist * 0.19f, 0.85f, 1.80f);
  }
  const float nearPostBias = ClampF(ballPos.coords[0] * 0.048f, -0.52f, 0.52f);
  const float px = ClampF(dirX * depth + nearPostBias, -kGoalHalfW + 0.55f, kGoalHalfW - 0.55f);
  const float py = ClampF(kGoalLineY + dirY * depth, kGoalLineY - 2.45f, kGoalLineY - 0.45f);
  const float lookX = ballPos.coords[0] - px;
  const float lookY = ballPos.coords[1] - py;
  float yaw = (LenSq2D(lookX, lookY) > 0.01f) ? std::atan2(lookX, -lookY) : 0.0f;
  yaw = ClampF(yaw, -1.15f, 1.15f);

  out.pos = blunted::Vector3(px, py, 0.0f);
  out.yaw = yaw;
  out.rushing = false;
  return out;
}

StanceTarget KeeperV2Brain::ComputeFreeKickStanceTarget(const blunted::Vector3 &ballPos,
                                                        const blunted::Vector3 &wallCenter,
                                                        int wallCount) {
  if (wallCount < 2) {
    return ComputeStanceTarget(ballPos, false);
  }
  const float dyW = wallCenter.coords[1] - ballPos.coords[1];
  float wallCoverX = wallCenter.coords[0];
  if (std::fabs(dyW) > 0.5f) {
    const float tG = (kGoalLineY - ballPos.coords[1]) / dyW;
    if (tG > 0.0f) {
      wallCoverX = ballPos.coords[0] + (wallCenter.coords[0] - ballPos.coords[0]) * tG;
    }
  }
  const float wallSide = (wallCoverX < 0.0f) ? -1.0f : 1.0f;
  const float openShift = ClampF(0.55f + static_cast<float>(wallCount - 2) * 0.08f, 0.55f, 0.72f);
  const float px = -wallSide * openShift;
  const float dist = Len2D(ballPos.coords[0], kGoalLineY - ballPos.coords[1]);
  const float depth = ClampF(0.85f + dist * 0.014f, 0.85f, 1.25f);
  const float py = kGoalLineY - depth;
  const float lookX = ballPos.coords[0] - px;
  const float lookY = ballPos.coords[1] - py;
  const float yaw = ClampF((LenSq2D(lookX, lookY) > 0.01f) ? std::atan2(lookX, -lookY) : 0.0f, -1.15f, 1.15f);

  StanceTarget out;
  out.pos = blunted::Vector3(px, py, 0.0f);
  out.yaw = yaw;
  out.rushing = false;
  return out;
}

StanceTarget KeeperV2Brain::Compute1v1StanceTarget(const blunted::Vector3 &keeperPos,
                                                   const blunted::Vector3 &ballPos,
                                                   const blunted::Vector3 &attackerVel,
                                                   bool allowAutoRush,
                                                   bool forceRush,
                                                   float gkSkill,
                                                   float rushTriggerDist,
                                                   bool shooterWindingUp) {
  const float distToGoal = Len2D(ballPos.coords[0], ballPos.coords[1] - kGoalLineY);
  const float dKb = Len2D(ballPos.coords[0] - keeperPos.coords[0], ballPos.coords[1] - keeperPos.coords[1]);

  if (shooterWindingUp && !forceRush && dKb > 2.6f && dKb < 14.0f) {
    const float lookWX = ballPos.coords[0] - keeperPos.coords[0];
    const float lookWY = ballPos.coords[1] - keeperPos.coords[1];
    const float yawW = (LenSq2D(lookWX, lookWY) > 0.04f) ? std::atan2(lookWX, -lookWY) : 0.0f;
    StanceTarget out;
    out.pos = blunted::Vector3(keeperPos.coords[0], keeperPos.coords[1], 0.0f);
    out.yaw = ClampF(yawW, -2.0f, 2.0f);
    out.rushing = false;
    return out;
  }

  const bool approachingGoal = (attackerVel.coords[1] > 0.75f) || (distToGoal < (rushTriggerDist - 1.5f));
  const bool inCorridor = (std::fabs(ballPos.coords[0]) < 12.5f) && (ballPos.coords[1] < kGoalLineY - 0.8f);
  const bool shouldRush = forceRush || (allowAutoRush && distToGoal <= rushTriggerDist && approachingGoal && inCorridor);
  if (!shouldRush) {
    return ComputeStanceTarget(ballPos, false);
  }

  const float ballLeadX = ballPos.coords[0] + attackerVel.coords[0] * 0.18f;
  const float ballLeadY = ballPos.coords[1] + attackerVel.coords[1] * 0.18f;
  const float gtbX = ballLeadX;
  const float gtbY = ballLeadY - kGoalLineY;
  const float gLen = Len2D(gtbX, gtbY);
  const float gDirX = (gLen > 0.1f) ? (gtbX / gLen) : 0.0f;
  const float gDirY = (gLen > 0.1f) ? (gtbY / gLen) : -1.0f;
  const float stopShort = forceRush ? std::min(0.30f, gLen * 0.25f) : std::min(0.55f, gLen * 0.35f);
  const bool allowSweeperExit = forceRush;
  const float maxHalfX = allowSweeperExit ? 22.0f : 14.0f;
  const float maxDepthY = allowSweeperExit ? 22.0f : 15.8f;
  const float tx = ClampF(ballLeadX - gDirX * stopShort, -maxHalfX, maxHalfX);
  const float ty = ClampF(ballLeadY - gDirY * stopShort, kGoalLineY - maxDepthY, kGoalLineY - 0.55f);
  const float lookX = ballPos.coords[0] - keeperPos.coords[0];
  const float lookY = ballPos.coords[1] - keeperPos.coords[1];
  const float yaw = (LenSq2D(lookX, lookY) > 0.04f)
                        ? std::atan2(lookX, -lookY)
                        : std::atan2(ballPos.coords[0] - tx, -(ballPos.coords[1] - ty));

  StanceTarget out;
  out.pos = blunted::Vector3(tx, ty, 0.0f);
  out.yaw = ClampF(yaw, -2.4f, 2.4f);
  out.rushing = true;
  out.maxSpeed = forceRush
                     ? LerpF(5.65f, 6.50f, ClampF(gkSkill, 0.15f, 1.0f))
                     : LerpF(4.85f, 5.75f, ClampF(gkSkill, 0.15f, 1.0f));
  return out;
}

SavePlan KeeperV2Brain::Plan1v1Smother(const blunted::Vector3 &keeperPos,
                                       float keeperYaw,
                                       const blunted::Vector3 &ballPos,
                                       const blunted::Vector3 &attackerVel,
                                       float gkSkill) {
  const blunted::Vector3 predBall(
      ballPos.coords[0] + attackerVel.coords[0] * 0.14f,
      ballPos.coords[1] + attackerVel.coords[1] * 0.14f,
      kBallRadius + 0.06f);
  const float d2x = predBall.coords[0] - keeperPos.coords[0];
  const float d2y = predBall.coords[1] - keeperPos.coords[1];
  const float dist = Len2D(d2x, d2y);
  const float dirX = (dist > 0.05f) ? (d2x / dist) : std::sin(keeperYaw);
  const float dirY = (dist > 0.05f) ? (d2y / dist) : -std::cos(keeperYaw);
  const float leftX = std::cos(keeperYaw);
  const float leftY = std::sin(keeperYaw);
  const float latProj = d2x * leftX + d2y * leftY;
  const int diveSign = (latProj >= 0.0f) ? 1 : -1;
  std::string clipId = (diveSign > 0) ? "collapse_l" : "collapse_r";
  if (dist > 1.50f) {
    clipId = (diveSign > 0) ? "dive_low_l" : "dive_low_r";
  }
  const float lungeSpd = ClampF(dist / 0.24f, 2.8f, LerpF(4.3f, 5.2f, ClampF(gkSkill, 0.15f, 1.0f)));
  const float diveYaw = std::atan2(dirX, -dirY) - static_cast<float>(diveSign) * 0.42f;
  const float attSpd = attackerVel.GetLength();
  const float tArr = ClampF(dist / std::max(3.6f, lungeSpd + 1.4f), 0.16f, 0.28f);

  SavePlan plan;
  plan.valid = true;
  plan.archetype = Archetype::RUSH_SMOTHER;
  plan.clipId = clipId;
  plan.diveSign = diveSign;
  plan.wantCatch = (attSpd < 8.5f);
  plan.forceTwoHands = true;
  plan.isBallistic = true;
  plan.interceptPos = predBall;
  plan.commitTarget = predBall;
  plan.tArrival = tArr;
  plan.reactionS = 0.0f;
  plan.approachDur = 0.0f;
  plan.approachTarget = keeperPos;
  plan.tToPeak = std::max(0.14f, tArr - 0.06f);
  plan.pushoffDur = 0.075f;
  plan.airTimeToTouch = std::max(0.12f, tArr - 0.075f);
  plan.launchVel = blunted::Vector3(dirX * lungeSpd, dirY * lungeSpd, -0.30f);
  plan.diveYaw = diveYaw;
  plan.pelvisZ0 = 0.72f;
  plan.targetPelvisZ = 0.26f;
  plan.ballSpeed = attSpd;
  return plan;
}

SavePlan KeeperV2Brain::PlanSave(const blunted::Vector3 &keeperPos,
                                 float keeperYaw,
                                 const blunted::Vector3 &ballPos,
                                 const blunted::Vector3 &ballVel,
                                 const PlanConfig &cfg) {
  SavePlan invalid;
  const float gkSkill = ClampF(cfg.gkSkill, 0.15f, 1.0f);
  const bool isPenalty = cfg.isPenalty;
  const int penaltyZone = cfg.penaltyZone;
  const bool useGpfHigh = cfg.useGpfHighDive;
  const bool allowFootBlock = cfg.allowFootBlock;
  const float reactionScale = ClampF(cfg.reactionScale, 0.0f, 2.0f);
  const float rawSpinZ = cfg.ballSpinZ;
  const float rawTopspin = cfg.ballTopspin;
  const bool isFreeKick = cfg.isFreeKick;
  const bool inFlightRecheck = cfg.inFlightRecheck;

  // Read open-play curl spin realistically across difficulties so far-post curlers aren't an automatic
  // top-corner cheat even against Pro/Legend goalkeepers (Novice ~57%, Amateur ~62%, Pro ~69%, Legend ~78%).
  float spinReadFrac = inFlightRecheck ? LerpF(0.62f, 0.88f, gkSkill)
                                       : (cfg.skipApproach ? LerpF(0.58f, 0.86f, gkSkill)
                                                           : LerpF(0.45f, 0.78f, gkSkill));
  if (isFreeKick && !isPenalty) {
    spinReadFrac = inFlightRecheck ? LerpF(0.72f, 0.90f, gkSkill) : LerpF(0.58f, 0.80f, gkSkill);
  }
  const float estSpinZ = rawSpinZ * spinReadFrac;
  const float estTopspin = rawTopspin * (isFreeKick ? LerpF(0.82f, 0.96f, gkSkill) : LerpF(0.65f, 0.88f, gkSkill));

  const std::vector<TrajPoint> traj = PredictBall(ballPos, ballVel, 2.6f, estSpinZ, estTopspin);
  if (traj.size() < 2) return invalid;

  // 1) Check for high arcing cross claim in open play (never hijack an active lob/chip save plan!)
  if (!isPenalty && !cfg.wasLobPlan) {
    const SavePlan claim = EvaluateCrossClaim(keeperPos, traj, gkSkill);
    if (claim.valid) return claim;
  }

  // 2) Exact crossing of goal line
  PlaneCrossing crossG = FindPlaneCrossing(traj, kGoalLineY);
  if (!crossG.valid) {
    PlaneCrossing fallbackK = FindPlaneCrossing(traj, keeperPos.coords[1]);
    if (!fallbackK.valid) return invalid;
    crossG = fallbackK;
  }

  const blunted::Vector3 &gPos = crossG.pos;
  const blunted::Vector3 &vAtG = crossG.vel;
  if (vAtG.coords[1] < 0.8f) return invalid;

  const float shotSpdAtG = vAtG.GetLength();
  const bool strictOnTarget = (std::fabs(gPos.coords[0]) <= (kGoalHalfW + 0.55f)) &&
                              (gPos.coords[2] <= (kGoalHeight + 0.55f));
  // Real goalkeepers cannot laser-measure that a fast or curling strike will miss the post by
  // 0.6..1.6 m or skim 0.6..1.05 m over the crossbar — dive athletically toward the post/corner
  // on dangerous near-misses while still calmly watching slow rolls or clearly wide shots!
  const float dangerSpeedT = ClampF((shotSpdAtG - 11.5f) / 7.5f, 0.0f, 1.0f);
  const float curlBoost = ClampF((std::fabs(rawSpinZ) - 10.0f) / 25.0f, 0.0f, 1.0f) * 0.45f;
  const float dangerFactor = std::min(1.0f, dangerSpeedT + curlBoost);
  const float nearWideMargin = 0.55f + 1.05f * dangerFactor; // up to 1.60 m outside post
  const float nearHighMargin = 0.55f + 0.50f * dangerFactor; // up to 1.05 m over crossbar
  const bool nearMissThreat = (!isPenalty) &&
                              (vAtG.coords[1] >= 6.5f) &&
                              (shotSpdAtG >= 12.0f || std::fabs(rawSpinZ) >= 12.0f) &&
                              (std::fabs(gPos.coords[0]) <= (kGoalHalfW + nearWideMargin)) &&
                              (gPos.coords[2] <= (kGoalHeight + nearHighMargin));
  const bool onTarget = strictOnTarget || nearMissThreat;

  const float shotDist = Len2D(ballPos.coords[0] - keeperPos.coords[0], ballPos.coords[1] - keeperPos.coords[1]);
  const float longReadAdd = (!isPenalty) ? ClampF((shotDist - 16.0f) * 0.004f, 0.0f, 0.04f) : 0.0f;
  const float curlReadAdd = (!isPenalty) ? ClampF((std::fabs(rawSpinZ) - 24.0f) * 0.0008f, 0.0f, 0.03f) : 0.0f;
  const float rushFwdSpd = std::max(0.0f, -cfg.keeperVel.coords[1]);
  const bool telegraphed = cfg.shooterTelegraphed;

  float baseReact = LerpF(0.22f, 0.135f, gkSkill);
  if (!isPenalty && shotDist < 13.5f) {
    const float closeU = ClampF((13.5f - shotDist) / 8.5f, 0.0f, 1.0f);
    const float closeReact = LerpF(0.105f, 0.055f, gkSkill);
    baseReact = LerpF(baseReact, closeReact, closeU);
  }
  if (!isPenalty && telegraphed && shotDist < 16.5f) {
    baseReact *= 0.80f;
  }
  float reactionS = (reactionScale <= 0.001f) ? 0.0f
                    : ClampF((baseReact + longReadAdd + curlReadAdd) * reactionScale, 0.045f, 0.28f);
  if (inFlightRecheck && reactionScale > 0.001f) {
    reactionS = ClampF(LerpF(0.14f, 0.09f, gkSkill) * reactionScale, 0.08f, 0.16f);
  }
  if (isPenalty && (penaltyZone >= 0 || penaltyZone == -3)) {
    reactionS = (reactionScale <= 0.001f) ? 0.0f
                : ClampF(LerpF(0.075f, 0.025f, gkSkill) * reactionScale, 0.02f, 0.10f);
  }

  // Free-kick wall sight-line occlusion
  if (!isPenalty && !inFlightRecheck && cfg.wallHalfWidth > 0.1f && reactionScale > 0.001f) {
    const blunted::Vector3 &wallC = cfg.wallCenter;
    if (wallC.coords[1] > ballPos.coords[1] + 1.5f && wallC.coords[1] < kGoalLineY - 1.5f) {
      const PlaneCrossing crossW = FindPlaneCrossing(traj, wallC.coords[1]);
      if (crossW.valid) {
        if (std::fabs(crossW.pos.coords[0] - wallC.coords[0]) <= cfg.wallHalfWidth + 0.50f) {
          if (crossW.pos.coords[2] <= 0.55f) {
            reactionS += ClampF(crossW.t * 0.85f, 0.16f, 0.30f) * reactionScale;
          }
        }
      }
    }
  }

  // 2b) Dedicated lob / chip-shot handler (only when the ball actually stays high near the keeper
  // or goal line; a high dipping shot that drops down to waist/feet height uses the normal classifier!)
  if (!isPenalty && onTarget) {
    float maxArcZ = ballPos.coords[2];
    for (const TrajPoint &pt : traj) {
      if (pt.pos.coords[1] > kGoalLineY + 0.10f) break;
      maxArcZ = std::max(maxArcZ, pt.pos.coords[2]);
    }
    const PlaneCrossing crossKForLob = FindPlaneCrossing(traj, keeperPos.coords[1]);
    const float zNearKeeper = crossKForLob.valid ? crossKForLob.pos.coords[2] : gPos.coords[2];
    const bool ballStaysHigh = (gPos.coords[2] >= 1.55f || zNearKeeper >= 1.55f);
    const float v0Horiz = Len2D(ballVel.coords[0], ballVel.coords[1]);
    const bool isLobShot = ballStaysHigh &&
                           (cfg.wasLobPlan ||
                            (maxArcZ >= 2.42f && v0Horiz <= 20.5f && (vAtG.coords[2] <= -1.2f || maxArcZ >= 2.68f)));
    if (isLobShot) {
      const SavePlan lobPlan = PlanLobSave(keeperPos, keeperYaw, traj, crossG, gkSkill, reactionS, cfg);
      if (lobPlan.valid) return lobPlan;
    }
  }

  // Choose true geometric intercept point
  PlaneCrossing cross = crossG;
  if (isPenalty) {
    const PlaneCrossing crossK = FindPlaneCrossing(traj, keeperPos.coords[1]);
    if (crossK.valid) cross = crossK;
  } else {
    const PlaneCrossing bestPt = FindBestOpenPlayIntercept(traj, keeperPos, reactionS, crossG);
    if (bestPt.valid) cross = bestPt;
  }

  const float v0HorizPen = Len2D(ballVel.coords[0], ballVel.coords[1]);
  const bool isPenaltyChip = isPenalty && onTarget &&
                             (cfg.wasPenaltyChip || (cross.t >= 0.72f && v0HorizPen <= 17.5f));

  blunted::Vector3 interceptPos = cross.pos;
  float tArrival = cross.t;
  blunted::Vector3 vAtCross = cross.vel;
  float speedAtCross = vAtCross.GetLength();
  const float kPlaneY = keeperPos.coords[1];

  const float deltaWX = interceptPos.coords[0] - keeperPos.coords[0];
  const float deltaWY = interceptPos.coords[1] - keeperPos.coords[1];
  const float delta2DLen = Len2D(deltaWX, deltaWY);
  const float leftDirX = std::cos(keeperYaw);
  const float leftDirY = std::sin(keeperYaw);
  const float signedLatProj = deltaWX * leftDirX + deltaWY * leftDirY;
  const float signedBackProj = -deltaWX * leftDirY + deltaWY * leftDirX;
  bool mostlyBackward = (!isPenalty) && (signedBackProj > 0.85f) &&
                        (signedBackProj > std::fabs(signedLatProj) * 1.15f);
  const float localLat = (!isPenalty && !mostlyBackward)
                             ? (delta2DLen * ((signedLatProj >= 0.0f) ? 1.0f : -1.0f))
                             : signedLatProj;
  const float localZ = ClampF(interceptPos.coords[2], kBallRadius, 3.1f);

  // --- Penalty zone override ---
  blunted::Vector3 commitTarget = interceptPos;
  float commitLat = localLat;
  float commitZ = localZ;
  bool penaltyGuessedRight = false;
  bool penaltyExactBand = false;

  if (isPenalty && penaltyZone == -3) {
    if (!onTarget) return MakeStandWatchPlan(interceptPos, tArrival);
    commitTarget = interceptPos;
    commitLat = localLat;
    commitZ = localZ;
    penaltyGuessedRight = true;
    penaltyExactBand = true;
    reactionS = 0.0f;
  } else if (isPenalty && penaltyZone >= 0) {
    if (penaltyZone == kPenaltyGuessCenter) {
      const bool slowPenChip = onTarget && (cfg.wasPenaltyChip || (tArrival >= 0.72f && v0HorizPen <= 17.5f));
      if ((std::fabs(interceptPos.coords[0]) > 1.15f && !slowPenChip) || !onTarget) {
        return MakeStandWatchPlan(interceptPos, tArrival);
      }
      commitTarget = interceptPos;
      commitLat = localLat;
      commitZ = localZ;
      penaltyGuessedRight = true;
      penaltyExactBand = (std::fabs(interceptPos.coords[0]) <= 1.15f);
      if (std::fabs(interceptPos.coords[0]) > 1.15f && !cfg.wasPenaltyChip) {
        reactionS = (reactionScale <= 0.001f) ? 0.0f
                    : ClampF(LerpF(0.26f, 0.18f, gkSkill) * reactionScale, 0.15f, 0.30f);
      } else {
        reactionS = 0.0f;
      }
    } else {
      const bool isSideOnly = (penaltyZone == kPenaltyGuessLeft || penaltyZone == kPenaltyGuessRight);
      const float zSide = (penaltyZone == kPenaltyGuessLeft || (!isSideOnly && penaltyZone <= 2)) ? 1.0f : -1.0f;
      const int zBand = isSideOnly ? 0 : (penaltyZone % 3);
      const bool wasPenRight = cfg.wasPenaltyGuessedRight;
      const bool sameSide = wasPenRight || ((interceptPos.coords[0] * zSide > 0.30f) && onTarget);
      const bool shotIsHigh = (localZ >= 1.18f);
      const bool heightMatched = wasPenRight || isSideOnly ||
                                 (zBand == 0 && !shotIsHigh) ||
                                 (zBand == 2 && shotIsHigh) ||
                                 (zBand == 1 && localZ >= 0.55f && localZ <= 1.65f);
      reactionS = 0.0f;
      if (sameSide && heightMatched) {
        commitTarget = interceptPos;
        commitLat = localLat;
        commitZ = localZ;
        penaltyGuessedRight = true;
        penaltyExactBand = true;
      } else if (sameSide && zBand == 2 && !shotIsHigh) {
        commitLat = zSide * std::max(1.85f, std::fabs(localLat));
        commitZ = ClampF(localZ + 0.16f, 0.34f, 0.54f);
        commitTarget = blunted::Vector3(keeperPos.coords[0] + commitLat, kPlaneY, commitZ);
        penaltyGuessedRight = false;
        penaltyExactBand = false;
      } else if (sameSide) {
        const float nomLatU = zSide * 3.15f;
        const float nomZU = 0.34f;
        commitTarget = blunted::Vector3(keeperPos.coords[0] + nomLatU, kPlaneY, nomZU);
        commitLat = nomLatU;
        commitZ = nomZU;
        penaltyGuessedRight = false;
        penaltyExactBand = false;
      } else {
        const float nomLat = zSide * 3.15f;
        const float nomZ = 0.32f;
        commitTarget = blunted::Vector3(keeperPos.coords[0] + nomLat, kPlaneY, nomZ);
        commitLat = nomLat;
        commitZ = nomZ;
        penaltyGuessedRight = false;
        penaltyExactBand = false;
      }
    }
  } else {
    if (!onTarget) return MakeStandWatchPlan(interceptPos, tArrival);
    // On a dangerous near-miss (just outside the post or just over the bar), aim the dive toward
    // the goalpost/corner rather than flying far past the post into the adboards!
    if (!strictOnTarget && nearMissThreat) {
      commitTarget.coords[0] = ClampF(commitTarget.coords[0], -(kGoalHalfW + 0.50f), kGoalHalfW + 0.50f);
      commitTarget.coords[2] = ClampF(commitTarget.coords[2], kBallRadius, kGoalHeight + 0.35f);
      const float dNmX = commitTarget.coords[0] - keeperPos.coords[0];
      const float dNmY = commitTarget.coords[1] - keeperPos.coords[1];
      const float dNmLen = Len2D(dNmX, dNmY);
      const float nmLatProj = dNmX * leftDirX + dNmY * leftDirY;
      const float nmBackProj = -dNmX * leftDirY + dNmY * leftDirX;
      mostlyBackward = (nmBackProj > 0.85f) && (nmBackProj > std::fabs(nmLatProj) * 1.15f);
      commitLat = (!mostlyBackward)
                      ? (dNmLen * ((nmLatProj >= 0.0f) ? 1.0f : -1.0f))
                      : nmLatProj;
      commitZ = commitTarget.coords[2];
    }
  }

  // Slow floating Panenka run-out claim
  bool penChipRunout = false;
  if (isPenaltyChip && (penaltyGuessedRight || penaltyZone < 0) && !cfg.skipApproach) {
    const PlaneCrossing claimPt = FindPenaltyChipRunoutIntercept(keeperPos, traj, reactionS, gkSkill);
    if (claimPt.valid) {
      penChipRunout = true;
      interceptPos = claimPt.pos;
      tArrival = claimPt.t;
      vAtCross = claimPt.vel;
      speedAtCross = vAtCross.GetLength();
      commitTarget = interceptPos;
      const float dRcX = interceptPos.coords[0] - keeperPos.coords[0];
      const float dRcY = interceptPos.coords[1] - keeperPos.coords[1];
      commitLat = dRcX * leftDirX + dRcY * leftDirY;
      commitZ = ClampF(interceptPos.coords[2], kBallRadius, 3.1f);
    }
  }

  const float absLat = std::fabs(commitLat);
  const int diveSign = (commitLat >= 0.0f) ? 1 : -1;
  // Direct shots straight into the keeper's chest/arm corridor should start raising hands early
  // enough to play the full catch windup at natural ~1.0x tempo instead of a chopped-off rush!
  if (!isPenalty && onTarget && absLat <= 0.90f && reactionS > 0.03f) {
    reactionS = std::min(reactionS, std::max(0.03f, tArrival - 0.30f));
  }
  const float tAvail = std::max(0.16f, tArrival - reactionS);

  // Reachability sanity guard (open play): never launch into a hopeless dive into empty air when
  // the ball has already flown clearly past/behind the keeper or the intercept point is meters
  // beyond physical sprint + dive reach (e.g. stranded after rushing out on a far-post chip).
  if (!isPenalty && !penChipRunout) {
    const float maxSprintAndDiveReach = std::max(0.0f, tAvail - 0.36f) * 5.2f + 3.25f;
    const bool ballAlreadyPastGk = (ballPos.coords[1] > keeperPos.coords[1] + 0.85f) && (ballVel.coords[1] > 1.5f);
    if (ballAlreadyPastGk && delta2DLen > maxSprintAndDiveReach + 0.75f) {
      return MakeStandWatchPlan(interceptPos, tArrival);
    }
    if (delta2DLen > maxSprintAndDiveReach + 1.50f) {
      return MakeStandWatchPlan(interceptPos, tArrival);
    }
  }

  // --- Classify Save Archetype ---
  Archetype arch = Archetype::POWER_DIVE_MID;
  std::string clipId = (diveSign > 0) ? "dive_mid_l" : "dive_mid_r";
  bool wantCatch = false;
  bool forceTwoHands = false;

  const float maxCatchV = GetMaxCatchSpeed(gkSkill, false, tAvail);
  const float maxScoopV = GetMaxCatchSpeed(gkSkill, true, tAvail);

  // Standing two-hand catch-and-cradle clips (catch_scoop / catch_middle / catch_head / catch_top_jump)
  // must ONLY trigger when the keeper has genuine physical certainty of catching cleanly.
  // When lateral margin, shot speed, curl uncertainty, reaction time, or opponent contest makes
  // a clean catch uncertain, route to active non-cradle saves (parry_close, parry_side, tip_over,
  // collapse, reflex foot block, or power dive).
  const bool allowStand = cfg.allowStandingCatch && strictOnTarget;
  const bool lowSpinUncert = (std::fabs(rawSpinZ) <= 26.0f);
  const bool isFinalTakeoff = cfg.skipApproach;

  // Only commit to a calm standing ground-scoop when the keeper is genuinely sure he can get
  // squarely in front of the ball with plenty of margin — otherwise dive/collapse to reach it!
  const float runScoopSpd = LerpF(2.55f, 3.05f, gkSkill);
  const float tRunToScoop = std::max(0.0f, absLat - 0.35f) / runScoopSpd;
  const bool canRunAndScoop = (!isPenalty) && (!cfg.skipApproach) && allowStand && lowSpinUncert &&
                              commitZ <= 0.42f && speedAtCross <= 10.2f && absLat <= 2.20f &&
                              tAvail >= (tRunToScoop + 0.56f);

  const bool inCentralZone =
      (absLat <= (isPenaltyChip ? 0.68f : 0.82f)) ||
      penChipRunout ||
      (absLat <= 1.15f && isPenaltyChip && penaltyZone == kPenaltyGuessCenter && !cfg.skipApproach) ||
      (!isPenaltyChip && absLat <= 1.08f && commitZ > 1.72f);

  if (allowFootBlock && commitZ <= 0.46f && absLat >= 0.18f && absLat <= 0.72f && tAvail <= 0.28f && speedAtCross >= 18.0f) {
    arch = Archetype::REFLEX_FOOT_BLOCK;
    clipId = "idle";
  } else if (mostlyBackward && commitZ >= 1.45f) {
    // Keeper stepped off his line and a hard/high shot sails straight behind/over his head:
    // use vertical overhead TIP_OVER (capped backward hop), NEVER a sideways top-corner dive
    // flying backward through the air!
    arch = Archetype::TIP_OVER;
    clipId = (diveSign >= 0) ? "tip_over" : "tip_over_r";
    wantCatch = false;
  } else if (inCentralZone) {
    if (commitZ > (isPenaltyChip ? 2.35f : 2.32f) || (!isPenaltyChip && commitZ > 2.20f && speedAtCross > 16.5f)) {
      arch = Archetype::TIP_OVER;
      clipId = (diveSign >= 0) ? "tip_over" : "tip_over_r";
    } else if (commitZ > (isPenaltyChip ? 1.88f : 1.72f)) {
      const float maxTopCatchLat = isFinalTakeoff ? 0.42f : 0.56f;
      const bool confidentTopCatch =
          isPenaltyChip ||
          (allowStand && absLat <= maxTopCatchLat && commitZ <= 2.26f &&
           speedAtCross <= maxCatchV * 0.84f && tAvail >= 0.28f &&
           (lowSpinUncert || absLat <= 0.28f));
      if (confidentTopCatch) {
        arch = Archetype::SET_CATCH_TOP;
        clipId = (penChipRunout || (isPenaltyChip && keeperPos.coords[1] < kGoalLineY - 0.50f))
                     ? "catch_out_jump"
                     : "catch_top_jump";
        wantCatch = true;
      } else if (absLat <= 0.58f && commitZ > 1.98f) {
        arch = Archetype::TIP_OVER;
        clipId = (diveSign >= 0) ? "tip_over" : "tip_over_r";
      } else if (absLat <= 0.58f) {
        arch = Archetype::PARRY_CLOSE;
        if (absLat <= 0.36f) {
          clipId = (diveSign >= 0) ? "parry_close_l" : "parry_close_r";
          forceTwoHands = true;
        } else {
          clipId = (diveSign > 0) ? "parry_side_l" : "parry_side_r";
        }
      } else {
        arch = Archetype::POWER_DIVE_HIGH;
        clipId = useGpfHigh
                     ? ((diveSign > 0) ? "dive_high_gpf_l" : "dive_high_gpf_r")
                     : ((diveSign > 0) ? "dive_high_mixamo_l" : "dive_high_mixamo_r");
      }
    } else if (commitZ > (isPenaltyChip ? 1.30f : 1.25f)) {
      const float maxHeadCatchLat = isFinalTakeoff ? 0.36f : 0.46f;
      const bool confidentHeadCatch =
          isPenaltyChip ||
          (allowStand && absLat <= maxHeadCatchLat &&
           speedAtCross <= maxCatchV * 0.84f && tAvail >= 0.26f &&
           (lowSpinUncert || absLat <= 0.26f));
      if (confidentHeadCatch) {
        arch = Archetype::SET_CATCH_HEAD;
        clipId = "catch_head";
        wantCatch = true;
      } else if (absLat <= 0.68f) {
        arch = Archetype::PARRY_CLOSE;
        if (absLat <= 0.40f) {
          clipId = (diveSign >= 0) ? "parry_close_l" : "parry_close_r";
          forceTwoHands = true;
        } else {
          clipId = (diveSign > 0) ? "parry_side_l" : "parry_side_r";
        }
      } else {
        arch = Archetype::POWER_DIVE_MID;
        clipId = (diveSign > 0) ? "dive_mid_l" : "dive_mid_r";
      }
    } else if (commitZ > (isPenaltyChip ? 0.62f : 0.58f)) {
      const float maxMidCatchLat = isFinalTakeoff ? 0.36f : 0.46f;
      const bool confidentMidCatch =
          isPenaltyChip ||
          (allowStand && absLat <= maxMidCatchLat &&
           speedAtCross <= maxCatchV * 0.84f && tAvail >= 0.26f &&
           (lowSpinUncert || absLat <= 0.26f));
      if (confidentMidCatch) {
        arch = Archetype::SET_CATCH_MID;
        clipId = "catch_middle";
        wantCatch = true;
      } else if (absLat <= 0.58f) {
        arch = Archetype::PARRY_CLOSE;
        if (absLat <= 0.38f) {
          clipId = (diveSign >= 0) ? "parry_close_l" : "parry_close_r";
          forceTwoHands = true;
        } else {
          clipId = (diveSign > 0) ? "parry_side_l" : "parry_side_r";
        }
      } else {
        arch = Archetype::COLLAPSE_SAVE;
        clipId = (diveSign > 0) ? "collapse_l" : "collapse_r";
      }
    } else {
      const float maxScoopLat = isFinalTakeoff
          ? ((speedAtCross <= 9.5f) ? 0.36f : 0.30f)
          : ((speedAtCross <= 9.5f) ? 0.44f : 0.36f);
      const bool confidentLowCatch =
          isPenaltyChip ||
          (allowStand && absLat <= maxScoopLat &&
           speedAtCross <= std::min(14.0f, maxScoopV * 0.86f) && tAvail >= 0.32f &&
           (lowSpinUncert || absLat <= 0.24f));
      if (confidentLowCatch) {
        arch = Archetype::SET_CATCH_LOW;
        clipId = "catch_scoop";
        wantCatch = true;
      } else if (allowFootBlock && absLat <= 0.68f && commitZ <= 0.46f && (tAvail <= 0.34f || absLat >= 0.16f)) {
        arch = Archetype::REFLEX_FOOT_BLOCK;
        clipId = "idle";
      } else {
        arch = Archetype::COLLAPSE_SAVE;
        clipId = (diveSign > 0) ? "collapse_l" : "collapse_r";
      }
    }
  } else if (canRunAndScoop) {
    arch = Archetype::SET_CATCH_LOW;
    clipId = "catch_scoop";
    wantCatch = true;
  } else if (absLat <= 1.68f && commitZ <= 1.38f) {
    arch = Archetype::COLLAPSE_SAVE;
    clipId = (diveSign > 0) ? "collapse_l" : "collapse_r";
    wantCatch = isPenaltyChip && speedAtCross <= 16.5f;
  } else if (commitZ <= 0.65f) {
    arch = Archetype::POWER_DIVE_LOW;
    clipId = (diveSign > 0) ? "dive_low_l" : "dive_low_r";
    wantCatch = isPenaltyChip && penaltyGuessedRight && speedAtCross <= 16.5f;
  } else if (commitZ <= 1.52f) {
    arch = Archetype::POWER_DIVE_MID;
    clipId = (diveSign > 0) ? "dive_mid_l" : "dive_mid_r";
    wantCatch = isPenaltyChip && penaltyGuessedRight && speedAtCross <= 16.5f;
  } else {
    arch = Archetype::POWER_DIVE_HIGH;
    if (useGpfHigh) {
      clipId = (diveSign > 0) ? "dive_high_gpf_l" : "dive_high_gpf_r";
    } else {
      clipId = (diveSign > 0) ? "dive_high_mixamo_l" : "dive_high_mixamo_r";
    }
    wantCatch = isPenaltyChip && penaltyGuessedRight && speedAtCross <= 15.5f;
  }

  // --- Physical ballistic dive trajectory ---
  const bool penaltySameSideHighMiss =
      isPenalty && (penaltyZone == 2 || penaltyZone == 5) && (!penaltyGuessedRight) &&
      (localLat * ((penaltyZone == 2) ? 1.0f : -1.0f) > 0.30f) && onTarget && (localZ < 1.18f);

  float maxImpulse = LerpF(4.35f, 5.15f, gkSkill);
  if (isPenalty && penaltyGuessedRight) {
    if (arch == Archetype::POWER_DIVE_HIGH) {
      maxImpulse += penaltyExactBand ? 0.72f : 0.54f;
    } else {
      maxImpulse += penaltyExactBand ? 0.46f : 0.28f;
    }
  } else if (isPenalty && penaltyZone >= 0 && !penaltySameSideHighMiss) {
    maxImpulse += 0.26f;
  }

  float armReachLat = 1.05f;
  switch (arch) {
    case Archetype::POWER_DIVE_HIGH: armReachLat = 0.86f; break;
    case Archetype::POWER_DIVE_MID:  armReachLat = 1.00f; break;
    case Archetype::POWER_DIVE_LOW:  armReachLat = 1.08f; break;
    case Archetype::COLLAPSE_SAVE:   armReachLat = 0.94f; break;
    case Archetype::REFLEX_FOOT_BLOCK: armReachLat = 0.72f; break;
    case Archetype::SET_CATCH_LOW:
    case Archetype::SET_CATCH_MID:
    case Archetype::SET_CATCH_HEAD:
    case Archetype::SET_CATCH_TOP:
    case Archetype::TIP_OVER:        armReachLat = 0.28f; break;
    case Archetype::PARRY_CLOSE:     armReachLat = 0.22f; break;
    default: break;
  }

  float desiredRootLat = std::max(0.0f, absLat - armReachLat) * static_cast<float>(diveSign);
  if (arch == Archetype::POWER_DIVE_LOW || arch == Archetype::POWER_DIVE_MID || arch == Archetype::POWER_DIVE_HIGH) {
    desiredRootLat = std::max(0.45f, absLat - armReachLat) * static_cast<float>(diveSign);
  } else if (arch == Archetype::COLLAPSE_SAVE) {
    desiredRootLat = ClampF(std::max(0.22f, absLat - armReachLat * 0.92f) * static_cast<float>(diveSign), -0.92f, 0.92f);
  } else if (arch == Archetype::REFLEX_FOOT_BLOCK) {
    desiredRootLat = ClampF(desiredRootLat, -0.45f, 0.45f);
  }

  blunted::Vector3 latWorldDir(leftDirX, leftDirY, 0.0f);
  latWorldDir.Normalize(blunted::Vector3(1.0f, 0.0f, 0.0f));
  float diveYaw = keeperYaw;
  const bool isLateralDive = (arch == Archetype::POWER_DIVE_LOW ||
                              arch == Archetype::POWER_DIVE_MID ||
                              arch == Archetype::POWER_DIVE_HIGH ||
                              arch == Archetype::COLLAPSE_SAVE);
  if (!isPenalty && delta2DLen > 0.25f) {
    const float tX = commitTarget.coords[0] - keeperPos.coords[0];
    const float tY = commitTarget.coords[1] - keeperPos.coords[1];
    const float tLen = Len2D(tX, tY);
    if (tLen > 0.25f) {
      blunted::Vector3 toInt(tX / tLen, tY / tLen, 0.0f);
      const float idealYaw = (diveSign > 0) ? std::atan2(toInt.coords[1], toInt.coords[0])
                                            : std::atan2(-toInt.coords[1], -toInt.coords[0]);
      const float dyaw = WrapF(idealYaw - keeperYaw, -kPi, kPi);
      diveYaw = ClampF(keeperYaw + ClampF(dyaw, -0.62f, 0.62f), -1.15f, 1.15f);
      if (isLateralDive) {
        // Align lateral dive velocity with the dive pose's yaw so a sideways dive pose
        // (e.g. top-corner dive_high_mixamo) NEVER flies straight backward perpendicular to its body!
        const blunted::Vector3 poseDiveDir(std::cos(diveYaw) * static_cast<float>(diveSign),
                                           std::sin(diveYaw) * static_cast<float>(diveSign),
                                           0.0f);
        const blunted::Vector3 poseBackDir(-std::sin(diveYaw), std::cos(diveYaw), 0.0f);
        const float along = toInt.coords[0] * poseDiveDir.coords[0] + toInt.coords[1] * poseDiveDir.coords[1];
        const float back = toInt.coords[0] * poseBackDir.coords[0] + toInt.coords[1] * poseBackDir.coords[1];
        const float clampedAlong = std::max(0.85f, along);
        const float clampedBack = ClampF(back, -0.25f, 0.32f);
        blunted::Vector3 alignedDir = poseDiveDir * clampedAlong + poseBackDir * clampedBack;
        alignedDir.Normalize(poseDiveDir);
        latWorldDir = alignedDir * static_cast<float>(diveSign);
      } else {
        latWorldDir = toInt * static_cast<float>(diveSign);
      }
    }
  }

  float pushoffDur = (tAvail < 0.26f) ? 0.050f : ((tAvail < 0.36f) ? 0.072f : 0.100f);
  if (isPenalty && (penaltyGuessedRight || penaltyZone >= 0)) {
    pushoffDur = 0.036f;
  }
  if (arch == Archetype::REFLEX_FOOT_BLOCK) {
    pushoffDur = 0.03f;
  }
  const float airTimeToTouch = ClampF(tAvail - pushoffDur, 0.16f, 0.56f);

  const float pelvisZ0 = (arch == Archetype::POWER_DIVE_LOW || arch == Archetype::COLLAPSE_SAVE) ? 0.74f : 0.84f;
  float targetPelvisZ = 0.42f;
  float diveGUp = kGravity;
  float diveGDown = 11.2f;
  switch (arch) {
    case Archetype::POWER_DIVE_LOW:
      targetPelvisZ = ClampF(commitZ + 0.12f, 0.28f, 0.48f);
      diveGUp = kGravity;
      diveGDown = 12.2f;
      break;
    case Archetype::COLLAPSE_SAVE:
      targetPelvisZ = ClampF(commitZ + 0.08f, 0.28f, 0.52f);
      diveGUp = kGravity;
      diveGDown = 12.2f;
      break;
    case Archetype::POWER_DIVE_MID:
      targetPelvisZ = ClampF(commitZ - 0.32f, 0.48f, 0.90f);
      diveGUp = 10.4f;
      diveGDown = 14.2f;
      break;
    case Archetype::POWER_DIVE_HIGH:
      targetPelvisZ = ClampF(commitZ - 0.58f, 1.08f, 1.42f);
      diveGUp = 10.2f;
      diveGDown = 15.8f;
      break;
    case Archetype::SET_CATCH_TOP:
    case Archetype::TIP_OVER:
      targetPelvisZ = ClampF(commitZ - 0.92f, 1.00f, 1.38f);
      diveGUp = kGravity;
      diveGDown = 11.2f;
      break;
    default:
      targetPelvisZ = pelvisZ0;
      break;
  }

  float launchVz = 0.0f;
  const bool isBallistic =
      arch == Archetype::COLLAPSE_SAVE ||
      arch == Archetype::POWER_DIVE_LOW ||
      arch == Archetype::POWER_DIVE_MID ||
      arch == Archetype::POWER_DIVE_HIGH ||
      arch == Archetype::SET_CATCH_TOP ||
      arch == Archetype::TIP_OVER;

  float tToPeak = 0.24f;
  if (isBallistic) {
    if (arch == Archetype::POWER_DIVE_HIGH || arch == Archetype::SET_CATCH_TOP || arch == Archetype::TIP_OVER) {
      const float hUp = std::max(0.22f, targetPelvisZ - pelvisZ0);
      const float vzApex = std::sqrt(2.0f * diveGUp * hUp);
      if (arch == Archetype::POWER_DIVE_HIGH) {
        launchVz = ClampF(vzApex, 2.50f, 3.60f);
      } else {
        launchVz = ClampF(vzApex, 2.25f, 3.65f);
      }
      tToPeak = launchVz / diveGUp;
    } else if (arch == Archetype::POWER_DIVE_MID) {
      const float hMid = std::max(0.12f, targetPelvisZ - pelvisZ0);
      launchVz = ClampF(std::sqrt(2.0f * diveGUp * hMid), 1.55f, 2.35f);
      tToPeak = launchVz / diveGUp;
    } else {
      tToPeak = (arch == Archetype::POWER_DIVE_LOW) ? 0.25f : 0.22f;
      const float tPar = ClampF(std::min(airTimeToTouch, tToPeak), 0.16f, tToPeak);
      launchVz = (targetPelvisZ - pelvisZ0 + 0.5f * diveGDown * tPar * tPar) / tPar;
      launchVz = ClampF(launchVz, -0.85f, 0.45f);
    }
  } else {
    if (arch == Archetype::SET_CATCH_LOW) {
      tToPeak = isPenaltyChip ? 0.44f : 0.40f;
    } else if (arch == Archetype::SET_CATCH_HEAD) {
      tToPeak = isPenaltyChip ? 0.36f : 0.32f;
    } else if (arch == Archetype::SET_CATCH_MID) {
      tToPeak = isPenaltyChip ? 0.30f : 0.27f;
    } else {
      tToPeak = 0.22f;
    }
  }

  const bool allowApproach = ((!isPenalty) || (isPenaltyChip && (penaltyGuessedRight || penaltyZone < 0))) &&
                             (!cfg.skipApproach);
  float approachDur = 0.0f;
  if (allowApproach) {
    const float surplus = (tArrival - reactionS) - (pushoffDur + tToPeak);
    if (surplus > 0.045f) approachDur = surplus;
  }

  const float airTimeEff = (approachDur > 0.01f) ? tToPeak : ClampF(tAvail - pushoffDur, 0.16f, 0.52f);

  const float maxHorizFromImpulse = std::sqrt(std::max(1.5f, maxImpulse * maxImpulse - launchVz * launchVz));
  float maxLatV = maxHorizFromImpulse;
  if (isBallistic) {
    const float landZ = (arch == Archetype::SET_CATCH_TOP || arch == Archetype::TIP_OVER) ? 0.78f : 0.22f;
    const float tUp = std::max(0.0f, launchVz) / diveGUp;
    const float zPeak = pelvisZ0 + 0.5f * std::max(0.0f, launchVz) * tUp;
    float tFlightRaw = 0.25f;
    if (launchVz >= 0.0f) {
      const float tDown = std::sqrt(std::max(0.02f, 2.0f * std::max(0.0f, zPeak - landZ) / diveGDown));
      const float downFactor = (arch == Archetype::POWER_DIVE_HIGH) ? 0.78f : 1.0f;
      tFlightRaw = std::max(0.22f, tUp + tDown * downFactor);
    } else {
      const float discNeg = std::max(0.0f, launchVz * launchVz + 2.0f * diveGDown * std::max(0.0f, pelvisZ0 - landZ));
      tFlightRaw = std::max(0.20f, (launchVz + std::sqrt(discNeg)) / diveGDown);
    }
    const float tFlightEff = tFlightRaw;
    float maxAirDist = 2.45f;
    switch (arch) {
      case Archetype::POWER_DIVE_HIGH:
        maxAirDist = LerpF(1.95f, 2.38f, gkSkill);
        if (isPenalty && penaltyGuessedRight) {
          maxAirDist = LerpF(2.35f, 2.86f, gkSkill) * (penaltyExactBand ? 1.0f : 0.96f);
        }
        break;
      case Archetype::POWER_DIVE_MID:
        maxAirDist = LerpF(1.75f, 2.18f, gkSkill);
        if (isPenalty && penaltyGuessedRight) {
          maxAirDist = LerpF(2.22f, 2.75f, gkSkill) * (penaltyExactBand ? 1.0f : 0.94f);
        }
        break;
      case Archetype::POWER_DIVE_LOW:
        if (isPenalty && penaltyGuessedRight) {
          maxAirDist = LerpF(2.05f, 2.58f, gkSkill) * (penaltyExactBand ? 1.0f : 0.93f);
          maxLatV = std::min(maxLatV, LerpF(4.65f, 5.25f, gkSkill) * (penaltyExactBand ? 1.0f : 0.93f));
        } else if (penaltySameSideHighMiss) {
          maxAirDist = LerpF(0.76f, 0.96f, gkSkill);
          maxLatV = std::min(maxLatV, LerpF(1.75f, 2.15f, gkSkill));
        } else if (isPenalty && penaltyZone >= 0) {
          maxAirDist = LerpF(1.85f, 2.30f, gkSkill);
          maxLatV = std::min(maxLatV, LerpF(4.30f, 4.95f, gkSkill));
        } else {
          maxAirDist = LerpF(1.30f, 1.66f, gkSkill);
          maxLatV = std::min(maxLatV, LerpF(3.00f, 3.50f, gkSkill));
        }
        break;
      case Archetype::COLLAPSE_SAVE:
        maxAirDist = 1.25f;
        break;
      case Archetype::SET_CATCH_TOP:
      case Archetype::TIP_OVER:
        maxAirDist = 0.86f;
        break;
      default:
        break;
    }
    if (rushFwdSpd > 1.8f && !isPenalty) {
      const float rushScale = 1.0f - ClampF((rushFwdSpd - 1.8f) * 0.06f, 0.0f, 0.16f);
      maxAirDist *= rushScale;
      maxLatV *= rushScale;
    }
    maxLatV = std::min(maxLatV, maxAirDist / tFlightEff);
  }

  const float pushScaleEst = (static_cast<int>(arch) >= static_cast<int>(Archetype::POWER_DIVE_LOW)) ? 0.70f : 0.36f;
  const float effTravelT = airTimeEff + (isBallistic ? (0.74f * pushScaleEst * pushoffDur) : 0.0f);
  float reqLatV = desiredRootLat / std::max(0.16f, effTravelT);
  if (isPenalty && penaltyGuessedRight &&
      (arch == Archetype::POWER_DIVE_HIGH || arch == Archetype::POWER_DIVE_MID || arch == Archetype::POWER_DIVE_LOW) &&
      absLat >= 2.15f) {
    const float minPenV = LerpF(4.05f, 4.55f, ClampF((absLat - 2.15f) / 1.15f, 0.0f, 1.0f));
    if (std::fabs(reqLatV) < minPenV) {
      reqLatV = minPenV * static_cast<float>(diveSign);
    }
  }
  const float clampedLatV = ClampF(reqLatV, -maxLatV, maxLatV);
  const blunted::Vector3 launchVelXY = latWorldDir * clampedLatV;

  blunted::Vector3 approachTarget(
      ClampF(interceptPos.coords[0], -kGoalHalfW + 0.35f, kGoalHalfW - 0.35f),
      ClampF(interceptPos.coords[1], kGoalLineY - 14.5f, kGoalLineY - 0.14f),
      0.0f);
  if (isPenalty && isPenaltyChip) {
    if (penChipRunout) {
      approachTarget = blunted::Vector3(
          ClampF(interceptPos.coords[0], -kGoalHalfW + 0.35f, kGoalHalfW - 0.35f),
          ClampF(interceptPos.coords[1], kGoalLineY - 3.2f, kGoalLineY - 0.25f),
          0.0f);
    } else {
      approachTarget = blunted::Vector3(
          ClampF(interceptPos.coords[0] * 0.72f, -kGoalHalfW + 0.45f, kGoalHalfW - 0.45f),
          ClampF(kGoalLineY - 0.65f, kGoalLineY - 1.2f, kGoalLineY - 0.20f),
          0.0f);
    }
  }

  SavePlan plan;
  plan.valid = true;
  plan.archetype = arch;
  plan.clipId = clipId;
  plan.diveSign = diveSign;
  plan.wantCatch = wantCatch;
  plan.forceTwoHands = forceTwoHands;
  plan.isBallistic = isBallistic;
  plan.interceptPos = interceptPos;
  plan.commitTarget = commitTarget;
  plan.tArrival = tArrival;
  plan.reactionS = reactionS;
  plan.approachDur = approachDur;
  plan.approachTarget = approachTarget;
  plan.tToPeak = tToPeak;
  plan.pushoffDur = pushoffDur;
  plan.airTimeToTouch = airTimeEff;
  plan.launchVel = blunted::Vector3(launchVelXY.coords[0], launchVelXY.coords[1], launchVz);
  plan.diveYaw = diveYaw;
  plan.pelvisZ0 = pelvisZ0;
  plan.targetPelvisZ = targetPelvisZ;
  plan.diveGUp = diveGUp;
  plan.diveGDown = diveGDown;
  plan.isPenalty = isPenalty;
  plan.isPenaltyChip = isPenaltyChip;
  plan.penaltyZone = penaltyZone;
  plan.ballSpeed = speedAtCross;
  plan.penaltyGuessedRight = penaltyGuessedRight;
  plan.penaltyExactBand = penaltyExactBand;
  plan.cfg = cfg;
  return plan;
}

} // namespace keeper_v2
