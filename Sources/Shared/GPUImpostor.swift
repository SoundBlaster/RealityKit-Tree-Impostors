import Foundation
import Metal
import RealityKit
import simd

/// Shared experimental RealityKit/Metal asset constructor for macOS and iOS.
/// It does not install a game LOD or own camera state.
enum GPUImpostor {
    static func make(scale: Float, atlasURL: URL, metadataURL: URL, bundle: Bundle = .main,
                     writesDepth: Bool = true, depthURL: URL? = nil,
                     fastDepth: Bool = false, nearestView: Bool = false,
                     focusedView: Bool = false, alphaDither: Bool = false,
                     alphaBlend: Bool = false, singleBillboard: Bool = false) throws -> (ModelEntity, CustomMaterial) {
        guard scale > 0, let device = MTLCreateSystemDefaultDevice() else {
            throw NSError(domain: "Invalid impostor scale or missing Metal device", code: 1)
        }
        let library = try device.makeDefaultLibrary(bundle: bundle)
        guard !(nearestView && focusedView) else {
            throw NSError(domain: "Conflicting impostor view modes", code: 1)
        }
        guard !(alphaDither && alphaBlend),
              !(alphaDither || alphaBlend) || (focusedView && depthURL == nil) else {
            throw NSError(domain: "Alpha experiments require focused view without depth reprojection", code: 1)
        }
        let prefix = focusedView ? "treeImpostorFocused" : (nearestView ? "treeImpostorNearest" : "treeImpostor")
        let surfaceName = alphaDither ? "treeImpostorFocusedDitherSurface" : alphaBlend ?
            "treeImpostorFocusedBlendSurface" : depthURL == nil ? "\(prefix)Surface" :
            (fastDepth ? "\(prefix)DepthFastSurface" : "\(prefix)DepthSurface")
        let surface = CustomMaterial.SurfaceShader(named: surfaceName, in: library)
        let geometry = CustomMaterial.GeometryModifier(
            named: prefix + (singleBillboard ? "SingleGeometry" : "Geometry"), in: library)
        var material = try CustomMaterial(surfaceShader: surface, geometryModifier: geometry, lightingModel: .unlit)
        let atlas = try TextureResource.load(contentsOf: atlasURL, options: .init(semantic: .color))
        let metadata = try TextureResource.load(contentsOf: metadataURL, options: .init(semantic: .raw))
        material.baseColor = .init(tint: .white, texture: .init(atlas))
        if let depthURL {
            let depth = try TextureResource.load(contentsOf: depthURL, options: .init(semantic: .raw))
            material.emissiveColor = .init(texture: .init(depth))
        }
        material.custom = .init(value: [0, 10, 14, scale], texture: .init(metadata))
        material.blending = .transparent(opacity: .init(floatLiteral: 1))
        material.opacityThreshold = 0.25
        material.writesDepth = writesDepth
        material.faceCulling = .none

        // The geometry modifier overwrites positions. Conservative 3D bounds
        // keep RealityKit from culling cards rotated toward the camera.
        var positions = [SIMD3<Float>](), uv = [SIMD2<Float>](), indices = [UInt32]()
        let bounds = 3 * scale
        for i in 0..<(singleBillboard ? 1 : 8) {
            let n = UInt32(positions.count), z: Float = i % 2 == 0 ? -bounds : bounds
            positions += [[-bounds, -bounds, z], [bounds, -bounds, z], [bounds, bounds, z], [-bounds, bounds, z]]
            // Attribute values, unlike vertex IDs, survive mesh optimization.
            uv += [[0, Float(i)], [1, Float(i)], [2, Float(i)], [3, Float(i)]]
            indices += [n, n + 1, n + 2, n, n + 2, n + 3]
        }
        var descriptor = MeshDescriptor(name: singleBillboard ? "gpu-impostor-single" : "gpu-impostor-strips")
        descriptor.positions = .init(positions)
        descriptor.textureCoordinates = .init(uv)
        descriptor.primitives = .triangles(indices)
        return (ModelEntity(mesh: try MeshResource.generate(from: [descriptor]), materials: [material]), material)
    }
}
