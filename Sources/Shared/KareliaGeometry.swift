import Foundation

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
        var spacing: Float = 8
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

    func positions(in cover: KareliaLandcover) -> [SIMD2<Float>] {
        guard minX <= maxX, minZ <= maxZ else { return [] }
        var result = [SIMD2<Float>]()
        result.reserveCapacity((maxX - minX + 1) * (maxZ - minZ + 1))
        func random(_ x: Int, _ z: Int, _ salt: UInt64) -> Float {
            var h = UInt64(bitPattern: Int64(x)) &* 0x9E3779B97F4A7C15
                ^ UInt64(bitPattern: Int64(z)) &* 0xBF58476D1CE4E5B9 ^ salt
            h = (h ^ (h >> 30)) &* 0xBF58476D1CE4E5B9
            h = (h ^ (h >> 27)) &* 0x94D049BB133111EB
            return Float((h ^ (h >> 31)) >> 40) / Float(1 << 24)
        }
        for z in minZ...maxZ {
            for x in minX...maxX {
                let east = (Float(x) + 0.1 + 0.8 * random(x, z, 1)) * spacingMeters
                let south = (Float(z) + 0.1 + 0.8 * random(x, z, 2)) * spacingMeters
                if cover.value(east: east, south: south) == 2 {
                    result.append(SIMD2(east, south))
                }
            }
        }
        return result
    }
}
