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
        let singleSpecies = (0..<1_000).map { LandscapeGeometry.treeVariant(index: $0, hasSecondary: false) }
        let mixedSpecies = (0..<1_000).map { LandscapeGeometry.treeVariant(index: $0, hasSecondary: true) }
        precondition(singleSpecies.allSatisfy { $0 == 0 })
        precondition(mixedSpecies.filter { $0 == 1 }.count == 200)
        precondition(mixedSpecies.allSatisfy { $0 == 0 || $0 == 1 })
        let unshaded = terrain.shadowField(points: [], resolution: 256)
        let oneTree = terrain.shadowField(points: [SIMD3<Float>(0, 0, 0)], resolution: 256)
        precondition(unshaded.count == 256 * 256 && unshaded.allSatisfy { $0 == 255 })
        precondition(oneTree.count == unshaded.count && oneTree.contains { $0 < 255 })
        precondition(oneTree[0] == 255 && oneTree.allSatisfy { $0 >= 128 })
        precondition(oneTree == terrain.shadowField(points: [SIMD3<Float>(0, 0, 0)], resolution: 256))
        let start = terrain.flightPose(at: 0)
        let end = terrain.flightPose(at: 70)
        for axis in 0..<3 {
            precondition(abs(start.position[axis] - end.position[axis]) < 0.001)
            precondition(abs(start.target[axis] - end.target[axis]) < 0.001)
        }
        let beforeWrap = terrain.flightPose(at: 69.999)
        let afterWrap = terrain.flightPose(at: 70.001)
        for axis in 0..<3 {
            precondition(abs(beforeWrap.position[axis] - afterWrap.position[axis]) < 0.1)
            precondition(abs(beforeWrap.target[axis] - afterWrap.target[axis]) < 0.1)
        }
        for second in stride(from: 0.0, through: 70.0, by: 0.25) {
            let pose = terrain.flightPose(at: second)
            precondition(abs(pose.position.x) <= terrain.extent / 2)
            precondition(abs(pose.position.z) <= terrain.extent / 2)
            precondition(pose.position.y - terrain.heightAt(x: pose.position.x, z: pose.position.z) >= 6.9)
            let dx = pose.target.x - pose.position.x, dz = pose.target.z - pose.position.z
            precondition(dx * dx + dz * dz > 1)
        }
        precondition(terrain.flightPose(at: 10).position != start.position)
        print("Landscape geometry: 50,000 roots, bounds and deterministic seeds verified")
    }
}
