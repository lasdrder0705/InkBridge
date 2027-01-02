import { transform } from 'sucrase';
import { BUILTIN_RUNTIMES, getBuiltinRuntimeCode } from './runtimes.js';

export const ALLOWED_EXTENSIONS = new Set([
  'html', 'htm', 'css', 'js', 'mjs', 'cjs', 'ts', 'tsx', 'jsx', 'vue', 'json', 'svg'
]);

const CODE_EXTS = new Set(['js', 'mjs', 'cjs', 'ts', 'tsx', 'jsx', 'vue']);
const RESOLVE_EXTS = ['', '.ts', '.tsx', '.js', '.jsx', '.mjs', '.vue', '.json', '.css', '.svg'];

export function normalizeVirtualPath(raw) {
  const clean = String(raw || '').trim().replace(/\\/g, '/').replace(/^\/+/, '').replace(/^\.\//, '');
  if (!clean || clean.length > 160 || clean.includes('\0') || /[\x00-\x1f]/.test(clean)) return '';
  const parts = clean.split('/').filter(Boolean);
  if (!parts.length || parts.some(p => p === '.' || p === '..' || p.startsWith('.'))) return '';
  const joined = parts.join('/');
  if (!/^[a-zA-Z0-9_./-]+$/.test(joined)) return '';
  const ext = joined.includes('.') ? joined.split('.').pop().toLowerCase() : '';
  if (!ALLOWED_EXTENSIONS.has(ext)) return '';
  return joined;
}

export function fileExt(path) {
  const i = String(path || '').lastIndexOf('.');
  return i >= 0 ? path.slice(i + 1).toLowerCase() : '';
}

function resolveRelative(fromFile, spec) {
  const baseParts = String(fromFile || '').split('/').slice(0, -1);
  for (const part of String(spec || '').split('/')) {
    if (!part || part === '.') continue;
    if (part === '..') {
      if (!baseParts.length) return null;
      baseParts.pop();
    } else {
      baseParts.push(part);
    }
  }
  return baseParts.join('/');
}

function simpleHash(text) {
  let h = 2166136261;
  for (let i = 0; i < text.length; i++) {
    h ^= text.charCodeAt(i);
    h = Math.imul(h, 16777619);
  }
  return (h >>> 0).toString(16).padStart(8, '0').slice(0, 8);
}

function escapeCloseScript(text) {
  return String(text || '').replace(/<\/script/gi, m => '<\\/' + m.slice(2));
}

function escapeCloseStyle(text) {
  return String(text || '').replace(/<\/style/gi, m => '<\\/' + m.slice(2));
}

// 安全插入块级内容到指定结束标签前：
// 1. 先以等长空格掩码 HTML 注释、内联 <script> 与 <style> 内容，避免误命中注释或 JS 字符串中的 "</head>"/"</body>"；
// 2. 使用索引切片而非 String.prototype.replace 二参字符串，彻底免疫 $& / $$ / $' / $` 等元字符注入；
// 3. head 匹配首个有效 </head>，body 匹配末个有效 </body>。
function insertBeforeTag(html, tagName, block, fallbackPosition = 'append') {
  const masked = html.replace(
    /<!--[\s\S]*?-->|<(script|style)\b[^>]*>[\s\S]*?<\/\1\s*>/gi,
    m => ' '.repeat(m.length)
  );
  const re = new RegExp(`</${tagName}\\s*>`, 'gi');
  let target = null;
  for (let m; (m = re.exec(masked));) {
    target = m;
    if (tagName === 'head') break;
  }
  if (target) {
    return html.slice(0, target.index) + block + '\n' + html.slice(target.index);
  }
  if (fallbackPosition === 'prepend') {
    // 无显式 head 的课件也要保住开头的 BOM、DOCTYPE 和离线文件编码。
    const prefix = /^(?:\uFEFF)?\s*(?:<!doctype\b[^>]*>\s*)?(?:<html\b[^>]*>\s*)?(?:<head\b[^>]*>\s*)?(?:<meta\b[^>]*>\s*)*/i.exec(html)[0].length;
    return html.slice(0, prefix) + block + '\n' + html.slice(prefix);
  }
  return html + '\n' + block;
}

// 给 <style scoped> 的选择器追加 [data-v-xxxx]，保留 @media / @keyframes 嵌套结构。
function scopeCSS(css, scopeAttr) {
  let out = '';
  let i = 0;
  const n = css.length;
  function rewriteSelectors(selText) {
    return selText.split(',').map(part => {
      const trimmed = part.trim();
      if (!trimmed || trimmed.startsWith('@') || /^(from|to|\d+%)$/.test(trimmed)) return part;
      // 处理 :deep(...)
      if (/:deep\(([^)]+)\)/.test(trimmed)) {
        return trimmed.replace(/:deep\(([^)]+)\)/g, (_m, inner) => `[${scopeAttr}] ${inner}`);
      }
      const pseudoMatch = trimmed.match(/(:{1,2}[a-zA-Z-]+(?:\([^)]*\))?)$/);
      if (pseudoMatch) {
        const head = trimmed.slice(0, trimmed.length - pseudoMatch[0].length);
        return (head || '*') + `[${scopeAttr}]` + pseudoMatch[0];
      }
      return `${trimmed}[${scopeAttr}]`;
    }).join(', ');
  }
  while (i < n) {
    // 跳过注释
    if (css[i] === '/' && css[i + 1] === '*') {
      const end = css.indexOf('*/', i + 2);
      if (end < 0) { out += css.slice(i); break; }
      out += css.slice(i, end + 2);
      i = end + 2;
      continue;
    }
    const brace = css.indexOf('{', i);
    const semi = css.indexOf(';', i);
    if (brace < 0) { out += css.slice(i); break; }
    if (semi >= 0 && semi < brace) {
      out += css.slice(i, semi + 1);
      i = semi + 1;
      continue;
    }
    const prelude = css.slice(i, brace);
    const trimmed = prelude.trim();
    // 找匹配大括号
    let depth = 1, pos = brace + 1, quote = '';
    for (; pos < n && depth > 0; pos++) {
      const ch = css[pos];
      if (quote) {
        if (ch === '\\') pos++;
        else if (ch === quote) quote = '';
      } else if (ch === '"' || ch === "'") quote = ch;
      else if (ch === '{') depth++;
      else if (ch === '}') depth--;
    }
    const inner = css.slice(brace + 1, pos - 1);
    if (/^@(?:media|supports|container|layer)\b/i.test(trimmed)) {
      out += prelude + '{' + scopeCSS(inner, scopeAttr) + '}';
    } else if (/^@/.test(trimmed)) {
      out += prelude + '{' + inner + '}';
    } else {
      out += rewriteSelectors(prelude) + '{' + inner + '}';
    }
    i = pos;
  }
  return out;
}

// 给 <template> 中普通 HTML 元素的起始标签加上 data-v-xxxx 属性。
function scopeTemplateHTML(template, scopeAttr) {
  return template.replace(/<([a-zA-Z][a-zA-Z0-9-]*)(\s[^>]*?)?(\/?)>/g, (full, tag, attrs = '', slash = '') => {
    const lower = tag.toLowerCase();
    if (['template', 'slot', 'component', 'transition', 'transition-group', 'keep-alive', 'teleport'].includes(lower)) {
      return full;
    }
    if (attrs.includes(scopeAttr)) return full;
    return `<${tag}${attrs} ${scopeAttr}${slash}>`;
  });
}

// 提取 <script setup> 中顶层声明的变量、函数、类与导入标识符，以便自动暴露给模板。
function collectSetupBindings(code) {
  const names = new Set();
  // 去掉多行注释、单行注释与字符串内容，避免误收集
  const stripped = code
    .replace(/\/\*[\s\S]*?\*\//g, ' ')
    .replace(/\/\/[^\n]*/g, ' ')
    .replace(/(["'`])(?:\\.|(?!\1)[\s\S])*\1/g, '""');

  // 逐行扫描顶层（括号深度为 0）声明
  let depth = 0;
  const lines = stripped.split('\n');
  for (const line of lines) {
    const trimmed = line.trim();
    if (depth === 0 && trimmed) {
      // import 语句
      const impDefault = trimmed.match(/^import\s+([A-Za-z_$][\w$]*)\s*(?:,|from\b)/);
      if (impDefault) names.add(impDefault[1]);
      const impStar = trimmed.match(/^import\s+\*\s+as\s+([A-Za-z_$][\w$]*)\s+from\b/);
      if (impStar) names.add(impStar[1]);
      const impNamed = trimmed.match(/^import\s+(?:type\s+)?(?:[A-Za-z_$][\w$]*\s*,\s*)?\{([^}]+)\}\s+from\b/);
      if (impNamed && !/^import\s+type\b/.test(trimmed)) {
        for (const spec of impNamed[1].split(',')) {
          if (/^\s*type\s+/.test(spec)) continue;
          const clean = spec.trim();
          const alias = clean.match(/\bas\s+([A-Za-z_$][\w$]*)$/) || clean.match(/^([A-Za-z_$][\w$]*)$/);
          if (alias) names.add(alias[1]);
        }
      }
      // function / async function / class
      const fnMatch = trimmed.match(/^(?:async\s+)?function\s*\*?\s*([A-Za-z_$][\w$]*)/);
      if (fnMatch) names.add(fnMatch[1]);
      const clsMatch = trimmed.match(/^class\s+([A-Za-z_$][\w$]*)/);
      if (clsMatch) names.add(clsMatch[1]);
      // const / let / var (普通与解构)
      const declMatch = trimmed.match(/^(?:const|let|var)\s+(.+?)(?:=|;|$)/);
      if (declMatch) {
        const lhs = declMatch[1].trim();
        if (lhs.startsWith('{') || lhs.startsWith('[')) {
          const inner = lhs.replace(/^[{\[]|[}\]]$/g, '');
          for (const part of inner.split(',')) {
            const p = part.replace(/=[\s\S]*$/, '').replace(/^\.\.\./, '').trim();
            const aliased = p.includes(':') ? p.split(':').pop().trim() : p;
            const id = aliased.match(/^([A-Za-z_$][\w$]*)/);
            if (id) names.add(id[1]);
          }
        } else {
          const id = lhs.match(/^([A-Za-z_$][\w$]*)/);
          if (id) names.add(id[1]);
        }
      }
    }
    for (const ch of line) {
      if (ch === '{' || ch === '(' || ch === '[') depth++;
      else if (ch === '}' || ch === ')' || ch === ']') depth = Math.max(0, depth - 1);
    }
  }
  for (const kw of ['defineProps', 'defineEmits', 'defineExpose', 'defineOptions', 'withDefaults', 'props', 'emit']) {
    names.delete(kw);
  }
  return [...names];
}

// 轻量级 Vue 3 单文件组件（.vue SFC）编译器：支持 <template>、<script setup>（含 TS）、<script>、<style scoped>
export function compileVueSFC(source, filePath = 'App.vue') {
  const styles = [];
  let hasScoped = false;
  const scopeId = 'data-v-' + simpleHash(filePath);

  // 解析顶层块，支持 <template> 嵌套 <template v-if>
  const templateMatch = source.match(/<template\b[^>]*>([\s\S]*)<\/template>/i);
  let template = templateMatch ? templateMatch[1].trim() : '';

  const styleRegex = /<style\b([^>]*)>([\s\S]*?)<\/style>/gi;
  for (let m; (m = styleRegex.exec(source));) {
    const attrs = m[1] || '';
    const css = m[2] || '';
    if (/\bscoped\b/i.test(attrs)) {
      hasScoped = true;
      styles.push(scopeCSS(css, scopeId));
    } else {
      styles.push(css);
    }
  }
  if (hasScoped && template) {
    template = scopeTemplateHTML(template, scopeId);
  }

  const scriptRegex = /<script\b([^>]*)>([\s\S]*?)<\/script>/gi;
  let setupScript = null;
  let normalScript = null;
  for (let m; (m = scriptRegex.exec(source));) {
    const attrs = m[1] || '';
    const body = m[2] || '';
    const isTS = /\blang\s*=\s*["']?tsx?["']?/i.test(attrs);
    const isJSX = /\blang\s*=\s*["']?[jt]sx["']?/i.test(attrs);
    if (/\bsetup\b/i.test(attrs)) setupScript = { body, isTS, isJSX };
    else normalScript = { body, isTS, isJSX };
  }

  let jsCode;
  if (setupScript) {
    // 分离顶层 import（含多行 import）与 setup 正文
    const imports = [];
    let body = setupScript.body;
    body = body.replace(/^\s*import\s+(?:type\s+)?[\s\S]*?from\s+["'][^"']+["']\s*;?\s*$/gm, match => {
      imports.push(match.trim());
      return '';
    });
    body = body.replace(/^\s*import\s+["'][^"']+["']\s*;?\s*$/gm, match => {
      imports.push(match.trim());
      return '';
    });

    function extractGenericPropNames(genericText) {
      if (!genericText) return '';
      const keys = [];
      for (const m of genericText.matchAll(/(?:^|[{;,\n])\s*([A-Za-z_$][\w$]*)\s*\??\s*:/g)) {
        if (!keys.includes(m[1])) keys.push(m[1]);
      }
      return keys.length ? JSON.stringify(keys) : '';
    }

    let propsDecl = '';
    const propsMatch = body.match(/(?:const|let)\s+([A-Za-z_$][\w$]*)\s*=\s*defineProps\s*(?:<([\s\S]*?)>)?\s*\(([\s\S]*?)\)\s*;?/);
    let propsVar = null;
    if (propsMatch) {
      propsVar = propsMatch[1];
      propsDecl = propsMatch[3].trim() || extractGenericPropNames(propsMatch[2]);
      body = body.replace(propsMatch[0], () => `const ${propsVar} = __props;`);
    } else {
      const bareProps = body.match(/defineProps\s*(?:<([\s\S]*?)>)?\s*\(([\s\S]*?)\)\s*;?/);
      if (bareProps) {
        propsDecl = bareProps[2].trim() || extractGenericPropNames(bareProps[1]);
        body = body.replace(bareProps[0], '');
      }
    }

    let emitsDecl = '';
    const emitsMatch = body.match(/(?:const|let)\s+([A-Za-z_$][\w$]*)\s*=\s*defineEmits\s*(?:<[\s\S]*?>)?\s*\(([\s\S]*?)\)\s*;?/);
    let emitsVar = null;
    if (emitsMatch) {
      emitsVar = emitsMatch[1];
      emitsDecl = emitsMatch[2].trim();
      body = body.replace(emitsMatch[0], () => `const ${emitsVar} = __ctx.emit;`);
    } else {
      const bareEmits = body.match(/defineEmits\s*(?:<[\s\S]*?>)?\s*\(([\s\S]*?)\)\s*;?/);
      if (bareEmits) {
        emitsDecl = bareEmits[1].trim();
        body = body.replace(bareEmits[0], '');
      }
    }

    const bindings = collectSetupBindings(imports.join('\n') + '\n' + body);
    if (propsVar && !bindings.includes(propsVar)) bindings.push(propsVar);
    if (emitsVar && !bindings.includes(emitsVar)) bindings.push(emitsVar);

    const wrappedTS = [
      ...imports,
      `const __sfc = {`,
      `  template: ${JSON.stringify(template)},`,
      propsDecl ? `  props: ${propsDecl},` : '',
      emitsDecl ? `  emits: ${emitsDecl},` : '',
      `  setup(__props, __ctx) {`,
      body,
      `    return { ${bindings.join(', ')} };`,
      `  }`,
      `};`,
      `export default __sfc;`
    ].filter(Boolean).join('\n');

    const transforms = ['imports'];
    if (setupScript.isTS) transforms.unshift('typescript');
    if (setupScript.isJSX) transforms.push('jsx');
    jsCode = transform(wrappedTS, {
      transforms,
      filePath,
      jsxRuntime: 'classic',
      jsxPragma: 'React.createElement',
      jsxFragmentPragma: 'React.Fragment'
    }).code;
  } else if (normalScript) {
    const transforms = ['imports'];
    if (normalScript.isTS) transforms.unshift('typescript');
    if (normalScript.isJSX) transforms.push('jsx');
    const compiled = transform(normalScript.body, {
      transforms,
      filePath,
      jsxRuntime: 'classic',
      jsxPragma: 'React.createElement',
      jsxFragmentPragma: 'React.Fragment'
    }).code;
    jsCode = `${compiled}\n;if (exports.default && !exports.default.template) exports.default.template = ${JSON.stringify(template)};`;
  } else {
    jsCode = `exports.__esModule = true; exports.default = { template: ${JSON.stringify(template)} };`;
  }

  return { code: jsCode, styles };
}

export function transpileModule(code, filePath) {
  const ext = fileExt(filePath);
  if (ext === 'vue') return compileVueSFC(code, filePath);
  const transforms = ['imports'];
  if (ext === 'ts' || ext === 'tsx') transforms.unshift('typescript');
  if (ext === 'tsx' || ext === 'jsx') transforms.push('jsx');
  const out = transform(code, {
    transforms,
    filePath,
    jsxRuntime: 'classic',
    jsxPragma: 'React.createElement',
    jsxFragmentPragma: 'React.Fragment'
  });
  return { code: out.code, styles: [] };
}

function parsePackageManifest(files) {
  const raw = files['vendor/packages.json'];
  if (!raw) return {};
  try {
    const parsed = JSON.parse(raw);
    return parsed && typeof parsed === 'object' ? parsed : {};
  } catch {
    return {};
  }
}

function findModuleFile(files, candidate) {
  for (const suffix of RESOLVE_EXTS) {
    const p = candidate + suffix;
    if (Object.hasOwn(files, p)) return p;
  }
  for (const suffix of ['/index.ts', '/index.tsx', '/index.js', '/index.jsx', '/index.vue']) {
    const p = candidate + suffix;
    if (Object.hasOwn(files, p)) return p;
  }
  return null;
}

const EXTERNAL_KATEX_LINK_RE = /<link\b[^>]*\bhref\s*=\s*(?:"[^"]*katex[^"]*\.css[^"]*"|'[^']*katex[^']*\.css[^']*'|[^\s>]*katex[^\s>]*\.css[^\s>]*)[^>]*>/gi;
const EXTERNAL_KATEX_SCRIPT_RE = /<script\b[^>]*\bsrc\s*=\s*(?:"[^"]*katex[^"]*\.js[^"]*"|'[^']*katex[^']*\.js[^']*'|[^\s>]*katex[^\s>]*\.js[^\s>]*)[^>]*>[\s\S]*?<\/script>/gi;

export function stripExternalKatexCDN(html) {
  let stripped = false;
  let out = String(html || '');
  out = out.replace(EXTERNAL_KATEX_LINK_RE, full => {
    if (/\bhref\s*=\s*["']?(?:https?:|\/\/)/i.test(full)) {
      stripped = true;
      return '<!-- ink-offline-katex-css -->';
    }
    return full;
  });
  out = out.replace(EXTERNAL_KATEX_SCRIPT_RE, full => {
    if (/\bsrc\s*=\s*["']?(?:https?:|\/\/)/i.test(full)) {
      stripped = true;
      return '<!-- ink-offline-katex-js -->';
    }
    return full;
  });
  return { html: out, stripped };
}

export function hasMathOrKatexHints(html) {
  const s = String(html || '');
  if (!s) return false;
  if (/InkBridgeMath|katex|data-auto-math/i.test(s)) return true;
  // 动态课件的题库可能只存在于脚本/JSON 中，初始 body 仅有一个空容器。
  // 此处只决定是否加载运行时。排版器始终跳过脚本、代码示例和表单控件。
  if (/\$(?![\s{$])[^$\r\n]{1,600}\$|\\{1,2}\([\s\S]{1,600}?\\{1,2}\)|\\{1,2}\[[\s\S]{1,600}?\\{1,2}\]|\\\\(?:[dt]?frac|sqrt|sum|int|alpha|beta|theta|pi|cap|cup|underline|hspace|complement|mid|emptyset|varnothing|supset|supseteq|therefore|because)\b/.test(s)) return true;
  const body = s
    .replace(/<script\b[\s\S]*?<\/script>/gi, ' ')
    .replace(/<style\b[\s\S]*?<\/style>/gi, ' ');
  return /\$\$[\s\S]+?\$\$|\\\[[\s\S]+?\\\]|\\\([\s\S]+?\\\)|\\(?:d?frac|tfrac|sqrt|sum|int|alpha|beta|theta|pi|Delta|le|ge|ne|pm|times|cdot|underline|hspace|complement|mid|emptyset|varnothing|supset|supseteq|therefore|because)\b|\$[^$\n]{1,120}\$|(?:(?<![A-Za-z0-9_])(?:\d+|[a-zA-Z])\^(?:\{[^}]+\}|\([^)]+\)|-?[0-9a-zA-Z]+))/.test(body);
}

// 为任意单文件 HTML 幂等注入 100% 离线 KaTeX + window.InkBridgeMath Auto-Math 运行时，
// 并自动替换外链 CDN KaTeX，确保离线预览与导出的 HTML 完全一致。
export function injectOfflineAutoMath(rawHtml, options = {}) {
  const { onlyIfNeeded = false, includeKatex = true } = options || {};
  const { html: cleaned, stripped } = stripExternalKatexCDN(rawHtml);
  if (!cleaned) return cleaned;
  const alreadyHasAutoMath = /data-ink-runtime=["']inkbridge-math["']/i.test(cleaned);
  const hasKatex = /data-ink-runtime=["']katex["']/i.test(cleaned);
  const hasStyles = /data-ink-bundle=["']runtime:katex-css["']/i.test(cleaned);
  if (alreadyHasAutoMath && !stripped && (!includeKatex || (hasKatex && hasStyles))) return cleaned;
  if (onlyIfNeeded && !stripped && !hasMathOrKatexHints(cleaned)) return cleaned;

  let html = cleaned;
  const stylesToAdd = [];
  if (includeKatex && !hasStyles) {
    const katexCSS = getBuiltinRuntimeCode('katex-css');
    if (katexCSS) stylesToAdd.push(`<style data-ink-bundle="runtime:katex-css">${escapeCloseStyle(katexCSS)}</style>`);
  }
  if (!/data-ink-bundle=["']runtime:inkbridge-math-css["']/i.test(html)) {
    const mathCSS = getBuiltinRuntimeCode('inkbridge-math-css');
    if (mathCSS) stylesToAdd.push(`<style data-ink-bundle="runtime:inkbridge-math-css">${escapeCloseStyle(mathCSS)}</style>`);
  }
  if (stylesToAdd.length) {
    const styleBlock = stylesToAdd.join('\n');
    html = insertBeforeTag(html, 'head', styleBlock, 'prepend');
  }

  const scriptsToAdd = [];
  if (includeKatex && !hasKatex) {
    const katexJS = getBuiltinRuntimeCode('katex');
    if (katexJS) scriptsToAdd.push(`<script data-ink-runtime="katex">\n${escapeCloseScript(katexJS)}\n</script>`);
  }
  if (!alreadyHasAutoMath) {
    const autoMathJS = getBuiltinRuntimeCode('inkbridge-math');
    if (autoMathJS) scriptsToAdd.push(`<script data-ink-runtime="inkbridge-math">\n${escapeCloseScript(autoMathJS)}\n</script>`);
  }
  if (scriptsToAdd.length) {
    const scriptBlock = scriptsToAdd.join('\n');
    html = insertBeforeTag(html, 'body', scriptBlock, 'append');
  }
  return html;
}

// 将虚拟多文件工程（HTML/CSS/JS/TS/TSX/JSX/Vue/JSON/SVG + 内置/vendor 依赖）编译并打包为 100% 离线单 HTML。
export function bundleVirtualFiles(files, options = {}) {
  if (!files || typeof files !== 'object') throw new Error('虚拟文件映射无效。');
  const htmlPath = Object.hasOwn(files, 'index.html')
    ? 'index.html'
    : Object.keys(files).find(k => /\.html?$/i.test(k));
  if (!htmlPath) throw new Error('多文件工程缺少 index.html 入口文件。');

  const manifest = parsePackageManifest(files);
  const usedRuntimes = new Set();
  const collectedStyles = [];
  const addedStyleKeys = new Set();
  const compiledModules = new Map();
  const vendorScripts = [];
  const addedVendorScripts = new Set();
  const diagnostics = [];

  function addStyle(key, css) {
    if (!css || addedStyleKeys.has(key)) return;
    addedStyleKeys.add(key);
    collectedStyles.push({ key, css });
  }

  function addRuntime(name) {
    const info = BUILTIN_RUNTIMES[name];
    if (!info) return false;
    const canonical = info.alias || name;
    for (const dep of info.deps || []) addRuntime(dep);
    if (!usedRuntimes.has(canonical)) {
      usedRuntimes.add(canonical);
      if (info.css) {
        const css = getBuiltinRuntimeCode(info.css);
        if (css) addStyle('runtime:' + info.css, css);
      }
    }
    return true;
  }

  function resolveImport(fromFile, spec) {
    const clean = String(spec || '').trim();
    if (!clean) return null;
    if (clean === 'katex/dist/katex.min.css' || clean === 'katex/katex.css') {
      addRuntime('katex');
      return { kind: 'css-noop', id: clean };
    }
    if (Object.hasOwn(BUILTIN_RUNTIMES, clean)) {
      addRuntime(clean);
      return { kind: 'builtin', id: clean };
    }
    if (manifest[clean]?.entry && Object.hasOwn(files, manifest[clean].entry)) {
      const entry = manifest[clean].entry;
      if (manifest[clean].css && Object.hasOwn(files, manifest[clean].css)) {
        addStyle(manifest[clean].css, files[manifest[clean].css]);
      }
      return { kind: 'file', id: entry };
    }
    if (clean.startsWith('./') || clean.startsWith('../') || clean.startsWith('/')) {
      const rel = clean.startsWith('/') ? clean.slice(1) : resolveRelative(fromFile, clean);
      const hit = rel && findModuleFile(files, rel);
      if (hit) return { kind: 'file', id: hit };
    } else {
      // 允许无前缀直接匹配项目内相对路径或 vendor/<name>.js
      const direct = findModuleFile(files, clean) || findModuleFile(files, 'vendor/' + clean);
      if (direct) return { kind: 'file', id: direct };
    }
    return null;
  }

  function compileEntry(filePath) {
    if (compiledModules.has(filePath)) return;
    const content = files[filePath];
    if (typeof content !== 'string') return;
    const ext = fileExt(filePath);
    if (ext === 'css') {
      addStyle(filePath, content);
      compiledModules.set(filePath, 'exports.__esModule = true; exports.default = "";');
      return;
    }
    if (ext === 'json') {
      // 验证 JSON 合法性
      JSON.parse(content);
      compiledModules.set(filePath, `exports.__esModule = true; exports.default = ${content}; module.exports = exports.default;`);
      return;
    }
    if (ext === 'svg') {
      compiledModules.set(filePath, `exports.__esModule = true; exports.default = ${JSON.stringify(content)}; module.exports = exports.default;`);
      return;
    }

    // 检查是否直接是已下载的 UMD/IIFE vendor 包（不经过 sucrase 改写，直接作为模块导出或全局加载）
    if (filePath.startsWith('vendor/') && ext === 'js' && !/\bexport\s+(?:default|const|let|var|function|class|\{|\*)/.test(content)) {
      if (!addedVendorScripts.has(filePath)) {
        addedVendorScripts.add(filePath);
        vendorScripts.push({ path: filePath, code: content });
      }
      const pkgEntry = Object.entries(manifest).find(([, v]) => v?.entry === filePath);
      const globalHint = pkgEntry?.[1]?.global || '';
      compiledModules.set(filePath, globalHint
        ? `exports.__esModule = true; exports.default = window[${JSON.stringify(globalHint)}]; module.exports = exports.default;`
        : `exports.__esModule = true; exports.default = {};`);
      return;
    }

    let compiled;
    try {
      compiled = transpileModule(content, filePath);
    } catch (err) {
      throw new Error(`编译 ${filePath} 失败：${err.message}`);
    }
    for (let idx = 0; idx < compiled.styles.length; idx++) {
      addStyle(`${filePath}#style-${idx}`, compiled.styles[idx]);
    }

    // 预占位防止循环依赖死循环
    compiledModules.set(filePath, '');
    if (ext === 'tsx' || ext === 'jsx') addRuntime('react');
    if (ext === 'vue') addRuntime('vue');

    // 扫描编译后的 require("...") 并重写为规范模块 ID
    const rewritten = compiled.code.replace(/\brequire\(\s*(["'])([^"']+)\1\s*\)/g, (full, _q, spec) => {
      const target = resolveImport(filePath, spec);
      if (!target) {
        diagnostics.push(`模块 ${filePath} 引用了未找到的依赖 "${spec}"`);
        return full;
      }
      if (target.kind === 'css-noop') return '({})';
      if (target.kind === 'file') {
        compileEntry(target.id);
      }
      return `__inkRequire(${JSON.stringify(target.id)})`;
    });
    compiledModules.set(filePath, rewritten);
  }

  let html = files[htmlPath];
  const entryModules = [];

  // 0. 自动替换外链 KaTeX CDN 并启用 100% 离线 KaTeX + InkBridge Auto-Math 运行时
  const cdnStripped = stripExternalKatexCDN(html);
  html = cdnStripped.html;
  if (cdnStripped.stripped || options.autoMath !== false) {
    addRuntime('inkbridge-math');
  }

  // 1. 内联 <link rel="stylesheet" href="...">
  html = html.replace(/<link\b([^>]*?)>/gi, (full, attrs) => {
    if (!/\brel\s*=\s*["']?stylesheet["']?/i.test(attrs)) return full;
    const hrefMatch = attrs.match(/\bhref\s*=\s*(?:"([^"]+)"|'([^']+)'|([^\s>]+))/i);
    if (!hrefMatch) return full;
    const rawHref = (hrefMatch[1] || hrefMatch[2] || hrefMatch[3] || '').trim();
    if (/^(?:https?:|\/\/|data:|inkasset:)/i.test(rawHref)) return full;
    if (rawHref === 'katex' || rawHref.endsWith('katex.min.css')) {
      addRuntime('katex');
      return '';
    }
    const rel = resolveRelative(htmlPath, rawHref);
    if (rel && Object.hasOwn(files, rel)) {
      return `<style data-ink-file="${rel}">${escapeCloseStyle(files[rel])}</style>`;
    }
    return full;
  });

  // 2. 内联 <img src="./assets/xxx.svg">
  html = html.replace(/(<img\b[^>]*?\bsrc\s*=\s*)(["'])([^"']+\.svg)\2/gi, (full, prefix, q, rawSrc) => {
    if (/^(?:https?:|\/\/|data:|inkasset:)/i.test(rawSrc)) return full;
    const rel = resolveRelative(htmlPath, rawSrc);
    if (rel && Object.hasOwn(files, rel)) {
      const encoded = 'data:image/svg+xml;charset=utf-8,' + encodeURIComponent(files[rel]);
      return `${prefix}${q}${encoded}${q}`;
    }
    return full;
  });

  // 3. 编译并替换 <script src="..."> 及内联 TS/TSX/JSX/Module 脚本
  html = html.replace(/<script\b([^>]*)>([\s\S]*?)<\/script>/gi, (full, attrs, inlineBody) => {
    const srcMatch = attrs.match(/\bsrc\s*=\s*(?:"([^"]+)"|'([^']+)'|([^\s>]+))/i);
    if (srcMatch) {
      const rawSrc = (srcMatch[1] || srcMatch[2] || srcMatch[3] || '').trim();
      if (/^(?:https?:|\/\/|data:|inkasset:)/i.test(rawSrc)) return full;
      const rel = resolveRelative(htmlPath, rawSrc);
      const hit = rel && findModuleFile(files, rel);
      if (!hit) return full;
      const ext = fileExt(hit);
      if (hit.startsWith('vendor/') && ext === 'js' && !/\bexport\s+/.test(files[hit])) {
        if (!addedVendorScripts.has(hit)) {
          addedVendorScripts.add(hit);
          vendorScripts.push({ path: hit, code: files[hit] });
        }
        return `<!-- ink-vendor:${hit} -->`;
      }
      if (CODE_EXTS.has(ext)) {
        compileEntry(hit);
        entryModules.push(hit);
        return `<!-- ink-entry:${hit} -->`;
      }
      return full;
    }
    // 处理内联 <script type="text/tsx|text/babel|module"> 含 import 的脚本
    const typeMatch = attrs.match(/\btype\s*=\s*["']?([^"'\s>]+)/i);
    const type = (typeMatch?.[1] || '').toLowerCase();
    const hasImport = /\bimport\s+(?:[\s\S]*?from\s+)?["'][^"']+["']/.test(inlineBody);
    if (['text/tsx', 'text/typescript', 'text/jsx', 'text/babel'].includes(type) || (type === 'module' && hasImport)) {
      const virtualName = type.includes('tsx') || type.includes('jsx') ? '__inline_entry__.tsx' : '__inline_entry__.ts';
      const compiled = transpileModule(inlineBody, virtualName);
      if (virtualName.endsWith('.tsx')) addRuntime('react');
      const rewritten = compiled.code.replace(/\brequire\(\s*(["'])([^"']+)\1\s*\)/g, (m, _q, spec) => {
        const target = resolveImport(htmlPath, spec);
        if (!target) return m;
        if (target.kind === 'css-noop') return '({})';
        if (target.kind === 'file') compileEntry(target.id);
        return `__inkRequire(${JSON.stringify(target.id)})`;
      });
      compiledModules.set(virtualName, rewritten);
      entryModules.push(virtualName);
      return `<!-- ink-entry:${virtualName} -->`;
    }
    return full;
  });

  // 自动收集未在 <link> 中声明但存在于 vendor/ 的配套 CSS
  for (const [, info] of Object.entries(manifest)) {
    if (info?.css && Object.hasOwn(files, info.css) && addedVendorScripts.has(info.entry)) {
      addStyle(info.css, files[info.css]);
    }
  }

  // 组装样式标签（插入 </head> 前）
  if (collectedStyles.length) {
    const styleBlock = collectedStyles
      .map(s => `<style data-ink-bundle="${s.key}">${escapeCloseStyle(s.css)}</style>`)
      .join('\n');
    html = insertBeforeTag(html, 'head', styleBlock, 'prepend');
  }

  // 组装离线运行时 + vendor 脚本 + 模块注册表（插入 </body> 前）
  if (usedRuntimes.size || vendorScripts.length || compiledModules.size) {
    const parts = [];
    // 按依赖顺序注入内置离线运行时（确保 katex 先于 inkbridge-math，inkbridge-math 先于业务模块）
    const runtimeOrder = ['react', 'react-dom', 'vue', 'katex', 'inkbridge-math', 'function-plot'];
    for (const id of runtimeOrder) {
      if (!usedRuntimes.has(id)) continue;
      const runtimeCode = getBuiltinRuntimeCode(id);
      if (!runtimeCode) {
        diagnostics.push(`内置运行时 ${id} 未就绪`);
        continue;
      }
      parts.push(`<script data-ink-runtime="${id}">\n${escapeCloseScript(runtimeCode)}\n</script>`);
    }
    for (const v of vendorScripts) {
      parts.push(`<script data-ink-vendor="${v.path}">\n${escapeCloseScript(v.code)}\n</script>`);
    }
    if (compiledModules.size) {
      const moduleEntries = [];
      for (const [id, code] of compiledModules.entries()) {
        moduleEntries.push(
          `${JSON.stringify(id)}: function(module, exports, __inkRequire) {\n${escapeCloseScript(code)}\n}`
        );
      }
      const bootstrap = `
(function(){
  var __mods = {\n${moduleEntries.join(',\n')}\n  };
  var __cache = Object.create(null);
  function __builtin(id) {
    if (id === 'react') {
      var R = window.React;
      return R ? Object.assign({ __esModule: true, default: R }, R) : {};
    }
    if (id === 'react/jsx-runtime') {
      var R = window.React;
      var jsx = function(type, props, key) {
        var p = props || {};
        if (key !== undefined) p = Object.assign({}, p, { key: key });
        return R.createElement(type, p);
      };
      return { __esModule: true, jsx: jsx, jsxs: jsx, Fragment: R.Fragment };
    }
    if (id === 'react-dom' || id === 'react-dom/client') {
      var RD = window.ReactDOM;
      return RD ? Object.assign({ __esModule: true, default: RD }, RD) : {};
    }
    if (id === 'vue') {
      var V = window.Vue;
      return V ? Object.assign({ __esModule: true, default: V }, V) : {};
    }
    if (id === 'katex') {
      var K = window.katex;
      return K ? Object.assign({ __esModule: true, default: K }, K) : {};
    }
    if (id === 'inkbridge-math') {
      var M = window.InkBridgeMath;
      return M ? Object.assign({ __esModule: true, default: M }, M) : {};
    }
    if (id === 'function-plot') {
      var FP = window.functionPlot;
      return FP ? { __esModule: true, default: FP } : {};
    }
    return null;
  }
  function __inkRequire(id) {
    if (__cache[id]) return __cache[id].exports;
    var b = __builtin(id);
    if (b) return b;
    var factory = __mods[id];
    if (!factory) throw new Error('离线模块未找到: ' + id);
    var mod = { exports: {} };
    __cache[id] = mod;
    factory(mod, mod.exports, __inkRequire);
    return mod.exports;
  }
  var __entries = ${JSON.stringify(entryModules)};
  for (var i = 0; i < __entries.length; i++) __inkRequire(__entries[i]);
})();`;
      parts.push(`<script data-ink-bundle="modules">\n${bootstrap}\n</script>`);
    }
    const scriptBlock = parts.join('\n');
    html = insertBeforeTag(html, 'body', scriptBlock, 'append');
  }

  return {
    html,
    usedRuntimes: [...usedRuntimes],
    compiledFiles: [...compiledModules.keys()],
    diagnostics
  };
}
