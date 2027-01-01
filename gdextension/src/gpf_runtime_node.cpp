#include "gpf_runtime_node.h"
#include "godot_audio_renderer.h"
#include "gpf_vfs_godot.h"
#include "base/vfs.hpp"

#include <godot_cpp/core/class_db.hpp>
#include <godot_cpp/core/object.hpp>
#include <godot_cpp/classes/audio_server.hpp>
#include <godot_cpp/classes/audio_stream_player.hpp>
#include <godot_cpp/classes/audio_stream_wav.hpp>
#include <godot_cpp/classes/display_server.hpp>
#include <godot_cpp/classes/os.hpp>
#include <godot_cpp/classes/project_settings.hpp>
#include <godot_cpp/variant/packed_byte_array.hpp>
#include <godot_cpp/variant/utility_functions.hpp>

#include "blunted.hpp"
#include "systems/audio/audio_system.hpp"
#include "gamecontext.hpp"
#include "gametask.hpp"
#include "hid/ihidevice.hpp"
#include "hid/gamepad.hpp"
#include "main.hpp"
#include "session/gpf_session_state.hpp"
#include "data/tacticschemes.hpp"
#include "net/matchsnapshot.hpp"
#include "net/nethiddevice.hpp"
#include "net/netassets.hpp"
#include "net/netbuffer.hpp"
#include "net/netclient.hpp"
#include "net/netmessages.hpp"
#include "net/netserver.hpp"
#include "data/matchdata.hpp"
#include "onthepitch/match.hpp"
#include "onthepitch/player/player.hpp"
#include "onthepitch/player/playerofficial.hpp"
#include "onthepitch/player/keeper_v2/keeper_v2_brain.hpp"
#include "onthepitch/player/keeper_v2/keeper_v2_clips.hpp"
#include "onthepitch/player/keeper_v2/keeper_v2_controller.hpp"
#include "onthepitch/referee.hpp"
#include "onthepitch/setpiece/setpiecepresentation.hpp"
#include "onthepitch/team.hpp"
#include "procedural_pitch.h"
#include "scene/scene3d/scene3d.hpp"
#include "base/math/bluntmath.hpp"
#include "managers/usereventmanager.hpp"
#include "gamedefines.hpp"

#include <algorithm>
#include <cmath>
#include <filesystem>
#include <list>
#include <string>
#include <vector>

using namespace godot;

namespace {

constexpr unsigned long TICK_MS = 10;

// blunted::Initialize() starts the original runtime's managers plus its worker,
// renderer and audio threads. They must be stopped before the extension DLL
// unloads or the process faults at exit, so remember that a teardown is owed.
// One-shot: the runtime itself is process-lifetime.
bool g_gpf_runtime_initialized = false;
bool g_gpf_runtime_shutdown = false;

godot::Vector3 to_godot(const blunted::Vector3 &v) {
    return godot::Vector3(v.coords[0], v.coords[1], v.coords[2]);
}

godot::Quaternion to_godot(const blunted::Quaternion &q) {
    return godot::Quaternion(q.elements[0], q.elements[1], q.elements[2], q.elements[3]);
}

// Right-handed (det = +1) maps from goal-local BoxNetSim coords to Godot scene space.
//   goal = 0 (raw -X, scene +X): pos = ( pitchHalfW + z, y, -x), dir = ( z, y, -x)
//   goal = 1 (raw +X, scene -X): pos = (-pitchHalfW - z, y,  x), dir = (-z, y,  x)
godot::Vector3 goal_net_local_to_scene(int goal, const blunted::Vector3 &p) {
    return (goal == 0) ? godot::Vector3(pitchHalfW + p.coords[2], p.coords[1], -p.coords[0])
                       : godot::Vector3(-pitchHalfW - p.coords[2], p.coords[1], p.coords[0]);
}

godot::Vector3 goal_net_local_dir_to_scene(int goal, const blunted::Vector3 &d) {
    return (goal == 0) ? godot::Vector3(d.coords[2], d.coords[1], -d.coords[0])
                       : godot::Vector3(-d.coords[2], d.coords[1], d.coords[0]);
}

bool is_existing_file(const std::filesystem::path &path) {
    std::error_code ec;
    return std::filesystem::is_regular_file(path, ec);
}

bool is_nonempty_file(const std::filesystem::path &path) {
    std::error_code ec;
    return std::filesystem::is_regular_file(path, ec) && std::filesystem::file_size(path, ec) > 0;
}

Variant value_or(const Dictionary &source, const char *key, const Variant &fallback = Variant()) {
    const String name(key);
    if (source.has(name)) {
        return source[name];
    }
    return fallback;
}

std::string to_std_string(const Variant &value) {
    const String text = value;
    return std::string(text.utf8().get_data());
}

// Godot lobby screens can name the action (faithful to e_NetLobbyAction_*) or
// pass the raw enum value; tests use both.
int lobby_action_from_variant(const Variant &value) {
    if (value.get_type() == Variant::INT) {
        return (int)value;
    }
    if (value.get_type() != Variant::STRING) {
        return -1;
    }
    const String name = String(value).to_lower().replace("_", "");
    if (name == "setside") return e_NetLobbyAction_SetSide;
    if (name == "setready") return e_NetLobbyAction_SetReady;
    if (name == "movecursor") return e_NetLobbyAction_MoveCursor;
    if (name == "committeam") return e_NetLobbyAction_CommitTeam;
    if (name == "setselection") return e_NetLobbyAction_SetSelection;
    if (name == "setteamready") return e_NetLobbyAction_SetTeamReady;
    if (name == "setdevice") return e_NetLobbyAction_SetDevice;
    if (name == "devicelost") return e_NetLobbyAction_DeviceLost;
    if (name == "requestsideselect") return e_NetLobbyAction_RequestSideSelect;
    if (name == "setresumeready") return e_NetLobbyAction_SetResumeReady;
    if (name == "setmatchoptions") return e_NetLobbyAction_SetMatchOptions;
    if (name == "backtoteams") return e_NetLobbyAction_BackToTeams;
    if (name == "requestsubstitution") return e_NetLobbyAction_RequestSubstitution;
    if (name == "cancelsubstitution") return e_NetLobbyAction_CancelSubstitution;
    if (name == "planswap") return e_NetLobbyAction_PlanSwap;
    if (name == "hubvote") return e_NetLobbyAction_HubVote;
    if (name == "planscheme") return e_NetLobbyAction_PlanScheme;
    if (name == "planrole") return e_NetLobbyAction_PlanRole;
    return -1;
}

blunted::Vector3 to_blunted(const godot::Vector3 &value) {
    return blunted::Vector3((float)value.x, (float)value.y, (float)value.z);
}

blunted::Vector3 to_blunted_plane(const godot::Vector2 &value) {
    return blunted::Vector3((float)value.x, (float)value.y, 0.0f);
}

bool read_package_player(const Dictionary &source, PlayerDataRaw &player, String &error) {
    player.databaseID = (int)value_or(source, "database_id");
    player.firstName = to_std_string(value_or(source, "first_name"));
    player.lastName = to_std_string(value_or(source, "last_name"));
    player.roleString = to_std_string(value_or(source, "role"));
    player.skinColor = (int)value_or(source, "skin_color", 1);
    player.hairStyle = to_std_string(value_or(source, "hair_style", "short01"));
    player.hairColor = to_std_string(value_or(source, "hair_color", "darkblonde"));
    const double height = (double)value_or(source, "height", 1.8);
    // Same plausibility guard as the database loader: a broken height collapses
    // the fullbody model, so keep the default instead.
    player.height = (height >= 1.4 && height <= 2.3) ? (float)height : 1.8f;
    player.strongFoot = (int)value_or(source, "strong_foot", 0);
    player.tmId = (int)value_or(source, "tm_id", 0);
    // The package carries the database base stat; the overall shown in the
    // squad/order screens reads it back through GetRaw().baseStat.
    player.baseStat = (float)(double)value_or(source, "base_stat", 0.0);
    const double fatigue_pct = (double)value_or(source, "fatigue", 100.0);
    player.initialFatigue = std::clamp((float)(fatigue_pct / 100.0), 0.05f, 1.0f);
    player.blocked = (bool)value_or(source, "blocked", false);

    const Variant stats_value = value_or(source, "stats");
    if (stats_value.get_type() != Variant::DICTIONARY) {
        error = "player " + String::num_int64(player.databaseID) + " has no stats dictionary";
        return false;
    }
    const Dictionary stats = stats_value;
    const Array keys = stats.keys();
    for (int i = 0; i < keys.size(); ++i) {
        const Variant &key = keys[i];
        player.stats[to_std_string(key)] = (float)(double)stats[key];
    }
    if (player.stats.empty()) {
        error = "player " + String::num_int64(player.databaseID) + " has no stats";
        return false;
    }
    return true;
}

bool read_package_team(const Dictionary &source, TeamDataRaw &team, String &error) {
    team.databaseID = (int)value_or(source, "database_id");
    team.name = to_std_string(value_or(source, "name"));
    team.shortName = to_std_string(value_or(source, "short_name"));
    team.logoUrl = to_std_string(value_or(source, "logo_url"));
    team.kitUrl = to_std_string(value_or(source, "kit_url"));
    team.formationXml = to_std_string(value_or(source, "formation_xml"));
    team.formationFactoryXml = to_std_string(value_or(source, "formation_factory_xml"));
    team.tacticsXml = to_std_string(value_or(source, "tactics_xml"));
    team.tacticsFactoryXml = to_std_string(value_or(source, "tactics_factory_xml"));
    auto parse_vec3 = [](const Variant &v, const godot::Vector3 &fallback) -> godot::Vector3 {
        if (v.get_type() == Variant::VECTOR3) return (godot::Vector3)v;
        if (v.get_type() == Variant::COLOR) {
            const Color c = (Color)v;
            return godot::Vector3(c.r, c.g, c.b);
        }
        if (v.get_type() == Variant::ARRAY) {
            const Array a = v;
            if (a.size() >= 3) return godot::Vector3((double)a[0], (double)a[1], (double)a[2]);
        }
        return fallback;
    };
    auto parse_vec2 = [](const Variant &v, const godot::Vector2 &fallback) -> godot::Vector2 {
        if (v.get_type() == Variant::VECTOR2) return (godot::Vector2)v;
        if (v.get_type() == Variant::ARRAY) {
            const Array a = v;
            if (a.size() >= 2) return godot::Vector2((double)a[0], (double)a[1]);
        }
        return fallback;
    };
    team.color1 = to_blunted(parse_vec3(value_or(source, "color1"), godot::Vector3(0.0, 0.0, 0.0)));
    team.color2 = to_blunted(parse_vec3(value_or(source, "color2"), godot::Vector3(1.0, 1.0, 1.0)));

    const Variant formation_value = value_or(source, "formation");
    if (formation_value.get_type() != Variant::ARRAY) {
        error = "team " + String::num_int64(team.databaseID) + " has no formation";
        return false;
    }
    const Array formation = formation_value;
    if (formation.size() != 11) {
        error = "team " + String::num_int64(team.databaseID) + " formation must have 11 slots";
        return false;
    }
    for (int i = 0; i < formation.size(); ++i) {
        const Variant &slot_value = formation[i];
        if (slot_value.get_type() != Variant::DICTIONARY) {
            error = "team " + String::num_int64(team.databaseID) + " has a broken formation slot";
            return false;
        }
        const Dictionary slot = slot_value;
        FormationEntry entry;
        entry.role = GetRoleFromString(to_std_string(value_or(slot, "role", "CM")));
        entry.databasePosition = to_blunted_plane(
            parse_vec2(value_or(slot, "database_position"), Vector2(0.0, 0.0)));
        entry.position = to_blunted_plane(
            parse_vec2(value_or(slot, "position"), Vector2(0.0, 0.0)));
        team.formation.push_back(entry);
    }

    const Variant players_value = value_or(source, "players");
    if (players_value.get_type() != Variant::ARRAY) {
        error = "team " + String::num_int64(team.databaseID) + " has no players";
        return false;
    }
    const Array players = players_value;
    if (players.size() < 11) {
        error = "team " + String::num_int64(team.databaseID) + " has fewer than 11 players";
        return false;
    }
    for (int i = 0; i < players.size(); ++i) {
        const Variant &player_value = players[i];
        if (player_value.get_type() != Variant::DICTIONARY) {
            error = "team " + String::num_int64(team.databaseID) + " has a broken player entry";
            return false;
        }
        PlayerDataRaw player;
        if (!read_package_player(player_value, player, error)) {
            return false;
        }
        team.players.push_back(player);
    }
    return true;
}

} // namespace

GpfRuntimeNode::GpfRuntimeNode() {
}

GpfRuntimeNode::~GpfRuntimeNode() {
    // A background match build must finish before the bridge (and the thread
    // object it lives in) goes away.
    join_match_build();
    // The original runtime is intentionally one-shot: do not call Exit/Shutdown.
    if (prematch_plan_data) {
        delete prematch_plan_data;
        prematch_plan_data = nullptr;
    }
}

void GpfRuntimeNode::_bind_methods() {
    ClassDB::bind_method(D_METHOD("set_data_root", "value"), &GpfRuntimeNode::set_data_root);
    ClassDB::bind_method(D_METHOD("get_data_root"), &GpfRuntimeNode::get_data_root);
    ClassDB::bind_method(D_METHOD("set_seed", "value"), &GpfRuntimeNode::set_seed);
    ClassDB::bind_method(D_METHOD("get_seed"), &GpfRuntimeNode::get_seed);
    ClassDB::bind_method(D_METHOD("set_manual_step", "value"), &GpfRuntimeNode::set_manual_step);
    ClassDB::bind_method(D_METHOD("get_manual_step"), &GpfRuntimeNode::get_manual_step);
    ClassDB::bind_method(D_METHOD("set_auto_start_match", "value"), &GpfRuntimeNode::set_auto_start_match);
    ClassDB::bind_method(D_METHOD("get_auto_start_match"), &GpfRuntimeNode::get_auto_start_match);
    ClassDB::bind_method(D_METHOD("set_human_control", "value"), &GpfRuntimeNode::set_human_control);
    ClassDB::bind_method(D_METHOD("get_human_control"), &GpfRuntimeNode::get_human_control);
    ClassDB::bind_method(D_METHOD("set_match_duration", "value"), &GpfRuntimeNode::set_match_duration);
    ClassDB::bind_method(D_METHOD("get_match_duration"), &GpfRuntimeNode::get_match_duration);
    ClassDB::bind_method(D_METHOD("is_runtime_ready"), &GpfRuntimeNode::is_runtime_ready);
    ClassDB::bind_method(D_METHOD("get_last_error"), &GpfRuntimeNode::get_last_error);
    ClassDB::bind_method(D_METHOD("start_runtime_now"), &GpfRuntimeNode::start_runtime_now);
    ClassDB::bind_method(D_METHOD("start_match"), &GpfRuntimeNode::start_match);
    ClassDB::bind_method(D_METHOD("stop_match"), &GpfRuntimeNode::stop_match);
    ClassDB::bind_method(D_METHOD("restart_match"), &GpfRuntimeNode::restart_match);
    ClassDB::bind_method(D_METHOD("start_match_async"), &GpfRuntimeNode::start_match_async);
    ClassDB::bind_method(D_METHOD("restart_match_async"), &GpfRuntimeNode::restart_match_async);
    ClassDB::bind_method(D_METHOD("is_match_building"), &GpfRuntimeNode::is_match_building);
    ClassDB::bind_method(D_METHOD("finish_match_build"), &GpfRuntimeNode::finish_match_build);
    ClassDB::bind_method(D_METHOD("set_match_package", "package"), &GpfRuntimeNode::set_match_package);
    ClassDB::bind_method(D_METHOD("has_match_package"), &GpfRuntimeNode::has_match_package);
    ClassDB::bind_method(D_METHOD("clear_prematch_plan_data"), &GpfRuntimeNode::clear_prematch_plan_data);
    ClassDB::bind_method(D_METHOD("get_match_report"), &GpfRuntimeNode::get_match_report);
    ClassDB::bind_method(D_METHOD("set_gameplay_settings", "values"), &GpfRuntimeNode::set_gameplay_settings);
    ClassDB::bind_method(D_METHOD("set_camera_settings", "values"), &GpfRuntimeNode::set_camera_settings);
    ClassDB::bind_method(D_METHOD("set_gamepad_settings", "values"), &GpfRuntimeNode::set_gamepad_settings);
    ClassDB::bind_method(D_METHOD("set_audio_volume", "value"), &GpfRuntimeNode::set_audio_volume);
    ClassDB::bind_method(D_METHOD("refresh_human_controllers"), &GpfRuntimeNode::refresh_human_controllers);
    ClassDB::bind_method(D_METHOD("net_host", "port", "name"), &GpfRuntimeNode::net_host);
    ClassDB::bind_method(D_METHOD("net_join", "address", "port", "name"), &GpfRuntimeNode::net_join);
    ClassDB::bind_method(D_METHOD("net_leave"), &GpfRuntimeNode::net_leave);
    ClassDB::bind_method(D_METHOD("net_lobby"), &GpfRuntimeNode::net_lobby);
    ClassDB::bind_method(D_METHOD("net_set_career_payload", "payload_json", "home_team_id",
                                  "away_team_id", "difficulty", "duration"),
                         &GpfRuntimeNode::net_set_career_payload);
    ClassDB::bind_method(D_METHOD("net_get_career_payload"),
                         &GpfRuntimeNode::net_get_career_payload);
    ClassDB::bind_method(D_METHOD("set_lobby_datapack", "datapack_id", "datapack_hash", "host_has_custom_visuals"),
                         &GpfRuntimeNode::set_lobby_datapack, DEFVAL(false));
    ClassDB::bind_method(D_METHOD("net_send_match_bundle", "bytes"),
                         &GpfRuntimeNode::net_send_match_bundle);
    ClassDB::bind_method(D_METHOD("net_match_bundle_progress"),
                         &GpfRuntimeNode::net_match_bundle_progress);
    ClassDB::bind_method(D_METHOD("net_take_match_bundle"),
                         &GpfRuntimeNode::net_take_match_bundle);
    ClassDB::bind_method(D_METHOD("net_send_catalog_index", "bytes"),
                         &GpfRuntimeNode::net_send_catalog_index);
    ClassDB::bind_method(D_METHOD("net_catalog_index_progress"),
                         &GpfRuntimeNode::net_catalog_index_progress);
    ClassDB::bind_method(D_METHOD("net_take_catalog_index"),
                         &GpfRuntimeNode::net_take_catalog_index);
    ClassDB::bind_method(D_METHOD("net_action", "action_type", "side", "value", "value2"),
                         &GpfRuntimeNode::net_action);
    ClassDB::bind_method(D_METHOD("net_commit_plan", "team_id", "ops"),
                         &GpfRuntimeNode::net_commit_plan);
    ClassDB::bind_method(D_METHOD("net_start"), &GpfRuntimeNode::net_start);
    ClassDB::bind_method(D_METHOD("net_take_match_setup"), &GpfRuntimeNode::net_take_match_setup);
    ClassDB::bind_method(D_METHOD("net_side_select_open"), &GpfRuntimeNode::net_side_select_open);
    ClassDB::bind_method(D_METHOD("net_side_select_commit"), &GpfRuntimeNode::net_side_select_commit);
    ClassDB::bind_method(D_METHOD("net_side_select_cancel"), &GpfRuntimeNode::net_side_select_cancel);
    ClassDB::bind_method(D_METHOD("is_net_active"), &GpfRuntimeNode::is_net_active);
    ClassDB::bind_method(D_METHOD("is_net_host"), &GpfRuntimeNode::is_net_host);
    ClassDB::bind_method(D_METHOD("is_net_client"), &GpfRuntimeNode::is_net_client);
    ClassDB::bind_method(D_METHOD("debug_get_scene_object_count"), &GpfRuntimeNode::debug_get_scene_object_count);
    ClassDB::bind_method(D_METHOD("debug_human_device"), &GpfRuntimeNode::debug_human_device);
    ClassDB::bind_method(D_METHOD("debug_human_state"), &GpfRuntimeNode::debug_human_state);
    ClassDB::bind_method(D_METHOD("step_fixed", "ticks"), &GpfRuntimeNode::step_fixed);
    ClassDB::bind_method(D_METHOD("get_snapshot"), &GpfRuntimeNode::get_snapshot);
    ClassDB::bind_method(D_METHOD("debug_get_plan_order", "team_id"), &GpfRuntimeNode::debug_get_plan_order);
    ClassDB::bind_method(D_METHOD("debug_get_plan", "team_id"), &GpfRuntimeNode::debug_get_plan);
    ClassDB::bind_method(D_METHOD("get_goal_net_topology"), &GpfRuntimeNode::get_goal_net_topology);
    ClassDB::bind_method(D_METHOD("get_goal_net_mesh", "goal"), &GpfRuntimeNode::get_goal_net_mesh);
    ClassDB::bind_method(D_METHOD("get_goal_net_positions", "goal"), &GpfRuntimeNode::get_goal_net_positions);
    ClassDB::bind_method(D_METHOD("get_goal_net_edges"), &GpfRuntimeNode::get_goal_net_edges);
    ClassDB::bind_method(D_METHOD("get_goal_net_layout"), &GpfRuntimeNode::get_goal_net_layout);
    ClassDB::bind_method(D_METHOD("debug_apply_remote_ball_snapshot", "ball_pos", "actual_time_ms"),
                         &GpfRuntimeNode::debug_apply_remote_ball_snapshot);
    ClassDB::bind_method(D_METHOD("debug_test_net_fk_input", "direction", "buttons_mask"),
                         &GpfRuntimeNode::debug_test_net_fk_input);
    ClassDB::bind_method(D_METHOD("debug_set_player_stat", "player_id", "stat_name", "value"),
                         &GpfRuntimeNode::debug_set_player_stat);
    ClassDB::bind_method(D_METHOD("debug_keeper_v2_evaluate", "params"),
                         &GpfRuntimeNode::debug_keeper_v2_evaluate);
    ClassDB::bind_method(D_METHOD("debug_keeper_v2_clips_summary"),
                         &GpfRuntimeNode::debug_keeper_v2_clips_summary);
    ClassDB::bind_method(D_METHOD("set_cpp_keeper_v2_enabled", "enabled"),
                         &GpfRuntimeNode::set_cpp_keeper_v2_enabled);
    ClassDB::bind_method(D_METHOD("is_cpp_keeper_v2_enabled"),
                         &GpfRuntimeNode::is_cpp_keeper_v2_enabled);
    ClassDB::bind_method(D_METHOD("set_lab_net_enabled", "enabled"), &GpfRuntimeNode::set_lab_net_enabled);
    ClassDB::bind_method(D_METHOD("reset_lab_net"), &GpfRuntimeNode::reset_lab_net);
    ClassDB::bind_method(D_METHOD("get_lab_net_layout"), &GpfRuntimeNode::get_lab_net_layout);
    ClassDB::bind_method(D_METHOD("get_lab_net_mesh"), &GpfRuntimeNode::get_lab_net_mesh);
    ClassDB::bind_method(D_METHOD("set_lab_net_capsules", "capsules"), &GpfRuntimeNode::set_lab_net_capsules);
    ClassDB::bind_method(D_METHOD("step_lab_net_external", "ball_pos_local", "ball_vel_local", "ball_active", "dt"),
                         &GpfRuntimeNode::step_lab_net_external);
    ClassDB::bind_method(D_METHOD("generate_pitch_maps", "width", "height", "grass", "overlay"), &GpfRuntimeNode::generate_pitch_maps);
    ClassDB::bind_method(D_METHOD("get_player_pose", "player_id"), &GpfRuntimeNode::get_player_pose);
    ClassDB::bind_method(D_METHOD("get_player_ids"), &GpfRuntimeNode::get_player_ids);
    ClassDB::bind_method(D_METHOD("debug_get_formation", "team_id"), &GpfRuntimeNode::debug_get_formation);
    ClassDB::bind_method(D_METHOD("get_human_player_id"), &GpfRuntimeNode::get_human_player_id);
    ClassDB::bind_method(D_METHOD("get_human_player_ids"), &GpfRuntimeNode::get_human_player_ids);
    ClassDB::bind_method(D_METHOD("get_human_team_id"), &GpfRuntimeNode::get_human_team_id);
    ClassDB::bind_method(D_METHOD("select_player", "player_id"), &GpfRuntimeNode::select_player);
    ClassDB::bind_method(D_METHOD("start_open_play", "player_id"), &GpfRuntimeNode::start_open_play);
    ClassDB::bind_method(D_METHOD("toggle_debug_park_opponents"), &GpfRuntimeNode::toggle_debug_park_opponents);
    ClassDB::bind_method(D_METHOD("set_solo_dribble_mode", "enabled", "player_id"),
                         &GpfRuntimeNode::set_solo_dribble_mode, DEFVAL(-1));
    ClassDB::bind_method(D_METHOD("set_solo_arena_mode", "enabled", "player_id"),
                         &GpfRuntimeNode::set_solo_arena_mode, DEFVAL(-1));
    ClassDB::bind_method(D_METHOD("set_solo_arena_duel_mode", "enabled", "human_player_id", "ai_player_id"),
                         &GpfRuntimeNode::set_solo_arena_duel_mode, DEFVAL(-1), DEFVAL(-1));
    ClassDB::bind_method(D_METHOD("set_solo_arena_hold_player", "hold"),
                         &GpfRuntimeNode::set_solo_arena_hold_player);
    ClassDB::bind_method(D_METHOD("load_arena_extra_anim", "abs_path"),
                         &GpfRuntimeNode::load_arena_extra_anim);
    ClassDB::bind_method(D_METHOD("debug_reset_solo_dribble", "player_pos", "ball_offset"),
                         &GpfRuntimeNode::debug_reset_solo_dribble);
    ClassDB::bind_method(D_METHOD("debug_reset_arena_duel", "human_pos", "ai_pos", "ball_offset"),
                         &GpfRuntimeNode::debug_reset_arena_duel);
    ClassDB::bind_method(D_METHOD("debug_start_arena_set_piece", "set_piece_type", "ball_pos"),
                         &GpfRuntimeNode::debug_start_arena_set_piece);
    ClassDB::bind_method(D_METHOD("debug_set_player_left_footed", "left_footed"),
                         &GpfRuntimeNode::debug_set_player_left_footed);
    ClassDB::bind_method(D_METHOD("debug_is_player_left_footed"),
                         &GpfRuntimeNode::debug_is_player_left_footed);
    ClassDB::bind_method(D_METHOD("set_ball_touch_debug", "cfg"), &GpfRuntimeNode::set_ball_touch_debug);
    ClassDB::bind_method(D_METHOD("get_ball_touch_debug"), &GpfRuntimeNode::get_ball_touch_debug);
    ClassDB::bind_method(D_METHOD("get_dribble_debug_info"), &GpfRuntimeNode::get_dribble_debug_info);
    ClassDB::bind_method(D_METHOD("set_penalty_dive_debug", "cfg"), &GpfRuntimeNode::set_penalty_dive_debug);
    ClassDB::bind_method(D_METHOD("get_penalty_dive_debug"), &GpfRuntimeNode::get_penalty_dive_debug);
    ClassDB::bind_method(D_METHOD("get_penalty_dive_debug_info"), &GpfRuntimeNode::get_penalty_dive_debug_info);
    ClassDB::bind_method(D_METHOD("debug_next_shootout_kick"), &GpfRuntimeNode::debug_next_shootout_kick);
    ClassDB::bind_method(D_METHOD("debug_restart_shootout"), &GpfRuntimeNode::debug_restart_shootout);
    ClassDB::bind_method(D_METHOD("set_sim_time_scale", "scale"), &GpfRuntimeNode::set_sim_time_scale);
    ClassDB::bind_method(D_METHOD("get_sim_time_scale"), &GpfRuntimeNode::get_sim_time_scale);
    ClassDB::bind_method(D_METHOD("begin_phase_break"), &GpfRuntimeNode::begin_phase_break);
    ClassDB::bind_method(D_METHOD("continue_after_phase_break"), &GpfRuntimeNode::continue_after_phase_break);
    ClassDB::bind_method(D_METHOD("clear_phase_break_pending"), &GpfRuntimeNode::clear_phase_break_pending);
    ClassDB::bind_method(D_METHOD("set_replay_active", "active"), &GpfRuntimeNode::set_replay_active);
    ClassDB::bind_method(D_METHOD("pause_match"), &GpfRuntimeNode::pause_match);
    ClassDB::bind_method(D_METHOD("resume_match"), &GpfRuntimeNode::resume_match);
    ClassDB::bind_method(D_METHOD("set_match_difficulty", "difficulty"), &GpfRuntimeNode::set_match_difficulty);
    ClassDB::bind_method(D_METHOD("get_match_difficulty"), &GpfRuntimeNode::get_match_difficulty);
    ClassDB::bind_method(D_METHOD("queue_substitution", "team_id", "out_player_id", "in_player_id"),
                         &GpfRuntimeNode::queue_substitution);
    ClassDB::bind_method(D_METHOD("cancel_substitution", "team_id", "out_slot"), &GpfRuntimeNode::cancel_substitution);
    ClassDB::bind_method(D_METHOD("get_pending_substitutions"), &GpfRuntimeNode::get_pending_substitutions);
    ClassDB::bind_method(D_METHOD("get_substitution_notices"), &GpfRuntimeNode::get_substitution_notices);
    ClassDB::bind_method(D_METHOD("get_substitution_notice_counter"), &GpfRuntimeNode::get_substitution_notice_counter);
    ClassDB::bind_method(D_METHOD("get_squad", "team_id"), &GpfRuntimeNode::get_squad);
    ClassDB::bind_method(D_METHOD("apply_tactical_scheme", "team_id", "scheme_index"),
                         &GpfRuntimeNode::apply_tactical_scheme);
    ClassDB::bind_method(D_METHOD("set_team_role", "team_id", "role", "slot"),
                         &GpfRuntimeNode::set_team_role);
    ClassDB::bind_method(D_METHOD("swap_squad_players", "team_id", "first_player_id", "second_player_id"),
                         &GpfRuntimeNode::swap_squad_players);
    ClassDB::bind_method(D_METHOD("is_set_piece_taker_menu_available"), &GpfRuntimeNode::is_set_piece_taker_menu_available);
    ClassDB::bind_method(D_METHOD("is_set_piece_taker_menu_open"), &GpfRuntimeNode::is_set_piece_taker_menu_open);
    ClassDB::bind_method(D_METHOD("open_set_piece_taker_menu"), &GpfRuntimeNode::open_set_piece_taker_menu);
    ClassDB::bind_method(D_METHOD("close_set_piece_taker_menu"), &GpfRuntimeNode::close_set_piece_taker_menu);
    ClassDB::bind_method(D_METHOD("request_set_piece_taker", "player_id"), &GpfRuntimeNode::request_set_piece_taker);
    ClassDB::bind_method(D_METHOD("get_set_piece_taker_candidates"), &GpfRuntimeNode::get_set_piece_taker_candidates);
    ClassDB::bind_method(D_METHOD("get_tick"), &GpfRuntimeNode::get_tick);
    ClassDB::bind_method(D_METHOD("set_button", "index", "pressed"), &GpfRuntimeNode::set_button);
    ClassDB::bind_method(D_METHOD("set_move", "x", "y"), &GpfRuntimeNode::set_move);
    ClassDB::bind_method(D_METHOD("set_keyboard_direction_override", "enabled", "dir"),
                         &GpfRuntimeNode::set_keyboard_direction_override);
    ClassDB::bind_method(D_METHOD("register_gamepad", "godot_device_id"), &GpfRuntimeNode::register_gamepad);
    ClassDB::bind_method(D_METHOD("set_controller_setup", "setup"), &GpfRuntimeNode::set_controller_setup);
    ClassDB::bind_method(D_METHOD("get_controller_setup"), &GpfRuntimeNode::get_controller_setup);
    ClassDB::bind_method(D_METHOD("set_gamepad_button", "slot", "button", "pressed"), &GpfRuntimeNode::set_gamepad_button);
    ClassDB::bind_method(D_METHOD("set_gamepad_axis", "slot", "axis", "value"), &GpfRuntimeNode::set_gamepad_axis);
    ClassDB::bind_method(D_METHOD("debug_set_ball", "position", "momentum"), &GpfRuntimeNode::debug_set_ball);
    ClassDB::bind_method(D_METHOD("debug_set_last_touch_team", "team_id"), &GpfRuntimeNode::debug_set_last_touch_team);
    ClassDB::bind_method(D_METHOD("debug_give_yellow_card", "team_id", "prefer_goalie"), &GpfRuntimeNode::debug_give_yellow_card, DEFVAL(false));
    ClassDB::bind_method(D_METHOD("debug_give_red_card", "team_id", "prefer_goalie"), &GpfRuntimeNode::debug_give_red_card, DEFVAL(false));
    ClassDB::bind_method(D_METHOD("debug_simulate_touch", "team_id", "player_slot", "touch_type"), &GpfRuntimeNode::debug_simulate_touch);
    ClassDB::bind_method(D_METHOD("debug_spam_message", "text", "time_ms"), &GpfRuntimeNode::debug_spam_message);
    ClassDB::bind_method(D_METHOD("debug_force_set_piece", "set_piece_type", "team_id"), &GpfRuntimeNode::debug_force_set_piece);
    ClassDB::bind_method(D_METHOD("debug_force_shootout"), &GpfRuntimeNode::debug_force_shootout);
    ClassDB::bind_method(D_METHOD("get_shootout_order", "team_id"), &GpfRuntimeNode::get_shootout_order);
    ClassDB::bind_method(D_METHOD("set_shootout_order", "team_id", "player_ids"), &GpfRuntimeNode::set_shootout_order);
    ClassDB::bind_method(D_METHOD("send_shootout_order", "team_id", "player_ids", "ready"), &GpfRuntimeNode::send_shootout_order);
    ClassDB::bind_method(D_METHOD("is_shootout_order_prepared", "team_id"), &GpfRuntimeNode::is_shootout_order_prepared);
    ClassDB::bind_method(D_METHOD("set_shootout_order_prepared", "team_id", "prepared"), &GpfRuntimeNode::set_shootout_order_prepared);
    ClassDB::bind_method(D_METHOD("set_shootout_order_pending", "pending"), &GpfRuntimeNode::set_shootout_order_pending);
    ClassDB::bind_method(D_METHOD("start_shootout"), &GpfRuntimeNode::start_shootout);
    ClassDB::bind_method(D_METHOD("debug_force_phase_break", "next_phase"), &GpfRuntimeNode::debug_force_phase_break);
    ClassDB::bind_method(D_METHOD("debug_park_shootout_order"), &GpfRuntimeNode::debug_park_shootout_order);
    ClassDB::bind_method(D_METHOD("debug_force_game_over"), &GpfRuntimeNode::debug_force_game_over);
    ClassDB::bind_method(D_METHOD("debug_skip_to_period_end"), &GpfRuntimeNode::debug_skip_to_period_end);
    ClassDB::bind_method(D_METHOD("debug_get_iterations"), &GpfRuntimeNode::debug_get_iterations);
    ClassDB::bind_method(D_METHOD("debug_get_animation_hash"), &GpfRuntimeNode::debug_get_animation_hash);
    ClassDB::bind_method(D_METHOD("debug_capture_snapshot_bytes"), &GpfRuntimeNode::debug_capture_snapshot_bytes);
    ClassDB::bind_method(D_METHOD("debug_apply_remote_snapshot_bytes", "bytes"), &GpfRuntimeNode::debug_apply_remote_snapshot_bytes);

    ADD_PROPERTY(PropertyInfo(Variant::STRING, "data_root"), "set_data_root", "get_data_root");
    ADD_PROPERTY(PropertyInfo(Variant::INT, "seed"), "set_seed", "get_seed");
    ADD_PROPERTY(PropertyInfo(Variant::BOOL, "manual_step"), "set_manual_step", "get_manual_step");
    ADD_PROPERTY(PropertyInfo(Variant::BOOL, "auto_start_match"), "set_auto_start_match", "get_auto_start_match");
    ADD_PROPERTY(PropertyInfo(Variant::BOOL, "human_control"), "set_human_control", "get_human_control");
    ADD_PROPERTY(PropertyInfo(Variant::FLOAT, "match_duration"), "set_match_duration", "get_match_duration");
}

void GpfRuntimeNode::_ready() {
    if (!manual_step) {
        start_runtime();
    }
}

void GpfRuntimeNode::_process(double delta) {
    if (using_godot_audio) {
        drain_audio_commands();
    }
    if (!runtime_ready || manual_step || !match) {
        return;
    }
    const bool network_match = is_net_active();
    // A finished network match keeps ticking: the peers only learn the result and
    // the host's end-of-match UI from the snapshots, and the match is paused, so
    // nothing simulates. A local match just stops.
    if (game_over_seen && !network_match) {
        return;
    }
    if (match->GetPause() && !network_match) {
        accumulator_ms = 0.0;
        return;
    }

    accumulator_ms += delta * 1000.0 * sim_time_scale;
    accumulator_ms = std::min(accumulator_ms, 250.0);

    int steps = 0;
    while (accumulator_ms >= (double)TICK_MS && steps < 10) {
        accumulator_ms -= (double)TICK_MS;
        step_one_tick();
        ++steps;
        if (game_over_seen) break;
    }

    if (match->GetPause()) {
        // Keep the paused network frame rendered while the session ticks. The
        // accumulator keeps its remainder (< TICK_MS): zeroing it here meant a
        // fast frame rate (delta < TICK_MS, e.g. 144 Hz) never accumulated a
        // single tick while paused, so the client stopped applying snapshots —
        // its end-of-match screen then only appeared when the match resumed.
        if (network_match) {
            put_frame(sim_time_ms);
        }
        return;
    }

    double alpha = std::clamp(accumulator_ms / (double)TICK_MS, 0.0, 0.999);
    unsigned long put_time = sim_time_ms + (unsigned long)(alpha * (double)TICK_MS);
    put_frame(put_time);
}

void GpfRuntimeNode::set_data_root(const String &value) {
    data_root = value;
}

String GpfRuntimeNode::get_data_root() const {
    return data_root;
}

void GpfRuntimeNode::set_seed(int value) {
    seed = value;
}

int GpfRuntimeNode::get_seed() const {
    return seed;
}

void GpfRuntimeNode::set_manual_step(bool value) {
    manual_step = value;
}

bool GpfRuntimeNode::get_manual_step() const {
    return manual_step;
}

void GpfRuntimeNode::set_auto_start_match(bool value) {
    auto_start_match = value;
}

bool GpfRuntimeNode::get_auto_start_match() const {
    return auto_start_match;
}

void GpfRuntimeNode::set_human_control(bool value) {
    human_control = value;
}

bool GpfRuntimeNode::get_human_control() const {
    return human_control;
}

void GpfRuntimeNode::set_match_duration(float value) {
    match_duration = value;
}

bool GpfRuntimeNode::has_match_package() const {
    return match_package_ready;
}

void GpfRuntimeNode::set_gameplay_settings(const Dictionary &values) {
    if (!runtime_ready) {
        return;
    }
    static const char *const keys[] = {
        "gameplay_shortpass_autodirection", "gameplay_shortpass_autopower",
        "gameplay_throughpass_autodirection", "gameplay_throughpass_autopower",
        "gameplay_highpass_autodirection", "gameplay_highpass_autopower",
        "gameplay_shot_autodirection", "gameplay_shot_curlspin",
        "gameplay_shot_curlaimout", "gameplay_agilityfactor",
        "gameplay_accelerationfactor", "gameplay_quantizeddirectionbias",
        "gameplay_goalkeeperskill", "gameplay_pace",
    };
    for (const char *key : keys) {
        if (values.has(key)) {
            GetConfiguration()->Set(key, (float)(double)values[key]);
        }
    }
}

void GpfRuntimeNode::set_camera_settings(const Dictionary &values) {
    if (!runtime_ready) {
        return;
    }
    const float zoom = (float)(double)value_or(values, "zoom", 0.5);
    const float height = (float)(double)value_or(values, "height", 0.3);
    const float fov = (float)(double)value_or(values, "fov", 0.4);
    const float angle = (float)(double)value_or(values, "angle", 0.0);
    GetConfiguration()->Set("camera_zoom", zoom);
    GetConfiguration()->Set("camera_height", height);
    GetConfiguration()->Set("camera_fov", fov);
    GetConfiguration()->Set("camera_anglefactor", angle);
    if (match) {
        match->SetCameraParams(zoom, height, fov, angle);
        // Thin LAN client: the camera normally comes from the host snapshot. Once this
        // peer changes its own camera settings, compute it locally from the synced
        // positions (same rule as the original CameraPage::UpdateCamera).
        if (match->IsRemotePresentation()) {
            match->SetRemoteCameraOverride(true);
        }
        // A paused local match stops simulating, so the presentation camera would stay
        // frozen until resume. Recompute it and publish it once per slider change so the
        // camera setup previews behind the pause menu. Stamping the sample just past the
        // last put and fetching a smoother-history later makes GetValue return it whole.
        // Network pauses keep the host frame.
        if (match->GetPause() && !is_net_active()) {
            const unsigned long preview_ms = sim_time_ms + (unsigned long)TICK_MS;
            match->UpdateIngameCamera();
            match->SetPresentationClock(true, preview_ms, preview_ms);
            match->PreparePutBuffers();
            put_frame(preview_ms + (unsigned long)temporalSmoother_history_ms);
        }
    }
}

void GpfRuntimeNode::set_gamepad_settings(const Dictionary &values) {
    if (!runtime_ready) {
        return;
    }
    const Array buttons = value_or(values, "buttons");
    const Array functions = value_or(values, "functions");
    const std::vector<IHIDevice *> &devices = GetControllers();
    for (size_t i = 0; i < devices.size(); ++i) {
        if (devices[i]->GetDeviceType() != e_HIDeviceType_Gamepad) {
            continue;
        }
        HIDGamepad *pad = static_cast<HIDGamepad *>(devices[i]);
        for (int b = 0; b < buttons.size() && b < e_ControllerButton_Size; ++b) {
            pad->SetControllerMapping((e_ControllerButton)b, (int)buttons[b]);
        }
        for (int f = 0; f < functions.size() && f < e_ButtonFunction_Size; ++f) {
            pad->SetFunctionMapping((e_ButtonFunction)f, (e_ControllerButton)(int)functions[f]);
        }
    }
}



void GpfRuntimeNode::set_audio_volume(float value) {
    if (!runtime_ready) {
        return;
    }
    // When match audio goes through Godot's AudioServer, Master bus volume/mute
    // (SettingsStore.apply_audio) already scales everything uniformly — keep
    // C++ audio_volume at 1.0 to avoid attenuating match audio twice.
    if (using_godot_audio) {
        GetConfiguration()->Set("audio_volume", 1.0f);
        return;
    }
    GetConfiguration()->Set("audio_volume", std::clamp(value, 0.0f, 1.0f));
}

void GpfRuntimeNode::drain_audio_commands() {
    if (!is_inside_tree()) {
        return;
    }
    std::vector<GodotAudioCommand> commands = GodotAudioBridge::drain();
    if (commands.empty()) {
        return;
    }
    auto lookup_player = [](uint64_t player_id) -> AudioStreamPlayer * {
        if (player_id == 0) {
            return nullptr;
        }
        return Object::cast_to<AudioStreamPlayer>(ObjectDB::get_instance(player_id));
    };

    for (const GodotAudioCommand &cmd : commands) {
        switch (cmd.type) {
        case GodotAudioCommand::Type::Create: {
            auto existing = audio_voices.find(cmd.id);
            if (existing != audio_voices.end()) {
                if (AudioStreamPlayer *old_player = lookup_player(existing->second.player_id)) {
                    old_player->stop();
                    old_player->queue_free();
                }
                audio_voices.erase(existing);
            }
            Ref<AudioStreamWAV> wav;
            wav.instantiate();
            PackedByteArray data;
            data.resize(static_cast<int64_t>(cmd.pcm.size()));
            if (!cmd.pcm.empty()) {
                std::memcpy(data.ptrw(), cmd.pcm.data(), cmd.pcm.size());
            }
            wav->set_data(data);
            wav->set_format(cmd.bits == 8 ? AudioStreamWAV::FORMAT_8_BITS : AudioStreamWAV::FORMAT_16_BITS);
            wav->set_stereo(cmd.channels == 2);
            wav->set_mix_rate(static_cast<int32_t>(cmd.frequency));
            const int bytes_per_frame = (cmd.bits / 8) * cmd.channels;
            const int total_frames = (bytes_per_frame > 0)
                ? static_cast<int>(cmd.pcm.size() / static_cast<size_t>(bytes_per_frame))
                : 0;
            wav->set_loop_mode(AudioStreamWAV::LOOP_DISABLED);
            wav->set_loop_begin(0);
            wav->set_loop_end(total_frames);

            AudioStreamPlayer *player = memnew(AudioStreamPlayer);
            player->set_name(String("GpfAudio_") + String::num_int64(cmd.id));
            player->set_process_mode(Node::PROCESS_MODE_ALWAYS);
            player->set_bus(StringName("Master"));
            player->set_stream(wav);
            player->set_volume_linear(0.1f);
            player->set_pitch_scale(1.0f);
            add_child(player);

            AudioVoice voice;
            voice.stream = wav;
            voice.player_id = player->get_instance_id();
            voice.loop_end_frames = total_frames;
            voice.gain = 0.1f;
            voice.pitch = 1.0f;
            voice.loop = false;
            audio_voices[cmd.id] = std::move(voice);
            break;
        }
        case GodotAudioCommand::Type::Delete: {
            auto it = audio_voices.find(cmd.id);
            if (it != audio_voices.end()) {
                if (AudioStreamPlayer *player = lookup_player(it->second.player_id)) {
                    player->stop();
                    player->queue_free();
                }
                audio_voices.erase(it);
            }
            break;
        }
        case GodotAudioCommand::Type::Play: {
            auto it = audio_voices.find(cmd.id);
            if (it != audio_voices.end()) {
                if (solo_arena_mode && it->second.loop) {
                    break;
                }
                if (AudioStreamPlayer *player = lookup_player(it->second.player_id)) {
                    if (player->is_inside_tree()) {
                        player->play(0.0f);
                    }
                }
            }
            break;
        }
        case GodotAudioCommand::Type::SetParam: {
            auto it = audio_voices.find(cmd.id);
            if (it == audio_voices.end()) {
                break;
            }
            AudioVoice &voice = it->second;
            AudioStreamPlayer *player = lookup_player(voice.player_id);
            switch (cmd.param) {
            case blunted::e_AudioRenderer_SourceParameter_Gain:
                voice.gain = std::max(0.0f, cmd.value);
                if (player) {
                    player->set_volume_linear((solo_arena_mode && voice.loop) ? 0.0f : voice.gain);
                }
                break;
            case blunted::e_AudioRenderer_SourceParameter_Pitch:
                voice.pitch = std::max(0.01f, cmd.value);
                if (player) {
                    player->set_pitch_scale(voice.pitch);
                }
                break;
            case blunted::e_AudioRenderer_SourceParameter_Loop: {
                const bool want_loop = (std::lround(cmd.value) != 0);
                if (want_loop != voice.loop) {
                    voice.loop = want_loop;
                    if (voice.stream.is_valid()) {
                        voice.stream->set_loop_mode(
                            want_loop ? AudioStreamWAV::LOOP_FORWARD : AudioStreamWAV::LOOP_DISABLED);
                        voice.stream->set_loop_begin(0);
                        voice.stream->set_loop_end(voice.loop_end_frames);
                    }
                }
                if (solo_arena_mode && want_loop && player) {
                    player->stop();
                    player->set_volume_linear(0.0f);
                }
                break;
            }
            default:
                break;
            }
            break;
        }
        }
    }
}

void GpfRuntimeNode::silence_audio_voices() {
    if (!using_godot_audio) {
        return;
    }
    drain_audio_commands();
    for (auto &kv : audio_voices) {
        kv.second.gain = 0.0f;
        if (AudioStreamPlayer *player = Object::cast_to<AudioStreamPlayer>(
                ObjectDB::get_instance(kv.second.player_id))) {
            player->set_volume_linear(0.0f);
            player->stop();
        }
    }
}

void GpfRuntimeNode::refresh_human_controllers() {
    if (!runtime_ready || !sessionState || !match) {
        return;
    }
    // Network sides are authoritative on the host (NetMatchSession).
    if (is_net_active()) {
        return;
    }
    apply_controller_setup();
    match->UpdateControllerSetup();
}

bool GpfRuntimeNode::is_net_active() const {
    return net_server != nullptr || net_client != nullptr;
}

bool GpfRuntimeNode::is_net_host() const {
    return net_server != nullptr;
}

bool GpfRuntimeNode::is_net_client() const {
    return net_client != nullptr;
}

bool GpfRuntimeNode::net_host(int port, const String &name) {
    if (!runtime_ready || !sessionState) {
        last_error = "net_host called before the runtime started";
        UtilityFunctions::printerr(last_error);
        return false;
    }
    if (is_net_active()) {
        last_error = "a network session is already active";
        UtilityFunctions::printerr(last_error);
        return false;
    }
    if (port <= 0 || port > 65535) {
        last_error = "invalid port";
        UtilityFunctions::printerr(last_error);
        return false;
    }

    std::shared_ptr<NetServer> server(new NetServer((uint16_t)port));
    if (!server->Start()) {
        last_error = "could not bind port " + String::num_int64(port);
        UtilityFunctions::printerr(last_error);
        return false;
    }
    const String host_name = name.is_empty() ? String("Host") : name;
    server->ClearCareerPayload();
    server->SetHostName(to_std_string(host_name));

    net_server = server;
    net_client.reset();
    sessionState->SetNetClient(std::shared_ptr<NetClient>());
    sessionState->SetNetServer(server);
    last_error = "";
    return true;
}

bool GpfRuntimeNode::net_join(const String &address, int port, const String &name) {
    if (!runtime_ready || !sessionState) {
        last_error = "net_join called before the runtime started";
        UtilityFunctions::printerr(last_error);
        return false;
    }
    if (is_net_active()) {
        last_error = "a network session is already active";
        UtilityFunctions::printerr(last_error);
        return false;
    }
    if (address.is_empty()) {
        last_error = "invalid address";
        UtilityFunctions::printerr(last_error);
        return false;
    }
    if (port <= 0 || port > 65535) {
        last_error = "invalid port";
        UtilityFunctions::printerr(last_error);
        return false;
    }

    std::shared_ptr<NetClient> client(new NetClient());
    client->SetPlayerName(to_std_string(name.is_empty() ? String("Player") : name));
    if (!client->Connect(NetAddress(to_std_string(address), (uint16_t)port))) {
        last_error = "could not start the network client";
        UtilityFunctions::printerr(last_error);
        return false;
    }

    net_client = client;
    net_server.reset();
    sessionState->SetNetServer(std::shared_ptr<NetServer>());
    sessionState->SetNetClient(client);
    last_error = "";
    return true;
}

bool GpfRuntimeNode::net_leave() {
    const bool was_active = is_net_active();
    // stop_match() also joins a build that finished on its worker but was never
    // joined; a plain `if (match)` would leave that Match alive inside GameTask.
    stop_match();
    if (net_server) {
        net_server->ClearCareerPayload();
        net_server->Stop();
        net_server.reset();
    }
    if (net_client) {
        net_client->Disconnect();
        net_client.reset();
    }
    if (sessionState) {
        sessionState->SetNetServer(std::shared_ptr<NetServer>());
        sessionState->SetNetClient(std::shared_ptr<NetClient>());
    }
    last_error = "";
    return was_active;
}

Dictionary GpfRuntimeNode::net_lobby() {
    // The shell polls the lobby from a non-ticking (manual-step) runtime. Drain
    // queued plan edits here so pre-match swaps/schemes/roles apply and relay.
    // Wait until the pre-match MatchData exists, otherwise an early poll would
    // consume a queued swap with nowhere to apply it.
    if (sessionState && sessionState->GetMatchData()) sessionState->ProcessNetworkPlanEditsNow();
    Dictionary result;
    const bool host = net_server != nullptr;
    const bool client = net_client != nullptr;
    result["active"] = host || client;
    result["is_host"] = host;
    result["is_client"] = client;
    result["local_id"] = host ? 0 : (client ? (int)net_client->GetPlayerId() : -1);

    int connection = (int)e_NetConnectionState_Disconnected;
    if (host) {
        connection = net_server->IsRunning() ? (int)e_NetConnectionState_Connected
                                             : (int)e_NetConnectionState_Disconnected;
    } else if (client) {
        connection = (int)net_client->GetState();
    }
    result["connection"] = connection;

    int rtt_ms = -1;
    if (host) {
        rtt_ms = net_server->GetMaxClientRtt_ms();
    } else if (client) {
        rtt_ms = net_client->GetRtt_ms();
    }
    result["rtt_ms"] = rtt_ms;

    bool accepted = false;
    int reject_reason = (int)e_NetReject_None;
    String reject_text;
    if (host) {
        accepted = net_server->IsRunning();
    } else if (client) {
        const NetServerHello hello = net_client->GetServerHello();
        accepted = hello.accepted;
        reject_reason = (int)hello.reason;
        reject_text = String::utf8(hello.reasonText.c_str());
    }
    result["accepted"] = accepted;
    result["reject_reason"] = reject_reason;
    result["reject_text"] = reject_text;

    NetLobbyState state;
    if (host) {
        state = net_server->GetLobbyState();
    } else if (client) {
        state = net_client->GetLobbyState();
    }

    Dictionary lobby;
    lobby["revision"] = (int)state.revision;
    lobby["phase"] = state.phase;
    lobby["side_select"] = state.sideSelect;
    lobby["hub_vote"] = state.hubVote;
    lobby["career_mode"] = state.careerMode;

    Array players;
    for (size_t i = 0; i < state.players.size(); ++i) {
        const NetLobbyPlayer &player = state.players[i];
        Dictionary entry;
        entry["id"] = (int)player.id;
        entry["name"] = String::utf8(player.name.c_str());
        entry["side"] = player.side;
        entry["ready"] = player.ready;
        entry["is_host"] = player.isHost;
        entry["ping_ms"] = player.ping_ms;
        entry["device"] = player.device;
        entry["resume_ready"] = player.resumeReady;
        entry["hub_vote"] = player.hubVote;
        players.append(entry);
    }
    lobby["players"] = players;

    Array team_ids;
    Array country_ids;
    Array league_ids;
    Array team_ready;
    Array chooser;
    Array team_cursor;
    Array list_scroll;
    for (int side = 0; side < 2; ++side) {
        team_ids.append(state.teamId[side]);
        country_ids.append(state.countryId[side]);
        league_ids.append(state.leagueId[side]);
        team_ready.append(state.teamReady[side]);
        chooser.append((int)state.chooser[side]);
        team_cursor.append(state.teamCursor[side]);
        list_scroll.append(state.listScroll[side]);
    }
    lobby["team_ids"] = team_ids;
    lobby["country_ids"] = country_ids;
    lobby["league_ids"] = league_ids;
    lobby["team_ready"] = team_ready;
    lobby["chooser"] = chooser;
    lobby["team_cursor"] = team_cursor;
    lobby["list_scroll"] = list_scroll;
    lobby["match_difficulty"] = state.matchDifficulty;
    lobby["match_duration"] = state.matchDuration;
    lobby["datapack_id"] = String::utf8(state.datapackId.c_str());
    lobby["datapack_hash"] = String::utf8(state.datapackHash.c_str());
    lobby["host_has_custom_visuals"] = state.hostHasCustomVisuals;
    result["lobby"] = lobby;
    return result;
}

bool GpfRuntimeNode::net_set_career_payload(const String &payload_json, int home_team_id,
                                            int away_team_id, double difficulty, double duration) {
    if (!runtime_ready || !net_server) {
        last_error = "net_set_career_payload requires an active host session";
        UtilityFunctions::printerr(last_error);
        return false;
    }
    const std::string utf8 = to_std_string(payload_json);
    if (utf8.size() > (size_t)net_maxCareerPayloadBytes) {
        last_error = "career payload exceeds 524288 byte limit";
        UtilityFunctions::printerr(last_error);
        return false;
    }
    if (!net_server->SetCareerPayload(utf8, home_team_id, away_team_id,
                                      (float)difficulty, (float)duration)) {
        last_error = "SetCareerPayload failed";
        UtilityFunctions::printerr(last_error);
        return false;
    }
    last_error = "";
    return true;
}

String GpfRuntimeNode::net_get_career_payload() const {
    if (net_server) {
        const std::string payload = net_server->GetCareerPayload();
        return String::utf8(payload.c_str(), (int)payload.size());
    }
    if (net_client) {
        const std::string payload = net_client->GetCareerPayload();
        return String::utf8(payload.c_str(), (int)payload.size());
    }
    return String();
}

void GpfRuntimeNode::set_lobby_datapack(const String &datapack_id, const String &datapack_hash, bool host_has_custom_visuals) {
    if (!net_server) return;
    const CharString id_utf8 = datapack_id.utf8();
    const CharString hash_utf8 = datapack_hash.utf8();
    net_server->SetLobbyDatapack(
        std::string(id_utf8.get_data(), id_utf8.length()),
        std::string(hash_utf8.get_data(), hash_utf8.length()),
        host_has_custom_visuals
    );
}

static String blob_state_name(int state) {
    switch (state) {
        case 1: return "receiving";
        case 2: return "ready";
        case 3: return "timeout";
        case 4: return "error";
        default: return "idle";
    }
}

bool GpfRuntimeNode::net_send_match_bundle(const PackedByteArray &bytes) {
    if (!net_server || bytes.is_empty()) return false;
    std::vector<uint8_t> payload((size_t)bytes.size());
    std::memcpy(payload.data(), bytes.ptr(), (size_t)bytes.size());
    return net_server->BroadcastBlob(net_blobKind_MatchBundle, payload);
}

Dictionary GpfRuntimeNode::net_match_bundle_progress() const {
    Dictionary out;
    int st = 0;
    uint32_t rec = 0, tot = 0;
    if (net_client) {
        net_client->GetBlobProgress(net_blobKind_MatchBundle, st, rec, tot);
    }
    out["state"] = blob_state_name(st);
    out["received_bytes"] = (int64_t)rec;
    out["total_bytes"] = (int64_t)tot;
    return out;
}

PackedByteArray GpfRuntimeNode::net_take_match_bundle() {
    PackedByteArray out;
    if (!net_client) return out;
    std::vector<uint8_t> raw;
    if (!net_client->ConsumeBlob(net_blobKind_MatchBundle, raw) || raw.empty()) return out;
    out.resize((int64_t)raw.size());
    std::memcpy(out.ptrw(), raw.data(), raw.size());
    return out;
}

bool GpfRuntimeNode::net_send_catalog_index(const PackedByteArray &bytes) {
    if (!net_server || bytes.is_empty()) return false;
    std::vector<uint8_t> payload((size_t)bytes.size());
    std::memcpy(payload.data(), bytes.ptr(), (size_t)bytes.size());
    return net_server->BroadcastBlob(net_blobKind_CatalogIndex, payload);
}

Dictionary GpfRuntimeNode::net_catalog_index_progress() const {
    Dictionary out;
    int st = 0;
    uint32_t rec = 0, tot = 0;
    if (net_client) {
        net_client->GetBlobProgress(net_blobKind_CatalogIndex, st, rec, tot);
    }
    out["state"] = blob_state_name(st);
    out["received_bytes"] = (int64_t)rec;
    out["total_bytes"] = (int64_t)tot;
    return out;
}

PackedByteArray GpfRuntimeNode::net_take_catalog_index() {
    PackedByteArray out;
    if (!net_client) return out;
    std::vector<uint8_t> raw;
    if (!net_client->ConsumeBlob(net_blobKind_CatalogIndex, raw) || raw.empty()) return out;
    out.resize((int64_t)raw.size());
    std::memcpy(out.ptrw(), raw.data(), raw.size());
    return out;
}

bool GpfRuntimeNode::net_action(const Variant &action_type, int side, int value, int value2) {
    const int type = lobby_action_from_variant(action_type);
    if (type < 0) {
        last_error = "unknown lobby action";
        UtilityFunctions::printerr(last_error);
        return false;
    }

    NetLobbyAction action;
    action.type = type;
    action.side = side;
    action.value = value;
    action.value2 = value2;
    // The server attributes the action to the sending connection; the host is
    // always player 0.
    action.playerId = 0;
    if (net_server) {
        net_server->ApplyLobbyAction(action);
        return true;
    }
    if (net_client) {
        net_client->SendLobbyAction(action);
        return true;
    }
    last_error = "no network session";
    return false;
}

bool GpfRuntimeNode::net_commit_plan(int team_id, const PackedInt32Array &ops) {
    if (!runtime_ready || !sessionState || team_id < 0 || team_id > 1) {
        return false;
    }
    if (ops.size() % 3 != 0) {
        last_error = "net_commit_plan expects [type, a, b] triples";
        UtilityFunctions::printerr(last_error);
        return false;
    }
    NetPlanCommit commit;
    commit.side = team_id;
    for (int i = 0; i < ops.size(); i += 3) {
        NetPlanOp op;
        op.type = ops[i];
        op.a = ops[i + 1];
        op.b = ops[i + 2];
        commit.ops.push_back(op);
    }
    if (commit.ops.empty()) {
        return true;
    }
    if (net_client) {
        net_client->SendPlanCommit(commit);
        return true;
    }
    if (net_server) {
        sessionState->CommitPlanFromHost(team_id, commit.ops);
        return true;
    }
    // Offline match: the same net plan, applied locally (no peers to relay).
    sessionState->CommitPlanLocal(team_id, commit.ops);
    return true;
}

bool GpfRuntimeNode::net_start() {
    if (!runtime_ready || !sessionState || !gameTask) {
        last_error = "net_start called before the runtime started";
        UtilityFunctions::printerr(last_error);
        return false;
    }
    if (!net_server) {
        last_error = "net_start is a host action";
        UtilityFunctions::printerr(last_error);
        return false;
    }
    if (match) {
        last_error = "a match is already running";
        UtilityFunctions::printerr(last_error);
        return false;
    }

    const NetLobbyState state = net_server->GetLobbyState();
    if (state.teamId[0] <= 0 || state.teamId[1] <= 0) {
        last_error = "the lobby has not chosen both teams";
        UtilityFunctions::printerr(last_error);
        return false;
    }
    if (!match_package_ready ||
        match_package[0].databaseID != state.teamId[0] ||
        match_package[1].databaseID != state.teamId[1]) {
        last_error = "the match package teams differ from the lobby";
        UtilityFunctions::printerr(last_error);
        return false;
    }

    // The kickoff options are host-authoritative (see NetLobbyState).
    if (state.matchDuration > 0.0f) {
        package_duration = state.matchDuration;
    }
    if (state.matchDifficulty >= 0.0f) {
        package_difficulty = state.matchDifficulty;
    }

    NetMatchSetup setup;
    setup.teamId[0] = state.teamId[0];
    setup.teamId[1] = state.teamId[1];
    NetBuffer buffer;
    WriteMatchSetup(buffer, setup);
    net_server->BroadcastMessage(e_NetMessage_MatchSetup, buffer);

    sessionState->SetTeamIDs(std::to_string(setup.teamId[0]), std::to_string(setup.teamId[1]));
    if (!start_match()) {
        return false;
    }
    return true;
}

Dictionary GpfRuntimeNode::net_take_match_setup() {
    Dictionary result;
    if (!net_client) {
        return result;
    }
    NetMatchSetup setup;
    if (!net_client->ConsumeMatchSetup(setup)) {
        return result;
    }
    Array team_ids;
    team_ids.append(setup.teamId[0]);
    team_ids.append(setup.teamId[1]);
    result["team_ids"] = team_ids;
    return result;
}

bool GpfRuntimeNode::net_side_select_open() {
    if (!runtime_ready || !sessionState || !gameTask || !match) {
        last_error = "net_side_select_open called before the match started";
        UtilityFunctions::printerr(last_error);
        return false;
    }
    if (net_server) {
        // Resets every player's ready/resume vote and mirrors the state.
        net_server->SetSideSelectMode(true);
        last_error = "";
        return true;
    }
    if (net_client) {
        return net_action("request_side_select", 0, 1, 0);
    }
    last_error = "net_side_select_open needs a network match";
    UtilityFunctions::printerr(last_error);
    return false;
}

bool GpfRuntimeNode::net_side_select_commit() {
    if (!runtime_ready || !sessionState || !gameTask || !match) {
        last_error = "net_side_select_commit called before the match started";
        UtilityFunctions::printerr(last_error);
        return false;
    }
    if (!net_server) {
        last_error = "net_side_select_commit is a host action";
        UtilityFunctions::printerr(last_error);
        return false;
    }
    // RebindControllers applies the chosen sides and resumes the match.
    net_server->SetSideSelectMode(false);
    gameTask->RebindNetworkControllers();
    last_error = "";
    return true;
}

bool GpfRuntimeNode::net_side_select_cancel() {
    if (!runtime_ready || !sessionState || !gameTask || !match) {
        last_error = "net_side_select_cancel called before the match started";
        UtilityFunctions::printerr(last_error);
        return false;
    }
    if (net_server) {
        // Apply the chosen sides but keep the paused match (back to the pause
        // menu); resuming is a separate Continue vote.
        net_server->SetSideSelectMode(false);
        gameTask->ApplyNetworkControllers();
        last_error = "";
        return true;
    }
    if (net_client) {
        return net_action("request_side_select", 0, 0, 0);
    }
    last_error = "net_side_select_cancel needs a network match";
    UtilityFunctions::printerr(last_error);
    return false;
}

bool GpfRuntimeNode::set_match_package(const Dictionary &package) {
    if (match) {
        last_error = "cannot replace the match package while a match is running";
        return false;
    }

    last_error = "";
    const Variant home_value = value_or(package, "home");
    const Variant away_value = value_or(package, "away");
    if (home_value.get_type() != Variant::DICTIONARY || away_value.get_type() != Variant::DICTIONARY) {
        last_error = "match package needs home and away team dictionaries";
        UtilityFunctions::printerr(last_error);
        return false;
    }

    TeamDataRaw home;
    TeamDataRaw away;
    if (!read_package_team(home_value, home, last_error)) {
        last_error = "match package home: " + last_error;
        UtilityFunctions::printerr(last_error);
        return false;
    }
    if (!read_package_team(away_value, away, last_error)) {
        last_error = "match package away: " + last_error;
        UtilityFunctions::printerr(last_error);
        return false;
    }

    float duration = 1.0f;
    float difficulty = 0.8f;
    const Variant options_value = value_or(package, "options");
    if (options_value.get_type() == Variant::DICTIONARY) {
        const Dictionary options = options_value;
        duration = (float)(double)value_or(options, "duration", 1.0);
        difficulty = (float)(double)value_or(options, "difficulty", 0.8);
    }

    match_package[0] = home;
    match_package[1] = away;
    for (int team = 0; team < 2; ++team) {
        for (int role = 0; role < 6; ++role) package_roles[team][role] = -1;
        const Dictionary team_dict = (team == 0) ? Dictionary(home_value) : Dictionary(away_value);
        const Variant roles_value = value_or(team_dict, "roles");
        if (roles_value.get_type() != Variant::ARRAY) continue;
        const Array roles = roles_value;
        for (int role = 0; role < 6 && role < (int)roles.size(); ++role) {
            package_roles[team][role] = (int)roles[role];
        }
    }
    package_duration = std::clamp(duration, 0.0f, 2.0f);
    package_difficulty = std::clamp(difficulty, 0.0f, 1.0f);
    package_rules = MatchRules{};
    const Variant rules_value = value_or(package, "rules");
    if (rules_value.get_type() == Variant::DICTIONARY) {
        const Dictionary rules_dict = rules_value;
        if (!rules_dict.is_empty()) {
            package_rules.strictRules = true;
            package_rules.allowDraw = (bool)value_or(rules_dict, "allow_draw", true);
            const Variant tb_val = value_or(rules_dict, "tiebreak_method", "none");
            if (tb_val.get_type() == Variant::INT) {
                package_rules.tiebreakMethod = (int)tb_val;
            } else {
                const String tb_str = String(tb_val).strip_edges().to_lower();
                if (tb_str == "pens") package_rules.tiebreakMethod = 2;
                else if (tb_str == "extra_time_pens" || tb_str == "golden_goal") package_rules.tiebreakMethod = 1;
                else package_rules.tiebreakMethod = 0;
            }
            package_rules.isSecondLeg = (bool)value_or(rules_dict, "is_second_leg", false);
            package_rules.leg1Home = (int)value_or(rules_dict, "leg1_home", 0);
            package_rules.leg1Away = (int)value_or(rules_dict, "leg1_away", 0);
            package_rules.awayGoals = (bool)value_or(rules_dict, "away_goals", false);
            package_rules.awayGoalsExtraTime = (bool)value_or(rules_dict, "away_goals_extra_time", true);
        }
    }
    match_package_ready = true;

    // The pre-match hub edits MatchData, not the raw package. Build it as soon
    // as a package exists so plan swaps / schemes / roles can be applied before
    // start_match(); the runtime can also be started before the package, in
    // which case start_runtime() calls this after MenuTask is ready.
    ensure_prematch_plan_data();
    return true;
}


void GpfRuntimeNode::clear_prematch_plan_data() {
    if (!prematch_plan_data) return;
    delete prematch_plan_data;
    prematch_plan_data = nullptr;
    if (sessionState) sessionState->SetMatchData(0);
}


void GpfRuntimeNode::ensure_prematch_plan_data() {
    if (!sessionState || match || !match_package_ready) return;
    if (prematch_plan_data) {
        // Keep plan edits when the shell re-sets the same fixture (network
        // start sends the package again). Replace only on a different fixture.
        if (prematch_plan_data->GetTeamData(0)->GetDatabaseID() == match_package[0].databaseID &&
            prematch_plan_data->GetTeamData(1)->GetDatabaseID() == match_package[1].databaseID) {
            prematch_plan_data->SetMatchRules(package_rules);
            return;
        }
        clear_prematch_plan_data();
    }
    MatchData *data = new MatchData(match_package[0], match_package[1]);
    data->SetMatchRules(package_rules);
    for (int team = 0; team < 2; ++team) {
        for (int role = 0; role < e_TeamRole_SIZE; ++role) {
            if (package_roles[team][role] >= 0) {
                data->SetRolePlayer(team, (e_TeamRole)role, package_roles[team][role]);
            }
        }
    }
    prematch_plan_data = data;
    sessionState->SetMatchData(data);
}



float GpfRuntimeNode::get_match_duration() const {
    return match_duration;
}

bool GpfRuntimeNode::is_runtime_ready() const {
    return runtime_ready;
}

String GpfRuntimeNode::get_last_error() const {
    return last_error;
}

void GpfRuntimeNode::start_runtime_now() {
    start_runtime();
}

bool GpfRuntimeNode::start_runtime() {
    if (runtime_ready) {
        return true;
    }
    if (runtime_failed) {
        return false;
    }

    last_error = "";
    String root = data_root;
    if (root.is_empty()) {
        root = OS::get_singleton()->get_environment("GPF_CORE_DATA_ROOT");
    }
    if (root.is_empty()) {
        root = "res://gpf_data";
    }

    String vfs_error;
    bool vfs_ok = open_football::install_godot_vfs(root, vfs_error);
    if (!vfs_ok) {
        // Standalone fallback: look for gpf_data next to the executable.
        if (OS *os = OS::get_singleton()) {
            const String exe_dir = os->get_executable_path().get_base_dir();
            if (!exe_dir.is_empty()) {
                const String exe_candidate = exe_dir.path_join("gpf_data");
                String fallback_error;
                if (open_football::install_godot_vfs(exe_candidate, fallback_error)) {
                    root = exe_candidate;
                    vfs_ok = true;
                }
            }
        }
    }
    if (!vfs_ok ||
        !blunted::GetVfs().file_exists("football.config") ||
        !blunted::GetVfs().file_exists("media/animations/base.anim.util")) {
        runtime_failed = true;
        last_error = "GPF core data root not found (missing football.config or media/animations/base.anim.util): " + root;
        if (!vfs_error.is_empty()) {
            last_error += String(" (") + vfs_error + String(")");
        }
        UtilityFunctions::printerr(last_error);
        return false;
    }

    UtilityFunctions::print("GpfRuntimeNode: initializing original runtime at ", root);
    Properties *config = new Properties();
    config->LoadFile("football.config");
    config->Set("graphics3d_renderer", "mock");
    // Route match audio through Godot's AudioServer in windowed runs instead of
    // OpenAL. That way crowd, whistle and ball sounds share the exact same
    // system output device (and hot-switching when headphones connect/change)
    // and Master bus as the menu music. Headless keeps the no-op mock.
    DisplayServer *display_server = DisplayServer::get_singleton();
    const bool headless = display_server && display_server->get_name() == "headless";
    if (headless) {
        using_godot_audio = false;
        blunted::AudioSystem::SetCustomRendererFactory(nullptr);
        config->Set("audio_renderer", "mock");
    } else {
        using_godot_audio = true;
        blunted::AudioSystem::SetCustomRendererFactory(&create_godot_audio_renderer);
        config->Set("audio_renderer", "custom");
        config->Set("audio_volume", 1.0f);
    }
    config->Set("match_difficulty", 0.8f);
    config->Set("match_duration", match_duration);
    config->Set("debug", false);

    blunted::Initialize(*config);
    // Owed even if a later init step fails: the manager and renderer threads
    // are already live by now.
    g_gpf_runtime_initialized = true;
    if (!InitGameContext(*config)) {
        runtime_failed = true;
        last_error = "InitGameContext failed";
        UtilityFunctions::printerr(last_error);
        return false;
    }

    gameTask = std::shared_ptr<GameTask>(new GameTask());
    sessionState = std::shared_ptr<GpfSessionState>(new GpfSessionState());

    std::shared_ptr<TaskSequence> game_sequence(new TaskSequence("game", 10, false));
    game_sequence->AddUserTaskEntry(gameTask, e_TaskPhase_Get);
    GetScheduler()->RegisterTaskSequence(game_sequence);

    sessionState->SetTeamIDs("3", "8");
    runtime_ready = true;
    ensure_prematch_plan_data();

    // The menu/LAN lobby only needs the original singletons (MenuTask, game
    // task, input/audio) and creates the match later from the shell package.
    if (!auto_start_match) {
        UtilityFunctions::print("GpfRuntimeNode: runtime ready for the menu (no match)");
        return true;
    }
    if (!start_match()) {
        runtime_failed = true;
        runtime_ready = false;
        return false;
    }
    UtilityFunctions::print("GpfRuntimeNode: original match ready");
    return true;
}

bool GpfRuntimeNode::start_match() {
    // A build belongs to the thread that started it: join it with
    // finish_match_build() (or tear it down with stop_match()) first. Joining an
    // unfinished build here would leave its Match alive inside GameTask with no
    // way to finish the bridge side.
    if (match_build_running) {
        last_error = "a match build is in flight: finish_match_build() or stop_match() first";
        UtilityFunctions::printerr(last_error);
        return false;
    }
    if (!start_match_prepare()) {
        return false;
    }
    gameTask->Action(e_GameTaskMessage_StartMatch);
    return start_match_finalize();
}

bool GpfRuntimeNode::start_match_prepare() {
    if (!runtime_ready || !gameTask || !sessionState) {
        return false;
    }
    // Starting a second match on top of a live one would trip GameTask's
    // assert(!match). The caller must stop_match() first. A build that finished
    // on the worker but was not joined yet already owns a live Match inside
    // GameTask, while this node's `match` is still null.
    if (match || gameTask->GetMatch()) {
        last_error = "a match is already running: call stop_match() first";
        UtilityFunctions::printerr(last_error);
        return false;
    }

    last_error = "";
    if (!match_package_ready) {
        last_error = "no match package: the shell must call set_match_package() first";
        UtilityFunctions::printerr(last_error);
        return false;
    }
    sim_time_ms = 0;
    accumulator_ms = 0.0;
    game_over_seen = false;
    ended_in_regular_time = false;
    phase_break_pending = false;
    phase_break_next_phase = 0;
    park_opponents = false;
    solo_dribble_mode = false;
    solo_arena_mode = false;
    solo_dribble_player_id = -1;
    solo_arena_opponent_id = -1;
    sim_time_scale = 1.0;
    replay_active = false;
    replay_moment_pending = false;
    last_match_phase = 0;

    // Apply the shell's prematch options before Match reads them.
    GetConfiguration()->Set("match_duration", package_duration);
    GetConfiguration()->Set("match_difficulty", package_difficulty);

    // Everything the match needs is in the package: construct the match model
    // straight from it (no database queries).
    sessionState->SetTeamIDs(std::to_string(match_package[0].databaseID),
                         std::to_string(match_package[1].databaseID));
    // Reuse the hub's pre-match MatchData so lineup / scheme / role edits (and
    // network plan swaps already applied to it) carry into the match. Build a
    // fresh one only for paths that never created the pre-match state.
    MatchData *match_data = prematch_plan_data;
    if (match_data) {
        match_data->SetMatchRules(package_rules);
        prematch_plan_data = nullptr; // Match now owns it.
    } else {
        match_data = new MatchData(match_package[0], match_package[1]);
        match_data->SetMatchRules(package_rules);
        for (int team = 0; team < 2; ++team) {
            for (int role = 0; role < e_TeamRole_SIZE; ++role) {
                if (package_roles[team][role] >= 0) {
                    match_data->SetRolePlayer(team, (e_TeamRole)role, package_roles[team][role]);
                }
            }
        }
    }
    sessionState->SetMatchData(match_data);
    UtilityFunctions::print("GpfRuntimeNode: match built from package: ",
        String::utf8(match_package[0].name.c_str()), " vs ",
        String::utf8(match_package[1].name.c_str()));

    // The match reads the queued fixture in its constructor, so set it last.
    // It is re-applied every tick too: the original menu pages clear this
    // fixture, and the shell owns the setup for the whole match.
    // A network match must be born without local gamers: the host binds the
    // lobby devices in NetMatchSession::StartMatch, while a thin client keeps
    // none (the host is authoritative).
    if (is_net_active()) {
        sessionState->ClearControllerSetup();
    }
    apply_controller_setup();

    blunted::randomize(seed);
    return true;
}

bool GpfRuntimeNode::start_match_async() {
    if (match_build_running) {
        last_error = "a match build is in flight: finish_match_build() or stop_match() first";
        UtilityFunctions::printerr(last_error);
        return false;
    }
    // A finished build nobody joined already owns a live Match inside GameTask
    // (this node's `match` is only set by finish_match_build()).
    if (match || (gameTask && gameTask->GetMatch())) {
        last_error = "a match is already running: call stop_match() first";
        UtilityFunctions::printerr(last_error);
        return false;
    }
    match_build_finished = false;
    match_build_prepared = false;
    match_build_running = true;
    match_build_thread = std::thread([this]() {
        // Prepare (MatchData, loading page, controller setup) and build on the
        // same worker: the original engine already serialises match construction
        // against its Put/Process phases (getPhaseMutex/matchLifetimeMutex inside
        // GameTask), so the match can be born off the main thread.
        if (!start_match_prepare()) {
            match_build_finished = true;
            return;
        }
        match_build_prepared = true;
        if (gameTask) {
            gameTask->Action(e_GameTaskMessage_StartMatch);
        }
        match_build_finished = true;
    });
    return true;
}

bool GpfRuntimeNode::is_match_building() const {
    return match_build_running && !match_build_finished.load();
}

void GpfRuntimeNode::join_match_build() {
    if (match_build_thread.joinable()) {
        match_build_thread.join();
    }
    match_build_running = false;
}

bool GpfRuntimeNode::finish_match_build() {
    if (!match_build_running) {
        return match != nullptr;
    }
    join_match_build();
    if (!match_build_prepared) {
        // start_match_prepare() failed on the worker and already set last_error.
        return false;
    }
    return start_match_finalize();
}

bool GpfRuntimeNode::restart_match_async() {
    if (!runtime_ready) {
        if (!start_runtime()) {
            return false;
        }
    }
    stop_match();
    return start_match_async();
}

bool GpfRuntimeNode::start_match_finalize() {
    match = gameTask->GetMatch();
    if (!match) {
        last_error = "Match was not created";
        UtilityFunctions::printerr(last_error);
        return false;
    }
    match->SetAutoUpdateIngameCamera(true);

    // The original game pauses for an extended replay six seconds after a goal
    // and unpauses when the replay page closes. The Godot scene consumes this
    // moment with its own replay. Headless tests have no consumer, so keep the
    // original auto-resume behaviour when no replay is active.
    last_match_phase = (int)match->GetMatchPhase();
    match->sig_OnExtendedReplayMoment.connect([this](Match *m) {
        if (!m) return;
        replay_moment_pending = true;
        if (!replay_active) m->Pause(false);
    });
    match->sig_OnGameOver.connect([this](Match *m) {
        game_over_seen = true;
        // The signal fires on every processed tick once the match is over: only
        // the first call may pause, or the peers are flooded with PauseState
        // messages (one per tick) and the snapshots queue behind them.
        if (m && !m->GetPause()) m->Pause(true);
    });
    // The original UI opens its phase menu from sig_OnMatchPhaseChange. The
    // runtime only records the request here: the Godot presentation decides
    // when to show the overlay and calls begin_phase_break(). Headless tests
    // must keep simulating straight through the break.
    match->sig_OnMatchPhaseChange.connect([this](Match *m) {
        if (!m) return;
        phase_break_pending = true;
        phase_break_next_phase = (int)m->GetMatchPhase();
    });

    match->SetPresentationClock(true, TICK_MS, TICK_MS);
    blunted::randomize(seed);
    if (using_godot_audio) {
        drain_audio_commands();
    }
    return true;
}

void GpfRuntimeNode::stop_match() {
    if (!runtime_ready || !gameTask) {
        return;
    }
    // A build in flight owns the match pointer until it is joined.
    join_match_build();
    // Safe to call repeatedly: GameTask only tears down when a match exists.
    gameTask->Action(e_GameTaskMessage_StopMatch);
    match = nullptr;
    silence_audio_voices();
    // A pre-match plan that was never handed to a Match must be released here.
    clear_prematch_plan_data();
    sim_time_ms = 0;
    accumulator_ms = 0.0;
    game_over_seen = false;
    ended_in_regular_time = false;
    phase_break_pending = false;
    phase_break_next_phase = 0;
    park_opponents = false;
    solo_dribble_mode = false;
    solo_arena_mode = false;
    solo_dribble_player_id = -1;
    solo_arena_opponent_id = -1;
    sim_time_scale = 1.0;
    replay_active = false;
    replay_moment_pending = false;
    last_match_phase = 0;
}

bool GpfRuntimeNode::restart_match() {
    if (!runtime_ready) {
        return start_runtime();
    }
    stop_match();
    return start_match();
}

void GpfRuntimeNode::apply_controller_setup() {
    if (!runtime_ready || !sessionState) {
        return;
    }
    // A thin client has no local gamers, but it still samples its own pad for
    // input frames. Publish its SideSelection too so both peers bind the
    // shell-fed virtual pad (the one gated by window focus).
    std::vector<SideSelection> sides;
    if (human_control) {
        if (shell_controllers.empty()) {
            // No shell selection (headless default): the keyboard plays home.
            // A network peer's device comes from its lobby entry instead.
            if (!is_net_active()) {
                SideSelection keyboard;
                keyboard.controllerID = 0;
                keyboard.joystickID = 0;
                keyboard.side = -1;
                keyboard.confirmed = true;
                sides.push_back(keyboard);
            }
        } else {
            for (size_t i = 0; i < shell_controllers.size(); ++i) {
                const ShellController &entry = shell_controllers[i];
                SideSelection selection;
                selection.controllerID = (int)i;
                selection.joystickID = (blunted::GpfJoystickId)entry.stable_id;
                selection.side = entry.side;
                selection.confirmed = true;
                sides.push_back(selection);
            }
        }
    }
    sessionState->SetControllerSetup(sides);
}

void GpfRuntimeNode::step_one_tick() {
    if (!runtime_ready || !match) {
        return;
    }
    const bool network_match = is_net_active();
    // A finished network match still ticks for its paused frame and snapshots
    // (see _process); a local one is done.
    if (game_over_seen && !network_match) {
        return;
    }
    // A paused network match still needs its tick: pause/resume votes, roster
    // changes and snapshots are processed by NetMatchSession inside GameTask.
    if (!network_match && match->GetPause()) {
        return;
    }
    if (!match->GetPause()) {
        sim_time_ms += TICK_MS;
    }
    match->SetPresentationClock(true, sim_time_ms, sim_time_ms);
    // The original menu task owns the queued fixture; pages clear it, so the
    // shell re-applies its own setup before every processed tick.
    apply_controller_setup();
    gameTask->ProcessPhase();
    // The menu task is not ticking during a match, so drain queued in-match
    // plan commits/broadcasts on the game thread here.
    if (sessionState) sessionState->ProcessNetworkPlanEditsNow();
    // F2 debug, matching Match::Process: keep the non-human outfield team
    // parked off the pitch for every processed tick while the toggle is on
    // (never during a penalty shootout, which owns player parking itself).
    if (match->IsShootoutActive()) {
        park_opponents = false;
    } else if (park_opponents && !match->GetPause()) {
        match->DebugParkOpponents(true);
    }
    if (solo_dribble_mode && !match->GetPause()) {
        match->DebugParkAllExceptHuman(true, solo_dribble_player_id);
        const bool allow_arena_sp = solo_arena_mode &&
            (match->GetSetPieceType() == e_SetPiece_Penalty ||
             match->GetSetPieceType() == e_SetPiece_FreeKick ||
             match->GetSetPieceType() == e_SetPiece_Corner);
        const bool duel_mode = solo_arena_mode && solo_arena_opponent_id >= 0;
        // Keep the ball gently inside the pitch so throw-ins/corners never interrupt practice.
        // In solo_arena_mode, allow shots all the way into the +X goal (X = 55.0..57.4) and allow
        // the corner spot (Y = +-36.0) during an active Arena corner set piece.
        // In defender duel mode, allow the ball to cross real touchlines (+-36.0) so the lab detects out-of-bounds.
        blunted::Vector3 bpos = match->GetBall()->Predict(0);
        blunted::Vector3 bmom = match->GetBall()->GetMovement();
        bool bounced = false;
        const float max_x = solo_arena_mode ? (match->IsLabNetEnabled() ? 59.5f : 57.35f) : 50.5f;
        const float min_x = duel_mode ? -55.0f : -50.5f;
        const float max_y = duel_mode ? 40.0f : ((allow_arena_sp && match->GetSetPieceType() == e_SetPiece_Corner) ? 36.2f : 32.5f);
        if (bpos.coords[0] > max_x) { bpos.coords[0] = max_x; bmom.coords[0] = -std::abs(bmom.coords[0]) * (solo_arena_mode ? 0.18f : 0.45f); bounced = true; }
        else if (bpos.coords[0] < min_x) { bpos.coords[0] = min_x; bmom.coords[0] = std::abs(bmom.coords[0]) * 0.45f; bounced = true; }
        if (bpos.coords[1] > max_y) { bpos.coords[1] = max_y; bmom.coords[1] = -std::abs(bmom.coords[1]) * 0.45f; bounced = true; }
        else if (bpos.coords[1] < -max_y) { bpos.coords[1] = -max_y; bmom.coords[1] = std::abs(bmom.coords[1]) * 0.45f; bounced = true; }
        if (bounced) {
            match->GetBall()->SetPosition(bpos);
            match->GetBall()->SetMomentum(bmom);
        }
        // In C++ Keeper Arena (solo_arena_mode && C++ KeeperV2 active), keep goalScored / !inPlay
        // intact after a goal or out-of-bounds until the arena resets the attack — otherwise a ball
        // rebounding back out of the net makes KeeperV2 think play is live again and scoop a dead ball!
        const bool keep_arena_dead_ball = solo_arena_mode && match->IsCppKeeperV2Active() &&
                                          (match->IsGoalScored() || match->IsBallInGoal() || !match->IsInPlay());
        if (!keep_arena_dead_ball && ((!allow_arena_sp && match->IsInSetPiece()) || !match->IsInPlay())) {
            match->StopSetPiece();
            match->SetGoalScored(false);
            match->StartPlay();
        }
    }

    // The original Referee switches to the next phase at the end of a period
    // and only checks for a winner three seconds later, when the kickoff is
    // prepared. That briefly exposes EXTRA TIME to the HUD even when the match
    // is already decided. End such a match immediately, before that phase is
    // ever played.
    const e_MatchPhase phase = match->GetMatchPhase();
    if ((int)phase != last_match_phase) {
        if (!match->IsShootoutActive() && !is_net_client()) {
            const MatchRules &rules = match->GetMatchRules();
            if (!rules.strictRules) {
                const bool decisive = match->GetScore(0) != match->GetScore(1);
                const bool ended_regular = phase == e_MatchPhase_1stExtraTime &&
                                           last_match_phase == (int)e_MatchPhase_2ndHalf;
                const bool ended_extra = phase == e_MatchPhase_2ndExtraTime &&
                                         last_match_phase == (int)e_MatchPhase_1stExtraTime;
                // A thin client never decides the match: the host's snapshot carries the
                // final state.
                if (decisive && (ended_regular || ended_extra)) {
                    ended_in_regular_time = ended_regular;
                    game_over_seen = true;
                    match->Pause(true);
                    match->GameOver();
                }
            } else {
                if (phase == e_MatchPhase_1stExtraTime &&
                    last_match_phase == (int)e_MatchPhase_2ndHalf) {
                    match->RecordScoreAt90();
                    if (rules.allowDraw || !match->IsTieLevel(false)) {
                        match->SetEndedInRegularTime(true);
                        ended_in_regular_time = true;
                        game_over_seen = true;
                        match->Pause(true);
                        match->GameOver();
                    } else if (rules.tiebreakMethod == 2) {
                        match->SetMatchPhase(e_MatchPhase_Penalties);
                        match->SetShootoutOrderPending(true);
                        match->Pause(true);
                    }
                } else if (phase == e_MatchPhase_Penalties &&
                           last_match_phase == (int)e_MatchPhase_2ndExtraTime) {
                    if (!match->IsTieLevel(true)) {
                        game_over_seen = true;
                        match->Pause(true);
                        match->GameOver();
                    } else {
                        match->SetShootoutOrderPending(true);
                        match->Pause(true);
                    }
                }
            }
        }
        last_match_phase = (int)match->GetMatchPhase();
    }
}

void GpfRuntimeNode::put_frame(unsigned long put_time_ms) {
    if (!runtime_ready || !match) {
        return;
    }
    match->SetPresentationClock(true, sim_time_ms, put_time_ms);
    gameTask->PutPhase();
}

void GpfRuntimeNode::step_fixed(int ticks) {
    if (!runtime_ready || !match) {
        return;
    }
    for (int i = 0; i < ticks; ++i) {
        step_one_tick();
        put_frame(sim_time_ms);
    }
}

int GpfRuntimeNode::get_tick() const {
    return (int)(sim_time_ms / TICK_MS);
}

int GpfRuntimeNode::debug_get_scene_object_count() const {
    std::shared_ptr<blunted::Scene3D> scene = GetScene3D();
    if (!scene) {
        return -1;
    }
    std::list<blunted::IntrusivePtr<blunted::Object> > objects;
    scene->GetObjects(objects);
    return (int)objects.size();
}

String GpfRuntimeNode::debug_human_device() const {
    if (!runtime_ready || !match) {
        return String();
    }
    for (int team_id = 0; team_id < 2; ++team_id) {
        Team *team = match->GetTeam(team_id);
        std::vector<Player *> players;
        match->GetActiveTeamPlayers(team_id, players);
        for (size_t i = 0; i < players.size(); ++i) {
            if (!team->IsHumanControlled(players[i]->GetID())) {
                continue;
            }
            HumanGamer *gamer = team->GetHumanGamerControllingPlayer(players[i]);
            if (!gamer || !gamer->GetHIDevice()) {
                return String();
            }
            const IHIDevice *device = gamer->GetHIDevice();
            // 0 = e_HIDDeviceType_Keyboard in the original enum order.
            return String((int)device->GetDeviceType() == 0 ? "keyboard" : "gamepad");
        }
    }
    return String();
}

Array GpfRuntimeNode::debug_human_state() const {
    Array result;
    if (!runtime_ready || !match) {
        return result;
    }
    for (int team_id = 0; team_id < 2; ++team_id) {
        Team *team = match->GetTeam(team_id);
        Dictionary item;
        item["team"] = team_id;
        item["gamers"] = (int)team->GetHumanGamerCount();
        int controlled = 0;
        std::vector<Player *> players;
        match->GetActiveTeamPlayers(team_id, players);
        for (size_t i = 0; i < players.size(); ++i) {
            if (team->IsHumanControlled(players[i]->GetID())) {
                ++controlled;
            }
        }
        item["controlled"] = controlled;
        result.append(item);
    }
    return result;
}

bool GpfRuntimeNode::is_local_human_player(Player *player) const {
    if (!match || !player) {
        return false;
    }
    if (match->IsRemotePresentation()) {
        return player->GetRemoteOwnerId() >= 0 &&
               player->GetRemoteOwnerId() == match->GetLocalPeerId();
    }
    Team *team = player->GetTeam();
    if (!team) {
        return false;
    }
    // Local peer id is 0. Local 2P has both gamers owned by 0, so both teams'
    // selected players show; a LAN host only shows its own 0-owned selected
    // player and hides the client's NetHIDDevice-owned one. `player_owner_id`
    // carries the 0 fallback for a local HumanGamer (GetControllingPeerId is -1).
    const int owner = player_owner_id(player, team->GetID());
    const int localPeer = match->GetLocalPeerId();
    const int localId = localPeer >= 0 ? localPeer : 0;
    return owner >= 0 && owner == localId;
}

int GpfRuntimeNode::player_owner_id(Player *player, int team_id) const {
    if (!match || !player) {
        return -1;
    }
    if (match->IsRemotePresentation()) {
        return player->GetRemoteOwnerId();
    }
    Team *team = match->GetTeam(team_id);
    return team ? team->GetControllingPeerId(player->GetID()) : -1;
}

int GpfRuntimeNode::get_human_player_id() const {
    if (!runtime_ready || !match) {
        return -1;
    }
    // The human can play either side: scan both rosters. A thin client has no
    // local HumanGamer, so ownership comes from the host snapshot instead.
    for (int team_id = 0; team_id < 2; ++team_id) {
        std::vector<Player *> players;
        match->GetActiveTeamPlayers(team_id, players);
        for (size_t i = 0; i < players.size(); ++i) {
            if (is_local_human_player(players[i])) {
                return players[i]->GetID();
            }
        }
    }
    // -1, not the first player: when nobody is selected (goal celebration,
    // opponent set piece) the caller must keep the last real selection.
    return -1;
}

Array GpfRuntimeNode::get_human_player_ids() const {
    Array result;
    if (!runtime_ready || !match) {
        return result;
    }
    // Local 2P: every team may have one human-controlled player at a time.
    // Thin client: every player the host marks as owned by this peer.
    for (int team_id = 0; team_id < 2; ++team_id) {
        std::vector<Player *> players;
        match->GetActiveTeamPlayers(team_id, players);
        for (size_t i = 0; i < players.size(); ++i) {
            if (is_local_human_player(players[i])) {
                result.append(players[i]->GetID());
            }
        }
    }
    return result;
}

int GpfRuntimeNode::get_human_team_id() const {
    if (!runtime_ready || !match) {
        return -1;
    }
    // Derive from the same local-human list the HUD/actors use; the raw
    // GetControllingPeerId is -1 for a local HumanGamer on the host.
    const Array human_ids = get_human_player_ids();
    if (human_ids.is_empty()) {
        return -1;
    }
    const int human_id = (int)human_ids[0];
    for (int team_id = 0; team_id < 2; ++team_id) {
        std::vector<Player *> players;
        match->GetActiveTeamPlayers(team_id, players);
        for (size_t i = 0; i < players.size(); ++i) {
            if (players[i]->GetID() == human_id) {
                return team_id;
            }
        }
    }
    return -1;
}

bool GpfRuntimeNode::is_set_piece_taker_menu_available() const {
    if (!runtime_ready || !match) {
        return false;
    }
    SetPiecePresentation *presentation = match->GetSetPiecePresentation();
    if (!presentation || !presentation->IsLocalTaker()) {
        return false;
    }
    // Kickoff and throw-in takers are fixed by the referee; the page only
    // applies to footed dead-ball pieces.
    const e_SetPiece type = presentation->GetType();
    if (type != e_SetPiece_GoalKick && type != e_SetPiece_FreeKick &&
        type != e_SetPiece_Corner && type != e_SetPiece_Penalty) {
        return false;
    }
    return !match->IsSetPieceTakerMenuInputBlocked();
}

bool GpfRuntimeNode::is_set_piece_taker_menu_open() const {
    return runtime_ready && match && match->IsSetPieceTakerMenuOpen();
}

bool GpfRuntimeNode::open_set_piece_taker_menu() {
    if (!is_set_piece_taker_menu_available()) {
        return false;
    }
    match->SetSetPieceTakerMenuOpen(true);
    return true;
}

void GpfRuntimeNode::close_set_piece_taker_menu() {
    if (match) {
        match->SetSetPieceTakerMenuOpen(false);
    }
}

void GpfRuntimeNode::request_set_piece_taker(int player_id) {
    if (!runtime_ready || !match) {
        return;
    }
    SetPiecePresentation *presentation = match->GetSetPiecePresentation();
    Player *taker = presentation ? presentation->GetTaker() : nullptr;
    if (!taker) {
        taker = match->GetRefereeBuffer().taker;
    }
    if (!taker) {
        return;
    }
    std::vector<Player *> players;
    taker->GetTeam()->GetActivePlayers(players);
    for (size_t i = 0; i < players.size(); ++i) {
        if (players[i]->GetID() == player_id) {
            match->RequestSetPieceTaker(players[i]);
            return;
        }
    }
}

Array GpfRuntimeNode::get_set_piece_taker_candidates() const {
    Array result;
    if (!runtime_ready || !match) {
        return result;
    }
    SetPiecePresentation *presentation = match->GetSetPiecePresentation();
    Player *taker = presentation ? presentation->GetTaker() : nullptr;
    if (!taker) {
        taker = match->GetRefereeBuffer().taker;
    }
    if (!taker) {
        return result;
    }
    std::vector<Player *> players;
    taker->GetTeam()->GetActivePlayers(players);
    for (size_t i = 0; i < players.size(); ++i) {
        Player *player = players[i];
        if (!player || !player->IsActive()) {
            continue;
        }
        Dictionary entry;
        entry["id"] = player->GetID();
        entry["team"] = player->GetTeamID();
        entry["name"] = String::utf8(player->GetPlayerData()->GetLastName().c_str());
        entry["role"] = player == taker->GetTeam()->GetGoalie() ? "goalkeeper" : "player";
        entry["current"] = player == taker;
        result.append(entry);
    }
    return result;
}

void GpfRuntimeNode::select_player(int player_id) {
    if (!runtime_ready || !match) {
        return;
    }
    for (int team_id = 0; team_id < 2; ++team_id) {
        Team *team = match->GetTeam(team_id);
        if (team->GetHumanGamerCount() == 0) {
            continue;
        }
        std::vector<Player *> players;
        match->GetActiveTeamPlayers(team_id, players);
        for (size_t i = 0; i < players.size(); ++i) {
            if (players[i]->GetID() == player_id) {
                // Force the switch on the human's team: Team::SelectPlayer moves
                // the gamer's selection (the old implementation only re-selected
                // a player that was already controlled).
                team->SelectPlayer(players[i]);
                return;
            }
        }
    }
}

Array GpfRuntimeNode::get_player_ids() const {
    Array result;
    if (!runtime_ready || !match) {
        return result;
    }
    for (int team_id = 0; team_id < 2; ++team_id) {
        std::vector<Player *> players;
        match->GetActiveTeamPlayers(team_id, players);
        for (size_t i = 0; i < players.size(); ++i) {
            Dictionary entry;
            entry["id"] = players[i]->GetID();
            entry["team"] = team_id;
            entry["role"] = players[i] == match->GetTeam(team_id)->GetGoalie()
                ? "goalkeeper" : "player";
            entry["name"] = String::utf8(players[i]->GetPlayerData()->GetLastName().c_str());
            // Host: the HumanGamer owner. Client: the ownerId relayed by the
            // host snapshot. -1 = AI.
            entry["owner_id"] = player_owner_id(players[i], team_id);
            result.append(entry);
        }
    }
    std::vector<PlayerBase *> officials;
    match->GetOfficialPlayers(officials);
    for (size_t i = 0; i < officials.size(); ++i) {
        Dictionary entry;
        entry["id"] = officials[i]->GetID();
        entry["team"] = -1;
        entry["role"] = "official";
        result.append(entry);
    }
    return result;
}

Array GpfRuntimeNode::debug_get_formation(int team_id) const {
    Array result;
    if (!runtime_ready || !match || team_id < 0 || team_id > 1) {
        return result;
    }
    Team *team = match->GetTeam(team_id);
    if (!team || !team->GetTeamData()) {
        return result;
    }
    TeamData *team_data = team->GetTeamData();
    int count = team_data->GetPlayerNum();
    if (count > playerNum) count = playerNum;
    for (int slot = 0; slot < count; ++slot) {
        const FormationEntry entry = team_data->GetFormationEntry(slot);
        Dictionary item;
        item["slot"] = slot;
        item["role"] = String(GetRoleName(entry.role).c_str());
        item["database_position"] = to_godot(entry.databasePosition);
        item["position"] = to_godot(entry.position);
        result.append(item);
    }
    return result;
}

Dictionary GpfRuntimeNode::debug_get_plan(int team_id) const {
    Dictionary result;
    if (!sessionState || team_id < 0 || team_id > 1) {
        return result;
    }
    MatchData *data = sessionState->GetMatchData();
    if (!data) {
        return result;
    }
    TeamData *team_data = data->GetTeamData(team_id);
    if (!team_data) {
        return result;
    }
    PackedInt32Array order;
    for (int i = 0; i < team_data->GetPlayerNum(); ++i) {
        PlayerData *player = team_data->GetPlayerData(i);
        if (player) order.append(player->GetDatabaseID());
    }
    Array formation;
    int count = team_data->GetPlayerNum();
    if (count > 11) count = 11;
    for (int slot = 0; slot < count; ++slot) {
        const FormationEntry entry = team_data->GetFormationEntry(slot);
        const Vector2 position(entry.databasePosition.coords[0], entry.databasePosition.coords[1]);
        Dictionary item;
        item["slot"] = slot;
        item["role"] = String(GetRoleName(entry.role).c_str());
        item["database_position"] = position;
        item["position"] = position;
        formation.append(item);
    }
    PackedInt32Array roles;
    for (int role = 0; role < e_TeamRole_SIZE; ++role) {
        roles.append(data->GetRolePlayer(team_id, (e_TeamRole)role));
    }
    result["order"] = order;
    result["formation"] = formation;
    result["roles"] = roles;
    return result;
}

Dictionary GpfRuntimeNode::build_player(int player_id) const {
    Dictionary result;
    if (!runtime_ready || !match) {
        return result;
    }
    PlayerBase *actor = nullptr;
    int team_id = -1;
    String role = "player";
    for (int t = 0; t < 2 && !actor; ++t) {
        std::vector<Player *> players;
        match->GetActiveTeamPlayers(t, players);
        for (size_t i = 0; i < players.size(); ++i) {
            if (players[i]->GetID() == player_id) {
                actor = players[i];
                team_id = t;
                break;
            }
        }
    }
    if (!actor) {
        std::vector<PlayerBase *> officials;
        match->GetOfficialPlayers(officials);
        for (size_t i = 0; i < officials.size(); ++i) {
            if (officials[i]->GetID() == player_id) {
                actor = officials[i];
                role = "official";
                break;
            }
        }
    }
    if (!actor) {
        return result;
    }
    if (team_id >= 0 && actor == match->GetTeam(team_id)->GetGoalie()) {
        role = "goalkeeper";
    }

    result["id"] = actor->GetID();
    result["team"] = team_id;
    result["role"] = role;
    result["owner_id"] = team_id >= 0
        ? player_owner_id(static_cast<Player *>(actor), team_id) : -1;
    result["pos"] = to_godot(actor->GetGeomPosition());
    const Anim *cur_anim = actor->GetCurrentAnim();
    result["anim"] = (cur_anim && cur_anim->anim)
        ? String(cur_anim->anim->GetName().c_str()) : String("");
    result["frame"] = actor->GetFrameNum();
    result["function"] = (int)actor->GetCurrentFunctionType();

    if (role == "goalkeeper" && cur_anim && cur_anim->anim) {
        const int cur_frame = actor->GetFrameNum();
        const int touch_frame = cur_anim->touchFrame;
        result["gk_touch_frame"] = touch_frame;
        result["gk_frame_count"] = cur_anim->anim->GetEffectiveFrameCount();
        result["gk_retain_out"] = String(cur_anim->anim->GetVariable("outgoing_retain_state").c_str());
        result["gk_retain_in"] = String(cur_anim->anim->GetVariable("incoming_retain_state").c_str());
        result["gk_drop_frame"] = atoi(cur_anim->anim->GetVariable("drop_frame").c_str());
        result["gk_has_ball"] = (match->GetBallRetainer() == actor);
        blunted::IntrusivePtr<blunted::Geometry> gk_ball_geom = match->GetBall()->GetBallGeom();
        const blunted::Vector3 gk_ball_pos = match->IsRemotePresentation()
            ? match->GetBall()->GetStatePosition()
            : (gk_ball_geom ? gk_ball_geom->GetDerivedPosition() : match->GetBall()->Predict(0));
        result["gk_ball_pos"] = to_godot(gk_ball_pos);
        result["gk_ball_vel"] = to_godot(match->GetBall()->GetMovement());
        blunted::Vector3 anim_touch_pos(0.0f, 0.0f, 0.0f);
        if (touch_frame >= 0) {
            anim_touch_pos = cur_anim->touchPos + cur_anim->positionOffset;
        }
        blunted::Vector3 live_touch_pos = anim_touch_pos;
        if (actor->GetCurrentFunctionType() == e_FunctionType_Deflect &&
            touch_frame >= 0 && cur_frame <= touch_frame) {
            const int dt_ms = std::min((touch_frame - cur_frame) * 10, 2000);
            live_touch_pos = match->GetBall()->Predict(dt_ms);
        }
        const Match::PenaltyDiveDebugConfig &pen_cfg = match->GetPenaltyDiveDebug();
        const PenaltyDefense &pd = match->GetPenaltyDefense(team_id >= 0 ? team_id : 0);
        const bool penalty_flight = pd.ballCrossValid &&
                                    (pd.divePending || (match->IsShootoutActive() && match->GetShootoutPhase() >= 3 && match->GetShootoutPhase() <= 4));
        if (penalty_flight && (pen_cfg.penaltyRealIk || pen_cfg.footSaveIk)) {
            const int cross_frame = cur_frame + (int)std::round(((double)pd.ballCrossTime_ms - (double)match->GetActualTime_ms()) / 10.0);
            result["gk_penalty_real_ik"] = pen_cfg.penaltyRealIk;
            result["gk_foot_save_ik"] = pen_cfg.footSaveIk;
            result["gk_penalty_cross_pos"] = to_godot(pd.ballCrossPos);
            result["gk_penalty_cross_frame"] = cross_frame;
            if (pen_cfg.penaltyRealIk) {
                live_touch_pos = pd.ballCrossPos;
                // Clear synthetic anim_touch_pos so GpfKeeperIk gates off live FK palm distance instead of diveClipTarget+positionOffset.
                anim_touch_pos = blunted::Vector3(0.0f, 0.0f, 0.0f);
            }
        }
        result["gk_touch_pos"] = to_godot(live_touch_pos);
        result["gk_anim_touch_pos"] = to_godot(anim_touch_pos);

        // C++ Keeper v2 live IK & FSM telemetry (host simulation OR thin-client v30 SnapshotKeeperIk)
        const keeper_v2::KeeperIkTelemetry *active_tel = nullptr;
        if (match->IsRemotePresentation()) {
            const keeper_v2::KeeperIkTelemetry *rtel = (team_id >= 0 && team_id <= 1)
                ? match->GetRemoteKeeperIk(team_id) : nullptr;
            if (rtel && rtel->active && rtel->playerId == actor->GetID()) {
                active_tel = rtel;
            }
        } else {
            const keeper_v2::KeeperV2Controller *kv2 = (team_id >= 0 && team_id <= 1)
                ? match->GetKeeperV2Controller(team_id) : nullptr;
            if (kv2 && kv2->IsControlling(static_cast<const Player *>(actor)) && kv2->GetIkTelemetry().active) {
                active_tel = &kv2->GetIkTelemetry();
            }
        }
        if (active_tel) {
            result["gk_v2_active"] = true;
            result["gk_state"] = (int)active_tel->gkState;
            result["gk_archetype"] = (int)active_tel->archetype;
            result["gk_t_to_impact"] = (double)active_tel->tToImpact;
            result["gk_intercept_pos"] = to_godot(active_tel->interceptPosWorld);
            result["gk_commit_target"] = to_godot(active_tel->commitTargetWorld);
            result["gk_want_catch"] = active_tel->wantCatch;
            result["gk_force_two_hands"] = active_tel->forceTwoHands;
            result["gk_is_penalty"] = active_tel->isPenalty;
            result["gk_wrong_penalty_guess"] = active_tel->wrongPenaltyGuess;
            result["gk_has_ball"] = active_tel->ballHeld;
            result["gk_body_pitch"] = (double)active_tel->bodyPitchRad;
            result["gk_cpp_ik_baked"] = active_tel->cppIkBaked;
            result["gk_ik_arm_weight"] = (double)active_tel->ikArmWeight;
            result["gk_ik_left_weight"] = (double)active_tel->ikLeftWeight;
            result["gk_ik_right_weight"] = (double)active_tel->ikRightWeight;
            result["gk_ik_target_pos"] = to_godot(active_tel->ikTargetWorld);
        } else {
            result["gk_v2_active"] = false;
            result["gk_cpp_ik_baked"] = false;
            result["gk_body_pitch"] = 0.0;
        }
    }

    Array bones;
    const auto &node_map = actor->GetNodeMap();
    for (auto it = node_map.begin(); it != node_map.end(); ++it) {
        Dictionary bone;
        bone["name"] = String(it->first.c_str());
        bone["pos"] = to_godot(it->second->GetPosition());
        bone["rot"] = to_godot(it->second->GetRotation());
        bones.append(bone);
    }
    result["bones"] = bones;
    return result;
}

Dictionary GpfRuntimeNode::get_snapshot() const {
    Dictionary result;
    if (!runtime_ready || !match) {
        return result;
    }

    result["tick"] = get_tick();
    result["keeper_v2_step_us"] = match->GetLastKeeperV2StepUs();
    result["match_process_us"] = match->GetLastMatchProcessUs();
    result["cpp_keeper_v2_active"] = match->IsCppKeeperV2Active();
    result["net_active"] = is_net_active();
    result["net_is_host"] = net_server != nullptr;
    result["net_is_client"] = net_client != nullptr;
    result["net_phase_state"] = is_net_active() && gameTask
        ? (int)gameTask->GetNetSession()->GetState() : (int)e_NetMatchPhaseState_Playing;
    result["net_local_id"] = net_server ? 0 : (net_client ? (int)net_client->GetPlayerId() : -1);
    int net_connection = (int)e_NetConnectionState_Disconnected;
    if (net_server) {
        net_connection = net_server->IsRunning() ? (int)e_NetConnectionState_Connected
                                                 : (int)e_NetConnectionState_Disconnected;
    } else if (net_client) {
        net_connection = (int)net_client->GetState();
    }
    result["net_connection"] = net_connection;
    result["match_time_ms"] = (int)match->GetMatchTime_ms();
    result["in_play"] = match->IsInPlay();
    result["in_set_piece"] = match->IsInSetPiece();
    const bool ended_reg = ended_in_regular_time || match->HasEndedInRegularTime();
    result["match_phase"] = ended_reg
        ? (int)e_MatchPhase_2ndHalf
        : (int)match->GetMatchPhase();
    result["ended_in_regular_time"] = ended_reg;
    const MatchRules &rules = match->GetMatchRules();
    result["strict_rules"] = rules.strictRules;
    result["is_second_leg"] = rules.isSecondLeg;
    result["leg1_home"] = rules.leg1Home;
    result["leg1_away"] = rules.leg1Away;
    result["team0_side"] = (int)match->GetTeam(0)->GetSide();
    result["team1_side"] = (int)match->GetTeam(1)->GetSide();
    SetPiecePresentation *presentation = match->GetSetPiecePresentation();
    Player *taker = presentation ? presentation->GetTaker() : nullptr;
    result["set_piece_taker"] = taker ? taker->GetID() : -1;
    result["set_piece_type"] = (int)match->GetSetPieceType();
    // Prefer the local taker's HUD state (aim/role); otherwise the locally
    // selected human describes the defender/keeper side.
    Player *hud_player = nullptr;
    if (presentation && presentation->IsLocalTaker()) {
        hud_player = presentation->GetTaker();
    }
    if (!hud_player) {
        const int selected_id = get_human_player_id();
        if (selected_id >= 0) hud_player = match->GetPlayer(selected_id);
    }
    SetPieceHudState set_piece_hud;
    if (presentation && hud_player) {
        set_piece_hud = presentation->GetHudState(hud_player);
    }
    result["set_piece_hud_player"] = hud_player ? hud_player->GetID() : -1;
    result["set_piece_human_taker"] = presentation && presentation->IsLocalTaker();
    result["presentation_type"] = presentation ? (int)presentation->GetType() : 0;
    result["set_piece_role"] = (int)set_piece_hud.role;
    result["set_piece_aim_point"] = to_godot(set_piece_hud.aimPoint);
    result["set_piece_charge"] = set_piece_hud.chargeRatio;
    result["set_piece_low_shot"] = presentation ? presentation->IsSetPieceLowShot() : false;
    result["set_piece_curl"] = presentation ? (double)presentation->GetSetPieceCurl() : 0.0;
    result["set_piece_local_taker"] = presentation && presentation->IsLocalTaker() &&
        presentation->GetType() != e_SetPiece_KickOff;
    result["set_piece_taker_menu_available"] = is_set_piece_taker_menu_available();
    result["set_piece_taker_menu_open"] = match->IsSetPieceTakerMenuOpen();
    // Open-play action charge of the local human: the HUD paints a bar under the
    // charging player's feet. Set pieces carry their own charge above.
    float charge_ratio = 0.0f;
    int charge_player_id = -1;
    if (match->IsRemotePresentation()) {
        // The thin client never ticks HumanController; use the host's relayed
        // charge for this peer's own team.
        int local_team = -1;
        if (net_client) {
            const NetLobbyState lobby = net_client->GetLobbyState();
            const uint32_t local_id = net_client->GetPlayerId();
            for (unsigned int i = 0; i < lobby.players.size(); ++i) {
                if (lobby.players.at(i).id != local_id) continue;
                if (lobby.players.at(i).side == e_NetSide_Home) local_team = 0;
                else if (lobby.players.at(i).side == e_NetSide_Away) local_team = 1;
                break;
            }
        }
        Team *team = local_team >= 0 ? match->GetTeam(local_team) : nullptr;
        const int slot = match->GetRemoteChargeSlot(local_team);
        const float ratio = match->GetRemoteChargeRatio(local_team);
        if (team && slot >= 0 && slot < (int)team->GetAllPlayers().size()) {
            Player *player = team->GetAllPlayers().at(slot);
            if (player && ratio > 0.0f) {
                charge_ratio = ratio;
                charge_player_id = player->GetID();
            }
        }
    } else {
        for (int team_id = 0; team_id < 2; ++team_id) {
            Team *team = match->GetTeam(team_id);
            if (!team) {
                continue;
            }
            std::vector<Player *> team_players;
            match->GetActiveTeamPlayers(team_id, team_players);
            for (size_t i = 0; i < team_players.size(); ++i) {
                Player *player = team_players[i];
                if (!is_local_human_player(player)) {
                    continue;
                }
                HumanGamer *gamer = team->GetHumanGamerControllingPlayer(player);
                HumanController *controller = gamer ? gamer->GetHumanController() : nullptr;
                if (!controller) {
                    continue;
                }
                const float ratio = controller->GetChargeRatio();
                if (ratio > charge_ratio) {
                    charge_ratio = ratio;
                    charge_player_id = player->GetID();
                }
            }
            if (match->IsCppKeeperV2Active()) {
                const keeper_v2::KeeperV2Controller *kv2 = match->GetKeeperV2Controller(team_id);
                Player *gk = (kv2 && kv2->IsControllingActiveGk()) ? kv2->GetBoundKeeper() : nullptr;
                if (gk && is_local_human_player(gk)) {
                    const float ratio = kv2->GetDistributionChargeRatio();
                    if (ratio > charge_ratio) {
                        charge_ratio = ratio;
                        charge_player_id = gk->GetID();
                    }
                }
            }
        }
    }
    result["charge_ratio"] = charge_ratio;
    result["charge_player_id"] = charge_player_id;
    // Red cards per side for the scoreboard / kickoff banner. `cards` counts a
    // yellow as 1 and a red as +3 (Player::GiveRedCard).
    int red_cards[2] = {0, 0};
    Array red_ids[2];
    if (match->IsRemotePresentation()) {
        // A thin client has no local card state; use the host's relayed list.
        const std::vector<std::pair<int, int>> &remote = match->GetRemoteRedCards();
        for (size_t i = 0; i < remote.size(); ++i) {
            const int team = remote[i].first;
            if (team < 0 || team > 1) {
                continue;
            }
            ++red_cards[team];
            red_ids[team].append(remote[i].second);
        }
    } else {
        for (int team_id = 0; team_id < 2; ++team_id) {
            Team *team = match->GetTeam(team_id);
            if (!team) {
                continue;
            }
            const std::vector<Player *> &all = team->GetAllPlayers();
            for (size_t i = 0; i < all.size(); ++i) {
                if (all[i] && all[i]->GetCards() >= 2) {
                    ++red_cards[team_id];
                    red_ids[team_id].append(all[i]->GetPlayerData()->GetDatabaseID());
                }
            }
        }
    }
    result["red_cards0"] = red_cards[0];
    result["red_cards1"] = red_cards[1];
    result["red_card_ids0"] = red_ids[0];
    result["red_card_ids1"] = red_ids[1];
    const RefereeBuffer &referee_buffer = match->GetRefereeBuffer();
    // The client never runs the referee; use the host's relayed prepare state
    // (the local buffer keeps its constructor values on a remote presentation).
    const bool remote_referee = match->IsRemotePresentation();
    const bool remote_referee_ready = remote_referee && match->HasRemoteRefereeState();
    result["referee_active"] = remote_referee
        ? (remote_referee_ready && match->GetRemoteRefereeActive()) : referee_buffer.active;
    result["referee_set_piece"] = remote_referee
        ? (remote_referee_ready ? match->GetRemoteRefereeSetPiece() : 0)
        : (int)referee_buffer.desiredSetPiece;
    result["referee_team"] = remote_referee
        ? (remote_referee_ready ? match->GetRemoteRefereeTeam() : -1)
        : (int)referee_buffer.teamID;
    result["referee_end_phase"] = referee_buffer.endPhase;
    result["referee_stop_time"] = (int)referee_buffer.stopTime;
    result["referee_prepare_time"] = remote_referee
        ? (remote_referee_ready ? (int)match->GetRemoteRefereePrepareTime_ms() : 0)
        : (int)referee_buffer.prepareTime;
    result["referee_start_time"] = (int)referee_buffer.startTime;
    result["referee_taker"] = referee_buffer.taker ? referee_buffer.taker->GetID() : -1;
    // Referee card presentation. The original Officials::Put() places the
    // yellow/red card geometry at the referee's elbow every render frame: on
    // the host from GetCurrentCardState(), on a thin client from the relayed
    // snapshot (SetRemoteCardState). Export the two geometry props as they are
    // (visibility + transform) instead of inventing a type: Godot then renders
    // exactly what the original scene contains, on both peers, with no text
    // parsing and no host-only branch. A hidden card sits at (0, 0, -10).
    Dictionary referee_cards;
    Officials *officials = match->GetOfficials();
    blunted::IntrusivePtr<blunted::Geometry> card_geoms[2] = {
        officials ? officials->GetYellowCardGeom() : nullptr,
        officials ? officials->GetRedCardGeom() : nullptr,
    };
    // The showcard clip starts and ends with the arm down (frames 0-19 and
    // 140-149), where the original card sits at the referee's hip. Keep the
    // original transform but tell the presentation to show it only while the
    // arm is actually raised, so the card does not look "held down".
    float referee_shoulder_z = -1000.0f;
    PlayerOfficial *referee = officials ? officials->GetReferee() : nullptr;
    if (referee) {
        const NodeMap &referee_nodes = referee->GetNodeMap();
        for (const char *shoulder_name : {"left_shoulder", "right_shoulder"}) {
            auto shoulder = referee_nodes.find(shoulder_name);
            if (shoulder != referee_nodes.end()) {
                referee_shoulder_z = std::max(referee_shoulder_z,
                    shoulder->second->GetDerivedPosition().coords[2]);
            }
        }
    }
    const char *card_keys[2] = {"yellow", "red"};
    constexpr float kHiddenCardZ = -10.0f; // Officials::Put() parks unused cards here
    for (int i = 0; i < 2; ++i) {
        const bool visible = card_geoms[i] &&
            card_geoms[i]->GetPosition().coords[2] > kHiddenCardZ + 1.0f;
        const bool raised = visible && referee_shoulder_z > -1000.0f &&
            card_geoms[i]->GetPosition().coords[2] > referee_shoulder_z + 0.1f;
        Dictionary card;
        card["visible"] = visible;
        card["raised"] = raised;
        card["pos"] = visible ? to_godot(card_geoms[i]->GetPosition())
                              : to_godot(blunted::Vector3(0.0f));
        card["rot"] = visible ? to_godot(card_geoms[i]->GetRotation())
                              : to_godot(blunted::Quaternion());
        referee_cards[card_keys[i]] = card;
    }
    result["referee_cards"] = referee_cards;
    result["score0"] = match->GetScore(0);
    result["score1"] = match->GetScore(1);
    result["team0_name"] = String::utf8(match->GetTeam(0)->GetTeamData()->GetName().c_str());
    result["team1_name"] = String::utf8(match->GetTeam(1)->GetTeamData()->GetName().c_str());
    MatchData *match_data = match->GetMatchData();
    result["possession0_ms"] = (int)match_data->GetPossessionTime_ms(0);
    result["possession1_ms"] = (int)match_data->GetPossessionTime_ms(1);
    result["shots0"] = match_data->GetShots(0);
    result["shots1"] = match_data->GetShots(1);
    result["substitutions0"] = match->GetTeam(0)->GetSubstitutionCount();
    result["substitutions1"] = match->GetTeam(1)->GetSubstitutionCount();
    result["substitutions_max"] = maxSubstitutions;
    result["substitution_notice_counter"] = (int)match->GetSubstitutionNoticeCounter();
    Array substitution_notices;
    Array substitution_notice_teams;
    const std::vector<SubstitutionNotice> &notices = match->GetSubstitutionNotices();
    for (size_t i = 0; i < notices.size(); ++i) {
        Team *notice_team = match->GetTeam(notices[i].teamID);
        Player *notice_out = notice_team ? notice_team->GetPlayer(notices[i].outPlayerID) : nullptr;
        Player *notice_in = notice_team ? notice_team->GetPlayer(notices[i].inPlayerID) : nullptr;
        const std::string out_name = notice_out ? notice_out->GetPlayerData()->GetLastName() : std::string("?");
        const std::string in_name = notice_in ? notice_in->GetPlayerData()->GetLastName() : std::string("?");
        substitution_notices.append(String::utf8((out_name + " off, " + in_name + " on").c_str()));
        substitution_notice_teams.append(notices[i].teamID);
    }
    result["substitution_notices"] = substitution_notices;
    result["substitution_notice_teams"] = substitution_notice_teams;
    // On-screen match message (goal scorer, referee call). The host creates it
    // in Match::Process; a thin client re-creates it in ApplyRemoteSnapshot from
    // the relayed snapshot, so these getters are valid on both peers. Time is
    // the display duration, not a timestamp: the HUD adds it to actual_time_ms.
    result["spam_message"] = String::utf8(match->GetSpamMessage().c_str());
    result["spam_message_time_ms"] = match->GetSpamMessageTime_ms();
    result["spam_message_counter"] = (int)match->GetSpamMessageCounter();
    result["actual_time_ms"] = (int)match->GetActualTime_ms();
    result["match_duration_factor"] = match->GetMatchDurationFactor();
    result["paused"] = match->GetPause();
    result["replay_moment"] = replay_moment_pending;
    result["phase_break_pending"] = phase_break_pending;
    result["phase_break"] = match->IsPhaseBreak();
    result["phase_break_next_phase"] = phase_break_next_phase;
    result["debug_park_opponents"] = park_opponents;
    // A thin client never runs the referee that ends the match, so its own latch
    // stays cold; the relayed Match state is what tells every peer it is over.
    result["game_over"] = game_over_seen || match->IsGameOver();

    result["goal_scored"] = match->IsGoalScored();
    result["ball_in_goal"] = match->IsBallInGoal();
    result["last_goal_team"] = match->GetLastGoalTeamID();
    // Database id (not Player::GetID(), which is a process-wide actor id): the
    // Godot HUD keys its package names by database id.
    result["last_goal_scorer"] = match->GetLastGoalScorer()
        ? match->GetLastGoalScorer()->GetPlayerData()->GetDatabaseID() : -1;
    result["last_touch_team"] = match->GetLastTouchTeamID();
    result["ball_retainer"] = match->GetBallRetainer() ? match->GetBallRetainer()->GetID() : -1;
    result["restart_pos"] = to_godot(referee_buffer.restartPos);

    // Penalty shootout state (the series HUD). Always present so GDScript needs no guards.
    result["shootout_active"] = match->IsShootoutActive();
    result["shootout_phase"] = match->GetShootoutPhase();
    result["shootout_score0"] = match->GetShootoutScore(0);
    result["shootout_score1"] = match->GetShootoutScore(1);
    Array shootout_kicks0;
    Array shootout_kicks1;
    // Only the taken kicks: the HUD sizes its five-per-row display from the
    // array length (a fixed 16 showed 16 circles, ticket 10).
    for (int i = 0; i < match->GetShootoutKickCount(0); ++i) {
        shootout_kicks0.append(match->GetShootoutKickResult(0, i));
    }
    for (int i = 0; i < match->GetShootoutKickCount(1); ++i) {
        shootout_kicks1.append(match->GetShootoutKickResult(1, i));
    }
    result["shootout_kicks0"] = shootout_kicks0;
    result["shootout_kicks1"] = shootout_kicks1;
    result["shootout_outcome"] = match->GetShootoutLastOutcome();
    result["shootout_outcome_counter"] = (int)match->GetShootoutOutcomeCounter();
    result["shootout_outcome_kicker"] = match->GetShootoutLastOutcomeKickerID();
    result["shootout_decisive"] = match->IsShootoutDecisive();
    result["shootout_winner"] = match->GetShootoutWinner();
    result["shootout_celebrating"] = match->IsShootoutCelebrating();
    result["shootout_taker_team"] = match->GetShootoutTakerTeam();
    result["shootout_goal_x"] = match->GetShootoutGoalX();
    result["shootout_order_pending"] = match->IsShootoutOrderPending();

    blunted::IntrusivePtr<blunted::Geometry> ball_geom = match->GetBall()->GetBallGeom();
    result["ball_pos"] = to_godot(ball_geom->GetDerivedPosition());
    result["ball_rot"] = to_godot(ball_geom->GetDerivedRotation());
    result["ball_vel"] = to_godot(match->GetBall()->GetMovement());
    result["ball_sim_pos"] = to_godot(match->GetBall()->Predict(0));

    result["camera_pos"] = to_godot(match->GetPresentationCameraPosition());
    result["camera_rot"] = to_godot(match->GetPresentationCameraRotation());
    result["camera_fov"] = match->GetPresentationCameraFOV();
    float camera_near = 1.0f;
    float camera_far = 200.0f;
    match->GetPresentationCameraCapping(camera_near, camera_far);
    result["camera_near"] = camera_near;
    result["camera_far"] = camera_far;

    int player_id = get_human_player_id();
    result["player_id"] = player_id;
    if (player_id >= 0) {
        result["player"] = build_player(player_id);
    }
    return result;
}

void GpfRuntimeNode::start_open_play(int player_id) {
    if (!runtime_ready || !match) {
        return;
    }
    blunted::Vector3 ball_pos(0.0f, 0.0f, 0.11f);
    match->SetMatchPhase(e_MatchPhase_1stHalf);
    match->StartPlay();
    match->StopSetPiece();
    match->ResetSituation(ball_pos);
    match->GetBall()->SetPosition(ball_pos);
    match->GetBall()->SetMomentum(blunted::Vector3(0.0f));
    match->SetBallRetainer(nullptr);

    Team *home = match->GetTeam(0);
    std::vector<Player *> players;
    match->GetActiveTeamPlayers(0, players);
    for (size_t i = 0; i < players.size(); ++i) {
        if (players[i]->GetID() == player_id) {
            blunted::Vector3 player_pos(ball_pos.coords[0] - 0.35f, ball_pos.coords[1], 0.0f);
            players[i]->ResetPosition(player_pos, ball_pos);
            home->SelectPlayer(players[i]);
            break;
        }
    }
}

bool GpfRuntimeNode::toggle_debug_park_opponents() {
    if (!runtime_ready || !match) {
        return false;
    }
    park_opponents = !park_opponents;
    match->DebugParkOpponents(park_opponents);
    return park_opponents;
}

void GpfRuntimeNode::set_solo_dribble_mode(bool enabled, int player_id) {
    solo_dribble_mode = enabled;
    solo_arena_mode = false;
    solo_dribble_player_id = player_id;
    solo_arena_opponent_id = -1;
    if (!runtime_ready || !match) {
        return;
    }
    match->SetSoloArenaMode(false);
    match->DebugParkAllExceptHuman(enabled, player_id);
}

void GpfRuntimeNode::set_solo_arena_mode(bool enabled, int player_id) {
    solo_dribble_mode = enabled;
    solo_arena_mode = enabled;
    solo_dribble_player_id = player_id;
    solo_arena_opponent_id = -1;
    if (enabled && using_godot_audio) {
        drain_audio_commands();
        for (auto &kv : audio_voices) {
            if (!kv.second.loop) {
                continue;
            }
            if (AudioStreamPlayer *player = Object::cast_to<AudioStreamPlayer>(ObjectDB::get_instance(kv.second.player_id))) {
                player->stop();
                player->set_volume_linear(0.0f);
            }
        }
    }
    if (!runtime_ready || !match) {
        return;
    }
    apply_controller_setup();
    match->UpdateControllerSetup();
    match->SetSoloArenaMode(enabled);
    match->SetSoloArenaOpponentId(-1);
    match->DebugParkAllExceptHuman(enabled, player_id);
}

void GpfRuntimeNode::set_solo_arena_duel_mode(bool enabled, int human_player_id, int ai_player_id) {
    solo_dribble_mode = enabled;
    solo_arena_mode = enabled;
    solo_dribble_player_id = human_player_id;
    solo_arena_opponent_id = enabled ? ai_player_id : -1;
    if (enabled && using_godot_audio) {
        drain_audio_commands();
        for (auto &kv : audio_voices) {
            if (!kv.second.loop) {
                continue;
            }
            if (AudioStreamPlayer *player = Object::cast_to<AudioStreamPlayer>(ObjectDB::get_instance(kv.second.player_id))) {
                player->stop();
                player->set_volume_linear(0.0f);
            }
        }
    }
    if (!runtime_ready || !match) {
        return;
    }
    apply_controller_setup();
    match->UpdateControllerSetup();
    match->SetSoloArenaMode(enabled);
    match->SetSoloArenaOpponentId(solo_arena_opponent_id);
    match->DebugParkAllExceptHuman(enabled, human_player_id);
}

void GpfRuntimeNode::set_solo_arena_hold_player(bool hold) {
    if (!runtime_ready || !match) {
        return;
    }
    match->SetSoloArenaHoldTaker(hold);
}

bool GpfRuntimeNode::load_arena_extra_anim(const String &abs_path) {
    if (!runtime_ready || !match) {
        return false;
    }
    return match->LoadArenaExtraAnim(abs_path.utf8().get_data());
}

void GpfRuntimeNode::debug_reset_solo_dribble(const Vector3 &player_pos, const Vector3 &ball_offset) {
    if (!runtime_ready || !match) {
        return;
    }
    int pid = solo_dribble_player_id;
    if (pid < 0) {
        pid = get_human_player_id();
    }
    match->DebugResetSoloDribble(
        pid,
        blunted::Vector3((float)player_pos.x, (float)player_pos.y, (float)player_pos.z),
        blunted::Vector3((float)ball_offset.x, (float)ball_offset.y, (float)ball_offset.z));
}

void GpfRuntimeNode::debug_reset_arena_duel(const Vector3 &human_pos, const Vector3 &ai_pos, const Vector3 &ball_offset) {
    if (!runtime_ready || !match) {
        return;
    }
    int hpid = solo_dribble_player_id;
    if (hpid < 0) {
        hpid = get_human_player_id();
    }
    match->DebugResetArenaDuel(
        hpid,
        blunted::Vector3((float)human_pos.x, (float)human_pos.y, (float)human_pos.z),
        solo_arena_opponent_id,
        blunted::Vector3((float)ai_pos.x, (float)ai_pos.y, (float)ai_pos.z),
        blunted::Vector3((float)ball_offset.x, (float)ball_offset.y, (float)ball_offset.z));
}

void GpfRuntimeNode::debug_start_arena_set_piece(int set_piece_type, const Vector3 &ball_pos) {
    if (!runtime_ready || !match) {
        return;
    }
    int pid = solo_dribble_player_id;
    if (pid < 0) {
        pid = get_human_player_id();
    }
    match->DebugStartArenaSetPiece(
        pid,
        (e_SetPiece)set_piece_type,
        blunted::Vector3((float)ball_pos.x, (float)ball_pos.y, (float)ball_pos.z));
}

void GpfRuntimeNode::debug_set_player_left_footed(bool left_footed) {
    if (!runtime_ready || !match) {
        return;
    }
    int pid = solo_dribble_player_id;
    if (pid < 0) {
        pid = get_human_player_id();
    }
    match->DebugSetPlayerLeftFooted(pid, left_footed);
}

bool GpfRuntimeNode::debug_is_player_left_footed() const {
    if (!runtime_ready || !match) {
        return false;
    }
    int pid = solo_dribble_player_id;
    if (pid < 0) {
        pid = get_human_player_id();
    }
    return match->DebugIsPlayerLeftFooted(pid);
}

void GpfRuntimeNode::set_ball_touch_debug(const Dictionary &cfg) {
    if (!runtime_ready || !match) {
        return;
    }
    Match::BallTouchDebugConfig c = match->GetBallTouchDebug();
    if (cfg.has("sync_humanoid_smoother")) {
        c.syncHumanoidSmoother = (bool)cfg["sync_humanoid_smoother"];
    }
    if (cfg.has("fix_smuggle_discard")) {
        c.fixSmuggleDiscard = (bool)cfg["fix_smuggle_discard"];
    }
    if (cfg.has("dribble_forward_smuggle_floor")) {
        c.dribbleForwardSmuggleFloor = std::clamp((float)(double)cfg["dribble_forward_smuggle_floor"], 0.0f, 0.40f);
    }
    if (cfg.has("disable_controlled_ball_collisions")) {
        c.disableControlledBallCollisions = (bool)cfg["disable_controlled_ball_collisions"];
    }
    if (cfg.has("fix_turn_ball_rollout")) {
        c.fixTurnBallRollout = (bool)cfg["fix_turn_ball_rollout"];
    }
    if (cfg.has("fix_low_speed_dribble_spacing")) {
        c.fixLowSpeedDribbleSpacing = (bool)cfg["fix_low_speed_dribble_spacing"];
    }
    if (cfg.has("walk_dribble_power_scale")) {
        c.walkDribblePowerScale = std::clamp((float)(double)cfg["walk_dribble_power_scale"], 0.75f, 1.60f);
    }
    if (cfg.has("sprint_dribble_power_scale")) {
        c.sprintDribblePowerScale = std::clamp((float)(double)cfg["sprint_dribble_power_scale"], 0.75f, 1.80f);
    }
    if (cfg.has("knock_on_multiplier")) {
        c.knockOnMultiplier = std::clamp((float)(double)cfg["knock_on_multiplier"], 1.00f, 2.20f);
    }
    if (cfg.has("linear_friction_override")) {
        const float lf = (float)(double)cfg["linear_friction_override"];
        c.linearFrictionOverride = lf <= 0.0f ? 0.0f : std::clamp(lf, 0.50f, 5.00f);
    }
    match->SetBallTouchDebug(c);
}

Dictionary GpfRuntimeNode::get_ball_touch_debug() const {
    Dictionary out;
    if (!runtime_ready || !match) {
        return out;
    }
    const Match::BallTouchDebugConfig &c = match->GetBallTouchDebug();
    out["sync_humanoid_smoother"] = c.syncHumanoidSmoother;
    out["fix_smuggle_discard"] = c.fixSmuggleDiscard;
    out["dribble_forward_smuggle_floor"] = (double)c.dribbleForwardSmuggleFloor;
    out["disable_controlled_ball_collisions"] = c.disableControlledBallCollisions;
    out["fix_turn_ball_rollout"] = c.fixTurnBallRollout;
    out["fix_low_speed_dribble_spacing"] = c.fixLowSpeedDribbleSpacing;
    out["walk_dribble_power_scale"] = (double)c.walkDribblePowerScale;
    out["sprint_dribble_power_scale"] = (double)c.sprintDribblePowerScale;
    out["knock_on_multiplier"] = (double)c.knockOnMultiplier;
    out["linear_friction_override"] = (double)c.linearFrictionOverride;
    return out;
}

Dictionary GpfRuntimeNode::get_dribble_debug_info() const {
    Dictionary out;
    if (!runtime_ready || !match) {
        return out;
    }
    const Match::LastTouchDebugInfo &lt = match->GetLastTouchDebug();
    Dictionary last_touch;
    last_touch["tick"] = (int64_t)lt.tick;
    last_touch["player_id"] = lt.playerId;
    last_touch["was_controlled_collision"] = lt.wasControlledCollision;
    last_touch["anim"] = String(lt.animName.c_str());
    last_touch["function"] = lt.functionType;
    last_touch["frame"] = lt.frameNum;
    last_touch["touch_frame"] = lt.touchFrame;
    last_touch["ball_dist_m"] = (double)lt.ballDistAtTouch;
    last_touch["smuggle_m"] = (double)lt.actionSmuggleLength;
    last_touch["smuggle_offset_m"] = (double)lt.actionSmuggleOffsetLength;
    last_touch["player_speed_mps"] = (double)lt.playerSpeed;
    last_touch["ball_pos"] = to_godot(lt.ballPos);
    last_touch["touch_pos"] = to_godot(lt.touchPos);
    out["last_touch"] = last_touch;

    const int pid = solo_dribble_player_id >= 0 ? solo_dribble_player_id : get_human_player_id();
    Player *p = nullptr;
    for (int t = 0; t < 2 && !p; ++t) {
        std::vector<Player *> players;
        match->GetActiveTeamPlayers(t, players);
        for (size_t i = 0; i < players.size(); ++i) {
            if (players[i]->GetID() == pid) {
                p = players[i];
                break;
            }
        }
    }
    if (p) {
        out["player_id"] = p->GetID();
        out["player_pos"] = to_godot(p->GetPosition());
        out["player_vel"] = to_godot(p->GetMovement());
        out["player_speed_mps"] = (double)p->GetMovement().GetLength();
        out["player_enum_vel"] = (int)p->GetEnumVelocity();
        out["has_possession"] = p->HasPossession();
        out["has_best_possession"] = p->HasBestPossession();
        const Anim *ca = p->GetCurrentAnim();
        out["anim"] = (ca && ca->anim) ? String(ca->anim->GetName().c_str()) : String("");
        out["function"] = (int)p->GetCurrentFunctionType();
        out["frame"] = p->GetFrameNum();
        out["touch_frame"] = ca ? ca->touchFrame : -1;
        out["smuggle_m"] = ca ? (double)ca->actionSmuggle.GetLength() : 0.0;
        out["smuggle_offset_m"] = ca ? (double)ca->actionSmuggleOffset.GetLength() : 0.0;
    }
    if (solo_arena_opponent_id >= 0) {
        Player *opp = nullptr;
        for (int t = 0; t < 2 && !opp; ++t) {
            std::vector<Player *> players;
            match->GetActiveTeamPlayers(t, players);
            for (size_t i = 0; i < players.size(); ++i) {
                if (players[i]->GetID() == solo_arena_opponent_id) {
                    opp = players[i];
                    break;
                }
            }
        }
        if (opp) {
            out["opp_id"] = opp->GetID();
            out["opp_pos"] = to_godot(opp->GetPosition());
            out["opp_vel"] = to_godot(opp->GetMovement());
            out["opp_speed_mps"] = (double)opp->GetMovement().GetLength();
            out["opp_has_possession"] = opp->HasPossession();
            out["opp_has_best_possession"] = opp->HasBestPossession();
            const Anim *oca = opp->GetCurrentAnim();
            out["opp_anim"] = (oca && oca->anim) ? String(oca->anim->GetName().c_str()) : String("");
            out["opp_function"] = (int)opp->GetCurrentFunctionType();
            out["opp_frame"] = opp->GetFrameNum();
        }
    }
    Player *desig = match->GetDesignatedPossessionPlayer();
    out["designated_player_id"] = desig ? desig->GetID() : -1;
    out["ball_pos_sim"] = to_godot(match->GetBall()->Predict(0));
    out["ball_vel"] = to_godot(match->GetBall()->GetMovement());
    out["ball_speed_mps"] = (double)match->GetBall()->GetMovement().GetLength();
    const blunted::Quaternion rq = match->GetBall()->GetRotation_ms();
    out["ball_spin_z"] = 2.0 * std::atan2((double)rq.elements[2], (double)rq.elements[3]) * 1000.0;
    blunted::Vector3 omega_m;
    rq.GetAngles(omega_m.coords[0], omega_m.coords[1], omega_m.coords[2]);
    omega_m *= 1000.0f;
    const blunted::Vector3 bvel2d = match->GetBall()->GetMovement().Get2D();
    float topspin = 0.0f;
    if (bvel2d.GetLength() > 0.5f) {
        blunted::Vector3 dir2 = bvel2d.GetNormalized();
        topspin = -omega_m.coords[0] * dir2.coords[1] + omega_m.coords[1] * dir2.coords[0];
    }
    out["ball_topspin"] = (double)topspin;
    PackedInt32Array wall_ids;
    blunted::Vector3 wall_center(0.0f, 0.0f, 0.0f);
    bool wall_active = false;
    for (int t = 0; t < 2; ++t) {
        Team *team = match->GetTeam(t);
        if (!team || !team->GetController()) {
            continue;
        }
        const std::vector<Player *> &wall = team->GetController()->GetFreeKickWallPlayers();
        if (!wall.empty()) {
            wall_center = team->GetController()->GetFreeKickWallCenter();
            wall_active = team->GetController()->IsFreeKickWallActive();
            for (size_t i = 0; i < wall.size(); ++i) {
                if (wall[i]) {
                    wall_ids.append(wall[i]->GetID());
                }
            }
        }
    }
    out["wall_player_ids"] = wall_ids;
    out["wall_center"] = to_godot(wall_center);
    out["wall_active"] = wall_active;
    if (match->GetSetPiecePresentation()) {
        out["set_piece_curl"] = (double)match->GetSetPiecePresentation()->GetSetPieceCurl();
        out["set_piece_low_shot"] = match->GetSetPiecePresentation()->IsSetPieceLowShot();
        out["set_piece_committed"] = match->GetSetPiecePresentation()->IsSetPieceKickCommitted();
    } else {
        out["set_piece_curl"] = 0.0;
        out["set_piece_low_shot"] = false;
        out["set_piece_committed"] = false;
    }
    out["last_body_collision_ms"] = (int)match->GetLastBodyBallCollisionTime_ms();
    out["tick"] = get_tick();
    out["sim_time_scale"] = sim_time_scale;
    return out;
}

void GpfRuntimeNode::set_penalty_dive_debug(const Dictionary &cfg) {
    if (!runtime_ready || !match) {
        return;
    }
    Match::PenaltyDiveDebugConfig c = match->GetPenaltyDiveDebug();
    if (cfg.has("allow_mixamo")) {
        c.allowMixamo = (bool)cfg["allow_mixamo"];
    }
    if (cfg.has("skip_compact_blocks")) {
        c.skipCompactBlocks = (bool)cfg["skip_compact_blocks"];
    }
    if (cfg.has("best_fit_clip")) {
        c.bestFitClip = (bool)cfg["best_fit_clip"];
    }
    if (cfg.has("ignore_forward_penalty_offset")) {
        c.ignoreForwardPenaltyOffset = (bool)cfg["ignore_forward_penalty_offset"];
    }
    if (cfg.has("disable_synthetic_smuggle")) {
        c.disableSyntheticSmuggle = (bool)cfg["disable_synthetic_smuggle"];
    }
    if (cfg.has("drive_mode")) {
        c.driveMode = std::clamp((int)cfg["drive_mode"], 0, 2);
    }
    if (cfg.has("drive_speed")) {
        c.driveSpeed = std::clamp((float)(double)cfg["drive_speed"], 0.0f, 8.0f);
    }
    if (cfg.has("stop_drive_on_ground")) {
        c.stopDriveOnGround = (bool)cfg["stop_drive_on_ground"];
    }
    if (cfg.has("forced_dive_zone")) {
        c.forcedDiveZone = std::clamp((int)cfg["forced_dive_zone"], -1, 6);
    }
    if (cfg.has("fix_center_no_air_catch")) {
        c.fixCenterNoAirCatch = (bool)cfg["fix_center_no_air_catch"];
    }
    if (cfg.has("real_contact_save")) {
        c.realContactSave = (bool)cfg["real_contact_save"];
    }
    if (cfg.has("penalty_real_ik")) {
        c.penaltyRealIk = (bool)cfg["penalty_real_ik"];
    }
    if (cfg.has("foot_save_ik")) {
        c.footSaveIk = (bool)cfg["foot_save_ik"];
    }
    if (cfg.has("fix_get_up_after_dive")) {
        c.fixGetUpAfterDive = (bool)cfg["fix_get_up_after_dive"];
    }
    match->SetPenaltyDiveDebug(c);
}

Dictionary GpfRuntimeNode::get_penalty_dive_debug() const {
    Dictionary out;
    if (!runtime_ready || !match) {
        return out;
    }
    const Match::PenaltyDiveDebugConfig &c = match->GetPenaltyDiveDebug();
    out["allow_mixamo"] = c.allowMixamo;
    out["skip_compact_blocks"] = c.skipCompactBlocks;
    out["best_fit_clip"] = c.bestFitClip;
    out["ignore_forward_penalty_offset"] = c.ignoreForwardPenaltyOffset;
    out["disable_synthetic_smuggle"] = c.disableSyntheticSmuggle;
    out["drive_mode"] = c.driveMode;
    out["drive_speed"] = (double)c.driveSpeed;
    out["stop_drive_on_ground"] = c.stopDriveOnGround;
    out["forced_dive_zone"] = c.forcedDiveZone;
    out["fix_center_no_air_catch"] = c.fixCenterNoAirCatch;
    out["real_contact_save"] = c.realContactSave;
    out["penalty_real_ik"] = c.penaltyRealIk;
    out["foot_save_ik"] = c.footSaveIk;
    out["fix_get_up_after_dive"] = c.fixGetUpAfterDive;
    return out;
}

Dictionary GpfRuntimeNode::get_penalty_dive_debug_info() const {
    Dictionary out;
    if (!runtime_ready || !match) {
        return out;
    }
    const int taker_team = match->GetShootoutTakerTeam();
    const int def_team = (taker_team == 0 || taker_team == 1) ? abs(taker_team - 1) : 0;
    const PenaltyDefense &pd = match->GetPenaltyDefense(def_team);
    out["shootout_active"] = match->IsShootoutActive();
    out["shootout_phase"] = (int)match->GetShootoutPhase();
    out["taker_team"] = taker_team;
    out["def_team"] = def_team;
    out["dive_pending"] = pd.divePending;
    out["dive_zone"] = (int)pd.diveZone;
    out["dive_guessed"] = pd.diveGuessed;
    out["dive_target"] = to_godot(pd.diveTarget);
    out["dive_clip_target"] = to_godot(pd.diveClipTarget);
    out["drive_speed_mps"] = (double)pd.lastDriveSpeed;
    out["anim_lat_speed_mps"] = (double)pd.lastAnimLatSpeed;
    out["drive_offset_total_m"] = (double)pd.driveOffsetTotal;
    out["last_save_part"] = pd.lastSavePart;
    out["ball_cross_valid"] = pd.ballCrossValid;
    out["ball_cross_pos"] = to_godot(pd.ballCrossPos);
    out["sim_time_scale"] = sim_time_scale;

    Team *team = match->GetTeam(def_team);
    Player *gk = team ? team->GetGoalie() : nullptr;
    if (gk) {
        out["keeper_id"] = gk->GetID();
        out["keeper_pos"] = to_godot(gk->GetPosition());
        out["keeper_vel"] = to_godot(gk->GetMovement());
        out["keeper_speed_mps"] = (double)gk->GetMovement().GetLength();
        out["keeper_function"] = (int)gk->GetCurrentFunctionType();
        const Anim *ca = gk->GetCurrentAnim();
        if (ca && ca->anim) {
            out["keeper_anim"] = String(ca->anim->GetName().c_str());
            out["keeper_frame"] = ca->frameNum;
            out["keeper_frame_count"] = ca->anim->GetFrameCount();
            out["keeper_touch_frame"] = ca->touchFrame;
            out["keeper_smuggle_m"] = (double)ca->actionSmuggle.GetLength();
            out["keeper_smuggle_offset_m"] = (double)ca->actionSmuggleOffset.GetLength();
            out["keeper_pos_offset_m"] = (double)ca->positionOffset.GetLength();
            blunted::Quaternion dummy_rot;
            blunted::Vector3 root_pos;
            ca->anim->GetKeyFrame("player", ca->frameNum, dummy_rot, root_pos, false, true);
            out["keeper_root_z"] = (double)root_pos.coords[2];
        }
    }
    return out;
}

void GpfRuntimeNode::debug_next_shootout_kick() {
    if (!runtime_ready || !match) {
        return;
    }
    game_over_seen = false;
    accumulator_ms = 0.0;
    match->DebugNextShootoutKick();
}

void GpfRuntimeNode::debug_restart_shootout() {
    if (!runtime_ready || !match) {
        return;
    }
    game_over_seen = false;
    park_opponents = false;
    accumulator_ms = 0.0;
    match->DebugRestartShootout();
}

void GpfRuntimeNode::set_sim_time_scale(double scale) {
    sim_time_scale = std::clamp(scale, 0.05, 2.0);
}

double GpfRuntimeNode::get_sim_time_scale() const {
    return sim_time_scale;
}

bool GpfRuntimeNode::begin_phase_break() {
    if (!runtime_ready || !match || game_over_seen || !phase_break_pending) {
        return false;
    }
    match->SetPhaseBreak(true);
    match->Pause(true);
    return true;
}

void GpfRuntimeNode::continue_after_phase_break() {
    if (!runtime_ready || !match || game_over_seen) {
        return;
    }
    phase_break_pending = false;
    phase_break_next_phase = 0;
    match->SetPhaseBreak(false);
    match->Pause(false);
}

void GpfRuntimeNode::clear_phase_break_pending() {
    phase_break_pending = false;
    phase_break_next_phase = 0;
}

void GpfRuntimeNode::set_replay_active(bool active) {
    replay_active = active;
    replay_moment_pending = false;
    if (!runtime_ready || !match) {
        return;
    }
    match->Pause(active);
}

void GpfRuntimeNode::pause_match() {
    if (runtime_ready && match) {
        match->Pause(true);
    }
}

void GpfRuntimeNode::resume_match() {
    if (runtime_ready && match) {
        match->Pause(false);
    }
}

void GpfRuntimeNode::set_match_difficulty(float difficulty) {
    const float clamped = std::clamp(difficulty, 0.0f, 1.0f);
    package_difficulty = clamped;
    if (runtime_ready && GetConfiguration()) {
        GetConfiguration()->Set("match_difficulty", clamped);
    }
    if (runtime_ready && match) {
        match->SetMatchDifficulty(clamped);
    }
}

float GpfRuntimeNode::get_match_difficulty() const {
    if (runtime_ready && match) {
        return match->GetMatchDifficulty();
    }
    return package_difficulty;
}

bool GpfRuntimeNode::queue_substitution(int team_id, int out_player_id, int in_player_id) {
    if (!runtime_ready || !match) {
        return false;
    }
    return match->QueueSubstitution(team_id, out_player_id, in_player_id);
}

bool GpfRuntimeNode::cancel_substitution(int team_id, int out_slot) {
    if (!runtime_ready || !match) {
        return false;
    }
    return match->CancelSubstitution(team_id, out_slot);
}

Array GpfRuntimeNode::get_pending_substitutions() const {
    Array result;
    if (!runtime_ready || !match) {
        return result;
    }
    const std::vector<Substitution> &pending = match->GetPendingSubstitutions();
    for (size_t i = 0; i < pending.size(); ++i) {
        Dictionary entry;
        entry["team"] = pending[i].teamID;
        entry["out_id"] = pending[i].outPlayerID;
        entry["in_id"] = pending[i].inPlayerID;
        entry["out_slot"] = pending[i].outSlot;
        entry["in_slot"] = pending[i].inSlot;
        result.append(entry);
    }
    return result;
}

Array GpfRuntimeNode::get_substitution_notices() const {
    Array result;
    if (!runtime_ready || !match) {
        return result;
    }
    const std::vector<SubstitutionNotice> &notices = match->GetSubstitutionNotices();
    for (size_t i = 0; i < notices.size(); ++i) {
        Team *team = match->GetTeam(notices[i].teamID);
        Player *out = team ? team->GetPlayer(notices[i].outPlayerID) : nullptr;
        Player *in = team ? team->GetPlayer(notices[i].inPlayerID) : nullptr;
        const std::string out_name = out ? out->GetPlayerData()->GetLastName() : std::string("?");
        const std::string in_name = in ? in->GetPlayerData()->GetLastName() : std::string("?");
        Dictionary entry;
        entry["team"] = notices[i].teamID;
        entry["out_id"] = notices[i].outPlayerID;
        entry["in_id"] = notices[i].inPlayerID;
        entry["out_slot"] = notices[i].outSlot;
        entry["in_slot"] = notices[i].inSlot;
        entry["time_ms"] = (int)notices[i].time_ms;
        entry["text"] = String::utf8((out_name + " off, " + in_name + " on").c_str());
        result.append(entry);
    }
    return result;
}

int GpfRuntimeNode::get_substitution_notice_counter() const {
    if (!runtime_ready || !match) {
        return 0;
    }
    return (int)match->GetSubstitutionNoticeCounter();
}

Dictionary GpfRuntimeNode::get_squad(int team_id) const {
    Dictionary result;
    if (!runtime_ready || !match || team_id < 0 || team_id > 1) {
        return result;
    }
    Team *team = match->GetTeam(team_id);
    TeamData *team_data = team ? team->GetTeamData() : nullptr;
    if (!team || !team_data) {
        return result;
    }

    result["team_id"] = team_id;
    result["name"] = String::utf8(team_data->GetName().c_str());
    result["substitutions"] = team->GetSubstitutionCount();
    result["max_substitutions"] = maxSubstitutions;

    const std::vector<Substitution> &pending = match->GetPendingSubstitutions();
    Array players;
    const std::vector<Player *> &all = team->GetAllPlayers();
    for (size_t slot = 0; slot < all.size(); ++slot) {
        Player *player = all[slot];
        if (!player) continue;
        PlayerData *player_data = player->GetPlayerData();
        if (!player_data) continue;

        const bool active = player->IsActive();
        FormationEntry formation;
        std::string role_name;
        Vector2 position;
        if (active) {
            formation = team->GetFormationEntry(player->GetID());
            role_name = GetRoleName(formation.role);
            position = Vector2(formation.databasePosition.coords[0], formation.databasePosition.coords[1]);
        } else {
            const std::vector<e_PlayerRole> &roles = player_data->GetRoles();
            role_name = GetRoleName(roles.empty() ? e_PlayerRole_CM : roles.front());
        }

        bool pending_out = false;
        bool pending_in = false;
        for (size_t i = 0; i < pending.size(); ++i) {
            if (pending[i].teamID != team_id) continue;
            if (pending[i].outPlayerID == player->GetID()) pending_out = true;
            if (pending[i].inPlayerID == player->GetID()) pending_in = true;
        }

        const float base_stat = player_data->GetRaw().baseStat;
        const int rating = base_stat > 0.0f ? (int)(base_stat * 100.0f + 0.5f) : -1;
        const int fatigue = (int)(std::clamp(player->GetFatigueFactorInv(), 0.0f, 1.0f) * 100.0f + 0.5f);

        Dictionary entry;
        entry["id"] = player->GetID();
        entry["database_id"] = player_data->GetDatabaseID();
        entry["tm_id"] = player_data->GetRaw().tmId;
        entry["slot"] = (int)slot;
        entry["name"] = String::utf8(player_data->GetLastName().c_str());
        entry["first_name"] = String::utf8(player_data->GetFirstName().c_str());
        entry["role"] = String(role_name.c_str());
        entry["position"] = position;
        entry["active"] = active;
        entry["left_pitch"] = team->HasLeftPitch(player->GetID());
        entry["pending_out"] = pending_out;
        entry["pending_in"] = pending_in;
        entry["rating"] = rating;
        entry["fatigue"] = fatigue;
        players.append(entry);
    }
    result["players"] = players;

    MatchData *match_data = match->GetMatchData();
    Array roles;
    for (int role = 0; role < e_TeamRole_SIZE; ++role) {
        const int designated = match_data ? match_data->GetRolePlayer(team_id, (e_TeamRole)role) : -1;
        const int slot = team->GetRoleSlot((e_TeamRole)role);
        Dictionary entry;
        entry["role"] = role;
        entry["slot"] = slot;
        entry["designated"] = designated;
        if (slot >= 0 && slot < (int)all.size()) {
            Player *role_player = all[slot];
            entry["player_id"] = role_player->GetID();
            entry["name"] = String::utf8(role_player->GetPlayerData()->GetLastName().c_str());
        } else {
            entry["player_id"] = -1;
            entry["name"] = "";
        }
        roles.append(entry);
    }
    result["roles"] = roles;
    return result;
}


void GpfRuntimeNode::apply_tactical_scheme(int team_id, int scheme_index) {
    if (!runtime_ready || !match || team_id < 0 || team_id > 1) {
        return;
    }
    ApplySchemeToTeam(match->GetTeam(team_id), scheme_index);
}


bool GpfRuntimeNode::set_team_role(int team_id, int role, int slot) {
    if (!runtime_ready || !match || team_id < 0 || team_id > 1) {
        return false;
    }
    if (role < 0 || role >= e_TeamRole_SIZE) {
        return false;
    }
    Team *team = match->GetTeam(team_id);
    MatchData *match_data = match->GetMatchData();
    if (!team || !match_data) {
        return false;
    }
    if (slot < 0 || slot >= (int)team->GetAllPlayers().size()) {
        return false;
    }
    match_data->SetRolePlayer(team_id, (e_TeamRole)role, slot);
    return true;
}


bool GpfRuntimeNode::swap_squad_players(int team_id, int first_player_id, int second_player_id) {
    if (!runtime_ready || !match || team_id < 0 || team_id > 1) {
        return false;
    }
    Team *team = match->GetTeam(team_id);
    if (!team) return false;
    Player *first = team->GetPlayer(first_player_id);
    Player *second = team->GetPlayer(second_player_id);
    if (!first || !second || first == second) return false;
    if (!first->IsActive() || !second->IsActive()) return false;

    const FormationEntry first_entry = team->GetFormationEntry(first_player_id);
    const FormationEntry second_entry = team->GetFormationEntry(second_player_id);
    team->SetRuntimeFormationEntry(first_player_id, second_entry);
    team->SetRuntimeFormationEntry(second_player_id, first_entry);
    return true;
}

PackedInt32Array GpfRuntimeNode::debug_get_plan_order(int team_id) {
    PackedInt32Array result;
    if (!sessionState || team_id < 0 || team_id > 1) return result;
    MatchData *data = sessionState->GetMatchData();
    if (!data) return result;
    TeamData *team = data->GetTeamData(team_id);
    if (!team) return result;
    for (int i = 0; i < team->GetPlayerNum(); ++i) {
        PlayerData *player = team->GetPlayerData(i);
        if (player) result.push_back(player->GetDatabaseID());
    }
    return result;
}


Dictionary GpfRuntimeNode::get_goal_net_topology() const {
    Dictionary out;
    if (!match || !match->GetGoalBoxNet(0).IsBuilt()) {
        return out;
    }
    const boxnet::BoxNetSim &net = match->GetGoalBoxNet(0);
    const std::vector<float> &raw_uvs = net.RenderUVs();
    const std::vector<int> &raw_indices = net.RenderIndices();
    PackedVector2Array uvs;
    const int uv_count = (int)(raw_uvs.size() / 2);
    uvs.resize(uv_count);
    for (int i = 0; i < uv_count; ++i) {
        uvs[i] = Vector2(raw_uvs[i * 2], raw_uvs[i * 2 + 1]);
    }
    PackedInt32Array indices;
    indices.resize((int)raw_indices.size());
    for (int i = 0; i < (int)raw_indices.size(); ++i) {
        indices[i] = raw_indices[i];
    }
    out["width"] = net.WidthDiv();
    out["height"] = net.HeightDiv();
    out["depth"] = net.DepthDiv();
    out["uvs"] = uvs;
    out["indices"] = indices;
    return out;
}

Dictionary GpfRuntimeNode::get_goal_net_mesh(int goal) const {
    Dictionary out;
    if (!match || goal < 0 || goal > 1 || !match->GetGoalBoxNet(goal).IsBuilt()) {
        return out;
    }
    const boxnet::BoxNetSim &net = match->GetGoalBoxNet(goal);
    std::vector<blunted::Vector3> pos_local;
    std::vector<blunted::Vector3> norm_local;
    net.ComputeRenderMesh(pos_local, norm_local);
    const int count = (int)pos_local.size();
    PackedVector3Array positions;
    PackedVector3Array normals;
    positions.resize(count);
    normals.resize(count);
    for (int i = 0; i < count; ++i) {
        positions[i] = goal_net_local_to_scene(goal, pos_local[i]);
        normals[i] = goal_net_local_dir_to_scene(goal, norm_local[i]);
    }
    out["positions"] = positions;
    out["normals"] = normals;
    out["sleeping"] = match->IsGoalBoxNetSleeping(goal);
    out["max_disp"] = net.MaxDisplacementFromEquilibrium();
    out["step_usec"] = match->GetLastGoalBoxNetStepUsec(goal);
    return out;
}

PackedVector3Array GpfRuntimeNode::get_goal_net_positions(int goal) const {
    PackedVector3Array positions;
    if (!match || goal < 0 || goal > 1 || !match->GetGoalBoxNet(goal).IsBuilt()) {
        return positions;
    }
    const boxnet::BoxNetSim &net = match->GetGoalBoxNet(goal);
    std::vector<blunted::Vector3> pos_local;
    std::vector<blunted::Vector3> norm_local;
    net.ComputeRenderMesh(pos_local, norm_local);
    const int count = (int)pos_local.size();
    positions.resize(count);
    for (int i = 0; i < count; ++i) {
        positions[i] = goal_net_local_to_scene(goal, pos_local[i]);
    }
    return positions;
}

PackedInt32Array GpfRuntimeNode::get_goal_net_edges() const {
    PackedInt32Array edges;
    if (!match || !match->GetGoalBoxNet(0).IsBuilt()) {
        return edges;
    }
    const std::vector<int> &source = match->GetGoalBoxNet(0).RenderEdges();
    edges.resize((int)source.size());
    for (int i = 0; i < (int)source.size(); ++i) {
        edges[i] = source[i];
    }
    return edges;
}

Dictionary GpfRuntimeNode::get_goal_net_layout() const {
    Dictionary layout;
    if (!match || !match->GetGoalBoxNet(0).IsBuilt()) {
        layout["width"] = 42;
        layout["height"] = 14;
        layout["depth"] = 14;
        layout["format"] = String("boxnet_v2");
        return layout;
    }
    const boxnet::BoxNetSim &net = match->GetGoalBoxNet(0);
    layout["width"] = net.WidthDiv();
    layout["height"] = net.HeightDiv();
    layout["depth"] = net.DepthDiv();
    layout["format"] = String("boxnet_v2");
    return layout;
}

void GpfRuntimeNode::debug_apply_remote_ball_snapshot(const Vector3 &ball_pos, int actual_time_ms) {
    if (!runtime_ready || !match) {
        return;
    }
    if (!match->HasRemoteAnimTable()) {
        const std::vector<Animation*> &anims = match->GetAnimCollection()->GetAnimations();
        std::vector<std::string> names;
        names.reserve(anims.size());
        for (Animation *a : anims) {
            names.push_back(a ? a->GetName() : std::string());
        }
        match->ResolveRemoteAnimTable(names);
    }
    const unsigned long next_time_ms = std::max(sim_time_ms + TICK_MS, (unsigned long)std::max(0, actual_time_ms));
    Snapshot snap = CaptureSnapshot(match);
    snap.ballPosition = blunted::Vector3(ball_pos.x, ball_pos.y, ball_pos.z);
    snap.actualTime_ms = next_time_ms;
    match->ApplyRemoteSnapshot(snap);
    sim_time_ms = next_time_ms;
    match->SetPresentationClock(true, sim_time_ms, sim_time_ms);
    match->PreparePutBuffers();
    gameTask->PutPhase();
}

Dictionary GpfRuntimeNode::debug_test_net_fk_input(const Vector3 &direction, int buttons_mask) {
    Dictionary out;
    if (!runtime_ready || !match) {
        return out;
    }
    NetHIDDevice dev("test_net_hid", e_HIDeviceType_Gamepad, 1);
    NetInputFrame frame;
    frame.buttons = (uint32_t)buttons_mask;
    frame.direction = to_blunted(direction);
    frame.takerSlot = -1;
    dev.SetInput(frame);
    dev.Process();

    const float raw_x = dev.GetButtonValue(e_ButtonFunction_Right) - dev.GetButtonValue(e_ButtonFunction_Left);
    const float raw_y = dev.GetButtonValue(e_ButtonFunction_Up) - dev.GetButtonValue(e_ButtonFunction_Down);
    out["raw_x"] = (double)raw_x;
    out["raw_y"] = (double)raw_y;
    out["btn_down_val"] = (double)dev.GetButtonValue(e_ButtonFunction_Down);

    SetPiecePresentation *pres = match->GetSetPiecePresentation();
    if (pres) {
        pres->UpdateFreeKickInput(raw_x, raw_y, false, false, match->GetActualTime_ms());
        out["host_low_shot"] = pres->IsSetPieceLowShot();
        out["host_curl"] = (double)pres->GetSetPieceCurl();

        Snapshot captured = CaptureSnapshot(match);
        NetBuffer buf;
        WriteSnapshot(buf, captured);
        buf.ResetRead();
        Snapshot decoded = ReadSnapshot(buf);
        out["snapshot_low_shot"] = decoded.setPieceLowShot;
        out["snapshot_curl"] = (double)decoded.setPieceCurl;

        pres->SetRemoteFreeKickState(false, 0.0f);
        pres->SetRemoteFreeKickState(decoded.setPieceLowShot, decoded.setPieceCurl);
        out["client_low_shot"] = pres->IsSetPieceLowShot();
        out["client_curl"] = (double)pres->GetSetPieceCurl();
    }
    return out;
}

void GpfRuntimeNode::debug_set_player_stat(int player_id, const String &stat_name, float value) {
    if (!runtime_ready || !match) {
        return;
    }
    const std::string key = to_std_string(stat_name);
    for (int t = 0; t < 2; ++t) {
        std::vector<Player *> all;
        match->GetAllTeamPlayers(t, all);
        for (size_t i = 0; i < all.size(); ++i) {
            if (all[i]->GetID() == player_id && all[i]->GetPlayerData()) {
                all[i]->GetPlayerData()->SetStat(key.c_str(), value);
                return;
            }
        }
    }
}

Dictionary GpfRuntimeNode::debug_keeper_v2_evaluate(const Dictionary &params) const {
    Dictionary out;
    auto read_vec3 = [&](const char *key, const blunted::Vector3 &fallback) -> blunted::Vector3 {
        if (!params.has(key)) return fallback;
        const Variant v = params[key];
        if (v.get_type() == Variant::VECTOR3) {
            const Vector3 gv = v;
            return blunted::Vector3((float)gv.x, (float)gv.y, (float)gv.z);
        }
        return fallback;
    };

    const blunted::Vector3 gk_pos = read_vec3("gk_pos", blunted::Vector3(0.0f, keeper_v2::kGoalLineY - 0.14f, 0.0f));
    const float gk_yaw = params.has("gk_yaw") ? (float)(double)params["gk_yaw"] : 0.0f;
    const blunted::Vector3 ball_pos = read_vec3("ball_pos", blunted::Vector3(0.0f, -10.45f, 0.11f));
    const blunted::Vector3 ball_vel = read_vec3("ball_vel", blunted::Vector3(0.0f, 20.0f, 2.0f));

    keeper_v2::PlanConfig cfg;
    if (params.has("gk_skill")) cfg.gkSkill = (float)(double)params["gk_skill"];
    if (params.has("is_penalty")) cfg.isPenalty = (bool)params["is_penalty"];
    if (params.has("forced_penalty_zone")) {
        cfg.penaltyZone = (int)params["forced_penalty_zone"];
    } else if (params.has("penalty_zone")) {
        cfg.penaltyZone = (int)params["penalty_zone"];
    }
    if (params.has("use_gpf_high_dive")) cfg.useGpfHighDive = (bool)params["use_gpf_high_dive"];
    if (params.has("allow_foot_block")) cfg.allowFootBlock = (bool)params["allow_foot_block"];
    if (params.has("reaction_scale")) cfg.reactionScale = (float)(double)params["reaction_scale"];
    if (params.has("spin_z")) cfg.ballSpinZ = (float)(double)params["spin_z"];
    else if (params.has("ball_spin_z")) cfg.ballSpinZ = (float)(double)params["ball_spin_z"];
    if (params.has("topspin")) cfg.ballTopspin = (float)(double)params["topspin"];
    else if (params.has("ball_topspin")) cfg.ballTopspin = (float)(double)params["ball_topspin"];
    if (params.has("is_free_kick")) cfg.isFreeKick = (bool)params["is_free_kick"];
    if (params.has("in_flight_recheck")) cfg.inFlightRecheck = (bool)params["in_flight_recheck"];
    if (params.has("skip_approach")) cfg.skipApproach = (bool)params["skip_approach"];
    if (params.has("keeper_vel")) cfg.keeperVel = read_vec3("keeper_vel", blunted::Vector3(0.0f));
    if (params.has("shooter_telegraphed")) cfg.shooterTelegraphed = (bool)params["shooter_telegraphed"];
    if (params.has("wall_center")) cfg.wallCenter = read_vec3("wall_center", blunted::Vector3(0.0f));
    if (params.has("wall_half_width")) cfg.wallHalfWidth = (float)(double)params["wall_half_width"];
    if (params.has("wall_points")) {
        const Array pts = params["wall_points"];
        if (pts.size() > 0) {
            float min_x = 1e9f, max_x = -1e9f;
            blunted::Vector3 sum(0.0f);
            int cnt = 0;
            for (int i = 0; i < pts.size(); ++i) {
                if (pts[i].get_type() == Variant::VECTOR3) {
                    const Vector3 p = pts[i];
                    sum += blunted::Vector3((float)p.x, (float)p.y, (float)p.z);
                    min_x = std::min(min_x, (float)p.x);
                    max_x = std::max(max_x, (float)p.x);
                    cnt++;
                }
            }
            if (cnt > 0) {
                cfg.wallCenter = sum * (1.0f / (float)cnt);
                cfg.wallHalfWidth = std::max(0.45f, 0.5f * (max_x - min_x) + 0.28f);
            }
        }
    }

    keeper_v2::SavePlan plan;
    const String mode = params.has("mode") ? (String)params["mode"] : String("save");
    if (mode == String("smother")) {
        const blunted::Vector3 att_vel = read_vec3("attacker_vel", ball_vel);
        plan = keeper_v2::KeeperV2Brain::Plan1v1Smother(gk_pos, gk_yaw, ball_pos, att_vel, cfg.gkSkill);
    } else {
        plan = keeper_v2::KeeperV2Brain::Evaluate(gk_pos, gk_yaw, ball_pos, ball_vel, cfg);
    }

    out["valid"] = plan.valid;
    out["archetype"] = (int)plan.archetype;
    out["archetype_name"] = String(keeper_v2::KeeperV2Brain::ArchetypeName(plan.archetype));
    out["clip_id"] = String(plan.clipId.c_str());
    out["dive_sign"] = plan.diveSign;
    out["want_catch"] = plan.wantCatch;
    out["force_two_hands"] = plan.forceTwoHands;
    out["is_ballistic"] = plan.isBallistic;
    out["is_lob"] = plan.isLob;
    out["is_penalty_chip"] = plan.isPenaltyChip;
    out["penalty_guessed_right"] = plan.penaltyGuessedRight;
    out["penalty_exact_band"] = plan.penaltyExactBand;
    out["intercept_pos"] = Vector3(plan.interceptPos.coords[0], plan.interceptPos.coords[1], plan.interceptPos.coords[2]);
    out["commit_target"] = Vector3(plan.commitTarget.coords[0], plan.commitTarget.coords[1], plan.commitTarget.coords[2]);
    out["t_to_impact"] = (double)plan.tArrival;
    out["t_arrival"] = (double)plan.tArrival;
    out["reaction_s"] = (double)plan.reactionS;
    out["approach_dur"] = (double)plan.approachDur;
    out["pushoff_dur"] = (double)plan.pushoffDur;
    out["air_time_to_touch"] = (double)plan.airTimeToTouch;
    out["launch_vel"] = Vector3(plan.launchVel.coords[0], plan.launchVel.coords[1], plan.launchVel.coords[2]);
    out["dive_yaw"] = (double)plan.diveYaw;
    return out;
}

Dictionary GpfRuntimeNode::debug_keeper_v2_clips_summary() const {
    Dictionary out;
    out["bound"] = false;
    out["total"] = 0;
    out["resolved"] = 0;
    out["unresolved"] = Array();
    out["clips"] = Dictionary();
    if (!runtime_ready || !match || !match->GetAnimCollection()) {
        return out;
    }
    keeper_v2::KeeperV2Clips clips;
    const bool bound = clips.BindAnimCollection(*match->GetAnimCollection());
    out["bound"] = bound;
    out["total"] = clips.GetClipCount();
    out["resolved"] = clips.GetResolvedCount();
    Array unresolved;
    for (const std::string &id : clips.GetUnresolvedIds()) {
        unresolved.append(String(id.c_str()));
    }
    out["unresolved"] = unresolved;
    Dictionary cmap;
    for (const std::string &id : clips.GetOrderedIds()) {
        const keeper_v2::KeeperClipEntry *e = clips.FindEntry(id);
        if (!e) continue;
        Dictionary rec;
        rec["anim_id"] = e->animId;
        rec["anim_id_mirror"] = e->animIdMirror;
        rec["frame_count"] = e->frameCount;
        rec["mirror"] = e->mirror;
        rec["is_mirrored_flag"] = e->anim ? e->anim->IsMirrored() : false;
        rec["half_cycle"] = e->halfCycle;
        rec["touch"] = e->touch;
        rec["landing"] = e->landing;
        rec["getup"] = e->getup;
        // Smoke-sample mid-frame to ensure sub-frame interpolation returns finite values
        const keeper_v2::KeeperPose sample = clips.SamplePoseLocal(id, (float)e->frameCount * 0.5f);
        bool finite = true;
        for (int b = 0; b < keeper_v2::kBoneCount; ++b) {
            const blunted::Vector3 &p = sample.bones[b].pos;
            const blunted::Quaternion &q = sample.bones[b].rot;
            if (!std::isfinite(p.coords[0]) || !std::isfinite(p.coords[1]) || !std::isfinite(p.coords[2]) ||
                !std::isfinite(q.elements[0]) || !std::isfinite(q.elements[1]) ||
                !std::isfinite(q.elements[2]) || !std::isfinite(q.elements[3])) {
                finite = false;
                break;
            }
        }
        rec["sample_finite"] = finite;
        cmap[String(id.c_str())] = rec;
    }
    out["clips"] = cmap;
    return out;
}

void GpfRuntimeNode::set_cpp_keeper_v2_enabled(bool enabled) {
    if (!match) return;
    match->SetCppKeeperV2Enabled(enabled);
}

bool GpfRuntimeNode::is_cpp_keeper_v2_enabled() const {
    return match ? match->IsCppKeeperV2Enabled() : false;
}

void GpfRuntimeNode::set_lab_net_enabled(bool enabled) {
    if (!match) {
        return;
    }
    match->SetLabNetEnabled(enabled);
}

void GpfRuntimeNode::reset_lab_net() {
    if (!match) {
        return;
    }
    match->ResetLabNet();
}

Dictionary GpfRuntimeNode::get_lab_net_layout() const {
    Dictionary layout;
    if (!match || !match->GetLabBoxNet().IsBuilt()) {
        return layout;
    }
    const boxnet::BoxNetSim &net = match->GetLabBoxNet();
    layout["width"] = net.WidthDiv();
    layout["height"] = net.HeightDiv();
    layout["depth"] = net.DepthDiv();
    return layout;
}

Dictionary GpfRuntimeNode::get_lab_net_mesh() const {
    Dictionary out;
    if (!match || !match->GetLabBoxNet().IsBuilt()) {
        return out;
    }
    const boxnet::BoxNetSim &net = match->GetLabBoxNet();
    std::vector<blunted::Vector3> posLocal;
    std::vector<blunted::Vector3> normLocal;
    net.ComputeRenderMesh(posLocal, normLocal);

    PackedVector3Array positions;
    PackedVector3Array normals;
    const int count = (int)posLocal.size();
    positions.resize(count);
    normals.resize(count);
    for (int i = 0; i < count; ++i) {
        positions[i] = to_godot(posLocal[i]);
        normals[i] = to_godot(normLocal[i]);
    }
    out["positions"] = positions;
    out["normals"] = normals;
    out["max_disp"] = net.MaxDisplacementFromEquilibrium();
    out["headline_sag"] = net.CenterHeadlineSag();
    out["ball_inside"] = net.IsBallInsideGoal();
    return out;
}

void GpfRuntimeNode::set_lab_net_capsules(const Array &capsules) {
    if (!match) {
        return;
    }
    std::vector<boxnet::Capsule> caps;
    caps.reserve((size_t)capsules.size());
    for (int i = 0; i < capsules.size(); ++i) {
        if (capsules[i].get_type() != Variant::DICTIONARY) {
            continue;
        }
        Dictionary d = capsules[i];
        const Vector3 a = d.get("a", Vector3());
        const Vector3 b = d.get("b", Vector3());
        const float r = (float)d.get("r", 0.25f);
        boxnet::Capsule c;
        c.a = blunted::Vector3(a.x, a.y, a.z);
        c.b = blunted::Vector3(b.x, b.y, b.z);
        c.radius = r;
        caps.push_back(c);
    }
    match->SetLabNetCapsules(caps);
}

Dictionary GpfRuntimeNode::step_lab_net_external(const Vector3 &ball_pos_local,
                                                 const Vector3 &ball_vel_local,
                                                 bool ball_active,
                                                 float dt) {
    Dictionary out;
    if (!match) {
        out["pos"] = ball_pos_local;
        out["vel"] = ball_vel_local;
        out["touched"] = false;
        out["max_impact"] = 0.0f;
        return out;
    }
    if (!match->IsLabNetEnabled()) {
        match->SetLabNetEnabled(true);
    }
    const blunted::Vector3 bPos(ball_pos_local.x, ball_pos_local.y, ball_pos_local.z);
    const blunted::Vector3 bVel(ball_vel_local.x, ball_vel_local.y, ball_vel_local.z);
    match->SetGoalBoxNetSleeping(1, false);
    const boxnet::StepResult res = match->GetLabBoxNet().StepCoupled(
        bPos, bVel, ball_active, dt, match->GetLabNetCapsules());
    out["pos"] = to_godot(res.ballPos);
    out["vel"] = to_godot(res.ballVel);
    out["touched"] = res.touchedNet;
    out["max_impact"] = res.maxImpactSpeed;
    return out;
}

Dictionary GpfRuntimeNode::generate_pitch_maps(int width, int height, const Ref<Image> &grass,
        const Ref<Image> &overlay) const {
    return ProceduralPitch::generate_maps(width, height, grass, overlay);
}

Dictionary GpfRuntimeNode::get_player_pose(int player_id) const {
    return build_player(player_id);
}

void GpfRuntimeNode::set_button(int index, bool pressed) {
    if (index < 0 || index >= e_ButtonFunction_Size) {
        return;
    }
    UserEventManager::GetInstance().SetKeyboardState(defaultKeyIDs[index], pressed);
}

void GpfRuntimeNode::set_move(double x, double y) {
    const double threshold = 0.3;
    set_button(e_ButtonFunction_Left, x < -threshold);
    set_button(e_ButtonFunction_Right, x > threshold);
    set_button(e_ButtonFunction_Up, y > threshold);
    set_button(e_ButtonFunction_Down, y < -threshold);
}

void GpfRuntimeNode::set_keyboard_direction_override(bool enabled, const Vector2 &dir) {
    if (!runtime_ready) {
        return;
    }
    const std::vector<IHIDevice *> &devices = GetControllers();
    for (size_t i = 0; i < devices.size(); ++i) {
        if (devices[i]->GetDeviceType() != e_HIDeviceType_Keyboard) {
            continue;
        }
        HIDKeyboard *kb = static_cast<HIDKeyboard *>(devices[i]);
        kb->SetDirectionOverride(enabled, blunted::Vector3((float)dir.x, (float)dir.y, 0.0f));
    }
}

int GpfRuntimeNode::register_gamepad(int godot_device_id) {
    if (!runtime_ready) {
        last_error = "register_gamepad called before the runtime started";
        UtilityFunctions::printerr(last_error);
        return -1;
    }
    if (godot_device_id < 0) {
        last_error = "invalid Godot gamepad device id";
        return -1;
    }
    const std::map<int, int>::const_iterator found = gamepad_virtual_ids.find(godot_device_id);
    if (found != gamepad_virtual_ids.end()) {
        return found->second;
    }

    // Register a virtual gamepad directly in UserEventManager and sync HIDGamepad wrappers.
    const blunted::GpfJoystickId virtual_id =
        UserEventManager::GetInstance().RegisterVirtualGamepad("OpenFootball Shell Gamepad");
    if (virtual_id == 0) {
        last_error = "RegisterVirtualGamepad failed: maximum gamepad slots reached";
        UtilityFunctions::printerr(last_error);
        return -1;
    }
    gamepad_virtual_ids[godot_device_id] = (int)virtual_id;
    RefreshGamepads();
    return (int)virtual_id;
}

void GpfRuntimeNode::set_controller_setup(const Array &setup) {
    shell_controllers.clear();
    for (int i = 0; i < setup.size(); ++i) {
        const Variant &item = setup[i];
        if (item.get_type() != Variant::DICTIONARY) {
            continue;
        }
        const Dictionary entry = item;
        int side = (int)value_or(entry, "side", -1);
        if (side == 0) {
            continue;
        }
        side = side > 0 ? 1 : -1;

        ShellController controller;
        controller.side = side;
        const String kind = (String)value_or(entry, "kind", "keyboard");
        const int handle = (int)value_or(entry, "slot", -1);
        bool known_virtual_gamepad = false;
        for (std::map<int, int>::const_iterator it = gamepad_virtual_ids.begin();
                it != gamepad_virtual_ids.end(); ++it) {
            if (it->second == handle) {
                known_virtual_gamepad = true;
                break;
            }
        }
        if (kind == String("gamepad") && handle > 0 && known_virtual_gamepad) {
            controller.keyboard = false;
            controller.slot = handle;
            controller.stable_id = (unsigned int)handle;
        }
        shell_controllers.push_back(controller);
    }
}

Array GpfRuntimeNode::get_controller_setup() const {
    Array result;
    for (size_t i = 0; i < shell_controllers.size(); ++i) {
        const ShellController &entry = shell_controllers[i];
        Dictionary item;
        item["side"] = entry.side;
        item["kind"] = entry.keyboard ? String("keyboard") : String("gamepad");
        item["slot"] = entry.slot;
        item["stable_id"] = (int)entry.stable_id;
        result.append(item);
    }
    return result;
}

void GpfRuntimeNode::set_gamepad_button(int slot, int button, bool pressed) {
    if (!runtime_ready || slot <= 0 || button < 0 || button >= blunted::GPF_GAMEPAD_BUTTON_COUNT) {
        return;
    }
    UserEventManager::GetInstance().SetJoyButtonStateById((blunted::GpfJoystickId)slot, button, pressed);
}

void GpfRuntimeNode::set_gamepad_axis(int slot, int axis, double value) {
    if (!runtime_ready || slot <= 0 || axis < 0 || axis >= blunted::GPF_GAMEPAD_AXIS_COUNT) {
        return;
    }
    UserEventManager::GetInstance().SetJoyAxisStateById((blunted::GpfJoystickId)slot, axis, (float)value);
}

void GpfRuntimeNode::debug_set_ball(const Vector3 &position, const Vector3 &momentum) {
    if (!runtime_ready || !match) {
        return;
    }
    match->SetBallRetainer(nullptr);
    Ball *ball = match->GetBall();
    ball->SetPosition(blunted::Vector3((float)position.x, (float)position.y, (float)position.z));
    ball->SetMomentum(blunted::Vector3((float)momentum.x, (float)momentum.y, (float)momentum.z));
    match->UpdateLatestMentalImageBallPredictions();
}

void GpfRuntimeNode::debug_set_last_touch_team(int team_id) {
    if (!runtime_ready || !match || team_id < 0 || team_id > 1) {
        return;
    }
    match->SetLastTouchTeamID(team_id);
}

void GpfRuntimeNode::debug_spam_message(const String &text, int time_ms) {
    if (!runtime_ready || !match) {
        return;
    }
    match->SpamMessage(text.utf8().get_data(), time_ms);
}

void GpfRuntimeNode::debug_give_yellow_card(int team_id, bool prefer_goalie) {
    if (!runtime_ready || !match || team_id < 0 || team_id > 1) {
        return;
    }
    Team *team = match->GetTeam(team_id);
    if (!team) {
        return;
    }
    std::vector<Player *> players;
    match->GetActiveTeamPlayers(team_id, players);
    Player *goalie = team->GetGoalie();
    for (size_t i = 0; i < players.size(); ++i) {
        if (!players[i] || !players[i]->GetPlayerData()) {
            continue;
        }
        if ((players[i] == goalie) != prefer_goalie) {
            continue;
        }
        players[i]->GiveYellowCard(match->GetActualTime_ms());
        return;
    }
}

void GpfRuntimeNode::debug_give_red_card(int team_id, bool prefer_goalie) {
    if (!runtime_ready || !match || team_id < 0 || team_id > 1) {
        return;
    }
    Team *team = match->GetTeam(team_id);
    if (!team) {
        return;
    }
    std::vector<Player *> players;
    match->GetActiveTeamPlayers(team_id, players);
    Player *goalie = team->GetGoalie();
    for (size_t i = 0; i < players.size(); ++i) {
        if (!players[i] || !players[i]->GetPlayerData()) {
            continue;
        }
        if ((players[i] == goalie) != prefer_goalie) {
            continue;
        }
        players[i]->GiveRedCard(match->GetActualTime_ms());
        return;
    }
}

void GpfRuntimeNode::debug_simulate_touch(int team_id, int player_slot, int touch_type) {
    if (!runtime_ready || !match || team_id < 0 || team_id > 1) {
        return;
    }
    Team *team = match->GetTeam(team_id);
    if (!team) {
        return;
    }
    const std::vector<Player *> &all = team->GetAllPlayers();
    if (player_slot < 0 || player_slot >= (int)all.size() || !all[player_slot]) {
        return;
    }
    team->SetLastTouchPlayer(all[player_slot], (e_TouchType)touch_type);
}

Dictionary GpfRuntimeNode::get_match_report() const {
    Dictionary result;
    if (!runtime_ready || !match) {
        return result;
    }
    const int score0 = match->GetScore(0);
    const int score1 = match->GetScore(1);
    const bool had_et = match->WasExtraTimePlayed();
    const int score90_0 = match->HasScoreAt90Recorded() ? match->GetScoreAt90(0) : score0;
    const int score90_1 = match->HasScoreAt90Recorded() ? match->GetScoreAt90(1) : score1;
    const bool had_shootout = match->IsShootoutActive() ||
                              match->GetShootoutKickCount(0) > 0 ||
                              match->GetShootoutKickCount(1) > 0;
    const e_MatchPhase phase = match->GetMatchPhase();
    const int ended_minute = (phase == e_MatchPhase_Penalties)
        ? (had_et ? 120 : 90)
        : std::clamp((int)(match->GetMatchTime_ms() / 60000) + 1, 1, 120);

    result["score0"] = score0;
    result["score1"] = score1;
    result["score90_0"] = score90_0;
    result["score90_1"] = score90_1;
    result["had_extra_time"] = had_et;
    result["et_score0"] = had_et ? (score0 - score90_0) : 0;
    result["et_score1"] = had_et ? (score1 - score90_1) : 0;
    result["had_shootout"] = had_shootout;
    result["shootout_score0"] = match->GetShootoutScore(0);
    result["shootout_score1"] = match->GetShootoutScore(1);
    result["match_phase"] = (int)phase;
    result["ended_minute"] = ended_minute;

    for (int t = 0; t < 2; ++t) {
        Array starters;
        const std::vector<int> &ids = match->GetStartingDbIds(t);
        for (size_t i = 0; i < ids.size(); ++i) {
            starters.append(ids[i]);
        }
        result[t == 0 ? "starters0" : "starters1"] = starters;
    }

    Array goals;
    const std::vector<GoalRecord> &grecords = match->GetGoalRecords();
    for (size_t i = 0; i < grecords.size(); ++i) {
        Dictionary g;
        g["team"] = grecords[i].teamId;
        g["scorer_id"] = grecords[i].scorerDbId;
        g["assist_id"] = grecords[i].assistDbId;
        g["minute"] = grecords[i].minute;
        g["penalty"] = grecords[i].penalty;
        g["own_goal"] = grecords[i].ownGoal;
        g["extra_time"] = grecords[i].extraTime;
        goals.append(g);
    }
    result["goals"] = goals;

    Array cards;
    const std::vector<CardRecord> &crecords = match->GetCardRecords();
    for (size_t i = 0; i < crecords.size(); ++i) {
        Dictionary c;
        c["team"] = crecords[i].teamId;
        c["player_id"] = crecords[i].playerDbId;
        c["minute"] = crecords[i].minute;
        c["kind"] = String(crecords[i].kind.c_str());
        cards.append(c);
    }
    result["cards"] = cards;

    Array subs;
    const std::vector<SubRecord> &srecords = match->GetSubRecords();
    for (size_t i = 0; i < srecords.size(); ++i) {
        Dictionary s;
        s["team"] = srecords[i].teamId;
        s["out_id"] = srecords[i].outDbId;
        s["in_id"] = srecords[i].inDbId;
        s["minute"] = srecords[i].minute;
        subs.append(s);
    }
    result["subs"] = subs;

    Dictionary fatigue;
    for (int t = 0; t < 2; ++t) {
        Team *team = match->GetTeam(t);
        if (!team) continue;
        const std::vector<Player *> &all = team->GetAllPlayers();
        for (size_t i = 0; i < all.size(); ++i) {
            Player *p = all[i];
            if (!p || !p->GetPlayerData()) continue;
            const int pct = std::clamp((int)std::lround(p->GetFatigueFactorInv() * 100.0f), 0, 100);
            fatigue[p->GetPlayerData()->GetDatabaseID()] = pct;
        }
    }
    result["fatigue"] = fatigue;
    return result;
}

void GpfRuntimeNode::debug_force_set_piece(int set_piece_type, int team_id) {
    if (!runtime_ready || !match || team_id < 0 || team_id > 1) {
        return;
    }
    if (!match->IsInPlay() || match->IsInSetPiece()) {
        return;
    }
    const e_SetPiece type = (e_SetPiece)set_piece_type;
    if (type == e_SetPiece_None) {
        return;
    }

    Team *team = match->GetTeam(team_id);
    const float side = (float)team->GetSide();
    blunted::Vector3 restart(0.0f);
    switch (type) {
    case e_SetPiece_Penalty:
        restart = blunted::Vector3(-side * (pitchHalfW - 11.0f), 0.0f, 0.0f);
        break;
    case e_SetPiece_FreeKick:
        restart = match->GetBall()->Predict(0).Get2D();
        break;
    case e_SetPiece_Corner: {
        const float y = match->GetBall()->Predict(0).coords[1];
        restart = blunted::Vector3(-side * pitchHalfW, y > 0 ? pitchHalfH : -pitchHalfH, 0.0f);
        break;
    }
    case e_SetPiece_GoalKick:
        restart = blunted::Vector3(side * (pitchHalfW - 5.5f), 0.0f, 0.0f);
        break;
    case e_SetPiece_KickOff:
        restart = blunted::Vector3(0.0f);
        break;
    case e_SetPiece_ThrowIn: {
        const blunted::Vector3 ballPos = match->GetBall()->Predict(0).Get2D();
        float x = ballPos.coords[0];
        if (x < -pitchHalfW + 1.0f) x = -pitchHalfW + 1.0f;
        if (x > pitchHalfW - 1.0f) x = pitchHalfW - 1.0f;
        restart = blunted::Vector3(x, ballPos.coords[1] >= 0.0f ? pitchHalfH : -pitchHalfH, 0.0f);
        break;
    }
    default:
        break;
    }
    match->GetReferee()->DebugForceSetPiece(type, team_id, restart);
}

void GpfRuntimeNode::debug_force_shootout() {
    if (!runtime_ready || !match) {
        return;
    }
    park_opponents = false;
    match->StartShootout(false);
}

Array GpfRuntimeNode::get_shootout_order(int team_id) {
    Array result;
    if (!runtime_ready || !match || team_id < 0 || team_id > 1) {
        return result;
    }
    match->PrepareShootoutOrder(team_id);
    const std::vector<Player *> &order = match->GetShootoutOrder(team_id);
    Team *team = match->GetTeam(team_id);
    for (unsigned int i = 0; i < order.size(); ++i) {
        Player *player = order[i];
        if (!player) continue;
        PlayerData *data = player->GetPlayerData();
        const float penalty_skill = match->GetShootoutPenaltySkill(player);
        Dictionary entry;
        entry["id"] = player->GetID();
        entry["name"] = String::utf8(data->GetLastName().c_str());
        entry["rating"] = (int)(data->GetRaw().baseStat * 100.0f + 0.5f);
        entry["penalty"] = (int)(penalty_skill * 100.0f + 0.5f);
        entry["calmness"] = (int)(data->GetStat("mental_calmness") * 100.0f + 0.5f);
        entry["goalkeeper"] = team && player == team->GetGoalie();
        result.append(entry);
    }
    return result;
}

bool GpfRuntimeNode::set_shootout_order(int team_id, Array player_ids) {
    if (!runtime_ready || !match || team_id < 0 || team_id > 1) {
        return false;
    }
    std::vector<int> ids;
    for (int i = 0; i < player_ids.size(); ++i) {
        ids.push_back((int)player_ids[i]);
    }
    return match->SetShootoutOrder(team_id, ids);
}

void GpfRuntimeNode::set_shootout_order_pending(bool pending) {
    if (!runtime_ready || !match) {
        return;
    }
    match->SetShootoutOrderPending(pending);
}

void GpfRuntimeNode::send_shootout_order(int team_id, Array player_ids, bool ready) {
    if (!net_client || team_id < 0 || team_id > 1) {
        return;
    }
    NetShootoutOrder order;
    order.team = team_id;
    order.ready = ready;
    for (int i = 0; i < player_ids.size(); ++i) {
        order.ids.push_back((int)player_ids[i]);
    }
    if (ready && order.ids.empty()) {
        return;
    }
    net_client->SendShootoutOrder(order);
}

bool GpfRuntimeNode::is_shootout_order_prepared(int team_id) const {
    return match && match->IsShootoutOrderPrepared(team_id);
}

void GpfRuntimeNode::set_shootout_order_prepared(int team_id, bool prepared) {
    if (!match) {
        return;
    }
    match->SetShootoutOrderPrepared(team_id, prepared);
}

bool GpfRuntimeNode::start_shootout() {
    if (!runtime_ready || !match || game_over_seen) {
        return false;
    }
    // Chosen from the end-of-90 break: the original whistle has already stopped
    // play, so the series must be allowed from stopped play and the break latch
    // (and its pause) released first.
    phase_break_pending = false;
    phase_break_next_phase = 0;
    park_opponents = false;
    match->SetPhaseBreak(false);
    match->Pause(false);
    match->StartShootout(true);
    return match->IsShootoutActive();
}

void GpfRuntimeNode::debug_force_phase_break(int next_phase) {
    if (!runtime_ready || !match || game_over_seen) {
        return;
    }
    phase_break_pending = true;
    phase_break_next_phase = next_phase;
}

void GpfRuntimeNode::debug_park_shootout_order() {
    if (!runtime_ready || !match || game_over_seen) {
        return;
    }
    match->SetShootoutOrderPending(true);
    match->Pause(true);
}

void GpfRuntimeNode::debug_force_game_over() {
    if (!runtime_ready || !match) {
        return;
    }
    game_over_seen = true;
    match->GameOver();
    match->Pause(true);
}

int GpfRuntimeNode::debug_get_iterations() {
    return match ? (int)match->GetIterations() : 0;
}

bool GpfRuntimeNode::debug_skip_to_period_end() {
    if (!runtime_ready || !match || game_over_seen || replay_active) {
        return false;
    }
    if (match->GetPause() || match->IsShootoutActive() || match->IsInSetPiece() ||
        match->IsGoalScored() || !match->IsInPlay()) {
        return false;
    }
    unsigned long target = 0;
    switch (match->GetMatchPhase()) {
    case e_MatchPhase_1stHalf: target = 2700000; break;
    case e_MatchPhase_2ndHalf: target = 5400000; break;
    case e_MatchPhase_1stExtraTime: target = 6300000; break;
    case e_MatchPhase_2ndExtraTime: target = 7200000; break;
    default: return false;
    }
    if (match->GetMatchTime_ms() <= target) {
        match->SetMatchTime_ms(target + 1);
    }
    // The referee only ends a period while the ball is near the middle line, so
    // put it on the centre spot: the whistle then fires on the next tick (and
    // its own kickoff buffer resets the ball anyway).
    match->SetBallRetainer(nullptr);
    match->GetBall()->SetPosition(blunted::Vector3(0.0f, 0.0f, 0.0f));
    match->GetBall()->SetMomentum(blunted::Vector3(0.0f, 0.0f, 0.0f));
    match->UpdateLatestMentalImageBallPredictions();
    return true;
}

String GpfRuntimeNode::debug_get_animation_hash() const {
    return String(NetGetAnimationHash().c_str());
}

PackedByteArray GpfRuntimeNode::debug_capture_snapshot_bytes() const {
    PackedByteArray out;
    if (!runtime_ready || !match) return out;
    NetBuffer buf;
    match->CaptureRemoteSnapshot(buf);
    const std::vector<uint8_t> &raw = buf.Data();
    out.resize((int64_t)raw.size());
    if (!raw.empty()) {
        std::memcpy(out.ptrw(), raw.data(), raw.size());
    }
    return out;
}

bool GpfRuntimeNode::debug_apply_remote_snapshot_bytes(const PackedByteArray &bytes) {
    if (!runtime_ready || !match || bytes.is_empty()) return false;
    match->SetRemotePresentation(true);
    if (!match->HasRemoteAnimTable() && match->GetAnims()) {
        const std::vector<blunted::Animation*> &anims = match->GetAnims()->GetAnimations();
        std::vector<std::string> names;
        names.reserve(anims.size());
        for (blunted::Animation *a : anims) {
            names.push_back(a ? a->GetName() : std::string());
        }
        match->ResolveRemoteAnimTable(names);
    }
    NetBuffer buf;
    buf.Data().resize((size_t)bytes.size());
    std::memcpy(buf.Data().data(), bytes.ptr(), (size_t)bytes.size());
    buf.ResetRead();
    match->ApplyRemoteSnapshot(buf);
    const unsigned long t_ms = match->GetActualTime_ms();
    match->SetPresentationClock(true, t_ms, t_ms);
    match->PreparePutBuffers();
    match->FetchPutBuffers();
    match->Put();
    return true;
}

// Module-shutdown hook (register_types.cpp): stop the original runtime once at
// process teardown. Never call this from the node: the runtime is one-shot and
// a rematch reuses it.
void open_football_shutdown_runtime() {
    if (!g_gpf_runtime_initialized || g_gpf_runtime_shutdown) {
        return;
    }
    g_gpf_runtime_shutdown = true;
    // Follow the original src/main.cpp exit order: release the game-context
    // globals (a live Match included) while the managers and systems their
    // destructors reach into are still alive. Releasing them later, during CRT
    // teardown after blunted::Exit(), faults when a match was left running.
    gameTask.reset();  // GameTask::Exit() stops the match
    sessionState.reset();
    if (greenPilon) { greenPilon->Exit(); greenPilon.reset(); }
    if (bluePilon) { bluePilon->Exit(); bluePilon.reset(); }
    if (yellowPilon) { yellowPilon->Exit(); yellowPilon.reset(); }
    if (redPilon) { redPilon->Exit(); redPilon.reset(); }
    if (smallDebugCircle1) { smallDebugCircle1->Exit(); smallDebugCircle1.reset(); }
    if (smallDebugCircle2) { smallDebugCircle2->Exit(); smallDebugCircle2.reset(); }
    if (largeDebugCircle) { largeDebugCircle->Exit(); largeDebugCircle.reset(); }
    scene2D.reset();
    scene3D.reset();
    ShutdownGameContext();  // controllers, config, db
    // Canonical teardown: scene/resource/task/system managers, then the worker,
    // renderer and audio threads are joined and TTF/SDL quit. It sleeps 1 s
    // before destroying the environment manager; acceptable once, at exit.
    blunted::Exit();
    open_football::clear_godot_vfs();
    blunted::AudioSystem::SetCustomRendererFactory(nullptr);
    GodotAudioBridge::clear();
}
