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
