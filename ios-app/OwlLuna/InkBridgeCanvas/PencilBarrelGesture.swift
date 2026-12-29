import UIKit
import InkBridgeKit

/// 捏下立即借用橡皮。用笔尖是否接触画布区分擦除和普通轻捏，不设时间门槛。
@MainActor
final class PencilBarrelGesture: NSObject {
    enum Event: Equatable { case beginErasing, endErasing, shortSqueeze }
    typealias Handler = @MainActor (Event, CGPoint?) -> Void

    private var handler: Handler?
    private var location: CGPoint?
    private var shortSqueezeOnRelease = false
    private var ignoreRelease = false
    private(set) var isErasing = false

    override init() {
        super.init()
        NotificationCenter.default.addObserver(self, selector: #selector(willResignActive(_:)),
                                               name: UIApplication.willResignActiveNotification, object: nil)
    }

    func handle(_ phase: UIPencilInteraction.Phase, preferences: PencilGesturePreferences,
                location: CGPoint?, onEvent: @escaping Handler) {
        switch phase {
        case .began:
            cancel()
            ignoreRelease = false
            handler = onEvent
            self.location = location
            let dedicatedEraser = preferences.effectiveSqueezeAction == .switchToEraser
            shortSqueezeOnRelease = !dedicatedEraser
            if preferences.holdToEraseEnabled || dedicatedEraser {
                isErasing = true
                onEvent(.beginErasing, location)
            }
        case .changed:
            if let location, handler != nil { self.location = location }
        case .ended:
            if ignoreRelease { ignoreRelease = false; return }
            // UIKit 离散事件也可能只送达 ended。
            let quick = handler == nil || shortSqueezeOnRelease
            let point = location ?? self.location
            finish(at: point)
            if quick { onEvent(.shortSqueeze, point) }
        case .cancelled:
            cancel()
        @unknown default:
            cancel()
        }
    }

    func noteContact() {
        if isErasing { shortSqueezeOnRelease = false }
    }

    @objc private func willResignActive(_ notification: Notification) { cancel() }

    func cancel() {
        if handler != nil { ignoreRelease = true }
        finish(at: location)
    }

    private func finish(at point: CGPoint?) {
        let end = isErasing ? handler : nil
        handler = nil
        location = nil
        shortSqueezeOnRelease = false
        isErasing = false
        end?(.endErasing, point)
    }
}
