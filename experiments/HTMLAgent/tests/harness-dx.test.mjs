import { test } from 'node:test';
import assert from 'node:assert/strict';
import vm from 'node:vm';
import {
  getBuiltinRuntimeCode,
  listBuiltinRuntimes,
  AUTO_MATH_RUNTIME_CODE
} from '../src/runtimes.js';
import {
  bundleVirtualFiles,
  stripExternalKatexCDN,
  hasMathOrKatexHints,
  injectOfflineAutoMath
} from '../src/compiler.js';
import {
  fromHTML,
  fromFiles,
  materialize,
  materializeOffline,
  projectStats,
  canWriteDocumentPolicy
} from '../src/project.js';
import {
  buildVisualAuditScript,
  buildInteractiveSweepScript,
  classroomChecks
} from '../src/dsh-plugins/checks.js';
import {
  actions,
  checkActions,
  expandBrowserActions
} from '../src/browser-actions.js';
import {
  searchFiles,
  replaceInFiles,
  applyLineEdits,
  replaceLines,
  insertAtLine,
  appendOrReplaceChunk,
  applyEdits
} from '../src/edits.js';
import { BASE_TOKENS_CSS, createScaffold } from '../src/scaffolds.js';
import { DESIGN_CONSTITUTION, MODERN_BLANK_HTML } from '../src/design-system.js';
import { runAgent, runTask, normalizeSuiteAction, suiteCheckKey } from '../src/agent.js';
import { normalizedHarness } from '../src/harness.js';

// ---------------------------------------------------------------------------
// 轻量高保真 DOM 沙盒（支持 innerHTML 解析、TreeWalker、MutationObserver、
// closest/matches/querySelectorAll、getComputedStyle、getBoundingClientRect、
// <details> toggle 事件与离线 KaTeX 执行），用于在纯 Node 环境中真实运行浏览器代码。
// ---------------------------------------------------------------------------
function createMiniDOM(viewport = { width: 1194, height: 834 }) {
  const observers = new Set();
  const docListeners = new Map();
  const winListeners = new Map();

  function notifyObservers(record) {
    for (const ob of observers) {
      if (!ob.active) continue;
      if (ob.root === record.target || ob.root.contains(record.target)) {
        ob.queue.push(record);
        if (!ob.scheduled) {
          ob.scheduled = true;
          Promise.resolve().then(() => {
            ob.scheduled = false;
            if (!ob.active || !ob.queue.length) return;
            const batch = ob.queue.splice(0, ob.queue.length);
            ob.cb(batch, ob);
          });
        }
      }
    }
  }

  class MiniEvent {
    constructor(type, opts = {}) {
      this.type = type;
      this.bubbles = !!opts.bubbles;
      this.target = null;
    }
  }

  class MiniNode {
    constructor(nodeType) {
      this.nodeType = nodeType;
      this.parentNode = null;
      this.childNodes = [];
    }
    get parentElement() {
      return this.parentNode && this.parentNode.nodeType === 1 ? this.parentNode : null;
    }
    get firstChild() { return this.childNodes[0] || null; }
    get lastChild() { return this.childNodes[this.childNodes.length - 1] || null; }
    get previousSibling() {
      if (!this.parentNode) return null;
      const idx = this.parentNode.childNodes.indexOf(this);
      return idx > 0 ? this.parentNode.childNodes[idx - 1] : null;
    }
    get nextSibling() {
      if (!this.parentNode) return null;
      const idx = this.parentNode.childNodes.indexOf(this);
      return idx >= 0 && idx < this.parentNode.childNodes.length - 1 ? this.parentNode.childNodes[idx + 1] : null;
    }
    get isConnected() {
      let cur = this;
      while (cur) {
        if (cur === doc.documentElement) return true;
        cur = cur.parentNode;
      }
      return false;
    }
    contains(other) {
      let cur = other;
      while (cur) {
        if (cur === this) return true;
        cur = cur.parentNode;
      }
      return false;
    }
    appendChild(child) {
      if (child.nodeType === 11) {
        const items = child.childNodes.slice();
        for (const it of items) this.appendChild(it);
        return child;
      }
      if (child.parentNode) child.parentNode.removeChild(child);
      child.parentNode = this;
      this.childNodes.push(child);
      if (this.nodeType === 1) notifyObservers({ type: 'childList', target: this, addedNodes: [child] });
      return child;
    }
    removeChild(child) {
      const idx = this.childNodes.indexOf(child);
      if (idx >= 0) {
        this.childNodes.splice(idx, 1);
        child.parentNode = null;
      }
      return child;
    }
    replaceChild(newChild, oldChild) {
      const idx = this.childNodes.indexOf(oldChild);
      if (idx < 0) return oldChild;
      const added = newChild.nodeType === 11 ? newChild.childNodes.slice() : [newChild];
      if (newChild.nodeType === 11) newChild.childNodes.length = 0;
      for (const n of added) {
        if (n.parentNode) n.parentNode.removeChild(n);
        n.parentNode = this;
      }
      oldChild.parentNode = null;
      this.childNodes.splice(idx, 1, ...added);
      if (this.nodeType === 1) notifyObservers({ type: 'childList', target: this, addedNodes: added });
      return oldChild;
    }
  }

  class MiniText extends MiniNode {
    constructor(val = '') {
      super(3);
      this._v = String(val);
    }
    get nodeValue() { return this._v; }
    set nodeValue(v) {
      this._v = String(v);
      notifyObservers({ type: 'characterData', target: this });
    }
    get textContent() { return this._v; }
    set textContent(v) { this.nodeValue = v; }
  }

  class MiniFragment extends MiniNode {
    constructor() { super(11); }
  }

  function matchSingleSelector(el, sel) {
    const s = sel.trim();
    if (!s || el.nodeType !== 1) return false;
    if (s === '*') return true;
    const parts = s.split(/\s+/);
    if (parts.length > 1) {
      if (!matchSimple(el, parts[parts.length - 1])) return false;
      let cur = el.parentElement;
      for (let i = parts.length - 2; i >= 0; i--) {
        while (cur && !matchSimple(cur, parts[i])) cur = cur.parentElement;
        if (!cur) return false;
        cur = cur.parentElement;
      }
      return true;
    }
    return matchSimple(el, s);
  }

  function matchSimple(el, simple) {
    let rest = simple.trim();
    if (!rest) return false;
    // 处理 :not(...)
    const notMatches = [];
    rest = rest.replace(/:not\(([^)]+)\)/g, (_, inner) => {
      notMatches.push(inner);
      return '';
    });
    for (const neg of notMatches) {
      if (matchSimple(el, neg)) return false;
    }
    // 解析 tag / #id / .class / [attr] / [attr=val]
    const tokens = rest.match(/^[a-zA-Z0-9-]+|#[a-zA-Z0-9_-]+|\.[a-zA-Z0-9_-]+|\[[^\]]+\]/g);
    if (!tokens || tokens.join('') !== rest) return false;
    for (const tk of tokens) {
      if (tk[0] === '#') {
        if (el.id !== tk.slice(1)) return false;
      } else if (tk[0] === '.') {
        if (!el.classList.contains(tk.slice(1))) return false;
      } else if (tk[0] === '[') {
        const inner = tk.slice(1, -1);
        const eq = inner.indexOf('=');
        if (eq < 0) {
          if (!el.hasAttribute(inner)) return false;
        } else {
          const k = inner.slice(0, eq).trim();
          const v = inner.slice(eq + 1).trim().replace(/^["']|["']$/g, '');
          if (el.getAttribute(k) !== v) return false;
        }
      } else {
        if (el.localName !== tk.toLowerCase()) return false;
      }
    }
    return true;
  }

  function matchesSelectorList(el, selectorList) {
    return String(selectorList || '').split(',').some(part => matchSingleSelector(el, part));
  }

  function decodeEntities(s) {
    return s
      .replace(/&lt;/g, '<')
      .replace(/&gt;/g, '>')
      .replace(/&quot;/g, '"')
      .replace(/&#39;/g, "'")
      .replace(/&amp;/g, '&');
  }

  let autoLayoutY = 80;
  function parseHTMLInto(parent, html) {
    parent.childNodes.length = 0;
    const voidTags = new Set(['br', 'hr', 'img', 'input', 'meta', 'link', 'path', 'line', 'circle', 'rect']);
    const stack = [parent];
    const re = /<!--[\s\S]*?-->|<\/([a-zA-Z][a-zA-Z0-9-]*)\s*>|<([a-zA-Z][a-zA-Z0-9-]*)((?:\s+[^>"'=]+(?:\s*=\s*(?:"[^"]*"|'[^']*'|[^\s"'=<>`]+))?)*)\s*(\/?)>|([^<]+|<)/g;
    let m;
    while ((m = re.exec(html)) !== null) {
      const top = stack[stack.length - 1];
      if (m[0].startsWith('<!--')) continue;
      if (m[1]) {
        const closeTag = m[1].toLowerCase();
        for (let i = stack.length - 1; i > 0; i--) {
          if (stack[i].localName === closeTag) {
            stack.length = i;
            break;
          }
        }
      } else if (m[2]) {
        const tag = m[2].toLowerCase();
        const el = doc.createElement(tag);
        const attrs = m[3] || '';
        const attrRe = /([a-zA-Z_:][a-zA-Z0-9_.:-]*)(?:\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s"'=<>`]+)))?/g;
        let am;
        while ((am = attrRe.exec(attrs)) !== null) {
          const val = am[2] ?? am[3] ?? am[4] ?? '';
          el.setAttribute(am[1], decodeEntities(val));
        }
        el.parentNode = top;
        top.childNodes.push(el);
        if (!m[4] && !voidTags.has(tag)) stack.push(el);
      } else if (m[5]) {
        const text = decodeEntities(m[5]);
        if (top.lastChild && top.lastChild.nodeType === 3) {
          top.lastChild._v += text;
        } else {
          const txt = new MiniText(text);
          txt.parentNode = top;
          top.childNodes.push(txt);
        }
      }
    }
    if (parent.nodeType === 1) {
      notifyObservers({ type: 'childList', target: parent, addedNodes: parent.childNodes.slice() });
    }
  }

  function serializeNode(node) {
    if (node.nodeType === 3) {
      return node.nodeValue.replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;');
    }
    if (node.nodeType !== 1) return '';
    const attrs = [...node._attrs.entries()].map(([k, v]) => ` ${k}="${String(v).replace(/"/g, '&quot;')}"`).join('');
    const inner = node.childNodes.map(serializeNode).join('');
    return `<${node.localName}${attrs}>${inner}</${node.localName}>`;
  }

  class MiniElement extends MiniNode {
    constructor(tag) {
      super(1);
      this.localName = String(tag).toLowerCase();
      this.tagName = this.localName.toUpperCase();
      this.namespaceURI = this.localName === 'svg' ? 'http://www.w3.org/2000/svg' : 'http://www.w3.org/1999/xhtml';
      this._attrs = new Map();
      this._listeners = new Map();
      this._style = { display: 'block', visibility: 'visible', opacity: '1', fontSize: '15px', position: 'static', pointerEvents: 'auto' };
      const y = autoLayoutY;
      autoLayoutY += 56;
      this._rect = { x: 20, y, left: 20, top: y, right: 220, bottom: y + 40, width: 200, height: 40 };
      this.disabled = false;
      if (this.localName === 'details') this._open = false;
      this.classList = {
        contains: c => this.className.split(/\s+/).includes(c),
        add: c => {
          const set = new Set(this.className.split(/\s+/).filter(Boolean));
          set.add(c);
          this.className = [...set].join(' ');
        },
        remove: c => {
          const set = new Set(this.className.split(/\s+/).filter(Boolean));
          set.delete(c);
          this.className = [...set].join(' ');
        }
      };
    }
    get open() { return this.localName === 'details' ? !!this._open : undefined; }
    set open(v) {
      if (this.localName !== 'details') return;
      this._open = !!v;
      if (this._open) this._attrs.set('open', '');
      else this._attrs.delete('open');
    }
    get id() { return this._attrs.get('id') || ''; }
    set id(v) { this._attrs.set('id', String(v)); }
    get className() { return this._attrs.get('class') || ''; }
    set className(v) { this._attrs.set('class', String(v)); }
    get children() { return this.childNodes.filter(n => n.nodeType === 1); }
    get style() { return this._style; }
    setRect(r) {
      const x = r.x ?? r.left ?? 0;
      const y = r.y ?? r.top ?? 0;
      const w = r.width ?? ((r.right ?? x) - x);
      const h = r.height ?? ((r.bottom ?? y) - y);
      this._rect = { x, y, left: x, top: y, right: x + w, bottom: y + h, width: w, height: h };
      return this;
    }
    setStyle(patch) { Object.assign(this._style, patch); return this; }
    getBoundingClientRect() { return { ...this._rect }; }
    getAttribute(k) { return this._attrs.has(k) ? this._attrs.get(k) : null; }
    hasAttribute(k) { return this._attrs.has(k); }
    setAttribute(k, v) {
      this._attrs.set(k, String(v));
      if (k === 'open' && this.localName === 'details') this._open = true;
      if (k === 'disabled') this.disabled = true;
    }
    removeAttribute(k) {
      this._attrs.delete(k);
      if (k === 'open' && this.localName === 'details') this._open = false;
      if (k === 'disabled') this.disabled = false;
    }
    get textContent() {
      let out = '';
      for (const c of this.childNodes) out += c.textContent;
      return out;
    }
    set textContent(v) {
      this.childNodes.length = 0;
      const txt = new MiniText(v);
      txt.parentNode = this;
      this.childNodes.push(txt);
      notifyObservers({ type: 'childList', target: this, addedNodes: [txt] });
    }
    get innerHTML() { return this.childNodes.map(serializeNode).join(''); }
    set innerHTML(html) { parseHTMLInto(this, String(html || '')); }
    matches(sel) { return matchesSelectorList(this, sel); }
    closest(sel) {
      let cur = this;
      while (cur && cur.nodeType === 1) {
        if (matchesSelectorList(cur, sel)) return cur;
        cur = cur.parentElement;
      }
      return null;
    }
    querySelectorAll(sel) {
      const out = [];
      const walk = n => {
        for (const c of n.childNodes) {
          if (c.nodeType === 1) {
            if (matchesSelectorList(c, sel)) out.push(c);
            walk(c);
          }
        }
      };
      walk(this);
      return out;
    }
    querySelector(sel) { return this.querySelectorAll(sel)[0] || null; }
    addEventListener(type, fn) {
      if (!this._listeners.has(type)) this._listeners.set(type, new Set());
      this._listeners.get(type).add(fn);
    }
    dispatchEvent(ev) {
      ev.target = this;
      const capDoc = docListeners.get(ev.type + ':cap');
      if (capDoc) for (const fn of capDoc) fn(ev);
      const local = this._listeners.get(ev.type);
      if (local) for (const fn of local) fn(ev);
      return true;
    }
    click() {
      if (this.disabled) return;
      this.dispatchEvent(new MiniEvent('click', { bubbles: true }));
    }
  }

  class MiniMutationObserver {
    constructor(cb) {
      this.cb = cb;
      this.active = false;
      this.root = null;
      this.queue = [];
      this.scheduled = false;
    }
    observe(root) {
      this.root = root;
      this.active = true;
      observers.add(this);
    }
    disconnect() {
      this.active = false;
      this.queue.length = 0;
      observers.delete(this);
    }
  }

  const htmlEl = new MiniElement('html');
  const bodyEl = new MiniElement('body');
  htmlEl.appendChild(bodyEl);

  const doc = {
    documentElement: htmlEl,
    body: bodyEl,
    readyState: 'complete',
    createElement: tag => new MiniElement(tag),
    createTextNode: text => new MiniText(text),
    createDocumentFragment: () => new MiniFragment(),
    querySelectorAll: sel => htmlEl.querySelectorAll(sel),
    querySelector: sel => htmlEl.querySelector(sel),
    createTreeWalker(root, whatToShow) {
      const nodes = [];
      const walk = n => {
        for (const c of n.childNodes) {
          if (whatToShow === 4 && c.nodeType === 3) nodes.push(c);
          if (c.nodeType === 1) walk(c);
        }
      };
      walk(root);
      let idx = 0;
      return { nextNode: () => (idx < nodes.length ? nodes[idx++] : null) };
    },
    addEventListener(type, fn, capture) {
      const key = type + (capture ? ':cap' : '');
      if (!docListeners.has(key)) docListeners.set(key, new Set());
      docListeners.get(key).add(fn);
    },
    removeEventListener(type, fn, capture) {
      docListeners.get(type + (capture ? ':cap' : ''))?.delete(fn);
    }
  };

  let scrollX = 0, scrollY = 0;
  const win = {
    document: doc,
    innerWidth: viewport.width,
    innerHeight: viewport.height,
    get scrollX() { return scrollX; },
    get scrollY() { return scrollY; },
    scrollTo(x, y) { scrollX = x; scrollY = y; },
    getComputedStyle(el) {
      const st = el?._style || {};
      return {
        display: st.display || 'block',
        visibility: st.visibility || 'visible',
        opacity: st.opacity ?? '1',
        fontSize: st.fontSize || '15px',
        position: st.position || 'static',
        pointerEvents: st.pointerEvents || 'auto'
      };
    },
    MutationObserver: MiniMutationObserver,
    NodeFilter: { SHOW_TEXT: 4 },
    Event: MiniEvent,
    setTimeout,
    clearTimeout,
    requestAnimationFrame: fn => setTimeout(() => fn(Date.now()), 0),
    cancelAnimationFrame: id => clearTimeout(id),
    addEventListener(type, fn) {
      if (!winListeners.has(type)) winListeners.set(type, new Set());
      winListeners.get(type).add(fn);
    },
    removeEventListener(type, fn) {
      winListeners.get(type)?.delete(fn);
    },
    console: { log: () => {}, warn: () => {}, error: () => {} }
  };
  win.window = win;
  win.self = win;
  win.globalThis = win;

  const ctx = vm.createContext(win);
  return { ctx, win, doc, body: bodyEl, MiniEvent };
}

function loadOfflineMathInDOM(dom) {
  const katexCode = getBuiltinRuntimeCode('katex');
  assert.ok(katexCode && katexCode.length > 50_000, '本地离线 katex.min.js 必须可用');
  vm.runInContext(katexCode, dom.ctx);
  vm.runInContext(AUTO_MATH_RUNTIME_CODE, dom.ctx);
  return dom.win.InkBridgeMath;
}

// ===========================================================================
// 痛点 1 & 6：100% 离线 KaTeX 统一 + 动态 DOM 自动渲染 + 容错自愈
// ===========================================================================

test('痛点 1 & 6：剥离外链 CDN KaTeX 并幂等注入 100% 离线 KaTeX + window.InkBridgeMath', () => {
  assert.equal(listBuiltinRuntimes().length, 5);
  const cdnHtml = `<!doctype html><html><head>
    <link rel="stylesheet" href="https://cdn.jsdelivr.net/npm/katex@0.16.9/dist/katex.min.css">
    <script src="https://cdnjs.cloudflare.com/ajax/libs/KaTeX/0.16.9/katex.min.js"></script>
  </head><body><p>离心率 $e = c/a$，且 \\frac{x^2}{a^2} + \\frac{y^2}{b^2} = 1</p></body></html>`;

  const stripped = stripExternalKatexCDN(cdnHtml);
  assert.equal(stripped.stripped, true);
  assert.ok(!/cdn\.jsdelivr\.net|cdnjs\.cloudflare\.com/i.test(stripped.html));

  const bundled = bundleVirtualFiles({ 'index.html': cdnHtml, 'app.js': 'window.__ok = !!window.InkBridgeMath;' });
  assert.ok(!/cdn\.jsdelivr\.net|cdnjs\.cloudflare\.com/i.test(bundled.html), '打包产物严禁残留外链 KaTeX CDN');
  assert.ok(bundled.html.includes('data-ink-runtime="inkbridge-math"'));
  assert.ok(bundled.html.includes('data-ink-bundle="runtime:katex-css"'));
  assert.ok(bundled.html.includes('data-ink-runtime="katex"'));
  // 运行时注入顺序：katex 必须在 inkbridge-math 与用户脚本之前
  assert.ok(bundled.html.indexOf('data-ink-runtime="katex"') < bundled.html.indexOf('data-ink-runtime="inkbridge-math"'));

  // 单文件 materialize 与 materializeOffline 契约
  const plainProj = fromHTML('plain.html', '<html><body><h1>纯语文课文</h1><p>没有数学公式</p></body></html>');
  assert.equal(hasMathOrKatexHints(plainProj.source), false);
  assert.equal(materializeOffline(plainProj, { onlyIfNeeded: true }), materialize(plainProj));

  const mathProj = fromHTML('math.html', cdnHtml);
  const once = materializeOffline(mathProj, { onlyIfNeeded: true });
  const twice = injectOfflineAutoMath(once, { onlyIfNeeded: true });
  assert.ok(once.includes('data-ink-runtime="inkbridge-math"'));
  assert.ok(!/cdn\.jsdelivr\.net|cdnjs\.cloudflare\.com/i.test(once));
  assert.equal(twice, once, 'injectOfflineAutoMath 必须严格幂等');
});

test('痛点 1 & 6：window.InkBridgeMath 真实离线 KaTeX 渲染动态 DOM、<details>、双套脱壳与非数学安全保护', async () => {
  const dom = createMiniDOM();
  dom.body.innerHTML = `
    <main>
      <p id="static-p">离心率 $e = c/a$，焦距 $2c$，范围 $0 < e < 1$</p>
      <p id="bare-p">游离命令 \\frac{3}{5} 与 \\sqrt{3}，简写 3/5、c/a、√3/2、3/4x、x^2、a_1、2^(32-n)、log_2 n、N_主机，关系 a <= b != c <==> d >= 0</p>
      <pre id="code-pre"><code>const x = 3/5; const y = x^2; const f = "$a/b$";</code></pre>
      <svg id="fig"><text>3/5</text></svg>
      <p id="safe-p" data-expr="3/5">价格 $5 与 $12.50，网址 https://example.com/3/5，路径 ./styles/app.css，日期 2026/12/28，第 1/20 页，比例 1 / 3，速度 5 m/s 与 60 km/h，接口 I/O、TCP/IP、CSMA/CD、24/7，变量 sys_read、Open_Count、PCB_A、TIME_WAIT</p>
      <span class="page-num" id="pg-badge">1/20</span>
      <details id="d1"><summary>展开变式解析</summary><div id="d1-body">变式答案：\\frac{\\sqrt{3}}{2} 且 e = c/a</div></details>
      <div id="dyn"></div>
    </main>
  `;

  const math = loadOfflineMathInDOM(dom);
  assert.equal(math.hasKatex(), true);
  assert.equal(math.__v, 1);

  // 二次执行运行时代码必须幂等
  vm.runInContext(AUTO_MATH_RUNTIME_CODE, dom.ctx);
  assert.equal(dom.win.InkBridgeMath, math);

  // 1) 静态首屏已渲染为真实 .katex，无裸定界符
  const staticP = dom.doc.querySelector('#static-p');
  assert.ok(staticP.querySelectorAll('.katex').length >= 3, '静态首屏应渲染出真实 .katex 节点');
  assert.ok(!staticP.textContent.includes('$'));

  // 2) 游离 LaTeX、安全斜杠分数、上下标、对数与关系符全部自动渲染，且 3/4x 不吞 x
  const bareP = dom.doc.querySelector('#bare-p');
  assert.ok(bareP.querySelectorAll('.katex').length >= 10);
  const barePlainText = bareP.childNodes.filter(n => n.nodeType === 3).map(n => n.nodeValue).join('');
  assert.ok(!/\\frac|\\sqrt|\b3\/5\b|\bc\/a\b|√3\/2|\bx\^2\b|\ba_1\b|<=|>=|!=|<==>/.test(barePlainText), '非 .katex 文本节点不得残留未渲染公式: ' + barePlainText);
  assert.ok(barePlainText.includes('≤') && barePlainText.includes('≥') && barePlainText.includes('≠') && barePlainText.includes('⇔'));
  assert.ok(bareP.innerHTML.includes('</span>x'), '3/4x 分母仅取数字 4，不吞紧邻变量 x');

  // 3) 严格跳过 code/pre/svg 与所有非数学安全白名单，且不伤及 HTML 属性
  const codePre = dom.doc.querySelector('#code-pre');
  assert.equal(codePre.querySelectorAll('.katex').length, 0);
  assert.ok(codePre.textContent.includes('3/5') && codePre.textContent.includes('x^2') && codePre.textContent.includes('$a/b$'));
  assert.equal(dom.doc.querySelector('#fig').querySelectorAll('.katex').length, 0);

  const safeP = dom.doc.querySelector('#safe-p');
  assert.equal(safeP.getAttribute('data-expr'), '3/5', '严禁修改 HTML 属性');
  assert.equal(safeP.querySelectorAll('.katex').length, 0, '货币/URL/路径/日期/页码/单位/缩写/代码标识符不得误转为公式');
  assert.ok(safeP.textContent.includes('$5') && safeP.textContent.includes('$12.50'));
  assert.ok(safeP.textContent.includes('https://example.com/3/5'));
  assert.ok(safeP.textContent.includes('2026/12/28'));
  assert.ok(safeP.textContent.includes('1/20'));
  assert.ok(safeP.textContent.includes('I/O') && safeP.textContent.includes('TCP/IP') && safeP.textContent.includes('sys_read'));
  assert.equal(dom.doc.querySelector('#pg-badge').querySelectorAll('.katex').length, 0);

  // 4) 动态插入 DOM（切页签 / 规律菜单场景）通过 MutationObserver + flush 自动渲染
  const dyn = dom.doc.querySelector('#dyn');
  const card = dom.doc.createElement('p');
  card.innerHTML = '动态规律：双曲线渐近线 $y = \\pm \\frac{b}{a}x$，以及二次误套 $' + math.tex('c/a') + '$ 与带空格误套 $ ' + math.tex('x^2') + ' $';
  dyn.appendChild(card);
  await new Promise(r => setTimeout(r, 15));
  math.flush();
  assert.ok(card.querySelectorAll('.katex').length >= 3);
  assert.ok(!card.textContent.includes('$'), '动态插入及双套 $tex()$ 必须自动脱壳无残留 $');

  // 5) 展开 <details> 动态插入变式解析并触发 toggle 事件
  const d1 = dom.doc.querySelector('#d1');
  d1.open = true;
  const extra = dom.doc.createElement('p');
  extra.textContent = '展开后新增：\\frac{2}{3} 与 √3/2';
  d1.appendChild(extra);
  d1.dispatchEvent(new dom.MiniEvent('toggle'));
  await new Promise(r => setTimeout(r, 15));
  math.flush();
  assert.ok(extra.querySelectorAll('.katex').length >= 2);
  const extraPlain = extra.childNodes.filter(n => n.nodeType === 3).map(n => n.nodeValue).join('');
  assert.ok(!extraPlain.includes('\\frac') && !extraPlain.includes('√3/2'), '展开后非 .katex 文本不得残留裸公式: ' + extraPlain);

  // 6) API 幂等与 prose() 自愈
  const rendered = math.tex('\\frac{a}{b}');
  assert.ok(rendered.includes('class="katex"'));
  assert.equal(math.tex('$' + rendered + '$'), rendered, 'tex() 收到已渲染 $tex()$ 必须幂等脱壳');
  const proseOut = math.prose('结论：$' + rendered + '$ 且 e = c/a，跳过 <code>3/5</code>');
  assert.ok(!/\$<span/.test(proseOut) && !/<\/span>\$/.test(proseOut));
  assert.ok(proseOut.includes('<code>3/5</code>'));
});

test('痛点 1 扩展：集合补集、条件竖线与填空横线公式在 KaTeX 与 InkBridgeMath 兜底路径均完整渲染且零原始 TeX 泄漏', () => {
  const sampleHtml = `
    <section id="ch01">
      <p id="q1">集合含 $n$ 个元素。</p>
      <p id="q2">交集：$A\\cap B=\\{x\\mid \\underline{\\hspace{3.2em}}\\}$。</p>
      <p id="q3">补集：$\\complement_U A=\\{x\\mid \\underline{\\hspace{3.2em}}\\}$。</p>
      <p id="q4">符号：$\\emptyset \\subseteq A \\subset B \\supset C \\supseteq \\varnothing$，$\\because x\\in A \\therefore x\\notin \\complement_U A$。</p>
    </section>
  `;
  assert.equal(hasMathOrKatexHints('<p>\\complement_U A=\\{x\\mid \\underline{\\hspace{3.2em}}\\}</p>'), true);

  // 1) KaTeX 离线主路径
  const katexDom = createMiniDOM();
  katexDom.body.innerHTML = sampleHtml;
  const katexMath = loadOfflineMathInDOM(katexDom);
  assert.equal(katexMath.hasKatex(), true);
  assert.equal(katexDom.doc.querySelectorAll('.katex-error').length, 0, 'KaTeX 主路径不得产生 .katex-error');
  for (const id of ['#q1', '#q2', '#q3', '#q4']) {
    const el = katexDom.doc.querySelector(id);
    assert.ok(el.querySelectorAll('.katex').length >= 1, id + ' 应产出真实 .katex 节点');
    const plain = el.childNodes.filter(n => n.nodeType === 3).map(n => n.nodeValue).join('');
    assert.ok(!/[\$\\]/.test(plain), id + ' KaTeX 主路径不得残留 $ 或反斜杠: ' + plain);
  }

  // 2) 无 KaTeX 时 InkBridgeMath 兜底路径（renderFallback）
  const fallbackDom = createMiniDOM();
  fallbackDom.body.innerHTML = sampleHtml;
  vm.runInContext(AUTO_MATH_RUNTIME_CODE, fallbackDom.ctx);
  const fbMath = fallbackDom.win.InkBridgeMath;
  assert.equal(fbMath.hasKatex(), false);
  const q1 = fallbackDom.doc.querySelector('#q1');
  const q2 = fallbackDom.doc.querySelector('#q2');
  const q3 = fallbackDom.doc.querySelector('#q3');
  const q4 = fallbackDom.doc.querySelector('#q4');
  assert.ok(q1.querySelectorAll('.katex-fallback').length === 1);
  assert.ok(q2.innerHTML.includes('∩') && q2.innerHTML.includes('∣') && q2.innerHTML.includes('class="m-ul"') && q2.innerHTML.includes('width:3.2em'));
  assert.ok(q3.innerHTML.includes('∁<sub class="m-sub">U</sub>') && q3.innerHTML.includes('∣') && q3.innerHTML.includes('class="m-ul"') && q3.innerHTML.includes('width:3.2em'));
  assert.ok(q4.innerHTML.includes('∅') && q4.innerHTML.includes('⊃') && q4.innerHTML.includes('⊇') && q4.innerHTML.includes('∵') && q4.innerHTML.includes('∴') && q4.innerHTML.includes('∁'));
  for (const el of [q1, q2, q3, q4]) {
    assert.ok(!/[\$\\]/.test(el.textContent), '兜底路径不得残留原始 TeX 反斜杠或 $: ' + el.textContent);
  }
});

// ===========================================================================
// 痛点 2：全交互态一键自动巡检（Interactive State Sweep）
// ===========================================================================

test('痛点 2：视觉审计与全交互态巡检脚本严格 ≤8000 UTF-16 字符且通过 PreviewPlan 契约校验', () => {
  assert.equal(classroomChecks.length, 3);
  for (const check of classroomChecks) {
    assert.ok(check.script.length <= 8000, `${check.id} 超出 8000 UTF-16 字符上限: ${check.script.length}`);
    assert.ok(Buffer.byteLength(check.script, 'utf8') <= 16000, `${check.id} 超出 16000 UTF-8 字节上限`);
    assert.ok(new Function(check.script), `${check.id} 语法必须合法`);
  }
  const sweepCode = buildInteractiveSweepScript({ maxTabs: 40, maxDetails: 40 });
  assert.ok(sweepCode.length <= 8000, `sweep 超出 8000 UTF-16 字符上限: ${sweepCode.length}`);
  assert.ok(Buffer.byteLength(sweepCode, 'utf8') <= 16000);
  assert.ok(new Function(sweepCode));

  const parsedSweep = actions.parse([{ op: 'sweep', maxTabs: 20, maxDetails: 15 }]);
  checkActions(parsedSweep);
  const expandedSweep = expandBrowserActions(parsedSweep);
  assert.equal(expandedSweep.length, 1);
  assert.equal(expandedSweep[0].op, 'script');
  assert.equal(expandedSweep[0].ms, 2000);
  checkActions(actions.parse(expandedSweep));

  // inkbridge-visual-audit 宏展开为 [静态审计, 全交互态巡检] 两段，均 ≤8000 字符
  const expandedAudit = expandBrowserActions([{ op: 'script', code: classroomChecks[2].script }]);
  assert.equal(expandedAudit.length, 2);
  checkActions(actions.parse(expandedAudit));
});

test('痛点 2：一键巡检捕获隐藏页签/内嵌 <details>/折叠态的裸公式与报错，跳过危险按钮并自动还原初态', async () => {
  const dom = createMiniDOM();
  dom.body.innerHTML = `
    <nav role="tablist">
      <button id="t1" role="tab" aria-selected="true" class="tab active">基础定义</button>
      <button id="t2" role="tab" aria-selected="false" class="tab">离心率技巧</button>
      <button id="t3" role="tab" aria-selected="false" class="tab">动态报错页</button>
      <button id="danger-reset" class="tab">重置全部数据</button>
    </nav>
    <section id="panel-view"><p>椭圆到两焦点距离之和为常数</p></section>
    <details id="outer-d"><summary>独立变式解析</summary><div id="outer-body"></div></details>
    <button id="acc-btn" aria-expanded="false">展开规律说明</button>
    <div id="acc-body" hidden></div>
  `;

  const t1 = dom.doc.querySelector('#t1').setRect({ x: 20, y: 10, width: 100, height: 40 });
  const t2 = dom.doc.querySelector('#t2').setRect({ x: 130, y: 10, width: 100, height: 40 });
  const t3 = dom.doc.querySelector('#t3').setRect({ x: 240, y: 10, width: 100, height: 40 });
  const dangerBtn = dom.doc.querySelector('#danger-reset').setRect({ x: 350, y: 10, width: 120, height: 40 });
  const panel = dom.doc.querySelector('#panel-view').setRect({ x: 20, y: 80, width: 600, height: 200 });
  const outerD = dom.doc.querySelector('#outer-d').setRect({ x: 20, y: 300, width: 600, height: 40 });
  const outerBody = dom.doc.querySelector('#outer-body').setRect({ x: 20, y: 344, width: 600, height: 40 });
  const accBtn = dom.doc.querySelector('#acc-btn').setRect({ x: 20, y: 400, width: 140, height: 40 });
  const accBody = dom.doc.querySelector('#acc-body').setRect({ x: 20, y: 450, width: 600, height: 40 });

  let dangerClicks = 0;
  dangerBtn.addEventListener('click', () => { dangerClicks++; });

  const setActive = btn => {
    for (const b of [t1, t2, t3]) {
      b.setAttribute('aria-selected', b === btn ? 'true' : 'false');
      if (b === btn) b.classList.add('active');
      else b.classList.remove('active');
    }
  };
  t1.addEventListener('click', () => {
    setActive(t1);
    panel.innerHTML = '<p>椭圆到两焦点距离之和为常数</p>';
  });
  t2.addEventListener('click', () => {
    setActive(t2);
    panel.innerHTML = '<p>隐藏公式 $e = c/a$ 与 \\frac{1}{2}</p><details id="inner-d"><summary>推导</summary><p>结论 √3/2 且 x^2</p></details>';
  });
  t3.addEventListener('click', () => {
    setActive(t3);
    panel.innerHTML = '<p>触发异常状态</p>';
    dom.win.console.error('TypeError: mock panel failure');
  });
  outerD.addEventListener('toggle', () => {
    outerBody.innerHTML = outerD.open ? '<p>变式斜率 k = 3/5</p>' : '';
  });
  accBtn.addEventListener('click', () => {
    const next = accBtn.getAttribute('aria-expanded') !== 'true';
    accBtn.setAttribute('aria-expanded', next ? 'true' : 'false');
    if (next) {
      accBody.removeAttribute('hidden');
      accBody.innerHTML = '<p>折叠内裸公式 a_1 <= b</p>';
    } else {
      accBody.setAttribute('hidden', '');
      accBody.innerHTML = '';
    }
  });

  const sweepScript = buildInteractiveSweepScript({ maxTabs: 40, maxDetails: 40 });
  const res = await vm.runInContext('(function(){' + sweepScript + '})()', dom.ctx);

  assert.equal(res.ok, false);
  assert.equal(res.initial.rawMath.length, 0, '首屏本身干净，问题全隐藏在交互态');
  assert.equal(dangerClicks, 0, '严禁点击“重置全部数据”等危险按钮');
  assert.equal(res.sweep.restored, true);
  assert.ok(res.sweep.tabsVisited >= 3);
  assert.ok(res.sweep.detailsVisited >= 2);
  assert.equal(res.sweep.togglesVisited, 1);

  const states = res.sweep.failingStates.map(s => s.state);
  assert.ok(states.some(s => s.includes('离心率技巧') && !s.includes('/展开')), '必须捕获页签 2 裸公式');
  assert.ok(states.some(s => s.includes('离心率技巧/展开')), '必须捕获页签 2 内嵌 <details> 裸公式');
  assert.ok(states.some(s => s.includes('动态报错页')), '必须捕获页签 3 控制台错误');
  assert.ok(states.some(s => s.includes('独立变式解析')), '必须捕获顶层 <details> 裸公式');
  assert.ok(states.some(s => s.includes('展开规律说明')), '必须捕获 [aria-expanded] 折叠态裸公式');

  // 巡检结束后自动还原初态
  assert.equal(t1.getAttribute('aria-selected'), 'true', '初始激活页签 1 必须恢复');
  assert.equal(t2.getAttribute('aria-selected'), 'false');
  assert.equal(outerD.open, false, '<details> 必须恢复关闭');
  assert.equal(accBtn.getAttribute('aria-expanded'), 'false', '[aria-expanded] 必须恢复关闭');

  // 联动验证：开启 window.InkBridgeMath（并移除人为 console.error）后，全交互态巡检全部通关！
  t3._listeners.get('click').clear();
  t3.addEventListener('click', () => { setActive(t3); panel.innerHTML = '<p>第三页公式 $a^2 - b^2 = c^2$</p>'; });
  loadOfflineMathInDOM(dom);
  const resClean = await vm.runInContext('(function(){' + sweepScript + '})()', dom.ctx);
  assert.equal(resClean.ok, true, '启用 InkBridgeMath 后所有隐藏态动态公式应自动渲染通关: ' + JSON.stringify(resClean.sweep.failingStates));
  assert.equal(resClean.sweep.failingStates.length, 0);
});

// ===========================================================================
// 痛点 3：吸顶栏防误报 + 吸顶总高审计 + 单层规范基线
// ===========================================================================

test('痛点 3：单层吸顶栏不误报滚动正文重叠；双层超厚吸顶报 stickyHeaderTooTall；普通流真实互撞仍捕获', () => {
  // 场景 A：单层 56px 吸顶顶栏 + 滚动到其下方的正文 <p> -> 绝不误报 overlap
  const domA = createMiniDOM();
  domA.body.innerHTML = '<header class="topbar"><h1>圆锥曲线</h1></header><main><p id="scrolled-p">滚动到顶栏下方的正常正文</p></main>';
  domA.doc.querySelector('header').setStyle({ position: 'sticky' }).setRect({ x: 0, y: 0, width: 1194, height: 56 });
  domA.doc.querySelector('h1').setRect({ x: 20, y: 12, width: 200, height: 32 });
  domA.doc.querySelector('#scrolled-p').setRect({ x: 20, y: 20, width: 600, height: 60 });

  const auditScript = buildVisualAuditScript({ stickyLimit: 72 });
  const resA = vm.runInContext('(function(){' + auditScript + '})()', domA.ctx);
  assert.equal(resA.overlaps.length, 0, '正文正常滑到单个吸顶栏下方绝不应误报 overlap');
  assert.equal(resA.stickyHeaderTooTall, null);
  assert.equal(resA.stickyMetrics.totalTopHeight, 56);
  assert.equal(resA.ok, true);

  // 场景 B：双层吸顶（56px + 44px = 100px > 72px）-> 精准报告 stickyHeaderTooTall
  const domB = createMiniDOM();
  domB.body.innerHTML = '<header class="topbar"><h1>顶栏</h1></header><nav class="subnav"><span>二级菜单</span></nav><p>正文</p>';
  domB.doc.querySelector('header').setStyle({ position: 'sticky' }).setRect({ x: 0, y: 0, width: 1194, height: 56 });
  domB.doc.querySelector('h1').setRect({ x: 20, y: 12, width: 120, height: 32 });
  domB.doc.querySelector('nav').setStyle({ position: 'sticky' }).setRect({ x: 0, y: 56, width: 1194, height: 44 });
  domB.doc.querySelector('span').setRect({ x: 20, y: 66, width: 120, height: 24 });
  domB.doc.querySelector('p').setRect({ x: 20, y: 140, width: 600, height: 40 });

  const resB = vm.runInContext('(function(){' + auditScript + '})()', domB.ctx);
  assert.equal(resB.ok, false);
  assert.ok(resB.stickyHeaderTooTall);
  assert.equal(resB.stickyHeaderTooTall.code, 'stickyHeaderTooTall');
  assert.equal(resB.stickyHeaderTooTall.totalHeight, 100);
  assert.match(resB.stickyHeaderTooTall.suggestion, /单层吸顶.*64px/);

  // 场景 C：普通文档流中两个兄弟块真实重叠 -> 必须检出
  const domC = createMiniDOM();
  domC.body.innerHTML = '<p id="p1">第一段文字</p><p id="p2">第二段重叠文字</p>';
  domC.doc.querySelector('#p1').setRect({ x: 20, y: 100, width: 300, height: 50 });
  domC.doc.querySelector('#p2').setRect({ x: 40, y: 110, width: 300, height: 50 });

  const resC = vm.runInContext('(function(){' + auditScript + '})()', domC.ctx);
  assert.equal(resC.ok, false);
  assert.equal(resC.overlaps.length, 1);

  // 设计系统与脚手架默认基线检查
  assert.match(BASE_TOKENS_CSS, /max-height:\s*60px/);
  assert.match(BASE_TOKENS_CSS, /\.subnav[\s\S]*position:\s*static/);
  assert.match(BASE_TOKENS_CSS, /scroll-margin-top/);
  assert.match(MODERN_BLANK_HTML, /scroll-margin-top/);
  assert.match(DESIGN_CONSTITUTION, /单层顶栏 sticky ≤60px/);
});

// ===========================================================================
// 痛点 4：字号分级（11.5px 温和提醒 / <11.5px 硬报错）与 36px 触控热区精确定位
// ===========================================================================

test('痛点 4：字号分级、装饰 .brand 豁免、内联链接降级与 .tg-quiz summary 实测数值 + 一行修复建议', () => {
  // 场景 A：11.5px 轻度提示 + 装饰 .brand 10px 豁免 + 段落内联 <a> 降级 -> 仅 warning，不阻塞 ok
  const domA = createMiniDOM();
  domA.body.innerHTML = `
    <div class="brand">INKBRIDGE</div>
    <p id="note">微调标注文字</p>
    <p id="para">参考 <a id="inline-link" href="#ref">链接</a></p>
  `;
  domA.doc.querySelector('.brand').setStyle({ fontSize: '10px' }).setRect({ x: 10, y: 10, width: 24, height: 18 });
  domA.doc.querySelector('#note').setStyle({ fontSize: '11.5px' }).setRect({ x: 20, y: 60, width: 200, height: 20 });
  domA.doc.querySelector('#para').setStyle({ fontSize: '15px' }).setRect({ x: 20, y: 100, width: 300, height: 28 });
  domA.doc.querySelector('#inline-link').setStyle({ fontSize: '15px', display: 'inline' }).setRect({ x: 60, y: 102, width: 32, height: 20 });

  const auditScript = buildVisualAuditScript();
  const resA = vm.runInContext('(function(){' + auditScript + '})()', domA.ctx);
  assert.equal(resA.ok, true, '11.5px 提醒、非交互 .brand 与行内 <a> 不应触发硬阻断');
  assert.equal(resA.tinyFonts.length, 0);
  assert.equal(resA.smallTargets.length, 0);
  assert.ok(resA.fontWarnings.length >= 1);
  assert.equal(resA.targetWarnings.length, 1);

  // 场景 B：10.5px 硬不达标字号 + .tg-quiz summary 高度 28px < 36px -> 精确选择器 + computedStyle + 一行修复
  const domB = createMiniDOM();
  domB.body.innerHTML = `
    <p id="tiny-cap">太小的正文注释</p>
    <details class="tg-quiz"><summary>查看解析</summary></details>
  `;
  domB.doc.querySelector('#tiny-cap').setStyle({ fontSize: '10.5px' }).setRect({ x: 20, y: 20, width: 200, height: 20 });
  domB.doc.querySelector('.tg-quiz').setRect({ x: 20, y: 80, width: 300, height: 60 });
  domB.doc.querySelector('summary').setStyle({ fontSize: '14px' }).setRect({ x: 20, y: 80, width: 120, height: 28 });

  const resB = vm.runInContext('(function(){' + auditScript + '})()', domB.ctx);
  assert.equal(resB.ok, false);
  assert.equal(resB.tinyFonts.length, 1);
  assert.equal(resB.tinyFonts[0].selector, '#tiny-cap');
  assert.equal(resB.tinyFonts[0].computed.fontSize, 10.5);
  assert.match(resB.tinyFonts[0].fix, /font-size:12px/);

  assert.equal(resB.smallTargets.length, 1);
  assert.equal(resB.smallTargets[0].selector, 'details.tg-quiz summary');
  assert.equal(resB.smallTargets[0].computed.height, 28);
  assert.match(resB.smallTargets[0].detail, /summary: height 28px < 36px/);
  assert.match(resB.smallTargets[0].fix, /min-height:36px/);

  // 脚手架与默认基线开箱合规
  assert.match(BASE_TOKENS_CSS, /--fs-xs:\s*12px/);
  assert.match(BASE_TOKENS_CSS, /--touch-min:\s*36px/);
  assert.match(MODERN_BLANK_HTML, /--fs-xs:\s*12px/);
  assert.match(MODERN_BLANK_HTML, /min-height:\s*var\(--touch-min\)/);
  const mathScaf = createScaffold('math-interactive', '椭圆');
  assert.ok(mathScaf.files['styles/tokens.css'].includes('--fs-xs: 12px'));
  assert.ok(mathScaf.files['scripts/math-app.js'].includes('InkBridgeMath'));
});

// ===========================================================================
// 痛点 5：大工程（48 文件 / 77 万字符）跨文件检索、批量替换、按行编辑、分段写入与 Agent 集成
// ===========================================================================

function buildLargeProject() {
  const files = {
    'index.html': '<!doctype html><html><head><title>高二数学大课件</title><link rel="stylesheet" href="./styles.css"></head><body><main id="app"></main><script type="module" src="./app.js"></script></body></html>',
    'styles.css': BASE_TOKENS_CSS,
    'app.js': 'import { lessons } from "./data/lesson-01.js";\nconsole.log(lessons.length);\n'
  };
  // 45 个数据模块 + 3 个入口文件 = 48 个文件，总计 > 770,000 字符
  const pad = '/* 解析几何知识块注释与例题数据填充 */ '.repeat(760);
  for (let i = 1; i <= 45; i++) {
    const id = String(i).padStart(2, '0');
    files[`data/lesson-${id}.js`] = [
      `// 模块 ${id}`,
      `export const lesson${id} = {`,
      `  id: "L${id}",`,
      `  formula: "LEGACY_FORMULA_${id}: $e = c/a$",`,
      `  summary: "第 ${id} 节重点规律",`,
      `  note: ${JSON.stringify(pad)}`,
      `};`,
      `export const lessons = [lesson${id}];`
    ].join('\n');
  }
  return fromFiles('conic-48files.html', files, { stack: 'multi-file' });
}

test('痛点 5：48 文件 / 77 万字符工程统计、跨文件搜索、原子批量替换、按行编辑与分段写入', () => {
  const big = buildLargeProject();
  const stats = projectStats(big);
  assert.equal(stats.fileCount, 48);
  assert.ok(stats.totalChars > 770_000, `应模拟 77 万+ 字符工程，实际 ${stats.totalChars}`);
  assert.equal(stats.isLarge, true);
  assert.equal(stats.largestFiles.length, 8);

  // 写入策略清晰区分场景
  assert.equal(canWriteDocumentPolicy(big, { isBlank: false }).canOverwriteFiles, true);
  assert.equal(canWriteDocumentPolicy(big, { isBlank: false }).canWriteWholeDocument, false);
  assert.equal(canWriteDocumentPolicy(big, { readOnly: true }).canOverwriteFiles, false);
  const smallDoc = fromHTML('small.html', '<html><body><p>短页</p></body></html>');
  assert.equal(canWriteDocumentPolicy(smallDoc, { allowSmallRewrite: true }).canWriteWholeDocument, true);

  // 1) 跨 48 文件检索（字面 + 正则 + pathPattern）
  const s1 = searchFiles(big.files, 'LEGACY_FORMULA_42', { pathPattern: 'data/' });
  assert.equal(s1.filesMatched, 1);
  assert.equal(s1.matches[0].path, 'data/lesson-42.js');
  assert.equal(s1.matches[0].line, 4);

  const s2 = searchFiles(big.files, 'LEGACY_FORMULA_\\d+', { regex: true, pathPattern: 'data/lesson-4', maxResults: 20 });
  assert.equal(s2.filesMatched, 6); // 40..45

  // 2) 跨文件原子批量替换（dryRun + 保护数学 $$ / $ 字面量不被 String.replace 吃掉）
  const dry = replaceInFiles(big.files, {
    query: 'LEGACY_FORMULA_',
    replacement: '$$MATH_FORMULA_$',
    pathPattern: 'data/lesson-0',
    dryRun: true
  });
  assert.equal(dry.changedCount, 9); // 01..09
  assert.ok(big.files['data/lesson-01.js'].includes('LEGACY_FORMULA_01'), 'dryRun 不得修改原文件');

  const applied = replaceInFiles(big.files, {
    query: 'LEGACY_FORMULA_',
    replacement: '$$MATH_FORMULA_$',
    pathPattern: 'data/lesson-0'
  });
  assert.equal(applied.changedCount, 9);
  assert.ok(applied.nextFiles['data/lesson-01.js'].includes('$$MATH_FORMULA_$01'), '字面量替换必须原样保留 $$ 与 $');
  assert.ok(applied.nextFiles['data/lesson-10.js'].includes('LEGACY_FORMULA_10'), '非匹配路径不得误改');

  // 正则捕获组替换
  const regexApplied = replaceInFiles(big.files, {
    query: 'id: "L(\\d{2})"',
    replacement: 'id: "SEC-$1"',
    regex: true,
    pathPattern: 'data/lesson-45.js'
  });
  assert.ok(regexApplied.nextFiles['data/lesson-45.js'].includes('id: "SEC-45"'));

  // 3) 按行替换、锚点校验与按行插入
  const sample = 'line1\nline2\nline3\nline4';
  assert.equal(replaceLines(sample, { startLine: 2, endLine: 3, content: 'LINE_TWO\nLINE_THREE', expectedStartText: 'line2' }), 'line1\nLINE_TWO\nLINE_THREE\nline4');
  assert.throws(() => replaceLines(sample, { startLine: 2, endLine: 2, content: 'X', expectedStartText: 'wrong-anchor' }), /不匹配/);
  assert.equal(insertAtLine(sample, { line: 2, position: 'after', content: 'INSERTED' }), 'line1\nline2\nINSERTED\nline3\nline4');
  assert.equal(insertAtLine(sample, { line: 1, position: 'before', content: 'HEADER' }), 'HEADER\nline1\nline2\nline3\nline4');
  assert.equal(applyLineEdits(sample, [
    { op: 'replace', startLine: 1, endLine: 1, content: 'A' },
    { op: 'replace', startLine: 4, endLine: 4, content: 'D' }
  ]), 'A\nline2\nline3\nD');

  // 4) 分段追加/前置写入与放宽后的大块批量 edit
  assert.equal(appendOrReplaceChunk('part1', { mode: 'append', content: 'part2' }), 'part1\npart2');
  assert.equal(appendOrReplaceChunk('part2', { mode: 'prepend', content: 'part1' }), 'part1\npart2');
  const twentyLines = Array.from({ length: 24 }, (_, i) => `item_${String(i).padStart(2, '0')}`).join('\n');
  const twentyChanges = Array.from({ length: 24 }, (_, i) => ({
    before: `item_${String(i).padStart(2, '0')}`,
    after: `done_${String(i).padStart(2, '0')}`
  }));
  assert.ok(applyEdits(twentyLines, twentyChanges).includes('done_23'), 'applyEdits 应支持 24+ 处单次批量编辑');
});

test('痛点 1~6 端到端集成：runAgent 在 48 文件大工程中串联新工具、离线公式注入与 sweep / 插件双段展开', async () => {
  const big = buildLargeProject();
  const capturedChecks = [];
  const calls = [
    ['inspect_project', {}],
    ['search_files', { query: 'LEGACY_FORMULA_45', pathPattern: 'data/' }],
    ['replace_in_files', { revision: 0, query: 'LEGACY_FORMULA_45', replacement: 'UPDATED_45', pathPattern: 'data/lesson-45.js' }],
    ['replace_lines', { path: 'app.js', revision: 1, startLine: 2, endLine: 2, content: 'console.log("ready", lessons.length);' }],
    ['write_file', { path: 'data/lesson-45.js', revision: 2, mode: 'append', content: '// appended-tail' }],
    ['run_browser', { actions: [{ op: 'sweep', maxTabs: 12, maxDetails: 10 }] }],
    ['run_plugin', { id: 'inkbridge-visual-audit' }]
  ];
  let stepIdx = 0;
  const toolOutputs = [];

  const result = await runAgent({
    project: big,
    prompt: '在大工程中更新第 45 节并做全交互态巡检',
    config: { provider: 'openai', model: 'test-agent', context: 65536 },
    harness: { ...normalizedHarness(), team: false },
    runTests: async (html, options) => {
      capturedChecks.push({ html, options });
      return {
        ok: true,
        visualOk: true,
        width: options.width,
        height: options.height,
        errors: [],
        warnings: [],
        checks: (options.actions || []).map(a => ({ op: a.op, ok: true, detail: 'ok' }))
      };
    },
    transmit: async raw => {
      const req = JSON.parse(raw);
      const lastMsg = req.messages.at(-1);
      if (lastMsg?.role === 'tool') toolOutputs.push(lastMsg.content);
      const call = calls[stepIdx++];
      const message = { role: 'assistant', content: call ? null : '大工程更新与全交互态巡检完成。' };
      if (call) {
        message.tool_calls = [{
          id: 'tc_' + stepIdx,
          type: 'function',
          function: { name: call[0], arguments: JSON.stringify(call[1]) }
        }];
      }
      return {
        status: 200,
        body: JSON.stringify({
          id: 'r_' + stepIdx,
          object: 'chat.completion',
          model: 'test-agent',
          created: 0,
          choices: [{ index: 0, message, finish_reason: call ? 'tool_calls' : 'stop' }]
        })
      };
    }
  });

  assert.equal(result.stopped, false);
  assert.equal(result.changed, true);
  assert.ok(result.project.files['data/lesson-45.js'].includes('UPDATED_45'));
  assert.ok(result.project.files['data/lesson-45.js'].includes('// appended-tail'));
  assert.ok(result.project.files['app.js'].includes('console.log("ready", lessons.length);'));

  // inspect_project 返回大工程统计与写入策略
  const inspectOut = JSON.parse(toolOutputs[0]);
  assert.equal(inspectOut.fileCount, 48);
  assert.equal(inspectOut.largeProject, true);
  assert.ok(inspectOut.writePolicy?.canOverwriteFiles);

  // search_files 精准定位第 45 个文件
  const searchOut = JSON.parse(toolOutputs[1]);
  assert.equal(searchOut.filesMatched, 1);
  assert.equal(searchOut.matches[0].path, 'data/lesson-45.js');

  // 两次浏览器检查：1) op:'sweep' 展开为 1 个 ≤8000 字符的交互巡检 script；2) run_plugin 展开为 [静态审计, 交互巡检] 两段
  assert.equal(capturedChecks.length, 2);
  assert.ok(capturedChecks[0].html.includes('data-ink-runtime="inkbridge-math"'), '预览 HTML 必须自动包含离线 InkBridgeMath');
  assert.equal(capturedChecks[0].options.actions.length, 1);
  assert.equal(capturedChecks[0].options.actions[0].op, 'script');
  assert.ok(capturedChecks[0].options.actions[0].code.startsWith('/*inkbridge-interactive-sweep*/'));
  assert.ok(capturedChecks[0].options.actions[0].code.length <= 8000);

  assert.equal(capturedChecks[1].options.actions.length, 2);
  assert.ok(capturedChecks[1].options.actions[0].code.startsWith('/*inkbridge-visual-audit*/'));
  assert.ok(capturedChecks[1].options.actions[1].code.startsWith('/*inkbridge-interactive-sweep*/'));
  assert.ok(capturedChecks[1].options.actions.every(a => a.code.length <= 8000));
});

test('痛点 2 回归：runTask validate() 复查缓存的 [click/visible, sweep] 组合动作时必须展开 sweep 且保留 maxTabs/maxDetails 去重键', async () => {
  // normalizeSuiteAction 必须保留 maxTabs / maxDetails，避免不同上限的 sweep 被误合并
  assert.deepEqual(
    normalizeSuiteAction({ op: 'sweep', maxTabs: 12, maxDetails: 8 }),
    { op: 'sweep', maxTabs: 12, maxDetails: 8 }
  );
  assert.notEqual(
    suiteCheckKey({ width: 1194, height: 834, actions: [{ op: 'click', selector: '#t2' }, { op: 'sweep', maxTabs: 12, maxDetails: 8 }] }),
    suiteCheckKey({ width: 1194, height: 834, actions: [{ op: 'click', selector: '#t2' }, { op: 'sweep', maxTabs: 30, maxDetails: 20 }] })
  );

  const doc = fromHTML(
    'sweep-validate.html',
    '<!doctype html><html><body><button id="t2">页签2</button><div id="p2">$e = c/a$</div></body></html>'
  );
  const calls = [
    ['run_browser', { actions: [{ op: 'click', selector: '#t2' }, { op: 'visible', selector: '#p2' }, { op: 'sweep', maxTabs: 12, maxDetails: 8 }] }],
    ['replace_text', { changes: [{ before: '页签2', after: '页签二' }] }]
  ];
  let reqIdx = 0;
  const receivedRuns = [];

  const result = await runTask({
    project: doc,
    prompt: '先跑组合巡检再改按钮文字',
    automatic: true,
    criticGate: false,
    config: { provider: 'openai', model: 'test-agent', context: 65536 },
    runTests: async (html, opts) => {
      const acts = opts.actions || [];
      for (const a of acts) {
        if (a?.op === 'sweep') throw new Error('第 N 步的动作不受支持。');
        if (a?.op === 'script' && a.code.length > 8000) throw new Error('脚本超过 8000 字符上限。');
      }
      receivedRuns.push({ html, actions: acts });
      return {
        ok: true,
        visualOk: true,
        width: opts.width,
        height: opts.height,
        errors: [],
        warnings: [],
        checks: acts.map(a => ({ op: a.op, ok: true, detail: 'ok' }))
      };
    },
    transmit: async () => {
      const call = calls[reqIdx++];
      const message = { role: 'assistant', content: call ? null : '已完成修改并复验。' };
      if (call) {
        message.tool_calls = [{
          id: 'tc_' + reqIdx,
          type: 'function',
          function: { name: call[0], arguments: JSON.stringify(call[1]) }
        }];
      }
      return {
        status: 200,
        body: JSON.stringify({
          id: 'rv_' + reqIdx,
          object: 'chat.completion',
          model: 'test-agent',
          created: 0,
          choices: [{ index: 0, message, finish_reason: call ? 'tool_calls' : 'stop' }]
        })
      };
    }
  });

  assert.equal(result.changed, true);
  assert.equal(result.report.ok, true);
  // 应至少有 3 次 runTests：1) 首轮组合检查；2) runAgent 改稿后自动末版检查；3) runTask validate() 复查缓存的组合 suite
  const comboRuns = receivedRuns.filter(r => r.actions.length === 3);
  assert.equal(comboRuns.length, 2, 'validate() 必须重跑改稿前缓存的 [click, visible, sweep] 组合检查');
  for (const run of comboRuns) {
    assert.deepEqual(run.actions.map(a => a.op), ['click', 'visible', 'script']);
    assert.ok(run.actions[2].code.startsWith('/*inkbridge-interactive-sweep*/'));
    assert.ok(run.actions[2].code.includes('"maxTabs":12'));
    assert.ok(run.actions[2].code.includes('"maxDetails":8'));
    assert.ok(run.html.includes('data-ink-runtime="inkbridge-math"'));
  }
  assert.ok(comboRuns[1].html.includes('页签二'), 'validate() 复查必须基于最新改稿 HTML');
});
