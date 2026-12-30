import Foundation

// MARK: - 受控本地 JSXGraph 1.14.4 动态几何运行时模板（零 CDN / 零外部导航 / 零脚本注入）

/// 生成供独立动态几何图卡与内嵌解析卡加载的离线受控 JSXGraph HTML 模板与内联运行时脚本。
public enum GeometryRuntimeTemplate: Sendable {

    /// 生成独立贴页动态几何图卡 HTML（包含受控 JSXGraph 初始化、双向协议桥与离线静态 SVG 兜底）。
    public static func renderStandaloneHTML(
        evaluation: GeometryEvaluationResult,
        title: String = "动态几何图",
        assetPaths: AIMathCardAssetPaths = .standard,
        theme: AIMathCardTheme = .light,
        cardID: String = "",
        instanceID: String = ""
    ) -> String {
        let staticSVG = GeometryStaticSVGRenderer.renderSVG(
            evaluation: evaluation,
            width: 440,
            height: 320,
            theme: theme
        )
        let bootstrapJSON = encodeBootstrapPayload(
            evaluation: evaluation,
            cardID: cardID,
            instanceID: instanceID,
            isStandalone: true
        )

        return """
        <!DOCTYPE html>
        <html lang="zh-CN" data-theme="\(theme.rawValue)">
        <head>
          <meta charset="UTF-8" />
          <meta name="viewport" content="width=device-width, initial-scale=1.0, maximum-scale=1.0, user-scalable=no" />
          <meta http-equiv="Content-Security-Policy" content="default-src 'none'; script-src 'self' file: 'unsafe-inline'; style-src 'self' file: 'unsafe-inline'; img-src 'self' file: data:; font-src 'self' file: data:;" />
          <title>\(escapeHTML(title))</title>
          <link rel="stylesheet" href="\(escapeAttr(assetPaths.jsxGraphCSSPath))" />
          <style>
            :root {
              --bg: #FFFFFF;
              --surface: #FFFFFF;
              --surface-soft: #F5F6F8;
              --ink: #181A1F;
              --ink-secondary: #4B5563;
              --border: #E2E6EE;
              --accent: #1E78FF;
              --accent-soft: #EEF5FF;
              --aux: #D97706;
              --focus: #D54D16;
            }
            html[data-theme="dark"] {
              --bg: #1B1E25;
              --surface: #222631;
              --surface-soft: #272C37;
              --ink: #F3F4F6;
              --ink-secondary: #A1A7B3;
              --border: #323846;
              --accent: #60A5FA;
              --accent-soft: rgba(96, 165, 250, 0.18);
              --aux: #F59E0B;
              --focus: #FB7185;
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
              -webkit-user-select: none;
              user-select: none;
              touch-action: none;
            }
            \(sharedCSS)
          </style>
        </head>
        <body>
          <main id="inkbridge-geometry-shell" class="ib-geo-shell is-standalone" aria-label="\(escapeAttr(title))">
            <div id="inkbridge-geometry-stage" class="ib-geo-stage"></div>
            <div id="inkbridge-geometry-fallback" class="ib-geo-fallback" aria-label="静态几何回退视图">\(staticSVG)</div>
            <div id="inkbridge-geometry-status" class="ib-geo-status" aria-live="polite"></div>
          </main>
          <script src="\(escapeAttr(assetPaths.jsxGraphJSPath))"></script>
          <script>
            (function () {
              'use strict';
              var bootstrap = \(bootstrapJSON);
              \(runtimeScriptSource())
              InkBridgeGeometryRuntime.mount({
                bootstrap: bootstrap,
                shell: document.getElementById('inkbridge-geometry-shell'),
                stage: document.getElementById('inkbridge-geometry-stage'),
                fallback: document.getElementById('inkbridge-geometry-fallback'),
                statusEl: document.getElementById('inkbridge-geometry-status'),
                isStandalone: true
              });
            })();
          </script>
        </body>
        </html>
        """
    }

    /// 供完整解析卡片内嵌几何区域复用的共享 CSS。
    public static let sharedCSS: String = #"""
    .ib-geo-shell {
      position: relative;
      width: 100%;
      height: 248px;
      min-height: 200px;
      border: 1px solid var(--border);
      border-radius: 10px;
      background: var(--surface, #FFFFFF);
      overflow: hidden;
    }
    .ib-geo-shell.is-standalone {
      height: 100%;
      min-height: 160px;
      border: none;
      border-radius: 0;
    }
    .ib-geo-shell.is-unlocked {
      box-shadow: inset 0 0 0 1.5px rgba(30, 120, 255, 0.45);
    }
    .ib-geo-stage {
      width: 100%;
      height: 100%;
      position: relative;
      z-index: 2;
    }
    .ib-geo-stage.is-hidden {
      display: none;
    }
    .ib-geo-fallback {
      position: absolute;
      inset: 0;
      z-index: 1;
      display: flex;
      align-items: center;
      justify-content: center;
      padding: 6px;
      background: var(--surface, #FFFFFF);
    }
    .ib-geo-fallback.is-hidden {
      display: none;
    }
    .ib-geo-fallback svg {
      width: 100%;
      height: 100%;
      display: block;
    }
    .ib-geo-status {
      position: absolute;
      left: 8px;
      bottom: 8px;
      z-index: 4;
      pointer-events: none;
      font-size: 11px;
      font-weight: 600;
      padding: 2px 8px;
      border-radius: 999px;
      background: rgba(255, 255, 255, 0.88);
      color: var(--ink-secondary);
      border: 1px solid var(--border);
    }
    html[data-theme="dark"] .ib-geo-status {
      background: rgba(27, 30, 37, 0.88);
    }
    .ib-geo-status:empty {
      display: none;
    }
    .ib-geo-label-layer {
      position: absolute;
      inset: 0;
      z-index: 3;
      pointer-events: none;
    }
    """#

    /// 生成供内嵌解析卡或独立几何卡复用的初始渲染引导 JSON（含已求值几何结果与状态）。
    public static func encodeBootstrapPayload(
        evaluation: GeometryEvaluationResult,
        cardID: String = "",
        instanceID: String = "",
        isStandalone: Bool = false
    ) -> String {
        let model = BootstrapPayload(
            schemaVersion: GeometryBridgeMessage.currentSchemaVersion,
            cardID: cardID,
            instanceID: instanceID,
            sceneID: evaluation.spec.sceneID,
            revision: evaluation.state.revision,
            isStandalone: isStandalone,
            viewport: evaluation.viewport,
            spec: evaluation.spec,
            state: evaluation.state,
            snapshot: buildRenderSnapshot(from: evaluation)
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(model),
              var json = String(data: data, encoding: .utf8) else {
            return "{}"
        }
        json = json.replacingOccurrences(of: "</", with: "<\\/")
        return json
    }

    /// 受控本地 JSXGraph 1.14.4 运行时脚本（支持双向桥接协议、纯几何独立 resize、`frameReady` 回执与 `freeBoard()` 清理）。
    public static func runtimeScriptSource() -> String {
        #"""
        var InkBridgeGeometryRuntime = (function () {
          'use strict';

          var SCHEMA_VERSION = 1;

          function postGeometryMessage(msg) {
            if (!msg || typeof msg !== 'object') return;
            try {
              if (window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.inkBridgeGeometry) {
                window.webkit.messageHandlers.inkBridgeGeometry.postMessage(msg);
              } else if (window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.inkBridgeAICard) {
                window.webkit.messageHandlers.inkBridgeAICard.postMessage(Object.assign({ source: 'InkBridgeGeometry' }, msg));
              }
            } catch (_) {}
            try {
              if (window.parent && window.parent !== window) {
                window.parent.postMessage(Object.assign({ source: 'InkBridgeGeometry' }, msg), '*');
              }
            } catch (_) {}
          }

          function isFinitePoint(pt) {
            return Array.isArray(pt) && pt.length >= 2 && isFinite(pt[0]) && isFinite(pt[1]);
          }

          function formatAngleText(deg) {
            if (!isFinite(deg)) return '';
            var r = Math.round(deg);
            return Math.abs(deg - r) < 0.05 ? (String(r) + '\u00b0') : (Number(deg.toFixed(1)).toString() + '\u00b0');
          }

          function mount(config) {
            var bootstrap = config.bootstrap || {};
            var shell = config.shell || null;
            var stage = config.stage || null;
            var fallback = config.fallback || null;
            var statusEl = config.statusEl || null;
            var isStandalone = !!config.isStandalone;

            var cardID = bootstrap.cardID || '';
            var instanceID = bootstrap.instanceID || '';
            var sceneID = bootstrap.sceneID || (bootstrap.spec && bootstrap.spec.sceneID) || '';
            var revision = typeof bootstrap.revision === 'number' ? bootstrap.revision : 0;
            var seqOut = 0;
            var isLocked = true;
            var isResizing = false;
            var activeGestureID = null;
            var activeDragPointID = null;
            var pendingPreviewRaf = 0;
            var pendingPreviewPayload = null;
            var applyingProgrammaticState = false;
            var resizeObserver = null;
            var board = null;
            var boardElements = [];
            var labelOverlaySVG = null;
            var focusedIDs = {};
            var currentSpec = bootstrap.spec || null;
            var currentState = bootstrap.state || { drivers: {}, freePoints: {}, branches: {}, revision: revision };
            var currentSnapshot = bootstrap.snapshot || null;
            var currentViewport = bootstrap.viewport || (currentSnapshot && currentSnapshot.viewport) || { minX: -6, maxX: 6, minY: -5, maxY: 5 };
            var lastW = 0;
            var lastH = 0;

            function nextSeq() {
              seqOut += 1;
              return seqOut;
            }

            function makeEnvelope(type, payload, gestureID) {
              var env = {
                schemaVersion: SCHEMA_VERSION,
                cardID: cardID,
                instanceID: instanceID,
                sceneID: sceneID,
                baseRevision: revision,
                type: type,
                seq: nextSeq(),
                payload: payload || {}
              };
              if (gestureID) env.gestureID = gestureID;
              return env;
            }

            function getColors() {
              var dark = document.documentElement.getAttribute('data-theme') === 'dark';
              return {
                bg: dark ? '#1B1E25' : '#FFFFFF',
                ink: dark ? '#E5E7EB' : '#1F2937',
                accent: dark ? '#60A5FA' : '#1E78FF',
                aux: dark ? '#F59E0B' : '#D97706',
                focus: '#D54D16',
                subtle: dark ? '#4B5563' : '#94A3B8',
                polyFill: dark ? 'rgba(96,165,250,0.12)' : 'rgba(30,120,255,0.07)'
              };
            }

            function showFallback(reason) {
              if (stage) stage.classList.add('is-hidden');
              if (fallback) fallback.classList.remove('is-hidden');
              if (statusEl && reason) statusEl.textContent = reason;
            }

            function showInteractiveBoard() {
              if (stage) stage.classList.remove('is-hidden');
              if (fallback) fallback.classList.add('is-hidden');
            }

            function freeExistingBoard() {
              if (board && window.JXG && window.JXG.JSXGraph && typeof window.JXG.JSXGraph.freeBoard === 'function') {
                try {
                  window.JXG.JSXGraph.freeBoard(board);
                } catch (_) {}
              }
              board = null;
              boardElements = [];
              if (labelOverlaySVG && labelOverlaySVG.parentNode) {
                labelOverlaySVG.parentNode.removeChild(labelOverlaySVG);
              }
              labelOverlaySVG = null;
            }

            function ensureLabelOverlay() {
              if (!shell) return null;
              if (labelOverlaySVG && labelOverlaySVG.parentNode === shell) return labelOverlaySVG;
              var ns = 'http://www.w3.org/2000/svg';
              var svg = document.createElementNS(ns, 'svg');
              svg.setAttribute('class', 'ib-geo-label-layer');
              shell.appendChild(svg);
              labelOverlaySVG = svg;
              return svg;
            }

            function mathToScreen(pt) {
              if (!board || !isFinitePoint(pt)) return null;
              try {
                var c = new window.JXG.Coords(window.JXG.COORDS_BY_USER, [pt[0], pt[1]], board);
                if (c && c.scrCoords && isFinite(c.scrCoords[1]) && isFinite(c.scrCoords[2])) {
                  return [c.scrCoords[1], c.scrCoords[2]];
                }
              } catch (_) {}
              return null;
            }

            function computeDraggableHandleLayout() {
              var handles = (currentSnapshot && Array.isArray(currentSnapshot.draggableHandles))
                ? currentSnapshot.draggableHandles
                : [];
              var out = [];
              for (var i = 0; i < handles.length; i++) {
                var h = handles[i];
                var scr = mathToScreen(h.mathXY);
                out.push({
                  id: h.id,
                  kind: h.kind,
                  mathXY: h.mathXY,
                  viewportXY: scr || null,
                  hitRadius: h.hitRadius || 24,
                  driver: h.driver || null
                });
              }
              return out;
            }

            function renderUnifiedLabels() {
              var overlay = ensureLabelOverlay();
              if (!overlay || !board || !currentSnapshot) return;
              var rect = stage ? stage.getBoundingClientRect() : { width: lastW || 360, height: lastH || 240 };
              var w = Math.max(Math.round(rect.width), 120);
              var h = Math.max(Math.round(rect.height), 120);
              overlay.setAttribute('viewBox', '0 0 ' + w + ' ' + h);
              overlay.setAttribute('width', String(w));
              overlay.setAttribute('height', String(h));

              var ns = 'http://www.w3.org/2000/svg';
              var frag = document.createDocumentFragment();
              var colors = getColors();
              var centerScr = mathToScreen([
                (currentViewport.minX + currentViewport.maxX) * 0.5,
                (currentViewport.minY + currentViewport.maxY) * 0.5
              ]) || [w * 0.5, h * 0.5];

              var labels = Array.isArray(currentSnapshot.labels) ? currentSnapshot.labels : [];
              for (var i = 0; i < labels.length; i++) {
                var item = labels[i];
                if (!item || !item.text || !isFinitePoint(item.mathXY)) continue;
                var scr = mathToScreen(item.mathXY);
                if (!scr) continue;
                var lx = scr[0];
                var ly = scr[1];
                if (item.kind === 'point') {
                  var dx = scr[0] - centerScr[0];
                  var dy = scr[1] - centerScr[1];
                  var len = Math.hypot(dx, dy);
                  lx += len > 1e-3 ? (dx / len) * 14 : 10;
                  ly += len > 1e-3 ? (dy / len) * 14 : -12;
                }
                lx = Math.min(Math.max(lx, 12), w - 12);
                ly = Math.min(Math.max(ly, 14), h - 10);

                var textEl = document.createElementNS(ns, 'text');
                textEl.setAttribute('x', lx.toFixed(1));
                textEl.setAttribute('y', ly.toFixed(1));
                textEl.setAttribute('font-size', item.kind === 'point' ? '12.5' : '11');
                textEl.setAttribute('font-weight', '600');
                textEl.setAttribute('text-anchor', 'middle');
                textEl.setAttribute('dominant-baseline', 'middle');
                var isFocused = !!focusedIDs[item.id];
                textEl.setAttribute('fill', isFocused ? colors.focus : (item.color || colors.ink));
                textEl.textContent = item.text;
                frag.appendChild(textEl);
              }
              overlay.replaceChildren(frag);
            }

            function renderSnapshotToBoard(snap) {
              if (!board || !snap) return;
              var colors = getColors();
              applyingProgrammaticState = true;
              try {
                board.suspendUpdate();
                for (var idx = boardElements.length - 1; idx >= 0; idx--) {
                  try { board.removeObject(boardElements[idx]); } catch (_) {}
                }
                boardElements = [];

                var vp = snap.viewport || currentViewport;
                currentViewport = vp;
                board.setBoundingBox([vp.minX, vp.maxY, vp.maxX, vp.minY], true);

                var polygons = Array.isArray(snap.polygons) ? snap.polygons : [];
                for (var pi = 0; pi < polygons.length; pi++) {
                  var poly = polygons[pi];
                  if (!Array.isArray(poly.vertices) || poly.vertices.length < 3) continue;
                  var polyPts = [];
                  for (var vi = 0; vi < poly.vertices.length; vi++) {
                    var pv = board.create('point', poly.vertices[vi], {
                      visible: false, fixed: true, withLabel: false, highlight: false
                    });
                    polyPts.push(pv);
                    boardElements.push(pv);
                  }
                  var pObj = board.create('polygon', polyPts, {
                    withLabel: false,
                    highlight: false,
                    fillColor: poly.fillColor || colors.polyFill,
                    fillOpacity: 1,
                    borders: {
                      strokeColor: focusedIDs[poly.id] ? colors.focus : (poly.color || colors.accent),
                      strokeWidth: focusedIDs[poly.id] ? 2.4 : 1.5,
                      withLabel: false,
                      highlight: false
                    }
                  });
                  boardElements.push(pObj);
                }

                var circles = Array.isArray(snap.circles) ? snap.circles : [];
                for (var ci = 0; ci < circles.length; ci++) {
                  var circ = circles[ci];
                  if (!isFinitePoint(circ.center) || !isFinite(circ.radius) || circ.radius <= 0) continue;
                  var cCenter = board.create('point', circ.center, {
                    visible: false, fixed: true, withLabel: false, highlight: false
                  });
                  boardElements.push(cCenter);
                  var cObj = board.create('circle', [cCenter, circ.radius], {
                    withLabel: false,
                    fixed: true,
                    highlight: false,
                    center: { visible: false, withLabel: false },
                    strokeColor: focusedIDs[circ.id] ? colors.focus : (circ.color || colors.ink),
                    strokeWidth: focusedIDs[circ.id] ? 2.4 : 1.8
                  });
                  boardElements.push(cObj);
                }

                var arcs = Array.isArray(snap.arcs) ? snap.arcs : [];
                for (var ai = 0; ai < arcs.length; ai++) {
                  var arc = arcs[ai];
                  if (!isFinitePoint(arc.center) || !isFinitePoint(arc.start) || !isFinitePoint(arc.end)) continue;
                  var acPt = board.create('point', arc.center, { visible: false, fixed: true, withLabel: false, highlight: false });
                  var asPt = board.create('point', arc.start, { visible: false, fixed: true, withLabel: false, highlight: false });
                  var aePt = board.create('point', arc.end, { visible: false, fixed: true, withLabel: false, highlight: false });
                  boardElements.push(acPt, asPt, aePt);
                  var aObj = board.create('arc', [acPt, asPt, aePt], {
                    withLabel: false,
                    fixed: true,
                    highlight: false,
                    strokeColor: focusedIDs[arc.id] ? colors.focus : (arc.color || colors.accent),
                    strokeWidth: focusedIDs[arc.id] ? 2.6 : 2.0
                  });
                  boardElements.push(aObj);
                }

                var segments = Array.isArray(snap.lines) ? snap.lines : [];
                for (var li = 0; li < segments.length; li++) {
                  var seg = segments[li];
                  if (!isFinitePoint(seg.start) || !isFinitePoint(seg.end)) continue;
                  var isFocusedLine = !!focusedIDs[seg.id];
                  var lsPt = board.create('point', seg.start, { visible: false, fixed: true, withLabel: false, highlight: false });
                  var lePt = board.create('point', seg.end, { visible: false, fixed: true, withLabel: false, highlight: false });
                  boardElements.push(lsPt, lePt);
                  var lObj = board.create('segment', [lsPt, lePt], {
                    withLabel: false,
                    fixed: true,
                    highlight: false,
                    point1: { visible: false, withLabel: false },
                    point2: { visible: false, withLabel: false },
                    strokeColor: isFocusedLine ? colors.focus : (seg.color || (seg.isAuxiliary ? colors.aux : colors.ink)),
                    strokeWidth: isFocusedLine ? 2.8 : (seg.strokeWidth || 1.9),
                    dash: seg.dashed ? 2 : 0
                  });
                  boardElements.push(lObj);
                }

                var angles = Array.isArray(snap.angles) ? snap.angles : [];
                for (var gi = 0; gi < angles.length; gi++) {
                  var ang = angles[gi];
                  if (!Array.isArray(ang.curvePoints) || ang.curvePoints.length < 2) continue;
                  var xs = [];
                  var ys = [];
                  for (var k = 0; k < ang.curvePoints.length; k++) {
                    xs.push(ang.curvePoints[k][0]);
                    ys.push(ang.curvePoints[k][1]);
                  }
                  var angObj = board.create('curve', [xs, ys], {
                    withLabel: false,
                    fixed: true,
                    highlight: false,
                    strokeColor: focusedIDs[ang.id] ? colors.focus : (ang.color || colors.accent),
                    strokeWidth: focusedIDs[ang.id] ? 2.4 : 1.7
                  });
                  boardElements.push(angObj);
                }

                var pts = Array.isArray(snap.points) ? snap.points : [];
                for (var pti = 0; pti < pts.length; pti++) {
                  var pt = pts[pti];
                  if (!isFinitePoint(pt.xy)) continue;
                  var isFocusedPt = !!focusedIDs[pt.id];
                  var ptObj = board.create('point', pt.xy, {
                    name: '',
                    withLabel: false,
                    fixed: true,
                    highlight: false,
                    size: pt.draggable ? 4 : 3,
                    strokeColor: colors.bg,
                    strokeWidth: 1.4,
                    fillColor: isFocusedPt ? colors.focus : (pt.draggable ? colors.accent : colors.ink)
                  });
                  boardElements.push(ptObj);
                }

                board.unsuspendUpdate();
                renderUnifiedLabels();
                if (statusEl) {
                  statusEl.textContent = snap.statusBadge || '';
                }
              } catch (err) {
                showFallback('动态画板渲染回退');
              } finally {
                applyingProgrammaticState = false;
              }
            }

            function emitLayoutChanged() {
              var rect = stage ? stage.getBoundingClientRect() : { width: lastW, height: lastH };
              var visibleIDs = (currentSnapshot && Array.isArray(currentSnapshot.visibleObjectIDs))
                ? currentSnapshot.visibleObjectIDs
                : [];
              postGeometryMessage(makeEnvelope('layoutChanged', {
                viewport: currentViewport,
                width: Math.round(rect.width || lastW || 0),
                height: Math.round(rect.height || lastH || 0),
                draggableHandles: computeDraggableHandleLayout(),
                visibleObjectIDs: visibleIDs
              }));
            }

            function emitFrameReady(sourceTag) {
              window.requestAnimationFrame(function () {
                window.requestAnimationFrame(function () {
                  postGeometryMessage(makeEnvelope('frameReady', {
                    revision: revision,
                    viewport: currentViewport,
                    width: lastW,
                    height: lastH,
                    sourceTag: sourceTag || 'render'
                  }));
                });
              });
            }

            function initBoardIfNeeded() {
              if (!stage) return false;
              if (typeof window.JXG === 'undefined' || !window.JXG.JSXGraph || typeof window.JXG.JSXGraph.initBoard !== 'function') {
                showFallback('离线几何引擎未就绪，已显示静态图');
                emitFrameReady('staticFallback');
                return false;
              }
              var rect = stage.getBoundingClientRect();
              var measuredW = Math.round(rect.width || stage.clientWidth || 0);
              var measuredH = Math.round(rect.height || stage.clientHeight || 0);
              if (measuredW < 32 || measuredH < 32) {
                return false;
              }
              var w = Math.max(measuredW, 120);
              var h = Math.max(measuredH, 120);
              lastW = w;
              lastH = h;
              showInteractiveBoard();
              if (!stage.id) stage.id = 'inkbridge-geometry-stage';
              try {
                freeExistingBoard();
                board = window.JXG.JSXGraph.initBoard(stage.id, {
                  boundingbox: [currentViewport.minX, currentViewport.maxY, currentViewport.maxX, currentViewport.minY],
                  renderer: 'svg',
                  keepaspectratio: true,
                  axis: false,
                  grid: false,
                  showNavigation: false,
                  showCopyright: false,
                  pan: { enabled: false },
                  zoom: { enabled: false },
                  keyboard: { enabled: false },
                  registerEvents: false
                });
                if (currentSnapshot) {
                  renderSnapshotToBoard(currentSnapshot);
                }
                return true;
              } catch (_) {
                showFallback('几何画板初始化失败，已显示静态图');
                emitFrameReady('staticFallback');
                return false;
              }
            }

            function commitResize(targetW, targetH) {
              if (!stage) return;
              var rect = stage.getBoundingClientRect();
              var w = Math.max(Math.round((typeof targetW === 'number' && targetW > 0) ? targetW : (rect.width || stage.clientWidth || 360)), 160);
              var h = Math.max(Math.round((typeof targetH === 'number' && targetH > 0) ? targetH : (rect.height || stage.clientHeight || (isStandalone ? 260 : 248))), 140);
              lastW = w;
              lastH = h;
              if (!board) {
                initBoardIfNeeded();
              } else {
                try {
                  board.resizeContainer(w, h, false, true);
                  board.setBoundingBox([currentViewport.minX, currentViewport.maxY, currentViewport.maxX, currentViewport.minY], true);
                  renderUnifiedLabels();
                } catch (_) {}
              }
              emitLayoutChanged();
              window.requestAnimationFrame(function () {
                window.requestAnimationFrame(function () {
                  postGeometryMessage(makeEnvelope('frameReady', {
                    revision: revision,
                    viewport: currentViewport,
                    width: w,
                    height: h,
                    sourceTag: 'resize'
                  }));
                  try {
                    if (window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.inkBridgeAICard) {
                      window.webkit.messageHandlers.inkBridgeAICard.postMessage({
                        source: 'InkBridgeAICard',
                        action: 'resizeSettled',
                        width: w,
                        height: h,
                        revision: revision
                      });
                    }
                  } catch (_) {}
                });
              });
            }

            function schedulePreviewEmit(payload, gestureID) {
              pendingPreviewPayload = { payload: payload, gestureID: gestureID };
              if (pendingPreviewRaf) return;
              pendingPreviewRaf = window.requestAnimationFrame(function () {
                pendingPreviewRaf = 0;
                var item = pendingPreviewPayload;
                pendingPreviewPayload = null;
                if (!item) return;
                postGeometryMessage(makeEnvelope('preview', item.payload, item.gestureID));
              });
            }

            function receiveMessage(msg) {
              if (!msg || typeof msg !== 'object') return false;
              if (msg.schemaVersion !== SCHEMA_VERSION) return false;
              if (cardID && msg.cardID && msg.cardID !== cardID) return false;
              if (instanceID && msg.instanceID && msg.instanceID !== instanceID) return false;
              if (sceneID && msg.sceneID && msg.sceneID !== sceneID) return false;

              var payload = msg.payload || {};
              switch (msg.type) {
                case 'mount':
                case 'restore':
                case 'accept':
                case 'rollback':
                  if (msg.cardID) cardID = msg.cardID;
                  if (msg.instanceID) instanceID = msg.instanceID;
                  if (msg.sceneID) sceneID = msg.sceneID;
                  if (typeof payload.revision === 'number') revision = payload.revision;
                  else if (typeof msg.baseRevision === 'number') revision = msg.baseRevision;
                  if (payload.spec) currentSpec = payload.spec;
                  if (payload.state) currentState = payload.state;
                  if (payload.snapshot) currentSnapshot = payload.snapshot;
                  if (payload.viewport) currentViewport = payload.viewport;
                  if (!board) {
                    initBoardIfNeeded();
                  } else if (currentSnapshot) {
                    renderSnapshotToBoard(currentSnapshot);
                  }
                  emitLayoutChanged();
                  emitFrameReady(msg.type);
                  return true;

                case 'beginDrag':
                  activeGestureID = msg.gestureID || ('g_' + nextSeq());
                  activeDragPointID = payload.pointID || null;
                  return true;

                case 'moveDriver':
                  if (applyingProgrammaticState) return true;
                  if (payload.snapshot) {
                    currentSnapshot = payload.snapshot;
                    renderSnapshotToBoard(currentSnapshot);
                  }
                  schedulePreviewEmit({
                    pointID: payload.pointID || activeDragPointID,
                    driverName: payload.driverName || null,
                    driverValue: typeof payload.driverValue === 'number' ? payload.driverValue : null,
                    xy: isFinitePoint(payload.xy) ? payload.xy : null
                  }, msg.gestureID || activeGestureID);
                  return true;

                case 'endDrag':
                  var gid = msg.gestureID || activeGestureID;
                  activeGestureID = null;
                  activeDragPointID = null;
                  postGeometryMessage(makeEnvelope('geometryStateChanged', {
                    pointID: payload.pointID || null,
                    driverName: payload.driverName || null,
                    driverValue: typeof payload.driverValue === 'number' ? payload.driverValue : null,
                    xy: isFinitePoint(payload.xy) ? payload.xy : null,
                    state: payload.state || currentState
                  }, gid));
                  return true;

                case 'focus':
                  focusedIDs = {};
                  if (Array.isArray(payload.focusedIDs)) {
                    for (var f = 0; f < payload.focusedIDs.length; f++) {
                      focusedIDs[payload.focusedIDs[f]] = true;
                    }
                  }
                  if (currentSnapshot) renderSnapshotToBoard(currentSnapshot);
                  emitFrameReady('focus');
                  return true;

                case 'reveal':
                  if (payload.snapshot) currentSnapshot = payload.snapshot;
                  if (payload.state) currentState = payload.state;
                  if (currentSnapshot) renderSnapshotToBoard(currentSnapshot);
                  emitLayoutChanged();
                  emitFrameReady('reveal');
                  return true;

                case 'resize':
                  isResizing = false;
                  commitResize(payload.width, payload.height);
                  return true;

                case 'requestSnapshot':
                  emitFrameReady('snapshot');
                  return true;

                case 'setLocked':
                  isLocked = !!payload.isLocked;
                  if (shell) shell.classList.toggle('is-unlocked', !isLocked);
                  return true;

                case 'resetView':
                  if (payload.viewport) currentViewport = payload.viewport;
                  if (board) {
                    board.setBoundingBox([currentViewport.minX, currentViewport.maxY, currentViewport.maxX, currentViewport.minY], true);
                    renderUnifiedLabels();
                  }
                  emitLayoutChanged();
                  emitFrameReady('resetView');
                  return true;

                default:
                  return false;
              }
            }

            function destroy() {
              if (pendingPreviewRaf) {
                window.cancelAnimationFrame(pendingPreviewRaf);
                pendingPreviewRaf = 0;
              }
              if (resizeObserver) {
                try { resizeObserver.disconnect(); } catch (_) {}
                resizeObserver = null;
              }
              freeExistingBoard();
              window.__inkBridgeGeometryReceive = null;
              window.__inkBridgeGeometryCommitResize = null;
              window.__inkBridgeGeometryDestroy = null;
            }

            // 注册受控全局桥接入口（供 WKWebView callAsyncJavaScript 参数化调用）
            window.__inkBridgeGeometryReceive = receiveMessage;
            window.__inkBridgeGeometrySetResizing = function (flag) { isResizing = !!flag; };
            window.__inkBridgeGeometryCommitResize = function (w, h) {
              isResizing = false;
              commitResize(w, h);
            };
            window.__inkBridgeGeometryDestroy = destroy;
            window.__inkBridgeGeometryInspect = function () {
              return {
                cardID: cardID,
                instanceID: instanceID,
                sceneID: sceneID,
                revision: revision,
                hasBoard: !!board,
                isLocked: isLocked,
                viewport: currentViewport,
                draggableHandles: computeDraggableHandleLayout()
              };
            };

            // 兼容旧 resize 桥（纯几何卡无函数曲线时依然响应）
            if (typeof window.__inkBridgePlotCommitResize !== 'function') {
              window.__inkBridgePlotSetResizing = window.__inkBridgeGeometrySetResizing;
              window.__inkBridgePlotCommitResize = window.__inkBridgeGeometryCommitResize;
            }

            // 初始化画板并监听容器尺寸变化
            var ok = initBoardIfNeeded();
            if (typeof window.ResizeObserver === 'function' && stage) {
              resizeObserver = new window.ResizeObserver(function () {
                if (isResizing) return;
                window.requestAnimationFrame(function () {
                  if (!isResizing) commitResize(stage.clientWidth, stage.clientHeight);
                });
              });
              resizeObserver.observe(stage);
            }
            window.addEventListener('pagehide', destroy, { once: true });

            postGeometryMessage(makeEnvelope('ready', {
              viewport: currentViewport,
              width: lastW,
              height: lastH,
              draggableHandles: computeDraggableHandleLayout(),
              visibleObjectIDs: (currentSnapshot && currentSnapshot.visibleObjectIDs) || [],
              sourceTag: ok ? 'jsxgraph' : 'staticFallback'
            }));
            emitLayoutChanged();
            emitFrameReady('mount');

            return {
              receive: receiveMessage,
              commitResize: commitResize,
              destroy: destroy
            };
          }

          return {
            mount: mount,
            formatAngleText: formatAngleText,
            postGeometryMessage: postGeometryMessage
          };
        })();
        """#
    }

    // MARK: - 序列化给前端渲染器的纯数据快照模型（零函数/零脚本）

    public struct RenderSnapshot: Codable, Hashable, Sendable {
        public struct PointItem: Codable, Hashable, Sendable {
            public var id: String
            public var xy: [Double]
            public var draggable: Bool
        }
        public struct LineItem: Codable, Hashable, Sendable {
            public var id: String
            public var start: [Double]
            public var end: [Double]
            public var dashed: Bool
            public var isAuxiliary: Bool
            public var color: String?
            public var strokeWidth: Double?
        }
        public struct CircleItem: Codable, Hashable, Sendable {
            public var id: String
            public var center: [Double]
            public var radius: Double
            public var color: String?
        }
        public struct ArcItem: Codable, Hashable, Sendable {
            public var id: String
            public var center: [Double]
            public var start: [Double]
            public var end: [Double]
            public var color: String?
        }
        public struct PolygonItem: Codable, Hashable, Sendable {
            public var id: String
            public var vertices: [[Double]]
            public var color: String?
            public var fillColor: String?
        }
        public struct AngleItem: Codable, Hashable, Sendable {
            public var id: String
            public var curvePoints: [[Double]]
            public var degrees: Double
            public var isRightAngle: Bool
            public var color: String?
        }
        public struct LabelItem: Codable, Hashable, Sendable {
            public var id: String
            public var kind: String
            public var text: String
            public var mathXY: [Double]
            public var color: String?
        }

        public var viewport: GeometryViewport
        public var points: [PointItem]
        public var lines: [LineItem]
        public var circles: [CircleItem]
        public var arcs: [ArcItem]
        public var polygons: [PolygonItem]
        public var angles: [AngleItem]
        public var labels: [LabelItem]
        public var draggableHandles: [GeometryDraggableHandle]
        public var visibleObjectIDs: [String]
        public var statusBadge: String
    }

    /// 将 Swift 权威求值结果编译为供受控本地 JSXGraph 直接渲染的纯数据快照。
    public static func buildRenderSnapshot(from evaluation: GeometryEvaluationResult) -> RenderSnapshot {
        let draggableIDs = Set(evaluation.draggableHandles.map(\.id))
        let vp = evaluation.viewport
        let arcRadiusMath = max(min(vp.width, vp.height) * 0.085, 0.25)

        var points: [RenderSnapshot.PointItem] = []
        var lines: [RenderSnapshot.LineItem] = []
        var circles: [RenderSnapshot.CircleItem] = []
        var arcs: [RenderSnapshot.ArcItem] = []
        var polygons: [RenderSnapshot.PolygonItem] = []
        var angles: [RenderSnapshot.AngleItem] = []
        var labels: [RenderSnapshot.LabelItem] = []
        var visibleIDs: [String] = []

        for obj in evaluation.orderedObjects where obj.isVisible {
            visibleIDs.append(obj.id)
            switch obj.value {
            case .point(let pt, let footInfo):
                points.append(.init(id: obj.id, xy: [pt.x, pt.y], draggable: draggableIDs.contains(obj.id)))
                if obj.style?.showLabel != false && !obj.label.isEmpty {
                    labels.append(.init(id: obj.id, kind: "point", text: obj.label, mathXY: [pt.x, pt.y], color: obj.style?.color))
                }
                if let footInfo, footInfo.isOnExtension, footInfo.showExtensionDashed, let anchor = footInfo.extensionAnchor {
                    lines.append(.init(
                        id: "\(obj.id)_ext",
                        start: [anchor.x, anchor.y],
                        end: [footInfo.foot.x, footInfo.foot.y],
                        dashed: true,
                        isAuxiliary: true,
                        color: "#94A3B8",
                        strokeWidth: 1.5
                    ))
                }

            case .line(let line):
                if let s = line.clippedStart, let e = line.clippedEnd {
                    lines.append(.init(
                        id: obj.id,
                        start: [s.x, s.y],
                        end: [e.x, e.y],
                        dashed: obj.style?.dashed ?? (obj.revealAt != nil),
                        isAuxiliary: obj.revealAt != nil,
                        color: obj.style?.color,
                        strokeWidth: obj.style?.strokeWidth
                    ))
                }

            case .circle(let circ):
                circles.append(.init(id: obj.id, center: [circ.center.x, circ.center.y], radius: circ.radius, color: obj.style?.color))

            case .arc(let arc):
                let s = arc.isCounterClockwise ? arc.startPoint : arc.endPoint
                let e = arc.isCounterClockwise ? arc.endPoint : arc.startPoint
                arcs.append(.init(id: obj.id, center: [arc.center.x, arc.center.y], start: [s.x, s.y], end: [e.x, e.y], color: obj.style?.color))

            case .polygon(let verts):
                polygons.append(.init(
                    id: obj.id,
                    vertices: verts.map { [$0.x, $0.y] },
                    color: obj.style?.color,
                    fillColor: obj.style?.fillColor
                ))

            case .angle(let ang):
                var curvePts: [[Double]] = []
                if ang.showRightAngleBox {
                    let s1 = GeometryPoint2D(x: cos(ang.startAngle), y: sin(ang.startAngle))
                    let endA = ang.startAngle + ang.sweepAngle
                    let s2 = GeometryPoint2D(x: cos(endA), y: sin(endA))
                    let b = arcRadiusMath * 0.72
                    let p1 = ang.vertex + s1 * b
                    let p2 = ang.vertex + (s1 + s2) * b
                    let p3 = ang.vertex + s2 * b
                    curvePts = [[p1.x, p1.y], [p2.x, p2.y], [p3.x, p3.y]]
                } else {
                    let steps = 20
                    for i in 0...steps {
                        let a = ang.startAngle + ang.sweepAngle * (Double(i) / Double(steps))
                        curvePts.append([ang.vertex.x + arcRadiusMath * cos(a), ang.vertex.y + arcRadiusMath * sin(a)])
                    }
                }
                angles.append(.init(
                    id: obj.id,
                    curvePoints: curvePts,
                    degrees: ang.degrees,
                    isRightAngle: ang.isRightAngle,
                    color: obj.style?.color
                ))
                let midA = ang.startAngle + ang.sweepAngle * 0.5
                let labelDist = arcRadiusMath * 1.55
                let lx = ang.vertex.x + labelDist * cos(midA)
                let ly = ang.vertex.y + labelDist * sin(midA)
                let degText = abs(ang.degrees - ang.degrees.rounded()) < 0.05
                    ? "\(Int(ang.degrees.rounded()))°"
                    : String(format: "%.1f°", ang.degrees)
                labels.append(.init(id: obj.id, kind: "angle", text: degText, mathXY: [lx, ly], color: obj.style?.color))

            case .length(let len):
                let valStr = abs(len.value - len.value.rounded()) < 0.005
                    ? "\(Int(len.value.rounded()))"
                    : String(format: "%.2f", len.value)
                let text = obj.label.isEmpty ? valStr : "\(obj.label) = \(valStr)"
                labels.append(.init(id: obj.id, kind: "length", text: text, mathXY: [len.midpoint.x, len.midpoint.y], color: obj.style?.color))

            case .equalMark(let mark) where mark.isActive:
                let tickHalf = arcRadiusMath * 0.24
                let spacing = arcRadiusMath * 0.16
                let perp = GeometryPoint2D(x: -mark.direction.y, y: mark.direction.x)
                let startShift = -Double(mark.markCount - 1) * 0.5 * spacing
                for i in 0..<mark.markCount {
                    let c = mark.midpoint + mark.direction * (startShift + Double(i) * spacing)
                    let p1 = c - perp * tickHalf
                    let p2 = c + perp * tickHalf
                    lines.append(.init(
                        id: "\(obj.id)_tick_\(i)",
                        start: [p1.x, p1.y],
                        end: [p2.x, p2.y],
                        dashed: false,
                        isAuxiliary: false,
                        color: obj.style?.color ?? "#1E78FF",
                        strokeWidth: 1.6
                    ))
                }

            case .equalMark:
                break
            }
        }

        let badge: String
        if !evaluation.invalidatedGivenIDs.isEmpty {
            badge = "探索观察模式（已打破原题条件）"
        } else if evaluation.spec.source?.isSchematicFromText == true {
            badge = evaluation.spec.source?.note ?? "按题设构造的示意图"
        } else {
            badge = ""
        }

        return RenderSnapshot(
            viewport: vp,
            points: points,
            lines: lines,
            circles: circles,
            arcs: arcs,
            polygons: polygons,
            angles: angles,
            labels: labels,
            draggableHandles: evaluation.draggableHandles,
            visibleObjectIDs: visibleIDs,
            statusBadge: badge
        )
    }

    private struct BootstrapPayload: Codable {
        var schemaVersion: Int
        var cardID: String
        var instanceID: String
        var sceneID: String
        var revision: Int
        var isStandalone: Bool
        var viewport: GeometryViewport
        var spec: GeometrySpec
        var state: GeometryState
        var snapshot: RenderSnapshot
    }

    private static func escapeHTML(_ text: String) -> String {
        text
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }

    private static func escapeAttr(_ text: String) -> String {
        escapeHTML(text)
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&#39;")
    }
}
