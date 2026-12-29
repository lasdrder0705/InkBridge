import test from 'node:test';
import assert from 'node:assert/strict';
import { renderMarkdownInto } from '../src/markdown.js';

function createFakeDoc() {
  class FakeText {
    constructor(text) { this.nodeType = 3; this.textContent = String(text); }
  }
  class FakeEl {
    constructor(tag) {
      this.nodeType = 1;
      this.tagName = tag.toUpperCase();
      this.className = '';
      this.children = [];
      this.style = {};
      this.attributes = {};
      this.classList = {
        add: (...names) => {
          const cur = new Set(this.className.split(/\s+/).filter(Boolean));
          for (const n of names) cur.add(n);
          this.className = [...cur].join(' ');
        },
        contains: n => this.className.split(/\s+/).includes(n)
      };
    }
    setAttribute(k, v) { this.attributes[k] = String(v); }
    append(...nodes) {
      for (const n of nodes) {
        if (n == null) continue;
        if (n.nodeType === 11) this.children.push(...n.children);
        else if (typeof n === 'string') this.children.push(new FakeText(n));
        else this.children.push(n);
      }
    }
    replaceChildren(...nodes) { this.children = []; this.append(...nodes); }
    set textContent(v) { this.children = v ? [new FakeText(v)] : []; }
    get textContent() { return this.children.map(c => c.textContent).join(''); }
  }
  class FakeFrag {
    constructor() { this.nodeType = 11; this.children = []; }
    append(...nodes) {
      for (const n of nodes) {
        if (n == null) continue;
        if (n.nodeType === 11) this.children.push(...n.children);
        else if (typeof n === 'string') this.children.push(new FakeText(n));
        else this.children.push(n);
      }
    }
  }
  const doc = {
    createElement: tag => { const el = new FakeEl(tag); el.ownerDocument = doc; return el; },
    createTextNode: text => new FakeText(text),
    createDocumentFragment: () => new FakeFrag()
  };
  return doc;
}

function walkTags(node, out = []) {
  if (node.nodeType === 1) {
    out.push(node.tagName);
    for (const c of node.children) walkTags(c, out);
  }
  return out;
}

test('renderMarkdownInto renders headings, hr, lists, blockquotes, tables, code, math and stays XSS-safe', () => {
  const doc = createFakeDoc();
  const root = doc.createElement('div');
  const sample = [
    '已完成现状调研：当前项目为单文件占位页 `index.html`。',
    '',
    '---',
    '',
    '### 一、整体定位与视觉风格（去 AI 味）',
    '',
    '采用**数学讲义 / 专著内页**风格，含公式 $\\frac{x^2}{a^2} + \\frac{y^2}{b^2} = 1$：',
    '',
    '- **纸墨令牌**：`--bg:#faf9f5`',
    '- **版式细节**：支持 *斜体*、~~删除线~~ 与 [文档](https://example.com)',
    '- [x] 已验证任务项',
    '',
    '1. 第一步调研',
    '2. 第二步实现',
    '',
    '> 引用提示：<script>alert(1)</script> [恶意](javascript:alert(1))',
    '',
    '| 参数 | 值 |',
    '| --- | ---: |',
    '| 离心率 | $e = \\frac{c}{a}$ |',
    '',
    '```js',
    'const x = 1;',
    '```'
  ].join('\n');

  renderMarkdownInto(root, sample);
  const tags = walkTags(root);

  assert.ok(root.classList.contains('md-rendered'));
  assert.ok(tags.includes('HR'), '--- 应渲染为 HR');
  assert.ok(tags.includes('H3'), '### 应渲染为 H3');
  assert.ok(tags.includes('UL'), '- 应渲染为 UL');
  assert.ok(tags.includes('OL'), '1. 应渲染为 OL');
  assert.ok(tags.includes('BLOCKQUOTE'), '> 应渲染为 BLOCKQUOTE');
  assert.ok(tags.includes('TABLE'), 'GFM 表格应渲染为 TABLE');
  assert.ok(tags.includes('PRE'), '围栏代码应渲染为 PRE');
  assert.ok(tags.includes('STRONG'), '** 应渲染为 STRONG');
  assert.ok(tags.includes('EM'), '* 应渲染为 EM');
  assert.ok(tags.includes('DEL'), '~~ 应渲染为 DEL');
  assert.ok(tags.includes('A'), '安全 https 链接应渲染为 A');
  assert.ok(tags.includes('SUP'), 'x^2 应渲染为 SUP');
  assert.ok(!tags.includes('SCRIPT'), '绝不得注入 SCRIPT 元素');
  assert.ok(!root.textContent.includes('### '), '不得残留原始 ### 标记');
  assert.ok(!root.textContent.includes('---'), '不得残留原始 --- 标记');
  assert.ok(root.textContent.includes('<script>alert(1)</script>'), '脚本标签应以纯文本安全显示');
});
