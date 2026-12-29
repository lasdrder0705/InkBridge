// =====================================================================
// 墨页 InkBridge · 外接投屏比例对齐数学 & BroadcastChannel 实时同步管理
// 对齐 Packages/InkBridgeKit/Presentation/AspectAlignedProjectionMath.swift
// =====================================================================

import { PROJECTION_RATIOS } from './constants.js';

export const PROJECTION_CHANNEL_NAME = 'inkbridge-projection-v1';

export function getProjectionChannelName(sessionId) {
  return sessionId ? `${PROJECTION_CHANNEL_NAME}:${sessionId}` : PROJECTION_CHANNEL_NAME;
}

export function resolveProjectionRatio(projectionSettings) {
  const ratioId = projectionSettings?.ratioId || '16:9';
  if (ratioId === 'custom') {
    const w = Math.max(1, Number(projectionSettings.customW || 16));
    const h = Math.max(1, Number(projectionSettings.customH || 9));
    return {
      id: 'custom',
      label: `${w}:${h}`,
      res: `${Math.round(w * 120)} × ${Math.round(h * 120)}`,
      aspect: w / h,
    };
  }
  const preset = PROJECTION_RATIOS.find((r) => r.id === ratioId) || PROJECTION_RATIOS[0];
  return {
    id: preset.id,
    label: preset.id,
    res: preset.res,
    aspect: preset.w / preset.h,
  };
}

/**
 * 计算主编辑器画布上应绘制的投屏对齐视口框（居中最大拟合）。
 */
export function computeProjectionFrameRect(stageWidth, stageHeight, projectionSettings) {
  const sw = Math.max(100, stageWidth);
  const sh = Math.max(100, stageHeight);
  const info = resolveProjectionRatio(projectionSettings);
  const mode = projectionSettings?.alignMode || 'fitToProjectorAspect';

  if (mode === 'fullPage') {
    const padX = Math.min(28, sw * 0.03);
    const padY = Math.min(24, sh * 0.03);
    return {
      x: Math.round(padX),
      y: Math.round(padY),
      width: Math.round(sw - padX * 2),
      height: Math.round(sh - padY * 2),
      aspect: (sw - padX * 2) / Math.max(1, sh - padY * 2),
      label: `全页模式 · ${info.label}`,
      ratioText: `${info.label} · ${info.res}`,
    };
  }

  // 贴合投影比例（Fit to Projector Aspect）：在安全边距内取最大严格比例矩形
  const safeW = sw - 72;
  const safeH = sh - 56;
  let w = safeW;
  let h = w / info.aspect;
  if (h > safeH) {
    h = safeH;
    w = h * info.aspect;
  }
  const x = (sw - w) * 0.5;
  const y = (sh - h) * 0.5;
  return {
    x: Math.round(x),
    y: Math.round(y),
    width: Math.round(w),
    height: Math.round(h),
    aspect: info.aspect,
    label: `${info.label} · ${info.res}`,
    ratioText: `${info.label} · ${info.res}`,
  };
}

// ---------- 同源 DOM 内滚容器解析与 SPA 章节导航同步辅助 ----------

function isElementVisibleInDoc(el) {
  if (!el || el.nodeType !== 1) return false;
  if (el.hidden || el.getAttribute?.('aria-hidden') === 'true') return false;
  const view = el.ownerDocument?.defaultView;
  if (!view) return false;
  const st = view.getComputedStyle(el);
  if (!st || st.display === 'none' || st.visibility === 'hidden' || parseFloat(st.opacity) === 0) {
    return false;
  }
  const rect = el.getBoundingClientRect();
  return rect.width > 1 && rect.height > 1;
}

function isNavLikeElement(el) {
  if (!el || el.nodeType !== 1) return false;
  if (el.closest?.('nav, aside, [role="navigation"], .sidebar, .toc, .menu')) return true;
  const sig = `${el.id || ''} ${typeof el.className === 'string' ? el.className : ''}`.toLowerCase();
  return /\b(sidebar|sidenav|toc|drawer|nav-list)\b/.test(sig);
}

function currentSlide(doc) {
  const candidates = doc?.querySelectorAll(
    '.slide:is(.is-active,.active):is([data-slide],[data-slide-index])'
  ) || [];
  return Array.from(candidates).find((el) =>
    el.parentElement.matches('main, [role="main"], .deck, .deck-viewport, .slides, .slides-container') &&
    isElementVisibleInDoc(el) && !isNavLikeElement(el));
}

function slideId(el) {
  return (el.dataset.slideIndex || el.dataset.slide || '').trim();
}

function slideStep(el) {
  return Math.max(0, parseInt(el.dataset.currentStep, 10) || 0);
}

// 分步揭示和单独翻开的填空属于当前页状态，不参与笔迹图层分组。
export function extractDeckState(doc) {
  const slide = currentSlide(doc);
  if (!slide || !slideId(slide)) return null;
  const pages = slide.parentElement.querySelectorAll(':scope > .slide');
  const manual = [];
  slide.querySelectorAll('.kp-blank').forEach((slot, index) => {
    if (slot.dataset.manualRevealed === '1') manual.push(index);
  });
  const fontScale = doc.defaultView?.__DECK__?.getFontScale?.();
  return {
    page: Array.prototype.indexOf.call(pages, slide), id: slideId(slide),
    step: slideStep(slide), manual, fontScale: Number.isFinite(fontScale) ? fontScale : null,
  };
}

// 同源课件优先使用自身的翻页、分步和重置 API，让图形、答案和页内状态一起更新。
// 无 API 时只触发已有目录或分页按钮，每一步核对活动页，避免在错误的页面上叠墨。
export function syncDeckState(doc, target) {
  const win = doc?.defaultView;
  let slide = currentSlide(doc);
  if (!win || !slide || !target) return false;
  const pages = Array.from(slide.parentElement.querySelectorAll(':scope > .slide'));
  const wanted = pages[target.page];
  if (!wanted || slideId(wanted) !== target.id) return false;
  const api = win.DeckAPI || win.__DECK__;
  if (target.fontScale != null && api?.setFontScale && api.getFontScale?.() !== target.fontScale) {
    api.setFontScale(target.fontScale);
  }
  if (slide !== wanted) {
    if (typeof api?.goTo === 'function') api.goTo(target.page);
    else if (typeof api?.go === 'function') api.go(target.page);
    else {
      const toc = doc.querySelector('.toc-item[data-target="' + target.page + '"], .toc-item[data-go-slide="' + target.page + '"]');
      if (toc) toc.click();
      else {
        const index = pages.indexOf(slide);
        const delta = Math.sign(target.page - index);
        const btn = doc.getElementById(delta > 0 ? 'btn-next' : 'btn-prev');
        for (let i = index; btn && i !== target.page; i += delta) {
          btn.click();
          if (currentSlide(doc) !== pages[i + delta]) return false;
        }
      }
    }
    slide = currentSlide(doc);
    if (slide !== wanted) return false;
  }
  if (slideStep(slide) > target.step) {
    if (typeof api?.reset === 'function') api.reset();
    else doc.getElementById('btn-reset')?.click();
  }
  for (let step = slideStep(slide); step < target.step; step++) {
    if (typeof api?.nextStep === 'function') api.nextStep();
    else if (typeof api?.step === 'function') api.step();
    else doc.getElementById('btn-step')?.click();
    if (slideStep(slide) !== step + 1) return false;
  }
  if (currentSlide(doc) !== wanted || slideStep(wanted) !== target.step) return false;
  const manual = new Set(target.manual || []);
  slide.querySelectorAll('.kp-blank').forEach((slot, index) => {
    if ((slot.dataset.manualRevealed === '1') !== manual.has(index) &&
        Number(slot.dataset.blankStep || 0) > target.step) slot.click();
  });
  return true;
}

function isScrollableEl(el) {
  if (!el || el.nodeType !== 1) return false;
  if (!isElementVisibleInDoc(el)) return false;
  const view = el.ownerDocument?.defaultView;
  const st = view?.getComputedStyle(el);
  if (!st) return false;
  const allowsY = st.overflowY === 'auto' || st.overflowY === 'scroll' || st.overflowY === 'overlay';
  const allowsX = st.overflowX === 'auto' || st.overflowX === 'scroll' || st.overflowX === 'overlay';
  return (allowsY && el.scrollHeight - el.clientHeight > 2) || (allowsX && el.scrollWidth - el.clientWidth > 2);
}

/**
 * 解析 InkHTMLBridge.js 上报的 containerId（同时支持 id:xxx 与无 id 的 el:tag.cls[idx]>... 及兜底最大内滚容器）。
 */
export function resolveScrollContainerInDoc(doc, containerId) {
  if (!doc || !containerId || containerId === 'document') return null;

  if (containerId.startsWith('id:')) {
    const byId = doc.getElementById(containerId.slice(3));
    if (byId) return byId;
  }

  if (containerId.startsWith('el:')) {
    const segs = containerId.slice(3).split('>').filter(Boolean);
    const parseSeg = (seg) => {
      const m = seg.match(/^([a-z0-9-]+)(?:#([^.[\]]+))?(?:\.([^[\]]+))?(?:\[(\d+)\])?$/i);
      if (!m) return null;
      return {
        tag: m[1].toLowerCase(),
        id: m[2] || '',
        classes: m[3] ? m[3].split('.').filter(Boolean) : [],
        idx: m[4] != null ? Number(m[4]) : -1,
      };
    };
    const matchesSeg = (el, spec) => {
      if (!el || !spec || el.nodeType !== 1) return false;
      if (el.tagName.toLowerCase() !== spec.tag) return false;
      if (spec.id && el.id !== spec.id) return false;
      for (const cls of spec.classes) {
        if (!el.classList || !el.classList.contains(cls)) return false;
      }
      if (spec.idx >= 0 && el.parentElement) {
        const actualIdx = Array.prototype.indexOf.call(el.parentElement.children, el);
        if (actualIdx !== spec.idx) return false;
      }
      return true;
    };

    const specs = segs.map(parseSeg).filter(Boolean);
    if (specs.length > 0) {
      // 1. 若首段含 #id，从该 id 节点向下逐段校验匹配
      if (specs[0].id) {
        let walker = doc.getElementById(specs[0].id);
        for (let i = 1; i < specs.length && walker; i++) {
          const s = specs[i];
          const child = s.idx >= 0 ? walker.children?.[s.idx] : null;
          walker = matchesSeg(child, s) ? child : null;
        }
        if (walker && isScrollableEl(walker)) return walker;
      }

      // 2. 自底向上精确匹配末尾节点及其全部祖先路径签名（兼容任意嵌套深度）
      const last = specs[specs.length - 1];
      const selector = last.classes.length
        ? `${last.tag}.${last.classes.map((c) => (typeof CSS !== 'undefined' && CSS.escape ? CSS.escape(c) : c)).join('.')}`
        : last.tag;
      try {
        const candidates = doc.querySelectorAll(selector);
        for (const cand of candidates) {
          if (!isScrollableEl(cand)) continue;
          let cur = cand;
          let ok = true;
          for (let i = specs.length - 1; i >= 0; i--) {
            if (!matchesSeg(cur, specs[i])) {
              ok = false;
              break;
            }
            cur = cur.parentElement;
          }
          if (ok) return cand;
        }
        // 次优匹配：仅匹配末尾节点标签与类名且可滚
        for (const cand of candidates) {
          if (isScrollableEl(cand)) return cand;
        }
      } catch (_) {}
    }
  }

  // 最终兜底：自动定位页面主可见内部滚动舞台容器
  const preferred = ['.stage-scroll', 'main [class*="scroll"]', 'main', '[role="main"]', '.stage', '.content-scroll', '.workspace-scroll', '.slides-container'];
  let best = null;
  let bestArea = 0;
  for (const sel of preferred) {
    const list = doc.querySelectorAll(sel);
    for (const el of list) {
      if (!isScrollableEl(el) || isNavLikeElement(el)) continue;
      const r = el.getBoundingClientRect();
      if (r.width * r.height > bestArea) {
        bestArea = r.width * r.height;
        best = el;
      }
    }
    if (best) return best;
  }
  for (const el of doc.querySelectorAll('div, section, article, main')) {
    if (!isScrollableEl(el) || isNavLikeElement(el)) continue;
    const r = el.getBoundingClientRect();
    const area = r.width * r.height;
    if (area > bestArea && r.width >= 200 && r.height >= 160) {
      bestArea = area;
      best = el;
    }
  }
  return best;
}

function buildDomIndexPath(el, doc) {
  const path = [];
  let cur = el;
  while (cur && cur.nodeType === 1 && cur !== doc.body && cur !== doc.documentElement) {
    const parent = cur.parentElement;
    if (!parent) break;
    const idx = Array.prototype.indexOf.call(parent.children, cur);
    path.unshift(idx);
    cur = parent;
  }
  return path;
}

function resolveDomIndexPath(doc, path) {
  if (!doc || !doc.body || !Array.isArray(path) || path.length === 0) return null;
  let cur = doc.body;
  for (const idx of path) {
    if (!cur.children || idx < 0 || idx >= cur.children.length) return null;
    cur = cur.children[idx];
  }
  return cur;
}

/**
 * 从同源 HTML 课件中提取当前激活 SPA 章节/题号导航按钮描述符，供外接投屏窗口同步。
 */
export function extractActiveNavDescriptor(doc) {
  if (!doc || !doc.body) return null;
  const selectors = [
    '[aria-current="step"]',
    '[aria-current="page"]',
    '[aria-current="true"]',
    '[aria-current="location"]',
    '[role="tab"][aria-selected="true"]',
    '[aria-selected="true"]',
    'nav .is-active',
    'nav .active',
    '[role="tablist"] .is-active',
    '[role="tablist"] .active',
    '.nav-tab-btn.is-active',
    '.nav-tab-btn.active',
    'nav button[aria-pressed="true"]',
    '.question-nav [aria-pressed="true"]',
    '.tabs .is-active',
    '.tabs .active',
    '.section-nav.current > .section-button',
    '.sidebar .current > button',
    '.sidebar .active',
  ];
  for (const sel of selectors) {
    let nodes = [];
    try {
      nodes = doc.querySelectorAll(sel);
    } catch (_) {}
    for (const el of nodes) {
      if (!isElementVisibleInDoc(el)) continue;
      const text = (el.textContent || '').replace(/\s+/g, ' ').trim();
      const parentSec = el.closest?.('[data-section]');
      return {
        id: el.id || '',
        tagName: el.tagName ? el.tagName.toLowerCase() : '',
        dataScene: el.getAttribute('data-scene') || '',
        dataTab: el.getAttribute('data-tab') || '',
        dataIndex: el.getAttribute('data-index') || '',
        dataStep: el.getAttribute('data-step') || '',
        dataId: el.getAttribute('data-id') || '',
        dataSection: parentSec?.getAttribute('data-section') || el.getAttribute('data-section') || '',
        text,
        domPath: buildDomIndexPath(el, doc),
      };
    }
  }
  return null;
}

/**
 * 在外接投屏同源 iframe 内定位与主编辑器激活项一致的导航按钮。
 */
export function findNavElementByDescriptor(doc, desc) {
  if (!doc || !desc) return null;
  if (desc.id) {
    const byId = doc.getElementById(desc.id);
    if (byId) return byId;
  }
  if (Array.isArray(desc.domPath) && desc.domPath.length > 0) {
    const byPath = resolveDomIndexPath(doc, desc.domPath);
    if (byPath && (!desc.tagName || byPath.tagName.toLowerCase() === desc.tagName)) {
      const t = (byPath.textContent || '').replace(/\s+/g, ' ').trim();
      if (!desc.text || t === desc.text) return byPath;
    }
  }
  const clickables = doc.querySelectorAll('button, a, [role="tab"], [role="button"], li, .nav-tab-btn, .section-button');
  for (const el of clickables) {
    if (desc.dataScene && el.getAttribute('data-scene') === desc.dataScene) return el;
    if (desc.dataTab && el.getAttribute('data-tab') === desc.dataTab) return el;
    if (desc.dataId && el.getAttribute('data-id') === desc.dataId) return el;
    if (desc.dataSection && desc.dataIndex) {
      const ps = el.closest?.('[data-section]')?.getAttribute('data-section') || el.getAttribute('data-section');
      if (ps === desc.dataSection && el.getAttribute('data-index') === desc.dataIndex) return el;
    }
  }
  if (desc.text) {
    for (const el of clickables) {
      const t = (el.textContent || '').replace(/\s+/g, ' ').trim();
      if (t === desc.text) return el;
    }
  }
  return null;
}

export class ProjectionBroadcaster {
  constructor() {
    this.sessionId = null;
    this.channel = null;
    this.popupWindow = null;
    this.lastPayload = null;
    this.onWindowStateChange = null;
  }

  get isExternalWindowOpen() {
    return Boolean(this.popupWindow && !this.popupWindow.closed && this.sessionId);
  }

  _closeChannel() {
    if (this.channel) {
      try {
        this.channel.close();
      } catch (_) {}
      this.channel = null;
    }
  }

  openExternalWindow() {
    if (this.isExternalWindowOpen) {
      this.popupWindow.focus();
      return this.popupWindow;
    }

    this._closeChannel();
    const sessionId = `proj_${Date.now().toString(36)}_${Math.random().toString(36).slice(2, 8)}`;
    this.sessionId = sessionId;

    if (typeof BroadcastChannel === 'function') {
      const ch = new BroadcastChannel(getProjectionChannelName(sessionId));
      ch.onmessage = (evt) => {
        const msg = evt.data;
        if (!msg || msg.sessionId !== this.sessionId) return;
        if (msg.type === 'projector:hello' && this.lastPayload && this.isExternalWindowOpen) {
          ch.postMessage({
            type: 'projector:state',
            sessionId: this.sessionId,
            payload: this.lastPayload,
          });
        }
        if (msg.type === 'projector:closed') {
          this.popupWindow = null;
          this.sessionId = null;
          this._closeChannel();
          if (this.onWindowStateChange) this.onWindowStateChange(false);
        }
      };
      this.channel = ch;
    }

    const features = 'width=1280,height=740,menubar=no,toolbar=no,location=no,status=no,resizable=yes';
    const url = `/projector.html?session=${encodeURIComponent(sessionId)}`;
    this.popupWindow = window.open(url, `InkBridgeProjector_${sessionId}`, features);
    if (!this.popupWindow) {
      this.sessionId = null;
      this._closeChannel();
      return null;
    }
    if (this.onWindowStateChange) {
      this.onWindowStateChange(true);
    }
    // 等待新窗口初始化后立即推送当前状态
    setTimeout(() => {
      if (this.isExternalWindowOpen && this.lastPayload) {
        this.broadcastState(this.lastPayload);
      }
    }, 380);
    return this.popupWindow;
  }

  closeExternalWindow() {
    if (this.channel && this.sessionId) {
      try {
        this.channel.postMessage({ type: 'projector:stop', sessionId: this.sessionId });
      } catch (_) {}
    }
    if (this.popupWindow && !this.popupWindow.closed) {
      this.popupWindow.close();
    }
    this.popupWindow = null;
    this.sessionId = null;
    this._closeChannel();
    if (this.onWindowStateChange) this.onWindowStateChange(false);
  }

  broadcastState(payload) {
    // 未开启外接投屏时绝不向任何 BroadcastChannel 广播，防止其他标签页劫持课堂投屏（P1-05）
    if (!this.isExternalWindowOpen || !this.channel || !this.sessionId) {
      return;
    }
    this.lastPayload = payload;
    try {
      this.channel.postMessage({
        type: 'projector:state',
        sessionId: this.sessionId,
        payload,
      });
    } catch (_) {}
  }

  broadcastLaser(laserPayload) {
    if (!this.isExternalWindowOpen || !this.channel || !this.sessionId) {
      return;
    }
    try {
      this.channel.postMessage({
        type: 'projector:laser',
        sessionId: this.sessionId,
        payload: laserPayload,
      });
    } catch (_) {}
  }

  destroy() {
    this.closeExternalWindow();
  }
}
