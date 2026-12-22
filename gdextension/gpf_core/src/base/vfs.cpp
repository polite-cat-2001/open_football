#include "base/vfs.hpp"

#include <algorithm>
#include <filesystem>
#include <fstream>
#include <mutex>

namespace blunted {

std::string NormalizeVfsPath(const std::string &path) {
  std::string norm;
  norm.reserve(path.size());
  bool prev_slash = false;
  for (char c : path) {
    if (c == '\\') c = '/';
    if (c == '/') {
      if (prev_slash) continue;
      prev_slash = true;
    } else {
      prev_slash = false;
    }
    norm.push_back(c);
  }
  while (norm.size() >= 2 && norm[0] == '.' && norm[1] == '/') {
    norm.erase(0, 2);
  }
  while (!norm.empty() && norm.front() == '/') {
    norm.erase(0, 1);
  }
  while (!norm.empty() && norm.back() == '/') {
    norm.pop_back();
  }
  return norm;
}

namespace {

GpfVfs make_fallback_vfs() {
  GpfVfs vfs;
  vfs.read_file = [](const std::string &rel_path, std::vector<uint8_t> &out) -> bool {
    const std::string norm = NormalizeVfsPath(rel_path);
    std::ifstream file(norm, std::ios::binary | std::ios::ate);
    if (!file.is_open()) return false;
    const std::streamsize size = file.tellg();
    if (size < 0) return false;
    out.resize(static_cast<std::size_t>(size));
    file.seekg(0, std::ios::beg);
    if (size > 0 && !file.read(reinterpret_cast<char *>(out.data()), size)) {
      out.clear();
      return false;
    }
    return true;
  };

  vfs.file_exists = [](const std::string &rel_path) -> bool {
    const std::string norm = NormalizeVfsPath(rel_path);
    std::error_code ec;
    return std::filesystem::is_regular_file(std::filesystem::path(norm), ec);
  };

  vfs.list_files = [](const std::string &rel_dir, bool recursive, std::vector<std::string> &out_rel_paths) -> bool {
    out_rel_paths.clear();
    const std::string norm = NormalizeVfsPath(rel_dir);
    std::error_code ec;
    const std::filesystem::path root = norm.empty() ? std::filesystem::path(".") : std::filesystem::path(norm);
    if (!std::filesystem::exists(root, ec) || !std::filesystem::is_directory(root, ec)) {
      return false;
    }
    if (recursive) {
      for (std::filesystem::recursive_directory_iterator it(root, ec), end; it != end; it.increment(ec)) {
        if (ec) break;
        if (std::filesystem::is_regular_file(it->path(), ec)) {
          out_rel_paths.push_back(NormalizeVfsPath(it->path().generic_string()));
        }
      }
    } else {
      for (std::filesystem::directory_iterator it(root, ec), end; it != end; it.increment(ec)) {
        if (ec) break;
        if (std::filesystem::is_regular_file(it->path(), ec)) {
          out_rel_paths.push_back(NormalizeVfsPath(it->path().generic_string()));
        }
      }
    }
    std::sort(out_rel_paths.begin(), out_rel_paths.end());
    return true;
  };
  return vfs;
}

std::mutex &vfs_mutex() {
  static std::mutex m;
  return m;
}

GpfVfs &vfs_storage() {
  static GpfVfs active = make_fallback_vfs();
  return active;
}

} // namespace

void SetVfs(GpfVfs vfs) {
  std::lock_guard<std::mutex> lock(vfs_mutex());
  if (!vfs.read_file || !vfs.file_exists || !vfs.list_files) {
    vfs_storage() = make_fallback_vfs();
  } else {
    vfs_storage() = std::move(vfs);
  }
}

const GpfVfs &GetVfs() {
  return vfs_storage();
}

}
