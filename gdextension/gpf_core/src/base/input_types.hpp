#ifndef _HPP_BASE_INPUT_TYPES
#define _HPP_BASE_INPUT_TYPES

#include <cstdint>

namespace blunted {

  using GpfKey = uint32_t;
  using GpfJoystickId = uint32_t; // 0 = keyboard, >= 1 = stable virtual gamepad ID

  enum GpfGamepadAxis : int {
    GPF_AXIS_LEFTX = 0,
    GPF_AXIS_LEFTY = 1,
    GPF_AXIS_RIGHTX = 2,
    GPF_AXIS_RIGHTY = 3,
    GPF_AXIS_LEFT_TRIGGER = 4,
    GPF_AXIS_RIGHT_TRIGGER = 5,
    GPF_GAMEPAD_AXIS_COUNT = 6
  };

  constexpr int GPF_GAMEPAD_BUTTON_COUNT = 26;

  enum GpfKeyMod : uint32_t {
    GPF_KMOD_NONE = 0,
    GPF_KMOD_ALT = 1u << 0
  };

  // Key codes used by defaultKeyIDs, debug hotkeys, and orbit camera.
  constexpr GpfKey GPF_KEY_UNKNOWN = 0;
  constexpr GpfKey GPF_KEY_TAB     = 0x09u;
  constexpr GpfKey GPF_KEY_RETURN  = 0x0Du;

  constexpr GpfKey GPF_KEY_A = static_cast<GpfKey>('a');
  constexpr GpfKey GPF_KEY_C = static_cast<GpfKey>('c');
  constexpr GpfKey GPF_KEY_D = static_cast<GpfKey>('d');
  constexpr GpfKey GPF_KEY_E = static_cast<GpfKey>('e');
  constexpr GpfKey GPF_KEY_F = static_cast<GpfKey>('f');
  constexpr GpfKey GPF_KEY_P = static_cast<GpfKey>('p');
  constexpr GpfKey GPF_KEY_Q = static_cast<GpfKey>('q');
  constexpr GpfKey GPF_KEY_S = static_cast<GpfKey>('s');
  constexpr GpfKey GPF_KEY_W = static_cast<GpfKey>('w');
  constexpr GpfKey GPF_KEY_Y = static_cast<GpfKey>('y');
  constexpr GpfKey GPF_KEY_Z = static_cast<GpfKey>('z');

  constexpr GpfKey GPF_KEY_RIGHT = 0x4000004Fu;
  constexpr GpfKey GPF_KEY_LEFT  = 0x40000050u;
  constexpr GpfKey GPF_KEY_DOWN  = 0x40000051u;
  constexpr GpfKey GPF_KEY_UP    = 0x40000052u;

  constexpr GpfKey GPF_KEY_F1 = 0x4000003Au;
  constexpr GpfKey GPF_KEY_F2 = 0x4000003Bu;
  constexpr GpfKey GPF_KEY_F9 = 0x40000042u;

}

#endif
