// Two-way coupled XPBD European-box goal net simulation.
// See box_net_sim.hpp for architecture details.

#include "box_net_sim.hpp"

#include <algorithm>
#include <cmath>
#include <cstdint>
#include <unordered_map>

#if defined(__SSE2__) || defined(_M_X64) || defined(_M_AMD64)
#include <emmintrin.h>
#define BOXNET_USE_SSE2 1
#else
#define BOXNET_USE_SSE2 0
#endif

namespace boxnet {

namespace {

inline Vec3 operator+(const Vec3 &a, const Vec3 &b) {
  return Vec3(a.x + b.x, a.y + b.y, a.z + b.z);
}

inline Vec3 operator-(const Vec3 &a, const Vec3 &b) {
  return Vec3(a.x - b.x, a.y - b.y, a.z - b.z);
}

inline Vec3 operator*(const Vec3 &a, float s) {
  return Vec3(a.x * s, a.y * s, a.z * s);
}

inline Vec3 &operator+=(Vec3 &a, const Vec3 &b) {
  a.x += b.x; a.y += b.y; a.z += b.z;
  return a;
}

inline Vec3 &operator-=(Vec3 &a, const Vec3 &b) {
  a.x -= b.x; a.y -= b.y; a.z -= b.z;
  return a;
}

inline float LengthSq(const Vec3 &v) {
  return v.x * v.x + v.y * v.y + v.z * v.z;
}

inline float Length(const Vec3 &v) {
  return std::sqrt(LengthSq(v));
}

inline float Dot(const Vec3 &a, const Vec3 &b) {
  return a.x * b.x + a.y * b.y + a.z * b.z;
}

inline Vec3 Cross(const Vec3 &a, const Vec3 &b) {
  return Vec3(
      a.y * b.z - a.z * b.y,
      a.z * b.x - a.x * b.z,
      a.x * b.y - a.y * b.x);
}

inline float Lerp(float a, float b, float t) {
  return a + (b - a) * t;
}

inline float Clamp(float v, float lo, float hi) {
  return std::max(lo, std::min(hi, v));
}

// Exact closest point on triangle (a, b, c) to point p (Ericson, Real-Time Collision Detection).
// Outputs barycentric coordinates (u, v, w) >= 0 with u + v + w = 1.
Vec3 ClosestPointOnTriangle(const Vec3 &p,
                            const Vec3 &a,
                            const Vec3 &b,
                            const Vec3 &c,
                            float &outU,
                            float &outV,
                            float &outW) {
  const Vec3 ab = b - a;
  const Vec3 ac = c - a;
  const Vec3 ap = p - a;
  const float d1 = Dot(ab, ap);
  const float d2 = Dot(ac, ap);
  if (d1 <= 0.0f && d2 <= 0.0f) {
    outU = 1.0f; outV = 0.0f; outW = 0.0f;
    return a;
  }

  const Vec3 bp = p - b;
  const float d3 = Dot(ab, bp);
  const float d4 = Dot(ac, bp);
  if (d3 >= 0.0f && d4 <= d3) {
    outU = 0.0f; outV = 1.0f; outW = 0.0f;
    return b;
  }

  const float vc = d1 * d4 - d3 * d2;
  if (vc <= 0.0f && d1 >= 0.0f && d3 <= 0.0f) {
    const float v = d1 / (d1 - d3);
    outU = 1.0f - v; outV = v; outW = 0.0f;
    return a + ab * v;
  }

  const Vec3 cp = p - c;
  const float d5 = Dot(ab, cp);
  const float d6 = Dot(ac, cp);
  if (d6 >= 0.0f && d5 <= d6) {
    outU = 0.0f; outV = 0.0f; outW = 1.0f;
    return c;
  }

  const float vb = d5 * d2 - d1 * d6;
  if (vb <= 0.0f && d2 >= 0.0f && d6 <= 0.0f) {
    const float w = d2 / (d2 - d6);
    outU = 1.0f - w; outV = 0.0f; outW = w;
    return a + ac * w;
  }

  const float va = d3 * d6 - d5 * d4;
  if (va <= 0.0f && (d4 - d3) >= 0.0f && (d5 - d6) >= 0.0f) {
    const float w = (d4 - d3) / ((d4 - d3) + (d5 - d6));
    outU = 0.0f; outV = 1.0f - w; outW = w;
    return b + (c - b) * w;
  }

  const float denom = 1.0f / (va + vb + vc);
  const float v = vb * denom;
  const float w = vc * denom;
  outU = 1.0f - v - w;
  outV = v;
  outW = w;
  return a + ab * v + ac * w;
}

uint64_t QuantizePosKey(const Vec3 &p) {
  const int64_t qx = static_cast<int64_t>(std::llround(p.x * 2000.0f)) + 100000;
  const int64_t qy = static_cast<int64_t>(std::llround(p.y * 2000.0f)) + 100000;
  const int64_t qz = static_cast<int64_t>(std::llround(p.z * 2000.0f)) + 100000;
  return (static_cast<uint64_t>(qx & 0x1FFFFF) << 42) |
         (static_cast<uint64_t>(qy & 0x1FFFFF) << 21) |
         (static_cast<uint64_t>(qz & 0x1FFFFF));
}

uint64_t EdgeKey(int a, int b) {
  const uint32_t lo = static_cast<uint32_t>(std::min(a, b));
  const uint32_t hi = static_cast<uint32_t>(std::max(a, b));
  return (static_cast<uint64_t>(lo) << 32) | static_cast<uint64_t>(hi);
}

} // namespace

void BoxNetSim::Build(float width, float height, float depth, const Params &params) {
  params_ = params;
  width_ = width;
  height_ = height;
  depth_ = depth;

  pos_.clear();
  prev_.clear();
  vel_.clear();
  eqPos_.clear();
  invMass_.clear();
  pinned_.clear();
  edges_.clear();
  edgeBlocks_.clear();
  tethers_.clear();
  triangles_.clear();
  renderBinds_.clear();
  renderUVs_.clear();
  renderIndices_.clear();
  renderEdges_.clear();

  const float hw = width * 0.5f;
  const int wDiv = params_.wDiv;
  const int hDiv = params_.hDiv;
  const int dDiv = params_.dDiv;

  std::unordered_map<uint64_t, int> vertexMap;
  std::unordered_map<uint64_t, int> edgeMap;

  auto getOrAddParticle = [&](const Vec3 &p) -> int {
    const uint64_t key = QuantizePosKey(p);
    auto it = vertexMap.find(key);
    if (it != vertexMap.end()) return it->second;
    const int idx = static_cast<int>(pos_.size());
    vertexMap.emplace(key, idx);
    pos_.push_back(p);
    prev_.push_back(p);
    vel_.push_back(Vec3(0.0f, 0.0f, 0.0f));
    // Pin ONLY front opening (posts & crossbar, z == 0) and bottom ground bar (y == 0).
    // All internal seams and the rear top corners are FREE so waves flow seamlessly across panels!
    const bool onFrontFrame = (p.z <= 1e-3f);
    const bool onGroundBar = (p.y <= 1e-3f);
    const bool isPinned = onFrontFrame || onGroundBar;
    pinned_.push_back(isPinned ? 1 : 0);
    invMass_.push_back(isPinned ? 0.0f : 1.0f);
    return idx;
  };

  auto addEdge = [&](int a, int b, float slackScale, float compliance, float damping) {
    if (a == b) return;
    if (pinned_[a] && pinned_[b]) return;
    const uint64_t key = EdgeKey(a, b);
    auto it = edgeMap.find(key);
    const float geomLen = Length(pos_[a] - pos_[b]);
    if (geomLen <= 1e-5f) return;
    if (it != edgeMap.end()) {
      Edge &existing = edges_[it->second];
      existing.restLen = std::min(existing.restLen, geomLen * slackScale);
      existing.restLenSq = existing.restLen * existing.restLen;
      existing.minLen = existing.restLen * 0.42f;
      existing.minLenSq = existing.minLen * existing.minLen;
      existing.compliance = std::min(existing.compliance, compliance);
      return;
    }
    Edge e;
    e.a = a;
    e.b = b;
    e.restLen = geomLen * slackScale;
    e.restLenSq = e.restLen * e.restLen;
    e.minLen = e.restLen * 0.42f;
    e.minLenSq = e.minLen * e.minLen;
    e.compliance = compliance;
    e.damping = damping;
    e.tensionOnly = true;
    edgeMap.emplace(key, static_cast<int>(edges_.size()));
    edges_.push_back(e);
  };

  auto isRearHeadline = [&](const Vec3 &pa, const Vec3 &pb) -> bool {
    return (std::fabs(pa.y - height) < 1e-3f && std::fabs(pb.y - height) < 1e-3f &&
            std::fabs(pa.z - depth) < 1e-3f && std::fabs(pb.z - depth) < 1e-3f);
  };

  auto isTopSideRope = [&](const Vec3 &pa, const Vec3 &pb) -> bool {
    return (std::fabs(pa.y - height) < 1e-3f && std::fabs(pb.y - height) < 1e-3f &&
            std::fabs(std::fabs(pa.x) - hw) < 1e-3f &&
            std::fabs(std::fabs(pb.x) - hw) < 1e-3f);
  };

  // Build 4 panels in exact GpfGoalNets UV order: 0=Back, 1=Top, 2=Left, 3=Right.
  // Physics runs on a 2x coarser welded cage (21x7x7) for < 0.20 ms/tick @ 800 Hz XPBD,
  // while the render mesh stays full 42x14x14 (1740 welded verts) via exact bilinear skinning.
  auto addPanel = [&](int uDiv, int vDiv, bool flipWinding, bool isRoof,
                      auto pointFn) {
    const int simU = std::max(1, uDiv / 2);
    const int simV = std::max(1, vDiv / 2);
    const int sCols = simU + 1;
    const int sRows = simV + 1;
    std::vector<int> grid(sCols * sRows, 0);
    for (int j = 0; j < sRows; ++j) {
      const float sv = static_cast<float>(j) / static_cast<float>(simV);
      for (int i = 0; i < sCols; ++i) {
        const float su = static_cast<float>(i) / static_cast<float>(simU);
        const Vec3 p = pointFn(su, sv);
        grid[j * sCols + i] = getOrAddParticle(p);
      }
    }

    // Structural horizontal (i -> i+1) and vertical (j -> j+1) twine edges on the sim cage (zero shear!).
    for (int j = 0; j < sRows; ++j) {
      for (int i = 0; i < sCols; ++i) {
        const int p0 = grid[j * sCols + i];
        if (i + 1 < sCols) {
          const int p1 = grid[j * sCols + (i + 1)];
          float sl = isRoof ? params_.roofSlack : params_.wallHorizSlack;
          float comp = params_.twineCompliance;
          if (isRearHeadline(pos_[p0], pos_[p1])) {
            sl = 1.000f;
            comp = params_.headlineCompliance;
          } else if (isTopSideRope(pos_[p0], pos_[p1])) {
            sl = 1.000f;
            comp = params_.twineCompliance * 0.5f;
          }
          addEdge(p0, p1, sl, comp, params_.twineStretchDamping);
        }
        if (j + 1 < sRows) {
          const int p2 = grid[(j + 1) * sCols + i];
          float sl = isRoof ? params_.roofSlack : params_.wallVertSlack;
          float comp = params_.twineCompliance;
          if (isTopSideRope(pos_[p0], pos_[p2])) {
            sl = 1.000f;
            comp = params_.twineCompliance * 0.5f;
          }
          addEdge(p0, p2, sl, comp, params_.twineStretchDamping);
        }
      }
    }

    // Physics triangles with guaranteed OUTWARD normal winding.
    for (int j = 0; j < simV; ++j) {
      for (int i = 0; i < simU; ++i) {
        const int a = grid[j * sCols + i];
        const int b = grid[j * sCols + i + 1];
        const int c = grid[(j + 1) * sCols + i + 1];
        const int d = grid[(j + 1) * sCols + i];
        if (!flipWinding) {
          triangles_.push_back(Triangle{a, b, c});
          triangles_.push_back(Triangle{a, c, d});
        } else {
          triangles_.push_back(Triangle{a, c, b});
          triangles_.push_back(Triangle{a, d, c});
        }
      }
    }

    // Full-resolution 42x14x14 render topology (UVs, outward indices, structural wireframe edges, bilinear binds).
    const int rCols = uDiv + 1;
    const int rRows = vDiv + 1;
    const int renderBase = static_cast<int>(renderBinds_.size());
    for (int j = 0; j < rRows; ++j) {
      const float fv = static_cast<float>(j) * static_cast<float>(simV) / static_cast<float>(vDiv);
      const int iv0 = std::min(static_cast<int>(fv), simV - 1);
      const int iv1 = iv0 + 1;
      const float tv = fv - static_cast<float>(iv0);
      for (int i = 0; i < rCols; ++i) {
        const float fu = static_cast<float>(i) * static_cast<float>(simU) / static_cast<float>(uDiv);
        const int iu0 = std::min(static_cast<int>(fu), simU - 1);
        const int iu1 = iu0 + 1;
        const float tu = fu - static_cast<float>(iu0);
        RenderBind bind;
        bind.p00 = grid[iv0 * sCols + iu0];
        bind.p10 = grid[iv0 * sCols + iu1];
        bind.p01 = grid[iv1 * sCols + iu0];
        bind.p11 = grid[iv1 * sCols + iu1];
        bind.w00 = (1.0f - tu) * (1.0f - tv);
        bind.w10 = tu * (1.0f - tv);
        bind.w01 = (1.0f - tu) * tv;
        bind.w11 = tu * tv;
        renderBinds_.push_back(bind);
        renderUVs_.push_back(static_cast<float>(i));
        renderUVs_.push_back(static_cast<float>(j));
      }
    }

    for (int j = 0; j < vDiv; ++j) {
      for (int i = 0; i < uDiv; ++i) {
        const int ra = renderBase + j * rCols + i;
        const int rb = ra + 1;
        const int rc = renderBase + (j + 1) * rCols + i + 1;
        const int rd = renderBase + (j + 1) * rCols + i;
        if (!flipWinding) {
          renderIndices_.push_back(ra);
          renderIndices_.push_back(rb);
          renderIndices_.push_back(rc);
          renderIndices_.push_back(ra);
          renderIndices_.push_back(rc);
          renderIndices_.push_back(rd);
        } else {
          renderIndices_.push_back(ra);
          renderIndices_.push_back(rc);
          renderIndices_.push_back(rb);
          renderIndices_.push_back(ra);
          renderIndices_.push_back(rd);
          renderIndices_.push_back(rc);
        }
      }
    }

    for (int j = 0; j < rRows; ++j) {
      for (int i = 0; i < rCols; ++i) {
        const int r0 = renderBase + j * rCols + i;
        if (i + 1 < rCols) {
          renderEdges_.push_back(r0);
          renderEdges_.push_back(r0 + 1);
        }
        if (j + 1 < rRows) {
          renderEdges_.push_back(r0);
          renderEdges_.push_back(r0 + rCols);
        }
      }
    }
  };

  // Back: z = depth, u = x (-hw..+hw), v = y (0..H), natural cross = +z (outward)
  addPanel(wDiv, hDiv, false, false, [hw, height, depth](float su, float sv) {
    return Vec3(Lerp(-hw, hw, su), Lerp(0.0f, height, sv), depth);
  });
  // Top: y = H, u = x (-hw..+hw), v = z (0..D), natural cross = -y (inward -> flip!)
  addPanel(wDiv, dDiv, true, true, [hw, height, depth](float su, float sv) {
    return Vec3(Lerp(-hw, hw, su), height, Lerp(0.0f, depth, sv));
  });
  // Left: x = -hw, u = z (0..D), v = y (0..H), natural cross = -x (outward)
  addPanel(dDiv, hDiv, false, false, [hw, height, depth](float su, float sv) {
    return Vec3(-hw, Lerp(0.0f, height, sv), Lerp(0.0f, depth, su));
  });
  // Right: x = +hw, u = z (0..D), v = y (0..H), natural cross = -x (inward -> flip!)
  addPanel(dDiv, hDiv, true, false, [hw, height, depth](float su, float sv) {
    return Vec3(hw, Lerp(0.0f, height, sv), Lerp(0.0f, depth, su));
  });

  // Compute physical lumped particle masses from tributary triangle area * area density.
  std::vector<float> mass(pos_.size(), 0.0f);
  for (const Triangle &tri : triangles_) {
    const Vec3 e1 = pos_[tri.b] - pos_[tri.a];
    const Vec3 e2 = pos_[tri.c] - pos_[tri.a];
    const float area = 0.5f * Length(Cross(e1, e2));
    const float mThird = (area * params_.netAreaDensity) / 3.0f;
    mass[tri.a] += mThird;
    mass[tri.b] += mThird;
    mass[tri.c] += mThird;
  }
  for (size_t i = 0; i < pos_.size(); ++i) {
    if (pinned_[i]) {
      invMass_[i] = 0.0f;
    } else {
      const float m = std::max(0.002f, mass[i]);
      invMass_[i] = 1.0f / m;
    }
  }

  // Attach elastic stanchion tension cords to the two rear top corners (-hw, H, D) and (+hw, H, D).
  for (float sx : {-1.0f, 1.0f}) {
    const Vec3 corner(sx * hw, height, depth);
    auto it = vertexMap.find(QuantizePosKey(corner));
    if (it != vertexMap.end()) {
      Tether t;
      t.particle = it->second;
      t.anchor = Vec3(sx * (hw + 0.55f), height + 0.26f, depth + 0.55f);
      t.restLen = Length(t.anchor - corner) * params_.cordPretension;
      t.restLenSq = t.restLen * t.restLen;
      t.compliance = params_.cordCompliance;
      t.damping = params_.cordDamping;
      tethers_.push_back(t);
    }
  }

  BuildColoredEdgeBlocks();

  built_ = true;
  ballInsideGoal_ = false;
  ballSideInit_ = false;

  // Pre-settle under gravity into calm static equilibrium so frame 0 has no drop bounce.
  const float savedQuad = params_.airDragQuad;
  const float savedLin = params_.airDragLinear;
  params_.airDragLinear = 6.0f;
  params_.airDragQuad = 0.25f;
  for (int tick = 0; tick < 180; ++tick) {
    StepCoupled(Vector3(0.0f, 1.0f, -10.0f), Vector3(0.0f, 0.0f, 0.0f), false, 0.01f);
  }
  params_.airDragQuad = savedQuad;
  params_.airDragLinear = savedLin;

  for (size_t i = 0; i < pos_.size(); ++i) {
    vel_[i] = Vec3(0.0f, 0.0f, 0.0f);
    prev_[i] = pos_[i];
  }
  eqPos_ = pos_;
}

void BoxNetSim::Reset() {
  if (!built_) return;
  pos_ = eqPos_;
  prev_ = eqPos_;
  std::fill(vel_.begin(), vel_.end(), Vec3(0.0f, 0.0f, 0.0f));
  ballInsideGoal_ = false;
  ballSideInit_ = false;
}

void BoxNetSim::ObserveBallPosition(const Vector3 &ballPos) {
  if (!built_) return;
  UpdateBallSideState(Vec3(ballPos));
}

void BoxNetSim::UpdateBallSideState(const Vec3 &bPos) {
  const float hw = width_ * 0.5f;
  const float colRadius = params_.ballRadius + 0.012f;

  // Teleport guard: if the ball jumped > 1.5 m since last observation, treat as a fresh state
  // so we never draw a phantom swept segment across the goal mouth.
  if (ballSideInit_ && LengthSq(bPos - lastBallPos_) > 2.25f) {
    ballInsideGoal_ = false;
    ballSideInit_ = false;
  }

  // The ONLY valid exit from inside the goal is back out the open front mouth (z < 0).
  if (bPos.z < -colRadius - 0.08f) {
    ballInsideGoal_ = false;
    ballSideInit_ = true;
    lastBallPos_ = bPos;
    return;
  }

  // Only reset on far outer bounds if we were NOT already inside the goal;
  // an inside ball must never invert sideSign to outward (+1) mid-impact!
  if (!ballInsideGoal_ &&
      (std::fabs(bPos.x) > hw + 1.1f ||
       bPos.y > height_ + 1.1f ||
       bPos.z > depth_ + 1.5f)) {
    ballSideInit_ = true;
    lastBallPos_ = bPos;
    return;
  }

  if (!ballInsideGoal_) {
    if (ballSideInit_) {
      // Continuous tracking: a ball can ONLY legally enter the goal from IN FRONT of the
      // goal line (lastBallPos_.z <= 0.02f) through the open front mouth — NEVER sideways
      // through an indented side net or downward through a sagging roof net!
      if (lastBallPos_.z <= 0.02f) {
        // 1a. Approaching strictly inside the open mouth corridor (starts at -colRadius so
        //     shots grazing the front edge of the roof/side net from inside the mouth already
        //     use inward normal before z crosses 0).
        const bool curInMouth = (std::fabs(bPos.x) < hw - 0.01f) &&
                                (bPos.y < height_ - 0.01f) &&
                                (bPos.y >= -0.15f);
        const bool prevInMouth = (std::fabs(lastBallPos_.x) < hw - 0.01f) &&
                                 (lastBallPos_.y < height_ - 0.01f) &&
                                 (lastBallPos_.y >= -0.15f);
        if (curInMouth && prevInMouth && bPos.z >= -colRadius && bPos.z <= 0.02f) {
          ballInsideGoal_ = true;
        }

        // 1b. Swept segment crossing across the open goal mouth plane z = 0 (handles fast
        //     shots and woodwork post/crossbar deflections that cross z = 0 in a single tick).
        if (!ballInsideGoal_ && bPos.z > 0.0f) {
          const float dz = bPos.z - lastBallPos_.z;
          const float t = (dz > 1e-5f) ? Clamp((0.0f - lastBallPos_.z) / dz, 0.0f, 1.0f) : 1.0f;
          const float xCross = Lerp(lastBallPos_.x, bPos.x, t);
          const float yCross = Lerp(lastBallPos_.y, bPos.y, t);
          const bool crossedMouth = (std::fabs(xCross) < hw &&
                                     yCross < height_ &&
                                     yCross >= -0.15f);
          // Also catch a post/crossbar ricochet whose bounced endpoint lands strictly inside
          // the mouth (well clear of the 0.18 m post/bar radius) right behind z = 0.
          const bool postRicochetIn = (bPos.z <= 0.60f &&
                                       std::fabs(bPos.x) < hw - 0.16f &&
                                       bPos.y < height_ - 0.16f &&
                                       bPos.y >= -0.15f);
          if (crossedMouth || postRicochetIn) {
            ballInsideGoal_ = true;
          }
        }
      }
    } else {
      // Uninitialized / post-teleport ball placed directly inside the goal box
      // (e.g. after keeper deflection inside the goal).
      if (std::fabs(bPos.x) < hw - 0.01f &&
          bPos.y >= -0.15f &&
          bPos.y < height_ - 0.01f &&
          bPos.z > -colRadius &&
          bPos.z < depth_ - 0.01f) {
        ballInsideGoal_ = true;
      }
    }
  }

  ballSideInit_ = true;
  lastBallPos_ = bPos;
}

void BoxNetSim::GatherCandidateTrianglesSwept(const Vec3 &bStart, const Vec3 &bEnd, float pad) {
  candidateTris_.clear();
  const float qMinX = std::min(bStart.x, bEnd.x) - pad;
  const float qMaxX = std::max(bStart.x, bEnd.x) + pad;
  const float qMinY = std::min(bStart.y, bEnd.y) - pad;
  const float qMaxY = std::max(bStart.y, bEnd.y) + pad;
  const float qMinZ = std::min(bStart.z, bEnd.z) - pad;
  const float qMaxZ = std::max(bStart.z, bEnd.z) + pad;

  const Vec3 *pos = pos_.data();
  const Triangle *tris = triangles_.data();
  const int numTris = static_cast<int>(triangles_.size());
  for (int ti = 0; ti < numTris; ++ti) {
    const Triangle &tri = tris[ti];
    const Vec3 &pa = pos[tri.a];
    const Vec3 &pb = pos[tri.b];
    const Vec3 &pc = pos[tri.c];

    const float minX = std::min(pa.x, std::min(pb.x, pc.x));
    const float maxX = std::max(pa.x, std::max(pb.x, pc.x));
    if (qMaxX < minX || qMinX > maxX) continue;

    const float minY = std::min(pa.y, std::min(pb.y, pc.y));
    const float maxY = std::max(pa.y, std::max(pb.y, pc.y));
    if (qMaxY < minY || qMinY > maxY) continue;

    const float minZ = std::min(pa.z, std::min(pb.z, pc.z));
    const float maxZ = std::max(pa.z, std::max(pb.z, pc.z));
    if (qMaxZ < minZ || qMinZ > maxZ) continue;

    candidateTris_.push_back(ti);
  }
}

void BoxNetSim::BuildColoredEdgeBlocks() {
  edgeBlocks_.clear();
  if (edges_.empty()) return;

  // Deterministic greedy graph coloring: edges sharing an unpinned vertex get distinct colors.
  // Inside each color, 4 edges can be solved in parallel with zero aliasing hazards.
  const size_t pCount = pos_.size();
  std::vector<std::vector<int>> colorEdges;
  std::vector<std::vector<uint8_t>> colorUsed;

  for (size_t ei = 0; ei < edges_.size(); ++ei) {
    const Edge &e = edges_[ei];
    const bool pinA = pinned_[e.a] != 0;
    const bool pinB = pinned_[e.b] != 0;
    size_t chosen = colorEdges.size();
    for (size_t c = 0; c < colorEdges.size(); ++c) {
      if ((pinA || !colorUsed[c][e.a]) && (pinB || !colorUsed[c][e.b])) {
        chosen = c;
        break;
      }
    }
    if (chosen == colorEdges.size()) {
      colorEdges.emplace_back();
      colorUsed.emplace_back(pCount, 0);
    }
    colorEdges[chosen].push_back(static_cast<int>(ei));
    if (!pinA) colorUsed[chosen][e.a] = 1;
    if (!pinB) colorUsed[chosen][e.b] = 1;
  }

  for (const std::vector<int> &bucket : colorEdges) {
    for (size_t i = 0; i < bucket.size(); i += 4) {
      EdgeBlock4 blk{};
      for (int lane = 0; lane < 4; ++lane) {
        if (i + lane < bucket.size()) {
          const Edge &e = edges_[bucket[i + lane]];
          blk.a[lane] = e.a;
          blk.b[lane] = e.b;
          blk.wa[lane] = invMass_[e.a];
          blk.wb[lane] = invMass_[e.b];
          blk.wSum[lane] = blk.wa[lane] + blk.wb[lane];
          blk.restLen[lane] = e.restLen;
          blk.restLenSq[lane] = e.restLenSq;
          blk.minLen[lane] = e.minLen;
          blk.minLenSq[lane] = e.minLenSq;
          blk.compliance[lane] = e.compliance;
          blk.damping[lane] = e.damping;
        } else {
          // Inactive padding lane: pinned vertex 0 with zero invMass and restLen = 1e9 so it never fires.
          blk.a[lane] = 0;
          blk.b[lane] = 0;
          blk.wa[lane] = 0.0f;
          blk.wb[lane] = 0.0f;
          blk.wSum[lane] = 1.0f;
          blk.restLen[lane] = 1e6f;
          blk.restLenSq[lane] = 1e12f;
          blk.minLen[lane] = 0.0f;
          blk.minLenSq[lane] = -1.0f;
          blk.compliance[lane] = 0.0f;
          blk.damping[lane] = 0.0f;
        }
      }
      edgeBlocks_.push_back(blk);
    }
  }
}

void BoxNetSim::SolveEdgeBlock4(const EdgeBlock4 &blk, float invH2) {
  Vec3 *pos = pos_.data();
  const Vec3 *prev = prev_.data();

#if BOXNET_USE_SSE2
  const Vec3 &pa0 = pos[blk.a[0]], &pa1 = pos[blk.a[1]], &pa2 = pos[blk.a[2]], &pa3 = pos[blk.a[3]];
  const Vec3 &pb0 = pos[blk.b[0]], &pb1 = pos[blk.b[1]], &pb2 = pos[blk.b[2]], &pb3 = pos[blk.b[3]];

  const __m128 dx = _mm_set_ps(pa3.x - pb3.x, pa2.x - pb2.x, pa1.x - pb1.x, pa0.x - pb0.x);
  const __m128 dy = _mm_set_ps(pa3.y - pb3.y, pa2.y - pb2.y, pa1.y - pb1.y, pa0.y - pb0.y);
  const __m128 dz = _mm_set_ps(pa3.z - pb3.z, pa2.z - pb2.z, pa1.z - pb1.z, pa0.z - pb0.z);
  const __m128 dSq = _mm_add_ps(_mm_add_ps(_mm_mul_ps(dx, dx), _mm_mul_ps(dy, dy)), _mm_mul_ps(dz, dz));

  const __m128 restLenSq = _mm_load_ps(blk.restLenSq);
  const __m128 minLenSq = _mm_load_ps(blk.minLenSq);
  const __m128 epsSq = _mm_set1_ps(1e-12f);

  const __m128 stretchMask = _mm_cmpgt_ps(dSq, restLenSq);
  const __m128 collapseMask = _mm_and_ps(_mm_cmplt_ps(dSq, minLenSq), _mm_cmpgt_ps(dSq, epsSq));
  const __m128 activeMask = _mm_or_ps(stretchMask, collapseMask);
  const int activeBits = _mm_movemask_ps(activeMask);
  if (activeBits == 0) return;

  // Fast 23-bit accurate reciprocal sqrt (rsqrt + 1 Newton-Raphson step) for 4 edges simultaneously.
  const __m128 safeDSq = _mm_max_ps(dSq, epsSq);
  __m128 invD = _mm_rsqrt_ps(safeDSq);
  const __m128 half = _mm_set1_ps(0.5f);
  const __m128 threeHalves = _mm_set1_ps(1.5f);
  invD = _mm_mul_ps(invD, _mm_sub_ps(threeHalves, _mm_mul_ps(_mm_mul_ps(half, safeDSq), _mm_mul_ps(invD, invD))));
  const __m128 d = _mm_mul_ps(safeDSq, invD);

  const __m128 restLen = _mm_load_ps(blk.restLen);
  const __m128 minLen = _mm_load_ps(blk.minLen);
  const __m128 comp = _mm_load_ps(blk.compliance);
  const __m128 damp = _mm_load_ps(blk.damping);
  const __m128 wSum = _mm_load_ps(blk.wSum);
  const __m128 vInvH2 = _mm_set1_ps(invH2);

  // Select stretch vs collapse parameters branchlessly.
  const __m128 isStr = _mm_cmpgt_ps(d, restLen);
  const __m128 isCol = _mm_andnot_ps(isStr, _mm_cmplt_ps(d, minLen));
  const __m128 valid = _mm_and_ps(_mm_or_ps(isStr, isCol), _mm_cmpgt_ps(dSq, epsSq));

  const __m128 targetLen = _mm_or_ps(_mm_and_ps(isStr, restLen), _mm_andnot_ps(isStr, minLen));
  const __m128 C = _mm_sub_ps(d, targetLen);
  const __m128 compScale = _mm_or_ps(_mm_and_ps(isStr, _mm_set1_ps(1.0f)), _mm_andnot_ps(isStr, _mm_set1_ps(40.0f)));
  const __m128 alphaTilde = _mm_mul_ps(_mm_mul_ps(comp, compScale), vInvH2);
  const __m128 gamma = _mm_and_ps(isStr, damp);

  const __m128 nx = _mm_mul_ps(dx, invD);
  const __m128 ny = _mm_mul_ps(dy, invD);
  const __m128 nz = _mm_mul_ps(dz, invD);

  const Vec3 &pra0 = prev[blk.a[0]], &pra1 = prev[blk.a[1]], &pra2 = prev[blk.a[2]], &pra3 = prev[blk.a[3]];
  const Vec3 &prb0 = prev[blk.b[0]], &prb1 = prev[blk.b[1]], &prb2 = prev[blk.b[2]], &prb3 = prev[blk.b[3]];

  const __m128 rdx = _mm_set_ps((pa3.x - pra3.x) - (pb3.x - prb3.x),
                                (pa2.x - pra2.x) - (pb2.x - prb2.x),
                                (pa1.x - pra1.x) - (pb1.x - prb1.x),
                                (pa0.x - pra0.x) - (pb0.x - prb0.x));
  const __m128 rdy = _mm_set_ps((pa3.y - pra3.y) - (pb3.y - prb3.y),
                                (pa2.y - pra2.y) - (pb2.y - prb2.y),
                                (pa1.y - pra1.y) - (pb1.y - prb1.y),
                                (pa0.y - pra0.y) - (pb0.y - prb0.y));
  const __m128 rdz = _mm_set_ps((pa3.z - pra3.z) - (pb3.z - prb3.z),
                                (pa2.z - pra2.z) - (pb2.z - prb2.z),
                                (pa1.z - pra1.z) - (pb1.z - prb1.z),
                                (pa0.z - pra0.z) - (pb0.z - prb0.z));
  const __m128 dampTerm = _mm_mul_ps(gamma, _mm_add_ps(_mm_add_ps(_mm_mul_ps(nx, rdx), _mm_mul_ps(ny, rdy)), _mm_mul_ps(nz, rdz)));

  const __m128 denom = _mm_add_ps(_mm_mul_ps(_mm_add_ps(_mm_set1_ps(1.0f), gamma), wSum), alphaTilde);
  const __m128 safeDenom = _mm_max_ps(denom, _mm_set1_ps(1e-9f));
  const __m128 negNum = _mm_sub_ps(_mm_setzero_ps(), _mm_add_ps(C, dampTerm));
  const __m128 dl = _mm_and_ps(valid, _mm_div_ps(negNum, safeDenom));

  const __m128 wa = _mm_load_ps(blk.wa);
  const __m128 wb = _mm_load_ps(blk.wb);
  const __m128 sa = _mm_mul_ps(wa, dl);
  const __m128 sb = _mm_mul_ps(wb, dl);

  alignas(16) float dax[4], day[4], daz[4], dbx[4], dby[4], dbz[4];
  _mm_store_ps(dax, _mm_mul_ps(nx, sa));
  _mm_store_ps(day, _mm_mul_ps(ny, sa));
  _mm_store_ps(daz, _mm_mul_ps(nz, sa));
  _mm_store_ps(dbx, _mm_mul_ps(nx, sb));
  _mm_store_ps(dby, _mm_mul_ps(ny, sb));
  _mm_store_ps(dbz, _mm_mul_ps(nz, sb));

  if (activeBits & 1) {
    pos[blk.a[0]].x += dax[0]; pos[blk.a[0]].y += day[0]; pos[blk.a[0]].z += daz[0];
    pos[blk.b[0]].x -= dbx[0]; pos[blk.b[0]].y -= dby[0]; pos[blk.b[0]].z -= dbz[0];
  }
  if (activeBits & 2) {
    pos[blk.a[1]].x += dax[1]; pos[blk.a[1]].y += day[1]; pos[blk.a[1]].z += daz[1];
    pos[blk.b[1]].x -= dbx[1]; pos[blk.b[1]].y -= dby[1]; pos[blk.b[1]].z -= dbz[1];
  }
  if (activeBits & 4) {
    pos[blk.a[2]].x += dax[2]; pos[blk.a[2]].y += day[2]; pos[blk.a[2]].z += daz[2];
    pos[blk.b[2]].x -= dbx[2]; pos[blk.b[2]].y -= dby[2]; pos[blk.b[2]].z -= dbz[2];
  }
  if (activeBits & 8) {
    pos[blk.a[3]].x += dax[3]; pos[blk.a[3]].y += day[3]; pos[blk.a[3]].z += daz[3];
    pos[blk.b[3]].x -= dbx[3]; pos[blk.b[3]].y -= dby[3]; pos[blk.b[3]].z -= dbz[3];
  }
#else
  for (int lane = 0; lane < 4; ++lane) {
    const float wa = blk.wa[lane];
    const float wb = blk.wb[lane];
    if (wa + wb <= 0.0f) continue;
    Vec3 &pa = pos[blk.a[lane]];
    Vec3 &pb = pos[blk.b[lane]];
    const float dx = pa.x - pb.x;
    const float dy = pa.y - pb.y;
    const float dz = pa.z - pb.z;
    const float dSq = dx * dx + dy * dy + dz * dz;
    if (dSq <= blk.restLenSq[lane] && dSq >= blk.minLenSq[lane]) continue;
    if (dSq <= 1e-12f) continue;
    const float d = std::sqrt(dSq);
    float C = 0.0f;
    float alphaTilde = blk.compliance[lane] * invH2;
    float gamma = 0.0f;
    if (d > blk.restLen[lane]) {
      C = d - blk.restLen[lane];
      gamma = blk.damping[lane];
    } else if (d < blk.minLen[lane]) {
      C = d - blk.minLen[lane];
      alphaTilde = (blk.compliance[lane] * 40.0f) * invH2;
    } else {
      continue;
    }
    const float invD = 1.0f / d;
    const float nx = dx * invD;
    const float ny = dy * invD;
    const float nz = dz * invD;
    const float denom = (1.0f + gamma) * blk.wSum[lane] + alphaTilde;
    if (denom <= 1e-9f) continue;
    float dampTerm = 0.0f;
    if (gamma > 0.0f) {
      const Vec3 &pra = prev[blk.a[lane]];
      const Vec3 &prb = prev[blk.b[lane]];
      dampTerm = gamma * (nx * ((pa.x - pra.x) - (pb.x - prb.x)) +
                          ny * ((pa.y - pra.y) - (pb.y - prb.y)) +
                          nz * ((pa.z - pra.z) - (pb.z - prb.z)));
    }
    const float dl = (-C - dampTerm) / denom;
    if (wa > 0.0f) {
      pa.x += nx * (wa * dl); pa.y += ny * (wa * dl); pa.z += nz * (wa * dl);
    }
    if (wb > 0.0f) {
      pb.x -= nx * (wb * dl); pb.y -= ny * (wb * dl); pb.z -= nz * (wb * dl);
    }
  }
#endif
}

inline void BoxNetSim::SolveEdgeConstraint(const Edge &e, float invH2) {
  Vec3 *pos = pos_.data();
  const Vec3 *prev = prev_.data();
  const float *invM = invMass_.data();

  const int ia = e.a;
  const int ib = e.b;
  const float wa = invM[ia];
  const float wb = invM[ib];
  const float wSum = wa + wb;
  if (wSum <= 0.0f) return;

  Vec3 &pa = pos[ia];
  Vec3 &pb = pos[ib];
  const float dx = pa.x - pb.x;
  const float dy = pa.y - pb.y;
  const float dz = pa.z - pb.z;
  const float dSq = dx * dx + dy * dy + dz * dz;

  // Fast slack-rope early out: skips sqrt and division for ~75% of edges!
  if (e.tensionOnly && dSq <= e.restLenSq && dSq >= e.minLenSq) {
    return;
  }
  if (dSq <= 1e-12f) return;

  const float d = std::sqrt(dSq);
  float C = 0.0f;
  float alphaTilde = e.compliance * invH2;
  float gamma = 0.0f;

  if (d > e.restLen) {
    C = d - e.restLen;
    gamma = e.damping;
  } else if (!e.tensionOnly || d < e.minLen) {
    const float minLen = e.tensionOnly ? e.minLen : e.restLen;
    C = d - minLen;
    alphaTilde = (e.compliance * 40.0f) * invH2;
    gamma = 0.0f;
  } else {
    return;
  }

  const float invD = 1.0f / d;
  const float nx = dx * invD;
  const float ny = dy * invD;
  const float nz = dz * invD;

  const float denom = (1.0f + gamma) * wSum + alphaTilde;
  if (denom <= 1e-9f) return;

  float dampTerm = 0.0f;
  if (gamma > 0.0f) {
    const Vec3 &pra = prev[ia];
    const Vec3 &prb = prev[ib];
    const float rdx = (pa.x - pra.x) - (pb.x - prb.x);
    const float rdy = (pa.y - pra.y) - (pb.y - prb.y);
    const float rdz = (pa.z - pra.z) - (pb.z - prb.z);
    dampTerm = gamma * (nx * rdx + ny * rdy + nz * rdz);
  }

  const float dl = (-C - dampTerm) / denom;
  if (wa > 0.0f) {
    const float sa = wa * dl;
    pa.x += nx * sa;
    pa.y += ny * sa;
    pa.z += nz * sa;
  }
  if (wb > 0.0f) {
    const float sb = wb * dl;
    pb.x -= nx * sb;
    pb.y -= ny * sb;
    pb.z -= nz * sb;
  }
}

inline void BoxNetSim::SolveTetherConstraint(const Tether &t, float invH2) {
  const float wp = invMass_[t.particle];
  if (wp <= 0.0f) return;

  Vec3 &p = pos_[t.particle];
  const float dx = p.x - t.anchor.x;
  const float dy = p.y - t.anchor.y;
  const float dz = p.z - t.anchor.z;
  const float dSq = dx * dx + dy * dy + dz * dz;
  if (dSq <= t.restLenSq || dSq <= 1e-12f) return;

  const float d = std::sqrt(dSq);
  const float invD = 1.0f / d;
  const float nx = dx * invD;
  const float ny = dy * invD;
  const float nz = dz * invD;
  const float C = d - t.restLen;
  const float alphaTilde = t.compliance * invH2;
  const float gamma = t.damping;
  const Vec3 &pr = prev_[t.particle];
  const float dampTerm = gamma * (nx * (p.x - pr.x) + ny * (p.y - pr.y) + nz * (p.z - pr.z));

  const float denom = (1.0f + gamma) * wp + alphaTilde;
  if (denom <= 1e-9f) return;

  const float dl = (-C - dampTerm) / denom;
  const float sp = wp * dl;
  p.x += nx * sp;
  p.y += ny * sp;
  p.z += nz * sp;
}

bool BoxNetSim::SolveBallTriangleContact(const Triangle &tri,
                                         Vec3 &bPos,
                                         const Vec3 &bPrev,
                                         float wb,
                                         float sideSign,
                                         float colRadius,
                                         float invH2,
                                         bool applyFriction) {
  Vec3 &pa = pos_[tri.a];
  Vec3 &pb = pos_[tri.b];
  Vec3 &pc = pos_[tri.c];

  const Vec3 crossN = Cross(pb - pa, pc - pa);
  const float area2 = Length(crossN);
  if (area2 < 1e-6f) return false;
  const Vec3 outN = crossN * (1.0f / area2);
  const Vec3 sideN = outN * sideSign;

  float u = 0.0f, v = 0.0f, w = 0.0f;
  const Vec3 q = ClosestPointOnTriangle(bPos, pa, pb, pc, u, v, w);
  const Vec3 diff = bPos - q;
  const float distSq = LengthSq(diff);
  const float signedProj = Dot(diff, sideN);

  Vec3 n;
  float penetration = 0.0f;
  if (signedProj >= 0.0f) {
    if (distSq >= colRadius * colRadius) return false;
    const float dist = std::sqrt(distSq);
    n = (dist > 1e-5f) ? (diff * (1.0f / dist)) : sideN;
    if (Dot(n, sideN) < 0.20f) {
      if (distSq >= (colRadius * 0.85f) * (colRadius * 0.85f)) {
        return false;
      }
      if (!ballInsideGoal_ && q.z <= 0.05f) {
        return false;
      }
      n = sideN;
    }
    penetration = colRadius - dist;
  } else {
    const float backDepth = -signedProj;
    // Decompose distance into perpendicular (backDepth) vs tangential offset off the triangle.
    // Requiring tangDist <= 0.04 m closes every shared edge/vertex seam while preventing
    // distant triangles (e.g. z = 0.36) from grabbing a ball 0.5 m away tangentially!
    const float tangDistSq = std::max(0.0f, distSq - backDepth * backDepth);
    if (tangDistSq > 0.04f * 0.04f) {
      return false;
    }
    const Vec3 qPrev = prev_[tri.a] * u + prev_[tri.b] * v + prev_[tri.c] * w;
    const float prevProj = Dot(bPrev - qPrev, sideN);
    if (ballInsideGoal_) {
      const float maxBack = (prevProj >= -0.02f) ? 0.45f : 0.25f;
      if (backDepth > maxBack) {
        return false;
      }
      n = sideN;
      penetration = colRadius + backDepth;
    } else {
      if (q.z <= 0.05f) {
        return false;
      }
      const float maxBack = (prevProj >= -0.02f) ? 0.40f : 0.22f;
      if (backDepth > maxBack) {
        return false;
      }
      n = sideN;
      penetration = colRadius + backDepth;
    }
  }

  const float maxPen = ballInsideGoal_ ? (colRadius + 0.30f) : (colRadius + 0.25f);
  penetration = std::min(penetration, maxPen);
  if (penetration <= 1e-6f) return false;

  const float wa = invMass_[tri.a];
  const float wbb = invMass_[tri.b];
  const float wc = invMass_[tri.c];
  const float wTri = u * u * wa + v * v * wbb + w * w * wc;
  const float wTotal = wb + wTri;
  if (wTotal <= 1e-9f) return false;

  const float alphaTilde = params_.contactCompliance * invH2;
  const float lambda = penetration / (wTotal + alphaTilde);

  bPos += n * (wb * lambda);
  if (wa > 0.0f) pa -= n * (u * wa * lambda);
  if (wbb > 0.0f) pb -= n * (v * wbb * lambda);
  if (wc > 0.0f) pc -= n * (w * wc * lambda);

  if (applyFriction && params_.contactFriction > 0.0f) {
    const Vec3 qPrev = prev_[tri.a] * u + prev_[tri.b] * v + prev_[tri.c] * w;
    const Vec3 qNow = pa * u + pb * v + pc * w;
    const Vec3 relDisp = (bPos - bPrev) - (qNow - qPrev);
    const float relN = Dot(relDisp, n);
    const Vec3 relT = relDisp - n * relN;
    const float relTLen = Length(relT);
    if (relTLen > 1e-6f) {
      const float maxSlipCorr = params_.contactFriction * lambda;
      const float corrMag = std::min(relTLen / wTotal, maxSlipCorr);
      const Vec3 tDir = relT * (1.0f / relTLen);
      bPos -= tDir * (wb * corrMag);
      if (wa > 0.0f) pa += tDir * (u * wa * corrMag);
      if (wbb > 0.0f) pb += tDir * (v * wbb * corrMag);
      if (wc > 0.0f) pc += tDir * (w * wc * corrMag);
    }
  }

  return true;
}

void BoxNetSim::SolveCapsuleCollisions(const std::vector<Capsule> &capsules) {
  if (capsules.empty()) return;
  const int n = static_cast<int>(pos_.size());
  Vec3 *pos = pos_.data();
  const uint8_t *pinned = pinned_.data();
  for (const Capsule &cap : capsules) {
    const Vec3 ca(cap.a);
    const Vec3 cb(cap.b);
    const Vec3 ab = cb - ca;
    const float abLenSq = LengthSq(ab);
    const float r = cap.radius;
    const float rSq = r * r;
    const float minX = std::min(ca.x, cb.x) - r;
    const float maxX = std::max(ca.x, cb.x) + r;
    const float minY = std::min(ca.y, cb.y) - r;
    const float maxY = std::max(ca.y, cb.y) + r;
    const float minZ = std::min(ca.z, cb.z) - r;
    const float maxZ = std::max(ca.z, cb.z) + r;

    for (int i = 0; i < n; ++i) {
      if (pinned[i]) continue;
      Vec3 &p = pos[i];
      if (p.x < minX || p.x > maxX ||
          p.y < minY || p.y > maxY ||
          p.z < minZ || p.z > maxZ) {
        continue;
      }
      float t = 0.0f;
      if (abLenSq > 1e-6f) {
        t = Clamp(Dot(p - ca, ab) / abLenSq, 0.0f, 1.0f);
      }
      const Vec3 c = ca + ab * t;
      const Vec3 d = p - c;
      const float dSq = LengthSq(d);
      if (dSq < rSq) {
        const float dist = std::sqrt(dSq);
        const Vec3 nDir = (dist > 1e-5f) ? (d * (1.0f / dist)) : Vec3(0.0f, 0.0f, 1.0f);
        p = c + nDir * r;
      }
    }
  }
}

void BoxNetSim::SolveStepInternal(Vec3 &bPos,
                                  Vec3 &bVel,
                                  bool ballActive,
                                  float dt,
                                  const std::vector<Capsule> &capsules,
                                  bool &outTouched,
                                  float &outMaxImpact) {
  outTouched = false;
  outMaxImpact = 0.0f;
  if (!built_ || dt <= 0.0f) return;

  const float hw = width_ * 0.5f;
  const bool ballNearGoal =
      ballActive &&
      (std::fabs(bPos.x) < hw + 1.8f) &&
      (bPos.y < height_ + 1.8f) &&
      (bPos.z > -1.4f && bPos.z < depth_ + 2.2f);

  const int baseSubsteps = std::max(1, params_.substeps);
  int substeps = baseSubsteps;
  if (ballNearGoal) {
    const float stepDist = Length(bVel) * dt;
    if (stepDist > 0.20f) {
      substeps = std::min(16, std::max(baseSubsteps, static_cast<int>(std::ceil(stepDist / 0.025f))));
    }
  }
  const float h = dt / static_cast<float>(substeps);
  const float invH = 1.0f / h;
  const float invH2 = invH * invH;
  const int n = static_cast<int>(pos_.size());
  const int blkCount = static_cast<int>(edgeBlocks_.size());
  const float wb = 1.0f / std::max(0.05f, params_.ballMass);
  const float colRadius = params_.ballRadius + 0.012f;

  // Gather candidate triangles once per tick using a generous swept ball AABB,
  // and track its bounds so a sharp corner bounce mid-tick triggers an automatic re-gather.
  const float candPad = colRadius + 0.55f;
  Vec3 candMin(0.0f, 0.0f, 0.0f);
  Vec3 candMax(0.0f, 0.0f, 0.0f);
  auto gatherForSpan = [&](const Vec3 &s0, const Vec3 &s1) {
    GatherCandidateTrianglesSwept(s0, s1, candPad);
    candMin = Vec3(std::min(s0.x, s1.x) - candPad,
                   std::min(s0.y, s1.y) - candPad,
                   std::min(s0.z, s1.z) - candPad);
    candMax = Vec3(std::max(s0.x, s1.x) + candPad,
                   std::max(s0.y, s1.y) + candPad,
                   std::max(s0.z, s1.z) + candPad);
  };
  if (ballNearGoal) {
    gatherForSpan(bPos, bPos + bVel * dt);
  } else {
    candidateTris_.clear();
  }

  Vec3 *pos = pos_.data();
  Vec3 *prev = prev_.data();
  Vec3 *vel = vel_.data();
  const uint8_t *pinned = pinned_.data();
  const EdgeBlock4 *blocks = edgeBlocks_.data();
  const float gravH = params_.gravity * h;
  const float dragLin = params_.airDragLinear;
  const float dragQuad = params_.airDragQuad;

  for (int sub = 0; sub < substeps; ++sub) {
    // 1. Predict cloth particles under gravity + quadratic/linear aerodynamic drag.
    for (int i = 0; i < n; ++i) {
      if (pinned[i]) {
        prev[i] = pos[i];
        vel[i] = Vec3(0.0f, 0.0f, 0.0f);
        continue;
      }
      Vec3 &v = vel[i];
      const float spdSq = v.x * v.x + v.y * v.y + v.z * v.z;
      if (spdSq > 1e-10f) {
        const float spd = std::sqrt(spdSq);
        const float x = (dragLin + dragQuad * spd) * h;
        const float dragFactor = 1.0f / (1.0f + x + 0.5f * x * x);
        v.x *= dragFactor;
        v.y *= dragFactor;
        v.z *= dragFactor;
      }
      v.y -= gravH;
      prev[i] = pos[i];
      pos[i].x += v.x * h;
      pos[i].y += v.y * h;
      pos[i].z += v.z * h;
    }

    // 2. Predict ball over substep.
    const Vec3 bPrev = bPos;
    if (ballActive) {
      bPos += bVel * h;
      // Keep ball above turf inside the goal so downward headers/volleys can never
      // duck underneath the pinned ground bar (y == 0) of the back or side net.
      if (ballInsideGoal_ && bPos.y < params_.ballRadius) {
        bPos.y = params_.ballRadius;
        if (bVel.y < 0.0f) {
          bVel.y = -bVel.y * 0.55f;
        }
      }
      UpdateBallSideState(bPos);
      // Re-gather candidate triangles if a mid-tick bounce carried the ball near the AABB edge.
      if (ballNearGoal &&
          (bPos.x < candMin.x + colRadius || bPos.x > candMax.x - colRadius ||
           bPos.y < candMin.y + colRadius || bPos.y > candMax.y - colRadius ||
           bPos.z < candMin.z + colRadius || bPos.z > candMax.z - colRadius)) {
        const float remDt = static_cast<float>(substeps - sub) * h;
        gatherForSpan(bPos, bPos + bVel * remDt);
      }
    }

    bool subBallTouched = false;
    const float sideSign = ballInsideGoal_ ? -1.0f : 1.0f;

    // 3. Interleaved symmetric Gauss-Seidel XPBD iterations.
    const int iters = std::max(1, params_.solverIterations);
    const bool hasCands = !candidateTris_.empty();
    for (int it = 0; it < iters; ++it) {
      if (hasCands) {
        const bool applyFric = (it == iters - 1);
        for (int ti : candidateTris_) {
          if (SolveBallTriangleContact(triangles_[ti], bPos, bPrev, wb, sideSign,
                                       colRadius, invH2, applyFric)) {
            subBallTouched = true;
          }
        }
      }

      if ((it & 1) == 0) {
        for (int k = 0; k < blkCount; ++k) {
          SolveEdgeBlock4(blocks[k], invH2);
        }
      } else {
        for (int k = blkCount - 1; k >= 0; --k) {
          SolveEdgeBlock4(blocks[k], invH2);
        }
      }

      for (const Tether &t : tethers_) {
        SolveTetherConstraint(t, invH2);
      }

      for (int i = 0; i < n; ++i) {
        if (!pinned[i] && pos[i].y < 0.008f) {
          pos[i].y = 0.008f;
        }
      }
    }

    // Resolve player/keeper capsules BEFORE final ball-triangle projection so a diving
    // keeper cannot push net triangles past the ball and strand it outside the net.
    if (!capsules.empty()) {
      SolveCapsuleCollisions(capsules);
    }

    // Final contact projection so ball never visually clips through the net.
    if (hasCands) {
      for (int ti : candidateTris_) {
        if (SolveBallTriangleContact(triangles_[ti], bPos, bPrev, wb, sideSign,
                                     colRadius, invH2, false)) {
          subBallTouched = true;
        }
      }
    }

    // Hard containment safety envelope for balls inside the goal: the XPBD net naturally
    // pouches up to ~0.55-0.68 m on thunderbolts; this guarantees zero tunneling even under
    // extreme speeds, capsule pinches, or corner folds.
    bool hitSafetyEnvelope = false;
    if (ballActive && ballInsideGoal_ && bPos.z > 0.05f) {
      const float maxStretch = 0.68f;
      if (bPos.z > depth_ + maxStretch) {
        bPos.z = depth_ + maxStretch;
        if (bVel.z > 0.0f) bVel.z = -bVel.z * 0.25f;
        hitSafetyEnvelope = true;
      }
      if (bPos.x > hw + maxStretch) {
        bPos.x = hw + maxStretch;
        if (bVel.x > 0.0f) bVel.x = -bVel.x * 0.25f;
        hitSafetyEnvelope = true;
      } else if (bPos.x < -(hw + maxStretch)) {
        bPos.x = -(hw + maxStretch);
        if (bVel.x < 0.0f) bVel.x = -bVel.x * 0.25f;
        hitSafetyEnvelope = true;
      }
      if (bPos.y > height_ + maxStretch) {
        bPos.y = height_ + maxStretch;
        if (bVel.y > 0.0f) bVel.y = -bVel.y * 0.25f;
        hitSafetyEnvelope = true;
      }
      if (hitSafetyEnvelope) {
        subBallTouched = true;
      }
    } else if (ballActive && !ballInsideGoal_ && bPos.z > 0.15f) {
      // Symmetric outside barrier: an outside ball can deform the side/roof/back netting
      // inward by up to 0.55 m, but can never rip through from outside into the goal interior.
      // Compare bPrev against the actual outer walls so a ball sliding along a side net near
      // the rear corner is always repelled out of the side wall rather than released into the back.
      const float maxIndent = 0.55f;
      const float coreX = hw - maxIndent;
      const float coreY = height_ - maxIndent;
      const float coreZ = depth_ - maxIndent;
      if (std::fabs(bPos.x) < coreX && bPos.y < coreY && bPos.z < coreZ) {
        const float dPosX = hw - bPrev.x;
        const float dNegX = hw + bPrev.x;
        const float dTopY = height_ - bPrev.y;
        const float dBackZ = depth_ - bPrev.z;
        const float minD = std::min(std::min(dPosX, dNegX), std::min(dTopY, dBackZ));
        if (minD == dPosX) {
          bPos.x = coreX;
          if (bVel.x < 0.0f) bVel.x = -bVel.x * 0.25f;
        } else if (minD == dNegX) {
          bPos.x = -coreX;
          if (bVel.x > 0.0f) bVel.x = -bVel.x * 0.25f;
        } else if (minD == dTopY) {
          bPos.y = coreY;
          if (bVel.y < 0.0f) bVel.y = -bVel.y * 0.25f;
        } else {
          bPos.z = coreZ;
          if (bVel.z < 0.0f) bVel.z = -bVel.z * 0.25f;
        }
        hitSafetyEnvelope = true;
        subBallTouched = true;
      }
    }

    // 4. Derive cloth velocities from XPBD displacement.
    for (int i = 0; i < n; ++i) {
      if (pinned[i]) {
        vel[i] = Vec3(0.0f, 0.0f, 0.0f);
      } else {
        vel[i].x = (pos[i].x - prev[i].x) * invH;
        vel[i].y = (pos[i].y - prev[i].y) * invH;
        vel[i].z = (pos[i].z - prev[i].z) * invH;
      }
    }

    // 5. Derive ball velocity ONLY when net contact occurred.
    if (subBallTouched) {
      outTouched = true;
      const float preSpeed = Length(bVel);
      if (preSpeed > outMaxImpact) outMaxImpact = preSpeed;
      if (!hitSafetyEnvelope) {
        bVel = (bPos - bPrev) * invH;
        // Passive rope netting cannot add kinetic energy to the ball; cap against any
        // stiff positional projection spike (e.g. grazing a pinned frame node).
        const float maxAllowedSpeed = std::max(preSpeed, 1.5f);
        const float postSpeed = Length(bVel);
        if (postSpeed > maxAllowedSpeed && postSpeed > 1e-5f) {
          bVel = bVel * (maxAllowedSpeed / postSpeed);
        }
      } else {
        // Gentle net drag on safety-envelope catch.
        bVel = bVel * 0.85f;
      }

      if (bPos.y < params_.ballRadius) {
        bPos.y = params_.ballRadius;
        if (bVel.y < 0.0f) {
          bVel.y = -bVel.y * 0.52f;
        }
      }
    }
  }
}

StepResult BoxNetSim::StepCoupled(const Vector3 &ballPos,
                                  const Vector3 &ballVel,
                                  bool ballActive,
                                  float dt,
                                  const std::vector<Capsule> &capsules) {
  Vec3 bPos(ballPos);
  Vec3 bVel(ballVel);
  StepResult res;
  SolveStepInternal(bPos, bVel, ballActive, dt, capsules,
                    res.touchedNet, res.maxImpactSpeed);
  res.ballPos = bPos.ToBlunted();
  res.ballVel = bVel.ToBlunted();
  return res;
}

void BoxNetSim::ComputeRenderMesh(std::vector<Vector3> &outPositions,
                                  std::vector<Vector3> &outNormals) const {
  const size_t pCount = pos_.size();
  std::vector<Vec3> pNormals(pCount, Vec3(0.0f, 0.0f, 0.0f));
  for (const Triangle &tri : triangles_) {
    const Vec3 fn = Cross(pos_[tri.b] - pos_[tri.a], pos_[tri.c] - pos_[tri.a]);
    pNormals[tri.a] += fn;
    pNormals[tri.b] += fn;
    pNormals[tri.c] += fn;
  }
  for (size_t i = 0; i < pCount; ++i) {
    const float len = Length(pNormals[i]);
    if (len > 1e-6f) {
      pNormals[i] = pNormals[i] * (1.0f / len);
    } else {
      pNormals[i] = Vec3(0.0f, 0.0f, 1.0f);
    }
  }

  const size_t rCount = renderBinds_.size();
  outPositions.resize(rCount);
  outNormals.resize(rCount);
  for (size_t r = 0; r < rCount; ++r) {
    const RenderBind &b = renderBinds_[r];
    const Vec3 p = pos_[b.p00] * b.w00 + pos_[b.p10] * b.w10 +
                   pos_[b.p01] * b.w01 + pos_[b.p11] * b.w11;
    Vec3 n = pNormals[b.p00] * b.w00 + pNormals[b.p10] * b.w10 +
             pNormals[b.p01] * b.w01 + pNormals[b.p11] * b.w11;
    const float nLen = Length(n);
    if (nLen > 1e-6f) {
      n = n * (1.0f / nLen);
    } else {
      n = Vec3(0.0f, 0.0f, 1.0f);
    }
    outPositions[r] = p.ToBlunted();
    outNormals[r] = n.ToBlunted();
  }
}

float BoxNetSim::MaxDisplacementFromEquilibrium() const {
  float maxDSq = 0.0f;
  const size_t n = std::min(pos_.size(), eqPos_.size());
  for (size_t i = 0; i < n; ++i) {
    const float dSq = LengthSq(pos_[i] - eqPos_[i]);
    if (dSq > maxDSq) maxDSq = dSq;
  }
  return std::sqrt(maxDSq);
}

float BoxNetSim::MaxParticleSpeed() const {
  float maxSSq = 0.0f;
  for (size_t i = 0; i < vel_.size(); ++i) {
    const float sSq = LengthSq(vel_[i]);
    if (sSq > maxSSq) maxSSq = sSq;
  }
  return std::sqrt(maxSSq);
}

float BoxNetSim::CenterHeadlineSag() const {
  if (!built_) return 0.0f;
  const int cols = params_.wDiv + 1;
  const int rIdx = params_.hDiv * cols + (params_.wDiv / 2);
  if (rIdx < 0 || rIdx >= static_cast<int>(renderBinds_.size())) return 0.0f;
  const RenderBind &b = renderBinds_[rIdx];
  const float y = pos_[b.p00].y * b.w00 + pos_[b.p10].y * b.w10 +
                  pos_[b.p01].y * b.w01 + pos_[b.p11].y * b.w11;
  return height_ - y;
}

} // namespace boxnet
