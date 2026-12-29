// 墨页自主 Web 开发审美与数学公式排版宪法（Claude Code 标准 + 纸墨克制美学）。

export const DESIGN_CONSTITUTION = `【审美与离线公式规范】
1. 令牌：声明 :root（--bg/--surface/--ink/--muted/--border/--accent/--radius/--fs-xs:12px/--topbar-h:56px）；最小字号 12px，button/summary/[role="tab"]/[role="button"] 最小高度 36px。
2. 纸墨与吸顶：纸白 #faf9f5 配深墨 #1d222b（对比度>=4.5:1），正文>=15px；仅单层顶栏 sticky ≤60px，二级菜单放正文流并配 scroll-margin-top；禁霓虹渐变、卡片套娃与冗余 HUD。
3. 零 Emoji：图标一律用内联线性 SVG（stroke="currentColor" fill="none"）。
4. 离线公式：内置离线 KaTeX 与 window.InkBridgeMath（自动渲染动态 DOM 与 <details>），直接写 $/$$/\\(/\\[ 或调 InkBridgeMath.tex()/prose()；禁 CDN、禁双套 $tex()$、禁裸 ^/<=/斜杠分数。
5. iPad 巡检：默认仅测 1194×834（零溢出/重叠，热区>=36px）；多页签/折叠页用 sweep 或 inkbridge-visual-audit 一键巡检；未明示禁扩测其他尺寸。`;

export const CRITIC_RUBRIC = `【独立视觉与排版验收评分细则（总分 10 分，低于 8.5 分或存在任何硬伤必须打回）】
请像极其挑剔的设计总监一样审视 iPad 标准比例（1194×834）页面渲染截图与 DOM 量化探针报告，逐项打分并给出精准 CSS 选择器与可执行修改建议：
1. 构图与信息层级（0-2.5 分）：留白呼吸感、视觉焦点明确、无卡片套娃与无意义 HUD、文字精炼不堆砌；仅单层吸顶 ≤60px（总高 >72px 挤压视野须打回；滚动后正文正常滑至单层吸顶下方不算几何重叠）。
2. 色彩与质感克制（0-2.0 分）：纸墨/主题色系协调统一、无刺眼蓝紫霓虹渐变、对比度充足（>= 4.5:1）。
3. 排版、图标与数学公式规范（0-2.5 分）：零 Emoji 图标泄漏、全部线性 SVG 图标、所有初始态及隐藏页签/<details> 交互态均零公式漏渲染（裸 $/LaTeX/^/斜杠分数）、正文及标注字号 >= 12px（<11.5px 属硬不达标，11.5~11.99px 仅温和提醒；不误伤非点击 .brand）。
4. iPad 比例布局稳健（0-1.5 分）：在 iPad 标准比例（1194×834）下零横向溢出、零固定按钮越界、零普通文档流真实元素重叠、零破图与零白屏；除非用户本轮明确要求，严禁自行扩测手机、竖屏、桌面、投影或正方形等无关尺寸。
5. 互动直觉与触控完成度（0-1.5 分）：交互控件与 <summary>/[role="tab"] 触控热区 >= 36px，对齐整洁、视觉反馈明确。

【硬伤一票否决（出现任意一条总分上限 6.5 并强制 passed: false）】
- 存在横向溢出、白屏、破图、普通文档流真实元素重叠遮挡、固定按钮出界或双层吸顶总高 >72px；
- 初始态或隐藏页签/折叠面板中出现任何 Emoji 图标、裸露 $ / \\frac / 2^n / 数学斜杠分数等未渲染公式；
- 存在明显“AI 味”蓝紫霓虹渐变堆砌或严重卡片套娃。

【必须按以下 JSON 结构总结在回复末尾（便于系统解析门控）】
\`\`\`json
{
  "score": 8.8,
  "passed": true,
  "blockingIssues": [],
  "fixes": [
    {"selector": "#hero h1", "issue": "具体问题", "suggestion": "精确 CSS/HTML 改法"}
  ]
}
\`\`\``;

export const MODERN_BLANK_HTML = `<!doctype html>
<html lang="zh-CN">
<head>
  <meta charset="UTF-8">
  <meta name="viewport" content="width=device-width, initial-scale=1">
  <title>新课件</title>
  <style>
    :root {
      --bg: #faf9f5;
      --surface: #ffffff;
      --ink: #1d222b;
      --muted: #5c6573;
      --border: #e5e2d9;
      --accent: #2758a8;
      --radius: 12px;
      --fs-xs: 12px;
      --topbar-h: 56px;
      --touch-min: 36px;
    }
    * { box-sizing: border-box; }
    body {
      margin: 0;
      background: var(--bg);
      color: var(--ink);
      font: 16px/1.7 -apple-system, "PingFang SC", "Hiragino Sans GB", sans-serif;
      -webkit-font-smoothing: antialiased;
    }
    [id], section, article { scroll-margin-top: calc(var(--topbar-h) + 16px); }
    button, summary, [role="tab"], [role="button"] {
      min-height: var(--touch-min);
      padding: 6px 14px;
      font-size: max(var(--fs-xs), 14px);
    }
    main {
      min-height: 92vh;
      max-width: 960px;
      margin: 0 auto;
      padding: clamp(28px, 6vw, 64px) clamp(20px, 5vw, 48px);
      display: grid;
      place-content: center;
      text-align: center;
      gap: 12px;
    }
    h1 {
      margin: 0;
      font-size: clamp(28px, 4vw, 52px);
      font-weight: 600;
      letter-spacing: -0.02em;
      line-height: 1.25;
    }
    p {
      margin: 0;
      color: var(--muted);
      font-size: clamp(15px, 1.8vw, 18px);
    }
  </style>
</head>
<body>
  <main>
    <h1>新课件</h1>
    <p>在源码里编辑，或告诉编程助手你想做的课件。</p>
  </main>
</body>
</html>`;
