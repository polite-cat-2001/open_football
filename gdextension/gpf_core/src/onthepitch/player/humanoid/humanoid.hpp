// written by bastiaan konings schuiling 2008 - 2015
// this work is public domain. the code is undocumented, scruffy, untested, and should generally not be used for anything important.
// i do not offer support, so don't ask. to be used for inspiration :)

#ifndef _HPP_HUMANOID
#define _HPP_HUMANOID

#include "../../../gamedefines.hpp"

#include "humanoidbase.hpp"

using namespace blunted;

class Player;
class Team;

class Humanoid : public HumanoidBase {

  public:
    Humanoid(Player *player, blunted::IntrusivePtr<Node> humanoidSourceNode, blunted::IntrusivePtr<Node> fullbodySourceNode, std::map<Vector3, Vector3> &colorCoords, std::shared_ptr<AnimCollection> animCollection, blunted::IntrusivePtr<Node> fullbodyTargetNode, blunted::IntrusivePtr < Resource<Surface> > kit, int bodyUpdatePhaseOffset);
    virtual ~Humanoid();

    Player *CastPlayer() const;

    virtual void Process();

    virtual void CalculateGeomOffsets();

    bool TouchPending() { return (currentAnim->frameNum < currentAnim->touchFrame) ? true : false; }
    bool TouchAnim() { return (currentAnim->touchFrame != -1) ? true : false; }
    Vector3 GetTouchPos() { return currentAnim->touchPos; }
    int GetTouchFrame() { return currentAnim->touchFrame; }
    int GetCurrentFrame() { return currentAnim->frameNum; }
    bool HasSetPieceLaunch() const { return currentAnim && currentAnim->originatingCommand.touchInfo.useSetPieceLaunch; }
    Vector3 GetSetPieceLaunch() const { return currentAnim ? currentAnim->originatingCommand.touchInfo.setPieceLaunch : Vector3(0); }

    void SelectRetainAnim();

    // Forced free-kick wall jump (spec §10, #34): play the dedicated Special clip off the ball.
    // TeamAIController calls this once per wall; the next Process picks it up as a command.
    void ForceFreeKickWallJump();

    // Forced one-off emotion clip (penalty shootout): a Special command prepended to the next
    // controller batch, same path as the wall jump, so it also plays for a human-controlled player.
    // type maps to e_FunctionType_Special specialvar1 (1 = happy, 2 = sad/inverse), madeGoal to
    // specialvar2 (2 = the scorer's extreme celebration).
    void ForceEmotion(int emotionType, int madeGoal);

    virtual void ResetSituation(const Vector3 &focusPos);

  protected:
    // Goalkeeper layer (spec §8, #31): hard-clamp the keeper to his penalty area while he holds
    // the ball (Hands). Shifts the animation origin so the clamp persists across frames.
    void ClampKeeperToBox();
    float GetHasteFactor(bool considerOpponentProximity = true) const;
    virtual bool SelectAnim(const PlayerCommand &command, e_InterruptAnim localInterruptAnim, bool preferPassAndShot = false); // returns false on no applicable anim found
    bool NeedTouch(int animID, const PlayerCommand &command);
    float GetBodyBallDistanceAdvantage_deprecated(const Animation *anim, const Vector3 &animTouchMovement, const Vector3 &touchMovement, const Vector3 &incomingMovement, const Vector3 &outgoingMovement, radian outgoingAngle, /*const Vector3 &animBallToBall2D, */const Vector3 &bodyPos, const Vector3 &FFO, const Vector3 &animBallPos2D, const Vector3 &actualBallPos2D, const Vector3 &ballMovement2D, float radiusFactor, float radiusCheatDistance, float decayPow, bool debug = false) const;
    float GetBodyBallDistanceAdvantage(const Animation *anim, e_FunctionType functionType, const Vector3 &animTouchMovement, const Vector3 &touchMovement, const Vector3 &incomingMovement, const Vector3 &outgoingMovement, radian outgoingAngle, /*const Vector3 &animBallToBall2D, */const Vector3 &bodyPos, const Vector3 &FFO, const Vector3 &animBallPos2D, const Vector3 &actualBallPos2D, const Vector3 &ballMovement2D, float radiusFactor, float radiusCheatDistance, float decayPow, bool debug = false) const;
    signed int GetBestCheatableAnimID(const DataSet &sortedDataSet, bool useDesiredMovement, const Vector3 &desiredDirection, float desiredVelocityFloat, bool useDesiredBodyDirection, const Vector3 &desiredBodyDirectionRel, std::vector<Vector3> &positions_ret, int &animTouchFrame_ret, float &radiusOffset_ret, Vector3 &touchPos_ret, Vector3 &fullActionSmuggle_ret, Vector3 &actionSmuggle_ret, radian &rotationSmuggle_ret, float hasteFactor, e_InterruptAnim localInterruptAnim, const TouchInfo &touchInfo, bool preferPassAndShot = false) const;
    Vector3 CalculateMovementSmuggle(const Vector3 &desiredDirection, float desiredVelocityFloat);
    Vector3 GetBestPossibleTouch(const Vector3 &desiredTouch, e_FunctionType functionType);

    Team *team;

    bool freeKickWallJumpPending; // a forced wall-jump Special command waits to be picked up in Process
    bool forcedEmotionPending;    // a forced emotion Special command waits to be picked up in Process
    int forcedEmotionType;        // specialvar1: 1 = happy, 2 = sad/inverse
    int forcedEmotionMadeGoal;    // specialvar2: 2 = the scorer's extreme celebration
    bool lastArenaCurlWasMixamo = false; // Arena-only variety state: alternates Mixamo & native curl clips

    mutable int stat_GetBodyBallDistanceAdvantage_RadiusDeny;
    mutable int stat_GetBodyBallDistanceAdvantage_DistanceDeny;

};

#endif
