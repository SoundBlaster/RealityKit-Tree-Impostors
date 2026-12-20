import Foundation
import RealityKit
import simd

struct KareliaSettlements: Decodable {
    struct Place: Decodable, Identifiable {
        let id: Int
        let name, kind: String
        let x, z: Float
    }

    struct Building: Decodable {
        let center: SIMD2<Float>
        let length, width, yaw, height: Float
        let flat: Bool

        init(from decoder: Decoder) throws {
            var row = try decoder.unkeyedContainer()
            center = try SIMD2(row.decode(Float.self), row.decode(Float.self))
            length = try row.decode(Float.self)
            width = try row.decode(Float.self)
            yaw = try row.decode(Float.self)
            height = try row.decode(Float.self)
            flat = try row.decode(Int.self) == 1
        }
    }

    let places: [Place]
    let buildings: [Building]

    // Batch by 2 km cells so RealityKit can cull whole neighbourhoods.
    @MainActor
    func makeBuildings(terrain: KareliaHeightField, material: CustomMaterial) throws -> Entity {
        let root = Entity()
        let groups = Dictionary(grouping: buildings) { house in
            SIMD2(Int(floor(house.center.x / 2000)), Int(floor(house.center.y / 2000)))
        }
        for houses in groups.values {
            var vertices = [SIMD3<Float>](), uv = [SIMD2<Float>](), triangles = [UInt32]()
            func face(_ points: [SIMD3<Float>], _ coords: [SIMD2<Float>]) {
                let i = UInt32(vertices.count)
                vertices.append(contentsOf: points.map { $0 / 100 })
                uv.append(contentsOf: coords)
                triangles.append(contentsOf: [i,i+1,i+2])
                if points.count == 4 { triangles.append(contentsOf: [i,i+2,i+3]) }
            }
            for house in houses {
                let axis = SIMD2(cos(house.yaw), sin(house.yaw))
                let side = SIMD2(-axis.y,axis.x)
                let a = axis * (house.length / 2), b = side * (house.width / 2)
                let corners = [house.center-a-b, house.center+a-b, house.center+a+b, house.center-a+b]
                let bases = corners.map { SIMD3($0.x, terrain.elevation(east: $0.x, south: $0.y)-0.3, $0.y) }
                let eave = (bases.map(\.y).max() ?? 0) + house.height
                let tops = bases.map { SIMD3($0.x, eave, $0.z) }
                let tint = abs(sin(house.center.x * 0.14 + house.center.y * 0.07))
                let roofUV = SIMD2<Float>(-2-tint,0)
                for i in 0..<4 {
                    let j = (i+1)%4, span = i%2 == 0 ? house.length : house.width
                    face([bases[i],tops[i],tops[j],bases[j]], [
                        [0,0],[0,eave-bases[i].y],[span,eave-bases[j].y],[span,0]])
                }
                if house.flat {
                    face([tops[0],tops[3],tops[2],tops[1]],Array(repeating: roofUV,count: 4))
                } else {
                    let rise = SIMD3<Float>(0,min(4,house.width*0.28),0)
                    let r0 = (tops[0]+tops[3])*0.5+rise, r1 = (tops[1]+tops[2])*0.5+rise
                    face([tops[0],r0,r1,tops[1]],Array(repeating: roofUV,count: 4))
                    face([r0,tops[3],tops[2],r1],Array(repeating: roofUV,count: 4))
                    face([tops[0],tops[3],r0],Array(repeating: .zero,count: 3))
                    face([tops[2],tops[1],r1],Array(repeating: .zero,count: 3))
                }
            }
            var mesh = MeshDescriptor(name: "OSM settlement buildings")
            mesh.positions = .init(vertices)
            mesh.textureCoordinates = .init(uv)
            mesh.primitives = .triangles(triangles)
            root.addChild(ModelEntity(mesh: try MeshResource.generate(from: [mesh]), materials: [material]))
        }
        return root
    }
}
