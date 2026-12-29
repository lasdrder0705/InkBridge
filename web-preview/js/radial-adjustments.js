// 环形工具盘的笔宽与撤销手势。笔宽仅在抬笔时写入，历史操作按跨过的刻度生效。
export const MIN_INK_WIDTH = 0.3;
export const MAX_INK_WIDTH = 36;
const WIDTH_MAX = Math.sqrt(MAX_INK_WIDTH - MIN_INK_WIDTH);
const WIDTH_SCALE = WIDTH_MAX / 132;
const widthPosition = width => Math.sqrt(Math.max(0, width - MIN_INK_WIDTH));
const HISTORY_STEP = Math.PI / 12;

export function bindRadialAdjustments(root, { style, commitWidth, layerKey, moveHistory }) {
  const center = root.querySelector('.ib-radial__center');
  const undo = root.querySelector('[data-rad="undo"]');
  const meta = center.querySelector('.ib-radial__meta');
  const meter = root.querySelector('.studio-width-meter');
  const value = meter.querySelector('.studio-width-meter__value');
  const dial = root.querySelector('.studio-history-dial');
  const status = dial.querySelector('strong');
  meter.style.setProperty('--ink', style.color);
  let gesture = null;

  function preview(width) {
    meta.textContent = value.textContent = width.toFixed(1) + ' pt';
    center.style.setProperty('--size', Math.max(4, Math.min(36, width * 2.5)) + 'px');
    meter.style.setProperty('--sample', Math.max(1, width) + 'px');
    meter.style.setProperty('--level', widthPosition(width) / WIDTH_MAX * 100 + '%');
  }
  preview(style.width);

  function adjustWidth(g, y) {
    // 保留未量化的平方根，逐帧截断增量，抵达上下限后反向即生效。
    g.size = Math.max(0, Math.min(WIDTH_MAX, g.size + (g.lastY - y) * WIDTH_SCALE));
    g.lastY = y;
    const width = Math.round((MIN_INK_WIDTH + g.size * g.size) * 10) / 10;
    if (width === g.width) return;
    g.width = width;
    preview(width);
  }

  function turn(g, x, y) {
    const dx = x - g.cx;
    const dy = y - g.cy;
    if (Math.hypot(dx, dy) < 30) {
      g.angle = null;
      g.remainder = 0;
      dial.classList.add('is-centered');
      return;
    }
    dial.classList.remove('is-centered');
    const angle = Math.atan2(dy, dx);
    dial.style.setProperty('--angle', (angle + Math.PI / 2) + 'rad');
    const last = g.angle;
    g.angle = angle;
    if (last == null) return;
    // 屏幕纵轴向下，正角为顺时针。差值归一后可连续跨过 ±π。
    const delta = Math.atan2(Math.sin(angle - last), Math.cos(angle - last));
    if (Math.abs(delta) > Math.PI * 0.75) {
      // 快速穿过圆心，浏览器可能没有发出中间采样。
      g.remainder = 0;
      return;
    }
    g.remainder += delta;
    const steps = Math.trunc(g.remainder / HISTORY_STEP + Math.sign(g.remainder) * 1e-7);
    if (!steps) return;
    g.remainder -= steps * HISTORY_STEP;
    const count = moveHistory(steps);
    if (Math.sign(steps) !== g.direction) g.count = 0;
    g.direction = Math.sign(steps);
    g.count += count;
    if (count < Math.abs(steps)) {
      g.remainder = 0;
      status.textContent = steps < 0 ? '已到最早' : '已到最新';
    } else {
      status.textContent = (steps < 0 ? '撤销 ' : '重做 ') + g.count + ' 步';
    }
  }

  function activate(g) {
    if (g !== gesture || g.engaged) return;
    if (g.key !== layerKey()) return cancel();
    g.engaged = true;
    const rect = root.getBoundingClientRect();
    if (g.history) {
      g.cx = rect.left + rect.width / 2;
      g.cy = rect.top + rect.height / 2;
      root.classList.add('is-adjusting-history');
      status.textContent = '0 步';
      turn(g, g.x, g.y);
    } else {
      const stage = root.closest('.studio-stage-wrap').getBoundingClientRect();
      const left = stage.right - rect.right >= 78 ? rect.right + 8 : Math.max(stage.left + 6, rect.left - 72);
      meter.style.left = (left - rect.left) + 'px';
      root.classList.add('is-adjusting-width');
      adjustWidth(g, g.y);
    }
  }

  function finish(commit) {
    const g = gesture;
    if (!g) return;
    gesture = null;
    clearTimeout(g.timer);
    g.events.abort();
    if (root.hasPointerCapture(g.id)) root.releasePointerCapture(g.id);
    root.classList.remove('is-adjusting-history', 'is-adjusting-width');
    if (g.history) {
      // 捕获在稳定的外圈，轻点只经原有 click 路径执行一次。
      if (commit && !g.engaged && !g.moved) undo.click();
    } else if (commit && g.engaged && g.width !== style.width) {
      commitWidth(g.width);
    } else {
      preview(style.width);
    }
  }
  const cancel = () => finish(false);

  function move(e) {
    const g = gesture;
    if (!g || e.pointerId !== g.id) return;
    if (g.key !== layerKey()) return cancel();
    const x = e.clientX;
    const y = e.clientY;
    if (Math.hypot(x - g.startX, y - g.startY) > 10) g.moved = true;
    if (!g.engaged && performance.now() - g.startTime >= g.delay) activate(g);
    g.x = x;
    g.y = y;
    if (!g.engaged && !g.history && Math.abs(y - g.startY) >= 4) return activate(g);
    if (!g.engaged) return;
    if (g.history) turn(g, x, y);
    else adjustWidth(g, y);
  }

  function shield(e) {
    e.preventDefault();
    e.stopPropagation();
  }

  root.addEventListener('contextmenu', shield);
  root.addEventListener('click', (e) => {
    if (gesture || (undo.contains(e.target) && (e.detail || e.pointerType))) shield(e);
  }, true);
  root.addEventListener('pointerdown', (e) => {
    if (gesture || e.button !== 0 || e.isPrimary === false) return;
    const history = undo.contains(e.target);
    if (!history && !center.contains(e.target)) return;
    e.preventDefault();
    root.setPointerCapture(e.pointerId);
    const g = gesture = {
      id: e.pointerId, history, key: layerKey(),
      startX: e.clientX, x: e.clientX, startY: e.clientY, y: e.clientY, lastY: e.clientY,
      startTime: performance.now(), delay: history ? 350 : 180,
      size: widthPosition(style.width), width: style.width, remainder: 0, count: 0,
      events: new AbortController(),
    };
    g.timer = setTimeout(() => activate(g), g.delay);
    const options = { signal: g.events.signal };
    // 第二支笔或手指不能同时触发下层画布或外部工具，监听仅存在于按压期间。
    window.addEventListener('pointerdown', shield, { ...options, capture: true });
    window.addEventListener('blur', cancel, options);
    window.addEventListener('pagehide', cancel, options);
    document.addEventListener('visibilitychange', cancel, options);
    root.addEventListener('pointermove', move, options);
    root.addEventListener('pointerup', (up) => {
      if (up.pointerId !== g.id) return;
      move(up);
      finish(true);
    }, options);
    root.addEventListener('pointercancel', (ev) => {
      if (ev.pointerId === g.id) cancel();
    }, options);
    root.addEventListener('lostpointercapture', (ev) => {
      if (ev.target === root && ev.pointerId === g.id) cancel();
    }, options);
  });
  return { cancel, get active() { return !!gesture; } };
}
