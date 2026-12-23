// written by bastiaan konings schuiling 2008 - 2014
// this work is public domain. the code is undocumented, scruffy, untested, and should generally not be used for anything important.
// i do not offer support, so don't ask. to be used for inspiration :)

#include "directoryparser.hpp"

#include "base/log.hpp"
#include "base/vfs.hpp"

namespace blunted {

  DirectoryParser::DirectoryParser() {
  }

  DirectoryParser::~DirectoryParser() {
  }

  void DirectoryParser::Parse(const std::string &path, const std::string &extension, std::vector<std::string> &files, bool recurse) {
    std::vector<std::string> entries;
    if (!GetVfs().list_files(path, recurse, entries)) {
      Log(e_Error, "DirectoryParser", "Parse", "Could not open directory " + path + " for reading");
      return;
    }

    const std::string suffix = "." + extension;
    for (const std::string &entry : entries) {
      if (entry.size() >= suffix.size() &&
          entry.compare(entry.size() - suffix.size(), suffix.size(), suffix) == 0) {
        files.push_back(entry);
      }
    }
  }

}
