#pragma once

#include <godot_cpp/classes/audio_stream_wav.hpp>
#include <godot_cpp/classes/image.hpp>
#include <godot_cpp/classes/node3d.hpp>
#include <godot_cpp/variant/array.hpp>
#include <godot_cpp/variant/dictionary.hpp>
#include <godot_cpp/variant/packed_int32_array.hpp>
#include <godot_cpp/variant/packed_vector3_array.hpp>
#include <godot_cpp/variant/string.hpp>
#include <godot_cpp/variant/vector3.hpp>

#include <memory>

#include <atomic>
#include <map>
#include <thread>
#include <vector>

#include "data/matchdata.hpp"
#include "data/teamdata.hpp"

class Match;
class MatchData;
class Player;
class NetServer;
class NetClient;

namespace godot {

class GpfRuntimeNode : public Node3D {
    GDCLASS(GpfRuntimeNode, Node3D)

private:
    bool runtime_ready = false;
    bool runtime_failed = false;
    bool manual_step = false;
    // Menu/LAN sessions start the runtime without a match: the lobby needs the
    // original MenuTask/NetServer before a package exists.
    bool auto_start_match = true;
    bool game_over_seen = false;
    bool ended_in_regular_time = false;
    bool phase_break_pending = false;
    int phase_break_next_phase = 0;
    bool park_opponents = false;
    bool solo_dribble_mode = false;
    bool solo_arena_mode = false;
    int solo_dribble_player_id = -1;
    int solo_arena_opponent_id = -1;
    double sim_time_scale = 1.0;
    bool replay_active = false;
    bool replay_moment_pending = false;
    int last_match_phase = 0;
    bool human_control = true;
    float match_duration = 1.0f;
    double accumulator_ms = 0.0;
    unsigned long sim_time_ms = 0;
    int seed = 42;
    String data_root;
    String last_error;

    // Shell-built match package (teams, players, final stats, formation). The
    // match is built from this; the C++ side does not read the database.
    bool match_package_ready = false;
    TeamDataRaw match_package[2];
    // Designated team roles (captain / set-piece takers), by starting slot.
    // Parsed from the shell package and applied to MatchData before the match.
    int package_roles[2][6];
    float package_duration = 1.0f;
    float package_difficulty = 0.8f;
    MatchRules package_rules;

    // Shell-owned controller setup. The shell (Godot) enumerates its input devices,
    // registers gamepads here and routes their raw buttons/axes. C++ keeps the
    // mapping from side to device and hands it to the original Match as
    // SideSelection entries. Gamepads are extension-owned SDL virtual joysticks,
    // so the original GameplayFootball checkout stays unmodified.
    struct ShellController {
        int side = -1;              // -1 home, +1 away
        bool keyboard = true;
        int slot = -1;              // SDL virtual joystick id (0 = keyboard)
        unsigned int stable_id = 0; // SideSelection.joystickID (0 = keyboard)
    };
    std::vector<ShellController> shell_controllers;
    std::map<int, int> gamepad_virtual_ids; // Godot device id -> SDL virtual joystick id

    Match *match = nullptr;
    // The original Match constructor (animations, stadium, 22 players) takes
    // ~2 s on the calling thread. The shell starts it on this worker so its
    // loading curtain keeps animating, then polls is_match_building() and calls
    // finish_match_build() (join + finish the bridge side).
    std::thread match_build_thread;
    std::atomic<bool> match_build_finished{false};
    std::atomic<bool> match_build_prepared{false};
    bool match_build_running = false;
    // Pre-match MatchData built from the package so the hub / network game plan
    // can edit lineups, schemes and roles before start_match(). Ownership moves
    // to Match when the match starts; otherwise this node deletes it.
    MatchData *prematch_plan_data = nullptr;
    void ensure_prematch_plan_data();

    // LAN session. The original MenuTask owns the pointers the C++ runtime
    // checks; this node holds the same objects so the Godot shell can drive the
    // lobby before and during a match.
    std::shared_ptr<NetServer> net_server;
    std::shared_ptr<NetClient> net_client;

    // Match audio routed through Godot's AudioServer (AudioStreamPlayer
    // children on this node) instead of OpenAL. Using ObjectIDs avoids raw
    // dangling pointers during scene teardown.
    struct AudioVoice {
        Ref<AudioStreamWAV> stream;
        uint64_t player_id = 0;
        int loop_end_frames = 0;
        float gain = 0.1f;
        float pitch = 1.0f;
        bool loop = false;
    };
    bool using_godot_audio = false;
    std::map<int, AudioVoice> audio_voices;
    void drain_audio_commands();
    void silence_audio_voices();

    bool start_runtime();
    bool start_match_prepare();
    bool start_match_finalize();
    void join_match_build();
    void step_one_tick();
    void put_frame(unsigned long put_time_ms);
    Dictionary build_player(int player_id) const;
    // Host: the team's HumanGamer selection. Thin client: the player the host
    // snapshot marks as owned by this peer (remoteOwnerId).
    bool is_local_human_player(Player *player) const;
    int player_owner_id(Player *player, int team_id) const;
    void apply_controller_setup();

protected:
    static void _bind_methods();

public:
    GpfRuntimeNode();
    ~GpfRuntimeNode();

    void _ready() override;
    void _process(double delta) override;

    void set_data_root(const String &value);
    String get_data_root() const;
    void set_seed(int value);
    int get_seed() const;
    void set_manual_step(bool value);
    bool get_manual_step() const;
    void set_auto_start_match(bool value);
    bool get_auto_start_match() const;
    void set_human_control(bool value);
    bool get_human_control() const;
    void set_match_duration(float value);
    float get_match_duration() const;
    bool is_runtime_ready() const;
    String get_last_error() const;

    void start_runtime_now();
    bool start_match();
    void stop_match();
    bool restart_match();
    // Non-blocking match start: prepare the bridge and build the match on a
    // worker. The shell awaits is_match_building() across frames, then calls
    // finish_match_build() (join + bridge). Never call it while a build is in
    // flight: finish_match_build() or stop_match() first.
    bool start_match_async();
    bool restart_match_async();
    bool is_match_building() const;
    bool finish_match_build();
    bool set_match_package(const Dictionary &package);
    bool has_match_package() const;
    void clear_prematch_plan_data();
    Dictionary get_match_report() const;

    // System settings bridged from the Godot shell (SettingsStore). Gameplay
    // and camera values are read by the original runtime itself; gamepad
    // mapping is written straight onto its HIDGamepad devices.
    void set_gameplay_settings(const Dictionary &values);
    void set_camera_settings(const Dictionary &values);
    void set_gamepad_settings(const Dictionary &values);
    void set_audio_volume(float value);
    // Local in-match side select: rebinds the HumanGamers from the queued
    // controller setup (Match::UpdateControllerSetup).
    void refresh_human_controllers();

    // LAN session (ticket 18). Host/join start the original NetServer/NetClient
    // and install them into MenuTask; the lobby itself is host-authoritative C++.
    bool net_host(int port, const String &name);
    bool net_join(const String &address, int port, const String &name);
    bool net_leave();
    Dictionary net_lobby();
    bool net_set_career_payload(const String &payload_json, int home_team_id, int away_team_id,
                                double difficulty, double duration);
    String net_get_career_payload() const;
    void set_lobby_datapack(const String &datapack_id, const String &datapack_hash, bool host_has_custom_visuals = false);
    bool net_send_match_bundle(const PackedByteArray &bytes);
    Dictionary net_match_bundle_progress() const;
    PackedByteArray net_take_match_bundle();
    bool net_send_catalog_index(const PackedByteArray &bytes);
    Dictionary net_catalog_index_progress() const;
    PackedByteArray net_take_catalog_index();
    // An e_NetLobbyAction type (int) or its name ("set_side", "set_ready", ...).
    bool net_action(const Variant &action_type, int side, int value, int value2);
    // In-match game-plan commit: a flat list of op triples [type, a, b]
    // (e_NetPlanOpType). A client sends it to the host; the host applies its own.
    bool net_commit_plan(int team_id, const PackedInt32Array &ops);
    // Host only: broadcast the lobby's teams, then build and start the match.
    bool net_start();
    // Client only: consume the host's NetMatchSetup; {} when none is pending.
    Dictionary net_take_match_setup();
    // In-match side selection (resume mode, ticket 18): the host flips the
    // mirrored side-select lobby state; a client asks the host for it.
    bool net_side_select_open();
    // Host: apply the chosen sides and resume the paused match.
    bool net_side_select_commit();
    // Host: apply the chosen sides but stay paused; a client asks the host.
    bool net_side_select_cancel();
    bool is_net_active() const;
    bool is_net_host() const;
    bool is_net_client() const;

    int debug_get_scene_object_count() const;
    // Test hook: which device kind the human is actually bound to.
    String debug_human_device() const;
    Array debug_human_state() const;
    void step_fixed(int ticks);
    Dictionary get_snapshot() const;
    PackedInt32Array debug_get_plan_order(int team_id);
    Dictionary get_goal_net_topology() const;
    Dictionary get_goal_net_mesh(int goal) const;
    PackedVector3Array get_goal_net_positions(int goal) const;
    PackedInt32Array get_goal_net_edges() const;
    Dictionary get_goal_net_layout() const;
    void debug_apply_remote_ball_snapshot(const Vector3 &ball_pos, int actual_time_ms);
    Dictionary debug_test_net_fk_input(const Vector3 &direction, int buttons_mask);
    void debug_set_player_stat(int player_id, const String &stat_name, float value);
    Dictionary debug_keeper_v2_evaluate(const Dictionary &params) const;
    Dictionary debug_keeper_v2_clips_summary() const;
    void set_cpp_keeper_v2_enabled(bool enabled);
    bool is_cpp_keeper_v2_enabled() const;
    void set_lab_net_enabled(bool enabled);
    void reset_lab_net();
    Dictionary get_lab_net_layout() const;
    Dictionary get_lab_net_mesh() const;
    void set_lab_net_capsules(const Array &capsules);
    Dictionary step_lab_net_external(const Vector3 &ball_pos_local,
                                     const Vector3 &ball_vel_local,
                                     bool ball_active,
                                     float dt);
    Dictionary generate_pitch_maps(int width, int height, const Ref<Image> &grass, const Ref<Image> &overlay) const;
    Dictionary get_player_pose(int player_id) const;
    Array get_player_ids() const;
    Array debug_get_formation(int team_id) const;
    // Pre-match plan (menu MatchData) for the shell: {order, formation, roles}.
    // Used by the network hub to build the package from the applied plan.
    Dictionary debug_get_plan(int team_id) const;
    int get_human_player_id() const;
    Array get_human_player_ids() const;
    int get_human_team_id() const;
    void select_player(int player_id);
    void start_open_play(int player_id);
    bool toggle_debug_park_opponents();
    void set_solo_dribble_mode(bool enabled, int player_id = -1);
    void set_solo_arena_mode(bool enabled, int player_id = -1);
    void set_solo_arena_duel_mode(bool enabled, int human_player_id = -1, int ai_player_id = -1);
    void set_solo_arena_hold_player(bool hold);
    bool load_arena_extra_anim(const String &abs_path);
    void debug_reset_solo_dribble(const Vector3 &player_pos, const Vector3 &ball_offset);
    void debug_reset_arena_duel(const Vector3 &human_pos, const Vector3 &ai_pos, const Vector3 &ball_offset);
    void debug_start_arena_set_piece(int set_piece_type, const Vector3 &ball_pos);
    void debug_set_player_left_footed(bool left_footed);
    bool debug_is_player_left_footed() const;
    void set_ball_touch_debug(const Dictionary &cfg);
    Dictionary get_ball_touch_debug() const;
    Dictionary get_dribble_debug_info() const;
    void set_penalty_dive_debug(const Dictionary &cfg);
    Dictionary get_penalty_dive_debug() const;
    Dictionary get_penalty_dive_debug_info() const;
    void debug_next_shootout_kick();
    void debug_restart_shootout();
    void set_sim_time_scale(double scale);
    double get_sim_time_scale() const;
    bool begin_phase_break();
    void continue_after_phase_break();
    // LAN break: the host and clients resume by vote; this only drops the
    // bridge's local "break pending" latch once the paused snapshot is gone.
    void clear_phase_break_pending();
    void set_replay_active(bool active);
    void pause_match();
    void resume_match();
    void set_match_difficulty(float difficulty);
    float get_match_difficulty() const;
    // Runtime substitutions (the shell decides, C++ applies at the next restart).
    bool queue_substitution(int team_id, int out_player_id, int in_player_id);
    bool cancel_substitution(int team_id, int out_slot);
    Array get_pending_substitutions() const;
    Array get_substitution_notices() const;
    int get_substitution_notice_counter() const;
    // Full squad of a team in match terms: id, name, display role, pitch
    // position, active/bench/left-pitch and pending substitution marks.
    Dictionary get_squad(int team_id) const;
    // Tactics / roles from the Game Plan screen.
    void apply_tactical_scheme(int team_id, int scheme_index);
    bool set_team_role(int team_id, int role, int slot);
    // Swap two active players' formation entries (roles + positions) without
    // counting as a substitution. Bench order is a shell-only concern.
    bool swap_squad_players(int team_id, int first_player_id, int second_player_id);
    bool is_set_piece_taker_menu_available() const;
    bool is_set_piece_taker_menu_open() const;
    bool open_set_piece_taker_menu();
    void close_set_piece_taker_menu();
    void request_set_piece_taker(int player_id);
    Array get_set_piece_taker_candidates() const;
    int get_tick() const;
    void set_button(int index, bool pressed);
    void set_move(double x, double y);
    void set_keyboard_direction_override(bool enabled, const Vector2 &dir);

    // Shell input devices. `register_gamepad` creates an extension-owned SDL
    // virtual joystick for a Godot joypad id and returns its id (-1 if none).
    // `set_controller_setup` takes entries {side: -1|1, kind: "keyboard"|"gamepad",
    // slot: virtual joystick id}. The setup is applied at the next match
    // start/restart and re-applied on every tick.
    int register_gamepad(int godot_device_id);
    void set_controller_setup(const Array &setup);
    Array get_controller_setup() const;
    void set_gamepad_button(int slot, int button, bool pressed);
    void set_gamepad_axis(int slot, int axis, double value);

    // Debug/test hooks. Positions and momentum are in the original C++ (raw) space:
    // raw X = pitch length, raw Y = pitch width, raw Z = up.
    void debug_set_ball(const Vector3 &position, const Vector3 &momentum);
    void debug_set_last_touch_team(int team_id);
    void debug_give_yellow_card(int team_id, bool prefer_goalie = false);
    void debug_give_red_card(int team_id, bool prefer_goalie = false);
    void debug_simulate_touch(int team_id, int player_slot, int touch_type);
    // Test hook: feed Match::SpamMessage directly. The relay to a thin client
    // is the same one a real goal/referee call uses (snapshot message/counter),
    // without forcing a goal that would leave the match in a kickoff.
    void debug_spam_message(const String &text, int time_ms);
    void debug_force_set_piece(int set_piece_type, int team_id);
    // F3: start the penalty shootout series from a clean play state.
    void debug_force_shootout();
    // Host/P1 penalty order (our extension): the UI reads the current queue,
    // reorders it and starts the series.
    Array get_shootout_order(int team_id);
    bool set_shootout_order(int team_id, Array player_ids);
    // Net client: send its confirmed order for its own team to the host.
    void send_shootout_order(int team_id, Array player_ids, bool ready);
    // Host: the client's order arrived and is applied to its team.
    bool is_shootout_order_prepared(int team_id) const;
    // Host/local: clear the confirmed flag when a side un-readies.
    void set_shootout_order_prepared(int team_id, bool prepared);
    // The host's order screen in the 90' flow: the client follows this flag to
    // its waiting panel (the 120' park sets it in C++ itself).
    void set_shootout_order_pending(bool pending);
    // Shell: start the series from the end-of-90 break screen (stopped play).
    bool start_shootout();
    void debug_force_phase_break(int next_phase);
    // Park the series like the 120' draw does, for the order-screen tests.
    void debug_park_shootout_order();
    void debug_force_game_over();
    // Processed-tick counter: a finished network match must keep ticking so the
    // peers receive the result (see _process/step_one_tick).
    int debug_get_iterations();
    String debug_get_animation_hash() const;
    PackedByteArray debug_capture_snapshot_bytes() const;
    bool debug_apply_remote_snapshot_bytes(const PackedByteArray &bytes);
    // F5: push the clock to the end of the current period so the referee's own
    // whistle ends it (the break latch then opens the period break).
    bool debug_skip_to_period_end();
};

} // namespace godot

// Stops the original Gpf runtime (managers, renderer and worker threads) once,
// when the extension module is uninitialized. Safe when it never started.
void open_football_shutdown_runtime();
