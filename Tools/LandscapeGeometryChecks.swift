import Foundation

@main struct LandscapeGeometryChecks {
    static func main() {
        let terrain = LandscapeGeometry(seed: 42)
        let trees = terrain.trees(count: 50_000)
        precondition(trees.count == 50_000)
        precondition(trees == LandscapeGeometry(seed: 42).trees(count: 50_000))
        precondition(trees != LandscapeGeometry(seed: 43).trees(count: 50_000))
        precondition(terrain.trees(count: 0).isEmpty)
        precondition((terrain.heights.max()! - terrain.heights.min()!) > 10)
        for p in trees {
            precondition(abs(p.x) <= terrain.extent / 2 && abs(p.z) <= terrain.extent / 2)
            precondition(abs(p.y - terrain.heightAt(x: p.x, z: p.z)) < 0.0001)
        }
        // Independently evaluate the same mesh triangles in barycentric form.
        let side = terrain.segments + 1
        for p in trees.prefix(1_000) {
            let gx = (p.x / terrain.extent + 0.5) * Float(terrain.segments)
            let gz = (p.z / terrain.extent + 0.5) * Float(terrain.segments)
            let x = min(Int(gx), terrain.segments - 1), z = min(Int(gz), terrain.segments - 1)
            let u = gx - Float(x), v = gz - Float(z)
            let a = terrain.heights[z * side + x], b = terrain.heights[z * side + x + 1]
            let c = terrain.heights[(z + 1) * side + x], d = terrain.heights[(z + 1) * side + x + 1]
            let expected = u + v <= 1 ? a * (1 - u - v) + b * u + c * v
                : d * (u + v - 1) + c * (1 - u) + b * (1 - v)
            precondition(abs(p.y - expected) < 0.001)
        }
        let step = terrain.extent / Float(terrain.segments)
        for z in 0...terrain.segments {
            for x in 0...terrain.segments {
                let px = Float(x) * step - terrain.extent / 2
                let pz = Float(z) * step - terrain.extent / 2
                precondition(abs(terrain.heightAt(x: px, z: pz) - terrain.heights[z * (terrain.segments + 1) + x]) < 0.001)
            }
        }
        print("Landscape geometry: 50,000 roots, bounds and deterministic seeds verified")
    }
}
