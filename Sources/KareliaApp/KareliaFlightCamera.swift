import Foundation
import simd

/// Eye position in terrain metres (+X east, +Y up, +Z south).
struct KareliaFlightCamera {
    private(set) var eye: SIMD3<Float>
    private var yaw: Float
    private var pitch: Float
    private static let pitchLimit = Float.pi * 89 / 180

    init(eye: SIMD3<Float>, direction: SIMD3<Float>) {
        self.eye = eye
        yaw = atan2(direction.x, -direction.z)
        pitch = atan2(direction.y, hypot(direction.x, direction.z))
        turn(yaw: 0, pitch: 0)
    }

    var forward: SIMD3<Float> {
        [sin(yaw) * cos(pitch), sin(pitch), -cos(yaw) * cos(pitch)]
    }

    mutating func turn(yaw deltaYaw: Float, pitch deltaPitch: Float) {
        yaw = (yaw + deltaYaw).remainder(dividingBy: 2 * .pi)
        pitch = min(Self.pitchLimit, max(-Self.pitchLimit, pitch + deltaPitch))
    }

    /// Input axes are strafe right, lift vertically and travel along the view ray.
    mutating func advance(input: SIMD3<Float>, meters: Float) {
        let right = SIMD3<Float>(cos(yaw), 0, sin(yaw))
        let movement = right * input.x + SIMD3(0, input.y, 0) + forward * input.z
        eye += movement / max(1, simd_length(movement)) * meters
    }

    mutating func clearGround(at elevation: Float) {
        eye.y = max(eye.y, elevation + 1.7)
    }

    /// Dolly towards a fixed terrain hit, preserving the orientation and slowing near the ground.
    mutating func approach(_ target: SIMD3<Float>, seconds: Float, terrain: KareliaHeightField) {
        guard seconds.isFinite, seconds > 0 else { return }
        let edge = terrain.extentMeters / 2
        let destination = SIMD3(simd_clamp(target.x, -edge, edge), target.y,
                                simd_clamp(target.z, -edge, edge))
        // Cover the same fraction of the remaining ray at any display rate.
        // Bound a single advance if rendering stalls or resumes after an interruption.
        let fraction = -expm1(-1.2 * min(seconds, 0.1))
        eye += (destination - eye) * fraction
        clearGround(at: terrain.elevation(east: eye.x, south: eye.z))
    }

    /// Pan in metres at the current viewing scale. A pinch dollies along the view ray.
    mutating func moveByTouch(pan: SIMD2<Float>, rangeFactor: Float, ground: Float) {
        let range = min(240_000, max(4, (eye.y - ground) / max(0.35, -forward.y)))
        let right = SIMD3<Float>(cos(yaw), 0, sin(yaw))
        eye += (right * pan.x + SIMD3(0, pan.y, 0) + forward * (1 - rangeFactor)) * range
    }
}

/// A one-finger sequence selects one action. Changes in contact count reset the motion baseline.
struct KareliaTouchNavigation {
    enum Motion: Equatable {
        case travel(SIMD2<Float>)
        case beginApproach(SIMD2<Float>)
        case endApproach
        case look(SIMD2<Float>)
        case move(pan: SIMD2<Float>, rangeFactor: Float)
    }

    private enum TwoFingerMode { case pan, pinch }
    private var twoFingerMode: TwoFingerMode?
    private var previous: [SIMD2<Float>] = []
    private var moving = false
    private(set) var holdDeadline: TimeInterval?
    private var holding = false

    mutating func beginHold(at point: SIMD2<Float>) -> Motion? {
        guard holdDeadline != nil else { return nil }
        holdDeadline = nil
        holding = true
        return .beginApproach(point)
    }

    mutating func cancel() -> Motion? {
        let motion: Motion? = holding ? .endApproach : nil
        self = Self()
        return motion
    }

    mutating func sample(_ points: [SIMD2<Float>], viewportSpan: Float, at time: TimeInterval) -> Motion? {
        if points.count != previous.count {
            let motion: Motion?
            if holding {
                motion = .endApproach
            } else if points.isEmpty, let deadline = holdDeadline, time < deadline, let origin = previous.first {
                motion = .travel(origin)
            } else {
                motion = nil
            }
            holdDeadline = previous.isEmpty && points.count == 1 ? time + 0.33 : nil
            holding = false
            previous = points
            twoFingerMode = nil
            moving = false
            return motion
        }
        guard !holding, (1...2).contains(points.count), viewportSpan > 0 else { return nil }
        let first = points[0] - previous[0]
        let motion: Motion
        if points.count == 1 {
            guard simd_length(first) > (moving ? 0 : 9) else { return nil }
            holdDeadline = nil
            motion = .look(first)
        } else {
            let shift = (first + (points[1] - previous[1])) / 2
            // A minimum span also keeps crossing fingertips from producing a zoom spike.
            let oldSpan = max(16, simd_distance(previous[0], previous[1]))
            let newSpan = max(16, simd_distance(points[0], points[1]))
            if twoFingerMode == nil {
                let translation = simd_length(shift)
                let separation = abs(newSpan - oldSpan)
                guard max(translation, separation) > 6 else { return nil }
                twoFingerMode = separation >= translation ? .pinch : .pan
            }
            if twoFingerMode == .pinch {
                guard oldSpan != newSpan else { return nil }
                motion = .move(pan: .zero, rangeFactor: oldSpan / newSpan)
            } else {
                guard shift != .zero else { return nil }
                motion = .move(pan: SIMD2(shift.x, -shift.y) / viewportSpan, rangeFactor: 1)
            }
        }
        moving = true
        previous = points
        return motion
    }
}

/// A close oblique view of a terrain point, ending in the same freely movable camera.
struct KareliaPointFlight {
    let duration: TimeInterval
    private let start: KareliaFlightCamera
    private let target: SIMD3<Float>
    private let arrival: SIMD3<Float>
    private let startRange: Float, endRange: Float

    init?(from start: KareliaFlightCamera, to target: SIMD3<Float>, terrain: KareliaHeightField) {
        let offset = start.eye - target, range = simd_length(offset)
        guard range.isFinite && range > 1 else { return nil }
        let horizontal = SIMD2(offset.x, offset.z)
        let fallback = -SIMD2(start.forward.x, start.forward.z)
        let bearing = simd_normalize(simd_length(horizontal) > 0.01 ? horizontal : fallback)
        let pitch = simd_clamp(atan2(offset.y, simd_length(horizontal)), .pi / 6, .pi / 2.5)
        let standoff = min(60, range * 0.35)
        var end = target + SIMD3(bearing.x * cos(pitch), sin(pitch), bearing.y * cos(pitch)) * standoff
        let edge = terrain.extentMeters / 2
        end.x = simd_clamp(end.x, -edge, edge)
        end.z = simd_clamp(end.z, -edge, edge)
        end.y = max(end.y, terrain.elevation(east: end.x, south: end.z) + 1.7)
        self.start = start
        self.target = target
        arrival = end
        startRange = range
        endRange = simd_distance(end, target)
        duration = min(2, 0.20 + 0.25 * log1p(Double(simd_distance(start.eye, end)) / 35))
    }

    func pose(at elapsed: TimeInterval, terrain: KareliaHeightField) -> KareliaFlightCamera {
        guard elapsed > 0 else { return start }
        let time = Float(min(1, elapsed / duration))
        let eased = time * time * (3 - 2 * time)
        var eye = arrival
        if time < 1 {
            // Logarithmic zoom preserves visible motion near the destination even
            // on a descent spanning the whole map.
            let range = startRange * pow(endRange / startRange, eased)
            let bearing = simd_mix((start.eye - target) / startRange, (arrival - target) / endRange,
                                   SIMD3(repeating: eased))
            eye = target + simd_normalize(bearing) * range
        }
        eye.y = max(eye.y, terrain.elevation(east: eye.x, south: eye.z) + 1.7)
        let focus = min(1, time * 2)
        let turn = focus * focus * (3 - 2 * focus)
        let aim = simd_mix(start.forward, simd_normalize(target - eye), SIMD3(repeating: turn))
        return KareliaFlightCamera(eye: eye, direction: aim)
    }
}

/// Consume every point of actual drag, even when the display and input have different cadences.
struct KareliaLookInput {
    private var pending = SIMD2<Float>.zero
    private var lastEvent: TimeInterval?
    private var remainingTime: TimeInterval = 0

    mutating func add(_ delta: SIMD2<Float>, at time: TimeInterval) {
        let interval = lastEvent.map { time - $0 } ?? 0
        let sameDrag = interval > 0 && interval < 0.08
        // A fast mouse drains on the next frame. Share slower samples over their
        // observed interval, with a bounded tail after the last real event.
        remainingTime = sameDrag ? min(interval, 1.0 / 45) : 1.0 / 60
        pending += delta
        lastEvent = time
    }

    mutating func take(frameDuration: TimeInterval) -> SIMD2<Float> {
        guard pending != .zero && frameDuration > 0 else { return .zero }
        if frameDuration + 0.000_001 >= remainingTime {
            defer { pending = .zero; remainingTime = 0 }
            return pending
        }
        let delta = pending * Float(frameDuration / remainingTime)
        remainingTime -= frameDuration
        pending -= delta
        return delta
    }
}

enum FlightKey: Hashable {
    case w, a, s, d, up, left, down, right, q, e

    static func axes(for keys: Set<Self>) -> SIMD3<Float> {
        func held(_ first: FlightKey, _ alias: FlightKey? = nil) -> Float {
            (keys.contains(first) || alias.map(keys.contains) == true) ? 1 : 0
        }
        return SIMD3(held(.d, .right) - held(.a, .left),
                     held(.e) - held(.q), held(.w, .up) - held(.s, .down))
    }
}

/// Shares the renderer's elapsed frame time. The material only changes on pause/resume.
struct KareliaWaveClock {
    private var elapsed: TimeInterval = 0
    private var pausedDuration: TimeInterval = 0
    private var pauseStart: TimeInterval?

    var isPaused: Bool { pauseStart != nil }
    var shaderTime: Float {
        if let pauseStart { return -1 - Float(pauseStart - pausedDuration) }
        return Float(pausedDuration)
    }

    mutating func advance(by delta: TimeInterval) { elapsed += delta }

    mutating func setMoving(_ moving: Bool) {
        if moving && pauseStart == nil {
            pauseStart = elapsed
        } else if !moving, let start = pauseStart {
            pausedDuration += elapsed - start
            pauseStart = nil
        }
    }
}
