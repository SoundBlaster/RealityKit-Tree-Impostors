import Foundation
import CoreGraphics
import simd

private extension KareliaForestPlan {
    func positions(in cover: KareliaLandcover, density: KareliaCanopyDensity? = nil) -> [SIMD2<Float>] {
        trees(in: cover, density: density).map(\.position)
    }
}

@main struct KareliaGeometryChecks {
    static func checkTouchNavigation() {
        var touch = KareliaTouchNavigation()
        func sample(_ points: [SIMD2<Float>], at time: TimeInterval = 0) -> KareliaTouchNavigation.Motion? {
            touch.sample(points, viewportSpan: 400, at: time)
        }

        let point = SIMD2<Float>(100, 200)
        precondition(sample([point]) == nil)
        precondition(sample([[104, 203]]) == nil)
        precondition(sample([], at: 0.12) == .travel(point))

        precondition(sample([point]) == nil)
        let deadline = touch.holdDeadline!
        precondition(touch.beginHold(at: point) == .beginApproach(point))
        precondition(sample([[125, 201]]) == nil) // The held target stays fixed.
        precondition(sample([], at: deadline + 1) == .endApproach)
        precondition(touch.cancel() == nil)
        precondition(sample([point]) == nil)
        precondition(touch.beginHold(at: point) == .beginApproach(point))
        precondition(touch.cancel() == .endApproach)
        precondition(sample([]) == nil)

        // A second finger ends the hold before pinch, even if neither finger moves.
        precondition(sample([point]) == nil)
        precondition(touch.beginHold(at: point) == .beginApproach(point))
        precondition(sample([point, [200, 200]]) == .endApproach)
        precondition(sample([point]) == nil)
        precondition(touch.holdDeadline == nil)
        precondition(sample([]) == nil)
        // A delayed timer must not turn a long press into a tap on release.
        precondition(sample([point]) == nil)
        precondition(sample([], at: deadline + 0.1) == nil)

        // Dragging claims the sequence; a stale hold callback cannot start a flight.
        precondition(sample([[100, 200]]) == nil)
        precondition(sample([[102, 201]]) == nil)
        precondition(sample([[110, 212]]) == .look([10, 12]))
        precondition(touch.beginHold(at: point) == nil)
        // Adding a finger establishes a fresh two-finger baseline.
        precondition(sample([[110, 212], [190, 212]]) == nil)
        precondition(sample([[130, 172], [210, 172]]) == .move(pan: [0.05, 0.1], rangeFactor: 1))
        // A pan keeps its mode even when the finger spacing later doubles.
        precondition(sample([[250, 172], [90, 172]]) == nil)
        precondition(sample([]) == nil)
        precondition(sample([[100, 152], [180, 152]]) == nil)
        // Asymmetric pinch with a drifting midpoint and reversed touch enumeration.
        precondition(sample([[260, 152], [100, 152]]) == .move(pan: .zero, rangeFactor: 0.5))
        precondition(sample([[120, 172], [280, 172]]) == nil)
        precondition(sample([[130, 152], [210, 152]]) == .move(pan: .zero, rangeFactor: 2))
        precondition(sample([[130, 152], [290, 152]]) == .move(pan: .zero, rangeFactor: 0.5))
        precondition(sample([[130, 152], [290, 152], [210, 52]]) == nil)
        precondition(sample([[130, 152], [210, 52]]) == nil)
        precondition(sample([[130, 172]]) == nil)
        precondition(sample([[129, 172]]) == nil)
        precondition(sample([]) == nil)
        precondition(sample([[300, 10]]) == nil)

        var camera = KareliaFlightCamera(eye: [0, 150, 0], direction: [0, -1, -1])
        let start = camera.eye
        camera.moveByTouch(pan: .zero, rangeFactor: 0.5, ground: 50)
        precondition(simd_distance(camera.eye, [0, 100, -50]) < 0.001)
        camera.moveByTouch(pan: .zero, rangeFactor: 2, ground: 50)
        precondition(simd_distance(camera.eye, start) < 0.001)
        camera.moveByTouch(pan: [0.1, 0.2], rangeFactor: 1, ground: 50)
        precondition(camera.eye.x > start.x && camera.eye.y > start.y && camera.eye.z == start.z)
        print("Touch camera: tap slop, finger transitions, pan, pinch and camera-relative travel passed")
    }

    static func checkFreeCamera() {
        precondition(FlightKey.axes(for: [.w]) == FlightKey.axes(for: [.up]))
        precondition(FlightKey.axes(for: [.s]) == -FlightKey.axes(for: [.up]))
        precondition(FlightKey.axes(for: [.down, .s]) == [0, 0, -1])
        precondition(FlightKey.axes(for: [.w, .up, .left]) == [-1, 0, 1])
        precondition(FlightKey.axes(for: [.s, .up, .left, .d]) == .zero)
        precondition(FlightKey.axes(for: []) == .zero)
        var drag = KareliaLookInput()
        let displayStep = 1.0 / 120
        var displacement = SIMD2<Float>.zero, movingFrames = 0
        for frame in 0..<120 {
            if frame.isMultiple(of: 2) { drag.add([4, -2], at: Double(frame) * displayStep) }
            let step = drag.take(frameDuration: displayStep)
            displacement += step
            if step != .zero { movingFrames += 1 }
        }
        precondition(simd_distance(displacement, [240, -120]) < 0.001 && movingFrames == 120)
        precondition(drag.take(frameDuration: displayStep) == .zero)
        for i in 0..<100 { drag.add([1, -0.5], at: 2 + Double(i) * 0.00008) }
        precondition(drag.take(frameDuration: displayStep) == [100, -50])
        drag.add([12, 0], at: 3)
        precondition(drag.take(frameDuration: 1.0 / 30) == [12, 0])
        let origin = SIMD3<Float>(10, 80, 30)
        let aim = SIMD3<Float>(1, -1, 0)
        var camera = KareliaFlightCamera(eye: origin, direction: aim)
        precondition(simd_distance(camera.forward, simd_normalize(aim)) < 0.0001)
        let forward: SIMD3<Float> = [0, 0, 1]
        camera.advance(input: forward, meters: 10)
        precondition(simd_distance(camera.eye, origin + simd_normalize(aim) * 10) < 0.001)
        camera.advance(input: -forward, meters: 10)
        precondition(simd_distance(camera.eye, origin) < 0.001)
        camera.advance(input: [1, 0, 0], meters: 4)
        precondition(simd_distance(camera.eye, origin + [0, 0, 4]) < 0.001)
        let beforeLook = camera.eye
        camera.turn(yaw: -.pi / 2, pitch: .pi / 4)
        precondition(camera.eye == beforeLook && simd_distance(camera.forward, [0, 0, -1]) < 0.0001)
        var stepped = camera
        camera.advance(input: [1, 0, 1], meters: 12)
        for _ in 0..<60 { stepped.advance(input: [1, 0, 1], meters: 0.2) }
        precondition(abs(simd_distance(camera.eye, beforeLook) - 12) < 0.001)
        precondition(simd_distance(stepped.eye, camera.eye) < 0.001)
        camera.turn(yaw: 0, pitch: -.pi)
        camera.advance(input: forward, meters: 200)
        camera.clearGround(at: 65)
        precondition(abs(camera.eye.y - 66.7) < 0.001 && camera.forward.y > -1)
        print("Free camera: pitched forward/reverse, strafe, yaw, diagonal speed, time step and terrain clearance passed")
    }

    static func checkPointTravel() throws {
        let flat = try KareliaHeightField(extentMeters: 1000, side: 3, heights: [Float](repeating: 10, count: 9))
        func hit(_ field: KareliaHeightField, _ eye: SIMD3<Float>, _ ray: SIMD3<Float>) -> SIMD3<Float>? {
            field.firstHit(origin: eye, direction: ray, maxDistance: 500_000)
        }
        precondition(hit(flat, [25, 280, -70], [0, -1, 0]) == [25, 10, -70])
        let oblique = hit(flat, [-700, 120, 0], [4, -1, 0])!
        precondition(simd_distance(oblique, [-260, 10, 0]) < 0.01)
        precondition(hit(flat, [510, 100, 0], [0, -1, 0]) == nil)
        precondition(hit(flat, [0, 100, 0], [0, 1, 0]) == nil)
        precondition(flat.firstHit(origin: [0, 100, 0], direction: [0, -1, 0], maxDistance: 20) == nil)
        // A grazing ray can meet a ridge twice despite both map edges being below the ray.
        var ridged = flat
        ridged.inset = try KareliaHeightInset(base: flat, column: 1, row: 0, cells: 1, step: 250,
            heights: [10,10,10, 10,110,10, 10,10,10])
        precondition(simd_distance(hit(ridged, [-500, 60, -250], [1, 0, 0])!, [125, 60, -250]) < 0.01)
        let slope = try KareliaHeightField(extentMeters: 100, side: 2, heights: [10, 20, 30, 80])
        for point in [SIMD2<Float>(-10, -9), [28, 14], [-49, 48], [50, 50]] {
            let ground = slope.elevation(east: point.x, south: point.y)
            let target = SIMD3(point.x, ground, point.y)
            let delta = SIMD3<Float>(33, 200, -19)
            precondition(simd_distance(hit(slope, target + delta, -delta)!, target) < 0.01)
        }

        let target = SIMD3<Float>(32, 10, -19)
        var previous: TimeInterval = 0
        for range: Float in [20, 200, 2_000, 200_000] {
            let start = KareliaFlightCamera(eye: target + [0, range, range], direction: [0.2, -0.7, -1])
            let route = KareliaPointFlight(from: start, to: target, terrain: flat)!
            precondition(route.duration > previous && route.duration <= 2)
            let first = route.pose(at: 0, terrain: flat)
            precondition(first.eye == start.eye && simd_distance(first.forward, start.forward) < 0.00001)
            let mid = route.pose(at: route.duration / 2, terrain: flat)
            let last = route.pose(at: route.duration, terrain: flat)
            precondition(simd_distance(last.eye, target) < simd_distance(mid.eye, target))
            precondition(simd_distance(mid.eye, target) < simd_distance(start.eye, target))
            precondition(last.eye == route.pose(at: 5, terrain: flat).eye)
            precondition(simd_distance(simd_normalize(target - last.eye), last.forward) < 0.0001)
            precondition(last.eye.y >= 11.7 && simd_distance(last.eye, target) <= 61)
            previous = route.duration
        }
        precondition(previous == 2)
        print("Point travel: terrain hits, misses, first ridge, inset, zoom distances, centering and the 2 s cap passed")
    }

    static func checkHeldApproach() throws {
        let flat = try KareliaHeightField(extentMeters: 1000, side: 2, heights: [10, 10, 10, 10])
        let target = SIMD3<Float>(160, 10, -80)
        let start = KareliaFlightCamera(eye: [90, 70, 15], direction: [0, -0.3, -1])
        var camera = start
        camera.approach(target, seconds: 1.0 / 30, terrain: flat)
        let movement = camera.eye - start.eye
        precondition(simd_length(movement) > 0 && camera.forward == start.forward)
        precondition(simd_distance(simd_normalize(movement), simd_normalize(target - start.eye)) < 0.0001)
        var stepped = start
        for _ in 0..<4 { stepped.approach(target, seconds: 1.0 / 120, terrain: flat) }
        precondition(simd_distance(stepped.eye, camera.eye) < 0.001)
        let paused = camera.eye
        camera.approach(target, seconds: 0, terrain: flat)
        precondition(camera.eye == paused)

        // The overview eye can start outside the map. Enter it continuously.
        var overview = KareliaFlightCamera(eye: [800, 1000, 0], direction: [-1, -1, 0])
        overview.approach(target, seconds: 1.0 / 60, terrain: flat)
        precondition(overview.eye.x > 500 && overview.eye.x < 800)

        let ridge = try KareliaHeightField(extentMeters: 100, side: 3,
            heights: [0, 25, 0, 0, 25, 0, 0, 25, 0])
        var low = KareliaFlightCamera(eye: [-40, 12, 0], direction: [1, 0, 0])
        let farBank = SIMD3<Float>(50, 0, 0)
        for _ in 0..<1200 {
            let before = low.eye
            low.approach(farBank, seconds: 1.0 / 60, terrain: ridge)
            precondition(low.eye.x >= before.x && low.eye.x <= farBank.x && low.eye.z == 0)
            precondition(low.eye.y >= ridge.elevation(east: low.eye.x, south: low.eye.z) + 1.7)
        }
        precondition(simd_distance(low.eye, [50, 1.7, 0]) < 0.01)
        print("Held approach: off-center aim, elapsed time, overview entry and ridge clearance passed")
    }

    static func checkRoadMap() throws {
        // One 64 m tile with a 6 m wide east-west road through the centre.
        let bytes: [UInt8] = [75,82,68,49, 1,0,0,0, 1,0,0,0, 0,0,0,0, 1,0, 64,128,192,128,12,1]
        let roads = try KareliaRoadMap(data: Data(bytes), extent: 64)
        precondition(roads.occupied(east: 15, south: 2.9, margin: 0))
        precondition(!roads.occupied(east: -12, south: -3.1, margin: 0))
        precondition(roads.occupied(east: 0, south: 4, margin: 2))
        precondition(!roads.occupied(east: 33, south: 0, margin: 2))
        precondition((try? KareliaRoadMap(data: Data(bytes.dropLast()), extent: 64)) == nil)
        var cover = try KareliaLandcover(extentMeters: 64, width: 1, height: 1, pixels: [2])
        cover.roads = roads
        precondition(!cover.supportsTree(east: 15, south: 0, threshold: 0))
        precondition(cover.supportsTree(east: 15, south: 12, threshold: 0))
        print("OSM: centred east/south coordinates, road width, vegetation clearance and truncation passed")
    }

    static func checkOverviewPaging() {
        let extent: Float = 100_000
        let initial = KareliaForestPlan(extentMeters: extent, centerEast: 0, centerSouth: 0, distance: 1600)
        let edge = SIMD3<Float>(49_000, 32_000, -49_000)
        let full = KareliaForestPlan.aroundEye(extent: extent, eye: edge, distance: 400)
        precondition(initial == full, "The region-wide forest should remain resident when flying along the map boundary")

        // Two close poses in one altitude band and one spatial cell need exactly one batch.
        let lowerEye = SIMD3<Float>(edge.x, 12_000, edge.z)
        let first = KareliaForestPlan.aroundEye(extent: extent, eye: lowerEye, distance: 150)
        let next = KareliaForestPlan.aroundEye(extent: extent, eye: lowerEye + [5, 80, 5], distance: 151)
        precondition(first == next, "A small altitude change rebuilt the regional page")
        let west = KareliaForestPlan.aroundEye(extent: extent, eye: [-49_000, 12000, -49_000], distance: 150)
        precondition(west != first && west.minX < first.minX, "Partial coverage must still follow the flying camera")
    }

    static func checkForestDuringFlight() throws {
        let extent: Float = 100_000
        let cover = try KareliaLandcover(extentMeters: extent, width: 1, height: 1, pixels: [2])
        // Camera clearance sets distance = clearance / 80. Rise across the old
        // 6.4 km switch, crossing a tile corner diagonally at the same time.
        let below = KareliaForestPlan.aroundEye(extent: extent, eye: [-1, 6399, -1], distance: 6399 / 80)
        let above = KareliaForestPlan.aroundEye(extent: extent, eye: [1, 6401, 1], distance: 6401 / 80)
        let previous = below.distantTiles(extent: extent)
        let current = above.distantTiles(extent: extent)
        for x in -1...0 {
            for z in -1...0 {
                let tile = KareliaForestTile(x: x, z: z, level: .horizon)
                precondition(previous.contains(tile) && current.contains(tile),
                             "Crossing 6.4 km altitude unloaded the forest under the camera")
            }
        }
        // A resident page can cover the current trees while its neighbour is being prepared.
        let west = KareliaForestPlan.aroundEye(extent: extent, eye: [47, 40, 47], distance: 0.5)
        let east = KareliaForestPlan.aroundEye(extent: extent, eye: [49, 40, 49], distance: 0.5)
        precondition(west != east && west.canDisplay(whileLoading: east))
        let center = SIMD2<Float>(49, 49)
        let underfoot = Set(west.positions(in: cover).filter { simd_distance($0, center) < 100 })
        let after = Set(east.positions(in: cover).filter { simd_distance($0, center) < 100 })
        precondition(!underfoot.isEmpty && underfoot == after, "Paging changed visible stems under the camera")
        // At ground level a point 6.8 km ahead falls within the extended horizon.
        let ground = KareliaForestPlan.aroundEye(extent: extent, eye: [1, 2, 1], distance: 0.025)
        let reach: Float = 6800
        let outer = KareliaForestTile(x: Int(reach) / KareliaForestTile.side, z: 0, level: .horizon)
        precondition(ground.distantTiles(extent: extent).contains(outer) && outer.level.reach >= reach)
        // CPU mesh batches and the Metal atlas use the same signed cell hash.
        let species = (-80..<80).flatMap { x in (-80..<80).map { z in
            KareliaForestPlan.speciesIndex(worldXZ: [Float(x) / 25, Float(z) / 25])
        } }
        let pineCount = species.filter { $0 == 0 }.count
        let spruceCount = species.filter { $0 == 1 }.count
        precondition(Set(species) == [0, 1, 2] && pineCount > spruceCount && spruceCount > species.count / 4)
        let middle = KareliaForestTile(x: -1, z: -1, level: .middle).trees(in: cover)
        let horizon = KareliaForestTile(x: -1, z: -1, level: .horizon).trees(in: cover)
        for tree in middle + horizon {
            let record = ForestGridRecord(tree: tree, origin: [-960, -960], elevation: -12.5)
            let local = SIMD2(Float(record.x), Float(record.z)) / 64
            precondition(simd_distance(local - 960, tree.position) < 0.012)
            precondition(Float(record.elevation) / 32 - 512 == -12.5)
            precondition(abs(Float(record.width) / 128 - tree.widthScale) < 0.004)
            precondition(abs(Float(record.height) / 128 - tree.heightScale) < 0.004)
        }
        let allSites = Set((middle + horizon).map(\.position))
        precondition(horizon.count == 1600 && middle.count == 11200, "Unexpected density on a fully forested tile")
        precondition(allSites.count == middle.count + horizon.count, "Distant batches duplicate stems")
        // A sparse edge across zero must keep both sides. Equal tops keep the first site.
        let edge: [KareliaForestPlan.Tree] = [
            .init(position: [-1, 0], heightScale: 1, widthScale: 1),
            .init(position: [0, 0], heightScale: 1, widthScale: 1),
            .init(position: [12, 0], heightScale: 1, widthScale: 1),
            .init(position: [24, 0], heightScale: 1, widthScale: 1)
        ]
        precondition(KareliaForestTile.canopyRoles(edge) == [1, 2, 0, 1])
        precondition(KareliaForestTile.canopyRoles([]).isEmpty)
        for count in [2, 4, 8] {
            let far = KareliaForestTile(x: -1, z: -1, level: .horizon).trees(in: cover, horizonSites: count)
            let mid = KareliaForestTile(x: -1, z: -1, level: .middle).trees(in: cover, horizonSites: count)
            let roles = KareliaForestTile.canopyRoles(far)
            let tops = far.indices.filter { roles[$0] > 0 }
            func cell(_ i: Int) -> SIMD2<Float> { floor(far[i].position / 24) }
            let groups = Dictionary(grouping: far.indices, by: cell)
            precondition(Set(tops.map(cell)) == Set(groups.keys) && tops.count == groups.count)
            for i in tops {
                let members = groups[cell(i)]!
                precondition(far[i].heightScale == members.map { far[$0].heightScale }.max())
                precondition(roles[i] == (members.count == 1 ? 1 : 2))
            }
            precondition(far.count == horizon.count * count)
            precondition(Set(far.map(\.position)).isSuperset(of: horizon.map(\.position)))
            precondition(Set((mid + far).map(\.position)) == allSites && mid.count + far.count == allSites.count)
        }
        print("Flight forest: retained underfoot tiles, extended horizon, unique middle and far stems")
    }

    static func checkSceneryRetargeting() async throws {
        let extent: Float = 100_000
        let eye = SIMD3<Float>(0, 10, 0)
        let near = KareliaForestPlan.aroundEye(extent: extent, eye: eye, distance: 1)
        let distant = KareliaForestPlan.aroundEye(extent: extent, eye: [10_000, 10, 0], distance: 1)
        let overview = KareliaForestPlan(extentMeters: extent, centerEast: 0, centerSouth: 0, distance: 1400)
        let detail = KareliaDetailPlan(extentMeters: extent, centerEast: 0, centerSouth: 0, distance: 1)
        let movedDetail = KareliaDetailPlan(extentMeters: extent, centerEast: 10_000, centerSouth: 0, distance: 1)
        let shadow = KareliaShadowWindow(center: .zero)
        func request(_ forest: KareliaForestPlan, _ moving: Bool, _ ground: KareliaDetailPlan) -> KareliaSceneryPlan {
            .init(revision: 1, forest: forest, detail: ground, shadow: shadow, moving: moving)
        }
        let still = request(near, false, detail)
        let moving = request(near, true, detail)
        let first = KareliaForestTile(x: 0, z: 0, level: .middle)
        let second = KareliaForestTile(x: 1, z: 0, level: .middle)
        let tiles = KareliaSceneryWork.tiles([first, second])
        precondition(tiles.isRelevant(to: moving, wanted: [second]))
        precondition(!tiles.isRelevant(to: moving, wanted: []))
        precondition(!tiles.isRelevant(to: request(overview, false, detail), wanted: [first]))
        let mask = KareliaSceneryWork.shadow(shadow, near)
        precondition(mask.isRelevant(to: still, wanted: []))
        precondition(!mask.isRelevant(to: moving, wanted: []))
        precondition(!mask.isRelevant(to: request(distant, false, detail), wanted: []))
        let ground = KareliaSceneryWork.details(detail)
        precondition(ground.isRelevant(to: moving, wanted: []))
        precondition(!ground.isRelevant(to: request(distant, false, movedDetail), wanted: []))
        let cover = try KareliaLandcover(extentMeters: extent, width: 1, height: 1, pixels: [2])
        let field = try KareliaHeightField(extentMeters: extent, side: 2, heights: [0,0,0,0])
        // This fixture produces understory and middle-ring trees when generation runs.
        precondition(!detail.points(in: cover).isEmpty && !first.trees(in: cover).isEmpty)
        let page = KareliaForestPlan.aroundEye(extent: extent, eye: [5400, 17, -10000], distance: 1)
        let batch = KareliaTreeBatch(plan: page, cover: cover, density: nil, field: field)
        let center = page.localCenter!
        let rings = batch.transforms.map { matrix in
            let p = matrix.columns.3
            return Int(simd_distance(SIMD2(p.x, p.z), center / 100) / 0.32)
        }
        precondition(!rings.isEmpty && rings == rings.sorted(), "Draw near rings before distant rings")
        precondition(batch.transforms.count == batch.trees.count)
        precondition(Set(batch.transforms.map { SIMD2($0.columns.3.x, $0.columns.3.z) })
            == Set(batch.trees.map { $0.position / 100 }))
        let cancelled = await Task.detached {
            withUnsafeCurrentTask { $0?.cancel() }
            let batch = KareliaTreeBatch(plan: near, cover: cover, density: nil, field: field)
            return batch.trees.isEmpty && batch.transforms.isEmpty && batch.firBuckets.isEmpty
                && first.trees(in: cover).isEmpty && detail.points(in: cover).isEmpty
        }.value
        precondition(cancelled)
        print("Streaming: reject obsolete scenery, reuse overlapping tiles, cancel superseded generation")
    }

    static func main() async throws {
        checkOverviewPaging()
        try await checkSceneryRetargeting()
        try checkForestDuringFlight()
        try checkRoadMap()
        checkFreeCamera()
        checkTouchNavigation()
        try checkPointTravel()
        try checkHeldApproach()
        var waves = KareliaWaveClock()
        waves.advance(by: 2)
        waves.setMoving(true)
        let held = waves.shaderTime
        waves.advance(by: 3)
        waves.setMoving(true)
        precondition(held == -3 && waves.shaderTime == held)
        waves.setMoving(false)
        precondition(waves.shaderTime == 3)
        waves.advance(by: 1)
        waves.setMoving(true)
        precondition(waves.shaderTime == -4)

        let grid = try KareliaHeightField(extentMeters: 100, side: 2, heights: [10, 20, 30, 80])
        precondition(abs(grid.elevation(east: -50, south: -50) - 10) < 0.0001)
        precondition(abs(grid.elevation(east: 50, south: 50) - 80) < 0.0001)
        precondition(abs(grid.elevation(east: 0, south: 0) - 25) < 0.0001)
        precondition(abs(grid.elevation(east: 25, south: 25) - 52.5) < 0.0001)
        precondition(abs(grid.elevation(east: 500, south: 500) - 80) < 0.0001)
        do {
            _ = try KareliaHeightField(extentMeters: 100, side: 2, heights: [1])
            preconditionFailure("Invalid grid length was accepted")
        } catch {}
        // One coarse cell is replaced; mesh and placement use the same two triangles per quad.
        var terrain = try KareliaHeightField(extentMeters: 400, side: 3, heights: Array(repeating: 80, count: 9))
        let local = try KareliaHeightInset(base: terrain, column: 1, row: 0, cells: 1, step: 100,
            heights: [80,80,80, 80,98,80, 80,80,80])
        terrain.inset = local
        precondition(terrain.elevation(east: 100, south: -100) == 98)
        precondition(terrain.elevation(east: 50, south: -150) == 80)
        precondition(terrain.elevation(east: 50, south: -100) == 89)
        precondition(terrain.elevation(east: 0, south: -100) == 80)
        precondition(terrain.elevation(east: -10, south: -100) == 80)
        terrain.inset = nil
        precondition(terrain.elevation(east: 100, south: -100) == 80)
        let cover = try KareliaLandcover(extentMeters: 100, width: 2, height: 2, pixels: [2, 1, 5, 3])
        precondition(cover.value(east: -25, south: -25) == 2)
        precondition(cover.value(east: 25, south: -25) == 1)
        precondition(cover.value(east: -25, south: 25) == 5)
        precondition(cover.value(east: 25, south: 25) == 3)
        precondition(cover.value(east: 51, south: 0) == 0)
        // The physical material uses the water class, including on dark summer imagery.
        let classStrip = try KareliaLandcover(extentMeters: 350, width: 7, height: 1, pixels: Array(0...6))
        let mask = try classStrip.mask(for: 1)
        let maskData = mask.dataProvider!.data! as Data
        precondition(mask.width == 7 && mask.height == 1 && Array(maskData.prefix(7)) == [0, 255, 0, 0, 0, 0, 0])
        let wetland = try classStrip.mask(for: 3)
        let wetlandData = wetland.dataProvider!.data!
        precondition(Array(UnsafeBufferPointer(start: CFDataGetBytePtr(wetlandData), count: 7)) == [0, 0, 0, 255, 0, 0, 0])
        let vegetation = try classStrip.vegetationMask()
        let vegetationData = vegetation.dataProvider!.data!
        let channels = Array(UnsafeBufferPointer(start: CFDataGetBytePtr(vegetationData), count: 7 * 4))
        precondition(vegetation.bitsPerPixel == 32 && vegetation.bytesPerRow == 7 * 4)
        for category in 0..<7 {
            precondition(channels[4 * category] == (category == 3 ? 255 : 0))
            precondition(channels[4 * category + 1] == (category == 2 ? 255 : 0))
        }
        let shares = cover.areaPercentages()
        precondition(shares.count == 7 && shares[1] == 25 && shares[2] == 25 && shares[3] == 25 && shares[5] == 25)
        precondition(shares[0] == 0 && shares[4] == 0 && shares[6] == 0)
        let unknown = try KareliaLandcover(extentMeters: 100, width: 2, height: 2, pixels: [0, 0, 2, 2])
        precondition(unknown.areaPercentages()[0] == 50 && unknown.areaPercentages()[2] == 50)
        // A forest covers the whole dataset, not only a kilometre around the origin.
        let forest = try KareliaLandcover(extentMeters: 100_000, width: 2, height: 2, pixels: [2, 2, 2, 1])
        let overview = KareliaForestPlan(extentMeters: 100_000, centerEast: 0, centerSouth: 0, distance: 1600)
        let overviewPoints = overview.positions(in: forest)
        precondition(!overviewPoints.isEmpty && overviewPoints.count <= 240_000)
        precondition(overviewPoints.contains { $0.x < -40_000 && $0.y < -40_000 })
        precondition(overviewPoints.contains { $0.x > 40_000 && $0.y < -40_000 })
        precondition(overviewPoints.allSatisfy { forest.value(east: $0.x, south: $0.y) == 2 })
        let near = KareliaForestPlan(extentMeters: 100_000, centerEast: -30_000, centerSouth: -30_000, distance: 0.25)
        let moved = KareliaForestPlan(extentMeters: 100_000, centerEast: 30_000, centerSouth: -30_000, distance: 0.25)
        precondition(near.spacingMeters < overview.spacingMeters)
        precondition(near.positions(in: forest).contains { abs($0.x + 30_000) < 600 })
        precondition(moved.positions(in: forest).contains { abs($0.x - 30_000) < 600 })
        precondition(near.positions(in: forest) == near.positions(in: forest))
        let shifted = KareliaForestPlan(extentMeters: 100_000, centerEast: -29_800, centerSouth: -30_000, distance: 0.25)
        precondition(near.canDisplay(whileLoading: shifted))
        precondition(!near.canDisplay(whileLoading: moved))
        precondition(!near.canDisplay(whileLoading: overview))
        let nearDetails = KareliaDetailPlan(extentMeters: 100_000, centerEast: 80, centerSouth: 40, distance: 1)
        precondition(!nearDetails.canDisplay(whileLoading: KareliaDetailPlan(extentMeters: 100_000, centerEast: 1200, centerSouth: 40, distance: 1)))
        let common = Set(near.positions(in: forest)).intersection(shifted.positions(in: forest))
        precondition(common.count > 10_000, "Panning must preserve tree positions in the overlapping area")
        for distance: Float in [0.25, 5, 50, 1600] {
            let plan = KareliaForestPlan(extentMeters: 100_000, centerEast: 0, centerSouth: 0, distance: distance)
            precondition((plan.maxX - plan.minX + 1) * (plan.maxZ - plan.minZ + 1) <= 120_000)
        }
        let fullCover = try KareliaLandcover(extentMeters: 4000, width: 1, height: 1, pixels: [2])
        let close = KareliaForestPlan(extentMeters: 4000, centerEast: 0, centerSouth: 0, distance: 1)
        let distances = close.positions(in: fullCover).map(simd_length)
        precondition(distances.allSatisfy { $0 < 600 }, "Local tree window must not leave square corners")
        let inner = distances.filter { $0 < 300 }.count
        let outer = distances.filter { $0 > 520 }.count
        precondition(inner > 32_000 && outer > 20 && outer < inner / 4, "Keep a dense core and taper the rim")
        // Flight pages depend only on the eye. A resident tile keeps the same tree identities at each LOD.
        let resident = KareliaForestPlan.aroundEye(extent: 100_000, eye: [0, 60, 0], distance: 1)
        let nudged = KareliaForestPlan.aroundEye(extent: 100_000, eye: [1, 60, 0], distance: 1.05)
        precondition(resident == nudged && resident.localLOD)
        let tiles = resident.distantTiles(extent: 100_000)
        precondition(tiles.contains { $0.level == .horizon && $0.x >= 5 })
        precondition(!overview.localLOD && overview.distantTiles(extent: 100_000).isEmpty)
        let nearTrees = Set(resident.trees(in: fullCover).map(\.position))
        let medium = KareliaForestTile(x: 0, z: 0, level: .middle).trees(in: fullCover)
        let distant = KareliaForestTile(x: 0, z: 0, level: .horizon).trees(in: fullCover)
        precondition(!medium.isEmpty && !distant.isEmpty)
        precondition(Set(medium.map(\.position)).isDisjoint(with: distant.map(\.position)))
        let overlap = (medium + distant).filter { simd_length($0.position) < 550 }
        precondition(overlap.count > 100 && overlap.allSatisfy { nearTrees.contains($0.position) })
        let farTile = KareliaForestTile(x: -5, z: -1, level: .horizon)
        precondition(!farTile.trees(in: forest).isEmpty && farTile.trees(in: forest) == farTile.trees(in: forest))
        let waterTile = KareliaForestTile(x: 3, z: 3, level: .horizon)
        precondition(waterTile.trees(in: forest).isEmpty)
        let boundary = KareliaForestPlan(extentMeters: 100_000, centerEast: 49_900, centerSouth: -49_900, distance: 0.25)
        precondition(boundary.positions(in: forest).allSatisfy { abs($0.x) < 50_000 && abs($0.y) < 50_000 })
        // Soften a 50 m raster edge without adding trees to water or loss cells.
        let pixels: [UInt8] = (0..<64).map { $0 % 8 < 4 ? 2 : ($0 % 8 < 6 ? 1 : 5) }
        let edgeCover = try KareliaLandcover(extentMeters: 400, width: 8, height: 8, pixels: pixels)
        precondition(edgeCover.supportsTree(east: -30, south: 0, threshold: 0.99))
        precondition(!edgeCover.supportsTree(east: 5, south: 0, threshold: 0))
        precondition(!edgeCover.supportsTree(east: 110, south: 0, threshold: 0))
        precondition(edgeCover.supportsTree(east: -10, south: 0, threshold: 0.1))
        precondition(!edgeCover.supportsTree(east: -10, south: 0, threshold: 0.9))
        let edgeOccupancy = (-90...90).map { z in
            edgeCover.supportsTree(east: -9, south: Float(z), threshold: 0.28)
        }
        precondition(Set(edgeOccupancy).count == 2, "A straight source edge should vary along its length")
        let edgePlan = KareliaForestPlan(extentMeters: 400, centerEast: 0, centerSouth: 0, distance: 1)
        let edgePoints = edgePlan.positions(in: edgeCover)
        precondition(edgePoints.allSatisfy { edgeCover.value(east: $0.x, south: $0.y) == 2 })
        precondition(edgePoints == edgePlan.positions(in: edgeCover))
        // Clearing and forest meet at x=0, with 50 m cover pixels.
        let clearing = try KareliaLandcover(extentMeters: 400, width: 8, height: 8,
            pixels: (0..<64).map { $0 % 8 < 4 ? 2 : 5 })
        let stand = edgePlan.trees(in: clearing)
        let young = stand.filter { $0.heightScale < 0.5 }
        precondition(young.count > 10 && young.allSatisfy { (-24..<0).contains($0.position.x) })
        let mature = stand.filter { $0.position.x < -50 }
        precondition(Set(mature.map(\.heightScale)).count > 5 && Set(mature.map(\.widthScale)).count > 5)
        let edgeDetails = KareliaDetailPlan(extentMeters: 400, centerEast: 0, centerSouth: 0, distance: 1)
            .points(in: clearing)
        let shrubs = edgeDetails.filter { $0.kind == .shrub }
        let fringe = shrubs.filter { (0..<20).contains($0.position.x) }
        let interior = shrubs.filter { (65..<85).contains($0.position.x) }
        precondition(fringe.count > max(10, 3 * interior.count))
        let strips = Dictionary(grouping: fringe) { Int(floor($0.position.y / 12)) }
        precondition(strips.values.contains { $0.count >= 4 } && strips.count < 21)
        // A single atlas shadow extends away from the trunk in the sun's world direction.
        let resources = URL(fileURLWithPath: "Resources/KareliaTree", isDirectory: true)
        let stamp = try KareliaShadowStamp(resources: resources)
        let window = KareliaShadowWindow(center: [0, 0])
        let tree = KareliaForestPlan.Tree(position: [37, -92], heightScale: 1, widthScale: 1)
        let flat = try KareliaHeightField(extentMeters: 2000, side: 2, heights: [0, 0, 0, 0])
        func shadowStats(_ tree: KareliaForestPlan.Tree, _ window: KareliaShadowWindow) throws -> (SIMD2<Float>, Float) {
            let image = try stamp.mask(for: [tree], in: window, field: flat, atlasMeters: 16.46)
            let data = image.dataProvider!.data!
            defer { withExtendedLifetime(data) {} }
            let bytes = CFDataGetBytePtr(data)!
            var centroid = SIMD2<Float>.zero, weight: Float = 0
            for y in 0..<image.height {
                for x in 0..<image.width {
                    let coverage = Float(255 - bytes[y * image.bytesPerRow + x]) / 255
                    guard coverage > 0 else { continue }
                    let pixel = SIMD2<Float>(Float(x) + 0.5, Float(y) + 0.5)
                    centroid += (window.origin + pixel * (KareliaShadowWindow.meters / Float(image.width))) * coverage
                    weight += coverage
                }
            }
            precondition(weight > 0)
            return (centroid / weight, weight)
        }
        let (center, area) = try shadowStats(tree, window)
        let offset = center - tree.position
        precondition(offset.x * stamp.away.x + offset.y * stamp.away.y > 1)
        precondition(abs(offset.x * stamp.away.y - offset.y * stamp.away.x) < 2)
        let (youngCenter, youngArea) = try shadowStats(.init(position: tree.position, heightScale: 0.35, widthScale: 0.35), window)
        precondition(youngArea < area * 0.25 && abs(youngCenter.x - tree.position.x) < abs(offset.x))
        let movedCenter = try shadowStats(tree, KareliaShadowWindow(center: [64, 32])).0
        precondition(abs(center.x - movedCenter.x) < 0.1 && abs(center.y - movedCenter.y) < 0.1)
        // A 50 m water/forest edge has a narrow, stable band of three rock sizes.
        func bank(_ category: UInt8) throws -> KareliaLandcover {
            try KareliaLandcover(extentMeters: 400, width: 8, height: 8,
                pixels: (0..<64).map { $0 % 8 < 4 ? 1 : category })
        }
        let shorePlan = KareliaDetailPlan(extentMeters: 400, centerEast: 0, centerSouth: 0, distance: 1)
        let lake = try bank(2)
        // Refined water cuts across both an old forest cell and an old water cell.
        var detailed = lake
        let waterline = try KareliaWaterline(origin: [-20,-20], span: 40, side: 4,
            pixels: [255, 255, 255, 255, 192, 192, 192, 192, 64, 64, 64, 64, 0, 0, 0, 0])
        detailed.waterline = waterline
        precondition(detailed.value(east: -8, south: -12) == 1)
        precondition(detailed.value(east: 8, south: 12) != 1)
        precondition(detailed.value(east: 130, south: 100) == lake.value(east: 130, south: 100))
        let observedBank = detailed.rockyBank(east: 0, south: 1)!
        precondition(abs(observedBank.distance - 1) < 0.15 && cos(observedBank.yaw) < -0.99)
        precondition(!detailed.supportsTree(east: -8, south: -12, threshold: 0))
        let rocks = shorePlan.shoreRocks(in: lake)
        precondition(Set(rocks.map(\.kind)).count == 3)
        precondition(Set(rocks.map(\.prototype)) == Set(KareliaDetailPlan.ShoreRock.Prototype.allCases))
        precondition(rocks.filter { $0.prototype == .slab }.allSatisfy { $0.size.y < 0.3 * $0.size.x })
        precondition(rocks.allSatisfy { (-7...10).contains($0.position.x) })
        let slabs = rocks.filter { $0.prototype == .slab }
        precondition(slabs.allSatisfy { (-2...2).contains($0.position.x) && $0.burial >= 0.55 },
                     "Broad exposed bedrock must intersect the waterline")
        precondition(rocks.contains { $0.position.x < 0 } && rocks.contains { $0.position.x > 0 })
        let shiftedBank = KareliaDetailPlan(extentMeters: 400, centerEast: 24, centerSouth: 0, distance: 1)
        precondition(shiftedBank.shoreRocks(in: lake) == rocks)
        for excluded: UInt8 in [0, 1, 3] {
            let cover = try bank(excluded)
            precondition(shorePlan.shoreRocks(in: cover).isEmpty)
        }
        let northBank = try KareliaLandcover(extentMeters: 400, width: 8, height: 8,
            pixels: (0..<64).map { $0 < 32 ? 1 : 2 })
        let across = northBank.rockyBank(east: 0, south: 3)!
        precondition(abs(across.distance - 3) < 0.001 && abs(sin(across.yaw)) < 0.001)
        let along = lake.rockyBank(east: -3, south: 0)!
        precondition(abs(along.distance + 3) < 0.001 && abs(cos(along.yaw)) < 0.001)
        let bog = try KareliaLandcover(extentMeters: 400, width: 8, height: 8,
            pixels: (0..<64).map { $0 % 8 < 4 ? 2 : 3 })
        let bogPlants = shorePlan.points(in: bog).filter { $0.position.x >= 0 }
        precondition(bogPlants.contains { $0.kind == .shrub })
        precondition(bogPlants.allSatisfy { $0.kind == .grass || ($0.kind == .shrub && $0.position.x < 24) })
        precondition(bogPlants.contains { $0.position.x > 50 })
        let far = KareliaDetailPlan(extentMeters: 400, centerEast: 0, centerSouth: 0, distance: 100)
        precondition(far.shoreRocks(in: lake).isEmpty)
        // Canopy is a historical density hint, never a replacement for land cover.
        let fullForest = try KareliaLandcover(extentMeters: 400, width: 2, height: 2, pixels: [2, 2, 2, 2])
        let highDensity = try KareliaCanopyDensity(extentMeters: 400, width: 2, height: 2, pixels: [100, 100, 100, 100])
        let lowDensity = try KareliaCanopyDensity(extentMeters: 400, width: 2, height: 2, pixels: [0, 0, 0, 0])
        let missingDensity = try KareliaCanopyDensity(extentMeters: 400, width: 2, height: 2, pixels: [255, 255, 255, 255])
        let transitionDensity = try KareliaCanopyDensity(extentMeters: 400, width: 2, height: 2, pixels: [0, 100, 0, 100])
        let midway = transitionDensity.probability(east: 0, south: 0)
        precondition(midway > 0.5 && midway < 0.65, "Density transitions must not have 50 m steps")
        precondition(transitionDensity.probability(east: 500, south: 0) == 1)
        let densePoints = edgePlan.positions(in: fullForest, density: highDensity)
        let sparsePoints = edgePlan.positions(in: fullForest, density: lowDensity)
        precondition(densePoints.count > sparsePoints.count * 3 && !sparsePoints.isEmpty)
        precondition(edgePlan.positions(in: fullForest, density: missingDensity) == edgePlan.positions(in: fullForest))
        precondition(edgePlan.positions(in: edgeCover, density: highDensity).allSatisfy { edgeCover.value(east: $0.x, south: $0.y) == 2 })
        precondition(edgePlan.positions(in: fullForest, density: lowDensity) == sparsePoints)
        do {
            _ = try KareliaCanopyDensity(extentMeters: 400, width: 1, height: 1, pixels: [101])
            preconditionFailure("invalid density was accepted")
        } catch {}
        // Details are stable in world space and never appear in water or unknown cells.
        let detailCover = try KareliaLandcover(extentMeters: 400, width: 2, height: 2, pixels: [2, 1, 5, 0])
        let detailPlan = KareliaDetailPlan(extentMeters: 400, centerEast: 0, centerSouth: 0, distance: 0.25)
        let details = detailPlan.points(in: detailCover)
        precondition(!details.isEmpty && details == detailPlan.points(in: detailCover))
        precondition(details.count < 5_000)
        precondition(details.allSatisfy { [2, 5].contains(detailCover.value(east: $0.position.x, south: $0.position.y)) })
        precondition(details.contains { $0.kind == .stump })
        precondition(details.filter { $0.kind == .stump }.allSatisfy {
            detailCover.value(east: $0.position.x, south: $0.position.y) == 5
        })
        let pannedDetail = KareliaDetailPlan(extentMeters: 400, centerEast: 24, centerSouth: 0, distance: 0.25)
        precondition(pannedDetail.points(in: detailCover).contains { point in details.contains(point) })
        precondition(KareliaDetailPlan(extentMeters: 400, centerEast: 0, centerSouth: 0, distance: 100).points(in: detailCover).isEmpty)
        print("Karelia geometry: orientation, interpolation, edges and validation verified")
    }
}
