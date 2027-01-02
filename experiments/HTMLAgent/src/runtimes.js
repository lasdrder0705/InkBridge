import { unzlibSync } from 'fflate';

// 离线内置运行时表。打包时由 scripts/bundle.mjs 注入压缩后的 base64 负载；
// 在 Node 单元测试环境下直接按需读取本地 node_modules 与 ../../vendor 文件。
const utf8 = new TextDecoder('utf-8');
const cache = new Map();

function decodeBase64(b64) {
  if (typeof Buffer !== 'undefined') return new Uint8Array(Buffer.from(b64, 'base64'));
  const bin = atob(b64);
  const out = new Uint8Array(bin.length);
  for (let i = 0; i < bin.length; i++) out[i] = bin.charCodeAt(i);
  return out;
}

function embeddedMap() {
  return globalThis.__INK_EMBEDDED_RUNTIMES__ || null;
}

// Node 环境按需懒加载，避免浏览端 esbuild 打包进 node:fs。
let nodeLoader = null;
function loadFromNodeDisk(key) {
  if (typeof process === 'undefined' || !process.versions?.node) return null;
  if (!nodeLoader) {
    try {
      const getMod = typeof process.getBuiltinModule === 'function' ? process.getBuiltinModule.bind(process) : null;
      const req = getMod || Function('return typeof require === "function" ? require : null')();
      if (req) {
        const fs = req('node:fs');
        const path = req('node:path');
        nodeLoader = { fs, path };
      }
    } catch {}
  }
  if (!nodeLoader) return null;
  const { fs, path } = nodeLoader;
  const cwd = process.cwd();
  const baseDir = fs.existsSync(path.join(cwd, 'experiments/HTMLAgent/package.json'))
    ? path.join(cwd, 'experiments/HTMLAgent')
    : cwd;
  const repoRoot = path.resolve(baseDir, '../..');
  const paths = {
    react: path.join(baseDir, 'node_modules/react/umd/react.production.min.js'),
    'react-dom': path.join(baseDir, 'node_modules/react-dom/umd/react-dom.production.min.js'),
    vue: path.join(baseDir, 'node_modules/vue/dist/vue.global.prod.js'),
    katex: path.join(repoRoot, 'vendor/katex/katex.min.js'),
    'katex-css': path.join(repoRoot, 'vendor/katex/katex.min.css'),
    'function-plot': path.join(repoRoot, 'vendor/function-plot/function-plot.js')
  };
  const target = paths[key];
  if (!target || !fs.existsSync(target)) return null;
  return fs.readFileSync(target, 'utf8');
}

export const AUTO_MATH_CSS = `.m-sup,.m-sub{position:relative;line-height:0;font-size:.74em}
.m-frac{display:inline-flex;flex-direction:column;align-items:center;vertical-align:middle;transform:translateY(-0.07em);font-size:.84em;line-height:1.06;margin:0 .14em}
.m-frac>span:first-child{border-bottom:1.1px solid currentColor;padding:0 .2em .06em}
.m-frac>span:last-child{padding:.06em .2em 0}
.ink-math-block{display:block;text-align:center;margin:.6em 0;overflow-x:auto}
.ink-math-inline{display:inline}.m-ul{display:inline-block;border-bottom:1.1px solid currentColor;line-height:1.15;padding-bottom:.05em;vertical-align:baseline}.m-ol{display:inline-block;border-top:1.1px solid currentColor;line-height:1.15;padding-top:.05em;vertical-align:baseline}.m-space{display:inline-block}
.katex-display{overflow-x:auto;overflow-y:hidden;padding:.15em 0}`;

// 轻量、幂等、100% 离线的 InkBridge Auto-Math 运行时（window.InkBridgeMath）。
// 以真实 JS 函数编写再序列化，彻底避免多层反斜杠转义错误；不引用任何外部闭包变量。
function __inkBridgeMathRuntime() {
  if (typeof window === 'undefined' || (window.InkBridgeMath && window.InkBridgeMath.__v === 1)) return;

  var SKIP_TAGS = {
    SCRIPT: 1, STYLE: 1, NOSCRIPT: 1, TEMPLATE: 1, TEXTAREA: 1, INPUT: 1, SELECT: 1, OPTION: 1,
    CODE: 1, PRE: 1, KBD: 1, SAMP: 1, SVG: 1, MATH: 1, IFRAME: 1, CANVAS: 1, TITLE: 1
  };
  var SKIP_SEL = '.katex,.katex-html,.katex-mathml,.katex-error,.katex-fallback,.MathJax,mjx-container,math,code,pre,kbd,samp,script,style,noscript,template,textarea,input,select,svg,[data-no-math],[contenteditable]:not([contenteditable="false"])';
  var COUNTER_SEL = '.page-num,.pagination,.counter,.step-indicator,[data-page-counter]';

  var LATEX_CMDS = 'd?frac|tfrac|sqrt|vec|overline|underline|hspace|widehat|widetilde|hat|bar|dot|ddot|sum|prod|int|iint|oint|lim|log|ln|lg|sin|cos|tan|cot|sec|csc|arcsin|arccos|arctan|alpha|beta|gamma|delta|epsilon|varepsilon|zeta|eta|theta|vartheta|iota|kappa|lambda|mu|nu|xi|pi|varpi|rho|sigma|tau|upsilon|phi|varphi|chi|psi|omega|Gamma|Delta|Theta|Lambda|Xi|Pi|Sigma|Phi|Psi|Omega|pm|mp|times|cdot|div|le|leq|ge|geq|ne|neq|approx|equiv|sim|cong|propto|infty|partial|nabla|perp|parallel|angle|triangle|degree|circ|to|rightarrow|leftarrow|Rightarrow|Leftarrow|leftrightarrow|Leftrightarrow|mapsto|in|notin|subset|subseteq|supset|supseteq|cup|cap|complement|mid|emptyset|varnothing|forall|exists|therefore|because|cdots|ldots|dots|quad|qquad|text|mathrm|mathbf|mathbb|mathcal|left|right';
  var LATEX_CMD_RE = new RegExp('^\\\\(' + LATEX_CMDS + ')(?![A-Za-z])');

  var NON_MATH_SLASH_RE = /^(?:I\/O|A\/B|TCP\/IP|CSMA\/CD|HTTP\/HTTPS|HTML\/CSS|CSS\/JS|JS\/TS|UI\/UX|PC\/iPad|OS\/2|24\/7|7\/24|N\/A|w\/o|c\/o|a\/c|r\/w|and\/or|true\/false|on\/off|yes\/no|m\/s|km\/h|cm\/s|mm\/s|kg\/m|g\/cm|mol\/L|rad\/s|b\/s|B\/s|KB\/s|MB\/s|GB\/s|px\/s|r\/min|N\/m|J\/kg|V\/m|A\/m|W\/m|Pa\/s|m\/min)$/i;
  var COUNTER_PREFIX_RE = /(?:第|页码?|步骤?|题号?|共|进度|得分|评分|总分|正确率|Page|Step|Slide|Item|Score|Question|Q|#)\s*$/i;
  var UNIT_SUFFIX_RE = /^(?:\s*(?:秒|时|分|次|元|个|页|题|步))/;

  var UNICODE_MAP = {
    alpha: 'α', beta: 'β', gamma: 'γ', delta: 'δ', epsilon: 'ε', varepsilon: 'ε',
    zeta: 'ζ', eta: 'η', theta: 'θ', lambda: 'λ', mu: 'μ', nu: 'ν', xi: 'ξ',
    pi: 'π', rho: 'ρ', sigma: 'σ', tau: 'τ', phi: 'φ', varphi: 'φ', chi: 'χ',
    psi: 'ψ', omega: 'ω', Delta: 'Δ', Gamma: 'Γ', Theta: 'Θ', Lambda: 'Λ',
    Pi: 'Π', Sigma: 'Σ', Phi: 'Φ', Psi: 'Ψ', Omega: 'Ω',
    pm: '±', mp: '∓', times: '×', cdot: '·', div: '÷',
    leq: '≤', le: '≤', geq: '≥', ge: '≥', neq: '≠', ne: '≠',
    approx: '≈', equiv: '≡', infty: '∞', perp: '⊥', parallel: '∥',
    angle: '∠', triangle: '△', Leftrightarrow: '⇔', Rightarrow: '⇒', rightarrow: '→',
    leftarrow: '←', Leftarrow: '⇐', leftrightarrow: '↔', mapsto: '↦',
    to: '→', in: '∈', notin: '∉', subset: '⊂', subseteq: '⊆', supset: '⊃', supseteq: '⊇',
    cup: '∪', cap: '∩', complement: '∁', mid: '∣', emptyset: '∅', varnothing: '∅',
    forall: '∀', exists: '∃', therefore: '∴', because: '∵',
    cdots: '⋯', ldots: '…', dots: '…', quad: '\u2001', qquad: '\u2001\u2001',
    degree: '°', circ: '°'
  };

  function escHtml(s) {
    return String(s).replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;').replace(/"/g, '&quot;');
  }

  function isSkippedElement(el) {
    if (!el || el.nodeType !== 1) return false;
    if (SKIP_TAGS[el.tagName]) return true;
    if (el.namespaceURI === 'http://www.w3.org/2000/svg') return true;
    if (el.closest && el.closest(SKIP_SEL)) return true;
    return false;
  }

  function isCounterElement(el) {
    return !!(el && el.closest && el.closest(COUNTER_SEL));
  }

  function readBraced(str, start) {
    if (str[start] !== '{') return null;
    var depth = 0, i = start;
    for (; i < str.length; i++) {
      if (str[i] === '\\' && i + 1 < str.length) { i++; continue; }
      if (str[i] === '{') depth++;
      else if (str[i] === '}') {
        depth--;
        if (depth === 0) return { content: str.slice(start + 1, i), end: i + 1 };
      }
    }
    return null;
  }

  function safeSpaceLength(raw) {
    var v = String(raw || '').trim();
    return /^\d+(?:\.\d+)?(?:em|ex|px|pt|rem|cm|mm|ch)$/.test(v) ? v : '2em';
  }

  function renderFallbackBody(expr) {
    var s = String(expr || '').trim();
    var guard = 0;
    while (/\\[dt]?frac\s*\{/.test(s) && guard++ < 12) {
      var m = /\\[dt]?frac\s*(?=\{)/.exec(s);
      if (!m) break;
      var num = readBraced(s, m.index + m[0].length);
      if (!num) break;
      var afterNum = num.end;
      while (afterNum < s.length && s[afterNum] === ' ') afterNum++;
      var den = readBraced(s, afterNum);
      if (!den) break;
      var fracHtml = '<span class="m-frac"><span>' + renderFallbackBody(num.content) + '</span><span>' + renderFallbackBody(den.content) + '</span></span>';
      s = s.slice(0, m.index) + '\uE000' + fracHtml + '\uE001' + s.slice(den.end);
    }
    guard = 0;
    while (/\\sqrt\s*(?:\[[^\]]+\])?\s*\{/.test(s) && guard++ < 12) {
      var sm = /\\sqrt\s*(?:\[([^\]]+)\])?\s*(?=\{)/.exec(s);
      if (!sm) break;
      var body = readBraced(s, sm.index + sm[0].length);
      if (!body) break;
      var idxHtml = sm[1] ? '<sup class="m-sup">' + escHtml(sm[1]) + '</sup>' : '';
      var sqHtml = idxHtml + '√(' + renderFallbackBody(body.content) + ')';
      s = s.slice(0, sm.index) + '\uE000' + sqHtml + '\uE001' + s.slice(body.end);
    }
    guard = 0;
    while (/\\(?:underline|overline)\s*\{/.test(s) && guard++ < 12) {
      var um = /\\(underline|overline)\s*(?=\{)/.exec(s);
      if (!um) break;
      var ubody = readBraced(s, um.index + um[0].length);
      if (!ubody) break;
      var cls = um[1] === 'underline' ? 'm-ul' : 'm-ol';
      var uHtml = '<span class="' + cls + '">' + renderFallbackBody(ubody.content) + '</span>';
      s = s.slice(0, um.index) + '\uE000' + uHtml + '\uE001' + s.slice(ubody.end);
    }
    guard = 0;
    while (/\\hspace\*?\s*\{/.test(s) && guard++ < 12) {
      var hm = /\\hspace\*?\s*(?=\{)/.exec(s);
      if (!hm) break;
      var hbody = readBraced(s, hm.index + hm[0].length);
      if (!hbody) break;
      var spHtml = '<span class="m-space" style="width:' + safeSpaceLength(hbody.content) + '">&#8203;</span>';
      s = s.slice(0, hm.index) + '\uE000' + spHtml + '\uE001' + s.slice(hbody.end);
    }
    var slots = [];
    s = s.replace(/\uE000([\s\S]*?)\uE001/g, function(_, h) {
      var idx = slots.length;
      slots.push(h);
      return '\uE002' + idx + '\uE003';
    });
    s = escHtml(s);
    s = s.replace(/\\(?:text|mathrm|mathbf|mathbb|mathcal)\{([^}]*)\}/g, '$1');
    s = s.replace(/\\(?:left|right)(\\[{}]|[()[\]|.])/g, function(_, ch) {
      if (ch === '.') return '';
      if (ch === '\\{' || ch === '\\}') return ch[1];
      return ch;
    });
    s = s.replace(/\\([{}])/g, '$1');
    s = s.replace(/\\[,;: ]/g, ' ').replace(/\\!/g, '');
    s = s.replace(/\\([A-Za-z]+)(?![A-Za-z])/g, function(full, name) {
      if (Object.prototype.hasOwnProperty.call(UNICODE_MAP, name)) return UNICODE_MAP[name];
      if (/^(?:sin|cos|tan|cot|log|ln|lim)$/.test(name)) return name;
      return full;
    });
    s = s.replace(/\^\{([^}]+)\}/g, '<sup class="m-sup">$1</sup>');
    s = s.replace(/\^\(([^)]+)\)/g, '<sup class="m-sup">$1</sup>');
    s = s.replace(/\^(-?[A-Za-z0-9]+)/g, '<sup class="m-sup">$1</sup>');
    s = s.replace(/_\{([^}]+)\}/g, '<sub class="m-sub">$1</sub>');
    s = s.replace(/_([A-Za-z0-9])/g, '<sub class="m-sub">$1</sub>');
    s = s.replace(/&lt;==&gt;/g, '⇔').replace(/&lt;=/g, '≤').replace(/&gt;=/g, '≥').replace(/!=/g, '≠');
    s = s.replace(/\uE002(\d+)\uE003/g, function(_, idx) { return slots[Number(idx)] || ''; });
    return s;
  }

  function renderFallback(expr, display) {
    return '<span class="katex-fallback ' + (display ? 'ink-math-block' : 'ink-math-inline') + '" data-ink-math="1">' + renderFallbackBody(expr) + '</span>';
  }

  function isAlreadyRenderedHTML(str) {
    return typeof str === 'string' && /class=["'][^"']*(?:\bkatex\b|\bkatex-display\b|\bm-frac\b|\bkatex-fallback\b)/i.test(str);
  }

  function stripOuterDelims(str) {
    var s = String(str || '').trim();
    var inferredDisplay = null;
    if (s.length >= 4 && s.slice(0, 2) === '$$' && s.slice(-2) === '$$') {
      s = s.slice(2, -2).trim();
      inferredDisplay = true;
    } else if (s.length >= 4 && s.slice(0, 2) === '\\[' && s.slice(-2) === '\\]') {
      s = s.slice(2, -2).trim();
      inferredDisplay = true;
    } else if (s.length >= 4 && s.slice(0, 2) === '\\(' && s.slice(-2) === '\\)') {
      s = s.slice(2, -2).trim();
      inferredDisplay = false;
    } else if (s.length >= 2 && s[0] === '$' && s[s.length - 1] === '$' && s[1] !== '$') {
      s = s.slice(1, -1).trim();
      inferredDisplay = false;
    }
    return { expr: s, inferredDisplay: inferredDisplay };
  }

  function renderLatex(expr, display) {
    if (expr == null) return '';
    var raw = String(expr);
    if (!raw.trim()) return '';
    // 幂等防双套：如果传入的本身已经是 KaTeX 渲染后的 HTML（哪怕外层被误包了 $...$ 或 $$...$$），直接脱壳返回！
    if (isAlreadyRenderedHTML(raw)) {
      return raw.replace(/^\s*(?:\$\$|\$|\\\(|\\\[)\s*/, '').replace(/\s*(?:\$\$|\$|\\\)|\\\])\s*$/, '');
    }
    var unwrapped = stripOuterDelims(raw);
    var clean = unwrapped.expr;
    var disp = typeof display === 'boolean' ? display : (unwrapped.inferredDisplay === true);
    if (!clean) return '';
    if (window.katex && typeof window.katex.renderToString === 'function') {
      try {
        return window.katex.renderToString(clean, { displayMode: disp, throwOnError: false, strict: 'ignore' });
      } catch (_e) {}
    }
    return renderFallback(clean, disp);
  }

  function isLikelyCurrency(body, nextChar) {
    if (nextChar && /[0-9]/.test(nextChar)) return true;
    if (/^\d+(?:[.,]\d+)?(?:\s*(?:元|美元|万|亿|k|K|M|B|USD|RMB|CNY))?\s*$/.test(body)) return true;
    if (/^\d+(?:[.,]\d+)?\s+[a-zA-Z\u4e00-\u9fa5]{2,}/.test(body) && !/[=^_\\+*/<>()]/.test(body)) return true;
    return false;
  }

  function findClosingDollar(text, from) {
    for (var i = from; i < text.length; i++) {
      var ch = text[i];
      if (ch === '\\') { i++; continue; }
      if (ch === '\n' && text[i + 1] === '\n') return -1;
      if (ch === '$') {
        if (i === from) return -1;
        if (text[i + 1] === '$') return -1;
        if (/\s/.test(text[i - 1])) continue;
        return i;
      }
    }
    return -1;
  }

  function consumeLatexCommand(text, start) {
    var m = LATEX_CMD_RE.exec(text.slice(start));
    if (!m) return null;
    var pos = start + m[0].length;
    var cmd = m[1];
    var keepReading = true;
    var steps = 0;
    while (keepReading && pos < text.length && steps++ < 16) {
      keepReading = false;
      var ws = pos;
      while (ws < text.length && text[ws] === ' ') ws++;
      if (text[ws] === '[' && /^(?:sqrt|frac|dfrac|tfrac|left|right)$/.test(cmd)) {
        var rb = text.indexOf(']', ws + 1);
        if (rb > ws) { pos = rb + 1; keepReading = true; continue; }
      }
      if (text[ws] === '{') {
        var br = readBraced(text, ws);
        if (br) { pos = br.end; keepReading = true; continue; }
      }
      if (text[pos] === '^' || text[pos] === '_') {
        if (text[pos + 1] === '{') {
          var sub = readBraced(text, pos + 1);
          if (sub) { pos = sub.end; keepReading = true; continue; }
        } else if (pos + 1 < text.length && /[A-Za-z0-9-]/.test(text[pos + 1])) {
          pos += 2;
          while (pos < text.length && /[0-9]/.test(text[pos])) pos++;
          keepReading = true;
          continue;
        }
      }
    }
    if (/^(?:d?frac|tfrac|sqrt|vec|overline|underline|hspace|widehat|widetilde)$/.test(cmd) && pos === start + m[0].length) {
      return null;
    }
    return { tex: text.slice(start, pos), end: pos };
  }

  function isProtectedTextRange(text, idx, end, inCounter) {
    var token = text.slice(idx, end);
    if (NON_MATH_SLASH_RE.test(token)) return true;
    var before = text.slice(Math.max(0, idx - 24), idx);
    var after = text.slice(end, Math.min(text.length, end + 16));
    if (/\/$/.test(before) || /^\//.test(after)) return true;
    if (/https?:\/\/[^\s]*$/i.test(before)) return true;
    if (/(?:^|[\s("'])\.{0,2}\/[^\s]*$/.test(before + token)) return true;
    if (/^\.[a-z]{2,5}\b/i.test(after)) return true;
    if (/^\d{4}\/\d{1,2}$/.test(token) || /^\d{1,2}\/\d{4}$/.test(token)) return true;
    if (/^\/\d{1,4}\b/.test(after) || /\b\d{1,4}\/$/.test(before)) return true;
    if (inCounter && /^\d+\/\d+$/.test(token)) return true;
    if (/^\d+\/\d+$/.test(token)) {
      if (COUNTER_PREFIX_RE.test(before)) return true;
      if (/^\s*(?:页|题|步|项|条|分|关|节|章)/.test(after)) return true;
      var parts = token.split('/');
      var num = Number(parts[0]), den = Number(parts[1]);
      var wholeTrim = text.trim();
      if (wholeTrim === token && den >= 10 && num >= 0 && num <= den) return true;
    }
    if (UNIT_SUFFIX_RE.test(after) && /^[A-Za-z]+\/[A-Za-z]+$/.test(token)) return true;
    return false;
  }

  function convertPlainMathSegment(segment, inCounter) {
    if (!segment) return [{ type: 'text', value: segment }];
    if (!/[\^_/<>=!√π]|\blog_?2/i.test(segment)) {
      return [{ type: 'text', value: segment }];
    }
    var masked = segment;
    var protectedMap = [];
    function maskPattern(re) {
      masked = masked.replace(re, function(m) {
        var id = protectedMap.length;
        protectedMap.push(m);
        return '\uE010' + id + '\uE011';
      });
    }
    maskPattern(/https?:\/\/[^\s<>"')]+/gi);
    maskPattern(/(?:inkasset|data|mailto):[^\s<>"')]+/gi);
    maskPattern(/(?:^|(?<=[\s("'\[=]))(?:\.{1,2}\/[A-Za-z0-9_./-]+|\/[A-Za-z0-9_.-]+(?:\/[A-Za-z0-9_./-]+|\.[a-z]{2,5})\b)/g);
    maskPattern(/\b[A-Za-z0-9_-]+\/[A-Za-z0-9_.-]+\.[a-z]{2,5}\b/gi);
    maskPattern(/\b\d{4}\/\d{1,2}(?:\/\d{1,2})?\b/g);
    maskPattern(/\b\d{1,2}\/\d{1,2}\/\d{2,4}\b/g);
    maskPattern(/\b\d+\s+\/\s+\d+\b/g);
    maskPattern(/\b(?!log_)[A-Za-z]{2,}_[A-Za-z0-9_]+\b/gi);
    maskPattern(/\b[A-Za-z]_[A-Za-z]{3,}\b/g);

    var mathRe = /((?:\d*√(?:\([^)]+\)|\d+|[a-zA-Z])|\d*π)\/(?:\d+|[a-zA-Z]))|((?<![A-Za-z0-9_.:/-])[a-zA-Z]\^(?:\{[^}]+\}|-?[0-9a-zA-Z]+)\/[a-zA-Z]\^(?:\{[^}]+\}|-?[0-9a-zA-Z]+))|(\([^()\n]{1,36}\)\^(?:\{[^}]+\}|\([^)]+\)|-?[0-9a-zA-Z]+))|((?<![A-Za-z0-9_\\])(?:sin|cos|tan|log|ln|\d+|[a-zA-Z])(?:_(?:\{[^}]+\}|[0-9a-zA-Z]))?\^(?:\{[^}]+\}|\([^)]+\)|-?[0-9a-zA-Z]+))|(\blog_?2\s*(?:\([^)]+\)|[A-Za-z0-9]+))|((?<![0-9A-Za-z_.:/-])\d+\/\d+(?![0-9.:/-]))|((?<![0-9A-Za-z_.:/-])(?:[a-zA-Z]\/[a-zA-Z]|[A-Z]{2}\/[A-Z]{2})(?![0-9A-Za-z_.:/-]))|((?<![A-Za-z0-9_\\])[A-Za-z]_(?:\{[^}]+\}|\d+|[ijkmnxyz]|[\u4e00-\u9fa5]{1,4})(?![A-Za-z0-9_\u4e00-\u9fa5]))|(<==>|<=|>=|!=)/g;

    function restoreProtected(str) {
      return str.replace(/\uE010(\d+)\uE011/g, function(_, id) { return protectedMap[Number(id)] || ''; });
    }

    function normalizePow(s) {
      return s.replace(/\^\(([^)]+)\)/g, '^{$1}').replace(/\^(-?[0-9a-zA-Z]+)/g, '^{$1}');
    }

    function toLatex(raw) {
      if (raw === '<==>') return '\\Leftrightarrow';
      if (raw === '<=') return '\\le';
      if (raw === '>=') return '\\ge';
      if (raw === '!=') return '\\ne';
      if (/^log_?2/i.test(raw)) {
        var arg = raw.replace(/^log_?2\s*/i, '');
        return '\\log_2 ' + arg;
      }
      if (/^[\d√π]/.test(raw) && raw.indexOf('/') > 0) {
        var sp = raw.split('/');
        var num = normalizePow(sp[0]).replace(/π/g, '\\pi ').replace(/√\(([^)]+)\)/g, '\\sqrt{$1}').replace(/√(\d+|[a-zA-Z])/g, '\\sqrt{$1}');
        var den = normalizePow(sp[1]).replace(/π/g, '\\pi ');
        return '\\frac{' + num.trim() + '}{' + den.trim() + '}';
      }
      if (/^[A-Za-z]\^[^/]+\/[A-Za-z]\^[^/]+$/.test(raw)) {
        var pp = raw.split('/');
        return '\\frac{' + normalizePow(pp[0]) + '}{' + normalizePow(pp[1]) + '}';
      }
      if (/^[\dA-Za-z]+\/[\dA-Za-z]+$/.test(raw)) {
        var parts = raw.split('/');
        return '\\frac{' + parts[0] + '}{' + parts[1] + '}';
      }
      var expr = normalizePow(raw);
      expr = expr.replace(/^([A-Za-z])_([\u4e00-\u9fa5]{1,4})$/, '$1_{\\text{$2}}');
      expr = expr.replace(/\(([A-Za-z0-9]+)\/([A-Za-z0-9]+)\)/g, '\\left(\\frac{$1}{$2}\\right)');
      expr = expr.replace(/^(sin|cos|tan|log|ln)\^/, '\\$1^');
      return expr;
    }

    var tokens = [];
    var last = 0, match;
    while ((match = mathRe.exec(masked)) !== null) {
      var full = match[0];
      var idx = match.index;
      var end = idx + full.length;
      if (full.indexOf('/') >= 0) {
        var origBefore = restoreProtected(masked.slice(Math.max(0, idx - 32), idx));
        var origAfter = restoreProtected(masked.slice(end, Math.min(masked.length, end + 24)));
        var checkStr = origBefore + full + origAfter;
        if (isProtectedTextRange(checkStr, origBefore.length, origBefore.length + full.length, inCounter)) {
          continue;
        }
      }
      if (idx > last) {
        tokens.push({ type: 'text', value: restoreProtected(masked.slice(last, idx)) });
      }
      if (full === '<==>' || full === '<=' || full === '>=' || full === '!=') {
        var sym = full === '<==>' ? '⇔' : full === '<=' ? '≤' : full === '>=' ? '≥' : '≠';
        tokens.push({ type: 'text', value: sym });
      } else {
        tokens.push({ type: 'math', value: toLatex(full), display: false });
      }
      last = end;
    }
    if (last < masked.length) {
      tokens.push({ type: 'text', value: restoreProtected(masked.slice(last)) });
    }
    return tokens;
  }

  function tokenizeMath(text, inCounter) {
    var out = [];
    var buf = '';
    var i = 0, n = text.length;
    function flushBuf() {
      if (!buf) return;
      var sub = convertPlainMathSegment(buf, inCounter);
      for (var k = 0; k < sub.length; k++) out.push(sub[k]);
      buf = '';
    }
    while (i < n) {
      if (text[i] === '\\' && text[i + 1] === '$') {
        buf += '$';
        i += 2;
        continue;
      }
      if (text[i] === '$' && text[i + 1] === '$') {
        var endDD = text.indexOf('$$', i + 2);
        if (endDD > i + 2) {
          flushBuf();
          out.push({ type: 'math', value: text.slice(i + 2, endDD).trim(), display: true });
          i = endDD + 2;
          continue;
        }
      }
      if (text[i] === '\\' && text[i + 1] === '[') {
        var endBr = text.indexOf('\\]', i + 2);
        if (endBr > i + 2) {
          flushBuf();
          out.push({ type: 'math', value: text.slice(i + 2, endBr).trim(), display: true });
          i = endBr + 2;
          continue;
        }
      }
      if (text[i] === '\\' && text[i + 1] === '(') {
        var endPr = text.indexOf('\\)', i + 2);
        if (endPr > i + 2) {
          flushBuf();
          out.push({ type: 'math', value: text.slice(i + 2, endPr).trim(), display: false });
          i = endPr + 2;
          continue;
        }
      }
      if (text[i] === '$' && text[i + 1] !== '$' && text[i + 1] && !/\s/.test(text[i + 1])) {
        var endD = findClosingDollar(text, i + 1);
        if (endD > i + 1 && endD - i <= 600) {
          var body = text.slice(i + 1, endD);
          if (!isLikelyCurrency(body, text[endD + 1])) {
            flushBuf();
            out.push({ type: 'math', value: body.trim(), display: false });
            i = endD + 1;
            continue;
          }
        }
      }
      if (text[i] === '\\' && /[A-Za-z]/.test(text[i + 1] || '')) {
        var cmd = consumeLatexCommand(text, i);
        if (cmd) {
          flushBuf();
          out.push({ type: 'math', value: cmd.tex, display: false });
          i = cmd.end;
          continue;
        }
      }
      buf += text[i++];
    }
    flushBuf();
    return out;
  }

  function cleanWrappedKatex(root) {
    if (!root || !root.querySelectorAll) return 0;
    var cleaned = 0;
    var nodes = root.querySelectorAll('.katex-display, .katex, .katex-fallback');
    var pairs = [['$$', '$$'], ['\\[', '\\]'], ['\\(', '\\)'], ['$', '$']];
    for (var i = 0; i < nodes.length; i++) {
      var el = nodes[i];
      if (el.parentElement && el.parentElement.closest && el.parentElement.closest('.katex-display, .katex')) continue;
      var prev = el.previousSibling;
      while (prev && prev.nodeType === 3 && !prev.nodeValue) prev = prev.previousSibling;
      var next = el.nextSibling;
      while (next && next.nodeType === 3 && !next.nodeValue) next = next.nextSibling;
      if (!prev || prev.nodeType !== 3 || !next || next.nodeType !== 3) continue;
      var pv = prev.nodeValue, nv = next.nodeValue;
      var pvR = pv.replace(/[ \t]+$/, ''), nvL = nv.replace(/^[ \t]+/, '');
      for (var p = 0; p < pairs.length; p++) {
        var open = pairs[p][0], close = pairs[p][1];
        if (pvR.slice(-open.length) === open && nvL.slice(0, close.length) === close) {
          if (open === '$' && pvR.length >= 2 && pvR[pvR.length - 2] === '\\') continue;
          prev.nodeValue = pvR.slice(0, -open.length);
          next.nodeValue = nvL.slice(close.length);
          cleaned++;
          break;
        }
      }
    }
    return cleaned;
  }

  // 无 DOM 模式下精准脱壳 $<span class="katex">...嵌套span...</span>$
  function stripStringWrappedKatex(html) {
    var out = '';
    var i = 0, n = html.length;
    var delimPairs = [['$$', '$$'], ['\\[', '\\]'], ['\\(', '\\)'], ['$', '$']];
    while (i < n) {
      var matchedDelim = null;
      for (var d = 0; d < delimPairs.length; d++) {
        var op = delimPairs[d][0];
        if (html.slice(i, i + op.length) === op) {
          if (op === '$' && i > 0 && html[i - 1] === '\\') continue;
          matchedDelim = delimPairs[d];
          break;
        }
      }
      if (matchedDelim) {
        var afterOp = i + matchedDelim[0].length;
        var ws = afterOp;
        while (ws < n && /\s/.test(html[ws])) ws++;
        var spanOpen = /^<span\b[^>]*class=["'][^"']*\bkatex(?:-display|-fallback)?\b[^"']*["'][^>]*>/i.exec(html.slice(ws));
        if (spanOpen) {
          var depth = 1, pos = ws + spanOpen[0].length;
          var tagRe = /<\/?span\b[^>]*>/gi;
          tagRe.lastIndex = pos;
          var tm;
          while ((tm = tagRe.exec(html)) && depth > 0) {
            if (tm[0][1] === '/') depth--;
            else depth++;
            pos = tagRe.lastIndex;
          }
          if (depth === 0) {
            var afterSpan = pos;
            while (afterSpan < n && /\s/.test(html[afterSpan])) afterSpan++;
            var cl = matchedDelim[1];
            if (html.slice(afterSpan, afterSpan + cl.length) === cl) {
              out += html.slice(ws, pos);
              i = afterSpan + cl.length;
              continue;
            }
          }
        }
      }
      out += html[i++];
    }
    return out;
  }

  function needsScan(text) {
    return /[$\\^_/<>=!√π]|\blog_?2/i.test(text);
  }

  var renderingDepth = 0;
  var observer = null;
  var pendingRoots = new Set();
  var rafId = 0;

  function renderTextNode(node) {
    var raw = node.nodeValue;
    if (!raw || !needsScan(raw)) return false;
    var parent = node.parentElement;
    if (!parent || isSkippedElement(parent)) return false;
    var tokens = tokenizeMath(raw, isCounterElement(parent));
    if (!tokens.length || (tokens.length === 1 && tokens[0].type === 'text' && tokens[0].value === raw)) return false;
    var hasMath = false;
    for (var i = 0; i < tokens.length; i++) {
      if (tokens[i].type === 'math') { hasMath = true; break; }
    }
    if (!hasMath) {
      var joined = '';
      for (var j = 0; j < tokens.length; j++) joined += tokens[j].value;
      if (joined !== raw) { node.nodeValue = joined; return true; }
      return false;
    }
    var frag = document.createDocumentFragment();
    for (var k = 0; k < tokens.length; k++) {
      var tok = tokens[k];
      if (tok.type === 'text') {
        if (tok.value) frag.appendChild(document.createTextNode(tok.value));
      } else {
        var wrap = document.createElement('span');
        wrap.innerHTML = renderLatex(tok.value, tok.display);
        while (wrap.firstChild) frag.appendChild(wrap.firstChild);
      }
    }
    if (node.parentNode) {
      node.parentNode.replaceChild(frag, node);
      return true;
    }
    return false;
  }

  function collectTextNodes(root) {
    var list = [];
    if (!root) return list;
    if (root.nodeType === 3) {
      if (root.parentElement && !isSkippedElement(root.parentElement) && needsScan(root.nodeValue || '')) list.push(root);
      return list;
    }
    if (root.nodeType === 1 && isSkippedElement(root)) return list;
    if (typeof document.createTreeWalker === 'function' && typeof NodeFilter !== 'undefined') {
      var walker = document.createTreeWalker(root, NodeFilter.SHOW_TEXT, null);
      // 大型课件中的 KaTeX 节点也有文本，不能用先遍历到的节点数截断后面的题目。
      var n;
      while ((n = walker.nextNode())) {
        var p = n.parentElement;
        if (p && needsScan(n.nodeValue || '') && !isSkippedElement(p)) list.push(n);
      }
    } else {
      var stack = [root];
      while (stack.length) {
        var cur = stack.pop();
        if (!cur) continue;
        if (cur.nodeType === 3) {
          if (cur.parentElement && !isSkippedElement(cur.parentElement) && needsScan(cur.nodeValue || '')) list.push(cur);
        } else if (cur.nodeType === 1 && !isSkippedElement(cur)) {
          var ch = cur.childNodes || [];
          for (var i = ch.length - 1; i >= 0; i--) stack.push(ch[i]);
        }
      }
    }
    return list;
  }

  function render(target) {
    var root = typeof target === 'string' ? document.querySelector(target) : (target || document.body || document.documentElement);
    if (!root) return 0;
    renderingDepth++;
    var changed = 0;
    try {
      changed += cleanWrappedKatex(root);
      var nodes = collectTextNodes(root);
      for (var i = 0; i < nodes.length; i++) {
        if (renderTextNode(nodes[i])) changed++;
      }
      changed += cleanWrappedKatex(root);
    } finally {
      renderingDepth--;
    }
    return changed;
  }

  function prose(input) {
    // 动态课件有时传入刚插入的节点，并直接使用其渲染结果。节点要就地排版，
    // 否则离屏预览的 requestAnimationFrame 可能来不及处理新展开的公式。
    if (input && (input.nodeType === 1 || input.nodeType === 11) && typeof input.querySelectorAll === 'function') {
      render(input);
      return input.innerHTML || '';
    }
    var raw = String(input == null ? '' : input);
    if (!raw) return '';
    var pre = stripStringWrappedKatex(raw);
    if (typeof document !== 'undefined' && typeof document.createElement === 'function') {
      var box = document.createElement('div');
      box.innerHTML = pre;
      render(box);
      return box.innerHTML;
    }
    // 无 DOM 降级：保留已有 .katex 子树与 HTML 标签，仅转换标签外部纯文本
    var skipDepth = 0;
    return pre.split(/(<[^>]+>)/g).map(function(part) {
      if (!part) return '';
      if (part[0] === '<') {
        if (/^<(?:span\b[^>]*class=["'][^"']*\bkatex\b|code\b|pre\b|svg\b|math\b|script\b|style\b)/i.test(part) && !/\/>$/.test(part)) {
          skipDepth++;
        } else if (skipDepth > 0 && /^<\/(?:span|code|pre|svg|math|script|style)\b/i.test(part)) {
          skipDepth--;
        } else if (skipDepth > 0 && /^<span\b/i.test(part) && !/\/>$/.test(part)) {
          skipDepth++;
        }
        return part;
      }
      if (skipDepth > 0) return part;
      var toks = tokenizeMath(part, false);
      var html = '';
      for (var i = 0; i < toks.length; i++) {
        html += toks[i].type === 'math' ? renderLatex(toks[i].value, toks[i].display) : toks[i].value;
      }
      return html;
    }).join('');
  }

  function flush() {
    if (rafId) {
      if (typeof cancelAnimationFrame === 'function') cancelAnimationFrame(rafId);
      rafId = 0;
    }
    if (!pendingRoots.size) return 0;
    var roots = Array.from(pendingRoots);
    pendingRoots.clear();
    var total = 0;
    for (var i = 0; i < roots.length; i++) {
      var r = roots[i];
      if (r && r.isConnected !== false) total += render(r);
    }
    return total;
  }

  function scheduleFlush() {
    if (rafId) return;
    if (typeof requestAnimationFrame === 'function' && !document.hidden) {
      rafId = requestAnimationFrame(function() { rafId = 0; flush(); });
    } else if (typeof setTimeout === 'function') {
      rafId = -1;
      setTimeout(function() { if (rafId === -1) { rafId = 0; flush(); } }, 16);
    } else {
      flush();
    }
  }

  function queueNode(node) {
    if (!node) return;
    var el = node.nodeType === 1 ? node : node.parentElement;
    if (!el || isSkippedElement(el)) return;
    pendingRoots.add(el);
    scheduleFlush();
  }

  function onToggle(e) {
    var t = e && e.target;
    if (t && t.tagName === 'DETAILS' && t.open) render(t);
  }

  function observe(root) {
    if (typeof MutationObserver !== 'function') return;
    var target = root || document.body || document.documentElement;
    if (!target) return;
    if (observer) observer.disconnect();
    observer = new MutationObserver(function(mutations) {
      if (renderingDepth > 0) return;
      for (var i = 0; i < mutations.length; i++) {
        var m = mutations[i];
        if (m.type === 'characterData') {
          queueNode(m.target);
        } else if (m.type === 'childList') {
          if (m.addedNodes && m.addedNodes.length) {
            for (var j = 0; j < m.addedNodes.length; j++) queueNode(m.addedNodes[j]);
          } else {
            queueNode(m.target);
          }
        }
      }
    });
    observer.observe(target, { childList: true, subtree: true, characterData: true });
    if (typeof document !== 'undefined' && document.addEventListener) {
      document.removeEventListener('toggle', onToggle, true);
      document.addEventListener('toggle', onToggle, true);
    }
  }

  function disconnect() {
    if (observer) { observer.disconnect(); observer = null; }
    if (typeof document !== 'undefined' && document.removeEventListener) {
      document.removeEventListener('toggle', onToggle, true);
    }
  }

  var api = {
    __v: 1,
    version: '1.0.0',
    render: render,
    flush: flush,
    tex: renderLatex,
    prose: prose,
    observe: observe,
    disconnect: disconnect,
    hasKatex: function() { return !!(window.katex && typeof window.katex.renderToString === 'function'); }
  };
  window.InkBridgeMath = api;

  function boot() {
    if (typeof document === 'undefined') return;
    if (document.body) {
      render(document.body);
      observe(document.body);
    }
  }
  if (typeof document !== 'undefined') {
    if (document.readyState === 'loading' && document.addEventListener) {
      document.addEventListener('DOMContentLoaded', boot, { once: true });
    } else {
      boot();
    }
  }
}

export const AUTO_MATH_RUNTIME_CODE = `(${__inkBridgeMathRuntime.toString()})();`;

export const BUILTIN_RUNTIMES = {
  react: { global: 'React', description: 'React 18 离线运行时' },
  'react-dom': { global: 'ReactDOM', deps: ['react'], description: 'ReactDOM 18 离线运行时' },
  'react-dom/client': { alias: 'react-dom', global: 'ReactDOM', deps: ['react'], description: 'ReactDOM 18 createRoot' },
  'react/jsx-runtime': { alias: 'react', global: 'React', description: 'React JSX Runtime' },
  vue: { global: 'Vue', description: 'Vue 3 离线运行时（含模板编译器）' },
  katex: { global: 'katex', css: 'katex-css', description: 'KaTeX 离线数学公式排版引擎（内置 window.InkBridgeMath 自动渲染）' },
  'inkbridge-math': { global: 'InkBridgeMath', deps: ['katex'], css: 'inkbridge-math-css', description: 'InkBridge Auto-Math 离线自动数学排版运行时' },
  'function-plot': { global: 'functionPlot', description: 'function-plot 离线交互函数绘图库' }
};

export function getBuiltinRuntimeCode(key) {
  if (key === 'inkbridge-math') return AUTO_MATH_RUNTIME_CODE;
  if (key === 'inkbridge-math-css') return AUTO_MATH_CSS;
  if (cache.has(key)) return cache.get(key);
  const map = embeddedMap();
  let code = null;
  if (map && typeof map[key] === 'string') {
    code = utf8.decode(unzlibSync(decodeBase64(map[key])));
  } else {
    code = loadFromNodeDisk(key);
  }
  if (key === 'katex-css' && code) {
    code = code.replace(/@font-face\{[^}]*\}/g, '') +
      '\n.katex{font-family:"STIX Two Math","Times New Roman",Georgia,serif}';
  }
  if (code != null) cache.set(key, code);
  return code;
}

export function listBuiltinRuntimes() {
  return [
    { id: 'react', description: 'React 18（支持 TSX / JSX / Hooks）', available: !!getBuiltinRuntimeCode('react') },
    { id: 'react-dom', description: 'ReactDOM 18（支持 createRoot）', available: !!getBuiltinRuntimeCode('react-dom') },
    { id: 'vue', description: 'Vue 3（支持 .vue SFC / script setup / Composition API）', available: !!getBuiltinRuntimeCode('vue') },
    { id: 'katex', description: 'KaTeX + InkBridgeMath（100% 离线自动数学排版）', available: !!getBuiltinRuntimeCode('katex') },
    { id: 'function-plot', description: 'function-plot（离线交互函数图像绘制）', available: !!getBuiltinRuntimeCode('function-plot') }
  ];
}
