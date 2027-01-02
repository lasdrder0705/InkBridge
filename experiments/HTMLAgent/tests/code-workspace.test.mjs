import test from 'node:test';
import assert from 'node:assert/strict';
import {
  createCodeWorkspace,
  detectLanguage,
  formatSourceCode,
  highlightCodeToDOM
} from '../src/code-workspace.js';
import { renderMarkdownInto } from '../src/markdown.js';

function createFakeDoc() {
  class FakeText {
    constructor(text) {
      this.nodeType = 3;
      this.textContent = String(text);
    }
  }
  class FakeEl {
    constructor(tag, ns = null) {
      this.nodeType = 1;
      this.namespaceURI = ns;
      this.tagName = ns ? tag : tag.toUpperCase();
      this.className = '';
      this.children = [];
      this.style = {};
      this.attributes = {};
      this.hidden = false;
      this.value = '';
      this.selectionStart = 0;
      this.selectionEnd = 0;
      this.listeners = new Map();
      this.classList = {
        add: (...names) => {
          const cur = new Set(this.className.split(/\s+/).filter(Boolean));
          for (const n of names) cur.add(n);
          this.className = [...cur].join(' ');
        },
        remove: (...names) => {
          const cur = new Set(this.className.split(/\s+/).filter(Boolean));
          for (const n of names) cur.delete(n);
          this.className = [...cur].join(' ');
        },
        toggle: (name, force) => {
          const has = this.classList.contains(name);
          const next = force === undefined ? !has : Boolean(force);
          if (next) this.classList.add(name);
          else this.classList.remove(name);
          return next;
        },
        contains: n => this.className.split(/\s+/).includes(n)
      };
    }
    setAttribute(k, v) {
      this.attributes[k] = String(v);
      if (k === 'class') this.className = String(v);
    }
    getAttribute(k) { return this.attributes[k] ?? null; }
    setSelectionRange(a, b) { this.selectionStart = a; this.selectionEnd = b; }
    addEventListener(ev, fn) {
      const list = this.listeners.get(ev) || [];
      list.push(fn);
      this.listeners.set(ev, list);
    }
    removeEventListener(ev, fn) {
      const list = this.listeners.get(ev) || [];
      this.listeners.set(ev, list.filter(x => x !== fn));
    }
    dispatch(ev, payload = {}) {
      for (const fn of this.listeners.get(ev) || []) fn({ preventDefault() {}, stopPropagation() {}, ...payload });
    }
    focus() { this._focused = true; }
    select() { this.selectionStart = 0; this.selectionEnd = this.value.length; }
    remove() {
      if (this.parentElement) {
        this.parentElement.children = this.parentElement.children.filter(c => c !== this);
      }
    }
    append(...nodes) {
      for (const n of nodes) {
        if (n == null) continue;
        if (n.nodeType === 11) {
          for (const c of n.children) {
            c.parentElement = this;
            this.children.push(c);
          }
        } else if (typeof n === 'string') {
          this.children.push(new FakeText(n));
        } else {
          n.parentElement = this;
          this.children.push(n);
        }
      }
    }
    replaceChildren(...nodes) {
      this.children = [];
      this.append(...nodes);
    }
    set textContent(v) { this.children = v ? [new FakeText(v)] : []; }
    get textContent() { return this.children.map(c => c.textContent).join(''); }
  }
  class FakeFrag {
    constructor() {
      this.nodeType = 11;
      this.children = [];
    }
    append(...nodes) {
      for (const n of nodes) {
        if (n == null) continue;
        if (n.nodeType === 11) this.children.push(...n.children);
        else if (typeof n === 'string') this.children.push(new FakeText(n));
        else this.children.push(n);
      }
    }
    get textContent() { return this.children.map(c => c.textContent).join(''); }
  }
  const doc = {
    documentElement: new FakeEl('html'),
    createElement: tag => { const el = new FakeEl(tag); el.ownerDocument = doc; return el; },
    createElementNS: (ns, tag) => { const el = new FakeEl(tag, ns); el.ownerDocument = doc; return el; },
    createTextNode: text => new FakeText(text),
    createDocumentFragment: () => new FakeFrag()
  };
  return doc;
}

function findAll(node, pred, out = []) {
  if (!node) return out;
  if (pred(node)) out.push(node);
  for (const c of node.children || []) findAll(c, pred, out);
  return out;
}

test('highlightCodeToDOM 使用 @lezer/highlight 生成纯 DOM VS Studio 语法着色且防 XSS', () => {
  const doc = createFakeDoc();
  const jsCode = 'const total = 42;\n// 计算和\nfunction add(a, b) { return a + b; }';
  const jsFrag = highlightCodeToDOM(doc, jsCode, 'javascript');
  assert.equal(jsFrag.textContent, jsCode, '高亮后纯文本必须与源码逐字一致');
  const spans = findAll(jsFrag, n => n.nodeType === 1 && n.tagName === 'SPAN');
  assert.ok(spans.some(s => s.className.includes('vs-kw')), '应识别关键字 const / function');
  assert.ok(spans.some(s => s.className.includes('vs-num')), '应识别数字 42');
  assert.ok(spans.some(s => s.className.includes('vs-com')), '应识别注释');

  const htmlCode = '<div class="box"><script>alert(1)</script></div>';
  const htmlFrag = highlightCodeToDOM(doc, htmlCode, 'index.html');
  assert.equal(htmlFrag.textContent, htmlCode);
  assert.equal(findAll(htmlFrag, n => n.tagName === 'SCRIPT').length, 0, '绝不得注入真实 SCRIPT 节点');
  assert.ok(findAll(htmlFrag, n => n.className?.includes('vs-tag')).length > 0, '应高亮 HTML 标签');

  const pyFrag = highlightCodeToDOM(doc, 'def fib(n):\n  return n if n <= 1 else fib(n-1)', 'py');
  assert.ok(findAll(pyFrag, n => n.className?.includes('vs-kw') || n.className?.includes('vs-ctrl')).length > 0);

  const unknownFrag = highlightCodeToDOM(doc, 'plain text', 'unknown-ext');
  assert.equal(unknownFrag.textContent, 'plain text');
  assert.equal(detectLanguage('src/App.tsx'), 'tsx');
  assert.equal(detectLanguage('docs/guide.md'), 'markdown');
});

test('formatSourceCode 同步格式化 HTML / CSS / JS / TS / JSON 且优雅容错', () => {
  const htmlOut = formatSourceCode('<div><p>Hello</p><span>World</span></div>', 'index.html');
  assert.ok(htmlOut.includes('\n'), 'HTML 应被缩进换行格式化');

  const cssOut = formatSourceCode('body{color:#111;margin:0}h1{font-size:20px}', 'style.css');
  assert.ok(cssOut.includes('color: #111;'));
  assert.ok(cssOut.includes('\n'));

  const jsOut = formatSourceCode('function foo(a,b){if(a>b){return a+b;}return 0;}', 'app.js');
  assert.ok(jsOut.includes('function foo(a, b)'));

  const jsonOut = formatSourceCode('{"b":2,"a":[1,2]}', 'data.json');
  assert.ok(jsonOut.includes('  "b": 2'));

  const brokenJson = '{"a": [1, 2';
  assert.equal(typeof formatSourceCode(brokenJson, 'broken.json'), 'string');
  assert.equal(formatSourceCode('# Title\n\nBody', 'notes.md'), '# Title\n\nBody');
});

test('renderMarkdownInto 支持外部语法高亮回调、GFM 提示块与增强数学排版', () => {
  const doc = createFakeDoc();
  const root = doc.createElement('div');
  const md = [
    '# 讲义标题',
    '',
    '## 第一节：提示与公式',
    '',
    '> [!TIP] 解题关键',
    '> 注意 $2^{-1} + 2^(32-n)$ 与 $3/4x$ 的规范排版。',
    '',
    '> [!WARNING]',
    '> 不可忽略定义域限制。',
    '',
    '$$f(x) = \\begin{cases} x^2 & x \\ge 0 \\\\ -x & x < 0 \\end{cases}$$',
    '',
    '```ts',
    'const rate: number = 0.85;',
    '```'
  ].join('\n');

  const headings = [];
  renderMarkdownInto(root, md, {
    highlightCode: highlightCodeToDOM,
    onHeading: h => headings.push(h)
  });

  assert.equal(headings.length, 2);
  const alerts = findAll(root, n => n.attributes?.['data-alert']);
  assert.equal(alerts.length, 2);
  assert.equal(alerts[0].attributes['data-alert'], 'tip');
  assert.ok(alerts[0].textContent.includes('解题关键'));
  assert.equal(alerts[1].attributes['data-alert'], 'warning');
  assert.ok(alerts[1].textContent.includes('注意'));

  const cases = findAll(root, n => n.classList?.contains('m-cases'));
  assert.equal(cases.length, 1, '应渲染分段函数 cases');
  const fracs = findAll(root, n => n.classList?.contains('m-frac'));
  assert.equal(fracs.length, 1, '3/4x 应渲染为上下分式');
  assert.ok(fracs[0].textContent.includes('34') && !fracs[0].textContent.includes('x'), '3/4x 分母不得吞掉变量 x');

  const highlightedSpans = findAll(root, n => n.className?.includes('vs-kw') || n.className?.includes('vs-num'));
  assert.ok(highlightedSpans.length >= 2, '代码块应复用 highlightCodeToDOM 输出 VS 语法高亮');
});

test('createCodeWorkspace 支持多文件树、多标签、双向同步、格式化、查找与 .md 三态排版切换', () => {
  const doc = createFakeDoc();
  const container = doc.createElement('div');
  const textarea = doc.createElement('textarea');
  const project = {
    name: 'lesson.html',
    source: '<html></html>',
    files: {
      'index.html': '<!doctype html><html><body><h1>Hi</h1></body></html>',
      'src/app.js': 'function greet(x){return x+1;}',
      'docs/README.md': '# 课件说明\n\n## 目标\n\n> [!NOTE]\n> 纸墨排版\n\n```js\nconst ok = true;\n```'
    }
  };
  let active = 'index.html';
  const events = [];

  const ws = createCodeWorkspace({
    container,
    textarea,
    getProject: () => project,
    getActiveFile: () => active,
    onSelectFile: p => { active = p; events.push(['select', p]); },
    onBufferChange: (text, p) => { project.files[p] = text; events.push(['change', p]); },
    onCreateFile: p => { project.files[p] = ''; active = p; events.push(['create', p]); },
    onRenameFile: (o, n) => { project.files[n] = project.files[o]; delete project.files[o]; active = n; events.push(['rename', o, n]); },
    onDeleteFile: p => { delete project.files[p]; active = Object.keys(project.files)[0]; events.push(['delete', p]); },
    getTheme: () => 'light'
  });

  assert.equal(textarea.hidden, true, '挂载工作台后应隐藏旧 textarea');
  assert.equal(ws.getValue(), project.files['index.html']);
  assert.equal(textarea.value, project.files['index.html']);

  // 切换到 JS 并格式化
  ws.openFile('src/app.js');
  assert.equal(active, 'src/app.js');
  const fmt = ws.formatCurrent();
  assert.equal(fmt.changed, true);
  assert.ok(ws.getValue().includes('function greet(x)'));
  assert.equal(textarea.value, ws.getValue());

  // 查找定位
  const hit = ws.findNext('greet', 1, true);
  assert.equal(hit.total, 1);
  assert.equal(hit.index, 1);
  assert.equal(ws.getSelectionText(), 'greet');

  // 打开 .md 自动切入排版预览模式，支持 preview / split / source 三态切换
  ws.openFile('docs/README.md');
  assert.equal(ws.getMode(), 'preview');
  const mdPreview = findAll(container, n => n.className?.includes('cw-md-preview'))[0];
  assert.equal(mdPreview.hidden, false);
  assert.ok(mdPreview.textContent.includes('纸墨排版'));
  assert.ok(findAll(mdPreview, n => n.className?.includes('vs-kw')).length > 0, 'Markdown 预览内代码块应语法高亮');

  ws.openFile('docs/README.md', { mode: 'split' });
  assert.equal(ws.getMode(), 'split');
  assert.equal(mdPreview.hidden, false);

  ws.openFile('docs/README.md', { mode: 'source' });
  assert.equal(ws.getMode(), 'source');
  assert.equal(mdPreview.hidden, true);

  // 主题切换与销毁还原
  ws.setTheme('dark');
  assert.equal(ws.element.getAttribute('data-cw-theme'), 'dark');
  ws.setWrap(false);
  ws.destroy();
  assert.equal(textarea.hidden, false, '销毁工作台应还原 textarea 可见状态');
});
