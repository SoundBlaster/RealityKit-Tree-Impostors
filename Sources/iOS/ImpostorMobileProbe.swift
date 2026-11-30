import UIKit
import RealityKit
import simd

// Standalone research fixture: not part of the game or a production LOD.
@main
final class AppDelegate: UIResponder, UIApplicationDelegate {}

final class ProbeSceneDelegate: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?

    func scene(_ scene: UIScene, willConnectTo session: UISceneSession,
               options connectionOptions: UIScene.ConnectionOptions) {
        guard let windowScene = scene as? UIWindowScene else { return }
        let window = UIWindow(windowScene: windowScene)
        window.rootViewController = ProbeViewController()
        window.makeKeyAndVisible()
        self.window = window
    }
}

final class ProbeViewController: UIViewController {
    struct Manifest: Decodable { let grid: Int, tileSize: Int, orthoScale: Float }
    let sceneView = ARView(frame: .zero, cameraMode: .nonAR, automaticallyConfigureSession: false)
    let anchor = AnchorEntity(world: .zero)
    let camera = PerspectiveCamera()
    var tree: ModelEntity?
    var material: CustomMaterial?
    var scale: Float = 1
    var angle: Float = 0.8
    var forest = false

    override func loadView() { view = sceneView }

    override func viewDidLoad() {
        super.viewDidLoad()
        do { try setup() } catch {
            NSLog("Impostor probe: %@", String(describing: error))
            let label = UILabel(frame: view.bounds.insetBy(dx: 20, dy: 20))
            label.text = "Impostor probe error: \(error)"
            label.numberOfLines = 0
            label.textColor = .white
            view.addSubview(label)
        }
    }

    func resource(_ name: String, _ ext: String) throws -> URL {
        guard let url = Bundle.main.url(forResource: name, withExtension: ext) else {
            throw NSError(domain: "Missing \(name).\(ext)", code: 1)
        }
        return url
    }

    func setup() throws {
        let manifest = try JSONDecoder().decode(Manifest.self, from: Data(contentsOf: resource("manifest", "json")))
        guard manifest.grid == 8, manifest.tileSize == 256 else {
            throw NSError(domain: "Unsupported atlas layout", code: 1)
        }
        scale = manifest.orthoScale
        sceneView.environment.background = .color(UIColor(red: 0.58, green: 0.72, blue: 0.78, alpha: 1))
        sceneView.scene.addAnchor(anchor)
        anchor.addChild(camera)
        camera.camera.fieldOfViewInDegrees = 42
        let floor = ModelEntity(mesh: .generateBox(size: [56, 0.04, 56]),
                                materials: [SimpleMaterial(color: .systemGreen, isMetallic: false)])
        floor.position.y = -0.03
        anchor.addChild(floor)
        let (entity, shaderMaterial) = try GPUImpostor.make(scale: scale,
            atlasURL: resource("atlas", "png"), metadataURL: resource("metadata", "png"))
        tree = entity
        material = shaderMaterial
        anchor.addChild(entity)
        try updateInstances()
        updateCamera()
        sceneView.addGestureRecognizer(UIPanGestureRecognizer(target: self, action: #selector(pan(_:))))
        let picker = UISegmentedControl(items: ["3 trees", "400 trees"])
        picker.selectedSegmentIndex = 0
        picker.backgroundColor = .systemBackground.withAlphaComponent(0.8)
        picker.translatesAutoresizingMaskIntoConstraints = false
        picker.addTarget(self, action: #selector(changeCount(_:)), for: .valueChanged)
        view.addSubview(picker)
        NSLayoutConstraint.activate([
            picker.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 12),
            picker.centerXAnchor.constraint(equalTo: view.centerXAnchor)
        ])
    }

    func updateInstances() throws {
        guard let tree, let model = tree.model else { throw NSError(domain: "Missing impostor model", code: 1) }
        let count = forest ? 400 : 3
        let instances = try LowLevelInstanceData(instanceCount: count)
        instances.withMutableTransforms { buffer in
            for i in 0..<count {
                var transform = matrix_identity_float4x4
                transform.columns.3 = forest
                    ? [Float(i % 20) * 2.5 - 23.75, 0, Float(i / 20) * 2.5 - 23.75, 1]
                    : [Float(i - 1) * 5, 0, 0, 1]
                buffer[i] = transform
            }
        }
        let bound: Float = forest ? 32 : 11
        tree.components.set(try MeshInstancesComponent(mesh: model.mesh, instances: instances,
            bounds: BoundingBox(min: [-bound, -8, -bound], max: [bound, 12, bound])))
    }

    @objc func changeCount(_ sender: UISegmentedControl) {
        forest = sender.selectedSegmentIndex == 1
        do {
            try updateInstances()
            updateCamera()
        } catch { NSLog("Impostor instance update failed: %@", String(describing: error)) }
    }

    @objc func pan(_ gesture: UIPanGestureRecognizer) {
        let delta = gesture.translation(in: sceneView)
        angle += Float(delta.x) * 0.006
        gesture.setTranslation(.zero, in: sceneView)
        updateCamera()
    }

    func updateCamera() {
        let distance: Float = forest ? 80.75 : 14
        let height: Float = forest ? 2.5 + distance * 0.77 : 10
        let position: SIMD3<Float> = [sin(angle) * distance, height, cos(angle) * distance]
        camera.look(at: [0, 2.5, 0], from: position, relativeTo: nil)
        guard var material, let tree else { return }
        material.custom.value = [position.x, position.y, position.z, scale]
        tree.model?.materials = [material]
        self.material = material
    }
}
