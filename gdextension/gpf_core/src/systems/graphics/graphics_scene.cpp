// written by bastiaan konings schuiling 2008 - 2014
// this work is public domain. the code is undocumented, scruffy, untested, and should generally not be used for anything important.
// i do not offer support, so don't ask. to be used for inspiration :)

#include "graphics_scene.hpp"
#include "graphics_system.hpp"
#include "graphics_object.hpp"

#include "managers/systemmanager.hpp"

#include "objects/graphics_camera.hpp"
#include "objects/graphics_geometry.hpp"
#include "objects/graphics_light.hpp"

#include "rendering/r3d_messages.hpp"

namespace blunted {

  GraphicsScene::GraphicsScene(GraphicsSystem *graphicsSystem) : graphicsSystem(graphicsSystem) {
    //printf("CREATING GFX SCENE\n");
  }

  GraphicsScene::~GraphicsScene() {
    //printf("DELETING GFX SCENE\n");
  }

  GraphicsSystem *GraphicsScene::GetGraphicsSystem() {
    return graphicsSystem;
  }

  //void GraphicsScene::Exit() {
    //printf("EXITING GFX SCENE\n");
  //}

  blunted::IntrusivePtr<ISceneInterpreter> GraphicsScene::GetInterpreter(e_SceneType sceneType) {
    if (sceneType == e_SceneType_Scene2D) {
      blunted::IntrusivePtr<GraphicsScene_Scene2DInterpreter> scene2DInterpreter(new GraphicsScene_Scene2DInterpreter(this));
      return scene2DInterpreter;
    }
    if (sceneType == e_SceneType_Scene3D) {
      blunted::IntrusivePtr<GraphicsScene_Scene3DInterpreter> scene3DInterpreter(new GraphicsScene_Scene3DInterpreter(this));
      return scene3DInterpreter;
    }
    Log(e_FatalError, "GraphicsScene", "GetInterpreter", "No appropriate interpreter found for this SceneType");
    return blunted::IntrusivePtr<GraphicsScene_Scene3DInterpreter>();
  }

  ISystemObject *GraphicsScene::CreateSystemObject(blunted::IntrusivePtr<Object> object) {
    assert(object.get());

    // todo: system scene shouldn't know about object types, i guess? maybe via a Command
    if (object->GetObjectType() == e_ObjectType_Camera) {
      GraphicsCamera *graphicsObject = new GraphicsCamera(this);
      object->Attach(graphicsObject->GetInterpreter(e_ObjectType_Camera));
      return graphicsObject;
    }
    if (object->GetObjectType() == e_ObjectType_Geometry) {
      GraphicsGeometry *graphicsObject = new GraphicsGeometry(this);
      object->Attach(graphicsObject->GetInterpreter(e_ObjectType_Geometry), object.get());
      return graphicsObject;
    }
    if (object->GetObjectType() == e_ObjectType_Skybox) {
      GraphicsGeometry *graphicsObject = new GraphicsGeometry(this);
      object->Attach(graphicsObject->GetInterpreter(e_ObjectType_Skybox));
      return graphicsObject;
    }
    if (object->GetObjectType() == e_ObjectType_Light) {
      GraphicsLight *graphicsLight = new GraphicsLight(this);
      object->Attach(graphicsLight->GetInterpreter(e_ObjectType_Light));
      return graphicsLight;
    }

    return NULL;
  }


  // Scene3D interpreter

  GraphicsScene_Scene3DInterpreter::GraphicsScene_Scene3DInterpreter(GraphicsScene *caller) : caller(caller) {
  }

  void GraphicsScene_Scene3DInterpreter::OnLoad() {
  }

  void GraphicsScene_Scene3DInterpreter::OnUnload() {
    delete caller;
    caller = 0;
  }

  ISystemObject *GraphicsScene_Scene3DInterpreter::CreateSystemObject(blunted::IntrusivePtr<Object> object) {
    return caller->CreateSystemObject(object);
  }


  // Scene2D interpreter

  GraphicsScene_Scene2DInterpreter::GraphicsScene_Scene2DInterpreter(GraphicsScene *caller) : caller(caller) {
  }

  void GraphicsScene_Scene2DInterpreter::OnLoad() {
  }

  void GraphicsScene_Scene2DInterpreter::OnUnload() {
    delete caller;
    caller = 0;
  }

  ISystemObject *GraphicsScene_Scene2DInterpreter::CreateSystemObject(blunted::IntrusivePtr<Object> object) {
    return caller->CreateSystemObject(object);
  }

}
