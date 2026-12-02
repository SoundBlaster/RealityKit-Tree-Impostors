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
