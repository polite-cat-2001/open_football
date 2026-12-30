// written by bastiaan konings schuiling 2008 - 2015
// this work is public domain. the code is undocumented, scruffy, untested, and should generally not be used for anything important.
// i do not offer support, so don't ask. to be used for inspiration :)

#ifndef _HPP_HIDKEYBOARD
#define _HPP_HIDKEYBOARD

#include "base/input_types.hpp"
#include "base/math/vector3.hpp"

#include "ihidevice.hpp"

using namespace blunted;

class HIDKeyboard : public IHIDevice {

  public:
    HIDKeyboard();
    virtual ~HIDKeyboard();

    virtual void LoadConfig();
    virtual void SaveConfig();

    virtual void Process();

    virtual bool GetButton(e_ButtonFunction buttonFunction);
    virtual float GetButtonValue(e_ButtonFunction buttonFunction); // for analog support
    virtual void SetButton(e_ButtonFunction buttonFunction, bool state);
    virtual bool GetPreviousButtonState(e_ButtonFunction buttonFunction);
    virtual Vector3 GetDirection();

    void SetFunctionMapping(int index, GpfKey key) {
      std::unique_lock<std::mutex> blah(mutex);
      functionMapping[index] = key;
    }

    GpfKey GetFunctionMapping(e_ButtonFunction buttonFunction) {
      std::unique_lock<std::mutex> blah(mutex);
      return functionMapping[buttonFunction];
    }

    void SetDirectionOverride(bool enabled, const Vector3 &dir) {
      std::unique_lock<std::mutex> blah(mutex);
      directionOverrideEnabled = enabled;
      directionOverride = dir;
    }

    bool GetRawDirectionOverride(Vector3 &out) {
      std::unique_lock<std::mutex> blah(mutex);
      if (!directionOverrideEnabled) return false;
      out = directionOverride;
      return true;
    }

  protected:
    bool functionButtonState[e_ButtonFunction_Size];
    bool previousFunctionButtonState[e_ButtonFunction_Size];

    GpfKey functionMapping[e_ButtonFunction_Size];

    bool directionOverrideEnabled = false;
    Vector3 directionOverride;

};

#endif
