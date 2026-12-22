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

#ifndef _HPP_MANAGERS_USEREVENT
#define _HPP_MANAGERS_USEREVENT

#include "defines.hpp"

#include "types/singleton.hpp"

#include "base/input_types.hpp"
#include "base/math/vector3.hpp"

#include <map>
#include <string>

namespace blunted {

  const int _JOYSTICK_MAX = 8;
  const int _JOYSTICK_MAXBUTTONS = 32;
  const int _JOYSTICK_MAXAXES = 8;

  struct TimedKeyPress {
    unsigned long pressTime_ms = 0;
  };

  class UserEventManager : public Singleton<UserEventManager> {

    friend class Singleton<UserEventManager>;

    public:
      UserEventManager();
      ~UserEventManager();

      virtual void Exit();

      bool GetKeyboardState(GpfKey code) const;
      std::map<GpfKey, TimedKeyPress> GetKeyboardState() const;
      void SetKeyboardState(GpfKey key, bool newState);
      unsigned long GetLastKeyPressDiff_ms();
      unsigned long GetLastKeyPressDiff_ms(GpfKey key);

      void SetKeyModifiers(uint32_t mods);
      uint32_t GetKeyModifiers() const;

      bool GetMouseButtonState(int buttonID) const;
      Vector3 GetMouseRelativePos() const;

      GpfJoystickId RegisterVirtualGamepad(const std::string &name = "OpenFootball Shell Gamepad");
      void UnregisterVirtualGamepad(GpfJoystickId id);
      std::string GetGamepadName(int slot) const;
      void SetJoyButtonStateById(GpfJoystickId id, int button, bool pressed);
      void SetJoyAxisStateById(GpfJoystickId id, int axis, float normalizedValue);

      int GetJoystickCount() const;
      GpfJoystickId GetJoystickID(int slot) const;
      int GetSlotForJoystickID(GpfJoystickId id) const;
      bool HasAxis(int slot, int axis) const;
      bool GetJoyButtonState(int joyID, int joyButtonID) const;
      void SetJoyButtonState(int joyID, int joyButtonID, bool newState);

      float GetJoystickAxis(int joyID, int axisID, bool deadzone = true) const;

    protected:
      std::map<GpfKey, TimedKeyPress> keyPressed;
      unsigned long lastKeyTime_ms = 0;
      uint32_t keyModifiers = GPF_KMOD_NONE;

      bool mousePressed[8];

      GpfJoystickId nextVirtualGamepadId = 1;
      GpfJoystickId joystickID[_JOYSTICK_MAX]; // stable device key per slot
      std::string gamepadName[_JOYSTICK_MAX];
      int gamepadCount = 0; // active dense range [0..gamepadCount-1]
      bool joyButtonPressed[_JOYSTICK_MAX][_JOYSTICK_MAXBUTTONS];
      float joyAxis[_JOYSTICK_MAX][_JOYSTICK_MAXAXES];

      mutable boost::mutex keyPressedMutex;
      mutable boost::mutex mousePressedMutex;
      mutable boost::mutex joyButtonPressedMutex;

  };

}

#endif
