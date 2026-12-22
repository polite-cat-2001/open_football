#ifndef _HPP_BASE_VFS
#define _HPP_BASE_VFS

#include <cstdint>
#include <functional>
#include <string>
#include <vector>

namespace blunted {

  struct GpfVfs {
    // Reads the entire file at a path relative to gpf_data (using '/' separators).
    std::function<bool(const std::string &rel_path, std::vector<uint8_t> &out)> read_file;
    // Checks whether a regular file exists at rel_path.
    std::function<bool(const std::string &rel_path)> file_exists;
    // Collects regular-file relative paths inside rel_dir (without leading '/'),
    // normalized with '/' and sorted byte-wise (std::sort / Ordinal).
    // Each element has the form "<rel_dir>/<subpath>" (e.g. "media/animations/idle.anim").
    std::function<bool(const std::string &rel_dir, bool recursive, std::vector<std::string> &out_rel_paths)> list_files;
  };

  // Normalizes separators to '/', removes leading "./" or "/", collapses "//", strips trailing "/".
  std::string NormalizeVfsPath(const std::string &path);

  void SetVfs(GpfVfs vfs);
  const GpfVfs &GetVfs();

}

#endif
