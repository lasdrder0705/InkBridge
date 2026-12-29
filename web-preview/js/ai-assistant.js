// =====================================================================
// 墨页 InkBridge · AI 视觉解题与函数绘图引擎（多协议 + /api/ai-proxy + 离线本地演示）
// =====================================================================

import { AI_TASK_MODES, DEFAULT_AI_SYSTEM_PROMPT } from './constants.js';
import { fetchLocalAIModels, proxyAIRequest } from './storage.js';
import { autoParameterizePlotSpec } from './plot-engine.js';

export const MOCK_AI_DEMOS = [
  {
    id: 'quadratic',
    label: '含参二次函数 · 极简画图',
    taskMode: 'concise',
    result: {
      intent: 'plot',
      recognizedExpression: 'f(x) = a(x - h)^2 + k',
      summary: '抛物线顶点 $(h, k)$，对称轴 $x = h$，拖动滑块实时演练平移与开口变化。',
      steps: [],
      finalAnswerLatex: '',
      tables: [],
      plotSpec: {
        title: '含参二次函数动态图像',
        family: 'quadratic-vertex',
        curves: [
          {
            fn: 'a * (x - h)^2 + k',
            parametricFn: 'a * (x - h)^2 + k',
            label: 'y = a(x - h)^2 + k',
            color: '#1E78FF',
            dashed: false,
          },
        ],
        parameters: [
          { id: 'a', name: 'a', label: 'a', value: 1, defaultValue: 1, min: -3, max: 3, step: 0.25, description: '开口' },
          { id: 'h', name: 'h', label: 'h', value: 2, defaultValue: 2, min: -4, max: 4, step: 0.5, description: '平移' },
          { id: 'k', name: 'k', label: 'k', value: -1, defaultValue: -1, min: -4, max: 4, step: 0.5, description: '上下' },
        ],
        xDomain: [-2, 6],
        yDomain: [-3.5, 5.5],
        keyPoints: [
          { x: 2, y: -1, xExpr: 'h', yExpr: 'k', labelPrefix: '顶点', label: '顶点 (2, −1)', kind: 'extremum' },
        ],
        asymptotes: [
          { axis: 'x', value: 2, valueExpr: 'h', labelPrefix: '对称轴', label: '对称轴 x = 2' },
        ],
        svgMarkup: null,
      },
    },
  },
  {
    id: 'elementary-compare',
    label: '四大初等函数对照（对数 · 指数 · 抛物线 · 反比例）',
    taskMode: 'plotOnly',
    result: {
      intent: 'plot',
      recognizedExpression: 'y = \\ln x,\\; y = e^x,\\; y = x^2,\\; y = \\frac{1}{x}',
      summary: '同图对比对数、指数、二次与反比例曲线，点击彩色图例切换每条曲线独立调参。',
      steps: [],
      finalAnswerLatex: '',
      tables: [],
      plotSpec: {
        title: '四大初等函数同框对照图',
        curves: [
          { fn: 'ln(x)', label: 'y = \\ln x', color: '#1E78FF', dashed: false },
          { fn: 'e^x', label: 'y = e^x', color: '#2E9E62', dashed: false },
          { fn: 'x^2', label: 'y = x^2', color: '#8A4FD8', dashed: false },
          { fn: '1/x', label: 'y = \\frac{1}{x}', color: '#E0453A', dashed: false },
        ],
        xDomain: [-6, 6],
        yDomain: [-6, 6],
        keyPoints: [],
        asymptotes: [],
        svgMarkup: null,
      },
    },
  },
  {
    id: 'concise-solve',
    label: '定积分计算 · 极简直出答案',
    taskMode: 'concise',
    result: {
      intent: 'solve',
      recognizedExpression: '\\int_0^1 (3x^2 - 2x + 1)\\,dx',
      summary: '原函数为 $x^3 - x^2 + x$，代入上下限直出结果。',
      steps: [],
      finalAnswerLatex: '1',
      tables: [],
      plotSpec: null,
    },
  },
  {
    id: 'grade',
    label: '一元二次方程 · 红绿错步批改',
    taskMode: 'grade',
    result: {
      intent: 'grade',
      recognizedExpression: 'x^2 - 4x - 5 = 0',
      summary: '第 2 步配方移项符号出错，其余变形思路正确。',
      steps: [],
      finalAnswerLatex: 'x_1 = 5,\\; x_2 = -1',
      tables: [],
      plotSpec: null,
      grading: {
        verdict: 'partial',
        summary: '第 2 步常数项移项未变号，导致后续开方根偏差',
        firstErrorStepIndex: 2,
        lineChecks: [
          {
            stepIndex: 1,
            status: 'correct',
            originalLatex: 'x^2 - 4x = 5',
            diagnosis: '',
            correctionLatex: '',
          },
          {
            stepIndex: 2,
            status: 'error',
            originalLatex: '(x - 2)^2 = 5 - 4 = 1',
            diagnosis: '左边配方加了 $4$，右边应同加 $4$ 而非减 $4$',
            correctionLatex: '(x - 2)^2 = 5 + 4 = 9',
          },
          {
            stepIndex: 3,
            status: 'warning',
            originalLatex: 'x - 2 = \\pm 1 \\Rightarrow x = 3 \\text{ 或 } 1',
            diagnosis: '由上一步连带错误引起，修正后开方得 $\\pm 3$',
            correctionLatex: 'x - 2 = \\pm 3 \\Rightarrow x_1 = 5,\\; x_2 = -1',
          },
        ],
      },
    },
  },
  {
    id: 'practice',
    label: '二次函数最值 · 同型变式题',
    taskMode: 'practice',
    result: {
      intent: 'practice',
      recognizedExpression: 'f(x) = x^2 - 4x + 3,\\; x \\in [0, 3]',
      summary: '围绕区间二次函数最值与含参对称轴设计 2 道同型变式。',
      steps: [],
      finalAnswerLatex: '',
      tables: [],
      plotSpec: null,
      practiceItems: [
        {
          id: 'p1',
          difficulty: 'basic',
          stem: '求函数 $g(x) = x^2 - 6x + 5$ 在区间 $[1, 4]$ 上的最小值与最大值。',
          hint: '先确定对称轴 $x = 3$ 位于区间 $[1, 4]$ 内，再比较顶点与区间端点的函数值。',
          answerLatex: 'g_{\\min} = -4,\\quad g_{\\max} = 0',
          briefSolution: '对称轴 $x = 3 \\in [1, 4]$，故 $g_{\\min} = g(3) = -4$；端点 $g(1) = 0$，$g(4) = -3$，故 $g_{\\max} = 0$。',
        },
        {
          id: 'p2',
          difficulty: 'intermediate',
          stem: '若函数 $h(x) = -x^2 + 2ax + 1$ 在区间 $[0, 2]$ 上的最大值为 $5$，求实数 $a$ 的值。',
          hint: '按对称轴 $x = a$ 落在区间左、中、右三段分类讨论最大值。',
          answerLatex: 'a = 2',
          briefSolution: '当 $a \\in [0, 2]$ 时 $h_{\\max} = a^2 + 1 = 5 \\Rightarrow a = 2$；当 $a > 2$ 时 $h(2) = 4a - 3 = 5 \\Rightarrow a = 2$（端点重合）。',
        },
      ],
    },
  },
  {
    id: 'typeset',
    label: '手写方程组 · 转印刷体公式',
    taskMode: 'typeset',
    result: {
      intent: 'typeset',
      recognizedExpression: '\\begin{cases} 2x + y = 5 \\\\ x - 3y = -1 \\end{cases}',
      summary: '已转换为教材级标准 LaTeX，可直接透明贴入页面或替换原笔迹。',
      steps: [],
      finalAnswerLatex: '',
      tables: [],
      plotSpec: null,
    },
  },
  {
    id: 'derivative',
    label: '导数极值详解 · 对照表与作图',
    taskMode: 'detailed',
    result: {
      intent: 'both',
      recognizedExpression: 'f(x) = \\frac{1}{3}x^3 - x',
      summary: '奇函数，极大值 $\\frac{2}{3}$，极小值 $-\\frac{2}{3}$。',
      steps: [
        {
          title: '求导函数',
          latex: "f'(x) = x^2 - 1 = (x - 1)(x + 1)",
          explanation: '对三次多项式逐项求导并因式分解。',
        },
        {
          title: '单调区间与极值点',
          latex: "f'(x) = 0 \\Rightarrow x_1 = -1,\\; x_2 = 1",
          explanation: '在 $(-\\infty, -1)$ 与 $(1, +\\infty)$ 单调递增，在 $(-1, 1)$ 单调递减。',
        },
        {
          title: '计算极大值与极小值',
          latex: 'f(-1) = \\frac{2}{3}, \\quad f(1) = -\\frac{2}{3}',
          explanation: '在 $x = -1$ 处取得极大值 $\\frac{2}{3}$，在 $x = 1$ 处取得极小值 $-\\frac{2}{3}$。',
        },
      ],
      finalAnswerLatex: 'f_{\\max} = \\frac{2}{3}, \\quad f_{\\min} = -\\frac{2}{3}',
      tables: [
        {
          id: 'tbl-deriv-sign',
          title: '导数符号与函数单调性对照表',
          headers: ['区间 / 极值点', "$f'(x)$ 符号", '$f(x)$ 单调性与极值'],
          rows: [
            ['$(-\\infty, -1)$', '$+$', '单调递增'],
            ['$x = -1$', '$0$', '极大值 $f(-1) = \\frac{2}{3}$'],
            ['$(-1, 1)$', '$-$', '单调递减'],
            ['$x = 1$', '$0$', '极小值 $f(1) = -\\frac{2}{3}$'],
            ['$(1, +\\infty)$', '$+$', '单调递增'],
          ],
        },
      ],
      plotSpec: {
        title: '三次函数与导函数对照图',
        curves: [
          { fn: '(1/3)*x^3 - x', label: 'f(x)', color: '#1E78FF', dashed: false },
          { fn: 'x^2 - 1', label: "f'(x)", color: '#12B8D6', dashed: true },
        ],
        xDomain: [-3, 3],
        yDomain: [-3, 3],
        keyPoints: [
          { x: -1, y: 0.667, label: '极大值 $(-1, \\frac{2}{3})$', kind: 'extremum' },
          { x: 1, y: -0.667, label: '极小值 $(1, -\\frac{2}{3})$', kind: 'extremum' },
        ],
        asymptotes: [],
        svgMarkup: null,
      },
    },
  },
  {
    id: 'geometry',
    label: '平行线截角 · 动态旋转 θ 示意图',
    taskMode: 'detailed',
    result: {
      intent: 'both',
      recognizedExpression: 'AB \\parallel CD,\\; \\angle 1 = 58^{\\circ},\\; \\text{求 } \\angle 2 \\text{ 与 } \\angle 3',
      summary: '两直线平行时内错角始终相等、同旁内角始终互补，拖动 $\\theta$ 实时演示。',
      steps: [
        {
          title: '由两直线平行得内错角相等',
          latex: 'AB \\parallel CD \\Rightarrow \\angle 2 = \\angle 1 = 58^{\\circ}',
          explanation: '截线 $EF$ 与平行线 $AB$、$CD$ 相交，内错角相等。',
        },
        {
          title: '由同旁内角互补求角',
          latex: '\\angle 3 = 180^{\\circ} - \\angle 1 = 180^{\\circ} - 58^{\\circ} = 122^{\\circ}',
          explanation: '两直线平行，同旁内角之和为 $180^{\\circ}$。',
        },
      ],
      finalAnswerLatex: '\\angle 2 = 58^{\\circ}, \\quad \\angle 3 = 122^{\\circ}',
      tables: [],
      plotSpec: {
        title: '平行线截角动态几何图',
        curves: [],
        parameters: [
          { id: 'theta', name: 'theta', label: '\\theta', value: 58, defaultValue: 58, min: 25, max: 155, step: 1, unit: '°', description: '截角' },
        ],
        xDomain: [-5, 5],
        yDomain: [-5, 5],
        keyPoints: [],
        asymptotes: [],
        svgMarkup: `<svg viewBox="0 0 320 176" xmlns="http://www.w3.org/2000/svg">
          <line x1="24" y1="52" x2="296" y2="52" stroke="#1E78FF" stroke-width="2.2" stroke-linecap="round"/>
          <line x1="24" y1="128" x2="296" y2="128" stroke="#1E78FF" stroke-width="2.2" stroke-linecap="round"/>
          <line id="geo-transversal" x1="160" y1="12" x2="160" y2="168" stroke="#E0453A" stroke-width="2.1" stroke-linecap="round" transform="rotate(-32 160 90)"/>
          <circle cx="160" cy="90" r="2.6" fill="#E0453A"/>
          <text x="26" y="42" font-size="12" fill="currentColor">A</text>
          <text x="284" y="42" font-size="12" fill="currentColor">B</text>
          <text x="26" y="146" font-size="12" fill="currentColor">C</text>
          <text x="284" y="146" font-size="12" fill="currentColor">D</text>
          <text id="geo-lbl-1" x="176" y="72" font-size="11.5" font-weight="600" fill="#12B8D6">∠1 = 58°</text>
          <text id="geo-lbl-2" x="88" y="118" font-size="11.5" font-weight="600" fill="#12B8D6">∠2 = 58°</text>
          <text id="geo-lbl-3" x="200" y="118" font-size="11.5" font-weight="600" fill="#E0453A">∠3 = 122°</text>
        </svg>`,
        svgParamBindings: [
          { targetId: 'geo-transversal', attribute: 'transform', expr: 'rotate({{theta - 90}} 160 90)', precision: 1 },
          { targetId: 'geo-lbl-1', attribute: 'textContent', expr: '∠1 = {{theta}}°', precision: 0 },
          { targetId: 'geo-lbl-2', attribute: 'textContent', expr: '∠2 = {{theta}}°', precision: 0 },
          { targetId: 'geo-lbl-3', attribute: 'textContent', expr: '∠3 = {{180 - theta}}°', precision: 0 },
        ],
      },
    },
  },
];

// ---------- 按任务意图动态指令与温度 ----------

export function buildTaskModeInstruction(taskMode = 'concise', captureMode = 'handwriting') {
  const prefix = captureMode === 'encircle'
    ? '用户用闭合圈选中了画面中的一道题目或公式区域。'
    : '请识别图中用户的手写数学笔迹或公式草稿。';
  switch (taskMode) {
    case 'plotOnly':
      return `${prefix}当前为「画图」模式：仅输出 plotSpec（含 curves / parameters / keyPoints / asymptotes / svgMarkup）与 1 句 ≤24 字特征 summary，强制 steps 为 []、finalAnswerLatex 为 ""。`;
    case 'detailed':
      return `${prefix}当前为「详解」模式：给出紧凑 2~5 步关键推导 steps（每步 explanation ≤24 字）、最终答案 finalAnswerLatex 及必要的 plotSpec 或对照表 tables。`;
    case 'grade':
      return `${prefix}当前为「批改」模式：逐行核查手写解题步骤，仅输出 grading（verdict、≤24字 summary、firstErrorStepIndex、lineChecks 逐行正误与首个错步订正），禁止复述正确步骤废话，steps 必须为 []。`;
    case 'practice':
      return `${prefix}当前为「变式」模式：基于图中题目核心知识点生成 1~2 道同型变式题 practiceItems（含 difficulty、stem、1 句 hint、answerLatex、2~3 行 briefSolution），steps 必须为 []。`;
    case 'typeset':
      return `${prefix}当前为「转印刷公式」模式：仅将手写数学式准确排版为标准 LaTeX 填入 recognizedExpression（支持 aligned / cases / 矩阵），强制 intent 为 "typeset"、steps 为 []、finalAnswerLatex 为 ""、plotSpec 为 null。`;
    case 'concise':
    default:
      return `${prefix}按默认极简直出原则处理：纯函数仅画图+1行核心特征 summary（steps=[]、finalAnswerLatex=""）；纯计算/求值仅给 recognizedExpression 与 finalAnswerLatex（steps=[]）；除非图中明确写了「过程/证明/求证/详解」，否则不要输出冗长步骤。`;
  }
}

export function getTemperatureForTaskMode(taskMode = 'concise') {
  return AI_TASK_MODES[taskMode]?.temperature ?? 0.2;
}

// ---------- 协议端点与载荷组装（对齐 AIVisionClient.swift） ----------

function normalizeBaseURL(raw) {
  let s = String(raw || '').trim();
  while (s.endsWith('/')) s = s.slice(0, -1);
  if (!/^https?:\/\/.+/.test(s)) {
    throw new Error(`无效的接口地址（Base URL）：${raw || '空'}`);
  }
  return s;
}

function buildProviderRequest({ aiConfig, promptText, imageDataUrl = null, isPing = false, temperature = 0.2 }) {
  const protocol = aiConfig.protocol || 'openAICompatible';
  const base = normalizeBaseURL(aiConfig.baseURL);
  const model = String(aiConfig.model || '').trim();
  if (!model) throw new Error('请填写模型名称（Model）。');

  const apiKey = String(aiConfig.apiKey || '').trim();
  if (protocol !== 'ollamaLocal' && !apiKey) {
    throw new Error('尚未填写 API Key。可在「设置 → AI 助手」填写，或点击「离线演示测试」先行体验。');
  }

  const base64Png = imageDataUrl ? imageDataUrl.replace(/^data:image\/[a-zA-Z0-9+.-]+;base64,/, '') : null;
  const sysPrompt = aiConfig.systemPrompt || DEFAULT_AI_SYSTEM_PROMPT;

  if (protocol === 'geminiNative') {
    const cleanModel = model.startsWith('models/') ? model.slice(7) : model;
    const targetUrl = base.includes(':generateContent')
      ? base
      : `${base}/models/${encodeURIComponent(cleanModel)}:generateContent`;
    const headers = {
      'Content-Type': 'application/json',
      'x-goog-api-key': apiKey,
    };
    if (isPing) {
      return {
        targetUrl,
        headers,
        body: {
          contents: [{ role: 'user', parts: [{ text: 'ping' }] }],
          generationConfig: { maxOutputTokens: 8 },
        },
      };
    }
    const parts = [{ text: promptText }];
    if (base64Png) {
      parts.push({ inlineData: { mimeType: 'image/png', data: base64Png } });
    }
    return {
      targetUrl,
      headers,
      body: {
        systemInstruction: { parts: [{ text: sysPrompt }] },
        contents: [{ role: 'user', parts }],
        generationConfig: { temperature, responseMimeType: 'application/json' },
      },
    };
  }

  if (protocol === 'anthropicCompatible') {
    const targetUrl = base.endsWith('/messages') ? base : `${base}/messages`;
    const headers = {
      'Content-Type': 'application/json',
      'x-api-key': apiKey,
      'anthropic-version': '2023-06-01',
    };
    if (isPing) {
      return {
        targetUrl,
        headers,
        body: {
          model,
          max_tokens: 8,
          messages: [{ role: 'user', content: 'ping' }],
        },
      };
    }
    const content = [];
    if (base64Png) {
      content.push({
        type: 'image',
        source: { type: 'base64', media_type: 'image/png', data: base64Png },
      });
    }
    content.push({ type: 'text', text: promptText });
    return {
      targetUrl,
      headers,
      body: {
        model,
        max_tokens: 4096,
        temperature,
        system: sysPrompt,
        messages: [{ role: 'user', content }],
      },
    };
  }

  // openAICompatible & ollamaLocal
  const targetUrl = base.endsWith('/chat/completions') ? base : `${base}/chat/completions`;
  const headers = { 'Content-Type': 'application/json' };
  if (apiKey) headers.Authorization = `Bearer ${apiKey}`;

  if (isPing) {
    return {
      targetUrl,
      headers,
      body: {
        model,
        max_tokens: 8,
        messages: [{ role: 'user', content: 'ping' }],
      },
    };
  }

  const userContent = [{ type: 'text', text: promptText }];
  if (base64Png) {
    userContent.push({
      type: 'image_url',
      image_url: { url: `data:image/png;base64,${base64Png}` },
    });
  }

  return {
    targetUrl,
    headers,
    body: {
      model,
      temperature,
      response_format: { type: 'json_object' },
      messages: [
        { role: 'system', content: sysPrompt },
        { role: 'user', content: userContent },
      ],
    },
  };
}

// ---------- 响应容错解析（对齐 AIResponseParser.swift） ----------

function extractTextFromEnvelope(json, protocol) {
  if (!json || typeof json !== 'object') {
    throw new Error('上游返回体不是合法 JSON 对象。');
  }
  if (protocol === 'geminiNative') {
    const parts = json.candidates?.[0]?.content?.parts;
    if (Array.isArray(parts)) {
      const joined = parts.map((p) => p?.text || '').filter(Boolean).join('\n');
      if (joined.trim()) return joined;
    }
    throw new Error('未能从 Gemini 返回体中提取文本内容。');
  }
  if (protocol === 'anthropicCompatible') {
    const blocks = json.content;
    if (Array.isArray(blocks)) {
      const joined = blocks.filter((b) => !b.type || b.type === 'text').map((b) => b.text || '').join('\n');
      if (joined.trim()) return joined;
    }
    throw new Error('未能从 Anthropic 返回体中提取文本内容。');
  }
  const msgContent = json.choices?.[0]?.message?.content;
  if (typeof msgContent === 'string' && msgContent.trim()) return msgContent;
  if (Array.isArray(msgContent)) {
    const joined = msgContent.map((p) => p?.text || '').filter(Boolean).join('\n');
    if (joined.trim()) return joined;
  }
  throw new Error('未能从 OpenAI 兼容返回体中提取文本内容。');
}

function findBalancedJSONObject(text) {
  let depth = 0;
  let inStr = false;
  let escaped = false;
  let start = -1;
  for (let i = 0; i < text.length; i++) {
    const ch = text[i];
    if (inStr) {
      if (escaped) escaped = false;
      else if (ch === '\\') escaped = true;
      else if (ch === '"') inStr = false;
      continue;
    }
    if (ch === '"') inStr = true;
    else if (ch === '{') {
      if (depth === 0) start = i;
      depth++;
    } else if (ch === '}') {
      if (depth > 0) {
        depth--;
        if (depth === 0 && start !== -1) return text.slice(start, i + 1);
      }
    }
  }
  return null;
}

function repairUnescapedBackslashes(jsonStr) {
  let out = '';
  let inStr = false;
  for (let i = 0; i < jsonStr.length; i++) {
    const ch = jsonStr[i];
    if (!inStr) {
      out += ch;
      if (ch === '"') inStr = true;
      continue;
    }
    if (ch === '"') {
      inStr = false;
      out += ch;
    } else if (ch === '\\') {
      const next = jsonStr[i + 1];
      if (!next) {
        out += '\\\\';
      } else if ('"\\/bfnrt'.includes(next)) {
        out += ch + next;
        i++;
      } else if (next === 'u' && /^[0-9a-fA-F]{4}$/.test(jsonStr.slice(i + 2, i + 6))) {
        out += jsonStr.slice(i, i + 6);
        i += 5;
      } else {
        out += '\\\\' + next;
        i++;
      }
    } else {
      out += ch;
    }
  }
  return out;
}

/**
 * 从 Markdown 文本中提取标准管道表格（| h1 | h2 | \n | --- | --- | \n | c1 | c2 |）。
 */
export function extractMarkdownTables(text, prefix = 'tbl') {
  if (!text || typeof text !== 'string' || !text.includes('|')) return [];
  const lines = text.split(/\r?\n/);
  const tables = [];
  let i = 0;
  const parseCells = (ln) => {
    let s = ln.trim();
    if (s.startsWith('|')) s = s.slice(1);
    if (s.endsWith('|')) s = s.slice(0, -1);
    return s.split('|').map((c) => c.trim());
  };
  const isDividerLine = (ln) => {
    const cells = parseCells(ln);
    return cells.length >= 2 && cells.every((c) => /^:?-{2,}:?$/.test(c));
  };

  while (i < lines.length - 1) {
    if (lines[i].includes('|') && isDividerLine(lines[i + 1])) {
      const headers = parseCells(lines[i]);
      const rows = [];
      let j = i + 2;
      while (j < lines.length && lines[j].includes('|') && lines[j].trim()) {
        const row = parseCells(lines[j]);
        if (row.length >= 1) {
          while (row.length < headers.length) row.push('');
          rows.push(row.slice(0, headers.length));
        }
        j++;
      }
      if (headers.length >= 2 && rows.length >= 1) {
        tables.push({
          id: `${prefix}_${tables.length + 1}`,
          title: `数据对照表 ${tables.length + 1}`,
          headers,
          rows,
        });
      }
      i = j;
    } else {
      i++;
    }
  }
  return tables;
}

export function parseAIAnalysisText(rawText) {
  const trimmed = String(rawText || '').trim();
  if (!trimmed) throw new Error('AI 返回内容为空。');

  let candidate = null;
  const fenceMatch = trimmed.match(/```(?:json|JSON)?\s*\n?([\s\S]*?)```/);
  if (fenceMatch && fenceMatch[1]) {
    candidate = findBalancedJSONObject(fenceMatch[1]);
  }
  if (!candidate) {
    candidate = findBalancedJSONObject(trimmed);
  }
  if (!candidate) {
    const extractedTables = extractMarkdownTables(trimmed, 'mdtbl');
    return {
      intent: 'solve',
      recognizedExpression: '',
      steps: [{ title: 'AI 解答', latex: '', explanation: trimmed }],
      finalAnswerLatex: '',
      tables: extractedTables,
      plotSpec: null,
    };
  }

  let parsed = null;
  try {
    parsed = JSON.parse(candidate);
  } catch (_) {
    parsed = JSON.parse(repairUnescapedBackslashes(candidate));
  }

  const steps = Array.isArray(parsed.steps)
    ? parsed.steps.map((s, idx) => ({
        title: String(s?.title || `步骤 ${idx + 1}`),
        latex: String(s?.latex || ''),
        explanation: String(s?.explanation || ''),
      }))
    : [];

  const tables = [];
  if (Array.isArray(parsed.tables)) {
    parsed.tables.forEach((tb, idx) => {
      if (tb && Array.isArray(tb.headers) && tb.headers.length > 0 && Array.isArray(tb.rows)) {
        tables.push({
          id: String(tb.id || `tbl_${idx + 1}`),
          title: String(tb.title || `数据表 ${idx + 1}`),
          headers: tb.headers.map((h) => String(h ?? '')),
          rows: tb.rows.map((r) => (Array.isArray(r) ? r.map((c) => String(c ?? '')) : [])),
        });
      }
    });
  }
  // 若步骤说明或摘要中含有 Markdown 管道表格，也自动提取便于一键单独放到页面
  if (tables.length === 0) {
    for (const s of steps) {
      const found = extractMarkdownTables(s.explanation, 'stbl');
      tables.push(...found);
    }
  }

  const rawPlotSpec = parsed.plotSpec && (
    (Array.isArray(parsed.plotSpec.curves) && parsed.plotSpec.curves.length > 0) ||
    (typeof parsed.plotSpec.svgMarkup === 'string' && parsed.plotSpec.svgMarkup.trim().length > 0)
  )
    ? {
        title: parsed.plotSpec.title || '函数图像',
        family: parsed.plotSpec.family || null,
        curves: Array.isArray(parsed.plotSpec.curves) ? parsed.plotSpec.curves : [],
        parameters: Array.isArray(parsed.plotSpec.parameters) ? parsed.plotSpec.parameters : [],
        xDomain: Array.isArray(parsed.plotSpec.xDomain) && parsed.plotSpec.xDomain.length === 2 ? parsed.plotSpec.xDomain : [-6, 6],
        yDomain: Array.isArray(parsed.plotSpec.yDomain) && parsed.plotSpec.yDomain.length === 2 ? parsed.plotSpec.yDomain : [-6, 6],
        keyPoints: Array.isArray(parsed.plotSpec.keyPoints) ? parsed.plotSpec.keyPoints : [],
        asymptotes: Array.isArray(parsed.plotSpec.asymptotes) ? parsed.plotSpec.asymptotes : [],
        svgMarkup: parsed.plotSpec.svgMarkup || null,
        svgParamBindings: Array.isArray(parsed.plotSpec.svgParamBindings) ? parsed.plotSpec.svgParamBindings : [],
      }
    : null;
  const plotSpec = rawPlotSpec ? autoParameterizePlotSpec(rawPlotSpec) : null;

  let grading = null;
  if (parsed.grading && typeof parsed.grading === 'object') {
    const rawVerdict = String(parsed.grading.verdict || '').toLowerCase();
    const verdict = ['correct', 'partial', 'incorrect'].includes(rawVerdict) ? rawVerdict : 'partial';
    const lineChecks = Array.isArray(parsed.grading.lineChecks)
      ? parsed.grading.lineChecks.map((lc, idx) => ({
          stepIndex: Number(lc?.stepIndex || idx + 1),
          status: ['correct', 'error', 'warning'].includes(String(lc?.status || '').toLowerCase())
            ? String(lc.status).toLowerCase()
            : 'correct',
          originalLatex: String(lc?.originalLatex || ''),
          diagnosis: String(lc?.diagnosis || ''),
          correctionLatex: String(lc?.correctionLatex || ''),
        }))
      : [];
    const firstErr = Number.isFinite(Number(parsed.grading.firstErrorStepIndex))
      ? Number(parsed.grading.firstErrorStepIndex)
      : (lineChecks.find((c) => c.status === 'error')?.stepIndex ?? null);
    if (lineChecks.length > 0 || parsed.grading.summary) {
      grading = {
        verdict,
        summary: String(parsed.grading.summary || ''),
        firstErrorStepIndex: firstErr,
        lineChecks,
      };
    }
  }

  const practiceItems = Array.isArray(parsed.practiceItems)
    ? parsed.practiceItems
        .filter((it) => it && (it.stem || it.answerLatex))
        .map((it, idx) => ({
          id: String(it.id || `p${idx + 1}`),
          difficulty: ['basic', 'intermediate', 'challenge'].includes(String(it.difficulty || '').toLowerCase())
            ? String(it.difficulty).toLowerCase()
            : 'basic',
          stem: String(it.stem || ''),
          hint: String(it.hint || ''),
          answerLatex: String(it.answerLatex || ''),
          briefSolution: String(it.briefSolution || ''),
        }))
    : [];

  const validIntents = new Set(['solve', 'plot', 'both', 'typeset', 'grade', 'practice']);
  const inferredIntent = grading
    ? 'grade'
    : practiceItems.length > 0
      ? 'practice'
      : plotSpec && steps.length
        ? 'both'
        : plotSpec
          ? 'plot'
          : 'solve';
  const intent = validIntents.has(parsed.intent) ? parsed.intent : inferredIntent;

  return {
    intent,
    recognizedExpression: String(parsed.recognizedExpression || ''),
    summary: String(parsed.summary || ''),
    steps,
    finalAnswerLatex: String(parsed.finalAnswerLatex || ''),
    tables,
    plotSpec,
    grading,
    practiceItems,
  };
}

// ---------- 自动发现可用模型（优先走本地 /api/ai/models 代理，失败时尝试直连 / /api/ai-proxy） ----------

function normalizeModelsBaseURL(raw) {
  let s = normalizeBaseURL(raw);
  s = s.replace(/\/(chat\/completions|completions|responses|messages)$/i, '');
  return s;
}

function parseModelsPayload(json, protocol) {
  const list = [];
  const seen = new Set();
  const pushModel = (id, displayName = null, ownedBy = null) => {
    const cleanId = String(id || '').trim().replace(/^models\//, '');
    if (!cleanId || seen.has(cleanId)) return;
    seen.add(cleanId);
    list.push({
      id: cleanId,
      displayName: String(displayName || cleanId).trim(),
      ownedBy: ownedBy ? String(ownedBy) : null,
    });
  };

  if (protocol === 'geminiNative' && Array.isArray(json?.models)) {
    for (const m of json.models) {
      const methods = m?.supportedGenerationMethods;
      if (Array.isArray(methods) && !methods.includes('generateContent')) continue;
      pushModel(m?.name, m?.displayName || m?.name?.replace(/^models\//, ''), 'google');
    }
  } else if (Array.isArray(json?.data)) {
    for (const m of json.data) {
      pushModel(m?.id, m?.display_name || m?.name || m?.id, m?.owned_by || null);
    }
  } else if (Array.isArray(json?.models)) {
    for (const m of json.models) {
      pushModel(m?.id || m?.name, m?.displayName || m?.name || m?.id, m?.owned_by || null);
    }
  }

  const scoreModel = (id) => {
    const lo = id.toLowerCase();
    if (/gpt-4o|gpt-5|gemini-2\.5|gemini-2\.0|claude-3\.7|claude-sonnet-4|claude-opus|qwen.*vl|vl|vision/.test(lo)) return 0;
    if (/gpt-4|gemini|claude|deepseek|qwen|o1|o3|o4/.test(lo)) return 1;
    if (/embedding|whisper|tts|dall-e|moderation|audio|realtime/.test(lo)) return 3;
    return 2;
  };
  list.sort((a, b) => scoreModel(a.id) - scoreModel(b.id) || a.id.localeCompare(b.id));
  return list;
}

export async function fetchAvailableAIModels(aiConfig) {
  const protocol = aiConfig?.protocol || 'openAICompatible';
  const baseUrl = normalizeModelsBaseURL(aiConfig?.baseURL);
  const apiKey = String(aiConfig?.apiKey || '').trim();
  if (protocol !== 'ollamaLocal' && !apiKey) {
    throw new Error('请先填写 API Key 再搜索可用模型。');
  }

  // 1. 优先调用本机 Studio 服务 /api/ai/models（规避浏览器 CORS）
  try {
    const res = await fetchLocalAIModels({ provider: protocol, baseUrl, apiKey });
    if (res && Array.isArray(res.models)) {
      return { ok: true, models: res.models, via: 'studio-api' };
    }
  } catch (_) {
    // 降级尝试 /api/ai-proxy 或直连（支持本机 Ollama / CORS 放行端点）
  }

  let targetUrl = `${baseUrl}/models`;
  const headers = { Accept: 'application/json' };
  if (protocol === 'geminiNative') {
    targetUrl = `${baseUrl}/models?key=${encodeURIComponent(apiKey)}&pageSize=100`;
  } else if (protocol === 'anthropicCompatible') {
    headers['x-api-key'] = apiKey;
    headers['anthropic-version'] = '2023-06-01';
  } else if (apiKey) {
    headers.Authorization = `Bearer ${apiKey}`;
  }

  // 2. 尝试经 /api/ai-proxy GET 转发
  try {
    const proxyRes = await proxyAIRequest({ targetUrl, method: 'GET', headers, body: null, timeout: 15 });
    if (proxyRes.ok && proxyRes.status >= 200 && proxyRes.status < 300 && proxyRes.json) {
      return { ok: true, models: parseModelsPayload(proxyRes.json, protocol), via: 'ai-proxy' };
    }
  } catch (_) {}

  // 3. 最后尝试浏览器直连
  const directResp = await fetch(targetUrl, { method: 'GET', headers });
  if (!directResp.ok) {
    throw new Error(`模型列表拉取失败（HTTP ${directResp.status}）`);
  }
  const directJson = await directResp.json();
  return { ok: true, models: parseModelsPayload(directJson, protocol), via: 'direct' };
}

// ---------- 对外调用接口 ----------

export async function testAIConnection(aiConfig) {
  const t0 = performance.now();
  try {
    const req = buildProviderRequest({ aiConfig, promptText: 'ping', isPing: true });
    const res = await proxyAIRequest({
      targetUrl: req.targetUrl,
      method: 'POST',
      headers: req.headers,
      body: req.body,
      timeout: 15,
    });
    const latencyMs = res.latencyMs ?? Math.round(performance.now() - t0);
    if (res.ok && res.status >= 200 && res.status < 300) {
      return {
        ok: true,
        latencyMs,
        status: res.status,
        message: `连接正常（${latencyMs} ms · HTTP ${res.status}）`,
      };
    }
    const errMsg = res.json?.error?.message || res.json?.error || res.text.slice(0, 180) || `HTTP ${res.status}`;
    return {
      ok: false,
      latencyMs,
      status: res.status,
      message: `接口返回 HTTP ${res.status}：${errMsg}`,
    };
  } catch (err) {
    return {
      ok: false,
      latencyMs: Math.round(performance.now() - t0),
      status: null,
      message: err.message || String(err),
    };
  }
}

export async function analyzeWithAI({
  aiConfig,
  imageDataUrl,
  mode = 'handwriting', // 'encircle' | 'handwriting' | 'followup'
  taskMode = 'concise', // 'concise' | 'plotOnly' | 'detailed' | 'grade' | 'practice' | 'typeset'
  surroundingContext = '',
  followUpQuestion = '',
  previousResult = null,
}) {
  const t0 = performance.now();
  const effectiveTaskMode = taskMode || aiConfig?.taskMode || 'concise';
  let promptText = '';
  if (mode === 'followup') {
    promptText = `基于前一次数学分析（识别式：${previousResult?.recognizedExpression || '未知'}，结果：${previousResult?.finalAnswerLatex || previousResult?.summary || '无'}），用户继续追问：${followUpQuestion}\n请严格按约定 JSON Schema 简明准确返回补充内容，避免冗长寒暄。`;
  } else {
    promptText = buildTaskModeInstruction(effectiveTaskMode, mode);
    if (previousResult?.recognizedExpression && (effectiveTaskMode === 'detailed' || effectiveTaskMode === 'practice' || effectiveTaskMode === 'grade')) {
      promptText += `\n已识别原题参考：${previousResult.recognizedExpression}`;
    }
  }
  if (surroundingContext) {
    promptText += `\n\n底层课件/页面文本上下文参考：\n${surroundingContext.slice(0, 1800)}`;
  }

  const req = buildProviderRequest({
    aiConfig,
    promptText,
    imageDataUrl,
    isPing: false,
    temperature: getTemperatureForTaskMode(effectiveTaskMode),
  });

  const res = await proxyAIRequest({
    targetUrl: req.targetUrl,
    method: 'POST',
    headers: req.headers,
    body: req.body,
    timeout: 60,
  });

  const elapsedSec = ((performance.now() - t0) / 1000).toFixed(1);
  if (!res.ok || res.status < 200 || res.status >= 300) {
    const detail = res.json?.error?.message || res.json?.error || res.text.slice(0, 200) || `HTTP ${res.status}`;
    throw new Error(`AI 服务请求失败（HTTP ${res.status}）：${detail}`);
  }

  const rawText = extractTextFromEnvelope(res.json, aiConfig.protocol || 'openAICompatible');
  const parsed = parseAIAnalysisText(rawText);
  return { result: parsed, elapsedSec, isMock: false };
}

export async function runMockAIDemo(demoId = 'quadratic', followUpQuestion = '', { taskMode = null } = {}) {
  await new Promise((r) => setTimeout(r, 180));
  if (followUpQuestion) {
    const followUpTemplates = {
      derivative: {
        title: '导数极值追问解析',
        latex: "f''(x) = 2x, \\quad f''(-1) = -2 < 0,\\; f''(1) = 2 > 0",
        explanation: `基于 $f(x) = \\frac{1}{3}x^3 - x$ 响应「${followUpQuestion}」：二阶导检验表明 $x = -1$ 为极大值点，$x = 1$ 为极小值点，拐点 $(0, 0)$。`,
        finalAnswerLatex: '\\text{单调递增区间 } (-\\infty, -1) \\cup (1, +\\infty),\\; \\text{拐点 } (0, 0)',
      },
      geometry: {
        title: '平行线证明追问解析',
        latex: '\\angle 1 + \\angle 3 = 180^{\\circ}, \\quad \\angle 2 = \\angle 1 = 58^{\\circ}',
        explanation: `基于平行线截角模型响应「${followUpQuestion}」：同位角、内错角相等，同旁内角互补。`,
        finalAnswerLatex: '\\angle 2 = 58^{\\circ}, \\quad \\angle 3 = 122^{\\circ}',
      },
      quadratic: {
        title: '二次函数追问解析',
        latex: '\\Delta = b^2 - 4ac = (-4)^2 - 4 \\times 1 \\times 3 = 4 > 0',
        explanation: `基于二次函数响应「${followUpQuestion}」：判别式 $\\Delta = 4 > 0$，函数在 $(-\\infty, 2)$ 递减、在 $(2, +\\infty)$ 递增。`,
        finalAnswerLatex: 'x = \\frac{4 \\pm \\sqrt{4}}{2} \\Rightarrow x_1 = 1,\\; x_2 = 3',
      },
    };
    const tpl = followUpTemplates[demoId] || followUpTemplates.quadratic;
    return {
      elapsedSec: '0.3',
      isMock: true,
      demoId,
      taskMode: 'detailed',
      result: {
        intent: 'solve',
        recognizedExpression: followUpQuestion,
        summary: '',
        steps: [
          {
            title: tpl.title,
            latex: tpl.latex,
            explanation: tpl.explanation,
          },
        ],
        finalAnswerLatex: tpl.finalAnswerLatex,
        tables: [],
        plotSpec: null,
        grading: null,
        practiceItems: [],
      },
    };
  }

  // 支持「展开详解」「变式」「批改」「转公式」等按任务意图原地升级离线演示结果
  if (taskMode === 'detailed' && (demoId === 'quadratic' || demoId === 'concise-solve')) {
    if (demoId === 'concise-solve') {
      return {
        elapsedSec: '0.3',
        isMock: true,
        demoId,
        taskMode: 'detailed',
        result: {
          intent: 'solve',
          recognizedExpression: '\\int_0^1 (3x^2 - 2x + 1)\\,dx',
          summary: '由牛顿-莱布尼茨公式逐项求原函数并代入上下限。',
          steps: [
            { title: '求原函数', latex: 'F(x) = x^3 - x^2 + x', explanation: '对多项式各项直接应用幂函数积分公式。' },
            { title: '代入上下限求差', latex: 'F(1) - F(0) = (1 - 1 + 1) - 0 = 1', explanation: '分别代入 $x = 1$ 与 $x = 0$ 作差。' },
          ],
          finalAnswerLatex: '1',
          tables: [],
          plotSpec: null,
          grading: null,
          practiceItems: [],
        },
      };
    }
    const baseQuad = MOCK_AI_DEMOS.find((d) => d.id === 'quadratic');
    return {
      elapsedSec: '0.3',
      isMock: true,
      demoId: 'quadratic',
      taskMode: 'detailed',
      result: {
        intent: 'both',
        recognizedExpression: 'f(x) = x^2 - 4x + 3 = (x - 2)^2 - 1',
        summary: '开口向上抛物线，顶点 $(2, -1)$，双零点 $x = 1, 3$。',
        steps: [
          { title: '配方化顶点式', latex: 'f(x) = (x - 2)^2 - 1', explanation: '配成顶点式直接读出顶点 $(2, -1)$ 与对称轴 $x = 2$。' },
          { title: '因式分解求零点', latex: '(x - 1)(x - 3) = 0 \\Rightarrow x_1 = 1,\\; x_2 = 3', explanation: '令 $f(x) = 0$ 解得图像与 $x$ 轴交点。' },
        ],
        finalAnswerLatex: 'x_1 = 1, \\quad x_2 = 3, \\quad \\text{顶点 } (2, -1)',
        tables: [],
        plotSpec: JSON.parse(JSON.stringify(baseQuad.result.plotSpec)),
        grading: null,
        practiceItems: [],
      },
    };
  }

  if (taskMode === 'practice') {
    const p = MOCK_AI_DEMOS.find((d) => d.id === 'practice');
    return {
      elapsedSec: '0.3',
      isMock: true,
      demoId: 'practice',
      taskMode: 'practice',
      result: JSON.parse(JSON.stringify(p.result)),
    };
  }
  if (taskMode === 'grade') {
    const g = MOCK_AI_DEMOS.find((d) => d.id === 'grade');
    return {
      elapsedSec: '0.3',
      isMock: true,
      demoId: 'grade',
      taskMode: 'grade',
      result: JSON.parse(JSON.stringify(g.result)),
    };
  }
  if (taskMode === 'typeset') {
    const t = MOCK_AI_DEMOS.find((d) => d.id === 'typeset');
    return {
      elapsedSec: '0.2',
      isMock: true,
      demoId: 'typeset',
      taskMode: 'typeset',
      result: JSON.parse(JSON.stringify(t.result)),
    };
  }

  const found = MOCK_AI_DEMOS.find((d) => d.id === demoId) || MOCK_AI_DEMOS[0];
  const cloned = JSON.parse(JSON.stringify(found.result));
  if (taskMode === 'plotOnly' && cloned.plotSpec) {
    cloned.intent = 'plot';
    cloned.steps = [];
    cloned.finalAnswerLatex = '';
  }
  if (cloned.plotSpec) {
    cloned.plotSpec = autoParameterizePlotSpec(cloned.plotSpec);
  }
  return {
    elapsedSec: '0.3',
    isMock: true,
    demoId: found.id,
    taskMode: taskMode || found.taskMode || 'concise',
    result: cloned,
  };
}

/**
 * 截取区域合成高清 PNG（纸张底图或同源 HTML 课件内容 + 上层手写笔迹），
 * 并同时提取该区域内的底层文本/数学上下文以增强识别准确率。
 */
export function captureCompositeRegion({
  region,
  inkCanvas,
  paperCanvas = null,
  courseIframe = null,
  theme = 'light',
}) {
  const pad = 28;
  const rx = Math.max(0, Math.floor((region.x || 0) - pad));
  const ry = Math.max(0, Math.floor((region.y || 0) - pad));
  const rw = Math.max(120, Math.ceil((region.width || 320) + pad * 2));
  const rh = Math.max(80, Math.ceil((region.height || 180) + pad * 2));

  const scale = 2;
  const out = document.createElement('canvas');
  out.width = Math.min(2048, rw * scale);
  out.height = Math.min(2048, rh * scale);
  const ctx = out.getContext('2d');
  ctx.scale(out.width / rw, out.height / rh);

  // 1. 底色
  ctx.fillStyle = theme === 'dark' ? '#1C1D20' : '#FFFDF8';
  ctx.fillRect(0, 0, rw, rh);

  // 2. 纸张底纹
  if (paperCanvas && paperCanvas.width > 0 && paperCanvas.height > 0) {
    const pRect = paperCanvas.getBoundingClientRect();
    const sx = (rx / Math.max(1, pRect.width)) * paperCanvas.width;
    const sy = (ry / Math.max(1, pRect.height)) * paperCanvas.height;
    const sw = (rw / Math.max(1, pRect.width)) * paperCanvas.width;
    const sh = (rh / Math.max(1, pRect.height)) * paperCanvas.height;
    try {
      ctx.drawImage(paperCanvas, sx, sy, sw, sh, 0, 0, rw, rh);
    } catch (_) {}
  }

  // 3. 若为同源 HTML 课件，提取圈选区域内的文本、公式与 Canvas 内容
  let surroundingContext = '';
  if (courseIframe) {
    try {
      const idoc = courseIframe.contentDocument;
      if (idoc && idoc.body) {
        const texts = [];
        const candidates = idoc.querySelectorAll('h1, h2, h3, p, li, .question, .problem, .math, [data-latex], canvas, svg');
        for (const el of candidates) {
          const r = el.getBoundingClientRect();
          const overlaps = !(r.right < rx || r.left > rx + rw || r.bottom < ry || r.top > ry + rh);
          if (!overlaps) continue;

          if (el.tagName === 'CANVAS') {
            try {
              ctx.drawImage(el, r.left - rx, r.top - ry, r.width, r.height);
            } catch (_) {}
          } else {
            const latex = el.getAttribute?.('data-latex');
            const t = (latex || el.textContent || '').replace(/\s+/g, ' ').trim();
            if (t && t.length > 1 && texts.length < 24) {
              texts.push(t);
            }
          }
        }
        surroundingContext = [...new Set(texts)].join('\n');

        // 将提取到的关键文本轻柔绘制到快照底层，确保纯视觉模型也能看清题干
        if (surroundingContext) {
          ctx.save();
          ctx.fillStyle = theme === 'dark' ? '#D6D9E0' : '#2C3038';
          ctx.font = '13px -apple-system, BlinkMacSystemFont, "PingFang SC", sans-serif';
          const lines = surroundingContext.slice(0, 360).match(/.{1,32}/g) || [];
          lines.slice(0, 6).forEach((ln, idx) => {
            ctx.fillText(ln, 12, 22 + idx * 19);
          });
          ctx.restore();
        }
      }
    } catch (_) {}
  }

  // 4. 叠加高清手写笔迹
  if (inkCanvas && inkCanvas.width > 0 && inkCanvas.height > 0) {
    const iRect = inkCanvas.getBoundingClientRect();
    const sx = (rx / Math.max(1, iRect.width)) * inkCanvas.width;
    const sy = (ry / Math.max(1, iRect.height)) * inkCanvas.height;
    const sw = (rw / Math.max(1, iRect.width)) * inkCanvas.width;
    const sh = (rh / Math.max(1, iRect.height)) * inkCanvas.height;
    try {
      ctx.drawImage(inkCanvas, sx, sy, sw, sh, 0, 0, rw, rh);
    } catch (_) {}
  }

  return {
    dataUrl: out.toDataURL('image/png'),
    surroundingContext,
  };
}
