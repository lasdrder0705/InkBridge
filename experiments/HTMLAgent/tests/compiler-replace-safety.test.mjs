import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import parser from '@babel/parser';
import { bundleVirtualFiles, injectOfflineAutoMath } from '../src/compiler.js';
import { createScaffold } from '../src/scaffolds.js';
import { fromFiles, fromHTML } from '../src/project.js';
import { runAgent } from '../src/agent.js';
import { configured, defaultPreferences, inferContextWindow, modelFeatures, outputTarget } from '../src/runtime.js';

const ROOT = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
const REPO_ROOT = path.resolve(ROOT, '../..');
const PACKED_HTML = path.join(ROOT, 'native/Packed/editor.html');

function extractInlineScripts(html) {
  const out = [];
  for (const m of html.matchAll(/<script\b([^>]*)>([\s\S]*?)<\/script>/gi)) {
    out.push({ attrs: m[1] || '', code: m[2] || '' });
  }
  return out;
}

function assertAllScriptsParse(html, label) {
  const scripts = extractInlineScripts(html);
  assert.ok(scripts.length > 0, `${label}: 应至少包含 1 个 <script>`);
  for (let i = 0; i < scripts.length; i++) {
    try {
      // eslint-disable-next-line no-new-func
      new Function(scripts[i].code);
    } catch (err) {
      assert.fail(`${label}: 第 ${i + 1} 个 <script${scripts[i].attrs}> 存在语法错误：${err.name}: ${err.message}`);
    }
  }
}

test('compiler.js：bundleVirtualFiles 与 injectOfflineAutoMath 免疫 $& / $$ / $\' / $` 替换元字符注入，所有 <script> 零 SyntaxError', () => {
  // 1. 多文件数学脚手架（自带离线 KaTeX + InkBridgeMath + function-plot）
  const scaffold = createScaffold('math-interactive', '三角函数 | 和差化积与积化和差');
  scaffold.files['scripts/tricky-replace.js'] = [
    'export function checkDollars(el) {',
    '  const a = el && el.tagName;',
    '  const pat1 = "$&";',
    '  const pat2 = "$$";',
    '  const pat3 = "$\'";',
    '  const pat4 = "$`";',
    '  const bodyStr = "</body>";',
    '  return [a, pat1, pat2, pat3, pat4, bodyStr].join("|");',
    '}'
  ].join('\n');
  scaffold.files['scripts/math-app.js'] =
    `import { checkDollars } from './tricky-replace.js';\nconsole.log(checkDollars(null));\n` +
    scaffold.files['scripts/math-app.js'];
  scaffold.files['styles/math.css'] += '\n/* css $& $$ $\' $` comment */\n';

  const bundled = bundleVirtualFiles(scaffold.files);
  const headCloses = bundled.html.match(/<\/head>/gi) || [];
  assert.equal(headCloses.length, 1, 'bundleVirtualFiles 输出中 </head> 应恰好出现 1 次');
  // 仅允许用户脚本字符串里那 1 处 + 文档真实闭合 </body>（共 2 处），绝不可因 $& 注入额外 </body>
  const bodyCloses = bundled.html.match(/<\/body>/gi) || [];
  assert.equal(bodyCloses.length, 2, 'bundleVirtualFiles 不得因 katex/InkBridgeMath 中的 $& 注入额外 </body>');
  assert.ok(bundled.html.includes('const pat2 = "$$";'), '用户脚本中的 "$$" 不得被 String.replace 吞成 "$"');
  assert.ok(bundled.html.includes('const pat1 = "$&";'), '用户脚本中的 "$&" 不得被替换成 </body>');
  assert.ok(bundled.html.includes('const pat3 = "$\'";'), '用户脚本中的 "$\'" 不得被替换成 </html>');
  assert.ok(bundled.html.includes('const pat4 = "$`";'), '用户脚本中的 "$`" 不得被替换成文档前缀');
  assertAllScriptsParse(bundled.html, 'bundleVirtualFiles(math-interactive)');

  // 2. 纯净 math-interactive（不含字面量 "</body>" 字符串）严格 1 个 </body>
  const cleanBundled = bundleVirtualFiles(createScaffold('math-interactive', '和差化积').files);
  assert.equal((cleanBundled.html.match(/<\/head>/gi) || []).length, 1);
  assert.equal((cleanBundled.html.match(/<\/body>/gi) || []).length, 1);
  assertAllScriptsParse(cleanBundled.html, 'bundleVirtualFiles(clean math-interactive)');

  // 3. 单文件 HTML 走 injectOfflineAutoMath（覆盖大/小写 </HEAD> </BODY> 与含公式正文）
  const singleHtml = [
    '<!doctype html>',
    '<html lang="zh-CN">',
    '<head><meta charset="utf-8"><title>三角函数</title></HEAD>',
    '<body>',
    '<h1>和差化积：$\\sin\\alpha + \\sin\\beta = 2\\sin\\frac{\\alpha+\\beta}{2}\\cos\\frac{\\alpha-\\beta}{2}$</h1>',
    '<p>$$\\cos\\alpha - \\cos\\beta = -2\\sin\\frac{\\alpha+\\beta}{2}\\sin\\frac{\\alpha-\\beta}{2}$$</p>',
    '</BODY>',
    '</html>'
  ].join('\n');
  const injected = injectOfflineAutoMath(singleHtml, { onlyIfNeeded: true });
  assert.equal((injected.match(/<\/head>/gi) || []).length, 1, 'injectOfflineAutoMath 输出中 </head> 应恰好出现 1 次');
  assert.equal((injected.match(/<\/body>/gi) || []).length, 1, 'injectOfflineAutoMath 输出中 </body> 应恰好出现 1 次');
  assert.ok(injected.includes("s.slice(0, 2) === '$$'"), 'InkBridgeMath 内的 $$ 判断必须完整保留');
  assert.ok(injected.includes("s[0] === '$'"), 'InkBridgeMath 内的 $\' 字面量必须完整保留');
  assertAllScriptsParse(injected, 'injectOfflineAutoMath(single-file)');

  // 4. insertBeforeTag 抗 <script>/<style>/注释 内闭合标签击穿（3 个关键边界场景）
  // 4a. 缺真实 </body> 但 <script> 内含 "</body>" 字符串 -> 绝不可插入 JS 字符串内
  const noBodyWithScriptStr = '<!doctype html><html><head><title>T</title></head><body><p>$x^2$</p><script>const y="</body>";</script></html>';
  const res4a = injectOfflineAutoMath(noBodyWithScriptStr, { onlyIfNeeded: true });
  assert.ok(res4a.includes('const y="</body>";'), '脚本字符串内的 "</body>" 必须保持原样不被撕裂');
  assertAllScriptsParse(res4a, 'injectOfflineAutoMath(missing real </body> with script string)');

  // 4b. <head> 内 <script> 含 "</head>" 字符串 -> 样式必须插在真实 </head> 前而非 JS 字符串内
  const headWithScriptStr = '<!doctype html><html><head><script>const x="</head>";</script><title>T</title></head><body><p>$x^2$</p></body></html>';
  const res4b = injectOfflineAutoMath(headWithScriptStr, { onlyIfNeeded: true });
  assert.ok(res4b.includes('const x="</head>";'), '<head> 内脚本字符串 "</head>" 必须完好无损');
  assertAllScriptsParse(res4b, 'injectOfflineAutoMath(head script containing </head>)');

  // 4c. </body> 后紧跟含 </body> 的 HTML 注释 -> 运行时脚本必须插在真实 </body> 前而非被注释吞掉
  const bodyWithTrailingComment = '<!doctype html><html><head><title>T</title></head><body><p>$x^2$</p></body><!-- </body> --></html>';
  const res4c = injectOfflineAutoMath(bodyWithTrailingComment, { onlyIfNeeded: true });
  const commentPos = res4c.indexOf('<!-- </body> -->');
  const runtimePos = res4c.indexOf('data-ink-runtime="inkbridge-math"');
  assert.ok(runtimePos > 0 && runtimePos < commentPos, '运行时脚本必须插入真实 </body> 之前，不得被注释吞掉');
  assertAllScriptsParse(res4c, 'injectOfflineAutoMath(trailing comment containing </body>)');
});

test('打包产物 native/Packed/editor.html 实测：insertBeforeTag 原样注入压缩版 InkBridgeMath、$&&$.closest 与真实 katex.min.js', () => {
  assert.ok(fs.existsSync(PACKED_HTML), '必须存在已重新打包的 native/Packed/editor.html');
  const packed = fs.readFileSync(PACKED_HTML, 'utf8');

  // 1. 解析打包产物主脚本 AST，同时校验：① 零非回调 </body|head> replace/replaceAll；② 提取真实打包后的 insertBeforeTag 与压缩版 InkBridgeMath
  const packedScripts = extractInlineScripts(packed);
  const mainScript = packedScripts.find(s => s.code.includes('window.InkBridgeMath&&window.InkBridgeMath.__v===1'));
  assert.ok(mainScript, '应在 Packed/editor.html 中找到主脚本与压缩版 InkBridgeMath');
  const scriptAst = parser.parse(mainScript.code, { sourceType: 'script' });

  const unsafeTagReplaces = [];
  let runtimeFnNode = null;
  let insertFnNode = null;
  (function walkAst(node) {
    if (!node || typeof node !== 'object') return;
    if (Array.isArray(node)) { node.forEach(walkAst); return; }
    if (
      node.type === 'CallExpression' &&
      node.callee?.type === 'MemberExpression' &&
      !node.callee.computed &&
      (node.callee.property?.name === 'replace' || node.callee.property?.name === 'replaceAll') &&
      node.arguments.length >= 2
    ) {
      const arg1 = node.arguments[0];
      const arg2 = node.arguments[1];
      const targetsTag =
        (arg1.type === 'RegExpLiteral' && /<\\\/(?:body|head)/i.test(arg1.pattern)) ||
        (arg1.type === 'StringLiteral' && /<\/(?:body|head)/i.test(arg1.value));
      const isCallback = arg2.type === 'ArrowFunctionExpression' || arg2.type === 'FunctionExpression';
      if (targetsTag && !isCallback) {
        unsafeTagReplaces.push(mainScript.code.slice(node.start, Math.min(node.end, node.start + 120)));
      }
    }
    if (node.type === 'FunctionDeclaration' && node.start != null && node.end != null) {
      const head = mainScript.code.slice(node.start, Math.min(node.end, node.start + 260));
      if (!runtimeFnNode && head.includes('window.InkBridgeMath&&window.InkBridgeMath.__v===1')) {
        runtimeFnNode = node;
      }
      if (!insertFnNode && head.includes('<!--') && head.includes('repeat(') && mainScript.code.slice(node.start, node.end).includes('.slice(0,')) {
        insertFnNode = node;
      }
    }
    for (const k of Object.keys(node)) {
      if (k === 'loc' || k === 'start' || k === 'end') continue;
      walkAst(node[k]);
    }
  })(scriptAst.program);

  assert.deepEqual(unsafeTagReplaces, [], 'Packed/editor.html 主脚本 AST 中不得存在非回调 </body|head> replace：\n' + unsafeTagReplaces.join('\n'));
  assert.ok(runtimeFnNode, '应在主脚本 AST 中定位到压缩后的 InkBridgeMath 函数声明');
  assert.ok(insertFnNode, '应在主脚本 AST 中定位到压缩后的 insertBeforeTag 函数声明');

  const minifiedRuntime = `(${mainScript.code.slice(runtimeFnNode.start, runtimeFnNode.end)})();`;
  const packedInsertBeforeTag = new Function(`return (${mainScript.code.slice(insertFnNode.start, insertFnNode.end)});`)();
  // esbuild 选择的局部变量名取决于全包字符频率。固定加入曾出错的语句，
  // 无论本次压缩是否恰好选中 $，都验证 $& 与 $$ 未被解释成替换模板。
  assert.ok(minifiedRuntime.includes('$$'), '压缩后的 InkBridgeMath 应包含 $$ 定界符检查');
  const runtimeWithProbe = minifiedRuntime + '\n(function($){return $&&$.closest("math")})();';

  const katexPath = path.join(REPO_ROOT, 'vendor/katex/katex.min.js');
  assert.ok(fs.existsSync(katexPath), '仓库必须存在 vendor/katex/katex.min.js');
  const katexCode = fs.readFileSync(katexPath, 'utf8');

  // 2. 直接调用打包产物里提取出的真实 packedInsertBeforeTag 注入完整 17KB 压缩版 InkBridgeMath + 真实 katex.min.js
  const sample = '<!doctype html>\n<html>\n<head><title>三角函数</title></head>\n<body>\n<h1>和差化积</h1>\n</body>\n</html>';
  const combined = `<script data-ink-runtime="katex">\n${katexCode}\n</script>\n<script data-ink-runtime="inkbridge-math">\n${minifiedRuntime}\n</script>`;
  const assembled = packedInsertBeforeTag(sample, 'body', combined, 'append');
  assert.ok(assembled.includes(combined), '真实压缩产物与 KaTeX 必须逐字保留');
  const probe = packedInsertBeforeTag(sample, 'body', '<script>' + runtimeWithProbe + '</script>', 'append');
  assert.ok(probe.includes(runtimeWithProbe), '包含 $&&$.closest 的回归样本必须逐字保留');
  assertAllScriptsParse(probe, '压缩版 InkBridgeMath 与替换模板回归样本');
  assert.equal((assembled.match(/<\/body>/gi) || []).length, 1, '打包产物 insertBeforeTag 注入后 </body> 必须严格等于 1 个');
  assert.ok(assembled.includes('$$'), '打包产物 insertBeforeTag 注入后 "$$" 必须完整保留');
  assert.equal((probe.match(/<\/body>/gi) || []).length, 1);
  assertAllScriptsParse(assembled, 'Packed/editor.html 真实 insertBeforeTag + 完整压缩版 InkBridgeMath + katex.min.js');

  // 3. 同样的压缩代码和固定回归语句再通过 bundleVirtualFiles 的模块打包路径。
  const bundled = bundleVirtualFiles({
    'index.html': '<!doctype html><html><head><title>和差化积</title></head><body><main id="app">$\\sin x$</main><script type="module" src="./scripts/app.js"></script></body></html>',
    'scripts/app.js': `export const fullPackedRuntime = ${JSON.stringify(runtimeWithProbe)};\nexport function runMinifiedCopy() {\n${runtimeWithProbe}\n}\n`
  });
  assert.equal((bundled.html.match(/<\/head>/gi) || []).length, 1);
  assert.equal((bundled.html.match(/<\/body>/gi) || []).length, 1);
  assertAllScriptsParse(bundled.html, 'bundleVirtualFiles(含完整 17KB 压缩版 InkBridgeMath)');
});

test('静态 AST 门禁：src/**/*.js 严禁将动态代码/HTML 表达式作为 String.replace/replaceAll 的非回调第二参数', () => {
  const srcDir = path.join(ROOT, 'src');
  const jsFiles = [];
  (function walk(dir) {
    for (const e of fs.readdirSync(dir, { withFileTypes: true })) {
      const full = path.join(dir, e.name);
      if (e.isDirectory()) walk(full);
      else if (e.name.endsWith('.js')) jsFiles.push(full);
    }
  })(srcDir);

  const violations = [];
  for (const file of jsFiles) {
    const code = fs.readFileSync(file, 'utf8');
    const ast = parser.parse(code, { sourceType: 'module', plugins: ['importAttributes'] });
    (function visit(node) {
      if (!node || typeof node !== 'object') return;
      if (Array.isArray(node)) { node.forEach(visit); return; }
      if (
        node.type === 'CallExpression' &&
        node.callee?.type === 'MemberExpression' &&
        !node.callee.computed &&
        (node.callee.property?.name === 'replace' || node.callee.property?.name === 'replaceAll') &&
        node.arguments.length >= 2
      ) {
        const arg2 = node.arguments[1];
        const safe =
          arg2.type === 'ArrowFunctionExpression' ||
          arg2.type === 'FunctionExpression' ||
          arg2.type === 'StringLiteral';
        if (!safe) {
          violations.push(`${path.relative(ROOT, file)}:${node.loc?.start.line} ${code.slice(node.start, node.end)}`);
        }
      }
      for (const k of Object.keys(node)) {
        if (k === 'loc' || k === 'start' || k === 'end') continue;
        visit(node[k]);
      }
    })(ast.program);
  }
  assert.deepEqual(violations, [], '发现危险的非回调动态 replace/replaceAll：\n' + violations.join('\n'));
});

test('code-tools：write_file 同内容覆盖幂等成功且不触发 failedEdit/incomplete，非幂等路径给出可行动提示', async () => {
  function mockReplies(replies) {
    let i = 0;
    const sent = [];
    return {
      sent,
      transmit: async payload => {
        sent.push(JSON.parse(payload));
        const r = replies[i++];
        if (!r) throw new Error('回复耗尽');
        return { status: 200, body: JSON.stringify(r) };
      }
    };
  }
  const toolMsg = (name, args, id) => ({
    id: 'm_' + id,
    object: 'chat.completion',
    created: 1700000000,
    model: 'test-model',
    choices: [{
      index: 0,
      finish_reason: 'tool_calls',
      message: { role: 'assistant', content: '', tool_calls: [{ id, type: 'function', function: { name, arguments: JSON.stringify(args) } }] }
    }],
    usage: { prompt_tokens: 800, completion_tokens: 40 }
  });
  const stopMsg = text => ({
    id: 'm_stop',
    object: 'chat.completion',
    created: 1700000000,
    model: 'test-model',
    choices: [{ index: 0, finish_reason: 'stop', message: { role: 'assistant', content: text } }],
    usage: { prompt_tokens: 900, completion_tokens: 30 }
  });

  // 1. 多文件模式：write_file(overwrite: true) 写入与现有文件完全一致的内容 -> 幂等成功，零报错，不置 incomplete
  {
    const s = createScaffold('vanilla-html', '幂等测试');
    const doc = fromFiles(s.name, s.files, { stack: s.stack });
    const sameContent = s.files['styles/app.css'];
    const tx = mockReplies([
      toolMsg('write_file', { path: 'styles/app.css', revision: 0, overwrite: true, content: sameContent }, 'wf1'),
      toolMsg('write_file', { path: 'styles/app.css', revision: 0, overwrite: true, content: sameContent }, 'wf2'),
      stopMsg('文件内容已确认一致，无需重复写入。')
    ]);
    const steps = [];
    const res = await runAgent({
      project: doc,
      prompt: '检查样式文件',
      config: { provider: 'openai', model: 'test-model', context: 65536, output: 4096 },
      transmit: tx.transmit,
      onStep: e => { if (e.status !== 'busy') steps.push(e); },
      runTests: async (_h, o) => ({ ok: true, visualOk: true, width: o.width, height: o.height, errors: [], warnings: [], checks: [] })
    });
    assert.equal(res.stopped, false, '同内容 write_file 不得触发重复错误熔断');
    assert.equal(res.incomplete, false, '同内容幂等 write_file 不得置位 incomplete');
    assert.equal(steps.filter(s => s.status === 'error').length, 0, '幂等 write_file 不应标红');
    assert.ok(steps.every(s => s.detail.includes('内容已一致')), '步骤详情应提示内容已一致');
    const toolResult = JSON.parse(tx.sent[1].messages.find(m => m.role === 'tool').content);
    assert.equal(toolResult.ok, true);
    assert.equal(toolResult.unchanged, true);
    assert.match(toolResult.note, /无需重复写入/);
  }

  // 2. 单文件模式：write_file 覆盖已有内联 app.js 同样幂等成功；覆盖 index.html 给出清晰改用 edit_file/replace_lines 提示
  {
    const doc = fromHTML('single.html', '<!doctype html><html><body><h1>标题</h1><script data-ink-file="app.js">const x = 1;</script></body></html>');
    const tx = mockReplies([
      toolMsg('write_file', { path: 'app.js', revision: 0, overwrite: true, content: 'const x = 1;' }, 'sw1'),
      toolMsg('write_file', { path: 'index.html', revision: 0, overwrite: true, content: '<html></html>' }, 'sw2'),
      stopMsg('已了解单文件编辑规则。')
    ]);
    const steps = [];
    await runAgent({
      project: doc,
      prompt: '检查单文件写入规则',
      config: { provider: 'openai', model: 'test-model', context: 65536, output: 4096 },
      transmit: tx.transmit,
      onStep: e => { if (e.status !== 'busy') steps.push(e); },
      runTests: async (_h, o) => ({ ok: true, visualOk: true, width: o.width, height: o.height, errors: [], warnings: [], checks: [] })
    });
    assert.equal(steps[0].status, 'ok', '单文件内联模块同内容覆盖应幂等成功');
    assert.equal(steps[1].status, 'error');
    assert.match(steps[1].detail, /edit_file.*replace_lines/, '单文件 index.html 拒绝覆盖时必须给出清晰改用提示');
  }
});

test('runtime.js：k3.1-pro / k3.* / kimi-k3* 默认单轮输出上限为 32768/65536（不再跌回 8192）并具备上下文兜底', () => {
  // Kimi Code 上的 k3.1-pro 与 k3.2-flash
  const kimiCodePro = { provider: 'openai', model: 'k3.1-pro', baseURL: 'https://api.kimi.com/coding/v1' };
  assert.equal(outputTarget(kimiCodePro, 'auto'), 32768);
  assert.equal(outputTarget(kimiCodePro, 'high'), 65536);
  assert.equal(outputTarget(kimiCodePro, 'max'), 65536);
  assert.equal(modelFeatures(kimiCodePro).context, 1048576);
  assert.deepEqual(modelFeatures(kimiCodePro).levels, ['auto', 'low', 'high', 'max']);

  // 通过自定义中转 / OpenAI 兼容网关调用 k3.1-pro（含 kimi/ 与 moonshot/ 前缀）同样享受 32768/65536 与 256K 兜底窗口
  const relayPro = { provider: 'openai', model: 'k3.1-pro', baseURL: 'https://relay.example.com/v1' };
  assert.equal(outputTarget(relayPro, 'auto'), 32768);
  assert.equal(outputTarget(relayPro, 'high'), 65536);
  assert.equal(inferContextWindow('openai', 'k3.1-pro'), 262144);
  assert.equal(inferContextWindow('openai', 'kimi/k3.1-pro'), 262144);
  assert.equal(inferContextWindow('openai', 'moonshot/k3.1-pro'), 262144);
  assert.equal(inferContextWindow('openai', 'kimi-k3-pro'), 262144);
  assert.equal(
    configured({ provider: 'openai', model: 'kimi/k3.1-pro', baseURL: 'https://relay.example.com/v1' }, { ...defaultPreferences(), efforts: [{ key: 'openai/kimi/k3.1-pro', value: 'high' }] }).output,
    65536
  );
  assert.equal(
    configured({ provider: 'openai', model: 'moonshot/k3.1-pro', baseURL: 'https://relay.example.com/v1' }, { ...defaultPreferences(), efforts: [{ key: 'openai/moonshot/k3.1-pro', value: 'high' }] }).output,
    65536
  );
  // Anthropic 协议调用 Kimi Code k3.1-pro 在 high / max 下均拿到 262144 兜底窗口与 65536 输出上限
  const anthropicKimi = { provider: 'anthropic', model: 'k3.1-pro', baseURL: 'https://api.kimi.com/coding' };
  assert.equal(inferContextWindow('anthropic', 'k3.1-pro'), 262144);
  assert.equal(configured(anthropicKimi, { ...defaultPreferences(), efforts: [{ key: 'anthropic/k3.1-pro', value: 'high' }] }).output, 65536);
  assert.equal(configured(anthropicKimi, { ...defaultPreferences(), efforts: [{ key: 'anthropic/k3.1-pro', value: 'max' }] }).output, 65536);
  // 若服务端 /v1/models 声明了 1048576，仍以服务端声明为准
  const cfgWith1M = configured({ ...relayPro, info: { context: 1048576 } }, defaultPreferences());
  assert.equal(cfgWith1M.context, 1048576);
  assert.equal(cfgWith1M.output, 32768);

  // Kimi Code 上的 k3.2-flash 保持原有契约（high=32768, max=65536），非 Kimi Code 地址仍为 8192
  assert.equal(outputTarget({ provider: 'openai', model: 'k3.2-flash', baseURL: 'https://api.kimi.com/coding/v1' }, 'high'), 32768);
  assert.equal(outputTarget({ provider: 'openai', model: 'k3.2-flash', baseURL: 'https://api.kimi.com/coding/v1' }, 'max'), 65536);
  assert.equal(outputTarget({ provider: 'openai', model: 'k3.2-flash', baseURL: 'https://api.moonshot.cn/v1' }, 'high'), 8192);
});
