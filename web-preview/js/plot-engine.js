// =====================================================================
// 墨页 InkBridge · 60fps 交互式参数化数学绘图与多曲线奇点断枝引擎
// 100% 离线运行：零 eval / 零 innerHTML 清空重建 / 默认锁定防甩飞 / 原地 draw & build
// =====================================================================

const MATH_FUNCS = new Set([
  'sin', 'cos', 'tan', 'asin', 'acos', 'atan',
  'sinh', 'cosh', 'tanh',
  'log', 'log10', 'log2', 'exp', 'sqrt', 'abs',
  'ceil', 'floor', 'round', 'nthRoot', 'pow', 'min', 'max', 'sign',
  'sec', 'csc', 'cot', 'rad', 'deg',
]);

const RESERVED_IDENTIFIERS = new Set([
  ...MATH_FUNCS,
  'x', 'y', 'e', 'pi', 'PI', 'E', 'Infinity', 'NaN',
]);

const CURVE_PALETTE = ['#1E78FF', '#2E9E62', '#8A4FD8', '#E0453A', '#F28C28', '#12B8D6'];

const GREEK_TO_ASCII = [
  ['ω', 'omega', '\\omega'],
  ['φ', 'phi', '\\varphi'],
  ['ϕ', 'phi', '\\varphi'],
  ['θ', 'theta', '\\theta'],
  ['α', 'alpha', '\\alpha'],
  ['β', 'beta', '\\beta'],
  ['γ', 'gamma', '\\gamma'],
  ['λ', 'lambda', '\\lambda'],
  ['Δ', 'delta', '\\Delta'],
];

const ASCII_TO_LATEX = {
  omega: '\\omega',
  phi: '\\varphi',
  theta: '\\theta',
  alpha: '\\alpha',
  beta: '\\beta',
  gamma: '\\gamma',
  lambda: '\\lambda',
  delta: '\\Delta',
};

const SVG_ALLOWED_ATTRS = new Set([
  'cx', 'cy', 'r', 'rx', 'ry', 'x', 'y', 'x1', 'y1', 'x2', 'y2',
  'width', 'height', 'transform', 'd', 'textContent',
]);

export function formatNumClean(val, maxDigits = 2) {
  if (!Number.isFinite(val)) return '0';
  const rounded = Math.abs(val) < 1e-9 ? 0 : Number(val.toFixed(maxDigits));
  return Object.is(rounded, -0) ? '0' : String(rounded);
}

export function formatNumUnicode(val, maxDigits = 2) {
  const s = formatNumClean(val, maxDigits);
  return s.startsWith('-') ? `−${s.slice(1)}` : s;
}

export function sanitizeParamName(rawName, usedNames = new Set()) {
  let raw = String(rawName || '').trim();
  let label = raw;
  for (const [glyph, ascii, latex] of GREEK_TO_ASCII) {
    if (raw === glyph || raw === `\\${ascii}` || raw === latex) {
      raw = ascii;
      label = latex;
      break;
    }
  }
  raw = raw.replace(/^\\+/, '').replace(/[^a-zA-Z0-9_]/g, '');
  if (!raw || /^\d/.test(raw) || RESERVED_IDENTIFIERS.has(raw)) {
    const candidates = ['a', 'b', 'c', 'k', 'm', 'n', 'p', 'q', 'r', 't'];
    raw = candidates.find((c) => !usedNames.has(c)) || `p${usedNames.size + 1}`;
  }
  let finalName = raw;
  let suffix = 2;
  while (usedNames.has(finalName)) {
    finalName = `${raw}${suffix++}`;
  }
  usedNames.add(finalName);
  if (!label || label === finalName) {
    label = ASCII_TO_LATEX[finalName] || finalName;
  }
  return { name: finalName, label };
}

/**
 * 表达式预清洗 + 词法级隐式乘补全（保护函数名白名单，规范 Greek 标识符与 ln/lg）。
 */
export function sanitizePlotExpression(fnStr, knownParamNames = []) {
  let s = String(fnStr || '').trim();
  if (!s) return '';
  s = s
    .replace(/^y\s*=\s*/i, '')
    .replace(/^f\s*\(\s*x\s*\)\s*=\s*/i, '')
    .replace(/−/g, '-')
    .replace(/–/g, '-')
    .replace(/×/g, '*')
    .replace(/·/g, '*')
    .replace(/÷/g, '/')
    .replace(/π/g, 'pi')
    .replace(/²/g, '^2')
    .replace(/³/g, '^3')
    .replace(/⁴/g, '^4')
    .replace(/\\sin\b/g, 'sin')
    .replace(/\\cos\b/g, 'cos')
    .replace(/\\tan\b/g, 'tan')
    .replace(/\\ln\b/g, 'ln')
    .replace(/\\lg\b/g, 'lg')
    .replace(/\\log\b/g, 'log')
    .replace(/\\sqrt\b/g, 'sqrt')
    .replace(/\\pi\b/g, 'pi')
    .replace(/\\left|\\right/g, '');

  for (const [glyph, ascii] of GREEK_TO_ASCII) {
    s = s.split(glyph).join(ascii);
  }

  // 支持 ln x / sin x 等无括号初等写法，再将 ln/lg 转为 built-in-math-eval 原生支持的 log/log10
  s = s
    .replace(/\bln\s+([a-zA-Z0-9_]+)/g, 'ln($1)')
    .replace(/\blg\s+([a-zA-Z0-9_]+)/g, 'lg($1)')
    .replace(/\bln\s*\(/g, 'log(')
    .replace(/\blg\s*\(/g, 'log10(')
    .replace(/\barcsin\s*\(/g, 'asin(')
    .replace(/\barccos\s*\(/g, 'acos(')
    .replace(/\barctan\s*\(/g, 'atan(');

  return insertImplicitMultiplication(s, knownParamNames);
}

export function tokenizeMathExpr(expr) {
  const tokens = [];
  let i = 0;
  const n = expr.length;
  while (i < n) {
    const ch = expr[i];
    if (/\s/.test(ch)) {
      i++;
      continue;
    }
    if (/[0-9.]/.test(ch)) {
      let start = i;
      let hasDot = ch === '.';
      i++;
      while (i < n && (/[0-9]/.test(expr[i]) || (!hasDot && expr[i] === '.'))) {
        if (expr[i] === '.') hasDot = true;
        i++;
      }
      tokens.push({ type: 'NUMBER', value: expr.slice(start, i) });
      continue;
    }
    if (/[a-zA-Z_]/.test(ch)) {
      let start = i;
      i++;
      while (i < n && /[a-zA-Z0-9_]/.test(expr[i])) i++;
      tokens.push({ type: 'IDENT', value: expr.slice(start, i) });
      continue;
    }
    if (ch === '(') {
      tokens.push({ type: 'LPAREN', value: '(' });
      i++;
      continue;
    }
    if (ch === ')') {
      tokens.push({ type: 'RPAREN', value: ')' });
      i++;
      continue;
    }
    if (ch === ',') {
      tokens.push({ type: 'COMMA', value: ',' });
      i++;
      continue;
    }
    if ('+-*/^'.includes(ch)) {
      tokens.push({ type: 'OP', value: ch });
      i++;
      continue;
    }
    i++;
  }
  return tokens;
}

export function insertImplicitMultiplication(expr, knownParamNames = []) {
  const rawTokens = tokenizeMathExpr(expr);
  if (rawTokens.length === 0) return expr;

  const paramSet = new Set(knownParamNames.filter(Boolean));
  const expanded = [];
  for (const tok of rawTokens) {
    if (
      tok.type === 'IDENT' &&
      !MATH_FUNCS.has(tok.value) &&
      tok.value !== 'pi' &&
      tok.value !== 'PI' &&
      !paramSet.has(tok.value) &&
      tok.value.length === 2 &&
      tok.value[1] === 'x' &&
      (paramSet.has(tok.value[0]) || /^[abckmnpqrtA]$/.test(tok.value[0]))
    ) {
      expanded.push({ type: 'IDENT', value: tok.value[0] });
      expanded.push({ type: 'OP', value: '*' });
      expanded.push({ type: 'IDENT', value: 'x' });
    } else {
      expanded.push(tok);
    }
  }

  const out = [];
  for (let i = 0; i < expanded.length; i++) {
    const cur = expanded[i];
    if (i > 0) {
      const prev = expanded[i - 1];
      const prevIsVal =
        prev.type === 'NUMBER' ||
        prev.type === 'RPAREN' ||
        (prev.type === 'IDENT' && !MATH_FUNCS.has(prev.value));
      const curStartsVal =
        cur.type === 'IDENT' ||
        cur.type === 'LPAREN' ||
        cur.type === 'NUMBER';
      if (prevIsVal && curStartsVal) {
        out.push('*');
      }
    }
    out.push(cur.value);
  }
  return out.join(' ').replace(/\s*\(\s*/g, '(').replace(/\s*\)\s*/g, ')').replace(/\s*,\s*/g, ', ').replace(/\s*\^\s*/g, '^');
}

// ---------- 安全纯 JS AST 表达式求值器（零 eval / 零 Function） ----------

const AST_CACHE = new Map();

export function compileSafeExpr(exprStr) {
  const cleaned = sanitizePlotExpression(exprStr);
  if (!cleaned) return null;
  if (AST_CACHE.has(cleaned)) return AST_CACHE.get(cleaned);

  const tokens = tokenizeMathExpr(cleaned);
  let pos = 0;
  const peek = () => tokens[pos] || null;
  const consume = () => tokens[pos++] || null;

  function parseAdd() {
    let left = parseMul();
    while (peek() && peek().type === 'OP' && (peek().value === '+' || peek().value === '-')) {
      const op = consume().value;
      const right = parseMul();
      left = { type: 'bin', op, left, right };
    }
    return left;
  }

  function parseMul() {
    let left = parseUnary();
    while (peek() && peek().type === 'OP' && (peek().value === '*' || peek().value === '/')) {
      const op = consume().value;
      const right = parseUnary();
      left = { type: 'bin', op, left, right };
    }
    return left;
  }

  function parseUnary() {
    if (peek() && peek().type === 'OP' && (peek().value === '+' || peek().value === '-')) {
      const op = consume().value;
      const arg = parseUnary();
      return op === '-' ? { type: 'neg', arg } : arg;
    }
    return parsePow();
  }

  function parsePow() {
    let base = parsePrimary();
    if (peek() && peek().type === 'OP' && peek().value === '^') {
      consume();
      const exp = parseUnary();
      return { type: 'bin', op: '^', left: base, right: exp };
    }
    return base;
  }

  function parsePrimary() {
    const tok = peek();
    if (!tok) return { type: 'num', value: NaN };
    if (tok.type === 'NUMBER') {
      consume();
      return { type: 'num', value: Number(tok.value) };
    }
    if (tok.type === 'IDENT') {
      consume();
      if (peek() && peek().type === 'LPAREN') {
        consume();
        const args = [];
        if (peek() && peek().type !== 'RPAREN') {
          args.push(parseAdd());
          while (peek() && peek().type === 'COMMA') {
            consume();
            args.push(parseAdd());
          }
        }
        if (peek() && peek().type === 'RPAREN') consume();
        return { type: 'call', name: tok.value, args };
      }
      return { type: 'var', name: tok.value };
    }
    if (tok.type === 'LPAREN') {
      consume();
      const node = parseAdd();
      if (peek() && peek().type === 'RPAREN') consume();
      return node;
    }
    consume();
    return { type: 'num', value: NaN };
  }

  const ast = parseAdd();
  if (AST_CACHE.size > 280) AST_CACHE.clear();
  AST_CACHE.set(cleaned, ast);
  return ast;
}

function evalAstNode(node, scope) {
  if (!node) return NaN;
  switch (node.type) {
    case 'num':
      return node.value;
    case 'var': {
      if (Object.prototype.hasOwnProperty.call(scope, node.name)) return Number(scope[node.name]);
      if (node.name === 'pi' || node.name === 'PI') return Math.PI;
      if (node.name === 'e' || node.name === 'E') return Math.E;
      return NaN;
    }
    case 'neg':
      return -evalAstNode(node.arg, scope);
    case 'bin': {
      const a = evalAstNode(node.left, scope);
      const b = evalAstNode(node.right, scope);
      if (node.op === '+') return a + b;
      if (node.op === '-') return a - b;
      if (node.op === '*') return a * b;
      if (node.op === '/') return b === 0 ? NaN : a / b;
      if (node.op === '^') return Math.pow(a, b);
      return NaN;
    }
    case 'call': {
      const a0 = evalAstNode(node.args[0], scope);
      const a1 = node.args.length > 1 ? evalAstNode(node.args[1], scope) : NaN;
      switch (node.name) {
        case 'sin': return Math.sin(a0);
        case 'cos': return Math.cos(a0);
        case 'tan': return Math.tan(a0);
        case 'asin': return Math.asin(a0);
        case 'acos': return Math.acos(a0);
        case 'atan': return Math.atan(a0);
        case 'sinh': return Math.sinh(a0);
        case 'cosh': return Math.cosh(a0);
        case 'tanh': return Math.tanh(a0);
        case 'sec': return 1 / Math.cos(a0);
        case 'csc': return 1 / Math.sin(a0);
        case 'cot': return 1 / Math.tan(a0);
        case 'log':
        case 'ln': return a0 > 0 ? Math.log(a0) : NaN;
        case 'log10':
        case 'lg': return a0 > 0 ? Math.log10(a0) : NaN;
        case 'log2': return a0 > 0 ? Math.log2(a0) : NaN;
        case 'exp': return Math.exp(a0);
        case 'sqrt': return a0 >= 0 ? Math.sqrt(a0) : NaN;
        case 'nthRoot': return Number.isFinite(a1) && a1 !== 0 ? Math.sign(a0) * Math.pow(Math.abs(a0), 1 / a1) : NaN;
        case 'abs': return Math.abs(a0);
        case 'ceil': return Math.ceil(a0);
        case 'floor': return Math.floor(a0);
        case 'round': return Math.round(a0);
        case 'sign': return Math.sign(a0);
        case 'pow': return Math.pow(a0, a1);
        case 'min': return Math.min(a0, a1);
        case 'max': return Math.max(a0, a1);
        case 'rad': return (a0 * Math.PI) / 180;
        case 'deg': return (a0 * 180) / Math.PI;
        default: return NaN;
      }
    }
    default:
      return NaN;
  }
}

export function evalSafeExpr(exprStr, scope = {}) {
  const ast = compileSafeExpr(exprStr);
  if (!ast) return NaN;
  return evalAstNode(ast, scope);
}

export function evalTemplateString(template, scope = {}, precision = 1, { unicodeMinus = false } = {}) {
  const raw = String(template ?? '');
  const fmt = unicodeMinus ? formatNumUnicode : formatNumClean;
  if (!raw.includes('{{')) {
    const val = evalSafeExpr(raw, scope);
    return Number.isFinite(val) ? fmt(val, precision) : raw;
  }
  return raw.replace(/\{\{([^}]+)\}\}/g, (_, inner) => {
    const val = evalSafeExpr(inner, scope);
    return Number.isFinite(val) ? fmt(val, precision) : inner;
  });
}

// ---------- 参数规范化、可读值域归整与 7 大初高中函数族智能自动补参器 ----------

function clampParam(p, usedNames) {
  const { name, label } = sanitizeParamName(p.name || p.id, usedNames);
  const rawMin = Number(p.min);
  const rawMax = Number(p.max);
  let min = Number.isFinite(rawMin) ? rawMin : -5;
  let max = Number.isFinite(rawMax) ? rawMax : 5;
  if (min >= max) {
    min = -5;
    max = 5;
  }
  let val = Number(p.value ?? p.defaultValue ?? 1);
  if (!Number.isFinite(val)) val = 0;
  if (val < min) min = Math.floor(val - Math.abs(val) * 0.5 - 2);
  if (val > max) max = Math.ceil(val + Math.abs(val) * 0.5 + 2);
  const span = max - min;
  const rawStep = Number(p.step);
  const step = Number.isFinite(rawStep) && rawStep > 0 && rawStep <= span
    ? rawStep
    : (span >= 40 ? 1 : span >= 12 ? 0.5 : 0.1);
  const defVal = Number.isFinite(Number(p.defaultValue)) ? Number(p.defaultValue) : val;
  return {
    id: String(p.id || name),
    name,
    label: String(p.label || label),
    value: val,
    defaultValue: defVal,
    min,
    max,
    step,
    unit: p.unit ? String(p.unit) : null,
    description: p.description ? String(p.description) : null,
  };
}

export function normalizeParameters(rawParams) {
  if (!Array.isArray(rawParams) || rawParams.length === 0) return [];
  const used = new Set();
  return rawParams.slice(0, 4).map((p) => clampParam(p || {}, used));
}

function makeRangeAround(val, minSpan = 4, step = 0.25) {
  const v = Number.isFinite(val) ? Number(val.toFixed(3)) : 0;
  const min = Math.min(-minSpan, Math.floor(v - minSpan));
  const max = Math.max(minSpan, Math.ceil(v + minSpan));
  return { value: v, defaultValue: v, min, max, step };
}

function verifyEquivalence5Points(origFn, paramFn, defaultScope, xDomain) {
  const [x0, x1] = Array.isArray(xDomain) && xDomain.length === 2 ? xDomain : [-5, 5];
  const probes = [
    x0 + (x1 - x0) * 0.17,
    x0 + (x1 - x0) * 0.34,
    x0 + (x1 - x0) * 0.53,
    x0 + (x1 - x0) * 0.71,
    x0 + (x1 - x0) * 0.86,
    1.23, 2.37, 0.61, 3.17, -1.43,
  ];
  let checked = 0;
  for (const x of probes) {
    const a = evalSafeExpr(origFn, { x });
    const b = evalSafeExpr(paramFn, { ...defaultScope, x });
    if (Number.isFinite(a) && Number.isFinite(b) && Math.abs(a) < 1e6) {
      if (Math.abs(a - b) > 1e-4 * Math.max(1, Math.abs(a))) return false;
      checked++;
      if (checked >= 5) return true;
    }
  }
  return checked >= 3;
}

function replaceVarXWithShift(expr, shiftStr = '(x - h)') {
  const tokens = tokenizeMathExpr(expr);
  return tokens
    .map((t) => (t.type === 'IDENT' && t.value === 'x' ? shiftStr : t.value))
    .join(' ')
    .replace(/\s*\(\s*/g, '(')
    .replace(/\s*\)\s*/g, ')')
    .replace(/\s*\^\s*/g, '^');
}

function detectFunctionFamilyAndParams(cleanFn) {
  // 1. 有限差分探测多项式族（一次、二次顶点式/一般式、三次）
  const xs = [-2, -1, 0, 1, 2];
  const ys = xs.map((x) => evalSafeExpr(cleanFn, { x }));
  const allFinite = ys.every((y) => Number.isFinite(y));
  const hasTranscendental = /\b(sin|cos|tan|log|log10|log2|exp|sqrt|abs)\b/.test(cleanFn) || cleanFn.includes('/');

  if (allFinite && !hasTranscendental) {
    const d1 = [ys[1] - ys[0], ys[2] - ys[1], ys[3] - ys[2], ys[4] - ys[3]];
    const d2 = [d1[1] - d1[0], d1[2] - d1[1], d1[3] - d1[2]];
    const d3 = [d2[1] - d2[0], d2[2] - d2[1]];
    const d4 = d3[1] - d3[0];

    if (Math.abs(d4) < 1e-6) {
      const a3 = d3[0] / 6;
      const c0 = ys[2];
      const a1 = (ys[3] - ys[1]) / 2 - a3;
      const a2Exact = (ys[3] + ys[1]) / 2 - c0;

      if (Math.abs(a3) < 1e-6 && Math.abs(a2Exact) < 1e-6 && Math.abs(a1) > 1e-6) {
        const k = Number(a1.toFixed(4));
        const b = Number(c0.toFixed(4));
        return {
          family: 'linear',
          parametricFn: 'k * x + b',
          parameters: [
            { name: 'k', label: 'k', description: '斜率', ...makeRangeAround(k, 4, 0.25) },
            { name: 'b', label: 'b', description: '截距', ...makeRangeAround(b, 5, 0.5) },
          ],
        };
      }

      if (Math.abs(a3) < 1e-6 && Math.abs(a2Exact) > 1e-6) {
        const a = Number(a2Exact.toFixed(4));
        const b = Number(a1.toFixed(4));
        const c = Number(c0.toFixed(4));
        const useVertex = Math.abs(b) < 1e-5 || /\(x\s*[+-]/.test(cleanFn);
        if (useVertex) {
          const h = Number((-b / (2 * a)).toFixed(4));
          const k = Number((c - (b * b) / (4 * a)).toFixed(4));
          return {
            family: 'quadratic-vertex',
            parametricFn: 'a * (x - h)^2 + k',
            parameters: [
              { name: 'a', label: 'a', description: '开口', ...makeRangeAround(a, 3, 0.25) },
              { name: 'h', label: 'h', description: '平移', ...makeRangeAround(h, 4, 0.5) },
              { name: 'k', label: 'k', description: '上下', ...makeRangeAround(k, 4, 0.5) },
            ],
          };
        }
        return {
          family: 'quadratic',
          parametricFn: 'a * x^2 + b * x + c',
          parameters: [
            { name: 'a', label: 'a', description: '开口', ...makeRangeAround(a, 3, 0.25) },
            { name: 'b', label: 'b', description: '一次项', ...makeRangeAround(b, 5, 0.5) },
            { name: 'c', label: 'c', description: '截距', ...makeRangeAround(c, 5, 0.5) },
          ],
        };
      }

      if (Math.abs(a3) > 1e-6) {
        const a = Number(a3.toFixed(4));
        const b = Number(a2Exact.toFixed(4));
        const c = Number(a1.toFixed(4));
        const d = Number(c0.toFixed(4));
        if (Math.abs(b) < 1e-5 && Math.abs(d) < 1e-5) {
          return {
            family: 'cubic-odd',
            parametricFn: 'a * x^3 + c * x',
            parameters: [
              { name: 'a', label: 'a', description: '三次系数', value: a, defaultValue: a, min: -2, max: 2, step: 0.1 },
              { name: 'c', label: 'c', description: '一次系数', ...makeRangeAround(c, 3, 0.25) },
            ],
          };
        }
        return {
          family: 'cubic',
          parametricFn: `a * x^3 + b * x^2 + c * x + (${d})`,
          parameters: [
            { name: 'a', label: 'a', description: '三次项', value: a, defaultValue: a, min: -2, max: 2, step: 0.1 },
            { name: 'b', label: 'b', description: '二次项', ...makeRangeAround(b, 3, 0.25) },
            { name: 'c', label: 'c', description: '一次项', ...makeRangeAround(c, 3, 0.25) },
          ],
        };
      }
    }
  }

  // 2. 反比例 / 分式平移：k / (x - h) + c
  if (/\/\s*(\(?\s*x)/.test(cleanFn)) {
    const hMatch = cleanFn.match(/\/\s*\(\s*x\s*([+-])\s*([0-9.]+)\s*\)/);
    const h = hMatch ? (hMatch[1] === '-' ? Number(hMatch[2]) : -Number(hMatch[2])) : 0;
    const f1 = evalSafeExpr(cleanFn, { x: h + 1 });
    const f2 = evalSafeExpr(cleanFn, { x: h + 2 });
    if (Number.isFinite(f1) && Number.isFinite(f2)) {
      const k = Number((2 * (f1 - f2)).toFixed(4));
      const c = Number((2 * f2 - f1).toFixed(4));
      if (Math.abs(k) > 1e-6) {
        return {
          family: 'reciprocal',
          parametricFn: 'k / (x - h) + c',
          parameters: [
            { name: 'k', label: 'k', description: '比例', ...makeRangeAround(k, 4, 0.25) },
            { name: 'h', label: 'h', description: '水平', ...makeRangeAround(h, 4, 0.5) },
            { name: 'c', label: 'c', description: '竖直', ...makeRangeAround(c, 4, 0.5) },
          ],
        };
      }
    }
  }

  // 3. 三角函数：A * sin/cos/tan(omega * x + phi) + k
  const trigMatch = cleanFn.match(/\b(sin|cos|tan)\s*\(([^()]+)\)/);
  if (trigMatch) {
    const fnName = trigMatch[1];
    const inner = trigMatch[2];
    const i0 = evalSafeExpr(inner, { x: 0 });
    const i1 = evalSafeExpr(inner, { x: 1 });
    const omega = Number.isFinite(i1 - i0) && Math.abs(i1 - i0) > 1e-5 ? Number((i1 - i0).toFixed(4)) : 1;
    const phi = Number.isFinite(i0) ? Number(i0.toFixed(4)) : 0;
    const xA = fnName === 'cos' ? (-phi / omega) : ((Math.PI / 2 - phi) / omega);
    const xB = fnName === 'cos' ? ((Math.PI / 2 - phi) / omega) : (-phi / omega);
    const yA = evalSafeExpr(cleanFn, { x: xA });
    const yB = evalSafeExpr(cleanFn, { x: xB });
    const k = Number.isFinite(yB) ? Number(yB.toFixed(4)) : 0;
    const A = fnName === 'tan'
      ? Number(((evalSafeExpr(cleanFn, { x: (Math.PI / 4 - phi) / omega }) - k) || 1).toFixed(4))
      : Number((Number.isFinite(yA - k) && Math.abs(yA - k) > 1e-5 ? (yA - k) : 1).toFixed(4));
    return {
      family: 'trig',
      trigFn: fnName,
      parametricFn: `A * ${fnName}(omega * x + phi) + k`,
      parameters: [
        { name: 'A', label: 'A', description: '振幅', ...makeRangeAround(A, 3, 0.25) },
        { name: 'omega', label: '\\omega', description: '角频率', value: omega, defaultValue: omega, min: 0.25, max: Math.max(4, Math.ceil(omega + 2)), step: 0.25 },
        { name: 'phi', label: '\\varphi', description: '初相', value: phi, defaultValue: phi, min: -3.14, max: 3.14, step: 0.15 },
        { name: 'k', label: 'k', description: '偏置', ...makeRangeAround(k, 3, 0.25) },
      ],
    };
  }

  // 4. 指数函数：exp(b*x) 或 base^x 或 e^x
  if (/\bexp\s*\(/.test(cleanFn) || /\b(?:e|\d+(?:\.\d+)?)\s*\^\s*\(?[^)]*x/.test(cleanFn)) {
    const baseMatch = cleanFn.match(/\b(\d+(?:\.\d+)?)\s*\^/);
    if (baseMatch && Number(baseMatch[1]) > 0 && Number(baseMatch[1]) !== 1) {
      const b = Number(baseMatch[1]);
      const y0 = evalSafeExpr(cleanFn, { x: 0 });
      const y1 = evalSafeExpr(cleanFn, { x: 1 });
      const a = Number(((y1 - y0) / (b - 1)).toFixed(4)) || 1;
      const k = Number((y0 - a).toFixed(4)) || 0;
      return {
        family: 'exponential-base',
        expBase: b,
        parametricFn: `a * (${b})^(x - h) + k`,
        parameters: [
          { name: 'a', label: 'a', description: '系数', ...makeRangeAround(a, 3, 0.25) },
          { name: 'h', label: 'h', description: '平移', value: 0, defaultValue: 0, min: -4, max: 4, step: 0.25 },
          { name: 'k', label: 'k', description: '渐近线', ...makeRangeAround(k, 4, 0.5) },
        ],
      };
    }
    const y0 = evalSafeExpr(cleanFn, { x: 0 });
    const y1 = evalSafeExpr(cleanFn, { x: 1 });
    const a = Number.isFinite(y1 - y0) ? Number(((y1 - y0) / (Math.E - 1)).toFixed(4)) : 1;
    const k = Number.isFinite(y0 - a) ? Number((y0 - a).toFixed(4)) : 0;
    return {
      family: 'exponential',
      parametricFn: 'a * exp(b * x) + k',
      parameters: [
        { name: 'a', label: 'a', description: '系数', ...makeRangeAround(a || 1, 3, 0.25) },
        { name: 'b', label: 'b', description: '增速', value: 1, defaultValue: 1, min: -3, max: 3, step: 0.25 },
        { name: 'k', label: 'k', description: '渐近线', ...makeRangeAround(k, 4, 0.5) },
      ],
    };
  }

  // 5. 对数函数：log / log10 / log2
  const logMatch = cleanFn.match(/\b(log10|log2|log)\s*\(/);
  if (logMatch) {
    const logFn = logMatch[1];
    const y1 = evalSafeExpr(cleanFn, { x: 1 });
    const y2 = evalSafeExpr(cleanFn, { x: 2 });
    const unitDelta = logFn === 'log10' ? Math.log10(2) : logFn === 'log2' ? 1 : Math.log(2);
    const a = Number.isFinite(y2 - y1) ? Number(((y2 - y1) / unitDelta).toFixed(4)) : 1;
    const k = Number.isFinite(y1) ? Number(y1.toFixed(4)) : 0;
    return {
      family: 'logarithmic',
      logFn,
      parametricFn: `a * ${logFn}(x - h) + k`,
      parameters: [
        { name: 'a', label: 'a', description: '伸缩', ...makeRangeAround(a || 1, 3, 0.25) },
        { name: 'h', label: 'h', description: '渐近线', value: 0, defaultValue: 0, min: -4, max: 4, step: 0.25 },
        { name: 'k', label: 'k', description: '上下', ...makeRangeAround(k, 4, 0.5) },
      ],
    };
  }

  // 6. 绝对值 / 根式
  if (/\babs\s*\(/.test(cleanFn)) {
    return {
      family: 'abs',
      parametricFn: 'a * abs(x - h) + k',
      parameters: [
        { name: 'a', label: 'a', description: '斜率', value: 1, defaultValue: 1, min: -4, max: 4, step: 0.25 },
        { name: 'h', label: 'h', description: '水平', value: 0, defaultValue: 0, min: -4, max: 4, step: 0.5 },
        { name: 'k', label: 'k', description: '竖直', value: 0, defaultValue: 0, min: -4, max: 4, step: 0.5 },
      ],
    };
  }
  if (/\bsqrt\s*\(/.test(cleanFn)) {
    return {
      family: 'sqrt',
      parametricFn: 'a * sqrt(x - h) + k',
      parameters: [
        { name: 'a', label: 'a', description: '系数', value: 1, defaultValue: 1, min: -4, max: 4, step: 0.25 },
        { name: 'h', label: 'h', description: '起点', value: 0, defaultValue: 0, min: -4, max: 4, step: 0.5 },
        { name: 'k', label: 'k', description: '竖直', value: 0, defaultValue: 0, min: -4, max: 4, step: 0.5 },
      ],
    };
  }

  // 7. 万能平移伸缩兜底
  return {
    family: 'transform',
    parametricFn: `a * (${replaceVarXWithShift(cleanFn, '(x - h)')}) + k`,
    parameters: [
      { name: 'a', label: 'a', description: '伸缩', value: 1, defaultValue: 1, min: -3, max: 3, step: 0.25 },
      { name: 'h', label: 'h', description: '水平', value: 0, defaultValue: 0, min: -4, max: 4, step: 0.5 },
      { name: 'k', label: 'k', description: '竖直', value: 0, defaultValue: 0, min: -4, max: 4, step: 0.5 },
    ],
  };
}

/**
 * 归整可读教学值域：防止多曲线对照图中 e^x 等高速增长曲线把 y 轴拉爆（如 [-10, 500]），
 * 把 ln x / x² / 1/x 压扁成水平线。
 */
export function normalizeReadableDomains(spec) {
  if (!spec || typeof spec !== 'object') return spec;
  let xDom = Array.isArray(spec.xDomain) && spec.xDomain.length === 2
    ? spec.xDomain.map(Number)
    : [-6, 6];
  let yDom = Array.isArray(spec.yDomain) && spec.yDomain.length === 2
    ? spec.yDomain.map(Number)
    : [-6, 6];
  if (!Number.isFinite(xDom[0]) || !Number.isFinite(xDom[1]) || xDom[1] <= xDom[0]) xDom = [-6, 6];
  if (!Number.isFinite(yDom[0]) || !Number.isFinite(yDom[1]) || yDom[1] <= yDom[0]) yDom = [-6, 6];

  const xSpan = xDom[1] - xDom[0];
  const ySpan = yDom[1] - yDom[0];
  const curves = Array.isArray(spec.curves) ? spec.curves : [];

  if (curves.length > 0 && (ySpan > 40 || ySpan > 3.5 * Math.max(1, xSpan) || (curves.length > 1 && xSpan > 24))) {
    // 抽样判断是否为普通初等量级曲线（而非显式大系数应用题）
    const sampleAbsYs = [];
    for (const c of curves) {
      const fn = c.origFn || c.fn;
      if (!fn) continue;
      for (const sx of [-2, -1, 0.5, 1, 2]) {
        const sy = evalSafeExpr(fn, { x: sx });
        if (Number.isFinite(sy) && Math.abs(sy) < 1e4) sampleAbsYs.push(Math.abs(sy));
      }
    }
    sampleAbsYs.sort((a, b) => a - b);
    const medianAbsY = sampleAbsYs.length ? sampleAbsYs[Math.floor(sampleAbsYs.length / 2)] : 0;
    const kpMaxAbsY = (spec.keyPoints || []).reduce((mx, kp) => {
      const y = Math.abs(Number(kp?.y));
      return Number.isFinite(y) && y < 18 ? Math.max(mx, y) : mx;
    }, 0);

    if (medianAbsY <= 12) {
      if (xSpan > 24 || xSpan < 1) xDom = [-6, 6];
      const targetHalfY = Math.max(6, Math.min(10, Math.ceil(Math.max(kpMaxAbsY + 1.5, 6))));
      yDom = [-targetHalfY, targetHalfY];
    }
  }

  spec.xDomain = xDom;
  spec.yDomain = yDom;
  spec.initialXDomain = [...xDom];
  spec.initialYDomain = [...yDom];
  return spec;
}

function parameterizeSingleCurve(curve, idx, xDomain) {
  const defaultColor = curve.color || CURVE_PALETTE[idx % CURVE_PALETTE.length];
  const explicitCurveParams = normalizeParameters(curve.parameters);
  if (explicitCurveParams.length > 0) {
    const pNames = explicitCurveParams.map((p) => p.name);
    const fn = sanitizePlotExpression(curve.parametricFn || curve.fn || '', pNames);
    return {
      ...curve,
      id: curve.id || `c${idx}`,
      color: defaultColor,
      origFn: curve.origFn || fn,
      fn,
      parametricFn: fn,
      parameters: explicitCurveParams,
    };
  }

  const origClean = sanitizePlotExpression(curve.fn || '');
  if (!origClean) {
    return { ...curve, id: curve.id || `c${idx}`, color: defaultColor, parameters: [] };
  }

  // 若表达式含未声明参数自由变量，直接为其补全滑块
  const tokens = tokenizeMathExpr(origClean);
  const freeVars = [];
  for (const t of tokens) {
    if (t.type === 'IDENT' && !RESERVED_IDENTIFIERS.has(t.value) && !freeVars.includes(t.value)) {
      freeVars.push(t.value);
    }
  }
  if (freeVars.length > 0) {
    const used = new Set();
    const params = freeVars.slice(0, 4).map((v) => clampParam({
      name: v,
      label: ASCII_TO_LATEX[v] || v,
      value: 1,
      defaultValue: 1,
      min: -4,
      max: 4,
      step: 0.25,
    }, used));
    const fn = sanitizePlotExpression(curve.fn || '', params.map((p) => p.name));
    return {
      ...curve,
      id: curve.id || `c${idx}`,
      color: defaultColor,
      origFn: origClean,
      fn,
      parametricFn: fn,
      parameters: params,
    };
  }

  // 7 大函数族自动补参 + 5 点数值等价性守卫
  const detected = detectFunctionFamilyAndParams(origClean);
  const normParams = normalizeParameters(detected.parameters);
  const defScope = Object.fromEntries(normParams.map((p) => [p.name, p.defaultValue]));
  let chosenFn = sanitizePlotExpression(detected.parametricFn, normParams.map((p) => p.name));
  let chosenParams = normParams;
  let chosenFamily = detected.family;

  if (!verifyEquivalence5Points(origClean, chosenFn, defScope, xDomain)) {
    chosenFamily = 'transform-safe';
    chosenParams = normalizeParameters([
      { name: 'a', label: 'a', description: '系数', value: 1, defaultValue: 1, min: -3, max: 3, step: 0.25 },
      { name: 'k', label: 'k', description: '平移', value: 0, defaultValue: 0, min: -4, max: 4, step: 0.5 },
    ]);
    chosenFn = sanitizePlotExpression(`a * (${origClean}) + k`, ['a', 'k']);
  }

  return {
    ...curve,
    id: curve.id || `c${idx}`,
    color: defaultColor,
    origFn: origClean,
    fn: chosenFn,
    parametricFn: chosenFn,
    family: chosenFamily,
    trigFn: detected.trigFn || curve.trigFn || null,
    logFn: detected.logFn || curve.logFn || null,
    expBase: detected.expBase || curve.expBase || null,
    parameters: chosenParams,
  };
}

/**
 * 规范化、可读值域归整并智能自动补参（支持单曲线与多曲线全员各自可调参）。
 */
export function autoParameterizePlotSpec(rawSpec) {
  if (!rawSpec || typeof rawSpec !== 'object') return null;
  const spec = JSON.parse(JSON.stringify(rawSpec));
  spec.curves = Array.isArray(spec.curves) ? spec.curves : [];
  spec.keyPoints = Array.isArray(spec.keyPoints) ? spec.keyPoints : [];
  spec.asymptotes = Array.isArray(spec.asymptotes) ? spec.asymptotes : [];
  spec.svgParamBindings = Array.isArray(spec.svgParamBindings) ? spec.svgParamBindings : [];

  normalizeReadableDomains(spec);

  const explicitTopParams = normalizeParameters(spec.parameters);
  if (explicitTopParams.length > 0 && !spec.multiCurveParams) {
    spec.parameters = explicitTopParams;
    const pNames = explicitTopParams.map((p) => p.name);
    spec.curves = spec.curves.map((c, idx) => {
      const fn = sanitizePlotExpression(c.parametricFn || c.fn || '', pNames);
      return {
        ...c,
        id: c.id || `c${idx}`,
        color: c.color || CURVE_PALETTE[idx % CURVE_PALETTE.length],
        fn,
        parametricFn: fn,
        family: c.family || (idx === 0 ? spec.family : null) || null,
        parameters: c.parameters?.length ? normalizeParameters(c.parameters) : (idx === 0 ? explicitTopParams : []),
      };
    });
    spec.autoParameterized = Boolean(spec.autoParameterized);
    return spec;
  }

  if (spec.curves.length === 0) {
    spec.parameters = [];
    return spec;
  }

  // 单曲线或多曲线全员独立自动补参
  spec.curves = spec.curves.map((c, idx) => parameterizeSingleCurve(c, idx, spec.xDomain));
  const first = spec.curves[0];
  spec.family = first.family || spec.family || null;
  spec.trigFn = first.trigFn || spec.trigFn || null;
  spec.logFn = first.logFn || spec.logFn || null;
  spec.expBase = first.expBase || spec.expBase || null;
  spec.parameters = first.parameters || [];
  spec.multiCurveParams = spec.curves.length > 1;
  spec.autoParameterized = true;
  return spec;
}

// ---------- 奇点断枝与定义域智能钳制（彻底消除 1/x 红竖墙与 ln(x) 报错） ----------

export function computeContinuousBranches(curve, scope, xDomain, yDomain) {
  const [xMin, xMax] = xDomain;
  const [yMin, yMax] = yDomain;
  const xSpan = Math.max(0.5, xMax - xMin);
  const ySpan = Math.max(1, yMax - yMin);
  const fn = curve.parametricFn || curve.fn || '';
  if (!fn) return { branches: [], poleAsymptotes: [] };

  const fam = curve.family || '';
  const poleAsymptotes = [];
  let rawIntervals = [[xMin, xMax]];

  // 1. 对数定义域下界：log(x - h) -> [h + 0.002, xMax]
  if (fam === 'logarithmic' || /\b(log|log10|log2)\s*\(/.test(fn)) {
    const h = Number.isFinite(Number(scope.h)) ? Number(scope.h) : 0;
    const lo = Math.max(xMin, h + 0.002);
    if (Math.abs(h) > 1e-6) {
      poleAsymptotes.push({ axis: 'x', value: h, text: `x = ${formatNumUnicode(h)}` });
    }
    rawIntervals = lo < xMax ? [[lo, xMax]] : [];
  } else if (fam === 'sqrt' || /\bsqrt\s*\(/.test(fn)) {
    // 2. 根式定义域下界：sqrt(x - h) -> [h, xMax]
    const h = Number.isFinite(Number(scope.h)) ? Number(scope.h) : 0;
    const lo = Math.max(xMin, h);
    rawIntervals = lo < xMax ? [[lo, xMax]] : [];
  } else if (fam === 'reciprocal' || /\/\s*\(?\s*x/.test(fn)) {
    // 3. 反比例/分式极点：k / (x - h) + c -> 拆为 [xMin, h - eps] 与 [h + eps, xMax]
    const h = Number.isFinite(Number(scope.h)) ? Number(scope.h) : 0;
    const eps = Math.max(xSpan * 0.004, 0.014);
    if (Math.abs(h) > 1e-6) {
      poleAsymptotes.push({ axis: 'x', value: h, text: `x = ${formatNumUnicode(h)}` });
    }
    if (Number.isFinite(Number(scope.c)) && Math.abs(Number(scope.c)) > 1e-6) {
      poleAsymptotes.push({ axis: 'y', value: Number(scope.c), text: `y = ${formatNumUnicode(Number(scope.c))}` });
    }
    rawIntervals = [];
    if (h - eps > xMin) rawIntervals.push([xMin, Math.min(xMax, h - eps)]);
    if (h + eps < xMax) rawIntervals.push([Math.max(xMin, h + eps), xMax]);
  } else if (curve.trigFn === 'tan' || /\btan\s*\(/.test(fn)) {
    // 4. 正切周期极点拆分
    const omega = Number.isFinite(Number(scope.omega)) && Math.abs(Number(scope.omega)) > 1e-5 ? Number(scope.omega) : 1;
    const phi = Number.isFinite(Number(scope.phi)) ? Number(scope.phi) : 0;
    const period = Math.PI / Math.abs(omega);
    const eps = Math.max(xSpan * 0.004, 0.015);
    const mStart = Math.floor((omega * xMin + phi) / Math.PI - 0.5) - 1;
    const mEnd = Math.ceil((omega * xMax + phi) / Math.PI - 0.5) + 1;
    const poles = [];
    for (let m = mStart; m <= mEnd && poles.length < 10; m++) {
      const xp = ((m + 0.5) * Math.PI - phi) / omega;
      if (xp > xMin + eps && xp < xMax - eps) poles.push(xp);
    }
    poles.sort((a, b) => a - b);
    rawIntervals = [];
    let cur = xMin;
    for (const p of poles) {
      if (p - eps > cur) rawIntervals.push([cur, p - eps]);
      cur = p + eps;
    }
    if (cur < xMax) rawIntervals.push([cur, xMax]);
    if (period <= 0) rawIntervals = [[xMin, xMax]];
  }

  // 5. 通用数值跳变奇点守卫（兜底任意未知有理分式如 1/(x^2 - 1) 杜绝跨渐近线竖墙）
  const jumpThreshold = Math.max(4 * ySpan, 24);
  const refined = [];
  const evalScope = { e: Math.E, pi: Math.PI, ...scope };
  for (const [segA, segB] of rawIntervals) {
    if (segB - segA <= 1e-5) continue;
    const samples = 72;
    const dx = (segB - segA) / samples;
    let curStart = null;
    let prevX = segA;
    let prevY = evalSafeExpr(fn, { ...evalScope, x: prevX });
    if (Number.isFinite(prevY)) curStart = prevX;

    for (let i = 1; i <= samples; i++) {
      const x = i === samples ? segB : segA + i * dx;
      const y = evalSafeExpr(fn, { ...evalScope, x });
      const prevFin = Number.isFinite(prevY);
      const curFin = Number.isFinite(y);
      const isPoleJump =
        prevFin && curFin &&
        ((prevY > 0 && y < 0) || (prevY < 0 && y > 0)) &&
        Math.abs(y - prevY) > jumpThreshold;

      if (isPoleJump) {
        if (curStart !== null && prevX > curStart + 1e-4) {
          refined.push([curStart, prevX]);
        }
        curStart = x;
      } else if (prevFin && !curFin) {
        if (curStart !== null && prevX > curStart + 1e-4) {
          refined.push([curStart, prevX]);
        }
        curStart = null;
      } else if (!prevFin && curFin) {
        curStart = x;
      }
      prevX = x;
      prevY = y;
    }
    if (curStart !== null && segB > curStart + 1e-4) {
      refined.push([curStart, segB]);
    }
  }

  return { branches: refined.slice(0, 8), poleAsymptotes };
}

// ---------- 动态规范化 KaTeX 代入公式生成（零 +0、1x、+-3、-0、零原始 ASCII） ----------

function signedTerm(coef, body, isFirst) {
  if (Math.abs(coef) < 1e-6) return '';
  const neg = coef < 0;
  const abs = Math.abs(coef);
  const sign = isFirst ? (neg ? '-' : '') : (neg ? ' - ' : ' + ');
  if (!body) return `${sign}${formatNumClean(abs)}`;
  const coefStr = Math.abs(abs - 1) < 1e-6 ? '' : formatNumClean(abs);
  return `${sign}${coefStr}${body}`;
}

export function formatCurveDynamicLatex(curveOrSpec, values = {}) {
  if (!curveOrSpec) return '';
  const v = (name, fb = 0) => (Number.isFinite(Number(values[name])) ? Number(values[name]) : fb);
  const fam = curveOrSpec.family;

  if (fam === 'linear') {
    const k = v('k', 1);
    const b = v('b', 0);
    let body = signedTerm(k, 'x', true);
    body += signedTerm(b, '', !body);
    return `y = ${body || '0'}`;
  }
  if (fam === 'quadratic') {
    const a = v('a', 1);
    const b = v('b', 0);
    const c = v('c', 0);
    let body = signedTerm(a, 'x^2', true);
    body += signedTerm(b, 'x', !body);
    body += signedTerm(c, '', !body);
    return `y = ${body || '0'}`;
  }
  if (fam === 'quadratic-vertex') {
    const a = v('a', 1);
    const h = v('h', 0);
    const k = v('k', 0);
    const inner = Math.abs(h) < 1e-6
      ? 'x^2'
      : `(x ${h > 0 ? '-' : '+'} ${formatNumClean(Math.abs(h))})^2`;
    let body = signedTerm(a, inner, true);
    body += signedTerm(k, '', !body);
    return `y = ${body || '0'}`;
  }
  if (fam === 'cubic-odd') {
    const a = v('a', 1);
    const c = v('c', 0);
    let body = signedTerm(a, 'x^3', true);
    body += signedTerm(c, 'x', !body);
    return `y = ${body || '0'}`;
  }
  if (fam === 'reciprocal') {
    const k = v('k', 1);
    const h = v('h', 0);
    const c = v('c', 0);
    const den = Math.abs(h) < 1e-6 ? 'x' : `x ${h > 0 ? '-' : '+'} ${formatNumClean(Math.abs(h))}`;
    const frac = k < 0 ? `-\\frac{${formatNumClean(Math.abs(k))}}{${den}}` : `\\frac{${formatNumClean(k)}}{${den}}`;
    const tail = signedTerm(c, '', false);
    return `y = ${frac}${tail}`;
  }
  if (fam === 'trig') {
    const fn = curveOrSpec.trigFn || 'sin';
    const A = v('A', 1);
    const w = v('omega', 1);
    const p = v('phi', 0);
    const k = v('k', 0);
    let arg = signedTerm(w, 'x', true);
    arg += signedTerm(p, '', !arg);
    const body = signedTerm(A, `\\${fn}(${arg || '0'})`, true) + signedTerm(k, '', false);
    return `y = ${body || '0'}`;
  }
  if (fam === 'logarithmic') {
    const fn = curveOrSpec.logFn === 'log10' ? '\\lg' : curveOrSpec.logFn === 'log2' ? '\\log_2' : '\\ln';
    const a = v('a', 1);
    const h = v('h', 0);
    const k = v('k', 0);
    const inner = Math.abs(h) < 1e-6 ? 'x' : `(x ${h > 0 ? '-' : '+'} ${formatNumClean(Math.abs(h))})`;
    const body = signedTerm(a, `${fn}${Math.abs(h) < 1e-6 ? ' x' : inner}`, true) + signedTerm(k, '', false);
    return `y = ${body || '0'}`;
  }
  if (fam === 'exponential') {
    const a = v('a', 1);
    const b = v('b', 1);
    const k = v('k', 0);
    const expPart = Math.abs(b - 1) < 1e-6 ? 'e^x' : `e^{${signedTerm(b, 'x', true)}}`;
    return `y = ${signedTerm(a, expPart, true)}${signedTerm(k, '', false) || ''}`;
  }
  if (fam === 'exponential-base') {
    const base = curveOrSpec.expBase || 2;
    const a = v('a', 1);
    const h = v('h', 0);
    const k = v('k', 0);
    const expStr = Math.abs(h) < 1e-6 ? 'x' : `x ${h > 0 ? '-' : '+'} ${formatNumClean(Math.abs(h))}`;
    return `y = ${signedTerm(a, `${base}^{${expStr}}`, true)}${signedTerm(k, '', false)}`;
  }
  if (fam === 'abs') {
    const a = v('a', 1);
    const h = v('h', 0);
    const k = v('k', 0);
    const inner = Math.abs(h) < 1e-6 ? '|x|' : `|x ${h > 0 ? '-' : '+'} ${formatNumClean(Math.abs(h))}|`;
    return `y = ${signedTerm(a, inner, true)}${signedTerm(k, '', false)}`;
  }
  if (fam === 'sqrt') {
    const a = v('a', 1);
    const h = v('h', 0);
    const k = v('k', 0);
    const inner = Math.abs(h) < 1e-6 ? 'x' : `x ${h > 0 ? '-' : '+'} ${formatNumClean(Math.abs(h))}`;
    return `y = ${signedTerm(a, `\\sqrt{${inner}}`, true)}${signedTerm(k, '', false)}`;
  }

  const params = curveOrSpec.parameters || [];
  if (params.length > 0) {
    return params
      .map((p) => `${p.label || p.name} = ${formatNumClean(v(p.name, p.defaultValue))}${p.unit ? `^{${p.unit === '°' ? '\\circ' : p.unit}}` : ''}`)
      .join(',\\; ');
  }
  return stripOuterMathDelimiters(String(curveOrSpec.label || curveOrSpec.curves?.[0]?.label || ''));
}

// ---------- 数学定界符清洗、SVG Unicode 标注与混排 KaTeX 安全渲染 ----------

const SVG_SUP_MAP = {
  '0': '⁰', '1': '¹', '2': '²', '3': '³', '4': '⁴', '5': '⁵', '6': '⁶', '7': '⁷', '8': '⁸', '9': '⁹',
  '+': '⁺', '-': '⁻', '−': '⁻', '(': '⁽', ')': '⁾', n: 'ⁿ', i: 'ⁱ', x: 'ˣ', y: 'ʸ',
};
const SVG_SUB_MAP = {
  '0': '₀', '1': '₁', '2': '₂', '3': '₃', '4': '₄', '5': '₅', '6': '₆', '7': '₇', '8': '₈', '9': '₉',
  '+': '₊', '-': '₋', '−': '₋', '(': '₍', ')': '₎',
  a: 'ₐ', e: 'ₑ', h: 'ₕ', i: 'ᵢ', j: 'ⱼ', k: 'ₖ', m: 'ₘ', n: 'ₙ', o: 'ₒ', p: 'ₚ', r: 'ᵣ', s: 'ₛ', t: 'ₜ', u: 'ᵤ', v: 'ᵥ', x: 'ₓ',
};
const SVG_COMMON_FRACS = {
  '1/2': '½', '1/3': '⅓', '2/3': '⅔', '1/4': '¼', '3/4': '¾',
  '1/5': '⅕', '2/5': '⅖', '3/5': '⅗', '4/5': '⅘',
  '1/6': '⅙', '5/6': '⅚', '1/8': '⅛', '3/8': '⅜', '5/8': '⅝', '7/8': '⅞',
};

function toUnicodeScript(text, map) {
  const s = String(text || '');
  if (!s) return null;
  let out = '';
  for (const ch of s) {
    if (!(ch in map)) return null;
    out += map[ch];
  }
  return out;
}

/**
 * 严格剥离整串首尾成对数学定界符（$$...$$、$...$、\[...\]、\(...\)），
 * 不破坏形如 "$x=1$ 与 $y=2$" 的多段混排字符串。
 */
export function stripOuterMathDelimiters(raw) {
  let s = String(raw ?? '').trim();
  if (!s) return '';
  for (let pass = 0; pass < 3; pass++) {
    if (s.startsWith('$$') && s.endsWith('$$') && s.length > 4 && !s.slice(2, -2).includes('$$')) {
      s = s.slice(2, -2).trim();
    } else if (s.startsWith('\\[') && s.endsWith('\\]') && s.length > 4 && !s.slice(2, -2).includes('\\]')) {
      s = s.slice(2, -2).trim();
    } else if (s.startsWith('\\(') && s.endsWith('\\)') && s.length > 4 && !s.slice(2, -2).includes('\\)')) {
      s = s.slice(2, -2).trim();
    } else if (s.startsWith('$') && s.endsWith('$') && s.length > 2 && !s.slice(1, -1).includes('$')) {
      s = s.slice(1, -1).trim();
    } else {
      break;
    }
  }
  return s;
}

/**
 * 将 SVG <text>/<tspan> 内的数学标注转为纯洁 Unicode 文本：
 * 彻底剥离 $ / $$ / \( / \) / \[ / \] 与常见 LaTeX 命令，杜绝在 SVG 坐标系或几何图中裸露 $ 或原始 ASCII 公式。
 */
export function formatSVGAnnotationText(raw) {
  let s = String(raw ?? '').trim();
  if (!s) return '';
  // 1. 剥离所有数学定界符
  s = s
    .replace(/\$\$/g, '')
    .replace(/\\\[|\\\]|\\\(|\\\)/g, '')
    .replace(/(?<!\\)\$/g, '');

  // 2. 展开 \text{...} / \mathrm{...} / \operatorname{...}
  for (let i = 0; i < 3; i++) {
    s = s.replace(/\\(?:text|mathrm|mathbf|mathit|operatorname)\{([^{}]*)\}/g, '$1');
  }

  // 3. 分数 \frac / \dfrac / \tfrac -> 常见分数字符或 Unicode 分数斜线 ⁄
  for (let i = 0; i < 3; i++) {
    s = s.replace(/\\(?:d|t)?frac\{([^{}]+)\}\{([^{}]+)\}/g, (_, num, den) => {
      const a = num.trim();
      const b = den.trim();
      const key = `${a}/${b}`;
      if (SVG_COMMON_FRACS[key]) return SVG_COMMON_FRACS[key];
      return `${a}\u2044${b}`;
    });
  }

  // 4. 根号
  s = s
    .replace(/\\sqrt\[3\]\{([^{}]+)\}/g, (_, inner) => (inner.length <= 2 ? `∛${inner}` : `∛(${inner})`))
    .replace(/\\sqrt\{([^{}]+)\}/g, (_, inner) => (inner.length <= 2 ? `√${inner}` : `√(${inner})`));

  // 5. 常见 LaTeX 符号与函数名
  s = s
    .replace(/\\circ\b/g, '°')
    .replace(/\\degree\b/g, '°')
    .replace(/\\pi\b/g, 'π')
    .replace(/\\infty\b/g, '∞')
    .replace(/\\theta\b/g, 'θ')
    .replace(/\\alpha\b/g, 'α')
    .replace(/\\beta\b/g, 'β')
    .replace(/\\gamma\b/g, 'γ')
    .replace(/\\omega\b/g, 'ω')
    .replace(/\\varphi\b|\\phi\b/g, 'φ')
    .replace(/\\Delta\b/g, 'Δ')
    .replace(/\\delta\b/g, 'δ')
    .replace(/\\lambda\b/g, 'λ')
    .replace(/\\leq\b|\\le\b/g, '≤')
    .replace(/\\geq\b|\\ge\b/g, '≥')
    .replace(/\\neq\b|\\ne\b/g, '≠')
    .replace(/\\approx\b/g, '≈')
    .replace(/\\pm\b/g, '±')
    .replace(/\\mp\b/g, '∓')
    .replace(/\\cdot\b/g, '·')
    .replace(/\\times\b/g, '×')
    .replace(/\\div\b/g, '÷')
    .replace(/\\Rightarrow\b|\\implies\b/g, '⇒')
    .replace(/\\Leftrightarrow\b|\\iff\b/g, '⇔')
    .replace(/\\rightarrow\b|\\to\b/g, '→')
    .replace(/\\angle\s*/g, '∠')
    .replace(/\\parallel\b/g, '∥')
    .replace(/\\perp\b/g, '⊥')
    .replace(/\\triangle\s*/g, '△')
    .replace(/\\(sin|cos|tan|cot|sec|csc|ln|log|exp|lim|max|min)\b/g, '$1')
    .replace(/\\(?:left|right|big|Big|bigg|Bigg)\b/g, '')
    .replace(/\\(?:quad|qquad)\b/g, ' ')
    .replace(/\\[,;:! ]/g, ' ');

  // 6. 上下标转 Unicode（兜底 ° 角度写法 ^°）
  s = s
    .replace(/\^\{\s*°\s*\}/g, '°')
    .replace(/\^°/g, '°')
    .replace(/\^\{([^{}]+)\}/g, (m, inner) => toUnicodeScript(inner.trim(), SVG_SUP_MAP) ?? m)
    .replace(/\^(-?\d+|[a-zA-Z])/g, (m, inner) => toUnicodeScript(inner, SVG_SUP_MAP) ?? m)
    .replace(/_\{([^{}]+)\}/g, (m, inner) => toUnicodeScript(inner.trim(), SVG_SUB_MAP) ?? m)
    .replace(/_(\d+|[a-zA-Z])/g, (m, inner) => toUnicodeScript(inner, SVG_SUB_MAP) ?? m);

  // 7. 原始 ASCII 算符与纯数字分数兜底
  s = s
    .replace(/<==>/g, '⇔')
    .replace(/<=/g, '≤')
    .replace(/>=/g, '≥')
    .replace(/!=/g, '≠')
    .replace(/(?<![\w:/])(\d+)\/(\d+)(?![\d/])/g, (_, a, b) => SVG_COMMON_FRACS[`${a}/${b}`] || `${a}\u2044${b}`);

  // 8. 清理残余花括号与转义反斜杠，并将减号/负号统一为 Unicode 减号 −
  s = s
    .replace(/\\-/g, '−')
    .replace(/[{}]/g, '')
    .replace(/\\/g, '')
    .replace(/(^|[(=,\[≤≥≠±+\s])-(?=\s*[\dA-Za-zπ√(])/g, '$1−')
    .replace(/\s+-\s+/g, ' − ')
    .replace(/\s{2,}/g, ' ')
    .trim();

  return s;
}

export function formatDynamicLatex(spec, values = {}, curveIndex = 0) {
  if (!spec) return '';
  if (spec.multiCurveParams && Array.isArray(spec.curves) && spec.curves[curveIndex]) {
    const cVals = values?.__curves?.[curveIndex] || values;
    return formatCurveDynamicLatex(spec.curves[curveIndex], cVals);
  }
  return formatCurveDynamicLatex(spec, values);
}

// ---------- 动态关键点与渐近线实时计算 ----------

export function computeDynamicFeatures(spec, values, xDomain, yDomain, activeCurveIndex = 0) {
  const activeCurve = spec.curves?.[activeCurveIndex] || spec.curves?.[0] || null;
  const activeTarget = spec.multiCurveParams && activeCurve ? activeCurve : spec;
  const scope = { e: Math.E, pi: Math.PI, ...values };
  const pts = [];
  const annos = [];
  const seenKey = new Set();

  const pushPt = (x, y, label, kind = 'point') => {
    if (!Number.isFinite(x) || !Number.isFinite(y)) return;
    if (x < xDomain[0] - 0.5 || x > xDomain[1] + 0.5 || y < yDomain[0] - 0.5 || y > yDomain[1] + 0.5) return;
    const key = `${Math.round(x * 20)}:${Math.round(y * 20)}`;
    if (seenKey.has(key)) return;
    seenKey.add(key);
    pts.push({ x, y, label, kind });
  };

  let hasExplicitDynamic = false;
  if (!spec.multiCurveParams) {
    for (const kp of spec.keyPoints || []) {
      if (kp.xExpr || kp.yExpr) {
        hasExplicitDynamic = true;
        const x = kp.xExpr ? evalSafeExpr(kp.xExpr, scope) : Number(kp.x);
        const y = kp.yExpr ? evalSafeExpr(kp.yExpr, scope) : Number(kp.y);
        const rawPrefix = kp.labelPrefix || kp.label?.replace(/\s*\$?\s*\(.*\)\s*\$?\s*$/, '') || '';
        const prefix = rawPrefix.replace(/\$/g, '').trim();
        const lbl = `${prefix ? `${prefix} ` : ''}(${formatNumUnicode(x)}, ${formatNumUnicode(y)})`;
        pushPt(x, y, lbl, kp.kind || 'point');
      }
    }
  }

  let hasExplicitAsy = false;
  if (!spec.multiCurveParams) {
    for (const asy of spec.asymptotes || []) {
      if (asy.valueExpr) {
        hasExplicitAsy = true;
        const val = evalSafeExpr(asy.valueExpr, scope);
        if (Number.isFinite(val)) {
          const prefix = formatSVGAnnotationText(asy.labelPrefix || (asy.axis === 'x' ? '对称轴' : '渐近线'));
          annos.push({
            axis: asy.axis,
            value: val,
            text: formatSVGAnnotationText(`${prefix} ${asy.axis} = ${formatNumUnicode(val)}`),
          });
        }
      }
    }
  }

  const fam = activeTarget?.family;
  if (!hasExplicitDynamic && fam) {
    const v = (n, fb = 0) => (Number.isFinite(Number(values[n])) ? Number(values[n]) : fb);
    if (fam === 'quadratic' || fam === 'quadratic-vertex') {
      let a; let h; let k; let b; let c;
      if (fam === 'quadratic-vertex') {
        a = v('a', 1);
        h = v('h', 0);
        k = v('k', 0);
        b = -2 * a * h;
        c = a * h * h + k;
      } else {
        a = v('a', 1);
        b = v('b', 0);
        c = v('c', 0);
        h = Math.abs(a) > 1e-6 ? -b / (2 * a) : 0;
        k = Math.abs(a) > 1e-6 ? c - (b * b) / (4 * a) : c;
      }
      if (Math.abs(a) > 1e-6) {
        pushPt(h, k, `顶点 (${formatNumUnicode(h)}, ${formatNumUnicode(k)})`, 'extremum');
        if (!hasExplicitAsy) {
          annos.push({ axis: 'x', value: h, text: `对称轴 x = ${formatNumUnicode(h)}` });
        }
        const disc = b * b - 4 * a * c;
        if (disc >= -1e-6) {
          const sq = Math.sqrt(Math.max(0, disc));
          const r1 = (-b - sq) / (2 * a);
          const r2 = (-b + sq) / (2 * a);
          pushPt(r1, 0, `零点 (${formatNumUnicode(r1)}, 0)`, 'root');
          if (Math.abs(r2 - r1) > 1e-4) {
            pushPt(r2, 0, `零点 (${formatNumUnicode(r2)}, 0)`, 'root');
          }
        }
      }
      pushPt(0, c, `截距 (0, ${formatNumUnicode(c)})`, 'intercept');
    } else if (fam === 'linear') {
      const k = v('k', 1);
      const b = v('b', 0);
      pushPt(0, b, `y 截距 (0, ${formatNumUnicode(b)})`, 'intercept');
      if (Math.abs(k) > 1e-6) pushPt(-b / k, 0, `零点 (${formatNumUnicode(-b / k)}, 0)`, 'root');
    } else if (fam === 'reciprocal') {
      const h = v('h', 0);
      const c = v('c', 0);
      if (!hasExplicitAsy) {
        annos.push({ axis: 'x', value: h, text: `x = ${formatNumUnicode(h)}` });
        annos.push({ axis: 'y', value: c, text: `y = ${formatNumUnicode(c)}` });
      }
      pushPt(h, c, `对称中心 (${formatNumUnicode(h)}, ${formatNumUnicode(c)})`, 'center');
    } else if (fam === 'logarithmic') {
      const h = v('h', 0);
      const k = v('k', 0);
      if (!hasExplicitAsy) annos.push({ axis: 'x', value: h, text: `x = ${formatNumUnicode(h)}` });
      pushPt(h + 1, k, `定点 (${formatNumUnicode(h + 1)}, ${formatNumUnicode(k)})`, 'intercept');
    } else if (fam === 'exponential' || fam === 'exponential-base') {
      const a = v('a', 1);
      const h = v('h', 0);
      const k = v('k', 0);
      if (!hasExplicitAsy) annos.push({ axis: 'y', value: k, text: `y = ${formatNumUnicode(k)}` });
      pushPt(h, a + k, `定点 (${formatNumUnicode(h)}, ${formatNumUnicode(a + k)})`, 'intercept');
    }
  }

  if (pts.length === 0 && activeCurve?.fn) {
    const fn = activeCurve.parametricFn || activeCurve.fn;
    const f = (x) => evalSafeExpr(fn, { ...scope, x });
    const N = 120;
    const dx = (xDomain[1] - xDomain[0]) / N;
    let prevX = xDomain[0];
    let prevY = f(prevX);
    let prevSlope = null;
    for (let i = 1; i <= N && pts.length < 5; i++) {
      const curX = xDomain[0] + i * dx;
      const curY = f(curX);
      if (Number.isFinite(prevY) && Number.isFinite(curY)) {
        if ((prevY > 0 && curY < 0) || (prevY < 0 && curY > 0)) {
          let lo = prevX; let hi = curX; let yLo = prevY;
          for (let b = 0; b < 8; b++) {
            const mid = (lo + hi) * 0.5;
            const yMid = f(mid);
            if (!Number.isFinite(yMid)) break;
            if ((yLo > 0 && yMid > 0) || (yLo < 0 && yMid < 0)) { lo = mid; yLo = yMid; }
            else hi = mid;
          }
          const rx = (lo + hi) * 0.5;
          pushPt(rx, 0, `零点 (${formatNumUnicode(rx)}, 0)`, 'root');
        }
        const slope = (curY - prevY) / dx;
        if (prevSlope !== null && ((prevSlope > 0 && slope < 0) || (prevSlope < 0 && slope > 0))) {
          if (Math.abs(prevY) < 1e4) {
            pushPt(prevX, prevY, `${prevSlope > 0 ? '极大' : '极小'} (${formatNumUnicode(prevX)}, ${formatNumUnicode(prevY)})`, 'extremum');
          }
        }
        prevSlope = slope;
      } else {
        prevSlope = null;
      }
      prevX = curX;
      prevY = curY;
    }
  }

  if (!hasExplicitAsy && annos.length === 0) {
    for (const asy of spec.asymptotes || []) {
      if (asy && (asy.axis === 'x' || asy.axis === 'y') && Number.isFinite(Number(asy.value))) {
        annos.push({
          axis: asy.axis,
          value: Number(asy.value),
          text: formatSVGAnnotationText(asy.label || `${asy.axis} = ${formatNumUnicode(Number(asy.value))}`),
        });
      }
    }
  }

  if (pts.length === 0 && !spec.multiCurveParams && (spec.keyPoints || []).length > 0) {
    const isDefault = (spec.parameters || []).every(
      (p) => Math.abs((values[p.name] ?? p.defaultValue) - p.defaultValue) < 1e-6
    );
    if (isDefault) {
      for (const kp of spec.keyPoints) {
        if (Number.isFinite(Number(kp.x)) && Number.isFinite(Number(kp.y))) {
          pushPt(Number(kp.x), Number(kp.y), kp.label || `(${formatNumUnicode(kp.x)}, ${formatNumUnicode(kp.y)})`, kp.kind);
        }
      }
    }
  }

  return { keyPoints: pts, annotations: annos };
}

// ---------- SVG 参数绑定应用器 ----------

export function applySVGParamBindings(svgEl, bindings, values) {
  if (!svgEl || !Array.isArray(bindings) || bindings.length === 0) return;
  const scope = { e: Math.E, pi: Math.PI, ...values };
  for (const b of bindings) {
    if (!b || !b.targetId || !SVG_ALLOWED_ATTRS.has(b.attribute)) continue;
    const target = svgEl.querySelector(`#${CSS.escape ? CSS.escape(b.targetId) : b.targetId}`);
    if (!target) continue;
    const prec = Number.isFinite(Number(b.precision)) ? Number(b.precision) : 1;
    const evaluated = evalTemplateString(b.expr, scope, prec, { unicodeMinus: b.attribute === 'textContent' });
    if (b.attribute === 'textContent') {
      target.textContent = evaluated;
    } else {
      target.setAttribute(b.attribute, evaluated);
    }
  }
}

// ---------- 60fps 交互式多曲线参数化图表控制器 ----------

function renderMixedMathToElement(el, rawText, formatRichText = null) {
  if (!el) return;
  const text = String(rawText ?? '').trim();
  if (!text) {
    el.innerHTML = '';
    return;
  }
  if (typeof formatRichText === 'function') {
    el.innerHTML = formatRichText(text);
    return;
  }
  el.innerHTML = '';
  const pattern = /(\$\$[\s\S]+?\$\$|\\\[[\s\S]+?\\\]|\\\([\s\S]+?\\\)|\$[^$\n]+?\$)/g;
  const hasKatex = typeof window !== 'undefined' && window.katex && typeof window.katex.render === 'function';
  let lastIdx = 0;
  let match;

  while ((match = pattern.exec(text)) !== null) {
    if (match.index > lastIdx) {
      const plain = formatSVGAnnotationText(text.slice(lastIdx, match.index));
      if (plain) el.appendChild(document.createTextNode(plain));
    }
    const token = match[0];
    const tex = stripOuterMathDelimiters(token);
    const span = document.createElement('span');
    if (tex && hasKatex) {
      try {
        window.katex.render(tex, span, { displayMode: false, throwOnError: false, strict: 'ignore', trust: false });
      } catch (_) {
        span.textContent = formatSVGAnnotationText(tex);
      }
    } else {
      span.textContent = formatSVGAnnotationText(tex);
    }
    el.appendChild(span);
    lastIdx = pattern.lastIndex;
  }

  if (lastIdx < text.length) {
    const tail = formatSVGAnnotationText(text.slice(lastIdx));
    if (tail) el.appendChild(document.createTextNode(tail));
  }
}

function renderInlineLatex(el, latex, formatRichText = null) {
  if (!el) return;
  const raw = String(latex ?? '').trim();
  if (!raw) {
    el.innerHTML = '';
    return;
  }
  const stripped = stripOuterMathDelimiters(raw);
  const hasInnerDelims = /(\$\$[\s\S]+?\$\$|\\\[[\s\S]+?\\\]|\\\([\s\S]+?\\\)|\$[^$\n]+?\$)/.test(stripped);
  const hasCjkWithDelim = /[\u4e00-\u9fff]/.test(raw) && /(\$|\\\(|\\\[)/.test(raw);
  if (hasInnerDelims || hasCjkWithDelim) {
    renderMixedMathToElement(el, raw, formatRichText);
    return;
  }
  const expr = stripped.replace(/(?<!\\)\$/g, '').trim();
  if (!expr) {
    el.innerHTML = '';
    return;
  }
  if (typeof window !== 'undefined' && window.katex && typeof window.katex.render === 'function') {
    try {
      window.katex.render(expr, el, { displayMode: false, throwOnError: false, strict: 'ignore', trust: false });
      return;
    } catch (_) {}
  }
  el.textContent = formatSVGAnnotationText(expr);
}

export function createInteractivePlotController(containerEl, rawPlotSpec, options = {}) {
  const {
    width = 330,
    height = 192,
    theme = 'light',
    locked = true, // 全场景默认锁定（浮卡 & 独立贴页均默认 disableZoom: true，绝不误劫持滚动甩飞坐标轴）
    showInlineControls = false,
    showWatermark = false,
    initialValues = null,
    sanitizeSVG = null,
    formatRichText = null,
    onParamChange = null,
    onSvgUpdated = null,
  } = options;

  const spec = autoParameterizePlotSpec(rawPlotSpec);
  if (!containerEl || !spec) return null;

  const hasCurves = Array.isArray(spec.curves) && spec.curves.length > 0;
  const hasSvg = typeof spec.svgMarkup === 'string' && spec.svgMarkup.trim().length > 0;
  const isMultiCurve = Boolean(spec.multiCurveParams && spec.curves.length > 1);
  const initialXDomain = [...(spec.initialXDomain || spec.xDomain || [-6, 6])];
  const initialYDomain = [...(spec.initialYDomain || spec.yDomain || [-6, 6])];

  // 每条曲线（或共享/SVG 参数）的状态字典
  let activeCurveIndex = isMultiCurve && Number.isInteger(initialValues?.__activeCurveIndex)
    ? Math.max(0, Math.min(spec.curves.length - 1, initialValues.__activeCurveIndex))
    : 0;

  const curveValues = [];
  if (isMultiCurve) {
    spec.curves.forEach((c, idx) => {
      const vals = {};
      const src = initialValues?.__curves?.[idx] || (idx === activeCurveIndex ? initialValues : null);
      for (const p of c.parameters || []) {
        const initV = src && Number.isFinite(Number(src[p.name])) ? Number(src[p.name]) : p.value;
        vals[p.name] = Math.max(p.min, Math.min(p.max, initV));
      }
      curveValues.push(vals);
    });
  } else {
    const vals = {};
    for (const p of spec.parameters || []) {
      const initV = initialValues && Number.isFinite(Number(initialValues[p.name])) ? Number(initialValues[p.name]) : p.value;
      vals[p.name] = Math.max(p.min, Math.min(p.max, initV));
    }
    curveValues.push(vals);
  }

  const getActiveParams = () => (isMultiCurve ? (spec.curves[activeCurveIndex]?.parameters || []) : (spec.parameters || []));
  const getActiveValues = () => curveValues[isMultiCurve ? activeCurveIndex : 0] || {};
  const getCurveValues = (idx) => curveValues[isMultiCurve ? idx : 0] || {};

  let currentWidth = Math.max(180, Math.round(width));
  let currentHeight = Math.max(120, Math.round(height));
  let isLocked = locked !== false; // 默认恒为 true
  let activeParamName = getActiveParams()[0]?.name || null;
  let playing = false;
  let playDir = 1;
  let playRafId = 0;
  let lastPlayTs = 0;
  let destroyed = false;

  containerEl.innerHTML = '';
  const root = document.createElement('div');
  root.className = 'ib-plot-shell';
  containerEl.appendChild(root);

  // ---------- 顶部紧凑彩色图例栏 + 「锁定/自由缩放」+「复位视图」微按钮 ----------
  let legendChipRefs = [];
  let lockBtn = null;
  let resetViewBtn = null;

  if (hasCurves && showInlineControls) {
    const topbar = document.createElement('div');
    topbar.className = 'ib-plot-topbar';

    const legendRow = document.createElement('div');
    legendRow.className = 'ib-curve-legend';
    legendRow.setAttribute('role', 'tablist');
    legendRow.setAttribute('aria-label', '函数曲线图例');

    spec.curves.forEach((c, idx) => {
      const chip = document.createElement('button');
      chip.type = 'button';
      chip.className = `ib-curve-chip ${idx === activeCurveIndex ? 'is-active' : ''}`;
      chip.dataset.curveChip = String(idx);
      chip.style.setProperty('--curve-color', c.color || CURVE_PALETTE[idx % CURVE_PALETTE.length]);
      chip.title = isMultiCurve ? '点击切换下方滑块调节此曲线参数' : '当前曲线';

      const dot = document.createElement('i');
      dot.className = 'ib-curve-chip__dot';
      const lblSpan = document.createElement('span');
      lblSpan.className = 'ib-curve-chip__label';
      renderInlineLatex(lblSpan, formatCurveDynamicLatex(c, getCurveValues(idx)) || c.label || `f_${idx + 1}(x)`, formatRichText);

      chip.appendChild(dot);
      chip.appendChild(lblSpan);
      chip.addEventListener('click', (e) => {
        e.stopPropagation();
        selectCurve(idx);
      });
      legendRow.appendChild(chip);
      legendChipRefs.push({ chip, lblSpan, curve: c, idx });
    });

    const viewActs = document.createElement('div');
    viewActs.className = 'ib-plot-view-acts';

    lockBtn = document.createElement('button');
    lockBtn.type = 'button';
    lockBtn.className = `ib-param-icon-btn ${!isLocked ? 'is-playing' : ''}`;
    lockBtn.dataset.plotLockToggle = '1';
    lockBtn.title = isLocked ? '坐标系已锁定（防滚屏误拖）；点击解锁自由缩放与读点' : '已解锁自由缩放与曲线探针；点击锁回';
    lockBtn.innerHTML = `<svg class="ib-icon ib-icon--xs"><use href="#${isLocked ? 'lock' : 'unlock'}"/></svg>`;
    lockBtn.addEventListener('click', (e) => {
      e.stopPropagation();
      setLocked(!isLocked);
    });

    resetViewBtn = document.createElement('button');
    resetViewBtn.type = 'button';
    resetViewBtn.className = 'ib-param-icon-btn ib-plot-reset-view-btn';
    resetViewBtn.dataset.plotResetView = '1';
    resetViewBtn.title = '复位坐标系视域';
    resetViewBtn.textContent = '复位';
    resetViewBtn.addEventListener('click', (e) => {
      e.stopPropagation();
      resetView();
    });

    viewActs.appendChild(lockBtn);
    viewActs.appendChild(resetViewBtn);
    topbar.appendChild(legendRow);
    topbar.appendChild(viewActs);
    root.appendChild(topbar);
  }

  const stageWrap = document.createElement('div');
  stageWrap.className = 'ib-plot-stage-wrap';
  root.appendChild(stageWrap);

  const stageEl = document.createElement('div');
  stageEl.className = 'ib-plot-stage';
  stageWrap.appendChild(stageEl);

  let watermarkEl = null;
  if (showWatermark && (getActiveParams().length > 0 || hasCurves)) {
    watermarkEl = document.createElement('div');
    watermarkEl.className = 'ib-plot-watermark';
    stageWrap.appendChild(watermarkEl);
  }

  let chartInstance = null;
  let curveSlotGroups = []; // 每条曲线分配固定 2 个或 1 个 datum 分支槽，60fps 原地改 range 绝无红竖墙
  let keyPointDatum = null;
  let svgEl = null;
  let probeGroup = null;
  let probeListenersBound = false;

  const accent = theme === 'dark' ? '#3D8BFF' : '#1E78FF';
  const cyan = theme === 'dark' ? '#2FD0EA' : '#12B8D6';

  function buildScopeForCurve(idx) {
    const sc = { e: Math.E, pi: Math.PI };
    const pList = isMultiCurve ? (spec.curves[idx]?.parameters || []) : (spec.parameters || []);
    const vals = getCurveValues(idx);
    for (const p of pList) {
      sc[p.name] = Number.isFinite(vals[p.name]) ? vals[p.name] : p.defaultValue;
    }
    return sc;
  }

  function applyLockVisualToSvg() {
    if (!stageEl) return;
    const dragRect = stageEl.querySelector('.zoom-and-drag');
    if (dragRect) {
      dragRect.style.pointerEvents = isLocked ? 'none' : 'all';
    }
    if (chartInstance && chartInstance.options) {
      chartInstance.options.disableZoom = isLocked;
    }
    if (lockBtn) {
      lockBtn.classList.toggle('is-playing', !isLocked);
      lockBtn.title = isLocked ? '坐标系已锁定（防滚屏误拖）；点击解锁自由缩放与读点' : '已解锁自由缩放与曲线探针；点击锁回';
      const nextState = String(isLocked);
      if (lockBtn.dataset.lockState !== nextState) {
        lockBtn.dataset.lockState = nextState;
        lockBtn.innerHTML = `<svg class="ib-icon ib-icon--xs"><use href="#${isLocked ? 'lock' : 'unlock'}"/></svg>`;
      }
    }
    if (probeGroup) {
      probeGroup.style.display = 'none';
    }
  }

  function ensureSvgProbe() {
    if (!svgEl || !hasCurves || !chartInstance) return;
    const canvasG = svgEl.querySelector('g.canvas');
    if (!canvasG) return;
    let g = canvasG.querySelector('g.ib-probe');
    if (!g) {
      const NS = 'http://www.w3.org/2000/svg';
      g = document.createElementNS(NS, 'g');
      g.setAttribute('class', 'ib-probe');
      g.style.display = 'none';
      g.style.pointerEvents = 'none';

      const vline = document.createElementNS(NS, 'line');
      vline.setAttribute('class', 'ib-probe-vline');
      vline.setAttribute('stroke', cyan);
      vline.setAttribute('stroke-width', '1');
      vline.setAttribute('stroke-dasharray', '3 3');
      vline.setAttribute('opacity', '0.65');

      const dot = document.createElementNS(NS, 'circle');
      dot.setAttribute('class', 'ib-probe-dot');
      dot.setAttribute('r', '4.2');
      dot.setAttribute('fill', accent);
      dot.setAttribute('stroke', '#FFFFFF');
      dot.setAttribute('stroke-width', '1.8');

      const pill = document.createElementNS(NS, 'rect');
      pill.setAttribute('class', 'ib-probe-pill');
      pill.setAttribute('rx', '6');
      pill.setAttribute('height', '20');
      pill.setAttribute('fill', theme === 'dark' ? 'rgba(28,30,36,0.92)' : 'rgba(255,255,255,0.94)');
      pill.setAttribute('stroke', accent);
      pill.setAttribute('stroke-width', '1');

      const label = document.createElementNS(NS, 'text');
      label.setAttribute('class', 'ib-probe-text');
      label.setAttribute('font-size', '11');
      label.setAttribute('font-weight', '600');
      label.setAttribute('fill', theme === 'dark' ? '#ECEDEF' : '#1C1E22');

      g.appendChild(vline);
      g.appendChild(dot);
      g.appendChild(pill);
      g.appendChild(label);
      canvasG.appendChild(g);
    }
    probeGroup = g;

    if (!probeListenersBound) {
      probeListenersBound = true;
      const updateProbeAtClient = (clientX) => {
        if (isLocked || !chartInstance?.meta?.xScale || !chartInstance?.meta?.yScale || !probeGroup) return;
        const activeCurve = spec.curves?.[activeCurveIndex] || spec.curves?.[0];
        const activeFn = activeCurve?.parametricFn || activeCurve?.fn;
        if (!activeFn) return;
        const rect = svgEl.getBoundingClientRect();
        if (rect.width <= 0) return;
        const mLeft = chartInstance.meta.margin?.left || 0;
        const localX = ((clientX - rect.left) / rect.width) * currentWidth - mLeft;
        const xVal = chartInstance.meta.xScale.invert(localX);
        const yVal = evalSafeExpr(activeFn, { ...buildScopeForCurve(activeCurveIndex), x: xVal });
        if (!Number.isFinite(yVal)) {
          probeGroup.style.display = 'none';
          return;
        }
        const px = chartInstance.meta.xScale(xVal);
        const py = chartInstance.meta.yScale(yVal);
        const innerW = chartInstance.meta.width || currentWidth;
        const innerH = chartInstance.meta.height || currentHeight;
        if (px < 0 || px > innerW || py < 0 || py > innerH) {
          probeGroup.style.display = 'none';
          return;
        }
        probeGroup.style.display = 'block';
        const curveColor = activeCurve.color || accent;
        const vline = probeGroup.querySelector('.ib-probe-vline');
        const dot = probeGroup.querySelector('.ib-probe-dot');
        const pill = probeGroup.querySelector('.ib-probe-pill');
        const label = probeGroup.querySelector('.ib-probe-text');

        dot.setAttribute('fill', curveColor);
        pill.setAttribute('stroke', curveColor);
        vline.setAttribute('x1', px.toFixed(1));
        vline.setAttribute('x2', px.toFixed(1));
        vline.setAttribute('y1', '0');
        vline.setAttribute('y2', innerH.toFixed(1));
        dot.setAttribute('cx', px.toFixed(1));
        dot.setAttribute('cy', py.toFixed(1));

        const txt = `(${formatNumUnicode(xVal)}, ${formatNumUnicode(yVal)})`;
        label.textContent = txt;
        const pillW = Math.max(70, txt.length * 6.8 + 14);
        const pillX = px + pillW + 12 > innerW ? Math.max(4, px - pillW - 8) : px + 8;
        const pillY = py < 28 ? py + 10 : py - 26;
        pill.setAttribute('x', pillX.toFixed(1));
        pill.setAttribute('y', pillY.toFixed(1));
        pill.setAttribute('width', pillW.toFixed(1));
        label.setAttribute('x', (pillX + 7).toFixed(1));
        label.setAttribute('y', (pillY + 13.5).toFixed(1));
      };

      stageEl.addEventListener('pointermove', (e) => updateProbeAtClient(e.clientX));
      stageEl.addEventListener('pointerleave', () => {
        if (probeGroup) probeGroup.style.display = 'none';
      });
    }
  }

  function updateCurveSlotsForDomains(curXDom, curYDom) {
    const extraPoleAnnos = [];
    const xSpan = Math.max(1, curXDom[1] - curXDom[0]);
    const extXDom = [curXDom[0] - xSpan * 0.15, curXDom[1] + xSpan * 0.15];

    for (const grp of curveSlotGroups) {
      const scope = buildScopeForCurve(grp.curveIdx);
      const { branches, poleAsymptotes } = computeContinuousBranches(grp.curve, scope, extXDom, curYDom);
      if (grp.curveIdx === activeCurveIndex) {
        extraPoleAnnos.push(...poleAsymptotes);
      }
      for (let s = 0; s < grp.slots.length; s++) {
        const datum = grp.slots[s];
        if (!datum.scope) datum.scope = {};
        Object.assign(datum.scope, scope);
        if (s < branches.length) {
          datum.range = [branches[s][0], branches[s][1]];
          datum.nSamples = undefined;
          datum.attr = {
            ...(grp.curve.dashed ? { 'stroke-dasharray': '5 4' } : {}),
            'stroke-width': isMultiCurve && grp.curveIdx === activeCurveIndex ? 2.6 : 2.1,
            opacity: isMultiCurve && grp.curveIdx !== activeCurveIndex ? 0.85 : 1,
            visibility: 'visible',
          };
        } else {
          // 空闲分支槽：严格落在 curXDom 与合法分支的交集内（绝不产生 lo > hi 反转区间），并用 visibility:hidden 隐藏
          let safeLo = curXDom[0];
          let safeHi = curXDom[1];
          if (branches.length > 0) {
            safeLo = Math.max(curXDom[0], branches[0][0]);
            safeHi = Math.min(curXDom[1], branches[0][1]);
          }
          if (safeHi <= safeLo + 1e-4) {
            safeLo = curXDom[0];
            safeHi = curXDom[0] + Math.max(1e-3, (curXDom[1] - curXDom[0]) * 0.01);
          } else {
            safeHi = Math.min(safeHi, safeLo + Math.max(1e-3, (safeHi - safeLo) * 0.02));
          }
          datum.range = [safeLo, safeHi];
          datum.nSamples = 4;
          datum.attr = { 'stroke-width': 0, opacity: 0, visibility: 'hidden' };
        }
      }
    }
    return extraPoleAnnos;
  }

  // 初始化图表或参数化 SVG
  if (hasCurves && typeof window !== 'undefined' && typeof window.functionPlot === 'function') {
    const dyn = computeDynamicFeatures(spec, getActiveValues(), spec.xDomain, spec.yDomain, activeCurveIndex);
    const data = [];
    curveSlotGroups = [];

    spec.curves.forEach((c, idx) => {
      if (!c || !c.fn) return;
      const scope = buildScopeForCurve(idx);
      const fn = c.parametricFn || c.fn;
      const needsMultiBranch =
        c.family === 'reciprocal' ||
        c.trigFn === 'tan' ||
        /\/\s*\(?\s*x/.test(fn) ||
        /\btan\s*\(/.test(fn);
      const slotCount = c.trigFn === 'tan' || /\btan\s*\(/.test(fn) ? 6 : needsMultiBranch ? 3 : 2;
      const slots = [];
      for (let s = 0; s < slotCount; s++) {
        // function-plot 内部按 t => t.fn 做 d3 data key；用合法零偏置项确保每条曲线的每个分支槽都有独立 key，绝不互相吞并！
        const slotKeyIdx = idx * 8 + s;
        const uniqueFn = slotKeyIdx === 0 ? fn : `(${fn}) + 0 * ${slotKeyIdx}`;
        const entry = {
          fn: uniqueFn,
          sampler: 'builtIn',
          graphType: 'polyline',
          color: c.color || CURVE_PALETTE[idx % CURVE_PALETTE.length],
          scope: { ...scope },
          attr: c.dashed ? { 'stroke-dasharray': '5 4', 'stroke-width': 1.8 } : { 'stroke-width': 2.2 },
        };
        if (Array.isArray(c.range) && c.range.length === 2 && s === 0) entry.range = [...c.range];
        data.push(entry);
        slots.push(entry);
      }
      curveSlotGroups.push({ curveIdx: idx, curve: c, slots });
    });

    const poleAnnos = updateCurveSlotsForDomains(spec.xDomain, spec.yDomain);

    keyPointDatum = {
      points: dyn.keyPoints.map((p) => [p.x, p.y]),
      fnType: 'points',
      graphType: 'scatter',
      color: cyan,
      attr: { r: 4, 'stroke-width': 2 },
    };
    data.push(keyPointDatum);

    for (const asy of spec.asymptotes || []) {
      if (asy && asy.fn) {
        data.push({
          fn: sanitizePlotExpression(asy.fn, getActiveParams().map((p) => p.name)),
          sampler: 'builtIn',
          graphType: 'polyline',
          color: cyan,
          scope: buildScopeForCurve(0),
          attr: { 'stroke-dasharray': '4 4', 'stroke-width': 1.4 },
        });
      }
    }

    const mergedAnnos = (dyn.annotations.length > 0 ? dyn.annotations : poleAnnos)
      .filter((a) => Math.abs(Number(a?.value) || 0) > 1e-6);
    const annotations = mergedAnnos.map((a) => {
      const cleanText = formatSVGAnnotationText(a.text || `${a.axis} = ${formatNumUnicode(Number(a.value))}`);
      return a.axis === 'x' ? { x: a.value, text: cleanText } : { y: a.value, text: cleanText };
    });

    try {
      chartInstance = window.functionPlot({
        target: stageEl,
        width: currentWidth,
        height: currentHeight,
        grid: true,
        xAxis: { domain: [...spec.xDomain] },
        yAxis: { domain: [...spec.yDomain] },
        annotations,
        data,
        disableZoom: isLocked,
      });
      svgEl = stageEl.querySelector('svg');
      if (svgEl) {
        svgEl.setAttribute('viewBox', `0 0 ${currentWidth} ${currentHeight}`);
        svgEl.style.width = '100%';
        svgEl.style.height = '100%';
        svgEl.style.display = 'block';
      }
      applyLockVisualToSvg();
      ensureSvgProbe();
      if (chartInstance && typeof chartInstance.on === 'function') {
        chartInstance.on('all:zoom', () => {
          if (destroyed || isLocked || !chartInstance?.meta?.xScale || !chartInstance?.meta?.yScale) return;
          const cx = chartInstance.meta.xScale.domain();
          const cy = chartInstance.meta.yScale.domain();
          if (Array.isArray(cx) && Array.isArray(cy)) {
            updateCurveSlotsForDomains(cx, cy);
          }
        });
      }
    } catch (err) {
      stageEl.innerHTML = `<div style="padding:14px;font-size:12px;color:var(--ib-text-tertiary)">函数绘制回退：${String(err?.message || '表达式暂不支持')}</div>`;
    }
  } else if (hasSvg) {
    const clean = typeof sanitizeSVG === 'function' ? sanitizeSVG(spec.svgMarkup) : spec.svgMarkup;
    stageEl.innerHTML = clean || '';
    svgEl = stageEl.querySelector('svg');
    if (svgEl) {
      svgEl.style.width = '100%';
      svgEl.style.height = '100%';
      svgEl.style.display = 'block';
      applySVGParamBindings(svgEl, spec.svgParamBindings, getActiveValues());
    }
  }

  // ---------- 内联紧凑调参区（支持多曲线切换动态重建滑块行，绝不动 <svg>） ----------
  let formulaEl = null;
  let badgesEl = null;
  let playBtn = null;
  let slidersListEl = null;
  const sliderRefs = new Map();

  function buildInlineSliderRows() {
    if (!slidersListEl) return;
    slidersListEl.innerHTML = '';
    sliderRefs.clear();
    const activeParams = getActiveParams();
    const vals = getActiveValues();
    if (!activeParams.some((p) => p.name === activeParamName)) {
      activeParamName = activeParams[0]?.name || null;
    }

    for (const p of activeParams) {
      const row = document.createElement('div');
      row.className = `ib-param-row ${p.name === activeParamName ? 'is-active' : ''}`;
      row.dataset.paramName = p.name;

      const lbl = document.createElement('span');
      lbl.className = 'ib-param-row__label';
      renderInlineLatex(lbl, p.label || p.name, formatRichText);

      const input = document.createElement('input');
      input.type = 'range';
      input.className = 'ib-param-slider';
      input.min = String(p.min);
      input.max = String(p.max);
      input.step = String(p.step);
      input.value = String(vals[p.name] ?? p.defaultValue);
      input.dataset.paramSlider = p.name;

      const valEl = document.createElement('span');
      valEl.className = 'ib-param-row__val ib-num';
      valEl.textContent = `${formatNumUnicode(vals[p.name] ?? p.defaultValue)}${p.unit || ''}`;

      row.addEventListener('click', () => setActiveParam(p.name));
      input.addEventListener('input', (e) => {
        e.stopPropagation();
        if (playing) pause();
        setActiveParam(p.name);
        setParam(p.name, Number(e.target.value));
      });

      row.appendChild(lbl);
      row.appendChild(input);
      row.appendChild(valEl);
      slidersListEl.appendChild(row);
      sliderRefs.set(p.name, { row, input, valEl, meta: p });
    }
  }

  if (showInlineControls && (getActiveParams().length > 0 || (isMultiCurve && spec.curves.some((c) => c.parameters?.length)))) {
    const ctrlWrap = document.createElement('div');
    ctrlWrap.className = 'ib-param-panel';

    const topRow = document.createElement('div');
    topRow.className = 'ib-param-panel__head';

    formulaEl = document.createElement('div');
    formulaEl.className = 'ib-param-formula';
    topRow.appendChild(formulaEl);

    const actions = document.createElement('div');
    actions.className = 'ib-param-actions';

    playBtn = document.createElement('button');
    playBtn.type = 'button';
    playBtn.className = 'ib-param-icon-btn';
    playBtn.dataset.paramPlay = '1';
    playBtn.title = '自动扫参动画（播放 / 暂停）';
    playBtn.innerHTML = '<svg class="ib-icon ib-icon--xs"><use href="#play"/></svg>';
    playBtn.addEventListener('click', (e) => {
      e.stopPropagation();
      togglePlay();
    });

    const resetBtn = document.createElement('button');
    resetBtn.type = 'button';
    resetBtn.className = 'ib-param-icon-btn';
    resetBtn.dataset.paramReset = '1';
    resetBtn.title = '一键重置参数';
    resetBtn.innerHTML = '<svg class="ib-icon ib-icon--xs"><use href="#reset-ccw"/></svg>';
    resetBtn.addEventListener('click', (e) => {
      e.stopPropagation();
      reset();
    });

    actions.appendChild(playBtn);
    actions.appendChild(resetBtn);
    topRow.appendChild(actions);
    ctrlWrap.appendChild(topRow);

    slidersListEl = document.createElement('div');
    slidersListEl.className = 'ib-param-sliders';
    ctrlWrap.appendChild(slidersListEl);
    buildInlineSliderRows();

    if (hasCurves) {
      badgesEl = document.createElement('div');
      badgesEl.className = 'ib-plot-legend ib-param-badges';
      ctrlWrap.appendChild(badgesEl);
    }

    root.appendChild(ctrlWrap);
  }

  function exportValuesSnapshot() {
    if (!isMultiCurve) return { ...getActiveValues() };
    const curvesMap = {};
    curveValues.forEach((cv, i) => { curvesMap[i] = { ...cv }; });
    return {
      ...getActiveValues(),
      __activeCurveIndex: activeCurveIndex,
      __curves: curvesMap,
    };
  }

  function syncFormulaAndBadges(dyn) {
    const activeCurve = spec.curves?.[activeCurveIndex];
    const latex = isMultiCurve && activeCurve
      ? formatCurveDynamicLatex(activeCurve, getActiveValues())
      : formatDynamicLatex(spec, getActiveValues());
    if (formulaEl) renderInlineLatex(formulaEl, latex, formatRichText);
    if (watermarkEl) renderInlineLatex(watermarkEl, latex, formatRichText);

    for (const ref of legendChipRefs) {
      ref.chip.classList.toggle('is-active', ref.idx === activeCurveIndex);
      if (ref.idx === activeCurveIndex) {
        renderInlineLatex(ref.lblSpan, formatCurveDynamicLatex(ref.curve, getCurveValues(ref.idx)) || ref.curve.label, formatRichText);
      }
    }

    const vals = getActiveValues();
    for (const [name, ref] of sliderRefs.entries()) {
      const cur = vals[name];
      if (Number(ref.input.value) !== cur) ref.input.value = String(cur);
      ref.valEl.textContent = `${formatNumUnicode(cur)}${ref.meta.unit || ''}`;
      ref.row.classList.toggle('is-active', name === activeParamName);
    }

    if (badgesEl && dyn) {
      const items = (dyn.keyPoints || []).slice(0, 4);
      badgesEl.innerHTML = '';
      for (const kp of items) {
        const span = document.createElement('span');
        renderMixedMathToElement(span, kp.label || '', formatRichText);
        badgesEl.appendChild(span);
      }
    }
  }

  function redrawInPlace({ notify = true } = {}) {
    if (destroyed) return;
    let dyn = null;

    if (chartInstance && hasCurves) {
      const curXDom = chartInstance.meta?.xScale?.domain?.() || spec.xDomain;
      const curYDom = chartInstance.meta?.yScale?.domain?.() || spec.yDomain;
      const poleAnnos = updateCurveSlotsForDomains(curXDom, curYDom);
      dyn = computeDynamicFeatures(spec, getActiveValues(), curXDom, curYDom, activeCurveIndex);

      if (keyPointDatum) {
        keyPointDatum.points = dyn.keyPoints.map((p) => [p.x, p.y]);
      }
      if (chartInstance.options) {
        const merged = (dyn.annotations.length > 0 ? dyn.annotations : poleAnnos)
          .filter((a) => Math.abs(Number(a?.value) || 0) > 1e-6);
        chartInstance.options.annotations = merged.map((a) => {
          const cleanText = formatSVGAnnotationText(a.text || `${a.axis} = ${formatNumUnicode(Number(a.value))}`);
          return a.axis === 'x' ? { x: a.value, text: cleanText } : { y: a.value, text: cleanText };
        });
      }
      try {
        chartInstance.draw();
        if (typeof chartInstance.buildAnnotations === 'function') {
          chartInstance.buildAnnotations();
        }
      } catch (_) {}
      applyLockVisualToSvg();
      ensureSvgProbe();
    } else if (hasSvg && svgEl) {
      applySVGParamBindings(svgEl, spec.svgParamBindings, getActiveValues());
    }

    syncFormulaAndBadges(dyn);
    if (svgEl && typeof onSvgUpdated === 'function') {
      onSvgUpdated(svgEl);
    }
    if (notify && typeof onParamChange === 'function') {
      onParamChange(exportValuesSnapshot(), spec);
    }
  }

  function selectCurve(idx) {
    if (!isMultiCurve || idx < 0 || idx >= spec.curves.length) return;
    if (playing) pause();
    activeCurveIndex = idx;
    activeParamName = getActiveParams()[0]?.name || null;
    buildInlineSliderRows();
    redrawInPlace({ notify: true });
  }

  function setParam(name, nextVal) {
    const meta = getActiveParams().find((p) => p.name === name);
    if (!meta) return;
    const clamped = Math.max(meta.min, Math.min(meta.max, Number(nextVal)));
    if (!Number.isFinite(clamped)) return;
    getActiveValues()[name] = clamped;
    redrawInPlace({ notify: true });
  }

  function setValues(nextVals, { notify = false } = {}) {
    if (!nextVals || typeof nextVals !== 'object') return;
    if (isMultiCurve && nextVals.__curves && typeof nextVals.__curves === 'object') {
      if (Number.isInteger(nextVals.__activeCurveIndex)) {
        activeCurveIndex = Math.max(0, Math.min(spec.curves.length - 1, nextVals.__activeCurveIndex));
      }
      spec.curves.forEach((c, i) => {
        const src = nextVals.__curves[i];
        if (!src) return;
        for (const p of c.parameters || []) {
          if (Number.isFinite(Number(src[p.name]))) {
            curveValues[i][p.name] = Math.max(p.min, Math.min(p.max, Number(src[p.name])));
          }
        }
      });
      buildInlineSliderRows();
    } else {
      for (const p of getActiveParams()) {
        if (Number.isFinite(Number(nextVals[p.name]))) {
          getActiveValues()[p.name] = Math.max(p.min, Math.min(p.max, Number(nextVals[p.name])));
        }
      }
    }
    redrawInPlace({ notify });
  }

  function setActiveParam(name) {
    if (!getActiveParams().some((p) => p.name === name)) return;
    activeParamName = name;
    for (const [k, ref] of sliderRefs.entries()) {
      ref.row.classList.toggle('is-active', k === activeParamName);
    }
  }

  function reset() {
    pause();
    if (isMultiCurve) {
      spec.curves.forEach((c, i) => {
        for (const p of c.parameters || []) {
          curveValues[i][p.name] = p.defaultValue;
        }
      });
      for (const ref of legendChipRefs) {
        renderInlineLatex(ref.lblSpan, formatCurveDynamicLatex(ref.curve, getCurveValues(ref.idx)) || ref.curve.label, formatRichText);
      }
    } else {
      for (const p of getActiveParams()) {
        getActiveValues()[p.name] = p.defaultValue;
      }
    }
    redrawInPlace({ notify: true });
  }

  function resetView() {
    if (!chartInstance || !hasCurves || destroyed) return;
    chartInstance.options.xAxis = { ...(chartInstance.options.xAxis || {}), domain: [...initialXDomain] };
    chartInstance.options.yAxis = { ...(chartInstance.options.yAxis || {}), domain: [...initialYDomain] };
    if (chartInstance.meta?.zoomBehavior) {
      chartInstance.meta.zoomBehavior.xScale = null;
      chartInstance.meta.zoomBehavior.yScale = null;
    }
    const dragNode = stageEl.querySelector('.zoom-and-drag');
    if (dragNode && dragNode.__zoom) {
      try {
        dragNode.__zoom = Object.assign(Object.create(Object.getPrototypeOf(dragNode.__zoom)), { k: 1, x: 0, y: 0 });
      } catch (_) {
        delete dragNode.__zoom;
      }
    }
    updateCurveSlotsForDomains(initialXDomain, initialYDomain);
    try {
      chartInstance.build();
    } catch (_) {}
    svgEl = stageEl.querySelector('svg');
    if (svgEl) {
      svgEl.setAttribute('viewBox', `0 0 ${currentWidth} ${currentHeight}`);
      svgEl.style.width = '100%';
      svgEl.style.height = '100%';
    }
    applyLockVisualToSvg();
    ensureSvgProbe();
    if (svgEl && typeof onSvgUpdated === 'function') {
      onSvgUpdated(svgEl);
    }
  }

  function updatePlayBtnIcon() {
    if (!playBtn) return;
    playBtn.classList.toggle('is-playing', playing);
    playBtn.innerHTML = playing
      ? '<svg class="ib-icon ib-icon--xs"><use href="#pause"/></svg>'
      : '<svg class="ib-icon ib-icon--xs"><use href="#play"/></svg>';
  }

  function stepAnimation(ts) {
    if (!playing || destroyed || document.visibilityState === 'hidden') {
      pause();
      return;
    }
    if (!lastPlayTs) lastPlayTs = ts;
    const dt = Math.min(0.05, (ts - lastPlayTs) / 1000);
    lastPlayTs = ts;

    const activeParams = getActiveParams();
    const meta = activeParams.find((p) => p.name === activeParamName) || activeParams[0];
    if (!meta) {
      pause();
      return;
    }
    const vals = getActiveValues();
    const span = Math.max(0.001, meta.max - meta.min);
    const speed = span / 3.6;
    let next = (vals[meta.name] ?? meta.defaultValue) + playDir * speed * dt;
    if (next >= meta.max) {
      next = meta.max;
      playDir = -1;
    } else if (next <= meta.min) {
      next = meta.min;
      playDir = 1;
    }
    vals[meta.name] = Math.max(meta.min, Math.min(meta.max, Number(next.toFixed(3))));
    redrawInPlace({ notify: true });
    playRafId = requestAnimationFrame(stepAnimation);
  }

  function play() {
    if (playing || getActiveParams().length === 0 || destroyed) return;
    if (!activeParamName) activeParamName = getActiveParams()[0].name;
    playing = true;
    lastPlayTs = 0;
    updatePlayBtnIcon();
    playRafId = requestAnimationFrame(stepAnimation);
  }

  function pause() {
    if (!playing && !playRafId) return;
    playing = false;
    if (playRafId) {
      cancelAnimationFrame(playRafId);
      playRafId = 0;
    }
    updatePlayBtnIcon();
  }

  function togglePlay() {
    if (playing) pause();
    else play();
    return playing;
  }

  function resize(newW, newH) {
    if (destroyed) return;
    const nw = Math.max(180, Math.round(newW));
    const nh = Math.max(120, Math.round(newH));
    if (Math.abs(nw - currentWidth) < 2 && Math.abs(nh - currentHeight) < 2) return;
    currentWidth = nw;
    currentHeight = nh;

    if (chartInstance && hasCurves) {
      const curX = chartInstance.meta?.xScale?.domain?.() || spec.xDomain;
      const curY = chartInstance.meta?.yScale?.domain?.() || spec.yDomain;
      chartInstance.options.width = currentWidth;
      chartInstance.options.height = currentHeight;
      if (Array.isArray(curX) && curX.length === 2) chartInstance.options.xAxis = { ...(chartInstance.options.xAxis || {}), domain: [...curX] };
      if (Array.isArray(curY) && curY.length === 2) chartInstance.options.yAxis = { ...(chartInstance.options.yAxis || {}), domain: [...curY] };
      updateCurveSlotsForDomains(curX, curY);
      try {
        chartInstance.build();
      } catch (_) {}
      svgEl = stageEl.querySelector('svg');
      if (svgEl) {
        svgEl.setAttribute('viewBox', `0 0 ${currentWidth} ${currentHeight}`);
        svgEl.style.width = '100%';
        svgEl.style.height = '100%';
      }
      applyLockVisualToSvg();
      ensureSvgProbe();
      if (svgEl && typeof onSvgUpdated === 'function') {
        onSvgUpdated(svgEl);
      }
    }
  }

  function setLocked(nextLocked) {
    isLocked = Boolean(nextLocked);
    applyLockVisualToSvg();
  }

  const onVisChange = () => {
    if (document.visibilityState === 'hidden' && playing) pause();
  };
  document.addEventListener('visibilitychange', onVisChange);

  const initDyn = hasCurves ? computeDynamicFeatures(spec, getActiveValues(), spec.xDomain, spec.yDomain, activeCurveIndex) : null;
  syncFormulaAndBadges(initDyn);
  if (svgEl && typeof onSvgUpdated === 'function') {
    onSvgUpdated(svgEl);
  }

  return {
    getValues: exportValuesSnapshot,
    getActiveValues: () => ({ ...getActiveValues() }),
    getActiveParams,
    getActiveCurveIndex: () => activeCurveIndex,
    isMultiCurve: () => isMultiCurve,
    selectCurve,
    setValues,
    setParam,
    setActiveParam,
    getActiveParam: () => activeParamName,
    reset,
    resetView,
    play,
    pause,
    togglePlay,
    isPlaying: () => playing,
    resize,
    setLocked,
    isLocked: () => isLocked,
    getDomains: () => ({
      x: chartInstance?.meta?.xScale?.domain?.() || [...spec.xDomain],
      y: chartInstance?.meta?.yScale?.domain?.() || [...spec.yDomain],
    }),
    getSvgElement: () => svgEl,
    getSpec: () => spec,
    getFormulaLatex: () => formatDynamicLatex(spec, exportValuesSnapshot(), activeCurveIndex),
    destroy() {
      destroyed = true;
      pause();
      document.removeEventListener('visibilitychange', onVisChange);
    },
  };
}
