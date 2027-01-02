// 纯 DOM 构造的零依赖安全 Markdown + 数学公式渲染器（严禁 innerHTML，全部文本以 TextNode 写入防 XSS）。
// 支持外部语法高亮回调（opts.highlightCode）、GFM 提示块（[!NOTE|TIP|IMPORTANT|WARNING|CAUTION]）、
// 增强数学排版（上下分式、根式、上下标、分段函数 cases、常见算符与希腊字母）与安全 data:image 图片。

const SVG_NS = 'http://www.w3.org/2000/svg';

const LATEX_SYMBOLS = {
  alpha: 'α', beta: 'β', gamma: 'γ', delta: 'δ', epsilon: 'ε', varepsilon: 'ε',
  zeta: 'ζ', eta: 'η', theta: 'θ', vartheta: 'θ', iota: 'ι', kappa: 'κ',
  lambda: 'λ', mu: 'μ', nu: 'ν', xi: 'ξ', pi: 'π', varpi: 'ϖ', rho: 'ρ', varrho: 'ϱ',
  sigma: 'σ', varsigma: 'ς', tau: 'τ', upsilon: 'υ', phi: 'φ', varphi: 'φ',
  chi: 'χ', psi: 'ψ', omega: 'ω',
  Gamma: 'Γ', Delta: 'Δ', Theta: 'Θ', Lambda: 'Λ', Xi: 'Ξ', Pi: 'Π',
  Sigma: 'Σ', Upsilon: 'Υ', Phi: 'Φ', Psi: 'Ψ', Omega: 'Ω',
  le: '≤', leq: '≤', ge: '≥', geq: '≥', ne: '≠', neq: '≠',
  approx: '≈', equiv: '≡', sim: '∼', simeq: '≃', cong: '≅', propto: '∝',
  times: '×', cdot: '·', ast: '∗', star: '⋆', circ: '°', degree: '°',
  div: '÷', pm: '±', mp: '∓', infty: '∞', oplus: '⊕', otimes: '⊗',
  angle: '∠', measuredangle: '∡', perp: '⊥', parallel: '∥', triangle: '△',
  square: '□', diamond: '◇',
  therefore: '∴', because: '∵', in: '∈', notin: '∉', ni: '∋',
  subset: '⊂', subseteq: '⊆', supset: '⊃', supseteq: '⊇',
  cup: '∪', cap: '∩', setminus: '∖', emptyset: '∅', varnothing: '∅',
  partial: '∂', nabla: '∇', forall: '∀', exists: '∃', nexists: '∄', neg: '¬', lnot: '¬',
  land: '∧', wedge: '∧', lor: '∨', vee: '∨',
  sum: '∑', int: '∫', iint: '∬', iiint: '∭', oint: '∮', prod: '∏', coprod: '∐',
  Rightarrow: '⇒', implies: '⇒', Leftarrow: '⇐', Leftrightarrow: '⇔', iff: '⇔',
  rightarrow: '→', to: '→', leftarrow: '←', gets: '←', leftrightarrow: '↔',
  mapsto: '↦', uparrow: '↑', downarrow: '↓',
  dots: '…', ldots: '…', cdots: '⋯', vdots: '⋮', ddots: '⋱',
  sin: 'sin', cos: 'cos', tan: 'tan', cot: 'cot', sec: 'sec', csc: 'csc',
  arcsin: 'arcsin', arccos: 'arccos', arctan: 'arctan',
  sinh: 'sinh', cosh: 'cosh', tanh: 'tanh',
  ln: 'ln', log: 'log', exp: 'exp', lim: 'lim', sup: 'sup', inf: 'inf',
  max: 'max', min: 'min', arg: 'arg', deg: 'deg', det: 'det', dim: 'dim',
  gcd: 'gcd', hom: 'hom', ker: 'ker', lg: 'lg', Pr: 'Pr', mod: 'mod',
  left: '', right: '', big: '', Big: '', bigg: '', Bigg: '',
  bigl: '', bigr: '', Bigl: '', Bigr: '',
  displaystyle: '', textstyle: '', scriptstyle: '', limits: '', nolimits: '',
  quad: ' ', qquad: '  ', hspace: ''
};

const BLACKBOARD_MAP = {
  R: 'ℝ', N: 'ℕ', Z: 'ℤ', Q: 'ℚ', C: 'ℂ', P: 'ℙ', E: '𝔼', F: '𝔽', H: 'ℍ'
};

const ALERT_META = {
  note: {
    label: '说明',
    paths: ['M12 22a10 10 0 1 0 0-20 10 10 0 0 0 0 20Z', 'M12 16v-4', 'M12 8h.01']
  },
  tip: {
    label: '提示',
    paths: ['M9 18h6', 'M10 22h4', 'M12 2a7 7 0 0 0-4 12.7c.6.5 1 1.3 1 2.3h6c0-1 .4-1.8 1-2.3A7 7 0 0 0 12 2Z']
  },
  important: {
    label: '重要',
    paths: ['M21 15a2 2 0 0 1-2 2H7l-4 4V5a2 2 0 0 1 2-2h14a2 2 0 0 1 2 2z', 'M12 7v4', 'M12 14h.01']
  },
  warning: {
    label: '注意',
    paths: ['M10.3 3.9 1.8 18.2A2 2 0 0 0 3.5 21h17a2 2 0 0 0 1.7-2.8L13.7 3.9a2 2 0 0 0-3.4 0Z', 'M12 9v4', 'M12 17h.01']
  },
  caution: {
    label: '警告',
    paths: ['M7.9 2h8.2L22 7.9v8.2L16.1 22H7.9L2 16.1V7.9L7.9 2Z', 'M12 8v4', 'M12 16h.01']
  }
};

function makeEl(doc, tag, cls = '', text = null) {
  const node = doc.createElement(tag);
  if (cls) node.className = cls;
  if (text != null) node.textContent = text;
  return node;
}

function makeAlertIcon(doc, kind) {
  const meta = ALERT_META[kind] || ALERT_META.note;
  if (typeof doc.createElementNS !== 'function') {
    const span = makeEl(doc, 'span', 'md-alert-icon', '');
    span.setAttribute('aria-hidden', 'true');
    return span;
  }
  const svg = doc.createElementNS(SVG_NS, 'svg');
  svg.setAttribute('viewBox', '0 0 24 24');
  svg.setAttribute('class', 'md-alert-icon icon');
  svg.setAttribute('aria-hidden', 'true');
  svg.setAttribute('fill', 'none');
  svg.setAttribute('stroke', 'currentColor');
  svg.setAttribute('stroke-width', '1.8');
  svg.setAttribute('stroke-linecap', 'round');
  svg.setAttribute('stroke-linejoin', 'round');
  for (const d of meta.paths) {
    const p = doc.createElementNS(SVG_NS, 'path');
    p.setAttribute('d', d);
    svg.append(p);
  }
  return svg;
}

function readBraced(str, start) {
  let i = start;
  while (i < str.length && str[i] === ' ') i++;
  if (i >= str.length) return { content: '', next: i };
  if (str[i] !== '{') return { content: str[i], next: i + 1 };
  let depth = 0;
  const from = i + 1;
  for (; i < str.length; i++) {
    if (str[i] === '{') depth++;
    else if (str[i] === '}') {
      depth--;
      if (depth === 0) return { content: str.slice(from, i), next: i + 1 };
    }
  }
  return { content: str.slice(from), next: str.length };
}

/** 读取上标/下标参数：支持 {...}、(...)、负号+数字/字母（如 2^-1）、单字符。 */
function readScriptArg(str, start) {
  let i = start;
  while (i < str.length && str[i] === ' ') i++;
  if (i >= str.length) return { content: '', next: i };
  if (str[i] === '{') return readBraced(str, i);
  if (str[i] === '(') {
    let depth = 0;
    const from = i + 1;
    for (let j = i; j < str.length; j++) {
      if (str[j] === '(') depth++;
      else if (str[j] === ')') {
        depth--;
        if (depth === 0) return { content: str.slice(from, j), next: j + 1 };
      }
    }
  }
  const m = /^(-?(?:\d+|[A-Za-z]))/.exec(str.slice(i));
  if (m) return { content: m[1], next: i + m[1].length };
  return { content: str[i], next: i + 1 };
}

function normalizeMathString(raw) {
  let s = String(raw || '')
    .replace(/\\mathbb\{([A-Za-z])\}/g, (_, ch) => BLACKBOARD_MAP[ch] || ch)
    .replace(/\\color\{[^{}]*\}\{([^{}]*)\}/g, '$1')
    .replace(/\\(?:text|mathrm|mathbf|mathit|operatorname|boldsymbol|mathcal|mathsf|mathtt)\{([^{}]*)\}/g, '$1')
    .replace(/<==>/g, '⇔').replace(/<=>/g, '⇔')
    .replace(/==>/g, '⇒').replace(/=>/g, '⇒')
    .replace(/<=/g, '≤').replace(/>=/g, '≥').replace(/!=/g, '≠')
    .replace(/->/g, '→').replace(/<-/g, '←').replace(/\+-/g, '±')
    .replace(/\\\|/g, '∥').replace(/\\[,;:]/g, ' ').replace(/\\!/g, '')
    .replace(/\\\{/g, '{').replace(/\\\}/g, '}');
  const preserve = new Set([
    'frac', 'dfrac', 'tfrac', 'cfrac', 'binom', 'sqrt', 'overline', 'bar', 'vec', 'hat', 'boxed', 'begin', 'end'
  ]);
  s = s.replace(/\\([A-Za-z]+)/g, (full, cmd) => {
    if (preserve.has(cmd)) return full;
    return Object.hasOwn(LATEX_SYMBOLS, cmd) ? LATEX_SYMBOLS[cmd] : cmd;
  });
  return s;
}

function appendMathNodes(doc, parent, rawMath) {
  const s = normalizeMathString(rawMath);
  let i = 0;
  let buf = '';
  const flush = () => {
    if (buf) {
      parent.append(doc.createTextNode(buf));
      buf = '';
    }
  };
  while (i < s.length) {
    // 分段函数 \begin{cases}...\end{cases}
    if (s.startsWith('\\begin{cases}', i)) {
      const endIdx = s.indexOf('\\end{cases}', i + 13);
      if (endIdx !== -1) {
        flush();
        const inner = s.slice(i + 13, endIdx).trim();
        const wrap = makeEl(doc, 'span', 'm-cases');
        wrap.append(makeEl(doc, 'span', 'm-cases-brace', '{'));
        const body = makeEl(doc, 'span', 'm-cases-body');
        for (const row of inner.split(/\\\\/)) {
          const line = row.trim();
          if (!line) continue;
          const rowEl = makeEl(doc, 'span', 'm-cases-row');
          const parts = line.split('&');
          parts.forEach((part, idx) => {
            const cell = makeEl(doc, 'span', idx === 0 ? 'm-cases-expr' : 'm-cases-cond');
            appendMathNodes(doc, cell, part.trim());
            rowEl.append(cell);
          });
          body.append(rowEl);
        }
        wrap.append(body);
        parent.append(wrap);
        i = endIdx + 11;
        continue;
      }
    }
    // 分式 \frac / \dfrac / \tfrac / \cfrac
    const fracMatch = /^\\(?:[dtc]?frac)\b/.exec(s.slice(i));
    if (fracMatch) {
      flush();
      const num = readBraced(s, i + fracMatch[0].length);
      const den = readBraced(s, num.next);
      const frac = makeEl(doc, 'span', 'm-frac');
      const numEl = makeEl(doc, 'span', 'm-num');
      const denEl = makeEl(doc, 'span', 'm-den');
      appendMathNodes(doc, numEl, num.content);
      appendMathNodes(doc, denEl, den.content);
      frac.append(numEl, denEl);
      parent.append(frac);
      i = den.next;
      continue;
    }
    // 二项式系数 \binom{n}{k}
    if (s.startsWith('\\binom', i)) {
      flush();
      const top = readBraced(s, i + 6);
      const bot = readBraced(s, top.next);
      const wrap = makeEl(doc, 'span', 'm-binom');
      wrap.append(makeEl(doc, 'span', 'm-paren', '('));
      const stack = makeEl(doc, 'span', 'm-binom-stack');
      const topEl = makeEl(doc, 'span', 'm-binom-top');
      const botEl = makeEl(doc, 'span', 'm-binom-bot');
      appendMathNodes(doc, topEl, top.content);
      appendMathNodes(doc, botEl, bot.content);
      stack.append(topEl, botEl);
      wrap.append(stack, makeEl(doc, 'span', 'm-paren', ')'));
      parent.append(wrap);
      i = bot.next;
      continue;
    }
    // 根式 \sqrt[n]{x} 或 \sqrt{x}
    if (s.startsWith('\\sqrt', i)) {
      flush();
      let cursor = i + 5;
      let degree = '';
      if (s[cursor] === '[') {
        const closeB = s.indexOf(']', cursor + 1);
        if (closeB !== -1) {
          degree = s.slice(cursor + 1, closeB).trim();
          cursor = closeB + 1;
        }
      }
      const inner = readBraced(s, cursor);
      const wrap = makeEl(doc, 'span', 'm-sqrt');
      if (degree) {
        const degEl = makeEl(doc, 'sup', 'm-sqrt-deg');
        appendMathNodes(doc, degEl, degree);
        wrap.append(degEl);
      }
      wrap.append(makeEl(doc, 'span', 'm-sqrt-sign', '√'));
      const rad = makeEl(doc, 'span', 'm-sqrt-body');
      appendMathNodes(doc, rad, inner.content);
      wrap.append(rad);
      parent.append(wrap);
      i = inner.next;
      continue;
    }
    // 顶部修饰：\overline / \bar / \vec / \hat / \boxed
    const accentMatch = /^\\(overline|bar|vec|hat|boxed)\b/.exec(s.slice(i));
    if (accentMatch) {
      flush();
      const kind = accentMatch[1];
      const inner = readBraced(s, i + accentMatch[0].length);
      const cls = kind === 'boxed' ? 'm-boxed' : kind === 'vec' ? 'm-vec' : kind === 'hat' ? 'm-hat' : 'm-overline';
      const el = makeEl(doc, 'span', cls);
      appendMathNodes(doc, el, inner.content);
      parent.append(el);
      i = inner.next;
      continue;
    }
    // 上标与下标
    if (s[i] === '^' || s[i] === '_') {
      flush();
      const isSup = s[i] === '^';
      const script = readScriptArg(s, i + 1);
      const el = makeEl(doc, isSup ? 'sup' : 'sub', isSup ? 'm-sup' : 'm-sub');
      appendMathNodes(doc, el, script.content);
      parent.append(el);
      i = script.next;
      continue;
    }
    // 紧凑行内分数如 1/2、a/b、3/4x（数字分母不吞紧跟变量）
    if (s[i] === '/' && buf && /[0-9A-Za-z)]$/.test(buf) && i + 1 < s.length && /[0-9A-Za-z(]/.test(s[i + 1])) {
      const mNum = buf.match(/(\([^()]+\)|[0-9]+|[A-Za-z]{1,2})$/);
      const tail = s.slice(i + 1);
      const mDen = tail.match(/^(\([^()]+\)|[0-9]+|[A-Za-z]{1,2})/);
      if (mNum && mDen) {
        const before = buf.slice(0, buf.length - mNum[1].length);
        if (before) parent.append(doc.createTextNode(before));
        buf = '';
        const frac = makeEl(doc, 'span', 'm-frac');
        const numEl = makeEl(doc, 'span', 'm-num');
        const denEl = makeEl(doc, 'span', 'm-den');
        appendMathNodes(doc, numEl, mNum[1].replace(/^\((.*)\)$/, '$1'));
        appendMathNodes(doc, denEl, mDen[1].replace(/^\((.*)\)$/, '$1'));
        frac.append(numEl, denEl);
        parent.append(frac);
        i += 1 + mDen[1].length;
        continue;
      }
    }
    buf += s[i++];
  }
  flush();
}

/** 导出供外部组件（如代码工作台 Markdown 预览或独立公式容器）复用的纯 DOM 数学排版器。 */
export function renderMathNodes(doc, parent, rawMath) {
  appendMathNodes(doc, parent, rawMath);
  return parent;
}

function safeHref(raw) {
  try {
    const u = new URL(String(raw || '').trim());
    if (u.protocol === 'http:' || u.protocol === 'https:' || u.protocol === 'mailto:') return u.href;
  } catch {}
  return null;
}

function safeDataImage(raw) {
  const s = String(raw || '').trim();
  if (/^data:image\/(?:png|jpeg|jpg|webp|gif|svg\+xml);base64,[A-Za-z0-9+/=\s]+$/i.test(s)) return s;
  return null;
}

function slugifyHeading(text, used) {
  const base = String(text || '')
    .toLowerCase()
    .replace(/[`*_~$\[\]()]/g, '')
    .replace(/[^\p{L}\p{N}\s-]/gu, '')
    .trim()
    .replace(/\s+/g, '-')
    .slice(0, 48) || 'section';
  let id = 'md-' + base;
  let n = 2;
  while (used.has(id)) id = 'md-' + base + '-' + n++;
  used.add(id);
  return id;
}

/** 将行内 Markdown（代码、数学公式、加粗、斜体、删除线、链接、安全图片）安全渲染为 DOM 子节点。 */
function renderInline(doc, parent, text, opts = {}) {
  const s = String(text || '');
  if (!s) return;
  const pattern = /`([^`\n]+)`|\$\$([^\n$]+?)\$\$|\$([^\n$]+?)\$|\\\((.+?)\\\)|!\[([^\]\n]*)\]\(([^)\s]+)\)|\*\*\*([^*\n]+?)\*\*\*|\*\*([^*\n]+?)\*\*|__([^_\n]+?)__|~~([^~\n]+?)~~|\*([^*\n]+?)\*|\[([^\]\n]+)\]\(([^)\s]+)\)/g;
  let last = 0;
  for (const m of s.matchAll(pattern)) {
    if (m.index > last) {
      parent.append(doc.createTextNode(s.slice(last, m.index)));
    }
    if (m[1] != null) {
      parent.append(makeEl(doc, 'code', '', m[1]));
    } else if (m[2] != null || m[3] != null || m[4] != null) {
      const span = makeEl(doc, 'span', 'md-math');
      appendMathNodes(doc, span, m[2] ?? m[3] ?? m[4]);
      parent.append(span);
    } else if (m[5] != null && m[6] != null) {
      const src = safeDataImage(m[6]);
      if (src) {
        const img = makeEl(doc, 'img', 'md-img');
        img.src = src;
        img.alt = m[5];
        parent.append(img);
      } else {
        parent.append(makeEl(doc, 'span', 'md-img-fallback', m[5] ? `[图片：${m[5]}]` : '[图片]'));
      }
    } else if (m[7] != null) {
      const strong = makeEl(doc, 'strong');
      const em = makeEl(doc, 'em');
      renderInline(doc, em, m[7], opts);
      strong.append(em);
      parent.append(strong);
    } else if (m[8] != null || m[9] != null) {
      const strong = makeEl(doc, 'strong');
      renderInline(doc, strong, m[8] ?? m[9], opts);
      parent.append(strong);
    } else if (m[10] != null) {
      const del = makeEl(doc, 'del');
      renderInline(doc, del, m[10], opts);
      parent.append(del);
    } else if (m[11] != null) {
      const em = makeEl(doc, 'em');
      renderInline(doc, em, m[11], opts);
      parent.append(em);
    } else if (m[12] != null && m[13] != null) {
      const href = safeHref(m[13]);
      if (href) {
        const a = makeEl(doc, 'a', 'md-link');
        a.href = href;
        a.target = '_blank';
        a.rel = 'noopener noreferrer';
        renderInline(doc, a, m[12], opts);
        parent.append(a);
      } else {
        parent.append(doc.createTextNode(m[0]));
      }
    }
    last = m.index + m[0].length;
  }
  if (last < s.length) {
    parent.append(doc.createTextNode(s.slice(last)));
  }
}

function splitTableRow(line) {
  let trimmed = line.trim();
  if (trimmed.startsWith('|')) trimmed = trimmed.slice(1);
  if (trimmed.endsWith('|')) trimmed = trimmed.slice(0, -1);
  const cells = [];
  let cur = '';
  let esc = false;
  for (const ch of trimmed) {
    if (esc) { cur += ch; esc = false; }
    else if (ch === '\\') esc = true;
    else if (ch === '|') { cells.push(cur.trim()); cur = ''; }
    else cur += ch;
  }
  cells.push(cur.trim());
  return cells;
}

function parseTableAlignments(line) {
  if (!/^\s*\|?\s*:?-{2,}:?\s*(\|\s*:?-{2,}:?\s*)+\|?\s*$/.test(line) &&
      !/^\s*\|?\s*:?-{2,}:?\s*\|?\s*$/.test(line)) {
    return null;
  }
  const cols = splitTableRow(line);
  if (!cols.length || !cols.every(c => /^:?-{2,}:?$/.test(c))) return null;
  return cols.map(c => {
    const l = c.startsWith(':'), r = c.endsWith(':');
    if (l && r) return 'center';
    if (r) return 'right';
    return 'left';
  });
}

function isHorizontalRule(line) {
  return /^\s*(?:[-*_]\s*){3,}$/.test(line);
}

function isHeading(line) {
  return /^\s{0,3}(#{1,6})\s+(.+?)\s*#*\s*$/.exec(line);
}

function isUnorderedItem(line) {
  return /^(\s*)([-*+])\s+(.*)$/.exec(line);
}

function isOrderedItem(line) {
  return /^(\s*)(\d{1,3})\.\s+(.*)$/.exec(line);
}

function isBlockStart(lines, idx) {
  const line = lines[idx];
  if (!line || !line.trim()) return true;
  if (/^\s*```/.test(line)) return true;
  if (/^\s*\$\$\s*$/.test(line) || /^\s*\\\[\s*$/.test(line)) return true;
  if (isHeading(line)) return true;
  if (isHorizontalRule(line)) return true;
  if (/^\s*>\s?/.test(line)) return true;
  if (isUnorderedItem(line) || isOrderedItem(line)) return true;
  if (idx + 1 < lines.length && line.includes('|') && parseTableAlignments(lines[idx + 1])) return true;
  return false;
}

function renderMathBlock(doc, rawExpr) {
  const block = makeEl(doc, 'div', 'md-math-block');
  const trimmed = String(rawExpr || '').trim();
  // 如果不含 \begin{cases} 且含多行 \\，按行垂直排版
  if (!trimmed.includes('\\begin{cases}') && /\\\\/.test(trimmed)) {
    for (const part of trimmed.split(/\\\\/)) {
      const seg = part.trim();
      if (!seg) continue;
      const lineEl = makeEl(doc, 'div', 'md-math-line');
      appendMathNodes(doc, lineEl, seg);
      block.append(lineEl);
    }
  } else {
    appendMathNodes(doc, block, trimmed);
  }
  return block;
}

/**
 * 将完整或流式 Markdown 渲染到目标容器（纯安全 DOM，支持标题、分隔线、有序/无序/任务列表、
 * 引用与 GFM 提示块、表格、围栏代码块外部语法高亮与增强数学公式）。
 */
export function renderMarkdownInto(container, rawText, opts = {}) {
  const doc = container.ownerDocument || document;
  const text = String(rawText || '').replace(/\r\n?/g, '\n');
  const frag = doc.createDocumentFragment();
  const lines = text.split('\n');
  const usedHeadingIds = opts._usedHeadingIds || new Set();
  const childOpts = opts._usedHeadingIds ? opts : { ...opts, _usedHeadingIds: usedHeadingIds };
  let i = 0;

  while (i < lines.length) {
    const line = lines[i];
    if (!line.trim()) {
      i++;
      continue;
    }

    // 1. 围栏代码块（同时兼容流式阶段尚未闭合的代码围栏，支持 opts.highlightCode）
    const fenceMatch = /^\s*```([^\n`]*)$/.exec(line);
    if (fenceMatch) {
      const lang = fenceMatch[1].trim();
      const codeLines = [];
      i++;
      while (i < lines.length && !/^\s*```\s*$/.test(lines[i])) {
        codeLines.push(lines[i]);
        i++;
      }
      if (i < lines.length && /^\s*```\s*$/.test(lines[i])) i++;
      const codeStr = codeLines.join('\n');
      if (opts.renderCodeBlock) {
        frag.append(opts.renderCodeBlock(lang, codeStr));
      } else {
        const wrap = makeEl(doc, 'div', 'thread-code md-code-block');
        const head = makeEl(doc, 'div', 'thread-code-tools');
        head.append(makeEl(doc, 'span', 'truncate md-code-lang', lang || '代码'));
        if (typeof opts.onCopyCode === 'function') {
          const copyBtn = makeEl(doc, 'button', 'quiet mini md-code-copy', '复制');
          copyBtn.type = 'button';
          copyBtn.addEventListener?.('click', () => opts.onCopyCode(codeStr, lang, copyBtn));
          head.append(copyBtn);
        }
        const pre = makeEl(doc, 'pre', 'md-code-pre');
        const codeEl = makeEl(doc, 'code', lang ? 'md-code-body lang-' + lang.toLowerCase().replace(/[^a-z0-9_-]/g, '') : 'md-code-body');
        if (typeof opts.highlightCode === 'function') {
          try {
            const highlighted = opts.highlightCode(doc, codeStr, lang);
            if (highlighted) codeEl.append(highlighted);
            else codeEl.textContent = codeStr;
          } catch {
            codeEl.textContent = codeStr;
          }
        } else {
          codeEl.textContent = codeStr;
        }
        pre.append(codeEl);
        wrap.append(head, pre);
        frag.append(wrap);
      }
      continue;
    }

    // 2. 独立数学块（$$...$$ 或 \[...\]）
    if (/^\s*\$\$/.test(line)) {
      const rest = line.trim().slice(2);
      if (rest.endsWith('$$') && rest.length >= 2) {
        frag.append(renderMathBlock(doc, rest.slice(0, -2)));
        i++;
        continue;
      }
      const mathLines = rest ? [rest] : [];
      i++;
      while (i < lines.length && !/\$\$\s*$/.test(lines[i])) {
        mathLines.push(lines[i]);
        i++;
      }
      if (i < lines.length) {
        const last = lines[i].replace(/\$\$\s*$/, '').trim();
        if (last) mathLines.push(last);
        i++;
      }
      frag.append(renderMathBlock(doc, mathLines.join(' ')));
      continue;
    }
    if (/^\s*\\\[/.test(line)) {
      const rest = line.trim().slice(2);
      if (rest.endsWith('\\]')) {
        frag.append(renderMathBlock(doc, rest.slice(0, -2)));
        i++;
        continue;
      }
      const mathLines = rest ? [rest] : [];
      i++;
      while (i < lines.length && !/\\\]\s*$/.test(lines[i])) {
        mathLines.push(lines[i]);
        i++;
      }
      if (i < lines.length) {
        const last = lines[i].replace(/\\\]\s*$/, '').trim();
        if (last) mathLines.push(last);
        i++;
      }
      frag.append(renderMathBlock(doc, mathLines.join(' ')));
      continue;
    }

    // 3. 标题（# ~ ######）
    const headingMatch = isHeading(line);
    if (headingMatch) {
      const level = Math.min(6, Math.max(1, headingMatch[1].length));
      const h = makeEl(doc, 'h' + level, 'md-h md-h' + level);
      const hid = slugifyHeading(headingMatch[2], usedHeadingIds);
      h.setAttribute('id', hid);
      renderInline(doc, h, headingMatch[2], childOpts);
      if (typeof opts.onHeading === 'function') {
        opts.onHeading({ level, id: hid, text: headingMatch[2], element: h });
      }
      frag.append(h);
      i++;
      continue;
    }

    // 4. 分隔线（--- / *** / ___）
    if (isHorizontalRule(line)) {
      frag.append(makeEl(doc, 'hr', 'md-hr'));
      i++;
      continue;
    }

    // 5. 引用块与 GFM 提示块（> [!NOTE|TIP|IMPORTANT|WARNING|CAUTION]）
    if (/^\s*>\s?/.test(line)) {
      const quoteLines = [];
      while (i < lines.length && /^\s*>\s?/.test(lines[i])) {
        quoteLines.push(lines[i].replace(/^\s*>\s?/, ''));
        i++;
      }
      const alertMatch = quoteLines.length
        ? /^\s*\[!(NOTE|TIP|IMPORTANT|WARNING|CAUTION)\](?:\s+(.+))?\s*$/i.exec(quoteLines[0])
        : null;
      if (alertMatch) {
        const kind = alertMatch[1].toLowerCase();
        const meta = ALERT_META[kind] || ALERT_META.note;
        const bq = makeEl(doc, 'blockquote', `md-quote md-alert md-alert-${kind}`);
        bq.setAttribute('data-alert', kind);
        bq.setAttribute('role', 'note');
        const head = makeEl(doc, 'div', 'md-alert-title');
        head.append(makeAlertIcon(doc, kind), makeEl(doc, 'span', '', (alertMatch[2] || '').trim() || meta.label));
        const bodyEl = makeEl(doc, 'div', 'md-alert-body');
        const rest = quoteLines.slice(1).join('\n').trim();
        if (rest) renderMarkdownInto(bodyEl, rest, childOpts);
        bq.append(head, bodyEl);
        frag.append(bq);
      } else {
        const bq = makeEl(doc, 'blockquote', 'md-quote');
        renderMarkdownInto(bq, quoteLines.join('\n'), childOpts);
        frag.append(bq);
      }
      continue;
    }

    // 6. GFM 表格
    if (i + 1 < lines.length && line.includes('|')) {
      const aligns = parseTableAlignments(lines[i + 1]);
      if (aligns) {
        const headers = splitTableRow(line);
        const wrap = makeEl(doc, 'div', 'md-table-wrap');
        const table = makeEl(doc, 'table', 'md-table');
        const thead = makeEl(doc, 'thead');
        const htr = makeEl(doc, 'tr');
        headers.forEach((cell, idx) => {
          const th = makeEl(doc, 'th');
          if (aligns[idx]) th.style.textAlign = aligns[idx];
          renderInline(doc, th, cell, childOpts);
          htr.append(th);
        });
        thead.append(htr);
        table.append(thead);

        const tbody = makeEl(doc, 'tbody');
        i += 2;
        while (i < lines.length && lines[i].trim() && lines[i].includes('|')) {
          const cells = splitTableRow(lines[i]);
          const tr = makeEl(doc, 'tr');
          const count = Math.max(headers.length, cells.length);
          for (let c = 0; c < count; c++) {
            const td = makeEl(doc, 'td');
            if (aligns[c]) td.style.textAlign = aligns[c];
            renderInline(doc, td, cells[c] || '', childOpts);
            tr.append(td);
          }
          tbody.append(tr);
          i++;
        }
        table.append(tbody);
        wrap.append(table);
        frag.append(wrap);
        continue;
      }
    }

    // 7. 无序 / 任务列表（- / * / +）
    if (isUnorderedItem(line)) {
      const ul = makeEl(doc, 'ul', 'md-list md-ul');
      while (i < lines.length) {
        const m = isUnorderedItem(lines[i]);
        if (!m) break;
        const li = makeEl(doc, 'li');
        let itemText = m[3];
        const taskMatch = /^\[( |x|X)\]\s+(.*)$/.exec(itemText);
        if (taskMatch) {
          const checked = taskMatch[1].toLowerCase() === 'x';
          li.classList.add('md-task');
          const box = makeEl(doc, 'span', 'md-task-box' + (checked ? ' checked' : ''), checked ? '✓' : '');
          box.setAttribute('aria-hidden', 'true');
          li.append(box);
          itemText = taskMatch[2];
        }
        renderInline(doc, li, itemText, childOpts);
        i++;
        while (i < lines.length && /^\s{2,}[^\s]/.test(lines[i]) && !isUnorderedItem(lines[i]) && !isOrderedItem(lines[i])) {
          li.append(doc.createElement('br'));
          renderInline(doc, li, lines[i].trim(), childOpts);
          i++;
        }
        ul.append(li);
      }
      frag.append(ul);
      continue;
    }

    // 8. 有序列表（1. / 2. ...）
    const olFirst = isOrderedItem(line);
    if (olFirst) {
      const ol = makeEl(doc, 'ol', 'md-list md-ol');
      const startNum = parseInt(olFirst[2], 10);
      if (Number.isFinite(startNum) && startNum !== 1) ol.start = startNum;
      while (i < lines.length) {
        const m = isOrderedItem(lines[i]);
        if (!m) break;
        const li = makeEl(doc, 'li');
        renderInline(doc, li, m[3], childOpts);
        i++;
        while (i < lines.length && /^\s{2,}[^\s]/.test(lines[i]) && !isUnorderedItem(lines[i]) && !isOrderedItem(lines[i])) {
          li.append(doc.createElement('br'));
          renderInline(doc, li, lines[i].trim(), childOpts);
          i++;
        }
        ol.append(li);
      }
      frag.append(ol);
      continue;
    }

    // 9. 普通段落（合并连续非空普通行，保留硬换行）
    const paraLines = [];
    while (i < lines.length && lines[i].trim() && (paraLines.length === 0 || !isBlockStart(lines, i))) {
      paraLines.push(lines[i]);
      i++;
    }
    const p = makeEl(doc, 'p', 'md-p');
    paraLines.forEach((pl, idx) => {
      if (idx > 0) p.append(doc.createElement('br'));
      renderInline(doc, p, pl, childOpts);
    });
    frag.append(p);
  }

  container.replaceChildren(frag);
  container.classList.add('md-rendered');
  return container;
}
