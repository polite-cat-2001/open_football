// written by bastiaan konings schuiling 2008 - 2014
// this work is public domain. the code is undocumented, scruffy, untested, and should generally not be used for anything important.
// i do not offer support, so don't ask. to be used for inspiration :)

#ifndef _HPP_SYSTEMS_AUDIO_SYSTEM
#define _HPP_SYSTEMS_AUDIO_SYSTEM

#include "defines.hpp"

#include "systems/isystem.hpp"
#include "systems/isystemscene.hpp"
#include "systems/audio/rendering/interface_audiorenderer.hpp"

#include "scene/iscene.hpp"

#include "resources/audio_soundbuffer.hpp"

#include "managers/resourcemanager.hpp"

namespace blunted {

  class AudioRenderer;

  using AudioRendererFactory = AudioRenderer *(*)();

  class AudioSystem : public ISystem {

    public:
      AudioSystem();
      virtual ~AudioSystem();

      // Host embeddings (e.g. GDExtension) can supply an AudioRenderer that
      // routes match audio through the host engine's mixer instead of OpenAL.
      static void SetCustomRendererFactory(AudioRendererFactory factory);

      virtual void Initialize(const Properties &config);
      virtual void Exit();

      e_SystemType GetSystemType() const;

      virtual ISystemScene *CreateSystemScene(boost::shared_ptr<IScene> scene);

      virtual ISystemTask *GetTask();
      virtual AudioRenderer *GetAudioRenderer();

      boost::shared_ptr < ResourceManager<AudioSoundBuffer> > GetAudioSoundBufferResourceManager();

      virtual std::string GetName() const { return "audio"; }

    protected:
      const e_SystemType systemType;

      AudioRenderer *rendererTask;

      boost::shared_ptr < ResourceManager<AudioSoundBuffer> > audioSoundBufferResourceManager;

  };

}

#endif
