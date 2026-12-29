// 纯 DOM 构造的零依赖安全 Markdown + 数学公式渲染器（严禁 innerHTML，全部文本以 TextNode 写入防 XSS）。

const LATEX_SYMBOLS = {
  alpha: 'α', beta: 'β', gamma: 'γ', delta: 'δ', epsilon: 'ε', varepsilon: 'ε',
  zeta: 'ζ', eta: 'η', theta: 'θ', vartheta: 'θ', iota: 'ι', kappa: 'κ',
  lambda: 'λ', mu: 'μ', nu: 'ν', xi: 'ξ', pi: 'π', rho: 'ρ', sigma: 'σ',
  tau: 'τ', upsilon: 'υ', phi: 'φ', varphi: 'φ', chi: 'χ', psi: 'ψ', omega: 'ω',
  Gamma: 'Γ', Delta: 'Δ', Theta: 'Θ', Lambda: 'Λ', Xi: 'Ξ', Pi: 'Π',
  Sigma: 'Σ', Phi: 'Φ', Psi: 'Ψ', Omega: 'Ω',
  le: '≤', leq: '≤', ge: '≥', geq: '≥', ne: '≠', neq: '≠',
  approx: '≈', equiv: '≡', sim: '∼', cong: '≅', propto: '∝',
  times: '×', cdot: '·', div: '÷', pm: '±', mp: '∓', infty: '∞',
  angle: '∠', perp: '⊥', parallel: '∥', triangle: '△', circ: '°', degree: '°',
  therefore: '∴', because: '∵', in: '∈', notin: '∉', subset: '⊂', subseteq: '⊆',
  cup: '∪', cap: '∩', emptyset: '∅', varnothing: '∅',
  partial: '∂', nabla: '∇', forall: '∀', exists: '∃', sum: '∑', int: '∫', prod: '∏',
  Rightarrow: '⇒', implies: '⇒', Leftarrow: '⇐', Leftrightarrow: '⇔', iff: '⇔',
  rightarrow: '→', to: '→', leftarrow: '←', leftrightarrow: '↔',
  left: '', right: '', big: '', Big: '', bigg: '', Bigg: '',
  displaystyle: '', textstyle: '', quad: ' ', qquad: '  '
};

function makeEl(doc, tag, cls = '', text = null) {
  const node = doc.createElement(tag);
  if (cls) node.className = cls;
  if (text != null) node.textContent = text;
  return node;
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

function normalizeMathString(raw) {
  let s = String(raw || '')
    .replace(/\\(?:text|mathrm|mathbf|mathit|operatorname|boldsymbol)\{([^{}]*)\}/g, '$1')
    .replace(/<==>/g, '⇔').replace(/<=>/g, '⇔')
    .replace(/==>/g, '⇒').replace(/=>/g, '⇒')
    .replace(/<=/g, '≤').replace(/>=/g, '≥').replace(/!=/g, '≠')
    .replace(/->/g, '→').replace(/<-/g, '←').replace(/\+-/g, '±')
    .replace(/\\\|/g, '∥').replace(/\\[,;:]/g, ' ').replace(/\\!/g, '');
  s = s.replace(/\\([A-Za-z]+)/g, (full, cmd) => {
    if (cmd === 'frac' || cmd === 'dfrac' || cmd === 'tfrac' || cmd === 'sqrt') return full;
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
    if (s.startsWith('\\frac', i) || s.startsWith('\\dfrac', i) || s.startsWith('\\tfrac', i)) {
      flush();
      const cmdLen = s[i + 1] === 'f' ? 5 : 6;
      const num = readBraced(s, i + cmdLen);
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
    if (s.startsWith('\\sqrt', i)) {
      flush();
      const inner = readBraced(s, i + 5);
      const wrap = makeEl(doc, 'span', 'm-sqrt');
      wrap.append(makeEl(doc, 'span', 'm-sqrt-sign', '√'));
      const rad = makeEl(doc, 'span', 'm-sqrt-body');
      appendMathNodes(doc, rad, inner.content);
      wrap.append(rad);
      parent.append(wrap);
      i = inner.next;
      continue;
    }
    if (s[i] === '^' || s[i] === '_') {
      flush();
      const isSup = s[i] === '^';
      const script = readBraced(s, i + 1);
      const el = makeEl(doc, isSup ? 'sup' : 'sub', isSup ? 'm-sup' : 'm-sub');
      appendMathNodes(doc, el, script.content);
      parent.append(el);
      i = script.next;
      continue;
    }
    // 紧凑行内分数如 1/2、a/b（避免误伤长词）
    if (s[i] === '/' && buf && /[0-9A-Za-z)]$/.test(buf) && i + 1 < s.length && /[0-9A-Za-z(]/.test(s[i + 1])) {
      const mNum = buf.match(/(\([^()]+\)|[0-9]+|[A-Za-z])$/);
      const tail = s.slice(i + 1);
      const mDen = tail.match(/^(\([^()]+\)|[0-9]+|[A-Za-z])/);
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

function safeHref(raw) {
  try {
    const u = new URL(String(raw || '').trim());
    if (u.protocol === 'http:' || u.protocol === 'https:' || u.protocol === 'mailto:') return u.href;
  } catch {}
  return null;
}

/** 将行内 Markdown（代码、数学公式、加粗、斜体、删除线、链接）安全渲染为 DOM 子节点。 */
function renderInline(doc, parent, text, opts = {}) {
  const s = String(text || '');
  if (!s) return;
  const pattern = /`([^`\n]+)`|\$\$([^\n$]+?)\$\$|\$([^\n$]+?)\$|\\\((.+?)\\\)|\*\*\*([^*\n]+?)\*\*\*|\*\*([^*\n]+?)\*\*|__([^_\n]+?)__|~~([^~\n]+?)~~|\*([^*\n]+?)\*|\[([^\]\n]+)\]\(([^)\s]+)\)/g;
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
    } else if (m[5] != null) {
      const strong = makeEl(doc, 'strong');
      const em = makeEl(doc, 'em');
      renderInline(doc, em, m[5], opts);
      strong.append(em);
      parent.append(strong);
    } else if (m[6] != null || m[7] != null) {
      const strong = makeEl(doc, 'strong');
      renderInline(doc, strong, m[6] ?? m[7], opts);
      parent.append(strong);
    } else if (m[8] != null) {
      const del = makeEl(doc, 'del');
      renderInline(doc, del, m[8], opts);
      parent.append(del);
    } else if (m[9] != null) {
      const em = makeEl(doc, 'em');
      renderInline(doc, em, m[9], opts);
      parent.append(em);
    } else if (m[10] != null && m[11] != null) {
      const href = safeHref(m[11]);
      if (href) {
        const a = makeEl(doc, 'a', 'md-link');
        a.href = href;
        a.target = '_blank';
        a.rel = 'noopener noreferrer';
        renderInline(doc, a, m[10], opts);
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

/**
 * 将完整或流式 Markdown 渲染到目标容器（纯安全 DOM，支持标题、分隔线、有序/无序/任务列表、引用、表格、围栏代码块与公式）。
 */
export function renderMarkdownInto(container, rawText, opts = {}) {
  const doc = container.ownerDocument || document;
  const text = String(rawText || '').replace(/\r\n?/g, '\n');
  const frag = doc.createDocumentFragment();
  const lines = text.split('\n');
  let i = 0;

  while (i < lines.length) {
    const line = lines[i];
    if (!line.trim()) {
      i++;
      continue;
    }

    // 1. 围栏代码块（同时兼容流式阶段尚未闭合的代码围栏）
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
        const wrap = makeEl(doc, 'div', 'thread-code');
        const head = makeEl(doc, 'div', 'thread-code-tools');
        head.append(makeEl(doc, 'span', 'truncate', lang || '代码'));
        wrap.append(head, makeEl(doc, 'pre', '', codeStr));
        frag.append(wrap);
      }
      continue;
    }

    // 2. 独立数学块（$$...$$ 或 \[...\]）
    if (/^\s*\$\$/.test(line)) {
      const rest = line.trim().slice(2);
      if (rest.endsWith('$$') && rest.length >= 2) {
        const block = makeEl(doc, 'div', 'md-math-block');
        appendMathNodes(doc, block, rest.slice(0, -2).trim());
        frag.append(block);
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
      const block = makeEl(doc, 'div', 'md-math-block');
      appendMathNodes(doc, block, mathLines.join(' ').trim());
      frag.append(block);
      continue;
    }
    if (/^\s*\\\[/.test(line)) {
      const rest = line.trim().slice(2);
      if (rest.endsWith('\\]')) {
        const block = makeEl(doc, 'div', 'md-math-block');
        appendMathNodes(doc, block, rest.slice(0, -2).trim());
        frag.append(block);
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
      const block = makeEl(doc, 'div', 'md-math-block');
      appendMathNodes(doc, block, mathLines.join(' ').trim());
      frag.append(block);
      continue;
    }

    // 3. 标题（# ~ ######）
    const headingMatch = isHeading(line);
    if (headingMatch) {
      const level = Math.min(6, Math.max(1, headingMatch[1].length));
      const h = makeEl(doc, 'h' + level, 'md-h md-h' + level);
      renderInline(doc, h, headingMatch[2], opts);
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

    // 5. 引用块（> ...）
    if (/^\s*>\s?/.test(line)) {
      const quoteLines = [];
      while (i < lines.length && /^\s*>\s?/.test(lines[i])) {
        quoteLines.push(lines[i].replace(/^\s*>\s?/, ''));
        i++;
      }
      const bq = makeEl(doc, 'blockquote', 'md-quote');
      renderMarkdownInto(bq, quoteLines.join('\n'), opts);
      frag.append(bq);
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
          renderInline(doc, th, cell, opts);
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
            renderInline(doc, td, cells[c] || '', opts);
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
        renderInline(doc, li, itemText, opts);
        i++;
        // 吸收缩进续行
        while (i < lines.length && /^\s{2,}[^\s]/.test(lines[i]) && !isUnorderedItem(lines[i]) && !isOrderedItem(lines[i])) {
          li.append(doc.createElement('br'));
          renderInline(doc, li, lines[i].trim(), opts);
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
        renderInline(doc, li, m[3], opts);
        i++;
        while (i < lines.length && /^\s{2,}[^\s]/.test(lines[i]) && !isUnorderedItem(lines[i]) && !isOrderedItem(lines[i])) {
          li.append(doc.createElement('br'));
          renderInline(doc, li, lines[i].trim(), opts);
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
      renderInline(doc, p, pl, opts);
    });
    frag.append(p);
  }

  container.replaceChildren(frag);
  container.classList.add('md-rendered');
  return container;
}
