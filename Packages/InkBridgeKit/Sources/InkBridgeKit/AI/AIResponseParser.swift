import Foundation

// MARK: - 结构化 AI 解题与画图结果模型

/// AI 识别出的用户意图。
public enum AIAnalysisIntent: String, Codable, Hashable, Sendable, CaseIterable {
    case solve
    case plot
    case both
    case typeset
    case grade
    case practice
}

/// 单个推导步骤。
public struct AISolutionStep: Codable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var title: String
    public var latex: String
    public var explanation: String

    public init(
        id: UUID = UUID(),
        title: String,
        latex: String,
        explanation: String
    ) {
        self.id = id
        self.title = title
        self.latex = latex
        self.explanation = explanation
    }

    private enum CodingKeys: String, CodingKey {
        case id, title, latex, explanation
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
        latex = try c.decodeIfPresent(String.self, forKey: .latex) ?? ""
        explanation = try c.decodeIfPresent(String.self, forKey: .explanation) ?? ""
    }
}

/// 可调参交互绘图的单个参数滑块规格。
public struct AIPlotParameter: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    public var name: String
    public var label: String
    public var value: Double
    public var defaultValue: Double
    public var min: Double
    public var max: Double
    public var step: Double
    public var unit: String?
    public var description: String?

    public init(
        id: String? = nil,
        name: String,
        label: String? = nil,
        value: Double,
        defaultValue: Double? = nil,
        min: Double = -5.0,
        max: Double = 5.0,
        step: Double = 0.25,
        unit: String? = nil,
        description: String? = nil
    ) {
        let normalized = Self.normalizeNameAndLabel(rawName: name, rawLabel: label)
        let resolvedName = normalized.name
        let resolvedID = id?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.id = (resolvedID?.isEmpty == false) ? resolvedID! : resolvedName
        self.name = resolvedName
        self.label = normalized.label

        let rawMin = min.isFinite ? min : -5.0
        let rawMax = max.isFinite ? max : 5.0
        var low = Swift.min(rawMin, rawMax)
        var high = Swift.max(rawMin, rawMax)
        if high - low < 1e-6 {
            let center = value.isFinite ? value : low
            low = center - 5.0
            high = center + 5.0
        }

        let safeValue = value.isFinite ? value : (low + high) * 0.5
        let safeDefault = (defaultValue?.isFinite == true ? defaultValue! : safeValue)
        let expandedLow = Swift.min(low, safeValue, safeDefault)
        let expandedHigh = Swift.max(high, safeValue, safeDefault)
        self.min = expandedLow
        self.max = expandedHigh
        self.value = Swift.min(Swift.max(safeValue, expandedLow), expandedHigh)
        self.defaultValue = Swift.min(Swift.max(safeDefault, expandedLow), expandedHigh)

        let span = expandedHigh - expandedLow
        let rawStep = (step.isFinite && step > 0) ? step : Self.inferStep(span: span)
        self.step = Swift.min(Swift.max(rawStep, 1e-4), Swift.max(span / 2.0, 1e-4))
        let trimmedUnit = unit?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.unit = (trimmedUnit?.isEmpty == false) ? trimmedUnit : nil
        let trimmedDesc = description?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.description = (trimmedDesc?.isEmpty == false) ? trimmedDesc : nil
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, label, value, defaultValue, min, max, step, unit, description
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let rawName = (try? c.decodeIfPresent(String.self, forKey: .name)) ?? "a"
        let rawID = try? c.decodeIfPresent(String.self, forKey: .id)
        let rawLabel = try? c.decodeIfPresent(String.self, forKey: .label)
        let rawVal = (try? c.decodeIfPresent(Double.self, forKey: .value)) ?? 1.0
        let rawDefault = try? c.decodeIfPresent(Double.self, forKey: .defaultValue)
        let rawMin = (try? c.decodeIfPresent(Double.self, forKey: .min)) ?? (rawVal - 5.0)
        let rawMax = (try? c.decodeIfPresent(Double.self, forKey: .max)) ?? (rawVal + 5.0)
        let rawStep = (try? c.decodeIfPresent(Double.self, forKey: .step)) ?? 0.25
        let rawUnit = try? c.decodeIfPresent(String.self, forKey: .unit)
        let rawDescription = try? c.decodeIfPresent(String.self, forKey: .description)
        self.init(
            id: rawID,
            name: rawName,
            label: rawLabel,
            value: rawVal,
            defaultValue: rawDefault,
            min: rawMin,
            max: rawMax,
            step: rawStep,
            unit: rawUnit,
            description: rawDescription
        )
    }

    private static let reservedNames: Set<String> = [
        "x", "y", "e", "pi", "sin", "cos", "tan", "asin", "acos", "atan",
        "exp", "log", "log10", "log2", "ln", "lg", "sqrt", "cbrt", "abs", "pow"
    ]

    private static let greekMappings: [(symbol: String, ascii: String, latex: String)] = [
        ("ω", "omega", #"\omega"#),
        ("Ω", "omega", #"\omega"#),
        ("φ", "phi", #"\varphi"#),
        ("ϕ", "phi", #"\varphi"#),
        ("θ", "theta", #"\theta"#),
        ("α", "alpha", #"\alpha"#),
        ("β", "beta", #"\beta"#),
        ("γ", "gamma", #"\gamma"#),
        ("λ", "lambda", #"\lambda"#),
        ("μ", "mu", #"\mu"#)
    ]

    internal static func normalizeNameAndLabel(rawName: String, rawLabel: String?) -> (name: String, label: String) {
        let trimmedName = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedLabel = rawLabel?.trimmingCharacters(in: .whitespacesAndNewlines)
        var asciiName = trimmedName
        var inferredLabel = (trimmedLabel?.isEmpty == false) ? trimmedLabel! : trimmedName

        for entry in greekMappings {
            if trimmedName == entry.symbol || trimmedName == entry.latex || trimmedName.lowercased() == entry.ascii {
                asciiName = entry.ascii
                if trimmedLabel == nil || trimmedLabel?.isEmpty == true || trimmedLabel == entry.symbol || trimmedLabel?.lowercased() == entry.ascii {
                    inferredLabel = entry.latex
                }
                break
            }
        }

        // 仅保留合法 ASCII 标识符字符，避开 function-plot 保留字
        let cleaned = String(asciiName.unicodeScalars.filter { scalar in
            (scalar.value >= 65 && scalar.value <= 90) ||
            (scalar.value >= 97 && scalar.value <= 122) ||
            (scalar.value >= 48 && scalar.value <= 57) ||
            scalar.value == 95
        })

        var finalName = cleaned
        if finalName.isEmpty || (finalName.first?.isNumber == true) {
            finalName = "p"
        }
        if reservedNames.contains(finalName.lowercased()) {
            finalName = "p_\(finalName)"
        }
        if inferredLabel.isEmpty {
            inferredLabel = finalName
        }
        return (finalName, inferredLabel)
    }

    private static func inferStep(span: Double) -> Double {
        if span <= 2.0 { return 0.1 }
        if span <= 12.0 { return 0.25 }
        if span <= 40.0 { return 0.5 }
        return 1.0
    }
}

/// 声明式 SVG 图元参数联动绑定（零 eval，纯 AST 求值，完全兼容严格 SVG 白名单）。
public struct AISVGParamBinding: Codable, Hashable, Sendable {
    public static let allowedAttributes: Set<String> = [
        "cx", "cy", "r", "rx", "ry", "x", "y", "x1", "y1", "x2", "y2",
        "width", "height", "transform", "d", "textContent"
    ]

    public var targetId: String
    public var attribute: String
    public var expr: String
    public var precision: Int?

    public init(
        targetId: String,
        attribute: String,
        expr: String,
        precision: Int? = nil
    ) {
        self.targetId = targetId.trimmingCharacters(in: .whitespacesAndNewlines)
        self.attribute = attribute.trimmingCharacters(in: .whitespacesAndNewlines)
        self.expr = expr.trimmingCharacters(in: .whitespacesAndNewlines)
        if let p = precision {
            self.precision = Swift.min(Swift.max(p, 0), 4)
        } else {
            self.precision = nil
        }
    }

    public var isSafeAttribute: Bool {
        !targetId.isEmpty && !expr.isEmpty && Self.allowedAttributes.contains(attribute)
    }
}

/// 单条函数曲线绘图定义（适配 function-plot）。
public struct AIPlotCurve: Codable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var fn: String
    public var label: String
    public var color: String
    public var range: [Double]?
    public var dashed: Bool
    public var parametricFn: String?
    public var labelTemplate: String?
    public var parameters: [AIPlotParameter]
    public var family: String?

    /// 兼容别名（与 `#161` 的 `latexTemplate` 互操作）。
    public var latexTemplate: String? {
        get { labelTemplate }
        set { labelTemplate = newValue }
    }

    public init(
        id: UUID = UUID(),
        fn: String,
        label: String = "",
        color: String = "#1E78FF",
        range: [Double]? = nil,
        dashed: Bool = false,
        parametricFn: String? = nil,
        labelTemplate: String? = nil,
        parameters: [AIPlotParameter] = [],
        family: String? = nil
    ) {
        self.id = id
        self.fn = fn
        self.label = label
        self.color = color
        self.range = range
        self.dashed = dashed
        self.parametricFn = parametricFn
        self.labelTemplate = labelTemplate
        self.parameters = parameters
        self.family = family
    }

    private enum CodingKeys: String, CodingKey {
        case id, fn, label, color, range, dashed, parametricFn, labelTemplate, latexTemplate
        case parameters, family
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        fn = try c.decode(String.self, forKey: .fn)
        label = try c.decodeIfPresent(String.self, forKey: .label) ?? fn
        color = try c.decodeIfPresent(String.self, forKey: .color) ?? "#1E78FF"
        range = try c.decodeIfPresent([Double].self, forKey: .range)
        dashed = try c.decodeIfPresent(Bool.self, forKey: .dashed) ?? false
        parametricFn = try c.decodeIfPresent(String.self, forKey: .parametricFn)
        let primaryTemplate = try c.decodeIfPresent(String.self, forKey: .labelTemplate)
        let aliasTemplate = try c.decodeIfPresent(String.self, forKey: .latexTemplate)
        labelTemplate = primaryTemplate ?? aliasTemplate
        parameters = (try? c.decodeIfPresent([AIPlotParameter].self, forKey: .parameters)) ?? []
        family = try c.decodeIfPresent(String.self, forKey: .family)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(fn, forKey: .fn)
        try c.encode(label, forKey: .label)
        try c.encode(color, forKey: .color)
        try c.encodeIfPresent(range, forKey: .range)
        try c.encode(dashed, forKey: .dashed)
        try c.encodeIfPresent(parametricFn, forKey: .parametricFn)
        try c.encodeIfPresent(labelTemplate, forKey: .labelTemplate)
        if !parameters.isEmpty {
            try c.encode(parameters, forKey: .parameters)
        }
        try c.encodeIfPresent(family, forKey: .family)
    }
}

/// 函数图像中的关键点（极值 / 零点 / 交点 / 拐点）。
public struct AIPlotKeyPoint: Codable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var x: Double
    public var y: Double
    public var label: String
    public var kind: String
    public var xExpr: String?
    public var yExpr: String?
    public var labelPrefix: String?

    public init(
        id: UUID = UUID(),
        x: Double,
        y: Double,
        label: String,
        kind: String = "key",
        xExpr: String? = nil,
        yExpr: String? = nil,
        labelPrefix: String? = nil
    ) {
        self.id = id
        self.x = x
        self.y = y
        self.label = label
        self.kind = kind
        self.xExpr = xExpr
        self.yExpr = yExpr
        self.labelPrefix = labelPrefix
    }

    private enum CodingKeys: String, CodingKey {
        case id, x, y, label, kind, xExpr, yExpr, labelPrefix
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        x = try c.decodeIfPresent(Double.self, forKey: .x) ?? 0
        y = try c.decodeIfPresent(Double.self, forKey: .y) ?? 0
        label = try c.decodeIfPresent(String.self, forKey: .label) ?? ""
        kind = try c.decodeIfPresent(String.self, forKey: .kind) ?? "key"
        xExpr = try c.decodeIfPresent(String.self, forKey: .xExpr)
        yExpr = try c.decodeIfPresent(String.self, forKey: .yExpr)
        labelPrefix = try c.decodeIfPresent(String.self, forKey: .labelPrefix)
    }
}

/// 函数图像渐近线规格（垂直 `x = c`、水平 `y = c` 或斜渐近线 `fn`）。
public struct AIPlotAsymptote: Codable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var axis: String
    public var value: Double?
    public var fn: String?
    public var label: String
    public var valueExpr: String?

    public init(
        id: UUID = UUID(),
        axis: String = "x",
        value: Double? = nil,
        fn: String? = nil,
        label: String = "",
        valueExpr: String? = nil
    ) {
        self.id = id
        self.axis = axis
        self.value = value
        self.fn = fn
        self.label = label
        self.valueExpr = valueExpr
    }

    private enum CodingKeys: String, CodingKey {
        case id, axis, value, fn, label, valueExpr
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        axis = try c.decodeIfPresent(String.self, forKey: .axis) ?? "x"
        value = try c.decodeIfPresent(Double.self, forKey: .value)
        fn = try c.decodeIfPresent(String.self, forKey: .fn)
        label = try c.decodeIfPresent(String.self, forKey: .label) ?? ""
        valueExpr = try c.decodeIfPresent(String.self, forKey: .valueExpr)
    }
}

/// 函数绘图、几何 SVG 或动态二维几何渲染规格。
public struct AIPlotSpec: Codable, Hashable, Sendable {
    public var title: String?
    public var curves: [AIPlotCurve]
    public var xDomain: [Double]
    public var yDomain: [Double]
    public var keyPoints: [AIPlotKeyPoint]
    public var asymptotes: [AIPlotAsymptote]
    public var svgMarkup: String?
    public var parameters: [AIPlotParameter]
    public var svgParamBindings: [AISVGParamBinding]
    public var family: String?
    public var autoParameterized: Bool
    public var geometrySpec: GeometrySpec?

    public init(
        title: String? = nil,
        curves: [AIPlotCurve] = [],
        xDomain: [Double] = [-10, 10],
        yDomain: [Double] = [-10, 10],
        keyPoints: [AIPlotKeyPoint] = [],
        asymptotes: [AIPlotAsymptote] = [],
        svgMarkup: String? = nil,
        parameters: [AIPlotParameter] = [],
        svgParamBindings: [AISVGParamBinding] = [],
        family: String? = nil,
        autoParameterized: Bool = false,
        geometrySpec: GeometrySpec? = nil
    ) {
        self.title = title
        self.curves = curves
        self.xDomain = Self.normalizedDomain(xDomain)
        self.yDomain = Self.normalizedDomain(yDomain)
        self.keyPoints = keyPoints
        self.asymptotes = asymptotes
        self.svgMarkup = svgMarkup
        self.parameters = parameters
        self.svgParamBindings = svgParamBindings
        self.family = family
        self.autoParameterized = autoParameterized
        self.geometrySpec = geometrySpec
    }

    private enum CodingKeys: String, CodingKey {
        case title, curves, xDomain, yDomain, keyPoints, asymptotes, svgMarkup
        case parameters, svgParamBindings, family, autoParameterized, geometrySpec
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        title = try c.decodeIfPresent(String.self, forKey: .title)
        curves = try c.decodeIfPresent([AIPlotCurve].self, forKey: .curves) ?? []
        xDomain = Self.normalizedDomain(try c.decodeIfPresent([Double].self, forKey: .xDomain) ?? [-10, 10])
        yDomain = Self.normalizedDomain(try c.decodeIfPresent([Double].self, forKey: .yDomain) ?? [-10, 10])
        keyPoints = try c.decodeIfPresent([AIPlotKeyPoint].self, forKey: .keyPoints) ?? []
        asymptotes = try c.decodeIfPresent([AIPlotAsymptote].self, forKey: .asymptotes) ?? []
        svgMarkup = try c.decodeIfPresent(String.self, forKey: .svgMarkup)
        parameters = (try? c.decodeIfPresent([AIPlotParameter].self, forKey: .parameters)) ?? []
        svgParamBindings = (try? c.decodeIfPresent([AISVGParamBinding].self, forKey: .svgParamBindings)) ?? []
        family = try c.decodeIfPresent(String.self, forKey: .family)
        autoParameterized = (try? c.decodeIfPresent(Bool.self, forKey: .autoParameterized)) ?? false
        geometrySpec = try? c.decodeIfPresent(GeometrySpec.self, forKey: .geometrySpec)
    }

    public var hasRenderableContent: Bool {
        !curves.isEmpty
            || !(svgMarkup?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
            || geometrySpec != nil
    }

    /// 以 `[参数名: 当前值]` 返回当前参数字典。
    public var defaultParameterValues: [String: Double] {
        var dict: [String: Double] = [:]
        for p in parameters {
            dict[p.name] = p.value
        }
        return dict
    }

    /// 返回叠加参数覆盖值后的新规格（支持单曲线平铺键与多曲线 `c<idx>.<name>` 键，用于单放卡片继承浮卡中用户已调好的参数）。
    public func applyingParameterValues(_ overrides: [String: Double]?) -> AIPlotSpec {
        guard let overrides, !overrides.isEmpty else { return self }
        var copy = self
        if !parameters.isEmpty {
            copy.parameters = parameters.map { param in
                let updated = overrides[param.name] ?? overrides["c0.\(param.name)"]
                guard let updated, updated.isFinite else { return param }
                var next = param
                next.value = Swift.min(Swift.max(updated, param.min), param.max)
                return next
            }
        }
        if !curves.isEmpty {
            copy.curves = curves.enumerated().map { idx, curve in
                guard !curve.parameters.isEmpty else { return curve }
                var updatedCurve = curve
                updatedCurve.parameters = curve.parameters.map { param in
                    let scopedKey = "c\(idx).\(param.name)"
                    let updated = overrides[scopedKey] ?? (idx == 0 ? overrides[param.name] : nil)
                    guard let updated, updated.isFinite else { return param }
                    var next = param
                    next.value = Swift.min(Swift.max(updated, param.min), param.max)
                    return next
                }
                return updatedCurve
            }
        }
        return copy
    }

    private static func normalizedDomain(_ raw: [Double]) -> [Double] {
        guard raw.count == 2, raw[0].isFinite, raw[1].isFinite, raw[0] < raw[1] else {
            return [-10, 10]
        }
        return raw
    }
}

// MARK: - 作业批改与同型变式练习模型

/// 作业批改总体结论。
public enum AIGradingVerdict: String, Codable, Hashable, Sendable, CaseIterable {
    case correct
    case partial
    case incorrect

    public var displayName: String {
        switch self {
        case .correct: return "全部正确"
        case .partial: return "部分有误"
        case .incorrect: return "存在错误"
        }
    }
}

/// 批改逐行状态。
public enum AIGradingLineStatus: String, Codable, Hashable, Sendable, CaseIterable {
    case correct
    case error
    case warning
}

/// 单行/单步批改记录。
public struct AIGradingLine: Codable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var stepIndex: Int
    public var status: AIGradingLineStatus
    public var originalLatex: String
    public var diagnosis: String
    public var correctionLatex: String

    public init(
        id: UUID = UUID(),
        stepIndex: Int,
        status: AIGradingLineStatus,
        originalLatex: String,
        diagnosis: String = "",
        correctionLatex: String = ""
    ) {
        self.id = id
        self.stepIndex = max(stepIndex, 1)
        self.status = status
        self.originalLatex = originalLatex
        self.diagnosis = diagnosis
        self.correctionLatex = correctionLatex
    }

    private enum CodingKeys: String, CodingKey {
        case id, stepIndex, status, originalLatex, diagnosis, correctionLatex
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decodeIfPresent(UUID.self, forKey: .id)) ?? UUID()
        stepIndex = max((try? c.decodeIfPresent(Int.self, forKey: .stepIndex)) ?? 1, 1)
        let rawStatus = (try? c.decodeIfPresent(String.self, forKey: .status))?.lowercased() ?? "warning"
        status = AIGradingLineStatus(rawValue: rawStatus) ?? .warning
        originalLatex = (try? c.decodeIfPresent(String.self, forKey: .originalLatex)) ?? ""
        diagnosis = (try? c.decodeIfPresent(String.self, forKey: .diagnosis)) ?? ""
        correctionLatex = (try? c.decodeIfPresent(String.self, forKey: .correctionLatex)) ?? ""
    }
}

/// 兼容 `#160` 命名的别名。
public typealias AIGradingLineCheck = AIGradingLine

/// 作业逐行批改反馈报告。
public struct AIGradingFeedback: Codable, Hashable, Sendable {
    public var verdict: AIGradingVerdict
    public var summary: String
    public var firstErrorStepIndex: Int?
    public var lineChecks: [AIGradingLine]

    public init(
        verdict: AIGradingVerdict,
        summary: String,
        firstErrorStepIndex: Int? = nil,
        lineChecks: [AIGradingLine] = []
    ) {
        self.verdict = verdict
        self.summary = summary
        self.firstErrorStepIndex = firstErrorStepIndex ?? lineChecks.first(where: { $0.status == .error })?.stepIndex
        self.lineChecks = lineChecks
    }

    private enum CodingKeys: String, CodingKey {
        case verdict, summary, firstErrorStepIndex, lineChecks, lines
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let rawVerdict = (try? c.decodeIfPresent(String.self, forKey: .verdict))?.lowercased() ?? "partial"
        let decodedLines = (try? c.decodeIfPresent([AIGradingLine].self, forKey: .lineChecks))
            ?? (try? c.decodeIfPresent([AIGradingLine].self, forKey: .lines))
            ?? []
        lineChecks = decodedLines
        verdict = AIGradingVerdict(rawValue: rawVerdict) ?? (decodedLines.contains(where: { $0.status == .error }) ? .incorrect : .correct)
        summary = (try? c.decodeIfPresent(String.self, forKey: .summary))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        firstErrorStepIndex = (try? c.decodeIfPresent(Int.self, forKey: .firstErrorStepIndex))
            ?? decodedLines.first(where: { $0.status == .error })?.stepIndex
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(verdict, forKey: .verdict)
        try c.encode(summary, forKey: .summary)
        try c.encodeIfPresent(firstErrorStepIndex, forKey: .firstErrorStepIndex)
        try c.encode(lineChecks, forKey: .lineChecks)
    }

    public var hasRenderableContent: Bool {
        !summary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !lineChecks.isEmpty
    }
}

/// 兼容 `#160` 命名的别名。
public typealias AIGradingReport = AIGradingFeedback

/// 同型变式题难度分级。
public enum AIPracticeDifficulty: String, Codable, Hashable, Sendable, CaseIterable {
    case basic
    case intermediate
    case challenge

    public var displayName: String {
        switch self {
        case .basic: return "基础"
        case .intermediate: return "进阶"
        case .challenge: return "拓展"
        }
    }
}

/// 单道同型变式练习题（默认折叠提示与答案）。
public struct AIPracticeItem: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    public var difficulty: AIPracticeDifficulty
    public var stem: String
    public var hint: String
    public var answerLatex: String
    public var briefSolution: String

    public init(
        id: String = UUID().uuidString,
        difficulty: AIPracticeDifficulty = .intermediate,
        stem: String,
        hint: String = "",
        answerLatex: String = "",
        briefSolution: String = ""
    ) {
        let trimmedID = id.trimmingCharacters(in: .whitespacesAndNewlines)
        self.id = trimmedID.isEmpty ? UUID().uuidString : trimmedID
        self.difficulty = difficulty
        self.stem = stem
        self.hint = hint
        self.answerLatex = answerLatex
        self.briefSolution = briefSolution
    }

    private enum CodingKeys: String, CodingKey {
        case id, difficulty, stem, hint, answerLatex, briefSolution
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let rawID = (try? c.decodeIfPresent(String.self, forKey: .id))?.trimmingCharacters(in: .whitespacesAndNewlines)
        id = (rawID?.isEmpty == false) ? rawID! : UUID().uuidString
        let rawDiff = (try? c.decodeIfPresent(String.self, forKey: .difficulty))?.lowercased() ?? "intermediate"
        difficulty = AIPracticeDifficulty(rawValue: rawDiff) ?? .intermediate
        stem = (try? c.decodeIfPresent(String.self, forKey: .stem))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        hint = (try? c.decodeIfPresent(String.self, forKey: .hint))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        answerLatex = (try? c.decodeIfPresent(String.self, forKey: .answerLatex))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        briefSolution = (try? c.decodeIfPresent(String.self, forKey: .briefSolution))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    public var hasRenderableContent: Bool {
        !stem.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

/// AI 输出的结构化对比/数值表格（可来自 JSON `tables` 字段或 Markdown 管道表格自动提取）。
public struct AIMarkdownTable: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    public var title: String
    public var headers: [String]
    public var rows: [[String]]

    public init(
        id: String = UUID().uuidString,
        title: String = "数据对照表",
        headers: [String],
        rows: [[String]]
    ) {
        let trimmedID = id.trimmingCharacters(in: .whitespacesAndNewlines)
        self.id = trimmedID.isEmpty ? UUID().uuidString : trimmedID
        self.title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        self.headers = headers
        self.rows = rows
    }

    private enum CodingKeys: String, CodingKey {
        case id, title, headers, rows
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let rawID = (try c.decodeIfPresent(String.self, forKey: .id))?.trimmingCharacters(in: .whitespacesAndNewlines)
        id = (rawID?.isEmpty == false) ? rawID! : UUID().uuidString
        title = (try c.decodeIfPresent(String.self, forKey: .title) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        headers = try c.decodeIfPresent([String].self, forKey: .headers) ?? []
        rows = try c.decodeIfPresent([[String]].self, forKey: .rows) ?? []
    }

    public var hasRenderableContent: Bool {
        !headers.isEmpty || rows.contains { !$0.isEmpty }
    }
}

/// 可单独放置到画布页面的独立视觉资产类型。
public enum AIStandaloneAssetKind: String, Codable, Hashable, Sendable, CaseIterable {
    case functionPlot
    case svgDiagram
    case geometry
    case table
    case formulaBlock
    case practiceCard
}

/// 可单独放置到画布页面的独立视觉资产（函数图像 / 矢量 SVG / 动态二维几何 / 数据表格 / 透明印刷公式 / 演练变式卡）。
public struct AIStandaloneAsset: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    public var kind: AIStandaloneAssetKind
    public var title: String
    public var renderedHTML: String
    public var preferredWidth: Double
    public var preferredHeight: Double
    public var plotSpec: AIPlotSpec?
    public var parameterValues: [String: Double]?
    public var sourceLatex: String?
    public var geometrySpec: GeometrySpec?
    public var geometryState: GeometryState?
    public var geometryStaticSVG: String?

    public init(
        id: String,
        kind: AIStandaloneAssetKind,
        title: String,
        renderedHTML: String,
        preferredWidth: Double,
        preferredHeight: Double,
        plotSpec: AIPlotSpec? = nil,
        parameterValues: [String: Double]? = nil,
        sourceLatex: String? = nil,
        geometrySpec: GeometrySpec? = nil,
        geometryState: GeometryState? = nil,
        geometryStaticSVG: String? = nil
    ) {
        self.id = id
        self.kind = kind
        self.title = title
        self.renderedHTML = renderedHTML
        self.preferredWidth = preferredWidth
        self.preferredHeight = preferredHeight
        self.plotSpec = plotSpec
        self.parameterValues = parameterValues
        self.sourceLatex = sourceLatex
        self.geometrySpec = geometrySpec
        self.geometryState = geometryState
        self.geometryStaticSVG = geometryStaticSVG
    }

    private enum CodingKeys: String, CodingKey {
        case id, kind, title, renderedHTML, preferredWidth, preferredHeight
        case plotSpec, parameterValues, sourceLatex
        case geometrySpec, geometryState, geometryStaticSVG
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        kind = try c.decode(AIStandaloneAssetKind.self, forKey: .kind)
        title = try c.decode(String.self, forKey: .title)
        renderedHTML = try c.decode(String.self, forKey: .renderedHTML)
        preferredWidth = try c.decode(Double.self, forKey: .preferredWidth)
        preferredHeight = try c.decode(Double.self, forKey: .preferredHeight)
        plotSpec = try c.decodeIfPresent(AIPlotSpec.self, forKey: .plotSpec)
        parameterValues = try c.decodeIfPresent([String: Double].self, forKey: .parameterValues)
        sourceLatex = try c.decodeIfPresent(String.self, forKey: .sourceLatex)
        geometrySpec = try? c.decodeIfPresent(GeometrySpec.self, forKey: .geometrySpec)
        geometryState = try? c.decodeIfPresent(GeometryState.self, forKey: .geometryState)
        geometryStaticSVG = try? c.decodeIfPresent(String.self, forKey: .geometryStaticSVG)
    }
}

/// AI 视觉解题与绘图的最终结构化分析结果。
public struct AIAnalysisResult: Codable, Hashable, Sendable {
    public var intent: AIAnalysisIntent
    public var recognizedExpression: String
    public var steps: [AISolutionStep]
    public var finalAnswerLatex: String
    public var plotSpec: AIPlotSpec?
    public var tables: [AIMarkdownTable]
    public var summary: String
    public var taskMode: AITaskMode?
    public var grading: AIGradingFeedback?
    public var practiceItems: [AIPracticeItem]

    public init(
        intent: AIAnalysisIntent,
        recognizedExpression: String,
        steps: [AISolutionStep] = [],
        finalAnswerLatex: String = "",
        plotSpec: AIPlotSpec? = nil,
        tables: [AIMarkdownTable] = [],
        summary: String = "",
        taskMode: AITaskMode? = nil,
        grading: AIGradingFeedback? = nil,
        practiceItems: [AIPracticeItem] = []
    ) {
        self.intent = intent
        self.recognizedExpression = recognizedExpression
        self.steps = steps
        self.finalAnswerLatex = finalAnswerLatex
        self.plotSpec = plotSpec
        self.tables = tables
        self.summary = summary
        self.taskMode = taskMode
        self.grading = grading
        self.practiceItems = practiceItems
    }

    private enum CodingKeys: String, CodingKey {
        case intent, recognizedExpression, steps, finalAnswerLatex, plotSpec, tables
        case summary, taskMode, grading, practiceItems
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        recognizedExpression = try c.decodeIfPresent(String.self, forKey: .recognizedExpression) ?? ""
        steps = try c.decodeIfPresent([AISolutionStep].self, forKey: .steps) ?? []
        finalAnswerLatex = try c.decodeIfPresent(String.self, forKey: .finalAnswerLatex) ?? ""
        plotSpec = try c.decodeIfPresent(AIPlotSpec.self, forKey: .plotSpec)
        tables = try c.decodeIfPresent([AIMarkdownTable].self, forKey: .tables) ?? []
        summary = try c.decodeIfPresent(String.self, forKey: .summary) ?? ""
        taskMode = try? c.decodeIfPresent(AITaskMode.self, forKey: .taskMode)
        grading = try? c.decodeIfPresent(AIGradingFeedback.self, forKey: .grading)
        practiceItems = (try? c.decodeIfPresent([AIPracticeItem].self, forKey: .practiceItems)) ?? []

        if let rawIntent = try? c.decodeIfPresent(String.self, forKey: .intent),
           let parsed = AIAnalysisIntent(rawValue: rawIntent.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()) {
            intent = parsed
        } else if grading?.hasRenderableContent == true {
            intent = .grade
        } else if !practiceItems.isEmpty {
            intent = .practice
        } else if plotSpec?.hasRenderableContent == true {
            intent = steps.isEmpty && finalAnswerLatex.isEmpty ? .plot : .both
        } else {
            intent = .solve
        }
    }
}

// MARK: - 健壮响应解析器

/// AI 响应解析错误。
public enum AIResponseParserError: Error, Equatable, Sendable, LocalizedError {
    case emptyResponse
    case jsonNotFound
    case malformedJSON(String)
    case missingContentInProviderEnvelope(AIProviderKind)

    public var errorDescription: String? {
        switch self {
        case .emptyResponse:
            return "AI 返回内容为空。"
        case .jsonNotFound:
            return "未在 AI 响应中找到合法的 JSON 结构。"
        case .malformedJSON(let detail):
            return "AI 返回的 JSON 结构解析失败：\(detail)"
        case .missingContentInProviderEnvelope(let provider):
            return "无法从 \(provider.displayName) 的返回体中提取文本内容。"
        }
    }
}

/// 健壮解析多模态模型返回的原始文本或协议外层 JSON（自动剥离 Markdown 代码块并容错字段缺失）。
public enum AIResponseParser: Sendable {

    /// 直接从各协议的 HTTP 响应体（Data）解析结构化 `AIAnalysisResult`。
    public static func parseProviderResponse(
        data: Data,
        provider: AIProviderKind
    ) throws -> AIAnalysisResult {
        let text = try extractTextFromProviderEnvelope(data: data, provider: provider)
        return try parse(rawText: text)
    }

    /// 从各协议 HTTP 响应体中提取模型输出的纯文本内容。
    public static func extractTextFromProviderEnvelope(
        data: Data,
        provider: AIProviderKind
    ) throws -> String {
        guard !data.isEmpty else {
            throw AIResponseParserError.emptyResponse
        }
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw AIResponseParserError.malformedJSON("响应体不是合法 JSON 对象")
        }

        switch provider {
        case .openAICompatible:
            if let choices = root["choices"] as? [[String: Any]],
               let first = choices.first,
               let message = first["message"] as? [String: Any] {
                if let str = message["content"] as? String, !str.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    return str
                }
                if let parts = message["content"] as? [[String: Any]] {
                    let joined = parts.compactMap { $0["text"] as? String }.joined(separator: "\n")
                    if !joined.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        return joined
                    }
                }
            }
            throw AIResponseParserError.missingContentInProviderEnvelope(provider)

        case .geminiNative:
            if let candidates = root["candidates"] as? [[String: Any]],
               let first = candidates.first,
               let content = first["content"] as? [String: Any],
               let parts = content["parts"] as? [[String: Any]] {
                let joined = parts.compactMap { $0["text"] as? String }.joined(separator: "\n")
                if !joined.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    return joined
                }
            }
            throw AIResponseParserError.missingContentInProviderEnvelope(provider)

        case .anthropicCompatible:
            if let content = root["content"] as? [[String: Any]] {
                let joined = content
                    .filter { ($0["type"] as? String) == nil || ($0["type"] as? String) == "text" }
                    .compactMap { $0["text"] as? String }
                    .joined(separator: "\n")
                if !joined.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    return joined
                }
            }
            throw AIResponseParserError.missingContentInProviderEnvelope(provider)
        }
    }

    /// 解析模型输出文本（自动兼容纯 JSON、```json 代码块包裹、以及前后夹杂说明文字的情况，并自动接入智能补参器）。
    public static func parse(rawText: String) throws -> AIAnalysisResult {
        let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw AIResponseParserError.emptyResponse
        }

        let jsonString = try extractJSONObjectString(from: trimmed)
        let raw: RawAnalysisPayload
        do {
            raw = try decodeRawPayload(from: jsonString)
        } catch {
            // 兼容真实大模型常在 JSON 字符串内输出未双转义的 LaTeX 反斜杠（如 \;、\Rightarrow、\cdot）
            let repaired = repairUnescapedBackslashesInJSON(jsonString)
            do {
                raw = try decodeRawPayload(from: repaired)
            } catch {
                throw AIResponseParserError.malformedJSON(error.localizedDescription)
            }
        }

        var mergedPlotSpec = raw.plotSpec
        if let topLevelGeo = raw.geometrySpec {
            if mergedPlotSpec == nil {
                mergedPlotSpec = AIPlotSpec(title: topLevelGeo.title, geometrySpec: topLevelGeo)
            } else if mergedPlotSpec?.geometrySpec == nil {
                mergedPlotSpec?.geometrySpec = topLevelGeo
            }
        }
        // 几何解析失败仅降级该几何图，绝不连累已有文字、函数曲线与静态 SVG
        if var spec = mergedPlotSpec, let geo = spec.geometrySpec {
            if case .failure = GeometryEvaluator.evaluateInitial(spec: geo) {
                spec.geometrySpec = nil
            }
            mergedPlotSpec = spec
        }

        let resolvedPlot: AIPlotSpec?
        if let spec = mergedPlotSpec, spec.hasRenderableContent {
            resolvedPlot = AIPlotParameterizer.parameterize(spec)
        } else {
            resolvedPlot = nil
        }

        let resolvedGrading = raw.grading?.hasRenderableContent == true ? raw.grading : nil
        let resolvedPractice = raw.practiceItems.filter { $0.hasRenderableContent }
        let resolvedIntent = resolveIntent(
            rawIntent: raw.intent,
            hasSteps: !raw.steps.isEmpty,
            hasPlot: resolvedPlot != nil,
            hasGrading: resolvedGrading != nil,
            hasPractice: !resolvedPractice.isEmpty
        )
        let resolvedTables = collectAllTables(
            explicitTables: raw.tables,
            steps: raw.steps,
            extraMarkdownSources: [raw.summary, raw.rawMarkdown]
        )

        return AIAnalysisResult(
            intent: resolvedIntent,
            recognizedExpression: raw.recognizedExpression.trimmingCharacters(in: .whitespacesAndNewlines),
            steps: raw.steps,
            finalAnswerLatex: raw.finalAnswerLatex.trimmingCharacters(in: .whitespacesAndNewlines),
            plotSpec: resolvedPlot,
            tables: resolvedTables,
            summary: (raw.summary ?? "").trimmingCharacters(in: .whitespacesAndNewlines),
            taskMode: raw.taskMode,
            grading: resolvedGrading,
            practiceItems: resolvedPractice
        )
    }

    /// 合并显式 `tables` 与步骤/摘要文本中的 Markdown 管道表格，按内容去重并赋予稳定序号标题。
    public static func collectAllTables(
        explicitTables: [AIMarkdownTable],
        steps: [AISolutionStep],
        extraMarkdownSources: [String?] = []
    ) -> [AIMarkdownTable] {
        var collected: [AIMarkdownTable] = []
        var seenSignatures: Set<String> = []

        func appendIfNew(_ table: AIMarkdownTable) {
            guard table.hasRenderableContent else { return }
            let normalizedHeaders = table.headers.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            let normalizedRows = table.rows.map { row in
                row.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            }
            let sig = (normalizedHeaders + ["||"] + normalizedRows.flatMap { $0 + ["|"] }).joined(separator: "\u{1F}")
            guard seenSignatures.insert(sig).inserted else { return }
            let resolvedTitle = table.title.isEmpty ? "数据对照表 \(collected.count + 1)" : table.title
            let stableID = table.id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? "table-\(collected.count + 1)"
                : table.id
            collected.append(AIMarkdownTable(
                id: stableID,
                title: resolvedTitle,
                headers: normalizedHeaders,
                rows: normalizedRows
            ))
        }

        for table in explicitTables {
            appendIfNew(table)
        }

        for (idx, step) in steps.enumerated() {
            let fallbackTitle = step.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? "第 \(idx + 1) 步对照表"
                : step.title.trimmingCharacters(in: .whitespacesAndNewlines)
            for table in extractMarkdownTables(from: step.explanation, defaultTitle: fallbackTitle) {
                appendIfNew(table)
            }
        }

        for source in extraMarkdownSources {
            guard let text = source, !text.isEmpty else { continue }
            for table in extractMarkdownTables(from: text, defaultTitle: "数据对照表") {
                appendIfNew(table)
            }
        }

        return collected
    }

    /// 从 Markdown 文本中提取标准管道表格（`| col1 | col2 |` + 分隔行 `| --- | --- |` + 数据行）。
    public static func extractMarkdownTables(from text: String, defaultTitle: String = "数据对照表") -> [AIMarkdownTable] {
        guard text.contains("|") else { return [] }
        let lines = text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .components(separatedBy: "\n")

        var tables: [AIMarkdownTable] = []
        var i = 0
        while i + 1 < lines.count {
            let headerLine = lines[i].trimmingCharacters(in: .whitespaces)
            let separatorLine = lines[i + 1].trimmingCharacters(in: .whitespaces)

            if headerLine.contains("|"),
               isMarkdownTableSeparatorLine(separatorLine),
               let headers = parseMarkdownTableRow(headerLine),
               !headers.isEmpty {
                var rows: [[String]] = []
                var j = i + 2
                while j < lines.count {
                    let rowLine = lines[j].trimmingCharacters(in: .whitespaces)
                    if rowLine.isEmpty || !rowLine.contains("|") {
                        break
                    }
                    if let parsedRow = parseMarkdownTableRow(rowLine), !parsedRow.isEmpty {
                        var normalized = parsedRow
                        if normalized.count < headers.count {
                            normalized.append(contentsOf: Array(repeating: "", count: headers.count - normalized.count))
                        } else if normalized.count > headers.count {
                            normalized = Array(normalized.prefix(headers.count))
                        }
                        rows.append(normalized)
                    }
                    j += 1
                }

                if !rows.isEmpty {
                    let title = inferPrecedingTableTitle(lines: lines, headerIndex: i) ?? defaultTitle
                    tables.append(AIMarkdownTable(
                        id: "md-table-\(tables.count + 1)",
                        title: title,
                        headers: headers,
                        rows: rows
                    ))
                    i = j
                    continue
                }
            }
            i += 1
        }
        return tables
    }

    private static func isMarkdownTableSeparatorLine(_ line: String) -> Bool {
        guard line.contains("-") && line.contains("|") else { return false }
        let stripped = line
            .trimmingCharacters(in: CharacterSet(charactersIn: "| "))
        guard !stripped.isEmpty else { return false }
        let segments = stripped.split(separator: "|", omittingEmptySubsequences: false)
        guard !segments.isEmpty else { return false }
        for seg in segments {
            let cell = seg.trimmingCharacters(in: .whitespaces)
            guard cell.range(of: #"^:?-{2,}:?$"#, options: .regularExpression) != nil else {
                return false
            }
        }
        return true
    }

    private static func parseMarkdownTableRow(_ line: String) -> [String]? {
        var trimmed = line.trimmingCharacters(in: .whitespaces)
        if trimmed.hasPrefix("|") {
            trimmed.removeFirst()
        }
        if trimmed.hasSuffix("|") && !trimmed.hasSuffix("\\|") {
            trimmed.removeLast()
        }
        guard !trimmed.isEmpty else { return nil }

        var cells: [String] = []
        var current = ""
        let chars = Array(trimmed)
        var idx = 0
        while idx < chars.count {
            let ch = chars[idx]
            if ch == "\\" && idx + 1 < chars.count && chars[idx + 1] == "|" {
                current.append("|")
                idx += 2
                continue
            }
            if ch == "|" {
                cells.append(current.trimmingCharacters(in: .whitespaces))
                current = ""
            } else {
                current.append(ch)
            }
            idx += 1
        }
        cells.append(current.trimmingCharacters(in: .whitespaces))
        return cells
    }

    private static func inferPrecedingTableTitle(lines: [String], headerIndex: Int) -> String? {
        guard headerIndex > 0 else { return nil }
        let prev = lines[headerIndex - 1].trimmingCharacters(in: .whitespaces)
        guard !prev.isEmpty, !prev.contains("|") else { return nil }
        let cleaned = prev
            .replacingOccurrences(of: #"^#{1,6}\s*"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: "：:* "))
        guard !cleaned.isEmpty, cleaned.count <= 36 else { return nil }
        return cleaned
    }

    private static func decodeRawPayload(from jsonString: String) throws -> RawAnalysisPayload {
        guard let jsonData = jsonString.data(using: .utf8) else {
            throw AIResponseParserError.malformedJSON("UTF-8 编码转换失败")
        }
        return try JSONDecoder().decode(RawAnalysisPayload.self, from: jsonData)
    }

    /// 修复 JSON 字符串值内非法单反斜杠转义（保留合法的 `\"`, `\\`, `\/`, `\b`, `\f`, `\n`, `\r`, `\t`, `\uXXXX`）。
    internal static func repairUnescapedBackslashesInJSON(_ json: String) -> String {
        var out = ""
        out.reserveCapacity(json.count + 16)

        let chars = Array(json)
        let count = chars.count
        var i = 0
        var inString = false

        while i < count {
            let ch = chars[i]
            if !inString {
                out.append(ch)
                if ch == "\"" {
                    inString = true
                }
                i += 1
                continue
            }

            if ch == "\"" {
                inString = false
                out.append(ch)
                i += 1
            } else if ch == "\\" {
                if i + 1 < count {
                    let next = chars[i + 1]
                    let isValidEscape: Bool
                    switch next {
                    case "\"", "\\", "/", "b", "f", "n", "r", "t":
                        isValidEscape = true
                    case "u":
                        if i + 5 < count {
                            let hexSlice = chars[(i + 2)...(i + 5)]
                            isValidEscape = hexSlice.allSatisfy { $0.isHexDigit }
                        } else {
                            isValidEscape = false
                        }
                    default:
                        isValidEscape = false
                    }

                    if isValidEscape {
                        out.append(ch)
                        out.append(next)
                        i += 2
                    } else {
                        out.append("\\")
                        out.append("\\")
                        out.append(next)
                        i += 2
                    }
                } else {
                    out.append("\\")
                    out.append("\\")
                    i += 1
                }
            } else {
                out.append(ch)
                i += 1
            }
        }
        return out
    }

    // MARK: 内部提取与容错解码

    private struct RawAnalysisPayload: Decodable {
        var intent: String?
        var recognizedExpression: String
        var steps: [AISolutionStep]
        var finalAnswerLatex: String
        var plotSpec: AIPlotSpec?
        var geometrySpec: GeometrySpec?
        var tables: [AIMarkdownTable]
        var summary: String?
        var rawMarkdown: String?
        var taskMode: AITaskMode?
        var grading: AIGradingFeedback?
        var practiceItems: [AIPracticeItem]

        private enum CodingKeys: String, CodingKey {
            case intent
            case recognizedExpression
            case steps
            case finalAnswerLatex
            case plotSpec
            case geometrySpec
            case tables
            case summary
            case rawMarkdown
            case taskMode
            case grading
            case practiceItems
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            intent = try c.decodeIfPresent(String.self, forKey: .intent)
            recognizedExpression = try c.decodeIfPresent(String.self, forKey: .recognizedExpression) ?? ""
            steps = try c.decodeIfPresent([AISolutionStep].self, forKey: .steps) ?? []
            finalAnswerLatex = try c.decodeIfPresent(String.self, forKey: .finalAnswerLatex) ?? ""
            plotSpec = try? c.decodeIfPresent(AIPlotSpec.self, forKey: .plotSpec)
            geometrySpec = try? c.decodeIfPresent(GeometrySpec.self, forKey: .geometrySpec)
            tables = try c.decodeIfPresent([AIMarkdownTable].self, forKey: .tables) ?? []
            summary = try c.decodeIfPresent(String.self, forKey: .summary)
            rawMarkdown = try c.decodeIfPresent(String.self, forKey: .rawMarkdown)
            taskMode = try? c.decodeIfPresent(AITaskMode.self, forKey: .taskMode)
            grading = try? c.decodeIfPresent(AIGradingFeedback.self, forKey: .grading)
            practiceItems = (try? c.decodeIfPresent([AIPracticeItem].self, forKey: .practiceItems)) ?? []
        }
    }

    private static func resolveIntent(
        rawIntent: String?,
        hasSteps: Bool,
        hasPlot: Bool,
        hasGrading: Bool,
        hasPractice: Bool
    ) -> AIAnalysisIntent {
        if let normalized = rawIntent?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
           let parsed = AIAnalysisIntent(rawValue: normalized) {
            return parsed
        }
        if hasGrading { return .grade }
        if hasPractice { return .practice }
        if hasPlot && hasSteps { return .both }
        if hasPlot { return .plot }
        return .solve
    }

    /// 剥离 Markdown 代码块并定位平衡的最外层 `{ ... }` JSON 对象。
    internal static func extractJSONObjectString(from text: String) throws -> String {
        if let fenced = extractCodeFenceContent(from: text),
           let balanced = findBalancedJSONObject(in: fenced) {
            return balanced
        }

        if let balanced = findBalancedJSONObject(in: text) {
            return balanced
        }

        throw AIResponseParserError.jsonNotFound
    }

    private static func extractCodeFenceContent(from text: String) -> String? {
        let pattern = #"```(?:json|JSON)?\s*\n?([\s\S]*?)```"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: []) else {
            return nil
        }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        let matches = regex.matches(in: text, options: [], range: range)
        for match in matches {
            guard match.numberOfRanges >= 2,
                  let contentRange = Range(match.range(at: 1), in: text) else { continue }
            let candidate = String(text[contentRange]).trimmingCharacters(in: .whitespacesAndNewlines)
            if candidate.contains("{") && candidate.contains("}") {
                return candidate
            }
        }
        return nil
    }

    private static func findBalancedJSONObject(in text: String) -> String? {
        var depth = 0
        var inString = false
        var isEscaped = false
        var startIndex: String.Index?

        for idx in text.indices {
            let ch = text[idx]
            if inString {
                if isEscaped {
                    isEscaped = false
                } else if ch == "\\" {
                    isEscaped = true
                } else if ch == "\"" {
                    inString = false
                }
                continue
            }

            if ch == "\"" {
                inString = true
            } else if ch == "{" {
                if depth == 0 {
                    startIndex = idx
                }
                depth += 1
            } else if ch == "}" {
                guard depth > 0 else { continue }
                depth -= 1
                if depth == 0, let start = startIndex {
                    return String(text[start...idx])
                }
            }
        }
        return nil
    }
}
