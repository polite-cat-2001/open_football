#include "netassets.hpp"

#include <algorithm>
#include <filesystem>
#include <fstream>
#include <sstream>
#include <vector>

#include "base/sha1.hpp"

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

static std::string JsonStringField(const std::string &json, const std::string &key) {
  std::string needle = "\"" + key + "\"";
  size_t keyPos = json.find(needle);
  if (keyPos == std::string::npos) return "";
  size_t colonPos = json.find(':', keyPos + needle.size());
  if (colonPos == std::string::npos) return "";
  size_t firstQuote = json.find('"', colonPos + 1);
  if (firstQuote == std::string::npos) return "";
  size_t secondQuote = json.find('"', firstQuote + 1);
  if (secondQuote == std::string::npos) return "";
  return json.substr(firstQuote + 1, secondQuote - firstQuote - 1);
}

static std::string ReadManifestField(const std::string &key) {
  std::ifstream manifestFile("databases/default/manifest.json");
  if (!manifestFile.is_open()) return "";
  std::stringstream manifestStream;
  manifestStream << manifestFile.rdbuf();
  return JsonStringField(manifestStream.str(), key);
}

std::string NetGetDataVersion() {
  return ReadManifestField("data_version");
}

std::string NetGetDataHash() {
  return ReadManifestField("sha256");
}

std::string NetGetAnimationHash() {
  std::string listing;
  std::error_code ec;
  std::filesystem::path root("media/animations");

  if (std::filesystem::exists(root, ec)) {
    std::vector<std::string> names;
    for (std::filesystem::recursive_directory_iterator it(root, ec), end; it != end; it.increment(ec)) {
      if (ec) break;
      if (std::filesystem::is_regular_file(it->path(), ec)) {
        names.push_back(it->path().generic_string());
      }
    }
    std::sort(names.begin(), names.end());
    for (unsigned int i = 0; i < names.size(); i++) {
      listing += names.at(i);
      listing += '\n';
    }
  }

  return NetSha1(listing);
}
