import { test } from 'node:test';
import assert from 'node:assert/strict';
import { runAgent, runTask, projectFingerprint } from '../src/agent.js';
import {
  assembleSessionMessages,
  buildDeterministicStepCheckpoint,
  canUseChatSessionState,
  compactConversation,
  countValidTurns,
  estimateChatContextTokens,
  estimateSessionStateTokens,
  sanitizeSessionState,
  shouldPreTurnCompact
} from '../src/compact.js';
import { createOptions } from '../src/options-panel.js';
import { runUsage, displayUsage } from '../src/dsh-go/run-info.js';
import { normalizedHarness } from '../src/harness.js';
import { defaultPreferences } from '../src/runtime.js';
import { fromHTML } from '../src/project.js';
import { blankHTML, exampleHTML } from '../src/example.js';
import { newBook, encodeBook, decodeBook } from '../src/revisions.js';
import { attachWorkspace, currentChat, newChat, selectChat, syncWorkspace } from '../src/workspaces.js';

const tinyPng = 'data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/w8AAgMBgwVjHEoAAAAASUVORK5CYII=';

function makeChatReply(req, next, index, usage = null) {
  if (Array.isArray(next)) {
    const toolCalls = (Array.isArray(next[0]) ? next : [next]).map(([name, args], idx) => ({
      id: `tc_${index}_${idx}`,
      type: 'function',
      function: { name, arguments: JSON.stringify(args) }
    }));
    return {
      status: 200,
      body: JSON.stringify({
        id: 'r' + index,
        object: 'chat.completion',
        model: req.model || 'k3.2-flash',
        created: 1,
        choices: [{ index: 0, message: { role: 'assistant', content: null, tool_calls: toolCalls }, finish_reason: 'tool_calls' }],
        ...(usage ? { usage } : {})
      })
    };
  }
  return {
    status: 200,
    body: JSON.stringify({
      id: 'r' + index,
      object: 'chat.completion',
      model: req.model || 'k3.2-flash',
      created: 1,
      choices: [{ index: 0, message: { role: 'assistant', content: String(next ?? '完成。') }, finish_reason: 'stop' }],
      ...(usage ? { usage } : {})
    })
  };
}

function installMinimalDom(t) {
  const makeNode = (tag, id = '') => ({
    tag,
    id,
    value: '',
    textContent: '',
    title: '',
    hidden: false,
    dataset: {},
    style: { setProperty() {} },
    children: [],
    parentElement: { title: '' },
    setAttribute() {},
    replaceChildren(...items) { this.children = items; },
    append(...items) { this.children.push(...items); }
  });
  const nodes = {
    prompt: makeNode('textarea', 'prompt'),
    'context-meter': makeNode('span', 'context-meter'),
    'access-name': makeNode('span', 'access-name'),
    access: makeNode('button', 'access'),
    'thinking-name': makeNode('span', 'thinking-name'),
    'goal-strip': makeNode('button', 'goal-strip')
  };
  const savedDoc = globalThis.document;
  globalThis.document = {
    getElementById: id => nodes[id] || makeNode('div', id),
    createElement: tag => makeNode(tag),
    createElementNS: (_, tag) => makeNode(tag)
  };
  t.after(() => {
    if (savedDoc) globalThis.document = savedDoc;
    else delete globalThis.document;
  });
  return nodes;
}

test('完工切回 idle 态上下文不从 40%+ 骤降至 1%，且含 Critic 返工后的 sessionState 完整回传并在下一轮追问中字节级延续前缀', async t => {
  const nodes = installMinimalDom(t);
  const h = normalizedHarness({ agent: 'builder', team: true, strictReview: true });
  const book = newBook(fromHTML('椭圆课件.html', blankHTML), '空白课件', { blank: true });
  attachWorkspace(book);
  const chat = currentChat(book);

  let busy = 'agent';
  const options = createOptions({
    book: () => book,
    busy: () => busy,
    noBusy() {},
    openSettings() {},
    modal() {},
    close() {},
    confirmChoice() {},
    focus() {},
    notify() {},
    saveSoon() {},
    insert() {},
    estimate: () => 0,
    start() {}
  });
  const prefs = defaultPreferences();

  const capacity = 1048576;
  const usage = runUsage(capacity, () => 1000);
  let estimate = 0;
  let reqCounter = 0;
  const builderRequests = [];

  let builderTurn = 0;
  let qaTurn = 0;
  let criticTurn = 0;

  const mainTx = async (raw, _signal, agentName = '') => {
    const req = JSON.parse(raw);
    const id = 'req-' + (++reqCounter);
    usage.begin(id, estimate, { subagent: Boolean(agentName) });

    if (agentName === '交互验收官') {
      qaTurn++;
      if (qaTurn === 1 || qaTurn === 3) {
        return makeChatReply(req, ['run_browser', { actions: [{ op: 'visible', selector: 'h1' }] }], qaTurn, {
          prompt_tokens: 18000, completion_tokens: 120, prompt_tokens_details: { cached_tokens: 14000 }
        });
      }
      return makeChatReply(req, '交互检查全部通过，passed: true。', qaTurn, {
        prompt_tokens: 21000, completion_tokens: 80, prompt_tokens_details: { cached_tokens: 18000 }
      });
    }

    builderRequests.push(req);
    builderTurn++;
    // Turn 1：写完整页 + 修改 + 回复 -> 42% 上下文（约 435K / 1024K）
    if (builderTurn === 1) {
      return makeChatReply(req, ['write_document', { html: exampleHTML }], builderTurn, {
        prompt_tokens: 220000, completion_tokens: 3000, prompt_tokens_details: { cached_tokens: 180000 }
      });
    }
    if (builderTurn === 2) {
      return makeChatReply(req, ['replace_text', { changes: [{ before: '寻找相等的角', after: '高中椭圆互动微课' }] }], builderTurn, {
        prompt_tokens: 410000, completion_tokens: 1800, prompt_tokens_details: { cached_tokens: 390000 }
      });
    }
    if (builderTurn === 3) {
      return makeChatReply(req, '第一版椭圆互动课件已制作完成。', builderTurn, {
        prompt_tokens: 420000, completion_tokens: 1200, prompt_tokens_details: { cached_tokens: 410000 }
      });
    }
    // Critic Round 1 打回后的返工（revision=2 -> 3，上下文增长至 441.5K ≈ 43%）
    if (builderTurn === 4) {
      return makeChatReply(req, ['edit_file', {
        path: 'index.html',
        revision: 2,
        changes: [{ before: '高中椭圆互动微课', after: '高中椭圆互动微课 · 精修版' }]
      }], builderTurn, {
        prompt_tokens: 435000, completion_tokens: 1500, prompt_tokens_details: { cached_tokens: 420000 }
      });
    }
    if (builderTurn === 5) {
      return makeChatReply(req, '已按视觉验收意见完成精修并复验通过。', builderTurn, {
        prompt_tokens: 440000, completion_tokens: 1500, prompt_tokens_details: { cached_tokens: 435000 }
      });
    }
    // Turn 2（用户完工后发起新一轮追问！直接沿用 revision=3 修改，无需重读整个项目）
    if (builderTurn === 6) {
      return makeChatReply(req, ['edit_file', {
        path: 'index.html',
        revision: 3,
        changes: [{ before: '高中椭圆互动微课 · 精修版', after: '高中椭圆互动微课 · 终极版' }]
      }], builderTurn, {
        prompt_tokens: 452000, completion_tokens: 1200, prompt_tokens_details: { cached_tokens: 440000 }
      });
    }
    return makeChatReply(req, '已按追问更新标题并验证通过。', builderTurn, {
      prompt_tokens: 458000, completion_tokens: 800, prompt_tokens_details: { cached_tokens: 452000 }
    });
  };

  const criticTx = async (raw, _signal, agentName = '视觉验收官') => {
    const req = JSON.parse(raw);
    usage.begin('critic-' + (++reqCounter), estimate, { subagent: Boolean(agentName) });
    criticTurn++;
    const body = criticTurn === 1
      ? '需优化标题\n```json\n{"score":7.8,"passed":false,"blockingIssues":["标题层次不足"],"fixes":[{"selector":"h1","issue":"层次弱","suggestion":"补充精修标注"}]}\n```'
      : '视觉通过\n```json\n{"score":9.4,"passed":true,"blockingIssues":[],"fixes":[]}\n```';
    return makeChatReply(req, body, criticTurn, {
      prompt_tokens: 16000, completion_tokens: 160, prompt_tokens_details: { cached_tokens: 12000 }
    });
  };

  // === Turn 1 执行 ===
  book.messages.push(
    { role: 'user', text: '制作一份高中椭圆互动课件' },
    { role: 'assistant', text: '正在分析任务…', status: 'busy' }
  );
  const turn1Res = await runTask({
    project: book.versions[0].project,
    canWrite: true,
    automatic: true,
    criticGate: true,
    harness: h,
    prompt: '制作一份高中椭圆互动课件',
    config: {
      provider: 'openai',
      model: 'k3.2-flash',
      context: capacity,
      vision: true,
      onUsage: n => { estimate = n; options.count(n); },
      onModelUsage: m => { usage.finish(m); const s = usage.snapshot(); if (s.context > 0) options.count(s.context); }
    },
    criticConfig: { provider: 'openai', model: 'k3.2-flash', context: capacity, vision: true },
    transmit: mainTx,
    criticTransmit: criticTx,
    runTests: async (_html, o) => ({
      ok: true, visualOk: true, width: o.width, height: o.height,
      errors: [], warnings: [], checks: [], screenshot: tinyPng
    })
  });

  // 确认 runTask 回传了 Critic 返工后的最新 sessionState（revision === 3，而非返工前的 revision === 2）
  assert.ok(turn1Res.sessionState, '完工后必须返回有效 sessionState');
  assert.equal(turn1Res.sessionState.revision, 3, 'mergeFollowUp 必须更新 result.sessionState 为返工后最新状态');
  assert.equal(turn1Res.contextTokens, 441500);
  // 确认 sessionState 已清洗掉 AI SDK 冗余大对象（绝无 step.request / step.response.body 内存泄漏）
  for (const s of turn1Res.sessionState.priorSteps) {
    assert.deepEqual(Object.keys(s), ['response']);
    assert.deepEqual(Object.keys(s.response), ['messages']);
  }

  // 模拟 main.js 完工收尾：写回 answer.metrics + chat.sessionState + chat.contextTokens，然后切回 idle（busy = ''）
  const answer1 = book.messages.at(-1);
  answer1.status = 'ok';
  answer1.text = turn1Res.text;
  const finalSnap = usage.snapshot();
  const finalContext = finalSnap.context;
  assert.equal(finalContext, 441500, '并行 Critic 不得拉低主任务最终上下文');

  chat.sessionState = sanitizeSessionState({
    ...turn1Res.sessionState,
    contextTokens: finalContext,
    validTurnCount: countValidTurns(chat.items, chat.compaction || null),
    compactionCount: 0
  });
  chat.contextTokens = finalContext;
  answer1.metrics = {
    steps: turn1Res.steps,
    tools: turn1Res.toolsUsed,
    input: turn1Res.inputTokens,
    output: turn1Res.outputTokens,
    context: finalContext,
    cacheRead: turn1Res.cacheReadTokens
  };

  // === 关键断言 1：完工切回 idle 态后，底栏 #usage-window 与 #context-meter 均保持 43%（绝不跌回 1%！）===
  busy = '';
  const idleContext = options.usage();
  assert.equal(idleContext, 441500, '完工切回 idle 后 options.usage() 必须返回真实校准上下文 441500，绝不跌落到 3.4K');
  const idleDisplay = displayUsage({ ...answer1.metrics, capacity, context: idleContext });
  assert.equal(idleDisplay.pct, 43, '完工后底部进度条必须保持 43%，而非骤降到 1%');
  assert.match(idleDisplay.window, /上下文 43%/);

  // 输入框键入草稿时，上下文平滑累加草稿增量而非跳变
  nodes.prompt.value = '请把标题改成终极版';
  const withDraft = options.usage();
  assert.ok(withDraft > idleContext && withDraft < idleContext + 100);
  nodes.prompt.value = '';

  // === 关键断言 2：Turn 2 用户追问完整延续 Turn 1（含返工）的上下文前缀与 tools/system/revision ===
  const priorChatView = { ...chat, items: chat.items.slice() };
  const resumedSession = canUseChatSessionState(priorChatView, prefs);
  assert.ok(resumedSession, 'Turn 2 开始前应命中有效 sessionState');

  book.messages.push(
    { role: 'user', text: '把标题改成终极版' },
    { role: 'assistant', text: '正在分析任务…', status: 'busy' }
  );
  const turn2Res = await runTask({
    project: turn1Res.project,
    canWrite: false,
    automatic: true,
    criticGate: false,
    harness: h,
    context: chat.items.slice(0, -2),
    sessionState: resumedSession,
    prompt: '把标题改成终极版',
    config: {
      provider: 'openai',
      model: 'k3.2-flash',
      context: capacity,
      vision: true
    },
    transmit: mainTx,
    runTests: async (_html, o) => ({
      ok: true, visualOk: true, width: o.width, height: o.height,
      errors: [], warnings: [], checks: [], screenshot: tinyPng
    })
  });

  assert.ok(turn2Res.project.source.includes('终极版'));
  assert.equal(turn2Res.contextTokens, 458800);
  // Turn 2 首步（builderRequests[5]）与 Turn 1 返工末步（builderRequests[4]）：tools、system、前置 messages 100% 字节级一致！
  const turn1FinalReq = builderRequests[4];
  const turn2FirstReq = builderRequests[5];
  assert.equal(JSON.stringify(turn2FirstReq.tools), JSON.stringify(turn1FinalReq.tools), '跨轮追问工具表必须字节级一致以命中 KV-cache');
  assert.equal(turn2FirstReq.messages[0].content, turn1FinalReq.messages[0].content, '跨轮追问 System Prompt 必须字节级一致');
  assert.deepEqual(
    turn2FirstReq.messages.slice(0, turn1FinalReq.messages.length),
    turn1FinalReq.messages,
    'Turn 2 必须完整延续 Turn 1 全部工具调用与文件读写消息前缀，绝不退化成干瘪摘要！'
  );
  assert.equal(turn2FirstReq.messages[turn1FinalReq.messages.length].role, 'assistant');
  assert.equal(turn2FirstReq.messages.at(-1).role, 'user');
  assert.match(String(turn2FirstReq.messages.at(-1).content), /把标题改成终极版/);
});

test('切换对话、新建对话、持久化落盘重启恢复真实上下文，且兼容旧 .inklab、剥离大图并严守 4 MiB 上限', async () => {
  const proj = fromHTML('物理.html', '<html><body><h1>牛顿定律</h1></body></html>');
  const book = newBook(proj, '初始');
  attachWorkspace(book);
  const chatA = currentChat(book);

  let step = 0;
  const tx = async raw => {
    const req = JSON.parse(raw);
    step++;
    if (step === 1) {
      return makeChatReply(req, ['run_browser', { actions: [{ op: 'screenshot', label: '首屏' }] }], step, {
        prompt_tokens: 380000, completion_tokens: 1500
      });
    }
    return makeChatReply(req, '已完成物理交互动画并截图检查。', step, {
      prompt_tokens: 412000, completion_tokens: 1000
    });
  };
  const res = await runAgent({
    project: proj,
    prompt: '添加受力分析实验并截图',
    config: { provider: 'openai', model: 'k3.2-flash', context: 1048576, vision: true },
    transmit: tx,
    runTests: async (_h, o) => ({
      ok: true, visualOk: true, width: o.width, height: o.height,
      errors: [], warnings: [], checks: [], screenshot: tinyPng
    })
  });

  chatA.items.push(
    { role: 'user', text: '添加受力分析实验并截图' },
    { role: 'assistant', text: res.text, status: 'ok', metrics: { steps: 2, tools: 1, input: 792000, output: 2500, context: res.contextTokens } }
  );
  chatA.sessionState = sanitizeSessionState({
    ...res.sessionState,
    contextTokens: res.contextTokens,
    validTurnCount: countValidTurns(chatA.items),
    compactionCount: 0
  });
  chatA.contextTokens = res.contextTokens;

  // 1) 新开对话必须干净归零，切回 chatA 立即恢复 40%（413K）
  const prefs = defaultPreferences();
  const chatB = newChat(book);
  assert.equal(currentChat(book).id, chatB.id);
  assert.equal(chatB.sessionState, undefined);
  assert.ok(estimateChatContextTokens({ chat: chatB, prefs }) < 100, '新开对话上下文必须干净归零');

  selectChat(book, chatA.id);
  assert.equal(estimateChatContextTokens({ chat: currentChat(book), prefs }), 413000, '切回原对话必须恢复真实上下文');

  // 2) 若后续有一轮失败报错（429/网络中断），不得破坏前一轮有效 sessionState 与上下文
  chatA.items.push(
    { role: 'user', text: '继续优化' },
    { role: 'assistant', text: '模型服务已限流', status: 'error' }
  );
  assert.ok(canUseChatSessionState(chatA, prefs), '失败轮次后仍应保留上一有效轮次的 sessionState');
  assert.equal(estimateChatContextTokens({ chat: chatA, prefs }), 413000);

  // 3) 持久化落盘 -> 重启恢复（decodeBook + attachWorkspace）：
  //    - 落盘自动剥离 base64 视觉截图防体积膨胀；
  //    - 内存中原始 chatA.sessionState 不被破坏；
  //    - 重载后仍恢复真实上下文与有效 sessionState！
  assert.ok(JSON.stringify(chatA.sessionState).includes('iVBORw'), '内存中应保留无损截图以命中 KV 缓存');
  syncWorkspace(book);
  const encoded = encodeBook(book);
  assert.ok(JSON.stringify(chatA.sessionState).includes('iVBORw'), 'syncWorkspace 不得破坏内存中的无损 sessionState');

  const restored = decodeBook(encoded, book.id);
  attachWorkspace(restored);
  const restoredA = restored.workspace.chats.find(c => c.id === chatA.id);
  assert.ok(restoredA.sessionState, '重启重载后必须恢复 chat.sessionState');
  assert.ok(!JSON.stringify(restoredA.sessionState).includes('iVBORw'), '落盘 sessionState 必须剥离 base64 大图');
  assert.ok(restoredA.contextTokens >= 410000 && restoredA.contextTokens <= 413000, `重启后上下文应维持 40% 级别，实测 ${restoredA.contextTokens}`);
  assert.equal(estimateChatContextTokens({ chat: restoredA, prefs }), restoredA.contextTokens);

  // 4) turns === 0（不带入历史）时，不显示也不复用 sessionState
  assert.ok(estimateChatContextTokens({ chat: restoredA, prefs: { ...prefs, turns: 0 } }) < 100);
  assert.equal(canUseChatSessionState(restoredA, { ...prefs, turns: 0 }), null);

  // 5) 分支：从末尾分叉继承 sessionState；从中间历史分叉不继承未来 sessionState
  const cleanBook = newBook(proj, '初始');
  attachWorkspace(cleanBook);
  const c0 = currentChat(cleanBook);
  c0.items.push(
    { role: 'user', text: '第一轮' },
    { role: 'assistant', text: '答一', status: 'ok' },
    { role: 'user', text: '第二轮' },
    { role: 'assistant', text: '答二', status: 'ok' }
  );
  c0.sessionState = sanitizeSessionState({ ...res.sessionState, validTurnCount: 2, compactionCount: 0, contextTokens: 200000 });
  c0.contextTokens = 200000;
  const forkMid = newChat(cleanBook, 1);
  assert.equal(forkMid.sessionState, undefined, '从中间历史分叉不得继承后续轮次的 sessionState');
  selectChat(cleanBook, c0.id);
  const forkEnd = newChat(cleanBook, 3);
  assert.ok(forkEnd.sessionState, '从末尾分叉应继承 sessionState');
  assert.equal(forkEnd.contextTokens, 200000);

  // 6) 超大 sessionState 落盘自动按预算折叠最旧步骤，绝不触发 4 MiB 保存报错
  const giantSteps = Array.from({ length: 30 }, (_, i) => ({
    response: {
      messages: [
        { role: 'assistant', content: [{ type: 'tool-call', toolCallId: `g_${i}`, toolName: 'read_file', input: { path: `f${i}.js` } }] },
        { role: 'tool', content: [{ type: 'tool-result', toolCallId: `g_${i}`, toolName: 'read_file', output: { type: 'text', value: '代码内容'.repeat(16000) } }] }
      ]
    }
  }));
  giantSteps.push({ response: { messages: [{ role: 'assistant', content: [{ type: 'text', text: '大项目已完成。' }] }] } });
  const giantBook = newBook(proj, '大项目');
  attachWorkspace(giantBook);
  const gChat = currentChat(giantBook);
  gChat.items.push({ role: 'user', text: '写超大项目' }, { role: 'assistant', text: '大项目已完成。', status: 'ok' });
  gChat.sessionState = {
    version: 1,
    provider: 'openai',
    model: 'k3.2-flash',
    baseMessages: [{ role: 'user', content: '写超大项目' }],
    priorSteps: giantSteps,
    stepAttachments: [],
    activeEpoch: null,
    epochCount: 0,
    hadWriteDocument: false,
    baseline: 1000,
    lastReportedInputTokens: 600000,
    lastReportedOutputTokens: 1000,
    contextTokens: 601000,
    cacheBreakpoints: { compactionEndIndex: null, historyEndIndex: null },
    revision: 5,
    validTurnCount: 1,
    compactionCount: 0
  };
  gChat.contextTokens = 601000;
  assert.doesNotThrow(() => {
    syncWorkspace(giantBook);
    const payload = encodeBook(giantBook);
    const reopened = decodeBook(payload, giantBook.id);
    attachWorkspace(reopened);
    const rc = currentChat(reopened);
    assert.ok(rc.sessionState, '超预算时应折叠旧步保留有效 sessionState');
    assert.ok(rc.sessionState.priorSteps.length < giantSteps.length, '旧步应已被确定性折叠到 activeEpoch');
    assert.ok(rc.sessionState.activeEpoch?.summaryText, '应生成阶段检查点摘要');
    // 折叠后 contextTokens 必须重算并与实际保留下来的消息量一致（绝不虚报）
    assert.equal(rc.contextTokens, estimateSessionStateTokens(rc.sessionState));
  });

  // 7) 向后兼容旧 .inklab（无 sessionState / 无 contextTokens / 损坏的 sessionState 均安全打开）
  const legacyBook = newBook(proj, '旧项目');
  attachWorkspace(legacyBook);
  currentChat(legacyBook).items.push(
    { role: 'user', text: '旧问题' },
    { role: 'assistant', text: '旧回答', status: 'ok', metrics: { steps: 1, tools: 0, input: 1200, output: 300 } }
  );
  syncWorkspace(legacyBook);
  const legacyRaw = JSON.parse(encodeBook(legacyBook));
  legacyRaw.git.branches[0].workspace.chats[0].sessionState = { broken: true };
  const reopenedLegacy = decodeBook(JSON.stringify(legacyRaw), legacyBook.id);
  attachWorkspace(reopenedLegacy);
  assert.equal(currentChat(reopenedLegacy).sessionState, undefined);
  assert.equal(currentChat(reopenedLegacy).items[1].text, '旧回答');
});

test('跨轮累计上下文逼近阈值触发自动压缩与单轮手动 /compact，压缩后上下文合理回落并清空旧 sessionState', async () => {
  const proj = fromHTML('函数.html', '<html><body><h1>函数</h1></body></html>');
  const prefs = defaultPreferences();

  // 模拟 Turn 1 单轮做完项目，工具轨迹占用 82% 上下文（86K / 100K 窗口）
  const sessionSteps = [
    {
      response: {
        messages: [
          { role: 'assistant', content: [{ type: 'tool-call', toolCallId: 'c1', toolName: 'write_file', input: { path: 'app.js', content: 'const x = 1;' } }] },
          { role: 'tool', content: [{ type: 'tool-result', toolCallId: 'c1', toolName: 'write_file', output: { type: 'json', value: { savedToWorkspace: true, revision: 1 } } }] }
        ]
      }
    },
    {
      response: {
        messages: [{ role: 'assistant', content: [{ type: 'text', text: '已完成函数交互课件初稿。' }] }]
      }
    }
  ];
  const chat = {
    id: 'chat-compact',
    name: '函数课件',
    items: [
      { role: 'user', text: '制作函数单调性课件' },
      { role: 'assistant', text: '已完成函数交互课件初稿。', status: 'ok' }
    ],
    sessionState: sanitizeSessionState({
      version: 1,
      provider: 'openai',
      model: 'test-100k',
      baseMessages: [{ role: 'user', content: '制作函数单调性课件' }],
      priorSteps: sessionSteps,
      stepAttachments: [],
      activeEpoch: null,
      epochCount: 0,
      hadWriteDocument: true,
      baseline: 500,
      lastReportedInputTokens: 78000,
      lastReportedOutputTokens: 1500,
      contextTokens: 79500,
      cacheBreakpoints: { compactionEndIndex: null, historyEndIndex: null },
      revision: 1,
      validTurnCount: 1,
      compactionCount: 0
    }),
    contextTokens: 79500
  };

  // 1) Pre-Turn 判定：真实工作上下文 79.5K + 新提问 + 8192 输出 >= 82% of 100K -> 触发自动压缩！
  const preTokens = estimateChatContextTokens({ chat, prefs, draftText: '再补三道高难度变式题' });
  assert.ok(preTokens >= 79500);
  const decision = shouldPreTurnCompact({
    estimatedTokens: preTokens,
    estimatedBytes: 100000,
    contextWindow: 100000,
    maxOutputTokens: 8192,
    threshold: 0.82,
    autoCompact: true,
    historyCount: 2,
    hasCompaction: false
  });
  assert.equal(decision.shouldCompact, true, '跨轮累计工作上下文超过 82% 阈值时必须触发 Pre-Turn 自动压缩');

  // 2) compactConversation 即使在 chat.items 仅有 1 轮时，结合 sessionState 也能成功执行结构化压缩
  let sawDigestInCompactPrompt = false;
  const compRes = await compactConversation({
    items: chat.items,
    compaction: null,
    sessionState: chat.sessionState,
    config: { provider: 'openai', model: 'test-100k', context: 100000, output: 8192 },
    previousTokens: preTokens,
    auto: true,
    transmit: async raw => {
      const req = JSON.parse(raw);
      if (JSON.stringify(req.messages).includes('app.js')) sawDigestInCompactPrompt = true;
      return makeChatReply(req, '### 1. 用户核心目标与硬性约束\n函数单调性课件。\n### 2. 当前工程与文件状态\n已写入 app.js。', 1, {
        prompt_tokens: 2000, completion_tokens: 120
      });
    }
  });
  assert.equal(compRes.compacted, true, '单轮高上下文 sessionState 必须支持压缩');
  assert.equal(sawDigestInCompactPrompt, true, '压缩提示词必须包含 sessionState 工具轨迹摘要');
  assert.ok(compRes.beforeTokens >= 79500);
  assert.ok(compRes.afterTokens < 1000, '压缩后上下文应显著回落');

  // 3) 应用压缩结果并清空旧 sessionState / contextTokens 后，idle 上下文准确回落至压缩后大小
  chat.compaction = compRes.compaction;
  delete chat.sessionState;
  delete chat.contextTokens;
  chat.items.push(compRes.notice);
  const postCompactTokens = estimateChatContextTokens({ chat, prefs });
  assert.ok(postCompactTokens < 1000, `压缩后上下文应回落至 ~1K 内，实测 ${postCompactTokens}`);
  assert.equal(canUseChatSessionState(chat, prefs), null);
});

test('外部手动编辑源码时跨轮 sessionState 自动检测指纹变化、递增 revision 并提示模型先重读；跨提供商切换安全适配', async () => {
  const projV1 = fromHTML('几何.html', '<html><body><h1>初版几何</h1></body></html>');
  let step = 0;
  const r1 = await runAgent({
    project: projV1,
    prompt: '把标题改成二版几何',
    config: { provider: 'openai', model: 'k3.2-flash' },
    transmit: async raw => {
      const req = JSON.parse(raw);
      step++;
      if (step === 1) {
        return makeChatReply(req, ['edit_file', {
          path: 'index.html',
          revision: 0,
          changes: [{ before: '初版几何', after: '二版几何' }]
        }], step, { prompt_tokens: 5000, completion_tokens: 80 });
      }
      return makeChatReply(req, '已改为二版几何。', step, { prompt_tokens: 5600, completion_tokens: 50 });
    },
    runTests: async (_h, o) => ({ ok: true, visualOk: true, width: o.width, height: o.height, errors: [], warnings: [], checks: [] })
  });
  assert.equal(r1.sessionState.revision, 1);
  assert.equal(r1.sessionState.sourceFingerprint, projectFingerprint(r1.project));

  // 1) 用户在代码面板手动编辑了 HTML（外部变更），Turn 2 若盲用旧 revision=1 必须被拒绝且提示最新元数据
  const manuallyEdited = fromHTML('几何.html', '<html><body><h1>用户手改几何</h1></body></html>');
  const turn2Seen = [];
  let t2Step = 0;
  let editErrorCaught = false;
  await runAgent({
    project: manuallyEdited,
    prompt: '顺便加个副标题',
    sessionState: r1.sessionState,
    config: { provider: 'openai', model: 'k3.2-flash' },
    transmit: async raw => {
      const req = JSON.parse(raw);
      turn2Seen.push(req);
      t2Step++;
      if (t2Step === 1) {
        // 模型盲用旧 revision=1 -> 应被 verifyRevision 拒绝（当前 revision 已自动递增为 2）
        return makeChatReply(req, ['edit_file', {
          path: 'index.html',
          revision: 1,
          changes: [{ before: '二版几何', after: '三版几何' }]
        }], t2Step);
      }
      return makeChatReply(req, '我已看到外部变更提示，重新核对后再修改。', t2Step);
    },
    onStep: e => { if (e.name === 'edit_file' && e.status === 'error') editErrorCaught = true; }
  });
  assert.equal(editErrorCaught, true, '外部变更后旧 revision 必须被拒绝以防覆盖用户手动修改');
  assert.match(String(turn2Seen[0].messages.at(-1).content), /已发生外部变更/);

  // 2) 跨提供商切换：OpenAI（含 reasoning 与带冒号 toolCallId）-> Anthropic 自动清理异构字段且无 400
  const crossSession = sanitizeSessionState({
    ...r1.sessionState,
    provider: 'openai',
    priorSteps: [
      {
        response: {
          messages: [
            {
              role: 'assistant',
              content: [
                { type: 'reasoning', text: '内部思考' },
                { type: 'tool-call', toolCallId: 'call:weird.1', toolName: 'inspect_project', input: {}, providerOptions: { openai: { itemId: 'x' } } }
              ]
            },
            {
              role: 'tool',
              content: [
                { type: 'tool-result', toolCallId: 'call:weird.1', toolName: 'inspect_project', output: { type: 'json', value: { name: '几何.html' } } }
              ]
            }
          ]
        }
      },
      { response: { messages: [{ role: 'assistant', content: [{ type: 'text', text: '看完了' }] }] } }
    ]
  });

  let anthBody = null;
  await runAgent({
    project: r1.project,
    prompt: '用 Claude 接着改',
    sessionState: crossSession,
    config: { provider: 'anthropic', model: 'claude-sonnet-4-5' },
    transmit: async raw => {
      anthBody = JSON.parse(raw);
      return {
        status: 200,
        body: JSON.stringify({
          id: 'm1', type: 'message', role: 'assistant', model: 'claude-sonnet-4-5',
          content: [{ type: 'text', text: '已无缝承接。' }],
          stop_reason: 'end_turn',
          usage: { input_tokens: 6000, output_tokens: 40 }
        })
      };
    }
  });
  assert.ok(anthBody, '切换到 Anthropic 应正常发出请求');
  const toolUseBlock = anthBody.messages[1].content.find(p => p.type === 'tool_use');
  const toolResultBlock = anthBody.messages[2].content.find(p => p.type === 'tool_result');
  assert.match(toolUseBlock.id, /^[a-zA-Z0-9_-]+$/, 'Anthropic tool_use.id 必须符合合法字符集');
  assert.equal(toolUseBlock.id, toolResultBlock.tool_use_id, 'tool_use 与 tool_result 映射 ID 必须一致');
  assert.ok(!anthBody.messages[1].content.some(p => p.type === 'thinking'), '跨提供商不应夹带无签名的异构 thinking 块');

  // 3) 跨提供商切换到 Gemini 3+：无 Google thoughtSignature 的历史工具轨迹安全回退标准历史避免 400
  let gemini3Body = null;
  await runAgent({
    project: r1.project,
    prompt: '用 Gemini 3 接着改',
    context: [
      { role: 'user', text: '把标题改成二版几何' },
      { role: 'assistant', text: '已改为二版几何。', status: 'ok' }
    ],
    sessionState: crossSession,
    config: { provider: 'google', model: 'gemini-3-flash-preview' },
    transmit: async raw => {
      gemini3Body = JSON.parse(raw);
      return {
        status: 200,
        body: JSON.stringify({
          candidates: [{ content: { role: 'model', parts: [{ text: '好的' }] }, finishReason: 'STOP' }],
          usageMetadata: { promptTokenCount: 1500, candidatesTokenCount: 20 }
        })
      };
    }
  });
  assert.ok(gemini3Body);
  assert.ok(!JSON.stringify(gemini3Body.contents).includes('functionCall'), '切到 Gemini 3 时不得发送无 thoughtSignature 的跨提供商 functionCall');

  // 4) assembleSessionMessages 在 extraTailSteps 与 startIdx === steps.length 重合时绝不重复附加同一 continuation
  const assembled = assembleSessionMessages({
    baseMessages: [{ role: 'user', content: '第一轮' }],
    steps: [{ response: { messages: [{ role: 'assistant', content: '答复一' }] } }],
    stepAttachments: [{ atStep: 1, kind: 'continuation', text: '第二轮唯一指令', files: [], tokens: 10 }],
    activeEpoch: { upToStep: 1, summaryText: '检查点', epoch: 1 },
    extraTailSteps: [{ role: 'assistant', content: '压缩尾步' }]
  });
  const occurrences = JSON.stringify(assembled).split('第二轮唯一指令').length - 1;
  assert.equal(occurrences, 1, 'continuation 附件不得在 extraTailSteps 路径被重复拼接两次');
});

test('main.js 与 options-panel.js 关键接线契约检查：持久化 sessionState、Pre-Turn/Manual/Overflow 压缩清理、clearChat 归零', async () => {
  const { readFileSync } = await import('node:fs');
  const mainSrc = readFileSync(new URL('../src/main.js', import.meta.url), 'utf8');
  const optSrc = readFileSync(new URL('../src/options-panel.js', import.meta.url), 'utf8');
  // 1) main.js 将当前对话 sessionState 传入 runTask，并在完工后持久化回 chat.sessionState & chat.contextTokens
  assert.match(mainSrc, /sessionState:\s*activeSession/);
  assert.match(mainSrc, /chat\.sessionState\s*=\s*savedSession/);
  assert.match(mainSrc, /chat\.contextTokens\s*=\s*savedSession\.contextTokens/);
  // 2) Pre-Turn Auto-Compact、Manual /compact、Overflow 重试与 clearChat 均清理旧 sessionState 与 contextTokens
  assert.ok((mainSrc.match(/delete\s+chat\.sessionState/g) || []).length >= 4, '压缩与失效路径必须清理 chat.sessionState');
  assert.match(mainSrc, /delete\s+currentChat\(book\)\.sessionState/);
  assert.match(mainSrc, /delete\s+currentChat\(book\)\.contextTokens/);
  // 3) options-panel.js 通过统一的 estimateChatContextTokens 计算空闲/待发送上下文，并在重置压缩锚点时清理 sessionState
  assert.match(optSrc, /estimateChatContextTokens/);
  assert.match(optSrc, /delete\s+chat\.sessionState/);
  assert.match(optSrc, /delete\s+chat\.contextTokens/);
  // 4) main.js streamStep 补齐新工具图标色标映射；buildDeterministicStepCheckpoint 覆盖 replace_lines 与 replace_in_files（忽略 dryRun）
  assert.match(mainSrc, /search_files:\['pick','violet'\]/);
  assert.match(mainSrc, /replace_in_files:\['compose','amber'\]/);
  assert.match(mainSrc, /replace_lines:\['compose','amber'\]/);
  const checkpoint = buildDeterministicStepCheckpoint({
    steps: [
      {
        response: {
          messages: [
            { role: 'assistant', content: [{ type: 'tool-call', toolCallId: 'rl1', toolName: 'replace_lines', input: { path: 'scripts/math.js' } }] },
            { role: 'tool', content: [{ type: 'tool-result', toolCallId: 'rl1', toolName: 'replace_lines', output: { type: 'json', value: { savedToWorkspace: true } } }] }
          ]
        }
      },
      {
        response: {
          messages: [
            { role: 'assistant', content: [{ type: 'tool-call', toolCallId: 'rif_dry', toolName: 'replace_in_files', input: { query: 'a', replacement: 'b', dryRun: true } }] },
            { role: 'tool', content: [{ type: 'tool-result', toolCallId: 'rif_dry', toolName: 'replace_in_files', output: { type: 'json', value: { dryRun: true, changedFiles: [{ path: 'scripts/dry-only.js', count: 1 }] } } }] }
          ]
        }
      },
      {
        response: {
          messages: [
            { role: 'assistant', content: [{ type: 'tool-call', toolCallId: 'rif_real', toolName: 'replace_in_files', input: { query: 'a', replacement: 'b' } }] },
            { role: 'tool', content: [{ type: 'tool-result', toolCallId: 'rif_real', toolName: 'replace_in_files', output: { type: 'json', value: { savedToWorkspace: true, changedFiles: [{ path: 'scripts/q1.js', count: 2 }, { path: 'styles/theme.css', count: 1 }] } } }] }
          ]
        }
      }
    ]
  });
  assert.match(checkpoint, /scripts\/math\.js/);
  assert.match(checkpoint, /scripts\/q1\.js/);
  assert.match(checkpoint, /styles\/theme\.css/);
  assert.doesNotMatch(checkpoint, /dry-only\.js/);
});

