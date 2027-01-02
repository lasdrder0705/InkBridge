// VS Studio 风格语法高亮代码工作台 + Markdown 三态排版预览组件
// 基于开源 CodeMirror 6 + @lezer/highlight + js-beautify（纯同步 JS，零 Web Worker，100% 兼容严格 CSP）。
// 全部 DOM 纯手动构造，严禁 innerHTML，零 emoji。

import { Compartment, EditorState, RangeSetBuilder, StateEffect, StateField } from '@codemirror/state';
import {
  Decoration,
  EditorView,
  drawSelection,
  highlightActiveLine,
  highlightActiveLineGutter,
  keymap,
  lineNumbers
} from '@codemirror/view';
import { defaultKeymap, history, historyKeymap, indentWithTab } from '@codemirror/commands';
import {
  HighlightStyle,
  bracketMatching,
  foldGutter,
  foldKeymap,
  indentOnInput,
  syntaxHighlighting
} from '@codemirror/language';
import { highlightSelectionMatches, searchKeymap } from '@codemirror/search';
import { autocompletion, closeBrackets, closeBracketsKeymap, completionKeymap } from '@codemirror/autocomplete';
import { html, htmlLanguage } from '@codemirror/lang-html';
import { javascript, javascriptLanguage, jsxLanguage, tsxLanguage, typescriptLanguage } from '@codemirror/lang-javascript';
import { css, cssLanguage } from '@codemirror/lang-css';
import { json, jsonLanguage } from '@codemirror/lang-json';
import { markdown, markdownLanguage } from '@codemirror/lang-markdown';
import { python, pythonLanguage } from '@codemirror/lang-python';
import { xml, xmlLanguage } from '@codemirror/lang-xml';
import { highlightTree, tagHighlighter, tags as t } from '@lezer/highlight';
import beautify from 'js-beautify';
import { renderMarkdownInto } from './markdown.js';
import { sourceFiles } from './project.js';

const SVG_NS = 'http://www.w3.org/2000/svg';

const ICON_PATHS = {
  sidebar: ['M3 5a2 2 0 0 1 2-2h14a2 2 0 0 1 2 2v14a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2V5Z', 'M9 3v18'],
  folder: ['M3 7a2 2 0 0 1 2-2h4l2 2h8a2 2 0 0 1 2 2v8a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2V7Z'],
  chevronRight: ['M9 6l6 6-6 6'],
  chevronDown: ['M6 9l6 6 6-6'],
  file: ['M14 2H6a2 2 0 0 0-2 2v16a2 2 0 0 0 2 2h12a2 2 0 0 0 2-2V8z', 'M14 2v6h6'],
  plus: ['M12 5v14', 'M5 12h14'],
  rename: ['M12 20h9', 'M16.5 3.5a2.1 2.1 0 0 1 3 3L7 19l-4 1 1-4Z'],
  trash: ['M3 6h18', 'M8 6V4h8v2', 'M19 6l-1 14H6L5 6', 'M10 11v6', 'M14 11v6'],
  close: ['M18 6 6 18', 'M6 6l12 12'],
  format: ['M4 6h16', 'M4 12h10', 'M4 18h14', 'M18 11l2 2-2 2'],
  preview: ['M2 12s3.5-7 10-7 10 7 10 7-3.5 7-10 7S2 12 2 12Z', 'M12 15a3 3 0 1 0 0-6 3 3 0 0 0 0 6Z'],
  split: ['M3 5a2 2 0 0 1 2-2h14a2 2 0 0 1 2 2v14a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2V5Z', 'M12 3v18'],
  code: ['M8 9l-4 3 4 3', 'M16 9l4 3-4 3', 'M13.5 5l-3 14']
};

function createSvgIcon(doc, name, cls = 'cw-icon') {
  const paths = ICON_PATHS[name] || ICON_PATHS.file;
  if (typeof doc.createElementNS !== 'function') {
    const s = doc.createElement('span');
    s.className = cls;
    s.setAttribute('aria-hidden', 'true');
    return s;
  }
  const svg = doc.createElementNS(SVG_NS, 'svg');
  svg.setAttribute('viewBox', '0 0 24 24');
  svg.setAttribute('class', cls);
  svg.setAttribute('aria-hidden', 'true');
  svg.setAttribute('fill', 'none');
  svg.setAttribute('stroke', 'currentColor');
  svg.setAttribute('stroke-width', '1.7');
  svg.setAttribute('stroke-linecap', 'round');
  svg.setAttribute('stroke-linejoin', 'round');
  for (const d of paths) {
    const p = doc.createElementNS(SVG_NS, 'path');
    p.setAttribute('d', d);
    svg.append(p);
  }
  return svg;
}

/** 根据文件路径或语言标识归一化语言类型。 */
export function detectLanguage(pathOrLang = '') {
  const raw = String(pathOrLang || '').trim().toLowerCase();
  if (!raw) return 'html';
  const ext = raw.includes('.') ? raw.split('.').pop() : raw;
  switch (ext) {
    case 'html': case 'htm': case 'vue': case 'svelte': return 'html';
    case 'svg': case 'xml': case 'xhtml': case 'mathml': return 'xml';
    case 'css': case 'scss': case 'less': return 'css';
    case 'js': case 'mjs': case 'cjs': case 'javascript': return 'javascript';
    case 'jsx': return 'jsx';
    case 'ts': case 'mts': case 'cts': case 'typescript': return 'typescript';
    case 'tsx': return 'tsx';
    case 'json': case 'jsonc': case 'json5': return 'json';
    case 'md': case 'markdown': case 'mdx': return 'markdown';
    case 'py': case 'python': return 'python';
    default: return 'text';
  }
}

export function isMarkdownPath(pathOrLang = '') {
  return detectLanguage(pathOrLang) === 'markdown';
}

function fileBadgeInfo(path = '') {
  const lang = detectLanguage(path);
  const map = {
    html: { text: 'HTM', cls: 'b-html' },
    xml: { text: 'XML', cls: 'b-xml' },
    css: { text: 'CSS', cls: 'b-css' },
    javascript: { text: 'JS', cls: 'b-js' },
    jsx: { text: 'JSX', cls: 'b-js' },
    typescript: { text: 'TS', cls: 'b-ts' },
    tsx: { text: 'TSX', cls: 'b-ts' },
    json: { text: 'JSON', cls: 'b-json' },
    markdown: { text: 'MD', cls: 'b-md' },
    python: { text: 'PY', cls: 'b-py' },
    text: { text: 'TXT', cls: 'b-txt' }
  };
  return map[lang] || map.text;
}

function languageParserFor(lang) {
  switch (lang) {
    case 'html': return htmlLanguage;
    case 'xml': return xmlLanguage;
    case 'css': return cssLanguage;
    case 'javascript': return javascriptLanguage;
    case 'jsx': return jsxLanguage;
    case 'typescript': return typescriptLanguage;
    case 'tsx': return tsxLanguage;
    case 'json': return jsonLanguage;
    case 'markdown': return markdownLanguage;
    case 'python': return pythonLanguage;
    default: return null;
  }
}

function cmLanguageExtensionFor(lang) {
  switch (lang) {
    case 'html': return html();
    case 'xml': return xml();
    case 'css': return css();
    case 'javascript': return javascript();
    case 'jsx': return javascript({ jsx: true });
    case 'typescript': return javascript({ typescript: true });
    case 'tsx': return javascript({ jsx: true, typescript: true });
    case 'json': return json();
    case 'markdown': return markdown({ base: markdownLanguage });
    case 'python': return python();
    default: return [];
  }
}

// VS Studio 语义色类映射（同时供 CodeMirror 与 highlightCodeToDOM 使用）
const vsTagHighlighter = tagHighlighter([
  { tag: [t.controlKeyword, t.moduleKeyword], class: 'vs-ctrl' },
  { tag: [t.keyword, t.operatorKeyword, t.definitionKeyword, t.modifier], class: 'vs-kw' },
  { tag: [t.comment, t.lineComment, t.blockComment, t.docComment], class: 'vs-com' },
  { tag: [t.string, t.special(t.string), t.attributeValue], class: 'vs-str' },
  { tag: [t.regexp, t.escape], class: 'vs-regexp' },
  { tag: [t.number, t.integer, t.float], class: 'vs-num' },
  { tag: [t.bool, t.null, t.atom, t.self], class: 'vs-bool' },
  { tag: [t.function(t.variableName), t.function(t.propertyName), t.definition(t.function(t.variableName))], class: 'vs-fn' },
  { tag: [t.typeName, t.className, t.namespace, t.standard(t.typeName)], class: 'vs-type' },
  { tag: [t.tagName], class: 'vs-tag' },
  { tag: [t.attributeName], class: 'vs-attr' },
  { tag: [t.propertyName, t.labelName], class: 'vs-prop' },
  { tag: [t.variableName, t.definition(t.variableName)], class: 'vs-var' },
  { tag: [t.operator, t.compareOperator, t.logicOperator, t.arithmeticOperator], class: 'vs-op' },
  { tag: [t.punctuation, t.bracket, t.angleBracket, t.squareBracket, t.brace, t.paren, t.separator], class: 'vs-punc' },
  { tag: [t.heading, t.heading1, t.heading2, t.heading3], class: 'vs-heading' },
  { tag: [t.link, t.url], class: 'vs-link' },
  { tag: [t.meta, t.processingInstruction, t.annotation], class: 'vs-meta' },
  { tag: [t.invalid], class: 'vs-invalid' }
]);

// VS Studio Light+ HighlightStyle
const vsLightHighlight = HighlightStyle.define([
  { tag: [t.controlKeyword, t.moduleKeyword], color: '#af00db' },
  { tag: [t.keyword, t.operatorKeyword, t.definitionKeyword, t.modifier], color: '#0000ff' },
  { tag: [t.comment, t.lineComment, t.blockComment, t.docComment], color: '#008000', fontStyle: 'italic' },
  { tag: [t.string, t.special(t.string), t.attributeValue], color: '#a31515' },
  { tag: [t.regexp, t.escape], color: '#811f3f' },
  { tag: [t.number, t.integer, t.float], color: '#098658' },
  { tag: [t.bool, t.null, t.atom, t.self], color: '#0000ff' },
  { tag: [t.function(t.variableName), t.function(t.propertyName)], color: '#795e26' },
  { tag: [t.typeName, t.className, t.namespace], color: '#267f99' },
  { tag: [t.tagName], color: '#800000' },
  { tag: [t.attributeName], color: '#e50000' },
  { tag: [t.propertyName, t.labelName], color: '#001080' },
  { tag: [t.variableName], color: '#001080' },
  { tag: [t.operator, t.punctuation, t.bracket, t.angleBracket], color: '#383a42' },
  { tag: [t.heading], color: '#800000', fontWeight: '600' },
  { tag: [t.link, t.url], color: '#0451a5', textDecoration: 'underline' },
  { tag: [t.meta, t.processingInstruction], color: '#6b6e78' },
  { tag: [t.invalid], color: '#cd3131', textDecoration: 'underline wavy' }
]);

// VS Studio Dark+ HighlightStyle
const vsDarkHighlight = HighlightStyle.define([
  { tag: [t.controlKeyword, t.moduleKeyword], color: '#c586c0' },
  { tag: [t.keyword, t.operatorKeyword, t.definitionKeyword, t.modifier], color: '#569cd6' },
  { tag: [t.comment, t.lineComment, t.blockComment, t.docComment], color: '#6a9955', fontStyle: 'italic' },
  { tag: [t.string, t.special(t.string), t.attributeValue], color: '#ce9178' },
  { tag: [t.regexp, t.escape], color: '#d16969' },
  { tag: [t.number, t.integer, t.float], color: '#b5cea8' },
  { tag: [t.bool, t.null, t.atom, t.self], color: '#569cd6' },
  { tag: [t.function(t.variableName), t.function(t.propertyName)], color: '#dcdcaa' },
  { tag: [t.typeName, t.className, t.namespace], color: '#4ec9b0' },
  { tag: [t.tagName], color: '#569cd6' },
  { tag: [t.attributeName], color: '#9cdcfe' },
  { tag: [t.propertyName, t.labelName], color: '#9cdcfe' },
  { tag: [t.variableName], color: '#9cdcfe' },
  { tag: [t.operator, t.punctuation, t.bracket, t.angleBracket], color: '#d4d4d4' },
  { tag: [t.heading], color: '#569cd6', fontWeight: '600' },
  { tag: [t.link, t.url], color: '#4fc1ff', textDecoration: 'underline' },
  { tag: [t.meta, t.processingInstruction], color: '#808080' },
  { tag: [t.invalid], color: '#f44747', textDecoration: 'underline wavy' }
]);

const vsLightEditorTheme = EditorView.theme({
  '&': {
    backgroundColor: '#ffffff',
    color: '#1f2328',
    height: '100%',
    fontSize: '13px',
    fontFamily: "var(--mono, ui-monospace, 'SF Mono', Menlo, monospace)"
  },
  '.cm-scroller': { overflow: 'auto', lineHeight: '1.65', fontFamily: 'inherit' },
  '.cm-content': { padding: '10px 0 36px', caretColor: '#0f67d4' },
  '.cm-line': { padding: '0 14px 0 10px' },
  '.cm-gutters': {
    backgroundColor: '#fafafb',
    color: '#8b909a',
    borderRight: '1px solid #eceef2',
    userSelect: 'none'
  },
  '.cm-lineNumbers .cm-gutterElement': { padding: '0 8px 0 12px', minWidth: '36px' },
  '.cm-activeLine': { backgroundColor: 'rgba(15, 103, 212, 0.055)' },
  '.cm-activeLineGutter': { backgroundColor: 'rgba(15, 103, 212, 0.08)', color: '#1b1c20', fontWeight: '600' },
  '&.cm-focused .cm-selectionBackground, .cm-selectionBackground': { backgroundColor: '#cfe5ff' },
  '.cm-selectionMatch': { backgroundColor: 'rgba(15, 103, 212, 0.14)', borderRadius: '2px' },
  '.cm-matchingBracket': { backgroundColor: 'rgba(15, 103, 212, 0.16)', outline: '1px solid rgba(15, 103, 212, 0.35)' },
  '.cm-foldPlaceholder': {
    backgroundColor: '#eef2f9',
    border: '1px solid #d4deef',
    color: '#4b67b4',
    borderRadius: '4px',
    padding: '0 5px'
  },
  '.cw-line-focus': { backgroundColor: 'rgba(245, 166, 35, 0.18) !important' }
}, { dark: false });

const vsDarkEditorTheme = EditorView.theme({
  '&': {
    backgroundColor: '#1e1e1e',
    color: '#d4d4d4',
    height: '100%',
    fontSize: '13px',
    fontFamily: "var(--mono, ui-monospace, 'SF Mono', Menlo, monospace)"
  },
  '.cm-scroller': { overflow: 'auto', lineHeight: '1.65', fontFamily: 'inherit' },
  '.cm-content': { padding: '10px 0 36px', caretColor: '#69a7ff' },
  '.cm-line': { padding: '0 14px 0 10px' },
  '.cm-gutters': {
    backgroundColor: '#1e1e1e',
    color: '#6e7681',
    borderRight: '1px solid #2d3138',
    userSelect: 'none'
  },
  '.cm-lineNumbers .cm-gutterElement': { padding: '0 8px 0 12px', minWidth: '36px' },
  '.cm-activeLine': { backgroundColor: 'rgba(255, 255, 255, 0.045)' },
  '.cm-activeLineGutter': { backgroundColor: 'rgba(255, 255, 255, 0.06)', color: '#d4d4d4', fontWeight: '600' },
  '&.cm-focused .cm-selectionBackground, .cm-selectionBackground': { backgroundColor: '#264f78' },
  '.cm-selectionMatch': { backgroundColor: 'rgba(86, 156, 214, 0.24)', borderRadius: '2px' },
  '.cm-matchingBracket': { backgroundColor: 'rgba(86, 156, 214, 0.26)', outline: '1px solid rgba(156, 220, 254, 0.45)' },
  '.cm-foldPlaceholder': {
    backgroundColor: '#2b3240',
    border: '1px solid #3f4a5e',
    color: '#9cdcfe',
    borderRadius: '4px',
    padding: '0 5px'
  },
  '.cw-line-focus': { backgroundColor: 'rgba(235, 178, 52, 0.22) !important' }
}, { dark: true });

const setHighlightLinesEffect = StateEffect.define();
const lineHighlightField = StateField.define({
  create() { return Decoration.none; },
  update(decos, tr) {
    for (const e of tr.effects) {
      if (e.is(setHighlightLinesEffect)) {
        const range = e.value;
        if (!range) return Decoration.none;
        const builder = new RangeSetBuilder();
        const total = tr.state.doc.lines;
        const fromLine = Math.max(1, Math.min(range.lineStart || 1, total));
        const toLine = Math.max(fromLine, Math.min(range.lineEnd || fromLine, total));
        const deco = Decoration.line({ class: 'cw-line-focus' });
        for (let ln = fromLine; ln <= toLine; ln++) {
          const line = tr.state.doc.line(ln);
          builder.add(line.from, line.from, deco);
        }
        return builder.finish();
      }
    }
    return tr.docChanged ? decos.map(tr.changes) : decos;
  },
  provide: f => EditorView.decorations.from(f)
});

/**
 * 基于 @lezer/highlight 与 CodeMirror 语言解析器的纯 DOM VS Studio 语法着色器。
 * 严格零 innerHTML，供 Markdown 代码块、文件速览与 Diff 复用。
 */
export function highlightCodeToDOM(doc, code, lang = '') {
  const source = String(code ?? '');
  const frag = doc.createDocumentFragment();
  if (!source) return frag;
  const normalized = detectLanguage(lang);
  const language = languageParserFor(normalized);
  if (!language?.parser) {
    frag.append(doc.createTextNode(source));
    return frag;
  }
  try {
    const tree = language.parser.parse(source);
    let cursor = 0;
    highlightTree(tree, vsTagHighlighter, (from, to, classes) => {
      if (from > cursor) {
        frag.append(doc.createTextNode(source.slice(cursor, from)));
      }
      if (to > from) {
        const span = doc.createElement('span');
        span.className = classes;
        span.textContent = source.slice(from, to);
        frag.append(span);
      }
      cursor = to;
    });
    if (cursor < source.length) {
      frag.append(doc.createTextNode(source.slice(cursor)));
    }
    return frag;
  } catch {
    frag.append(doc.createTextNode(source));
    return frag;
  }
}

/**
 * 基于 js-beautify 的纯同步源码格式化器（HTML / CSS / JS / TS / JSX / JSON），优雅容错。
 */
export function formatSourceCode(code, pathOrLang = '') {
  const source = String(code ?? '');
  if (!source.trim()) return source;
  const lang = detectLanguage(pathOrLang);
  try {
    if (lang === 'json') {
      try {
        return JSON.stringify(JSON.parse(source), null, 2) + '\n';
      } catch {
        return beautify.js(source, { indent_size: 2, preserve_newlines: true, max_preserve_newlines: 2 });
      }
    }
    if (lang === 'html' || lang === 'xml') {
      return beautify.html(source, {
        indent_size: 2,
        indent_char: ' ',
        indent_inner_html: true,
        preserve_newlines: true,
        max_preserve_newlines: 2,
        wrap_line_length: 0,
        unformatted: ['pre', 'code'],
        content_unformatted: ['pre', 'textarea']
      });
    }
    if (lang === 'css') {
      return beautify.css(source, {
        indent_size: 2,
        newline_between_rules: true,
        selector_separator_newline: true
      });
    }
    if (lang === 'javascript' || lang === 'jsx' || lang === 'typescript' || lang === 'tsx') {
      return beautify.js(source, {
        indent_size: 2,
        space_in_empty_paren: false,
        preserve_newlines: true,
        max_preserve_newlines: 2,
        e4x: lang === 'jsx' || lang === 'tsx'
      });
    }
    return source;
  } catch {
    return source;
  }
}

/** 将扁平多文件路径列表构造为排序后的层级目录树节点。 */
function buildDirectoryTree(paths) {
  const root = { name: '', path: '', type: 'dir', children: [] };
  const dirMap = new Map([['', root]]);

  const ensureDir = (dirPath) => {
    if (dirMap.has(dirPath)) return dirMap.get(dirPath);
    const parts = dirPath.split('/');
    const name = parts.pop();
    const parent = ensureDir(parts.join('/'));
    const node = { name, path: dirPath, type: 'dir', children: [] };
    parent.children.push(node);
    dirMap.set(dirPath, node);
    return node;
  };

  for (const full of [...paths].sort()) {
    const parts = full.split('/');
    const name = parts.pop();
    const parent = ensureDir(parts.join('/'));
    parent.children.push({ name, path: full, type: 'file' });
  }

  const sortNode = (node) => {
    node.children.sort((a, b) => {
      if (a.type !== b.type) return a.type === 'dir' ? -1 : 1;
      return a.name.localeCompare(b.name);
    });
    for (const c of node.children) if (c.type === 'dir') sortNode(c);
  };
  sortNode(root);
  return root;
}

function canMountCodeMirror(doc) {
  return Boolean(
    typeof window !== 'undefined' &&
    doc &&
    typeof doc.createRange === 'function' &&
    typeof window.getSelection === 'function'
  );
}

/**
 * 创建 VS Studio 风格代码工作台（左侧折叠文件树 + 顶部多标签/面包屑 + CodeMirror 6 编辑器 + .md 三态排版预览）。
 * 与传入的隐藏 <textarea id="code"> 双向同步，兼容既有全部逻辑与探针。
 */
export function createCodeWorkspace({
  container,
  textarea,
  getProject,
  getActiveFile,
  onSelectFile,
  onBufferChange,
  onCreateFile,
  onRenameFile,
  onDeleteFile,
  onQuoteSelection,
  onPreview,
  getTheme
} = {}) {
  if (!container) throw new Error('createCodeWorkspace requires a container element.');
  const doc = container.ownerDocument || document;

  let destroyed = false;
  let sidebarCollapsed = false;
  let wrapEnabled = true;
  let currentPath = '';
  let currentTheme = 'light';
  let mdMode = 'preview'; // 'preview' | 'split' | 'source'
  let openTabs = [];
  const collapsedDirs = new Set();
  let isSyncing = false;
  let pendingDeletePath = '';
  let inlineEditMode = null; // null | { kind: 'create' | 'rename', targetPath?: string }
  let lastFindQuery = '';
  let lastFindPos = -1;
  let mdDebounceTimer = null;
  let currentContent = textarea ? String(textarea.value || '') : '';

  // 隐藏原有 textarea，但保留其 DOM 节点与值/选区同步以兼容外部读取
  if (textarea) {
    textarea.classList?.add('cw-legacy-textarea');
    textarea.hidden = true;
  }

  // 构造工作台 DOM 骨架
  const root = doc.createElement('div');
  root.className = 'cw-root';
  root.setAttribute('data-cw-theme', 'light');

  // 顶栏：折叠树按钮 + 多标签栏 + 右侧工具（.md 三态切换 + 格式化）
  const topbar = doc.createElement('div');
  topbar.className = 'cw-topbar';

  const sidebarToggleBtn = doc.createElement('button');
  sidebarToggleBtn.type = 'button';
  sidebarToggleBtn.className = 'cw-icon-btn';
  sidebarToggleBtn.title = '切换文件树';
  sidebarToggleBtn.setAttribute('aria-label', '切换文件树');
  sidebarToggleBtn.append(createSvgIcon(doc, 'sidebar'));

  const tabsEl = doc.createElement('div');
  tabsEl.className = 'cw-tabs';
  tabsEl.setAttribute('role', 'tablist');

  const topActions = doc.createElement('div');
  topActions.className = 'cw-top-actions';

  const mdSeg = doc.createElement('div');
  mdSeg.className = 'cw-md-seg';
  mdSeg.setAttribute('role', 'group');
  mdSeg.setAttribute('aria-label', 'Markdown 视图模式');
  mdSeg.hidden = true;
  const mdModeButtons = {};
  for (const [key, label, icon] of [
    ['preview', '预览', 'preview'],
    ['split', '分栏', 'split'],
    ['source', '源码', 'code']
  ]) {
    const b = doc.createElement('button');
    b.type = 'button';
    b.className = 'cw-seg-btn';
    b.setAttribute('data-md-mode', key);
    b.append(createSvgIcon(doc, icon, 'cw-icon sm'), doc.createTextNode(label));
    b.addEventListener?.('click', () => setMarkdownMode(key));
    mdModeButtons[key] = b;
    mdSeg.append(b);
  }

  const formatBtn = doc.createElement('button');
  formatBtn.type = 'button';
  formatBtn.className = 'cw-action-btn';
  formatBtn.title = '格式化当前文件';
  formatBtn.setAttribute('data-cw-action', 'format');
  formatBtn.append(createSvgIcon(doc, 'format', 'cw-icon sm'), doc.createTextNode('格式化'));

  topActions.append(mdSeg, formatBtn);
  topbar.append(sidebarToggleBtn, tabsEl, topActions);

  // 面包屑栏
  const breadcrumb = doc.createElement('div');
  breadcrumb.className = 'cw-breadcrumb';
  const crumbPathEl = doc.createElement('div');
  crumbPathEl.className = 'cw-crumb-path';
  const crumbMetaEl = doc.createElement('div');
  crumbMetaEl.className = 'cw-crumb-meta';
  breadcrumb.append(crumbPathEl, crumbMetaEl);

  // 主体分栏：左侧文件树 + 右侧编辑/Markdown预览舞台
  const body = doc.createElement('div');
  body.className = 'cw-body';

  const sidebar = doc.createElement('aside');
  sidebar.className = 'cw-sidebar';
  sidebar.setAttribute('aria-label', '工程文件树');

  const sideHead = doc.createElement('div');
  sideHead.className = 'cw-side-head';
  const sideTitle = doc.createElement('span');
  sideTitle.className = 'cw-side-title';
  sideTitle.textContent = '工程文件';
  const sideBtns = doc.createElement('div');
  sideBtns.className = 'cw-side-btns';

  const newFileBtn = doc.createElement('button');
  newFileBtn.type = 'button';
  newFileBtn.className = 'cw-mini-icon-btn';
  newFileBtn.title = '新建文件';
  newFileBtn.setAttribute('aria-label', '新建文件');
  newFileBtn.append(createSvgIcon(doc, 'plus', 'cw-icon sm'));

  const renameFileBtn = doc.createElement('button');
  renameFileBtn.type = 'button';
  renameFileBtn.className = 'cw-mini-icon-btn';
  renameFileBtn.title = '重命名当前文件';
  renameFileBtn.setAttribute('aria-label', '重命名当前文件');
  renameFileBtn.append(createSvgIcon(doc, 'rename', 'cw-icon sm'));

  const deleteFileBtn = doc.createElement('button');
  deleteFileBtn.type = 'button';
  deleteFileBtn.className = 'cw-mini-icon-btn danger';
  deleteFileBtn.title = '删除当前文件';
  deleteFileBtn.setAttribute('aria-label', '删除当前文件');
  deleteFileBtn.append(createSvgIcon(doc, 'trash', 'cw-icon sm'));

  sideBtns.append(newFileBtn, renameFileBtn, deleteFileBtn);
  sideHead.append(sideTitle, sideBtns);

  const inlineForm = doc.createElement('div');
  inlineForm.className = 'cw-inline-form';
  inlineForm.hidden = true;

  const treeEl = doc.createElement('div');
  treeEl.className = 'cw-tree';

  sidebar.append(sideHead, inlineForm, treeEl);

  const stage = doc.createElement('div');
  stage.className = 'cw-stage';

  const editorHost = doc.createElement('div');
  editorHost.className = 'cw-editor-host';

  const mdPreview = doc.createElement('div');
  mdPreview.className = 'cw-md-preview';
  mdPreview.hidden = true;
  const mdToc = doc.createElement('nav');
  mdToc.className = 'cw-md-toc';
  mdToc.setAttribute('aria-label', '文档目录');
  mdToc.hidden = true;
  const mdBody = doc.createElement('article');
  mdBody.className = 'cw-md-body';
  mdPreview.append(mdToc, mdBody);

  stage.append(editorHost, mdPreview);
  body.append(sidebar, stage);
  root.append(topbar, breadcrumb, body);
  container.append(root);

  // CodeMirror 6 隔舱与实例
  const languageCompartment = new Compartment();
  const themeCompartment = new Compartment();
  const wrapCompartment = new Compartment();
  const readOnlyCompartment = new Compartment();
  let view = null;

  function resolveThemeMode(explicit) {
    const raw = explicit || (typeof getTheme === 'function' ? getTheme() : null);
    if (raw === 'dark' || raw === 'light') return raw;
    const attr = doc.documentElement?.getAttribute?.('data-theme') || doc.documentElement?.dataset?.theme;
    return attr === 'dark' ? 'dark' : 'light';
  }

  function themeExtensions(mode) {
    return mode === 'dark'
      ? [vsDarkEditorTheme, syntaxHighlighting(vsDarkHighlight)]
      : [vsLightEditorTheme, syntaxHighlighting(vsLightHighlight)];
  }

  function syncTextareaFromEditor(text, selFrom, selTo) {
    currentContent = text;
    if (!textarea) return;
    isSyncing = true;
    try {
      if (textarea.value !== text) textarea.value = text;
      if (Number.isInteger(selFrom) && Number.isInteger(selTo) && typeof textarea.setSelectionRange === 'function') {
        try { textarea.setSelectionRange(selFrom, selTo); } catch {}
      }
    } finally {
      isSyncing = false;
    }
  }

  function updateCursorMeta() {
    const lang = detectLanguage(currentPath);
    const labelMap = {
      html: 'HTML', xml: 'XML/SVG', css: 'CSS', javascript: 'JavaScript', jsx: 'JSX',
      typescript: 'TypeScript', tsx: 'TSX', json: 'JSON', markdown: 'Markdown', python: 'Python', text: '纯文本'
    };
    let line = 1;
    let col = 1;
    let selLen = 0;
    if (view) {
      const sel = view.state.selection.main;
      const lineObj = view.state.doc.lineAt(sel.head);
      line = lineObj.number;
      col = sel.head - lineObj.from + 1;
      selLen = Math.abs(sel.to - sel.from);
    }
    const selStr = selLen > 0 ? ` · 已选 ${selLen} 字符` : '';
    crumbMetaEl.textContent = `${labelMap[lang] || '源码'} · 第 ${line} 行，第 ${col} 列${selStr}`;
  }

  function renderMarkdownPreview() {
    const text = getValue();
    const headings = [];
    renderMarkdownInto(mdBody, text, {
      highlightCode: highlightCodeToDOM,
      onHeading: h => headings.push(h)
    });
    if (headings.length >= 2) {
      const frag = doc.createDocumentFragment();
      for (const h of headings.slice(0, 24)) {
        const b = doc.createElement('button');
        b.type = 'button';
        b.className = 'cw-toc-item level-' + Math.min(4, h.level);
        b.textContent = h.text.replace(/[`*_~]/g, '');
        b.addEventListener?.('click', () => {
          h.element?.scrollIntoView?.({ behavior: 'smooth', block: 'start' });
        });
        frag.append(b);
      }
      mdToc.replaceChildren(frag);
      mdToc.hidden = false;
    } else {
      mdToc.replaceChildren();
      mdToc.hidden = true;
    }
  }

  function scheduleMarkdownPreview() {
    if (!isMarkdownPath(currentPath) || mdMode === 'source') return;
    if (mdDebounceTimer) clearTimeout(mdDebounceTimer);
    mdDebounceTimer = setTimeout(() => {
      mdDebounceTimer = null;
      if (!destroyed) renderMarkdownPreview();
    }, 110);
  }

  function applyMarkdownLayout() {
    const isMd = isMarkdownPath(currentPath);
    mdSeg.hidden = !isMd;
    formatBtn.hidden = isMd && mdMode === 'preview';
    root.setAttribute('data-md-mode', isMd ? mdMode : 'source');

    if (!isMd) {
      editorHost.hidden = false;
      mdPreview.hidden = true;
      return;
    }
    for (const [key, btn] of Object.entries(mdModeButtons)) {
      const active = key === mdMode;
      btn.classList?.toggle('is-active', active);
      btn.setAttribute('aria-pressed', String(active));
    }
    if (mdMode === 'preview') {
      editorHost.hidden = true;
      mdPreview.hidden = false;
      renderMarkdownPreview();
    } else if (mdMode === 'split') {
      editorHost.hidden = false;
      mdPreview.hidden = false;
      renderMarkdownPreview();
    } else {
      editorHost.hidden = false;
      mdPreview.hidden = true;
    }
  }

  function setMarkdownMode(mode) {
    if (!['preview', 'split', 'source'].includes(mode)) return;
    mdMode = mode;
    applyMarkdownLayout();
  }

  function mountEditor(initialText, lang) {
    if (!canMountCodeMirror(doc)) return;
    currentTheme = resolveThemeMode();
    root.setAttribute('data-cw-theme', currentTheme);

    const state = EditorState.create({
      doc: initialText,
      extensions: [
        lineNumbers(),
        highlightActiveLineGutter(),
        highlightActiveLine(),
        drawSelection(),
        foldGutter(),
        bracketMatching(),
        closeBrackets(),
        indentOnInput(),
        history(),
        highlightSelectionMatches(),
        autocompletion(),
        lineHighlightField,
        keymap.of([
          ...closeBracketsKeymap,
          ...defaultKeymap,
          ...historyKeymap,
          ...foldKeymap,
          ...searchKeymap,
          ...completionKeymap,
          indentWithTab
        ]),
        languageCompartment.of(cmLanguageExtensionFor(lang)),
        themeCompartment.of(themeExtensions(currentTheme)),
        wrapCompartment.of(wrapEnabled ? EditorView.lineWrapping : []),
        readOnlyCompartment.of(EditorState.readOnly.of(false)),
        EditorView.updateListener.of(update => {
          if (update.docChanged) {
            const next = update.state.doc.toString();
            const sel = update.state.selection.main;
            syncTextareaFromEditor(next, sel.from, sel.to);
            if (!isSyncing && typeof onBufferChange === 'function') {
              onBufferChange(next, currentPath);
            }
            scheduleMarkdownPreview();
          } else if (update.selectionSet) {
            const sel = update.state.selection.main;
            syncTextareaFromEditor(update.state.doc.toString(), sel.from, sel.to);
          }
          if (update.docChanged || update.selectionSet) {
            updateCursorMeta();
          }
        })
      ]
    });
    view = new EditorView({ state, parent: editorHost });
  }

  function getProjectData() {
    const project = typeof getProject === 'function' ? getProject() : null;
    const files = project?.files && typeof project.files === 'object' ? project.files : null;
    const filePaths = files ? Object.keys(files).sort() : [];
    const isMultiFile = filePaths.length > 0;
    return { project, files, filePaths, isMultiFile };
  }

  function renderBreadcrumb() {
    const frag = doc.createDocumentFragment();
    const parts = (currentPath || 'index.html').split('/').filter(Boolean);
    parts.forEach((seg, idx) => {
      if (idx > 0) {
        const sep = doc.createElement('span');
        sep.className = 'cw-crumb-sep';
        sep.textContent = '/';
        frag.append(sep);
      }
      const span = doc.createElement('span');
      span.className = idx === parts.length - 1 ? 'cw-crumb-file' : 'cw-crumb-dir';
      span.textContent = seg;
      frag.append(span);
    });
    crumbPathEl.replaceChildren(frag);
    updateCursorMeta();
  }

  function renderTabs(filePaths, isMultiFile) {
    if (!isMultiFile) {
      openTabs = [currentPath || 'index.html'];
    } else {
      openTabs = openTabs.filter(p => filePaths.includes(p));
      if (currentPath && filePaths.includes(currentPath) && !openTabs.includes(currentPath)) {
        openTabs.push(currentPath);
      }
      if (!openTabs.length && filePaths.length) openTabs.push(filePaths[0]);
    }

    const frag = doc.createDocumentFragment();
    for (const tabPath of openTabs) {
      const active = tabPath === currentPath;
      const tab = doc.createElement('div');
      tab.className = 'cw-tab' + (active ? ' is-active' : '');
      tab.setAttribute('role', 'tab');
      tab.setAttribute('aria-selected', String(active));
      tab.setAttribute('data-cw-tab', tabPath);

      const btn = doc.createElement('button');
      btn.type = 'button';
      btn.className = 'cw-tab-btn';
      const badge = fileBadgeInfo(tabPath);
      const badgeEl = doc.createElement('span');
      badgeEl.className = 'cw-file-badge ' + badge.cls;
      badgeEl.textContent = badge.text;
      const nameEl = doc.createElement('span');
      nameEl.className = 'cw-tab-name';
      nameEl.textContent = tabPath.split('/').pop();
      btn.title = tabPath;
      btn.append(badgeEl, nameEl);
      btn.addEventListener?.('click', () => openFile(tabPath));
      tab.append(btn);

      if (isMultiFile && openTabs.length > 1) {
        const closeBtn = doc.createElement('button');
        closeBtn.type = 'button';
        closeBtn.className = 'cw-tab-close';
        closeBtn.title = '关闭标签';
        closeBtn.setAttribute('aria-label', '关闭 ' + tabPath);
        closeBtn.append(createSvgIcon(doc, 'close', 'cw-icon xs'));
        closeBtn.addEventListener?.('click', e => {
          e.stopPropagation?.();
          const idx = openTabs.indexOf(tabPath);
          openTabs = openTabs.filter(p => p !== tabPath);
          if (tabPath === currentPath && openTabs.length) {
            openFile(openTabs[Math.max(0, idx - 1)]);
          } else {
            renderTabs(filePaths, isMultiFile);
          }
        });
        tab.append(closeBtn);
      }
      frag.append(tab);
    }
    tabsEl.replaceChildren(frag);
  }

  function closeInlineForm() {
    inlineEditMode = null;
    pendingDeletePath = '';
    inlineForm.hidden = true;
    inlineForm.replaceChildren();
  }

  function showInlineInput({ kind, initialValue = '', placeholder = '', onConfirm }) {
    inlineEditMode = { kind };
    pendingDeletePath = '';
    const input = doc.createElement('input');
    input.type = 'text';
    input.className = 'cw-inline-input';
    input.value = initialValue;
    input.placeholder = placeholder;
    input.setAttribute('aria-label', placeholder);

    const okBtn = doc.createElement('button');
    okBtn.type = 'button';
    okBtn.className = 'cw-inline-btn primary';
    okBtn.textContent = '确定';

    const cancelBtn = doc.createElement('button');
    cancelBtn.type = 'button';
    cancelBtn.className = 'cw-inline-btn';
    cancelBtn.textContent = '取消';

    const submit = () => {
      const val = input.value.trim().replace(/^\/+/, '');
      if (!val) { closeInlineForm(); return; }
      closeInlineForm();
      onConfirm(val);
    };

    okBtn.addEventListener?.('click', submit);
    cancelBtn.addEventListener?.('click', closeInlineForm);
    input.addEventListener?.('keydown', e => {
      if (e.key === 'Enter') { e.preventDefault?.(); submit(); }
      else if (e.key === 'Escape') { e.preventDefault?.(); closeInlineForm(); }
    });

    inlineForm.replaceChildren(input, okBtn, cancelBtn);
    inlineForm.hidden = false;
    input.focus?.();
    input.select?.();
  }

  function showDeleteConfirm(targetPath) {
    pendingDeletePath = targetPath;
    const msg = doc.createElement('span');
    msg.className = 'cw-inline-msg';
    msg.textContent = `删除 ${targetPath.split('/').pop()}？`;
    const okBtn = doc.createElement('button');
    okBtn.type = 'button';
    okBtn.className = 'cw-inline-btn danger';
    okBtn.textContent = '确认删除';
    const cancelBtn = doc.createElement('button');
    cancelBtn.type = 'button';
    cancelBtn.className = 'cw-inline-btn';
    cancelBtn.textContent = '取消';
    okBtn.addEventListener?.('click', () => {
      const p = pendingDeletePath;
      closeInlineForm();
      if (p) onDeleteFile?.(p);
    });
    cancelBtn.addEventListener?.('click', closeInlineForm);
    inlineForm.replaceChildren(msg, okBtn, cancelBtn);
    inlineForm.hidden = false;
  }

  function renderTree(project, files, filePaths, isMultiFile) {
    newFileBtn.hidden = typeof onCreateFile !== 'function';
    renameFileBtn.hidden = !isMultiFile || typeof onRenameFile !== 'function';
    deleteFileBtn.hidden = !isMultiFile || typeof onDeleteFile !== 'function' || filePaths.length <= 1;

    const frag = doc.createDocumentFragment();
    if (isMultiFile) {
      sideTitle.textContent = `工程文件 (${filePaths.length})`;
      const tree = buildDirectoryTree(filePaths);
      const renderNode = (node, depth) => {
        for (const child of node.children) {
          if (child.type === 'dir') {
            const collapsed = collapsedDirs.has(child.path);
            const row = doc.createElement('button');
            row.type = 'button';
            row.className = 'cw-tree-row cw-tree-dir';
            row.style.paddingLeft = `${10 + depth * 14}px`;
            row.append(
              createSvgIcon(doc, collapsed ? 'chevronRight' : 'chevronDown', 'cw-icon xs'),
              createSvgIcon(doc, 'folder', 'cw-icon sm'),
              Object.assign(doc.createElement('span'), { className: 'cw-tree-name', textContent: child.name })
            );
            row.addEventListener?.('click', () => {
              if (collapsedDirs.has(child.path)) collapsedDirs.delete(child.path);
              else collapsedDirs.add(child.path);
              renderTree(project, files, filePaths, isMultiFile);
            });
            frag.append(row);
            if (!collapsed) renderNode(child, depth + 1);
          } else {
            const active = child.path === currentPath;
            const badge = fileBadgeInfo(child.path);
            const row = doc.createElement('button');
            row.type = 'button';
            row.className = 'cw-tree-row cw-tree-file' + (active ? ' is-active' : '');
            row.setAttribute('data-cw-file', child.path);
            row.style.paddingLeft = `${16 + depth * 14}px`;
            const b = doc.createElement('span');
            b.className = 'cw-file-badge ' + badge.cls;
            b.textContent = badge.text;
            const name = doc.createElement('span');
            name.className = 'cw-tree-name';
            name.textContent = child.name;
            row.title = child.path;
            row.append(b, name);
            row.addEventListener?.('click', () => openFile(child.path));
            frag.append(row);
          }
        }
      };
      renderNode(tree, 0);
    } else {
      sideTitle.textContent = '单文件结构';
      const src = getValue() || project?.source || '';
      const segments = sourceFiles(src).files || [];
      for (const seg of segments) {
        const badge = fileBadgeInfo(seg.path);
        const row = doc.createElement('button');
        row.type = 'button';
        row.className = 'cw-tree-row cw-tree-file';
        row.setAttribute('data-cw-segment', seg.path);
        row.style.paddingLeft = '12px';
        const b = doc.createElement('span');
        b.className = 'cw-file-badge ' + badge.cls;
        b.textContent = badge.text;
        const name = doc.createElement('span');
        name.className = 'cw-tree-name';
        name.textContent = seg.path;
        const size = doc.createElement('span');
        size.className = 'cw-tree-size';
        size.textContent = `${Math.max(0, seg.end - seg.start)}`;
        row.append(b, name, size);
        row.addEventListener?.('click', () => {
          jumpToOffset(seg.start, seg.tag ? Math.min(seg.end, seg.start + 120) : seg.start);
        });
        frag.append(row);
      }
    }
    treeEl.replaceChildren(frag);
  }

  function jumpToOffset(from, to = from) {
    if (!view) return;
    const max = view.state.doc.length;
    const a = Math.max(0, Math.min(from, max));
    const b = Math.max(a, Math.min(to, max));
    view.dispatch({
      selection: { anchor: a, head: b },
      effects: EditorView.scrollIntoView(a, { y: 'center' })
    });
    view.focus();
  }

  function applyLineHighlight(lineStart, lineEnd) {
    if (!view) return;
    if (!lineStart || lineStart < 1) {
      view.dispatch({ effects: setHighlightLinesEffect.of(null) });
      return;
    }
    const total = view.state.doc.lines;
    const startLine = Math.max(1, Math.min(lineStart, total));
    const endLine = Math.max(startLine, Math.min(lineEnd || startLine, total));
    const lineObj = view.state.doc.line(startLine);
    view.dispatch({
      selection: { anchor: lineObj.from },
      effects: [
        setHighlightLinesEffect.of({ lineStart: startLine, lineEnd: endLine }),
        EditorView.scrollIntoView(lineObj.from, { y: 'center' })
      ]
    });
  }

  function setValue(text) {
    const next = String(text ?? '');
    currentContent = next;
    syncTextareaFromEditor(next);
    if (view) {
      const prev = view.state.doc.toString();
      if (prev !== next) {
        isSyncing = true;
        try {
          view.dispatch({ changes: { from: 0, to: prev.length, insert: next } });
        } finally {
          isSyncing = false;
        }
      }
    }
    if (isMarkdownPath(currentPath) && mdMode !== 'source') renderMarkdownPreview();
    updateCursorMeta();
  }

  function getValue() {
    if (view) return view.state.doc.toString();
    return textarea ? String(textarea.value || '') : currentContent;
  }

  function setLanguageForPath(path) {
    if (!view) return;
    const lang = detectLanguage(path);
    view.dispatch({
      effects: languageCompartment.reconfigure(cmLanguageExtensionFor(lang))
    });
  }

  function openFile(path, opts = {}) {
    const { project, files, filePaths, isMultiFile } = getProjectData();
    const targetPath = path || currentPath || (isMultiFile ? filePaths[0] : (project?.name || 'index.html'));
    const pathChanged = targetPath !== currentPath;
    currentPath = targetPath;

    if (pathChanged && typeof onSelectFile === 'function') {
      onSelectFile(targetPath);
    }

    if (isMultiFile && files && Object.hasOwn(files, targetPath)) {
      if (!openTabs.includes(targetPath)) openTabs.push(targetPath);
      setValue(files[targetPath]);
    } else if (!isMultiFile && project?.source != null) {
      setValue(textarea?.value || project.source);
    }

    setLanguageForPath(targetPath);

    if (isMarkdownPath(targetPath)) {
      if (opts.mode && ['preview', 'split', 'source'].includes(opts.mode)) {
        mdMode = opts.mode;
      } else if (opts.lineStart) {
        mdMode = 'source';
      } else if (pathChanged) {
        mdMode = 'preview';
      }
    }

    applyMarkdownLayout();
    renderTabs(filePaths, isMultiFile);
    renderTree(project, files, filePaths, isMultiFile);
    renderBreadcrumb();

    if (opts.lineStart) {
      applyLineHighlight(opts.lineStart, opts.lineEnd || opts.lineStart);
    }
  }

  function refresh() {
    if (destroyed) return;
    const { project, files, filePaths, isMultiFile } = getProjectData();
    const activeFromHost = typeof getActiveFile === 'function' ? getActiveFile() : null;
    const nextPath = isMultiFile
      ? (activeFromHost && Object.hasOwn(files, activeFromHost)
          ? activeFromHost
          : (currentPath && Object.hasOwn(files, currentPath)
              ? currentPath
              : (Object.hasOwn(files, 'index.html') ? 'index.html' : filePaths[0])))
      : (activeFromHost || project?.name || 'index.html');

    const pathChanged = nextPath !== currentPath;
    currentPath = nextPath;

    const hostText = isMultiFile && files && Object.hasOwn(files, nextPath)
      ? files[nextPath]
      : (textarea ? textarea.value : (project?.source || ''));

    if (hostText !== getValue()) setValue(hostText);
    setLanguageForPath(currentPath);
    setTheme(resolveThemeMode());

    if (isMarkdownPath(currentPath) && pathChanged) {
      mdMode = 'preview';
    }
    applyMarkdownLayout();
    renderTabs(filePaths, isMultiFile);
    renderTree(project, files, filePaths, isMultiFile);
    renderBreadcrumb();
  }

  function formatCurrent() {
    const before = getValue();
    const after = formatSourceCode(before, currentPath);
    const changed = after !== before;
    if (changed) {
      setValue(after);
      onBufferChange?.(after, currentPath);
    }
    return { changed, value: after };
  }

  function findNext(query, dir = 1, reset = false) {
    const q = String(query || '');
    if (!q) {
      lastFindQuery = '';
      lastFindPos = -1;
      return { total: 0, index: 0, from: -1, to: -1 };
    }
    const text = getValue();
    const hay = text.toLowerCase();
    const needle = q.toLowerCase();
    const positions = [];
    let idx = hay.indexOf(needle);
    while (idx !== -1 && positions.length < 5000) {
      positions.push(idx);
      idx = hay.indexOf(needle, idx + needle.length);
    }
    if (!positions.length) {
      return { total: 0, index: 0, from: -1, to: -1 };
    }
    let pick = 0;
    if (reset || q !== lastFindQuery || lastFindPos < 0) {
      pick = 0;
    } else if (dir < 0) {
      const prev = positions.filter(p => p < lastFindPos);
      pick = prev.length ? prev.length - 1 : positions.length - 1;
    } else {
      const nextIdx = positions.findIndex(p => p > lastFindPos);
      pick = nextIdx >= 0 ? nextIdx : 0;
    }
    const from = positions[pick];
    const to = from + needle.length;
    lastFindQuery = q;
    lastFindPos = from;
    if (isMarkdownPath(currentPath) && mdMode === 'preview') setMarkdownMode('source');
    if (view) {
      view.dispatch({
        selection: { anchor: from, head: to },
        effects: EditorView.scrollIntoView(from, { y: 'center' })
      });
    } else if (textarea?.setSelectionRange) {
      textarea.setSelectionRange(from, to);
    }
    return { total: positions.length, index: pick + 1, from, to };
  }

  function setWrap(enabled) {
    wrapEnabled = enabled !== false;
    if (view) {
      view.dispatch({
        effects: wrapCompartment.reconfigure(wrapEnabled ? EditorView.lineWrapping : [])
      });
    }
  }

  function getSelectionText() {
    if (view) {
      const sel = view.state.selection.main;
      return view.state.doc.sliceString(sel.from, sel.to);
    }
    if (textarea) {
      const start = textarea.selectionStart || 0;
      const end = textarea.selectionEnd || 0;
      return String(textarea.value || '').slice(start, end);
    }
    return '';
  }

  function setTheme(theme) {
    const resolved = resolveThemeMode(theme === 'auto' ? null : theme);
    if (resolved === currentTheme && root.getAttribute('data-cw-theme') === resolved) return;
    currentTheme = resolved;
    root.setAttribute('data-cw-theme', resolved);
    if (view) {
      view.dispatch({
        effects: themeCompartment.reconfigure(themeExtensions(resolved))
      });
    }
  }

  function focus() {
    if (isMarkdownPath(currentPath) && mdMode === 'preview') {
      mdPreview.focus?.();
      return;
    }
    if (view) view.focus();
    else textarea?.focus?.();
  }

  // 绑定顶栏与资源管理器交互
  sidebarToggleBtn.addEventListener?.('click', () => {
    sidebarCollapsed = !sidebarCollapsed;
    root.classList?.toggle('cw-sidebar-collapsed', sidebarCollapsed);
  });

  formatBtn.addEventListener?.('click', () => {
    formatCurrent();
  });

  newFileBtn.addEventListener?.('click', () => {
    showInlineInput({
      kind: 'create',
      placeholder: '新建路径，如 src/app.js 或 notes.md',
      onConfirm: newPath => {
        onCreateFile?.(newPath);
        refresh();
      }
    });
  });

  renameFileBtn.addEventListener?.('click', () => {
    if (!currentPath) return;
    showInlineInput({
      kind: 'rename',
      initialValue: currentPath,
      placeholder: '输入新的文件路径',
      onConfirm: newPath => {
        if (newPath !== currentPath) {
          const old = currentPath;
          onRenameFile?.(old, newPath);
          openTabs = openTabs.map(t => (t === old ? newPath : t));
          currentPath = newPath;
          refresh();
        }
      }
    });
  });

  deleteFileBtn.addEventListener?.('click', () => {
    if (!currentPath) return;
    showDeleteConfirm(currentPath);
  });

  // 初始挂载
  const initData = getProjectData();
  currentPath = (typeof getActiveFile === 'function' ? getActiveFile() : null)
    || (initData.isMultiFile ? (Object.hasOwn(initData.files, 'index.html') ? 'index.html' : initData.filePaths[0]) : (initData.project?.name || 'index.html'));
  const initText = initData.isMultiFile && initData.files && Object.hasOwn(initData.files, currentPath)
    ? initData.files[currentPath]
    : (textarea ? String(textarea.value || '') : String(initData.project?.source || ''));
  syncTextareaFromEditor(initText);
  mountEditor(initText, detectLanguage(currentPath));
  applyMarkdownLayout();
  renderTabs(initData.filePaths, initData.isMultiFile);
  renderTree(initData.project, initData.files, initData.filePaths, initData.isMultiFile);
  renderBreadcrumb();

  function destroy() {
    if (destroyed) return;
    destroyed = true;
    if (mdDebounceTimer) { clearTimeout(mdDebounceTimer); mdDebounceTimer = null; }
    if (view) { view.destroy(); view = null; }
    root.remove?.();
    if (textarea) {
      textarea.classList?.remove('cw-legacy-textarea');
      textarea.hidden = false;
    }
  }

  return {
    refresh,
    openFile,
    getValue,
    setValue,
    formatCurrent,
    findNext,
    setWrap,
    getSelectionText,
    setTheme,
    focus,
    destroy,
    getMode: () => mdMode,
    setMode: setMarkdownMode,
    getActivePath: () => currentPath,
    element: root,
    quoteSelection: () => onQuoteSelection?.(getSelectionText(), currentPath),
    preview: () => onPreview?.()
  };
}
