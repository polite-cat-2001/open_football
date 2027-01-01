#ifndef OPEN_FOOTBALL_GPF_VFS_GODOT_H
#define OPEN_FOOTBALL_GPF_VFS_GODOT_H

#include <godot_cpp/variant/string.hpp>

namespace open_football {

// One-shot scan of data_root (e.g. "res://gpf_data" inside PCK/APK/bundle or an
// external directory) into an immutable in-memory index, installed into blunted::SetVfs().
// After this returns true, all GpfVfs calls are 100% lock-free and safe from any C++ thread.
bool install_godot_vfs(const godot::String &data_root, godot::String &out_error);

// Releases the in-memory VFS buffer and restores the default fallback VFS.
void clear_godot_vfs();

}

#endif
