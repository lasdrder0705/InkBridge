import CoreGraphics
import InkBridgeKit
import Observation
import QuartzCore
import UIKit

// MARK: - Apple Pencil Pro 悬停实时姿态

/// Apple Pencil / Pencil Pro 悬停时的完整空间姿态（120Hz 刷新，驱动悬停笔尖与扁平切角投影预览）。
struct PencilHoverState: Hashable, Sendable {
    var isHovering: Bool
    var location: CGPoint
    var altitudeAngle: CGFloat
    var azimuthAngle: CGFloat
    var rollAngle: CGFloat
    var zOffset: CGFloat
    var timestamp: CFTimeInterval

    static let inactive = PencilHoverState(
        isHovering: false,
        location: .zero,
        altitudeAngle: .pi / 2,
        azimuthAngle: 0,
        rollAngle: 0,
        zOffset: 0,
        timestamp: 0
    )
}

// MARK: - 压感灵敏度曲线（与设置页 `inkbridge.ui.pressureCurve.v1` 1:1 对齐）

/// Apple Pencil 原生压感映射曲线模式。
enum CanvasPressureCurve: String, Codable, Hashable, Sendable, CaseIterable {
    case standard
    case gentle
    case sensitive
    case off

    private static func smoothstep(_ t: CGFloat) -> CGFloat {
        let c = min(max(t, 0), 1)
        return c * c * (3.0 - 2.0 * c)
    }

    /// 校准 Notability 饱满手感 S 型压感映射曲线（常用写作力 `f ≈ 0.18–0.22` 稳落 `1.0x`，轻快运笔自然收锋绝不细成毛线）。
    func widthMultiplier(forNormalizedForce force: CGFloat) -> CGFloat {
        let f = min(max(force, 0), 1)
        switch self {
        case .standard:
            let u = min(max((f - 0.012) / (0.44 - 0.012), 0), 1)
            let s = Self.smoothstep(pow(u, 0.72))
            return 0.68 + (1.28 - 0.68) * s
        case .gentle:
            let u = min(max((f - 0.012) / (0.40 - 0.012), 0), 1)
            let s = Self.smoothstep(pow(u, 0.68))
            return 0.82 + (1.16 - 0.82) * s
        case .sensitive:
            let u = min(max((f - 0.012) / (0.50 - 0.012), 0), 1)
            let s = Self.smoothstep(pow(u, 0.78))
            return 0.48 + (1.42 - 0.48) * s
        case .off:
            return 1.0
        }
    }
}

// MARK: - 笔宽连续调节工具（0.3pt ~ 36pt）

/// 连续笔宽调节范围与非线性滑块曲线（让 0.3pt ~ 6pt 精细书写区间拥有充裕操作行程）。
enum PencilStrokeWidthMetrics {
    static let minWidth: CGFloat = 0.3
    static let maxWidth: CGFloat = 36.0

    static func clamped(_ width: CGFloat) -> CGFloat {
        min(max(width, minWidth), maxWidth)
    }

    /// 滑块位置 `0.0 ... 1.0` -> 实际线宽 `0.3pt ... 36.0pt`。
    static func width(forSliderValue fraction: CGFloat) -> CGFloat {
        let t = min(max(fraction, 0), 1)
        return minWidth + (maxWidth - minWidth) * t * t
    }

    /// 实际线宽 `0.3pt ... 36.0pt` -> 滑块位置 `0.0 ... 1.0`。
    static func sliderValue(forWidth width: CGFloat) -> CGFloat {
        let clampedValue = clamped(width)
        let normalized = (clampedValue - minWidth) / (maxWidth - minWidth)
        return sqrt(max(normalized, 0))
    }
}

// MARK: - 轻捏 / 双击自定义动作扩展

/// 轻捏（Squeeze）快捷预设枚举（与 `PencilGesturePreferences.squeezeAction` 保持双向同步）。
enum PencilSqueezeCustomMapping: String, Codable, Hashable, Sendable, CaseIterable {
    case radialPalette
    case followSystem
    case temporaryEraser
    case switchToPreviousTool
    case laserPointer
    case toggleTape
    case triggerAINow
    case undo
    case redo
    case disabled

    var displayName: String {
        switch self {
        case .radialPalette: return "环形工具盘"
        case .followSystem: return "跟随系统设置"
        case .temporaryEraser: return "临时橡皮（松开恢复）"
        case .switchToPreviousTool: return "切换上个工具"
        case .laserPointer: return "激光笔"
        case .toggleTape: return "记忆胶带"
        case .triggerAINow: return "立即触发 AI 发送"
        case .undo: return "撤销"
        case .redo: return "重做"
        case .disabled: return "关闭"
        }
    }

    init(action: PencilGestureAction) {
        switch action {
        case .followSystem: self = .followSystem
        case .showRadialPalette: self = .radialPalette
        case .switchToEraser: self = .temporaryEraser
        case .switchToPreviousTool: self = .switchToPreviousTool
        case .toggleLaserPointer: self = .laserPointer
        case .toggleTape: self = .toggleTape
        case .toggleAIAssistant: self = .triggerAINow
        case .undo: self = .undo
        case .redo: self = .redo
        case .disabled: self = .disabled
        }
    }

    var gestureAction: PencilGestureAction {
        switch self {
        case .radialPalette: return .showRadialPalette
        case .followSystem: return .followSystem
        case .temporaryEraser: return .switchToEraser
        case .switchToPreviousTool: return .switchToPreviousTool
        case .laserPointer: return .toggleLaserPointer
        case .toggleTape: return .toggleTape
        case .triggerAINow: return .toggleAIAssistant
        case .undo: return .undo
        case .redo: return .redo
        case .disabled: return .disabled
        }
    }
}

/// 硬件交互解析后交给画布执行的最终动作。
enum PencilProResolvedAction: Hashable, Sendable {
    case showRadialPalette(at: CGPoint?)
    case showBlankContextMenu(at: CGPoint)
    case toggleEraser
    case beginTemporaryEraser
    case endTemporaryEraser
    case switchToPreviousTool
    case toggleLaserPointer
    case toggleTape
    case toggleAIAssistant
    case triggerAINow
    case showColorPalette(at: CGPoint?)
    case showInkAttributes(at: CGPoint?)
    case undo
    case redo
    case none
}

// MARK: - PencilProHardwareController

/// Apple Pencil Pro 全硬件接口控制器（以 `preferences` 为单一事实源，自动监听设置变更通知实时生效）：
/// - `UIPencilInteraction` + `UIPencilInteractionDelegate`（Squeeze 轻捏 + Double-Tap 双击 + `hoverPose?.location`）
/// - `UIHoverGestureRecognizer`（实时悬停坐标、`altitudeAngle`、`azimuthAngle`、`rollAngle`、`zOffset`）
/// - `UICanvasFeedbackGenerator`（图形吸附 `pathCompleted(at:)`、角度对齐 `alignmentOccurred(at:)`、轻捏触觉回馈）
/// - 原生 `UIColorPickerViewController` 桥接（含光谱、滑块与屏幕吸管）
@MainActor
@Observable
final class PencilProHardwareController: NSObject, UIPencilInteractionDelegate, UIColorPickerViewControllerDelegate, UIGestureRecognizerDelegate {

    // MARK: 持久化键（与 InkBridgePreferencesStore 严格共享）

    static let preferencesDefaultsKey = "inkbridge.pencil.preferences.v1"
    static let squeezeMappingDefaultsKey = "inkbridge.pencil.squeezeMapping.v1"
    static let pressureCurveDefaultsKey = "inkbridge.ui.pressureCurve.v1"
    static let inkStabilizationDefaultsKey = "inkbridge.ui.inkStabilization.v1"
    private static let settingsChangedNotification = Notification.Name("inkbridge.ui.pencilSettingsChanged")

    // MARK: 可观察硬件与偏好状态

    /// 120Hz 悬停姿态不进入 SwiftUI `@Observable` 追踪图，杜绝每帧悬停触发整棵 SwiftUI 视图树重算。
    @ObservationIgnored private(set) var hoverState: PencilHoverState = .inactive
    private(set) var isSqueezeActive: Bool = false
    private(set) var lastSqueezeLocation: CGPoint?
    private(set) var isColorPickerPresented: Bool = false

    /// 通用 Pencil 手势偏好单一事实源（与 `InkBridgeKit.PencilGesturePreferences` 及设置页实时双向同步）。
    var preferences: PencilGesturePreferences {
        didSet {
            guard preferences != oldValue else { return }
            persistPreferences()
            if !isSyncingMapping {
                isSyncingMapping = true
                squeezeMapping = preferences.followSystemSettings
                    ? .followSystem
                    : PencilSqueezeCustomMapping(action: preferences.squeezeAction)
                isSyncingMapping = false
            }
            onPreferencesChanged?(preferences, pressureCurveMode)
        }
    }

    /// 压感灵敏度曲线模式（与设置页 `inkbridge.ui.pressureCurve.v1` 实时同步）。
    var pressureCurveMode: CanvasPressureCurve {
        didSet {
            guard pressureCurveMode != oldValue else { return }
            UserDefaults.standard.set(pressureCurveMode.rawValue, forKey: Self.pressureCurveDefaultsKey)
            onPreferencesChanged?(preferences, pressureCurveMode)
        }
    }

    /// 笔迹实时稳笔防抖系数（`0.0 ... 1.0`，默认 `0.24`，与设置页及快捷条 `inkbridge.ui.inkStabilization.v1` 双向同步）。
    var inkStabilization: Double {
        didSet {
            let clamped = min(max(inkStabilization, 0.0), 1.0)
            if inkStabilization != clamped {
                inkStabilization = clamped
                return
            }
            guard abs(inkStabilization - oldValue) > 0.0001 else { return }
            UserDefaults.standard.set(inkStabilization, forKey: Self.inkStabilizationDefaultsKey)
            onPreferencesChanged?(preferences, pressureCurveMode)
        }
    }

    /// Apple Pencil Pro 轻捏动作便捷属性（双向绑定至 `preferences.squeezeAction`）。
    var squeezeMapping: PencilSqueezeCustomMapping {
        didSet {
            guard squeezeMapping != oldValue else { return }
            UserDefaults.standard.set(squeezeMapping.rawValue, forKey: Self.squeezeMappingDefaultsKey)
            guard !isSyncingMapping else { return }
            isSyncingMapping = true
            var updated = preferences
            updated.squeezeAction = squeezeMapping.gestureAction
            if squeezeMapping != .followSystem {
                updated.followSystemSettings = false
            }
            preferences = updated
            isSyncingMapping = false
        }
    }

    /// 系统当前首选轻捏动作（实时反映 iPadOS 系统设置）。
    var systemPreferredSqueezeAction: UIPencilPreferredAction {
        if #available(iOS 17.5, *) {
            return UIPencilInteraction.preferredSqueezeAction
        }
        return .ignore
    }

    /// 系统当前首选双击动作（实时反映 iPadOS 系统设置）。
    var systemPreferredTapAction: UIPencilPreferredAction {
        UIPencilInteraction.preferredTapAction
    }

    // MARK: 动作回调（供 HTMLCoursewareViewController / ios-ui 订阅）

    @ObservationIgnored var onAction: ((PencilProResolvedAction) -> Void)?
    @ObservationIgnored var onHoverChanged: ((PencilHoverState) -> Void)?
    @ObservationIgnored var onPreferencesChanged: ((PencilGesturePreferences, CanvasPressureCurve) -> Void)?

    // MARK: 内部 UIKit 硬件对象

    @ObservationIgnored private weak var hostView: UIView?
    @ObservationIgnored private var pencilInteraction: UIPencilInteraction?
    @ObservationIgnored private var hoverRecognizer: UIHoverGestureRecognizer?
    @ObservationIgnored private var canvasFeedbackStorage: AnyObject?
    @ObservationIgnored private let fallbackSelectionHaptic = UISelectionFeedbackGenerator()
    @ObservationIgnored private let fallbackImpactHaptic = UIImpactFeedbackGenerator(style: .light)

    @ObservationIgnored private var activeColorChangeHandler: ((UIColor) -> Void)?
    @ObservationIgnored private var activeColorDismissHandler: (() -> Void)?
    @ObservationIgnored private let barrelGesture = PencilBarrelGesture()
    @ObservationIgnored private var isSyncingMapping: Bool = false
    @ObservationIgnored nonisolated(unsafe) private var settingsObserver: NSObjectProtocol?

    override init() {
        let savedPrefs = Self.loadPreferencesFromDefaults()
        let savedCurve = Self.loadPressureCurveFromDefaults()
        let savedStabilization = Self.loadInkStabilizationFromDefaults()
        let derivedSqueeze: PencilSqueezeCustomMapping = savedPrefs.followSystemSettings
            ? .followSystem
            : PencilSqueezeCustomMapping(action: savedPrefs.squeezeAction)

        self.preferences = savedPrefs
        self.pressureCurveMode = savedCurve
        self.inkStabilization = savedStabilization
        self.squeezeMapping = derivedSqueeze
        super.init()

        // 实时监听设置页变更通知，确保任意实例在设置变更后毫秒级生效
        settingsObserver = NotificationCenter.default.addObserver(
            forName: Self.settingsChangedNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.reloadSettingsFromDefaults()
            }
        }
    }

    deinit {
        if let token = settingsObserver {
            NotificationCenter.default.removeObserver(token)
        }
    }

    /// 从持久化仓库重新加载最新手势偏好、压感曲线与稳笔系数（并通知画布同步刷新）。
    func reloadSettingsFromDefaults() {
        let latestPrefs = Self.loadPreferencesFromDefaults()
        let latestCurve = Self.loadPressureCurveFromDefaults()
        let latestStabilization = Self.loadInkStabilizationFromDefaults()
        var didChange = false
        if preferences != latestPrefs {
            barrelGesture.cancel()
            preferences = latestPrefs
            didChange = true
        }
        if pressureCurveMode != latestCurve {
            pressureCurveMode = latestCurve
            didChange = true
        }
        if abs(inkStabilization - latestStabilization) > 0.0001 {
            inkStabilization = latestStabilization
            didChange = true
        }
        if !didChange {
            onPreferencesChanged?(preferences, pressureCurveMode)
        }
    }

    private static func loadPreferencesFromDefaults() -> PencilGesturePreferences {
        if let data = UserDefaults.standard.data(forKey: Self.preferencesDefaultsKey),
           let decoded = try? JSONDecoder().decode(PencilGesturePreferences.self, from: data) {
            return decoded
        }
        return PencilGesturePreferences()
    }

    private static func loadPressureCurveFromDefaults() -> CanvasPressureCurve {
        UserDefaults.standard.string(forKey: Self.pressureCurveDefaultsKey)
            .flatMap(CanvasPressureCurve.init(rawValue:)) ?? .standard
    }

    private static func loadInkStabilizationFromDefaults() -> Double {
        guard let raw = UserDefaults.standard.object(forKey: Self.inkStabilizationDefaultsKey) as? NSNumber else {
            return 0.24
        }
        return min(max(raw.doubleValue, 0.0), 1.0)
    }

    // MARK: - 宿主视图挂载与卸载

    /// 将 `UIPencilInteraction`、`UIHoverGestureRecognizer` 与 `UICanvasFeedbackGenerator` 挂载到目标画布视图。
    func attach(to view: UIView) {
        if hostView === view { return }
        detach()
        hostView = view

        let interaction = UIPencilInteraction(delegate: self)
        interaction.isEnabled = true
        view.addInteraction(interaction)
        pencilInteraction = interaction

        // iPadOS 上 UIHoverGestureRecognizer 不可设 allowedTouchTypes = [.pencil]，否则 Apple Pencil 悬停事件可能被拦截而不触发
        let hover = UIHoverGestureRecognizer(target: self, action: #selector(handleHover(_:)))
        hover.delegate = self
        view.addGestureRecognizer(hover)
        hoverRecognizer = hover

        if #available(iOS 17.5, *) {
            let feedback = UICanvasFeedbackGenerator(view: view)
            feedback.prepare()
            canvasFeedbackStorage = feedback
        } else {
            fallbackSelectionHaptic.prepare()
            fallbackImpactHaptic.prepare()
        }
    }

    /// 从当前宿主视图安全卸载全部交互与手势。
    func detach() {
        barrelGesture.cancel()
        if let view = hostView {
            if let interaction = pencilInteraction {
                view.removeInteraction(interaction)
            }
            if let hover = hoverRecognizer {
                view.removeGestureRecognizer(hover)
            }
        }
        pencilInteraction = nil
        hoverRecognizer = nil
        canvasFeedbackStorage = nil
        hostView = nil
        hoverState = .inactive
        isSqueezeActive = false
    }

    // MARK: - UICanvasFeedbackGenerator 细腻触觉反馈

    /// 停顿图形吸附完成触觉反馈（`UICanvasFeedbackGenerator.pathCompleted(at:)`）。
    func notifyPathCompleted(at location: CGPoint) {
        guard preferences.enableHapticFeedback else { return }
        if #available(iOS 17.5, *), let feedback = canvasFeedbackStorage as? UICanvasFeedbackGenerator {
            feedback.pathCompleted(at: location)
        } else {
            fallbackImpactHaptic.impactOccurred(intensity: 0.72)
        }
    }

    /// 直尺或直线 0° / 45° / 90° 角度对齐触觉反馈（`UICanvasFeedbackGenerator.alignmentOccurred(at:)`）。
    func notifyAlignmentOccurred(at location: CGPoint) {
        guard preferences.enableHapticFeedback else { return }
        if #available(iOS 17.5, *), let feedback = canvasFeedbackStorage as? UICanvasFeedbackGenerator {
            feedback.alignmentOccurred(at: location)
        } else {
            fallbackSelectionHaptic.selectionChanged()
        }
    }

    /// 轻捏 / 双击切换工具触发细腻触觉回馈。
    func notifyToolSwitchFeedback(at location: CGPoint?) {
        guard preferences.enableHapticFeedback else { return }
        if #available(iOS 17.5, *),
           let feedback = canvasFeedbackStorage as? UICanvasFeedbackGenerator,
           let point = location ?? hostView.map({ CGPoint(x: $0.bounds.midX, y: $0.bounds.midY) }) {
            feedback.alignmentOccurred(at: point)
        } else {
            fallbackSelectionHaptic.selectionChanged()
        }
    }

    // MARK: - Apple 原生 UIColorPickerViewController（光谱 / 滑块 / 屏幕吸管）

    /// 弹出 Apple 原生颜色选择器（完整支持光谱、网格、滑块与系统屏幕吸管）。
    func presentColorPicker(
        from presenter: UIViewController,
        sourceView: UIView? = nil,
        sourceRect: CGRect? = nil,
        initialColor: UIColor,
        supportsAlpha: Bool = true,
        title: String = "选择墨水颜色",
        onColorChanged: @escaping (UIColor) -> Void,
        onDismissed: (() -> Void)? = nil
    ) {
        let picker = UIColorPickerViewController()
        picker.selectedColor = initialColor
        picker.supportsAlpha = supportsAlpha
        picker.title = title
        picker.delegate = self

        if let popover = picker.popoverPresentationController {
            let anchor = sourceView ?? hostView ?? presenter.view
            popover.sourceView = anchor
            if let sourceRect {
                popover.sourceRect = sourceRect
            } else if let anchor {
                popover.sourceRect = CGRect(x: anchor.bounds.midX, y: min(anchor.bounds.minY + 64, anchor.bounds.midY), width: 1, height: 1)
            }
            popover.permittedArrowDirections = [.up, .down, .left, .right]
        }

        activeColorChangeHandler = onColorChanged
        activeColorDismissHandler = onDismissed
        isColorPickerPresented = true
        presenter.present(picker, animated: true)
    }

    func colorPickerViewController(
        _ viewController: UIColorPickerViewController,
        didSelect color: UIColor,
        continuously: Bool
    ) {
        activeColorChangeHandler?(color)
    }

    func colorPickerViewControllerDidFinish(_ viewController: UIColorPickerViewController) {
        isColorPickerPresented = false
        activeColorDismissHandler?()
        activeColorChangeHandler = nil
        activeColorDismissHandler = nil
    }

    /// 主动清除当前悬停态（落笔/抬笔/离屏时调用，彻底防止 iPadOS 悬停手势漏发 `.ended` 导致虚线预览圈卡死）。
    func clearHoverState() {
        if hoverState.isHovering {
            hoverState = .inactive
            onHoverChanged?(.inactive)
        }
    }

    // MARK: - UIHoverGestureRecognizer 处理（120Hz 悬停姿态追踪）

    @objc private func handleHover(_ recognizer: UIHoverGestureRecognizer) {
        guard let view = hostView else { return }
        switch recognizer.state {
        case .began, .changed:
            let location = recognizer.location(in: view)
            let altitude = recognizer.altitudeAngle
            let azimuth = recognizer.azimuthAngle(in: view)
            let zOffset = recognizer.zOffset
            let roll: CGFloat
            if #available(iOS 17.5, *) {
                roll = recognizer.rollAngle
            } else {
                roll = 0
            }
            let updated = PencilHoverState(
                isHovering: true,
                location: location,
                altitudeAngle: altitude,
                azimuthAngle: azimuth,
                rollAngle: roll,
                zOffset: zOffset,
                timestamp: CACurrentMediaTime()
            )
            hoverState = updated
            onHoverChanged?(updated)

        case .ended, .cancelled, .failed:
            if hoverState.isHovering {
                hoverState = .inactive
                onHoverChanged?(.inactive)
            }
        default:
            break
        }
    }

    // MARK: - UIGestureRecognizerDelegate（悬停识别器与所有手势并行不互斥）

    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        true
    }

    // MARK: - UIPencilInteractionDelegate（Squeeze 轻捏 & Double-Tap 双击）

    @available(iOS 17.5, *)
    func pencilInteraction(_ interaction: UIPencilInteraction, didReceiveSqueeze squeeze: UIPencilInteraction.Squeeze) {
        let location = squeeze.hoverPose?.location ?? (hoverState.isHovering ? hoverState.location : nil)

        handleBarrelPhase(squeeze.phase, location: location)
    }

    func noteBarrelContact() {
        barrelGesture.noteContact()
    }

    func handleBarrelPhase(_ phase: UIPencilInteraction.Phase, location: CGPoint?) {
        isSqueezeActive = phase == .began || phase == .changed
        if phase == .began || location != nil { lastSqueezeLocation = location }
        barrelGesture.handle(phase, preferences: preferences, location: location) { [weak self] event, point in
            guard let self else { return }
            let action: PencilProResolvedAction
            switch event {
            case .beginErasing:
                action = .beginTemporaryEraser
            case .endErasing:
                self.isSqueezeActive = false
                action = .endTemporaryEraser
            case .shortSqueeze:
                action = self.resolveSqueezeAction(at: point)
            }
            guard action != .none else { return }
            // 短捏本身有反馈，避免短暂借用工具和归还时再连续震动。
            if event == .shortSqueeze || self.preferences.effectiveSqueezeAction == .switchToEraser {
                self.notifyToolSwitchFeedback(at: point)
            }
            self.onAction?(action)
        }
    }

    @available(iOS 17.5, *)
    func pencilInteraction(_ interaction: UIPencilInteraction, didReceiveTap tap: UIPencilInteraction.Tap) {
        let location = tap.hoverPose?.location ?? (hoverState.isHovering ? hoverState.location : nil)
        let resolved = resolveDoubleTapAction(at: location)
        if resolved != .none {
            notifyToolSwitchFeedback(at: location)
            onAction?(resolved)
        }
    }

    /// 兼容旧回调签名（若系统在低版本路径触发）。
    func pencilInteractionDidTap(_ interaction: UIPencilInteraction) {
        let location = hoverState.isHovering ? hoverState.location : nil
        let resolved = resolveDoubleTapAction(at: location)
        if resolved != .none {
            notifyToolSwitchFeedback(at: location)
            onAction?(resolved)
        }
    }

    // MARK: - 空白处笔尖长按动作解析（严格遵循 `preferences.effectiveLongPressAction`）

    /// 根据当前偏好解析空白处 0.6s 长按动作（支持关闭、上下文菜单及全部自定义动作）。
    func resolveBlankLongPressAction(at location: CGPoint) -> PencilProResolvedAction {
        switch preferences.effectiveLongPressAction {
        case .disabled:
            return .none
        case .followSystem:
            return .showBlankContextMenu(at: location)
        case .showRadialPalette:
            return .showRadialPalette(at: location)
        case .switchToEraser:
            return .toggleEraser
        case .switchToPreviousTool:
            return .switchToPreviousTool
        case .toggleLaserPointer:
            return .toggleLaserPointer
        case .toggleTape:
            return .toggleTape
        case .toggleAIAssistant:
            return .triggerAINow
        case .undo:
            return .undo
        case .redo:
            return .redo
        }
    }

    // MARK: - 手势动作解析（以 preferences.effective* 为单一事实源，完整覆盖全部 10 项动作）

    private func resolveSqueezeAction(at location: CGPoint?) -> PencilProResolvedAction {
        switch preferences.effectiveSqueezeAction {
        case .followSystem:
            return mapSystemPreferredAction(systemPreferredSqueezeAction, at: location)
        case .showRadialPalette:
            return .showRadialPalette(at: location)
        case .switchToEraser:
            return .toggleEraser
        case .switchToPreviousTool:
            return .switchToPreviousTool
        case .toggleLaserPointer:
            return .toggleLaserPointer
        case .toggleTape:
            return .toggleTape
        case .toggleAIAssistant:
            return .triggerAINow
        case .undo:
            return .undo
        case .redo:
            return .redo
        case .disabled:
            return .none
        }
    }

    private func resolveDoubleTapAction(at location: CGPoint?) -> PencilProResolvedAction {
        switch preferences.effectiveDoubleTapAction {
        case .followSystem:
            return mapSystemPreferredAction(systemPreferredTapAction, at: location)
        case .showRadialPalette:
            return .showRadialPalette(at: location)
        case .switchToEraser:
            return .toggleEraser
        case .switchToPreviousTool:
            return .switchToPreviousTool
        case .toggleLaserPointer:
            return .toggleLaserPointer
        case .toggleTape:
            return .toggleTape
        case .toggleAIAssistant:
            return .toggleAIAssistant
        case .undo:
            return .undo
        case .redo:
            return .redo
        case .disabled:
            return .none
        }
    }

    private func mapSystemPreferredAction(_ preferred: UIPencilPreferredAction, at location: CGPoint?) -> PencilProResolvedAction {
        switch preferred {
        case .ignore:
            return .none
        case .switchEraser:
            return .toggleEraser
        case .switchPrevious:
            return .switchToPreviousTool
        case .showColorPalette:
            return .showColorPalette(at: location)
        case .showInkAttributes:
            return .showInkAttributes(at: location)
        case .showContextualPalette:
            return .showRadialPalette(at: location)
        case .runSystemShortcut:
            return .showRadialPalette(at: location)
        @unknown default:
            return .none
        }
    }

    // MARK: - 偏好持久化

    func resetPreferences() {
        preferences = PencilGesturePreferences()
        pressureCurveMode = .standard
    }

    private func persistPreferences() {
        if let data = try? JSONEncoder().encode(preferences) {
            UserDefaults.standard.set(data, forKey: Self.preferencesDefaultsKey)
        }
    }
}
