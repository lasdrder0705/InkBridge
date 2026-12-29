import SwiftUI
import UIKit

/// Distances here are in points, relative to the centre of the wheel.
enum IBRadialTarget {
    case width, history

    static let widthTravel: CGFloat = 132
    var hold: TimeInterval { self == .width ? 0.18 : 0.35 }
    var diameter: CGFloat { self == .width ? IBLayout.radialCenter : 48 }
    var offset: CGFloat { self == .width ? 0 : -IBLayout.radialOrbit / sqrt(2) }
}

enum IBHistoryDirection: Int {
    case undo = -1, redo = 1
}

struct IBHistoryDial {
    static let step = CGFloat.pi / 12
    private(set) var angle: CGFloat
    private var previous: CGFloat?
    private var remainder: CGFloat = 0
    private(set) var position = 0
    private(set) var lastDirection: IBHistoryDirection?
    private(set) var limit: IBHistoryDirection?

    init(at p: CGPoint) {
        angle = atan2(p.y, p.x)
        previous = angle
    }

    /// A radial cut through the middle has no direction. Reacquire the contact
    /// before counting again, including when the tip returns from outside the dial.
    mutating func move(to p: CGPoint, perform: (IBHistoryDirection) -> Bool) {
        guard (36...150).contains(hypot(p.x, p.y)) else {
            previous = nil
            remainder = 0
            return
        }
        angle = atan2(p.y, p.x)
        defer { previous = angle }
        guard let previous else { return }
        let delta = atan2(sin(angle - previous), cos(angle - previous))
        guard abs(delta) < .pi * 0.65 else { remainder = 0; return }
        if let limit {
            guard CGFloat(limit.rawValue) * delta < 0 else { return }
            self.limit = nil
        }
        remainder += delta
        while abs(remainder) + 0.000001 >= Self.step {
            let direction: IBHistoryDirection = remainder < 0 ? .undo : .redo
            guard perform(direction) else {
                // Do not build up turns at an empty end of the history.
                limit = direction
                remainder = 0
                return
            }
            position += direction.rawValue
            lastDirection = direction
            remainder -= CGFloat(direction.rawValue) * Self.step
        }
    }
}

enum IBRadialReadout {
    case width(Double)
    case history(IBHistoryDial)
}

struct IBRadialInput: UIViewRepresentable {
    let target: IBRadialTarget
    var lineWidth: Double
    var onReadout: (IBRadialReadout?) -> Void
    var onWidth: (Double) -> Void
    var onStep: (IBHistoryDirection) -> Bool
    var onTap: () -> Void
    var onFlick: (CGPoint, Bool) -> Void
    var enabled: Bool

    func makeUIView(context: Context) -> IBRadialTouchView { IBRadialTouchView(input: self) }
    func updateUIView(_ view: IBRadialTouchView, context: Context) { view.input = self }
    static func dismantleUIView(_ uiView: IBRadialTouchView, coordinator: ()) { uiView.abandon() }
}

/// Separate touch surfaces keep the original contact when the wheel switches to
/// a meter. The other six sectors and the colour swatches still use normal buttons.
final class IBRadialTouchView: UIView {
    var input: IBRadialInput
    private weak var finger: UITouch?
    private var timer: Timer?
    private enum Phase { case idle, waiting, picking, width, history }
    private var phase: Phase = .idle
    private var start = CGPoint.zero
    private var last = CGPoint.zero
    private var widthProgress: CGFloat = 0
    private var draft: Double = 0
    private var dial: IBHistoryDial?

    init(input: IBRadialInput) {
        self.input = input
        super.init(frame: .zero)
        isMultipleTouchEnabled = false
        isExclusiveTouch = true
        backgroundColor = .clear
        isAccessibilityElement = false
    }

    required init?(coder: NSCoder) { fatalError() }

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        input.enabled && hypot(point.x - bounds.midX, point.y - bounds.midY) <= input.target.diameter * 0.5
    }

    private func relative(_ touch: UITouch) -> CGPoint {
        let point = touch.preciseLocation(in: self)
        return CGPoint(x: point.x - bounds.midX + input.target.offset,
                       y: point.y - bounds.midY + input.target.offset)
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard finger == nil, let touch = touches.first else { return }
        finger = touch
        begin(at: relative(touch))
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let finger, touches.contains(finger) else { return }
        for sample in event?.coalescedTouches(for: finger) ?? [finger] {
            move(to: relative(sample))
        }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let finger, touches.contains(finger) else { return }
        end(at: relative(finger))
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) { cancel() }

    func begin(at p: CGPoint) {
        guard input.enabled, phase == .idle else { return }
        start = p
        last = p
        phase = .waiting
        let timer = Timer(fire: Date(timeIntervalSinceNow: input.target.hold), interval: 0, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.activate() }
        }
        self.timer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func activate() {
        guard phase == .waiting else { return }
        timer?.invalidate()
        timer = nil
        if input.target == .width {
            phase = .width
            draft = input.lineWidth
            widthProgress = PencilStrokeWidthMetrics.sliderValue(forWidth: CGFloat(draft))
            input.onReadout(.width(draft))
        } else {
            phase = .history
            let dial = IBHistoryDial(at: last)
            self.dial = dial
            input.onReadout(.history(dial))
        }
    }

    func move(to p: CGPoint) {
        if phase == .waiting {
            let dx = abs(p.x - start.x), dy = abs(p.y - start.y)
            if input.target == .width, dy >= 4, dy >= dx {
                activate()
                last = start
            } else if hypot(dx, dy) >= (input.target == .width ? 8 : 12) {
                timer?.invalidate()
                timer = nil
                phase = .picking
            }
        }
        defer { last = p }
        switch phase {
        case .width:
            guard last.y != p.y else { return }
            widthProgress = min(1, max(0, widthProgress + (last.y - p.y) / IBRadialTarget.widthTravel))
            let width = PencilStrokeWidthMetrics.width(forSliderValue: widthProgress)
            let rounded = (Double(width) * 10).rounded() / 10
            if draft != rounded {
                draft = rounded
                input.onReadout(.width(rounded))
            }
        case .history:
            guard var next = dial else { return }
            next.move(to: p, perform: input.onStep)
            dial = next
            input.onReadout(.history(next))
        case .picking: input.onFlick(p, false)
        case .idle, .waiting: break
        }
    }

    func end(at p: CGPoint) {
        guard phase != .idle else { return }
        move(to: p)
        let completed = phase
        abandon()
        switch completed {
        case .waiting: input.onTap()
        case .picking: input.onFlick(p, true)
        case .width:
            if draft != input.lineWidth { input.onWidth(draft) }
            input.onReadout(nil)
        case .history: input.onReadout(nil)
        case .idle: break
        }
    }

    func cancel() {
        guard phase != .idle else { return }
        abandon()
        input.onReadout(nil)
    }

    func abandon() {
        timer?.invalidate()
        timer = nil
        finger = nil
        phase = .idle
        dial = nil
    }
}
