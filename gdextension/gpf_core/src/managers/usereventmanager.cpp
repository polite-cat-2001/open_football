// Copyright 2019 Google LLC & Bastiaan Konings
// Licensed under the Apache License, Version 2.0 (the "License");
// you may not use this file except in compliance with the License.
// You may obtain a copy of the License at
//
//     http://www.apache.org/licenses/LICENSE-2.0
//
// Unless required by applicable law or agreed to in writing, software
// distributed under the License is distributed on an "AS IS" BASIS,
// WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
// See the License for the specific language governing permissions and
// limitations under the License.

// written by bastiaan konings schuiling 2008 - 2014
// this work is public domain. the code is undocumented, scruffy, untested, and should generally not be used for anything important.
// i do not offer support, so don't ask. to be used for inspiration :)

#include "usereventmanager.hpp"

#include "environmentmanager.hpp"

#include <algorithm>
#include <cmath>

namespace blunted {

  template<> UserEventManager* Singleton<UserEventManager>::singleton = 0;

  UserEventManager::UserEventManager() {
    lastKeyTime_ms = 0;
    keyModifiers = GPF_KMOD_NONE;
    nextVirtualGamepadId = 1;

    for (int i = 0; i < 8; i++) {
      mousePressed[i] = false;
    }

    for (int j = 0; j < _JOYSTICK_MAX; j++) {
      for (int i = 0; i < _JOYSTICK_MAXBUTTONS; i++) {
        joyButtonPressed[j][i] = false;
      }
      for (int i = 0; i < _JOYSTICK_MAXAXES; i++) {
        joyAxis[j][i] = 0.0f;
      }
      joystickID[j] = 0;
      gamepadName[j].clear();
    }
    gamepadCount = 0;
  }

  UserEventManager::~UserEventManager() {
  }

  void UserEventManager::Exit() {
  }

  bool UserEventManager::GetKeyboardState(GpfKey code) const {
    std::unique_lock<std::mutex> lock(keyPressedMutex);
    return keyPressed.count(code) > 0;
  }

  std::map<GpfKey, TimedKeyPress> UserEventManager::GetKeyboardState() const {
    std::unique_lock<std::mutex> lock(keyPressedMutex);
    return keyPressed;
  }

  void UserEventManager::SetKeyboardState(GpfKey key, bool newState) {
    std::unique_lock<std::mutex> lock(keyPressedMutex);
    if (!newState) {
      keyPressed.erase(key);
    } else {
      const unsigned long now = EnvironmentManager::GetInstance().GetTime_ms();
      keyPressed[key].pressTime_ms = now;
      lastKeyTime_ms = now;
    }
  }

  unsigned long UserEventManager::GetLastKeyPressDiff_ms() {
    std::unique_lock<std::mutex> lock(keyPressedMutex);
    return EnvironmentManager::GetInstance().GetTime_ms() - lastKeyTime_ms;
  }

  unsigned long UserEventManager::GetLastKeyPressDiff_ms(GpfKey key) {
    std::unique_lock<std::mutex> lock(keyPressedMutex);
    return EnvironmentManager::GetInstance().GetTime_ms() - keyPressed[key].pressTime_ms;
  }

  void UserEventManager::SetKeyModifiers(uint32_t mods) {
    std::unique_lock<std::mutex> lock(keyPressedMutex);
    keyModifiers = mods;
  }

  uint32_t UserEventManager::GetKeyModifiers() const {
    std::unique_lock<std::mutex> lock(keyPressedMutex);
    return keyModifiers;
  }

  bool UserEventManager::GetMouseButtonState(int buttonID) const {
    if (buttonID < 0 || buttonID >= 8) return false;
    std::unique_lock<std::mutex> lock(mousePressedMutex);
    return mousePressed[buttonID];
  }

  Vector3 UserEventManager::GetMouseRelativePos() const {
    return Vector3(0, 0, 0);
  }

  GpfJoystickId UserEventManager::RegisterVirtualGamepad(const std::string &name) {
    std::unique_lock<std::mutex> lock(joyButtonPressedMutex);
    if (gamepadCount >= _JOYSTICK_MAX) return 0;
    const int slot = gamepadCount;
    const GpfJoystickId id = nextVirtualGamepadId++;
    joystickID[slot] = id;
    gamepadName[slot] = name;
    for (int i = 0; i < _JOYSTICK_MAXBUTTONS; i++) {
      joyButtonPressed[slot][i] = false;
    }
    for (int i = 0; i < _JOYSTICK_MAXAXES; i++) {
      joyAxis[slot][i] = 0.0f;
    }
    gamepadCount++;
    return id;
  }

  void UserEventManager::UnregisterVirtualGamepad(GpfJoystickId id) {
    if (id == 0) return;
    std::unique_lock<std::mutex> lock(joyButtonPressedMutex);
    int slot = -1;
    for (int i = 0; i < gamepadCount; i++) {
      if (joystickID[i] == id) {
        slot = i;
        break;
      }
    }
    if (slot == -1) return;
    // Compact active slots [0..gamepadCount-1] so RefreshGamepads() keeps its dense invariant.
    for (int j = slot; j + 1 < gamepadCount; j++) {
      joystickID[j] = joystickID[j + 1];
      gamepadName[j] = gamepadName[j + 1];
      for (int i = 0; i < _JOYSTICK_MAXBUTTONS; i++) {
        joyButtonPressed[j][i] = joyButtonPressed[j + 1][i];
      }
      for (int i = 0; i < _JOYSTICK_MAXAXES; i++) {
        joyAxis[j][i] = joyAxis[j + 1][i];
      }
    }
    gamepadCount--;
    joystickID[gamepadCount] = 0;
    gamepadName[gamepadCount].clear();
    for (int i = 0; i < _JOYSTICK_MAXBUTTONS; i++) {
      joyButtonPressed[gamepadCount][i] = false;
    }
    for (int i = 0; i < _JOYSTICK_MAXAXES; i++) {
      joyAxis[gamepadCount][i] = 0.0f;
    }
  }

  std::string UserEventManager::GetGamepadName(int slot) const {
    std::unique_lock<std::mutex> lock(joyButtonPressedMutex);
    if (slot < 0 || slot >= gamepadCount) return std::string();
    return gamepadName[slot];
  }

  void UserEventManager::SetJoyButtonStateById(GpfJoystickId id, int button, bool pressed) {
    if (id == 0 || button < 0 || button >= _JOYSTICK_MAXBUTTONS) return;
    std::unique_lock<std::mutex> lock(joyButtonPressedMutex);
    for (int i = 0; i < gamepadCount; i++) {
      if (joystickID[i] == id) {
        joyButtonPressed[i][button] = pressed;
        return;
      }
    }
  }

  void UserEventManager::SetJoyAxisStateById(GpfJoystickId id, int axis, float normalizedValue) {
    if (id == 0 || axis < 0 || axis >= _JOYSTICK_MAXAXES) return;
    std::unique_lock<std::mutex> lock(joyButtonPressedMutex);
    for (int i = 0; i < gamepadCount; i++) {
      if (joystickID[i] == id) {
        const bool trigger = (axis == GPF_AXIS_LEFT_TRIGGER || axis == GPF_AXIS_RIGHT_TRIGGER);
        const float clamped = trigger ? std::clamp(normalizedValue, 0.0f, 1.0f)
                                      : std::clamp(normalizedValue, -1.0f, 1.0f);
        joyAxis[i][axis] = clamped;
        return;
      }
    }
  }

  int UserEventManager::GetJoystickCount() const {
    std::unique_lock<std::mutex> lock(joyButtonPressedMutex);
    return gamepadCount;
  }

  GpfJoystickId UserEventManager::GetJoystickID(int slot) const {
    std::unique_lock<std::mutex> lock(joyButtonPressedMutex);
    if (slot < 0 || slot >= gamepadCount) return 0;
    return joystickID[slot];
  }

  int UserEventManager::GetSlotForJoystickID(GpfJoystickId id) const {
    if (id == 0) return -1;
    std::unique_lock<std::mutex> lock(joyButtonPressedMutex);
    for (int i = 0; i < gamepadCount; i++) {
      if (joystickID[i] == id) return i;
    }
    return -1;
  }

  bool UserEventManager::HasAxis(int slot, int axis) const {
    std::unique_lock<std::mutex> lock(joyButtonPressedMutex);
    return slot >= 0 && slot < gamepadCount && axis >= 0 && axis < GPF_GAMEPAD_AXIS_COUNT;
  }

  bool UserEventManager::GetJoyButtonState(int joyID, int joyButtonID) const {
    if (joyID < 0 || joyID >= _JOYSTICK_MAX || joyButtonID < 0 || joyButtonID >= _JOYSTICK_MAXBUTTONS) return false;
    std::unique_lock<std::mutex> lock(joyButtonPressedMutex);
    return joyButtonPressed[joyID][joyButtonID];
  }

  void UserEventManager::SetJoyButtonState(int joyID, int joyButtonID, bool newState) {
    if (joyID < 0 || joyID >= _JOYSTICK_MAX || joyButtonID < 0 || joyButtonID >= _JOYSTICK_MAXBUTTONS) return;
    std::unique_lock<std::mutex> lock(joyButtonPressedMutex);
    joyButtonPressed[joyID][joyButtonID] = newState;
  }

  float UserEventManager::GetJoystickAxis(int joyID, int axisID, bool deadzone) const {
    if (joyID < 0 || joyID >= _JOYSTICK_MAX || axisID < 0 || axisID >= _JOYSTICK_MAXAXES) return 0.0f;
    std::unique_lock<std::mutex> lock(joyButtonPressedMutex);
    float value = joyAxis[joyID][axisID];
    if (deadzone && std::fabs(value) < 0.05f) value = 0.0f;
    return value;
  }

}
