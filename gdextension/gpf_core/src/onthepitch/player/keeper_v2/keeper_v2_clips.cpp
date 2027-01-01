#include "keeper_v2_clips.hpp"

#include <algorithm>
#include <cmath>

#include "../humanoid/animcollection.hpp"

namespace keeper_v2 {

namespace {

static const char *const kBoneNames[kBoneCount] = {
  "player",
  "body",
  "middle",
  "neck",
  "left_shoulder",
  "left_elbow",
  "right_shoulder",
  "right_elbow",
  "left_thigh",
  "left_knee",
  "left_ankle",
  "right_thigh",
  "right_knee",
  "right_ankle"
};

// Exact rest offsets from build_gpf_rig.py / player.object (1.92 m reference model).
static const float kBoneOffsets[kBoneCount][3] = {
  {  0.000f,  0.000f,  0.000f }, // player
  {  0.000f,  0.000f,  0.960f }, // body
  {  0.000f,  0.000f,  0.150f }, // middle
  {  0.000f, -0.030f,  0.500f }, // neck
  {  0.160f, -0.010f,  0.480f }, // left_shoulder
  { -0.010f,  0.000f, -0.330f }, // left_elbow
  { -0.160f, -0.010f,  0.480f }, // right_shoulder
  {  0.010f,  0.000f, -0.330f }, // right_elbow
  {  0.087f,  0.000f, -0.010f }, // left_thigh
  {  0.000f,  0.000f, -0.420f }, // left_knee
  {  0.000f, -0.040f, -0.440f }, // left_ankle
  { -0.087f,  0.000f, -0.010f }, // right_thigh
  {  0.000f,  0.000f, -0.420f }, // right_knee
  {  0.000f, -0.040f, -0.440f }  // right_ankle
};

static const int kBoneParents[kBoneCount] = {
  -1, // player
   0, // body
   1, // middle
   2, // neck
   2, // left_shoulder
   4, // left_elbow
   2, // right_shoulder
   6, // right_elbow
   1, // left_thigh
   8, // left_knee
   9, // left_ankle
   1, // right_thigh
  11, // right_knee
  12  // right_ankle
};

static std::string NormalizePath(const std::string &s) {
  std::string out = s;
  for (char &c : out) {
    if (c == '\\') c = '/';
  }
  return out;
}

static bool EndsWithPathSegment(const std::string &fullPath, const std::string &pattern) {
  if (fullPath == pattern) return true;
  if (fullPath.size() > pattern.size()) {
    const size_t pos = fullPath.size() - pattern.size();
    if (fullPath.compare(pos, pattern.size(), pattern) == 0 && fullPath[pos - 1] == '/') {
      return true;
    }
  }
  return false;
}

static float FPosMod(float x, float y) {
  if (y <= 0.0f) return 0.0f;
  float r = std::fmod(x, y);
  if (r < 0.0f) r += y;
  return r;
}

static blunted::Quaternion SafeSlerp(const blunted::Quaternion &qa, const blunted::Quaternion &qb, float t) {
  blunted::Quaternion b = qb;
  if (qa.GetDotProduct(b) < 0.0f) {
    b = -b;
  }
  blunted::Quaternion out = qa.GetSlerped(t, b);
  out.Normalize();
  return out;
}

static void SampleTrack(const blunted::NodeAnimation *track, float frameF, int boneIdx,
                        blunted::Vector3 &outPos, blunted::Quaternion &outRot) {
  outPos = KeeperV2Clips::BoneRestOffset(boneIdx);
  outRot = blunted::Quaternion(0.0f, 0.0f, 0.0f, 1.0f);
  if (!track || track->animation.empty()) return;

  const auto &keys = track->animation;
  if (keys.size() == 1) {
    const blunted::KeyFrame &kf = keys.begin()->second;
    if (boneIdx == kBonePlayer) outPos = kf.position;
    else outRot = kf.orientation.GetNormalized();
    return;
  }

  const int hiKey = static_cast<int>(std::ceil(frameF));
  auto itUpper = keys.lower_bound(hiKey);
  if (itUpper == keys.begin()) {
    const blunted::KeyFrame &kf = itUpper->second;
    if (boneIdx == kBonePlayer) outPos = kf.position;
    else outRot = kf.orientation.GetNormalized();
    return;
  }
  if (itUpper == keys.end()) {
    const blunted::KeyFrame &kf = keys.rbegin()->second;
    if (boneIdx == kBonePlayer) outPos = kf.position;
    else outRot = kf.orientation.GetNormalized();
    return;
  }

  auto itLower = itUpper;
  --itLower;
  // Handle exact keyframe hit when frameF is already at itUpper->first
  if (static_cast<float>(itUpper->first) <= frameF + 1e-5f) {
    const blunted::KeyFrame &kf = itUpper->second;
    if (boneIdx == kBonePlayer) outPos = kf.position;
    else outRot = kf.orientation.GetNormalized();
    return;
  }

  const float f0 = static_cast<float>(itLower->first);
  const float f1 = static_cast<float>(itUpper->first);
  const float denom = std::max(1e-5f, f1 - f0);
  const float u = std::clamp((frameF - f0) / denom, 0.0f, 1.0f);

  if (boneIdx == kBonePlayer) {
    outPos = itLower->second.position * (1.0f - u) + itUpper->second.position * u;
  } else {
    outRot = SafeSlerp(itLower->second.orientation.GetNormalized(),
                       itUpper->second.orientation.GetNormalized(), u);
  }
}

static KeeperPose SampleRawClip(const std::array<const blunted::NodeAnimation *, kBoneCount> &tracks, float frameF) {
  KeeperPose pose;
  for (int b = 0; b < kBoneCount; ++b) {
    SampleTrack(tracks[b], frameF, b, pose.bones[b].pos, pose.bones[b].rot);
  }
  return pose;
}

static void BindBoneTracks(const blunted::Animation *anim,
                           std::array<const blunted::NodeAnimation *, kBoneCount> &tracks) {
  tracks.fill(nullptr);
  if (!anim) return;
  auto *mutableAnim = const_cast<blunted::Animation *>(anim);
  const auto &nodeAnims = mutableAnim->GetNodeAnimations();
  for (const blunted::NodeAnimation *na : nodeAnims) {
    if (!na) continue;
    for (int b = 0; b < kBoneCount; ++b) {
      if (na->nodeName == kBoneNames[b]) {
        tracks[b] = na;
        break;
      }
    }
  }
}

} // namespace

KeeperV2Clips::KeeperV2Clips() {
  BuildDefaultRegistry();
}

const char *KeeperV2Clips::BoneName(int boneIdx) {
  if (boneIdx < 0 || boneIdx >= kBoneCount) return "";
  return kBoneNames[boneIdx];
}

blunted::Vector3 KeeperV2Clips::BoneRestOffset(int boneIdx) {
  if (boneIdx < 0 || boneIdx >= kBoneCount) return blunted::Vector3(0.0f);
  return blunted::Vector3(kBoneOffsets[boneIdx][0], kBoneOffsets[boneIdx][1], kBoneOffsets[boneIdx][2]);
}

int KeeperV2Clips::BoneParent(int boneIdx) {
  if (boneIdx < 0 || boneIdx >= kBoneCount) return -1;
  return kBoneParents[boneIdx];
}

KeeperPose KeeperV2Clips::NeutralPose() {
  KeeperPose p;
  for (int b = 0; b < kBoneCount; ++b) {
    p.bones[b].pos = BoneRestOffset(b);
    p.bones[b].rot = blunted::Quaternion(0.0f, 0.0f, 0.0f, 1.0f);
  }
  return p;
}

void KeeperV2Clips::BuildDefaultRegistry() {
  orderedIds_.clear();
  entries_.clear();

  auto add = [&](const char *id, const char *pattern, const char *cat,
                 bool mirror, int diveSign, bool loop, bool halfCycle,
                 int pushoff, int takeoff, int touch, int landing, int getup,
                 bool isCatch, bool needsGetup, float pitchBiasDeg, float natSpeed,
                 int endFrame = 0) {
    KeeperClipEntry e;
    e.id = id;
    e.matchPattern = pattern;
    e.category = cat;
    e.mirror = mirror;
    e.diveSign = diveSign;
    e.loop = loop;
    e.halfCycle = halfCycle;
    e.pushoff = pushoff;
    e.takeoff = takeoff;
    e.touch = touch;
    e.landing = landing;
    e.getup = getup;
    e.endFrame = endFrame;
    e.isCatch = isCatch;
    e.needsGetup = needsGetup;
    e.bodyPitchBiasDeg = pitchBiasDeg;
    e.naturalSpeed = natSpeed;
    orderedIds_.push_back(e.id);
    entries_[e.id] = e;
  };

  // Locomotion & Idle (8 newly bundled Mixamo clips in gpf_data/media/animations/keeper_v2/)
  add("idle",            "keeper_v2/mixamo_gk_idle.anim",          "idle",      false,  0, true,  false,  0,  0,  -1, 462, 462, false, false, 0.0f, 0.00f);
  add("idle_relaxed",    "movement/idle/000_idlelevel1.anim",      "idle",      false,  0, true,  false,  0,  0,  -1, 100, 100, false, false, 0.0f, 0.00f);
  add("idle_ball",       "keeper_v2/mixamo_gk_idle_ball.anim",     "idle_ball", false,  0, true,  false,  0,  0,   1, 333, 333, true,  false, 0.0f, 0.00f);
  add("sidestep_r",      "keeper_v2/mixamo_gk_sidestep.anim",      "sidestep",  false, -1, true,  false,  0,  0,  -1,  50,  50, false, false, 0.0f, 2.90f);
  add("sidestep_l",      "keeper_v2/mixamo_gk_sidestep.anim",      "sidestep",  true,   1, true,  false,  0,  0,  -1,  50,  50, false, false, 0.0f, 2.90f);

  // 8-Way Goalkeeper Jog / Repositioning Loops
  add("jog_strafe_r",    "keeper_v2/mixamo_gk_jog_strafe_r.anim",  "jog",       false, -1, true,  false,  0,  0,  -1,  72,  72, false, false, 0.0f, 2.05f);
  add("jog_strafe_l",    "keeper_v2/mixamo_gk_jog_strafe_r.anim",  "jog",       true,   1, true,  false,  0,  0,  -1,  72,  72, false, false, 0.0f, 2.05f);
  add("jog_back",        "keeper_v2/mixamo_gk_jog_back.anim",      "jog",       false,  0, true,  false,  0,  0,  -1,  78,  78, false, false, 0.0f, 2.05f);

  // Native GPF forward run cycles generated by AnimCollection::GenerateAutoAnims from templates/{dribble,walk}D000.anim
  add("run_fwd",         "autogen [v1 b0] => [v1 b0 a0]",          "jog",       false,  0, true,  true,   0,  0,  -1,  48,  48, false, false, 0.0f, 3.95f);
  add("sprint_fwd",      "autogen [v2 b0] => [v2 b0 a0]",          "jog",       false,  0, true,  true,   0,  0,  -1,  48,  48, false, false, 0.0f, 4.65f);

  add("jog_fwd_diag_l",  "keeper_v2/mixamo_gk_jog_fwd_diag.anim",  "jog",       false,  1, true,  false,  0,  0,  -1,  83,  83, false, false, 0.0f, 2.35f);
  add("jog_fwd_diag_r",  "keeper_v2/mixamo_gk_jog_fwd_diag.anim",  "jog",       true,  -1, true,  false,  0,  0,  -1,  83,  83, false, false, 0.0f, 2.35f);
  add("jog_back_diag_r", "keeper_v2/mixamo_gk_jog_back_diag.anim", "jog",       false, -1, true,  false,  0,  0,  -1,  72,  72, false, false, 0.0f, 2.00f);
  add("jog_back_diag_l", "keeper_v2/mixamo_gk_jog_back_diag.anim", "jog",       true,   1, true,  false,  0,  0,  -1,  72,  72, false, false, 0.0f, 2.00f);

  // Standing / Jumping Catches (untrimmed Mixamo clips in keeper_v2/, audited against real FK keyframes:
  // endFrame cuts dead upright idle-breathing tails so the keeper enters HOLDING_BALL promptly once upright,
  // and catch_out_jump pushoff=56..72 starts from the real crouch dip instead of a 44-frame walk lead-in)
  add("catch_scoop",     "keeper_v2/mixamo_catch_scoop.anim",     "catch_low",  false, 0, false, false, 10, 18,  68, 120, 140, true,  false, 0.0f, 0.00f, 158);
  add("catch_middle",    "keeper_v2/mixamo_catch_middle.anim",    "catch_mid",  false, 0, false, false,  0,  4,  28,  85, 105, true,  false, 0.0f, 0.00f, 172);
  add("catch_head",      "keeper_v2/mixamo_catch_head.anim",      "catch_head", false, 0, false, false,  0,  8,  36,  80,  95, true,  false, 0.0f, 0.00f, 118);
  add("catch_top_jump",  "keeper_v2/mixamo_catch_top_jump.anim",  "catch_high", false, 0, false, false, 16, 32,  72, 110, 135, true,  false, 0.0f, 0.00f, 158);
  add("catch_out_jump",  "keeper_v2/mixamo_catch_out_jump.anim",  "cross",      false, 0, false, false, 56, 72, 112, 152, 175, true,  false, 0.0f, 0.00f, 196);

  // Lob tip-over (untrimmed mixamo_gk_miss.anim in keeper_v2/: getup=95, endFrame=97 exits right
  // after clean upright landing cushion at f=92..97 and cuts the entire waist-slump despair tail f=98+)
  add("tip_over",        "keeper_v2/mixamo_gk_miss.anim",            "tip_over",   false,  1, false, false, 12, 28,  56,  92,  95, false, false, 0.0f, 0.00f,  97);
  add("tip_over_r",      "keeper_v2/mixamo_gk_miss.anim",            "tip_over",   true,  -1, false, false, 12, 28,  56,  92,  95, false, false, 0.0f, 0.00f,  97);

  // Standing Close Parries / Punches (native GPF deflect/idle)
  add("parry_close_l",   "deflect/idle/000_high_deflect_close.anim",     "parry_close", false,  1, false, false, 0,  4, 12, 30, 38, false, false, 0.0f, 0.00f);
  add("parry_close_r",   "deflect/idle/000_high_deflect_close.anim",     "parry_close", true,  -1, false, false, 0,  4, 12, 30, 38, false, false, 0.0f, 0.00f);
  add("parry_side_r",    "deflect/idle/000_high_deflect_sideclose.anim", "parry_close", false, -1, false, false, 4, 12, 29, 48, 58, false, false, 0.0f, 0.00f);
  add("parry_side_l",    "deflect/idle/000_high_deflect_sideclose.anim", "parry_close", true,   1, false, false, 4, 12, 29, 48, 58, false, false, 0.0f, 0.00f);

  // Compact Collapse Saves (untrimmed Mixamo clips in keeper_v2/: starts upright, smooth collapse & get-up;
  // landing=86/88 gives >=18 smooth post-touch airborne frames so fast collapses never freeze mid-air)
  add("collapse_l",      "keeper_v2/mixamo_body_block_compact_l.anim", "collapse", false,  1, false, false,  8, 22, 68,  86, 148, false, false, 0.0f, 0.00f);
  add("collapse_r",      "keeper_v2/mixamo_body_block_compact_r.anim", "collapse", false, -1, false, false,  8, 22, 70,  88, 146, false, false, 0.0f, 0.00f);

  // Low Far Power Dives (untrimmed keeper_v2/mixamo_body_block_far.anim: pushoff=8 starts from softer
  // crouch pelZ=0.71 instead of 0.64, landing=94 avoids mid-air freeze on stretched low dives)
  add("dive_low_l",      "keeper_v2/mixamo_body_block_far.anim",       "dive_low", false,  1, false, false,  8, 30, 70,  94, 165, false, false, 0.0f, 0.00f);
  add("dive_low_r",      "keeper_v2/mixamo_body_block_far.anim",       "dive_low", true,  -1, false, false,  8, 30, 70,  94, 165, false, false, 0.0f, 0.00f);

  // Mid & High Power Dives (untrimmed keeper_v2/mixamo_diving_save_9.anim: explosive push-off & full get-up)
  add("dive_mid_r",          "keeper_v2/mixamo_diving_save_9.anim",    "dive_mid",  false, -1, false, false,  4, 18, 58, 102, 175, false, false,  0.0f, 0.00f);
  add("dive_mid_l",          "keeper_v2/mixamo_diving_save_9.anim",    "dive_mid",  true,   1, false, false,  4, 18, 58, 102, 175, false, false,  0.0f, 0.00f);
  add("dive_high_mixamo_r",  "keeper_v2/mixamo_diving_save_9.anim",    "dive_high", false, -1, false, false,  4, 18, 58, 102, 175, false, false, 30.0f, 0.00f);
  add("dive_high_mixamo_l",  "keeper_v2/mixamo_diving_save_9.anim",    "dive_high", true,   1, false, false,  4, 18, 58, 102, 175, false, false, 30.0f, 0.00f);

  // Legacy High Dive (native GPF, chains into getup_front)
  add("dive_high_gpf_r", "deflect/idle/090_high_deflect_far.anim",        "dive_high_gpf", false, -1, false, false, 4, 14, 31, 68, 83, false, true, 0.0f, 0.00f);
  add("dive_high_gpf_l", "deflect/idle/090_high_deflect_far.anim",        "dive_high_gpf", true,   1, false, false, 4, 14, 31, 68, 83, false, true, 0.0f, 0.00f);

  // External Get-Up clip
  add("getup_front",     "movement_special/idle/special/000_stand_up_from_front.anim", "getup", false, 0, false, false, 0, 0, -1, 0, 0, false, false, 0.0f, 0.00f);

  // Goalkeeper Ball Distribution (exact release frames matching extension,football)
  add("throw_roll",      "pass/idle/special/mixamo_gk_pass_roll.anim",          "distribute", false, 0, false, false, 0, 0,  74, 135, 135, false, false, 0.0f, 0.00f);
  add("throw_overhand",  "highpass/idle/special/mixamo_gk_throw_overhand.anim", "distribute", false, 0, false, false, 0, 0,  90, 155, 155, false, false, 0.0f, 0.00f);
  add("drop_kick",       "highpass/idle/special/mixamo_gk_drop_kick.anim",      "distribute", false, 0, false, false, 0, 0, 103, 175, 175, false, false, 0.0f, 0.00f);
}

bool KeeperV2Clips::BindAnimCollection(const AnimCollection &collection) {
  const std::vector<blunted::Animation *> &anims = collection.GetAnimations();
  resolvedCount_ = 0;

  auto findAnim = [&](const std::string &pattern, bool wantMirror, int &outId) -> const blunted::Animation * {
    outId = -1;
    const std::string normPattern = NormalizePath(pattern);
    for (int i = 0; i < static_cast<int>(anims.size()); ++i) {
      const blunted::Animation *a = anims[i];
      if (!a) continue;
      if (a->IsMirrored() != wantMirror) continue;
      std::string name = NormalizePath(a->GetName());
      if (wantMirror) {
        const std::string suffix = "_mirror";
        if (name.size() >= suffix.size() &&
            name.compare(name.size() - suffix.size(), suffix.size(), suffix) == 0) {
          name.erase(name.size() - suffix.size());
        }
      }
      if (EndsWithPathSegment(name, normPattern)) {
        outId = i;
        return a;
      }
    }
    return nullptr;
  };

  for (const std::string &id : orderedIds_) {
    KeeperClipEntry &e = entries_[id];
    e.animId = -1;
    e.animIdMirror = -1;
    e.anim = nullptr;
    e.animMirror = nullptr;
    e.boneTracks.fill(nullptr);
    e.boneTracksMirror.fill(nullptr);

    e.anim = findAnim(e.matchPattern, e.mirror, e.animId);
    if (!e.anim) continue;
    BindBoneTracks(e.anim, e.boneTracks);

    bool ok = true;
    if (e.halfCycle) {
      e.animMirror = findAnim(e.matchPattern, !e.mirror, e.animIdMirror);
      if (e.animMirror) {
        BindBoneTracks(e.animMirror, e.boneTracksMirror);
        e.halfLen = std::max(1, e.anim->GetFrameCount() - 1);
        e.frameCount = std::max(2, e.halfLen * 2 + 1);
      } else {
        ok = false;
      }
    } else {
      e.frameCount = std::max(1, e.anim->GetFrameCount());
    }

    if (ok) {
      const int lastF = std::max(0, e.anim->GetFrameCount() - 1);
      blunted::Quaternion qDummy;
      SampleTrack(e.boneTracks[kBonePlayer], 0.0f, kBonePlayer, e.root0, qDummy);
      SampleTrack(e.boneTracks[kBonePlayer], static_cast<float>(std::min(e.takeoff, lastF)), kBonePlayer, e.rootTakeoff, qDummy);
      SampleTrack(e.boneTracks[kBonePlayer], static_cast<float>(std::min(e.landing, lastF)), kBonePlayer, e.rootLanding, qDummy);
      SampleTrack(e.boneTracks[kBonePlayer], static_cast<float>(lastF), kBonePlayer, e.rootEnd, qDummy);
      resolvedCount_++;
    }
  }

  auto itIdle = entries_.find("idle");
  if (itIdle != entries_.end()) {
    fallbackEntry_ = itIdle->second;
  }

  bound_ = (resolvedCount_ == static_cast<int>(orderedIds_.size()));
  return bound_;
}

std::vector<std::string> KeeperV2Clips::GetUnresolvedIds() const {
  std::vector<std::string> out;
  for (const std::string &id : orderedIds_) {
    const auto it = entries_.find(id);
    if (it == entries_.end() || it->second.anim == nullptr ||
        (it->second.halfCycle && it->second.animMirror == nullptr)) {
      out.push_back(id);
    }
  }
  return out;
}

const KeeperClipEntry *KeeperV2Clips::FindEntry(const std::string &clipId) const {
  auto it = entries_.find(clipId);
  if (it != entries_.end() && it->second.anim != nullptr) {
    return &it->second;
  }
  return nullptr;
}

const KeeperClipEntry &KeeperV2Clips::GetEntry(const std::string &clipId) const {
  const KeeperClipEntry *found = FindEntry(clipId);
  if (found) return *found;
  auto itIdle = entries_.find("idle");
  if (itIdle != entries_.end()) return itIdle->second;
  return fallbackEntry_;
}

KeeperPose KeeperV2Clips::SamplePoseLocal(const std::string &clipId, float frameF) const {
  const KeeperClipEntry &rec = GetEntry(clipId);
  if (!rec.anim) return NeutralPose();

  if (rec.halfCycle && rec.animMirror) {
    const float hlen = static_cast<float>(std::max(1, rec.halfLen));
    const float f2 = FPosMod(frameF, hlen * 2.0f);
    const bool useMirror = (f2 >= hlen);
    const float subF = useMirror ? (f2 - hlen) : f2;
    KeeperPose poseH = SampleRawClip(useMirror ? rec.boneTracksMirror : rec.boneTracks, subF);
    const blunted::Vector3 rawH = poseH.bones[kBonePlayer].pos;
    blunted::Vector3 r0h = rec.root0;
    blunted::Vector3 r1h = rec.rootEnd;
    if (useMirror) {
      r0h.coords[0] = -r0h.coords[0];
      r1h.coords[0] = -r1h.coords[0];
    }
    const float u = subF / hlen;
    const blunted::Vector3 linH = r0h * (1.0f - u) + r1h * u;
    // Strip forward (Y) stride acceleration wave on autogen half-cycle run/sprint loops so
    // constant-velocity rush-outs move silky-smooth without ±1 m/s per-stride lurching.
    poseH.bones[kBonePlayer].pos = blunted::Vector3(rawH.coords[0] - linH.coords[0],
                                                    0.0f,
                                                    rawH.coords[2]);
    return poseH;
  }

  const float fc = static_cast<float>(std::max(1, rec.anim->GetFrameCount() - 1));
  const float f = rec.loop ? FPosMod(frameF, fc) : std::clamp(frameF, 0.0f, fc);
  KeeperPose pose = SampleRawClip(rec.boneTracks, f);
  const blunted::Vector3 rawRoot = pose.bones[kBonePlayer].pos;
  if (rec.loop) {
    const float u = f / fc;
    const blunted::Vector3 lin = rec.root0 * (1.0f - u) + rec.rootEnd * u;
    pose.bones[kBonePlayer].pos = blunted::Vector3(rawRoot.coords[0] - lin.coords[0],
                                                   rawRoot.coords[1] - lin.coords[1],
                                                   rawRoot.coords[2]);
  } else {
    pose.bones[kBonePlayer].pos = blunted::Vector3(0.0f, 0.0f, rawRoot.coords[2]);
  }
  return pose;
}

blunted::Vector3 KeeperV2Clips::SampleAuthoredRoot(const std::string &clipId, float frameF) const {
  const KeeperClipEntry &rec = GetEntry(clipId);
  if (!rec.anim) return blunted::Vector3(0.0f);
  const float fc = static_cast<float>(std::max(1, rec.anim->GetFrameCount() - 1));
  const float f = rec.loop ? FPosMod(frameF, fc) : std::clamp(frameF, 0.0f, fc);
  blunted::Vector3 pos;
  blunted::Quaternion qDummy;
  SampleTrack(rec.boneTracks[kBonePlayer], f, kBonePlayer, pos, qDummy);
  return pos;
}

KeeperPose KeeperV2Clips::BlendPoses(const KeeperPose &poseA, const KeeperPose &poseB, float alpha) {
  const float t = std::clamp(alpha, 0.0f, 1.0f);
  if (t <= 0.0001f) return poseA;
  if (t >= 0.9999f) return poseB;
  KeeperPose out;
  for (int b = 0; b < kBoneCount; ++b) {
    out.bones[b].pos = poseA.bones[b].pos * (1.0f - t) + poseB.bones[b].pos * t;
    out.bones[b].rot = SafeSlerp(poseA.bones[b].rot, poseB.bones[b].rot, t);
  }
  return out;
}

} // namespace keeper_v2
