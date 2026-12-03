#include "../Sources/Shared/Impostor.metal"

using impostor::kareliaFirFacingVector;

// Camera 2 m from a trunk, below the crown centre. Preserve the bearing
// and keep the surface and the selected atlas view level with the horizon.
constant constexpr float3 low = kareliaFirFacingVector(float3(-0.016, -0.051, 0.012));
static_assert(low.y == 0 && low.x == -0.016f && low.z == 0.012f, "ground-level fir leans");

// Under the crown and at the pivot, the vector needs a defined horizontal
// bearing so that normalization cannot yield NaN or select a top-down tile.
constexpr bool hasHorizontalBearing(float3 v) {
    return v.y == 0 && v.x * v.x + v.z * v.z > 0;
}
static_assert(hasHorizontalBearing(kareliaFirFacingVector(float3(0, -0.051, 0))), "below the trunk axis");
static_assert(hasHorizontalBearing(kareliaFirFacingVector(float3(0))), "camera at the pivot");

constant constexpr float3 elevated = kareliaFirFacingVector(float3(-1, 2, 3));
static_assert(elevated.x == -1 && elevated.y == 2 && elevated.z == 3, "oblique aerial view changed");
constant constexpr float3 overhead = kareliaFirFacingVector(float3(0, 3, 0));
static_assert(overhead.x == 0 && overhead.y == 3 && overhead.z == 0, "overhead view changed");

static_assert(firMeshCoverage(0.0f) == 1, "inside canopy requires geometry");
static_assert(firMeshCoverage(0.40f) > 0 && firMeshCoverage(0.40f) < 1, "transition band");
static_assert(firMeshCoverage(0.50f) == 0, "outside mesh radius");

// A vertical metre consumes only half a metre of the dense forest range.
// Horizontal flight still hands off before the edge of the resident near page.
static_assert(firDensityOffset(float3(0, 8, 0)).y == 4, "forest thinned too early below the camera");
static_assert(firDensityOffset(float3(-5, 0, 3)).x == -5 && firDensityOffset(float3(-5, 0, 3)).z == 3,
              "horizontal fade escaped the resident page");
