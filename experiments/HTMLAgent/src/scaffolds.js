// 墨页内置多前端技术栈脚手架（100% 离线可预览、纸墨克制美学、零 Emoji、标准数学排版）。

const safeTitle = title => String(title || '新项目')
  .replace(/[/\\:*?"<>|\r\n]+/g, ' ')
  .replace(/\.html?$/i, '')
  .trim()
  .slice(0, 80) || '新项目';

const escapeHTML = s => String(s)
  .replaceAll('&', '&amp;')
  .replaceAll('<', '&lt;')
  .replaceAll('>', '&gt;')
  .replaceAll('"', '&quot;');

export const BASE_TOKENS_CSS = `:root {
  --bg: #faf9f5;
  --surface: #ffffff;
  --surface-alt: #f3f1ea;
  --ink: #1d222b;
  --muted: #5c6573;
  --border: #e3dfd4;
  --accent: #2758a8;
  --accent-soft: #eaf0fa;
  --ok: #266b4c;
  --warn: #b06a1d;
  --danger: #b53a32;
  --radius: 12px;
  --fs-xs: 12px;
  --fs-sm: 14px;
  --fs-base: 16px;
  --fs-lg: 18px;
  --topbar-h: 56px;
  --touch-min: 36px;
  --font-sans: -apple-system, "PingFang SC", "Hiragino Sans GB", "Noto Sans CJK SC", sans-serif;
  --font-serif: "Songti SC", "STSong", Georgia, serif;
}
* { box-sizing: border-box; }
body {
  margin: 0;
  background: var(--bg);
  color: var(--ink);
  font: var(--fs-base)/1.7 var(--font-sans);
  -webkit-font-smoothing: antialiased;
}
small, .caption, .hint, .eyebrow { font-size: max(var(--fs-xs), 12px); }
/* 仅保留单层顶栏 ≤60px，二级菜单/目录保持正文流不设 sticky，并自动配置 scroll-margin-top */
.topbar {
  position: sticky;
  top: 0;
  z-index: 20;
  min-height: 48px;
  max-height: 60px;
  display: flex;
  align-items: center;
  justify-content: space-between;
  gap: 12px;
  padding: 8px 18px;
  background: var(--surface);
  border-bottom: 1px solid var(--border);
}
.subnav, .toc-bar, .tab-bar { position: static; }
[id], section, article { scroll-margin-top: calc(var(--topbar-h) + 16px); }
/* 交互控件与折叠摘要开箱即满足 ≥36px 触控热区与 ≥12px 可读字号 */
button, summary, [role="tab"], [role="button"] {
  min-height: var(--touch-min);
  padding: 6px 14px;
  font-size: max(var(--fs-xs), 14px);
}
summary {
  display: flex;
  align-items: center;
  gap: 8px;
  cursor: pointer;
  list-style: none;
}
summary::-webkit-details-marker { display: none; }
.m-sup, .m-sub { position: relative; line-height: 0; font-size: 0.74em; }
.m-frac {
  display: inline-flex; flex-direction: column; align-items: center;
  vertical-align: middle; transform: translateY(-0.07em);
  font-size: 0.84em; line-height: 1.06; margin: 0 0.14em;
}
.m-frac > span:first-child { border-bottom: 1.1px solid currentColor; padding: 0 0.2em 0.06em; }
.m-frac > span:last-child { padding: 0.06em 0.2em 0; }
.shell {
  max-width: 1040px;
  margin: 0 auto;
  padding: clamp(20px, 4vw, 48px) clamp(18px, 4vw, 40px);
}
.header {
  display: flex;
  flex-wrap: wrap;
  align-items: baseline;
  justify-content: space-between;
  gap: 12px;
  padding-bottom: 16px;
  border-bottom: 1px solid var(--border);
  margin-bottom: 24px;
}
.header h1 {
  margin: 0;
  font-family: var(--font-serif);
  font-size: clamp(24px, 3.6vw, 40px);
  line-height: 1.25;
  letter-spacing: -0.02em;
}
.subtitle { margin: 4px 0 0; color: var(--muted); font-size: 15px; }
.btn {
  display: inline-flex; align-items: center; gap: 6px;
  min-height: 40px; padding: 8px 16px;
  border: 1px solid var(--border); border-radius: 10px;
  background: var(--surface); color: var(--ink);
  font: 500 15px/1 var(--font-sans); cursor: pointer;
}
.btn.primary { background: var(--accent); border-color: var(--accent); color: #fff; }
.btn:active { opacity: 0.86; }
.icon { width: 18px; height: 18px; stroke: currentColor; fill: none; stroke-width: 1.7; stroke-linecap: round; stroke-linejoin: round; }
`;

export const SCAFFOLDS = [
  {
    id: 'vanilla-html',
    name: '现代多文件 HTML / CSS / JS',
    stack: 'vanilla-html',
    description: '标准纸墨设计令牌 + 模块化 CSS/JS/JSON/SVG，零依赖极速加载，适合课件与互动展示页。',
    create(title = '交互演示') {
      const t = safeTitle(title);
      return {
        stack: 'vanilla-html',
        name: t + '.html',
        files: {
          'index.html': `<!doctype html>
<html lang="zh-CN">
<head>
  <meta charset="UTF-8">
  <meta name="viewport" content="width=device-width, initial-scale=1">
  <title>${escapeHTML(t)}</title>
  <link rel="stylesheet" href="./styles/tokens.css">
  <link rel="stylesheet" href="./styles/app.css">
</head>
<body>
  <main class="shell">
    <header class="header">
      <div>
        <h1>${escapeHTML(t)}</h1>
        <p class="subtitle">现代多文件离线工程，支持独立样式、脚本与结构化数据。</p>
      </div>
      <div class="actions">
        <button id="prev-step" class="btn" type="button">上一步</button>
        <button id="next-step" class="btn primary" type="button">下一步</button>
      </div>
    </header>
    <section class="stage">
      <div id="step-indicator" class="eyebrow">步骤 1 / 3</div>
      <h2 id="step-title"></h2>
      <p id="step-body"></p>
      <div class="progress-bar"><span id="step-fill"></span></div>
    </section>
  </main>
  <script type="module" src="./scripts/app.js"></script>
</body>
</html>`,
          'styles/tokens.css': BASE_TOKENS_CSS,
          'styles/app.css': `.actions { display: flex; gap: 10px; }
.stage {
  background: var(--surface);
  border: 1px solid var(--border);
  border-radius: var(--radius);
  padding: clamp(20px, 4vw, 36px);
}
.eyebrow { color: var(--accent); font-size: 13px; font-weight: 600; letter-spacing: 0.04em; }
.stage h2 { margin: 10px 0 8px; font-size: clamp(20px, 2.5vw, 28px); line-height: 1.35; }
.stage p { margin: 0 0 20px; color: var(--muted); max-width: 62ch; }
.progress-bar { height: 6px; border-radius: 999px; background: var(--surface-alt); overflow: hidden; }
.progress-bar span { display: block; height: 100%; background: var(--accent); transition: width 0.25s ease; }
`,
          'data/steps.json': JSON.stringify([
            { title: '观察现象', body: '通过清晰排版与克制色彩突出核心问题，避免视觉噪音。' },
            { title: '动手探索', body: '将参数调节、分步揭示或图示交互直接放在同一视口中。' },
            { title: '总结规律', body: '用结构化结论收束重点，支持平板横竖屏与投影展示。' }
          ], null, 2),
          'scripts/app.js': `import steps from '../data/steps.json';

let index = 0;
const indicator = document.getElementById('step-indicator');
const titleEl = document.getElementById('step-title');
const bodyEl = document.getElementById('step-body');
const fillEl = document.getElementById('step-fill');

function render() {
  const item = steps[index];
  indicator.textContent = '步骤 ' + (index + 1) + ' / ' + steps.length;
  titleEl.textContent = item.title;
  bodyEl.textContent = item.body;
  fillEl.style.width = (((index + 1) / steps.length) * 100) + '%';
}

document.getElementById('prev-step').addEventListener('click', () => {
  index = (index - 1 + steps.length) % steps.length;
  render();
});
document.getElementById('next-step').addEventListener('click', () => {
  index = (index + 1) % steps.length;
  render();
});
render();
`
        }
      };
    }
  },
  {
    id: 'react-tsx',
    name: 'React 18 + TypeScript (TSX)',
    stack: 'react-tsx',
    description: '内置离线 React 18 + Sucrase TSX 编译器，支持状态管理、组件拆分与严格类型开发。',
    create(title = 'React 互动应用') {
      const t = safeTitle(title);
      return {
        stack: 'react-tsx',
        name: t + '.html',
        files: {
          'index.html': `<!doctype html>
<html lang="zh-CN">
<head>
  <meta charset="UTF-8">
  <meta name="viewport" content="width=device-width, initial-scale=1">
  <title>${escapeHTML(t)}</title>
  <link rel="stylesheet" href="./styles/tokens.css">
</head>
<body>
  <div id="root"></div>
  <script type="module" src="./src/main.tsx"></script>
</body>
</html>`,
          'styles/tokens.css': BASE_TOKENS_CSS + `.grid { display: grid; grid-template-columns: repeat(auto-fit, minmax(260px, 1fr)); gap: 18px; }
.panel { background: var(--surface); border: 1px solid var(--border); border-radius: var(--radius); padding: 20px; }
.metric { font-size: 32px; font-weight: 600; color: var(--accent); margin: 8px 0; }
.slider { width: 100%; accent-color: var(--accent); margin-top: 10px; }
`,
          'src/App.tsx': `import React, { useState } from 'react';

interface AppProps {
  title: string;
}

export default function App({ title }: AppProps) {
  const [value, setValue] = useState<number>(6);
  const squared = value * value;

  return (
    <main className="shell">
      <header className="header">
        <div>
          <h1>{title}</h1>
          <p className="subtitle">基于内置 React 18 与 TypeScript (TSX) 离线构建</p>
        </div>
        <button className="btn" type="button" onClick={() => setValue(6)}>重置参数</button>
      </header>
      <section className="grid">
        <div className="panel">
          <label htmlFor="param-slider">输入参数 x = {value}</label>
          <input
            id="param-slider"
            className="slider"
            type="range"
            min={1}
            max={12}
            value={value}
            onChange={e => setValue(Number(e.target.value))}
          />
        </div>
        <div className="panel">
          <div>平方结果 x<sup className="m-sup">2</sup></div>
          <div id="squared-value" className="metric">{squared}</div>
        </div>
      </section>
    </main>
  );
}
`,
          'src/main.tsx': `import React from 'react';
import { createRoot } from 'react-dom/client';
import App from './App.tsx';

const container = document.getElementById('root');
if (container) {
  createRoot(container).render(<App title=${JSON.stringify(t)} />);
}
`
        }
      };
    }
  },
  {
    id: 'vue-sfc',
    name: 'Vue 3 单文件组件 (.vue SFC)',
    stack: 'vue-sfc',
    description: '内置离线 Vue 3 运行时与 SFC 编译器，支持 <script setup lang="ts"> 与 <style scoped>。',
    create(title = 'Vue 互动组件') {
      const t = safeTitle(title);
      return {
        stack: 'vue-sfc',
        name: t + '.html',
        files: {
          'index.html': `<!doctype html>
<html lang="zh-CN">
<head>
  <meta charset="UTF-8">
  <meta name="viewport" content="width=device-width, initial-scale=1">
  <title>${escapeHTML(t)}</title>
  <link rel="stylesheet" href="./styles/tokens.css">
</head>
<body>
  <div id="app"></div>
  <script type="module" src="./src/main.ts"></script>
</body>
</html>`,
          'styles/tokens.css': BASE_TOKENS_CSS,
          'src/App.vue': `<template>
  <main class="shell">
    <header class="header">
      <div>
        <h1>${escapeHTML(t)}</h1>
        <p class="subtitle">基于内置 Vue 3 单文件组件离线构建</p>
      </div>
      <button class="btn primary" id="vue-inc" type="button" @click="count++">增加计数</button>
    </header>
    <section class="vue-card">
      <div class="label">当前计数</div>
      <div class="value" id="vue-count">{{ count }}</div>
      <p class="hint">双倍值：{{ doubled }}</p>
    </section>
  </main>
</template>

<script setup lang="ts">
import { ref, computed } from 'vue';

const count = ref<number>(1);
const doubled = computed(() => count.value * 2);
</script>

<style scoped>
.vue-card {
  background: var(--surface);
  border: 1px solid var(--border);
  border-radius: var(--radius);
  padding: 24px;
}
.label { font-size: 14px; color: var(--muted); }
.value { font-size: 36px; font-weight: 600; color: var(--accent); margin: 6px 0; }
.hint { margin: 0; color: var(--muted); }
</style>
`,
          'src/main.ts': `import { createApp } from 'vue';
import App from './App.vue';

createApp(App).mount('#app');
`
        }
      };
    }
  },
  {
    id: 'math-interactive',
    name: '离线数学互动（KaTeX + 函数绘图）',
    stack: 'math-interactive',
    description: '预集成离线 KaTeX 数学公式排版与 function-plot 交互函数绘图，适合微积分、解析几何与物理演示。',
    create(title = '二次函数图像与性质') {
      const t = safeTitle(title);
      return {
        stack: 'math-interactive',
        name: t + '.html',
        files: {
          'index.html': `<!doctype html>
<html lang="zh-CN">
<head>
  <meta charset="UTF-8">
  <meta name="viewport" content="width=device-width, initial-scale=1">
  <title>${escapeHTML(t)}</title>
  <link rel="stylesheet" href="./styles/tokens.css">
  <link rel="stylesheet" href="./styles/math.css">
</head>
<body>
  <main class="shell">
    <header class="header">
      <div>
        <h1>${escapeHTML(t)}</h1>
        <p class="subtitle">拖动滑块观察参数对函数图像、顶点与对称轴的实时影响</p>
      </div>
      <button id="reset-params" class="btn" type="button">恢复默认</button>
    </header>
    <section class="math-layout">
      <div class="plot-box">
        <div id="formula-display" class="formula-banner"></div>
        <div id="plot-canvas" class="plot-canvas"></div>
      </div>
      <aside class="controls-box">
        <div class="ctrl">
          <div class="ctrl-head"><label for="param-a">二次项系数 a</label><output id="val-a">1.0</output></div>
          <input id="param-a" type="range" min="-2.5" max="2.5" step="0.5" value="1">
        </div>
        <div class="ctrl">
          <div class="ctrl-head"><label for="param-h">水平平移 h</label><output id="val-h">0.0</output></div>
          <input id="param-h" type="range" min="-4" max="4" step="0.5" value="0">
        </div>
        <div class="ctrl">
          <div class="ctrl-head"><label for="param-k">竖直平移 k</label><output id="val-k">-1.0</output></div>
          <input id="param-k" type="range" min="-4" max="4" step="0.5" value="-1">
        </div>
        <div id="vertex-info" class="vertex-note"></div>
        <details class="derivation">
          <summary>展开配方推导与判别式</summary>
          <div id="derivation-body" class="derivation-body"></div>
        </details>
      </aside>
    </section>
  </main>
  <script type="module" src="./scripts/math-app.js"></script>
</body>
</html>`,
          'styles/tokens.css': BASE_TOKENS_CSS,
          'styles/math.css': `.math-layout { display: grid; grid-template-columns: minmax(0, 1.7fr) minmax(240px, 1fr); gap: 22px; align-items: start; }
.plot-box, .controls-box {
  background: var(--surface); border: 1px solid var(--border);
  border-radius: var(--radius); padding: 20px;
}
.formula-banner { padding: 10px 14px; background: var(--accent-soft); border-radius: 10px; margin-bottom: 14px; text-align: center; font-size: 18px; }
.plot-canvas { width: 100%; min-height: 320px; overflow: hidden; }
.ctrl { margin-bottom: 16px; }
.ctrl-head { display: flex; justify-content: space-between; font-size: 14px; margin-bottom: 6px; }
.ctrl-head output { color: var(--accent); font-weight: 600; }
.ctrl input[type="range"] { width: 100%; accent-color: var(--accent); }
.vertex-note { padding-top: 12px; border-top: 1px solid var(--border); color: var(--muted); font-size: 15px; line-height: 1.8; }
.derivation { margin-top: 12px; border: 1px solid var(--border); border-radius: 10px; background: var(--surface-alt); }
.derivation summary { font-weight: 600; color: var(--ink); }
.derivation-body { padding: 0 14px 12px; font-size: 14px; color: var(--muted); line-height: 1.9; }
@media (max-width: 720px) { .math-layout { grid-template-columns: 1fr; } }
`,
          'scripts/math-app.js': `import katex from 'katex';
import functionPlot from 'function-plot';

// 内置 100% 离线 window.InkBridgeMath 会自动监听动态 DOM 与 <details> 展开完成 KaTeX 排版，
// 也可直接调用 window.InkBridgeMath.tex(expr, display) 或 .prose(str)，无需引入外部 CDN 或重复补调 renderMath。
const aInput = document.getElementById('param-a');
const hInput = document.getElementById('param-h');
const kInput = document.getElementById('param-k');
const formulaEl = document.getElementById('formula-display');
const vertexEl = document.getElementById('vertex-info');
const derivationEl = document.getElementById('derivation-body');
const plotEl = document.getElementById('plot-canvas');

function renderMath() {
  let a = Number(aInput.value);
  if (Math.abs(a) < 0.1) a = 0.5;
  const h = Number(hInput.value);
  const k = Number(kInput.value);
  document.getElementById('val-a').textContent = a.toFixed(1);
  document.getElementById('val-h').textContent = h.toFixed(1);
  document.getElementById('val-k').textContent = k.toFixed(1);

  const hSign = h === 0 ? 'x' : h > 0 ? '(x - ' + h + ')' : '(x + ' + Math.abs(h) + ')';
  const kSign = k === 0 ? '' : k > 0 ? ' + ' + k : ' - ' + Math.abs(k);
  const tex = 'f(x) = ' + a + hSign + '^2' + kSign;
  if (window.InkBridgeMath) {
    formulaEl.innerHTML = window.InkBridgeMath.tex(tex, true);
  } else {
    katex.render(tex, formulaEl, { displayMode: true, throwOnError: false });
  }

  vertexEl.innerHTML = '顶点坐标：$(' + h + ', ' + k + ')$<br>对称轴：$x = ' + h + '$<br>开口方向：' + (a > 0 ? '向上' : '向下');
  derivationEl.textContent = '标准顶点式 $f(x)=a(x-h)^2+k$，当 $x=' + h + '$ 时取极值 $y=' + k + '$，焦准距 $p=\\frac{1}{2|a|}$。';

  const w = Math.max(280, Math.min(620, plotEl.clientWidth || 520));
  plotEl.innerHTML = '';
  try {
    functionPlot({
      target: '#plot-canvas',
      width: w,
      height: 320,
      grid: true,
      xAxis: { domain: [-6, 6] },
      yAxis: { domain: [-6, 6] },
      data: [{
        fn: a + ' * (x - (' + h + '))^2 + (' + k + ')',
        color: '#2758a8'
      }]
    });
  } catch (err) {
    plotEl.textContent = '函数图像渲染失败：' + err.message;
  }
}

for (const el of [aInput, hInput, kInput]) el.addEventListener('input', renderMath);
document.getElementById('reset-params').addEventListener('click', () => {
  aInput.value = '1';
  hInput.value = '0';
  kInput.value = '-1';
  renderMath();
});
window.addEventListener('resize', renderMath);
renderMath();
`
        }
      };
    }
  }
];

export function listScaffolds() {
  return SCAFFOLDS.map(({ id, name, stack, description }) => ({ id, name, stack, description }));
}

export function createScaffold(id, title) {
  const entry = SCAFFOLDS.find(s => s.id === id);
  if (!entry) throw new Error('未找到指定的脚手架模板，可选：' + SCAFFOLDS.map(s => s.id).join('、'));
  return entry.create(title);
}
