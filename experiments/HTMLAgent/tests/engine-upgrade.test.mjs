import { test } from 'node:test';
import assert from 'node:assert/strict';
import { zipSync, strToU8 } from 'fflate';
import { runAgent, runTask, parseCriticVerdict } from '../src/agent.js';
import { createScaffold, listScaffolds } from '../src/scaffolds.js';
import { bundleVirtualFiles, compileVueSFC, normalizeVirtualPath } from '../src/compiler.js';
import { listBuiltinRuntimes, getBuiltinRuntimeCode } from '../src/runtimes.js';
import { fromHTML, fromFiles, updateProjectFiles, materialize, exportProjectZip } from '../src/project.js';
import { newBook, active, encodeBook, decodeBook, snapshotBook } from '../src/revisions.js';
import { attachWorkspace, syncWorkspace } from '../src/workspaces.js';
import { canFinalize } from '../src/development.js';
import { reasoningOptions } from '../src/runtime.js';
import { chatCompletion } from '../src/dsh-go/chat-stream.js';
import { normalizedHarness, allAgents, allSkills, resolveAgentID } from '../src/harness.js';
import { installPackageIntoFiles, downloadOpenSourceProject, extractProjectZipToVirtualFiles } from '../src/packages.js';
import { DESIGN_CONSTITUTION, CRITIC_RUBRIC } from '../src/design-system.js';

const tinyPng = 'data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/w8AAgMBgwVjHEoAAAAASUVORK5CYII=';

function mockChat(...responses) {
  const sent = [];
  return Object.assign(async raw => {
    const req = JSON.parse(raw);
    sent.push(req);
    const next = responses.shift();
    if (typeof next === 'function') return next(req, sent.length);
    if (!next) {
      return {
        status: 200,
        body: JSON.stringify({
          id: 'r' + sent.length, object: 'chat.completion', model: req.model || 'test', created: 1,
          choices: [{ index: 0, message: { role: 'assistant', content: '已完成处理。' }, finish_reason: 'stop' }]
        })
      };
    }
    if (Array.isArray(next)) {
      const toolCalls = (Array.isArray(next[0]) ? next : [next]).map(([name, args], idx) => ({
        id: `call_${sent.length}_${idx}`,
        type: 'function',
        function: { name, arguments: JSON.stringify(args) }
      }));
      return {
        status: 200,
        body: JSON.stringify({
          id: 'r' + sent.length, object: 'chat.completion', model: req.model || 'test', created: 1,
          choices: [{ index: 0, message: { role: 'assistant', content: null, tool_calls: toolCalls }, finish_reason: 'tool_calls' }]
        })
      };
    }
    return {
      status: 200,
      body: JSON.stringify({
        id: 'r' + sent.length, object: 'chat.completion', model: req.model || 'test', created: 1,
        choices: [{ index: 0, message: { role: 'assistant', content: String(next) }, finish_reason: 'stop' }]
      })
    };
  }, { sent });
}

test('内置离线运行时与四大脚手架编译打包完整，零诊断告警且支持离线运行', () => {
  const runtimes = listBuiltinRuntimes();
  assert.equal(runtimes.length, 5);
  assert.ok(runtimes.every(r => r.available));
  const katexCSS = getBuiltinRuntimeCode('katex-css');
  assert.ok(katexCSS && !katexCSS.includes('@font-face') && katexCSS.includes('STIX Two Math'));

  const scaffolds = listScaffolds();
  assert.deepEqual(scaffolds.map(s => s.id), ['vanilla-html', 'react-tsx', 'vue-sfc', 'math-interactive']);

  for (const id of scaffolds.map(s => s.id)) {
    const s = createScaffold(id, '抛物线探索');
    const bundled = bundleVirtualFiles(s.files);
    assert.deepEqual(bundled.diagnostics, []);
    assert.ok(bundled.html.includes('抛物线探索'));
    assert.ok(bundled.html.includes('data-ink-bundle="modules"'));
    if (id === 'react-tsx') {
      assert.ok(bundled.usedRuntimes.includes('react') && bundled.usedRuntimes.includes('react-dom'));
      assert.ok(bundled.html.includes('data-ink-runtime="react"'));
    }
    if (id === 'vue-sfc') {
      assert.ok(bundled.usedRuntimes.includes('vue'));
      assert.ok(bundled.html.includes('data-v-'));
    }
    if (id === 'math-interactive') {
      assert.ok(bundled.usedRuntimes.includes('katex') && bundled.usedRuntimes.includes('function-plot'));
    }
  }
});

test('Vue 3 SFC 编译器支持 <script setup lang="ts">、类型导入过滤、泛型 defineProps 与 <style scoped>', () => {
  const sfc = `<template>
    <section class="card"><h2>{{ props.title }}</h2><span>{{ doubled }}</span></section>
  </template>
  <script setup lang="ts">
    import { ref, computed, type Ref } from 'vue';
    const props = defineProps<{ title: string; step?: number }>();
    const n: Ref<number> = ref(3);
    const doubled = computed(() => n.value * 2);
  </script>
  <style scoped>
    .card { padding: 12px; }
    @media (max-width: 600px) { .card { padding: 6px; } }
  </style>`;
  const out = compileVueSFC(sfc, 'src/Demo.vue');
  assert.ok(out.code.includes('props: ["title","step"]'));
  assert.ok(!out.code.includes('return { Ref') && !out.code.includes(', Ref'));
  assert.ok(out.code.includes('doubled'));
  assert.equal(out.styles.length, 1);
  assert.match(out.styles[0], /\.card\[data-v-[0-9a-f]{8}\]/);
});

test('虚拟多文件工程保持 format 2 .inklab 键序兼容并支持导出 ZIP 与回退', () => {
  const s = createScaffold('react-tsx', '多文件演示');
  const proj = fromFiles(s.name, s.files, { stack: s.stack });
  assert.ok(proj.files['src/App.tsx']);
  assert.ok(proj.source.includes('data-ink-runtime="react"'));

  const book = newBook(proj, '初始化');
  attachWorkspace(book);
  syncWorkspace(book);
  const raw = encodeBook(book);
  // 校验 Swift ConversationSnapshot 依赖的 format 2 键序（buffer 紧贴 sources 且以 messages 结尾）
  assert.ok(raw.includes('"buffer":null,"sources":['));
  assert.ok(raw.endsWith('],"messages":[]}'));
  assert.equal(JSON.parse(raw).format, 2);

  const restored = decodeBook(raw, book.id);
  const current = active(restored);
  assert.equal(current.stack, 'react-tsx');
  assert.deepEqual(Object.keys(current.files).sort(), Object.keys(s.files).sort());
  assert.equal(materialize(current), proj.source);

  const zip = exportProjectZip(current);
  assert.ok(zip instanceof Uint8Array && zip[0] === 0x50 && zip[1] === 0x4b);
  assert.equal(normalizeVirtualPath('../evil.js'), '');
  assert.equal(normalizeVirtualPath('src/App.tsx'), 'src/App.tsx');
});

test('同轮多文件 edit_file/write_file 基线兼容、read_file 行号与正则查找、delete_file/rename_file', async () => {
  const s = createScaffold('vanilla-html', '基线测试');
  const project = fromFiles(s.name, s.files, { stack: s.stack });
  const transmit = mockChat(
    // 同轮同时修改两个不同文件，都传入起始 revision: 0 -> 应全部成功！
    [
      ['edit_file', { path: 'styles/app.css', revision: 0, changes: [{ before: 'gap: 10px;', after: 'gap: 14px;' }] }],
      ['write_file', { path: 'scripts/helper.js', revision: 0, content: 'export const label = "辅助";' }]
    ],
    // 行号读取 + 正则不区分大小写搜索 + 重命名 + 删除
    ['read_file', { path: 'styles/app.css', startLine: 1, endLine: 4 }],
    ['find_text', { query: 'GAP:\\s+14px', regex: true, ignoreCase: true }],
    ['rename_file', { from: 'scripts/helper.js', to: 'scripts/util.js', revision: 2 }],
    ['delete_file', { path: 'scripts/util.js', revision: 3 }],
    ['delete_file', { path: 'index.html', revision: 4 }],
    '完成所有文件操作。'
  );
  const steps = [];
  const res = await runAgent({
    project,
    prompt: '编辑并清理辅助文件',
    config: { provider: 'openai', model: 'test-model' },
    transmit,
    onStep: e => { if (e.status !== 'busy') steps.push(e); },
    runTests: async (html, o) => ({ ok: true, visualOk: true, width: o.width, height: o.height, errors: [], warnings: [], checks: [] })
  });
  assert.equal(res.changed, true);
  assert.ok(res.project.files['styles/app.css'].includes('gap: 14px;'));
  assert.equal(Object.hasOwn(res.project.files, 'scripts/helper.js'), false);
  assert.equal(Object.hasOwn(res.project.files, 'scripts/util.js'), false);
  // 禁止删除 index.html 必须报错
  const delErrors = steps.filter(s => s.name === 'delete_file' && s.status === 'error');
  assert.equal(delErrors.length, 1);
  // 验证 read_file 返回了行号且 find_text 返回了正则匹配与 line 字段
  const toolPayloads = transmit.sent.flatMap(r => r.messages.filter(m => m.role === 'tool').map(m => m.content));
  assert.ok(toolPayloads.some(c => c.includes('1: .actions')));
  assert.ok(toolPayloads.some(c => /"line":\d+/.test(c) && c.includes('gap: 14px')));
});

test('chat-stream 兼容 type:"" 工具片段与 Azure/中转扩展字段', async () => {
  const sse = [
    'data: {"id":"1","model":"gpt-x","choices":[{"index":0,"delta":{"role":"assistant","tool_calls":[{"index":0,"id":"tc1","type":"","function":{"name":"inspect_project","arguments":"{"}}]},"finish_reason":null,"content_filter_results":{"hate":{"filtered":false}}}]}',
    'data: {"id":"1","model":"gpt-x","choices":[{"index":0,"delta":{"tool_calls":[{"index":0,"type":"","function":{"arguments":"}"}}]},"finish_reason":"tool_calls"}]}',
    'data: {"id":"1","model":"gpt-x","choices":[],"usage":{"prompt_tokens":12,"completion_tokens":5},"prompt_filter_results":[{"prompt_index":0}]}',
    'data: [DONE]'
  ].join('\n\n') + '\n\n';
  const reply = await chatCompletion(
    async () => ({ status: 200, body: sse }),
    JSON.stringify({ model: 'gpt-x', messages: [{ role: 'user', content: 'hi' }] })
  );
  const parsed = JSON.parse(reply.body);
  assert.equal(parsed.choices[0].message.tool_calls[0].type, 'function');
  assert.equal(parsed.choices[0].message.tool_calls[0].function.name, 'inspect_project');
  assert.equal(parsed.choices[0].message.tool_calls[0].function.arguments, '{}');
  assert.equal(parsed.usage.prompt_tokens, 12);
});

test('Anthropic 非自适应高档思考预算不挤压正文输出空间', () => {
  const opt4k = reasoningOptions({ provider: 'anthropic', model: 'claude-sonnet-4-5', effort: 'high', output: 4096 });
  assert.equal(opt4k.anthropic.thinking.budgetTokens, 2048);
  const opt8k = reasoningOptions({ provider: 'anthropic', model: 'claude-sonnet-4-5', effort: 'high', output: 8192 });
  assert.equal(opt8k.anthropic.thinking.budgetTokens, 4096);
});

test('跨协议视觉自检与画布双通道：工具结果零 base64 泄漏、视觉模型经 user 附送图片、纯文本模型安全降级、零连续 user 消息', async () => {
  const project = fromHTML('画布同步.html', '<html><body><h1>草图</h1></body></html>');
  const canvas = {
    read: async ({ scope }) => ({
      revision: 'rev-9', kind: 'paper', pageIndex: 0, pageCount: 2, scope,
      imageDataURL: tinyPng,
      structuredJSON: JSON.stringify({ ocr: ['标题：勾股定理'], shapes: [{ kind: 'rect' }] })
    }),
    listPages: async () => ({ pages: [{ pageIndex: 0, title: '第 1 页', isBoard: false, hasInk: true, textPreview: '勾股定理' }] }),
    importImage: async () => ({ name: 'diagram.png', mime: 'image/png', dataBase64: tinyPng.split(',')[1] })
  };

  // 1) 视觉模型（vision: true）
  const visionTx = mockChat(
    ['read_note_canvas', { scope: 'viewport', include_image: true }],
    ['run_browser', { actions: [{ op: 'screenshot', label: '首屏' }] }],
    ['import_note_image', { item_id: 'img-1' }],
    '已结合草图与截图完成核对。'
  );
  const vRes = await runAgent({
    project,
    prompt: '按画布草图检查页面',
    config: { provider: 'openai', model: 'gpt-4o', vision: true },
    canvas,
    transmit: visionTx,
    runTests: async (html, o) => ({
      ok: true, visualOk: true, width: o.width, height: o.height, errors: [], warnings: [],
      checks: [{ op: 'screenshot', ok: true, detail: '首屏' }],
      screenshot: tinyPng
    })
  });
  assert.equal(vRes.project.assets.length, 1);
  // 校验所有 tool 消息中严禁出现 base64 图片数据（防 openai-compatible JSON.stringify 炸裂）
  for (const req of visionTx.sent) {
    for (const msg of req.messages) {
      if (msg.role === 'tool') {
        assert.ok(!String(msg.content).includes('iVBORw'), 'tool-result 不得直接携带 base64 图片');
      }
    }
    // 校验严禁出现连续两条 role === 'user'
    for (let i = 1; i < req.messages.length; i++) {
      assert.notEqual(req.messages[i - 1].role === 'user' && req.messages[i].role === 'user', true, '不得出现连续两条 user 消息');
    }
  }
  // 第 2、3 轮请求中，图片通过 role:'user' 补充消息发送给视觉模型
  assert.ok(JSON.stringify(visionTx.sent[1].messages).includes('iVBORw'));
  assert.ok(JSON.stringify(visionTx.sent[2].messages).includes('iVBORw'));

  // 2) 纯文本模型（vision: false）：完全不发图片字节，自动降级为结构化提示
  const textTx = mockChat(
    ['read_note_canvas', { scope: 'viewport', include_image: true }],
    '已按结构化 OCR 检查完毕。'
  );
  await runAgent({
    project,
    prompt: '按结构化画布检查',
    config: { provider: 'openai', model: 'deepseek-text', vision: false },
    canvas,
    transmit: textTx,
    runTests: async (html, o) => ({ ok: true, visualOk: true, width: o.width, height: o.height, errors: [], warnings: [], checks: [] })
  });
  assert.ok(!JSON.stringify(textTx.sent[1]).includes('iVBORw'));
  assert.match(JSON.stringify(textTx.sent[1]), /未启用视觉输入/);
});

test('runTask 回归套件不被失败探索动作污染，且 visualOk:false 阻断完成并触发自动自修', async () => {
  const project = fromHTML('视觉门控.html', '<html><body><h1>原始标题</h1><p>2^n</p></body></html>');
  const seenActions = [];
  const transmit = mockChat(
    ['run_browser', { actions: [{ op: 'click', selector: '#wrong-typo' }] }], // 失败的探索性调试动作
    ['replace_text', { changes: [{ before: '原始标题', after: '初版标题' }] }],
    ['run_browser', { actions: [{ op: 'visible', selector: 'h1' }] }],
    '初版完成。',
    // 自动复查时检测到 visualOk: false（存在原始 ASCII 数学符号 2^n），自动触发自修：
    ['replace_text', { changes: [{ before: '2^n', after: '2<sup>n</sup>' }] }],
    '已修复原始 ASCII 数学符号。'
  );
  const res = await runTask({
    project,
    prompt: '优化标题并确保公式排版合规',
    config: { provider: 'openai', model: 'test-model' },
    automatic: true,
    transmit,
    runTests: async (html, o) => {
      if (o.actions?.length) seenActions.push(o.actions.map(a => a.selector || a.op).join(','));
      if (o.actions?.some(a => a.selector === '#wrong-typo')) {
        return { ok: false, visualOk: true, width: o.width, height: o.height, errors: [], warnings: [], checks: [{ op: 'click', ok: false, detail: '未找到 #wrong-typo' }] };
      }
      const hasAscii = html.includes('2^n');
      return {
        ok: true,
        visualOk: !hasAscii,
        visualIssues: hasAscii ? ['存在原始 ASCII 数学符号：2^n'] : [],
        width: o.width,
        height: o.height,
        errors: [],
        warnings: [],
        checks: (o.actions || []).map(a => ({ op: a.op, ok: true, detail: 'ok' }))
      };
    }
  });
  assert.equal(res.project.source.includes('2<sup>n</sup>'), true);
  assert.equal(canFinalize({ access: { automatic: true }, reports: [{ ok: true, visualOk: false }] }), false);
  assert.equal(canFinalize({ access: { automatic: true }, reports: res.reports }), true);
  // 失败的探索性 #wrong-typo 动作只出现过 1 次，从未污染最终回归 suite！
  assert.equal(seenActions.filter(x => x.includes('#wrong-typo')).length, 1);
});

test('4 角色 Swarm、旧角色迁移、审美与评分细则解析，以及独立视觉+交互并行 Critic 打回闭环（含独立 Critic 模型与 2 轮上限）', async () => {
  const h = normalizedHarness({ agent: 'developer', team: true });
  assert.equal(h.agent, 'builder');
  assert.equal(resolveAgentID('tester'), 'qa-verifier');
  assert.equal(resolveAgentID('reviewer'), 'visual-critic');
  assert.equal(resolveAgentID('layout'), 'architect');
  assert.deepEqual(allAgents(h).map(a => a.id), ['builder', 'architect', 'visual-critic', 'qa-verifier']);
  assert.ok(allSkills(h).some(s => s.id === 'math-typesetting'));
  assert.ok(DESIGN_CONSTITUTION.includes(':root') && CRITIC_RUBRIC.includes('8.5'));

  const vLow = parseCriticVerdict('问题较多\n```json\n{"score":7.2,"passed":true,"blockingIssues":[],"fixes":[{"selector":"h1","issue":"太挤","suggestion":"加大间距"}]}\n```');
  assert.equal(vLow.passed, false);
  assert.equal(vLow.score, 7.2);

  // 端到端测试：Builder 改稿 -> 并行 visual-critic(走独立 criticTransmit!) + qa-verifier(真实调用 run_browser!) -> 第 1 轮打回 -> Builder 按选择器返工 -> 第 2 轮通过
  const project = fromHTML('验收测试.html', '<html><body><h1 id="t">旧标题</h1></body></html>');
  let criticCalls = 0;
  let qaBrowserCalls = 0;
  const mainTx = mockChat(
    // Builder 初次开发
    ['replace_text', { changes: [{ before: '旧标题', after: '一版标题' }] }],
    '开发完成。',
    // 第 1 轮 QA Verifier（必须真实执行 run_browser）
    ['run_browser', { actions: [{ op: 'visible', selector: '#t' }] }],
    () => {
      qaBrowserCalls++;
      return {
        status: 200,
        body: JSON.stringify({
          id: 'qa1', object: 'chat.completion', model: 'main', created: 1,
          choices: [{ index: 0, message: { role: 'assistant', content: '交互检查全部通过，passed: true。' }, finish_reason: 'stop' }]
        })
      };
    },
    // Builder 收到视觉验收官打回后精准返工
    ['replace_text', { changes: [{ before: '一版标题', after: '精修标题' }] }],
    '已按 #t 选择器完成精修。',
    // 第 2 轮 QA Verifier（再次真实执行 run_browser）
    ['run_browser', { actions: [{ op: 'visible', selector: '#t' }] }],
    () => {
      qaBrowserCalls++;
      return {
        status: 200,
        body: JSON.stringify({
          id: 'qa2', object: 'chat.completion', model: 'main', created: 1,
          choices: [{ index: 0, message: { role: 'assistant', content: '第 2 轮交互通过，passed: true。' }, finish_reason: 'stop' }]
        })
      };
    }
  );
  const criticTx = async raw => {
    const req = JSON.parse(raw);
    criticCalls++;
    assert.equal(req.model, 'dedicated-vision-critic');
    const verdict = criticCalls === 1
      ? '排版偏紧\n```json\n{"score":7.4,"passed":false,"blockingIssues":["标题间距偏紧"],"fixes":[{"selector":"#t","issue":"间距偏紧","suggestion":"margin-bottom:24px"}]}\n```'
      : '视觉精致\n```json\n{"score":9.2,"passed":true,"blockingIssues":[],"fixes":[]}\n```';
    return {
      status: 200,
      body: JSON.stringify({
        id: 'c' + criticCalls, object: 'chat.completion', model: req.model, created: 1,
        choices: [{ index: 0, message: { role: 'assistant', content: verdict }, finish_reason: 'stop' }]
      })
    };
  };

  const peers = [];
  const res = await runTask({
    project,
    prompt: '美化标题',
    config: { provider: 'openai', model: 'main', vision: true },
    criticConfig: { provider: 'openai', model: 'dedicated-vision-critic', vision: true },
    criticTransmit: criticTx,
    criticGate: true,
    automatic: true,
    harness: h,
    transmit: mainTx,
    onPeer: p => peers.push({ ...p }),
    runTests: async (html, o) => ({
      ok: true, visualOk: true, width: o.width, height: o.height, errors: [], warnings: [],
      checks: [], screenshot: tinyPng
    })
  });

  assert.equal(criticCalls, 2);
  assert.equal(qaBrowserCalls, 2);
  assert.equal(res.criticRounds, 2);
  assert.equal(res.criticPassed, true);
  assert.ok(res.project.source.includes('精修标题'));
  assert.ok(peers.some(p => p.name === '视觉与排版验收官' && p.status === 'ok'));
});

test('Critic 门控 fail-closed 与异常安全收敛：子代理异常、QA 未调用 run_browser 或无截图均绝不误判 passed 且不触发无效返工死循环', async () => {
  const h = normalizedHarness({ agent: 'builder', team: true });
  const project = fromHTML('防放水.html', '<html><body><h1 id="t">旧</h1></body></html>');

  // 场景 A：QA 口头说 passed:true 但从未调 run_browser，且视觉验收官缺少截图（runTests 未返回 screenshot）
  const noEvidenceTx = mockChat(
    ['replace_text', { changes: [{ before: '旧', after: '新' }] }],
    '改完了。',
    // QA 不调用 run_browser 直接口头通过
    '口头通过，passed: true。'
  );
  const peersA = [];
  const resA = await runTask({
    project,
    prompt: '改标题',
    config: { provider: 'openai', model: 'main', vision: true },
    criticConfig: { provider: 'openai', model: 'critic', vision: true },
    criticTransmit: async () => ({
      status: 200,
      body: JSON.stringify({
        id: 'vc1', object: 'chat.completion', model: 'critic', created: 1,
        choices: [{ index: 0, message: { role: 'assistant', content: '```json\n{"score":9.5,"passed":true,"blockingIssues":[],"fixes":[]}\n```' }, finish_reason: 'stop' }]
      })
    }),
    criticGate: true,
    automatic: true,
    harness: h,
    transmit: noEvidenceTx,
    onPeer: p => { if (!peersA.includes(p)) peersA.push(p); },
    runTests: async (html, o) => ({ ok: true, visualOk: true, width: o.width, height: o.height, errors: [], warnings: [], checks: [] })
  });
  assert.equal(resA.criticPassed, false);
  assert.equal(resA.criticDegraded, true);
  assert.equal(resA.criticRounds, 1, '缺少截图或 QA 未调浏览器属验收官侧降级，不得触发无效返工重跑');
  const notesA = (resA.criticNotes || []).join('\n');
  assert.match(notesA, /缺少真实渲染截图/);
  assert.match(notesA, /未调用 run_browser/);

  // 场景 B：视觉验收官子代理抛出异常（!item.ok），绝不静默跳过标 passed: true，也不盲目驱动 Builder 返工重跑
  const errTx = mockChat(
    ['replace_text', { changes: [{ before: '旧', after: '新2' }] }],
    '改完了。',
    ['run_browser', { actions: [{ op: 'visible', selector: '#t' }] }],
    'QA 真实通过。'
  );
  const peersB = [];
  const resB = await runTask({
    project,
    prompt: '改标题',
    config: { provider: 'openai', model: 'main', vision: true },
    criticConfig: { provider: 'openai', model: 'critic', vision: true },
    criticTransmit: async () => { throw new Error('模拟视觉验收网关超时'); },
    criticGate: true,
    automatic: true,
    harness: h,
    transmit: errTx,
    onPeer: p => { if (!peersB.includes(p)) peersB.push(p); },
    runTests: async (html, o) => ({ ok: true, visualOk: true, width: o.width, height: o.height, errors: [], warnings: [], checks: [], screenshot: tinyPng })
  });
  assert.equal(resB.criticPassed, false);
  assert.equal(resB.criticDegraded, true);
  assert.equal(resB.criticRounds, 1);
  assert.match((resB.criticNotes || []).join('\n'), /模拟视觉验收网关超时/);
  assert.ok(peersB.some(p => p.id === 'visual-critic' && p.status === 'error' && p.text.includes('模拟视觉验收网关超时')));
});

test('list_scaffolds 只读工具在常规与 Plan 模式下均可调用，且委派文本绝不拼入 undefined', async () => {
  const project = fromHTML('脚手架查询.html', '<html><body><h1>空</h1></body></html>');
  const tx = mockChat(['list_scaffolds', {}], '已列出脚手架。');
  await runAgent({
    project,
    prompt: '查看可用脚手架与内置运行时',
    plan: true,
    config: { provider: 'openai', model: 'test-model' },
    transmit: tx
  });
  const toolMsg = tx.sent[1].messages.find(m => m.role === 'tool');
  assert.ok(toolMsg && toolMsg.content.includes('react-tsx') && toolMsg.content.includes('function-plot'));

  const { installTeam } = await import('../src/team-tools.js');
  const { tool } = await import('ai');
  const { z } = await import('zod');
  const harness = normalizedHarness({ agent: 'builder', team: true });
  const tools = {}, rules = [];
  const capturedTexts = [];
  installTeam({
    tools, rules, harness,
    define: (_name, description, shape, execute) => tool({ description, inputSchema: z.object(shape), execute }),
    delegate: async ({ agent, requestText }) => {
      capturedTexts.push({ id: agent.id, requestText });
      assert.ok(typeof agent.prompt === 'string' && agent.prompt.length > 0);
      assert.ok(!requestText.includes('undefined'));
      assert.ok(!requestText.includes('\n\n本次任务'));
      return agent.id + ': OK';
    }
  });
  await tools.send.execute({ to: 'visual-critic', message: '请检查排版' });
  const res = await tools.send_parallel.execute({
    tasks: [
      { to: 'visual-critic', message: '请检查排版' },
      { to: 'qa-verifier', message: '请检查交互' }
    ]
  });
  assert.equal(capturedTexts.length, 3);
  assert.equal(res.results.length, 2);
  assert.ok(res.results.every(r => r.ok && r.text.endsWith(': OK')));
});

test('在线依赖包安装（vendor/ 离线打包）与公开 GitHub ZIP 开源项目安全解压导入', async () => {
  const installed = await installPackageIntoFiles({
    files: {
      'index.html': '<!doctype html><html><body><div id="out"></div><script type="module" src="./app.js"></script></body></html>',
      'app.js': 'import greet from "mini-greet"; document.getElementById("out").textContent = greet();'
    },
    name: 'mini-greet',
    version: '1.0.0',
    fetcher: async url => ({ url, body: 'export default function(){ return "离线包生效"; }', bytes: 42 })
  });
  assert.equal(installed.entry, 'vendor/mini-greet.js');
  assert.ok(installed.files['vendor/packages.json'].includes('mini-greet'));
  const bundled = bundleVirtualFiles(installed.files);
  assert.deepEqual(bundled.diagnostics, []);
  assert.ok(bundled.html.includes('离线包生效'));

  // 构造模拟 GitHub codeload ZIP（含单一顶层目录与 node_modules 忽略）
  const zipBytes = zipSync({
    'demo-repo-main/index.html': strToU8('<!doctype html><html><body><h1>开源模板</h1><script type="module" src="./src/app.ts"></script></body></html>'),
    'demo-repo-main/src/app.ts': strToU8('const title: string = "TS 导入"; console.log(title);'),
    'demo-repo-main/node_modules/ignored/index.js': strToU8('ignored'),
    'demo-repo-main/README.md': strToU8('# ignored markdown')
  });
  const imported = await downloadOpenSourceProject({
    repo: 'example/demo-repo',
    branch: 'main',
    fetcher: async url => ({ url, data: zipBytes })
  });
  assert.deepEqual(imported.fileList, ['index.html', 'src/app.ts']);
  assert.ok(!Object.hasOwn(imported.files, 'node_modules/ignored/index.js'));

  // Zip-Slip 路径穿越防护
  const evilZip = zipSync({ '../escape.js': strToU8('alert(1)') });
  assert.throws(() => extractProjectZipToVirtualFiles(evilZip), /不安全/);
});
