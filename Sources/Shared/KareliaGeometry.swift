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
    var inset: KareliaHeightInset?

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
        if let inset, let local = inset.elevation(east: east, south: south) { return local }
        let step = extentMeters / Float(side - 1)
        return Self.sample(heights, side: side, x: (east + extentMeters / 2) / step,
                           z: (south + extentMeters / 2) / step)
    }

    /// First visible ground hit in metres. Height along the ray is linear between
    /// grid edges, including the b–c diagonal of each rendered triangle.
    func firstHit(origin: SIMD3<Float>, direction: SIMD3<Float>, maxDistance: Float) -> SIMD3<Float>? {
        let eye = SIMD3<Double>(origin), vector = SIMD3<Double>(direction)
        let length = simd_length(vector)
        guard eye.x.isFinite, eye.y.isFinite, eye.z.isFinite, length.isFinite, length > 0,
              maxDistance.isFinite, maxDistance > 0 else { return nil }
        let ray = vector / length
        func clip(to corner: SIMD2<Double>, span: Double) -> ClosedRange<Double>? {
            var enter = 0.0, leave = Double(maxDistance)
            for (start, velocity, low) in [(eye.x, ray.x, corner.x), (eye.z, ray.z, corner.y)] {
                if velocity == 0 {
                    if start < low || start > low + span { return nil }
                } else {
                    let a = (low - start) / velocity, b = (low + span - start) / velocity
                    enter = max(enter, min(a, b))
                    leave = min(leave, max(a, b))
                }
            }
            return enter <= leave ? enter...leave : nil
        }

        let extent = Double(extentMeters), corner = SIMD2(repeating: -extent / 2)
        guard let interval = clip(to: corner, span: extent) else { return nil }
        var stops = [interval.lowerBound, interval.upperBound]
        func addEdges(_ corner: SIMD2<Double>, _ step: Double, _ interval: ClosedRange<Double>) {
            let x = eye.x - corner.x, z = eye.z - corner.y
            for (start, velocity) in [(x, ray.x), (z, ray.z), (x + z, ray.x + ray.z)] where velocity != 0 {
                let a = (start + velocity * interval.lowerBound) / step
                let b = (start + velocity * interval.upperBound) / step
                let first = Int(floor(min(a, b))) + 1, last = Int(ceil(max(a, b))) - 1
                if first <= last {
                    for edge in first...last { stops.append((Double(edge) * step - start) / velocity) }
                }
            }
        }
        addEdges(corner, extent / Double(side - 1), interval)
        if let inset, let local = clip(to: SIMD2<Double>(inset.origin), span: Double(inset.span)) {
            stops.append(contentsOf: [local.lowerBound, local.upperBound])
            addEdges(SIMD2<Double>(inset.origin), Double(inset.step), local)
        }
        stops.sort()
        func surface(_ t: Double) -> SIMD3<Float> {
            let point = eye + ray * t
            let x = Float(point.x), z = Float(point.z)
            return [x, elevation(east: x, south: z), z]
        }
        var lastT = interval.lowerBound, lastGap = 0.0
        for t in stops {
            let ground = surface(t)
            let gap = (eye.y + ray.y * t) - Double(ground.y)
            if abs(gap) < 0.001 { return ground }
            if gap < 0 && lastGap > 0 {
                return surface(lastT + (t - lastT) * lastGap / (lastGap - gap))
            }
            lastT = t
            lastGap = gap
        }
        return nil
    }

    static func sample(_ heights: [Float], side: Int, x: Float, z: Float) -> Float {
        let x = min(max(x, 0), Float(side - 1)), z = min(max(z, 0), Float(side - 1))
        let ix = min(Int(x), side - 2), iz = min(Int(z), side - 2)
        let u = x - Float(ix), v = z - Float(iz)
        let a = heights[iz * side + ix], b = heights[iz * side + ix + 1]
        let c = heights[(iz + 1) * side + ix], d = heights[(iz + 1) * side + ix + 1]
        // Match triangles (a,c,b) and (b,c,d) used by the terrain mesh.
        return u + v <= 1 ? a + (b - a) * u + (c - a) * v
            : d + (c - d) * (1 - u) + (b - d) * (1 - v)
    }
}

/// The inset starts and ends on regional vertices. Both meshes and all placed objects
/// use the same two triangle planes in each cell, including the feathered perimeter.
struct KareliaHeightInset {
    let column: Int, row: Int, cells: Int, side: Int
    let origin: SIMD2<Float>
    let step: Float, span: Float
    let heights: [Float]

    init(base: KareliaHeightField, column: Int, row: Int, cells: Int, step: Float, heights: [Float]) throws {
        let baseStep = base.extentMeters / Float(base.side - 1)
        guard column >= 0, row >= 0, cells > 0, cells < base.side,
              column < base.side - cells, row < base.side - cells,
              step.isFinite, step > 0 else { throw CocoaError(.coderInvalidValue) }
        let ratio = baseStep / step
        guard ratio >= 1, ratio.rounded() == ratio, ratio * Float(cells) < 10_000 else {
            throw CocoaError(.coderInvalidValue)
        }
        let side = Int(ratio) * cells + 1
        guard heights.count == side * side, heights.allSatisfy(\.isFinite) else {
            throw CocoaError(.coderInvalidValue)
        }
        self.column = column; self.row = row; self.cells = cells; self.side = side
        self.step = step; self.span = Float(cells) * baseStep
        self.origin = SIMD2(Float(column), Float(row)) * baseStep - base.extentMeters / 2
        self.heights = heights
    }

    func elevation(east: Float, south: Float) -> Float? {
        let p = SIMD2(east, south) - origin
        guard p.x >= 0, p.y >= 0, p.x <= span, p.y <= span else { return nil }
        return KareliaHeightField.sample(heights, side: side, x: p.x / step, z: p.y / step)
    }
}

/// North-first pixels shared with the summer material. The contour is at half coverage.
struct KareliaWaterline {
    let origin: SIMD2<Float>
    let span: Float
    let side: Int
    let pixels: [UInt8]

    init(origin: SIMD2<Float>, span: Float, side: Int, pixels: [UInt8]) throws {
        guard origin.x.isFinite, origin.y.isFinite, span.isFinite, span > 0,
              (2...10_000).contains(side), pixels.count == side * side else { throw CocoaError(.coderInvalidValue) }
        self.origin = origin
        self.span = span
        self.side = side
        self.pixels = pixels
    }

    func sample(east: Float, south: Float) -> (coverage: Float, gradient: SIMD2<Float>)? {
        let uv = (SIMD2(east, south) - origin) / span
        guard uv.x >= 0, uv.y >= 0, uv.x <= 1, uv.y <= 1 else { return nil }
        let pixel = simd_clamp(uv * Float(side) - 0.5, .zero, SIMD2(repeating: Float(side - 1)))
        let x = min(Int(pixel.x), side - 2), z = min(Int(pixel.y), side - 2)
        let u = pixel.x - Float(x), v = pixel.y - Float(z), i = z * side + x
        let a = Float(pixels[i])/255, b = Float(pixels[i + 1])/255
        let c = Float(pixels[i + side])/255, d = Float(pixels[i + side + 1])/255
        let coverage = (a*(1-u) + b*u)*(1-v) + (c*(1-u) + d*u)*v
        let gradient = SIMD2((b-a)*(1-v) + (d-c)*v, (c-a)*(1-u) + (d-b)*u) * (Float(side)/span)
        return (coverage, gradient)
    }
}

/// Byte classes use the same north-to-south rows as the generated raster.
struct KareliaLandcover {
    let extentMeters: Float
    let width: Int
    let height: Int
    let pixels: [UInt8]

    var waterline: KareliaWaterline?
    var roads: KareliaRoadMap?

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
        let category = pixels[Int(z * Float(height)) * width + Int(x * Float(width))]
        if let local = waterline?.sample(east: east, south: south) {
            if local.coverage >= 0.5 { return 1 }
            // Newly dry parts of an old water pixel have no measured vegetation class.
            if category == 1 { return 4 }
        }
        return category
    }

    /// Signed metres from the half-coverage contour of the same bilinear mask used by Metal.
    /// Positive is landward. Marsh, unknown cells and the outer map boundary cannot seed rocks.
    func rockyBank(east: Float, south: Float) -> (distance: Float, yaw: Float)? {
        let cell = SIMD2(extentMeters / Float(width), extentMeters / Float(height))
        let pixel = (SIMD2(east, south) + extentMeters / 2) / cell - 0.5
        let x = Int(floor(pixel.x)), z = Int(floor(pixel.y))
        guard x >= 0, z >= 0, x + 1 < width, z + 1 < height else { return nil }
        let u = pixel.x - Float(x), v = pixel.y - Float(z)
        let categories = SIMD4(pixels[z * width + x], pixels[z * width + x + 1],
                               pixels[(z + 1) * width + x], pixels[(z + 1) * width + x + 1])
        let weights = SIMD4((1-u)*(1-v), u*(1-v), (1-u)*v, u*v)
        var water = SIMD4<Float>.zero
        var invalid: Float = 0
        for i in 0..<4 {
            if categories[i] == 1 { water[i] = 1 }
            if categories[i] == 3 || categories[i] == 0 { invalid += weights[i] }
        }
        let local = waterline?.sample(east: east, south: south)
        let coverage = local?.coverage ?? simd_dot(weights, water)
        guard coverage > 0.02, coverage < 0.98, invalid < 0.08 * (1 - coverage) else { return nil }
        let gradient = local?.gradient ?? SIMD2((water.y - water.x) * (1-v) + (water.w - water.z) * v,
                             (water.z - water.x) * (1-u) + (water.w - water.y) * u) / cell
        let length = simd_length(gradient)
        guard length > 0.0001 else { return nil }
        return ((0.5 - coverage) / length, atan2(gradient.x, gradient.y))
    }

    func mask(for category: UInt8) throws -> CGImage {
        try Self.grayscaleImage(pixels.map { $0 == category ? UInt8(255) : 0 }, width: width, height: height)
    }

    /// Regional mask in raw color channels. R is wetland, G is forest.
    func vegetationMask() throws -> CGImage {
        var bytes = Data(count: pixels.count * 4)
        bytes.withUnsafeMutableBytes { (output: UnsafeMutableRawBufferPointer) in
            for (index, category) in pixels.enumerated() {
                let offset = index * 4
                output[offset] = category == 3 ? 255 : 0
                output[offset + 1] = category == 2 ? 255 : 0
                output[offset + 3] = 255
            }
        }
        let format = CGBitmapInfo.byteOrder32Big.union(CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue))
        guard let provider = CGDataProvider(data: bytes as CFData),
              let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                                  bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: format,
                                  provider: provider, decode: nil, shouldInterpolate: true,
                                  intent: .defaultIntent) else { throw CocoaError(.coderInvalidValue) }
        return image
    }

    static func grayscaleImage(_ pixels: [UInt8], width: Int, height: Int) throws -> CGImage {
        let values = Data(pixels)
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
        guard value(east: east, south: south) == 2, roads?.occupied(east: east, south: south, margin: 2.5) != true else { return false }
        let x = (east / extentMeters + 0.5) * Float(width) - 0.5
        let z = (south / extentMeters + 0.5) * Float(height) - 0.5
        let x0 = Int(floor(x)), z0 = Int(floor(z))
        let u = x - Float(x0), v = z - Float(z0)
        func isForest(_ col: Int, _ row: Int) -> Float {
            let cx = min(max(col, 0), width - 1), cz = min(max(row, 0), height - 1)
            return pixels[cz * width + cx] == 2 ? 1 : 0
        }
        let north = isForest(x0, z0) * (1 - u) + isForest(x0 + 1, z0) * u
        let southRow = isForest(x0, z0 + 1) * (1 - u) + isForest(x0 + 1, z0 + 1) * u
        let coverage = north * (1 - v) + southRow * v
        guard coverage < 1 else { return threshold < 1 }
        let edge = 0.5 + 0.14 * thicket(east * 0.55, south * 0.55)
        return threshold < (coverage - edge) / (1 - edge)
    }

    /// Influence of the nearest forest/open boundary over a nominal 24 m band.
    func fringe(east: Float, south: Float, category: UInt8) -> Float {
        guard (2...6).contains(category) else { return 0 }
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
    private let center: SIMD2<Float>
    private let localRadius: Float?
    let localLOD: Bool
    var localCenter: SIMD2<Float>? { localLOD ? center : nil }
    let spacingMeters: Float
    let minX: Int, maxX: Int, minZ: Int, maxZ: Int

    init(extentMeters: Float, centerEast: Float, centerSouth: Float, distance: Float, localLOD: Bool = false) {
        self.localLOD = localLOD
        let halfExtent = extentMeters / 2
        let radius = min(extentMeters, max(600, distance * 200))
        localRadius = radius < halfExtent ? radius : nil
        center = localRadius != nil ? [centerEast, centerSouth] : .zero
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

    /// Both flight and orbit use an 80 m vertical clearance per unit of distance.
    /// Retain the local rings until the last horizon stems have faded, including on higher terrain.
    static func usesFlightLOD(distance: Float) -> Bool {
        distance * 80 <= KareliaForestTile.Level.horizon.reach + 1000
    }

    /// Rotation leaves the resident set unchanged. Even at a page corner the eye has
    /// more than 100 m of prefetched trees beyond the last visible near billboard.
    static func aroundEye(extent: Float, eye: SIMD3<Float>, distance: Float) -> Self {
        let local = usesFlightLOD(distance: distance)
        let range: Float = local ? 3.4 : exp2(ceil(log2(distance) * 2) / 2)
        // The regional overview is one world-anchored batch. Its grid stays fixed
        // throughout a zoom band, including while moving towards a point.
        if !local, range * 200 >= extent / 2 {
            return Self(extentMeters: extent, centerEast: 0, centerSouth: 0, distance: range)
        }
        let step: Float = local ? 96 : max(120, range * 32)
        let center = (SIMD2(eye.x, eye.z) / step).rounded(.toNearestOrAwayFromZero) * step
        return Self(extentMeters: extent, centerEast: center.x, centerSouth: center.y,
                    distance: range, localLOD: local)
    }

    func distantTiles(extent: Float) -> Set<KareliaForestTile> {
        guard localLOD else { return [] }
        var result = Set<KareliaForestTile>()
        let side = Float(KareliaForestTile.side)
        for level in KareliaForestTile.Level.allCases {
            let reach = level.reach + 256 // streaming margin outside the shader fade
            let lo = floor(max(center - reach, SIMD2(repeating: -extent / 2)) / side)
            let hi = ceil(min(center + reach, SIMD2(repeating: extent / 2)) / side)
            guard lo.x < hi.x, lo.y < hi.y else { continue }
            for z in Int(lo.y)..<Int(hi.y) {
                for x in Int(lo.x)..<Int(hi.x) {
                    let corner = SIMD2(Float(x), Float(z)) * side
                    let nearest = simd_clamp(center, corner, corner + side)
                    if simd_distance(center, nearest) <= reach {
                        result.insert(KareliaForestTile(x: x, z: z, level: level))
                    }
                }
            }
        }
        return result
    }

    func canDisplay(whileLoading next: Self) -> Bool {
        guard localLOD == next.localLOD, spacingMeters == next.spacingMeters else { return false }
        return self == next || (min(maxX, next.maxX) - max(minX, next.minX) > (maxX - minX) / 2
            && min(maxZ, next.maxZ) - max(minZ, next.minZ) > (maxZ - minZ) / 2)
    }

    // Match stemNoise in Metal; worldXZ is in scene units (100 m).
    static func speciesIndex(worldXZ: SIMD2<Float>) -> Int {
        let cell = floor(worldXZ * 25)
        var h = UInt32(truncatingIfNeeded: Int(cell.x)) &* 0x9e3779b9
        h ^= UInt32(truncatingIfNeeded: Int(cell.y)) &* 0x85ebca6b
        h = (h ^ (h >> 16)) &* 0x7feb352d
        let n = Float(h >> 8) / 16777216
        return n < 0.48 ? 0 : (n < 0.84 ? 1 : 2)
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
            if Task.isCancelled { return [] }
            for x in minX...maxX {
                Self.appendTrees(x: x, z: z, spacing: spacingMeters, cover: cover, density: density,
                                 center: center, radius: localLOD ? nil : localRadius, to: &result)
            }
        }
        return result
    }

    // Both the local page and distant tiles must resolve a site to the same pair of stems.
    fileprivate static func appendTrees(x: Int, z: Int, spacing: Float, cover: KareliaLandcover,
                                        density: KareliaCanopyDensity?, center: SIMD2<Float> = .zero,
                                        radius: Float? = nil, to result: inout [Tree]) {
        let jitter = SIMD2(scatterRandom(x, z, 1), scatterRandom(x, z, 2))
        for slot in 0..<2 {
            let offset = jitter + Float(slot) * 0.5
            let point = (SIMD2(Float(x), Float(z)) + 0.1 + 0.8 * (offset - floor(offset))) * spacing
            let seedX = slot == 0 ? x : x + 1_000_003
            if let radius {
                let normalized = simd_distance(point, center) / radius
                guard normalized < 1 else { continue }
                if normalized > 0.65 {
                    let t = (normalized - 0.65) / 0.35
                    guard scatterRandom(seedX, z, 9) < 1 - t * t * (3 - 2 * t) else { continue }
                }
            }
            if let tree = sample(x: seedX, z: z, position: point, cover: cover, density: density) {
                result.append(tree)
            }
        }
    }

    fileprivate static func sample(x: Int, z: Int, position: SIMD2<Float>, cover: KareliaLandcover,
                                   density: KareliaCanopyDensity?) -> Tree? {
        let east = position.x, south = position.y
        guard cover.supportsTree(east: east, south: south, threshold: scatterRandom(x, z, 3)),
              scatterRandom(x, z, 4) < (density?.probability(east: east, south: south) ?? 1)
        else { return nil }
        let edge = cover.fringe(east: east, south: south, category: 2)
        let size = scatterRandom(x, z, 5)
        let young = edge > 0 && scatterRandom(x, z, 6) < edge * thicket(east, south)
        if !young && scatterRandom(x, z, 7) < edge * 0.72 { return nil }
        let height = young ? 0.17 + 0.31 * size : 0.67 + 0.64 * size
        let width = height * (0.79 + 0.45 * scatterRandom(x, z, 8))
        return Tree(position: position, heightScale: height, widthScale: width)
    }

}

/// Each 12 m cell selects a detailed 4 m site. A nested subset of each group of eight
/// survives to the horizon. The groups align across signed tile coordinates.
struct KareliaForestTile: Hashable {
    // Grid canopy roles: 0 fades out, 1 stays isolated, 2 represents a dense cell.
    // 24 m divides a tile exactly, including west/north of the origin.
    static func canopyRoles(_ trees: [KareliaForestPlan.Tree]) -> [UInt8] {
        var roles = [UInt8](repeating: 0, count: trees.count)
        var tops = [SIMD2<Float>: Int]()
        for i in trees.indices {
            let key = floor(trees[i].position / 24)
            if let previous = tops[key] {
                if trees[previous].heightScale >= trees[i].heightScale {
                    roles[previous] = 2
                    continue
                }
                roles[previous] = 0
                roles[i] = 2
            } else {
                roles[i] = 1
            }
            tops[key] = i
        }
        return roles
    }

    static let side = 960
    enum Level: CaseIterable {
        case middle, horizon
        var reach: Float { self == .middle ? 2200 : 7200 }
    }
    let x: Int, z: Int
    let level: Level

    func trees(in cover: KareliaLandcover, density: KareliaCanopyDensity? = nil,
               horizonSites: Int = 1) -> [KareliaForestPlan.Tree] {
        precondition([1, 2, 4, 8].contains(horizonSites))
        var result = [KareliaForestPlan.Tree]()
        let columns = Self.side / 48
        let rows = Self.side / 24
        for bz in (z * rows)..<((z + 1) * rows) {
            if Task.isCancelled { return [] }
            for bx in (x * columns)..<((x + 1) * columns) {
                let survivor = Int(scatterRandom(bx, bz, 51) * 8)
                // Spread the surviving sites across the two rows of the 4x2 block.
                let ranks = level == .horizon ? 0..<horizonSites : horizonSites..<8
                for rank in ranks {
                    let child = survivor ^ [0, 6, 3, 5, 1, 7, 2, 4][rank]
                    let mx = bx * 4 + child % 4, mz = bz * 2 + child / 4
                    let site = Int(scatterRandom(mx, mz, 52) * 9)
                    let ix = mx * 3 + site % 3, iz = mz * 3 + site / 3
                    KareliaForestPlan.appendTrees(x: ix, z: iz, spacing: 4, cover: cover,
                                                  density: density, to: &result)
                }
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
        for (index, tree) in trees.enumerated() {
            if index.isMultiple(of: 64) { try Task.checkCancellation() }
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
        visible = distance <= 3
        gridX = visible ? Int(floor(centerEast / 24)) : 0
        gridZ = visible ? Int(floor(centerSouth / 24)) : 0
    }

    func canDisplay(whileLoading next: Self) -> Bool {
        visible == next.visible && abs(gridX - next.gridX) <= 3 && abs(gridZ - next.gridZ) <= 3
    }

    func points(in cover: KareliaLandcover) -> [Point] {
        guard visible else { return [] }
        let spacing: Float = 3
        let centerX = Float(gridX) * 24 + 12, centerZ = Float(gridZ) * 24 + 12
        let firstX = Int(floor((centerX - 120) / spacing)), lastX = Int(ceil((centerX + 120) / spacing))
        let firstZ = Int(floor((centerZ - 120) / spacing)), lastZ = Int(ceil((centerZ + 120) / spacing))
        var result = [Point]()
        for z in firstZ...lastZ {
            if Task.isCancelled { return [] }
            for x in firstX...lastX {
                let east = (Float(x) + scatterRandom(x, z, 101)) * spacing
                let south = (Float(z) + scatterRandom(x, z, 102)) * spacing
                guard abs(east) < extentMeters / 2, abs(south) < extentMeters / 2 else { continue }
                let category = cover.value(east: east, south: south)
                guard [2, 3, 4, 5, 6].contains(category),
                      cover.roads?.occupied(east: east, south: south, margin: 0.8) != true else { continue }
                // Sample densely inside thickets while keeping broad gaps in the same clearing.
                let edge = cover.fringe(east: east, south: south, category: category)
                let patch = thicket(east, south)
                let undergrowth = edge * patch
                let occupancy: Float = 0.09 + 0.15 * patch + 0.72 * undergrowth
                if category == 3 {
                    // Open sedge patches across the bog; shrubs concentrate near its forest edge.
                    guard scatterRandom(x, z, 105) < 0.20 + 0.58 * patch else { continue }
                    let kind: Kind = scatterRandom(x, z, 103) < edge * patch * 0.32 ? .shrub : .grass
                    result.append(Point(position: [east, south], kind: kind, variant: scatterRandom(x, z, 104)))
                    continue
                }
                guard scatterRandom(x, z, 105) < occupancy else { continue }
                let pick = scatterRandom(x, z, 103)
                let kind: Kind = (category == 5 || category == 6) && pick < 0.06 ? .stump
                    : pick < 0.12 ? .stone : pick < 0.18 + 0.65 * undergrowth ? .shrub : .grass
                if kind == .stone, let bank = cover.rockyBank(east: east, south: south),
                   abs(bank.distance) < 20 { continue }
                result.append(Point(position: [east, south], kind: kind, variant: scatterRandom(x, z, 104)))
            }
        }
        return result
    }
}

extension KareliaDetailPlan {
    struct ShoreRock: Equatable {
        enum Kind: CaseIterable { case shelf, boulder, cobble }
        enum Prototype: String, CaseIterable {
            case slab = "shore-slab", outcrop = "shore-outcrop", boulder = "shore-boulder"
        }
        let kind: Kind
        let prototype: Prototype
        let position: SIMD2<Float>
        let size: SIMD3<Float> // east-west length, height and width before rotation, in metres
        let yaw: Float
        let burial: Float // fraction of the height below the terrain surface
    }

    func shoreRocks(in cover: KareliaLandcover) -> [ShoreRock] {
        guard visible else { return [] }
        let center = SIMD2(Float(gridX * 24 + 12), Float(gridZ * 24 + 12))
        var rocks = [ShoreRock]()
        for kind in ShoreRock.Kind.allCases {
            let spacing: Float
            let salt: UInt64
            switch kind {
            case .shelf: (spacing, salt) = (10, 210)
            case .boulder: (spacing, salt) = (3.2, 220)
            case .cobble: (spacing, salt) = (1.7, 230)
            }
            let lo = (center - 120) / spacing, hi = (center + 120) / spacing
            for z in Int(floor(lo.y))...Int(ceil(hi.y)) {
                if Task.isCancelled { return [] }
                for x in Int(floor(lo.x))...Int(ceil(hi.x)) {
                    func sample(_ index: UInt64) -> Float { scatterRandom(x, z, salt + index) }
                    let p = SIMD2(Float(x) + sample(0), Float(z) + sample(1)) * spacing
                    guard let shore = cover.rockyBank(east: p.x, south: p.y),
                          (-6...9).contains(shore.distance) else { continue }
                    // Broad outcrops alternate with cobble beaches, with gaps in both.
                    let patch = thicket(p.x * 0.38, p.y * 0.38)
                    let cluster = thicket(p.x * 1.65, p.y * 1.65)
                    let width: Float, size: SIMD3<Float>, probability: Float, burial: Float
                    let prototype: ShoreRock.Prototype
                    let r = sample(3)
                    switch kind {
                    case .shelf:
                        width = 8
                        prototype = sample(8) < 0.63 ? .slab : .outcrop
                        let span = 8 + 11 * r
                        let height = prototype == .slab ? 0.85 + 1.4 * sample(4) : 1.3 + 1.6 * sample(4)
                        size = [span, height, span * (0.42 + 0.27 * sample(5))]
                        probability = 0.06 + 0.65 * patch
                        burial = prototype == .slab ? 0.60 : 0.32
                    case .boulder:
                        width = 6
                        prototype = .boulder
                        let span = 0.85 + 2.0 * r
                        size = [span, span * (0.45 + 0.27 * sample(4)), span * (0.57 + 0.27 * sample(5))]
                        probability = 0.13 + 0.58 * cluster
                        burial = 0.23
                    case .cobble:
                        width = 4
                        prototype = .boulder
                        let span = 0.24 + 0.55 * r
                        size = [span, span * (0.32 + 0.25 * sample(4)), span * (0.63 + 0.25 * sample(5))]
                        probability = (0.18 + 0.74 * cluster) * (1 - 0.42 * patch)
                        burial = 0.20
                    }
                    guard abs(shore.distance - 0.8) < width, sample(2) < probability else { continue }
                    let spread: Float = kind == .shelf ? 0.54 : .pi
                    let yaw = shore.yaw + (2 * sample(6) - 1) * spread + (sample(7) < 0.5 ? 0 : .pi)
                    var center = p
                    if prototype == .slab {
                        // Project wide slabs onto the contour; either end can emerge on the beach.
                        let towardWater = SIMD2(sin(shore.yaw), cos(shore.yaw))
                        center += towardWater * (shore.distance - (sample(9) * 2 - 1))
                        guard let contact = cover.rockyBank(east: center.x, south: center.y),
                              abs(contact.distance) <= 2 else { continue }
                    }
                    rocks.append(.init(kind: kind, prototype: prototype, position: center, size: size, yaw: yaw,
                                       burial: burial + 0.20 * max(0, -shore.distance / width)))
                }
            }
        }
        return rocks
    }
}
