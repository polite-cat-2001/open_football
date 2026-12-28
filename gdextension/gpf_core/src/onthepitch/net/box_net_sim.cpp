// Two-way coupled XPBD European-box goal net simulation (lab prototype).
// See box_net_sim.hpp for architecture details.

#include "box_net_sim.hpp"

#include <algorithm>
#include <cmath>
#include <cstdint>
#include <unordered_map>

namespace boxnet {

namespace {

inline float LengthSq(const Vector3 &v) {
  return v.coords[0] * v.coords[0] + v.coords[1] * v.coords[1] + v.coords[2] * v.coords[2];
}

inline float Length(const Vector3 &v) {
  return std::sqrt(LengthSq(v));
}

inline float Dot(const Vector3 &a, const Vector3 &b) {
  return a.coords[0] * b.coords[0] + a.coords[1] * b.coords[1] + a.coords[2] * b.coords[2];
}

inline Vector3 Cross(const Vector3 &a, const Vector3 &b) {
  return Vector3(
      a.coords[1] * b.coords[2] - a.coords[2] * b.coords[1],
      a.coords[2] * b.coords[0] - a.coords[0] * b.coords[2],
      a.coords[0] * b.coords[1] - a.coords[1] * b.coords[0]);
}

inline float Lerp(float a, float b, float t) {
  return a + (b - a) * t;
}

inline float Clamp(float v, float lo, float hi) {
  return std::max(lo, std::min(hi, v));
}

// Exact closest point on triangle (a, b, c) to point p (Ericson, Real-Time Collision Detection).
// Outputs barycentric coordinates (u, v, w) >= 0 with u + v + w = 1.
Vector3 ClosestPointOnTriangle(const Vector3 &p,
                               const Vector3 &a,
                               const Vector3 &b,
                               const Vector3 &c,
                               float &outU,
                               float &outV,
                               float &outW) {
  const Vector3 ab = b - a;
  const Vector3 ac = c - a;
  const Vector3 ap = p - a;
  const float d1 = Dot(ab, ap);
  const float d2 = Dot(ac, ap);
  if (d1 <= 0.0f && d2 <= 0.0f) {
    outU = 1.0f; outV = 0.0f; outW = 0.0f;
    return a;
  }

  const Vector3 bp = p - b;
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

  const Vector3 cp = p - c;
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

uint64_t QuantizePosKey(const Vector3 &p) {
  const int64_t qx = static_cast<int64_t>(std::llround(p.coords[0] * 2000.0f)) + 100000;
  const int64_t qy = static_cast<int64_t>(std::llround(p.coords[1] * 2000.0f)) + 100000;
  const int64_t qz = static_cast<int64_t>(std::llround(p.coords[2] * 2000.0f)) + 100000;
  return (static_cast<uint64_t>(qx & 0x1FFFFF) << 42) |
         (static_cast<uint64_t>(qy & 0x1FFFFF) << 21) |
         static_cast<uint64_t>(qz & 0x1FFFFF);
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
  tethers_.clear();
  triangles_.clear();
  renderToParticle_.clear();

  const float hw = width * 0.5f;
  const int wDiv = params_.wDiv;
  const int hDiv = params_.hDiv;
  const int dDiv = params_.dDiv;

  std::unordered_map<uint64_t, int> vertexMap;
  std::unordered_map<uint64_t, int> edgeMap;

  auto getOrAddParticle = [&](const Vector3 &p) -> int {
    const uint64_t key = QuantizePosKey(p);
    auto it = vertexMap.find(key);
    if (it != vertexMap.end()) return it->second;
    const int idx = static_cast<int>(pos_.size());
    vertexMap.emplace(key, idx);
    pos_.push_back(p);
    prev_.push_back(p);
    vel_.push_back(Vector3(0.0f, 0.0f, 0.0f));
    // Pin ONLY front opening (posts & crossbar, z == 0) and bottom ground bar (y == 0).
    // All internal seams and the rear top corners are FREE so waves flow seamlessly across panels!
    const bool onFrontFrame = (p.coords[2] <= 1e-3f);
    const bool onGroundBar = (p.coords[1] <= 1e-3f);
    const bool isPinned = onFrontFrame || onGroundBar;
    pinned_.push_back(isPinned ? 1 : 0);
    invMass_.push_back(isPinned ? 0.0f : 1.0f); // real mass filled below from triangle areas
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
      // If a seam edge is touched by a stiffer roof/headline panel, keep the tighter/stiffer spec.
      Edge &existing = edges_[it->second];
      existing.restLen = std::min(existing.restLen, geomLen * slackScale);
      existing.compliance = std::min(existing.compliance, compliance);
      return;
    }
    Edge e;
    e.a = a;
    e.b = b;
    e.restLen = geomLen * slackScale;
    e.compliance = compliance;
    e.damping = damping;
    e.tensionOnly = true;
    edgeMap.emplace(key, static_cast<int>(edges_.size()));
    edges_.push_back(e);
  };

  auto isRearHeadline = [&](const Vector3 &pa, const Vector3 &pb) -> bool {
    return (std::fabs(pa.coords[1] - height) < 1e-3f && std::fabs(pb.coords[1] - height) < 1e-3f &&
            std::fabs(pa.coords[2] - depth) < 1e-3f && std::fabs(pb.coords[2] - depth) < 1e-3f);
  };

  auto isTopSideRope = [&](const Vector3 &pa, const Vector3 &pb) -> bool {
    return (std::fabs(pa.coords[1] - height) < 1e-3f && std::fabs(pb.coords[1] - height) < 1e-3f &&
            std::fabs(std::fabs(pa.coords[0]) - hw) < 1e-3f &&
            std::fabs(std::fabs(pb.coords[0]) - hw) < 1e-3f);
  };

  // Build 4 panels in exact GpfGoalNets UV order: 0=Back, 1=Top, 2=Left, 3=Right.
  auto addPanel = [&](int uDiv, int vDiv, bool flipWinding, bool isRoof,
                      auto pointFn) {
    const int cols = uDiv + 1;
    const int rows = vDiv + 1;
    std::vector<int> grid(cols * rows, 0);
    for (int j = 0; j < rows; ++j) {
      const float sv = static_cast<float>(j) / static_cast<float>(vDiv);
      for (int i = 0; i < cols; ++i) {
        const float su = static_cast<float>(i) / static_cast<float>(uDiv);
        const Vector3 p = pointFn(su, sv);
        const int pid = getOrAddParticle(p);
        grid[j * cols + i] = pid;
        renderToParticle_.push_back(pid);
      }
    }

    // Structural horizontal (i -> i+1) and vertical (j -> j+1) twine edges only (zero shear!).
    for (int j = 0; j < rows; ++j) {
      for (int i = 0; i < cols; ++i) {
        const int p0 = grid[j * cols + i];
        if (i + 1 < cols) {
          const int p1 = grid[j * cols + (i + 1)];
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
        if (j + 1 < rows) {
          const int p2 = grid[(j + 1) * cols + i];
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

    // Triangles with guaranteed OUTWARD normal winding.
    for (int j = 0; j < vDiv; ++j) {
      for (int i = 0; i < uDiv; ++i) {
        const int a = grid[j * cols + i];
        const int b = grid[j * cols + i + 1];
        const int c = grid[(j + 1) * cols + i + 1];
        const int d = grid[(j + 1) * cols + i];
        if (!flipWinding) {
          triangles_.push_back(Triangle{a, b, c});
          triangles_.push_back(Triangle{a, c, d});
        } else {
          triangles_.push_back(Triangle{a, c, b});
          triangles_.push_back(Triangle{a, d, c});
        }
      }
    }
  };

  // Back: z = depth, u = x (-hw..+hw), v = y (0..H), natural cross = +z (outward)
  addPanel(wDiv, hDiv, false, false, [hw, height, depth](float su, float sv) {
    return Vector3(Lerp(-hw, hw, su), Lerp(0.0f, height, sv), depth);
  });
  // Top: y = H, u = x (-hw..+hw), v = z (0..D), natural cross = -y (inward -> flip!)
  addPanel(wDiv, dDiv, true, true, [hw, height, depth](float su, float sv) {
    return Vector3(Lerp(-hw, hw, su), height, Lerp(0.0f, depth, sv));
  });
  // Left: x = -hw, u = z (0..D), v = y (0..H), natural cross = -x (outward)
  addPanel(dDiv, hDiv, false, false, [hw, height, depth](float su, float sv) {
    return Vector3(-hw, Lerp(0.0f, height, sv), Lerp(0.0f, depth, su));
  });
  // Right: x = +hw, u = z (0..D), v = y (0..H), natural cross = -x (inward -> flip!)
  addPanel(dDiv, hDiv, true, false, [hw, height, depth](float su, float sv) {
    return Vector3(hw, Lerp(0.0f, height, sv), Lerp(0.0f, depth, su));
  });

  // Compute physical lumped particle masses from tributary triangle area * area density.
  std::vector<float> mass(pos_.size(), 0.0f);
  for (const Triangle &tri : triangles_) {
    const Vector3 e1 = pos_[tri.b] - pos_[tri.a];
    const Vector3 e2 = pos_[tri.c] - pos_[tri.a];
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
    const Vector3 corner(sx * hw, height, depth);
    auto it = vertexMap.find(QuantizePosKey(corner));
    if (it != vertexMap.end()) {
      Tether t;
      t.particle = it->second;
      // External rear stanchion pulley pulling outward, upward, and backward (~150N headline tension).
      t.anchor = Vector3(sx * (hw + 0.55f), height + 0.26f, depth + 0.55f);
      t.restLen = Length(t.anchor - corner) * params_.cordPretension;
      t.compliance = params_.cordCompliance;
      t.damping = params_.cordDamping;
      tethers_.push_back(t);
    }
  }

  built_ = true;
  ballInsideGoal_ = false;
  ballSideInit_ = false;

  // Pre-settle under gravity into calm static equilibrium so frame 0 has no drop bounce.
  const float savedQuad = params_.airDragQuad;
  const float savedLin = params_.airDragLinear;
  params_.airDragLinear = 6.0f;
  params_.airDragQuad = 0.25f;
  for (int tick = 0; tick < 140; ++tick) {
    StepCoupled(Vector3(0.0f, 1.0f, -10.0f), Vector3(0.0f, 0.0f, 0.0f), false, 0.01f);
  }
  params_.airDragQuad = savedQuad;
  params_.airDragLinear = savedLin;

  for (size_t i = 0; i < pos_.size(); ++i) {
    vel_[i] = Vector3(0.0f, 0.0f, 0.0f);
    prev_[i] = pos_[i];
  }
  eqPos_ = pos_;
}

void BoxNetSim::Reset() {
  if (!built_) return;
  pos_ = eqPos_;
  prev_ = eqPos_;
  std::fill(vel_.begin(), vel_.end(), Vector3(0.0f, 0.0f, 0.0f));
  ballInsideGoal_ = false;
  ballSideInit_ = false;
}

void BoxNetSim::UpdateBallSideState(const Vector3 &bPos) {
  const float hw = width_ * 0.5f;
  const float r = params_.ballRadius;

  // Clearly in front of the goal line -> outside.
  if (bPos.coords[2] < -r - 0.05f) {
    ballInsideGoal_ = false;
    ballSideInit_ = true;
    lastBallPos_ = bPos;
    return;
  }

  // Far outside the extended net envelope -> outside.
  if (std::fabs(bPos.coords[0]) > hw + 1.1f ||
      bPos.coords[1] > height_ + 1.1f ||
      bPos.coords[2] > depth_ + 1.5f) {
    ballInsideGoal_ = false;
    ballSideInit_ = true;
    lastBallPos_ = bPos;
    return;
  }

  if (!ballInsideGoal_) {
    // Detect clean entry through the open front mouth (z crossing >= -0.02 inside posts & crossbar).
    const bool inMouthXY = (std::fabs(bPos.coords[0]) < hw - 0.03f) &&
                           (bPos.coords[1] < height_ - 0.03f) &&
                           (bPos.coords[1] >= -0.05f);
    const bool nearMouthZ = (bPos.coords[2] >= -0.02f && bPos.coords[2] <= 0.85f);
    if (inMouthXY && nearMouthZ) {
      if (!ballSideInit_ || lastBallPos_.coords[2] <= 0.25f) {
        ballInsideGoal_ = true;
      }
    } else if (!ballSideInit_) {
      // First tick spawned already deep inside the goal box (e.g. unit test).
      if (std::fabs(bPos.coords[0]) < hw - r &&
          bPos.coords[1] < height_ - r &&
          bPos.coords[2] > 0.0f && bPos.coords[2] < depth_ - r) {
        ballInsideGoal_ = true;
      }
    }
  }

  ballSideInit_ = true;
  lastBallPos_ = bPos;
}

void BoxNetSim::GatherCandidateTriangles(const Vector3 &bPos, float queryRadius) {
  candidateTris_.clear();
  const float bx = bPos.coords[0];
  const float by = bPos.coords[1];
  const float bz = bPos.coords[2];
  const int numTris = static_cast<int>(triangles_.size());
  for (int ti = 0; ti < numTris; ++ti) {
    const Triangle &tri = triangles_[ti];
    const Vector3 &pa = pos_[tri.a];
    const Vector3 &pb = pos_[tri.b];
    const Vector3 &pc = pos_[tri.c];

    const float minX = std::min({pa.coords[0], pb.coords[0], pc.coords[0]}) - queryRadius;
    const float maxX = std::max({pa.coords[0], pb.coords[0], pc.coords[0]}) + queryRadius;
    if (bx < minX || bx > maxX) continue;

    const float minY = std::min({pa.coords[1], pb.coords[1], pc.coords[1]}) - queryRadius;
    const float maxY = std::max({pa.coords[1], pb.coords[1], pc.coords[1]}) + queryRadius;
    if (by < minY || by > maxY) continue;

    const float minZ = std::min({pa.coords[2], pb.coords[2], pc.coords[2]}) - queryRadius;
    const float maxZ = std::max({pa.coords[2], pb.coords[2], pc.coords[2]}) + queryRadius;
    if (bz < minZ || bz > maxZ) continue;

    candidateTris_.push_back(ti);
  }
}

void BoxNetSim::SolveEdgeConstraint(const Edge &e, float h, float invH2) {
  const float wa = invMass_[e.a];
  const float wb = invMass_[e.b];
  const float wSum = wa + wb;
  if (wSum <= 0.0f) return;

  const Vector3 dVec = pos_[e.a] - pos_[e.b];
  const float d = Length(dVec);
  if (d <= 1e-6f) return;

  float C = 0.0f;
  float alphaTilde = e.compliance * invH2;
  float gamma = 0.0f;

  if (d > e.restLen) {
    // Twine in tension: exact XPBD distance constraint + longitudinal-only Rayleigh damping.
    C = d - e.restLen;
    gamma = e.damping;
  } else if (!e.tensionOnly || d < e.restLen * 0.42f) {
    // Soft anti-collapse guard only if compressed past 42% of rest length.
    const float minLen = e.tensionOnly ? (e.restLen * 0.42f) : e.restLen;
    C = d - minLen;
    alphaTilde = (e.compliance * 40.0f) * invH2;
    gamma = 0.0f;
  } else {
    // Slack rope: zero compression resistance -> natural cloth folds and free wave travel!
    return;
  }

  const Vector3 n = dVec * (1.0f / d);
  // Longitudinal relative displacement over this substep (transverse motion has dot == 0!).
  const Vector3 relDisp = (pos_[e.a] - prev_[e.a]) - (pos_[e.b] - prev_[e.b]);
  const float dampTerm = gamma * Dot(n, relDisp);

  const float denom = (1.0f + gamma) * wSum + alphaTilde;
  if (denom <= 1e-9f) return;

  const float dl = (-C - dampTerm) / denom;
  if (wa > 0.0f) pos_[e.a] += n * (wa * dl);
  if (wb > 0.0f) pos_[e.b] -= n * (wb * dl);
}

void BoxNetSim::SolveTetherConstraint(const Tether &t, float h, float invH2) {
  const float wp = invMass_[t.particle];
  if (wp <= 0.0f) return;

  const Vector3 dVec = pos_[t.particle] - t.anchor;
  const float d = Length(dVec);
  if (d <= t.restLen || d <= 1e-6f) return;

  const Vector3 n = dVec * (1.0f / d);
  const float C = d - t.restLen;
  const float alphaTilde = t.compliance * invH2;
  const float gamma = t.damping;
  const float dampTerm = gamma * Dot(n, pos_[t.particle] - prev_[t.particle]);

  const float denom = (1.0f + gamma) * wp + alphaTilde;
  if (denom <= 1e-9f) return;

  const float dl = (-C - dampTerm) / denom;
  pos_[t.particle] += n * (wp * dl);
}

bool BoxNetSim::SolveBallTriangleContact(const Triangle &tri,
                                         Vector3 &bPos,
                                         const Vector3 &bPrev,
                                         float wb,
                                         float sideSign,
                                         float colRadius,
                                         float h,
                                         float invH2,
                                         bool applyFriction) {
  Vector3 &pa = pos_[tri.a];
  Vector3 &pb = pos_[tri.b];
  Vector3 &pc = pos_[tri.c];

  // Geometric outward normal from panel winding.
  const Vector3 crossN = Cross(pb - pa, pc - pa);
  const float area2 = Length(crossN);
  if (area2 < 1e-6f) return false;
  const Vector3 outN = crossN * (1.0f / area2);
  // Desired side normal: inward (-outN) when ball is inside goal, outward (+outN) when outside.
  const Vector3 sideN = outN * sideSign;

  float u = 0.0f, v = 0.0f, w = 0.0f;
  const Vector3 q = ClosestPointOnTriangle(bPos, pa, pb, pc, u, v, w);
  const Vector3 diff = bPos - q;
  const float distSq = LengthSq(diff);
  const float signedProj = Dot(diff, sideN);

  Vector3 n;
  float penetration = 0.0f;
  if (signedProj >= 0.0f) {
    if (distSq >= colRadius * colRadius) return false;
    const float dist = std::sqrt(distSq);
    n = (dist > 1e-5f) ? (diff * (1.0f / dist)) : sideN;
    // Keep contact normal on the proper side hemisphere so cloth never snags on exiting ball!
    if (Dot(n, sideN) < 0.25f) {
      return false;
    }
    penetration = colRadius - dist;
  } else {
    // Only catch genuine face penetration (ball directly over triangle interior, NOT tilted neighbor edge!).
    const bool overInterior = (u > 0.01f && v > 0.01f && w > 0.01f);
    const float backDepth = -signedProj;
    if (!overInterior || backDepth > 0.06f || distSq >= (colRadius + 0.06f) * (colRadius + 0.06f)) {
      return false;
    }
    n = sideN;
    penetration = colRadius + backDepth;
  }

  // Safety clamp against extreme crease overlap spikes (at 1000 Hz a 35 m/s ball moves 3.5 cm/substep).
  penetration = std::min(penetration, colRadius + 0.04f);
  if (penetration <= 1e-6f) return false;

  const float wa = invMass_[tri.a];
  const float wbb = invMass_[tri.b];
  const float wc = invMass_[tri.c];
  const float wTri = u * u * wa + v * v * wbb + w * w * wc;
  const float wTotal = wb + wTri;
  if (wTotal <= 1e-9f) return false;

  const float alphaTilde = params_.contactCompliance * invH2;
  const float lambda = penetration / (wTotal + alphaTilde);

  // Two-way momentum-conserving position correction!
  bPos += n * (wb * lambda);
  if (wa > 0.0f) pa -= n * (u * wa * lambda);
  if (wbb > 0.0f) pb -= n * (v * wbb * lambda);
  if (wc > 0.0f) pc -= n * (w * wc * lambda);

  if (applyFriction && params_.contactFriction > 0.0f) {
    // Relative displacement of ball vs triangle contact point q over this substep.
    const Vector3 qPrev = prev_[tri.a] * u + prev_[tri.b] * v + prev_[tri.c] * w;
    const Vector3 qNow = pa * u + pb * v + pc * w;
    const Vector3 relDisp = (bPos - bPrev) - (qNow - qPrev);
    const float relN = Dot(relDisp, n);
    const Vector3 relT = relDisp - n * relN;
    const float relTLen = Length(relT);
    if (relTLen > 1e-6f) {
      const float maxSlipCorr = params_.contactFriction * lambda;
      const float corrMag = std::min(relTLen / wTotal, maxSlipCorr);
      const Vector3 tDir = relT * (1.0f / relTLen);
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
  for (const Capsule &cap : capsules) {
    const Vector3 ab = cap.b - cap.a;
    const float abLenSq = LengthSq(ab);
    const float r = cap.radius;
    const float rSq = r * r;
    const float minX = std::min(cap.a.coords[0], cap.b.coords[0]) - r;
    const float maxX = std::max(cap.a.coords[0], cap.b.coords[0]) + r;
    const float minY = std::min(cap.a.coords[1], cap.b.coords[1]) - r;
    const float maxY = std::max(cap.a.coords[1], cap.b.coords[1]) + r;
    const float minZ = std::min(cap.a.coords[2], cap.b.coords[2]) - r;
    const float maxZ = std::max(cap.a.coords[2], cap.b.coords[2]) + r;

    for (int i = 0; i < n; ++i) {
      if (pinned_[i]) continue;
      Vector3 &p = pos_[i];
      if (p.coords[0] < minX || p.coords[0] > maxX ||
          p.coords[1] < minY || p.coords[1] > maxY ||
          p.coords[2] < minZ || p.coords[2] > maxZ) {
        continue;
      }
      float t = 0.0f;
      if (abLenSq > 1e-6f) {
        t = Clamp(Dot(p - cap.a, ab) / abLenSq, 0.0f, 1.0f);
      }
      const Vector3 c = cap.a + ab * t;
      const Vector3 d = p - c;
      const float dSq = LengthSq(d);
      if (dSq < rSq) {
        const float dist = std::sqrt(dSq);
        const Vector3 nDir = (dist > 1e-5f) ? (d * (1.0f / dist)) : Vector3(0.0f, 0.0f, 1.0f);
        p = c + nDir * r;
      }
    }
  }
}

void BoxNetSim::SolveStepInternal(Vector3 &bPos,
                                  Vector3 &bVel,
                                  bool ballActive,
                                  float dt,
                                  const std::vector<Capsule> &capsules,
                                  bool &outTouched,
                                  float &outMaxImpact) {
  outTouched = false;
  outMaxImpact = 0.0f;
  if (!built_ || dt <= 0.0f) return;

  const int substeps = std::max(1, params_.substeps);
  const float h = dt / static_cast<float>(substeps);
  const float invH = 1.0f / h;
  const float invH2 = invH * invH;
  const int n = static_cast<int>(pos_.size());
  const int eCount = static_cast<int>(edges_.size());
  const float wb = 1.0f / std::max(0.05f, params_.ballMass);
  const float colRadius = params_.ballRadius + 0.012f; // slight twine thickness half-width

  const float hw = width_ * 0.5f;
  const bool ballNearGoal =
      ballActive &&
      (std::fabs(bPos.coords[0]) < hw + 1.8f) &&
      (bPos.coords[1] < height_ + 1.8f) &&
      (bPos.coords[2] > -1.4f && bPos.coords[2] < depth_ + 2.2f);

  for (int sub = 0; sub < substeps; ++sub) {
    // 1. Predict cloth particles under gravity + quadratic/linear aerodynamic drag.
    for (int i = 0; i < n; ++i) {
      if (pinned_[i]) {
        prev_[i] = pos_[i];
        vel_[i] = Vector3(0.0f, 0.0f, 0.0f);
        continue;
      }
      const float spd = Length(vel_[i]);
      const float dragFactor = std::exp(-(params_.airDragLinear + params_.airDragQuad * spd) * h);
      vel_[i] = vel_[i] * dragFactor;
      vel_[i].coords[1] -= params_.gravity * h;
      prev_[i] = pos_[i];
      pos_[i] += vel_[i] * h;
    }

    // 2. Predict ball over substep.
    const Vector3 bPrev = bPos;
    if (ballActive) {
      bPos += bVel * h;
      UpdateBallSideState(bPos);
    }

    bool subBallTouched = false;
    const float sideSign = ballInsideGoal_ ? -1.0f : 1.0f;

    if (ballNearGoal) {
      GatherCandidateTriangles(bPos, colRadius + 0.20f);
    } else {
      candidateTris_.clear();
    }

    // 3. Interleaved symmetric Gauss-Seidel XPBD iterations (ball contact + structural twine + tethers).
    const int iters = std::max(1, params_.solverIterations);
    for (int it = 0; it < iters; ++it) {
      if (!candidateTris_.empty()) {
        for (int ti : candidateTris_) {
          if (SolveBallTriangleContact(triangles_[ti], bPos, bPrev, wb, sideSign,
                                       colRadius, h, invH2, it == iters - 1)) {
            subBallTouched = true;
          }
        }
      }

      // Alternate sweep direction to eliminate Gauss-Seidel directional bias!
      if ((it & 1) == 0) {
        for (int k = 0; k < eCount; ++k) {
          SolveEdgeConstraint(edges_[k], h, invH2);
        }
      } else {
        for (int k = eCount - 1; k >= 0; --k) {
          SolveEdgeConstraint(edges_[k], h, invH2);
        }
      }

      for (const Tether &t : tethers_) {
        SolveTetherConstraint(t, h, invH2);
      }

      // Keep cloth above turf.
      for (int i = 0; i < n; ++i) {
        if (!pinned_[i] && pos_[i].coords[1] < 0.008f) {
          pos_[i].coords[1] = 0.008f;
        }
      }
    }

    // Final contact projection so ball never visually clips through the net.
    if (!candidateTris_.empty()) {
      for (int ti : candidateTris_) {
        if (SolveBallTriangleContact(triangles_[ti], bPos, bPrev, wb, sideSign,
                                     colRadius, h, invH2, false)) {
          subBallTouched = true;
        }
      }
    }

    // Kinematic keeper / player capsules.
    if (!capsules.empty()) {
      SolveCapsuleCollisions(capsules);
    }

    // 4. Derive cloth velocities from XPBD displacement.
    for (int i = 0; i < n; ++i) {
      if (pinned_[i]) {
        vel_[i] = Vector3(0.0f, 0.0f, 0.0f);
      } else {
        vel_[i] = (pos_[i] - prev_[i]) * invH;
      }
    }

    // 5. Derive ball velocity ONLY when net contact occurred (preserves exact free-flight ball physics!).
    if (subBallTouched) {
      outTouched = true;
      const float preSpeed = Length(bVel);
      if (preSpeed > outMaxImpact) outMaxImpact = preSpeed;
      bVel = (bPos - bPrev) * invH;

      // Ground bounce guard if net pushed ball down into grass mid-substep.
      if (bPos.coords[1] < params_.ballRadius) {
        bPos.coords[1] = params_.ballRadius;
        if (bVel.coords[1] < 0.0f) {
          bVel.coords[1] = -bVel.coords[1] * 0.52f;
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
  StepResult res;
  res.ballPos = ballPos;
  res.ballVel = ballVel;
  SolveStepInternal(res.ballPos, res.ballVel, ballActive, dt, capsules,
                    res.touchedNet, res.maxImpactSpeed);
  return res;
}

void BoxNetSim::ComputeRenderMesh(std::vector<Vector3> &outPositions,
                                  std::vector<Vector3> &outNormals) const {
  const size_t pCount = pos_.size();
  std::vector<Vector3> pNormals(pCount, Vector3(0.0f, 0.0f, 0.0f));
  for (const Triangle &tri : triangles_) {
    const Vector3 fn = Cross(pos_[tri.b] - pos_[tri.a], pos_[tri.c] - pos_[tri.a]);
    pNormals[tri.a] += fn;
    pNormals[tri.b] += fn;
    pNormals[tri.c] += fn;
  }
  for (size_t i = 0; i < pCount; ++i) {
    const float len = Length(pNormals[i]);
    if (len > 1e-6f) {
      pNormals[i] = pNormals[i] * (1.0f / len);
    } else {
      pNormals[i] = Vector3(0.0f, 0.0f, 1.0f);
    }
  }

  const size_t rCount = renderToParticle_.size();
  outPositions.resize(rCount);
  outNormals.resize(rCount);
  for (size_t r = 0; r < rCount; ++r) {
    const int pid = renderToParticle_[r];
    outPositions[r] = pos_[pid];
    outNormals[r] = pNormals[pid];
  }
}

float BoxNetSim::MaxDisplacementFromEquilibrium() const {
  float maxD = 0.0f;
  const size_t n = std::min(pos_.size(), eqPos_.size());
  for (size_t i = 0; i < n; ++i) {
    const float d = Length(pos_[i] - eqPos_[i]);
    if (d > maxD) maxD = d;
  }
  return maxD;
}

float BoxNetSim::CenterHeadlineSag() const {
  if (!built_) return 0.0f;
  // Back panel top-center vertex: j = hDiv, i = wDiv / 2.
  const int cols = params_.wDiv + 1;
  const int rIdx = params_.hDiv * cols + (params_.wDiv / 2);
  if (rIdx < 0 || rIdx >= static_cast<int>(renderToParticle_.size())) return 0.0f;
  const int pid = renderToParticle_[rIdx];
  return height_ - pos_[pid].coords[1];
}

} // namespace boxnet
