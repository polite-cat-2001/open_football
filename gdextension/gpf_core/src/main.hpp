// written by bastiaan konings schuiling 2008 - 2015
// this work is public domain. the code is undocumented, scruffy, untested, and should generally not be used for anything important.
// i do not offer support, so don't ask. to be used for inspiration :)

#ifndef _HPP_MAIN
#define _HPP_MAIN

#include "blunted.hpp"

#include "gametask.hpp"
#include "session/gpf_session_state.hpp"
#include "scene/scene2d/scene2d.hpp"
#include "hid/ihidevice.hpp"

#include "systems/graphics/graphics_system.hpp"

#include "base/properties.hpp"

enum e_DebugMode {
  e_DebugMode_Off,
  e_DebugMode_Tactical,
  e_DebugMode_AI
};

class Match;

void SetGreenDebugPilon(const Vector3 &pos);
void SetBlueDebugPilon(const Vector3 &pos);
void SetYellowDebugPilon(const Vector3 &pos);
void SetRedDebugPilon(const Vector3 &pos);

void SetSmallDebugCircle1(const Vector3 &pos);
void SetSmallDebugCircle2(const Vector3 &pos);
void SetLargeDebugCircle(const Vector3 &pos);

blunted::IntrusivePtr<Geometry> GetGreenDebugPilon();
blunted::IntrusivePtr<Geometry> GetBlueDebugPilon();
blunted::IntrusivePtr<Geometry> GetYellowDebugPilon();
blunted::IntrusivePtr<Geometry> GetRedDebugPilon();

blunted::IntrusivePtr<Geometry> GetSmallDebugCircle1();
blunted::IntrusivePtr<Geometry> GetSmallDebugCircle2();
blunted::IntrusivePtr<Geometry> GetLargeDebugCircle();

std::string GetConfigFilename();
std::shared_ptr<Scene2D> GetScene2D();
std::shared_ptr<Scene3D> GetScene3D();
GraphicsSystem *GetGraphicsSystem();
std::shared_ptr<GameTask> GetGameTask();
std::shared_ptr<GpfSessionState> GetSessionState();

bool IsReleaseVersion();
bool Verbose();
bool UpdateNonImportableDB();

Properties *GetConfiguration();
inline bool IsRealisticPace() {
  Properties *cfg = GetConfiguration();
  return cfg && cfg->GetReal("gameplay_pace", 0.0f) >= 0.5f;
}
std::string GetActiveSaveDirectory();
void SetActiveSaveDirectory(const std::string &dir);
bool SuperDebug();
e_DebugMode GetDebugMode();

extern GraphicsSystem *graphicsSystem;
extern std::shared_ptr<Scene2D> scene2D;
extern std::shared_ptr<Scene3D> scene3D;
extern std::shared_ptr<GameTask> gameTask;
extern std::shared_ptr<GpfSessionState> sessionState;
extern Properties *config;
extern std::vector<IHIDevice*> controllers;
extern std::string configFile;

extern blunted::IntrusivePtr<Geometry> greenPilon;
extern blunted::IntrusivePtr<Geometry> bluePilon;
extern blunted::IntrusivePtr<Geometry> yellowPilon;
extern blunted::IntrusivePtr<Geometry> redPilon;
extern blunted::IntrusivePtr<Geometry> smallDebugCircle1;
extern blunted::IntrusivePtr<Geometry> smallDebugCircle2;
extern blunted::IntrusivePtr<Geometry> largeDebugCircle;

int PredictFrameTimeToGo_ms(int frameCount);

const std::vector<IHIDevice*> &GetControllers();

bool RefreshGamepads(); // rescan connected gamepads into 'controllers' (game thread); returns true if the set changed

int main(int argc, char** argv);

#endif
