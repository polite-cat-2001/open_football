// written by bastiaan konings schuiling 2008 - 2014
// this work is public domain. the code is undocumented, scruffy, untested, and should generally not be used for anything important.
// i do not offer support, so don't ask. to be used for inspiration :)

#include "blunted.hpp"

#include "framework/scheduler.hpp"

#include "scene/objects/camera.hpp"
#include "scene/objects/geometry.hpp"
#include "scene/objects/skybox.hpp"
#include "scene/objects/light.hpp"
#include "scene/objects/joint.hpp"
#include "scene/objects/audioreceiver.hpp"
#include "scene/objects/sound.hpp"

#include "scene/objectfactory.hpp"

#include "scene/resources/surface.hpp"
#include "scene/resources/geometrydata.hpp"

#include "framework/scheduler.hpp"

#include "managers/systemmanager.hpp"
#include "managers/taskmanager.hpp"
#include "managers/usereventmanager.hpp"
#include "managers/environmentmanager.hpp"
#include "managers/scenemanager.hpp"
#include "managers/resourcemanager.hpp"
#include "managers/resourcemanagerpool.hpp"

#include "systems/isystem.hpp"

#include "base/log.hpp"
#include "base/utils.hpp"
#include "base/properties.hpp"

#include "loaders/aseloader.hpp"
#include "loaders/imageloader.hpp"
#include "loaders/wavloader.hpp"

namespace blunted {

  ASELoader *aseLoader;
  ImageLoader *imageLoader;
  WAVLoader *wavLoader;

  Scheduler *scheduler;

  SystemManager *systemManager;
  TaskManager *taskManager;
  SceneManager *sceneManager;
  UserEventManager *userEventManager;
  ResourceManagerPool *resourceManagerPool;

  ObjectFactory *objectFactory;

  void RegisterObjectTypes(ObjectFactory* objectFactory);

  void Initialize(Properties &config) {

    printf("INIT\n");

    LogOpen();


    // initialize managers

    new EnvironmentManager();

    new SystemManager();
    systemManager = SystemManager::GetInstancePtr();

    new TaskManager();
    taskManager = TaskManager::GetInstancePtr();
    taskManager->Initialize();

    new SceneManager();
    sceneManager = SceneManager::GetInstancePtr();

    new ObjectFactory();
    objectFactory = ObjectFactory::GetInstancePtr();

    new UserEventManager();
    userEventManager = UserEventManager::GetInstancePtr();

    new ResourceManagerPool();
    resourceManagerPool = ResourceManagerPool::GetInstancePtr();


    // initialize resource managers

    std::shared_ptr < ResourceManager<GeometryData> > geometryDataResourceManager(new ResourceManager<GeometryData>("geometrydata"));
    std::shared_ptr < ResourceManager<Surface> > surfaceResourceManager(new ResourceManager<Surface>("surface"));
    std::shared_ptr < ResourceManager<SoundBuffer> > soundBufferResourceManager(new ResourceManager<SoundBuffer>("soundbuffer"));

    ResourceManagerPool::GetInstance().RegisterManager(e_ResourceType_GeometryData, geometryDataResourceManager);
    ResourceManagerPool::GetInstance().RegisterManager(e_ResourceType_Surface, surfaceResourceManager);
    ResourceManagerPool::GetInstance().RegisterManager(e_ResourceType_SoundBuffer, soundBufferResourceManager);

    aseLoader = new ASELoader();
    geometryDataResourceManager->RegisterLoader("ase", aseLoader);
    imageLoader = new ImageLoader();
    surfaceResourceManager->RegisterLoader("jpg", imageLoader);
    surfaceResourceManager->RegisterLoader("png", imageLoader);
    wavLoader = new WAVLoader();
    soundBufferResourceManager->RegisterLoader("wav", wavLoader);


    // initialize scheduler

    scheduler = new Scheduler(taskManager);

    RegisterObjectTypes(objectFactory);

  }

  void Run() {
    printf("RUN\n");

    scheduler->Run();

    // stop signaling systems
    // also clears links to user tasks
    scheduler->Exit();
    delete scheduler;
    scheduler = 0;
  }

  Scheduler *GetScheduler() {
    assert(scheduler);
    return scheduler;
  }

  void Exit() {
    printf("EXIT\n");

    Log(e_Notice, "blunted", "Exit", "exiting scenemanager");
    SceneManager::GetInstance().Exit();

    objectFactory->Exit();
    objectFactory->Destroy();

    Log(e_Notice, "blunted", "Exit", "exiting resourcemanagerpool");
    ResourceManagerPool::GetInstance().Exit();
    Log(e_Notice, "blunted", "Exit", "deleting resourcemanagerpool");
    ResourceManagerPool::GetInstance().Destroy();

    TaskManager::GetInstance().EmptyQueue();

    delete aseLoader;
    delete imageLoader;
    delete wavLoader;
    aseLoader = 0;
    imageLoader = 0;
    wavLoader = 0;

    Log(e_Notice, "blunted", "Exit", "exiting systemmanager");
    SystemManager::GetInstance().Exit();
    Log(e_Notice, "blunted", "Exit", "destroying systemmanager");
    SystemManager::GetInstance().Destroy();

    Log(e_Notice, "blunted", "Exit", "exiting taskmanager");
    TaskManager::GetInstance().Exit();
    Log(e_Notice, "blunted", "Exit", "destroying taskmanager");
    TaskManager::GetInstance().Destroy();

    Log(e_Notice, "blunted", "Exit", "destroying scenemanager");
    SceneManager::GetInstance().Destroy();

    Log(e_Notice, "blunted", "Exit", "exiting usereventmanager");
    UserEventManager::GetInstance().Exit();
    Log(e_Notice, "blunted", "Exit", "destroying usereventmanager");
    UserEventManager::GetInstance().Destroy();

    printf("READY\n");

    EnvironmentManager::GetInstance().Pause_ms(1000);
    EnvironmentManager::GetInstance().Destroy();

    LogClose();
  }


  // additional functions

  void RegisterObjectTypes(ObjectFactory *objectFactory) {
    blunted::IntrusivePtr<Camera> camera(new Camera("Camera prototype"));
    objectFactory->RegisterPrototype(e_ObjectType_Camera, camera);
    blunted::IntrusivePtr<Geometry> geometry(new Geometry("Geometry prototype"));
    objectFactory->RegisterPrototype(e_ObjectType_Geometry, geometry);
    blunted::IntrusivePtr<Skybox> skybox(new Skybox("Skybox prototype"));
    objectFactory->RegisterPrototype(e_ObjectType_Skybox, skybox);
    blunted::IntrusivePtr<Light> light(new Light("Light prototype"));
    objectFactory->RegisterPrototype(e_ObjectType_Light, light);
    blunted::IntrusivePtr<Joint> joint(new Joint("Joint prototype"));
    objectFactory->RegisterPrototype(e_ObjectType_Joint, joint);
    blunted::IntrusivePtr<AudioReceiver> audioReceiver(new AudioReceiver("AudioReceiver prototype"));
    objectFactory->RegisterPrototype(e_ObjectType_AudioReceiver, audioReceiver);
    blunted::IntrusivePtr<Sound> sound(new Sound("Sound prototype"));
    objectFactory->RegisterPrototype(e_ObjectType_Sound, sound);
  }

}
