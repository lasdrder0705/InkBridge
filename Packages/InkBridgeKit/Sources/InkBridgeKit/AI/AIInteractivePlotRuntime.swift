import Foundation

// MARK: - 60fps 零白屏离线交互式绘图与参数化 SVG 运行时（浮卡 + 独立图卡共用）

internal enum AIInteractivePlotRuntime: Sendable {

    /// 交互式绘图、彩色图例、极简微工具条与叠层调参抽屉共享 CSS（极简纸墨风，无 AI 味装饰）。
    static let sharedCSS: String = #"""
    .ib-plot-shell {
      position: relative;
      width: 100%;
    }
    .ib-plot-shell.is-standalone {
      height: 100%;
      display: flex;
      flex-direction: column;
    }
    .ib-plot-shell.is-unlocked .plot-stage {
      box-shadow: inset 0 0 0 1.5px rgba(14, 165, 233, 0.58);
    }
    .ib-plot-top-bar {
      display: flex;
      align-items: center;
      justify-content: space-between;
      gap: 6px;
      margin-bottom: 5px;
      flex-wrap: wrap;
    }
    .ib-curve-legend {
      display: flex;
      flex-wrap: wrap;
      align-items: center;
      gap: 5px;
      min-width: 0;
      flex: 1 1 auto;
    }
    .ib-curve-legend:empty { display: none; }
    .ib-legend-chip {
      appearance: none;
      display: inline-flex;
      align-items: center;
      gap: 5px;
      padding: 2px 8px;
      border-radius: 999px;
      border: 1px solid var(--border);
      background: var(--surface, #FFFFFF);
      color: var(--ink);
      font-size: 11.5px;
      line-height: 1.45;
      cursor: pointer;
      white-space: nowrap;
      transition: border-color 0.14s ease, background-color 0.14s ease;
    }
    .ib-legend-chip.is-active {
      border-color: var(--accent, #1E78FF);
      background: var(--accent-soft, #EEF5FF);
      color: var(--ink, #181A1F);
      font-weight: 600;
    }
    html[data-theme="dark"] .ib-legend-chip.is-active {
      border-color: #60A5FA;
      background: rgba(76, 148, 255, 0.24);
      color: #F8FAFC;
    }
    .ib-legend-dot {
      width: 8px;
      height: 8px;
      border-radius: 999px;
      flex: 0 0 auto;
    }
    .ib-legend-label {
      display: inline-flex;
      align-items: center;
    }
    .ib-plot-toolbar {
      display: inline-flex;
      align-items: center;
      gap: 4px;
      flex: 0 0 auto;
    }
    .ib-mini-btn {
      appearance: none;
      display: inline-flex;
      align-items: center;
      gap: 3px;
      height: 22px;
      padding: 0 7px;
      border-radius: 6px;
      border: 1px solid var(--border);
      background: var(--surface, #FFFFFF);
      color: var(--ink-secondary);
      font-size: 10.5px;
      font-weight: 600;
      line-height: 1;
      cursor: pointer;
      white-space: nowrap;
    }
    .ib-mini-btn.is-active {
      border-color: #0EA5E9;
      background: rgba(14, 165, 233, 0.12);
      color: #0284C7;
    }
    .ib-watermark-formula {
      position: absolute;
      top: 6px;
      left: 10px;
      z-index: 4;
      pointer-events: none;
      max-width: calc(100% - 158px);
      padding: 2px 8px;
      border-radius: 7px;
      background: rgba(255, 255, 255, 0.86);
      color: var(--ink);
      font-size: 12px;
      line-height: 1.5;
      white-space: nowrap;
      overflow: hidden;
      text-overflow: ellipsis;
      backdrop-filter: blur(6px);
      -webkit-backdrop-filter: blur(6px);
    }
    html[data-theme="dark"] .ib-watermark-formula {
      background: rgba(27, 30, 37, 0.84);
    }
    .ib-param-inline {
      margin-top: 6px;
      padding: 6px 8px 4px;
      border-top: 1px solid var(--border);
      background: transparent;
    }
    .ib-param-drawer {
      position: absolute;
      left: 8px;
      right: 8px;
      bottom: 8px;
      z-index: 12;
      max-height: calc(100% - 42px);
      overflow-y: auto;
      padding: 8px 10px 7px;
      border-radius: 11px;
      border: 1px solid rgba(148, 163, 184, 0.34);
      background: rgba(255, 255, 255, 0.90);
      backdrop-filter: blur(12px);
      -webkit-backdrop-filter: blur(12px);
      box-shadow: 0 8px 22px rgba(15, 23, 42, 0.12);
      transition: opacity 0.16s ease, transform 0.16s ease;
    }
    html[data-theme="dark"] .ib-param-drawer {
      background: rgba(28, 32, 41, 0.90);
      border-color: rgba(148, 163, 184, 0.24);
    }
    .ib-param-drawer.is-collapsed {
      opacity: 0;
      transform: translateY(8px);
      pointer-events: none;
      visibility: hidden;
    }
    .ib-param-head {
      display: flex;
      align-items: center;
      justify-content: space-between;
      gap: 6px;
      margin-bottom: 5px;
    }
    .ib-live-formula {
      min-width: 0;
      flex: 1 1 auto;
      font-size: 12.5px;
      line-height: 1.5;
      color: var(--ink);
      overflow-x: auto;
      white-space: nowrap;
    }
    .ib-param-tools {
      display: flex;
      align-items: center;
      gap: 4px;
      flex: 0 0 auto;
    }
    .ib-icon-btn {
      appearance: none;
      width: 24px;
      height: 24px;
      padding: 0;
      border: 1px solid var(--border);
      border-radius: 7px;
      background: var(--surface, #FFFFFF);
      color: var(--ink);
      display: inline-flex;
      align-items: center;
      justify-content: center;
      cursor: pointer;
    }
    .ib-icon-btn.is-active {
      background: var(--accent, #1E78FF);
      border-color: var(--accent, #1E78FF);
      color: #FFFFFF;
    }
    .ib-param-rows {
      display: flex;
      flex-direction: column;
      gap: 3px;
    }
    .ib-param-row {
      display: grid;
      grid-template-columns: minmax(42px, auto) minmax(0, 1fr) 44px;
      align-items: center;
      gap: 7px;
      padding: 1.5px 4px;
      border-radius: 6px;
      cursor: pointer;
    }
    .ib-param-row.is-selected {
      background: rgba(30, 120, 255, 0.08);
    }
    .ib-param-label {
      font-size: 12px;
      font-weight: 600;
      color: var(--ink);
      display: inline-flex;
      align-items: center;
      gap: 4px;
      white-space: nowrap;
    }
    .ib-param-desc {
      font-size: 10px;
      font-weight: 500;
      color: var(--ink-secondary);
    }
    .ib-param-slider {
      width: 100%;
      margin: 0;
      accent-color: var(--accent, #1E78FF);
      height: 17px;
      cursor: pointer;
    }
    .ib-param-val {
      font-size: 11px;
      font-variant-numeric: tabular-nums;
      text-align: right;
      color: var(--ink-secondary);
      white-space: nowrap;
    }
    @media (max-width: 260px) {
      .ib-param-desc {
        display: none;
      }
    }
    .plot-stage svg {
      display: block;
      max-width: 100%;
    }
    .plot-stage svg text {
      fill: var(--ink-secondary, #4B5563);
    }
    .plot-stage .ib-probe line {
      stroke: #0EA5E9;
      stroke-width: 1;
      stroke-dasharray: 3,3;
      pointer-events: none;
    }
    .plot-stage .ib-probe circle {
      fill: #0EA5E9;
      stroke: #FFFFFF;
      stroke-width: 1.5;
      pointer-events: none;
    }
    .plot-stage .ib-probe rect {
      fill: rgba(24, 26, 31, 0.88);
      rx: 5;
      ry: 5;
      pointer-events: none;
    }
    .plot-stage .ib-probe text {
      fill: #FFFFFF;
      font-size: 11px;
      font-weight: 600;
      pointer-events: none;
    }
    """#

    /// 生成零白屏 60fps 交互绘图与参数化 SVG 核心引擎 JS（严禁 `innerHTML = ''` 与 `eval`）。
    static func runtimeScriptSource() -> String {
        #"""
        var InkBridgePlotRuntime = (function () {
          'use strict';

          var FUNC_WHITELIST = {
            sin: 1, cos: 1, tan: 1, asin: 1, acos: 1, atan: 1,
            sinh: 1, cosh: 1, tanh: 1, exp: 1, log: 1, log10: 1, log2: 1,
            sqrt: 1, cbrt: 1, abs: 1, ceil: 1, floor: 1, round: 1,
            nthroot: 1, pow: 1, min: 1, max: 1, sign: 1
          };

          var SVG_SAFE_ATTRS = {
            cx: 1, cy: 1, r: 1, rx: 1, ry: 1, x: 1, y: 1,
            x1: 1, y1: 1, x2: 1, y2: 1, width: 1, height: 1,
            transform: 1, d: 1, textContent: 1
          };

          var CURVE_PALETTE = ['#1E78FF', '#16A34A', '#EA580C', '#DC2626', '#7C3AED', '#0891B2'];

          function postBridgeMessage(message) {
            if (!message || typeof message !== 'object') return;
            message.source = 'InkBridgeAICard';
            try {
              if (window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.inkBridgeAICard) {
                window.webkit.messageHandlers.inkBridgeAICard.postMessage(message);
              }
            } catch (_) {}
            try {
              if (window.parent && window.parent !== window) {
                window.parent.postMessage(message, '*');
              }
            } catch (_) {}
          }

          function emitContentHeight() {
            window.requestAnimationFrame(function () {
              var docEl = document.documentElement;
              var body = document.body;
              var h = Math.max(
                docEl ? (docEl.scrollHeight || 0) : 0,
                body ? (body.scrollHeight || 0) : 0
              );
              if (h > 0) {
                postBridgeMessage({ action: 'contentHeightChanged', height: Math.ceil(h) });
              }
            });
          }

          function formatNum(v, precision) {
            if (typeof v !== 'number' || !isFinite(v)) return '0';
            var p = typeof precision === 'number' ? precision : 2;
            var snapped = Math.abs(v) < 1e-9 ? 0 : v;
            var str = Math.abs(snapped - Math.round(snapped)) < 1e-6
              ? String(Math.round(snapped))
              : Number(snapped.toFixed(p)).toString();
            return str.replace(/^-/, '\u2212');
          }

          function formatPlainAsciiNum(v, precision) {
            if (typeof v !== 'number' || !isFinite(v)) return '0';
            var p = typeof precision === 'number' ? precision : 2;
            var snapped = Math.abs(v) < 1e-9 ? 0 : v;
            return Math.abs(snapped - Math.round(snapped)) < 1e-6
              ? String(Math.round(snapped))
              : Number(snapped.toFixed(p)).toString();
          }

          function tokenizeMath(expr) {
            var tokens = [];
            var i = 0;
            var n = expr.length;
            while (i < n) {
              var ch = expr.charAt(i);
              if (ch <= ' ') { i++; continue; }
              if ((ch >= '0' && ch <= '9') || (ch === '.' && i + 1 < n && expr.charAt(i + 1) >= '0' && expr.charAt(i + 1) <= '9')) {
                var start = i;
                var hasDot = ch === '.';
                i++;
                while (i < n) {
                  var c = expr.charAt(i);
                  if (c >= '0' && c <= '9') { i++; }
                  else if (c === '.' && !hasDot) { hasDot = true; i++; }
                  else break;
                }
                var raw = expr.slice(start, i);
                tokens.push({ t: 'num', v: parseFloat(raw), raw: raw });
                continue;
              }
              if ((ch >= 'a' && ch <= 'z') || (ch >= 'A' && ch <= 'Z') || ch === '_') {
                var idStart = i;
                i++;
                while (i < n) {
                  var ic = expr.charAt(i);
                  if ((ic >= 'a' && ic <= 'z') || (ic >= 'A' && ic <= 'Z') || (ic >= '0' && ic <= '9') || ic === '_') i++;
                  else break;
                }
                tokens.push({ t: 'id', raw: expr.slice(idStart, i) });
                continue;
              }
              if (ch === '+' || ch === '-' || ch === '*' || ch === '/' || ch === '^') {
                tokens.push({ t: 'op', raw: ch });
              } else if (ch === '(') {
                tokens.push({ t: 'lp', raw: '(' });
              } else if (ch === ')') {
                tokens.push({ t: 'rp', raw: ')' });
              } else if (ch === ',') {
                tokens.push({ t: 'comma', raw: ',' });
              }
              i++;
            }
            return tokens;
          }

          function sanitizePlotFn(raw, knownParamNames) {
            if (!raw || typeof raw !== 'string') return '';
            var s = raw.trim();
            if (!s) return '';
            if (s.charAt(0) === '$' && s.charAt(s.length - 1) === '$' && s.length >= 2) {
              s = s.slice(1, -1).trim();
            }
            s = s.replace(/^\s*(?:y|[a-zA-Z]\s*\(\s*x\s*\))\s*=\s*/, '');
            s = s
              .replace(/[\u2212\u2013\u2014]/g, '-')
              .replace(/[\u00d7\u00b7\u22c5]/g, '*')
              .replace(/\u00f7/g, '/')
              .replace(/\u00b2/g, '^2')
              .replace(/\u00b3/g, '^3')
              .replace(/\u2074/g, '^4')
              .replace(/\u03c0/g, 'PI')
              .replace(/\u03c9|\u03a9/g, 'omega')
              .replace(/\u03c6|\u03d5/g, 'phi')
              .replace(/\u03b8/g, 'theta')
              .replace(/\u03b1/g, 'alpha')
              .replace(/\u03b2/g, 'beta')
              .replace(/\\left|\\right/g, '')
              .replace(/\\cdot|\\times/g, '*')
              .replace(/\\pi/g, 'PI')
              .replace(/\\omega/g, 'omega')
              .replace(/\\varphi|\\phi/g, 'phi')
              .replace(/\\theta/g, 'theta')
              .replace(/\\sqrt\{([^{}]+)\}/g, 'sqrt($1)')
              .replace(/\\frac\{([^{}]+)\}\{([^{}]+)\}/g, '(($1)/($2))')
              .replace(/\\(sin|cos|tan|asin|acos|atan|exp|log|ln|lg|abs)\b/g, '$1')
              .replace(/\{/g, '(').replace(/\}/g, ')')
              .replace(/(?<![A-Za-z0-9_])ln\s*\(/g, 'log(')
              .replace(/(?<![A-Za-z0-9_])lg\s*\(/g, 'log10(')
              .replace(/(?<![A-Za-z0-9_])log_2\s*\(/g, 'log2(')
              .replace(/(?<![A-Za-z0-9_])log_10\s*\(/g, 'log10(')
              .replace(/\|([^|]+)\|/g, 'abs($1)');

            var knownSet = {};
            if (Array.isArray(knownParamNames)) {
              for (var k = 0; k < knownParamNames.length; k++) knownSet[knownParamNames[k]] = 1;
            }
            var rawTokens = tokenizeMath(s);
            var expanded = [];
            for (var i = 0; i < rawTokens.length; i++) {
              var tok = rawTokens[i];
              if (tok.t === 'id') {
                var low = tok.raw.toLowerCase();
                if (low !== 'x' && low !== 'pi' && low !== 'e' && !FUNC_WHITELIST[low] && !knownSet[tok.raw]) {
                  if (tok.raw.length === 2 && tok.raw.charAt(1) === 'x') {
                    expanded.push({ t: 'id', raw: tok.raw.charAt(0) });
                    expanded.push({ t: 'op', raw: '*' });
                    expanded.push({ t: 'id', raw: 'x' });
                    continue;
                  }
                  var matchedKnown = false;
                  if (Array.isArray(knownParamNames)) {
                    for (var kp = 0; kp < knownParamNames.length; kp++) {
                      var pname = knownParamNames[kp];
                      if (pname && tok.raw.indexOf(pname) === 0 && tok.raw.length > pname.length) {
                        var rest = tok.raw.slice(pname.length);
                        if (rest === 'x' || FUNC_WHITELIST[rest.toLowerCase()]) {
                          expanded.push({ t: 'id', raw: pname });
                          expanded.push({ t: 'op', raw: '*' });
                          expanded.push({ t: 'id', raw: rest });
                          matchedKnown = true;
                          break;
                        }
                      }
                    }
                  }
                  if (matchedKnown) continue;
                }
              }
              expanded.push(tok);
            }
            var out = [];
            for (var j = 0; j < expanded.length; j++) {
              var cur = expanded[j];
              if (j > 0) {
                var prev = expanded[j - 1];
                var needMul =
                  (prev.t === 'num' && (cur.t === 'id' || cur.t === 'lp')) ||
                  (prev.t === 'rp' && (cur.t === 'num' || cur.t === 'id' || cur.t === 'lp')) ||
                  (prev.t === 'id' && cur.t === 'lp' && !FUNC_WHITELIST[prev.raw.toLowerCase()]) ||
                  (prev.t === 'id' && (cur.t === 'id' || cur.t === 'num'));
                if (needMul) out.push('*');
              }
              out.push(cur.raw);
            }
            return out.join('');
          }

          function evalMathExpr(expr, scope) {
            if (typeof expr !== 'string' || !expr.trim()) return NaN;
            var cleaned = sanitizePlotFn(expr, scope ? Object.keys(scope) : []);
            var tokens = tokenizeMath(cleaned);
            if (!tokens.length) return NaN;
            var idx = 0;
            function cur() { return idx < tokens.length ? tokens[idx] : null; }
            function parseExpr() {
              var lhs = parseTerm();
              while (cur() && cur().t === 'op' && (cur().raw === '+' || cur().raw === '-')) {
                var op = cur().raw; idx++;
                var rhs = parseTerm();
                lhs = op === '+' ? lhs + rhs : lhs - rhs;
              }
              return lhs;
            }
            function parseTerm() {
              var lhs = parseUnary();
              while (cur() && cur().t === 'op' && (cur().raw === '*' || cur().raw === '/')) {
                var op = cur().raw; idx++;
                var rhs = parseUnary();
                lhs = op === '*' ? lhs * rhs : (Math.abs(rhs) < 1e-12 ? NaN : lhs / rhs);
              }
              return lhs;
            }
            function parseUnary() {
              if (cur() && cur().t === 'op' && (cur().raw === '+' || cur().raw === '-')) {
                var op = cur().raw; idx++;
                var v = parseUnary();
                return op === '-' ? -v : v;
              }
              return parsePow();
            }
            function parsePow() {
              var base = parsePrimary();
              if (cur() && cur().t === 'op' && cur().raw === '^') {
                idx++;
                var expVal = parseUnary();
                return Math.pow(base, expVal);
              }
              return base;
            }
            function callFn(name, args) {
              var a = args[0];
              switch (name) {
                case 'sin': return Math.sin(a);
                case 'cos': return Math.cos(a);
                case 'tan': return Math.tan(a);
                case 'asin': return Math.asin(a);
                case 'acos': return Math.acos(a);
                case 'atan': return Math.atan(a);
                case 'sinh': return Math.sinh(a);
                case 'cosh': return Math.cosh(a);
                case 'tanh': return Math.tanh(a);
                case 'exp': return Math.exp(a);
                case 'log': return a > 0 ? Math.log(a) : NaN;
                case 'log10': return a > 0 ? Math.log10(a) : NaN;
                case 'log2': return a > 0 ? Math.log2(a) : NaN;
                case 'sqrt': return a >= 0 ? Math.sqrt(a) : NaN;
                case 'cbrt': return Math.cbrt(a);
                case 'abs': return Math.abs(a);
                case 'ceil': return Math.ceil(a);
                case 'floor': return Math.floor(a);
                case 'round': return Math.round(a);
                case 'sign': return a > 0 ? 1 : (a < 0 ? -1 : 0);
                case 'pow': return Math.pow(a, args[1]);
                case 'min': return Math.min(a, args[1]);
                case 'max': return Math.max(a, args[1]);
                default: return NaN;
              }
            }
            function parsePrimary() {
              var tok = cur();
              if (!tok) return NaN;
              if (tok.t === 'num') { idx++; return tok.v; }
              if (tok.t === 'lp') {
                idx++;
                var inner = parseExpr();
                if (cur() && cur().t === 'rp') idx++;
                return inner;
              }
              if (tok.t === 'id') {
                idx++;
                var name = tok.raw;
                if (cur() && cur().t === 'lp') {
                  idx++;
                  var args = [];
                  if (cur() && cur().t !== 'rp') {
                    while (true) {
                      args.push(parseExpr());
                      if (cur() && cur().t === 'comma') idx++;
                      else break;
                    }
                  }
                  if (cur() && cur().t === 'rp') idx++;
                  return callFn(name.toLowerCase(), args);
                }
                if (scope && Object.prototype.hasOwnProperty.call(scope, name)) {
                  var sv = scope[name];
                  if (typeof sv === 'number' && isFinite(sv)) return sv;
                }
                var low = name.toLowerCase();
                if (low === 'pi') return Math.PI;
                if (low === 'e') return Math.E;
                return NaN;
              }
              return NaN;
            }
            var res = parseExpr();
            return (idx === tokens.length && isFinite(res)) ? res : NaN;
          }

          function makeEvalScope(params) {
            var scope = { e: Math.E, pi: Math.PI, E: Math.E, PI: Math.PI };
            if (params) {
              var keys = Object.keys(params);
              for (var i = 0; i < keys.length; i++) {
                var v = Number(params[keys[i]]);
                if (isFinite(v)) scope[keys[i]] = v;
              }
            }
            return scope;
          }

          // MARK: 奇点与定义域智能断枝（彻底消除 1/x 竖墙与 ln(x) 定义域报错）

          function detectSimplePole(expr, family, scope) {
            if (family === 'reciprocal' && scope && isFinite(scope.h)) {
              return scope.h;
            }
            if (!expr || expr.indexOf('/') < 0) return NaN;
            var compact = expr.replace(/\s+/g, '');
            if (/\/x(?![A-Za-z0-9_])/.test(compact) && !/\/x\^/.test(compact)) {
              return 0;
            }
            var m = compact.match(/\/\(([^()]+)\)/);
            if (m && m[1] && m[1].indexOf('x') >= 0) {
              var v0 = evalMathExpr(m[1], Object.assign({}, scope, { x: 0 }));
              var v1 = evalMathExpr(m[1], Object.assign({}, scope, { x: 1 }));
              var v2 = evalMathExpr(m[1], Object.assign({}, scope, { x: 2 }));
              var slope = v1 - v0;
              if (isFinite(v0) && isFinite(slope) && Math.abs(slope) > 1e-6 && Math.abs((v2 - v1) - slope) < 1e-5) {
                return -v0 / slope;
              }
            }
            return NaN;
          }

          function detectDomainLowerBound(expr, family, scope) {
            if ((family === 'logarithmic' || family === 'sqrt') && scope && isFinite(scope.h)) {
              return scope.h;
            }
            var m = expr.match(/(?:log10|log2|log|sqrt)\s*\(([^()]+)\)/);
            if (m && m[1] && m[1].indexOf('x') >= 0) {
              var v0 = evalMathExpr(m[1], Object.assign({}, scope, { x: 0 }));
              var v1 = evalMathExpr(m[1], Object.assign({}, scope, { x: 1 }));
              var slope = v1 - v0;
              if (isFinite(v0) && isFinite(slope) && slope > 1e-6) {
                return -v0 / slope;
              }
            }
            return NaN;
          }

          function detectNumericDiscontinuityRanges(expr, scope, xLo, xHi, ySpan) {
            var N = 220;
            var step = (xHi - xLo) / N;
            var eps = Math.max((xHi - xLo) * 0.004, 0.015);
            var jumpThreshold = Math.max(4 * ySpan, 24);
            var cuts = [];
            var prevX = xLo;
            var prevY = evalMathExpr(expr, Object.assign({}, scope, { x: prevX }));

            for (var i = 1; i <= N; i++) {
              var cx = xLo + i * step;
              var cy = evalMathExpr(expr, Object.assign({}, scope, { x: cx }));
              if (isFinite(prevY) && isFinite(cy)) {
                if (Math.abs(cy - prevY) > jumpThreshold && prevY * cy < 0) {
                  var a = prevX, b = cx, fa = prevY;
                  for (var bi = 0; bi < 6; bi++) {
                    var mid = (a + b) * 0.5;
                    var fm = evalMathExpr(expr, Object.assign({}, scope, { x: mid }));
                    if (!isFinite(fm)) { a = mid; b = mid; break; }
                    if (fa * fm < 0) b = mid; else { a = mid; fa = fm; }
                  }
                  cuts.push((a + b) * 0.5);
                }
              }
              prevX = cx;
              prevY = cy;
            }
            if (!cuts.length) return [[xLo, xHi]];
            var ranges = [];
            var start = xLo;
            for (var c = 0; c < cuts.length && ranges.length < 7; c++) {
              var leftEnd = cuts[c] - eps;
              if (leftEnd > start + 1e-4) ranges.push([start, leftEnd]);
              start = cuts[c] + eps;
            }
            if (xHi > start + 1e-4) ranges.push([start, xHi]);
            return ranges.length ? ranges : [[xLo, xHi]];
          }

          function resolveCurveBranches(expr, family, scope, xDomain, yDomain, explicitRange) {
            var xLo = (explicitRange && explicitRange.length === 2) ? explicitRange[0] : ((xDomain && xDomain.length === 2) ? xDomain[0] : -6);
            var xHi = (explicitRange && explicitRange.length === 2) ? explicitRange[1] : ((xDomain && xDomain.length === 2) ? xDomain[1] : 6);
            var ySpan = (yDomain && yDomain.length === 2) ? Math.max(yDomain[1] - yDomain[0], 4) : 12;
            var eps = Math.max((xHi - xLo) * 0.005, 0.02);

            // 1. 反比例 / 线性分母单极点：恒定双支 [xLo, pole - eps] & [pole + eps, xHi]
            var pole = detectSimplePole(expr, family, scope);
            if (isFinite(pole)) {
              var leftRange = (pole - eps > xLo + 1e-4) ? [xLo, Math.min(xHi, pole - eps)] : [xLo - 3, xLo - 2.9];
              var rightRange = (xHi > pole + eps + 1e-4) ? [Math.max(xLo, pole + eps), xHi] : [xHi + 2.9, xHi + 3];
              return { kind: 'reciprocal', pole: pole, ranges: [leftRange, rightRange] };
            }

            // 2. 对数函数：定义域下界 [lower + 0.002, xHi]
            if (family === 'logarithmic' || /(?:log10|log2|log)\s*\(/.test(expr)) {
              var logLow = detectDomainLowerBound(expr, family, scope);
              if (isFinite(logLow)) {
                var startLog = Math.max(xLo, logLow + 0.002);
                var rangeLog = (xHi > startLog + 1e-4) ? [startLog, xHi] : [xHi + 2.9, xHi + 3];
                return { kind: 'log', lower: logLow, ranges: [rangeLog] };
              }
            }

            // 3. 根式函数：定义域下界 [lower, xHi]
            if (family === 'sqrt' || /sqrt\s*\(/.test(expr)) {
              var sqrtLow = detectDomainLowerBound(expr, family, scope);
              if (isFinite(sqrtLow)) {
                var startSqrt = Math.max(xLo, sqrtLow);
                var rangeSqrt = (xHi > startSqrt + 1e-4) ? [startSqrt, xHi] : [xHi + 2.9, xHi + 3];
                return { kind: 'sqrt', lower: sqrtLow, ranges: [rangeSqrt] };
              }
            }

            // 4. tan 或含分号未知奇点函数：数值跳变自动断枝
            if (expr.indexOf('tan(') >= 0 || expr.indexOf('/') >= 0) {
              var segs = detectNumericDiscontinuityRanges(expr, scope, xLo, xHi, ySpan);
              return { kind: 'segmented', ranges: segs };
            }

            return { kind: 'continuous', ranges: [[xLo, xHi]] };
          }

          function formatCoeffTerm(coeff, varTex, isFirst) {
            if (Math.abs(coeff) < 1e-7) return '';
            var absC = Math.abs(coeff);
            var sign = coeff < 0 ? (isFirst ? '-' : ' - ') : (isFirst ? '' : ' + ');
            var mag = (!varTex || Math.abs(absC - 1) > 1e-6) ? formatPlainAsciiNum(absC, 2) : '';
            return sign + mag + varTex;
          }

          function formatCurveFormulaLatex(curveObj, fam, p) {
            p = p || {};
            if (fam === 'quadratic_vertex' && isFinite(p.a) && isFinite(p.h) && isFinite(p.k)) {
              if (Math.abs(p.a) < 1e-7) return 'y = ' + formatPlainAsciiNum(p.k, 2);
              var inner = Math.abs(p.h) < 1e-7
                ? 'x^2'
                : ('(x ' + (p.h > 0 ? '- ' : '+ ') + formatPlainAsciiNum(Math.abs(p.h), 2) + ')^2');
              var lead = formatCoeffTerm(p.a, inner, true);
              var tail = Math.abs(p.k) < 1e-7 ? '' : (p.k > 0 ? ' + ' : ' - ') + formatPlainAsciiNum(Math.abs(p.k), 2);
              return 'y = ' + lead + tail;
            }
            if (fam === 'quadratic_standard' && isFinite(p.a) && isFinite(p.b) && isFinite(p.c)) {
              var terms = [];
              var t2 = formatCoeffTerm(p.a, 'x^2', true);
              if (t2) terms.push(t2);
              var t1 = formatCoeffTerm(p.b, 'x', terms.length === 0);
              if (t1) terms.push(t1);
              var t0 = formatCoeffTerm(p.c, '', terms.length === 0);
              if (t0) terms.push(t0);
              return 'y = ' + (terms.length ? terms.join('') : '0');
            }
            if (fam === 'linear' && isFinite(p.k) && isFinite(p.b)) {
              var lt = [];
              var s1 = formatCoeffTerm(p.k, 'x', true);
              if (s1) lt.push(s1);
              var s0 = formatCoeffTerm(p.b, '', lt.length === 0);
              if (s0) lt.push(s0);
              return 'y = ' + (lt.length ? lt.join('') : '0');
            }
            if (fam === 'reciprocal' && isFinite(p.k) && isFinite(p.h) && isFinite(p.c)) {
              var den = Math.abs(p.h) < 1e-7 ? 'x' : ('x ' + (p.h > 0 ? '- ' : '+ ') + formatPlainAsciiNum(Math.abs(p.h), 2));
              var frac = '\\frac{' + formatPlainAsciiNum(p.k, 2) + '}{' + den + '}';
              var tailC = Math.abs(p.c) < 1e-7 ? '' : (p.c > 0 ? ' + ' : ' - ') + formatPlainAsciiNum(Math.abs(p.c), 2);
              return 'y = ' + frac + tailC;
            }
            if (fam === 'trig' && isFinite(p.A) && isFinite(p.omega) && isFinite(p.phi) && isFinite(p.k)) {
              var fn0 = (curveObj && (curveObj.parametricFn || curveObj.fn)) || 'sin';
              var trigName = fn0.indexOf('cos') >= 0 ? '\\cos' : (fn0.indexOf('tan') >= 0 ? '\\tan' : '\\sin');
              var wPart = formatCoeffTerm(p.omega, 'x', true) || '0';
              var phiPart = Math.abs(p.phi) < 1e-7 ? '' : (p.phi > 0 ? ' + ' : ' - ') + formatPlainAsciiNum(Math.abs(p.phi), 2);
              var arg = Math.abs(p.phi) < 1e-7 && Math.abs(p.omega - 1) < 1e-6 ? 'x' : ('(' + wPart + phiPart + ')');
              var mainTrig = formatCoeffTerm(p.A, trigName + arg, true) || '0';
              var tailK = Math.abs(p.k) < 1e-7 ? '' : (p.k > 0 ? ' + ' : ' - ') + formatPlainAsciiNum(Math.abs(p.k), 2);
              return 'y = ' + mainTrig + tailK;
            }
            if (fam === 'logarithmic' && isFinite(p.a) && isFinite(p.h) && isFinite(p.k)) {
              var fnL = (curveObj && (curveObj.parametricFn || curveObj.fn)) || 'log';
              var logLabel = fnL.indexOf('log10') >= 0 ? '\\lg' : (fnL.indexOf('log2') >= 0 ? '\\log_2' : '\\ln');
              var argL = Math.abs(p.h) < 1e-7 ? 'x' : ('(x ' + (p.h > 0 ? '- ' : '+ ') + formatPlainAsciiNum(Math.abs(p.h), 2) + ')');
              var mainL = formatCoeffTerm(p.a, logLabel + ' ' + argL, true) || '0';
              var tailL = Math.abs(p.k) < 1e-7 ? '' : (p.k > 0 ? ' + ' : ' - ') + formatPlainAsciiNum(Math.abs(p.k), 2);
              return 'y = ' + mainL + tailL;
            }
            if (fam === 'exponential' && isFinite(p.a) && isFinite(p.k)) {
              var fnE = (curveObj && (curveObj.parametricFn || curveObj.fn)) || '';
              var expCore;
              if (fnE.indexOf('exp(') >= 0 && isFinite(p.b)) {
                var bx = formatCoeffTerm(p.b, 'x', true) || '0';
                expCore = 'e^{' + bx + '}';
              } else {
                var bVal = isFinite(p.b) ? formatPlainAsciiNum(p.b, 2) : '2';
                var hVal = isFinite(p.h) ? p.h : 0;
                var expStr = Math.abs(hVal) < 1e-7 ? 'x' : ('x ' + (hVal > 0 ? '- ' : '+ ') + formatPlainAsciiNum(Math.abs(hVal), 2));
                expCore = bVal + '^{' + expStr + '}';
              }
              var mainE = formatCoeffTerm(p.a, expCore, true) || '0';
              var tailE = Math.abs(p.k) < 1e-7 ? '' : (p.k > 0 ? ' + ' : ' - ') + formatPlainAsciiNum(Math.abs(p.k), 2);
              return 'y = ' + mainE + tailE;
            }
            if (fam === 'abs' && isFinite(p.a) && isFinite(p.h) && isFinite(p.k)) {
              var inAbs = Math.abs(p.h) < 1e-7 ? '|x|' : ('|x ' + (p.h > 0 ? '- ' : '+ ') + formatPlainAsciiNum(Math.abs(p.h), 2) + '|');
              var mainA = formatCoeffTerm(p.a, inAbs, true) || '0';
              var tailA = Math.abs(p.k) < 1e-7 ? '' : (p.k > 0 ? ' + ' : ' - ') + formatPlainAsciiNum(Math.abs(p.k), 2);
              return 'y = ' + mainA + tailA;
            }
            if (fam === 'sqrt' && isFinite(p.a) && isFinite(p.h) && isFinite(p.k)) {
              var inSq = Math.abs(p.h) < 1e-7 ? '\\sqrt{x}' : ('\\sqrt{x ' + (p.h > 0 ? '- ' : '+ ') + formatPlainAsciiNum(Math.abs(p.h), 2) + '}');
              var mainS = formatCoeffTerm(p.a, inSq, true) || '0';
              var tailS = Math.abs(p.k) < 1e-7 ? '' : (p.k > 0 ? ' + ' : ' - ') + formatPlainAsciiNum(Math.abs(p.k), 2);
              return 'y = ' + mainS + tailS;
            }
            return normalizeLabelToTex((curveObj && (curveObj.label || curveObj.fn)) || '');
          }

          function stripOuterMathDelimiters(raw) {
            if (!raw || typeof raw !== 'string') return '';
            var s = raw.trim();
            for (var iter = 0; iter < 4; iter++) {
              var next = s;
              if (s.length >= 4 && s.slice(0, 2) === '$$' && s.slice(-2) === '$$') {
                var innerDD = s.slice(2, -2);
                if (innerDD.indexOf('$$') < 0) next = innerDD.trim();
              } else if (s.length >= 4 && s.slice(0, 2) === '\\[' && s.slice(-2) === '\\]') {
                var innerBr = s.slice(2, -2);
                if (innerBr.indexOf('\\]') < 0) next = innerBr.trim();
              } else if (s.length >= 4 && s.slice(0, 2) === '\\(' && s.slice(-2) === '\\)') {
                var innerPa = s.slice(2, -2);
                if (innerPa.indexOf('\\)') < 0) next = innerPa.trim();
              } else if (s.length >= 2 && s.charAt(0) === '$' && s.charAt(s.length - 1) === '$') {
                var innerD = s.slice(1, -1);
                if (innerD.indexOf('$') < 0) next = innerD.trim();
              }
              if (next === s) break;
              s = next;
            }
            return s;
          }

          function toUnicodeSuperscript(str) {
            var map = {
              '0': '\u2070', '1': '\u00b9', '2': '\u00b2', '3': '\u00b3', '4': '\u2074',
              '5': '\u2075', '6': '\u2076', '7': '\u2077', '8': '\u2078', '9': '\u2079',
              '+': '\u207a', '-': '\u207b', '\u2212': '\u207b', 'n': '\u207f', 'x': '\u02e3'
            };
            var out = '';
            for (var i = 0; i < str.length; i++) {
              var ch = str.charAt(i);
              if (!map[ch]) return null;
              out += map[ch];
            }
            return out;
          }

          function formatUnicodeFraction(num, den) {
            var n = (num || '').trim();
            var d = (den || '').trim();
            var common = {
              '1/2': '\u00bd', '1/3': '\u2153', '2/3': '\u2154',
              '1/4': '\u00bc', '3/4': '\u00be', '1/5': '\u2155',
              '2/5': '\u2156', '3/5': '\u2157', '4/5': '\u2158',
              '1/6': '\u2159', '5/6': '\u215a', '1/8': '\u215b'
            };
            if (common[n + '/' + d]) return common[n + '/' + d];
            return n + '\u2044' + d;
          }

          function formatSVGAnnotationText(raw) {
            if (!raw || typeof raw !== 'string') return '';
            var s = stripOuterMathDelimiters(raw);
            s = s.replace(/\$\$|\\\[|\\\]|\\\(|\\\)|\$/g, '');
            s = s
              .replace(/\\text\{([^{}]+)\}/g, '$1')
              .replace(/\\mathrm\{([^{}]+)\}/g, '$1')
              .replace(/\\left|\\right/g, '')
              .replace(/\\(?:d|t)?frac\{([^{}]+)\}\{([^{}]+)\}/g, function (_, n, d) {
                return formatUnicodeFraction(n, d);
              })
              .replace(/\\sqrt\{([^{}]+)\}/g, '\u221a($1)')
              .replace(/\^\{\\circ\}|\^\\circ|\\circ/g, '\u00b0')
              .replace(/\\angle/g, '\u2220')
              .replace(/\\pi\b/g, '\u03c0')
              .replace(/\\infty\b/g, '\u221e')
              .replace(/\\leq?\b/g, '\u2264')
              .replace(/\\geq?\b/g, '\u2265')
              .replace(/\\neq?\b/g, '\u2260')
              .replace(/\\pm\b/g, '\u00b1')
              .replace(/\\cdot\b/g, '\u00b7')
              .replace(/\\times\b/g, '\u00d7')
              .replace(/\\alpha\b/g, '\u03b1')
              .replace(/\\beta\b/g, '\u03b2')
              .replace(/\\theta\b/g, '\u03b8')
              .replace(/\\omega\b/g, '\u03c9')
              .replace(/\\varphi\b|\\phi\b/g, '\u03c6')
              .replace(/\\Delta\b/g, '\u0394')
              .replace(/\\ln\b/g, 'ln')
              .replace(/\\lg\b/g, 'lg')
              .replace(/\\sin\b/g, 'sin')
              .replace(/\\cos\b/g, 'cos')
              .replace(/\\tan\b/g, 'tan')
              .replace(/\\[,;:!]/g, ' ')
              .replace(/<=/g, '\u2264')
              .replace(/>=/g, '\u2265')
              .replace(/!=/g, '\u2260');
            s = s.replace(/\^\{([^{}]+)\}|\^([0-9+\-nx])/g, function (full, g1, g2) {
              var body = g1 !== undefined ? g1 : g2;
              var mapped = toUnicodeSuperscript(body);
              return mapped !== null ? mapped : ('^' + body);
            });
            s = s.replace(/[{}]/g, '').replace(/-/g, '\u2212').replace(/\s+/g, ' ').trim();
            return s;
          }

          function normalizeLabelToTex(raw) {
            if (!raw || typeof raw !== 'string') return '';
            var s = stripOuterMathDelimiters(raw);
            if (!s) return '';
            // 将常见裸表达式标准化为 LaTeX（确保零原始 ASCII 数学符号）
            if (s.indexOf('\\') < 0) {
              s = s
                .replace(/\u00b2/g, '^2')
                .replace(/\u00b3/g, '^3')
                .replace(/\u2212/g, '-')
                .replace(/\bexp\(([^()]+)\)/g, 'e^{$1}')
                .replace(/\bln\s*\(([^()]+)\)/g, '\\ln($1)')
                .replace(/\bln\s+([A-Za-z0-9]+)/g, '\\ln $1')
                .replace(/\blog\s*\(([^()]+)\)/g, '\\ln($1)')
                .replace(/\blg\s*\(([^()]+)\)/g, '\\lg($1)')
                .replace(/\bsin\s*\(/g, '\\sin(')
                .replace(/\bcos\s*\(/g, '\\cos(')
                .replace(/\btan\s*\(/g, '\\tan(')
                .replace(/\bsqrt\s*\(([^()]+)\)/g, '\\sqrt{$1}')
                .replace(/(?<![A-Za-z0-9_])(\d+)\s*\/\s*\(([^()]+)\)/g, '\\frac{$1}{$2}')
                .replace(/(?<![A-Za-z0-9_])(\d+)\s*\/\s*([A-Za-z0-9]+)/g, '\\frac{$1}{$2}')
                .replace(/\*/g, '\\cdot ');
            }
            return s;
          }

          function buildZeroAsciiFallbackNodes(tex, preserveOuterWhitespace) {
            var frag = document.createDocumentFragment();
            var baseStr = preserveOuterWhitespace ? String(tex || '') : stripOuterMathDelimiters(tex || '');
            var cleaned = baseStr
              .replace(/\$\$|\\\[|\\\]|\\\(|\\\)|\$/g, '')
              .replace(/\\text\{([^{}]+)\}/g, '$1')
              .replace(/\\ln\b/g, 'ln')
              .replace(/\\lg\b/g, 'lg')
              .replace(/\\log_2\b/g, 'log\u2082')
              .replace(/\\sin\b/g, 'sin')
              .replace(/\\cos\b/g, 'cos')
              .replace(/\\tan\b/g, 'tan')
              .replace(/\\cdot/g, '\u00b7')
              .replace(/\\times/g, '\u00d7')
              .replace(/\\pm/g, '\u00b1')
              .replace(/\\pi\b/g, '\u03c0')
              .replace(/\\infty\b/g, '\u221e')
              .replace(/\\leq?\b/g, '\u2264')
              .replace(/\\geq?\b/g, '\u2265')
              .replace(/\\neq?\b/g, '\u2260')
              .replace(/\\omega/g, '\u03c9')
              .replace(/\\varphi|\\phi/g, '\u03c6')
              .replace(/\\theta/g, '\u03b8')
              .replace(/\\alpha/g, '\u03b1')
              .replace(/\\beta/g, '\u03b2')
              .replace(/\\sqrt\{([^{}]+)\}/g, '\u221a($1)')
              .replace(/\\[,;:!]/g, ' ')
              .replace(/<=/g, '\u2264')
              .replace(/>=/g, '\u2265')
              .replace(/!=/g, '\u2260')
              .replace(/\\(?:d|t)?frac\{([^{}]+)\}\{([^{}]+)\}/g, '\\frac{$1}{$2}')
              .replace(/(?<![:/\w])(\d{1,3})\/(\d{1,3})(?![/\d])/g, '\\frac{$1}{$2}');

            var fracRe = /\\frac\{([^{}]+)\}\{([^{}]+)\}/g;
            var lastIdx = 0;
            var m;
            function appendFormattedSpan(str) {
              if (!str) return;
              var parts = str.split(/(\^\{[^{}]+\}|\^[A-Za-z0-9\-]+|_\{[^{}]+\}|_[0-9a-z]+)/g);
              for (var i = 0; i < parts.length; i++) {
                var part = parts[i];
                if (!part) continue;
                if (part.charAt(0) === '^') {
                  var sup = document.createElement('sup');
                  sup.className = 'm-sup';
                  var innerSup = part.charAt(1) === '{' ? part.slice(2, -1) : part.slice(1);
                  sup.textContent = innerSup.replace(/-/g, '\u2212');
                  frag.appendChild(sup);
                } else if (part.charAt(0) === '_') {
                  var sub = document.createElement('sub');
                  sub.className = 'm-sub';
                  var innerSub = part.charAt(1) === '{' ? part.slice(2, -1) : part.slice(1);
                  sub.textContent = innerSub;
                  frag.appendChild(sub);
                } else {
                  frag.appendChild(document.createTextNode(part.replace(/-/g, '\u2212')));
                }
              }
            }
            while ((m = fracRe.exec(cleaned)) !== null) {
              if (m.index > lastIdx) appendFormattedSpan(cleaned.slice(lastIdx, m.index));
              var wrap = document.createElement('span');
              wrap.className = 'm-frac';
              var num = document.createElement('span');
              num.className = 'm-num';
              num.textContent = m[1].replace(/-/g, '\u2212');
              var den = document.createElement('span');
              den.className = 'm-den';
              den.textContent = m[2].replace(/-/g, '\u2212');
              wrap.appendChild(num);
              wrap.appendChild(den);
              frag.appendChild(wrap);
              lastIdx = fracRe.lastIndex;
            }
            if (lastIdx < cleaned.length) appendFormattedSpan(cleaned.slice(lastIdx));
            return frag;
          }

          function hasMixedMathSegments(str) {
            if (!str || typeof str !== 'string') return false;
            var stripped = stripOuterMathDelimiters(str);
            return /\$\$|\\\[|\\\(|\$/.test(stripped);
          }

          function renderMixedMathToElement(el, rawText) {
            if (!el) return;
            var text = (rawText === null || rawText === undefined) ? '' : String(rawText);
            if (!text.trim()) {
              el.replaceChildren();
              return;
            }
            var frag = document.createDocumentFragment();
            var mathRe = /\$\$([\s\S]+?)\$\$|\\\[([\s\S]+?)\\\]|\\\(([\s\S]+?)\\\)|\$([^$\n]+?)\$/g;
            var lastIdx = 0;
            var match;
            var foundAny = false;
            while ((match = mathRe.exec(text)) !== null) {
              foundAny = true;
              if (match.index > lastIdx) {
                var plainPart = text.slice(lastIdx, match.index).replace(/\$/g, '');
                if (plainPart) frag.appendChild(buildZeroAsciiFallbackNodes(plainPart, true));
              }
              var tex = (match[1] || match[2] || match[3] || match[4] || '').trim();
              if (tex) {
                var span = document.createElement('span');
                span.className = 'inline-tex';
                if (typeof window.katex !== 'undefined' && typeof window.katex.render === 'function') {
                  try {
                    window.katex.render(tex, span, { displayMode: false, throwOnError: false, strict: 'ignore' });
                  } catch (_) {
                    span.replaceChildren(buildZeroAsciiFallbackNodes(tex, false));
                  }
                } else {
                  span.replaceChildren(buildZeroAsciiFallbackNodes(tex, false));
                }
                frag.appendChild(span);
              }
              lastIdx = mathRe.lastIndex;
            }
            if (!foundAny) {
              frag.appendChild(buildZeroAsciiFallbackNodes(text.replace(/\$/g, ''), true));
            } else if (lastIdx < text.length) {
              var tailPart = text.slice(lastIdx).replace(/\$/g, '');
              if (tailPart) frag.appendChild(buildZeroAsciiFallbackNodes(tailPart, true));
            }
            el.replaceChildren(frag);
          }

          function renderTexToElement(el, tex, displayMode) {
            if (!el) return;
            var raw = (tex === null || tex === undefined) ? '' : String(tex);
            if (!raw.trim()) {
              el.replaceChildren();
              return;
            }
            // 若含中文与 $...$/\(...\) 混排，改用混排分段渲染，绝不把 $ 喂给 katex.render
            if (hasMixedMathSegments(raw)) {
              renderMixedMathToElement(el, raw);
              return;
            }
            var cleanTex = stripOuterMathDelimiters(raw);
            if (typeof window.katex !== 'undefined' && typeof window.katex.render === 'function' && cleanTex) {
              try {
                window.katex.render(cleanTex, el, { displayMode: !!displayMode, throwOnError: false, strict: 'ignore' });
                return;
              } catch (_) {}
            }
            el.replaceChildren(buildZeroAsciiFallbackNodes(cleanTex));
          }

          function createPlayIconSVG(isPlaying) {
            var ns = 'http://www.w3.org/2000/svg';
            var svg = document.createElementNS(ns, 'svg');
            svg.setAttribute('width', '12');
            svg.setAttribute('height', '12');
            svg.setAttribute('viewBox', '0 0 12 12');
            svg.setAttribute('fill', 'currentColor');
            if (isPlaying) {
              var r1 = document.createElementNS(ns, 'rect');
              r1.setAttribute('x', '2.2'); r1.setAttribute('y', '2'); r1.setAttribute('width', '2.6'); r1.setAttribute('height', '8'); r1.setAttribute('rx', '0.7');
              var r2 = document.createElementNS(ns, 'rect');
              r2.setAttribute('x', '7.2'); r2.setAttribute('y', '2'); r2.setAttribute('width', '2.6'); r2.setAttribute('height', '8'); r2.setAttribute('rx', '0.7');
              svg.appendChild(r1); svg.appendChild(r2);
            } else {
              var p = document.createElementNS(ns, 'path');
              p.setAttribute('d', 'M3 2.2 L10 6 L3 9.8 Z');
              svg.appendChild(p);
            }
            return svg;
          }

          function createResetIconSVG() {
            var ns = 'http://www.w3.org/2000/svg';
            var svg = document.createElementNS(ns, 'svg');
            svg.setAttribute('width', '12');
            svg.setAttribute('height', '12');
            svg.setAttribute('viewBox', '0 0 16 16');
            svg.setAttribute('fill', 'none');
            svg.setAttribute('stroke', 'currentColor');
            svg.setAttribute('stroke-width', '1.8');
            svg.setAttribute('stroke-linecap', 'round');
            svg.setAttribute('stroke-linejoin', 'round');
            var p1 = document.createElementNS(ns, 'path');
            p1.setAttribute('d', 'M3.5 8a4.5 4.5 0 1 1 1.3 3.2');
            var p2 = document.createElementNS(ns, 'path');
            p2.setAttribute('d', 'M3.5 4.5v3.5h3.5');
            svg.appendChild(p1); svg.appendChild(p2);
            return svg;
          }

          function createLockIconSVG(locked) {
            var ns = 'http://www.w3.org/2000/svg';
            var svg = document.createElementNS(ns, 'svg');
            svg.setAttribute('width', '11');
            svg.setAttribute('height', '11');
            svg.setAttribute('viewBox', '0 0 16 16');
            svg.setAttribute('fill', 'none');
            svg.setAttribute('stroke', 'currentColor');
            svg.setAttribute('stroke-width', '1.7');
            svg.setAttribute('stroke-linecap', 'round');
            svg.setAttribute('stroke-linejoin', 'round');
            var rect = document.createElementNS(ns, 'rect');
            rect.setAttribute('x', '3.2'); rect.setAttribute('y', '7.2');
            rect.setAttribute('width', '9.6'); rect.setAttribute('height', '6.8'); rect.setAttribute('rx', '1.8');
            var shackle = document.createElementNS(ns, 'path');
            shackle.setAttribute('d', locked ? 'M5.4 7.2V5.2a2.6 2.6 0 0 1 5.2 0v2' : 'M5.4 7.2V5.2a2.6 2.6 0 0 1 4.9-1.2');
            svg.appendChild(rect); svg.appendChild(shackle);
            return svg;
          }

          function createResetViewIconSVG() {
            var ns = 'http://www.w3.org/2000/svg';
            var svg = document.createElementNS(ns, 'svg');
            svg.setAttribute('width', '11');
            svg.setAttribute('height', '11');
            svg.setAttribute('viewBox', '0 0 16 16');
            svg.setAttribute('fill', 'none');
            svg.setAttribute('stroke', 'currentColor');
            svg.setAttribute('stroke-width', '1.7');
            svg.setAttribute('stroke-linecap', 'round');
            svg.setAttribute('stroke-linejoin', 'round');
            var p1 = document.createElementNS(ns, 'path');
            p1.setAttribute('d', 'M2.5 6V2.5H6M10 2.5h3.5V6M13.5 10v3.5H10M6 13.5H2.5V10');
            svg.appendChild(p1);
            return svg;
          }

          function applySVGBindings(svgContainer, bindings, scope) {
            if (!svgContainer || !Array.isArray(bindings) || !bindings.length) return;
            for (var i = 0; i < bindings.length; i++) {
              var b = bindings[i];
              if (!b || !b.targetId || !b.attribute || !b.expr || !SVG_SAFE_ATTRS[b.attribute]) continue;
              var el = svgContainer.querySelector('#' + (window.CSS && window.CSS.escape ? window.CSS.escape(b.targetId) : b.targetId));
              if (!el) continue;
              var precision = typeof b.precision === 'number' ? b.precision : 1;
              var resolved;
              if (b.expr.indexOf('{{') >= 0) {
                resolved = b.expr.replace(/\{\{([^}]+)\}\}/g, function (_, inner) {
                  var v = evalMathExpr(inner, scope);
                  return isFinite(v) ? (b.attribute === 'textContent' ? formatNum(v, precision) : formatPlainAsciiNum(v, precision)) : '0';
                });
              } else {
                var val = evalMathExpr(b.expr, scope);
                if (!isFinite(val)) continue;
                resolved = b.attribute === 'textContent' ? formatNum(val, precision) : formatPlainAsciiNum(val, precision);
              }
              if (b.attribute === 'textContent') {
                el.textContent = resolved;
              } else {
                el.setAttribute(b.attribute, resolved);
              }
            }
          }

          function computeDynamicKeyPoints(spec, fam, params, primaryFn, xDomain) {
            var scope = makeEvalScope(params);
            var out = [];

            var hasExplicitExpr = false;
            if (Array.isArray(spec.keyPoints)) {
              for (var i = 0; i < spec.keyPoints.length; i++) {
                var kp = spec.keyPoints[i];
                if (kp.xExpr || kp.yExpr) {
                  hasExplicitExpr = true;
                  var px = kp.xExpr ? evalMathExpr(kp.xExpr, scope) : kp.x;
                  var py = kp.yExpr ? evalMathExpr(kp.yExpr, scope) : (isFinite(px) && primaryFn ? evalMathExpr(primaryFn, Object.assign({}, scope, { x: px })) : kp.y);
                  if (isFinite(px) && isFinite(py)) {
                    var rawPref = kp.labelPrefix || kp.label || '';
                    var pref = String(rawPref)
                      .replace(/\s*(?:\$?\s*\([^)]*\)\s*\$?|\\\(\s*\([^)]*\)\s*\\\))\s*$/g, '')
                      .replace(/\$/g, '')
                      .trim();
                    var tag = pref ? (pref + ' (' + formatNum(px, 2) + ', ' + formatNum(py, 2) + ')') : ('(' + formatNum(px, 2) + ', ' + formatNum(py, 2) + ')');
                    out.push({ x: px, y: py, label: tag, kind: kp.kind || 'key' });
                  }
                }
              }
            }
            if (hasExplicitExpr && out.length > 0) return out;

            if (fam === 'quadratic_vertex' && isFinite(params.a) && isFinite(params.h) && isFinite(params.k)) {
              out.push({ x: params.h, y: params.k, label: '顶点 (' + formatNum(params.h, 2) + ', ' + formatNum(params.k, 2) + ')', kind: 'extremum' });
              if (Math.abs(params.a) > 1e-7) {
                var disc = -params.k / params.a;
                if (disc > 1e-7) {
                  var r = Math.sqrt(disc);
                  out.push({ x: params.h - r, y: 0, label: '零点 (' + formatNum(params.h - r, 2) + ', 0)', kind: 'zero' });
                  out.push({ x: params.h + r, y: 0, label: '零点 (' + formatNum(params.h + r, 2) + ', 0)', kind: 'zero' });
                }
              }
              return out;
            }
            if (fam === 'quadratic_standard' && isFinite(params.a) && isFinite(params.b) && isFinite(params.c) && Math.abs(params.a) > 1e-7) {
              var vx = -params.b / (2 * params.a);
              var vy = params.a * vx * vx + params.b * vx + params.c;
              out.push({ x: vx, y: vy, label: '顶点 (' + formatNum(vx, 2) + ', ' + formatNum(vy, 2) + ')', kind: 'extremum' });
              var delta = params.b * params.b - 4 * params.a * params.c;
              if (delta > 1e-7) {
                var sq = Math.sqrt(delta);
                var x1 = (-params.b - sq) / (2 * params.a);
                var x2 = (-params.b + sq) / (2 * params.a);
                out.push({ x: x1, y: 0, label: '零点 (' + formatNum(x1, 2) + ', 0)', kind: 'zero' });
                out.push({ x: x2, y: 0, label: '零点 (' + formatNum(x2, 2) + ', 0)', kind: 'zero' });
              }
              return out;
            }
            if (fam === 'linear' && isFinite(params.k) && isFinite(params.b)) {
              out.push({ x: 0, y: params.b, label: '纵截距 (0, ' + formatNum(params.b, 2) + ')', kind: 'intercept' });
              if (Math.abs(params.k) > 1e-7) {
                var xz = -params.b / params.k;
                out.push({ x: xz, y: 0, label: '零点 (' + formatNum(xz, 2) + ', 0)', kind: 'zero' });
              }
              return out;
            }
            if (fam === 'reciprocal' && isFinite(params.h) && isFinite(params.c)) {
              out.push({ x: params.h, y: params.c, label: '对称中心 (' + formatNum(params.h, 2) + ', ' + formatNum(params.c, 2) + ')', kind: 'center' });
              return out;
            }
            if (fam === 'logarithmic' && isFinite(params.h) && isFinite(params.k)) {
              out.push({ x: params.h + 1, y: params.k, label: '定点 (' + formatNum(params.h + 1, 2) + ', ' + formatNum(params.k, 2) + ')', kind: 'key' });
              return out;
            }
            if (fam === 'exponential' && isFinite(params.a) && isFinite(params.k)) {
              var hx = isFinite(params.h) ? params.h : 0;
              out.push({ x: hx, y: params.a + params.k, label: '定点 (' + formatNum(hx, 2) + ', ' + formatNum(params.a + params.k, 2) + ')', kind: 'key' });
              return out;
            }
            if ((fam === 'abs' || fam === 'sqrt') && isFinite(params.h) && isFinite(params.k)) {
              out.push({ x: params.h, y: params.k, label: '顶点 (' + formatNum(params.h, 2) + ', ' + formatNum(params.k, 2) + ')', kind: 'extremum' });
              return out;
            }
            return Array.isArray(spec.keyPoints) ? spec.keyPoints : [];
          }

          function computeDynamicAsymptotes(spec, curveStates) {
            var annotations = [];
            var seen = {};
            function addOnce(axis, val, text) {
              // 过滤与坐标轴重合的 x = 0 / y = 0 渐近线，避免叠在刻度上产生裁切与杂乱
              if (typeof val !== 'number' || !isFinite(val) || Math.abs(val) <= 1e-6) return;
              var key = axis + ':' + Number(val.toFixed(3));
              if (seen[key]) return;
              seen[key] = 1;
              var cleanText = formatSVGAnnotationText(text || ((axis === 'y' ? 'y = ' : 'x = ') + formatNum(val, 2)));
              if (axis === 'x') annotations.push({ x: val, text: cleanText });
              else annotations.push({ y: val, text: cleanText });
            }

            var primaryScope = makeEvalScope(curveStates.length ? curveStates[0].params : {});
            if (Array.isArray(spec.asymptotes)) {
              for (var i = 0; i < spec.asymptotes.length; i++) {
                var a = spec.asymptotes[i];
                var v = a.valueExpr ? evalMathExpr(a.valueExpr, primaryScope) : a.value;
                if (typeof v === 'number' && isFinite(v)) {
                  addOnce(a.axis === 'y' ? 'y' : 'x', v, a.label || ((a.axis === 'y' ? 'y = ' : 'x = ') + formatNum(v, 2)));
                }
              }
            }
            for (var c = 0; c < curveStates.length; c++) {
              var st = curveStates[c];
              var fam = st.family || '';
              var p = st.params || {};
              var sc = makeEvalScope(p);
              var pole = detectSimplePole(st.expr, fam, sc);
              if (isFinite(pole)) {
                addOnce('x', pole, 'x = ' + formatNum(pole, 2));
                if (fam === 'reciprocal' && isFinite(p.c)) {
                  addOnce('y', p.c, 'y = ' + formatNum(p.c, 2));
                }
              } else if (fam === 'logarithmic' && isFinite(p.h)) {
                addOnce('x', p.h, 'x = ' + formatNum(p.h, 2));
              } else if (fam === 'exponential' && isFinite(p.k) && curveStates.length === 1) {
                addOnce('y', p.k, 'y = ' + formatNum(p.k, 2));
              } else if (fam === 'quadratic_vertex' && isFinite(p.h) && curveStates.length === 1) {
                addOnce('x', p.h, 'x = ' + formatNum(p.h, 2));
              } else if (fam === 'quadratic_standard' && isFinite(p.a) && isFinite(p.b) && Math.abs(p.a) > 1e-7 && curveStates.length === 1) {
                var symX = -p.b / (2 * p.a);
                addOnce('x', symX, 'x = ' + formatNum(symX, 2));
              }
            }
            return annotations;
          }

          function mount(config) {
            var spec = config.spec || {};
            var stage = config.stage;
            var svgWrap = config.svgWrap || null;
            var shell = config.shell || (stage ? stage.parentElement : null);
            var legendEl = config.legendEl || null;
            var toolbarEl = config.toolbarEl || null;
            var kpContainer = config.kpContainer || null;
            var watermarkEl = config.watermarkEl || null;
            var drawerHost = config.drawerHost || null;
            var isStandalone = !!config.isStandalone;

            var initialXDomain = (Array.isArray(spec.xDomain) && spec.xDomain.length === 2) ? spec.xDomain.slice() : [-6, 6];
            var initialYDomain = (Array.isArray(spec.yDomain) && spec.yDomain.length === 2) ? spec.yDomain.slice() : [-6, 6];

            // 为每条曲线建立独立参数状态（支持多曲线点击图例独立调参，单曲线完全兼容顶层 parameters）
            var rawCurves = Array.isArray(spec.curves) ? spec.curves : [];
            var topParams = Array.isArray(spec.parameters) ? spec.parameters : [];
            var curveStates = [];
            var sharedTopParamsMode = rawCurves.length > 1 && topParams.length > 0 && rawCurves.every(function (c) {
              return !Array.isArray(c.parameters) || c.parameters.length === 0;
            });

            for (var ci = 0; ci < rawCurves.length; ci++) {
              var cObj = rawCurves[ci];
              var cParamsDef = (Array.isArray(cObj.parameters) && cObj.parameters.length > 0)
                ? cObj.parameters
                : (ci === 0 || sharedTopParamsMode ? topParams : []);
              var cParamNames = cParamsDef.map(function (p) { return p.name; });
              var cParams = {};
              for (var pi = 0; pi < cParamsDef.length; pi++) {
                cParams[cParamsDef[pi].name] = Number(cParamsDef[pi].value);
              }
              if (config.initialParamValues && typeof config.initialParamValues === 'object') {
                for (var pj = 0; pj < cParamsDef.length; pj++) {
                  var pn = cParamsDef[pj].name;
                  var scopedVal = config.initialParamValues['c' + ci + '.' + pn];
                  var flatVal = (ci === 0 || sharedTopParamsMode) ? config.initialParamValues[pn] : undefined;
                  var candidateVal = typeof scopedVal === 'number' ? scopedVal : flatVal;
                  if (typeof candidateVal === 'number' && isFinite(candidateVal)) {
                    cParams[pn] = Math.min(Math.max(candidateVal, cParamsDef[pj].min), cParamsDef[pj].max);
                  }
                }
              }
              var cExpr = sanitizePlotFn(cObj.parametricFn || cObj.fn, cParamNames);
              curveStates.push({
                index: ci,
                curve: cObj,
                color: cObj.color || CURVE_PALETTE[ci % CURVE_PALETTE.length],
                family: cObj.family || (ci === 0 ? (spec.family || '') : ''),
                expr: cExpr,
                paramsDef: cParamsDef,
                params: cParams,
                branchKind: 'continuous',
                branchDatums: []
              });
            }

            // 纯 SVG 参数模式（无曲线但有顶层 parameters）
            var svgOnlyParamsDef = (!curveStates.length && topParams.length > 0) ? topParams : [];
            var svgOnlyParams = {};
            for (var si = 0; si < svgOnlyParamsDef.length; si++) {
              svgOnlyParams[svgOnlyParamsDef[si].name] = Number(svgOnlyParamsDef[si].value);
            }

            var activeCurveIndex = 0;
            // 默认全场景锁定（无论浮卡还是单放卡片，绝不劫持手指滑动甩飞坐标系！）
            var isLocked = true;
            var isResizing = false;
            var drawerOpen = !isStandalone;
            var chartInstance = null;
            var scatterDatum = null;
            var lastW = 0;
            var lastH = 0;
            var selectedParamIndex = 0;
            var isPlaying = false;
            var playDir = 1;
            var animRafId = 0;
            var lastAnimTs = 0;
            var paramEmitTimer = 0;

            var legendChipRefs = [];
            var legendLabelRefs = [];
            var sliderRefs = {};
            var valRefs = {};
            var rowRefs = [];
            var liveFormulaEl = null;
            var playBtnEl = null;
            var lockBtnEl = null;
            var probeGroup = null;

            function activeState() {
              return curveStates.length ? curveStates[activeCurveIndex] : null;
            }

            function activeParamsDef() {
              var st = activeState();
              return st ? st.paramsDef : svgOnlyParamsDef;
            }

            function activeParamsDict() {
              var st = activeState();
              return st ? st.params : svgOnlyParams;
            }

            function collectAllParamValues() {
              if (!curveStates.length) return Object.assign({}, svgOnlyParams);
              if (curveStates.length === 1 || sharedTopParamsMode) {
                return Object.assign({}, curveStates[0].params);
              }
              var merged = {};
              var act = activeState();
              if (act) {
                var aKeys = Object.keys(act.params);
                for (var ak = 0; ak < aKeys.length; ak++) {
                  merged[aKeys[ak]] = act.params[aKeys[ak]];
                }
              }
              for (var i = 0; i < curveStates.length; i++) {
                var p = curveStates[i].params;
                var keys = Object.keys(p);
                for (var k = 0; k < keys.length; k++) {
                  merged['c' + i + '.' + keys[k]] = p[keys[k]];
                }
              }
              return merged;
            }

            function computeSafeStageWidth(explicitW) {
              var docW = (document.documentElement && document.documentElement.clientWidth) || window.innerWidth || 330;
              var maxSafe = Math.max(Math.round(docW - (isStandalone ? 12 : 32)), 180);
              var fallbackW = Math.min(308, maxSafe);
              var rawW = (typeof explicitW === 'number' && explicitW > 0)
                ? explicitW
                : ((stage && stage.clientWidth > 0) ? stage.clientWidth : fallbackW);
              return Math.max(Math.min(Math.round(rawW), maxSafe), 180);
            }

            function computeSafeStageHeight(explicitH) {
              var fallbackH = isStandalone ? 220 : 192;
              var rawH = (typeof explicitH === 'number' && explicitH > 0)
                ? explicitH
                : ((stage && stage.clientHeight > 0) ? stage.clientHeight : fallbackH);
              return Math.max(Math.round(rawH), isStandalone ? 120 : 176);
            }

            function showFallback(reason) {
              if (!stage) return;
              stage.classList.add('is-fallback');
              stage.textContent = '函数绘制回退：' + (reason || '表达式暂不支持或离线绘图库未加载');
            }

            function syncKeyPointChips(points) {
              if (!kpContainer) return;
              if (!Array.isArray(points) || !points.length) {
                kpContainer.replaceChildren();
                return;
              }
              var frag = document.createDocumentFragment();
              for (var idx = 0; idx < points.length; idx++) {
                var pt = points[idx];
                var chip = document.createElement('span');
                chip.className = 'kp-chip';
                var labelText = pt.label || ('(' + formatNum(pt.x, 2) + ', ' + formatNum(pt.y, 2) + ')');
                renderMixedMathToElement(chip, labelText);
                frag.appendChild(chip);
              }
              kpContainer.replaceChildren(frag);
            }

            function emitParamState() {
              if (paramEmitTimer) return;
              paramEmitTimer = window.setTimeout(function () {
                paramEmitTimer = 0;
                postBridgeMessage({ action: 'paramStateChanged', values: collectAllParamValues() });
              }, 55);
            }

            function emitDrawerLayout() {
              if (!isStandalone || !drawerHost) return;
              var h = drawerOpen ? Math.round(drawerHost.getBoundingClientRect().height || 0) : 0;
              var r = drawerOpen ? drawerHost.getBoundingClientRect() : { left: 0, top: 0, width: 0, height: 0 };
              postBridgeMessage({
                action: 'drawerLayoutChanged',
                isOpen: drawerOpen,
                drawerHeight: h,
                rect: { x: Math.round(r.left), y: Math.round(r.top), width: Math.round(r.width), height: Math.round(r.height) }
              });
            }

            function updateFormulaViews() {
              var st = activeState();
              var tex;
              if (st) {
                tex = formatCurveFormulaLatex(st.curve, st.family, st.params);
              } else {
                var parts = svgOnlyParamsDef.map(function (pm) {
                  var val = isFinite(svgOnlyParams[pm.name]) ? svgOnlyParams[pm.name] : pm.value;
                  return (pm.label || pm.name) + ' = ' + formatPlainAsciiNum(val, 2) + (pm.unit || '');
                });
                tex = parts.join(',\\; ');
              }
              if (liveFormulaEl) renderTexToElement(liveFormulaEl, tex, false);
              if (watermarkEl) renderTexToElement(watermarkEl, tex, false);
              if (st && legendLabelRefs[st.index]) {
                renderTexToElement(legendLabelRefs[st.index], tex, false);
              }
            }

            function syncLockButtonUI() {
              if (!lockBtnEl) return;
              lockBtnEl.classList.toggle('is-active', !isLocked);
              var labelSpan = document.createElement('span');
              labelSpan.textContent = isLocked ? '自由缩放' : '已解锁';
              lockBtnEl.replaceChildren(createLockIconSVG(isLocked), labelSpan);
            }

            function syncInteractionLock() {
              if (shell) {
                shell.classList.toggle('is-unlocked', !isLocked);
              }
              syncLockButtonUI();
              if (!stage) return;
              var zoomLayer = stage.querySelector('.zoom-and-drag');
              if (zoomLayer) {
                zoomLayer.style.pointerEvents = isLocked ? 'none' : 'all';
              }
              if (chartInstance && chartInstance.options) {
                chartInstance.options.disableZoom = isLocked;
              }
            }

            function ensureProbeOverlay() {
              if (!stage || !chartInstance || !activeState()) return;
              var svg = stage.querySelector('svg');
              if (!svg) return;
              var canvas = svg.querySelector('.canvas') || svg;
              var existing = canvas.querySelector('g.ib-probe');
              if (existing) {
                probeGroup = existing;
                return;
              }
              var ns = 'http://www.w3.org/2000/svg';
              var g = document.createElementNS(ns, 'g');
              g.setAttribute('class', 'ib-probe');
              g.style.display = 'none';
              var line = document.createElementNS(ns, 'line');
              var dot = document.createElementNS(ns, 'circle');
              dot.setAttribute('r', '4');
              var rect = document.createElementNS(ns, 'rect');
              rect.setAttribute('height', '20');
              var text = document.createElementNS(ns, 'text');
              text.setAttribute('dy', '13.5');
              g.appendChild(line);
              g.appendChild(dot);
              g.appendChild(rect);
              g.appendChild(text);
              canvas.appendChild(g);
              probeGroup = g;
            }

            function bindProbeEvents() {
              if (!stage || !curveStates.length) return;
              function updateProbe(clientX) {
                var st = activeState();
                if (isLocked || !st || !st.expr || !chartInstance || !chartInstance.meta || !chartInstance.meta.xScale || !chartInstance.meta.yScale) {
                  if (probeGroup) probeGroup.style.display = 'none';
                  return;
                }
                ensureProbeOverlay();
                if (!probeGroup) return;
                var svg = stage.querySelector('svg');
                if (!svg) return;
                var rect = svg.getBoundingClientRect();
                var marginLeft = (chartInstance.meta.margin && chartInstance.meta.margin.left) || 30;
                var plotW = chartInstance.meta.width || Math.max(rect.width - 50, 120);
                var plotH = chartInstance.meta.height || Math.max(rect.height - 40, 100);
                var localX = clientX - rect.left - marginLeft;
                if (localX < 0 || localX > plotW) {
                  probeGroup.style.display = 'none';
                  return;
                }
                var xVal = chartInstance.meta.xScale.invert(localX);
                var scope = makeEvalScope(st.params);
                scope.x = xVal;
                var yVal = evalMathExpr(st.expr, scope);
                if (!isFinite(yVal)) {
                  probeGroup.style.display = 'none';
                  return;
                }
                var px = chartInstance.meta.xScale(xVal);
                var py = chartInstance.meta.yScale(yVal);
                if (!isFinite(px) || !isFinite(py) || py < -12 || py > plotH + 12) {
                  probeGroup.style.display = 'none';
                  return;
                }
                var clampedY = Math.min(Math.max(py, 0), plotH);
                var line = probeGroup.childNodes[0];
                var dot = probeGroup.childNodes[1];
                var box = probeGroup.childNodes[2];
                var label = probeGroup.childNodes[3];
                line.setAttribute('x1', String(px));
                line.setAttribute('x2', String(px));
                line.setAttribute('y1', '0');
                line.setAttribute('y2', String(plotH));
                dot.setAttribute('cx', String(px));
                dot.setAttribute('cy', String(clampedY));
                var coordText = '(' + formatNum(xVal, 2) + ', ' + formatNum(yVal, 2) + ')';
                label.textContent = coordText;
                var boxW = Math.max(coordText.length * 6.8 + 12, 68);
                var boxX = (px + boxW + 10 > plotW) ? Math.max(2, px - boxW - 8) : (px + 8);
                var boxY = (clampedY < 26) ? Math.min(plotH - 22, clampedY + 8) : (clampedY - 24);
                box.setAttribute('x', String(boxX));
                box.setAttribute('y', String(boxY));
                box.setAttribute('width', String(boxW));
                label.setAttribute('x', String(boxX + 6));
                label.setAttribute('y', String(boxY));
                probeGroup.style.display = '';
              }
              stage.addEventListener('pointermove', function (ev) { updateProbe(ev.clientX); }, { passive: true });
              stage.addEventListener('pointerleave', function () {
                if (probeGroup) probeGroup.style.display = 'none';
              }, { passive: true });
            }

            function makeUniqueBranchFn(expr, curveIdx, branchIdx) {
              if (curveIdx === 0 && branchIdx === 0) return expr;
              return '(' + expr + ')+0*' + (curveIdx * 16 + branchIdx);
            }

            function buildAllDataSeries(xDomain, yDomain) {
              var series = [];
              for (var i = 0; i < curveStates.length; i++) {
                var st = curveStates[i];
                st.branchDatums = [];
                if (!st.expr) continue;
                var scope = makeEvalScope(st.params);
                var resolved = resolveCurveBranches(st.expr, st.family, scope, xDomain, yDomain, st.curve.range);
                st.branchKind = resolved.kind;
                var shouldOmitRange = (resolved.kind === 'continuous' && !(Array.isArray(st.curve.range) && st.curve.range.length === 2));
                for (var b = 0; b < resolved.ranges.length; b++) {
                  var datum = {
                    fn: makeUniqueBranchFn(st.expr, i, b),
                    scope: Object.assign({}, scope),
                    color: st.color,
                    sampler: 'builtIn',
                    graphType: 'polyline',
                    attr: {
                      'stroke-width': (curveStates.length > 1 && i === activeCurveIndex) ? 2.4 : 1.85
                    }
                  };
                  if (!shouldOmitRange) {
                    datum.range = resolved.ranges[b];
                  }
                  if (st.curve.dashed) {
                    datum.attr['stroke-dasharray'] = '6,4';
                  }
                  st.branchDatums.push(datum);
                  series.push(datum);
                }
              }

              if (Array.isArray(spec.asymptotes)) {
                var baseScope = makeEvalScope(curveStates.length ? curveStates[0].params : {});
                for (var aIdx = 0; aIdx < spec.asymptotes.length; aIdx++) {
                  var asym = spec.asymptotes[aIdx];
                  if (asym.fn) {
                    series.push({
                      fn: sanitizePlotFn(asym.fn, Object.keys(baseScope)),
                      scope: Object.assign({}, baseScope),
                      color: '#94A3B8',
                      sampler: 'builtIn',
                      graphType: 'polyline',
                      attr: { 'stroke-dasharray': '5,5' }
                    });
                  }
                }
              }

              var st0 = activeState();
              var dynPoints = st0
                ? computeDynamicKeyPoints(spec, st0.family, st0.params, st0.expr, xDomain)
                : (Array.isArray(spec.keyPoints) ? spec.keyPoints : []);
              scatterDatum = {
                points: dynPoints.map(function (p) { return [p.x, p.y]; }),
                fnType: 'points',
                graphType: 'scatter',
                color: '#DC2626'
              };
              series.push(scatterDatum);
              return { series: series, dynPoints: dynPoints };
            }

            var inZoomSync = false;

            function syncCurveDatumsForDomains(xDomain, yDomain) {
              var needsRebuild = false;
              for (var i = 0; i < curveStates.length; i++) {
                var st = curveStates[i];
                var scope = makeEvalScope(st.params);
                var resolved = resolveCurveBranches(st.expr, st.family, scope, xDomain, yDomain, st.curve.range);
                st.branchKind = resolved.kind;
                var shouldOmitRange = (resolved.kind === 'continuous' && !(Array.isArray(st.curve.range) && st.curve.range.length === 2));
                if (resolved.ranges.length !== st.branchDatums.length) {
                  needsRebuild = true;
                  break;
                }
                for (var b = 0; b < st.branchDatums.length; b++) {
                  var datum = st.branchDatums[b];
                  if (shouldOmitRange) {
                    delete datum.range;
                  } else {
                    datum.range = resolved.ranges[b];
                  }
                  if (!datum.attr) datum.attr = {};
                  datum.attr['stroke-width'] = (curveStates.length > 1 && i === activeCurveIndex) ? 2.4 : 1.85;
                  if (!datum.scope) {
                    datum.scope = Object.assign({}, scope);
                  } else {
                    var keys = Object.keys(scope);
                    for (var k = 0; k < keys.length; k++) {
                      datum.scope[keys[k]] = scope[keys[k]];
                    }
                  }
                }
              }
              return needsRebuild;
            }

            function handleZoomDomainChange() {
              if (inZoomSync || !chartInstance || !chartInstance.meta || !chartInstance.meta.xScale || !chartInstance.meta.yScale) return;
              var curXDomain = chartInstance.meta.xScale.domain();
              var curYDomain = chartInstance.meta.yScale.domain();
              if (!Array.isArray(curXDomain) || curXDomain.length !== 2 || !Array.isArray(curYDomain) || curYDomain.length !== 2) return;
              inZoomSync = true;
              try {
                var needsRebuild = syncCurveDatumsForDomains(curXDomain, curYDomain);
                if (needsRebuild) {
                  var rebuilt = buildAllDataSeries(curXDomain, curYDomain);
                  chartInstance.options.data = rebuilt.series;
                  chartInstance.options.annotations = computeDynamicAsymptotes(spec, curveStates);
                  chartInstance.build();
                  syncInteractionLock();
                  ensureProbeOverlay();
                }
              } catch (_) {}
              inZoomSync = false;
            }

            function updateDynamicPlotInPlace() {
              var xDomain = (chartInstance && chartInstance.meta && chartInstance.meta.xScale)
                ? chartInstance.meta.xScale.domain()
                : initialXDomain;
              var yDomain = (chartInstance && chartInstance.meta && chartInstance.meta.yScale)
                ? chartInstance.meta.yScale.domain()
                : initialYDomain;

              var needsRebuild = syncCurveDatumsForDomains(xDomain, yDomain);

              var stAct = activeState();
              var dynPoints = stAct
                ? computeDynamicKeyPoints(spec, stAct.family, stAct.params, stAct.expr, xDomain)
                : [];
              if (scatterDatum) {
                scatterDatum.points = dynPoints.map(function (pt) { return [pt.x, pt.y]; });
              }
              if (chartInstance && chartInstance.options) {
                chartInstance.options.annotations = computeDynamicAsymptotes(spec, curveStates);
              }

              if (chartInstance) {
                try {
                  if (needsRebuild) {
                    var rebuilt = buildAllDataSeries(xDomain, yDomain);
                    chartInstance.options.data = rebuilt.series;
                    chartInstance.build();
                  } else if (typeof chartInstance.draw === 'function') {
                    chartInstance.draw();
                  }
                  syncInteractionLock();
                  ensureProbeOverlay();
                } catch (_) {}
              }

              if (svgWrap && Array.isArray(spec.svgParamBindings) && spec.svgParamBindings.length > 0) {
                var svgScope = makeEvalScope(stAct ? stAct.params : svgOnlyParams);
                applySVGBindings(svgWrap, spec.svgParamBindings, svgScope);
              }

              syncKeyPointChips(dynPoints);
              updateFormulaViews();
            }

            function resetView() {
              if (!chartInstance || !chartInstance.options) return;
              chartInstance.options.xAxis = Object.assign({}, chartInstance.options.xAxis, { domain: initialXDomain.slice() });
              chartInstance.options.yAxis = Object.assign({}, chartInstance.options.yAxis, { domain: initialYDomain.slice() });
              // 清空 function-plot zoomBehavior 缓存与 d3-zoom 的 __zoom 状态，彻底防止复位后轻拖甩飞回旧位置
              if (chartInstance.meta && chartInstance.meta.zoomBehavior) {
                chartInstance.meta.zoomBehavior.xScale = null;
                chartInstance.meta.zoomBehavior.yScale = null;
              }
              var dragNode = stage ? stage.querySelector('.zoom-and-drag') : null;
              if (dragNode && dragNode.__zoom) {
                try {
                  dragNode.__zoom = Object.assign(Object.create(Object.getPrototypeOf(dragNode.__zoom)), { k: 1, x: 0, y: 0 });
                } catch (_) {
                  delete dragNode.__zoom;
                }
              }
              var rebuilt = buildAllDataSeries(initialXDomain, initialYDomain);
              chartInstance.options.data = rebuilt.series;
              chartInstance.options.annotations = computeDynamicAsymptotes(spec, curveStates);
              chartInstance.options.disableZoom = isLocked;
              try {
                chartInstance.build();
                syncInteractionLock();
                ensureProbeOverlay();
                syncKeyPointChips(rebuilt.dynPoints);
              } catch (_) {}
              postBridgeMessage({ action: 'viewReset', xDomain: initialXDomain, yDomain: initialYDomain });
            }

            function initChart(width, height) {
              if (!stage || !curveStates.length) return;
              if (typeof window.functionPlot !== 'function') {
                showFallback('离线函数绘图脚本未就绪');
                return;
              }
              var built = buildAllDataSeries(initialXDomain, initialYDomain);
              if (!built.series.length) {
                showFallback('未检测到有效函数表达式');
                return;
              }
              stage.classList.remove('is-fallback');
              try {
                chartInstance = window.functionPlot({
                  target: stage,
                  width: width,
                  height: height,
                  grid: true,
                  disableZoom: isLocked,
                  xAxis: { domain: initialXDomain.slice() },
                  yAxis: { domain: initialYDomain.slice() },
                  data: built.series,
                  annotations: computeDynamicAsymptotes(spec, curveStates)
                });
                if (chartInstance && typeof chartInstance.on === 'function') {
                  chartInstance.on('zoom', handleZoomDomainChange);
                }
                lastW = width;
                lastH = height;
                syncInteractionLock();
                ensureProbeOverlay();
                bindProbeEvents();
                syncKeyPointChips(built.dynPoints);
              } catch (err) {
                showFallback(err && err.message ? err.message : '表达式暂不支持');
              }
            }

            var frameRevision = 0;

            function emitFrameReady(width, height, sourceTag) {
              frameRevision += 1;
              postBridgeMessage({
                action: 'frameReady',
                revision: frameRevision,
                width: width,
                height: height,
                sourceTag: sourceTag || 'plot'
              });
            }

            function commitResize(targetW, targetH) {
              if (!stage || !curveStates.length) {
                // 纯几何卡无函数曲线时不提前丢弃：委托独立几何 resize 或发出稳定尺寸与版本回执
                if (typeof window.__inkBridgeGeometryCommitResize === 'function') {
                  window.__inkBridgeGeometryCommitResize(targetW, targetH);
                  return;
                }
                var fallbackHost = svgWrap || shell || document.body;
                var rect = fallbackHost && fallbackHost.getBoundingClientRect
                  ? fallbackHost.getBoundingClientRect()
                  : { width: 0, height: 0 };
                var fw = Math.max(Math.round((typeof targetW === 'number' && targetW > 0) ? targetW : (rect.width || window.innerWidth || 320)), 120);
                var fh = Math.max(Math.round((typeof targetH === 'number' && targetH > 0) ? targetH : (rect.height || window.innerHeight || 220)), 120);
                window.requestAnimationFrame(function () {
                  window.requestAnimationFrame(function () {
                    postBridgeMessage({ action: 'resizeSettled', width: fw, height: fh, revision: frameRevision });
                    emitFrameReady(fw, fh, 'nonCurveResize');
                  });
                });
                return;
              }
              var w = computeSafeStageWidth(targetW);
              var h = computeSafeStageHeight(targetH);
              if (!chartInstance) {
                initChart(w, h);
              } else if (Math.abs(w - lastW) >= 2 || Math.abs(h - lastH) >= 2) {
                lastW = w;
                lastH = h;
                chartInstance.options.width = w;
                chartInstance.options.height = h;
                chartInstance.options.disableZoom = isLocked;
                try {
                  // 原地 D3 merge 尺寸更新：严禁清空 stage DOM，保留当前坐标域与参数值
                  chartInstance.build();
                  syncInteractionLock();
                  ensureProbeOverlay();
                } catch (_) {}
              }
              window.requestAnimationFrame(function () {
                window.requestAnimationFrame(function () {
                  postBridgeMessage({ action: 'resizeSettled', width: w, height: h, revision: frameRevision });
                  emitFrameReady(w, h, 'resize');
                });
              });
            }

            function stopAnimation() {
              isPlaying = false;
              if (animRafId) {
                window.cancelAnimationFrame(animRafId);
                animRafId = 0;
              }
              if (playBtnEl) {
                playBtnEl.classList.remove('is-active');
                playBtnEl.replaceChildren(createPlayIconSVG(false));
              }
            }

            function startAnimation() {
              var pDef = activeParamsDef();
              var pDict = activeParamsDict();
              if (!pDef.length) return;
              isPlaying = true;
              lastAnimTs = 0;
              if (playBtnEl) {
                playBtnEl.classList.add('is-active');
                playBtnEl.replaceChildren(createPlayIconSVG(true));
              }
              function tick(ts) {
                if (!isPlaying) return;
                if (document.hidden) { stopAnimation(); return; }
                if (!lastAnimTs) lastAnimTs = ts;
                var dt = Math.min((ts - lastAnimTs) / 1000, 0.05);
                lastAnimTs = ts;
                var curDefs = activeParamsDef();
                var curDict = activeParamsDict();
                var def = curDefs[selectedParamIndex] || curDefs[0];
                if (!def) { stopAnimation(); return; }
                var span = Math.max(def.max - def.min, 0.5);
                var speed = span / 4.2;
                var next = curDict[def.name] + playDir * speed * dt;
                if (next >= def.max) { next = def.max; playDir = -1; }
                else if (next <= def.min) { next = def.min; playDir = 1; }
                curDict[def.name] = next;
                if (sharedTopParamsMode) {
                  for (var ci = 0; ci < curveStates.length; ci++) {
                    curveStates[ci].params[def.name] = next;
                  }
                }
                if (sliderRefs[def.name]) sliderRefs[def.name].value = String(next);
                if (valRefs[def.name]) valRefs[def.name].textContent = formatNum(next, 2) + (def.unit || '');
                updateDynamicPlotInPlace();
                emitParamState();
                animRafId = window.requestAnimationFrame(tick);
              }
              animRafId = window.requestAnimationFrame(tick);
            }

            function buildLegendAndToolbar() {
              if (legendEl && curveStates.length > 0) {
                legendChipRefs = [];
                legendLabelRefs = [];
                var frag = document.createDocumentFragment();
                curveStates.forEach(function (st, idx) {
                  var chip = document.createElement('button');
                  chip.type = 'button';
                  chip.className = 'ib-legend-chip' + (idx === activeCurveIndex ? ' is-active' : '');
                  chip.setAttribute('data-curve-index', String(idx));
                  var dot = document.createElement('span');
                  dot.className = 'ib-legend-dot';
                  dot.style.background = st.color;
                  var lbl = document.createElement('span');
                  lbl.className = 'ib-legend-label';
                  var tex = formatCurveFormulaLatex(st.curve, st.family, st.params);
                  renderTexToElement(lbl, tex, false);
                  chip.appendChild(dot);
                  chip.appendChild(lbl);
                  chip.addEventListener('click', function () {
                    selectCurve(idx);
                  });
                  legendChipRefs.push(chip);
                  legendLabelRefs.push(lbl);
                  frag.appendChild(chip);
                });
                legendEl.replaceChildren(frag);
              }

              if (toolbarEl && !isStandalone && curveStates.length > 0) {
                lockBtnEl = document.createElement('button');
                lockBtnEl.type = 'button';
                lockBtnEl.className = 'ib-mini-btn';
                lockBtnEl.title = '切换自由缩放与锁定滚动';
                lockBtnEl.addEventListener('click', function () {
                  window.__inkBridgePlotSetLocked(!isLocked);
                });

                var resetViewBtn = document.createElement('button');
                resetViewBtn.type = 'button';
                resetViewBtn.className = 'ib-mini-btn';
                resetViewBtn.title = '复位视图';
                var rvLabel = document.createElement('span');
                rvLabel.textContent = '复位视图';
                resetViewBtn.appendChild(createResetViewIconSVG());
                resetViewBtn.appendChild(rvLabel);
                resetViewBtn.addEventListener('click', function () {
                  resetView();
                });

                toolbarEl.replaceChildren(lockBtnEl, resetViewBtn);
                syncLockButtonUI();
              }
            }

            function buildParameterControls() {
              var paramsDef = activeParamsDef();
              var currentParams = activeParamsDict();
              sliderRefs = {};
              valRefs = {};
              rowRefs = [];
              selectedParamIndex = 0;

              if (!drawerHost || !paramsDef.length) {
                if (drawerHost) drawerHost.replaceChildren();
                return;
              }

              var head = document.createElement('div');
              head.className = 'ib-param-head';
              liveFormulaEl = document.createElement('div');
              liveFormulaEl.className = 'ib-live-formula';
              head.appendChild(liveFormulaEl);

              var tools = document.createElement('div');
              tools.className = 'ib-param-tools';

              playBtnEl = document.createElement('button');
              playBtnEl.type = 'button';
              playBtnEl.className = 'ib-icon-btn';
              playBtnEl.title = '扫参动画';
              playBtnEl.setAttribute('aria-label', '扫参动画');
              playBtnEl.appendChild(createPlayIconSVG(false));
              playBtnEl.addEventListener('click', function () {
                if (isPlaying) stopAnimation();
                else startAnimation();
              });
              tools.appendChild(playBtnEl);

              var resetBtn = document.createElement('button');
              resetBtn.type = 'button';
              resetBtn.className = 'ib-icon-btn';
              resetBtn.title = '重置参数';
              resetBtn.setAttribute('aria-label', '重置参数');
              resetBtn.appendChild(createResetIconSVG());
              resetBtn.addEventListener('click', function () {
                stopAnimation();
                var defs = activeParamsDef();
                var dict = activeParamsDict();
                for (var r = 0; r < defs.length; r++) {
                  var pd = defs[r];
                  dict[pd.name] = pd.defaultValue;
                  if (sharedTopParamsMode) {
                    for (var ci = 0; ci < curveStates.length; ci++) {
                      curveStates[ci].params[pd.name] = pd.defaultValue;
                    }
                  }
                  if (sliderRefs[pd.name]) sliderRefs[pd.name].value = String(pd.defaultValue);
                  if (valRefs[pd.name]) valRefs[pd.name].textContent = formatNum(pd.defaultValue, 2) + (pd.unit || '');
                }
                updateDynamicPlotInPlace();
                emitParamState();
              });
              tools.appendChild(resetBtn);

              if (isStandalone && curveStates.length > 0) {
                var rvIconBtn = document.createElement('button');
                rvIconBtn.type = 'button';
                rvIconBtn.className = 'ib-icon-btn';
                rvIconBtn.title = '复位视图';
                rvIconBtn.setAttribute('aria-label', '复位视图');
                rvIconBtn.appendChild(createResetViewIconSVG());
                rvIconBtn.addEventListener('click', function () {
                  resetView();
                });
                tools.appendChild(rvIconBtn);
              }
              head.appendChild(tools);

              var rowsWrap = document.createElement('div');
              rowsWrap.className = 'ib-param-rows';

              paramsDef.forEach(function (pd, index) {
                var row = document.createElement('div');
                row.className = 'ib-param-row' + (index === 0 ? ' is-selected' : '');
                row.addEventListener('click', function () {
                  selectedParamIndex = index;
                  for (var rr = 0; rr < rowRefs.length; rr++) {
                    rowRefs[rr].classList.toggle('is-selected', rr === index);
                  }
                });
                rowRefs.push(row);

                var labelWrap = document.createElement('span');
                labelWrap.className = 'ib-param-label';
                var symSpan = document.createElement('span');
                renderTexToElement(symSpan, stripOuterMathDelimiters(pd.label || pd.name), false);
                labelWrap.appendChild(symSpan);
                if (pd.description) {
                  var descSpan = document.createElement('span');
                  descSpan.className = 'ib-param-desc';
                  renderMixedMathToElement(descSpan, pd.description);
                  labelWrap.appendChild(descSpan);
                }

                var slider = document.createElement('input');
                slider.type = 'range';
                slider.className = 'ib-param-slider';
                slider.min = String(pd.min);
                slider.max = String(pd.max);
                slider.step = String(pd.step || 0.25);
                slider.value = String(currentParams[pd.name]);
                slider.addEventListener('input', function () {
                  stopAnimation();
                  selectedParamIndex = index;
                  for (var rr = 0; rr < rowRefs.length; rr++) {
                    rowRefs[rr].classList.toggle('is-selected', rr === index);
                  }
                  var nextVal = parseFloat(slider.value);
                  if (isFinite(nextVal)) {
                    currentParams[pd.name] = nextVal;
                    if (sharedTopParamsMode) {
                      for (var ci = 0; ci < curveStates.length; ci++) {
                        curveStates[ci].params[pd.name] = nextVal;
                      }
                    }
                    valSpan.textContent = formatNum(nextVal, 2) + (pd.unit || '');
                    updateDynamicPlotInPlace();
                    emitParamState();
                  }
                });
                sliderRefs[pd.name] = slider;

                var valSpan = document.createElement('span');
                valSpan.className = 'ib-param-val';
                valSpan.textContent = formatNum(currentParams[pd.name], 2) + (pd.unit || '');
                valRefs[pd.name] = valSpan;

                row.appendChild(labelWrap);
                row.appendChild(slider);
                row.appendChild(valSpan);
                rowsWrap.appendChild(row);
              });

              drawerHost.replaceChildren(head, rowsWrap);
              if (isStandalone && !drawerOpen) {
                drawerHost.classList.add('is-collapsed');
              }
              updateFormulaViews();
            }

            function selectCurve(index) {
              if (!curveStates.length) return;
              var clampedIdx = Math.min(Math.max(Number(index) || 0, 0), curveStates.length - 1);
              if (clampedIdx === activeCurveIndex && rowRefs.length > 0) return;
              stopAnimation();
              activeCurveIndex = clampedIdx;
              for (var i = 0; i < legendChipRefs.length; i++) {
                legendChipRefs[i].classList.toggle('is-active', i === activeCurveIndex);
              }
              buildParameterControls();
              updateDynamicPlotInPlace();
              if (!isStandalone) emitContentHeight();
              if (isStandalone && drawerOpen) emitDrawerLayout();
            }

            buildLegendAndToolbar();
            buildParameterControls();
            updateFormulaViews();

            if (stage && curveStates.length > 0) {
              initChart(computeSafeStageWidth(), computeSafeStageHeight());

              if (typeof window.ResizeObserver === 'function') {
                var ro = new window.ResizeObserver(function () {
                  if (isResizing) return;
                  window.requestAnimationFrame(function () {
                    if (!isResizing) commitResize(stage.clientWidth, stage.clientHeight);
                  });
                });
                ro.observe(stage);
              }
              window.addEventListener('resize', function () {
                if (!isResizing) commitResize(stage.clientWidth, stage.clientHeight);
              }, { passive: true });
            }

            if (svgWrap && Array.isArray(spec.svgParamBindings) && spec.svgParamBindings.length > 0) {
              var initScope = makeEvalScope(activeParamsDict());
              applySVGBindings(svgWrap, spec.svgParamBindings, initScope);
            }

            document.addEventListener('visibilitychange', function () {
              if (document.hidden) stopAnimation();
            });

            // 统一原生桥接 API（零白屏三段式缩放 / 调参抽屉 / 多曲线切参 / 复位视图）
            window.__inkBridgePlotSetResizing = function (flag) {
              isResizing = !!flag;
            };
            window.__inkBridgePlotCommitResize = function (w, h) {
              isResizing = false;
              commitResize(w, h);
            };
            window.__inkBridgePlotSetLocked = function (locked) {
              isLocked = !!locked;
              syncInteractionLock();
              if (isLocked && probeGroup) probeGroup.style.display = 'none';
            };
            window.__inkBridgePlotResetView = function () {
              resetView();
            };
            window.__inkBridgePlotSelectCurve = function (index) {
              selectCurve(index);
            };
            window.__inkBridgePlotToggleParams = function (forceOpen) {
              var hasAnyParams = activeParamsDef().length > 0;
              if (!isStandalone || !drawerHost || !hasAnyParams) {
                emitDrawerLayout();
                return false;
              }
              drawerOpen = (typeof forceOpen === 'boolean') ? forceOpen : !drawerOpen;
              drawerHost.classList.toggle('is-collapsed', !drawerOpen);
              emitDrawerLayout();
              return drawerOpen;
            };
            window.__inkBridgePlotSetParams = function (dict) {
              if (!dict || typeof dict !== 'object') return;
              stopAnimation();
              if (curveStates.length > 0) {
                for (var ci = 0; ci < curveStates.length; ci++) {
                  var st = curveStates[ci];
                  for (var pi = 0; pi < st.paramsDef.length; pi++) {
                    var pd = st.paramsDef[pi];
                    var scopedKey = 'c' + ci + '.' + pd.name;
                    var rawV = (typeof dict[scopedKey] === 'number')
                      ? dict[scopedKey]
                      : ((ci === activeCurveIndex || sharedTopParamsMode) ? dict[pd.name] : undefined);
                    if (typeof rawV === 'number' && isFinite(rawV)) {
                      var clamped = Math.min(Math.max(rawV, pd.min), pd.max);
                      st.params[pd.name] = clamped;
                      if (ci === activeCurveIndex) {
                        if (sliderRefs[pd.name]) sliderRefs[pd.name].value = String(clamped);
                        if (valRefs[pd.name]) valRefs[pd.name].textContent = formatNum(clamped, 2) + (pd.unit || '');
                      }
                    }
                  }
                }
              } else {
                for (var si = 0; si < svgOnlyParamsDef.length; si++) {
                  var spd = svgOnlyParamsDef[si];
                  if (typeof dict[spd.name] === 'number' && isFinite(dict[spd.name])) {
                    var sclamped = Math.min(Math.max(dict[spd.name], spd.min), spd.max);
                    svgOnlyParams[spd.name] = sclamped;
                    if (sliderRefs[spd.name]) sliderRefs[spd.name].value = String(sclamped);
                    if (valRefs[spd.name]) valRefs[spd.name].textContent = formatNum(sclamped, 2) + (spd.unit || '');
                  }
                }
              }
              updateDynamicPlotInPlace();
              emitParamState();
            };
            window.__inkBridgePlotGetParams = function () {
              return collectAllParamValues();
            };
            window.__inkBridgePlotInspect = function () {
              return {
                isLocked: isLocked,
                activeCurveIndex: activeCurveIndex,
                xDomain: chartInstance && chartInstance.options && chartInstance.options.xAxis ? chartInstance.options.xAxis.domain : initialXDomain,
                yDomain: chartInstance && chartInstance.options && chartInstance.options.yAxis ? chartInstance.options.yAxis.domain : initialYDomain,
                curveBranches: curveStates.map(function (st) {
                  return {
                    family: st.family,
                    kind: st.branchKind,
                    branchCount: st.branchDatums.length,
                    fns: st.branchDatums.map(function (d) { return d.fn; }),
                    ranges: st.branchDatums.map(function (d) { return d.range || null; })
                  };
                }),
                params: collectAllParamValues()
              };
            };

            if (!isStandalone) {
              emitContentHeight();
            }

            return {
              getParams: collectAllParamValues,
              setParams: window.__inkBridgePlotSetParams,
              selectCurve: selectCurve,
              resetView: resetView,
              commitResize: commitResize
            };
          }

          return {
            mount: mount,
            sanitizePlotFn: sanitizePlotFn,
            evalMathExpr: evalMathExpr,
            resolveCurveBranches: resolveCurveBranches,
            stripOuterMathDelimiters: stripOuterMathDelimiters,
            formatSVGAnnotationText: formatSVGAnnotationText,
            renderMixedMathToElement: renderMixedMathToElement,
            computeDynamicAsymptotes: computeDynamicAsymptotes,
            postBridgeMessage: postBridgeMessage,
            emitContentHeight: emitContentHeight
          };
        })();
        """#
    }
}
