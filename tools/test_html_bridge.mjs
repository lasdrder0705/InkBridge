#!/usr/bin/env node
/**
 * 墨页（InkBridge）HTML 课件桥接与离线公式/函数绘图端到端自动化测试脚本。
 *
 * 特性：
 *   1. 智能探测并选用本机可用无头浏览器引擎：
 *      - 优先检查 playwright / playwright-core（若已安装且可用）
 *      - 自动回退至零依赖内置 Chrome DevTools Protocol (CDP) 引擎（基于 Node 原生 WebSocket + fetch），
 *        自动查找 Google Chrome / ms-playwright Chromium / chrome-headless-shell
 *   2. 自动加载真实 InkHTMLBridge.js（优先读取 Packages/InkBridgeKit/.../InkHTMLBridgeScript.swift 或 web-preview/）
 *   3. 真实加载本地高复杂度教学课件（如通过环境变量 INKBRIDGE_Q18_HTML / INKBRIDGE_PARALLEL_HTML 指定，未提供时自动启用内置便携回归课件）
 *      验证主文档滚动、100dvh 内部舞台容器滚动、多题号/多章节 sceneKey 切换与还原、原页面交互零破坏、零 JS console error
 *   4. 离线验证 vendor/katex 与 vendor/function-plot 渲染复杂分式/积分/函数曲线：
 *      检查零外网请求、零原始 ASCII 数学符号泄漏、零公式渲染错误、零元素重叠与越界
 */

import fs from 'node:fs';
import http from 'node:http';
import os from 'node:os';
import path from 'node:path';
import { spawn } from 'node:child_process';
import { fileURLToPath } from 'node:url';

const __filename = fileURLToPath(import.meta.url);
const __dirname = path.dirname(__filename);
const PROJECT_ROOT = path.resolve(__dirname, '..');

const DEFAULT_COURSE_Q18_PATH = path.resolve(PROJECT_ROOT, '..', 'interactive-math-q18-q19', 'index.html');
const DEFAULT_COURSE_PARALLEL_PATH = path.resolve(PROJECT_ROOT, '..', 'grade7_ch1_parallel_lines', '相交线与平行线_90分钟教材同步教学课件.html');
const COURSE_Q18_PATH = process.env.INKBRIDGE_Q18_HTML || DEFAULT_COURSE_Q18_PATH;
const COURSE_PARALLEL_PATH = process.env.INKBRIDGE_PARALLEL_HTML || DEFAULT_COURSE_PARALLEL_PATH;

function buildPortableFixtureQ18HTML() {
  return `<!DOCTYPE html>
<html lang="zh-CN">
<head>
  <meta charset="UTF-8" />
  <title>便携回归课件 · 第18题与第19题</title>
  <style>
    html { scroll-behavior: smooth; }
    body { margin: 0; font-family: -apple-system, sans-serif; padding: 24px; }
    .nav-tab-btn { padding: 8px 14px; margin-right: 8px; }
    .nav-tab-btn.is-active { background: #1E78FF; color: #fff; }
    .m-frac { display: inline-flex; flex-direction: column; align-items: center; vertical-align: middle; }
    .m-num { border-bottom: 1px solid currentColor; padding: 0 4px; }
    .spacer { height: 2200px; }
  </style>
</head>
<body>
  <nav class="question-nav">
    <button id="tab-btn-all" type="button" class="nav-tab-btn is-active" aria-pressed="true" onclick="switchQ('all')">全卷连读 (18 &amp; 19)</button>
    <button id="tab-btn-18" type="button" class="nav-tab-btn" aria-pressed="false" onclick="switchQ(18)">第 18 题 (偶函数与极值)</button>
    <button id="tab-btn-19" type="button" class="nav-tab-btn" aria-pressed="false" onclick="switchQ(19)">第 19 题 (m-强可分集合)</button>
  </nav>
  <main>
    <p>系数比值：<span class="m-frac"><span class="m-num">3</span><span class="m-den">4</span></span></p>
    <div>当前参数 b = <span id="readout-q18-b">1.0</span></div>
    <button type="button" data-preset-b="0" onclick="document.getElementById('readout-q18-b').textContent='0.0'">测试 b = 0</button>
    <svg id="svg-q18-1" width="360" height="220" viewBox="0 0 360 220"><rect width="360" height="220" fill="#f8fafc"/><line x1="20" y1="180" x2="340" y2="40" stroke="#1E78FF" stroke-width="2"/></svg>
    <div class="spacer"></div>
  </main>
  <script>
    function switchQ(q) {
      document.querySelectorAll('.nav-tab-btn').forEach(function (b) {
        b.classList.remove('is-active');
        b.setAttribute('aria-pressed', 'false');
      });
      var id = q === 'all' ? 'tab-btn-all' : (q === 18 ? 'tab-btn-18' : 'tab-btn-19');
      var target = document.getElementById(id);
      target.classList.add('is-active');
      target.setAttribute('aria-pressed', 'true');
      window.location.hash = q === 'all' ? '' : ('q' + q);
    }
  </script>
</body>
</html>`;
}

function buildPortableFixtureParallelHTML() {
  return `<!DOCTYPE html>
<html lang="zh-CN">
<head>
  <meta charset="UTF-8" />
  <title>便携回归课件 · 相交线与平行线</title>
  <style>
    html, body { margin: 0; height: 100dvh; overflow: hidden; font-family: -apple-system, sans-serif; }
    .topbar { height: 48px; display: flex; align-items: center; gap: 10px; padding: 0 16px; border-bottom: 1px solid #ddd; }
    .layout { display: flex; height: calc(100dvh - 48px); }
    .sidebar { width: 260px; overflow-y: auto; border-right: 1px solid #ddd; padding: 12px; }
    .stage-scroll { flex: 1; min-height: 0; overflow-y: auto; scroll-behavior: smooth; padding: 24px; }
    .stage { display: none; min-height: 1800px; }
    .stage.active { display: block; }
  </style>
</head>
<body>
  <header class="topbar">
    <button type="button" id="global-next-step">下一步揭示</button>
    <span id="stage-reveal-counter">0/3</span>
    <button type="button" id="font-larger">A＋</button>
    <span id="font-display">100%</span>
  </header>
  <div class="layout">
    <nav class="sidebar" id="sidebar">
      <div class="section-nav current" data-section="sec-0">
        <button type="button" class="step-button" data-index="0" aria-current="step">从相交到平行与平移</button>
      </div>
      <div class="section-nav" data-section="sec-1">
        <button type="button" class="step-button" data-index="1">对顶角的定义与性质</button>
      </div>
      <div class="section-nav" data-section="sec-2">
        <button type="button" class="step-button" data-index="3">三线八角与截线辨析法</button>
      </div>
    </nav>
    <div class="stage-scroll" id="stage-scroll">
      <article class="stage active" id="stage-0"><h2>导学：相交与平行</h2></article>
      <article class="stage" id="stage-1"><h2>1.1 对顶角的定义与性质</h2></article>
      <article class="stage" id="stage-3"><h2>1.2 三线八角与截线辨析法</h2></article>
    </div>
  </div>
  <script>
    var revealCount = 0;
    var fontScale = 100;
    document.querySelectorAll('.step-button').forEach(function (btn) {
      btn.addEventListener('click', function () {
        document.querySelectorAll('.step-button').forEach(function (b) { b.removeAttribute('aria-current'); });
        btn.setAttribute('aria-current', 'step');
        var idx = btn.getAttribute('data-index');
        document.querySelectorAll('.stage').forEach(function (st) { st.classList.remove('active'); });
        var active = document.getElementById('stage-' + idx);
        if (active) active.classList.add('active');
        document.getElementById('stage-scroll').scrollTop = 0;
      });
    });
    document.getElementById('font-larger').addEventListener('click', function () {
      fontScale += 10;
      document.getElementById('font-display').textContent = fontScale + '%';
    });
    document.getElementById('global-next-step').addEventListener('click', function () {
      revealCount = Math.min(3, revealCount + 1);
      document.getElementById('stage-reveal-counter').textContent = revealCount + '/3';
    });
  </script>
</body>
</html>`;
}

function resolveCoursewareFixtures() {
  const hasRealQ18 = fs.existsSync(COURSE_Q18_PATH);
  const hasRealParallel = fs.existsSync(COURSE_PARALLEL_PATH);
  let tmpRoot = null;
  let q18Path = COURSE_Q18_PATH;
  let parallelPath = COURSE_PARALLEL_PATH;

  if (!hasRealQ18 || !hasRealParallel) {
    tmpRoot = fs.mkdtempSync(path.join(os.tmpdir(), 'inkbridge-portable-courses-'));
    if (!hasRealQ18) {
      const d = path.join(tmpRoot, 'q18');
      fs.mkdirSync(d, { recursive: true });
      q18Path = path.join(d, 'index.html');
      fs.writeFileSync(q18Path, buildPortableFixtureQ18HTML(), 'utf-8');
    }
    if (!hasRealParallel) {
      const d = path.join(tmpRoot, 'parallel');
      fs.mkdirSync(d, { recursive: true });
      parallelPath = path.join(d, '相交线与平行线_90分钟教材同步教学课件.html');
      fs.writeFileSync(parallelPath, buildPortableFixtureParallelHTML(), 'utf-8');
    }
  }

  return {
    q18Path,
    parallelPath,
    q18Mode: hasRealQ18 ? 'real' : 'portable-fixture',
    parallelMode: hasRealParallel ? 'real' : 'portable-fixture',
    cleanup() {
      if (tmpRoot && fs.existsSync(tmpRoot)) {
        fs.rmSync(tmpRoot, { recursive: true, force: true });
      }
    },
  };
}

const MIME_MAP = {
  '.html': 'text/html; charset=utf-8',
  '.htm': 'text/html; charset=utf-8',
  '.js': 'application/javascript; charset=utf-8',
  '.mjs': 'application/javascript; charset=utf-8',
  '.css': 'text/css; charset=utf-8',
  '.json': 'application/json; charset=utf-8',
  '.svg': 'image/svg+xml',
  '.png': 'image/png',
  '.jpg': 'image/jpeg',
  '.jpeg': 'image/jpeg',
  '.webp': 'image/webp',
  '.woff': 'font/woff',
  '.woff2': 'font/woff2',
  '.ttf': 'font/ttf',
  '.otf': 'font/otf',
  '.mp4': 'video/mp4',
  '.pdf': 'application/pdf',
};

function sleep(ms) {
  return new Promise((resolve) => setTimeout(resolve, ms));
}

function assert(condition, message) {
  if (!condition) {
    throw new Error(`断言失败：${message}`);
  }
}

// ---------------------------------------------------------------------------
// 1. 读取 InkHTMLBridge.js（优先 Packages/InkBridgeKit 或 web-preview）
// ---------------------------------------------------------------------------

function extractSwiftBridgeSource(swiftFilePath) {
  if (!fs.existsSync(swiftFilePath)) return null;
  const content = fs.readFileSync(swiftFilePath, 'utf-8');

  for (const hashes of ['###', '##', '#']) {
    const escaped = hashes.replace(/[.*+?^${}()|[\]\\]/g, '\\$&');
    const re = new RegExp(
      `(?:public\\s+|internal\\s+)?static\\s+let\\s+source\\s*(?::\\s*String\\s*)?=\\s*${escaped}"""\\r?\\n([\\s\\S]*?)\\r?\\n[ \\t]*"""${escaped}`
    );
    const match = content.match(re);
    if (match && match[1]) {
      return match[1];
    }
  }

  const plainRe = /(?:public\s+|internal\s+)?static\s+let\s+source\s*(?::\s*String\s*)?=\s*"""\r?\n([\s\S]*?)\r?\n[ \t]*"""/;
  const plainMatch = content.match(plainRe);
  if (plainMatch && plainMatch[1]) {
    return plainMatch[1]
      .replace(/\\\\/g, '\\')
      .replace(/\\"/g, '"')
      .replace(/\\n/g, '\n')
      .replace(/\\t/g, '\t');
  }
  return null;
}

function loadBridgeScript(explicitPath) {
  if (explicitPath) {
    const abs = path.resolve(explicitPath);
    if (!fs.existsSync(abs)) {
      throw new Error(`指定的桥接脚本不存在：${abs}`);
    }
    const source = abs.endsWith('.swift') ? extractSwiftBridgeSource(abs) : fs.readFileSync(abs, 'utf-8');
    if (!source) throw new Error(`无法从 ${abs} 解析 InkHTMLBridge.js 源码`);
    return { source, label: abs };
  }

  const jsCandidates = [
    path.join(PROJECT_ROOT, 'Packages', 'InkBridgeKit', 'InkHTMLBridge.js'),
    path.join(PROJECT_ROOT, 'Packages', 'InkBridgeKit', 'Sources', 'InkBridgeKit', 'Resources', 'InkHTMLBridge.js'),
    path.join(PROJECT_ROOT, 'web-preview', 'InkHTMLBridge.js'),
    path.join(PROJECT_ROOT, 'web-preview', 'js', 'InkHTMLBridge.js'),
  ];
  for (const p of jsCandidates) {
    if (fs.existsSync(p)) {
      return { source: fs.readFileSync(p, 'utf-8'), label: path.relative(PROJECT_ROOT, p) };
    }
  }

  const swiftCandidate = path.join(
    PROJECT_ROOT,
    'Packages',
    'InkBridgeKit',
    'Sources',
    'InkBridgeKit',
    'HTMLAnchor',
    'InkHTMLBridgeScript.swift'
  );
  const extracted = extractSwiftBridgeSource(swiftCandidate);
  if (extracted && extracted.length > 100) {
    return { source: extracted, label: path.relative(PROJECT_ROOT, swiftCandidate) };
  }

  throw new Error(
    '未找到 InkHTMLBridge.js（已检查 Packages/InkBridgeKit 与 web-preview/）。可通过 --bridge <路径> 显式指定。'
  );
}

// ---------------------------------------------------------------------------
// 2. 本地测试静态服务（含离线 KaTeX + function-plot 测试卡片）
// ---------------------------------------------------------------------------

function buildOfflineMathCardHTML() {
  return `<!DOCTYPE html>
<html lang="zh-CN">
<head>
  <meta charset="UTF-8" />
  <meta name="viewport" content="width=device-width, initial-scale=1.0" />
  <title>墨页 · 离线公式与函数绘图回归卡片</title>
  <link rel="stylesheet" href="/vendor/katex/katex.min.css" />
  <style>
    * { box-sizing: border-box; }
    body {
      margin: 0;
      padding: 20px;
      background: #FBFBF9;
      color: #181A1F;
      font-family: -apple-system, BlinkMacSystemFont, "PingFang SC", sans-serif;
      line-height: 2.05;
    }
    .card {
      max-width: 760px;
      margin: 0 auto;
      background: #FFFFFF;
      border: 1px solid #E2E5EB;
      border-radius: 14px;
      overflow: hidden;
    }
    .header {
      padding: 14px 20px;
      background: #F4F5F7;
      border-bottom: 1px solid #E2E5EB;
      font-weight: 600;
      font-size: 14px;
    }
    .section {
      padding: 16px 20px;
      border-bottom: 1px solid #E2E5EB;
    }
    .section:last-child { border-bottom: none; }
    .label {
      font-size: 12px;
      font-weight: 600;
      color: #4B5563;
      margin-bottom: 8px;
    }
    .formula-block {
      margin: 8px 0;
      padding: 10px 14px;
      border-radius: 10px;
      background: #F8FAFC;
      overflow-x: auto;
    }
    .step-row {
      margin: 12px 0;
      padding: 10px 14px;
      border: 1px solid #EDF0F5;
      border-radius: 10px;
    }
    .step-desc {
      margin-top: 6px;
      font-size: 13px;
      color: #4B5563;
    }
    #inkbridge-plot-stage {
      width: 100%;
      height: 300px;
      border: 1px solid #E2E5EB;
      border-radius: 10px;
      background: #FFFFFF;
      overflow: hidden;
    }
  </style>
</head>
<body>
  <article class="card">
    <header class="header">墨页离线数学排版与绘图验收卡片</header>

    <section class="section" data-check-block="recognized">
      <div class="label">复合分式与根式</div>
      <div class="formula-block" data-latex="\\frac{\\sqrt{x^2 + 1} - 1}{\\frac{1}{2}x^2 + \\frac{3}{4}}"></div>
    </section>

    <section class="section" data-check-block="integral">
      <div class="label">定积分分步推导</div>
      <div class="step-row">
        <div class="formula-block" data-latex="I = \\int_{0}^{\\frac{\\pi}{2}} \\frac{\\sin x}{1 + \\cos^2 x}\\,dx"></div>
        <div class="step-desc">令 <span class="inline-tex" data-latex="t = \\cos x"></span>，则 <span class="inline-tex" data-latex="dt = -\\sin x\\,dx"></span>，积分区间由 <span class="inline-tex" data-latex="0 \\le x \\le \\frac{\\pi}{2}"></span> 变为 <span class="inline-tex" data-latex="1 \\ge t \\ge 0"></span>。</div>
      </div>
      <div class="step-row">
        <div class="formula-block" data-latex="I = \\int_{0}^{1} \\frac{1}{1 + t^2}\\,dt = \\Big[\\arctan t\\Big]_{0}^{1} = \\frac{\\pi}{4}"></div>
        <div class="step-desc">最终结果精确等于四分之派，且全程离线渲染无外网字体依赖。</div>
      </div>
    </section>

    <section class="section" data-check-block="quadratic">
      <div class="label">求根公式与判别式</div>
      <div class="formula-block" data-latex="x = \\frac{-b \\pm \\sqrt{b^2 - 4ac}}{2a},\\qquad \\Delta = b^2 - 4ac \\ge 0"></div>
    </section>

    <section class="section" data-check-block="plot">
      <div class="label">离线 function-plot 多曲线函数图像</div>
      <div id="inkbridge-plot-stage" aria-label="函数图像"></div>
    </section>
  </article>

  <script src="/vendor/katex/katex.min.js"></script>
  <script src="/vendor/function-plot/function-plot.js"></script>
  <script>
    (function () {
      var nodes = document.querySelectorAll('[data-latex]');
      for (var i = 0; i < nodes.length; i++) {
        var el = nodes[i];
        var tex = el.getAttribute('data-latex') || '';
        var isInline = el.classList.contains('inline-tex');
        window.katex.render(tex, el, {
          displayMode: !isInline,
          throwOnError: true,
          strict: 'ignore'
        });
      }

      var stage = document.getElementById('inkbridge-plot-stage');
      window.functionPlot({
        target: '#inkbridge-plot-stage',
        width: Math.max(stage.clientWidth || 680, 320),
        height: 290,
        grid: true,
        xAxis: { domain: [-5, 6] },
        yAxis: { domain: [-6, 6] },
        data: [
          { fn: 'x^2 - 2*x - 3', color: '#1E78FF', graphType: 'polyline' },
          { fn: 'sin(x) * 2', color: '#0F9D58', graphType: 'polyline' },
          { points: [[-1, 0], [3, 0], [1, -4]], fnType: 'points', graphType: 'scatter', color: '#DC2626' }
        ],
        annotations: [
          { x: 1, text: '对称轴 x = 1' }
        ]
      });
      window.__OFFLINE_CARD_READY__ = true;
    })();
  </script>
</body>
</html>`;
}

function startLocalTestServer(bridgeSource, fixtures) {
  const q18Dir = path.dirname(fixtures.q18Path);
  const parallelDir = path.dirname(fixtures.parallelPath);
  const vendorDir = path.join(PROJECT_ROOT, 'vendor');

  const mounts = [
    { prefix: '/course-q18/', dir: q18Dir },
    { prefix: '/course-parallel/', dir: parallelDir },
    { prefix: '/vendor/', dir: vendorDir },
    { prefix: '/studio-js/', dir: path.join(PROJECT_ROOT, 'web-preview/js') },
  ];

  const server = http.createServer((req, res) => {
    const urlObj = new URL(req.url || '/', 'http://127.0.0.1');
    const pathname = decodeURIComponent(urlObj.pathname);

    if (pathname === '/bridge/InkHTMLBridge.js') {
      res.writeHead(200, { 'Content-Type': 'application/javascript; charset=utf-8' });
      res.end(bridgeSource);
      return;
    }

    if (pathname === '/split-deck.html') {
      res.writeHead(200, { 'Content-Type': 'text/html; charset=utf-8' });
      res.end(`<!doctype html><meta charset="utf-8"><style>
        body { margin:0; overflow:hidden }
        .slide { display:none }
        .is-active { display:flex; height:100vh }
        .panel { width:50vw; overflow:auto }
        [data-current-step="1"] #explanation { height:200vh }
      </style><main class="deck">
        <section class="slide is-active" data-slide-index="0">封面</section>
        <section class="slide" data-slide-index="1" data-current-step="0">
          <div class="panel">图形</div><div class="panel"><div id="explanation">推导</div></div>
        </section>
      </main>
      <script>
        const slides = Array.from(document.querySelectorAll('.slide'));
        window.__DECK__ = {
          go(index) { slides.forEach((s,i) => s.classList.toggle('is-active', i === index)); },
          step() { slides[1].dataset.currentStep = '1'; },
          reset() { slides[1].dataset.currentStep = '0'; },
        };
      </script><script src="/bridge/InkHTMLBridge.js"></script>`);
      return;
    }
    if (pathname === '/multi-pane-subtabs.html') {
      res.writeHead(200, { 'Content-Type': 'text/html; charset=utf-8' });
      res.end(`<!doctype html><meta charset="utf-8"><title>二次函数综合 · 多分栏与子题标签</title><style>
        html, body { margin:0; height:100vh; overflow:hidden; font-family:-apple-system,sans-serif; }
        .app { display:flex; height:100vh; width:100vw; }
        aside.sidebar { width:260px; flex:0 0 260px; background:#f5f5f4; border-right:1px solid #ddd; padding:12px; box-sizing:border-box; overflow-y:auto; }
        aside.sidebar.collapsed { display:none; }
        .chapter-btn { display:block; width:100%; text-align:left; padding:8px 10px; margin-bottom:6px; }
        .chapter-btn.active { background:#1e78ff; color:#fff; }
        main.workspace { flex:1; min-width:0; display:flex; flex-direction:column; height:100vh; overflow:hidden; }
        .topbar { height:52px; display:flex; align-items:center; justify-content:space-between; padding:0 16px; border-bottom:1px solid #e5e7eb; flex:0 0 52px; }
        .sub-tabs { display:flex; gap:8px; }
        .sub-tab { padding:6px 12px; }
        .sub-tab.active { background:#111827; color:#fff; }
        .split-body { flex:1; min-height:0; display:flex; }
        #left-pane { flex:1; min-width:0; overflow-y:auto; padding:16px; border-right:1px solid #e5e7eb; box-sizing:border-box; }
        #nested-proof { height:220px; overflow-y:auto; border:1px solid #cbd5e1; padding:10px; margin-top:16px; background:#fafafa; }
        #right-diagram { flex:1; min-width:0; overflow:hidden; padding:16px; box-sizing:border-box; position:sticky; top:0; background:#fff; }
        .diagram-controls { margin-top:12px; display:flex; gap:6px; }
        .btn-control.active { background:#0f9d58; color:#fff; }
      </style>
      <div class="app">
        <aside class="sidebar" id="sidebar">
          <button type="button" class="chapter-btn active" id="ch-3" data-ch="ch3">题型三：二次函数与几何最值</button>
          <button type="button" class="chapter-btn" id="ch-4" data-ch="ch4">题型四：动点与相似三角形</button>
        </aside>
        <main class="workspace" id="workspace">
          <div class="topbar">
            <button type="button" id="toggle-sidebar" class="sidebar-toggle">折叠目录</button>
            <div class="sub-tabs" role="tablist">
              <button type="button" class="sub-tab active" role="tab" aria-selected="true" id="tab-ex">例题</button>
              <button type="button" class="sub-tab" role="tab" aria-selected="false" id="tab-v1">变式3-1</button>
              <button type="button" class="sub-tab" role="tab" aria-selected="false" id="tab-v2">变式3-2</button>
            </div>
            <button type="button" id="reveal-btn" class="tool-btn">逐步揭示</button>
          </div>
          <div class="split-body">
            <section id="left-pane">
              <h2 id="problem-heading">例题：求线段最大值</h2>
              <div style="height:180px">题干内容区域</div>
              <div id="nested-proof">
                <div style="height:900px">内部嵌套可滚动逐步解析卡</div>
              </div>
              <div style="height:1200px">后续拓展步骤</div>
            </section>
            <aside id="right-diagram" class="visual-panel">
              <h3>动态图像</h3>
              <svg width="320" height="240" viewBox="0 0 320 240"><rect width="320" height="240" fill="#f8fafc"/></svg>
              <div class="diagram-controls preset-btn-row">
                <button type="button" class="btn-control active" data-preset-k="1" aria-pressed="true" id="preset-1">k = 1</button>
                <button type="button" class="btn-control" data-preset-k="2" aria-pressed="false" id="preset-2">k = 2</button>
              </div>
            </aside>
          </div>
        </main>
      </div>
      <script>
        document.getElementById('toggle-sidebar').onclick = () => {
          document.getElementById('sidebar').classList.toggle('collapsed');
        };
        document.querySelectorAll('.chapter-btn').forEach(btn => {
          btn.onclick = () => {
            document.querySelectorAll('.chapter-btn').forEach(b => b.classList.remove('active'));
            btn.classList.add('active');
          };
        });
        document.querySelectorAll('.sub-tab').forEach(tab => {
          tab.onclick = () => {
            document.querySelectorAll('.sub-tab').forEach(t => {
              t.classList.remove('active');
              t.setAttribute('aria-selected', 'false');
            });
            tab.classList.add('active');
            tab.setAttribute('aria-selected', 'true');
            document.getElementById('problem-heading').textContent = tab.textContent + '：题干';
          };
        });
        document.querySelectorAll('.diagram-controls button').forEach(btn => {
          btn.onclick = () => {
            document.querySelectorAll('.diagram-controls button').forEach(b => {
              b.classList.remove('active');
              b.setAttribute('aria-pressed', 'false');
            });
            btn.classList.add('active');
            btn.setAttribute('aria-pressed', 'true');
          };
        });
      </script><script src="/bridge/InkHTMLBridge.js"></script>`);
      return;
    }

    if (pathname === '/scrollable-main-split.html') {
      res.writeHead(200, { 'Content-Type': 'text/html; charset=utf-8' });
      res.end(`<!doctype html><meta charset="utf-8"><title>外层可滚主区 + 内部分栏</title><style>
        html, body { margin:0; height:100vh; overflow:hidden; font-family:-apple-system,sans-serif; }
        .fixed-topbar { height:64px; background:#f8fafc; border-bottom:1px solid #e2e8f0; display:flex; align-items:center; padding:0 16px; box-sizing:border-box; }
        main#outer-main { height:calc(100vh - 64px); overflow-y:auto; }
        .banner { height:100px; background:#f3f4f6; }
        .cols { display:flex; align-items:flex-start; }
        #col-left { flex:1; min-height:1600px; background:#fff; }
        #col-right { flex:1; height:420px; position:sticky; top:20px; background:#fff; }
      </style>
      <header class="fixed-topbar">固定顶栏与子题标签栏</header>
      <main id="outer-main">
        <div class="banner">顶部横幅</div>
        <div class="cols">
          <div id="col-left"><div style="height:1600px">左栏随外层 main 滚动</div></div>
          <div id="col-right">右栏粘性图像</div>
        </div>
      </main>
      <script src="/bridge/InkHTMLBridge.js"></script>`);
      return;
    }

    if (pathname === '/offline-ai-card.html') {
      res.writeHead(200, { 'Content-Type': 'text/html; charset=utf-8' });
      res.end(buildOfflineMathCardHTML());
      return;
    }

    for (const m of mounts) {
      if (pathname.startsWith(m.prefix)) {
        const rel = pathname.slice(m.prefix.length);
        const resolvedBase = path.resolve(m.dir);
        const full = path.resolve(resolvedBase, rel);
        if (!full.startsWith(resolvedBase + path.sep) && full !== resolvedBase) {
          res.writeHead(403);
          res.end('Forbidden');
          return;
        }
        if (!fs.existsSync(full) || !fs.statSync(full).isFile()) {
          res.writeHead(404);
          res.end('Not Found');
          return;
        }
        const ext = path.extname(full).toLowerCase();
        res.writeHead(200, { 'Content-Type': MIME_MAP[ext] || 'application/octet-stream' });
        fs.createReadStream(full).pipe(res);
        return;
      }
    }

    res.writeHead(404);
    res.end('Not Found');
  });

  return new Promise((resolve, reject) => {
    server.once('error', reject);
    server.listen(0, '127.0.0.1', () => {
      const addr = server.address();
      resolve({ server, port: addr.port, baseUrl: `http://127.0.0.1:${addr.port}` });
    });
  });
}

// ---------------------------------------------------------------------------
// 3. 浏览器引擎自动发现（Playwright 优先，零依赖原生 CDP 自动回退）
// ---------------------------------------------------------------------------

function findChromiumExecutable() {
  const candidates = [];
  if (process.env.CHROME_PATH) {
    candidates.push(process.env.CHROME_PATH);
  }
  candidates.push(
    '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome',
    '/Applications/Chromium.app/Contents/MacOS/Chromium',
    '/Applications/Microsoft Edge.app/Contents/MacOS/Microsoft Edge'
  );

  // 搜索 ms-playwright 缓存目录中的 Chromium / chrome-headless-shell
  const pwCache = path.join(os.homedir(), 'Library', 'Caches', 'ms-playwright');
  if (fs.existsSync(pwCache)) {
    const entries = fs.readdirSync(pwCache).sort().reverse();
    for (const entry of entries) {
      if (entry.startsWith('chromium-')) {
        candidates.push(
          path.join(pwCache, entry, 'chrome-mac-arm64', 'Google Chrome for Testing.app', 'Contents', 'MacOS', 'Google Chrome for Testing'),
          path.join(pwCache, entry, 'chrome-mac', 'Chromium.app', 'Contents', 'MacOS', 'Chromium')
        );
      } else if (entry.startsWith('chromium_headless_shell-')) {
        candidates.push(
          path.join(pwCache, entry, 'chrome-headless-shell-mac-arm64', 'chrome-headless-shell'),
          path.join(pwCache, entry, 'chrome-headless-shell-mac', 'chrome-headless-shell')
        );
      }
    }
  }

  for (const c of candidates) {
    if (c && fs.existsSync(c)) {
      return c;
    }
  }
  return null;
}

async function tryLoadPlaywright() {
  for (const modName of ['playwright', 'playwright-core']) {
    try {
      const mod = await import(modName);
      if (mod?.chromium) {
        return { name: modName, chromium: mod.chromium };
      }
    } catch (_) {
      // 未安装则继续回退
    }
  }
  return null;
}

class NativeCDPBrowser {
  constructor(chromePath) {
    this.chromePath = chromePath;
    this.proc = null;
    this.userDataDir = null;
    this.debugPort = 0;
  }

  async launch() {
    if (typeof WebSocket !== 'function' || typeof fetch !== 'function') {
      throw new Error('当前 Node 版本缺少原生 WebSocket/fetch（需要 Node 22+）。');
    }
    this.userDataDir = fs.mkdtempSync(path.join(os.tmpdir(), 'inkbridge-cdp-'));
    const isHeadlessShell = path.basename(this.chromePath).includes('headless-shell');
    const args = [
      isHeadlessShell ? '--headless' : '--headless=new',
      '--remote-debugging-port=0',
      `--user-data-dir=${this.userDataDir}`,
      '--no-first-run',
      '--no-default-browser-check',
      '--disable-gpu',
      '--disable-extensions',
      '--disable-background-networking',
      '--disable-sync',
      '--metrics-recording-only',
      '--mute-audio',
      '--window-size=1366,1024',
      'about:blank',
    ];

    this.proc = spawn(this.chromePath, args, { stdio: ['ignore', 'pipe', 'pipe'] });
    let stderrBuf = '';

    this.debugPort = await new Promise((resolve, reject) => {
      const timer = setTimeout(() => {
        reject(new Error(`等待无头 Chrome 启动超时。stderr:\n${stderrBuf.slice(-800)}`));
      }, 15000);

      const onData = (chunk) => {
        stderrBuf += chunk.toString('utf-8');
        const m = stderrBuf.match(/DevTools listening on ws:\/\/127\.0\.0\.1:(\d+)\//);
        if (m) {
          clearTimeout(timer);
          resolve(Number(m[1]));
        }
      };

      this.proc.stderr.on('data', onData);
      this.proc.once('exit', (code) => {
        clearTimeout(timer);
        reject(new Error(`无头 Chrome 意外退出（code=${code}）。stderr:\n${stderrBuf.slice(-800)}`));
      });
    });
  }

  async newPage({ width = 1366, height = 1024 } = {}) {
    const createRes = await fetch(`http://127.0.0.1:${this.debugPort}/json/new?about:blank`, { method: 'PUT' });
    const targetInfo = await createRes.json();
    const ws = new WebSocket(targetInfo.webSocketDebuggerUrl);

    await new Promise((resolve, reject) => {
      ws.addEventListener('open', resolve, { once: true });
      ws.addEventListener('error', (err) => reject(new Error(`CDP WebSocket 连接失败：${err.message || err}`)), { once: true });
    });

    let nextId = 1;
    const pending = new Map();
    const listeners = new Map();

    ws.addEventListener('message', (evt) => {
      const msg = JSON.parse(typeof evt.data === 'string' ? evt.data : evt.data.toString('utf-8'));
      if (msg.id && pending.has(msg.id)) {
        const { resolve, reject } = pending.get(msg.id);
        pending.delete(msg.id);
        if (msg.error) {
          reject(new Error(`CDP 错误 ${msg.error.code}: ${msg.error.message}`));
        } else {
          resolve(msg.result);
        }
      } else if (msg.method) {
        const cbs = listeners.get(msg.method) || [];
        for (const cb of cbs) cb(msg.params);
      }
    });

    const send = (method, params = {}) =>
      new Promise((resolve, reject) => {
        const id = nextId++;
        pending.set(id, { resolve, reject });
        ws.send(JSON.stringify({ id, method, params }));
      });

    const on = (method, cb) => {
      if (!listeners.has(method)) listeners.set(method, []);
      listeners.get(method).push(cb);
    };

    const consoleErrors = [];
    const pageErrors = [];
    const requests = [];

    await send('Page.enable');
    await send('Runtime.enable');
    await send('Network.enable');
    await send('Emulation.setDeviceMetricsOverride', {
      width,
      height,
      deviceScaleFactor: 2,
      mobile: false,
    });

    on('Runtime.consoleAPICalled', (p) => {
      if (p.type === 'error') {
        const txt = (p.args || []).map((a) => a.value ?? a.description ?? '').join(' ');
        consoleErrors.push(txt || '[console.error]');
      }
    });
    on('Runtime.exceptionThrown', (p) => {
      const desc = p.exceptionDetails?.exception?.description || p.exceptionDetails?.text || 'Uncaught exception';
      pageErrors.push(desc);
    });
    on('Network.requestWillBeSent', (p) => {
      if (p.request?.url) {
        requests.push({ url: p.request.url, type: p.type || 'Other' });
      }
    });

    return {
      consoleErrors,
      pageErrors,
      requests,
      async addInitScript(scriptText) {
        await send('Page.addScriptToEvaluateOnNewDocument', { source: scriptText });
      },
      async goto(url) {
        const loadDone = new Promise((resolve) => {
          const handler = () => resolve();
          on('Page.loadEventFired', handler);
        });
        await send('Page.navigate', { url });
        await Promise.race([loadDone, sleep(12000)]);
        await sleep(180);
      },
      async evaluate(fnOrExpr, arg) {
        const expr =
          typeof fnOrExpr === 'function'
            ? `(${fnOrExpr.toString()})(${arg === undefined ? '' : JSON.stringify(arg)})`
            : fnOrExpr;
        const res = await send('Runtime.evaluate', {
          expression: expr,
          awaitPromise: true,
          returnByValue: true,
        });
        if (res.exceptionDetails) {
          const desc = res.exceptionDetails.exception?.description || res.exceptionDetails.text;
          throw new Error(`页面脚本执行异常：${desc}`);
        }
        return res.result?.value;
      },
      async click(selector) {
        const ok = await this.evaluate((sel) => {
          const el = document.querySelector(sel);
          if (!el) return { found: false };
          el.scrollIntoView({ block: 'center', inline: 'center' });
          el.click();
          return { found: true, text: (el.textContent || '').trim().slice(0, 40) };
        }, selector);
        if (!ok?.found) {
          throw new Error(`未找到可点击元素：${selector}`);
        }
        await sleep(220);
        return ok;
      },
      async close() {
        try {
          ws.close();
        } catch (_) {}
        try {
          await fetch(`http://127.0.0.1:${this.debugPort}/json/close/${targetInfo.id}`);
        } catch (_) {}
      },
    };
  }

  async close() {
    if (this.proc && !this.proc.killed) {
      this.proc.kill('SIGTERM');
      await sleep(200);
      if (!this.proc.killed) {
        this.proc.kill('SIGKILL');
      }
    }
    if (this.userDataDir && fs.existsSync(this.userDataDir)) {
      fs.rmSync(this.userDataDir, { recursive: true, force: true });
    }
  }
}

async function launchBrowserEngine() {
  const chromePath = findChromiumExecutable();
  const pw = await tryLoadPlaywright();

  if (pw) {
    try {
      const launchOpts = { headless: true };
      if (chromePath) launchOpts.executablePath = chromePath;
      const browser = await pw.chromium.launch(launchOpts);
      return {
        engineName: `${pw.name} (${chromePath ? path.basename(chromePath) : 'bundled'})`,
        async newPage({ width = 1366, height = 1024 } = {}) {
          const ctx = await browser.newContext({ viewport: { width, height }, deviceScaleFactor: 2 });
          const page = await ctx.newPage();
          const consoleErrors = [];
          const pageErrors = [];
          const requests = [];
          page.on('console', (m) => {
            if (m.type() === 'error') consoleErrors.push(m.text());
          });
          page.on('pageerror', (e) => pageErrors.push(String(e)));
          page.on('request', (r) => requests.push({ url: r.url(), type: r.resourceType() }));
          return {
            consoleErrors,
            pageErrors,
            requests,
            addInitScript: (src) => page.addInitScript(src),
            goto: async (url) => {
              await page.goto(url, { waitUntil: 'load', timeout: 15000 });
              await sleep(180);
            },
            evaluate: (fn, arg) => page.evaluate(fn, arg),
            click: async (sel) => {
              await page.locator(sel).first().click();
              await sleep(220);
            },
            close: () => ctx.close(),
          };
        },
        close: () => browser.close(),
      };
    } catch (_) {
      // Playwright 启动失败时无缝回退至原生 CDP
    }
  }

  if (!chromePath) {
    throw new Error(
      '未检测到可用无头浏览器（Google Chrome / Chromium / ms-playwright）。请安装 Google Chrome 或设置 CHROME_PATH 环境变量。'
    );
  }

  const cdp = new NativeCDPBrowser(chromePath);
  await cdp.launch();
  return {
    engineName: `native-cdp (${path.basename(chromePath)})`,
    newPage: (opts) => cdp.newPage(opts),
    close: () => cdp.close(),
  };
}

// ---------------------------------------------------------------------------
// 4. 桥接消息捕获探针（模拟 iPadOS WKWebView messageHandler）
// ---------------------------------------------------------------------------

const MESSAGE_CAPTURE_SHIM = `
(function () {
  window.__INK_TEST_MESSAGES__ = [];
  window.__INK_TEST_EVENTS__ = [];

  function record(channel, msg) {
    try {
      var cloned = JSON.parse(JSON.stringify(msg));
      window.__INK_TEST_MESSAGES__.push({ channel: channel, payload: cloned, ts: Date.now() });
    } catch (_) {
      window.__INK_TEST_MESSAGES__.push({ channel: channel, payload: msg, ts: Date.now() });
    }
  }

  window.webkit = window.webkit || {};
  window.webkit.messageHandlers = window.webkit.messageHandlers || {};
  window.webkit.messageHandlers.inkBridge = {
    postMessage: function (msg) {
      record('webkit.inkBridge', msg);
    }
  };
  window.addEventListener('inkbridge:message', function (evt) {
    window.__INK_TEST_EVENTS__.push(evt.detail);
  });
})();
`;

function extractScrollY(msg) {
  if (!msg) return 0;
  if (msg.viewport && typeof msg.viewport.scrollY === 'number') return msg.viewport.scrollY;
  if (typeof msg.scrollY === 'number') return msg.scrollY;
  return 0;
}

function extractContainerId(msg) {
  if (!msg) return '';
  if (msg.viewport && typeof msg.viewport.containerId === 'string') return msg.viewport.containerId;
  if (typeof msg.containerId === 'string') return msg.containerId;
  return '';
}

function extractIsDocScroll(msg) {
  if (!msg) return true;
  if (msg.viewport && typeof msg.viewport.isDocumentScroll === 'boolean') return msg.viewport.isDocumentScroll;
  return extractContainerId(msg) === 'document' || extractContainerId(msg) === 'window';
}

// ---------------------------------------------------------------------------
// 5. 测试用例实现
// ---------------------------------------------------------------------------

async function testSlideLayers(browser, bridgeSource) {
  const page = await browser.newPage();
  try {
    await page.addInitScript(MESSAGE_CAPTURE_SHIM);
    // 两种整页课件：无标题的知识点、同标题的例题与练习。只读实际发给宿主的消息。
    const html = `<!doctype html><meta charset="utf-8"><title>课堂</title>
      <style>.slide { display:none } .slide.is-active { display:block }</style>
      <main class="deck">
        <section class="slide is-active" data-slide="0">封面</section>
        <section class="slide" data-slide="1">知识点<button id="step">揭示</button></section>
        <section class="slide" data-slide-index="2"><h2>相似三角形</h2>例题</section>
        <section class="slide" data-slide-index="3"><h2>相似三角形</h2>练习</section>
      </main>
      <button id="next">下一页</button>
      <script>
        const slides = [...document.querySelectorAll('.slide')];
        let idx = 0;
        function go(i) {
          slides[idx].classList.remove('is-active');
          idx = i;
          slides[idx].classList.add('is-active');
        }
        document.querySelector('#next').onclick = () => go(idx + 1);
        document.querySelector('#step').onclick = e => {
          slides[idx].dataset.currentStep = '1';
          e.target.classList.add('is-active');
          e.target.textContent = '重置';
        };
      </script>`;
    await page.goto('data:text/html;charset=utf-8,' + encodeURIComponent(html));
    await page.evaluate(bridgeSource);
    const last = () => page.evaluate(() => window.__INK_TEST_MESSAGES__.at(-1).payload);
    const initial = await last();
    assert(initial.sceneKey === 'slide:0' && initial.sceneSource === 'slide', '封面的 0 索引未识别');
    await page.click('#next');
    const first = await last();
    assert(first.sceneKey === 'slide:1', '两个无标题页面共用了笔迹层');
    await page.click('#step');
    await page.evaluate(() => window.__inkBridgeForceSync('resize'));
    assert((await last()).sceneKey === first.sceneKey, '同页揭示改变了笔迹层');
    await page.click('#next');
    const example = await last();
    await page.click('#next');
    const exercise = await last();
    assert(example.sceneKey === 'slide:2' && exercise.sceneKey === 'slide:3', '同名例题与练习串页');
    assert(!exercise.legacySceneKey && !first.legacySceneKey, '误将共享图层作为单页笔迹迁移');
    await page.evaluate(() => { go(2); go(0); go(1); });
    await sleep(180);
    assert((await last()).sceneKey === first.sceneKey, '脚本快速翻页后未回到原图层');
    await page.evaluate(() => {
      window.InkBridge = { currentSceneId: 'manual/scene' };
      window.__inkBridgeForceSync('ready');
    });
    assert((await last()).sceneKey === 'explicit:manual%2Fscene', '课件显式声明的场景应优先');
    assert(!page.pageErrors.length, page.pageErrors.join('\n'));
    return { pages: [initial, first, example, exercise].map((m) => m.sceneKey) };
  } finally {
    await page.close();
  }
}

async function testSplitProjection(browser, baseUrl) {
  const page = await browser.newPage({ width: 1024, height: 768 });
  try {
    await page.goto(baseUrl + '/split-deck.html');
    const result = await page.evaluate(async () => {
      const { anchorItem, itemHitPoint, drawRegionItem } = await import(location.origin + '/studio-js/scroll-regions.js');
      const { extractDeckState, syncDeckState } = await import(location.origin + '/studio-js/projection.js');
      const secondary = document.createElement('iframe');
      secondary.style.cssText = 'position:fixed;top:0;left:0;width:100vw;height:100vh;opacity:0;pointer-events:none';
      const loaded = new Promise((resolve) => { secondary.onload = resolve; });
      secondary.src = location.href;
      document.body.appendChild(secondary);
      await loaded;
      const projection = secondary.contentDocument;
      const tick = () => new Promise((resolve) => requestAnimationFrame(() => requestAnimationFrame(resolve)));
      window.__DECK__.go(1);
      await tick();
      const initial = window.__inkBridgeLastState.viewport;
      const bind = (x) => anchorItem({ x, y: 190 }, initial.scrollRegions);
      const left = bind(135);
      const right = bind(680);
      window.__DECK__.step();
      await tick();
      const stepped = syncDeckState(projection, extractDeckState(document));
      const remote = extractDeckState(projection);
      const panel = document.querySelectorAll('.panel')[1];
      panel.scrollTop = 140;
      await tick();
      const current = window.__inkBridgeLastState.viewport;
      const regions = current.scrollRegions;
      const matches = itemHitPoint(right, regions, { x: 680, y: 50 });
      const canvas = document.createElement('canvas');
      canvas.width = innerWidth;
      canvas.height = innerHeight;
      const ctx = canvas.getContext('2d');
      const dot = (c, item) => c.fillRect(item.x, item.y, 10, 10);
      drawRegionItem(ctx, left, regions, dot);
      drawRegionItem(ctx, right, regions, dot);
      const ink = (x, y) => ctx.getImageData(x, y, 1, 1).data[3] > 0;
      window.__DECK__.reset();
      await tick();
      const reset = syncDeckState(projection, extractDeckState(document));
      return {
        document: initial.isDocumentScroll && current.isDocumentScroll,
        initial: initial.scrollRegions.map((r) => r.containerId), regions: regions.map((r) => r.containerId),
        left: ink(135, 190), right: ink(680, 50) && !ink(680, 190), localY: matches?.y,
        stepped, page: remote?.page, step: remote?.step, reset: reset && extractDeckState(projection)?.step === 0,
      };
    });
    assert(result.document && result.initial.length === 2, '分栏展开前未登记独立滚动区');
    assert(JSON.stringify(result.initial) === JSON.stringify(result.regions), '分栏展开前后 ID 不稳定');
    assert(result.left && result.right && result.localY === 190, '分栏滚动后绘制或命中位置错误');
    assert(result.stepped && result.page === 1 && result.step === 1 && result.reset, '跨窗口翻页、揭晓或重置未同步');
    assert(!page.pageErrors.length, page.pageErrors.join('\n'));
    return result;
  } finally {
    await page.close();
  }
}

async function testMultiPaneSidebarAndSubTabs(browser, baseUrl) {
  const page = await browser.newPage({ width: 1260, height: 840 });
  try {
    await page.addInitScript(MESSAGE_CAPTURE_SHIM);
    await page.goto(baseUrl + '/multi-pane-subtabs.html');
    await sleep(220);

    const check = await page.evaluate(async () => {
      const { anchorItem, itemPlacement, regionAt } = await import(location.origin + '/studio-js/scroll-regions.js');
      const tick = () => new Promise((r) => requestAnimationFrame(() => requestAnimationFrame(r)));
      const msgs = () => window.__INK_TEST_MESSAGES__.map((m) => m.payload);
      const last = () => window.__inkBridgeLastState;

      const s0 = last();
      const regions0 = s0.viewport.scrollRegions || [];
      const ids0 = regions0.map((r) => r.containerId);
      const nestedIdx = ids0.indexOf('id:nested-proof');
      const leftIdx = ids0.indexOf('id:left-pane');
      const rightIdx = ids0.indexOf('id:right-diagram');

      const leftRect0 = regions0[leftIdx]?.containerRect;
      const rightRect0 = regions0[rightIdx]?.containerRect;
      const nestedRect0 = regions0[nestedIdx]?.containerRect;

      // 1. 锚定四条代表笔迹：左栏内、嵌套解析卡内、右栏固定图内、以及起笔略靠左栏边缘但主体在右栏的跨边笔迹
      const leftStroke = anchorItem({
        points: [{ x: leftRect0.x + 60, y: leftRect0.y + 80 }, { x: leftRect0.x + 120, y: leftRect0.y + 80 }],
      }, regions0);
      const nestedStroke = anchorItem({
        points: [
          { x: nestedRect0.x + 40, y: nestedRect0.y + 50 },
          { x: nestedRect0.x + 90, y: nestedRect0.y + 60 },
        ],
      }, regions0);
      const rightStroke = anchorItem({
        points: [{ x: rightRect0.x + 80, y: rightRect0.y + 120 }, { x: rightRect0.x + 150, y: rightRect0.y + 120 }],
      }, regions0);
      // 起笔误落在左栏右侧边 2px 内，但其余 7 个采样点全部落在右栏图像内 -> 多数投票必须归属右栏！
      const edgeRightStroke = anchorItem({
        points: [
          { x: leftRect0.x + leftRect0.width - 2, y: rightRect0.y + 160 },
          { x: rightRect0.x + 10, y: rightRect0.y + 160 },
          { x: rightRect0.x + 24, y: rightRect0.y + 162 },
          { x: rightRect0.x + 38, y: rightRect0.y + 164 },
          { x: rightRect0.x + 52, y: rightRect0.y + 166 },
          { x: rightRect0.x + 66, y: rightRect0.y + 168 },
          { x: rightRect0.x + 80, y: rightRect0.y + 170 },
          { x: rightRect0.x + 94, y: rightRect0.y + 172 },
        ],
      }, regions0);
      // 倒序传入 [left, nested] 时 regionAt 仍应防御性命中更内层的 nested-proof
      const reversedInnerHit = regionAt([regions0[leftIdx], regions0[nestedIdx]], {
        x: nestedRect0.x + 30, y: nestedRect0.y + 30,
      });

      // 2. 滚动左栏 180px：左栏笔迹上移 180px 且严格裁剪在左栏内；右栏固定图像笔迹纹丝不动！
      document.getElementById('left-pane').scrollTop = 180;
      await tick();
      await tick();
      const sLeftScroll = last();
      const regAfterLeft = sLeftScroll.viewport.scrollRegions || [];
      const leftPosAfterLeftScroll = itemPlacement(leftStroke, regAfterLeft);
      const rightPosAfterLeftScroll = itemPlacement(rightStroke, regAfterLeft);

      // 3. 滚动嵌套解析卡 140px：仅嵌套解析卡笔迹上移 140px，左栏与右栏笔迹不受影响
      document.getElementById('nested-proof').scrollTop = 140;
      await tick();
      await tick();
      const sNestedScroll = last();
      const regAfterNested = sNestedScroll.viewport.scrollRegions || [];
      const nestedPosAfterNestedScroll = itemPlacement(nestedStroke, regAfterNested);
      const rightPosAfterNestedScroll = itemPlacement(rightStroke, regAfterNested);

      // 4. 折叠左侧目录栏：ResizeObserver 自动同步新 containerRect.x，左栏与右栏笔迹各随己栏平移、绝不串栏，且 sceneKey 保持不变！
      const countBeforeCollapse = msgs().length;
      document.getElementById('toggle-sidebar').click();
      await tick();
      await tick();
      const sCollapsed = last();
      const regCollapsed = sCollapsed.viewport.scrollRegions || [];
      const leftRectCollapsed = regCollapsed.find((r) => r.containerId === 'id:left-pane')?.containerRect;
      const rightRectCollapsed = regCollapsed.find((r) => r.containerId === 'id:right-diagram')?.containerRect;
      const leftPosCollapsed = itemPlacement(leftStroke, regCollapsed);
      const rightPosCollapsed = itemPlacement(rightStroke, regCollapsed);
      const collapseEmittedCount = msgs().length - countBeforeCollapse;

      // 5. 点击右栏图像预设按钮（非切题按钮）：绝不能误触发 sceneChange！
      document.getElementById('preset-2').click();
      await tick();
      const sceneAfterPreset = last().sceneKey;

      // 6. 切换页内子题标签（即便此时侧栏处于折叠态！）：[例题] -> [变式3-1] -> [变式3-2] -> [例题]
      document.getElementById('tab-v1').click();
      await tick();
      const sV1 = last();
      document.getElementById('tab-v2').click();
      await tick();
      const sV2 = last();
      document.getElementById('tab-ex').click();
      await tick();
      const sExBack = last();

      // 7. 展开目录并切换至题型四：同为 [例题] 标签，但主章节不同 -> sceneKey 必须隔离！
      document.getElementById('toggle-sidebar').click();
      await tick();
      document.getElementById('ch-4').click();
      await tick();
      const sCh4 = last();

      return {
        isDoc0: s0.viewport.isDocumentScroll,
        ids0,
        nestedBeforeLeft: nestedIdx >= 0 && leftIdx >= 0 && nestedIdx < leftIdx,
        hasRightPane: rightIdx >= 0,
        reversedInnerHitId: reversedInnerHit?.containerId,
        edgeRightOwner: edgeRightStroke.scrollAnchor?.containerId,
        leftScrollDy: leftPosAfterLeftScroll?.dy,
        rightScrollDyAfterLeft: rightPosAfterLeftScroll?.dy,
        nestedScrollDy: nestedPosAfterNestedScroll?.dy,
        rightScrollDyAfterNested: rightPosAfterNestedScroll?.dy,
        leftShiftX: leftRectCollapsed ? Math.round(leftRectCollapsed.x - leftRect0.x) : 0,
        rightShiftX: rightRectCollapsed ? Math.round(rightRectCollapsed.x - rightRect0.x) : 0,
        leftInkDxCollapsed: Math.round(leftPosCollapsed?.dx || 0),
        rightInkDxCollapsed: Math.round(rightPosCollapsed?.dx || 0),
        collapseEmittedCount,
        scene0: s0.sceneKey,
        legacy0: s0.legacySceneKey,
        sceneCollapsed: sCollapsed.sceneKey,
        sceneAfterPreset,
        sceneV1: sV1.sceneKey,
        legacyV1: sV1.legacySceneKey,
        sceneV2: sV2.sceneKey,
        legacyV2: sV2.legacySceneKey,
        sceneExBack: sExBack.sceneKey,
        sceneCh4: sCh4.sceneKey,
        legacyCh4: sCh4.legacySceneKey,
      };
    });

    assert(check.isDoc0, '多独立分栏模式下应保持 isDocumentScroll=true，不可退化为单一滚动容器');
    assert(check.nestedBeforeLeft, `嵌套滚动区应排在外层左栏之前（ids=${JSON.stringify(check.ids0)}）`);
    assert(check.hasRightPane, `右侧固定/粘性图像栏未采集为独立 scrollRegion（ids=${JSON.stringify(check.ids0)}）`);
    assert(check.reversedInnerHitId === 'id:nested-proof', '倒序 region 列表仍应优先命中内层区域');
    assert(check.edgeRightOwner === 'id:right-diagram', `跨边界笔迹多数投票归属错误（owner=${check.edgeRightOwner}）`);
    assert(check.leftScrollDy === -180 && check.rightScrollDyAfterLeft === 0,
      `左栏滚动 180px 时右栏笔迹应纹丝不动（leftDy=${check.leftScrollDy}, rightDy=${check.rightScrollDyAfterLeft}）`);
    assert(check.nestedScrollDy === -320 && check.rightScrollDyAfterNested === 0,
      `嵌套解析卡滚动 140px 后叠加左栏 180px 位移应精确为 -320（nestedDy=${check.nestedScrollDy}）`);
    assert(check.leftShiftX <= -200 && check.leftInkDxCollapsed === check.leftShiftX,
      `侧栏折叠后左栏笔迹未同步向左平移（leftShiftX=${check.leftShiftX}, leftInkDx=${check.leftInkDxCollapsed}）`);
    assert(check.rightShiftX <= -100 && check.rightInkDxCollapsed === check.rightShiftX,
      `侧栏折叠后右栏笔迹未同步平移（rightShiftX=${check.rightShiftX}, rightInkDx=${check.rightInkDxCollapsed}）`);
    assert(check.collapseEmittedCount >= 1, '侧栏折叠未自动触发 ResizeObserver / scroll 几何同步');
    assert(check.scene0.includes('__tab:例题'), `初始复合场景键错误：${check.scene0}`);
    assert(check.legacy0 && check.legacy0.startsWith('nav:') && !check.legacy0.includes('__tab:'),
      `首个子标签 [例题] 必须携带旧单层 legacySceneKey（实际=${check.legacy0}）`);
    assert(check.sceneCollapsed === check.scene0, `折叠侧栏绝不可改变 sceneKey（before=${check.scene0}, after=${check.sceneCollapsed}）`);
    assert(check.sceneAfterPreset === check.scene0, `点击图像预设按钮误触发切层（before=${check.scene0}, after=${check.sceneAfterPreset}）`);
    assert(check.sceneV1.includes('__tab:变式3-1') && check.sceneV1 !== check.scene0, `切到[变式3-1]未隔离（${check.sceneV1}）`);
    assert(check.legacyV1 === null, `[变式3-1] 的 legacySceneKey 必须为 null（实际=${check.legacyV1}）`);
    assert(check.sceneV2.includes('__tab:变式3-2') && check.sceneV2 !== check.sceneV1, `切到[变式3-2]未隔离（${check.sceneV2}）`);
    assert(check.legacyV2 === null, `[变式3-2] 的 legacySceneKey 必须为 null（实际=${check.legacyV2}）`);
    assert(check.sceneExBack === check.scene0, `切回[例题]后 sceneKey 未恢复（expected=${check.scene0}, got=${check.sceneExBack}）`);
    assert(check.sceneCh4.includes('__tab:例题') && check.sceneCh4 !== check.scene0, `切换至题型四后未与题型三隔离（ch4=${check.sceneCh4}）`);
    assert(check.legacyCh4 && check.legacyCh4.startsWith('nav:') && !check.legacyCh4.includes('__tab:'),
      `题型四首标签 [例题] 应携带题型四旧单层 legacySceneKey（实际=${check.legacyCh4}）`);

    // 8. 验证外层 <main style="overflow-y:auto"> 自身可滚时，依然能探测内部左右分栏；
    //    且外层 main 向下滚动带动内部非滚动左栏越过 main 顶边后，左栏 containerRect.y 严格 >= mainRect.top
    //    不覆盖固定顶栏，同时 contentOrigin = containerRect.y - scrollY 随动精准！
    await page.goto(baseUrl + '/scrollable-main-split.html');
    await sleep(220);
    const outerSplit = await page.evaluate(async () => {
      const { anchorItem, itemPlacement } = await import(location.origin + '/studio-js/scroll-regions.js');
      const tick = () => new Promise((r) => requestAnimationFrame(() => requestAnimationFrame(r)));
      const mainEl = document.getElementById('outer-main');
      const mainTop = mainEl.getBoundingClientRect().top;

      const vp0 = window.__inkBridgeLastState.viewport;
      const regs0 = vp0.scrollRegions || [];
      const left0 = regs0.find((r) => r.containerId === 'id:col-left');
      const right0 = regs0.find((r) => r.containerId === 'id:col-right');
      const leftOriginY0 = left0 ? (left0.containerRect.y - left0.scrollY) : NaN;
      const rightOriginY0 = right0 ? (right0.containerRect.y - right0.scrollY) : NaN;

      const leftInk = anchorItem({ points: [{ x: left0.containerRect.x + 80, y: left0.containerRect.y + 360 }] }, regs0);
      const rightInk = anchorItem({ points: [{ x: right0.containerRect.x + 80, y: right0.containerRect.y + 120 }] }, regs0);

      // 外层 main 向下滚动 320px，使 #col-left 原顶边（164px）向上越过 main 顶边（64px）至 -156px
      mainEl.scrollTop = 320;
      await tick();
      await tick();

      const vp1 = window.__inkBridgeLastState.viewport;
      const regs1 = vp1.scrollRegions || [];
      const left1 = regs1.find((r) => r.containerId === 'id:col-left');
      const right1 = regs1.find((r) => r.containerId === 'id:col-right');
      const leftRawTop1 = document.getElementById('col-left').getBoundingClientRect().top;
      const leftOriginY1 = left1 ? (left1.containerRect.y - left1.scrollY) : NaN;
      const rightOriginY1 = right1 ? (right1.containerRect.y - right1.scrollY) : NaN;
      const leftPos1 = itemPlacement(leftInk, regs1);
      const rightPos1 = itemPlacement(rightInk, regs1);

      return {
        isDoc: vp0.isDocumentScroll,
        ids: regs0.map((r) => r.containerId),
        mainTop,
        leftRawTop1,
        leftClipY1: left1?.containerRect.y,
        leftClipBottom1: left1 ? (left1.containerRect.y + left1.containerRect.height) : NaN,
        viewportH: vp1.viewportHeight,
        leftOriginDeltaY: Math.round((leftOriginY1 - leftOriginY0) * 100) / 100,
        rightOriginDeltaY: Math.round((rightOriginY1 - rightOriginY0) * 100) / 100,
        leftPlacementDy: Math.round((leftPos1?.dy ?? NaN) * 100) / 100,
        rightPlacementDy: Math.round((rightPos1?.dy ?? NaN) * 100) / 100,
        rightClipY1: right1?.containerRect.y,
      };
    });
    assert(outerSplit.isDoc, '外层 main 可滚 + 内部双栏时应输出 scrollRegions');
    assert(outerSplit.ids.includes('id:col-left') && outerSplit.ids.includes('id:col-right'),
      `外层 main 可滚时漏检内部分栏：${JSON.stringify(outerSplit.ids)}`);
    assert(outerSplit.ids.indexOf('id:col-left') < outerSplit.ids.indexOf('id:outer-main'),
      `内部分栏必须排在外层可滚 main 之前：${JSON.stringify(outerSplit.ids)}`);
    assert(outerSplit.leftRawTop1 < outerSplit.mainTop,
      `前置条件未触发越界：leftRawTop1=${outerSplit.leftRawTop1}, mainTop=${outerSplit.mainTop}`);
    assert(outerSplit.leftClipY1 >= outerSplit.mainTop - 0.01 && outerSplit.leftClipBottom1 <= outerSplit.viewportH + 0.01,
      `左栏裁剪框越过 main 顶边或视口底边（clipY=${outerSplit.leftClipY1}, mainTop=${outerSplit.mainTop}, bottom=${outerSplit.leftClipBottom1}, vh=${outerSplit.viewportH}）`);
    assert(Math.abs(outerSplit.leftOriginDeltaY - (-320)) < 0.5 && Math.abs(outerSplit.leftPlacementDy - (-320)) < 0.5,
      `左栏 contentOrigin 随外层 main 滚动偏差过大（originDeltaY=${outerSplit.leftOriginDeltaY}, dy=${outerSplit.leftPlacementDy}）`);
    assert(outerSplit.rightClipY1 >= outerSplit.mainTop - 0.01 && Math.abs(outerSplit.rightPlacementDy - (-80)) < 0.5,
      `右栏粘性图像吸顶至 mainTop+20 后随动偏差（rightClipY=${outerSplit.rightClipY1}, rightDy=${outerSplit.rightPlacementDy}）`);

    assert(page.consoleErrors.length === 0, `存在 console error：${page.consoleErrors.join(' | ')}`);
    assert(page.pageErrors.length === 0, `存在 page error：${page.pageErrors.join(' | ')}`);
    return {
      regions: check.ids0,
      leftShiftX: check.leftShiftX,
      rightShiftX: check.rightShiftX,
      scenes: [check.scene0, check.sceneV1, check.sceneV2, check.sceneCh4],
      outerSplitIds: outerSplit.ids,
    };
  } finally {
    await page.close();
  }
}

async function testCoursewareQ18Q19(browser, baseUrl, bridgeSource, fixtures) {
  assert(fs.existsSync(fixtures.q18Path), `课件文件不存在：${fixtures.q18Path}`);
  const encodedFile = encodeURIComponent(path.basename(fixtures.q18Path));
  const page = await browser.newPage({ width: 1366, height: 1024 });
  try {
    await page.addInitScript(MESSAGE_CAPTURE_SHIM);
    await page.goto(`${baseUrl}/course-q18/${encodedFile}`);
    await page.evaluate(bridgeSource);
    await sleep(220);

    const readyMsgs = await page.evaluate(() => window.__INK_TEST_MESSAGES__.map((m) => m.payload));
    const readyEvent = readyMsgs.find((m) => m.type === 'ready') || readyMsgs[0];
    assert(readyEvent && readyEvent.sceneKey, 'Q18/Q19 未收到初始 ready/sceneKey 消息');
    const initialScene = readyEvent.sceneKey;

    // 1. 滚动主页面并验证收到非零 scroll 消息（兼容课件 CSS scroll-behavior: smooth）
    const msgCountBeforeScroll = readyMsgs.length;
    await page.evaluate(() => window.scrollTo({ top: 680, behavior: 'instant' }));
    await sleep(260);
    const afterScrollMsgs = await page.evaluate((idx) => window.__INK_TEST_MESSAGES__.slice(idx).map((m) => m.payload), msgCountBeforeScroll);
    const scrollMsgs = afterScrollMsgs.filter((m) => m.type === 'scroll' && extractScrollY(m) > 0);
    const scrollMsg = scrollMsgs.at(-1);
    assert(
      scrollMsg && extractScrollY(scrollMsg) >= 400,
      `Q18/Q19 主页面滚动后未收到预期 scrollY（收到 ${scrollMsgs.length} 条 scroll，末条：${JSON.stringify(scrollMsg)}）`
    );

    // 2. 切换题号 Tab（全卷 -> 18题 -> 19题 -> 18题 -> 全卷）验证 sceneKey 稳定切换与还原
    await page.evaluate(() => window.scrollTo({ top: 0, behavior: 'instant' }));
    await sleep(120);

    await page.click('#tab-btn-18');
    const state18 = await page.evaluate(() => window.__inkBridgeGetState ? window.__inkBridgeGetState() : window.__INK_TEST_MESSAGES__.at(-1)?.payload);
    const scene18 = state18?.sceneKey;
    assert(scene18 && scene18 !== initialScene, `点击第18题 Tab 后 sceneKey 未切换（initial=${initialScene}, now=${scene18}）`);

    await page.click('#tab-btn-19');
    const state19 = await page.evaluate(() => window.__inkBridgeGetState ? window.__inkBridgeGetState() : window.__INK_TEST_MESSAGES__.at(-1)?.payload);
    const scene19 = state19?.sceneKey;
    assert(
      scene19 && scene19 !== scene18 && scene19 !== initialScene,
      `点击第19题 Tab 后 sceneKey 未切换（18=${scene18}, 19=${scene19}）`
    );

    await page.click('#tab-btn-18');
    const state18Back = await page.evaluate(() => window.__inkBridgeGetState ? window.__inkBridgeGetState() : window.__INK_TEST_MESSAGES__.at(-1)?.payload);
    assert(
      state18Back?.sceneKey === scene18,
      `切回第18题后 sceneKey 未恢复原值（期望 ${scene18}，实际 ${state18Back?.sceneKey}）`
    );

    await page.click('#tab-btn-all');
    const stateAllBack = await page.evaluate(() => window.__inkBridgeGetState ? window.__inkBridgeGetState() : window.__INK_TEST_MESSAGES__.at(-1)?.payload);
    assert(
      stateAllBack?.sceneKey === initialScene,
      `切回全卷后 sceneKey 未恢复原值（期望 ${initialScene}，实际 ${stateAllBack?.sceneKey}）`
    );

    // 确认桥接确实主动推送了 sceneChange 消息
    const allMsgs = await page.evaluate(() => window.__INK_TEST_MESSAGES__.map((m) => m.payload));
    const sceneChangeCount = allMsgs.filter((m) => m.type === 'sceneChange').length;
    assert(sceneChangeCount >= 4, `sceneChange 推送次数不足（期望 >= 4，实际 ${sceneChangeCount}）`);

    // 3. 验证原网页交互按钮、SVG 图形与分式公式零破坏
    const beforePresetText = await page.evaluate(() => document.getElementById('readout-q18-b')?.textContent?.trim() || '');
    await page.click('button[data-preset-b="0"]');
    await sleep(450);
    const afterPresetText = await page.evaluate(() => document.getElementById('readout-q18-b')?.textContent?.trim() || '');
    assert(
      afterPresetText !== beforePresetText || afterPresetText.includes('0'),
      `原页面参数预设按钮交互可能被破坏（before="${beforePresetText}", after="${afterPresetText}"）`
    );

    const domHealth = await page.evaluate(() => {
      const svg = document.getElementById('svg-q18-1');
      const svgRect = svg ? svg.getBoundingClientRect() : { width: 0, height: 0 };
      const fracs = document.querySelectorAll('.m-frac');
      let validFracs = 0;
      for (const f of fracs) {
        const r = f.getBoundingClientRect();
        if (r.width > 0 && r.height > 0) validFracs++;
      }
      return {
        svgWidth: svgRect.width,
        svgHeight: svgRect.height,
        totalFracs: fracs.length,
        validFracs,
      };
    });
    assert(domHealth.svgWidth > 100 && domHealth.svgHeight > 100, `SVG 图示渲染异常：${JSON.stringify(domHealth)}`);
    assert(domHealth.validFracs > 0, `数学分式 .m-frac 未正常渲染：${JSON.stringify(domHealth)}`);
    assert(page.consoleErrors.length === 0, `存在 JS console error：${page.consoleErrors.join(' | ')}`);
    assert(page.pageErrors.length === 0, `存在未捕获页面异常：${page.pageErrors.join(' | ')}`);

    return {
      initialScene,
      scene18,
      scene19,
      scrollY: extractScrollY(scrollMsg),
      sceneChangeCount,
      validFracs: domHealth.validFracs,
    };
  } finally {
    await page.close();
  }
}

async function testCoursewareParallelLines(browser, baseUrl, bridgeSource, fixtures) {
  assert(fs.existsSync(fixtures.parallelPath), `课件文件不存在：${fixtures.parallelPath}`);
  const encodedFile = encodeURIComponent(path.basename(fixtures.parallelPath));
  const page = await browser.newPage({ width: 1366, height: 1024 });
  try {
    await page.addInitScript(MESSAGE_CAPTURE_SHIM);
    await page.goto(`${baseUrl}/course-parallel/${encodedFile}`);
    await page.evaluate(bridgeSource);
    await sleep(220);

    const initialMsgs = await page.evaluate(() => window.__INK_TEST_MESSAGES__.map((m) => m.payload));
    const readyEvent = initialMsgs.find((m) => m.type === 'ready') || initialMsgs[0];
    assert(readyEvent && readyEvent.sceneKey, '平行线课件未收到初始 ready/sceneKey 消息');
    const stage0Scene = readyEvent.sceneKey;

    // 1. 滚动 100dvh 内部舞台容器 #stage-scroll，断言精准上报内部滚动坐标且非零（兼容 scroll-behavior: smooth）
    const beforeScrollLen = initialMsgs.length;
    const scrollInfo = await page.evaluate(() => {
      const stageScroll = document.getElementById('stage-scroll');
      if (!stageScroll) return { found: false };
      const maxScroll = Math.max(0, stageScroll.scrollHeight - stageScroll.clientHeight);
      const targetTop = Math.min(360, maxScroll);
      stageScroll.scrollTo({ top: targetTop, behavior: 'instant' });
      return {
        found: true,
        targetTop,
        scrollTop: stageScroll.scrollTop,
        scrollHeight: stageScroll.scrollHeight,
        clientHeight: stageScroll.clientHeight,
      };
    });
    assert(scrollInfo.found && scrollInfo.scrollTop > 0, `内部容器 #stage-scroll 未能滚动：${JSON.stringify(scrollInfo)}`);
    await sleep(260);

    const postScrollMsgs = await page.evaluate((idx) => window.__INK_TEST_MESSAGES__.slice(idx).map((m) => m.payload), beforeScrollLen);
    const innerScrollMsgs = postScrollMsgs.filter((m) => m.type === 'scroll' && extractScrollY(m) > 0);
    const innerScrollMsg = innerScrollMsgs.at(-1);
    assert(
      innerScrollMsg && extractScrollY(innerScrollMsg) >= Math.min(200, scrollInfo.targetTop * 0.8),
      `100dvh 内部容器 #stage-scroll 滚动未被桥接脚本捕获（收到：${JSON.stringify(postScrollMsgs)}）`
    );
    assert(
      !extractIsDocScroll(innerScrollMsg) && extractContainerId(innerScrollMsg).includes('stage-scroll'),
      `滚动容器 ID 识别不准确（containerId=${extractContainerId(innerScrollMsg)}, isDoc=${extractIsDocScroll(innerScrollMsg)}）`
    );

    // 2. 点击左侧章节目录按钮切换场景并验证返回后恢复同一 sceneKey
    await page.click('button.step-button[data-index="1"]');
    const stage1State = await page.evaluate(() => window.__inkBridgeGetState ? window.__inkBridgeGetState() : window.__INK_TEST_MESSAGES__.at(-1)?.payload);
    const stage1Scene = stage1State?.sceneKey;
    assert(stage1Scene && stage1Scene !== stage0Scene, `切换到 1.1 章节后 sceneKey 未变化（stage0=${stage0Scene}, stage1=${stage1Scene}）`);

    // 在新章节内再次验证内部舞台滚动
    const beforeCh1Scroll = await page.evaluate(() => window.__INK_TEST_MESSAGES__.length);
    await page.evaluate(() => {
      const el = document.getElementById('stage-scroll');
      if (el) {
        const target = Math.min(260, Math.max(0, el.scrollHeight - el.clientHeight));
        el.scrollTo({ top: target, behavior: 'instant' });
      }
    });
    await sleep(260);
    const ch1ScrollMsgs = await page.evaluate((idx) => window.__INK_TEST_MESSAGES__.slice(idx).map((m) => m.payload), beforeCh1Scroll);
    const ch1Scroll = ch1ScrollMsgs.filter((m) => m.type === 'scroll' && extractScrollY(m) > 0).at(-1);
    assert(ch1Scroll && ch1Scroll.sceneKey === stage1Scene, `1.1 章节内部滚动 sceneKey 绑定异常：${JSON.stringify(ch1Scroll)}`);

    await page.click('button.step-button[data-index="3"]');
    const stage3State = await page.evaluate(() => window.__inkBridgeGetState ? window.__inkBridgeGetState() : window.__INK_TEST_MESSAGES__.at(-1)?.payload);
    const stage3Scene = stage3State?.sceneKey;
    assert(
      stage3Scene && stage3Scene !== stage1Scene && stage3Scene !== stage0Scene,
      `切换到 1.2 章节后 sceneKey 未变化（stage1=${stage1Scene}, stage3=${stage3Scene}）`
    );

    await page.click('button.step-button[data-index="1"]');
    const stage1Back = await page.evaluate(() => window.__inkBridgeGetState ? window.__inkBridgeGetState() : window.__INK_TEST_MESSAGES__.at(-1)?.payload);
    assert(
      stage1Back?.sceneKey === stage1Scene,
      `返回 1.1 章节后 sceneKey 未恢复原值（期望 ${stage1Scene}，实际 ${stage1Back?.sceneKey}）`
    );

    await page.click('button.step-button[data-index="0"]');
    const stage0Back = await page.evaluate(() => window.__inkBridgeGetState ? window.__inkBridgeGetState() : window.__INK_TEST_MESSAGES__.at(-1)?.payload);
    assert(
      stage0Back?.sceneKey === stage0Scene,
      `返回导学页后 sceneKey 未恢复原值（期望 ${stage0Scene}，实际 ${stage0Back?.sceneKey}）`
    );

    // 3. 验证原网页顶部按钮交互（字号增大 + 逐步揭示）零破坏
    const fontBefore = await page.evaluate(() => document.getElementById('font-display')?.textContent?.trim() || '');
    await page.click('#font-larger');
    const fontAfter = await page.evaluate(() => document.getElementById('font-display')?.textContent?.trim() || '');
    assert(fontBefore !== fontAfter, `原页面字号调节按钮失效（before="${fontBefore}", after="${fontAfter}"）`);

    await page.click('button.step-button[data-index="1"]');
    const revealBefore = await page.evaluate(() => document.getElementById('stage-reveal-counter')?.textContent?.trim() || '');
    await page.click('#global-next-step');
    const revealAfter = await page.evaluate(() => document.getElementById('stage-reveal-counter')?.textContent?.trim() || '');
    assert(revealBefore !== revealAfter, `原页面「下一步揭示」按钮失效（before="${revealBefore}", after="${revealAfter}"）`);

    assert(page.consoleErrors.length === 0, `存在 JS console error：${page.consoleErrors.join(' | ')}`);
    assert(page.pageErrors.length === 0, `存在未捕获页面异常：${page.pageErrors.join(' | ')}`);

    return {
      stage0Scene,
      stage1Scene,
      stage3Scene,
      containerId: extractContainerId(innerScrollMsg),
      innerScrollY: extractScrollY(innerScrollMsg),
    };
  } finally {
    await page.close();
  }
}

async function testOfflineVendorMathAndPlot(browser, baseUrl) {
  const katexJs = path.join(PROJECT_ROOT, 'vendor', 'katex', 'katex.min.js');
  const katexCss = path.join(PROJECT_ROOT, 'vendor', 'katex', 'katex.min.css');
  const plotJs = path.join(PROJECT_ROOT, 'vendor', 'function-plot', 'function-plot.js');
  assert(fs.existsSync(katexJs) && fs.existsSync(katexCss), `缺少离线 KaTeX 资源：${katexJs}`);
  assert(fs.existsSync(plotJs), `缺少离线 function-plot 资源：${plotJs}`);

  const page = await browser.newPage({ width: 1024, height: 1100 });
  try {
    await page.goto(`${baseUrl}/offline-ai-card.html`);
    await sleep(300);

    // 1. 严查零外网请求
    const externalReqs = page.requests.filter((r) => {
      const u = r.url || '';
      return !u.startsWith('http://127.0.0.1:') && !u.startsWith('http://localhost:') && !u.startsWith('data:') && !u.startsWith('blob:') && u !== 'about:blank';
    });
    assert(
      externalReqs.length === 0,
      `离线卡片检测到外网请求泄漏：${externalReqs.map((r) => r.url).join(', ')}`
    );

    // 2. 严查零控制台与页面错误
    assert(page.consoleErrors.length === 0, `离线渲染存在 console error：${page.consoleErrors.join(' | ')}`);
    assert(page.pageErrors.length === 0, `离线渲染存在 page error：${page.pageErrors.join(' | ')}`);

    // 3. 检查 KaTeX 渲染完整性、零原始 ASCII 数学符号泄漏、零重叠与 function-plot SVG 曲线
    const audit = await page.evaluate(() => {
      const ready = Boolean(window.__OFFLINE_CARD_READY__);
      const latexHolders = Array.from(document.querySelectorAll('[data-latex]'));
      const katexHtmls = Array.from(document.querySelectorAll('.katex-html'));
      const katexErrors = Array.from(document.querySelectorAll('.katex-error'));

      const badKatexBoxes = [];
      for (const el of document.querySelectorAll('.katex')) {
        const r = el.getBoundingClientRect();
        if (r.width < 6 || r.height < 8) {
          badKatexBoxes.push({ text: el.textContent?.slice(0, 30), w: r.width, h: r.height });
        }
      }

      // 扫描可见文本节点（排除 .katex-mathml 辅助树、script、style），确认零原始 ASCII 数学符号泄漏
      const asciiPatterns = [
        { name: 'raw-latex-cmd', re: /\\(?:frac|int|sqrt|sum|lim|sin|cos|pi|pm|ge|le)\b/ },
        { name: 'raw-caret-power', re: /[A-Za-z0-9)]\^(?:\{[^}]+\}|\([^)]+\)|[A-Za-z0-9-]+)/ },
        { name: 'raw-ascii-relop', re: /(?:<=|>=|!=|<==>)/ },
        { name: 'raw-dollar-delim', re: /\$\$|\\\[|\\\(/ },
      ];
      const asciiLeaks = [];
      const walker = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT);
      let node;
      while ((node = walker.nextNode())) {
        const parent = node.parentElement;
        if (!parent) continue;
        if (parent.closest('script, style, .katex-mathml, svg')) continue;
        const txt = (node.nodeValue || '').trim();
        if (!txt) continue;
        for (const p of asciiPatterns) {
          if (p.re.test(txt)) {
            asciiLeaks.push({ rule: p.name, text: txt.slice(0, 80) });
          }
        }
      }

      // 区块包围盒防重叠与防水平越界检查
      const blocks = Array.from(document.querySelectorAll('.formula-block, .step-row, #inkbridge-plot-stage'));
      const overlaps = [];
      const viewportW = window.innerWidth;
      const overflows = [];
      for (const el of blocks) {
        const r = el.getBoundingClientRect();
        if (r.right > viewportW + 2 || r.left < -2) {
          overflows.push({ cls: el.className || el.id, left: r.left, right: r.right, viewportW });
        }
      }
      // 检查互不为父子关系的兄弟/相邻视觉块之间是否存在重叠
      for (let i = 0; i < blocks.length; i++) {
        for (let j = i + 1; j < blocks.length; j++) {
          const a = blocks[i];
          const b = blocks[j];
          if (a.contains(b) || b.contains(a)) continue;
          const ra = a.getBoundingClientRect();
          const rb = b.getBoundingClientRect();
          const ix = Math.min(ra.right, rb.right) - Math.max(ra.left, rb.left);
          const iy = Math.min(ra.bottom, rb.bottom) - Math.max(ra.top, rb.top);
          if (ix > 2 && iy > 2) {
            overlaps.push({
              a: a.className || a.id,
              b: b.className || b.id,
              overlapX: Math.round(ix),
              overlapY: Math.round(iy),
            });
          }
        }
      }

      // 检查 function-plot 渲染的 SVG 与曲线路径
      const plotSvg = document.querySelector('#inkbridge-plot-stage svg.function-plot');
      const plotRect = plotSvg ? plotSvg.getBoundingClientRect() : { width: 0, height: 0 };
      const curvePaths = Array.from(document.querySelectorAll('#inkbridge-plot-stage svg path.line'));
      const curveLengths = curvePaths.map((p) => {
        try {
          return Math.round(p.getTotalLength());
        } catch (_) {
          return 0;
        }
      });

      return {
        ready,
        latexHolderCount: latexHolders.length,
        katexHtmlCount: katexHtmls.length,
        katexErrorCount: katexErrors.length,
        badKatexBoxes,
        asciiLeaks,
        overlaps,
        overflows,
        hasPlotSvg: Boolean(plotSvg),
        plotWidth: Math.round(plotRect.width),
        plotHeight: Math.round(plotRect.height),
        curveCount: curvePaths.length,
        curveLengths,
      };
    });

    assert(audit.ready, '离线卡片初始化脚本未完成执行');
    assert(audit.katexErrorCount === 0, `KaTeX 存在 ${audit.katexErrorCount} 处渲染错误`);
    assert(
      audit.katexHtmlCount === audit.latexHolderCount && audit.latexHolderCount >= 7,
      `KaTeX 渲染数量不匹配（预期 ${audit.latexHolderCount}，实际 ${audit.katexHtmlCount}）`
    );
    assert(audit.badKatexBoxes.length === 0, `存在空尺寸公式盒：${JSON.stringify(audit.badKatexBoxes)}`);
    assert(audit.asciiLeaks.length === 0, `检测到原始 ASCII 数学符号泄漏：${JSON.stringify(audit.asciiLeaks)}`);
    assert(audit.overlaps.length === 0, `检测到公式/图表区域重叠：${JSON.stringify(audit.overlaps)}`);
    assert(audit.overflows.length === 0, `检测到元素水平越界：${JSON.stringify(audit.overflows)}`);
    assert(
      audit.hasPlotSvg && audit.plotWidth >= 280 && audit.plotHeight >= 180,
      `function-plot SVG 尺寸异常：${audit.plotWidth}x${audit.plotHeight}`
    );
    assert(
      audit.curveCount >= 2 && audit.curveLengths.every((len) => len > 50),
      `function-plot 曲线路径未正常绘制：count=${audit.curveCount}, lengths=${JSON.stringify(audit.curveLengths)}`
    );

    return {
      localRequestCount: page.requests.length,
      katexRendered: audit.katexHtmlCount,
      plotSize: `${audit.plotWidth}x${audit.plotHeight}`,
      curveLengths: audit.curveLengths,
    };
  } finally {
    await page.close();
  }
}

async function testExtractContextAndInkDomAlignment(browser, bridgeSource) {
  const html = `<!DOCTYPE html>
<html lang="zh-CN">
<head>
  <meta charset="UTF-8" />
  <title>上下文与笔迹对齐测试课件</title>
  <style>
    body { margin: 0; padding: 24px; font-family: -apple-system, sans-serif; line-height: 1.6; }
    .slide { display: none; }
    .slide.is-active { display: block; }
    .problem-card { border: 1px solid #d0d7de; padding: 14px; margin-bottom: 16px; border-radius: 8px; }
    .formula { display: inline-block; padding: 4px 8px; background: #f6f8fa; }
    .m-frac { display: inline-flex; flex-direction: column; align-items: center; }
    .controls { display: flex; gap: 12px; align-items: center; margin-top: 12px; }
    dialog[open] { position: fixed; top: 80px; left: 160px; width: 420px; padding: 18px; z-index: 90; }
  </style>
</head>
<body>
  <main class="deck">
    <section class="slide" data-slide-index="s0"><h1>封面页</h1></section>
    <section class="slide is-active" data-slide-index="s1">
      <h1 id="page-title">二次函数与定积分综合</h1>
      <div id="q1" class="problem-card">
        <p id="q1-stem">已知比值 <span class="m-frac"><span class="m-num">3</span><span class="m-den">4</span></span> 且 <span id="q1-latex" data-latex="f(x)=ax^2+bx+c">f(x)</span>。</p>
      </div>
      <div id="q2" class="problem-card">
        <p>求定积分：</p>
        <span class="formula">
          <span class="katex">
            <span class="katex-mathml"><math><semantics><mrow><mi>I</mi></mrow><annotation encoding="application/x-tex">\\int_0^1 \\frac{x^2}{1+x}\\,dx</annotation></semantics></math></span>
            <span class="katex-html" aria-hidden="true">∫₀¹ x²/(1+x) dx</span>
          </span>
        </span>
      </div>
      <div id="q3" class="problem-card">
        <mjx-container id="q3-mjx" aria-label="y equals sin x"><mjx-assistive-mml><math><semantics><mi>y</mi><annotation encoding="application/x-tex">y = \\sin(x)</annotation></semantics></math></mjx-assistive-mml><svg width="80" height="20"></svg></mjx-container>
        <div class="controls">
          <label for="param-a">参数 a</label>
          <input id="param-a" type="range" min="-5" max="5" step="0.5" value="2.5" />
          <select id="mode-select"><option value="graph" selected>函数图像</option><option value="table">数值表</option></select>
          <textarea id="note-area">观察拐点变化</textarea>
          <button id="toggle-grid" type="button" aria-pressed="true">网格</button>
          <div id="custom-slider" role="slider" aria-label="步长" aria-valuenow="0.25">0.25</div>
        </div>
      </div>
      <div id="huge-block" style="margin-top: 24px;"></div>
    </section>
  </main>
  <dialog id="detail-modal"><h3>原理解析弹窗</h3><p>这里是悬浮弹窗正文。</p><button type="button">关闭</button></dialog>
</body>
</html>`;

  const page = await browser.newPage({ width: 1024, height: 820 });
  try {
    await page.goto('data:text/html;charset=utf-8,' + encodeURIComponent(html));
    await page.evaluate(bridgeSource);
    await sleep(80);

    const check = await page.evaluate(() => {
      const domBefore = document.documentElement.outerHTML;
      const q2Formula = document.querySelector('#q2 .formula');
      const q2Rect = q2Formula.getBoundingClientRect();
      const sliderEl = document.getElementById('param-a');
      const sliderRect = sliderEl.getBoundingClientRect();
      const q1El = document.getElementById('q1-stem');
      const q1Rect = q1El.getBoundingClientRect();

      // 创建文本选区以测试 interactiveState.selection
      const sel = window.getSelection();
      const range = document.createRange();
      range.selectNodeContents(document.getElementById('page-title'));
      sel.removeAllRanges();
      sel.addRange(range);

      const vw = window.innerWidth;
      const vh = window.innerHeight;
      const captureRect = {
        x: q2Rect.left - 8,
        y: q2Rect.top - 8,
        width: q2Rect.width + 16,
        height: q2Rect.height + 16,
      };
      const inkMarks = [
        {
          markIndex: 0,
          kind: 'circle',
          color: '#D93F3B',
          normalized: false,
          rect: { x: q2Rect.left - 4, y: q2Rect.top - 4, width: q2Rect.width + 8, height: q2Rect.height + 8 },
          nearbyHandwriting: '改成可调参数',
        },
        {
          markIndex: 1,
          kind: 'arrow',
          color: '#1E4FB8',
          normalized: true,
          tip: { x: (sliderRect.left + sliderRect.width * 0.5) / vw, y: (sliderRect.top + sliderRect.height * 0.5) / vh },
          tail: { x: (sliderRect.left - 40) / vw, y: (sliderRect.top - 30) / vh },
        },
        {
          markIndex: 2,
          kind: 'handwriting',
          color: '#14161A',
          normalized: false,
          rect: { x: q1Rect.right + 12, y: q1Rect.top, width: 80, height: 24 },
          text: '核对系数',
        },
      ];

      const ctx = window.__inkBridgeExtractContext(captureRect, inkMarks);
      const ctxLen = JSON.stringify(ctx).length;
      const domAfter = document.documentElement.outerHTML;

      // 打开弹窗测试 activeModal
      const dlg = document.getElementById('detail-modal');
      dlg.setAttribute('open', '');
      const modalCtx = window.__inkBridgeExtractContext(null, []);
      dlg.removeAttribute('open');

      // 超长文本预算压测（必须严格 <= 6000 字符）
      const huge = document.getElementById('huge-block');
      let chunkHTML = '';
      for (let i = 0; i < 60; i++) {
        chunkHTML += '<p>长段数学推导与教学说明条目 ' + i + '：设函数在闭区间上连续且可导，检验单调性与极值点分布，同时核对参数范围与边界条件。</p>';
      }
      huge.innerHTML = chunkHTML;
      const budgetCtx = window.__inkBridgeExtractContext(captureRect, inkMarks);
      const budgetLen = JSON.stringify(budgetCtx).length;

      return {
        domUnchanged: domBefore === domAfter,
        ctx,
        ctxLen,
        modalScene: modalCtx.scene,
        budgetLen,
      };
    });

    assert(check.domUnchanged, '__inkBridgeExtractContext 不得修改任何 DOM 节点或属性');
    assert(check.ctxLen <= 6000, `常规提取超出 6000 字符预算：${check.ctxLen}`);
    assert(check.budgetLen <= 6000, `压测提取超出 6000 字符预算：${check.budgetLen}`);
    assert(check.ctx.scene.sceneKey === 'slide:s1', `sceneKey 异常：${check.ctx.scene.sceneKey}`);
    assert(check.ctx.scene.pageIndex === 1, `pageIndex 应为 1，实际为 ${check.ctx.scene.pageIndex}`);
    assert(check.ctx.scene.activeModal === null, '关闭弹窗时 activeModal 应为 null');
    assert(
      check.modalScene.activeModal && check.modalScene.activeModal.sceneKey.startsWith('modal:'),
      `打开弹窗后应返回 activeModal：${JSON.stringify(check.modalScene)}`
    );

    // 验证 targetElements 命中 KaTeX 无损原始 LaTeX
    const hitKatex = check.ctx.targetElements.find((el) => el.latex && el.latex.includes('\\int_0^1'));
    assert(Boolean(hitKatex), `targetElements 未提取到 KaTeX 无损 LaTeX：${JSON.stringify(check.ctx.targetElements)}`);
    assert(Boolean(hitKatex.selector), 'targetElements 必须返回 CSS selector');

    // 验证 visibleOutline 含 data-latex、KaTeX、MathJax 与 .m-frac
    const outlineLatex = check.ctx.visibleOutline.formulas.map((f) => f.latex);
    assert(outlineLatex.some((s) => s.includes('f(x)=ax^2+bx+c')), `visibleOutline 缺少 data-latex：${JSON.stringify(outlineLatex)}`);
    assert(outlineLatex.some((s) => s.includes('\\int_0^1')), `visibleOutline 缺少 KaTeX LaTeX：${JSON.stringify(outlineLatex)}`);
    assert(outlineLatex.some((s) => s.includes('\\sin(x)')), `visibleOutline 缺少 MathJax LaTeX：${JSON.stringify(outlineLatex)}`);
    assert(outlineLatex.some((s) => s.includes('\\frac{3}{4}')), `visibleOutline 缺少 .m-frac LaTeX：${JSON.stringify(outlineLatex)}`);
    assert(check.ctx.visibleOutline.headings.some((h) => h.text.includes('二次函数')), 'visibleOutline 缺少可见标题');

    // 验证 interactiveState
    const controls = check.ctx.interactiveState.controls;
    assert(controls.some((c) => c.selector === '#param-a' && c.value === '2.5'), `未捕获 range 滑块值：${JSON.stringify(controls)}`);
    assert(controls.some((c) => c.selector === '#mode-select' && c.value === 'graph'), `未捕获 select 值：${JSON.stringify(controls)}`);
    assert(controls.some((c) => c.selector === '#note-area' && c.value.includes('拐点')), `未捕获 textarea 值：${JSON.stringify(controls)}`);
    assert(controls.some((c) => c.selector === '#toggle-grid' && c.pressed === true), `未捕获 aria-pressed：${JSON.stringify(controls)}`);
    assert(controls.some((c) => c.selector === '#custom-slider' && c.value === '0.25'), `未捕获 role=slider：${JSON.stringify(controls)}`);
    assert(check.ctx.interactiveState.selection === '二次函数与定积分综合', `选区提取异常：${check.ctx.interactiveState.selection}`);

    // 验证 inkDomMatches 空间语义对齐
    const m0 = check.ctx.inkDomMatches.find((m) => m.markIndex === 0);
    assert(
      m0 && m0.kind === 'circle' && m0.color === '#D93F3B' && m0.targetLatex && m0.targetLatex.includes('\\int_0^1') && m0.nearbyHandwriting === '改成可调参数',
      `红圈对齐公式失败：${JSON.stringify(m0)}`
    );
    const m1 = check.ctx.inkDomMatches.find((m) => m.markIndex === 1);
    assert(
      m1 && m1.kind === 'arrow' && m1.targetSelector === '#param-a',
      `归一化坐标箭头终点对齐滑块失败：${JSON.stringify(m1)}`
    );
    const m2 = check.ctx.inkDomMatches.find((m) => m.markIndex === 2);
    assert(
      m2 && m2.targetSelector && m2.matchType !== 'none',
      `邻近手写批注空间对齐失败：${JSON.stringify(m2)}`
    );

    return {
      ctxLen: check.ctxLen,
      budgetLen: check.budgetLen,
      formulaCount: outlineLatex.length,
      controlCount: controls.length,
      matchedMarks: check.ctx.inkDomMatches.length,
    };
  } finally {
    await page.close();
  }
}

// ---------------------------------------------------------------------------
// 6. 主流程入口
// ---------------------------------------------------------------------------

async function main() {
  const args = process.argv.slice(2);
  let explicitBridge = null;
  let jsonOutput = false;
  for (let i = 0; i < args.length; i++) {
    if (args[i] === '--bridge' && args[i + 1]) {
      explicitBridge = args[++i];
    } else if (args[i] === '--json') {
      jsonOutput = true;
    } else if (args[i] === '-h' || args[i] === '--help') {
      console.log('用法：node tools/test_html_bridge.mjs [--bridge <InkHTMLBridge路径>] [--json]');
      process.exit(0);
    }
  }

  const bridge = loadBridgeScript(explicitBridge);
  const fixtures = resolveCoursewareFixtures();
  const { server, baseUrl } = await startLocalTestServer(bridge.source, fixtures);
  const browser = await launchBrowserEngine();

  const report = {
    ok: true,
    engine: browser.engineName,
    bridgeSource: bridge.label,
    fixtureModes: { q18: fixtures.q18Mode, parallel: fixtures.parallelMode },
    tests: [],
  };

  if (!jsonOutput) {
    console.log(`[墨页桥接测试] 浏览器引擎：${browser.engineName}`);
    console.log(`[墨页桥接测试] 注入脚本源：${bridge.label}`);
    console.log(`[墨页桥接测试] 课件来源：Q18=${fixtures.q18Mode}, Parallel=${fixtures.parallelMode}`);
  }

  const cases = [
    {
      name: '幻灯片课件：分步揭示、同名页隔离、快速翻页与返回',
      fn: () => testSlideLayers(browser, bridge.source),
    },
    {
      name: '分栏课件：展开前锚定、滚动绘制与命中、投屏翻页和重置',
      fn: () => testSplitProjection(browser, baseUrl),
    },
    {
      name: '多分栏+折叠侧栏+页内子题标签：左滚右固定、嵌套滚动、侧栏平移与首标签旧笔记兼容',
      fn: () => testMultiPaneSidebarAndSubTabs(browser, baseUrl),
    },
    {
      name: '课件1：高中数学 Q18/Q19（主文档滚动 + 多题号 Tab 切换还原 + 交互与公式完好）',
      fn: () => testCoursewareQ18Q19(browser, baseUrl, bridge.source, fixtures),
    },
    {
      name: '课件2：相交线与平行线 90分钟课件（100dvh 内部舞台滚动 + 侧边章节切换还原 + 按钮完好）',
      fn: () => testCoursewareParallelLines(browser, baseUrl, bridge.source, fixtures),
    },
    {
      name: '上下文抽取：__inkBridgeExtractContext（LaTeX 无损提取 + 交互态 + 笔迹 DOM 空间对齐 + 6000 预算）',
      fn: () => testExtractContextAndInkDomAlignment(browser, bridge.source),
    },
    {
      name: '离线渲染：vendor/katex + vendor/function-plot（复杂分式/积分/多曲线 + 零外网/零ASCII泄漏/零重叠）',
      fn: () => testOfflineVendorMathAndPlot(browser, baseUrl),
    },
  ];

  try {
    for (const tc of cases) {
      const t0 = Date.now();
      try {
        const detail = await tc.fn();
        const elapsedMs = Date.now() - t0;
        report.tests.push({ name: tc.name, passed: true, elapsedMs, detail });
        if (!jsonOutput) {
          console.log(`  [PASS] ${tc.name} (${elapsedMs} ms)`);
          console.log(`         摘要：${JSON.stringify(detail)}`);
        }
      } catch (err) {
        const elapsedMs = Date.now() - t0;
        report.ok = false;
        report.tests.push({ name: tc.name, passed: false, elapsedMs, error: err.message });
        if (!jsonOutput) {
          console.error(`  [FAIL] ${tc.name} (${elapsedMs} ms)`);
          console.error(`         原因：${err.message}`);
        }
      }
    }
  } finally {
    await browser.close();
    await new Promise((resolve) => server.close(resolve));
    fixtures.cleanup();
  }

  if (jsonOutput) {
    console.log(JSON.stringify(report, null, 2));
  } else {
    const passed = report.tests.filter((t) => t.passed).length;
    console.log(`\n[墨页桥接测试] 完成：${passed}/${report.tests.length} 项通过。`);
  }

  process.exit(report.ok ? 0 : 1);
}

main().catch((err) => {
  console.error(`[墨页桥接测试] 致命错误：${err.stack || err.message}`);
  process.exit(1);
});
