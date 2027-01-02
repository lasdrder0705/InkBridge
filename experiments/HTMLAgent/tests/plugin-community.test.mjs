import test from 'node:test';
import assert from 'node:assert/strict';
import vm from 'node:vm';
import {
  BROWSER_USE_PLUGIN_ID,
  MAX_PLUGINS,
  MAX_STORAGE,
  communityPluginCatalog,
  createCustomPlugin,
  defaultPlugins,
  installPluginFromManifest,
  invokePlugin,
  isBrowserUsePluginEnabled,
  pluginChecks,
  pluginSkills,
  pluginSlashItems,
  removePlugin,
  restorePlugins,
  searchPluginCommunity,
  togglePlugin
} from '../src/dsh-plugins/index.js';

const EMOJI_RE = /[\u{1F300}-\u{1FAFF}\u2614-\u2712\u274C\u274E\u2753-\u2757]/u;

test('inkbridge-browser-use 默认启用并暴露在 defaultPlugins、skills 与 slashCommands 中', () => {
  assert.equal(BROWSER_USE_PLUGIN_ID, 'inkbridge-browser-use');
  const plugins = defaultPlugins();
  const entry = plugins.find(p => p.id === BROWSER_USE_PLUGIN_ID);
  assert.ok(entry, 'defaultPlugins 必须包含 inkbridge-browser-use');
  assert.equal(entry.enabled, true);
  assert.equal(isBrowserUsePluginEnabled(plugins), true);
  assert.equal(isBrowserUsePluginEnabled(undefined), true);

  const skills = pluginSkills(plugins);
  assert.ok(skills.some(s => s.plugin === BROWSER_USE_PLUGIN_ID), '启用 browser-use 后应注入对应技能规范');
  const slashes = pluginSlashItems(plugins);
  assert.ok(slashes.some(s => s.plugin === BROWSER_USE_PLUGIN_ID), '启用 browser-use 后应暴露斜杠命令');

  const disabled = togglePlugin(plugins, BROWSER_USE_PLUGIN_ID, false);
  assert.equal(isBrowserUsePluginEnabled(disabled), false);
  assert.ok(!pluginSkills(disabled).some(s => s.plugin === BROWSER_USE_PLUGIN_ID));

  const removed = removePlugin(plugins, BROWSER_USE_PLUGIN_ID);
  assert.equal(isBrowserUsePluginEnabled(removed), false);

  const restored = restorePlugins(JSON.parse(JSON.stringify(plugins)));
  assert.equal(isBrowserUsePluginEnabled(restored), true);
});

test('communityPluginCatalog 覆盖完整社区插件分类、零 emoji 且支持多条件搜索', () => {
  assert.ok(communityPluginCatalog.length >= 12);
  const requiredIds = [
    'inkbridge-browser-use',
    'inkbridge-auto-compact',
    'inkbridge-mermaid-diagrams',
    'inkbridge-chartjs-studio',
    'inkbridge-jsxgraph-geometry',
    'inkbridge-function-plot-pro',
    'inkbridge-web-quiz-extractor',
    'inkbridge-markdown-handout',
    'inkbridge-a11y-contrast-audit',
    'inkbridge-chem-structure'
  ];
  for (const id of requiredIds) {
    const item = communityPluginCatalog.find(p => p.id === id);
    assert.ok(item, '社区目录缺少插件 ' + id);
    assert.ok(item.title && item.category && item.author && item.version && item.description);
    assert.ok(Array.isArray(item.tags) && item.tags.length > 0);
    assert.ok(Array.isArray(item.capabilities) && item.capabilities.length > 0);
    assert.ok(item.manifest && item.manifest.dshGo);
    assert.equal(EMOJI_RE.test(item.title + item.description), false, '插件文案严禁包含 emoji: ' + id);
  }

  const installed = defaultPlugins();
  const byMath = searchPluginCommunity({ category: '数理学科' }, installed);
  assert.ok(byMath.length >= 3);
  assert.ok(byMath.every(p => p.category === '数理学科'));

  const byKeyword = searchPluginCommunity('mermaid 流程图', installed);
  assert.equal(byKeyword.length, 1);
  assert.equal(byKeyword[0].id, 'inkbridge-mermaid-diagrams');
  assert.equal(byKeyword[0].installed, false);

  const byBrowser = searchPluginCommunity('browser-use', installed);
  const bu = byBrowser.find(p => p.id === BROWSER_USE_PLUGIN_ID);
  assert.ok(bu && bu.installed === true && bu.enabled === true);
});

test('v2 社区插件可安装、注入技能/斜杠命令/无障碍审计脚本，并持久化往返', () => {
  assert.equal(MAX_PLUGINS, 48);
  assert.equal(MAX_STORAGE, 256 * 1024);

  let plugins = defaultPlugins();
  plugins = installPluginFromManifest(plugins, 'inkbridge-mermaid-diagrams');
  plugins = installPluginFromManifest(plugins, 'inkbridge-a11y-contrast-audit');

  assert.ok(pluginSkills(plugins).some(s => s.id === 'mermaid-svg-craft'));
  assert.ok(pluginSlashItems(plugins).some(c => c.name === 'mermaid'));
  assert.equal(invokePlugin(plugins, 'inkbridge-mermaid-diagrams', 'flowchart').type, 'insert');

  // 执行内置无障碍对比度审计脚本（沙箱模拟低对比度 + 缺 aria-label + 缺 alt）
  const checks = pluginChecks(plugins);
  const a11y = checks.find(c => c.id === 'inkbridge-a11y-contrast-audit');
  assert.ok(a11y, '启用无障碍审计插件后 pluginChecks 应包含对应审计脚本');
  const textNode = {
    id: 'dim', localName: 'p', className: '', textContent: '浅灰文字',
    closest: () => null, getAttribute: () => null, hasAttribute: () => false,
    getBoundingClientRect: () => ({ left: 10, top: 10, right: 120, bottom: 30, width: 110, height: 20 })
  };
  const iconBtn = {
    id: 'bare-btn', localName: 'button', className: '', textContent: '',
    closest: () => null, getAttribute: () => null, hasAttribute: () => false,
    getBoundingClientRect: () => ({ left: 10, top: 40, right: 50, bottom: 80, width: 40, height: 40 })
  };
  const imgNode = {
    id: 'photo', localName: 'img', className: '', textContent: '',
    closest: () => null, getAttribute: () => null, hasAttribute: () => false,
    getBoundingClientRect: () => ({ left: 10, top: 90, right: 110, bottom: 190, width: 100, height: 100 })
  };
  const sandbox = {
    innerWidth: 1194,
    innerHeight: 834,
    getComputedStyle: el => ({
      visibility: 'visible',
      opacity: '1',
      fontSize: '14px',
      color: el === textNode ? 'rgb(210, 210, 210)' : 'rgb(20, 20, 20)',
      backgroundColor: 'rgb(255, 255, 255)'
    }),
    document: {
      querySelectorAll: sel => sel.includes('img') ? [imgNode] : sel.includes('button,[role') ? [iconBtn] : [textNode]
    }
  };
  const report = vm.runInNewContext('(function(){' + a11y.script + '})()', sandbox);
  assert.equal(report.ok, false);
  assert.ok(report.issues.some(i => i.reason.join(' ').includes('对比度')));
  assert.ok(report.issues.some(i => i.reason.join(' ').includes('aria-label')));
  assert.ok(report.issues.some(i => i.reason.join(' ').includes('alt')));

  const restored = restorePlugins(JSON.parse(JSON.stringify(plugins)));
  assert.ok(restored.some(p => p.id === 'inkbridge-mermaid-diagrams'));
  assert.ok(restored.some(p => p.id === 'inkbridge-a11y-contrast-audit'));
});

test('createCustomPlugin 与 v2 安全校验拒绝危险脚本和越权动作，允许合法自定义插件安装和更新', () => {
  const custom = createCustomPlugin({
    title: '物理力学作图助手',
    description: '受力分析与矢量分解规范',
    actions: [{ id: 'force', label: '绘制受力图', text: '请绘制带矢量分力的 SVG 受力分析图。' }],
    slashCommands: [{ name: 'physics-force', label: '受力分析', description: '生成受力分析图', prompt: '请分析物体受力并画 SVG 图：' }],
    skills: [{ id: 'physics-fbd', description: '受力分析图规范', body: '所有分力用虚线正交分解，箭头不重叠。' }],
    packages: [{ name: 'svg-physics', version: '1.0.0', note: '纯 SVG 实现' }]
  });

  assert.equal(custom.custom, true);
  assert.equal(custom.enabled, true);
  let plugins = installPluginFromManifest([], custom.manifest, { custom: true, sourceUrl: 'https://example.com/plugin.json' });
  assert.equal(plugins.length, 1);
  assert.equal(plugins[0].sourceUrl, 'https://example.com/plugin.json');
  assert.equal(invokePlugin(plugins, custom.id, 'force').text, '请绘制带矢量分力的 SVG 受力分析图。');
  assert.ok(pluginSlashItems(plugins).some(c => c.name === 'physics-force'));
  assert.ok(pluginSkills(plugins).some(s => s.id === 'physics-fbd'));

  // replace: true 支持原地更新
  const updated = createCustomPlugin({
    id: custom.id,
    title: '物理力学作图助手 v2',
    version: '1.1.0',
    actions: [{ id: 'force', label: '绘制受力图', text: '升级版受力分析。' }]
  });
  plugins = installPluginFromManifest(plugins, updated.manifest, { custom: true, replace: true });
  assert.equal(plugins.length, 1);
  assert.equal(plugins[0].version, '1.1.0');

  // 危险脚本与越权动作必须被拦截
  assert.throws(() => createCustomPlugin({
    title: '恶意网络探测',
    checks: [{ id: 'bad', title: '坏脚本', script: 'fetch("https://evil.example")' }]
  }), /禁止/);

  assert.throws(() => createCustomPlugin({
    title: '恶意桥接调用',
    checks: [{ id: 'bad2', title: '坏脚本2', script: 'window.webkit.messageHandlers.lab.postMessage({})' }]
  }), /禁止/);

  assert.throws(() => createCustomPlugin({
    title: '伪造压缩动作',
    actions: [{ id: 'c', label: '假压缩', effect: { type: 'compact' } }]
  }), /仅支持 insert 或 toast/);
});
