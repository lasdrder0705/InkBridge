import Foundation
import Observation
import InkBridgeKit

public extension Notification.Name {
    static let inkBridgePencilSettingsChanged = Notification.Name("inkbridge.ui.pencilSettingsChanged")
    static let inkBridgePaperQuickActionRequested = Notification.Name("inkbridge.ui.paperQuickActionRequested")
    static let inkBridgeLassoModeChanged = Notification.Name("inkbridge.ui.lassoModeChanged")
}

// MARK: - 压感曲线偏好

/// Apple Pencil 原生压感灵敏度曲线模式。
public enum IBPressureCurve: String, Codable, Hashable, Sendable, CaseIterable, Identifiable {
    case standard
    case gentle
    case sensitive
    case off

    public var id: String { rawValue }

    public var chineseLabel: String {
        switch self {
        case .standard: return "标准压感"
        case .gentle: return "柔和过渡"
        case .sensitive: return "高灵敏锋芒"
        case .off: return "关闭压感（等宽硬笔）"
        }
    }

    public var descriptionText: String {
        switch self {
        case .standard: return "压感 + 速度联合笔锋，兼顾日常快写与真实起落笔表现"
        case .gentle: return "压感 + 速度柔和过渡，轻笔快写也能均匀出墨、字迹稳重"
        case .sensitive: return "压感 + 速度高灵敏响应，细微力度与运笔快慢皆可呈现丰富笔锋"
        case .off: return "关闭压感与速度笔锋变化，始终按设定线宽等宽硬笔输出"
        }
    }
}

// MARK: - 直尺刻度基准偏好

/// 直尺厘米刻度基准模式：跟随页面尺寸与缩放 / 按平板物理屏幕长度固定。
public enum IBRulerScaleMode: String, Codable, CaseIterable, Sendable, Identifiable {
    case followPageScale
    case fixedDeviceLength

    public var id: String { rawValue }

    public var chineseLabel: String {
        switch self {
        case .followPageScale: return "跟随页面尺寸与缩放（HTML 随缩放 / PDF 匹配 A4·A3）"
        case .fixedDeviceLength: return "按平板物理屏幕长度固定"
        }
    }

    public var shortLabel: String {
        switch self {
        case .followPageScale: return "跟随页面缩放"
        case .fixedDeviceLength: return "物理长度固定"
        }
    }

    public var descriptionText: String {
        switch self {
        case .followPageScale: return "HTML 课件随画布缩放比例同步刻度，PDF/纸张自动匹配 A4、A3 等真实纸面尺寸"
        case .fixedDeviceLength: return "按当前 iPad 屏幕物理像素密度恒定显示真实厘米长度，不随页面缩放变化"
        }
    }
}

// MARK: - 编辑器界面风格偏好

/// 默认使用悬浮工具箱，可随时切回经典顶部固定栏。
public enum IBEditorChromeStyle: String, Codable, Hashable, Sendable, CaseIterable, Identifiable {
    case notabilityFloating
    case classicFixedBar

    public var id: String { rawValue }

    public var chineseLabel: String {
        switch self {
        case .notabilityFloating: return "悬浮工具箱"
        case .classicFixedBar: return "经典顶部固定栏"
        }
    }

    public var descriptionText: String {
        switch self {
        case .notabilityFloating: return "工具箱浮在课件或纸张上方，可拖动或收起"
        case .classicFixedBar: return "保留顶部 52pt 固定工具栏与左侧悬浮收藏笔条"
        }
    }
}

// MARK: - 墨页统一 UI 偏好仓库（与 CoursewareStore / AIInkCaptureCoordinator / PencilProHardwareController 共享持久化键）

@MainActor
@Observable
public final class InkBridgePreferencesStore {
    public static let shared = InkBridgePreferencesStore()

    private enum Keys {
        // 与 PencilProHardwareController 严格保持同一 UserDefaults 键，保证设置即时同步
        static let pencilPreferences = "inkbridge.pencil.preferences.v1"
        static let squeezeMapping = "inkbridge.pencil.squeezeMapping.v1"
        static let pressureCurve = "inkbridge.ui.pressureCurve.v1"
        static let writingStyles = "inkbridge.ui.writingStyles.v1"
        static let laserSettings = "inkbridge.ui.laserSettings.v1"
        static let tapeStyle = "inkbridge.ui.tapeStyle.v1"
        static let tapeWidth = "inkbridge.ui.tapeWidth.v1"
        static let stickyNoteStyle = "inkbridge.ui.stickyNoteStyle.v1"
        static let lassoMode = "inkbridge.ui.lassoMode.v1"
        static let dimOutsideProjection = "inkbridge.ui.dimOutsideProjection.v1"
        static let offlineFirstMath = "inkbridge.ui.offlineFirstMath.v1"
        static let lanPort = "inkbridge.ui.lanPort.v1"
        static let editorChromeStyle = "inkbridge.ui.editorChromeStyle.v2"
        static let showLeftFavoritesBarInHTML = "inkbridge.ui.showLeftFavoritesBarInHTML.v1"
        static let inkStabilization = "inkbridge.ui.inkStabilization.v1"
        static let autoEnterScreenSharingOnMirror = "inkbridge.ui.autoEnterScreenSharingOnMirror.v1"
        static let rulerScaleMode = "inkbridge.ui.rulerScaleMode.v1"
        static let primaryToolbarTools = "inkbridge.ui.primaryToolbarTools.v1"
    }

    /// 默认第一页常用工具（6 项精简排布，大幅缩短工具栏宽度）。
    public static let defaultPrimaryToolbarTools: [IBEditorTool] = [
        .pen, .pencil, .highlighter, .eraser, .lasso, .ruler
    ]

    /// 工具自然顺序（用于生成第二页剩余工具与自定义列表）。
    public static let canonicalToolbarToolOrder: [IBEditorTool] = [
        .pen, .pencil, .highlighter, .eraser, .lasso, .ruler, .text, .tape, .stickyNote, .laser
    ]

    @ObservationIgnored private let defaults: UserDefaults

    /// 普通钢笔按钮可以对应多种笔尖。切换铅笔、荧光笔时仍须记住上次用的笔尖。
    private struct WritingStyles: Codable, Equatable {
        var byKind: [String: IBWritingStyleState] = [:]
        var lastWritingKind: ToolBrushKind?
        var lastPenKind: ToolBrushKind = .ballpoint
    }

    private var writingStyles: WritingStyles

    func toolbarStyle(_ tool: IBEditorTool, current: IBWritingStyleState) -> IBWritingStyleState {
        if tool == current.toolbarTool { return current }
        switch tool {
        case .pencil: return writingStyle(for: .pencil)
        case .highlighter: return writingStyle(for: .highlighter)
        default: return writingStyle(for: writingStyles.lastPenKind)
        }
    }

    // 首次使用时可能来自旧版本的收藏槽。只在首次切走时保存它，避免新建视图覆盖用户设置。
    func styleWhenSwitching(from current: IBWritingStyleState, to kind: ToolBrushKind) -> IBWritingStyleState {
        if writingStyles.lastWritingKind == nil { rememberWritingStyle(current) }
        return current.brushKind == kind ? current : writingStyle(for: kind)
    }

    func writingStyle(for kind: ToolBrushKind) -> IBWritingStyleState {
        if let saved = writingStyles.byKind[kind.rawValue] { return saved }
        switch kind {
        case .highlighter:
            return IBWritingStyleState(brushKind: kind, color: .amberHighlighter,
                                       lineWidth: 16, isPressureSensitive: false)
        case .pencil:
            return IBWritingStyleState(brushKind: kind, color: InkColor(hex: "#5A5E66") ?? .graphite)
        default:
            return IBWritingStyleState(brushKind: kind)
        }
    }

    func initialWritingStyle(favorites: FavoriteToolBarCollection) -> IBWritingStyleState {
        if let kind = writingStyles.lastWritingKind { return writingStyle(for: kind) }
        if let slot = favorites.slots.first(where: { $0.id == favorites.activeSlotID }) {
            return IBWritingStyleState(slot: slot)
        }
        return writingStyle(for: .ballpoint)
    }

    func rememberWritingStyle(_ style: IBWritingStyleState) {
        var next = writingStyles
        next.byKind[style.brushKind.rawValue] = style
        next.lastWritingKind = style.brushKind
        if style.toolbarTool == .pen { next.lastPenKind = style.brushKind }
        guard next != writingStyles else { return }
        writingStyles = next
        persist(next, key: Keys.writingStyles)
    }

    public var pencilPreferences: PencilGesturePreferences {
        didSet {
            persist(pencilPreferences, key: Keys.pencilPreferences)
            syncSqueezeRawFromPreferences()
            syncOwlLunaPencilDefaults()
            NotificationCenter.default.post(name: .inkBridgePencilSettingsChanged, object: nil)
        }
    }

    public var pressureCurve: IBPressureCurve {
        didSet {
            defaults.set(pressureCurve.rawValue, forKey: Keys.pressureCurve)
            NotificationCenter.default.post(name: .inkBridgePencilSettingsChanged, object: nil)
        }
    }

    public var laserSettings: LaserSettings {
        didSet { persist(laserSettings, key: Keys.laserSettings) }
    }

    public var tapeStyle: TapeStyle {
        didSet { defaults.set(tapeStyle.rawValue, forKey: Keys.tapeStyle) }
    }

    public var tapeWidth: Double {
        didSet { defaults.set(tapeWidth, forKey: Keys.tapeWidth) }
    }

    public var stickyNoteStyle: StickyNotePaperStyle {
        didSet { defaults.set(stickyNoteStyle.rawValue, forKey: Keys.stickyNoteStyle) }
    }

    public var lassoMode: IBLassoSelectionMode {
        didSet {
            guard oldValue != lassoMode else { return }
            defaults.set(lassoMode.rawValue, forKey: Keys.lassoMode)
            NotificationCenter.default.post(name: .inkBridgeLassoModeChanged, object: self)
        }
    }

    public var dimOutsideProjection: Bool {
        didSet { defaults.set(dimOutsideProjection, forKey: Keys.dimOutsideProjection) }
    }

    public var offlineFirstMath: Bool {
        didSet { defaults.set(offlineFirstMath, forKey: Keys.offlineFirstMath) }
    }

    public var lanPort: UInt16 {
        didSet { defaults.set(Int(lanPort), forKey: Keys.lanPort) }
    }

    public var editorChromeStyle: IBEditorChromeStyle {
        didSet { defaults.set(editorChromeStyle.rawValue, forKey: Keys.editorChromeStyle) }
    }

    public var showLeftFavoritesBarInHTML: Bool {
        didSet { defaults.set(showLeftFavoritesBarInHTML, forKey: Keys.showLeftFavoritesBarInHTML) }
    }

    /// 笔迹实时稳手防抖强度（`0.0 ... 1.0`，默认 `0.16`），与 `PencilProHardwareController` / `NotabilityOverlayView` 共享持久化键。
    public var inkStabilization: Double {
        didSet {
            let clamped = min(max(inkStabilization, 0.0), 1.0)
            if clamped != inkStabilization {
                inkStabilization = clamped
                return
            }
            defaults.set(clamped, forKey: Keys.inkStabilization)
            NotificationCenter.default.post(name: .inkBridgePencilSettingsChanged, object: nil)
        }
    }

    /// 检测到系统屏幕镜像或外接显示器时自动进入屏幕共享模式（默认开启）。
    public var autoEnterScreenSharingOnMirror: Bool {
        didSet {
            defaults.set(autoEnterScreenSharingOnMirror, forKey: Keys.autoEnterScreenSharingOnMirror)
        }
    }

    /// 直尺刻度基准（默认 `.followPageScale`：HTML 随缩放、PDF 自动匹配 A4/A3）。
    public var rulerScaleMode: IBRulerScaleMode {
        didSet {
            guard oldValue != rulerScaleMode else { return }
            defaults.set(rulerScaleMode.rawValue, forKey: Keys.rulerScaleMode)
            NotificationCenter.default.post(name: .inkBridgePencilSettingsChanged, object: nil)
        }
    }

    /// 工具栏第一页显示的常用工具（默认 6 项，可在 `•••` 菜单自由增删与排序）。
    public var primaryToolbarTools: [IBEditorTool] {
        didSet {
            let sanitized = Self.sanitizedPrimaryTools(primaryToolbarTools)
            if sanitized != primaryToolbarTools {
                primaryToolbarTools = sanitized
                return
            }
            persist(sanitized, key: Keys.primaryToolbarTools)
        }
    }

    /// 第二页显示的剩余核心工具（自动排除已在第一页展示的工具）。
    public var secondaryToolbarTools: [IBEditorTool] {
        let primarySet = Set(primaryToolbarTools)
        return Self.canonicalToolbarToolOrder.filter { !primarySet.contains($0) }
    }

    public func resetPrimaryToolbarTools() {
        primaryToolbarTools = Self.defaultPrimaryToolbarTools
    }

    private static func sanitizedPrimaryTools(_ tools: [IBEditorTool]) -> [IBEditorTool] {
        var seen = Set<IBEditorTool>()
        var result: [IBEditorTool] = []
        for tool in tools where !seen.contains(tool) {
            seen.insert(tool)
            result.append(tool)
        }
        return result.isEmpty ? defaultPrimaryToolbarTools : result
    }

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.writingStyles = Self.load(WritingStyles.self, key: Keys.writingStyles, from: defaults)
            ?? WritingStyles()
        self.pencilPreferences = Self.load(PencilGesturePreferences.self, key: Keys.pencilPreferences, from: defaults)
            ?? PencilGesturePreferences()
        self.pressureCurve = defaults.string(forKey: Keys.pressureCurve)
            .flatMap(IBPressureCurve.init(rawValue:)) ?? .standard
        self.laserSettings = Self.load(LaserSettings.self, key: Keys.laserSettings, from: defaults)
            ?? LaserSettings()
        self.tapeStyle = defaults.string(forKey: Keys.tapeStyle)
            .flatMap(TapeStyle.init(rawValue:)) ?? .classicCream
        let savedTapeWidth = defaults.double(forKey: Keys.tapeWidth)
        self.tapeWidth = savedTapeWidth > 0 ? min(max(savedTapeWidth, 18), 72) : 32
        self.stickyNoteStyle = defaults.string(forKey: Keys.stickyNoteStyle)
            .flatMap(StickyNotePaperStyle.init(rawValue:)) ?? .warmButter
        self.lassoMode = defaults.string(forKey: Keys.lassoMode)
            .flatMap(IBLassoSelectionMode.init(rawValue:)) ?? .freeform
        self.dimOutsideProjection = defaults.object(forKey: Keys.dimOutsideProjection) as? Bool ?? true
        self.offlineFirstMath = defaults.object(forKey: Keys.offlineFirstMath) as? Bool ?? true
        let savedPort = defaults.integer(forKey: Keys.lanPort)
        self.lanPort = (savedPort > 1024 && savedPort < 65535) ? UInt16(savedPort) : 8421
        self.editorChromeStyle = defaults.string(forKey: Keys.editorChromeStyle)
            .flatMap(IBEditorChromeStyle.init(rawValue:)) ?? .notabilityFloating
        self.showLeftFavoritesBarInHTML = defaults.object(forKey: Keys.showLeftFavoritesBarInHTML) as? Bool ?? false
        if let savedStabilization = defaults.object(forKey: Keys.inkStabilization) as? Double {
            self.inkStabilization = min(max(savedStabilization, 0.0), 1.0)
        } else {
            self.inkStabilization = 0.24
        }
        self.autoEnterScreenSharingOnMirror = defaults.object(forKey: Keys.autoEnterScreenSharingOnMirror) as? Bool ?? true
        self.rulerScaleMode = defaults.string(forKey: Keys.rulerScaleMode)
            .flatMap(IBRulerScaleMode.init(rawValue:)) ?? .followPageScale
        if let savedTools = Self.load([IBEditorTool].self, key: Keys.primaryToolbarTools, from: defaults) {
            self.primaryToolbarTools = Self.sanitizedPrimaryTools(savedTools)
        } else {
            self.primaryToolbarTools = Self.defaultPrimaryToolbarTools
        }
        syncSqueezeRawFromPreferences()
        syncOwlLunaPencilDefaults()
    }

    private func syncSqueezeRawFromPreferences() {
        let mappedRaw: String
        if pencilPreferences.followSystemSettings {
            mappedRaw = "followSystem"
        } else {
            switch pencilPreferences.squeezeAction {
            case .showRadialPalette: mappedRaw = "radialPalette"
            case .followSystem: mappedRaw = "followSystem"
            case .switchToEraser: mappedRaw = "temporaryEraser"
            case .switchToPreviousTool: mappedRaw = "switchToPreviousTool"
            case .toggleLaserPointer: mappedRaw = "laserPointer"
            case .toggleTape: mappedRaw = "toggleTape"
            case .toggleAIAssistant: mappedRaw = "triggerAINow"
            case .undo: mappedRaw = "undo"
            case .redo: mappedRaw = "redo"
            case .disabled: mappedRaw = "disabled"
            }
        }
        defaults.set(mappedRaw, forKey: Keys.squeezeMapping)
    }

    /// 同步写入 OwlLuna 原生键，保证纸张/PDF 引擎和设置页状态双向一致。
    private func syncOwlLunaPencilDefaults() {
        defaults.set(pencilPreferences.holdToSnapMode != .off, forKey: SettingsKey.snapsShapes)
        let mappedSqueeze: GestureAction = pencilPreferences.followSystemSettings
            ? .system
            : owlLunaGestureAction(for: pencilPreferences.squeezeAction)
        let mappedDoubleTap: GestureAction = pencilPreferences.followSystemSettings
            ? .system
            : owlLunaGestureAction(for: pencilPreferences.doubleTapAction)
        defaults.set(mappedSqueeze.rawValue, forKey: SettingsKey.pencilSqueeze)
        defaults.set(mappedDoubleTap.rawValue, forKey: SettingsKey.pencilDoubleTap)
    }

    private func owlLunaGestureAction(for action: PencilGestureAction) -> GestureAction {
        switch action {
        case .showRadialPalette: return .palette
        case .followSystem: return .system
        case .switchToEraser: return .eraser
        case .undo: return .undo
        case .redo: return .redo
        case .disabled: return .off
        case .switchToPreviousTool, .toggleLaserPointer, .toggleTape, .toggleAIAssistant:
            return .palette
        }
    }

    private func persist<T: Encodable>(_ value: T, key: String) {
        guard let data = try? JSONEncoder().encode(value) else { return }
        defaults.set(data, forKey: key)
    }

    private static func load<T: Decodable>(_ type: T.Type, key: String, from defaults: UserDefaults) -> T? {
        guard let data = defaults.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }
}
