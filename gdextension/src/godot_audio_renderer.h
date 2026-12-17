#pragma once

#include "systems/audio/rendering/interface_audiorenderer.hpp"

#include <cstdint>
#include <vector>

// Thread-safe bridge between GameplayFootball's C++ AudioRenderer thread and
// Godot's main-thread AudioServer (via AudioStreamPlayer children on
// GpfRuntimeNode). Replacing OpenAL with this renderer routes match audio
// through the same system audio output device and Master bus as the menu music
// and UI sounds, so headphone hot-plugging and Windows default device changes
// work uniformly for the whole game.

struct GodotAudioCommand {
    enum class Type {
        Create,
        Delete,
        Play,
        SetParam,
    };

    Type type = Type::Play;
    int id = -1;
    std::vector<uint8_t> pcm;
    int channels = 0;
    int bits = 0;
    unsigned int frequency = 0;
    blunted::e_AudioRenderer_SourceParameter param = blunted::e_AudioRenderer_SourceParameter_Gain;
    float value = 0.0f;
};

class GodotAudioBridge {
public:
    static void push(GodotAudioCommand &&cmd);
    static std::vector<GodotAudioCommand> drain();
    static void clear();
};

blunted::AudioRenderer *create_godot_audio_renderer();
