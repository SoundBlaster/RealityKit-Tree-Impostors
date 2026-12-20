import AppKit
import Combine
import Darwin
import RealityKit
import simd

// Standalone research fixture. The nearest-view CPU path is retained as a
// comparison; the GPU path selects and blends views per instance.
struct Atlas: Decodable {
    struct Frame: Decodable {
        let row: Int, col: Int
        let direction: [Float], stripBoundsPixelsBottomUp: [[Int]?], rootUV: [Float]
    }
    let grid: Int, tileSize: Int, sourceTriangles: Int, orthoScale: Float, frames: [Frame]
}
struct Kit: Decodable {
    struct Sub: Decodable { let material, vertexStart, vertexCount, indexStart, indexCount: Int }
    struct Mat: Decodable { let texture: String? }
    let vertexCount: Int, materials: [Mat], parts: [String: [Sub]]
}

@main
final class ImpostorLab: NSObject, NSApplicationDelegate {
    var window: NSWindow!
    var view: ARView!
    let root = AnchorEntity(world: .zero)
    let camera = PerspectiveCamera()
    var card: ModelEntity?
    var atlas: Atlas!
    var cardMaterial: UnlitMaterial!
    var gpuMaterial: CustomMaterial?
    var gpuCard: ModelEntity?
    var gpuMode = false
    var gpuInstances = false
    var snapshotReferenceOnly = false
    var snapshotAngleStart: Float = 0.8
    var snapshotAngleStep: Float = .pi / 8
    var forest: ModelEntity?
    var forestFloor: ModelEntity?
    var forestMode: String?
    var landscape: LandscapeGeometry?
    var landscapeParts = [ModelEntity]()
    var landscapeSecondaryParts = [ModelEntity]()
    var landscapeBatches = [(data: LowLevelInstanceData, bounds: BoundingBox, variant: Int)]()
    var secondaryDirectory: URL?
    var secondaryAtlas: Atlas?
    var secondaryMaterial: CustomMaterial?
    var landscapeSingleBillboard = CommandLine.arguments.contains("--single-billboard")
    var geometryControl: NSSegmentedControl!
    var flightButton: NSButton!
    var flightSubscription: (any Cancellable)?
    var flightStartedAt: TimeInterval?
    var flightSnapshotTime: TimeInterval?
    var flightFrameCount = 0
    var landscapeDistance: Float = 180
    var forestCount = 0
    var forestExtent: Float = 47.5
    var comparisonFloor: ModelEntity?
    var benchmarkEntities = [ModelEntity]()
    var originalTree: Entity?
    var status: NSTextField!
    var angle: Float = 0.8
    var orbitTimer: Timer?
    var benchmarkTimer: Timer?
    var benchmarkWatchdog: Timer?
    var updateSubscription: (any Cancellable)?
    var warmupStart: TimeInterval?
    var benchmarkSamples = [Double]()
    var flightBenchmarkStarted = false
    var flightBenchmarkBins = [[Double]]()
    var benchmarkThermalStart = 0
    var benchmarkMode: String?
    var benchmarkCount = 0
    var benchmarkActive = false
    var benchmarkWarmup: TimeInterval = 5
    var benchmarkDuration: TimeInterval = 10
    var benchmarkLayout = "expanded"
    var benchmarkBatchSize = 16_384
    var fixtureDirectory: URL?
    var fixtureReference: URL?

    static func main() {
        let app = NSApplication.shared
        let delegate = ImpostorLab()
        app.delegate = delegate
        app.setActivationPolicy(.regular)
        // NSApplication does not own its delegate; retain the harness and its
        // timers/subscriptions until the event loop actually terminates.
        withExtendedLifetime(delegate) { app.run() }
    }
    func applicationDidFinishLaunching(_ notification: Notification) {
        Task { @MainActor in
            do { try await setup() } catch {
                NSLog("Impostor lab failed: %@", String(describing: error))
                if CommandLine.arguments.contains("--forest-snapshots") || CommandLine.arguments.contains("--benchmark-landscape") || CommandLine.arguments.contains("--benchmark-flight") { exit(1) }
                NSApplication.shared.terminate(nil)
            }
        }
    }
    func resource(_ name: String, _ ext: String) throws -> URL {
        if let fixtureDirectory, ["manifest", "atlas", "opacity", "metadata", "depth_atlas"].contains(name) {
            let url = fixtureDirectory.appendingPathComponent("\(name).\(ext)")
            guard FileManager.default.fileExists(atPath: url.path) else {
                throw NSError(domain: "ImpostorLab missing fixture \(url.path)", code: 1)
            }
            return url
        }
        guard let url = Bundle.main.url(forResource: name, withExtension: ext) else {
            throw NSError(domain: "ImpostorLab missing \(name).\(ext)", code: 1)
        }
        return url
    }
    func material(colorURL: URL, maskURL: URL) throws -> PhysicallyBasedMaterial {
        var mat = PhysicallyBasedMaterial()
        let color = try TextureResource.load(contentsOf: colorURL, options: .init(semantic: .color))
        let mask = try TextureResource.load(contentsOf: maskURL, options: .init(semantic: .raw))
        mat.baseColor = .init(tint: .white, texture: .init(color))
        mat.blending = .transparent(opacity: .init(scale: 1, texture: .init(mask)))
        mat.opacityThreshold = 0.35
        mat.faceCulling = .none
        mat.roughness = .init(floatLiteral: 1)
        return mat
    }
    func impostorMaterial(colorURL: URL, maskURL: URL) throws -> UnlitMaterial {
        var mat = UnlitMaterial()
        let color = try TextureResource.load(contentsOf: colorURL, options: .init(semantic: .color))
        let mask = try TextureResource.load(contentsOf: maskURL, options: .init(semantic: .raw))
        mat.color = .init(tint: .white, texture: .init(color))
        mat.blending = .transparent(opacity: .init(scale: 1, texture: .init(mask)))
        mat.opacityThreshold = 0.35
        if #available(macOS 15.0, *) { mat.faceCulling = .none }
        return mat
    }
    @MainActor
    func setup() async throws {
        let args = CommandLine.arguments
        func option(_ name: String) -> String? {
            guard let i = args.firstIndex(of: name), i + 1 < args.count else { return nil }
            return args[i + 1]
        }
        if let path = option("--fixture-dir") {
            guard let reference = option("--fixture-reference") else {
                throw NSError(domain: "Fixture requires --fixture-reference", code: 1)
            }
            fixtureDirectory = URL(fileURLWithPath: path, isDirectory: true)
            fixtureReference = URL(fileURLWithPath: reference)
        }
        if let path = option("--secondary-fixture-dir") {
            let directory = URL(fileURLWithPath: path, isDirectory: true)
            secondaryAtlas = try JSONDecoder().decode(Atlas.self, from: Data(contentsOf: directory.appendingPathComponent("manifest.json")))
            for name in ["atlas.png", "metadata.png"] {
                guard FileManager.default.fileExists(atPath: directory.appendingPathComponent(name).path) else {
                    throw NSError(domain: "Secondary fixture missing \(name)", code: 1)
                }
            }
            secondaryDirectory = directory
        }
        benchmarkMode = option("--benchmark")
        if let benchmarkMode {
            guard ["source", "impostor", "gpu"].contains(benchmarkMode),
                  let count = option("--count").flatMap(Int.init), (1...1_000_000).contains(count) else {
                throw NSError(domain: "ImpostorLab invalid benchmark options", code: 1)
            }
            benchmarkCount = count
            benchmarkActive = true
            if let text = option("--warmup"), let seconds = Double(text), (5...60).contains(seconds) {
                benchmarkWarmup = seconds
            }
            if let text = option("--duration"), let seconds = Double(text), (5...60).contains(seconds) {
                benchmarkDuration = seconds
            }
            if let layout = option("--layout") {
                guard ["expanded", "fixed-area"].contains(layout) else {
                    throw NSError(domain: "ImpostorLab invalid benchmark layout", code: 1)
                }
                benchmarkLayout = layout
            }
            if let text = option("--batch-size") {
                guard let size = Int(text), (1...65_536).contains(size) else {
                    throw NSError(domain: "ImpostorLab invalid batch size", code: 1)
                }
                benchmarkBatchSize = size
            }
        }
        if args.contains("--benchmark-landscape") || args.contains("--benchmark-flight") {
            guard benchmarkMode == nil, !args.contains("--forest-snapshots"),
                  !(args.contains("--benchmark-landscape") && args.contains("--benchmark-flight")),
                  !args.contains("--flythrough") else {
                throw NSError(domain: "Landscape benchmark conflicts with other benchmark or snapshot mode", code: 1)
            }
            if let text = option("--warmup"), let seconds = Double(text), (5...60).contains(seconds) {
                benchmarkWarmup = seconds
            }
            if let text = option("--duration"), let seconds = Double(text), (5...120).contains(seconds) {
                benchmarkDuration = seconds
            }
        }
        atlas = try JSONDecoder().decode(Atlas.self, from: Data(contentsOf: resource("manifest", "json")))
        cardMaterial = try impostorMaterial(colorURL: resource("atlas", "png"), maskURL: resource("opacity", "png"))
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1100, height: 720),
                          styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        window.title = "RealityKit · tree impostor research"
        view = ARView(frame: NSRect(x: 0, y: 130, width: 1100, height: 590))
        view.autoresizingMask = [.width, .height]
        if args.contains("--statistics") { view.debugOptions.insert(.showStatistics) }
        view.environment.background = .color(NSColor(calibratedRed: 0.58, green: 0.72, blue: 0.78, alpha: 1))
        window.contentView?.addSubview(view)
        status = NSTextField(labelWithString: "")
        status.frame = NSRect(x: 15, y: 10, width: 1000, height: 22)
        status.autoresizingMask = [.width]
        window.contentView?.addSubview(status)
        let button = NSButton(title: "Rotate view", target: self, action: #selector(rotate))
        button.frame = NSRect(x: 935, y: 43, width: 145, height: 32)
        button.autoresizingMask = [.minXMargin]
        window.contentView?.addSubview(button)
        let orbitButton = NSButton(title: "Slow orbit", target: self, action: #selector(toggleOrbit))
        orbitButton.frame = NSRect(x: 780, y: 43, width: 145, height: 32)
        orbitButton.autoresizingMask = [.minXMargin]
        window.contentView?.addSubview(orbitButton)
        let viewLabel = args.contains("--focused-view") ? "GPU focused" :
            (args.contains("--nearest-view") ? "GPU nearest" : "GPU blend")
        let gpuButton = NSButton(title: viewLabel,
                                 target: self, action: #selector(toggleGPU))
        gpuButton.frame = NSRect(x: 625, y: 43, width: 145, height: 32)
        gpuButton.autoresizingMask = [.minXMargin]
        window.contentView?.addSubview(gpuButton)
        let groupButton = NSButton(title: "GPU instances", target: self, action: #selector(toggleGPUInstances))
        groupButton.frame = NSRect(x: 470, y: 43, width: 145, height: 32)
        groupButton.autoresizingMask = [.minXMargin]
        window.contentView?.addSubview(groupButton)
        for (index, title, action) in [(0, "Compare", #selector(showComparison)),
                                       (1, "Source forest", #selector(showSourceForest)),
                                       (2, "GPU forest", #selector(showGPUForest))] {
            let control = NSButton(title: title, target: self, action: action)
            control.frame = NSRect(x: CGFloat(5 + index * 155), y: 43, width: 145, height: 32)
            window.contentView?.addSubview(control)
        }
        for (index, title, action) in [(0, "Landscape", #selector(showLandscape)),
                                       (1, "Closer", #selector(landscapeCloser)),
                                       (2, "Farther", #selector(landscapeFarther)),
                                       (3, "Overview", #selector(landscapeOverview)),
                                       (4, "Ground view", #selector(landscapeGround))] {
            let control = NSButton(title: title, target: self, action: action)
            control.frame = NSRect(x: CGFloat(5 + index * 130), y: 83, width: 125, height: 32)
            window.contentView?.addSubview(control)
        }
        flightButton = NSButton(title: "Loop flight", target: self, action: #selector(toggleFlight))
        flightButton.frame = NSRect(x: 655, y: 83, width: 120, height: 32)
        window.contentView?.addSubview(flightButton)
        geometryControl = NSSegmentedControl(labels: ["1 billboard", "8 strips"], trackingMode: .selectOne,
                                             target: self, action: #selector(changeLandscapeGeometry))
        geometryControl.selectedSegment = landscapeSingleBillboard ? 0 : 1
        geometryControl.frame = NSRect(x: 780, y: 83, width: 300, height: 32)
        geometryControl.autoresizingMask = [.minXMargin]
        window.contentView?.addSubview(geometryControl)
        view.scene.addAnchor(root)
        root.addChild(camera)
        camera.camera.fieldOfViewInDegrees = 42
        let light = DirectionalLight()
        light.light.intensity = 3000
        light.look(at: .zero, from: [3, 8, 5], relativeTo: nil)
        root.addChild(light)
        let floor = ModelEntity(mesh: .generateBox(size: [12, 0.04, 8]), materials: [SimpleMaterial(color: .systemGreen, isMetallic: false)])
        floor.position.y = -0.03
        root.addChild(floor)
        comparisonFloor = floor
        let source = try await sourceTree()
        originalTree = source
        source.position = [-2.2, 0, 0]
        root.addChild(source)
        try updateView()
        if benchmarkMode != nil { try setupBenchmark(source: source, floor: floor) }
        else if args.contains("--landscape") || args.contains("--benchmark-landscape") || args.contains("--benchmark-flight") {
            showLandscape()
            guard forestMode == "landscape" else { throw NSError(domain: "Landscape scene unavailable", code: 1) }
            if let preset = option("--landscape-preset") {
                guard ["ground", "overview"].contains(preset) else { throw NSError(domain: "Unknown landscape preset", code: 1) }
                landscapeDistance = preset == "ground" ? 24 : 500
                try updateView()
            }
        }
        if let output = option("--benchmark-snapshot") {
            guard benchmarkMode != nil else { throw NSError(domain: "Benchmark snapshot requires a benchmark", code: 1) }
            DispatchQueue.main.asyncAfter(deadline: .now() + benchmarkWarmup + 1) { [weak self] in
                self?.view.snapshot(saveToHDR: false) { image in
                    guard let image, let tiff = image.tiffRepresentation,
                          let bitmap = NSBitmapImageRep(data: tiff),
                          let png = bitmap.representation(using: .png, properties: [:]) else {
                        NSLog("Benchmark snapshot returned no image")
                        return
                    }
                    do {
                        try png.write(to: URL(fileURLWithPath: output))
                        print("BENCHMARK_SNAPSHOT_WRITTEN \(output)")
                        fflush(stdout)
                    } catch { NSLog("Benchmark snapshot failed: %@", String(describing: error)) }
                }
            }
        }
        window.center()
        window.makeKeyAndOrderFront(nil)
        NSApplication.shared.activate(ignoringOtherApps: true)
        if let raw = option("--flight-snapshot-time") {
            guard args.contains("--forest-snapshots"), forestMode == "landscape",
                  let time = TimeInterval(raw), time.isFinite, time >= 0 else {
                throw NSError(domain: "Flight snapshot requires a nonnegative time and landscape scene", code: 1)
            }
            flightSnapshotTime = time
            try updateView()
        } else if args.contains("--flythrough") {
            guard forestMode == "landscape", benchmarkMode == nil, !args.contains("--forest-snapshots") else {
                throw NSError(domain: "Flythrough requires an interactive landscape", code: 1)
            }
            startFlight()
        }
        if args.contains("--snapshot-switch-geometry") {
            guard forestMode == "landscape", args.contains("--forest-snapshots") else {
                throw NSError(domain: "Geometry switch snapshot requires the landscape scene", code: 1)
            }
            let expectedSingle = !landscapeSingleBillboard
            geometryControl.selectedSegment = expectedSingle ? 0 : 1
            changeLandscapeGeometry()
            guard landscapeSingleBillboard == expectedSingle else {
                throw NSError(domain: "Landscape geometry switch failed", code: 1)
            }
        }
        if args.contains("--benchmark-landscape") { startLandscapeBenchmark(preset: option("--landscape-preset") ?? "default") }
        if args.contains("--benchmark-flight") { startFlightBenchmark() }
        if let output = option("--forest-snapshots") {
            let mode = option("--snapshot-mode") ?? "gpu"
            guard ["source", "gpu", "occlusion", "detail", "reference", "empty", "landscape"].contains(mode), benchmarkMode == nil else {
                throw NSError(domain: "Unsupported snapshot mode or active benchmark", code: 1)
            }
            let steps: [Int]
            if args.contains("--snapshot-dense") {
                steps = Array(0..<16)
            } else if let rawStep = option("--snapshot-step") {
                guard let step = Int(rawStep), (0..<16).contains(step) else {
                    throw NSError(domain: "Forest snapshot step must be between 0 and 15", code: 1)
                }
                steps = [step]
            } else {
                steps = [0, 6, 7, 10, 14]
            }
            if let raw = option("--snapshot-angle-start") {
                guard let value = Float(raw), value.isFinite else {
                    throw NSError(domain: "Invalid snapshot start angle", code: 1)
                }
                snapshotAngleStart = value
            }
            if let raw = option("--snapshot-angle-step") {
                guard let value = Float(raw), value.isFinite, value > 0 else {
                    throw NSError(domain: "Invalid snapshot angle step", code: 1)
                }
                snapshotAngleStep = value
            }
            try FileManager.default.createDirectory(atPath: output, withIntermediateDirectories: true)
            if mode == "detail" {
                gpuMode = true
                if args.contains("--snapshot-isolate-gpu") { originalTree?.isEnabled = false }
                try updateView()
                guard gpuCard != nil else { throw NSError(domain: "Detail scene unavailable", code: 1) }
            } else if mode == "reference" || mode == "empty" {
                originalTree?.position = [2.2, 0, 0]
                originalTree?.isEnabled = mode == "reference"
                snapshotReferenceOnly = true
            } else {
                if mode == "occlusion" { try showOcclusionProbe() }
                else if mode == "landscape" { if forestMode != "landscape" { showLandscape() } }
                else { showForest(mode: mode) }
                guard forest != nil, forestMode == mode else {
                    throw NSError(domain: "Forest snapshot scene unavailable", code: 1)
                }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 45) {
                NSLog("Forest snapshot timed out")
                exit(1)
            }
            captureForestSnapshots(directory: URL(fileURLWithPath: output, isDirectory: true), mode: mode, steps: steps, index: 0)
        }
    }

    // Fixed camera poses make before/after renderer comparisons repeatable.
    // Capture the RealityKit view itself rather than the desktop or app chrome.
    func captureForestSnapshots(directory: URL, mode: String, steps: [Int], index: Int) {
        guard index < steps.count else {
            print("FOREST_SNAPSHOTS_COMPLETE \(directory.path)")
            fflush(stdout)
            NSApplication.shared.terminate(nil)
            return
        }
        angle = snapshotAngleStart + Float(steps[index]) * snapshotAngleStep
        do { try updateView() } catch {
            NSLog("Forest snapshot view failed: %@", String(describing: error))
            exit(1)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
            guard let self else { return }
            self.view.snapshot(saveToHDR: false) { image in
                guard let image, let tiff = image.tiffRepresentation,
                      let bitmap = NSBitmapImageRep(data: tiff),
                      let png = bitmap.representation(using: .png, properties: [:]) else {
                    NSLog("Forest snapshot returned no image")
                    exit(1)
                }
                let destination = directory.appendingPathComponent("\(mode)-step-\(steps[index]).png")
                do { try png.write(to: destination) } catch {
                    NSLog("Forest snapshot write failed: %@", String(describing: error))
                    exit(1)
                }
                self.captureForestSnapshots(directory: directory, mode: mode, steps: steps, index: index + 1)
            }
        }
    }
    @objc func rotate() {
        stopFlight()
        angle += .pi / 8
        do { try updateView() } catch { NSLog("View update failed: %@", String(describing: error)) }
    }
    @objc func toggleGPU() {
        guard benchmarkMode == nil else { return }
        if forestMode != nil { showComparison() }
        if gpuInstances { toggleGPUInstances() }
        gpuMode.toggle()
        do { try updateView() } catch {
            gpuMode = false
            NSLog("GPU impostor unavailable: %@", String(describing: error))
            status.stringValue = "GPU impostor error: \(error)"
            try? updateView()
        }
    }
    @objc func toggleGPUInstances() {
        guard benchmarkMode == nil else { return }
        if forestMode != nil { showComparison() }
        guard #available(macOS 26.0, *) else { status.stringValue = "GPU instances require macOS 26"; return }
        do {
            if !gpuMode { gpuMode = true; try updateView() }
            guard let gpuCard, let model = gpuCard.model else { return }
            gpuInstances.toggle()
            originalTree?.isEnabled = !gpuInstances
            if gpuInstances {
                let data = try LowLevelInstanceData(instanceCount: 3)
                data.withMutableTransforms { buffer in
                    for i in 0..<3 {
                        var transform = matrix_identity_float4x4
                        transform.columns.3 = [Float(i - 1) * 5, 0, 0, 1]
                        buffer[i] = transform
                    }
                }
                gpuCard.position = .zero
                gpuCard.components.set(try MeshInstancesComponent(mesh: model.mesh, instances: data,
                    bounds: BoundingBox(min: [-11, -6, -6], max: [11, 8, 6])))
            } else {
                gpuCard.components.remove(MeshInstancesComponent.self)
                gpuCard.position = [2.2, 0, 0]
            }
            try updateView()
        } catch { NSLog("GPU instance diagnostic failed: %@", String(describing: error)) }
    }
    func makeGPUCard(singleBillboard: Bool? = nil) throws -> ModelEntity {
        let depthURL = CommandLine.arguments.contains("--depth-reprojection")
            ? try resource("depth_atlas", "png") : nil
        let (entity, material) = try GPUImpostor.make(scale: atlas.orthoScale,
            atlasURL: resource("atlas", "png"), metadataURL: resource("metadata", "png"),
            writesDepth: !CommandLine.arguments.contains("--snapshot-no-depth-writes"), depthURL: depthURL,
            fastDepth: CommandLine.arguments.contains("--depth-fast"),
            nearestView: CommandLine.arguments.contains("--nearest-view"),
            focusedView: CommandLine.arguments.contains("--focused-view"),
            alphaDither: CommandLine.arguments.contains("--alpha-dither"),
            alphaBlend: CommandLine.arguments.contains("--alpha-blend"),
            singleBillboard: singleBillboard ?? CommandLine.arguments.contains("--single-billboard"))
        var mat = material
        let args = CommandLine.arguments
        if let index = args.firstIndex(of: "--opacity-threshold") {
            guard index + 1 < args.count, let cutoff = Float(args[index + 1]),
                  cutoff.isFinite, (0...1).contains(cutoff) else {
                throw NSError(domain: "Opacity threshold must be between 0 and 1", code: 1)
            }
            mat.opacityThreshold = cutoff
            if var model = entity.model {
                model.materials = [mat]
                entity.model = model
            }
        }
        gpuMaterial = mat
        entity.position = [2.2, 0, 0]
        return entity
    }
    func makeSecondaryGPUCard(singleBillboard: Bool) throws -> ModelEntity {
        guard let directory = secondaryDirectory, let secondaryAtlas else {
            throw NSError(domain: "Secondary tree fixture unavailable", code: 1)
        }
        let args = CommandLine.arguments
        let depth = args.contains("--depth-reprojection") ? directory.appendingPathComponent("depth_atlas.png") : nil
        let (entity, material) = try GPUImpostor.make(scale: secondaryAtlas.orthoScale,
            atlasURL: directory.appendingPathComponent("atlas.png"),
            metadataURL: directory.appendingPathComponent("metadata.png"),
            writesDepth: !args.contains("--snapshot-no-depth-writes"), depthURL: depth,
            fastDepth: args.contains("--depth-fast"), nearestView: args.contains("--nearest-view"),
            focusedView: args.contains("--focused-view"), alphaDither: args.contains("--alpha-dither"),
            alphaBlend: args.contains("--alpha-blend"), singleBillboard: singleBillboard)
        var mat = material
        if let index = args.firstIndex(of: "--opacity-threshold"), index + 1 < args.count,
           let cutoff = Float(args[index + 1]) {
            mat.opacityThreshold = cutoff
            if var model = entity.model { model.materials = [mat]; entity.model = model }
        }
        secondaryMaterial = mat
        return entity
    }

    /// Ground shadow is a fixed, approximate texture, not a dynamic shadow map.
    func makeShadowedGround(terrain: LandscapeGeometry, points: [SIMD3<Float>]) throws -> SimpleMaterial {
        let size = 2048
        let shadow = terrain.shadowField(points: points, resolution: size)
        var pixels = [UInt8]()
        pixels.reserveCapacity(size * size * 4)
        for index in 0..<(size * size) {
            let x = index % size, z = index / size
            let variation = ((x &* 73_856_093 ^ z &* 19_349_663) & 7) - 3
            let shade = Int(shadow[index])
            for channel in [105, 134, 62] {
                pixels.append(UInt8(max(0, min(255, (channel + variation) * shade / 255))))
            }
            pixels.append(255)
        }
        guard let provider = CGDataProvider(data: Data(pixels) as CFData),
              let image = CGImage(width: size, height: size, bitsPerComponent: 8, bitsPerPixel: 32,
                                  bytesPerRow: size * 4, space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                                  provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent) else {
            throw NSError(domain: "Could not create landscape texture", code: 1)
        }
        let texture = try TextureResource(image: image, options: .init(semantic: .color))
        var material = SimpleMaterial(color: .white, isMetallic: false)
        material.color = .init(tint: .white, texture: .init(texture))
        material.roughness = 1
        return material
    }

    @objc func showComparison() {
        guard benchmarkMode == nil else { return }
        stopFlight()
        forest?.removeFromParent()
        forestFloor?.removeFromParent()
        forest = nil
        forestFloor = nil
        forestMode = nil
        landscapeParts.removeAll()
        landscapeSecondaryParts.removeAll()
        landscapeBatches.removeAll()
        comparisonFloor?.isEnabled = true
        originalTree?.isEnabled = true
        try? updateView()
    }
    @objc func showSourceForest() { showForest(mode: "source") }
    @objc func showGPUForest() { showForest(mode: "gpu") }

    func showForest(mode: String) {
        guard benchmarkMode == nil else { return }
        stopFlight()
        guard #available(macOS 26.0, *) else { status.stringValue = "Forest mode requires macOS 26"; return }
        do {
            var parts = [(ModelComponent, simd_float4x4)]()
            if mode == "gpu" {
                let newCard = try makeGPUCard()
                guard let gpuModel = newCard.model else { throw NSError(domain: "GPU tree model missing", code: 1) }
                parts.append((gpuModel, matrix_identity_float4x4))
            } else {
                guard let source = originalTree else { throw NSError(domain: "Source tree missing", code: 1) }
                func collect(_ entity: Entity) {
                    if let entity = entity as? ModelEntity, let model = entity.model {
                        parts.append((model, entity.transformMatrix(relativeTo: source)))
                    }
                    for child in entity.children { collect(child) }
                }
                collect(source)
                guard !parts.isEmpty else { throw NSError(domain: "Source tree model missing", code: 1) }
            }
            // The external high-detail source has over two million triangles.
            // Limit this preview rather than submitting 800 million triangles.
            let grid = mode == "source" && fixtureReference != nil ? 4 : 20
            let spacing: Float = fixtureReference == nil ? 2.5 : 5
            let extent = Float(grid - 1) * spacing, center = extent / 2
            let trees: ModelEntity
            if mode == "source", fixtureReference != nil, let source = originalTree {
                // Keep the imported USD hierarchy and material bindings intact.
                // LowLevelInstanceData produced an empty image for this mesh.
                trees = ModelEntity()
                for i in 0..<(grid * grid) {
                    let clone = source.clone(recursive: true)
                    clone.isEnabled = true
                    clone.position = [Float(i % grid) * spacing - center, 0,
                                      Float(i / grid) * spacing - center]
                    trees.addChild(clone)
                }
            } else {
                var forestParts = [ModelEntity]()
                let bound = center + 8
                for (model, localTransform) in parts {
                    let data = try LowLevelInstanceData(instanceCount: grid * grid)
                    data.withMutableTransforms { buffer in
                        for i in 0..<(grid * grid) {
                            var transform = matrix_identity_float4x4
                            transform.columns.3 = [Float(i % grid) * spacing - center, 0,
                                                   Float(i / grid) * spacing - center, 1]
                            buffer[i] = simd_mul(transform, localTransform)
                        }
                    }
                    let part = ModelEntity(mesh: model.mesh, materials: model.materials)
                    part.components.set(try MeshInstancesComponent(mesh: model.mesh, instances: data,
                        bounds: BoundingBox(min: [-bound, -8, -bound], max: [bound, 12, bound])))
                    forestParts.append(part)
                }
                guard let first = forestParts.first else { throw NSError(domain: "No forest parts", code: 1) }
                trees = first
                for part in forestParts.dropFirst() { trees.addChild(part) }
            }
            let floor = ModelEntity(mesh: .generateBox(size: [extent + 8, 0.04, extent + 8]),
                materials: [SimpleMaterial(color: .systemGreen, isMetallic: false)])
            floor.position.y = -0.03
            forest?.removeFromParent()
            forestFloor?.removeFromParent()
            card?.removeFromParent()
            gpuCard?.removeFromParent()
            originalTree?.isEnabled = false
            comparisonFloor?.isEnabled = false
            forest = trees
            forestFloor = floor
            forestMode = mode
            forestCount = grid * grid
            forestExtent = extent
            root.addChild(floor)
            root.addChild(trees)
            try updateView()
        } catch {
            status.stringValue = "Forest demo error: \(error)"
            NSLog("Forest demo failed: %@", String(describing: error))
        }
    }

    @objc func showLandscape() {
        guard benchmarkMode == nil else { return }
        stopFlight()
        guard #available(macOS 26.0, *) else { status.stringValue = "Landscape requires macOS 26"; return }
        do {
            let args = CommandLine.arguments
            func option(_ name: String) -> String? {
                guard let i = args.firstIndex(of: name), i + 1 < args.count else { return nil }
                return args[i + 1]
            }
            let count = option("--landscape-count").flatMap(Int.init) ?? 50_000
            guard (1...200_000).contains(count) else { throw NSError(domain: "Landscape count must be 1...200000", code: 1) }
            let extentText = option("--landscape-extent")
            guard let extent = extentText == nil ? Float(420) : extentText.flatMap(Float.init),
                  extent.isFinite, (100...2_000).contains(extent) else {
                throw NSError(domain: "Landscape extent must be 100...2000", code: 1)
            }
            let terrain = LandscapeGeometry(extent: extent, seed: option("--landscape-seed").flatMap(UInt64.init) ?? 42)
            let treePoints = terrain.trees(count: count)
            let side = terrain.segments + 1
            let spacing = terrain.extent / Float(terrain.segments)
            var positions = [SIMD3<Float>]()
            var normals = [SIMD3<Float>]()
            var indices = [UInt32]()
            var coordinates = [SIMD2<Float>]()
            for z in 0..<side {
                for x in 0..<side {
                    let h = terrain.heights[z * side + x]
                    positions.append([Float(x) * spacing - terrain.extent / 2, h,
                                      Float(z) * spacing - terrain.extent / 2])
                    let left = terrain.heights[z * side + max(x - 1, 0)]
                    let right = terrain.heights[z * side + min(x + 1, side - 1)]
                    let back = terrain.heights[max(z - 1, 0) * side + x]
                    let front = terrain.heights[min(z + 1, side - 1) * side + x]
                    normals.append(simd_normalize([left - right, 2 * spacing, back - front]))
                    if args.contains("--ground-shadows") {
                        // Align CGImage scanlines with the terrain's Z direction.
                        coordinates.append([Float(x) / Float(terrain.segments), 1 - Float(z) / Float(terrain.segments)])
                    }
                    if x < terrain.segments && z < terrain.segments {
                        let a = UInt32(z * side + x), b = a + 1, c = a + UInt32(side), d = c + 1
                        indices += [a, c, b, b, c, d]
                    }
                }
            }
            var descriptor = MeshDescriptor(name: "procedural-landscape")
            descriptor.positions = .init(positions)
            descriptor.normals = .init(normals)
            if !coordinates.isEmpty { descriptor.textureCoordinates = .init(coordinates) }
            descriptor.primitives = .triangles(indices)
            let terrainMesh = try MeshResource.generate(from: [descriptor])
            let terrainColor = NSColor(calibratedRed: 0.31, green: 0.43, blue: 0.22, alpha: 1)
            let ground = try args.contains("--ground-shadows")
                ? makeShadowedGround(terrain: terrain, points: treePoints)
                : SimpleMaterial(color: terrainColor, isMetallic: false)
            let floor = ModelEntity(mesh: terrainMesh, materials: [ground])
            let treeCard = try makeGPUCard(singleBillboard: landscapeSingleBillboard)
            guard let primary = treeCard.model else { throw NSError(domain: "GPU tree model missing", code: 1) }
            var models = [primary]
            if secondaryAtlas != nil {
                let secondary = try makeSecondaryGPUCard(singleBillboard: landscapeSingleBillboard)
                guard let model = secondary.model else { throw NSError(domain: "Secondary tree model missing", code: 1) }
                models.append(model)
            }
            let trees = ModelEntity()
            let chunkCount = 8, variants = models.count
            var chunks = Array(repeating: [SIMD3<Float>](), count: chunkCount * chunkCount * variants)
            for (index, point) in treePoints.enumerated() {
                let x = min(Int((point.x / terrain.extent + 0.5) * Float(chunkCount)), chunkCount - 1)
                let z = min(Int((point.z / terrain.extent + 0.5) * Float(chunkCount)), chunkCount - 1)
                let variant = LandscapeGeometry.treeVariant(index: index, hasSecondary: variants > 1)
                chunks[(z * chunkCount + x) * variants + variant].append(point)
            }
            var parts = [ModelEntity](), secondaryParts = [ModelEntity]()
            var batches = [(data: LowLevelInstanceData, bounds: BoundingBox, variant: Int)]()
            let margin = 3 * max(atlas.orthoScale, secondaryAtlas?.orthoScale ?? 0)
            for z in 0..<chunkCount {
                for x in 0..<chunkCount {
                    for variant in 0..<variants {
                        let points = chunks[(z * chunkCount + x) * variants + variant]
                        guard !points.isEmpty else { continue }
                        let data = try LowLevelInstanceData(instanceCount: points.count)
                        data.withMutableTransforms { buffer in
                            for (index, point) in points.enumerated() {
                                var matrix = matrix_identity_float4x4
                                matrix.columns.3 = [point.x, point.y, point.z, 1]
                                buffer[index] = matrix
                            }
                        }
                        let half = terrain.extent / 2, chunkWidth = terrain.extent / Float(chunkCount)
                        let xmin = -half + Float(x) * chunkWidth, zmin = -half + Float(z) * chunkWidth
                        let bounds = BoundingBox(min: [xmin - margin, (terrain.heights.min() ?? 0) - margin, zmin - margin],
                                                 max: [xmin + chunkWidth + margin, (terrain.heights.max() ?? 0) + margin,
                                                       zmin + chunkWidth + margin])
                        let model = models[variant]
                        let part = ModelEntity(mesh: model.mesh, materials: model.materials)
                        part.components.set(try MeshInstancesComponent(mesh: model.mesh, instances: data, bounds: bounds))
                        trees.addChild(part)
                        if variant == 0 { parts.append(part) } else { secondaryParts.append(part) }
                        batches.append((data, bounds, variant))
                    }
                }
            }
            forest?.removeFromParent()
            forestFloor?.removeFromParent()
            card?.removeFromParent()
            gpuCard?.removeFromParent()
            originalTree?.isEnabled = false
            comparisonFloor?.isEnabled = false
            forest = trees
            forestFloor = floor
            forestMode = "landscape"
            forestCount = count
            landscape = terrain
            landscapeParts = parts
            landscapeSecondaryParts = secondaryParts
            landscapeBatches = batches
            geometryControl.selectedSegment = landscapeSingleBillboard ? 0 : 1
            landscapeDistance = 180
            root.addChild(floor)
            root.addChild(trees)
            try updateView()
        } catch {
            status.stringValue = "Landscape error: \(error)"
            NSLog("Landscape failed: %@", String(describing: error))
        }
    }

    @objc func changeLandscapeGeometry() {
        guard benchmarkMode == nil else { return }
        let single = geometryControl.selectedSegment == 0
        if forestMode != "landscape" {
            landscapeSingleBillboard = single
            showLandscape()
            return
        }
        guard single != landscapeSingleBillboard else { return }
        let previousMaterial = gpuMaterial, previousSecondaryMaterial = secondaryMaterial
        do {
            let card = try makeGPUCard(singleBillboard: single)
            guard let primary = card.model else { throw NSError(domain: "GPU tree model missing", code: 1) }
            var models = [primary]
            if secondaryAtlas != nil {
                let secondary = try makeSecondaryGPUCard(singleBillboard: single)
                guard let model = secondary.model else { throw NSError(domain: "Secondary tree model missing", code: 1) }
                models.append(model)
            }
            let trees = ModelEntity()
            var parts = [ModelEntity](), secondaryParts = [ModelEntity]()
            for batch in landscapeBatches {
                let model = models[batch.variant]
                let part = ModelEntity(mesh: model.mesh, materials: model.materials)
                part.components.set(try MeshInstancesComponent(mesh: model.mesh, instances: batch.data, bounds: batch.bounds))
                trees.addChild(part)
                if batch.variant == 0 { parts.append(part) } else { secondaryParts.append(part) }
            }
            forest?.removeFromParent()
            forest = trees
            landscapeParts = parts
            landscapeSecondaryParts = secondaryParts
            landscapeSingleBillboard = single
            root.addChild(trees)
            try updateView()
        } catch {
            gpuMaterial = previousMaterial
            secondaryMaterial = previousSecondaryMaterial
            geometryControl.selectedSegment = landscapeSingleBillboard ? 0 : 1
            status.stringValue = "Geometry switch error: \(error)"
            NSLog("Geometry switch failed: %@", String(describing: error))
        }
    }

    @objc func landscapeCloser() { stopFlight(); landscapeDistance = max(18, landscapeDistance / 1.5); try? updateView() }
    @objc func landscapeFarther() { stopFlight(); landscapeDistance = min(650, landscapeDistance * 1.5); try? updateView() }
    @objc func landscapeOverview() { stopFlight(); landscapeDistance = 500; try? updateView() }
    @objc func landscapeGround() { stopFlight(); landscapeDistance = 24; try? updateView() }

    func stopFlight() {
        flightSubscription?.cancel()
        flightSubscription = nil
        flightStartedAt = nil
        flightSnapshotTime = nil
        flightButton?.title = "Loop flight"
    }

    func startFlight() {
        guard benchmarkMode == nil else { return }
        if forestMode != "landscape" { showLandscape() }
        guard forestMode == "landscape" else { return }
        orbitTimer?.invalidate()
        orbitTimer = nil
        stopFlight()
        flightStartedAt = ProcessInfo.processInfo.systemUptime
        flightFrameCount = 0
        flightButton.title = "Stop flight"
        // Update at RealityKit's scene cadence, with elapsed time rather than
        // frame counts so the route repeats at the same speed under load.
        flightSubscription = view.scene.subscribe(to: SceneEvents.Update.self) { [weak self] _ in
            DispatchQueue.main.async { [weak self] in
                guard let self, self.flightStartedAt != nil else { return }
                do {
                    try self.updateView()
                    self.flightFrameCount += 1
                } catch { NSLog("Flight failed: %@", String(describing: error)) }
            }
        }
        try? updateView()
        if CommandLine.arguments.contains("--flight-live-check") {
            let initialPosition = camera.position
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
                guard let self, self.flightStartedAt != nil, self.flightFrameCount > 2,
                      simd_length(self.camera.position - initialPosition) > 1 else {
                    NSLog("FLIGHT_LIVE_CHECK_FAILED")
                    exit(1)
                }
                print("FLIGHT_LIVE_CHECK_OK frames=\(self.flightFrameCount) distance=\(simd_length(self.camera.position - initialPosition))")
                fflush(stdout)
                exit(0)
            }
        }
    }

    @objc func toggleFlight() {
        if flightStartedAt != nil || flightSnapshotTime != nil {
            stopFlight()
            try? updateView()
        } else {
            startFlight()
        }
    }

    // Deliberately draw the back panel after the foreground impostor. If the
    // impostor writes depth only for covered pixels, the panel is visible
    // through its gaps but cannot paint over its leaves.
    func showOcclusionProbe() throws {
        let tree = try makeGPUCard()
        tree.position = .zero
        var panelMaterial = UnlitMaterial(color: .magenta)
        panelMaterial.blending = .transparent(opacity: .init(floatLiteral: 1))
        panelMaterial.writesDepth = false
        let panel = ModelEntity(mesh: .generateBox(size: [5, 6, 0.05]), materials: [panelMaterial])
        let group = ModelSortGroup()
        let panelFirst = CommandLine.arguments.contains("--occlusion-panel-first")
        tree.components.set(ModelSortGroupComponent(group: group, order: panelFirst ? 1 : 0))
        panel.components.set(ModelSortGroupComponent(group: group, order: panelFirst ? 0 : 1))
        originalTree?.isEnabled = false
        comparisonFloor?.isEnabled = false
        card?.removeFromParent()
        gpuCard?.removeFromParent()
        forest = tree
        forestFloor = panel
        forestMode = "occlusion"
        root.addChild(tree)
        if !CommandLine.arguments.contains("--occlusion-hide-panel") { root.addChild(panel) }
        try updateView()
    }
    @objc func toggleOrbit() {
        guard benchmarkMode == nil else { return }
        stopFlight()
        if orbitTimer != nil {
            orbitTimer?.invalidate()
            orbitTimer = nil
        } else {
            orbitTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 30.0, repeats: true) { [weak self] _ in
                guard let self = self else { return }
                self.angle += .pi / 540 // one degree per three updates
                do { try self.updateView() } catch { NSLog("Orbit failed: %@", String(describing: error)) }
            }
        }
    }

    func startFlightBenchmark() {
        startFlight()
        guard flightStartedAt != nil else { return }
        benchmarkMode = "flight"
        benchmarkActive = true
        benchmarkCount = forestCount
        benchmarkLayout = "terrain-flight"
        benchmarkEntities = landscapeParts + landscapeSecondaryParts
        benchmarkThermalStart = ProcessInfo.processInfo.thermalState.rawValue
        flightBenchmarkStarted = false
        flightBenchmarkBins = Array(repeating: [], count: max(1, Int(ceil(benchmarkDuration / 10))))
        benchmarkWatchdog = Timer.scheduledTimer(withTimeInterval: benchmarkWarmup + benchmarkDuration + 30, repeats: false) { [weak self] _ in
            guard let self, self.benchmarkActive else { return }
            self.emitBenchmark(["mode": "flight", "error": "Insufficient SceneEvents.Update callbacks", "samples": self.benchmarkSamples.count])
            NSApplication.shared.terminate(nil)
        }
        updateSubscription = view.scene.subscribe(to: SceneEvents.Update.self) { [weak self] event in
            let timestamp = ProcessInfo.processInfo.systemUptime
            let delta = event.deltaTime
            DispatchQueue.main.async { [weak self] in self?.recordFrame(timestamp: timestamp, delta: delta) }
        }
    }

    func startLandscapeBenchmark(preset: String) {
        benchmarkMode = "landscape"
        benchmarkActive = true
        benchmarkCount = forestCount
        benchmarkLayout = "terrain-\(preset)"
        benchmarkEntities = landscapeParts + landscapeSecondaryParts
        // Keep both variants actively rendering with the same almost-stationary camera.
        let originalAngle = angle
        let start = ProcessInfo.processInfo.systemUptime
        benchmarkTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in
            guard let self else { return }
            let elapsed = ProcessInfo.processInfo.systemUptime - start
            self.angle = originalAngle + Float(sin(elapsed * 2 * .pi / 5)) * 0.0001
            try? self.updateView()
        }
        benchmarkWatchdog = Timer.scheduledTimer(withTimeInterval: benchmarkWarmup + benchmarkDuration + 30, repeats: false) { [weak self] _ in
            guard let self, self.benchmarkActive else { return }
            self.emitBenchmark(["mode": "landscape", "error": "Insufficient SceneEvents.Update callbacks", "samples": self.benchmarkSamples.count])
            NSApplication.shared.terminate(nil)
        }
        updateSubscription = view.scene.subscribe(to: SceneEvents.Update.self) { [weak self] event in
            let timestamp = ProcessInfo.processInfo.systemUptime
            let delta = event.deltaTime
            DispatchQueue.main.async { [weak self] in self?.recordFrame(timestamp: timestamp, delta: delta) }
        }
    }

    func setupBenchmark(source: Entity, floor: ModelEntity) throws {
        guard #available(macOS 26.0, *), let mode = benchmarkMode,
              let sourceEntity = source.children.first as? ModelEntity, let sourceModel = sourceEntity.model,
              let card = card, let cardModel = card.model else {
            throw NSError(domain: "ImpostorLab benchmark requires macOS 26 and both models", code: 1)
        }
        let model: ModelComponent
        if mode == "gpu" {
            let gpu = try makeGPUCard()
            guard let gpuModel = gpu.model else { throw NSError(domain: "GPU tree model missing", code: 1) }
            model = gpuModel
        } else { model = mode == "source" ? sourceModel : cardModel }
        source.removeFromParent()
        card.removeFromParent()
        floor.removeFromParent()
        let grid = Int(ceil(sqrt(Double(benchmarkCount))))
        let extent: Float = benchmarkLayout == "fixed-area" ? 47.5 : Float(max(grid - 1, 1)) * 2.5
        let spacing = extent / Float(max(grid - 1, 1))
        let center = extent * 0.5
        let bound = center + 8
        let bounds = BoundingBox(min: [-bound, -8, -bound], max: [bound, 12, bound])
        benchmarkEntities.removeAll()
        for offset in stride(from: 0, to: benchmarkCount, by: benchmarkBatchSize) {
            let batchCount = min(benchmarkBatchSize, benchmarkCount - offset)
            let instanceData = try LowLevelInstanceData(instanceCount: batchCount)
            instanceData.withMutableTransforms { buffer in
                for index in 0..<batchCount {
                    let i = offset + index
                    var transform = matrix_identity_float4x4
                    let x = Float(i % grid) * spacing - center
                    let z = Float(i / grid) * spacing - center
                    // Only the CPU card bakes its x=2.2 anchor into the mesh.
                    transform.columns.3 = [x - (mode == "impostor" ? 2.2 : 0), 0, z, 1]
                    buffer[index] = transform
                }
            }
            let entity = ModelEntity(mesh: model.mesh, materials: model.materials)
            entity.components.set(try MeshInstancesComponent(mesh: model.mesh, instances: instanceData, bounds: bounds))
            root.addChild(entity)
            benchmarkEntities.append(entity)
        }
        let plane = ModelEntity(mesh: .generateBox(size: [extent + 8, 0.04, extent + 8]), materials: [SimpleMaterial(color: .systemGreen, isMetallic: false)])
        plane.position.y = -0.03
        root.addChild(plane)
        // Same fixed camera for each mode and count; this is a static scene.
        let distance = max(extent * 1.7, 14)
        // Match the billboard's baked test direction at the grid center.
        camera.look(at: [0, 2.5, 0], from: [distance * 0.80, 2.5 + distance * 0.77, distance], relativeTo: nil)
        if mode == "gpu", var material = gpuMaterial {
            material.custom.value = [camera.position.x, camera.position.y, camera.position.z, atlas.orthoScale]
            for entity in benchmarkEntities { entity.model?.materials = [material] }
            gpuMaterial = material
        }
        // ARView may stop producing updates for a static scene. Nudge the
        // camera equally in both runs so work is requested throughout.
        let initialX = camera.position.x
        let pulseStart = ProcessInfo.processInfo.systemUptime
        benchmarkTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in
            guard let self = self else { return }
            let elapsed = ProcessInfo.processInfo.systemUptime - pulseStart
            self.camera.position.x = initialX + Float(sin(elapsed * 2 * .pi / 5)) * 0.02
            if mode == "gpu", var material = self.gpuMaterial {
                let p = self.camera.position
                material.custom.value = [p.x, p.y, p.z, self.atlas.orthoScale]
                for entity in self.benchmarkEntities { entity.model?.materials = [material] }
                self.gpuMaterial = material
            }
        }
        benchmarkWatchdog = Timer.scheduledTimer(withTimeInterval: benchmarkWarmup + benchmarkDuration + 15, repeats: false) { [weak self] _ in
            guard let self = self, self.benchmarkActive else { return }
            let failure: [String: Any] = ["mode": mode, "configuredInstances": self.benchmarkCount,
                "error": "Insufficient SceneEvents.Update callbacks to measure cadence", "samples": self.benchmarkSamples.count]
            self.emitBenchmark(failure)
            NSApplication.shared.terminate(nil)
        }
        status.stringValue = "Benchmark \(mode): \(benchmarkCount) instances · \(benchmarkLayout) · frame cadence"
        updateSubscription = view.scene.subscribe(to: SceneEvents.Update.self) { [weak self] event in
            let timestamp = ProcessInfo.processInfo.systemUptime
            let delta = event.deltaTime
            DispatchQueue.main.async { [weak self] in self?.recordFrame(timestamp: timestamp, delta: delta) }
        }
    }

    func recordFrame(timestamp: TimeInterval, delta: TimeInterval) {
        guard benchmarkActive, let mode = benchmarkMode else { return }
        if warmupStart == nil { warmupStart = timestamp }
        guard let start = warmupStart else { return }
        let elapsed = timestamp - start
        let measuredTime = elapsed - benchmarkWarmup
        if mode == "flight", measuredTime >= 0, !flightBenchmarkStarted {
            // Every run starts collecting at exactly the same route phase.
            flightStartedAt = timestamp
            flightBenchmarkStarted = true
            try? updateView()
            print("FLIGHT_MEASUREMENT_BEGIN uptime=\(timestamp)")
            fflush(stdout)
        }
        if measuredTime >= 0 && measuredTime < benchmarkDuration && delta > 0 {
            let milliseconds = delta * 1000
            benchmarkSamples.append(milliseconds)
            if mode == "flight" {
                let bin = min(Int(measuredTime / 10), flightBenchmarkBins.count - 1)
                flightBenchmarkBins[bin].append(milliseconds)
            }
        }
        guard measuredTime >= benchmarkDuration, !benchmarkSamples.isEmpty else { return }
        if mode == "flight" { print("FLIGHT_MEASUREMENT_END uptime=\(timestamp)"); fflush(stdout) }
        updateSubscription?.cancel()
        updateSubscription = nil
        benchmarkTimer?.invalidate()
        benchmarkWatchdog?.invalidate()
        benchmarkActive = false
        let sorted = benchmarkSamples.sorted()
        func percentile(_ p: Double) -> Double { sorted[min(sorted.count - 1, Int(Double(sorted.count - 1) * p))] }
        // Landscape uses spatial chunks of varying size, not benchmarkBatchSize.
        let batchDescription: Any = mode == "landscape" || mode == "flight" ? "spatial-variable" : benchmarkBatchSize
        let geometry = mode == "landscape" || mode == "flight" || mode == "gpu"
            ? (CommandLine.arguments.contains("--single-billboard") ? "single" : "eight-strips") : mode
        var result: [String: Any] = ["mode": mode, "geometry": geometry,
            "seed": landscape?.seed ?? 0, "configuredInstances": benchmarkCount, "layout": benchmarkLayout,
            "batchSize": batchDescription, "configuredBatches": benchmarkEntities.count,
            "samples": sorted.count, "warmupSeconds": benchmarkWarmup, "measurementSeconds": elapsed - benchmarkWarmup,
            "frameIntervalMsMedian": percentile(0.5), "frameIntervalMsP95": percentile(0.95),
            "frameIntervalMsMax": sorted.last!, "viewportPoints": [view.bounds.width, view.bounds.height],
            "samplesOver16_67ms": sorted.filter { $0 > 1000.0 / 60.0 }.count,
            "samplesOver33_33ms": sorted.filter { $0 > 1000.0 / 30.0 }.count,
            "displayScale": window.backingScaleFactor,
            "note": "RealityKit SceneEvents.Update cadence with a small camera pulse; not measured GPU or CPU time; includes display synchronization"]
        if mode == "flight" {
            result["note"] = "RealityKit SceneEvents.Update cadence on a 70-second repeated camera route; not GPU or guaranteed presented-frame time"
            result["thermalStateStart"] = benchmarkThermalStart
            result["thermalStateEnd"] = ProcessInfo.processInfo.thermalState.rawValue
            result["phaseBins"] = flightBenchmarkBins.enumerated().map { index, samples -> [String: Any] in
                let sorted = samples.sorted()
                let binDuration = min(10.0, benchmarkDuration - Double(index) * 10)
                return ["phaseStartSeconds": index * 10, "durationSeconds": binDuration,
                        "samples": sorted.count,
                        "updatesPerSecond": Double(sorted.count) / binDuration,
                        "intervalMsP95": sorted.isEmpty ? 0 : sorted[Int(Double(sorted.count - 1) * 0.95)]]
            }
        }
        emitBenchmark(result)
        NSApplication.shared.terminate(nil)
    }
    func emitBenchmark(_ result: [String: Any]) {
        do {
            let json = try JSONSerialization.data(withJSONObject: result, options: [.sortedKeys])
            print("BENCHMARK_JSON " + String(decoding: json, as: UTF8.self))
            fflush(stdout)
        } catch { NSLog("Benchmark serialization failed: %@", String(describing: error)) }
    }
    func updateView() throws {
        if forestMode == "landscape", let terrain = landscape {
            let cameraPosition: SIMD3<Float>
            let target: SIMD3<Float>
            if let elapsed = flightSnapshotTime ?? flightStartedAt.map({ ProcessInfo.processInfo.systemUptime - $0 }) {
                let pose = terrain.flightPose(at: elapsed)
                cameraPosition = pose.position
                target = pose.target
            } else {
                let d = landscapeDistance
                let x = sin(angle) * d, z = cos(angle) * d
                target = SIMD3<Float>(0, terrain.heightAt(x: 0, z: 0) + 3, 0)
                let cameraY = max(target.y + d * 0.65, terrain.heightAt(x: x, z: z) + 6)
                cameraPosition = SIMD3<Float>(x, cameraY, z)
            }
            camera.look(at: target, from: cameraPosition, relativeTo: nil)
            if var material = gpuMaterial {
                material.custom.value = [cameraPosition.x, cameraPosition.y, cameraPosition.z, atlas.orthoScale]
                for part in landscapeParts { part.model?.materials = [material] }
                gpuMaterial = material
            }
            if var material = secondaryMaterial, let secondaryAtlas {
                material.custom.value = [cameraPosition.x, cameraPosition.y, cameraPosition.z, secondaryAtlas.orthoScale]
                for part in landscapeSecondaryParts { part.model?.materials = [material] }
                secondaryMaterial = material
            }
            let geometry = landscapeSingleBillboard ? "1 billboard" : "8 strips"
            let motion = flightStartedAt != nil || flightSnapshotTime != nil ? "loop flight" : "rotate or orbit"
            let species = secondaryAtlas == nil ? "1 type" : "2 types"
            status.stringValue = "Procedural landscape · \(forestCount) GPU impostors · \(species) · \(geometry) · seed \(terrain.seed) · \(motion)"
            return
        }
        if let forestMode {
            let distance: Float = forestMode == "occlusion" ? 14 : max(forestExtent * 1.7, 14)
            let cameraPosition = SIMD3<Float>(sin(angle) * distance, 2.5 + distance * 0.77, cos(angle) * distance)
            camera.look(at: [0, 2.5, 0], from: cameraPosition, relativeTo: nil)
            if forestMode == "gpu" || forestMode == "occlusion", var material = gpuMaterial {
                material.custom.value = [cameraPosition.x, cameraPosition.y, cameraPosition.z, atlas.orthoScale]
                forest?.model?.materials = [material]
                gpuMaterial = material
            }
            if forestMode == "occlusion", let panel = forestFloor {
                let center = SIMD3<Float>(0, 2.5, 0)
                // The billboard plane passes through the tree root and tilts
                // toward the camera. Move the panel past that plane, not just
                // one unit behind its mid-height point.
                let backPosition = center - simd_normalize(cameraPosition - center) * 4
                panel.look(at: cameraPosition, from: backPosition, relativeTo: nil)
            }
            status.stringValue = "\(forestMode == "gpu" ? "GPU impostor" : "Source") forest · \(forestCount) instances · rotate or orbit"
            return
        }
        let cameraPosition = SIMD3<Float>(sin(angle) * 14, 10, cos(angle) * 14)
        camera.look(at: [0, 2.5, 0], from: cameraPosition, relativeTo: nil)
        if snapshotReferenceOnly {
            card?.removeFromParent()
            gpuCard?.removeFromParent()
            return
        }
        let anchor = SIMD3<Float>(2.2, 0, 0)
        if gpuMode {
            card?.removeFromParent()
            if gpuCard == nil { gpuCard = try makeGPUCard() }
            guard let gpuCard, var gpuMaterial else { return }
            gpuMaterial.custom.value = [cameraPosition.x, cameraPosition.y, cameraPosition.z, atlas.orthoScale]
            gpuCard.model?.materials = [gpuMaterial]
            if gpuCard.parent == nil { root.addChild(gpuCard) }
            let technique = CommandLine.arguments.contains("--focused-view") ? "focused" :
                (CommandLine.arguments.contains("--nearest-view") ? "nearest" : "blend")
            status.stringValue = gpuInstances ? "GPU instances: three trees" : "Left: original \(atlas.sourceTriangles) tris · Right: GPU \(technique) up to 16 tris"
            return
        }
        gpuCard?.removeFromParent()
        let direction = simd_normalize(cameraPosition - (anchor + SIMD3<Float>(0, 2.5, 0)))
        // Convert RealityKit Y-up to the kit's Z-up convention.
        let d = SIMD3<Float>(direction.x, -direction.z, direction.y)
        let denom = abs(d.x) + abs(d.y) + d.z
        let u = (d.x + d.y) / denom * 0.5 + 0.5
        let v = (d.x - d.y) / denom * 0.5 + 0.5
        let col = min(atlas.grid - 1, max(0, Int(u * Float(atlas.grid))))
        let row = min(atlas.grid - 1, max(0, Int(v * Float(atlas.grid))))
        let frame = atlas.frames[row * atlas.grid + col]
        let right = simd_normalize(simd_cross(SIMD3<Float>(0, 1, 0), direction))
        let up = simd_normalize(simd_cross(direction, right))
        var positions = [SIMD3<Float>](), uvs = [SIMD2<Float>](), indices = [UInt32]()
        for (i, pair) in frame.stripBoundsPixelsBottomUp.enumerated() {
            guard let pair = pair else { continue }
            let left = Float(pair[0]) / Float(atlas.tileSize), rightEdge = Float(pair[1]) / Float(atlas.tileSize)
            let bottom = Float(i) / 8, top = Float(i + 1) / 8
            let n = UInt32(positions.count)
            for (x, y) in [(left, bottom), (rightEdge, bottom), (rightEdge, top), (left, top)] {
                positions.append(anchor + right * ((x - frame.rootUV[0]) * atlas.orthoScale) + up * ((y - frame.rootUV[1]) * atlas.orthoScale))
                // TerrainKit's RealityKit UV convention is bottom-up, like the bake metadata.
                uvs.append([(Float(col) + x) / Float(atlas.grid), (Float(row) + y) / Float(atlas.grid)])
            }
            indices += [n, n + 1, n + 2, n, n + 2, n + 3]
        }
        var descriptor = MeshDescriptor(name: "octahedral-strips")
        descriptor.positions = .init(positions)
        descriptor.textureCoordinates = .init(uvs)
        descriptor.primitives = .triangles(indices)
        card?.removeFromParent()
        card = ModelEntity(mesh: try MeshResource.generate(from: [descriptor]), materials: [cardMaterial])
        root.addChild(card!)
        status.stringValue = "Left: original \(atlas.sourceTriangles) tris   ·   Right: atlas \(indices.count / 3) tris   ·   View \(row), \(col)"
    }
    @MainActor
    func sourceTree() async throws -> Entity {
        if let fixtureReference {
            let entity = try await Entity(contentsOf: fixtureReference)
            var opaqueTwigMaterials = 0
            if CommandLine.arguments.contains("--inspect-source-materials") ||
                CommandLine.arguments.contains("--source-two-sided") ||
                CommandLine.arguments.contains("--source-cutout") ||
                CommandLine.arguments.contains("--source-twig-opaque") {
                func inspect(_ current: Entity) {
                    if var model = current.components[ModelComponent.self] {
                        model.materials = model.materials.map { material in
                            if var pbr = material as? PhysicallyBasedMaterial {
                                if CommandLine.arguments.contains("--inspect-source-materials") {
                                    print("SOURCE_MATERIAL", current.name, "PBR", "culling", pbr.faceCulling,
                                          "cutoff", String(describing: pbr.opacityThreshold), "blending", pbr.blending,
                                          "emissive", pbr.emissiveColor)
                                }
                                if CommandLine.arguments.contains("--source-twig-opaque"),
                                   case .transparent = pbr.blending {
                                    pbr.faceCulling = .none
                                    pbr.opacityThreshold = nil
                                    pbr.blending = .opaque
                                    opaqueTwigMaterials += 1
                                }
                                if CommandLine.arguments.contains("--source-two-sided") { pbr.faceCulling = .none }
                                if CommandLine.arguments.contains("--source-cutout"), case .transparent = pbr.blending {
                                    pbr.faceCulling = .none
                                    pbr.opacityThreshold = 0.25
                                }
                                return pbr
                            }
                            if CommandLine.arguments.contains("--inspect-source-materials") {
                                print("SOURCE_MATERIAL", current.name, String(reflecting: type(of: material)))
                            }
                            return material
                        }
                        current.components.set(model)
                    }
                    for child in current.children { inspect(child) }
                }
                inspect(entity)
            }
            if CommandLine.arguments.contains("--source-twig-opaque"), opaqueTwigMaterials != 1 {
                throw NSError(domain: "Expected exactly one transparent fir foliage material", code: 1)
            }
            return entity
        }
        let kit = try JSONDecoder().decode(Kit.self, from: Data(contentsOf: resource("terrain_kit", "json")))
        let data = try Data(contentsOf: resource("terrain_kit", "bin"))
        let source = Entity()
        func f(_ offset: Int) -> Float { data.withUnsafeBytes { Float(bitPattern: $0.loadUnaligned(fromByteOffset: offset, as: UInt32.self).littleEndian) } }
        func idx(_ offset: Int) -> UInt32 { data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: offset, as: UInt32.self).littleEndian } }
        for sub in kit.parts["Terrain_Card_Pawcypress_A"] ?? [] {
            var positions = [SIMD3<Float>](), normals = [SIMD3<Float>](), uv = [SIMD2<Float>]()
            for i in 0..<sub.vertexCount {
                let o = (sub.vertexStart + i) * 32
                positions.append([f(o), f(o + 8), -f(o + 4)])
                normals.append([f(o + 12), f(o + 20), -f(o + 16)])
                uv.append([f(o + 24), f(o + 28)])
            }
            let offset = kit.vertexCount * 32 + sub.indexStart * 4
            let indices = (0..<sub.indexCount).map { idx(offset + $0 * 4) }
            var descriptor = MeshDescriptor(name: "source-tree")
            descriptor.positions = .init(positions)
            descriptor.normals = .init(normals)
            descriptor.textureCoordinates = .init(uv)
            descriptor.primitives = .triangles(indices)
            let texture = kit.materials[sub.material].texture!
            let mat = try material(colorURL: resource((texture as NSString).deletingPathExtension, (texture as NSString).pathExtension), maskURL: resource("source_opacity", "png"))
            source.addChild(ModelEntity(mesh: try MeshResource.generate(from: [descriptor]), materials: [mat]))
        }
        return source
    }
}
