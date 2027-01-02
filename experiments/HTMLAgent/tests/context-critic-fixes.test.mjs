import { test } from 'node:test';
import assert from 'node:assert/strict';
import {
  runAgent,
  runTask,
  parseCriticVerdict,
  isQAVerdictRejected,
  MAX_CRITIC_ATTEMPTS_PER_VERSION,
  CRITIC_STEP_BUDGET,
  CRITIC_BROWSER_BUDGET
} from '../src/agent.js';
import { estimateContextUsage, shouldPreTurnCompact } from '../src/compact.js';
import { runUsage, displayUsage } from '../src/dsh-go/run-info.js';
import { chatCompletion } from '../src/dsh-go/chat-stream.js';
import { normalizedHarness } from '../src/harness.js';
import { fromHTML, fromFiles } from '../src/project.js';
import { blankHTML, exampleHTML } from '../src/example.js';

const tinyPng = 'data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/w8AAgMBgwVjHEoAAAAASUVORK5CYII=';

function makeChatResponse(req, next, index, usage = null) {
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
        model: req.model || 'test',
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
      model: req.model || 'test',
      created: 1,
      choices: [{ index: 0, message: { role: 'assistant', content: String(next ?? '完成。') }, finish_reason: 'stop' }],
      ...(usage ? { usage } : {})
    })
  };
}

test('验收打回返工完整承接 sessionState：上下文不从 35% 骤降到 5%、tools/system/prefix 字节级一致、revision 连续可用', async () => {
  const h = normalizedHarness({ agent: 'builder', team: true, strictReview: true });
  const project = fromHTML('椭圆.html', blankHTML);
  const builderRequests = [];
  const qaRequests = [];
  const criticRequests = [];
  const onUsageSizes = [];
  const committedOutputs = [];
  let estimate = 0;
  let reqCounter = 0;
  const usage = runUsage(1048576, () => 1000);

  // 模拟 main.js 的单 runUsage + makeTransportFor 接线（不改 main.js）
  const wrapTransport = inner => (payload, signal, agentName = '') => {
    const id = 'req-' + (++reqCounter);
    usage.begin(id, estimate);
    return inner(payload, signal, agentName);
  };

  let builderTurn = 0;
  let qaTurn = 0;
  const mainInner = async (raw, signal, agentName) => {
    const req = JSON.parse(raw);
    if (agentName === '交互验收官') {
      qaRequests.push(req);
      qaTurn++;
      // Round 1 QA 跑浏览器后通过；Round 2 QA 跑浏览器后通过
      if (qaTurn === 1 || qaTurn === 3) {
        return makeChatResponse(req, ['run_browser', { actions: [{ op: 'visible', selector: 'h1' }] }], qaTurn, {
          prompt_tokens: 18000, completion_tokens: 120, prompt_tokens_details: { cached_tokens: 12000 }
        });
      }
      return makeChatResponse(req, '交互检查全部通过，passed: true。', qaTurn, {
        prompt_tokens: 22000, completion_tokens: 100, prompt_tokens_details: { cached_tokens: 18000 }
      });
    }

    builderRequests.push(req);
    builderTurn++;
    if (builderTurn === 1) {
      // 首次开发（空白稿）：写整页 HTML（writes -> 1）
      return makeChatResponse(req, ['write_document', { html: exampleHTML }], builderTurn, {
        prompt_tokens: 120000, completion_tokens: 800, prompt_tokens_details: { cached_tokens: 100000 }
      });
    }
    if (builderTurn === 2) {
      // 首次开发第 2 步：编辑文件（writes -> 2）
      return makeChatResponse(req, ['replace_text', { changes: [{ before: '寻找相等的角', after: '椭圆一版标题' }] }], builderTurn, {
        prompt_tokens: 350000, completion_tokens: 600, prompt_tokens_details: { cached_tokens: 320000 }
      });
    }
    if (builderTurn === 3) {
      return makeChatResponse(req, '初版椭圆课件已完成。', builderTurn, {
        prompt_tokens: 360000, completion_tokens: 400, prompt_tokens_details: { cached_tokens: 350000 }
      });
    }
    if (builderTurn === 4) {
      // 验收打回后返工第 1 步：直接使用首轮结束时的 revision=2 编辑文件，绝不因重置为 0 报错！
      return makeChatResponse(req, ['edit_file', {
        path: 'index.html',
        revision: 2,
        changes: [{ before: '椭圆一版标题', after: '椭圆精修标题' }]
      }], builderTurn, {
        prompt_tokens: 365000, completion_tokens: 500, prompt_tokens_details: { cached_tokens: 360000 }
      });
    }
    return makeChatResponse(req, '已按视觉验收意见完成精修。', builderTurn, {
      prompt_tokens: 368000, completion_tokens: 300, prompt_tokens_details: { cached_tokens: 365000 }
    });
  };

  let criticRound = 0;
  const criticInner = async raw => {
    const req = JSON.parse(raw);
    criticRequests.push(req);
    criticRound++;
    const content = criticRound === 1
      ? '排版需优化\n```json\n{"score":7.5,"passed":false,"blockingIssues":["标题文案需优化"],"fixes":[{"selector":"h1","issue":"文案粗糙","suggestion":"改为精修标题"}]}\n```'
      : '视觉精致\n```json\n{"score":9.4,"passed":true,"blockingIssues":[],"fixes":[]}\n```';
    return makeChatResponse(req, content, criticRound, {
      prompt_tokens: 15000, completion_tokens: 150, prompt_tokens_details: { cached_tokens: 10000 }
    });
  };

  const contextSnapshotsDuringRun = [];
  const res = await runTask({
    project,
    canWrite: true,
    automatic: true,
    criticGate: true,
    harness: h,
    prompt: '制作高中椭圆教学课件',
    config: {
      provider: 'openai',
      model: 'k3.2-flash',
      context: 1048576,
      vision: true,
      onUsage: n => { estimate = n; onUsageSizes.push(n); },
      onModelUsage: m => {
        usage.finish(m);
        contextSnapshotsDuringRun.push({ subagent: !!m?.subagent, context: usage.snapshot().context });
      },
      onModelOutput: o => committedOutputs.push(o.text)
    },
    criticConfig: { provider: 'openai', model: 'k3.2-flash-critic', context: 1048576, vision: true },
    transmit: wrapTransport(mainInner),
    criticTransmit: wrapTransport(criticInner),
    runTests: async (html, o) => ({
      ok: true, visualOk: true, width: o.width, height: o.height,
      errors: [], warnings: [], checks: [], screenshot: tinyPng
    })
  });

  assert.equal(res.criticPassed, true);
  assert.equal(res.criticRounds, 2);
  assert.ok(res.project.source.includes('椭圆精修标题'));

  // 1) Rework 首步（builderRequests[3]）与 Initial 尾步（builderRequests[2]）：tools、system、前置 messages 100% 字节级一致！
  const initLast = builderRequests[2];
  const reworkFirst = builderRequests[3];
  assert.equal(JSON.stringify(reworkFirst.tools), JSON.stringify(initLast.tools), '返工不得删去 write_document 摧毁 KV 缓存');
  assert.equal(reworkFirst.messages[0].content, initLast.messages[0].content, '返工 System Prompt 必须与首轮字节级一致');
  assert.deepEqual(
    reworkFirst.messages.slice(0, initLast.messages.length),
    initLast.messages,
    '返工必须完整承接首轮全部工具调用与文件读写消息，绝不清空上下文！'
  );
  // 首轮最后一条 assistant 回复也在 reworkFirst 前缀里，后面紧跟打回 user 提示
  assert.equal(reworkFirst.messages[initLast.messages.length].role, 'assistant');
  assert.equal(reworkFirst.messages.at(-1).role, 'user');
  assert.match(String(reworkFirst.messages.at(-1).content), /标题文案需优化/);

  // 2) 并行验收子代理期间，主上下文进度条从未被 15K/18K 子调用覆盖（全程维持在 360K+，绝不从 35% 掉到 5%）
  const subSnapshots = contextSnapshotsDuringRun.filter(s => s.subagent);
  assert.ok(subSnapshots.length >= 2, '子代理用量应携带 subagent: true 标记上报');
  for (const s of subSnapshots) {
    assert.ok(s.context >= 350000, `并行验收子调用不得把主上下文压回小值，实测 ${s.context}`);
  }
  // 3) 子代理既未触发主 onUsage（不覆写 estimate），也未污染主 onModelOutput
  assert.equal(onUsageSizes.length, builderRequests.length, 'onUsage 仅应由主代理请求触发');
  assert.ok(committedOutputs.every(t => !t.includes('交互检查全部通过') && !t.includes('排版需优化')));
  // 4) 主用量累计包含子代理消耗的 token（无丢账）
  assert.ok(usage.snapshot().input >= 360000 + 365000 + 18000 + 15000);
});

test('runUsage 隔离并行子代理小上下文并防并发行丢账、防 stale estimate 回跳', () => {
  let t = 0;
  const u = runUsage(1048576, () => t);
  // 主代理跑到 35%（估算 350K，服务端回报 360K + 2K = 362K）
  u.begin('main-1', 350000);
  t = 1000;
  u.finish({ inputTokens: { total: 360000, cacheRead: 340000 }, outputTokens: { total: 2000 } });
  assert.equal(u.snapshot().context, 362000);
  assert.equal(displayUsage(u.snapshot()).pct, 35);

  // 两个并行验收子代理复用同一主 transmit（estimate 仍为 350000）
  u.begin('vc-1', 350000);
  assert.equal(u.snapshot().context, 362000, '沿用相同 estimate 时应保持已校准的 362K 不回跳');
  u.begin('qa-1', 350000);
  t = 2000;
  u.finish({ inputTokens: { total: 55000, cacheRead: 40000 }, outputTokens: { total: 600 }, subagent: true });
  assert.equal(u.snapshot().context, 362000, '子代理 A 完成（55K）绝不覆盖主上下文 362K');
  assert.equal(u.snapshot().waiting, true, '另一个并行子代理仍在运行');
  t = 2500;
  u.finish({ inputTokens: { total: 62000, cacheRead: 50000 }, outputTokens: { total: 900 }, subagent: true });
  assert.equal(u.snapshot().context, 362000, '子代理 B 完成（62K）绝不覆盖主上下文 362K');
  assert.equal(u.snapshot().waiting, false);
  // 两个并行子代理的输入/输出/缓存命中均完整累计，不丢失第二路统计
  assert.equal(u.snapshot().input, 360000 + 55000 + 62000);
  assert.equal(u.snapshot().output, 2000 + 600 + 900);
  assert.equal(u.snapshot().cacheRead, 340000 + 40000 + 50000);

  // 主代理真实触发 Compact 后发出更小的新 estimate（220000 !== 350000），context 正常更新
  u.begin('main-after-compact', 220000);
  assert.equal(u.snapshot().context, 220000);
});

test('QA 验收官存在早期探索性脚本报错时，绝不吞掉完整 QA 缺陷清单，且不再以 1200 字腰斩第 3–5 项真 Bug', async () => {
  const h = normalizedHarness({ agent: 'builder', team: true, strictReview: true });
  const project = fromHTML('椭圆.html', '<html><body><h1 id="t">旧</h1></body></html>');
  const fullQAReport = [
    '`passed: false`',
    '### 1. 二级结论 01/09 拖拽热区错位',
    '详述：' + '热区偏移复现步骤与坐标记录详情。'.repeat(70),
    '### 2. 练习第 12 题蓝点 P 拖动失效',
    '详述：' + '视图设置顺序颠倒细节与复现步骤。'.repeat(70),
    '### 3. §1.2 恢复默认后滑块未回写 value（TAG_BUG_3）',
    '涉及 scripts/knowledge-props.js',
    '### 4. 二级结论 05 左侧让 r=4 实得 r=6（TAG_BUG_4）',
    '涉及 scripts/conc-c4c5.js',
    '### 5. Q6/Q7/Q9/Q10/Q11 快捷按钮未同步滑块位置（TAG_BUG_5）',
    '涉及 scripts/pq-5-6.js 等'
  ].join('\n\n');
  assert.ok(fullQAReport.length > 2000, '测试报告需显著超过旧 1200 字上限');

  const reworkPrompts = [];
  const buggyRuns = [];
  let builderStep = 0;
  let qaStep = 0;
  const tx = async (raw, _signal, agentName) => {
    const req = JSON.parse(raw);
    if (agentName === '交互验收官') {
      qaStep++;
      if (qaStep === 1) {
        // QA 第 1 步触发非 script 报错（模拟 failedReport 为真！）
        return makeChatResponse(req, ['run_browser', { actions: [{ op: 'click', selector: '#buggy' }] }], qaStep);
      }
      if (qaStep === 2) {
        // QA 返回完整 5 条缺陷报告
        return makeChatResponse(req, fullQAReport, qaStep);
      }
      if (qaStep === 3) {
        // Round 2 QA 复验通过
        return makeChatResponse(req, ['run_browser', { actions: [{ op: 'visible', selector: '#t' }] }], qaStep);
      }
      return makeChatResponse(req, '第 2 轮交互复验全部通过，passed: true。', qaStep);
    }

    builderStep++;
    if (builderStep === 1) {
      return makeChatResponse(req, ['replace_text', { changes: [{ before: '旧', after: '初版' }] }], builderStep);
    }
    if (builderStep === 2) {
      return makeChatResponse(req, '初版完成。', builderStep);
    }
    if (builderStep === 3) {
      reworkPrompts.push(String(req.messages.at(-1).content));
      return makeChatResponse(req, ['replace_text', { changes: [{ before: '初版', after: '全修版' }] }], builderStep);
    }
    return makeChatResponse(req, '5 项问题已一次性修复。', builderStep);
  };

  const res = await runTask({
    project,
    prompt: '制作椭圆课件',
    automatic: true,
    criticGate: true,
    harness: h,
    config: { provider: 'openai', model: 'main', vision: true },
    criticConfig: { provider: 'openai', model: 'critic', vision: true },
    criticTransmit: async raw => makeChatResponse(JSON.parse(raw), '```json\n{"score":9.2,"passed":true,"blockingIssues":[],"fixes":[]}\n```', 1),
    transmit: tx,
    runTests: async (html, o) => {
      if (o.actions?.some(a => a.selector === '#buggy')) {
        const fixed=html.includes('全修版');
        buggyRuns.push(fixed);
        return {
          ok: fixed, visualOk: true, width: o.width, height: o.height,
          errors: fixed ? [] : ['NotFoundError: The object can not be found here.'], warnings: [],
          checks: [{ op: 'click', ok: fixed, detail: fixed ? 'ok' : 'NotFoundError' }]
        };
      }
      return { ok: true, visualOk: true, width: o.width, height: o.height, errors: [], warnings: [], checks: [], screenshot: tinyPng };
    }
  });

  assert.equal(res.criticPassed, true);
  assert.equal(res.criticRounds, 2);
  assert.equal(reworkPrompts.length, 1);
  assert.deepEqual(buggyRuns,[false,true],'QA 触发页面报错的动作必须在修复后实际复测通过');
  // 完整 5 项缺陷（含超过 1200 字之后的第 3、4、5 项）以及失败记录全部传达给了开发！
  assert.match(reworkPrompts[0], /TAG_BUG_3/);
  assert.match(reworkPrompts[0], /TAG_BUG_4/);
  assert.match(reworkPrompts[0], /TAG_BUG_5/);
  assert.match(reworkPrompts[0], /NotFoundError/);
});

test('QA 自身探索性 script 报错后在干净检查中通过不误打回；真实非 script 页面报错仍严格拦截；否定句不误判', async () => {
  // 1) 否定句结论不误判
  assert.equal(isQAVerdictRejected('验收结论：0 项失败，全部通过，passed: true。'), false);
  assert.equal(isQAVerdictRejected('结论：无需打回，无不通过项，可交付。'), false);
  assert.equal(isQAVerdictRejected('检查结果：无失败项，所有断言未返回 true 的历史问题均已修复，passed: true。'), false);
  assert.equal(isQAVerdictRejected('验收结论：存在 2 项失败，必须打回返工。'), true);
  assert.equal(parseCriticVerdict('评分规则说明：低于 8.5 分必须打回。\n复核结论：无需打回，可交付（综合评分 9.2 / 10），阻断问题：0 个。').passed, true);
  assert.equal(parseCriticVerdict('示例样式 `.box { padding: 8px; }`\n最终结果：{"score": 9.1, "passed": true, "blockingIssues": [], "fixes": []}').passed, true);

  // 2) QA 自身 script 探索报 Script error.，随后干净检查通过并判定 passed: true -> 不误打回
  const h = normalizedHarness({ agent: 'builder', team: true, strictReview: true });
  const project = fromHTML('测试.html', '<html><body><h1 id="t">旧</h1></body></html>');
  let qaCall = 0;
  const txPass = async (raw, _s, agentName) => {
    const req = JSON.parse(raw);
    if (agentName === '交互验收官') {
      qaCall++;
      if (qaCall === 1) return makeChatResponse(req, ['run_browser', { actions: [{ op: 'script', code: 'throw new Error("qa typo")' }] }], qaCall);
      if (qaCall === 2) return makeChatResponse(req, ['run_browser', { actions: [{ op: 'visible', selector: '#t' }] }], qaCall);
      return makeChatResponse(req, '验收结论：0 项失败，全部通过，passed: true。', qaCall);
    }
    return makeChatResponse(req, req.messages.some(m => m.role === 'tool') ? '完成。' : ['replace_text', { changes: [{ before: '旧', after: '新' }] }], 1);
  };
  const resPass = await runTask({
    project,
    prompt: '改标题',
    automatic: true,
    criticGate: true,
    harness: h,
    config: { provider: 'openai', model: 'main', vision: true },
    criticConfig: { provider: 'openai', model: 'critic', vision: true },
    criticTransmit: async raw => makeChatResponse(JSON.parse(raw), '```json\n{"score":9.3,"passed":true,"blockingIssues":[],"fixes":[]}\n```', 1),
    transmit: txPass,
    runTests: async (html, o) => {
      if (o.actions?.some(a => a.op === 'script')) {
        // 对齐 Preview.runScript 的协议。errors 只记录独立观察到的页面异常。
        return { ok: false, visualOk: true, width: o.width, height: o.height, errors: [], warnings: [], checks: [{ op: 'script', ok: false, detail: '脚本执行失败', output: 'qa typo' }] };
      }
      return { ok: true, visualOk: true, width: o.width, height: o.height, errors: [], warnings: [], checks: [{ op: 'visible', ok: true, detail: 'ok' }], screenshot: tinyPng };
    }
  });
  assert.equal(resPass.criticPassed, true);
  assert.equal(resPass.criticRounds, 1);

  // 3) 真实非 script 点击触发页面报错 -> 即使后续有干净检查且 QA 口头通过，仍必须打回！
  let qaCall2 = 0, builderDone = false;
  const txRealErr = async (raw, _s, agentName) => {
    const req = JSON.parse(raw);
    if (agentName === '交互验收官') {
      qaCall2++;
      if (qaCall2 === 1) return makeChatResponse(req, ['run_browser', { actions: [{ op: 'click', selector: '#crash-btn' }] }], qaCall2);
      if (qaCall2 === 2) return makeChatResponse(req, ['run_browser', { actions: [{ op: 'visible', selector: '#t' }] }], qaCall2);
      return makeChatResponse(req, '口头通过，passed: true。', qaCall2);
    }
    if (!builderDone && !req.messages.some(m => m.role === 'tool')) {
      return makeChatResponse(req, ['replace_text', { changes: [{ before: '旧', after: '新2' }] }], 1);
    }
    builderDone = true;
    return makeChatResponse(req, '暂不修改。', 2);
  };
  const resRealErr = await runTask({
    project,
    prompt: '改标题',
    automatic: true,
    criticGate: true,
    harness: h,
    config: { provider: 'openai', model: 'main', vision: true },
    criticConfig: { provider: 'openai', model: 'critic', vision: true },
    criticTransmit: async raw => makeChatResponse(JSON.parse(raw), '```json\n{"score":9.3,"passed":true,"blockingIssues":[],"fixes":[]}\n```', 1),
    transmit: txRealErr,
    runTests: async (html, o) => {
      if (o.actions?.some(a => a.selector === '#crash-btn')) {
        return { ok: false, visualOk: true, width: o.width, height: o.height, errors: ['TypeError: real page bug'], warnings: [], checks: [{ op: 'click', ok: true, detail: 'ok' }] };
      }
      return { ok: true, visualOk: true, width: o.width, height: o.height, errors: [], warnings: [], checks: [], screenshot: tinyPng };
    }
  });
  assert.equal(resRealErr.criticPassed, false);
});

test('验收子代理受步数预算收敛、并行 step ID 零碰撞、只读探针不滚雪球进入 validate()、重复打回语义收敛', async () => {
  const h = normalizedHarness({ agent: 'builder', team: true, strictReview: true });
  const project = fromHTML('去膨.html', '<html><body><h1>旧</h1></body></html>');
  const emittedStepIds = [];
  const validateRunsOnFinal = [];
  let visualCalls = 0;
  let qaCalls = 0;
  let builderPhase = 0;
  let steerStolen = false;
  const steerQueue = [];

  const tx = async (raw, _s, agentName) => {
    const req = JSON.parse(raw);
    if (agentName === '交互验收官') {
      qaCalls++;
      // 模拟第 1 次跑浏览器，后续立刻返回通过
      if (qaCalls === 1) return makeChatResponse(req, ['run_browser', { actions: [{ op: 'visible', selector: 'h1' }] }], qaCalls);
      return makeChatResponse(req, 'passed: true，全部通过。', qaCalls);
    }
    builderPhase++;
    if (builderPhase === 1) {
      // 开发阶段执行 12 次不同的只读 evaluate 探针 + 10 次不同的 click 交互，再修改标题
      const probes = [
        ...Array.from({ length: 12 }, (_, i) => ['run_browser', { actions: [{ op: 'evaluate', code: `document.title + ${i}` }] }]),
        ...Array.from({ length: 10 }, (_, i) => ['run_browser', { actions: [{ op: 'click', selector: `#btn-${i}` }] }])
      ];
      return makeChatResponse(req, probes, builderPhase);
    }
    if (builderPhase === 2) {
      return makeChatResponse(req, ['replace_text', { changes: [{ before: '旧', after: '终稿' }] }], builderPhase);
    }
    return makeChatResponse(req, '开发完成。', builderPhase);
  };

  // 视觉验收官不停调用 inspect_project，验证在步数上限（12 步）前强制 toolChoice:'none' 收敛输出结论！
  const runawayCriticTx = async raw => {
    const req = JSON.parse(raw);
    visualCalls++;
    if (req.tool_choice === 'none') {
      return makeChatResponse(req, '已达步数上限，综合评分 9.0 / 10，可交付。\n```json\n{"score":9.0,"passed":true,"blockingIssues":[],"fixes":[]}\n```', visualCalls);
    }
    return makeChatResponse(req, ['inspect_project', {}], visualCalls);
  };

  const res = await runTask({
    project,
    prompt: '优化标题',
    automatic: true,
    criticGate: true,
    harness: h,
    config: { provider: 'openai', model: 'main', vision: true },
    criticConfig: { provider: 'openai', model: 'critic', vision: true },
    criticTransmit: runawayCriticTx,
    transmit: tx,
    consumeSteer: () => {
      if (steerQueue.length) steerStolen = true;
      return steerQueue.splice(0, steerQueue.length);
    },
    onStep: e => {
      if (e.status === 'busy') emittedStepIds.push(e.id);
    },
    runTests: async (html, o) => {
      if (html.includes('终稿')) validateRunsOnFinal.push(o.actions || []);
      return { ok: true, visualOk: true, width: o.width, height: o.height, errors: [], warnings: [], checks: [], screenshot: tinyPng };
    }
  });

  assert.equal(res.criticPassed, true);
  assert.equal(steerStolen, false);
  // 视觉验收官受 5 步硬预算约束强制收敛（绝不会失控跑 32–61 步）
  assert.equal(visualCalls, CRITIC_STEP_BUDGET['visual-critic']);
  assert.equal(CRITIC_STEP_BUDGET['visual-critic'], 5);
  // 并行验收官的所有 step ID 严格唯一、无碰撞覆盖
  assert.equal(new Set(emittedStepIds).size, emittedStepIds.length, '所有工具步骤 ID 必须严格唯一');
  // 12 次只读 evaluate 探针全部归一回基础检查不复查，10 次交互检查 LRU 上限保留 8 条，再加上自动检查/门控截图
  const evaluateReplays = validateRunsOnFinal.filter(acts => acts.some(a => a.op === 'evaluate'));
  const clickReplays = validateRunsOnFinal.filter(acts => acts.some(a => a.op === 'click'));
  assert.equal(evaluateReplays.length, 0, '只读 evaluate 探针不得在 validate() 中滚雪球复查');
  assert.equal(clickReplays.length, 8, '交互回归套件应保留最近 8 条互异交互检查');
});

test('estimateContextUsage 防御多步累计 input（如 32M）误触发 Pre-Turn Compact，chatCompletion 防尾包 0 覆盖缓存命中', async () => {
  // 1) 多步累计 32,161,918 tokens 绝不能让 2K 历史误触发 Pre-Turn Compact
  const est = estimateContextUsage({
    systemText: '系统提示',
    messages: [
      { role: 'user', content: '制作椭圆课件' },
      { role: 'assistant', content: '已完成椭圆课件制作。' },
      { role: 'user', content: '再加一道例题' }
    ],
    lastReportedInputTokens: 32_161_918,
    extraDeltaTokens: 50
  });
  assert.ok(est.estimatedTokens < 5000, `32M 累计多步输入不得冒充单次上下文，实测 ${est.estimatedTokens}`);
  const dec = shouldPreTurnCompact({
    estimatedTokens: est.estimatedTokens,
    contextWindow: 1048576,
    maxOutputTokens: 32768,
    threshold: 0.82,
    autoCompact: true,
    historyCount: 2
  });
  assert.equal(dec.shouldCompact, false);

  // 合理的单步校准值（例如系统+工具+历史实际 18K vs 本地估算 2K）仍正常采纳
  const saneEst = estimateContextUsage({
    systemText: '系统提示',
    messages: [{ role: 'user', content: '题目'.repeat(1000) }],
    lastReportedInputTokens: 18000,
    extraDeltaTokens: 200
  });
  assert.equal(saneEst.estimatedTokens, 18200);

  // 2) SSE 尾包发送 0 不覆盖前包已回报的正数 prompt_tokens / cached_tokens
  const sseBody = [
    'data: {"id":"k1","model":"k3.2-flash","choices":[{"index":0,"delta":{"role":"assistant","content":"完成"},"finish_reason":"stop"}],"usage":{"prompt_tokens":350000,"completion_tokens":120,"cached_tokens":340000}}',
    'data: {"id":"k1","model":"k3.2-flash","choices":[],"usage":{"prompt_tokens":0,"completion_tokens":0,"cached_tokens":0}}',
    'data: [DONE]'
  ].join('\n\n') + '\n\n';
  const reply = await chatCompletion(async () => ({ status: 200, body: sseBody }), JSON.stringify({ model: 'k3.2-flash', messages: [] }));
  const parsed = JSON.parse(reply.body);
  assert.equal(parsed.usage.prompt_tokens, 350000);
  assert.equal(parsed.usage.completion_tokens, 120);
  assert.equal(parsed.usage.prompt_tokens_details.cached_tokens, 340000);
});

test('跨返工 sessionState 满窗时可正常折叠前序 priorSteps 执行 Epoch Compact，且重复打回语义收敛提前终止', async () => {
  const h = normalizedHarness({ agent: 'builder', team: true, strictReview: true });
  const longDoc = fromHTML('长稿.html', '<html><body><h1>旧标题</h1>' + '椭圆性质推导与例题。'.repeat(2400) + '</body></html>');
  const compactEvents = [];
  let builderStep = 0;
  let qaCalls = 0;
  let criticCalls = 0;

  const tx = async (raw, _s, agentName) => {
    const req = JSON.parse(raw);
    if (agentName === '交互验收官') {
      qaCalls++;
      if (qaCalls % 2 === 1) return makeChatResponse(req, ['run_browser', { actions: [{ op: 'visible', selector: 'h1' }] }], qaCalls);
      return makeChatResponse(req, '交互通过，passed: true。', qaCalls);
    }
    // 校验每次主请求绝无连续两条 role === 'user'
    for (let i = 1; i < req.messages.length; i++) {
      assert.notEqual(req.messages[i - 1].role === 'user' && req.messages[i].role === 'user', true, '续接与 Epoch 折叠不得产生连续 user 消息');
    }
    builderStep++;
    if (builderStep <= 4) {
      return makeChatResponse(req, ['read_source', { start: (builderStep - 1) * 1800, length: 1800 }], builderStep);
    }
    if (builderStep === 5) {
      return makeChatResponse(req, ['replace_text', { changes: [{ before: '旧标题', after: '初版标题' }] }], builderStep);
    }
    if (builderStep === 6) {
      return makeChatResponse(req, '初版完成。', builderStep);
    }
    if (builderStep === 7) {
      return makeChatResponse(req, ['read_source', { start: 7200, length: 1800 }], builderStep);
    }
    if (builderStep === 8) {
      return makeChatResponse(req, ['replace_text', { changes: [{ before: '初版标题', after: '返工标题' }] }], builderStep);
    }
    return makeChatResponse(req, '返工完成。', builderStep);
  };

  // 第 1 轮与第 2 轮视觉验收返回实质相同的阻塞项（仅评分 7.1 vs 7.2、第 1 轮 vs 第 2 轮文字微差），验证第 2 轮语义去重立即收敛，不跑第 3 轮！
  const sameIssueCriticTx = async raw => {
    const req = JSON.parse(raw);
    criticCalls++;
    const score = criticCalls === 1 ? 7.1 : 7.2;
    const body = `第 ${criticCalls} 轮评审不通过\n\`\`\`json\n{"score":${score},"passed":false,"blockingIssues":["标题间距偏紧"],"fixes":[{"selector":"h1","issue":"偏紧","suggestion":"margin:16px"}]}\n\`\`\``;
    return makeChatResponse(req, body, criticCalls);
  };

  const res = await runTask({
    project: longDoc,
    prompt: '优化长椭圆课件',
    automatic: true,
    criticGate: true,
    harness: h,
    config: { provider: 'openai', model: 'main', context: 16384, output: 2048, vision: true, autoCompact: true, compactThreshold: 0.72 },
    criticConfig: { provider: 'openai', model: 'critic', context: 65536, vision: true },
    criticTransmit: sameIssueCriticTx,
    transmit: tx,
    onCompact: evt => compactEvents.push(evt),
    runTests: async (html, o) => ({ ok: true, visualOk: true, width: o.width, height: o.height, errors: [], warnings: [], checks: [], screenshot: tinyPng })
  });

  assert.equal(res.criticPassed, false);
  assert.equal(res.criticRounds, 2, '实质相同打回（仅轮次号与小数分差异）应在第 2 轮语义去重收敛，不再无效进入第 3 轮');
  assert.equal(criticCalls, 2);
  assert.ok(compactEvents.length >= 1, '跨返工 sessionState 满窗时应正常触发 Epoch Compact');
});

test('防验收官失控硬上限：视觉(≤2次浏览器/≤5步)与交互(≤3次浏览器/≤6步)遇到连续刷屏 run_browser 时立刻截停收敛', async () => {
  assert.equal(MAX_CRITIC_ATTEMPTS_PER_VERSION, 2);
  assert.equal(CRITIC_BROWSER_BUDGET['visual-critic'], 2);
  assert.equal(CRITIC_BROWSER_BUDGET['qa-verifier'], 3);

  const h = normalizedHarness({ agent: 'builder', team: true, strictReview: true });
  const project = fromHTML('鹈鹕.html', '<html><body><h1>鹈鹕</h1><button id="go">出发</button></body></html>');
  let visualLLMCalls = 0;
  let qaLLMCalls = 0;
  let visualBrowserExecs = 0;
  let qaBrowserExecs = 0;
  let sawReviewHint = false;

  const tx = async (raw, _s, agentName) => {
    const req = JSON.parse(raw);
    if (agentName === '交互验收官') {
      qaLLMCalls++;
      if (JSON.stringify(req.messages).includes('已通过')) sawReviewHint = true;
      if (req.tool_choice === 'none') {
        return makeChatResponse(req, '交互验收已达检查上限，全部核心交互正常，passed: true。', qaLLMCalls);
      }
      // 模拟失控 QA 在单步里狂发 4 个 run_browser 调用
      return makeChatResponse(req, [
        ['run_browser', { actions: [{ op: 'click', selector: '#go' }, { op: 'screenshot', label: 'qa-1' }] }],
        ['run_browser', { actions: [{ op: 'visible', selector: 'h1' }, { op: 'screenshot', label: 'qa-2' }] }],
        ['run_browser', { actions: [{ op: 'visible', selector: '#go' }, { op: 'screenshot', label: 'qa-3' }] }],
        ['run_browser', { actions: [{ op: 'screenshot', label: 'qa-4-should-block' }] }]
      ], qaLLMCalls);
    }
    if (!req.messages.some(m => m.role === 'tool')) {
      return makeChatResponse(req, ['replace_text', { changes: [{ before: '<h1>鹈鹕</h1>', after: '<h1>鹈鹕骑行</h1>' }] }], 1);
    }
    return makeChatResponse(req, '鹈鹕骑自行车页面已制作完成。', 2);
  };

  const runawayVisualTx = async raw => {
    const req = JSON.parse(raw);
    visualLLMCalls++;
    if (req.tool_choice === 'none') {
      return makeChatResponse(req, '视觉精美\n```json\n{"score":9.4,"passed":true,"blockingIssues":[],"fixes":[]}\n```', visualLLMCalls);
    }
    // 模拟失控视觉验收官每步反复调用 3 次 run_browser 截屏
    return makeChatResponse(req, [
      ['run_browser', { actions: [{ op: 'screenshot', label: 'vc-1' }] }],
      ['run_browser', { actions: [{ op: 'screenshot', label: 'vc-2' }] }],
      ['run_browser', { actions: [{ op: 'screenshot', label: 'vc-3-should-block' }] }]
    ], visualLLMCalls);
  };

  const res = await runTask({
    project,
    prompt: '制作一个鹈鹕骑自行车的 HTML 页面',
    automatic: true,
    criticGate: true,
    harness: h,
    config: { provider: 'openai', model: 'k3.2-flash', vision: true },
    criticConfig: { provider: 'openai', model: 'k3.2-flash', vision: true },
    criticTransmit: runawayVisualTx,
    transmit: tx,
    runTests: async (html, o) => {
      const label = o.actions?.find(a => a.label)?.label || '';
      if (label.startsWith('vc-')) visualBrowserExecs++;
      if (label.startsWith('qa-')) qaBrowserExecs++;
      return { ok: true, visualOk: true, width: o.width, height: o.height, errors: [], warnings: [], checks: [{ op: 'screenshot', ok: true, detail: 'ok' }], screenshot: tinyPng };
    }
  });

  assert.equal(res.criticPassed, true);
  assert.equal(res.criticRounds, 1, '第 1 轮验收无问题必须直接结束，绝不触发第 2 轮');
  assert.equal(visualBrowserExecs, 2, '视觉验收官真实 run_browser 严格封顶 2 次，第 3 次起直接拦截');
  assert.equal(qaBrowserExecs, 3, '交互验收官真实 run_browser 严格封顶 3 次，第 4 次起直接拦截');
  assert.ok(visualLLMCalls <= 2, `视觉验收官触达浏览器上限后须立刻 toolChoice:none 收敛，实测 ${visualLLMCalls} 步`);
  assert.ok(qaLLMCalls <= 2, `交互验收官触达浏览器上限后须立刻 toolChoice:none 收敛，实测 ${qaLLMCalls} 步`);
  assert.equal(sawReviewHint, true, '首轮浏览器通过后应提示验收官尽快收尾');
});

test('三重铁护栏：同源码哈希去重（send/send_parallel 与自动门控互通）、未改代码不重验、硬上限 2 轮与截断/格式异常安全降级收敛', async () => {
  const h = normalizedHarness({ agent: 'builder', team: true, strictReview: true });
  const project = fromHTML('去重护栏.html', '<html><body><h1>初始</h1></body></html>');

  // 1) 主代理手动 send_parallel 验收通过后，再试图重复 send 同一版本 -> 立即哈希短路；结束后自动门控也直接复用零重跑！
  {
    let visualCalls = 0;
    let qaCalls = 0;
    let builderStep = 0;
    let secondManualSendReply = '';
    const tx = async (raw, _s, agentName) => {
      const req = JSON.parse(raw);
      if (agentName === '交互验收官') {
        qaCalls++;
        if (qaCalls === 1) return makeChatResponse(req, ['run_browser', { actions: [{ op: 'visible', selector: 'h1' }] }], qaCalls);
        return makeChatResponse(req, 'passed: true，全部通过。', qaCalls);
      }
      builderStep++;
      if (builderStep === 1) {
        return makeChatResponse(req, ['replace_text', { changes: [{ before: '初始', after: '完成稿' }] }], builderStep);
      }
      if (builderStep === 2) {
        return makeChatResponse(req, ['send_parallel', {
          tasks: [
            { to: 'visual-critic', message: '验收视觉' },
            { to: 'qa-verifier', message: '验收交互' }
          ]
        }], builderStep);
      }
      if (builderStep === 3) {
        // 源码未改动，主代理再次错误地调用 send(visual-critic) -> 必须被哈希短路拦截！
        return makeChatResponse(req, ['send', { to: 'visual-critic', message: '再验一次' }], builderStep);
      }
      const toolMsg = req.messages.findLast(m => m.role === 'tool');
      secondManualSendReply = String(toolMsg?.content || '');
      return makeChatResponse(req, '已验收完成，直接交付。', builderStep);
    };

    const res = await runTask({
      project,
      prompt: '优化标题',
      automatic: true,
      criticGate: true,
      harness: h,
      config: { provider: 'openai', model: 'main', vision: true },
      criticConfig: { provider: 'openai', model: 'critic', vision: true },
      criticTransmit: async raw => {
        visualCalls++;
        return makeChatResponse(JSON.parse(raw), '```json\n{"score":9.3,"passed":true,"blockingIssues":[],"fixes":[]}\n```', visualCalls);
      },
      transmit: tx,
      runTests: async (html, o) => ({ ok: true, visualOk: true, width: o.width, height: o.height, errors: [], warnings: [], checks: [], screenshot: tinyPng })
    });

    assert.equal(res.criticPassed, true);
    assert.equal(visualCalls, 1, '同一源码哈希全程仅允许触发 1 次视觉验收（重复 send 与自动门控全部短路复用）');
    assert.equal(qaCalls, 2, '同一源码哈希全程仅允许触发 1 轮交互验收（2 步：run_browser + passed:true）');
    const secondParsed = JSON.parse(JSON.parse(secondManualSendReply).text);
    assert.equal(secondParsed.reused, true);
    assert.equal(secondParsed.alreadyReviewed, true);
    assert.match(secondParsed.summary, /未发生任何实质改动/);
  }

  // 2) 视觉验收官因 length 截断或返回无结构乱码 -> 绝不作为打回驱动返工重试，安全降级收敛在 1 轮内
  {
    let visualCalls = 0;
    let qaCalls = 0;
    let builderStep = 0;
    const tx = async (raw, _s, agentName) => {
      const req = JSON.parse(raw);
      if (agentName === '交互验收官') {
        qaCalls++;
        if (qaCalls === 1) return makeChatResponse(req, ['run_browser', { actions: [{ op: 'visible', selector: 'h1' }] }], qaCalls);
        return makeChatResponse(req, 'passed: true。', qaCalls);
      }
      builderStep++;
      if (builderStep === 1) return makeChatResponse(req, ['replace_text', { changes: [{ before: '初始', after: '新稿' }] }], builderStep);
      return makeChatResponse(req, '开发完成。', builderStep);
    };

    const truncatedCriticTx = async raw => {
      const req = JSON.parse(raw);
      visualCalls++;
      return {
        status: 200,
        body: JSON.stringify({
          id: 'vc-trunc', object: 'chat.completion', model: req.model || 'critic', created: 1,
          choices: [{ index: 0, message: { role: 'assistant', content: '正在逐项分析顶部导航与整体配色层次……' }, finish_reason: 'length' }]
        })
      };
    };

    const res = await runTask({
      project,
      prompt: '优化标题',
      automatic: true,
      criticGate: true,
      harness: h,
      config: { provider: 'openai', model: 'main', vision: true },
      criticConfig: { provider: 'openai', model: 'critic', vision: true },
      criticTransmit: truncatedCriticTx,
      transmit: tx,
      runTests: async (html, o) => ({ ok: true, visualOk: true, width: o.width, height: o.height, errors: [], warnings: [], checks: [], screenshot: tinyPng })
    });

    assert.equal(visualCalls, 1, '验收官输出截断后不得触发第 2 轮重复验收');
    assert.equal(builderStep, 2, '验收官输出截断不得驱使 Builder 盲目返工');
    assert.equal(res.criticRounds, 1);
    assert.equal(res.criticPassed, false);
    assert.equal(res.criticDegraded, true);
    assert.match((res.criticNotes || []).join('\n'), /截断/);
  }

  // 3) 返工只到第二版，之后没有产生新源码，不重复验收未改动版本。
  {
    let visualCalls = 0;
    let qaCalls = 0;
    let builderStep = 0;
    const tx = async (raw, _s, agentName) => {
      const req = JSON.parse(raw);
      if (agentName === '交互验收官') {
        qaCalls++;
        if (qaCalls % 2 === 1) return makeChatResponse(req, ['run_browser', { actions: [{ op: 'visible', selector: 'h1' }] }], qaCalls);
        return makeChatResponse(req, 'passed: true。', qaCalls);
      }
      builderStep++;
      if (builderStep === 1) return makeChatResponse(req, ['replace_text', { changes: [{ before: '初始', after: '改版1' }] }], builderStep);
      if (builderStep === 2) return makeChatResponse(req, '第 1 版完成。', builderStep);
      if (builderStep === 3) return makeChatResponse(req, ['replace_text', { changes: [{ before: '改版1', after: '改版2' }] }], builderStep);
      return makeChatResponse(req, '第 2 版完成。', builderStep);
    };

    const res = await runTask({
      project,
      prompt: '优化标题',
      automatic: true,
      criticGate: true,
      harness: h,
      config: { provider: 'openai', model: 'main', vision: true },
      criticConfig: { provider: 'openai', model: 'critic', vision: true },
      criticTransmit: async raw => {
        visualCalls++;
        const issue = visualCalls === 1 ? '缺陷A：字号偏小' : '缺陷B：边距偏窄';
        return makeChatResponse(JSON.parse(raw), `不通过\n\`\`\`json\n{"score":7.2,"passed":false,"blockingIssues":["${issue}"],"fixes":[]}\n\`\`\``, visualCalls);
      },
      transmit: tx,
      runTests: async (html, o) => ({ ok: true, visualOk: true, width: o.width, height: o.height, errors: [], warnings: [], checks: [], screenshot: tinyPng })
    });

    assert.equal(res.criticRounds, 2);
    assert.equal(visualCalls, 2, '不得反复验收未改动的第二版');
    assert.equal(res.incomplete, true);
    assert.equal(res.criticPassed, false);
  }
});

