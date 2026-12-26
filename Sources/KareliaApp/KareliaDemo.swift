import SwiftUI
import Combine
import RealityKit
import simd
import Metal
import GridContracts
import GridRealityKit

@GPURecord(.rgba8Unorm, "xLow", "xHigh", "zLow", "zHigh")
struct StandPosition {
    let xLow, xHigh, zLow, zHigh: UInt8
}

@GPURecord(.rgba8Unorm, "low", "high", "width", "height")
struct StandShape {
    let low, high, width, height: UInt8
}

private enum StandGrid {
    static let columns = 64

    static func pixels(_ tile: KareliaForestTile, trees: [KareliaForestPlan.Tree],
                       field: KareliaHeightField, canopy: Bool) throws -> [SIMD4<UInt8>] {
        let roles = canopy && tile.level == .horizon ? KareliaForestTile.canopyRoles(trees) : nil
        let origin = SIMD2(Float(tile.x), Float(tile.z)) * Float(KareliaForestTile.side)
        let rows = (trees.count + columns - 1) / columns
        var pixels = [SIMD4<UInt8>](repeating: .zero, count: rows * columns * 2)
        for (index, tree) in trees.enumerated() {
            if index.isMultiple(of: 256) { try Task.checkCancellation() }
            let elevation = field.elevation(east: tree.position.x, south: tree.position.y)
            let r = ForestGridRecord(tree: tree, origin: origin, elevation: elevation)
            pixels[2 * index] = StandPosition(xLow: UInt8(truncatingIfNeeded: r.x), xHigh: UInt8(r.x >> 8),
                                             zLow: UInt8(truncatingIfNeeded: r.z), zHigh: UInt8(r.z >> 8)).gpuTexel
            pixels[2 * index + 1] = StandShape(low: UInt8(truncatingIfNeeded: r.elevation),
                                              high: UInt8(r.elevation >> 8), width: roles.map { (r.width & 0xfc) | $0[index] } ?? r.width, height: r.height).gpuTexel
        }
        return pixels
    }
}


#if os(macOS)
import AppKit
private typealias PlatformColor = NSColor
#else
import UIKit
private typealias PlatformColor = UIColor
#endif

@main
struct KareliaDemoApp: App {
    var body: some SwiftUI.Scene {
        #if os(macOS)
        WindowGroup { KareliaContentView() }.defaultSize(width: 1100, height: 850)
        #else
        WindowGroup { KareliaContentView() }
        #endif
    }
}

private struct KareliaManifest: Decodable {
    struct Center: Decodable { let lat: Double, lon: Double }
    let center: Center
    let extentM: Float
    let heightShape: [Int]
    let shape: [Int]
    let pixelSizeM: Int
    let boundsM: [Double]
    let referenceDate: String
    let currentDate: String
    let fallbackDate: String
    let attribution: [String]
}

private struct WaterlineMetadata: Decodable {
    let origin: [Float]
    let spanM: Float
    let side: Int
}
private struct TreeManifest: Decodable { let orthoScale, centerHeight: Float }
private struct ShoreReliefMetadata: Decodable {
    let column, row, cells, side: Int
    let step: Float
    let focus: [Float]
}
private struct CanopyMetadata: Decodable { let shape: [Int], boundsM: [Double]; let pixelSizeM: Int }
private struct Candidate: Decodable { let x: Float, y: Float, pixels: Int, classId: Int; let lat: Double, lon: Double }
private struct RecentSources: Decodable {
    struct Entry: Decodable { let date: String, pixelCount: Int }
    let pixelCount: Int
    let sources: [Entry]
}

@MainActor
private final class KareliaController: ObservableObject {
    @Published var status = "Загрузка геоданных…"
    @Published var layerIndex = 0
    @Published var showAttribution = false
    @Published var recentLabel = "Составной слой; даты см. в источниках"
    @Published var selectedCandidate = ""
    @Published var areaPercentages = [Double]()
    @Published var elevationLabel = ""
    let view: ARView
    let anchor = AnchorEntity(world: .zero)
    let camera = PerspectiveCamera()
    var terrain: ModelEntity?
    var coarseShore: ModelEntity?
    var fineShoreTiles = [ModelEntity]()
    var observedWaterline: KareliaWaterline?
    var shoreSummerMaterial: CustomMaterial?
    @Published var detailedShoreEnabled = true
    var shoreInset: KareliaHeightInset?
    var shoreFocus = SIMD2<Float>.zero
    @Published var fineReliefEnabled = true
    var trees: ModelEntity?
    private var closeTrees = [ModelEntity]()
    private var matureTreeHeight: Float = 0
    private var firBuckets = [SIMD2<Int>: [simd_float4x4]]()
    private var closeFirCell: SIMD3<Int>?
    var treeMaterial: CustomMaterial?
    private let gridForest = !ProcessInfo.processInfo.arguments.contains("-KareliaDisableGridForest")
    private let canopyLOD = !ProcessInfo.processInfo.arguments.contains("-KareliaDisableCanopyLOD")
    private let horizonSites: Int = {
        let count = UserDefaults.standard.integer(forKey: "KareliaHorizonSites")
        return [1, 2, 4, 8].contains(count) ? count : 2
    }()
    private var gridMeshes = [Int: MeshResource]()
    private var coreMaterial: CustomMaterial?
    private var distantModels = [KareliaForestTile.Level: ModelComponent]()
    // In scene units, safely outside the 100 km map. A distant tile with this
    // uniform keeps its crowns visible while its detailed neighbours stream in.
    private static let noLocalPage: Float = 1_000_000
    private var displayedLocalPage: KareliaForestPlan?
    private var residentTiles = Set<KareliaForestTile>()
    private var distantEntities = [KareliaForestTile: ModelEntity]()
    private let distantRoot = Entity()
    @Published var showDistantForest = true {
        didSet { distantRoot.isEnabled = showDistantForest }
    }
    private var pendingLook = KareliaLookInput()
    private var needsFlightUpdate = false
    var atlasScale: Float = 0
    var terrainMaterials = [any RealityKit.Material]()
    var plantMaterial: CustomMaterial?
    var shrubMaterial: CustomMaterial?
    var stoneMaterial: UnlitMaterial?
    var shoreModels = [KareliaDetailPlan.ShoreRock.Prototype: ModelComponent]()
    var detailEntities = [ModelEntity]()
    var detailPlan: KareliaDetailPlan?
    var heightField: KareliaHeightField?
    var landcover: KareliaLandcover?
    var canopyDensity: KareliaCanopyDensity?
    var settlements: KareliaSettlements?
    private var buildingRoot: Entity?
    private var roadScene: KareliaRoadScene?
    var manifest: KareliaManifest?
    var targetEast: Float = 0
    var targetSouth: Float = 0
    var distance: Float = 1600 // RealityKit units; one unit represents 100 m.
    var angle: Float = .pi / 4
    private var flight: KareliaFlightCamera?
    private enum PointFlight {
        case automatic(KareliaPointFlight, started: TimeInterval)
        case held(SIMD3<Float>)
    }
    private var pointFlight: PointFlight?
    /// Only the selected destination gets a speculative local page. The two
    /// terrain switches identify the immutable inputs that can change in flight.
    private struct ArrivalForest: Equatable {
        let plan: KareliaForestPlan
        let fineRelief: Bool
        let detailedWaterline: Bool
    }
    private var arrivalForest: ArrivalForest?
    private var arrivalTask: Task<Void, Never>?
    private var arrivalBatch: KareliaTreeBatch?
    private var waveClock = KareliaWaveClock()
    private var frameSubscription: (any Cancellable)?
    private var lastMotion = -TimeInterval.infinity
    private var sceneryRevision = 0
    private var requestedScenery: KareliaSceneryPlan?
    private var forestWorker: (request: KareliaSceneryPlan, task: Task<KareliaTreeBatch, Never>)?
    private var sceneryWorker: (revision: Int, work: KareliaSceneryWork, task: Task<KareliaSceneryBatch, Error>)?
    private var tilePlan: KareliaForestPlan?
    private var wantedTiles = Set<KareliaForestTile>()
    private var orderedTiles = [KareliaForestTile]()
    private var shadowForest: KareliaForestPlan?
    private var lastTerrainParameters: SIMD4<Float>?
    lazy var keyboard = KareliaFlightInput { [weak self] axes, seconds in
        self?.fly(axes, seconds: seconds)
    }
    var forestPlan: KareliaForestPlan?
    var renderedTrees = [KareliaForestPlan.Tree]()
    var shadowStamp: KareliaShadowStamp?
    var shadowWindow: KareliaShadowWindow?
    var shadowTexture: TextureResource?
    @Published var shadowsEnabled = true
    var candidates = [Candidate]()
    var candidateIndex = -1

    init() {
        #if os(macOS)
        view = ARView(frame: .zero)
        #else
        view = KareliaKeyboardView(frame: .zero, cameraMode: .nonAR, automaticallyConfigureSession: false)
        #endif
        frameSubscription = view.scene.subscribe(to: SceneEvents.Update.self) { [weak self] event in
            guard let self else { return }
            self.waveClock.advance(by: event.deltaTime)
            let drag = self.pendingLook.take(frameDuration: event.deltaTime)
            let entering = self.flight == nil
            if drag != .zero {
                self.beginFlight()
                self.flight?.turn(yaw: drag.x * 0.005, pitch: -drag.y * 0.005)
            }
            self.keyboard.tick()
            if let travel = self.pointFlight, let field = self.heightField {
                switch travel {
                case let .automatic(route, started):
                    let elapsed = ProcessInfo.processInfo.systemUptime - started
                    self.flight = route.pose(at: elapsed, terrain: field)
                    self.markMotion()
                    self.needsFlightUpdate = true
                    if elapsed >= route.duration { self.pointFlight = nil }
                case let .held(target):
                    let previousEye = self.flight?.eye
                    self.flight?.approach(target, seconds: Float(event.deltaTime), terrain: field)
                    if self.flight?.eye != previousEye {
                        self.markMotion()
                        self.needsFlightUpdate = true
                    }
                }
            }
            if self.needsFlightUpdate || (entering && drag != .zero) {
                self.needsFlightUpdate = false
                self.updateCamera()
            } else if drag != .zero, let flight = self.flight {
                let eye = flight.eye / 100
                self.camera.look(at: eye + flight.forward, from: eye, relativeTo: nil)
                if self.layerIndex == 1 { self.updateTerrainMaterial() }
            }
            if self.waveClock.isPaused && ProcessInfo.processInfo.systemUptime - self.lastMotion >= 0.2 {
                self.waveClock.setMoving(false)
                self.updateCamera()
            }
        }
        do { try setup() } catch { status = "Ошибка загрузки: \(error)" }
    }

    private func asset(_ name: String, _ ext: String, subdirectory: String? = nil) throws -> URL {
        guard let url = Bundle.main.url(forResource: name, withExtension: ext, subdirectory: subdirectory) else {
            throw NSError(domain: "Missing \(subdirectory ?? "")/\(name).\(ext)", code: 1)
        }
        return url
    }

    private func setup() throws {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let manifest = try decoder.decode(KareliaManifest.self,
            from: Data(contentsOf: asset("manifest", "json", subdirectory: "Karelia")))
        guard manifest.heightShape.count == 2, manifest.heightShape[0] == manifest.heightShape[1],
              manifest.shape.count == 2 else { throw NSError(domain: "Invalid raster dimensions", code: 1) }
        let side = manifest.heightShape[0]
        let field = try KareliaHeightField(extentMeters: manifest.extentM, side: side,
                                            heights: readHeights("elevation", side: side))
        let relief = try decoder.decode(ShoreReliefMetadata.self,
            from: Data(contentsOf: asset("shore-relief", "json", subdirectory: "Karelia")))
        guard relief.focus.count == 2 else { throw CocoaError(.coderInvalidValue) }
        let inset = try KareliaHeightInset(base: field, column: relief.column, row: relief.row,
            cells: relief.cells, step: relief.step, heights: readHeights("shore-elevation", side: relief.side))
        shoreInset = inset
        shoreFocus = [relief.focus[0], relief.focus[1]]
        var cover = try KareliaLandcover(extentMeters: manifest.extentM, width: manifest.shape[1],
            height: manifest.shape[0], pixels: Array(Data(contentsOf: asset("landcover", "u8", subdirectory: "Karelia"))))
        let roads = try KareliaRoadMap(data: Data(contentsOf: asset("roads","bin",subdirectory: "Karelia")),
                                       extent: field.extentMeters)
        cover.roads = roads
        settlements = try decoder.decode(KareliaSettlements.self,
            from: Data(contentsOf: asset("settlements","json",subdirectory: "Karelia")))
        let waterMeta = try decoder.decode(WaterlineMetadata.self,
            from: Data(contentsOf: asset("shore-water", "json", subdirectory: "Karelia")))
        guard waterMeta.origin == [inset.origin.x, inset.origin.y], waterMeta.spanM == inset.span else {
            throw NSError(domain: "Summer waterline does not align with the shore mesh", code: 1)
        }
        let waterline = try KareliaWaterline(origin: inset.origin, span: inset.span, side: waterMeta.side,
            pixels: Array(Data(contentsOf: asset("shore-water", "u8", subdirectory: "Karelia"))))
        observedWaterline = waterline
        let canopyMetadata = try decoder.decode(CanopyMetadata.self,
            from: Data(contentsOf: asset("canopy-density", "json", subdirectory: "Karelia")))
        guard canopyMetadata.shape == manifest.shape, canopyMetadata.boundsM == manifest.boundsM,
              canopyMetadata.pixelSizeM == manifest.pixelSizeM else {
            throw NSError(domain: "Canopy grid does not match the Karelia dataset", code: 1)
        }
        canopyDensity = try KareliaCanopyDensity(extentMeters: manifest.extentM,
            width: manifest.shape[1], height: manifest.shape[0],
            pixels: Array(Data(contentsOf: asset("canopy-density", "u8", subdirectory: "Karelia"))))
        self.manifest = manifest
        self.heightField = field
        self.landcover = cover
        areaPercentages = cover.areaPercentages()
        candidates = try decoder.decode([Candidate].self,
            from: Data(contentsOf: asset("candidate-centers", "json", subdirectory: "Karelia")))
        let recent = try decoder.decode(RecentSources.self,
            from: Data(contentsOf: asset("recent-sources", "json", subdirectory: "Karelia")))
        if let newest = recent.sources.first, recent.pixelCount > 0 {
            let percent = 100 * Double(newest.pixelCount) / Double(recent.pixelCount)
            recentLabel = String(format: "%@: %.1f%%; остальное — октябрь и август 2026.", newest.date, percent)
        }
        #if os(macOS)
        view.environment.background = .color(PlatformColor(calibratedRed: 0.58, green: 0.72, blue: 0.78, alpha: 1))
        #else
        view.environment.background = .color(PlatformColor(red: 0.58, green: 0.72, blue: 0.78, alpha: 1))
        #endif
        view.scene.addAnchor(anchor)
        anchor.addChild(camera)
        camera.camera.fieldOfViewInDegrees = 45
        camera.camera.near = 0.01
        camera.camera.far = 5000
        let baseStep = field.extentMeters / Float(side - 1)
        let mesh = try makeTerrain(heights: field.heights, stride: side, origin: SIMD2(repeating: -field.extentMeters / 2),
            step: baseStep, extent: field.extentMeters, x: 0..<(side-1), z: 0..<(side-1), excluding: inset)
        guard let device = MTLCreateSystemDefaultDevice() else { throw NSError(domain: "Metal unavailable", code: 1) }
        let library = try device.makeDefaultLibrary(bundle: .main)
        let groundTexture = try TextureResource.load(contentsOf: asset("ground-moss", "png", subdirectory: "Karelia"),
                                                     options: .init(semantic: .color))
        let plantTexture = try TextureResource.load(contentsOf: asset("ground-grass-cutout", "png", subdirectory: "Karelia"),
                                                    options: .init(semantic: .color))
        let shrubTexture = try TextureResource.load(contentsOf: asset("taiga-shrubs", "png", subdirectory: "Karelia"),
                                                    options: .init(semantic: .color))
        let stoneTexture = try TextureResource.load(contentsOf: asset("ground-stone", "jpg", subdirectory: "Karelia"),
                                                    options: .init(semantic: .color))
        let waterMask = try TextureResource(image: cover.mask(for: 1), options: .init(semantic: .raw))
        let vegetation = try TextureResource(image: cover.vegetationMask(), options: .init(semantic: .raw))
        let lakeWaves = try TextureResource.load(contentsOf: asset("lake-waves", "png", subdirectory: "Karelia"),
                                                 options: .init(semantic: .raw, mipmapsMode: .none))
        let plantShader = CustomMaterial.SurfaceShader(named: "kareliaPlantSurface", in: library)
        var plant = try CustomMaterial(surfaceShader: plantShader, geometryModifier: nil, lightingModel: .unlit)
        plant.baseColor = .init(tint: .white, texture: .init(plantTexture))
        plant.blending = .transparent(opacity: .init(floatLiteral: 1))
        plant.faceCulling = .none
        plant.writesDepth = true
        plantMaterial = plant
        var shrub = plant
        shrub.baseColor = .init(tint: .white, texture: .init(shrubTexture))
        shrubMaterial = shrub
        var stone = UnlitMaterial()
        #if os(macOS)
        let stoneTint = PlatformColor(calibratedRed: 0.55, green: 0.57, blue: 0.54, alpha: 1)
        #else
        let stoneTint = PlatformColor(red: 0.55, green: 0.57, blue: 0.54, alpha: 1)
        #endif
        stone.color = .init(tint: stoneTint, texture: .init(stoneTexture))
        stone.faceCulling = .none
        stoneMaterial = stone
        let rockShader = CustomMaterial.SurfaceShader(named: "kareliaRockSurface", in: library)
        for prototype in KareliaDetailPlan.ShoreRock.Prototype.allCases {
            let name = prototype.rawValue
            let url = try asset(name, "usdc", subdirectory: "Karelia")
            guard let model = try ModelEntity.loadModel(contentsOf: url).model else {
                throw NSError(domain: "Missing rock geometry: \(name)", code: 1)
            }
            let diffuse = try TextureResource.load(contentsOf: asset(name, "jpg", subdirectory: "Karelia"),
                                                   options: .init(semantic: .color))
            var material = try CustomMaterial(surfaceShader: rockShader, lightingModel: .unlit)
            material.baseColor = .init(tint: .white, texture: .init(diffuse))
            // Exposed slabs are darker with a higher wet band than loose stones.
            material.custom.value = prototype == .slab ? [0.48, 0.60, 0, 0] : [1, 0.23, 0, 0]
            shoreModels[prototype] = ModelComponent(mesh: model.mesh, materials: [material])
        }
        var roadMaterial = try CustomMaterial(surfaceShader: .init(named: "kareliaRoadSurface", in: library),
                                              lightingModel: .unlit)
        roadMaterial.faceCulling = .none
        let ribbons = try KareliaRoadScene(data: Data(contentsOf: asset("road-ribbons","bin",subdirectory: "Karelia")),
                                          material: roadMaterial)
        roadScene = ribbons
        anchor.addChild(ribbons.root)
        let roadOverview = try TextureResource.load(contentsOf: asset("roads-overview","png",subdirectory: "Karelia"),
                                                     options: .init(semantic: .raw))
        if let settlements {
            var building = try CustomMaterial(surfaceShader: .init(named: "kareliaBuildingSurface", in: library),
                                              lightingModel: .unlit)
            building.faceCulling = .none
            let root = try settlements.makeBuildings(terrain: field, material: building)
            anchor.addChild(root)
            buildingRoot = root
        }
        func photographicMaterial(shader name: String, photo: TextureResource, water: TextureResource,
                                  summer: Bool, geometry: CustomMaterial.GeometryModifier? = nil) throws -> CustomMaterial {
            let shader = CustomMaterial.SurfaceShader(named: name, in: library)
            var mat = try CustomMaterial(surfaceShader: shader, geometryModifier: geometry, lightingModel: .unlit)
            mat.baseColor = .init(tint: .white, texture: .init(photo))
            mat.custom.texture = .init(groundTexture)
            mat.roughness = .init(texture: .init(water))
            mat.metallic = .init(texture: .init(vegetation))
            mat.specular = .init(texture: .init(roadOverview))
            if summer {
                mat.emissiveColor = .init(texture: .init(lakeWaves))
            }
            return mat
        }
        let localWater = try TextureResource(image: KareliaLandcover.grayscaleImage(waterline.pixels,
            width: waterline.side, height: waterline.side), options: .init(semantic: .raw))
        let shorePhoto = try TextureResource.load(contentsOf: asset("shore-summer", "png", subdirectory: "Karelia"),
                                                  options: .init(semantic: .color))
        var localSummer = try photographicMaterial(shader: "kareliaShoreSummerSurface", photo: shorePhoto,
            water: localWater, summer: true, geometry: .init(named: "kareliaShoreUV", in: library))
        localSummer.secondaryTextureCoordinateTransform = .init(
            offset: -(inset.origin + field.extentMeters / 2) / inset.span,
            scale: SIMD2(repeating: field.extentMeters / inset.span))
        shoreSummerMaterial = localSummer
        terrainMaterials = try ["recent-display", "satellite-display", "candidate-overlay", "cover-map"].enumerated().map { index, name -> any RealityKit.Material in
            let texture = try TextureResource.load(contentsOf: asset(name, "png", subdirectory: "Karelia"),
                                                   options: .init(semantic: .color))
            if index < 2 {
                return try photographicMaterial(shader: index == 1 ? "kareliaSummerSurface" : "kareliaGroundSurface",
                                                photo: texture, water: waterMask, summer: index == 1)
            }
            var mat = UnlitMaterial()
            mat.color = .init(tint: .white, texture: .init(texture))
            return mat
        }
        let terrain = ModelEntity(mesh: mesh, materials: [terrainMaterials[0]])
        self.terrain = terrain
        anchor.addChild(terrain)
        let shoreMesh = try makeTerrain(heights: field.heights, stride: side,
            origin: SIMD2(repeating: -field.extentMeters / 2), step: baseStep, extent: field.extentMeters,
            x: inset.column..<(inset.column + inset.cells), z: inset.row..<(inset.row + inset.cells))
        let coarse = ModelEntity(mesh: shoreMesh, materials: [terrainMaterials[0]])
        coarseShore = coarse
        anchor.addChild(coarse)

        let tree = try decoder.decode(TreeManifest.self, from: Data(contentsOf: asset("manifest", "json", subdirectory: "KareliaTree")))
        // The fir fixture was prepared at 24% scale; enlarge it for plausible mature trees.
        atlasScale = tree.orthoScale * 3 / 100
        let (entity, material) = try GPUImpostor.make(scale: atlasScale,
            atlasURL: asset("taiga-canopy", "png", subdirectory: "Karelia"),
            metadataURL: asset("taiga-metadata", "png", subdirectory: "Karelia"), focusedView: true)
        shadowStamp = try KareliaShadowStamp(resources: asset("manifest", "json", subdirectory: "KareliaTree").deletingLastPathComponent())
        trees = entity
        func firMaterial(_ geometry: String, _ surface: String) throws -> CustomMaterial {
            var fir = try CustomMaterial(surfaceShader: .init(named: surface, in: library),
                                         geometryModifier: .init(named: geometry, in: library), lightingModel: .unlit)
            fir.baseColor = material.baseColor
            fir.custom = material.custom
            fir.blending = material.blending
            fir.opacityThreshold = material.opacityThreshold
            fir.writesDepth = true
            fir.faceCulling = .none
            return fir
        }
        var nearMaterial = try firMaterial("kareliaNearFirGeometry", "kareliaNearFirSurface")
        // The shader discards holes and LOD samples before writing depth.
        nearMaterial.blending = .opaque
        matureTreeHeight = 2 * tree.centerHeight * 3 / 100
        for species in ["pine", "spruce", "birch"] {
            let prefix = "taiga-" + species
            let meshURL = try asset(prefix, "usdc", subdirectory: "Karelia")
            guard let mesh = try ModelEntity.loadModel(contentsOf: meshURL).model?.mesh else {
                throw NSError(domain: "Missing TreeGen mesh: \(species)", code: 1)
            }
            var close = try firMaterial("kareliaMeshFirGeometry", "kareliaMeshFirSurface")
            let leaf = try TextureResource.load(contentsOf: asset(prefix + "-leaf", "png", subdirectory: "Karelia"),
                                                options: .init(semantic: .color))
            let bark = try TextureResource.load(contentsOf: asset(prefix + "-bark", "png", subdirectory: "Karelia"),
                                                options: .init(semantic: .color))
            close.baseColor = .init(tint: .white, texture: .init(leaf))
            close.custom.texture = .init(bark)
            close.blending = .opaque
            let plant = ModelEntity(mesh: mesh, materials: [close])
            plant.isEnabled = false
            anchor.addChild(plant)
            closeTrees.append(plant)
        }
        treeMaterial = nearMaterial
        entity.model?.materials = [nearMaterial]
        var quad = MeshDescriptor(name: "Karelia distant fir")
        quad.positions = .init([[-atlasScale, 0, 0], [atlasScale, 0, 0], [atlasScale, atlasScale, 0], [-atlasScale, atlasScale, 0]])
        quad.textureCoordinates = .init([[0, 0], [1, 0], [1, 1], [0, 1]])
        quad.primitives = .triangles([0, 1, 2, 0, 2, 3])
        let quadMesh = try MeshResource.generate(from: [quad])
        for level in KareliaForestTile.Level.allCases {
            let geometry = canopyLOD ? "kareliaCanopyGeometry" : "kareliaGridFirGeometry"
            var far = try firMaterial(gridForest ? geometry : "kareliaDistantFirGeometry", "kareliaDistantFirSurface")
            let name = level == .middle ? "taiga-stand-middle" : "taiga-stand-horizon"
            let stand = try TextureResource.load(contentsOf: asset(name, "png", subdirectory: "Karelia"),
                                                 options: .init(semantic: .color, mipmapsMode: .allocateAndGenerateAll))
            far.baseColor = .init(tint: .white, texture: .init(stand))
            if gridForest && canopyLOD && level == .horizon &&
                !ProcessInfo.processInfo.arguments.contains("-KareliaDisableCanopyCore") {
                var core = try CustomMaterial(surfaceShader: .init(named: "kareliaCoreSurface", in: library),
                                              geometryModifier: .init(named: "kareliaCoreGeometry", in: library),
                                              lightingModel: .unlit)
                core.blending = .opaque
                core.writesDepth = true
                core.faceCulling = .none
                core.baseColor = far.baseColor
                core.custom.value = [atlasScale, level.reach / 100, Self.noLocalPage, Self.noLocalPage]
                coreMaterial = core
            }
            far.custom.value = [atlasScale, level.reach / 100, Self.noLocalPage, Self.noLocalPage]
            distantModels[level] = ModelComponent(mesh: quadMesh, materials: [far])
        }
        anchor.addChild(distantRoot)
        entity.isEnabled = false
        anchor.addChild(entity)
        updateCamera()
    }

    private func readHeights(_ name: String, side: Int) throws -> [Float] {
        let raw = try Data(contentsOf: asset(name, "f32", subdirectory: "Karelia"), options: .mappedIfSafe)
        guard (2...10_000).contains(side), raw.count == side * side * 4 else { throw CocoaError(.coderInvalidValue) }
        return raw.withUnsafeBytes { bytes in
            (0..<(side * side)).map { i in
                Float(bitPattern: UInt32(littleEndian: bytes.loadUnaligned(fromByteOffset: i * 4, as: UInt32.self)))
            }
        }
    }

    // Ranges select cells. Every tile includes its last row and column of vertices.
    private func makeTerrain(heights: [Float], stride: Int, origin: SIMD2<Float>, step: Float, extent: Float,
                             x: Range<Int>, z: Range<Int>, excluding hole: KareliaHeightInset? = nil) throws -> MeshResource {
        let width = x.count + 1, count = width * (z.count + 1)
        var positions = [SIMD3<Float>](), uv = [SIMD2<Float>](), indices = [UInt32]()
        positions.reserveCapacity(count)
        uv.reserveCapacity(count)
        indices.reserveCapacity(x.count * z.count * 6)
        for row in z.lowerBound...z.upperBound {
            for column in x.lowerBound...x.upperBound {
                let meters = origin + SIMD2(Float(column), Float(row)) * step
                positions.append([meters.x / 100, heights[row * stride + column] / 100, meters.y / 100])
                uv.append([0.5 + meters.x / extent, 0.5 - meters.y / extent])
                guard column < x.upperBound, row < z.upperBound else { continue }
                if let hole, column >= hole.column, column < hole.column + hole.cells,
                   row >= hole.row, row < hole.row + hole.cells { continue }
                let a = UInt32((row - z.lowerBound) * width + column - x.lowerBound)
                let b = a + 1, c = a + UInt32(width), d = c + 1
                indices.append(contentsOf: [a, c, b, b, c, d])
            }
        }
        var descriptor = MeshDescriptor(name: "karelia-utm-terrain")
        descriptor.positions = .init(positions)
        descriptor.textureCoordinates = .init(uv)
        descriptor.primitives = .triangles(indices)
        return try MeshResource.generate(from: [descriptor])
    }

    private func usesFineRelief(at focus: SIMD2<Float>, distance: Float) -> Bool {
        guard fineReliefEnabled, let inset = shoreInset, distance <= 24 else { return false }
        let offset = focus - inset.origin
        let margin = distance * 135
        return offset.x >= -margin && offset.y >= -margin
            && offset.x <= inset.span + margin && offset.y <= inset.span + margin
    }

    private func updateShoreResolution() throws {
        guard let inset = shoreInset, let field = heightField else { return }
        let active = usesFineRelief(at: [targetEast, targetSouth], distance: distance)
        guard active != (field.inset != nil) else { return }
        if active && fineShoreTiles.isEmpty {
            // Smaller tile bounds let RealityKit cull geometry outside a close view.
            var tiles = [ModelEntity]()
            let last = inset.side - 1, tileCells = 200
            for row in stride(from: 0, to: last, by: tileCells) {
                for column in stride(from: 0, to: last, by: tileCells) {
                    let mesh = try makeTerrain(heights: inset.heights, stride: inset.side,
                        origin: inset.origin, step: inset.step, extent: field.extentMeters,
                        x: column..<min(column + tileCells, last), z: row..<min(row + tileCells, last))
                    tiles.append(ModelEntity(mesh: mesh, materials: [terrainMaterials[layerIndex]]))
                }
            }
            fineShoreTiles = tiles
            for tile in tiles { anchor.addChild(tile) }
        }
        coarseShore?.isEnabled = !active
        for tile in fineShoreTiles { tile.isEnabled = active }
        heightField?.inset = active ? inset : nil
        invalidateShoreScenery()
    }

    private func invalidateShoreScenery() {
        sceneryRevision += 1
        // Both shoreline inputs occupy the same surveyed inset. Retain the rest
        // of the tile cache when crossing its boundary or switching map layers.
        if let inset = shoreInset {
            let end = inset.origin + inset.span
            func intersects(_ lo: SIMD2<Float>, _ hi: SIMD2<Float>) -> Bool {
                lo.x <= end.x && lo.y <= end.y && hi.x >= inset.origin.x && hi.y >= inset.origin.y
            }
            let side = Float(KareliaForestTile.side)
            residentTiles = residentTiles.filter { tile in
                let lo = SIMD2(Float(tile.x), Float(tile.z)) * side
                return !intersects(lo, lo + side)
            }
            if let forest = forestPlan {
                let lo = SIMD2(Float(forest.minX), Float(forest.minZ)) * forest.spacingMeters
                let hi = SIMD2(Float(forest.maxX + 1), Float(forest.maxZ + 1)) * forest.spacingMeters
                if intersects(lo, hi) { forestPlan = nil }
            }
        } else {
            residentTiles.removeAll()
            forestPlan = nil
        }
        detailPlan = nil
        shadowWindow = nil
        shadowTexture = nil
        shadowForest = nil
        lastTerrainParameters = nil
    }

    func setFineRelief(_ enabled: Bool) {
        fineReliefEnabled = enabled
        updateCamera()
    }

    func goToPlace(_ place: KareliaSettlements.Place) {
        resetFlight()
        targetEast = place.x
        targetSouth = place.z
        angle = .pi / 4
        distance = place.kind == "town" || place.kind == "city" ? 5 : 2.8
        selectedCandidate = place.name
        setLayer(1)
    }

    func goToShore() {
        resetFlight()
        targetEast = shoreFocus.x
        targetSouth = shoreFocus.y
        angle = .pi / 4
        distance = 1.25
        selectedCandidate = ""
        setLayer(1)
        updateCamera()
    }

    func setLayer(_ index: Int) {
        guard terrainMaterials.indices.contains(index) else { return }
        layerIndex = index
        _ = synchronizeWaterline()
        lastTerrainParameters = nil
        updateCamera()
        updateTerrainMaterial()
        for entity in detailEntities { entity.isEnabled = index < 2 }
    }

    private func synchronizeWaterline() -> Bool {
        let active = detailedShoreEnabled && layerIndex == 1
        guard active != (landcover?.waterline != nil) else { return false }
        landcover?.waterline = active ? observedWaterline : nil
        invalidateShoreScenery()
        return true
    }

    func setDetailedShore(_ enabled: Bool) {
        detailedShoreEnabled = enabled
        if synchronizeWaterline() { updateCamera() }
    }

    private func cameraMaterial(_ selected: any RealityKit.Material, parameters: SIMD4<Float>) -> any RealityKit.Material {
        guard var material = selected as? CustomMaterial else { return selected }
        if parameters.x < 0, let shadowTexture {
            material.ambientOcclusion = .init(texture: .init(shadowTexture))
        }
        material.custom.value = parameters
        return material
    }

    private func updateTerrainMaterial() {
        guard terrainMaterials.indices.contains(layerIndex) else { return }
        let showShadow = shadowsEnabled && distance < 4 && shadowWindow != nil && shadowTexture != nil
        let lod = (min(distance, 28) * 64).rounded() / 64
        let origin = (shadowWindow?.origin ?? .zero) / 100
        let parameters = SIMD4<Float>(showShadow ? -lod : lod, origin.x, origin.y, layerIndex == 1 ? waveClock.shaderTime : 0)
        guard lastTerrainParameters != parameters else { return }
        lastTerrainParameters = parameters
        let regional = cameraMaterial(terrainMaterials[layerIndex], parameters: parameters)
        terrain?.model?.materials = [regional]
        let local: any RealityKit.Material
        if landcover?.waterline != nil, let shoreSummerMaterial {
            local = cameraMaterial(shoreSummerMaterial, parameters: parameters)
        } else {
            local = regional
        }
        coarseShore?.model?.materials = [local]
        for tile in fineShoreTiles { tile.model?.materials = [local] }
    }

    func toggleShadows() {
        shadowsEnabled.toggle()
        updateCamera()
    }

    func zoom(_ factor: Float) {
        cancelArrivalForest()
        pointFlight = nil
        if flight != nil {
            markMotion()
            flight?.advance(input: [0, 0, 1], meters: distance * 100 * (1 - factor))
        } else {
            distance = max(0.15, min(2400, distance * factor))
        }
        updateCamera()
    }
    func nearTrees() {
        resetFlight()
        if let cover = landcover, cover.value(east: targetEast, south: targetSouth) != 2 {
            search: for radius in stride(from: Float(100), through: 2000, by: 100) {
                for direction in 0..<24 {
                    let angle = Float(direction) * 2 * .pi / 24
                    let east = targetEast + cos(angle) * radius
                    let south = targetSouth + sin(angle) * radius
                    if cover.value(east: east, south: south) == 2 {
                        targetEast = east
                        targetSouth = south
                        break search
                    }
                }
            }
        }
        distance = 0.25
        updateCamera()
    }
    func rotate() {
        cancelArrivalForest()
        pointFlight = nil
        if flight != nil { markMotion(); flight?.turn(yaw: .pi / 4, pitch: 0) }
        else { angle += .pi / 4 }
        updateCamera()
    }
    func nextCandidate() {
        guard !candidates.isEmpty, let manifest else { return }
        resetFlight()
        candidateIndex = (candidateIndex + 1) % candidates.count
        let candidate = candidates[candidateIndex]
        targetEast = (candidate.x / Float(manifest.shape[1]) - 0.5) * manifest.extentM
        targetSouth = (candidate.y / Float(manifest.shape[0]) - 0.5) * manifest.extentM
        let hectares = Double(candidate.pixels) * Double(manifest.pixelSizeM * manifest.pixelSizeM) / 10_000
        let period = candidate.classId == 5 ? "2025–2026" : "2021–2026, неопределённо"
        selectedCandidate = String(format: "Центр ≈ %.4f, %.4f · ≈ %.1f га · %@", candidate.lat, candidate.lon, hectares, period)
        distance = 10
        setLayer(2)
        updateCamera()
    }
    private func resetFlight() {
        cancelArrivalForest()
        pointFlight = nil
        keyboard.stop()
        pendingLook = KareliaLookInput()
        needsFlightUpdate = false
        waveClock.setMoving(false)
        flight = nil
    }

    func overview() {
        resetFlight()
        targetEast = 0
        targetSouth = 0
        distance = 1600
        updateCamera()
    }

    private func markMotion() {
        lastMotion = ProcessInfo.processInfo.systemUptime
        waveClock.setMoving(true)
    }

    private func beginFlight() {
        cancelArrivalForest()
        pointFlight = nil
        markMotion()
        guard flight == nil, heightField != nil else { return }
        flight = currentCameraPose()
    }

    private func currentCameraPose() -> KareliaFlightCamera {
        let pose = camera.transformMatrix(relativeTo: nil)
        let eye = pose.columns.3
        let back = pose.columns.2
        return KareliaFlightCamera(eye: SIMD3(eye.x, eye.y, eye.z) * 100,
                                   direction: -SIMD3(back.x, back.y, back.z))
    }

    private func terrainHit(at point: CGPoint) -> (target: SIMD3<Float>, field: KareliaHeightField)? {
        guard view.bounds.contains(point), var field = heightField,
              let ray = view.ray(through: point),
              var target = field.firstHit(origin: ray.origin * 100, direction: ray.direction,
                                          maxDistance: camera.camera.far * 100) else { return nil }

        // Pick the visible mesh, then resolve the same map coordinate on the
        // arrival mesh when zooming into the high-resolution shoreline.
        field.inset = fineReliefEnabled ? shoreInset : nil
        target.y = field.elevation(east: target.x, south: target.z)
        return (target, field)
    }

    func travel(to point: CGPoint) {
        guard let hit = terrainHit(at: point) else { return }
        let start = currentCameraPose()
        guard let route = KareliaPointFlight(from: start, to: hit.target, terrain: hit.field) else { return }
        startPointFlight(.automatic(route, started: ProcessInfo.processInfo.systemUptime), from: start)
        prepareArrivalForest(eye: route.pose(at: route.duration, terrain: hit.field).eye, terrain: hit.field)
    }

    private func startPointFlight(_ travel: PointFlight, from start: KareliaFlightCamera) {
        cancelArrivalForest()
        keyboard.stop()
        pendingLook = KareliaLookInput()
        flight = start
        pointFlight = travel
        markMotion()
    }

    private func cancelArrivalForest() {
        arrivalTask?.cancel()
        arrivalTask = nil
        arrivalForest = nil
        arrivalBatch = nil
    }

    private func prepareArrivalForest(eye: SIMD3<Float>, terrain: KareliaHeightField) {
        guard let cover = landcover else { return }
        let range = Self.flightDistance(eye: eye, field: terrain)
        var field = terrain
        field.inset = usesFineRelief(at: [eye.x, eye.z], distance: range) ? shoreInset : nil
        let plan = KareliaForestPlan.aroundEye(extent: field.extentMeters, eye: eye, distance: range)
        let key = ArrivalForest(plan: plan, fineRelief: field.inset != nil, detailedWaterline: cover.waterline != nil)
        guard plan != forestPlan || key.fineRelief != (heightField?.inset != nil) else { return }
        arrivalForest = key
        let density = canopyDensity
        arrivalTask = Task.detached(priority: .userInitiated) { [weak self, field] in
            let batch = KareliaTreeBatch(plan: plan, cover: cover, density: density, field: field)
            guard !Task.isCancelled else { return }
            await self?.finishArrivalForest(batch, for: key)
        }
    }

    private var arrivalOwnsRequestedForest: Bool {
        guard let key = arrivalForest else { return false }
        return key.plan == requestedScenery?.forest && key.fineRelief == (heightField?.inset != nil)
            && key.detailedWaterline == (landcover?.waterline != nil)
    }

    private func finishArrivalForest(_ batch: KareliaTreeBatch, for key: ArrivalForest) {
        guard !Task.isCancelled, key == arrivalForest else { return }
        arrivalTask = nil
        arrivalBatch = batch
        consumeArrivalForest()
        prepareScenery()
    }

    private func consumeArrivalForest() {
        guard arrivalOwnsRequestedForest, let batch = arrivalBatch, let key = arrivalForest else { return }
        if forestPlan != key.plan {
            do { try applyTrees(plan: key.plan, batch: batch) }
            catch { status = "Ошибка загрузки леса: \(error)" }
        }
        cancelArrivalForest()
    }

    func look(delta: CGSize) {
        pendingLook.add([Float(delta.width), Float(delta.height)], at: ProcessInfo.processInfo.systemUptime)
    }

    #if os(iOS)
    func beginApproach(at point: CGPoint) {
        guard let hit = terrainHit(at: point) else { return }
        startPointFlight(.held(hit.target), from: currentCameraPose())
    }

    func endApproach() {
        if case .held = pointFlight { pointFlight = nil }
    }

    func moveByTouch(pan: SIMD2<Float>, rangeFactor: Float) {
        beginFlight()
        guard let eye = flight?.eye, let field = heightField else { return }
        flight?.moveByTouch(pan: pan, rangeFactor: rangeFactor,
                            ground: field.elevation(east: eye.x, south: eye.z))
        needsFlightUpdate = true
    }
    #endif

    func fly(_ input: SIMD3<Float>, seconds: Float = 0.25) {
        beginFlight()
        guard let eye = flight?.eye, let field = heightField else { return }
        let clearance = eye.y - field.elevation(east: eye.x, south: eye.z)
        let speed = min(24_000, max(8, clearance * 0.8))
        flight?.advance(input: input, meters: speed * seconds)
        needsFlightUpdate = true
    }

    private static func flightDistance(eye: SIMD3<Float>, field: KareliaHeightField) -> Float {
        let clearance = eye.y - field.elevation(east: eye.x, south: eye.z)
        return min(2400, max(0.15, clearance / 80))
    }

    private func updateCamera() {
        guard let base = heightField else { return }
        if let flight {
            // Keep local scenery anchored to the observer on rotation.
            let eye = flight.eye
            distance = Self.flightDistance(eye: eye, field: base)
            let half = base.extentMeters / 2
            targetEast = max(-half, min(half, eye.x))
            targetSouth = max(-half, min(half, eye.z))
        }
        do { try updateShoreResolution() } catch { status = "Ошибка рельефа: \(error)"; return }
        guard let field = heightField else { return }
        let height = field.elevation(east: targetEast, south: targetSouth) / 100
        let local = field.inset?.elevation(east: targetEast, south: targetSouth) != nil
        let label = String(format: "Высота поверхности ≈ %.0f м · сетка %@", height * 100, local ? "2 м" : "200 м")
        if elevationLabel != label { elevationLabel = label }
        let position: SIMD3<Float>
        let focus = SIMD2(targetEast, targetSouth)
        if var pose = flight {
            pose.clearGround(at: field.elevation(east: pose.eye.x, south: pose.eye.z))
            flight = pose
            position = pose.eye / 100
            camera.look(at: position + pose.forward, from: position, relativeTo: nil)
        } else {
            let target = SIMD3<Float>(targetEast / 100, height, targetSouth / 100)
            position = target + SIMD3<Float>(sin(angle) * distance * 0.78, distance * 0.8,
                                             cos(angle) * distance * 0.78)
            camera.look(at: target, from: position, relativeTo: nil)
        }
        buildingRoot?.isEnabled = layerIndex < 2 && distance < 60
        do { try roadScene?.update(focus: focus, terrain: field, visible: layerIndex < 2 && distance < 60) }
        catch { status = "Ошибка загрузки дорожной сети"; return }
        let plan = KareliaForestPlan.usesFlightLOD(distance: distance) || flight != nil
            ? KareliaForestPlan.aroundEye(extent: field.extentMeters, eye: position * 100, distance: distance)
            : KareliaForestPlan(extentMeters: field.extentMeters, centerEast: focus.x, centerSouth: focus.y,
                                distance: distance)
        let detail = KareliaDetailPlan(extentMeters: field.extentMeters, centerEast: targetEast,
                                      centerSouth: targetSouth, distance: distance)
        let shadow = shadowsEnabled && distance < 4 ? KareliaShadowWindow(center: focus) : nil
        requestedScenery = KareliaSceneryPlan(revision: sceneryRevision, forest: plan, detail: detail,
                                              shadow: shadow, moving: waveClock.isPaused)
        consumeArrivalForest()
        prepareScenery()
        if layerIndex < 2 { updateTerrainMaterial() }
        updateFirLOD(eye: position)
        guard let manifest else { return }
        let ready = "100 × 100 км · \(manifest.pixelSizeM) м/пиксель · изменения: 2025–2026"
        if status != ready { status = ready }
    }

    private func updateFirLOD(eye position: SIMD3<Float>) {
        var local = displayedLocalPage != nil
        do { try updateCloseFirs(eye: position) } catch {
            local = false
            closeTrees.forEach { $0.isEnabled = false }
            status = "Ошибка подготовки ближних деревьев"
        }
        let parameters = SIMD4(position.x, position.y, position.z, local ? atlasScale : -atlasScale)
        if var material = treeMaterial, material.custom.value != parameters {
            material.custom.value = parameters
            trees?.model?.materials = [material]
            treeMaterial = material
        }
    }

    private func updateCloseFirs(eye: SIMD3<Float>) throws {
        let grid = eye / 0.16
        let cell = SIMD3(Int(floor(grid.x)), Int(floor(grid.y)), Int(floor(grid.z)))
        guard cell != closeFirCell, closeTrees.count == 3 else { return }
        let center = (SIMD3<Float>(cell) + 0.5) * 0.16
        let bucket = KareliaTreeBatch.firBucket(center)
        var groups = Array(repeating: [simd_float4x4](), count: closeTrees.count)
        // 64 m covers the 50 m draw radius plus the half-diagonal of a 16 m cell.
        for x in (bucket.x - 1)...(bucket.x + 1) {
            for z in (bucket.y - 1)...(bucket.y + 1) {
                guard let group = firBuckets[[x, z]] else { continue }
                for matrix in group {
                    let p = matrix.columns.3
                    if simd_distance_squared(center, [p.x, p.y, p.z]) <= 0.64 * 0.64 {
                        let species = KareliaForestPlan.speciesIndex(worldXZ: [p.x, p.z])
                        var scaled = matrix
                        scaled.columns.0 *= matureTreeHeight
                        scaled.columns.1 *= matureTreeHeight
                        scaled.columns.2 *= matureTreeHeight
                        groups[species].append(scaled)
                    }
                }
            }
        }
        for (plant, transforms) in zip(closeTrees, groups) {
            plant.isEnabled = !transforms.isEmpty
            guard !transforms.isEmpty, let model = plant.model else { continue }
            let data = try LowLevelInstanceData(instanceCount: transforms.count)
            data.withMutableTransforms { _ = $0.update(from: transforms) }
            plant.components.set(try MeshInstancesComponent(mesh: model.mesh, instances: data,
                bounds: BoundingBox(min: center - 1, max: center + 1)))
        }
        closeFirCell = cell
    }

    /// The local canopy and the rest of the scenery advance independently.
    /// Each lane keeps at most one worker and reads the latest demand on completion.
    private func prepareScenery() {
        guard let plan = requestedScenery, let cover = landcover, let field = heightField else { return }
        prepareLocalForest(for: plan, cover: cover, field: field)
        updateTileDemand(for: plan.forest, extent: field.extentMeters)
        prepareSecondaryScenery(for: plan, cover: cover, field: field)
    }

    private func prepareLocalForest(for plan: KareliaSceneryPlan, cover: KareliaLandcover, field: KareliaHeightField) {
        if let worker = forestWorker {
            if worker.request.revision != plan.revision || !worker.request.forest.canDisplay(whileLoading: plan.forest)
                || arrivalOwnsRequestedForest || forestPlan == plan.forest {
                worker.task.cancel()
            }
            return
        }
        guard forestPlan != plan.forest, !arrivalOwnsRequestedForest else { return }
        let density = canopyDensity
        let task = Task.detached(priority: .userInitiated) {
            KareliaTreeBatch(plan: plan.forest, cover: cover, density: density, field: field)
        }
        forestWorker = (plan, task)
        Task { [weak self] in
            let batch = await task.value
            guard let self, let current = self.requestedScenery else { return }
            self.forestWorker = nil
            if !task.isCancelled, plan.revision == current.revision, self.forestPlan != current.forest,
               plan.forest.canDisplay(whileLoading: current.forest) {
                do { try self.applyTrees(plan: plan.forest, batch: batch) }
                catch { self.status = "Ошибка загрузки леса: \(error)"; return }
            }
            self.prepareScenery()
        }
    }

    private func updateTileDemand(for forest: KareliaForestPlan, extent: Float) {
        guard tilePlan != forest else { return }
        // During a climb the orbit representation covers the whole landscape.
        // Keep existing tile silhouettes until its replacement canopy is installed.
        guard forest.localLOD || forestPlan == forest else { return }
        let needed = forest.distantTiles(extent: extent)
        let eye = camera.position(relativeTo: nil) * 100
        let side = Float(KareliaForestTile.side)
        func distanceSquared(_ tile: KareliaForestTile) -> Float {
            let center = SIMD2(Float(tile.x) + 0.5, Float(tile.z) + 0.5) * side
            return simd_distance_squared(center, SIMD2(eye.x, eye.z))
        }
        orderedTiles = needed.sorted { a, b in
            let da = distanceSquared(a), db = distanceSquared(b)
            if da != db { return da < db }
            if a.level != b.level { return a.level == .middle }
            return a.z == b.z ? a.x < b.x : a.z < b.z
        }
        for tile in distantEntities.keys where !needed.contains(tile) {
            distantEntities.removeValue(forKey: tile)?.removeFromParent()
        }
        residentTiles.formIntersection(needed)
        wantedTiles = needed
        tilePlan = forest
    }

    private func prepareSecondaryScenery(for plan: KareliaSceneryPlan, cover: KareliaLandcover, field: KareliaHeightField) {
        if let worker = sceneryWorker {
            if worker.revision != plan.revision || !worker.work.isRelevant(to: plan, wanted: wantedTiles) {
                worker.task.cancel()
            }
            return
        }
        let work: KareliaSceneryWork
        let tilesMissing = plan.forest.localLOD && residentTiles.count < wantedTiles.count
        // Establish coverage immediately around the eye before filling the horizon.
        let needsNearbyTiles = tilesMissing && orderedTiles.prefix(8).contains { !residentTiles.contains($0) }
        if tilesMissing && (needsNearbyTiles || plan.detail == detailPlan) {
            let missing = orderedTiles.lazy.filter { !self.residentTiles.contains($0) }.prefix(4)
            work = .tiles(Array(missing))
        } else if plan.detail != detailPlan {
            work = .details(plan.detail)
        } else if !plan.moving, let window = plan.shadow, forestPlan == plan.forest, shadowStamp != nil,
                  window != shadowWindow || shadowForest != plan.forest {
            work = .shadow(window, plan.forest)
        } else { return }
        let density = canopyDensity, previousTrees = renderedTrees, stamp = shadowStamp, meters = atlasScale * 100
        let useGrid = gridForest
        let sites = horizonSites
        let canopy = canopyLOD
        let task = Task.detached(priority: .utility) { () throws -> KareliaSceneryBatch in
            switch work {
            case let .details(detail):
                return .details(KareliaDetailBatch(plan: detail, cover: cover, field: field))
            case let .tiles(tiles):
                if useGrid {
                    var records = [KareliaForestTile: [SIMD4<UInt8>]]()
                    for tile in tiles {
                        try Task.checkCancellation()
                        let trees = tile.trees(in: cover, density: density, horizonSites: sites)
                        records[tile] = try StandGrid.pixels(tile, trees: trees, field: field, canopy: canopy)
                    }
                    return .grid(records)
                }
                var data = [KareliaForestTile: [simd_float4x4]]()
                for tile in tiles {
                    try Task.checkCancellation()
                    data[tile] = KareliaTreeBatch.matrices(tile.trees(in: cover, density: density), field: field)
                }
                return .tiles(data)
            case let .shadow(window, _):
                guard let stamp else { throw CocoaError(.coderValueNotFound) }
                return .shadow(try stamp.mask(for: previousTrees, in: window, field: field, atlasMeters: meters))
            }
        }
        sceneryWorker = (plan.revision, work, task)
        Task { [weak self] in
            let result = await task.result
            guard let self, let current = self.requestedScenery else { return }
            if !task.isCancelled, plan.revision == current.revision, work.isRelevant(to: current, wanted: self.wantedTiles) {
                do {
                    switch try result.get() {
                    case let .grid(records):
                        try await self.applyGrid(records, revision: plan.revision)
                    case let .tiles(data):
                        try self.applyDistantTrees(new: data.filter { self.wantedTiles.contains($0.key) })
                    case let .details(details):
                        try self.applyDetails(plan: plan.detail, batch: details, field: field)
                    case let .shadow(image):
                        let texture = try await TextureResource(image: image, options: .init(semantic: .raw))
                        if let latest = self.requestedScenery, !task.isCancelled, latest.revision == plan.revision,
                           work.isRelevant(to: latest, wanted: self.wantedTiles) {
                            self.shadowTexture = texture
                            self.shadowWindow = plan.shadow
                            self.shadowForest = plan.forest
                            self.lastTerrainParameters = nil
                            self.updateTerrainMaterial()
                        }
                    }
                } catch {
                    self.sceneryWorker = nil
                    self.status = "Ошибка подготовки ландшафта: \(error)"
                    return
                }
            }
            self.sceneryWorker = nil
            self.prepareScenery()
        }
    }

    // Reuse the same slot geometry for every tile with this row count.
    // Spread the vertices across the whole tile so CPU culling includes displaced crowns.
    private func gridMesh(rows requiredRows: Int) throws -> MeshResource {
        // Bound the cache to 22 sizes even when every tile has a different density.
        let rows = (requiredRows + 7) / 8 * 8
        if let mesh = gridMeshes[rows] { return mesh }
        var positions = [SIMD3<Float>]()
        var uv = [SIMD2<Float>]()
        var indices = [UInt32]()
        let span = Float(KareliaForestTile.side) / 100 + 2
        for row in 0..<rows {
            for column in 0..<StandGrid.columns {
                let start = UInt32(positions.count)
                let x = Float(column) * span / Float(StandGrid.columns - 1) - 1
                let z = Float(row) * span / Float(max(1, rows - 1)) - 1
                for corner: SIMD2<Float> in [[0,0], [1,0], [1,1], [0,1]] {
                    positions.append([x + corner.x * 0.01, corner.y * 15 - 5, z])
                    uv.append([Float(column) + corner.x * 0.25, Float(row) + corner.y * 0.25])
                }
                indices += [start, start+1, start+2, start, start+2, start+3]
            }
        }
        var descriptor = MeshDescriptor(name: "Forest grid")
        descriptor.positions = .init(positions)
        descriptor.textureCoordinates = .init(uv)
        descriptor.primitives = .triangles(indices)
        let mesh = try MeshResource.generate(from: [descriptor])
        gridMeshes[rows] = mesh
        return mesh
    }

    private func applyGrid(_ records: [KareliaForestTile: [SIMD4<UInt8>]], revision: Int) async throws {
        for (tile, pixels) in records where wantedTiles.contains(tile) {
            guard revision == sceneryRevision else { return }
            let width = StandGrid.columns * 2
            let rows = pixels.count / width
            var replacement: ModelEntity?
            if rows > 0 {
                let texture = try await AtlasTexture.texture(pixels, width: width, height: rows,
                                                             format: StandPosition.gpuFormat)
                guard revision == sceneryRevision else { return }
                guard wantedTiles.contains(tile), var model = distantModel(for: tile),
                      var material = model.materials.first as? CustomMaterial else { continue }
                material.custom.texture = .init(texture)
                model.materials = [material]
                model.mesh = try gridMesh(rows: rows)
                let entity = ModelEntity()
                entity.model = model
                if tile.level == .horizon, var core = coreMaterial {
                    core.custom.texture = .init(texture)
                    entity.addChild(ModelEntity(mesh: model.mesh, materials: [core]))
                }
                entity.position = SIMD3(Float(tile.x), 0, Float(tile.z)) * (Float(KareliaForestTile.side) / 100)
                replacement = entity
            }
            distantEntities.removeValue(forKey: tile)?.removeFromParent()
            if let replacement {
                distantRoot.addChild(replacement)
                distantEntities[tile] = replacement
            }
            residentTiles.insert(tile)
        }
    }

    private func applyDistantTrees(new: [KareliaForestTile: [simd_float4x4]]) throws {
        var replacements = [KareliaForestTile: ModelEntity]()
        for (tile, matrices) in new where !matrices.isEmpty {
            guard let model = distantModel(for: tile) else { continue }
            let instances = try LowLevelInstanceData(instanceCount: matrices.count)
            instances.withMutableTransforms { _ = $0.update(from: matrices) }
            let side = Float(KareliaForestTile.side) / 100
            let x = Float(tile.x) * side, z = Float(tile.z) * side
            let heights = matrices.map { $0.columns.3.y }
            let bounds = BoundingBox(min: [x - 1, (heights.min() ?? 0) - 1, z - 1],
                                     max: [x + side + 1, (heights.max() ?? 0) + 1, z + side + 1])
            let entity = ModelEntity()
            entity.model = model
            entity.components.set(try MeshInstancesComponent(mesh: model.mesh, instances: instances, bounds: bounds))
            replacements[tile] = entity
        }
        for tile in new.keys {
            distantEntities.removeValue(forKey: tile)?.removeFromParent()
        }
        for (tile, entity) in replacements {
            distantRoot.addChild(entity)
            distantEntities[tile] = entity
        }
        residentTiles.formUnion(new.keys)
    }

    private func overlaps(_ tile: KareliaForestTile, page: KareliaForestPlan?) -> Bool {
        guard let page else { return false }
        let side = Float(KareliaForestTile.side)
        let x = Float(tile.x) * side, z = Float(tile.z) * side
        return x < Float(page.maxX + 1) * page.spacingMeters && x + side > Float(page.minX) * page.spacingMeters
            && z < Float(page.maxZ + 1) * page.spacingMeters && z + side > Float(page.minZ) * page.spacingMeters
    }

    private func distantModel(for tile: KareliaForestTile) -> ModelComponent? {
        guard var model = distantModels[tile.level] else { return nil }
        if overlaps(tile, page: displayedLocalPage), let center = displayedLocalPage?.localCenter,
           var material = model.materials.first as? CustomMaterial {
            material.custom.value = [atlasScale, tile.level.reach / 100, center.x / 100, center.y / 100]
            model.materials = [material]
        }
        return model
    }

    private func didDisplayForest(_ plan: KareliaForestPlan) {
        forestPlan = plan
        let previous = displayedLocalPage
        displayedLocalPage = plan.localLOD ? plan : nil
        guard previous != displayedLocalPage else { return }
        for (tile, entity) in distantEntities where overlaps(tile, page: previous) || overlaps(tile, page: displayedLocalPage) {
            if gridForest, var model = entity.model, var material = model.materials.first as? CustomMaterial,
               let updated = distantModel(for: tile)?.materials.first as? CustomMaterial {
                material.custom.value = updated.custom.value
                model.materials = [material]
                entity.model = model
            } else {
                entity.model = distantModel(for: tile)
            }
        }
    }

    private func applyTrees(plan: KareliaForestPlan, batch: KareliaTreeBatch) throws {
        guard let trees, let model = trees.model else { return }
        guard !batch.trees.isEmpty else {
            firBuckets.removeAll()
            closeFirCell = nil
            closeTrees.forEach { $0.isEnabled = false }
            renderedTrees = []
            trees.isEnabled = false
            didDisplayForest(plan)
            return
        }
        let data = try LowLevelInstanceData(instanceCount: batch.transforms.count)
        data.withMutableTransforms { transforms in
            _ = transforms.update(from: batch.transforms)
        }
        let margin: Float = 1
        let step = plan.spacingMeters / 100
        let box = BoundingBox(min: [Float(plan.minX) * step - margin, -5, Float(plan.minZ) * step - margin],
                              max: [Float(plan.maxX + 1) * step + margin, 10, Float(plan.maxZ + 1) * step + margin])
        trees.components.set(try MeshInstancesComponent(mesh: model.mesh, instances: data, bounds: box))
        firBuckets = batch.firBuckets
        closeFirCell = nil
        renderedTrees = batch.trees
        trees.isEnabled = true
        didDisplayForest(plan)
        updateFirLOD(eye: camera.position(relativeTo: nil))
    }

    private func shoreEntities(rocks: [KareliaDetailPlan.ShoreRock], field: KareliaHeightField) throws -> [ModelEntity] {
        var entities = [ModelEntity]()
        for (prototype, batch) in Dictionary(grouping: rocks, by: \.prototype) {
            guard let model = shoreModels[prototype] else { continue }
            let instances = try LowLevelInstanceData(instanceCount: batch.count)
            var bounds = BoundingBox.empty
            instances.withMutableTransforms { transforms in
                for (i, rock) in batch.enumerated() {
                    let p = rock.position, size = rock.size / 100
                    let base = SIMD3(p.x, field.elevation(east: p.x, south: p.y), p.y) / 100
                    let y = base.y - size.y * rock.burial
                    let c = cos(rock.yaw), s = sin(rock.yaw)
                    // Tilt long shelves with the same DEM triangles that support the bank.
                    func rise(_ dx: Float, _ dz: Float) -> Float {
                        (field.elevation(east: p.x + dx, south: p.y + dz)
                            - field.elevation(east: p.x - dx, south: p.y - dz)) / 100
                    }
                    let riseX = rise(c * rock.size.x / 2, -s * rock.size.x / 2)
                    let riseZ = rise(s * rock.size.z / 2, c * rock.size.z / 2)
                    transforms[i] = simd_float4x4(columns: (
                        [c * size.x, riseX, -s * size.x, 0], [0, size.y, 0, 0],
                        [s * size.z, riseZ, c * size.z, 0], [base.x, y, base.z, 1]))
                    let x = 0.5 * (abs(c) * size.x + abs(s) * size.z)
                    let z = 0.5 * (abs(s) * size.x + abs(c) * size.z)
                    let dy = 0.5 * (abs(riseX) + abs(riseZ))
                    bounds.formUnion(BoundingBox(min: [base.x - x, y - dy, base.z - z],
                                                 max: [base.x + x, y + size.y + dy, base.z + z]))
                }
            }
            let entity = ModelEntity()
            entity.model = model
            entity.components.set(try MeshInstancesComponent(mesh: model.mesh, instances: instances, bounds: bounds))
            entity.isEnabled = layerIndex < 2
            entities.append(entity)
        }
        return entities
    }

    private func applyDetails(plan: KareliaDetailPlan, batch: KareliaDetailBatch, field: KareliaHeightField) throws {
        var created = try shoreEntities(rocks: batch.rocks, field: field)
        for ground in batch.ground {
            let kind = ground.kind
            var mesh = MeshDescriptor(name: "illustrative-ground-\(kind)")
            mesh.positions = .init(ground.positions); mesh.textureCoordinates = .init(ground.texcoords); mesh.primitives = .triangles(ground.indices)
            let rgb: (CGFloat, CGFloat, CGFloat) = switch kind {
                case .grass: (0.30, 0.39, 0.16)
                case .shrub: (0.18, 0.28, 0.11)
                case .stone: (0.46, 0.45, 0.39)
                case .stump: (0.36, 0.24, 0.14)
            }
            #if os(macOS)
            let color = PlatformColor(calibratedRed: rgb.0, green: rgb.1, blue: rgb.2, alpha: 1)
            #else
            let color = PlatformColor(red: rgb.0, green: rgb.1, blue: rgb.2, alpha: 1)
            #endif
            var fallback = UnlitMaterial(color: color)
            fallback.faceCulling = .none
            let material: any RealityKit.Material = switch kind {
                case .grass: (plantMaterial as (any RealityKit.Material)?) ?? fallback
                case .shrub: (shrubMaterial as (any RealityKit.Material)?) ?? fallback
                case .stone: stoneMaterial ?? fallback
                case .stump: fallback
            }
            let entity = ModelEntity(mesh: try MeshResource.generate(from: [mesh]), materials: [material])
            entity.isEnabled = layerIndex < 2
            created.append(entity)
        }
        for entity in detailEntities { entity.removeFromParent() }
        detailEntities = created
        for entity in created { anchor.addChild(entity) }
        detailPlan = plan
    }
}

private struct LandcoverLegend: View {
    let percentages: [Double]
    let changesOnly: Bool
    private let colors: [Color] = [.gray, Color(red: 48/255, green: 119/255, blue: 170/255),
        Color(red: 43/255, green: 110/255, blue: 59/255),
        Color(red: 135/255, green: 105/255, blue: 153/255),
        Color(red: 184/255, green: 165/255, blue: 105/255),
        Color(red: 244/255, green: 93/255, blue: 30/255),
        Color(red: 240/255, green: 194/255, blue: 39/255)]
    private let labels = ["Нет данных", "Вода", "Лес", "Заболочено", "Прочее", "Изменения 2025–26", "Отличие от 2021"]

    var body: some View {
        if percentages.count == 7 {
            VStack(alignment: .leading, spacing: 4) {
                Text("Доля всего участка · данные и оценки")
                    .font(.caption2).foregroundStyle(.secondary)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 155), alignment: .leading)], alignment: .leading, spacing: 4) {
                    ForEach(changesOnly ? [5, 6, 0] : Array(0..<7), id: \.self) { index in
                        HStack(spacing: 5) {
                            Circle().fill(colors[index]).frame(width: 8, height: 8)
                            Text(labels[index])
                            Text(String(format: "%.2f%%", percentages[index])).monospacedDigit()
                        }.font(.caption)
                    }
                }
            }.padding(.horizontal, 12)
        }
    }
}

private struct KareliaContentView: View {
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var controller = KareliaController()
    #if os(iOS)
    @State private var showsControls = false
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    #endif

    private var viewport: some View {
        #if os(iOS)
        KareliaRealityView(view: controller.view, keyboard: controller.keyboard, look: controller.look,
                          travel: controller.travel, move: controller.moveByTouch,
                          beginApproach: controller.beginApproach, endApproach: controller.endApproach)
        #else
        KareliaRealityView(view: controller.view, keyboard: controller.keyboard, look: controller.look,
                          travel: controller.travel)
        #endif
    }

    var body: some View {
        VStack(spacing: 8) {
            viewport
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .overlay(alignment: .topLeading) {
                    if let places = controller.settlements?.places {
                        Menu("Поселения") {
                            ForEach(places) { place in
                                Button(place.name) { controller.goToPlace(place) }
                            }
                        }.fixedSize().padding(8)
                    }
                }
                .overlay(alignment: .bottomTrailing) {
                    if controller.layerIndex < 2 {
                        Link("© OpenStreetMap", destination: URL(string: "https://www.openstreetmap.org/copyright")!)
                            .font(.caption2).padding(3).background(.thinMaterial).padding(4)
                    }
                }
            #if os(macOS)
            Text("WASD или стрелки — полёт · тяните мышью для обзора · двойной клик — к точке · Q/E — вниз/вверх · Shift — быстрее")
                .font(.caption).foregroundStyle(.secondary)
            mapControls
            #else
            HStack(spacing: 12) {
                if controller.heightField == nil {
                    Text(controller.status).font(.caption)
                } else {
                    Text("Коснитесь точки для перелёта.\nУдерживайте, чтобы лететь к ней.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                Button { showsControls.toggle() } label: {
                    Label("Карта", systemImage: showsControls ? "chevron.down" : "slider.horizontal.3")
                }.buttonStyle(.bordered)
            }.padding(.horizontal, 12)
            if showsControls {
                ScrollView { VStack(spacing: 8) { mapControls }.padding(.horizontal, 8) }
                    .frame(maxHeight: verticalSizeClass == .compact ? 125 : 210)
                    .controlSize(.small)
            }
            #endif
        }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { controller.keyboard.stop() }
        }
        .onChange(of: controller.showAttribution) { _, shown in
            if shown { controller.keyboard.stop() }
        }
        .sheet(isPresented: $controller.showAttribution) {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Источники и ограничения").font(.title2.bold())
                    Text("Спутниковые снимки Sentinel-2: 2025 и 2026; WorldCover: 2021; Copernicus DEM. Деревья созданы процедурно, а изменения леса являются предварительной оценкой.")
                    Text("Трава, кусты, камни и пни добавлены процедурно для визуализации. Пни не являются обнаруженными объектами или подтверждением вырубки. Региональная сетка высот имеет шаг 200 м.")
                    Text("Плотность растительности приблизительно основана на Meta/WRI CHMv2 (снимки разных лет, в основном 2010-е), CC BY 4.0, исходные снимки © Vantor: https://registry.opendata.aws/dataforgood-fb-forestsv2/. Это модель высоты крон, а не перепись деревьев; свежие изменения леса в исходных данных могут отсутствовать.")
                    Text("У берега доступна сетка 2 м из ArcticDEM v4.1, Porter et al. (2023), Polar Geospatial Center, CC BY 4.0. Высоты приведены к EGM2008. Под лесом применён фильтр крон.")
                    Link("Источник ArcticDEM", destination: URL(string: "https://doi.org/10.7910/DVN/3VDC4W")!)
                    Text("Летняя линия воды на участке 2 × 2 км оценена по зелёному и ближнему инфракрасному каналам Sentinel-2 за 28 августа 2026 года. По кромке добавлена визуальная неровность до 1,25 м.")
                    Text("Береговые скалы и валуны расставлены процедурно вдоль границы воды. Сканы Poly Haven (CC0): Coast Land Rocks 02, Boulder 01 и Namaqualand Boulder 05. Авторы — Rob Tuytel, Rico Cilliers, Jenelle van Heerden и Dario Barresi.")
                    Text("Дороги и поселения — © OpenStreetMap contributors, ODbL 1.0. Асфальт показан серым, грунт и гравий — охрой, неизвестное покрытие — серо-бежевым. Ширина дорог и объёмы домов условны.")
                    Link("Данные OpenStreetMap и лицензия", destination: URL(string: "https://www.openstreetmap.org/copyright")!)
                    Text("Модель пихты: Fir Tree 01, Rico Cilliers / Poly Haven, CC0. Размер и расположение деревьев сгенерированы для визуализации.")
                    ForEach(controller.manifest?.attribution ?? [], id: \.self) { Text($0).font(.caption) }
                    Button("Закрыть") { controller.showAttribution = false }
                }.padding()
            }.frame(minWidth: 300, minHeight: 300)
        }
    }

    @ViewBuilder private var mapControls: some View {
        Text(controller.status).font(.caption)
        Text(controller.elevationLabel).font(.caption).foregroundStyle(.secondary)
        Text(controller.layerIndex == 0
            ? controller.recentLabel
            : controller.layerIndex == 3
            ? "Синий — вода, зелёный — лес, фиолетовый — заболоченные земли (WorldCover 2021)."
            : controller.layerIndex == 2
            ? "Оранжевый — возможное изменение 2025–2026; жёлтый — отличие от 2021. Требуется проверка."
            : "Спутниковый снимок: 28–29 августа 2026.")
            .font(.caption).foregroundStyle(.secondary)
        if controller.layerIndex == 2 || controller.layerIndex == 3 {
            LandcoverLegend(percentages: controller.areaPercentages, changesOnly: controller.layerIndex == 2)
        }
        if !controller.selectedCandidate.isEmpty {
            Text(controller.selectedCandidate).font(.caption).textSelection(.enabled)
        }
        HStack {
            Button("Обзор") { controller.overview() }
            Button("К деревьям") { controller.nearTrees() }
            Button("−") { controller.zoom(2) }
            Button("+") { controller.zoom(0.5) }
            Button("↻") { controller.rotate() }
            Toggle("Тени", isOn: Binding(get: { controller.shadowsEnabled }, set: { _ in controller.toggleShadows() }))
                .toggleStyle(.button).disabled(controller.layerIndex >= 2)
        }.buttonStyle(.bordered)
        HStack {
            Button("К берегу") { controller.goToShore() }
            Toggle("Рельеф 2 м", isOn: Binding(get: { controller.fineReliefEnabled }, set: controller.setFineRelief))
                .toggleStyle(.button)
            Button("←") { controller.fly([-1, 0, 0]) }
            Button("↑") { controller.fly([0, 0, 1]) }
            Button("↓") { controller.fly([0, 0, -1]) }
            Button("→") { controller.fly([1, 0, 0]) }
        }.buttonStyle(.bordered)
        Picker("Слой", selection: Binding(get: { controller.layerIndex }, set: { controller.setLayer($0) })) {
            Text("Ноябрь").tag(0)
            Text("Лето").tag(1)
            Text("Изменения").tag(2)
            Text("Покров").tag(3)
        }.pickerStyle(.segmented)
        HStack {
            Button("Следующий участок") { controller.nextCandidate() }
                .disabled(controller.candidates.isEmpty)
            if controller.layerIndex == 1 {
                Toggle("Берег 10 м", isOn: Binding(get: { controller.detailedShoreEnabled },
                                                   set: controller.setDetailedShore)).toggleStyle(.button)
            }
            Toggle("Дальний лес", isOn: $controller.showDistantForest).toggleStyle(.button)
            Button("Источники") { controller.showAttribution = true }
        }.padding(.bottom, 4)
    }
}
