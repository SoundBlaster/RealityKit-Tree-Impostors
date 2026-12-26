import Foundation
import CoreGraphics
import RealityKit
import simd

struct KareliaSceneryPlan: Equatable {
    let revision: Int
    let forest: KareliaForestPlan
    let detail: KareliaDetailPlan
    let shadow: KareliaShadowWindow?
    let moving: Bool
}

enum KareliaSceneryWork {
    case details(KareliaDetailPlan)
    case tiles([KareliaForestTile])
    case shadow(KareliaShadowWindow, KareliaForestPlan)

    func isRelevant(to current: KareliaSceneryPlan, wanted: Set<KareliaForestTile>) -> Bool {
        switch self {
        case let .details(plan): return plan.canDisplay(whileLoading: current.detail)
        case let .tiles(tiles): return current.forest.localLOD && tiles.contains(where: wanted.contains)
        case let .shadow(window, forest):
            return !current.moving && window == current.shadow && forest == current.forest
        }
    }
}

enum KareliaSceneryBatch {
    case details(KareliaDetailBatch)
    case tiles([KareliaForestTile: [simd_float4x4]])
    case grid([KareliaForestTile: [SIMD4<UInt8>]])
    case shadow(CGImage)
}

struct KareliaTreeBatch {
    let trees: [KareliaForestPlan.Tree]
    let transforms: [simd_float4x4]

    // Bucket the resident transforms off the render thread. A 16 m camera cell
    // plus a 50 m sphere fits inside the surrounding nine 64 m ground buckets.
    let firBuckets: [SIMD2<Int>: [simd_float4x4]]

    static func firBucket(_ position: SIMD3<Float>) -> SIMD2<Int> {
        [Int(floor(position.x / 0.64)), Int(floor(position.z / 0.64))]
    }

    static func matrices(_ trees: [KareliaForestPlan.Tree], field: KareliaHeightField) -> [simd_float4x4] {
        var result = [simd_float4x4]()
        result.reserveCapacity(trees.count)
        for (index, tree) in trees.enumerated() {
            if index.isMultiple(of: 256), Task.isCancelled { return [] }
            let point = tree.position
            var matrix = matrix_identity_float4x4
            matrix.columns.0.x = tree.widthScale
            matrix.columns.1.y = tree.heightScale
            matrix.columns.2.z = tree.widthScale
            matrix.columns.3 = [point.x / 100, field.elevation(east: point.x, south: point.y) / 100, point.y / 100, 1]
            result.append(matrix)
        }
        return result
    }

    init(plan: KareliaForestPlan, cover: KareliaLandcover, density: KareliaCanopyDensity?, field: KareliaHeightField) {
        trees = plan.trees(in: cover, density: density)
        let matrices = Self.matrices(trees, field: field)
        // Approximate front-to-back for every heading, once per page on the forest worker.
        // Keep source order inside each 32 m ring and leave tree identities untouched.
        if let center = plan.localCenter, !matrices.isEmpty {
            let origin = center / 100
            var rings = [[simd_float4x4]]()
            for (index, matrix) in matrices.enumerated() {
                if index.isMultiple(of: 256), Task.isCancelled { break }
                let p = matrix.columns.3
                let ring = Int(simd_distance(SIMD2(p.x, p.z), origin) / 0.32)
                while rings.count <= ring { rings.append([]) }
                rings[ring].append(matrix)
            }
            transforms = Task.isCancelled ? [] : rings.flatMap { $0 }
        } else {
            transforms = matrices
        }
        firBuckets = plan.localLOD && !Task.isCancelled ? Dictionary(grouping: transforms) { matrix in
            let root = matrix.columns.3
            return Self.firBucket([root.x, root.y, root.z])
        } : [:]
    }
}

struct KareliaGroundBatch {
    let kind: KareliaDetailPlan.Kind
    let positions: [SIMD3<Float>]
    let texcoords: [SIMD2<Float>]
    let indices: [UInt32]

    static func meshes(plan: KareliaDetailPlan, cover: KareliaLandcover, field: KareliaHeightField) -> [Self] {
        let points = plan.points(in: cover)
        var batches = [Self]()
        for kind in KareliaDetailPlan.Kind.allCases {
            var positions = [SIMD3<Float>](), texcoords = [SIMD2<Float>](), indices = [UInt32]()
            func triangle(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ c: SIMD3<Float>,
                          _ ua: SIMD2<Float> = [0, 0], _ ub: SIMD2<Float> = [1, 0], _ uc: SIMD2<Float> = [0.5, 1]) {
                let start = UInt32(positions.count)
                positions.append(contentsOf: [a, b, c]); indices.append(contentsOf: [start, start + 1, start + 2])
                texcoords.append(contentsOf: [ua, ub, uc])
            }
            func card(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ c: SIMD3<Float>, _ d: SIMD3<Float>,
                      origin: SIMD2<Float> = .zero, span: Float = 1) {
                let br = origin + [span, 0], tr = origin + span, tl = origin + [0, span]
                triangle(a, b, c, origin, br, tr)
                triangle(a, c, d, origin, tr, tl)
            }
            for item in points where item.kind == kind {
                if Task.isCancelled { return [] }
                let p = item.position
                let ground = field.elevation(east: p.x, south: p.y) / 100 + 0.0001
                let x = p.x / 100, z = p.y / 100
                let size: Float = (0.45 + item.variant * 0.6) / 100
                let base = SIMD3<Float>(x, ground, z)
                switch kind {
                case .grass, .shrub:
                    let bog = kind == .shrub && cover.value(east: p.x, south: p.y) == 3
                    let r = size * (kind == .grass ? 0.8 : (bog ? 1.1 : 0.65))
                    let h = size * (kind == .grass ? 0.55 : (bog ? 1.1 : 0.55))
                    let side = SIMD2<Float>(bog ? 0.5 : 0, kind == .shrub ? 0.5 : 0)
                    let span: Float = kind == .shrub ? 0.5 : 1
                    card(base + [-r, 0, 0], base + [r, 0, 0], base + [r, h, 0], base + [-r, h, 0], origin: side, span: span)
                    card(base + [0, 0, -r], base + [0, 0, r], base + [0, h, r], base + [0, h, -r], origin: side, span: span)
                    if kind == .shrub {
                        let y = h * 0.5
                        card(base + [-r, y, -r], base + [r, y, -r], base + [r, y, r], base + [-r, y, r], origin: [side.x, 0], span: span)
                    }
                case .stone:
                    let top = base + SIMD3<Float>(0, size * 0.45, 0)
                    let corners: [SIMD3<Float>] = [[-size, 0, 0], [-size * 0.4, 0, -size * 0.8], [size * 0.55, 0, -size], [size, 0, 0], [size * 0.45, 0, size * 0.65], [-size * 0.7, 0, size * 0.75]]
                    for i in 0..<corners.count { triangle(base + corners[i], base + corners[(i + 1) % corners.count], top) }
                case .stump:
                    let r = size * 0.32, h = size * 0.55
                    let a = base + SIMD3<Float>(-r, 0, -r), b = base + SIMD3<Float>(r, 0, -r)
                    let c = base + SIMD3<Float>(r, 0, r), d = base + SIMD3<Float>(-r, 0, r)
                    let up = SIMD3<Float>(0, h, 0)
                    for (v, w) in [(a,b), (b,c), (c,d), (d,a)] { triangle(v, w, w + up); triangle(v, w + up, v + up) }
                    triangle(a + up, b + up, c + up); triangle(a + up, c + up, d + up)
                }
            }
            if !positions.isEmpty { batches.append(.init(kind: kind, positions: positions, texcoords: texcoords, indices: indices)) }
        }
        return batches
    }
}

struct KareliaDetailBatch {
    let rocks: [KareliaDetailPlan.ShoreRock]
    let ground: [KareliaGroundBatch]

    init(plan: KareliaDetailPlan, cover: KareliaLandcover, field: KareliaHeightField) {
        rocks = plan.shoreRocks(in: cover)
        ground = KareliaGroundBatch.meshes(plan: plan, cover: cover, field: field)
    }
}

// One shared, root-anchored fir. Bark occupies the left strip of the Poly Haven
// twig sheet. The larger, lower-middle sprig is mapped from its base to its tip.
@MainActor
func makeKareliaFirMesh(height: Float) throws -> MeshResource {
    typealias Point = SIMD3<Float>
    var positions = [Point](), normals = [Point](), uv = [SIMD2<Float>](), indices = [UInt32]()
    func quad(_ a: Point, _ b: Point, _ c: Point, _ d: Point, bark: Bool) {
        let i = UInt32(positions.count)
        positions.append(contentsOf: [a, b, c, d])
        normals.append(contentsOf: repeatElement(simd_normalize(simd_cross(b - a, c - a)), count: 4))
        if bark {
            uv += [[0.01, 0.9], [0.12, 0.9], [0.12, 0.06], [0.01, 0.06]]
        } else {
            uv += [[0.27, 0.82], [0.64, 0.82], [0.64, 0.42], [0.27, 0.42]]
        }
        indices += [i, i+1, i+2, i, i+2, i+3]
    }
    func limb(_ a: Point, _ b: Point, base: Float, tip: Float, sides: Int) {
        let axis = simd_normalize(b - a)
        let reference: Point = abs(axis.y) > 0.9 ? [1, 0, 0] : [0, 1, 0]
        let across = simd_normalize(simd_cross(reference, axis))
        let other = simd_cross(axis, across)
        func radial(_ side: Int) -> Point {
            let angle = 2 * Float.pi * Float(side) / Float(sides)
            return across * cos(angle) + other * sin(angle)
        }
        for side in 0..<sides {
            let u = radial(side), v = radial(side + 1)
            quad(a + base*u, a + base*v, b + tip*v, b + tip*u, bark: true)
        }
    }
    let up = Point(0, 1, 0)
    limb(.zero, up * 0.55, base: 0.016, tip: 0.009, sides: 9)
    limb(up * 0.55, up, base: 0.009, tip: 0.001, sides: 9)
    for tier in 0..<13 {
        let t = Float(tier) / 13
        let base = up * (0.19 + 0.8 * t)
        let count = 8 - tier / 4
        for branch in 0..<count {
            let phase = Float(tier) * 2.4 + Float(branch) * 2 * .pi / Float(count)
            let radial = Point(cos(phase), 0, sin(phase))
            let side = Point(-radial.z, 0, radial.x)
            let reach = (0.026 + 0.19 * (1 - t)) * (0.91 + 0.09 * sin(phase * 3.2))
            let end = base + (radial - up * 0.19) * reach
            limb(base, end, base: reach * 0.045, tip: reach * 0.009, sides: 4)
            for spray in -1...1 {
                let offset = Float(spray)
                let start = base + (end - base) * (spray == 0 ? 0.18 : 0.10)
                let tip = end + (radial * 0.14 + side * offset * 0.47 + up * 0.06) * reach
                let width = (side + up * (offset * 0.55 + 0.14)) * reach * 0.34
                quad(start - width, start + width, tip + width, tip - width, bark: false)
            }
        }
    }
    var descriptor = MeshDescriptor(name: "Karelia close fir")
    descriptor.positions = .init(positions.map { $0 * height })
    descriptor.normals = .init(normals)
    descriptor.textureCoordinates = .init(uv)
    descriptor.primitives = .triangles(indices)
    return try MeshResource.generate(from: [descriptor])
}

struct ForestGridRecord {
    let x, z, elevation: UInt16
    let width, height: UInt8

    init(tree: KareliaForestPlan.Tree, origin: SIMD2<Float>, elevation meters: Float) {
        let local = (tree.position - origin) * 64
        x = UInt16(clamping: Int(local.x.rounded()))
        z = UInt16(clamping: Int(local.y.rounded()))
        elevation = UInt16(clamping: Int(((meters + 512) * 32).rounded()))
        width = UInt8(clamping: Int((tree.widthScale * 128).rounded()))
        height = UInt8(clamping: Int((tree.heightScale * 128).rounded()))
    }
}
