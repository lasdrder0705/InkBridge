import test from 'node:test';
import assert from 'node:assert/strict';
import { strToU8, zipSync } from 'fflate';
import {
  addImage, assertProject, assetToken, attachImages, fromHTML,
  materialize, missingImages, normalizeSource, openProject, linkPackageImages,
} from '../src/project.js';

const MiB = 1024 * 1024;
const pixel = Uint8Array.of(
  71,73,70,56,57,97, 1,0,1,0,128,0,0, 0,0,0,255,255,255,
  44,0,0,0,0,1,0,1,0,0, 2,2,68,1,0,59
);
const pixelURL = 'data:image/gif;base64,' + Buffer.from(pixel).toString('base64');
const file = (name, bytes = pixel) => ({ name, bytes });

test('墨页同名课件的本地资源互不串用，修改和再次打开保留相对路径', () => {
  const original='<html><img src="assets/三角形.gif"><img src="missing.gif"></html>';
  const a=fromHTML('课堂.html',original), b=fromHTML('课堂.html',original);
  const available=new Set(['assets/三角形.gif']);
  linkPackageImages(a,available);
  assert.deepEqual(missingImages(a),['missing.gif']);
  assert.deepEqual(missingImages(b),['assets/三角形.gif','missing.gif']);
  const modified=normalizeSource(a,original.replace('missing.gif','assets/三角形.gif'));
  assert.deepEqual(missingImages(modified),[]);
  assert.equal(modified.warnings.length,0);
  const restored=JSON.parse(JSON.stringify(modified));
  linkPackageImages(restored,available);
  assert.deepEqual(missingImages(restored),[]);
  assert.equal(materialize(restored),original.replace('missing.gif','assets/三角形.gif'));
  const attached=attachImages(a,[file('missing.gif')]);
  assert.deepEqual(missingImages(attached.project),[]);
  assert.ok(materialize(attached.project).includes('assets/三角形.gif'));
});
const zip = (files, level = 6) => zipSync(Object.fromEntries(
  Object.entries(files).map(([key, data]) => [key, typeof data === 'string' ? strToU8(data) : data])
), { level });

test('UTF-8、BOM、CRLF、内嵌 CSS 图片、脚本与 SVG 可逐字节往返', async () => {
  const svg = '<svg viewBox="0 0 10 10"><path id="line" d="M0 0 L9 7"/><use href="#line"/></svg>';
  const html = '\ufeff<!doctype html>\r\n<!--图示-->\r\n<style>body{background:url("' + pixelURL +
    '")}</style>\r\n' + svg + '<script>window.figure="' + pixelURL + '"</script><img src="' + pixelURL + '">';
  const bytes = new TextEncoder().encode(html);
  const p = await openProject('原始.HTM', bytes);
  assert.equal(p.name, '原始.html');
  assert.equal(p.assets.length, 1);
  assert.equal(p.assets[0].url, pixelURL);
  assert.equal(p.assets[0].mime, 'image/gif');
  assert.equal(p.source.split(assetToken('a1')).length, 4);
  assert.ok(p.source.includes(svg));
  assert.ok(!p.source.includes('base64'));
  assert.deepEqual(p.warnings, []);
  assert.deepEqual(new TextEncoder().encode(materialize(p)), bytes);
  assert.deepEqual(p, fromHTML('原始.html', html));
});

test('保留换行和 MIME 参数，大图只在还原时写入页面', () => {
  const uri = 'data:image/png;charset=UTF-8;BASE64,\n' + 'AAAA'.repeat(300000) + '\r\n AA==';
  const html = '<style>:root{--bg:url("' + uri + '")}</style>';
  const p = fromHTML('大图', html);
  assert.equal(p.source, '<style>:root{--bg:url("inkasset://a1")}</style>');
  assert.equal(materialize(p), html);
});

test('编辑源码时抽取新增图片，保留旧编号、未使用素材和其余文本', () => {
  const oldURL = 'data:image/png;base64,AAAA';
  const before = fromHTML('例题', '<img src="' + oldURL + '"><img src="missing.gif">');
  const p = addImage(before, '备用.gif', pixel).project;
  Object.freeze(p.assets);
  Object.freeze(p.warnings);
  Object.freeze(p);
  const head = '\ufeff<!-- 保留注释 -->\r\n<svg><path d="M0 0 L1 2"/></svg>\r\n' +
    '<script>const title = "新图";</script><img src="inkasset://a1">\r\n';
  const pastedURL = 'data:image/jpeg;BASE64,/9j/AA==';
  const pasted = '<style>i { background: url("' + pastedURL + '") }</style>' +
    '<img src="' + pastedURL + '"><img src="' + oldURL + '">';
  const next = normalizeSource(p, head + pasted);
  assert.equal(next.source, head + pasted.replaceAll(pastedURL, 'inkasset://a3').replace(oldURL, 'inkasset://a1'));
  assert.equal(materialize(next), head.replace('inkasset://a1', oldURL) + pasted);
  assert.deepEqual(next.assets.slice(0, 2), p.assets);
  assert.equal(next.assets.length, 3);
  assert.deepEqual(next.warnings, []);
  assert.deepEqual(normalizeSource(next, next.source), next);
  assert.equal(p.assets.length, 2);
  assert.deepEqual(missingImages(p), ['missing.gif']);
  const relative = normalizeSource(next, next.source + '<img src="new.gif">');
  assert.deepEqual(missingImages(relative), ['new.gif']);
  assert.match(relative.warnings.join(' '), /new\.gif/);
});

test('空白源码、未知标记、损坏或超限的粘贴图片不能进入候选版本', () => {
  const p = fromHTML('原课件', '<main>原内容</main>');
  for (const empty of ['', ' \r\n\t', null]) assert.throws(() => normalizeSource(p, empty), /不能为空/);
  assert.throws(() => normalizeSource(p, '<img src="inkasset://a1"><img src="' + pixelURL + '">'), /找不到资源/);
  assert.throws(() => normalizeSource(p, '<img src="data:image/gif;base64,A">'), /不完整/);
  const over = 'data:image/gif;base64,' + 'AAAA'.repeat(Math.ceil(8 * MiB / 3));
  assert.throws(() => normalizeSource(p, '<img src="' + over + '">'), /8 MB/);
  assert.equal(materialize(p), '<main>原内容</main>');
});

test('换图保留编号，添加图片不修改原对象或自动插入源码', () => {
  const original = Object.freeze(fromHTML('例题', '<img src="data:image/png;base64,AAAA">'));
  Object.freeze(original.assets);
  Object.freeze(original.assets[0]);
  const result = addImage(original, '新图.gif', pixel, 'a1');
  assert.equal(result.id, 'a1');
  assert.equal(result.token, 'inkasset://a1');
  assert.equal(result.project.source, original.source);
  assert.equal(materialize(result.project), '<img src="' + pixelURL + '">');
  assert.equal(materialize(original), '<img src="data:image/png;base64,AAAA">');
  const extra = addImage(result.project, '图二.gif', pixel);
  assert.equal(extra.id, 'a2');
  assert.equal(extra.project.assets.length, 2);
  assert.equal(extra.project.source, original.source);
  assert.throws(() => addImage(original, '替换.gif', pixel, 'a99'), /找不到/);
  assert.throws(() => addImage(original, '伪装.png', strToU8('<svg onload="x()"></svg>')), /图片/);
  assert.throws(() => addImage(original, '过大.gif', new Uint8Array(8 * MiB + 1)), /8 MB/);
});

test('手选补图只绑定明确匹配的相对引用，忽略脚本字面量、注释和网络地址', () => {
  const source = '<style>/*url("注释.gif")*/.a{background:url(./assets/bg.gif)}</style>' +
    '<img src="assets/图%20片.gif?v=3"><svg><image xlink:href="assets/图%20片.gif"/></svg>' +
    '<img src="https://example.invalid/bg.gif"><!-- <img src="x.gif"> -->' +
    '<script>const sample = \'<img src="x.gif">\'</script>';
  const p = fromHTML('课件', source);
  assert.deepEqual(missingImages(p), ['assets/bg.gif', 'assets/图 片.gif']);
  const result = attachImages(p, [file('图 片.gif'), file('课件/assets/bg.gif'), file('x.gif')]);
  assert.deepEqual(result.attached, ['图 片.gif', '课件/assets/bg.gif']);
  assert.deepEqual(result.skipped, ['x.gif']);
  assert.deepEqual(missingImages(result.project), []);
  assert.equal(result.project.assets.length, 2);
  assert.equal(materialize(result.project), source.replace('./assets/bg.gif', pixelURL)
    .replace('assets/图%20片.gif?v=3', pixelURL).replace('assets/图%20片.gif', pixelURL));
  assert.equal(materialize(p), source);
  assert.match(result.project.warnings.join(' '), /外部地址/);
  assert.doesNotMatch(result.project.warnings.join(' '), /本地图片/);
  const ambiguous = fromHTML('分组', '<img src="a/图.gif"><img src="b/图.gif">');
  assert.deepEqual(attachImages(ambiguous, [file('图.gif')]).attached, []);
  assert.deepEqual(attachImages(ambiguous, [file('a/图.gif')]).attached, ['a/图.gif']);
});

test('缺失、重复、无效以及还原后超限的资源在拼接前报错', async () => {
  const p = fromHTML('测试', '<img src="' + pixelURL + '">');
  assert.equal(assertProject(p), p);
  assert.throws(() => materialize({ ...p, assets: [] }), /找不到资源/);
  assert.throws(() => assertProject({ ...p, assets: [...p.assets, ...p.assets] }), /重复/);
  assert.throws(() => assertProject({ ...p, assets: [{ ...p.assets[0], url: 'https://example.invalid/a' }] }), /本地数据/);
  assert.throws(() => assetToken('a1/../../'), /编号/);
  const bigURL = 'data:image/png;base64,' + 'AAAA'.repeat(100000);
  const repeated = fromHTML('大图', '<img src="' + bigURL + '">');
  assert.throws(() => materialize({ ...repeated, source: repeated.source.repeat(53) }), /20 MB/);
  await assert.rejects(openProject('超限.html', new Uint8Array(20 * MiB + 1)), /20 MB/);
  await assert.rejects(openProject('乱码.html', Uint8Array.of(255, 128)), /UTF-8/);
  await assert.rejects(openProject('测试.pdf', pixel), /HTML/);
});

test('普通 ZIP 和未压缩 ZIP 按清单内联嵌套 CSS、脚本、字体和多处相对图片', async () => {
  const files = {
    '课程/inkbridge-manifest.json': '{"entryRelativePath":"pages/lesson.html"}',
    '课程/index.html': '不应打开此页',
    '课程/pages/lesson.html': '<link media="screen" href="../css/base.css" rel="stylesheet">' +
      '<script src="../js/app.js"></script><img src="../assets/pic.gif">' +
      '<source srcset="../assets/pic.gif 1x, ../assets/pic.gif 2x">',
    '课程/css/base.css': '@import "parts/font.css" print;body{background:url("../assets/pic.gif")}',
    '课程/css/parts/font.css': '@font-face{src:url(../../fonts/hand.woff2?v=1) format("woff2")}',
    '课程/fonts/hand.woff2': 'font-fixture',
    '课程/js/app.js': 'globalThis.__fixtureExecuted=true; const value="</script>";',
    '课程/assets/pic.gif': pixel,
    '课程/assets/private.gif': '未引用的数据',
  };
  for (const level of [0, 6]) {
    const p = await openProject('习题.zip', zip(files, level));
    assert.equal(globalThis.__fixtureExecuted, undefined);
    assert.equal(p.name, '习题.html');
    assert.deepEqual(p.warnings, []);
    assert.equal(p.assets.length, 2);
    assert.ok(p.source.includes('<style media="screen">@media print{'));
    assert.ok(p.source.includes('<script>globalThis.__fixtureExecuted=true; const value="<\\/script>";</script>'));
    assert.ok(!p.source.includes('base64,'));
    const html = materialize(p);
    assert.equal(html.split(pixelURL).length, 5);
    assert.ok(html.includes('data:font/woff2;base64,' + btoa('font-fixture')));
    assert.doesNotMatch(html, /private|不应打开|未引用/);
    assert.throws(() => addImage(p, '替换.gif', pixel, p.assets.find(a => a.mime === 'font/woff2').id), /只能/);
  }
});

test('预览无需 data 脚本权限，延迟脚本在页面末尾按顺序内联，未解析的依赖有提示', async () => {
  const js = 'fetch("dynamic.json");';
  const p = await openProject('课堂.zip', zip({
    'index.htm': '<head><script defer src="app.js"></script><script defer src="last.js"></script></head>' +
      '<body><img src="missing.gif"><img src="../outside.gif"><img src="https://example.invalid/pixel">' +
      '<script>let html="</body>";</script><div>内容</div></body>',
    'app.js': js,
    'last.js': 'window.done=true;',
    'outside.gif': pixel,
  }));
  assert.ok(materialize(p).endsWith('<div>内容</div><script>' + js + '</script>\n<script>window.done=true;</script></body>'));
  assert.deepEqual(missingImages(p), ['missing.gif']);
  for (const warning of [/加载时机/, /动态加载/, /本地图片/, /范围/, /外部/]) assert.match(p.warnings.join(' '), warning);
  assert.equal(p.assets.length, 0);
  const edited = normalizeSource(p, p.source.replace('内容', '修改后'));
  assert.match(edited.warnings.join(' '), /加载时机/);
});

test('ZIP 嵌套 CSS 的缺图可在内联后补齐，保留查询、片段和无关内容', async () => {
  const original = '<link rel="stylesheet" href="css/main.css"><img src="./same.gif">' +
    '<!-- ../img/a.png --><script>let sample = "../img/a.png"</script>';
  const p = await openProject('课件.zip', zip({
    'index.html': original,
    'css/main.css': '@import "nested/bg.css";.a{background:url(../img/a.png)}',
    'css/nested/bg.css': '.b{background:url("../../img/a.png?v=1#part")}/* ../img/a.png */',
  }));
  assert.deepEqual(missingImages(p), ['img/a.png', 'same.gif']);
  assert.equal(p.source, '<style>.b{background:url("img/a.png?v=1#part")}/* ../img/a.png */' +
    '.a{background:url(img/a.png)}</style>' + original.slice(original.indexOf('<img')));
  const result = attachImages(p, [file('a.png')]);
  assert.deepEqual(result.attached, ['a.png']);
  assert.deepEqual(missingImages(result.project), ['same.gif']);
  assert.equal(materialize(result.project), p.source.replace('img/a.png?v=1', pixelURL)
    .replace('url(img/a.png)', 'url(' + pixelURL + ')'));
  assert.deepEqual(missingImages(p), ['img/a.png', 'same.gif']);
});

test('ZIP 子目录入口与样式引用同一缺图只需补一次，不接纳越界引用', async () => {
  const p = await openProject('课件.zip', zip({
    '课件/pages/index.html': '<link rel="stylesheet" href="../css/main.css">' +
      '<img src="../img/图%20片.gif"><img src="../../../outside.gif">',
    '课件/css/main.css': '.a{background:url(../img/图%20片.gif)}',
  }));
  assert.deepEqual(missingImages(p), ['课件/img/图 片.gif']);
  const result = attachImages(p, [file('图 片.gif'), file('outside.gif')]);
  assert.deepEqual(result.attached, ['图 片.gif']);
  assert.deepEqual(result.skipped, ['outside.gif']);
  assert.deepEqual(missingImages(result.project), []);
  assert.equal(result.project.assets.length, 1);
  assert.equal(materialize(result.project), '<style>.a{background:url(' + pixelURL +
    ')}</style><img src="' + pixelURL + '"><img src="../../../outside.gif">');
  assert.match(result.project.warnings.join(' '), /范围/);
});

test('拒绝越界 ZIP 条目、异常数量、重复路径、歧义入口和截断归档', async () => {
  for (const path of ['../escape.gif', 'x/../../escape.gif', 'C:/escape.gif', '/outside', 'x\\escape', '%2e%2e/pic']) {
    await assert.rejects(openProject('a.zip', zip({ 'index.html': 'ok', [path]: pixel })), /不安全/);
  }
  await assert.rejects(openProject('a.zip', zip({ 'a.html': 'a', './a.html': 'b' })), /重复/);
  await assert.rejects(openProject('a.zip', zip({ 'a.html': 'a', 'b.html': 'b' })), /多个/);
  await assert.rejects(openProject('a.zip', zip({ 'image.gif': pixel })), /没有 HTML/);
  const many = Object.fromEntries(Array.from({length:513}, (_, i) => [i + '.html', '']));
  await assert.rejects(openProject('a.zip', zip(many, 0)), /512/);
  const truncated = zip({ 'index.html': 'ok' }).subarray(0, -1);
  await assert.rejects(openProject('a.zip', truncated), /损坏/);
});

test('ZIP 在展开前检查总量，展开时核对实际长度和内容校验值', async () => {
  for (const size of [20 * MiB + 1, 1]) {
    const data = zip({ 'index.html': '课件'.repeat(2048) });
    const view = new DataView(data.buffer, data.byteOffset, data.byteLength);
    const directory = view.getUint32(data.length - 6, true);
    view.setUint32(directory + 24, size, true);
    view.setUint32(22, size, true);
    await assert.rejects(openProject('a.zip', data), size === 1 ? /损坏/ : /20 MB/);
  }
  const damaged = zip({ 'index.html': '示例' }, 0);
  damaged[30 + 'index.html'.length] ^= 1;
  await assert.rejects(openProject('a.zip', damaged), /校验/);
});

test('引号内的图片含空格、Tab、CR 都能完整抽取和替换，非引号属性保留边界',()=>{
  for(const gap of [' ','\t','\r','\r\n  ']) {
    const url=pixelURL.slice(0,-12)+gap+pixelURL.slice(-12);
    const original='<img src="'+url+'">';
    const p=fromHTML('a',original);
    assert.equal(p.source,'<img src="inkasset://a1">');
    assert.equal(materialize(p),original);
    assert.equal(materialize(addImage(p,'next.gif',pixel,'a1').project),'<img src="'+pixelURL+'">');
  }
  const unquoted='<img src='+pixelURL+' alt="ok">';
  assert.equal(fromHTML('a',unquoted).source,'<img src=inkasset://a1 alt="ok">');
});
test('srcset 密度支持小数倍率和混排多候选',()=>{
  for (const value of [pixelURL+' 1.5x',pixelURL+' 1.5x, art.png 2x','art.png 1x, '+pixelURL+' 1.5x']) {
    const html='<img SRCSET="'+value+'">';
    const p=fromHTML('多倍率',html);
    assert.equal(materialize(p),html);
    assert.equal(p.assets[0].url,pixelURL);
  }
});
test('带引号、转义括号及空格的 CSS 图片资源能还原',async()=>{
  const p=await openProject('x.zip',zip({
    'index.html':'<style>body{background:url("图 (1).gif")}p{background:url(图\\ \\(1\\).gif)}</style>',
    '图 (1).gif':pixel
  }));
  assert.equal(p.assets.length,1);
  assert.equal(materialize(p),'<style>body{background:url("'+pixelURL+'")}p{background:url('+pixelURL+')}</style>');
});
