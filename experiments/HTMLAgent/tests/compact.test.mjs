import { test } from 'node:test';
import assert from 'node:assert/strict';
import {
  buildStableTurnMessages,
  compactConversation,
  isContextOverflowError,
  normalizeChatHistory,
  selectCompactionSplit,
  shouldPreTurnCompact
} from '../src/compact.js';
import { runAgent, runTask } from '../src/agent.js';
import {
  applyPromptCacheOptions,
  clearDisabledCacheConnections,
  normalizeProviderUsageBody
} from '../src/models.js';
import { configured, defaultPreferences, inferContextWindow, modelFeatures, validPreferences } from '../src/runtime.js';
import { normalizedHarness, validateSkill } from '../src/harness.js';
import { fromHTML } from '../src/project.js';
import { blankHTML, exampleHTML } from '../src/example.js';
import { newBook, decodeBook, encodeBook } from '../src/revisions.js';
import { attachWorkspace, currentChat, newChat, syncWorkspace } from '../src/workspaces.js';
import { runUsage, displayUsage } from '../src/dsh-go/run-info.js';
import { usageStats } from '../src/dsh-go/preferences.js';
import { gatewayCompletion } from '../src/dsh-go/gateway-stream.js';
import { chatCompletion } from '../src/dsh-go/chat-stream.js';
import {
  AUTO_COMPACT_PLUGIN_ID,
  defaultPlugins,
  installPlugin,
  invokePlugin,
  isAutoCompactPluginEnabled,
  togglePlugin
} from '../src/dsh-plugins/index.js';

const project = fromHTML('微积分.html', '<html><body><h1>微积分入门</h1></body></html>');
const tinyPng = 'data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/w8AAgMBgwVjHEoAAAAASUVORK5CYII=';

function mockOpenAI(...responses) {
  const sent = [];
  return Object.assign(async raw => {
    const req = JSON.parse(raw);
    sent.push(req);
    const next = responses.shift();
    if (typeof next === 'function') return next(req, sent.length);
    if (Array.isArray(next)) {
      const toolCalls = (Array.isArray(next[0]) ? next : [next]).map(([name, args], idx) => ({
        id: `tc_${sent.length}_${idx}`,
        type: 'function',
        function: { name, arguments: JSON.stringify(args) }
      }));
      return {
        status: 200,
        body: JSON.stringify({
          id: 'r' + sent.length, object: 'chat.completion', model: req.model, created: 1,
          choices: [{ index: 0, message: { role: 'assistant', content: null, tool_calls: toolCalls }, finish_reason: 'tool_calls' }],
          usage: { prompt_tokens: 4000, completion_tokens: 120, prompt_tokens_details: { cached_tokens: 3200 } }
        })
      };
    }
    return {
      status: 200,
      body: JSON.stringify({
        id: 'r' + sent.length, object: 'chat.completion', model: req.model, created: 1,
        choices: [{ index: 0, message: { role: 'assistant', content: String(next || '完成。') }, finish_reason: 'stop' }],
        usage: { prompt_tokens: 4200, completion_tokens: 100, prompt_tokens_details: { cached_tokens: 3600 } }
      })
    };
  }, { sent });
}

test('默认全量历史（turns: -1）、autoCompact 默认开启与大窗口模型自动推断', () => {
  const def = defaultPreferences();
  assert.equal(def.turns, -1);
  assert.equal(def.autoCompact, true);
  assert.equal(def.compactThreshold, 0.82);
  assert.equal(def.harness.autoCompact, true);
  assert.equal(def.harness.compactThreshold, 0.82);

  // 顶层与 harness 内字段双向同步，且保留旧数字选项兼容
  const viaTop = validPreferences({ turns: 8, autoCompact: false, compactThreshold: 0.75 });
  assert.equal(viaTop.turns, 8);
  assert.equal(viaTop.autoCompact, false);
  assert.equal(viaTop.harness.autoCompact, false);
  assert.equal(viaTop.compactThreshold, 0.75);
  assert.equal(viaTop.harness.compactThreshold, 0.75);

  const viaHarness = validPreferences({ harness: { autoCompact: false, compactThreshold: 0.88 } });
  assert.equal(viaHarness.autoCompact, false);
  assert.equal(viaHarness.compactThreshold, 0.88);

  // 已知大窗口模型不再误退回 64K
  assert.equal(inferContextWindow('anthropic', 'claude-sonnet-4-5'), 200000);
  assert.equal(inferContextWindow('google', 'gemini-2.5-pro'), 1048576);
  assert.equal(inferContextWindow('deepseek', 'deepseek-chat'), 131072);
  assert.equal(inferContextWindow('openai', 'gpt-5-mini'), 256000);
  assert.equal(inferContextWindow('alibaba', 'qwen3.5-plus'), 131072);
  assert.equal(modelFeatures({ provider: 'anthropic', model: 'claude-sonnet-4-5' }).context, 200000);
  assert.equal(configured({ provider: 'anthropic', model: 'claude-sonnet-4-5' }, def).context, 200000);
  // 服务端声明的 info.context 优先，用户显式窗口不受推断上限误砍
  assert.equal(configured({ provider: 'anthropic', model: 'claude-sonnet-4-5', info: { context: 1000000 } }, def).context, 1000000);
  assert.equal(configured({ provider: 'anthropic', model: 'claude-sonnet-4-5' }, { ...def, context: 262144 }).context, 262144);

  // compact / 压缩 为保留命令名，不得被自定义技能占用
  assert.throws(() => validateSkill({ id: 'compact', description: 'd', body: 'b' }), /冲突/);
  assert.throws(() => validateSkill({ id: '压缩', description: 'd', body: 'b' }), /冲突/);
});

test('跨轮真实多轮 messages[] 前缀字节级完全稳定；/skill 与 resumeGeneration 不污染 System Prompt；write_document 不在循环内删工具', async () => {
  const h = normalizedHarness({
    globalPrompt: '固定全局规范',
    skills: [{ id: 'formula', description: '公式', body: '必须使用上下分式。' }]
  });
  const history = [
    { role: 'user', text: '第一轮：建立微积分目录' },
    { role: 'assistant', text: '已建立目录并验证通过。', status: 'ok' },
    { role: 'notice', text: '这是本地提示，不应进入模型历史' },
    { role: 'user', text: '这一轮失败了' },
    { role: 'assistant', text: '网络超时', status: 'error' },
    { role: 'user', text: '第二轮：补充导数图像' },
    { role: 'assistant', text: '已补充导数动画。', status: 'ok' }
  ];

  // Turn 3（含 /formula 技能）
  const tx3 = mockOpenAI('第三轮完成。');
  await runAgent({
    project,
    prompt: '/formula 第三轮：检查公式排版',
    context: history,
    harness: h,
    config: { provider: 'openai', model: 'test-model' },
    transmit: tx3
  });

  // Turn 4（含 resumeGeneration 续写提示 + 追加了 Turn 3 历史）
  const historyAfter3 = [
    ...history,
    { role: 'user', text: '/formula 第三轮：检查公式排版' },
    { role: 'assistant', text: '第三轮完成。', status: 'ok' }
  ];
  const tx4 = mockOpenAI('第四轮完成。');
  await runAgent({
    project,
    prompt: '第四轮：增加例题',
    context: historyAfter3,
    harness: h,
    config: { provider: 'openai', model: 'test-model', resumeGeneration: true },
    transmit: tx4
  });

  const req3 = tx3.sent[0];
  const req4 = tx4.sent[0];
  // 1) System Prompt 和 tools 100% 字节级一致（/formula 与 resumeGeneration 绝不污染 System Prompt）
  assert.equal(req3.messages[0].content, req4.messages[0].content);
  assert.equal(JSON.stringify(req3.tools), JSON.stringify(req4.tools));
  assert.doesNotMatch(req3.messages[0].content, /必须使用上下分式/);
  assert.doesNotMatch(req4.messages[0].content, /上次生成中断/);
  assert.match(req3.messages.at(-1).content, /必须使用上下分式/);
  assert.match(req4.messages.at(-1).content, /上次生成中断/);

  // 2) 历史消息作为真实多轮 messages[] 位于前部，且跳过 notice 与失败对；Turn 4 前 5 条消息与 Turn 3 前 5 条（含 system + 2 轮历史）100% 字节一致！
  assert.deepEqual(req3.messages.slice(0, 5), req4.messages.slice(0, 5));
  assert.equal(req3.messages[1].role, 'user');
  assert.equal(req3.messages[1].content, '第一轮：建立微积分目录');
  assert.equal(req3.messages[2].role, 'assistant');
  assert.equal(req3.messages[3].role, 'user');
  assert.equal(req3.messages[3].content, '第二轮：补充导数图像');
  assert.equal(req3.messages[4].role, 'assistant');
  assert.equal(req3.messages[5].role, 'user');
  // 绝不包含失败对或 notice
  assert.ok(!JSON.stringify(req3.messages).includes('网络超时'));
  assert.ok(!JSON.stringify(req3.messages).includes('本地提示'));

  // 3) 空白项目首写后工具表 100% 保持不变，且二次调用 write_document 由内部守卫拒绝
  const blankTx = mockOpenAI(
    ['write_document', { html: exampleHTML }],
    ['write_document', { html: exampleHTML }],
    '已改为局部编辑完成。'
  );
  const blankSteps = [];
  await runAgent({
    project: fromHTML('空.html', blankHTML),
    canWrite: true,
    prompt: '写首页',
    config: { provider: 'openai', model: 'test-model' },
    transmit: blankTx,
    onStep: e => { if (e.status !== 'busy') blankSteps.push(e); },
    runTests: async (html, o) => ({ ok: true, visualOk: true, width: o.width, height: o.height, errors: [], warnings: [], checks: [] })
  });
  assert.equal(JSON.stringify(blankTx.sent[0].tools), JSON.stringify(blankTx.sent[1].tools));
  assert.equal(JSON.stringify(blankTx.sent[1].tools), JSON.stringify(blankTx.sent[2].tools));
  assert.equal(blankSteps.filter(s => s.name === 'write_document' && s.status === 'error').length, 1);
});

test('单轮循环视觉截图在后续 steer 注入时持久保留不消失，前缀严格 Append-Only', async () => {
  const steerQueue = [];
  let sawScreenshotStep = false;
  const tx = mockOpenAI(
    ['run_browser', { actions: [{ op: 'screenshot', label: '首屏' }] }],
    ['inspect_project', {}],
    '已依据截图和纠偏完成检查。'
  );
  await runAgent({
    project,
    prompt: '截图并核对',
    config: { provider: 'openai', model: 'gpt-4o', vision: true },
    transmit: tx,
    consumeSteer: () => steerQueue.splice(0, steerQueue.length),
    onStep: e => {
      if (e.name === 'run_browser' && e.status === 'ok') sawScreenshotStep = true;
      if (e.name === 'inspect_project' && e.status === 'ok' && sawScreenshotStep) {
        steerQueue.push('把标题字号放大到 28px');
      }
    },
    runTests: async (html, o) => ({
      ok: true, visualOk: true, width: o.width, height: o.height, errors: [], warnings: [], checks: [], screenshot: tinyPng
    })
  });
  // 第 2 次与第 3 次请求均保留第 1 步截图，且第 3 次请求前缀与第 2 次请求完全一致！
  assert.ok(JSON.stringify(tx.sent[1].messages).includes('iVBORw'));
  assert.ok(JSON.stringify(tx.sent[2].messages).includes('iVBORw'));
  assert.deepEqual(tx.sent[2].messages.slice(0, tx.sent[1].messages.length), tx.sent[1].messages);
});

test('Anthropic 显式 cache_control 断点 ≤ 4、跳过 thinking 块，400 拒绝自动降级；Alibaba 与 OpenAI prompt_cache_key 精准生效', async () => {
  clearDisabledCacheConnections();

  // 1) Anthropic 断点总数 ≤ 4，含 compaction + history + current，且跳过 thinking 块
  const anthBody = {
    model: 'claude-sonnet-4-5',
    system: '系统指令',
    messages: [
      { role: 'user', content: '压缩摘要' },
      { role: 'assistant', content: '承接摘要' },
      { role: 'user', content: '历史 1' },
      { role: 'assistant', content: [{ type: 'thinking', thinking: '思考' }, { type: 'text', text: '回答 1' }] },
      { role: 'user', content: '当前任务' }
    ]
  };
  const applied = applyPromptCacheOptions('anthropic', anthBody, {
    connectionID: 'anth-1',
    cacheBreakpoints: { compactionEndIndex: 1, historyEndIndex: 3 }
  });
  assert.equal(applied, true);
  assert.deepEqual(anthBody.system[0].cache_control, { type: 'ephemeral' });
  const countBreakpoints = body => {
    let n = 0;
    for (const s of Array.isArray(body.system) ? body.system : []) if (s?.cache_control) n++;
    for (const m of body.messages || []) {
      for (const b of Array.isArray(m.content) ? m.content : []) {
        if (b?.cache_control) {
          assert.notEqual(b.type, 'thinking');
          n++;
        }
      }
    }
    return n;
  };
  assert.equal(countBreakpoints(anthBody), 4);
  assert.equal(anthBody.messages[3].content[0].cache_control, undefined);
  assert.deepEqual(anthBody.messages[3].content[1].cache_control, { type: 'ephemeral' });

  // 2) Anthropic 第三方代理返回 400 拒收 cache_control 时自动降级剥离重试一次并记忆连接
  const seen = [];
  await runAgent({
    project,
    prompt: '测试降级',
    config: { provider: 'anthropic', model: 'claude-sonnet-4-5', connectionID: 'anth-fallback' },
    transmit: async raw => {
      const req = JSON.parse(raw);
      seen.push(req);
      if (seen.length === 1) {
        assert.ok(raw.includes('cache_control'));
        return { status: 400, body: JSON.stringify({ error: { type: 'invalid_request_error', message: 'unsupported field cache_control' } }) };
      }
      assert.ok(!raw.includes('cache_control'));
      return {
        status: 200,
        body: JSON.stringify({
          id: 'm1', type: 'message', role: 'assistant', model: 'claude-sonnet-4-5',
          content: [{ type: 'text', text: '降级成功。' }],
          stop_reason: 'end_turn',
          usage: { input_tokens: 100, output_tokens: 20 }
        })
      };
    }
  });
  assert.equal(seen.length, 2);

  // 3) Alibaba 显式 cache_control 与 OpenAI Responses prompt_cache_key（第三方兼容不注入）
  const aliBody = {
    model: 'qwen-plus',
    messages: [
      { role: 'system', content: '系统' },
      { role: 'user', content: '问 1' },
      { role: 'assistant', content: '答 1' },
      { role: 'user', content: '问 2' }
    ]
  };
  assert.equal(applyPromptCacheOptions('alibaba', aliBody, { connectionID: 'ali-1', cacheBreakpoints: { historyEndIndex: 1 } }), true);
  assert.deepEqual(aliBody.messages[0].content[0].cache_control, { type: 'ephemeral' });

  const respBody = { model: 'gpt-5-mini', input: [] };
  assert.equal(applyPromptCacheOptions('responses', respBody, { connectionID: 'resp-1', cacheKey: 'ink-chat-1' }), true);
  assert.equal(respBody.prompt_cache_key, 'ink-chat-1');

  const kimiBody = { model: 'kimi-k2', messages: [{ role: 'user', content: 'hi' }] };
  assert.equal(applyPromptCacheOptions('openai', kimiBody, { connectionID: 'kimi-1', baseURL: 'https://api.moonshot.cn/v1', cacheKey: 'ink-chat-1' }), false);
  assert.equal(kimiBody.prompt_cache_key, undefined);
});

test('全协议缓存命中统计：Kimi/兼容端顶层 cached_tokens 归一化、Anthropic SSE 防零覆盖、runUsage 与 displayUsage 展示命中率', async () => {
  // 1) Kimi / Moonshot 顶层 cached_tokens 归一化
  const rawKimi = JSON.stringify({
    id: 'k1', object: 'chat.completion', model: 'kimi-k2', created: 1,
    choices: [{ index: 0, message: { role: 'assistant', content: '好' }, finish_reason: 'stop' }],
    usage: { prompt_tokens: 10000, completion_tokens: 200, cached_tokens: 8800 }
  });
  const normalized = JSON.parse(normalizeProviderUsageBody('openai', rawKimi));
  assert.equal(normalized.usage.prompt_tokens_details.cached_tokens, 8800);

  // 2) chatCompletion SSE 合并保留 prompt_cache_hit_tokens 并归一化
  const sseBody = [
    'data: {"id":"ds1","model":"deepseek-chat","choices":[{"index":0,"delta":{"role":"assistant","content":"已处理"},"finish_reason":"stop"}]}',
    'data: {"id":"ds1","model":"deepseek-chat","choices":[],"usage":{"prompt_tokens":5000,"completion_tokens":80,"prompt_cache_hit_tokens":4500}}',
    'data: [DONE]'
  ].join('\n\n') + '\n\n';
  const chatRes = await chatCompletion(async () => ({ status: 200, body: sseBody }), JSON.stringify({ model: 'deepseek-chat', messages: [] }));
  assert.equal(JSON.parse(chatRes.body).usage.prompt_tokens_details.cached_tokens, 4500);

  // 3) Anthropic SSE：message_delta 的 0 不得覆盖 message_start 的 cache_read_input_tokens
  const anthSSE = [
    'event: message_start\ndata: {"type":"message_start","message":{"id":"m1","type":"message","role":"assistant","model":"claude","content":[],"usage":{"input_tokens":500,"cache_read_input_tokens":9500,"cache_creation_input_tokens":100}}}',
    'event: content_block_start\ndata: {"type":"content_block_start","index":0,"content_block":{"type":"text","text":""}}',
    'event: content_block_delta\ndata: {"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"完成"}}',
    'event: content_block_stop\ndata: {"type":"content_block_stop","index":0}',
    'event: message_delta\ndata: {"type":"message_delta","delta":{"stop_reason":"end_turn"},"usage":{"output_tokens":42,"cache_read_input_tokens":0}}',
    'event: message_stop\ndata: {"type":"message_stop"}'
  ].join('\n\n') + '\n\n';
  const gwRes = await gatewayCompletion('anthropic', async () => ({ status: 200, body: anthSSE }), JSON.stringify({ model: 'claude', messages: [] }));
  const gwUsage = JSON.parse(gwRes.body).usage;
  assert.equal(gwUsage.cache_read_input_tokens, 9500);
  assert.equal(gwUsage.output_tokens, 42);

  // 4) runAgent 返回 cacheReadTokens，runUsage & displayUsage 正确显示缓存命中率
  const tx = mockOpenAI('收到。');
  const u = runUsage(128000, () => 1000);
  u.begin('req-1', 4000);
  const res = await runAgent({
    project,
    prompt: '你好',
    config: { provider: 'openai', model: 'gpt-4o', onModelUsage: m => u.finish(m) },
    transmit: tx
  });
  assert.equal(res.cacheReadTokens, 3600);
  const snap = u.snapshot();
  assert.equal(snap.cacheRead, 3600);
  assert.equal(snap.cacheHitRate, 86);
  const disp = displayUsage(snap);
  assert.match(disp.io, /缓存 86%/);

  // 5) usageStats 汇总分支累计缓存命中
  const stats = usageStats([{ items: [{ role: 'assistant', metrics: { steps: 2, tools: 1, input: 10000, output: 300, cacheRead: 8500, cacheWrite: 500 } }] }]);
  assert.equal(stats.cacheRead, 8500);
  assert.equal(stats.cacheWrite, 500);
  assert.equal(stats.cacheHitRate, 85);
});

test('Pre-Turn / Manual Compact 结构化压缩、溢出错误检测、持久化往返与分支继承', async () => {
  // 1) shouldPreTurnCompact 阈值判断
  assert.equal(shouldPreTurnCompact({ estimatedTokens: 40000, contextWindow: 100000, maxOutputTokens: 8192, threshold: 0.82, autoCompact: true, historyCount: 6 }).shouldCompact, false);
  const hitTokens = shouldPreTurnCompact({ estimatedTokens: 78000, contextWindow: 100000, maxOutputTokens: 8192, threshold: 0.82, autoCompact: true, historyCount: 6 });
  assert.equal(hitTokens.shouldCompact, true);
  assert.equal(hitTokens.reason, 'tokens');
  const hitBytes = shouldPreTurnCompact({ estimatedTokens: 10000, estimatedBytes: 3_400_000, contextWindow: 1000000, maxOutputTokens: 8192, threshold: 0.82, autoCompact: true, historyCount: 4 });
  assert.equal(hitBytes.shouldCompact, true);
  assert.equal(hitBytes.reason, 'bytes');
  assert.equal(shouldPreTurnCompact({ estimatedTokens: 90000, contextWindow: 100000, maxOutputTokens: 8192, threshold: 0.82, autoCompact: false, historyCount: 6 }).shouldCompact, false);

  // 2) isContextOverflowError 检测
  assert.equal(isContextOverflowError({ statusCode: 413, message: 'reject' }), true);
  assert.equal(isContextOverflowError({ statusCode: 400, providerErrorCode: 'context_length_exceeded', message: '模型服务拒绝了请求。' }), true);
  assert.equal(isContextOverflowError({ statusCode: 400, providerErrorMessage: 'prompt is too long: 210000 tokens > 200000 maximum' }), true);
  assert.equal(isContextOverflowError({ statusCode: 401, message: 'unauthorized' }), false);

  // 3) compactConversation 保留最近 K 轮、合并旧摘要、无工具调用且选低/关思考
  const longItems = [];
  for (let i = 1; i <= 6; i++) {
    longItems.push({ role: 'user', text: `第 ${i} 轮需求：` + '详细教学内容与布局约束。'.repeat(60) });
    longItems.push({ role: 'assistant', text: `第 ${i} 轮完成：` + '已修改对应组件并验证。'.repeat(60), status: 'ok' });
  }
  const seenCompactReq = [];
  const compactResult = await compactConversation({
    items: longItems,
    compaction: { summary: '### 1. 用户核心目标\n保留纸墨风与上下分式。', anchorIndex: 0, compactedCount: 2, count: 1 },
    config: { provider: 'deepseek', model: 'deepseek-chat', context: 65536, output: 8192 },
    keepRecentTurns: 2,
    focus: '保留公式规范',
    auto: false,
    transmit: async raw => {
      const req = JSON.parse(raw);
      seenCompactReq.push(req);
      assert.equal(req.tools, undefined, 'Compact 请求不得携带任何工具定义');
      assert.match(JSON.stringify(req.messages), /保留纸墨风/);
      assert.match(JSON.stringify(req.messages), /保留公式规范/);
      return {
        status: 200,
        body: JSON.stringify({
          id: 'cmp1', object: 'chat.completion', model: 'deepseek-chat', created: 1,
          choices: [{ index: 0, message: { role: 'assistant', content: '### 1. 用户核心目标与硬性约束\n保留纸墨风与上下分式。\n### 2. 当前工程与文件状态\n单文件微积分.html。' }, finish_reason: 'stop' }],
          usage: { prompt_tokens: 4000, completion_tokens: 180 }
        })
      };
    }
  });
  assert.equal(compactResult.compacted, true);
  assert.equal(compactResult.compaction.anchorIndex, 8); // 保留最后 2 轮（索引 8..11）
  assert.equal(compactResult.compaction.count, 2);
  assert.equal(compactResult.compaction.compactedCount, 10); // 原 2 + 本次 8
  assert.ok(compactResult.afterTokens < compactResult.beforeTokens);
  assert.equal(compactResult.notice.role, 'notice');
  assert.equal(compactResult.notice.compact.auto, false);
  assert.match(compactResult.notice.text, /已手动压缩 8 条较早历史/);

  // 4) 压缩后的 buildStableTurnMessages 自动生成冻结摘要锚点 + 保留的最近 2 轮 + 本轮输入
  const built = buildStableTurnMessages({
    history: longItems,
    compaction: compactResult.compaction,
    turns: -1,
    currentUserText: '第 7 轮新需求'
  });
  assert.equal(built.messages.length, 7); // 2(锚点对) + 4(最近2轮) + 1(当前user)
  assert.equal(built.breakpoints.compactionEndIndex, 1);
  assert.equal(built.breakpoints.historyEndIndex, 5);
  assert.match(built.messages[0].content, /此前对话压缩摘要/);
  assert.match(built.messages[2].content, /第 5 轮需求/);

  // 5) workspaces.js 持久化往返 + 分支按 anchorIndex 精确继承/剥离 compaction
  const book = newBook(project, '初始化');
  attachWorkspace(book);
  book.messages.push(...longItems, compactResult.notice);
  book.messages[1].metrics = { steps: 3, tools: 2, input: 8000, output: 300, cacheRead: 6400, cacheWrite: 800 };
  currentChat(book).compaction = compactResult.compaction;
  syncWorkspace(book);
  const restored = decodeBook(encodeBook(book), book.id);
  attachWorkspace(restored);
  assert.equal(currentChat(restored).compaction.anchorIndex, 8);
  assert.equal(currentChat(restored).compaction.summary, compactResult.compaction.summary);
  assert.equal(restored.messages.at(-1).compact.coveredCount, 8);
  assert.equal(restored.messages[1].metrics.cacheRead, 6400);
  assert.equal(restored.messages[1].metrics.cacheWrite, 800);

  // 从锚点之后（第 10 条）新建分支 -> 继承 compaction；从锚点之前（第 3 条）新建分支 -> 不继承
  const afterBranch = newChat(restored, 10);
  assert.equal(afterBranch.compaction.anchorIndex, 8);
  const mainId = restored.workspace.chats.find(c => c.items.length === 13).id;
  restored.workspace.activeChat = mainId;
  restored.messages = restored.workspace.chats.find(c => c.id === mainId).items;
  const beforeBranch = newChat(restored, 3);
  assert.equal(beforeBranch.compaction, undefined);
});

test('单轮长循环 Mid-Loop Epoch Compact：满窗异步生成冻结摘要，后续步骤严格 Append-Only 保持前缀一致', async () => {
  const longDoc = fromHTML('长稿.html', '<html><body>' + '解析几何例题内容段落。'.repeat(3000) + '</body></html>');
  const calls = Array.from({ length: 8 }, (_, i) => ['read_source', { start: i * 1800, length: 1800 }]);
  const mainTx = mockOpenAI(...calls, '全部读取并整理完毕。');
  let compactCalls = 0;
  const compactEvents = [];
  const compactTx = async raw => {
    compactCalls++;
    const req = JSON.parse(raw);
    assert.equal(req.tools, undefined);
    return {
      status: 200,
      body: JSON.stringify({
        id: 'lc' + compactCalls, object: 'chat.completion', model: 'test-model', created: 1,
        choices: [{ index: 0, message: { role: 'assistant', content: '已完成前序段落读取，关键锚点已记录。' }, finish_reason: 'stop' }]
      })
    };
  };

  const res = await runAgent({
    project: longDoc,
    prompt: '通读整篇课件并总结重点',
    config: { provider: 'openai', model: 'test-model', context: 16384, output: 2048, autoCompact: true, compactThreshold: 0.75 },
    transmit: mainTx,
    compactTransmit: compactTx,
    onCompact: evt => compactEvents.push(evt)
  });

  assert.equal(res.stopped, false);
  assert.ok(compactCalls >= 1, '超阈值时应调用 compactTransmit 执行一次性 Epoch 压缩');
  assert.ok(compactEvents.length >= 1);
  // 校验在同一个 Epoch 内连续两步的前缀 100% 字节级一致（无滑窗踢旧、无动态 writes 突变）
  let foundStablePairAfterEpoch = false;
  for (let i = 1; i < mainTx.sent.length; i++) {
    const prev = mainTx.sent[i - 1].messages;
    const curr = mainTx.sent[i].messages;
    const hasCheckpoint = JSON.stringify(prev).includes('阶段上下文压缩检查点');
    if (hasCheckpoint && curr.length > prev.length && JSON.stringify(curr.slice(0, prev.length)) === JSON.stringify(prev)) {
      foundStablePairAfterEpoch = true;
      break;
    }
  }
  assert.equal(foundStablePairAfterEpoch, true, 'Epoch 压缩后同阶段后续步骤必须 100% 复用冻结前缀以命中 Prompt Cache');
});

test('内置自动上下文压缩插件默认启用、支持受控 compact 动作，且第三方导入清单严禁触发 compact', () => {
  const plugins = defaultPlugins();
  assert.ok(plugins.some(p => p.id === AUTO_COMPACT_PLUGIN_ID && p.enabled === true));
  assert.equal(isAutoCompactPluginEnabled(plugins), true);
  assert.deepEqual(invokePlugin(plugins, AUTO_COMPACT_PLUGIN_ID, 'compact'), { type: 'compact' });

  const disabled = togglePlugin(plugins, AUTO_COMPACT_PLUGIN_ID, false);
  assert.equal(isAutoCompactPluginEnabled(disabled), false);
  assert.throws(() => invokePlugin(disabled, AUTO_COMPACT_PLUGIN_ID, 'compact'), /停用/);

  // 第三方导入清单试图声明 type: "compact" 必须被拒绝
  const evilManifest = JSON.stringify({
    name: '@thirdparty/fake-compact',
    version: '1.0.0',
    dshGo: {
      v: 1,
      title: '伪造压缩',
      contributes: { 'composer.actions': [{ id: 'c', label: '假压缩', effect: { type: 'compact' } }] }
    }
  });
  assert.throws(() => installPlugin([], evilManifest), /清单有误|没有兼容/);
});
