#include "gpf_vfs_godot.h"

#include "base/vfs.hpp"

#include <algorithm>
#include <cstdint>
#include <cstring>
#include <memory>
#include <mutex>
#include <string>
#include <unordered_map>
#include <unordered_set>
#include <vector>

#include <godot_cpp/classes/dir_access.hpp>
#include <godot_cpp/classes/file_access.hpp>
#include <godot_cpp/variant/packed_byte_array.hpp>

using namespace godot;

namespace open_football {

namespace {

struct VfsIndex {
    std::unordered_map<std::string, std::vector<uint8_t>> files;
    std::vector<std::string> sorted_paths;
    std::unordered_set<std::string> dirs;
};

std::mutex g_load_mutex;

bool ends_with(const std::string &str, const std::string &suffix) {
    return str.size() >= suffix.size() &&
           str.compare(str.size() - suffix.size(), suffix.size(), suffix) == 0;
}

bool scan_directory(const String &godot_dir,
                    const std::string &rel_dir,
                    VfsIndex &index,
                    String &out_error) {
    Ref<DirAccess> dir = DirAccess::open(godot_dir);
    if (!dir.is_valid()) {
        out_error = String("DirAccess::open failed for: ") + godot_dir;
        return false;
    }

    if (!rel_dir.empty()) {
        index.dirs.insert(rel_dir);
    }

    const Error err = dir->list_dir_begin();
    if (err != OK) {
        out_error = String("DirAccess::list_dir_begin failed for: ") + godot_dir;
        return false;
    }

    // Collect entries first so we don't nest multiple DirAccess iterators if needed,
    // and ensure deterministic traversal.
    std::vector<std::pair<String, bool>> entries;
    for (;;) {
        const String name = dir->get_next();
        if (name.is_empty()) {
            break;
        }
        if (name == "." || name == "..") {
            continue;
        }
        const bool is_dir = dir->current_is_dir();
        entries.emplace_back(name, is_dir);
    }
    dir->list_dir_end();

    for (const auto &entry : entries) {
        const String &name = entry.first;
        const bool is_dir = entry.second;
        const String child_godot = godot_dir.ends_with("/") ? (godot_dir + name) : (godot_dir + String("/") + name);
        const std::string name_utf8 = name.utf8().get_data();
        const std::string child_rel = rel_dir.empty() ? name_utf8 : (rel_dir + "/" + name_utf8);

        if (is_dir) {
            if (!scan_directory(child_godot, child_rel, index, out_error)) {
                return false;
            }
            continue;
        }

        // Skip Godot metadata files if present in external folders.
        if (name_utf8 == ".gdignore" || ends_with(name_utf8, ".import")) {
            continue;
        }

        const PackedByteArray bytes = FileAccess::get_file_as_bytes(child_godot);
        if (bytes.is_empty() && FileAccess::get_open_error() != OK) {
            out_error = String("FileAccess::get_file_as_bytes failed for: ") + child_godot;
            return false;
        }

        std::vector<uint8_t> data(static_cast<std::size_t>(bytes.size()));
        if (!data.empty()) {
            std::memcpy(data.data(), bytes.ptr(), data.size());
        }

        std::string canonical_rel = blunted::NormalizeVfsPath(child_rel);
        // .gpfwav files avoid Godot's automatic WAV->.sample import in PCK; expose them
        // under their canonical .wav key (while also accepting raw .wav in external roots).
        if (ends_with(canonical_rel, ".gpfwav")) {
            canonical_rel = canonical_rel.substr(0, canonical_rel.size() - 7) + ".wav";
        }
        index.files[canonical_rel] = std::move(data);
    }

    return true;
}

} // namespace

bool install_godot_vfs(const String &data_root, String &out_error) {
    std::lock_guard<std::mutex> lock(g_load_mutex);

    String clean_root = data_root;
    while (clean_root.length() > 1 && clean_root.ends_with("/") && !clean_root.ends_with("://")) {
        clean_root = clean_root.substr(0, clean_root.length() - 1);
    }

    auto index = std::make_shared<VfsIndex>();
    index->dirs.insert("");
    if (!scan_directory(clean_root, "", *index, out_error)) {
        return false;
    }

    index->sorted_paths.reserve(index->files.size());
    for (const auto &kv : index->files) {
        index->sorted_paths.push_back(kv.first);
    }
    std::sort(index->sorted_paths.begin(), index->sorted_paths.end());

    // Validate required simulation assets before activating the VFS.
    auto cfg_it = index->files.find("football.config");
    auto base_it = index->files.find("media/animations/base.anim.util");
    if (cfg_it == index->files.end() || base_it == index->files.end() || base_it->second.empty()) {
        out_error = String("missing football.config or non-empty media/animations/base.anim.util in: ") + clean_root;
        return false;
    }

    std::shared_ptr<const VfsIndex> immutable = index;

    blunted::GpfVfs vfs;
    vfs.read_file = [immutable](const std::string &rel_path, std::vector<uint8_t> &out) -> bool {
        const std::string norm = blunted::NormalizeVfsPath(rel_path);
        auto it = immutable->files.find(norm);
        if (it == immutable->files.end()) {
            return false;
        }
        out = it->second;
        return true;
    };

    vfs.file_exists = [immutable](const std::string &rel_path) -> bool {
        const std::string norm = blunted::NormalizeVfsPath(rel_path);
        return immutable->files.find(norm) != immutable->files.end();
    };

    vfs.list_files = [immutable](const std::string &rel_dir, bool recursive, std::vector<std::string> &out_rel_paths) -> bool {
        out_rel_paths.clear();
        const std::string norm = blunted::NormalizeVfsPath(rel_dir);
        if (immutable->dirs.find(norm) == immutable->dirs.end()) {
            return false;
        }
        const std::string prefix = norm.empty() ? std::string() : (norm + "/");
        for (const std::string &path : immutable->sorted_paths) {
            if (!prefix.empty() && path.compare(0, prefix.size(), prefix) != 0) {
                continue;
            }
            if (!recursive) {
                if (path.find('/', prefix.size()) != std::string::npos) {
                    continue;
                }
            }
            out_rel_paths.push_back(path);
        }
        return true;
    };

    blunted::SetVfs(std::move(vfs));
    return true;
}

void clear_godot_vfs() {
    std::lock_guard<std::mutex> lock(g_load_mutex);
    blunted::SetVfs(blunted::GpfVfs{});
}

}
