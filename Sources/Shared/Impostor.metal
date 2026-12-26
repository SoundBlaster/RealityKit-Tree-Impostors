#include <metal_stdlib>
#include <RealityKit/RealityKit.h>
using namespace metal;

// Independent research implementation. The metadata texture is 8x128:
// each frame has one row of (left,right,0,1) strip bounds and one row
// containing (rootU,rootV,centerHeight/scale,1), with the frame's vertical
// direction in pixel 7 R; empty strips have left > right.
namespace impostor {
constant int grid = 8;
constant float planeBottom = -0.5;
constant float planeHeight = 1.5;

struct Selection {
    int2 a, b, c;
    float3 weights;
};

inline float2 encode(float3 dir) {
    // RealityKit Y-up -> source Z-up.
    float3 d = float3(dir.x, -dir.z, max(dir.y, 0.0));
    float denom = max(abs(d.x) + abs(d.y) + d.z, 1e-6);
    return clamp(float2(d.x + d.y, d.x - d.y) / denom * 0.5 + 0.5, 0.0, 1.0);
}

inline Selection select(float2 encoded) {
    float2 p = encoded * float(grid) - 0.5;
    int2 lo = int2(floor(p));
    float2 f = fract(p);
    Selection s;
    if (f.x + f.y <= 1.0) {
        s.a = lo; s.b = lo + int2(1, 0); s.c = lo + int2(0, 1);
        s.weights = float3(1.0 - f.x - f.y, f.x, f.y);
    } else {
        s.a = lo + int2(1, 1); s.b = lo + int2(0, 1); s.c = lo + int2(1, 0);
        s.weights = float3(f.x + f.y - 1.0, 1.0 - f.x, 1.0 - f.y);
    }
    s.a = clamp(s.a, int2(0), int2(grid - 1));
    s.b = clamp(s.b, int2(0), int2(grid - 1));
    s.c = clamp(s.c, int2(0), int2(grid - 1));
    return s;
}

inline Selection selectNearest(float2 encoded) {
    Selection s = select(encoded);
    int2 tile = s.weights.x >= s.weights.y && s.weights.x >= s.weights.z ? s.a :
        (s.weights.y >= s.weights.z ? s.b : s.c);
    s.a = tile; s.b = tile; s.c = tile;
    s.weights = float3(1, 0, 0);
    return s;
}

inline Selection selectFocused(float2 encoded) {
    Selection s = select(encoded);
    s.weights *= s.weights;
    s.weights /= max(s.weights.x + s.weights.y + s.weights.z, 1e-6);
    return s;
}

inline Selection selectMode(float2 encoded, int mode) {
    return mode == 1 ? selectNearest(encoded) :
        (mode == 2 ? selectFocused(encoded) : select(encoded));
}

inline uint frameIndex(int2 tile) { return uint(tile.y * grid + tile.x); }
inline float2 root(texture2d<half> metadata, int2 tile) {
    return float2(metadata.read(uint2(0, frameIndex(tile) * 2 + 1)).rg);
}
inline float frameCos(texture2d<half> metadata, int2 tile) {
    float z = float(metadata.read(uint2(7, frameIndex(tile) * 2 + 1)).r);
    return sqrt(max(0.0, 1.0 - z * z));
}
inline float viewCos(float2 encoded, bool karelia = false) {
    float2 ab = encoded * 2.0 - 1.0;
    float2 xy = float2(ab.x + ab.y, ab.x - ab.y) * 0.5;
    float z = max(0.0, 1.0 - abs(xy.x) - abs(xy.y));
    // The highest Karelia ring is baked at 80 degrees.
    // At the zenith keep that crown footprint instead of squeezing it into a line.
    float minimum = karelia ? 0.17364818f : 0.05f;
    return max(length(xy) / max(length(float3(xy, z)), 1e-6), minimum);
}

// Convert a center-sampled atlas coordinate back into RealityKit Y-up space.
inline float3 decodeDirection(float2 encoded) {
    float2 ab = encoded * 2.0 - 1.0;
    float2 xy = float2(ab.x + ab.y, ab.x - ab.y) * 0.5;
    float z = max(0.0, 1.0 - abs(xy.x) - abs(xy.y));
    return normalize(float3(xy.x, z, -xy.y));
}

// Inverse of bake_taiga.mjs. Preserve the original direction for projection.
inline float2 taigaAtlas(float3 dir) {
    float2 bearing = float2(dir.x - dir.z, dir.x + dir.z);
    float extent = max(abs(bearing.x), abs(bearing.y));
    if (extent < 1e-6) return float2(0.5625, 0.4375);
    float elevation = asin(clamp(dir.y, 0.0, 1.0)) * 57.2957795;
    float ring = min(elevation / 20.0, 1.0) + clamp((elevation - 20.0) / 30.0, 0.0, 2.0);
    return 0.5 + bearing / extent * ((3.5 - ring) / 8.0);
}

inline float3 horizontalRight(float3 direction) {
    float3 right = cross(float3(0, 1, 0), direction);
    return dot(right, right) < 1e-8 ? float3(1, 0, 0) : normalize(right);
}

constexpr float3 kareliaFirFacingVector(float3 eyeFromCenter) {
    // The fir atlas covers the upper hemisphere. Below the pivot both the
    // strip plane and atlas selection must use the same horizontal bearing.
    if (eyeFromCenter.y > 0.0f) return eyeFromCenter;
    if (eyeFromCenter.x == 0.0f && eyeFromCenter.z == 0.0f) return float3(0, 0, 1);
    return float3(eyeFromCenter.x, 0, eyeFromCenter.z);
}

inline float2 depthReproject(float2 xy, float3 view, int2 tile, float2 rootUV,
                             float centerHeight, texture2d<half> depth, float2 fallback, int iterations) {
    constexpr sampler linear(coord::normalized, address::clamp_to_edge, filter::linear, mip_filter::none);
    float3 frame = decodeDirection((float2(tile) + 0.5) / float(grid));
    float denominator = dot(view, frame);
    if (denominator <= 0.05) return fallback;
    float3 viewRight = horizontalRight(view);
    float3 viewUp = normalize(cross(view, viewRight));
    float3 frameRight = horizontalRight(frame);
    float3 frameUp = normalize(cross(frame, frameRight));
    float3 base = viewRight * xy.x + viewUp * xy.y;
    float distance = 0.0;
    float2 local = fallback;
    for (int iteration = 0; iteration < 2; ++iteration) {
        if (iteration >= iterations) break;
        float3 point = base + view * distance;
        local = rootUV + float2(dot(point, frameRight), dot(point, frameUp));
        if (any(local < 0.0) || any(local > 1.0)) return fallback;
        float tileSize = float(depth.get_width()) / float(grid);
        float2 uv = (float2(tile) + clamp(local, 0.5 / tileSize, 1.0 - 0.5 / tileSize)) / float(grid);
        uv.y = 1.0 - uv.y;
        half4 sample = depth.sample(linear, uv);
        if (sample.a < half(0.9)) return fallback;
        float measured = float(sample.r) - 0.5 + centerHeight * frame.y;
        distance = (measured - dot(base, frame)) / denominator;
    }
    float3 point = base + view * distance;
    return rootUV + float2(dot(point, frameRight), dot(point, frameUp));
}

inline void growBounds(texture2d<half> metadata, int2 tile, float weight,
                       float y0, float y1, float cosine, thread float &left, thread float &right) {
    if (weight <= 0.00001) return;
    float2 r = root(metadata, tile);
    float ratio = frameCos(metadata, tile) / cosine;
    int a = max(0, int(floor((y0 * ratio + r.y) * 8.0)));
    int b = min(7, int(floor((y1 * ratio + r.y) * 8.0)));
    for (int i = a; i <= b; ++i) {
        float2 bounds = float2(metadata.read(uint2(uint(i), frameIndex(tile) * 2)).rg);
        if (bounds.x <= bounds.y) {
            left = min(left, bounds.x - r.x);
            right = max(right, bounds.y - r.x);
        }
    }
}

inline void growVerticalBounds(texture2d<half> metadata, int2 tile, float weight,
                               float cosine, thread float &bottom, thread float &top) {
    if (weight <= 0.00001) return;
    float ratio = max(frameCos(metadata, tile) / cosine, 0.00001);
    float rootY = root(metadata, tile).y;
    bottom = min(bottom, -rootY / ratio);
    top = max(top, (1.0 - rootY) / ratio);
}
}

// Distances are in scene units (100 metres). Jitter each stem's transition
// within the overlap so a stand never changes representation in one frame.
inline float stemNoise(float2 worldXZ) {
    uint2 p = as_type<uint2>(int2(floor(worldXZ * 25.0)));
    uint h = (p.x * 0x9e3779b9u) ^ (p.y * 0x85ebca6bu);
    h = (h ^ (h >> 16)) * 0x7feb352du;
    return float(h >> 8) / 16777216.0;
}
inline float taigaSpecies(float2 worldXZ) {
    float n = stemNoise(worldXZ);
    return n < 0.48 ? 0 : (n < 0.84 ? 1 : 2);
}
// Scene units are 100 metres. Both representations use the same screen-door mask.
constexpr float firMeshCoverage(float distance) {
    if (distance <= 0.32f) return 1.0f;
    if (distance >= 0.50f) return 0.0f;
    float t = (distance - 0.32f) / 0.18f;
    return 1.0f - t * t * (3.0f - 2.0f * t);
}
constexpr float3 firDensityOffset(float3 eyeOffset) {
    return float3(eyeOffset.x, eyeOffset.y * 0.5f, eyeOffset.z);
}
inline float nearFirCoverage(float3 eyeOffset, float noise) {
    float distance = length(firDensityOffset(eyeOffset));
    float start = mix(3.90, 4.94, noise);
    return 1.0 - smoothstep(start, start + 0.46, distance);
}
inline float lodDither(float2 screen) {
    return fract(52.9829189 * fract(dot(floor(screen), float2(0.06711056, 0.00583715))));
}

inline void positionTree(realitykit::geometry_parameters params, int mode, bool single = false, bool karelia = false) {
    using namespace impostor;
    float4 camera = params.uniforms().custom_parameter();
    float scale = abs(camera.w);
    float4x4 modelToWorld = params.uniforms().model_to_world();
    float3 origin = (modelToWorld * float4(0, 0, 0, 1)).xyz;
    auto metadata = params.textures().custom();
    float centerHeight = float(metadata.read(uint2(0, 1)).b) * scale;
    // Positive scale: perspective camera position; negative: orthographic
    // direction toward the viewer. Absolute w is the baked orthographic size.
    // Face the camera in the unscaled tree's coordinate system. Reapply the
    // per-instance dimensions around the trunk base after constructing the card.
    float3 instanceScale = max(float3(length(modelToWorld[0].xyz), length(modelToWorld[1].xyz),
                                      length(modelToWorld[2].xyz)), float3(1e-5));
    float visibility = 1.0;
    if (karelia) {
        float3 toEye = camera.xyz - origin;
        // A negative scale also keeps resident billboards visible if close
        // meshes are unavailable, or while returning from the regional overview.
        visibility = camera.w > 0.0
            ? nearFirCoverage(toEye, stemNoise(origin.xz)) * (1.0 - firMeshCoverage(length(toEye)))
            : 1.0 - smoothstep(60.0, 80.0, toEye.y) + smoothstep(85.0, 105.0, toEye.y);
    }
    if (visibility <= 0.0) {
        params.geometry().set_world_position_offset(origin - params.geometry().world_position());
        return;
    }
    float3 vector = !karelia && camera.w < 0.0 ? camera.xyz / instanceScale :
        (camera.xyz - origin) / instanceScale - float3(0, centerHeight, 0);
    float3 dir = normalize(karelia ? kareliaFirFacingVector(vector) : vector);
    float3 right = cross(float3(0, 1, 0), dir);
    if (dot(right, right) < 1e-8) right = float3(1, 0, 0);
    else right = normalize(right);
    float3 up = normalize(cross(dir, right));
    float2 encoded = encode(dir);
    Selection s = selectMode(karelia ? taigaAtlas(decodeDirection(encoded)) : encoded, mode);
    float2 identity = params.geometry().uv0();
    int band = clamp(int(round(identity.y)), 0, 7);
    int corner = clamp(int(round(identity.x)), 0, 3);
    float cosine = viewCos(encoded, karelia);
    float bottom = planeBottom, top = planeBottom + planeHeight;
    growVerticalBounds(metadata, s.a, s.weights.x, cosine, bottom, top);
    growVerticalBounds(metadata, s.b, s.weights.y, cosine, bottom, top);
    growVerticalBounds(metadata, s.c, s.weights.z, cosine, bottom, top);
    float y0 = single ? bottom : bottom + float(band) * ((top - bottom) / 8.0);
    float y1 = single ? top : y0 + (top - bottom) / 8.0;
    float left = 1.0, rightEdge = -1.0;
    growBounds(metadata, s.a, s.weights.x, y0, y1, cosine, left, rightEdge);
    growBounds(metadata, s.b, s.weights.y, y0, y1, cosine, left, rightEdge);
    growBounds(metadata, s.c, s.weights.z, y0, y1, cosine, left, rightEdge);
    if (rightEdge < left) { left = 0; rightEdge = 0; }
    // One texel of conservative padding avoids clipping antialiasing.
    float tileSize = float(params.textures().base_color().get_height()) / float(grid);
    left -= 1.0 / tileSize; rightEdge += 1.0 / tileSize;
    float x = (corner == 0 || corner == 3) ? left : rightEdge;
    float y = corner < 2 ? y0 : y1;
    float3 target = origin + (right * x + up * y) * scale * instanceScale;
    params.geometry().set_world_position_offset(target - params.geometry().world_position());
    params.geometry().set_uv0(float2(x, y));
    params.geometry().set_color(float4(encoded, visibility, karelia ? 0.5 * taigaSpecies(origin.xz) : 1.0));
}

[[visible]]
void treeImpostorGeometry(realitykit::geometry_parameters params) { positionTree(params, 0); }

[[visible]]
void treeImpostorNearestGeometry(realitykit::geometry_parameters params) { positionTree(params, 1); }

[[visible]]
void treeImpostorFocusedGeometry(realitykit::geometry_parameters params) { positionTree(params, 2); }

// The comparison baseline covers the union of the same eight strip bounds
// with one rectangle. It uses the identical atlas and surface shader.
[[visible]]
void treeImpostorSingleGeometry(realitykit::geometry_parameters params) { positionTree(params, 0, true); }
[[visible]]
void treeImpostorNearestSingleGeometry(realitykit::geometry_parameters params) { positionTree(params, 1, true); }
[[visible]]
void treeImpostorFocusedSingleGeometry(realitykit::geometry_parameters params) { positionTree(params, 2, true); }

inline void shadeTree(realitykit::surface_parameters params, int depthIterations, int mode,
                      bool dither = false, bool softAlpha = false, bool karelia = false) {
    using namespace impostor;
    constexpr sampler linear(coord::normalized, address::clamp_to_edge, filter::linear, mip_filter::none);
    float2 encoded = params.geometry().color().xy;
    Selection s = selectMode(karelia ? taigaAtlas(decodeDirection(encoded)) : encoded, mode);
    float2 xy = params.geometry().uv0();
    auto metadata = params.textures().custom();
    auto atlas = params.textures().base_color();
    int2 tiles[3] = {s.a, s.b, s.c};
    float cosine = viewCos(params.geometry().color().xy, karelia);
    float3 view = decodeDirection(params.geometry().color().xy);
    float centerHeight = float(metadata.read(uint2(0, 1)).b);
    half4 result = half4(0);
    for (int i = 0; i < 3; ++i) {
        if (s.weights[i] <= 0.0) continue;
        float ratio = frameCos(metadata, tiles[i]) / cosine;
        float2 local = float2(xy.x, xy.y * ratio) + root(metadata, tiles[i]);
        if (depthIterations > 0) {
            local = depthReproject(xy, view, tiles[i], root(metadata, tiles[i]),
                                   centerHeight, params.textures().emissive_color(), local, depthIterations);
        }
        bool inside = all(local >= 0.0) && all(local <= 1.0);
        float tileSize = float(atlas.get_height()) / float(grid);
        float2 safe = clamp(local, 0.5 / tileSize, 1.0 - 0.5 / tileSize);
        float2 atlasUV = (float2(tiles[i]) + safe) / float(grid);
        // Direct Metal texture coordinates have the opposite vertical origin
        // to RealityKit's built-in material path used by the CPU reference.
        atlasUV.y = 1.0 - atlasUV.y;
        if (karelia) atlasUV.x = (atlasUV.x + round(2.0 * params.geometry().color().a)) / 3.0;
        half4 pixel = atlas.sample(linear, atlasUV);
        half alpha = inside ? pixel.a : half(0);
        half weight = half(s.weights[i]);
        result.rgb += pixel.rgb * alpha * weight;
        result.a += alpha * weight;
    }
    params.surface().set_emissive_color(result.rgb / max(result.a, half(0.0001)));
    // CustomMaterial does not automatically apply its opacity threshold.
    // Discard uncovered fragments so they cannot write card-shaped depth.
    float tileSize = float(atlas.get_height()) / float(grid);
    float2 cell = floor(xy * tileSize);
    float noise = fract(52.9829189 * fract(dot(cell, float2(0.06711056, 0.00583715))));
    const half cutoff = softAlpha ? half(1.0 / 255.0) :
        (dither ? half(noise) : half(params.material_constants().opacity_threshold()));
    if (result.a <= cutoff) discard_fragment();
    params.surface().set_opacity(softAlpha ? result.a : half(1));
}

[[visible]]
void kareliaNearFirGeometry(realitykit::geometry_parameters params) { positionTree(params, 2, false, true); }

[[visible]]
void kareliaNearFirSurface(realitykit::surface_parameters params) {
    if (lodDither(params.geometry().screen_position().xy) >= params.geometry().color().b) discard_fragment();
    shadeTree(params, 0, 2, false, false, true);
}

[[visible]]
void kareliaMeshFirGeometry(realitykit::geometry_parameters params) {
    float coverage = firMeshCoverage(length(params.uniforms().model_to_view()[3].xyz));
    if (coverage <= 0.0) {
        params.geometry().set_model_position_offset(-params.geometry().model_position());
    }
    params.geometry().set_color(float4(coverage, 0, 0, 1));
}

[[visible]]
void kareliaMeshFirSurface(realitykit::surface_parameters params) {
    if (lodDither(params.geometry().screen_position().xy) < 1.0 - params.geometry().color().r) discard_fragment();
    constexpr sampler foliage(coord::normalized, address::clamp_to_edge, filter::linear, mip_filter::linear);
    float2 uv = params.geometry().uv0();
    bool bark = uv.x < -64.0;
    float2 st = float2(uv.x, 1.0 - uv.y);
    half4 pixel = bark ? params.textures().custom().sample(foliage, fract(st)) :
                         params.textures().base_color().sample(foliage, st);
    if (!bark && pixel.a < 0.43h) discard_fragment();
    float sun = dot(normalize(params.geometry().normal()), normalize(float3(-0.4, 0.8, 0.3)));
    float light = bark ? max(0.0, sun) : abs(sun);
    params.surface().set_emissive_color(pixel.rgb * half(0.64 + 0.36 * light));
    params.surface().set_opacity(1);
}

#include "CanopyCore.h"

inline void distantStand(realitykit::geometry_parameters params, float3 localRoot,
                         float3 scale, float2 uv, bool crop, int canopyRole = -1, bool core = false) {
    using namespace impostor;
    float4x4 mv = params.uniforms().model_to_view();
    float3x3 rotation(normalize(mv[0].xyz), normalize(mv[1].xyz), normalize(mv[2].xyz));
    float3 towardEye = transpose(rotation) * (-mv[3].xyz) - localRoot;
    float4x4 mw = params.uniforms().model_to_world();
    float3 base = mw[3].xyz + localRoot;
    float4 lod = params.uniforms().custom_parameter(); // atlas scale, reach, resident near-page centre XZ
    float d = length(towardEye), noise = stemNoise(base.xz);
    // The near page spans 680 m either side of its snapped centre. Retain
    // coarse crowns under the eye while their detailed replacements load.
    bool hasNearPage = all(abs(base.xz - lod.zw) <= float2(6.80));
    float nearCoverage = hasNearPage ? nearFirCoverage(towardEye, noise) : 0.0;
    float farCoverage = 1.0 - smoothstep(lod.y * (0.75 + 0.15 * noise), lod.y, d);
    if (canopyRole >= 0) {
        // Stagger the handoff per world site. Preserve the top of each occupied cell.
        float t = smoothstep(6.8 + noise * 2.0, 12.0 + noise * 2.0, d);
        if (lod.y <= 22.0 || canopyRole == 0) farCoverage *= 1.0 - t;
        else if (canopyRole == 2) scale.xz *= 1.0 + 0.22 * t;
    }
    // Never fill holes left by the screen-door transition. The core child
    // does not track near-page changes, so exclude the entire near range.
    if (nearCoverage >= 1.0 || farCoverage <= 0.0 ||
        (core && (farCoverage < 1.0 || length(firDensityOffset(towardEye)) < 5.41))) {
        params.geometry().set_world_position_offset(base - params.geometry().world_position());
        return;
    }
    float3 dir = normalize(kareliaFirFacingVector(towardEye / scale));
    int2 tile = int2(floor(taigaAtlas(dir) * float(grid)));
    // Horizontal frames leave most of the card empty above and below the stand.
    // Crop geometry and UV together, retaining a border for filtered alpha.
    if (core) {
        int2 cell = clamp(tile, int2(0), int2(7));
        float4 rect = float4(canopyBounds[int(taigaSpecies(base.xz))][cell.y * 8 + cell.x]);
        uv = mix(rect.xy, rect.zw, uv) / 128.0;
    } else if (crop && (any(tile == 0) || any(tile == grid - 1))) {
        float2 extent = lod.y > 22.0 ? float2(0.92, 0.36) : float2(0.84, 0.50);
        uv = 0.5 + (uv - 0.5) * extent;
    }
    // The group atlas is centered 0.42 source-frame heights above its root.
    float span = lod.y > 22.0 ? 3.9 : 2.3;
    float2 offset = (uv - 0.5) * span;
    float3 right = horizontalRight(dir);
    float3 world = base + (float3(0, 0.42, 0) + right * offset.x + cross(dir, right) * offset.y) * scale * lod.x;
    params.geometry().set_world_position_offset(world - params.geometry().world_position());
    float2 atlasUV = (float2(tile) + uv) / float(grid);
    params.geometry().set_uv0(float2((atlasUV.x + taigaSpecies(base.xz)) / 3.0, 1.0 - atlasUV.y));
    params.geometry().set_color(float4(nearCoverage, farCoverage, 0, 1));
}

[[visible]]
void kareliaDistantFirSurface(realitykit::surface_parameters params) {
    float noise = lodDither(params.geometry().screen_position().xy);
    float2 coverage = params.geometry().color().rg;
    if (noise < coverage.x || noise >= coverage.y) discard_fragment();
    constexpr sampler linear(coord::normalized, address::clamp_to_edge, filter::linear, mip_filter::linear,
                             lod_clamp(0.0f, 5.0f));
    half4 pixel = params.textures().base_color().sample(linear, params.geometry().uv0());
    if (pixel.a < 0.24h) discard_fragment();
    params.surface().set_emissive_color(pixel.rgb);
    params.surface().set_opacity(1);
}

[[visible]]
void treeImpostorSurface(realitykit::surface_parameters params) { shadeTree(params, 0, 0); }

// Map-anchored value noise. Interpolating offsets across cells keeps the
// sampling coordinates and their first derivatives continuous when panning.
inline float2 groundOffset(uint2 cell) {
    uint seed = cell.x * 1597334677u ^ cell.y * 3812015801u;
    seed = (seed ^ (seed >> 16)) * 2246822519u;
    seed = (seed ^ (seed >> 13)) * 3266489917u;
    seed ^= seed >> 16;
    return float2(seed & 65535u, seed >> 16) / 65535.0 - 0.5;
}

inline float2 groundVariation(float2 p) {
    uint2 cell = uint2(floor(p));
    float2 t = fract(p);
    t = t * t * (3.0 - 2.0 * t);
    return mix(mix(groundOffset(cell), groundOffset(cell + uint2(1, 0)), t.x),
               mix(groundOffset(cell + uint2(0, 1)), groundOffset(cell + uint2(1, 1)), t.x), t.y);
}

// Three periodic tiles of wave slopes and height, baked by Tools/karelia/bake_lake.py.
// Each 64-frame loop occupies eight rows. The one-texel wrapped gutter separates frames.
inline float3 lakeBand(texture2d<half> atlas, float2 meters, float time, int band,
                       float span, float duration, float footprint, float wavelength, bool paused) {
    float detail = 1.0 - smoothstep(0.12, 0.45, footprint / wavelength);
    if (detail == 0.0) return float3(0);
    float frame = fract(time / duration) * 64.0;
    int a = paused ? (int(round(frame)) % 64) : int(frame);
    float stride = float(atlas.get_width()) / 8.0;
    float2 within = 1.0 + fract(meters / span) * (stride - 2.0);
    float2 dimensions = float2(atlas.get_width(), atlas.get_height());
    float2 uvA = (float2(a % 8, band * 8 + a / 8) * stride + within) / dimensions;
    constexpr sampler bilinear(coord::normalized, address::clamp_to_edge, filter::linear);
    float3 raw = float3(atlas.sample(bilinear, uvA, level(0)).rgb);
    if (!paused) {
        int b = (a + 1) % 64;
        float2 uvB = (float2(b % 8, band * 8 + b / 8) * stride + within) / dimensions;
        raw = mix(raw, float3(atlas.sample(bilinear, uvB, level(0)).rgb), fract(frame));
    }
    return (raw * 255.0 - 128.0) / 254.0 * detail;
}

inline half3 summerLake(realitykit::surface_parameters params, float footprint, float coverage, half3 photo) {
    float2 meters = params.geometry().model_position().xz * 100.0;
    auto atlas = params.textures().emissive_color();
    float clock = params.uniforms().custom_parameter().w;
    bool paused = clock < 0;
    float time = paused ? -1.0 - clock : params.uniforms().time() - clock;
    float3 longWave = lakeBand(atlas, meters, time, 0, 77.0, 21.0, footprint, 14.5, paused);
    float3 shortWave = lakeBand(atlas, meters, time, 1, 17.0, 10.0, footprint, 2.8, paused);
    float3 ripple = lakeBand(atlas, meters, time, 2, 3.7, 5.0, footprint, 0.56, paused);
    float2 slope = (longWave.xy + shortWave.xy + ripple.xy) * mix(0.65, 1.0, coverage);
    float3 n = normalize(float3(-slope.x, 1, -slope.y));
    float3 eye = normalize(params.geometry().view_direction());
    float3 sun = normalize(float3(-0.56, 0.808, 0.187));
    float3 reflected = reflect(-eye, n);
    float horizon = pow(1.0 - saturate(reflected.y), 2.0);
    float3 sky = mix(float3(0.20, 0.37, 0.50), float3(0.81, 0.88, 0.91), horizon);
    float fresnel = 0.025 + 0.975 * pow(1.0 - saturate(dot(n, eye)), 5.0);
    float3 body = mix(float3(0.030, 0.067, 0.060), float3(0.009, 0.046, 0.057), coverage);
    float diffuse = saturate(dot(n, sun));
    float crest = saturate(0.46 + 1.1 * longWave.z + 0.5 * shortWave.z);
    body = (0.92 * body + 0.08 * float3(photo)) * (0.55 + 0.55 * diffuse);
    body += float3(0.026, 0.048, 0.043) * crest * diffuse;
    float glint = pow(saturate(dot(reflected, sun)), 76.0) * 0.85;
    return half3(mix(body, sky, fresnel) + glint * float3(1.0, 0.91, 0.72));
}

// Both terrain LODs retain their regional UVs for overlays and the ground material.
[[visible]]
void kareliaShoreUV(realitykit::geometry_parameters params) {
    float2 uv = params.geometry().uv0();
    float2 local = params.uniforms().uv1_transform() * float2(uv.x, 1.0 - uv.y) + params.uniforms().uv1_offset();
    params.geometry().set_custom_attribute(float4(local, 0, 0));
}

inline half3 regionalRoadMask(realitykit::surface_parameters params, float2 mapUV) {
    constexpr sampler filtered(coord::normalized, address::clamp_to_edge, filter::linear, mip_filter::linear);
    return params.textures().specular().sample(filtered, mapUV).rgb;
}

inline half3 regionalRoads(half3 mask, half3 base) {
    half place = min(mask.r, min(mask.g, mask.b));
    half3 road = mix(base, half3(0.36h, 0.32h, 0.25h), saturate(mask.b * 0.85h));
    road = mix(road, half3(0.60h, 0.40h, 0.19h), saturate(mask.g * 1.4h));
    road = mix(road, half3(0.65h, 0.67h, 0.66h), saturate(mask.r * 1.6h));
    return mix(road, half3(1.0h, 0.59h, 0.20h), saturate(place * 1.6h));
}

[[visible]]
void kareliaRoadSurface(realitykit::surface_parameters params) {
    float2 uv = params.geometry().uv0();
    uint kind = uint(round(uv.x));
    float lateral = abs(uv.y);
    float2 world = params.geometry().model_position().xz * 100.0;
    float footprint = max(length(dfdx(world)),length(dfdy(world)));
    half3 color;
    if (kind == 1) color = half3(0.087h,0.095h,0.101h);
    else if (kind == 2) {
        float tracks = (1.0-smoothstep(0.07,0.23,abs(lateral-0.47))) *
                       (1.0-smoothstep(0.35,1.6,footprint));
        color = mix(half3(0.285h,0.185h,0.090h),half3(0.175h,0.119h,0.069h),half(tracks));
    } else if (kind == 4) color = half3(0.22h,0.22h,0.20h);
    else color = half3(0.204h,0.181h,0.146h);
    float grain = groundVariation(world*0.39).x * (1.0-smoothstep(0.4,2.5,footprint));
    color = mix(color, half3(0.20h,0.151h,0.098h), half(smoothstep(0.84,1.0,lateral)*0.80));
    params.surface().set_emissive_color(color * half(1.0+0.3*grain));
}

[[visible]]
void kareliaBuildingSurface(realitykit::surface_parameters params) {
    float2 uv = params.geometry().uv0();
    float3 pos = params.geometry().model_position();
    float3 n = normalize(cross(dfdx(pos),dfdy(pos)));
    half3 color;
    if (uv.x < 0) {
        float variant = -uv.x-2.0;
        color = variant < 0.33 ? half3(0.23h,0.105h,0.060h) :
                variant < 0.67 ? half3(0.14h,0.18h,0.155h) : half3(0.20h,0.22h,0.24h);
        if (n.y < 0) n = -n;
    } else {
        color = half3(0.49h,0.395h,0.274h);
        float2 panel = abs(fract((uv-float2(0,1.6))/float2(3.1,3.0))-0.5);
        if (uv.y>0.7 && panel.x<0.16 && panel.y>0.29) color = half3(0.095h,0.14h,0.15h);
    }
    color *= half(0.82+0.24*dot(n,normalize(float3(-0.55,0.8,0.20))));
    params.surface().set_emissive_color(color);
}

inline void shadeKarelia(realitykit::surface_parameters params, bool summer, bool shoreInset) {
    constexpr sampler linear(coord::normalized, address::clamp_to_edge, filter::linear);
    float2 uv = params.geometry().uv0();
    float2 mapUV = float2(uv.x, 1.0 - uv.y);
    float2 photoUV = shoreInset ? params.geometry().custom_attribute().xy : mapUV;
    half3 base = params.textures().base_color().sample(linear, photoUV).rgb;
    float4 settings = params.uniforms().custom_parameter();
    float distance = abs(settings.x);
    float fade = 1.0 - smoothstep(0.5, 4.0, distance);
    float lakeFade = summer ? 1.0 - smoothstep(5.0, 28.0, distance) : 0.0;
    float reliefFade = 1.0 - smoothstep(12.0, 24.0, distance);
    float2 meters = params.geometry().model_position().xz * 100.0;
    float footprint = max(length(dfdx(meters)), length(dfdy(meters)));
    float regional = smoothstep(3.0, 20.0, footprint);
    if (reliefFade == 0.0 && lakeFade == 0.0 && regional >= 1.0) {
        params.surface().set_emissive_color(regionalRoads(regionalRoadMask(params, mapUV), base));
        return;
    }
    float coverage = float(params.textures().roughness().sample(linear, photoUV).r);
    float water = smoothstep(0.32, 0.70, coverage);
    float land = 1.0 - water;
    half3 color = base;
    if (fade * land > 0.0) {
        // Two moss footprints (~8 and ~12 m) on different axes. Bend their UVs
        // gradually over ~23 m so neither footprint repeats regularly on its own.
        float2 variation = groundVariation(uv * 4300.0);
        float2 fine = uv * 12000.0 + variation * 0.85;
        float2 turned = float2(0.8 * uv.x - 0.6 * uv.y, 0.6 * uv.x + 0.8 * uv.y);
        float2 broad = turned * 8150.0 + float2(0.31, 0.73) - variation.yx * 0.65;
        constexpr sampler tiled(coord::normalized, address::repeat, filter::linear, mip_filter::linear);
        auto moss = params.textures().custom();
        half3 ground = mix(moss.sample(tiled, fine).rgb, moss.sample(tiled, broad).rgb,
                           half(0.5 + 0.72 * variation.x));
        // Near the camera the 50 m photograph cannot resolve ground detail.
        // Cross-fade in the illustrative texture; keep the map photograph at scale.
        half3 localGround = ground * half(1.35 + 0.16 * variation.y);
        color = mix(base, localGround, half(fade * land * 0.65));
        if (summer) {
            half wetland = params.textures().metallic().sample(linear, mapUV).r;
            half grass = saturate(dot(ground, half3(0.24h, 0.65h, 0.11h)) * 4.5h
                                  + half(variation.x * 0.38));
            half3 sedge = mix(half3(0.052h, 0.071h, 0.023h), half3(0.22h, 0.25h, 0.062h), grass);
            color = mix(color, sedge, smoothstep(0.18h, 0.88h, wetland) * half(fade * land * 0.90));
        }
    }
    float3 position = params.geometry().model_position();
    // A map-anchored canopy fills distant forest between individual stems and
    // remains available during paging. Heavy minification returns to the photograph.
    float depth = abs((params.uniforms().model_to_view() * float4(position, 1)).z);
    float canopy = land * smoothstep(3.9, 7.2, depth) * (1.0 - smoothstep(12.0, 20.0, footprint));
    half3 roads = half3(0);
    if (regional > 0.0 || canopy > 0.0) roads = regionalRoadMask(params, mapUV);
    if (canopy > 0.0) {
        constexpr sampler filtered(coord::normalized, address::clamp_to_edge, filter::linear, mip_filter::linear);
        half forest = params.textures().metallic().sample(filtered, mapUV).g;
        half road = smoothstep(0.0h, 0.25h, max(roads.r, max(roads.g, roads.b)));
        half weight = half(canopy) * forest * (1.0h - road);
        if (weight > 0.0h) {
            float stands = groundVariation(mapUV * (100000.0 / 32.0)).x;
            float crowns = groundVariation(mapUV * (100000.0 / 8.0)).y * (1.0 - smoothstep(2.0, 6.0, footprint));
            half3 tint = summer ? half3(0.052h, 0.085h, 0.033h) : half3(0.066h, 0.081h, 0.054h);
            half3 canopyColor = mix(base, tint, 0.40h) * half(0.94 + 0.24 * stands + 0.32 * crowns);
            color = mix(color, canopyColor, weight);
        }
    }
    // Reveal the measured land slope in either grid.
    float3 normal = cross(dfdx(position), dfdy(position));
    normal *= rsqrt(max(dot(normal, normal), 1e-20));
    if (normal.y < 0.0) normal = -normal;
    float relativeLight = dot(normal, float3(-0.56, 0.808, 0.187)) - 0.808;
    color *= half(1.0 + reliefFade * land * clamp(relativeLight * 0.7, -0.28, 0.16));
    if (lakeFade * water > 0.0) {
        color = mix(color, summerLake(params, footprint, coverage, base), half(water * lakeFade));
    }
    if (regional > 0.0) color = mix(color, regionalRoads(roads, color), half(regional));
    if (settings.x < 0.0) {
        // Ground positions use 100 m units. See KareliaShadowWindow.meters.
        float2 shadowUV = (params.geometry().model_position().xz - settings.yz) * (100.0 / 768.0);
        float edge = min(min(shadowUV.x, 1.0 - shadowUV.x), min(shadowUV.y, 1.0 - shadowUV.y));
        if (edge > 0.0) {
            constexpr sampler maskSampler(coord::normalized, address::clamp_to_edge, filter::linear, mip_filter::linear);
            half sun = params.textures().ambient_occlusion().sample(maskSampler, shadowUV).r;
            half shade = (1.0h - sun) * half(fade * (summer ? 1.0 : land) * smoothstep(0.0, 0.08, edge));
            color *= mix(half3(1), half3(0.32h, 0.39h, 0.48h), shade);
        }
    }
    params.surface().set_emissive_color(color);
}

[[visible]]
void kareliaGroundSurface(realitykit::surface_parameters params) { shadeKarelia(params, false, false); }

[[visible]]
void kareliaSummerSurface(realitykit::surface_parameters params) { shadeKarelia(params, true, false); }

[[visible]]
void kareliaShoreSummerSurface(realitykit::surface_parameters params) { shadeKarelia(params, true, true); }

[[visible]]
void kareliaRockSurface(realitykit::surface_parameters params) {
    constexpr sampler textureSampler(coord::normalized, address::clamp_to_edge, filter::linear, mip_filter::linear);
    float2 uv = params.geometry().uv0();
    half3 stone = params.textures().base_color().sample(textureSampler, float2(uv.x, 1.0 - uv.y)).rgb;
    half mineral = dot(stone, half3(0.24h, 0.65h, 0.11h));
    stone = mix(mineral * half3(0.98h, 1.00h, 1.02h), stone, 0.27h);
    float3 n = normalize(params.geometry().normal());
    float diffuse = saturate(dot(n, float3(-0.56, 0.808, 0.187)));
    // The lower part of each scan meets the water or damp ground.
    float2 finish = params.uniforms().custom_parameter().xy;
    half dry = half(smoothstep(finish.y, finish.y + 0.32, params.geometry().model_position().y));
    params.surface().set_emissive_color(stone * half(finish.x * (0.55 + 0.85 * diffuse)) * mix(0.55h, 1.0h, dry));
}

[[visible]]
void kareliaPlantSurface(realitykit::surface_parameters params) {
    constexpr sampler linear(coord::normalized, address::clamp_to_edge, filter::linear, mip_filter::linear);
    float2 uv = params.geometry().uv0();
    half4 plant = params.textures().base_color().sample(linear, float2(uv.x, 1.0 - uv.y));
    if (plant.a < half(0.35)) discard_fragment();
    params.surface().set_emissive_color(plant.rgb);
    params.surface().set_opacity(1);
}

[[visible]]
void treeImpostorDepthSurface(realitykit::surface_parameters params) { shadeTree(params, 2, 0); }

[[visible]]
void treeImpostorDepthFastSurface(realitykit::surface_parameters params) { shadeTree(params, 1, 0); }

[[visible]]
void treeImpostorNearestSurface(realitykit::surface_parameters params) { shadeTree(params, 0, 1); }

[[visible]]
void treeImpostorNearestDepthSurface(realitykit::surface_parameters params) { shadeTree(params, 2, 1); }

[[visible]]
void treeImpostorNearestDepthFastSurface(realitykit::surface_parameters params) { shadeTree(params, 1, 1); }

[[visible]]
void treeImpostorFocusedSurface(realitykit::surface_parameters params) { shadeTree(params, 0, 2); }

[[visible]]
void treeImpostorFocusedDitherSurface(realitykit::surface_parameters params) { shadeTree(params, 0, 2, true); }

[[visible]]
void treeImpostorFocusedBlendSurface(realitykit::surface_parameters params) { shadeTree(params, 0, 2, false, true); }

[[visible]]
void treeImpostorFocusedDepthSurface(realitykit::surface_parameters params) { shadeTree(params, 2, 2); }

[[visible]]
void treeImpostorFocusedDepthFastSurface(realitykit::surface_parameters params) { shadeTree(params, 1, 2); }

[[visible]]
void kareliaDistantFirGeometry(realitykit::geometry_parameters params) {
    float4x4 mw = params.uniforms().model_to_world();
    float3 scale = float3(length(mw[0].xyz), length(mw[1].xyz), length(mw[2].xyz));
    distantStand(params, float3(0), scale, params.geometry().uv0(), false);
}

#include "StandRecords.h"

inline void gridStand(realitykit::geometry_parameters params, bool canopy, bool core = false) {
    float2 slot = params.geometry().uv0();
    uint2 index = uint2(slot) * uint2(2, 1);
    auto records = params.textures().custom();
    if (index.y >= records.get_height()) {
        params.geometry().set_model_position_offset(-params.geometry().model_position());
        return;
    }
    auto shape = grid::decodeStandShape(float4(records.read(index + uint2(1, 0))));
    if (shape.height == 0) {
        params.geometry().set_model_position_offset(-params.geometry().model_position());
        return;
    }
    auto point = grid::decodeStandPosition(float4(records.read(index)));
    float3 root = float3(float(point.xLow + 256 * point.xHigh) / 64.0,
                         float(shape.low + 256 * shape.high) / 32.0 - 512.0,
                         float(point.zLow + 256 * point.zHigh) / 64.0);
    float3 scale = float3(shape.width, shape.height, shape.width) / 128.0;
    int role = -1;
    if (canopy) {
        role = 0;
        if (params.uniforms().custom_parameter().y > 22.0) {
            role = int(shape.width) & 3;
            scale.xz = float2(max(1, int(shape.width) & 252) / 128.0);
        }
    }
    distantStand(params, root / 100.0, scale, fract(slot) * 4.0, true, role, core);
}

[[visible]]
void kareliaGridFirGeometry(realitykit::geometry_parameters params) {
    gridStand(params, false);
}

[[visible]]
void kareliaCanopyGeometry(realitykit::geometry_parameters params) {
    gridStand(params, true);
}

[[visible]]
void kareliaCoreGeometry(realitykit::geometry_parameters params) {
    gridStand(params, true, true);
}

[[visible]]
void kareliaCoreSurface(realitykit::surface_parameters params) {
    constexpr sampler linear(coord::normalized, address::clamp_to_edge, filter::linear,
                             mip_filter::linear, lod_clamp(0.0f, 5.0f));
    params.surface().set_emissive_color(params.textures().base_color().sample(linear, params.geometry().uv0()).rgb);
}
