// written by bastiaan konings schuiling 2008 - 2015
// this work is public domain. the code is undocumented, scruffy, untested, and should generally not be used for anything important.
// i do not offer support, so don't ask. to be used for inspiration :)

#ifndef _HPP_OFFICIALS
#define _HPP_OFFICIALS

#include "player/humanoid/animcollection.hpp"

class PlayerBase;
class PlayerOfficial;
class PlayerData;

class Officials {

  public:
    Officials(Match *match, blunted::IntrusivePtr<Node> fullbodySourceNode, std::map<Vector3, Vector3> &colorCoords, blunted::IntrusivePtr < Resource<Surface> > kit, std::shared_ptr<AnimCollection> animCollection);
    virtual ~Officials();

    void GetPlayers(std::vector<PlayerBase*> &players);
    PlayerOfficial *GetReferee() { return referee; }
    PlayerOfficial *GetLinesmanNorth() { return linesmen[0]; }
    PlayerOfficial *GetLinesmanSouth() { return linesmen[1]; }

    // Host simulation state: card to show (0 none, 2 yellow, 3 red) and whether
    // the referee's Special animation is mirrored. The thin client receives the
    // same decision in snapshots instead of deriving it from Referee.
    void GetCurrentCardState(int &cardType, bool &mirror);
    void SetRemoteCardState(int cardType, bool mirror) { remoteCardType = cardType; remoteCardMirror = mirror; }

    virtual void Process();
    virtual void PreparePutBuffers(unsigned long snapshotTime_ms);
    virtual void FetchPutBuffers(unsigned long putTime_ms);
    virtual void Put();

    blunted::IntrusivePtr<Geometry> GetYellowCardGeom() { return yellowCard; }
    blunted::IntrusivePtr<Geometry> GetRedCardGeom() { return redCard; }

  protected:
    Match *match;

    PlayerOfficial *referee;
    PlayerOfficial *linesmen[2];
    PlayerData *playerData;

    blunted::IntrusivePtr<Geometry> yellowCard;
    blunted::IntrusivePtr<Geometry> redCard;

    int remoteCardType;
    bool remoteCardMirror;

};

#endif
