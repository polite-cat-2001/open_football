// Two-way coupled XPBD European-box goal net simulation (lab prototype).
// Single unified welded cloth mesh (back + top + left + right) with loose stadium tension,
// elastic rear-stanchion tension cords, tension-only braided twine constraints with
// stretch-only Rayleigh damping, quadratic air drag, unilateral side-aware ball-triangle
// contact with real mass coupling and Coulomb sliding friction, and kinematic player capsules.

#ifndef _HPP_BOX_NET_SIM
#define _HPP_BOX_NET_SIM

#include "base/math/vector3.hpp"

#include <cstdint>
#include <vector>

using namespace blunted;

namespace boxnet {

struct Capsule {
  Vector3 a;
  Vector3 b;
  float radius = 0.25f;
};

struct StepResult {
  Vector3 ballPos;
  Vector3 ballVel;
  bool touchedNet = false;
  float maxImpactSpeed = 0.0f;
};

struct Params {
  int wDiv = 42;
  int hDiv = 14;
  int dDiv = 14;

  // Real physical masses (kg) and ball radius (m).
  float ballMass = 0.43f;
  float ballRadius = 0.11f;
  float netAreaDensity = 0.145f; // ~6.8 kg total box net (4mm braided HDPE)

  // Loose European-box slack (rest length multipliers).
  float roofSlack = 0.998f;
  float wallHorizSlack = 1.006f;
  float wallVertSlack = 1.018f;

  // XPBD structural twine parameters (tension-only real braided HDPE twine).
  float twineCompliance = 2.2e-6f;     // m/N (nearly inextensible 4mm braided HDPE)
  float twineStretchDamping = 0.12f;   // dimensionless Rayleigh gamma (damps longitudinal shock only!)
  float headlineCompliance = 6.0e-7f;  // stiffer rear top headline cable

  // Elastic rear-stanchion tension cords (~150N real stadium tension on headline).
  float cordCompliance = 7.5e-4f;      // m/N (~1330 N/m elastic stanchion bungee cord)
  float cordPretension = 0.78f;        // rest length = 78% of geometric anchor distance
  float cordDamping = 0.15f;

  // Aerodynamic drag on net cords (quadratic tames impact whip, gentle linear settles waves).
  float airDragQuad = 0.18f;           // 1/m (strong at 15 m/s impact, negligible at 0.5 m/s waves)
  float airDragLinear = 0.55f;         // 1/s (smooth 2-3s wave decay)
  float gravity = 9.81f;

  // Two-way ball-triangle contact.
  float contactCompliance = 1.0e-5f;   // slight twine cushion
  float contactFriction = 0.14f;       // Coulomb leather-on-HDPE sliding friction

  // Substepping (800 Hz active impact solver on 21x7x7 sim cage -> 42x14x14 render mesh).
  int substeps = 8;
  int solverIterations = 4;
};

struct Vec3 {
  float x = 0.0f;
  float y = 0.0f;
  float z = 0.0f;
  Vec3() = default;
  Vec3(float x_, float y_, float z_) : x(x_), y(y_), z(z_) {}
  explicit Vec3(const Vector3 &v) : x(v.coords[0]), y(v.coords[1]), z(v.coords[2]) {}
  Vector3 ToBlunted() const { return Vector3(x, y, z); }
};

struct Edge {
  int a = 0;
  int b = 0;
  float restLen = 0.0f;
  float restLenSq = 0.0f;
  float minLen = 0.0f;
  float minLenSq = 0.0f;
  float compliance = 0.0f;
  float damping = 0.0f;
  bool tensionOnly = true;
};

// 4-edge SIMD SoA block within a single conflict-free graph color (zero shared unpinned vertices).
struct alignas(16) EdgeBlock4 {
  int a[4] = {0, 0, 0, 0};
  int b[4] = {0, 0, 0, 0};
  float wa[4] = {0.0f, 0.0f, 0.0f, 0.0f};
  float wb[4] = {0.0f, 0.0f, 0.0f, 0.0f};
  float wSum[4] = {0.0f, 0.0f, 0.0f, 0.0f};
  float restLen[4] = {1.0f, 1.0f, 1.0f, 1.0f};
  float restLenSq[4] = {1.0f, 1.0f, 1.0f, 1.0f};
  float minLen[4] = {0.0f, 0.0f, 0.0f, 0.0f};
  float minLenSq[4] = {0.0f, 0.0f, 0.0f, 0.0f};
  float compliance[4] = {0.0f, 0.0f, 0.0f, 0.0f};
  float damping[4] = {0.0f, 0.0f, 0.0f, 0.0f};
};

struct Tether {
  int particle = 0;
  Vec3 anchor;
  float restLen = 0.0f;
  float restLenSq = 0.0f;
  float compliance = 0.0f;
  float damping = 0.0f;
};

struct Triangle {
  int a = 0;
  int b = 0;
  int c = 0;
};

struct RenderBind {
  int p00 = 0;
  int p10 = 0;
  int p01 = 0;
  int p11 = 0;
  float w00 = 1.0f;
  float w10 = 0.0f;
  float w01 = 0.0f;
  float w11 = 0.0f;
};

class BoxNetSim {
public:
  BoxNetSim() = default;

  void Build(float width, float height, float depth, const Params &params = Params());
  void Reset();

  // Steps the net coupled two-way with the ball in goal-local coordinates:
  //   x in [-width/2, +width/2] (across goal)
  //   y in [0, height]          (up)
  //   z in [0, depth]           (behind goal line; z=0 is open goal mouth)
  // If `ballActive` is false, only steps the free cloth under gravity/waves.
  StepResult StepCoupled(const Vector3 &ballPos,
                         const Vector3 &ballVel,
                         bool ballActive,
                         float dt,
                         const std::vector<Capsule> &capsules = {});

  // Read-only layout & render mesh accessors (flat 4-panel order matching GpfGoalNets UVs).
  int WidthDiv() const { return params_.wDiv; }
  int HeightDiv() const { return params_.hDiv; }
  int DepthDiv() const { return params_.dDiv; }
  int RenderVertexCount() const { return static_cast<int>(renderBinds_.size()); }
  int ParticleCount() const { return static_cast<int>(pos_.size()); }
  bool IsBuilt() const { return built_; }

  // Welded render topology in flat 4-panel vertex order (0=Back, 1=Top, 2=Left, 3=Right).
  const std::vector<float> &RenderUVs() const { return renderUVs_; }         // pairs (u, v)
  const std::vector<int> &RenderIndices() const { return renderIndices_; }   // triangle indices
  const std::vector<int> &RenderEdges() const { return renderEdges_; }       // structural edge pairs

  // Fills flat panel-order render positions and smooth outward unit normals (in goal-local coords).
  void ComputeRenderMesh(std::vector<Vector3> &outPositions,
                         std::vector<Vector3> &outNormals) const;

  // Diagnostics for automated verification and auto-sleep.
  float MaxDisplacementFromEquilibrium() const;
  float MaxParticleSpeed() const;
  float CenterHeadlineSag() const;
  bool IsBallInsideGoal() const { return ballInsideGoal_; }
  void ResetBallSideTracking() { ballInsideGoal_ = false; ballSideInit_ = false; }
  // Updates ballInsideGoal_ / lastBallPos_ without stepping cloth or ball (e.g. on woodwork-hit ticks).
  void ObserveBallPosition(const Vector3 &ballPos);

private:
  void SolveStepInternal(Vec3 &bPos,
                         Vec3 &bVel,
                         bool ballActive,
                         float dt,
                         const std::vector<Capsule> &capsules,
                         bool &outTouched,
                         float &outMaxImpact);

  void UpdateBallSideState(const Vec3 &bPos);
  void GatherCandidateTrianglesSwept(const Vec3 &bStart, const Vec3 &bEnd, float pad);
  void BuildColoredEdgeBlocks();
  void SolveEdgeBlock4(const EdgeBlock4 &blk, float invH2);
  inline void SolveEdgeConstraint(const Edge &e, float invH2);
  inline void SolveTetherConstraint(const Tether &t, float invH2);
  bool SolveBallTriangleContact(const Triangle &tri,
                                Vec3 &bPos,
                                const Vec3 &bPrev,
                                float wb,
                                float sideSign,
                                float colRadius,
                                float invH2,
                                bool applyFriction);
  void SolveCapsuleCollisions(const std::vector<Capsule> &capsules);

  Params params_{};
  float width_ = 7.4f;
  float height_ = 2.5f;
  float depth_ = 2.55f;
  bool built_ = false;

  // Unique welded physics particles (inline POD Vec3 for zero-overhead MSVC/Clang auto-vectorization).
  std::vector<Vec3> pos_;
  std::vector<Vec3> prev_;
  std::vector<Vec3> vel_;
  std::vector<Vec3> eqPos_;   // pre-settled static equilibrium pose
  std::vector<float> invMass_;   // 0 for pinned frame/ground nodes
  std::vector<uint8_t> pinned_;

  std::vector<Edge> edges_;
  std::vector<EdgeBlock4> edgeBlocks_;
  std::vector<Tether> tethers_;
  std::vector<Triangle> triangles_;

  // Flat 4-panel (back, top, left, right) render vertex -> bilinear physics particle bind.
  std::vector<RenderBind> renderBinds_;
  std::vector<float> renderUVs_;
  std::vector<int> renderIndices_;
  std::vector<int> renderEdges_;

  // Reusable per-tick candidate triangle list (zero allocations per tick).
  std::vector<int> candidateTris_;

  // Unilateral side tracking for the ball (true = entered through goal mouth).
  bool ballInsideGoal_ = false;
  bool ballSideInit_ = false;
  Vec3 lastBallPos_{0.0f, 0.0f, -10.0f};
};

} // namespace boxnet

#endif
