import Foundation
import RealityKit
import simd

/// Road ribbons already split at DEM triangle edges. Only nearby 2 km chunks need GPU meshes.
@MainActor
final class KareliaRoadScene {
    let root = Entity()
    private let bytes: [UInt8]
    private let material: CustomMaterial
    private var chunks = [SIMD2<Int>: Range<Int>]()
    private var models = [SIMD2<Int>: ModelEntity]()
    private var center: SIMD2<Int>?
    private var detailed = false

    init(data: Data, material: CustomMaterial) throws {
        bytes = [UInt8](data)
        self.material = material
        guard bytes.count >= 8, bytes.prefix(4).elementsEqual("KRM1".utf8) else { throw CocoaError(.fileReadCorruptFile) }
        let count = u32(4)
        var i = 8
        for _ in 0..<count {
            guard i + 8 <= bytes.count else { throw CocoaError(.fileReadCorruptFile) }
            let key = SIMD2(u16(i), u16(i+2)), size = u32(i+4)
            i += 8
            guard i + size <= bytes.count, chunks[key] == nil else { throw CocoaError(.fileReadCorruptFile) }
            chunks[key] = i..<i+size
            i += size
        }
        guard i == bytes.count else { throw CocoaError(.fileReadCorruptFile) }
    }

    private func u16(_ i: Int) -> Int { Int(bytes[i]) + Int(bytes[i+1])*256 }
    private func u32(_ i: Int) -> Int { u16(i) + u16(i+2)*65536 }

    func update(focus: SIMD2<Float>, terrain: KareliaHeightField, visible: Bool) throws {
        root.isEnabled = visible
        guard visible else { return }
        let local = (focus + terrain.extentMeters/2) / 2000
        let tile = SIMD2(Int(floor(local.x)),Int(floor(local.y)))
        let fine = terrain.inset != nil
        guard tile != center || detailed != fine else { return }
        if detailed != fine {
            for model in models.values { model.removeFromParent() }
            models.removeAll()
        }
        for key in Array(models.keys) where abs(tile.x-key.x)>2 || abs(tile.y-key.y)>2 {
            models.removeValue(forKey: key)?.removeFromParent()
        }
        for z in (tile.y-2)...(tile.y+2) {
            for x in (tile.x-2)...(tile.x+2) {
                let key=SIMD2(x,z)
                guard models[key] == nil, let range=chunks[key] else { continue }
                let entity = try makeTile(key, range: range, terrain: terrain)
                root.addChild(entity)
                models[key] = entity
            }
        }
        center = tile
        detailed = fine
    }

    private func makeTile(_ key: SIMD2<Int>, range: Range<Int>, terrain: KareliaHeightField) throws -> ModelEntity {
        let origin = SIMD2(Float(key.x*2000), Float(key.y*2000)) - terrain.extentMeters/2
        var positions = [SIMD3<Float>](), uv = [SIMD2<Float>](), indices = [UInt32]()
        var i = range.lowerBound
        while i < range.upperBound {
            guard i+2 <= range.upperBound else { throw CocoaError(.fileReadCorruptFile) }
            let count=Int(bytes[i]), kind=bytes[i+1]
            i += 2
            guard count>=3, (1...4).contains(kind), i+count*5<=range.upperBound else { throw CocoaError(.fileReadCorruptFile) }
            let first=UInt32(positions.count)
            for _ in 0..<count {
                let point = origin + SIMD2(Float(u16(i)),Float(u16(i+2))) / 16
                let y = terrain.elevation(east: point.x, south: point.y) + 0.12
                positions.append(SIMD3(point.x,y,point.y) / 100)
                uv.append([Float(kind),Float(Int8(bitPattern: bytes[i+4])) / 127])
                i += 5
            }
            for j in 1..<(count-1) {
                indices.append(contentsOf: [first,first+UInt32(j),first+UInt32(j+1)])
            }
        }
        var mesh = MeshDescriptor(name: "OSM road ribbons")
        mesh.positions = .init(positions)
        mesh.textureCoordinates = .init(uv)
        mesh.primitives = .triangles(indices)
        return try ModelEntity(mesh: .generate(from: [mesh]), materials: [material])
    }
}
