// =====================================================================
// 墨页 InkBridge · 外接投屏纯净预览窗口（Zero-Toolbar Projector Window）
// 通过 BroadcastChannel 实时接收 HTML 状态、纸张背景、笔迹、胶带、文本框、AI卡片与激光笔
// =====================================================================

import {
  findNavElementByDescriptor,
  getProjectionChannelName,
  resolveProjectionRatio,
  resolveScrollContainerInDoc,
  syncDeckState,
} from './projection.js';
import { drawRegionItem, positionRegionOverlay } from './scroll-regions.js';
import { drawLaserSpot, drawLaserTrail, drawPaperBackground, drawStroke, drawTape } from './ink-engine.js';
import {
  escapeHTML,
  formatRichMathText,
  renderFormulaBlockHTML,
  renderLatexToHTML,
  renderPlotIntoElement,
  renderPracticeItemHTML,
} from './math-format.js';

const stageEl = document.getElementById('proj-stage');
const emptyEl = document.getElementById('proj-empty');
const paperCanvas = document.getElementById('proj-paper-canvas');
const inkCanvas = document.getElementById('proj-ink-canvas');
const laserCanvas = document.getElementById('proj-laser-canvas');
const iframeEl = document.getElementById('proj-iframe');
const overlaysEl = document.getElementById('proj-overlays');
const hudLabelEl = document.getElementById('proj-hud-label');
const fsBtn = document.getElementById('proj-fullscreen-btn');

let currentState = null;
let loadedUrl = '';
let lastSyncedSceneSig = '';
let frameLoading = false;
let deckRetryTimer = 0;
let deckRetryCount = 0;
let laserStrokes = [];
let laserActiveStroke = null;
let laserLiftedAt = 0;
let laserColor = '#FF3B30';
let laserMode = 'dot';
let laserActive = false;
let laserCurrentPt = null;
const LASER_HOLD_AFTER_LIFT_MS = 950;
const LASER_FADE_DURATION_MS = 450;

function layoutStage() {
  if (!currentState) return;
  const vw = window.innerWidth;
  const vh = window.innerHeight;
  const info = resolveProjectionRatio(currentState.projection);
  const frame = currentState.frame || { x: 0, y: 0, width: 960, height: 540 };
  const targetAspect = currentState.projection?.alignMode === 'fullPage'
    ? (frame.width / Math.max(1, frame.height))
    : info.aspect;

  let w = vw;
  let h = w / targetAspect;
  if (h > vh) {
    h = vh;
    w = h * targetAspect;
  }

  stageEl.style.width = `${Math.round(w)}px`;
  stageEl.style.height = `${Math.round(h)}px`;

  const dpr = Math.min(2, window.devicePixelRatio || 1);
  for (const cvs of [paperCanvas, inkCanvas, laserCanvas]) {
    cvs.width = Math.max(1, Math.round(w * dpr));
    cvs.height = Math.max(1, Math.round(h * dpr));
    cvs.style.width = `${Math.round(w)}px`;
    cvs.style.height = `${Math.round(h)}px`;
  }

  renderScene();
}

function renderScene() {
  if (!currentState) return;
  const w = parseFloat(stageEl.style.width) || 960;
  const h = parseFloat(stageEl.style.height) || 540;
  const dpr = Math.min(2, window.devicePixelRatio || 1);

  const frame = currentState.frame || { x: 0, y: 0, width: currentState.stageWidth || 960, height: currentState.stageHeight || 540 };
  const scaleX = w / Math.max(1, frame.width);
  const scaleY = h / Math.max(1, frame.height);
  const scale = Math.min(scaleX, scaleY);

  document.documentElement.setAttribute('data-theme', currentState.theme || 'light');

  const pctx = paperCanvas.getContext('2d');
  pctx.setTransform(dpr, 0, 0, dpr, 0, 0);
  pctx.clearRect(0, 0, w, h);

  const scrollX = currentState.worldOffsetX || 0;
  const scrollY = currentState.worldOffsetY || 0;
  const worldScale = currentState.worldScale || 1;

  let pageReady = true;
  if (currentState.docType === 'html' || currentState.docType === 'pdf') {
    iframeEl.style.display = 'block';
    const nextUrl = currentState.courseUrl || '';
    if (nextUrl && nextUrl !== loadedUrl) {
      loadedUrl = nextUrl;
      lastSyncedSceneSig = '';
      frameLoading = true;
      iframeEl.src = nextUrl;
    }
    const stageW = currentState.stageWidth || frame.width;
    const stageH = currentState.stageHeight || frame.height;
    iframeEl.style.width = `${Math.round(stageW)}px`;
    iframeEl.style.height = `${Math.round(stageH)}px`;
    iframeEl.style.transformOrigin = '0 0';
    iframeEl.style.transform = `translate(${-frame.x * scale}px, ${-frame.y * scale}px) scale(${scale})`;

    // 同步同源 SPA 课件章节切换与滚动位置（支持 id 与无 id 内部滚动容器）
    pageReady = !frameLoading && syncIframeSceneAndScroll();
    iframeEl.style.visibility = pageReady ? '' : 'hidden';
  } else {
    iframeEl.style.display = 'none';
    pctx.save();
    pctx.fillStyle = currentState.theme === 'dark' ? '#17181B' : '#F4F3F0';
    pctx.fillRect(0, 0, w, h);
    pctx.scale(scale, scale);
    pctx.translate(-frame.x, -frame.y);
    pctx.scale(worldScale, worldScale);
    pctx.translate(-scrollX, -scrollY);
    drawPaperBackground(
      pctx,
      currentState.paperWidth || 880,
      currentState.paperHeight || 1220,
      currentState.paperTemplate || 'lined',
      currentState.paperColor || 'ivory'
    );
    pctx.restore();
  }

  // 绘制笔迹与胶带（统一采用 worldOffsetX / worldOffsetY / worldScale 变换，确保纸张滚动缩放 1:1 对齐）
  const ictx = inkCanvas.getContext('2d');
  ictx.setTransform(dpr, 0, 0, dpr, 0, 0);
  ictx.clearRect(0, 0, w, h);
  overlaysEl.innerHTML = '';
  laserCanvas.style.visibility = pageReady ? '' : 'hidden';
  clearTimeout(deckRetryTimer);
  if (!pageReady) {
    hudLabelEl.textContent = '正在同步课件页…';
    if (!frameLoading && deckRetryCount++ < 6) deckRetryTimer = setTimeout(renderScene, 100);
    else if (!frameLoading) hudLabelEl.textContent = '课件页未同步，已暂时隐藏批注';
    return;
  }
  deckRetryCount = 0;
  const regions = currentState.globalBlackboardOn ? [] : currentState.bridgeViewport?.scrollRegions;
  ictx.save();
  ictx.scale(scale, scale);
  ictx.translate(-frame.x, -frame.y);
  ictx.scale(worldScale, worldScale);
  ictx.translate(-scrollX, -scrollY);

  const strokes = currentState.strokes || [];
  const barrelRollEnabled = currentState.barrelRollEnabled !== false;
  for (const s of strokes) {
    drawRegionItem(ictx, s, regions, drawStroke, { barrelRollEnabled });
  }
  const tapes = currentState.tapes || [];
  for (const t of tapes) {
    drawRegionItem(ictx, t, regions, drawTape);
  }
  ictx.restore();

  // 渲染文本框与已贴入 AI 卡片
  const world = document.createElement('div');
  world.style.position = 'absolute';
  world.style.left = '0';
  world.style.top = '0';
  world.style.transformOrigin = '0 0';
  world.style.transform = `scale(${scale}) translate(${-frame.x}px, ${-frame.y}px) scale(${worldScale}) translate(${-scrollX}px, ${-scrollY}px)`;
  overlaysEl.appendChild(world);

  for (const tb of currentState.textBoxes || []) {
    const el = document.createElement('div');
    el.className = 'proj-textbox';
    positionRegionOverlay(el, tb, regions);
    el.style.fontSize = `${tb.fontSize || 18}px`;
    el.style.color = tb.color || 'var(--ib-text-primary)';
    el.innerHTML = formatRichMathText(tb.text || '');
    world.appendChild(el);
  }

  for (const card of currentState.pinnedCards || []) {
    const cardTheme = card.kind === 'image' ? null : (card.aiTheme === 'dark' ? 'dark' : 'light');
    const el = document.createElement('div');
    el.className = card.displayMode === 'standalone' ? 'proj-pinned-card proj-pinned-card--standalone' : 'proj-pinned-card';
    if (cardTheme) el.dataset.aiTheme = cardTheme;
    positionRegionOverlay(el, card, regions);
    el.style.width = `${card.width || 320}px`;
    if (card.height) el.style.height = `${card.height}px`;
    if (card.displayMode === 'standalone') {
      if (card.assetKind === 'formulaBlock' && card.formulaLatex) {
        el.style.padding = '6px 10px';
        el.style.background = 'transparent';
        el.style.border = '0';
        el.style.boxShadow = 'none';
        el.innerHTML = renderFormulaBlockHTML(card.formulaLatex);
      } else if (card.assetKind === 'practiceCard' && card.practiceItem) {
        el.style.padding = '10px 12px';
        el.innerHTML = renderPracticeItemHTML(card.practiceItem, {
          showHint: Boolean(card.showHint),
          showAnswer: Boolean(card.showAnswer),
          compact: true,
        });
      } else if (card.assetKind === 'table' && card.table) {
        el.style.padding = '8px';
        const headers = (card.table.headers || []).map((h) => `<th>${formatRichMathText(h)}</th>`).join('');
        const rows = (card.table.rows || []).map((r) => `<tr>${r.map((c) => `<td>${formatRichMathText(c)}</td>`).join('')}</tr>`).join('');
        el.innerHTML = `<table class="studio-math-table"><thead><tr>${headers}</tr></thead><tbody>${rows}</tbody></table>`;
      } else if (card.plotSpec) {
        el.style.padding = '8px';
        el.innerHTML = '<div class="proj-card-plot" style="width:100%;height:100%"></div>';
        const plotHost = el.querySelector('.proj-card-plot');
        renderPlotIntoElement(plotHost, card.plotSpec, {
          width: Math.max(180, (card.width || 340) - 20),
          height: Math.max(140, (card.height || 220) - 20),
          theme: cardTheme || 'light',
          locked: true,
          showInlineControls: false,
          showWatermark: true,
          initialValues: card.parameterValues || null,
        });
      }
    } else if (card.kind === 'image' && typeof card.dataUrl === 'string' && /^data:image\/(?:png|jpeg|jpg|webp|gif|svg\+xml);base64,/i.test(card.dataUrl)) {
      el.style.padding = '0';
      const img = document.createElement('img');
      img.src = card.dataUrl;
      img.alt = '';
      img.style.width = '100%';
      img.style.height = 'auto';
      img.style.display = 'block';
      el.appendChild(img);
    } else if (card.result) {
      const res = card.result;
      const safeTitle = escapeHTML(card.title || 'AI 数学卡片');
      const head = `<div style="font-size:12px;font-weight:600;color:var(--ib-accent);margin-bottom:6px">${safeTitle}</div>`;
      const rec = res.recognizedExpression ? `<div style="margin-bottom:6px;overflow-x:auto">${renderLatexToHTML(res.recognizedExpression)}</div>` : '';
      const ans = res.finalAnswerLatex ? `<div class="ib-answer"><span class="ib-answer__label">答</span><span style="overflow-x:auto">${renderLatexToHTML(res.finalAnswerLatex)}</span></div>` : '';
      el.innerHTML = head + rec + (res.plotSpec ? '<div class="proj-card-plot"></div>' : '') + ans;
      const plotHost = el.querySelector('.proj-card-plot');
      if (plotHost && res.plotSpec) {
        renderPlotIntoElement(plotHost, res.plotSpec, {
          width: Math.max(220, (card.width || 320) - 44),
          height: 170,
          theme: cardTheme || 'light',
        });
      }
    }
    world.appendChild(el);
  }

  hudLabelEl.textContent = `${frame.ratioText || '16:9'} · ${currentState.title || '实时同步中'}`;
}

function syncIframeSceneAndScroll() {
  if (!currentState) return;
  try {
    const win = iframeEl.contentWindow;
    const doc = iframeEl.contentDocument;
    if (!win || !doc || doc.readyState === 'loading') return !currentState.deckState;
    if (currentState.deckState) {
      if (!syncDeckState(doc, currentState.deckState)) return false;
      // 部分课件会在下一帧自动滚至最新推演步骤，再按教师端实际位置校正。
      syncIframeScroll(currentState.bridgeViewport);
      requestAnimationFrame(() => syncIframeScroll(currentState?.bridgeViewport));
      return true;
    }

    const targetHash = currentState.iframeHash || '';
    const targetSceneKey = currentState.sceneKey || '';
    const navDesc = currentState.activeNavDescriptor || null;
    const sig = `${targetSceneKey}|${targetHash}|${navDesc ? `${navDesc.id}:${navDesc.text}:${(navDesc.domPath || []).join(',')}` : ''}`;

    let didNavigate = false;
    if (sig && sig !== lastSyncedSceneSig) {
      lastSyncedSceneSig = sig;
      if (targetHash && win.location.hash !== targetHash) {
        win.location.hash = targetHash;
        didNavigate = true;
      }
      const projScene = win.__inkBridgeGetState?.()?.sceneKey || '';
      if (targetSceneKey && projScene !== targetSceneKey && navDesc) {
        const targetBtn = findNavElementByDescriptor(doc, navDesc);
        if (targetBtn && typeof targetBtn.click === 'function') {
          targetBtn.click();
          didNavigate = true;
        }
      }
    }

    if (didNavigate) {
      requestAnimationFrame(() => syncIframeScroll(currentState?.bridgeViewport));
      setTimeout(() => syncIframeScroll(currentState?.bridgeViewport), 90);
    } else {
      syncIframeScroll(currentState.bridgeViewport);
    }
    return true;
  } catch (_) {
    return !currentState.deckState;
  }
}

function syncIframeScroll(vp) {
  if (!vp) return;
  try {
    const win = iframeEl.contentWindow;
    const doc = iframeEl.contentDocument;
    if (!win || !doc) return;
    if (vp.isDocumentScroll) {
      win.scrollTo(vp.scrollX || 0, vp.scrollY || 0);
      for (const r of vp.scrollRegions || []) {
        const pane = win.__inkBridgeResolveScrollRegion?.(r.containerId);
        if (pane && (Math.abs((pane.scrollLeft || 0) - (r.scrollX || 0)) > 0.5 || Math.abs((pane.scrollTop || 0) - (r.scrollY || 0)) > 0.5)) {
          pane.scrollTo({ left: r.scrollX || 0, top: r.scrollY || 0, behavior: 'instant' });
        }
      }
    } else {
      const el = resolveScrollContainerInDoc(doc, vp.containerId);
      if (el) {
        el.scrollLeft = vp.scrollX || 0;
        el.scrollTop = vp.scrollY || 0;
      }
    }
  } catch (_) {}
}

iframeEl.addEventListener('load', () => {
  lastSyncedSceneSig = '';
  frameLoading = false;
  deckRetryCount = 0;
  renderScene();
  setTimeout(renderScene, 160);
});

function renderLaserLoop() {
  const ctx = laserCanvas.getContext('2d');
  const w = parseFloat(stageEl.style.width) || 960;
  const h = parseFloat(stageEl.style.height) || 540;
  const dpr = Math.min(2, window.devicePixelRatio || 1);
  ctx.setTransform(dpr, 0, 0, dpr, 0, 0);
  ctx.clearRect(0, 0, w, h);

  const now = performance.now();
  // GoodNotes 风格激光笔：笔未抬起前 100% 实亮不消失；抬笔后保持 0.95s 停顿缓冲，期间续写合并整组，超时后整组平滑渐隐
  let groupAlpha = 1;
  if (!laserActive && laserLiftedAt > 0) {
    const elapsed = now - laserLiftedAt;
    if (elapsed >= LASER_HOLD_AFTER_LIFT_MS + LASER_FADE_DURATION_MS) {
      laserStrokes = [];
      laserActiveStroke = null;
      laserLiftedAt = 0;
      groupAlpha = 0;
    } else if (elapsed > LASER_HOLD_AFTER_LIFT_MS) {
      groupAlpha = Math.max(0, 1 - (elapsed - LASER_HOLD_AFTER_LIFT_MS) / LASER_FADE_DURATION_MS);
    }
  } else if (!laserActive && laserStrokes.length === 0) {
    groupAlpha = 0;
  }

  if (currentState) {
    const frame = currentState.frame || { x: 0, y: 0, width: 960, height: 540 };
    const scale = Math.min(w / Math.max(1, frame.width), h / Math.max(1, frame.height));

    if (groupAlpha > 0.01 && laserStrokes.length > 0) {
      for (const stroke of laserStrokes) {
        const points = (stroke.points || []).map(p => ({ x: (p.x - frame.x) * scale, y: (p.y - frame.y) * scale }));
        drawLaserTrail(ctx, points, laserColor, groupAlpha);
      }
    }

    if (laserActive && laserCurrentPt) {
      drawLaserSpot(ctx, (laserCurrentPt.x - frame.x) * scale, (laserCurrentPt.y - frame.y) * scale, laserColor);
    }
  }

  requestAnimationFrame(renderLaserLoop);
}

const sessionId = new URLSearchParams(window.location.search).get('session') || '';
const channel = typeof BroadcastChannel === 'function'
  ? new BroadcastChannel(getProjectionChannelName(sessionId))
  : null;

if (channel) {
  channel.onmessage = (evt) => {
    const msg = evt.data;
    if (!msg) return;
    // 严格按会话 ID 隔离，杜绝其他标签页串扰当前课堂投屏窗口（P1-05）
    if (sessionId && msg.sessionId !== sessionId) return;
    if (msg.type === 'projector:state') {
      currentState = msg.payload;
      emptyEl.style.display = 'none';
      stageEl.style.display = 'block';
      layoutStage();
    } else if (msg.type === 'projector:laser') {
      const lp = msg.payload || {};
      laserColor = lp.color || laserColor;
      laserMode = lp.mode || 'dot';
      laserActive = Boolean(lp.active);
      laserCurrentPt = lp.point || null;
      if (lp.clear) {
        laserStrokes = [];
        laserActiveStroke = null;
        laserLiftedAt = 0;
        laserActive = false;
        laserCurrentPt = null;
      } else if (lp.mode === 'trail' && lp.point) {
        if (lp.phase === 'down') {
          laserLiftedAt = 0;
          laserActiveStroke = { points: [{ x: lp.point.x, y: lp.point.y }] };
          laserStrokes.push(laserActiveStroke);
        } else if (lp.active) {
          laserLiftedAt = 0;
          if (!laserActiveStroke) {
            laserActiveStroke = { points: [{ x: lp.point.x, y: lp.point.y }] };
            laserStrokes.push(laserActiveStroke);
          } else {
            laserActiveStroke.points.push({ x: lp.point.x, y: lp.point.y });
          }
        } else {
          laserActiveStroke = null;
          laserLiftedAt = performance.now();
        }
      } else if (!lp.active) {
        laserActiveStroke = null;
        if (laserStrokes.length > 0 && laserLiftedAt === 0) {
          laserLiftedAt = performance.now();
        }
      }
    } else if (msg.type === 'projector:stop') {
      window.close();
    }
  };
  channel.postMessage({ type: 'projector:hello', sessionId });
}

window.addEventListener('beforeunload', () => {
  if (channel) channel.postMessage({ type: 'projector:closed', sessionId });
});
window.addEventListener('resize', layoutStage);

fsBtn.addEventListener('click', () => {
  if (!document.fullscreenElement) {
    document.documentElement.requestFullscreen?.().catch(() => {});
  } else {
    document.exitFullscreen?.().catch(() => {});
  }
});

requestAnimationFrame(renderLaserLoop);
