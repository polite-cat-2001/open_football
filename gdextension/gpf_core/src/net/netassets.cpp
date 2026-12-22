#include "netassets.hpp"

#include <algorithm>
#include <vector>

#include "base/sha1.hpp"
#include "base/vfs.hpp"

std::string NetSha1(const std::string &data) {
  return blunted::Sha1Hex(data.data(), data.size());
}

std::string NetGetBuildHash() {
#ifdef GAMEPLAYFOOTBALL_BUILD_HASH
  return GAMEPLAYFOOTBALL_BUILD_HASH;
#else
  return "unknown";
#endif
}

std::string NetGetDataVersion() {
  return "gpf-data-v1";
}

std::string NetGetDataHash() {
  return "";
}

std::string NetGetAnimationHash() {
  std::string listing;
  std::vector<std::string> names;
  if (blunted::GetVfs().list_files("media/animations", true, names)) {
    std::sort(names.begin(), names.end());
    for (unsigned int i = 0; i < names.size(); i++) {
      listing += names.at(i);
      listing += '\n';
    }
  }
  return NetSha1(listing);
}
