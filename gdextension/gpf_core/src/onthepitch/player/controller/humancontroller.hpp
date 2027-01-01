// written by bastiaan konings schuiling 2008 - 2015
// this work is public domain. the code is undocumented, scruffy, untested, and should generally not be used for anything important.
// i do not offer support, so don't ask. to be used for inspiration :)

#ifndef _HPP_FOOTBALL_ONTHEPITCH_HUMANCONTROLLER
#define _HPP_FOOTBALL_ONTHEPITCH_HUMANCONTROLLER

#include "playercontroller.hpp"

#include "../../../hid/ihidevice.hpp"

class Player;

class HumanController : public PlayerController {

  public:
    HumanController(Match *match, IHIDevice *hid);
    virtual ~HumanController();

    virtual void SetPlayer(PlayerBase *player);

    virtual void RequestCommand(PlayerCommandQueue &commandQueue);
    virtual void Process();
    virtual Vector3 GetDirection();
    virtual float GetFloatVelocity();

    virtual int GetReactionTime_ms();

    IHIDevice *GetHIDevice() { return hid; }

    int GetActionMode() { return actionMode; }

    // 0..1 charge of the action in progress (spec §2.6 HUD state); 0 when not charging.
    float GetChargeRatio() const;

    // shot variant fixed at the moment Shot was pressed (curl/chip modifier)
    bool IsChargingChip() { return actionMode == 2 && actionButton == e_ButtonFunction_Shot && pendingShotType == e_ShotType_Chip; }
    bool IsChargingShotVariant() { return actionMode == 2 && actionButton == e_ButtonFunction_Shot && pendingShotType != e_ShotType_Normal; }
    bool IsChargingLoftedThrough() const { return actionMode == 2 && actionButton == e_ButtonFunction_LongPass && pendingLoftedThrough; }

    virtual void Reset();

  protected:

    void _GetHidInput(Vector3 &rawInputDirection, float &rawInputVelocityFloat);
    e_ShotType _SampleShotType();

    // penalty reticle (spec 2026-09-29 §7); the aim itself lives in SetPiecePresentation
    bool _IsPenaltyTaker();
    void _UpdatePenaltyAim();

    // set-piece kick aiming (spec 2026-09-29 §6): the taker turns/curls the kick through the
    // presentation carrier, which builds the plan when a pass/cross/shot button is released
    bool _IsSetPieceKicker();
    void _UpdateSetPieceAim();
    void _SetPieceKickCommand(PlayerCommandQueue &commandQueue);

    // keeper distribution (spec 2026-09-29 §8, #32): true while this player is the keeper holding
    // the ball (Hands). The hand throw uses the throw clip; a foot clear first drops the ball to
    // the keeper's feet (gravity) and is then executed once it has settled.
    bool _IsKeeperHands();
    bool _IsKeeperOutfield();
    void _KeeperDistributionCommand(PlayerCommandQueue &commandQueue);
    void _KeeperDropKickCommand(PlayerCommandQueue &commandQueue, bool toCentre, const Vector3 &aim, float charge);
    void _KeeperClearKickCommand(PlayerCommandQueue &commandQueue);
    float _KeeperChargeRatio() const;

    IHIDevice *hid;

    // set when a contextual button (example: pass/defend button) is pressed
    // once this is set and the button stays pressed, it stays the same
    // 0: undefined, 1: off-the-ball button active, 2: on-the-ball button active/action queued
    int actionMode;

    e_ButtonFunction actionButton;
    int actionBufferTime_ms;
    int arenaSlideBuffer_ms = 0;
    int gauge_ms;

    e_ShotType pendingShotType;
    bool pendingLoftedThrough;

    // Keeper foot clear (#32): the ball is dropped on the button, then the intent (button, charge,
    // direction, addressee) is executed through the normal kick path once the ball has settled.
    bool keeperClearArmed;
    e_ButtonFunction keeperClearButton;
    float keeperClearCharge;
    Vector3 keeperClearAim;
    int keeperClearArmedTime_ms;

    // double-tap Sprint (knock-on) tracking
    int lastSprintTapTime_ms;
    bool knockOnArmed;
    int knockOnExpireTime_ms;

    // stuff to keep track of analog stick (or keys even) so that we can use a direction once it's been pointed in for a while, instead of directly
    Vector3 previousDirection;
    Vector3 steadyDirection;
    int lastSteadyDirectionSnapshotTime_ms;

};

#endif
