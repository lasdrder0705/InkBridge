import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import parser from '@babel/parser';

const ROOT = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
const SRC_DIR = path.join(ROOT, 'src');

const BROWSER_GLOBALS = new Set([
  'window', 'document', 'globalThis', 'console', 'Math', 'Date', 'JSON', 'Object', 'Array', 'String', 'Number', 'Boolean',
  'Symbol', 'BigInt', 'Map', 'Set', 'WeakMap', 'WeakSet', 'Promise', 'Error', 'TypeError', 'RangeError', 'SyntaxError',
  'ReferenceError', 'URIError', 'EvalError', 'AggregateError', 'RegExp', 'Function', 'Proxy', 'Reflect', 'Intl',
  'URL', 'URLSearchParams', 'Blob', 'File', 'FileReader', 'FormData', 'Headers', 'Request', 'Response', 'fetch',
  'AbortController', 'AbortSignal', 'DOMException', 'Event', 'CustomEvent', 'EventTarget', 'MessageChannel',
  'TextEncoder', 'TextDecoder', 'Uint8Array', 'Int8Array', 'Uint16Array', 'Int16Array', 'Uint32Array', 'Int32Array',
  'Float32Array', 'Float64Array', 'Uint8ClampedArray', 'ArrayBuffer', 'SharedArrayBuffer', 'DataView', 'BigInt64Array', 'BigUint64Array',
  'ReadableStream', 'WritableStream', 'TransformStream', 'CompressionStream', 'DecompressionStream',
  'setTimeout', 'clearTimeout', 'setInterval', 'clearInterval', 'queueMicrotask', 'requestAnimationFrame', 'cancelAnimationFrame',
  'performance', 'navigator', 'location', 'history', 'screen', 'localStorage', 'sessionStorage', 'crypto', 'atob', 'btoa',
  'encodeURI', 'decodeURI', 'encodeURIComponent', 'decodeURIComponent', 'isNaN', 'isFinite', 'parseInt', 'parseFloat',
  'undefined', 'NaN', 'Infinity', 'arguments', 'ResizeObserver', 'MutationObserver', 'IntersectionObserver', 'Image',
  'HTMLCanvasElement', 'HTMLElement', 'Element', 'Node', 'NodeFilter', 'DocumentFragment', 'CSS', 'getComputedStyle',
  'matchMedia', 'innerWidth', 'innerHeight', 'devicePixelRatio', 'structuredClone', 'self', 'WebAssembly',
  'PointerEvent', 'MouseEvent', 'KeyboardEvent', 'Option', 'DOMParser', 'XMLSerializer', 'NodeIterator', 'Range', 'Selection',
  'Buffer', 'process', 'alert', 'confirm', 'prompt', 'CSSStyleSheet', 'FontFace', 'FileList', 'DataTransfer', 'ClipboardItem'
]);

function walkJsFiles(dir) {
  const out = [];
  for (const entry of fs.readdirSync(dir, { withFileTypes: true })) {
    const full = path.join(dir, entry.name);
    if (entry.isDirectory()) out.push(...walkJsFiles(full));
    else if (entry.name.endsWith('.js')) out.push(full);
  }
  return out.sort();
}

function collectPatternBindings(node, target) {
  if (!node) return;
  switch (node.type) {
    case 'Identifier':
      target.add(node.name);
      break;
    case 'ObjectPattern':
      for (const prop of node.properties) {
        collectPatternBindings(prop.type === 'RestElement' ? prop.argument : prop.value, target);
      }
      break;
    case 'ArrayPattern':
      for (const el of node.elements) collectPatternBindings(el, target);
      break;
    case 'RestElement':
      collectPatternBindings(node.argument, target);
      break;
    case 'AssignmentPattern':
      collectPatternBindings(node.left, target);
      break;
  }
}

function findUndeclaredIdentifiers(filePath) {
  const code = fs.readFileSync(filePath, 'utf8');
  const ast = parser.parse(code, { sourceType: 'module', plugins: ['importAttributes'] });
  const issues = [];

  function hoistStatements(stmts, fnScope, blockScope) {
    for (const stmt of stmts || []) {
      if (!stmt) continue;
      if (stmt.type === 'FunctionDeclaration' && stmt.id) {
        blockScope.add(stmt.id.name);
      } else if (stmt.type === 'ClassDeclaration' && stmt.id) {
        blockScope.add(stmt.id.name);
      } else if (stmt.type === 'VariableDeclaration') {
        const dst = stmt.kind === 'var' ? fnScope : blockScope;
        for (const decl of stmt.declarations) collectPatternBindings(decl.id, dst);
      } else if (stmt.type === 'ImportDeclaration') {
        for (const sp of stmt.specifiers) blockScope.add(sp.local.name);
      } else if (stmt.type === 'ExportNamedDeclaration' && stmt.declaration) {
        hoistStatements([stmt.declaration], fnScope, blockScope);
      } else if (stmt.type === 'ExportDefaultDeclaration' && stmt.declaration &&
          (stmt.declaration.type === 'FunctionDeclaration' || stmt.declaration.type === 'ClassDeclaration') &&
          stmt.declaration.id) {
        blockScope.add(stmt.declaration.id.name);
      }
    }
  }

  function isDeclared(name, scopes) {
    if (BROWSER_GLOBALS.has(name)) return true;
    for (let i = scopes.length - 1; i >= 0; i--) {
      if (scopes[i].has(name)) return true;
    }
    return false;
  }

  function bindPatternWithDefaults(node, bindingScope, scopes, fnScope) {
    if (!node) return;
    switch (node.type) {
      case 'Identifier':
        bindingScope.add(node.name);
        break;
      case 'AssignmentPattern':
        walkNode(node.right, scopes, fnScope);
        bindPatternWithDefaults(node.left, bindingScope, scopes, fnScope);
        break;
      case 'ObjectPattern':
        for (const prop of node.properties) {
          if (prop.type === 'RestElement') {
            bindPatternWithDefaults(prop.argument, bindingScope, scopes, fnScope);
          } else {
            if (prop.computed) walkNode(prop.key, scopes, fnScope);
            bindPatternWithDefaults(prop.value, bindingScope, scopes, fnScope);
          }
        }
        break;
      case 'ArrayPattern':
        for (const el of node.elements) bindPatternWithDefaults(el, bindingScope, scopes, fnScope);
        break;
      case 'RestElement':
        bindPatternWithDefaults(node.argument, bindingScope, scopes, fnScope);
        break;
    }
  }

  function walkFunctionParamsAndBody(params, body, extraBindings, scopes) {
    const scope = new Set(extraBindings);
    const nextScopes = [...scopes, scope];
    for (const p of params || []) {
      bindPatternWithDefaults(p, scope, nextScopes, scope);
    }
    if (body.type === 'BlockStatement') {
      hoistStatements(body.body, scope, scope);
      for (const st of body.body) walkNode(st, nextScopes, scope);
    } else {
      walkNode(body, nextScopes, scope);
    }
  }

  function walkNode(node, scopes, fnScope) {
    if (!node || typeof node !== 'object') return;
    if (Array.isArray(node)) {
      for (const item of node) walkNode(item, scopes, fnScope);
      return;
    }
    switch (node.type) {
      case 'Program': {
        const s = new Set();
        hoistStatements(node.body, s, s);
        for (const st of node.body) walkNode(st, [...scopes, s], s);
        return;
      }
      case 'BlockStatement': {
        const s = new Set();
        hoistStatements(node.body, fnScope, s);
        for (const st of node.body) walkNode(st, [...scopes, s], fnScope);
        return;
      }
      case 'FunctionDeclaration':
      case 'FunctionExpression':
      case 'ArrowFunctionExpression': {
        const extra = node.id && node.type !== 'FunctionDeclaration' ? [node.id.name] : [];
        walkFunctionParamsAndBody(node.params, node.body, extra, scopes);
        return;
      }
      case 'CatchClause': {
        const s = new Set();
        if (node.param) collectPatternBindings(node.param, s);
        hoistStatements(node.body.body, fnScope, s);
        for (const st of node.body.body) walkNode(st, [...scopes, s], fnScope);
        return;
      }
      case 'ForStatement': {
        const s = new Set();
        if (node.init && node.init.type === 'VariableDeclaration') hoistStatements([node.init], fnScope, s);
        const sc = [...scopes, s];
        walkNode(node.init, sc, fnScope);
        walkNode(node.test, sc, fnScope);
        walkNode(node.update, sc, fnScope);
        walkNode(node.body, sc, fnScope);
        return;
      }
      case 'ForInStatement':
      case 'ForOfStatement': {
        const s = new Set();
        if (node.left && node.left.type === 'VariableDeclaration') hoistStatements([node.left], fnScope, s);
        const sc = [...scopes, s];
        walkNode(node.right, sc, fnScope);
        if (node.left.type !== 'VariableDeclaration') walkNode(node.left, sc, fnScope);
        walkNode(node.body, sc, fnScope);
        return;
      }
      case 'SwitchStatement': {
        walkNode(node.discriminant, scopes, fnScope);
        const s = new Set();
        for (const c of node.cases) hoistStatements(c.consequent, fnScope, s);
        for (const c of node.cases) {
          walkNode(c.test, [...scopes, s], fnScope);
          walkNode(c.consequent, [...scopes, s], fnScope);
        }
        return;
      }
      case 'ClassDeclaration':
      case 'ClassExpression': {
        const s = new Set();
        if (node.id && node.type === 'ClassExpression') s.add(node.id.name);
        walkNode(node.superClass, scopes, fnScope);
        walkNode(node.body, [...scopes, s], fnScope);
        return;
      }
      case 'ClassProperty':
      case 'ClassPrivateProperty':
        if (node.computed) walkNode(node.key, scopes, fnScope);
        walkNode(node.value, scopes, fnScope);
        return;
      case 'ClassMethod':
      case 'ClassPrivateMethod':
      case 'ObjectMethod':
        if (node.computed) walkNode(node.key, scopes, fnScope);
        walkFunctionParamsAndBody(node.params, node.body, [], scopes);
        return;
      case 'PrivateName':
        return;
      case 'VariableDeclarator':
        bindPatternWithDefaults(node.id, scopes[scopes.length - 1], scopes, fnScope);
        walkNode(node.init, scopes, fnScope);
        return;
      case 'MemberExpression':
      case 'OptionalMemberExpression':
        walkNode(node.object, scopes, fnScope);
        if (node.computed) walkNode(node.property, scopes, fnScope);
        return;
      case 'ObjectProperty':
        if (node.computed) walkNode(node.key, scopes, fnScope);
        walkNode(node.value, scopes, fnScope);
        return;
      case 'ImportDeclaration':
      case 'ExportAllDeclaration':
      case 'MetaProperty':
        return;
      case 'ExportNamedDeclaration':
        if (node.declaration) walkNode(node.declaration, scopes, fnScope);
        else if (!node.source) {
          for (const sp of node.specifiers) {
            if (!isDeclared(sp.local.name, scopes)) {
              issues.push(`${path.relative(ROOT, filePath)}:${sp.loc?.start.line} undeclared export "${sp.local.name}"`);
            }
          }
        }
        return;
      case 'LabeledStatement':
        walkNode(node.body, scopes, fnScope);
        return;
      case 'BreakStatement':
      case 'ContinueStatement':
        return;
      case 'UnaryExpression':
        if (node.operator === 'typeof' && node.argument.type === 'Identifier') return;
        walkNode(node.argument, scopes, fnScope);
        return;
      case 'Identifier':
        if (!isDeclared(node.name, scopes)) {
          issues.push(`${path.relative(ROOT, filePath)}:${node.loc?.start.line}:${node.loc?.start.column} undeclared "${node.name}"`);
        }
        return;
      default:
        for (const key of Object.keys(node)) {
          if (['loc', 'start', 'end', 'type', 'extra', 'leadingComments', 'trailingComments', 'innerComments'].includes(key)) continue;
          walkNode(node[key], scopes, fnScope);
        }
    }
  }

  walkNode(ast.program, [], new Set());
  return issues;
}

test('静态 AST 门禁：src/**/*.js 零未声明或跨块级作用域泄漏变量（杜绝 try->finally ReferenceError）', () => {
  const files = walkJsFiles(SRC_DIR);
  assert.ok(files.length >= 20, '应扫描全部 src JS 文件');
  const allIssues = [];
  for (const file of files) {
    allIssues.push(...findUndeclaredIdentifiers(file));
  }
  assert.deepEqual(allIssues, [], '检测到未声明或作用域越界变量：\n' + allIssues.join('\n'));
});
