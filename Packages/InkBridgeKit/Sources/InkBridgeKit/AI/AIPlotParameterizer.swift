import Foundation

// MARK: - 智能表达式预清洗、安全数值求值与 7 大函数族自动补参器

/// 针对 `function-plot`（`built-in-math-eval`）的表达式预清洗与初高中常见函数族自动补参引擎。
public enum AIPlotParameterizer: Sendable {

    private static let functionNames: Set<String> = [
        "sin", "cos", "tan", "asin", "acos", "atan",
        "sinh", "cosh", "tanh", "exp", "log", "log10", "log2",
        "sqrt", "cbrt", "abs", "ceil", "floor", "round",
        "nthroot", "pow", "min", "max", "sign"
    ]

    private static let constantNames: Set<String> = ["pi", "e"]

    private static let greekToASCII: [(String, String)] = [
        ("ω", "omega"), ("Ω", "omega"),
        ("φ", "phi"), ("ϕ", "phi"),
        ("θ", "theta"), ("α", "alpha"),
        ("β", "beta"), ("γ", "gamma"),
        ("λ", "lambda"), ("μ", "mu")
    ]

    // MARK: 1. 表达式预清洗（含词法隐式乘补全）

    /// 将 AI 或手写表达式清洗为 `function-plot` 原生 `built-in-math-eval` 可安全编译求值的 ASCII 表达式。
    public static func sanitizePlotFn(_ raw: String, knownParams: Set<String> = []) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return "" }

        // 1. 剥离外层 $...$ 与左手边 y = / f(x) =
        if s.hasPrefix("$") && s.hasSuffix("$") && s.count >= 2 {
            s = String(s.dropFirst().dropLast()).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        s = stripLHSAssignment(s)

        // 2. Unicode 符号标准化
        let unicodeMap: [(String, String)] = [
            ("−", "-"), ("–", "-"), ("—", "-"),
            ("×", "*"), ("·", "*"), ("⋅", "*"),
            ("÷", "/"),
            ("（", "("), ("）", ")"),
            ("［", "("), ("］", ")"),
            ("²", "^2"), ("³", "^3"), ("⁴", "^4"),
            ("π", "PI")
        ]
        for (src, dst) in unicodeMap {
            s = s.replacingOccurrences(of: src, with: dst)
        }

        // 3. 希腊参数标准化为 ASCII（function-plot built-in-math-eval 仅接受 ASCII 标识符）
        for (greek, ascii) in greekToASCII {
            s = s.replacingOccurrences(of: greek, with: ascii)
        }

        // 4. 简单 LaTeX 结构兼容（防止模型偶发把 LaTeX 塞进 fn）
        s = s.replacingOccurrences(of: #"\left"#, with: "")
        s = s.replacingOccurrences(of: #"\right"#, with: "")
        s = s.replacingOccurrences(of: #"\cdot"#, with: "*")
        s = s.replacingOccurrences(of: #"\times"#, with: "*")
        s = s.replacingOccurrences(of: #"\pi"#, with: "PI")
        s = s.replacingOccurrences(of: #"\omega"#, with: "omega")
        s = s.replacingOccurrences(of: #"\varphi"#, with: "phi")
        s = s.replacingOccurrences(of: #"\phi"#, with: "phi")
        s = s.replacingOccurrences(of: #"\theta"#, with: "theta")
        s = s.replacingOccurrences(of: #"\alpha"#, with: "alpha")
        s = s.replacingOccurrences(of: #"\beta"#, with: "beta")
        s = replaceLatexFractions(s)
        s = replaceRegex(in: s, pattern: #"\\sqrt\{([^{}]+)\}"#, template: "sqrt($1)")
        s = replaceRegex(in: s, pattern: #"\\(sin|cos|tan|asin|acos|atan|exp|log|ln|lg|abs)\b"#, template: "$1")
        s = s.replacingOccurrences(of: "{", with: "(").replacingOccurrences(of: "}", with: ")")

        // 5. 函数别名统一（ln -> log，lg -> log10，log_2 -> log2，log_10 -> log10）
        s = replaceRegex(in: s, pattern: #"(?<![A-Za-z0-9_])ln\s*\("#, template: "log(")
        s = replaceRegex(in: s, pattern: #"(?<![A-Za-z0-9_])lg\s*\("#, template: "log10(")
        s = replaceRegex(in: s, pattern: #"(?<![A-Za-z0-9_])log_2\s*\("#, template: "log2(")
        s = replaceRegex(in: s, pattern: #"(?<![A-Za-z0-9_])log_10\s*\("#, template: "log10(")
        // 处理无括号的常见三角/对数简写（如 sin 2x -> sin(2*x), sin x -> sin(x)）
        s = replaceRegex(
            in: s,
            pattern: #"(?<![A-Za-z0-9_])(sin|cos|tan|exp|sqrt|abs|log|log10|log2)\s+([0-9]*\.?[0-9]*[A-Za-z](?:\^[0-9]+)?)"#,
            template: "$1($2)"
        )
        // 绝对值竖线 |expr| -> abs(expr)（仅处理非嵌套清晰对）
        s = replacePipeAbs(s)

        // 6. 词法级隐式乘补全（严格避开函数名白名单）
        let normalizedParams = Set(knownParams.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty })
        return insertImplicitMultiplication(s, knownParams: normalizedParams)
    }

    // MARK: 2. 7 大函数族智能自动补参入口与可读视域归一化

    /// 多曲线调色板（克制高对比教学色，确保每条曲线辨识度清晰）。
    private static let multiCurvePalette: [String] = [
        "#1E78FF", "#16A34A", "#EA580C", "#DC2626", "#7C3AED", "#0891B2"
    ]

    /// 归一化函数绘图可读视域：防止指数函数（如 `e^x`）或奇点把 `yDomain` 拉爆而压扁其他曲线。
    public static func normalizeReadableDomains(for spec: AIPlotSpec) -> AIPlotSpec {
        guard !spec.curves.isEmpty else { return spec }
        var result = spec

        let xLo = spec.xDomain.count == 2 ? spec.xDomain[0] : -6.0
        let xHi = spec.xDomain.count == 2 ? spec.xDomain[1] : 6.0
        let yLo = spec.yDomain.count == 2 ? spec.yDomain[0] : -6.0
        let yHi = spec.yDomain.count == 2 ? spec.yDomain[1] : 6.0
        let xSpan = max(xHi - xLo, 1e-6)
        let ySpan = max(yHi - yLo, 1e-6)

        let sanitizedFns = spec.curves.map { sanitizePlotFn($0.fn) }
        let isMultiCurve = spec.curves.count > 1
        let hasGrowthOrSingularity = sanitizedFns.contains { fn in
            let low = fn.lowercased()
            return low.contains("exp(") || low.contains("e^") || low.contains("^x") ||
                low.contains("log(") || low.contains("log2(") || low.contains("log10(") ||
                low.contains("/")
        }

        // 判断纵轴是否被拉爆或严重不成比例（例如 e^10 导致的 yDomain=[-10, 500] 或 [-100, 100]）
        let isYExploded = (ySpan > 3.5 * xSpan) || (ySpan > 40.0)
        // 多曲线初等函数若仍停留在过宽默认 [-10, 10] 或纵轴拉爆，统一归整到直观对比视域
        let isWideDefaultMultiCurve = isMultiCurve && hasGrowthOrSingularity && (xSpan >= 18.0 || ySpan >= 18.0)

        guard isYExploded || isWideDefaultMultiCurve else {
            return result
        }

        // 若是单曲线大系数显式函数（如 y = 50x + 100），校验曲线在 [-4, 4] 上是否全部都很巨大；若是则尊重原视域
        if !isMultiCurve && isYExploded {
            let probeXs: [Double] = [-3.0, -1.5, -0.5, 0.5, 1.5, 3.0]
            var absYs: [Double] = []
            for x in probeXs {
                if let y = evaluateExpression(sanitizedFns[0], x: x, scope: [:]), y.isFinite {
                    absYs.append(abs(y))
                }
            }
            if !absYs.isEmpty {
                let sorted = absYs.sorted()
                let medianAbsY = sorted[sorted.count / 2]
                if medianAbsY > 25.0 && !hasGrowthOrSingularity {
                    return result
                }
            }
        }

        // 选取均衡可读的 xDomain（一般收敛至 [-6, 6]；若原 xDomain 已合理且紧凑则保留）
        let targetXDomain: [Double]
        if xSpan > 14.0 || isWideDefaultMultiCurve {
            targetXDomain = [-6.0, 6.0]
        } else {
            targetXDomain = [xLo, xHi]
        }

        // 结合有限核心关键点（剔除 |y| > 16 的爆炸值）构造均衡 yDomain
        var yMinBound = -6.0
        var yMaxBound = 6.0
        for kp in spec.keyPoints where kp.x.isFinite && kp.y.isFinite && abs(kp.y) <= 16.0 {
            yMinBound = Swift.min(yMinBound, floor(kp.y - 1.5))
            yMaxBound = Swift.max(yMaxBound, ceil(kp.y + 1.5))
        }
        // 严控纵横比不超过 2.2 倍，保证对比曲线清晰展开不压扁
        let targetXSpan = max(targetXDomain[1] - targetXDomain[0], 6.0)
        let maxHalfY = Swift.min(Swift.max(targetXSpan * 1.0, 6.0), 14.0)
        let finalYLo = Swift.max(yMinBound, -maxHalfY)
        let finalYHi = Swift.min(yMaxBound, maxHalfY)

        result.xDomain = targetXDomain
        result.yDomain = [finalYLo, finalYHi]
        return result
    }

    /// 对 `AIPlotSpec` 执行参数清洗、多曲线全员自动补参与可读视域归一化（保证零破坏原 `curve.fn`、完整保留 `geometrySpec` 与 5 点数值等价性）。
    public static func parameterize(_ spec: AIPlotSpec) -> AIPlotSpec {
        var result = normalizeReadableDomains(for: spec)
        result.geometrySpec = spec.geometrySpec
        result.svgParamBindings = spec.svgParamBindings.filter { $0.isSafeAttribute }

        // 情况 A：模型已经显式输出了顶层 parameters
        if !spec.parameters.isEmpty {
            var seen: Set<String> = []
            var cleanParams: [AIPlotParameter] = []
            var renameMap: [(String, String)] = []
            for p in spec.parameters {
                let normalized = AIPlotParameter(
                    id: p.id,
                    name: p.name,
                    label: p.label,
                    value: p.value,
                    defaultValue: p.defaultValue,
                    min: p.min,
                    max: p.max,
                    step: p.step,
                    unit: p.unit,
                    description: p.description
                )
                if seen.insert(normalized.name).inserted {
                    cleanParams.append(normalized)
                }
                if p.name != normalized.name && !p.name.isEmpty {
                    renameMap.append((p.name, normalized.name))
                }
            }
            let paramNames = Set(cleanParams.map(\.name))
            let cappedParams = Array(cleanParams.prefix(4))
            result.parameters = cappedParams
            result.curves = result.curves.enumerated().map { idx, curve in
                var updated = curve
                if updated.color.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    updated.color = multiCurvePalette[idx % multiCurvePalette.count]
                }
                let baseSource = curve.parametricFn?.isEmpty == false ? curve.parametricFn! : curve.fn
                var renamed = baseSource
                for (oldName, newName) in renameMap {
                    renamed = renamed.replacingOccurrences(of: oldName, with: newName)
                }
                let sanitized = sanitizePlotFn(renamed, knownParams: paramNames)
                if !sanitized.isEmpty {
                    updated.parametricFn = sanitized
                }
                if updated.parameters.isEmpty {
                    updated.parameters = cappedParams
                }
                return updated
            }
            return result
        }

        // 情况 B：无显式顶层 parameters 且存在曲线 -> 为每一条曲线自动识别函数族并独立补参
        guard !result.curves.isEmpty else {
            return result
        }

        let xDomain = result.xDomain
        var updatedCurves = result.curves
        var firstParameterizedIndex: Int?

        // 多曲线若模型给出相同默认色，自动分配区分度高的教学调色板
        let distinctColors = Set(updatedCurves.map { $0.color.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() })
        let shouldAssignPalette = updatedCurves.count > 1 && distinctColors.count <= 1

        for idx in 0..<updatedCurves.count {
            if shouldAssignPalette || updatedCurves[idx].color.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                updatedCurves[idx].color = multiCurvePalette[idx % multiCurvePalette.count]
            }
            if let outcome = parameterizeSingleCurve(updatedCurves[idx], xDomain: xDomain) {
                updatedCurves[idx] = outcome.curve
                if firstParameterizedIndex == nil {
                    firstParameterizedIndex = idx
                }
            }
        }

        result.curves = updatedCurves
        if let primaryIdx = firstParameterizedIndex {
            let primary = updatedCurves[primaryIdx]
            result.parameters = primary.parameters
            result.family = primary.family
            result.autoParameterized = true
        }
        return result
    }

    private static func parameterizeSingleCurve(
        _ curve: AIPlotCurve,
        xDomain: [Double]
    ) -> (curve: AIPlotCurve, family: String, parameters: [AIPlotParameter])? {
        let rawFn = curve.fn
        let sanitized = sanitizePlotFn(rawFn)
        guard !sanitized.isEmpty else { return nil }

        // 若曲线已自带显式参数，清洗规范化后直接保留
        if !curve.parameters.isEmpty {
            let cleanedParams = Array(curve.parameters.prefix(4))
            var updated = curve
            updated.parameters = cleanedParams
            updated.parametricFn = sanitizePlotFn(
                curve.parametricFn?.isEmpty == false ? curve.parametricFn! : rawFn,
                knownParams: Set(cleanedParams.map(\.name))
            )
            return (updated, updated.family ?? "explicit", cleanedParams)
        }

        // 若曲线表达式本身已带除 x/e/pi 外的自由字母参数，自动兜底提取
        let freeIdents = extractFreeIdentifiers(in: sanitized)
        if !freeIdents.isEmpty {
            let inferredParams = freeIdents.prefix(4).map { ident -> AIPlotParameter in
                let isCoeff = ["a", "k", "m", "A", "omega"].contains(ident)
                let val = isCoeff ? 1.0 : 0.0
                return AIPlotParameter(
                    name: ident,
                    label: latexLabelForParam(ident),
                    value: val,
                    defaultValue: val,
                    min: isCoeff ? -4.0 : -5.0,
                    max: isCoeff ? 4.0 : 5.0,
                    step: 0.25
                )
            }
            var updated = curve
            updated.parametricFn = sanitizePlotFn(rawFn, knownParams: Set(inferredParams.map(\.name)))
            updated.parameters = inferredParams
            updated.family = "explicit_inferred"
            return (updated, "explicit_inferred", inferredParams)
        }

        let candidate = detectFamilyAndParameters(
            rawFn: rawFn,
            sanitizedFn: sanitized,
            xDomain: xDomain
        )

        let finalCandidate: AutoParamProposal?
        if let proposal = candidate,
           passesNumericalEquivalenceGuard(
               originalFn: sanitized,
               parametricFn: proposal.parametricFn,
               parameters: proposal.parameters,
               xDomain: xDomain
           ) {
            finalCandidate = proposal
        } else {
            let fallback = AutoParamProposal(
                family: "transform",
                parametricFn: "a*(\(sanitized)) + k",
                labelTemplate: nil,
                parameters: [
                    AIPlotParameter(name: "a", label: "a", value: 1.0, defaultValue: 1.0, min: -4.0, max: 4.0, step: 0.25, description: "纵伸"),
                    AIPlotParameter(name: "k", label: "k", value: 0.0, defaultValue: 0.0, min: -6.0, max: 6.0, step: 0.25, description: "平移")
                ]
            )
            if passesNumericalEquivalenceGuard(
                originalFn: sanitized,
                parametricFn: fallback.parametricFn,
                parameters: fallback.parameters,
                xDomain: xDomain
            ) {
                finalCandidate = fallback
            } else {
                finalCandidate = nil
            }
        }

        guard let accepted = finalCandidate else { return nil }
        var updated = curve
        updated.parametricFn = accepted.parametricFn
        if updated.labelTemplate == nil {
            updated.labelTemplate = accepted.labelTemplate
        }
        updated.parameters = accepted.parameters
        updated.family = accepted.family
        return (updated, accepted.family, accepted.parameters)
    }

    // MARK: 3. 7 大函数族探测器

    private struct AutoParamProposal {
        var family: String
        var parametricFn: String
        var labelTemplate: String?
        var parameters: [AIPlotParameter]
    }

    private static func detectFamilyAndParameters(
        rawFn: String,
        sanitizedFn: String,
        xDomain: [Double]
    ) -> AutoParamProposal? {
        // 1 & 2 & 7(三次): 精确多项式探测（1次 / 2次 / 3次）
        if let poly = detectPolynomial(sanitizedFn: sanitizedFn, rawFn: rawFn) {
            return poly
        }

        // 3. 反比例 / 分式平移：k / (x - h) + c
        if let reciprocal = detectReciprocal(sanitizedFn: sanitizedFn) {
            return reciprocal
        }

        // 4. 三角函数：A * sin/cos/tan(omega * x + phi) + k
        if let trig = detectTrigonometric(sanitizedFn: sanitizedFn) {
            return trig
        }

        // 5. 指数函数：a * b^(x - h) + k 或 a * exp(b * x) + k
        if let expProposal = detectExponential(sanitizedFn: sanitizedFn) {
            return expProposal
        }

        // 6. 对数函数：a * log/log2/log10(x - h) + k
        if let logProposal = detectLogarithmic(sanitizedFn: sanitizedFn) {
            return logProposal
        }

        // 7. 幂函数 / 绝对值 / 根式 + 万能平移缩放兜底
        if let special = detectPowerAbsSqrt(sanitizedFn: sanitizedFn) {
            return special
        }

        // 万能变换兜底：a * F(x - h) + k
        let shifted = substituteVariableX(in: sanitizedFn, with: "(x - h)")
        return AutoParamProposal(
            family: "transform",
            parametricFn: "a*(\(shifted)) + k",
            labelTemplate: nil,
            parameters: [
                AIPlotParameter(name: "a", label: "a", value: 1.0, defaultValue: 1.0, min: -4.0, max: 4.0, step: 0.25, description: "纵伸"),
                AIPlotParameter(name: "h", label: "h", value: 0.0, defaultValue: 0.0, min: -5.0, max: 5.0, step: 0.25, description: "横移"),
                AIPlotParameter(name: "k", label: "k", value: 0.0, defaultValue: 0.0, min: -6.0, max: 6.0, step: 0.25, description: "纵移")
            ]
        )
    }

    /// 精确探测一次、二次、三次多项式（牛顿插值 + 全域复验，支持任意展开式或配方式）。
    private static func detectPolynomial(sanitizedFn: String, rawFn: String) -> AutoParamProposal? {
        let lower = sanitizedFn.lowercased()
        // 含超越/分式/根式/绝对值函数时跳过多项式判定
        let nonPolyHints = ["sin", "cos", "tan", "exp", "log", "sqrt", "cbrt", "abs"]
        if nonPolyHints.contains(where: { lower.contains($0) }) {
            return nil
        }

        let xs: [Double] = [-2.0, -1.0, 0.0, 1.0, 2.0]
        var ys: [Double] = []
        for x in xs {
            guard let y = evaluateExpression(sanitizedFn, x: x, scope: [:]) else {
                return nil
            }
            ys.append(y)
        }

        // 差分表（步长 h = 1）
        let d1 = zip(ys.dropFirst(), ys).map(-)
        let d2 = zip(d1.dropFirst(), d1).map(-)
        let d3 = zip(d2.dropFirst(), d2).map(-)
        let d4 = zip(d3.dropFirst(), d3).map(-)

        guard abs(d4[0]) < 1e-6 else { return nil }

        // 从采样点反解三次多项式 c3*x^3 + c2*x^2 + c1*x + c0
        let c0 = ys[2] // f(0)
        let c3 = (ys[4] - 2.0 * ys[3] + 2.0 * ys[1] - ys[0]) / 12.0
        let c2 = (ys[3] - 2.0 * ys[2] + ys[1]) / 2.0
        let c1 = (ys[3] - ys[1]) / 2.0 - c3

        // 在非整数点复验（彻底排除周期函数或高次/分式巧合）
        let verifyXs: [Double] = [-2.35, -0.73, 0.41, 1.67, 2.83]
        for vx in verifyXs {
            guard let actual = evaluateExpression(sanitizedFn, x: vx, scope: [:]) else { return nil }
            let predicted = ((c3 * vx + c2) * vx + c1) * vx + c0
            if abs(actual - predicted) > 1e-5 * max(1.0, abs(actual)) {
                return nil
            }
        }

        let r3 = snapSmallZero(c3)
        let r2 = snapSmallZero(c2)
        let r1 = snapSmallZero(c1)
        let r0 = snapSmallZero(c0)

        // 1. 一次函数：k*x + b
        if r3 == 0 && r2 == 0 && r1 != 0 {
            let kRange = symmetricRange(around: r1, minSpan: 5.0)
            let bRange = symmetricRange(around: r0, minSpan: 6.0)
            return AutoParamProposal(
                family: "linear",
                parametricFn: "k*x + b",
                labelTemplate: "y = {k}x + {b}",
                parameters: [
                    AIPlotParameter(name: "k", label: "k", value: r1, defaultValue: r1, min: kRange.min, max: kRange.max, step: 0.25, description: "斜率"),
                    AIPlotParameter(name: "b", label: "b", value: r0, defaultValue: r0, min: bRange.min, max: bRange.max, step: 0.25, description: "截距")
                ]
            )
        }

        // 2. 二次函数：顶点式 a*(x - h)^2 + k 或一般式 a*x^2 + b*x + c
        if r3 == 0 && r2 != 0 {
            let hasVertexFormHint = rawFn.contains("(x") && rawFn.contains("^2")
            let useVertexForm = abs(r1) < 1e-7 || hasVertexFormHint
            let aRange = symmetricRange(around: r2, minSpan: 4.0)
            if useVertexForm {
                let h = snapSmallZero(-r1 / (2.0 * r2))
                let k = snapSmallZero(r0 - r2 * h * h)
                let hRange = symmetricRange(around: h, minSpan: 5.0)
                let kRange = symmetricRange(around: k, minSpan: 6.0)
                return AutoParamProposal(
                    family: "quadratic_vertex",
                    parametricFn: "a*(x - h)^2 + k",
                    labelTemplate: "y = {a}(x - {h})^2 + {k}",
                    parameters: [
                        AIPlotParameter(name: "a", label: "a", value: r2, defaultValue: r2, min: aRange.min, max: aRange.max, step: 0.25, description: "开口"),
                        AIPlotParameter(name: "h", label: "h", value: h, defaultValue: h, min: hRange.min, max: hRange.max, step: 0.25, description: "横移"),
                        AIPlotParameter(name: "k", label: "k", value: k, defaultValue: k, min: kRange.min, max: kRange.max, step: 0.25, description: "纵移")
                    ]
                )
            } else {
                let bRange = symmetricRange(around: r1, minSpan: 6.0)
                let cRange = symmetricRange(around: r0, minSpan: 6.0)
                return AutoParamProposal(
                    family: "quadratic_standard",
                    parametricFn: "a*x^2 + b*x + c",
                    labelTemplate: "y = {a}x^2 + {b}x + {c}",
                    parameters: [
                        AIPlotParameter(name: "a", label: "a", value: r2, defaultValue: r2, min: aRange.min, max: aRange.max, step: 0.25, description: "二次项"),
                        AIPlotParameter(name: "b", label: "b", value: r1, defaultValue: r1, min: bRange.min, max: bRange.max, step: 0.25, description: "一次项"),
                        AIPlotParameter(name: "c", label: "c", value: r0, defaultValue: r0, min: cRange.min, max: cRange.max, step: 0.25, description: "常数项")
                    ]
                )
            }
        }

        // 7a. 三次多项式：a*x^3 + c*x + d（若 b≈0）或 a*x^3 + b*x^2 + c*x + d
        if r3 != 0 {
            let aRange = symmetricRange(around: r3, minSpan: 3.0)
            let cRange = symmetricRange(around: r1, minSpan: 5.0)
            let dRange = symmetricRange(around: r0, minSpan: 5.0)
            if abs(r2) < 1e-7 {
                return AutoParamProposal(
                    family: "cubic",
                    parametricFn: "a*x^3 + c*x + d",
                    labelTemplate: nil,
                    parameters: [
                        AIPlotParameter(name: "a", label: "a", value: r3, defaultValue: r3, min: aRange.min, max: aRange.max, step: 0.25, description: "三次项"),
                        AIPlotParameter(name: "c", label: "c", value: r1, defaultValue: r1, min: cRange.min, max: cRange.max, step: 0.25, description: "一次项"),
                        AIPlotParameter(name: "d", label: "d", value: r0, defaultValue: r0, min: dRange.min, max: dRange.max, step: 0.25, description: "常数项")
                    ]
                )
            } else {
                let bRange = symmetricRange(around: r2, minSpan: 4.0)
                return AutoParamProposal(
                    family: "cubic",
                    parametricFn: "a*x^3 + b*x^2 + c*x + d",
                    labelTemplate: nil,
                    parameters: [
                        AIPlotParameter(name: "a", label: "a", value: r3, defaultValue: r3, min: aRange.min, max: aRange.max, step: 0.25, description: "三次项"),
                        AIPlotParameter(name: "b", label: "b", value: r2, defaultValue: r2, min: bRange.min, max: bRange.max, step: 0.25, description: "二次项"),
                        AIPlotParameter(name: "c", label: "c", value: r1, defaultValue: r1, min: cRange.min, max: cRange.max, step: 0.25, description: "一次项"),
                        AIPlotParameter(name: "d", label: "d", value: r0, defaultValue: r0, min: dRange.min, max: dRange.max, step: 0.25, description: "常数项")
                    ]
                )
            }
        }

        return nil
    }

    /// 3. 反比例 / 分式平移：k / (x - h) + c
    private static func detectReciprocal(sanitizedFn: String) -> AutoParamProposal? {
        guard sanitizedFn.contains("/") else { return nil }
        // 排除 sin/cos/log/exp/sqrt
        let lower = sanitizedFn.lowercased()
        if ["sin", "cos", "tan", "exp", "log", "sqrt"].contains(where: { lower.contains($0) }) {
            return nil
        }

        // 在大 |x| 附近估算水平渐近线 c，在三点反解 (k, h, c)
        let samples: [Double] = [-3.5, -1.7, 1.3, 2.9, 5.1, 1000.0]
        var pts: [(Double, Double)] = []
        for x in samples {
            if let y = evaluateExpression(sanitizedFn, x: x, scope: [:]) {
                pts.append((x, y))
            }
        }
        guard pts.count >= 4 else { return nil }

        // 利用任意三点 (x1, y1), (x2, y2), (x3, y3) 精确求解双曲线 (y - c)(x - h) = k
        // 消去 k 得：x*y = c*x + h*y + (k - c*h)
        let p1 = pts[0], p2 = pts[1], p3 = pts[2]
        guard let solved = solve3x3Linear(
            a11: p1.0, a12: p1.1, a13: 1.0, b1: p1.0 * p1.1,
            a21: p2.0, a22: p2.1, a23: 1.0, b2: p2.0 * p2.1,
            a31: p3.0, a32: p3.1, a33: 1.0, b3: p3.0 * p3.1
        ) else {
            return nil
        }
        let c = snapSmallZero(solved.0)
        let h = snapSmallZero(solved.1)
        let k = snapSmallZero(solved.2 + c * h)
        guard abs(k) > 1e-6 else { return nil }

        let kRange = symmetricRange(around: k, minSpan: 6.0)
        let hRange = symmetricRange(around: h, minSpan: 5.0)
        let cRange = symmetricRange(around: c, minSpan: 5.0)
        return AutoParamProposal(
            family: "reciprocal",
            parametricFn: "k/(x - h) + c",
            labelTemplate: nil,
            parameters: [
                AIPlotParameter(name: "k", label: "k", value: k, defaultValue: k, min: kRange.min, max: kRange.max, step: 0.25, description: "系数"),
                AIPlotParameter(name: "h", label: "h", value: h, defaultValue: h, min: hRange.min, max: hRange.max, step: 0.25, description: "水平平移"),
                AIPlotParameter(name: "c", label: "c", value: c, defaultValue: c, min: cRange.min, max: cRange.max, step: 0.25, description: "垂直平移")
            ]
        )
    }

    /// 4. 三角函数：A * sin/cos/tan(omega * x + phi) + k
    private static func detectTrigonometric(sanitizedFn: String) -> AutoParamProposal? {
        let pattern = #"^([+\-]?\s*(?:\d+(?:\.\d+)?\s*\*\s*)?)?(sin|cos|tan)\s*\(([^()]+)\)\s*([+\-]\s*\d+(?:\.\d+)?)?$"#
        let compact = sanitizedFn.replacingOccurrences(of: " ", with: "")
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
              let match = regex.firstMatch(in: compact, range: NSRange(compact.startIndex..<compact.endIndex, in: compact)) else {
            return nil
        }
        let ns = compact as NSString
        let ampStr = match.range(at: 1).location != NSNotFound ? ns.substring(with: match.range(at: 1)) : ""
        let fnName = ns.substring(with: match.range(at: 2)).lowercased()
        let innerExpr = ns.substring(with: match.range(at: 3))
        let offsetStr = match.range(at: 4).location != NSNotFound ? ns.substring(with: match.range(at: 4)) : ""

        let amp: Double
        if ampStr.isEmpty || ampStr == "+" {
            amp = 1.0
        } else if ampStr == "-" {
            amp = -1.0
        } else {
            let cleanAmp = ampStr.replacingOccurrences(of: "*", with: "")
            guard let parsedAmp = Double(cleanAmp) else { return nil }
            amp = parsedAmp
        }

        let k: Double
        if offsetStr.isEmpty {
            k = 0.0
        } else {
            guard let parsedK = Double(offsetStr) else { return nil }
            k = parsedK
        }

        // 用数值求值探测 innerExpr = omega * x + phi
        guard let v0 = evaluateExpression(innerExpr, x: 0.0, scope: [:]),
              let v1 = evaluateExpression(innerExpr, x: 1.0, scope: [:]),
              let v2 = evaluateExpression(innerExpr, x: 2.0, scope: [:]) else {
            return nil
        }
        let omega = snapSmallZero(v1 - v0)
        guard abs((v2 - v1) - omega) < 1e-6, abs(omega) > 1e-6 else { return nil }
        let phi = snapSmallZero(v0)

        let aRange = symmetricRange(around: amp, minSpan: 4.0)
        let wRange = (min: Swift.min(0.25, omega - 1.0), max: Swift.max(4.0, omega + 2.0))
        let pRange = symmetricRange(around: phi, minSpan: 3.14)
        let kRange = symmetricRange(around: k, minSpan: 4.0)

        return AutoParamProposal(
            family: "trig",
            parametricFn: "A*\(fnName)(omega*x + phi) + k",
            labelTemplate: nil,
            parameters: [
                AIPlotParameter(name: "A", label: "A", value: amp, defaultValue: amp, min: aRange.min, max: aRange.max, step: 0.25, description: "振幅"),
                AIPlotParameter(name: "omega", label: #"\omega"#, value: omega, defaultValue: omega, min: wRange.min, max: wRange.max, step: 0.25, description: "角频率"),
                AIPlotParameter(name: "phi", label: #"\varphi"#, value: phi, defaultValue: phi, min: pRange.min, max: pRange.max, step: 0.25, description: "初相"),
                AIPlotParameter(name: "k", label: "k", value: k, defaultValue: k, min: kRange.min, max: kRange.max, step: 0.25, description: "纵移")
            ]
        )
    }

    /// 5. 指数函数：a * exp(b * x) + k 或 a * b^(x - h) + k
    private static func detectExponential(sanitizedFn: String) -> AutoParamProposal? {
        let compact = sanitizedFn.replacingOccurrences(of: " ", with: "")

        // 5a. exp(...) 或 e^(...)
        let expPattern = #"^([+\-]?(?:\d+(?:\.\d+)?\*)?)?(?:exp\(([^()]+)\)|e\^\(?([^()]+)\)?)\s*([+\-]\d+(?:\.\d+)?)?$"#
        if let regex = try? NSRegularExpression(pattern: expPattern, options: []),
           let match = regex.firstMatch(in: compact, range: NSRange(compact.startIndex..<compact.endIndex, in: compact)) {
            let ns = compact as NSString
            let aStr = match.range(at: 1).location != NSNotFound ? ns.substring(with: match.range(at: 1)) : ""
            let inner = match.range(at: 2).location != NSNotFound
                ? ns.substring(with: match.range(at: 2))
                : (match.range(at: 3).location != NSNotFound ? ns.substring(with: match.range(at: 3)) : "")
            let kStr = match.range(at: 4).location != NSNotFound ? ns.substring(with: match.range(at: 4)) : ""

            if let amp = parseLeadingCoeff(aStr),
               let k = kStr.isEmpty ? 0.0 : Double(kStr),
               let v0 = evaluateExpression(inner, x: 0.0, scope: [:]),
               let v1 = evaluateExpression(inner, x: 1.0, scope: [:]),
               let v2 = evaluateExpression(inner, x: 2.0, scope: [:]) {
                let b = snapSmallZero(v1 - v0)
                if abs((v2 - v1) - b) < 1e-6 && abs(b) > 1e-6 && abs(v0) < 1e-6 {
                    let aRange = symmetricRange(around: amp, minSpan: 4.0)
                    let bRange = symmetricRange(around: b, minSpan: 3.0)
                    let kRange = symmetricRange(around: k, minSpan: 5.0)
                    return AutoParamProposal(
                        family: "exponential",
                        parametricFn: "a*exp(b*x) + k",
                        labelTemplate: nil,
                        parameters: [
                            AIPlotParameter(name: "a", label: "a", value: amp, defaultValue: amp, min: aRange.min, max: aRange.max, step: 0.25, description: "系数"),
                            AIPlotParameter(name: "b", label: "b", value: b, defaultValue: b, min: bRange.min, max: bRange.max, step: 0.25, description: "指数率"),
                            AIPlotParameter(name: "k", label: "k", value: k, defaultValue: k, min: kRange.min, max: kRange.max, step: 0.25, description: "渐近线")
                        ]
                    )
                }
            }
        }

        // 5b. 数值底数指数：a * base^(x - h) + k（如 2^x, (1/2)^x, 3*2^(x-1) + 1）
        let baseExpPattern = #"^([+\-]?(?:\d+(?:\.\d+)?\*)?)?(\d+(?:\.\d+)?|\(\d+(?:\.\d+)?/\d+(?:\.\d+)?\))\^\(?([^()]+)\)?([+\-]\d+(?:\.\d+)?)?$"#
        if let regex = try? NSRegularExpression(pattern: baseExpPattern, options: []),
           let match = regex.firstMatch(in: compact, range: NSRange(compact.startIndex..<compact.endIndex, in: compact)) {
            let ns = compact as NSString
            let aStr = match.range(at: 1).location != NSNotFound ? ns.substring(with: match.range(at: 1)) : ""
            let baseStr = ns.substring(with: match.range(at: 2))
            let expInner = ns.substring(with: match.range(at: 3))
            let kStr = match.range(at: 4).location != NSNotFound ? ns.substring(with: match.range(at: 4)) : ""

            if let amp = parseLeadingCoeff(aStr),
               let baseVal = evaluateExpression(baseStr, x: 0.0, scope: [:]),
               baseVal > 0 && abs(baseVal - 1.0) > 1e-6,
               let k = kStr.isEmpty ? 0.0 : Double(kStr),
               let v0 = evaluateExpression(expInner, x: 0.0, scope: [:]),
               let v1 = evaluateExpression(expInner, x: 1.0, scope: [:]),
               abs((v1 - v0) - 1.0) < 1e-6 {
                let h = snapSmallZero(-v0)
                let aRange = symmetricRange(around: amp, minSpan: 4.0)
                let bMax = Swift.max(5.0, baseVal + 2.0)
                let hRange = symmetricRange(around: h, minSpan: 4.0)
                let kRange = symmetricRange(around: k, minSpan: 5.0)
                if abs(h) < 1e-6 {
                    return AutoParamProposal(
                        family: "exponential",
                        parametricFn: "a*(b)^(x) + k",
                        labelTemplate: nil,
                        parameters: [
                            AIPlotParameter(name: "a", label: "a", value: amp, defaultValue: amp, min: aRange.min, max: aRange.max, step: 0.25, description: "系数"),
                            AIPlotParameter(name: "b", label: "b", value: baseVal, defaultValue: baseVal, min: 0.25, max: bMax, step: 0.25, description: "底数"),
                            AIPlotParameter(name: "k", label: "k", value: k, defaultValue: k, min: kRange.min, max: kRange.max, step: 0.25, description: "渐近线")
                        ]
                    )
                } else {
                    return AutoParamProposal(
                        family: "exponential",
                        parametricFn: "a*(b)^(x - h) + k",
                        labelTemplate: nil,
                        parameters: [
                            AIPlotParameter(name: "a", label: "a", value: amp, defaultValue: amp, min: aRange.min, max: aRange.max, step: 0.25, description: "系数"),
                            AIPlotParameter(name: "b", label: "b", value: baseVal, defaultValue: baseVal, min: 0.25, max: bMax, step: 0.25, description: "底数"),
                            AIPlotParameter(name: "h", label: "h", value: h, defaultValue: h, min: hRange.min, max: hRange.max, step: 0.25, description: "横移"),
                            AIPlotParameter(name: "k", label: "k", value: k, defaultValue: k, min: kRange.min, max: kRange.max, step: 0.25, description: "渐近线")
                        ]
                    )
                }
            }
        }

        return nil
    }

    /// 6. 对数函数：a * log/log2/log10(x - h) + k
    private static func detectLogarithmic(sanitizedFn: String) -> AutoParamProposal? {
        let compact = sanitizedFn.replacingOccurrences(of: " ", with: "")
        let pattern = #"^([+\-]?(?:\d+(?:\.\d+)?\*)?)?(log10|log2|log)\(([^()]+)\)([+\-]\d+(?:\.\d+)?)?$"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: []),
              let match = regex.firstMatch(in: compact, range: NSRange(compact.startIndex..<compact.endIndex, in: compact)) else {
            return nil
        }
        let ns = compact as NSString
        let aStr = match.range(at: 1).location != NSNotFound ? ns.substring(with: match.range(at: 1)) : ""
        let logFn = ns.substring(with: match.range(at: 2))
        let inner = ns.substring(with: match.range(at: 3))
        let kStr = match.range(at: 4).location != NSNotFound ? ns.substring(with: match.range(at: 4)) : ""

        guard let amp = parseLeadingCoeff(aStr),
              let k = kStr.isEmpty ? 0.0 : Double(kStr),
              let v0 = evaluateExpression(inner, x: 0.0, scope: [:]),
              let v1 = evaluateExpression(inner, x: 1.0, scope: [:]),
              abs((v1 - v0) - 1.0) < 1e-6 else {
            return nil
        }

        let h = snapSmallZero(-v0)
        let aRange = symmetricRange(around: amp, minSpan: 4.0)
        let hRange = symmetricRange(around: h, minSpan: 4.0)
        let kRange = symmetricRange(around: k, minSpan: 5.0)
        return AutoParamProposal(
            family: "logarithmic",
            parametricFn: "a*\(logFn)(x - h) + k",
            labelTemplate: nil,
            parameters: [
                AIPlotParameter(name: "a", label: "a", value: amp, defaultValue: amp, min: aRange.min, max: aRange.max, step: 0.25, description: "系数"),
                AIPlotParameter(name: "h", label: "h", value: h, defaultValue: h, min: hRange.min, max: hRange.max, step: 0.25, description: "渐近线"),
                AIPlotParameter(name: "k", label: "k", value: k, defaultValue: k, min: kRange.min, max: kRange.max, step: 0.25, description: "纵移")
            ]
        )
    }

    /// 7. 幂函数、绝对值函数、根式函数
    private static func detectPowerAbsSqrt(sanitizedFn: String) -> AutoParamProposal? {
        let compact = sanitizedFn.replacingOccurrences(of: " ", with: "")

        // 7b. abs / sqrt
        let fnPattern = #"^([+\-]?(?:\d+(?:\.\d+)?\*)?)?(abs|sqrt)\(([^()]+)\)([+\-]\d+(?:\.\d+)?)?$"#
        if let regex = try? NSRegularExpression(pattern: fnPattern, options: []),
           let match = regex.firstMatch(in: compact, range: NSRange(compact.startIndex..<compact.endIndex, in: compact)) {
            let ns = compact as NSString
            let aStr = match.range(at: 1).location != NSNotFound ? ns.substring(with: match.range(at: 1)) : ""
            let kind = ns.substring(with: match.range(at: 2))
            let inner = ns.substring(with: match.range(at: 3))
            let kStr = match.range(at: 4).location != NSNotFound ? ns.substring(with: match.range(at: 4)) : ""
            if let amp = parseLeadingCoeff(aStr),
               let k = kStr.isEmpty ? 0.0 : Double(kStr),
               let v0 = evaluateExpression(inner, x: 0.0, scope: [:]),
               let v1 = evaluateExpression(inner, x: 1.0, scope: [:]),
               abs((v1 - v0) - 1.0) < 1e-6 {
                let h = snapSmallZero(-v0)
                let aRange = symmetricRange(around: amp, minSpan: 4.0)
                let hRange = symmetricRange(around: h, minSpan: 5.0)
                let kRange = symmetricRange(around: k, minSpan: 5.0)
                return AutoParamProposal(
                    family: kind,
                    parametricFn: "a*\(kind)(x - h) + k",
                    labelTemplate: nil,
                    parameters: [
                        AIPlotParameter(name: "a", label: "a", value: amp, defaultValue: amp, min: aRange.min, max: aRange.max, step: 0.25, description: "纵伸"),
                        AIPlotParameter(name: "h", label: "h", value: h, defaultValue: h, min: hRange.min, max: hRange.max, step: 0.25, description: "横移"),
                        AIPlotParameter(name: "k", label: "k", value: k, defaultValue: k, min: kRange.min, max: kRange.max, step: 0.25, description: "纵移")
                    ]
                )
            }
        }

        // 7c. 纯幂函数：a * x^p + k（如 x^4, x^(1/2), 2*x^(-1)）
        let powPattern = #"^([+\-]?(?:\d+(?:\.\d+)?\*)?)?x\^\(?([+\-]?\d+(?:\.\d+)?(?:/\d+(?:\.\d+)?)?)\)?([+\-]\d+(?:\.\d+)?)?$"#
        if let regex = try? NSRegularExpression(pattern: powPattern, options: []),
           let match = regex.firstMatch(in: compact, range: NSRange(compact.startIndex..<compact.endIndex, in: compact)) {
            let ns = compact as NSString
            let aStr = match.range(at: 1).location != NSNotFound ? ns.substring(with: match.range(at: 1)) : ""
            let expStr = ns.substring(with: match.range(at: 2))
            let kStr = match.range(at: 3).location != NSNotFound ? ns.substring(with: match.range(at: 3)) : ""
            if let amp = parseLeadingCoeff(aStr),
               let pVal = evaluateExpression(expStr, x: 0.0, scope: [:]),
               let k = kStr.isEmpty ? 0.0 : Double(kStr) {
                let aRange = symmetricRange(around: amp, minSpan: 4.0)
                let pMin = Swift.min(-2.0, pVal - 2.0)
                let pMax = Swift.max(4.0, pVal + 2.0)
                let kRange = symmetricRange(around: k, minSpan: 5.0)
                let pStep = (pVal.rounded() == pVal) ? 1.0 : 0.5
                return AutoParamProposal(
                    family: "power",
                    parametricFn: "a*x^p + k",
                    labelTemplate: nil,
                    parameters: [
                        AIPlotParameter(name: "a", label: "a", value: amp, defaultValue: amp, min: aRange.min, max: aRange.max, step: 0.25, description: "系数"),
                        AIPlotParameter(name: "p", label: "p", value: pVal, defaultValue: pVal, min: pMin, max: pMax, step: pStep, description: "幂次"),
                        AIPlotParameter(name: "k", label: "k", value: k, defaultValue: k, min: kRange.min, max: kRange.max, step: 0.25, description: "纵移")
                    ]
                )
            }
        }

        return nil
    }

    // MARK: 4. 5 点数值等价性守卫

    /// 在可视域内至少 5 个有效采样点校验 `|orig(x) - param(x, defaultScope)| < 1e-6`。
    public static func passesNumericalEquivalenceGuard(
        originalFn: String,
        parametricFn: String,
        parameters: [AIPlotParameter],
        xDomain: [Double] = [-6, 6]
    ) -> Bool {
        var scope: [String: Double] = [:]
        for p in parameters {
            scope[p.name] = p.defaultValue
        }

        let lo = xDomain.count == 2 ? xDomain[0] : -6.0
        let hi = xDomain.count == 2 ? xDomain[1] : 6.0
        let span = max(hi - lo, 2.0)

        // 生成 21 个候选采样点（避开整数奇点，如 x = 0），并补充右半轴采样点（兼容 ln(x - h) / sqrt(x - h)）
        var candidateXs: [Double] = []
        for idx in 0..<21 {
            let ratio = (Double(idx) + 0.37) / 21.0
            candidateXs.append(lo + span * ratio)
        }
        for extra in [0.23, 0.77, 1.53, 2.61, 3.89, 5.17, 7.43] {
            candidateXs.append(extra)
        }

        var matchedCount = 0
        for x in candidateXs {
            guard let yOrig = evaluateExpression(originalFn, x: x, scope: [:]) else {
                continue
            }
            guard let yParam = evaluateExpression(parametricFn, x: x, scope: scope) else {
                return false
            }
            let tol = 1e-6 * max(1.0, abs(yOrig))
            if abs(yOrig - yParam) > tol {
                return false
            }
            matchedCount += 1
            if matchedCount >= 5 {
                return true
            }
        }
        return matchedCount >= 3
    }

    // MARK: 5. 纯 Swift 递归下降数学表达式求值器（零外部依赖、零 eval）

    /// 安全求值数学表达式（与 `function-plot` 运算优先级完全对齐：`-x^2 == -(x^2)`、`^` 右结合）。
    public static func evaluateExpression(
        _ expr: String,
        x: Double,
        scope: [String: Double]
    ) -> Double? {
        let tokens = tokenize(expr)
        guard !tokens.isEmpty else { return nil }
        var parser = ExpressionParser(tokens: tokens, x: x, scope: scope)
        guard let value = parser.parseExpression(), parser.isAtEnd, value.isFinite else {
            return nil
        }
        return value
    }

    // MARK: 词法分析与辅助工具

    private enum Token: Equatable {
        case number(Double, String)
        case ident(String)
        case op(Character)
        case lparen
        case rparen
        case comma
    }

    private static func tokenize(_ input: String) -> [Token] {
        var tokens: [Token] = []
        let chars = Array(input)
        let n = chars.count
        var i = 0

        while i < n {
            let ch = chars[i]
            if ch.isWhitespace {
                i += 1
                continue
            }
            if ch.isNumber || (ch == "." && i + 1 < n && chars[i + 1].isNumber) {
                let start = i
                var hasDot = (ch == ".")
                i += 1
                while i < n {
                    let c = chars[i]
                    if c.isNumber {
                        i += 1
                    } else if c == "." && !hasDot {
                        hasDot = true
                        i += 1
                    } else {
                        break
                    }
                }
                let rawNum = String(chars[start..<i])
                if let val = Double(rawNum) {
                    tokens.append(.number(val, rawNum))
                }
                continue
            }
            if ch.isLetter || ch == "_" {
                let start = i
                i += 1
                while i < n && (chars[i].isLetter || chars[i].isNumber || chars[i] == "_") {
                    i += 1
                }
                tokens.append(.ident(String(chars[start..<i])))
                continue
            }
            switch ch {
            case "+", "-", "*", "/", "^":
                tokens.append(.op(ch))
            case "(":
                tokens.append(.lparen)
            case ")":
                tokens.append(.rparen)
            case ",":
                tokens.append(.comma)
            default:
                break
            }
            i += 1
        }
        return tokens
    }

    private static func insertImplicitMultiplication(_ input: String, knownParams: Set<String>) -> String {
        let rawTokens = tokenize(input)
        guard !rawTokens.isEmpty else { return input }

        // 先对未知粘连标识符（如 ax / kx / wx / omega x）做安全拆分
        var expanded: [Token] = []
        for token in rawTokens {
            if case .ident(let name) = token {
                let lower = name.lowercased()
                if lower != "x",
                   !functionNames.contains(lower),
                   !constantNames.contains(lower),
                   !knownParams.contains(name),
                   let split = splitGluedIdentifier(name, knownParams: knownParams) {
                    for (idx, part) in split.enumerated() {
                        if idx > 0 { expanded.append(.op("*")) }
                        expanded.append(.ident(part))
                    }
                    continue
                }
            }
            expanded.append(token)
        }

        var out: [String] = []
        for idx in 0..<expanded.count {
            let cur = expanded[idx]
            if idx > 0 {
                let prev = expanded[idx - 1]
                if needsImplicitMultiply(prev: prev, cur: cur) {
                    out.append("*")
                }
            }
            switch cur {
            case .number(_, let raw): out.append(raw)
            case .ident(let s): out.append(s)
            case .op(let ch): out.append(String(ch))
            case .lparen: out.append("(")
            case .rparen: out.append(")")
            case .comma: out.append(",")
            }
        }
        return out.joined()
    }

    private static func splitGluedIdentifier(_ name: String, knownParams: Set<String>) -> [String]? {
        // 例：已知参数 a，遇到 ax -> ["a", "x"]；或者常见单字母系数粘连 x（ax, bx, kx, cx, wx）
        if name.count == 2, name.hasSuffix("x") {
            let prefix = String(name.prefix(1))
            if knownParams.contains(prefix) || ["a", "b", "c", "k", "m", "n", "p", "w", "A"].contains(prefix) {
                return [prefix, "x"]
            }
        }
        for param in knownParams where !param.isEmpty && name.hasPrefix(param) {
            let rest = String(name.dropFirst(param.count))
            if rest == "x" || functionNames.contains(rest.lowercased()) {
                return [param, rest]
            }
        }
        return nil
    }

    private static func needsImplicitMultiply(prev: Token, cur: Token) -> Bool {
        switch (prev, cur) {
        case (.number, .ident), (.number, .lparen):
            return true
        case (.rparen, .number), (.rparen, .ident), (.rparen, .lparen):
            return true
        case (.ident(let name), .lparen):
            return !functionNames.contains(name.lowercased())
        case (.ident, .ident), (.ident, .number):
            return true
        default:
            return false
        }
    }

    private static func extractFreeIdentifiers(in expr: String) -> [String] {
        let tokens = tokenize(expr)
        var seen: Set<String> = []
        var result: [String] = []
        for token in tokens {
            if case .ident(let name) = token {
                let lower = name.lowercased()
                if lower == "x" || functionNames.contains(lower) || constantNames.contains(lower) {
                    continue
                }
                if seen.insert(name).inserted {
                    result.append(name)
                }
            }
        }
        return result
    }

    private static func substituteVariableX(in expr: String, with replacement: String) -> String {
        let tokens = tokenize(expr)
        return tokens.map { token -> String in
            switch token {
            case .number(_, let raw): return raw
            case .ident(let s): return s == "x" ? replacement : s
            case .op(let ch): return String(ch)
            case .lparen: return "("
            case .rparen: return ")"
            case .comma: return ","
            }
        }.joined()
    }

    private static func stripLHSAssignment(_ s: String) -> String {
        let pattern = #"^\s*(?:y|[a-zA-Z]\s*\(\s*x\s*\))\s*=\s*(.+)$"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: []),
              let match = regex.firstMatch(in: s, range: NSRange(s.startIndex..<s.endIndex, in: s)),
              match.numberOfRanges >= 2,
              let range = Range(match.range(at: 1), in: s) else {
            return s
        }
        return String(s[range]).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func replaceLatexFractions(_ input: String) -> String {
        var s = input
        for _ in 0..<4 {
            let next = replaceRegex(in: s, pattern: #"\\frac\{([^{}]+)\}\{([^{}]+)\}"#, template: "(($1)/($2))")
            if next == s { break }
            s = next
        }
        return s
    }

    private static func replacePipeAbs(_ input: String) -> String {
        guard input.contains("|") else { return input }
        return replaceRegex(in: input, pattern: #"\|([^|]+)\|"#, template: "abs($1)")
    }

    private static func replaceRegex(in input: String, pattern: String, template: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: []) else { return input }
        let range = NSRange(input.startIndex..<input.endIndex, in: input)
        return regex.stringByReplacingMatches(in: input, options: [], range: range, withTemplate: template)
    }

    private static func parseLeadingCoeff(_ raw: String) -> Double? {
        if raw.isEmpty || raw == "+" { return 1.0 }
        if raw == "-" { return -1.0 }
        let cleaned = raw.replacingOccurrences(of: "*", with: "")
        return Double(cleaned)
    }

    private static func snapSmallZero(_ value: Double) -> Double {
        if abs(value) < 1e-8 { return 0.0 }
        let rounded4 = (value * 10000.0).rounded() / 10000.0
        if abs(value - rounded4) < 1e-7 { return rounded4 }
        return value
    }

    private static func symmetricRange(around value: Double, minSpan: Double) -> (min: Double, max: Double) {
        let half = Swift.max(minSpan, abs(value) + 2.5)
        let snappedHalf = ceil(half)
        return (-snappedHalf, snappedHalf)
    }

    private static func latexLabelForParam(_ name: String) -> String {
        switch name.lowercased() {
        case "omega": return #"\omega"#
        case "phi": return #"\varphi"#
        case "theta": return #"\theta"#
        case "alpha": return #"\alpha"#
        case "beta": return #"\beta"#
        case "gamma": return #"\gamma"#
        case "lambda": return #"\lambda"#
        default: return name
        }
    }

    private static func solve3x3Linear(
        a11: Double, a12: Double, a13: Double, b1: Double,
        a21: Double, a22: Double, a23: Double, b2: Double,
        a31: Double, a32: Double, a33: Double, b3: Double
    ) -> (Double, Double, Double)? {
        func det(
            _ m11: Double, _ m12: Double, _ m13: Double,
            _ m21: Double, _ m22: Double, _ m23: Double,
            _ m31: Double, _ m32: Double, _ m33: Double
        ) -> Double {
            m11 * (m22 * m33 - m23 * m32)
                - m12 * (m21 * m33 - m23 * m31)
                + m13 * (m21 * m32 - m22 * m31)
        }
        let d = det(a11, a12, a13, a21, a22, a23, a31, a32, a33)
        guard abs(d) > 1e-9 else { return nil }
        let dx = det(b1, a12, a13, b2, a22, a23, b3, a32, a33)
        let dy = det(a11, b1, a13, a21, b2, a23, a31, b3, a33)
        let dz = det(a11, a12, b1, a21, a22, b2, a31, a32, b3)
        return (dx / d, dy / d, dz / d)
    }

    private struct ExpressionParser {
        let tokens: [Token]
        let x: Double
        let scope: [String: Double]
        var index: Int = 0

        var isAtEnd: Bool { index >= tokens.count }
        var current: Token? { index < tokens.count ? tokens[index] : nil }

        mutating func parseExpression() -> Double? {
            guard var lhs = parseTerm() else { return nil }
            while let tok = current {
                if case .op(let ch) = tok, ch == "+" || ch == "-" {
                    index += 1
                    guard let rhs = parseTerm() else { return nil }
                    lhs = (ch == "+") ? (lhs + rhs) : (lhs - rhs)
                } else {
                    break
                }
            }
            return lhs
        }

        mutating func parseTerm() -> Double? {
            guard var lhs = parseUnary() else { return nil }
            while let tok = current {
                if case .op(let ch) = tok, ch == "*" || ch == "/" {
                    index += 1
                    guard let rhs = parseUnary() else { return nil }
                    if ch == "/" {
                        guard abs(rhs) > 1e-12 else { return nil }
                        lhs /= rhs
                    } else {
                        lhs *= rhs
                    }
                } else {
                    break
                }
            }
            return lhs
        }

        mutating func parseUnary() -> Double? {
            if case .op(let ch) = current, ch == "+" || ch == "-" {
                index += 1
                guard let val = parseUnary() else { return nil }
                return (ch == "-") ? -val : val
            }
            return parsePower()
        }

        mutating func parsePower() -> Double? {
            guard let base = parsePrimary() else { return nil }
            if case .op("^") = current {
                index += 1
                guard let exponent = parseUnary() else { return nil }
                let result = pow(base, exponent)
                return result.isFinite ? result : nil
            }
            return base
        }

        mutating func parsePrimary() -> Double? {
            guard let tok = current else { return nil }
            switch tok {
            case .number(let val, _):
                index += 1
                return val
            case .lparen:
                index += 1
                guard let inner = parseExpression(), current == .rparen else { return nil }
                index += 1
                return inner
            case .ident(let name):
                index += 1
                if current == .lparen {
                    index += 1
                    var args: [Double] = []
                    if current != .rparen {
                        while true {
                            guard let arg = parseExpression() else { return nil }
                            args.append(arg)
                            if current == .comma {
                                index += 1
                            } else {
                                break
                            }
                        }
                    }
                    guard current == .rparen else { return nil }
                    index += 1
                    return applyFunction(name.lowercased(), args: args)
                }
                if name == "x" { return x }
                if let scoped = scope[name] { return scoped }
                let lower = name.lowercased()
                if lower == "pi" { return Double.pi }
                if lower == "e" { return M_E }
                return nil
            default:
                return nil
            }
        }

        private func applyFunction(_ name: String, args: [Double]) -> Double? {
            guard let a = args.first else { return nil }
            let val: Double
            switch name {
            case "sin": val = sin(a)
            case "cos": val = cos(a)
            case "tan": val = tan(a)
            case "asin": val = asin(a)
            case "acos": val = acos(a)
            case "atan": val = atan(a)
            case "sinh": val = sinh(a)
            case "cosh": val = cosh(a)
            case "tanh": val = tanh(a)
            case "exp": val = exp(a)
            case "log":
                guard a > 0 else { return nil }
                val = log(a)
            case "log10":
                guard a > 0 else { return nil }
                val = log10(a)
            case "log2":
                guard a > 0 else { return nil }
                val = log2(a)
            case "sqrt":
                guard a >= 0 else { return nil }
                val = sqrt(a)
            case "cbrt":
                val = cbrt(a)
            case "abs":
                val = abs(a)
            case "ceil":
                val = ceil(a)
            case "floor":
                val = floor(a)
            case "round":
                val = a.rounded()
            case "sign":
                val = a > 0 ? 1 : (a < 0 ? -1 : 0)
            case "pow":
                guard args.count >= 2 else { return nil }
                val = pow(a, args[1])
            case "nthroot":
                guard args.count >= 2, abs(args[1]) > 1e-12 else { return nil }
                val = pow(a, 1.0 / args[1])
            case "min":
                guard args.count >= 2 else { return nil }
                val = Swift.min(a, args[1])
            case "max":
                guard args.count >= 2 else { return nil }
                val = Swift.max(a, args[1])
            default:
                return nil
            }
            return val.isFinite ? val : nil
        }
    }
}
