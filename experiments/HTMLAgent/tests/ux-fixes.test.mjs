import { test } from 'node:test';
import assert from 'node:assert/strict';
import { StreamPacer, STREAM_PACER_DEFAULTS } from '../src/dsh-go/stream-pacer.js';
import { createScrollFollow } from '../src/dsh-go/scroll-follow.js';
import { createFollowUpQueue } from '../src/dsh-go/follow-up-queue.js';
import { thoughtSummary, classifyAssistantMessage } from '../src/dsh-go/live-turn.js';
import { normalizedHarness } from '../src/harness.js';
import { runAgent, runTask, parseCriticVerdict, isQAVerdictRejected, suiteCheckKey, normalizeSuiteAction, viewportsForPrompt } from '../src/agent.js';
import { targets } from '../src/development.js';
import { DESIGN_CONSTITUTION, CRITIC_RUBRIC } from '../src/design-system.js';
import { allAgents } from '../src/harness.js';
import { fromHTML } from '../src/project.js';
import { newBook, encodeBook, decodeBook } from '../src/revisions.js';
import { attachWorkspace, syncWorkspace, sanitizeStepImages } from '../src/workspaces.js';

const tinyPng = 'data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/w8AAgMBgwVjHEoAAAAASUVORK5CYII=';

function mockChat(...responses) {
  const sent = [];
  return Object.assign(async (raw, signal) => {
    if (signal?.aborted) throw new DOMException('Aborted', 'AbortError');
    const req = JSON.parse(raw);
    sent.push(req);
    const next = responses.shift();
    if (typeof next === 'function') return next(req, sent.length, signal);
    if (!next) {
      return {
        status: 200,
        body: JSON.stringify({
          id: 'r' + sent.length, object: 'chat.completion', model: req.model || 'test', created: 1,
          choices: [{ index: 0, message: { role: 'assistant', content: '已完成。' }, finish_reason: 'stop' }]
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

test('StreamPacer 按帧平滑吐字、保持 UTF-16 代理对完整且受 maxLag 收敛约束', () => {
  assert.deepEqual(STREAM_PACER_DEFAULTS, { maxLag: 0.35, minRate: 24.0, rateSeconds: 0.8 });
  let clock = 1.0;
  let frameId = 0;
  const frames = new Map();
  const emitted = [];
  const pacer = new StreamPacer(text => emitted.push(text), {
    now: () => clock,
    scheduleFrame: cb => { const id = ++frameId; frames.set(id, cb); return id; },
    cancelFrame: id => frames.delete(id)
  });

  // 含代理对字符（数学花体 𝕏 = \uD835\uDD4F）的大块突发文本
  const payload = '第一段平滑输出内容，测试帧进速度与代理对 𝕏 完整度。'.repeat(4);
  pacer.update(payload);
  assert.equal(pacer.active, true);
  assert.equal(emitted.length, 0);

  let steps = 0;
  while (frames.size && steps < 120) {
    steps++;
    clock += 0.016;
    const [[id, cb]] = frames.entries();
    frames.delete(id);
    cb(clock * 1000);
    // 每一帧都不能截断代理对，且严格递增
    const latest = emitted.at(-1);
    if (latest) {
      const lastCode = latest.charCodeAt(latest.length - 1);
      assert.ok(lastCode < 0xD800 || lastCode > 0xDBFF, '不得从高代理字符中间截断');
    }
  }

  assert.ok(emitted.length >= 4, '大块文本应分多帧平滑吐出而非一帧蹦完');
  assert.equal(emitted.at(-1), payload);
  assert.equal(pacer.active, false);

  // 验证 flush 立即完结并停止 rAF
  pacer.push('尾段补齐');
  assert.equal(pacer.active, true);
  const flushed = pacer.flush();
  assert.equal(flushed, payload + '尾段补齐');
  assert.equal(pacer.active, false);
  pacer.dispose();
});

test('createScrollFollow 触摸与向上滚动时绝不抢写 scrollTop，切页隐藏回显精准恢复原位', async () => {
  let scrollTopWrites = 0;
  let internalTop = 0;
  const listeners = new Map();
  const mockEl = {
    clientHeight: 600,
    scrollHeight: 2400,
    get scrollTop() { return internalTop; },
    set scrollTop(v) { scrollTopWrites++; internalTop = Math.max(0, Math.min(v, this.scrollHeight - this.clientHeight)); },
    addEventListener(type, fn) { listeners.set(type, fn); },
    removeEventListener(type) { listeners.delete(type); }
  };
  let rafId = 0;
  const rafQueue = new Map();
  const jumpStates = [];
  const follow = createScrollFollow(mockEl, {
    touchReleaseDelayMs: 20,
    onJumpVisibility: show => jumpStates.push(show),
    scheduleFrame: cb => { const id = ++rafId; rafQueue.set(id, cb); return id; },
    cancelFrame: id => rafQueue.delete(id)
  });
  const flushRaf = () => {
    for (const [id, cb] of [...rafQueue.entries()]) { rafQueue.delete(id); cb(); }
  };

  follow.attach();
  follow.setChat('chat-a');
  follow.applyPosition('chat-a', { forceBottom: true });
  await Promise.resolve();
  assert.equal(mockEl.scrollTop, 1800);
  assert.equal(follow.pinnedToBottom, true);

  // 1) 用户手指按下并向上滚离底部 > 240px：绝不覆盖 scrollTop，并显示回底按钮
  follow._onTouchStart();
  const writesBefore = scrollTopWrites;
  mockEl.scrollHeight = 2800;
  follow.scheduleFollow();
  flushRaf();
  assert.equal(scrollTopWrites, writesBefore, '手指在屏时严禁程序写 scrollTop');

  internalTop = 900; // 模拟原生惯性向上滑动
  follow._onScroll();
  assert.equal(follow.pinnedToBottom, false);
  assert.equal(jumpStates.at(-1), true, '离底部超过 240px 应显示回到底部按钮');

  follow._onTouchEnd();
  await new Promise(r => setTimeout(r, 35));
  assert.equal(follow.userTouching, false);
  const writesUnpinned = scrollTopWrites;
  mockEl.scrollHeight = 3100;
  follow.scheduleFollow();
  flushRaf();
  assert.equal(scrollTopWrites, writesUnpinned, '未贴底时流式更新严禁抢滚回底部');

  // 2) 模拟切预览导致 #chat display:none -> WebKit 将 clientHeight 置 0、scrollTop 归零
  follow.capture('chat-a');
  mockEl.clientHeight = 0;
  internalTop = 0;
  follow._onScroll();
  follow.onResize();
  assert.equal(follow.getPosition('chat-a').scrollTop, 900, '隐藏期间的 scrollTop=0 不得覆盖已保存位置');

  // 3) 切回可见：精准恢复到 900，不弹回顶部 0！
  mockEl.clientHeight = 600;
  follow.onResize();
  flushRaf();
  await Promise.resolve();
  assert.equal(mockEl.scrollTop, 900, '切回对话后应精准停在 900 而非弹回顶部');
  assert.equal(follow.pinnedToBottom, false);

  // 4) 一键回到底部
  follow.pinToBottom();
  await Promise.resolve();
  assert.equal(mockEl.scrollTop, 2500);
  assert.equal(follow.pinnedToBottom, true);
  assert.equal(jumpStates.at(-1), false);
  follow.detach();
});

test('createScrollFollow 滑到底后持续自动跟底：抗异步 scroll、底部回弹、DOM 折叠收缩与轻点不脱锁', async () => {
  let internalTop = 0;
  let smoothTarget = null;
  const mockEl = {
    clientHeight: 600,
    scrollHeight: 2400,
    get scrollTop() { return internalTop; },
    set scrollTop(v) { internalTop = Math.max(0, Math.min(v, this.scrollHeight - this.clientHeight)); },
    scrollTo({ top }) { smoothTarget = top; },
    addEventListener() {},
    removeEventListener() {}
  };
  let rafId = 0;
  const rafQueue = new Map();
  const follow = createScrollFollow(mockEl, {
    touchReleaseDelayMs: 15,
    scheduleFrame: cb => { const id = ++rafId; rafQueue.set(id, cb); return id; },
    cancelFrame: id => rafQueue.delete(id)
  });
  const flushRaf = () => {
    for (const [id, cb] of [...rafQueue.entries()]) { rafQueue.delete(id); cb(); }
  };

  follow.attach();
  follow.setChat('chat-live');

  // 1) pinToBottom 后模拟 WebKit 异步派发 scroll 事件（scrollTop = maxTop = 1800），绝不能误判为向上滚而脱锁！
  follow.pinToBottom();
  await Promise.resolve();
  follow._onScroll();
  assert.equal(follow.pinnedToBottom, true, 'pinToBottom 后的异步 scroll 事件不得取消贴底');

  // 2) 新工具步骤追加 -> 折叠旧步骤导致 scrollHeight 从 2600 收缩到 2420、scrollTop 被浏览器钳制下降 -> 必须保持贴底！
  mockEl.scrollHeight = 2600;
  follow.scheduleFollow();
  flushRaf();
  assert.equal(mockEl.scrollTop, 2000);
  mockEl.scrollHeight = 2420;
  internalTop = 1820; // WebKit 自动钳制并触发 scroll
  follow._onScroll();
  assert.equal(follow.pinnedToBottom, true, '折叠步骤/收起思考导致高度收缩不得取消自动跟底');

  // 3) 底部橡皮筋回弹：iPadOS 超过 maxTop(1820) 到 1850 后回弹回 1820 -> 仍在底部，绝不得脱锁
  internalTop = 1850;
  follow._onScroll();
  internalTop = 1820;
  follow._onScroll();
  assert.equal(follow.pinnedToBottom, true, 'iPadOS 底部橡皮筋回弹不得取消自动跟底');

  // 4) 轻点（如点开思考或看截图）未拖动，期间新工具步骤增长 120px -> 抬手后仍保持贴底并补齐到最新底部
  follow._onTouchStart();
  mockEl.scrollHeight = 2540;
  follow._onTouchEnd();
  await new Promise(r => setTimeout(r, 30));
  flushRaf();
  assert.equal(follow.pinnedToBottom, true, '轻点未滚动不得取消贴底');
  assert.equal(mockEl.scrollTop, 1940, '轻点抬手后应补齐到最新内容底部');

  // 5) 用户手动向上滚动查看历史 -> 停止跟底；随后手动滑回底部 -> 自动重新贴底，之后新内容持续跟着往下滚！
  follow._onTouchStart();
  internalTop = 1100;
  follow._onScroll();
  follow._onTouchEnd();
  await new Promise(r => setTimeout(r, 30));
  assert.equal(follow.pinnedToBottom, false);
  mockEl.scrollHeight = 2800;
  follow.onContentChange();
  flushRaf();
  assert.equal(mockEl.scrollTop, 1100, '用户看上方历史时不得抢滚');

  // 用户手动惯性滑到底部（scrollHeight=2800, clientHeight=600 -> maxTop=2200）
  internalTop = 2160; // 距底 40px <= 64px
  follow._onScroll();
  assert.equal(follow.pinnedToBottom, true, '手动滑回底部附近应立即恢复贴底锁定');

  // 之后连续来新的思考、工具步骤、回复 -> 每一次都自动滚动显示最新部分！
  mockEl.scrollHeight = 3050;
  follow.onContentChange();
  flushRaf();
  assert.equal(mockEl.scrollTop, 2450, '恢复贴底后新思考/新工具应持续自动滚到最新底部');

  mockEl.scrollHeight = 3300;
  follow.scheduleFollow();
  flushRaf();
  assert.equal(mockEl.scrollTop, 2700, '连续新增内容应持续跟随到最底部');

  // 6) 点击浮动回底按钮（smooth: true）中途帧不得自我脱锁
  follow._onTouchStart();
  internalTop = 1200;
  follow._onScroll();
  follow._onTouchEnd();
  await new Promise(r => setTimeout(r, 30));
  follow.pinToBottom({ smooth: true });
  assert.equal(smoothTarget, 2700);
  internalTop = 1800;
  follow._onScroll();
  assert.equal(follow.pinnedToBottom, true, 'smooth 回底动画途中不得脱锁');
  internalTop = 2700;
  follow._onScroll();
  assert.equal(follow.pinnedToBottom, true);

  follow.detach();
});

test('classifyAssistantMessage 区分真正报错与正常回答，绝不把正常正文染红，并兼容已保存的旧对话', () => {
  // 1) 正常完成回答
  assert.deepEqual(classifyAssistantMessage({ status: 'ok', text: '全部修复完成。' }), {
    text: '全部修复完成。', notice: '', isFatalError: false
  });

  // 2) 新版带非致命警告的正常回答：正文正常墨色 + 独立 notice 提示条
  const warned = classifyAssistantMessage({
    status: 'warn',
    text: '已修复对比度与交互问题。',
    notice: '页面检查或视觉审计未通过，请先查看「检查」。'
  });
  assert.equal(warned.isFatalError, false);
  assert.equal(warned.text, '已修复对比度与交互问题。');
  assert.equal(warned.notice, '页面检查或视觉审计未通过，请先查看「检查」。');

  // 3) 复现用户 iPad 当前已保存的旧对话：status='error' 但正文是完整 Markdown 总结 + 末尾拼接检查提示
  const legacyIpadMsg = {
    status: 'error',
    steps: [{ id: 1, name: 'edit_file', status: 'ok' }],
    text: '已按打回清单逐项修复，并在 iPad 标准比例（1194×834）完成截图与交互复验。\n\n### 修复明细\n1. 对比度已调整\n页面检查或视觉审计未通过，请先查看「检查」。'
  };
  const classifiedLegacy = classifyAssistantMessage(legacyIpadMsg);
  assert.equal(classifiedLegacy.isFatalError, false, '旧对话中的正常答复绝不能染成红色');
  assert.ok(!classifiedLegacy.text.includes('页面检查或视觉审计未通过'));
  assert.equal(classifiedLegacy.notice, '页面检查或视觉审计未通过，请先查看「检查」。');

  // 4) 真正的模型服务/网络报错仍保持红色报错样式
  const fatal = classifyAssistantMessage({ status: 'error', failure: 'transport', text: '模型服务暂时不可用，已自动重试仍失败，请稍后再试。' });
  assert.equal(fatal.isFatalError, true);
  assert.equal(fatal.notice, '');
});

test('探索性选择器试错与 QA 子代理试错不污染最终验收：权威 suite 与最终 QA 全通过时 verdict=ok', async () => {
  const project = fromHTML('去污验证.html', '<html><body><h1>旧标题</h1><button id="ok-btn">确认</button></body></html>');
  const h = normalizedHarness({ agent: 'builder', team: true, strictReview: true });
  const parentReports = [];
  const peers = [];
  let qaRuns = 0;

  const mainTx = mockChat(
    // 主开发先改文件，再跑一次探错选择器的 run_browser（无 JS 报错、无视觉硬伤，仅选择器不存在），再跑一次有效断言
    ['replace_text', { changes: [{ before: '<h1>旧标题</h1>', after: '<h1>新标题</h1>' }] }],
    ['run_browser', { width: 1194, height: 834, actions: [{ op: 'click', selector: '#nonexistent-opt' }] }],
    ['run_browser', { width: 1194, height: 834, actions: [{ op: 'visible', selector: '#ok-btn' }] }],
    '已修复标题并完成验证。',
    // QA 子代理先探错一次选择器，随后修正选择器通过并总结“全部通过”
    ['run_browser', { width: 1194, height: 834, actions: [{ op: 'click', selector: '#qa-wrong-selector' }] }],
    ['run_browser', { width: 1194, height: 834, actions: [{ op: 'click', selector: '#ok-btn' }] }],
    '本轮核心交互验收全部通过。'
  );

  const res = await runTask({
    project,
    prompt: '更新标题',
    automatic: true,
    criticGate: true,
    harness: h,
    config: { provider: 'openai', model: 'main', vision: true },
    criticConfig: { provider: 'openai', model: 'critic', vision: true },
    criticTransmit: async () => ({
      status: 200,
      body: JSON.stringify({
        id: 'vc-ok', object: 'chat.completion', model: 'critic', created: 1,
        choices: [{ index: 0, message: { role: 'assistant', content: '## 复核结论：可交付（综合 9.3 / 10）\n阻断交付的必须修问题：0 个' }, finish_reason: 'stop' }]
      })
    }),
    transmit: mainTx,
    onPeer: p => { if (!peers.includes(p)) peers.push(p); },
    onReport: r => parentReports.push(r),
    runTests: async (html, o) => {
      const sel = o.actions?.[0]?.selector || '';
      if (sel === '#nonexistent-opt' || sel === '#qa-wrong-selector') {
        if (sel === '#qa-wrong-selector') qaRuns++;
        return {
          ok: false, visualOk: true, width: o.width, height: o.height,
          errors: [], warnings: [], checks: [{ ok: false, op: 'click', detail: `没有找到 ${sel}` }]
        };
      }
      return { ok: true, visualOk: true, width: o.width, height: o.height, errors: [], warnings: [], checks: [{ ok: true, detail: 'ok' }], screenshot: tinyPng };
    }
  });

  assert.equal(qaRuns, 1);
  assert.equal(res.criticPassed, true, 'QA 修正选择器后通过并确认通过，Critic 门控应直接放行');
  assert.equal(res.reports.every(r => r.ok && r.visualOk !== false), true, '探索性选择器试错在权威 suite 全通过后不得污染最终 reports');
  assert.equal(peers.every(p => p.status === 'ok'), true, '所有验收官均应为 ok');
  // QA 子代理的探索性失败不得通过 onReport 泄漏到父任务 checks
  assert.equal(parentReports.some(r => r.checks?.some(c => c.detail?.includes('#qa-wrong-selector'))), false);
});

test('parseCriticVerdict 与 isQAVerdictRejected 正确识别 9.3/10 可交付自然语言结论，绝不误判失败', () => {
  // 复现真实 iPad 会话中的 9.3/10 可交付自然语言评审正文
  const ipadVerdict = [
    '## 复核结论：可交付（综合 9.3 / 10）',
    '- 版面层级清晰，无横向溢出，无 Emoji 泄漏，无失败项。',
    '- 阻断交付的必须修问题：0 个',
    '- 建议改进：后续可微调次要说明文字字重。'
  ].join('\n');
  const parsed = parseCriticVerdict(ipadVerdict);
  assert.equal(parsed.passed, true);
  assert.equal(parsed.score, 9.3);
  assert.deepEqual(parsed.blockingIssues, []);

  // 低分或有阻断问题仍严格打回
  const lowScore = parseCriticVerdict('综合评分 7.6 / 10，存在卡片重叠，暂不通过。阻断问题：2 个');
  assert.equal(lowScore.passed, false);
  assert.equal(lowScore.score, 7.6);

  const hasBlockers = parseCriticVerdict('综合 9.0 / 10，阻断问题：1 个（顶部按钮被裁切）');
  assert.equal(hasBlockers.passed, false);

  const strictJsonPass = parseCriticVerdict('评审完毕\n```json\n{"score":9.1,"passed":true,"blockingIssues":[],"fixes":[]}\n```');
  assert.equal(strictJsonPass.passed, true);
  assert.equal(strictJsonPass.score, 9.1);

  // QA 否定句不误伤
  assert.equal(isQAVerdictRejected('交互检查全部通过，无失败项，无按钮失效，passed: true。'), false);
  assert.equal(isQAVerdictRejected('点击提交按钮无响应，存在未通过项，建议打回修复。'), true);
});

test('suiteCheckKey 按语义去重：折叠重复 screenshot/wait 防止 98 次复查死循环，同时完整保留全部互异功能断言', async () => {
  assert.deepEqual(normalizeSuiteAction({ op: 'screenshot', label: '复查1' }), { op: 'screenshot' });
  const baseKey = suiteCheckKey({ width: 1194, height: 834, actions: [] });
  const shot1Key = suiteCheckKey({ width: 1194, height: 834, actions: [{ op: 'wait', ms: 300 }, { op: 'screenshot', label: '复查1' }] });
  const shot2Key = suiteCheckKey({ width: 1194, height: 834, actions: [{ op: 'screenshot', label: '复查98' }] });
  assert.equal(shot1Key, baseKey);
  assert.equal(shot2Key, baseKey);

  // 4 个互不相同的交互检查必须保留 4 个互异的语义 key（不得人工截断成 3 条）
  const k1 = suiteCheckKey({ width: 1194, height: 834, actions: [{ op: 'click', selector: '#tab-1' }] });
  const k2 = suiteCheckKey({ width: 1194, height: 834, actions: [{ op: 'click', selector: '#tab-2' }] });
  const k3 = suiteCheckKey({ width: 1194, height: 834, actions: [{ op: 'click', selector: '#tab-3' }] });
  const k4 = suiteCheckKey({ width: 1194, height: 834, actions: [{ op: 'click', selector: '#tab-4' }] });
  assert.equal(new Set([baseKey, k1, k2, k3, k4]).size, 5);

  // 端到端验证：10 次重复 screenshot 不滚雪球，4 个互异交互检查全部保留并在修改后复查一次
  const project = fromHTML('去重验证.html', '<html><body><h1>旧</h1></body></html>');
  const replayed = [];
  const tx = mockChat(
    // 先跑 6 次不同 label 的纯 screenshot + 4 个不同交互检查
    [
      ['run_browser', { width: 1194, height: 834, actions: [{ op: 'screenshot', label: '复查1' }] }],
      ['run_browser', { width: 1194, height: 834, actions: [{ op: 'screenshot', label: '复查2' }] }],
      ['run_browser', { width: 1194, height: 834, actions: [{ op: 'screenshot', label: '复查3' }] }],
      ['run_browser', { width: 1194, height: 834, actions: [{ op: 'click', selector: '#a' }] }],
      ['run_browser', { width: 1194, height: 834, actions: [{ op: 'click', selector: '#b' }] }],
      ['run_browser', { width: 1194, height: 834, actions: [{ op: 'click', selector: '#c' }] }],
      ['run_browser', { width: 1194, height: 834, actions: [{ op: 'click', selector: '#d' }] }]
    ],
    // 修改 HTML 触发 validate() 复查
    ['replace_text', { changes: [{ before: '<h1>旧</h1>', after: '<h1>新</h1>' }] }],
    '全部更新完成。'
  );
  await runTask({
    project,
    prompt: '更新标题',
    automatic: true,
    config: { provider: 'openai', model: 'test-model' },
    transmit: tx,
    runTests: async (html, o) => {
      if (html.includes('<h1>新</h1>')) replayed.push(suiteCheckKey(o));
      return { ok: true, visualOk: true, width: o.width, height: o.height, errors: [], warnings: [], checks: [] };
    }
  });
  // 新版上复查次数应覆盖 4 个不同交互检查 + 其余基础视口，绝无重复 screenshot 滚雪球
  assert.ok(replayed.includes(suiteCheckKey({ width: 1194, height: 834, actions: [{ op: 'click', selector: '#a' }] })));
  assert.ok(replayed.includes(suiteCheckKey({ width: 1194, height: 834, actions: [{ op: 'click', selector: '#d' }] })));
  assert.ok(replayed.length <= 7, `预期去重后复查 ≤7 次，实测 ${replayed.length} 次`);
});

test('Harness 默认值（strictReview/team 默认开启、expandReasoning 默认收起、busySendMode 默认 steer）与 thoughtSummary', () => {
  const def = normalizedHarness({});
  assert.equal(def.strictReview, true);
  assert.equal(def.team, true);
  assert.equal(def.expandReasoning, false);
  assert.equal(def.showReasoning, true);
  assert.equal(def.busySendMode, 'steer');

  const custom = normalizedHarness({ strictReview: false, busySendMode: 'queue', expandReasoning: true });
  assert.equal(custom.strictReview, false);
  assert.equal(custom.busySendMode, 'queue');
  assert.equal(custom.expandReasoning, true);

  assert.equal(thoughtSummary('**第一步：先检查视口布局**\n第二行正文'), '第一步：先检查视口布局');
});

test('步骤缩略图限额（单步≤2、单条消息≤6、≤120KB）、子代理完整对话与 steers 持久化往返', () => {
  const oversized = 'data:image/png;base64,' + 'A'.repeat(130000);
  const rawSteps = Array.from({ length: 5 }, (_, idx) => ({
    id: idx + 1,
    name: 'run_browser',
    title: '截图 ' + (idx + 1),
    status: 'ok',
    detail: '通过',
    images: [
      { src: tinyPng, label: `图 ${idx + 1}-A` },
      { src: tinyPng, label: `图 ${idx + 1}-B` },
      { src: tinyPng, label: `图 ${idx + 1}-C(超出单步上限)` },
      { src: oversized, label: '超大图' },
      { src: 'https://evil.invalid/a.png', label: '非dataURL' }
    ]
  }));
  const cleaned = sanitizeStepImages(rawSteps);
  const totalImages = cleaned.reduce((sum, s) => sum + (s.images?.length || 0), 0);
  assert.equal(totalImages, 6, '单条消息最多保留最近 6 张缩略图');
  assert.equal(cleaned[0].images, undefined);
  assert.equal(cleaned[1].images, undefined);
  assert.equal(cleaned[2].images.length, 2);
  assert.equal(cleaned[3].images.length, 2);
  assert.equal(cleaned[4].images.length, 2);

  // 完整 peer 对话（含 task/reasoning/steps+images/text）与 steers 持久化往返
  const book = newBook(fromHTML('持久化.html', '<html><body>ok</body></html>'), '初始化');
  attachWorkspace(book);
  book.messages.push(
    { role: 'user', text: '做个物理实验课件' },
    {
      role: 'assistant',
      text: '已完成',
      status: 'ok',
      steps: rawSteps,
      steers: [{ id: 's1', text: '把字体加大一点', at: 12345 }],
      peers: [{
        id: 'visual-critic',
        name: '视觉与排版验收官',
        round: 1,
        task: '请对照截图评审排版与对比度',
        status: 'ok',
        elapsedMs: 4200,
        reasoning: [{ text: '检查标题层级与间距', kind: 'text', afterStep: 0 }],
        steps: [{ id: 'g1', name: 'run_browser', title: '审阅截图', status: 'ok', detail: '2 张', images: [{ src: tinyPng, label: '横屏' }] }],
        text: '综合评分 9.3/10，可交付，阻断问题 0 个。'
      }]
    }
  );
  syncWorkspace(book);
  const restored = decodeBook(encodeBook(book), book.id);
  attachWorkspace(restored);
  const msg = restored.messages[1];
  assert.equal(msg.steers.length, 1);
  assert.equal(msg.steers[0].text, '把字体加大一点');
  assert.equal(msg.peers.length, 1);
  assert.equal(msg.peers[0].round, 1);
  assert.equal(msg.peers[0].reasoning[0].text, '检查标题层级与间距');
  assert.equal(msg.peers[0].steps[0].images[0].src, tinyPng);
  assert.match(msg.peers[0].text, /9\.3\/10/);
});

test('运行中实时 steer 纠偏：注入 prepareStep 零连续 user 消息并持久保留，且可立即打断 Critic 验收回归开发', async () => {
  // 场景 1：runAgent 多步中注入 steer，后续步骤持续可见且无连续 role:'user'
  const project = fromHTML('纠偏.html', '<html><body><h1>初始</h1></body></html>');
  const steerQueue = [];
  const tx = mockChat(
    ['inspect_project', {}],
    () => {
      // 在第 1 步工具执行后模拟用户实时发送纠偏消息
      return {
        status: 200,
        body: JSON.stringify({
          id: 'step2', object: 'chat.completion', model: 'test', created: 1,
          choices: [{
            index: 0,
            message: {
              role: 'assistant', content: null,
              tool_calls: [{ id: 'c2', type: 'function', function: { name: 'replace_text', arguments: JSON.stringify({ changes: [{ before: '初始', after: '按纠偏修改' }] }) } }]
            },
            finish_reason: 'tool_calls'
          }]
        })
      };
    },
    '已按实时纠偏完成修改。'
  );
  let toolCount = 0;
  const res = await runAgent({
    project,
    prompt: '优化页面',
    config: { provider: 'openai', model: 'test' },
    transmit: tx,
    consumeSteer: () => steerQueue.splice(0, steerQueue.length),
    onStep: e => {
      if (e.name === 'inspect_project' && e.status === 'ok' && toolCount++ === 0) {
        steerQueue.push('改为深蓝配色并放大主标题');
      }
    },
    runTests: async (html, o) => ({ ok: true, visualOk: true, width: o.width, height: o.height, errors: [], warnings: [], checks: [] })
  });
  assert.ok(res.project.source.includes('按纠偏修改'));
  // 第 2、3 次模型请求均保留了该 steer 指令，且绝无连续两条 user 消息
  assert.match(JSON.stringify(tx.sent[1].messages), /用户实时纠偏指令.*改为深蓝配色/);
  assert.match(JSON.stringify(tx.sent[2].messages), /用户实时纠偏指令.*改为深蓝配色/);
  for (const req of tx.sent) {
    for (let i = 1; i < req.messages.length; i++) {
      assert.notEqual(req.messages[i - 1].role === 'user' && req.messages[i].role === 'user', true, 'steer 注入不得产生连续两条 user 消息');
    }
  }

  // 场景 2：Critic 验收期间用户发送实时 steer -> 立即中止 Critic 并跳回 runAgent 执行纠偏
  const h = normalizedHarness({ agent: 'builder', team: true, strictReview: true });
  const steer2 = [];
  const interrupts = new Set();
  let criticStarted = 0, criticAborted = 0;
  const mainTx2 = mockChat(
    ['replace_text', { changes: [{ before: '初始', after: '一版' }] }],
    '初稿完成。',
    // 第 1 轮 QA Verifier 被 steer 中断后不会继续；以下是纠偏回归 runAgent：
    ['replace_text', { changes: [{ before: '一版', after: '纠偏终版' }] }],
    '已按纠偏更新终版。',
    // 终版再次进入 Critic 的 QA Verifier
    ['run_browser', { actions: [{ op: 'visible', selector: 'h1' }] }],
    '交互检查通过，passed: true。'
  );
  let criticCalls = 0;
  const slowCriticTx = async (raw, signal) => {
    criticCalls++;
    if (criticCalls === 1) {
      criticStarted++;
      // 模拟用户正好在 Critic 评审期间发来实时纠偏！
      queueMicrotask(() => {
        steer2.push('标题改成「纠偏终版」');
        for (const fn of [...interrupts]) fn();
      });
      await new Promise((_, reject) => {
        if (signal?.aborted) { criticAborted++; reject(new DOMException('Aborted', 'AbortError')); return; }
        signal?.addEventListener('abort', () => {
          criticAborted++;
          reject(new DOMException('Aborted', 'AbortError'));
        }, { once: true });
      });
    }
    return {
      status: 200,
      body: JSON.stringify({
        id: 'c2', object: 'chat.completion', model: 'critic', created: 1,
        choices: [{ index: 0, message: { role: 'assistant', content: '## 复核结论：可交付（综合 9.4 / 10）\n阻断交付的必须修问题：0 个' }, finish_reason: 'stop' }]
      })
    };
  };
  const res2 = await runTask({
    project,
    prompt: '改标题',
    automatic: true,
    criticGate: true,
    harness: h,
    config: { provider: 'openai', model: 'main', vision: true },
    criticConfig: { provider: 'openai', model: 'critic', vision: true },
    criticTransmit: slowCriticTx,
    transmit: (raw, signal) => {
      // 第 1 轮 QA 也在等待 abort，确保 steer 能干净打断整个并行 Critic Gate
      const req = JSON.parse(raw);
      if (criticCalls === 1 && JSON.stringify(req.messages).includes('独立交互验收')) {
        return new Promise((_, reject) => {
          if (signal?.aborted) { reject(new DOMException('Aborted', 'AbortError')); return; }
          signal?.addEventListener('abort', () => reject(new DOMException('Aborted', 'AbortError')), { once: true });
        });
      }
      return mainTx2(raw, signal);
    },
    peekSteer: () => steer2.length > 0,
    consumeSteer: () => steer2.splice(0, steer2.length),
    registerSteerInterrupt: fn => { interrupts.add(fn); return () => interrupts.delete(fn); },
    runTests: async (html, o) => ({ ok: true, visualOk: true, width: o.width, height: o.height, errors: [], warnings: [], checks: [], screenshot: tinyPng })
  });
  assert.equal(criticStarted, 1);
  assert.equal(criticAborted, 1, '实时纠偏必须立即中止在途的 Critic 验收');
  assert.ok(res2.project.source.includes('纠偏终版'));
  assert.equal(res2.criticPassed, true);
});

test('默认验收视口严格收敛为单一 iPad 比例（1194×834），仅在用户显式点名时才追加其他尺寸', async () => {
  assert.deepEqual(targets, [[1194, 834]]);
  assert.deepEqual(viewportsForPrompt('做一个三角函数交互课件'), [[1194, 834, 'iPad 横屏']]);
  assert.deepEqual(viewportsForPrompt('请适配手机端和竖屏').map(([w, h]) => `${w}x${h}`), ['1194x834', '768x1024', '390x844']);
  assert.deepEqual(viewportsForPrompt('适配投影大屏演示').map(([w, h]) => `${w}x${h}`), ['1194x834', '1920x1080']);

  // 确认宪法、验收细则与 4 个内置角色提示词全部明确收敛为 iPad 1194×834
  assert.match(DESIGN_CONSTITUTION, /1194×834/);
  assert.match(CRITIC_RUBRIC, /1194×834/);
  for (const agent of allAgents(normalizedHarness({}))) {
    assert.match(agent.prompt, /1194×834/, `内置角色 ${agent.id} 应明确对齐 iPad 1194×834`);
  }

  // 端到端验证：完整 runTask + Critic Gate 默认全程只测 1194×834，绝不测 768×1024 / 390×844 / 1920×1080
  const project = fromHTML('iPad专属.html', '<html><body><h1>旧</h1></body></html>');
  const testedSizes = [];
  const h = normalizedHarness({ agent: 'builder', team: true, strictReview: true });
  const tx = mockChat(
    ['replace_text', { changes: [{ before: '<h1>旧</h1>', after: '<h1>新</h1>' }] }],
    '开发完成。',
    ['run_browser', { actions: [{ op: 'visible', selector: 'h1' }] }],
    '交互检查全部通过，passed: true。'
  );
  const res = await runTask({
    project,
    prompt: '优化一下页面标题',
    automatic: true,
    criticGate: true,
    harness: h,
    config: { provider: 'openai', model: 'main', vision: true },
    criticConfig: { provider: 'openai', model: 'critic', vision: true },
    criticTransmit: async () => ({
      status: 200,
      body: JSON.stringify({
        id: 'vc-ipad', object: 'chat.completion', model: 'critic', created: 1,
        choices: [{ index: 0, message: { role: 'assistant', content: '## 复核结论：可交付（综合 9.2 / 10）\n阻断交付的必须修问题：0 个' }, finish_reason: 'stop' }]
      })
    }),
    transmit: tx,
    runTests: async (html, o) => {
      testedSizes.push(`${o.width}x${o.height}`);
      return { ok: true, visualOk: true, width: o.width, height: o.height, errors: [], warnings: [], checks: [], screenshot: tinyPng };
    }
  });
  assert.equal(res.criticPassed, true);
  assert.ok(testedSizes.length > 0);
  assert.ok(testedSizes.every(s => s === '1194x834'), `默认测试应仅包含 1194x834，实测: ${testedSizes.join(', ')}`);
});

test('queue 模式运行中排队、手动停止不误发、正常结束后按 FIFO 自动接力下一轮 submit', async () => {
  let seq = 0;
  const q = createFollowUpQueue(() => `q-${++seq}`);
  const chatA = 'chat-a';

  // 运行期间连续排队两条消息 + 取消一条 + 再追加一条
  const first = q.enqueue(chatA, '第一条排队续发');
  const second = q.enqueue(chatA, '将被取消的排队消息');
  const third = q.enqueue(chatA, '第二条排队续发');
  assert.equal(first.length, 1);
  assert.equal(third.length, 3);
  assert.equal(q.cancel(chatA, second.item.id), true);
  assert.deepEqual(q.list(chatA).map(x => x.text), ['第一条排队续发', '第二条排队续发']);

  // 若用户点停止（aborted: true），绝不自动弹出续发，队列保留待用户决定
  assert.equal(q.shiftNext(chatA, { aborted: true }), null);
  assert.equal(q.list(chatA).length, 2);

  // 模拟当前 run 正常结束后在 finally 中自动取出队首并发起下一轮 runAgent，连续跑完整个队列
  const project = fromHTML('排队接力.html', '<html><body><h1>初始</h1></body></html>');
  const executedPrompts = [];
  const runSequential = async initialPrompt => {
    let prompt = initialPrompt;
    while (prompt) {
      executedPrompts.push(prompt);
      await runAgent({
        project,
        prompt,
        config: { provider: 'openai', model: 'test' },
        transmit: mockChat(`已完成：${prompt}`),
        runTests: async (html, o) => ({ ok: true, visualOk: true, width: o.width, height: o.height, errors: [], warnings: [], checks: [] })
      });
      const next = q.shiftNext(chatA, { aborted: false, leaving: false, canSubmit: true });
      prompt = next?.text || null;
    }
  };
  await runSequential('首轮运行任务');
  assert.deepEqual(executedPrompts, ['首轮运行任务', '第一条排队续发', '第二条排队续发']);
  assert.equal(q.list(chatA).length, 0);

  // 支持将排队消息提升为立即插入（take）
  const extra = q.enqueue(chatA, '提升为立即纠偏');
  const taken = q.take(chatA, extra.item.id);
  assert.equal(taken?.text, '提升为立即纠偏');
  assert.equal(q.list(chatA).length, 0);
});


