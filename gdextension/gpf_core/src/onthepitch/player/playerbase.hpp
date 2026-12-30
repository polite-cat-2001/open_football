// written by bastiaan konings schuiling 2008 - 2015
// this work is public domain. the code is undocumented, scruffy, untested, and should generally not be used for anything important.
// i do not offer support, so don't ask. to be used for inspiration :)

#ifndef _HPP_PLAYERBASE
#define _HPP_PLAYERBASE

#include "humanoid/humanoidbase.hpp"
#include "../../data/playerdata.hpp"
#include "controller/icontroller.hpp"

#include "scene/scene3d/node.hpp"

class Match;

class PlayerBase {

  public:
    PlayerBase(Match *match, PlayerData *playerData);
    virtual ~PlayerBase();

    Match *GetMatch() const { return match; }
    int GetID() const { return id; }
    PlayerData *GetPlayerData() { return playerData; }

    bool IsActive() { return isActive; }

    // get ready for some action
    virtual void Activate(blunted::IntrusivePtr<Node> humanoidSourceNode, blunted::IntrusivePtr<Node> fullbodySourceNode, std::map<Vector3, Vector3> &colorCoords, blunted::IntrusivePtr < Resource<Surface> > kit, std::shared_ptr<AnimCollection> animCollection) = 0;
    // go back to bench/take a shower
    virtual void Deactivate();

    void SetKit(blunted::IntrusivePtr < Resource<Surface> > newKit) { humanoid->SetKit(newKit); }

    void ResetPosition(const Vector3 &newPos, const Vector3 &focusPos) { humanoid->ResetPosition(newPos, focusPos); }
    void OffsetPosition(const Vector3 &offset) { humanoid->OffsetPosition(offset); }

    inline int GetFrameNum() { return humanoid->GetFrameNum(); }
    inline int GetFrameCount() { return humanoid->GetFrameCount(); }

    inline Vector3 GetPosition() const { return humanoid->GetPosition(); }
    inline Vector3 GetGeomPosition() const { return humanoid->GetGeomPosition(); }
    inline Vector3 GetDirectionVec() const { return humanoid->GetDirectionVec(); }
    inline Vector3 GetBodyDirectionVec() const { return humanoid->GetBodyDirectionVec(); }
    inline Vector3 GetMovement() const { return humanoid->GetMovement(); }
    inline radian GetAngle() const { return humanoid->GetAngle(); }
    inline radian GetRelBodyAngle() const { return humanoid->GetRelBodyAngle(); }
    inline e_Velocity GetEnumVelocity() const { return humanoid->GetEnumVelocity(); }
    inline float GetFloatVelocity() const { return EnumToFloatVelocity(humanoid->GetEnumVelocity()); }
    inline e_FunctionType GetCurrentFunctionType() const { return humanoid->GetCurrentFunctionType(); }
    inline e_FunctionType GetPreviousFunctionType() const { return humanoid->GetPreviousFunctionType(); }

    void TripMe(const Vector3 &tripVector, int tripType) { humanoid->TripMe(tripVector, tripType); }

    void RequestCommand(PlayerCommandQueue &commandQueue);
    IController *GetController();
    void SetExternalController(IController *externalController);
    IController *GetExternalController() { return externalController; }

    void SetDebug(bool state);
    bool GetDebug() const;

    blunted::IntrusivePtr<Node> GetHumanoidNode() { return humanoid->GetHumanoidNode(); }
    blunted::IntrusivePtr<Node> GetFullbodyNode() { return humanoid->GetFullbodyNode(); }

    const AnimApplyBuffer &GetAnimApplyBuffer() const { return humanoid->GetAnimApplyBuffer(); }
    float GetDirectBodyPitch() const { return humanoid ? humanoid->GetDirectBodyPitch() : 0.0f; }
    void SetRemotePose(Animation *anim, int frameNum, const Vector3 &position, radian orientation, bool noPos,
                       bool smooth = true, float smoothFactor = 1.0f, float bodyPitch = 0.0f, bool exactRootZ = false) {
    // Inactive players (e.g. just substituted in, before the relay runs) have no
    // humanoid yet; a snapshot pose must not dereference it.
    if (!humanoid) return;
    humanoid->SetRemotePose(anim, frameNum, position, orientation, noPos, smooth, smoothFactor, bodyPitch, exactRootZ);
    }

    // Remote presentation: peer controlling this player per the host snapshot
    // (-1 = AI), used to highlight only the local peer's selected players.
    int GetRemoteOwnerId() const { return remoteOwnerId; }
    void SetRemoteOwnerId(int ownerId) { remoteOwnerId = ownerId; }

    float GetDecayingPositionOffsetLength() { return humanoid->GetDecayingPositionOffsetLength(); }

    virtual void Process();
    virtual void PreparePutBuffers(unsigned long snapshotTime_ms);
    virtual void FetchPutBuffers(unsigned long putTime_ms);
    void Put();

    void ProcessStateBase(EnvState *state);

    void UpdateFullbodyNodes() { humanoid->UpdateFullbodyNodes(); }    bool NeedsModelUpdate() { return humanoid->NeedsModelUpdate(); }
    void UpdateFullbodyModel() { humanoid->UpdateFullbodyModel(); }

    virtual float GetStat(const char *name) const;
    virtual float GetVelocityMultiplier() const;
    float GetMaxVelocity() const;

    const Anim *GetCurrentAnim() { return humanoid->GetCurrentAnim(); }
    const Anim *GetPreviousAnim() { return humanoid->GetPreviousAnim(); }

    void SetLastTouchTime_ms(unsigned long touchTime_ms) { this->lastTouchTime_ms = touchTime_ms; }
    unsigned long GetLastTouchTime_ms() const { return lastTouchTime_ms; }
    void SetLastTouchType(e_TouchType touchType) { this->lastTouchType = touchType; }
    e_TouchType GetLastTouchType() const { return lastTouchType; }
    void SetLastTouchFunctionType(e_FunctionType fnType) { this->lastTouchFunctionType = fnType; }
    e_FunctionType GetLastTouchFunctionType() const { return lastTouchFunctionType; }
    float GetLastTouchBias(int decay_ms, unsigned long time_ms = 0);

    const NodeMap &GetNodeMap() { return humanoid->GetNodeMap(); }

    float GetFatigueFactorInv() const { return fatigueFactorInv; }
    void SetFatigueFactorInv(float value) { fatigueFactorInv = clamp(value, 0.01f, 1.0f); }
    void RelaxFatigue(float howMuch) { fatigueFactorInv += howMuch; fatigueFactorInv = clamp(fatigueFactorInv, 0.01f, 1.0f); }
    float GetConfidenceFactor() const { return confidenceFactor; }

    float GetAverageStat() { return averageStat; }

    virtual void ResetSituation(const Vector3 &focusPos);

  protected:
    Match *match;

    PlayerData *playerData;
    const int id;

    bool debug;

    HumanoidBase *humanoid;
    IController *controller;
    IController *externalController;

    bool isActive;

    int remoteOwnerId;

    unsigned long lastTouchTime_ms;
    e_TouchType lastTouchType;
    e_FunctionType lastTouchFunctionType;

    static int playerCount;

    float fatigueFactorInv;
    float confidenceFactor;

    float averageStat;

    std::vector<Vector3> positionHistoryPerSecond; // resets too (on ResetSituation() calls)

};

#endif
