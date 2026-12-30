#ifndef _HPP_KEEPER_V2_TELEMETRY
#define _HPP_KEEPER_V2_TELEMETRY

#include <cstdint>

#include "base/math/vector3.hpp"

namespace keeper_v2 {

class KeeperV2Clips;
class KeeperV2Controller;

struct KeeperIkTelemetry {
  bool active = false;
  int playerId = -1;
  uint8_t gkState = 0;        // MotorState (0..10)
  uint8_t archetype = 0;      // Archetype (0..14)
  bool wantCatch = false;
  bool forceTwoHands = false;
  bool isPenalty = false;
  bool wrongPenaltyGuess = false;
  bool ballHeld = false;
  float tToImpact = 99.0f;
  float bodyPitchRad = 0.0f;
  bool cppIkBaked = false;
  float ikArmWeight = 0.0f;
  float ikLeftWeight = 0.0f;
  float ikRightWeight = 0.0f;
  blunted::Vector3 ikTargetWorld{0.0f, 0.0f, 0.0f};
  blunted::Vector3 interceptPosWorld{0.0f, 0.0f, 0.0f};
  blunted::Vector3 commitTargetWorld{0.0f, 0.0f, 0.0f};
};

} // namespace keeper_v2

#endif
