// =====================================================================
// 墨页 InkBridge · 离线 KaTeX 数学排版与 function-plot 函数绘图引擎
// 硬规范：严禁任何可见区域裸露原始 ASCII 数学公式（如 x^2, 1/2, <=, >=, !=）
// =====================================================================

import {
  autoParameterizePlotSpec,
  computeContinuousBranches,
  createInteractivePlotController,
  formatCurveDynamicLatex,
  formatDynamicLatex,
  formatSVGAnnotationText,
  normalizeReadableDomains,
  sanitizePlotExpression,
  stripOuterMathDelimiters,
} from './plot-engine.js';

export {
  autoParameterizePlotSpec,
  computeContinuousBranches,
  createInteractivePlotController,
  formatCurveDynamicLatex,
  formatDynamicLatex,
  formatSVGAnnotationText,
  normalizeReadableDomains,
  sanitizePlotExpression,
  stripOuterMathDelimiters,
};

export function escapeHTML(str) {
  return String(str ?? '')
    .replace(/&/g, '&amp;')
    .replace(/</g, '&lt;')
    .replace(/>/g, '&gt;')
    .replace(/"/g, '&quot;')
    .replace(/'/g, '&#39;');
}

export function parseColorToSRGB(color) {
  const s = String(color ?? '').trim();
  if (!s) return null;
  let m = s.match(/^#([0-9a-fA-F]{3}|[0-9a-fA-F]{6}|[0-9a-fA-F]{8})$/);
  if (m) {
    let h = m[1];
    if (h.length === 3) h = h[0] + h[0] + h[1] + h[1] + h[2] + h[2];
    return {
      r: parseInt(h.slice(0, 2), 16) / 255,
      g: parseInt(h.slice(2, 4), 16) / 255,
      b: parseInt(h.slice(4, 6), 16) / 255,
    };
  }
  m = s.match(/^rgba?\(\s*([\d.]+)\s*,\s*([\d.]+)\s*,\s*([\d.]+)/i);
  if (m) {
    return {
      r: Math.max(0, Math.min(255, Number(m[1]))) / 255,
      g: Math.max(0, Math.min(255, Number(m[2]))) / 255,
      b: Math.max(0, Math.min(255, Number(m[3]))) / 255,
    };
  }
  return null;
}

/**
 * 按发给 AI 的手写墨迹 sRGB 相对亮度决定 AI 界面主题（彻底解耦系统/全局主题）：
 * L = 0.2126*R + 0.7152*G + 0.0722*B
 * L >= 0.55（白色/亮色粉笔字）-> 'dark'（白字 + 深色底）
 * L <  0.55（黑色/深蓝/深红等深色笔迹）-> 'light'（黑字 + 白底）
 */
export function resolveAIThemeFromHex(hex) {
  const rgb = parseColorToSRGB(hex);
  if (!rgb) return 'light';
  const lum = 0.2126 * rgb.r + 0.7152 * rgb.g + 0.0722 * rgb.b;
  return lum >= 0.55 ? 'dark' : 'light';
}

export function resolveAIThemeForStrokes(strokes, fallbackHex = '#1C1E22') {
  const list = Array.isArray(strokes) ? strokes : [];
  let sumR = 0;
  let sumG = 0;
  let sumB = 0;
  let totalW = 0;
  for (const st of list) {
    if (!st || st.tool === 'highlighter') continue;
    const rgb = parseColorToSRGB(st.color);
    if (!rgb) continue;
    const w = Math.max(1, Array.isArray(st.points) ? st.points.length : 1);
    sumR += rgb.r * w;
    sumG += rgb.g * w;
    sumB += rgb.b * w;
    totalW += w;
  }
  if (totalW > 0) {
    const lum = 0.2126 * (sumR / totalW) + 0.7152 * (sumG / totalW) + 0.0722 * (sumB / totalW);
    return lum >= 0.55 ? 'dark' : 'light';
  }
  for (const st of list) {
    const rgb = parseColorToSRGB(st?.color);
    if (rgb) {
      const lum = 0.2126 * rgb.r + 0.7152 * rgb.g + 0.0722 * rgb.b;
      return lum >= 0.55 ? 'dark' : 'light';
    }
  }
  return resolveAIThemeFromHex(fallbackHex);
}

/**
 * 将单个 LaTeX 公式使用离线 KaTeX 渲染为标准 HTML；若 KaTeX 未就绪或表达式异常，
 * 自动降级为带 .ib-math / .m-sup / .m-sub / .m-frac 的标准数学排版，绝不输出裸 ASCII。
 */
export function renderLatexToHTML(latex, { displayMode = false } = {}) {
  const cleaned = String(latex ?? '').trim();
  if (!cleaned) return '';

  // 仅当首尾成对定界符完整包裹整串时剥离（不破坏 "$x=1$ 与 $y=2$" 等多段混排）
  let expr = cleaned;
  if (expr.startsWith('$$') && expr.endsWith('$$') && expr.length > 4 && !expr.slice(2, -2).includes('$$')) {
    expr = expr.slice(2, -2).trim();
    displayMode = true;
  } else if (expr.startsWith('\\[') && expr.endsWith('\\]') && expr.length > 4 && !expr.slice(2, -2).includes('\\]')) {
    expr = expr.slice(2, -2).trim();
    displayMode = true;
  } else if (expr.startsWith('\\(') && expr.endsWith('\\)') && expr.length > 4 && !expr.slice(2, -2).includes('\\)')) {
    expr = expr.slice(2, -2).trim();
  } else if (expr.startsWith('$') && expr.endsWith('$') && expr.length > 2 && !expr.slice(1, -1).includes('$')) {
    expr = expr.slice(1, -1).trim();
  }

  // 若内部仍含混排定界符（如 LLM 返回 "最大值 $2$，最小值 $-2$"、"顶点 $(0,0)$"、"当 \(x>0\) 时"），改走富文本混排渲染
  if (/(\$\$[\s\S]+?\$\$|\\\[[\s\S]+?\\\]|\\\([\s\S]+?\\\)|\$[^$\n]+?\$)/.test(expr)) {
    return formatRichMathText(expr);
  }
  // 清理残余孤立 $，杜绝把裸 $ 喂给 KaTeX 报错
  expr = expr.replace(/(?<!\\)\$/g, '').trim();
  if (!expr) return '';

  if (typeof window !== 'undefined' && window.katex && typeof window.katex.renderToString === 'function') {
    try {
      return window.katex.renderToString(expr, {
        displayMode,
        throwOnError: false,
        strict: 'ignore',
        trust: false,
      });
    } catch (_) {
      // 降级到标准 HTML 数学排版
    }
  }
  return formatMathFallbackHTML(expr);
}

/**
 * 将含行内公式（$...$ / \(...\)）与常规数学记号的自然语言说明转为零裸 ASCII 的富排版 HTML。
 */
export function formatRichMathText(rawText) {
  const text = String(rawText ?? '');
  if (!text) return '';

  // 拆分 $$...$$、$...$、\[...\]、\(...\)
  const pattern = /(\$\$[\s\S]+?\$\$|\\\[[\s\S]+?\\\]|\\\([\s\S]+?\\\)|\$[^$\n]+?\$)/g;
  const parts = [];
  let lastIdx = 0;
  let match;

  while ((match = pattern.exec(text)) !== null) {
    if (match.index > lastIdx) {
      parts.push(formatPlainProseMath(text.slice(lastIdx, match.index)));
    }
    const token = match[0];
    const isBlock = token.startsWith('$$') || token.startsWith('\\[');
    parts.push(renderLatexToHTML(token, { displayMode: isBlock }));
    lastIdx = pattern.lastIndex;
  }

  if (lastIdx < text.length) {
    parts.push(formatPlainProseMath(text.slice(lastIdx)));
  }

  return parts.join('');
}

/**
 * 纯文本段内的轻量安全数学美化（不碰真实代码标识或 URL，保护 I/O、TCP/IP、日期等）。
 */
function formatPlainProseMath(segment) {
  // 清理可能残余的孤立未闭合 $ 定界符，杜绝原始 $ 泄漏到界面
  const safeSegment = String(segment ?? '').replace(/(?<!\\)\$/g, '');
  let html = escapeHTML(safeSegment);
  // 常见关系与运算算符标准化
  html = html
    .replace(/&lt;==&gt;/g, '⇔')
    .replace(/&lt;=/g, '≤')
    .replace(/&gt;=/g, '≥')
    .replace(/!=/g, '≠');

  // 保护日期、URL 与非分数斜杠，支持纯数字分数及分母紧跟变量（如 1/2, 3/4x, 1/2AB），分母仅取数字不吞变量
  html = html.replace(/(?<![\w:/])(-?\d+)\/(\d+)(?![\d/])([A-Za-z]+)?/g, (_, num, den, tail = '') => {
    const tailMarkup = tail
      ? (tail.length <= 2 ? `<i>${tail}</i>` : tail)
      : '';
    return `<span class="ib-math"><span class="m-frac"><span>${num}</span><span>${den}</span></span>${tailMarkup}</span>`;
  });

  // 上标幂次（如 x^2, 10^3, 2^(n-1)）
  html = html.replace(/([A-Za-z\d)])\^\{([^}]+)\}/g, '$1<sup class="m-sup">$2</sup>');
  html = html.replace(/([A-Za-z\d)])\^\(([^)]+)\)/g, '$1<sup class="m-sup">$2</sup>');
  html = html.replace(/([A-Za-z\d)])\^(-?\d+|[a-zA-Z])/g, '$1<sup class="m-sup">$2</sup>');

  // 常见数学下标（单字母 + 数字，如 x_1, y_0, a_n）
  html = html.replace(/\b([a-zA-Z])_(\d+|[ijkmn])\b/g, '<i>$1</i><sub class="m-sub">$2</sub>');

  return html;
}

function formatMathFallbackHTML(expr) {
  let s = escapeHTML(expr);
  s = s
    .replace(/\\frac\{([^{}]+)\}\{([^{}]+)\}/g, '<span class="m-frac"><span>$1</span><span>$2</span></span>')
    .replace(/\\sqrt\{([^{}]+)\}/g, '√($1)')
    .replace(/\\times/g, '×')
    .replace(/\\cdot/g, '·')
    .replace(/\\pm/g, '±')
    .replace(/\\neq/g, '≠')
    .replace(/\\leq|\\le/g, '≤')
    .replace(/\\geq|\\ge/g, '≥')
    .replace(/\\Rightarrow/g, '⇒')
    .replace(/\\Leftrightarrow/g, '⇔')
    .replace(/\\pi/g, 'π')
    .replace(/\\theta/g, 'θ')
    .replace(/\\alpha/g, 'α')
    .replace(/\\beta/g, 'β')
    .replace(/\\Delta/g, 'Δ')
    .replace(/\\infty/g, '∞')
    .replace(/\\sin/g, 'sin')
    .replace(/\\cos/g, 'cos')
    .replace(/\\tan/g, 'tan')
    .replace(/\\ln/g, 'ln')
    .replace(/\\log/g, 'log')
    .replace(/\^\{([^}]+)\}/g, '<sup class="m-sup">$1</sup>')
    .replace(/\^(-?\d+|[a-zA-Z])/g, '<sup class="m-sup">$1</sup>')
    .replace(/_\{([^}]+)\}/g, '<sub class="m-sub">$1</sub>')
    .replace(/_(\d+|[a-zA-Z])/g, '<sub class="m-sub">$1</sub>')
    .replace(/\\[,;:! ]/g, ' ')
    .replace(/\\left|\\right/g, '')
    .replace(/\{|\}/g, '');
  return `<span class="ib-math">${s}</span>`;
}

/**
 * 净化外部几何 SVG，移除脚本、事件属性和外链，仅保留安全矢量图元。
 */
export function sanitizeSVGMarkup(rawSvg) {
  if (!rawSvg || typeof rawSvg !== 'string') return '';
  try {
    const parser = new DOMParser();
    const doc = parser.parseFromString(rawSvg, 'image/svg+xml');
    const svg = doc.querySelector('svg');
    if (!svg || doc.querySelector('parsererror')) return '';
    const forbidden = svg.querySelectorAll('script, foreignObject, iframe, object, embed, link, style');
    forbidden.forEach((n) => n.remove());
    const all = [svg, ...svg.querySelectorAll('*')];
    for (const el of all) {
      for (const attr of [...el.attributes]) {
        const name = attr.name.toLowerCase();
        const val = attr.value.trim().toLowerCase();
        if (name.startsWith('on') || val.startsWith('javascript:') || val.startsWith('http:') || val.startsWith('https:')) {
          el.removeAttribute(attr.name);
        }
      }
    }
    // 净化 AI 几何 SVG <text>/<tspan> 内的 $...$ / \(...\) 与 LaTeX 命令为标准 Unicode 数学符号
    const textEls = svg.querySelectorAll('text, tspan');
    for (const el of textEls) {
      for (const child of [...el.childNodes]) {
        if (child.nodeType === 3 && child.nodeValue) {
          const rawVal = child.nodeValue;
          if (/(\$|\\\(|\\\)|\\\[|\\\]|\\[a-zA-Z]+|\^\{?[\dA-Za-z-]|<=|>=|!=)/.test(rawVal)) {
            child.nodeValue = formatSVGAnnotationText(rawVal);
          }
        }
      }
    }
    svg.setAttribute('class', 'ib-plot');
    return svg.outerHTML;
  } catch (_) {
    return '';
  }
}

/**
 * 将 AIPlotSpec 使用离线 plot-engine + vendor/function-plot 渲染进目标容器。
 * 返回交互式绘图控制器实例（支持 60fps 调参、原地 resize、锁定/解锁、动画播放与探针）。
 */
export function renderPlotIntoElement(
  containerEl,
  plotSpec,
  {
    width = 330,
    height = 210,
    theme = 'light',
    locked = true,
    showInlineControls = false,
    showWatermark = false,
    initialValues = null,
    onParamChange = null,
    onSvgUpdated = null,
  } = {}
) {
  if (!containerEl || !plotSpec) return null;
  return createInteractivePlotController(containerEl, plotSpec, {
    width,
    height,
    theme,
    locked,
    showInlineControls,
    showWatermark,
    initialValues,
    sanitizeSVG: sanitizeSVGMarkup,
    formatRichText: formatRichMathText,
    onParamChange,
    onSvgUpdated,
  });
}

/**
 * 渲染透明纸色自适应的教材级印刷公式块（.formulaBlock）。
 */
export function renderFormulaBlockHTML(latex) {
  return `<div class="studio-formula-block">${renderLatexToHTML(latex, { displayMode: true })}</div>`;
}

/**
 * 渲染单道同型变式演练题（默认折叠提示与答案，课堂投屏不剧透）。
 */
export function renderPracticeItemHTML(item, { showHint = false, showAnswer = false, compact = false, hideToggles = false } = {}) {
  if (!item) return '';
  const diffMap = {
    basic: { label: '基础', cls: 'is-basic' },
    intermediate: { label: '进阶', cls: 'is-mid' },
    challenge: { label: '拓展', cls: 'is-hard' },
  };
  const diff = diffMap[item.difficulty] || diffMap.basic;
  return `
    <div class="studio-practice-item ${compact ? 'is-compact' : ''}" data-practice-id="${escapeHTML(item.id || '')}">
      <div class="studio-practice-item__top">
        <span class="studio-diff-badge ${diff.cls}">${diff.label}</span>
        <div class="studio-practice-item__stem">${formatRichMathText(item.stem || '')}</div>
      </div>
      ${hideToggles ? '' : `
        <div class="studio-practice-toggles">
          ${item.hint ? `<button type="button" class="studio-practice-toggle ${showHint ? 'is-open' : ''}" data-pr-hint="${escapeHTML(item.id || '')}">${showHint ? '收起提示' : '提示'}</button>` : ''}
          <button type="button" class="studio-practice-toggle studio-practice-toggle--ans ${showAnswer ? 'is-open' : ''}" data-pr-ans="${escapeHTML(item.id || '')}">${showAnswer ? '隐藏答案' : '揭晓答案'}</button>
        </div>
      `}
      ${showHint && item.hint ? `<div class="studio-practice-hint">${formatRichMathText(item.hint)}</div>` : ''}
      ${showAnswer ? `
        <div class="studio-practice-answer">
          ${item.answerLatex ? `<div class="ib-answer"><span class="ib-answer__label">答</span><span>${renderLatexToHTML(item.answerLatex)}</span></div>` : ''}
          ${item.briefSolution ? `<div class="studio-practice-solution">${formatRichMathText(item.briefSolution)}</div>` : ''}
        </div>
      ` : ''}
    </div>
  `;
}
