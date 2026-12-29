// =====================================================================
// 墨页 InkBridge · 经典 Notability 编辑器视图（全功能手写 + HTML 锚定 + AI + 投屏）
// =====================================================================

import {
  AI_CAPSULE_MODES,
  AI_TASK_MODES,
  BRUSH_TYPES,
  HIGHLIGHTER_PALETTE,
  LASER_COLORS,
  PAPER_COLORS,
  PAPER_TEMPLATES,
  PEN_PALETTE,
  PRESET_HIGHLIGHTER_WIDTHS,
  PRESET_WIDTHS,
  PROJECTION_RATIOS,
  RADIAL_QUICK_COLORS_DARK,
  RADIAL_QUICK_COLORS_LIGHT,
  TAPE_STYLES,
  deepClone,
  formatRelativeTime,
  uid,
} from './constants.js';
import {
  dist,
  drawLaserSpot,
  drawLaserTrail,
  drawPaperBackground,
  drawStroke,
  drawTape,
  eraseStrokesPartial,
  eraseStrokesWhole,
  getMultiStrokeBounds,
  getStrokeBounds,
  hitTestTape,
  isEncirclingStroke,
  recognizeSnapShape,
  snapPointToRuler,
} from './ink-engine.js';
import { bindRadialAdjustments, MIN_INK_WIDTH, MAX_INK_WIDTH } from './radial-adjustments.js';
import {
  escapeHTML,
  formatDynamicLatex,
  formatRichMathText,
  renderFormulaBlockHTML,
  renderLatexToHTML,
  renderPlotIntoElement,
  renderPracticeItemHTML,
  resolveAIThemeForStrokes,
  resolveAIThemeFromHex,
} from './math-format.js';
import {
  MOCK_AI_DEMOS,
  analyzeWithAI,
  captureCompositeRegion,
  runMockAIDemo,
} from './ai-assistant.js';
import {
  computeProjectionFrameRect,
  extractActiveNavDescriptor,
  extractDeckState,
  resolveScrollContainerInDoc,
} from './projection.js';
import {
  anchorItem,
  displayStroke,
  drawRegionItem,
  itemHitPoint,
  itemPlacement,
  positionRegionOverlay,
  regionAt,
} from './scroll-regions.js';
import { drawShapeHandles, editableGeometry, findEditableStroke, hitHandle, manualLassoSelection, reshapeStroke } from './shape-edit.js';
import {
  clearKeyActiveListener,
  setKeyActiveListener,
} from './storage.js';
import {
  ensureStableNoteIds,
  rebaseUndoRedoStacks,
} from './sync-merge.js';

function computeLegacySceneSlug(text) {
  return String(text || '')
    .trim()
    .toLowerCase()
    .replace(/[\s/\\:?#&=]+/g, '-')
    .replace(/[^\w\u4e00-\u9fa5-]+/g, '-')
    .replace(/-+/g, '-')
    .replace(/^-|-$/g, '')
    .slice(0, 88);
}

function icon(id, cls = '') {
  return `<svg class="ib-icon ${cls}"><use href="#${id}"/></svg>`;
}

function createEmptyLayer(id, title = '默认图层') {
  return {
    id,
    title,
    strokes: [],
    tapes: [],
    textBoxes: [],
    pinnedCards: [],
  };
}

export function createDefaultNoteData(note) {
  if (note.type === 'paper') {
    const pages = [];
    const count = Math.max(1, note.pageCount || 1);
    for (let i = 0; i < count; i++) {
      pages.push({
        id: `page_${i + 1}`,
        title: `第 ${i + 1} 页`,
        template: note.paperTemplate || 'lined',
        paperColor: note.paperColor || 'ivory',
        width: 880,
        height: 1220,
        strokes: [],
        tapes: [],
        textBoxes: [],
        pinnedCards: [],
      });
    }
    return {
      version: 1,
      docType: 'paper',
      activePageIndex: 0,
      pages,
    };
  }
  const defaultKey = 'doc:default';
  return {
    version: 1,
    docType: note.type,
    activeSceneKey: defaultKey,
    globalBlackboardOn: false,
    globalLayer: createEmptyLayer('global:blackboard', '全局悬浮黑板层'),
    layers: {
      [defaultKey]: createEmptyLayer(defaultKey, note.title || '主画面图层'),
    },
    layerOrder: [defaultKey],
  };
}

export class EditorView {
  constructor(hostEl, {
    sessionId = null,
    note,
    noteData,
    confirmedRev = undefined,
    settings,
    favorites,
    projectionBroadcaster,
    callbacks,
  }) {
    this.hostEl = hostEl;
    this.sessionId = sessionId || uid('ed');
    this.isDestroyed = false;
    this.note = note;
    this.noteData = ensureStableNoteIds(noteData || createDefaultNoteData(note));
    this.settings = settings;
    this.favorites = favorites;
    this.broadcaster = projectionBroadcaster;
    this.cb = callbacks;

    // 本地脏标记与权威服务端确认版本（P1-01 / P1-02 / R12：未编辑或已销毁绝不回写覆盖）
    this.hasLocalEdits = false;
    this.loadedRev = Number.isFinite(confirmedRev)
      ? confirmedRev
      : (Number.isFinite(this.noteData?._rev) ? this.noteData._rev : 0);

    // 贴入图片与函数图 SVG 预解码缓存（用于 2x 高清 PNG 合成导出，P2-12 / R9）
    this.imageCache = new Map();
    this.svgPlotCache = new Map();
    // 独立贴页图层 Keyed DOM 与 60fps 绘图控制器复用表（彻底消除 standaloneWorld.innerHTML='' 白屏闪烁）
    this.standaloneEntries = new Map();
    this.aiCardPlotController = null;

    this.restoreToolStyles();

    // UI 开关态
    this.aiEnabled = false;
    this.isFullscreen = false;
    this.openPopover = null; // null | 'pen' | 'pencil' | 'highlighter' | 'eraser' | 'tape' | 'laser' | 'text' | 'share' | 'insert' | 'projection' | 'favorites'
    this.popoverAnchorX = 480;
    this.popoverAnchorRect = null;
    this.pageDrawerOpen = false;
    this.spacePressed = false;
    this.paperZoom = 1.0;

    if (!this.settings.floatingToolbox) {
      this.settings.floatingToolbox = {
        xRatio: 0.5,
        yRatio: 0.94,
        orientation: 'horizontal',
        dockEdge: 'bottom',
        collapsed: false,
      };
    }

    // 直尺状态
    this.ruler = { visible: false, x: 480, y: 320, width: 560, height: 64, angleDeg: 0 };

    // 轻捏环形盘状态
    this.radial = { visible: false, x: 400, y: 360, hoverSector: 0 };

    // 套索选区状态
    this.lasso = {
      drawingPoints: [],
      selectedIds: new Set(),
      bounds: null,
      dragMode: null, // 'move' | 'nw' | 'ne' | 'sw' | 'se'
      dragStart: null,
      origStrokesSnapshot: null,
    };

    // HTML Bridge 状态
    this.bridgeViewport = {
      scrollX: 0,
      scrollY: 0,
      containerId: 'document',
      containerRect: { x: 0, y: 0, width: 0, height: 0 },
      isDocumentScroll: true,
      zoom: 1,
    };
    this.currentSceneTitle = note.title || '主画面';
    // 拆分网页实际章节键与手动选中的草稿/历史层，防止同章滚动把书写目标切回正文（P2-10）
    this.currentWebSceneKey = null;
    this.manualLayerKey = (this.noteData.activeSceneKey || '').startsWith('draft:')
      ? this.noteData.activeSceneKey
      : null;

    // 绘制实时状态
    this.isDrawing = false;
    this.activeStroke = null;
    this.activeTapeDraft = null;
    this.hoverPoint = null;
    this.hoverStagePoint = null;
    this.lastEraserWorldPt = null;
    this.activePointerId = null;
    this.snapTimer = null;
    this.snapAnchorPt = null;
    this.didSnapCurrent = false;
    this.shapePress = null;
    this.shapeEdit = null;
    this.shapeDrag = null;

    // 激光笔状态（GoodNotes 风格：笔未离屏永不消退，抬笔后整组保留 0.95s 缓冲，随后 0.45s 平滑淡出）
    this.laserStrokes = [];
    this.laserActiveStroke = null;
    this.laserActive = false;
    this.laserCursor = null;
    this.laserLiftedAt = 0;
    this.laserRafId = 0;

    // 撤销 / 重做栈（按 layerKey 隔离）
    this.undoStacks = new Map();
    this.redoStacks = new Map();

    // AI 手写聚簇、意图模式、单焦点结果卡与 24 条课堂历史状态
    this.aiTaskMode = settings?.ai?.taskMode || 'concise';
    this.aiPopoverOpen = null; // null | 'demos' | 'history'
    this.aiHistory = [];
    this.aiCluster = {
      strokeIds: [],
      bounds: null,
      mode: 'handwriting', // 'handwriting' | 'encircle'
      countdownRemaining: 0,
      countdownTotal: 1.6,
      timerId: null,
      analyzing: false,
    };
    this.aiCards = []; // 严格单焦点卡（length <= 1），历史记录存入 this.aiHistory（上限 24 条）
    this.aiCardDragOffset = { x: 0, y: 0 };
    this.selectedTextId = null;
    this.selectedPinnedId = null;

    // 纸张页或单舞台尺寸
    this.stageWidth = 960;
    this.stageHeight = 720;

    // 事件绑定引用（用于销毁清理）
    this._onMessage = this.handleWindowMessage.bind(this);
    this._onKeyDown = this.handleKeyDown.bind(this);
    this._onKeyUp = this.handleKeyUp.bind(this);
    this._onResize = this.handleResize.bind(this);
    this._onDocPointerDown = this.handleDocumentPointerDown.bind(this);
    this._onPaperScroll = () => {
      if (this.broadcaster?.isExternalWindowOpen) {
        this.broadcastProjectionState();
      }
    };

    this.mount();
  }

  // ---------- 活跃图层访问 ----------

  getActiveLayerKey() {
    if (this.noteData.docType === 'paper') {
      const p = this.noteData.pages[this.noteData.activePageIndex] || this.noteData.pages[0];
      return p.id;
    }
    if (this.noteData.globalBlackboardOn) return 'global:blackboard';
    return this.noteData.activeSceneKey || 'doc:default';
  }

  getActiveLayer() {
    if (this.noteData.docType === 'paper') {
      return this.noteData.pages[this.noteData.activePageIndex] || this.noteData.pages[0];
    }
    if (this.noteData.globalBlackboardOn) {
      if (!this.noteData.globalLayer) {
        this.noteData.globalLayer = createEmptyLayer('global:blackboard', '全局悬浮黑板层');
      }
      return this.noteData.globalLayer;
    }
    const key = this.noteData.activeSceneKey || 'doc:default';
    if (!this.noteData.layers[key]) {
      this.noteData.layers[key] = createEmptyLayer(key, this.currentSceneTitle || key);
      if (!this.noteData.layerOrder.includes(key)) {
        this.noteData.layerOrder.push(key);
      }
    }
    return this.noteData.layers[key];
  }

  getLayerSnapshot(layer) {
    return {
      strokes: deepClone(layer.strokes || []),
      tapes: deepClone(layer.tapes || []),
      textBoxes: deepClone(layer.textBoxes || []),
      pinnedCards: deepClone(layer.pinnedCards || []),
    };
  }

  pushUndoSnapshot() {
    const key = this.getActiveLayerKey();
    const layer = this.getActiveLayer();
    if (!this.undoStacks.has(key)) this.undoStacks.set(key, []);
    const stack = this.undoStacks.get(key);
    stack.push(this.getLayerSnapshot(layer));
    if (stack.length > 80) stack.shift();
    this.redoStacks.set(key, []);
    this.updateUndoRedoButtons();
  }

  undo() {
    this.moveHistory(-1);
  }

  redo() {
    this.moveHistory(1);
  }

  // 一次指针移动可能跨过多个刻度，只深拷贝、保存、重绘和投屏一次。
  moveHistory(steps) {
    this.clearShapeEdit();
    const key = this.getActiveLayerKey();
    const from = steps < 0 ? this.undoStacks : this.redoStacks;
    const to = steps < 0 ? this.redoStacks : this.undoStacks;
    const stack = from.get(key);
    const count = Math.min(Math.abs(steps), stack?.length || 0);
    if (!count) return 0;
    const layer = this.getActiveLayer();
    if (!to.has(key)) to.set(key, []);
    const reverse = to.get(key);
    reverse.push(this.getLayerSnapshot(layer));
    for (let i = 1; i < count; i++) reverse.push(stack.pop());

    const next = stack.pop();
    layer.strokes = next.strokes;
    layer.tapes = next.tapes;
    layer.textBoxes = next.textBoxes;
    layer.pinnedCards = next.pinnedCards;

    this.clearLassoSelection();
    this.persistNoteData();
    this.renderInk();
    this.renderDomOverlays();
    this.updateUndoRedoButtons();
    this.broadcastProjectionState();
    return count;
  }

  persistNoteData({ immediate = false } = {}) {
    // R12：已销毁的旧编辑器严禁发起任何新保存或污染队列
    if (this.isDestroyed) return;
    ensureStableNoteIds(this.noteData);
    this.hasLocalEdits = true;
    const curRev = Number.isFinite(this.noteData._rev) ? this.noteData._rev : this.loadedRev;
    this.noteData._rev = Math.max(curRev, this.loadedRev) + 1;
    this.cb.onSaveNoteData(this.note.id, this.noteData, {
      immediate,
      baseRev: this.loadedRev,
    });
  }

  flushNoteData() {
    if (this.isDestroyed || !this.hasLocalEdits) return;
    this.cb.onFlushNoteData?.(this.note.id);
  }

  /**
   * 仅由存储串行队列在 409 三方合并完成后通知当前存活且 sessionId 匹配的编辑器（R1 / R11 / R12）。
   */
  applyMergedNoteData({ mergedData, committedRev, remoteDelta, hadConflict }) {
    if (this.isDestroyed || !mergedData) return;
    this.radialControls?.cancel();
    this.clearShapeEdit();

    // R11：对撤销/重做栈执行安全增量重基，确保合并后按撤销只撤掉本窗口操作而不误删他人已保存笔迹
    const rebaseResult = rebaseUndoRedoStacks(this.undoStacks, this.redoStacks, remoteDelta);
    if (remoteDelta?.hasStructuralConflict) {
      for (const k of rebaseResult.clearedLayers || []) {
        this.undoStacks.delete(k);
        this.redoStacks.delete(k);
      }
    }

    // R1：纸张页按当前活跃 page.id 保持焦点，避免页面删减引起错页
    const prevPageId = this.noteData.docType === 'paper'
      ? (this.noteData.pages?.[this.noteData.activePageIndex]?.id || null)
      : null;

    this.noteData = ensureStableNoteIds(deepClone(mergedData));
    if (this.noteData.docType === 'paper' && Array.isArray(this.noteData.pages) && this.noteData.pages.length > 0) {
      if (prevPageId) {
        const idx = this.noteData.pages.findIndex((p) => p.id === prevPageId);
        if (idx >= 0) {
          this.noteData.activePageIndex = idx;
        } else {
          this.noteData.activePageIndex = Math.min(this.noteData.activePageIndex || 0, this.noteData.pages.length - 1);
        }
      }
      this.note.pageCount = this.noteData.pages.length;
    }

    if (typeof committedRev === 'number' && committedRev > this.loadedRev) {
      this.loadedRev = committedRev;
    }

    this.syncStageMetrics();
    this.renderAll();
    this.broadcastProjectionState();
    this.cb.showToast(
      hadConflict
        ? '检测到多标签页并发冲突，已按三方基准自动合并并留存冲突副本'
        : '已自动合并其他标签页的同步修改'
    );
  }

  // ---------- 挂载与完整 DOM 骨架 ----------

  mount() {
    const isHTMLOrPDF = this.note.type === 'html' || this.note.type === 'pdf';
    this.hostEl.innerHTML = `
      <div class="ib-editor" id="ib-editor-root">
        <!-- 52px 经典 Notability 顶部固定工具栏 -->
        <header class="ib-toolbar ${this.aiEnabled ? 'is-ai-on' : ''}" id="ed-toolbar">
          <div class="ib-toolbar__group ib-toolbar__left">
            <button type="button" class="ib-tbtn" id="ed-back-btn" title="返回书架">${icon('library')}</button>
            <button type="button" class="ib-tbtn" id="ed-share-btn" title="分享 / 导出 / 推送 iPad">${icon('share')}</button>
            <span class="ib-tsep"></span>
            <button type="button" class="ib-tbtn is-disabled" id="ed-undo-btn" title="撤销 (⌘Z)">${icon('undo')}</button>
            <button type="button" class="ib-tbtn is-disabled" id="ed-redo-btn" title="重做 (⇧⌘Z)">${icon('redo')}</button>
            <span class="ib-doc-title" id="ed-doc-title" title="点击重命名">${escapeHTML(this.note.title)}</span>
          </div>

          <div class="ib-toolbar__group ib-toolbar__center" id="ed-center-tools">
            <button type="button" class="ib-tbtn" data-tool="text" title="文本框">${icon('text')}</button>
            <button type="button" class="ib-tbtn is-active" data-tool="pen" title="钢笔">${icon('pen')}<i class="ib-tbtn__ink" id="inkbar-pen" style="--ink:${this.toolStyles.pen.color}"></i></button>
            <button type="button" class="ib-tbtn" data-tool="pencil" title="铅笔">${icon('pencil')}<i class="ib-tbtn__ink" id="inkbar-pencil" style="--ink:${this.toolStyles.pencil.color}"></i></button>
            <button type="button" class="ib-tbtn" data-tool="highlighter" title="荧光笔">${icon('highlighter')}<i class="ib-tbtn__ink" id="inkbar-highlighter" style="--ink:${this.toolStyles.highlighter.color}"></i></button>
            <button type="button" class="ib-tbtn" data-tool="eraser" title="橡皮 (双击 / E)" id="tbtn-eraser">${icon(this.toolStyles.eraser.mode === 'whole' ? 'eraser-whole' : 'eraser-partial')}</button>
            <button type="button" class="ib-tbtn" data-tool="lasso" title="套索工具">${icon('lasso')}</button>
            <button type="button" class="ib-tbtn" data-tool="tape" title="记忆胶带">${icon('tape')}</button>
            <button type="button" class="ib-tbtn" data-tool="laser" title="激光笔" id="tbtn-laser">${icon('laser-dot')}</button>
            <button type="button" class="ib-tbtn" id="ed-ruler-btn" title="屏幕标尺">${icon('ruler')}</button>
            <button type="button" class="ib-ai-toggle" id="ed-ai-toggle" title="开关 AI 算题与画图助手 (A)">
              ${icon('ai-spark')}<span>AI</span><i class="ib-ai-toggle__dot"></i>
            </button>
          </div>

          <div class="ib-toolbar__group ib-toolbar__right">
            <button type="button" class="ib-tbtn" id="ed-insert-btn" title="插入图片 / 导入课件">${icon('insert')}</button>
            <button type="button" class="ib-tbtn" id="ed-pages-btn" title="页面 / 章节图层管理">${icon('pages')}</button>
            <button type="button" class="ib-tbtn" id="ed-proj-btn" title="投屏比例对齐预览 (P)">${icon('projector')}<i class="ib-tbtn__badge" id="ed-proj-badge" style="display:none"></i></button>
            <button type="button" class="ib-tbtn" id="ed-fullscreen-btn" title="全屏模式 · 隐藏顶栏仅留悬浮工具箱 (F)">${icon('fullscreen')}</button>
            <button type="button" class="ib-tbtn" id="ed-settings-btn" title="设置">${icon('settings')}</button>
          </div>
        </header>

        <!-- 主画布舞台 -->
        <div class="studio-stage-wrap" id="ed-stage">
          ${isHTMLOrPDF ? `
            <div class="studio-html-stage" id="ed-html-stage">
              <iframe class="studio-course-iframe" id="ed-course-iframe" src="${escapeHTML(this.note.courseUrl || 'about:blank')}" allow="fullscreen"></iframe>
            </div>
          ` : `
            <div class="studio-paper-scroller" id="ed-paper-scroller">
              <div class="studio-paper-page" id="ed-paper-page">
                <canvas class="studio-canvas-layer" id="ed-paper-bg-canvas"></canvas>
              </div>
            </div>
          `}

          <!-- 独立纯净图/表承载层（z-index: 5，位于手写层下方，支持直接在图/表上方继续手写批注） -->
          <div class="studio-standalone-layer" id="ed-standalone-layer">
            <div class="studio-standalone-world" id="ed-standalone-world"></div>
          </div>

          <!-- 手写与互动元素承载层（对纸张贴合纸面；对 HTML 贴合舞台并随桥接滚动同步） -->
          <div class="studio-ink-host" id="ed-ink-host">
            <canvas class="studio-canvas-layer studio-canvas-layer--ink" id="ed-ink-canvas"></canvas>
            <canvas class="studio-canvas-layer studio-canvas-layer--live" id="ed-live-canvas"></canvas>
          </div>
          <div class="studio-dom-layer" id="ed-dom-layer">
            <div class="studio-world-layer" id="ed-world-layer"></div>
          </div>
          <canvas class="studio-canvas-layer studio-canvas-layer--laser" id="ed-laser-canvas"></canvas>

          <!-- 投屏比例对齐视口框 -->
          <div class="ib-proj-frame" id="ed-proj-frame" style="display:none">
            <i class="ib-proj-frame__corner ib-proj-frame__corner--tl"></i>
            <i class="ib-proj-frame__corner ib-proj-frame__corner--tr"></i>
            <i class="ib-proj-frame__corner ib-proj-frame__corner--bl"></i>
            <i class="ib-proj-frame__corner ib-proj-frame__corner--br"></i>
            <span class="ib-proj-frame__tag" id="ed-proj-tag">16:9 · 1920 × 1080</span>
          </div>

          <!-- 屏幕直尺 -->
          <div class="studio-ruler" id="ed-ruler" style="display:none">
            <div class="studio-ruler__ticks"></div>
            <div class="studio-ruler__ticks-bottom"></div>
            <span class="studio-ruler__angle" id="ed-ruler-angle">0°</span>
            <button type="button" class="studio-ruler__rot" id="ed-ruler-rot" title="拖拽旋转标尺">${icon('barrel-roll')}</button>
          </div>

          <!-- 左侧 48px 悬浮收藏笔条 -->
          <nav class="ib-favbar ${this.settings.favBarCollapsed ? 'is-collapsed' : ''}" id="ed-favbar" aria-label="收藏笔条"></nav>

          <!-- 全屏纯净模式下的唯一可拖动悬浮工具箱 -->
          <div id="ed-floating-toolbox-host"></div>

          <!-- 工具样式 / 分享 / 插入 / 投屏 / 收藏速切 悬浮弹窗挂载点 -->
          <div id="ed-popover-host"></div>

          <!-- Apple Pencil Pro 轻捏 210px 环形工具盘 -->
          <div id="ed-radial-host"></div>

          <!-- AI 顶中快捷演示条 + 识别框/倒计时 + 右侧结果卡栈 -->
          <div id="ed-ai-mock-host"></div>
          <div id="ed-ai-capture-host" style="position:absolute;inset:0;pointer-events:none;z-index:20;"></div>
          <div class="studio-ai-stack" id="ed-ai-cards-host"></div>

          <!-- 右侧页面 / 图层管理抽屉 -->
          <div id="ed-drawer-host"></div>

          <!-- 左下角 Mac 笔/手分流测试切换 + 章节图层徽标（纸张模式精简为缩放控制） -->
          <div class="studio-bottom-dock" id="ed-bottom-dock">
            ${isHTMLOrPDF ? `
              <div class="ib-seg studio-mode-seg" role="group" aria-label="Mac 鼠标仿真分流">
                <button type="button" class="ib-seg__item ${this.settings.inputMode === 'pen' ? 'is-active' : ''}" data-input-mode="pen" title="鼠标模拟 Apple Pencil 直接书写">笔写</button>
                <button type="button" class="ib-seg__item ${this.settings.inputMode === 'web' ? 'is-active' : ''}" data-input-mode="web" title="鼠标模拟手指直接操作 HTML 课件（按住空格键临时切换）">网页操控</button>
              </div>
              <button type="button" class="studio-pill" id="ed-scene-pill" title="点击打开章节图层管理">
                <i class="studio-scene-dot ${this.noteData.globalBlackboardOn ? 'studio-scene-dot--blackboard' : ''}"></i>
                <span id="ed-scene-pill-text">${escapeHTML(this.noteData.globalBlackboardOn ? '全局黑板层' : (this.currentSceneTitle || '主画面'))}</span>
              </button>
            ` : `
              <div class="studio-pill">
                <button type="button" class="studio-mini-btn" id="ed-zoom-out" title="缩小">−</button>
                <span class="ib-num" id="ed-zoom-label" style="min-width:38px;text-align:center">100%</span>
                <button type="button" class="studio-mini-btn" id="ed-zoom-in" title="放大">+</button>
              </div>
            `}
          </div>

          <!-- 右下角页码指示器 -->
          <div class="studio-bottom-right">
            <span class="ib-page-indicator" id="ed-page-indicator">1 / 1</span>
          </div>

          <!-- 隐藏图片插入 file input -->
          <input type="file" id="ed-image-input" accept="image/*" style="display:none" />
        </div>
      </div>
    `;

    // 纸张笔记下将独立图/表层、手写层、DOM 层移入纸张元素内部，确保原生滚动与缩放精准对齐
    if (!isHTMLOrPDF) {
      const paperPage = this.hostEl.querySelector('#ed-paper-page');
      const standaloneLayer = this.hostEl.querySelector('#ed-standalone-layer');
      const inkHost = this.hostEl.querySelector('#ed-ink-host');
      const domLayer = this.hostEl.querySelector('#ed-dom-layer');
      paperPage.appendChild(standaloneLayer);
      paperPage.appendChild(inkHost);
      paperPage.appendChild(domLayer);
    }

    this.cacheRefs();
    this.bindToolbarEvents();
    this.bindCanvasPointerEvents();
    this.bindRulerEvents();
    this.renderFavoritesBar();
    this.applyInputModeVisual();
    this.syncStageMetrics();
    this.renderAll();

    window.addEventListener('message', this._onMessage);
    window.addEventListener('keydown', this._onKeyDown);
    window.addEventListener('keyup', this._onKeyUp);
    window.addEventListener('resize', this._onResize);
    document.addEventListener('pointerdown', this._onDocPointerDown);
    this.els.paperScroller?.addEventListener('scroll', this._onPaperScroll, { passive: true });

    // 注册当前存活编辑器会话监听器（R12：仅当前会话接收合并/落盘通知，销毁即解绑）
    setKeyActiveListener(`note_${this.note.id}`, {
      sessionId: this.sessionId,
      onCommitted: (rev) => {
        if (this.isDestroyed) return;
        if (typeof rev === 'number' && rev > this.loadedRev) {
          this.loadedRev = rev;
        }
      },
      onResolved: (payload) => {
        if (this.isDestroyed) return;
        this.applyMergedNoteData(payload);
      },
    });

    this.startLaserLoop();
    this.broadcastProjectionState();
  }

  cacheRefs() {
    const q = (sel) => this.hostEl.querySelector(sel);
    this.els = {
      editorRoot: q('#ib-editor-root'),
      toolbar: q('#ed-toolbar'),
      stage: q('#ed-stage'),
      paperScroller: q('#ed-paper-scroller'),
      paperPage: q('#ed-paper-page'),
      paperBgCanvas: q('#ed-paper-bg-canvas'),
      courseIframe: q('#ed-course-iframe'),
      standaloneLayer: q('#ed-standalone-layer'),
      standaloneWorld: q('#ed-standalone-world'),
      inkHost: q('#ed-ink-host'),
      inkCanvas: q('#ed-ink-canvas'),
      liveCanvas: q('#ed-live-canvas'),
      laserCanvas: q('#ed-laser-canvas'),
      domLayer: q('#ed-dom-layer'),
      worldLayer: q('#ed-world-layer'),
      favbar: q('#ed-favbar'),
      floatingToolboxHost: q('#ed-floating-toolbox-host'),
      popoverHost: q('#ed-popover-host'),
      radialHost: q('#ed-radial-host'),
      aiMockHost: q('#ed-ai-mock-host'),
      aiCaptureHost: q('#ed-ai-capture-host'),
      aiCardsHost: q('#ed-ai-cards-host'),
      drawerHost: q('#ed-drawer-host'),
      projFrame: q('#ed-proj-frame'),
      projTag: q('#ed-proj-tag'),
      projBadge: q('#ed-proj-badge'),
      ruler: q('#ed-ruler'),
      rulerAngle: q('#ed-ruler-angle'),
      rulerRot: q('#ed-ruler-rot'),
      undoBtn: q('#ed-undo-btn'),
      redoBtn: q('#ed-redo-btn'),
      docTitle: q('#ed-doc-title'),
      pageIndicator: q('#ed-page-indicator'),
      imageInput: q('#ed-image-input'),
    };
  }

  destroy() {
    if (this.isDestroyed) return;
    this.radialControls?.cancel();
    this.clearShapeEdit(false);
    if (this.hasLocalEdits) {
      this.flushNoteData();
    }
    this.isDestroyed = true;
    clearKeyActiveListener(`note_${this.note.id}`, this.sessionId);
    window.removeEventListener('message', this._onMessage);
    window.removeEventListener('keydown', this._onKeyDown);
    window.removeEventListener('keyup', this._onKeyUp);
    window.removeEventListener('resize', this._onResize);
    document.removeEventListener('pointerdown', this._onDocPointerDown);
    this.els.paperScroller?.removeEventListener('scroll', this._onPaperScroll);
    if (this.laserRafId) cancelAnimationFrame(this.laserRafId);
    if (this.snapTimer) clearTimeout(this.snapTimer);
    if (this.aiCluster.timerId) clearInterval(this.aiCluster.timerId);
    if (this.aiCardPlotController) {
      this.aiCardPlotController.destroy();
      this.aiCardPlotController = null;
    }
    for (const entry of this.standaloneEntries.values()) {
      entry.controller?.destroy();
    }
    this.standaloneEntries.clear();
  }

  // ---------- 尺寸与高分屏 Canvas 同步 ----------

  syncStageMetrics() {
    const stageRect = this.els.stage.getBoundingClientRect();
    this.stageWidth = Math.max(320, Math.round(stageRect.width));
    this.stageHeight = Math.max(240, Math.round(stageRect.height));

    const dpr = Math.min(2, window.devicePixelRatio || 1);

    // 激光笔层始终覆盖整个 stage
    this.els.laserCanvas.width = Math.round(this.stageWidth * dpr);
    this.els.laserCanvas.height = Math.round(this.stageHeight * dpr);
    this.els.laserCanvas.style.width = `${this.stageWidth}px`;
    this.els.laserCanvas.style.height = `${this.stageHeight}px`;

    if (this.noteData.docType === 'paper') {
      const page = this.getActiveLayer();
      const pw = Math.round((page.width || 880) * this.paperZoom);
      const ph = Math.round((page.height || 1220) * this.paperZoom);
      this.els.paperPage.style.width = `${pw}px`;
      this.els.paperPage.style.height = `${ph}px`;

      for (const cvs of [this.els.paperBgCanvas, this.els.inkCanvas, this.els.liveCanvas]) {
        cvs.width = Math.round(pw * dpr);
        cvs.height = Math.round(ph * dpr);
        cvs.style.width = `${pw}px`;
        cvs.style.height = `${ph}px`;
      }
      this.renderPaperBackground();
    } else {
      for (const cvs of [this.els.inkCanvas, this.els.liveCanvas]) {
        cvs.width = Math.round(this.stageWidth * dpr);
        cvs.height = Math.round(this.stageHeight * dpr);
        cvs.style.width = `${this.stageWidth}px`;
        cvs.style.height = `${this.stageHeight}px`;
      }
    }

    this.updateProjectionFrame();
    this.renderInk();
    this.renderDomOverlays();
  }

  handleResize() {
    this.syncStageMetrics();
    this.positionFavoritesBar();
    if (this.isFullscreen) {
      this.positionFloatingToolbox();
      if (this.openPopover) this.renderPopover();
    }
  }

  renderPaperBackground() {
    if (this.noteData.docType !== 'paper' || !this.els.paperBgCanvas) return;
    const page = this.getActiveLayer();
    const dpr = Math.min(2, window.devicePixelRatio || 1);
    const pw = (page.width || 880) * this.paperZoom;
    const ph = (page.height || 1220) * this.paperZoom;
    const ctx = this.els.paperBgCanvas.getContext('2d');
    ctx.setTransform(dpr * this.paperZoom, 0, 0, dpr * this.paperZoom, 0, 0);
    drawPaperBackground(ctx, page.width || 880, page.height || 1220, page.template || 'lined', page.paperColor || 'ivory');
  }

  // ---------- 坐标转换（屏幕坐标 <-> 文档内容锚定坐标） ----------

  getWorldTransform() {
    if (this.noteData.docType === 'paper') {
      return {
        scale: this.paperZoom,
        offsetX: 0,
        offsetY: 0,
        clipRect: null,
      };
    }
    if (this.noteData.globalBlackboardOn) {
      return { scale: 1, offsetX: 0, offsetY: 0, clipRect: null };
    }
    const vp = this.bridgeViewport;
    const hasContainerClip = !vp.isDocumentScroll && vp.containerRect && vp.containerRect.width > 40 && vp.containerRect.height > 40;
    return {
      scale: vp.zoom || 1,
      offsetX: vp.scrollX || 0,
      offsetY: vp.scrollY || 0,
      clipRect: hasContainerClip ? vp.containerRect : null,
    };
  }

  getScrollRegions() {
    if (this.noteData.docType === 'paper' || this.noteData.globalBlackboardOn) return [];
    return this.bridgeViewport.scrollRegions || [];
  }

  clientToWorld(clientX, clientY) {
    const rect = this.els.inkCanvas.getBoundingClientRect();
    const localX = clientX - rect.left;
    const localY = clientY - rect.top;
    const tr = this.getWorldTransform();
    return {
      x: localX / tr.scale + tr.offsetX,
      y: localY / tr.scale + tr.offsetY,
      localX,
      localY,
    };
  }

  clientToStage(clientX, clientY) {
    const stageRect = this.els.stage.getBoundingClientRect();
    return {
      x: clientX - stageRect.left,
      y: clientY - stageRect.top,
    };
  }

  stageToWorld(stageX, stageY) {
    const stageRect = this.els.stage.getBoundingClientRect();
    return this.clientToWorld(stageRect.left + stageX, stageRect.top + stageY);
  }

  isHoverPreviewEnabled() {
    return Boolean(this.settings.showHoverPreview) && this.settings.pencilGestures?.hover !== 'off';
  }

  isBarrelRollEnabled() {
    return this.settings.pencilGestures?.barrelRoll !== 'off';
  }

  worldToLocal(wx, wy) {
    const tr = this.getWorldTransform();
    return {
      x: (wx - tr.offsetX) * tr.scale,
      y: (wy - tr.offsetY) * tr.scale,
    };
  }

  // ---------- InkHTMLBridge.js 消息处理（滚动 + 章节自动切换） ----------

  _isLayerEmpty(layer) {
    if (!layer || typeof layer !== 'object') return true;
    return (
      (layer.strokes?.length || 0) === 0 &&
      (layer.tapes?.length || 0) === 0 &&
      (layer.textBoxes?.length || 0) === 0 &&
      (layer.pinnedCards?.length || 0) === 0
    );
  }

  /**
   * R4 + N14：旧版归一化章节键（如 explicit:q-1 对应标题 q/1）向无损百分号编码新键（explicit:q%2F1）的安全迁移与反向防错挂。
   * - 即使中间版本已经创建过空的目标层 explicit:q%2F1，只要目标层为空且旧层非空，仍无损迁入，绝不把旧批注丢给错误章节。
   * - 保留 sourceSceneIdentity 与 keyVersion=2，仅在存在明确旧版本证据且无 sourceSceneIdentity 时迁移。
   */
  _migrateLegacySceneLayerIfNeeded(nextWebKey, sceneTitle, rawSceneId = '', legacySceneKey = '') {
    if (!nextWebKey || !this.noteData?.layers) return;

    const moveLayer = (fromKey, toKey, resolvedIdentity) => {
      const src = this.noteData.layers[fromKey];
      if (!src || fromKey === toKey) return;
      src.id = toKey;
      src.key = toKey;
      src.keyVersion = 2;
      src.migratedFrom = fromKey;
      src.sourceSceneIdentity = resolvedIdentity || src.sourceSceneIdentity || src.title || nextWebKey;
      this.noteData.layers[toKey] = src;
      delete this.noteData.layers[fromKey];
      const idx = this.noteData.layerOrder.indexOf(fromKey);
      if (idx >= 0) {
        if (!this.noteData.layerOrder.includes(toKey)) {
          this.noteData.layerOrder.splice(idx, 1, toKey);
        } else {
          this.noteData.layerOrder.splice(idx, 1);
        }
      } else if (!this.noteData.layerOrder.includes(toKey)) {
        this.noteData.layerOrder.push(toKey);
      }
      if (this.undoStacks.has(fromKey) && !this.undoStacks.has(toKey)) {
        this.undoStacks.set(toKey, this.undoStacks.get(fromKey));
        this.undoStacks.delete(fromKey);
      }
      if (this.redoStacks.has(fromKey) && !this.redoStacks.has(toKey)) {
        this.redoStacks.set(toKey, this.redoStacks.get(fromKey));
        this.redoStacks.delete(fromKey);
      }
      if (this.noteData.activeSceneKey === fromKey) {
        this.noteData.activeSceneKey = toKey;
      }
    };

    // 情况 0：nav: / 页内子标签组合键（...__tab:...）首个子标签无损承接旧单层笔记（绝不覆盖已有新层内容）
    if (nextWebKey.startsWith('nav:') || nextWebKey.includes('__tab:')) {
      const rawLegacy = String(legacySceneKey || '').trim();
      if (rawLegacy && rawLegacy !== nextWebKey) {
        const legacyLayer = this.noteData.layers[rawLegacy];
        const targetLayer = this.noteData.layers[nextWebKey];
        if (legacyLayer && !this._isLayerEmpty(legacyLayer) && (!targetLayer || this._isLayerEmpty(targetLayer))) {
          moveLayer(rawLegacy, nextWebKey, rawSceneId || sceneTitle || nextWebKey);
          return;
        }
      }
    }

    let prefix = '';
    let decodedRaw = '';
    if (nextWebKey.startsWith('explicit:')) {
      prefix = 'explicit:';
      try { decodedRaw = decodeURIComponent(nextWebKey.slice(9)); } catch (_) { decodedRaw = nextWebKey.slice(9); }
    } else if (nextWebKey.startsWith('hash:')) {
      prefix = 'hash:';
      try { decodedRaw = decodeURIComponent(nextWebKey.slice(5)); } catch (_) { decodedRaw = nextWebKey.slice(5); }
    } else {
      return;
    }

    const legacySlug = computeLegacySceneSlug(decodedRaw);
    const legacyKey = legacySlug ? `${prefix}${legacySlug}` : '';

    const isLegacyCandidate = (layer) => (
      Boolean(layer) &&
      (!layer.keyVersion || layer.keyVersion < 2) &&
      !layer.sourceSceneIdentity
    );

    // 情况 1：打开含特殊符号的章节（如 q/1 -> explicit:q%2F1），若目标层不存在或为空，且存在非空旧归一化键 explicit:q-1，无损迁入！
    const targetLayer = this.noteData.layers[nextWebKey];
    if (
      legacyKey &&
      legacyKey !== nextWebKey &&
      (!targetLayer || this._isLayerEmpty(targetLayer)) &&
      this.noteData.layers[legacyKey]
    ) {
      const legacyLayer = this.noteData.layers[legacyKey];
      const lTitle = String(legacyLayer.title || '').trim();
      const rawCand = String(rawSceneId || '').trim();
      const curTitle = String(sceneTitle || '').trim();
      const matchesCurrent = Boolean(lTitle) && (
        lTitle === decodedRaw ||
        (rawCand && lTitle === rawCand) ||
        (curTitle && lTitle === curTitle)
      );
      if (isLegacyCandidate(legacyLayer) && !this._isLayerEmpty(legacyLayer) && matchesCurrent) {
        moveLayer(legacyKey, nextWebKey, rawCand || decodedRaw);
        return;
      }
    }

    // 情况 2（反向顺序保护）：用户先打开 q-1（explicit:q-1），而该旧键存有旧版非空记录且 title 明确是 q/1（不属于 q-1），
    // 先将该旧层安全归位到 explicit:q%2F1（即使该目标键已存在空壳也安全覆写），绝不把 q/1 的历史批注误挂给 q-1！
    const existingAtNext = this.noteData.layers[nextWebKey];
    if (isLegacyCandidate(existingAtNext) && !this._isLayerEmpty(existingAtNext)) {
      const existingTitle = String(existingAtNext.title || '').trim();
      const curTitle = String(sceneTitle || '').trim();
      const rawCand = String(rawSceneId || '').trim();
      if (
        existingTitle &&
        existingTitle !== decodedRaw &&
        existingTitle !== curTitle &&
        (!rawCand || existingTitle !== rawCand)
      ) {
        const expectedTargetKey = `${prefix}${encodeURIComponent(existingTitle)}`;
        if (
          expectedTargetKey !== nextWebKey &&
          computeLegacySceneSlug(existingTitle) === legacySlug &&
          this._isLayerEmpty(this.noteData.layers[expectedTargetKey])
        ) {
          moveLayer(nextWebKey, expectedTargetKey, existingTitle);
        }
      }
    }
  }

  handleWindowMessage(evt) {
    const data = evt.data;
    if (!data || data.source !== 'InkHTMLBridge') return;
    if (this.noteData.docType === 'paper') return;

    if (evt.source && evt.source !== this.els.courseIframe?.contentWindow) return;
    if (data.viewport) {
      const prevRegions = this.getScrollRegions();
      this.bridgeViewport = data.viewport;
      if (this.lasso.selectedIds.size && JSON.stringify(prevRegions) !== JSON.stringify(this.getScrollRegions())) {
        // 区域移动后旧选框可能覆盖已经滚出视野的笔迹。
        this.lasso.selectedIds.clear();
        this.lasso.bounds = null;
      }
    }

    const nextWebKey = data.sceneKey;
    if (nextWebKey) {
      const prevWebKey = this.currentWebSceneKey;
      const webActuallyChanged = prevWebKey !== null && prevWebKey !== nextWebKey;
      this.currentWebSceneKey = nextWebKey;

      // R4 + N14：仅在首次进入或切换章节时检查旧版归一化键及首子标签旧单层迁移（同章滚动/心跳绝不触发迁移）
      if (prevWebKey === null || webActuallyChanged) {
        this._migrateLegacySceneLayerIfNeeded(nextWebKey, data.sceneTitle, data.rawSceneId, data.legacySceneKey);
      }

      let decodedRaw = '';
      if (nextWebKey.startsWith('explicit:')) {
        try { decodedRaw = decodeURIComponent(nextWebKey.slice(9)); } catch (_) { decodedRaw = nextWebKey.slice(9); }
      } else if (nextWebKey.startsWith('hash:')) {
        try { decodedRaw = decodeURIComponent(nextWebKey.slice(5)); } catch (_) { decodedRaw = nextWebKey.slice(5); }
      }
      const resolvedIdentity = data.rawSceneId || decodedRaw || nextWebKey;

      // 确保网页真实章节条目登记在图层列表中（不打断手动草稿层）
      if (!this.noteData.layers[nextWebKey]) {
        const freshLayer = createEmptyLayer(nextWebKey, data.sceneTitle || nextWebKey);
        freshLayer.keyVersion = 2;
        freshLayer.sourceSceneIdentity = resolvedIdentity;
        this.noteData.layers[nextWebKey] = freshLayer;
        if (!this.noteData.layerOrder.includes(nextWebKey)) {
          this.noteData.layerOrder.push(nextWebKey);
        }
      } else {
        this.noteData.layers[nextWebKey].keyVersion = 2;
        if (!this.noteData.layers[nextWebKey].sourceSceneIdentity) {
          this.noteData.layers[nextWebKey].sourceSceneIdentity = resolvedIdentity;
        }
        if (data.sceneTitle) {
          this.noteData.layers[nextWebKey].title = data.sceneTitle;
        }
      }

      // 仅当未锁定手动草稿/历史层，或网页真正跳转到新章节时，才自动跟随切换书写目标（P2-10）
      // 同章内的 scroll / resize / heartbeat 绝不把手动草稿层切回正文！
      const shouldFollowWeb = !this.manualLayerKey || webActuallyChanged;
      if (shouldFollowWeb) {
        if (webActuallyChanged) {
          this.manualLayerKey = null;
        }
        if (nextWebKey !== this.noteData.activeSceneKey) {
          // 若初始占位图层 doc:default 尚无任何笔迹/胶带/卡片，则在收到真实首个 sceneKey 时自动清理
          const prevKey = this.noteData.activeSceneKey;
          if (prevKey === 'doc:default') {
            const defLayer = this.noteData.layers['doc:default'];
            const isEmpty = defLayer &&
              (defLayer.strokes?.length || 0) === 0 &&
              (defLayer.tapes?.length || 0) === 0 &&
              (defLayer.textBoxes?.length || 0) === 0 &&
              (defLayer.pinnedCards?.length || 0) === 0;
            if (isEmpty) {
              delete this.noteData.layers['doc:default'];
              this.noteData.layerOrder = this.noteData.layerOrder.filter((k) => k !== 'doc:default');
            }
          }
          this.noteData.activeSceneKey = nextWebKey;
          this.currentSceneTitle = data.sceneTitle || nextWebKey;
          this.clearLassoSelection();
          // 注意：被动接收网页章节事件不视为本地编辑，不触发 persistNoteData()（P1-02）
          this.updateScenePill();
          this.updatePageIndicator();
          this.updateUndoRedoButtons();
          if (this.pageDrawerOpen) this.renderPageDrawer();
        } else if (data.sceneTitle) {
          this.currentSceneTitle = data.sceneTitle;
          this.updateScenePill();
        }
      } else if (this.pageDrawerOpen) {
        this.renderPageDrawer();
      }
    }

    this.renderInk();
    this.renderDomOverlays();
    this.broadcastProjectionState();
  }

  updateScenePill() {
    const pillText = this.hostEl.querySelector('#ed-scene-pill-text');
    const dot = this.hostEl.querySelector('.studio-scene-dot');
    if (!pillText) return;
    if (this.noteData.globalBlackboardOn) {
      pillText.textContent = '全局悬浮黑板层';
      dot?.classList.add('studio-scene-dot--blackboard');
    } else {
      const layer = this.getActiveLayer();
      pillText.textContent = layer.title || this.noteData.activeSceneKey;
      dot?.classList.remove('studio-scene-dot--blackboard');
    }
  }

  // ---------- 主渲染（墨迹 + 胶带 + 实时层 + DOM 交互元素） ----------

  renderAll() {
    this.updateToolbarActiveStates();
    this.updateUndoRedoButtons();
    this.updatePageIndicator();
    this.updateProjectionFrame();
    this.renderInk();
    this.renderDomOverlays();
    this.renderAIMockBar();
    this.renderAICards();
    if (this.pageDrawerOpen) this.renderPageDrawer();
  }

  renderInk() {
    const canvas = this.els.inkCanvas;
    if (!canvas) return;
    const dpr = Math.min(2, window.devicePixelRatio || 1);
    const ctx = canvas.getContext('2d');
    const cssW = canvas.width / dpr;
    const cssH = canvas.height / dpr;
    ctx.setTransform(dpr, 0, 0, dpr, 0, 0);
    ctx.clearRect(0, 0, cssW, cssH);

    const layer = this.getActiveLayer();
    const tr = this.getWorldTransform();

    ctx.save();
    if (tr.clipRect) {
      ctx.beginPath();
      ctx.rect(tr.clipRect.x, tr.clipRect.y, tr.clipRect.width, tr.clipRect.height);
      ctx.clip();
    }
    ctx.scale(tr.scale, tr.scale);
    ctx.translate(-tr.offsetX, -tr.offsetY);

    // 1. 先绘制普通笔迹
    const barrelRollEnabled = this.isBarrelRollEnabled();
    const editing = this.shapeEdit;
    if (editing && (editing.layer !== layer || !layer.strokes.includes(editing.stroke))) this.clearShapeEdit(false);
    for (const stroke of layer.strokes || []) {
      const isSelected = this.lasso.selectedIds.has(stroke.id);
      const preview = this.shapeEdit?.stroke === stroke && this.shapeDrag?.preview;
      drawRegionItem(ctx, preview || stroke, this.getScrollRegions(), drawStroke, { selected: isSelected, barrelRollEnabled });
    }

    // 2. 绘制记忆胶带（覆盖在笔迹与课件上方）
    for (const tape of layer.tapes || []) {
      drawRegionItem(ctx, tape, this.getScrollRegions(), drawTape);
    }

    ctx.restore();
    if (editing) this.renderLiveOverlay();
  }

  renderLiveOverlay() {
    const canvas = this.els.liveCanvas;
    if (!canvas) return;
    const dpr = Math.min(2, window.devicePixelRatio || 1);
    const ctx = canvas.getContext('2d');
    const cssW = canvas.width / dpr;
    const cssH = canvas.height / dpr;
    ctx.setTransform(dpr, 0, 0, dpr, 0, 0);
    ctx.clearRect(0, 0, cssW, cssH);

    const tr = this.getWorldTransform();
    ctx.save();
    if (tr.clipRect) {
      ctx.beginPath();
      ctx.rect(tr.clipRect.x, tr.clipRect.y, tr.clipRect.width, tr.clipRect.height);
      ctx.clip();
    }
    ctx.scale(tr.scale, tr.scale);
    ctx.translate(-tr.offsetX, -tr.offsetY);

    if (this.activeStroke) {
      drawRegionItem(ctx, this.activeStroke, this.getScrollRegions(), drawStroke, { barrelRollEnabled: this.isBarrelRollEnabled() });
    }
    if (this.activeTapeDraft) {
      drawRegionItem(ctx, this.activeTapeDraft, this.getScrollRegions(), drawTape, { hovered: true });
    }
    if (this.shapeEdit) {
      drawRegionItem(ctx, this.shapeEdit.stroke, this.getScrollRegions(), drawShapeHandles, {
        geometry: this.shapeDrag?.geometry || this.shapeEdit.geometry,
        active: this.shapeDrag?.index, scale: tr.scale,
      });
    }
    if (this.lasso.drawingPoints.length > 1) {
      ctx.save();
      ctx.strokeStyle = this.aiEnabled ? '#12B8D6' : '#1E78FF';
      ctx.fillStyle = this.aiEnabled ? 'rgba(18, 184, 214, 0.08)' : 'rgba(30, 120, 255, 0.08)';
      ctx.lineWidth = 1.6;
      ctx.setLineDash([6, 4]);
      ctx.beginPath();
      ctx.moveTo(this.lasso.drawingPoints[0].x, this.lasso.drawingPoints[0].y);
      for (let i = 1; i < this.lasso.drawingPoints.length; i++) {
        ctx.lineTo(this.lasso.drawingPoints[i].x, this.lasso.drawingPoints[i].y);
      }
      ctx.closePath();
      ctx.fill();
      ctx.stroke();
      ctx.restore();
    }
    ctx.restore();

    // 笔尖悬停 / 橡皮圆圈预览（同时联动书写设置与 Apple Pencil 悬停预览映射）
    if (!this.shapeEdit && this.hoverPoint && this.isHoverPreviewEnabled() && !this.isWebPassthrough()) {
      ctx.save();
      if (this.tool === 'eraser') {
        const r = this.toolStyles.eraser.radius;
        ctx.strokeStyle = '#5A5E66';
        ctx.fillStyle = 'rgba(255,255,255,0.28)';
        ctx.lineWidth = 1.2;
        ctx.beginPath();
        ctx.arc(this.hoverPoint.localX, this.hoverPoint.localY, r, 0, Math.PI * 2);
        ctx.fill();
        ctx.stroke();
      } else if (this.tool === 'pen' || this.tool === 'pencil' || this.tool === 'highlighter') {
        const st = this.toolStyles[this.tool];
        const r = Math.max(2.5, Math.min(20, st.width * 0.5));
        ctx.strokeStyle = st.color;
        ctx.fillStyle = st.color;
        ctx.globalAlpha = 0.22;
        ctx.beginPath();
        ctx.arc(this.hoverPoint.localX, this.hoverPoint.localY, r, 0, Math.PI * 2);
        ctx.fill();
        ctx.globalAlpha = 0.8;
        ctx.lineWidth = 1.1;
        ctx.stroke();
      }
      ctx.restore();
    }
  }

  renderDomOverlays() {
    const world = this.els.worldLayer;
    if (!world) return;
    const standaloneWorld = this.els.standaloneWorld;
    const layer = this.getActiveLayer();
    const tr = this.getWorldTransform();

    const transformCss = `scale(${tr.scale}) translate(${-tr.offsetX}px, ${-tr.offsetY}px)`;
    world.style.transform = transformCss;
    world.innerHTML = '';
    if (standaloneWorld) {
      // 严禁 standaloneWorld.innerHTML = '' 全量重建！仅更新世界变换并按 card.id Keyed 复用 DOM 与绘图控制器
      standaloneWorld.style.transform = transformCss;
      const activeStandaloneIds = new Set(
        (layer.pinnedCards || []).filter((c) => c && c.displayMode === 'standalone').map((c) => c.id)
      );
      for (const [oldId, entry] of this.standaloneEntries.entries()) {
        if (!activeStandaloneIds.has(oldId)) {
          entry.controller?.destroy();
          entry.visualEl?.remove();
          this.standaloneEntries.delete(oldId);
        }
      }
    }

    // 1. 文本框
    for (const tb of layer.textBoxes || []) {
      const el = document.createElement('div');
      const isSelected = tb.id === this.selectedTextId;
      el.className = `studio-textbox ${isSelected ? 'is-selected' : ''}`;
      positionRegionOverlay(el, tb, this.getScrollRegions());
      el.style.fontSize = `${tb.fontSize || 18}px`;
      el.style.color = tb.color || 'var(--ib-text-primary)';
      el.dataset.tbId = tb.id;

      const hasMathToken = /(\$[^$]+\$|\\\[|\\\(|\\[a-zA-Z]+|\^|\/)/.test(tb.text || '');
      el.innerHTML = `
        <div class="studio-textbox__toolbar">
          <button type="button" class="studio-mini-btn" data-tb-edit="${tb.id}" title="编辑文本">${icon('text')}</button>
          <button type="button" class="studio-mini-btn" data-tb-smaller="${tb.id}" title="缩小字号">A-</button>
          <button type="button" class="studio-mini-btn" data-tb-larger="${tb.id}" title="放大字号">A+</button>
          <button type="button" class="studio-mini-btn" data-tb-del="${tb.id}" title="删除" style="color:var(--ib-danger)">${icon('trash')}</button>
        </div>
        ${tb.editing ? `
          <div class="studio-textbox__editor" contenteditable="true" spellcheck="false">${escapeHTML(tb.text || '')}</div>
        ` : `
          <div class="studio-textbox__rendered">${hasMathToken ? formatRichMathText(tb.text || '') : escapeHTML(tb.text || '双击输入文字或 $LaTeX$')}</div>
        `}
      `;

      // 拖拽移动文本框
      el.addEventListener('pointerdown', (e) => {
        if (e.target.closest('button') || e.target.closest('.studio-textbox__editor')) return;
        e.stopPropagation();
        this.selectedTextId = tb.id;
        this.selectedPinnedId = null;
        this.renderDomOverlays();

        const startPt = this.clientToWorld(e.clientX, e.clientY);
        const pos = itemPlacement(tb, this.getScrollRegions());
        const origX = tb.x + pos.dx;
        const origY = tb.y + pos.dy;
        let moved = false;

        const onMove = (me) => {
          const cur = this.clientToWorld(me.clientX, me.clientY);
          const dx = cur.x - startPt.x;
          const dy = cur.y - startPt.y;
          if (Math.hypot(dx, dy) > 2) moved = true;
          tb.x = origX + dx;
          tb.y = origY + dy;
          anchorItem(tb, this.getScrollRegions());
          const liveEl = world.querySelector(`[data-tb-id="${tb.id}"]`);
          if (liveEl) {
            positionRegionOverlay(liveEl, tb, this.getScrollRegions());
          }
        };
        const onUp = () => {
          window.removeEventListener('pointermove', onMove);
          window.removeEventListener('pointerup', onUp);
          if (moved) {
            this.persistNoteData();
            this.broadcastProjectionState();
          }
        };
        window.addEventListener('pointermove', onMove);
        window.addEventListener('pointerup', onUp);
      });

      el.addEventListener('dblclick', (e) => {
        e.stopPropagation();
        tb.editing = true;
        this.selectedTextId = tb.id;
        this.renderDomOverlays();
        const ed = world.querySelector(`[data-tb-id="${tb.id}"] .studio-textbox__editor`);
        if (ed) {
          ed.focus();
          document.execCommand?.('selectAll', false, null);
        }
      });

      const editorEl = el.querySelector('.studio-textbox__editor');
      if (editorEl) {
        editorEl.addEventListener('blur', () => {
          tb.text = editorEl.innerText.trim();
          tb.editing = false;
          if (!tb.text) {
            layer.textBoxes = layer.textBoxes.filter((item) => item.id !== tb.id);
          }
          this.persistNoteData();
          this.renderDomOverlays();
          this.broadcastProjectionState();
        });
        editorEl.addEventListener('keydown', (ke) => {
          ke.stopPropagation();
          if (ke.key === 'Escape') editorEl.blur();
        });
      }

      el.querySelector(`[data-tb-edit="${tb.id}"]`)?.addEventListener('click', (e) => {
        e.stopPropagation();
        tb.editing = true;
        this.renderDomOverlays();
        world.querySelector(`[data-tb-id="${tb.id}"] .studio-textbox__editor`)?.focus();
      });
      el.querySelector(`[data-tb-smaller="${tb.id}"]`)?.addEventListener('click', (e) => {
        e.stopPropagation();
        tb.fontSize = Math.max(12, (tb.fontSize || 18) - 2);
        this.persistNoteData();
        this.renderDomOverlays();
      });
      el.querySelector(`[data-tb-larger="${tb.id}"]`)?.addEventListener('click', (e) => {
        e.stopPropagation();
        tb.fontSize = Math.min(48, (tb.fontSize || 18) + 2);
        this.persistNoteData();
        this.renderDomOverlays();
      });
      el.querySelector(`[data-tb-del="${tb.id}"]`)?.addEventListener('click', (e) => {
        e.stopPropagation();
        this.pushUndoSnapshot();
        layer.textBoxes = layer.textBoxes.filter((item) => item.id !== tb.id);
        this.selectedTextId = null;
        this.persistNoteData();
        this.renderDomOverlays();
        this.broadcastProjectionState();
      });

      world.appendChild(el);
    }

    // 2. 已贴入画布的 AI 结果卡、独立纯净图/表与插入图片
    for (const card of layer.pinnedCards || []) {
      const isSelected = card.id === this.selectedPinnedId;

      // 独立纯净图/表/公式/演练题模式（Keyed DOM 复用）：
      // 内容渲染于手写层下方 #ed-standalone-world（z-index: 5），仅轻量悬停微胶囊与底部叠层调参抽屉位于 #ed-world-layer（z-index: 7），
      // 拖拽缩放零清空零白屏，默认锁定坐标系确保用户直接在图像上方手写批注！
      if (card.displayMode === 'standalone' && standaloneWorld) {
        const isFormula = card.assetKind === 'formulaBlock';
        const isPractice = card.assetKind === 'practiceCard';
        const isTable = card.assetKind === 'table' || Boolean(card.table);
        const cardTheme = card.aiTheme === 'dark' ? 'dark' : 'light';
        const w = card.width || (isFormula ? 280 : isPractice ? 380 : 380);
        const h = card.height || (isFormula ? 86 : isPractice ? 186 : 240);
        const specSig = JSON.stringify({
          aiTheme: cardTheme,
          assetKind: card.assetKind || '',
          formulaLatex: card.formulaLatex || '',
          showHint: Boolean(card.showHint),
          showAnswer: Boolean(card.showAnswer),
          hasPlot: Boolean(card.plotSpec),
          plotTitle: card.plotSpec?.title || '',
          tableId: card.table?.id || card.table?.title || '',
          practiceId: card.practiceItem?.id || '',
        });

        let entry = this.standaloneEntries.get(card.id);
        if (!entry || entry.specSig !== specSig) {
          const prevUi = entry
            ? { drawerOpen: entry.drawerOpen, locked: entry.locked, collapsed: entry.collapsed }
            : { drawerOpen: false, locked: true, collapsed: Boolean(card.collapsed) };
          if (entry) {
            entry.controller?.destroy();
            entry.visualEl?.remove();
          }

          const visualEl = document.createElement('div');
          visualEl.className = `studio-standalone-visual ${isFormula ? 'is-formula' : ''} ${prevUi.collapsed ? 'is-collapsed' : ''}`;
          visualEl.dataset.aiTheme = cardTheme;
          positionRegionOverlay(visualEl, card, this.getScrollRegions());
          visualEl.style.width = `${w}px`;
          visualEl.style.height = `${h}px`;
          visualEl.dataset.standaloneVisualId = card.id;

          let controller = null;
          if (isFormula && card.formulaLatex) {
            visualEl.innerHTML = renderFormulaBlockHTML(card.formulaLatex);
          } else if (isPractice && card.practiceItem) {
            visualEl.innerHTML = renderPracticeItemHTML(card.practiceItem, {
              showHint: Boolean(card.showHint),
              showAnswer: Boolean(card.showAnswer),
              compact: true,
              hideToggles: true,
            });
          } else if (card.plotSpec) {
            visualEl.innerHTML = '<div class="studio-ai-plot-host studio-pinned-plot"></div>';
            const plotHost = visualEl.querySelector('.studio-pinned-plot');
            controller = renderPlotIntoElement(plotHost, card.plotSpec, {
              width: Math.max(160, w - 18),
              height: Math.max(110, h - 18),
              theme: cardTheme,
              locked: prevUi.locked,
              showInlineControls: false,
              showWatermark: true,
              initialValues: card.parameterValues || null,
              onParamChange: (vals) => {
                card.parameterValues = { ...vals };
                this.persistNoteData();
                this.broadcastProjectionState();
              },
              onSvgUpdated: (svg) => {
                if (svg) this.cacheSvgElementImage(card.id, svg);
              },
            });
          } else if (card.table) {
            visualEl.innerHTML = this._renderMathTableHTML(card.table);
          }

          standaloneWorld.appendChild(visualEl);
          entry = {
            id: card.id,
            visualEl,
            controller,
            specSig,
            drawerOpen: prevUi.drawerOpen,
            locked: prevUi.locked,
            collapsed: prevUi.collapsed,
          };
          this.standaloneEntries.set(card.id, entry);
        } else {
          // 零重建原地同步位置、尺寸、折叠态与外部参数变更
          entry.visualEl.dataset.aiTheme = cardTheme;
          positionRegionOverlay(entry.visualEl, card, this.getScrollRegions());
          entry.visualEl.style.width = `${w}px`;
          entry.visualEl.style.height = `${h}px`;
          entry.visualEl.classList.toggle('is-collapsed', Boolean(entry.collapsed));
          if (card.parameterValues && entry.controller) {
            entry.controller.setValues(card.parameterValues, { notify: false });
          }
        }

        const visualEl = entry.visualEl;
        const plotSpecResolved = entry.controller?.getSpec?.() || card.plotSpec;
        const activeParamsCount = entry.controller?.getActiveParams?.().length || 0;
        const hasParams = Boolean(entry.controller && (activeParamsCount > 0 || (plotSpecResolved?.parameters?.length || 0) > 0 || (plotSpecResolved?.curves || []).some((c) => c?.parameters?.length > 0)));
        const hasCurves = Boolean(plotSpecResolved?.curves?.length && entry.controller);
        const topDragH = isFormula ? 26 : (isTable || isPractice) ? 34 : 28;

        const frameEl = document.createElement('div');
        frameEl.className = [
          'studio-standalone-frame',
          isSelected ? 'is-selected' : '',
          hasCurves && !entry.locked ? 'is-unlocked' : '',
          isFormula ? 'is-formula' : '',
          entry.collapsed ? 'is-collapsed' : '',
          w < 280 ? 'is-narrow' : '',
        ].filter(Boolean).join(' ');
        frameEl.dataset.aiTheme = cardTheme;
        positionRegionOverlay(frameEl, card, this.getScrollRegions());
        frameEl.style.width = `${w}px`;
        frameEl.style.height = `${h}px`;
        frameEl.dataset.pinId = card.id;
        frameEl.dataset.displayMode = 'standalone';
        frameEl.dataset.assetKind = card.assetKind || '';

        frameEl.innerHTML = `
          ${!entry.collapsed ? `<div class="studio-standalone-topdrag" data-pin-topdrag="${card.id}" style="height:${topDragH}px" title="按住顶部任意区域拖动位置"></div>` : ''}
          <div class="studio-standalone-controls" data-pin-controls="${card.id}">
            <span class="studio-standalone-grip" data-pin-drag="${card.id}" title="按住顶部任意区域拖动位置">${icon('drag-handle')}<span>${escapeHTML(card.title || (isFormula ? '印刷公式' : isPractice ? '变式演练' : card.table ? '数学表格' : '纯净图像'))}</span></span>
            ${hasParams ? `<button type="button" class="studio-standalone-ctrl-btn ${entry.drawerOpen ? 'is-active' : ''}" data-pin-params="${card.id}" title="展开/收起底部参数滑块抽屉（不改变图幅）">${icon('sliders')}<span>调参</span></button>` : ''}
            ${hasCurves ? `<button type="button" class="studio-standalone-ctrl-btn ${!entry.locked ? 'is-active' : ''}" data-pin-lock="${card.id}" title="${entry.locked ? '已锁定坐标系（防误触，可直接手写）；点击解锁查看曲线探针' : '已解锁探针交互；点击锁回防误触'}">${icon(entry.locked ? 'lock' : 'unlock')}</button>` : ''}
            ${isPractice && card.practiceItem?.hint ? `<button type="button" class="studio-standalone-ctrl-btn ${card.showHint ? 'is-active' : ''}" data-sp-hint="${card.id}">${card.showHint ? '收提示' : '提示'}</button>` : ''}
            ${isPractice ? `<button type="button" class="studio-standalone-ctrl-btn ${card.showAnswer ? 'is-active' : ''}" data-sp-ans="${card.id}">${card.showAnswer ? '盖答案' : '揭晓答案'}</button>` : ''}
            <button type="button" class="studio-standalone-ctrl-btn" data-pin-collapse="${card.id}" title="${entry.collapsed ? '展开' : '折叠'}">${icon(entry.collapsed ? 'chevron-right' : 'chevron-down')}</button>
            <button type="button" class="studio-mini-btn" data-pin-del="${card.id}" title="移除">${icon('close')}</button>
          </div>
          ${hasCurves && !entry.locked && !entry.collapsed ? `<div class="studio-standalone-probe-proxy" data-pin-probe="${card.id}" title="移动光标沿曲线读取实时坐标"></div>` : ''}
          ${hasParams && entry.drawerOpen && !entry.collapsed ? `<div class="studio-standalone-drawer" data-pin-drawer="${card.id}"></div>` : ''}
          <div class="studio-pinned-card__resize" data-pin-resize="${card.id}" title="拖拽缩放尺寸"></div>
        `;

        // 独立贴页解锁态下的轻量曲线探针穿透代理
        const probeProxy = frameEl.querySelector('[data-pin-probe]');
        if (probeProxy && entry.controller) {
          const stageTarget = visualEl.querySelector('.ib-plot-stage');
          if (stageTarget) {
            probeProxy.addEventListener('pointermove', (pe) => {
              stageTarget.dispatchEvent(new PointerEvent('pointermove', { clientX: pe.clientX, clientY: pe.clientY, bubbles: false }));
            });
            probeProxy.addEventListener('pointerleave', () => {
              stageTarget.dispatchEvent(new PointerEvent('pointerleave', { bubbles: false }));
            });
          }
        }

        // 挂载底部半透明叠层调参抽屉（不改变图表容器宽高，确保上方手写 P2 零位移）
        const drawerEl = frameEl.querySelector('[data-pin-drawer]');
        if (drawerEl && entry.controller) {
          this._mountStandaloneParamDrawer(drawerEl, card, entry);
        }

        // 微胶囊操作事件
        frameEl.querySelector(`[data-pin-params="${card.id}"]`)?.addEventListener('click', (e) => {
          e.stopPropagation();
          entry.drawerOpen = !entry.drawerOpen;
          if (entry.drawerOpen) entry.collapsed = false;
          this.renderDomOverlays();
        });
        frameEl.querySelector(`[data-pin-lock="${card.id}"]`)?.addEventListener('click', (e) => {
          e.stopPropagation();
          entry.locked = !entry.locked;
          entry.controller?.setLocked(entry.locked);
          this.renderDomOverlays();
          this.cb.showToast(entry.locked ? '已锁定坐标系，可直接在其上方手写批注' : '已解锁曲线探针，移动光标可实时读点');
        });
        frameEl.querySelector(`[data-pin-collapse="${card.id}"]`)?.addEventListener('click', (e) => {
          e.stopPropagation();
          entry.collapsed = !entry.collapsed;
          card.collapsed = entry.collapsed;
          visualEl.classList.toggle('is-collapsed', entry.collapsed);
          this.renderDomOverlays();
        });
        frameEl.querySelector(`[data-sp-hint="${card.id}"]`)?.addEventListener('click', (e) => {
          e.stopPropagation();
          card.showHint = !card.showHint;
          this.persistNoteData();
          this.renderDomOverlays();
          this.broadcastProjectionState();
        });
        frameEl.querySelector(`[data-sp-ans="${card.id}"]`)?.addEventListener('click', (e) => {
          e.stopPropagation();
          card.showAnswer = !card.showAnswer;
          this.persistNoteData();
          this.renderDomOverlays();
          this.broadcastProjectionState();
        });

        // 按住卡片顶部全宽热区或顶部操作栏任意非按钮区域均可直接拖移位置
        const startStandaloneDrag = (e) => {
          if (e.target.closest('button')) return;
          e.stopPropagation();
          this.selectedPinnedId = card.id;
          this.selectedTextId = null;
          frameEl.classList.add('is-selected', 'is-dragging');
          const startPt = this.clientToWorld(e.clientX, e.clientY);
          const pos = itemPlacement(card, this.getScrollRegions());
          const ox = card.x + pos.dx;
          const oy = card.y + pos.dy;
          const onMove = (me) => {
            const cur = this.clientToWorld(me.clientX, me.clientY);
            card.x = Math.round(ox + (cur.x - startPt.x));
            card.y = Math.round(oy + (cur.y - startPt.y));
            anchorItem(card, this.getScrollRegions());
            positionRegionOverlay(visualEl, card, this.getScrollRegions());
            positionRegionOverlay(frameEl, card, this.getScrollRegions());
          };
          const onUp = () => {
            frameEl.classList.remove('is-dragging');
            window.removeEventListener('pointermove', onMove);
            window.removeEventListener('pointerup', onUp);
            this.persistNoteData();
            this.broadcastProjectionState();
          };
          window.addEventListener('pointermove', onMove);
          window.addEventListener('pointerup', onUp);
        };
        frameEl.querySelector('[data-pin-topdrag]')?.addEventListener('pointerdown', startStandaloneDrag);
        frameEl.querySelector('[data-pin-controls]')?.addEventListener('pointerdown', startStandaloneDrag);

        // 零白屏 60fps 矢量缩放：拖拽期仅靠 <svg viewBox> 平滑缩放，松手仅对当前单卡原地 chart.build() 重算刻度
        const resizer = frameEl.querySelector('[data-pin-resize]');
        resizer?.addEventListener('pointerdown', (e) => {
          e.stopPropagation();
          this.selectedPinnedId = card.id;
          const startPt = this.clientToWorld(e.clientX, e.clientY);
          const ow = card.width || w;
          const oh = card.height || h;
          const onMove = (me) => {
            const cur = this.clientToWorld(me.clientX, me.clientY);
            card.width = Math.max(160, Math.round(ow + (cur.x - startPt.x)));
            card.height = Math.max(isFormula ? 52 : 110, Math.round(oh + (cur.y - startPt.y)));
            visualEl.style.width = `${card.width}px`;
            visualEl.style.height = `${card.height}px`;
            frameEl.style.width = `${card.width}px`;
            frameEl.style.height = `${card.height}px`;
            frameEl.classList.toggle('is-narrow', card.width < 280);
          };
          const onUp = () => {
            window.removeEventListener('pointermove', onMove);
            window.removeEventListener('pointerup', onUp);
            entry.controller?.resize(Math.max(160, card.width - 18), Math.max(110, card.height - 18));
            this.persistNoteData();
            this.broadcastProjectionState();
          };
          window.addEventListener('pointermove', onMove);
          window.addEventListener('pointerup', onUp);
        });

        frameEl.querySelector(`[data-pin-del="${card.id}"]`)?.addEventListener('click', (e) => {
          e.stopPropagation();
          this.pushUndoSnapshot();
          layer.pinnedCards = layer.pinnedCards.filter((c) => c.id !== card.id);
          entry.controller?.destroy();
          entry.visualEl?.remove();
          this.standaloneEntries.delete(card.id);
          this.svgPlotCache.delete(card.id);
          this.persistNoteData();
          this.renderDomOverlays();
          this.broadcastProjectionState();
        });

        world.appendChild(frameEl);
        continue;
      }

      const fullCardTheme = card.kind === 'image' ? null : (card.aiTheme === 'dark' ? 'dark' : 'light');
      const el = document.createElement('div');
      el.className = `studio-pinned-card ${isSelected ? 'is-selected' : ''}`;
      if (fullCardTheme) el.dataset.aiTheme = fullCardTheme;
      positionRegionOverlay(el, card, this.getScrollRegions());
      el.style.width = `${card.width || 336}px`;
      if (card.height) el.style.height = `${card.height}px`;
      el.dataset.pinId = card.id;

      let bodyHTML = '';
      if (card.kind === 'image' && card.dataUrl) {
        this.preloadImageDataUrl(card.dataUrl);
        bodyHTML = `<img class="studio-pinned-img" src="${card.dataUrl}" alt="${escapeHTML(card.title || '插入图片')}" />`;
      } else if (card.result) {
        bodyHTML = this.buildCompactAICardBodyHTML(card.result);
      }

      el.innerHTML = `
        <div class="studio-pinned-card__head">
          <span class="ib-ai-badge" style="width:18px;height:18px;border-radius:5px">${icon(card.kind === 'image' ? 'insert' : 'ai-spark')}</span>
          <span style="flex:1;overflow:hidden;text-overflow:ellipsis;white-space:nowrap">${escapeHTML(card.title || '已贴入卡片')}</span>
          <button type="button" class="studio-mini-btn" data-pin-del="${card.id}" title="移除">${icon('close')}</button>
        </div>
        <div class="studio-pinned-card__body">${bodyHTML}</div>
        <div class="studio-pinned-card__resize" data-pin-resize="${card.id}"></div>
      `;

      // 渲染贴入卡片中的函数图（继承已调参数与墨迹明暗主题，并预光栅化 SVG 供 PNG 导出）
      const plotHost = el.querySelector('.studio-pinned-plot');
      if (plotHost && card.result?.plotSpec) {
        renderPlotIntoElement(plotHost, card.result.plotSpec, {
          width: Math.max(220, (card.width || 360) - 44),
          height: 176,
          theme: fullCardTheme || 'light',
          locked: true,
          showInlineControls: false,
          showWatermark: true,
          initialValues: card.parameterValues || null,
          onSvgUpdated: (svg) => {
            if (svg) this.cacheSvgElementImage(card.id, svg);
          },
        });
      }

      // 按住顶栏任意非按钮区域均可拖拽移动卡片
      const head = el.querySelector('.studio-pinned-card__head');
      head.addEventListener('pointerdown', (e) => {
        if (e.target.closest('button')) return;
        e.stopPropagation();
        this.selectedPinnedId = card.id;
        this.selectedTextId = null;
        el.classList.add('is-dragging');
        const startPt = this.clientToWorld(e.clientX, e.clientY);
        const pos = itemPlacement(card, this.getScrollRegions());
        const ox = card.x + pos.dx;
        const oy = card.y + pos.dy;
        const onMove = (me) => {
          const cur = this.clientToWorld(me.clientX, me.clientY);
          card.x = ox + (cur.x - startPt.x);
          card.y = oy + (cur.y - startPt.y);
          anchorItem(card, this.getScrollRegions());
          positionRegionOverlay(el, card, this.getScrollRegions());
        };
        const onUp = () => {
          el.classList.remove('is-dragging');
          window.removeEventListener('pointermove', onMove);
          window.removeEventListener('pointerup', onUp);
          this.persistNoteData();
          this.broadcastProjectionState();
        };
        window.addEventListener('pointermove', onMove);
        window.addEventListener('pointerup', onUp);
      });

      // 拖拽右下角缩放卡片
      const resizer = el.querySelector('[data-pin-resize]');
      resizer.addEventListener('pointerdown', (e) => {
        e.stopPropagation();
        const startPt = this.clientToWorld(e.clientX, e.clientY);
        const ow = card.width || el.offsetWidth || 336;
        const oh = card.height || el.offsetHeight || 220;
        const onMove = (me) => {
          const cur = this.clientToWorld(me.clientX, me.clientY);
          card.width = Math.max(220, Math.round(ow + (cur.x - startPt.x)));
          card.height = Math.max(120, Math.round(oh + (cur.y - startPt.y)));
          el.style.width = `${card.width}px`;
          el.style.height = `${card.height}px`;
        };
        const onUp = () => {
          window.removeEventListener('pointermove', onMove);
          window.removeEventListener('pointerup', onUp);
          this.persistNoteData();
          this.renderDomOverlays();
          this.broadcastProjectionState();
        };
        window.addEventListener('pointermove', onMove);
        window.addEventListener('pointerup', onUp);
      });

      el.querySelector(`[data-pin-del="${card.id}"]`)?.addEventListener('click', (e) => {
        e.stopPropagation();
        this.pushUndoSnapshot();
        layer.pinnedCards = layer.pinnedCards.filter((c) => c.id !== card.id);
        this.persistNoteData();
        this.renderDomOverlays();
        this.broadcastProjectionState();
      });

      world.appendChild(el);
    }

    // 3. 套索选框与手柄
    if (this.lasso.selectedIds.size > 0 && this.lasso.bounds) {
      const b = this.lasso.bounds;
      const box = document.createElement('div');
      box.className = 'studio-lasso-box';
      box.style.left = `${b.x}px`;
      box.style.top = `${b.y}px`;
      box.style.width = `${b.width}px`;
      box.style.height = `${b.height}px`;
      box.innerHTML = `
        <span class="studio-lasso-handle studio-lasso-handle--nw" data-lh="nw"></span>
        <span class="studio-lasso-handle studio-lasso-handle--ne" data-lh="ne"></span>
        <span class="studio-lasso-handle studio-lasso-handle--sw" data-lh="sw"></span>
        <span class="studio-lasso-handle studio-lasso-handle--se" data-lh="se"></span>
        <div class="studio-lasso-menu">
          ${['#1C1E22', '#1E4FB8', '#E0453A', '#2E9E62', '#8A4FD8'].map(
            (c) => `<button type="button" class="studio-lasso-swatch" style="--c:${c}" data-lasso-color="${c}" title="变色"></button>`
          ).join('')}
          <span class="ib-tsep" style="height:14px;margin:0 2px"></span>
          <button type="button" class="ib-btn ib-btn--sm ib-btn--ghost" data-lasso-op="dup" style="height:24px;padding:0 6px">复制</button>
          <button type="button" class="ib-btn ib-btn--sm ib-btn--ghost" data-lasso-op="typeset" style="height:24px;padding:0 6px;color:var(--ib-ai-cyan)">转公式</button>
          <button type="button" class="ib-btn ib-btn--sm ib-btn--ghost" data-lasso-op="ai" style="height:24px;padding:0 6px;color:var(--ib-accent)">AI 识别</button>
          <button type="button" class="ib-btn ib-btn--sm ib-btn--ghost" data-lasso-op="del" style="height:24px;padding:0 6px;color:var(--ib-danger)">删除</button>
        </div>
      `;

      this.bindLassoBoxEvents(box);
      world.appendChild(box);

      // 防贴边裁切：选区贴顶时自动将套索操作条翻至选区下方，并按舞台左右边界 clamp 水平位置
      const menuEl = box.querySelector('.studio-lasso-menu');
      if (menuEl) {
        const topLocal = this.worldToLocal(b.x, b.y);
        const topMargin = this.aiEnabled ? 56 : 52;
        if (topLocal.y < topMargin || b.y < 52) {
          menuEl.classList.add('is-below');
        }
        const domRect = this.els.domLayer?.getBoundingClientRect();
        const boxRect = box.getBoundingClientRect();
        const menuW = menuEl.offsetWidth || 340;
        if (domRect && domRect.width > 0 && boxRect.width >= 0) {
          const centerX = boxRect.left + boxRect.width * 0.5;
          const minCenter = domRect.left + menuW * 0.5 + 8;
          const maxCenter = domRect.right - menuW * 0.5 - 8;
          const clampedCenter = Math.max(minCenter, Math.min(maxCenter, centerX));
          const shiftPx = (clampedCenter - centerX) / Math.max(0.1, tr.scale || 1);
          if (Math.abs(shiftPx) > 0.5) {
            menuEl.style.transform = `translateX(calc(-50% + ${Math.round(shiftPx)}px))`;
          }
        }
      }
    }
  }

  _mountStandaloneParamDrawer(drawerEl, card, entry) {
    const ctrl = entry.controller;
    const spec = ctrl.getSpec();
    const isMultiCurve = Boolean(ctrl.isMultiCurve?.() && spec?.curves?.length > 1);
    const hasCurves = Boolean(spec?.curves?.length > 0);
    const initialParams = ctrl.getActiveParams?.() || spec?.parameters || [];
    if (initialParams.length === 0 && !isMultiCurve) return;

    const chipRefs = [];
    if (isMultiCurve) {
      const curveBar = document.createElement('div');
      curveBar.className = 'ib-curve-legend ib-drawer-curve-bar';
      spec.curves.forEach((c, idx) => {
        const chip = document.createElement('button');
        chip.type = 'button';
        chip.className = `ib-curve-chip ${idx === ctrl.getActiveCurveIndex() ? 'is-active' : ''}`;
        chip.dataset.drawerCurve = String(idx);
        chip.style.setProperty('--curve-color', c.color || '#1E78FF');
        chip.innerHTML = `<i class="ib-curve-chip__dot"></i><span class="ib-curve-chip__label">${renderLatexToHTML(c.label || `f_${idx + 1}(x)`)}</span>`;
        chip.addEventListener('pointerdown', (e) => e.stopPropagation());
        chip.addEventListener('click', (e) => {
          e.stopPropagation();
          ctrl.selectCurve(idx);
          rebuildDrawerSliders();
          syncDrawerUI();
        });
        curveBar.appendChild(chip);
        chipRefs.push({ chip, idx });
      });
      drawerEl.appendChild(curveBar);
    }

    const head = document.createElement('div');
    head.className = 'ib-param-panel__head';

    const formulaEl = document.createElement('div');
    formulaEl.className = 'ib-param-formula';
    formulaEl.innerHTML = renderLatexToHTML(ctrl.getFormulaLatex ? ctrl.getFormulaLatex() : formatDynamicLatex(spec, ctrl.getValues()));
    head.appendChild(formulaEl);

    const acts = document.createElement('div');
    acts.className = 'ib-param-actions';

    const playBtn = document.createElement('button');
    playBtn.type = 'button';
    playBtn.className = `ib-param-icon-btn ${ctrl.isPlaying() ? 'is-playing' : ''}`;
    playBtn.dataset.drawerPlay = card.id;
    playBtn.title = '自动扫参动画';
    playBtn.innerHTML = icon(ctrl.isPlaying() ? 'pause' : 'play', 'ib-icon--xs');

    const resetBtn = document.createElement('button');
    resetBtn.type = 'button';
    resetBtn.className = 'ib-param-icon-btn';
    resetBtn.dataset.drawerReset = card.id;
    resetBtn.title = '重置参数';
    resetBtn.innerHTML = icon('reset-ccw', 'ib-icon--xs');

    acts.appendChild(playBtn);
    acts.appendChild(resetBtn);

    if (hasCurves && typeof ctrl.resetView === 'function') {
      const resetViewBtn = document.createElement('button');
      resetViewBtn.type = 'button';
      resetViewBtn.className = 'ib-param-icon-btn ib-plot-reset-view-btn';
      resetViewBtn.dataset.drawerResetView = card.id;
      resetViewBtn.title = '复位坐标系视域';
      resetViewBtn.textContent = '复位';
      resetViewBtn.addEventListener('click', (e) => {
        e.stopPropagation();
        ctrl.resetView();
      });
      acts.appendChild(resetViewBtn);
    }

    head.appendChild(acts);
    drawerEl.appendChild(head);

    const list = document.createElement('div');
    list.className = 'ib-param-sliders';
    const rowRefs = new Map();

    const syncDrawerUI = () => {
      const v = ctrl.getActiveValues ? ctrl.getActiveValues() : ctrl.getValues();
      formulaEl.innerHTML = renderLatexToHTML(ctrl.getFormulaLatex ? ctrl.getFormulaLatex() : formatDynamicLatex(spec, v));
      playBtn.classList.toggle('is-playing', ctrl.isPlaying());
      playBtn.innerHTML = icon(ctrl.isPlaying() ? 'pause' : 'play', 'ib-icon--xs');
      const activeIdx = ctrl.getActiveCurveIndex ? ctrl.getActiveCurveIndex() : 0;
      for (const ref of chipRefs) {
        ref.chip.classList.toggle('is-active', ref.idx === activeIdx);
      }
      for (const [name, r] of rowRefs.entries()) {
        const val = v[name];
        if (!Number.isFinite(val)) continue;
        if (Number(r.input.value) !== val) r.input.value = String(val);
        const s = Math.abs(val) < 1e-9 ? '0' : Number(val.toFixed(2)).toString();
        r.valEl.textContent = `${s.startsWith('-') ? `−${s.slice(1)}` : s}${r.meta.unit || ''}`;
        r.row.classList.toggle('is-active', ctrl.getActiveParam() === name);
      }
    };

    const rebuildDrawerSliders = () => {
      list.innerHTML = '';
      rowRefs.clear();
      const params = ctrl.getActiveParams ? ctrl.getActiveParams() : (spec?.parameters || []);
      const curVals = ctrl.getActiveValues ? ctrl.getActiveValues() : ctrl.getValues();
      for (const p of params) {
        const row = document.createElement('div');
        row.className = `ib-param-row ${ctrl.getActiveParam() === p.name ? 'is-active' : ''}`;
        const lbl = document.createElement('span');
        lbl.className = 'ib-param-row__label';
        lbl.innerHTML = renderLatexToHTML(p.label || p.name);

        const input = document.createElement('input');
        input.type = 'range';
        input.className = 'ib-param-slider';
        input.min = String(p.min);
        input.max = String(p.max);
        input.step = String(p.step);
        input.value = String(curVals[p.name] ?? p.defaultValue);
        input.dataset.drawerSlider = p.name;

        const valEl = document.createElement('span');
        valEl.className = 'ib-param-row__val ib-num';

        row.addEventListener('pointerdown', (e) => e.stopPropagation());
        row.addEventListener('click', (e) => {
          e.stopPropagation();
          ctrl.setActiveParam(p.name);
          syncDrawerUI();
        });
        input.addEventListener('input', (e) => {
          e.stopPropagation();
          if (ctrl.isPlaying()) ctrl.pause();
          ctrl.setActiveParam(p.name);
          ctrl.setParam(p.name, Number(e.target.value));
          syncDrawerUI();
        });

        row.appendChild(lbl);
        row.appendChild(input);
        row.appendChild(valEl);
        list.appendChild(row);
        rowRefs.set(p.name, { row, input, valEl, meta: p });
      }
    };

    rebuildDrawerSliders();
    drawerEl.appendChild(list);
    drawerEl.addEventListener('pointerdown', (e) => e.stopPropagation());

    let pollId = 0;
    const syncWhilePlaying = () => {
      if (!drawerEl.isConnected || !ctrl.isPlaying()) {
        pollId = 0;
        syncDrawerUI();
        return;
      }
      syncDrawerUI();
      pollId = requestAnimationFrame(syncWhilePlaying);
    };

    playBtn.addEventListener('click', (e) => {
      e.stopPropagation();
      const nowPlaying = ctrl.togglePlay();
      syncDrawerUI();
      if (nowPlaying && !pollId) pollId = requestAnimationFrame(syncWhilePlaying);
    });
    resetBtn.addEventListener('click', (e) => {
      e.stopPropagation();
      ctrl.reset();
      syncDrawerUI();
    });

    syncDrawerUI();
  }

  _renderMathTableHTML(table) {
    if (!table || (!Array.isArray(table.headers) && !Array.isArray(table.rows))) return '';
    const headers = Array.isArray(table.headers) ? table.headers : [];
    const rows = Array.isArray(table.rows) ? table.rows : [];
    return `
      <div class="studio-math-table-wrap">
        <table class="studio-math-table">
          ${headers.length ? `
            <thead>
              <tr>${headers.map((h) => `<th>${formatRichMathText(String(h ?? ''))}</th>`).join('')}</tr>
            </thead>` : ''}
          <tbody>
            ${rows.map((row) => `
              <tr>${(Array.isArray(row) ? row : []).map((cell) => `<td>${formatRichMathText(String(cell ?? ''))}</td>`).join('')}</tr>
            `).join('')}
          </tbody>
        </table>
      </div>
    `;
  }

  buildCompactAICardBodyHTML(res) {
    const parts = [];
    if (res.recognizedExpression) {
      parts.push(`<div class="ib-ai-card__src" style="margin:0 0 8px">${renderLatexToHTML(res.recognizedExpression)}</div>`);
    }
    if (res.steps && res.steps.length > 0) {
      parts.push(`<ol class="ib-steps">${res.steps.map((st) => `
        <li>
          <div>${formatRichMathText(st.title)}</div>
          ${st.latex ? `<div>${renderLatexToHTML(st.latex)}</div>` : ''}
          ${st.explanation ? `<div style="font-size:12px;color:var(--ib-text-tertiary)">${formatRichMathText(st.explanation)}</div>` : ''}
        </li>
      `).join('')}</ol>`);
    }
    if (res.plotSpec) {
      parts.push('<div class="studio-ai-plot-host studio-pinned-plot" style="margin:8px 0"></div>');
    }
    if (Array.isArray(res.tables) && res.tables.length > 0) {
      for (const tbl of res.tables) {
        parts.push(`<div style="margin:8px 0">${this._renderMathTableHTML(tbl)}</div>`);
      }
    }
    if (res.finalAnswerLatex) {
      parts.push(`<div class="ib-answer"><span class="ib-answer__label">答</span><span>${renderLatexToHTML(res.finalAnswerLatex)}</span></div>`);
    }
    return parts.join('');
  }

  // ---------- 顶部工具栏事件绑定 ----------

  bindToolbarEvents() {
    const q = (sel) => this.hostEl.querySelector(sel);

    q('#ed-back-btn').addEventListener('click', () => {
      if (this.hasLocalEdits) {
        this.flushNoteData();
      }
      this.cb.onBackToLibrary();
    });

    // 标题点击重命名
    this.els.docTitle.addEventListener('click', () => {
      const next = window.prompt('重命名笔记标题', this.note.title);
      if (next && next.trim()) {
        this.note.title = next.trim();
        this.els.docTitle.textContent = this.note.title;
        this.cb.onRenameNote(this.note.id, this.note.title);
      }
    });

    this.els.undoBtn.addEventListener('click', () => this.undo());
    this.els.redoBtn.addEventListener('click', () => this.redo());

    // 中区书写工具按钮
    this.hostEl.querySelectorAll('#ed-center-tools [data-tool]').forEach((btn) => {
      btn.addEventListener('click', (e) => {
        e.stopPropagation();
        const toolId = btn.dataset.tool;
        const sameTool = this.tool === toolId;
        this.selectTool(toolId, { togglePopoverIfSame: sameTool, anchorEl: btn });
      });
    });

    // 标尺开关
    q('#ed-ruler-btn').addEventListener('click', () => this.toggleRuler());

    // AI 助手开关
    q('#ed-ai-toggle').addEventListener('click', () => this.toggleAI());

    // 左区分享 / 右区插入、页面、投屏、设置
    q('#ed-share-btn').addEventListener('click', (e) => {
      e.stopPropagation();
      this.toggleNamedPopover('share', e.currentTarget);
    });
    q('#ed-insert-btn').addEventListener('click', (e) => {
      e.stopPropagation();
      this.toggleNamedPopover('insert', e.currentTarget);
    });
    q('#ed-pages-btn').addEventListener('click', () => {
      this.pageDrawerOpen = !this.pageDrawerOpen;
      this.updateToolbarActiveStates();
      this.renderPageDrawer();
    });
    q('#ed-proj-btn').addEventListener('click', (e) => {
      e.stopPropagation();
      this.toggleNamedPopover('projection', e.currentTarget);
    });
    q('#ed-fullscreen-btn').addEventListener('click', () => {
      this.toggleFullscreen();
    });
    q('#ed-settings-btn').addEventListener('click', () => {
      this.closePopovers();
      this.cb.onOpenSettings({
        activeNote: this.note,
        onOpenProjector: () => this.openExternalProjector(),
        onRunMockAI: () => this.triggerMockAIDemo('quadratic'),
      });
    });

    // 左下角 Mac 笔/手分流测试切换
    this.hostEl.querySelectorAll('[data-input-mode]').forEach((btn) => {
      btn.addEventListener('click', () => {
        this.settings.inputMode = btn.dataset.inputMode;
        this.cb.onUpdateSettings(this.settings);
        this.applyInputModeVisual();
      });
    });

    q('#ed-scene-pill')?.addEventListener('click', () => {
      this.pageDrawerOpen = !this.pageDrawerOpen;
      this.updateToolbarActiveStates();
      this.renderPageDrawer();
    });

    // 纸张缩放
    q('#ed-zoom-in')?.addEventListener('click', () => this.setPaperZoom(this.paperZoom + 0.15));
    q('#ed-zoom-out')?.addEventListener('click', () => this.setPaperZoom(this.paperZoom - 0.15));

    // 插入图片
    this.els.imageInput.addEventListener('change', () => {
      const file = this.els.imageInput.files?.[0];
      if (!file) return;
      const reader = new FileReader();
      reader.onload = () => {
        this.insertImageToCanvas(String(reader.result || ''), file.name);
      };
      reader.readAsDataURL(file);
      this.els.imageInput.value = '';
    });
  }

  setPaperZoom(next) {
    this.paperZoom = Math.max(0.5, Math.min(2.2, Math.round(next * 100) / 100));
    const lbl = this.hostEl.querySelector('#ed-zoom-label');
    if (lbl) lbl.textContent = `${Math.round(this.paperZoom * 100)}%`;
    this.syncStageMetrics();
    this.broadcastProjectionState();
  }

  restoreToolStyles() {
    const saved = this.settings.toolPreferences || {};
    const number = (v, min, max, fallback) => Number.isFinite(v) ? Math.min(max, Math.max(min, v)) : fallback;
    const color = (v, fallback) => /^#[0-9a-f]{6}$/i.test(v) ? v : fallback;
    this.brushStyles = {};
    for (const meta of BRUSH_TYPES) {
      const b = saved.brushes?.[meta.id] || {};
      const ink = meta.id === 'highlighter' ? '#FFDE46' : meta.id === 'pencil' ? '#5A5E66' : '#1E4FB8';
      this.brushStyles[meta.id] = {
        brush: meta.id,
        color: color(b.color, ink),
        width: number(b.width, MIN_INK_WIDTH, MAX_INK_WIDTH, meta.defaultWidth),
        opacity: number(b.opacity, 0.15, 1, meta.defaultOpacity),
        dash: ['solid', 'dotted', 'dashed'].includes(b.dash) ? b.dash : 'solid',
        pressure: typeof b.pressure === 'boolean' ? b.pressure : meta.pressureDefault,
      };
    }
    const pen = Object.hasOwn(this.brushStyles, saved.pen) && !['pencil', 'highlighter'].includes(saved.pen)
      ? saved.pen : 'fountain';
    this.toolStyles = {
      pen: this.brushStyles[pen],
      pencil: this.brushStyles.pencil,
      highlighter: this.brushStyles.highlighter,
      eraser: {
        mode: saved.eraser?.mode === 'partial' ? 'partial' : 'whole',
        radius: number(saved.eraser?.radius, 6, 48, 16),
      },
      tape: {
        styleId: TAPE_STYLES.find(s => s.id === saved.tape?.styleId)?.id || 'warm-sand',
        width: number(saved.tape?.width, 16, 56, 28),
      },
      laser: {
        mode: saved.laser?.mode === 'trail' ? 'trail' : 'dot',
        color: color(saved.laser?.color, '#FF3B30'),
      },
      text: {
        fontSize: number(saved.text?.fontSize, 12, 42, 18),
        color: color(saved.text?.color, '#1C1E22'),
      },
    };
    this.lastDrawTool = ['pencil', 'highlighter'].includes(saved.lastDrawTool) ? saved.lastDrawTool : 'pen';
    this.tool = this.lastDrawTool;
    this.activeFavId = this.favorites.find(f => f.id === saved.activeFavId)?.id || null;
  }

  rememberToolStyles() {
    const { pen, eraser, tape, laser, text } = this.toolStyles;
    this.settings.toolPreferences = deepClone({
      pen: pen.brush, brushes: this.brushStyles, lastDrawTool: this.lastDrawTool,
      activeFavId: this.activeFavId, eraser, tape, laser, text,
    });
    this.cb.onUpdateSettings(this.settings, { toolsOnly: true });
  }

  selectTool(toolId, { togglePopoverIfSame = false, anchorEl = null } = {}) {
    this.clearShapeEdit();
    if (['pen', 'pencil', 'highlighter'].includes(toolId) && toolId !== this.lastDrawTool) {
      this.lastDrawTool = toolId;
      this.rememberToolStyles();
    }
    this.tool = toolId;
    if (toolId !== 'lasso') this.clearLassoSelection();

    // 切换书写工具时若当前在网页操控模式，自动切回笔写模式方便立即书写
    if (this.settings.inputMode === 'web' && toolId !== 'text') {
      this.settings.inputMode = 'pen';
      this.applyInputModeVisual();
    }

    const hasStylePopover = ['pen', 'pencil', 'highlighter', 'eraser', 'tape', 'laser', 'text'].includes(toolId);
    if (togglePopoverIfSame && hasStylePopover) {
      if (this.openPopover === toolId) {
        this.openPopover = null;
      } else {
        this.openPopover = toolId;
        this.computePopoverAnchor(anchorEl);
      }
    } else if (!togglePopoverIfSame) {
      this.openPopover = null;
    }

    this.updateToolbarActiveStates();
    this.renderPopover();
  }

  toggleNamedPopover(name, anchorEl) {
    if (this.openPopover === name) {
      this.openPopover = null;
    } else {
      this.openPopover = name;
      this.computePopoverAnchor(anchorEl);
    }
    this.renderPopover();
  }

  computePopoverAnchor(anchorEl) {
    if (!anchorEl) return;
    const stageRect = this.els.stage.getBoundingClientRect();
    const btnRect = anchorEl.getBoundingClientRect();
    this.popoverAnchorX = btnRect.left - stageRect.left + btnRect.width * 0.5;
    this.popoverAnchorRect = {
      left: btnRect.left - stageRect.left,
      top: btnRect.top - stageRect.top,
      right: btnRect.right - stageRect.left,
      bottom: btnRect.bottom - stageRect.top,
      cx: btnRect.left - stageRect.left + btnRect.width * 0.5,
      cy: btnRect.top - stageRect.top + btnRect.height * 0.5,
    };
  }

  closePopovers() {
    if (this.openPopover) {
      this.openPopover = null;
      this.renderPopover();
    }
    if (this.radial.visible) {
      this.radial.visible = false;
      this.renderRadialPalette();
    }
    if (this.aiPopoverOpen) {
      this.aiPopoverOpen = null;
      this.renderAIMockBar();
    }
  }

  handleDocumentPointerDown(e) {
    if (this.shapeEdit && !this.els.inkHost.contains(e.target)) this.clearShapeEdit();
    if (
      this.openPopover &&
      !e.target.closest('#ed-popover-host') &&
      !e.target.closest('#ed-toolbar') &&
      !e.target.closest('#ed-floating-toolbox-host')
    ) {
      this.openPopover = null;
      this.renderPopover();
    }
    if (this.aiPopoverOpen && !e.target.closest('#ed-ai-mock-host')) {
      this.aiPopoverOpen = null;
      this.renderAIMockBar();
    }
    if (this.radial.visible && !e.target.closest('#ed-radial-host')) {
      this.radial.visible = false;
      this.renderRadialPalette();
    }
  }

  // ---------- 全屏纯净画布模式 & 唯一自适应悬浮工具箱 ----------

  toggleFullscreen(forceVal = null) {
    const next = forceVal === null ? !this.isFullscreen : Boolean(forceVal);
    if (next === this.isFullscreen) return;
    this.isFullscreen = next;
    this.closePopovers();
    this.els.editorRoot?.classList.toggle('is-fullscreen', this.isFullscreen);

    // 若退出软件全屏且当前处于浏览器原生全屏，平滑退出浏览器原生全屏
    if (!this.isFullscreen && document.fullscreenElement) {
      document.exitFullscreen?.().catch(() => {});
    }

    this.renderFloatingToolbox();
    this.updateToolbarActiveStates();

    // 全屏前后立即重算画布尺寸、桥接视口矩阵与投屏对齐框，确保笔迹零错位
    this.syncStageMetrics();
    requestAnimationFrame(() => {
      this.syncStageMetrics();
      if (this.isFullscreen) this.positionFloatingToolbox();
      try {
        this.els.courseIframe?.contentWindow?.__inkBridgeForceSync?.('resize');
      } catch (_) {}
      this.broadcastProjectionState();
    });

    this.cb.showToast(
      this.isFullscreen
        ? '已进入全屏模式（可拖动工具箱至左右边自动切竖排，按 F 或 Esc 退出）'
        : '已退出全屏模式'
    );
  }

  toggleNativeBrowserFullscreen() {
    if (!document.fullscreenElement) {
      document.documentElement.requestFullscreen?.().catch(() => {
        this.cb.showToast('当前环境不支持浏览器原生全屏');
      });
    } else {
      document.exitFullscreen?.().catch(() => {});
    }
  }

  syncFullscreenTopDockClass() {
    const isTopDock = Boolean(this.isFullscreen && this.settings.floatingToolbox?.dockEdge === 'top');
    this.els.editorRoot?.classList.toggle('is-ftb-top', isTopDock);
  }

  renderFloatingToolbox() {
    const host = this.els.floatingToolboxHost;
    if (!host) return;
    if (!this.isFullscreen) {
      host.innerHTML = '';
      this.syncFullscreenTopDockClass();
      return;
    }

    if (!this.settings.floatingToolbox) {
      this.settings.floatingToolbox = {
        xRatio: 0.5,
        yRatio: 0.94,
        orientation: 'horizontal',
        dockEdge: 'bottom',
        collapsed: false,
      };
    }
    const cfg = this.settings.floatingToolbox;
    const isVert = cfg.orientation === 'vertical' && !cfg.collapsed;
    const isHTMLOrPDF = this.note.type === 'html' || this.note.type === 'pdf';
    const key = this.getActiveLayerKey();
    const canUndo = (this.undoStacks.get(key)?.length || 0) > 0;
    const canRedo = (this.redoStacks.get(key)?.length || 0) > 0;
    const projActive = this.settings.projection.showFrame || this.broadcaster.isExternalWindowOpen;
    const activeDrawStyle = this.toolStyles[this.lastDrawTool] || this.toolStyles.pen;
    const isWebMode = this.isWebPassthrough();

    if (cfg.collapsed) {
      host.innerHTML = `
        <div class="studio-floating-toolbox is-collapsed ${this.aiEnabled ? 'is-ai-on' : ''}" id="ed-floating-toolbox" role="toolbar" aria-label="全屏悬浮工具箱（已折叠）">
          <span class="studio-ftb__handle" id="ftb-drag-handle" title="拖动位置">${icon('grip')}</span>
          <button type="button" class="studio-ftb__mini-trigger" id="ftb-expand-btn" title="展开悬浮工具箱">
            <i class="studio-ftb__fav-dot" style="--c:${escapeHTML(activeDrawStyle.color)}"></i>
            ${icon(cfg.dockEdge === 'right' ? 'chevron-left' : 'chevron-right')}
          </button>
          <button type="button" class="studio-ftb__btn studio-ftb__btn--exit" id="ftb-exit-fs" style="width:28px;height:28px" title="退出全屏 (F / Esc)">
            ${icon('exit-fullscreen', 'ib-icon--xs')}
          </button>
        </div>
      `;
    } else {
      const collapseIcon = isVert
        ? (cfg.dockEdge === 'right' ? 'chevron-right' : 'chevron-left')
        : 'chevron-down';
      host.innerHTML = `
        <div class="studio-floating-toolbox ${isVert ? 'is-vertical' : 'is-horizontal'} ${this.aiEnabled ? 'is-ai-on' : ''}" id="ed-floating-toolbox" role="toolbar" aria-label="全屏悬浮工具箱">
          <span class="studio-ftb__handle" id="ftb-drag-handle" title="自由拖动（拖至左右边缘自动切换竖排）">${icon('grip')}</span>

          <button type="button" class="studio-ftb__btn ${canUndo ? '' : 'is-disabled'}" id="ftb-undo" title="撤销 (⌘Z)">${icon('undo')}</button>
          <button type="button" class="studio-ftb__btn ${canRedo ? '' : 'is-disabled'}" id="ftb-redo" title="重做 (⇧⌘Z)">${icon('redo')}</button>

          <span class="studio-ftb__sep"></span>

          <button type="button" class="studio-ftb__btn ${this.tool === 'pen' ? 'is-active' : ''}" data-ftb-tool="pen" title="钢笔">${icon('pen')}<i class="ib-tbtn__ink" style="--ink:${escapeHTML(this.toolStyles.pen.color)}"></i></button>
          <button type="button" class="studio-ftb__btn ${this.tool === 'pencil' ? 'is-active' : ''}" data-ftb-tool="pencil" title="铅笔">${icon('pencil')}<i class="ib-tbtn__ink" style="--ink:${escapeHTML(this.toolStyles.pencil.color)}"></i></button>
          <button type="button" class="studio-ftb__btn ${this.tool === 'highlighter' ? 'is-active' : ''}" data-ftb-tool="highlighter" title="荧光笔">${icon('highlighter')}<i class="ib-tbtn__ink" style="--ink:${escapeHTML(this.toolStyles.highlighter.color)}"></i></button>
          <button type="button" class="studio-ftb__btn ${this.tool === 'eraser' ? 'is-active' : ''}" data-ftb-tool="eraser" title="橡皮">${icon(this.toolStyles.eraser.mode === 'whole' ? 'eraser-whole' : 'eraser-partial')}</button>
          <button type="button" class="studio-ftb__btn ${this.tool === 'lasso' ? 'is-active' : ''}" data-ftb-tool="lasso" title="套索">${icon('lasso')}</button>
          <button type="button" class="studio-ftb__btn ${this.tool === 'tape' ? 'is-active' : ''}" data-ftb-tool="tape" title="记忆胶带">${icon('tape')}</button>
          <button type="button" class="studio-ftb__btn ${this.tool === 'laser' ? 'is-active' : ''}" data-ftb-tool="laser" title="激光笔">${icon(this.toolStyles.laser.mode === 'trail' ? 'laser-trail' : 'laser-dot')}</button>
          <button type="button" class="studio-ftb__btn ${this.ruler.visible ? 'is-active' : ''}" id="ftb-ruler" title="屏幕标尺">${icon('ruler')}</button>
          <button type="button" class="studio-ftb__btn ${this.tool === 'text' ? 'is-active' : ''}" data-ftb-tool="text" title="文本框">${icon('text')}</button>

          <span class="studio-ftb__sep"></span>

          <button type="button" class="studio-ftb__btn ${this.openPopover === 'favorites' ? 'is-active' : ''}" id="ftb-favorites" title="12 槽收藏笔速切">
            <i class="studio-ftb__fav-dot" style="--c:${escapeHTML(activeDrawStyle.color)}"></i>
          </button>

          ${isHTMLOrPDF ? `
            <button type="button" class="studio-ftb__btn ${isWebMode ? 'is-active' : ''}" id="ftb-web-toggle" title="${isWebMode ? '当前：网页操控（点击切回笔写）' : '当前：笔写模式（点击切为网页操控，或按住空格）'}">
              ${icon('hand-control')}
            </button>
          ` : ''}

          <button type="button" class="studio-ftb__btn ${this.aiEnabled ? 'is-ai-active' : ''}" id="ftb-ai" title="AI 助手开关 (A)">${icon('ai-spark')}</button>
          <button type="button" class="studio-ftb__btn ${this.pageDrawerOpen ? 'is-active' : ''}" id="ftb-pages" title="页面 / 章节图层">${icon('pages')}</button>
          <button type="button" class="studio-ftb__btn ${projActive ? 'is-active' : ''}" id="ftb-proj" title="投屏比例对齐 (P)">
            ${icon('projector')}${projActive ? '<i class="ib-tbtn__badge" style="top:5px;right:5px"></i>' : ''}
          </button>

          <span class="studio-ftb__sep"></span>

          <button type="button" class="studio-ftb__btn" id="ftb-browser-fs" title="切换浏览器原生满屏">${icon('browser-fullscreen')}</button>
          <button type="button" class="studio-ftb__btn" id="ftb-collapse" title="折叠为贴边微囊">${icon(collapseIcon)}</button>
          <button type="button" class="studio-ftb__btn studio-ftb__btn--exit" id="ftb-exit-fs" title="退出全屏 (F / Esc)">${icon('exit-fullscreen')}</button>
        </div>
      `;
    }

    this.bindFloatingToolboxEvents(host);
    this.positionFloatingToolbox();
    this.syncFullscreenTopDockClass();
  }

  positionFloatingToolbox() {
    const tb = this.els.floatingToolboxHost?.querySelector('#ed-floating-toolbox');
    if (!tb) return;
    const cfg = this.settings.floatingToolbox;
    const pad = cfg.orientation === 'vertical' ? 6 : 12;
    const w = tb.offsetWidth || 420;
    const h = tb.offsetHeight || 46;

    let left = cfg.xRatio * this.stageWidth - w * 0.5;
    let top = cfg.yRatio * this.stageHeight - h * 0.5;

    if (cfg.dockEdge === 'left') left = pad;
    else if (cfg.dockEdge === 'right') left = this.stageWidth - w - pad;
    else if (cfg.dockEdge === 'top') top = pad;
    else if (cfg.dockEdge === 'bottom') top = this.stageHeight - h - pad;

    left = Math.max(pad, Math.min(this.stageWidth - w - pad, left));
    top = Math.max(pad, Math.min(this.stageHeight - h - pad, top));

    tb.style.left = `${Math.round(left)}px`;
    tb.style.top = `${Math.round(top)}px`;
  }

  bindFloatingToolboxEvents(host) {
    const tb = host.querySelector('#ed-floating-toolbox');
    if (!tb) return;
    const cfg = this.settings.floatingToolbox;

    // 自由拖拽 + 四边自适应横/竖排吸附
    const handle = tb.querySelector('#ftb-drag-handle');
    handle?.addEventListener('pointerdown', (e) => {
      e.preventDefault();
      e.stopPropagation();
      this.closePopovers();
      const stageRect = this.els.stage.getBoundingClientRect();
      const tbRect = tb.getBoundingClientRect();
      const grabOffsetX = e.clientX - tbRect.left;
      const grabOffsetY = e.clientY - tbRect.top;
      const startOrient = cfg.orientation || 'horizontal';

      const onMove = (me) => {
        const px = Math.max(0, Math.min(this.stageWidth, me.clientX - stageRect.left));
        const py = Math.max(0, Math.min(this.stageHeight, me.clientY - stageRect.top));
        const sideThresh = 96;
        const tbThresh = 76;

        // 按指针相对舞台四边距离就近吸附，拖至左右边缘自动切竖排，上下或中部保持横排
        const candidates = [];
        if (px <= sideThresh) candidates.push({ dock: 'left', orient: 'vertical', dist: px });
        if (this.stageWidth - px <= sideThresh) candidates.push({ dock: 'right', orient: 'vertical', dist: this.stageWidth - px });
        if (py <= tbThresh) candidates.push({ dock: 'top', orient: 'horizontal', dist: py });
        if (this.stageHeight - py <= tbThresh) candidates.push({ dock: 'bottom', orient: 'horizontal', dist: this.stageHeight - py });

        let nextDock = 'float';
        let nextOrient = 'horizontal';
        if (candidates.length > 0) {
          candidates.sort((a, b) => a.dist - b.dist);
          nextDock = candidates[0].dock;
          nextOrient = candidates[0].orient;
        }

        const prevOrient = cfg.orientation;
        cfg.orientation = nextOrient;
        cfg.dockEdge = nextDock;
        this.syncFullscreenTopDockClass();

        if (!cfg.collapsed && prevOrient !== nextOrient) {
          tb.classList.toggle('is-vertical', nextOrient === 'vertical');
          tb.classList.toggle('is-horizontal', nextOrient !== 'vertical');
        }

        const curW = tb.offsetWidth || 48;
        const curH = tb.offsetHeight || 48;
        const pad = nextOrient === 'vertical' ? 6 : 12;
        const sameOrient = nextOrient === startOrient;
        let left;
        let top;

        if (cfg.collapsed) {
          left = px - grabOffsetX;
          top = py - grabOffsetY;
        } else if (nextDock === 'left') {
          left = pad;
          top = sameOrient ? (py - grabOffsetY) : (py - curH * 0.5);
        } else if (nextDock === 'right') {
          left = this.stageWidth - curW - pad;
          top = sameOrient ? (py - grabOffsetY) : (py - curH * 0.5);
        } else if (nextDock === 'top') {
          left = sameOrient ? (px - grabOffsetX) : (px - curW * 0.5);
          top = pad;
        } else if (nextDock === 'bottom') {
          left = sameOrient ? (px - grabOffsetX) : (px - curW * 0.5);
          top = this.stageHeight - curH - pad;
        } else {
          left = sameOrient ? (px - grabOffsetX) : (px - curW * 0.5);
          top = sameOrient ? (py - grabOffsetY) : (py - curH * 0.5);
        }

        left = Math.max(pad, Math.min(this.stageWidth - curW - pad, left));
        top = Math.max(pad, Math.min(this.stageHeight - curH - pad, top));
        tb.style.left = `${Math.round(left)}px`;
        tb.style.top = `${Math.round(top)}px`;

        cfg.xRatio = Math.max(0.02, Math.min(0.98, (left + curW * 0.5) / Math.max(1, this.stageWidth)));
        cfg.yRatio = Math.max(0.02, Math.min(0.98, (top + curH * 0.5) / Math.max(1, this.stageHeight)));
      };

      const onUp = () => {
        window.removeEventListener('pointermove', onMove);
        window.removeEventListener('pointerup', onUp);
        this.renderFloatingToolbox();
        this.cb.onUpdateSettings(this.settings);
      };
      window.addEventListener('pointermove', onMove);
      window.addEventListener('pointerup', onUp);
    });

    tb.querySelector('#ftb-expand-btn')?.addEventListener('click', (e) => {
      e.stopPropagation();
      cfg.collapsed = false;
      this.cb.onUpdateSettings(this.settings);
      this.renderFloatingToolbox();
    });

    tb.querySelector('#ftb-collapse')?.addEventListener('click', (e) => {
      e.stopPropagation();
      this.closePopovers();
      cfg.collapsed = true;
      this.cb.onUpdateSettings(this.settings);
      this.renderFloatingToolbox();
    });

    tb.querySelector('#ftb-exit-fs')?.addEventListener('click', (e) => {
      e.stopPropagation();
      this.toggleFullscreen(false);
    });

    tb.querySelector('#ftb-browser-fs')?.addEventListener('click', (e) => {
      e.stopPropagation();
      this.toggleNativeBrowserFullscreen();
    });

    tb.querySelector('#ftb-undo')?.addEventListener('click', () => this.undo());
    tb.querySelector('#ftb-redo')?.addEventListener('click', () => this.redo());

    tb.querySelectorAll('[data-ftb-tool]').forEach((btn) => {
      btn.addEventListener('click', (e) => {
        e.stopPropagation();
        const toolId = btn.dataset.ftbTool;
        const sameTool = this.tool === toolId;
        this.selectTool(toolId, { togglePopoverIfSame: sameTool, anchorEl: btn });
      });
    });

    tb.querySelector('#ftb-ruler')?.addEventListener('click', () => this.toggleRuler());
    tb.querySelector('#ftb-ai')?.addEventListener('click', () => this.toggleAI());
    tb.querySelector('#ftb-pages')?.addEventListener('click', () => {
      this.pageDrawerOpen = !this.pageDrawerOpen;
      this.updateToolbarActiveStates();
      this.renderPageDrawer();
    });
    tb.querySelector('#ftb-proj')?.addEventListener('click', (e) => {
      e.stopPropagation();
      this.toggleNamedPopover('projection', e.currentTarget);
    });
    tb.querySelector('#ftb-favorites')?.addEventListener('click', (e) => {
      e.stopPropagation();
      this.toggleNamedPopover('favorites', e.currentTarget);
    });
    tb.querySelector('#ftb-web-toggle')?.addEventListener('click', () => {
      this.settings.inputMode = this.settings.inputMode === 'web' ? 'pen' : 'web';
      this.cb.onUpdateSettings(this.settings);
      this.applyInputModeVisual();
      this.renderFloatingToolbox();
      this.cb.showToast(this.settings.inputMode === 'web' ? '已切换为网页操控模式' : '已切换为笔写模式');
    });
  }

  updateToolbarActiveStates() {
    this.hostEl.querySelectorAll('#ed-center-tools [data-tool]').forEach((btn) => {
      btn.classList.toggle('is-active', btn.dataset.tool === this.tool);
    });
    this.hostEl.querySelector('#ed-ruler-btn')?.classList.toggle('is-active', this.ruler.visible);
    this.hostEl.querySelector('#ed-pages-btn')?.classList.toggle('is-active', this.pageDrawerOpen);
    this.hostEl.querySelector('#ed-ai-toggle')?.classList.toggle('is-on', this.aiEnabled);
    this.els.toolbar?.classList.toggle('is-ai-on', this.aiEnabled);

    const projActive = this.settings.projection.showFrame || this.broadcaster.isExternalWindowOpen;
    this.hostEl.querySelector('#ed-proj-btn')?.classList.toggle('is-active', projActive);
    if (this.els.projBadge) {
      this.els.projBadge.style.display = projActive ? 'block' : 'none';
    }

    // 同步图标颜色条与橡皮/激光笔双态图标
    const inkPen = this.hostEl.querySelector('#inkbar-pen');
    if (inkPen) inkPen.style.setProperty('--ink', this.toolStyles.pen.color);
    const inkPencil = this.hostEl.querySelector('#inkbar-pencil');
    if (inkPencil) inkPencil.style.setProperty('--ink', this.toolStyles.pencil.color);
    const inkHl = this.hostEl.querySelector('#inkbar-highlighter');
    if (inkHl) inkHl.style.setProperty('--ink', this.toolStyles.highlighter.color);

    const eraserBtn = this.hostEl.querySelector('#tbtn-eraser');
    if (eraserBtn) {
      eraserBtn.innerHTML = icon(this.toolStyles.eraser.mode === 'whole' ? 'eraser-whole' : 'eraser-partial');
    }
    const laserBtn = this.hostEl.querySelector('#tbtn-laser');
    if (laserBtn) {
      laserBtn.innerHTML = icon(this.toolStyles.laser.mode === 'trail' ? 'laser-trail' : 'laser-dot');
    }
    if (this.isFullscreen) {
      this.renderFloatingToolbox();
    }
  }

  updateUndoRedoButtons() {
    const key = this.getActiveLayerKey();
    const canUndo = (this.undoStacks.get(key)?.length || 0) > 0;
    const canRedo = (this.redoStacks.get(key)?.length || 0) > 0;
    this.els.undoBtn?.classList.toggle('is-disabled', !canUndo);
    this.els.redoBtn?.classList.toggle('is-disabled', !canRedo);
    if (this.isFullscreen) {
      this.els.floatingToolboxHost?.querySelector('#ftb-undo')?.classList.toggle('is-disabled', !canUndo);
      this.els.floatingToolboxHost?.querySelector('#ftb-redo')?.classList.toggle('is-disabled', !canRedo);
    }
  }

  updatePageIndicator() {
    if (!this.els.pageIndicator) return;
    if (this.noteData.docType === 'paper') {
      const idx = (this.noteData.activePageIndex || 0) + 1;
      const total = this.noteData.pages.length;
      this.els.pageIndicator.textContent = `${idx} / ${total}`;
    } else {
      const idx = Math.max(1, this.noteData.layerOrder.indexOf(this.noteData.activeSceneKey) + 1);
      const total = Math.max(1, this.noteData.layerOrder.length);
      this.els.pageIndicator.textContent = `图层 ${idx} / ${total}`;
    }
  }

  isWebPassthrough() {
    if (this.noteData.docType === 'paper') return false;
    return this.spacePressed || this.settings.inputMode === 'web';
  }

  applyInputModeVisual() {
    const passthrough = this.isWebPassthrough();
    if (passthrough) this.clearShapeEdit();
    this.els.inkHost?.classList.toggle('is-passthrough', passthrough);
    this.hostEl.querySelectorAll('[data-input-mode]').forEach((b) => {
      const activeMode = passthrough ? 'web' : 'pen';
      b.classList.toggle('is-active', b.dataset.inputMode === activeMode);
    });
    if (this.isFullscreen) {
      this.els.floatingToolboxHost?.querySelector('#ftb-web-toggle')?.classList.toggle('is-active', passthrough);
    }
  }

  // ---------- 左侧 48px 悬浮收藏笔条（可上下拖拽、折叠、最多 12 槽） ----------

  renderFavoritesBar() {
    const bar = this.els.favbar;
    if (!bar) return;
    bar.classList.toggle('is-collapsed', Boolean(this.settings.favBarCollapsed));

    const penSlots = this.favorites.filter((f) => f.tool !== 'highlighter');
    const hlSlots = this.favorites.filter((f) => f.tool === 'highlighter');

    const slotBtn = (fav) => {
      const isAct = fav.id === this.activeFavId;
      const cls = fav.tool === 'highlighter'
        ? 'ib-fav--hl'
        : fav.tool === 'pencil'
          ? 'ib-fav--pencil'
          : '';
      const dotPx = fav.tool === 'highlighter'
        ? Math.max(5, Math.min(11, Math.round(fav.width * 0.42)))
        : Math.max(4, Math.min(14, Math.round(fav.width * 2.2 + 2)));
      return `
        <button type="button" class="ib-fav ${cls} ${isAct ? 'is-active' : ''}" data-fav-id="${escapeHTML(fav.id)}"
          style="--c:${escapeHTML(fav.color)};--size:${dotPx}px"
          title="${escapeHTML(fav.brush)} · ${fav.width} pt（右键移除）">
          <i class="ib-fav__dot"></i>
        </button>
      `;
    };

    bar.innerHTML = `
      <span class="ib-favbar__handle" id="fav-drag-handle" title="上下拖动收藏笔条"></span>
      ${penSlots.map(slotBtn).join('')}
      ${penSlots.length && hlSlots.length ? '<span class="ib-favbar__sep"></span>' : ''}
      ${hlSlots.map(slotBtn).join('')}
      <button type="button" class="ib-favbar__add" id="fav-add-btn" title="收藏当前笔（最多 12 槽）">${icon('plus')}</button>
      <button type="button" class="ib-favbar__fold" id="fav-fold-btn" title="折叠收藏笔条">${icon('chevron-left')}</button>
      <span class="ib-favbar__tab" id="fav-expand-tab" title="展开收藏笔条">${icon('chevron-right')}</span>
    `;

    this.positionFavoritesBar();

    bar.querySelectorAll('[data-fav-id]').forEach((btn) => {
      btn.addEventListener('click', () => {
        const fav = this.favorites.find((f) => f.id === btn.dataset.favId);
        if (fav) this.applyFavoriteSlot(fav);
      });
      btn.addEventListener('contextmenu', (e) => {
        e.preventDefault();
        this.removeFavoriteSlot(btn.dataset.favId);
      });
    });

    bar.querySelector('#fav-add-btn')?.addEventListener('click', () => this.addCurrentToFavorites());
    bar.querySelector('#fav-fold-btn')?.addEventListener('click', () => {
      this.settings.favBarCollapsed = true;
      this.cb.onUpdateSettings(this.settings);
      this.renderFavoritesBar();
    });
    bar.querySelector('#fav-expand-tab')?.addEventListener('click', () => {
      this.settings.favBarCollapsed = false;
      this.cb.onUpdateSettings(this.settings);
      this.renderFavoritesBar();
    });

    // 垂直拖拽定位
    const handle = bar.querySelector('#fav-drag-handle');
    handle?.addEventListener('pointerdown', (e) => {
      e.preventDefault();
      e.stopPropagation();
      const stageRect = this.els.stage.getBoundingClientRect();
      const onMove = (me) => {
        const relY = (me.clientY - stageRect.top) / Math.max(1, stageRect.height);
        this.settings.favBarYRatio = Math.max(0.18, Math.min(0.82, relY));
        this.positionFavoritesBar();
      };
      const onUp = () => {
        window.removeEventListener('pointermove', onMove);
        window.removeEventListener('pointerup', onUp);
        this.cb.onUpdateSettings(this.settings);
      };
      window.addEventListener('pointermove', onMove);
      window.addEventListener('pointerup', onUp);
    });
  }

  positionFavoritesBar() {
    if (!this.els.favbar) return;
    const ratio = this.settings.favBarYRatio ?? 0.5;
    this.els.favbar.style.top = `${Math.round(ratio * 100)}%`;
  }

  applyFavoriteSlot(fav) {
    this.activeFavId = fav.id;
    const targetTool = ['pencil', 'highlighter'].includes(fav.brush) ? fav.brush : 'pen';
    if (!Object.hasOwn(this.brushStyles, fav.brush)) return;
    this.toolStyles[targetTool] = this.brushStyles[fav.brush];
    Object.assign(this.toolStyles[targetTool], {
      brush: fav.brush,
      color: fav.color,
      width: fav.width,
      opacity: fav.opacity ?? 1,
      dash: fav.dash || 'solid',
      pressure: fav.pressure !== false,
    });
    this.lastDrawTool = targetTool;
    this.rememberToolStyles();
    this.selectTool(targetTool, { togglePopoverIfSame: false });
    this.renderFavoritesBar();
  }

  addCurrentToFavorites() {
    if (this.favorites.length >= 12) {
      this.cb.showToast('收藏笔条最多支持 12 个预设槽位（可右键删除旧槽位）', 'error');
      return;
    }
    const t = ['pen', 'pencil', 'highlighter'].includes(this.tool) ? this.tool : 'pen';
    const st = this.toolStyles[t];
    const next = {
      id: uid('fav'),
      tool: t,
      brush: st.brush,
      color: st.color,
      width: st.width,
      opacity: st.opacity,
      dash: st.dash,
      pressure: st.pressure,
    };
    this.favorites.push(next);
    this.activeFavId = next.id;
    this.rememberToolStyles();
    this.cb.onUpdateFavorites(this.favorites);
    this.renderFavoritesBar();
    this.cb.showToast('已加入左侧收藏笔条', 'success');
  }

  removeFavoriteSlot(favId) {
    if (this.favorites.length <= 1) {
      this.cb.showToast('至少保留 1 个常用笔预设');
      return;
    }
    const idx = this.favorites.findIndex((f) => f.id === favId);
    if (idx !== -1) {
      this.favorites.splice(idx, 1);
      this.cb.onUpdateFavorites(this.favorites);
      this.renderFavoritesBar();
      this.cb.showToast('已从收藏笔条移除该预设');
    }
  }

  // ---------- 328px 工具样式弹窗 & 分享/插入/投屏弹窗 ----------

  renderPopover() {
    const host = this.els.popoverHost;
    if (!host) return;
    if (!this.openPopover) {
      host.innerHTML = '';
      return;
    }

    const popW = 328;
    const left = Math.max(12, Math.min(this.stageWidth - popW - 12, this.popoverAnchorX - popW / 2));
    const caretX = Math.max(24, Math.min(popW - 24, this.popoverAnchorX - left));
    const posStyle = `left:${Math.round(left)}px;top:8px;--caret-x:${Math.round(caretX)}px;`;

    let inner = '';

    if (['pen', 'pencil', 'highlighter'].includes(this.openPopover)) {
      const t = this.openPopover;
      const st = this.toolStyles[t];
      const titleMap = { pen: '钢笔与笔刷', pencil: '铅笔', highlighter: '荧光笔' };
      const presets = t === 'highlighter' ? PRESET_HIGHLIGHTER_WIDTHS : PRESET_WIDTHS;
      const minW = MIN_INK_WIDTH;
      const maxW = MAX_INK_WIDTH;
      const wPct = Math.round(((st.width - minW) / (maxW - minW)) * 100);
      const opPct = Math.round(((st.opacity - 0.15) / (1.0 - 0.15)) * 100);
      const palette = t === 'highlighter'
        ? [...HIGHLIGHTER_PALETTE, ...PEN_PALETTE.slice(4)]
        : PEN_PALETTE;

      inner = `
        <div class="ib-pop-section">
          <div class="ib-pop-row">
            <span class="ib-pop-title">${titleMap[t]}</span>
            <span style="display:flex;align-items:center;gap:8px">
              <span class="ib-pop-label">压感</span>
              <button type="button" class="ib-switch ${st.pressure ? 'is-on' : ''}" id="pop-pressure-toggle" aria-pressed="${st.pressure}"></button>
            </span>
          </div>
        </div>

        <div class="ib-pop-section">
          <div class="ib-brush-grid">
            ${BRUSH_TYPES.map((b) => `
              <button type="button" class="ib-brush ${st.brush === b.id ? 'is-active' : ''}" data-pop-brush="${b.id}">
                ${icon(b.icon)}<span>${b.label}</span>
              </button>
            `).join('')}
          </div>
        </div>

        <div class="ib-pop-section">
          <div class="ib-size-row" style="--c:${escapeHTML(st.color)}">
            ${presets.map((pw, idx) => {
              const dotSz = [4, 6, 9, 13][idx] || 8;
              return `<button type="button" class="ib-size ${Math.abs(st.width - pw) < 0.25 ? 'is-active' : ''}" style="--s:${dotSz}px" data-pop-size="${pw}" title="${pw} pt"><i></i></button>`;
            }).join('')}
            <div class="ib-slider" style="--v:${wPct}%">
              <div class="ib-slider__track"><i class="ib-slider__fill"></i><i class="ib-slider__thumb"></i></div>
              <input type="range" id="pop-width-slider" min="${minW}" max="${maxW}" step="0.1" value="${st.width}" />
            </div>
            <span class="ib-slider__value" id="pop-width-val">${st.width.toFixed(1)} pt</span>
          </div>

          <div class="ib-pop-row" style="margin-top:8px">
            <span class="ib-pop-label">不透明度</span>
            <div class="ib-slider" style="--v:${opPct}%">
              <div class="ib-slider__track"><i class="ib-slider__fill"></i><i class="ib-slider__thumb"></i></div>
              <input type="range" id="pop-opacity-slider" min="0.15" max="1" step="0.01" value="${st.opacity}" />
            </div>
            <span class="ib-slider__value" id="pop-opacity-val">${Math.round(st.opacity * 100)}%</span>
          </div>

          <div class="ib-seg ib-seg--block" style="margin-top:8px">
            <button type="button" class="ib-seg__item ${st.dash === 'solid' ? 'is-active' : ''}" data-pop-dash="solid" title="实线">
              <svg class="ib-linestyle" viewBox="0 0 34 2"><path d="M1 1h32" stroke="currentColor" stroke-width="2" stroke-linecap="round"/></svg>
            </button>
            <button type="button" class="ib-seg__item ${st.dash === 'dashed' ? 'is-active' : ''}" data-pop-dash="dashed" title="虚线">
              <svg class="ib-linestyle" viewBox="0 0 34 2"><path d="M1 1h32" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-dasharray="6 5"/></svg>
            </button>
            <button type="button" class="ib-seg__item ${st.dash === 'dotted' ? 'is-active' : ''}" data-pop-dash="dotted" title="点线">
              <svg class="ib-linestyle" viewBox="0 0 34 2"><path d="M1 1h32" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-dasharray="0 5"/></svg>
            </button>
          </div>
        </div>

        <div class="ib-pop-section">
          <div class="ib-swatches">
            ${palette.slice(0, 16).map((sw) => `
              <button type="button" class="ib-swatch ${sw.light ? 'ib-swatch--light' : ''} ${st.color.toLowerCase() === sw.hex.toLowerCase() ? 'is-active' : ''}"
                style="--c:${sw.hex}" data-pop-color="${sw.hex}" title="${sw.name}"></button>
            `).join('')}
          </div>
          <div class="ib-pop-row" style="margin-top:10px">
            <label class="studio-colorwheel-wrap">
              <i class="ib-colorwheel"></i>
              <input type="color" id="pop-custom-color" value="${escapeHTML(st.color)}" />
              <span class="ib-pop-label" style="color:var(--ib-text-secondary)">自定义</span>
              <span class="ib-mono" id="pop-color-hex" style="font-size:11px;color:var(--ib-text-tertiary)">${escapeHTML(st.color.toUpperCase())}</span>
            </label>
            <button type="button" class="ib-btn ib-btn--sm" id="pop-add-fav">${icon('star')}加入收藏笔条</button>
          </div>
        </div>
      `;
    } else if (this.openPopover === 'eraser') {
      const er = this.toolStyles.eraser;
      const pct = Math.round(((er.radius - 6) / (48 - 6)) * 100);
      inner = `
        <div class="ib-pop-section">
          <div class="ib-pop-row"><span class="ib-pop-title">橡皮擦</span></div>
          <div class="ib-seg ib-seg--block" style="margin-top:8px">
            <button type="button" class="ib-seg__item ${er.mode === 'partial' ? 'is-active' : ''}" data-er-mode="partial">${icon('eraser-partial')}部分擦除</button>
            <button type="button" class="ib-seg__item ${er.mode === 'whole' ? 'is-active' : ''}" data-er-mode="whole">${icon('eraser-whole')}整笔擦除</button>
          </div>
        </div>
        <div class="ib-pop-section">
          <div class="ib-pop-row">
            <span class="ib-pop-label">擦除半径</span>
            <div class="ib-slider" style="--v:${pct}%">
              <div class="ib-slider__track"><i class="ib-slider__fill"></i><i class="ib-slider__thumb"></i></div>
              <input type="range" id="pop-er-radius" min="6" max="48" step="1" value="${er.radius}" />
            </div>
            <span class="ib-slider__value" id="pop-er-val">${er.radius} px</span>
          </div>
        </div>
        <div class="ib-pop-section">
          <button type="button" class="ib-btn ib-btn--block" id="pop-clear-layer" style="color:var(--ib-danger)">${icon('trash')}清空当前图层全部笔迹</button>
        </div>
      `;
    } else if (this.openPopover === 'tape') {
      const tp = this.toolStyles.tape;
      const pct = Math.round(((tp.width - 16) / (56 - 16)) * 100);
      inner = `
        <div class="ib-pop-section">
          <div class="ib-pop-row"><span class="ib-pop-title">记忆胶带</span><span class="ib-pop-label">点击已贴胶带即可揭晓 / 盖回</span></div>
          <div class="studio-tape-grid" style="margin-top:10px">
            ${TAPE_STYLES.map((ts) => `
              <button type="button" class="studio-tape-chip ${tp.styleId === ts.id ? 'is-active' : ''}"
                style="--tape-bg:${ts.bg};--tape-stripe:${ts.stripe};--tape-ink:${ts.ink}"
                data-tape-style="${ts.id}">${ts.name}</button>
            `).join('')}
          </div>
        </div>
        <div class="ib-pop-section">
          <div class="ib-pop-row">
            <span class="ib-pop-label">胶带宽度</span>
            <div class="ib-slider" style="--v:${pct}%">
              <div class="ib-slider__track"><i class="ib-slider__fill"></i><i class="ib-slider__thumb"></i></div>
              <input type="range" id="pop-tape-width" min="16" max="56" step="2" value="${tp.width}" />
            </div>
            <span class="ib-slider__value" id="pop-tape-val">${tp.width} px</span>
          </div>
        </div>
        <div class="ib-pop-section" style="display:flex;gap:8px">
          <button type="button" class="ib-btn ib-btn--sm" style="flex:1" id="pop-tapes-reveal">揭晓全部胶带</button>
          <button type="button" class="ib-btn ib-btn--sm" style="flex:1" id="pop-tapes-cover">盖上全部胶带</button>
        </div>
      `;
    } else if (this.openPopover === 'laser') {
      const ls = this.toolStyles.laser;
      inner = `
        <div class="ib-pop-section">
          <div class="ib-pop-row"><span class="ib-pop-title">演示激光笔</span><span class="ib-pop-label">不污染持久笔迹</span></div>
          <div class="ib-seg ib-seg--block" style="margin-top:8px">
            <button type="button" class="ib-seg__item ${ls.mode === 'dot' ? 'is-active' : ''}" data-ls-mode="dot">${icon('laser-dot')}聚焦光点</button>
            <button type="button" class="ib-seg__item ${ls.mode === 'trail' ? 'is-active' : ''}" data-ls-mode="trail">${icon('laser-trail')}1.5 s 渐隐拖尾</button>
          </div>
        </div>
        <div class="ib-pop-section">
          <div style="display:flex;justify-content:space-between;padding:2px 8px">
            ${LASER_COLORS.map((lc) => `
              <button type="button" class="ib-swatch ${ls.color === lc.hex ? 'is-active' : ''}" style="--c:${lc.hex}" data-ls-color="${lc.hex}" title="${lc.name}"></button>
            `).join('')}
          </div>
        </div>
      `;
    } else if (this.openPopover === 'text') {
      const tx = this.toolStyles.text;
      const pct = Math.round(((tx.fontSize - 12) / (42 - 12)) * 100);
      inner = `
        <div class="ib-pop-section">
          <div class="ib-pop-row"><span class="ib-pop-title">文本框工具</span><span class="ib-pop-label">支持 $LaTeX$ 离线渲染</span></div>
          <div class="ib-pop-row" style="margin-top:8px">
            <span class="ib-pop-label">字号</span>
            <div class="ib-slider" style="--v:${pct}%">
              <div class="ib-slider__track"><i class="ib-slider__fill"></i><i class="ib-slider__thumb"></i></div>
              <input type="range" id="pop-tx-size" min="12" max="42" step="1" value="${tx.fontSize}" />
            </div>
            <span class="ib-slider__value" id="pop-tx-val">${tx.fontSize} px</span>
          </div>
          <div class="ib-swatches" style="margin-top:10px">
            ${PEN_PALETTE.slice(0, 8).map((sw) => `
              <button type="button" class="ib-swatch ${tx.color === sw.hex ? 'is-active' : ''}" style="--c:${sw.hex}" data-tx-color="${sw.hex}" title="${sw.name}"></button>
            `).join('')}
          </div>
        </div>
      `;
    } else if (this.openPopover === 'share') {
      const canPush = this.note.type === 'html' || this.note.type === 'pdf';
      inner = `
        <div class="ib-pop-section"><div class="ib-pop-title">分享与导出</div></div>
        <div class="ib-pop-section studio-menu-list">
          <button type="button" class="studio-menu-item" id="pop-export-png">${icon('share')}<span>导出高清合成 PNG</span><small>含笔迹/胶带</small></button>
          <button type="button" class="studio-menu-item" id="pop-export-json">${icon('copy')}<span>导出笔记数据备份 (.json)</span></button>
          <button type="button" class="studio-menu-item" id="pop-push-ipad" ${canPush ? '' : 'style="opacity:.5"'}>${icon('lan-push')}<span>一键推送当前课件到 iPad</span><small>8421</small></button>
        </div>
      `;
    } else if (this.openPopover === 'insert') {
      inner = `
        <div class="ib-pop-section"><div class="ib-pop-title">插入与导入</div></div>
        <div class="ib-pop-section studio-menu-list">
          <button type="button" class="studio-menu-item" id="pop-ins-img">${icon('insert')}<span>插入本地图片到画布</span></button>
          <button type="button" class="studio-menu-item" id="pop-ins-course">${icon('import')}<span>导入 HTML / PDF / ZIP 或局域网 URL</span></button>
          <button type="button" class="studio-menu-item" id="pop-ins-page">${icon('pages')}<span>${this.noteData.docType === 'paper' ? '新增空白笔记页' : '新增空白草稿图层'}</span></button>
        </div>
      `;
    } else if (this.openPopover === 'projection') {
      const pr = this.settings.projection;
      const extOpen = this.broadcaster.isExternalWindowOpen;
      inner = `
        <div class="ib-pop-section">
          <div class="ib-pop-row">
            <span class="ib-pop-title">投屏比例对齐预览</span>
            <span class="ib-pop-label">${extOpen ? '外接窗口同步中' : '就绪'}</span>
          </div>
        </div>
        <div class="ib-pop-section">
          <div class="ib-pop-row">
            <span class="ib-pop-label">目标比例</span>
            <select class="ib-select" id="pop-proj-ratio">
              ${PROJECTION_RATIOS.map((r) => `<option value="${r.id}" ${pr.ratioId === r.id ? 'selected' : ''}>${r.label}</option>`).join('')}
            </select>
          </div>
          ${pr.ratioId === 'custom' ? `
          <div class="ib-pop-row" style="margin-top:8px">
            <span class="ib-pop-label">自定义宽高</span>
            <div style="display:flex;align-items:center;gap:6px">
              <div class="ib-input" style="width:62px"><input type="number" id="pop-proj-cw" value="${pr.customW}" min="1" max="50" /></div>
              <span>:</span>
              <div class="ib-input" style="width:62px"><input type="number" id="pop-proj-ch" value="${pr.customH}" min="1" max="50" /></div>
            </div>
          </div>` : ''}
          <div class="ib-seg ib-seg--block" style="margin-top:10px">
            <button type="button" class="ib-seg__item ${pr.alignMode === 'fitToProjectorAspect' ? 'is-active' : ''}" data-palign="fitToProjectorAspect">贴合投影比例</button>
            <button type="button" class="ib-seg__item ${pr.alignMode === 'fullPage' ? 'is-active' : ''}" data-palign="fullPage">全页</button>
          </div>
          <div class="ib-pop-row" style="margin-top:10px">
            <span class="ib-pop-label" style="color:var(--ib-text-primary)">显示对齐视口框</span>
            <button type="button" class="ib-switch ${pr.showFrame ? 'is-on' : ''}" id="pop-proj-frame"></button>
          </div>
          <div class="ib-pop-row" style="margin-top:6px">
            <span class="ib-pop-label" style="color:var(--ib-text-primary)">框外柔和压暗</span>
            <button type="button" class="ib-switch ${pr.dimOutside ? 'is-on' : ''}" id="pop-proj-dim"></button>
          </div>
        </div>
        <div class="ib-pop-section" style="display:flex;gap:8px">
          <button type="button" class="ib-btn ib-btn--primary ib-btn--block" id="pop-proj-window">
            ${icon('projector')}${extOpen ? '聚焦外接投屏窗口' : '打开纯净外接投屏窗口'}
          </button>
          ${extOpen ? `<button type="button" class="ib-btn" id="pop-proj-stop" style="color:var(--ib-danger)">停止</button>` : ''}
        </div>
      `;
    } else if (this.openPopover === 'favorites') {
      inner = `
        <div class="ib-pop-section">
          <div class="ib-pop-row">
            <span class="ib-pop-title">收藏笔速切（${this.favorites.length} / 12）</span>
            <button type="button" class="ib-btn ib-btn--sm" id="pop-fav-add-now">${icon('plus', 'ib-icon--xs')}收藏当前笔</button>
          </div>
        </div>
        <div class="ib-pop-section">
          <div class="studio-fav-pop-grid">
            ${this.favorites.map((fav) => {
              const isAct = fav.id === this.activeFavId;
              const cls = fav.tool === 'highlighter' ? 'ib-fav--hl' : fav.tool === 'pencil' ? 'ib-fav--pencil' : '';
              const dotPx = fav.tool === 'highlighter'
                ? Math.max(5, Math.min(11, Math.round(fav.width * 0.42)))
                : Math.max(4, Math.min(14, Math.round(fav.width * 2.2 + 2)));
              return `
                <button type="button" class="ib-fav ${cls} ${isAct ? 'is-active' : ''}" data-pop-fav="${escapeHTML(fav.id)}"
                  style="--c:${escapeHTML(fav.color)};--size:${dotPx}px"
                  title="${escapeHTML(fav.brush)} · ${fav.width} pt（右键移除）">
                  <i class="ib-fav__dot"></i>
                </button>
              `;
            }).join('')}
          </div>
        </div>
      `;
    }

    host.innerHTML = `<div class="ib-popover" style="${posStyle}">${inner}</div>`;
    this.positionPopoverElement(host.firstElementChild);
    this.bindPopoverEvents(host);
  }

  positionPopoverElement(popEl) {
    if (!popEl || !this.isFullscreen) return;
    const tb = this.els.floatingToolboxHost?.querySelector('#ed-floating-toolbox');
    const anchor = this.popoverAnchorRect;
    const popW = popEl.offsetWidth || 328;
    const popH = popEl.offsetHeight || 280;
    const pad = 12;
    const gap = 12;

    if (!tb || !anchor) return;
    const stageRect = this.els.stage.getBoundingClientRect();
    const tbRect = tb.getBoundingClientRect();
    const tbLeft = tbRect.left - stageRect.left;
    const tbTop = tbRect.top - stageRect.top;
    const tbRight = tbRect.right - stageRect.left;
    const tbBottom = tbRect.bottom - stageRect.top;
    const isVert = tb.classList.contains('is-vertical');

    popEl.classList.remove('ib-popover--above', 'ib-popover--floating');

    let left;
    let top;
    if (isVert) {
      popEl.classList.add('ib-popover--floating');
      const onLeft = (tbLeft + tbRight) * 0.5 < this.stageWidth * 0.5;
      left = onLeft ? tbRight + gap : tbLeft - popW - gap;
      top = anchor.cy - popH * 0.5;
    } else {
      const onBottom = (tbTop + tbBottom) * 0.5 > this.stageHeight * 0.5;
      left = anchor.cx - popW * 0.5;
      if (onBottom) {
        top = tbTop - popH - gap;
        popEl.classList.add('ib-popover--above');
      } else {
        top = tbBottom + gap;
      }
    }

    left = Math.max(pad, Math.min(this.stageWidth - popW - pad, left));
    top = Math.max(pad, Math.min(this.stageHeight - popH - pad, top));
    const caretX = Math.max(24, Math.min(popW - 24, anchor.cx - left));

    popEl.style.left = `${Math.round(left)}px`;
    popEl.style.top = `${Math.round(top)}px`;
    popEl.style.setProperty('--caret-x', `${Math.round(caretX)}px`);
  }

  bindPopoverEvents(host) {
    if (['pen', 'pencil', 'highlighter'].includes(this.openPopover)) {
      const t = this.openPopover;
      const st = this.toolStyles[t];
      host.querySelector('#pop-pressure-toggle')?.addEventListener('click', () => {
        st.pressure = !st.pressure;
        this.rememberToolStyles();
        this.renderPopover();
      });
      host.querySelectorAll('[data-pop-brush]').forEach((b) => {
        b.addEventListener('click', () => {
          const kind = b.dataset.popBrush;
          if (!Object.hasOwn(this.brushStyles, kind)) return;
          const tool = ['pencil', 'highlighter'].includes(kind) ? kind : 'pen';
          this.toolStyles[tool] = this.brushStyles[kind];
          this.tool = this.lastDrawTool = this.openPopover = tool;
          this.activeFavId = null;
          this.rememberToolStyles();
          this.updateToolbarActiveStates();
          this.renderPopover();
        });
      });
      host.querySelectorAll('[data-pop-size]').forEach((b) => {
        b.addEventListener('click', () => {
          st.width = Number(b.dataset.popSize);
          this.rememberToolStyles();
          this.renderPopover();
        });
      });
      host.querySelector('#pop-width-slider')?.addEventListener('input', (e) => {
        st.width = Number(e.target.value);
        this.rememberToolStyles();
        const pct = Math.round(((st.width - MIN_INK_WIDTH) / (MAX_INK_WIDTH - MIN_INK_WIDTH)) * 100);
        e.target.closest('.ib-slider').style.setProperty('--v', `${pct}%`);
        host.querySelector('#pop-width-val').textContent = `${st.width.toFixed(1)} pt`;
      });
      host.querySelector('#pop-opacity-slider')?.addEventListener('input', (e) => {
        st.opacity = Number(e.target.value);
        this.rememberToolStyles();
        const pct = Math.round(((st.opacity - 0.15) / 0.85) * 100);
        e.target.closest('.ib-slider').style.setProperty('--v', `${pct}%`);
        host.querySelector('#pop-opacity-val').textContent = `${Math.round(st.opacity * 100)}%`;
      });
      host.querySelectorAll('[data-pop-dash]').forEach((b) => {
        b.addEventListener('click', () => {
          st.dash = b.dataset.popDash;
          this.rememberToolStyles();
          this.renderPopover();
        });
      });
      host.querySelectorAll('[data-pop-color]').forEach((b) => {
        b.addEventListener('click', () => {
          st.color = b.dataset.popColor;
          this.rememberToolStyles();
          this.updateToolbarActiveStates();
          this.renderPopover();
        });
      });
      host.querySelector('#pop-custom-color')?.addEventListener('input', (e) => {
        st.color = e.target.value;
        this.rememberToolStyles();
        host.querySelector('#pop-color-hex').textContent = st.color.toUpperCase();
        host.querySelector('.ib-size-row')?.style.setProperty('--c', st.color);
        host.querySelectorAll('.ib-swatch.is-active').forEach((sw) => sw.classList.remove('is-active'));
        this.updateToolbarActiveStates();
      });
      host.querySelector('#pop-add-fav')?.addEventListener('click', () => {
        this.addCurrentToFavorites();
      });
    } else if (this.openPopover === 'eraser') {
      host.querySelectorAll('[data-er-mode]').forEach((b) => {
        b.addEventListener('click', () => {
          this.toolStyles.eraser.mode = b.dataset.erMode;
          this.rememberToolStyles();
          this.updateToolbarActiveStates();
          this.renderPopover();
        });
      });
      host.querySelector('#pop-er-radius')?.addEventListener('input', (e) => {
        const val = Number(e.target.value);
        this.toolStyles.eraser.radius = val;
        this.rememberToolStyles();
        const pct = Math.round(((val - 6) / 42) * 100);
        e.target.closest('.ib-slider').style.setProperty('--v', `${pct}%`);
        host.querySelector('#pop-er-val').textContent = `${val} px`;
      });
      host.querySelector('#pop-clear-layer')?.addEventListener('click', () => {
        this.clearCurrentLayer();
        this.closePopovers();
      });
    } else if (this.openPopover === 'tape') {
      host.querySelectorAll('[data-tape-style]').forEach((b) => {
        b.addEventListener('click', () => {
          this.toolStyles.tape.styleId = b.dataset.tapeStyle;
          this.rememberToolStyles();
          this.renderPopover();
        });
      });
      host.querySelector('#pop-tape-width')?.addEventListener('input', (e) => {
        const val = Number(e.target.value);
        this.toolStyles.tape.width = val;
        this.rememberToolStyles();
        const pct = Math.round(((val - 16) / 40) * 100);
        e.target.closest('.ib-slider').style.setProperty('--v', `${pct}%`);
        host.querySelector('#pop-tape-val').textContent = `${val} px`;
      });
      host.querySelector('#pop-tapes-reveal')?.addEventListener('click', () => this.setAllTapesRevealed(true));
      host.querySelector('#pop-tapes-cover')?.addEventListener('click', () => this.setAllTapesRevealed(false));
    } else if (this.openPopover === 'laser') {
      host.querySelectorAll('[data-ls-mode]').forEach((b) => {
        b.addEventListener('click', () => {
          this.toolStyles.laser.mode = b.dataset.lsMode;
          this.rememberToolStyles();
          this.updateToolbarActiveStates();
          this.renderPopover();
        });
      });
      host.querySelectorAll('[data-ls-color]').forEach((b) => {
        b.addEventListener('click', () => {
          this.toolStyles.laser.color = b.dataset.lsColor;
          this.rememberToolStyles();
          this.renderPopover();
        });
      });
    } else if (this.openPopover === 'text') {
      host.querySelector('#pop-tx-size')?.addEventListener('input', (e) => {
        const val = Number(e.target.value);
        this.toolStyles.text.fontSize = val;
        this.rememberToolStyles();
        const pct = Math.round(((val - 12) / 30) * 100);
        e.target.closest('.ib-slider').style.setProperty('--v', `${pct}%`);
        host.querySelector('#pop-tx-val').textContent = `${val} px`;
      });
      host.querySelectorAll('[data-tx-color]').forEach((b) => {
        b.addEventListener('click', () => {
          this.toolStyles.text.color = b.dataset.txColor;
          this.rememberToolStyles();
          this.renderPopover();
        });
      });
    } else if (this.openPopover === 'share') {
      host.querySelector('#pop-export-png')?.addEventListener('click', () => {
        this.closePopovers();
        this.exportCompositePNG();
      });
      host.querySelector('#pop-export-json')?.addEventListener('click', () => {
        this.closePopovers();
        this.exportNoteJSON();
      });
      host.querySelector('#pop-push-ipad')?.addEventListener('click', () => {
        this.closePopovers();
        if (this.note.type === 'html' || this.note.type === 'pdf') {
          this.cb.onPushNote(this.note);
        } else {
          this.cb.showToast('纸张笔记请先点击「导出高清合成 PNG」，HTML/PDF 课件可直接一键推给 iPad');
        }
      });
    } else if (this.openPopover === 'insert') {
      host.querySelector('#pop-ins-img')?.addEventListener('click', () => {
        this.closePopovers();
        this.els.imageInput.click();
      });
      host.querySelector('#pop-ins-course')?.addEventListener('click', () => {
        this.closePopovers();
        this.cb.onOpenImport();
      });
      host.querySelector('#pop-ins-page')?.addEventListener('click', () => {
        this.closePopovers();
        this.addBlankPageOrLayer();
      });
    } else if (this.openPopover === 'projection') {
      const pr = this.settings.projection;
      host.querySelector('#pop-proj-ratio')?.addEventListener('change', (e) => {
        pr.ratioId = e.target.value;
        pr.showFrame = true;
        this.cb.onUpdateSettings(this.settings);
        this.updateProjectionFrame();
        this.broadcastProjectionState();
        this.renderPopover();
      });
      host.querySelector('#pop-proj-cw')?.addEventListener('input', (e) => {
        pr.customW = Math.max(1, Number(e.target.value) || 16);
        this.cb.onUpdateSettings(this.settings);
        this.updateProjectionFrame();
        this.broadcastProjectionState();
      });
      host.querySelector('#pop-proj-ch')?.addEventListener('input', (e) => {
        pr.customH = Math.max(1, Number(e.target.value) || 9);
        this.cb.onUpdateSettings(this.settings);
        this.updateProjectionFrame();
        this.broadcastProjectionState();
      });
      host.querySelectorAll('[data-palign]').forEach((b) => {
        b.addEventListener('click', () => {
          pr.alignMode = b.dataset.palign;
          pr.showFrame = true;
          this.cb.onUpdateSettings(this.settings);
          this.updateProjectionFrame();
          this.broadcastProjectionState();
          this.renderPopover();
        });
      });
      host.querySelector('#pop-proj-frame')?.addEventListener('click', () => {
        pr.showFrame = !pr.showFrame;
        this.cb.onUpdateSettings(this.settings);
        this.updateProjectionFrame();
        this.updateToolbarActiveStates();
        this.renderPopover();
      });
      host.querySelector('#pop-proj-dim')?.addEventListener('click', () => {
        pr.dimOutside = !pr.dimOutside;
        this.cb.onUpdateSettings(this.settings);
        this.updateProjectionFrame();
        this.renderPopover();
      });
      host.querySelector('#pop-proj-window')?.addEventListener('click', () => {
        this.openExternalProjector();
        this.closePopovers();
      });
      host.querySelector('#pop-proj-stop')?.addEventListener('click', () => {
        this.broadcaster.closeExternalWindow();
        this.updateToolbarActiveStates();
        this.renderPopover();
      });
    } else if (this.openPopover === 'favorites') {
      host.querySelector('#pop-fav-add-now')?.addEventListener('click', () => {
        this.addCurrentToFavorites();
        this.renderPopover();
      });
      host.querySelectorAll('[data-pop-fav]').forEach((btn) => {
        btn.addEventListener('click', () => {
          const fav = this.favorites.find((f) => f.id === btn.dataset.popFav);
          if (fav) {
            this.applyFavoriteSlot(fav);
            this.closePopovers();
          }
        });
        btn.addEventListener('contextmenu', (e) => {
          e.preventDefault();
          this.removeFavoriteSlot(btn.dataset.popFav);
          this.renderPopover();
        });
      });
    }
  }

  // ---------- 210px Apple Pencil Pro 轻捏环形工具盘 ----------

  openRadialPalette(stageX, stageY) {
    const pad = 114;
    this.radial.x = Math.max(pad, Math.min(this.stageWidth - pad, stageX));
    this.radial.y = Math.max(pad, Math.min(this.stageHeight - pad, stageY));
    this.radial.visible = true;
    this.renderRadialPalette();
  }

  renderRadialPalette() {
    this.radialControls?.cancel();
    this.radialControls = null;
    const host = this.els.radialHost;
    if (!host) return;
    if (!this.radial.visible) {
      host.innerHTML = '';
      return;
    }

    const target = ['pen', 'pencil', 'highlighter'].includes(this.tool) ? this.tool : this.lastDrawTool;
    const activeStyle = this.toolStyles[target] || this.toolStyles.pen;
    const colors6 = this.settings.theme === 'dark' ? RADIAL_QUICK_COLORS_DARK : RADIAL_QUICK_COLORS_LIGHT;

    host.innerHTML = `
      <div class="ib-radial" id="ed-radial" style="left:${Math.round(this.radial.x)}px;top:${Math.round(this.radial.y)}px;">
        <i class="ib-radial__sector-hl" id="ed-radial-hl" style="--a:${this.radial.hoverSector * 45}deg"></i>
        <button type="button" class="ib-radial__item ${this.tool === 'pen' ? 'is-active is-current' : ''}" style="--i:0" data-rad="pen" data-sec="0" title="钢笔">${icon('pen')}</button>
        <button type="button" class="ib-radial__item ${this.tool === 'pencil' ? 'is-active is-current' : ''}" style="--i:1" data-rad="pencil" data-sec="1" title="铅笔">${icon('pencil')}</button>
        <button type="button" class="ib-radial__item ${this.tool === 'highlighter' ? 'is-active is-current' : ''}" style="--i:2" data-rad="highlighter" data-sec="2" title="荧光笔">${icon('highlighter')}</button>
        <button type="button" class="ib-radial__item ${this.tool === 'eraser' ? 'is-active is-current' : ''}" style="--i:3" data-rad="eraser" data-sec="3" title="${this.toolStyles.eraser.mode === 'whole' ? '整笔擦除' : '部分擦除'}">${icon(this.toolStyles.eraser.mode === 'whole' ? 'eraser-whole' : 'eraser-partial')}</button>
        <span class="ib-radial__item" style="--i:4" data-sec="4">
          <span class="ib-radial__colors">
            ${colors6.map((c) => `<i class="${activeStyle.color.toLowerCase() === c.toLowerCase() ? 'is-active' : ''}" style="--c:${c};cursor:pointer" data-rad-color="${c}"></i>`).join('')}
          </span>
        </span>
        <button type="button" class="ib-radial__item ${this.tool === 'lasso' ? 'is-active is-current' : ''}" style="--i:5" data-rad="lasso" data-sec="5" title="套索">${icon('lasso')}</button>
        <button type="button" class="ib-radial__item ${this.tool === 'laser' ? 'is-active is-current' : ''}" style="--i:6" data-rad="laser" data-sec="6" title="激光笔">${icon('laser-dot')}</button>
        <button type="button" class="ib-radial__item" style="--i:7" data-rad="undo" data-sec="7" title="点按撤销，长按后逆时针撤销、顺时针重做">${icon('undo')}</button>
        <div class="ib-radial__center" title="上下滑动调节笔宽" style="--c:${escapeHTML(activeStyle.color)}">
          <i class="ib-radial__preview"></i>
          <span class="ib-radial__meta"></span>
        </div>
        <div class="studio-width-meter" aria-hidden="true">
          <span class="studio-width-meter__value"></span>
          <i class="studio-width-meter__track"></i>
          <span class="studio-width-meter__sample"><i></i></span>
        </div>
        <div class="studio-history-dial" role="status">
          <i class="studio-history-dial__pointer"></i>
          <span>${icon('undo', 'ib-icon--xs')}逆时针撤销</span>
          <strong></strong>
          <span>顺时针重做${icon('redo', 'ib-icon--xs')}</span>
        </div>
      </div>
    `;

    const radEl = host.querySelector('#ed-radial');
    const hlEl = host.querySelector('#ed-radial-hl');
    this.radialControls = bindRadialAdjustments(radEl, {
      style: activeStyle,
      commitWidth: (width) => {
        activeStyle.width = width;
        this.rememberToolStyles();
        if (this.openPopover === target) this.renderPopover();
      },
      layerKey: () => this.getActiveLayerKey(),
      moveHistory: (steps) => this.moveHistory(steps),
    });

    radEl.querySelectorAll('[data-sec]').forEach((item) => {
      item.addEventListener('pointerenter', () => {
        const sec = Number(item.dataset.sec);
        this.radial.hoverSector = sec;
        hlEl.style.setProperty('--a', `${sec * 45}deg`);
      });
    });

    radEl.querySelectorAll('[data-rad]').forEach((btn) => {
      btn.addEventListener('click', (e) => {
        e.stopPropagation();
        const act = btn.dataset.rad;
        if (act === 'undo') {
          this.undo();
        } else {
          this.selectTool(act);
        }
        this.radial.visible = false;
        this.renderRadialPalette();
      });
    });

    radEl.querySelectorAll('[data-rad-color]').forEach((dot) => {
      dot.addEventListener('click', (e) => {
        e.stopPropagation();
        const c = dot.dataset.radColor;
        this.toolStyles[target].color = c;
        this.rememberToolStyles();
        this.selectTool(target);
        this.radial.visible = false;
        this.renderRadialPalette();
      });
    });
  }

  // 长按已画好的图形后才进入编辑。拖动期间只替换渲染预览，抬笔时一次提交，取消不动原笔迹或撤销栈。
  clearShapePress() {
    if (this.shapePress) clearTimeout(this.shapePress.timer);
    this.shapePress = null;
  }

  clearShapeEdit(redraw = true) {
    if (!this.shapePress && !this.shapeEdit) return;
    if (this.shapePress || this.shapeDrag) {
      this.clearSnapTimer();
      this.isDrawing = false;
      this.activePointerId = null;
      this.activeStroke = null;
      this.lasso.drawingPoints = [];
    }
    this.clearShapePress();
    this.shapeEdit = null;
    this.shapeDrag = null;
    if (redraw) {
      this.renderInk();
      this.renderLiveOverlay();
    }
  }

  armShapePress(e, dismissTap) {
    const layer = this.getActiveLayer();
    if (!layer.strokes?.length) return;
    const hold = { x: e.clientX, y: e.clientY, layer, dismissTap };
    this.shapePress = hold;
    hold.timer = setTimeout(() => {
      if (this.shapePress !== hold || this.isDestroyed || !this.isDrawing || this.getActiveLayer() !== layer) return;
      const world = this.clientToWorld(hold.x, hold.y);
      const { clipRect, scale } = this.getWorldTransform();
      if (clipRect && (world.localX < clipRect.x || world.localX >= clipRect.x + clipRect.width ||
          world.localY < clipRect.y || world.localY >= clipRect.y + clipRect.height)) return;
      const hit = findEditableStroke(layer.strokes, this.getScrollRegions(), world, scale);
      if (!hit) return;
      this.clearShapePress();
      this.clearSnapTimer();
      this.activeStroke = null;
      this.lasso.drawingPoints = [];
      this.shapeEdit = { layer, stroke: hit.stroke, geometry: hit.geometry };
      this.shapeDrag = { index: hitHandle(hit.geometry, hit.local, scale), origin: hit.local };
      this.renderLiveOverlay();
      this.cb.showToast('拖动蓝色控制点调整图形，轻点空白处完成');
    }, 450);
  }

  moveShapeHandle(pt) {
    const drag = this.shapeDrag;
    if (!drag || drag.index < 0) return;
    const { layer, stroke, geometry } = this.shapeEdit;
    const pos = itemPlacement(stroke, this.getScrollRegions());
    if (!pos || layer !== this.getActiveLayer() || !layer.strokes.includes(stroke)) {
      this.clearShapeEdit();
      return;
    }
    const dx = pt.x - pos.dx - drag.origin.x, dy = pt.y - pos.dy - drag.origin.y;
    if (Math.hypot(dx, dy) * this.getWorldTransform().scale < 1.5) {
      if (drag.preview) {
        drag.preview = drag.geometry = null;
        this.renderInk();
      }
      return;
    }
    const handle = geometry.handles[drag.index];
    const target = { x: handle.x + dx, y: handle.y + dy };
    if (pos.rect) {
      const { x, y, width, height } = pos.rect;
      target.x = Math.max(x - pos.dx, Math.min(x + width - pos.dx - 0.01, target.x));
      target.y = Math.max(y - pos.dy, Math.min(y + height - pos.dy - 0.01, target.y));
    }
    const preview = reshapeStroke(stroke, geometry, drag.index, target);
    const next = preview && editableGeometry(preview);
    if (!next) return;
    drag.preview = preview;
    drag.geometry = next;
    this.renderInk();
  }

  finishShapeDrag(e) {
    if (e.type === 'pointerup') this.moveShapeHandle(this.clientToWorld(e.clientX, e.clientY));
    if (!this.shapeEdit) return;
    const { layer, stroke } = this.shapeEdit;
    const index = layer.strokes.indexOf(stroke);
    const drag = this.shapeDrag;
    this.shapeDrag = null;
    if (e.type === 'pointerup' && drag.preview && layer === this.getActiveLayer() && index >= 0) {
      this.pushUndoSnapshot();
      layer.strokes[index] = drag.preview;
      this.shapeEdit = { layer, stroke: drag.preview, geometry: drag.geometry };
      this.persistNoteData();
      this.broadcastProjectionState();
    }
    this.renderInk();
  }

  // ---------- 指针事件处理（书写 / 压感 / 倾角 / 滚转 / 吸附 / 擦除 / 胶带 / 套索 / 激光笔 / 文本框） ----------

  bindCanvasPointerEvents() {
    const inkHost = this.els.inkHost;

    // 在整个舞台追踪指针舞台坐标，确保纸张居中模式下按 Q / E 环形盘精准锚定光标位置
    this.els.stage.addEventListener('pointermove', (e) => {
      this.hoverStagePoint = this.clientToStage(e.clientX, e.clientY);
    }, { passive: true });

    // 在 HTML 课件笔写模式下，双指滚轮平滑穿透至底层 iframe 滚动（兼容带 id 与无 id 内部舞台容器）
    inkHost.addEventListener('wheel', (e) => {
      if (this.noteData.docType === 'paper') return;
      if (e.ctrlKey || e.metaKey) return;
      try {
        const iframe = this.els.courseIframe;
        const idoc = iframe?.contentDocument;
        const iwin = iframe?.contentWindow;
        if (!idoc || !iwin) return;
        const vp = this.bridgeViewport;
        const worldPt = this.clientToWorld(e.clientX, e.clientY);
        const region = regionAt(vp.scrollRegions, worldPt);
        if (region || !vp.isDocumentScroll) {
          let el = region ? iwin.__inkBridgeResolveScrollRegion?.(region.containerId)
            : resolveScrollContainerInDoc(idoc, vp.containerId);
          // 若命中的是右侧固定/粘性非滚动栏，或嵌套子栏已滚至边界，则向上寻找可实际滚动的祖先容器
          while (el && el !== idoc.documentElement && el !== idoc.body) {
            const st = iwin.getComputedStyle(el);
            const canY = /^(auto|scroll|overlay)$/.test(st.overflowY) && el.scrollHeight > el.clientHeight + 1;
            const canX = /^(auto|scroll|overlay)$/.test(st.overflowX) && el.scrollWidth > el.clientWidth + 1;
            if ((canY && Math.abs(e.deltaY) >= Math.abs(e.deltaX)) || (canX && Math.abs(e.deltaX) > Math.abs(e.deltaY)) || canY || canX) {
              el.scrollBy(e.deltaX, e.deltaY);
              e.preventDefault();
              return;
            }
            el = el.parentElement;
          }
        }
        iwin.scrollBy(e.deltaX, e.deltaY);
        e.preventDefault();
      } catch (_) {}
    }, { passive: false });

    // 右键呼出 Apple Pencil Pro 轻捏环形工具盘
    inkHost.addEventListener('contextmenu', (e) => {
      e.preventDefault();
      if (e.pointerType === 'touch' || this.shapeDrag) return;
      const stageRect = this.els.stage.getBoundingClientRect();
      this.executePencilGesture(this.settings.pencilGestures.squeeze, e.clientX - stageRect.left, e.clientY - stageRect.top);
    });

    inkHost.addEventListener('pointerdown', (e) => {
      if (e.button === 2 || this.isDrawing) return;
      // 真实触控笔始终书写；鼠标/触控板在网页操控态时不拦截
      if (e.pointerType !== 'pen' && this.isWebPassthrough()) return;

      this.closePopovers();
      this.selectedTextId = null;
      this.selectedPinnedId = null;

      const pt = this.clientToWorld(e.clientX, e.clientY);
      const dismissTap = !!this.shapeEdit;
      if (this.shapeEdit) {
        const local = itemHitPoint(this.shapeEdit.stroke, this.getScrollRegions(), pt);
        const index = hitHandle(this.shapeEdit.geometry, local, this.getWorldTransform().scale);
        if (index >= 0) {
          this.shapeDrag = { index, origin: local };
          this.activePointerId = e.pointerId;
          inkHost.setPointerCapture(e.pointerId);
          this.isDrawing = true;
          this.renderLiveOverlay();
          return;
        }
        this.clearShapeEdit();
      }
      const barrelRollOn = this.isBarrelRollEnabled();
      const rawPt = {
        x: pt.x,
        y: pt.y,
        p: e.pointerType === 'pen' ? (e.pressure || 0.5) : 0.52,
        tx: e.tiltX || 0,
        ty: e.tiltY || 0,
        tw: barrelRollOn ? (e.twist || 0) : 0,
        t: performance.now(),
      };

      // 文本框工具：点击画布新建文本框
      if (this.tool === 'text') {
        this.createTextBoxAt(pt.x, pt.y);
        return;
      }

      // 胶带工具：若点击已有胶带则切换揭晓/盖上状态，否则拉出新胶带
      if (this.tool === 'tape') {
        const layer = this.getActiveLayer();
        const hit = (layer.tapes || []).find((tp) => {
          const local = itemHitPoint(tp, this.getScrollRegions(), pt);
          return local && hitTestTape(local, tp);
        });
        if (hit) {
          this.pushUndoSnapshot();
          hit.revealed = !hit.revealed;
          this.persistNoteData();
          this.renderInk();
          this.broadcastProjectionState();
          return;
        }
        this.activePointerId = e.pointerId;
        inkHost.setPointerCapture(e.pointerId);
        this.isDrawing = true;
        this.activeTapeDraft = anchorItem({
          id: uid('tape'),
          x1: pt.x,
          y1: pt.y,
          x2: pt.x + 2,
          y2: pt.y,
          width: this.toolStyles.tape.width,
          styleId: this.toolStyles.tape.styleId,
          revealed: false,
        }, this.getScrollRegions());
        this.renderLiveOverlay();
        return;
      }

      // 激光笔（GoodNotes 风格：笔未离屏永不消退，抬笔后整组停留 0.95s 缓冲，随后 0.45s 平滑淡出）
      if (this.tool === 'laser') {
        this.activePointerId = e.pointerId;
        inkHost.setPointerCapture(e.pointerId);
        this.isDrawing = true;
        const stageRect = this.els.stage.getBoundingClientRect();
        const sp = { x: e.clientX - stageRect.left, y: e.clientY - stageRect.top };
        this.laserActive = true;
        this.laserCursor = sp;
        this.laserLiftedAt = 0;
        if (this.toolStyles.laser.mode === 'trail') {
          this.laserActiveStroke = {
            color: this.toolStyles.laser.color,
            points: [sp],
          };
          this.laserStrokes.push(this.laserActiveStroke);
        } else {
          this.laserActiveStroke = null;
        }
        this.broadcaster.broadcastLaser({
          active: true,
          phase: 'down',
          mode: this.toolStyles.laser.mode,
          color: this.toolStyles.laser.color,
          point: sp,
        });
        return;
      }

      // 橡皮擦（记录起笔点以支持后续连续线段插值擦除）
      if (this.tool === 'eraser') {
        this.activePointerId = e.pointerId;
        inkHost.setPointerCapture(e.pointerId);
        this.isDrawing = true;
        this.eraserUndoCaptured = false;
        this.lastEraserWorldPt = pt;
        this.applyEraserSegment(pt, pt);
        return;
      }

      // 套索工具
      if (this.tool === 'lasso') {
        this.clearLassoSelection();
        this.activePointerId = e.pointerId;
        inkHost.setPointerCapture(e.pointerId);
        this.isDrawing = true;
        this.lasso.drawingPoints = [{ x: pt.x, y: pt.y }];
        this.armShapePress(e, dismissTap);
        this.renderLiveOverlay();
        return;
      }

      // 书写类工具（钢笔 / 铅笔 / 荧光笔）
      this.activePointerId = e.pointerId;
      inkHost.setPointerCapture(e.pointerId);
      this.isDrawing = true;
      this.didSnapCurrent = false;

      const style = this.toolStyles[this.tool] || this.toolStyles.pen;
      const stagePt = this.clientToStage(e.clientX, e.clientY);
      const rulerSnap = snapPointToRuler(stagePt, this.ruler, null);
      const startPt = rulerSnap.snapped
        ? { ...rawPt, ...this.stageToWorld(rulerSnap.stageX, rulerSnap.stageY) }
        : rawPt;
      this.activeStroke = anchorItem({
        id: uid('st'),
        tool: this.tool,
        brush: style.brush,
        color: style.color,
        width: style.width,
        opacity: style.opacity,
        dash: style.dash,
        pressure: style.pressure,
        barrelRoll: barrelRollOn,
        points: [startPt],
        rulerSnapped: rulerSnap.snapped,
        rulerEdge: rulerSnap.edge,
      }, this.getScrollRegions());
      this.resetSnapTimer(startPt);
      this.armShapePress(e, dismissTap);
      this.renderLiveOverlay();
    });

    inkHost.addEventListener('pointermove', (e) => {
      const pt = this.clientToWorld(e.clientX, e.clientY);
      this.hoverPoint = pt;

      if (!this.isDrawing || e.pointerId !== this.activePointerId) {
        if (this.isHoverPreviewEnabled()) this.renderLiveOverlay();
        return;
      }
      if (this.shapeDrag) {
        this.moveShapeHandle(pt);
        return;
      }
      if (this.shapePress && Math.hypot(e.clientX - this.shapePress.x, e.clientY - this.shapePress.y) > 6) {
        this.clearShapePress();
      }

      if (this.tool === 'laser') {
        const stageRect = this.els.stage.getBoundingClientRect();
        const sp = { x: e.clientX - stageRect.left, y: e.clientY - stageRect.top };
        this.laserCursor = sp;
        this.laserLiftedAt = 0;
        if (this.toolStyles.laser.mode === 'trail' && this.laserActiveStroke) {
          const pts = this.laserActiveStroke.points;
          const prev = pts[pts.length - 1];
          if (!prev || Math.hypot(sp.x - prev.x, sp.y - prev.y) >= 2) {
            pts.push(sp);
          }
        }
        this.broadcaster.broadcastLaser({
          active: true,
          phase: 'move',
          mode: this.toolStyles.laser.mode,
          color: this.toolStyles.laser.color,
          point: sp,
        });
        return;
      }

      if (this.tool === 'tape' && this.activeTapeDraft) {
        let tx = pt.x;
        let ty = pt.y;
        // 接近水平时轻微吸附水平
        if (Math.abs(ty - this.activeTapeDraft.y1) < 12) ty = this.activeTapeDraft.y1;
        this.activeTapeDraft.x2 = tx;
        this.activeTapeDraft.y2 = ty;
        this.renderLiveOverlay();
        return;
      }

      if (this.tool === 'eraser') {
        this.applyEraserSegment(this.lastEraserWorldPt || pt, pt);
        this.lastEraserWorldPt = pt;
        this.renderLiveOverlay();
        return;
      }

      if (this.tool === 'lasso') {
        const prev = this.lasso.drawingPoints[this.lasso.drawingPoints.length - 1];
        if (!prev || dist(prev, pt) > 3) {
          this.lasso.drawingPoints.push({ x: pt.x, y: pt.y });
          this.renderLiveOverlay();
        }
        return;
      }

      if (this.activeStroke) {
        const barrelRollOn = this.isBarrelRollEnabled();
        const rawPt = {
          x: pt.x,
          y: pt.y,
          p: e.pointerType === 'pen' ? (e.pressure || 0.5) : 0.52,
          tx: e.tiltX || 0,
          ty: e.tiltY || 0,
          tw: barrelRollOn ? (e.twist || 0) : 0,
          t: performance.now(),
        };
        let nextPt = rawPt;
        if (this.activeStroke.rulerSnapped && this.activeStroke.rulerEdge) {
          const stagePt = this.clientToStage(e.clientX, e.clientY);
          const lockedSnap = snapPointToRuler(stagePt, this.ruler, this.activeStroke.rulerEdge);
          const wPt = this.stageToWorld(lockedSnap.stageX, lockedSnap.stageY);
          nextPt = { ...rawPt, x: wPt.x, y: wPt.y };
        }

        const pts = this.activeStroke.points;
        const last = pts[pts.length - 1];
        if (dist(last, nextPt) >= 1.5) {
          if (this.activeStroke.rulerSnapped && pts.length >= 2) {
            pts[pts.length - 1] = nextPt;
          } else {
            pts.push(nextPt);
          }
          if (!this.didSnapCurrent) {
            this.resetSnapTimer(nextPt);
          }
          this.renderLiveOverlay();
        }
      }
    });

    const endDrawing = (e) => {
      if (!this.isDrawing || (e && e.pointerId !== this.activePointerId)) return;
      this.isDrawing = false;
      this.activePointerId = null;
      this.clearSnapTimer();
      if (this.shapeDrag) {
        this.finishShapeDrag(e);
        return;
      }
      const discardTap = this.shapePress && (this.shapePress.dismissTap || e.type !== 'pointerup');
      this.clearShapePress();
      if (discardTap) {
        this.activeStroke = null;
        this.lasso.drawingPoints = [];
        this.renderLiveOverlay();
        return;
      }

      if (this.tool === 'laser') {
        this.laserActive = false;
        this.laserActiveStroke = null;
        if (this.laserStrokes.length > 0) {
          this.laserLiftedAt = performance.now();
        }
        this.broadcaster.broadcastLaser({
          active: false,
          phase: 'up',
          mode: this.toolStyles.laser.mode,
          color: this.toolStyles.laser.color,
          point: this.laserCursor,
        });
        return;
      }

      if (this.tool === 'tape' && this.activeTapeDraft) {
        const draft = this.activeTapeDraft;
        this.activeTapeDraft = null;
        if (dist({ x: draft.x1, y: draft.y1 }, { x: draft.x2, y: draft.y2 }) >= 18) {
          anchorItem(draft, this.getScrollRegions());
          this.pushUndoSnapshot();
          this.getActiveLayer().tapes.push(draft);
          this.persistNoteData();
          this.renderInk();
          this.broadcastProjectionState();
        }
        this.renderLiveOverlay();
        return;
      }

      if (this.tool === 'eraser') {
        this.eraserUndoCaptured = false;
        this.lastEraserWorldPt = null;
        this.persistNoteData();
        this.broadcastProjectionState();
        return;
      }

      if (this.tool === 'lasso') {
        this.finishLassoSelection();
        this.renderLiveOverlay();
        return;
      }

      if (this.activeStroke) {
        const finished = this.activeStroke;
        this.activeStroke = null;
        if (finished.points.length >= 1) {
          // 若 AI 开关开启且用户画了闭合圈，自动进入 AI 圈选算题而不污染原笔迹
          if (this.aiEnabled && !finished.snappedShape && isEncirclingStroke(finished.points)) {
            const b = getStrokeBounds(finished);
            this.renderLiveOverlay();
            this.startAICapture(b, 'encircle', [], finished.color);
            return;
          }

          // 按整条笔画的多点多数投票最终归属分栏（避免起笔贴边误归相邻栏）
          anchorItem(finished, this.getScrollRegions());
          this.pushUndoSnapshot();
          this.getActiveLayer().strokes.push(finished);
          this.persistNoteData();
          this.renderInk();
          this.broadcastProjectionState();

          if (this.aiEnabled) {
            this.registerAIHandwritingStroke(finished);
          }
        }
        this.renderLiveOverlay();
      }
    };

    inkHost.addEventListener('pointerup', endDrawing);
    inkHost.addEventListener('pointercancel', endDrawing);
    inkHost.addEventListener('lostpointercapture', endDrawing);
    inkHost.addEventListener('pointerleave', () => {
      this.hoverPoint = null;
      if (!this.isDrawing) this.renderLiveOverlay();
    });
  }

  // ---------- 停顿图形吸附（0.45s Hold-to-Snap） ----------

  clearSnapTimer() {
    if (this.snapTimer) {
      clearTimeout(this.snapTimer);
      this.snapTimer = null;
    }
  }

  resetSnapTimer(anchorPt) {
    this.clearSnapTimer();
    if (!this.settings.holdToSnap || !this.activeStroke || this.activeStroke.rulerSnapped) return;
    if (this.activeStroke.points.length < 6) return;
    this.snapAnchorPt = anchorPt;
    this.snapTimer = setTimeout(() => {
      if (!this.isDrawing || !this.activeStroke || this.didSnapCurrent) return;
      const pts = this.activeStroke.points;
      const tail = pts[pts.length - 1];
      if (this.snapAnchorPt && dist(this.snapAnchorPt, tail) < 8) {
        const shape = recognizeSnapShape(pts);
        if (shape) {
          this.activeStroke.points = shape.points;
          this.activeStroke.snappedShape = shape.kind;
          this.activeStroke.arrowHead = shape.arrowHead || null;
          this.didSnapCurrent = true;
          this.renderLiveOverlay();
          this.cb.showToast(`已自动吸附为标准${shape.label}`);
        }
      }
    }, this.settings.snapHoldMs || 450);
  }

  // ---------- 橡皮应用（支持快速划过的连续线段采样插值，杜绝跨线漏擦） ----------

  eraseAtDisplayPoint(strokes, point) {
    const { mode, radius } = this.toolStyles.eraser;
    const erase = mode === 'whole' ? eraseStrokesWhole : eraseStrokesPartial;
    const regions = this.getScrollRegions();
    if (!regions.length && !strokes.some((s) => s.scrollAnchor)) return erase(strokes, point, radius, uid);
    let changed = false;
    const next = [];
    for (const stroke of strokes) {
      const local = itemHitPoint(stroke, regions, point);
      if (!local) {
        next.push(stroke);
        continue;
      }
      const result = erase([stroke], local, radius, uid);
      changed ||= result.changed;
      next.push(...result.strokes);
    }
    return { changed, strokes: next };
  }

  applyEraserSegment(fromPt, toPt) {
    const d = dist(fromPt, toPt);
    const step = Math.max(3, (this.toolStyles.eraser.radius || 16) * 0.45);
    if (d <= step) {
      this.applyEraserAt(toPt);
      return;
    }
    const count = Math.ceil(d / step);
    let anyChanged = false;
    const layer = this.getActiveLayer();
    for (let i = 1; i <= count; i++) {
      const t = i / count;
      const sample = {
        x: fromPt.x + (toPt.x - fromPt.x) * t,
        y: fromPt.y + (toPt.y - fromPt.y) * t,
      };
      const result = this.eraseAtDisplayPoint(layer.strokes || [], sample);
      if (result.changed) {
        if (!this.eraserUndoCaptured) {
          this.pushUndoSnapshot();
          this.eraserUndoCaptured = true;
        }
        layer.strokes = result.strokes;
        anyChanged = true;
      }
    }
    if (anyChanged) this.renderInk();
  }

  applyEraserAt(worldPt) {
    const layer = this.getActiveLayer();
    const result = this.eraseAtDisplayPoint(layer.strokes || [], worldPt);

    if (result.changed) {
      if (!this.eraserUndoCaptured) {
        this.pushUndoSnapshot();
        this.eraserUndoCaptured = true;
      }
      layer.strokes = result.strokes;
      this.renderInk();
    }
  }

  // ---------- 套索选区逻辑（移动 / 缩放 / 变色 / 复制 / 删除 / AI 识别） ----------

  clearLassoSelection() {
    this.clearShapeEdit();
    this.lasso.drawingPoints = [];
    this.lasso.selectedIds.clear();
    this.lasso.bounds = null;
    this.renderInk();
    this.renderDomOverlays();
  }

  finishLassoSelection() {
    const poly = this.lasso.drawingPoints;
    this.lasso.drawingPoints = [];
    if (poly.length < 4) return;

    const layer = this.getActiveLayer();
    const hitStrokes = manualLassoSelection(layer.strokes || [], this.getScrollRegions(), poly, this.getWorldTransform());
    for (const stroke of hitStrokes) this.lasso.selectedIds.add(stroke.id);

    if (hitStrokes.length > 0) {
      this.lasso.bounds = getMultiStrokeBounds(hitStrokes);
    } else if (this.aiEnabled) {
      // 套索在 AI 模式下未框中笔迹时，直接框选底层课件区域进行 AI 解题
      const polyBounds = getStrokeBounds({ points: poly, width: 2 });
      if (polyBounds.width > 40 && polyBounds.height > 28) {
        this.startAICapture(polyBounds, 'encircle', []);
      }
    }
    this.renderInk();
    this.renderDomOverlays();
  }

  bindLassoBoxEvents(box) {
    const layer = this.getActiveLayer();
    const getSelectedStrokes = () => (layer.strokes || []).filter((s) => this.lasso.selectedIds.has(s.id));

    box.addEventListener('pointerdown', (e) => {
      if (e.target.closest('.studio-lasso-menu')) return;
      e.stopPropagation();
      const handle = e.target.closest('[data-lh]')?.dataset.lh || 'move';
      const startPt = this.clientToWorld(e.clientX, e.clientY);
      const origBounds = { ...this.lasso.bounds };
      const originals = getSelectedStrokes().map((s) => displayStroke(s, this.getScrollRegions())).filter(Boolean);
      const origMap = new Map(originals.map((s) => [s.id, deepClone(s.points)]));
      const origArrows = new Map(originals.map((s) => [s.id, deepClone(s.arrowHead || null)]));
      let didMutate = false;

      const onMove = (me) => {
        const cur = this.clientToWorld(me.clientX, me.clientY);
        const dx = cur.x - startPt.x;
        const dy = cur.y - startPt.y;
        if (!didMutate && Math.hypot(dx, dy) > 1.5) {
          this.pushUndoSnapshot();
          didMutate = true;
        }
        if (!didMutate) return;

        if (handle === 'move') {
          for (const s of getSelectedStrokes()) {
            const base = origMap.get(s.id);
            s.points = base.map((p) => ({ ...p, x: p.x + dx, y: p.y + dy }));
            const baseArr = origArrows.get(s.id);
            if (baseArr) s.arrowHead = baseArr.map((p) => ({ x: p.x + dx, y: p.y + dy }));
            anchorItem(s, this.getScrollRegions());
          }
          this.lasso.bounds = {
            ...origBounds,
            x: origBounds.x + dx,
            y: origBounds.y + dy,
            minX: origBounds.minX + dx,
            minY: origBounds.minY + dy,
            maxX: origBounds.maxX + dx,
            maxY: origBounds.maxY + dy,
          };
        } else {
          // 按角手柄缩放
          const anchorX = handle.includes('w') ? origBounds.maxX : origBounds.minX;
          const anchorY = handle.includes('n') ? origBounds.maxY : origBounds.minY;
          const newW = Math.max(24, handle.includes('w') ? origBounds.width - dx : origBounds.width + dx);
          const newH = Math.max(24, handle.includes('n') ? origBounds.height - dy : origBounds.height + dy);
          const sx = newW / Math.max(1, origBounds.width);
          const sy = newH / Math.max(1, origBounds.height);
          for (const s of getSelectedStrokes()) {
            const base = origMap.get(s.id);
            const scalePoint = (p) => ({
              ...p,
              x: anchorX + (p.x - anchorX) * sx,
              y: anchorY + (p.y - anchorY) * sy,
            });
            s.points = base.map(scalePoint);
            const arrow = origArrows.get(s.id);
            if (arrow) s.arrowHead = arrow.map(scalePoint);
            anchorItem(s, this.getScrollRegions());
          }
          this.lasso.bounds = getMultiStrokeBounds(getSelectedStrokes());
        }
        this.renderInk();
        box.style.left = `${this.lasso.bounds.x}px`;
        box.style.top = `${this.lasso.bounds.y}px`;
        box.style.width = `${this.lasso.bounds.width}px`;
        box.style.height = `${this.lasso.bounds.height}px`;
      };

      const onUp = () => {
        window.removeEventListener('pointermove', onMove);
        window.removeEventListener('pointerup', onUp);
        if (didMutate) {
          this.persistNoteData();
          this.broadcastProjectionState();
        }
      };
      window.addEventListener('pointermove', onMove);
      window.addEventListener('pointerup', onUp);
    });

    box.querySelectorAll('[data-lasso-color]').forEach((btn) => {
      btn.addEventListener('click', (e) => {
        e.stopPropagation();
        this.pushUndoSnapshot();
        for (const s of getSelectedStrokes()) s.color = btn.dataset.lassoColor;
        this.persistNoteData();
        this.renderInk();
        this.broadcastProjectionState();
      });
    });

    box.querySelector('[data-lasso-op="dup"]')?.addEventListener('click', (e) => {
      e.stopPropagation();
      this.pushUndoSnapshot();
      const shift = (p) => ({ ...p, x: p.x + 24, y: p.y + 24 });
      const clones = getSelectedStrokes().map((stroke) => {
        const s = displayStroke(stroke, this.getScrollRegions());
        return anchorItem({
          ...deepClone(s), id: uid('st'),
          points: s.points.map(shift), arrowHead: s.arrowHead?.map(shift),
        }, this.getScrollRegions());
      });
      layer.strokes.push(...clones);
      this.lasso.selectedIds = new Set(clones.map((c) => c.id));
      this.lasso.bounds = getMultiStrokeBounds(clones);
      this.persistNoteData();
      this.renderInk();
      this.renderDomOverlays();
      this.broadcastProjectionState();
    });

    box.querySelector('[data-lasso-op="typeset"]')?.addEventListener('click', (e) => {
      e.stopPropagation();
      const b = { ...this.lasso.bounds };
      const strokeIds = [...this.lasso.selectedIds];
      this.clearLassoSelection();
      if (!this.aiEnabled) this.toggleAI(true);
      this.startAICapture(b, 'encircle', strokeIds);
      this.sendCurrentAICapture({ taskModeOverride: 'typeset', sourceLassoBounds: b, sourceStrokeIds: strokeIds });
    });

    box.querySelector('[data-lasso-op="ai"]')?.addEventListener('click', (e) => {
      e.stopPropagation();
      const b = { ...this.lasso.bounds };
      const strokeIds = [...this.lasso.selectedIds];
      this.clearLassoSelection();
      if (!this.aiEnabled) this.toggleAI(true);
      this.startAICapture(b, 'encircle', strokeIds);
      this.sendCurrentAICapture({ sourceLassoBounds: b, sourceStrokeIds: strokeIds });
    });

    box.querySelector('[data-lasso-op="del"]')?.addEventListener('click', (e) => {
      e.stopPropagation();
      this.pushUndoSnapshot();
      layer.strokes = layer.strokes.filter((s) => !this.lasso.selectedIds.has(s.id));
      this.clearLassoSelection();
      this.persistNoteData();
      this.broadcastProjectionState();
    });
  }

  // ---------- 文本框与图片插入 ----------

  createTextBoxAt(wx, wy) {
    this.pushUndoSnapshot();
    const tb = {
      id: uid('tb'),
      x: wx,
      y: wy,
      text: '',
      fontSize: this.toolStyles.text.fontSize,
      color: this.toolStyles.text.color,
      editing: true,
    };
    this.getActiveLayer().textBoxes.push(anchorItem(tb, this.getScrollRegions()));
    this.selectedTextId = tb.id;
    this.renderDomOverlays();
    const ed = this.els.worldLayer.querySelector(`[data-tb-id="${tb.id}"] .studio-textbox__editor`);
    ed?.focus();
  }

  preloadImageDataUrl(dataUrl) {
    if (!dataUrl || typeof dataUrl !== 'string') return null;
    let img = this.imageCache.get(dataUrl);
    if (!img) {
      img = new Image();
      img.src = dataUrl;
      this.imageCache.set(dataUrl, img);
    }
    return img;
  }

  cacheSvgElementImage(cacheKey, svgEl) {
    if (!cacheKey || !svgEl) return;
    try {
      const cloned = svgEl.cloneNode(true);
      if (!cloned.getAttribute('xmlns')) {
        cloned.setAttribute('xmlns', 'http://www.w3.org/2000/svg');
      }
      const xml = new XMLSerializer().serializeToString(cloned);
      const url = `data:image/svg+xml;charset=utf-8,${encodeURIComponent(xml)}`;
      const img = new Image();
      img.src = url;
      this.svgPlotCache.set(cacheKey, img);
    } catch (_) {}
  }

  insertImageToCanvas(dataUrl, title) {
    this.pushUndoSnapshot();
    this.preloadImageDataUrl(dataUrl);
    const tr = this.getWorldTransform();
    const card = {
      id: uid('pin'),
      kind: 'image',
      title: title || '图片',
      dataUrl,
      x: Math.round(tr.offsetX + 120),
      y: Math.round(tr.offsetY + 90),
      width: 320,
      height: 220,
    };
    this.getActiveLayer().pinnedCards.push(anchorItem(card, this.getScrollRegions()));
    this.selectedPinnedId = card.id;
    this.persistNoteData();
    this.renderDomOverlays();
    this.broadcastProjectionState();
    this.cb.showToast('已将图片插入画布，可拖拽移动或缩放', 'success');
  }

  // ---------- 屏幕标尺 ----------

  toggleRuler() {
    this.ruler.visible = !this.ruler.visible;
    if (this.ruler.visible) {
      this.ruler.x = Math.round(this.stageWidth * 0.5);
      this.ruler.y = Math.round(this.stageHeight * 0.48);
    }
    this.updateRulerDOM();
    this.updateToolbarActiveStates();
  }

  updateRulerDOM() {
    const r = this.els.ruler;
    if (!r) return;
    r.style.display = this.ruler.visible ? 'flex' : 'none';
    if (!this.ruler.visible) return;
    r.style.left = `${this.ruler.x}px`;
    r.style.top = `${this.ruler.y}px`;
    r.style.transform = `rotate(${this.ruler.angleDeg}deg)`;
    this.els.rulerAngle.textContent = `${Math.round(this.ruler.angleDeg)}°`;
  }

  bindRulerEvents() {
    const r = this.els.ruler;
    r.addEventListener('pointerdown', (e) => {
      if (e.target.closest('#ed-ruler-rot')) return;
      e.stopPropagation();
      const sx = e.clientX;
      const sy = e.clientY;
      const ox = this.ruler.x;
      const oy = this.ruler.y;
      const onMove = (me) => {
        this.ruler.x = ox + (me.clientX - sx);
        this.ruler.y = oy + (me.clientY - sy);
        this.updateRulerDOM();
      };
      const onUp = () => {
        window.removeEventListener('pointermove', onMove);
        window.removeEventListener('pointerup', onUp);
      };
      window.addEventListener('pointermove', onMove);
      window.addEventListener('pointerup', onUp);
    });

    this.els.rulerRot.addEventListener('pointerdown', (e) => {
      e.stopPropagation();
      const stageRect = this.els.stage.getBoundingClientRect();
      const cx = stageRect.left + this.ruler.x;
      const cy = stageRect.top + this.ruler.y;
      const onMove = (me) => {
        let deg = (Math.atan2(me.clientY - cy, me.clientX - cx) * 180) / Math.PI;
        // 吸附 0° / 45° / 90° / -45° / -90° / 180°
        const nearest = Math.round(deg / 45) * 45;
        if (Math.abs(deg - nearest) < 4) deg = nearest;
        this.ruler.angleDeg = deg;
        this.updateRulerDOM();
      };
      const onUp = () => {
        window.removeEventListener('pointermove', onMove);
        window.removeEventListener('pointerup', onUp);
      };
      window.addEventListener('pointermove', onMove);
      window.addEventListener('pointerup', onUp);
    });

    r.addEventListener('wheel', (e) => {
      e.preventDefault();
      let deg = this.ruler.angleDeg + (e.deltaY > 0 ? 5 : -5);
      const nearest = Math.round(deg / 45) * 45;
      if (Math.abs(deg - nearest) < 3) deg = nearest;
      this.ruler.angleDeg = deg;
      this.updateRulerDOM();
    }, { passive: false });
  }

  // ---------- 激光笔渲染循环（GoodNotes 风格：笔下常亮，抬笔后整组保持 0.95s 再 0.45s 平滑淡出） ----------

  startLaserLoop() {
    const HOLD_AFTER_LIFT_MS = 950;
    const FADE_DURATION_MS = 450;

    const tick = () => {
      const cvs = this.els.laserCanvas;
      if (cvs) {
        const dpr = Math.min(2, window.devicePixelRatio || 1);
        const ctx = cvs.getContext('2d');
        ctx.setTransform(dpr, 0, 0, dpr, 0, 0);
        ctx.clearRect(0, 0, this.stageWidth, this.stageHeight);

        const now = performance.now();
        let groupAlpha = 1;
        if (!this.laserActive && this.laserStrokes.length > 0 && this.laserLiftedAt > 0) {
          const elapsed = now - this.laserLiftedAt;
          if (elapsed <= HOLD_AFTER_LIFT_MS) {
            groupAlpha = 1;
          } else if (elapsed < HOLD_AFTER_LIFT_MS + FADE_DURATION_MS) {
            groupAlpha = Math.max(0, 1 - (elapsed - HOLD_AFTER_LIFT_MS) / FADE_DURATION_MS);
          } else {
            this.laserStrokes = [];
            this.laserLiftedAt = 0;
            groupAlpha = 0;
          }
        }

        if (this.laserStrokes.length > 0 && groupAlpha > 0.005) {
          for (const st of this.laserStrokes) {
            if (st.points?.length) drawLaserTrail(ctx, st.points, st.color || this.toolStyles.laser.color, groupAlpha);
          }
        }

        if (this.laserActive && this.laserCursor) {
          drawLaserSpot(ctx, this.laserCursor.x, this.laserCursor.y, this.toolStyles.laser.color);
        }
      }
      this.laserRafId = requestAnimationFrame(tick);
    };
    this.laserRafId = requestAnimationFrame(tick);
  }

  // ---------- 投屏比例对齐框 & 外接窗口同步 ----------

  updateProjectionFrame() {
    const frameEl = this.els.projFrame;
    if (!frameEl) return;
    const pr = this.settings.projection;
    if (!pr.showFrame) {
      frameEl.style.display = 'none';
      return;
    }
    const rect = computeProjectionFrameRect(this.stageWidth, this.stageHeight, pr);
    frameEl.style.display = 'block';
    frameEl.classList.toggle('ib-proj-frame--dim', Boolean(pr.dimOutside));
    frameEl.style.left = `${rect.x}px`;
    frameEl.style.top = `${rect.y}px`;
    frameEl.style.width = `${rect.width}px`;
    frameEl.style.height = `${rect.height}px`;
    this.els.projTag.textContent = rect.label;
  }

  openExternalProjector() {
    if (!this.settings.projection.showFrame) {
      this.settings.projection.showFrame = true;
      this.cb.onUpdateSettings(this.settings);
      this.updateProjectionFrame();
    }
    this.broadcaster.openExternalWindow();
    this.broadcastProjectionState();
    this.updateToolbarActiveStates();
    this.cb.showToast('已打开外接纯净投屏预览窗口，实时同步笔迹与激光笔', 'success');
  }

  broadcastProjectionState() {
    // 仅当本标签页显式开启了外接投屏窗口时才广播，杜绝多标签页串扰（P1-05）
    if (!this.broadcaster || !this.broadcaster.isExternalWindowOpen) return;
    const layer = this.getActiveLayer();
    const tr = this.getWorldTransform();
    const frame = computeProjectionFrameRect(this.stageWidth, this.stageHeight, this.settings.projection);

    let worldOffsetX = tr.offsetX;
    let worldOffsetY = tr.offsetY;
    let worldScale = tr.scale || 1;
    if (this.noteData.docType === 'paper' && this.els.stage && (this.els.paperPage || this.els.inkCanvas)) {
      // 精确计算纸张相对舞台的当前原点、滚屏与缩放偏移，确保投屏坐标 1:1 对齐（P2-09）
      const stageRect = this.els.stage.getBoundingClientRect();
      const pageRect = (this.els.paperPage || this.els.inkCanvas).getBoundingClientRect();
      worldScale = this.paperZoom || 1;
      worldOffsetX = (stageRect.left - pageRect.left) / worldScale;
      worldOffsetY = (stageRect.top - pageRect.top) / worldScale;
    }

    let iframeHash = '';
    let activeNavDescriptor = null;
    let deckState = null;
    if (this.els.courseIframe) {
      try {
        iframeHash = this.els.courseIframe.contentWindow?.location?.hash || '';
        const doc = this.els.courseIframe.contentDocument;
        deckState = extractDeckState(doc);
        activeNavDescriptor = deckState ? null : extractActiveNavDescriptor(doc);
      } catch (_) {}
    }
    this.broadcaster.broadcastState({
      title: this.note.title,
      theme: this.settings.theme,
      docType: this.noteData.docType,
      courseUrl: this.note.courseUrl || '',
      sceneKey: this.noteData.activeSceneKey || '',
      sceneTitle: this.currentSceneTitle || '',
      globalBlackboardOn: Boolean(this.noteData.globalBlackboardOn),
      iframeHash,
      activeNavDescriptor,
      deckState,
      barrelRollEnabled: this.isBarrelRollEnabled(),
      paperTemplate: layer.template || 'lined',
      paperColor: layer.paperColor || 'ivory',
      paperWidth: layer.width || 880,
      paperHeight: layer.height || 1220,
      stageWidth: this.stageWidth,
      stageHeight: this.stageHeight,
      frame,
      projection: this.settings.projection,
      bridgeViewport: this.bridgeViewport,
      worldOffsetX,
      worldOffsetY,
      worldScale,
      strokes: layer.strokes || [],
      tapes: layer.tapes || [],
      textBoxes: (layer.textBoxes || []).map((t) => ({ ...t, editing: false })),
      pinnedCards: layer.pinnedCards || [],
    });
  }

  // ---------- AI 助手模式（手写聚簇 + 圈选算题 + 倒计时胶囊 + 离线演示 + 追问 + 贴入画布） ----------

  toggleAI(forceVal = null) {
    this.aiEnabled = forceVal === null ? !this.aiEnabled : Boolean(forceVal);
    if (!this.aiEnabled) {
      this.cancelAICapture();
    }
    this.updateToolbarActiveStates();
    this.renderAIMockBar();
    this.cb.showToast(this.aiEnabled ? 'AI 助手已开启：画圈选题目或直接写公式' : 'AI 助手已关闭');
  }

  renderAIMockBar() {
    const host = this.els.aiMockHost;
    if (!host) return;
    if (!this.aiEnabled) {
      this.aiPopoverOpen = null;
      host.innerHTML = '';
      return;
    }
    const histCount = this.aiHistory.length;
    host.innerHTML = `
      <div class="studio-ai-intent-bar" id="ed-ai-mock-bar" role="toolbar" aria-label="AI 意图控制栏">
        <span style="color:var(--ib-ai-cyan);display:inline-flex">${icon('ai-spark', 'ib-icon--xs')}</span>
        <div class="studio-ai-intent-seg" role="radiogroup" aria-label="AI 回复档位">
          ${AI_CAPSULE_MODES.map((mId) => {
            const meta = AI_TASK_MODES[mId];
            return `<button type="button" class="studio-ai-intent-btn ${this.aiTaskMode === mId ? 'is-active' : ''}" data-ai-mode="${mId}" title="${meta.fullLabel}">${meta.label}</button>`;
          }).join('')}
        </div>
        <span class="studio-ai-pill-sep"></span>
        <button type="button" class="studio-ai-pill-btn ${this.aiPopoverOpen === 'demos' ? 'is-open' : ''}" id="ai-demos-trigger" title="离线课堂样板演示">
          <span>演示</span>${icon('chevron-down')}
        </button>
        <button type="button" class="studio-ai-pill-btn ${this.aiPopoverOpen === 'history' ? 'is-open' : ''}" id="ai-history-trigger" title="最近 24 条识别记录">
          ${icon('clock')}${histCount > 0 ? `<span class="studio-ai-history-dot">${histCount}</span>` : ''}
        </button>
      </div>
      ${this.aiPopoverOpen === 'demos' ? `
        <div class="studio-ai-pop" id="ai-demos-popover">
          <div class="studio-ai-pop__head"><span>离线课堂样板（零 Key 体验）</span></div>
          ${MOCK_AI_DEMOS.map((d) => {
            const mMeta = AI_TASK_MODES[d.taskMode || 'concise'];
            return `
              <button type="button" class="studio-ai-pop__item" data-run-demo="${d.id}">
                <span class="studio-ai-pop__badge">${mMeta?.label || '极简'}</span>
                <span class="studio-ai-pop__expr">${escapeHTML(d.label)}</span>
              </button>
            `;
          }).join('')}
        </div>
      ` : ''}
      ${this.aiPopoverOpen === 'history' ? `
        <div class="studio-ai-pop" id="ai-history-popover">
          <div class="studio-ai-pop__head">
            <span>课堂识别历史（${histCount} / 24）</span>
            ${histCount > 0 ? '<button type="button" class="studio-mini-btn" id="ai-history-clear" style="font-size:11px;color:var(--ib-text-tertiary)">清空</button>' : ''}
          </div>
          ${histCount === 0
            ? '<div style="padding:14px 8px;text-align:center;font-size:12px;color:var(--ib-text-tertiary)">暂无识别记录，写公式或体验样板后自动归档</div>'
            : this.aiHistory.map((item) => {
                const mMeta = AI_TASK_MODES[item.taskMode || 'concise'];
                const preview = item.result.recognizedExpression
                  ? renderLatexToHTML(item.result.recognizedExpression)
                  : formatRichMathText(item.result.plotSpec?.title || item.result.summary || 'AI 分析记录');
                return `
                  <button type="button" class="studio-ai-pop__item" data-restore-history="${item.id}">
                    <span class="studio-ai-pop__badge">${mMeta?.label || '极简'}</span>
                    <span class="studio-ai-pop__expr">${preview}</span>
                    <span class="studio-ai-pop__time">${formatRelativeTime(item.createdAt)}</span>
                  </button>
                `;
              }).join('')}
        </div>
      ` : ''}
    `;

    host.querySelectorAll('[data-ai-mode]').forEach((btn) => {
      btn.addEventListener('click', (e) => {
        e.stopPropagation();
        const nextMode = btn.dataset.aiMode;
        this.aiTaskMode = nextMode;
        this.aiPopoverOpen = null;
        this.renderAIMockBar();
        if (this.aiCluster.bounds && !this.aiCluster.analyzing) {
          this.sendCurrentAICapture({ taskModeOverride: nextMode });
        }
      });
    });

    host.querySelector('#ai-demos-trigger')?.addEventListener('click', (e) => {
      e.stopPropagation();
      this.aiPopoverOpen = this.aiPopoverOpen === 'demos' ? null : 'demos';
      this.renderAIMockBar();
    });

    host.querySelector('#ai-history-trigger')?.addEventListener('click', (e) => {
      e.stopPropagation();
      this.aiPopoverOpen = this.aiPopoverOpen === 'history' ? null : 'history';
      this.renderAIMockBar();
    });

    host.querySelectorAll('[data-run-demo]').forEach((btn) => {
      btn.addEventListener('click', (e) => {
        e.stopPropagation();
        const demoId = btn.dataset.runDemo;
        this.aiPopoverOpen = null;
        this.renderAIMockBar();
        this.triggerMockAIDemo(demoId);
      });
    });

    host.querySelectorAll('[data-restore-history]').forEach((btn) => {
      btn.addEventListener('click', (e) => {
        e.stopPropagation();
        const found = this.aiHistory.find((h) => h.id === btn.dataset.restoreHistory);
        if (found) {
          this.cancelAICapture();
          this.aiPopoverOpen = null;
          this.aiCards = [found];
          this.renderAIMockBar();
          this.renderAICards();
        }
      });
    });

    host.querySelector('#ai-history-clear')?.addEventListener('click', (e) => {
      e.stopPropagation();
      this.aiHistory = [];
      this.aiPopoverOpen = null;
      this.renderAIMockBar();
    });
  }

  registerAIHandwritingStroke(stroke) {
    const b = getStrokeBounds(stroke);
    let nextBounds = b;
    if (this.aiCluster.bounds && !this.aiCluster.analyzing) {
      const prev = this.aiCluster.bounds;
      const gapX = Math.max(0, Math.max(prev.minX - b.maxX, b.minX - prev.maxX));
      const gapY = Math.max(0, Math.max(prev.minY - b.maxY, b.minY - prev.maxY));
      if (gapX < 180 && gapY < 120) {
        const minX = Math.min(prev.minX, b.minX);
        const minY = Math.min(prev.minY, b.minY);
        const maxX = Math.max(prev.maxX, b.maxX);
        const maxY = Math.max(prev.maxY, b.maxY);
        nextBounds = { x: minX, y: minY, width: maxX - minX, height: maxY - minY, minX, minY, maxX, maxY };
        this.aiCluster.strokeIds.push(stroke.id);
      } else {
        this.aiCluster.strokeIds = [stroke.id];
      }
    } else {
      this.aiCluster.strokeIds = [stroke.id];
    }
    this.startAICapture(nextBounds, 'handwriting', this.aiCluster.strokeIds);
  }

  _getActiveInkColor() {
    if (this.tool === 'pen' || this.tool === 'pencil' || this.tool === 'text') {
      return this.toolStyles?.[this.tool]?.color || '#1C1E22';
    }
    const drawTool = this.lastDrawTool === 'pencil' ? 'pencil' : 'pen';
    return this.toolStyles?.[drawTool]?.color || this.toolStyles?.pen?.color || '#1C1E22';
  }

  _resolveCaptureAITheme(strokeIds = [], bounds = null, fallbackHex = null) {
    const layerStrokes = this.getActiveLayer()?.strokes || [];
    const idSet = new Set(Array.isArray(strokeIds) ? strokeIds : []);
    let matched = [];
    if (idSet.size > 0) {
      matched = layerStrokes.filter((s) => idSet.has(s.id));
    }
    if (matched.length === 0 && bounds && Number.isFinite(bounds.x) && Number.isFinite(bounds.y)) {
      const bMinX = bounds.minX ?? bounds.x;
      const bMinY = bounds.minY ?? bounds.y;
      const bMaxX = bounds.maxX ?? (bounds.x + (bounds.width || 0));
      const bMaxY = bounds.maxY ?? (bounds.y + (bounds.height || 0));
      matched = layerStrokes.filter((s) => {
        const sb = getStrokeBounds(s);
        return sb.maxX >= bMinX && sb.minX <= bMaxX && sb.maxY >= bMinY && sb.minY <= bMaxY;
      });
    }
    return resolveAIThemeForStrokes(matched, fallbackHex || this._getActiveInkColor());
  }

  startAICapture(bounds, mode, strokeIds, fallbackColor = null) {
    if (this.aiCluster.timerId) clearInterval(this.aiCluster.timerId);
    const total = Number(this.settings.ai.pauseSeconds || 1.6);
    this.aiCluster = {
      strokeIds,
      bounds,
      mode,
      fallbackColor: fallbackColor || this._getActiveInkColor(),
      countdownRemaining: total,
      countdownTotal: total,
      timerId: null,
      analyzing: false,
    };

    this.renderAICaptureUI();

    if (this.settings.ai.triggerMode !== 'manual') {
      const started = performance.now();
      this.aiCluster.timerId = setInterval(() => {
        const elapsed = (performance.now() - started) / 1000;
        const left = Math.max(0, total - elapsed);
        this.aiCluster.countdownRemaining = left;
        this.updateAICountdownVisual();
        if (left <= 0.02) {
          clearInterval(this.aiCluster.timerId);
          this.aiCluster.timerId = null;
          this.sendCurrentAICapture();
        }
      }, 60);
    }
  }

  cancelAICapture() {
    if (this.aiCluster.timerId) {
      clearInterval(this.aiCluster.timerId);
      this.aiCluster.timerId = null;
    }
    this.aiCluster.bounds = null;
    this.aiCluster.analyzing = false;
    if (this.els.aiCaptureHost) this.els.aiCaptureHost.innerHTML = '';
  }

  renderAICaptureUI() {
    const host = this.els.aiCaptureHost;
    if (!host) return;
    if (!this.aiCluster.bounds) {
      host.innerHTML = '';
      return;
    }

    const b = this.aiCluster.bounds;
    const p1 = this.worldToLocal(b.x, b.y);
    const p2 = this.worldToLocal(b.x + b.width, b.y + b.height);
    const rect = this.els.inkCanvas.getBoundingClientRect();
    const stageRect = this.els.stage.getBoundingClientRect();
    const offX = rect.left - stageRect.left;
    const offY = rect.top - stageRect.top;

    const left = Math.max(12, Math.round(offX + p1.x - 10));
    const top = Math.max(12, Math.round(offY + p1.y - 10));
    const width = Math.max(84, Math.round(p2.x - p1.x + 20));
    const height = Math.max(48, Math.round(p2.y - p1.y + 20));
    const pillTop = Math.min(this.stageHeight - 54, top + height + 8);
    const modeLabel = this.aiCluster.mode === 'encircle' ? '圈选算题' : '手写识别';

    host.innerHTML = `
      <div class="ib-ai-capture" style="left:${left}px;top:${top}px;width:${width}px;height:${height}px;">
        <i class="ib-ai-capture__handle ib-ai-capture__handle--tl"></i>
        <i class="ib-ai-capture__handle ib-ai-capture__handle--tr"></i>
        <i class="ib-ai-capture__handle ib-ai-capture__handle--bl"></i>
        <i class="ib-ai-capture__handle ib-ai-capture__handle--br"></i>
      </div>
      <div class="ib-countdown" style="left:${left}px;top:${pillTop}px;pointer-events:auto;">
        <svg class="ib-countdown__ring" viewBox="0 0 22 22">
          <circle class="track" cx="11" cy="11" r="9"/>
          <circle class="bar" id="ai-ring-bar" cx="11" cy="11" r="9" style="animation:none;stroke-dashoffset:0"/>
        </svg>
        <span id="ai-cd-label">${this.aiCluster.analyzing
          ? `正在${modeLabel}…`
          : this.settings.ai.triggerMode === 'manual'
            ? `${modeLabel}已框选`
            : `<b>${this.aiCluster.countdownRemaining.toFixed(1)} s</b> 后${modeLabel}`}</span>
        <span class="studio-countdown-actions">
          ${!this.aiCluster.analyzing ? `
            <button type="button" class="studio-countdown-btn studio-countdown-btn--primary" id="ai-cd-send">立即发送</button>
            <button type="button" class="studio-countdown-btn" id="ai-cd-keep">继续写</button>
          ` : ''}
          <button type="button" class="ib-countdown__x" id="ai-cd-cancel" title="取消">${icon('close')}</button>
        </span>
      </div>
    `;

    host.querySelector('#ai-cd-send')?.addEventListener('click', () => this.sendCurrentAICapture());
    host.querySelector('#ai-cd-keep')?.addEventListener('click', () => {
      if (this.aiCluster.timerId) clearInterval(this.aiCluster.timerId);
      this.aiCluster.timerId = null;
      const lbl = host.querySelector('#ai-cd-label');
      if (lbl) lbl.textContent = '已暂停计时，继续书写或手动发送';
    });
    host.querySelector('#ai-cd-cancel')?.addEventListener('click', () => this.cancelAICapture());
  }

  updateAICountdownVisual() {
    const bar = this.els.aiCaptureHost?.querySelector('#ai-ring-bar');
    const lbl = this.els.aiCaptureHost?.querySelector('#ai-cd-label');
    if (bar) {
      const frac = 1 - this.aiCluster.countdownRemaining / Math.max(0.1, this.aiCluster.countdownTotal);
      bar.style.strokeDashoffset = String((56.55 * frac).toFixed(2));
    }
    if (lbl && !this.aiCluster.analyzing) {
      const modeLabel = this.aiCluster.mode === 'encircle' ? '圈选算题' : '手写识别';
      lbl.innerHTML = `<b>${this.aiCluster.countdownRemaining.toFixed(1)} s</b> 后${modeLabel}`;
    }
  }

  async sendCurrentAICapture({ taskModeOverride = null, sourceLassoBounds = null, sourceStrokeIds = null } = {}) {
    if (!this.aiCluster.bounds || this.aiCluster.analyzing) return;
    if (this.aiCluster.timerId) {
      clearInterval(this.aiCluster.timerId);
      this.aiCluster.timerId = null;
    }

    const activeTaskMode = taskModeOverride || this.aiTaskMode || this.settings.ai.taskMode || 'concise';
    const captureBounds = sourceLassoBounds || this.aiCluster.bounds;
    const captureStrokeIds = sourceStrokeIds || [...(this.aiCluster.strokeIds || [])];
    const resolvedAITheme = this._resolveCaptureAITheme(captureStrokeIds, captureBounds, this.aiCluster.fallbackColor);
    const aiCfg = this.settings.ai;
    const hasKey = Boolean(aiCfg.apiKey || aiCfg.protocol === 'ollamaLocal');

    if (!hasKey) {
      this.cancelAICapture();
      const modeToDemo = {
        concise: 'quadratic',
        plotOnly: 'quadratic',
        detailed: 'derivative',
        grade: 'grade',
        practice: 'practice',
        typeset: 'typeset',
      };
      const demoId = modeToDemo[activeTaskMode] || 'quadratic';
      const res = await runMockAIDemo(demoId, '', { taskMode: activeTaskMode });
      this.pushAICard({
        ...res,
        aiTheme: resolvedAITheme,
        sourceLassoBounds: captureBounds,
        sourceStrokeIds: captureStrokeIds,
      });
      this.cb.showToast(`未配置 API Key，已以「${AI_TASK_MODES[activeTaskMode]?.fullLabel || '离线演示'}」展示完整流程`);
      return;
    }

    this.aiCluster.analyzing = true;
    this.renderAICaptureUI();

    try {
      const b = captureBounds;
      const p1 = this.worldToLocal(b.x, b.y);
      const p2 = this.worldToLocal(b.x + b.width, b.y + b.height);
      const snap = captureCompositeRegion({
        region: { x: p1.x, y: p1.y, width: p2.x - p1.x, height: p2.y - p1.y },
        inkCanvas: this.els.inkCanvas,
        paperCanvas: this.els.paperBgCanvas,
        courseIframe: this.els.courseIframe,
        theme: this.settings.theme,
      });

      const res = await analyzeWithAI({
        aiConfig: aiCfg,
        imageDataUrl: snap.dataUrl,
        mode: this.aiCluster.mode,
        taskMode: activeTaskMode,
        surroundingContext: snap.surroundingContext,
      });
      this.pushAICard({
        ...res,
        aiTheme: resolvedAITheme,
        taskMode: activeTaskMode,
        snapshotDataUrl: snap.dataUrl,
        surroundingContext: snap.surroundingContext,
        sourceLassoBounds: captureBounds,
        sourceStrokeIds: captureStrokeIds,
      });
    } catch (err) {
      this.cb.showToast(err.message || 'AI 识别失败', 'error');
    } finally {
      this.cancelAICapture();
    }
  }

  async triggerMockAIDemo(demoId = 'quadratic', { taskMode = null, aiTheme = null } = {}) {
    this.cancelAICapture();
    if (!this.aiEnabled) {
      this.aiEnabled = true;
      this.updateToolbarActiveStates();
      this.renderAIMockBar();
    }
    const resolvedAITheme = aiTheme || resolveAIThemeFromHex(this._getActiveInkColor());
    const res = await runMockAIDemo(demoId, '', { taskMode });
    this.pushAICard({ ...res, aiTheme: resolvedAITheme });
    this.cb.showToast('已完成离线演示卡片生成（KaTeX + 参数化绘图）', 'success');
  }

  pushAICard({
    result,
    elapsedSec,
    isMock,
    demoId = null,
    taskMode = null,
    aiTheme = null,
    snapshotDataUrl = null,
    surroundingContext = '',
    sourceLassoBounds = null,
    sourceStrokeIds = null,
  }) {
    const resolvedMode = taskMode || this.aiTaskMode || 'concise';
    const resolvedTheme = aiTheme === 'dark' || aiTheme === 'light'
      ? aiTheme
      : resolveAIThemeFromHex(this._getActiveInkColor());
    const card = {
      id: uid('aicard'),
      result,
      elapsedSec,
      isMock,
      demoId,
      taskMode: resolvedMode,
      aiTheme: resolvedTheme,
      snapshotDataUrl,
      surroundingContext,
      sourceLassoBounds,
      sourceStrokeIds,
      paramValues: null,
      practiceUIState: {},
      createdAt: Date.now(),
      followUpOpen: false,
      followUpLoading: false,
      upgradingMode: false,
    };
    // 严格单焦点卡（绝不在右侧竖向堆叠多张完整卡片）；全部历史收敛至 24 条 aiHistory
    this.aiCards = [card];
    this.aiHistory.unshift(card);
    if (this.aiHistory.length > 24) this.aiHistory.pop();
    this.renderAIMockBar();
    this.renderAICards();
  }

  async reanalyzeFocusCard(card, nextTaskMode) {
    if (!card || card.upgradingMode) return;
    card.upgradingMode = true;
    this.renderAICards();
    try {
      const hasKey = Boolean(this.settings.ai.apiKey || this.settings.ai.protocol === 'ollamaLocal');
      const res = hasKey && !card.isMock
        ? await analyzeWithAI({
            aiConfig: this.settings.ai,
            imageDataUrl: card.snapshotDataUrl || null,
            mode: 'encircle',
            taskMode: nextTaskMode,
            surroundingContext: card.surroundingContext || '',
            previousResult: card.result,
          })
        : await runMockAIDemo(card.demoId || 'quadratic', '', { taskMode: nextTaskMode });
      this.pushAICard({
        ...res,
        aiTheme: card.aiTheme || 'light',
        taskMode: nextTaskMode,
        snapshotDataUrl: card.snapshotDataUrl,
        surroundingContext: card.surroundingContext,
        sourceLassoBounds: card.sourceLassoBounds,
        sourceStrokeIds: card.sourceStrokeIds,
      });
    } catch (err) {
      this.cb.showToast(err.message || '切换模式重算失败', 'error');
    } finally {
      card.upgradingMode = false;
      this.renderAICards();
    }
  }

  _renderGradingBlockHTML(card, grading) {
    if (!grading) return '';
    const vMap = {
      correct: { label: '全部正确', cls: 'is-correct', ic: 'check' },
      partial: { label: '部分有误', cls: 'is-partial', ic: 'alert-circle' },
      incorrect: { label: '存在错误', cls: 'is-incorrect', ic: 'x-circle' },
    };
    const v = vMap[grading.verdict] || vMap.partial;
    const checks = Array.isArray(grading.lineChecks) ? grading.lineChecks : [];
    return `
      <div class="studio-grade-head ${v.cls}">
        ${icon(v.ic, 'ib-icon--xs')}
        <span>${v.label}${grading.summary ? ` · ${formatRichMathText(grading.summary)}` : ''}</span>
      </div>
      ${checks.length > 0 ? `
        <div class="studio-grade-list">
          ${checks.map((lc) => {
            const rowCls = lc.status === 'error' ? 'is-error' : lc.status === 'warning' ? 'is-warning' : 'is-correct';
            const rowIc = lc.status === 'error' ? 'x-circle' : lc.status === 'warning' ? 'alert-circle' : 'check';
            return `
              <div class="studio-grade-row ${rowCls}">
                <div class="studio-grade-row__top">
                  <span class="studio-grade-icon">${icon(rowIc, 'ib-icon--xs')}</span>
                  <span style="font-size:11px;color:var(--ib-text-tertiary);flex:none">第 ${lc.stepIndex} 步</span>
                  <span style="overflow-x:auto;flex:1">${renderLatexToHTML(lc.originalLatex)}</span>
                </div>
                ${lc.diagnosis ? `<div class="studio-grade-diag">${formatRichMathText(lc.diagnosis)}</div>` : ''}
                ${lc.correctionLatex ? `
                  <div class="studio-grade-corr">
                    <span style="overflow-x:auto;flex:1">${renderLatexToHTML(lc.correctionLatex)}</span>
                    <button type="button" class="ib-ai-src-pin-btn" data-pin-formula-raw="${escapeHTML(lc.correctionLatex)}" title="将订正公式透明贴入页面">${icon('paste-canvas')}贴订正</button>
                  </div>
                ` : ''}
              </div>
            `;
          }).join('')}
        </div>
      ` : ''}
    `;
  }

  renderAICards() {
    const host = this.els.aiCardsHost;
    if (!host) return;
    if (this.aiCardPlotController) {
      this.aiCardPlotController.destroy();
      this.aiCardPlotController = null;
    }
    if (this.aiCards.length === 0) {
      this.aiCardDragOffset = { x: 0, y: 0 };
      host.style.transform = '';
      host.innerHTML = '';
      return;
    }

    const card = this.aiCards[0];
    const cardTheme = card.aiTheme === 'dark' ? 'dark' : 'light';
    const r = card.result || {};
    const hasSteps = Array.isArray(r.steps) && r.steps.length > 0;
    const hasPlot = Boolean(r.plotSpec && ((r.plotSpec.curves && r.plotSpec.curves.length) || r.plotSpec.svgMarkup));
    const hasTables = Array.isArray(r.tables) && r.tables.length > 0;
    const hasGrading = Boolean(r.grading);
    const hasPractice = Array.isArray(r.practiceItems) && r.practiceItems.length > 0;
    const isTypeset = r.intent === 'typeset';
    const isPurePlot = hasPlot && !hasSteps && !r.finalAnswerLatex && !hasTables && !hasGrading && !hasPractice;
    const isSinglePractice = hasPractice && r.practiceItems.length === 1 && !hasPlot && !hasSteps && !hasTables;

    const titleMap = {
      plot: '函数图像',
      solve: hasSteps ? '分步解答' : '解答',
      both: hasSteps ? '分步解答' : '图像与结论',
      typeset: '印刷公式',
      grade: '批改',
      practice: '变式练习',
    };
    const cardTitle = titleMap[r.intent] || (hasPlot ? '函数图像' : '解答');
    const canReplaceStrokes = Boolean(card.sourceStrokeIds && card.sourceStrokeIds.length > 0 && r.recognizedExpression);

    // 智能底栏主按钮（去重：单图结果直接单放，混合结果贴完整卡，转公式支持替换原笔迹）
    let primaryActionHTML = `<button type="button" class="ib-ai-action ib-ai-action--primary" data-ai-pin="${card.id}">${icon('paste-canvas')}贴入完整卡</button>`;
    if (isTypeset && canReplaceStrokes) {
      primaryActionHTML = `<button type="button" class="ib-ai-action ib-ai-action--primary" data-ai-replace-strokes="${card.id}">${icon('paste-canvas')}替换原笔迹</button>`;
    } else if (isTypeset) {
      primaryActionHTML = `<button type="button" class="ib-ai-action ib-ai-action--primary" data-pin-formula-raw="${escapeHTML(r.recognizedExpression || '')}">${icon('paste-canvas')}贴印刷公式</button>`;
    } else if (isPurePlot) {
      primaryActionHTML = `<button type="button" class="ib-ai-action ib-ai-action--primary" data-ai-pin-asset="${card.id}" data-asset-kind="${r.plotSpec.svgMarkup ? 'svgDiagram' : 'functionPlot'}" data-asset-idx="0">${icon('paste-canvas')}放到页面</button>`;
    } else if (isSinglePractice) {
      primaryActionHTML = `<button type="button" class="ib-ai-action ib-ai-action--primary" data-ai-pin-asset="${card.id}" data-asset-kind="practiceCard" data-asset-idx="0">${icon('paste-canvas')}放演练题</button>`;
    }

    // 智能语境第二按钮：极简无步骤 -> 「展开详解」；已有步骤或纯图以外 -> 「变式」
    let contextActionHTML = '';
    if (!hasSteps && !hasGrading && !hasPractice && !isTypeset) {
      contextActionHTML = `<button type="button" class="ib-ai-action" data-ai-upgrade="detailed" ${card.upgradingMode ? 'disabled' : ''}>${card.upgradingMode ? '展开中' : '展开详解'}</button>`;
    } else if (!hasPractice && !isTypeset) {
      contextActionHTML = `<button type="button" class="ib-ai-action" data-ai-upgrade="practice" ${card.upgradingMode ? 'disabled' : ''}>${card.upgradingMode ? '出题中' : '变式'}</button>`;
    }

    host.innerHTML = `
      <section class="ib-ai-card" data-aicard-id="${card.id}" data-ai-intent="${escapeHTML(r.intent || 'solve')}" data-ai-theme="${cardTheme}">
        <div class="ib-ai-card__head" data-ai-card-drag="${card.id}" title="按住顶栏拖动位置">
          <span class="ib-ai-badge">${icon('ai-spark')}</span>
          <span class="ib-ai-card__title">${cardTitle}</span>
          <span class="ib-ai-card__tag">${card.isMock ? '离线样板' : 'KaTeX'}</span>
          <span class="ib-num" style="margin-left:auto;margin-right:4px;font-size:11px;color:var(--ib-text-tertiary)">${card.elapsedSec} s</span>
          <button type="button" class="ib-ai-card__close-btn" data-ai-close="${card.id}" title="关闭">${icon('close', 'ib-icon--xs')}</button>
        </div>

        ${r.recognizedExpression && !isTypeset ? `
          <div class="ib-ai-card__src">
            <span class="ib-ai-card__src-label">识别</span>
            <span style="overflow-x:auto;flex:1">${renderLatexToHTML(r.recognizedExpression)}</span>
            <button type="button" class="ib-ai-src-pin-btn" data-pin-formula-raw="${escapeHTML(r.recognizedExpression)}" title="将印刷体公式透明贴上页面">贴公式</button>
          </div>` : ''}

        <div class="ib-ai-card__body">
          ${isTypeset && r.recognizedExpression ? `
            <div class="ib-ai-typeset-hero">${renderLatexToHTML(r.recognizedExpression, { displayMode: true })}</div>
          ` : ''}

          ${r.summary ? `<p class="ib-ai-summary">${formatRichMathText(r.summary)}</p>` : ''}

          ${hasGrading ? this._renderGradingBlockHTML(card, r.grading) : ''}

          ${hasSteps ? `
            <ol class="ib-steps">
              ${r.steps.map((st) => `
                <li>
                  <div>${formatRichMathText(st.title)}</div>
                  ${st.latex ? `<div>${renderLatexToHTML(st.latex)}</div>` : ''}
                  ${st.explanation ? `<div style="font-size:12px;color:var(--ib-text-tertiary);line-height:1.8">${formatRichMathText(st.explanation)}</div>` : ''}
                </li>
              `).join('')}
            </ol>` : ''}

          ${hasPlot ? `
            <div style="margin:6px 0 8px">
              ${!isPurePlot ? `
                <div class="studio-asset-bar">
                  <div class="ib-plot-legend" style="margin:0;padding:0">
                    <span><i class="ib-plot-legend__key"></i>${formatRichMathText(r.plotSpec.title || '函数图像')}</span>
                  </div>
                  <button type="button" class="studio-asset-pin-btn" data-ai-pin-asset="${card.id}" data-asset-kind="${r.plotSpec.svgMarkup ? 'svgDiagram' : 'functionPlot'}" data-asset-idx="0" title="仅将图像放上页面，可直接在其上方手写批注">${icon('paste-canvas')}单独放上页面</button>
                </div>` : ''}
              <div class="studio-ai-plot-host" data-plot-for="${card.id}"></div>
            </div>` : ''}

          ${hasTables ? r.tables.map((tbl, tIdx) => `
            <div style="margin:8px 0 8px">
              <div class="studio-asset-bar">
                <span style="font-size:12px;font-weight:600;color:var(--ib-text-secondary)">${formatRichMathText(tbl.title || `数据表 ${tIdx + 1}`)}</span>
                <button type="button" class="studio-asset-pin-btn" data-ai-pin-asset="${card.id}" data-asset-kind="table" data-asset-idx="${tIdx}" title="仅将表格放上页面，可直接在其上方手写批注">${icon('paste-canvas')}单独放上页面</button>
              </div>
              ${this._renderMathTableHTML(tbl)}
            </div>
          `).join('') : ''}

          ${hasPractice ? `
            <div class="studio-practice-list">
              ${r.practiceItems.map((item, pIdx) => {
                const st = card.practiceUIState?.[item.id] || { showHint: false, showAnswer: false };
                return `
                  <div>
                    ${!isSinglePractice ? `
                      <div class="studio-asset-bar">
                        <span style="font-size:11.5px;font-weight:600;color:var(--ib-text-secondary)">变式 ${pIdx + 1}</span>
                        <button type="button" class="studio-asset-pin-btn" data-ai-pin-asset="${card.id}" data-asset-kind="practiceCard" data-asset-idx="${pIdx}" title="单独放上页面作为课堂演练题">${icon('paste-canvas')}单独放上页面</button>
                      </div>
                    ` : ''}
                    ${renderPracticeItemHTML(item, st)}
                  </div>
                `;
              }).join('')}
            </div>
          ` : ''}

          ${r.finalAnswerLatex ? `
            <div class="ib-answer">
              <span class="ib-answer__label">答</span>
              <span style="overflow-x:auto">${renderLatexToHTML(r.finalAnswerLatex)}</span>
            </div>` : ''}
        </div>

        ${card.followUpOpen ? `
          <div class="studio-ai-followup">
            <div class="ib-input"><input type="text" data-fu-input="${card.id}" placeholder="输入追问，例如：求单调递增区间…" ${card.followUpLoading ? 'disabled' : ''} /></div>
            <button type="button" class="ib-btn ib-btn--sm ib-btn--primary" data-fu-send="${card.id}" ${card.followUpLoading ? 'disabled' : ''}>${card.followUpLoading ? '思考中' : '发送'}</button>
          </div>` : ''}

        <div class="ib-ai-actions">
          ${primaryActionHTML}
          ${contextActionHTML}
          <button type="button" class="ib-ai-action" data-ai-copy="${card.id}">${icon('copy')}复制</button>
          <button type="button" class="ib-ai-action" data-ai-fu="${card.id}">${icon('chat')}追问</button>
        </div>
      </section>
    `;

    // 恢复或清空浮卡拖拽偏移，并绑定整条顶栏非按钮区自由拖移（钳位在编辑器视口内）
    const applyFloatCardTransform = () => {
      const dx = Math.round(this.aiCardDragOffset?.x || 0);
      const dy = Math.round(this.aiCardDragOffset?.y || 0);
      host.style.transform = (dx === 0 && dy === 0) ? '' : `translate3d(${dx}px, ${dy}px, 0)`;
    };
    applyFloatCardTransform();

    const aiHead = host.querySelector(`[data-ai-card-drag="${card.id}"]`);
    const aiCardEl = host.querySelector(`[data-aicard-id="${card.id}"]`);
    aiHead?.addEventListener('pointerdown', (e) => {
      if (e.target.closest('button')) return;
      e.stopPropagation();
      e.preventDefault();
      aiCardEl?.classList.add('is-dragging');
      const startX = e.clientX;
      const startY = e.clientY;
      const origDx = this.aiCardDragOffset?.x || 0;
      const origDy = this.aiCardDragOffset?.y || 0;
      const stageRect = this.els.stage?.getBoundingClientRect() || { left: 0, top: 0, right: window.innerWidth, bottom: window.innerHeight };
      const curRect = host.getBoundingClientRect();
      const baseLeft = curRect.left - origDx;
      const baseTop = curRect.top - origDy;
      const baseRight = curRect.right - origDx;
      const minDx = stageRect.left + 8 - baseLeft;
      const maxDx = stageRect.right - 8 - baseRight;
      const minDy = stageRect.top + 8 - baseTop;
      const maxDy = Math.max(minDy, stageRect.bottom - 96 - baseTop);
      const onMove = (me) => {
        const nextDx = Math.max(minDx, Math.min(maxDx, origDx + (me.clientX - startX)));
        const nextDy = Math.max(minDy, Math.min(maxDy, origDy + (me.clientY - startY)));
        this.aiCardDragOffset = { x: Math.round(nextDx), y: Math.round(nextDy) };
        applyFloatCardTransform();
      };
      const onUp = () => {
        aiCardEl?.classList.remove('is-dragging');
        window.removeEventListener('pointermove', onMove);
        window.removeEventListener('pointerup', onUp);
      };
      window.addEventListener('pointermove', onMove);
      window.addEventListener('pointerup', onUp);
    });

    // 挂载 60fps 交互式含参函数图 / 参数化 SVG（严格跟随发给 AI 的墨迹颜色主题，绝不随系统深浅模式串色）
    const plotHost = host.querySelector(`[data-plot-for="${card.id}"]`);
    if (plotHost && r.plotSpec) {
      this.aiCardPlotController = renderPlotIntoElement(plotHost, r.plotSpec, {
        width: 316,
        height: 192,
        theme: cardTheme,
        locked: true,
        showInlineControls: true,
        showWatermark: false,
        initialValues: card.paramValues || null,
        onParamChange: (vals) => {
          card.paramValues = { ...vals };
        },
      });
    }

    // 绑定单张焦点卡操作
    host.querySelectorAll('[data-ai-pin]').forEach((btn) => {
      btn.addEventListener('click', () => this.pinAICardToCanvas(card));
    });
    host.querySelectorAll('[data-ai-pin-asset]').forEach((btn) => {
      btn.addEventListener('click', () => {
        this.pinStandaloneAssetToCanvas(card, btn.dataset.assetKind, Number(btn.dataset.assetIdx || 0));
      });
    });
    host.querySelectorAll('[data-pin-formula-raw]').forEach((btn) => {
      btn.addEventListener('click', () => {
        const latex = btn.dataset.pinFormulaRaw;
        if (latex) this.pinFormulaBlockToCanvas(latex, null, cardTheme);
      });
    });
    host.querySelectorAll('[data-ai-replace-strokes]').forEach((btn) => {
      btn.addEventListener('click', () => this.replaceStrokesWithFormula(card));
    });
    host.querySelectorAll('[data-ai-upgrade]').forEach((btn) => {
      btn.addEventListener('click', () => this.reanalyzeFocusCard(card, btn.dataset.aiUpgrade));
    });

    // 变式题提示与答案折叠切换（默认不剧透）
    host.querySelectorAll('[data-pr-hint]').forEach((btn) => {
      btn.addEventListener('click', () => {
        const pid = btn.dataset.prHint;
        const prev = card.practiceUIState[pid] || { showHint: false, showAnswer: false };
        card.practiceUIState[pid] = { ...prev, showHint: !prev.showHint };
        this.renderAICards();
      });
    });
    host.querySelectorAll('[data-pr-ans]').forEach((btn) => {
      btn.addEventListener('click', () => {
        const pid = btn.dataset.prAns;
        const prev = card.practiceUIState[pid] || { showHint: false, showAnswer: false };
        card.practiceUIState[pid] = { ...prev, showAnswer: !prev.showAnswer };
        this.renderAICards();
      });
    });

    host.querySelectorAll('[data-ai-copy]').forEach((btn) => {
      btn.addEventListener('click', async () => {
        const lines = [];
        if (r.recognizedExpression) lines.push(r.recognizedExpression);
        for (const s of r.steps || []) if (s.latex) lines.push(s.latex);
        if (r.finalAnswerLatex) lines.push(r.finalAnswerLatex);
        const text = lines.join('\n');
        try {
          await navigator.clipboard.writeText(text);
          this.cb.showToast('已复制标准 LaTeX 到剪贴板', 'success');
        } catch (_) {
          this.cb.showToast('已生成 LaTeX：' + text.slice(0, 48));
        }
      });
    });

    host.querySelectorAll('[data-ai-fu]').forEach((btn) => {
      btn.addEventListener('click', () => {
        card.followUpOpen = !card.followUpOpen;
        this.renderAICards();
        if (card.followUpOpen) host.querySelector(`[data-fu-input="${card.id}"]`)?.focus();
      });
    });
    host.querySelectorAll('[data-fu-send]').forEach((btn) => {
      btn.addEventListener('click', () => this.submitFollowUp(btn.dataset.fuSend));
    });
    host.querySelectorAll('[data-fu-input]').forEach((inp) => {
      inp.addEventListener('keydown', (e) => {
        e.stopPropagation();
        if (e.key === 'Enter') this.submitFollowUp(inp.dataset.fuInput);
      });
    });

    host.querySelectorAll('[data-ai-close]').forEach((btn) => {
      btn.addEventListener('click', () => {
        this.aiCards = [];
        this.aiCardDragOffset = { x: 0, y: 0 };
        this.renderAICards();
      });
    });
  }

  pinFormulaBlockToCanvas(latex, bounds = null, aiTheme = null) {
    if (!latex) return null;
    this.pushUndoSnapshot();
    const tr = this.getWorldTransform();
    const offset = ((this.getActiveLayer().pinnedCards || []).length % 4) * 20;
    const resolvedTheme = aiTheme === 'dark' || aiTheme === 'light'
      ? aiTheme
      : (this.aiCards[0]?.aiTheme || resolveAIThemeFromHex(this._getActiveInkColor()));
    const pinned = {
      id: uid('pin'),
      kind: 'ai',
      displayMode: 'standalone',
      assetKind: 'formulaBlock',
      aiTheme: resolvedTheme,
      title: '印刷公式',
      formulaLatex: String(latex).trim(),
      x: bounds ? Math.round(bounds.x) : Math.round(tr.offsetX + 120 + offset),
      y: bounds ? Math.round(bounds.y) : Math.round(tr.offsetY + 110 + offset),
      width: bounds ? Math.max(200, Math.round(bounds.width + 44)) : 280,
      height: bounds ? Math.max(72, Math.round(bounds.height + 24)) : 84,
    };
    this.getActiveLayer().pinnedCards.push(anchorItem(pinned, this.getScrollRegions()));
    this.selectedPinnedId = pinned.id;
    this.persistNoteData();
    this.renderDomOverlays();
    this.broadcastProjectionState();
    this.cb.showToast('已将透明印刷体公式贴上页面', 'success');
    return pinned;
  }

  replaceStrokesWithFormula(card) {
    const latex = card?.result?.recognizedExpression;
    if (!latex) return;
    const layer = this.getActiveLayer();
    const ids = new Set(card.sourceStrokeIds || []);
    this.pushUndoSnapshot();
    if (ids.size > 0) {
      layer.strokes = (layer.strokes || []).filter((s) => !ids.has(s.id));
    }
    const b = card.sourceLassoBounds;
    const tr = this.getWorldTransform();
    const pinned = {
      id: uid('pin'),
      kind: 'ai',
      displayMode: 'standalone',
      assetKind: 'formulaBlock',
      aiTheme: card.aiTheme === 'dark' ? 'dark' : 'light',
      title: '印刷公式',
      formulaLatex: String(latex).trim(),
      x: b ? Math.round(b.x) : Math.round(tr.offsetX + 120),
      y: b ? Math.round(b.y) : Math.round(tr.offsetY + 110),
      width: b ? Math.max(200, Math.round(b.width + 44)) : 280,
      height: b ? Math.max(72, Math.round(b.height + 24)) : 84,
    };
    layer.pinnedCards.push(anchorItem(pinned, this.getScrollRegions()));
    card.sourceStrokeIds = [];
    this.selectedPinnedId = pinned.id;
    this.persistNoteData();
    this.renderInk();
    this.renderDomOverlays();
    this.renderAICards();
    this.broadcastProjectionState();
    this.cb.showToast('已原地替换为印刷体公式（可随时按 ⌘Z 撤销）', 'success');
  }

  async submitFollowUp(cardId) {
    const card = this.aiCards.find((c) => c.id === cardId);
    const input = this.els.aiCardsHost?.querySelector(`[data-fu-input="${cardId}"]`);
    const q = input?.value.trim();
    if (!card || !q) return;

    card.followUpLoading = true;
    this.renderAICards();
    try {
      const hasKey = Boolean(this.settings.ai.apiKey || this.settings.ai.protocol === 'ollamaLocal');
      const res = hasKey && !card.isMock
        ? await analyzeWithAI({
            aiConfig: this.settings.ai,
            imageDataUrl: null,
            mode: 'followup',
            followUpQuestion: q,
            previousResult: card.result,
          })
        : await runMockAIDemo(card.demoId || 'quadratic', q);
      card.followUpOpen = false;
      this.pushAICard({ ...res, aiTheme: card.aiTheme || 'light' });
    } catch (err) {
      this.cb.showToast(err.message || '追问失败', 'error');
    } finally {
      card.followUpLoading = false;
      this.renderAICards();
    }
  }

  pinAICardToCanvas(card) {
    this.pushUndoSnapshot();
    const tr = this.getWorldTransform();
    const liveParamVals = this.aiCardPlotController?.getValues?.() || card.paramValues || null;
    const pinned = {
      id: uid('pin'),
      kind: 'ai',
      aiTheme: card.aiTheme === 'dark' ? 'dark' : 'light',
      title: card.result.plotSpec ? 'AI 解答与函数图' : 'AI 分步解答',
      result: deepClone(card.result),
      parameterValues: liveParamVals ? deepClone(liveParamVals) : null,
      x: Math.round(tr.offsetX + (this.noteData.docType === 'paper' ? 460 : 120)),
      y: Math.round(tr.offsetY + 96),
      width: 360,
      height: null,
    };
    this.getActiveLayer().pinnedCards.push(anchorItem(pinned, this.getScrollRegions()));
    this.selectedPinnedId = pinned.id;
    this.persistNoteData();
    this.renderDomOverlays();
    this.broadcastProjectionState();
    this.cb.showToast('已将高清 AI 卡片贴入当前画布，可自由拖拽与缩放', 'success');
  }

  pinStandaloneAssetToCanvas(card, assetKind, assetIdx = 0) {
    const r = card?.result;
    if (!r) return;
    const cardTheme = card.aiTheme === 'dark' ? 'dark' : 'light';
    if (assetKind === 'formulaBlock') {
      this.pinFormulaBlockToCanvas(r.recognizedExpression || r.finalAnswerLatex, null, cardTheme);
      return;
    }
    const isTable = assetKind === 'table';
    const isPractice = assetKind === 'practiceCard';
    const table = isTable ? r.tables?.[assetIdx] : null;
    const practiceItem = isPractice ? r.practiceItems?.[assetIdx] : null;
    const plotSpec = (!isTable && !isPractice) ? r.plotSpec : null;
    if (!plotSpec && !table && !practiceItem) return;

    this.pushUndoSnapshot();
    const tr = this.getWorldTransform();
    const offset = ((this.getActiveLayer().pinnedCards || []).length % 4) * 24;
    const liveParamVals = (!isTable && !isPractice)
      ? (this.aiCardPlotController?.getValues?.() || card.paramValues || null)
      : null;

    const pinned = {
      id: uid('pin'),
      kind: 'ai',
      displayMode: 'standalone',
      aiTheme: cardTheme,
      assetKind: isTable
        ? 'table'
        : isPractice
          ? 'practiceCard'
          : (plotSpec.svgMarkup ? 'svgDiagram' : 'functionPlot'),
      title: isTable
        ? (table.title || '数学表格')
        : isPractice
          ? '课堂变式演练'
          : (plotSpec.title || (plotSpec.svgMarkup ? '几何示意图' : '函数图像')),
      plotSpec: plotSpec ? deepClone(plotSpec) : null,
      parameterValues: liveParamVals ? deepClone(liveParamVals) : null,
      table: table ? deepClone(table) : null,
      practiceItem: practiceItem ? deepClone(practiceItem) : null,
      showHint: false,
      showAnswer: false,
      x: Math.round(tr.offsetX + 110 + offset),
      y: Math.round(tr.offsetY + 96 + offset),
      width: isTable ? 420 : isPractice ? 400 : 380,
      height: isTable
        ? Math.max(150, 56 + ((table.rows?.length || 2) * 38))
        : isPractice
          ? 190
          : 256,
    };
    this.getActiveLayer().pinnedCards.push(anchorItem(pinned, this.getScrollRegions()));
    this.selectedPinnedId = pinned.id;
    this.persistNoteData();
    this.renderDomOverlays();
    this.broadcastProjectionState();
    this.cb.showToast(
      isPractice
        ? '已将演练题放上页面，支持点击揭晓答案与直接板演'
        : '已将图/表单独放上页面（保留实时调参，可直接在其上方手写批注）',
      'success'
    );
  }

  // ---------- 右侧页面 / 图层管理抽屉 ----------

  renderPageDrawer() {
    const host = this.els.drawerHost;
    if (!host) return;
    if (!this.pageDrawerOpen) {
      host.innerHTML = '';
      return;
    }

    const isPaper = this.noteData.docType === 'paper';
    let listHTML = '';

    if (isPaper) {
      const activePage = this.getActiveLayer();
      listHTML = `
        <div class="ib-form-group" style="margin-bottom:4px">
          <div class="ib-form-row" style="grid-template-columns:80px 1fr;min-height:40px;padding:4px 10px">
            <span class="ib-form-row__label" style="font-size:12px">本页纸纹</span>
            <select class="ib-select" id="dr-page-tpl">
              ${PAPER_TEMPLATES.map((t) => `<option value="${t.id}" ${activePage.template === t.id ? 'selected' : ''}>${t.label}</option>`).join('')}
            </select>
          </div>
          <div class="ib-form-row" style="grid-template-columns:80px 1fr;min-height:40px;padding:4px 10px">
            <span class="ib-form-row__label" style="font-size:12px">本页纸色</span>
            <select class="ib-select" id="dr-page-color">
              ${PAPER_COLORS.map((c) => `<option value="${c.id}" ${activePage.paperColor === c.id ? 'selected' : ''}>${c.name}</option>`).join('')}
            </select>
          </div>
        </div>
        ${this.noteData.pages.map((p, idx) => `
          <div class="studio-layer-card ${idx === this.noteData.activePageIndex ? 'is-active' : ''}" data-dr-page="${idx}">
            <div class="studio-layer-thumb">${idx + 1}</div>
            <div class="studio-layer-info">
              <b>${escapeHTML(p.title || `第 ${idx + 1} 页`)}</b>
              <span>${p.strokes.length} 笔 · ${p.tapes.length} 胶带 · ${p.pinnedCards.length} 卡片</span>
            </div>
            ${this.noteData.pages.length > 1 ? `<button type="button" class="studio-mini-btn" data-dr-delpage="${idx}" title="删除本页">${icon('trash')}</button>` : ''}
          </div>
        `).join('')}
      `;
    } else {
      const globalOn = Boolean(this.noteData.globalBlackboardOn);
      const gl = this.noteData.globalLayer || createEmptyLayer('global:blackboard', '全局悬浮黑板层');
      listHTML = `
        <div class="studio-layer-card ${globalOn ? 'is-active' : ''}" id="dr-global-toggle">
          <div class="studio-layer-thumb" style="background:var(--ib-warning-soft);color:var(--ib-warning)">全</div>
          <div class="studio-layer-info">
            <b>全局悬浮黑板层</b>
            <span>跨章节常驻 · ${gl.strokes.length} 笔 · ${gl.tapes.length} 胶带</span>
          </div>
          <button type="button" class="ib-switch ${globalOn ? 'is-on' : ''}" aria-pressed="${globalOn}"></button>
        </div>
        <div class="ib-form-title" style="margin:6px 2px 0">已捕获的课件章节图层（${this.noteData.layerOrder.length}）</div>
        ${this.noteData.layerOrder.map((key, idx) => {
          const ly = this.noteData.layers[key];
          if (!ly) return '';
          const isAct = !globalOn && this.noteData.activeSceneKey === key;
          return `
            <div class="studio-layer-card ${isAct ? 'is-active' : ''}" data-dr-scene="${escapeHTML(key)}">
              <div class="studio-layer-thumb">${idx + 1}</div>
              <div class="studio-layer-info">
                <b title="${escapeHTML(ly.title || key)}">${escapeHTML(ly.title || key)}</b>
                <span class="ib-mono">${escapeHTML(key.slice(0, 26))}</span>
                <span>${ly.strokes.length} 笔 · ${ly.tapes.length} 胶带 · ${ly.pinnedCards.length} 卡片</span>
              </div>
            </div>
          `;
        }).join('')}
      `;
    }

    host.innerHTML = `
      <aside class="studio-drawer" aria-label="页面与图层管理">
        <div class="studio-drawer__head">
          <b>${isPaper ? '页面管理' : '课件章节与图层'}</b>
          <button type="button" class="ib-icon-btn" id="dr-close" style="width:28px;height:28px" title="关闭">${icon('close', 'ib-icon--xs')}</button>
        </div>
        <div class="studio-drawer__body">${listHTML}</div>
        <div class="studio-drawer__foot">
          <button type="button" class="ib-btn ib-btn--primary ib-btn--sm ib-btn--block" id="dr-add-blank">${icon('plus', 'ib-icon--xs')}${isPaper ? '新增空白页' : '新增空白草稿层'}</button>
          <div style="display:flex;gap:6px">
            <button type="button" class="ib-btn ib-btn--sm" style="flex:1" id="dr-reveal-tapes">揭晓全部胶带</button>
            <button type="button" class="ib-btn ib-btn--sm" style="flex:1" id="dr-cover-tapes">盖上全部胶带</button>
          </div>
          <button type="button" class="ib-btn ib-btn--sm ib-btn--block" id="dr-clear-layer" style="color:var(--ib-danger)">清空当前层笔迹</button>
        </div>
      </aside>
    `;

    host.querySelector('#dr-close')?.addEventListener('click', () => {
      this.pageDrawerOpen = false;
      this.updateToolbarActiveStates();
      this.renderPageDrawer();
    });
    host.querySelector('#dr-add-blank')?.addEventListener('click', () => this.addBlankPageOrLayer());
    host.querySelector('#dr-reveal-tapes')?.addEventListener('click', () => this.setAllTapesRevealed(true));
    host.querySelector('#dr-cover-tapes')?.addEventListener('click', () => this.setAllTapesRevealed(false));
    host.querySelector('#dr-clear-layer')?.addEventListener('click', () => this.clearCurrentLayer());

    if (isPaper) {
      host.querySelector('#dr-page-tpl')?.addEventListener('change', (e) => {
        this.getActiveLayer().template = e.target.value;
        this.persistNoteData();
        this.renderPaperBackground();
        this.broadcastProjectionState();
      });
      host.querySelector('#dr-page-color')?.addEventListener('change', (e) => {
        this.getActiveLayer().paperColor = e.target.value;
        this.persistNoteData();
        this.renderPaperBackground();
        this.broadcastProjectionState();
      });
      host.querySelectorAll('[data-dr-page]').forEach((el) => {
        el.addEventListener('click', (e) => {
          if (e.target.closest('[data-dr-delpage]')) return;
          this.noteData.activePageIndex = Number(el.dataset.drPage);
          this.clearLassoSelection();
          this.syncStageMetrics();
          this.renderAll();
          this.broadcastProjectionState();
        });
      });
      host.querySelectorAll('[data-dr-delpage]').forEach((btn) => {
        btn.addEventListener('click', (e) => {
          e.stopPropagation();
          const idx = Number(btn.dataset.drDelpage);
          if (this.noteData.pages.length <= 1) return;
          this.noteData.pages.splice(idx, 1);
          this.noteData.activePageIndex = Math.min(this.noteData.activePageIndex, this.noteData.pages.length - 1);
          this.note.pageCount = this.noteData.pages.length;
          this.clearLassoSelection();
          this.persistNoteData();
          this.syncStageMetrics();
          this.renderAll();
          this.broadcastProjectionState();
        });
      });
    } else {
      host.querySelector('#dr-global-toggle')?.addEventListener('click', () => {
        this.noteData.globalBlackboardOn = !this.noteData.globalBlackboardOn;
        this.clearLassoSelection();
        this.persistNoteData();
        this.updateScenePill();
        this.renderAll();
        this.broadcastProjectionState();
      });
      host.querySelectorAll('[data-dr-scene]').forEach((el) => {
        el.addEventListener('click', () => {
          const chosenKey = el.dataset.drScene;
          this.noteData.globalBlackboardOn = false;
          this.noteData.activeSceneKey = chosenKey;
          // 手动选择草稿层或非当前网页章节时锁定手动层，同章滚动不切回正文（P2-10）
          this.manualLayerKey = (chosenKey && chosenKey !== this.currentWebSceneKey) ? chosenKey : null;
          this.clearLassoSelection();
          this.updateScenePill();
          this.renderAll();
          this.broadcastProjectionState();
        });
      });
    }
  }

  addBlankPageOrLayer() {
    if (this.noteData.docType === 'paper') {
      const cur = this.getActiveLayer();
      const idx = this.noteData.pages.length + 1;
      this.noteData.pages.push({
        id: uid('page'),
        title: `第 ${idx} 页`,
        template: cur.template || 'lined',
        paperColor: cur.paperColor || 'ivory',
        width: 880,
        height: 1220,
        strokes: [],
        tapes: [],
        textBoxes: [],
        pinnedCards: [],
      });
      this.noteData.activePageIndex = this.noteData.pages.length - 1;
      this.note.pageCount = this.noteData.pages.length;
      this.clearLassoSelection();
      this.persistNoteData();
      this.syncStageMetrics();
      this.renderAll();
      this.broadcastProjectionState();
      this.cb.showToast(`已新增第 ${idx} 页`, 'success');
    } else {
      const id = `draft:${Date.now().toString(36)}`;
      const title = `空白草稿层 ${this.noteData.layerOrder.length + 1}`;
      this.noteData.layers[id] = createEmptyLayer(id, title);
      this.noteData.layerOrder.push(id);
      this.noteData.globalBlackboardOn = false;
      this.noteData.activeSceneKey = id;
      this.manualLayerKey = id;
      this.persistNoteData();
      this.updateScenePill();
      this.renderAll();
      this.broadcastProjectionState();
      this.cb.showToast(`已切换至「${title}」`, 'success');
    }
  }

  setAllTapesRevealed(revealed) {
    const layer = this.getActiveLayer();
    if (!layer.tapes || layer.tapes.length === 0) {
      this.cb.showToast('当前图层暂无记忆胶带');
      return;
    }
    this.pushUndoSnapshot();
    for (const tp of layer.tapes) tp.revealed = revealed;
    this.persistNoteData();
    this.renderInk();
    this.broadcastProjectionState();
    this.cb.showToast(revealed ? '已揭晓本层全部记忆胶带' : '已重新盖上本层全部记忆胶带');
  }

  clearCurrentLayer() {
    const layer = this.getActiveLayer();
    if (
      (layer.strokes?.length || 0) === 0 &&
      (layer.tapes?.length || 0) === 0 &&
      (layer.textBoxes?.length || 0) === 0 &&
      (layer.pinnedCards?.length || 0) === 0
    ) {
      this.cb.showToast('当前图层已经是空白的');
      return;
    }
    this.pushUndoSnapshot();
    layer.strokes = [];
    layer.tapes = [];
    layer.textBoxes = [];
    layer.pinnedCards = [];
    this.clearLassoSelection();
    this.persistNoteData();
    this.renderAll();
    this.broadcastProjectionState();
    this.cb.showToast('已清空当前图层（可随时按 ⌘Z 撤销）');
  }

  // ---------- 合成高清 PNG 导出 & JSON 备份 ----------

  /**
   * N5 + R9：基于括号配平递归 AST 解析器的 LaTeX -> Canvas 精准格式化器。
   * 严格保留多层嵌套分式、带指数分式、分母幂次与 n 次根式的数学分组与语义：
   * - \frac{1}{\frac{2}{3}} -> 1/(2/3)
   * - \frac{1}{2}^{2} / \left(\frac{1}{2}\right)^2 -> (1/2)²
   * - \sqrt[3]{8} -> ∛8
   * - \frac{1}{x^{2}} -> 1/(x²)
   * - \angle 2 = 58^{\circ} -> ∠2 = 58°
   * - f_{\max} = \frac{2}{3}, f_{\min} = -\frac{2}{3} -> f_max = 2/3, f_min = −2/3
   */
  _formatLatexForCanvas(latex) {
    if (!latex) return '';
    const SUP_MAP = {
      '0': '⁰', '1': '¹', '2': '²', '3': '³', '4': '⁴',
      '5': '⁵', '6': '⁶', '7': '⁷', '8': '⁸', '9': '⁹',
      '+': '⁺', '-': '⁻', '−': '⁻', '=': '⁼', '(': '⁽', ')': '⁾',
      'n': 'ⁿ', 'i': 'ⁱ',
    };
    const SUB_MAP = {
      '0': '₀', '1': '₁', '2': '₂', '3': '₃', '4': '₄',
      '5': '₅', '6': '₆', '7': '₇', '8': '₈', '9': '₉',
      '+': '₊', '-': '₋', '−': '₋', '=': '₌', '(': '₍', ')': '₎',
    };
    const CMD_SYMBOLS = {
      angle: '∠',
      triangle: '△',
      parallel: '∥',
      perp: '⊥',
      cong: '≅',
      sim: '∼',
      because: '∵',
      therefore: '∴',
      Leftrightarrow: '⇔',
      iff: '⇔',
      Rightarrow: '⇒',
      implies: '⇒',
      Leftarrow: '⇐',
      rightarrow: '→',
      to: '→',
      leftarrow: '←',
      leq: '≤',
      le: '≤',
      geq: '≥',
      ge: '≥',
      neq: '≠',
      ne: '≠',
      approx: '≈',
      equiv: '≡',
      times: '×',
      div: '÷',
      cdot: '·',
      pm: '±',
      mp: '∓',
      infty: '∞',
      notin: '∉',
      in: '∈',
      subseteq: '⊆',
      subset: '⊂',
      cup: '∪',
      cap: '∩',
      emptyset: '∅',
      varnothing: '∅',
      forall: '∀',
      exists: '∃',
      sum: '∑',
      prod: '∏',
      int: '∫',
      partial: '∂',
      circ: '°',
      alpha: 'α',
      beta: 'β',
      gamma: 'γ',
      delta: 'δ',
      Delta: 'Δ',
      varepsilon: 'ε',
      epsilon: 'ε',
      theta: 'θ',
      lambda: 'λ',
      mu: 'μ',
      pi: 'π',
      rho: 'ρ',
      sigma: 'σ',
      Sigma: 'Σ',
      varphi: 'φ',
      phi: 'φ',
      omega: 'ω',
      Omega: 'Ω',
    };
    const SKIP_SIZING_CMDS = new Set(['left', 'right', 'big', 'Big', 'bigg', 'Bigg', 'displaystyle', 'textstyle']);
    const TEXT_WRAPPER_CMDS = new Set(['text', 'mathrm', 'mathbf', 'mathit', 'operatorname', 'textbf', 'rm', 'bf']);
    const FRAC_CMDS = new Set(['frac', 'dfrac', 'tfrac', 'cfrac']);

    const src = String(latex);
    let pos = 0;

    const skipSpaces = () => {
      while (pos < src.length && /\s/.test(src[pos])) pos++;
    };

    const readCommandName = () => {
      // pos currently at '\\'
      pos++;
      if (pos >= src.length) return '';
      if (/[a-zA-Z]/.test(src[pos])) {
        const start = pos;
        while (pos < src.length && /[a-zA-Z]/.test(src[pos])) pos++;
        return src.slice(start, pos);
      }
      return src[pos++];
    };

    const parseRequiredArg = () => {
      skipSpaces();
      if (pos >= src.length) return [];
      if (src[pos] === '{') {
        pos++;
        const nodes = parseNodes('}');
        if (pos < src.length && src[pos] === '}') pos++;
        return nodes;
      }
      const single = parseSingleAtom();
      return single ? [single] : [];
    };

    const parseOptionalBracketArg = () => {
      skipSpaces();
      if (pos >= src.length || src[pos] !== '[') return null;
      pos++;
      const nodes = parseNodes(']');
      if (pos < src.length && src[pos] === ']') pos++;
      return nodes;
    };

    const parseSingleAtom = () => {
      if (pos >= src.length) return null;
      const ch = src[pos];
      if (ch === '{') {
        pos++;
        const nodes = parseNodes('}');
        if (pos < src.length && src[pos] === '}') pos++;
        return { type: 'group', nodes };
      }
      if (ch === '(') {
        const saved = pos;
        pos++;
        const inner = parseNodes(')');
        if (pos < src.length && src[pos] === ')') {
          pos++;
          return { type: 'paren', open: '(', close: ')', nodes: inner };
        }
        // 未闭合括号回退为普通字符
        pos = saved + 1;
        return { type: 'text', value: '(' };
      }
      if (ch === '\\') {
        const cmd = readCommandName();
        if (!cmd) return null;
        if (SKIP_SIZING_CMDS.has(cmd)) {
          // 跳过 \left / \right 尺寸修饰词，紧随其后的定界符（如 ( 或 )）交由外层正常解析
          return { type: 'noop' };
        }
        if (cmd === 'qquad' || cmd === 'quad') {
          return { type: 'space', value: '  ' };
        }
        if (cmd === ',' || cmd === ';' || cmd === ':' || cmd === '!' || cmd === ' ') {
          return { type: 'space', value: ' ' };
        }
        if (cmd === '{' || cmd === '}') {
          return { type: 'text', value: cmd };
        }
        if (FRAC_CMDS.has(cmd)) {
          const num = parseRequiredArg();
          const den = parseRequiredArg();
          return { type: 'frac', num, den };
        }
        if (cmd === 'sqrt') {
          const index = parseOptionalBracketArg();
          const body = parseRequiredArg();
          return { type: 'sqrt', index, body };
        }
        if (TEXT_WRAPPER_CMDS.has(cmd)) {
          const body = parseRequiredArg();
          return { type: 'textcmd', nodes: body };
        }
        return { type: 'cmd', name: cmd };
      }
      if (/\s/.test(ch)) {
        while (pos < src.length && /\s/.test(src[pos])) pos++;
        return { type: 'space', value: ' ' };
      }
      pos++;
      return { type: 'text', value: ch };
    };

    const parseNodes = (stopChar = '') => {
      const nodes = [];
      while (pos < src.length) {
        const ch = src[pos];
        if (stopChar && ch === stopChar) break;
        if (ch === '^' || ch === '_') {
          const kind = ch === '^' ? 'sup' : 'sub';
          pos++;
          const arg = parseRequiredArg();
          // 将上/下标绑定到紧邻的前一个非空白节点（如 \frac{1}{2}^{2} 或 (\frac{1}{2})^2 或 x_1^2）
          let targetIdx = nodes.length - 1;
          while (targetIdx >= 0 && nodes[targetIdx].type === 'space') targetIdx--;
          if (targetIdx >= 0) {
            const prev = nodes[targetIdx];
            if (prev.type === 'script') {
              prev[kind] = arg;
            } else {
              nodes[targetIdx] = {
                type: 'script',
                base: prev,
                sup: kind === 'sup' ? arg : null,
                sub: kind === 'sub' ? arg : null,
              };
            }
          } else {
            nodes.push({
              type: 'script',
              base: null,
              sup: kind === 'sup' ? arg : null,
              sub: kind === 'sub' ? arg : null,
            });
          }
          continue;
        }
        const atom = parseSingleAtom();
        if (!atom) break;
        if (atom.type !== 'noop') {
          nodes.push(atom);
        }
      }
      return nodes;
    };

    const unwrapNodes = (nodes) => {
      let arr = (nodes || []).filter((n) => n && n.type !== 'noop');
      while (arr.length > 0 && arr[0].type === 'space') arr = arr.slice(1);
      while (arr.length > 0 && arr[arr.length - 1].type === 'space') arr = arr.slice(0, -1);
      while (arr.length === 1 && arr[0].type === 'group') {
        arr = unwrapNodes(arr[0].nodes);
      }
      return arr;
    };

    const isCircOnly = (nodes) => {
      const arr = unwrapNodes(nodes);
      return arr.length === 1 && (
        (arr[0].type === 'cmd' && arr[0].name === 'circ') ||
        (arr[0].type === 'text' && arr[0].value === '°')
      );
    };

    const toSup = (str) => {
      const clean = str.trim();
      if (!clean) return '';
      const chars = Array.from(clean);
      if (chars.every((c) => SUP_MAP[c])) {
        return chars.map((c) => SUP_MAP[c]).join('');
      }
      return chars.length === 1 ? `^${clean}` : `^(${clean})`;
    };

    const toSub = (str) => {
      const clean = str.trim();
      if (!clean) return '';
      const chars = Array.from(clean);
      if (chars.every((c) => SUB_MAP[c])) {
        return chars.map((c) => SUB_MAP[c]).join('');
      }
      return `_${clean}`;
    };

    const isOuterParenthesized = (text) => {
      if (!text.startsWith('(') || !text.endsWith(')')) return false;
      let depth = 0;
      for (let i = 0; i < text.length; i++) {
        if (text[i] === '(') depth++;
        else if (text[i] === ')') {
          depth--;
          if (depth === 0 && i < text.length - 1) return false;
        }
      }
      return depth === 0;
    };

    const needsFracParens = (nodes, rendered, isDen) => {
      const arr = unwrapNodes(nodes);
      if (!rendered) return false;
      if (arr.length === 1 && arr[0].type === 'paren') return false;
      if (isOuterParenthesized(rendered)) return false;
      // 含嵌套分式时必须加括号（例如 \frac{1}{\frac{2}{3}} -> 1/(2/3)）
      if (arr.some((n) => n.type === 'frac')) return true;
      // 分母为带指数项时加括号（例如 \frac{1}{x^{2}} -> 1/(x²)）
      if (isDen && arr.length === 1 && arr[0].type === 'script' && arr[0].sup) return true;
      // 含加减乘除空格等二元结构时加括号
      if (/[+\-−/×÷±=\s]/.test(rendered)) return true;
      // 分母含乘积项（如 2x、3π）时加括号避免 1/2x 歧义
      if (isDen && !/^(?:\d+(?:\.\d+)?|[a-zA-Zα-ωΑ-Ωπ∞][₀-₉]?)$/.test(rendered)) {
        return true;
      }
      return false;
    };

    const renderNode = (node) => {
      if (!node) return '';
      switch (node.type) {
        case 'text':
          return node.value;
        case 'space':
          return node.value;
        case 'group':
        case 'textcmd':
          return renderNodes(node.nodes);
        case 'paren':
          return `${node.open}${renderNodes(node.nodes).trim()}${node.close}`;
        case 'cmd': {
          if (Object.prototype.hasOwnProperty.call(CMD_SYMBOLS, node.name)) {
            return CMD_SYMBOLS[node.name];
          }
          // 保留函数名与未知命令可读词，绝不盲删语义
          return node.name;
        }
        case 'frac': {
          const numText = renderNodes(node.num).trim();
          const denText = renderNodes(node.den).trim();
          const numOut = needsFracParens(node.num, numText, false) ? `(${numText})` : numText;
          const denOut = needsFracParens(node.den, denText, true) ? `(${denText})` : denText;
          return `${numOut}/${denOut}`;
        }
        case 'sqrt': {
          const bodyText = renderNodes(node.body).trim();
          const simpleBody = /^(?:\d+(?:\.\d+)?|[a-zA-Zα-ωΑ-Ωπ])$/.test(bodyText);
          const bodyOut = simpleBody || isOuterParenthesized(bodyText) ? bodyText : `(${bodyText})`;
          if (node.index && node.index.length > 0) {
            const idxText = renderNodes(node.index).trim();
            if (idxText === '3') return `∛${bodyOut}`;
            if (idxText === '4') return `∜${bodyOut}`;
            const supIdx = toSup(idxText);
            return `${supIdx}√${bodyOut}`;
          }
          return `√${bodyOut}`;
        }
        case 'script': {
          let baseStr = node.base ? renderNode(node.base) : '';
          // 分式直接加幂次（如 \frac{1}{2}^{2}）必须保留括号分组 -> (1/2)²
          if (node.sup && node.base && node.base.type === 'frac' && !isOuterParenthesized(baseStr)) {
            baseStr = `(${baseStr})`;
          }
          let subStr = '';
          if (node.sub) {
            subStr = toSub(renderNodes(node.sub));
          }
          let supStr = '';
          if (node.sup) {
            if (isCircOnly(node.sup)) {
              supStr = '°';
            } else {
              supStr = toSup(renderNodes(node.sup));
            }
          }
          return `${baseStr}${subStr}${supStr}`;
        }
        default:
          return '';
      }
    };

    const renderNodes = (nodes) => {
      let out = '';
      for (let i = 0; i < (nodes || []).length; i++) {
        const cur = nodes[i];
        const piece = renderNode(cur);
        // 避免 \angle 2 中间留下多余空格或 \text{设 } x 产生双单空格，同时保留 \quad 与 "sin x" 必要间隔
        if (cur.type === 'space' && cur.value === ' ' && (out.endsWith('∠') || out.endsWith('△') || out.endsWith(' '))) {
          continue;
        }
        out += piece;
      }
      return out;
    };

    const ast = parseNodes('');
    let out = renderNodes(ast);

    // 规范一元负号与多余空格（绝不破坏括号和结构）
    out = out
      .replace(/(^|[=,(（\s])-(?=\d|[a-zA-Zα-ωΑ-Ω(√∛∜∞])/g, '$1−')
      .replace(/ {3,}/g, '  ')
      .trim();

    return out;
  }

  _formatInlineMathForCanvas(text) {
    if (!text) return '';
    return String(text).replace(/\$([^$]+)\$/g, (_, expr) => this._formatLatexForCanvas(expr));
  }

  _drawRoundedRect(ctx, x, y, w, h, r) {
    const radius = Math.min(r, w * 0.5, h * 0.5);
    ctx.beginPath();
    ctx.moveTo(x + radius, y);
    ctx.arcTo(x + w, y, x + w, y + h, radius);
    ctx.arcTo(x + w, y + h, x, y + h, radius);
    ctx.arcTo(x, y + h, x, y, radius);
    ctx.arcTo(x, y, x + w, y, radius);
    ctx.closePath();
  }

  _drawWrappedText(ctx, text, x, y, maxWidth, lineHeight, maxLines = 4) {
    if (!text) return y;
    const chars = Array.from(String(text));
    let line = '';
    let curY = y;
    let linesDrawn = 0;
    for (let i = 0; i < chars.length; i++) {
      const ch = chars[i];
      if (ch === '\n') {
        ctx.fillText(line, x, curY);
        line = '';
        curY += lineHeight;
        linesDrawn++;
        if (linesDrawn >= maxLines) return curY;
        continue;
      }
      const next = line + ch;
      if (ctx.measureText(next).width > maxWidth && line) {
        ctx.fillText(line, x, curY);
        line = ch;
        curY += lineHeight;
        linesDrawn++;
        if (linesDrawn >= maxLines) return curY;
      } else {
        line = next;
      }
    }
    if (line && linesDrawn < maxLines) {
      ctx.fillText(line, x, curY);
      curY += lineHeight;
    }
    return curY;
  }

  _resolveDecodedCardImage(card) {
    if (!card || card.kind !== 'image' || !card.dataUrl) return null;
    const domImg = this.els.worldLayer?.querySelector(`[data-pin-id="${card.id}"] img.studio-pinned-img`);
    if (domImg && domImg.complete && domImg.naturalWidth > 0) return domImg;
    const cached = this.imageCache.get(card.dataUrl);
    if (cached && cached.complete && cached.naturalWidth > 0) return cached;
    return null;
  }

  _drawStandaloneTableToCanvas(ctx, table, x, y, w, h, isDark) {
    const headers = Array.isArray(table?.headers) ? table.headers : [];
    const rows = Array.isArray(table?.rows) ? table.rows : [];
    const allRows = headers.length ? [headers, ...rows] : rows;
    if (allRows.length === 0) return;
    const colCount = Math.max(1, ...allRows.map((r) => (Array.isArray(r) ? r.length : 0)));
    const rowH = Math.min(34, Math.max(22, (h - 12) / allRows.length));
    const colW = (w - 12) / colCount;
    const startX = x + 6;
    const startY = y + 6;

    ctx.save();
    ctx.strokeStyle = isDark ? 'rgba(255,255,255,0.14)' : 'rgba(28,30,34,0.14)';
    ctx.lineWidth = 1;
    ctx.textAlign = 'center';
    ctx.textBaseline = 'middle';

    allRows.forEach((row, rIdx) => {
      const ry = startY + rIdx * rowH;
      if (headers.length && rIdx === 0) {
        ctx.fillStyle = isDark ? '#2E3037' : '#F4F5F7';
        ctx.fillRect(startX, ry, w - 12, rowH);
      }
      for (let cIdx = 0; cIdx < colCount; cIdx++) {
        const cx = startX + cIdx * colW;
        ctx.strokeRect(cx, ry, colW, rowH);
        const rawCell = Array.isArray(row) ? String(row[cIdx] ?? '') : '';
        const text = this._formatInlineMathForCanvas(rawCell);
        ctx.fillStyle = isDark ? '#ECEFF4' : '#1C1E22';
        ctx.font = (headers.length && rIdx === 0)
          ? '600 12px -apple-system, "PingFang SC", sans-serif'
          : '400 12px -apple-system, "PingFang SC", sans-serif';
        ctx.fillText(text.slice(0, 22), cx + colW * 0.5, ry + rowH * 0.5, colW - 8);
      }
    });
    ctx.restore();
  }

  _drawPinnedCardToCanvas(ctx, card, decodedImg) {
    const isDark = this.settings.theme === 'dark';
    const x = Number(card.x) || 0;
    const y = Number(card.y) || 0;
    const domEl = this.els.worldLayer?.querySelector(`[data-pin-id="${card.id}"]`);
    const w = Number(card.width) || domEl?.offsetWidth || 320;
    const h = Number(card.height) || domEl?.offsetHeight || 220;

    // 独立纯净图/表/透明印刷公式/演练题模式
    if (card.displayMode === 'standalone') {
      ctx.save();
      if (card.assetKind === 'formulaBlock' && card.formulaLatex) {
        ctx.fillStyle = isDark ? '#ECEFF4' : '#1C1E22';
        ctx.font = '600 18px -apple-system, "PingFang SC", sans-serif';
        ctx.textAlign = 'center';
        ctx.textBaseline = 'middle';
        ctx.fillText(this._formatLatexForCanvas(card.formulaLatex), x + w * 0.5, y + h * 0.5, w - 16);
        ctx.restore();
        return;
      }

      this._drawRoundedRect(ctx, x, y, w, h, 10);
      ctx.fillStyle = isDark ? 'rgba(37,38,43,0.95)' : 'rgba(255,255,255,0.96)';
      ctx.fill();
      ctx.lineWidth = 1;
      ctx.strokeStyle = isDark ? 'rgba(255,255,255,0.14)' : 'rgba(28,30,34,0.12)';
      ctx.stroke();
      ctx.clip();

      if (card.assetKind === 'practiceCard' && card.practiceItem) {
        ctx.fillStyle = isDark ? '#ECEFF4' : '#1C1E22';
        ctx.font = '500 13px -apple-system, "PingFang SC", sans-serif';
        let cy = this._drawWrappedText(ctx, this._formatInlineMathForCanvas(card.practiceItem.stem || ''), x + 12, y + 24, w - 24, 20, 4);
        if (card.showAnswer && card.practiceItem.answerLatex) {
          ctx.fillStyle = '#1E78FF';
          ctx.font = '600 13px -apple-system, "PingFang SC", sans-serif';
          this._drawWrappedText(ctx, `答：${this._formatLatexForCanvas(card.practiceItem.answerLatex)}`, x + 12, cy + 8, w - 24, 18, 2);
        }
      } else if (card.plotSpec) {
        const plotImg = decodedImg || this.svgPlotCache.get(card.id);
        if (plotImg && plotImg.complete && plotImg.naturalWidth > 0) {
          ctx.drawImage(plotImg, x + 6, y + 6, Math.max(20, w - 12), Math.max(20, h - 12));
        }
      } else if (card.table) {
        this._drawStandaloneTableToCanvas(ctx, card.table, x, y, w, h, isDark);
      }
      ctx.restore();
      return;
    }

    const headH = 28;

    ctx.save();
    this._drawRoundedRect(ctx, x, y, w, h, 10);
    ctx.fillStyle = isDark ? '#25262B' : '#FFFFFF';
    ctx.fill();
    ctx.lineWidth = 1;
    ctx.strokeStyle = isDark ? 'rgba(255,255,255,0.14)' : 'rgba(28,30,34,0.14)';
    ctx.stroke();

    // 顶部标题条
    ctx.save();
    this._drawRoundedRect(ctx, x, y, w, h, 10);
    ctx.clip();
    ctx.fillStyle = isDark ? '#2E3037' : '#F6F7F9';
    ctx.fillRect(x, y, w, headH);
    ctx.strokeStyle = isDark ? 'rgba(255,255,255,0.08)' : 'rgba(28,30,34,0.08)';
    ctx.beginPath();
    ctx.moveTo(x, y + headH);
    ctx.lineTo(x + w, y + headH);
    ctx.stroke();

    ctx.fillStyle = card.kind === 'image'
      ? (isDark ? '#E4E7EC' : '#1C1E22')
      : '#1E78FF';
    ctx.font = '600 12px -apple-system, "PingFang SC", sans-serif';
    ctx.fillText(String(card.title || (card.kind === 'image' ? '插入图片' : 'AI 数学卡片')).slice(0, 40), x + 10, y + 18);

    const bodyX = x + 10;
    const bodyY = y + headH + 8;
    const bodyW = Math.max(20, w - 20);
    const bodyH = Math.max(20, h - headH - 16);

    if (card.kind === 'image' && decodedImg && decodedImg.naturalWidth > 0) {
      const ratio = decodedImg.naturalWidth / Math.max(1, decodedImg.naturalHeight);
      let drawW = bodyW;
      let drawH = drawW / ratio;
      if (drawH > bodyH) {
        drawH = bodyH;
        drawW = drawH * ratio;
      }
      const drawX = bodyX + (bodyW - drawW) * 0.5;
      const drawY = bodyY + (bodyH - drawH) * 0.5;
      ctx.drawImage(decodedImg, drawX, drawY, drawW, drawH);
    } else if (card.result) {
      const res = card.result;
      const answerReserve = res.finalAnswerLatex ? 44 : 8;
      const contentMaxY = bodyY + bodyH - answerReserve;
      let curY = bodyY + 14;

      // 1. 识别式
      if (res.recognizedExpression) {
        ctx.fillStyle = isDark ? '#ECEFF4' : '#1C1E22';
        ctx.font = '600 13px -apple-system, "PingFang SC", sans-serif';
        curY = this._drawWrappedText(ctx, this._formatLatexForCanvas(res.recognizedExpression), bodyX, curY, bodyW, 19, 2);
        curY += 4;
      }

      // 2. 推导/证明步骤（R9：完整绘制每步标题与数学公式）
      if (Array.isArray(res.steps) && res.steps.length > 0 && curY < contentMaxY - 16) {
        for (let idx = 0; idx < res.steps.length && curY < contentMaxY - 12; idx++) {
          const st = res.steps[idx];
          const stepTitle = this._formatInlineMathForCanvas(st.title || '');
          const stepLatex = st.latex ? this._formatLatexForCanvas(st.latex) : '';
          const stepLine = stepLatex ? `${idx + 1}. ${stepTitle}：${stepLatex}` : `${idx + 1}. ${stepTitle}`;
          ctx.fillStyle = isDark ? '#D5DAE2' : '#2C313A';
          ctx.font = '500 12px -apple-system, "PingFang SC", sans-serif';
          curY = this._drawWrappedText(ctx, stepLine, bodyX, curY, bodyW, 17, 2);
          if (st.explanation && curY < contentMaxY - 18) {
            ctx.fillStyle = isDark ? '#9BA3B0' : '#656D78';
            ctx.font = '400 11px -apple-system, "PingFang SC", sans-serif';
            curY = this._drawWrappedText(ctx, this._formatInlineMathForCanvas(st.explanation), bodyX + 12, curY, bodyW - 12, 15, 1);
          }
          curY += 2;
        }
      }

      // 3. 函数图 / 几何图（有可用空间时绘制）
      const plotImg = this.svgPlotCache.get(card.id);
      if (plotImg && plotImg.complete && plotImg.naturalWidth > 0 && contentMaxY - curY >= 56) {
        const plotH = Math.min(130, contentMaxY - curY - 6);
        ctx.drawImage(plotImg, bodyX, curY, bodyW, plotH);
        curY += plotH + 8;
      }

      // 4. 最终答案（完整单次/换行绘制，绝不丢失角度、下标或分式符号）
      if (res.finalAnswerLatex) {
        const ansY = Math.min(Math.max(curY + 8, bodyY + bodyH - 28), bodyY + bodyH - 12);
        ctx.fillStyle = '#1E78FF';
        ctx.font = '600 13px -apple-system, "PingFang SC", sans-serif';
        const formattedAnswer = `答：${this._formatLatexForCanvas(res.finalAnswerLatex)}`;
        this._drawWrappedText(ctx, formattedAnswer, bodyX, ansY, bodyW, 18, 2);
      }
    }
    ctx.restore();
    ctx.restore();
  }

  _finishExportCompositePNG(decodedMap) {
    const isPaper = this.noteData.docType === 'paper';
    const layer = this.getActiveLayer();
    const w = isPaper ? (layer.width || 880) : this.stageWidth;
    const h = isPaper ? (layer.height || 1220) : this.stageHeight;

    const out = document.createElement('canvas');
    const scale = 2;
    out.width = w * scale;
    out.height = h * scale;
    const ctx = out.getContext('2d');
    ctx.scale(scale, scale);

    if (isPaper) {
      drawPaperBackground(ctx, w, h, layer.template || 'lined', layer.paperColor || 'ivory');
    } else {
      ctx.fillStyle = this.settings.theme === 'dark' ? '#1C1D20' : '#FFFFFF';
      ctx.fillRect(0, 0, w, h);
    }

    const tr = this.getWorldTransform();
    ctx.save();
    ctx.translate(-tr.offsetX, -tr.offsetY);
    // 独立纯净图/表先于手写笔迹绘制，与画布层级（z-index: 5 < 6）完全一致，确保笔迹留在图/表上方
    for (const card of layer.pinnedCards || []) {
      if (card.displayMode === 'standalone') {
        drawRegionItem(ctx, card, this.getScrollRegions(), () =>
          this._drawPinnedCardToCanvas(ctx, card, decodedMap.get(card.id) || null));
      }
    }
    const barrelRollEnabled = this.isBarrelRollEnabled();
    const regions = this.getScrollRegions();
    for (const s of layer.strokes || []) drawRegionItem(ctx, s, regions, drawStroke, { barrelRollEnabled });
    for (const t of layer.tapes || []) drawRegionItem(ctx, t, regions, drawTape);
    const drawTextBox = (ctx, tb) => {
      const fontSize = tb.fontSize || 18;
      ctx.fillStyle = tb.color || '#1C1E22';
      ctx.font = `${fontSize}px -apple-system, "PingFang SC", sans-serif`;
      const lines = String(tb.text || '').split('\n');
      lines.forEach((line, idx) => {
        ctx.fillText(line, tb.x + 8, tb.y + fontSize + 6 + idx * Math.round(fontSize * 1.4));
      });
    };
    for (const tb of layer.textBoxes || []) drawRegionItem(ctx, tb, regions, drawTextBox);
    for (const card of layer.pinnedCards || []) {
      if (card.displayMode !== 'standalone') {
        drawRegionItem(ctx, card, this.getScrollRegions(), () =>
          this._drawPinnedCardToCanvas(ctx, card, decodedMap.get(card.id) || null));
      }
    }
    ctx.restore();

    const a = document.createElement('a');
    a.href = out.toDataURL('image/png');
    a.download = `${(this.note.title || '墨页笔记').replace(/[\\/:*?"<>|]/g, '_')}.png`;
    a.click();
    this.cb.showToast(
      isPaper
        ? '已导出 2x 高清合成 PNG（含纸张底纹、笔迹、胶带、文本与插图/卡片）'
        : '已导出 2x 高清批注 PNG（含笔迹、胶带、文本与插图/卡片；不含底层网页内容）',
      'success'
    );
  }

  exportCompositePNG() {
    const layer = this.getActiveLayer();
    const cards = layer.pinnedCards || [];
    const decodedMap = new Map();
    const pendingLoads = [];

    for (const card of cards) {
      if (card.kind === 'image' && card.dataUrl) {
        const readyImg = this._resolveDecodedCardImage(card);
        if (readyImg) {
          decodedMap.set(card.id, readyImg);
        } else {
          pendingLoads.push(new Promise((resolve) => {
            const img = this.preloadImageDataUrl(card.dataUrl) || new Image();
            if (img.complete && img.naturalWidth > 0) {
              decodedMap.set(card.id, img);
              resolve();
              return;
            }
            const done = () => {
              if (img.naturalWidth > 0) decodedMap.set(card.id, img);
              resolve();
            };
            img.addEventListener('load', done, { once: true });
            img.addEventListener('error', done, { once: true });
            if (!img.src) img.src = card.dataUrl;
          }));
        }
      }
    }

    // 所有插图已解码时保持同步导出（兼容同步调用方）；仅有未解码图片时等待解码完成后再导出（P2-12）
    if (pendingLoads.length === 0) {
      this._finishExportCompositePNG(decodedMap);
    } else {
      Promise.all(pendingLoads).then(() => this._finishExportCompositePNG(decodedMap));
    }
  }

  exportNoteJSON() {
    const payload = { note: this.note, data: this.noteData, exportedAt: new Date().toISOString() };
    const blob = new Blob([JSON.stringify(payload, null, 2)], { type: 'application/json' });
    const url = URL.createObjectURL(blob);
    const a = document.createElement('a');
    a.href = url;
    a.download = `${(this.note.title || '墨页笔记').replace(/[\\/:*?"<>|]/g, '_')}.inkbridge.json`;
    a.click();
    setTimeout(() => URL.revokeObjectURL(url), 1000);
    this.cb.showToast('已导出笔记 JSON 备份', 'success');
  }

  // ---------- 键盘快捷键与 Apple Pencil Pro 键位执行 ----------

  executePencilGesture(action, x, y) {
    switch (action) {
      case 'radial':
        this.openRadialPalette(x, y);
        break;
      case 'eraser':
        this.selectTool(this.tool === 'eraser' ? this.lastDrawTool : 'eraser');
        break;
      case 'lastTool':
        this.selectTool(this.tool === this.lastDrawTool ? 'eraser' : this.lastDrawTool);
        break;
      case 'lasso':
        this.selectTool('lasso');
        break;
      case 'laser':
        this.selectTool('laser');
        break;
      case 'ai':
        this.toggleAI();
        break;
      case 'undo':
        this.undo();
        break;
      default:
        this.openRadialPalette(x, y);
    }
  }

  handleKeyDown(e) {
    if (document.getElementById('studio-modal-backdrop')) return;
    const tag = e.target?.tagName?.toLowerCase();
    const k = e.key.toLowerCase();
    if (this.radialControls?.active) {
      if (k === 'escape') this.radialControls.cancel();
      e.preventDefault();
      return;
    }

    // 焦点位于工具弹窗内的 range/color 控件时，按 Escape 同样关闭弹窗；无弹窗且全屏时按 Escape 退出全屏
    if (k === 'escape' && !e.target?.isContentEditable) {
      if (this.shapeEdit || this.shapePress) {
        this.clearShapeEdit();
        return;
      }
      if (tag === 'input' && (e.target.type === 'range' || e.target.type === 'color')) {
        e.target.blur();
      }
      if (this.openPopover || this.radial.visible || this.lasso.selectedIds.size > 0 || this.aiCluster.bounds) {
        this.closePopovers();
        this.clearLassoSelection();
        this.cancelAICapture();
        return;
      }
      if (this.isFullscreen && tag !== 'input' && tag !== 'textarea') {
        e.preventDefault();
        this.toggleFullscreen(false);
        return;
      }
    }

    if (tag === 'input' || tag === 'textarea' || e.target?.isContentEditable) return;

    const meta = e.metaKey || e.ctrlKey;
    if (meta && k === 'z') {
      e.preventDefault();
      if (e.shiftKey) this.redo();
      else this.undo();
      return;
    }

    if (e.code === 'Space' && !this.spacePressed) {
      e.preventDefault();
      this.spacePressed = true;
      this.applyInputModeVisual();
      return;
    }

    if (k === 'q') {
      e.preventDefault();
      if (this.radial.visible) {
        this.radial.visible = false;
        this.renderRadialPalette();
      } else {
        const hx = this.hoverStagePoint?.x ?? this.stageWidth * 0.5;
        const hy = this.hoverStagePoint?.y ?? this.stageHeight * 0.5;
        this.executePencilGesture(this.settings.pencilGestures.squeeze, hx, hy);
      }
      return;
    }

    if (k === 'e') {
      e.preventDefault();
      const hx = this.hoverStagePoint?.x ?? this.stageWidth * 0.5;
      const hy = this.hoverStagePoint?.y ?? this.stageHeight * 0.5;
      this.executePencilGesture(this.settings.pencilGestures.doubleTap, hx, hy);
      return;
    }

    if (k === 'p' && !meta) {
      e.preventDefault();
      this.settings.projection.showFrame = !this.settings.projection.showFrame;
      this.cb.onUpdateSettings(this.settings);
      this.updateProjectionFrame();
      this.updateToolbarActiveStates();
      this.cb.showToast(this.settings.projection.showFrame ? '已显示投屏比例对齐视口框' : '已隐藏投屏比例对齐视口框');
      return;
    }

    if (k === 'a' && !meta) {
      e.preventDefault();
      this.toggleAI();
      return;
    }

    if (k === 'f' && !meta) {
      e.preventDefault();
      this.toggleFullscreen();
      return;
    }

    if (k === 'escape') {
      this.closePopovers();
      this.clearLassoSelection();
      this.cancelAICapture();
      return;
    }

    // 1~9 快捷键切换左侧收藏笔槽
    if (!meta && /^[1-9]$/.test(e.key)) {
      const idx = Number(e.key) - 1;
      if (this.favorites[idx]) {
        this.applyFavoriteSlot(this.favorites[idx]);
      }
    }
  }

  handleKeyUp(e) {
    if (e.code === 'Space' && this.spacePressed) {
      this.spacePressed = false;
      this.applyInputModeVisual();
    }
  }
}
