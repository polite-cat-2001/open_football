#include "nethiddevice.hpp"

NetHIDDevice::NetHIDDevice(const std::string &identifier, e_HIDeviceType type, unsigned int ownerId) : ownerId(ownerId), pending(false) {
  this->deviceType = type;
  this->identifier = identifier;
  direction = Vector3(0);
  pendingDirection = Vector3(0);
  takerSlot = -1;
  consumedTakerSlot = -1;
  pendingTakerSlot = -1;
  lastInputTime_ms = 0;
  for (int i = 0; i < e_ButtonFunction_Size; i++) {
    current[i] = false;
    previous[i] = false;
    pendingButtons[i] = false;
  }
}

NetHIDDevice::~NetHIDDevice() {
}

void NetHIDDevice::Process() {
  std::unique_lock<std::mutex> lock(mutex);

  for (int i = 0; i < e_ButtonFunction_Size; i++) previous[i] = current[i];

  if (pending) {
    for (int i = 0; i < e_ButtonFunction_Size; i++) current[i] = pendingButtons[i];
    direction = pendingDirection;
    takerSlot = pendingTakerSlot;
    pending = false;
    lastInputTime_ms = 0;
  } else {
    // The game ticks at 100 Hz; if no frame arrived for ~200 ms (packet loss or
    // a stalled client), release everything instead of leaving keys stuck.
    lastInputTime_ms++;
    if (lastInputTime_ms > 20) {
      for (int i = 0; i < e_ButtonFunction_Size; i++) current[i] = false;
      direction = Vector3(0);
      takerSlot = -1;
    }
  }
}

bool NetHIDDevice::GetButton(e_ButtonFunction buttonFunction) {
  std::unique_lock<std::mutex> lock(mutex);
  return current[buttonFunction];
}

float NetHIDDevice::GetButtonValue(e_ButtonFunction buttonFunction) {
  std::unique_lock<std::mutex> lock(mutex);
  const float dirSq = direction.coords[0] * direction.coords[0] + direction.coords[1] * direction.coords[1];
  if (dirSq > 1e-4f) {
    switch (buttonFunction) {
      case e_ButtonFunction_Left:  return (direction.coords[0] < 0.0f) ? -direction.coords[0] : 0.0f;
      case e_ButtonFunction_Right: return (direction.coords[0] > 0.0f) ?  direction.coords[0] : 0.0f;
      case e_ButtonFunction_Up:    return (direction.coords[1] > 0.0f) ?  direction.coords[1] : 0.0f;
      case e_ButtonFunction_Down:  return (direction.coords[1] < 0.0f) ? -direction.coords[1] : 0.0f;
      default: break;
    }
  }
  return current[buttonFunction] ? 1.0f : 0.0f;
}

void NetHIDDevice::SetButton(e_ButtonFunction buttonFunction, bool state) {
  std::unique_lock<std::mutex> lock(mutex);
  current[buttonFunction] = state;
}

bool NetHIDDevice::GetPreviousButtonState(e_ButtonFunction buttonFunction) {
  std::unique_lock<std::mutex> lock(mutex);
  return previous[buttonFunction];
}

Vector3 NetHIDDevice::GetDirection() {
  std::unique_lock<std::mutex> lock(mutex);
  return direction;
}

void NetHIDDevice::SetInput(const NetInputFrame &frame) {
  std::unique_lock<std::mutex> lock(mutex);
  for (int i = 0; i < e_ButtonFunction_Size; i++) {
    pendingButtons[i] = (frame.buttons & (1u << i)) != 0;
  }
  pendingDirection = frame.direction;
  pendingTakerSlot = frame.takerSlot;
  pending = true;
}

int NetHIDDevice::ConsumeSetPieceTakerSlot() {
  std::unique_lock<std::mutex> lock(mutex);
  if (takerSlot == consumedTakerSlot) return -1;
  consumedTakerSlot = takerSlot;
  return takerSlot;
}

void NetHIDDevice::Clear() {
  std::unique_lock<std::mutex> lock(mutex);
  pending = false;
  direction = Vector3(0);
  takerSlot = -1;
  consumedTakerSlot = -1;
  pendingTakerSlot = -1;
  for (int i = 0; i < e_ButtonFunction_Size; i++) {
    current[i] = false;
    previous[i] = false;
  }
}
