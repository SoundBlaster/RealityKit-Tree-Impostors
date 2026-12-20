import SwiftUI
import RealityKit
#if os(iOS)
import UIKit.UIGestureRecognizerSubclass
#endif

private extension FlightKey {
    #if os(macOS)
    init?(event: NSEvent) {
        // Physical positions keep WASD usable with the Russian keyboard layout.
        switch event.keyCode {
        case 13: self = .w
        case 0: self = .a
        case 1: self = .s
        case 2: self = .d
        case 126: self = .up
        case 123: self = .left
        case 125: self = .down
        case 124: self = .right
        case 12: self = .q
        case 14: self = .e
        default: return nil
        }
    }
    #else
    init?(key: UIKey) {
        switch key.keyCode {
        case .keyboardW: self = .w
        case .keyboardA: self = .a
        case .keyboardS: self = .s
        case .keyboardD: self = .d
        case .keyboardUpArrow: self = .up
        case .keyboardLeftArrow: self = .left
        case .keyboardDownArrow: self = .down
        case .keyboardRightArrow: self = .right
        case .keyboardQ: self = .q
        case .keyboardE: self = .e
        default: return nil
        }
    }
    #endif
}

@MainActor
final class KareliaFlightInput {
    private let move: (SIMD3<Float>, Float) -> Void
    private var keys = Set<FlightKey>()
    private var lastTick = TimeInterval.zero
    fileprivate var fast = false

    init(move: @escaping (SIMD3<Float>, Float) -> Void) { self.move = move }

    fileprivate func press(_ key: FlightKey) {
        guard !keys.contains(key) else { return }
        if keys.isEmpty { lastTick = ProcessInfo.processInfo.systemUptime } else { tick() }
        keys.insert(key)
    }

    fileprivate func release(_ key: FlightKey) {
        guard keys.contains(key) else { return }
        tick()
        keys.remove(key)
        if keys.isEmpty { stop() }
    }

    func stop() {
        keys.removeAll()
        fast = false
    }

    /// The camera advances once per RealityKit update, including on a 120 Hz display.
    func tick() {
        guard !keys.isEmpty else { return }
        let now = ProcessInfo.processInfo.systemUptime
        let elapsed = Float(max(0, min(now - lastTick, 0.1)))
        lastTick = now
        let axes = FlightKey.axes(for: keys)
        if axes != .zero && elapsed > 0 { move(axes, elapsed * (fast ? 4 : 1)) }
    }
}

#if os(macOS)
struct KareliaRealityView: NSViewRepresentable {
    let view: ARView
    let keyboard: KareliaFlightInput
    let look: (CGSize) -> Void
    let travel: (CGPoint) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeNSView(context: Context) -> ARView { context.coordinator.install(); return view }
    func updateNSView(_ view: ARView, context: Context) {}
    static func dismantleNSView(_ view: ARView, coordinator: Coordinator) { coordinator.remove() }

    @MainActor final class Coordinator: NSObject {
        let viewport: KareliaRealityView
        private var monitor: Any?
        private lazy var doubleClick: NSClickGestureRecognizer = {
            let click = NSClickGestureRecognizer(target: self, action: #selector(travel(_:)))
            click.numberOfClicksRequired = 2
            return click
        }()

        @objc private func travel(_ click: NSClickGestureRecognizer) {
            guard click.state == .ended else { return }
            viewport.travel(click.location(in: viewport.view))
        }

        private lazy var drag = NSPanGestureRecognizer(target: self, action: #selector(pan(_:)))

        init(_ viewport: KareliaRealityView) { self.viewport = viewport }

        func install() {
            viewport.view.addGestureRecognizer(doubleClick)
            viewport.view.addGestureRecognizer(drag)
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp, .flagsChanged]) { [weak self] event in
                guard let self else { return event }
                return self.handle(event)
            }
            NotificationCenter.default.addObserver(self, selector: #selector(lostFocus(_:)),
                name: NSWindow.didResignKeyNotification, object: nil)
        }

        func remove() {
            viewport.keyboard.stop()
            if let monitor { NSEvent.removeMonitor(monitor) }
            viewport.view.removeGestureRecognizer(doubleClick)
            viewport.view.removeGestureRecognizer(drag)
            NotificationCenter.default.removeObserver(self)
        }

        private func handle(_ event: NSEvent) -> NSEvent? {
            guard let window = viewport.view.window, window.isKeyWindow, event.window === window,
                  window.attachedSheet == nil, !(window.firstResponder is NSTextView) else { return event }
            let input = viewport.keyboard
            if !event.modifierFlags.intersection([.command, .option, .control]).isEmpty {
                input.stop()
                return event
            }
            input.fast = event.modifierFlags.contains(.shift)
            guard event.type != .flagsChanged, let key = FlightKey(event: event) else { return event }
            if event.type == .keyDown { input.press(key) } else { input.release(key) }
            return nil
        }

        @objc private func lostFocus(_ note: Notification) {
            if note.object as? NSWindow === viewport.view.window { viewport.keyboard.stop() }
        }

        @objc private func pan(_ gesture: NSPanGestureRecognizer) {
            let delta = gesture.translation(in: nil)
            gesture.setTranslation(.zero, in: nil)
            if delta != .zero { viewport.look(CGSize(width: delta.x, height: -delta.y)) }
        }
    }
}
#else
/// One recognizer owns the touches across one-to-two-finger transitions, locking two-finger motion to pan or pinch.
private final class KareliaMapGesture: UIGestureRecognizer {
    var onMotion: ((KareliaTouchNavigation.Motion) -> Void)?
    private var contacts = Set<UITouch>()
    private var navigation = KareliaTouchNavigation()
    private var holdTimer: Timer?

    private func emit(_ motion: KareliaTouchNavigation.Motion?) {
        guard let motion else { return }
        state = state == .possible ? .began : .changed
        onMotion?(motion)
    }

    private func position(of touch: UITouch) -> SIMD2<Float> {
        let point = touch.location(in: view)
        return [Float(point.x), Float(point.y)]
    }

    private func sample(at time: TimeInterval) {
        guard let view else { return }
        let span = Float(min(view.bounds.width, view.bounds.height))
        let motion = navigation.sample(contacts.map(position(of:)), viewportSpan: span, at: time)
        if navigation.holdDeadline == nil { stopTimer() }
        emit(motion)
    }

    private func stopTimer() {
        holdTimer?.invalidate()
        holdTimer = nil
    }

    @objc private func hold(_ timer: Timer) {
        guard timer === holdTimer, let touch = contacts.first, view?.window != nil else { return }
        holdTimer = nil
        let motion = navigation.beginHold(at: position(of: touch))
        emit(motion)
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesBegan(touches, with: event)
        contacts.formUnion(touches)
        sample(at: event.timestamp)
        if let deadline = navigation.holdDeadline {
            let timer = Timer(timeInterval: max(0, deadline - ProcessInfo.processInfo.systemUptime),
                              target: self, selector: #selector(hold(_:)), userInfo: nil, repeats: false)
            holdTimer = timer
            RunLoop.main.add(timer, forMode: .common)
        }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesMoved(touches, with: event)
        sample(at: event.timestamp)
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesEnded(touches, with: event)
        sample(at: event.timestamp)
        contacts.subtract(touches)
        sample(at: event.timestamp)
        if contacts.isEmpty { state = state == .possible ? .failed : .ended }
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesCancelled(touches, with: event)
        cancelNavigation()
        state = state == .possible ? .failed : .cancelled
    }

    override func reset() {
        super.reset()
        cancelNavigation()
    }

    func cancelNavigation() {
        stopTimer()
        contacts.removeAll()
        if let motion = navigation.cancel() { onMotion?(motion) }
    }
}

final class KareliaKeyboardView: ARView {
    var flightInput: KareliaFlightInput?
    override var canBecomeFirstResponder: Bool { true }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil { becomeFirstResponder() } else { flightInput?.stop() }
    }

    override func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        if resigned { flightInput?.stop() }
        return resigned
    }

    private func unhandled(_ presses: Set<UIPress>, down: Bool) -> Set<UIPress> {
        guard let input = flightInput else { return presses }
        return presses.filter { press in
            guard let key = press.key else { return true }
            if !key.modifierFlags.intersection([.command, .alternate, .control]).isEmpty {
                input.stop()
                return true
            }
            guard let flightKey = FlightKey(key: key) else { return true }
            input.fast = key.modifierFlags.contains(.shift)
            if down { input.press(flightKey) } else { input.release(flightKey) }
            return false
        }
    }

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        let rest = unhandled(presses, down: true)
        if !rest.isEmpty { super.pressesBegan(rest, with: event) }
    }

    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        let rest = unhandled(presses, down: false)
        if !rest.isEmpty { super.pressesEnded(rest, with: event) }
    }

    override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        flightInput?.stop()
        super.pressesCancelled(presses, with: event)
    }
}

struct KareliaRealityView: UIViewRepresentable {
    let view: ARView
    let keyboard: KareliaFlightInput
    let look: (CGSize) -> Void
    let travel: (CGPoint) -> Void
    let move: (SIMD2<Float>, Float) -> Void
    let beginApproach: (CGPoint) -> Void
    let endApproach: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeUIView(context: Context) -> ARView {
        (view as? KareliaKeyboardView)?.flightInput = keyboard
        view.isMultipleTouchEnabled = true
        view.addGestureRecognizer(context.coordinator.navigation)
        return view
    }
    func updateUIView(_ view: ARView, context: Context) {}
    static func dismantleUIView(_ view: ARView, coordinator: Coordinator) {
        coordinator.viewport.keyboard.stop()
        coordinator.navigation.cancelNavigation()
        view.removeGestureRecognizer(coordinator.navigation)
        (view as? KareliaKeyboardView)?.flightInput = nil
    }

    @MainActor final class Coordinator: NSObject {
        let viewport: KareliaRealityView

        fileprivate lazy var navigation: KareliaMapGesture = {
            let gesture = KareliaMapGesture(target: nil, action: nil)
            gesture.onMotion = { [weak self] motion in
                guard let self else { return }
                if !viewport.view.isFirstResponder { viewport.view.becomeFirstResponder() }
                switch motion {
                case .travel(let point):
                    viewport.travel(CGPoint(x: CGFloat(point.x), y: CGFloat(point.y)))
                case .beginApproach(let point):
                    viewport.beginApproach(CGPoint(x: CGFloat(point.x), y: CGFloat(point.y)))
                case .endApproach:
                    viewport.endApproach()
                case .look(let delta):
                    viewport.look(CGSize(width: CGFloat(delta.x), height: CGFloat(delta.y)))
                case .move(let pan, let rangeFactor):
                    viewport.move(pan, rangeFactor)
                }
            }
            return gesture
        }()

        init(_ viewport: KareliaRealityView) { self.viewport = viewport }
    }
}
#endif
