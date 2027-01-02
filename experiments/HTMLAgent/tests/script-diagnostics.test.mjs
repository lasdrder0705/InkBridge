import {test} from 'node:test';
import assert from 'node:assert/strict';
import {codeTools, withScriptDiagnostics} from '../src/code-tools.js';
import {mathRepairCandidate} from '../src/math-script-repair.js';
import {fromHTML, fromFiles, materializeOffline, normalizeSource, sourceFiles, updateProjectFiles} from '../src/project.js';

function editor(base) {
  let project = base, revision = 0;
  const commit = next => { project = next; return {revision: ++revision}; };
  const tools = codeTools({
    draft: () => project, base, revision: () => revision, extended: true,
    define: (_name, _description, _schema, run) => run,
    change: source => commit(normalizeSource(project, source)),
    changeFiles: files => commit(updateProjectFiles(project, files))
  });
  return {tools, project: () => project};
}

const webKit = line => '脚本错误（第 ' + line + ' 行）：SyntaxError: \\u can only be followed by a Unicode character sequence';
const slot = 'inline/script-1.js';

function repair(script,line) {
  const p=fromHTML('填空', '<html><body>\n<script>'+script+'</script>\n</body></html>');
  const report=withScriptDiagnostics(p,{errors:[webKit(line+1)]},p.source);
  return mathRepairCandidate(p,report);
}

test('只纠正报错所在静态数据中的公式转义，注释、正则、合法转义和相邻代码原样保留',()=>{
  const head="const unaffected=['$\\frac{1}{5}$'];\nconst bank=[\n";
  const data="{title:'$\\underbrace{x}$',items:[['$\\frac{1}{3}\\theta$','\\\\pi','\\u4e00','C:\\text\\bar','https://x/\\pi']]}\n";
  const tail="];\n// \\underbrace\nconst other = '\\frac'; let ok=/\\d+/.test('2');";
  const script=head+data+tail;
  const fixed=repair(script,3);
  assert.equal(fixed.path,slot);
  assert.equal(fixed.fixed,2);
  assert.equal(fixed.closedArray,false);
  const expected=head+data.replace('\\underbrace','\\\\underbrace').replace('\\frac','\\\\frac').replace('\\theta','\\\\theta')+tail;
  assert.ok(fixed.project.source.includes(expected));
  assert.equal(repair(expected,3),undefined);
  assert.equal(repair(script,1),undefined);
});

test('仅允许在同一残缺静态数组后的新声明边界补齐括号，不改写函数、动态表达式或无关语法错误',()=>{
  const data="const entries=[\n  ['$\\underbrace{x}$'],\n/* 数据区 */\n";
  const fixed=repair(data+"const name='题库';",2);
  assert.equal(fixed.closedArray,true);
  assert.match(fixed.project.source,/\];\nconst name=/);
  for (const script of [
    data+'const name=;',
    data+'];\nconst wrong=[\nconst unrelated=1;',
    "const entries=[\n  '$\\underbrace{x}$', compute()];",
    "function make(){\n  return '$\\underbrace{x}$';}",
    "const entries=[\n  '\\underbrace'];",
    "const entries=[\n  'ok']; // $\\underbrace{x}$"
  ]) assert.equal(repair(script,2),undefined);
});

test('离线公式样式插入后，预览第 88 行映射到内联脚本第 55 行，UTF-16 偏移可直接用于原子编辑', () => {
  for (const eol of ['\n', '\r\n']) {
    const prefix = '<html><head></head><body><p>$x$</p>' + eol.repeat(23) + '<script>';
    const js = eol.repeat(54) + "const q = ['📐', '\\u03B1', '\\u{1F4D0}', '\\\\underline{x}', '\\underbrace{x}'];";
    const p = fromHTML('公式', prefix + js + eol + '</script></body></html>');
    const html = materializeOffline(p, {onlyIfNeeded: true});
    const offset = js.indexOf('\\underbrace');
    assert.equal(html.slice(0, html.indexOf('\\underbrace')).split('\n').length, 88);
    const original = {ok: false, errors: [webKit(88), '检查未通过']};
    const report = withScriptDiagnostics(p, original, html);
    assert.equal(original.errors[0], webKit(88));
    assert.match(report.errors[0], /inline\/script-1\.js 第 55 行/);
    assert.match(report.errors[0], /index\.html 第 78 行/);
    assert.ok(report.errors[0].includes('第 ' + (offset - eol.length * 54 + 1) + ' 列'));
    assert.ok(report.errors[0].includes('index=' + offset));
    assert.ok(report.errors[0].includes(webKit(88)));
    assert.equal(report.errors[1], original.errors[1]);
    assert.deepEqual(withScriptDiagnostics(p, report, html), report);
    const {tools, project} = editor(p);
    const index = Number(report.errors[0].match(/index=(\d+)/)[1]);
    const args = JSON.parse(JSON.stringify({path: slot, revision: 0, changes: [{before:'\\',after:'\\\\',index}]}));
    tools.edit_file(args);
    assert.equal(project().source, prefix + js.slice(0, offset) + '\\' + js.slice(offset) + eol + '</script></body></html>');
    assert.ok(tools.view_diff({path: slot}).rows.length > 0);
    assert.equal(tools.read_file({path:slot,startLine:55,endLine:55}).text.includes('\\\\underbrace'), true);
  }
});

test('单文件覆盖或追加内联脚本、样式时原位写入，不生成未引用的新文件', () => {
  const p = fromHTML('示例', '<style>p{}</style><script>const x=1;</script><p>题目</p>');
  const {tools, project} = editor(p);
  assert.throws(() => tools.write_file({path:slot,revision:0,content:'const x=2;'}), /overwrite/);
  tools.write_file({path:slot,revision:0,content:'const x=2;',overwrite:true});
  tools.write_file({path:slot,revision:1,content:'\nconst y=3;',mode:'append'});
  tools.write_file({path:'inline/style-1.css',revision:2,content:'p{color:navy}',overwrite:true});
  assert.equal(project().files,undefined);
  assert.equal(project().source,'<style>p{color:navy}</style><script>const x=2;\nconst y=3;</script><p>题目</p>');
  assert.throws(() => tools.write_file({path:slot,revision:3,content:'</script>',overwrite:true}), /结束标签/);
});

test('多处脚本各自对应正确的文件，不能给数据块、注入脚本或含糊的同行报错误标位置', () => {
  const p = fromHTML('示例', '<html><head></head><body>$x$\n<script type="application/json">{"a":1}</script>\n' +
    '<script data-ink-file="deck.js">a()</script>\n<script>b()</script>\n' +
    '<script>c()</script><script>d()</script>\n</body></html>');
  const html=materializeOffline(p,{onlyIfNeeded:true});
  const lineAt = text => html.slice(0,html.indexOf(text)).split('\n').length;
  const error = text => '脚本错误（第 '+lineAt(text)+' 行）：ReferenceError';
  const original = {errors:[error('a()'),error('b()'),error('c()'),error('{"a":1}'),error('data-ink-runtime'), '网络错误']};
  const {errors}=withScriptDiagnostics(p,original);
  assert.match(errors[0], /deck\.js 第 1 行/);
  assert.match(errors[1], /inline\/script-1\.js 第 1 行/);
  assert.deepEqual(errors.slice(2),original.errors.slice(2));
});

test('真实多文件工程中入口内的脚本指向可编辑的 HTML，独立同名路径保持独立', () => {
  const p = fromFiles('示例', {'index.html':'<body>\n<script>const x="\\underbrace{x}"</script>\n</body>', [slot]:'const x=2;'});
  const html = materializeOffline(p,{onlyIfNeeded:true});
  const line = html.slice(0,html.indexOf('\\underbrace')).split('\n').length;
  const {errors} = withScriptDiagnostics(p,{errors:[webKit(line)]});
  assert.match(errors[0], /index\.html 第 2 行/);
  assert.ok(!errors[0].includes(slot));
  assert.ok(errors[0].includes('index=' + p.files['index.html'].indexOf('\\underbrace')));
  const {tools, project} = editor(p);
  tools.write_file({path:slot,revision:0,overwrite:true,content:'const x=3;'});
  assert.equal(project().files[slot],'const x=3;');
  assert.equal(project().files['index.html'],p.files['index.html']);
  assert.equal(sourceFiles(p.files['index.html']).files[1].path,slot);
});
