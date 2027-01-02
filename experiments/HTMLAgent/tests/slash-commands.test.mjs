import test from 'node:test';
import assert from 'node:assert/strict';
import {
  WORKFLOW_MODES,
  buildSlashCatalog,
  createSlashMenu,
  extractSlashToken,
  filterSlashCatalog,
  parseLeadingSlashDirectives,
  resolveModeAlias
} from '../src/slash-commands.js';
import { defaultPlugins, installPluginFromManifest } from '../src/dsh-plugins/index.js';

function createFakeDom() {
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
    setAttribute(k, v) { this.attributes[k] = String(v); }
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
    emit(ev, payload = {}) {
      for (const fn of this.listeners.get(ev) || []) fn(payload);
    }
    contains(target) {
      if (target === this) return true;
      return this.children.some(c => c.contains?.(target));
    }
    focus() { this._focused = true; }
    remove() {
      if (this.parentElement) {
        this.parentElement.children = this.parentElement.children.filter(c => c !== this);
      }
    }
    append(...nodes) {
      for (const n of nodes) {
        if (!n) continue;
        if (n.nodeType === 11) {
          for (const c of n.children) { c.parentElement = this; this.children.push(c); }
        } else {
          n.parentElement = this;
          this.children.push(n);
        }
      }
    }
    replaceChildren(...nodes) { this.children = []; this.append(...nodes); }
    set textContent(v) { this._text = String(v ?? ''); this.children = []; }
    get textContent() { return this._text ?? this.children.map(c => c.textContent).join(''); }
  }
  class FakeFrag {
    constructor() { this.nodeType = 11; this.children = []; }
    append(...nodes) {
      for (const n of nodes) {
        if (!n) continue;
        if (n.nodeType === 11) this.children.push(...n.children);
        else this.children.push(n);
      }
    }
  }
  const docListeners = new Map();
  const doc = {
    body: new FakeEl('body'),
    createElement: tag => { const el = new FakeEl(tag); el.ownerDocument = doc; return el; },
    createElementNS: (ns, tag) => { const el = new FakeEl(tag, ns); el.ownerDocument = doc; return el; },
    createDocumentFragment: () => new FakeFrag(),
    addEventListener: (ev, fn) => {
      const list = docListeners.get(ev) || [];
      list.push(fn);
      docListeners.set(ev, list);
    },
    removeEventListener: (ev, fn) => {
      docListeners.set(ev, (docListeners.get(ev) || []).filter(x => x !== fn));
    }
  };
  return doc;
}

test('WORKFLOW_MODES 包含全部 7 大模式与 /lean-me 等别名且零 emoji', () => {
  const keys = Object.keys(WORKFLOW_MODES);
  assert.deepEqual(keys, ['goal', 'plan', 'grill-me', 'browser-use', 'make-skill', 'learn-me', 'compact']);
  assert.equal(resolveModeAlias('/lean-me'), 'learn-me');
  assert.equal(resolveModeAlias('learn'), 'learn-me');
  assert.equal(resolveModeAlias('/grill'), 'grill-me');
  assert.equal(resolveModeAlias('浏览器'), 'browser-use');
  const emojiRe = /[\u{1F300}-\u{1FAFF}]/u;
  for (const mode of Object.values(WORKFLOW_MODES)) {
    assert.equal(emojiRe.test(mode.label + mode.description), false);
  }
  assert.equal(WORKFLOW_MODES.plan.readOnly, false, '/plan 不再锁死只读模式');
  assert.equal(WORKFLOW_MODES.plan.badge, 'PLAN.md');
});

test('buildSlashCatalog 按工作流模式、插件、技能与常用命令分组并支持中英文模糊筛选', () => {
  let plugins = defaultPlugins();
  plugins = installPluginFromManifest(plugins, 'inkbridge-mermaid-diagrams');
  const harness = {
    plugins,
    skills: [{ id: 'my-proof', description: '几何证明模板', body: '先写已知与求证。' }],
    disabledSkills: ['projection']
  };

  const catalog = buildSlashCatalog({ harness, webEnabled: true, planActive: true, goalActive: false });
  assert.deepEqual(catalog.groups.map(g => g.id), ['modes', 'plugins', 'skills', 'commands']);

  const planItem = catalog.items.find(i => i.modeId === 'plan');
  assert.equal(planItem.active, true);
  assert.equal(planItem.badge, '进行中');

  // 被禁用的技能 projection 不应出现，自定义技能 my-proof 应出现
  assert.ok(!catalog.items.some(i => i.skillId === 'projection'));
  assert.ok(catalog.items.some(i => i.skillId === 'my-proof'));
  assert.ok(catalog.items.some(i => i.command === '/mermaid'));

  // 别名与模糊筛选
  const leanMatch = filterSlashCatalog(catalog, 'lean-me');
  assert.equal(leanMatch.items[0].modeId, 'learn-me');

  const cnMatch = filterSlashCatalog(catalog, '深度追问');
  assert.equal(cnMatch.items[0].modeId, 'grill-me');

  const subseqMatch = filterSlashCatalog(catalog, 'bu');
  assert.ok(subseqMatch.items.some(i => i.modeId === 'browser-use'));
});

test('parseLeadingSlashDirectives 解析多斜杠叠加、别名、插件命令与技能并保留未知路径', () => {
  let plugins = defaultPlugins();
  plugins = installPluginFromManifest(plugins, 'inkbridge-mermaid-diagrams');
  const harness = {
    plugins,
    skills: [{ id: 'geo-style', description: '几何风格', body: '严禁 ASCII 公式。' }],
    disabledSkills: []
  };

  const r1 = parseLeadingSlashDirectives('/plan /grill-me /geo-style /plugin:inkbridge-browser-use 设计椭圆课件', harness);
  assert.deepEqual(r1.modes, ['plan', 'grill-me']);
  assert.deepEqual(r1.skills.map(s => s.id), ['geo-style']);
  assert.deepEqual(r1.plugins.map(p => p.id), ['inkbridge-browser-use']);
  assert.equal(r1.cleanPrompt, '设计椭圆课件');
  assert.equal(r1.immediateCommand, null);

  const r2 = parseLeadingSlashDirectives('/lean-me 以后图表统一用纸墨配色', harness);
  assert.deepEqual(r2.modes, ['learn-me']);
  assert.equal(r2.cleanPrompt, '以后图表统一用纸墨配色');

  const r3 = parseLeadingSlashDirectives('/learn 记住这个规则', harness);
  assert.deepEqual(r3.modes, ['learn-me']);

  const r4 = parseLeadingSlashDirectives('/compact 保留公式排版要求', harness);
  assert.deepEqual(r4.immediateCommand, { id: 'compact', command: '/compact', args: '保留公式排版要求' });
  assert.equal(r4.cleanPrompt, '保留公式排版要求');

  const r5 = parseLeadingSlashDirectives('/mermaid 画用户登录状态机', harness);
  assert.equal(r5.plugins.length, 1);
  assert.equal(r5.plugins[0].id, 'inkbridge-mermaid-diagrams');
  assert.equal(r5.cleanPrompt, '画用户登录状态机');

  const r6 = parseLeadingSlashDirectives('/unknown/path 保持原文', harness);
  assert.deepEqual(r6.modes, []);
  assert.equal(r6.cleanPrompt, '/unknown/path 保持原文');
});

test('createSlashMenu 支持输入触发、键盘导航、Enter/Tab 选择与 Esc 关闭', () => {
  const doc = createFakeDom();
  const anchor = doc.createElement('div');
  const textarea = doc.createElement('textarea');
  anchor.append(textarea);

  const picked = [];
  const menu = createSlashMenu({
    textarea,
    anchor,
    getCatalog: () => buildSlashCatalog({ harness: { plugins: defaultPlugins() } }),
    onSelect: (item, ctx) => {
      picked.push(item);
      ctx.replaceToken(item.command + ' ');
    }
  });

  // 路径中的斜杠不触发
  assert.equal(extractSlashToken('https://example.com/a', 21), null);
  assert.deepEqual(extractSlashToken('请帮我 /lean', 9), { start: 4, end: 9, raw: '/lean', query: 'lean' });

  // 输入 /lean 自动打开并定位到 /learn-me
  textarea.value = '/lean';
  textarea.setSelectionRange(5, 5);
  assert.equal(menu.update(), true);
  assert.equal(menu.isOpen(), true);

  let prevented = false;
  const handled = menu.handleKeyDown({
    key: 'Enter',
    preventDefault() { prevented = true; },
    stopPropagation() {}
  });
  assert.equal(handled, true);
  assert.equal(prevented, true);
  assert.equal(menu.isOpen(), false);
  assert.equal(picked.length, 1);
  assert.equal(picked[0].modeId, 'learn-me');
  assert.equal(textarea.value, '/learn-me ');

  // openMenu() 主动打开全量菜单并支持 ArrowDown + Tab + Esc
  textarea.value = '';
  textarea.setSelectionRange(0, 0);
  menu.openMenu();
  assert.equal(menu.isOpen(), true);
  assert.equal(menu.handleKeyDown({ key: 'ArrowDown', preventDefault() {} }), true);
  assert.equal(menu.handleKeyDown({ key: 'Tab', preventDefault() {}, stopPropagation() {} }), true);
  assert.equal(picked[1].modeId, 'plan', '第二项应为 /plan');

  menu.openMenu();
  assert.equal(menu.handleKeyDown({ key: 'Escape', preventDefault() {}, stopPropagation() {} }), true);
  assert.equal(menu.isOpen(), false);

  menu.destroy();
});
