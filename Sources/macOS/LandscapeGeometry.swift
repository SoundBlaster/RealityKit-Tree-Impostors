import Foundation

/// Deterministic terrain and planting; shared by the renderer and the geometry check.
struct LandscapeGeometry {
    let extent: Float
    let segments: Int
    let seed: UInt64
    let heights: [Float]

    init(extent: Float = 420, segments: Int = 128, seed: UInt64 = 42) {
        precondition(extent > 0 && segments > 0)
        self.extent = extent
        self.segments = segments
        self.seed = seed
        let phase = Float(seed % 1000) * 0.013
        var h = [Float]()
        for z in 0...segments {
            for x in 0...segments {
                let px = (Float(x) / Float(segments) - 0.5) * extent
                let pz = (Float(z) / Float(segments) - 0.5) * extent
                let hill1 = 23 * exp(-((px + 85) * (px + 85) + (pz - 65) * (pz - 65)) / 12000)
                let hill2 = 18 * exp(-((px - 100) * (px - 100) + (pz + 80) * (pz + 80)) / 9000)
                let waves = 5 * sin(px * 0.025 + phase) * cos(pz * 0.024 - phase)
                    + 2 * sin(px * 0.055 + pz * 0.039 + phase)
                h.append(hill1 + hill2 + waves)
            }
        }
        heights = h
    }

    func heightAt(x: Float, z: Float) -> Float {
        let fx = min(max((x / extent + 0.5) * Float(segments), 0), Float(segments))
        let fz = min(max((z / extent + 0.5) * Float(segments), 0), Float(segments))
        let ix = min(Int(fx), segments - 1), iz = min(Int(fz), segments - 1)
        let u = fx - Float(ix), v = fz - Float(iz), w = segments + 1
        let a = heights[iz * w + ix], b = heights[iz * w + ix + 1]
        let c = heights[(iz + 1) * w + ix], d = heights[(iz + 1) * w + ix + 1]
        return u + v <= 1 ? a + (b - a) * u + (c - a) * v
            : d + (c - d) * (1 - u) + (b - d) * (1 - v)
    }

    /// A closed figure-eight route, with the camera following the terrain.
    /// Position and heading both agree at the 70-second loop boundary.
    func flightPose(at seconds: TimeInterval) -> (position: SIMD3<Float>, target: SIMD3<Float>) {
        let duration: TimeInterval = 70
        let wrapped = (seconds.truncatingRemainder(dividingBy: duration) + duration)
            .truncatingRemainder(dividingBy: duration)
        let phase = Float(wrapped / duration) * 2 * Float.pi
        let x: Float = 120 * sin(phase)
        let z: Float = 70 * sin(2 * phase)
        let dx: Float = 120 * cos(phase)
        let dz: Float = 140 * cos(2 * phase)
        let invLength = 1 / sqrt(dx * dx + dz * dz)
        let lookX = x + dx * invLength * 20
        let lookZ = z + dz * invLength * 20
        return (SIMD3<Float>(x, heightAt(x: x, z: z) + 7, z),
                SIMD3<Float>(lookX, heightAt(x: lookX, z: lookZ) + 3, lookZ))
    }

    /// Mix a second tree into the shuffled, deterministic planting order.
    static func treeVariant(index: Int, hasSecondary: Bool) -> Int {
        hasSecondary && index % 5 == 0 ? 1 : 0
    }

    /// Static, soft ground-shadow approximation for a fixed sun direction.
    /// A value of 255 is unshadowed; overlapping trees do not compound to black.
    func shadowField(points: [SIMD3<Float>], resolution: Int) -> [UInt8] {
        precondition(resolution > 0)
        var field = [UInt8](repeating: 255, count: resolution * resolution)
        let scale = Float(resolution) / extent
        let radiusX = max(1.5, 1.5 * scale), radiusZ = max(1.5, 1.1 * scale)
        for point in points {
            // The atlas sun shines along +X/-Z; offset the soft footprint accordingly.
            let cx = (point.x / extent + 0.5) * Float(resolution) + 0.6 * scale
            let cz = (point.z / extent + 0.5) * Float(resolution) - 0.2 * scale
            let minX = max(0, Int(floor(cx - radiusX))), maxX = min(resolution - 1, Int(ceil(cx + radiusX)))
            let minZ = max(0, Int(floor(cz - radiusZ))), maxZ = min(resolution - 1, Int(ceil(cz + radiusZ)))
            guard minX <= maxX && minZ <= maxZ else { continue }
            for z in minZ...maxZ {
                for x in minX...maxX {
                    let dx = (Float(x) + 0.5 - cx) / radiusX, dz = (Float(z) + 0.5 - cz) / radiusZ
                    let distance = dx * dx + dz * dz
                    if distance < 1 {
                        let value = UInt8(max(128, Int(255 - 76 * (1 - distance))))
                        let index = z * resolution + x
                        field[index] = min(field[index], value)
                    }
                }
            }
        }
        return field
    }

    func trees(count: Int) -> [SIMD3<Float>] {
        guard count > 0 else { return [] }
        var state = seed
        func random() -> UInt64 {
            state &+= 0x9E3779B97F4A7C15
            var v = state
            v = (v ^ (v >> 30)) &* 0xBF58476D1CE4E5B9
            v = (v ^ (v >> 27)) &* 0x94D049BB133111EB
            return v ^ (v >> 31)
        }
        func unit() -> Float { Float(random() >> 40) / Float(1 << 24) }
        let side = Int(ceil(sqrt(Double(count) * 1.35)))
        var cells = Array(0..<(side * side))
        if cells.count > 1 {
            for i in stride(from: cells.count - 1, through: 1, by: -1) {
                cells.swapAt(i, Int(random() % UInt64(i + 1)))
            }
        }
        let spacing = extent / Float(side)
        var result = [SIMD3<Float>]()
        var reserved = [SIMD3<Float>]()
        result.reserveCapacity(count)
        for cell in cells {
            let x = (Float(cell % side) + 0.04 + unit() * 0.92) * spacing - extent / 2
            let z = (Float(cell / side) + 0.04 + unit() * 0.92) * spacing - extent / 2
            let point = SIMD3<Float>(x, heightAt(x: x, z: z), z)
            // A few meandering openings expose the relief and break up the forest.
            let clearing = abs(z - 28 * sin(x * 0.018)) < 3.5 || (x * x + z * z < 90)
            if clearing { reserved.append(point) } else { result.append(point) }
            if result.count == count { return result }
        }
        result.append(contentsOf: reserved.prefix(count - result.count))
        return result
    }
}
