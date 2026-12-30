import Foundation

// MARK: - 离线静态资源相对路径配置

/// 离线 KaTeX、function-plot 与 JSXGraph 本地资源相对路径（清晰区分 Swift 包默认路径与 iPad App Bundle 路径）。
public struct AIMathCardAssetPaths: Hashable, Sendable {
    public var katexCSSPath: String
    public var katexJSPath: String
    public var functionPlotJSPath: String
    public var jsxGraphJSPath: String
    public var jsxGraphCSSPath: String

    public init(
        katexCSSPath: String = "vendor/katex/katex.min.css",
        katexJSPath: String = "vendor/katex/katex.min.js",
        functionPlotJSPath: String = "vendor/function-plot/function-plot.js",
        jsxGraphJSPath: String = "vendor/jsxgraph/jsxgraphcore.js",
        jsxGraphCSSPath: String = "vendor/jsxgraph/jsxgraph.css"
    ) {
        self.katexCSSPath = katexCSSPath
        self.katexJSPath = katexJSPath
        self.functionPlotJSPath = functionPlotJSPath
        self.jsxGraphJSPath = jsxGraphJSPath
        self.jsxGraphCSSPath = jsxGraphCSSPath
    }

    /// Swift 包与桌面预览默认路径（含 `vendor/` 前缀）。
    public static let standard = AIMathCardAssetPaths()

    /// iPad App 主包资源路径（相对 `Bundle.main.resourceURL`，无 `vendor/` 前缀）。
    public static let appBundle = AIMathCardAssetPaths(
        katexCSSPath: "katex/katex.min.css",
        katexJSPath: "katex/katex.min.js",
        functionPlotJSPath: "function-plot/function-plot.js",
        jsxGraphJSPath: "jsxgraph/jsxgraphcore.js",
        jsxGraphCSSPath: "jsxgraph/jsxgraph.css"
    )
}

/// 卡片视觉主题。
public enum AIMathCardTheme: String, Codable, Hashable, Sendable {
    case light
    case dark
}

public extension AIMathCardTheme {
    /// 按发给 AI 的手写墨迹 sRGB 相对亮度决定 AI 界面主题（彻底解耦系统深浅模式）：
    /// 深色墨迹（L < 0.55，如黑/深蓝/深红）-> `.light`（黑字+白底）；
    /// 浅色/白色墨迹（L >= 0.55，如白/亮粉笔色）-> `.dark`（白字+深色底）。
    static func forInkColor(red: Double, green: Double, blue: Double) -> AIMathCardTheme {
        let r = min(max(red, 0), 1)
        let g = min(max(green, 0), 1)
        let b = min(max(blue, 0), 1)
        let luminance = 0.2126 * r + 0.7152 * g + 0.0722 * b
        return luminance >= 0.55 ? .dark : .light
    }
}

// MARK: - AIMathCardRenderer

/// 将 `AIAnalysisResult` 渲染为完全离线可用、零原始 ASCII 数学符号泄漏、60fps 零白屏交互的高清 HTML 卡片。
public enum AIMathCardRenderer: Sendable {

    /// 稳定独立的资产标识常量（与 `renderHTML` 中「放到页面」按钮的 `assetId` 一一对应）。
    public static let functionPlotAssetID = "asset-function-plot"
    public static let svgDiagramAssetID = "asset-svg-diagram"
    public static let geometryAssetID = "asset-geometry"
    public static let formulaBlockAssetID = "asset-formula-block"

    public static func practiceCardAssetID(index: Int) -> String {
        "asset-practice-\(index + 1)"
    }

    /// 从 `AIAnalysisResult` 中提取全部可单独放上页面的纯净视觉资产（函数图 / 动态二维几何 / 矢量 SVG / 对比表格 / 演练变式卡 / 可选透明印刷公式）。
    public static func extractStandaloneAssets(
        from result: AIAnalysisResult,
        assetPaths: AIMathCardAssetPaths = .standard,
        theme: AIMathCardTheme = .light,
        includeFormulaAsset: Bool = false,
        parameterValues: [String: Double]? = nil,
        geometryState: GeometryState? = nil
    ) -> [AIStandaloneAsset] {
        var assets: [AIStandaloneAsset] = []

        if let rawPlotSpec = result.plotSpec, !rawPlotSpec.curves.isEmpty {
            let parameterized = rawPlotSpec.parameters.isEmpty
                ? AIPlotParameterizer.parameterize(rawPlotSpec)
                : rawPlotSpec
            let effectiveSpec = parameterized.applyingParameterValues(parameterValues)
            let title = normalizedTitle(effectiveSpec.title, fallback: "函数图像")
            let currentValues = effectiveSpec.parameters.isEmpty ? nil : effectiveSpec.defaultParameterValues
            let html = renderStandaloneFunctionPlotHTML(
                plotSpec: effectiveSpec,
                title: title,
                assetPaths: assetPaths,
                theme: theme
            )
            assets.append(AIStandaloneAsset(
                id: functionPlotAssetID,
                kind: .functionPlot,
                title: title,
                renderedHTML: html,
                preferredWidth: 440,
                preferredHeight: 310,
                plotSpec: effectiveSpec,
                parameterValues: currentValues
            ))
        }

        // 动态二维几何资产（成功抽取后，不再把同一 plotSpec 内的备用 svgMarkup 抽为第二张重复图）
        var extractedGeometryAsset = false
        if let rawPlotSpec = result.plotSpec, let geoSpec = rawPlotSpec.geometrySpec {
            let targetState = geometryState ?? geoSpec.makeInitialState()
            let evalResult = GeometryEvaluator.evaluate(spec: geoSpec, state: targetState)
            if case .success(let evaluation) = evalResult {
                let title = normalizedTitle(rawPlotSpec.title ?? geoSpec.title, fallback: "动态几何图")
                let staticSVG = GeometryStaticSVGRenderer.renderSVG(
                    evaluation: evaluation,
                    width: 440,
                    height: 320,
                    theme: theme
                )
                let html = GeometryRuntimeTemplate.renderStandaloneHTML(
                    evaluation: evaluation,
                    title: title,
                    assetPaths: assetPaths,
                    theme: theme
                )
                assets.append(AIStandaloneAsset(
                    id: geometryAssetID,
                    kind: .geometry,
                    title: title,
                    renderedHTML: html,
                    preferredWidth: 440,
                    preferredHeight: 320,
                    plotSpec: rawPlotSpec,
                    geometrySpec: geoSpec,
                    geometryState: evaluation.state,
                    geometryStaticSVG: staticSVG
                ))
                extractedGeometryAsset = true
            }
        }

        if !extractedGeometryAsset, let rawSVG = result.plotSpec?.svgMarkup {
            let sanitizedSVG = sanitizeSVGMarkup(rawSVG)
            if !sanitizedSVG.isEmpty {
                let effectiveSpec = result.plotSpec?.applyingParameterValues(parameterValues)
                let title = normalizedTitle(result.plotSpec?.title, fallback: "几何示意图")
                let html = renderStandaloneSVGHTML(
                    sanitizedSVG: sanitizedSVG,
                    plotSpec: effectiveSpec,
                    title: title,
                    assetPaths: assetPaths,
                    theme: theme
                )
                let hasSVGParams = effectiveSpec?.parameters.isEmpty == false && effectiveSpec?.svgParamBindings.isEmpty == false
                assets.append(AIStandaloneAsset(
                    id: svgDiagramAssetID,
                    kind: .svgDiagram,
                    title: title,
                    renderedHTML: html,
                    preferredWidth: 380,
                    preferredHeight: 280,
                    plotSpec: hasSVGParams ? effectiveSpec : nil,
                    parameterValues: hasSVGParams ? effectiveSpec?.defaultParameterValues : nil
                ))
            }
        }

        let tables = resolvedTables(from: result)
        for (index, table) in tables.enumerated() {
            let title = normalizedTitle(table.title, fallback: "数据对照表 \(index + 1)")
            let html = renderStandaloneTableHTML(
                table: table,
                title: title,
                assetPaths: assetPaths,
                theme: theme
            )
            let colCount = max(table.headers.count, table.rows.map(\.count).max() ?? 2)
            let width = min(max(Double(colCount) * 116.0, 320.0), 560.0)
            let height = min(max(Double(table.rows.count) * 44.0 + 96.0, 180.0), 460.0)
            assets.append(AIStandaloneAsset(
                id: tableAssetID(index: index),
                kind: .table,
                title: title,
                renderedHTML: html,
                preferredWidth: width,
                preferredHeight: height
            ))
        }

        for (index, item) in result.practiceItems.enumerated() where item.hasRenderableContent {
            let title = "变式练习 \(index + 1)（\(item.difficulty.displayName)）"
            let html = renderStandalonePracticeCardHTML(
                item: item,
                index: index,
                assetPaths: assetPaths,
                theme: theme
            )
            assets.append(AIStandaloneAsset(
                id: practiceCardAssetID(index: index),
                kind: .practiceCard,
                title: title,
                renderedHTML: html,
                preferredWidth: 400,
                preferredHeight: 240
            ))
        }

        if includeFormulaAsset || result.intent == .typeset {
            let targetLatex = !result.recognizedExpression.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? result.recognizedExpression
                : result.finalAnswerLatex
            if !targetLatex.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                assets.append(makeFormulaStandaloneAsset(
                    latex: targetLatex,
                    title: "印刷公式",
                    assetPaths: assetPaths,
                    theme: theme
                ))
            }
        }

        return assets
    }

    /// 构造透明纸色融合的高清独立印刷体公式资产（供贴页或原地替换手写笔迹）。
    public static func makeFormulaStandaloneAsset(
        latex: String,
        title: String = "印刷公式",
        assetPaths: AIMathCardAssetPaths = .standard,
        theme: AIMathCardTheme = .light
    ) -> AIStandaloneAsset {
        let trimmed = latex.trimmingCharacters(in: .whitespacesAndNewlines)
        let html = renderStandaloneFormulaBlockHTML(
            latex: trimmed,
            title: title,
            assetPaths: assetPaths,
            theme: theme
        )
        let lineCount = max(1, trimmed.components(separatedBy: #"\\"#).count)
        let estWidth = min(max(Double(trimmed.count) * 9.5 + 72.0, 220.0), 520.0)
        let estHeight = min(max(Double(lineCount) * 44.0 + 36.0, 76.0), 320.0)
        return AIStandaloneAsset(
            id: formulaBlockAssetID,
            kind: .formulaBlock,
            title: title,
            renderedHTML: html,
            preferredWidth: estWidth,
            preferredHeight: estHeight,
            sourceLatex: trimmed
        )
    }

    /// 生成供 `WKWebView` / `<iframe>` 直接加载的完整离线 HTML 字符串。
    public static func renderHTML(
        result: AIAnalysisResult,
        assetPaths: AIMathCardAssetPaths = .standard,
        theme: AIMathCardTheme = .light,
        includeActionBar: Bool = true,
        includeCardHeader: Bool = true,
        initialParameterValues: [String: Double]? = nil,
        initialGeometryState: GeometryState? = nil
    ) -> String {
        var effectiveResult = result
        if let rawSpec = result.plotSpec, rawSpec.hasRenderableContent {
            let parameterized = rawSpec.parameters.isEmpty && !rawSpec.curves.isEmpty
                ? AIPlotParameterizer.parameterize(rawSpec)
                : rawSpec
            effectiveResult.plotSpec = parameterized.applyingParameterValues(initialParameterValues)
        }

        let geometryEvaluation: GeometryEvaluationResult? = {
            guard let geoSpec = effectiveResult.plotSpec?.geometrySpec else { return nil }
            let targetState = initialGeometryState ?? geoSpec.makeInitialState()
            if case .success(let evaluated) = GeometryEvaluator.evaluate(spec: geoSpec, state: targetState) {
                return evaluated
            }
            return nil
        }()

        let encodedPayload = encodeResultForScript(effectiveResult)
        let intentLabel = intentDisplayLabel(effectiveResult.intent)
        let hasCurves = effectiveResult.plotSpec?.curves.isEmpty == false
        let hasGeometry = geometryEvaluation != nil
        let hasSVG = !(effectiveResult.plotSpec?.svgMarkup?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        let sanitizedSVG = hasSVG ? sanitizeSVGMarkup(effectiveResult.plotSpec?.svgMarkup ?? "") : ""
        let showFallbackSVGPanel = !hasGeometry && !sanitizedSVG.isEmpty
        let hasPlot = hasCurves || hasGeometry || showFallbackSVGPanel
        let hasParams = effectiveResult.plotSpec?.parameters.isEmpty == false ||
            (effectiveResult.plotSpec?.curves.contains { !$0.parameters.isEmpty } ?? false)
        let tables = resolvedTables(from: effectiveResult)

        let trimmedRecognized = effectiveResult.recognizedExpression.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedSummary = effectiveResult.summary.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedAnswer = effectiveResult.finalAnswerLatex.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasGrading = effectiveResult.grading?.hasRenderableContent == true
        let hasPractice = effectiveResult.practiceItems.contains { $0.hasRenderableContent }

        let bodyLayoutClass: String
        if effectiveResult.intent == .typeset {
            bodyLayoutClass = "layout-typeset"
        } else if hasPlot && effectiveResult.steps.isEmpty && trimmedAnswer.isEmpty && !hasGrading && !hasPractice {
            bodyLayoutClass = "layout-plot-only"
        } else if effectiveResult.steps.isEmpty && !hasPlot && !trimmedAnswer.isEmpty && !hasGrading && !hasPractice {
            bodyLayoutClass = "layout-answer-only"
        } else {
            bodyLayoutClass = "layout-standard"
        }

        let headerHTML = includeCardHeader
            ? """
            <header class="card-header">
              <span class="card-title">数学视觉解析</span>
              <span class="intent-pill">\(intentLabel)</span>
            </header>
            """
            : ""

        let recognizedBlockHTML: String
        if trimmedRecognized.isEmpty {
            recognizedBlockHTML = ""
        } else {
            let cleanRecognizedTex = stripOuterMathDelimiters(trimmedRecognized)
            let recognizedSectionClass = effectiveResult.intent == .typeset ? "section typeset-hero" : "section recognized-section"
            let headingHTML = effectiveResult.intent == .typeset
                ? ""
                : """
                <div class="section-header-row compact">
                  <h2 class="section-heading">识别表达式</h2>
                  <button type="button" class="pin-asset-btn subtle-pin" data-action="pinFormula" data-latex-source="\(escapeHTMLAttribute(cleanRecognizedTex))">贴公式</button>
                </div>
                """
            let formulaHTML = renderFormulaFieldHTML(trimmedRecognized, className: "recognized-formula", displayMode: true)
            recognizedBlockHTML = """
            <section class="\(recognizedSectionClass)">
              \(headingHTML)
              \(formulaHTML)
            </section>
            """
        }

        let summaryBlockHTML = trimmedSummary.isEmpty
            ? ""
            : """
            <section class="section summary-section">
              <div class="summary-line">\(formatInlineProseToHTML(trimmedSummary))</div>
            </section>
            """

        let gradingBlockHTML = renderGradingSectionHTML(effectiveResult.grading)
        let practiceBlockHTML = renderPracticeSectionHTML(effectiveResult.practiceItems)

        var stepsHTML = ""
        for (index, step) in effectiveResult.steps.enumerated() {
            let safeTitle = formatInlineProseToHTML(step.title.isEmpty ? "第 \(index + 1) 步" : step.title)
            let safeExplanation = formatInlineProseToHTML(step.explanation)
            let latexSection = step.latex.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? ""
                : renderFormulaFieldHTML(step.latex, className: "step-formula", displayMode: true)
            stepsHTML += """
            <li class="step-item">
              <div class="step-index">\(index + 1)</div>
              <div class="step-body">
                <div class="step-title">\(safeTitle)</div>
                \(latexSection)
                <div class="step-desc">\(safeExplanation)</div>
              </div>
            </li>
            """
        }

        let stepsBlockHTML = effectiveResult.steps.isEmpty
            ? ""
            : """
            <section class="section">
              <h2 class="section-heading">分步推导</h2>
              <ol class="step-list">\(stepsHTML)</ol>
            </section>
            """

        let finalAnswerBlockHTML: String
        if trimmedAnswer.isEmpty {
            finalAnswerBlockHTML = ""
        } else {
            let answerHTML = renderFormulaFieldHTML(trimmedAnswer, className: "answer-formula", displayMode: true)
            finalAnswerBlockHTML = """
            <section class="section answer-box">
              <div class="answer-label">最终结果</div>
              \(answerHTML)
            </section>
            """
        }

        let plotTitle = formatInlineProseToHTML(effectiveResult.plotSpec?.title ?? "函数与几何图示")
        let keyPointsBadges: String = {
            guard let points = effectiveResult.plotSpec?.keyPoints, !points.isEmpty else {
                return hasCurves ? "<div id=\"inkbridge-kp-row\" class=\"kp-row\"></div>" : ""
            }
            let items = points.map { pt in
                let labelText = pt.label.isEmpty
                    ? "(\(formatCleanNumber(pt.x)), \(formatCleanNumber(pt.y)))"
                    : pt.label
                return "<span class=\"kp-chip\">\(formatInlineProseToHTML(labelText))</span>"
            }.joined(separator: "")
            return "<div id=\"inkbridge-kp-row\" class=\"kp-row\">\(items)</div>"
        }()

        let plotBlockHTML: String
        if hasPlot {
            let paramHostHTML = hasParams ? "<div id=\"inkbridge-param-host\" class=\"ib-param-inline\"></div>" : ""
            let curvePanel: String
            if hasCurves {
                curvePanel = """
                <div class="asset-block">
                  <div class="asset-block-bar">
                    <span class="asset-block-label">函数坐标图</span>
                    <button type="button" class="pin-asset-btn" data-action="pinAsset" data-asset-id="\(functionPlotAssetID)">放到页面</button>
                  </div>
                  <div id="inkbridge-plot-shell" class="ib-plot-shell">
                    <div class="ib-plot-top-bar">
                      <div id="inkbridge-curve-legend" class="ib-curve-legend"></div>
                      <div id="inkbridge-plot-toolbar" class="ib-plot-toolbar"></div>
                    </div>
                    <div id="inkbridge-plot-stage" class="plot-stage" aria-label="函数图像"></div>
                  </div>
                  \(paramHostHTML)
                </div>
                """
            } else {
                curvePanel = ""
            }

            let geometryPanel: String
            if let geoEval = geometryEvaluation {
                let fallbackSVG = GeometryStaticSVGRenderer.renderSVG(
                    evaluation: geoEval,
                    width: 420,
                    height: 248,
                    theme: theme
                )
                geometryPanel = """
                <div class="asset-block">
                  <div class="asset-block-bar">
                    <span class="asset-block-label">动态二维几何</span>
                    <button type="button" class="pin-asset-btn" data-action="pinAsset" data-asset-id="\(geometryAssetID)">放到页面</button>
                  </div>
                  <div id="inkbridge-geometry-shell" class="ib-geo-shell">
                    <div id="inkbridge-geometry-stage" class="ib-geo-stage" aria-label="动态二维几何画板"></div>
                    <div id="inkbridge-geometry-fallback" class="ib-geo-fallback">\(fallbackSVG)</div>
                    <div id="inkbridge-geometry-status" class="ib-geo-status" aria-live="polite"></div>
                  </div>
                </div>
                """
            } else {
                geometryPanel = ""
            }

            let svgPanel: String
            if showFallbackSVGPanel {
                let svgParamHost = (!hasCurves && hasParams) ? paramHostHTML : ""
                svgPanel = """
                <div class="asset-block">
                  <div class="asset-block-bar">
                    <span class="asset-block-label">矢量示意图</span>
                    <button type="button" class="pin-asset-btn" data-action="pinAsset" data-asset-id="\(svgDiagramAssetID)">放到页面</button>
                  </div>
                  <div id="inkbridge-svg-wrap" class="geometry-svg-wrap">\(sanitizedSVG)</div>
                  \(svgParamHost)
                </div>
                """
            } else {
                svgPanel = ""
            }

            plotBlockHTML = """
            <section class="section plot-section">
              <div class="section-header-row">
                <h2 class="section-heading">\(plotTitle)</h2>
              </div>
              \(curvePanel)
              \(geometryPanel)
              \(svgPanel)
              \(keyPointsBadges)
            </section>
            """
        } else {
            plotBlockHTML = ""
        }

        let tablesBlockHTML: String
        if !tables.isEmpty {
            let tableSections = tables.enumerated().map { index, table in
                let heading = formatInlineProseToHTML(normalizedTitle(table.title, fallback: "数据对照表 \(index + 1)"))
                let assetID = tableAssetID(index: index)
                return """
                <div class="asset-block table-asset-block">
                  <div class="asset-block-bar">
                    <span class="asset-block-label">\(heading)</span>
                    <button type="button" class="pin-asset-btn" data-action="pinAsset" data-asset-id="\(escapeHTMLAttribute(assetID))">放到页面</button>
                  </div>
                  <div class="ai-table-scroll">\(renderTableMarkup(table))</div>
                </div>
                """
            }.joined(separator: "\n")
            tablesBlockHTML = """
            <section class="section tables-section">
              <h2 class="section-heading">数据与对照表</h2>
              \(tableSections)
            </section>
            """
        } else {
            tablesBlockHTML = ""
        }

        let actionBarHTML = includeActionBar
            ? """
            <footer class="card-actions">
              <button type="button" class="action-btn primary" data-action="pin">贴入画布</button>
              <button type="button" class="action-btn" data-action="copy">复制 LaTeX</button>
              <button type="button" class="action-btn subtle" data-action="close">关闭</button>
            </footer>
            """
            : ""

        let jsxGraphHeadLink = hasGeometry
            ? "\n          <link rel=\"stylesheet\" href=\"\(escapeHTMLAttribute(assetPaths.jsxGraphCSSPath))\" />"
            : ""
        let jsxGraphCSS = hasGeometry ? "\n            \(GeometryRuntimeTemplate.sharedCSS)" : ""
        let jsxGraphScriptTag = hasGeometry
            ? "\n          <script src=\"\(escapeHTMLAttribute(assetPaths.jsxGraphJSPath))\"></script>"
            : ""
        let jsxGraphBootstrapScript: String
        if let geoEval = geometryEvaluation {
            let bootJSON = GeometryRuntimeTemplate.encodeBootstrapPayload(
                evaluation: geoEval,
                isStandalone: false
            )
            jsxGraphBootstrapScript = """
              var geometryBootstrap = \(bootJSON);
              \(GeometryRuntimeTemplate.runtimeScriptSource())
              function initInteractiveGeometry() {
                var shell = document.getElementById('inkbridge-geometry-shell');
                var stage = document.getElementById('inkbridge-geometry-stage');
                if (!shell || !stage) return;
                InkBridgeGeometryRuntime.mount({
                  bootstrap: geometryBootstrap,
                  shell: shell,
                  stage: stage,
                  fallback: document.getElementById('inkbridge-geometry-fallback'),
                  statusEl: document.getElementById('inkbridge-geometry-status'),
                  isStandalone: false
                });
              }
            """
        } else {
            jsxGraphBootstrapScript = "function initInteractiveGeometry() {}"
        }

        return """
        <!DOCTYPE html>
        <html lang="zh-CN" data-theme="\(theme.rawValue)">
        <head>
          <meta charset="UTF-8" />
          <meta name="viewport" content="width=device-width, initial-scale=1.0" />
          <title>墨页 · AI 数学解析卡片</title>
          <link rel="stylesheet" href="\(escapeHTMLAttribute(assetPaths.katexCSSPath))" />\(jsxGraphHeadLink)
          <style>
            :root {
              --bg: #FBFBF9;
              --surface: #FFFFFF;
              --surface-soft: #F4F5F7;
              --ink: #181A1F;
              --ink-secondary: #4B5563;
              --border: #E2E5EB;
              --accent: #1E78FF;
              --accent-soft: #EEF5FF;
              --answer-bg: #F2F7FF;
              --answer-border: #BDD6FF;
              --ok: #2E9E62;
              --ok-soft: rgba(46, 158, 98, 0.11);
              --warn: #D99216;
              --warn-soft: rgba(217, 146, 22, 0.12);
              --err: #E0453A;
              --err-soft: rgba(224, 69, 58, 0.10);
            }
            html[data-theme="dark"] {
              --bg: #16181D;
              --surface: #1F2229;
              --surface-soft: #272B34;
              --ink: #F3F4F6;
              --ink-secondary: #A1A7B3;
              --border: #323743;
              --accent: #4C94FF;
              --accent-soft: rgba(76, 148, 255, 0.14);
              --answer-bg: rgba(76, 148, 255, 0.12);
              --answer-border: rgba(76, 148, 255, 0.35);
            }
            * { box-sizing: border-box; }
            body {
              margin: 0;
              padding: \(includeCardHeader ? "14px" : "8px");
              background: var(--bg);
              color: var(--ink);
              font-family: -apple-system, BlinkMacSystemFont, "SF Pro Text", "PingFang SC", "Hiragino Sans GB", sans-serif;
              font-size: 14px;
              line-height: 1.9;
              -webkit-font-smoothing: antialiased;
            }
            body.layout-answer-only .section,
            body.layout-plot-only .section {
              padding: 10px 14px;
            }
            body.layout-typeset .typeset-hero {
              padding: 20px 16px;
              text-align: center;
            }
            body.layout-typeset .recognized-formula {
              background: transparent;
              font-size: 18px;
              padding: 6px 4px;
            }
            .card {
              background: var(--surface);
              border: 1px solid var(--border);
              border-radius: 14px;
              overflow: hidden;
              box-shadow: \(includeCardHeader ? "0 8px 24px rgba(15, 23, 42, 0.06)" : "none");
            }
            .card-header {
              display: flex;
              align-items: center;
              justify-content: space-between;
              padding: 12px 16px;
              border-bottom: 1px solid var(--border);
              background: var(--surface-soft);
            }
            .card-title {
              font-size: 13px;
              font-weight: 600;
              letter-spacing: 0.02em;
            }
            .intent-pill {
              font-size: 11px;
              font-weight: 600;
              color: var(--accent);
              background: var(--accent-soft);
              border-radius: 999px;
              padding: 2px 10px;
            }
            .section {
              padding: 13px 15px;
              border-bottom: 1px solid var(--border);
            }
            .section:last-of-type { border-bottom: none; }
            .section-heading {
              margin: 0 0 8px;
              font-size: 12px;
              font-weight: 600;
              color: var(--ink-secondary);
              letter-spacing: 0.04em;
            }
            .section-header-row {
              display: flex;
              align-items: center;
              justify-content: space-between;
              gap: 8px;
              margin-bottom: 6px;
            }
            .section-header-row.compact .section-heading {
              margin-bottom: 0;
            }
            .recognized-formula {
              padding: 8px 12px;
              background: var(--surface-soft);
              border-radius: 10px;
              overflow-x: auto;
              line-height: 2.0;
            }
            .summary-section {
              padding: 9px 15px;
              background: var(--surface-soft);
            }
            .summary-line {
              font-size: 13px;
              color: var(--ink);
              line-height: 1.75;
            }
            .step-list {
              list-style: none;
              margin: 0;
              padding: 0;
              display: flex;
              flex-direction: column;
              gap: 10px;
            }
            .step-item {
              display: grid;
              grid-template-columns: 24px minmax(0, 1fr);
              gap: 10px;
              align-items: start;
            }
            .step-index {
              width: 24px;
              height: 24px;
              border-radius: 999px;
              background: var(--accent-soft);
              color: var(--accent);
              font-size: 12px;
              font-weight: 700;
              display: grid;
              place-items: center;
              margin-top: 3px;
            }
            .step-title {
              font-size: 13px;
              font-weight: 600;
              line-height: 1.6;
            }
            .step-formula {
              margin: 4px 0;
              overflow-x: auto;
              line-height: 2.0;
            }
            .step-desc {
              font-size: 13px;
              color: var(--ink-secondary);
              line-height: 1.95;
            }
            .answer-box {
              background: var(--answer-bg);
              border-top: 1px solid var(--answer-border);
              border-bottom: 1px solid var(--answer-border);
            }
            .answer-label {
              font-size: 12px;
              font-weight: 700;
              color: var(--accent);
              margin-bottom: 4px;
            }
            .answer-formula {
              font-size: 16px;
              font-weight: 600;
              overflow-x: auto;
              line-height: 2.05;
            }
            /* 批改红绿逐行块（克制线性视觉，零 Emoji） */
            .grading-banner {
              display: flex;
              align-items: center;
              gap: 8px;
              padding: 8px 11px;
              border-radius: 9px;
              margin-bottom: 10px;
              font-size: 13px;
              font-weight: 600;
              line-height: 1.5;
            }
            .grading-banner.is-correct { background: var(--ok-soft); color: var(--ok); }
            .grading-banner.is-partial { background: var(--warn-soft); color: var(--warn); }
            .grading-banner.is-incorrect { background: var(--err-soft); color: var(--err); }
            .grading-banner-text { color: var(--ink); font-weight: 500; }
            .grading-list {
              list-style: none;
              margin: 0;
              padding: 0;
              display: flex;
              flex-direction: column;
              gap: 7px;
            }
            .grading-line {
              border-left: 2.5px solid var(--ok);
              padding: 6px 10px;
              border-radius: 0 8px 8px 0;
              background: var(--surface-soft);
            }
            .grading-line.is-error {
              border-left-color: var(--err);
              background: var(--err-soft);
            }
            .grading-line.is-warning {
              border-left-color: var(--warn);
              background: var(--warn-soft);
            }
            .grading-line-top {
              display: flex;
              align-items: center;
              gap: 7px;
            }
            .grading-badge {
              flex: 0 0 auto;
              display: inline-flex;
              align-items: center;
              gap: 4px;
              font-size: 11px;
              font-weight: 700;
            }
            .grading-line.is-correct .grading-badge { color: var(--ok); }
            .grading-line.is-error .grading-badge { color: var(--err); }
            .grading-line.is-warning .grading-badge { color: var(--warn); }
            .grading-orig {
              min-width: 0;
              flex: 1 1 auto;
              overflow-x: auto;
              font-size: 13px;
            }
            .grading-diag {
              margin-top: 4px;
              font-size: 12px;
              color: var(--err);
              line-height: 1.65;
            }
            .grading-line.is-warning .grading-diag { color: var(--warn); }
            .grading-fix-row {
              margin-top: 5px;
              padding-top: 5px;
              border-top: 1px dashed rgba(46, 158, 98, 0.35);
              display: flex;
              align-items: center;
              justify-content: space-between;
              gap: 8px;
            }
            .grading-fix-formula {
              color: var(--ok);
              font-size: 13px;
              font-weight: 600;
              overflow-x: auto;
            }
            /* 同型变式练习块（默认折叠提示与答案） */
            .practice-list {
              display: flex;
              flex-direction: column;
              gap: 10px;
            }
            .practice-card {
              border: 1px solid var(--border);
              border-radius: 10px;
              padding: 10px 12px;
              background: var(--surface);
            }
            .practice-top {
              display: flex;
              align-items: center;
              justify-content: space-between;
              gap: 8px;
              margin-bottom: 6px;
            }
            .diff-pill {
              font-size: 11px;
              font-weight: 600;
              padding: 1px 8px;
              border-radius: 999px;
              background: var(--surface-soft);
              color: var(--ink-secondary);
              border: 1px solid var(--border);
            }
            .diff-pill.is-basic { color: var(--ok); border-color: rgba(46, 158, 98, 0.32); background: var(--ok-soft); }
            .diff-pill.is-intermediate { color: var(--accent); border-color: var(--answer-border); background: var(--accent-soft); }
            .diff-pill.is-challenge { color: var(--warn); border-color: rgba(217, 146, 22, 0.35); background: var(--warn-soft); }
            .practice-stem {
              font-size: 13.5px;
              line-height: 1.9;
              color: var(--ink);
            }
            .practice-toggles {
              display: flex;
              flex-wrap: wrap;
              gap: 6px;
              margin-top: 8px;
            }
            .toggle-btn {
              appearance: none;
              border: 1px solid var(--border);
              background: var(--surface-soft);
              color: var(--ink);
              border-radius: 7px;
              padding: 3px 9px;
              font-size: 11.5px;
              font-weight: 600;
              cursor: pointer;
            }
            .toggle-btn.is-open {
              border-color: var(--answer-border);
              background: var(--accent-soft);
              color: var(--accent);
            }
            .practice-panel {
              margin-top: 8px;
              padding: 8px 10px;
              border-radius: 8px;
              background: var(--surface-soft);
              font-size: 12.5px;
              line-height: 1.85;
            }
            .practice-panel.is-hidden {
              display: none;
            }
            .practice-ans {
              font-weight: 600;
              color: var(--accent);
              margin-bottom: 4px;
            }
            .plot-stage {
              width: 100%;
              height: 192px;
              min-height: 176px;
              border: 1px solid var(--border);
              border-radius: 10px;
              background: var(--surface);
              overflow: hidden;
            }
            .plot-stage.is-fallback {
              min-height: 0;
              padding: 14px 16px;
              font-size: 12px;
              color: var(--ink-secondary);
              background: var(--surface-soft);
            }
            .geometry-svg-wrap {
              margin-top: 8px;
              display: flex;
              justify-content: center;
              border: 1px solid var(--border);
              border-radius: 10px;
              padding: 8px;
              background: var(--surface);
            }
            .geometry-svg-wrap svg {
              max-width: 100%;
              height: auto;
            }
            .kp-row {
              margin-top: 8px;
              display: flex;
              flex-wrap: wrap;
              gap: 6px;
            }
            .kp-row:empty { display: none; }
            .kp-chip {
              font-size: 12px;
              padding: 2px 9px;
              border-radius: 999px;
              background: var(--surface-soft);
              border: 1px solid var(--border);
              color: var(--ink);
            }
            .asset-block { margin-top: 8px; }
            .asset-block:first-of-type { margin-top: 0; }
            .asset-block-bar {
              display: flex;
              align-items: center;
              justify-content: space-between;
              gap: 8px;
              margin-bottom: 6px;
            }
            .asset-block-label {
              font-size: 12px;
              font-weight: 600;
              color: var(--ink-secondary);
            }
            .pin-asset-btn {
              appearance: none;
              border: 1px solid var(--answer-border);
              background: var(--accent-soft);
              color: var(--accent);
              border-radius: 999px;
              padding: 2px 10px;
              font-size: 11px;
              font-weight: 600;
              line-height: 1.5;
              cursor: pointer;
              white-space: nowrap;
            }
            .pin-asset-btn.subtle-pin {
              background: transparent;
              border-color: var(--border);
              color: var(--ink-secondary);
            }
            .ai-table-scroll {
              overflow-x: auto;
              border: 1px solid var(--border);
              border-radius: 10px;
              background: var(--surface);
            }
            .ai-table {
              width: 100%;
              border-collapse: collapse;
              font-size: 13px;
              line-height: 1.75;
            }
            .ai-table th, .ai-table td {
              padding: 8px 11px;
              text-align: left;
              border-bottom: 1px solid var(--border);
              vertical-align: middle;
            }
            .ai-table th {
              font-weight: 600;
              background: var(--surface-soft);
              color: var(--ink);
              white-space: nowrap;
            }
            .ai-table tbody tr:nth-child(even) {
              background: rgba(148, 163, 184, 0.06);
            }
            .ai-table tbody tr:last-child td { border-bottom: none; }
            .card-actions {
              display: flex;
              gap: 8px;
              justify-content: flex-end;
              padding: 10px 16px;
              border-top: 1px solid var(--border);
              background: var(--surface-soft);
            }
            .action-btn {
              appearance: none;
              border: 1px solid var(--border);
              background: var(--surface);
              color: var(--ink);
              border-radius: 8px;
              padding: 6px 12px;
              font-size: 12px;
              font-weight: 600;
              cursor: pointer;
            }
            .action-btn.primary {
              background: var(--accent);
              border-color: var(--accent);
              color: #FFFFFF;
            }
            .action-btn.subtle { color: var(--ink-secondary); }
            /* 标准上下分式与上下标兜底样式（严格遵循零原始 ASCII 数学排版规范） */
            .m-sup, .m-sub {
              position: relative;
              line-height: 0;
              font-size: 0.72em;
            }
            .m-frac {
              display: inline-flex;
              flex-direction: column;
              align-items: center;
              vertical-align: middle;
              transform: translateY(-0.07em);
              font-size: 0.82em;
              line-height: 1.04;
              margin: 0 0.14em;
            }
            .m-frac > .m-num {
              padding: 0 0.22em 0.08em;
              border-bottom: 1.05px solid currentColor;
            }
            .m-frac > .m-den {
              padding: 0.08em 0.22em 0;
            }
            \(AIInteractivePlotRuntime.sharedCSS)\(jsxGraphCSS)
          </style>
        </head>
        <body class="\(bodyLayoutClass)">
          <article class="card">
            \(headerHTML)
            \(recognizedBlockHTML)
            \(summaryBlockHTML)
            \(gradingBlockHTML)
            \(practiceBlockHTML)
            \(stepsBlockHTML)
            \(finalAnswerBlockHTML)
            \(tablesBlockHTML)
            \(plotBlockHTML)
            \(actionBarHTML)
          </article>

          <script src="\(escapeHTMLAttribute(assetPaths.katexJSPath))"></script>
          <script src="\(escapeHTMLAttribute(assetPaths.functionPlotJSPath))"></script>\(jsxGraphScriptTag)
          <script>
            (function () {
              'use strict';
              var payload = \(encodedPayload);
              \(AIInteractivePlotRuntime.runtimeScriptSource())
              \(jsxGraphBootstrapScript)

              function renderKatexNodes() {
                if (typeof window.katex === 'undefined' || typeof window.katex.render !== 'function') {
                  return;
                }
                var blockNodes = document.querySelectorAll('[data-latex]');
                for (var i = 0; i < blockNodes.length; i++) {
                  var node = blockNodes[i];
                  var rawTex = node.getAttribute('data-latex') || '';
                  var tex = InkBridgePlotRuntime.stripOuterMathDelimiters(rawTex);
                  if (!tex) continue;
                  var isDisplay = node.getAttribute('data-display') === '1' || !node.classList.contains('inline-tex');
                  try {
                    window.katex.render(tex, node, {
                      displayMode: isDisplay,
                      throwOnError: false,
                      strict: 'ignore'
                    });
                  } catch (_) {}
                }
              }

              function showPlotFallback(stage, reason) {
                if (!stage) return;
                stage.classList.add('is-fallback');
                stage.textContent = '函数绘制回退：' + (reason || '表达式暂不支持或离线绘图库未加载');
              }

              var plotController = null;
              function initInteractivePlot() {
                var spec = payload.plotSpec;
                var stage = document.getElementById('inkbridge-plot-stage');
                var svgWrap = document.getElementById('inkbridge-svg-wrap');
                if (!spec || (!stage && !svgWrap)) return;
                if (stage && typeof window.functionPlot !== 'function') {
                  showPlotFallback(stage, '离线函数绘图脚本未就绪');
                  return;
                }
                plotController = InkBridgePlotRuntime.mount({
                  spec: spec,
                  stage: stage,
                  svgWrap: svgWrap,
                  shell: document.getElementById('inkbridge-plot-shell'),
                  legendEl: document.getElementById('inkbridge-curve-legend'),
                  toolbarEl: document.getElementById('inkbridge-plot-toolbar'),
                  kpContainer: document.getElementById('inkbridge-kp-row'),
                  drawerHost: document.getElementById('inkbridge-param-host'),
                  isStandalone: false
                });
              }

              function bindPracticeToggles() {
                var toggles = document.querySelectorAll('[data-toggle-target]');
                for (var i = 0; i < toggles.length; i++) {
                  toggles[i].addEventListener('click', function (ev) {
                    var btn = ev.currentTarget;
                    var targetId = btn.getAttribute('data-toggle-target');
                    var target = targetId ? document.getElementById(targetId) : null;
                    if (!target) return;
                    var willShow = target.classList.contains('is-hidden');
                    target.classList.toggle('is-hidden', !willShow);
                    btn.classList.toggle('is-open', willShow);
                    var openLabel = btn.getAttribute('data-label-open');
                    var closedLabel = btn.getAttribute('data-label-closed');
                    if (openLabel && closedLabel) {
                      btn.textContent = willShow ? openLabel : closedLabel;
                    }
                    InkBridgePlotRuntime.emitContentHeight();
                  });
                }
              }

              function bindActions() {
                var buttons = document.querySelectorAll('[data-action]');
                for (var i = 0; i < buttons.length; i++) {
                  buttons[i].addEventListener('click', function (ev) {
                    var btn = ev.currentTarget;
                    var action = btn.getAttribute('data-action');
                    var assetId = btn.getAttribute('data-asset-id');
                    var latexSource = btn.getAttribute('data-latex-source');
                    var message = {
                      source: 'InkBridgeAICard',
                      action: action,
                      latex: latexSource || payload.finalAnswerLatex || payload.recognizedExpression || ''
                    };
                    if (assetId) {
                      message.assetId = assetId;
                    }
                    if (plotController && typeof plotController.getParams === 'function') {
                      message.parameterValues = plotController.getParams();
                    }
                    InkBridgePlotRuntime.postBridgeMessage(message);
                  });
                }
              }

              renderKatexNodes();
              initInteractivePlot();
              initInteractiveGeometry();
              bindPracticeToggles();
              bindActions();
              InkBridgePlotRuntime.emitContentHeight();
            })();
          </script>
        </body>
        </html>
        """
    }

    // MARK: 批改与变式区块 HTML 构造

    private static func renderGradingSectionHTML(_ grading: AIGradingFeedback?) -> String {
        guard let grading, grading.hasRenderableContent else { return "" }
        let bannerClass: String
        let iconSVG: String
        switch grading.verdict {
        case .correct:
            bannerClass = "is-correct"
            iconSVG = linearCheckSVG()
        case .partial:
            bannerClass = "is-partial"
            iconSVG = linearWarningSVG()
        case .incorrect:
            bannerClass = "is-incorrect"
            iconSVG = linearCrossSVG()
        }
        let summaryHTML = grading.summary.isEmpty
            ? escapeHTMLContent(grading.verdict.displayName)
            : formatInlineProseToHTML(grading.summary)

        let linesHTML = grading.lineChecks.map { line -> String in
            let rowClass: String
            let lineIcon: String
            switch line.status {
            case .correct:
                rowClass = "is-correct"
                lineIcon = linearCheckSVG()
            case .error:
                rowClass = "is-error"
                lineIcon = linearCrossSVG()
            case .warning:
                rowClass = "is-warning"
                lineIcon = linearWarningSVG()
            }
            let origTrimmed = line.originalLatex.trimmingCharacters(in: .whitespacesAndNewlines)
            let origHTML = origTrimmed.isEmpty
                ? ""
                : renderFormulaFieldHTML(origTrimmed, className: "grading-orig", displayMode: false)

            let diagTrimmed = line.diagnosis.trimmingCharacters(in: .whitespacesAndNewlines)
            let diagHTML = diagTrimmed.isEmpty
                ? ""
                : "<div class=\"grading-diag\">\(formatInlineProseToHTML(diagTrimmed))</div>"

            let fixTrimmed = line.correctionLatex.trimmingCharacters(in: .whitespacesAndNewlines)
            let cleanFixTex = stripOuterMathDelimiters(fixTrimmed)
            let fixHTML = fixTrimmed.isEmpty
                ? ""
                : """
                <div class="grading-fix-row">
                  \(renderFormulaFieldHTML(fixTrimmed, className: "grading-fix-formula", displayMode: false))
                  <button type="button" class="pin-asset-btn subtle-pin" data-action="pinCorrectionFormula" data-latex-source="\(escapeHTMLAttribute(cleanFixTex))">贴订正</button>
                </div>
                """

            return """
            <li class="grading-line \(rowClass)">
              <div class="grading-line-top">
                <span class="grading-badge">\(lineIcon)<span>第 \(line.stepIndex) 步</span></span>
                \(origHTML)
              </div>
              \(diagHTML)
              \(fixHTML)
            </li>
            """
        }.joined(separator: "\n")

        let listHTML = linesHTML.isEmpty ? "" : "<ol class=\"grading-list\">\(linesHTML)</ol>"
        return """
        <section class="section grading-section">
          <div class="grading-banner \(bannerClass)">
            \(iconSVG)
            <span>\(escapeHTMLContent(grading.verdict.displayName))</span>
            <span class="grading-banner-text">\(summaryHTML)</span>
          </div>
          \(listHTML)
        </section>
        """
    }

    private static func renderPracticeSectionHTML(_ items: [AIPracticeItem]) -> String {
        let valid = items.filter { $0.hasRenderableContent }
        guard !valid.isEmpty else { return "" }

        let cardsHTML = valid.enumerated().map { index, item -> String in
            let assetID = practiceCardAssetID(index: index)
            let diffClass = "is-\(item.difficulty.rawValue)"
            let hintID = "ib-practice-hint-\(index + 1)"
            let ansID = "ib-practice-ans-\(index + 1)"

            let hintBtn = item.hint.isEmpty
                ? ""
                : "<button type=\"button\" class=\"toggle-btn\" data-toggle-target=\"\(hintID)\" data-label-open=\"收起提示\" data-label-closed=\"查看提示\">查看提示</button>"
            let hintPanel = item.hint.isEmpty
                ? ""
                : "<div id=\"\(hintID)\" class=\"practice-panel is-hidden\"><strong>思路提示：</strong>\(formatInlineProseToHTML(item.hint))</div>"

            let hasAnswer = !item.answerLatex.isEmpty || !item.briefSolution.isEmpty
            let ansBtn = hasAnswer
                ? "<button type=\"button\" class=\"toggle-btn\" data-toggle-target=\"\(ansID)\" data-label-open=\"隐藏答案\" data-label-closed=\"揭晓答案\">揭晓答案</button>"
                : ""
            let ansFormulaHTML = item.answerLatex.isEmpty
                ? ""
                : renderFormulaFieldHTML(item.answerLatex, className: "practice-ans", displayMode: false)
            let briefHTML = item.briefSolution.isEmpty
                ? ""
                : "<div>\(formatInlineProseToHTML(item.briefSolution))</div>"
            let ansPanel = hasAnswer
                ? "<div id=\"\(ansID)\" class=\"practice-panel is-hidden\">\(ansFormulaHTML)\(briefHTML)</div>"
                : ""

            return """
            <div class="practice-card">
              <div class="practice-top">
                <span class="diff-pill \(diffClass)">变式 \(index + 1) · \(escapeHTMLContent(item.difficulty.displayName))</span>
                <button type="button" class="pin-asset-btn" data-action="pinAsset" data-asset-id="\(escapeHTMLAttribute(assetID))">放到页面</button>
              </div>
              <div class="practice-stem">\(formatInlineProseToHTML(item.stem))</div>
              <div class="practice-toggles">\(hintBtn)\(ansBtn)</div>
              \(hintPanel)
              \(ansPanel)
            </div>
            """
        }.joined(separator: "\n")

        return """
        <section class="section practice-section">
          <h2 class="section-heading">同型变式练习</h2>
          <div class="practice-list">\(cardsHTML)</div>
        </section>
        """
    }

    private static func linearCheckSVG() -> String {
        #"<svg width="14" height="14" viewBox="0 0 16 16" fill="none" stroke="currentColor" stroke-width="1.9" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M3.2 8.4L6.5 11.6L12.8 4.8"/></svg>"#
    }

    private static func linearCrossSVG() -> String {
        #"<svg width="14" height="14" viewBox="0 0 16 16" fill="none" stroke="currentColor" stroke-width="1.9" stroke-linecap="round" aria-hidden="true"><path d="M4.2 4.2L11.8 11.8M11.8 4.2L4.2 11.8"/></svg>"#
    }

    private static func linearWarningSVG() -> String {
        #"<svg width="14" height="14" viewBox="0 0 16 16" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><circle cx="8" cy="8" r="6"/><path d="M8 5v3.6M8 11.2h.01"/></svg>"#
    }

    // MARK: 零原始 ASCII 数学符号排版兜底转换器与定界符剥离

    /// 安全剥离单个公式首尾的 `$$...$$`、`\[...\]`、`\(...)`、`$...$` 外层定界符（绝不误拆多段混排文本如 `"$a$ 与 $b$"`）。
    public static func stripOuterMathDelimiters(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        for _ in 0..<4 {
            var next = s
            if s.count >= 4, s.hasPrefix("$$"), s.hasSuffix("$$") {
                let inner = String(s.dropFirst(2).dropLast(2))
                if !inner.contains("$$") {
                    next = inner.trimmingCharacters(in: .whitespacesAndNewlines)
                }
            } else if s.count >= 4, s.hasPrefix(#"\["#), s.hasSuffix(#"\]"#) {
                let inner = String(s.dropFirst(2).dropLast(2))
                if !inner.contains(#"\]"#) {
                    next = inner.trimmingCharacters(in: .whitespacesAndNewlines)
                }
            } else if s.count >= 4, s.hasPrefix(#"\("#), s.hasSuffix(#"\)"#) {
                let inner = String(s.dropFirst(2).dropLast(2))
                if !inner.contains(#"\)"#) {
                    next = inner.trimmingCharacters(in: .whitespacesAndNewlines)
                }
            } else if s.count >= 2, s.hasPrefix("$"), s.hasSuffix("$") {
                let inner = String(s.dropFirst().dropLast())
                if !inner.contains("$") {
                    next = inner.trimmingCharacters(in: .whitespacesAndNewlines)
                }
            }
            if next == s { break }
            s = next
        }
        return s
    }

    /// 识别公式字段内是否包含中英混排或多段 `$...$`/`\(...\)`/`\[...\]`/`$$...$$`（防止把 `$` 喂给 `katex.render` 报错）。
    private static func containsMixedMathDelimiters(_ raw: String) -> Bool {
        let stripped = stripOuterMathDelimiters(raw)
        return stripped.contains("$") || stripped.contains(#"\("#) || stripped.contains(#"\["#)
    }

    /// 渲染结构化公式字段：单公式剥离外层定界符走 `data-latex`，混排字段改走 `formatInlineProseToHTML` 分段渲染。
    private static func renderFormulaFieldHTML(_ raw: String, className: String, displayMode: Bool) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        if containsMixedMathDelimiters(trimmed) {
            return "<div class=\"\(className)\">\(formatInlineProseToHTML(trimmed))</div>"
        }
        let cleanTex = stripOuterMathDelimiters(trimmed)
        let fallback = formatMathAwareTextToHTML(cleanTex)
        if displayMode {
            return "<div class=\"\(className)\" data-display=\"1\" data-latex=\"\(escapeHTMLAttribute(cleanTex))\">\(fallback)</div>"
        }
        return "<div class=\"\(className) inline-tex\" data-latex=\"\(escapeHTMLAttribute(cleanTex))\">\(fallback)</div>"
    }

    /// 将含 `$$...$$`、`\[...\]`、`\(...)`、`$...$` 与纯文本算符的中文推导说明安全转换为标准排版 HTML（零原始 `$` 与 ASCII 数学符号泄漏）。
    public static func formatInlineProseToHTML(_ text: String) -> String {
        guard !text.isEmpty else { return "" }
        let pattern = #"\$\$([\s\S]+?)\$\$|\\\[([\s\S]+?)\\\]|\\\(([\s\S]+?)\\\)|\$([^$\n]+?)\$"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: []) else {
            return formatPlainProseSegment(text)
        }

        let nsText = text as NSString
        let matches = regex.matches(in: text, options: [], range: NSRange(location: 0, length: nsText.length))
        if matches.isEmpty {
            return formatPlainProseSegment(text)
        }

        var result = ""
        var cursor = 0
        for match in matches {
            let fullRange = match.range
            if fullRange.location > cursor {
                let plain = nsText.substring(with: NSRange(location: cursor, length: fullRange.location - cursor))
                result += formatPlainProseSegment(plain)
            }

            let isBlock: Bool
            let tex: String
            if match.range(at: 1).location != NSNotFound {
                isBlock = true
                tex = nsText.substring(with: match.range(at: 1)).trimmingCharacters(in: .whitespacesAndNewlines)
            } else if match.range(at: 2).location != NSNotFound {
                isBlock = true
                tex = nsText.substring(with: match.range(at: 2)).trimmingCharacters(in: .whitespacesAndNewlines)
            } else if match.range(at: 3).location != NSNotFound {
                isBlock = false
                tex = nsText.substring(with: match.range(at: 3)).trimmingCharacters(in: .whitespacesAndNewlines)
            } else {
                isBlock = false
                tex = nsText.substring(with: match.range(at: 4)).trimmingCharacters(in: .whitespacesAndNewlines)
            }

            let fallback = formatMathAwareTextToHTML(tex)
            if isBlock {
                result += "<span class=\"display-tex\" data-display=\"1\" data-latex=\"\(escapeHTMLAttribute(tex))\">\(fallback)</span>"
            } else {
                result += "<span class=\"inline-tex\" data-latex=\"\(escapeHTMLAttribute(tex))\">\(fallback)</span>"
            }
            cursor = fullRange.location + fullRange.length
        }
        if cursor < nsText.length {
            let tail = nsText.substring(from: cursor)
            result += formatPlainProseSegment(tail)
        }
        return result
    }

    /// 将 LaTeX 或表达式字符串转为可读且零原始 ASCII 数学写法的静态 HTML 兜底（KaTeX 加载后会自动接管重绘）。
    public static func formatMathAwareTextToHTML(_ latex: String) -> String {
        var s = escapeHTMLContent(stripOuterMathDelimiters(latex))
        s = s.replacingOccurrences(of: "$$", with: "").replacingOccurrences(of: "$", with: "")

        let latexReplacements: [(String, String)] = [
            (#"\Leftrightarrow"#, "⇔"),
            (#"\leftrightarrow"#, "⇔"),
            (#"\Rightarrow"#, "⇒"),
            (#"\rightarrow"#, "→"),
            (#"\le"#, "≤"),
            (#"\leq"#, "≤"),
            (#"\ge"#, "≥"),
            (#"\geq"#, "≥"),
            (#"\neq"#, "≠"),
            (#"\ne"#, "≠"),
            (#"\times"#, "×"),
            (#"\cdot"#, "·"),
            (#"\pm"#, "±"),
            (#"\infty"#, "∞"),
            (#"\pi"#, "π"),
            (#"\alpha"#, "α"),
            (#"\beta"#, "β"),
            (#"\theta"#, "θ"),
            (#"\omega"#, "ω"),
            (#"\varphi"#, "φ"),
            (#"\phi"#, "φ"),
            (#"\Delta"#, "Δ"),
            (#"\left"#, ""),
            (#"\right"#, "")
        ]
        for (token, symbol) in latexReplacements {
            s = s.replacingOccurrences(of: token, with: symbol)
        }

        s = replaceRegex(
            in: s,
            pattern: #"\\frac\{([^{}]+)\}\{([^{}]+)\}"#,
            template: #"<span class="m-frac"><span class="m-num">$1</span><span class="m-den">$2</span></span>"#
        )

        s = replaceRegex(in: s, pattern: #"\\sqrt\{([^{}]+)\}"#, template: "√($1)")
        s = replaceASCIIMathOperators(s)

        s = replaceRegex(in: s, pattern: #"\^\{([^{}]+)\}"#, template: #"<sup class="m-sup">$1</sup>"#)
        s = replaceRegex(in: s, pattern: #"\^\(([^()]+)\)"#, template: #"<sup class="m-sup">$1</sup>"#)
        s = replaceRegex(in: s, pattern: #"\^([A-Za-z0-9+\-]+)"#, template: #"<sup class="m-sup">$1</sup>"#)

        s = replaceRegex(in: s, pattern: #"_\{([^{}]+)\}"#, template: #"<sub class="m-sub">$1</sub>"#)
        s = replaceRegex(in: s, pattern: #"_([A-Za-z0-9]+)"#, template: #"<sub class="m-sub">$1</sub>"#)

        s = replaceSimpleSlashFractions(s)

        return s
    }

    private static let protectedCodeIdentifiers: Set<String> = [
        "sys_read", "sys_write", "sys_open", "sys_close",
        "i_nlink", "i_mode", "i_size", "i_ino",
        "Open_Count", "ISR_A", "ISR_B", "PCB_A", "PCB_B",
        "TIME_WAIT", "CLOSE_WAIT", "SYN_SENT", "FIN_WAIT",
        "TCP_NODELAY", "SO_REUSEADDR"
    ]

    private static func formatPlainProseSegment(_ plain: String) -> String {
        // 清理未配对的残余孤立数学定界符，防止原始 $ / \( / \[ 泄漏到可见正文
        let cleanedDelimiters = plain
            .replacingOccurrences(of: "$$", with: "")
            .replacingOccurrences(of: #"\("#, with: "")
            .replacingOccurrences(of: #"\)"#, with: "")
            .replacingOccurrences(of: #"\["#, with: "")
            .replacingOccurrences(of: #"\]"#, with: "")
            .replacingOccurrences(of: "$", with: "")
        var s = escapeHTMLContent(cleanedDelimiters)
        s = replaceASCIIMathOperators(s)
        s = replacePlainProseMathSubscripts(s)
        s = replaceRegex(in: s, pattern: #"([A-Za-z0-9\)])\^\{([^{}]+)\}"#, template: #"$1<sup class="m-sup">$2</sup>"#)
        s = replaceRegex(in: s, pattern: #"([A-Za-z0-9\)])\^\(([^()]+)\)"#, template: #"$1<sup class="m-sup">$2</sup>"#)
        s = replaceRegex(in: s, pattern: #"([A-Za-z0-9\)])\^([A-Za-z0-9\-]+)"#, template: #"$1<sup class="m-sup">$2</sup>"#)
        s = replaceSimpleSlashFractions(s)
        return s
    }

    private static func replacePlainProseMathSubscripts(_ input: String) -> String {
        var s = input
        s = replaceRegexOutsideTags(
            in: s,
            pattern: #"(?<![A-Za-z0-9_])log_([0-9A-Za-z]+)(?![A-Za-z0-9_])"#,
            transform: { _, groups in
                "log<sub class=\"m-sub\">\(groups[0])</sub>"
            }
        )
        s = replaceRegexOutsideTags(
            in: s,
            pattern: #"(?<![A-Za-z_])([A-Za-z0-9\)])_\{([^{}]+)\}"#,
            transform: { full, groups in
                guard !protectedCodeIdentifiers.contains(full) else { return full }
                return "\(groups[0])<sub class=\"m-sub\">\(groups[1])</sub>"
            }
        )
        s = replaceRegexOutsideTags(
            in: s,
            pattern: #"(\([0-9A-Za-z.]+\))_(\d+)(?![A-Za-z0-9_])"#,
            transform: { _, groups in
                "\(groups[0])<sub class=\"m-sub\">\(groups[1])</sub>"
            }
        )
        s = replaceRegexOutsideTags(
            in: s,
            pattern: #"(?<![A-Za-z_])([A-Za-z])_(\d+|[ijkmnxyzt]|min|max|avg|tot|eff|clk|in|out|eq|ref|th|abs|rel|[\u4e00-\u9fff]+)(?![A-Za-z0-9_])"#,
            transform: { full, groups in
                guard !protectedCodeIdentifiers.contains(full) else { return full }
                return "\(groups[0])<sub class=\"m-sub\">\(groups[1])</sub>"
            }
        )
        return s
    }

    private static func replaceRegexOutsideTags(
        in input: String,
        pattern: String,
        transform: (String, [String]) -> String
    ) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: []) else {
            return input
        }
        let tagPattern = #"<[^>]+>"#
        guard let tagRegex = try? NSRegularExpression(pattern: tagPattern, options: []) else {
            return applyMatchTransform(in: input, regex: regex, transform: transform)
        }
        let ns = input as NSString
        let tagMatches = tagRegex.matches(in: input, range: NSRange(location: 0, length: ns.length))
        if tagMatches.isEmpty {
            return applyMatchTransform(in: input, regex: regex, transform: transform)
        }

        var output = ""
        output.reserveCapacity(input.count)
        var cursor = 0
        for tagMatch in tagMatches {
            let r = tagMatch.range
            if r.location > cursor {
                let textPart = ns.substring(with: NSRange(location: cursor, length: r.location - cursor))
                output += applyMatchTransform(in: textPart, regex: regex, transform: transform)
            }
            output += ns.substring(with: r)
            cursor = r.location + r.length
        }
        if cursor < ns.length {
            let tail = ns.substring(from: cursor)
            output += applyMatchTransform(in: tail, regex: regex, transform: transform)
        }
        return output
    }

    private static func applyMatchTransform(
        in segment: String,
        regex: NSRegularExpression,
        transform: (String, [String]) -> String
    ) -> String {
        let ns = segment as NSString
        let matches = regex.matches(in: segment, range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else { return segment }

        var result = ""
        result.reserveCapacity(segment.count + 16)
        var cursor = 0
        for match in matches {
            let fullRange = match.range
            if fullRange.location > cursor {
                result += ns.substring(with: NSRange(location: cursor, length: fullRange.location - cursor))
            }
            let fullString = ns.substring(with: fullRange)
            var groups: [String] = []
            if match.numberOfRanges > 1 {
                for idx in 1..<match.numberOfRanges {
                    let gRange = match.range(at: idx)
                    groups.append(gRange.location != NSNotFound ? ns.substring(with: gRange) : "")
                }
            }
            result += transform(fullString, groups)
            cursor = fullRange.location + fullRange.length
        }
        if cursor < ns.length {
            result += ns.substring(from: cursor)
        }
        return result
    }

    private static func replaceASCIIMathOperators(_ input: String) -> String {
        var s = input
        s = s.replacingOccurrences(of: "&lt;==&gt;", with: "⇔")
        s = s.replacingOccurrences(of: "&lt;=", with: "≤")
        s = s.replacingOccurrences(of: "&gt;=", with: "≥")
        s = s.replacingOccurrences(of: "!=", with: "≠")
        s = replaceRegex(in: s, pattern: #"\blog2\b"#, template: #"log<sub class="m-sub">2</sub>"#)
        s = replaceRegex(in: s, pattern: #"\blog2([A-Za-z0-9\(])"#, template: #"log<sub class="m-sub">2</sub>$1"#)
        return s
    }

    private static func replaceSimpleSlashFractions(_ input: String) -> String {
        replaceRegex(
            in: input,
            pattern: #"(?<![:/\w])(\d{1,3})/(\d{1,3})(?![/\d])"#,
            template: #"<span class="m-frac"><span class="m-num">$1</span><span class="m-den">$2</span></span>"#
        )
    }

    private static func replaceRegex(in input: String, pattern: String, template: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: []) else {
            return input
        }
        let range = NSRange(input.startIndex..<input.endIndex, in: input)
        return regex.stringByReplacingMatches(in: input, options: [], range: range, withTemplate: template)
    }

    /// 基于 Foundation `XMLParser` 严格白名单净化外部 SVG。
    public static func sanitizeSVGMarkup(_ rawSVG: String) -> String {
        let trimmed = rawSVG.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let data = trimmed.data(using: .utf8) else {
            return ""
        }
        if trimmed.range(of: #"<!(?:DOCTYPE|ENTITY)"#, options: [.regularExpression, .caseInsensitive]) != nil {
            return ""
        }

        let sanitizer = StrictSVGAllowlistSanitizer()
        let parser = XMLParser(data: data)
        parser.shouldProcessNamespaces = false
        parser.shouldReportNamespacePrefixes = false
        parser.shouldResolveExternalEntities = false
        parser.delegate = sanitizer

        guard parser.parse(), !sanitizer.didAbort, sanitizer.hasValidSVGRoot else {
            return ""
        }
        return sanitizer.output.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: 独立视觉资产 HTML 渲染（零白屏交互图 / 参数化 SVG / 表格 / 透明公式 / 演练卡）

    private static func tableAssetID(index: Int) -> String {
        "asset-table-\(index + 1)"
    }

    private static func resolvedTables(from result: AIAnalysisResult) -> [AIMarkdownTable] {
        AIResponseParser.collectAllTables(
            explicitTables: result.tables,
            steps: result.steps
        )
    }

    private static func normalizedTitle(_ raw: String?, fallback: String) -> String {
        let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? fallback : trimmed
    }

    private static func renderTableMarkup(_ table: AIMarkdownTable) -> String {
        let theadHTML: String
        if table.headers.isEmpty {
            theadHTML = ""
        } else {
            let cols = table.headers.map { "<th>\(formatInlineProseToHTML($0))</th>" }.joined()
            theadHTML = "<thead><tr>\(cols)</tr></thead>"
        }
        let tbodyRows = table.rows.map { row in
            let cols = row.map { "<td>\(formatInlineProseToHTML($0))</td>" }.joined()
            return "<tr>\(cols)</tr>"
        }.joined()
        return "<table class=\"ai-table\">\(theadHTML)<tbody>\(tbodyRows)</tbody></table>"
    }

    private static func renderStandaloneFunctionPlotHTML(
        plotSpec: AIPlotSpec,
        title: String,
        assetPaths: AIMathCardAssetPaths,
        theme: AIMathCardTheme
    ) -> String {
        var sanitizedSpec = plotSpec
        sanitizedSpec.svgMarkup = nil
        let encodedSpec = encodeJSONForScript(sanitizedSpec)
        let hasParams = !plotSpec.parameters.isEmpty || plotSpec.curves.contains { !$0.parameters.isEmpty }
        let hasMultiCurveLegend = plotSpec.curves.count > 1
        let legendHTML = hasMultiCurveLegend ? "<div id=\"inkbridge-curve-legend\" class=\"ib-curve-legend\" style=\"padding-top:26px;\"></div>" : ""
        let watermarkHTML = hasMultiCurveLegend ? "" : "<div id=\"inkbridge-watermark\" class=\"ib-watermark-formula\"></div>"
        let drawerHTML = hasParams ? "<div id=\"inkbridge-param-drawer\" class=\"ib-param-drawer is-collapsed\"></div>" : ""
        let keyPointChips: String = {
            let chips = plotSpec.keyPoints.map { pt in
                let text = pt.label.isEmpty
                    ? "(\(formatCleanNumber(pt.x)), \(formatCleanNumber(pt.y)))"
                    : pt.label
                return "<span class=\"kp-chip\">\(formatInlineProseToHTML(text))</span>"
            }.joined()
            return "<div id=\"inkbridge-kp-row\" class=\"kp-row\">\(chips)</div>"
        }()

        return """
        <!DOCTYPE html>
        <html lang="zh-CN" data-theme="\(theme.rawValue)">
        <head>
          <meta charset="UTF-8" />
          <meta name="viewport" content="width=device-width, initial-scale=1.0" />
          <title>\(escapeHTMLContent(title))</title>
          <link rel="stylesheet" href="\(escapeHTMLAttribute(assetPaths.katexCSSPath))" />
          <style>
            :root {
              --bg: #FFFFFF;
              --surface: #FFFFFF;
              --surface-soft: #F4F6FA;
              --ink: #181A1F;
              --ink-secondary: #4B5563;
              --border: #E2E6EE;
              --accent: #1E78FF;
              --accent-soft: #EEF5FF;
            }
            html[data-theme="dark"] {
              --bg: #1B1E25;
              --surface: #222631;
              --surface-soft: #252A34;
              --ink: #F3F4F6;
              --ink-secondary: #A1A7B3;
              --border: #323846;
              --accent: #4C94FF;
              --accent-soft: rgba(76, 148, 255, 0.22);
            }
            * { box-sizing: border-box; }
            html, body {
              margin: 0;
              padding: 0;
              width: 100%;
              height: 100%;
              background: var(--bg);
              color: var(--ink);
              font-family: -apple-system, BlinkMacSystemFont, "SF Pro Text", "PingFang SC", sans-serif;
              overflow: hidden;
            }
            .standalone-plot-root {
              position: relative;
              width: 100%;
              height: 100%;
              display: flex;
              flex-direction: column;
              padding: 6px;
              gap: 4px;
            }
            .plot-stage {
              flex: 1 1 auto;
              min-height: 0;
              width: 100%;
              border-radius: 8px;
              overflow: hidden;
            }
            .plot-stage.is-fallback {
              display: flex;
              align-items: center;
              justify-content: center;
              padding: 12px;
              font-size: 12px;
              color: var(--ink-secondary);
              background: var(--surface-soft);
            }
            .kp-row {
              flex: 0 0 auto;
              display: flex;
              flex-wrap: wrap;
              gap: 5px;
            }
            .kp-row:empty { display: none; }
            .kp-chip {
              font-size: 11px;
              line-height: 1.45;
              padding: 2px 8px;
              border-radius: 999px;
              background: var(--surface-soft);
              border: 1px solid var(--border);
              color: var(--ink);
            }
            .m-sup, .m-sub { position: relative; line-height: 0; font-size: 0.72em; }
            .m-frac { display: inline-flex; flex-direction: column; align-items: center; vertical-align: middle; transform: translateY(-0.07em); font-size: 0.82em; line-height: 1.04; margin: 0 0.14em; }
            .m-frac > .m-num { padding: 0 0.22em 0.08em; border-bottom: 1.05px solid currentColor; }
            .m-frac > .m-den { padding: 0.08em 0.22em 0; }
            \(AIInteractivePlotRuntime.sharedCSS)
          </style>
        </head>
        <body>
          <main id="inkbridge-plot-shell" class="standalone-plot-root ib-plot-shell is-standalone">
            \(watermarkHTML)
            \(legendHTML)
            <div id="inkbridge-standalone-plot" class="plot-stage" aria-label="\(escapeHTMLAttribute(title))"></div>
            \(keyPointChips)
            \(drawerHTML)
          </main>
          <script src="\(escapeHTMLAttribute(assetPaths.katexJSPath))"></script>
          <script src="\(escapeHTMLAttribute(assetPaths.functionPlotJSPath))"></script>
          <script>
            (function () {
              'use strict';
              var spec = \(encodedSpec);
              \(AIInteractivePlotRuntime.runtimeScriptSource())

              if (typeof window.katex !== 'undefined' && typeof window.katex.render === 'function') {
                var nodes = document.querySelectorAll('[data-latex]');
                for (var i = 0; i < nodes.length; i++) {
                  var rawTex = nodes[i].getAttribute('data-latex') || '';
                  var tex = InkBridgePlotRuntime.stripOuterMathDelimiters(rawTex);
                  if (!tex) continue;
                  var isDisp = nodes[i].getAttribute('data-display') === '1';
                  try { window.katex.render(tex, nodes[i], { displayMode: isDisp, throwOnError: false, strict: 'ignore' }); } catch (_) {}
                }
              }

              InkBridgePlotRuntime.mount({
                spec: spec,
                stage: document.getElementById('inkbridge-standalone-plot'),
                shell: document.getElementById('inkbridge-plot-shell'),
                legendEl: document.getElementById('inkbridge-curve-legend'),
                kpContainer: document.getElementById('inkbridge-kp-row'),
                watermarkEl: document.getElementById('inkbridge-watermark'),
                drawerHost: document.getElementById('inkbridge-param-drawer'),
                isStandalone: true
              });
            })();
          </script>
        </body>
        </html>
        """
    }

    private static func renderStandaloneSVGHTML(
        sanitizedSVG: String,
        plotSpec: AIPlotSpec?,
        title: String,
        assetPaths: AIMathCardAssetPaths,
        theme: AIMathCardTheme
    ) -> String {
        let hasSVGParams = (plotSpec?.parameters.isEmpty == false) && (plotSpec?.svgParamBindings.isEmpty == false)
        let extraHead = hasSVGParams
            ? "<link rel=\"stylesheet\" href=\"\(escapeHTMLAttribute(assetPaths.katexCSSPath))\" />"
            : ""
        let extraCSS = hasSVGParams ? AIInteractivePlotRuntime.sharedCSS : ""
        let drawerHTML = hasSVGParams ? "<div id=\"inkbridge-param-drawer\" class=\"ib-param-drawer is-collapsed\"></div>" : ""
        let scriptSection: String
        if hasSVGParams, var spec = plotSpec {
            spec.svgMarkup = nil
            spec.curves = []
            let encodedSpec = encodeJSONForScript(spec)
            scriptSection = """
            <script src="\(escapeHTMLAttribute(assetPaths.katexJSPath))"></script>
            <script>
              (function () {
                'use strict';
                var spec = \(encodedSpec);
                \(AIInteractivePlotRuntime.runtimeScriptSource())
                InkBridgePlotRuntime.mount({
                  spec: spec,
                  stage: null,
                  svgWrap: document.getElementById('inkbridge-svg-wrap'),
                  shell: document.getElementById('inkbridge-svg-shell'),
                  drawerHost: document.getElementById('inkbridge-param-drawer'),
                  isStandalone: true
                });
              })();
            </script>
            """
        } else {
            scriptSection = ""
        }

        return """
        <!DOCTYPE html>
        <html lang="zh-CN" data-theme="\(theme.rawValue)">
        <head>
          <meta charset="UTF-8" />
          <meta name="viewport" content="width=device-width, initial-scale=1.0" />
          <title>\(escapeHTMLContent(title))</title>
          \(extraHead)
          <style>
            :root {
              --bg: #FFFFFF;
              --surface: #FFFFFF;
              --surface-soft: #F4F6FA;
              --ink: #181A1F;
              --ink-secondary: #4B5563;
              --border: #E2E6EE;
              --accent: #1E78FF;
              --accent-soft: #EEF5FF;
            }
            html[data-theme="dark"] {
              --bg: #1B1E25;
              --surface: #222631;
              --surface-soft: #252A34;
              --ink: #F3F4F6;
              --ink-secondary: #A1A7B3;
              --border: #323846;
              --accent: #4C94FF;
              --accent-soft: rgba(76, 148, 255, 0.22);
            }
            * { box-sizing: border-box; }
            html, body {
              margin: 0;
              padding: 0;
              width: 100%;
              height: 100%;
              background: var(--bg);
              color: var(--ink);
              font-family: -apple-system, BlinkMacSystemFont, "SF Pro Text", "PingFang SC", sans-serif;
              overflow: hidden;
            }
            .standalone-svg-root {
              position: relative;
              width: 100%;
              height: 100%;
              padding: 10px;
              display: flex;
              align-items: center;
              justify-content: center;
            }
            .standalone-svg-root svg {
              width: 100%;
              height: 100%;
              max-width: 100%;
              max-height: 100%;
              display: block;
            }
            \(extraCSS)
          </style>
        </head>
        <body>
          <main id="inkbridge-svg-shell" class="standalone-svg-root" aria-label="\(escapeHTMLAttribute(title))">
            <div id="inkbridge-svg-wrap" style="width:100%;height:100%;display:flex;align-items:center;justify-content:center;">\(sanitizedSVG)</div>
            \(drawerHTML)
          </main>
          \(scriptSection)
        </body>
        </html>
        """
    }

    private static func renderStandaloneTableHTML(
        table: AIMarkdownTable,
        title: String,
        assetPaths: AIMathCardAssetPaths,
        theme: AIMathCardTheme
    ) -> String {
        let titleMarkup = formatInlineProseToHTML(title)
        let tableMarkup = renderTableMarkup(table)
        return """
        <!DOCTYPE html>
        <html lang="zh-CN" data-theme="\(theme.rawValue)">
        <head>
          <meta charset="UTF-8" />
          <meta name="viewport" content="width=device-width, initial-scale=1.0" />
          <title>\(escapeHTMLContent(title))</title>
          <link rel="stylesheet" href="\(escapeHTMLAttribute(assetPaths.katexCSSPath))" />
          <style>
            :root {
              --bg: #FFFFFF;
              --surface-soft: #F4F6FA;
              --ink: #181A1F;
              --ink-secondary: #4B5563;
              --border: #DCE2EC;
            }
            html[data-theme="dark"] {
              --bg: #1B1E25;
              --surface-soft: #252A34;
              --ink: #F3F4F6;
              --ink-secondary: #A1A7B3;
              --border: #323846;
            }
            * { box-sizing: border-box; }
            html, body {
              margin: 0;
              padding: 0;
              width: 100%;
              height: 100%;
              background: var(--bg);
              color: var(--ink);
              font-family: -apple-system, BlinkMacSystemFont, "SF Pro Text", "PingFang SC", sans-serif;
              font-size: 13px;
              line-height: 1.85;
              -webkit-font-smoothing: antialiased;
            }
            .standalone-table-root {
              padding: 10px 12px 12px;
              width: 100%;
              height: 100%;
              overflow: auto;
            }
            .table-caption {
              font-size: 12px;
              font-weight: 600;
              color: var(--ink-secondary);
              margin: 0 0 8px;
            }
            .ai-table {
              width: 100%;
              border-collapse: collapse;
              border: 1px solid var(--border);
              border-radius: 8px;
              overflow: hidden;
            }
            .ai-table th, .ai-table td {
              padding: 8px 10px;
              text-align: left;
              border-bottom: 1px solid var(--border);
              vertical-align: middle;
            }
            .ai-table th {
              background: var(--surface-soft);
              font-weight: 600;
              color: var(--ink);
            }
            .ai-table tbody tr:nth-child(even) { background: rgba(148, 163, 184, 0.06); }
            .ai-table tbody tr:last-child td { border-bottom: none; }
            .m-sup, .m-sub { position: relative; line-height: 0; font-size: 0.72em; }
            .m-frac { display: inline-flex; flex-direction: column; align-items: center; vertical-align: middle; transform: translateY(-0.07em); font-size: 0.82em; line-height: 1.04; margin: 0 0.14em; }
            .m-frac > .m-num { padding: 0 0.22em 0.08em; border-bottom: 1.05px solid currentColor; }
            .m-frac > .m-den { padding: 0.08em 0.22em 0; }
          </style>
        </head>
        <body>
          <main class="standalone-table-root">
            <div class="table-caption">\(titleMarkup)</div>
            \(tableMarkup)
          </main>
          <script src="\(escapeHTMLAttribute(assetPaths.katexJSPath))"></script>
          <script>
            (function () {
              'use strict';
              function stripDelims(s) {
                s = (s || '').trim();
                for (var k = 0; k < 3; k++) {
                  if (s.length >= 4 && s.slice(0, 2) === '$$' && s.slice(-2) === '$$' && s.slice(2, -2).indexOf('$$') < 0) s = s.slice(2, -2).trim();
                  else if (s.length >= 4 && s.slice(0, 2) === '\\[' && s.slice(-2) === '\\]' && s.slice(2, -2).indexOf('\\]') < 0) s = s.slice(2, -2).trim();
                  else if (s.length >= 4 && s.slice(0, 2) === '\\(' && s.slice(-2) === '\\)' && s.slice(2, -2).indexOf('\\)') < 0) s = s.slice(2, -2).trim();
                  else if (s.length >= 2 && s.charAt(0) === '$' && s.charAt(s.length - 1) === '$' && s.slice(1, -1).indexOf('$') < 0) s = s.slice(1, -1).trim();
                  else break;
                }
                return s;
              }
              if (typeof window.katex === 'undefined' || typeof window.katex.render !== 'function') return;
              var nodes = document.querySelectorAll('[data-latex]');
              for (var i = 0; i < nodes.length; i++) {
                var tex = stripDelims(nodes[i].getAttribute('data-latex') || '');
                if (!tex) continue;
                var isDisp = nodes[i].getAttribute('data-display') === '1';
                try { window.katex.render(tex, nodes[i], { displayMode: isDisp, throwOnError: false, strict: 'ignore' }); } catch (_) {}
              }
            })();
          </script>
        </body>
        </html>
        """
    }

    /// 透明融合高清印刷体公式独立页面（无标题栏、无厚重底框，贴入画布自然融入纸面或课件）。
    private static func renderStandaloneFormulaBlockHTML(
        latex: String,
        title: String,
        assetPaths: AIMathCardAssetPaths,
        theme: AIMathCardTheme
    ) -> String {
        let formulaHTML = renderFormulaFieldHTML(latex, className: "formula-content", displayMode: true)
        return """
        <!DOCTYPE html>
        <html lang="zh-CN" data-theme="\(theme.rawValue)">
        <head>
          <meta charset="UTF-8" />
          <meta name="viewport" content="width=device-width, initial-scale=1.0" />
          <title>\(escapeHTMLContent(title))</title>
          <link rel="stylesheet" href="\(escapeHTMLAttribute(assetPaths.katexCSSPath))" />
          <style>
            :root { --ink: #181A1F; }
            html[data-theme="dark"] { --ink: #F3F4F6; }
            * { box-sizing: border-box; }
            html, body {
              margin: 0;
              padding: 0;
              width: 100%;
              height: 100%;
              background: transparent;
              color: var(--ink);
              font-family: -apple-system, BlinkMacSystemFont, "SF Pro Text", "PingFang SC", serif;
              overflow: hidden;
            }
            .standalone-formula-root {
              width: 100%;
              height: 100%;
              padding: 8px 14px;
              display: flex;
              align-items: center;
              justify-content: center;
              background: transparent;
            }
            .formula-content {
              font-size: 20px;
              line-height: 1.85;
              color: var(--ink);
              max-width: 100%;
              overflow-x: auto;
            }
            .m-sup, .m-sub { position: relative; line-height: 0; font-size: 0.72em; }
            .m-frac { display: inline-flex; flex-direction: column; align-items: center; vertical-align: middle; transform: translateY(-0.07em); font-size: 0.82em; line-height: 1.04; margin: 0 0.14em; }
            .m-frac > .m-num { padding: 0 0.22em 0.08em; border-bottom: 1.05px solid currentColor; }
            .m-frac > .m-den { padding: 0.08em 0.22em 0; }
          </style>
        </head>
        <body>
          <main class="standalone-formula-root" aria-label="\(escapeHTMLAttribute(title))">
            \(formulaHTML)
          </main>
          <script src="\(escapeHTMLAttribute(assetPaths.katexJSPath))"></script>
          <script>
            (function () {
              'use strict';
              function stripDelims(s) {
                s = (s || '').trim();
                for (var k = 0; k < 3; k++) {
                  if (s.length >= 4 && s.slice(0, 2) === '$$' && s.slice(-2) === '$$' && s.slice(2, -2).indexOf('$$') < 0) s = s.slice(2, -2).trim();
                  else if (s.length >= 4 && s.slice(0, 2) === '\\[' && s.slice(-2) === '\\]' && s.slice(2, -2).indexOf('\\]') < 0) s = s.slice(2, -2).trim();
                  else if (s.length >= 4 && s.slice(0, 2) === '\\(' && s.slice(-2) === '\\)' && s.slice(2, -2).indexOf('\\)') < 0) s = s.slice(2, -2).trim();
                  else if (s.length >= 2 && s.charAt(0) === '$' && s.charAt(s.length - 1) === '$' && s.slice(1, -1).indexOf('$') < 0) s = s.slice(1, -1).trim();
                  else break;
                }
                return s;
              }
              if (typeof window.katex === 'undefined' || typeof window.katex.render !== 'function') return;
              var nodes = document.querySelectorAll('[data-latex]');
              for (var i = 0; i < nodes.length; i++) {
                var tex = stripDelims(nodes[i].getAttribute('data-latex') || '');
                if (!tex) continue;
                var isDisp = nodes[i].getAttribute('data-display') === '1' || !nodes[i].classList.contains('inline-tex');
                try { window.katex.render(tex, nodes[i], { displayMode: isDisp, throwOnError: false, strict: 'ignore' }); } catch (_) {}
              }
            })();
          </script>
        </body>
        </html>
        """
    }

    /// 独立同型变式练习卡（自带点击揭晓答案遮罩条，投屏课堂默认隐藏答案防剧透）。
    private static func renderStandalonePracticeCardHTML(
        item: AIPracticeItem,
        index: Int,
        assetPaths: AIMathCardAssetPaths,
        theme: AIMathCardTheme
    ) -> String {
        let diffClass = "is-\(item.difficulty.rawValue)"
        let hintSection = item.hint.isEmpty
            ? ""
            : """
            <button type="button" class="p-btn" data-toggle="p-hint" data-open="收起提示" data-closed="思路提示">思路提示</button>
            """
        let hintBox = item.hint.isEmpty
            ? ""
            : "<div id=\"p-hint\" class=\"p-box is-hidden\">\(formatInlineProseToHTML(item.hint))</div>"
        let hasAnswer = !item.answerLatex.isEmpty || !item.briefSolution.isEmpty
        let ansFormula = item.answerLatex.isEmpty
            ? ""
            : renderFormulaFieldHTML(item.answerLatex, className: "p-ans-formula", displayMode: false)
        let brief = item.briefSolution.isEmpty
            ? ""
            : "<div class=\"p-brief\">\(formatInlineProseToHTML(item.briefSolution))</div>"
        let answerVeil = hasAnswer
            ? """
            <div class="answer-veil" id="p-answer-veil" role="button" tabindex="0">
              <div class="veil-mask" id="p-veil-mask">点击揭晓答案与解析</div>
              <div class="veil-body is-hidden" id="p-veil-body">\(ansFormula)\(brief)</div>
            </div>
            """
            : ""

        return """
        <!DOCTYPE html>
        <html lang="zh-CN" data-theme="\(theme.rawValue)">
        <head>
          <meta charset="UTF-8" />
          <meta name="viewport" content="width=device-width, initial-scale=1.0" />
          <title>变式练习 \(index + 1)</title>
          <link rel="stylesheet" href="\(escapeHTMLAttribute(assetPaths.katexCSSPath))" />
          <style>
            :root {
              --bg: #FFFFFF;
              --surface-soft: #F4F5F7;
              --ink: #181A1F;
              --ink-secondary: #4B5563;
              --border: #E2E5EB;
              --accent: #1E78FF;
              --accent-soft: #EEF5FF;
              --ok: #2E9E62;
              --ok-soft: rgba(46, 158, 98, 0.11);
              --warn: #D99216;
              --warn-soft: rgba(217, 146, 22, 0.12);
            }
            html[data-theme="dark"] {
              --bg: #1B1E25;
              --surface-soft: #252A34;
              --ink: #F3F4F6;
              --ink-secondary: #A1A7B3;
              --border: #323846;
              --accent: #4C94FF;
              --accent-soft: rgba(76, 148, 255, 0.14);
            }
            * { box-sizing: border-box; }
            html, body {
              margin: 0;
              padding: 0;
              width: 100%;
              height: 100%;
              background: var(--bg);
              color: var(--ink);
              font-family: -apple-system, BlinkMacSystemFont, "SF Pro Text", "PingFang SC", sans-serif;
              font-size: 13.5px;
              line-height: 1.9;
            }
            .practice-root {
              padding: 34px 14px 12px;
              width: 100%;
              height: 100%;
              overflow: auto;
            }
            .p-head {
              display: flex;
              align-items: center;
              justify-content: flex-start;
              gap: 8px;
              margin-bottom: 8px;
            }
            .p-badge {
              font-size: 11px;
              font-weight: 600;
              padding: 1px 8px;
              border-radius: 999px;
              background: var(--accent-soft);
              color: var(--accent);
            }
            .p-badge.is-basic { background: var(--ok-soft); color: var(--ok); }
            .p-badge.is-challenge { background: var(--warn-soft); color: var(--warn); }
            .p-action-row {
              display: flex;
              align-items: flex-start;
              gap: 8px;
            }
            .p-btn {
              flex: 0 0 auto;
              appearance: none;
              border: 1px solid var(--border);
              background: var(--surface-soft);
              color: var(--ink);
              border-radius: 8px;
              padding: 8px 10px;
              font-size: 12px;
              font-weight: 600;
              line-height: 1.3;
              white-space: nowrap;
              cursor: pointer;
            }
            .p-stem { margin-bottom: 10px; }
            .p-box {
              margin: 8px 0 0;
              padding: 7px 10px;
              border-radius: 8px;
              background: var(--surface-soft);
              font-size: 12.5px;
              color: var(--ink-secondary);
            }
            .answer-veil {
              flex: 1 1 auto;
              min-width: 0;
              border: 1px dashed var(--border);
              border-radius: 9px;
              padding: 8px 11px;
              background: var(--surface-soft);
              cursor: pointer;
              user-select: none;
            }
            .veil-mask {
              text-align: center;
              font-size: 12px;
              font-weight: 600;
              color: var(--accent);
              padding: 2px 0;
            }
            .p-ans-formula {
              font-weight: 600;
              color: var(--accent);
              margin-bottom: 4px;
            }
            .p-brief {
              font-size: 12.5px;
              color: var(--ink-secondary);
            }
            .is-hidden { display: none; }
            .m-sup, .m-sub { position: relative; line-height: 0; font-size: 0.72em; }
            .m-frac { display: inline-flex; flex-direction: column; align-items: center; vertical-align: middle; transform: translateY(-0.07em); font-size: 0.82em; line-height: 1.04; margin: 0 0.14em; }
            .m-frac > .m-num { padding: 0 0.22em 0.08em; border-bottom: 1.05px solid currentColor; }
            .m-frac > .m-den { padding: 0.08em 0.22em 0; }
          </style>
        </head>
        <body>
          <main class="practice-root">
            <div class="p-head">
              <span class="p-badge \(diffClass)">变式练习 \(index + 1) · \(escapeHTMLContent(item.difficulty.displayName))</span>
            </div>
            <div class="p-stem">\(formatInlineProseToHTML(item.stem))</div>
            <div class="p-action-row">
              \(hintSection)
              \(answerVeil)
            </div>
            \(hintBox)
          </main>
          <script src="\(escapeHTMLAttribute(assetPaths.katexJSPath))"></script>
          <script>
            (function () {
              'use strict';
              function stripDelims(s) {
                s = (s || '').trim();
                for (var k = 0; k < 3; k++) {
                  if (s.length >= 4 && s.slice(0, 2) === '$$' && s.slice(-2) === '$$' && s.slice(2, -2).indexOf('$$') < 0) s = s.slice(2, -2).trim();
                  else if (s.length >= 4 && s.slice(0, 2) === '\\[' && s.slice(-2) === '\\]' && s.slice(2, -2).indexOf('\\]') < 0) s = s.slice(2, -2).trim();
                  else if (s.length >= 4 && s.slice(0, 2) === '\\(' && s.slice(-2) === '\\)' && s.slice(2, -2).indexOf('\\)') < 0) s = s.slice(2, -2).trim();
                  else if (s.length >= 2 && s.charAt(0) === '$' && s.charAt(s.length - 1) === '$' && s.slice(1, -1).indexOf('$') < 0) s = s.slice(1, -1).trim();
                  else break;
                }
                return s;
              }
              if (typeof window.katex !== 'undefined' && typeof window.katex.render === 'function') {
                var nodes = document.querySelectorAll('[data-latex]');
                for (var i = 0; i < nodes.length; i++) {
                  var tex = stripDelims(nodes[i].getAttribute('data-latex') || '');
                  if (!tex) continue;
                  var isDisp = nodes[i].getAttribute('data-display') === '1';
                  try { window.katex.render(tex, nodes[i], { displayMode: isDisp, throwOnError: false, strict: 'ignore' }); } catch (_) {}
                }
              }
              var btn = document.querySelector('[data-toggle]');
              if (btn) {
                btn.addEventListener('click', function () {
                  var el = document.getElementById(btn.getAttribute('data-toggle'));
                  if (!el) return;
                  var open = el.classList.contains('is-hidden');
                  el.classList.toggle('is-hidden', !open);
                  btn.textContent = open ? btn.getAttribute('data-open') : btn.getAttribute('data-closed');
                });
              }
              var veil = document.getElementById('p-answer-veil');
              if (veil) {
                veil.addEventListener('click', function () {
                  var mask = document.getElementById('p-veil-mask');
                  var body = document.getElementById('p-veil-body');
                  if (!mask || !body) return;
                  var revealed = !body.classList.contains('is-hidden');
                  body.classList.toggle('is-hidden', revealed);
                  mask.classList.toggle('is-hidden', !revealed);
                });
              }
            })();
          </script>
        </body>
        </html>
        """
    }

    private static func encodeJSONForScript<T: Encodable>(_ value: T) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(value),
              var json = String(data: data, encoding: .utf8) else {
            return "{}"
        }
        json = json.replacingOccurrences(of: "</", with: "<\\/")
        return json
    }

    private static func encodeResultForScript(_ result: AIAnalysisResult) -> String {
        var sanitized = result
        if sanitized.plotSpec != nil {
            sanitized.plotSpec?.svgMarkup = nil
        }
        return encodeJSONForScript(sanitized)
    }

    private static func intentDisplayLabel(_ intent: AIAnalysisIntent) -> String {
        switch intent {
        case .solve: return "解答"
        case .plot: return "函数图像"
        case .both: return "解题 + 图解"
        case .typeset: return "印刷公式"
        case .grade: return "批改"
        case .practice: return "变式练习"
        }
    }

    private static func formatCleanNumber(_ value: Double) -> String {
        if value.rounded() == value {
            return String(Int(value))
        }
        return String(format: "%.2f", value)
    }

    private static func escapeHTMLContent(_ text: String) -> String {
        text
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }

    private static func escapeHTMLAttribute(_ text: String) -> String {
        escapeHTMLContent(text)
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&#39;")
    }
}

// MARK: - 严格白名单 SVG XML 净化器

private final class StrictSVGAllowlistSanitizer: NSObject, XMLParserDelegate {
    private static let allowedElements: [String: String] = [
        "svg": "svg",
        "g": "g",
        "path": "path",
        "circle": "circle",
        "ellipse": "ellipse",
        "rect": "rect",
        "line": "line",
        "polyline": "polyline",
        "polygon": "polygon",
        "text": "text",
        "tspan": "tspan",
        "defs": "defs",
        "marker": "marker",
        "lineargradient": "linearGradient",
        "radialgradient": "radialGradient",
        "stop": "stop",
        "clippath": "clipPath",
        "title": "title",
        "desc": "desc"
    ]

    private static let allowedAttributes: [String: String] = [
        "xmlns": "xmlns",
        "viewbox": "viewBox",
        "width": "width",
        "height": "height",
        "preserveaspectratio": "preserveAspectRatio",
        "id": "id",
        "class": "class",
        "transform": "transform",
        "d": "d",
        "x": "x",
        "y": "y",
        "x1": "x1",
        "y1": "y1",
        "x2": "x2",
        "y2": "y2",
        "cx": "cx",
        "cy": "cy",
        "r": "r",
        "rx": "rx",
        "ry": "ry",
        "points": "points",
        "dx": "dx",
        "dy": "dy",
        "rotate": "rotate",
        "textlength": "textLength",
        "offset": "offset",
        "gradientunits": "gradientUnits",
        "gradienttransform": "gradientTransform",
        "markerwidth": "markerWidth",
        "markerheight": "markerHeight",
        "refx": "refX",
        "refy": "refY",
        "orient": "orient",
        "markerunits": "markerUnits",
        "fill": "fill",
        "fill-opacity": "fill-opacity",
        "fill-rule": "fill-rule",
        "stroke": "stroke",
        "stroke-width": "stroke-width",
        "stroke-opacity": "stroke-opacity",
        "stroke-linecap": "stroke-linecap",
        "stroke-linejoin": "stroke-linejoin",
        "stroke-dasharray": "stroke-dasharray",
        "stroke-dashoffset": "stroke-dashoffset",
        "stroke-miterlimit": "stroke-miterlimit",
        "opacity": "opacity",
        "color": "color",
        "font-family": "font-family",
        "font-size": "font-size",
        "font-weight": "font-weight",
        "font-style": "font-style",
        "text-anchor": "text-anchor",
        "dominant-baseline": "dominant-baseline",
        "alignment-baseline": "alignment-baseline",
        "baseline-shift": "baseline-shift",
        "stop-color": "stop-color",
        "stop-opacity": "stop-opacity",
        "vector-effect": "vector-effect",
        "marker-start": "marker-start",
        "marker-mid": "marker-mid",
        "marker-end": "marker-end",
        "clip-path": "clip-path",
        "aria-label": "aria-label",
        "role": "role"
    ]

    private static let textBearingElements: Set<String> = ["text", "tspan", "title", "desc"]

    private(set) var output = ""
    private(set) var hasValidSVGRoot = false
    private(set) var didAbort = false

    private var seenRoot = false
    private var skipDepth = 0
    private var openAllowedStack: [String] = []
    private var pendingTextBuffer = ""

    private func flushPendingTextBuffer() {
        guard !pendingTextBuffer.isEmpty else { return }
        let cleaned = Self.sanitizeSVGMathText(pendingTextBuffer)
        output += Self.escapeXMLText(cleaned)
        pendingTextBuffer = ""
    }

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?,
        attributes attributeDict: [String: String] = [:]
    ) {
        flushPendingTextBuffer()
        let lowerName = elementName.lowercased()
        if !seenRoot {
            seenRoot = true
            guard lowerName == "svg" else {
                didAbort = true
                parser.abortParsing()
                return
            }
            hasValidSVGRoot = true
        }

        if skipDepth > 0 {
            skipDepth += 1
            return
        }

        guard let canonicalTag = Self.allowedElements[lowerName] else {
            skipDepth = 1
            return
        }

        openAllowedStack.append(canonicalTag)
        output += "<\(canonicalTag)"

        let sortedAttrs = attributeDict.sorted { $0.key.lowercased() < $1.key.lowercased() }
        for (rawKey, rawValue) in sortedAttrs {
            let lowerKey = rawKey.lowercased()
            if lowerKey.hasPrefix("on") { continue }
            guard let canonicalAttr = Self.allowedAttributes[lowerKey] else { continue }
            guard let safeValue = Self.sanitizeAttributeValue(rawValue, attribute: canonicalAttr) else { continue }
            output += " \(canonicalAttr)=\"\(Self.escapeXMLAttribute(safeValue))\""
        }
        output += ">"
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        guard skipDepth == 0, let current = openAllowedStack.last else { return }
        guard Self.textBearingElements.contains(current) else { return }
        pendingTextBuffer += string
    }

    func parser(
        _ parser: XMLParser,
        didEndElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?
    ) {
        if skipDepth > 0 {
            skipDepth -= 1
            return
        }
        flushPendingTextBuffer()
        guard let canonicalTag = openAllowedStack.popLast() else { return }
        output += "</\(canonicalTag)>"
    }

    /// 清理 AI 几何 SVG `<text>`/`<tspan>` 中可能混入的 `$...$` / `\(...\)` 定界符与常见 LaTeX 命令。
    private static func sanitizeSVGMathText(_ text: String) -> String {
        guard text.contains("$") || text.contains(#"\"#) || text.contains("^") else {
            return text
        }
        var s = text
            .replacingOccurrences(of: "$$", with: "")
            .replacingOccurrences(of: #"\("#, with: "")
            .replacingOccurrences(of: #"\)"#, with: "")
            .replacingOccurrences(of: #"\["#, with: "")
            .replacingOccurrences(of: #"\]"#, with: "")
            .replacingOccurrences(of: "$", with: "")
            .replacingOccurrences(of: #"\left"#, with: "")
            .replacingOccurrences(of: #"\right"#, with: "")

        let replacements: [(String, String)] = [
            (#"^\{\circ\}"#, "°"), (#"^\circ"#, "°"), (#"\circ"#, "°"),
            (#"\angle"#, "∠"), (#"\pi"#, "π"), (#"\infty"#, "∞"),
            (#"\leq"#, "≤"), (#"\le"#, "≤"), (#"\geq"#, "≥"), (#"\ge"#, "≥"),
            (#"\neq"#, "≠"), (#"\ne"#, "≠"), (#"\pm"#, "±"),
            (#"\cdot"#, "·"), (#"\times"#, "×"),
            (#"\alpha"#, "α"), (#"\beta"#, "β"), (#"\theta"#, "θ"),
            (#"\omega"#, "ω"), (#"\varphi"#, "φ"), (#"\phi"#, "φ"), (#"\Delta"#, "Δ")
        ]
        for (src, dst) in replacements {
            s = s.replacingOccurrences(of: src, with: dst)
        }

        if let fracRegex = try? NSRegularExpression(pattern: #"\\(?:d|t)?frac\{([^{}]+)\}\{([^{}]+)\}"#, options: []) {
            let range = NSRange(s.startIndex..<s.endIndex, in: s)
            s = fracRegex.stringByReplacingMatches(in: s, range: range, withTemplate: "$1\u{2044}$2")
        }
        if let textRegex = try? NSRegularExpression(pattern: #"\\text\{([^{}]+)\}"#, options: []) {
            let range = NSRange(s.startIndex..<s.endIndex, in: s)
            s = textRegex.stringByReplacingMatches(in: s, range: range, withTemplate: "$1")
        }
        if let sqrtRegex = try? NSRegularExpression(pattern: #"\\sqrt\{([^{}]+)\}"#, options: []) {
            let range = NSRange(s.startIndex..<s.endIndex, in: s)
            s = sqrtRegex.stringByReplacingMatches(in: s, range: range, withTemplate: "√($1)")
        }
        s = s
            .replacingOccurrences(of: "^2", with: "²")
            .replacingOccurrences(of: "^3", with: "³")
            .replacingOccurrences(of: "^{2}", with: "²")
            .replacingOccurrences(of: "^{3}", with: "³")
            .replacingOccurrences(of: "{", with: "")
            .replacingOccurrences(of: "}", with: "")
        return s
    }

    func parser(
        _ parser: XMLParser,
        foundUnparsedEntityDeclarationWithName name: String,
        publicID: String?,
        systemID: String?,
        notationName: String?
    ) {
        didAbort = true
        parser.abortParsing()
    }

    func parser(
        _ parser: XMLParser,
        foundExternalEntityDeclarationWithName name: String,
        publicID: String?,
        systemID: String?
    ) {
        didAbort = true
        parser.abortParsing()
    }

    func parser(
        _ parser: XMLParser,
        foundInternalEntityDeclarationWithName name: String,
        value: String?
    ) {
        didAbort = true
        parser.abortParsing()
    }

    private static func sanitizeAttributeValue(_ value: String, attribute: String) -> String? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if attribute == "xmlns" {
            return trimmed == "http://www.w3.org/2000/svg" ? trimmed : nil
        }

        let compactLower = trimmed.unicodeScalars
            .filter { !CharacterSet.whitespacesAndNewlines.contains($0) && !CharacterSet.controlCharacters.contains($0) }
            .map { String($0).lowercased() }
            .joined()

        let forbiddenSubstrings = ["javascript:", "vbscript:", "data:", "expression(", "@import", "behavior:"]
        for forbidden in forbiddenSubstrings where compactLower.contains(forbidden) {
            return nil
        }

        if compactLower.contains("url(") {
            let localRefPattern = #"^url\(\s*#[A-Za-z0-9_-]+\s*\)$"#
            guard trimmed.range(of: localRefPattern, options: .regularExpression) != nil else {
                return nil
            }
        }
        return trimmed
    }

    private static func escapeXMLText(_ text: String) -> String {
        text
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }

    private static func escapeXMLAttribute(_ text: String) -> String {
        escapeXMLText(text)
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&#39;")
    }
}
