#ifndef _HPP_KEEPER_V2_BRAIN
#define _HPP_KEEPER_V2_BRAIN

#include <cstdint>
#include <string>
#include <vector>

#include "base/math/vector3.hpp"

class Player;

namespace keeper_v2 {

// Exact constants matching scripts/keeper_v2/keeper_v2_brain.gd and ball.cpp
static constexpr float kGoalLineY = 0.55f;
static constexpr float kGoalHalfW = 3.66f;
static constexpr float kGoalHeight = 2.44f;
static constexpr float kBallRadius = 0.11f;
static constexpr float kGravity = 9.81f;
static constexpr float kBallAirDragLow = 0.023f;
static constexpr float kBallAirDragHigh = 0.015f;
static constexpr float kBallGroundFriction = 2.05f;
static constexpr float kBallTurfQuadDrag = 0.028f;
static constexpr float kBallBounceRestitution = 0.62f;
static constexpr float kBallAeroFactor = 0.0542f;
static constexpr float kBallMagnusClMax = 0.30f;
static constexpr float kBallMagnusS0 = 0.25f;
static constexpr float kBallAirSpinDecay = 0.22f;

static constexpr int kPenaltyGuessCenter = 6;
static constexpr int kPenaltyGuessLeft = 10;
static constexpr int kPenaltyGuessRight = 11;

enum class Archetype : uint8_t {
  NONE = 0,
  STAND_WATCH = 1,
  SET_CATCH_LOW = 2,
  SET_CATCH_MID = 3,
  SET_CATCH_HEAD = 4,
  SET_CATCH_TOP = 5,
  REFLEX_FOOT_BLOCK = 6,
  COLLAPSE_SAVE = 7,
  POWER_DIVE_LOW = 8,
  POWER_DIVE_MID = 9,
  POWER_DIVE_HIGH = 10,
  TIP_OVER = 11,
  CROSS_CLAIM = 12,
  PARRY_CLOSE = 13,
  RUSH_SMOTHER = 14
};

struct BallStepResult {
  blunted::Vector3 pos;
  blunted::Vector3 vel;
  float spinZ = 0.0f;
  float topspin = 0.0f;
};

struct TrajPoint {
  float t = 0.0f;
  blunted::Vector3 pos;
  blunted::Vector3 vel;
};

struct StanceTarget {
  blunted::Vector3 pos;
  float yaw = 0.0f;
  bool rushing = false;
  float maxSpeed = 0.0f;
  bool relaxed = false;
};

struct PlanConfig {
  float gkSkill = 0.78f;
  bool isPenalty = false;
  int penaltyZone = -1;
  bool useGpfHighDive = false;
  bool allowFootBlock = true;
  float reactionScale = 1.0f;
  float ballSpinZ = 0.0f;
  float ballTopspin = 0.0f;
  bool isFreeKick = false;
  bool inFlightRecheck = false;
  bool skipApproach = false;
  blunted::Vector3 keeperVel{0.0f, 0.0f, 0.0f};
  bool shooterTelegraphed = false;
  blunted::Vector3 wallCenter{0.0f, 0.0f, 0.0f};
  float wallHalfWidth = 0.0f;
  bool wasLobPlan = false;
  bool wasPenaltyChip = false;
  bool wasPenaltyGuessedRight = false;
  bool allowStandingCatch = true;
};

struct SavePlan {
  bool valid = false;
  bool isLob = false;
  Archetype archetype = Archetype::NONE;
  std::string clipId = "idle";
  int diveSign = 0;
  bool wantCatch = false;
  bool forceTwoHands = false;
  bool isBallistic = false;
  blunted::Vector3 interceptPos{0.0f, 0.0f, 0.0f};
  blunted::Vector3 commitTarget{0.0f, 0.0f, 0.0f};
  float tArrival = 0.0f;
  float reactionS = 0.0f;
  float approachDur = 0.0f;
  blunted::Vector3 approachTarget{0.0f, 0.0f, 0.0f};
  float tToPeak = 0.0f;
  float pushoffDur = 0.0f;
  float airTimeToTouch = 0.0f;
  blunted::Vector3 launchVel{0.0f, 0.0f, 0.0f};
  float diveYaw = 0.0f;
  float pelvisZ0 = 0.90f;
  float targetPelvisZ = 0.90f;
  float diveGUp = kGravity;
  float diveGDown = 11.2f;
  bool isPenalty = false;
  bool isPenaltyChip = false;
  int penaltyZone = -1;
  float ballSpeed = 0.0f;
  bool penaltyGuessedRight = false;
  bool penaltyExactBand = false;
  PlanConfig cfg;
};

class KeeperV2Brain {
public:
  static const char *ArchetypeName(Archetype arch);

  // Spec §5.4.3 #7: real PlayerStats formula scaled by gameplay_goalkeeperskill [0..1] (default 0.5 -> 1.0x).
  static float ComputeGkSkill(const Player *gk, float cfgGoalkeeperSkill);

  // Single source of truth for clean two-hand catch speed threshold (shared by Brain & Contact).
  static float GetMaxCatchSpeed(float gkSkill, bool isLowScoop = false, float tAvail = 0.45f);

  // 100 Hz ball trajectory step matching ball.cpp (drag + 3D Magnus + topspin + turf bounce).
  static BallStepResult StepBall(const blunted::Vector3 &pos, const blunted::Vector3 &vel,
                                 float dt, float spinZ = 0.0f, float topspin = 0.0f);

  static std::vector<TrajPoint> PredictBall(const blunted::Vector3 &ballPos, const blunted::Vector3 &ballVel,
                                            float maxTimeS = 2.4f, float spinZ = 0.0f, float topspin = 0.0f);

  static StanceTarget ComputeStanceTarget(const blunted::Vector3 &ballPos, bool isPenalty);

  static StanceTarget ComputeFreeKickStanceTarget(const blunted::Vector3 &ballPos,
                                                  const blunted::Vector3 &wallCenter, int wallCount);

  static StanceTarget Compute1v1StanceTarget(const blunted::Vector3 &keeperPos,
                                             const blunted::Vector3 &ballPos,
                                             const blunted::Vector3 &attackerVel,
                                             bool allowAutoRush,
                                             bool forceRush,
                                             float gkSkill,
                                             float rushTriggerDist = 14.5f,
                                             bool shooterWindingUp = false);

  static SavePlan Plan1v1Smother(const blunted::Vector3 &keeperPos,
                                 float keeperYaw,
                                 const blunted::Vector3 &ballPos,
                                 const blunted::Vector3 &attackerVel,
                                 float gkSkill);

  static SavePlan PlanSave(const blunted::Vector3 &keeperPos,
                           float keeperYaw,
                           const blunted::Vector3 &ballPos,
                           const blunted::Vector3 &ballVel,
                           const PlanConfig &cfg);

  // Convenience alias used by debug_keeper_v2_evaluate
  static SavePlan Evaluate(const blunted::Vector3 &keeperPos,
                           float keeperYaw,
                           const blunted::Vector3 &ballPos,
                           const blunted::Vector3 &ballVel,
                           const PlanConfig &cfg) {
    return PlanSave(keeperPos, keeperYaw, ballPos, ballVel, cfg);
  }
};

} // namespace keeper_v2

#endif
