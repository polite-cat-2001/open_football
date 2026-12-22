#include "capturestate.hpp"

#include "../defines.hpp"
#include "../base/sha1.hpp"
#include "../onthepitch/match.hpp"

std::string CaptureMatchState(Match *match) {
  EnvState state("", false);
  match->ProcessState(&state);
  std::string raw = state.GetState();
  return blunted::Sha1Hex(raw.data(), raw.size());
}
