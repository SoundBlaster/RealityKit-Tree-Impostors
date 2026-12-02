import Foundation
import CoreGraphics
import ImageIO
import simd

/// Heights in metres, ordered north-to-south and west-to-east.
/// East and south are offsets from the centre of the projected square.
struct KareliaHeightField {
    let extentMeters: Float
    let side: Int
    let heights: [Float]

    init(extentMeters: Float, side: Int, heights: [Float]) throws {
        guard extentMeters.isFinite, extentMeters > 0, side >= 2, side <= 10_000,
              heights.count == side * side, heights.allSatisfy(\.isFinite) else {
            throw NSError(domain: "Invalid Karelia elevation grid", code: 1)
        }
        self.extentMeters = extentMeters
        self.side = side
        self.heights = heights
    }

    func elevation(east: Float, south: Float) -> Float {
        let maxIndex = Float(side - 1)
        let x = min(max((east / extentMeters + 0.5) * maxIndex, 0), maxIndex)
        let z = min(max((south / extentMeters + 0.5) * maxIndex, 0), maxIndex)
        let ix = min(Int(x), side - 2), iz = min(Int(z), side - 2)
        let u = x - Float(ix), v = z - Float(iz)
        let a = heights[iz * side + ix], b = heights[iz * side + ix + 1]
        let c = heights[(iz + 1) * side + ix], d = heights[(iz + 1) * side + ix + 1]
        // Match triangles (a,c,b) and (b,c,d) used by the terrain mesh.
        return u + v <= 1 ? a + (b - a) * u + (c - a) * v
            : d + (c - d) * (1 - u) + (b - d) * (1 - v)
    }
}

/// Byte classes use the same north-to-south rows as the generated raster.
struct KareliaLandcover {
    let extentMeters: Float
    let width: Int
    let height: Int
    let pixels: [UInt8]

    init(extentMeters: Float, width: Int, height: Int, pixels: [UInt8]) throws {
        guard extentMeters.isFinite, extentMeters > 0, width > 0, height > 0,
              width <= 100_000, height <= 100_000, pixels.count == width * height else {
            throw NSError(domain: "Invalid Karelia land-cover grid", code: 1)
        }
        self.extentMeters = extentMeters
        self.width = width
        self.height = height
        self.pixels = pixels
    }

    func value(east: Float, south: Float) -> UInt8 {
        let x = east / extentMeters + 0.5, z = south / extentMeters + 0.5
        guard x.isFinite, z.isFinite, x >= 0, z >= 0, x < 1, z < 1 else { return 0 }
        return pixels[Int(z * Float(height)) * width + Int(x * Float(width))]
    }

    func waterMask() throws -> CGImage {
        let values = Data(pixels.map { $0 == 1 ? UInt8(255) : 0 })
        guard let provider = CGDataProvider(data: values as CFData),
              let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 8,
                                  bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(),
                                  bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
                                  provider: provider, decode: nil, shouldInterpolate: true,
                                  intent: .defaultIntent) else { throw CocoaError(.coderInvalidValue) }
        return image
    }

    /// Feather forest boundaries inward while keeping every non-forest class empty.
    /// The caller supplies a world-stable random threshold for each candidate.
    func supportsTree(east: Float, south: Float, threshold: Float) -> Bool {
        guard value(east: east, south: south) == 2 else { return false }
        let x = (east / extentMeters + 0.5) * Float(width) - 0.5
        let z = (south / extentMeters + 0.5) * Float(height) - 0.5
        let x0 = Int(floor(x)), z0 = Int(floor(z))
        let u = x - Float(x0), v = z - Float(z0)
        func isForest(_ col: Int, _ row: Int) -> Float {
            let cx = min(max(col, 0), width - 1), cz = min(max(row, 0), height - 1)
            return pixels[cz * width + cx] == 2 ? 1 : 0
        }
        let north = isForest(x0, z0) * (1 - u) + isForest(x0 + 1, z0) * u
        let south = isForest(x0, z0 + 1) * (1 - u) + isForest(x0 + 1, z0 + 1) * u
        let coverage = north * (1 - v) + south * v
        let probability = min(1, max(0, (coverage - 0.5) * 2))
        return threshold < probability
    }

    /// Influence of the nearest forest/open boundary over a nominal 24 m band.
    func fringe(east: Float, south: Float, category: UInt8) -> Float {
        guard category == 2 || (4...6).contains(category) else { return 0 }
        let tileX = extentMeters / Float(width), tileZ = extentMeters / Float(height)
        let radius = min(24, tileX, tileZ)
        let x = east + extentMeters / 2, z = south + extentMeters / 2
        let col = Int(floor(x / tileX)), row = Int(floor(z / tileZ))
        var nearestSquared = radius * radius
        for r in max(0, row - 1)...min(height - 1, row + 1) {
            for c in max(0, col - 1)...min(width - 1, col + 1) {
                let neighbor = pixels[r * width + c]
                guard category == 2 ? (4...6).contains(neighbor) : neighbor == 2 else { continue }
                let dx = max(0, Float(c) * tileX - x, x - Float(c + 1) * tileX)
                let dz = max(0, Float(r) * tileZ - z, z - Float(r + 1) * tileZ)
                nearestSquared = min(nearestSquared, dx * dx + dz * dz)
            }
        }
        return 1 - sqrt(nearestSquared) / radius
    }

    /// Percentages of the complete equal-area raster, including unknown cells.
    func areaPercentages() -> [Double] {
        var counts = [Int](repeating: 0, count: 7)
        for pixel in pixels {
            let index = Int(pixel)
            counts[index < counts.count ? index : 0] += 1
        }
        return counts.map { Double($0) * 100 / Double(pixels.count) }
    }
}

/// Historical canopy-cover proxy: 0...100 percent, 255 means unavailable.
struct KareliaCanopyDensity {
    let extentMeters: Float
    let width: Int, height: Int
    let pixels: [UInt8]

    init(extentMeters: Float, width: Int, height: Int, pixels: [UInt8]) throws {
        guard extentMeters.isFinite, extentMeters > 0, width > 0, height > 0,
              width <= 100_000, height <= 100_000, pixels.count == width * height,
              pixels.allSatisfy({ $0 <= 100 || $0 == 255 }) else {
            throw NSError(domain: "Invalid Karelia canopy density grid", code: 1)
        }
        self.extentMeters = extentMeters
        self.width = width; self.height = height; self.pixels = pixels
    }

    func probability(east: Float, south: Float) -> Float {
        let x = east / extentMeters + 0.5, z = south / extentMeters + 0.5
        guard x.isFinite, z.isFinite, x >= 0, z >= 0, x < 1, z < 1 else { return 1 }
        let px = x * Float(width) - 0.5, pz = z * Float(height) - 0.5
        let x0 = Int(floor(px)), z0 = Int(floor(pz))
        let u = px - Float(x0), v = pz - Float(z0)
        func sample(_ col: Int, _ row: Int) -> Float {
            let cx = min(max(col, 0), width - 1), cz = min(max(row, 0), height - 1)
            let value = pixels[cz * width + cx]
            // Preserve some possible regrowth where the older canopy data is empty.
            return value == 255 ? 1 : 0.15 + 0.85 * Float(value) / 100
        }
        let north = sample(x0, z0) * (1 - u) + sample(x0 + 1, z0) * u
        let south = sample(x0, z0 + 1) * (1 - u) + sample(x0 + 1, z0 + 1) * u
        return north * (1 - v) + south * v
    }
}

private func scatterRandom(_ x: Int, _ z: Int, _ salt: UInt64) -> Float {
    var h = UInt64(bitPattern: Int64(x)) &* 0x9E3779B97F4A7C15
        ^ UInt64(bitPattern: Int64(z)) &* 0xBF58476D1CE4E5B9 ^ salt
    h = (h ^ (h >> 30)) &* 0xBF58476D1CE4E5B9
    h = (h ^ (h >> 27)) &* 0x94D049BB133111EB
    return Float((h ^ (h >> 31)) >> 40) / Float(1 << 24)
}

// The same patch field controls saplings and shrubs on either side of the edge.
private func thicket(_ east: Float, _ south: Float) -> Float {
    let x = east / 20, z = south / 20
    let i = Int(floor(x)), j = Int(floor(z))
    func smooth(_ t: Float) -> Float { t * t * (3 - 2 * t) }
    let u = smooth(x - Float(i)), v = smooth(z - Float(j))
    let north = (1 - u) * scatterRandom(i, j, 41) + u * scatterRandom(i + 1, j, 41)
    let south = (1 - u) * scatterRandom(i, j + 1, 41) + u * scatterRandom(i + 1, j + 1, 41)
    return smooth(min(1, max(0, ((1 - v) * north + v * south - 0.30) / 0.37)))
}

/// Bounded, world-anchored sampling of forest cover at the current view scale.
/// At broad scales the satellite texture supplies the forest backdrop; individual
/// tree positions are illustrative samples, not remotely sensed observations.
struct KareliaForestPlan: Equatable {
    static let maxSamples = 120_000
    let spacingMeters: Float
    let minX: Int, maxX: Int, minZ: Int, maxZ: Int

    init(extentMeters: Float, centerEast: Float, centerSouth: Float, distance: Float) {
        let halfExtent = extentMeters / 2
        let radius = min(extentMeters, max(600, distance * 200))
        let left = max(-halfExtent, centerEast - radius)
        let right = min(halfExtent, centerEast + radius)
        let top = max(-halfExtent, centerSouth - radius)
        let bottom = min(halfExtent, centerSouth + radius)
        var spacing: Float = 4
        func indices(_ minValue: Float, _ maxValue: Float, _ step: Float) -> (Int, Int) {
            (Int(floor(minValue / step)), Int(ceil(maxValue / step)) - 1)
        }
        var x = indices(left, right, spacing), z = indices(top, bottom, spacing)
        while (x.1 - x.0 + 1) * (z.1 - z.0 + 1) > Self.maxSamples {
            spacing *= 2
            x = indices(left, right, spacing)
            z = indices(top, bottom, spacing)
        }
        spacingMeters = spacing
        minX = x.0; maxX = x.1; minZ = z.0; maxZ = z.1
    }

    struct Tree: Equatable {
        let position: SIMD2<Float>
        let heightScale: Float
        let widthScale: Float
    }

    func trees(in cover: KareliaLandcover, density: KareliaCanopyDensity? = nil) -> [Tree] {
        guard minX <= maxX, minZ <= maxZ else { return [] }
        var result = [Tree]()
        result.reserveCapacity((maxX - minX + 1) * (maxZ - minZ + 1))
        for z in minZ...maxZ {
            for x in minX...maxX {
                let east = (Float(x) + 0.1 + 0.8 * scatterRandom(x, z, 1)) * spacingMeters
                let south = (Float(z) + 0.1 + 0.8 * scatterRandom(x, z, 2)) * spacingMeters
                guard cover.value(east: east, south: south) == 2,
                      scatterRandom(x, z, 4) < (density?.probability(east: east, south: south) ?? 1)
                else { continue }
                let edge = cover.fringe(east: east, south: south, category: 2)
                let size = scatterRandom(x, z, 5)
                let young = edge > 0 && scatterRandom(x, z, 6) < edge * thicket(east, south)
                if !young {
                    guard cover.supportsTree(east: east, south: south, threshold: scatterRandom(x, z, 3)),
                          scatterRandom(x, z, 7) >= edge * 0.72 else { continue }
                }
                let height = young ? 0.17 + 0.31 * size : 0.67 + 0.64 * size
                let width = height * (0.79 + 0.45 * scatterRandom(x, z, 8))
                result.append(Tree(position: [east, south], heightScale: height, widthScale: width))
            }
        }
        return result
    }
}

/// North-west corner of a local shadow texture, in the same east/south metres as the DEM.
struct KareliaShadowWindow: Equatable {
    static let meters: Float = 768
    let origin: SIMD2<Float>

    init(center: SIMD2<Float>) {
        origin = floor(center / 48) * 48 - Self.meters / 2
    }
}

/// Reuse the fir's alpha from the direction closest to its baked directional light.
struct KareliaShadowStamp {
    private struct Atlas: Decodable {
        struct Frame: Decodable { let row, col: Int; let direction: SIMD3<Float>; let rootUV: SIMD2<Float> }
        struct Lighting: Decodable { let sunEuler: SIMD3<Float> }
        let grid: Int
        let frames: [Frame]
        let bakedLighting: Lighting
    }
    private let image: CGImage
    private let root: SIMD2<Float>
    private let sunElevation: Float
    let away: SIMD2<Float>

    init(resources: URL) throws {
        let atlas = try JSONDecoder().decode(Atlas.self, from: Data(contentsOf: resources.appendingPathComponent("manifest.json")))
        let e = atlas.bakedLighting.sunEuler
        // Blender XYZ Euler rotation of local +Z, the direction toward the sun.
        let sun = SIMD3<Float>(cos(e.z) * sin(e.y) * cos(e.x) + sin(e.z) * sin(e.x),
                               sin(e.z) * sin(e.y) * cos(e.x) - cos(e.z) * sin(e.x),
                               cos(e.y) * cos(e.x))
        guard let frame = atlas.frames.max(by: { dot($0.direction, sun) < dot($1.direction, sun) }),
              frame.direction.z > 0, atlas.grid > 0,
              let source = CGImageSourceCreateWithURL(resources.appendingPathComponent("atlas.png") as CFURL, nil)
        else { throw CocoaError(.fileReadCorruptFile) }
        away = normalize(SIMD2(-sun.x, sun.y)) // Blender +Y is world north.
        sunElevation = asin(sun.z)
        root = frame.rootUV
        let tile = 96
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                        kCGImageSourceThumbnailMaxPixelSize: tile * atlas.grid]
        let rect = CGRect(x: frame.col * tile, y: (atlas.grid - 1 - frame.row) * tile, width: tile, height: tile)
        guard let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
              let crop = thumbnail.cropping(to: rect),
              let ctx = CGContext(data: nil, width: tile, height: tile, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { throw CocoaError(.fileReadCorruptFile) }
        let bounds = CGRect(x: 0, y: 0, width: tile, height: tile)
        ctx.draw(crop, in: bounds)
        ctx.setBlendMode(.sourceIn)
        ctx.setFillColor(gray: 0, alpha: 1)
        ctx.fill(bounds)
        guard let silhouette = ctx.makeImage() else { throw CocoaError(.coderInvalidValue) }
        image = silhouette
    }

    func mask(for trees: [KareliaForestPlan.Tree], in window: KareliaShadowWindow,
              field: KareliaHeightField, atlasMeters: Float) throws -> CGImage {
        let side = 1024
        guard let ctx = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side,
                                  space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)
        else { throw CocoaError(.coderInvalidValue) }
        ctx.setFillColor(gray: 1, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: side, height: side))
        ctx.interpolationQuality = .medium
        let units = CGFloat(Float(side) / KareliaShadowWindow.meters)
        ctx.scaleBy(x: units, y: units)
        let size = KareliaShadowWindow.meters
        let right = SIMD2(-away.y, away.x)
        let margin = atlasMeters * 3
        for tree in trees {
            let p = tree.position - window.origin
            guard p.x >= -margin, p.x <= size + margin, p.y >= -margin, p.y <= size + margin else { continue }
            let end = tree.position + away * 12
            let rise = (field.elevation(east: end.x, south: end.y)
                - field.elevation(east: tree.position.x, south: tree.position.y)) / 12
            let width = CGFloat(atlasMeters * tree.widthScale)
            let length = CGFloat(atlasMeters * tree.heightScale / max(0.35, sin(sunElevation) + rise * cos(sunElevation)))
            // CGContext is Y-up. Raster row zero and terrain texture v=0 both mean north.
            let transform = CGAffineTransform(a: CGFloat(right.x), b: CGFloat(-right.y),
                                              c: CGFloat(away.x), d: CGFloat(-away.y),
                                              tx: CGFloat(p.x), ty: CGFloat(size - p.y))
            ctx.saveGState()
            ctx.concatenate(transform)
            ctx.draw(image, in: CGRect(x: -CGFloat(root.x) * width, y: -CGFloat(root.y) * length,
                                       width: width, height: length))
            ctx.restoreGState()
        }
        guard let result = ctx.makeImage() else { throw CocoaError(.coderInvalidValue) }
        return result
    }
}

/// Illustrative ground details, never observations of individual objects.
struct KareliaDetailPlan: Equatable {
    enum Kind: Int, CaseIterable { case grass, shrub, stone, stump }
    struct Point: Equatable { let position: SIMD2<Float>; let kind: Kind; let variant: Float }
    let extentMeters: Float
    let gridX: Int, gridZ: Int
    let visible: Bool

    init(extentMeters: Float, centerEast: Float, centerSouth: Float, distance: Float) {
        self.extentMeters = extentMeters
        // Quantization avoids rebuilding when the camera rotates around the same place.
        gridX = Int(floor(centerEast / 24)); gridZ = Int(floor(centerSouth / 24))
        visible = distance <= 3
    }

    func points(in cover: KareliaLandcover) -> [Point] {
        guard visible else { return [] }
        let spacing: Float = 3
        let centerX = Float(gridX) * 24 + 12, centerZ = Float(gridZ) * 24 + 12
        let firstX = Int(floor((centerX - 120) / spacing)), lastX = Int(ceil((centerX + 120) / spacing))
        let firstZ = Int(floor((centerZ - 120) / spacing)), lastZ = Int(ceil((centerZ + 120) / spacing))
        var result = [Point]()
        for z in firstZ...lastZ {
            for x in firstX...lastX {
                let east = (Float(x) + scatterRandom(x, z, 101)) * spacing
                let south = (Float(z) + scatterRandom(x, z, 102)) * spacing
                guard abs(east) < extentMeters / 2, abs(south) < extentMeters / 2 else { continue }
                let category = cover.value(east: east, south: south)
                guard [2, 3, 4, 5, 6].contains(category) else { continue }
                // Sample densely inside thickets while keeping broad gaps in the same clearing.
                let edge = cover.fringe(east: east, south: south, category: category)
                let patch = thicket(east, south)
                let undergrowth = edge * patch
                let occupancy: Float = 0.09 + 0.15 * patch + 0.72 * undergrowth
                guard scatterRandom(x, z, 105) < occupancy else { continue }
                let pick = scatterRandom(x, z, 103)
                let kind: Kind = (category == 5 || category == 6) && pick < 0.06 ? .stump
                    : pick < 0.12 ? .stone : pick < 0.18 + 0.65 * undergrowth ? .shrub : .grass
                result.append(Point(position: [east, south], kind: kind, variant: scatterRandom(x, z, 104)))
            }
        }
        return result
    }
}
