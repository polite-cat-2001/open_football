#include "godot_audio_renderer.h"

#include "base/log.hpp"
#include "base/utils.hpp"
#include "types/command.hpp"

#include <cstring>
#include <mutex>

namespace {

std::mutex g_audio_queue_mutex;
std::vector<GodotAudioCommand> g_audio_queue;

class GodotAudioRenderer : public blunted::AudioRenderer {
public:
    GodotAudioRenderer() : next_id(1) {}
    ~GodotAudioRenderer() override = default;

    bool CreateContext() override {
        return true;
    }

    void Exit() override {
        GodotAudioBridge::clear();
    }

    int CreateAudioSoundBuffer(const blunted::WavData *wavData) override {
        if (!wavData || !wavData->data || wavData->size <= 0) {
            blunted::Log(blunted::e_Error, "GodotAudioRenderer", "CreateAudioSoundBuffer", "Empty WavData");
            return -1;
        }
        if ((wavData->bits != 8 && wavData->bits != 16) ||
            (wavData->channels != 1 && wavData->channels != 2)) {
            blunted::Log(blunted::e_FatalError, "GodotAudioRenderer", "CreateAudioSoundBuffer", "Incompatible format");
            return -1;
        }

        const int id = next_id++;
        GodotAudioCommand cmd;
        cmd.type = GodotAudioCommand::Type::Create;
        cmd.id = id;
        cmd.channels = wavData->channels;
        cmd.bits = wavData->bits;
        cmd.frequency = wavData->frequency;
        cmd.pcm.resize(static_cast<size_t>(wavData->size));
        if (wavData->bits == 8) {
            // Standard WAV 8-bit PCM is unsigned [0..255]; Godot's
            // AudioStreamWAV::FORMAT_8_BITS expects signed [-128..127].
            for (int i = 0; i < wavData->size; ++i) {
                cmd.pcm[static_cast<size_t>(i)] = static_cast<uint8_t>(wavData->data[i] ^ 0x80u);
            }
        } else {
            std::memcpy(cmd.pcm.data(), wavData->data, static_cast<size_t>(wavData->size));
        }

        GodotAudioBridge::push(std::move(cmd));
        return id;
    }

    void DeleteAudioSoundBuffer(int audioSoundBufferID) override {
        GodotAudioCommand cmd;
        cmd.type = GodotAudioCommand::Type::Delete;
        cmd.id = audioSoundBufferID;
        GodotAudioBridge::push(std::move(cmd));
    }

    void PlayAudioSoundBuffer(int audioSoundBufferID) override {
        GodotAudioCommand cmd;
        cmd.type = GodotAudioCommand::Type::Play;
        cmd.id = audioSoundBufferID;
        GodotAudioBridge::push(std::move(cmd));
    }

    void SetListenerParameters(const blunted::Vector3 & /*position*/,
                               const blunted::Vector3 & /*velocity*/,
                               const blunted::Quaternion & /*orientation*/) override {
        // Original GameplayFootball places all match sounds at (0,0,0) with a
        // static listener at (0,0,0); no 3D spatialization is used.
    }

    void SetSourceParameter(int audioSoundBufferID,
                            blunted::e_AudioRenderer_SourceParameter parameter,
                            float value) override {
        GodotAudioCommand cmd;
        cmd.type = GodotAudioCommand::Type::SetParam;
        cmd.id = audioSoundBufferID;
        cmd.param = parameter;
        cmd.value = value;
        GodotAudioBridge::push(std::move(cmd));
    }

    void operator()() override {
        blunted::Log(blunted::e_Notice, "GodotAudioRenderer", "operator()()", "Starting GodotAudioRenderer thread");

        bool quit = false;
        while (!quit) {
            blunted::IntrusivePtr<blunted::Command> message = messageQueue.WaitForMessage();
            if (!message->Handle(this)) {
                quit = true;
            }
            message.reset();
        }

        Exit();

        blunted::Log(blunted::e_Notice, "GodotAudioRenderer", "operator()()", "Shutting down GodotAudioRenderer thread");

        if (messageQueue.GetPending() > 0) {
            blunted::Log(blunted::e_Error, "GodotAudioRenderer", "operator()()",
                         blunted::int_to_str(messageQueue.GetPending()) + " messages left on quit!");
        }
    }

private:
    int next_id;
};

} // namespace

void GodotAudioBridge::push(GodotAudioCommand &&cmd) {
    std::lock_guard<std::mutex> lock(g_audio_queue_mutex);
    if (cmd.type == GodotAudioCommand::Type::SetParam && !g_audio_queue.empty()) {
        // Coalesce consecutive parameter updates for the same voice/param while
        // preserving exact ordering relative to Create / Play / Delete.
        GodotAudioCommand &tail = g_audio_queue.back();
        if (tail.type == GodotAudioCommand::Type::SetParam &&
            tail.id == cmd.id &&
            tail.param == cmd.param) {
            tail.value = cmd.value;
            return;
        }
    }
    g_audio_queue.push_back(std::move(cmd));
}

std::vector<GodotAudioCommand> GodotAudioBridge::drain() {
    std::lock_guard<std::mutex> lock(g_audio_queue_mutex);
    std::vector<GodotAudioCommand> out;
    out.swap(g_audio_queue);
    return out;
}

void GodotAudioBridge::clear() {
    std::lock_guard<std::mutex> lock(g_audio_queue_mutex);
    g_audio_queue.clear();
}

blunted::AudioRenderer *create_godot_audio_renderer() {
    return new GodotAudioRenderer();
}
