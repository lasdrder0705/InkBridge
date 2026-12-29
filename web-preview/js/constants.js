// =====================================================================
// 墨页 InkBridge Browser Studio · 设计规范常量（对齐 design-tokens.json）
// =====================================================================

export const PEN_PALETTE = [
  { name: '石墨黑', hex: '#1C1E22' },
  { name: '铁灰', hex: '#5A5E66' },
  { name: '银灰', hex: '#9AA3AE' },
  { name: '象牙白', hex: '#F4F2EC', light: true },
  { name: '钢笔蓝', hex: '#1E4FB8' },
  { name: 'Notability 蓝', hex: '#1E78FF' },
  { name: '青', hex: '#19A9C9' },
  { name: '松绿', hex: '#2E9E62' },
  { name: '草绿', hex: '#7DBB3C' },
  { name: '明黄', hex: '#F2C230' },
  { name: '橙', hex: '#F28C28' },
  { name: '朱红', hex: '#E0453A' },
  { name: '洋红', hex: '#C42F6B' },
  { name: '粉', hex: '#F07FA8' },
  { name: '紫', hex: '#8A4FD8' },
  { name: '棕', hex: '#6D4C3D' },
];

export const HIGHLIGHTER_PALETTE = [
  { name: '荧光黄', hex: '#FFDE46', opacity: 0.45 },
  { name: '荧光青', hex: '#19A9C9', opacity: 0.36 },
  { name: '荧光粉', hex: '#F07FA8', opacity: 0.40 },
  { name: '荧光绿', hex: '#7DBB3C', opacity: 0.40 },
];

export const LASER_COLORS = [
  { name: '激光红', hex: '#FF3B30' },
  { name: '教鞭蓝', hex: '#1E78FF' },
  { name: '荧光绿', hex: '#2EE676' },
  { name: '琥珀金', hex: '#FFB319' },
  { name: '极光紫', hex: '#B46CFF' },
];

export const TAPE_STYLES = [
  { id: 'warm-sand', name: '暖杏', bg: '#F2E5C6', stripe: 'rgba(181, 146, 78, 0.28)', ink: '#6B5224' },
  { id: 'mist-blue', name: '雾蓝', bg: '#D8E7FA', stripe: 'rgba(30, 120, 255, 0.22)', ink: '#1B4B91' },
  { id: 'sage-green', name: '青苔', bg: '#D7EFE0', stripe: 'rgba(46, 158, 98, 0.24)', ink: '#1E6640' },
  { id: 'soft-plum', name: '暮紫', bg: '#E8DCF8', stripe: 'rgba(138, 79, 216, 0.22)', ink: '#532A8A' },
];

export const SUBJECT_COLOR_PRESETS = [
  { name: '数学蓝', hex: '#1E78FF' },
  { name: '物理橙', hex: '#F28C28' },
  { name: '化学绿', hex: '#2E9E62' },
  { name: '生物青', hex: '#19A9C9' },
  { name: '语文红', hex: '#E0453A' },
  { name: '英语紫', hex: '#8A4FD8' },
  { name: '石墨灰', hex: '#5A5E66' },
  { name: '洋红', hex: '#C42F6B' },
];

export const BRUSH_TYPES = [
  { id: 'fountain', label: '钢笔', icon: 'fountain-pen', defaultWidth: 2.6, defaultOpacity: 1.0, pressureDefault: true },
  { id: 'ballpoint', label: '圆珠笔', icon: 'pen', defaultWidth: 2.0, defaultOpacity: 0.96, pressureDefault: true },
  { id: 'monoline', label: '等宽', icon: 'monoline', defaultWidth: 2.4, defaultOpacity: 1.0, pressureDefault: false },
  { id: 'pencil', label: '铅笔', icon: 'pencil', defaultWidth: 3.2, defaultOpacity: 0.82, pressureDefault: true },
  { id: 'highlighter', label: '荧光', icon: 'highlighter', defaultWidth: 18.0, defaultOpacity: 0.42, pressureDefault: false },
  { id: 'watercolor', label: '水彩', icon: 'watercolor', defaultWidth: 14.0, defaultOpacity: 0.50, pressureDefault: true },
  { id: 'crayon', label: '蜡笔', icon: 'crayon', defaultWidth: 7.5, defaultOpacity: 0.88, pressureDefault: true },
  { id: 'reed', label: '芦苇', icon: 'reed', defaultWidth: 5.5, defaultOpacity: 0.98, pressureDefault: true },
];

export const PRESET_WIDTHS = [0.8, 1.8, 3.0, 5.2];
export const PRESET_HIGHLIGHTER_WIDTHS = [10, 16, 22, 30];

export const PAPER_TEMPLATES = [
  { id: 'blank', label: '空白' },
  { id: 'lined', label: '横线' },
  { id: 'grid', label: '方格' },
  { id: 'dot', label: '点阵' },
  { id: 'cornell', label: '康奈尔' },
];

export const PAPER_COLORS = [
  { id: 'ivory', name: '象牙纸', hex: '#FFFDF8', rule: '#E3EAF3', grid: '#ECE9E1', margin: '#F2C9C4', isDark: false },
  { id: 'white', name: '纯白', hex: '#FFFFFF', rule: '#E2E7F0', grid: '#EAECEF', margin: '#F2C9C4', isDark: false },
  { id: 'kraft', name: '护眼暖黄', hex: '#F8F2E2', rule: '#E3D9C1', grid: '#E8DFCA', margin: '#E7B9B1', isDark: false },
  { id: 'slate', name: '浅雾灰', hex: '#F1F2F5', rule: '#DCDFE6', grid: '#E3E6EC', margin: '#E5B9B5', isDark: false },
  { id: 'chalk', name: '深色黑板', hex: '#1C1D20', rule: '#2A2E36', grid: '#26282D', margin: '#4A2B2A', isDark: true },
];

export const PROJECTION_RATIOS = [
  { id: '16:9', label: '16:9 投影仪', w: 16, h: 9, res: '1920 × 1080' },
  { id: '16:10', label: '16:10 教室屏', w: 16, h: 10, res: '1920 × 1200' },
  { id: '4:3', label: '4:3 传统幕布', w: 4, h: 3, res: '1024 × 768' },
  { id: 'custom', label: '自定义比例', w: 16, h: 9, res: '自定义' },
];

export const RADIAL_QUICK_COLORS_LIGHT = ['#1E4FB8', '#1C1E22', '#E0453A', '#2E9E62', '#F28C28', '#8A4FD8'];
export const RADIAL_QUICK_COLORS_DARK = ['#ECEDEF', '#5A9CFF', '#FF6359', '#3FC27E', '#F0B03C', '#B48CFF'];

export const DEFAULT_FAVORITES = [
  { id: 'fav-1', tool: 'pen', brush: 'fountain', color: '#1C1E22', width: 2.0, opacity: 1, dash: 'solid', pressure: true },
  { id: 'fav-2', tool: 'pen', brush: 'fountain', color: '#1E4FB8', width: 2.6, opacity: 1, dash: 'solid', pressure: true },
  { id: 'fav-3', tool: 'pen', brush: 'ballpoint', color: '#E0453A', width: 2.2, opacity: 1, dash: 'solid', pressure: true },
  { id: 'fav-4', tool: 'pen', brush: 'monoline', color: '#2E9E62', width: 2.4, opacity: 1, dash: 'solid', pressure: false },
  { id: 'fav-5', tool: 'pen', brush: 'fountain', color: '#8A4FD8', width: 1.8, opacity: 1, dash: 'solid', pressure: true },
  { id: 'fav-6', tool: 'pen', brush: 'reed', color: '#1C1E22', width: 5.5, opacity: 0.98, dash: 'solid', pressure: true },
  { id: 'fav-7', tool: 'pencil', brush: 'pencil', color: '#5A5E66', width: 3.2, opacity: 0.82, dash: 'solid', pressure: true },
  { id: 'fav-8', tool: 'highlighter', brush: 'highlighter', color: '#FFDE46', width: 18, opacity: 0.45, dash: 'solid', pressure: false },
  { id: 'fav-9', tool: 'highlighter', brush: 'highlighter', color: '#19A9C9', width: 18, opacity: 0.36, dash: 'solid', pressure: false },
  { id: 'fav-10', tool: 'highlighter', brush: 'highlighter', color: '#F07FA8', width: 18, opacity: 0.40, dash: 'solid', pressure: false },
];

export const AI_TASK_MODES = {
  concise: { id: 'concise', label: '极简', fullLabel: '极简直出', temperature: 0.2 },
  plotOnly: { id: 'plotOnly', label: '画图', fullLabel: '仅画图', temperature: 0.15 },
  detailed: { id: 'detailed', label: '详解', fullLabel: '分步详解', temperature: 0.2 },
  grade: { id: 'grade', label: '批改', fullLabel: '错步批改', temperature: 0.1 },
  practice: { id: 'practice', label: '变式', fullLabel: '同型变式', temperature: 0.4 },
  typeset: { id: 'typeset', label: '公式', fullLabel: '转印刷公式', temperature: 0.05 },
};

export const AI_CAPSULE_MODES = ['concise', 'plotOnly', 'detailed', 'grade', 'practice'];

export const DEFAULT_AI_SYSTEM_PROMPT = `你是墨页（InkBridge）数学与理工课堂视觉助手。识别图像中的手写笔迹或圈选题干，严格仅输出一个合法 JSON 对象，严禁寒暄、客套或解释性废话。

默认输出原则（极简直出优先）：
1. 若输入仅为函数式或几何对象（如 y=x^2、f(x)=sin 2x、y=ax^2+c、三角形条件）：intent 设为 "plot"，steps 必须为空数组 []，finalAnswerLatex 置空 ""，仅返回完整 plotSpec 与 1 句不超过 24 字的核心特征 summary。
2. 若输入仅为计算、化简、解方程、求导/积分或选填题且未要求写过程：intent 设为 "solve"，steps 必须为空数组 []，仅返回规范 recognizedExpression 与 finalAnswerLatex（必要时加 ≤18 字 summary）。
3. 仅当用户指令要求「详解」，或图中明确写了「过程/证明/求证/详解」时，才输出紧凑 2~5 步 steps（每步 explanation 不超过 24 字）。
4. 若函数含待定参数（如 a、b、k、ω、φ），在 plotSpec.curves[].fn 保留纯 ASCII 参数变量名（如 a, b, k, omega, phi）并在 plotSpec.parameters 提供滑块区间（最多 3 个参数）；几何 SVG 可通过 svgParamBindings 声明式绑定图元属性。
5. 多曲线对照图（如同时画 y = ln x、e^x、x²、1/x）必须使用均衡可读视域（如 xDomain: [-6, 6], yDomain: [-6, 6]，绝不因指数函数把 y 轴拉爆压扁其他曲线），且每条 curves[].label 填写标准 LaTeX（如 "y = \\ln x"、"y = \\frac{1}{x}"）。
6. 所有公式字段使用标准 LaTeX；中文文本（summary/explanation/tables/diagnosis/stem/hint）中所有数学量、幂次、下标、分数与不等号必须用 $...$ 包裹，严禁裸露原始 ASCII 数学写法（如 x^2、1/2、<=、>=、!=）。

JSON Schema（按当前任务模式仅填写必要字段，空数组可省略或为 []）：
{
  "intent": "solve" | "plot" | "both" | "typeset" | "grade" | "practice",
  "recognizedExpression": "标准 LaTeX 原式或精炼题干",
  "summary": "可选，≤24 字单行核心特征/结论摘要",
  "steps": [{ "title": "简短标题", "latex": "标准 LaTeX", "explanation": "≤24 字说明" }],
  "finalAnswerLatex": "最终结果标准 LaTeX",
  "tables": [{ "title": "表名", "headers": ["列1"], "rows": [["值1"]] }],
  "plotSpec": {
    "title": "图像标题",
    "curves": [{ "fn": "显式表达式如 a*x^2 - 2*x + c", "label": "曲线标签", "color": "#1E78FF", "dashed": false }],
    "parameters": [{ "name": "a", "label": "a", "min": -4, "max": 4, "step": 0.5, "value": 1 }],
    "xDomain": [-6, 6], "yDomain": [-6, 6],
    "keyPoints": [{ "x": 0, "y": 0, "label": "顶点 $(0,0)$", "kind": "extremum" }],
    "asymptotes": [{ "axis": "x", "value": 0, "label": "x = 0" }],
    "svgMarkup": null,
    "svgParamBindings": []
  },
  "grading": {
    "verdict": "correct" | "partial" | "incorrect",
    "summary": "≤24 字批改总评",
    "firstErrorStepIndex": 2,
    "lineChecks": [{ "stepIndex": 1, "status": "correct" | "error" | "warning", "originalLatex": "学生原式", "diagnosis": "≤22 字错因（正确可留空）", "correctionLatex": "订正后 LaTeX（正确可留空）" }]
  },
  "practiceItems": [{
    "id": "p1", "difficulty": "basic" | "intermediate" | "challenge",
    "stem": "题干（公式用 $...$）", "hint": "1 句解题切入提示",
    "answerLatex": "最终答案 LaTeX", "briefSolution": "2~3 行精简解析"
  }]
}`;

export function isLegacyDefaultAIPrompt(prompt) {
  const s = String(prompt || '').trim();
  if (!s) return true;
  if (s.includes('"grading"') && s.includes('"practiceItems"') && s.includes('多曲线对照图') && !s.includes('"$x = 0$"')) return false;
  return (
    s.startsWith('你是面向数学与理工课堂的专业视觉解题与函数绘图助手') ||
    s.startsWith('你是墨页（InkBridge）数学与理工课堂视觉助手')
  );
}

export function migrateLegacyAISettings(aiSettings) {
  if (!aiSettings || typeof aiSettings !== 'object') return false;
  let changed = false;
  if (!aiSettings.taskMode || !AI_TASK_MODES[aiSettings.taskMode]) {
    aiSettings.taskMode = 'concise';
    changed = true;
  }
  if (isLegacyDefaultAIPrompt(aiSettings.systemPrompt) && aiSettings.systemPrompt !== DEFAULT_AI_SYSTEM_PROMPT) {
    aiSettings.systemPrompt = DEFAULT_AI_SYSTEM_PROMPT;
    changed = true;
  }
  return changed;
}

export const AI_PROTOCOL_DEFAULTS = {
  openAICompatible: {
    label: 'OpenAI 兼容',
    baseURL: 'https://api.openai.com/v1',
    model: 'gpt-4o',
  },
  anthropicCompatible: {
    label: 'Anthropic',
    baseURL: 'https://api.anthropic.com/v1',
    model: 'claude-sonnet-4-20250514',
  },
  geminiNative: {
    label: 'Gemini',
    baseURL: 'https://generativelanguage.googleapis.com/v1beta',
    model: 'gemini-2.5-flash',
  },
  ollamaLocal: {
    label: 'Ollama 本地',
    baseURL: 'http://127.0.0.1:11434/v1',
    model: 'qwen2.5vl:7b',
  },
};

export const DEFAULT_SETTINGS = {
  theme: 'light',
  inputMode: 'pen', // 'pen' | 'web' (Mac 鼠标模拟 Apple Pencil vs 手指操控网页)
  holdToSnap: true,
  snapHoldMs: 450,
  showHoverPreview: true,
  defaultPaperTemplate: 'lined',
  defaultPaperColor: 'ivory',
  favBarYRatio: 0.5,
  favBarCollapsed: false,
  floatingToolbox: {
    xRatio: 0.5,
    yRatio: 0.94,
    orientation: 'horizontal', // 'horizontal' | 'vertical'
    dockEdge: 'bottom',        // 'top' | 'bottom' | 'left' | 'right' | 'float'
    collapsed: false,
  },
  ai: {
    protocol: 'openAICompatible',
    baseURL: 'https://api.openai.com/v1',
    apiKey: '',
    model: 'gpt-4o',
    triggerMode: 'auto', // 'auto' | 'manual'
    taskMode: 'concise', // 'concise' | 'plotOnly' | 'detailed'
    pauseSeconds: 1.6,
    offlineFirst: true,
    systemPrompt: DEFAULT_AI_SYSTEM_PROMPT,
  },
  pencilGestures: {
    squeeze: 'radial',       // 'radial' | 'eraser' | 'laser' | 'ai' | 'undo'
    doubleTap: 'eraser',     // 'eraser' | 'lastTool' | 'lasso' | 'radial' | 'undo'
    barrelRoll: 'nibAngle',  // 'nibAngle' | 'width' | 'off'
    hover: 'preview',        // 'preview' | 'off'
  },
  projection: {
    ratioId: '16:9',
    customW: 16,
    customH: 9,
    alignMode: 'fitToProjectorAspect', // 'fitToProjectorAspect' | 'fullPage'
    showFrame: false,
    dimOutside: true,
  },
  lan: {
    ipadTarget: 'http://192.168.1.24:8421',
    lastPushSubject: '数学',
  },
};

export const DEFAULT_LIBRARY_DATA = {
  dividers: [
    { id: 'div-math-science', name: '理科学科 · 教学备课', collapsed: false },
    { id: 'div-humanities', name: '综合与错题整理', collapsed: false },
  ],
  subjects: [
    { id: 'sub-math', dividerId: 'div-math-science', name: '数学', color: '#1E78FF' },
    { id: 'sub-physics', dividerId: 'div-math-science', name: '物理', color: '#F28C28' },
    { id: 'sub-chem', dividerId: 'div-math-science', name: '化学', color: '#2E9E62' },
    { id: 'sub-course', dividerId: 'div-humanities', name: '互动课件', color: '#19A9C9' },
    { id: 'sub-draft', dividerId: 'div-humanities', name: '课堂板书', color: '#8A4FD8' },
  ],
  notes: [
    {
      id: 'demo-paper-quadratic',
      title: '二次函数的图像与零点 · 板书草稿',
      type: 'paper',
      subjectId: 'sub-math',
      starred: true,
      trashed: false,
      paperTemplate: 'lined',
      paperColor: 'ivory',
      pageCount: 2,
      thumbPreset: 'th-1',
      createdAt: Date.now() - 86400 * 1000 * 2,
      updatedAt: Date.now() - 3600 * 1000 * 2,
      sizeLabel: '186 KB',
    },
    {
      id: 'demo-paper-geometry',
      title: '相交线与平行线 · 几何证明草稿',
      type: 'paper',
      subjectId: 'sub-draft',
      starred: false,
      trashed: false,
      paperTemplate: 'grid',
      paperColor: 'ivory',
      pageCount: 1,
      thumbPreset: 'th-5',
      createdAt: Date.now() - 86400 * 1000 * 4,
      updatedAt: Date.now() - 3600 * 1000 * 18,
      sizeLabel: '124 KB',
    },
  ],
  deletedNoteIds: [],
  purgedCourseIds: [],
  purgedCourseUrls: [],
  tombstoneMeta: {},
};

export function uid(prefix = 'id') {
  return `${prefix}_${Date.now().toString(36)}_${Math.random().toString(36).slice(2, 8)}`;
}

export function deepClone(obj) {
  return JSON.parse(JSON.stringify(obj));
}

export function formatRelativeTime(ts) {
  if (!ts) return '刚刚';
  const d = new Date(ts);
  const now = new Date();
  const diffMs = now - d;
  const hh = String(d.getHours()).padStart(2, '0');
  const mm = String(d.getMinutes()).padStart(2, '0');
  if (diffMs < 60 * 1000) return '刚刚';
  if (d.toDateString() === now.toDateString()) return `今天 ${hh}:${mm}`;
  const yesterday = new Date(now);
  yesterday.setDate(now.getDate() - 1);
  if (d.toDateString() === yesterday.toDateString()) return `昨天 ${hh}:${mm}`;
  if (diffMs < 7 * 86400 * 1000) {
    const days = ['周日', '周一', '周二', '周三', '周四', '周五', '周六'];
    return `${days[d.getDay()]} ${hh}:${mm}`;
  }
  return `${d.getMonth() + 1}月${d.getDate()}日`;
}

export function formatBytes(bytes) {
  if (!bytes || Number.isNaN(bytes)) return '—';
  const units = ['B', 'KB', 'MB', 'GB'];
  let v = Number(bytes);
  let i = 0;
  while (v >= 1024 && i < units.length - 1) {
    v /= 1024;
    i++;
  }
  return i === 0 ? `${Math.round(v)} B` : `${v.toFixed(1)} ${units[i]}`;
}
