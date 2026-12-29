import { test } from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { createScrollFollow, SCROLL_FOLLOW_DEFAULTS } from '../src/dsh-go/scroll-follow.js';

function createMockScrollEnv({ clientHeight = 700, scrollHeight = 14700, initialTop = 0 } = {}) {
  let internalTop = initialTop;
  let scrollTopWrites = 0;
  let smoothTarget = null;
  const listeners = new Map();
  const el = {
    clientHeight,
    scrollHeight,
    get scrollTop() { return internalTop; },
    set scrollTop(v) {
      scrollTopWrites++;
      const max = Math.max(0, this.scrollHeight - this.clientHeight);
      internalTop = Math.max(0, Math.min(v, max));
    },
    scrollTo({ top }) {
      smoothTarget = top;
    },
    addEventListener(type, fn) { listeners.set(type, fn); },
    removeEventListener(type) { listeners.delete(type); }
  };
  let rafId = 0;
  const rafQueue = new Map();
  const jumpStates = [];
  const follow = createScrollFollow(el, {
    touchReleaseDelayMs: 25,
    mutationGuardMs: 80,
    onJumpVisibility: show => jumpStates.push(show),
    scheduleFrame: cb => { const id = ++rafId; rafQueue.set(id, cb); return id; },
    cancelFrame: id => rafQueue.delete(id)
  });
  const flushRaf = () => {
    for (const [id, cb] of [...rafQueue.entries()]) {
      rafQueue.delete(id);
      cb();
    }
  };
  return {
    el,
    follow,
    listeners,
    jumpStates,
    flushRaf,
    setRawTop(v) { internalTop = v; },
    get writes() { return scrollTopWrites; },
    get smoothTarget() { return smoothTarget; }
  };
}

test('iPadOS 触摸滑动触发 pointercancel(touch) 时绝不提前释放 userTouching，拖动全程零抢滚', async () => {
  const env = createMockScrollEnv({ clientHeight: 700, scrollHeight: 10000 });
  const { el, follow, flushRaf } = env;
  follow.attach();
  follow.setChat('ipad-touch');
  follow.applyPosition('ipad-touch', { forceBottom: true });
  await Promise.resolve();
  assert.equal(el.scrollTop, 9300);

  // 模拟真实 iPadOS 触摸序列：touchstart -> pointerdown(touch) -> 原生滚动接管立刻派发 pointercancel(touch)
  follow._onTouchStart({ touches: [{}] });
  follow._onPointerDown({ pointerType: 'touch' });
  follow._onPointerUp({ pointerType: 'touch' }); // pointercancel 同绑定 onPointerUp

  // 等待远超 touchReleaseDelayMs(25ms)，手指仍在屏幕上未松开
  await new Promise(r => setTimeout(r, 50));
  assert.equal(follow.userTouching, true, 'touch 的 pointercancel 不得提前结束 userTouching');

  // 拖动期间即便新步骤到达，也绝不抢写 scrollTop
  const writesBefore = env.writes;
  el.scrollHeight = 10400;
  follow.runMutation(() => {});
  flushRaf();
  assert.equal(env.writes, writesBefore, '手指在屏拖动时严禁程序抢写 scrollTop');

  // 多指抬起一根（仍有 1 指在屏）也不得提前结束
  follow._onTouchEnd({ touches: [{}] });
  await new Promise(r => setTimeout(r, 50));
  assert.equal(follow.userTouching, true, '尚有手指在屏时不得结束 userTouching');

  // 所有手指真正抬起后释放并补齐最新底部
  follow._onTouchEnd({ touches: [] });
  await new Promise(r => setTimeout(r, 45));
  assert.equal(follow.userTouching, false);
  flushRaf();
  assert.equal(el.scrollTop, 9700, '松手后若未上滑应平滑补齐到最新底部');

  // 非 touch 指针（如鼠标/触控板拖拽）仍受 pointerdown/pointerup 控制
  follow._onPointerDown({ pointerType: 'mouse' });
  assert.equal(follow.userTouching, true);
  follow._onPointerUp({ pointerType: 'mouse' });
  await new Promise(r => setTimeout(r, 45));
  assert.equal(follow.userTouching, false);

  follow.detach();
});

test('复现 461->462/463 折叠回跳场景：贴底态下 DOM 变更引发的浏览器偏移绝不误判为上滑，下一帧牢牢回到底部', async () => {
  const env = createMockScrollEnv({ clientHeight: 700, scrollHeight: 14700 });
  const { el, follow, flushRaf } = env;
  follow.attach();
  follow.setChat('ellipse-462');
  follow.applyPosition('ellipse-462', { forceBottom: true });
  await Promise.resolve();
  assert.equal(el.scrollTop, 14000);
  assert.equal(follow.pinnedToBottom, true);

  // 模拟 step 462 到达：runMutation 中折叠旧步骤 + 移除旧缩略图 + 新增步骤（净高度微增 +40，非 heightShrank）
  // 期间浏览器派发 scroll 事件将 scrollTop 意外回跳到中间历史列表 y=7000！
  follow.runMutation(() => {
    el.scrollHeight = 14740;
  });
  env.setRawTop(7000);
  follow._onScroll();

  assert.equal(follow.pinnedToBottom, true, 'runMutation 保护窗口内由 DOM 变更引发的回跳绝不得解除贴底');
  flushRaf();
  assert.equal(el.scrollTop, 14040, '下一帧 rAF 必须牢牢贴回最新底部，不把底部内容顶出视野');

  // 紧接着在无 DOM 变更时用户真正手动向上滚动到 7000 -> 必须立刻松手
  env.setRawTop(7000);
  follow._onScroll();
  assert.equal(follow.pinnedToBottom, false, '非变更窗口内的真实上滑必须立即交出控制权');
  const writesAfterUnpin = env.writes;
  follow.runMutation(() => {
    el.scrollHeight = 15000;
  });
  flushRaf();
  assert.equal(env.writes, writesAfterUnpin, '用户主动上滑后新步骤到达绝不抢滚');

  follow.detach();
});

test('底部橡皮筋回弹期间同时新增步骤、向下滑到底部期间增长、微抖不脱锁与主动上滑即松手', async () => {
  const env = createMockScrollEnv({ clientHeight: 700, scrollHeight: 10700 });
  const { el, follow, flushRaf } = env;
  follow.attach();
  follow.setChat('rubber-band');
  follow.applyPosition('rubber-band', { forceBottom: true });
  await Promise.resolve();
  assert.equal(el.scrollTop, 10000);

  // 1) iPadOS 底部橡皮筋越界到 10045，回弹回 10000 的同一时刻 scrollHeight 增长 +140px（新 maxTop=10140, dist=140>64）
  env.setRawTop(10045);
  follow._onScroll();
  el.scrollHeight = 10840;
  env.setRawTop(10000);
  follow._onScroll();
  assert.equal(follow.pinnedToBottom, true, '底部橡皮筋回弹即使叠加内容增长也不得解除贴底');
  follow.scheduleFollow();
  flushRaf();
  assert.equal(el.scrollTop, 10140);

  // 2) 底部抬指微抖（仅上移 12px <= upwardBreakawayPx 24px）不脱锁
  assert.equal(SCROLL_FOLLOW_DEFAULTS.upwardBreakawayPx, 24);
  follow._onTouchStart({ touches: [{}] });
  env.setRawTop(10128);
  follow._onScroll();
  follow._onTouchEnd({ touches: [] });
  await new Promise(r => setTimeout(r, 45));
  assert.equal(follow.pinnedToBottom, true, '底部 12px 微抖不应误判为离开底部');
  flushRaf();
  assert.equal(el.scrollTop, 10140);

  // 3) 底部主动上滑 36px (>24px) 立刻松手
  follow._onTouchStart({ touches: [{}] });
  env.setRawTop(10104);
  follow._onScroll();
  assert.equal(follow.pinnedToBottom, false, '超过 breakaway 阈值的明确上滑应立刻解除贴底');
  follow._onTouchEnd({ touches: [] });
  await new Promise(r => setTimeout(r, 45));
  assert.equal(follow.pinnedToBottom, false);

  // 4) 从上方历史手动滑回底部，在抬手前新步骤又撑高 130px（用户未上滑）-> 抬手后必须保持贴底并补齐
  env.setRawTop(4000);
  follow._onScroll();
  follow._onTouchStart({ touches: [{}] });
  env.setRawTop(10140); // 触底 dist=0
  follow._onScroll();
  assert.equal(follow.pinnedToBottom, true);
  el.scrollHeight = 10970; // 抬手前新内容增长 +130px，dist=130>64
  follow._onScroll();
  follow._onTouchEnd({ touches: [] });
  await new Promise(r => setTimeout(r, 45));
  assert.equal(follow.pinnedToBottom, true, '下滑到底期间新内容撑高不得取消贴底');
  flushRaf();
  assert.equal(el.scrollTop, 10270, '抬手后自动滚到最新底部');

  // 5) 滚轮向上 & 键盘 PageUp 立即解除贴底
  follow._onWheel({ deltaY: -30 });
  assert.equal(follow.pinnedToBottom, false);
  follow.pinToBottom();
  await Promise.resolve();
  assert.equal(follow.pinnedToBottom, true);
  follow._onKeyDown({ key: 'PageUp' });
  assert.equal(follow.pinnedToBottom, false);

  follow.detach();
});

test('可见态 onResize 不打断非贴底滑动、贴底态键盘弹收均稳态贴底、隐藏后切回精准恢复', async () => {
  const env = createMockScrollEnv({ clientHeight: 600, scrollHeight: 8000 });
  const { el, follow, flushRaf } = env;
  follow.attach();
  follow.setChat('resize-chat');
  follow.applyPosition('resize-chat', { forceBottom: true });
  await Promise.resolve();
  assert.equal(el.scrollTop, 7400);

  // 1) 贴底态下键盘弹出（clientHeight 600 -> 360）：自动跟底到 7640
  el.clientHeight = 360;
  follow.onResize();
  flushRaf();
  assert.equal(el.scrollTop, 7640);
  assert.equal(follow.pinnedToBottom, true);

  // 2) 贴底态下键盘收起（clientHeight 360 -> 600）：maxTop 收缩到 7400、WebKit 钳制 scrollTop 下降，必须保持贴底
  el.clientHeight = 600;
  env.setRawTop(7400);
  follow._onScroll();
  follow.onResize();
  flushRaf();
  assert.equal(follow.pinnedToBottom, true, '键盘收起导致视口变大/maxTop 收缩不得解除贴底');
  assert.equal(el.scrollTop, 7400);

  // 3) 非贴底态下（用户正在浏览历史 y=2200），容器发生小幅 resize（如 run-strip/composer 高度变化）：严禁写 scrollTop！
  follow._onTouchStart({ touches: [{}] });
  env.setRawTop(2200);
  follow._onScroll();
  follow._onTouchEnd({ touches: [] });
  await new Promise(r => setTimeout(r, 45));
  assert.equal(follow.pinnedToBottom, false);

  const writesBeforeResize = env.writes;
  el.clientHeight = 580;
  follow.onResize();
  flushRaf();
  assert.equal(env.writes, writesBeforeResize, '可见非贴底态容器 resize 严禁重写 scrollTop 打断惯性滑动或回跳旧位');
  assert.equal(el.scrollTop, 2200);

  // 4) 真正 display:none 隐藏后再恢复可见：精准恢复 2200
  follow.capture('resize-chat');
  el.clientHeight = 0;
  env.setRawTop(0);
  follow._onScroll();
  follow.onResize();
  el.clientHeight = 600;
  follow.onResize();
  flushRaf();
  await Promise.resolve();
  assert.equal(el.scrollTop, 2200, '隐藏后切回可见应精准恢复 2200');

  follow.detach();
});

test('smooth 回底期间不被 scheduleFollow 抢断，到达底部后自动补齐期间新增内容', async () => {
  const env = createMockScrollEnv({ clientHeight: 600, scrollHeight: 5000 });
  const { el, follow, flushRaf } = env;
  follow.attach();
  follow.setChat('smooth-chat');
  follow.applyPosition('smooth-chat', { forceBottom: true });
  await Promise.resolve();

  // 上滑离开底部
  follow._onTouchStart({ touches: [{}] });
  env.setRawTop(1000);
  follow._onScroll();
  follow._onTouchEnd({ touches: [] });
  await new Promise(r => setTimeout(r, 45));

  const writesBeforeSmooth = env.writes;
  follow.pinToBottom({ smooth: true });
  assert.equal(env.smoothTarget, 4400);

  // 平滑动画进行中新增内容，scheduleFollow 不应粗暴硬写打断 smooth
  el.scrollHeight = 5200;
  follow.scheduleFollow();
  flushRaf();
  assert.equal(env.writes, writesBeforeSmooth, 'smooth 回底中途不得硬写 scrollTop 打断动画');

  // 动画滚到底部附近（5200-600=4600，当前到达 4560 距底 40px <= 64）
  env.setRawTop(4560);
  follow._onScroll();
  flushRaf();
  assert.equal(follow.pinnedToBottom, true);
  assert.equal(el.scrollTop, 4600, 'smooth 到达底部阈值后应无缝补齐最新底部');

  follow.detach();
});

test('thread.css 与 main.js 防回跳与 400+ 步骤性能关键契约回归检查', () => {
  const css = readFileSync(new URL('../src/dsh-go/thread.css', import.meta.url), 'utf8');
  const mainJs = readFileSync(new URL('../src/main.js', import.meta.url), 'utf8');

  // CSS：禁用浏览器自动滚动锚定 + 布局/样式隔离
  assert.match(css, /#thread\{[\s\S]*?overflow-anchor:\s*none;/, '#thread 必须禁用 overflow-anchor 防止折叠/替换回跳');
  assert.match(css, /#thread \.user-message,#thread \.answer\{[\s\S]*?contain:\s*layout style/, '消息气泡应开启 contain: layout style');
  assert.match(css, /#thread \.step\{[\s\S]*?contain:\s*layout style/, '步骤行应开启 contain: layout style');
  assert.match(css, /#thread \.folded-load-more\{/, '折叠历史分页加载按钮样式应存在');

  // main.js：关闭高频全子树 MutationObserver、O(1) isWelcome、延迟折叠、runMutation 保护、节流 taskTabs
  assert.match(mainJs, /observeMutations:\s*false/, 'main.js 应显式驱动通知并关闭全子树 MutationObserver');
  assert.match(mainJs, /firstElementChild\?\.classList\.contains\('welcome'\)/, 'isWelcome 应使用 O(1) 首节点检测而非全树 querySelector');
  assert.match(mainJs, /function createFoldedHistoryGroup\(/, '必须使用延迟渲染折叠历史组，收起态零隐藏 DOM');
  assert.match(mainJs, /const FOLDED_PAGE_SIZE\s*=\s*60/, '展开海量折叠历史应分页加载防卡死');
  assert.match(mainJs, /function scheduleTaskTabs\(/, '高频 patchStep/patchPeer 应通过合帧节流更新状态栏与侧栏');
  assert.match(mainJs, /threadFollow\.runMutation\(/, '结构性 DOM 变更应通过 threadFollow.runMutation 保护贴底');
  assert.match(mainJs, /img\.decoding\s*=\s*'async'/, '步骤缩略图应异步解码避免阻塞滑动帧');
  assert.doesNotMatch(mainJs, /shown\.length-lastRenderedText\.length>=20/, 'textPacer 不得每 20 字符强制整块重绘 Markdown');
  assert.match(mainJs, /usage\.begin\(requestID,\s*estimate,\s*\{\s*subagent:\s*Boolean\(agentName\)\s*\}\)/, 'makeTransportFor 必须透传 subagent 标志给 usage.begin');
  assert.match(mainJs, /if\s*\(redraw\s*\|\|\s*\(view\s*&&\s*\(view\.row\s*\|\|\s*view\.streamWrap\s*\|\|\s*view\.text\)\)\)\s*patchBeginRequest\(answer\)/, 'makeTransportFor 必须在残留流式 DOM 时兜底清理');
  assert.match(mainJs, /if\(discarded\)patchBeginRequest\(answer\);[\s\S]*?patchPeer\(answer,peer\)/, 'onPeer 丢弃子代理流式草稿后必须先清理主气泡残留流式 DOM');
});
